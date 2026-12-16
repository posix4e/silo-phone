import SiloEl2.Hal
import SiloEl2.Console
import SiloEl2.Ufs
import SiloEl2.Ext4
import SiloEl2.WifiS2mpu
import SiloEl2.WifiPcie

/-! Pure Lean 4 Cold-Boot Wi-Fi Firmware Loader (`UFS super -> vendor_a -> Ext4 -> BCM4383/BCM4390`). -/

namespace SiloEl2

namespace WifiBoot

private def ext4WorkPa : UInt64 := 0x84420000
private def stageBlkPa : UInt64 := 0x84430000
private def rawCalPa   : UInt64 := 0x84440000
private def nvramPa    : UInt64 := 0x84450000
private def fwSigPa    : UInt64 := 0x84460000

private partial def parseFwpkgLoop
    (ufsArena : @& Hal.UfsDmaArena) (partLba : UInt64) (sb : @& Ext4.SuperInfo)
    (fwIno left fwOff fwLen sigOff sigLen step : UInt64) : BaseIO (UInt64 × UInt64 × UInt64 × UInt64) := do
  if step == 0 || left < 8 then return (fwOff, fwLen, sigOff, sigLen)
  let nextLeft := left - 8
  let got ← Ext4.readFileRange false ufsArena 0 partLba sb fwIno nextLeft 8 stageBlkPa ext4WorkPa
  if got != 8 then return (fwOff, fwLen, sigOff, sigLen)
  let usz  := (← Hal.rd32LeMem (stageBlkPa + 0)).toUInt64
  let utyp := (← Hal.rd32LeMem (stageBlkPa + 4)).toUInt64
  if usz > nextLeft then return (fwOff, fwLen, sigOff, sigLen)
  let payOff := nextLeft - usz
  let (fwO', fwL') := if utyp == 1 then (payOff, usz) else (fwOff, fwLen)
  let (sigO', sigL') := if utyp == 2 then (payOff, usz) else (sigOff, sigLen)
  parseFwpkgLoop ufsArena partLba sb fwIno payOff fwO' fwL' sigO' sigL' (step - 1)

private def inspectFwpkg
    (ufsArena : @& Hal.UfsDmaArena) (partLba : UInt64) (sb : @& Ext4.SuperInfo)
    (fwIno fwSize : UInt64) : BaseIO (Bool × UInt64 × UInt64 × UInt64 × UInt64) := do
  if fwSize < 28 then return (false, 0, fwSize, 0, 0)
  let got ← Ext4.readFileRange false ufsArena 0 partLba sb fwIno (fwSize - 20) 20 stageBlkPa ext4WorkPa
  if got != 20 then return (false, 0, fwSize, 0, 0)
  let fver   := (← Hal.rd32LeMem (stageBlkPa + 4)).toUInt64
  let pkgLen := (← Hal.rd32LeMem (stageBlkPa + 8)).toUInt64
  let m0     := (← Hal.rd32LeMem (stageBlkPa + 12)).toUInt64
  let m1     := (← Hal.rd32LeMem (stageBlkPa + 16)).toUInt64
  if !WifiPcie.bcmFwpkgCheckHdr m0 m1 fver pkgLen fwSize then
    return (false, 0, fwSize, 0, 0)
  let (fwOff, fwLen, sigOff, sigLen) ←
    parseFwpkgLoop ufsArena partLba sb fwIno (fwSize - 20) 0 fwSize 0 0 8
  return (true, fwOff, fwLen, sigOff, sigLen)

private partial def writeChunkWordsToRam
    (bus : @& Hal.Pcie1Bus) (bpBase srcPa off byteLen : UInt64) : BaseIO Unit := do
  if off >= byteLen then return ()
  let w ← Hal.rd32LeMem (srcPa + off)
  let _ ← WifiPcie.bcmRamWrite32 false bus (bpBase + off).toUInt32 w
  writeChunkWordsToRam bus bpBase srcPa (off + 4) byteLen

