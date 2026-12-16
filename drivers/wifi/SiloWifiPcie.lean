/-! # SiloWifiPcie — Pure Lean 4 Tensor G4 `pcie_1` (`BLK_HSI2`) + Broadcom `BCM4390` Wi-Fi 7 Driver

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`)
Bus:    `pcie_1: pcie@13120000` (`BLK_HSI2 PCIE_GEN3A_1`, 1-lane Gen3 RC -> Broadcom `BCM4390` Wi-Fi 7)
PMU:    `PMU_ALIVE` `PCIE1_PHY_CTRL` = `0x15463EC8` (protected by `SMC_CMD_PRIV_REG = 0x82000504`)
Clocks: `CMU_HSI2` (`0x13000000`) `PCIE_GEN3A_1` gates + Q-channels (`BLK_HSI2` is always-on!)
GPIOs:  `pinctrl_9@13040000` (`GPIO_HSI2`, `gph3` bank +`0x00`):
          - `gph3-0` : `PCIE1_PERST#` (output, active-low reset; HIGH = release)
          - `gph3-1` : `PCIE1_CLKREQ#` (func 2, pull-up)
          - `gph3-4` : `WL_REG_ON` (output, HIGH = power on BCM4390)
          - `gph3-5` : `WL_DEV_WAKE` (input)
Windows (`zumapro-pcie.dtsi:76-88`):
  - `ELBI`  : `0x13120000` (0x2000)
  - `SOC`   : `0x13130000` (0x5000)
  - `PCS`   : `0x13140000` (0x5000)
  - `UDBG`  : `0x13150000` (0xD000)
  - `PHY`   : `0x13160000` (0x3000)
  - `SYSREG`: `0x13020000` (0x2000)
  - `DBI`   : `0x13400000` (0x381000; unrolled iATU Outbound0 at `DBI + 0x300000 = 0x13700000`)
  - `CFG0`  : `0x60FFE000` (0x2000; Device-nGnRnE outbound PCIe Type 0 config space!)
  - `S2MPU` : `0x131F0000` (0x10000; `s2mpu_s0_hsi2`)

Verified verbatim against AOSP `android-gs-caimito-6.1-android16`:
  - `kernel/devices/google/zumapro/dts/zumapro-pcie.dtsi`, `zumapro-pinctrl.dtsi`, `zumapro.dtsi`
  - `kernel/devices/google/caimito/dts/zuma-caimito-wlan.dtsi`, `zuma-caimito-wifi-4390a0.dtsi`
  - `kernel/google-modules/soc/gs/drivers/pci/controller/dwc/pcie-exynos-rc.c`, `pcie-exynos-rc.h`,
    `pcie-exynos-common.h`, `pcie-exynos-zuma-rc-cal.c`
  - `kernel/google-modules/soc/gs/drivers/soc/google/cal-if/zuma/cmucal-sfr.c`
  - `kernel/google-modules/soc/gs/drivers/pinctrl/gs/pinctrl-gs.c`

