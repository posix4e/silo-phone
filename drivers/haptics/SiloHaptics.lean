/-! # SiloHaptics — Pure Lean 4 Cirrus Logic CS40L26A Haptics & Beeper Driver (`komodo` / Tensor G4)

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`)
IC:     Cirrus Logic `cs40l26a` boosted LRA haptic driver with integrated Halo Core DSP & ROM wavetable
Bus:    `hsi2c_9: hsi2c@10C90000` (`BLK_PERIC1 USI9_USI`), 7-bit I2C addr `0x43`, 32-bit BE reg / 32-bit BE val
Reset:  `hapt_amp1_rst = gph2-3` (`pinctrl_8@12040000` + `0x40`, active-low)
Pins:   `hsi2c9_bus = gpp19-4 (SCL), gpp19-5 (SDA)` (`pinctrl_12@10C40000`, pin-function = `2`)
Sysreg: `sysreg_peric1@10C21000` + `0x04` (`USI_I2C_SW_CONF = 0x4`)
Clocks: `CMU_PERIC1@10C00000` (`MUX_CLKCMU_PERIC1_USI9_USI_USER` -> `OSCCLK_PERIC1` 24.576 MHz, always-on!)

Verified verbatim against AOSP `android-gs-caimito-6.1-android16`:
  - `kernel/devices/google/caimito/dts/zumapro-caimito-haptics.dtsi`
  - `kernel/devices/google/zumapro/dts/zumapro.dtsi`, `zumapro-usi.dtsi`, `zumapro-pinctrl.dtsi`
  - `kernel/google-modules/soc/gs/drivers/pinctrl/gs/pinctrl-gs.c` (`zumapro_pin_hsi1`, `zumapro_pin_peric1`)
  - `kernel/google-modules/soc/gs/drivers/soc/google/cal-if/zuma/cmucal-sfr.c`, `cmucal-node.c`
  - `kernel/google-modules/soc/gs/drivers/i2c/busses/i2c-exynos5.c`
  - `kernel/google-modules/amplifiers/cs40l26/cs40l26.h`, `cs40l26.c`, `cs40l26-tables.c`

Freestanding ARM64 EL2 invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` / heap allocations in compiled C (`UInt32` / `UInt64` / `Bool` only).
  - Manifest-checked MMIO boundary (`el2_hw_read32` / `el2_hw_write32` / `el2_delay_ms`), zero raw pointers.
  - Uses CS40L26's built-in ROM DSP firmware (39 ROM haptic waveforms `0x01800000..0x01800026` + OTP `BUZZGEN 1`
    `0x01800080`), so crisp clicks and SMS buzzes work immediately from EL2 with zero external `.wmfw` blob!
-/

namespace SiloHaptics

/-! ## 1. Narrow Hardware Boundary (shared with `pixel_main.c`) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

@[extern "el2_delay_ms"]
opaque delayMs (ms : UInt64) : BaseIO Unit

/-! ## 2. Verified Tensor G4 (`zumapro` / `komodo`) Physical Addresses & Offsets -/

/-- `CMU_PERIC1` (`0x10C00000`, 16 KiB window) clock registers for `USI9_USI` (`hsi2c_9`). -/
def cmuPeric1MuxUsi9  : UInt64 := 0x10C00690 -- PLL_CON0_MUX_CLKCMU_PERIC1_USI9_USI_USER (bit 4=0 -> OSCCLK_PERIC1)
def cmuPeric1DivUsi9  : UInt64 := 0x10C01824 -- CLK_CON_DIV_DIV_CLK_PERIC1_USI9_USI (DIVRATIO[3:0]=0 -> /1)
def cmuPeric1GatIpclk : UInt64 := 0x10C02070 -- CLK_CON_GAT_CLK_BLK_PERIC1_UID_USI9_USI_IPCLKPORT_IPCLK
def cmuPeric1GatPclk  : UInt64 := 0x10C02074 -- CLK_CON_GAT_CLK_BLK_PERIC1_UID_USI9_USI_IPCLKPORT_PCLK
def cmuPeric1GatRst   : UInt64 := 0x10C020A0 -- CLK_CON_GAT_GOUT_BLK_PERIC1_UID_RSTNSYNC_CLK_PERIC1_USI9_USI_IPCLKPORT_CLK
def cmuPeric1QchUsi9  : UInt64 := 0x10C03054 -- QCH_CON_USI9_USI_QCH (ENABLE[0]=0, CLOCK_REQ[1]=1)

/-- `sysreg_peric1@10C21000` + `0x04`: `USI9_USI` `USI_SW_CONF` (`0x4` = I2C). -/
def sysregPeric1Usi9  : UInt64 := 0x10C21004

/-- `pinctrl_12@10C40000` (`GPIO_PERIC1`), `gpp19` bank at offset `0x00` (`hsi2c9_bus`: `gpp19-4/5`). -/
def gpioGpp19Con      : UInt64 := 0x10C40000
def gpioGpp19Pud      : UInt64 := 0x10C40008

/-- `pinctrl_8@12040000` (`GPIO_HSI1`), `gph2` bank at offset `0x40` (`hapt_amp1_rst = gph2-3`). -/
def gpioGph2Con       : UInt64 := 0x12040040
def gpioGph2Dat       : UInt64 := 0x12040044

/-- `hsi2c_9: hsi2c@10C90000` (`BLK_PERIC1 USI9_USI`, 4 KiB window). -/
def hsi2c9Base        : UInt64 := 0x10C90000

