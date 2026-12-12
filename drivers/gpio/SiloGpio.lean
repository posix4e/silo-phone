/-! # Silo EL2 — Pure Lean 4 Tensor G4 (`komodo` / `zumapro`) GPIO Keys & Fastboot Reboot Driver

Zero Linux. Compiles directly to freestanding ARM64 EL2 machine code via `lean4-secret`.

Verified from AOSP (`android-gs-caimito-6.1-android15`):
  - `kernel/devices/google/zumapro/dts/zumapro.dtsi`:
      * `pinctrl_0: pinctrl@154D0000` (`GPIO_ALIVE`, `reg = <0 0x154D0000 0x1000>`)
      * `pmu_system_controller: system-controller@15460000` (`reg = <0 0x15460000 0x10000>`)
      * `pixel-reboot`: `reboot-cmd-offset = <0x0810>` (`EXYNOS_PMU_SYSIP_DAT0`)
  - `kernel/devices/google/zumapro/dts/zumapro-common.dtsi` (included by `zumapro-komodo-mp.dts`
    via `zumapro-caimito-common.dtsi`, with zero board overrides):
      * `KEY_POWER`      (code 116): `gpa4-0` (`EXYNOS_PIN_FUNC_EINT = 0xF`, active-low, PULL_UP)
      * `KEY_VOLUMEDOWN` (code 114): `gpa4-1` (`EXYNOS_PIN_FUNC_EINT = 0xF`, active-low)
      * `KEY_VOLUMEUP`   (code 115): `gpa6-2` (`EXYNOS_PIN_FUNC_EINT = 0xF`, active-low)
  - `kernel/google-modules/soc/gs/drivers/pinctrl/gs/pinctrl-gs.c` (`zumapro_pin_alive`, `bank_type_7`):
      * `bank_type_7` register layout: `CON = +0x00`, `DAT = +0x04`, `PUD = +0x08`, `DRV = +0x0C`
      * `gpa4` bank offset `0x80` -> `GPA4DAT = 0x154D0084`
      * `gpa6` bank offset `0xA0` -> `GPA6DAT = 0x154D00A4`
  - `kernel/google-modules/power/reset/pixel-zuma-reboot.c`,
    `kernel/google-modules/soc/gs/drivers/soc/google/exynos-pd_el3.c`,
    `kernel/google-modules/soc/gs/include/linux/soc/samsung/exynos-smc.h`:
      * `EXYNOS_PMU_SYSIP_DAT0` at `0x15460810`, `REBOOT_MODE_BOOTLOADER = 0xFC` (ABL Fastboot)
      * Written via EL3 `set_priv_reg`: `SMC_CMD_PRIV_REG = 0x82000504`, `PRIV_REG_OPTION_WRITE = 1`
        (fallback to direct manifest-checked MMIO `hwWrite32` if SMC returns non-zero)
      * Reset via PSCI 1.0 `PSCI_0_2_FN_SYSTEM_RESET = 0x84000009`
        (fallback `PSCI_1_1_FN64_SYSTEM_RESET2 = 0xC4000012`, warm reset `0`).
-/

namespace SiloGpio

/-! ## 1. Narrow Hardware Boundary (manifest-checked MMIO + EL3 SMC) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

/-- Issues an ARM64 SMC (`x0=fid, x1=arg1, x2=arg2, x3=arg3`, `x4..x7=0`) and returns `x0`. -/
@[extern "el2_smc4"]
opaque smcCall4 (fid arg1 arg2 arg3 : UInt64) : BaseIO UInt64

/-! ## 2. Verified Tensor G4 (`zumapro` / `komodo`) Register Map -/

/-- `pinctrl_0` (`GPIO_ALIVE`) physical base address (`reg = <0 0x154D0000 0x1000>`). -/
def pinctrlAliveBase : UInt64 := 0x154D0000

