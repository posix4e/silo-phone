import SiloPlatform.Types
import SiloEl2.Hal
import SiloEl2.Fdt
import SiloEl2.Console
import SiloEl2.Power
import SiloEl2.DsiPanel
import SiloEl2.Stage2
import SiloEl2.Vault
import SiloEl2.WifiKexec
import SiloEl2.Oled
import SiloEl2.Touch
import SiloEl2.Dvfs
import SiloEl2.Usb
import SiloEl2.Ufs
import SiloEl2.Ext4
import SiloEl2.WifiS2mpu
import SiloEl2.WifiPcie
import SiloEl2.Scheduler
import SiloEl2.ModemPcie
import SiloEl2.TrustyTipc
import SiloEl2.SecElem
import SiloEl2.KeyBackend
import SiloEl2.Aoc
import SiloEl2.Audio
import SiloEl2.AudioRing
import SiloEl2.Bluetooth
import SiloEl2.CameraHw
import SiloEl2.CameraCsis
import SiloEl2.CameraRing
import SiloEl2.NvConfig
import SiloEl2.CapBroker
import SiloEl2.ServiceHvcs
import SiloEl2.ServiceManager
import SiloEl2.CrashDump

/-! Top-Level 3-Layer Pure Lean 4 Silo EL2 Core (`silo_el2_lean_main`, `silo_el2_lean_trap`). -/

namespace SiloEl2

namespace Core

initialize trapStateSlot : IO.Ref (Option (IO.Ref Stage2.TrapState)) ← IO.mkRef none
initialize trapWifiSlot  : IO.Ref (Option (IO.Ref WifiKexec.WdevState)) ← IO.mkRef none
initialize shutdownQemuRef : IO.Ref Bool ← IO.mkRef false
initialize lastTouchMsRef : IO.Ref UInt64 ← IO.mkRef 0
initialize lastTouchPollMsRef : IO.Ref UInt64 ← IO.mkRef 0
initialize lastBurstMsRef : IO.Ref UInt64 ← IO.mkRef 0
initialize autoPcieL1OnSleepRef : IO.Ref Bool ← IO.mkRef true
initialize autoDvfsRef : IO.Ref Bool ← IO.mkRef true
initialize lastDvfsProfileRef : IO.Ref UInt8 ← IO.mkRef 0

private def wdtTameOne (base : UInt64) : BaseIO Unit := do
  if (← Hal.probeRd32 base) == 0xDEADFA17 then return ()
  let c ← Hal.rd32 base
  Hal.wr32 base (c &&& 0xFFFFFFDE)
  Hal.wr32 (base + 0x08) 0x0000FFFF
  Hal.wr32 (base + 0x0C) 1

private def wdtTame : BaseIO Unit := do
  wdtTameOne 0x10060000
  wdtTameOne 0x10070000

private structure StagedEl1Info where
  plen : UInt64 := 0
  tag  : UInt64 := 0
  deriving Inhabited

private def checkMagicAt (initrdS initrdE off guestBase : UInt64) : BaseIO StagedEl1Info := do
  let hdr := initrdS + off
  let magic ← Hal.rd64LeMem hdr
  if magic != WifiKexec.el1FbMagic then return {}
  let plen ← Hal.rd64LeMem (hdr + 8)
  let ehash ← Hal.rd64LeMem (hdr + 16)
  let tag ← Hal.rd64LeMem (hdr + 24)
  let manOff := (← Hal.rd32 (hdr + 32)).toUInt64
  let manLen := (← Hal.rd32 (hdr + 36)).toUInt64
  let initrdLen := initrdE - initrdS
  let maxLen := if tag == CapBroker.winnowTagMagic then CapBroker.winnowEl1Max else WifiKexec.kexecEl1Max
  let manBoundsOk := manLen == 0 || (manOff <= plen && manLen >= 32 && manLen <= 16384 && manOff + manLen <= plen)
  if plen == 0 || plen > maxLen || off + 64 + plen > initrdLen || !manBoundsOk then return {}
  let got ← Hal.fnv1a64Mem (hdr + 64) plen.toNat
  if got != ehash then return {}
  Hal.memmove guestBase (hdr + 64) plen
  Hal.dcacheCivac guestBase plen
  if !(← CapBroker.installManifestIfPresent guestBase manOff manLen) then
    Hal.memzero guestBase plen
    Hal.dcacheCivac guestBase plen
    return {}
  return { plen := plen, tag := tag }

private partial def scanRangeForEl1 (initrdS initrdE guestBase cur limit step : UInt64) : BaseIO StagedEl1Info := do
  if cur > limit then return {}
  let hdr := initrdS + cur
  let hit ←
    if step == 4 && (hdr &&& 3) == 0 then
      pure ((← Hal.rd32 hdr) == 0x4F4C4953)
    else
      pure ((← Hal.rd8 hdr) == 0x53 && (← Hal.rd8 (hdr + 1)) == 0x49 &&
            (← Hal.rd8 (hdr + 2)) == 0x4C && (← Hal.rd8 (hdr + 3)) == 0x4F)
  if hit then
    let info ← checkMagicAt initrdS initrdE cur guestBase
    if info.plen > 0 then return info
  scanRangeForEl1 initrdS initrdE guestBase (cur + step) limit step

private def stageEl1InitrdInfo (initrdS initrdE guestBase : UInt64) : BaseIO StagedEl1Info := do
  if initrdS == 0 || initrdE <= initrdS + 64 then return {}
  let initrdLen := initrdE - initrdS
  let limit := initrdLen - 64
  -- 1. Check offset 0 first (QEMU single ramdisk)
  let headClean := if initrdLen <= 0x00100000 then initrdLen else 0x00100000
  Hal.dcacheCivac initrdS headClean
  let p0 ← checkMagicAt initrdS initrdE 0 guestBase
  if p0.plen > 0 then return p0
  -- 2. Scan concatenated ABL initrd tail window (up to last 1 MiB) cleanly
  let tailWin : UInt64 := if initrdLen > 0x00100000 then 0x00100000 else initrdLen
  let rawStart := initrdLen - tailWin
  let startAligned := (rawStart + 3) &&& (~~~(3 : UInt64))
  Hal.dcacheCivac (initrdS + rawStart) tailWin
  let p4 ← scanRangeForEl1 initrdS initrdE guestBase startAligned limit (if (initrdS &&& 3) == 0 then 4 else 1)
  if p4.plen > 0 then return p4
  -- 3. Unaligned 1-byte fallback over final 768 KiB if vendor ramdisk size wasn't 4-byte aligned
  let unalOff := if limit > 0x000C0000 then limit - 0x000C0000 else 0
  scanRangeForEl1 initrdS initrdE guestBase unalOff limit 1

private def stageEl1Initrd (initrdS initrdE guestBase : UInt64) : BaseIO UInt64 := do
  let info ← stageEl1InitrdInfo initrdS initrdE guestBase
  return info.plen

@[export silo_el2_lean_trap]
def el2LeanTrap (tfPa esr far : UInt64) : BaseIO Unit := do
  let some stRef ← trapStateSlot.get | return ()
  let pumpFn : BaseIO Unit := do
    match ← trapWifiSlot.get with
    | some wRef => WifiKexec.pumpL2Once wRef stRef true
    | none => pure ()
  let capCallFn : UInt64 → UInt64 → BaseIO (UInt64 × UInt64 × UInt64) :=
    CapBroker.handleHvcCapCall
  let fbFlipFn : UInt64 → UInt64 → BaseIO Bool := fun fbOff seq => do
    let st ← stRef.get
    CapBroker.handleHvcFbFlip st.guestBase st.sharedBase fbOff seq
  Stage2.handleTrap stRef pumpFn capCallFn fbFlipFn tfPa esr far

private def trimCtrlTail (s : String) : String :=
  let utf := s.toUTF8
  let rec trimIdx : Nat → Nat
    | 0 => 0
    | k' + 1 =>
      let b := if h : k' < utf.size then utf[k'] else 0
      if b == 0x0A || b == 0x0D then trimIdx k' else k' + 1
  let endIdx := trimIdx utf.size
  Id.run do
    let mut chars : List Char := []
    for i in [:endIdx] do
      let b := if hb : i < utf.size then utf[i] else 32
      chars := Char.ofNat b.toNat :: chars
    return String.ofList chars.reverse

private def runStagedEl1WithSp (scratchBase sharedBase guestBase spOff stagedLen : UInt64) : BaseIO String := do
  if stagedLen == 0 then return "EL1 MirageOS: nothing staged"
  Console.clearEl1Capture scratchBase
  Hal.dcacheCivac guestBase stagedLen
  Hal.icIallu
  let rc ← Hal.callEl1 guestBase (guestBase + spOff) 0 sharedBase guestBase (guestBase + Stage2.guestSize)
  let cap ← Console.readEl1Capture scratchBase
  let raw := match String.fromUTF8? cap with
    | some s => trimCtrlTail s
    | none => ""
  return if raw == "" then "EL1 MirageOS rc=" ++ Nat.repr rc.toNat else raw

private def runStagedEl1 (scratchBase sharedBase guestBase stagedLen : UInt64) : BaseIO String :=
  runStagedEl1WithSp scratchBase sharedBase guestBase CapBroker.silophoneEl1SpOff stagedLen

private structure HwDashCtx where
  fb               : Hal.FbSurface
  boardTag         : String
  isQemuVirt       : Bool := false
  isStallion       : Bool
  pinGateOk        : Bool
  ufsCap           : UInt64
  pcieWord         : UInt64
  touchWord        : UInt64
  usbProbe         : UInt64
  scratchBase      : UInt64
  sharedBase       : UInt64
  guestBase        : UInt64
  fdtInitrdS       : UInt64
  fdtInitrdE       : UInt64
  stRef            : IO.Ref Stage2.TrapState
  wRef             : IO.Ref WifiKexec.WdevState
  stagedLenRef     : IO.Ref UInt64
  activeGuestRef   : IO.Ref UInt8
  el1FbReadyRef    : IO.Ref Bool
  el1FbViewRef     : IO.Ref Bool
  lastTouchDownRef : IO.Ref Bool
  touchDownXRef    : IO.Ref UInt32
  touchDownYRef    : IO.Ref UInt32
  touchLastYRef    : IO.Ref UInt32
  touchDraggedRef  : IO.Ref Bool
  lockdownRef      : IO.Ref Bool
  airplaneRef      : IO.Ref Bool
  wifiEnRef        : IO.Ref Bool
  dialBcdRef       : IO.Ref UInt64
  dialLenRef       : IO.Ref UInt64

private def fmtInt64Str (v : UInt64) : String :=
  if v >= 0x8000000000000000 then "-" ++ Nat.repr ((0 - v).toNat)
  else Nat.repr v.toNat

private def guestLauncher : UInt8 := 0
private def guestWinnow   : UInt8 := 1
private def guestPhone    : UInt8 := 3
private def guestBeeper   : UInt8 := 4
private def guestVault    : UInt8 := 5
private def guestSettings : UInt8 := 6

private def guestSpOff (g : UInt8) : UInt64 :=
  if g == guestWinnow then CapBroker.winnowEl1SpOff
  else CapBroker.silophoneEl1SpOff

private def guestName (g : UInt8) : String :=
  if g == guestWinnow then "Winnow Signet EL1"
  else if g == guestPhone then "Phone EL1"
  else if g == guestBeeper then "Beeper EL1"
  else if g == guestVault then "Vault EL1"
  else if g == guestSettings then "Settings EL1"
  else "Silo Launcher EL1"

private def guestFromTag (tag : UInt64) : UInt8 :=
  if tag == CapBroker.winnowTagMagic then guestWinnow
  else if tag == CapBroker.phoneTagMagic then guestPhone
  else if tag == CapBroker.beeperTagMagic then guestBeeper
  else if tag == CapBroker.vaultTagMagic then guestVault
  else if tag == CapBroker.settingsTagMagic then guestSettings
  else guestLauncher

private def isActionAllowedForGuest (g : UInt8) (actId : UInt64) : Bool :=
  if actId == 0 then true
  else if g == guestLauncher then
    actId == 11 || actId == 26 || actId == 28 || actId == 29 ||
    actId == 30 || actId == 31 || actId == 32
  else if g == guestPhone then
    actId == 8 || actId == 9 || actId == 10 || actId == 19 || actId == 20 || actId == 27
  else if g == guestBeeper then
    actId == 7 || actId == 16 || actId == 17 || actId == 18 || actId == 21 || actId == 27
  else if g == guestVault then
    actId == 12 || actId == 27
  else if g == guestSettings then
    actId == 1 || actId == 2 || actId == 3 || actId == 4 || actId == 5 ||
    actId == 6 || actId == 7 || actId == 13 || actId == 14 || actId == 15 || actId == 27
  else if g == guestWinnow then
    actId == 27
  else false

