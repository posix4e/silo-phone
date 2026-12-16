import SiloPlatform.Types
import SiloEl2.Hal
import SiloEl2.Fdt
import SiloEl2.Console
import SiloEl2.Stage2
import SiloEl2.Vault
import SiloEl2.WifiKexec
import SiloEl2.Oled
import SiloEl2.Touch
import SiloEl2.Usb
import SiloEl2.Ufs
import SiloEl2.Ext4
import SiloEl2.WifiS2mpu
import SiloEl2.WifiPcie
import SiloEl2.WifiWpa
import SiloEl2.Dhcp
import SiloEl2.WifiBoot

/-! Top-Level 3-Layer Pure Lean 4 Silo EL2 Core (`silo_el2_lean_main`, `silo_el2_lean_trap`). -/

namespace SiloEl2

namespace Core

initialize trapStateSlot : IO.Ref (Option (IO.Ref Stage2.TrapState)) ← IO.mkRef none
initialize trapWifiSlot  : IO.Ref (Option (IO.Ref WifiKexec.WdevState)) ← IO.mkRef none

private def wdtTameOne (base : UInt64) : BaseIO Unit := do
  if (← Hal.probeRd32 base) == 0xDEADFA17 then return ()
  let c ← Hal.rd32 base
  Hal.wr32 base (c &&& 0xFFFFFFDE)
  Hal.wr32 (base + 0x08) 0x0000FFFF
  Hal.wr32 (base + 0x0C) 1

private def wdtTame : BaseIO Unit := do
  wdtTameOne 0x10060000
  wdtTameOne 0x10070000

private def checkMagicAt (initrdS initrdE off guestBase : UInt64) : BaseIO UInt64 := do
  let hdr := initrdS + off
  let magic ← Hal.rd64LeMem hdr
  if magic != WifiKexec.el1FbMagic then return 0
  let plen ← Hal.rd64LeMem (hdr + 8)
  let ehash ← Hal.rd64LeMem (hdr + 16)
  let initrdLen := initrdE - initrdS
  if plen == 0 || plen > WifiKexec.kexecEl1Max || off + 64 + plen > initrdLen then return 0
  let got ← Hal.fnv1a64Mem (hdr + 64) plen.toNat
  if got != ehash then return 0
  Hal.memmove guestBase (hdr + 64) plen
  Hal.dcacheCivac guestBase plen
  return plen

private partial def scanRangeForEl1 (initrdS initrdE guestBase cur limit step : UInt64) : BaseIO UInt64 := do
  if cur > limit then return 0
  let hdr := initrdS + cur
  let hit ←
    if step == 4 && (hdr &&& 3) == 0 then
      pure ((← Hal.rd32 hdr) == 0x4F4C4953)
    else
      pure ((← Hal.rd8 hdr) == 0x53 && (← Hal.rd8 (hdr + 1)) == 0x49 &&
            (← Hal.rd8 (hdr + 2)) == 0x4C && (← Hal.rd8 (hdr + 3)) == 0x4F)
  if hit then
    let plen ← checkMagicAt initrdS initrdE cur guestBase
    if plen > 0 then return plen
  scanRangeForEl1 initrdS initrdE guestBase (cur + step) limit step

private def stageEl1Initrd (initrdS initrdE guestBase : UInt64) : BaseIO UInt64 := do
  if initrdS == 0 || initrdE <= initrdS + 64 then return 0
  let initrdLen := initrdE - initrdS
  let limit := initrdLen - 64
  -- 1. Check offset 0 first (QEMU single ramdisk)
  let headClean := if initrdLen <= 0x00100000 then initrdLen else 0x00100000
  Hal.dcacheCivac initrdS headClean
  let p0 ← checkMagicAt initrdS initrdE 0 guestBase
  if p0 > 0 then return p0
  -- 2. Scan concatenated ABL initrd tail window (up to last 1 MiB) cleanly
  let tailWin : UInt64 := if initrdLen > 0x00100000 then 0x00100000 else initrdLen
  let rawStart := initrdLen - tailWin
  let startAligned := (rawStart + 3) &&& (~~~(3 : UInt64))
  Hal.dcacheCivac (initrdS + rawStart) tailWin
  let p4 ← scanRangeForEl1 initrdS initrdE guestBase startAligned limit (if (initrdS &&& 3) == 0 then 4 else 1)
  if p4 > 0 then return p4
  -- 3. Unaligned 1-byte fallback over final 128 KiB if vendor ramdisk size wasn't 4-byte aligned
  let unalOff := if limit > 0x00020000 then limit - 0x00020000 else 0
  scanRangeForEl1 initrdS initrdE guestBase unalOff limit 1