Freestanding ARM64 EL2 invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` / heap allocations (`UInt32` / `UInt64` / `Bool` only).
  - Manifest-checked MMIO + SMC boundary (`el2_hw_read32`, `el2_hw_write32`, `el2_delay_ms`, `el2_smc4`).
  - `silo_wifi_probe_safe` NEVER touches isolated PCIe1 ELBI/DBI/PHY/PCS/UDBG/CFG0 registers!
-/

namespace SiloWifiPcie

/-! ## 1. Narrow Hardware Boundary (shared with `pixel_main.c`, zero new C externs) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

@[extern "el2_delay_ms"]
opaque delayMs (ms : UInt64) : BaseIO Unit

@[extern "el2_smc4"]
opaque smcCall4 (x0 x1 x2 x3 : UInt64) : BaseIO UInt64

/-! ## 2. Verified Tensor G4 (`zumapro` / `komodo`) Physical Addresses & Registers -/

-- Always-on PMU, CMU_HSI2, GPIO_HSI2, SYSREG_HSI2, S2MPU_HSI2
def smcCmdPrivReg       : UInt64 := 0x82000504
def pmuPcie1PhyCtrl     : UInt64 := 0x15463EC8 -- PMU_ALIVE + 0x3EC8 (bit 0 = bypass/release, bit 10 = 0x400)

def cmuHsi2Base         : UInt64 := 0x13000000
def cmuHsi2PcieUserMux  : UInt64 := 0x13000620 -- PLL_CON0_MUX_CLKCMU_HSI2_PCIE_USER
-- PCIE_GEN3A_1 clock gates (`cmucal-sfr.c:1663-1726`)
def cmuGatPhyRefclk     : UInt64 := 0x1300201C
def cmuGatPhyTmApb      : UInt64 := 0x13002020
def cmuGatDbiAclk       : UInt64 := 0x13002088
def cmuGatMstrAclk      : UInt64 := 0x1300208C
def cmuGatSlvAclk       : UInt64 := 0x13002090
def cmuGatDriverApb     : UInt64 := 0x13002094
def cmuGatUdbgApb       : UInt64 := 0x13002098
def cmuGatPipePalApb    : UInt64 := 0x1300209C
def cmuGatQeAclk        : UInt64 := 0x130020BC
def cmuGatQePclk        : UInt64 := 0x130020C0
def cmuGatUascDbiAclk   : UInt64 := 0x130020EC
def cmuGatUascDbiPclk   : UInt64 := 0x130020F0
def cmuGatUascSlvAclk   : UInt64 := 0x130020F4
def cmuGatUascSlvPclk   : UInt64 := 0x130020F8
-- PCIE_GEN3A_1 Q-channels (`cmucal-sfr.c:3467-3486`)
def cmuQchRef           : UInt64 := 0x13003000
def cmuQchApb           : UInt64 := 0x13003058
def cmuQchAxi           : UInt64 := 0x13003060
def cmuQchDbg           : UInt64 := 0x13003068
def cmuQchPcsApb        : UInt64 := 0x1300306C
def cmuQchPmaApb        : UInt64 := 0x13003070
def cmuQchUdbg          : UInt64 := 0x13003074
def cmuQchQe            : UInt64 := 0x13003088

def sysregHsi2Base      : UInt64 := 0x13020000
def sysregHsi2Sharable  : UInt64 := 0x13020730 -- PCIE_SYSREG_HSI2_SHARABILITY_CTRL

def gpioGph3Con         : UInt64 := 0x13040000 -- pinctrl_9@13040000 (`gph3` bank +0x00)
def gpioGph3Dat         : UInt64 := 0x13040004
def gpioGph3Pud         : UInt64 := 0x13040008
def gpioGph3Drv         : UInt64 := 0x1304000C

def s2mpuHsi2Ver        : UInt64 := 0x131F0060 -- s2mpu_s0_hsi2 REG_NS_VERSION (+0x60, expected 0x90000000)

-- PCIe1 Controller & PHY Sub-Blocks (`zumapro-pcie.dtsi:79-87`)
def pcie1ElbiBase       : UInt64 := 0x13120000 -- size 0x2000
def pcie1SocBase        : UInt64 := 0x13130000 -- size 0x5000
def pcie1PcsBase        : UInt64 := 0x13140000 -- size 0x5000
def pcie1UdbgBase       : UInt64 := 0x13150000 -- size 0xD000
def pcie1PhyBase        : UInt64 := 0x13160000 -- size 0x3000
def pcie1DbiBase        : UInt64 := 0x13400000 -- size 0x381000
def pcie1IatuOb0Base    : UInt64 := 0x13700000 -- DBI + 0x300000 (Unrolled iATU Outbound Region 0)
def pcie1Cfg0Base       : UInt64 := 0x60FFE000 -- size 0x2000 (CFG0 outbound window)
def pcie1Cfg0Limit      : UInt64 := 0x60FFFFFF

-- ELBI Register Offsets (`pcie-exynos-rc.h`)
def elbiAppLtssmEnable  : UInt64 := 0x0054
def elbiAppXferPending  : UInt64 := 0x0074
def elbiDeviceType      : UInt64 := 0x0080 -- 0x4 = Root Complex
def elbiRdlhLinkup      : UInt64 := 0x02C8 -- bits [5:0] = LTSSM state (`0x11` = S_L0)
def elbiPmDstate        : UInt64 := 0x02E8
def elbiLinkdownRstSel  : UInt64 := 0x03A0
def elbiSoftReset       : UInt64 := 0x03A4
def elbiQchSel          : UInt64 := 0x03A8
def elbiAppReqExitL1    : UInt64 := 0x03BC
def elbiSlvPendSelNak   : UInt64 := 0x03D8
def elbiMstrPendSelNak  : UInt64 := 0x0474
def elbiDbiL1ExitDis    : UInt64 := 0x1078
def elbiPmaRst0         : UInt64 := 0x1400
def elbiPmaRst1         : UInt64 := 0x1404
def elbiPmaRst2         : UInt64 := 0x1408

-- DWC RC DBI Offsets (`pcie-exynos-rc.h`)
def dbiVendorDeviceId   : UInt64 := 0x0000
def dbiCommand          : UInt64 := 0x0004
def dbiBusNumbers       : UInt64 := 0x0018
def dbiLinkCap          : UInt64 := 0x007C -- bits [3:0] = Max Link Speed (1 = Gen1 2.5 GT/s)
def dbiLinkCtrl2        : UInt64 := 0x00A0 -- bits [3:0] = Target Link Speed (1 = Gen1 2.5 GT/s)
def dbiPortLinkCtrl     : UInt64 := 0x0710
def dbiLinkWidthSpeed   : UInt64 := 0x080C
def dbiGen3EqCtrl       : UInt64 := 0x0890 -- 0x12000 = EQ off
def dbiMiscControl      : UInt64 := 0x08BC -- bit 0 = DBI_RO_WR_EN

-- Unrolled iATU Outbound Region 0 Offsets (`DBI + 0x300000`, `pcie-exynos-rc.h:299-305`)
def iatuCr1             : UInt64 := 0x0000 -- 0x4 = PCIE_ATU_TYPE_CFG0
def iatuCr2             : UInt64 := 0x0004 -- 0x80000000 = PCIE_ATU_ENABLE
def iatuLowerBase       : UInt64 := 0x0008
def iatuUpperBase       : UInt64 := 0x000C
def iatuLimit           : UInt64 := 0x0010
def iatuLowerTarget     : UInt64 := 0x0014
def iatuUpperTarget     : UInt64 := 0x0018

-- PCIe Protocol Constants
def ltssmStateMask      : UInt64 := 0x003F
def ltssmStateL0        : UInt64 := 0x0011 -- S_L0
def iatuTypeCfg0        : UInt64 := 0x0004
def iatuEnableBit       : UInt64 := 0x80000000
def pciVidBroadcom      : UInt64 := 0x14E4
def pciDidBcm4390a      : UInt64 := 0x4441
def pciDidBcm4390b      : UInt64 := 0x4390

-- Bring-up Stage Codes (packed in bits `[63:56]` of return word)
def stageOkLinkCfg0     : UInt64 := 0x07 -- Full Gen1 L0 link-up + CFG0 VID:DID read!
def stageErrHsi2Offline : UInt64 := 0xE1 -- S2MPU_HSI2 unreadable (HSI2 off)
def stageErrPmuIsol     : UInt64 := 0xE2 -- PMU 0x15463EC8 remained isolated
def stageErrExtPllLock  : UInt64 := 0xE3 -- UDBG + 0xC734 EXT_PLL_LOCK timeout
def stageErrPmaPllLock  : UInt64 := 0xE4 -- PHY + 0x0A80 PLL_LOCK timeout
def stageErrLinkTimeout : UInt64 := 0xE6 -- LTSSM did not reach S_L0 (0x11)
def stageErrIatuTimeout : UInt64 := 0xE7 -- iATU CR2 ENABLE did not latch

-- GPH3 GPIO Pin Bitmasks (`gph3-0`, `gph3-1`, `gph3-4`, `gph3-5`)
def gph3BitPerst        : UInt64 := 0x01 -- gph3-0
def gph3BitClkreq       : UInt64 := 0x02 -- gph3-1
def gph3BitWlRegOn      : UInt64 := 0x10 -- gph3-4
def gph3BitWlDevWake    : UInt64 := 0x20 -- gph3-5

/-! ## 3. Pure Protocol Packing, Validators & Kernel-Checked `decide` Proofs -/

/-- True iff `addr` is 4-byte aligned and inside a verified Tensor G4 `pcie_1` / `HSI2` MMIO window. -/
def isValidPcie1MmioAddr (addr : UInt64) : Bool :=
  if (addr &&& 3) != 0 then false
  else if addr == pmuPcie1PhyCtrl then true
  else if addr >= cmuHsi2Base && addr <= cmuHsi2Base + 0x3FFC then true
  else if addr >= sysregHsi2Base && addr <= sysregHsi2Base + 0x1FFC then true
  else if addr >= gpioGph3Con && addr <= gpioGph3Con + 0x0FFC then true
  else if addr >= pcie1ElbiBase && addr <= pcie1ElbiBase + 0x1FFC then true
  else if addr >= pcie1SocBase && addr <= pcie1SocBase + 0x4FFC then true
  else if addr >= pcie1PcsBase && addr <= pcie1PcsBase + 0x4FFC then true
  else if addr >= pcie1UdbgBase && addr <= pcie1UdbgBase + 0xCFFC then true
  else if addr >= pcie1PhyBase && addr <= pcie1PhyBase + 0x2FFC then true
  else if addr >= s2mpuHsi2Ver - 0x60 && addr <= s2mpuHsi2Ver - 0x60 + 0xFFFC then true
  else if addr >= pcie1DbiBase && addr <= pcie1DbiBase + 0x0FFC then true
  else if addr >= pcie1IatuOb0Base && addr <= pcie1IatuOb0Base + 0x0FFC then true
  else if addr >= 0x60000000 && addr <= 0x60FBFFFC then true
  else if addr >= pcie1Cfg0Base && addr <= pcie1Cfg0Base + 0x1FFC then true
  else false

/-- Encodes PCIe `(bus, dev, func)` into DWC iATU `LOWER_TARGET` (`EXYNOS_PCIE_ATU_BUS/DEV/FUNC`). -/
def packIatuBdf (bus dev func : UInt64) : UInt64 :=
  ((bus &&& 0xFF) <<< 24) ||| ((dev &&& 0x1F) <<< 19) ||| ((func &&& 0x7) <<< 16)

/-- Encodes DWC iATU `CR1` for transaction type (`4 = CFG0`). -/
def packIatuCr1 (atuType : UInt64) : UInt64 :=
  atuType &&& 0x1F

/-- Encodes DWC iATU `CR2` enable word (`0x80000000` when enabled). -/
def packIatuCr2 (enable : Bool) : UInt64 :=
  if enable then iatuEnableBit else 0

/-- Extracts 16-bit PCIe Vendor ID from Config Space register `0x00`. -/
def decodePciVid (idWord : UInt64) : UInt64 :=
  idWord &&& 0xFFFF

/-- Extracts 16-bit PCIe Device ID from Config Space register `0x00`. -/
def decodePciDid (idWord : UInt64) : UInt64 :=
  (idWord >>> 16) &&& 0xFFFF

/-- True iff PCIe Config Space `0x00` matches Broadcom (`VID = 0x14E4`) with a valid non-all-1s DID. -/
def isBroadcomWifiId (idWord : UInt64) : Bool :=
  let vid := decodePciVid idWord
  let did := decodePciDid idWord
  vid == pciVidBroadcom && did != 0 && did != 0xFFFF

/-- Packs the 64-bit Wi-Fi PCIe1 diagnostic return word:
    `[63:56]=stage | [55:48]=ltssm | [31:16]=did | [15:0]=vid`. -/
def packWifiDiagWord (stage ltssm vid did : UInt64) : UInt64 :=
  ((stage &&& 0xFF) <<< 56) |||
  ((ltssm &&& 0xFF) <<< 48) |||
  ((did &&& 0xFFFF) <<< 16) |||
  (vid &&& 0xFFFF)

/-! ### Kernel-Verified PCIe1 & BCM4390 Proofs (`decide`) -/

theorem pcie1_mmio_bases_and_offsets_aligned :
    isValidPcie1MmioAddr pmuPcie1PhyCtrl = true ∧
    isValidPcie1MmioAddr cmuHsi2PcieUserMux = true ∧
    isValidPcie1MmioAddr cmuGatDriverApb = true ∧
    isValidPcie1MmioAddr cmuGatDbiAclk = true ∧
    isValidPcie1MmioAddr cmuQchAxi = true ∧
    isValidPcie1MmioAddr gpioGph3Con = true ∧
    isValidPcie1MmioAddr gpioGph3Dat = true ∧
    isValidPcie1MmioAddr (pcie1ElbiBase + elbiAppLtssmEnable) = true ∧
    isValidPcie1MmioAddr (pcie1ElbiBase + elbiRdlhLinkup) = true ∧
    isValidPcie1MmioAddr (pcie1SocBase + 0x4004) = true ∧
    isValidPcie1MmioAddr (pcie1PcsBase + 0x0190) = true ∧
    isValidPcie1MmioAddr (pcie1UdbgBase + 0xC700) = true ∧
    isValidPcie1MmioAddr (pcie1UdbgBase + 0xC734) = true ∧
    isValidPcie1MmioAddr (pcie1PhyBase + 0x1CA4) = true ∧
    isValidPcie1MmioAddr (pcie1DbiBase + dbiLinkCap) = true ∧
    isValidPcie1MmioAddr (pcie1IatuOb0Base + iatuCr1) = true ∧
    isValidPcie1MmioAddr (pcie1IatuOb0Base + iatuUpperTarget) = true ∧
    isValidPcie1MmioAddr pcie1Cfg0Base = true ∧
    isValidPcie1MmioAddr (pcie1Cfg0Base + 1) = false := by
  decide

theorem iatu_cfg0_descriptor_packing_exact :
    packIatuBdf 1 0 0 = 0x01000000 ∧
    packIatuBdf 1 3 2 = 0x011A0000 ∧
    packIatuCr1 iatuTypeCfg0 = 0x00000004 ∧
    packIatuCr2 true = 0x80000000 ∧
    packIatuCr2 false = 0x00000000 ∧
    pcie1Cfg0Limit - pcie1Cfg0Base + 1 = 0x2000 := by
  decide

theorem broadcom_vid_did_decode_exact :
    decodePciVid 0x444114E4 = pciVidBroadcom ∧
    decodePciDid 0x444114E4 = pciDidBcm4390a ∧
    isBroadcomWifiId 0x444114E4 = true ∧
    isBroadcomWifiId 0x439014E4 = true ∧
    isBroadcomWifiId 0x00000000 = false ∧
    isBroadcomWifiId 0xFFFFFFFF = false ∧
    isBroadcomWifiId 0xECEC144D = false := by
  decide

theorem wifi_diag_word_packing_roundtrip :
    let w := packWifiDiagWord stageOkLinkCfg0 ltssmStateL0 pciVidBroadcom pciDidBcm4390a
    (w >>> 56) = 0x07 ∧
    ((w >>> 48) &&& 0xFF) = 0x11 ∧
    decodePciVid w = 0x14E4 ∧
    decodePciDid w = 0x4441 := by
  decide

theorem gph3_pin_bitmasks_non_overlapping :
    (gph3BitPerst &&& gph3BitClkreq) = 0 ∧
    (gph3BitPerst &&& gph3BitWlRegOn) = 0 ∧
    (gph3BitPerst &&& gph3BitWlDevWake) = 0 ∧
    (gph3BitClkreq &&& gph3BitWlRegOn) = 0 ∧
    (gph3BitClkreq &&& gph3BitWlDevWake) = 0 ∧
    (gph3BitWlRegOn &&& gph3BitWlDevWake) = 0 := by
  decide

/-! ## 4. Always-On SError-Safe Read-Only Probe (`silo_wifi_probe_safe`) -/

/-- 100% SError-safe read-only probe suitable for default boot.
    Reads ONLY always-on `PMU_ALIVE` `PCIE1_PHY_CTRL`, `CMU_HSI2` PCIe1 clock gates,
    `GPIO_HSI2` (`gph3`), and `S2MPU_HSI2` `VER` — NEVER touches isolated PCIe1 ELBI/DBI/PHY!
    Returns packed 64-bit word:
      `[63:56]=0x57 ('W') | [55:48]=s2mpuVerHi | [39:32]=gph3Dat8 |
       [23:16]=cmuGateBits | [15:0]=pmuPcie1PhyCtrl16`. -/
@[export silo_wifi_probe_safe]
def wifiProbeSafe : BaseIO UInt64 := do
  let pmu ← hwRead32 pmuPcie1PhyCtrl
  let gApb ← hwRead32 cmuGatDriverApb
  let gDbi ← hwRead32 cmuGatDbiAclk
  let gRef ← hwRead32 cmuGatPhyRefclk
  let gMux ← hwRead32 cmuHsi2PcieUserMux
  let gph3 ← hwRead32 gpioGph3Dat
  let s2v ← hwRead32 s2mpuHsi2Ver
  let bApb : UInt64 := if (gApb.toUInt64 &&& 0x00200000) != 0 then 0x01 else 0
  let bDbi : UInt64 := if (gDbi.toUInt64 &&& 0x00200000) != 0 then 0x02 else 0
  let bRef : UInt64 := if (gRef.toUInt64 &&& 0x00200000) != 0 then 0x04 else 0
  let bMux : UInt64 := if (gMux.toUInt64 &&& 0x00000010) != 0 then 0x08 else 0
  let clkBits : UInt64 := bApb ||| bDbi ||| bRef ||| bMux
  let s2Hi : UInt64 := (s2v.toUInt64 >>> 24) &&& 0xFF
  let gph3Lo : UInt64 := gph3.toUInt64 &&& 0xFF
  let pmuLo : UInt64 := pmu.toUInt64 &&& 0xFFFF
  return ((0x57 : UInt64) <<< 56) ||| (s2Hi <<< 48) ||| (gph3Lo <<< 32) ||| (clkBits <<< 16) ||| pmuLo

/-! ## 5. Clock, GPIO, PHY Calibration & Safe Link-Up Helpers -/

private def cmuUngate (regAddr : UInt64) : BaseIO Unit := do
  let v ← hwRead32 regAddr
  hwWrite32 regAddr ((v &&& 0xEFFFFFFF) ||| 0x00200000)

private def cmuQchForceReq (regAddr : UInt64) : BaseIO Unit := do
  let v ← hwRead32 regAddr
  hwWrite32 regAddr ((v &&& 0xFFFFFFFC) ||| 0x00000002)

private def enableHsi2Pcie1Clocks : BaseIO Unit := do
  cmuUngate cmuGatPhyRefclk
  cmuUngate cmuGatPhyTmApb
  cmuUngate cmuGatDbiAclk
  cmuUngate cmuGatMstrAclk
  cmuUngate cmuGatSlvAclk
  cmuUngate cmuGatDriverApb
  cmuUngate cmuGatUdbgApb
  cmuUngate cmuGatPipePalApb
  cmuUngate cmuGatQeAclk
  cmuUngate cmuGatQePclk
  cmuUngate cmuGatUascDbiAclk
  cmuUngate cmuGatUascDbiPclk
  cmuUngate cmuGatUascSlvAclk
  cmuUngate cmuGatUascSlvPclk
  cmuQchForceReq cmuQchRef
  cmuQchForceReq cmuQchApb
  cmuQchForceReq cmuQchAxi
  cmuQchForceReq cmuQchDbg
  cmuQchForceReq cmuQchPcsApb
  cmuQchForceReq cmuQchPmaApb
  cmuQchForceReq cmuQchUdbg
  cmuQchForceReq cmuQchQe

/-- Configures `gph3-1` (`PCIE1_CLKREQ#`, func 2, pull-up) and `gph3-0` (`PCIE1_PERST#`, output). -/
private def initPcie1PinsPerstLow : BaseIO Unit := do
  let con ← hwRead32 gpioGph3Con
  -- gph3-0 [3:0]=1 (output), gph3-1 [7:4]=2 (CLKREQ# func 2)
  hwWrite32 gpioGph3Con ((con &&& 0xFFFFFF00) ||| 0x00000021)
  let pud ← hwRead32 gpioGph3Pud
  -- gph3-1 PUD [7:4]=3 (pull-up), gph3-0 PUD [3:0]=0
  hwWrite32 gpioGph3Pud ((pud &&& 0xFFFFFF00) ||| 0x00000030)
  let dat ← hwRead32 gpioGph3Dat
  hwWrite32 gpioGph3Dat (dat &&& 0xFFFFFFFE) -- PERST# LOW (in reset)

private def setPerstHigh : BaseIO Unit := do
  let dat ← hwRead32 gpioGph3Dat
  hwWrite32 gpioGph3Dat (dat ||| 0x00000001)

private def setPerstLow : BaseIO Unit := do
  let dat ← hwRead32 gpioGph3Dat
  hwWrite32 gpioGph3Dat (dat &&& 0xFFFFFFFE)

/-- Asserts `WL_REG_ON` (`gph3-4`, output HIGH) to power on Broadcom `BCM4390`. -/
private def setWlRegOn (high : Bool) : BaseIO Unit := do
  let con ← hwRead32 gpioGph3Con
  -- gph3-4 CON is bits [19:16] -> 0x1 (output)
  hwWrite32 gpioGph3Con ((con &&& 0xFFF0FFFF) ||| 0x00010000)
  let dat ← hwRead32 gpioGph3Dat
  if high then
    hwWrite32 gpioGph3Dat (dat ||| 0x00000010)
  else
    hwWrite32 gpioGph3Dat (dat &&& 0xFFFFFFEF)

private partial def pollRegBit (addr bitMask : UInt64) (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let v ← hwRead32 addr
  if (v.toUInt64 &&& bitMask) != 0 then return 1
  pollRegBit addr bitMask (fuel - 1)

private partial def spinBarrier (addr : UInt64) (iters : UInt32) : BaseIO Unit := do
  if iters == 0 then return ()
  let _ ← hwRead32 addr
  spinBarrier addr (iters - 1)

/-- Verbatim `exynos_pcie_rc_phy_all_pwrdn_clear` (`ch_num == 1`, `pcie-exynos-zuma-rc-cal.c:159-181`). -/
private def phyPowerDownClear : BaseIO Unit := do
  let u0 ← hwRead32 (pcie1UdbgBase + 0xC700)
  hwWrite32 (pcie1UdbgBase + 0xC700) (u0 ||| 0x00000001)
  delayMs 1
  hwWrite32 (pcie1PhyBase + 0x000C) 0x00
  hwWrite32 (pcie1PhyBase + 0x0928) 0x55
  hwWrite32 (pcie1PhyBase + 0x0580) 0x02
  hwWrite32 (pcie1PhyBase + 0x0208) 0x00
  hwWrite32 (pcie1PhyBase + 0x1044) 0x00
  hwWrite32 (pcie1PhyBase + 0x1048) 0x00
  hwWrite32 (pcie1PhyBase + 0x104C) 0x00
  hwWrite32 (pcie1PhyBase + 0x1050) 0x00
  hwWrite32 (pcie1PhyBase + 0x185C) 0x00

/-- Verbatim `exynos_pcie_rc_phy_all_pwrdn` (`ch_num == 1`, `pcie-exynos-zuma-rc-cal.c:45-76`) for clean park on fail. -/
private def phyPowerDownPark : BaseIO Unit := do
  let v ← hwRead32 (pcie1PhyBase + 0x0204)
  hwWrite32 (pcie1PhyBase + 0x0204) (v &&& 0xFFFFFFF3)
  hwWrite32 (pcie1PhyBase + 0x1044) 0x2A
  hwWrite32 (pcie1PhyBase + 0x1048) 0xAA
  hwWrite32 (pcie1PhyBase + 0x104C) 0xA8
  hwWrite32 (pcie1PhyBase + 0x1050) 0x80
  hwWrite32 (pcie1PhyBase + 0x185C) 0x0A
  hwWrite32 (pcie1PhyBase + 0x0208) 0xFF
  hwWrite32 (pcie1PhyBase + 0x0580) 0x0A
  hwWrite32 (pcie1PhyBase + 0x0928) 0xAA
  hwWrite32 (pcie1PhyBase + 0x000C) 0x0A
  delayMs 1
  let u0 ← hwRead32 (pcie1UdbgBase + 0xC700)
  hwWrite32 (pcie1UdbgBase + 0xC700) (u0 &&& 0xFFFFFFFE)

/-- Verbatim Tensor G4 `ch_num == 1` (`EP_BCM_WIFI`) PHY + PCS calibration (`pcie-exynos-zuma-rc-cal.c:305-545`).
    Returns `0` on success, or error stage code (`stageErrExtPllLock` / `stageErrPmaPllLock`). -/
private def runPcie1BcmPhyCal : BaseIO UInt64 := do
  hwWrite32 (pcie1PhyBase + 0x032C) 0x03
  let u0 ← hwRead32 (pcie1UdbgBase + 0xC700)
  hwWrite32 (pcie1UdbgBase + 0xC700) (u0 ||| 0x00000001)
  let u1 ← hwRead32 (pcie1UdbgBase + 0xC700)
  hwWrite32 (pcie1UdbgBase + 0xC700) (u1 &&& 0xFFFFFFFD)

  -- Check External PLL Lock (`UDBG + 0xC734` bit 2)
  let extLock ← pollRegBit (pcie1UdbgBase + 0xC734) 0x00000004 20000
  if extLock == 0 then return stageErrExtPllLock

  -- Select External PLL clock path in SOC_CTRL (`SOC + 0x4004`)
  let s0 ← hwRead32 (pcie1SocBase + 0x4004)
  hwWrite32 (pcie1SocBase + 0x4004) ((s0 &&& 0xFFFFFFFB) ||| 0x00000030)

  -- Root Complex mode + soft power reset + PMA reset assert
  hwWrite32 (pcie1ElbiBase + elbiDeviceType) 0x04
  hwWrite32 (pcie1ElbiBase + elbiSoftReset) 0x0F
  hwWrite32 (pcie1ElbiBase + elbiSoftReset) 0x0D
  spinBarrier (pcie1ElbiBase + elbiSoftReset) 64
  hwWrite32 (pcie1ElbiBase + elbiSoftReset) 0x0F
  spinBarrier (pcie1ElbiBase + elbiSoftReset) 64

  hwWrite32 (pcie1ElbiBase + elbiPmaRst1) 0x01
  hwWrite32 (pcie1ElbiBase + elbiPmaRst2) 0x01
  hwWrite32 (pcie1ElbiBase + elbiPmaRst0) 0x01
  hwWrite32 (pcie1ElbiBase + elbiPmaRst1) 0x00
  hwWrite32 (pcie1ElbiBase + elbiPmaRst2) 0x00
  hwWrite32 (pcie1ElbiBase + elbiPmaRst0) 0x00
  hwWrite32 (pcie1ElbiBase + elbiSlvPendSelNak) 0x01

  -- Common PMA settings (`pcie-exynos-zuma-rc-cal.c:360-415`)
  hwWrite32 (pcie1PhyBase + 0x0000) 0x88
  hwWrite32 (pcie1PhyBase + 0x001C) 0x66
  hwWrite32 (pcie1PhyBase + 0x01F4) 0x00
  hwWrite32 (pcie1PhyBase + 0x0514) 0x59
  hwWrite32 (pcie1PhyBase + 0x051C) 0x11
  hwWrite32 (pcie1PhyBase + 0x062C) 0x0E
  hwWrite32 (pcie1PhyBase + 0x0644) 0x22
  hwWrite32 (pcie1PhyBase + 0x0688) 0x03
  hwWrite32 (pcie1PhyBase + 0x06D4) 0x28
  hwWrite32 (pcie1PhyBase + 0x0788) 0x64
  hwWrite32 (pcie1PhyBase + 0x078C) 0x64
  hwWrite32 (pcie1PhyBase + 0x0790) 0x50
  hwWrite32 (pcie1PhyBase + 0x0794) 0x50
  hwWrite32 (pcie1PhyBase + 0x0944) 0x05
  hwWrite32 (pcie1PhyBase + 0x0948) 0x05
  hwWrite32 (pcie1PhyBase + 0x094C) 0x05
  hwWrite32 (pcie1PhyBase + 0x0950) 0x05
  hwWrite32 (pcie1PhyBase + 0x0590) 0x02
  hwWrite32 (pcie1PhyBase + 0x07F8) 0xB0
  hwWrite32 (pcie1PhyBase + 0x0730) 0x08
  hwWrite32 (pcie1PhyBase + 0x0344) 0xC0
  hwWrite32 (pcie1PhyBase + 0x0040) 0x04
  hwWrite32 (pcie1PhyBase + 0x0204) 0x03
  hwWrite32 (pcie1PhyBase + 0x02D4) 0x1F
  hwWrite32 (pcie1PhyBase + 0x0358) 0x10
  hwWrite32 (pcie1PhyBase + 0x0018) 0x01
  hwWrite32 (pcie1PhyBase + 0x0514) 0x5B
  hwWrite32 (pcie1PhyBase + 0x0608) 0x0C
  hwWrite32 (pcie1PhyBase + 0x060C) 0x0F
  hwWrite32 (pcie1PhyBase + 0x0610) 0x0F
  hwWrite32 (pcie1PhyBase + 0x0614) 0x0F
  hwWrite32 (pcie1PhyBase + 0x0618) 0x0F
  hwWrite32 (pcie1PhyBase + 0x0510) 0x80
  hwWrite32 (pcie1PhyBase + 0x0688) 0x03
  hwWrite32 (pcie1PhyBase + 0x0644) 0x23
  hwWrite32 (pcie1PhyBase + 0x0624) 0x11
  hwWrite32 (pcie1PhyBase + 0x0630) 0x0F
  hwWrite32 (pcie1PhyBase + 0x06D0) 0x53

  -- Lane 0 PMA settings (`num_lanes = 1`)
  hwWrite32 (pcie1PhyBase + 0x1140) 0x04
  hwWrite32 (pcie1PhyBase + 0x1144) 0x04
  hwWrite32 (pcie1PhyBase + 0x1148) 0x04
  hwWrite32 (pcie1PhyBase + 0x114C) 0x02
  hwWrite32 (pcie1PhyBase + 0x1150) 0x00
  hwWrite32 (pcie1PhyBase + 0x1154) 0x00
  hwWrite32 (pcie1PhyBase + 0x1158) 0x00
  hwWrite32 (pcie1PhyBase + 0x115C) 0x00
  hwWrite32 (pcie1PhyBase + 0x12CC) 0x1C
  hwWrite32 (pcie1PhyBase + 0x12DC) 0x6C
  hwWrite32 (pcie1PhyBase + 0x130C) 0x29
  hwWrite32 (pcie1PhyBase + 0x13B4) 0x2F
  hwWrite32 (pcie1PhyBase + 0x1A64) 0x05
  hwWrite32 (pcie1PhyBase + 0x1A68) 0x05
  hwWrite32 (pcie1PhyBase + 0x1A84) 0x05
  hwWrite32 (pcie1PhyBase + 0x1A88) 0x05
  hwWrite32 (pcie1PhyBase + 0x1A98) 0x00
  hwWrite32 (pcie1PhyBase + 0x1A9C) 0x00
  hwWrite32 (pcie1PhyBase + 0x1AA8) 0x07
  hwWrite32 (pcie1PhyBase + 0x1AB8) 0x00
  hwWrite32 (pcie1PhyBase + 0x1ABC) 0x00
  hwWrite32 (pcie1PhyBase + 0x1AF8) 0x90
  hwWrite32 (pcie1PhyBase + 0x1B34) 0x03
  hwWrite32 (pcie1PhyBase + 0x1BB0) 0x03
  hwWrite32 (pcie1PhyBase + 0x1BB4) 0x03
  hwWrite32 (pcie1PhyBase + 0x1BC0) 0x06
  hwWrite32 (pcie1PhyBase + 0x1BC4) 0x06
  hwWrite32 (pcie1PhyBase + 0x1BE8) 0x01
  hwWrite32 (pcie1PhyBase + 0x1BF8) 0x04
  hwWrite32 (pcie1PhyBase + 0x1C98) 0x00
  hwWrite32 (pcie1PhyBase + 0x1CA4) 0x81

  -- Broadcom Wi-Fi (`EP_BCM_WIFI`) specific PMA & PCS tuning
  hwWrite32 (pcie1PhyBase + 0x1B20) 0x02
  hwWrite32 (pcie1PhyBase + 0x1340) 0x23
  hwWrite32 (pcie1PhyBase + 0x002C) 0x3C
  let p1350 ← hwRead32 (pcie1PhyBase + 0x1350)
  hwWrite32 (pcie1PhyBase + 0x1350) (p1350 ||| 0x01)

  hwWrite32 (pcie1PcsBase + 0x0190) 0x100B0604
  hwWrite32 (pcie1PcsBase + 0x0154) 0x000700D5
  hwWrite32 (pcie1PcsBase + 0x0100) 0x16400000
  hwWrite32 (pcie1PcsBase + 0x0104) 0x08600000
  hwWrite32 (pcie1PcsBase + 0x0114) 0x18500000
  hwWrite32 (pcie1PcsBase + 0x0124) 0x60700000
  hwWrite32 (pcie1PcsBase + 0x0174) 0x00000007
  hwWrite32 (pcie1PcsBase + 0x0178) 0x00000100
  hwWrite32 (pcie1PcsBase + 0x017C) 0x00000700
  hwWrite32 (pcie1PcsBase + 0x0110) 0x01600202

  -- PMA reset release + PLL/CDR/OC lock poll
  hwWrite32 (pcie1ElbiBase + elbiPmaRst1) 0x01
  spinBarrier (pcie1ElbiBase + elbiPmaRst1) 64
  hwWrite32 (pcie1ElbiBase + elbiPmaRst2) 0x01
  hwWrite32 (pcie1ElbiBase + elbiPmaRst0) 0x01

  let pllLock ← pollRegBit (pcie1PhyBase + 0x0A80) 0x00000001 20000
  if pllLock == 0 then return stageErrPmaPllLock
  let _ ← pollRegBit (pcie1PhyBase + 0x15C0) 0x00000010 5000
  let _ ← pollRegBit (pcie1PhyBase + 0x140C) 0x00000080 5000

  hwWrite32 (pcie1PhyBase + 0x032C) 0x00
  hwWrite32 (pcie1ElbiBase + elbiDbiL1ExitDis) 0x01
  return 0

private partial def pollLtssmL0 (fuel : UInt32) : BaseIO UInt64 := do
  let st := (← hwRead32 (pcie1ElbiBase + elbiRdlhLinkup)).toUInt64 &&& ltssmStateMask
  if st == ltssmStateL0 then return st
  if fuel == 0 then return st
  delayMs 1
  pollLtssmL0 (fuel - 1)

/-- Programs DWC unrolled iATU Outbound Region 0 (`0x13700000`) for Type 0 Config (`CFG0`, BDF `1:0.0`)
    mapped to `0x60FFE000..0x60FFFFFF`. Returns `1` if `CR2.ENABLE` latched, `0` on timeout. -/
private def setupIatuCfg0Bdf100 : BaseIO UInt64 := do
  hwWrite32 (pcie1IatuOb0Base + iatuLowerBase) 0x60FFE000
  hwWrite32 (pcie1IatuOb0Base + iatuUpperBase) 0x00000000
  hwWrite32 (pcie1IatuOb0Base + iatuLimit) 0x60FFFFFF
  hwWrite32 (pcie1IatuOb0Base + iatuLowerTarget) 0x01000000 -- BDF 1:0.0
  hwWrite32 (pcie1IatuOb0Base + iatuUpperTarget) 0x00000000
  hwWrite32 (pcie1IatuOb0Base + iatuCr1) 0x00000004         -- CFG0
  hwWrite32 (pcie1IatuOb0Base + iatuCr2) 0x80000000         -- ENABLE
  pollRegBit (pcie1IatuOb0Base + iatuCr2) 0x80000000 1000

/-! ## 6. Opt-In Step-by-Step PCIe1 Gen1 Bring-Up & Guarded CFG0 Reader -/

/-- Step-by-step opt-in bring-up of Tensor G4 `pcie_1` (`BLK_HSI2`) + Broadcom `BCM4390` Wi-Fi 7:
      1. Verifies `HSI2` live (`S2MPU_HSI2`) & releases `PMU 0x15463EC8` PHY isolation via `SMC_CMD_PRIV_REG`.
      2. Ungates `CMU_HSI2` `PCIE_GEN3A_1` clocks + QCHs and configures `gph3-0/1` (`PERST#` LOW, `CLKREQ#`).
      3. Asserts `WL_REG_ON` (`gph3-4` HIGH) and stabilizes `100 ms`.
      4. Runs verbatim Tensor G4 `ch_num == 1` (`EP_BCM_WIFI`) PHY/PCS calibration + PLL lock check.
      5. Releases `PERST#` HIGH, configures DWC RC for reliable Gen1 (`2.5 GT/s`) x1 link, enables `LTSSM`.
      6. Polls `ELBI_RDLH_LINKUP` (`0x131202C8`) up to `100 ms` for `S_L0` (`0x11`).
      7. Programs unrolled iATU Outbound 0 (`CFG0`, BDF `1:0.0`) and reads real `BCM4390` `VID:DID` at `0x60FFE000`!
    Returns `(stage <<< 56) | (ltssm <<< 48) | (did <<< 16) | vid`.
    On any link failure, cleanly parks LTSSM/PERST#/PHY without hanging the bus. -/
@[export silo_wifi_pcie1_powerup]
def wifiPcie1Powerup : BaseIO UInt64 := do
  -- Stage 1: Confirm BLK_HSI2 is alive & release PMU PCIE1_PHY_CTRL isolation via SMC_CMD_PRIV_REG
  let s2v ← hwRead32 s2mpuHsi2Ver
  if (s2v.toUInt64 >>> 28) != 9 then
    return packWifiDiagWord stageErrHsi2Offline 0 0 0
  let _ ← smcCall4 smcCmdPrivReg pmuPcie1PhyCtrl 1 1
  delayMs 1
  let pmu1 ← hwRead32 pmuPcie1PhyCtrl
  if (pmu1.toUInt64 &&& 1) == 0 then
    return packWifiDiagWord stageErrPmuIsol 0 (pmu1.toUInt64 &&& 0xFFFF) 0

  -- Stage 2: Ungate CMU_HSI2 PCIE_GEN3A_1 clocks & configure PERST# LOW + CLKREQ#
  enableHsi2Pcie1Clocks
  initPcie1PinsPerstLow

  -- Stage 3: Assert WL_REG_ON (`gph3-4`) HIGH and wait 100 ms for BCM4390 PMU/OTP boot
  setWlRegOn true
  delayMs 100

  -- Stage 4: SOC enable + PHY powerdown clear + Tensor G4 BCM4390 PHY/PCS calibration
  hwWrite32 (pcie1SocBase + 0x4000) 0x15
  phyPowerDownClear
  let calErr ← runPcie1BcmPhyCal
  if calErr != 0 then
    phyPowerDownPark
    return packWifiDiagWord calErr 0 0 0

  -- Stage 5: Pre-link PMU bit 10 + UDBG 0xC800 + EQ off + release PERST# HIGH + Gen1 DWC RC setup
  let _ ← smcCall4 smcCmdPrivReg pmuPcie1PhyCtrl 0x400 0x400
  hwWrite32 (pcie1UdbgBase + 0xC800) 0x421
  hwWrite32 (pcie1PhyBase + 0x032C) 0x00
  hwWrite32 (pcie1DbiBase + dbiGen3EqCtrl) 0x00012000

  setPerstHigh
  delayMs 20

  -- ELBI link/clock/NAK setup (`pcie-exynos-rc.c:3592-3616`)
  let exL1 ← hwRead32 (pcie1ElbiBase + elbiAppReqExitL1)
  hwWrite32 (pcie1ElbiBase + elbiAppReqExitL1) (exL1 ||| 0x00000011)
  hwWrite32 (pcie1ElbiBase + elbiLinkdownRstSel) 0x02
  hwWrite32 (pcie1ElbiBase + elbiAppXferPending) 0x01
  let qsel ← hwRead32 (pcie1ElbiBase + elbiQchSel)
  hwWrite32 (pcie1ElbiBase + elbiQchSel) (qsel &&& 0xFFFFF000)
  hwWrite32 (pcie1ElbiBase + elbiMstrPendSelNak) 0x01
  hwWrite32 (pcie1ElbiBase + elbiDbiL1ExitDis) 0x01

  -- DWC RC DBI setup: Bus 0->1..FF, Command IO|MEM|MASTER, Cap Gen1 (2.5 GT/s) x1 lane
  hwWrite32 (pcie1DbiBase + dbiMiscControl) 0x01 -- DBI_RO_WR_EN
  let lcap ← hwRead32 (pcie1DbiBase + dbiLinkCap)
  hwWrite32 (pcie1DbiBase + dbiLinkCap) ((lcap &&& 0xFFFFFFF0) ||| 0x00000001)
  let lctl2 ← hwRead32 (pcie1DbiBase + dbiLinkCtrl2)
  hwWrite32 (pcie1DbiBase + dbiLinkCtrl2) ((lctl2 &&& 0xFFFFFFF0) ||| 0x00000001)
  let plc ← hwRead32 (pcie1DbiBase + dbiPortLinkCtrl)
  hwWrite32 (pcie1DbiBase + dbiPortLinkCtrl) ((plc &&& 0xFFC0FFFF) ||| 0x00010000)
  let lws ← hwRead32 (pcie1DbiBase + dbiLinkWidthSpeed)
  hwWrite32 (pcie1DbiBase + dbiLinkWidthSpeed) ((lws &&& 0xFFFFE0FF) ||| 0x00000100)
  hwWrite32 (pcie1DbiBase + dbiBusNumbers) 0x00FF0100
  hwWrite32 (pcie1DbiBase + dbiCommand) 0x00000007
  hwWrite32 (pcie1DbiBase + dbiMiscControl) 0x00

  -- Stage 6: Assert APP_LTSSM_ENABLE and poll up to 100 ms for S_L0 (`0x11`)
  hwWrite32 (pcie1ElbiBase + elbiAppLtssmEnable) 0x01
  let ltssm ← pollLtssmL0 100
  if ltssm != ltssmStateL0 then
    -- Cleanly park on failure so PCIe1 never hangs the bus
    hwWrite32 (pcie1ElbiBase + elbiAppLtssmEnable) 0x00
    hwWrite32 (pcie1ElbiBase + elbiAppXferPending) 0x00
    setPerstLow
    phyPowerDownPark
    return packWifiDiagWord stageErrLinkTimeout ltssm 0 0

  -- Stage 7: Configure unrolled iATU Outbound 0 (CFG0, BDF 1:0.0) & read BCM4390 VID:DID!
  let iatuOk ← setupIatuCfg0Bdf100
  if iatuOk == 0 then
    return packWifiDiagWord stageErrIatuTimeout ltssm 0 0
  let idWord := (← hwRead32 pcie1Cfg0Base).toUInt64
  let vid := decodePciVid idWord
  let did := decodePciDid idWord
  return packWifiDiagWord stageOkLinkCfg0 ltssm vid did

/-- Link-guarded 32-bit PCIe Type 0 Config Space reader (`0x60FFE000 + regOff`) for `BCM4390` (BDF `1:0.0`).
    Checks alignment, bounds (`< 0x1000`), PMU bypass, and `LTSSM == S_L0 (0x11)` before touching `0x60FFE000`.
    Returns `0xFFFFFFFF` safely if not linked or out of bounds. -/
@[export silo_wifi_pcie1_read_cfg]
def wifiPcie1ReadCfg (regOff : UInt32) : BaseIO UInt32 := do
  let off := regOff.toUInt64
  if (off &&& 3) != 0 || off >= 0x1000 then
    return 0xFFFFFFFF
  let pmu ← hwRead32 pmuPcie1PhyCtrl
  if (pmu.toUInt64 &&& 1) == 0 then
    return 0xFFFFFFFF
  let ltssm := (← hwRead32 (pcie1ElbiBase + elbiRdlhLinkup)).toUInt64 &&& ltssmStateMask
  if ltssm != ltssmStateL0 then
    return 0xFFFFFFFF
  hwRead32 (pcie1Cfg0Base + off)

/-! ## 7. Track W1: PCIe1 BAR0/BAR2 Enumeration, iATU Outbound MEM & Broadcom `BCM4390` Backplane -/

-- DWC Unrolled iATU Outbound Region 1 (BAR0 MEM) & Region 2 (BAR2 TCM MEM)
def pcie1IatuOb1Base    : UInt64 := 0x13700200 -- DBI + 0x300200 (`pcie-exynos-rc.h:307-313`)
def pcie1IatuOb2Base    : UInt64 := 0x13700400 -- DBI + 0x300400 (`pcie-exynos-rc.h:315-321`)
def iatuTypeMem         : UInt64 := 0x00000000 -- EXYNOS_PCIE_ATU_TYPE_MEM

-- Tensor G4 `pcie_1` Outbound MEM Range (`zumapro-pcie.dtsi:105`: 0x60000000..0x60FEFFFF; CFG0=0x60FFE000)
-- Natural alignment with ZERO overlap with CFG0 (`0x60FFE000`):
--   * When BAR2 <= 4 MiB (log2 <= 22): BAR0 = 0x60000000, BAR2 = 0x60400000..0x607FFFFF
--   * When BAR2 == 8 MiB (log2 == 23): BAR2 = 0x60000000..0x607FFFFF, BAR0 = 0x60800000..0x6080FFFF
def pcie1Bar0BaseStd    : UInt64 := 0x60000000
def pcie1Bar0BaseHi     : UInt64 := 0x60800000
def pcie1Bar2Base4M     : UInt64 := 0x60400000
def pcie1Bar2Base8M     : UInt64 := 0x60000000

-- PCIe Endpoint Config Space Offsets (`bcmdhd/bcm4390/include/pcicfg.h`)
def pciCfgCommand       : UInt64 := 0x0004
def pciCfgBar0Lo        : UInt64 := 0x0010
def pciCfgBar0Hi        : UInt64 := 0x0014
def pciCfgBar2Lo        : UInt64 := 0x0018
def pciCfgBar2Hi        : UInt64 := 0x001C
def pciCfgPmCap         : UInt64 := 0x0048
def pciCfgPmCsr         : UInt64 := 0x004C
def pciCfgBar0Win       : UInt64 := 0x0080 -- PCI_BAR0_WIN (first 4 KiB of BAR0)
def pciCfgBar1Win       : UInt64 := 0x0084 -- PCI_BAR1_WIN (backplane window for Broadcom MEM_BAR1 = PCIe BAR2!)
def pciCfgBar2Win       : UInt64 := 0x008C -- PCI_BAR2_WIN / PCI_BAR1_CONTROL
def pciCfgBar0Win2      : UInt64 := 0x00AC -- PCI_BAR0_WIN2 (second 4 KiB of BAR0)

-- Broadcom AXI Backplane & ChipCommon Constants (`hndsoc.h`, `sbchipc.h`, `aidmp.h`, `bcmdevs.h`)
def bcmSiEnumBase       : UInt64 := 0x18000000 -- SI_ENUM_BASE_DEFAULT (ChipCommon)
def bcmChipId4390       : UInt64 := 0x4390     -- BCM4390_CHIP_ID
def bcmDid4390D11be     : UInt64 := 0x4438     -- BCM4390_D11BE_ID (live silicon: 14E4:4438!)
def bcmChipId4383       : UInt64 := 0x4383     -- BCM4383_CHIP_ID (live stallion: 14E4:4449!)
def bcmDid4383D11ax     : UInt64 := 0x4449     -- BCM4383_D11AX_ID
def bcm4383RamBase      : UInt64 := 0x006E0000 -- CR4_4383_RAM_BASE (`sbchipc.h:2826`)
def bcmArmCr4CoreCap    : UInt64 := 0x0004     -- SI_CR4_CAP (`sbhndarm.h:283`)
def bcmArmCr4BankIdx    : UInt64 := 0x0040     -- SI_CR4_BANKIDX (`sbhndarm.h:284`)
def bcmArmCr4BankInfo   : UInt64 := 0x0044     -- SI_CR4_BANKINFO (`sbhndarm.h:285`)
def bcmCcRegChipId      : UInt64 := 0x0000
def bcmCcRegCaps        : UInt64 := 0x0004
def bcmCcRegChipStatus  : UInt64 := 0x002C
def bcmCcRegEromPtr     : UInt64 := 0x00FC

-- Broadcom Core IDs (`hndsoc.h:144-209`)
def bcmCoreChipCommon   : UInt64 := 0x800 -- CC_CORE_ID
def bcmCoreSocRam       : UInt64 := 0x80E -- SOCRAM_CORE_ID
def bcmCoreD11          : UInt64 := 0x812 -- D11_CORE_ID (802.11 MAC)
def bcmCorePcie2        : UInt64 := 0x83C -- PCIE2_CORE_ID
def bcmCoreArmCr4       : UInt64 := 0x83E -- ARMCR4_CORE_ID
def bcmCoreArmCa7       : UInt64 := 0x847 -- ARMCA7_CORE_ID
def bcmCoreSysMem       : UInt64 := 0x849 -- SYSMEM_CORE_ID

-- Broadcom AIDMP / BOOKER NCI Wrapper & PCIe2 DAR Registers (`aidmp.h`, `hal_nci_cmn.h`, `pcie_core.h`)
def bcmAidmpIoCtrl      : UInt64 := 0x0408
def bcmAidmpResetCtrl   : UInt64 := 0x0800
def bcmAidmpResetStatus : UInt64 := 0x0804
def bcmNciIdmResetCtrl  : UInt64 := 0x0140 -- `amni_regs_t.ni.idm_reset_control` (`hal_nci_cmn.h:86`)
def bcmNciIdmResetEntry : UInt64 := 0x0001 -- `NI_IDM_RESET_ENTRY`
def bcmNciDmpCtrlOff    : UInt64 := 0x0008 -- `DMP_DMPCTRL_REG_OFFSET` inside OOBR/EROM1
def bcmPcie2DarIntStat  : UInt64 := 0x0A10 -- `pciegen2_dar_intstatus_ADDR` (corerev >= 64)
def bcmPcie2DarH2dDb0   : UInt64 := 0x0A20 -- `pciegen2_dar_h2d0_doorbell0_ADDR`
def bcmPcie2DarMboxInt  : UInt64 := 0x0A68 -- `pciegen2_dar_mailboxint_ADDR`
def bcmPcie2DarSecStat  : UInt64 := 0x0A74 -- `pciegen2_dar_security_status_ADDR` (bit 1 = DAR_SEC_SBOOT_MASK)
def bcmDarSecSbootMask  : UInt64 := 0x0002 -- `DAR_SEC_SBOOT_MASK`
def bcmSociNci          : UInt64 := 0x0006 -- `SOCI_NCI` (`CID_TYPE = 6` in CHIPID[31:28])
def bcmSicfClockEn      : UInt64 := 0x0001
def bcmSicfFgc          : UInt64 := 0x0002
def bcmSicfCpuHalt      : UInt64 := 0x0020
def bcmAircReset        : UInt64 := 0x0001

-- Broadcom `BCM4390` B1 SysMem & Firmware/rTLV Boot Constants (`dhd_pcie.c:2876-2881`, `sbsysmem.h`, `fwpkg_utils.h`, `dngl_rtlv.h`, `Kbuild:161`)
def bcm4390RamBase      : UInt64 := 0x002A0000 -- `bus->dongle_ram_base` for BCM4390 (2.625 MiB)
def bcm4390RamSize      : UInt64 := 0x00320000 -- `bus->orig_ramsize = 3276800` (3.125 MiB)
def bcm4390RamEnd       : UInt64 := 0x005C0000 -- `0x2A0000 + 0x320000` (tail/shared_addr @ 0x5BFFFC)
def bcmBar2WinSize      : UInt64 := 0x00400000 -- 4 MiB BAR2 aperture (`DHD_PCIE_MEM_BAR1`)
def bcmSysMemCoreInfo   : UInt64 := 0x0000     -- `SR_COREINFO`
def bcmSysMemBankIdx    : UInt64 := 0x0010     -- `SR_BANKINDEX`
def bcmSysMemBankInfo   : UInt64 := 0x0040     -- `SR_BANKINFO` (`8192 * ((info & 0x7F) + 1)`)
def bcmFwpkgMagic0      : UInt64 := 0xDEAD2BAD -- `FWPKG_HDR_MGCW0`
def bcmFwpkgMagic1      : UInt64 := 0xFEE1DEAD -- `FWPKG_HDR_MGCW1`
def bcmRtlvRngSig       : UInt64 := 0xFEEDC0DE -- `DNGL_RTLV_TYPE_RNG_SIGNATURE` (128 B, NO len checksum)
def bcmRtlvFwSig        : UInt64 := 0xFEEDFE51 -- `DNGL_RTLV_TYPE_FW_SIGNATURE`
def bcmRtlvMemMap       : UInt64 := 0xFEEDFE53 -- `DNGL_RTLV_TYPE_FWSIGN_MEM_MAP` (88 B `bl_mem_info_t`)
def bcmRtlvStatus       : UInt64 := 0xFEEDFE54 -- `DNGL_RTLV_TYPE_FWSIGN_STATUS` (40 B `bl_verif_status_t`)
def bcmRtlvEnd          : UInt64 := 0xFEED0E2D -- `DNGL_RTLV_TYPE_END_MARKER` (0 B)
def bcmBlHeapGap        : UInt64 := 0x00001000 -- `BL_HEAP_START_GAP_SIZE` (`Kbuild:161`)
def bcmBlHeapSize       : UInt64 := 0x00010000 -- `BL_HEAP_SIZE` (`Kbuild:161`)

/-! ### Pure BAR Sizing, ChipCommon & EROM Decoders + Kernel `decide` Proofs -/

/-- Decodes `log2(size)` (`12..23`) from a PCIe MEM BAR size-probe mask (`write 0xFFFFFFFF -> read`).
    Returns `0` if invalid/zero or unsupported size. -/
def barMaskToSizeLog2 (mask : UInt64) : UInt64 :=
  let m := mask &&& 0xFFFFFFF0
  if m == 0 || m == 0xFFFFFFF0 then 0
  else if (m &&& 0x00001000) != 0 then 12
  else if (m &&& 0x00002000) != 0 then 13
  else if (m &&& 0x00004000) != 0 then 14
  else if (m &&& 0x00008000) != 0 then 15 -- 32 KiB
  else if (m &&& 0x00010000) != 0 then 16 -- 64 KiB
  else if (m &&& 0x00020000) != 0 then 17 -- 128 KiB
  else if (m &&& 0x00040000) != 0 then 18 -- 256 KiB
  else if (m &&& 0x00080000) != 0 then 19 -- 512 KiB
  else if (m &&& 0x00100000) != 0 then 20 -- 1 MiB
  else if (m &&& 0x00200000) != 0 then 21 -- 2 MiB
  else if (m &&& 0x00400000) != 0 then 22 -- 4 MiB
  else if (m &&& 0x00800000) != 0 then 23 -- 8 MiB
  else 0

/-- Returns naturally aligned non-overlapping BAR0 base given `bar2SizeLog2`. -/
def bar0AlignedBase (bar2SizeLog2 : UInt64) : UInt64 :=
  if bar2SizeLog2 == 23 then pcie1Bar0BaseHi else pcie1Bar0BaseStd

/-- Returns naturally aligned non-overlapping BAR2 base inside `0x60000000..0x607FFFFF`,
    strictly below `CFG0 (0x60FFE000)` for both <= 4 MiB and 8 MiB TCM windows! -/
def bar2AlignedBase (bar2SizeLog2 : UInt64) : UInt64 :=
  if bar2SizeLog2 == 23 then pcie1Bar2Base8M else pcie1Bar2Base4M

/-- Computes inclusive end address (`base + size - 1`) for a BAR window (`sizeLog2` clamped to `12..23`). -/
def barWindowLimit (base sizeLog2 : UInt64) : UInt64 :=
  let lg := if sizeLog2 < 12 then 12 else if sizeLog2 > 23 then 23 else sizeLog2
  base + (((1 : UInt64) <<< lg) - 1)

/-- Decodes Broadcom ChipCommon `CHIPID` (`0x18000000`) fields (`sbchipc.h:365-368`). -/
def decodeChipId (ccChipId : UInt64) : UInt64 := ccChipId &&& 0xFFFF
def decodeChipRev (ccChipId : UInt64) : UInt64 := (ccChipId >>> 16) &&& 0xF
def decodeChipPkg (ccChipId : UInt64) : UInt64 := (ccChipId >>> 20) &&& 0xF
def decodeChipType (ccChipId : UInt64) : UInt64 := (ccChipId >>> 28) &&& 0xF -- 1=AI, 6=BOOKER NCI

/-- Broadcom BOOKER NCI (`CID_TYPE = 6`, `nciutils.c:44-128`) EROM2 & OOBR decoders. -/
def nciOobrBase (erom2Ptr : UInt64) : UInt64 := erom2Ptr &&& 0xFFFFE000
def nciErom1Base (erom2Ptr : UInt64) : UInt64 := erom2Ptr &&& 0xFFFFF000
def nciNodePtr (desc0 : UInt64) : UInt64 := desc0 &&& 0xFFFFFFF8
def nciNodeType (desc0 : UInt64) : UInt64 := desc0 &&& 0x7 -- 0=BOOKER, 1=NIC-400/IDM
def nciWordOffset (desc1 : UInt64) : UInt64 := (desc1 >>> 28) &&& 0xF
def nciCoreTypeErom1 (desc1 : UInt64) : Bool := ((desc1 >>> 27) &&& 1) != 0
def nciIsMaster (desc1 : UInt64) : Bool := ((desc1 >>> 26) &&& 1) != 0
def nciCoreInfoOff (desc1 : UInt64) : UInt64 := desc1 &&& 0x1FFF
def nciDecodeCoreId (coreInfo : UInt64) : UInt64 :=
  let c := coreInfo &&& 0xFFF
  if c < 0xFF then c ||| 0x800 else c
def nciSlaveBase (adesc : UInt64) : UInt64 := adesc &&& 0xFFFFFF00
def nciSlaveSize (adesc : UInt64) : UInt64 := (1 : UInt64) <<< ((adesc &&& 0x1F) + 8)
def nciNextDescAddr (curAddr desc1 : UInt64) : UInt64 :=
  (curAddr + (4 : UInt64)) + ((nciWordOffset desc1) <<< (2 : UInt64))

/-- True iff `sharedAddr` read from `TCM[tcmSize - 4]` is a valid 4-byte-aligned TCM pointer. -/
def isValidSharedAddr (sharedAddr tcmSize : UInt64) : Bool :=
  sharedAddr != 0 && sharedAddr != 0xFFFFFFFF &&
  (sharedAddr &&& 3) == 0 && sharedAddr < tcmSize

/-- True iff `sharedAddr` read from `ramEnd - 4` is a valid firmware-written `pciedev_shared_t`
    pointer strictly inside `[ramBase, ramEnd)` and distinct from the pre-boot `nvramToken` (`dhd_pcie.c:14732`). -/
def isValidSharedAddrInRange (sharedAddr ramBase ramEnd nvramToken : UInt64) : Bool :=
  sharedAddr != 0 && sharedAddr != 0xFFFFFFFF &&
  sharedAddr != nvramToken &&
  (sharedAddr &&& 3) == 0 &&
  sharedAddr >= ramBase && sharedAddr < ramEnd

/-- Broadcom `SysMem` (`0x849`, `sbsysmem.h`) ROM/RAM bank count & bank-size decoders. -/
def sysmemRomBanks (coreInfo coreRev : UInt64) : UInt64 :=
  if coreRev >= 12 then (coreInfo >>> 24) &&& 0xFF else (coreInfo >>> 5) &&& 0x1F
def sysmemRamBanks (coreInfo coreRev : UInt64) : UInt64 :=
  if coreRev >= 12 then (coreInfo >>> 16) &&& 0xFF else coreInfo &&& 0x1F
def sysmemBankBytes (bankInfo : UInt64) : UInt64 :=
  ((bankInfo &&& 0x7F) + 1) <<< 13 -- `8192 * ((bankinfo & 0x7F) + 1)`

/-- Broadcom `ARMCR4` (`0x83E`, `siutils_host.c:269-274`) TCM bank size decoder (`bit 9 = 1 KiB vs 8 KiB`). -/
def armCr4BankBytes (bankInfo : UInt64) : UInt64 :=
  let shift : UInt64 := if (bankInfo &&& 0x200) != 0 then 10 else 13
  ((bankInfo &&& 0xFF) + 1) <<< shift

/-- Broadcom `DHD_BUS_BAR1_BPWIN` (`dhd_pcie.c:6832`) for a 4 MiB BAR2 aperture (`PCI_BAR1_WIN = 0x84`). -/
def bar2BpWindow (bpAddr : UInt64) : UInt64 := bpAddr &&& 0xFFC00000
def bar2WinOffset (bpAddr : UInt64) : UInt64 := bpAddr &&& 0x003FFFFF

/-- Rounds a byte count up to a 4-byte boundary. -/
def bcmRoundUp4 (n : UInt64) : UInt64 := (n + 3) &&& 0xFFFFFFFC

/-- Exact Broadcom NVRAM tail token (`dhd_pcie.c:12657`): `((~words) << 16) | (words & 0xFFFF)`
    where `words = ROUNDUP(nvramBytes, 4) / 4`. -/
def bcmNvramToken (nvramBytes : UInt64) : UInt64 :=
  let words := ((nvramBytes + 3) >>> 2) &&& 0xFFFF
  (((words ^^^ 0xFFFF) &&& 0xFFFF) <<< 16) ||| words

/-- Exact Broadcom reverse-TLV (`rTLV`) length word (`dhd_pcie.c:12121-12128`):
    - `DNGL_RTLV_TYPE_RNG_SIGNATURE (0xFEEDC0DE)` has NO upper-16-bit checksum!
    - All other rTLVs encode `((~alignedLen) << 16) | (alignedLen & 0xFFFF)`. -/
def bcmRtlvLenWord (rtlvType byteLen : UInt64) : UInt64 :=
  let aligned := (bcmRoundUp4 byteLen) &&& 0xFFFF
  if rtlvType == bcmRtlvRngSig then aligned
  else (((aligned ^^^ 0xFFFF) &&& 0xFFFF) <<< 16) ||| aligned

/-- Pure zero-allocation streaming state machine for Broadcom `process_nvram_vars`:
    Strips `#` comments, blank lines, and leading whitespace, and converts `\n`/`\r`
    after each `key=val` entry into `\0`.
    - `state`: `0 = LINE_START`, `1 = IN_ENTRY`, `2 = IN_COMMENT`
    - Returns `(emitBit <<< 32) | ((outByte &&& 0xFF) <<< 8) | nextState`. -/
def bcmNvramStep (state byte : UInt64) : UInt64 :=
  let b := byte &&& 0xFF
  if b == 0 then
    if state == 1 then ((1 : UInt64) <<< 32) -- terminate active entry with NUL, next=0
    else 0
  else if state == 2 then
    if b == 10 || b == 13 then 0 else 2 -- exit comment on LF/CR
  else if state == 0 then
    if b == 35 then 2 -- '#' enters comment
    else if b == 10 || b == 13 || b == 32 || b == 9 then 0 -- skip blank lines & leading ws
    else ((1 : UInt64) <<< 32) ||| (b <<< 8) ||| 1
  else
    -- state == 1 (IN_ENTRY)
    if b == 10 || b == 13 then ((1 : UInt64) <<< 32) -- emit NUL, next=0
    else ((1 : UInt64) <<< 32) ||| (b <<< 8) ||| 1

/-- Validates a Broadcom `FWPKG` combined firmware+signature 20-byte footer (`fwpkg_utils.c:45-47`). -/
def bcmFwpkgCheckHdr (magic0 magic1 ver pkgLen fileSize : UInt64) : Bool :=
  magic0 == bcmFwpkgMagic0 && magic1 == bcmFwpkgMagic1 &&
  ver == 1 && fileSize >= 20 && pkgLen <= fileSize

/-- Broadcom AXI EROM descriptor decoders (`aidmp.h:50-104`). -/
def eromIsEnd (ent : UInt64) : Bool := (ent &&& 0xF) == 0xF
def eromIsValidCi (ent : UInt64) : Bool := (ent &&& 0xF) == 0x1
def eromCiCoreId (cia : UInt64) : UInt64 := (cia >>> 8) &&& 0xFFF
def eromIsValidAddr (ent : UInt64) : Bool := (ent &&& 0x7) == 0x5
def eromAddrBase (asd : UInt64) : UInt64 := asd &&& 0xFFFFF000
def eromAddrType (asd : UInt64) : UInt64 := asd &&& 0xC0 -- 0x00=SLAVE, 0x40=BRIDGE, 0x80=SWRAP, 0xC0=MWRAP
def eromAddrHasSizeDesc (asd : UInt64) : Bool := (asd &&& 0x30) == 0x30
def eromAddrIs64 (asd : UInt64) : Bool := (asd &&& 0x08) != 0

theorem bar_mask_decode_and_alignment_exact :
    barMaskToSizeLog2 0xFFFF8004 = 15 ∧ -- 32 KiB 64-bit MEM BAR0
    barMaskToSizeLog2 0xFFFF0004 = 16 ∧ -- 64 KiB 64-bit MEM BAR0
    barMaskToSizeLog2 0xFFC00004 = 22 ∧ -- 4 MiB 64-bit MEM BAR2
    barMaskToSizeLog2 0xFF800004 = 23 ∧ -- 8 MiB 64-bit MEM BAR2
    barMaskToSizeLog2 0x00000000 = 0 ∧
    barMaskToSizeLog2 0xFFFFFFFF = 0 ∧
    -- Case 1 (BAR2 <= 4 MiB): BAR0 @ 0x60000000 < BAR2 @ 0x60400000 < CFG0 @ 0x60FFE000
    barWindowLimit (bar0AlignedBase 22) 16 < bar2AlignedBase 22 ∧
    barWindowLimit (bar2AlignedBase 22) 22 < pcie1Cfg0Base ∧
    (bar2AlignedBase 22 &&& 0x3FFFFF) = 0 ∧
    -- Case 2 (BAR2 == 8 MiB): BAR2 @ 0x60000000 < BAR0 @ 0x60800000 < CFG0 @ 0x60FFE000
    barWindowLimit (bar2AlignedBase 23) 23 < bar0AlignedBase 23 ∧
    barWindowLimit (bar0AlignedBase 23) 16 < pcie1Cfg0Base ∧
    (bar2AlignedBase 23 &&& 0x7FFFFF) = 0 ∧
    (bar0AlignedBase 23 &&& 0xFFFF) = 0 := by
  decide

theorem iatu_ob1_ob2_offsets_aligned :
    isValidPcie1MmioAddr (pcie1IatuOb1Base + iatuCr1) = true ∧
    isValidPcie1MmioAddr (pcie1IatuOb1Base + iatuUpperTarget) = true ∧
    isValidPcie1MmioAddr (pcie1IatuOb2Base + iatuCr1) = true ∧
    isValidPcie1MmioAddr (pcie1IatuOb2Base + iatuUpperTarget) = true ∧
    isValidPcie1MmioAddr pcie1Bar0BaseStd = true ∧
    isValidPcie1MmioAddr pcie1Bar0BaseHi = true ∧
    isValidPcie1MmioAddr pcie1Bar2Base4M = true ∧
    isValidPcie1MmioAddr pcie1Bar2Base8M = true := by
  decide

theorem chipcommon_chipid_decode_exact :
    decodeChipId 0x00124390 = bcmChipId4390 ∧
    decodeChipRev 0x00124390 = 2 ∧
    decodeChipPkg 0x00124390 = 1 ∧
    isBroadcomWifiId ((bcmDid4390D11be <<< 16) ||| pciVidBroadcom) = true := by
  decide

theorem bcm4383_live_silicon_and_tcm_verified :
    decodeChipId 0x10224383 = bcmChipId4383 ∧
    decodeChipRev 0x10224383 = 2 ∧
    decodeChipType 0x10224383 = 1 ∧
    isBroadcomWifiId ((bcmDid4383D11ax <<< 16) ||| pciVidBroadcom) = true ∧
    armCr4BankBytes 0x0000000F = 131072 ∧
    armCr4BankBytes 0x0000020F = 16384 ∧
    bar2BpWindow 0x006E0000 = 0x00400000 ∧
    bar2WinOffset 0x006E0000 = 0x002E0000 ∧
    bar2BpWindow 0x0085FFFC = 0x00800000 ∧
    bar2WinOffset 0x0085FFFC = 0x0005FFFC := by
  decide

theorem erom_descriptor_decode_exact :
    eromIsEnd 0x0000000F = true ∧
    eromIsValidCi 0x4BF80001 = true ∧
    eromCiCoreId 0x4BF80001 = bcmCoreChipCommon ∧
    eromCiCoreId 0x4BF83C01 = bcmCorePcie2 ∧
    eromCiCoreId 0x4BF83E01 = bcmCoreArmCr4 ∧
    eromCiCoreId 0x4BF84701 = bcmCoreArmCa7 ∧
    eromCiCoreId 0x4BF81201 = bcmCoreD11 ∧
    eromCiCoreId 0x4BF84901 = bcmCoreSysMem ∧
    eromIsValidAddr 0x18000005 = true ∧
    eromAddrBase 0x18000005 = bcmSiEnumBase ∧
    eromAddrType 0x18000005 = 0x00 ∧
    eromAddrType 0x18102085 = 0x80 ∧
    eromAddrHasSizeDesc 0x18000035 = true ∧
    eromAddrIs64 0x1800000D = true := by
  decide

/-- Verifies BOOKER NCI (`CID_TYPE = 6`) EROM2 decoder against the REAL live Pixel 9 Pro XL
    `BCM4390` Rev 5 words captured at `0x180070B0` (`CHIPID = 0x60054390`). -/
theorem nci_live_silicon_0x180070b0_verified :
    decodeChipType 0x60054390 = bcmSociNci ∧
    decodeChipId 0x60054390 = bcmChipId4390 ∧
    decodeChipRev 0x60054390 = 5 ∧
    nciOobrBase 0x180070B0 = 0x18006000 ∧
    nciErom1Base 0x180070B0 = 0x18007000 ∧
    -- Entry 0: 0x1851a000, 0x14000140 (BOOKER master iface for OOBR core @ +0x140)
    nciNodePtr 0x1851A000 = 0x1851A000 ∧
    nciNodeType 0x1851A000 = 0 ∧
    nciWordOffset 0x14000140 = 1 ∧
    nciCoreTypeErom1 0x14000140 = false ∧
    nciIsMaster 0x14000140 = true ∧
    nciCoreInfoOff 0x14000140 = 0x0140 ∧
    nciNextDescAddr 0x180070B0 0x14000140 = 0x180070B8 ∧
    -- Entry 1: 0x1851e000, 0x20200140, 0x18000004 (ChipCommon slave 0x18000000, 4 KiB)
    nciIsMaster 0x20200140 = false ∧
    nciWordOffset 0x20200140 = 2 ∧
    nciSlaveBase 0x18000004 = 0x18000000 ∧
    nciSlaveSize 0x18000004 = 0x00001000 ∧
    nciNextDescAddr 0x180070B8 0x20200140 = 0x180070C4 ∧
    -- Entry 2: 0x1851c000, 0x20000140, 0x1c000012 (slave 0x1C000000, 64 MiB)
    nciSlaveBase 0x1C000012 = 0x1C000000 ∧
    nciSlaveSize 0x1C000012 = 0x04000000 ∧
    nciNextDescAddr 0x180070C4 0x20000140 = 0x180070D0 ∧
    -- Entry 3: 0x1851b000, 0x140001c0 (next core @ OOBR +0x1C0)
    nciCoreInfoOff 0x140001C0 = 0x01C0 ∧
    nciDecodeCoreId 0x00000000 = bcmCoreChipCommon ∧
    nciDecodeCoreId 0x00000047 = bcmCoreArmCa7 ∧
    nciDecodeCoreId 0x0000083C = bcmCorePcie2 := by
  decide

theorem bcm_shared_addr_validation_exact :
    isValidSharedAddr 0x001F8000 0x00400000 = true ∧
    isValidSharedAddr 0x00000000 0x00400000 = false ∧
    isValidSharedAddr 0xFFFFFFFF 0x00400000 = false ∧
    isValidSharedAddr 0x001F8001 0x00400000 = false ∧
    isValidSharedAddr 0x00400000 0x00400000 = false := by
  decide

theorem bcm4390_sysmem_and_bar2_window_exact :
    bcm4390RamBase + bcm4390RamSize = bcm4390RamEnd ∧
    bcm4390RamEnd = 0x005C0000 ∧
    bar2BpWindow bcm4390RamBase = 0x00000000 ∧
    bar2WinOffset bcm4390RamBase = 0x002A0000 ∧
    bar2BpWindow (bcm4390RamEnd - 4) = 0x00400000 ∧
    bar2WinOffset (bcm4390RamEnd - 4) = 0x001BFFFC ∧
    sysmemBankBytes 0x0000000F = 0x00020000 ∧ -- 16 * 8 KiB = 128 KiB
    sysmemBankBytes 0x0000001F = 0x00040000 ∧ -- 32 * 8 KiB = 256 KiB
    sysmemRomBanks 0x050A0000 12 = 5 ∧
    sysmemRamBanks 0x050A0000 12 = 10 ∧
    sysmemRomBanks 0x000000A8 8 = 5 ∧
    sysmemRamBanks 0x000000A8 8 = 8 := by
  decide

theorem bcm_nvram_token_and_rtlv_exact :
    bcmNvramToken 0 = 0xFFFF0000 ∧
    bcmNvramToken 4 = 0xFFFE0001 ∧
    bcmNvramToken 22335 = 0xEA2F15D0 ∧ -- 22335 B -> 22336 B -> 5584 (0x15D0) words
    bcmRtlvLenWord bcmRtlvRngSig 128 = 0x00000080 ∧ -- RNG has NO upper-16 checksum!
    bcmRtlvLenWord bcmRtlvStatus 40 = 0xFFD70028 ∧
    bcmRtlvLenWord bcmRtlvMemMap 88 = 0xFFA70058 ∧
    bcmRtlvLenWord bcmRtlvEnd 0 = 0xFFFF0000 ∧
    -- NVRAM streaming state machine: '#' comment -> drop; LF -> exit comment; 'a=1\n' -> emit 'a','=','1',0
    bcmNvramStep 0 35 = 2 ∧
    bcmNvramStep 2 97 = 2 ∧
    bcmNvramStep 2 10 = 0 ∧
    bcmNvramStep 0 32 = 0 ∧
    bcmNvramStep 0 97 = (((1 : UInt64) <<< 32) ||| ((97 : UInt64) <<< 8) ||| (1 : UInt64)) ∧
    bcmNvramStep 1 10 = ((1 : UInt64) <<< 32) ∧
    bcmFwpkgCheckHdr bcmFwpkgMagic0 bcmFwpkgMagic1 1 2516955 2516975 = true ∧
    bcmFwpkgCheckHdr 0x12345678 bcmFwpkgMagic1 1 100 200 = false := by
  decide

theorem bcm_shared_addr_vs_nvram_token_exact :
    isValidSharedAddrInRange 0x005B8000 bcm4390RamBase bcm4390RamEnd 0xEA2F15D0 = true ∧
    isValidSharedAddrInRange 0xEA2F15D0 bcm4390RamBase bcm4390RamEnd 0xEA2F15D0 = false ∧
    isValidSharedAddrInRange 0x005B8000 bcm4390RamBase bcm4390RamEnd 0x005B8000 = false ∧
    isValidSharedAddrInRange 0x0029FFFC bcm4390RamBase bcm4390RamEnd 0xEA2F15D0 = false ∧
    isValidSharedAddrInRange 0x005C0000 bcm4390RamBase bcm4390RamEnd 0xEA2F15D0 = false ∧
    isValidSharedAddrInRange 0x005B8002 bcm4390RamBase bcm4390RamEnd 0xEA2F15D0 = false ∧
    isValidSharedAddrInRange 0x00000000 bcm4390RamBase bcm4390RamEnd 0xEA2F15D0 = false := by
  decide

/-! ### Link-Guarded Runtime Helpers for BAR0/BAR2, iATU OB1/OB2, EROM & TCM -/

private def isPcie1LinkedL0 : BaseIO Bool := do
  let pmu ← hwRead32 pmuPcie1PhyCtrl
  if (pmu.toUInt64 &&& 1) == 0 then return false
  let ltssm := (← hwRead32 (pcie1ElbiBase + elbiRdlhLinkup)).toUInt64 &&& ltssmStateMask
  return ltssm == ltssmStateL0

private def setupIatuMemRegion (obBase baseAddr limitAddr : UInt64) : BaseIO UInt64 := do
  hwWrite32 (obBase + iatuLowerBase) baseAddr.toUInt32
  hwWrite32 (obBase + iatuUpperBase) 0x00000000
  hwWrite32 (obBase + iatuLimit) limitAddr.toUInt32
  hwWrite32 (obBase + iatuLowerTarget) baseAddr.toUInt32
  hwWrite32 (obBase + iatuUpperTarget) 0x00000000
  hwWrite32 (obBase + iatuCr1) 0x00000000 -- PCIE_ATU_TYPE_MEM
  hwWrite32 (obBase + iatuCr2) 0x80000000 -- PCIE_ATU_ENABLE
  pollRegBit (obBase + iatuCr2) 0x80000000 1000

/-- Probes BAR0 & BAR2 sizes on the linked `BCM4390` endpoint (`0x60FFE000`), clears PMCSR to `D0`,
    assigns non-overlapping aligned addresses (`BAR0 = 0x60000000`, `BAR2 = 0x60400000` or `0x60800000`),
    enables `PCI_COMMAND = MEM_SPACE | BUS_MASTER (0x0006)`, and programs DWC iATU Outbound Regions 1 & 2!
    Returns packed 64-bit summary:
      `[63:56]=bar0SizeLog2 | [55:48]=bar2SizeLog2 | [47:32]=cmdReg16 | [31:0]=bar0Lo32`
    or `0` if PCIe1 is not linked (`S_L0`) or iATU failed. -/
@[export silo_wifi_pcie1_enum_bars]
def wifiPcie1EnumBars : BaseIO UInt64 := do
  let linked ← isPcie1LinkedL0
  if !linked then return 0

  -- Clear PMCSR D-state bits `[1:0]` to D0 if PM Cap (ID = 0x01) is at offset 0x48
  let pmCap ← hwRead32 (pcie1Cfg0Base + pciCfgPmCap)
  if (pmCap.toUInt64 &&& 0xFF) == 0x01 then
    let pmCsr ← hwRead32 (pcie1Cfg0Base + pciCfgPmCsr)
    if (pmCsr.toUInt64 &&& 0x3) != 0 then
      hwWrite32 (pcie1Cfg0Base + pciCfgPmCsr) (pmCsr &&& 0xFFFFFFFC)
      delayMs 10

  -- Disable MEM/MASTER while probing BAR0 & BAR2 masks
  let cmd0 ← hwRead32 (pcie1Cfg0Base + pciCfgCommand)
  hwWrite32 (pcie1Cfg0Base + pciCfgCommand) (cmd0 &&& 0xFFFFFFF8)

  -- Probe BAR0 (`0x10`) & BAR2 (`0x18`) sizes
  hwWrite32 (pcie1Cfg0Base + pciCfgBar0Lo) 0xFFFFFFFF
  hwWrite32 (pcie1Cfg0Base + pciCfgBar0Hi) 0xFFFFFFFF
  let b0Mask := (← hwRead32 (pcie1Cfg0Base + pciCfgBar0Lo)).toUInt64
  let b0LgRaw := barMaskToSizeLog2 b0Mask
  let b0Lg : UInt64 := if b0LgRaw >= 12 && b0LgRaw <= 20 then b0LgRaw else 15 -- fallback 32 KiB

  hwWrite32 (pcie1Cfg0Base + pciCfgBar2Lo) 0xFFFFFFFF
  hwWrite32 (pcie1Cfg0Base + pciCfgBar2Hi) 0xFFFFFFFF
  let b2Mask := (← hwRead32 (pcie1Cfg0Base + pciCfgBar2Lo)).toUInt64
  let b2LgRaw := barMaskToSizeLog2 b2Mask
  let b2Lg : UInt64 := if b2LgRaw >= 16 && b2LgRaw <= 23 then b2LgRaw else 22 -- fallback 4 MiB

  -- Assign aligned non-overlapping BAR0 & BAR2 (both strictly < CFG0 0x60FFE000)
  let b0Base := bar0AlignedBase b2Lg
  let b2Base := bar2AlignedBase b2Lg
  hwWrite32 (pcie1Cfg0Base + pciCfgBar0Lo) b0Base.toUInt32
  hwWrite32 (pcie1Cfg0Base + pciCfgBar0Hi) 0x00000000
  hwWrite32 (pcie1Cfg0Base + pciCfgBar2Lo) b2Base.toUInt32
  hwWrite32 (pcie1Cfg0Base + pciCfgBar2Hi) 0x00000000

  -- Enable MEM_SPACE (0x2) | BUS_MASTER (0x4)
  hwWrite32 (pcie1Cfg0Base + pciCfgCommand) ((cmd0 &&& 0xFFFF0000) ||| 0x0006)
  let cmd1 := (← hwRead32 (pcie1Cfg0Base + pciCfgCommand)).toUInt64 &&& 0xFFFF

  -- Program iATU Outbound Region 1 (BAR0) and Region 2 (BAR2)
  let b0Lim := barWindowLimit b0Base b0Lg
  let b2Lim := barWindowLimit b2Base b2Lg
  let ok1 ← setupIatuMemRegion pcie1IatuOb1Base b0Base b0Lim
  let ok2 ← setupIatuMemRegion pcie1IatuOb2Base b2Base b2Lim
  if ok1 == 0 || ok2 == 0 then return 0

  -- Point PCI_BAR0_WIN to ChipCommon (`0x18000000`) by default
  hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) bcmSiEnumBase.toUInt32
  let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)

  return ((b0Lg &&& 0xFF) <<< 56) |||
         ((b2Lg &&& 0xFF) <<< 48) |||
         (cmd1 <<< 32) |||
         (b0Base &&& 0xFFFFFFFF)

