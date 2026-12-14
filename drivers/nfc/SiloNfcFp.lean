/-! # SiloNfcFp — Pure-Lean 4 `ST21NFC` NFC (NCI 2.0) + `ST54L` eSE + Qualcomm `QFS4008` Ultrasonic FP Probe

Bare-metal ARM64 EL2 hardware driver and safe probe suite for Google Pixel 9 Pro XL (`komodo`,
Tensor G4 / `zumapro`), verified verbatim against AOSP `android-gs-caimito-6.1-android16`:
  - `kernel/devices/google/caimito/dts/zuma-caimito-nfc.dtsi`
  - `kernel/devices/google/caimito/dts/zuma-caimito-ese.dtsi`
  - `kernel/devices/google/zuma/dts/zuma-board-ultrasonic-udfps.dtsi`
  - `kernel/devices/google/zumapro/dts/{zumapro-usi.dtsi,zumapro-pinctrl.dtsi}`
  - `kernel/google-modules/soc/gs/drivers/pinctrl/gs/pinctrl-gs.c`
  - `kernel/google-modules/soc/gs/drivers/soc/google/cal-if/zuma/cmucal-sfr.c`
  - `kernel/google-modules/nfc/{st21nfc.c,ese/st54spi.c}`
  - `kernel/google-modules/fingerprint/qcom/qfs4008/qbt_handler.c`

Hardware map (100% always-on domains — zero SError risk):
  1. **`ST21NFC` (`ST54L` NFC Controller)**:
     - Bus: `hsi2c_9@0x10C90000` (`BLK_PERIC1 USI9_USI`, shared with `CS40L26A` haptics `0x43`),
       7-bit I2C addr **`0x08`** (`st21nfc@8`), `gpp19-4/5` (`GPIO_PERIC1@0x10C40000`).
     - GPIOs: `reset = gph1-6` (`GPIO_HSI1@0x12040020`), `pidle = gph1-3` (`0x12040020`),
       `irq = gpa7-5` (`GPIO_ALIVE@0x154D00C0`).
     - External clock pad: `PMU_ALIVE + 0x3E84 = 0x15463E84` (`EXYNOS_EXTPAD_CONTROL_EN_MASK = 1<<16`).
     - Wake: verbatim `st21nfc.c:596-608` double LOW pulse (`20ms L -> 10ms H -> 20ms L -> H`),
       then NCI 2.0 `CORE_RESET_NTF (60 00)` / `CORE_RESET_CMD (20 00 01 01)` /
       `CORE_INIT_CMD (20 01 02 00 00)` with `0x7E` idle-byte stripping.
  2. **`ST54L` eSE (100% Read-Only Safe Probe — Never Disturbs Active eSIM Profiles)**:
     - Bus: `spi_15@0x10CE0000` (`BLK_PERIC1 USI15_USI`, `SYSREG_PERIC1+0x18`, `CMU_PERIC1`
       `MUX=0x670, GAT_IPCLK=0x2060, GAT_PCLK=0x2064, QCH=0x304C`), `gpp22-0..3` (`0x10C40080`).
     - GPIOs: `ese_chip_enable = gpa0-1` (`0x154D0000`), `esereset = gph1-5` (`0x12040020`).
  3. **Ultrasonic Fingerprint (`Qualcomm 3D Sonic Gen 2` / `qfs4008` / `qcom,qbt-handler`)**:
     - Trusty/TEE owns the 40 MHz secure SPI bus; AP sees `qcom,ipc-gpio = gpa7-6` (`qcomfp_intr1`,
       `GPIO_ALIVE@0x154D00C0`, bit 6) with always-on `S2MPG15` `s_ldo22_reg` (`1.85 V`).

Freestanding ARM64 EL2 invariants:
  - 0 new C externs (`el2_hw_read32`, `el2_hw_write32`, `el2_delay_ms` only), 0 `lean.h` changes.
  - Zero heap allocations, zero `Nat`/`Int`/`String` symbols, all constants `abbrev`-inlined.
-/

namespace SiloNfcFp

/-! ## 1. Narrow Manifest-Checked MMIO Boundary (0 New C Externs) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

@[extern "el2_delay_ms"]
opaque delayMs (ms : UInt64) : BaseIO Unit

/-! ## 2. Verified Tensor G4 (`zumapro` / `komodo`) Physical Addresses & Constants (All `abbrev`) -/

-- Always-on PMU_ALIVE NFC external clock pad (`zuma-caimito-nfc.dtsi:44`, `st21nfc.c:41`)
abbrev pmuNfcClkPadAddr     : UInt64 := 0x15463E84
abbrev pmuExtpadCtrlEnMask  : UInt64 := 0x00010000 -- BIT(16) EXYNOS_EXTPAD_CONTROL_EN_MASK

-- `pinctrl_0@0x154D0000` (`GPIO_ALIVE`, `pinctrl-gs.c:422,428`)
abbrev gpioGpa0Con          : UInt64 := 0x154D0000 -- gpa0-1 = ese_chip_enable-gpio
abbrev gpioGpa0Dat          : UInt64 := 0x154D0004
abbrev gpioGpa7Con          : UInt64 := 0x154D00C0 -- gpa7-5 = NFC_IRQ, gpa7-6 = FP_IPC_IRQ
abbrev gpioGpa7Dat          : UInt64 := 0x154D00C4
abbrev gpioGpa7Pud          : UInt64 := 0x154D00C8

-- `pinctrl_8@0x12040000` (`GPIO_HSI1`, `pinctrl-gs.c:491`)
abbrev gpioGph1Con          : UInt64 := 0x12040020 -- gph1-3 = NFC_PIDLE, gph1-5 = ESE_RST, gph1-6 = NFC_RST
abbrev gpioGph1Dat          : UInt64 := 0x12040024
abbrev gpioGph1Pud          : UInt64 := 0x12040028

-- `pinctrl_12@0x10C40000` (`GPIO_PERIC1`, `pinctrl-gs.c:534,538`)
abbrev gpioGpp19Con         : UInt64 := 0x10C40000 -- gpp19-4/5 = hsi2c9_bus (SCL/SDA, func 2)
abbrev gpioGpp19Pud         : UInt64 := 0x10C40008
abbrev gpioGpp22Con         : UInt64 := 0x10C40080 -- gpp22-0..3 = spi15_bus/cs (ST54L eSE)
abbrev gpioGpp22Dat         : UInt64 := 0x10C40084

-- `CMU_PERIC1@0x10C00000` clocks for `USI9_USI` (`hsi2c_9`) & `USI15_USI` (`spi_15`, `cmucal-sfr.c`)
abbrev cmuPeric1MuxUsi9     : UInt64 := 0x10C00690
abbrev cmuPeric1DivUsi9     : UInt64 := 0x10C01824
abbrev cmuPeric1GatUsi9Ip   : UInt64 := 0x10C02070
abbrev cmuPeric1GatUsi9Pclk : UInt64 := 0x10C02074
abbrev cmuPeric1GatUsi9Rst  : UInt64 := 0x10C020A0
abbrev cmuPeric1QchUsi9     : UInt64 := 0x10C03054

abbrev cmuPeric1MuxUsi15    : UInt64 := 0x10C00670
abbrev cmuPeric1DivUsi15    : UInt64 := 0x10C0181C
abbrev cmuPeric1GatUsi15Ip  : UInt64 := 0x10C02060
abbrev cmuPeric1GatUsi15Pclk: UInt64 := 0x10C02064
abbrev cmuPeric1GatUsi15Rst : UInt64 := 0x10C02024
abbrev cmuPeric1QchUsi15    : UInt64 := 0x10C0304C

-- `sysreg_peric1@0x10C21000` (`zumapro-usi.dtsi:77,230,707`)
abbrev sysregPeric1Usi9     : UInt64 := 0x10C21004 -- 0x4 = I2C (hsi2c_9)
abbrev sysregPeric1Usi15    : UInt64 := 0x10C21018 -- 0x2 = SPI (spi_15)