@[export silo_el2_lean_trap]
def el2LeanTrap (tfPa esr far : UInt64) : BaseIO Unit := do
  let some stRef ← trapStateSlot.get | return ()
  let pumpFn : BaseIO Unit := do
    match ← trapWifiSlot.get with
    | some wRef => WifiKexec.pumpL2Once wRef stRef true
    | none => pure ()
  Stage2.handleTrap stRef pumpFn tfPa esr far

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

private def runStagedEl1 (scratchBase sharedBase guestBase stagedLen : UInt64) : BaseIO String := do
  if stagedLen == 0 then return "EL1 MirageOS: nothing staged"
  Console.clearEl1Capture scratchBase
  Hal.dcacheCivac guestBase stagedLen
  Hal.icIallu
  let rc ← Hal.callEl1 guestBase (guestBase + 0x00300000) 0 sharedBase guestBase (guestBase + Stage2.guestSize)
  let cap ← Console.readEl1Capture scratchBase
  let raw := match String.fromUTF8? cap with
    | some s => trimCtrlTail s
    | none => ""
  return if raw == "" then "EL1 MirageOS rc=" ++ Nat.repr rc.toNat else raw

private structure HwDashCtx where
  fb          : Hal.FbSurface
  boardTag    : String
  pinGateOk   : Bool
  ufsCap      : UInt64
  pcieWord    : UInt64
  touchWord   : UInt64
  usbProbe    : UInt64
  scratchBase : UInt64
  sharedBase  : UInt64
  guestBase   : UInt64
  stagedLenRef : IO.Ref UInt64

private def handleHotLoadedEl1 (ctx : HwDashCtx) (plen ehash : UInt64) : BaseIO String := do
  ctx.stagedLenRef.set plen
  let line ← runStagedEl1 ctx.scratchBase ctx.sharedBase ctx.guestBase plen
  Console.puts ctx.scratchBase "EL1 HOTLOAD       : "; Console.println ctx.scratchBase line
  Oled.drawBootDashboard ctx.fb ctx.boardTag ctx.pinGateOk true ctx.ufsCap ctx.pcieWord ctx.touchWord ctx.usbProbe line
  return "EL1 FB LOAD: OK plen=" ++ Nat.repr plen.toNat ++
    " hash=" ++ Console.hex64Str ehash ++ " out=" ++ line ++ "\n"

private def fmtOptSpan (opt : Option (UInt64 × UInt64)) : String :=
  match opt with
  | some (l0, l1) => Console.hex64Str l0 ++ ".." ++ Console.hex64Str l1
  | none => "none"

private def runLiveUfsProbe (scratchBase : UInt64) (isStallion : Bool) : BaseIO String := do
  let _ ← WifiS2mpu.cageHsi2 false (WifiS2mpu.mkDefaultWifiWindow ())
    (Hal.mkS2mpuWindow 0x84400000 0x00010000) (scratchBase + 0x4400) 0
  let ufsArena := Hal.mkUfsDmaArena 0x84400000
  let cap ← Ufs.probeCaps false
  let st ← Ufs.probeStatus false
  let wake ← Ufs.ufsWakeAndLinkup false
  let gpt ← Ufs.readGpt false ufsArena
  let sup ← Ufs.findGptPartition false ufsArena "super"
  let lpVa ← match sup with
    | some (sup0, _) => Ufs.lpFindPartition false ufsArena sup0 "vendor_a"
    | none => pure none
  let fwInfo ← match lpVa with
    | some (va0, _) => Ext4.findWifiFirmware false ufsArena 0 va0 0x84420000 isStallion
    | none => pure ({} : Ext4.WifiFwInfo)
  return "UFS cap=" ++ Console.hex64Str cap ++ " st=" ++ Console.hex64Str st ++
    " wake=" ++ Console.hex64Str wake ++ " gpt=" ++ Console.hex64Str gpt ++
    " sup=" ++ fmtOptSpan sup ++ " lp_va=" ++ fmtOptSpan lpVa ++
    " sb=" ++ (if fwInfo.superOk then "1" else "0") ++
    " fw=" ++ fwInfo.fwName ++ "(" ++ Nat.repr fwInfo.fwSize.toNat ++ ")" ++
    " cal=" ++ fwInfo.calName ++ "(" ++ Nat.repr fwInfo.calSize.toNat ++ ")" ++
    " clm=" ++ fwInfo.clmName ++ "(" ++ Nat.repr fwInfo.clmSize.toNat ++ ")\n"