/-- Helper: returns verified active BAR0 host address (`0x60000000` or `0x60800000`), or `0` if unconfigured. -/
private def getActiveBar0Base : BaseIO UInt64 := do
  let linked ← isPcie1LinkedL0
  if !linked then return 0
  let b0 := (← hwRead32 (pcie1Cfg0Base + pciCfgBar0Lo)).toUInt64 &&& 0xFFFFFFF0
  if b0 == pcie1Bar0BaseStd || b0 == pcie1Bar0BaseHi then return b0
  else return 0

/-- Link-guarded Broadcom backplane 32-bit read via `PCI_BAR0_WIN (CFG0 + 0x80)` + assigned `BAR0`.
    Returns `0xFFFFFFFF` if not linked (`S_L0`), BAR0 unassigned, or `regOff` unaligned / `>= 0x1000`. -/
@[export silo_wifi_bcm_read_bar0]
def wifiBcmReadBar0 (winAddr regOff : UInt32) : BaseIO UInt32 := do
  let off := regOff.toUInt64
  if (off &&& 3) != 0 || off >= 0x1000 then return 0xFFFFFFFF
  let b0Base ← getActiveBar0Base
  if b0Base == 0 then return 0xFFFFFFFF
  let page := winAddr.toUInt64 &&& 0xFFFFF000
  hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) page.toUInt32
  let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win) -- flush posted CFG0 write before BAR0 MMIO
  hwRead32 (b0Base + off)