/-- `gpa4` bank offset (`0x80`) + `DAT` register offset (`0x04`). -/
def gpa4DatAddr : UInt64 := pinctrlAliveBase + 0x0084

/-- `gpa6` bank offset (`0xA0`) + `DAT` register offset (`0x04`). -/
def gpa6DatAddr : UInt64 := pinctrlAliveBase + 0x00A4

/-- Active-low pin masks inside `GPA4DAT` and `GPA6DAT`. -/
def gpa4PowerMask   : UInt32 := 0x00000001 -- gpa4-0 (KEY_POWER)
def gpa4VolDownMask : UInt32 := 0x00000002 -- gpa4-1 (KEY_VOLUMEDOWN)
def gpa6VolUpMask   : UInt32 := 0x00000004 -- gpa6-2 (KEY_VOLUMEUP)

/-- Output button bitmask constants returned by `readButtons`. -/
def btnPower   : UInt64 := 1 -- bit 0
def btnVolUp   : UInt64 := 2 -- bit 1
def btnVolDown : UInt64 := 4 -- bit 2

/-- `pmu_system_controller` (`PMU_ALIVE`) physical base (`reg = <0 0x15460000 0x10000>`). -/
def pmuAliveBase : UInt64 := 0x15460000

/-- `EXYNOS_PMU_SYSIP_DAT0` (`reboot-cmd-offset = <0x0810>`). -/
def pmuRebootCmdAddr : UInt64 := pmuAliveBase + 0x0810

/-- Exynos EL3 privileged register SMC (`include/linux/soc/samsung/exynos-smc.h`). -/
def smcCmdPrivReg      : UInt64 := 0x82000504
def privRegOptionWrite : UInt64 := 1

/-- Pixel `pon_reboot_mode` magic values (`pixel-zuma-reboot.c`). -/
def rebootModeNormal     : UInt32 := 0x00
def rebootModeFastbootd  : UInt32 := 0xFA -- userspace fastbootd
def rebootModeBootloader : UInt32 := 0xFC -- ABL bootloader Fastboot
def rebootModeRecovery   : UInt32 := 0xFF

/-- `hsi2c_6` physical base (`0x108D0000`) & `max77779sp` scratchpad 7-bit I2C address (`0x60`). -/
def hsi2c6Base     : UInt64 := 0x108D0000
def max77779SpAddr : UInt32 := 0x60

/-- `GBMS_TAG_RSBM` valid bit (`BMS_RSBM_VALID = BIT(31)` in `pixel-zuma-reboot.c`). -/
def bmsRsbmValid   : UInt64 := 0x80000000

/-- ARM PSCI reset function IDs (`arm,psci-1.0`, `method = "smc"`). -/
def psciSystemReset  : UInt64 := 0x84000009 -- PSCI_0_2_FN_SYSTEM_RESET (cold reset)
def psciSystemReset2 : UInt64 := 0xC4000012 -- PSCI_1_1_FN64_SYSTEM_RESET2 (warm reset arg1=0)

/-! ## 3. Pure Button Bitmask Decoder (Zero `Nat`, Zero Heap Allocation) -/

/-- Decodes active-low `GPA4DAT` (`gpa4-0` = Power, `gpa4-1` = VolDown) and
    `GPA6DAT` (`gpa6-2` = VolUp) into a button bitmask:
    - `bit 0` (`0x1`): Power pressed
    - `bit 1` (`0x2`): Volume Up pressed
    - `bit 2` (`0x4`): Volume Down pressed -/
def decodeButtons (gpa4Dat gpa6Dat : UInt32) : UInt64 :=
  let bPower   : UInt64 := if (gpa4Dat &&& gpa4PowerMask) == 0 then btnPower else 0
  let bVolUp   : UInt64 := if (gpa6Dat &&& gpa6VolUpMask) == 0 then btnVolUp else 0
  let bVolDown : UInt64 := if (gpa4Dat &&& gpa4VolDownMask) == 0 then btnVolDown else 0
  bPower ||| bVolUp ||| bVolDown