private def runLivePcieProbe (scratchBase : UInt64) : BaseIO String := do
  let _ ← WifiS2mpu.cageHsi2 false (WifiS2mpu.mkDefaultWifiWindow ())
    (Hal.mkS2mpuWindow 0x84400000 0x00010000) (scratchBase + 0x4400) 0
  let bus := WifiPcie.mkStallionPcie1Bus ()
  let pwr ← WifiPcie.pcie1Powerup false bus
  let bars ← if (pwr >>> 32) != 0 then WifiPcie.pcie1EnumBars false bus else pure 0
  let bp ← if (bars >>> 32) != 0 then WifiPcie.bcmProbeBackplane false bus else pure 0
  let erom ← if (bp >>> 32) != 0 then WifiPcie.bcmProbeErom false bus else pure 0
  return "PCIE1 pwr=" ++ Console.hex64Str pwr ++ " bars=" ++ Console.hex64Str bars ++
    " bp=" ++ Console.hex64Str bp ++ " erom=" ++ Console.hex64Str erom ++ "\n"

private partial def runHwInteractiveLoop
    (fb : @& Hal.FbSurface) (touchBus : @& Hal.SpiTouchBus) (usbArena : @& Hal.UsbDmaArena)
    (stRef : IO.Ref Stage2.TrapState) (wRef : IO.Ref WifiKexec.WdevState)
    (scratchBase sharedBase guestBase touchCrcMode : UInt64)
    (touchOnline isStallion : Bool)
    (onExtraCmd : UInt8 → BaseIO String)
    (onEl1Loaded : UInt64 → UInt64 → BaseIO String)
    (onWifiJoin : UInt64 → ByteArray → ByteArray → BaseIO String)
    (taps : UInt64) : BaseIO Unit := do
  let stNow ← stRef.get
  Usb.pollConsoleOnce usbArena false isStallion scratchBase stNow.faultTotal guestBase onExtraCmd onEl1Loaded onWifiJoin
  let wNow ← wRef.get
  if wNow.active && wNow.booted then
    WifiKexec.pollWifiDevOnce wRef stRef
  if ← Usb.isVolDownPressed false then
    let _ ← Usb.rebootToFastboot false
    return ()
  let nextTaps ←
    if touchOnline then do
      let ev ← Touch.focalPoll false touchBus touchCrcMode
      let stCode := ev >>> 32
      if stCode == 1 || stCode == 2 then do
        let px := (ev &&& 0xFFFF).toUInt32
        let py := ((ev >>> 16) &&& 0xFFFF).toUInt32
        let _ ← Touch.pushUiRingEvent sharedBase Touch.uiEvTap px py
        let tNext := taps + 1
        if stCode == 1 then
          Oled.drawTouchFeedback fb px py tNext
        pure tNext
      else
        pure taps
    else
      pure taps
  Hal.delayMs (if wNow.active then 1 else 2)
  runHwInteractiveLoop fb touchBus usbArena stRef wRef scratchBase sharedBase guestBase touchCrcMode touchOnline isStallion onExtraCmd onEl1Loaded onWifiJoin nextTaps