/-- Link-guarded Broadcom backplane 32-bit write via `PCI_BAR0_WIN (CFG0 + 0x80)` + assigned `BAR0`. -/
@[export silo_wifi_bcm_write_bar0]
def wifiBcmWriteBar0 (winAddr regOff val : UInt32) : BaseIO Unit := do
  let off := regOff.toUInt64
  if (off &&& 3) != 0 || off >= 0x1000 then return ()
  let b0Base ← getActiveBar0Base
  if b0Base == 0 then return ()
  let page := winAddr.toUInt64 &&& 0xFFFFF000
  hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) page.toUInt32
  let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
  hwWrite32 (b0Base + off) val

/-- Probes Broadcom `ChipCommon` (`0x18000000`) over `BAR0` (`CHIPID`, `CAPABILITIES`, `CHIPSTATUS`, `EROM_PTR`).
    Returns `(1 <<< 63) | ((eromPtr & 0x7FFFFFFF) <<< 32) | chipId32`, or `0` on failure. -/
@[export silo_wifi_bcm_probe_backplane]
def wifiBcmProbeBackplane : BaseIO UInt64 := do
  let b0Base ← getActiveBar0Base
  if b0Base == 0 then return 0
  hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) bcmSiEnumBase.toUInt32
  let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
  let chipId := (← hwRead32 (b0Base + bcmCcRegChipId)).toUInt64
  if chipId == 0 || chipId == 0xFFFFFFFF then return 0
  let _ ← hwRead32 (b0Base + bcmCcRegCaps)
  let _ ← hwRead32 (b0Base + bcmCcRegChipStatus)
  let eromPtr := (← hwRead32 (b0Base + bcmCcRegEromPtr)).toUInt64
  return ((1 : UInt64) <<< 63) ||| ((eromPtr &&& 0x7FFFFFFF) <<< 32) ||| (chipId &&& 0xFFFFFFFF)