-- Peripheral MMIO bases (`BLK_PERIC1`, always-on)
abbrev hsi2c9Base           : UInt64 := 0x10C90000 -- ST21NFC @ 0x08 (shared with CS40L26A @ 0x43)
abbrev spi15Base            : UInt64 := 0x10CE0000 -- ST54L eSE SPI (read-only status in safe probe)

-- Exynos HSI2C v2 / USI register offsets (`drivers/i2c/busses/i2c-exynos5.c`)
abbrev regI2cCtl            : UInt64 := 0x00
abbrev regI2cFifoCtl        : UInt64 := 0x04
abbrev regI2cTrailingCtl    : UInt64 := 0x08
abbrev regI2cIntEn          : UInt64 := 0x20
abbrev regI2cIntStat        : UInt64 := 0x24
abbrev regI2cFifoStat       : UInt64 := 0x30
abbrev regI2cTxData         : UInt64 := 0x34
abbrev regI2cRxData         : UInt64 := 0x38
abbrev regI2cConf           : UInt64 := 0x40
abbrev regI2cAutoConf       : UInt64 := 0x44
abbrev regI2cTimeout        : UInt64 := 0x48
abbrev regI2cTransStat      : UInt64 := 0x50
abbrev regI2cTimingFs1      : UInt64 := 0x60
abbrev regI2cTimingFs2      : UInt64 := 0x64
abbrev regI2cTimingFs3      : UInt64 := 0x68
abbrev regI2cAddr           : UInt64 := 0x70
abbrev regUsiCon            : UInt64 := 0xC4

-- Exynos SPI register offsets (`spi_15@0x10CE0000`)
abbrev regSpiChCfg          : UInt64 := 0x00

-- ST21NFC / NCI 2.0 constants (`zuma-caimito-nfc.dtsi:35`, `st21nfc.c:37`, NFC Forum NCI 2.0)
abbrev st21nfcI2cAddr       : UInt64 := 0x08
abbrev nfcIdleByte          : UInt64 := 0x7E
abbrev nciMtCmdCore         : UInt64 := 0x20 -- MT=1 (CMD), PBF=0, GID=0 (CORE)
abbrev nciMtRspCore         : UInt64 := 0x40 -- MT=2 (RSP), PBF=0, GID=0 (CORE)
abbrev nciMtNtfCore         : UInt64 := 0x60 -- MT=3 (NTF), PBF=0, GID=0 (CORE)
abbrev nciMtCmdRf           : UInt64 := 0x21 -- MT=1 (CMD), PBF=0, GID=1 (RF)
abbrev nciMtRspRf           : UInt64 := 0x41 -- MT=2 (RSP), PBF=0, GID=1 (RF)
abbrev nciMtNtfRf           : UInt64 := 0x61 -- MT=3 (NTF), PBF=0, GID=1 (RF)
abbrev nciOidCoreReset      : UInt64 := 0x00
abbrev nciOidCoreInit       : UInt64 := 0x01
abbrev nciOidRfDiscover     : UInt64 := 0x03
abbrev nciOidRfIntfActivated : UInt64 := 0x05
abbrev nciRfTechNfcAPassivePoll : UInt64 := 0x00
abbrev nciRfDiscoverFreqEvery   : UInt64 := 0x01
abbrev nciResetConfig       : UInt64 := 0x01 -- Reset Configuration
abbrev nciStatusOk          : UInt64 := 0x00
abbrev nciVer20             : UInt64 := 0x20
abbrev stMfgId              : UInt64 := 0x06 -- NFC Forum assigned ID for STMicroelectronics

-- Pin bit indices
abbrev pinEseChipEn         : UInt64 := 1 -- gpa0-1
abbrev pinNfcIrq            : UInt64 := 5 -- gpa7-5
abbrev pinFpIpc             : UInt64 := 6 -- gpa7-6
abbrev pinNfcPidle          : UInt64 := 3 -- gph1-3
abbrev pinEseReset          : UInt64 := 5 -- gph1-5
abbrev pinNfcReset          : UInt64 := 6 -- gph1-6

abbrev okBit63              : UInt64 := (1 : UInt64) <<< 63

/-! ## 3. Pure Spec Functions (Shared Between Runtime & Kernel `decide` Proofs) -/

/-- Encodes a 7-bit I2C address into Exynos HSI2C `I2C_ADDR` (`SLV_ADDR_MAS[16:10]`). -/
@[inline]
def hsi2cSlaveAddrReg (addr7 : UInt64) : UInt64 :=
  (addr7 &&& 0x7F) <<< 10

/-- Packs the 4-byte `NCI CORE_RESET_CMD` (`20 00 01 01`) into a 32-bit BE word. -/
@[inline]
def nciCoreResetCmdWord : UInt64 :=
  (nciMtCmdCore <<< 24) ||| (nciOidCoreReset <<< 16) ||| ((1 : UInt64) <<< 8) ||| nciResetConfig

/-- Packs the 5-byte NCI 2.0 `CORE_INIT_CMD` (`20 01 02 00 00`) into a 40-bit BE word. -/
@[inline]
def nciCoreInit20CmdWord : UInt64 :=
  (nciMtCmdCore <<< 32) ||| (nciOidCoreInit <<< 24) ||| ((2 : UInt64) <<< 16)

/-- Packs the 6-byte NCI 2.0 `RF_DISCOVER_CMD` (`21 03 03 01 00 01`, NFC-A Passive Poll)
    into a 48-bit BE word. -/
@[inline]
def nciRfDiscoverCmdWord : UInt64 :=
  (nciMtCmdRf <<< 40) ||| (nciOidRfDiscover <<< 32) |||
  ((3 : UInt64) <<< 24) ||| ((1 : UInt64) <<< 16) |||
  (nciRfTechNfcAPassivePoll <<< 8) ||| nciRfDiscoverFreqEvery

/-- Classifies a 3-byte NCI RF header `(h0, h1, plen)`:
    - `1` = `RF_DISCOVER_RSP`       (`41 03`, `plen >= 1`)
    - `2` = `RF_INTF_ACTIVATED_NTF` (`61 05`, `plen >= 7`)
    - `0` = other / invalid (`plen > 255`) -/
def classifyNciRfHdr (h0 h1 plen : UInt64) : UInt64 :=
  if plen > 255 then 0
  else if h0 == nciMtRspRf && h1 == nciOidRfDiscover && plen >= 1 then 1
  else if h0 == nciMtNtfRf && h1 == nciOidRfIntfActivated && plen >= 7 then 2
  else 0

/-- Packs `silo_nfc_rf_poll_tag_uid` return word:
    `(ok <<< 63) | ((tech & 0x7F) <<< 56) | ((uidLen & 0xFF) <<< 48) | (uid48)`.
    `uid48` stores up to the first 6 NFC-A UID bytes in big-endian wire order (`uid[0]` highest). -/
def packRfActivatedResult (ok tech uidLen uid48 : UInt64) : UInt64 :=
  ((ok &&& 1) <<< 63) |||
  ((tech &&& 0x7F) <<< 56) |||
  ((uidLen &&& 0xFF) <<< 48) |||
  (uid48 &&& 0x0000FFFFFFFFFFFF)

/-- Counts leading `0x7E` (`IDLE_CHARACTER`) bytes in a 3-byte ST21NFC I2C header read. -/
def countIdlePrefix3 (b0 b1 b2 : UInt64) : UInt64 :=
  if b0 != nfcIdleByte then 0
  else if b1 != nfcIdleByte then 1
  else if b2 != nfcIdleByte then 2
  else 3

/-- Classifies a 3-byte NCI header `(h0, h1, plen)`:
    - `1` = `CORE_RESET_NTF` (`60 00`, `plen >= 2`)
    - `2` = `CORE_RESET_RSP` (`40 00`, `plen >= 1`)
    - `3` = `CORE_INIT_RSP`  (`40 01`, `plen >= 1`)
    - `0` = other / invalid (`plen > 64`) -/