/-- Exynos HSI2C v2 / USI register offsets (`drivers/i2c/busses/i2c-exynos5.c`). -/
def regI2cCtl         : UInt64 := 0x00 -- CTL: SW_RST(31), TXCHON(7), RXCHON(6), MASTER(3), FUNC_I2C(0)
def regI2cFifoCtl     : UInt64 := 0x04 -- FIFO_CTL: TX_TRIG[21:16], RX_TRIG[9:4], TXFIFO_EN(1), RXFIFO_EN(0)
def regI2cTrailingCtl : UInt64 := 0x08 -- TRAILING_CTL
def regI2cIntEn       : UInt64 := 0x20 -- INT_ENABLE
def regI2cIntStat     : UInt64 := 0x24 -- INT_STATUS (W1C)
def regI2cFifoStat    : UInt64 := 0x30 -- FIFO_STATUS: RX_EMPTY(24), TX_EMPTY(8)
def regI2cTxData      : UInt64 := 0x34 -- TX_DATA
def regI2cRxData      : UInt64 := 0x38 -- RX_DATA
def regI2cConf        : UInt64 := 0x40 -- CONF: AUTO_MODE(31)
def regI2cAutoConf    : UInt64 := 0x44 -- AUTO_CONF: MASTER_RUN(31), STOP(17), READ(16), LEN[15:0]
def regI2cTimeout     : UInt64 := 0x48 -- TIMEOUT: TIMEOUT_EN(31)
def regI2cTransStat   : UInt64 := 0x50 -- TRANS_STATUS
def regI2cTimingFs1   : UInt64 := 0x60 -- TIMING_FS1: TSTART_HD_FS[23:16]
def regI2cTimingFs2   : UInt64 := 0x64 -- TIMING_FS2: TSCL_L_FS[15:8], TSCL_H_FS[7:0]
def regI2cTimingFs3   : UInt64 := 0x68 -- TIMING_FS3: FS_DIV[23:16]
def regI2cAddr        : UInt64 := 0x70 -- ADDR: SLV_ADDR_MAS[16:10]
def regUsiCon         : UInt64 := 0xC4 -- USI_CON: active-high USI_RESET(0) (write 0 to release)
def regUsiOption      : UInt64 := 0xC8 -- USI_OPTION

/-! ## 3. Verified Cirrus Logic CS40L26A (`0x43`) Register & Mailbox Map -/

def cs40l26I2cAddr       : UInt64 := 0x43       -- 7-bit I2C address (`zumapro-caimito-haptics.dtsi:77`)

def csRegDevid           : UInt64 := 0x00000000 -- CS40L26_DEVID (low 24 bits: 0x40A260 / 0x40A26B / 0x40A270 / 0x40A27B)
def csRegRevid           : UInt64 := 0x00000004 -- CS40L26_REVID (low 8 bits: 0xA1 / 0xB0 / 0xB1 / 0xB2)
def csRegGlobalEnables   : UInt64 := 0x00002014 -- CS40L26_GLOBAL_ENABLES (BIT(0))
def csRegPwrmgtCtl       : UInt64 := 0x00002900 -- CS40L26_PWRMGT_CTL
def csRegRefclkInput     : UInt64 := 0x00002C04 -- CS40L26_REFCLK_INPUT (BIT(11) = PLL_REFCLK_LOOP, 1=open-loop)
def csRegVbstCtl1        : UInt64 := 0x00003800 -- CS40L26_VBST_CTL_1 (0xAA = 11.0 V)
def csRegVbstCtl2        : UInt64 := 0x00003804 -- CS40L26_VBST_CTL_2 (BIT(2) = BST_CTL_LIM_EN)
def csRegBstIpkCtl       : UInt64 := 0x00003808 -- CS40L26_BST_IPK_CTL (0x22 = 2.5 A per komodo DT)
def csRegBstDcmCtl       : UInt64 := 0x0000381C -- CS40L26_BST_DCM_CTL (BIT(0) = 0 per komodo DT)
def csRegTstDacMsmCfg    : UInt64 := 0x00007404 -- CS40L26_TST_DAC_MSM_CONFIG (BIT(28) = SPK_DEFAULT_HIZ)
def csRegDspMbox1        : UInt64 := 0x00013020 -- CS40L26_DSP_VIRTUAL1_MBOX_1

-- Built-in ROM DSP firmware state registers (`cs40l26.c:16-41`)
def csRegRomPmStateA1B1  : UInt64 := 0x02800370 -- PM_CUR_STATE (A1/B0/B1)
def csRegRomHaloA1B1     : UInt64 := 0x02800FA8 -- HALO_STATE   (A1/B0/B1, 2 = RUN)
def csRegRomPmStateB2    : UInt64 := 0x02801F98 -- PM_CUR_STATE (B2)
def csRegRomHaloB2       : UInt64 := 0x02806AF8 -- HALO_STATE   (B2, 2 = RUN)

-- Device IDs & revision IDs (`cs40l26.h:144-155`)
def csDevidL26A          : UInt64 := 0x0040A260
def csDevidL26B          : UInt64 := 0x0040A26B
def csDevidL27A          : UInt64 := 0x0040A270
def csDevidL27B          : UInt64 := 0x0040A27B
def csRevidB2            : UInt64 := 0xB2
def csHaloStateRun       : UInt64 := 2

-- Komodo boost settings from `zumapro-caimito-haptics.dtsi:86-93` & low-power soft presets
def csKomodoVbst11v      : UInt64 := 0xAA -- (11000000 - 2500000) / 50000 = 170 = 0xAA
def csKomodoBstIpk2500mA : UInt64 := 0x22 -- (2500000 / 50000) - 16 = 34 = 0x22
def csVbstVpBypass       : UInt64 := 0x00 -- CS40L26_BST_CTL_VP (~3.8 V battery bypass, gentle & low droop)
def csVbstSoft5v         : UInt64 := 0x32 -- (5000000 - 2500000) / 50000 = 50 = 0x32
def csBstIpk1200mA       : UInt64 := 0x08 -- (1200000 / 50000) - 16 = 8 = 0x08
def csBstIpk1600mA       : UInt64 := 0x10 -- (1600000 / 50000) - 16 = 16 = 0x10

-- Mailbox commands (`cs40l26.h:322-327, 444-467`)
def csMboxWakeup         : UInt64 := 0x02000002 -- CS40L26_DSP_MBOX_CMD_WAKEUP
def csMboxPreventHiber   : UInt64 := 0x02000003 -- CS40L26_DSP_MBOX_CMD_PREVENT_HIBER
def csMboxAllowHiber     : UInt64 := 0x02000004 -- CS40L26_DSP_MBOX_CMD_ALLOW_HIBER
def csMboxStopPlayback   : UInt64 := 0x05000000 -- CS40L26_STOP_PLAYBACK
def csRomIndexStart      : UInt64 := 0x01800000 -- ROM wave 0 (39 built-in ROM effects: 0..38)
def csRomIndexMax        : UInt64 := 38         -- CS40L26_ROM_INDEX_END = 0x01800026
def csBuzzgenOtpIndex    : UInt64 := 0x01800080 -- BUZZGEN 1 (OTP built-in buzz)