/-- Helper to read a 32-bit EROM word at arbitrary backplane physical address `bpAddr`. -/
private def readBackplane32 (b0Base bpAddr : UInt64) : BaseIO UInt64 := do
  let page := bpAddr &&& 0xFFFFF000
  let off := bpAddr &&& 0x00000FFC
  hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) page.toUInt32
  let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
  let v ← hwRead32 (b0Base + off)
  return v.toUInt64

/-- Walks Broadcom AXI EROM entries starting at `addr` (up to `fuel` words), discovering:
      - `presentMask`: bit0=CC(0x800), bit1=PCIe2(0x83C), bit2=ARMCR4(0x83E), bit3=ARMCA7(0x847),
                       bit4=D11(0x812), bit5=SysMem/SOCRAM(0x849/0x80E)
      - `d11Count`   : number of 802.11 D11 MAC cores
      - `armCoreId`  : `0x83E` (CR4) or `0x847` (CA7)
      - `armWrapPage`: 20-bit page (`addr >> 12`) of ARM core AIDMP wrapper (`AD_ST_SWRAP`/`MWRAP`)
      - `pcie2Page`  : 20-bit page (`addr >> 12`) of PCIe2 core slave base (`AD_ST_SLAVE`). -/
private partial def walkEromLoop
    (b0Base addr curCid presentMask d11Count armCoreId armWrapPage pcie2Page : UInt64)
    (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then
    return ((presentMask &&& 0xFF) <<< 56) |||
           ((d11Count &&& 0xF) <<< 52) |||
           ((armCoreId &&& 0xFFF) <<< 40) |||
           ((armWrapPage &&& 0xFFFFF) <<< 20) |||
           (pcie2Page &&& 0xFFFFF)
  let ent ← readBackplane32 b0Base addr
  if ent == 0 || ent == 0xFFFFFFFF || eromIsEnd ent then
    return ((presentMask &&& 0xFF) <<< 56) |||
           ((d11Count &&& 0xF) <<< 52) |||
           ((armCoreId &&& 0xFFF) <<< 40) |||
           ((armWrapPage &&& 0xFFFFF) <<< 20) |||
           (pcie2Page &&& 0xFFFFF)
  if eromIsValidCi ent then
    let cid := eromCiCoreId ent
    let m1 :=
      if cid == bcmCoreChipCommon then presentMask ||| 0x01
      else if cid == bcmCorePcie2 then presentMask ||| 0x02
      else if cid == bcmCoreArmCr4 then presentMask ||| 0x04
      else if cid == bcmCoreArmCa7 then presentMask ||| 0x08
      else if cid == bcmCoreD11 then presentMask ||| 0x10
      else if cid == bcmCoreSysMem || cid == bcmCoreSocRam then presentMask ||| 0x20
      else presentMask
    let d11' := if cid == bcmCoreD11 && d11Count < 15 then d11Count + 1 else d11Count
    let armId' :=
      if cid == bcmCoreArmCr4 || cid == bcmCoreArmCa7 then cid else armCoreId
    -- Skip CompIdentB immediately following CompIdentA (`addr + 8`)
    walkEromLoop b0Base (addr + 8) cid m1 d11' armId' armWrapPage pcie2Page (fuel - 1)
  else if eromIsValidAddr ent then
    let basePage := (eromAddrBase ent) >>> 12
    let atype := eromAddrType ent
    let pcie2' :=
      if curCid == bcmCorePcie2 && atype == 0x00 && pcie2Page == 0 then basePage else pcie2Page
    let armW' :=
      if (curCid == bcmCoreArmCr4 || curCid == bcmCoreArmCa7) &&
         (atype == 0x80 || atype == 0xC0) && armWrapPage == 0 then basePage else armWrapPage
    -- Compute step across optional 64-bit addr hi word + optional SizeDesc (+64-bit size hi word)
    let stepAddr : UInt64 := if eromAddrIs64 ent then 8 else 4
    let nextAddr ←
      if eromAddrHasSizeDesc ent then do
        let szd ← readBackplane32 b0Base (addr + stepAddr)
        let stepSz : UInt64 := if (szd &&& 0x08) != 0 then 8 else 4
        pure (addr + stepAddr + stepSz)
      else
        pure (addr + stepAddr)
    walkEromLoop b0Base nextAddr curCid presentMask d11Count armCoreId armW' pcie2' (fuel - 1)
  else
    -- Master port descriptor or non-valid padding word: advance by 4 bytes
    walkEromLoop b0Base (addr + 4) curCid presentMask d11Count armCoreId armWrapPage pcie2Page (fuel - 1)

/-- Walks Broadcom BOOKER NCI (`CID_TYPE = 6`) EROM2 entries (`nciutils.c:1120-1180`),
    resolving `core_info` via `OOBR`/`EROM1` and advancing strictly by `wordoffset`. -/
private partial def walkNciEromLoop
    (b0Base addr oobrBase erom1Base lastD11Off presentMask d11Count armCoreId armWrapPage pcie2Page : UInt64)
    (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then
    return ((presentMask &&& 0xFF) <<< 56) |||
           ((d11Count &&& 0xF) <<< 52) |||
           ((armCoreId &&& 0xFFF) <<< 40) |||
           ((armWrapPage &&& 0xFFFFF) <<< 20) |||
           (pcie2Page &&& 0xFFFFF)
  let desc0 ← readBackplane32 b0Base addr
  if desc0 == 0 || desc0 == 0xFFFFFFFF then
    return ((presentMask &&& 0xFF) <<< 56) |||
           ((d11Count &&& 0xF) <<< 52) |||
           ((armCoreId &&& 0xFFF) <<< 40) |||
           ((armWrapPage &&& 0xFFFFF) <<< 20) |||
           (pcie2Page &&& 0xFFFFF)
  let desc1 ← readBackplane32 b0Base (addr + 4)
  let woff := nciWordOffset desc1
  let cOff := nciCoreInfoOff desc1
  let cBase := if nciCoreTypeErom1 desc1 then erom1Base else oobrBase
  let coreInfo ← readBackplane32 b0Base (cBase + cOff)
  let cid := nciDecodeCoreId coreInfo
  let m1 :=
    if cid == bcmCoreChipCommon then presentMask ||| 0x01
    else if cid == bcmCorePcie2 then presentMask ||| 0x02
    else if cid == bcmCoreArmCr4 then presentMask ||| 0x04
    else if cid == bcmCoreArmCa7 then presentMask ||| 0x08
    else if cid == bcmCoreD11 then presentMask ||| 0x10
    else if cid == bcmCoreSysMem || cid == bcmCoreSocRam then presentMask ||| 0x20
    else presentMask
  let isNewD11 := cid == bcmCoreD11 && cOff != lastD11Off
  let d11' := if isNewD11 && d11Count < 15 then d11Count + 1 else d11Count
  let lastD11' := if cid == bcmCoreD11 then cOff else lastD11Off
  let armId' :=
    if cid == bcmCoreArmCr4 || cid == bcmCoreArmCa7 then cid else armCoreId
  let nodePage := (nciNodePtr desc0) >>> 12
  let armW' :=
    if (cid == bcmCoreArmCr4 || cid == bcmCoreArmCa7) && armWrapPage == 0 && nodePage != 0 then
      nodePage
    else armWrapPage
  let pcie2' ←
    if cid == bcmCorePcie2 && !nciIsMaster desc1 && woff >= 2 && pcie2Page == 0 then do
      let adesc ← readBackplane32 b0Base (addr + 8)
      pure ((nciSlaveBase adesc) >>> 12)
    else
      pure pcie2Page
  if woff == 0 then
    return ((m1 &&& 0xFF) <<< 56) |||
           ((d11' &&& 0xF) <<< 52) |||
           ((armId' &&& 0xFFF) <<< 40) |||
           ((armW' &&& 0xFFFFF) <<< 20) |||
           (pcie2' &&& 0xFFFFF)
  else
    let nextAddr := nciNextDescAddr addr desc1
    walkNciEromLoop b0Base nextAddr oobrBase erom1Base lastD11' m1 d11' armId' armW' pcie2' (fuel - 1)

/-- Walks the live Broadcom `BCM4390` EROM table starting at `ChipCommon + 0xFC`.
    Automatically dispatches `CID_TYPE = 6` (BOOKER NCI, live `BCM4390` Rev 5) vs classic `CID_TYPE = 1` (AXI).
    Returns packed 64-bit discovery word:
      `[63:56]=coreMask | [55:52]=d11Count | [51:40]=armCoreId |
       [39:20]=armWrapPage (<<12 = addr) | [19:0]=pcie2Page (<<12 = addr)`. -/
@[export silo_wifi_bcm_probe_erom]
def wifiBcmProbeErom : BaseIO UInt64 := do
  let b0Base ← getActiveBar0Base
  if b0Base == 0 then return 0
  let chipId ← readBackplane32 b0Base (bcmSiEnumBase + bcmCcRegChipId)
  let eromPtr ← readBackplane32 b0Base (bcmSiEnumBase + bcmCcRegEromPtr)
  if eromPtr < 0x18000000 || eromPtr >= 0x19000000 then return 0
  let res ←
    if decodeChipType chipId == bcmSociNci then
      walkNciEromLoop b0Base eromPtr (nciOobrBase eromPtr) (nciErom1Base eromPtr) 0xFFFF 0 0 0 0 0 256
    else
      walkEromLoop b0Base eromPtr 0 0 0 0 0 0 256
  -- Restore PCI_BAR0_WIN to ChipCommon (`0x18000000`)
  hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) bcmSiEnumBase.toUInt32
  let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
  return res

/-- Walks NCI EROM2 to locate `(wrapBase <<< 32) | coreBase` for a specific Broadcom `targetCid`. -/
private partial def findCoreNciLoop
    (b0Base addr oobrBase erom1Base targetCid foundWrap foundCore : UInt64)
    (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return (foundWrap <<< 32) ||| (foundCore &&& 0xFFFFFFFF)
  let desc0 ← readBackplane32 b0Base addr
  if desc0 == 0 || desc0 == 0xFFFFFFFF then
    return (foundWrap <<< 32) ||| (foundCore &&& 0xFFFFFFFF)
  let desc1 ← readBackplane32 b0Base (addr + 4)
  let woff := nciWordOffset desc1
  let cOff := nciCoreInfoOff desc1
  let cBase := if nciCoreTypeErom1 desc1 then erom1Base else oobrBase
  let coreInfo ← readBackplane32 b0Base (cBase + cOff)
  let cid := nciDecodeCoreId coreInfo
  let w' := if cid == targetCid && foundWrap == 0 then nciNodePtr desc0 else foundWrap
  let c' ←
    if cid == targetCid && !nciIsMaster desc1 && woff >= 2 && foundCore == 0 then do
      let adesc ← readBackplane32 b0Base (addr + 8)
      pure (nciSlaveBase adesc)
    else
      pure foundCore
  if w' != 0 && c' != 0 then
    return (w' <<< 32) ||| (c' &&& 0xFFFFFFFF)
  else if woff == 0 then
    return (w' <<< 32) ||| (c' &&& 0xFFFFFFFF)
  else
    findCoreNciLoop b0Base (nciNextDescAddr addr desc1) oobrBase erom1Base targetCid w' c' (fuel - 1)

/-- Walks classic `CID_TYPE = 1` EROM to locate `(wrapBase <<< 32) | coreBase` for `targetCid`. -/
private partial def findCoreAiLoop
    (b0Base addr curCid targetCid foundWrap foundCore : UInt64)
    (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return (foundWrap <<< 32) ||| (foundCore &&& 0xFFFFFFFF)
  let ent ← readBackplane32 b0Base addr
  if ent == 0 || ent == 0xFFFFFFFF || eromIsEnd ent then
    return (foundWrap <<< 32) ||| (foundCore &&& 0xFFFFFFFF)
  if eromIsValidCi ent then
    findCoreAiLoop b0Base (addr + 8) (eromCiCoreId ent) targetCid foundWrap foundCore (fuel - 1)
  else if eromIsValidAddr ent then
    let atype := eromAddrType ent
    let baseA := eromAddrBase ent
    let c' := if curCid == targetCid && atype == 0x00 && foundCore == 0 then baseA else foundCore
    let w' := if curCid == targetCid && (atype == 0x80 || atype == 0xC0) && foundWrap == 0 then baseA else foundWrap
    let stepAddr : UInt64 := if eromAddrIs64 ent then 8 else 4
    let nextAddr ←
      if eromAddrHasSizeDesc ent then do
        let szd ← readBackplane32 b0Base (addr + stepAddr)
        let stepSz : UInt64 := if (szd &&& 0x08) != 0 then 8 else 4
        pure (addr + stepAddr + stepSz)
      else
        pure (addr + stepAddr)
    if w' != 0 && c' != 0 then
      return (w' <<< 32) ||| (c' &&& 0xFFFFFFFF)
    else
      findCoreAiLoop b0Base nextAddr curCid targetCid w' c' (fuel - 1)
  else
    findCoreAiLoop b0Base (addr + 4) curCid targetCid foundWrap foundCore (fuel - 1)

/-- Locates `(wrapBase <<< 32) | coreBase` for any Broadcom core (`0x800` CC, `0x812` D11,
    `0x83C` PCIe2, `0x83E` ARMCR4, `0x847` ARMCA7, `0x849` SysMem) on both NCI (`CID_TYPE=6`) & AI EROMs! -/
@[export silo_wifi_bcm_find_core_base]
def wifiBcmFindCoreBase (coreId : UInt32) : BaseIO UInt64 := do
  let b0Base ← getActiveBar0Base
  if b0Base == 0 then return 0
  let chipId ← readBackplane32 b0Base (bcmSiEnumBase + bcmCcRegChipId)
  let eromPtr ← readBackplane32 b0Base (bcmSiEnumBase + bcmCcRegEromPtr)
  if eromPtr < 0x18000000 || eromPtr >= 0x19000000 then return 0
  let res ←
    if decodeChipType chipId == bcmSociNci then
      findCoreNciLoop b0Base eromPtr (nciOobrBase eromPtr) (nciErom1Base eromPtr) coreId.toUInt64 0 0 256
    else
      findCoreAiLoop b0Base eromPtr 0 coreId.toUInt64 0 0 256
  hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) bcmSiEnumBase.toUInt32
  let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
  return res

/-- Helper: returns verified active BAR2 host address (`0x60400000` or `0x60000000`), or `0` if unconfigured. -/
private def getActiveBar2Base : BaseIO UInt64 := do
  let linked ← isPcie1LinkedL0
  if !linked then return 0
  let b2 := (← hwRead32 (pcie1Cfg0Base + pciCfgBar2Lo)).toUInt64 &&& 0xFFFFFFF0
  if b2 == pcie1Bar2Base4M || b2 == pcie1Bar2Base8M then return b2
  else return 0

/-- Helper: switches Broadcom `PCI_BAR1_WIN (CFG0 + 0x84)` (the backplane window register for
    host PCIe BAR2 / `DHD_PCIE_MEM_BAR1`) only when `bpAddr` falls in a different 4 MiB window. -/
private def ensureBar1Win (bpAddr : UInt64) : BaseIO Unit := do
  let wantWin := bar2BpWindow bpAddr
  let curWin := (← hwRead32 (pcie1Cfg0Base + pciCfgBar1Win)).toUInt64 &&& 0xFFC00000
  if curWin != wantWin then
    hwWrite32 (pcie1Cfg0Base + pciCfgBar1Win) wantWin.toUInt32
    let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar1Win)

private def ramRead32 (b2Base bpAddr : UInt64) : BaseIO UInt64 := do
  ensureBar1Win bpAddr
  return (← hwRead32 (b2Base + bar2WinOffset bpAddr)).toUInt64

private def ramWrite32 (b2Base bpAddr val : UInt64) : BaseIO Unit := do
  ensureBar1Win bpAddr
  hwWrite32 (b2Base + bar2WinOffset bpAddr) val.toUInt32

/-- Programs Broadcom `PCI_BAR1_WIN (CFG0 + 0x84)` (backplane window for PCIe BAR2 / `DHD_PCIE_MEM_BAR1`).
    `bpWin` must be 4 MiB aligned (`(bpWin & 0x3FFFFF) == 0`). Returns readback, or `0xFFFFFFFF` on guard failure. -/
@[export silo_wifi_bcm_set_bar2_win]
def wifiBcmSetBar2Win (bpWin : UInt32) : BaseIO UInt32 := do
  let w64 := bpWin.toUInt64
  if (w64 &&& 0x003FFFFF) != 0 then return 0xFFFFFFFF
  let linked ← isPcie1LinkedL0
  if !linked then return 0xFFFFFFFF
  hwWrite32 (pcie1Cfg0Base + pciCfgBar1Win) w64.toUInt32
  hwRead32 (pcie1Cfg0Base + pciCfgBar1Win)

/-- Safe bounds-checked 32-bit read from `BCM4390` BAR2 TCM RAM (`off < 4 MiB`, 4-byte aligned,
    within currently active `PCI_BAR1_WIN`). Returns `0xFFFFFFFF` on guard failure. -/
@[export silo_wifi_bcm_tcm_read32]
def wifiBcmTcmRead32 (off : UInt32) : BaseIO UInt32 := do
  let off64 := off.toUInt64
  if (off64 &&& 3) != 0 || off64 >= 0x00400000 then return 0xFFFFFFFF
  let b2 ← getActiveBar2Base
  if b2 == 0 then return 0xFFFFFFFF
  hwRead32 (b2 + off64)

/-- Safe bounds-checked 32-bit write to `BCM4390` BAR2 TCM RAM (`off < 4 MiB`, 4-byte aligned,
    within currently active `PCI_BAR1_WIN`). Returns `1` on success, `0` on guard failure. -/
@[export silo_wifi_bcm_tcm_write32]
def wifiBcmTcmWrite32 (off val : UInt32) : BaseIO UInt32 := do
  let off64 := off.toUInt64
  if (off64 &&& 3) != 0 || off64 >= 0x00400000 then return 0
  let b2 ← getActiveBar2Base
  if b2 == 0 then return 0
  hwWrite32 (b2 + off64) val
  return 1

/-- Auto-window-switching 32-bit read from any Broadcom dongle backplane RAM address (`bpAddr < 16 MiB`,
    e.g., BCM4390 `0x002A0000..0x005BFFFC` or BCM4383 `0x006E0000+`), updating `PCI_BAR1_WIN (0x84)` across 4 MiB boundaries. -/
@[export silo_wifi_bcm_ram_read32]
def wifiBcmRamRead32 (bpAddr : UInt32) : BaseIO UInt32 := do
  let a64 := bpAddr.toUInt64
  if (a64 &&& 3) != 0 || a64 >= 0x01000000 then return 0xFFFFFFFF
  let b2 ← getActiveBar2Base
  if b2 == 0 then return 0xFFFFFFFF
  return (← ramRead32 b2 a64).toUInt32

/-- Auto-window-switching 32-bit write to any Broadcom dongle backplane RAM address (`bpAddr < 16 MiB`,
    e.g., BCM4390 `0x002A0000..0x005BFFFC` or BCM4383 `0x006E0000+`), updating `PCI_BAR1_WIN (0x84)` across 4 MiB boundaries. -/
@[export silo_wifi_bcm_ram_write32]
def wifiBcmRamWrite32 (bpAddr val : UInt32) : BaseIO UInt32 := do
  let a64 := bpAddr.toUInt64
  if (a64 &&& 3) != 0 || a64 >= 0x01000000 then return 0
  let b2 ← getActiveBar2Base
  if b2 == 0 then return 0
  ramWrite32 b2 a64 val.toUInt64
  return 1

/-- Scans BOOKER NCI EROM2 to return the OOBR `dmp_ctrl` backplane address (`oobrBase + cOff + 0x08`,
    `nciutils.c:905, 2568-2625`) for `targetCid` (e.g., `ARMCA7 = 0x847`), or `0` if not found. -/
private partial def findNciDmpCtrlLoop
    (b0Base addr oobrBase erom1Base targetCid : UInt64) (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let desc0 ← readBackplane32 b0Base addr
  if desc0 == 0 || desc0 == 0xFFFFFFFF then return 0
  let desc1 ← readBackplane32 b0Base (addr + 4)
  let woff := nciWordOffset desc1
  let cOff := nciCoreInfoOff desc1
  let isErom1 := nciCoreTypeErom1 desc1
  let cBase := if isErom1 then erom1Base else oobrBase
  let coreInfo ← readBackplane32 b0Base (cBase + cOff)
  let cid := nciDecodeCoreId coreInfo
  if cid == targetCid && !isErom1 then
    return oobrBase + cOff + bcmNciDmpCtrlOff
  if woff == 0 then return 0
  findNciDmpCtrlLoop b0Base (nciNextDescAddr addr desc1) oobrBase erom1Base targetCid (fuel - 1)

private def findNciCoreDmpCtrlAddr (b0Base targetCid : UInt64) : BaseIO UInt64 := do
  let chipId ← readBackplane32 b0Base (bcmSiEnumBase + bcmCcRegChipId)
  if decodeChipType chipId != bcmSociNci then return 0
  let eromPtr ← readBackplane32 b0Base (bcmSiEnumBase + bcmCcRegEromPtr)
  if eromPtr < 0x18000000 || eromPtr >= 0x19000000 then return 0
  findNciDmpCtrlLoop b0Base eromPtr (nciOobrBase eromPtr) (nciErom1Base eromPtr) targetCid 256

private partial def sumSysmemBanksLoop
    (b0Base sysBase bankIdx rem acc : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return acc
  hwWrite32 (b0Base + bcmSysMemBankIdx) bankIdx.toUInt32
  let binfo := (← hwRead32 (b0Base + bcmSysMemBankInfo)).toUInt64
  let bsz := sysmemBankBytes binfo
  sumSysmemBanksLoop b0Base sysBase (bankIdx + 1) (rem - 1) (acc + bsz)

private def measureSysmemBytes (b0Base : UInt64) : BaseIO UInt64 := do
  let smFound ← wifiBcmFindCoreBase bcmCoreSysMem.toUInt32
  let smBase := smFound &&& 0xFFFFF000
  if smBase < 0x18000000 || smBase >= 0x18100000 then return 0
  hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) smBase.toUInt32
  let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
  let ci := (← hwRead32 (b0Base + bcmSysMemCoreInfo)).toUInt64
  -- SysMem corerev >= 12 uses V2 bitfields [31:24]=romnb, [23:16]=srnb (`sbsysmem.h:168-181`)
  let coreRev : UInt64 := if (ci >>> 16) != 0 then 12 else 8
  let nrb := sysmemRomBanks ci coreRev
  let nb := sysmemRamBanks ci coreRev
  let nbClamped := if nb <= 64 then nb else 64
  let total ← sumSysmemBanksLoop b0Base smBase nrb nbClamped 0
  hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) bcmSiEnumBase.toUInt32
  let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
  return total

/-- Pure export: computes Broadcom NVRAM tail length token `((~words) << 16) | words` (`dhd_pcie.c:12657`). -/
@[export silo_wifi_bcm_nvram_token]
def wifiBcmNvramToken (nvramBytes : UInt32) : UInt32 :=
  (bcmNvramToken nvramBytes.toUInt64).toUInt32

/-- Pure export: zero-allocation streaming state machine for Broadcom `process_nvram_vars`
    (strips `#` comments & blank lines, NUL-terminates `key=val` entries).
    Returns `(emitBit <<< 32) | ((outByte &&& 0xFF) <<< 8) | nextState`. -/
@[export silo_wifi_bcm_nvram_step]
def wifiBcmNvramStep (state byte : UInt32) : UInt64 :=
  bcmNvramStep state.toUInt64 byte.toUInt64

/-- Pure export: validates Broadcom `FWPKG` combined firmware+signature footer (`0xDEAD2BAD` / `0xFEE1DEAD`). -/
@[export silo_wifi_bcm_fwpkg_check_hdr]
def wifiBcmFwpkgCheckHdr (magic0 magic1 ver pkgLen fileSize : UInt32) : UInt32 :=
  if bcmFwpkgCheckHdr magic0.toUInt64 magic1.toUInt64 ver.toUInt64 pkgLen.toUInt64 fileSize.toUInt64 then 1 else 0

private partial def writeZeroWordsLoop (b2Base addr count : UInt64) : BaseIO Unit := do
  if count == 0 then return ()
  ramWrite32 b2Base addr 0
  writeZeroWordsLoop b2Base (addr + 4) (count - 1)

private partial def writeRngWordsLoop (b2Base addr idx : UInt64) : BaseIO Unit := do
  if idx >= 32 then return ()
  -- Deterministic non-zero 128 B entropy seed (32 words) for Broadcom `DNGL_RTLV_TYPE_RNG_SIGNATURE`
  let w := ((0xA5C35A3C : UInt64) ^^^ (idx <<< 24) ^^^ (idx <<< 12) ^^^ (idx + 0x51100001)) &&& 0xFFFFFFFF
  ramWrite32 b2Base (addr + (idx <<< 2)) w
  writeRngWordsLoop b2Base addr (idx + 1)

/-- Writes the 128-byte Broadcom `DNGL_RTLV_TYPE_RNG_SIGNATURE (0xFEEDC0DE)` reverse-TLV
    immediately below `ramTop` (`dhd_pcie.c:17660`, `bcmrand.h:50`: NO upper-16 checksum in len word!).
    Returns updated `newRamTop = ramTop - 136`, or `0` on bounds/link error. -/
@[export silo_wifi_bcm_write_rng_rtlv]
def wifiBcmWriteRngRtlv (ramTop : UInt32) : BaseIO UInt32 := do
  let b2 ← getActiveBar2Base
  if b2 == 0 then return 0
  let top64 := ramTop.toUInt64
  if (top64 &&& 3) != 0 || top64 < 0x00100000 || top64 > 0x01000000 then return 0
  let destAddr := top64 - 136 -- 128 B seed + 4 B len + 4 B type
  writeRngWordsLoop b2 destAddr 0
  ramWrite32 b2 (destAddr + 128) (bcmRtlvLenWord bcmRtlvRngSig 128) -- 0x00000080 (NO checksum!)
  ramWrite32 b2 (destAddr + 132) bcmRtlvRngSig                      -- 0xFEEDC0DE
  return destAddr.toUInt32

/-- Writes the complete Broadcom `FW_SIGNATURE` Secure Boot reverse-TLV chain (`dhd_pcie.c:12053-12265`,
    `dngl_rtlv.h`, `bootrommem.h`, `Kbuild:161`) after the caller streams `FWPKG_TAG_SIG` (`sigLen` bytes,
    zero-padded to 4 B) into `sigAddr = ramTop - 8 - ROUNDUP(sigLen, 4)`:
      1. `DNGL_RTLV_TYPE_FW_SIGNATURE (0xFEEDFE51)` trailer `[lenRaw, type]` at `sigAddr + sigAligned`
      2. `DNGL_RTLV_TYPE_FWSIGN_STATUS (0xFEEDFE54)` zeroed 40 B `bl_verif_status_t` at `vstatAddr`
      3. `DNGL_RTLV_TYPE_FWSIGN_MEM_MAP (0xFEEDFE53)` 88 B `bl_mem_info_t` (`fw`, `heap`, `sig`, `vstatus`)
      4. `DNGL_RTLV_TYPE_END_MARKER (0xFEED0E2D)` 0 B marker `[0xFFFF0000, 0xFEED0E2D]`
    Returns `(vstatAddr <<< 32) | newRamTop`, or `0` on bounds/link error. -/
@[export silo_wifi_bcm_write_sboot_tail]
def wifiBcmWriteSbootTail (fwAddr fwLen sigAddr sigLen ramTop : UInt32) : BaseIO UInt64 := do
  let b2 ← getActiveBar2Base
  if b2 == 0 then return 0
  let fwA := fwAddr.toUInt64
  let fwL := fwLen.toUInt64
  let sigA := sigAddr.toUInt64
  let sigAligned := bcmRoundUp4 sigLen.toUInt64
  let top64 := ramTop.toUInt64
  if sigAligned == 0 || (sigA &&& 3) != 0 || (top64 &&& 3) != 0 then return 0
  if sigA + sigAligned + 8 != top64 then return 0
  if sigA < (fwA + fwL + bcmBlHeapGap + bcmBlHeapSize + 256) then return 0

  -- 1. Trailer for FW_SIGNATURE rTLV (payload already streamed by caller at `sigA`)
  ramWrite32 b2 (sigA + sigAligned) (bcmRtlvLenWord bcmRtlvFwSig sigAligned)
  ramWrite32 b2 (sigA + sigAligned + 4) bcmRtlvFwSig

  -- 2. Zeroed 40 B `bl_verif_status_t` (`DNGL_RTLV_TYPE_FWSIGN_STATUS = 0xFEEDFE54`)
  let vstatAddr := sigA - 48 -- 40 B data + 8 B header
  writeZeroWordsLoop b2 vstatAddr 10
  ramWrite32 b2 (vstatAddr + 40) (bcmRtlvLenWord bcmRtlvStatus 40) -- 0xFFD70028
  ramWrite32 b2 (vstatAddr + 44) bcmRtlvStatus

  -- 3. 88 B `bl_mem_info_t` (`DNGL_RTLV_TYPE_FWSIGN_MEM_MAP = 0xFEEDFE53`)
  let mmapAddr := vstatAddr - 96 -- 88 B data + 8 B header
  writeZeroWordsLoop b2 mmapAddr 22
  let heapStart := bcmRoundUp4 (fwA + fwL + bcmBlHeapGap)
  let heapEnd := heapStart + bcmBlHeapSize
  ramWrite32 b2 (mmapAddr + 0x20) vstatAddr
  ramWrite32 b2 (mmapAddr + 0x24) (vstatAddr + 40)
  ramWrite32 b2 (mmapAddr + 0x28) fwA
  ramWrite32 b2 (mmapAddr + 0x2C) (fwA + fwL)
  ramWrite32 b2 (mmapAddr + 0x30) sigA
  ramWrite32 b2 (mmapAddr + 0x34) (sigA + sigAligned)
  ramWrite32 b2 (mmapAddr + 0x38) heapStart
  ramWrite32 b2 (mmapAddr + 0x3C) heapEnd
  ramWrite32 b2 (mmapAddr + 88) (bcmRtlvLenWord bcmRtlvMemMap 88) -- 0xFFA70058
  ramWrite32 b2 (mmapAddr + 92) bcmRtlvMemMap

  -- 4. `DNGL_RTLV_TYPE_END_MARKER (0xFEED0E2D)` (0 B payload)
  let endAddr := mmapAddr - 8
  ramWrite32 b2 endAddr (bcmRtlvLenWord bcmRtlvEnd 0) -- 0xFFFF0000
  ramWrite32 b2 (endAddr + 4) bcmRtlvEnd
  return (vstatAddr <<< 32) ||| (endAddr &&& 0xFFFFFFFF)

/-- Broadcom ARM Core (`ARMCA7` / `ARMCR4`) halt / run control supporting BOTH:
      - BOOKER NCI (`armWrapBase ∈ 0x18500000..0x185FFFFF`, `dhd_pcie.c:11740-11755, 11938-11943`, `nciutils.c:2194-2255, 2568-2625`):
        Controls BOTH `amni.ni.idm_reset_control (+0x140)` AND OOBR `dmp_ctrl` (`SICF_CPUHALT = 0x20`!).
        - `halt != 0` : ensures `ARMCA7` is OUT of reset (`idm_reset_control[0]=0`) and in `HALT` (`dmp_ctrl[5]=1`) ready for firmware download!
        - `halt == 0` : ensures `ARMCA7` is OUT of reset and clears `SICF_CPUHALT` (`dmp_ctrl &= ~0x20`) so `ARMCA7` boots!
      - Classic AXI AIDMP (`armWrapBase ∈ 0x18100000..0x181FFFFF`): `AIDMP_RESETCTRL (+0x800)` + `AIDMP_IOCTRL (+0x408)`.
    Returns `(1 <<< 32) | ctrlReadback` on success, or `0` on link/range error. -/
@[export silo_wifi_bcm_arm_halt_reset]
def wifiBcmArmHaltReset (armWrapBase halt : UInt32) : BaseIO UInt64 := do
  let b0Base ← getActiveBar0Base
  if b0Base == 0 then return 0
  let wBase := armWrapBase.toUInt64
  if (wBase &&& 0xFFF) != 0 then return 0
  if wBase >= 0x18500000 && wBase < 0x18600000 then
    -- BOOKER NCI (`CID_TYPE = 6`, BCM4390 Rev 5): `idm_reset_control (+0x140)` + OOBR `dmp_ctrl` (`SICF_CPUHALT=0x20`)
    let dmpAddr ← findNciCoreDmpCtrlAddr b0Base bcmCoreArmCa7
    let dmpPage := dmpAddr &&& 0xFFFFF000
    let dmpOff := dmpAddr &&& 0x00000FFF
    hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) wBase.toUInt32
    let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
    let rst0 := (← hwRead32 (b0Base + bcmNciIdmResetCtrl)).toUInt64
    let isUp := (rst0 &&& bcmNciIdmResetEntry) == 0
    if dmpPage != 0 then
      hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) dmpPage.toUInt32
      let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
      let dmp0 := (← hwRead32 (b0Base + dmpOff)).toUInt64
      let isHalt := (dmp0 &&& bcmSicfCpuHalt) != 0
      if halt.toUInt64 != 0 then
        if !(isUp && isHalt) then
          -- Exact `nci_core_reset_enable(sih, SICF_CPUHALT, SICF_CPUHALT, TRUE)` (`nciutils.c:2210-2254`)
          let d1 := (dmp0 &&& 0xFFFFFFFC) ||| bcmSicfCpuHalt
          hwWrite32 (b0Base + dmpOff) (dmp0 &&& 0xFFFFFFFC).toUInt32
          delayMs 1
          hwWrite32 (b0Base + dmpOff) d1.toUInt32
          hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) wBase.toUInt32
          let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
          hwWrite32 (b0Base + bcmNciIdmResetCtrl) (rst0 ||| bcmNciIdmResetEntry).toUInt32
          delayMs 1
          hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) dmpPage.toUInt32
          let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
          hwWrite32 (b0Base + dmpOff) (d1 ||| bcmSicfClockEn ||| bcmSicfFgc).toUInt32
          delayMs 1
          hwWrite32 (b0Base + dmpOff) d1.toUInt32
          hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) wBase.toUInt32
          let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
          hwWrite32 (b0Base + bcmNciIdmResetCtrl) (rst0 &&& 0xFFFFFFFE).toUInt32
          delayMs 1
          hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) dmpPage.toUInt32
          let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
          hwWrite32 (b0Base + dmpOff) (d1 ||| bcmSicfClockEn ||| bcmSicfFgc).toUInt32
          delayMs 1
          hwWrite32 (b0Base + dmpOff) (d1 ||| bcmSicfClockEn).toUInt32
      else
        -- Exit download state (`dhd_pcie.c:11941`): ensure out of reset & clear `SICF_CPUHALT (0x20)`!
        if !isUp then
          hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) wBase.toUInt32
          let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
          hwWrite32 (b0Base + bcmNciIdmResetCtrl) (rst0 &&& 0xFFFFFFFE).toUInt32
          delayMs 1
          hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) dmpPage.toUInt32
          let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
        let dRun := (dmp0 &&& 0xFFFFFFDF) ||| bcmSicfClockEn
        hwWrite32 (b0Base + dmpOff) dRun.toUInt32
        delayMs 1
      let rb := (← hwRead32 (b0Base + dmpOff)).toUInt64
      hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) bcmSiEnumBase.toUInt32
      let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
      return ((1 : UInt64) <<< 32) ||| (rb &&& 0xFFFFFFFF)
    else
      -- Fallback if OOBR `dmp_ctrl` unavailable (e.g. minimal QEMU mock): toggle `idm_reset_control`
      if halt.toUInt64 != 0 then
        hwWrite32 (b0Base + bcmNciIdmResetCtrl) (rst0 ||| bcmNciIdmResetEntry).toUInt32
      else
        hwWrite32 (b0Base + bcmNciIdmResetCtrl) (rst0 &&& 0xFFFFFFFE).toUInt32
      delayMs 1
      let rb := (← hwRead32 (b0Base + bcmNciIdmResetCtrl)).toUInt64
      hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) bcmSiEnumBase.toUInt32
      let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
      return ((1 : UInt64) <<< 32) ||| (rb &&& 0xFFFFFFFF)
  else if wBase >= 0x18100000 && wBase < 0x18200000 then
    -- Classic AXI AIDMP (`CID_TYPE = 1`): `AIDMP_RESETCTRL (+0x800)` + `AIDMP_IOCTRL (+0x408)`
    hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) wBase.toUInt32
    let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
    hwWrite32 (b0Base + bcmAidmpResetCtrl) 0x00000001
    let _ ← hwRead32 (b0Base + bcmAidmpResetCtrl)
    delayMs 1
    let baseBits : UInt64 := if halt.toUInt64 != 0 then (bcmSicfCpuHalt ||| bcmSicfClockEn) else bcmSicfClockEn
    hwWrite32 (b0Base + bcmAidmpIoCtrl) (baseBits ||| bcmSicfFgc).toUInt32
    let _ ← hwRead32 (b0Base + bcmAidmpIoCtrl)
    delayMs 1
    hwWrite32 (b0Base + bcmAidmpResetCtrl) 0x00000000
    let _ ← hwRead32 (b0Base + bcmAidmpResetCtrl)
    delayMs 1
    hwWrite32 (b0Base + bcmAidmpIoCtrl) baseBits.toUInt32
    let ioRb := (← hwRead32 (b0Base + bcmAidmpIoCtrl)).toUInt64
    hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) bcmSiEnumBase.toUInt32
    let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
    return ((1 : UInt64) <<< 32) ||| (ioRb &&& 0xFFFFFFFF)
  else
    return 0

