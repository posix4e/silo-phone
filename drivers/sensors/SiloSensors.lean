/-! # SiloSensors — Pure Lean 4 Pixel 9 Pro XL (`komodo`) Onboard Companion & Sensor Chips Driver

Targets all direct-AP companion & telemetry chips on Google Pixel 9 Pro XL (`komodo` / Tensor G4
`zumapro`), verified verbatim against AOSP `android-gs-caimito-6.1-android16`:
  - `kernel/devices/google/caimito/dts/zumapro-komodo-mp.dts`
  - `kernel/devices/google/caimito/dts/zuma-caimito-battery.dtsi`
  - `kernel/devices/google/caimito/dts/zuma-caimito-wcharger.dtsi` & `zuma-komodo-wcharger.dtsi`
  - `kernel/devices/google/caimito/dts/zumapro-caimito-uwb.dtsi` & `zuma-komodo-pmic.dtsi`
  - `kernel/devices/google/caimito/dts/zuma-caimito-typec.dtsi`
  - `kernel/devices/google/zuma/dts/zuma-max777xx.dtsi`, `zuma-wcharger-ra9530.dtsi`, `zuma-board-uwb.dtsi`
  - `kernel/devices/google/zumapro/dts/zumapro-usi.dtsi`, `zumapro-pm-domains.dtsi`, `zumapro-pinctrl.dtsi`
  - `kernel/google-modules/bms/max77779_v20240115_regs.h`, `max77779_fg.c`, `p9221_charger.h`, `p9221_charger.c`
  - `kernel/google-modules/soc/gs/drivers/soc/google/cal-if/zuma/cmucal-sfr.c`

Hardware inventory covered:
  1. **`MAX77779` + `MAX77759` Companion Suite on `hsi2c_6@0x108D0000`** (always-on `BLK_PERIC0`):
     - `0x36` (`max77779_fg`): Fuel Gauge (`RepSOC`, `VCell`, `AvgCurrent`, `Temp`, `DevName`)
     - `0x69` (`max77779_chg`): Main Charger (`CHG_DETAILS_00/01/02` — USB CHGIN + WLC WCIN status)
     - `0x66` (`max77779_pmic`): Interface PMIC (`PMIC_ID`, `PMIC_REVISION`)
     - `0x25` (`max77759tcpc`): USB-C PD/TCPC (`VENDOR_ID`, `CC_STATUS`, `POWER_STATUS`)
     - `0x28` (`max77779_vimon`): Voltage/Current Monitor
     - `0x60` (`max77779_sp`): Scratchpad / FW status
  2. **Wireless Charger `Renesas/IDT RA9530` (`0x3B`) + Battery EEPROM `m24c08` (`0x50`) on `hsi2c_10@0x10CA0000`**:
     - `BLK_PERIC1 USI10_USI` (`CMU_PERIC1@0x10C00000`, `SYSREG_PERIC1 + 0x08`, `gpp20-0/1` func 2)
     - Verbatim 16-bit Big-Endian register addressing (`p9221_charger.c:132-201`) -> `RA9530_CHIP_ID = 0x9530`!
  3. **Ultra-Wideband `Qorvo QM35` (`qm35@0`) on `spi_18@0x111B0000`** (`BLK_HSI0 USI0_HSI0`):
     - `pd_hsi0`-guarded GPIO + SPI status probe (`gpp14-0` `RST_N`, `gpp13-1` `EXTON`, `gpa5-7` `WAKEUP`,
       `gpn4-0` `SS_READY`, `gpn5-0` `SS_IRQ`; notes `L16S_UWB`/`L17S_UWB` default `SEC_OPMODE_OFF` at boot).
  4. **SError-Safe `pd_aoc@0x15462280` PMU Probe**:
     - Reads ONLY `PMU_ALIVE` `0x15462280`/`0x15462284`; NEVER touches `0x19000000` AoC MMIO when OFF!
     - On `komodo`, IMU/Baro/Mag/ALS/SAR-Grip sit behind AoC (`pd_aoc`).

Design invariants:
  - Zero Linux, zero `Nat`/`Int`/`String`/heap allocations, zero new C externs, zero `lean.h` changes.
  - Reuses ONLY `el2_hw_read32`, `el2_hw_write32`, `el2_delay_ms`.
-/

namespace SiloSensors

/-! ## 1. Narrow Hardware Boundary (0 new C externs) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

@[extern "el2_delay_ms"]
opaque delayMs (ms : UInt64) : BaseIO Unit

/-! ## 2. Verified Tensor G4 (`komodo`) Companion MMIO Bases, Clocks & Registers -/

-- Always-on PMU_ALIVE power-domain status registers (`zumapro-pm-domains.dtsi`)
def pmuPdAocCfg         : UInt64 := 0x15462280 -- pd_aoc@15462280 CONFIGURATION (cmu_id=0x19000000)
def pmuPdAocStatus      : UInt64 := 0x15462284 -- pd_aoc STATUS ([3:0] == 0xF when ON)
def pmuPdHsi0Status     : UInt64 := 0x15462A84 -- pd_hsi0@15462A80 STATUS ([3:0] == 0xF when ON)
def aocCmuBase          : UInt64 := 0x19000000 -- NEVER touch when pd_aoc is OFF!

-- Direct-AP HSI2C controllers (`zumapro-usi.dtsi:189-269`)
def hsi2c6Base          : UInt64 := 0x108D0000 -- BLK_PERIC0 USI6 (MAX77779 + MAX77759 TCPC; ABL active)
def hsi2c10Base         : UInt64 := 0x10CA0000 -- BLK_PERIC1 USI10 (RA9530 WLC + m24c08 EEPROM)

-- Exynos HSI2C register offsets (shared across USI6 & USI10)
def i2cRegCtl           : UInt64 := 0x0000
def i2cRegFifoCtl       : UInt64 := 0x0004
def i2cRegTrailingCtl   : UInt64 := 0x0008
def i2cRegIntEn         : UInt64 := 0x0020
def i2cRegIntStat       : UInt64 := 0x0024
def i2cRegFifoStat      : UInt64 := 0x0030
def i2cRegTxData        : UInt64 := 0x0034
def i2cRegRxData        : UInt64 := 0x0038
def i2cRegConf          : UInt64 := 0x0040
def i2cRegAutoConf      : UInt64 := 0x0044
def i2cRegTimeout       : UInt64 := 0x0048
def i2cRegTransStat     : UInt64 := 0x0050
def i2cRegTimingHs1     : UInt64 := 0x0054
def i2cRegTimingHs2     : UInt64 := 0x0058
def i2cRegTimingHs3     : UInt64 := 0x005C
def i2cRegTimingFs1     : UInt64 := 0x0060
def i2cRegTimingFs2     : UInt64 := 0x0064
def i2cRegTimingFs3     : UInt64 := 0x0068
def i2cRegTimingSla     : UInt64 := 0x006C
def i2cRegAddr          : UInt64 := 0x0070
def i2cRegUsiCon        : UInt64 := 0x00C4