def classifyNciHdr (h0 h1 plen : UInt64) : UInt64 :=
  if plen > 64 then 0
  else if h0 == nciMtNtfCore && h1 == nciOidCoreReset && plen >= 2 then 1
  else if h0 == nciMtRspCore && h1 == nciOidCoreReset && plen >= 1 then 2
  else if h0 == nciMtRspCore && h1 == nciOidCoreInit && plen >= 1 then 3
  else 0

/-- Parses an NCI 2.0 `CORE_RESET_NTF` payload (`p0..p8`, length `plen`) into:
    `(1 << 63) | (nciVer8 << 48) | (mfgId8 << 40) | (fwVer32 << 8) | (plen & 0xFF)`.
    Per NCI 2.0 Table 9: `p2 = nciVer`, `p3 = mfgId`, `p4 = mfgInfoLen`, `p5..p8 = 4B FW version`. -/
def parseCoreResetNtf (plen p2 p3 p4 p5 p6 p7 p8 : UInt64) : UInt64 :=
  if plen < 2 then 0
  else
    let ver8 := if plen >= 3 then (p2 &&& 0xFF) else 0x10
    let mfg8 := if plen >= 4 then (p3 &&& 0xFF) else 0
    let fw32 :=
      if plen >= 9 && p4 >= 4 then
        ((p5 &&& 0xFF) <<< 24) ||| ((p6 &&& 0xFF) <<< 16) |||
        ((p7 &&& 0xFF) <<< 8)  |||  (p8 &&& 0xFF)
      else if plen >= 7 && p4 >= 2 then
        ((p5 &&& 0xFF) <<< 8) ||| (p6 &&& 0xFF)
      else 0
    okBit63 ||| (ver8 <<< 48) ||| (mfg8 <<< 40) ||| (fw32 <<< 8) ||| (plen &&& 0xFF)

/-- Packs the exact `silo_nfc_probe_nci()` return word:
    - `[63]`    = `nciOk` (`1` iff valid NCI response or reset notification received)
    - `[62]`    = `rstRspOk` (`CORE_RESET_RSP` STATUS_OK)
    - `[61]`    = `initRspOk` (`CORE_INIT_RSP` STATUS_OK)
    - `[60]`    = `rstNtfOk` (`CORE_RESET_NTF` received)
    - `[55:48]` = `nciVer8` (`0x20` = NCI 2.0)
    - `[47:40]` = `mfgId8` (`0x06` = STMicroelectronics)
    - `[39:8]`  = `fwVer32` (4-byte ST21NFC/ST54L firmware version or NCI features)
    - `[7:0]`   = `irqState8` (`[0]=NFC_IRQ gpa7-5, [1]=PIDLE gph1-3, [2]=RST gph1-6, [3]=CLKPAD`) -/
def packNfcProbeResult (nciOk rstRspOk initRspOk rstNtfOk nciVer8 mfgId8 fwVer32 irqState8 : UInt64) : UInt64 :=
  ((nciOk &&& 1) <<< 63) |||
  ((rstRspOk &&& 1) <<< 62) |||
  ((initRspOk &&& 1) <<< 61) |||
  ((rstNtfOk &&& 1) <<< 60) |||
  ((nciVer8 &&& 0xFF) <<< 48) |||
  ((mfgId8 &&& 0xFF) <<< 40) |||
  ((fwVer32 &&& 0xFFFFFFFF) <<< 8) |||
  (irqState8 &&& 0xFF)

/-- Computes the 4-bit CON register shift (`pin * 4`) and 2-bit PUD register shift (`pin * 2`). -/
@[inline]
def gpioConShift (pin : UInt64) : UInt64 := (pin &&& 7) <<< 2

@[inline]
def gpioPudShift (pin : UInt64) : UInt64 := (pin &&& 7) <<< 1

/-! ## 4. GPIO, Clock & Proven `hsi2c_9@0x10C90000` Helpers -/

private def setGpioFunc (conAddr pin func4 : UInt64) : BaseIO Unit := do
  let sh := gpioConShift pin
  let v ← hwRead32 conAddr
  let cleared := v.toUInt64 &&& ((0xFFFFFFFF : UInt64) ^^^ ((0xF : UInt64) <<< sh))
  hwWrite32 conAddr (cleared ||| ((func4 &&& 0xF) <<< sh)).toUInt32

private def setGpioOutVal (conAddr datAddr pin level : UInt64) : BaseIO Unit := do
  let d ← hwRead32 datAddr
  let mask := (1 : UInt64) <<< (pin &&& 7)
  let d' := if level != 0 then d.toUInt64 ||| mask else d.toUInt64 &&& (0xFFFFFFFF ^^^ mask)
  hwWrite32 datAddr d'.toUInt32
  setGpioFunc conAddr pin 1 -- OUTPUT

private def readGpioBit (datAddr pin : UInt64) : BaseIO UInt64 := do
  let d ← hwRead32 datAddr
  return (d.toUInt64 >>> (pin &&& 7)) &&& 1

private partial def pollBusyClear (addr : UInt64) (fuel : UInt64) : BaseIO Unit := do
  if fuel == 0 then return ()
  let v ← hwRead32 addr
  if (v.toUInt64 &&& 0x10000) == 0 then return ()
  pollBusyClear addr (fuel - 1)

/-- Enables `CMU_PERIC1` `USI9_USI` clocks (`OSCCLK 24.576 MHz`), `USI9_SW_CONF=I2C`, `gpp19-4/5`,
    and initializes `hsi2c_9@0x10C90000` (identical live-verified setup as `SiloHaptics.lean`). -/
private def initHsi2c9ForNfc : BaseIO Unit := do
  -- 1. CMU_PERIC1 USI9_USI clocks (always-on OSCCLK_PERIC1 24.576 MHz)
  let q0 ← hwRead32 cmuPeric1QchUsi9
  hwWrite32 cmuPeric1QchUsi9 ((q0.toUInt64 &&& 0xFFFFFFFE) ||| 2).toUInt32
  let m0 ← hwRead32 cmuPeric1MuxUsi9
  hwWrite32 cmuPeric1MuxUsi9 (m0.toUInt64 &&& 0xFFFFFFEF).toUInt32
  pollBusyClear cmuPeric1MuxUsi9 4096
  let d0 ← hwRead32 cmuPeric1DivUsi9
  hwWrite32 cmuPeric1DivUsi9 (d0.toUInt64 &&& 0xFFFFFFF0).toUInt32
  pollBusyClear cmuPeric1DivUsi9 4096
  let g1 ← hwRead32 cmuPeric1GatUsi9Ip
  hwWrite32 cmuPeric1GatUsi9Ip ((g1.toUInt64 &&& 0xEFFFFFFF) ||| 0x00300000).toUInt32
  let g2 ← hwRead32 cmuPeric1GatUsi9Pclk
  hwWrite32 cmuPeric1GatUsi9Pclk ((g2.toUInt64 &&& 0xEFFFFFFF) ||| 0x00300000).toUInt32
  let g3 ← hwRead32 cmuPeric1GatUsi9Rst
  hwWrite32 cmuPeric1GatUsi9Rst ((g3.toUInt64 &&& 0xEFFFFFFF) ||| 0x00300000).toUInt32
  -- 2. SYSREG_PERIC1 USI9 -> I2C (0x4) & gpp19-4/5 FUNC_2, PULL_NONE
  hwWrite32 sysregPeric1Usi9 4
  setGpioFunc gpioGpp19Con 4 2
  setGpioFunc gpioGpp19Con 5 2
  let pud ← hwRead32 gpioGpp19Pud
  hwWrite32 gpioGpp19Pud (pud.toUInt64 &&& 0xFFFFF0FF).toUInt32
  -- 3. Release USI_RESET & configure Exynos HSI2C controller (~100 kHz Fast/Std compatible)
  hwWrite32 (hsi2c9Base + regUsiCon) 0
  let ctl0 ← hwRead32 (hsi2c9Base + regI2cCtl)
  hwWrite32 (hsi2c9Base + regI2cCtl) (ctl0.toUInt64 ||| 0x80000000).toUInt32
  hwWrite32 (hsi2c9Base + regI2cCtl) (ctl0.toUInt64 &&& 0x7FFFFFFF).toUInt32
  let fs3 ← hwRead32 (hsi2c9Base + regI2cTimingFs3)
  hwWrite32 (hsi2c9Base + regI2cTimingFs3) ((fs3.toUInt64 &&& 0xFF00FFFF) ||| 0x00030000).toUInt32
  let fs2 ← hwRead32 (hsi2c9Base + regI2cTimingFs2)
  hwWrite32 (hsi2c9Base + regI2cTimingFs2) ((fs2.toUInt64 &&& 0xFFFFFF00) ||| 0x000000E0).toUInt32
  let fs1 ← hwRead32 (hsi2c9Base + regI2cTimingFs1)
  hwWrite32 (hsi2c9Base + regI2cTimingFs1) ((fs1.toUInt64 &&& 0xFF00FFFF) ||| 0x00F00000).toUInt32
  hwWrite32 (hsi2c9Base + regI2cTrailingCtl) 0x00FFFFFF
  let tmo ← hwRead32 (hsi2c9Base + regI2cTimeout)
  hwWrite32 (hsi2c9Base + regI2cTimeout) (tmo.toUInt64 &&& 0x7FFFFFFF).toUInt32
  hwWrite32 (hsi2c9Base + regI2cCtl) 0x00000009
  let conf0 ← hwRead32 (hsi2c9Base + regI2cConf)
  hwWrite32 (hsi2c9Base + regI2cConf) (conf0.toUInt64 ||| 0x80000000).toUInt32