private partial def sumArmCr4BanksLoop
    (b0Base bankIdx rem acc : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return acc
  hwWrite32 (b0Base + bcmArmCr4BankIdx) bankIdx.toUInt32
  let binfo := (← hwRead32 (b0Base + bcmArmCr4BankInfo)).toUInt64
  let bsz := armCr4BankBytes binfo
  sumArmCr4BanksLoop b0Base (bankIdx + 1) (rem - 1) (acc + bsz)

/-- Measures Broadcom `ARMCR4` (`0x83E`) TCM RAM bytes per `si_tcm_size` (`siutils_host.c:220-280`).
    If `ARMCR4` is currently in reset, brings it out of reset in `SICF_CPUHALT` first. -/
private def measureArmCr4TcmBytes (b0Base : UInt64) : BaseIO UInt64 := do
  let armFound ← wifiBcmFindCoreBase bcmCoreArmCr4.toUInt32
  let armBase := armFound &&& 0xFFFFF000
  let armWrap := armFound >>> 32
  if armBase < 0x18000000 || armBase >= 0x18100000 then return 0
  if armWrap >= 0x18100000 && armWrap < 0x18200000 then
    hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) armWrap.toUInt32
    let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
    let rst := (← hwRead32 (b0Base + bcmAidmpResetCtrl)).toUInt64
    if (rst &&& 1) != 0 then
      let _ ← wifiBcmArmHaltReset armWrap.toUInt32 1
  hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) armBase.toUInt32
  let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
  let corecap := (← hwRead32 (b0Base + bcmArmCr4CoreCap)).toUInt64
  let nab := corecap &&& 0xF
  let nbb := (corecap >>> 4) &&& 0xF
  let totb := if nab + nbb <= 32 then nab + nbb else 32
  let total ← sumArmCr4BanksLoop b0Base 0 totb 0
  hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) bcmSiEnumBase.toUInt32
  let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
  return total