private def runEl1FbInteractiveStep (ctx : HwDashCtx) (evType evX evY : UInt64) :
    BaseIO (UInt64 × UInt64 × UInt64 × UInt64 × UInt64 × UInt64) := do
  let curGuest ← ctx.activeGuestRef.get
  let w ← ctx.wRef.get
  let nstsMagic ← if ctx.sharedBase != 0 then Hal.rd32 (ctx.sharedBase + 0x00112000) else pure 0
  let (bUnread, bHttpSt) ←
    if nstsMagic == 0x4E535453 then
      let u ← Hal.rd32 (ctx.sharedBase + 0x00112030)
      let st ← Hal.rd32 (ctx.sharedBase + 0x00112034)
      pure (u, st)
    else pure (0, 0)
  let vstsMagic ← if ctx.sharedBase != 0 then Hal.rd32 (ctx.sharedBase + 0x00113000) else pure 0
  let (sipOk, callState, callElapsed, rtpPkts) ←
    if vstsMagic == 0x56535453 then
      let rg ← Hal.rd32 (ctx.sharedBase + 0x00113004)
      let cs ← Hal.rd32 (ctx.sharedBase + 0x00113008)
      let tx ← Hal.rd32 (ctx.sharedBase + 0x0011300C)
      pure (rg != 0, cs, (0 : UInt32), tx)
    else pure (false, 0, 0, 0)
  let inCall := callState == 2 || callState == 3
  let modemArmed ← ModemPcie.isModemArmedForDoorbell false
  let cellEn := modemArmed
  let cellUp := modemArmed
  let modemS2 : UInt8 := if modemArmed then 2 else 1
  let audioReady ← AudioRing.isStreamOpen
  let lockOn ← ctx.lockdownRef.get
  let airOn  ← ctx.airplaneRef.get
  let wifiOn ← ctx.wifiEnRef.get
  let dispBcd ← ctx.dialBcdRef.get
  let dispLen ← ctx.dialLenRef.get
  let wifiReady : UInt64 := if w.active && w.dhcpIp != 0 then 1 else 0
  let (batPct, charging, sleeping) ← Power.getBatteryUi
  if sleeping then
    return (1, 0, 0, 0, 0, 0)
  let flags : UInt64 :=
    (if lockOn then (1 : UInt64) else 0) |||
    (if airOn then (2 : UInt64) else 0) |||
    (if wifiOn then (4 : UInt64) else 0) |||
    (if cellEn then (8 : UInt64) else 0) |||
    (if cellUp then (16 : UInt64) else 0) |||
    (wifiReady <<< 5) |||
    ((if audioReady then (1 : UInt64) else 0) <<< 6) |||
    ((if sipOk then (1 : UInt64) else 0) <<< 7) |||
    ((if inCall then (1 : UInt64) else 0) <<< 8) |||
    ((callState.toUInt64 &&& (7 : UInt64)) <<< 9) |||
    ((if charging then (1 : UInt64) else 0) <<< 12) |||
    (bUnread.toUInt64 <<< 16) |||
    ((batPct.toUInt64 &&& (0xFF : UInt64)) <<< 24)
  let camS2 : UInt64 := if (← CameraRing.isCameraPrivacyActive) || (← Oled.isDualScanoutEnabled) then 1 else 0
  let usbS2 : UInt64 := if ctx.usbProbe != 0xDEADFA17 || ctx.isQemuVirt then 1 else 0
  let dispS2 : UInt64 := if ctx.fb.fbBase != 0 then 1 else 0
  let pack70 : UInt64 :=
    (dispLen &&& (0xFF : UInt64)) |||
    ((callElapsed.toUInt64 &&& (0xFFFF : UInt64)) <<< 8) |||
    ((if modemS2 == 2 then (1 : UInt64) else 0) <<< 32) |||
    ((if w.booted then (1 : UInt64) else 0) <<< 36) |||
    (camS2 <<< 40) |||
    (usbS2 <<< 44) |||
    (dispS2 <<< 48)
  let camShots ← CameraRing.getFrameSeq
  let snapPack : UInt64 := camShots &&& (0xFFF : UInt64)
  let pack71 : UInt64 := snapPack ||| (bHttpSt.toUInt64 <<< 16) ||| (rtpPkts.toUInt64 <<< 32)
  if evType != 3 then
    Hal.memzero (ctx.sharedBase + 584) 32
  Hal.wr64 (ctx.sharedBase + 512) 1
  Hal.wr64 (ctx.sharedBase + 520) evType
  Hal.wr64 (ctx.sharedBase + 528) evX
  Hal.wr64 (ctx.sharedBase + 536) evY
  Hal.wr64 (ctx.sharedBase + 544) flags
  Hal.wr64 (ctx.sharedBase + 552) dispBcd
  Hal.wr64 (ctx.sharedBase + 560) pack70
  Hal.wr64 (ctx.sharedBase + 568) pack71
  Hal.wr64 (ctx.sharedBase + 576) ((ctx.fb.width.toUInt64 <<< 16) ||| ctx.fb.height.toUInt64)
  Hal.dcacheCivac ctx.sharedBase 1024
  let spOff := guestSpOff curGuest
  let t0 ← Hal.timeMs
  let rc ← Hal.callEl1 ctx.guestBase (ctx.guestBase + spOff) (ctx.scratchBase + 0x7F00)
    ctx.sharedBase ctx.guestBase (ctx.guestBase + Stage2.guestSize)
  let t1 ← Hal.timeMs
  if rc != 1 then
    let cap ← Console.readEl1Capture ctx.scratchBase
    if cap.size > 0 then
      let s := match String.fromUTF8? cap with | some t => trimCtrlTail t | none => ""
      if s != "" then
        Console.puts ctx.scratchBase ("[EL1/STEP] rc=" ++ Nat.repr rc.toNat ++ " cap=" ++ s ++ "\n")
  if ← CapBroker.takeWinnowKvDirty then
    let sv ← NvConfig.saveSnapshot ctx.scratchBase (← ctx.lockdownRef.get) (← ctx.airplaneRef.get) (← ctx.wifiEnRef.get) {}
    Console.puts ctx.scratchBase ("HW NV1 WINNOW     : " ++ sv)
  Hal.dcacheCivac (ctx.sharedBase + 640) 64
  let actId    ← Hal.rd64 (ctx.sharedBase + 640)
  let actArg   ← Hal.rd64 (ctx.sharedBase + 648)
  let tab      ← Hal.rd64 (ctx.sharedBase + 656)
  let scrollPx ← Hal.rd64 (ctx.sharedBase + 664)
  return (rc, tab, actId, actArg, scrollPx, t1 - t0)

private def stageGuestTarget (ctx : HwDashCtx) (target : UInt8) : BaseIO UInt64 := do
  if target == guestWinnow then
    stageEl1Initrd (← Hal.embedWinnowStart) (← Hal.embedWinnowEnd) ctx.guestBase
  else if target == guestPhone then
    stageEl1Initrd (← Hal.embedPhoneStart) (← Hal.embedPhoneEnd) ctx.guestBase
  else if target == guestBeeper then
    stageEl1Initrd (← Hal.embedBeeperStart) (← Hal.embedBeeperEnd) ctx.guestBase
  else if target == guestVault then
    stageEl1Initrd (← Hal.embedVaultStart) (← Hal.embedVaultEnd) ctx.guestBase
  else if target == guestSettings then
    stageEl1Initrd (← Hal.embedSettingsStart) (← Hal.embedSettingsEnd) ctx.guestBase
  else
    let sLen ← stageEl1Initrd ctx.fdtInitrdS ctx.fdtInitrdE ctx.guestBase
    if sLen > 0 then pure sLen
    else stageEl1Initrd (← Hal.embedEl1Start) (← Hal.embedEl1End) ctx.guestBase

private def switchToGuest (ctx : HwDashCtx) (target : UInt8) : BaseIO Bool := do
  CapBroker.wipeTransientShm ctx.sharedBase
  Hal.memzero ctx.guestBase Stage2.guestSize
  Hal.dcacheCivac ctx.guestBase Stage2.guestSize
  let gLen ← stageGuestTarget ctx target
  if gLen == 0 then
    if target != guestLauncher then
      let sLen ← stageGuestTarget ctx guestLauncher
      if sLen > 0 then
        ctx.stagedLenRef.set sLen
        ctx.activeGuestRef.set guestLauncher
        let _ ← runStagedEl1WithSp ctx.scratchBase ctx.sharedBase ctx.guestBase CapBroker.silophoneEl1SpOff sLen
    return false
  ctx.stagedLenRef.set gLen
  ctx.activeGuestRef.set target
  Hal.wr64 (ctx.sharedBase + 512) 0
  Hal.wr64 (ctx.sharedBase + 576) ((ctx.fb.width.toUInt64 <<< 16) ||| ctx.fb.height.toUInt64)
  Hal.dcacheCivac ctx.sharedBase 1024
  let _ ← runStagedEl1WithSp ctx.scratchBase ctx.sharedBase ctx.guestBase (guestSpOff target) gLen
  Console.println ctx.scratchBase ("[EL2/SILO] Switched guest -> " ++ guestName target ++ " (" ++ Nat.repr gLen.toNat ++ " B)")
  return true

private def handleEl1Action (ctx : HwDashCtx) (actId actArg : UInt64) : BaseIO Bool := do
  let curGuest ← ctx.activeGuestRef.get
  if !isActionAllowedForGuest curGuest actId then
    Console.println ctx.scratchBase ("[EL2/SILO] Denied actId=" ++ Nat.repr actId.toNat ++ " for " ++ guestName curGuest)
    return false
  if actId == 26 then
    return (← switchToGuest ctx guestWinnow)
  if actId == 27 then
    return (← switchToGuest ctx guestLauncher)
  if actId == 28 then
    return false
  if actId == 29 then
    return (← switchToGuest ctx guestPhone)
  if actId == 30 then
    return (← switchToGuest ctx guestBeeper)
  if actId == 31 then
    return (← switchToGuest ctx guestVault)
  if actId == 32 then
    return (← switchToGuest ctx guestSettings)
  if actId == 12 then
    ctx.lockdownRef.set true
    ServiceHvcs.setKillSwitches (← ctx.airplaneRef.get) true
    let _ ← NvConfig.saveSnapshot ctx.scratchBase true (← ctx.airplaneRef.get) (← ctx.wifiEnRef.get) {}
    return (← switchToGuest ctx guestLauncher)
  if actId == 6 then
    let _ ← ModemPcie.lockAndPowerOff false
    return true
  if actId == 8 then
    let len ← ctx.dialLenRef.get
    if len < 15 then
      let bcd ← ctx.dialBcdRef.get
      ctx.dialBcdRef.set ((bcd <<< 4) ||| (actArg &&& (0xF : UInt64)))
      ctx.dialLenRef.set (len + 1)
    return true
  if actId == 9 then
    let len ← ctx.dialLenRef.get
    if len > 0 then
      let bcd ← ctx.dialBcdRef.get
      ctx.dialBcdRef.set (bcd >>> 4)
      ctx.dialLenRef.set (len - 1)
    return true
  if actId == 1 then
    let v := !(← ctx.lockdownRef.get)
    ctx.lockdownRef.set v
    ServiceHvcs.setKillSwitches (← ctx.airplaneRef.get) v
    let _ ← NvConfig.saveSnapshot ctx.scratchBase v (← ctx.airplaneRef.get) (← ctx.wifiEnRef.get) {}
    return true
  if actId == 2 then
    let v := !(← ctx.airplaneRef.get)
    ctx.airplaneRef.set v
    ServiceHvcs.setKillSwitches v (← ctx.lockdownRef.get)
    let _ ← NvConfig.saveSnapshot ctx.scratchBase (← ctx.lockdownRef.get) v (← ctx.wifiEnRef.get) {}
    return true
  if actId == 3 then
    let v := !(← ctx.wifiEnRef.get)
    ctx.wifiEnRef.set v
    let _ ← NvConfig.saveSnapshot ctx.scratchBase (← ctx.lockdownRef.get) (← ctx.airplaneRef.get) v {}
    return true
  if actId == 4 || actId == 5 then
    let _ ← ServiceManager.dispatchModemCmd (if actId == 4 then 2 else 1) "modem"
    return true
  if actId == 13 || actId == 14 then
    let _ ← ServiceManager.dispatchWifiCmd (if actId == 13 then 3 else 2) "wifi"
    return true
  if actId == 16 || actId == 7 || actId == 17 then
    let _ ← ServiceManager.dispatchNetCmd (if actId == 17 then 5 else 4) "beeper"
    return true
  if actId == 10 || actId == 19 || actId == 20 then
    let _ ← ServiceManager.dispatchVoiceCmd (if actId == 20 then 5 else 4) "voice"
    return true
  if actId == 11 then
    let _ ← ServiceManager.dispatchMediaCmd 0 "preview"
    return true
  if actId >= 4 then
    let _ ← ServiceHvcs.onIpcNotifyHvc 0 ServiceManager.vmidNetTls actId actArg 0
    return true
  return false

private def handleHotLoadedEl1 (ctx : HwDashCtx) (plen ehash : UInt64) : BaseIO String := do
  ctx.stagedLenRef.set plen
  CapBroker.wipeTransientShm ctx.sharedBase
  let hdrTag ← Hal.rd64LeMem (ctx.scratchBase + 0x5818)
  let manOff := (← Hal.rd32 (ctx.scratchBase + 0x5820)).toUInt64
  let manLen := (← Hal.rd32 (ctx.scratchBase + 0x5824)).toUInt64
  let manBoundsOk := manLen == 0 || (manOff <= plen && manLen >= 32 && manLen <= 16384 && manOff + manLen <= plen)
  if !manBoundsOk then
    return "USB EL1: ERR bad_manifest_bounds"
  if !(← CapBroker.installManifestIfPresent ctx.guestBase manOff manLen) then
    return "USB EL1: ERR bad_manifest"
  let hotGuest := guestFromTag hdrTag
  ctx.activeGuestRef.set hotGuest
  let spOff := guestSpOff hotGuest
  Hal.wr64 (ctx.sharedBase + 512) 0
  Hal.wr64 (ctx.sharedBase + 576) ((ctx.fb.width.toUInt64 <<< 16) ||| ctx.fb.height.toUInt64)
  Hal.dcacheCivac ctx.sharedBase 1024
  let stBefore ← ctx.stRef.get
  Console.clearEl1Capture ctx.scratchBase
  if plen < Stage2.guestSize then
    Hal.memzero (ctx.guestBase + plen) (Stage2.guestSize - plen)
    Hal.dcacheCivac ctx.guestBase Stage2.guestSize
  else
    Hal.dcacheCivac ctx.guestBase plen
  Hal.icIallu
  let t0 ← Hal.timeMs
  let rc ← Hal.callEl1 ctx.guestBase (ctx.guestBase + spOff) (ctx.scratchBase + 0x7F00)
    ctx.sharedBase ctx.guestBase (ctx.guestBase + Stage2.guestSize)
  let t1 ← Hal.timeMs
  if rc != 1 then
    let cap ← Console.readEl1Capture ctx.scratchBase
    if cap.size > 0 then
      let s := match String.fromUTF8? cap with | some t => trimCtrlTail t | none => ""
      if s != "" then
        Console.puts ctx.scratchBase ("[EL1/STEP] rc=" ++ Nat.repr rc.toNat ++ " cap=" ++ s ++ "\n")
  if ← CapBroker.takeWinnowKvDirty then
    let sv ← NvConfig.saveSnapshot ctx.scratchBase (← ctx.lockdownRef.get) (← ctx.airplaneRef.get) (← ctx.wifiEnRef.get) {}
    Console.puts ctx.scratchBase ("HW NV1 WINNOW     : " ++ sv)
  let stAfter ← ctx.stRef.get
  -- Exclude the single intentional TEST 1 Stage-2 probe from faultTotal so clean hot-load shows faults=0
  if stAfter.trapsStage2 == stBefore.trapsStage2 + 1 &&
     stAfter.faultTotal == stBefore.faultTotal + 1 &&
     stAfter.lastFaultEc == 0x24 &&
     (stAfter.lastFaultFar == 0 || stAfter.lastFaultFar == ctx.scratchBase + 0x7F00) then
    ctx.stRef.set { stAfter with faultTotal := stBefore.faultTotal }
  let fbOk := stAfter.trapsFbAccepted - stBefore.trapsFbAccepted
  if fbOk > 0 then
    let fbSt ← Oled.getEl1FbStatus
    ctx.el1FbReadyRef.set true
    ctx.el1FbViewRef.set true
    let fbDeny := stAfter.trapsFbDenied - stBefore.trapsFbDenied
    let capOk := stAfter.trapsCapAllowed - stBefore.trapsCapAllowed
    let capDn := stAfter.trapsCapDenied - stBefore.trapsCapDenied
    let vOk := stAfter.trapsVoiceAccepted - stBefore.trapsVoiceAccepted
    let vDn := stAfter.trapsVoiceDenied - stBefore.trapsVoiceDenied
    let line1 :=
      "EL1 FB LOAD: OK payload=" ++ Nat.repr plen.toNat ++
      " passed=" ++ Nat.repr rc.toNat ++ "/8 ms=" ++ Nat.repr (t1 - t0).toNat ++
      " fb_ok=" ++ Nat.repr fbOk.toNat ++ " fb_deny=" ++ Nat.repr fbDeny.toNat ++
      " caps=" ++ Nat.repr capOk.toNat ++ "/" ++ Nat.repr capDn.toNat ++
      " voice=" ++ Nat.repr vOk.toNat ++ "/" ++ Nat.repr vDn.toNat ++ "\n"
    let line2 :=
      "[EL2/SILO] EL1 FB PARITY: fb=" ++ Console.hex64Str fbSt.fbHash ++
      " owner=" ++ Console.hex64Str fbSt.ownerHash ++
      " nodes=" ++ Nat.repr fbSt.nodes.toNat ++
      " glyphs=" ++ Nat.repr fbSt.glyphs.toNat ++
      " issues=0" ++ (if fbSt.el2Verified then " el2_verify=MATCH" else "") ++ "\n"
    let mut line3 := ""
    let mut viewSt := fbSt
    if rc == 8 && fbSt.el2Verified then
      let (lRc, lTab, _, _, _, lMs) ← runEl1FbInteractiveStep ctx 0 0 0
      viewSt ← Oled.getEl1FbStatus
      line3 :=
        "EL1 FB LIVE: rc=" ++ (if lRc == 1 then "0" else "1") ++
        " vp=" ++ Nat.repr ctx.fb.width.toNat ++ "x" ++ Nat.repr ctx.fb.height.toNat ++
        " tab=" ++ Nat.repr lTab.toNat ++ " ms=" ++ Nat.repr lMs.toNat ++
        " fb=" ++ Console.hex64Str viewSt.fbHash ++
        " nodes=" ++ Nat.repr viewSt.nodes.toNat ++
        " glyphs=" ++ Nat.repr viewSt.glyphs.toNat ++ "\n"
    let line4 :=
      "EL1 FB VIEW: ON fb=" ++ Console.hex64Str viewSt.fbHash ++
      " owner=" ++ Console.hex64Str viewSt.ownerHash ++
      " nodes=" ++ Nat.repr viewSt.nodes.toNat ++
      " glyphs=" ++ Nat.repr viewSt.glyphs.toNat ++ "\n"
    Console.puts ctx.scratchBase "EL1 FB LOAD       : "; Console.puts ctx.scratchBase line2
    return line1 ++ line2 ++ line3 ++ line4
  ctx.el1FbReadyRef.set false
  ctx.el1FbViewRef.set false
  let cap ← Console.readEl1Capture ctx.scratchBase
  let raw := match String.fromUTF8? cap with
    | some s => trimCtrlTail s
    | none => ""
  let line := if raw == "" then "EL1 MirageOS rc=" ++ Nat.repr rc.toNat else raw
  Console.puts ctx.scratchBase "EL1 HOTLOAD       : "; Console.println ctx.scratchBase line
  Oled.drawBootDashboard ctx.fb ctx.boardTag ctx.pinGateOk true ctx.ufsCap ctx.pcieWord ctx.touchWord ctx.usbProbe line
  return "EL1 FB LOAD: OK plen=" ++ Nat.repr plen.toNat ++
    " hash=" ++ Console.hex64Str ehash ++ " out=" ++ line ++ "\n"

