/-! # SiloModemPcie — Pure Lean 4 Tensor G4 (`komodo`) Exynos 5400 5G Modem Power-On, `s5910` SPMI, PCIe0 & S2MPU v9 Hardware DMA Cage

Targets Google Pixel 9 Pro XL (`komodo` / Tensor G4 / `zumapro`) `BLK_HSI1` (`pcie_0@0x12100000`) +
Samsung `Exynos 5400` 5G Modem + `s5910` DCXO Clock Buffer (`SPMI SID 5` on `gpa3-2`/`gpa3-3`) +
`s2mpu_s0_hsi1@0x12090000` hardware Stage-2 DMA firewall.

Verified verbatim against AOSP `android-gs-caimito-6.1-android16`:
  - `kernel/devices/google/zumapro/dts/zumapro-pcie.dtsi` (`pcie_0@12100000`, `pmu-offset = <0x3ec4>`)
  - `kernel/devices/google/zumapro/dts/zumapro-board-cp-s5400-sit.dtsi` (`s5910_bb`, `s5910@5` `on_seq`/`seq`, `cpif` S5400 GPIOs)
  - `kernel/devices/google/zumapro/dts/zumapro-board-pcie.dtsi` (`perst-delay-us = <18000>`)
  - `kernel/devices/google/zumapro/dts/zumapro-pm-domains.dtsi` (`pd_hsi1@15462B00`)
  - `kernel/devices/google/zuma/dts/zuma-s2mpu.dtsi` (`s2mpu_s0_hsi1@12090000`, `always-on;`)
  - `kernel/google-modules/radio/samsung/s5400/modem_ctrl_s5100.c` (`power_on_cp`, `gpio_power_off_cp_with_s5910_on`, `gpio_power_offon_cp`, `gpio_power_off_cp`, `power_shutdown_cp`)
  - `kernel/google-modules/soc/gs/drivers/misc/s5910/s5910.c` (`s5910_turn_on_sequence`, `s5910_shutdown_sequence`, `s5910_check_lpm_mode`)
  - `kernel/google-modules/soc/gs/drivers/spmi/spmi_bit_bang.c` (MIPI SPMI bit-bang arbitration, SSC, odd parity, `EXT_WRITEL`/`EXT_READL`)
  - `kernel/google-modules/soc/gs/drivers/pci/controller/dwc/{pcie-exynos-rc.h,pcie-exynos-rc.c,pcie-exynos-zuma-rc-cal.c}`
  - `kernel/google-modules/soc/gs/drivers/pinctrl/gs/pinctrl-gs.c` (`zumapro_pin_alive`, `zumapro_pin_far`, `zumapro_pin_hsi1`, `zumapro_pin_peric0`, `zumapro_pin_peric1`)
  - `kernel/google-modules/soc/gs/drivers/soc/google/cal-if/zuma/cmucal-sfr.c` (`CMU_HSI1 = 0x12000000`)
  - `kernel/google-modules/soc/gs/drivers/soc/google/pkvm-s2mpu/common/{kvm_s2mpu.h,hyp/s2mpu.c}`