/-- Returns `(ramBase <<< 32) | ramSize` for the linked Broadcom Wi-Fi chip (`dhd_pcie.c:2884-3015`).
    - On **`BCM4390` (`0x4390`)**: returns exact `(0x002A0000 <<< 32) | 0x00320000`.
    - On **`BCM4383` (`0x4383`)**: returns `(0x006E0000 <<< 32) | measureArmCr4TcmBytes`.
    - On other `SysMem` chips: returns `(0x00200000 <<< 32) | measuredSysmemBytes`.
    - Returns `0` if link/BAR0 not ready or TCM/SysMem measurement failed. -/
@[export silo_wifi_bcm_sysmem_size]
def wifiBcmSysmemSize : BaseIO UInt64 := do
  let b0Base ← getActiveBar0Base
  if b0Base == 0 then return 0
  let chipId ← readBackplane32 b0Base (bcmSiEnumBase + bcmCcRegChipId)
  if decodeChipId chipId == bcmChipId4390 then
    return (bcm4390RamBase <<< 32) ||| bcm4390RamSize
  if decodeChipId chipId == bcmChipId4383 then
    let tcm ← measureArmCr4TcmBytes b0Base
    if tcm == 0 then return 0
    return (bcm4383RamBase <<< 32) ||| (tcm &&& 0xFFFFFFFF)
  let measured ← measureSysmemBytes b0Base
  if measured == 0 then return 0
  return ((0x00200000 : UInt64) <<< 32) ||| (measured &&& 0xFFFFFFFF)