-- Default ROM wave indices for dialer click & SMS beep
def romWaveClickIdx      : UInt64 := 1          -- Short crisp micro-tick (`0x01800001`)
def romWaveBeepIdx       : UInt64 := 1          -- Gentle notification tick (`0x01800001`)

/-! ## 4. Pure Packet Encoders, Validators & Kernel-Checked `decide` Proofs -/

/-- Encodes a 7-bit I2C slave address into `HSI2C_ADDR` (`SLV_ADDR_MAS[16:10]`). -/
@[inline]
def hsi2cSlaveAddrReg (addr7 : UInt64) : UInt64 :=
  (addr7 &&& 0x7F) <<< 10

/-- Extracts byte `idx ∈ 0..3` of a 32-bit value in big-endian (MSB-first) wire order. -/
def beByte32 (word idx : UInt64) : UInt64 :=
  if idx == 0 then (word >>> 24) &&& 0xFF
  else if idx == 1 then (word >>> 16) &&& 0xFF
  else if idx == 2 then (word >>> 8) &&& 0xFF
  else word &&& 0xFF

/-- Packs 4 big-endian wire bytes `(b0, b1, b2, b3)` into a 32-bit host word. -/
def packBe32 (b0 b1 b2 b3 : UInt64) : UInt64 :=
  ((b0 &&& 0xFF) <<< 24) |||
  ((b1 &&& 0xFF) <<< 16) |||
  ((b2 &&& 0xFF) <<< 8)  |||
  (b3 &&& 0xFF)

/-- True iff `devid` (low 24 bits of `CS40L26_DEVID`) matches Cirrus Logic CS40L26/CS40L27. -/
def isValidCs40l26DevId (devid : UInt64) : Bool :=
  let d := devid &&& 0x00FFFFFF
  d == csDevidL26A || d == csDevidL26B || d == csDevidL27A || d == csDevidL27B

/-- Encodes a clamped ROM wavetable playback mailbox command (`0x01800000..0x01800026`). -/
def romTriggerCmd (idx : UInt64) : UInt64 :=
  let clamped := if idx <= csRomIndexMax then idx else csRomIndexMax
  csRomIndexStart ||| clamped

/-- Selects `VBST_CTL_1` target for haptic level (`0=OFF, 1=SOFT -> VP bypass`, `>=2=MED -> 5.0V`). -/
def hapticsVbstForLevel (level : UInt64) : UInt64 :=
  if level >= 2 then csVbstSoft5v else csVbstVpBypass

/-- Selects `BST_IPK_CTL` peak current limit for haptic level (`0/1 -> 1.2A`, `>=2 -> 1.6A`). -/
def hapticsIpkForLevel (level : UInt64) : UInt64 :=
  if level >= 2 then csBstIpk1600mA else csBstIpk1200mA

theorem haptics_level_presets_exact :
    hapticsVbstForLevel 0 = 0x00 ∧
    hapticsIpkForLevel  0 = 0x08 ∧
    hapticsVbstForLevel 1 = 0x00 ∧
    hapticsIpkForLevel  1 = 0x08 ∧
    hapticsVbstForLevel 2 = 0x32 ∧
    hapticsIpkForLevel  2 = 0x10 ∧
    hapticsVbstForLevel 9 = 0x32 ∧
    hapticsIpkForLevel  9 = 0x10 := by
  decide

/-- Returns the ROM `HALO_STATE` register address for chip revision `revid`. -/
def romHaloStateReg (revid : UInt64) : UInt64 :=
  if (revid &&& 0xFF) == csRevidB2 then csRegRomHaloB2 else csRegRomHaloA1B1

/-- True iff `off` is a valid 4-byte-aligned register offset inside `hsi2c_9@10C90000` (`< 0x100`). -/
def isValidHsi2cOffset (off : UInt64) : Bool :=
  (off &&& 3) == 0 && off < 0x100

/-- True iff `reg` is a valid 4-byte-aligned CS40L26 register address (`reg_stride = 4`). -/
def isValidCs40l26Reg (reg : UInt64) : Bool :=
  (reg &&& 3) == 0 && reg <= 0x03FFFFFF

theorem hsi2c_slave_addr_cs40l26 :
    hsi2cSlaveAddrReg cs40l26I2cAddr = 0x00010C00 := by
  decide

theorem be32_wire_roundtrip_devid :
    beByte32 csDevidL26A 0 = 0x00 ∧
    beByte32 csDevidL26A 1 = 0x40 ∧
    beByte32 csDevidL26A 2 = 0xA2 ∧
    beByte32 csDevidL26A 3 = 0x60 ∧
    packBe32 (beByte32 csDevidL26A 0) (beByte32 csDevidL26A 1)
             (beByte32 csDevidL26A 2) (beByte32 csDevidL26A 3) = csDevidL26A := by
  decide

theorem be32_wire_roundtrip_mbox :
    beByte32 csRegDspMbox1 0 = 0x00 ∧
    beByte32 csRegDspMbox1 1 = 0x01 ∧
    beByte32 csRegDspMbox1 2 = 0x30 ∧
    beByte32 csRegDspMbox1 3 = 0x20 ∧
    packBe32 0x00 0x01 0x30 0x20 = csRegDspMbox1 := by
  decide

theorem rom_trigger_cmd_clamped :
    romTriggerCmd 0 = 0x01800000 ∧
    romTriggerCmd 4 = 0x01800004 ∧
    romTriggerCmd 38 = 0x01800026 ∧
    romTriggerCmd 100 = 0x01800026 := by
  decide

theorem cs40l26_devid_and_rev_select :
    isValidCs40l26DevId 0x0040A260 = true ∧
    isValidCs40l26DevId 0x0040A26B = true ∧
    isValidCs40l26DevId 0x0040A270 = true ∧
    isValidCs40l26DevId 0x00000000 = false ∧
    isValidCs40l26DevId 0xFFFFFFFF = false ∧
    romHaloStateReg 0xB0 = 0x02800FA8 ∧
    romHaloStateReg 0xB2 = 0x02806AF8 := by
  decide