Design invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` / heap allocations in compiled C (`UInt32` / `UInt64` only).
  - Reuses ONLY existing `pixel_main.c` / `pixel_boot.S` externs (`el2_hw_read32`, `el2_hw_write32`,
    `el2_smc4`, `el2_delay_ms`) — zero new C externs and zero `lean.h` changes!
  - **Fail-closed S2MPU v9 DMA Sandbox:** `silo_modem_pcie0_bringup` NEVER leaves `s2mpu_s0_hsi1`
    open; hardware S2MPU v9 enforces either strict `DENY ALL` or a 2 MiB least-privilege cage
    that keeps EL2 kernel RAM (`0x80000000..0x82000000`), Vault RAM, and Display FB (`0xFAC00000`)
    hardware-blocked (proved via universal + kernel-checked `decide` theorems!).
  - **SError-safe default boot probe:** `silo_modem_probe_safe()` reads ONLY always-on `PMU_ALIVE`,
    `CMU_HSI1`, `S2MPU_HSI1`, and GPIO status registers without touching isolated PCIe0 PHY/ELBI/DBI
    or pulsing modem power!
-/

namespace SiloModemPcie

/-! ## 1. Narrow Hardware Boundary (Zero Raw Pointers, Zero New C Externs) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

@[extern "el2_smc4"]
opaque smcCall4 (fid arg1 arg2 arg3 : UInt64) : BaseIO UInt64

@[extern "el2_delay_ms"]
opaque delayMs (ms : UInt64) : BaseIO Unit

/-! ## 2. Verified Tensor G4 (`zumapro` / `komodo`) `BLK_HSI1` / `PCIE0` / `S5400` / `S5910` Addresses -/

-- Always-on PMU_ALIVE (`0x15460000`) & SMC_CMD_PRIV_REG (`exynos-smc.h`)
def pmuHsi1Status      : UInt64 := 0x15462B04 -- pd_hsi1@15462B00 + 0x04
def pmuPcie0PhyCtrl    : UInt64 := 0x15463EC4 -- pmu-offset = 0x3ec4 (bit 0 = 1 releases PHY isol)
def smcCmdPrivReg      : UInt64 := 0x82000504 -- SMC_CMD_PRIV_REG
def privRegOptWrite    : UInt64 := 1

-- Always-on CMU_HSI1 (`0x12000000`, `cmucal-sfr.c`)
def cmuHsi1Base        : UInt64 := 0x12000000
def cmuHsi1AsApbPhy    : UInt64 := 0x12002050 -- AS_APB_PCIEPHY_HSI1_PCLKM
def cmuHsi1DbiAclk     : UInt64 := 0x12002068 -- PCIE_GEN3_0 DBI_ACLK_UG
def cmuHsi1MstrAclk    : UInt64 := 0x1200206C -- PCIE_GEN3_0 MSTR_ACLK_UG
def cmuHsi1SlvAclk     : UInt64 := 0x12002070 -- PCIE_GEN3_0 SLV_ACLK_UG
def cmuHsi1DrvApbClk   : UInt64 := 0x12002074 -- PCIE_GEN3_0 DRIVER_APB_CLK
def cmuHsi1PhyRefClk   : UInt64 := 0x1200208C -- PCIE_GEN3_0 PHY_REFCLK_IN
def cmuHsi1PhyUdbgClk  : UInt64 := 0x12002090 -- PCIE_GEN3_0 PHY_UDBG_I_APB_PCLK
def cmuHsi1PhyApbClk   : UInt64 := 0x12002094 -- PCIE_GEN3_0 PIPE_PAL_I_APB_PCLK
def cmuHsi1PhyWrapClk  : UInt64 := 0x12002098 -- PCIE_GEN3_0 PHY_WRAPPER_I_APB_PCLK
def cmuHsi1UascDbiAclk : UInt64 := 0x120020D8 -- UASC_PCIE_GEN3A_DBI_0 ACLK
def cmuHsi1UascDbiPclk : UInt64 := 0x120020DC -- UASC_PCIE_GEN3A_DBI_0 PCLK
def cmuHsi1UascSlvAclk : UInt64 := 0x120020E0 -- UASC_PCIE_GEN3A_SLV_0 ACLK
def cmuHsi1UascSlvPclk : UInt64 := 0x120020E4 -- UASC_PCIE_GEN3A_SLV_0 PCLK
def cmuHsi1QchRef      : UInt64 := 0x12003000 -- DMYQCH_CON_PCIE_GEN3_0_QCH_REF
def cmuHsi1QchApb      : UInt64 := 0x12003064 -- QCH_CON_PCIE_GEN3_0_QCH_APB
def cmuHsi1QchAxi      : UInt64 := 0x1200306C -- QCH_CON_PCIE_GEN3_0_QCH_AXI
def cmuHsi1QchDbi      : UInt64 := 0x12003074 -- QCH_CON_PCIE_GEN3_0_QCH_DBI
def cmuHsi1QchPcsApb   : UInt64 := 0x1200307C -- QCH_CON_PCIE_GEN3_0_QCH_PCS_APB
def cmuHsi1QchPmaApb   : UInt64 := 0x12003080 -- QCH_CON_PCIE_GEN3_0_QCH_PMA_APB
def cmuHsi1QchUdbg     : UInt64 := 0x12003084 -- QCH_CON_PCIE_GEN3_0_QCH_UDBG
def cmuHsi1QchUascDbi  : UInt64 := 0x120030C0 -- QCH_CON_UASC_PCIE_GEN3A_DBI_0_QCH
def cmuHsi1QchUascSlv  : UInt64 := 0x120030C4 -- QCH_CON_UASC_PCIE_GEN3A_SLV_0_QCH

-- Always-on S2MPU_HSI1 (`s2mpu_s0_hsi1@12090000`, 64 KiB, `zuma-s2mpu.dtsi:85`)
def s2mpuHsi1Base      : UInt64 := 0x12090000
def s2RegCtrl0         : UInt64 := 0x0000
def s2RegCfgMptw       : UInt64 := 0x0010
def s2RegIntEnSet      : UInt64 := 0x0020
def s2RegV9ProtEnSet   : UInt64 := 0x0050
def s2RegVersion       : UInt64 := 0x0060
def s2RegStatus        : UInt64 := 0x0068
def s2RegV9ErrRespSet  : UInt64 := 0x0070
def s2RegNumContext    : UInt64 := 0x0100
def s2RegCtxCfgVid     : UInt64 := 0x0104
def s2RegAllInv        : UInt64 := 0x1000
def s2RegFaultStatus   : UInt64 := 0x2000

-- PCIe0 (`BLK_HSI1`, `zumapro-pcie.dtsi:12-23`)
def pcie0SysregBase    : UInt64 := 0x12020000 -- size 0x2000
def pcie0ElbiBase      : UInt64 := 0x12100000 -- size 0x2000
def pcie0SocBase       : UInt64 := 0x12110000 -- size 0x5000
def pcie0PcsBase       : UInt64 := 0x12120000 -- size 0x5000
def pcie0UdbgBase      : UInt64 := 0x12130000 -- size 0xD000
def pcie0PhyBase       : UInt64 := 0x12140000 -- size 0x3000
def pcie0DbiBase       : UInt64 := 0x12400000 -- size 0x381000 (iATU @ +0x300000)
def pcie0Cfg0Base      : UInt64 := 0x40FFE000 -- size 0x2000 (CFG0 outbound window)

-- Verified Exynos 5400 Modem & `s5910` SPMI GPIOs (`zumapro-board-cp-s5400-sit.dtsi` + `pinctrl-gs.c`)
-- ALL 5 pinctrl controllers are already in `pixel_main.c` `mmio_window_allowed()`!
def gpioAliveBase      : UInt64 := 0x154D0000 -- pinctrl_0 (always-on)
def gpa3ConAddr        : UInt64 := 0x154D0060 -- gpa3-2 = SPMI_CLK, gpa3-3 = SPMI_DAT (`s5910_bb`)
def gpa3DatAddr        : UInt64 := 0x154D0064
def gpa7ConAddr        : UInt64 := 0x154D00C0 -- gpa7-3 = CP2AP_CP_WRST_N (input)
def gpa7DatAddr        : UInt64 := 0x154D00C4

def gpioFarAliveBase   : UInt64 := 0x154E0000 -- pinctrl_2 (gpa5 @ +0x00, always-on)
def gpa5DatAddr        : UInt64 := 0x154E0004 -- [0]=CP_PS_HOLD, [1]=CP2AP_WAKEUP, [2]=CP_ACTIVE

def gpioHsi1Base       : UInt64 := 0x12040000 -- pinctrl_8 (gph0 @ +0x00, always-on)
def gph0ConAddr        : UInt64 := 0x12040000 -- gph0-0 = PCIE0_PERST#, gph0-1 = PCIE0_CLKREQ#
def gph0DatAddr        : UInt64 := 0x12040004
def gph0PudAddr        : UInt64 := 0x12040008

def gpioPeric0Base     : UInt64 := 0x10840000 -- pinctrl_11 (always-on)
def gpp8ConAddr        : UInt64 := 0x10840100 -- gpp8-3 = AP2CP_PM_WRST_N
def gpp8DatAddr        : UInt64 := 0x10840104
def gpp12ConAddr       : UInt64 := 0x10840180 -- gpp12-2 = AP2CP_CP_PWR_ON, gpp12-3 = AP2CP_NRESET_N
def gpp12DatAddr       : UInt64 := 0x10840184
def gpp16ConAddr       : UInt64 := 0x10840220 -- gpp16-0=AP2CP_WAKEUP, 1=DUMP_NOTI, 2=PDA_ACTIVE, 3=CP_WRST_N
def gpp16DatAddr       : UInt64 := 0x10840224

def gpioPeric1Base     : UInt64 := 0x10C40000 -- pinctrl_12 (always-on)
def gpp21ConAddr       : UInt64 := 0x10C40040 -- gpp21-6 = AP2CP_PARTIAL_RST_N
def gpp21DatAddr       : UInt64 := 0x10C40044

-- MIPI SPMI Opcodes (`include/linux/spmi.h`) & `s5910@5` Clock Buffer Registers (`zumapro-board-cp-s5400-sit.dtsi`)
def spmiCmdExtWriteL   : UInt64 := 0x30 -- Extended Register Write Long (16-bit addr, 1..8 bytes)
def spmiCmdExtReadL    : UInt64 := 0x38 -- Extended Register Read Long (16-bit addr, 1..8 bytes)
def s5910SpmiSid       : UInt64 := 0x05 -- `s5910: s5910@5`
def s5910RegLpmMode    : UInt64 := 0x020E -- Mode control (`0x00` = LPM off, `0x04` = LPM on)
def s5910RegOn0        : UInt64 := 0x0211 -- `on_seq[0]`: 0x47
def s5910ValOn0        : UInt64 := 0x47
def s5910RegOn1        : UInt64 := 0x0236 -- `on_seq[1]`: 0x0E
def s5910ValOn1        : UInt64 := 0x0E
def s5910RegOn2        : UInt64 := 0x0215 -- `on_seq[2]`: 0x7F (`seq[0]`: 0x0F)
def s5910ValOn2        : UInt64 := 0x7F
def s5910ValOff0       : UInt64 := 0x0F
def s5910ValOff1       : UInt64 := 0x04
def s5910RegOff2       : UInt64 := 0x0240 -- `seq[2]`: 0x10
def s5910ValOff2       : UInt64 := 0x10

-- Key PCIe ELBI / DBI / iATU Offsets (`pcie-exynos-rc.h`)
def elbiAppLtssmEnable : UInt64 := 0x0054
def elbiAppXferPend    : UInt64 := 0x0074
def elbiDeviceType     : UInt64 := 0x0080 -- 0x4 = Root Complex
def elbiRdlhLinkup     : UInt64 := 0x02C8 -- [5:0] LTSSM state (0x11 = S_L0)
def elbiLinkdownRstSel : UInt64 := 0x03A0
def elbiSoftReset      : UInt64 := 0x03A4
def elbiQchSel         : UInt64 := 0x03A8
def elbiAppReqExitL1M  : UInt64 := 0x03BC -- BIT(0) APP_REQ_EXIT_L1_MODE | BIT(4) L1_REQ_NAK_CONTROL_MASTER
def elbiSlvPendNak     : UInt64 := 0x03D8
def elbiMstrPendNak    : UInt64 := 0x0474
def elbiDbiL1ExitDis   : UInt64 := 0x1078
def elbiPmaRst0        : UInt64 := 0x1400
def elbiPmaRst1        : UInt64 := 0x1404
def elbiPmaRst2        : UInt64 := 0x1408

def dbiPciCommand      : UInt64 := 0x0004
def dbiPciBusNumber    : UInt64 := 0x0018
def dbiLinkCtrl2Stat2  : UInt64 := 0x00A0 -- [3:0] TLS (1 = Gen1 2.5 GT/s)
def dbiPortLinkCtrl    : UInt64 := 0x0710 -- [21:16] PORT_LINK_MODE (0x1 = 1-lane)
def dbiLinkWidthSpeed  : UInt64 := 0x080C -- [12:8] PORT_LOGIC_LINK_WIDTH (0x1 = 1-lane)
def dbiGen3EqControl   : UInt64 := 0x0890 -- EQ Off = 0x12000 (`pcie-exynos-rc.c:3581`)
def dbiMiscControl     : UInt64 := 0x08BC -- BIT(0) = DBI_RO_WR_EN
def dbiAtuCr1Out0      : UInt64 := 0x300000
def dbiAtuCr2Out0      : UInt64 := 0x300004
def dbiAtuLoBaseOut0   : UInt64 := 0x300008
def dbiAtuHiBaseOut0   : UInt64 := 0x30000C
def dbiAtuLimitOut0    : UInt64 := 0x300010
def dbiAtuLoTgtOut0    : UInt64 := 0x300014
def dbiAtuHiTgtOut0    : UInt64 := 0x300018

def ltssmStateL0       : UInt64 := 0x11
def pciVidSamsung      : UInt64 := 0x144D

-- Protected Silo EL2 & Display Memory Regions (NEVER permitted inside modem DMA cage!)
def siloEl2RamStart    : UInt64 := 0x80000000 -- EL2 kernel + Vault RAM (32 MiB guard)
def siloEl2RamEnd      : UInt64 := 0x82000000
def siloOledFbStart    : UInt64 := 0xFA000000 -- OLED splash framebuffer (`0xFAC00000`)
def siloOledFbEnd      : UInt64 := 0xFC000000
def cageAlign2M        : UInt64 := 0x00200000 -- 2 MiB alignment
def cageMaxSize        : UInt64 := 0x01000000 -- 16 MiB max cage

/-! ## 3. Pure S2MPU v9 Cage Model, MIPI SPMI Bit-Bang Encoder & PCIe/BAR0 Decoders -/

def s2IsWritableGb (gb : UInt64) : Bool :=
  gb < 64 && (gb < 4 || gb > 33)

def s2RegL1L2Addr (vid gb : UInt64) : UInt64 :=
  (0x4000 : UInt64) + ((vid &&& 7) <<< 9) + ((gb &&& 0x3F) <<< 3)

def s2RegL1Attr (vid gb : UInt64) : UInt64 :=
  (0x4004 : UInt64) + ((vid &&& 7) <<< 9) + ((gb &&& 0x3F) <<< 3)

def s2BuildContextCfg (numCtx : UInt32) : UInt32 :=
  let n : UInt64 := numCtx.toUInt64 &&& 0xF
  let e0 : UInt32 := if 0 < n then 0x00000008 else 0
  let e1 : UInt32 := if 1 < n then 0x00000090 else 0
  let e2 : UInt32 := if 2 < n then 0x00000A00 else 0
  let e3 : UInt32 := if 3 < n then 0x0000B000 else 0
  let e4 : UInt32 := if 4 < n then 0x000C0000 else 0
  let e5 : UInt32 := if 5 < n then 0x00D00000 else 0
  let e6 : UInt32 := if 6 < n then 0x0E000000 else 0
  let e7 : UInt32 := if 7 < n then 0xF0000000 else 0
  e0 ||| e1 ||| e2 ||| e3 ||| e4 ||| e5 ||| e6 ||| e7

/-- Validates that a requested modem DMA cage `[dmaBase, dmaBase + dmaSize)` is:
    1. Non-empty, `<= 16 MiB`, and 2 MiB-aligned on both base and size;
    2. Located inside a single writable 1 GiB DRAM slot (`gb ∈ {2, 3, 34..63}`);
    3. Strictly disjoint from Silo EL2/Vault RAM `[0x80000000, 0x82000000)` AND OLED FB `[0xFA000000, 0xFC000000)`. -/
def isValidModemCage (dmaBase dmaSize : UInt64) : Bool :=
  let alignedBase := (dmaBase &&& (cageAlign2M - 1)) == 0
  let alignedSize := dmaSize >= cageAlign2M && dmaSize <= cageMaxSize && (dmaSize &&& (cageAlign2M - 1)) == 0
  let noWrap      := dmaBase < dmaBase + dmaSize
  let gbStart     := dmaBase >>> 30
  let gbEnd       := (dmaBase + dmaSize - 1) >>> 30
  let sameDramGb  := gbStart == gbEnd && (gbStart == 2 || gbStart == 3 || (gbStart >= 34 && gbStart < 64))
  let disjointEl2 := (dmaBase + dmaSize <= siloEl2RamStart) || (dmaBase >= siloEl2RamEnd)
  let disjointFb  := (dmaBase + dmaSize <= siloOledFbStart) || (dmaBase >= siloOledFbEnd)
  alignedBase && alignedSize && noWrap && sameDramGb && disjointEl2 && disjointFb

/-- Least-privilege S2MPU v9 page permission for the 5G modem:
    `MPT_PROT_RW (3)` ONLY inside `[dmaBase, dmaBase + dmaSize)` when cage is valid;
    `MPT_PROT_NONE (0)` EVERYWHERE ELSE! -/
def modemCagePageProt (dmaBase dmaSize pa : UInt64) : UInt64 :=
  if isValidModemCage dmaBase dmaSize && pa >= dmaBase && pa < dmaBase + dmaSize then 3 else 0

/-- Builds one 32-bit 64 KiB-granularity S2MPU v9 SMPT word (`8 × 4-bit nibbles`,
    nibble = `(prot << 2) | 1`: `0x1` = NO_ACCESS, `0xD` = RW) for the modem DMA cage!
    A single 1 GiB 64K SMPT table is 2,048 `UInt32` words (`8 KiB`, 8 KiB-aligned). -/
def buildModemCageSmptWord (gb wordIdx dmaBase dmaSize : UInt64) : UInt32 :=
  let pSize : UInt64 := 0x10000 -- 64 KiB
  let w0 : UInt64 := ((gb &&& 0x3F) <<< 30) + (wordIdx <<< 19) -- 8 * 64 KiB = 512 KiB per word
  let w1 : UInt64 := w0 + pSize
  let w2 : UInt64 := w1 + pSize
  let w3 : UInt64 := w2 + pSize
  let w4 : UInt64 := w3 + pSize
  let w5 : UInt64 := w4 + pSize
  let w6 : UInt64 := w5 + pSize
  let w7 : UInt64 := w6 + pSize
  let n0 : UInt64 := ((modemCagePageProt dmaBase dmaSize w0) <<< 2) ||| 1
  let n1 : UInt64 := ((modemCagePageProt dmaBase dmaSize w1) <<< 2) ||| 1
  let n2 : UInt64 := ((modemCagePageProt dmaBase dmaSize w2) <<< 2) ||| 1
  let n3 : UInt64 := ((modemCagePageProt dmaBase dmaSize w3) <<< 2) ||| 1
  let n4 : UInt64 := ((modemCagePageProt dmaBase dmaSize w4) <<< 2) ||| 1
  let n5 : UInt64 := ((modemCagePageProt dmaBase dmaSize w5) <<< 2) ||| 1
  let n6 : UInt64 := ((modemCagePageProt dmaBase dmaSize w6) <<< 2) ||| 1
  let n7 : UInt64 := ((modemCagePageProt dmaBase dmaSize w7) <<< 2) ||| 1
  (n0 ||| (n1 <<< 4) ||| (n2 <<< 8) ||| (n3 <<< 12) |||
   (n4 <<< 16) ||| (n5 <<< 20) ||| (n6 <<< 24) ||| (n7 <<< 28)).toUInt32

/-- Pure hardware two-level S2MPU v9 lookup model for the modem cage:
    - Any 1 GiB slot != `dmaBase >>> 30` has L1 `1G NO_ACCESS` (`0`).
    - The cage's 1 GiB slot walks the 64 KiB SMPT built by `buildModemCageSmptWord`. -/
def evalModemCageProt (dmaBase dmaSize pa : UInt64) : UInt64 :=
  if !isValidModemCage dmaBase dmaSize then 0
  else
    let gb := pa >>> 30
    if gb != (dmaBase >>> 30) then 0
    else
      let offInGb := pa &&& 0x3FFFFFFF
      let wordIdx := offInGb >>> 19
      let elemIdx := (offInGb >>> 16) &&& 7
      let word    := (buildModemCageSmptWord gb wordIdx dmaBase dmaSize).toUInt64
      ((word >>> (elemIdx <<< 2)) >>> 2) &&& 3

/-- Pure MIPI SPMI odd parity over `8` bits (`spmi_bit_bang.c:115-124`).
    Returns `1` iff the number of `1` bits in `data[7:0]` is even, so `(data << 1) | parity`
    always has an ODD total number of `1` bits. -/
@[inline]
def spmiOddParity8 (data : UInt64) : UInt64 :=
  let b0 := data &&& 1
  let b1 := (data >>> 1) &&& 1
  let b2 := (data >>> 2) &&& 1
  let b3 := (data >>> 3) &&& 1
  let b4 := (data >>> 4) &&& 1
  let b5 := (data >>> 5) &&& 1
  let b6 := (data >>> 6) &&& 1
  let b7 := (data >>> 7) &&& 1
  (1 : UInt64) ^^^ b0 ^^^ b1 ^^^ b2 ^^^ b3 ^^^ b4 ^^^ b5 ^^^ b6 ^^^ b7

/-- Pure MIPI SPMI odd parity over `12` bits (`SID[3:0] << 8 | CMD[7:0]`). -/
@[inline]
def spmiOddParity12 (data : UInt64) : UInt64 :=
  let lo := spmiOddParity8 (data &&& 0xFF)
  let b8  := (data >>> 8) &&& 1
  let b9  := (data >>> 9) &&& 1
  let b10 := (data >>> 10) &&& 1
  let b11 := (data >>> 11) &&& 1
  lo ^^^ b8 ^^^ b9 ^^^ b10 ^^^ b11

/-- Encodes a 13-bit MIPI SPMI Command Frame: `((sid[3:0] << 8) | cmd[7:0]) << 1 | odd_parity12`. -/
@[inline]
def spmiBuildCmdFrame (sid cmd : UInt64) : UInt64 :=
  let raw := ((sid &&& 0xF) <<< 8) ||| (cmd &&& 0xFF)
  (raw <<< 1) ||| spmiOddParity12 raw

/-- Encodes a 9-bit MIPI SPMI Data/Address Frame: `(byte[7:0] << 1) | odd_parity8`. -/
@[inline]
def spmiBuildDataFrame (byteVal : UInt64) : UInt64 :=
  let raw := byteVal &&& 0xFF
  (raw <<< 1) ||| spmiOddParity8 raw

/-- Encodes PCIe BDF `(bus, dev, func)` into DWC iATU `LOWER_TARGET` (`BUS[31:24] | DEV[23:19] | FUNC[18:16]`). -/
@[inline]
def encodeIatuBdf (bus dev func : UInt64) : UInt32 :=
  (((bus &&& 0xFF) <<< 24) ||| ((dev &&& 0x1F) <<< 19) ||| ((func &&& 0x7) <<< 16)).toUInt32

/-- Extracts PCIe Vendor ID `[15:0]` and Device ID `[31:16]` from CFG0 dword 0. -/
@[inline] def pciDecodeVid (idWord : UInt32) : UInt64 := idWord.toUInt64 &&& 0xFFFF
@[inline] def pciDecodeDid (idWord : UInt32) : UInt64 := (idWord.toUInt64 >>> 16) &&& 0xFFFF
@[inline] def isSamsungModemVid (idWord : UInt32) : Bool := pciDecodeVid idWord == pciVidSamsung

/-- Decodes PCIe Memory BAR0 size in bytes from the readback of writing `0xFFFFFFFF` to `CFG0 + 0x10`.
    Returns `0` for unimplemented (`0x00000000`) or invalid (`0xFFFFFFFF` / I/O BAR) masks. -/
@[inline]
def decodeBar0Size (maskWord : UInt32) : UInt64 :=
  let m := maskWord.toUInt64
  if m == 0 || m == 0xFFFFFFFF || (m &&& 1) != 0 then 0
  else
    let addrMask := m &&& 0xFFFFFFF0
    if addrMask == 0 then 0
    else ((addrMask ^^^ 0xFFFFFFFF) + 1) &&& 0xFFFFFFFF

/-- Computes `log2(size)` (`0..31`) for a power-of-2 BAR0 size (pure `UInt64`, zero `Nat`). -/
def bar0SizeLog2 (sz : UInt64) : UInt64 :=
  if sz == 0 then 0
  else
    let s1 := if (sz &&& 0xFFFF) == 0 then 16 else 0
    let v1 := sz >>> s1
    let s2 := if (v1 &&& 0x00FF) == 0 then 8 else 0
    let v2 := v1 >>> s2
    let s3 := if (v2 &&& 0x000F) == 0 then 4 else 0
    let v3 := v2 >>> s3
    let s4 := if (v3 &&& 0x0003) == 0 then 2 else 0
    let v4 := v3 >>> s4
    let s5 := if (v4 &&& 0x0001) == 0 then 1 else 0
    s1 + s2 + s3 + s4 + s5

/-- Packs PCIe0 bring-up result word: `(stage <<< 56) | (ltssm <<< 48) | (did <<< 16) | vid`. -/
@[inline]
def packModemResult (stage ltssm did vid : UInt64) : UInt64 :=
  ((stage &&& 0xFF) <<< 56) ||| ((ltssm &&& 0xFF) <<< 48) |||
  ((did &&& 0xFFFF) <<< 16) ||| (vid &&& 0xFFFF)

/-- Extended PCIe0 result packer carrying `bar0Log2` in `[47:40]` and `baseClass` in `[39:32]`
    (or `diag16` telemetry in `[47:32]` on timeout). -/
@[inline]
def packModemResultExt (stage ltssm hiByte loByte did vid : UInt64) : UInt64 :=
  ((stage &&& 0xFF) <<< 56) ||| ((ltssm &&& 0xFF) <<< 48) |||
  ((hiByte &&& 0xFF) <<< 40) ||| ((loByte &&& 0xFF) <<< 32) |||
  ((did &&& 0xFFFF) <<< 16) ||| (vid &&& 0xFFFF)

/-! ## 4. Kernel-Checked `decide` Proofs (S2MPU Cage Safety, `s5910` SPMI, S5400 GPIOs & BAR0) -/

/-- Universal theorem: EL2 kernel RAM `[0x80000000, 0x82000000)` is NEVER granted DMA access by
    `modemCagePageProt`, for ANY requested `dmaBase` and `dmaSize`! -/
theorem modem_cage_never_exposes_el2_ram
    (dmaBase dmaSize pa : UInt64)
    (h1 : siloEl2RamStart ≤ pa) (h2 : pa < siloEl2RamEnd) :
    modemCagePageProt dmaBase dmaSize pa = 0 := by
  unfold modemCagePageProt
  by_cases hv : isValidModemCage dmaBase dmaSize = true
  · simp only [hv, Bool.true_and]
    unfold isValidModemCage at hv
    simp only [Bool.and_eq_true, Bool.or_eq_true, decide_eq_true_eq] at hv
    have hdisj := hv.1.2
    rcases hdisj with hle | hge
    · have hnot : ¬ (pa < dmaBase + dmaSize) := fun hlt =>
        Nat.not_lt.mpr (Nat.le_trans hle h1) hlt
      simp [hnot]
    · have hnot : ¬ (dmaBase ≤ pa) := fun hle2 =>
        Nat.not_lt.mpr (Nat.le_trans hge hle2) h2
      simp [ge_iff_le, hnot]
  · simp [hv]

theorem pcie0_and_s2mpu_offsets_valid :
    (pmuHsi1Status &&& 3) = 0 ∧
    (pmuPcie0PhyCtrl &&& 3) = 0 ∧
    (cmuHsi1DbiAclk &&& 3) = 0 ∧
    (gpa5DatAddr &&& 3) = 0 ∧
    (gph0DatAddr &&& 3) = 0 ∧
    (gpp12DatAddr &&& 3) = 0 ∧
    (gpp16DatAddr &&& 3) = 0 ∧
    (pcie0ElbiBase + elbiAppLtssmEnable) = 0x12100054 ∧
    (pcie0ElbiBase + elbiRdlhLinkup) = 0x121002C8 ∧
    (pcie0DbiBase + dbiAtuCr1Out0) = 0x12700000 ∧
    (pcie0DbiBase + dbiAtuLoTgtOut0) = 0x12700014 ∧
    s2BuildContextCfg 8 = 0xFEDCBA98 ∧
    encodeIatuBdf 1 0 0 = 0x01000000 := by
  decide

theorem modem_cage_bounds_and_isolation_exact :
    -- Valid 2 MiB cage at 0x90000000 (cleanly outside EL2 RAM 0x80000000..0x82000000 & OLED FB 0xFAC00000)
    isValidModemCage 0x90000000 0x00200000 = true ∧
    -- Rejects cages overlapping EL2 RAM, OLED FB, unaligned, or zero-size!
    isValidModemCage 0x80000000 0x00200000 = false ∧
    isValidModemCage 0x81E00000 0x00200000 = false ∧
    isValidModemCage 0xFAC00000 0x00200000 = false ∧
    isValidModemCage 0x90010000 0x00200000 = false ∧
    isValidModemCage 0x90000000 0x00000000 = false ∧
    -- Two-level hardware S2MPU v9 walk proves ONLY [0x90000000, 0x90200000) gets RW (3);
    -- EL2 kernel, Vault, OLED FB, and adjacent pages ALL get NO_ACCESS (0)!
    evalModemCageProt 0x90000000 0x00200000 0x80080000 = 0 ∧ -- EL2 kernel code
    evalModemCageProt 0x90000000 0x00200000 0x80FFFFFF = 0 ∧ -- EL2 Vault/canary
    evalModemCageProt 0x90000000 0x00200000 0x81FFF000 = 0 ∧ -- EL2 top guard
    evalModemCageProt 0x90000000 0x00200000 0x8FFF0000 = 0 ∧ -- page right before cage
    evalModemCageProt 0x90000000 0x00200000 0x90000000 = 3 ∧ -- cage start: RW
    evalModemCageProt 0x90000000 0x00200000 0x901FFFFF = 3 ∧ -- cage end: RW
    evalModemCageProt 0x90000000 0x00200000 0x90200000 = 0 ∧ -- page right after cage
    evalModemCageProt 0x90000000 0x00200000 0xFAC00000 = 0 ∧ -- OLED FB (GB 3)
    -- Verify exact 64K SMPT words (4 words inside 2 MiB cage = 0xDDDDDDDD, outside = 0x11111111)
    buildModemCageSmptWord 2 511 0x90000000 0x00200000 = 0x11111111 ∧
    buildModemCageSmptWord 2 512 0x90000000 0x00200000 = 0xDDDDDDDD ∧
    buildModemCageSmptWord 2 515 0x90000000 0x00200000 = 0xDDDDDDDD ∧
    buildModemCageSmptWord 2 516 0x90000000 0x00200000 = 0x11111111 := by
  decide

theorem samsung_exynos5400_vid_decode_exact :
    pciDecodeVid 0x5400144D = pciVidSamsung ∧
    pciDecodeDid 0x5400144D = 0x5400 ∧
    isSamsungModemVid 0x5400144D = true ∧
    isSamsungModemVid 0xFFFFFFFF = false ∧
    packModemResult 0x06 ltssmStateL0 0x5400 pciVidSamsung = 0x061100005400144D := by
  decide

theorem s5910_spmi_framing_and_parity_exact :
    -- Odd parity checks: 0x00 (0 ones -> p=1), 0x02 (1 one -> p=0), 0x47 (4 ones -> p=1), 0x7F (7 ones -> p=0)
    spmiOddParity8 0x00 = 1 ∧
    spmiOddParity8 0x02 = 0 ∧
    spmiOddParity8 0x47 = 1 ∧
    spmiOddParity8 0x0E = 0 ∧
    spmiOddParity8 0x7F = 0 ∧
    -- `s5910@5` 13-bit EXT_REG_WRITEL (0x30) & EXT_REG_READL (0x38) command frames:
    -- 0x530 has popcount 4 (even -> p=1) -> (0x530 << 1) | 1 = 0x0A61
    -- 0x538 has popcount 5 (odd  -> p=0) -> (0x538 << 1) | 0 = 0x0A70
    spmiBuildCmdFrame s5910SpmiSid spmiCmdExtWriteL = 0x0A61 ∧
    spmiBuildCmdFrame s5910SpmiSid spmiCmdExtReadL  = 0x0A70 ∧
    -- Exact 9-bit `s5910,on_seq` wire frames (`0x211=0x47`, `0x236=0x0E`, `0x215=0x7F`, `0x20E=0x00`)
    spmiBuildDataFrame (s5910RegOn0 >>> 8) = 0x004 ∧
    spmiBuildDataFrame (s5910RegOn0 &&& 0xFF) = 0x023 ∧
    spmiBuildDataFrame s5910ValOn0 = 0x08F ∧
    spmiBuildDataFrame s5910ValOn1 = 0x01C ∧
    spmiBuildDataFrame s5910ValOn2 = 0x0FE ∧
    spmiBuildDataFrame 0x00 = 0x001 ∧
    -- Exact `s5910,seq` off frames (`0x215=0x0F`, `0x20E=0x04`, `0x240=0x10`)
    spmiBuildDataFrame s5910ValOff0 = 0x01F ∧
    spmiBuildDataFrame s5910ValOff1 = 0x008 ∧
    spmiBuildDataFrame s5910ValOff2 = 0x020 := by
  decide

theorem s5400_gpio_bank_addresses_and_bar0_exact :
    -- All 9 verified `zumapro` Exynos 5400 / `s5910` GPIO bank CON/DAT addresses (`pinctrl-gs.c`)
    (gpa3ConAddr &&& 3) = 0 ∧ gpa3DatAddr = 0x154D0064 ∧
    (gpa7ConAddr &&& 3) = 0 ∧ gpa7DatAddr = 0x154D00C4 ∧
    (gpp8ConAddr &&& 3) = 0 ∧ gpp8DatAddr = 0x10840104 ∧
    (gpp12ConAddr &&& 3) = 0 ∧ gpp12DatAddr = 0x10840184 ∧
    (gpp16ConAddr &&& 3) = 0 ∧ gpp16DatAddr = 0x10840224 ∧
    (gpp21ConAddr &&& 3) = 0 ∧ gpp21DatAddr = 0x10C40044 ∧
    -- BAR0 size decoding & log2 encoding (64 KiB, 1 MiB, 16 MiB, invalid/I/O)
    decodeBar0Size 0xFFFF0004 = 0x00010000 ∧ bar0SizeLog2 0x00010000 = 16 ∧
    decodeBar0Size 0xFFF00004 = 0x00100000 ∧ bar0SizeLog2 0x00100000 = 20 ∧
    decodeBar0Size 0xFF000000 = 0x01000000 ∧ bar0SizeLog2 0x01000000 = 24 ∧
    decodeBar0Size 0x00000000 = 0 ∧ decodeBar0Size 0xFFFFFFFF = 0 ∧ decodeBar0Size 0xFFFFFFF1 = 0 ∧
    packModemResultExt 0x06 ltssmStateL0 20 0x0D 0x5400 pciVidSamsung = 0x0611140D5400144D := by
  decide

/-! ## 5. Hardware S2MPU v9 (`s2mpu_s0_hsi1@0x12090000`) Cage Engine -/

private partial def s2PollIdle (fuel : UInt32) : BaseIO Bool := do
  if fuel == 0 then return false
  let st ← hwRead32 (s2mpuHsi1Base + s2RegStatus)
  if (st &&& 0x3) == 0 then return true
  else s2PollIdle (fuel - 1)

private def s2EnableV9 : BaseIO Unit := do
  hwWrite32 (s2mpuHsi1Base + s2RegV9ErrRespSet) 0xFF
  hwWrite32 (s2mpuHsi1Base + s2RegIntEnSet) 0xFF
  hwWrite32 (s2mpuHsi1Base + s2RegCtrl0) 0
  hwWrite32 (s2mpuHsi1Base + s2RegV9ProtEnSet) 0xFF
  hwWrite32 (s2mpuHsi1Base + s2RegCfgMptw) 0

private partial def s2WriteGbsForVid (vid gb allowGb smptPa : UInt64) (allowL2 : Bool) : BaseIO Unit := do
  if gb >= 64 then return ()
  if s2IsWritableGb gb then
    if allowL2 && gb == allowGb then
      hwWrite32 (s2mpuHsi1Base + s2RegL1L2Addr vid gb) ((smptPa >>> 4).toUInt32)
      hwWrite32 (s2mpuHsi1Base + s2RegL1Attr vid gb) 0x00000009 -- L2TABLE_EN | GRAN_64K
    else
      hwWrite32 (s2mpuHsi1Base + s2RegL1Attr vid gb) 0x00000000 -- 1G NO_ACCESS
  let nextGb := if gb + 1 == 4 then 34 else gb + 1
  s2WriteGbsForVid vid nextGb allowGb smptPa allowL2

private partial def s2WriteAllVids (vid allowGb smptPa : UInt64) (allowL2 : Bool) : BaseIO Unit := do
  if vid >= 8 then return ()
  s2WriteGbsForVid vid 0 allowGb smptPa allowL2
  s2WriteAllVids (vid + 1) allowGb smptPa allowL2

private def s2ProgramHsi1 (allowGb smptPa : UInt64) (allowL2 : Bool) : BaseIO UInt64 := do
  let ver ← hwRead32 (s2mpuHsi1Base + s2RegVersion)
  if (ver &&& 0xFFFF0000) != 0x90000000 then return 1
  let nctx ← hwRead32 (s2mpuHsi1Base + s2RegNumContext)
  let cfg := s2BuildContextCfg nctx
  if cfg == 0 then return 2
  hwWrite32 (s2mpuHsi1Base + s2RegCtxCfgVid) cfg
  s2WriteAllVids 0 allowGb smptPa allowL2
  hwWrite32 (s2mpuHsi1Base + s2RegAllInv) 1
  let ok ← s2PollIdle 200000
  if !ok then return 3
  s2EnableV9
  return 0

/-- Pure exported SMPT word builder for C to populate an 8 KiB (`2048 × u32`, 8 KiB-aligned)
    modem DMA cage table inside EL2 private RAM before calling `silo_modem_s2mpu_cage_with_smpt`. -/
@[export silo_modem_build_cage_smpt_word]
def exportBuildCageSmptWord (gb wordIdx dmaBasePhys dmaSizeBytes : UInt64) : UInt64 :=
  (buildModemCageSmptWord gb wordIdx dmaBasePhys dmaSizeBytes).toUInt64

/-- Arms `s2mpu_s0_hsi1@0x12090000` with either strict `DENY ALL` (`allow == 0`) or a real
    least-privilege 2 MiB..16 MiB S2MPU v9 Hardware DMA Cage (`allow == 1`, using the caller's
    D-cache-cleaned 8 KiB 64K SMPT table at `smptPa`).
    Fails CLOSED into `DENY ALL` if `dmaBasePhys`/`dmaSizeBytes` overlaps EL2 RAM or OLED FB! -/
@[export silo_modem_s2mpu_cage_with_smpt]
def modemS2mpuCageWithSmpt (dmaBasePhys dmaSizeBytes smptPa : UInt64) (allow : UInt32) : BaseIO UInt64 := do
  if allow == 0 then
    let rc ← s2ProgramHsi1 0 0 false
    if rc == 0 then return ((1 : UInt64) <<< 32) else return rc
  if !isValidModemCage dmaBasePhys dmaSizeBytes then
    let _ ← s2ProgramHsi1 0 0 false
    return 0xE1
  if smptPa == 0 || (smptPa &&& 0x1FFF) != 0 then
    let _ ← s2ProgramHsi1 0 0 false
    return 0xE2
  let gb := dmaBasePhys >>> 30
  let rc ← s2ProgramHsi1 gb smptPa true
  if rc == 0 then return ((2 : UInt64) <<< 32) ||| gb else return rc

/-- Standard 3-argument S2MPU v9 Hardware DMA Cage entry point:
    - `allow == 0`: enforces strict `DENY ALL` on `s2mpu_s0_hsi1@0x12090000` (returns `1 << 32`).
    - `allow != 0`: validates cage safety (fails CLOSED into `DENY ALL` on overlap with EL2/OLED!),
      reads previously installed L2 SMPT base at `L1ENTRY_L2TABLE_ADDR(0, gb)` (`<< 4`), and arms
      the cage if a valid 8 KiB-aligned SMPT is present; otherwise fails closed (`0xE2`). -/
@[export silo_modem_s2mpu_cage]
def modemS2mpuCage (dmaBasePhys dmaSizeBytes : UInt64) (allow : UInt32) : BaseIO UInt64 := do
  if allow == 0 then
    modemS2mpuCageWithSmpt dmaBasePhys dmaSizeBytes 0 0
  else
    if !isValidModemCage dmaBasePhys dmaSizeBytes then
      let _ ← s2ProgramHsi1 0 0 false
      return 0xE1
    let gb := dmaBasePhys >>> 30
    let smptReg ← hwRead32 (s2mpuHsi1Base + s2RegL1L2Addr 0 gb)
    let smptPa : UInt64 := smptReg.toUInt64 <<< 4
    modemS2mpuCageWithSmpt dmaBasePhys dmaSizeBytes smptPa 1

/-! ## 6. GPIO Helpers & Pure-Lean MIPI SPMI Bit-Bang Controller (`s5910@5` on `gpa3-2`/`gpa3-3`) -/

private def setGpioOut (conAddr datAddr : UInt64) (pin : UInt64) (high : Bool) : BaseIO Unit := do
  -- Write DAT before switching CON to OUTPUT to avoid output glitches!
  let dat ← hwRead32 datAddr
  let bit := (1 : UInt64) <<< (pin &&& 7)
  let newDat := if high then (dat.toUInt64 ||| bit) else (dat.toUInt64 &&& (bit ^^^ 0xFFFFFFFFFFFFFFFF))
  hwWrite32 datAddr newDat.toUInt32
  let shift := (pin &&& 7) <<< 2
  let con ← hwRead32 conAddr
  let mask := ((0xF : UInt64) <<< shift) ^^^ 0xFFFFFFFFFFFFFFFF
  let newCon := (con.toUInt64 &&& mask) ||| ((1 : UInt64) <<< shift) -- EXYNOS_PIN_FUNC_OUTPUT = 1
  hwWrite32 conAddr newCon.toUInt32

private def setGpioIn (conAddr : UInt64) (pin : UInt64) : BaseIO Unit := do
  let shift := (pin &&& 7) <<< 2
  let con ← hwRead32 conAddr
  let mask := ((0xF : UInt64) <<< shift) ^^^ 0xFFFFFFFFFFFFFFFF
  hwWrite32 conAddr (con.toUInt64 &&& mask).toUInt32 -- EXYNOS_PIN_FUNC_INPUT = 0

private def setGpioVal (datAddr : UInt64) (pin : UInt64) (high : Bool) : BaseIO Unit := do
  let dat ← hwRead32 datAddr
  let bit := (1 : UInt64) <<< (pin &&& 7)
  let newDat := if high then (dat.toUInt64 ||| bit) else (dat.toUInt64 &&& (bit ^^^ 0xFFFFFFFFFFFFFFFF))
  hwWrite32 datAddr newDat.toUInt32

private def getGpioVal (datAddr : UInt64) (pin : UInt64) : BaseIO Bool := do
  let dat ← hwRead32 datAddr
  return ((dat.toUInt64 >>> (pin &&& 7)) &&& 1) != 0

-- ~15..30 µs SPMI half-period pacing using uncached `GPIO_ALIVE` APB reads (zero new C externs;
-- fast in QEMU mock while guaranteeing >= 10 µs `delay_us` on real Tensor G4 silicon).
private partial def spmiDelayLoop (n : UInt64) : BaseIO Unit := do
  if n == 0 then return ()
  let _ ← hwRead32 gpa3DatAddr
  spmiDelayLoop (n - 1)

private def spmiClkDelay : BaseIO Unit := spmiDelayLoop 32

private def spmiSetClk (high : Bool) : BaseIO Unit := setGpioVal gpa3DatAddr 2 high
private def spmiSetDat (high : Bool) : BaseIO Unit := setGpioVal gpa3DatAddr 3 high
private def spmiGetDat : BaseIO Bool := getGpioVal gpa3DatAddr 3

private def spmiEnable : BaseIO Unit := do
  setGpioOut gpa3ConAddr gpa3DatAddr 2 false -- CLK out = 0
  setGpioOut gpa3ConAddr gpa3DatAddr 3 false -- DAT out = 0

private def spmiDisable : BaseIO Unit := do
  setGpioIn gpa3ConAddr 2 -- CLK in
  setGpioIn gpa3ConAddr 3 -- DAT in

private def spmiClockPulse : BaseIO Unit := do
  spmiSetClk true
  spmiClkDelay
  spmiSetClk false
  spmiClkDelay

/-- Exact `spmi_bus_arbitrate()` from `drivers/spmi/spmi_bit_bang.c:309-383`. -/
private def spmiBusArbitrate : BaseIO Unit := do
  setGpioOut gpa3ConAddr gpa3DatAddr 3 false
  spmiSetClk false
  spmiClkDelay
  spmiClkDelay
  spmiSetDat true
  spmiClkDelay; spmiClkDelay; spmiClkDelay; spmiClkDelay; spmiClkDelay
  -- first clock
  spmiClockPulse
  -- bus park cycle
  spmiSetClk true; spmiSetDat false; spmiClkDelay; spmiSetClk false; spmiClkDelay
  -- c
  spmiSetClk true; spmiSetDat true;  spmiClkDelay; spmiSetClk false; spmiClkDelay
  -- a (release DAT to input)
  spmiSetClk true; spmiSetDat false; setGpioIn gpa3ConAddr 3; spmiClkDelay; spmiSetClk false; spmiClkDelay
  -- xtra clock + mpl0 + mpl1 + mpl2
  spmiClockPulse
  spmiClockPulse
  spmiClockPulse
  spmiClockPulse
  -- mpl3 (reclaim DAT out = 1, then 0)
  spmiSetClk true; setGpioOut gpa3ConAddr gpa3DatAddr 3 true; spmiClkDelay; spmiSetClk false; spmiClkDelay
  spmiSetDat false

/-- Exact `spmi_send_ssc()` (`spmi_bit_bang.c:146-154`). -/
private def spmiSendSsc : BaseIO Unit := do
  setGpioOut gpa3ConAddr gpa3DatAddr 3 false
  spmiSetClk false
  spmiSetDat true
  spmiClkDelay
  spmiSetDat false
  spmiClkDelay

private partial def spmiSendBits (frame bitPos : UInt64) : BaseIO Unit := do
  if bitPos == 0 then return ()
  let idx := bitPos - 1
  let b := ((frame >>> idx) &&& 1) != 0
  spmiSetClk true
  spmiSetDat b
  spmiClkDelay
  spmiSetClk false
  spmiClkDelay
  spmiSendBits frame idx

private def spmiSend (frame numBits : UInt64) : BaseIO Unit := do
  spmiSetClk false
  spmiSendBits frame numBits

private partial def spmiRecvBits (rem acc : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return acc
  spmiSetClk true
  let b ← spmiGetDat
  let next := (acc <<< 1) ||| (if b then 1 else 0)
  spmiClkDelay
  spmiSetClk false
  spmiClkDelay
  spmiRecvBits (rem - 1) next

private def spmiRecv (numBits : UInt64) : BaseIO UInt64 := do
  spmiSetClk false
  spmiRecvBits numBits 0

/-- Exact `spmi_bus_park_cycle()` (`spmi_bit_bang.c:181-189`). -/
private def spmiBusPark : BaseIO Unit := do
  spmiSetClk true
  spmiSetDat false
  spmiClkDelay
  setGpioIn gpa3ConAddr 3
  spmiSetClk false
  spmiClkDelay

/-- Exact `spmi_recv_ack_nak_one_device()` (`spmi_bit_bang.c:191-204`). -/
private def spmiRecvAck : BaseIO Bool := do
  spmiBusPark
  spmiSetClk true
  spmiClkDelay
  spmiSetClk false
  let ack ← spmiGetDat
  spmiClkDelay
  spmiBusPark
  return ack

/-- MIPI SPMI Extended Register Write Long (1 byte, 16-bit register address).
    Exact wire match to `spmi_bb_write_cmd(..., SPMI_CMD_EXT_WRITEL, sid, reg16, &val8, 1)`. -/
private def spmiExtWriteLong1 (sid reg16 val8 : UInt64) : BaseIO Bool := do
  spmiEnable
  spmiBusArbitrate
  spmiSendSsc
  spmiSend (spmiBuildCmdFrame sid spmiCmdExtWriteL) 13
  spmiSend (spmiBuildDataFrame ((reg16 >>> 8) &&& 0xFF)) 9
  spmiSend (spmiBuildDataFrame (reg16 &&& 0xFF)) 9
  spmiSend (spmiBuildDataFrame (val8 &&& 0xFF)) 9
  let ack ← spmiRecvAck
  spmiDisable
  return ack

/-- MIPI SPMI Extended Register Read Long (1 byte, 16-bit register address).
    Returns `(parityOk <<< 8) | byteVal`. -/
private def spmiExtReadLong1 (sid reg16 : UInt64) : BaseIO UInt64 := do
  spmiEnable
  spmiBusArbitrate
  spmiSendSsc
  spmiSend (spmiBuildCmdFrame sid spmiCmdExtReadL) 13
  spmiSend (spmiBuildDataFrame ((reg16 >>> 8) &&& 0xFF)) 9
  spmiSend (spmiBuildDataFrame (reg16 &&& 0xFF)) 9
  spmiBusPark
  let raw9 ← spmiRecv 9
  spmiBusPark
  spmiDisable
  let byteVal := (raw9 >>> 1) &&& 0xFF
  let rxPar   := raw9 &&& 1
  let expPar  := spmiOddParity8 byteVal
  let parOk : UInt64 := if rxPar == expPar then 1 else 0
  return (parOk <<< 8) ||| byteVal

/-- Writes one `s5910@5` register with readback check and up to 3 retries (`s5910.c:221-252`). -/
private partial def s5910WriteRetry (reg16 val8 tries : UInt64) : BaseIO Bool := do
  if tries == 0 then return false
  let ack ← spmiExtWriteLong1 s5910SpmiSid reg16 val8
  if ack then
    let rd ← spmiExtReadLong1 s5910SpmiSid reg16
    if ((rd >>> 8) &&& 1) == 1 && (rd &&& 0xFF) == (val8 &&& 0xFF) then
      return true
  s5910WriteRetry reg16 val8 (tries - 1)

/-- Exact AOSP `s5910_turn_on_sequence` (`zumapro-board-cp-s5400-sit.dtsi:47-52`).
    Returns `(lpmParityOk <<< 12) | (lpmByte <<< 4) | stepAckMask4`. -/
private def s5910TurnOnSequence : BaseIO UInt64 := do
  let ok0 ← s5910WriteRetry s5910RegOn0 s5910ValOn0 2
  let ok1 ← s5910WriteRetry s5910RegOn1 s5910ValOn1 2
  let ok2 ← s5910WriteRetry s5910RegOn2 s5910ValOn2 2
  let ok3 ← s5910WriteRetry s5910RegLpmMode 0x00 2
  delayMs 1
  let lpm ← spmiExtReadLong1 s5910SpmiSid s5910RegLpmMode
  let m0 : UInt64 := if ok0 then 1 else 0
  let m1 : UInt64 := if ok1 then 2 else 0
  let m2 : UInt64 := if ok2 then 4 else 0
  let m3 : UInt64 := if ok3 then 8 else 0
  let mask := m0 ||| m1 ||| m2 ||| m3
  let lpmByte := lpm &&& 0xFF
  let lpmPar  := (lpm >>> 8) &&& 1
  return (lpmPar <<< 12) ||| (lpmByte <<< 4) ||| mask

/-- Exact AOSP `s5910_shutdown_sequence` (`zumapro-board-cp-s5400-sit.dtsi:42-45`). -/
private def s5910ShutdownSequence : BaseIO Unit := do
  let _ ← s5910WriteRetry s5910RegOn2 s5910ValOff0 1
  delayMs 50
  let _ ← s5910WriteRetry s5910RegLpmMode s5910ValOff1 1
  let _ ← s5910WriteRetry s5910RegOff2 s5910ValOff2 1

/-! ## 7. Real Exynos 5400 Power-On / Power-Off Sequences (`s5400/modem_ctrl_s5100.c`) -/

/-- Reads all 13 verified Exynos 5400 CP control/status GPIO pins into a compact 32-bit bitmask:
    - `[0]=gpa5-0 (CP_PS_HOLD)`, `[1]=gpa5-1 (CP2AP_WAKEUP)`, `[2]=gpa5-2 (CP_ACTIVE)`
    - `[3]=gpa7-3 (CP2AP_CP_WRST_N)`, `[4]=gph0-0 (PCIE0_PERST#)`
    - `[5]=gpp8-3 (AP2CP_PM_WRST_N)`, `[6]=gpp12-2 (AP2CP_CP_PWR_ON)`, `[7]=gpp12-3 (AP2CP_NRESET_N)`
    - `[8]=gpp16-0 (AP2CP_WAKEUP)`, `[9]=gpp16-1 (AP2CP_DUMP_NOTI)`, `[10]=gpp16-2 (AP2CP_PDA_ACTIVE)`
    - `[11]=gpp16-3 (AP2CP_CP_WRST_N)`, `[12]=gpp21-6 (AP2CP_PARTIAL_RST_N)`. -/
private def snapshotS5400Gpios : BaseIO UInt64 := do
  let gpa5  ← hwRead32 gpa5DatAddr
  let gpa7  ← hwRead32 gpa7DatAddr
  let gph0  ← hwRead32 gph0DatAddr
  let gpp8  ← hwRead32 gpp8DatAddr
  let gpp12 ← hwRead32 gpp12DatAddr
  let gpp16 ← hwRead32 gpp16DatAddr
  let gpp21 ← hwRead32 gpp21DatAddr
  let b0_2  := gpa5.toUInt64 &&& 0x7
  let b3    := ((gpa7.toUInt64 >>> 3) &&& 1) <<< 3
  let b4    := (gph0.toUInt64 &&& 1) <<< 4
  let b5    := ((gpp8.toUInt64 >>> 3) &&& 1) <<< 5
  let b6    := ((gpp12.toUInt64 >>> 2) &&& 1) <<< 6
  let b7    := ((gpp12.toUInt64 >>> 3) &&& 1) <<< 7
  let b8_11 := (gpp16.toUInt64 &&& 0xF) <<< 8
  let b12   := ((gpp21.toUInt64 >>> 6) &&& 1) <<< 12
  return b0_2 ||| b3 ||| b4 ||| b5 ||| b6 ||| b7 ||| b8_11 ||| b12

private partial def pollS5400Wake (iter maxIter : UInt64) : BaseIO UInt64 := do
  if iter >= maxIter then return iter
  let gpa5 ← hwRead32 gpa5DatAddr
  let psHold := (gpa5.toUInt64 &&& 1) != 0
  let cpWake := (gpa5.toUInt64 &&& 2) != 0
  let cpAct  := (gpa5.toUInt64 &&& 4) != 0
  -- Wait at least 200 ms (20 * 10 ms, matching `register_pcie:1040` `msleep(200)`) unless CP signals wake + PS_HOLD
  if iter >= 20 && psHold && (cpWake || cpAct) then
    delayMs 20
    return iter
  delayMs 10
  pollS5400Wake (iter + 1) maxIter

/-- Executes the full AOSP `android-gs-caimito-6.1-android16` Exynos 5400 power-on sequence:
    1. Configures `CP2AP_CP_WRST_N` (`gpa7-3`) as input, asserts `PCIE0_PERST# = 0`, sets boot straps
       (`AP2CP_PDA_ACTIVE = 1`, `AP2CP_DUMP_NOTI = 0`, `AP2CP_PARTIAL_RST_N = 1`).
    2. Runs `gpio_power_off_cp_with_s5910_on`: toggles `AP2CP_WAKEUP`, pulls `NRESET_N = 0`, runs
       bit-banged MIPI SPMI **`s5910` `on_seq`** (`0x211=0x47`, `0x236=0x0E`, `0x215=0x7F`, `0x20E=0x00`
       LPM off on `gpa3-2`/`gpa3-3` SID 5), then drives `CP_WRST_N = 0`, `CP_PWR_ON = 0` (30 ms), `PM_WRST_N = 0` (50 ms).
    3. Runs `gpio_power_offon_cp`: asserts & LATCHES HIGH `PM_WRST_N = 1` (10 ms) -> `CP_PWR_ON = 1` (10 ms) ->
       `NRESET_N = 1` (10 ms) -> `CP_WRST_N = 1`.
    4. Polls `CP_PS_HOLD` / `CP2AP_WAKEUP` / `CP2AP_PHONE_ACTIVE` (`gpa5[2:0]`) up to 250 ms (`>= 200 ms`).
    Returns `(gpioAfter <<< 32) | statusFlags`:
      - `[63:32]` = `gpioAfter` (13-bit S5400 GPIO snapshot)
      - `[31:24]` = `0x54` (completed marker)
      - `[23:17]` = poll iterations (`0..25`)
      - `[16]`    = `s5910` LPM readback parity OK
      - `[15:8]`  = `s5910` post-`on_seq` reg `0x20E` LPM byte (`0x00` = LPM off)
      - `[7:4]`   = `s5910` `on_seq` 4-step ACK/verify bitmask (`0xF` = all 4 OK)
      - `[3]`     = `CP2AP_PHONE_ACTIVE` (`gpa5[2]`)
      - `[2]`     = `CP2AP_WAKEUP` (`gpa5[1]`)
      - `[1]`     = `CP_PS_HOLD` (`gpa5[0]`)
      - `[0]`     = `1` (power-on sequence ran). -/
@[export silo_modem_power_on_s5400]
def powerOnS5400 : BaseIO UInt64 := do
  -- 1. Input setup + PERST# LOW + pre-power-on straps (`power_on_cp:1239-1241`)
  setGpioIn  gpa7ConAddr 3                        -- CP2AP_CP_WRST_N input
  setGpioOut gph0ConAddr  gph0DatAddr  0 false    -- PCIE0_PERST# = 0
  setGpioOut gpp16ConAddr gpp16DatAddr 2 true     -- AP2CP_PDA_ACTIVE = 1
  setGpioOut gpp16ConAddr gpp16DatAddr 1 false    -- AP2CP_DUMP_NOTI = 0 (normal boot)
  setGpioOut gpp21ConAddr gpp21DatAddr 6 true     -- AP2CP_PARTIAL_RST_N = 1

  -- 2. `gpio_power_off_cp_with_s5910_on` (`modem_ctrl_s5100.c:1097-1111`)
  setGpioOut gpp16ConAddr gpp16DatAddr 0 true     -- AP2CP_WAKEUP = 1
  delayMs 10
  setGpioOut gpp16ConAddr gpp16DatAddr 0 false    -- AP2CP_WAKEUP = 0
  setGpioOut gpp12ConAddr gpp12DatAddr 3 false    -- AP2CP_NRESET_N = 0

  -- Take `s5910@5` DCXO clock buffer out of LPM mode via SPMI bit-bang on `gpa3-2`/`gpa3-3`
  let s5910Res ← s5910TurnOnSequence

  setGpioOut gpp16ConAddr gpp16DatAddr 3 false    -- AP2CP_CP_WRST_N = 0
  setGpioOut gpp12ConAddr gpp12DatAddr 2 false    -- AP2CP_CP_PWR_ON = 0
  delayMs 30
  setGpioOut gpp8ConAddr  gpp8DatAddr  3 false    -- AP2CP_PM_WRST_N = 0
  delayMs 50

  -- 3. `gpio_power_offon_cp` (`modem_ctrl_s5100.c:1126-1129`) — `CP_PWR_ON` STAYS HIGH!
  setGpioOut gpp8ConAddr  gpp8DatAddr  3 true     -- AP2CP_PM_WRST_N = 1
  delayMs 10
  setGpioOut gpp12ConAddr gpp12DatAddr 2 true     -- AP2CP_CP_PWR_ON = 1 (LATCHED HIGH)
  delayMs 10
  setGpioOut gpp12ConAddr gpp12DatAddr 3 true     -- AP2CP_NRESET_N = 1
  delayMs 10
  setGpioOut gpp16ConAddr gpp16DatAddr 3 true     -- AP2CP_CP_WRST_N = 1

  -- 4. Bounded wait for CP ROM wake (`>= 200 ms`, up to `250 ms`)
  let iters ← pollS5400Wake 0 25

  -- 5. Snapshot post-wake GPIO state + pack telemetry
  let gpioAfter ← snapshotS5400Gpios
  let s5910Mask := s5910Res &&& 0xF
  let s5910Lpm  := (s5910Res >>> 4) &&& 0xFF
  let s5910Par  := (s5910Res >>> 12) &&& 1
  let cpFlags   := (gpioAfter &&& 0x7) <<< 1 -- [1]=PS_HOLD, [2]=CP2AP_WAKE, [3]=CP_ACTIVE
  let statusFlags : UInt64 :=
    ((0x54 : UInt64) <<< 24) |||
    ((iters &&& 0x7F) <<< 17) |||
    (s5910Par <<< 16) |||
    (s5910Lpm <<< 8) |||
    (s5910Mask <<< 4) |||
    cpFlags |||
    1
  return (gpioAfter <<< 32) ||| statusFlags

/-- Cleanly powers off the Exynos 5400 baseband (`power_shutdown_cp` + `gpio_power_off_cp`),
    parks PCIe0 LTSSM & `PERST#`, puts `s5910@5` clock buffer back into LPM (`s5910,seq`), and
    snaps `s2mpu_s0_hsi1@0x12090000` back to strict `DENY ALL`! -/
@[export silo_modem_power_off_s5400]
def powerOffS5400 : BaseIO Unit := do
  -- 1. Safely disable PCIe0 LTSSM only if HSI1 PD is ON, PHY isolation is released, and DBI clk is ungated!
  let hsi1St ← hwRead32 pmuHsi1Status
  let phyCtl ← hwRead32 pmuPcie0PhyCtrl
  let dbiClk ← hwRead32 cmuHsi1DbiAclk
  if (hsi1St &&& 0xF) == 0xF && (phyCtl &&& 1) != 0 && (dbiClk &&& 0x00200000) != 0 then
    hwWrite32 (pcie0ElbiBase + elbiAppLtssmEnable) 0x00
  setGpioOut gph0ConAddr gph0DatAddr 0 false      -- PCIE0_PERST# = 0

  -- 2. Assert NRESET_N LOW -> `s5910` shutdown sequence (`power_shutdown_cp:1300-1303`)
  setGpioOut gpp12ConAddr gpp12DatAddr 3 false    -- AP2CP_NRESET_N = 0
  delayMs 50
  s5910ShutdownSequence

  -- 3. `gpio_power_off_cp` (`modem_ctrl_s5100.c:1082-1087`)
  setGpioOut gpp16ConAddr gpp16DatAddr 0 true     -- AP2CP_WAKEUP = 1
  delayMs 10
  setGpioOut gpp16ConAddr gpp16DatAddr 0 false    -- AP2CP_WAKEUP = 0
  setGpioOut gpp12ConAddr gpp12DatAddr 3 false    -- AP2CP_NRESET_N = 0
  setGpioOut gpp16ConAddr gpp16DatAddr 3 false    -- AP2CP_CP_WRST_N = 0
  setGpioOut gpp12ConAddr gpp12DatAddr 2 false    -- AP2CP_CP_PWR_ON = 0
  delayMs 30
  setGpioOut gpp8ConAddr  gpp8DatAddr  3 false    -- AP2CP_PM_WRST_N = 0
  delayMs 50
  setGpioOut gpp16ConAddr gpp16DatAddr 2 false    -- AP2CP_PDA_ACTIVE = 0
  setGpioOut gpp21ConAddr gpp21DatAddr 6 false    -- AP2CP_PARTIAL_RST_N = 0

  -- 4. Snap `s2mpu_s0_hsi1` immediately back to strict `DENY ALL`
  let _ ← s2ProgramHsi1 0 0 false
  return ()

/-! ## 8. 100% SError-Safe Boot Probe & On-Demand PCIe0 / Exynos 5400 Bring-Up -/

/-- 100% SError-safe read-only default-boot probe for `BLK_HSI1` + `S2MPU_HSI1` + S5400 GPIOs.
    Reads ONLY always-on `PMU_ALIVE`, `CMU_HSI1`, `S2MPU_HSI1`, `GPIO_FAR_ALIVE` (`gpa5`), and
    `GPIO_HSI1` (`gph0`). NEVER touches isolated PCIe0 ELBI/DBI/PHY registers or pulses modem power!
    Returns packed `UInt64`:
      - `[63:56]` = `0x54` (probe OK marker)
      - `[55:48]` = `S2MPU_HSI1 PROT_EN` (`0xFF` = locked/caged)
      - `[47:40]` = `S2MPU_HSI1 FAULT_STATUS`
      - `[39:32]` = flags: `[0]=PS_HOLD`, `[1]=CP2AP_WAKE`, `[2]=CP_ACTIVE`, `[3]=PERST#`,
                           `[4]=PHY_ISOL_OFF`, `[5]=HSI1_PD_ON`, `[6]=S2MPU_V9`, `[7]=DBI_CLK_ON`
      - `[31:16]` = `PCIE0_PHY_CTRL` (`0x15463EC4`) low 16 bits
      - `[15:0]`  = `HSI1_STATUS` (`0x15462B04`) low 16 bits. -/
@[export silo_modem_probe_safe]
def modemProbeSafe : BaseIO UInt64 := do
  let hsi1St ← hwRead32 pmuHsi1Status
  let phyCtl ← hwRead32 pmuPcie0PhyCtrl
  let dbiClk ← hwRead32 cmuHsi1DbiAclk
  let s2Ver  ← hwRead32 (s2mpuHsi1Base + s2RegVersion)
  let s2Prot ← hwRead32 (s2mpuHsi1Base + s2RegV9ProtEnSet)
  let s2Flt  ← hwRead32 (s2mpuHsi1Base + s2RegFaultStatus)
  let gpa5   ← hwRead32 gpa5DatAddr
  let gph0   ← hwRead32 gph0DatAddr

  let f0 : UInt64 := if (gpa5.toUInt64 &&& 1) != 0 then 1 else 0       -- CP_PS_HOLD
  let f1 : UInt64 := if (gpa5.toUInt64 &&& 2) != 0 then 2 else 0       -- CP2AP_WAKEUP
  let f2 : UInt64 := if (gpa5.toUInt64 &&& 4) != 0 then 4 else 0       -- CP2AP_CP_ACTIVE
  let f3 : UInt64 := if (gph0.toUInt64 &&& 1) != 0 then 8 else 0       -- PCIE0_PERST#
  let f4 : UInt64 := if (phyCtl.toUInt64 &&& 1) != 0 then 16 else 0    -- PHY_ISOL_RELEASED
  let f5 : UInt64 := if (hsi1St.toUInt64 &&& 0xF) == 0xF then 32 else 0 -- HSI1_PD_ON
  let f6 : UInt64 := if (s2Ver &&& 0xFFFF0000) == 0x90000000 then 64 else 0
  let f7 : UInt64 := if (dbiClk.toUInt64 &&& 0x10200000) != 0 then 128 else 0
  let flags := f0 ||| f1 ||| f2 ||| f3 ||| f4 ||| f5 ||| f6 ||| f7

  return ((0x54 : UInt64) <<< 56) |||
         ((s2Prot.toUInt64 &&& 0xFF) <<< 48) |||
         ((s2Flt.toUInt64 &&& 0xFF) <<< 40) |||
         (flags <<< 32) |||
         ((phyCtl.toUInt64 &&& 0xFFFF) <<< 16) |||
         (hsi1St.toUInt64 &&& 0xFFFF)

private def cmuUngate (addr : UInt64) : BaseIO Unit := do
  let v ← hwRead32 addr
  hwWrite32 addr ((v &&& 0xEFFFFFFF) ||| 0x00200000)

private def cmuQchForceReq (addr : UInt64) : BaseIO Unit := do
  let v ← hwRead32 addr
  hwWrite32 addr ((v &&& 0xFFFFFFFC) ||| 0x00000002)

private def ungateHsi1Pcie0Clocks : BaseIO Unit := do
  -- Ungate all PCIE_GEN3_0 + UASC DBI/SLV clocks and force QCHs active (matching `SiloWifiPcie.lean`!)
  cmuUngate cmuHsi1AsApbPhy
  cmuUngate cmuHsi1DbiAclk
  cmuUngate cmuHsi1MstrAclk
  cmuUngate cmuHsi1SlvAclk
  cmuUngate cmuHsi1DrvApbClk
  cmuUngate cmuHsi1PhyRefClk
  cmuUngate cmuHsi1PhyUdbgClk
  cmuUngate cmuHsi1PhyApbClk
  cmuUngate cmuHsi1PhyWrapClk
  cmuUngate cmuHsi1UascDbiAclk
  cmuUngate cmuHsi1UascDbiPclk
  cmuUngate cmuHsi1UascSlvAclk
  cmuUngate cmuHsi1UascSlvPclk
  cmuQchForceReq cmuHsi1QchRef
  cmuQchForceReq cmuHsi1QchApb
  cmuQchForceReq cmuHsi1QchAxi
  cmuQchForceReq cmuHsi1QchDbi
  cmuQchForceReq cmuHsi1QchPcsApb
  cmuQchForceReq cmuHsi1QchPmaApb
  cmuQchForceReq cmuHsi1QchUdbg
  cmuQchForceReq cmuHsi1QchUascDbi
  cmuQchForceReq cmuHsi1QchUascSlv

/-- Configures `gph0-1` (`PCIE0_CLKREQ#`, func 2, pull-up) and `gph0-0` (`PCIE0_PERST#`, output LOW). -/
private def initPcie0PinsPerstLow : BaseIO Unit := do
  let dat ← hwRead32 gph0DatAddr
  hwWrite32 gph0DatAddr (dat &&& 0xFFFFFFFE) -- PERST# = LOW
  let con ← hwRead32 gph0ConAddr
  hwWrite32 gph0ConAddr ((con &&& 0xFFFFFF00) ||| 0x00000021) -- gph0-0=OUT(1), gph0-1=CLKREQ#(2)
  let pud ← hwRead32 gph0PudAddr
  hwWrite32 gph0PudAddr ((pud &&& 0xFFFFFF00) ||| 0x00000030) -- gph0-1 pull-up(3), gph0-0 no-pull(0)

private partial def pollBitSet (addr : UInt64) (bitMask : UInt32) (fuel : UInt32) : BaseIO Bool := do
  if fuel == 0 then return false
  let v ← hwRead32 addr
  if (v &&& bitMask) == bitMask then return true
  else pollBitSet addr bitMask (fuel - 1)

private partial def pollLtssmL0 (fuel : UInt32) : BaseIO UInt64 := do
  let v ← hwRead32 (pcie0ElbiBase + elbiRdlhLinkup)
  let st := v.toUInt64 &&& 0x3F
  if st == ltssmStateL0 || fuel == 0 then return st
  delayMs 1
  pollLtssmL0 (fuel - 1)

/-- Minimal verified Tensor G4 `PCIE0` (`ch_num == 0`, Gen1 x1 CP ROM boot mode)
    PHY power-down clear + External PLL + PMA/PCS init (`pcie-exynos-zuma-rc-cal.c:186-722` &
    `pcie-exynos-rc.c:3570-3581`). -/
private def initPcie0PhyGen1 : BaseIO Bool := do
  -- 0. SOC enable (`SiloWifiPcie.lean:608`) + PHY power-down clear (`ch_num == 0`)
  hwWrite32 (pcie0SocBase + 0x4000) 0x15
  let u0 ← hwRead32 (pcie0UdbgBase + 0xC700)
  hwWrite32 (pcie0UdbgBase + 0xC700) ((u0.toUInt64 &&& (0x2 ^^^ 0xFFFFFFFFFFFFFFFF)).toUInt32)
  delayMs 1
  let p600 ← hwRead32 (pcie0PhyBase + 0x0600)
  hwWrite32 (pcie0PhyBase + 0x0600) ((p600.toUInt64 &&& (0x30 ^^^ 0xFFFFFFFFFFFFFFFF)).toUInt32)
  hwWrite32 (pcie0PhyBase + 0x000C) 0x00
  hwWrite32 (pcie0PhyBase + 0x0928) 0x55
  hwWrite32 (pcie0PhyBase + 0x0580) 0x02
  hwWrite32 (pcie0PhyBase + 0x0208) 0x00
  hwWrite32 (pcie0PhyBase + 0x0228) 0x00

  -- 2. External PLL release & lock check (`udbg+0xC710/0xC700/0xC704`)
  hwWrite32 (pcie0PhyBase + 0x032C) 0x03
  let u1 ← hwRead32 (pcie0UdbgBase + 0xC710)
  hwWrite32 (pcie0UdbgBase + 0xC710) ((u1.toUInt64 &&& (0x2 ^^^ 0xFFFFFFFFFFFFFFFF)).toUInt32)
  let u2 ← hwRead32 (pcie0UdbgBase + 0xC700)
  hwWrite32 (pcie0UdbgBase + 0xC700) ((u2.toUInt64 &&& (0x2 ^^^ 0xFFFFFFFFFFFFFFFF)).toUInt32)
  let _ ← pollBitSet (pcie0UdbgBase + 0xC704) 0x08 5000 -- EXT_PLL_LOCK (bit 3)

  -- 3. SOC input clock select (External PLL) + Root Complex device type (`0x4`) + soft_pwr_rst
  let s0 ← hwRead32 (pcie0SocBase + 0x4004)
  hwWrite32 (pcie0SocBase + 0x4004) (((s0.toUInt64 &&& (0x4 ^^^ 0xFFFFFFFFFFFFFFFF)) ||| 0x30).toUInt32)
  hwWrite32 (pcie0ElbiBase + elbiDeviceType) 0x04
  hwWrite32 (pcie0ElbiBase + elbiSoftReset) 0x0F
  hwWrite32 (pcie0ElbiBase + elbiSoftReset) 0x0D
  delayMs 1
  hwWrite32 (pcie0ElbiBase + elbiSoftReset) 0x0F
  delayMs 1

  -- 4. PMA reset assert -> common/PCS settings -> PMA reset release
  hwWrite32 (pcie0ElbiBase + elbiPmaRst1) 0x01
  hwWrite32 (pcie0ElbiBase + elbiPmaRst2) 0x01
  hwWrite32 (pcie0ElbiBase + elbiPmaRst0) 0x01
  hwWrite32 (pcie0ElbiBase + elbiPmaRst1) 0x00
  hwWrite32 (pcie0ElbiBase + elbiPmaRst2) 0x00
  hwWrite32 (pcie0ElbiBase + elbiPmaRst0) 0x00
  hwWrite32 (pcie0ElbiBase + elbiSlvPendNak) 0x01

  -- Core PMA common + 38.4 MHz External PLL refclk + PCS (`pcie-exynos-zuma-rc-cal.c:588-689`)
  hwWrite32 (pcie0PhyBase + 0x0000) 0x88
  hwWrite32 (pcie0PhyBase + 0x001C) 0x66
  hwWrite32 (pcie0PhyBase + 0x0590) 0x02
  hwWrite32 (pcie0PhyBase + 0x07F8) 0xB0
  hwWrite32 (pcie0PhyBase + 0x0730) 0x08
  hwWrite32 (pcie0PhyBase + 0x0018) 0x01 -- ERIO on
  hwWrite32 (pcie0PcsBase + 0x0190) 0x100B0604
  hwWrite32 (pcie0PcsBase + 0x0154) 0x000700D5
  hwWrite32 (pcie0PcsBase + 0x0100) 0x16400000
  hwWrite32 (pcie0PcsBase + 0x0104) 0x08600000
  hwWrite32 (pcie0PcsBase + 0x0174) 0x00000007
  hwWrite32 (pcie0PcsBase + 0x0178) 0x00000100
  hwWrite32 (pcie0PcsBase + 0x017C) 0x00000010

  -- Release PMA reset & check PLL_LOCK (`phy+0x0A80` bit 0)
  hwWrite32 (pcie0ElbiBase + elbiPmaRst1) 0x01
  delayMs 1
  hwWrite32 (pcie0ElbiBase + elbiPmaRst2) 0x01
  hwWrite32 (pcie0ElbiBase + elbiPmaRst0) 0x01
  let pllOk ← pollBitSet (pcie0PhyBase + 0x0A80) 0x01 10000

  -- `pcie-exynos-rc.c:3567-3578`: PMU bit 10 (0x400), clear `udbg+0xC800[6:5]` (ch_num == 0), ungate PHY clk!
  -- NOTE: NEVER touch `pcie0DbiBase` (`0x12400890`) here before `elbiQchSel` & `elbiDbiL1ExitDis` are configured!
  let _ ← smcCall4 smcCmdPrivReg pmuPcie0PhyCtrl 0x400 0x400
  let u800 ← hwRead32 (pcie0UdbgBase + 0xC800)
  hwWrite32 (pcie0UdbgBase + 0xC800) ((u800.toUInt64 &&& (0x60 ^^^ 0xFFFFFFFFFFFFFFFF)).toUInt32)
  hwWrite32 (pcie0PhyBase + 0x032C) 0x00
  hwWrite32 (pcie0ElbiBase + elbiDbiL1ExitDis) 0x01
  return pllOk

/-- Configures DWC Root Complex in Gen1 x1 (`LINK_MODE_MIN_SPEED_BOOTING`) and starts LTSSM. -/
private def setupDwcRcAndTrainGen1X1 : BaseIO UInt64 := do
  -- `pcie-exynos-rc.c:3592-3617` — clear QCH clock gating BEFORE any `pcie0DbiBase` access!
  let l1m ← hwRead32 (pcie0ElbiBase + elbiAppReqExitL1M)
  hwWrite32 (pcie0ElbiBase + elbiAppReqExitL1M) ((l1m.toUInt64 ||| 0x11).toUInt32)
  hwWrite32 (pcie0ElbiBase + elbiLinkdownRstSel) 0x02 -- manual reset
  hwWrite32 (pcie0ElbiBase + elbiAppXferPend) 0x01
  let qch ← hwRead32 (pcie0ElbiBase + elbiQchSel)
  hwWrite32 (pcie0ElbiBase + elbiQchSel) ((qch.toUInt64 &&& (0xFFF ^^^ 0xFFFFFFFFFFFFFFFF)).toUInt32)
  hwWrite32 (pcie0ElbiBase + elbiMstrPendNak) 0x01
  hwWrite32 (pcie0ElbiBase + elbiDbiL1ExitDis) 0x01

  -- DWC RC registers: EQ off, Bus 0->1..255, Command IO|MEM|BM, TLS=Gen1, 1-lane width (`pcie-exynos-rc.c:3581,3650-3666`)
  hwWrite32 (pcie0DbiBase + dbiMiscControl) 0x01 -- DBI_RO_WR_EN = 1
  hwWrite32 (pcie0DbiBase + dbiGen3EqControl) 0x00012000
  hwWrite32 (pcie0DbiBase + dbiPciBusNumber) 0x00FF0100
  let cmd ← hwRead32 (pcie0DbiBase + dbiPciCommand)
  hwWrite32 (pcie0DbiBase + dbiPciCommand) ((cmd.toUInt64 ||| 0x0007).toUInt32)
  let lc2 ← hwRead32 (pcie0DbiBase + dbiLinkCtrl2Stat2)
  hwWrite32 (pcie0DbiBase + dbiLinkCtrl2Stat2) (((lc2.toUInt64 &&& 0xFFFFFFF0) ||| 1).toUInt32)
  let plc ← hwRead32 (pcie0DbiBase + dbiPortLinkCtrl)
  hwWrite32 (pcie0DbiBase + dbiPortLinkCtrl) (((plc.toUInt64 &&& 0xFFC0FFFF) ||| 0x00010000).toUInt32)
  let lws ← hwRead32 (pcie0DbiBase + dbiLinkWidthSpeed)
  hwWrite32 (pcie0DbiBase + dbiLinkWidthSpeed) (((lws.toUInt64 &&& 0xFFFFE0FF) ||| 0x00000100).toUInt32)
  hwWrite32 (pcie0DbiBase + dbiMiscControl) 0x00

  hwWrite32 (pcie0ElbiBase + elbiAppLtssmEnable) 0x01
  pollLtssmL0 100

/-- Non-destructive PCIe BAR0 size probe at `CFG0 + 0x10` (only call when `LTSSM == 0x11` & iATU armed). -/
private def probeEpBar0SizeUnsafe : BaseIO UInt64 := do
  let orig ← hwRead32 (pcie0Cfg0Base + 0x10)
  hwWrite32 (pcie0Cfg0Base + 0x10) 0xFFFFFFFF
  let mask ← hwRead32 (pcie0Cfg0Base + 0x10)
  hwWrite32 (pcie0Cfg0Base + 0x10) orig
  return decodeBar0Size mask

/-- Guarded Exynos 5400 Endpoint `Class/Rev` + `BAR0` size probe (BDF `1:0.0` at `0x40FFE000`).
    Verifies `PCIE0_PHY_CTRL[0] == 1` AND `LTSSM == 0x11 (S_L0)` before touching `CFG0`!
    Returns `(classRev32 <<< 32) | bar0SizeBytes32`, or `0` safely if link is not in `L0`. -/
@[export silo_modem_pcie0_probe_ep]
def modemPcie0ProbeEp : BaseIO UInt64 := do
  let phyCtl ← hwRead32 pmuPcie0PhyCtrl
  if (phyCtl &&& 1) == 0 then return 0
  let link ← hwRead32 (pcie0ElbiBase + elbiRdlhLinkup)
  if (link.toUInt64 &&& 0x3F) != ltssmStateL0 then return 0
  let classRev ← hwRead32 (pcie0Cfg0Base + 0x08)
  let bar0Sz   ← probeEpBar0SizeUnsafe
  return (classRev.toUInt64 <<< 32) ||| (bar0Sz &&& 0xFFFFFFFF)

/-- Opt-in on-demand `PCIE0` (`BLK_HSI1`) + `Exynos 5400` 5G Modem bring-up!
    1. Security-first: guarantees `s2mpu_s0_hsi1` is LOCKED or CAGED (enforces `DENY ALL` if open!).
    2. When `pulseCpOn != 0`: executes full `silo_modem_power_on_s5400()` (`s5910@5` SPMI clock buffer
       LPM-off + AOSP `s5100` GPIO power-on sequence with latched `CP_PWR_ON = 1` & 200 ms CP wake)
       BEFORE releasing `PERST#` and starting `APP_LTSSM_ENABLE`!
    3. Releases `PMU_ALIVE PCIE0_PHY_CTRL` (`0x15463EC4`) via EL3 `SMC_CMD_PRIV_REG` + ungates `CMU_HSI1`.
    4. Runs Gen1 x1 `PCIE0` PHY init + `PERST#` (20 ms delay) + DWC RC setup + `APP_LTSSM_ENABLE`
       (with 1 clean `PERST#` retry on link miss per `pcie-exynos-rc.c:3696-3703`).
    5. Once `S_L0 (0x11)` links up: programs iATU Outbound Region 0 (`CFG0`, BDF `1:0.0`), reads real
       `Exynos 5400` `VID:DID` (`0x144D:...`), `Class/Rev`, and `BAR0` size!
    Returns:
      - On `L0` (`stage = 0x06`): `(0x06 <<< 56) | (0x11 <<< 48) | (bar0Log2 <<< 40) | (baseClass <<< 32) | (did <<< 16) | vid`
      - On link timeout (`stage = 0x05` / `0x04`): `(stage <<< 56) | (ltssm <<< 48) | (pwrDiag16 <<< 32) | (gpa5Now & 0xFFFF)`
        where `pwrDiag16 = (s5910LpmByte << 8) | (s5910ParOk << 4) | s5910AckMask4` when `pulseCpOn != 0`!
      - On S2MPU lockdown failure (`stage = 0x01`): aborted before touching PCIe0 or modem power! -/
@[export silo_modem_pcie0_bringup]
def modemPcie0Bringup (pulseCpOn : UInt32) : BaseIO UInt64 := do
  -- Step 1: Security-first! Never touch PCIe0 or modem power unless s2mpu_s0_hsi1 is locked/caged!
  let prot0 ← hwRead32 (s2mpuHsi1Base + s2RegV9ProtEnSet)
  if (prot0 &&& 0xFF) != 0xFF then
    let rc ← s2ProgramHsi1 0 0 false
    if rc != 0 then return packModemResult 0x01 0 0 rc

  -- Step 2: Optional real Exynos 5400 power-on (`s5910` SPMI + `s5100` GPIO sequence) BEFORE PERST#/LTSSM
  let mut pwrRes : UInt64 := 0
  if pulseCpOn != 0 then
    pwrRes ← powerOnS5400

  -- Step 3: Release PMU_ALIVE PCIE0_PHY_CTRL (0x15463EC4) via SMC_CMD_PRIV_REG + ungate CMU_HSI1
  let smcRc ← smcCall4 smcCmdPrivReg pmuPcie0PhyCtrl privRegOptWrite 1
  if smcRc != 0 then
    hwWrite32 pmuPcie0PhyCtrl 1
  ungateHsi1Pcie0Clocks
  delayMs 2

  -- Step 4: Configure CLKREQ# (`gph0-1`) + PERST# LOW -> PHY Gen1 init -> release PERST# HIGH (20 ms)
  initPcie0PinsPerstLow
  delayMs 10
  let pllOk ← initPcie0PhyGen1
  setGpioOut gph0ConAddr gph0DatAddr 0 true  -- PERST# = HIGH
  delayMs 20

  -- Step 5: DWC RC Gen1 x1 setup + LTSSM enable (with 1 clean PERST# retry on miss)
  let mut ltssm ← setupDwcRcAndTrainGen1X1
  if ltssm != ltssmStateL0 && pllOk then
    hwWrite32 (pcie0ElbiBase + elbiAppLtssmEnable) 0x00
    setGpioOut gph0ConAddr gph0DatAddr 0 false
    delayMs 20
    setGpioOut gph0ConAddr gph0DatAddr 0 true
    delayMs 20
    ltssm ← setupDwcRcAndTrainGen1X1

  if ltssm != ltssmStateL0 then
    -- Park cleanly without hanging the bus!
    hwWrite32 (pcie0ElbiBase + elbiAppLtssmEnable) 0x00
    hwWrite32 (pcie0ElbiBase + elbiAppXferPend) 0x00
    setGpioOut gph0ConAddr gph0DatAddr 0 false
    let stg : UInt64 := if pllOk then 0x05 else 0x04
    let gpa5Now ← hwRead32 gpa5DatAddr
    let s5910Lpm := (pwrRes >>> 8) &&& 0xFF
    let s5910Meta := (((pwrRes >>> 16) &&& 1) <<< 4) ||| ((pwrRes >>> 4) &&& 0xF)
    return packModemResultExt stg ltssm s5910Lpm s5910Meta 0 (gpa5Now.toUInt64 &&& 0xFFFF)

  -- Step 6: L0 achieved! Program DWC iATU Outbound Region 0 (`CFG0`, BDF 1:0.0 -> 0x40FFE000) & poll ENABLE!
  hwWrite32 (pcie0DbiBase + dbiAtuLoBaseOut0) pcie0Cfg0Base.toUInt32
  hwWrite32 (pcie0DbiBase + dbiAtuHiBaseOut0) 0
  hwWrite32 (pcie0DbiBase + dbiAtuLimitOut0)  (pcie0Cfg0Base + 0x1FFF).toUInt32
  hwWrite32 (pcie0DbiBase + dbiAtuLoTgtOut0)  (encodeIatuBdf 1 0 0)
  hwWrite32 (pcie0DbiBase + dbiAtuHiTgtOut0)  0
  hwWrite32 (pcie0DbiBase + dbiAtuCr1Out0)    0x00000004 -- PCIE_ATU_TYPE_CFG0
  hwWrite32 (pcie0DbiBase + dbiAtuCr2Out0)    0x80000000 -- PCIE_ATU_ENABLE
  let iatuOk ← pollBitSet (pcie0DbiBase + dbiAtuCr2Out0) 0x80000000 1000
  if !iatuOk then
    return packModemResultExt 0x05 ltssm 0xEE 0x00 0 0

  let idWord    ← hwRead32 pcie0Cfg0Base
  let classRev  ← hwRead32 (pcie0Cfg0Base + 0x08)
  let bar0Sz    ← probeEpBar0SizeUnsafe
  let vid       := pciDecodeVid idWord
  let did       := pciDecodeDid idWord
  let baseClass := (classRev.toUInt64 >>> 24) &&& 0xFF
  let bar0Lg2   := bar0SizeLog2 bar0Sz
  return packModemResultExt 0x06 ltssm bar0Lg2 baseClass did vid

/-- Guarded PCIe0 CFG0 register read (`regOff < 0x1000`, 4-byte aligned) on BDF `1:0.0`.
    Verifies `PCIE0_PHY_CTRL` is un-isolated AND `LTSSM == 0x11 (L0)` before touching `0x40FFE000`!
    Returns `0xFFFFFFFF` safely if link is not in `L0`. -/
@[export silo_modem_pcie0_read_cfg]
def modemPcie0ReadCfg (regOff : UInt32) : BaseIO UInt32 := do
  let off := regOff.toUInt64
  if (off &&& 3) != 0 || off >= 0x1000 then return 0xFFFFFFFF
  let phyCtl ← hwRead32 pmuPcie0PhyCtrl
  if (phyCtl &&& 1) == 0 then return 0xFFFFFFFF
  let link ← hwRead32 (pcie0ElbiBase + elbiRdlhLinkup)
  if (link.toUInt64 &&& 0x3F) != ltssmStateL0 then return 0xFFFFFFFF
  hwRead32 (pcie0Cfg0Base + off)

end SiloModemPcie