/-- Diagnostic probe returning `(measuredRamBytes <<< 32) | (darSecStatus &&& 0xFFFFFFFF)`,
    where `darSecStatus` is `PCIe2 + 0xA74` (`pciegen2_dar_security_status_ADDR`, bit 1 = `DAR_SEC_SBOOT_MASK`!). -/
@[export silo_wifi_bcm_sysmem_probe_raw]
def wifiBcmSysmemProbeRaw : BaseIO UInt64 := do
  let b0Base ← getActiveBar0Base
  if b0Base == 0 then return 0
  let chipId ← readBackplane32 b0Base (bcmSiEnumBase + bcmCcRegChipId)
  let measured ←
    if decodeChipId chipId == bcmChipId4383 then measureArmCr4TcmBytes b0Base
    else measureSysmemBytes b0Base
  let pcie2Found ← wifiBcmFindCoreBase bcmCorePcie2.toUInt32
  let pcie2Base := pcie2Found &&& 0xFFFFF000
  let darSec ←
    if pcie2Base >= 0x18000000 && pcie2Base < 0x18100000 then do
      hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) pcie2Base.toUInt32
      let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
      let v := (← hwRead32 (b0Base + bcmPcie2DarSecStat)).toUInt64
      hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) bcmSiEnumBase.toUInt32
      let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
      pure v
    else
      pure 0
  return ((measured &&& 0xFFFFFFFF) <<< 32) ||| (darSec &&& 0xFFFFFFFF)

/-- Non-destructive BAR2 TCM probe.
    Returns `(1 <<< 63) | ((tcmTail &&& 0x7FFFFFFF) <<< 32) | (tcm0 &&& 0xFFFFFFFF)`
    (reading `TCM[0]` and `TCM[0x3FFFFC]` in window 0), or `0` if BAR2/link not ready. -/
@[export silo_wifi_bcm_tcm_probe]
def wifiBcmTcmProbe : BaseIO UInt64 := do
  let b2 ← getActiveBar2Base
  if b2 == 0 then return 0
  let tcm0 := (← hwRead32 b2).toUInt64
  let tcmTail := (← hwRead32 (b2 + 0x003FFFFC)).toUInt64
  return ((1 : UInt64) <<< 63) ||| ((tcmTail &&& 0x7FFFFFFF) <<< 32) ||| (tcm0 &&& 0xFFFFFFFF)

private partial def pollSharedAddrRangeLoop
    (b2Base tailAddr ramBase ramEnd preBootWord : UInt64) (fuel : UInt32) : BaseIO UInt64 := do
  let v ← ramRead32 b2Base tailAddr
  if isValidSharedAddrInRange v ramBase ramEnd preBootWord then return v
  if fuel == 0 then return v
  delayMs 1
  pollSharedAddrRangeLoop b2Base tailAddr ramBase ramEnd preBootWord (fuel - 1)

/-- Boots loaded `BCM4390` firmware from dongle RAM and waits for the `PCIE_SHARED_VERSION_7` handshake:
      1. **NEVER clobbers `TCM[ramEnd - 4]`!** Snapshots `preBootWord` (`nvram_csm` token written before boot!)
         so firmware can read NVRAM and overwrite `ramEnd - 4` with `shared_addr` (`dhd_pcie.c:12666, 14866`).
      2. When `tcmSize == 0x00320000` (`BCM4390` `ramsize`), uses exact `ramBase = 0x002A0000`, `ramEnd = 0x005C0000`,
         `tailAddr = 0x005BFFFC` (auto-switching `PCI_BAR1_WIN = 0x00400000`!). For legacy `0x00400000`, uses `[0, 0x00400000)`.
      3. Clears pending PCIe2 `DAR_INTSTATUS (+0xA10)` & `DAR_MAILBOXINT (+0xA68)`.
      4. Releases `ARMCA7` from `HALT` (`wifiBcmArmHaltReset armWrapBase 0` -> clears `SICF_CPUHALT` in OOBR `dmp_ctrl`).
      5. Polls `tailAddr` every 1 ms up to `timeoutMs` (<= 5000 ms) until `shAddr != preBootWord` and
         `shAddr ∈ [ramBase, ramEnd)` is 4-byte aligned.
    Returns `(1 <<< 63) | ((flags &&& 0x7FFFFFFF) <<< 32) | (sharedAddr &&& 0xFFFFFFFF)` on boot,
    or `(0 <<< 63) | ((lastWord &&& 0x7FFFFFFF) <<< 32)` on timeout/error. -/
@[export silo_wifi_bcm_arm_boot_and_wait]
def wifiBcmArmBootAndWait (armWrapBase tcmSize timeoutMs : UInt32) : BaseIO UInt64 := do
  let b2 ← getActiveBar2Base
  if b2 == 0 then return 0
  let tsz := tcmSize.toUInt64
  if tsz < 0x1000 || tsz > 0x00400000 || (tsz &&& 3) != 0 then return 0
  let b0Base ← getActiveBar0Base
  let chipId ← if b0Base != 0 then readBackplane32 b0Base (bcmSiEnumBase + bcmCcRegChipId) else pure 0
  let ramBase : UInt64 :=
    if decodeChipId chipId == bcmChipId4390 then bcm4390RamBase
    else if decodeChipId chipId == bcmChipId4383 then bcm4383RamBase
    else if tsz == bcm4390RamSize then bcm4390RamBase
    else 0
  let ramEnd : UInt64 := ramBase + tsz
  let tailAddr := ramEnd - 4

  -- 1. Snapshot pre-boot `nvram_csm` token at `tailAddr` (DO NOT zero it!)
  let preBootWord ← ramRead32 b2 tailAddr

  -- 2. Clear pending PCIe2 DAR interrupts/mailboxes if PCIe2 core base is known
  let pcie2Found ← wifiBcmFindCoreBase bcmCorePcie2.toUInt32
  let pcie2Base := pcie2Found &&& 0xFFFFF000
  if pcie2Base >= 0x18000000 && pcie2Base < 0x18100000 then
    let b0Base ← getActiveBar0Base
    if b0Base != 0 then
      hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) pcie2Base.toUInt32
      let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
      let ist ← hwRead32 (b0Base + bcmPcie2DarIntStat)
      if ist != 0 then hwWrite32 (b0Base + bcmPcie2DarIntStat) ist
      let mb ← hwRead32 (b0Base + bcmPcie2DarMboxInt)
      if mb != 0 then hwWrite32 (b0Base + bcmPcie2DarMboxInt) mb
      hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) bcmSiEnumBase.toUInt32
      let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)

  -- 3. Release ARMCA7 from HALT (`dmp_ctrl &= ~SICF_CPUHALT`)
  let bootRes ← wifiBcmArmHaltReset armWrapBase 0
  if (bootRes >>> 32) == 0 then return 0

  -- 4. Poll `tailAddr` until firmware overwrites `nvram_csm` with valid `shared_addr`
  let ms := if timeoutMs.toUInt64 <= 5000 then timeoutMs else 5000
  let shAddr ← pollSharedAddrRangeLoop b2 tailAddr ramBase ramEnd preBootWord ms
  if isValidSharedAddrInRange shAddr ramBase ramEnd preBootWord then
    let flags ← ramRead32 b2 shAddr
    return ((1 : UInt64) <<< 63) ||| ((flags &&& 0x7FFFFFFF) <<< 32) ||| (shAddr &&& 0xFFFFFFFF)
  else
    return ((shAddr &&& 0x7FFFFFFF) <<< 32)

/-- Rings Broadcom `BCM4390` PCIe2 H2D Doorbell 0 (`pciegen2_dar_h2d0_doorbell0_ADDR = +0xA20`)
    via `PCI_BAR0_WIN`, guarded by `S_L0` link & BAR0 bounds check. -/
@[export silo_wifi_bcm_ring_h2d_doorbell]
def wifiBcmRingH2dDoorbell (pcie2Base val : UInt32) : BaseIO Unit := do
  let b0Base ← getActiveBar0Base
  if b0Base == 0 then return ()
  let pBase := pcie2Base.toUInt64
  if (pBase &&& 0xFFF) != 0 || pBase < 0x18000000 || pBase >= 0x18100000 then return ()
  hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) pBase.toUInt32
  let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)
  hwWrite32 (b0Base + bcmPcie2DarH2dDb0) val
  hwWrite32 (pcie1Cfg0Base + pciCfgBar0Win) bcmSiEnumBase.toUInt32
  let _ ← hwRead32 (pcie1Cfg0Base + pciCfgBar0Win)

end SiloWifiPcie