private partial def streamFileToBcmRamLoop
    (ufsArena : @& Hal.UfsDmaArena) (partLba : UInt64) (sb : @& Ext4.SuperInfo)
    (bus : @& Hal.Pcie1Bus) (fwIno fileOff ramBase totalLen done : UInt64) : BaseIO UInt64 := do
  if done >= totalLen then return done
  let rem := totalLen - done
  let want := if rem <= 4096 then rem else 4096
  Hal.memzero stageBlkPa 4096
  let got ← Ext4.readFileRange false ufsArena 0 partLba sb fwIno (fileOff + done) want stageBlkPa ext4WorkPa
  if got == 0 then return done
  let aligned := WifiPcie.bcmRoundUp4 got
  writeChunkWordsToRam bus (ramBase + done) stageBlkPa 0 aligned
  streamFileToBcmRamLoop ufsArena partLba sb bus fwIno fileOff ramBase totalLen (done + got)

private partial def compactNvramLoop
    (srcPa dstPa rcal idx st outLen : UInt64) : BaseIO (UInt64 × UInt64) := do
  if idx >= rcal || outLen >= 65528 then return (st, outLen)
  let b := (← Hal.rd8 (srcPa + idx)).toUInt64
  let sr := WifiPcie.bcmNvramStep st b
  let nextOut ←
    if (sr >>> 32) != 0 then do
      Hal.wr8 (dstPa + outLen) ((sr >>> 8) &&& 0xFF).toUInt8
      pure (outLen + 1)
    else
      pure outLen
  compactNvramLoop srcPa dstPa rcal (idx + 1) (sr &&& 0xFF) nextOut

private def loadAndWriteNvram
    (ufsArena : @& Hal.UfsDmaArena) (partLba : UInt64) (sb : @& Ext4.SuperInfo)
    (bus : @& Hal.Pcie1Bus) (calIno calSize ramEnd : UInt64) : BaseIO (UInt64 × UInt64 × UInt64) := do
  if calIno == 0 || calSize == 0 || calSize > 65536 then
    return (ramEnd - 4, 0, 0)
  Hal.memzero rawCalPa 65536
  Hal.memzero nvramPa 65536
  let rcal ← Ext4.readFileRange false ufsArena 0 partLba sb calIno 0 calSize rawCalPa ext4WorkPa
  let (stFin, out0) ← compactNvramLoop rawCalPa nvramPa rcal 0 0 0
  let sf := WifiPcie.bcmNvramStep stFin 0
  let out1 ←
    if (sf >>> 32) != 0 && out0 < 65528 then do
      Hal.wr8 (nvramPa + out0) ((sf >>> 8) &&& 0xFF).toUInt8
      pure (out0 + 1)
    else
      pure out0
  let nvLen := WifiPcie.bcmRoundUp4 (out1 + 1)
  let ramTop := (ramEnd - 4) - nvLen
  writeChunkWordsToRam bus ramTop nvramPa 0 nvLen
  let nvTok := WifiPcie.bcmNvramToken nvLen
  let _ ← WifiPcie.bcmRamWrite32 false bus (ramEnd - 4).toUInt32 nvTok.toUInt32
  return (ramTop, nvLen, nvTok)

private partial def pollSharedBootState
    (bus : @& Hal.Pcie1Bus) (ramBase ramEnd : UInt64)
    (curSh : UInt32) (iters : UInt32) : BaseIO (UInt32 × UInt32 × UInt32 × UInt32 × UInt32) := do
  let tailSh ← WifiPcie.bcmRamRead32 false bus (ramEnd - 4).toUInt32
  let shAddr :=
    if tailSh.toUInt64 >= ramBase && tailSh.toUInt64 + 0x60 <= ramEnd && (tailSh &&& 3) == 0 then tailSh
    else curSh
  let flg ← WifiPcie.bcmRamRead32 false bus (shAddr + 0x00)
  let trp ← WifiPcie.bcmRamRead32 false bus (shAddr + 0x04)
  let fid ← WifiPcie.bcmRamRead32 false bus (shAddr + 0x1C)
  let ri  ← WifiPcie.bcmRamRead32 false bus (shAddr + 0x30)
  if (ri.toUInt64 >= ramBase && ri.toUInt64 < ramEnd) || (flg &&& 0x600) != 0 || iters == 0 then
    return (shAddr, flg, trp, fid, ri)
  Hal.delayMs 10
  pollSharedBootState bus ramBase ramEnd shAddr (iters - 1)