private partial def drainRxFifo (fuel : UInt64) : BaseIO Unit := do
  if fuel == 0 then return ()
  let fs ← hwRead32 (hsi2c9Base + regI2cFifoStat)
  if (fs.toUInt64 &&& ((1 : UInt64) <<< 24)) == 0 then
    let _ ← hwRead32 (hsi2c9Base + regI2cRxData)
    drainRxFifo (fuel - 1)

private partial def pollTransDone (fuel : UInt64) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let st ← hwRead32 (hsi2c9Base + regI2cIntStat)
  let s64 := st.toUInt64
  if (s64 &&& 0x0F80) != 0 then
    hwWrite32 (hsi2c9Base + regI2cIntStat) st
    return s64
  pollTransDone (fuel - 1)

private partial def pollRxByte (fuel : UInt64) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let fs ← hwRead32 (hsi2c9Base + regI2cFifoStat)
  if (fs.toUInt64 &&& ((1 : UInt64) <<< 24)) == 0 then
    let b ← hwRead32 (hsi2c9Base + regI2cRxData)
    return 0x100 ||| (b.toUInt64 &&& 0xFF)
  pollRxByte (fuel - 1)

/-- Raw I2C master write of `nBytes` (`3..6`) NCI command bytes to `ST21NFC @ 0x08` with STOP.
    Returns `1` on ACK+TRANS_DONE, `0` on NACK/timeout. -/
private def st21i2cWriteN (b0 b1 b2 b3 b4 b5 nBytes : UInt64) : BaseIO UInt64 := do
  let st0 ← hwRead32 (hsi2c9Base + regI2cIntStat)
  hwWrite32 (hsi2c9Base + regI2cIntStat) st0
  drainRxFifo 64
  hwWrite32 (hsi2c9Base + regI2cAddr) (hsi2cSlaveAddrReg st21nfcI2cAddr).toUInt32
  hwWrite32 (hsi2c9Base + regI2cFifoCtl) 0x00010013
  let ctl0 ← hwRead32 (hsi2c9Base + regI2cCtl)
  hwWrite32 (hsi2c9Base + regI2cCtl) ((ctl0.toUInt64 &&& 0xFFFFFF3F) ||| 0x00000089).toUInt32
  let conf0 ← hwRead32 (hsi2c9Base + regI2cConf)
  hwWrite32 (hsi2c9Base + regI2cConf) (conf0.toUInt64 ||| 0x80000000).toUInt32
  hwWrite32 (hsi2c9Base + regI2cIntEn) 0x0FC3
  hwWrite32 (hsi2c9Base + regI2cAutoConf) (0x80020000 ||| (nBytes &&& 0xFF)).toUInt32
  if nBytes >= 1 then hwWrite32 (hsi2c9Base + regI2cTxData) (b0 &&& 0xFF).toUInt32
  if nBytes >= 2 then hwWrite32 (hsi2c9Base + regI2cTxData) (b1 &&& 0xFF).toUInt32
  if nBytes >= 3 then hwWrite32 (hsi2c9Base + regI2cTxData) (b2 &&& 0xFF).toUInt32
  if nBytes >= 4 then hwWrite32 (hsi2c9Base + regI2cTxData) (b3 &&& 0xFF).toUInt32
  if nBytes >= 5 then hwWrite32 (hsi2c9Base + regI2cTxData) (b4 &&& 0xFF).toUInt32
  if nBytes >= 6 then hwWrite32 (hsi2c9Base + regI2cTxData) (b5 &&& 0xFF).toUInt32
  let stTx ← pollTransDone 250000
  hwWrite32 (hsi2c9Base + regI2cIntEn) 0
  if (stTx &&& 0x0080) != 0 && (stTx &&& 0x0F00) == 0 then return 1 else return 0

private def st21i2cWrite (b0 b1 b2 b3 b4 nBytes : UInt64) : BaseIO UInt64 :=
  st21i2cWriteN b0 b1 b2 b3 b4 0 nBytes

/-- Starts an Exynos HSI2C raw master read of `nBytes` (`1..64`) from `ST21NFC @ 0x08` with STOP. -/
private def st21i2cStartRead (nBytes : UInt64) : BaseIO Unit := do
  let st0 ← hwRead32 (hsi2c9Base + regI2cIntStat)
  hwWrite32 (hsi2c9Base + regI2cIntStat) st0
  drainRxFifo 64
  hwWrite32 (hsi2c9Base + regI2cAddr) (hsi2cSlaveAddrReg st21nfcI2cAddr).toUInt32
  hwWrite32 (hsi2c9Base + regI2cFifoCtl) 0x00010013
  let ctl0 ← hwRead32 (hsi2c9Base + regI2cCtl)
  hwWrite32 (hsi2c9Base + regI2cCtl) ((ctl0.toUInt64 &&& 0xFFFFFF3F) ||| 0x00000049).toUInt32
  let conf0 ← hwRead32 (hsi2c9Base + regI2cConf)
  hwWrite32 (hsi2c9Base + regI2cConf) (conf0.toUInt64 ||| 0x80000000).toUInt32
  hwWrite32 (hsi2c9Base + regI2cIntEn) 0x0FC3
  hwWrite32 (hsi2c9Base + regI2cAutoConf) (0x80030000 ||| (nBytes &&& 0xFF)).toUInt32

private def st21i2cFinishRead : BaseIO Unit := do
  let _ ← pollTransDone 250000
  hwWrite32 (hsi2c9Base + regI2cIntEn) 0

/-- Reads `plen` payload bytes from active RX transfer, packing bytes `0..7` into `p0_7` (LE)
    and byte `8` into `b8` (`(b8 << 56)` returned separately via two scalar passes).
    Here we pack `(p0..p7)` in `accLo` and capture `p8` in `p8Val` using a clean tail loop. -/