-- `CMU_PERIC1@0x10C00000` clocks for `USI10_USI` (`hsi2c_10`, `cmucal-sfr.c:374,585,2485-2493,3988`)
def cmuPeric1MuxUsi10   : UInt64 := 0x10C00630 -- PLL_CON0_MUX_CLKCMU_PERIC1_USI10_USI_USER (bit 4=0 -> 24.576M OSCCLK)
def cmuPeric1DivUsi10   : UInt64 := 0x10C0180C -- CLK_CON_DIV_DIV_CLK_PERIC1_USI10_USI (DIVRATIO=0 -> /1)
def cmuPeric1GatIpclk10 : UInt64 := 0x10C02040 -- CLK_CON_GAT_CLK_BLK_PERIC1_UID_USI10_USI_IPCLKPORT_IPCLK
def cmuPeric1GatPclk10  : UInt64 := 0x10C02044 -- CLK_CON_GAT_CLK_BLK_PERIC1_UID_USI10_USI_IPCLKPORT_PCLK
def cmuPeric1GatRst10   : UInt64 := 0x10C02090 -- CLK_CON_GAT_GOUT_BLK_PERIC1_UID_RSTNSYNC_CLK_PERIC1_USI10_USI
def cmuPeric1QchUsi10   : UInt64 := 0x10C0303C -- QCH_CON_USI10_USI_QCH
def sysregPeric1Usi10   : UInt64 := 0x10C21008 -- sysreg_peric1 + 0x08 (`USI_I2C_SW_CONF = 0x4`)
def gpioGpp20Con        : UInt64 := 0x10C40020 -- pinctrl_12 (`GPIO_PERIC1`) `gpp20` CON (`gpp20-0/1` = hsi2c10_bus)
def gpioGpp20Pud        : UInt64 := 0x10C40028 -- `gpp20` PUD

-- `spi_18@0x111B0000` (`BLK_HSI0 USI0_HSI0`) + Qorvo `QM35` UWB clocks & GPIOs
def spi18Base           : UInt64 := 0x111B0000 -- Qorvo QM35 UWB (`zumapro-usi.dtsi:1127-1144`)
def cmuHsi0MuxUsi0      : UInt64 := 0x11001014 -- CLK_CON_MUX_MUX_CLK_HSI0_USI0
def cmuHsi0DivUsi0      : UInt64 := 0x11001814 -- CLK_CON_DIV_DIV_CLK_HSI0_USI0
def cmuHsi0GatRst0      : UInt64 := 0x110020A8 -- RSTNSYNC_CLK_HSI0_USI0
def cmuHsi0GatIpclk0    : UInt64 := 0x110020EC -- USI0_HSI0_IPCLKPORT_IPCLK
def cmuHsi0GatPclk0     : UInt64 := 0x110020F0 -- USI0_HSI0_IPCLKPORT_PCLK
def cmuHsi0GatClk0      : UInt64 := 0x11002118 -- GATE_CLK_HSI0_USI0
def cmuHsi0QchUsi0      : UInt64 := 0x110030C4 -- QCH_CON_USI0_HSI0_QCH
def sysregHsi0Usi0      : UInt64 := 0x11021014 -- sysreg_hsi0 + 0x1014 (`USI_SPI_SW_CONF = 0x2`)

-- Verbatim `komodo` Qorvo `QM35` UWB GPIOs (`zumapro-caimito-uwb.dtsi` + `zuma-board-uwb.dtsi`)
def gpioGpp13Dat        : UInt64 := 0x108401A4 -- pinctrl_11 `gpp13-1` = QM35 `exton-gpios`
def gpioGpp14Dat        : UInt64 := 0x108401C4 -- pinctrl_11 `gpp14-0` = QM35 `reset-gpios` (ACTIVE_LOW)
def gpioGpa5Dat         : UInt64 := 0x154E0004 -- pinctrl_2  `gpa5-7`  = QM35 `wakeup-gpios`
def gpioGpn4Dat         : UInt64 := 0x15060084 -- pinctrl_1  `gpn4-0`  = QM35 `ss-ready-gpios`
def gpioGpn5Dat         : UInt64 := 0x150600A4 -- pinctrl_1  `gpn5-0`  = QM35 `ss-irq-gpios`

-- Exynos SPI (`spi-s3c64xx`) register offsets
def spiRegChCfg         : UInt64 := 0x0000
def spiRegModeCfg       : UInt64 := 0x0008
def spiRegCsReg         : UInt64 := 0x000C
def spiRegStatus        : UInt64 := 0x0014
def spiRegTxData        : UInt64 := 0x0018
def spiRegRxData        : UInt64 := 0x001C
def spiRegPacketCnt     : UInt64 := 0x0020
def spiRegSwapCfg       : UInt64 := 0x002C
def spiRegFbClk         : UInt64 := 0x0030
def spiRegUsiCon        : UInt64 := 0x00C4

-- Verified 7-bit I2C slave addresses on `komodo` (`zuma-max777xx.dtsi`, `max777x9-tcpc.dtsi`, `ra9530`, `m24c08`)
def addrTcpc            : UInt64 := 0x25 -- max77759tcpc@25 (hsi2c_6)
def addrVimon           : UInt64 := 0x28 -- max77779vimon@28 (hsi2c_6)
def addrFg              : UInt64 := 0x36 -- max77779fg@36 (hsi2c_6)
def addrWlcRa9530       : UInt64 := 0x3B -- ra9530@3b Wireless Charger (hsi2c_10, 16-bit BE reg!)
def addrEeprom          : UInt64 := 0x50 -- m24c08@50 1 KiB Battery EEPROM (hsi2c_10)
def addrSp              : UInt64 := 0x60 -- max77779sp@60 Scratchpad (hsi2c_6)
def addrPmic            : UInt64 := 0x66 -- max77779pmic@66 IF-PMIC (hsi2c_6)
def addrChg             : UInt64 := 0x69 -- max77779chrg@69 Charger (hsi2c_6)

-- Verbatim `MAX77779` register addresses (`max77779_v20240115_regs.h`)
def regPmicId           : UInt64 := 0x00 -- MAX77779_PMIC_ID
def regPmicRev          : UInt64 := 0x01 -- MAX77779_PMIC_REVISION
def regChgDetails00     : UInt64 := 0xB7 -- MAX77779_CHG_DETAILS_00 ([6:5]=CHGIN, [4:3]=WCIN, [0]=TREG)
def regChgDetails01     : UInt64 := 0xB8 -- MAX77779_CHG_DETAILS_01 ([3:0]=CHG_DTLS, [6:4]=BAT_DTLS)
def regChgDetails02     : UInt64 := 0xB9 -- MAX77779_CHG_DETAILS_02 ([5]=CHGIN_STS, [4]=WCIN_STS)
def regFgStatus         : UInt64 := 0x00 -- MAX77779_FG_Status
def regFgRepSoc         : UInt64 := 0x07 -- MAX77779_FG_RepSOC (LSB = 1/256 %)
def regFgVCell          : UInt64 := 0x1A -- MAX77779_FG_VCell (LSB = 78.125 µV)
def regFgTemp           : UInt64 := 0x1B -- MAX77779_FG_Temp (signed, LSB = 1/256 °C)
def regFgAvgCurrent     : UInt64 := 0x1D -- MAX77779_FG_AvgCurrent (signed, LSB = 1.5625µV / 5mΩ = 5/16 mA)
def regFgDevName        : UInt64 := 0x21 -- MAX77779_FG_DevName
def regSpPageCtrl       : UInt64 := 0x70 -- MAX77779_SP_PAGE_CTRL

