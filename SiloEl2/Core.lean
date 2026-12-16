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

private def stageEl1Initrd (initrdS initrdE guestBase : UInt64) : BaseIO UInt64 := do
  if initrdS == 0 || initrdE <= initrdS + 64 then return 0
  let initrdLen := initrdE - initrdS
  Hal.dcacheCivac initrdS initrdLen
  let step : UInt64 := if (initrdS &&& 3) == 0 then 4 else 1
  let scanLimit := initrdLen - 64
  let mut off : UInt64 := 0
  while off <= scanLimit do
    let hdr := initrdS + off
    let magic ← Hal.rd64LeMem hdr
    if magic == WifiKexec.el1FbMagic then
      let plen ← Hal.rd64LeMem (hdr + 8)
      let ehash ← Hal.rd64LeMem (hdr + 16)
      if plen > 0 && plen <= WifiKexec.kexecEl1Max && (off + 64 + plen) <= initrdLen then
        let got ← Hal.fnv1a64Mem (hdr + 64) plen.toNat
        if got == ehash then
          Hal.memmove guestBase (hdr + 64) plen
          Hal.dcacheCivac guestBase plen
          return plen
    off := off + step
  return 0

@[export silo_el2_lean_trap]
def el2LeanTrap (tfPa esr far : UInt64) : BaseIO Unit := do
  let some stRef ← trapStateSlot.get | return ()
  let pumpFn : BaseIO Unit := do
    match ← trapWifiSlot.get with
    | some wRef => WifiKexec.pumpL2Once wRef stRef true
    | none => pure ()
  Stage2.handleTrap stRef pumpFn tfPa esr far

private partial def runHwInteractiveLoop
    (fb : @& Hal.FbSurface) (touchBus : @& Hal.SpiTouchBus) (usbArena : @& Hal.UsbDmaArena)
    (stRef : IO.Ref Stage2.TrapState) (scratchBase sharedBase touchCrcMode : UInt64)
    (touchOnline isStallion : Bool) (taps : UInt64) : BaseIO Unit := do
  let stNow ← stRef.get
  Usb.pollConsoleOnce usbArena false isStallion scratchBase stNow.faultTotal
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
  Hal.delayMs 2
  runHwInteractiveLoop fb touchBus usbArena stRef scratchBase sharedBase touchCrcMode touchOnline isStallion nextTaps

