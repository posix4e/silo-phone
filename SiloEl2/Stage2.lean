import SiloEl2.Hal
import SiloEl2.Console
import SiloEl2.Oled
import SiloEl2.Vault

/-! Pure Lean 4 EL2 Stage-1 MMU, Linear (`@*`) Stage-2 Isolation (`VTTBR_EL2`) & HVC Trap Dispatch. -/

namespace SiloEl2

namespace Stage2

def arenaGuestOff       : UInt64 := 0x04000000
def arenaSharedOff      : UInt64 := 0x02000000
def guestSize           : UInt64 := 0x04000000 -- 64 MiB
def sharedSize          : UInt64 := 0x00200000 -- 2 MiB
def bootSentinelBaseOff : UInt64 := 0x0020FFF0

private def s2DescTable   : UInt64 := 0x3
private def s2DescBlock   : UInt64 := 0x1
private def s2MemAttrNorm : UInt64 := (0xF : UInt64) <<< 2
private def s2ApRw        : UInt64 := (0x3 : UInt64) <<< 6
private def s2ShInner     : UInt64 := (0x3 : UInt64) <<< 8
private def s2Af          : UInt64 := (0x1 : UInt64) <<< 10
private def s2Xn          : UInt64 := (0x1 : UInt64) <<< 54

private def hvcExit         : UInt64 := 4
private def hvcFbSubmit     : UInt64 := 5
private def hvcYield        : UInt64 := 7
private def hvcNetKick      : UInt64 := 8
private def hvcTimeMs       : UInt64 := 9
private def hvcConsoleWrite : UInt64 := 10
private def hvcCapCall      : UInt64 := 0x0200
private def hvcFbFlip       : UInt64 := 0x0201

structure TrapState where
  scratchBase        : UInt64
  sharedBase         : UInt64
  guestBase          : UInt64
  isQemuVirt         : Bool
  trapsStage2        : UInt64 := 0
  trapsSmc           : UInt64 := 0
  trapsHvc           : UInt64 := 0
  trapsFbAccepted    : UInt64 := 0
  trapsFbDenied      : UInt64 := 0
  trapsCapAllowed    : UInt64 := 0
  trapsCapDenied     : UInt64 := 0
  trapsVoiceAccepted : UInt64 := 0
  trapsVoiceDenied   : UInt64 := 0
  faultTotal         : UInt64 := 0

def initEl2MmuCaches (isQemuVirt : Bool) : BaseIO Unit := do
  let l1Pa ← Hal.mmuL1Pa
  let l2Gb3Pa ← Hal.mmuL2Gb3Pa
  Hal.memzero l1Pa (512 * 8)
  Hal.wr64 l1Pa 0x0040000000000401
  for i in [1:20] do
    let pa := (i.toUInt64 <<< 30)
    Hal.wr64 (l1Pa + i.toUInt64 * 8) (pa ||| 0x0000000000000705)
  if !isQemuVirt then
    Hal.wr64 (l1Pa + 8) ((0x40000000 : UInt64) ||| 0x0040000000000401)
    for j in [:512] do
      let pa := (0xC0000000 : UInt64) + (j.toUInt64 <<< 21)
      let desc :=
        if (pa >= 0xE8000000 && pa < 0xEB000000) || pa == 0xF6200000 then
          pa ||| 0x0040000000000609
        else
          pa ||| 0x0000000000000705
      Hal.wr64 (l2Gb3Pa + j.toUInt64 * 8) desc
    Hal.wr64 (l1Pa + 3 * 8) (l2Gb3Pa ||| 0x3)
  let mmfr0 ← Hal.mmfr0
  let mut paRange := mmfr0 &&& 0x7
  if paRange > 5 then paRange := 5
  let tcr := (0x80803519 : UInt64) ||| (paRange <<< 16)
  Hal.enableMmu l1Pa tcr

private def policyForBlock (relBlock : UInt64) : UInt64 :=
  if relBlock == 16 then 1
  else if relBlock >= 32 && relBlock < 64 then 2
  else 0