private partial def readPayloadLoop (idx plen p0 p1 p2 p3 p4 p5 p6 p7 p8 : UInt64) : BaseIO UInt64 := do
  if idx >= plen then
    st21i2cFinishRead
    -- Return packed: caller knows packet class; pack key fields directly
    -- Encoding: (p0<<56)|(p1<<48)|(p2<<40)|(p3<<32)|(p5<<24)|(p6<<16)|(p7<<8)|p8
    -- Note: p4 (mfgInfoLen) checked inline: if plen >= 9 we assume mfgInfoLen >= 4 when p4 >= 4
    let okLen : UInt64 := if p4 >= 4 || plen < 9 then 1 else 0
    return (okLen <<< 63) |||
           ((p0 &&& 0x7F) <<< 56) |||
           ((p2 &&& 0xFF) <<< 48) |||
           ((p3 &&& 0xFF) <<< 40) |||
           ((p5 &&& 0xFF) <<< 32) |||
           ((p6 &&& 0xFF) <<< 24) |||
           ((p7 &&& 0xFF) <<< 16) |||
           ((p8 &&& 0xFF) <<< 8)  |||
           (p1 &&& 0xFF)
  let rb ← pollRxByte 250000
  if (rb >>> 8) == 0 then
    st21i2cFinishRead
    return 0
  let v := rb &&& 0xFF
  let p0' := if idx == 0 then v else p0
  let p1' := if idx == 1 then v else p1
  let p2' := if idx == 2 then v else p2
  let p3' := if idx == 3 then v else p3
  let p4' := if idx == 4 then v else p4
  let p5' := if idx == 5 then v else p5
  let p6' := if idx == 6 then v else p6
  let p7' := if idx == 7 then v else p7
  let p8' := if idx == 8 then v else p8
  readPayloadLoop (idx + 1) plen p0' p1' p2' p3' p4' p5' p6' p7' p8'

/-- Reads a 3-byte NCI packet header from `ST21NFC @ 0x08` with `0x7E` idle stripping.
    Returns `(1 << 63) | (h0 << 16) | (h1 << 8) | h2` on success, or `0` on timeout / all-idle. -/
private def readNciHdr3 : BaseIO UInt64 := do
  st21i2cStartRead 3
  let r0 ← pollRxByte 250000
  let r1 ← pollRxByte 250000
  let r2 ← pollRxByte 250000
  st21i2cFinishRead
  if (r0 >>> 8) == 0 || (r1 >>> 8) == 0 || (r2 >>> 8) == 0 then return 0
  let b0 := r0 &&& 0xFF
  let b1 := r1 &&& 0xFF
  let b2 := r2 &&& 0xFF
  let idle := countIdlePrefix3 b0 b1 b2
  if idle == 3 then return 0
  let mut h0 := b0
  let mut h1 := b1
  let mut h2 := b2
  if idle == 1 then
    st21i2cStartRead 1
    let x0 ← pollRxByte 250000
    st21i2cFinishRead
    if (x0 >>> 8) == 0 then return 0
    h0 := b1; h1 := b2; h2 := x0 &&& 0xFF
  else if idle == 2 then
    st21i2cStartRead 2
    let x0 ← pollRxByte 250000
    let x1 ← pollRxByte 250000
    st21i2cFinishRead
    if (x0 >>> 8) == 0 || (x1 >>> 8) == 0 then return 0
    h0 := b2; h1 := x0 &&& 0xFF; h2 := x1 &&& 0xFF
  return okBit63 ||| (h0 <<< 16) ||| (h1 <<< 8) ||| h2

/-- Reads and discards `plen` payload bytes from an already-started I2C RX transfer. -/
private partial def discardNciPayloadLoop (idx plen : UInt64) : BaseIO Unit := do
  if idx >= plen then
    st21i2cFinishRead
    return ()
  let rb ← pollRxByte 250000
  if (rb >>> 8) == 0 then
    st21i2cFinishRead
    return ()
  discardNciPayloadLoop (idx + 1) plen

/-- Reads an `RF_INTF_ACTIVATED_NTF` (`61 05`) payload of `plen` bytes and extracts NFC-A UID
    (up to 6 bytes from `p[10..]`, using `p[3]=tech`, `p[6]=techLen`, `p[9]=uidLen`).
    Returns `(1 << 63) | ((tech & 0x7F) << 56) | ((uidLen & 0xFF) << 48) | uid48`, or `0`. -/
private partial def readRfActivatedLoop
    (idx plen tech techLen uidLen uidAcc : UInt64) : BaseIO UInt64 := do
  if idx >= plen then
    st21i2cFinishRead
    if tech == nciRfTechNfcAPassivePoll then
      let copyLen := if uidLen > 6 then 6 else uidLen
      if plen >= 10 && techLen >= 3 && uidLen > 0 &&
         plen >= 10 + copyLen && techLen >= 3 + copyLen then
        return packRfActivatedResult 1 tech uidLen uidAcc
      else
        return 0
    else
      return packRfActivatedResult 1 tech 0 0
  let rb ← pollRxByte 250000
  if (rb >>> 8) == 0 then
    st21i2cFinishRead
    return 0
  let v := rb &&& 0xFF
  let tech'    := if idx == 3 then v else tech
  let techLen' := if idx == 6 then v else techLen
  let uidLen'  := if idx == 9 then v else uidLen
  let copyLen  := if uidLen' > 6 then 6 else uidLen'
  let uidAcc'  :=
    if tech' == nciRfTechNfcAPassivePoll && techLen' >= 3 && idx >= 10 && idx < 10 + copyLen then
      (uidAcc <<< 8) ||| v
    else
      uidAcc
  readRfActivatedLoop (idx + 1) plen tech' techLen' uidLen' uidAcc'

/-- Reads one raw NCI packet from `ST21NFC @ 0x08` with `st21nfc.c:457-471` `0x7E` idle stripping.
    Returns packed:
    - `[63]`    = `1` iff valid NCI packet read
    - `[62:60]` = class (`1=CORE_RESET_NTF`, `2=CORE_RESET_RSP`, `3=CORE_INIT_RSP`)
    - `[55:48]` = `nciVer8` (for `CORE_RESET_NTF` / NCI 1.0 `CORE_RESET_RSP`)
    - `[47:40]` = `mfgId8` (for `CORE_RESET_NTF`)
    - `[39:8]`  = `fwVer32` (for `CORE_RESET_NTF`) or `features32` (`p1..p4` for `CORE_INIT_RSP`)
    - `[7:0]`   = `statusOrLen` (`p0` status for RSP, `plen` for NTF) -/
private def readOneNciPacket : BaseIO UInt64 := do
  let hdr ← readNciHdr3
  if (hdr >>> 63) == 0 then return 0
  let h0 := (hdr >>> 16) &&& 0xFF
  let h1 := (hdr >>> 8)  &&& 0xFF
  let h2 := hdr &&& 0xFF
  let cls := classifyNciHdr h0 h1 h2
  if cls == 0 then return 0
  -- Phase 2: Read `h2` payload bytes
  st21i2cStartRead h2
  let pay ← readPayloadLoop 0 h2 0 0 0 0 0 0 0 0 0
  if pay == 0 then return 0
  let p0 := (pay >>> 56) &&& 0x7F
  let p1 := pay &&& 0xFF
  let p2 := (pay >>> 48) &&& 0xFF
  let p3 := (pay >>> 40) &&& 0xFF
  let p5 := (pay >>> 32) &&& 0xFF
  let p6 := (pay >>> 24) &&& 0xFF
  let p7 := (pay >>> 16) &&& 0xFF
  let p8 := (pay >>> 8)  &&& 0xFF
  let okMfg := (pay >>> 63) &&& 1
  if cls == 1 then
    -- CORE_RESET_NTF (60 00)
    let p4Sim : UInt64 := if okMfg != 0 && h2 >= 9 then 4 else if h2 >= 7 then 2 else 0
    let parsed := parseCoreResetNtf h2 p2 p3 p4Sim p5 p6 p7 p8
    return parsed ||| ((1 : UInt64) <<< 60)
  else if cls == 2 then
    -- CORE_RESET_RSP (40 00)
    let ver8 := if h2 >= 3 then p1 else 0
    return okBit63 ||| ((2 : UInt64) <<< 60) ||| (ver8 <<< 48) ||| (p0 &&& 0xFF)
  else
    -- CORE_INIT_RSP (40 01): p0=status, p1..p3=features
    let feat := (p1 <<< 24) ||| (p2 <<< 16) ||| (p3 <<< 8) ||| p5
    return okBit63 ||| ((3 : UInt64) <<< 60) ||| (feat <<< 8) ||| (p0 &&& 0xFF)