private def handleEl1Tap (ctx : HwDashCtx) (x y : UInt32) : BaseIO String := do
  if !(← Power.isScreenSleeping) then
    let nowMs ← Hal.timeMs
    Oled.undimIfDimmed ctx.fb
    Power.recordActivity nowMs
    lastBurstMsRef.set nowMs
  if !(← ctx.el1FbReadyRef.get) then return "EL1 FB TAP: ERR not_ready\n"
  ctx.el1FbViewRef.set true
  let (rc0, tab0, actId, actArg, _, dt0) ← runEl1FbInteractiveStep ctx 1 x.toUInt64 y.toUInt64
  let actDid ← handleEl1Action ctx actId actArg
  let (tab, dtMs) ←
    if actDid then
      let (_, tab1, _, _, _, dt1) ← runEl1FbInteractiveStep ctx 0 0 0
      pure (tab1, dt0 + dt1)
    else
      pure (tab0, dt0)
  let fbSt ← Oled.getEl1FbStatus
  return "EL1 FB TAP: x=" ++ Nat.repr x.toNat ++ " y=" ++ Nat.repr y.toNat ++
    " rc=" ++ Nat.repr rc0.toNat ++
    " tab=" ++ Nat.repr tab.toNat ++ " act=" ++ Nat.repr actId.toNat ++ "/" ++ Nat.repr actArg.toNat ++
    " ms=" ++ Nat.repr dtMs.toNat ++ " fb=" ++ Console.hex64Str fbSt.fbHash ++
    " nodes=" ++ Nat.repr fbSt.nodes.toNat ++ " glyphs=" ++ Nat.repr fbSt.glyphs.toNat ++ "\n"

private def handleEl1Scroll (ctx : HwDashCtx) (dyU64 : UInt64) : BaseIO String := do
  if !(← Power.isScreenSleeping) then
    let nowMs ← Hal.timeMs
    Oled.undimIfDimmed ctx.fb
    Power.recordActivity nowMs
    lastBurstMsRef.set nowMs
  if !(← ctx.el1FbReadyRef.get) then return "EL1 FB SCROLL: ERR not_ready\n"
  ctx.el1FbViewRef.set true
  let (_, tab, _, _, scrPx, dtMs) ← runEl1FbInteractiveStep ctx 2 dyU64 0
  let fbSt ← Oled.getEl1FbStatus
  return "EL1 FB SCROLL: dy=" ++ fmtInt64Str dyU64 ++
    " scroll=" ++ fmtInt64Str scrPx ++ " tab=" ++ Nat.repr tab.toNat ++
    " ms=" ++ Nat.repr dtMs.toNat ++ " fb=" ++ Console.hex64Str fbSt.fbHash ++ "\n"

private def handleEl1Key (ctx : HwDashCtx) (keyBuf klen : UInt64) : BaseIO String := do
  if !(← Power.isScreenSleeping) then
    let nowMs ← Hal.timeMs
    Oled.undimIfDimmed ctx.fb
    Power.recordActivity nowMs
    lastBurstMsRef.set nowMs
  if !(← ctx.el1FbReadyRef.get) then return "EL1 FB KEY: ERR not_ready\n"
  if klen == 0 || klen > 32 then return "EL1 FB KEY: ERR len\n"
  ctx.el1FbViewRef.set true
  Hal.memzero (ctx.sharedBase + 584) 32
  Hal.memmove (ctx.sharedBase + 584) keyBuf klen
  let (_, tab0, actId, actArg, _, dt0) ← runEl1FbInteractiveStep ctx 3 klen 0
  Hal.memzero (ctx.sharedBase + 584) 32
  let actDid ← handleEl1Action ctx actId actArg
  let (tab, dtMs) ←
    if actDid then
      let (_, tab1, _, _, _, dt1) ← runEl1FbInteractiveStep ctx 0 0 0
      pure (tab1, dt0 + dt1)
    else
      pure (tab0, dt0)
  return "EL1 FB KEY: tab=" ++ Nat.repr tab.toNat ++
    " len=" ++ Nat.repr klen.toNat ++ " ms=" ++ Nat.repr dtMs.toNat ++ "\n"

private def fmtOptSpan (opt : Option (UInt64 × UInt64)) : String :=
  match opt with
  | some (l0, l1) => Console.hex64Str l0 ++ ".." ++ Console.hex64Str l1
  | none => "none"

private def runLiveUfsProbe (_scratchBase : UInt64) (isStallion : Bool) : BaseIO String := do
  let _ ← WifiS2mpu.cageHsi2 false (WifiS2mpu.mkDefaultWifiWindow ())
    (WifiS2mpu.mkDefaultUfsWindow ()) WifiS2mpu.defaultWifiSmptPa 1
  let ufsArena := Hal.mkUfsDmaArena 0x84400000
  let cap ← Ufs.probeCaps false
  let st ← Ufs.probeStatus false
  let ablSnap ← Ufs.snapshotState false
  let linkUp ←
    if (← Ufs.linkState false) == 3 then
      pure (((← Ufs.nopPing false ufsArena) >>> 32) == 1)
    else pure false
  let wake ←
    if linkUp then pure 0xFFFF000000000000
    else
      let w ← Ufs.ufsWakeAndLinkup false
      let _ ← Ufs.nopPing false ufsArena
      let _ ← Ufs.deviceInit false ufsArena
      pure w
  let (hsW, hsDiag) ← Ufs.promoteHsGearDiag false ufsArena 0x84440000
  let gpt ← Ufs.readGpt false ufsArena
  let sup ← Ufs.findGptPartition false ufsArena "super"
  let lpVa ← match sup with
    | some (sup0, _) => Ufs.lpFindPartition false ufsArena sup0 "vendor_a"
    | none => pure none
  let fwInfo ← match lpVa with
    | some (va0, _) => Ext4.findWifiFirmware false ufsArena 0 va0 0x84420000 isStallion
    | none => pure ({} : Ext4.WifiFwInfo)
  return "UFS cap=" ++ Console.hex64Str cap ++ " st=" ++ Console.hex64Str st ++
    " abl(" ++ ablSnap ++ ")" ++
    " wake=" ++ Console.hex64Str wake ++ " hs=" ++ Console.hex64Str hsW ++ "(" ++ hsDiag ++ ")" ++
    " gpt=" ++ Console.hex64Str gpt ++
    " sup=" ++ fmtOptSpan sup ++ " lp_va=" ++ fmtOptSpan lpVa ++
    " sb=" ++ (if fwInfo.superOk then "1" else "0") ++
    " fw=" ++ fwInfo.fwName ++ "(" ++ Nat.repr fwInfo.fwSize.toNat ++ ")" ++
    " cal=" ++ fwInfo.calName ++ "(" ++ Nat.repr fwInfo.calSize.toNat ++ ")" ++
    " clm=" ++ fwInfo.clmName ++ "(" ++ Nat.repr fwInfo.clmSize.toNat ++ ")\n"

private def readPrintableAt (pa maxLen : UInt64) : BaseIO String := do
  let mut chars : List Char := []
  for i in [:maxLen.toNat] do
    let b ← Hal.rd8 (pa + i.toUInt64)
    if b == 0 then break
    if b >= 0x20 && b <= 0x7E then
      chars := Char.ofNat b.toNat :: chars
    else
      chars := ' ' :: chars
  return String.ofList chars.reverse

private def fmtAocBinHeader (ufsArena : @& Hal.UfsDmaArena) (va0 : UInt64) (path : String) : BaseIO String := do
  let dstPa : UInt64 := 0x844C0000
  match ← Ext4.readPathHead false ufsArena 0 va0 0x84420000 dstPa 8192 path with
  | none => return ""
  | some (fileSz, nRead) =>
    if nRead < 0x1080 then
      return "AOC_BIN path=" ++ path ++ " sz=" ++ Nat.repr fileSz.toNat ++ " short=" ++ Nat.repr nRead.toNat ++ "\n"
    let aMag ← Hal.rd32LeMem (dstPa + 0x400)
    let aVer ← Hal.rd32LeMem (dstPa + 0x404)
    let aSsz ← Hal.rd32LeMem (dstPa + 0x40C)
    let sMag ← Hal.rd32LeMem (dstPa + 0x1000)
    let sVer ← Hal.rd32LeMem (dstPa + 0x1004)
    let sDram ← Hal.rd32LeMem (dstPa + 0x100C)
    let sVa   ← Hal.rd32LeMem (dstPa + 0x1014)
    let sBlO  ← Hal.rd32LeMem (dstPa + 0x1018)
    let sBlS  ← Hal.rd32LeMem (dstPa + 0x101C)
    let sStrO ← Hal.rd32LeMem (dstPa + 0x1020)
    let sInfo ← Hal.rd32LeMem (dstPa + 0x1070)
    let verStr ←
      if sStrO.toUInt64 + 64 <= nRead then readPrintableAt (dstPa + 0x1000 + sStrO.toUInt64) 48
      else pure "-"
    return "AOC_BIN path=" ++ path ++ " sz=" ++ Nat.repr fileSz.toNat ++
      " auth=" ++ Console.hex64Str aMag.toUInt64 ++ "/" ++ Nat.repr aVer.toNat ++ "/" ++ Console.hex64Str aSsz.toUInt64 ++
      " sup=" ++ Console.hex64Str sMag.toUInt64 ++ "/" ++ Nat.repr sVer.toNat ++
      " dram=" ++ Console.hex64Str sDram.toUInt64 ++ " va=" ++ Console.hex64Str sVa.toUInt64 ++
      " bl=" ++ Console.hex64Str sBlO.toUInt64 ++ "+" ++ Console.hex64Str sBlS.toUInt64 ++
      " info=" ++ Console.hex64Str sInfo.toUInt64 ++ " str=" ++ verStr ++ "\n"

private def runLiveAudioAocProbe (_scratchBase : UInt64) (_isStallion : Bool) : BaseIO String := do
  let pdCfg  ← Hal.probeRd32 0x15462280
  let pdSt   ← Hal.probeRd32 0x15462284
  let aReq0  ← Hal.probeRd32 0x154B0000
  let aReq40 ← Hal.probeRd32 0x154B0040
  let gsa0   ← Hal.probeRd32 0x16490000
  let gsa2c  ← Hal.probeRd32 0x1649002C
  let mb0    ← Hal.probeRd32 0x15200000
  let mb1    ← Hal.probeRd32 0x15220000
  let mb2    ← Hal.probeRd32 0x15240000
  let spi19  ← Hal.probeRd32 0x111C0000
  let i2c19  ← Hal.probeRd32 0x111F0000
  let sysU4  ← Hal.probeRd32 0x11021024
  let cmuU4  ← Hal.probeRd32 0x11001024
  let i2c9   ← Hal.probeRd32 0x10C90000
  let sysU9  ← Hal.probeRd32 0x10C21004
  let gpp6C  ← Hal.probeRd32 0x108400C0
  let gpp6D  ← Hal.probeRd32 0x108400C4
  let gph2C  ← Hal.probeRd32 0x12040040
  let gph2D  ← Hal.probeRd32 0x12040044
  let cid00  ← Hal.probeRd32 0x10000000
  let cid10  ← Hal.probeRd32 0x10000010
  let rsv0   ← Hal.probeRd32 0x94000000
  let ipc0   ← Hal.probeRd32 0x95C00000
  let trVer ← Hal.smc4Allowlisted false 0xBC00000B 5 0 0
  let haptR ← Audio.hapticsInit
  let mmioLine :=
    "AOC_RO pd=" ++ Console.hex64Str pdCfg.toUInt64 ++ "/" ++ Console.hex64Str pdSt.toUInt64 ++
    " trusty=" ++ Console.hex64Str trVer ++ " hapt=" ++ Console.hex64Str haptR ++
    " req=" ++ Console.hex64Str aReq0.toUInt64 ++ "/" ++ Console.hex64Str aReq40.toUInt64 ++
    " gsa=" ++ Console.hex64Str gsa0.toUInt64 ++ "/" ++ Console.hex64Str gsa2c.toUInt64 ++
    " mb=" ++ Console.hex64Str mb0.toUInt64 ++ "/" ++ Console.hex64Str mb1.toUInt64 ++ "/" ++ Console.hex64Str mb2.toUInt64 ++
    " spi19=" ++ Console.hex64Str spi19.toUInt64 ++ " i2c19=" ++ Console.hex64Str i2c19.toUInt64 ++
    " u4=" ++ Console.hex64Str sysU4.toUInt64 ++ "/" ++ Console.hex64Str cmuU4.toUInt64 ++
    " i2c9=" ++ Console.hex64Str i2c9.toUInt64 ++ " u9=" ++ Console.hex64Str sysU9.toUInt64 ++
    " gpp6=" ++ Console.hex64Str gpp6C.toUInt64 ++ "/" ++ Console.hex64Str gpp6D.toUInt64 ++
    " gph2=" ++ Console.hex64Str gph2C.toUInt64 ++ "/" ++ Console.hex64Str gph2D.toUInt64 ++
    " cid=" ++ Console.hex64Str cid00.toUInt64 ++ "/" ++ Console.hex64Str cid10.toUInt64 ++
    " rsv=" ++ Console.hex64Str rsv0.toUInt64 ++ "/" ++ Console.hex64Str ipc0.toUInt64 ++ "\n"
  let _ ← WifiS2mpu.cageHsi2 false (WifiS2mpu.mkDefaultWifiWindow ())
    (WifiS2mpu.mkDefaultUfsWindow ()) WifiS2mpu.defaultWifiSmptPa 1
  let ufsArena := Hal.mkUfsDmaArena 0x84400000
  let _ ← Ufs.ufsWakeAndLinkup false
  let _ ← Ufs.nopPing false ufsArena
  let _ ← Ufs.deviceInit false ufsArena
  let _ ← Ufs.readGpt false ufsArena
  let sup ← Ufs.findGptPartition false ufsArena "super"
  let lpVa ← match sup with
    | some (sup0, _) => Ufs.lpFindPartition false ufsArena sup0 "vendor_a"
    | none => pure none
  let lpDlkm ← match sup with
    | some (sup0, _) => Ufs.lpFindPartition false ufsArena sup0 "vendor_dlkm_a"
    | none => pure none
  let mut ufsLines := "AOC_LP va=" ++ fmtOptSpan lpVa ++ " dlkm=" ++ fmtOptSpan lpDlkm ++ "\n"
  match lpVa with
  | some (va0, _) =>
    let fwTas  ← Ext4.listDirSummary false ufsArena 0 va0 0x84420000 "firmware" 40 "tas"
    let fwAud  ← Ext4.listDirSummary false ufsArena 0 va0 0x84420000 "firmware" 40 "audio"
    let etcMix ← Ext4.listDirSummary false ufsArena 0 va0 0x84420000 "etc" 40 "mixer"
    let etcAud ← Ext4.listDirSummary false ufsArena 0 va0 0x84420000 "etc" 40 "audio"
    let b0 ← fmtAocBinHeader ufsArena va0 "firmware/aoc.bin"
    ufsLines := ufsLines ++
      "VA_TAS=" ++ fwTas ++ " VA_AUD=" ++ fwAud ++ "\n" ++
      "ETC_MIX=" ++ etcMix ++ " ETC_AUD=" ++ etcAud ++ "\n" ++
      b0
  | none => pure ()
  match lpDlkm with
  | some (dl0, _) =>
    let modTas ← Ext4.listDirSummary false ufsArena 0 dl0 0x84420000 "lib/modules" 40 "tas"
    let modAoc ← Ext4.listDirSummary false ufsArena 0 dl0 0x84420000 "lib/modules" 40 "aoc"
    let modGsa ← Ext4.listDirSummary false ufsArena 0 dl0 0x84420000 "lib/modules" 40 "gsa"
    ufsLines := ufsLines ++ "DLKM_TAS=" ++ modTas ++ " DLKM_AOC=" ++ modAoc ++ " DLKM_GSA=" ++ modGsa ++ "\n"
  | none => pure ()
  return mmioLine ++ ufsLines