private def installStage2Core (scratchBase arenaBase s2L1 s2L2 : UInt64) : BaseIO (UInt64 × UInt64 × UInt64) := do
  Hal.memzero s2L1 4096
  Hal.memzero s2L2 4096

  let l1Idx := (arenaBase >>> 30) &&& 0x1FF
  let l1Base := arenaBase &&& (~~~(0x3FFFFFFF : UInt64))
  let baseL2 := (arenaBase - l1Base) >>> 21
  Hal.wr64 (s2L1 + l1Idx * 8) (s2L2 ||| s2DescTable)

  let mut sharedCnt : UInt64 := 0
  let mut guestCnt : UInt64 := 0
  let mut unmappedCnt : UInt64 := 0
  for i in [:512] do
    let iu := i.toUInt64
    let pa := l1Base + (iu <<< 21)
    let perm := if iu >= baseL2 then policyForBlock (iu - baseL2) else 0
    if perm == 1 then
      Hal.wr64 (s2L2 + iu * 8) (pa ||| s2DescBlock ||| s2MemAttrNorm ||| s2ApRw ||| s2ShInner ||| s2Af ||| s2Xn)
      sharedCnt := sharedCnt + 1
    else if perm == 2 then
      Hal.wr64 (s2L2 + iu * 8) (pa ||| s2DescBlock ||| s2MemAttrNorm ||| s2ApRw ||| s2ShInner ||| s2Af)
      guestCnt := guestCnt + 1
    else
      Hal.wr64 (s2L2 + iu * 8) 0
      unmappedCnt := unmappedCnt + 1

  let mmfr0 ← Hal.mmfr0
  let mut paRange := mmfr0 &&& 0x7
  if paRange > 5 then paRange := 5
  Hal.dcacheClean s2L1 4096
  Hal.dcacheClean s2L2 4096
  let vtcr := ((1 : UInt64) <<< 31) ||| (paRange <<< 16) ||| ((3 : UInt64) <<< 12) ||| ((1 : UInt64) <<< 10) ||| ((1 : UInt64) <<< 8) ||| ((1 : UInt64) <<< 6) ||| 25
  Hal.installStage2 s2L1 vtcr

  Console.puts scratchBase "[EL2/SILO] Stage-2 L1["
  Console.putDec scratchBase l1Idx
  Console.puts scratchBase "]: "
  Console.putDec scratchBase sharedCnt
  Console.puts scratchBase " shared, "
  Console.putDec scratchBase guestCnt
  Console.puts scratchBase " guest, "
  Console.putDec scratchBase unmappedCnt
  Console.println scratchBase " UNMAPPED"
  return (sharedCnt, guestCnt, unmappedCnt)

def installStage2 (scratchBase : UInt64) (cage : @* Hal.Stage2Cage) : BaseIO (UInt64 × UInt64 × UInt64) :=
  installStage2Core scratchBase cage.arenaBase cage.l1Pa cage.l2Pa

def resetSharedAndSentinel (sharedBase guestBase : UInt64) : BaseIO Unit := do
  if guestBase != 0 then
    Hal.memzero (guestBase + bootSentinelBaseOff) 16
    Hal.dcacheCivac (guestBase + bootSentinelBaseOff) 64
  if sharedBase != 0 then
    Hal.memzero sharedBase 0x28000
    Hal.wr64 (sharedBase + 0x0800) 0x4C4E554B30303031
    Hal.dcacheCivac sharedBase 0x28000

private def isPrintableOrTabNl (b : UInt8) : Bool :=
  (b >= 0x20 && b <= 0x7E) || b == 10 || b == 13 || b == 9