private partial def waitNfcIrqHigh (stepsLeft : UInt64) : BaseIO UInt64 := do
  let irq ← readGpioBit gpioGpa7Dat pinNfcIrq
  if irq != 0 then return 1
  if stepsLeft == 0 then return 0
  delayMs 2
  waitNfcIrqHigh (stepsLeft - 1)

/-! ## 5. Public Exported C API (6 Exports — 0 New C Externs, 0 Heap Allocs) -/

/-- 100% read-only boot-safe probe of `ST21NFC` GPIOs, external clock pad (`PMU_ALIVE+0x3E84`),
    and `USI9` mode (`SYSREG_PERIC1+0x04`). Never toggles any pin or writes any register.
    Returns `(1 << 63) | ((clkPad & 0xFFFF0001) << 16) | ((usi9Sw & 0xF) << 8) | pinBits`. -/
@[export silo_nfc_probe_safe]
def nfcProbeSafe : BaseIO UInt64 := do
  let irq   ← readGpioBit gpioGpa7Dat pinNfcIrq
  let pidle ← readGpioBit gpioGph1Dat pinNfcPidle
  let rst   ← readGpioBit gpioGph1Dat pinNfcReset
  let clk   ← hwRead32 pmuNfcClkPadAddr
  let usi9  ← hwRead32 sysregPeric1Usi9
  let clkEn : UInt64 := if (clk.toUInt64 &&& pmuExtpadCtrlEnMask) != 0 then 1 else 0
  let pins  : UInt64 := irq ||| (pidle <<< 1) ||| (rst <<< 2) ||| (clkEn <<< 3)
  return okBit63 |||
         (((clk.toUInt64 >>> 16) &&& 0xFFFF) <<< 32) |||
         ((clk.toUInt64 &&& 0xFFFF) <<< 16) |||
         ((usi9.toUInt64 &&& 0xF) <<< 8) |||
         pins

/-- Active `ST21NFC` (`ST54L`) NCI 2.0 probe over `hsi2c_9@0x10C90000` (I2C addr `0x08`):
    1. Safely reads `PMU_ALIVE+0x3E84` (never issues a raw EL2 write to TZPC-guarded `PMU_ALIVE`) and initializes `hsi2c_9`.
    2. Pulses `NFC_RESET_N` (`gph1-6`) with verbatim `st21nfc.c:596-608` double LOW pulse
       (`20ms L -> 10ms H -> 20ms L -> H`) to exit Quick Boot mode.
    3. Reads boot `CORE_RESET_NTF (60 00)`, sends `CORE_RESET_CMD (20 00 01 01)` -> reads
       `CORE_RESET_RSP (40 00)` + follow-up `CORE_RESET_NTF`, sends `CORE_INIT_CMD (20 01 02 00 00)`
       -> reads `CORE_INIT_RSP (40 01)`.
    Returns `(nciOk << 63) | (rstRspOk << 62) | (initRspOk << 61) | (rstNtfOk << 60) |
             (nciVer8 << 48) | (mfgId8 << 40) | (fwVer32 << 8) | irqState8`. -/
@[export silo_nfc_probe_nci]
def nfcProbeNci : BaseIO UInt64 := do
  -- 1. Read ST21NFC external clock pad (PMU_ALIVE + 0x3E84 is TZPC write-guarded at EL3;
  --    NEVER issue a raw EL2 hwWrite32 here or subsequent SMC_CMD_PRIV_REG calls in Wi-Fi/Camera hang!).
  --    ST21NFC responds to NCI 2.0 over hsi2c_9 cleanly without touching PMU_ALIVE.
  let _ ← hwRead32 pmuNfcClkPadAddr
  setGpioFunc gpioGpa7Con pinNfcIrq 0   -- NFC_IRQ input
  setGpioFunc gpioGph1Con pinNfcPidle 0 -- NFC_PIDLE input
  initHsi2c9ForNfc

  -- 2. Verbatim st21nfc.c:596-608 double LOW pulse on NFC_RESET_N (gph1-6) to exit Quick Boot
  setGpioOutVal gpioGph1Con gpioGph1Dat pinNfcReset 0
  delayMs 20
  setGpioOutVal gpioGph1Con gpioGph1Dat pinNfcReset 1
  delayMs 10
  setGpioOutVal gpioGph1Con gpioGph1Dat pinNfcReset 0
  delayMs 20
  setGpioOutVal gpioGph1Con gpioGph1Dat pinNfcReset 1

  let mut rstNtfOk  : UInt64 := 0
  let mut rstRspOk  : UInt64 := 0
  let mut initRspOk : UInt64 := 0
  let mut nciVer8   : UInt64 := 0
  let mut mfgId8    : UInt64 := 0
  let mut fwVer32   : UInt64 := 0

  -- 3. Wait for boot CORE_RESET_NTF (up to 40 ms)
  let _ ← waitNfcIrqHigh 20
  let bootPkt ← readOneNciPacket
  if (bootPkt >>> 63) != 0 && ((bootPkt >>> 60) &&& 7) == 1 then
    rstNtfOk := 1
    nciVer8  := (bootPkt >>> 48) &&& 0xFF
    mfgId8   := (bootPkt >>> 40) &&& 0xFF
    fwVer32  := (bootPkt >>> 8)  &&& 0xFFFFFFFF

  -- 4. Send NCI CORE_RESET_CMD (20 00 01 01)
  let txRst ← st21i2cWrite nciMtCmdCore nciOidCoreReset 1 nciResetConfig 0 4
  if txRst != 0 then
    let _ ← waitNfcIrqHigh 15
    let p1 ← readOneNciPacket
    if (p1 >>> 63) != 0 then
      let c1 := (p1 >>> 60) &&& 7
      if c1 == 2 && (p1 &&& 0xFF) == nciStatusOk then
        rstRspOk := 1
        let v1 := (p1 >>> 48) &&& 0xFF
        if v1 != 0 && nciVer8 == 0 then nciVer8 := v1
      else if c1 == 1 then
        rstNtfOk := 1
        nciVer8  := (p1 >>> 48) &&& 0xFF
        mfgId8   := (p1 >>> 40) &&& 0xFF
        fwVer32  := (p1 >>> 8)  &&& 0xFFFFFFFF
    -- NCI 2.0 follows CORE_RESET_RSP with CORE_RESET_NTF
    if rstNtfOk == 0 then
      let _ ← waitNfcIrqHigh 15
      let p2 ← readOneNciPacket
      if (p2 >>> 63) != 0 && ((p2 >>> 60) &&& 7) == 1 then
        rstNtfOk := 1
        nciVer8  := (p2 >>> 48) &&& 0xFF
        mfgId8   := (p2 >>> 40) &&& 0xFF
        fwVer32  := (p2 >>> 8)  &&& 0xFFFFFFFF

  -- 5. Send NCI 2.0 CORE_INIT_CMD (20 01 02 00 00) (or NCI 1.0 20 01 00 if nciVer8 == 0x10)
  let txInit ←
    if nciVer8 == 0x10 then
      st21i2cWrite nciMtCmdCore nciOidCoreInit 0 0 0 3
    else
      st21i2cWrite nciMtCmdCore nciOidCoreInit 2 0 0 5
  if txInit != 0 then
    let _ ← waitNfcIrqHigh 15
    let p3 ← readOneNciPacket
    if (p3 >>> 63) != 0 && ((p3 >>> 60) &&& 7) == 3 && (p3 &&& 0xFF) == nciStatusOk then
      initRspOk := 1
      if fwVer32 == 0 then
        fwVer32 := (p3 >>> 8) &&& 0xFFFFFFFF

  -- 6. Snapshot live IRQ/PIDLE/RST/CLK_PAD pins & pack result
  let irq   ← readGpioBit gpioGpa7Dat pinNfcIrq
  let pidle ← readGpioBit gpioGph1Dat pinNfcPidle
  let rst   ← readGpioBit gpioGph1Dat pinNfcReset
  let clk   ← hwRead32 pmuNfcClkPadAddr
  let clkEn : UInt64 := if (clk.toUInt64 &&& pmuExtpadCtrlEnMask) != 0 then 1 else 0
  let irqState8 : UInt64 := irq ||| (pidle <<< 1) ||| (rst <<< 2) ||| (clkEn <<< 3)
  let nciOk : UInt64 := if rstRspOk != 0 || initRspOk != 0 || rstNtfOk != 0 then 1 else 0
  return packNfcProbeResult nciOk rstRspOk initRspOk rstNtfOk nciVer8 mfgId8 fwVer32 irqState8