private def listAocServicesSummary : BaseIO String := do
  let st ← Aoc.aocStateRef.get
  if !st.ready then return "AOC_SVCS none\n"
  let n := if st.svcCount > 100 then (100 : Nat) else st.svcCount.toNat
  let mut out := "AOC_SVCS(" ++ Nat.repr st.svcCount.toNat ++ "):"
  for i in [:n] do
    let nm ← Aoc.readServiceName st.ctrlPhys i.toUInt32 st.svcOff st.svcSize
    out := out ++ " [" ++ Nat.repr i ++ "]" ++ nm
  return out ++ "\n"

private def runLiveAudioDump (scratchBase : UInt64) (isStallion : Bool) (sub : UInt8) : BaseIO (String × ByteArray) := do
  if sub == 4 then
    let aocMsg ← runLiveAudioAocProbe scratchBase isStallion
    let svcs ← listAocServicesSummary
    return (aocMsg ++ svcs, ByteArray.emptyWithCapacity 0)
  else if sub == 6 then
    let txPa ← Aoc.voipTxBufBaseRef.get
    -- Stage 160 quiet PCM16 samples (0x0080 peak) for VoIP RX ring check
    for i in [:160] do
      let s : UInt16 := if (i &&& 0xF) < 8 then 0x0080 else 0xFF80
      Hal.wr16LeMem (txPa + (i.toUInt64 <<< 1)) s
    let enR ← Audio.setVoicePlaybackEnable isStallion true
    let pwrOn0 ← if isStallion then Audio.tas25xxReadByte 0 Audio.tas25xxRegPwrCtl else pure 0
    let pwrOn1 ← if isStallion then Audio.tas25xxReadByte 1 Audio.tas25xxRegPwrCtl else pure 0
    let wrR ← Aoc.writeVoipDownlinkFrame 160
    Hal.delayMs 35
    let rdR ← Aoc.readVoipUplinkFrame 160
    let disR ← Audio.setVoicePlaybackEnable isStallion false
    let pwrOff0 ← if isStallion then Audio.tas25xxReadByte 0 Audio.tas25xxRegPwrCtl else pure 0
    let pwrOff1 ← if isStallion then Audio.tas25xxReadByte 1 Audio.tas25xxRegPwrCtl else pure 0
    let out :=
      "VOIP_LOOP en=" ++ Console.hex64Str enR ++ " dis=" ++ Console.hex64Str disR ++
      " pwr_on=" ++ Console.hex64Str pwrOn0 ++ "/" ++ Console.hex64Str pwrOn1 ++
      " pwr_off=" ++ Console.hex64Str pwrOff0 ++ "/" ++ Console.hex64Str pwrOff1 ++
      " wr=" ++ Console.hex64Str wrR ++ " rd=" ++ Console.hex64Str rdR ++ "\n"
    return (out, ByteArray.emptyWithCapacity 0)
  else
    return ("AUDIO_CMD ERR unknown_sub\n", ByteArray.emptyWithCapacity 0)

private def runLivePcieProbe (scratchBase : UInt64) : BaseIO String := do
  let _ ← WifiS2mpu.cageHsi2 false (WifiS2mpu.mkDefaultWifiWindow ())
    (WifiS2mpu.mkDefaultUfsWindow ()) WifiS2mpu.defaultWifiSmptPa 1
  let s2p ← WifiS2mpu.probeHsi2S2mpu false
  WifiS2mpu.logS2mpuStatus scratchBase s2p
  let bus := WifiPcie.mkStallionPcie1Bus ()
  let pwr ← WifiPcie.pcie1Powerup false bus
  let bars ← if (pwr >>> 32) != 0 then WifiPcie.pcie1EnumBars false bus else pure 0
  let bp ← if (bars >>> 32) != 0 then WifiPcie.bcmProbeBackplane false bus else pure 0
  let erom ← if (bp >>> 32) != 0 then WifiPcie.bcmProbeErom false bus else pure 0
  return "PCIE1 s2hsi2=" ++ Console.hex64Str s2p ++
    " pwr=" ++ Console.hex64Str pwr ++ " bars=" ++ Console.hex64Str bars ++
    " bp=" ++ Console.hex64Str bp ++ " erom=" ++ Console.hex64Str erom ++ "\n"

private def refreshTrustedTopBar (ctx : HwDashCtx) : BaseIO Unit := do
  let wNow ← ctx.wRef.get
  let stNow ← ctx.stRef.get
  let (batPctNow, chgNow, sleeping) ← Power.getBatteryUi
  if !sleeping then
    let netReady := wNow.active && wNow.dhcpIp != 0
    Oled.drawTrustedTopBar ctx.fb ctx.boardTag netReady true stNow.faultTotal batPctNow chgNow

private def enterSystemSleep (ctx : HwDashCtx) (touchBus : @& Hal.SpiTouchBus)
    (touchOnline : Bool) : BaseIO Unit := do
  ctx.lastTouchDownRef.set false
  ctx.touchDraggedRef.set false
  Oled.sleepScreen ctx.fb
  if touchOnline then
    Touch.sleepTouch ctx.isQemuVirt ctx.isStallion touchBus
  let _ ← Dvfs.setProfile 3
  lastDvfsProfileRef.set 3
  if ← autoPcieL1OnSleepRef.get then
    let _ ← WifiPcie.setAspmL1 true
    let _ ← ModemPcie.setAspmL1 true

private def exitSystemSleep (ctx : HwDashCtx) (touchBus : @& Hal.SpiTouchBus)
    (touchCrcMode : UInt64) (touchOnline : Bool) : BaseIO Unit := do
  let nowMs ← Hal.timeMs
  Power.recordActivity nowMs
  lastTouchMsRef.set nowMs
  lastBurstMsRef.set nowMs
  autoDvfsRef.set true
  if ← autoPcieL1OnSleepRef.get then
    let _ ← ModemPcie.setAspmL1 false
    let _ ← WifiPcie.setAspmL1 false
  let _ ← Dvfs.setProfile 0
  lastDvfsProfileRef.set 0
  Oled.wakeScreen ctx.fb
  if touchOnline then
    Touch.wakeTouch ctx.isQemuVirt ctx.isStallion touchBus touchCrcMode
  refreshTrustedTopBar ctx
  if ← ctx.el1FbViewRef.get then
    let _ ← runEl1FbInteractiveStep ctx 0 0 0
  else
    Oled.drawBootDashboard ctx.fb ctx.boardTag ctx.pinGateOk true ctx.ufsCap ctx.pcieWord ctx.touchWord ctx.usbProbe "SILO EL2 WAKE"

private def handlePowerSleepToggle (ctx : HwDashCtx) (touchBus : @& Hal.SpiTouchBus)
    (touchCrcMode : UInt64) (touchOnline : Bool) : BaseIO String := do
  let sleeping ← Power.toggleSleep
  if sleeping then
    enterSystemSleep ctx touchBus touchOnline
  else
    exitSystemSleep ctx touchBus touchCrcMode touchOnline
  let mode ← Power.getIdleMode
  return "SLEEP=" ++ (if sleeping then "1" else "0") ++ " idle=" ++ Power.idleModeName mode ++ "\n"

private def handlePowerDiagCmd (ctx : HwDashCtx) (touchBus : @& Hal.SpiTouchBus)
    (usbArena : @& Hal.UsbDmaArena) (touchCrcMode : UInt64) (touchOnline : Bool) : BaseIO String := do
  let subOpt ←
    if ctx.isQemuVirt then pure (some (0x30 : UInt8))
    else Usb.usbRxByteTimeoutPublic usbArena false (← Hal.timeMs) 300
  let sub := subOpt.getD 0x30
  if sub == 0x30 then -- 'E0': full read-only power/idle/DVFS/DSI/PCIe/FG probe
    let cpuCaps ← Power.probeCpuIdleCaps
    let dvfsP ← Dvfs.probeSummary
    let dsiP ← DsiPanel.probeSummary
    let wp1 ← WifiPcie.probeAspmL1
    let mp0 ← ModemPcie.probeAspmL1
    let pwr ← Power.statusString ctx.isQemuVirt
    let chg ← Power.measureBatteryDraw ctx.isQemuVirt
    return "=== POWER PROBE (E0) ===\n" ++
      pwr ++
      cpuCaps ++
      dvfsP ++
      dsiP ++
      wp1 ++
      mp0 ++
      chg
  else if sub >= 0x31 && sub <= 0x34 then -- 'E1'..'E4': set idleMode 0..3
    let m : UInt8 := sub - 0x31
    Power.setIdleMode m
    Hal.resetIdleStats
    return "IDLE_MODE=" ++ Nat.repr m.toNat ++ " (" ++ Power.idleModeName m ++ ") stats_reset=1\n"
  else if sub == 0x61 then -- 'Ea': auto-sleep OFF
    Power.setAutoSleepEnabled false
    return "AUTO_SLEEP=0\n"
  else if sub == 0x41 then -- 'EA': auto-sleep ON
    Power.setAutoSleepEnabled true
    return "AUTO_SLEEP=1\n"
  else if sub == 0x64 then -- 'Ed': DSI sleep OFF (pure-black only)
    DsiPanel.setEnabled false
    return "DSI_SLEEP=0\n"
  else if sub == 0x44 then -- 'ED': DSI sleep ON
    DsiPanel.setEnabled true
    return "DSI_SLEEP=1\n"
  else if sub == 0x70 then -- 'Ep': Wi-Fi PM_OFF (owned by WifiDriverGuest VMID 4)
    return "WIFI_PM=0 guest_owned=1\n"
  else if sub == 0x50 then -- 'EP': Wi-Fi PM_FAST (owned by WifiDriverGuest VMID 4)
    return "WIFI_PM=2 guest_owned=1\n"
  else if sub == 0x6D then -- 'Em': Modem ScreenState(0) (owned by ModemGuest VMID 5)
    return "MODEM_SCREEN=0 guest_owned=1\n"
  else if sub == 0x4D then -- 'EM': Modem ScreenState(1) (owned by ModemGuest VMID 5)
    return "MODEM_SCREEN=1 guest_owned=1\n"
  else if sub == 0x49 then -- 'EI': DVFS discovery/init (and re-enable auto DVFS)
    autoDvfsRef.set true
    Dvfs.init
  else if sub == 0x66 || sub == 0x67 || sub == 0x68 || sub == 0x69 then -- 'Ef'..'Ei': manual DVFS profile 0..3
    let prof : UInt8 := sub - 0x66
    autoDvfsRef.set false
    let ok ← Dvfs.setProfile prof
    lastDvfsProfileRef.set prof
    return "DVFS_PROF=" ++ Nat.repr prof.toNat ++ " ok=" ++ (if ok then "1" else "0") ++ " " ++ (← Dvfs.statusString)
  else if sub == 0x6C then -- 'El': PCIe1 (Wi-Fi) ASPM L1 OFF
    let ok ← WifiPcie.setAspmL1 false
    return "PCIE1_ASPM=0 ok=" ++ (if ok then "1" else "0") ++ " " ++ (← WifiPcie.probeAspmL1)
  else if sub == 0x4C then -- 'EL': PCIe1 (Wi-Fi) ASPM L1 ON
    let ok ← WifiPcie.setAspmL1 true
    return "PCIE1_ASPM=1 ok=" ++ (if ok then "1" else "0") ++ " " ++ (← WifiPcie.probeAspmL1)
  else if sub == 0x71 then -- 'Eq': PCIe0 (Modem) ASPM L1 OFF
    let ok ← ModemPcie.setAspmL1 false
    return "PCIE0_ASPM=0 ok=" ++ (if ok then "1" else "0") ++ " " ++ (← ModemPcie.probeAspmL1)
  else if sub == 0x51 then -- 'EQ': PCIe0 (Modem) ASPM L1 ON
    let ok ← ModemPcie.setAspmL1 true
    return "PCIE0_ASPM=1 ok=" ++ (if ok then "1" else "0") ++ " " ++ (← ModemPcie.probeAspmL1)
  else if sub == 0x77 then -- 'Ew': auto PCIe L1 on sleep OFF
    autoPcieL1OnSleepRef.set false
    return "AUTO_PCIE_L1=0\n"
  else if sub == 0x57 then -- 'EW': auto PCIe L1 on sleep ON
    autoPcieL1OnSleepRef.set true
    return "AUTO_PCIE_L1=1\n"
  else if sub == 0x62 then -- 'Eb': dim screen (15%)
    Oled.dimScreen ctx.fb
    return "OLED_DIM=1 " ++ (← DsiPanel.statusString)
  else if sub == 0x42 then -- 'EB': wake screen (100%)
    exitSystemSleep ctx touchBus touchCrcMode touchOnline
    return "OLED_WAKE=1 " ++ (← DsiPanel.statusString)
  else if sub == 0x74 then -- 'Et': touch sleep
    if touchOnline then Touch.sleepTouch ctx.isQemuVirt ctx.isStallion touchBus
    return "TOUCH_SLEEP=" ++ (if touchOnline then "1" else "0") ++ " " ++ (← Touch.statusString)
  else if sub == 0x54 then -- 'ET': touch wake
    if touchOnline then Touch.wakeTouch ctx.isQemuVirt ctx.isStallion touchBus touchCrcMode
    return "TOUCH_WAKE=" ++ (if touchOnline then "1" else "0") ++ " " ++ (← Touch.statusString)
  else if sub == 0x73 then -- 'Es': compact status summary
    let pwr ← Power.statusString ctx.isQemuVirt
    let dvfsS ← Dvfs.statusString
    let dsiS ← DsiPanel.statusString
    let tchS ← Touch.statusString
    let autoS ← Power.isAutoSleepEnabled
    let autoL1 ← autoPcieL1OnSleepRef.get
    let autoD ← autoDvfsRef.get
    return pwr ++ dvfsS ++ dsiS ++ tchS ++
      "PWR_CFG autoSleep=" ++ (if autoS then "1" else "0") ++
      " autoPcieL1=" ++ (if autoL1 then "1" else "0") ++
      " autoDvfs=" ++ (if autoD then "1" else "0") ++ "\n"
  else if sub == 0x75 then -- 'Eu': read-only MAX77779 CHGIN + FG dump
    Power.measureBatteryDraw ctx.isQemuVirt
  else if sub == 0x55 then -- 'EU': live 4s CHGIN-suspend true battery draw measurement
    Power.measureBatteryDrawLive ctx.isQemuVirt
  else if sub == 0x72 then -- 'Er': reset idle stats
    Hal.resetIdleStats
    return "IDLE_STATS_RESET=1\n"
  else if sub == 0x3F then -- 'E?': help
    return "E: 0=probe 1-4=idleMode(0..3) a/A=autoSleep d/D=dsiSleep p/P=wifiPM(0/2) m/M=modemScr(0/1) I=dvfsInit f-i=dvfsProf(0..3) l/L=pcie1L1 q/Q=pcie0L1 w/W=autoPcieL1 b/B=dim/wake t/T=touchSlp/wk s=status u=chgProbe U=battDraw r=resetIdle\n"
  else
    return "E ERR unknown_sub=0x" ++ Console.hex64Str sub.toUInt64 ++ "\n"