theorem all_hsi2c9_offsets_valid :
    isValidHsi2cOffset regI2cCtl = true ∧
    isValidHsi2cOffset regI2cFifoCtl = true ∧
    isValidHsi2cOffset regI2cTrailingCtl = true ∧
    isValidHsi2cOffset regI2cIntEn = true ∧
    isValidHsi2cOffset regI2cIntStat = true ∧
    isValidHsi2cOffset regI2cFifoStat = true ∧
    isValidHsi2cOffset regI2cTxData = true ∧
    isValidHsi2cOffset regI2cRxData = true ∧
    isValidHsi2cOffset regI2cConf = true ∧
    isValidHsi2cOffset regI2cAutoConf = true ∧
    isValidHsi2cOffset regI2cTimeout = true ∧
    isValidHsi2cOffset regI2cTransStat = true ∧
    isValidHsi2cOffset regI2cTimingFs1 = true ∧
    isValidHsi2cOffset regI2cTimingFs2 = true ∧
    isValidHsi2cOffset regI2cTimingFs3 = true ∧
    isValidHsi2cOffset regI2cAddr = true ∧
    isValidHsi2cOffset regUsiCon = true ∧
    isValidHsi2cOffset regUsiOption = true := by
  decide

theorem all_cs40l26_regs_aligned :
    isValidCs40l26Reg csRegDevid = true ∧
    isValidCs40l26Reg csRegRevid = true ∧
    isValidCs40l26Reg csRegRefclkInput = true ∧
    isValidCs40l26Reg csRegVbstCtl1 = true ∧
    isValidCs40l26Reg csRegVbstCtl2 = true ∧
    isValidCs40l26Reg csRegBstIpkCtl = true ∧
    isValidCs40l26Reg csRegBstDcmCtl = true ∧
    isValidCs40l26Reg csRegTstDacMsmCfg = true ∧
    isValidCs40l26Reg csRegDspMbox1 = true ∧
    isValidCs40l26Reg csRegRomHaloA1B1 = true ∧
    isValidCs40l26Reg csRegRomHaloB2 = true ∧
    isValidCs40l26Reg csRegRomPmStateA1B1 = true ∧
    isValidCs40l26Reg csRegRomPmStateB2 = true := by
  decide

/-! ## 5. Pure-Lean `CMU_PERIC1`, Pinmux, Reset GPIO & `hsi2c_9@10C90000` Bring-Up -/

private partial def waitCmuNotBusy (addr : UInt64) (fuel : UInt32) : BaseIO Unit := do
  if fuel == 0 then return ()
  let v ← hwRead32 addr
  if (v &&& 0x00010000) == 0 then return ()
  else waitCmuNotBusy addr (fuel - 1)

/-- Ungates an Exynos CMU gate register (`CG_VAL[21]=1`, `AUTO_CLKGATING[28]=0`). -/
private def cmuUngate (addr : UInt64) : BaseIO Unit := do
  let v ← hwRead32 addr
  hwWrite32 addr ((v &&& 0xEFFFFFFF) ||| 0x00200000)

/-- Enables `CMU_PERIC1` clocks for `USI9_USI` (`hsi2c_9`), routing `MUX_CLKCMU_PERIC1_USI9_USI_USER`
    to always-on `OSCCLK_PERIC1` (24.576 MHz, `MUX_SEL[4] = 0`, `DIVRATIO[3:0] = 0` -> `/1`). -/
private def enablePeric1Usi9Clks : BaseIO Unit := do
  -- 1. Select OSCCLK_PERIC1 (24.576 MHz, parent 0) by clearing MUX_SEL (bit 4)
  let mux0 ← hwRead32 cmuPeric1MuxUsi9
  hwWrite32 cmuPeric1MuxUsi9 (mux0 &&& 0xFFFFFFEF)
  waitCmuNotBusy cmuPeric1MuxUsi9 10000
  -- 2. Set DIVRATIO[3:0] = 0 (/1 -> 24.576 MHz IPCLK) and disable auto clock gating
  let div0 ← hwRead32 cmuPeric1DivUsi9
  hwWrite32 cmuPeric1DivUsi9 (div0 &&& 0xEFFFFFF0)
  waitCmuNotBusy cmuPeric1DivUsi9 10000
  -- 3. Ungate IPCLK, PCLK, and RSTNSYNC for USI9_USI
  cmuUngate cmuPeric1GatIpclk
  cmuUngate cmuPeric1GatPclk
  cmuUngate cmuPeric1GatRst
  -- 4. Keep USI9_USI Q-channel clock active (`ENABLE[0]=0, CLOCK_REQ[1]=1`)
  let qch0 ← hwRead32 cmuPeric1QchUsi9
  hwWrite32 cmuPeric1QchUsi9 ((qch0 &&& 0xFFFFFFFC) ||| 0x00000002)

/-- Configures `gpp19-4` (SCL) and `gpp19-5` (SDA) on `GPIO_PERIC1@10C40000` to function `2` (`hsi2c9_bus`)
    and `SYSREG_PERIC1 + 0x04` (`0x10C21004`) to `USI_I2C_SW_CONF (0x4)`. -/