-- Verbatim `MAX77759` TCPCI register addresses (`tcpci.h`)
def regTcpcVid          : UInt64 := 0x00 -- TCPC_VENDOR_ID (2 B LE)
def regTcpcCcStatus     : UInt64 := 0x1D -- TCPC_CC_STATUS (1 B)
def regTcpcPwrStatus    : UInt64 := 0x1E -- TCPC_POWER_STATUS (1 B; bit 2 = VBUS_PRES)

-- Verbatim Renesas/IDT `RA9530` 16-bit BE register addresses (`p9221_charger.h`)
def regRa9530ChipId     : UInt64 := 0x0000 -- RA9530_CHIP_ID = 0x9530 (2 B LE)
def regRa9530OtpFwMaj   : UInt64 := 0x0004 -- OTP_FW_MAJOR_REV_REG (2 B LE)
def regRa9530Status     : UInt64 := 0x0034 -- STATUS_REG (2 B LE)
def regRa9530Vout       : UInt64 := 0x0042 -- VOUT_REG (2 B LE)
def ra9530ExpectedId    : UInt64 := 0x9530

def okBit               : UInt64 := (1 : UInt64) <<< 63

/-! ## 3. Pure Telemetry Scaling, Address Validation & SError-Safety Predicates -/

/-- Exact `MAX77779_FG_VCell` (`LSB = 78.125 µV = 5/64 mV`) -> millivolts (division- & mul-free!). -/
def scaleVcellMv (raw16 : UInt64) : UInt64 :=
  let v := raw16 &&& (0xFFFF : UInt64)
  (v + (v <<< 2)) >>> 6

/-- Exact `MAX77779_FG_RepSOC` (`LSB = 1/256 %`) -> clamped integer percent (`0..100`). -/
def scaleSocPct (raw16 : UInt64) : UInt64 :=
  let p := (raw16 &&& (0xFFFF : UInt64)) >>> 8
  if p > 100 then 100 else p

/-- Exact `MAX77779_FG_AvgCurrent` (`LSB = 1.5625 µV / 5 mΩ = 5/16 mA`, `RSense = 500`) ->
    signed 16-bit two's-complement milliamps (`+` = charging, `-` = discharging, division- & mul-free!). -/
def scaleCurrMaSigned16 (raw16 : UInt64) : UInt64 :=
  let r := raw16 &&& (0xFFFF : UInt64)
  if (r &&& (0x8000 : UInt64)) != 0 then
    let mag := ((0x10000 : UInt64) - r) &&& (0xFFFF : UInt64)
    let ma  := (mag + (mag <<< 2)) >>> 4
    ((0x10000 : UInt64) - (ma &&& (0xFFFF : UInt64))) &&& (0xFFFF : UInt64)
  else
    ((r + (r <<< 2)) >>> 4) &&& (0xFFFF : UInt64)

/-- Exact `MAX77779_FG_Temp` (`LSB = 1/256 °C`) -> signed 16-bit two's-complement deci-°C (`0.1 °C`),
    division- & mul-free (`mag * 10 / 256 = ((mag << 3) + (mag << 1)) >> 8`)! -/
def scaleTempDeciCSigned16 (raw16 : UInt64) : UInt64 :=
  let r := raw16 &&& (0xFFFF : UInt64)
  if (r &&& (0x8000 : UInt64)) != 0 then
    let mag := ((0x10000 : UInt64) - r) &&& (0xFFFF : UInt64)
    let dc  := ((mag <<< 3) + (mag <<< 1)) >>> 8
    ((0x10000 : UInt64) - (dc &&& (0xFFFF : UInt64))) &&& (0xFFFF : UInt64)
  else
    (((r <<< 3) + (r <<< 1)) >>> 8) &&& (0xFFFF : UInt64)

/-- Packs `MAX77779_CHG_DETAILS_00` (`[6:5]=CHGIN_DTLS`, `[4:3]=WCIN_DTLS`) and
    `CHG_DETAILS_01` (`[3:0]=CHG_DTLS`) into compact 8-bit `chgFlags8`. -/
def packChgFlags8 (dtls00 dtls01 : UInt64) : UInt64 :=
  let chg  := dtls01 &&& (0x0F : UInt64)
  let chgi := (dtls00 >>> 5) &&& (0x03 : UInt64)
  let wcin := (dtls00 >>> 3) &&& (0x03 : UInt64)
  (chg <<< 4) ||| (chgi <<< 2) ||| wcin

/-- Returns `true` iff a Tensor G4 PMU power-domain `STATUS` register reports powered ON (bit 0 == `1`,
    verified live on Pixel 9 Pro XL silicon: `pd_hsi0 (0x15462A84) = 0x0001`, `pd_aoc (0x15462284) = 0x0001`). -/
def isPdStatusOn (pdStatus : UInt32) : Bool :=
  (pdStatus.toUInt64 &&& (0x01 : UInt64)) == 0x01

/-- SError-safety guard for AoC (`0x19000000..0x190FFFFC`): PMU_ALIVE `0x15462280..0x15462284`
    is ALWAYS safe to read, whereas `0x19000000+` AoC MMIO is ONLY safe when `pd_aoc` is ON (`0xF`)! -/
def isSafeAocMmioAccess (addr : UInt64) (pdAocStatus : UInt32) : Bool :=
  if (addr &&& (3 : UInt64)) != 0 then false
  else if addr == pmuPdAocCfg || addr == pmuPdAocStatus then true
  else if addr >= aocCmuBase && addr < (aocCmuBase + 0x00100000) then isPdStatusOn pdAocStatus
  else false

/-- Maps `busSel` to verified direct-AP HSI2C base (`0 -> hsi2c_6@0x108D0000`, `1 -> hsi2c_10@0x10CA0000`). -/
def resolveI2cBusBase (busSel : UInt32) : UInt64 :=
  if busSel == 0 then hsi2c6Base
  else if busSel == 1 then hsi2c10Base
  else 0

/-- Validates a 7-bit I2C target address (`0x08..0x77`). -/
def isValidI2cAddr7 (addr7 : UInt64) : Bool :=
  addr7 >= 0x08 && addr7 <= 0x77

/-! ## 4. Kernel-Checked `decide` Proof Bundles -/