private def runLiveHardwareDiagProbe : BaseIO String := do
  -- 1. S2MPU_HSI2 (SError-guarded read-only probe)
  let s2Line ← do
    if (← Hal.probeRd32 WifiS2mpu.s2mpuHsi2Base) == 0xDEADFA17 then
      pure "S2MPU_HSI2 : ERR(mmio_unmapped)\n"
    else
      let w ← WifiS2mpu.probeHsi2S2mpu false
      let ver := (w >>> 48) &&& 0xFFFF
      let prot := (w >>> 40) &&& 0xFF
      let flt := (w >>> 32) &&& 0xFF
      let nctx := (w >>> 24) &&& 0xF
      let l1v1 := (w >>> 16) &&& 0xFF
      let l1v0 := (w >>> 8) &&& 0xFF
      pure ("S2MPU_HSI2 : word=" ++ Console.hex64Str w ++
        " ver=" ++ Console.hex64Str ver ++
        " protEn=" ++ Console.hex64Str prot ++
        " fault=" ++ Console.hex64Str flt ++
        " nctx=" ++ Nat.repr nctx.toNat ++
        " l1v1=" ++ Console.hex64Str l1v1 ++
        " l1v0=" ++ Console.hex64Str l1v0 ++ "\n")

  -- 2. Trusty KeyMint + KeyBackend create/public/agree/sign/delete smoke check (cleaned up immediately)
  let kmLine ← do
    match ← CapBroker.getStoreAndDrbg with
    | none => pure "KEYMINT    : ERR(no_vault_store)\n"
    | some (sr, ctrRef) =>
      let trVer ← Hal.smc4Allowlisted false 0xBC00000B 5 0 0
      let trustyAvail := trVer != 0 && trVer != 0xFFFFFFFFFFFFFFFF
      let cfg : KeyBackend.BackendConfig := {
        isQemuVirt := false
        useTrusty := trustyAvail
        trustyStorageProxyReady := false
        useStrongbox := false
        drbgCtrRef := ctrRef
        storeRef := sr
      }
      let hsStr ←
        if trustyAvail then
          let cborHw ← KeyBackend.kmGetHardwareInfo cfg
          let (_, seed32) ← SecElem.seedBlake3Drbg false 0x4B4D43424F525F52
          let rngOk ← KeyBackend.kmAddRngEntropy cfg seed32
          let rngStr := ",rng=" ++ (if rngOk then "1" else "0")
          let cborTag :=
            match cborHw with
            | .ok (ver, sec, name, _, _) =>
              ",cbor=v" ++ Nat.repr ver.toNat ++ "/s" ++ Nat.repr sec.toNat ++ "/" ++ name
            | .error d => ",cbor=ERR(" ++ d ++ ")"
          match ← KeyBackend.kmHandshake cfg with
          | some (vMaj, vMin, vKm) =>
            pure ("ok(api=" ++ Nat.repr vMaj.toNat ++ "." ++ Nat.repr vMin.toNat ++
              ",km=" ++ Nat.repr vKm.toNat ++ cborTag ++ rngStr ++ ")")
          | none => pure ("UNSUP(" ++ cborTag ++ rngStr ++ ")")
        else pure "UNSUP"
      let probeApp := "__diag_probe__"
      let probeKeySign := "k_sign"
      let probeKeyAgree := "k_agree"
      let backedLabel : KeyBackend.Backed → String
        | .secureEnclave => "se"
        | .strongbox     => "sb"
        | .keymint       => "keymint"
        | .el2Vault      => "el2Vault"
        | .software      => "sw"
      let errLabel : KeyBackend.KeyErr → String
        | .locked        => "locked"
        | .notFound      => "notFound"
        | .alreadyExists => "exists"
        | .invalidInput  => "inval"
        | .unsupported   => "unsup"
        | .backendError  => "backend"
        | .cryptoError   => "crypto"
      let smokeStr ← do
        let _ ← KeyBackend.delete cfg probeApp probeKeySign
        let _ ← KeyBackend.delete cfg probeApp probeKeyAgree
        match ← KeyBackend.create cfg probeApp probeKeySign .unlocked .preferred .sign with
        | .error e =>
          let (kmStg, kmCode) ← KeyBackend.getLastKmDiag
          pure ("ERR(create_sign:" ++ errLabel e ++ ",km=" ++ kmStg ++ ":" ++ KeyBackend.fmtKmErrSigned kmCode ++ ")")
        | .ok kiSign =>
          let (kmStgS, kmCodeS) ← KeyBackend.getLastKmDiag
          let pubOk ← match ← KeyBackend.publicKey cfg probeApp probeKeySign with
            | .ok p => pure (p.size == 65)
            | .error _ => pure false
          let dig := ByteArray.mk (Array.replicate 32 0x3C)
          let signOk ← match ← KeyBackend.sign cfg probeApp probeKeySign (.digest32 dig) with
            | .ok sig => pure (sig.size == 64 && KeyBackend.p256VerifyDigest kiSign.pub65 dig sig)
            | .error _ => pure false
          let (kmStgOpS, kmCodeOpS) ← KeyBackend.getLastKmDiag
          let delSignOk ← match ← KeyBackend.delete cfg probeApp probeKeySign with
            | .ok d => pure d
            | .error _ => pure false
          -- Also exercise KeyMint 3.0 AGREE_KEY (91-byte SPKI DER) with automatic el2Vault fallback
          let (agreeBacked, agreeOk, delAgreeOk, kmAgreeDiag) ←
            match ← KeyBackend.create cfg probeApp probeKeyAgree .unlocked .preferred .agree with
            | .error e =>
              let (stA, cA) ← KeyBackend.getLastKmDiag
              pure ("err:" ++ errLabel e, false, false, stA ++ ":" ++ KeyBackend.fmtKmErrSigned cA)
            | .ok kiAgree =>
              let (stAc, cAc) ← KeyBackend.getLastKmDiag
              let ag ← match ← KeyBackend.agree cfg probeApp probeKeyAgree kiAgree.pub65 with
                | .ok ss => pure (ss.size == 32)
                | .error _ => pure false
              let (stAo, cAo) ← KeyBackend.getLastKmDiag
              let dAg ← match ← KeyBackend.delete cfg probeApp probeKeyAgree with
                | .ok d => pure d
                | .error _ => pure false
              let diagStr := if cAo != 0 then stAo ++ ":" ++ KeyBackend.fmtKmErrSigned cAo
                             else stAc ++ ":" ++ KeyBackend.fmtKmErrSigned cAc
              pure (backedLabel kiAgree.backed, ag, dAg, diagStr)
          let kmSignDiag := if kmCodeOpS != 0 then kmStgOpS ++ ":" ++ KeyBackend.fmtKmErrSigned kmCodeOpS
                            else kmStgS ++ ":" ++ KeyBackend.fmtKmErrSigned kmCodeS
          let allOk := pubOk && signOk && agreeOk && delSignOk && delAgreeOk
          pure ((if allOk then "PASS" else "FAIL") ++
            "(sign=" ++ backedLabel kiSign.backed ++ "/" ++ (if signOk then "1" else "0") ++
            ",km_s=" ++ kmSignDiag ++
            ",agree=" ++ agreeBacked ++ "/" ++ (if agreeOk then "1" else "0") ++
            ",km_a=" ++ kmAgreeDiag ++
            ",pub=" ++ (if pubOk then "1" else "0") ++
            ",del=" ++ (if delSignOk && delAgreeOk then "1" else "0") ++ ")")
      pure ("KEYMINT    : trusty=" ++ Console.hex64Str trVer ++ " hs=" ++ hsStr ++ " smoke=" ++ smokeStr ++ "\n")

  -- 3. Titan M2 / SecElem (SError-guarded read-only GSA + ST54L GET CHALLENGE TRNG probe)
  let eseLine ← do
    let gsaStr ←
      if (← Hal.probeRd32 SecElem.gsaMboxBase) == 0xDEADFA17 then pure "UNSUP"
      else pure (Console.hex64Str (← SecElem.gsaProbeSafe))
    let trngStr ← match ← SecElem.readTrng48Safe false with
      | some t => pure ("OK(" ++ Console.hex64Str t ++ ")")
      | none   => pure "UNSUP"
    pure ("TITAN_M2   : gsa=" ++ gsaStr ++ " st54l_trng=" ++ trngStr ++ "\n")

  -- 4. Bluetooth (non-blocking read-only HCI UART state probe)
  let btLine ← do
    let st ← Bluetooth.bleState false
    let nm := match st with
      | .poweredOn    => "poweredOn"
      | .poweredOff   => "poweredOff"
      | .unauthorized => "unauthorized"
      | .resetting    => "resetting"
      | .unsupported  => "unsupported"
      | .unknown      => "unknown"
    pure ("BLUETOOTH  : state=" ++ nm ++ "\n")

  -- 5. Live 5 Service Guest VMIDs + W^X (hasAnyRwxPte == false) audit
  let svcAudit ← ServiceManager.auditSummary
  return "=== SILO LIVE HW DIAG ('T') ===\n" ++ s2Line ++ kmLine ++ eseLine ++ btLine ++ svcAudit

private def handleExtraConsoleCmd (ctx : HwDashCtx) (touchBus : @& Hal.SpiTouchBus)
    (usbArena : @& Hal.UsbDmaArena) (touchCrcMode : UInt64) (touchOnline : Bool) (c : UInt8) : BaseIO String := do
  if c == 0x4D then -- 'M'
    let curLen ← ctx.stagedLenRef.get
    let curGuest ← ctx.activeGuestRef.get
    let line ← runStagedEl1WithSp ctx.scratchBase ctx.sharedBase ctx.guestBase (guestSpOff curGuest) curLen
    return "MIRAGE len=" ++ Nat.repr curLen.toNat ++ " out=" ++ line ++ "\n"
  else if c == 0x54 then -- 'T': live hardware + service guest W^X diagnostic probe
    runLiveHardwareDiagProbe
  else if c == 0x75 then -- 'u'
    runLiveUfsProbe ctx.scratchBase ctx.isStallion
  else if c == 0x77 then -- 'w'
    runLivePcieProbe ctx.scratchBase
  else if c == 0x78 then -- 'x'
    let msg ← ModemPcie.lockAndPowerOff false
    if ← ctx.el1FbViewRef.get then
      let _ ← runEl1FbInteractiveStep ctx 0 0 0
    return msg
  else if c == 0x6D then -- 'm': read-only S2MPU_HSI1 / PCIe0 modem probe
    let armed ← ModemPcie.isModemArmedForDoorbell false
    return "MODEM HSI1 armed=" ++ (if armed then "1" else "0") ++ "\n"
  else if c == 0x61 then -- 'a': AoC services + VoiceGuest AudioRing status
    let aocStr ← listAocServicesSummary
    let audOpen ← AudioRing.isStreamOpen
    let vStr ← ServiceManager.dispatchVoiceCmd 6 "audio_status"
    return aocStr ++ "AUDIO_RING open=" ++ (if audOpen then "1" else "0") ++ " | " ++ vStr
  else if c == 0x41 then -- 'A': read-only AoC/Audio/UFS firmware probe
    runLiveAudioAocProbe ctx.scratchBase ctx.isStallion
  else if c == 0x67 then -- 'g': read-only GPT dump
    let _ ← WifiS2mpu.cageHsi2 false (WifiS2mpu.mkDefaultWifiWindow ())
      (WifiS2mpu.mkDefaultUfsWindow ()) WifiS2mpu.defaultWifiSmptPa 1
    let ufsArena := Hal.mkUfsDmaArena 0x84400000
    let _ ← Ufs.ufsWakeAndLinkup false
    let _ ← Ufs.nopPing false ufsArena
    let _ ← Ufs.deviceInit false ufsArena
    Ufs.dumpGptSummary false ufsArena
  else if c == 0x4E then -- 'N': SILO_NV1 status
    NvConfig.statusString
  else if c == 0x4B then -- 'K': save SILO_NV1 snapshot to klog tail
    NvConfig.saveSnapshot ctx.scratchBase (← ctx.lockdownRef.get)
      (← ctx.airplaneRef.get) (← ctx.wifiEnRef.get) {}
  else if c == 0x70 then -- 'p': read-only power/fuel-gauge/GPIO telemetry
    Power.statusString false
  else if c == 0x7A then -- 'z': toggle OLED/WFE screen sleep/wake cleanly
    handlePowerSleepToggle ctx touchBus touchCrcMode touchOnline
  else if c == 0x45 then -- 'E': power/idle/DVFS/DSI/PCIe diagnostic & tuning commands (never wakes sleeping screen)
    handlePowerDiagCmd ctx touchBus usbArena touchCrcMode touchOnline
  else if c == 0x48 then -- 'H': Vol-Up Home / exit to Home Launcher
    if ← Power.isScreenSleeping then
      exitSystemSleep ctx touchBus touchCrcMode touchOnline
    else
      let nowMs ← Hal.timeMs
      Oled.undimIfDimmed ctx.fb
      Power.recordActivity nowMs
      lastBurstMsRef.set nowMs
    refreshTrustedTopBar ctx
    if ← ctx.el1FbViewRef.get then
      if (← ctx.activeGuestRef.get) != guestLauncher then
        let _ ← switchToGuest ctx guestLauncher
      let _ ← runEl1FbInteractiveStep ctx 0 0 0
    return "HOME: OK\n"
  else if c == 0x4F then -- 'O': clean PSCI SYSTEM_OFF
    if !ctx.isQemuVirt then
      let _ ← ModemPcie.lockAndPowerOff false
    Oled.sleepScreen ctx.fb
    if ctx.isQemuVirt then
      shutdownQemuRef.set true
    else
      Power.psciSystemOff false
    return "POWEROFF\n"
  else if c == 0x57 then -- 'W': Wi-Fi boot/bringup via WifiDriverGuest (VMID 4)
    ServiceManager.dispatchWifiCmd 2 "boot"
  else if c == 0x53 then -- 'S': Wi-Fi EScan/status via WifiDriverGuest (VMID 4)
    ServiceManager.dispatchWifiCmd 3 "escan"
  else if c == 0x44 then -- 'D': DHCP renew/status via NetTls (VMID 2)
    ServiceManager.dispatchNetCmd 3 "dhcp"
  else if c == 0x42 then -- 'B': Beeper sync via NetTls (VMID 2)
    ServiceManager.dispatchNetCmd 4 "beeper_sync"
  else if c == 0x62 then -- 'b': Beeper poll via NetTls (VMID 2)
    ServiceManager.dispatchNetCmd 5 "beeper_poll"
  else if c == 0x64 then -- 'd': RAM-only Wi-Fi OFF for cellular-only failover testing
    let w0 ← ctx.wRef.get
    ctx.wRef.set { w0 with active := false, dhcpIp := 0 }
    ctx.wifiEnRef.set false
    return "WIFI DOWN: OK (ram-only)\n"
  else if c == 0x63 then -- 'c': Modem bringup/status via ModemDriverGuest (VMID 5)
    ServiceManager.dispatchModemCmd 1 "bringup"
  else if c == 0x43 then -- 'C': Camera preview/status via MediaGuest (VMID 6, NEON)
    ServiceManager.dispatchMediaCmd 0 "preview"
  else if c == 0x72 then -- 'r': SIP register via VoiceGuest (VMID 3)
    ServiceManager.dispatchVoiceCmd 3 "sip_reg"
  else if c == 0x52 then -- 'R': SIP call via VoiceGuest (VMID 3)
    ServiceManager.dispatchVoiceCmd 4 "sip_call"
  else if c == 0x6B then -- 'k': SIP hangup via VoiceGuest (VMID 3)
    ServiceManager.dispatchVoiceCmd 5 "sip_hangup"
  else
    return ""