/-- 100% read-only `ST54L` eSE probe (never toggles `ese_chip_enable` or `esereset`, so active
    eSIM profiles on `ST54L` are NEVER disturbed!).
    Reads `gpa0-1` (`ese_chip_enable`), `gph1-5` (`esereset`), `gpp22-0..3` (`spi15_bus`/`cs`),
    `SYSREG_PERIC1+0x18` (`USI15_SW_CONF`), `CMU_PERIC1` `USI15` gates/QCH, and `spi_15@0x10CE0000`
    `CH_CFG` (strictly guarded by `USI15` clock gate status). -/
@[export silo_ese_probe_safe]
def eseProbeSafe : BaseIO UInt64 := do
  let eseEn   ← readGpioBit gpioGpa0Dat pinEseChipEn
  let eseRst  ← readGpioBit gpioGph1Dat pinEseReset
  let gpp22C  ← hwRead32 gpioGpp22Con
  let gpp22D  ← hwRead32 gpioGpp22Dat
  let usi15Sw ← hwRead32 sysregPeric1Usi15
  let gatIp   ← hwRead32 cmuPeric1GatUsi15Ip
  let gatPclk ← hwRead32 cmuPeric1GatUsi15Pclk
  let qch15   ← hwRead32 cmuPeric1QchUsi15
  let clkBit : UInt64 := (1 : UInt64) <<< 21
  let spiClkOn : UInt64 :=
    if (gatIp.toUInt64 &&& clkBit) != 0 && (gatPclk.toUInt64 &&& clkBit) != 0 then 1 else 0
  let spiCfg16 : UInt64 ←
    if spiClkOn != 0 then do
      let ch ← hwRead32 (spi15Base + regSpiChCfg)
      pure (ch.toUInt64 &&& 0xFFFF)
    else
      pure (0xFFFF : UInt64)
  return okBit63 |||
         (eseEn <<< 62) |||
         (eseRst <<< 61) |||
         (spiClkOn <<< 60) |||
         ((usi15Sw.toUInt64 &&& 0xF) <<< 56) |||
         ((gpp22D.toUInt64 &&& 0xF) <<< 48) |||
         ((gpp22C.toUInt64 &&& 0xFFFF) <<< 32) |||
         (spiCfg16 <<< 16) |||
         (qch15.toUInt64 &&& 0xFFFF)

/-- 100% read-only safe probe for Pixel 9 Pro XL Ultrasonic Fingerprint (`Qualcomm 3D Sonic Gen 2` /
    `qfs4008` / `qcom,qbt-handler`, `zuma-board-ultrasonic-udfps.dtsi`).
    Reads always-on `GPIO_ALIVE` `gpa7-6` (`qcom,ipc-gpio` / `qcomfp_intr1`: `CON`, `DAT`, `PUD`).
    Note: `qfs4008` 40 MHz SPI is owned by Trusty TEE; power rail `S2MPG15` `s_ldo22_reg` (1.85 V)
    is always-on — zero unpowered rail touches!
    Returns `(1 << 63) | (0x48 << 56) | (ipcLvl << 48) | (ipcFunc4 << 44) | (ipcPud2 << 40) |
             ((gpa7Con >>> 16) << 16) | (gpa7Dat & 0xFFFF)`. -/
@[export silo_fp_probe_safe]
def fpProbeSafe : BaseIO UInt64 := do
  let con ← hwRead32 gpioGpa7Con
  let dat ← hwRead32 gpioGpa7Dat
  let pud ← hwRead32 gpioGpa7Pud
  let ipcLvl  : UInt64 := (dat.toUInt64 >>> pinFpIpc) &&& 1
  let ipcFunc : UInt64 := (con.toUInt64 >>> (gpioConShift pinFpIpc)) &&& 0xF
  let ipcPud  : UInt64 := (pud.toUInt64 >>> (gpioPudShift pinFpIpc)) &&& 0x3
  return okBit63 |||
         ((0x48 : UInt64) <<< 56) ||| -- QFS4008 Qualcomm 3D Sonic Gen 2 (TEE-owned SPI)
         (ipcLvl <<< 48) |||
         (ipcFunc <<< 44) |||
         (ipcPud <<< 40) |||
         (((con.toUInt64 >>> 16) &&& (0xFFFF : UInt64)) <<< 16) |||
         (dat.toUInt64 &&& (0xFFFF : UInt64))

private partial def pollRfDiscoverRspLoop (attempts : UInt64) : BaseIO UInt64 := do
  if attempts == 0 then return 0
  let _ ← waitNfcIrqHigh 10
  let hdr ← readNciHdr3
  if (hdr >>> 63) == 0 then
    pollRfDiscoverRspLoop (attempts - 1)
  else
    let h0 := (hdr >>> 16) &&& 0xFF
    let h1 := (hdr >>> 8)  &&& 0xFF
    let plen := hdr &&& 0xFF
    if classifyNciRfHdr h0 h1 plen == 1 then
      st21i2cStartRead plen
      let rb ← pollRxByte 250000
      if (rb >>> 8) == 0 then
        st21i2cFinishRead
        return 0
      if plen > 1 then
        discardNciPayloadLoop 1 plen
      else
        st21i2cFinishRead
      let status := rb &&& 0xFF
      return okBit63 ||| status
    else
      if plen > 0 then
        st21i2cStartRead plen
        discardNciPayloadLoop 0 plen
      pollRfDiscoverRspLoop (attempts - 1)

private partial def pollRfActivatedLoop (attempts : UInt64) : BaseIO UInt64 := do
  if attempts == 0 then return 0
  let _ ← waitNfcIrqHigh 10
  let hdr ← readNciHdr3
  if (hdr >>> 63) == 0 then
    pollRfActivatedLoop (attempts - 1)
  else
    let h0 := (hdr >>> 16) &&& 0xFF
    let h1 := (hdr >>> 8)  &&& 0xFF
    let plen := hdr &&& 0xFF
    if classifyNciRfHdr h0 h1 plen == 2 then
      st21i2cStartRead plen
      readRfActivatedLoop 0 plen 0 0 0 0
    else
      if plen > 0 then
        st21i2cStartRead plen
        discardNciPayloadLoop 0 plen
      pollRfActivatedLoop (attempts - 1)

/-- Starts NCI 2.0 RF discovery for NFC-A Passive Poll over `hsi2c_9@0x10C90000` (`ST21NFC @ 0x08`).
    Sends `RF_DISCOVER_CMD` (`21 03 03 01 00 01`) and waits for `RF_DISCOVER_RSP` (`41 03 01 00`).
    Safety: ZERO access to TZPC-guarded `PMU_ALIVE 0x15463E84`, `gpa0-1`, `gph1-5`, or `gph1-6`.
    Returns `(ok <<< 63) | (txOk <<< 62) | (rspOk <<< 61) | ((status & 0xFF) <<< 8) | irq`. -/