@[export silo_el2_lean_main]
def el2LeanMain (fdtPa runtimeBase : UInt64) : BaseIO Unit := do
  let fdt ← Fdt.discover fdtPa
  Stage2.initEl2MmuCaches fdt.isQemuVirt
  if !fdt.isQemuVirt then wdtTame
  let _ ← Hal.enableDit

  let scratchBase : UInt64 ← if fdt.isQemuVirt then pure 0x46400000 else Hal.scratchPa
  let arenaBase   : UInt64 := if fdt.isQemuVirt then 0x4A000000 else 0x90000000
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

  -- Hardware path: draw visible OLED dashboard FIRST before USB/Touch/UFS/PCIe1!
  Oled.drawTrustedTopBar fb boardTag false false 0
  Oled.drawBootDashboard fb boardTag pinGateOk true 0 0 0 0 "Booting EL2 + USB + MirageOS..."

  let handedOff ← WifiKexec.tryRestoreHandoff wRef stRef
  if !handedOff then
    let usbArena := Hal.mkUsbDmaArena (← Hal.usbDmaPa)
    let usbProbe ← Hal.probeRd32 0x1121C120
    let usbInitWord ←
      if usbProbe != 0xDEADFA17 then Usb.usbInit usbArena false isStallion
      else pure 0xDEADFA17
    Console.puts scratchBase "HW Usb DWC3       : "; Console.putHex64 scratchBase usbInitWord; Console.println scratchBase ""
    Usb.pollConsoleOnce usbArena false isStallion scratchBase 0

    Console.puts scratchBase "FDT initrd        : start="; Console.putHex64 scratchBase fdt.initrdStart
    Console.puts scratchBase " end="; Console.putHex64 scratchBase fdt.initrdEnd; Console.println scratchBase ""
    let stagedLen ← stageEl1Initrd fdt.initrdStart fdt.initrdEnd guestBase
    let mirageLine ←
      if stagedLen > 0 then do
        Console.puts scratchBase "EL1 INITRD -> STAGED payload="; Console.putDec scratchBase stagedLen; Console.println scratchBase " B"
        Console.clearEl1Capture scratchBase
        Hal.dcacheCivac guestBase stagedLen
        Hal.icIallu
        let rc ← Hal.callEl1 guestBase (guestBase + 0x00300000) 0 sharedBase guestBase (guestBase + Stage2.guestSize)
        let cap ← Console.readEl1Capture scratchBase
        let line := match String.fromUTF8? cap with
          | some s => if s == "" then "EL1 MirageOS rc=" ++ Nat.repr rc.toNat else s
          | none => "EL1 MirageOS rc=" ++ Nat.repr rc.toNat
        Console.puts scratchBase "EL1 MirageOS      : "; Console.println scratchBase line
        pure line
      else
        pure "EL1 MirageOS: no initrd ramdisk"

    Usb.pollConsoleOnce usbArena false isStallion scratchBase 0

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

    Usb.pollConsoleOnce usbArena false isStallion scratchBase 0

    let touchBus := Touch.mkStallionTouchBus ()
    let acpmOk := (← Hal.probeRd32 0x1511002C) != 0xDEADFA17 && (← Hal.probeRd32 0x1100101C) != 0xDEADFA17
    let touchPwr ← if acpmOk then Touch.acpmPowerOnTouch false touchBus else pure 0xDEADFA17
    let spiOk := (← Hal.probeRd32 0x111D0000) != 0xDEADFA17 && (← Hal.probeRd32 0x15060000) != 0xDEADFA17
    let touchInitWord ← if spiOk then Touch.focalInit false touchBus else pure 0xDEADFA17
    let touchCrcMode := (touchInitWord >>> 40) &&& 0xFF
    let touchOnline := (touchInitWord >>> 48) == 1
    Console.puts scratchBase "HW Touch          : pwr="; Console.putHex64 scratchBase touchPwr
    Console.puts scratchBase " focal="; Console.putHex64 scratchBase touchInitWord; Console.println scratchBase ""

    Oled.drawTrustedTopBar fb boardTag false ((usbInitWord >>> 32) != 0) 0
    Oled.drawBootDashboard fb boardTag pinGateOk true ufsCap pcieWord touchInitWord usbInitWord mirageLine
    runHwInteractiveLoop fb touchBus usbArena stRef scratchBase sharedBase touchCrcMode touchOnline isStallion 0
    return ()

  let w ← wRef.get
  Console.puts scratchBase "WIFI DEV: handed off kexec="; Console.putDec scratchBase w.kexecCount.toUInt64; Console.println scratchBase ""
  let touchBus := Touch.mkStallionTouchBus ()
  let acpmOk := (← Hal.probeRd32 0x1511002C) != 0xDEADFA17 && (← Hal.probeRd32 0x1100101C) != 0xDEADFA17
  let _ ← if acpmOk then Touch.acpmPowerOnTouch false touchBus else pure 0xDEADFA17
  let spiOk := (← Hal.probeRd32 0x111D0000) != 0xDEADFA17 && (← Hal.probeRd32 0x15060000) != 0xDEADFA17
  let touchInitWord ← if spiOk then Touch.focalInit false touchBus else pure 0xDEADFA17
  let touchCrcMode := (touchInitWord >>> 40) &&& 0xFF
  let touchOnline := (touchInitWord >>> 48) == 1
  let usbArena := Hal.mkUsbDmaArena (← Hal.usbDmaPa)
  let _ ← Usb.usbInit usbArena false isStallion
  let hwTick : BaseIO Unit := do
    let stNow ← stRef.get
    Usb.pollConsoleOnce usbArena false isStallion scratchBase stNow.faultTotal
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