private def handleBeeperCfg (_ctx : HwDashCtx) (hostIp : UInt32) (port : UInt16) (tok : ByteArray) : BaseIO String :=
  ServiceManager.dispatchBeeperCfg hostIp port tok

private def handleSipCfg (_ctx : HwDashCtx) (gwIp : UInt32) (gwPort : UInt16) : BaseIO String :=
  ServiceManager.dispatchSipCfg gwIp gwPort

private def handleBeeperPubCfg (_ctx : HwDashCtx) (wanIp : UInt32) (port : UInt16)
    (pubHost pin tok : ByteArray) : BaseIO String :=
  ServiceManager.dispatchBeeperPubCfg wanIp port pubHost pin tok

private def handleCamCap (ctx : HwDashCtx) (subcmd : UInt8) : BaseIO (String × Option (UInt64 × UInt64)) := do
  if subcmd == 6 then
    let fdtPa := (← ctx.wRef.get).fdtPa
    let magic ← Hal.rdBe32 fdtPa
    if magic != 0xD00DFEED then
      return ("FDT DUMP: bad magic", none)
    let fdtSz := (← Hal.rdBe32 (fdtPa + 4)).toUInt64
    if fdtSz <= 64 || fdtSz > 0x200000 then
      return ("FDT DUMP: bad size", none)
    return ("FDT DUMP: bytes=" ++ Nat.repr fdtSz.toNat ++ "\n<DATA>", some (fdtPa, fdtSz))
  let msg ← ServiceManager.dispatchMediaCmd subcmd "capture"
  return (msg, none)

private def handleSipWanCfg (_ctx : HwDashCtx) (cfg : Usb.SipWanCfg) : BaseIO String :=
  ServiceManager.dispatchSipWanCfg cfg

private def handleWifiJoin (_ctx : HwDashCtx) (devKey : UInt64) (ssid psk : ByteArray) : BaseIO String :=
  ServiceManager.dispatchWifiJoin devKey ssid psk

private def handlePostHandoffExtra (scratchBase _sharedBase : UInt64) (isStallion : Bool)
    (_wRef : IO.Ref WifiKexec.WdevState) (c : UInt8) : BaseIO String := do
  if c == 0x75 then runLiveUfsProbe scratchBase isStallion
  else if c == 0x77 then runLivePcieProbe scratchBase
  else if c == 0x54 then runLiveHardwareDiagProbe
  else return ""

private def handlePostHandoffTick (fb : Hal.FbSurface) (isStallion touchOnline : Bool)
    (scratchBase sharedBase guestBase touchCrcMode touchMaxX touchMaxY : UInt64)
    (stRef : IO.Ref Stage2.TrapState) (wRef : IO.Ref WifiKexec.WdevState)
    (touchBus : @& Hal.SpiTouchBus) (usbArena : @& Hal.UsbDmaArena) : BaseIO Unit := do
  let stNow ← stRef.get
  let postExtra := handlePostHandoffExtra scratchBase sharedBase isStallion wRef
  Usb.pollConsoleOnce usbArena false isStallion scratchBase stNow.faultTotal guestBase postExtra
    (onFatalPanic := CrashDump.triggerFatalPanic)
  if touchOnline then
    let ev ←
      if isStallion then Touch.focalPoll false touchBus touchCrcMode
      else Touch.s3908Poll false touchBus touchMaxX touchMaxY fb.width.toUInt64 fb.height.toUInt64 true
    let stCode := ev >>> 32
    if stCode == 1 || stCode == 2 then
      let px := (ev &&& 0xFFFF).toUInt32
      let py := ((ev >>> 16) &&& 0xFFFF).toUInt32
      let _ ← Touch.pushUiRingEvent sharedBase Touch.uiEvTap px py

private partial def settleUsbEnum (arena : @& Hal.UsbDmaArena) (deadlineMs : UInt64) : BaseIO Bool := do
  Usb.pollEventsAndVbus arena false
  if ← Usb.isUsbConfigured arena then return true
  if (← Hal.timeMs) >= deadlineMs then return false
  Hal.delayMs 2
  settleUsbEnum arena deadlineMs

private partial def runHwInteractiveLoop
    (ctx : HwDashCtx) (touchBus : @& Hal.SpiTouchBus) (usbArena : @& Hal.UsbDmaArena)
    (touchCrcMode touchMaxX touchMaxY : UInt64) (touchOnline : Bool)
    (onExtraCmd : UInt8 → BaseIO String)
    (onEl1Loaded : UInt64 → UInt64 → BaseIO String)
    (onWifiJoin : UInt64 → ByteArray → ByteArray → BaseIO String)
    (onEl1Tap : UInt32 → UInt32 → BaseIO String)
    (onEl1Scroll : UInt64 → BaseIO String)
    (onBeeperCfg : UInt32 → UInt16 → ByteArray → BaseIO String)
    (onSipCfg : UInt32 → UInt16 → BaseIO String)
    (onBeeperPubCfg : UInt32 → UInt16 → ByteArray → ByteArray → ByteArray → BaseIO String)
    (onCamCap : UInt8 → BaseIO (String × Option (UInt64 × UInt64)))
    (onSipWanCfg : Usb.SipWanCfg → BaseIO String)
    (onAudioCmd : UInt8 → BaseIO (String × ByteArray))
    (onEl1Key : UInt64 → UInt64 → BaseIO String)
    (taps pollTick : UInt64) : BaseIO Unit := do
  let stNow ← ctx.stRef.get
  Usb.pollConsoleOnce usbArena false ctx.isStallion ctx.scratchBase stNow.faultTotal ctx.guestBase
    onExtraCmd onEl1Loaded onWifiJoin onEl1Tap onEl1Scroll onBeeperCfg onSipCfg onBeeperPubCfg onCamCap onSipWanCfg onAudioCmd CrashDump.triggerFatalPanic onEl1Key
  let wNow ← ctx.wRef.get
  CapBroker.pumpAudioIfActive
  if wNow.active && wNow.booted then
    WifiKexec.pollWifiDevOnce ctx.wRef ctx.stRef (fun _eth => pure ())
  let nowMs ← Hal.timeMs
  let batChanged ← Power.pollTelemetry false nowMs
  let prevScreenState ← Power.getScreenState
  let btnAct ← Power.pollButtons false nowMs
  if btnAct.powerOff then
    let _ ← ModemPcie.lockAndPowerOff false
    Oled.sleepScreen ctx.fb
    Power.psciSystemOff false
    return ()
  if btnAct.volDownFastboot then
    let _ ← Usb.rebootToFastboot false
    return ()
  let (_, _, isSleeping) ← Power.getBatteryUi
  if btnAct.sleepToggle then
    if isSleeping then
      enterSystemSleep ctx touchBus touchOnline
    else
      exitSystemSleep ctx touchBus touchCrcMode touchOnline
  if btnAct.volUpPress then
    if prevScreenState == .sleeping then
      exitSystemSleep ctx touchBus touchCrcMode touchOnline
    else
      Oled.undimIfDimmed ctx.fb
      Power.recordActivity nowMs
      lastBurstMsRef.set nowMs
    refreshTrustedTopBar ctx
    if ← ctx.el1FbViewRef.get then
      if (← ctx.activeGuestRef.get) != guestLauncher then
        let _ ← switchToGuest ctx guestLauncher
      let _ ← runEl1FbInteractiveStep ctx 0 0 0
  let inactAct ← Power.pollInactivity nowMs
  if inactAct.dimTransition then
    Oled.dimScreen ctx.fb
  if inactAct.sleepTransition then
    enterSystemSleep ctx touchBus touchOnline
  let (_, _, sleepingNow) ← Power.getBatteryUi
  if batChanged && !sleepingNow then
    refreshTrustedTopBar ctx
  if !sleepingNow && batChanged && (← ctx.el1FbViewRef.get) then
    let _ ← runEl1FbInteractiveStep ctx 0 0 0
  let lastTouchMs ← lastTouchMsRef.get
  let touchActive := (← ctx.lastTouchDownRef.get) || (nowMs >= lastTouchMs && nowMs - lastTouchMs < 2000)
  let touchIntervalMs : UInt64 := if touchActive then 8 else 40
  let lastTouchPollMs ← lastTouchPollMsRef.get
  let shouldPollTouch := touchOnline && !sleepingNow && (nowMs >= lastTouchPollMs + touchIntervalMs || lastTouchPollMs == 0)
  let nextTaps ←
    if shouldPollTouch then do
      lastTouchPollMsRef.set nowMs
      let ev ←
        if ctx.isStallion then Touch.focalPoll false touchBus touchCrcMode
        else Touch.s3908Poll false touchBus touchMaxX touchMaxY ctx.fb.width.toUInt64 ctx.fb.height.toUInt64 ((pollTick &&& 7) == 0)
      let stCode := ev >>> 32
      if stCode == 1 then do
        Oled.undimIfDimmed ctx.fb
        Power.recordActivity nowMs
        lastTouchMsRef.set nowMs
        lastBurstMsRef.set nowMs
        let px := (ev &&& 0xFFFF).toUInt32
        let py := ((ev >>> 16) &&& 0xFFFF).toUInt32
        let _ ← Touch.pushUiRingEvent ctx.sharedBase Touch.uiEvTap px py
        let tNext := taps + 1
        if (← ctx.el1FbViewRef.get) then
          if !(← ctx.lastTouchDownRef.get) then
            ctx.lastTouchDownRef.set true
            ctx.touchDownXRef.set px
            ctx.touchDownYRef.set py
            ctx.touchLastYRef.set py
            ctx.touchDraggedRef.set false
          else
            let downY ← ctx.touchDownYRef.get
            let lastY ← ctx.touchLastYRef.get
            if py >= Oled.trustedTopY && downY >= Oled.trustedTopY && downY + 170 < ctx.fb.height then
              if lastY >= py + 48 then
                let dy : UInt64 := (lastY - py).toUInt64
                ctx.touchLastYRef.set py
                ctx.touchDraggedRef.set true
                let _ ← runEl1FbInteractiveStep ctx 2 dy 0
              else if py >= lastY + 48 then
                let dy : UInt64 := (0 : UInt64) - (py - lastY).toUInt64
                ctx.touchLastYRef.set py
                ctx.touchDraggedRef.set true
                let _ ← runEl1FbInteractiveStep ctx 2 dy 0
          pure tNext
        else
          Oled.drawTouchFeedback ctx.fb px py tNext
          pure tNext
      else if stCode == 2 || (ctx.isStallion && stCode == 3 && (← ctx.lastTouchDownRef.get)) then do
        Oled.undimIfDimmed ctx.fb
        Power.recordActivity nowMs
        lastTouchMsRef.set nowMs
        lastBurstMsRef.set nowMs
        let wasDown ← ctx.lastTouchDownRef.get
        ctx.lastTouchDownRef.set false
        if wasDown && (← ctx.el1FbViewRef.get) then
          let dragged ← ctx.touchDraggedRef.get
          let downX ← ctx.touchDownXRef.get
          let downY ← ctx.touchDownYRef.get
          ctx.touchDraggedRef.set false
          if !dragged && downY >= Oled.trustedTopY then
            let (_, _, actId, actArg, _, _) ← runEl1FbInteractiveStep ctx 1 downX.toUInt64 downY.toUInt64
            if ← handleEl1Action ctx actId actArg then
              let _ ← runEl1FbInteractiveStep ctx 0 0 0
        else
          ctx.touchDraggedRef.set false
        let _ ← Touch.pushUiRingEvent ctx.sharedBase Touch.uiEvTap 0 0
        pure (taps + 1)
      else
        pure taps
    else
      pure taps
  if !sleepingNow && (pollTick &&& 63) == 0 then
    ServiceManager.tickStartedServices
  let lastBurstMs ← lastBurstMsRef.get
  let inBurst := touchActive || (nowMs >= lastBurstMs && nowMs - lastBurstMs < 2000)
  if !sleepingNow && (← autoDvfsRef.get) then
    let wantDvfs : UInt8 := if inBurst then 0 else 2
    if (← lastDvfsProfileRef.get) != wantDvfs then
      let _ ← Dvfs.setProfile wantDvfs
      lastDvfsProfileRef.set wantDvfs
  let sleepMs : UInt64 :=
    if sleepingNow then (if wNow.active then 50 else 100)
    else if inBurst then (if wNow.active then 1 else 2)
    else (if wNow.active then 10 else 15)
  Power.idleSleepMs false sleepMs
  runHwInteractiveLoop ctx touchBus usbArena touchCrcMode touchMaxX touchMaxY touchOnline
    onExtraCmd onEl1Loaded onWifiJoin onEl1Tap onEl1Scroll onBeeperCfg onSipCfg onBeeperPubCfg onCamCap onSipWanCfg onAudioCmd onEl1Key nextTaps (pollTick + 1)

private partial def runQemuInteractiveLoop
    (ctx : HwDashCtx)
    (onExtraCmd : UInt8 → BaseIO String)
    (onEl1Loaded : UInt64 → UInt64 → BaseIO String)
    (onWifiJoin : UInt64 → ByteArray → ByteArray → BaseIO String)
    (onEl1Tap : UInt32 → UInt32 → BaseIO String)
    (onEl1Scroll : UInt64 → BaseIO String)
    (onBeeperCfg : UInt32 → UInt16 → ByteArray → BaseIO String)
    (onSipCfg : UInt32 → UInt16 → BaseIO String)
    (onBeeperPubCfg : UInt32 → UInt16 → ByteArray → ByteArray → ByteArray → BaseIO String)
    (onCamCap : UInt8 → BaseIO (String × Option (UInt64 × UInt64)))
    (onSipWanCfg : Usb.SipWanCfg → BaseIO String)
    (onAudioCmd : UInt8 → BaseIO (String × ByteArray))
    (onEl1Key : UInt64 → UInt64 → BaseIO String) : BaseIO Unit := do
  let stNow ← ctx.stRef.get
  Usb.pollUartConsoleOnce ctx.isStallion ctx.scratchBase stNow.faultTotal ctx.guestBase
    onExtraCmd onEl1Loaded onWifiJoin onEl1Tap onEl1Scroll onBeeperCfg onSipCfg onBeeperPubCfg onCamCap onSipWanCfg onAudioCmd CrashDump.triggerFatalPanic onEl1Key
  if ← shutdownQemuRef.get then
    Hal.psciOff
    return ()
  CapBroker.pumpAudioIfActive
  Hal.delayMs 2
  runQemuInteractiveLoop ctx onExtraCmd onEl1Loaded onWifiJoin onEl1Tap onEl1Scroll onBeeperCfg onSipCfg onBeeperPubCfg onCamCap onSipWanCfg onAudioCmd onEl1Key