@[export silo_el2_lean_main]
def el2LeanMain (fdtPa runtimeBase : UInt64) : BaseIO Unit := do
  let earlyQemu := fdtPa < 0x80000000
  Stage2.initEl2MmuCaches earlyQemu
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
  let boardTag := if fdt.isQemuVirt then "QEMU-VIRT" else if isStallion then "STALLION" else "KOMODO"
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
    let touchOk ← Touch.selfTestTouch sharedBase scratchBase
    let usbOk ← Usb.selfTestUsb true isStallion scratchBase
    Oled.drawTrustedTopBar fb boardTag false false 0
    let m2aOk := pinGateOk && oledOk && touchOk && usbOk
    Console.puts scratchBase "QEMU Oled/Touch/Usb : "
    if m2aOk then Console.println scratchBase "PASS"
    else Console.println scratchBase "FAIL"

    let ufsOk ← Ext4.selfTestUfsExt4 scratchBase
    let pcieOk ← WifiPcie.selfTestWifiPcie scratchBase
    let dhcpOk ← Dhcp.selfTestWpaDhcp scratchBase
    let m2bOk := ufsOk && pcieOk && dhcpOk
    Console.puts scratchBase "QEMU M2B ColdBoot : "
    if m2bOk then Console.println scratchBase "PASS"
    else Console.println scratchBase "FAIL"

    let stagedLen ← stageEl1Initrd fdt.initrdStart fdt.initrdEnd guestBase
    if stagedLen > 0 then
      Console.puts scratchBase "EL1 INITRD -> STAGED payload="; Console.putDec scratchBase stagedLen; Console.println scratchBase " B"
      Console.println scratchBase "[EL2/SILO] Dropping into caged EL1 MirageOS Unikernel...\n"
      Hal.icIallu
      Hal.enterEl1 guestBase (guestBase + 0x00300000) 0 sharedBase guestBase (guestBase + Stage2.guestSize)
      return ()
    Hal.psciOff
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
    let tInitrd ← Hal.timeMs

    let ufsProbe ← Hal.probeRd32 0x13200000
    let ufsCap ← if ufsProbe != 0xDEADFA17 then Ufs.probeCaps false else pure 0xDEADFA17
    let s2Probe ← Hal.probeRd32 0x131F0000
    let cmuHsi2Probe ← Hal.probeRd32 0x13100000
    let pcieWord ←
      if s2Probe != 0xDEADFA17 && cmuHsi2Probe != 0xDEADFA17 then do
        let _ ← WifiS2mpu.cageHsi2 false (WifiS2mpu.mkDefaultWifiWindow ()) (Hal.mkS2mpuWindow 0x84400000 0x00010000) (scratchBase + 0x4400) 0
        WifiPcie.wifiProbeSafe false
      else pure 0xDEADFA17
    Console.puts scratchBase "HW ColdBoot Probe : ufsCap="; Console.putHex64 scratchBase ufsCap
    Console.puts scratchBase " pcie="; Console.putHex64 scratchBase pcieWord; Console.println scratchBase ""

    let touchBus := Touch.mkStallionTouchBus ()
    let acpmOk := isStallion && (← Hal.probeRd32 0x1511002C) != 0xDEADFA17 && (← Hal.probeRd32 0x1100101C) != 0xDEADFA17
    let touchPwr ← if acpmOk then Touch.acpmPowerOnTouch false touchBus else pure 0xDEADFA17
    let spiOk := isStallion && (← Hal.probeRd32 0x111D0000) != 0xDEADFA17 && (← Hal.probeRd32 0x15060000) != 0xDEADFA17
    let touchInitWord ← if spiOk then Touch.focalInit false touchBus else pure 0xDEADFA17
    let touchCrcMode := (touchInitWord >>> 40) &&& 0xFF
    let touchOnline := (touchInitWord >>> 48) == 1
    Console.puts scratchBase "HW Touch          : pwr="; Console.putHex64 scratchBase touchPwr
    Console.puts scratchBase " focal="; Console.putHex64 scratchBase touchInitWord; Console.println scratchBase ""

    let tPreOled ← Hal.timeMs
    Oled.drawTrustedTopBar fb boardTag false true 0
    Oled.drawBootDashboard fb boardTag pinGateOk true ufsCap pcieWord touchInitWord usbProbe.toUInt64 mirageLine
    let tOled ← Hal.timeMs
    Console.puts scratchBase "Boot Timing (ms)  : fdt="; Console.putDec scratchBase (tFdt - t0)
    Console.puts scratchBase " initrd="; Console.putDec scratchBase (tInitrd - tFdt)
    Console.puts scratchBase " oled="; Console.putDec scratchBase (tOled - tPreOled)
    Console.puts scratchBase " total="; Console.putDec scratchBase (tOled - t0); Console.println scratchBase ""

    let usbInitWord ←
      if usbProbe != 0xDEADFA17 then Usb.usbInit usbArena false isStallion
      else pure 0xDEADFA17
    Console.puts scratchBase "HW Usb DWC3       : "; Console.putHex64 scratchBase usbInitWord; Console.println scratchBase ""
    let dashCtx : HwDashCtx := {
      fb := fb
      boardTag := boardTag
      pinGateOk := pinGateOk
      ufsCap := ufsCap
      pcieWord := pcieWord
      touchWord := touchInitWord
      usbProbe := usbProbe.toUInt64
      scratchBase := scratchBase
      sharedBase := sharedBase
      guestBase := guestBase
      stagedLenRef := stagedLenRef
    }
    let onExtraCmd : UInt8 → BaseIO String := fun c => do
      if c == 0x4D then -- 'M'
        let curLen ← dashCtx.stagedLenRef.get
        let line ← runStagedEl1 dashCtx.scratchBase dashCtx.sharedBase dashCtx.guestBase curLen
        return "MIRAGE len=" ++ Nat.repr curLen.toNat ++ " out=" ++ line ++ "\n"
      else if c == 0x75 then -- 'u'
        runLiveUfsProbe dashCtx.scratchBase isStallion
      else if c == 0x77 then -- 'w'
        runLivePcieProbe dashCtx.scratchBase
      else if c == 0x57 then -- 'W'
        WifiBoot.bootWifiFromUfs dashCtx.scratchBase isStallion wRef
      else if c == 0x53 then -- 'S'
        WifiBoot.scanWifiDiag wRef
      else if c == 0x44 then -- 'D'
        WifiBoot.checkLinkDiag wRef
      else
        return ""
    let onEl1Loaded : UInt64 → UInt64 → BaseIO String := handleHotLoadedEl1 dashCtx
    let onWifiJoin : UInt64 → ByteArray → ByteArray → BaseIO String := fun devKey ssid psk => do
      let msg ← WifiBoot.joinWifiAndDhcp dashCtx.scratchBase isStallion wRef stRef devKey ssid psk
      let wUp ← wRef.get
      if wUp.active && wUp.dhcpIp != 0 then
        let ipStr := "WIFI SDV1 :5111 IP=" ++
          Nat.repr ((wUp.dhcpIp >>> 24) &&& 0xFF).toNat ++ "." ++
          Nat.repr ((wUp.dhcpIp >>> 16) &&& 0xFF).toNat ++ "." ++
          Nat.repr ((wUp.dhcpIp >>> 8) &&& 0xFF).toNat ++ "." ++
          Nat.repr (wUp.dhcpIp &&& 0xFF).toNat
        Oled.drawBootDashboard dashCtx.fb dashCtx.boardTag dashCtx.pinGateOk true dashCtx.ufsCap dashCtx.pcieWord dashCtx.touchWord dashCtx.usbProbe ipStr
      return msg
    runHwInteractiveLoop dashCtx.fb touchBus usbArena stRef wRef dashCtx.scratchBase dashCtx.sharedBase dashCtx.guestBase touchCrcMode touchOnline isStallion onExtraCmd onEl1Loaded onWifiJoin 0
    return ()

  let w ← wRef.get
  Console.puts scratchBase "WIFI DEV: handed off kexec="; Console.putDec scratchBase w.kexecCount.toUInt64; Console.println scratchBase ""
  Oled.drawTrustedTopBar fb boardTag false true 0
  Oled.drawBootDashboard fb boardTag pinGateOk true (if w.booted then 1 else 0) (if w.active then 1 else 0) 0 0
    ("WIFI KEXEC #" ++ Nat.repr w.kexecCount.toNat)
  let touchBus := Touch.mkStallionTouchBus ()
  let acpmOk := isStallion && (← Hal.probeRd32 0x1511002C) != 0xDEADFA17 && (← Hal.probeRd32 0x1100101C) != 0xDEADFA17
  let _ ← if acpmOk then Touch.acpmPowerOnTouch false touchBus else pure 0xDEADFA17
  let spiOk := isStallion && (← Hal.probeRd32 0x111D0000) != 0xDEADFA17 && (← Hal.probeRd32 0x15060000) != 0xDEADFA17
  let touchInitWord ← if spiOk then Touch.focalInit false touchBus else pure 0xDEADFA17
  let touchCrcMode := (touchInitWord >>> 40) &&& 0xFF
  let touchOnline := (touchInitWord >>> 48) == 1
  let usbArena := Hal.mkUsbDmaArena (← Hal.usbDmaPa)
  let _ ← Usb.usbInit usbArena false isStallion
  let hwTick : BaseIO Unit := do
    let stNow ← stRef.get
    Usb.pollConsoleOnce usbArena false isStallion scratchBase stNow.faultTotal guestBase (fun _ => pure "") (fun _ _ => pure "")
    if touchOnline then
      let ev ← Touch.focalPoll false touchBus touchCrcMode
      let stCode := ev >>> 32
      if stCode == 1 || stCode == 2 then
        let px := (ev &&& 0xFFFF).toUInt32
        let py := ((ev >>> 16) &&& 0xFFFF).toUInt32
        let _ ← Touch.pushUiRingEvent sharedBase Touch.uiEvTap px py
  WifiKexec.runWifiDevLoop wRef stRef hwTick

  if fdt.isQemuVirt then
    Hal.psciOff

end Core

end SiloEl2