theorem decodeButtons_none : decodeButtons 0x00000003 0x00000004 = 0 := by decide
theorem decodeButtons_power : decodeButtons 0x00000002 0x00000004 = 1 := by decide
theorem decodeButtons_volUp : decodeButtons 0x00000003 0x00000000 = 2 := by decide
theorem decodeButtons_volDown : decodeButtons 0x00000001 0x00000004 = 4 := by decide
theorem decodeButtons_all : decodeButtons 0x00000000 0x00000000 = 7 := by decide

/-! ## 4. Hardware GPIO Keys Reader (`pinctrl@154D0000`) -/

/-- Reads live Pixel 9 Pro XL (`komodo`) physical button state over manifest-checked MMIO.
    Returns bitmask: `bit 0 = Power`, `bit 1 = VolUp`, `bit 2 = VolDown`. -/
@[export silo_gpio_read_buttons]
def readButtons : BaseIO UInt64 := do
  let gpa4 ← hwRead32 gpa4DatAddr
  let gpa6 ← hwRead32 gpa6DatAddr
  return decodeButtons gpa4 gpa6

/-- Diagnostic helper returning raw `(GPA6DAT <<< 32) ||| GPA4DAT` for bring-up telemetry. -/
@[export silo_gpio_read_raw]
def readButtonsRaw : BaseIO UInt64 := do
  let gpa4 ← hwRead32 gpa4DatAddr
  let gpa6 ← hwRead32 gpa6DatAddr
  return (gpa6.toUInt64 <<< 32) ||| gpa4.toUInt64

/-! ## 5. MAX77779 Scratchpad (`GBMS_TAG_RSBM`), PMU Bootloader Mode & PSCI Fastboot Reboot -/

private partial def pollI2cDone (fuel : UInt32) : BaseIO UInt32 := do
  if fuel == 0 then return 0
  let st ← hwRead32 (hsi2c6Base + 0x24)
  if (st &&& 0x0F80) != 0 then
    hwWrite32 (hsi2c6Base + 0x24) st
    return st
  else
    pollI2cDone (fuel - 1)

/-- Writes 16-bit LE `val16` to 8-bit register `reg` of `max77779sp@0x60` on `hsi2c_6@0x108D0000`. -/
private def spWrite16 (reg val16 : UInt64) : BaseIO UInt32 := do
  let st0 ← hwRead32 (hsi2c6Base + 0x24)
  hwWrite32 (hsi2c6Base + 0x24) st0
  hwWrite32 (hsi2c6Base + 0x70) ((max77779SpAddr.toUInt64 <<< 10).toUInt32) -- SLV_ADDR 0x60
  hwWrite32 (hsi2c6Base + 0x04) 0x00010013                                  -- RX/TX FIFO EN
  let ctl0 ← hwRead32 (hsi2c6Base + 0x00)
  hwWrite32 (hsi2c6Base + 0x00) ((ctl0 &&& 0xFFFFFF3F) ||| 0x00000089)      -- TXCHON | MASTER | I2C
  let conf0 ← hwRead32 (hsi2c6Base + 0x40)
  hwWrite32 (hsi2c6Base + 0x40) (conf0 ||| 0x80000000)                      -- AUTO_MODE
  hwWrite32 (hsi2c6Base + 0x20) 0x0FC3                                      -- INT_ENABLE (latches INT_STATUS)
  hwWrite32 (hsi2c6Base + 0x44) 0x80020003                                  -- MASTER_RUN | STOP | len=3
  hwWrite32 (hsi2c6Base + 0x34) (reg &&& 0xFF).toUInt32
  hwWrite32 (hsi2c6Base + 0x34) (val16 &&& 0xFF).toUInt32
  hwWrite32 (hsi2c6Base + 0x34) ((val16 >>> 8) &&& 0xFF).toUInt32
  let st ← pollI2cDone 200000
  hwWrite32 (hsi2c6Base + 0x20) 0
  return st