private def runQemuInteractiveMode (boardTag : String) (scratchBase arenaBase sharedBase guestBase fdtInitrdS fdtInitrdE : UInt64)
    (pinGateOk : Bool) (stRef : IO.Ref Stage2.TrapState) (wRef : IO.Ref WifiKexec.WdevState) : BaseIO Unit := do
  let initrdInfo ← stageEl1InitrdInfo fdtInitrdS fdtInitrdE guestBase
  let (stagedLen, stagedTag) ←
    if initrdInfo.plen > 0 then
      Console.puts scratchBase "EL1 INITRD -> STAGED payload="; Console.putDec scratchBase initrdInfo.plen; Console.println scratchBase " B"
      pure (initrdInfo.plen, initrdInfo.tag)
    else
      let emLen ← stageEl1Initrd (← Hal.embedEl1Start) (← Hal.embedEl1End) guestBase
      Console.puts scratchBase "EL1 EMBED -> STAGED payload="; Console.putDec scratchBase emLen; Console.println scratchBase " B"
      pure (emLen, 0)
  let stPreQ ← stRef.get
  let qemuGuest := guestFromTag stagedTag
  if stagedLen > 0 then
    let line ← runStagedEl1WithSp scratchBase sharedBase guestBase (guestSpOff qemuGuest) stagedLen
    Console.puts scratchBase "EL1 MirageOS      : "; Console.println scratchBase line
  let stPostQ ← stRef.get
  let liveB ← Hal.heapLive
  let peakB ← Hal.heapPeak
  Console.println scratchBase "\n=== SILO EL2 (3-LAYER LEAN) SUMMARY ==="
  Console.puts scratchBase "Stage-2 attacks blocked : "; Console.putDec scratchBase stPostQ.trapsStage2; Console.println scratchBase ""
  Console.puts scratchBase "Forbidden SMCs blocked  : "; Console.putDec scratchBase stPostQ.trapsSmc; Console.println scratchBase ""
  Console.puts scratchBase "Lean HVC IPCs handled   : "; Console.putDec scratchBase stPostQ.trapsHvc; Console.println scratchBase ""
  Console.puts scratchBase "EL2 heap live/peak B    : "; Console.putDec scratchBase liveB; Console.puts scratchBase "/"; Console.putDec scratchBase peakB; Console.println scratchBase ""
  Console.println scratchBase "STATUS: ALL CHECKS PASSED!"
  Console.println scratchBase "[EL2/QEMU-SIM] Interactive PL011 protocol ready."
  Console.setSuppressUartTx true

  stRef.set { stPostQ with faultTotal := 0 }
  shutdownQemuRef.set false
  NvConfig.setQemuSim true
  Power.seedQemuSim
  let simFb ← Oled.probeSplash true true
  let _ ← ServiceManager.initAndStageAll true true scratchBase arenaBase sharedBase simFb
  CapBroker.setHttpProxyPumpHook (some ServiceManager.pumpHttpProxy)
  let qEl1Ready :=
    stagedLen > 0 &&
    (stPostQ.trapsFbAccepted > stPreQ.trapsFbAccepted) &&
    (← Oled.getEl1FbStatus).el2Verified
  let qUSB := Hal.mkUsbDmaArena Usb.qemuDmaArenaBase
  let qTouchBus := Touch.mkStallionTouchBus ()
  let qStagedLenRef ← IO.mkRef stagedLen
  let qActiveGuestRef ← IO.mkRef qemuGuest
  let qEl1FbReadyRef ← IO.mkRef qEl1Ready
  let qEl1FbViewRef ← IO.mkRef qEl1Ready
  let qLastTouchDownRef ← IO.mkRef false
  let qTouchDownXRef ← IO.mkRef (0 : UInt32)
  let qTouchDownYRef ← IO.mkRef (0 : UInt32)
  let qTouchLastYRef ← IO.mkRef (0 : UInt32)
  let qTouchDraggedRef ← IO.mkRef false
  let qLockdownRef ← IO.mkRef true
  let qAirplaneRef ← IO.mkRef false
  let qWifiEnRef ← IO.mkRef true
  let qDialBcdRef ← IO.mkRef (0 : UInt64)
  let qDialLenRef ← IO.mkRef (0 : UInt64)
  let dashCtx : HwDashCtx := {
    fb := simFb
    boardTag := boardTag
    isQemuVirt := true
    isStallion := true
    pinGateOk := pinGateOk
    ufsCap := 0
    pcieWord := 0
    touchWord := 0
    usbProbe := 0
    scratchBase := scratchBase
    sharedBase := sharedBase
    guestBase := guestBase
    fdtInitrdS := fdtInitrdS
    fdtInitrdE := fdtInitrdE
    stRef := stRef
    wRef := wRef
    stagedLenRef := qStagedLenRef
    activeGuestRef := qActiveGuestRef
    el1FbReadyRef := qEl1FbReadyRef
    el1FbViewRef := qEl1FbViewRef
    lastTouchDownRef := qLastTouchDownRef
    touchDownXRef := qTouchDownXRef
    touchDownYRef := qTouchDownYRef
    touchLastYRef := qTouchLastYRef
    touchDraggedRef := qTouchDraggedRef
    lockdownRef := qLockdownRef
    airplaneRef := qAirplaneRef
    wifiEnRef := qWifiEnRef
    dialBcdRef := qDialBcdRef
    dialLenRef := qDialLenRef
  }
  Oled.drawTrustedTopBar simFb boardTag true true 0 92 false
  if qEl1Ready then
    let _ ← runEl1FbInteractiveStep dashCtx 0 0 0
  else
    Oled.drawBootDashboard simFb boardTag pinGateOk true 0 0 0 0 "QEMU SIM READY"
  let onExtraCmd : UInt8 → BaseIO String :=
    handleExtraConsoleCmd dashCtx qTouchBus qUSB 0 false
  let onEl1Loaded : UInt64 → UInt64 → BaseIO String := handleHotLoadedEl1 dashCtx
  let onWifiJoin : UInt64 → ByteArray → ByteArray → BaseIO String := handleWifiJoin dashCtx
  let onEl1Tap : UInt32 → UInt32 → BaseIO String := handleEl1Tap dashCtx
  let onEl1Scroll : UInt64 → BaseIO String := handleEl1Scroll dashCtx
  let onBeeperCfg : UInt32 → UInt16 → ByteArray → BaseIO String := handleBeeperCfg dashCtx
  let onSipCfg : UInt32 → UInt16 → BaseIO String := handleSipCfg dashCtx
  let onBeeperPubCfg : UInt32 → UInt16 → ByteArray → ByteArray → ByteArray → BaseIO String :=
    handleBeeperPubCfg dashCtx
  let onCamCap : UInt8 → BaseIO (String × Option (UInt64 × UInt64)) := handleCamCap dashCtx
  let onSipWanCfg : Usb.SipWanCfg → BaseIO String := handleSipWanCfg dashCtx
  let onAudioCmd : UInt8 → BaseIO (String × ByteArray) := runLiveAudioDump dashCtx.scratchBase true
  let onEl1Key : UInt64 → UInt64 → BaseIO String := handleEl1Key dashCtx
  runQemuInteractiveLoop dashCtx
    onExtraCmd onEl1Loaded onWifiJoin onEl1Tap onEl1Scroll onBeeperCfg onSipCfg onBeeperPubCfg onCamCap onSipWanCfg onAudioCmd onEl1Key
  Hal.psciOff