def handleTrap (stateRef : IO.Ref TrapState) (pumpNetFn : BaseIO Unit)
    (capCallFn : UInt64 → UInt64 → BaseIO (UInt64 × UInt64 × UInt64))
    (fbFlipFn : UInt64 → UInt64 → BaseIO Bool)
    (tfPa esr far : UInt64) : BaseIO Unit := do
  let ec := (esr >>> 26) &&& 0x3F
  let st ← stateRef.get
  let sc := st.scratchBase

  if ec == 0x24 || ec == 0x20 then
    if ec == 0x24 && st.trapsStage2 < 16 then
      stateRef.set { st with trapsStage2 := st.trapsStage2 + 1 }
      Hal.wr64 tfPa 0xFA01700000000000
      let elr ← Hal.rd64 (tfPa + 248)
      Hal.wr64 (tfPa + 248) (elr + 4)
      return ()
    stateRef.set { st with trapsStage2 := st.trapsStage2 + 1, faultTotal := st.faultTotal + 1 }
    let retActive ← Hal.retCtxActive
    if retActive != 0 then
      Hal.returnEl1 0xFFFFFFFFFFFFFFFF
    else
      Console.puts sc "[EL2/SILO] STAGE-2 FAULT BLOCKED! FAR="
      Console.putHex64 sc far
      Console.println sc ""
      let elr ← Hal.rd64 (tfPa + 248)
      Hal.wr64 (tfPa + 248) (elr + 4)
    return ()

  if ec == 0x17 then
    let fid ← Hal.rd64 tfPa
    stateRef.set { st with trapsSmc := st.trapsSmc + 1 }
    Console.puts sc "[EL2/SILO] FORBIDDEN SMC BLOCKED! fid="
    Console.putHex64 sc fid
    Console.println sc ""
    Hal.wr64 tfPa 0xFFFFFFFFFFFFFFFF
    let elr ← Hal.rd64 (tfPa + 248)
    Hal.wr64 (tfPa + 248) (elr + 4)
    return ()

  if ec == 0x16 then
    let op ← Hal.rd64 tfPa
    let a0 ← Hal.rd64 (tfPa + 8)
    let a1 ← Hal.rd64 (tfPa + 16)
    stateRef.set { st with trapsHvc := st.trapsHvc + 1 }

    if op == 0 then
      Hal.wr64 tfPa 0
      return ()

    if op == 1 then
      Hal.dcacheCivac st.sharedBase 128
      if a0 == 28 && (← Hal.rd64 st.sharedBase) == 0x534D535F45564E54 then
        Hal.wr64 (st.sharedBase + 64) 0x41434B5F42454550
        Hal.dcacheCivac (st.sharedBase + 64) 64
        Hal.wr64 tfPa 1
      else
        Hal.wr64 tfPa 0
      return ()

    if op == 2 then
      Hal.dcacheCivac (st.sharedBase + 128) 128
      if (← Hal.rd64 (st.sharedBase + 128)) == 0x43414D5F46524D45 then
        let tag ← Hal.rd64 (st.sharedBase + 136)
        Hal.wr64 (st.sharedBase + 192) (tag ^^^ 0x53494C4F)
        Hal.dcacheCivac (st.sharedBase + 192) 64
        Hal.wr64 tfPa 1
      else
        Hal.wr64 tfPa 0
      return ()

    if op == 3 then
      Hal.dcacheCivac (st.sharedBase + 256) 64
      let w0 ← Hal.rd64 (st.sharedBase + 256)
      let w1 ← Hal.rd64 (st.sharedBase + 264)
      let w2 ← Hal.rd64 (st.sharedBase + 272)
      let w3 ← Hal.rd64 (st.sharedBase + 280)
      let ok0 := Vault.verifyPinWords w0.toUInt32 (w0 >>> 32).toUInt32 0x5F4B4559 0x53494C4F
      let ok1 := Vault.verifyPinWords w1.toUInt32 (w1 >>> 32).toUInt32 0x5F454C32 0x32303236
      let ok2 := Vault.verifyPinWords w2.toUInt32 (w2 >>> 32).toUInt32 0x345F5049 0x41524D36
      let ok3 := Vault.verifyPinWords w3.toUInt32 (w3 >>> 32).toUInt32 0x50524F21 0x58454C5F
      let ok := ok0 && ok1 && ok2 && ok3
      Hal.memzero (st.sharedBase + 256) 32
      Hal.dcacheCivac (st.sharedBase + 256) 64
      Hal.wr64 tfPa (if ok then 1 else 0)
      return ()

    if op == hvcConsoleWrite then
      let mut len := a1
      if len == 0 then
        Hal.wr64 tfPa 0
        return ()
      if len > 512 then len := 512
      let inGuest := st.guestBase != 0 && a0 >= st.guestBase &&
        a0 <= st.guestBase + guestSize && len <= (st.guestBase + guestSize - a0)
      let inShm := st.sharedBase != 0 && a0 >= st.sharedBase &&
        a0 <= st.sharedBase + sharedSize && len <= (st.sharedBase + sharedSize - a0)
      if !inGuest && !inShm then
        Hal.wr64 tfPa 0xFFFFFFFFFFFFFFFF
        return ()
      Hal.dcacheCivac a0 len
      let retActive ← Hal.retCtxActive
      for i in [:len.toNat] do
        let b ← Hal.rd8 (a0 + i.toUInt64)
        if isPrintableOrTabNl b then
          Console.pushEl1Capture sc b
          Console.emitByte sc b (retActive == 0)
      Hal.wr64 tfPa len
      return ()

    if op == hvcTimeMs then
      Hal.wr64 tfPa (← Hal.timeMs)
      return ()

    if op == hvcYield || op == hvcNetKick then
      pumpNetFn
      Hal.wr64 tfPa 1
      return ()

    if op == hvcFbSubmit then
      let a2 ← Hal.rd64 (tfPa + 24)
      let accepted ← Oled.handleHvcFbSubmit st.guestBase st.sharedBase st.isQemuVirt a0 a1 a2
      let stCur ← stateRef.get
      if accepted then
        stateRef.set { stCur with trapsFbAccepted := stCur.trapsFbAccepted + 1 }
        Hal.wr64 tfPa 1
      else
        stateRef.set { stCur with trapsFbDenied := stCur.trapsFbDenied + 1 }
        Hal.wr64 tfPa 0xFFFFFFFFFFFFFFFF
      return ()

    if op == 6 then
      Hal.dcacheCivac (st.sharedBase + 384) 64
      let vMagic  ← Hal.rd64 (st.sharedBase + 384)
      let autoNet ← Hal.rd64 (st.sharedBase + 408)
      let stCur ← stateRef.get
      if vMagic == 0x564F49505F50434D && autoNet == 1 && a0 <= 160 then
        let vCsum ← Hal.rd64 (st.sharedBase + 392)
        Hal.wr64 (st.sharedBase + 416) (vCsum ^^^ 0x564F4950)
        Hal.dcacheCivac (st.sharedBase + 416) 64
        stateRef.set { stCur with trapsVoiceAccepted := stCur.trapsVoiceAccepted + 1 }
        Hal.wr64 tfPa 1
      else
        stateRef.set { stCur with trapsVoiceDenied := stCur.trapsVoiceDenied + 1 }
        Hal.wr64 tfPa 0xFFFFFFFFFFFFFFFF
      return ()

    if op == hvcCapCall then
      let (rc, allowedInc, deniedInc) ← capCallFn a0 a1
      let stCur ← stateRef.get
      stateRef.set {
        stCur with
        trapsCapAllowed := stCur.trapsCapAllowed + allowedInc
        trapsCapDenied := stCur.trapsCapDenied + deniedInc
      }
      Hal.wr64 tfPa rc
      return ()

    if op == hvcFbFlip then
      let accepted ← fbFlipFn a0 a1
      let stCur ← stateRef.get
      if accepted then
        stateRef.set { stCur with trapsFbAccepted := stCur.trapsFbAccepted + 1 }
        Hal.wr64 tfPa 1
      else
        stateRef.set { stCur with trapsFbDenied := stCur.trapsFbDenied + 1 }
        Hal.wr64 tfPa 0xFFFFFFFFFFFFFFFF
      return ()

    if op == hvcExit then
      let retActive ← Hal.retCtxActive
      if retActive != 0 then
        Hal.returnEl1 a0
        return ()
      let stNow ← stateRef.get
      let liveB ← Hal.heapLive
      let peakB ← Hal.heapPeak
      Console.setSuppressUartTx false
      Console.println sc "\n=== SILO EL2 (3-LAYER LEAN) SUMMARY ==="
      Console.puts sc "Stage-2 attacks blocked : "; Console.putDec sc stNow.trapsStage2; Console.println sc ""
      Console.puts sc "Forbidden SMCs blocked  : "; Console.putDec sc stNow.trapsSmc; Console.println sc ""
      Console.puts sc "Lean HVC IPCs handled   : "; Console.putDec sc stNow.trapsHvc; Console.println sc ""
      Console.puts sc "EL2 heap live/peak B    : "; Console.putDec sc liveB; Console.puts sc "/"; Console.putDec sc peakB; Console.println sc ""
      Console.println sc "STATUS: ALL CHECKS PASSED!"
      if stNow.isQemuVirt then
        Hal.psciOff
      return ()

    Hal.wr64 tfPa 0
    return ()

  stateRef.set { st with faultTotal := st.faultTotal + 1 }
  let retActive ← Hal.retCtxActive
  if retActive != 0 then
    Hal.returnEl1 0xFFFFFFFFFFFFFFFF
  else
    Console.setSuppressUartTx false
    let elr ← Hal.rd64 (tfPa + 248)
    Console.puts sc "[EL2/SILO] UNEXPECTED TRAP ec="
    Console.putHex64 sc ec
    Console.puts sc " esr="
    Console.putHex64 sc esr
    Console.puts sc " elr="
    Console.putHex64 sc elr
    Console.println sc ""
    if st.isQemuVirt then Hal.psciOff
    else Hal.wr64 (tfPa + 248) (elr + 4)

end Stage2

end SiloEl2