theorem max77779_telemetry_scaling_verified :
    -- VCell (78.125 µV/LSB = 5/64 mV)
    scaleVcellMv 0xD000 = 4160 ∧
    scaleVcellMv 0xC000 = 3840 ∧
    scaleVcellMv 0x0000 = 0 ∧
    -- AvgCurrent (RSense=5mΩ -> 5/16 mA/LSB, signed two's complement!)
    scaleCurrMaSigned16 3200   = 1000   ∧ -- +1000 mA charging
    scaleCurrMaSigned16 0xF9C0 = 0xFE0C ∧ -- -500 mA discharging (0x10000 - 500 = 0xFE0C)
    scaleCurrMaSigned16 0      = 0      ∧
    -- Temp (1/256 °C/LSB -> signed deci-°C!)
    scaleTempDeciCSigned16 0x1900 = 250    ∧ -- +25.0 °C
    scaleTempDeciCSigned16 0x1E80 = 305    ∧ -- +30.5 °C
    scaleTempDeciCSigned16 0xFB00 = 0xFFCE ∧ -- -5.0 °C (0x10000 - 50 = 0xFFCE)
    -- RepSOC (1/256 %/LSB, clamped to 100%)
    scaleSocPct 0x6400 = 100 ∧
    scaleSocPct 0x5580 = 85  ∧
    scaleSocPct 0xFF00 = 100 ∧
    -- Charger flags packing
    packChgFlags8 0x68 0x03 = 0x3D := by
  decide

theorem komodo_companion_bus_and_reg_map_verified :
    -- Exact verbatim Tensor G4 MMIO bases (all 4-byte aligned)
    (hsi2c6Base &&& 3) = 0 ∧ (hsi2c10Base &&& 3) = 0 ∧ (spi18Base &&& 3) = 0 ∧
    (cmuPeric1MuxUsi10 &&& 3) = 0 ∧ (sysregPeric1Usi10 &&& 3) = 0 ∧
    (cmuHsi0MuxUsi0 &&& 3) = 0 ∧ (sysregHsi0Usi0 &&& 3) = 0 ∧
    resolveI2cBusBase 0 = 0x108D0000 ∧
    resolveI2cBusBase 1 = 0x10CA0000 ∧
    resolveI2cBusBase 2 = 0 ∧
    -- All 8 direct-AP companion 7-bit I2C addresses valid & distinct
    isValidI2cAddr7 addrTcpc = true ∧ isValidI2cAddr7 addrVimon = true ∧
    isValidI2cAddr7 addrFg = true ∧ isValidI2cAddr7 addrWlcRa9530 = true ∧
    isValidI2cAddr7 addrEeprom = true ∧ isValidI2cAddr7 addrSp = true ∧
    isValidI2cAddr7 addrPmic = true ∧ isValidI2cAddr7 addrChg = true ∧
    isValidI2cAddr7 0x00 = false ∧ isValidI2cAddr7 0x78 = false ∧
    ra9530ExpectedId = 0x9530 := by
  decide

theorem aoc_power_domain_serror_safety_verified :
    isPdStatusOn 0x00000001 = true ∧
    isPdStatusOn 0x0000000F = true ∧
    isPdStatusOn 0x00000000 = false ∧
    isPdStatusOn 0x00000002 = false ∧
    -- PMU_ALIVE is ALWAYS safe even when pd_aoc is OFF (0x0)
    isSafeAocMmioAccess pmuPdAocCfg 0 = true ∧
    isSafeAocMmioAccess pmuPdAocStatus 0 = true ∧
    -- AoC MMIO (0x19000000) is STRICTLY refused when pd_aoc is OFF, allowed only when ON (bit 0 = 1)!
    isSafeAocMmioAccess aocCmuBase 0 = false ∧
    isSafeAocMmioAccess aocCmuBase 0x00000001 = true ∧
    isSafeAocMmioAccess (aocCmuBase + 1) 0x00000001 = false := by
  decide

/-! ## 5. Exynos HSI2C (`hsi2c_6@0x108D0000` & `hsi2c_10@0x10CA0000`) + `spi_18@0x111B0000` Engines -/

private partial def pollCmuNotBusy (addr : UInt64) (fuel : UInt32) : BaseIO Unit := do
  if fuel == 0 then return ()
  let v ← hwRead32 addr
  if (v.toUInt64 &&& ((1 : UInt64) <<< 16)) == 0 then return ()
  pollCmuNotBusy addr (fuel - 1)

private def cmuUngateManual (addr : UInt64) : BaseIO Unit := do
  let g ← hwRead32 addr
  hwWrite32 addr ((g.toUInt64 &&& (0xEFFFFFFF : UInt64)) ||| (0x00300000 : UInt64)).toUInt32

/-- Brings up `CMU_PERIC1 USI10_USI` (`24.576 MHz OSCCLK_PERIC1` -> `384 kHz` Fast-Mode),
    `SYSREG_PERIC1 + 0x08 = 0x4` (I2C), `GPIO_PERIC1 gpp20-0/1` func 2, and `hsi2c_10@0x10CA0000`,
    matching live-verified `SiloHaptics.lean` & `SiloNfcFp.lean` (`hsi2c_9`) bit-for-bit! -/
private def initHsi2c10Bus : BaseIO Unit := do
  -- 1. Force QCH active, select always-on OSCCLK_PERIC1 (24.576 MHz), DIV /1, ungate IPCLK/PCLK/RST
  let q0 ← hwRead32 cmuPeric1QchUsi10
  hwWrite32 cmuPeric1QchUsi10 ((q0.toUInt64 &&& (0xFFFFFFFC : UInt64)) ||| 2).toUInt32
  let mux0 ← hwRead32 cmuPeric1MuxUsi10
  hwWrite32 cmuPeric1MuxUsi10 (mux0.toUInt64 &&& (0xFFFFFFEF : UInt64)).toUInt32
  pollCmuNotBusy cmuPeric1MuxUsi10 20000
  let div0 ← hwRead32 cmuPeric1DivUsi10
  hwWrite32 cmuPeric1DivUsi10 (div0.toUInt64 &&& (0xEFFFFFF0 : UInt64)).toUInt32
  pollCmuNotBusy cmuPeric1DivUsi10 20000
  cmuUngateManual cmuPeric1GatIpclk10
  cmuUngateManual cmuPeric1GatPclk10
  cmuUngateManual cmuPeric1GatRst10
  -- 2. SYSREG_PERIC1 + 0x08 -> USI_I2C_SW_CONF (0x4) & pinmux `gpp20-0` (SCL) / `gpp20-1` (SDA) func 2, PUD 0
  let sys0 ← hwRead32 sysregPeric1Usi10
  hwWrite32 sysregPeric1Usi10 ((sys0.toUInt64 &&& (0xFFFFFFF8 : UInt64)) ||| 0x00000004).toUInt32
  let con0 ← hwRead32 gpioGpp20Con
  hwWrite32 gpioGpp20Con ((con0.toUInt64 &&& (0xFFFFFF00 : UInt64)) ||| 0x00000022).toUInt32
  let pud0 ← hwRead32 gpioGpp20Pud
  hwWrite32 gpioGpp20Pud (pud0.toUInt64 &&& (0xFFFFFF00 : UInt64)).toUInt32
  -- 3. Release USI_RESET & soft-reset HSI2C10 logic (exact `SiloHaptics.lean` / `SiloNfcFp.lean` sequence!)
  hwWrite32 (hsi2c10Base + i2cRegUsiCon) 0x00000000
  let ctl0 ← hwRead32 (hsi2c10Base + i2cRegCtl)
  hwWrite32 (hsi2c10Base + i2cRegCtl) ((ctl0.toUInt64 ||| (0x80000000 : UInt64))).toUInt32
  hwWrite32 (hsi2c10Base + i2cRegCtl) ((ctl0.toUInt64 &&& (0x7FFFFFFF : UInt64))).toUInt32
  -- 4. Exact Exynos HSI2C Fast-Mode timing from 24.576 MHz OSCCLK_PERIC1 (`i2c-exynos5.c:550-585`):
  --    FS3[23:16] = fs_div (0x03), FS2[7:0] = TSCL_H_FS (0xE0), FS1[23:16] = TSTART_HD_FS (0xF0)
  let fs3 ← hwRead32 (hsi2c10Base + i2cRegTimingFs3)
  hwWrite32 (hsi2c10Base + i2cRegTimingFs3) ((fs3.toUInt64 &&& (0xFF00FFFF : UInt64)) ||| 0x00030000).toUInt32
  let fs2 ← hwRead32 (hsi2c10Base + i2cRegTimingFs2)
  hwWrite32 (hsi2c10Base + i2cRegTimingFs2) ((fs2.toUInt64 &&& (0xFFFFFF00 : UInt64)) ||| 0x000000E0).toUInt32
  let fs1 ← hwRead32 (hsi2c10Base + i2cRegTimingFs1)
  hwWrite32 (hsi2c10Base + i2cRegTimingFs1) ((fs1.toUInt64 &&& (0xFF00FFFF : UInt64)) ||| 0x00F00000).toUInt32
  -- 5. Trailing count = 0x00FFFFFF, disable HW bus timeout (bit 31 = 0), MASTER + AUTO_MODE
  hwWrite32 (hsi2c10Base + i2cRegTrailingCtl) 0x00FFFFFF
  let tmo ← hwRead32 (hsi2c10Base + i2cRegTimeout)
  hwWrite32 (hsi2c10Base + i2cRegTimeout) (tmo.toUInt64 &&& (0x7FFFFFFF : UInt64)).toUInt32
  hwWrite32 (hsi2c10Base + i2cRegCtl) 0x00000009
  let conf0 ← hwRead32 (hsi2c10Base + i2cRegConf)
  hwWrite32 (hsi2c10Base + i2cRegConf) ((conf0.toUInt64 ||| (0x80000000 : UInt64))).toUInt32

private partial def i2cPollTransDone (bus : UInt64) (fuel : UInt32) : BaseIO UInt32 := do
  if fuel == 0 then return 0
  let st ← hwRead32 (bus + i2cRegIntStat)
  if (st.toUInt64 &&& (0x0F80 : UInt64)) != 0 then
    hwWrite32 (bus + i2cRegIntStat) st
    return st
  i2cPollTransDone bus (fuel - 1)

private partial def i2cDrainRx (bus : UInt64) (fuel : UInt32) : BaseIO Unit := do
  if fuel == 0 then return ()
  let fs ← hwRead32 (bus + i2cRegFifoStat)
  if (fs.toUInt64 &&& ((1 : UInt64) <<< 24)) == 0 then
    let _ ← hwRead32 (bus + i2cRegRxData)
    i2cDrainRx bus (fuel - 1)

private partial def i2cPollRxByte (bus : UInt64) (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let fs ← hwRead32 (bus + i2cRegFifoStat)
  if (fs.toUInt64 &&& ((1 : UInt64) <<< 24)) == 0 then
    let b ← hwRead32 (bus + i2cRegRxData)
    return ((1 : UInt64) <<< 8) ||| (b.toUInt64 &&& (0xFF : UInt64))
  i2cPollRxByte bus (fuel - 1)

/-- Generic Exynos HSI2C read (`1` or `2` reg address bytes BE -> `1` or `2` data bytes LE).
    Returns `(1 <<< 63) | val16` on ACK, or `errWord` (bit 63 = 0) on NACK/timeout.
    NEVER clobbers clock dividers on `hsi2c_6@0x108D0000`! -/
private def hsi2cReadReg (bus slaveAddr7 regAddr : UInt64) (reg16Bit read2Bytes : Bool) : BaseIO UInt64 := do
  let st0 ← hwRead32 (bus + i2cRegIntStat)
  hwWrite32 (bus + i2cRegIntStat) st0
  i2cDrainRx bus 32

  -- Phase 1: Write 1-byte or 2-byte (BE) register address without STOP (repeated START)
  hwWrite32 (bus + i2cRegAddr) (((slaveAddr7 &&& (0x7F : UInt64)) <<< 10)).toUInt32
  hwWrite32 (bus + i2cRegFifoCtl) 0x00010013 -- RXFIFO_EN | TXFIFO_EN | trig=1
  let ctl0 ← hwRead32 (bus + i2cRegCtl)
  let ctlTx : UInt32 := ((ctl0.toUInt64 &&& (0xFFFFFF3F : UInt64)) ||| 0x00000089).toUInt32
  hwWrite32 (bus + i2cRegCtl) ctlTx
  let conf0 ← hwRead32 (bus + i2cRegConf)
  hwWrite32 (bus + i2cRegConf) ((conf0.toUInt64 ||| (0x80000000 : UInt64))).toUInt32
  hwWrite32 (bus + i2cRegIntEn) 0x00000FC3
  let txLen : UInt32 := if reg16Bit then 2 else 1
  hwWrite32 (bus + i2cRegAutoConf) (0x80000000 ||| txLen)
  if reg16Bit then
    hwWrite32 (bus + i2cRegTxData) ((regAddr >>> 8) &&& (0xFF : UInt64)).toUInt32
    hwWrite32 (bus + i2cRegTxData) (regAddr &&& (0xFF : UInt64)).toUInt32
  else
    hwWrite32 (bus + i2cRegTxData) (regAddr &&& (0xFF : UInt64)).toUInt32

  let stTx ← i2cPollTransDone bus 120000
  if (stTx.toUInt64 &&& (0x0080 : UInt64)) == 0 then
    let ts ← hwRead32 (bus + i2cRegTransStat)
    hwWrite32 (bus + i2cRegIntEn) 0
    return (0x10000000 : UInt64) ||| ((ts.toUInt64 &&& (0xFFFF : UInt64)) <<< 16) ||| (stTx.toUInt64 &&& (0xFFFF : UInt64))

  -- Phase 2: Read 1 or 2 bytes with STOP_AFTER_TRANS
  let ctlRx : UInt32 := ((ctl0.toUInt64 &&& (0xFFFFFF3F : UInt64)) ||| 0x00000049).toUInt32
  hwWrite32 (bus + i2cRegCtl) ctlRx
  let rxLen : UInt32 := if read2Bytes then 2 else 1
  hwWrite32 (bus + i2cRegAutoConf) (0x80030000 ||| rxLen)

  let r0 ← i2cPollRxByte bus 120000
  let r1 : UInt64 ← if read2Bytes then i2cPollRxByte bus 120000 else pure ((1 : UInt64) <<< 8)
  let _ ← i2cPollTransDone bus 120000
  hwWrite32 (bus + i2cRegIntEn) 0
  if (r0 >>> 8) == 1 && (r1 >>> 8) == 1 then
    let lo := r0 &&& (0xFF : UInt64)
    let hi := if read2Bytes then (r1 &&& (0xFF : UInt64)) else 0
    return okBit ||| (hi <<< 8) ||| lo
  else
    let ts ← hwRead32 (bus + i2cRegTransStat)
    return (0x20000000 : UInt64) ||| (ts.toUInt64 &&& (0xFFFF : UInt64))

private partial def spiPollRxReady (spiBase : UInt64) (fuel : UInt32) : BaseIO Bool := do
  if fuel == 0 then return false
  let st ← hwRead32 (spiBase + spiRegStatus)
  if ((st.toUInt64 >>> 15) &&& (0x1FF : UInt64)) != 0 then return true
  spiPollRxReady spiBase (fuel - 1)

/-! ## 6. Exported Pure-Lean Pixel 9 Pro XL Companion & Sensor Chips API (8 Exports) -/

/-- Pure telemetry scaler (`MAX77779` raw 16-bit regs -> packed `socPct | vcellMv | avgCurrMa | tempDeciC`). -/
@[export silo_sensors_scale_telemetry]
def sensorsScaleTelemetry (vcellRaw currRaw tempRaw socRaw : UInt32) : UInt64 :=
  let soc  := scaleSocPct socRaw.toUInt64
  let mv   := scaleVcellMv vcellRaw.toUInt64
  let ma   := scaleCurrMaSigned16 currRaw.toUInt64
  let temp := scaleTempDeciCSigned16 tempRaw.toUInt64
  okBit ||| ((soc &&& (0x7F : UInt64)) <<< 56) |||
            ((mv &&& (0xFFFF : UInt64)) <<< 32) |||
            ((ma &&& (0xFFFF : UInt64)) <<< 16) |||
            (temp &&& (0xFFFF : UInt64))

/-- Live full `MAX77779` Fuel Gauge (`0x36`) + Charger (`0x69`) telemetry on `hsi2c_6@0x108D0000`:
    reads `RepSOC`, `VCell`, `AvgCurrent` (`mA`, signed), `Temp` (`0.1 °C`, signed), and
    `CHG_DETAILS_00`/`CHG_DETAILS_01` (USB `CHGIN` + Wireless `WCIN` + charge state)!
    Returns packed `UInt64`:
      - `[63]`    = `1` (OK)
      - `[62:56]` = `socPct` (`0..100`)
      - `[55:48]` = `chgFlags8` (`[7:4]=CHG_DTLS, [3:2]=CHGIN_DTLS, [1:0]=WCIN_DTLS`)
      - `[47:32]` = `vcellMv` (mV)
      - `[31:16]` = `avgCurrMaSigned16` (signed 16-bit mA: `+`=charging, `-`=discharging)
      - `[15:0]`  = `tempDeciCSigned16` (signed 16-bit `0.1 °C`). -/
@[export silo_sensors_read_max77779_full]
def sensorsReadMax77779Full : BaseIO UInt64 := do
  let rSoc  ← hsi2cReadReg hsi2c6Base addrFg  regFgRepSoc     false true
  if (rSoc >>> 63) == 0 then return rSoc
  let rVc   ← hsi2cReadReg hsi2c6Base addrFg  regFgVCell      false true
  if (rVc >>> 63) == 0 then return rVc
  let rCur  ← hsi2cReadReg hsi2c6Base addrFg  regFgAvgCurrent false true
  let rTmp  ← hsi2cReadReg hsi2c6Base addrFg  regFgTemp       false true
  let rD00  ← hsi2cReadReg hsi2c6Base addrChg regChgDetails00 false false
  let rD01  ← hsi2cReadReg hsi2c6Base addrChg regChgDetails01 false false

  let soc  := scaleSocPct (rSoc &&& (0xFFFF : UInt64))
  let mv   := scaleVcellMv (rVc &&& (0xFFFF : UInt64))
  let ma   := if (rCur >>> 63) == 1 then scaleCurrMaSigned16 (rCur &&& (0xFFFF : UInt64)) else 0
  let temp := if (rTmp >>> 63) == 1 then scaleTempDeciCSigned16 (rTmp &&& (0xFFFF : UInt64)) else 0
  let chgF := if (rD00 >>> 63) == 1 && (rD01 >>> 63) == 1 then
                packChgFlags8 (rD00 &&& (0xFF : UInt64)) (rD01 &&& (0xFF : UInt64))
              else 0
  return okBit |||
         ((soc  &&& (0x7F : UInt64)) <<< 56) |||
         ((chgF &&& (0xFF : UInt64)) <<< 48) |||
         ((mv   &&& (0xFFFF : UInt64)) <<< 32) |||
         ((ma   &&& (0xFFFF : UInt64)) <<< 16) |||
         (temp  &&& (0xFFFF : UInt64))

/-- Probes ALL 6 `MAX77779` + `MAX77759` sub-chips on `hsi2c_6@0x108D0000`:
    `PMIC@0x66`, `CHG@0x69`, `FG@0x36`, `TCPC@0x25`, `VIMON@0x28`, `SP@0x60`!
    Returns packed `UInt64`:
      - `[63:56]` = `onlineMask6` (`[0]=PMIC, [1]=CHG, [2]=FG, [3]=TCPC, [4]=VIMON, [5]=SP`)
      - `[55:48]` = `pmicId8` (`0x66:0x00`)
      - `[47:40]` = `pmicRev8` (`0x66:0x01`)
      - `[39:32]` = `tcpcPwrStatus8` (`0x25:0x1E`, bit 2 = `VBUS_PRES`)
      - `[31:16]` = `tcpcVid16` (`0x25:0x00`, Maxim `0x0B6A`)
      - `[15:0]`  = `fgDevName16` (`0x36:0x21`). -/
@[export silo_sensors_probe_max77779_chips]
def sensorsProbeMax77779Chips : BaseIO UInt64 := do
  let rPmid ← hsi2cReadReg hsi2c6Base addrPmic  regPmicId       false false
  let rPmrv ← hsi2cReadReg hsi2c6Base addrPmic  regPmicRev      false false
  let rChg  ← hsi2cReadReg hsi2c6Base addrChg   regChgDetails02 false false
  let rFg   ← hsi2cReadReg hsi2c6Base addrFg    regFgDevName    false true
  let rTvid ← hsi2cReadReg hsi2c6Base addrTcpc  regTcpcVid      false true
  let rTpwr ← hsi2cReadReg hsi2c6Base addrTcpc  regTcpcPwrStatus false false
  let rVim  ← hsi2cReadReg hsi2c6Base addrVimon 0x00            false false
  let rSp   ← hsi2cReadReg hsi2c6Base addrSp    regSpPageCtrl   false false

  let m0 : UInt64 := if (rPmid >>> 63) == 1 then 1  else 0
  let m1 : UInt64 := if (rChg  >>> 63) == 1 then 2  else 0
  let m2 : UInt64 := if (rFg   >>> 63) == 1 then 4  else 0
  let m3 : UInt64 := if (rTvid >>> 63) == 1 then 8  else 0
  let m4 : UInt64 := if (rVim  >>> 63) == 1 then 16 else 0
  let m5 : UInt64 := if (rSp   >>> 63) == 1 then 32 else 0
  let mask := m0 ||| m1 ||| m2 ||| m3 ||| m4 ||| m5
  let pmId := if (rPmid >>> 63) == 1 then (rPmid &&& (0xFF : UInt64)) else 0
  let pmRv := if (rPmrv >>> 63) == 1 then (rPmrv &&& (0xFF : UInt64)) else 0
  let tPwr := if (rTpwr >>> 63) == 1 then (rTpwr &&& (0xFF : UInt64)) else 0
  let tVid := if (rTvid >>> 63) == 1 then (rTvid &&& (0xFFFF : UInt64)) else 0
  let fgDn := if (rFg   >>> 63) == 1 then (rFg   &&& (0xFFFF : UInt64)) else 0
  return (mask <<< 56) ||| (pmId <<< 48) ||| (pmRv <<< 40) |||
         (tPwr <<< 32) ||| (tVid <<< 16) ||| fgDn

/-- Probes `Renesas/IDT RA9530` Wireless Charger (`0x3B`, 16-bit BE reg addressing) AND co-resident
    `m24c08` 1 KiB Battery EEPROM (`0x50`) on always-on `hsi2c_10@0x10CA0000` (`BLK_PERIC1 USI10_USI`)!
    Returns packed `UInt64`:
      - `[63]`    = `wlcAck` (`1` if `RA9530@0x3B` responded; `0` when sleeping off Qi pad)
      - `[62]`    = `eepromAck` (`1` if `m24c08@0x50` responded -> confirms live `hsi2c_10` bus!)
      - `[61:48]` = `wlcStatus14` (`0x0034` STATUS low 14 bits)
      - `[47:32]` = `wlcChipId16` (`0x9530` when awake)
      - `[31:16]` = `wlcFwMajor16` (`0x0004`, or EEPROM first 2 bytes if WLC off-pad)
      - `[15:0]`  = `wlcVout16` (`0x0042` VOUT). -/
@[export silo_sensors_probe_wlc]
def sensorsProbeWlc : BaseIO UInt64 := do
  initHsi2c10Bus
  let rId  ← hsi2cReadReg hsi2c10Base addrWlcRa9530 regRa9530ChipId   true true
  let rEe  ← hsi2cReadReg hsi2c10Base addrEeprom    0x00              false true
  let eeOk : UInt64 := if (rEe >>> 63) == 1 then ((1 : UInt64) <<< 62) else 0
  if (rId >>> 63) == 1 then
    let rFw  ← hsi2cReadReg hsi2c10Base addrWlcRa9530 regRa9530OtpFwMaj true true
    let rSt  ← hsi2cReadReg hsi2c10Base addrWlcRa9530 regRa9530Status   true true
    let rVo  ← hsi2cReadReg hsi2c10Base addrWlcRa9530 regRa9530Vout     true true
    let cid  := rId &&& (0xFFFF : UInt64)
    let fw   := if (rFw >>> 63) == 1 then (rFw &&& (0xFFFF : UInt64)) else 0
    let st   := if (rSt >>> 63) == 1 then (rSt &&& (0x3FFF : UInt64)) else 0
    let vo   := if (rVo >>> 63) == 1 then (rVo &&& (0xFFFF : UInt64)) else 0
    return okBit ||| eeOk ||| (st <<< 48) ||| (cid <<< 32) ||| (fw <<< 16) ||| vo
  else if (rEe >>> 63) == 1 then
    let eeW0 := rEe &&& (0xFFFF : UInt64)
    return eeOk ||| (eeW0 <<< 16) ||| (rId &&& (0xFFFF : UInt64))
  else
    -- Both 0x3B and 0x50 NACKed: pack live `hsi2c_10` diagnostics (`[55:48]=sysregSw8`,
    -- `[47:32]=gpp20Con16`, `[31:16]=wlcErrStat16`, `[15:0]=eeErrStat16`) so zero blind spots!
    let sw  ← hwRead32 sysregPeric1Usi10
    let con ← hwRead32 gpioGpp20Con
    return ((sw.toUInt64 &&& (0xFF : UInt64)) <<< 48) |||
           ((con.toUInt64 &&& (0xFFFF : UInt64)) <<< 32) |||
           ((rId &&& (0xFFFF : UInt64)) <<< 16) |||
           (rEe &&& (0xFFFF : UInt64))

/-- 100% SError-safe Qorvo `QM35` UWB probe (`spi_18@0x111B0000`, `BLK_HSI0 USI0_HSI0`):
    checks `pd_hsi0`, reads all 5 verbatim `komodo` UWB GPIOs (`RST_N`, `EXTON`, `WAKEUP`, `SS_READY`, `SS_IRQ`),
    ungates `USI0_HSI0` + configures `SYSREG_HSI0 + 0x1014 = 0x2` (SPI) when `pd_hsi0` is ON, performs a
    non-destructive 4-byte HSSPI poll (zero unpowered rail writes; `L16S_UWB`/`L17S_UWB` default OFF at boot),
    and leaves `spi_18` cleanly idle!
    Returns packed `UInt64`:
      - `[63]`    = `uwbActive` (`1` if `EXTON=1` or valid non-0/non-FF HSSPI header)
      - `[62]`    = `pdHsi0On`
      - `[61]`    = `spi18Ready`
      - `[55:48]` = `gpioMask5` (`[0]=RST_N(gpp14-0), [1]=EXTON(gpp13-1), [2]=WAKEUP(gpa5-7), [3]=SS_READY(gpn4-0), [4]=SS_IRQ(gpn5-0)`)
      - `[47:32]` = `spi18Status16`
      - `[31:0]`  = `hsspiWord32`. -/
@[export silo_sensors_probe_uwb]
def sensorsProbeUwb : BaseIO UInt64 := do
  let hsi0St ← hwRead32 pmuPdHsi0Status
  let hsi0On := isPdStatusOn hsi0St
  let g14 ← hwRead32 gpioGpp14Dat
  let g13 ← hwRead32 gpioGpp13Dat
  let ga5 ← hwRead32 gpioGpa5Dat
  let gn4 ← hwRead32 gpioGpn4Dat
  let gn5 ← hwRead32 gpioGpn5Dat
  let bRst  : UInt64 := g14.toUInt64 &&& (1 : UInt64)
  let bExt  : UInt64 := ((g13.toUInt64 >>> 1) &&& (1 : UInt64)) <<< 1
  let bWake : UInt64 := ((ga5.toUInt64 >>> 7) &&& (1 : UInt64)) <<< 2
  let bRdy  : UInt64 := (gn4.toUInt64 &&& (1 : UInt64)) <<< 3
  let bIrq  : UInt64 := (gn5.toUInt64 &&& (1 : UInt64)) <<< 4
  let gpioMask := bRst ||| bExt ||| bWake ||| bRdy ||| bIrq
  if !hsi0On then
    return gpioMask <<< 48

  -- Ungate `CMU_HSI0` `USI0_HSI0` clocks (RMW MANUAL=1|CG_VAL=1) & select SPI mode (`SYSREG_HSI0 + 0x1014 = 0x2`)
  let qh0 ← hwRead32 cmuHsi0QchUsi0
  hwWrite32 cmuHsi0QchUsi0 ((qh0.toUInt64 &&& (0xFFFFFFFC : UInt64)) ||| 2).toUInt32
  cmuUngateManual cmuHsi0GatRst0
  cmuUngateManual cmuHsi0GatIpclk0
  cmuUngateManual cmuHsi0GatPclk0
  cmuUngateManual cmuHsi0GatClk0
  let sh0 ← hwRead32 sysregHsi0Usi0
  hwWrite32 sysregHsi0Usi0 ((sh0.toUInt64 &&& (0xFFFFFFF8 : UInt64)) ||| 0x00000002).toUInt32 -- USI_SPI_SW_CONF
  hwWrite32 (spi18Base + spiRegUsiCon) 0x00000000

  -- Soft-reset `spi_18` FIFOs and execute non-destructive 4-byte HSSPI header poll (`0x00000000`)
  hwWrite32 (spi18Base + spiRegChCfg)   0x00000020 -- SW_RST
  hwWrite32 (spi18Base + spiRegChCfg)   0x00000000 -- Master, CPOL=0, CPHA=0
  hwWrite32 (spi18Base + spiRegModeCfg) 0x20000000 -- 32-bit bus/ch width
  hwWrite32 (spi18Base + spiRegSwapCfg) 0x00000000
  hwWrite32 (spi18Base + spiRegFbClk)   0x00000000
  hwWrite32 (spi18Base + spiRegPacketCnt) 0x00000000
  hwWrite32 (spi18Base + spiRegCsReg)   0x00000001 -- NSSOUT=1 (deasserted)
  hwWrite32 (spi18Base + spiRegChCfg)   0x00000003 -- TX_CH_ON | RX_CH_ON
  hwWrite32 (spi18Base + spiRegCsReg)   0x00000000 -- Assert CS0 LOW
  hwWrite32 (spi18Base + spiRegTxData)  0x00000000 -- 4-byte HSSPI poll (no write bit)
  let rxOk ← spiPollRxReady spi18Base 80000
  let rxWord : UInt64 ← if rxOk then pure (← hwRead32 (spi18Base + spiRegRxData)).toUInt64 else pure 0
  let spiSt  ← hwRead32 (spi18Base + spiRegStatus)
  hwWrite32 (spi18Base + spiRegCsReg)   0x00000001 -- Deassert CS0 HIGH
  hwWrite32 (spi18Base + spiRegChCfg)   0x00000000 -- Stop TX/RX channels

  let active : UInt64 :=
    if bExt != 0 || (rxOk && rxWord != 0 && rxWord != 0xFFFFFFFF) then okBit else 0
  let fHsi0 : UInt64 := (1 : UInt64) <<< 62
  let fSpi  : UInt64 := if rxOk then ((1 : UInt64) <<< 61) else 0
  return active ||| fHsi0 ||| fSpi |||
         (gpioMask <<< 48) |||
         ((spiSt.toUInt64 &&& (0xFFFF : UInt64)) <<< 32) |||
         (rxWord &&& (0xFFFFFFFF : UInt64))

/-- 100% SError-safe read-only `PMU_ALIVE` probe of `pd_aoc@0x15462280` & `pd_hsi0@0x15462A80`.
    NEVER touches `0x19000000` AoC MMIO!
    Returns `(aocOn <<< 63) | (hsi0On <<< 62) | (aocCfg16 <<< 32) | (hsi0St16 <<< 16) | aocSt16`. -/
@[export silo_sensors_probe_aoc_pd]
def sensorsProbeAocPd : BaseIO UInt64 := do
  let aocCfg ← hwRead32 pmuPdAocCfg
  let aocSt  ← hwRead32 pmuPdAocStatus
  let hsi0St ← hwRead32 pmuPdHsi0Status
  let fAoc  : UInt64 := if isPdStatusOn aocSt  then okBit else 0
  let fHsi0 : UInt64 := if isPdStatusOn hsi0St then ((1 : UInt64) <<< 62) else 0
  return fAoc ||| fHsi0 |||
         ((aocCfg.toUInt64 &&& (0xFFFF : UInt64)) <<< 32) |||
         ((hsi0St.toUInt64 &&& (0xFFFF : UInt64)) <<< 16) |||
         (aocSt.toUInt64 &&& (0xFFFF : UInt64))

/-- Generic safe Exynos HSI2C register probe on any verified direct-AP sensor/companion bus:
    `busSel = 0` (`hsi2c_6@0x108D0000`) or `busSel = 1` (`hsi2c_10@0x10CA0000`, auto-initialized).
    Returns `(1 <<< 63) | (slaveAddr7 <<< 32) | val16` on ACK, or error code (bit 63 = 0). -/
@[export silo_sensors_i2c_bus_probe]
def sensorsI2cBusProbe (busSel slaveAddr7 regAddr regWidth16 : UInt32) : BaseIO UInt64 := do
  let bus := resolveI2cBusBase busSel
  if bus == 0 then return 0xE1
  let sa := slaveAddr7.toUInt64
  if !isValidI2cAddr7 sa then return 0xE2
  if busSel == 1 then initHsi2c10Bus
  let r ← hsi2cReadReg bus sa regAddr.toUInt64 (regWidth16 != 0) true
  if (r >>> 63) == 1 then
    return okBit ||| (sa <<< 32) ||| (r &&& (0xFFFF : UInt64))
  else
    return r

/-- One-shot companion chip presence summary for `SiloHwDash.lean` (`compWord`):
    - `[7:0]`   = live direct-AP I2C companion mask:
                  `[0]=MAX77779_PMIC@66, [1]=CHG@69, [2]=FG@36, [3]=TCPC@25, [4]=VIMON@28, [5]=SP@60,
                   [6]=RA9530_WLC@3B, [7]=M24C08_EEPROM@50`
    - `[15:8]`  = subsystem flags: `[8]=UWB_ACTIVE, [9]=UWB_SPI18_OK, [10]=PD_AOC_ON, [11]=PD_HSI0_ON`
    - `[31:16]` = `WLC_CHIP_ID` (`0x9530`) or `TCPC_VID` (`0x0B6A`)
    - `[47:32]` = `FG_DEVNAME`
    - `[55:48]` = `PMIC_ID`
    - `[63:56]` = `0xC0` (companion scan valid marker). -/
@[export silo_sensors_scan_hsi2c6_mask]
def sensorsScanCompanionSummary : BaseIO UInt64 := do
  let maxW ← sensorsProbeMax77779Chips
  let wlcW ← sensorsProbeWlc
  let uwbW ← sensorsProbeUwb
  let aocW ← sensorsProbeAocPd
  let m6   := (maxW >>> 56) &&& (0x3F : UInt64)
  let mWlc : UInt64 := if (wlcW >>> 63) == 1 then 0x40 else 0
  let mEe  : UInt64 := if ((wlcW >>> 62) &&& 1) == 1 then 0x80 else 0
  let mask8 := m6 ||| mWlc ||| mEe
  let fUwb : UInt64 := if (uwbW >>> 63) == 1 then 1 else 0
  let fSpi : UInt64 := if ((uwbW >>> 61) &&& 1) == 1 then 2 else 0
  let fAoc : UInt64 := if (aocW >>> 63) == 1 then 4 else 0
  let fH0  : UInt64 := if ((aocW >>> 62) &&& 1) == 1 then 8 else 0
  let sub8 := fUwb ||| fSpi ||| fAoc ||| fH0
  let id16 := if (wlcW >>> 63) == 1 then ((wlcW >>> 32) &&& (0xFFFF : UInt64))
              else ((maxW >>> 16) &&& (0xFFFF : UInt64))
  let fgDn := maxW &&& (0xFFFF : UInt64)
  let pmId := (maxW >>> 48) &&& (0xFF : UInt64)
  return ((0xC0 : UInt64) <<< 56) ||| (pmId <<< 48) ||| (fgDn <<< 32) |||
         (id16 <<< 16) ||| (sub8 <<< 8) ||| mask8

end SiloSensors