/-- Writes `GBMS_TAG_RSBM` (`mode | BIT(31)`) to battery-backed `max77779sp@0x60` (`page 0, reg 0x80..0x81`). -/
private def writeMax77779Rsbm (mode : UInt32) : BaseIO UInt64 := do
  let full : UInt64 := mode.toUInt64 ||| bmsRsbmValid -- BMS_RSBM_VALID = BIT(31)
  let s0 ← spWrite16 0x70 0x0000                      -- MAX77779_SP_PAGE_CTRL = page 0
  let s1 ← spWrite16 0x80 (full &&& 0xFFFF)           -- RSBM[15:0]  = 0x00FC
  let s2 ← spWrite16 0x81 ((full >>> 16) &&& 0xFFFF)  -- RSBM[31:16] = 0x8000
  if (s0 &&& 0x0080) != 0 && (s1 &&& 0x0080) != 0 && (s2 &&& 0x0080) != 0 then return 1 else return 0

/-- Writes `pon_reboot_mode` to BOTH:
    1. `EXYNOS_PMU_SYSIP_DAT0` (`0x15460810`, via EL3 `SMC_CMD_PRIV_REG` / MMIO fallback, survives warm resets),
    2. Battery-backed `max77779sp@0x60` `GBMS_TAG_RSBM` (`mode | BIT(31)`, survives cold PMIC resets).
    If RSBM write succeeded, issues cold `PSCI_0_2_FN_SYSTEM_RESET` (`0x84000009`, matching `adb reboot bootloader`);
    otherwise tries warm `PSCI_1_1_FN64_SYSTEM_RESET2` (`0xC4000012, 0, 0`) first so `SYSIP_DAT0` is preserved. -/
@[export silo_reboot_with_mode]
def rebootWithMode (mode : UInt32) : BaseIO UInt64 := do
  -- 1. Write PMU_ALIVE EXYNOS_PMU_SYSIP_DAT0 (0x15460810) for warm resets
  let smcRet ← smcCall4 smcCmdPrivReg pmuRebootCmdAddr privRegOptionWrite mode.toUInt64
  if smcRet != 0 then
    hwWrite32 pmuRebootCmdAddr mode
  -- 2. Write battery-backed MAX77779 Scratchpad GBMS_TAG_RSBM (0x80000000 | mode) for cold resets
  let rsbmOk ← writeMax77779Rsbm mode
  -- 3. If RSBM succeeded, cold PSCI reset matches `adb reboot bootloader`; otherwise try warm reset first
  if rsbmOk == 1 then
    let r1 ← smcCall4 psciSystemReset 0 0 0
    let r2 ← smcCall4 psciSystemReset2 0 0 0
    return r1 ||| r2
  else
    let r2 ← smcCall4 psciSystemReset2 0 0 0
    let r1 ← smcCall4 psciSystemReset 0 0 0
    return r2 ||| r1

/-- Writes `REBOOT_MODE_BOOTLOADER` (`0xFC`) to Tensor G4 `EXYNOS_PMU_SYSIP_DAT0`
    (`0x15460810`) and resets straight into ABL Fastboot via PSCI. -/
@[export silo_reboot_to_fastboot]
def rebootToFastboot : BaseIO UInt64 :=
  rebootWithMode rebootModeBootloader

/-- Polls buttons and immediately reboots into ABL Fastboot if Volume Down (`bit 2`) is held.
    Returns the current button bitmask if Volume Down was not pressed. -/
@[export silo_poll_fastboot_key]
def pollFastbootKey : BaseIO UInt64 := do
  let btns ← readButtons
  if (btns &&& btnVolDown) != 0 then
    let _ ← rebootToFastboot
    return btns
  else
    return btns

end SiloGpio