@[export silo_nfc_rf_discover_start]
def nfcRfDiscoverStart : BaseIO UInt64 := do
  setGpioFunc gpioGpa7Con pinNfcIrq 0 -- NFC_IRQ input (leaves gpa0-1, gph1-5, gph1-6 untouched)
  initHsi2c9ForNfc
  let txOk ← st21i2cWriteN nciMtCmdRf nciOidRfDiscover 3 1 nciRfTechNfcAPassivePoll nciRfDiscoverFreqEvery 6
  if txOk == 0 then
    let irq ← readGpioBit gpioGpa7Dat pinNfcIrq
    return irq
  let rsp ← pollRfDiscoverRspLoop 4
  let gotRsp : UInt64 := if (rsp >>> 63) != 0 then 1 else 0
  let status : UInt64 := if gotRsp != 0 then rsp &&& 0xFF else 0xFF
  let rspOk : UInt64 := if gotRsp != 0 && status == nciStatusOk then 1 else 0
  let irq ← readGpioBit gpioGpa7Dat pinNfcIrq
  return (rspOk <<< 63) ||| (txOk <<< 62) ||| (rspOk <<< 61) ||| (status <<< 8) ||| irq

/-- Polls `ST21NFC @ 0x08` (`hsi2c_9`) for NCI 2.0 `RF_INTF_ACTIVATED_NTF` (`61 05 ...`).
    Extracts NFC-A UID (up to 6 bytes, big-endian wire order) when `tech == 0x00`.
    Safety: ZERO access to TZPC-guarded `PMU_ALIVE 0x15463E84`, `gpa0-1`, `gph1-5`, or `gph1-6`.
    Returns `(ok <<< 63) | ((tech & 0x7F) <<< 56) | ((uidLen & 0xFF) <<< 48) | uid48`, or `0`. -/
@[export silo_nfc_rf_poll_tag_uid]
def nfcRfPollTagUid : BaseIO UInt64 :=
  pollRfActivatedLoop 4

/-! ## 6. Kernel-Checked `decide` Proof Bundles -/

/-- NCI 2.0 command framing (`CORE_RESET_CMD`, `CORE_INIT_CMD`), `0x7E` idle-byte prefix counter,
    header classifier, and `CORE_RESET_NTF` version/manufacturer/FW extraction. -/
theorem nfc_nci20_framing_and_parse_proofs :
    nciCoreResetCmdWord = 0x20000101 ∧
    nciCoreInit20CmdWord = 0x2001020000 ∧
    countIdlePrefix3 0x60 0x00 0x09 = 0 ∧
    countIdlePrefix3 0x7E 0x60 0x00 = 1 ∧
    countIdlePrefix3 0x7E 0x7E 0x60 = 2 ∧
    countIdlePrefix3 0x7E 0x7E 0x7E = 3 ∧
    classifyNciHdr 0x60 0x00 0x09 = 1 ∧
    classifyNciHdr 0x40 0x00 0x01 = 2 ∧
    classifyNciHdr 0x40 0x01 0x17 = 3 ∧
    classifyNciHdr 0x60 0x00 0xFF = 0 ∧
    -- NCI 2.0 CORE_RESET_NTF from ST21NFC/ST54L: ver=0x20, mfg=0x06 (ST), fw=0x01020304
    parseCoreResetNtf 9 0x20 0x06 4 0x01 0x02 0x03 0x04 =
      (okBit63 ||| ((0x20 : UInt64) <<< 48) ||| ((0x06 : UInt64) <<< 40) |||
       ((0x01020304 : UInt64) <<< 8) ||| 9) := by decide

/-- `ST21NFC` I2C slave address (`0x08 -> 0x2000`) and 4-byte alignment of all verified MMIO addresses. -/
theorem nfc_hsi2c9_addr_and_alignment_proofs :
    hsi2cSlaveAddrReg st21nfcI2cAddr = 0x00002000 ∧
    (pmuNfcClkPadAddr &&& 3) = 0 ∧
    (gpioGpa0Con &&& 3) = 0 ∧ (gpioGpa7Con &&& 3) = 0 ∧
    (gpioGph1Con &&& 3) = 0 ∧ (gpioGpp19Con &&& 3) = 0 ∧ (gpioGpp22Con &&& 3) = 0 ∧
    (cmuPeric1MuxUsi9 &&& 3) = 0 ∧ (cmuPeric1QchUsi9 &&& 3) = 0 ∧
    (cmuPeric1MuxUsi15 &&& 3) = 0 ∧ (cmuPeric1QchUsi15 &&& 3) = 0 ∧
    (sysregPeric1Usi9 &&& 3) = 0 ∧ (sysregPeric1Usi15 &&& 3) = 0 ∧
    (hsi2c9Base &&& 0xFFF) = 0 ∧ (spi15Base &&& 0xFFF) = 0 := by decide

/-- Verbatim `ST21NFC` / `ST54L` / `QFS4008` GPIO shift & non-collision proofs across shared banks. -/
theorem ese_st54l_and_fp_qbt_gpio_mask_proofs :
    -- Shared gpa7 bank: NFC_IRQ (pin 5) vs FP_IPC_IRQ (pin 6) are strictly distinct
    pinNfcIrq != pinFpIpc ∧
    gpioConShift pinNfcIrq = 20 ∧ gpioConShift pinFpIpc = 24 ∧ gpioPudShift pinFpIpc = 12 ∧
    -- Shared gph1 bank: NFC_PIDLE (3), ESE_RESET_N (5), NFC_RESET_N (6) are pairwise distinct
    pinNfcPidle != pinEseReset ∧ pinNfcPidle != pinNfcReset ∧ pinEseReset != pinNfcReset ∧
    gpioConShift pinNfcPidle = 12 ∧ gpioConShift pinEseReset = 20 ∧ gpioConShift pinNfcReset = 24 ∧
    -- gpa0-1 = ese_chip_enable
    gpioConShift pinEseChipEn = 4 := by decide

/-- Exact bitfield packing of `silo_nfc_probe_nci()` return word with zero field overlap. -/
theorem nfc_probe_result_packing_proofs :
    packNfcProbeResult 1 1 1 1 0x20 0x06 0x0201050A 0x0D =
      0xF020060201050A0D := by decide

/-- NCI 2.0 RF discovery command (`21 03 03 01 00 01`), `RF_DISCOVER_RSP` (`41 03`) /
    `RF_INTF_ACTIVATED_NTF` (`61 05`) header constants, and UID result bit layout. -/
theorem nfc_rf_discover_and_activated_proofs :
    nciRfDiscoverCmdWord = 0x210303010001 ∧
    ((nciRfDiscoverCmdWord >>> 40) &&& 0xFF) = 0x21 ∧
    ((nciRfDiscoverCmdWord >>> 32) &&& 0xFF) = 0x03 ∧
    ((nciRfDiscoverCmdWord >>> 24) &&& 0xFF) = 0x03 ∧
    ((nciRfDiscoverCmdWord >>> 16) &&& 0xFF) = 0x01 ∧
    ((nciRfDiscoverCmdWord >>> 8)  &&& 0xFF) = 0x00 ∧
    (nciRfDiscoverCmdWord &&& 0xFF) = 0x01 ∧
    nciMtRspRf = 0x41 ∧
    nciOidRfDiscover = 0x03 ∧
    nciMtNtfRf = 0x61 ∧
    nciOidRfIntfActivated = 0x05 ∧
    classifyNciRfHdr 0x41 0x03 0x01 = 1 ∧
    classifyNciRfHdr 0x61 0x05 0x0E = 2 ∧
    classifyNciRfHdr 0x61 0x05 0x06 = 0 ∧
    classifyNciRfHdr 0x60 0x00 0x09 = 0 ∧
    packRfActivatedResult 1 0x00 4 0x04A1B2C3 = 0x8004000004A1B2C3 ∧
    packRfActivatedResult 1 0x01 0 0 = 0x8100000000000000 := by decide

end SiloNfcFp