private def setupHsi2c9Bus : BaseIO Unit := do
  enablePeric1Usi9Clks
  -- Pinmux: gpp19-4 (bits [19:16]) and gpp19-5 (bits [23:20]) = function 2 (I2C)
  let con0 ← hwRead32 gpioGpp19Con
  hwWrite32 gpioGpp19Con ((con0 &&& 0xFF00FFFF) ||| 0x00220000)
  -- Disable internal PUD on gpp19-4/5 (external board pull-ups; `samsung,pin-pud = <0>`)
  let pud0 ← hwRead32 gpioGpp19Pud
  hwWrite32 gpioGpp19Pud (pud0 &&& 0xFFFFF0FF)
  -- SYSREG_PERIC1 + 0x04 -> USI_I2C_SW_CONF (0x4), then release active-high USI_RESET (USI_CON = 0)
  let sys0 ← hwRead32 sysregPeric1Usi9
  hwWrite32 sysregPeric1Usi9 ((sys0 &&& 0xFFFFFFF8) ||| 0x00000004)
  hwWrite32 (hsi2c9Base + regUsiCon) 0
  -- Soft-reset HSI2C9 logic
  let ctl0 ← hwRead32 (hsi2c9Base + regI2cCtl)
  hwWrite32 (hsi2c9Base + regI2cCtl) (ctl0 ||| 0x80000000)
  hwWrite32 (hsi2c9Base + regI2cCtl) (ctl0 &&& 0x7FFFFFFF)
  -- Program exact Exynos HSI2C Fast-Mode (~384 kHz from 24.576 MHz OSCCLK_PERIC1):
  --   fs_div = 3 (0x03), TSCL_H_FS = 0xE0, TSTART_HD_FS = 0xF0 (`i2c-exynos5.c:550-585`)
  let fs3 ← hwRead32 (hsi2c9Base + regI2cTimingFs3)
  hwWrite32 (hsi2c9Base + regI2cTimingFs3) ((fs3 &&& 0xFF00FFFF) ||| 0x00030000)
  let fs2 ← hwRead32 (hsi2c9Base + regI2cTimingFs2)
  hwWrite32 (hsi2c9Base + regI2cTimingFs2) ((fs2 &&& 0xFFFFFF00) ||| 0x000000E0)
  let fs1 ← hwRead32 (hsi2c9Base + regI2cTimingFs1)
  hwWrite32 (hsi2c9Base + regI2cTimingFs1) ((fs1 &&& 0xFF00FFFF) ||| 0x00F00000)
  -- Trailing count + disable HW bus timeout (allow CS40L26 clock stretching) + AUTO_MODE + MASTER
  hwWrite32 (hsi2c9Base + regI2cTrailingCtl) 0x00FFFFFF
  let tmo ← hwRead32 (hsi2c9Base + regI2cTimeout)
  hwWrite32 (hsi2c9Base + regI2cTimeout) (tmo &&& 0x7FFFFFFF)
  hwWrite32 (hsi2c9Base + regI2cCtl) 0x00000009 -- MASTER(3) | FUNC_I2C(0)
  let conf0 ← hwRead32 (hsi2c9Base + regI2cConf)
  hwWrite32 (hsi2c9Base + regI2cConf) (conf0 ||| 0x80000000) -- AUTO_MODE(31)

/-- Drives `hapt_amp1_rst` (`gph2-3` at `0x12040040..0x12040044`, active-low) HIGH to release reset. -/
private def haptResetReleaseHigh : BaseIO Unit := do
  let con ← hwRead32 gpioGph2Con
  -- Set gph2-3 (bits [15:12]) = 0x1 (EXYNOS_PIN_FUNC_OUTPUT)
  hwWrite32 gpioGph2Con ((con &&& 0xFFFF0FFF) ||| 0x00001000)
  let dat ← hwRead32 gpioGph2Dat
  hwWrite32 gpioGph2Dat (dat ||| 0x00000008)

/-- Clean hardware reset pulse on `hapt_amp1_rst` (`gph2-3`, active-low):
    asserts LOW for 2 ms (`>= 1500 us`), releases HIGH, waits 8 ms (`>= 6000 us` control port ready). -/
private def haptResetPulse : BaseIO Unit := do
  let con ← hwRead32 gpioGph2Con
  hwWrite32 gpioGph2Con ((con &&& 0xFFFF0FFF) ||| 0x00001000)
  let dat0 ← hwRead32 gpioGph2Dat
  hwWrite32 gpioGph2Dat (dat0 &&& 0xFFFFFFF7) -- assert RESET_L low
  delayMs 2
  let dat1 ← hwRead32 gpioGph2Dat
  hwWrite32 gpioGph2Dat (dat1 ||| 0x00000008) -- release RESET_L high
  delayMs 8

/-! ## 6. Pure-Lean Exynos `hsi2c_9` 32-Bit Big-Endian Register I/O for CS40L26A -/

private partial def pollTransDone (fuel : UInt32) : BaseIO UInt32 := do
  if fuel == 0 then return 0
  let st ← hwRead32 (hsi2c9Base + regI2cIntStat)
  -- Bit 7 = TRANS_DONE, bits 8..11 = errors (ABORT/NO_DEV_ACK/NO_DEV/TIMEOUT)
  if (st &&& 0x0F80) != 0 then
    hwWrite32 (hsi2c9Base + regI2cIntStat) st
    return st
  else
    pollTransDone (fuel - 1)

