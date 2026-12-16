import SiloEl2.Hal
import SiloEl2.Console
import SiloEl2.ModemPcie
import SiloEl2.Ufs
import SiloEl2.WifiS2mpu

/-! Pure Lean 4 Exynos 5400 5G Modem Lifecycle Orchestrator (`S2MPU_HSI1`, `s5910` SPMI,
    PCIe0 Gen1 L0, Inbound SHMEM/MSI, `SIM_DET`, `modem_a` GPT probe, and UI status). -/

namespace SiloEl2

namespace Modem

def modemDmaBase      : UInt64 := 0x84200000
def modemShmemGb3Base : UInt64 := 0xE8000000
def modemSmpt0Pa      : UInt64 := 0x84490000
def modemSmpt1Pa      : UInt64 := 0x84492000

structure ModemState where
  cellEn      : Bool   := false
  powered     : Bool   := false
  pcieUp      : Bool   := false
  s2mpuMode   : UInt8  := 0 -- 0=OFF, 1=LOCKED, 2=CAGED
  pcieWord    : UInt64 := 0
  epWord      : UInt64 := 0
  vidDid      : UInt32 := 0
  barWord     : UInt64 := 0
  cageWord    : UInt64 := 0
  shmemWord   : UInt64 := 0
  bootromWord : UInt64 := 0
  simDetWord  : UInt64 := 0
  modemALba   : UInt64 := 0
  deriving Nonempty

initialize modemRef : IO.Ref ModemState ← IO.mkRef {}

def probeSafe (isQemuVirt : Bool) : BaseIO UInt64 := do
  if isQemuVirt then return 0x5400
  ModemPcie.modemProbeSafe

private def populateSmptTables : BaseIO Unit := do
  for i in [:2048] do
    let w0 := ModemPcie.exportBuildCageSmptWord 2 i.toUInt64 modemDmaBase 0x200000
    Hal.wr32 (modemSmpt0Pa + i.toUInt64 * 4) w0.toUInt32
    let w1 := ModemPcie.exportBuildGb3SmptWord i.toUInt64
    Hal.wr32 (modemSmpt1Pa + i.toUInt64 * 4) w1.toUInt32
  Hal.dcacheCivac modemSmpt0Pa 8192
  Hal.dcacheCivac modemSmpt1Pa 8192

private def findModemAPartitionLba (scratchBase : UInt64) : BaseIO UInt64 := do
  if scratchBase != 0 then
    let _ ← WifiS2mpu.cageHsi2 false (WifiS2mpu.mkDefaultWifiWindow ())
      (Hal.mkS2mpuWindow 0x84400000 0x00010000) (scratchBase + 0x4400) 0
  let ufsArena := Hal.mkUfsDmaArena 0x84400000
  let _ ← Ufs.ufsWakeAndLinkup false
  let _ ← Ufs.nopPing false ufsArena
  let _ ← Ufs.deviceInit false ufsArena
  match ← Ufs.findGptPartition false ufsArena "modem_a" with
  | some (lba, _) => return lba
  | none => return 0

def bringUpModem (isQemuVirt : Bool) (scratchBase : UInt64 := 0) : BaseIO String := do
  if isQemuVirt then
    return "MODEM UP: QEMU skipped\n"
  let _ ← ModemPcie.modemS2mpuCage modemDmaBase 0x200000 0
  let pcieW ← ModemPcie.modemPcie0Bringup 1
  let epW ← ModemPcie.modemPcie0ProbeEp
  let vidDid ← ModemPcie.modemPcie0ReadCfg 0
  let simW ← ModemPcie.modemProbeSimDet
  let epUp := vidDid == 0xA5A5144D || (epW &&& 0xFFFF) == 0x144D || (pcieW &&& 0xFFFF) == 0x144D
  if !epUp then
    let _ ← ModemPcie.modemS2mpuCage modemDmaBase 0x200000 0
    let m0 ← modemRef.get
    modemRef.set { m0 with
      cellEn := false
      powered := false
      pcieUp := false
      s2mpuMode := 1
      pcieWord := pcieW
      epWord := epW
      vidDid := vidDid
      simDetWord := simW
    }
    return "MODEM UP: ERR pcie=" ++ Console.hex64Str pcieW ++
      " ep=" ++ Console.hex64Str epW ++
      " vid=" ++ Console.hex64Str vidDid.toUInt64 ++
      " sim=" ++ Console.hex64Str simW ++ "\n"

  populateSmptTables
  let cageW ← ModemPcie.modemS2mpuCageDual modemDmaBase 0x200000 modemSmpt0Pa modemShmemGb3Base 0x3000000 modemSmpt1Pa
  let barW ← ModemPcie.modemPcie0EnumBars
  Hal.memzero modemDmaBase 0x10000
  Hal.dcacheCivac modemDmaBase 0x10000
  let shmW ← ModemPcie.modemSetupInboundShmem modemDmaBase modemDmaBase 0x200000
  let brW ← ModemPcie.modemProbeBootrom
  let lba ← findModemAPartitionLba scratchBase
  let flt ← Hal.rd32 0x12092000
  let m0 ← modemRef.get
  modemRef.set { m0 with
    cellEn := true
    powered := true
    pcieUp := true
    s2mpuMode := 2
    pcieWord := pcieW
    epWord := epW
    vidDid := vidDid
    barWord := barW
    cageWord := cageW
    shmemWord := shmW
    bootromWord := brW
    simDetWord := simW
    modemALba := lba
  }
  return "MODEM UP: OK vid=" ++ Console.hex64Str vidDid.toUInt64 ++
    " pcie=" ++ Console.hex64Str pcieW ++
    " bar=" ++ Console.hex64Str barW ++
    " cage=" ++ Console.hex64Str cageW ++
    " shmem=" ++ Console.hex64Str shmW ++
    " bootrom=" ++ Console.hex64Str brW ++
    " sim=" ++ Console.hex64Str simW ++
    " modem_a=" ++ Console.hex64Str lba ++
    " flt=" ++ Console.hex64Str flt.toUInt64 ++ "\n"

def lockAndPowerOff (isQemuVirt : Bool) : BaseIO String := do
  if !isQemuVirt then
    ModemPcie.powerOffS5400
  let m0 ← modemRef.get
  modemRef.set { m0 with cellEn := false, powered := false, pcieUp := false, s2mpuMode := 1 }
  return "MODEM LOCK: OK s2mpu_hsi1=DENY_ALL\n"

def toggleCellular (isQemuVirt : Bool) (scratchBase : UInt64 := 0) : BaseIO String := do
  let m ← modemRef.get
  if m.cellEn then lockAndPowerOff isQemuVirt
  else bringUpModem isQemuVirt scratchBase

def getUiStatus : BaseIO (Bool × Bool × UInt8) := do
  let m ← modemRef.get
  return (m.cellEn, m.pcieUp, m.s2mpuMode)

def selfTestModem (scratchBase : UInt64) : BaseIO Bool := do
  let w132 := ModemPcie.exportBuildCageSmptWord 2 132 0x84200000 0x200000 == 0xDDDDDDDD
  let w0 := ModemPcie.exportBuildCageSmptWord 2 0 0x84200000 0x200000 == 0x11111111
  let wGb3 := ModemPcie.exportBuildGb3SmptWord 2047 == 0x11111111
  let bsOk := ModemPcie.decodeBootStage5400 0x0041 != 0
  let ok := w132 && w0 && wGb3 && bsOk
  Console.puts scratchBase "QEMU Modem      : "
  Console.println scratchBase (if ok then "PASS" else "FAIL")
  return ok

end Modem

end SiloEl2