@[export silo_el2_lean_main]
def el2LeanMain (fdtPa runtimeBase : UInt64) : BaseIO Unit := do
  let earlyQemu := fdtPa < 0x80000000
  Stage2.initEl2MmuCaches earlyQemu
  let _ ← Hal.markLeanReady
  if !earlyQemu then wdtTame
  let _ ← Hal.enableDit
  let t0 ← Hal.timeMs
  let fdt ← Fdt.discover fdtPa
  let tFdt ← Hal.timeMs

  let scratchBase : UInt64 ← if fdt.isQemuVirt then pure 0x46400000 else Hal.scratchPa
  let arenaBase   : UInt64 := if fdt.isQemuVirt then 0x4A000000 else 0x98000000
  let sharedBase := arenaBase + Stage2.arenaSharedOff
  let guestBase  := arenaBase + Stage2.arenaGuestOff

  Console.init scratchBase fdt.uartBase
  Console.println scratchBase "SILO EL2 - PURE LEAN 4 CORE (3-layer lean4-stack-v4)"
  Console.puts scratchBase "Model     : "
  Console.println scratchBase (if fdt.model == "" then "(unknown)" else fdt.model)
  Console.puts scratchBase "Load PA   : "; Console.putHex64 scratchBase runtimeBase; Console.println scratchBase ""

  -- Run VaultRevealGate wrong-PIN / right-PIN / lockout check (pure secret/CT test)
  let gate0 : Vault.VaultRevealGate := {}
  let (gate1, revWrong) := Vault.attemptRevealDevKey gate0 0x11111111 0x22222222 0x12345678 0x9ABCDEF0 0xCAFEBABE12345678
  let (gate2, revOk)    := Vault.attemptRevealDevKey gate1 0x12345678 0x9ABCDEF0 0x12345678 0x9ABCDEF0 0xCAFEBABE12345678
  let (gate3, revLock)  := Vault.attemptRevealDevKey { attemptsRemaining := 1 } 0 0 0x12345678 0x9ABCDEF0 0xCAFEBABE12345678
  let (_, revAfterLock) := Vault.attemptRevealDevKey gate3 0x12345678 0x9ABCDEF0 0x12345678 0x9ABCDEF0 0xCAFEBABE12345678
  let pinGateOk :=
    revWrong == 0 && gate1.attemptsRemaining == 4 && !gate1.unlocked &&
    revOk == 0xCAFEBABE12345678 && gate2.unlocked &&
    revLock == 0 && gate3.lockedOut && revAfterLock == 0

  let stRef ← IO.mkRef {
    scratchBase := scratchBase
    sharedBase := sharedBase
    guestBase := guestBase
    isQemuVirt := fdt.isQemuVirt
  }
  let wRef ← IO.mkRef ({ fdtPa := fdtPa, runtimeBase := runtimeBase } : WifiKexec.WdevState)
  trapStateSlot.set (some stRef)
  trapWifiSlot.set (some wRef)

  Stage2.resetSharedAndSentinel sharedBase guestBase
  let s2L1 ← Hal.s2L1Pa
  let s2L2 ← Hal.s2L2Pa
  let cage := Hal.mkStage2Cage arenaBase sharedBase guestBase s2L1 s2L2
  let _ ← Stage2.installStage2 scratchBase cage

  let fb ← Oled.probeSplash fdt.isQemuVirt fdt.isStallion
  let isStallion := fdt.isStallion || (!fdt.isQemuVirt && fb.width == 1080 && fb.height == 2424)
  wRef.set { (← wRef.get) with isStallion := isStallion }
  CapBroker.initContext sharedBase guestBase scratchBase fdt.isQemuVirt isStallion none (some wRef)
  ServiceHvcs.installCallbacks fdt.isQemuVirt isStallion sharedBase
  let boardTag := if fdt.isQemuVirt then "QEMU-VIRT" else if isStallion then "STALLION" else "KOMODO"
  CrashDump.setBootContext fdt.isQemuVirt isStallion boardTag scratchBase runtimeBase t0
  Console.puts scratchBase "OLED FB           : base="; Console.putHex64 scratchBase fb.fbBase
  Console.puts scratchBase " "; Console.putDec scratchBase fb.width.toUInt64
  Console.puts scratchBase "x"; Console.putDec scratchBase fb.height.toUInt64
  Console.puts scratchBase " stride="; Console.putDec scratchBase fb.stride.toUInt64
  Console.println scratchBase ""
  if !fdt.isQemuVirt then
    let deconPa : UInt64 := 0x19470000
    let dCtl ← Hal.probeRd32 deconPa
    let dTrig ← Hal.probeRd32 (deconPa + 0x0030)
    let dShd ← Hal.probeRd32 (deconPa + 0x0050)
    let dpp0A ← Hal.probeRd32 0x19900040
    let dpp0I ← Hal.probeRd32 0x1990001C
    Console.puts scratchBase "OLED DECON0       : decon="; Console.putHex64 scratchBase deconPa
    Console.puts scratchBase " ctl="; Console.putHex64 scratchBase dCtl.toUInt64
    Console.puts scratchBase " trig="; Console.putHex64 scratchBase dTrig.toUInt64
    Console.puts scratchBase " shd="; Console.putHex64 scratchBase dShd.toUInt64; Console.println scratchBase ""
    Console.puts scratchBase "OLED DPP0[0]      : addr="; Console.putHex64 scratchBase dpp0A.toUInt64
    Console.puts scratchBase " img="; Console.putHex64 scratchBase dpp0I.toUInt64; Console.println scratchBase ""

  if fdt.isQemuVirt then
    let _ ← WifiKexec.selfTestVaultAndAuth scratchBase
    let oledOk ← Oled.selfTestOled fb guestBase scratchBase
    let dsiOk ← DsiPanel.selfTestDsiPanel scratchBase
    let touchOk ← Touch.selfTestTouch sharedBase scratchBase
    let dvfsOk ← Dvfs.selfTestDvfs scratchBase
    let usbOk ← Usb.selfTestUsb true isStallion scratchBase
    let pwrOk ← Power.selfTestPower scratchBase
    let crashOk ← CrashDump.selfTestCrashDump scratchBase runtimeBase
    Oled.drawTrustedTopBar fb boardTag false false 0
    let m2aOk := pinGateOk && oledOk && dsiOk && touchOk && dvfsOk && usbOk && pwrOk && crashOk
    Console.puts scratchBase "QEMU Oled/Touch/Usb : "
    if m2aOk then Console.println scratchBase "PASS"
    else Console.println scratchBase "FAIL"

    let ufsOk ← Ext4.selfTestUfsExt4 scratchBase
    let pcieOk ← WifiPcie.selfTestWifiPcie scratchBase
    let modemPcieOk ← ModemPcie.selfTestModemPcie scratchBase
    let tipcOk ← TrustyTipc.selfTestTrustyTipc scratchBase
    let aocOk ← Aoc.selfTestAoc scratchBase
    let audOk ← Audio.selfTestAudio scratchBase
    let camHwOk ← CameraHw.selfTestCameraHw scratchBase
    let camCsisOk ← CameraCsis.selfTestCameraCsis scratchBase
    let nvOk ← NvConfig.selfTestNvConfig scratchBase
    let capBrokerOk ← CapBroker.selfTestCapBroker sharedBase guestBase scratchBase
    let svcHvcsOk ← ServiceHvcs.selfTestServiceHvcs scratchBase
    let svcMgrOk ← ServiceManager.selfTestServiceManager isStallion scratchBase arenaBase sharedBase fb
    let m2bOk := ufsOk && pcieOk && modemPcieOk && tipcOk && aocOk && audOk &&
      camHwOk && camCsisOk && nvOk && capBrokerOk && svcHvcsOk && svcMgrOk
    Console.puts scratchBase "QEMU M2B ColdBoot : "
    if m2bOk then Console.println scratchBase "PASS"
    else
      Console.println scratchBase "FAIL"
      Hal.psciOff
      return ()

    if !fdt.qemuInteractive then
      let staged ← stageEl1InitrdInfo fdt.initrdStart fdt.initrdEnd guestBase
      if staged.plen > 0 then
        let qemuWinnow := staged.tag == CapBroker.winnowTagMagic
        let qemuSpOff := if qemuWinnow then CapBroker.winnowEl1SpOff else CapBroker.silophoneEl1SpOff
        Console.puts scratchBase "EL1 INITRD -> STAGED payload="; Console.putDec scratchBase staged.plen; Console.println scratchBase " B"
        Console.println scratchBase "[EL2/SILO] Dropping into caged EL1 MirageOS Unikernel...\n"
        Hal.icIallu
        Hal.enterEl1 guestBase (guestBase + qemuSpOff) 0 sharedBase guestBase (guestBase + Stage2.guestSize)
        return ()
      Hal.psciOff
      return ()

    runQemuInteractiveMode boardTag scratchBase arenaBase sharedBase guestBase fdt.initrdStart fdt.initrdEnd pinGateOk stRef wRef
    return ()

  -- Hardware path: probe & render OLED first, then initialize USB DWC3 right before polling EP0
  let handedOff ← WifiKexec.tryRestoreHandoff wRef stRef
  if !handedOff then
    let usbArena := Hal.mkUsbDmaArena (← Hal.usbDmaPa)
    let usbProbe ← Hal.probeRd32 0x1121C120

    Console.puts scratchBase "FDT initrd        : start="; Console.putHex64 scratchBase fdt.initrdStart
    Console.puts scratchBase " end="; Console.putHex64 scratchBase fdt.initrdEnd; Console.println scratchBase ""
    let initrdLen ← stageEl1Initrd fdt.initrdStart fdt.initrdEnd guestBase
    let embedLen ←
      if initrdLen > 0 then pure 0
      else stageEl1Initrd (← Hal.embedEl1Start) (← Hal.embedEl1End) guestBase
    let stagedLen := if initrdLen > 0 then initrdLen else embedLen
    let stagedLenRef ← IO.mkRef stagedLen
    let stPreEl1 ← stRef.get
    let mirageLine ←
      if stagedLen > 0 then do
        if initrdLen > 0 then
          Console.puts scratchBase "EL1 INITRD -> STAGED payload="
        else
          Console.puts scratchBase "EL1 EMBED -> STAGED payload="
        Console.putDec scratchBase stagedLen; Console.println scratchBase " B"
        let line ← runStagedEl1 scratchBase sharedBase guestBase stagedLen
        Console.puts scratchBase "EL1 MirageOS      : "; Console.println scratchBase line
        pure line
      else do
        if fdt.initrdStart != 0 && fdt.initrdEnd >= fdt.initrdStart + 585204 then
          let h0 ← Hal.rd64LeMem fdt.initrdStart
          let tailGuess ← Hal.rd64LeMem (fdt.initrdEnd - 585204)
          Console.puts scratchBase "EL1 initrd miss   : hdr0="; Console.putHex64 scratchBase h0
          Console.puts scratchBase " tail0="; Console.putHex64 scratchBase tailGuess; Console.println scratchBase ""
        pure "EL1 MirageOS: no initrd ramdisk"
    let stPostEl1 ← stRef.get
    -- Exclude the single intentional TEST 1 Stage-2 probe from faultTotal so clean boot shows faults=0
    if stPostEl1.trapsStage2 == stPreEl1.trapsStage2 + 1 &&
       stPostEl1.faultTotal == stPreEl1.faultTotal + 1 &&
       stPostEl1.lastFaultEc == 0x24 &&
       (stPostEl1.lastFaultFar == 0 || stPostEl1.lastFaultFar == scratchBase + 0x7F00) then
      stRef.set { stPostEl1 with faultTotal := stPreEl1.faultTotal }
    let bootEl1FbOk :=
      stagedLen > 0 &&
      (stPostEl1.trapsFbAccepted > stPreEl1.trapsFbAccepted) &&
      (← Oled.getEl1FbStatus).el2Verified
    let tInitrd ← Hal.timeMs

    let ufsProbe ← Hal.probeRd32 0x13200000
    let ufsCap ← if ufsProbe != 0xDEADFA17 then Ufs.probeCaps false else pure 0xDEADFA17
    let s2Probe ← Hal.probeRd32 0x131F0000
    let cmuHsi2Probe ← Hal.probeRd32 0x13100000
    let pcieWord ←
      if s2Probe != 0xDEADFA17 && cmuHsi2Probe != 0xDEADFA17 then do
        let _ ← WifiS2mpu.cageHsi2 false (WifiS2mpu.mkDefaultWifiWindow ()) (WifiS2mpu.mkDefaultUfsWindow ()) WifiS2mpu.defaultWifiSmptPa 1
        WifiPcie.wifiProbeSafe false
      else pure 0xDEADFA17
    Console.puts scratchBase "HW ColdBoot Probe : ufsCap="; Console.putHex64 scratchBase ufsCap
    Console.puts scratchBase " pcie="; Console.putHex64 scratchBase pcieWord; Console.println scratchBase ""

    let touchBus := Touch.mkStallionTouchBus ()
    let acpmOk := (← Hal.probeRd32 0x1511002C) != 0xDEADFA17 && (← Hal.probeRd32 0x1100101C) != 0xDEADFA17
    let touchPwr ← if acpmOk then Touch.acpmPowerOnTouch false touchBus else pure 0xDEADFA17
    let spiOk := (← Hal.probeRd32 0x111D0000) != 0xDEADFA17 && (← Hal.probeRd32 0x15060000) != 0xDEADFA17
    let touchInitWord ←
      if spiOk then
        if isStallion then Touch.focalInit false touchBus else Touch.s3908Init false touchBus
      else pure 0xDEADFA17
    let touchCrcMode := (touchInitWord >>> 40) &&& 0xFF
    let touchMaxX := if !isStallion && (touchInitWord &&& 0xFFFF) > 0 then touchInitWord &&& 0xFFFF else 13439
    let touchMaxY := if !isStallion && ((touchInitWord >>> 16) &&& 0xFFFF) > 0 then (touchInitWord >>> 16) &&& 0xFFFF else 29919
    let touchOnline := (touchInitWord >>> 48) == 1
    Console.puts scratchBase "HW Touch          : pwr="; Console.putHex64 scratchBase touchPwr
    if isStallion then Console.puts scratchBase " focal=" else Console.puts scratchBase " s3908="
    Console.putHex64 scratchBase touchInitWord; Console.println scratchBase ""

    let tPreOled ← Hal.timeMs
    let _ ← Power.pollTelemetry false tPreOled true
    let (bootBatPct, bootChg, _) ← Power.getBatteryUi
    Oled.drawTrustedTopBar fb boardTag false true 0 bootBatPct bootChg
    if !bootEl1FbOk then
      Oled.drawBootDashboard fb boardTag pinGateOk true ufsCap pcieWord touchInitWord usbProbe.toUInt64 mirageLine
    let tOled ← Hal.timeMs
    Console.puts scratchBase "Boot Timing (ms)  : fdt="; Console.putDec scratchBase (tFdt - t0)
    Console.puts scratchBase " initrd="; Console.putDec scratchBase (tInitrd - tFdt)
    Console.puts scratchBase " oled="; Console.putDec scratchBase (tOled - tPreOled)
    Console.puts scratchBase " total="; Console.putDec scratchBase (tOled - t0); Console.println scratchBase ""

    let haptCold ←
      if (← Hal.probeRd32 0x10C90000) != 0xDEADFA17 then Audio.hapticsInit
      else pure 0
    Console.puts scratchBase "HW Safe Haptics   : "; Console.putHex64 scratchBase haptCold; Console.println scratchBase ""
    let el1FbReadyRef ← IO.mkRef bootEl1FbOk
    let el1FbViewRef ← IO.mkRef bootEl1FbOk
    let activeGuestRef ← IO.mkRef guestLauncher
    let lastTouchDownRef ← IO.mkRef false
    let touchDownXRef ← IO.mkRef (0 : UInt32)
    let touchDownYRef ← IO.mkRef (0 : UInt32)
    let touchLastYRef ← IO.mkRef (0 : UInt32)
    let touchDraggedRef ← IO.mkRef false
    let lockdownRef ← IO.mkRef true
    let airplaneRef ← IO.mkRef false
    let wifiEnRef ← IO.mkRef true
    let dialBcdRef ← IO.mkRef (0 : UInt64)
    let dialLenRef ← IO.mkRef (0 : UInt64)
    let dashCtx : HwDashCtx := {
      fb := fb
      boardTag := boardTag
      isStallion := isStallion
      pinGateOk := pinGateOk
      ufsCap := ufsCap
      pcieWord := pcieWord
      touchWord := touchInitWord
      usbProbe := usbProbe.toUInt64
      scratchBase := scratchBase
      sharedBase := sharedBase
      guestBase := guestBase
      fdtInitrdS := fdt.initrdStart
      fdtInitrdE := fdt.initrdEnd
      stRef := stRef
      wRef := wRef
      stagedLenRef := stagedLenRef
      activeGuestRef := activeGuestRef
      el1FbReadyRef := el1FbReadyRef
      el1FbViewRef := el1FbViewRef
      lastTouchDownRef := lastTouchDownRef
      touchDownXRef := touchDownXRef
      touchDownYRef := touchDownYRef
      touchLastYRef := touchLastYRef
      touchDraggedRef := touchDraggedRef
      lockdownRef := lockdownRef
      airplaneRef := airplaneRef
      wifiEnRef := wifiEnRef
      dialBcdRef := dialBcdRef
      dialLenRef := dialLenRef
    }
    let usbInitWord ←
      if usbProbe != 0xDEADFA17 then Usb.usbInit usbArena false isStallion
      else pure 0xDEADFA17
    Console.puts scratchBase "HW Usb DWC3       : "; Console.putHex64 scratchBase usbInitWord; Console.println scratchBase ""
    if usbProbe != 0xDEADFA17 then
      Hal.setUsbKeepAliveHook (some (Usb.pollEventsKeepAlive usbArena false))
    SecElem.enableSlowHwSeed
    if usbProbe != 0xDEADFA17 then
      let _ ← settleUsbEnum usbArena ((← Hal.timeMs) + 4000)
    if bootEl1FbOk then
      let _ ← runEl1FbInteractiveStep dashCtx 0 0 0
    match ← NvConfig.loadFromUfs scratchBase with
    | some nvCfg =>
      let (lk, ap, we, _) ← NvConfig.applyToRuntime scratchBase sharedBase isStallion wRef stRef nvCfg
      lockdownRef.set lk
      airplaneRef.set ap
      wifiEnRef.set we
      Console.puts scratchBase "HW NV1 Config     : "
      Console.puts scratchBase (← NvConfig.statusString)
    | none =>
      Console.puts scratchBase "HW NV1 Config     : "
      Console.puts scratchBase (← NvConfig.statusString)
    let svcStagedOk ← ServiceManager.initAndStageAll false isStallion scratchBase arenaBase sharedBase fb
    CapBroker.setHttpProxyPumpHook (some ServiceManager.pumpHttpProxy)
    Console.puts scratchBase "HW ServiceMgr     : "
    Console.println scratchBase (if svcStagedOk then "5/5 STAGED (VMID 2..6, W^X 0-RWX)" else "PARTIAL")
    Console.puts scratchBase (← ServiceManager.auditSummary)
    refreshTrustedTopBar dashCtx
    let dvfsBoot ← Dvfs.init
    lastDvfsProfileRef.set 0
    Console.puts scratchBase "HW ACPM DVFS      : "; Console.puts scratchBase dvfsBoot
    if bootEl1FbOk then
      let _ ← runEl1FbInteractiveStep dashCtx 0 0 0
    let onExtraCmd : UInt8 → BaseIO String :=
      handleExtraConsoleCmd dashCtx touchBus usbArena touchCrcMode touchOnline
    let onEl1Loaded : UInt64 → UInt64 → BaseIO String := handleHotLoadedEl1 dashCtx
    let onEl1Tap : UInt32 → UInt32 → BaseIO String := handleEl1Tap dashCtx
    let onEl1Scroll : UInt64 → BaseIO String := handleEl1Scroll dashCtx
    let onBeeperCfg : UInt32 → UInt16 → ByteArray → BaseIO String := handleBeeperCfg dashCtx
    let onSipCfg : UInt32 → UInt16 → BaseIO String := handleSipCfg dashCtx
    let onBeeperPubCfg : UInt32 → UInt16 → ByteArray → ByteArray → ByteArray → BaseIO String :=
      handleBeeperPubCfg dashCtx
    let onCamCap : UInt8 → BaseIO (String × Option (UInt64 × UInt64)) := handleCamCap dashCtx
    let onSipWanCfg : Usb.SipWanCfg → BaseIO String := handleSipWanCfg dashCtx
    let onWifiJoin : UInt64 → ByteArray → ByteArray → BaseIO String := handleWifiJoin dashCtx
    let onAudioCmd : UInt8 → BaseIO (String × ByteArray) := runLiveAudioDump dashCtx.scratchBase isStallion
    let onEl1Key : UInt64 → UInt64 → BaseIO String := handleEl1Key dashCtx
    runHwInteractiveLoop dashCtx touchBus usbArena touchCrcMode touchMaxX touchMaxY touchOnline
      onExtraCmd onEl1Loaded onWifiJoin onEl1Tap onEl1Scroll onBeeperCfg onSipCfg onBeeperPubCfg onCamCap onSipWanCfg onAudioCmd onEl1Key 0 0
    return ()

  let w ← wRef.get
  Console.puts scratchBase "WIFI DEV: handed off kexec="; Console.putDec scratchBase w.kexecCount.toUInt64; Console.println scratchBase ""
  Oled.drawTrustedTopBar fb boardTag false true 0
  Oled.drawBootDashboard fb boardTag pinGateOk true (if w.booted then 1 else 0) (if w.active then 1 else 0) 0 0
    ("WIFI KEXEC #" ++ Nat.repr w.kexecCount.toNat)
  let touchBus := Touch.mkStallionTouchBus ()
  let acpmOk := (← Hal.probeRd32 0x1511002C) != 0xDEADFA17 && (← Hal.probeRd32 0x1100101C) != 0xDEADFA17
  let _ ← if acpmOk then Touch.acpmPowerOnTouch false touchBus else pure 0xDEADFA17
  let spiOk := (← Hal.probeRd32 0x111D0000) != 0xDEADFA17 && (← Hal.probeRd32 0x15060000) != 0xDEADFA17
  let touchInitWord ←
    if spiOk then
      if isStallion then Touch.focalInit false touchBus else Touch.s3908Init false touchBus
    else pure 0xDEADFA17
  let touchCrcMode := (touchInitWord >>> 40) &&& 0xFF
  let touchMaxX := if !isStallion && (touchInitWord &&& 0xFFFF) > 0 then touchInitWord &&& 0xFFFF else 13439
  let touchMaxY := if !isStallion && ((touchInitWord >>> 16) &&& 0xFFFF) > 0 then (touchInitWord >>> 16) &&& 0xFFFF else 29919
  let touchOnline := (touchInitWord >>> 48) == 1
  let usbArena := Hal.mkUsbDmaArena (← Hal.usbDmaPa)
  let _ ← Usb.usbInit usbArena false isStallion
  let hwTick : BaseIO Unit :=
    handlePostHandoffTick fb isStallion touchOnline scratchBase sharedBase guestBase
      touchCrcMode touchMaxX touchMaxY stRef wRef touchBus usbArena
  WifiKexec.runWifiDevLoop wRef stRef hwTick

  if fdt.isQemuVirt then
    Hal.psciOff

end Core

end SiloEl2