def bootWifiFromUfs (scratchBase : UInt64) (isStallion : Bool) : BaseIO String := do
  let _ ← WifiS2mpu.cageHsi2 false (WifiS2mpu.mkDefaultWifiWindow ())
    (Hal.mkS2mpuWindow 0x84400000 0x00010000) (scratchBase + 0x4400) 0
  let ufsArena := Hal.mkUfsDmaArena 0x84400000
  let wake ← Ufs.ufsWakeAndLinkup false
  let sup ← Ufs.findGptPartition false ufsArena "super"
  let va ← match sup with
    | some (sup0, _) => Ufs.lpFindPartition false ufsArena sup0 "vendor_a"
    | none => pure none
  let some (va0, _) := va
    | return "WIFI FW BOOT: ERR no_vendor_a wake=" ++ Console.hex64Str wake ++ "\n"
  let fw ← Ext4.findWifiFirmware false ufsArena 0 va0 ext4WorkPa isStallion
  if !fw.superOk || fw.fwIno == 0 then
    return "WIFI FW BOOT: ERR no_fw va=" ++ Console.hex64Str va0 ++ " fw=" ++ fw.fwName ++ "\n"

  let bus := WifiPcie.mkStallionPcie1Bus ()
  let pwr ← WifiPcie.pcie1Powerup false bus
  if (pwr >>> 32) == 0 then
    return "WIFI FW BOOT: ERR pcie1 pwr=" ++ Console.hex64Str pwr ++ "\n"
  let bars ← WifiPcie.pcie1EnumBars false bus
  let bp ← WifiPcie.bcmProbeBackplane false bus
  let _ ← WifiPcie.bcmProbeErom false bus
  let armCr4 ← WifiPcie.bcmFindCoreBase false bus WifiPcie.bcmCoreArmCr4.toUInt32
  let armFound ← if (armCr4 >>> 32) != 0 then pure armCr4 else WifiPcie.bcmFindCoreBase false bus WifiPcie.bcmCoreArmCa7.toUInt32
  let armWrap := (armFound >>> 32).toUInt32
  let pcie2Found ← WifiPcie.bcmFindCoreBase false bus WifiPcie.bcmCorePcie2.toUInt32
  let pcie2Base := (pcie2Found &&& 0xFFFFF000).toUInt32
  let sm ← WifiPcie.bcmSysmemSize false bus
  let ramBase := sm >>> 32
  let ramSize := sm &&& 0xFFFFFFFF
  if armWrap == 0 || ramSize == 0 then
    return "WIFI FW BOOT: ERR core bp=" ++ Console.hex64Str bp ++ " sm=" ++ Console.hex64Str sm ++ "\n"
  let ramEnd := ramBase + ramSize
  let darSec ← WifiPcie.bcmDarSecStatus false bus
  let sboot := (darSec.toUInt64 &&& WifiPcie.bcmDarSecSbootMask) != 0

  let haltR ← WifiPcie.bcmArmHaltReset false bus armWrap 1
  let _ ← WifiPcie.bcmRamWrite32 false bus (ramEnd - 4).toUInt32 0
  let (fwpkgOk, fwOff, fwLen, sigOff, sigLen) ←
    inspectFwpkg ufsArena va0 fw.sb fw.fwIno fw.fwSize
  let fwBytes ←
    if fwOff == 0 && fwLen > 0 && fwLen <= ramSize then
      streamFileToBcmRamLoop ufsArena va0 fw.sb bus fw.fwIno 0 ramBase fwLen 0
    else pure 0
  let hdr0 ← WifiPcie.bcmRamRead32 false bus ramBase.toUInt32
  let (ramTop0, calBytes, nvTok) ←
    loadAndWriteNvram ufsArena va0 fw.sb bus fw.calIno fw.calSize ramEnd
  let rngTop ← WifiPcie.bcmWriteRngRtlv false bus ramTop0.toUInt32
  let mut ramTop := if rngTop != 0 then rngTop.toUInt64 else ramTop0
  let mut sbR : UInt64 := 0
  let mut vstatAddr : UInt32 := 0
  if sboot && sigLen > 0 && sigLen <= 16384 then
    let sigAligned := WifiPcie.bcmRoundUp4 sigLen
    let sigAddr := ramTop - 8 - sigAligned
    Hal.memzero fwSigPa sigAligned
    let _ ← Ext4.readFileRange false ufsArena 0 va0 fw.sb fw.fwIno sigOff sigLen fwSigPa ext4WorkPa
    writeChunkWordsToRam bus sigAddr fwSigPa 0 sigAligned
    sbR ← WifiPcie.bcmWriteSbootTail false bus ramBase.toUInt32 fwLen.toUInt32 sigAddr.toUInt32 sigLen.toUInt32 ramTop.toUInt32
    vstatAddr := (sbR >>> 32).toUInt32
  else
    let _ ← WifiPcie.bcmRamWrite32 false bus 0 hdr0

  if pcie2Base != 0 then
    let pwr0 ← WifiPcie.bcmReadBar0 false bus pcie2Base 0x0A0C
    WifiPcie.bcmWriteBar0 false bus pcie2Base 0x0A0C (pwr0 ||| 0x00000300)
    let clk0 ← WifiPcie.bcmReadBar0 false bus pcie2Base 0x0A08
    WifiPcie.bcmWriteBar0 false bus pcie2Base 0x0A08 (clk0 ||| 0x00000002)
    Hal.delayMs 2

  let bootR ← WifiPcie.bcmArmBootAndWait false bus armWrap ramSize.toUInt32 2500
  let mut shLine := ""
  if (bootR >>> 63) != 0 then
    let (shA, shFlg, shTrp, shFid, shRi) ←
      pollSharedBootState bus ramBase ramEnd (bootR &&& 0xFFFFFFFF).toUInt32 250
    shLine := " shared=" ++ Console.hex64Str shA.toUInt64 ++ " flags=" ++ Console.hex64Str shFlg.toUInt64 ++
      " trap=" ++ Console.hex64Str shTrp.toUInt64 ++ " fwid=" ++ Console.hex64Str shFid.toUInt64 ++
      " ringInfo=" ++ Console.hex64Str shRi.toUInt64
  let vsLine ←
    if vstatAddr != 0 then
      let vs0 ← WifiPcie.bcmRamRead32 false bus vstatAddr
      pure (" vs0=" ++ Console.hex64Str vs0.toUInt64)
    else pure ""
  let tcmEnd ← WifiPcie.bcmRamRead32 false bus (ramEnd - 4).toUInt32
  return "WIFI FW BOOT: fw=" ++ fw.fwName ++ "(" ++ Nat.repr fwBytes.toNat ++ ") cal=" ++ fw.calName ++
    "(" ++ Nat.repr calBytes.toNat ++ ") sm=" ++ Console.hex64Str sm ++ " sboot=" ++ (if sboot then "1" else "0") ++
    " fwpkg=" ++ (if fwpkgOk then "1" else "0") ++
    " sb=" ++ Console.hex64Str sbR ++ vsLine ++ " hdr0=" ++ Console.hex64Str hdr0.toUInt64 ++
    " nvTok=" ++ Console.hex64Str nvTok ++ " tcm=" ++ Console.hex64Str tcmEnd.toUInt64 ++ " halt=" ++ Console.hex64Str haltR ++
    " bars=" ++ Console.hex64Str bars ++ " boot=" ++ Console.hex64Str bootR ++ shLine ++ "\n"

end WifiBoot

end SiloEl2