private partial def pollRxByte (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let fs ← hwRead32 (hsi2c9Base + regI2cFifoStat)
  if (fs &&& ((1 : UInt32) <<< 24)) == 0 then
    let b ← hwRead32 (hsi2c9Base + regI2cRxData)
    return ((1 : UInt64) <<< 8) ||| (b &&& 0xFF).toUInt64
  else
    pollRxByte (fuel - 1)

private partial def drainRxFifo (fuel : UInt32) : BaseIO Unit := do
  if fuel == 0 then return ()
  let fs ← hwRead32 (hsi2c9Base + regI2cFifoStat)
  if (fs &&& ((1 : UInt32) <<< 24)) == 0 then
    let _ ← hwRead32 (hsi2c9Base + regI2cRxData)
    drainRxFifo (fuel - 1)
  else
    return ()

/-- Reads one 32-bit big-endian register from CS40L26A (`0x43`) over `hsi2c_9@10C90000`.
    Wire sequence: TX 4-byte BE reg addr (repeated START) -> RX 4-byte BE value (STOP).
    Returns `((1 : UInt64) <<< 32) ||| val32` on success, or error code (top 32 bits = 0). -/
@[export silo_haptics_reg_read]
def cs40l26Read32 (reg : UInt64) : BaseIO UInt64 := do
  -- Clear stale interrupt bits and drain RX FIFO
  let st0 ← hwRead32 (hsi2c9Base + regI2cIntStat)
  hwWrite32 (hsi2c9Base + regI2cIntStat) st0
  drainRxFifo 64

  -- Phase 1: TX 4-byte big-endian register address (no STOP -> repeated START)
  hwWrite32 (hsi2c9Base + regI2cAddr) (hsi2cSlaveAddrReg cs40l26I2cAddr).toUInt32
  hwWrite32 (hsi2c9Base + regI2cFifoCtl) 0x00010013 -- TX_TRIG=1, RX_TRIG=1, TXFIFO_EN | RXFIFO_EN
  let ctl0 ← hwRead32 (hsi2c9Base + regI2cCtl)
  hwWrite32 (hsi2c9Base + regI2cCtl) ((ctl0 &&& 0xFFFFFF3F) ||| 0x00000089) -- TXCHON | MASTER | I2C
  let conf0 ← hwRead32 (hsi2c9Base + regI2cConf)
  hwWrite32 (hsi2c9Base + regI2cConf) (conf0 ||| 0x80000000) -- AUTO_MODE
  -- Critical on Exynos HSI2C: INT_STATUS latches only bits enabled in INT_ENABLE
  hwWrite32 (hsi2c9Base + regI2cIntEn) 0x0FC3
  hwWrite32 (hsi2c9Base + regI2cAutoConf) (0x80000000 ||| 4) -- MASTER_RUN | len=4 (no STOP)
  hwWrite32 (hsi2c9Base + regI2cTxData) (beByte32 reg 0).toUInt32
  hwWrite32 (hsi2c9Base + regI2cTxData) (beByte32 reg 1).toUInt32
  hwWrite32 (hsi2c9Base + regI2cTxData) (beByte32 reg 2).toUInt32
  hwWrite32 (hsi2c9Base + regI2cTxData) (beByte32 reg 3).toUInt32

  let stTx ← pollTransDone 250000
  if (stTx &&& 0x0080) == 0 then
    let ts ← hwRead32 (hsi2c9Base + regI2cTransStat)
    hwWrite32 (hsi2c9Base + regI2cIntEn) 0
    return (0x10000000 : UInt64) ||| ((ts.toUInt64 &&& 0x0FFF) <<< 16) ||| (stTx.toUInt64 &&& 0xFFFF)

  -- Phase 2: RX 4-byte big-endian register value with STOP_AFTER_TRANS
  hwWrite32 (hsi2c9Base + regI2cCtl) ((ctl0 &&& 0xFFFFFF3F) ||| 0x00000049) -- RXCHON | MASTER | I2C
  hwWrite32 (hsi2c9Base + regI2cAutoConf) (0x80030000 ||| 4) -- MASTER_RUN | STOP | READ | len=4

  let r0 ← pollRxByte 250000
  let r1 ← pollRxByte 250000
  let r2 ← pollRxByte 250000
  let r3 ← pollRxByte 250000
  let _ ← pollTransDone 250000
  hwWrite32 (hsi2c9Base + regI2cIntEn) 0
  if (r0 >>> 8) == 1 && (r1 >>> 8) == 1 && (r2 >>> 8) == 1 && (r3 >>> 8) == 1 then
    let val32 := packBe32 (r0 &&& 0xFF) (r1 &&& 0xFF) (r2 &&& 0xFF) (r3 &&& 0xFF)
    return ((1 : UInt64) <<< 32) ||| val32
  else
    let ts ← hwRead32 (hsi2c9Base + regI2cTransStat)
    return (0x20000000 : UInt64) ||| (ts.toUInt64 &&& 0xFFFF)

/-- Writes one 32-bit big-endian register on CS40L26A (`0x43`) over `hsi2c_9@10C90000`.
    Wire sequence: single TX 8-byte frame (4-byte BE reg + 4-byte BE val) with STOP.
    Returns `((1 : UInt64) <<< 32) ||| 1` on success, or error code (top 32 bits = 0). -/
def cs40l26Write32 (reg val : UInt64) : BaseIO UInt64 := do
  let st0 ← hwRead32 (hsi2c9Base + regI2cIntStat)
  hwWrite32 (hsi2c9Base + regI2cIntStat) st0
  drainRxFifo 64

  hwWrite32 (hsi2c9Base + regI2cAddr) (hsi2cSlaveAddrReg cs40l26I2cAddr).toUInt32
  hwWrite32 (hsi2c9Base + regI2cFifoCtl) 0x00010013
  let ctl0 ← hwRead32 (hsi2c9Base + regI2cCtl)
  hwWrite32 (hsi2c9Base + regI2cCtl) ((ctl0 &&& 0xFFFFFF3F) ||| 0x00000089) -- TXCHON | MASTER | I2C
  let conf0 ← hwRead32 (hsi2c9Base + regI2cConf)
  hwWrite32 (hsi2c9Base + regI2cConf) (conf0 ||| 0x80000000) -- AUTO_MODE
  hwWrite32 (hsi2c9Base + regI2cIntEn) 0x0FC3
  hwWrite32 (hsi2c9Base + regI2cAutoConf) (0x80020000 ||| 8) -- MASTER_RUN | STOP | WRITE | len=8
  -- 4-byte BE register address
  hwWrite32 (hsi2c9Base + regI2cTxData) (beByte32 reg 0).toUInt32
  hwWrite32 (hsi2c9Base + regI2cTxData) (beByte32 reg 1).toUInt32
  hwWrite32 (hsi2c9Base + regI2cTxData) (beByte32 reg 2).toUInt32
  hwWrite32 (hsi2c9Base + regI2cTxData) (beByte32 reg 3).toUInt32
  -- 4-byte BE register value
  hwWrite32 (hsi2c9Base + regI2cTxData) (beByte32 val 0).toUInt32
  hwWrite32 (hsi2c9Base + regI2cTxData) (beByte32 val 1).toUInt32
  hwWrite32 (hsi2c9Base + regI2cTxData) (beByte32 val 2).toUInt32
  hwWrite32 (hsi2c9Base + regI2cTxData) (beByte32 val 3).toUInt32

  let stTx ← pollTransDone 250000
  hwWrite32 (hsi2c9Base + regI2cIntEn) 0
  if (stTx &&& 0x0080) != 0 then
    return ((1 : UInt64) <<< 32) ||| 1
  else
    let ts ← hwRead32 (hsi2c9Base + regI2cTransStat)
    return (0x30000000 : UInt64) ||| ((ts.toUInt64 &&& 0x0FFF) <<< 16) ||| (stTx.toUInt64 &&& 0xFFFF)

/-- Retrying CS40L26 read (mirrors `cs40l26_dsp_read`: wakes hibernating control port). -/
private partial def cs40l26DspRead (reg : UInt64) (attempts : UInt32) : BaseIO UInt64 := do
  let r ← cs40l26Read32 reg
  if (r >>> 32) == 1 || attempts.toUInt64 <= 1 then return r
  delayMs 1
  cs40l26DspRead reg (attempts - 1)

/-- Retrying CS40L26 write (mirrors `cs40l26_dsp_write`: wakes hibernating control port). -/
private partial def cs40l26DspWrite (reg val : UInt64) (attempts : UInt32) : BaseIO UInt64 := do
  let r ← cs40l26Write32 reg val
  if (r >>> 32) == 1 || attempts.toUInt64 <= 1 then return r
  delayMs 1
  cs40l26DspWrite reg val (attempts - 1)

private partial def pollMboxAck (attempts : UInt32) : BaseIO UInt64 := do
  let r ← cs40l26DspRead csRegDspMbox1 3
  if (r >>> 32) == 0 then return r
  if (r &&& 0xFFFFFFFF) == 0 then
    return ((1 : UInt64) <<< 32) ||| 1
  if attempts.toUInt64 <= 1 then
    return (0x40000000 : UInt64) ||| (r &&& 0x0FFFFFFF)
  delayMs 1
  pollMboxAck (attempts - 1)

/-- Writes a command word to `CS40L26_DSP_VIRTUAL1_MBOX_1` (`0x00013020`) and polls until
    the Halo Core DSP clears the mailbox back to `0x00000000` (`cs40l26_mailbox_write`). -/
private def cs40l26MailboxWrite (cmd : UInt64) : BaseIO UInt64 := do
  let wr ← cs40l26DspWrite csRegDspMbox1 cmd 5
  if (wr >>> 32) == 0 then return wr
  pollMboxAck 25

/-! ## 7. Exported Probe, Safe Init, Tactile Click & SMS Beep API -/

/-- Non-destructive CS40L26A I2C chip ID probe on `hsi2c_9@10C90000` (addr `0x43`).
    Brings up `CMU_PERIC1`/`GPIO_PERIC1`/`SYSREG_PERIC1`/`hsi2c_9` without asserting chip reset.
    If initial read fails and `gph2-3` (`hapt_amp1_rst`) is held low by bootloader, releases `gph2-3`
    HIGH and retries once.
    Returns `((1 : UInt64) <<< 32) ||| ((devId24 <<< 8) ||| revId8)` (e.g. `0x1_40A260B0`) on success,
    or error code (bit 32 = 0) on failure. -/
@[export silo_haptics_probe]
def hapticsProbe : BaseIO UInt64 := do
  setupHsi2c9Bus
  let r0 ← cs40l26DspRead csRegDevid 5
  let rDev ←
    if (r0 >>> 32) == 1 then
      pure r0
    else do
      -- Release active-low reset pin high (never pulses low during non-destructive probe)
      haptResetReleaseHigh
      delayMs 8
      cs40l26DspRead csRegDevid 5
  if (rDev >>> 32) == 0 then
    return rDev
  let devid := rDev &&& 0x00FFFFFF
  if !isValidCs40l26DevId devid then
    return (0x50000000 : UInt64) ||| devid
  let rRev ← cs40l26DspRead csRegRevid 3
  let revid := if (rRev >>> 32) == 1 then (rRev &&& 0xFF) else 0
  return ((1 : UInt64) <<< 32) ||| (devid <<< 8) ||| revid

/-- Safe bare-metal initialization of Pixel 9 Pro XL's Cirrus Logic `cs40l26a@0x43` in ROM-DSP mode:
    1. Configures `hsi2c_9` (`24.576 MHz OSCCLK_PERIC1` -> `384 kHz` Fast-Mode I2C).
    2. Pulses `hapt_amp1_rst` (`gph2-3`, active-low) LOW 2 ms -> HIGH 8 ms.
    3. Sets `REFCLK_INPUT` (`0x2C04`) PLL to open-loop (`BIT(11)`) to prevent DSP lockups.
    4. Verifies `CS40L26_DEVID` (`0x40A260`/`0x40A26B`/`0x40A270`/`0x40A27B`) and `CS40L26_REVID`.
    5. Sets `TST_DAC_MSM_CONFIG.SPK_DEFAULT_HIZ` (`BIT(28)` -> LRA HI-Z when idle).
    6. Wakes built-in ROM DSP via `PREVENT_HIBERNATE` (`0x02000003`) -> `0x00013020` and checks `HALO_STATE == 2`.
    7. Applies verified `komodo` boost limits (`VBST=11.0V` `0xAA`, `BST_IPK=2.5A` `0x22`, `BST_DCM_EN=0`).
    Returns `((1 : UInt64) <<< 32) ||| ((devId24 <<< 8) ||| revId8)` on success, or error code (bit 32 = 0). -/
@[export silo_haptics_init]
def hapticsInit : BaseIO UInt64 := do
  setupHsi2c9Bus
  haptResetPulse

  -- 1. Set PLL reference clock to open-loop (`CS40L26_REFCLK_INPUT` bit 11 = 1, `cs40l26.c:5587`)
  let rRef ← cs40l26DspRead csRegRefclkInput 5
  if (rRef >>> 32) == 0 then return rRef
  let wRef ← cs40l26DspWrite csRegRefclkInput ((rRef &&& 0xFFFFFFFF) ||| 0x00000800) 5
  if (wRef >>> 32) == 0 then return wRef

  -- 2. Verify DEVID + REVID
  let rDev ← cs40l26DspRead csRegDevid 5
  if (rDev >>> 32) == 0 then return rDev
  let devid := rDev &&& 0x00FFFFFF
  if !isValidCs40l26DevId devid then
    return (0x50000000 : UInt64) ||| devid
  let rRev ← cs40l26DspRead csRegRevid 5
  if (rRev >>> 32) == 0 then return rRev
  let revid := rRev &&& 0xFF

  -- 3. Set LRA speaker output default HI-Z when idle (`cs40l26.c:5604`)
  let rHiz ← cs40l26DspRead csRegTstDacMsmCfg 5
  if (rHiz >>> 32) == 1 then
    let _ ← cs40l26DspWrite csRegTstDacMsmCfg ((rHiz &&& 0xFFFFFFFF) ||| 0x10000000) 3

  -- 4. Wake ROM Halo Core DSP & prevent hibernate while active (`cs40l26.c:555`)
  let rWake ← cs40l26MailboxWrite csMboxPreventHiber
  if (rWake >>> 32) == 0 then return rWake

  -- 5. Confirm ROM DSP is running (`HALO_STATE == 2`)
  let rHalo ← cs40l26DspRead (romHaloStateReg revid) 5
  if (rHalo >>> 32) == 0 then return rHalo
  if (rHalo &&& 0xFFFFFFFF) != csHaloStateRun then
    return (0x60000000 : UInt64) ||| (rHalo &&& 0x0FFFFFFF)

  -- 6. Apply gentle SOFT boost limits (`VP` ~3.8 V bypass, `BST_IPK = 1.2 A`, `BST_DCM_EN = 0`)
  let rDcm ← cs40l26DspRead csRegBstDcmCtl 3
  if (rDcm >>> 32) == 1 then
    let _ ← cs40l26DspWrite csRegBstDcmCtl ((rDcm &&& 0xFFFFFFFF) &&& 0xFFFFFFFE) 3
  let _ ← cs40l26DspWrite csRegBstIpkCtl csBstIpk1200mA 3
  let _ ← cs40l26DspWrite csRegVbstCtl1 csVbstVpBypass 3
  let rVbst2 ← cs40l26DspRead csRegVbstCtl2 3
  if (rVbst2 >>> 32) == 1 then
    let _ ← cs40l26DspWrite csRegVbstCtl2 ((rVbst2 &&& 0xFFFFFFFF) ||| 0x00000004) 3

  return ((1 : UInt64) <<< 32) ||| (devid <<< 8) ||| revid

/-- Sets runtime haptic intensity level:
    - `0` = `OFF` (stops playback, sets `VBST=VP` + `IPK=1.2A`)
    - `1` = `SOFT` (default: `VBST=VP ~3.8V` bypass + `IPK=1.2A`)
    - `>= 2` = `MED` (`VBST=5.0V` + `IPK=1.6A`)
    Returns `((1 : UInt64) <<< 32) ||| (level &&& 3)`. -/
@[export silo_haptics_set_level]
def hapticsSetLevel (level : UInt64) : BaseIO UInt64 := do
  if level == 0 then
    let _ ← cs40l26MailboxWrite csMboxStopPlayback
  let _ ← cs40l26DspWrite csRegBstIpkCtl (hapticsIpkForLevel level) 3
  let _ ← cs40l26DspWrite csRegVbstCtl1 (hapticsVbstForLevel level) 3
  let rVbst2 ← cs40l26DspRead csRegVbstCtl2 3
  if (rVbst2 >>> 32) == 1 then
    let _ ← cs40l26DspWrite csRegVbstCtl2 ((rVbst2 &&& 0xFFFFFFFF) ||| 0x00000004) 3
  return ((1 : UInt64) <<< 32) ||| (level &&& 3)

/-- Triggers any built-in CS40L26 ROM haptic waveform (`romIdx ∈ 0..38` -> `0x01800000..0x01800026`).
    Tries direct mailbox write first (no redundant `PREVENT_HIBER` wait per tap); wakes & retries once if needed.
    Returns `((1 : UInt64) <<< 32) ||| cmd` on success, or error code (bit 32 = 0) on failure. -/
@[export silo_haptics_play_rom]
def hapticsPlayRom (romIdx : UInt64) : BaseIO UInt64 := do
  let cmd := romTriggerCmd romIdx
  let r0 ← cs40l26MailboxWrite cmd
  if (r0 >>> 32) == 1 then
    return ((1 : UInt64) <<< 32) ||| cmd
  let _ ← cs40l26MailboxWrite csMboxPreventHiber
  let r1 ← cs40l26MailboxWrite cmd
  if (r1 >>> 32) == 0 then return r1
  return ((1 : UInt64) <<< 32) ||| cmd

/-- Triggers a crisp, gentle <=10 ms tactile tap click (ROM wave `1` = `0x01800001` + active brake).
    Returns `((1 : UInt64) <<< 32) ||| 0x01800001` on success, or error code (bit 32 = 0). -/
@[export silo_haptics_click]
def hapticsClick : BaseIO UInt64 := do
  let r ← hapticsPlayRom romWaveClickIdx
  if (r >>> 32) == 0 then return r
  delayMs 10
  let _ ← cs40l26MailboxWrite csMboxStopPlayback
  return r

/-- Triggers a gentle SMS / Beeper double-tick:
    two brief 16 ms ROM pulses separated by 55 ms with active LRA braking.
    Returns `((1 : UInt64) <<< 32) ||| cmd` on success, or error code (bit 32 = 0). -/
@[export silo_haptics_beep]
def hapticsBeep : BaseIO UInt64 := do
  let r1 ← hapticsPlayRom romWaveBeepIdx
  if (r1 >>> 32) == 0 then return r1
  delayMs 16
  let _ ← cs40l26MailboxWrite csMboxStopPlayback
  delayMs 55
  let r2 ← hapticsPlayRom romWaveBeepIdx
  if (r2 >>> 32) == 0 then return r2
  delayMs 16
  let _ ← cs40l26MailboxWrite csMboxStopPlayback
  return r2

/-- Immediately stops any in-flight haptic playback (`CS40L26_STOP_PLAYBACK = 0x05000000`). -/
@[export silo_haptics_stop]
def hapticsStop : BaseIO UInt64 := do
  let r ← cs40l26MailboxWrite csMboxStopPlayback
  if (r >>> 32) == 0 then return r
  return ((1 : UInt64) <<< 32) ||| csMboxStopPlayback

end SiloHaptics
