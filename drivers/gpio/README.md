# Silo EL2 — Tensor G4 (`komodo` / `zumapro`) GPIO Keys & Fastboot Reboot Driver

Pure Lean 4 bare-metal ARM64 EL2 driver (`SiloGpio.lean`) for Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`) physical buttons (`Power`, `VolUp`, `VolDown`) and instant Fastboot reboot (`REBOOT_MODE_BOOTLOADER` + PSCI reset).

---

## 1. Required MMIO Windows for `mmio_window_allowed` (`pixel_main.c`)

Add these two verified windows to `mmio_window_allowed(uint64_t addr)` in `pixel_main.c`:

```c
/* pinctrl_0 (GPIO_ALIVE) @ 0x154D0000 (4 KiB): GPA4DAT (+0x84), GPA6DAT (+0xA4) */
if (addr >= 0x154D0000ULL && addr <= 0x154D0FFCULL) return 1;

/* pmu_system_controller (PMU_ALIVE) @ 0x15460000 (64 KiB): EXYNOS_PMU_SYSIP_DAT0 (+0x0810)
 * Note: primary write goes via EL3 SMC_CMD_PRIV_REG (0x82000504); direct MMIO is fallback only.
 * Can be tightened to the single register 0x15460810ULL if desired. */
if (addr >= 0x15460000ULL && addr <= 0x1546FFFCULL) return 1;
```

> **QEMU Pre-Flight Mock Note (`g_hw.is_qemu_virt` in `el2_hw_read32`)**:
> Because buttons are **active-low** (`0` = pressed, `1` = released), `el2_hw_read32` on QEMU currently returns `0` for unknown addresses, which `decodeButtons` will interpret as all 3 buttons pressed! When wiring `SiloGpio.o` into QEMU tests, mock idle (released) lines in `el2_hw_read32`:
> ```c
> if (addr == 0x154D0084ULL) return 0x00000003u; /* GPA4DAT: Power + VolDown released */
> if (addr == 0x154D00A4ULL) return 0x00000004u; /* GPA6DAT: VolUp released */
> ```

---

## 2. Required Assembly & C Integration Glue

### `pixel_boot.S`
Export one 6-instruction EL3 SMC helper matching `@[extern "el2_smc4"]`:
```asm
.global el2_smc4

/* uint64_t el2_smc4(uint64_t fid, uint64_t arg1, uint64_t arg2, uint64_t arg3) */
el2_smc4:
    mov x4, xzr
    mov x5, xzr
    mov x6, xzr
    mov x7, xzr
    smc #0
    ret
```

### `pixel_main.c`
```c
extern uint64_t silo_gpio_read_buttons(void);       /* bit 0=Power, bit 1=VolUp, bit 2=VolDown */
extern uint64_t silo_gpio_read_raw(void);           /* (GPA6DAT << 32) | GPA4DAT */
extern uint64_t silo_reboot_to_fastboot(void);      /* PMU SYSIP_DAT0=0xFC + PSCI SYSTEM_RESET */
extern uint64_t silo_reboot_with_mode(uint32_t m);  /* arbitrary pon_reboot_mode + PSCI reset */
extern uint64_t silo_poll_fastboot_key(void);       /* reboots to Fastboot if VolDown held */
```

---

## 3. Verified Hardware Registers & Pin Assignments

### A. GPIO Keys (`pinctrl_0: pinctrl@154D0000`, `GPIO_ALIVE`)

- Controller base: **`0x154D0000`**, size **`0x1000`** (`compatible = "google,zumapro-pinctrl"`)
- Exynos `bank_type_7` (ALIVE bank) register layout:
  - `CON`: `+0x00` (4 bits/pin)
  - `DAT`: `+0x04` (1 bit/pin; live pad state readable in both `INPUT=0x0` and `EINT=0xF` modes)
  - `PUD`: `+0x08` (4 bits/pin)
  - `DRV`: `+0x0C` (4 bits/pin)
- Bank offsets in `zumapro_pin_alive[]`:
  - **`gpa4`**: bank offset `0x80` (2 pins) → `GPA4DAT = 0x154D0084`
  - **`gpa6`**: bank offset `0xA0` (6 pins) → `GPA6DAT = 0x154D00A4`

| Button | Linux Keycode | Pin | `DAT` Physical Addr | Bit / Mask | Polarity | `readButtons` Output Bit |
|---|---|---|---|---|---|---|
| **Power** | `KEY_POWER` (116) | `gpa4-0` | `0x154D0084` | bit 0 (`0x01`) | Active-low (`0` = pressed, internal `PULL_UP`) | **bit 0 (`0x1`)** |
| **Volume Up** | `KEY_VOLUMEUP` (115) | `gpa6-2` | `0x154D00A4` | bit 2 (`0x04`) | Active-low (`0` = pressed, external pull-up) | **bit 1 (`0x2`)** |
| **Volume Down** | `KEY_VOLUMEDOWN` (114) | `gpa4-1` | `0x154D0084` | bit 1 (`0x02`) | Active-low (`0` = pressed, external pull-up) | **bit 2 (`0x4`)** |

> Polarity proof: in `zumapro-common.dtsi`, all three buttons specify `gpios = <&gpaX Y EXYNOS_PIN_FUNC_EINT>` where `EXYNOS_PIN_FUNC_EINT = 0xF` (`arch/arm64/boot/dts/exynos/exynos-pinctrl.h`). Linux's `of_gpio_simple_xlate` interprets bit 0 of cell 1 (`0xF & 1 == 1`) as `OF_GPIO_ACTIVE_LOW`, and `samsung_gpio_get` reads `(readl(base + bank_offset + 0x04) >> pin) & 1`.

### B. PMU Reboot Mode & PSCI Fastboot Reset

- PMU controller: `pmu_system_controller: system-controller@15460000` (`reg = <0x0 0x15460000 0x10000>`)
- Reboot command register: **`EXYNOS_PMU_SYSIP_DAT0` = offset `0x0810`** → physical address **`0x15460810`**
- Privileged write via EL3 monitor (`set_priv_reg` in `exynos-pd_el3.c`):
  - `x0` = `SMC_CMD_PRIV_REG` = **`0x82000504`**
  - `x1` = `0x15460810` (`pmu_alive_base + 0x0810`)
  - `x2` = `PRIV_REG_OPTION_WRITE` = **`1`**
  - `x3` = `REBOOT_MODE_BOOTLOADER` = **`0xFC`**
  - Fallback if `x0 != 0`: direct manifest-checked MMIO write `*(volatile uint32_t *)0x15460810 = 0xFC`
- `pon_reboot_mode` values (`pixel-zuma-reboot.c`):
  - `REBOOT_MODE_NORMAL = 0x00`
  - `REBOOT_MODE_FASTBOOT = 0xFA` (**userspace `fastbootd`**, NOT ABL!)
  - `REBOOT_MODE_BOOTLOADER = 0xFC` (**ABL Fastboot** — used by `rebootToFastboot`)
  - `REBOOT_MODE_RECOVERY = 0xFF`
- PSCI reset (`psci` node: `compatible = "arm,psci-1.0"`, `method = "smc"`):
  - Primary: **`PSCI_0_2_FN_SYSTEM_RESET` = `0x84000009`** (`smc #0`, matching `adb reboot bootloader` where Linux keeps `REBOOT_COLD` and calls `psci_sys_reset`)
  - Fallback (if `0x84000009` returns): **`PSCI_1_1_FN64_SYSTEM_RESET2` = `0xC4000012`** (`x1 = 0` = `PSCI_1_1_RESET_TYPE_SYSTEM_WARM_RESET`, `x2 = 0`)

---

## 4. Verified AOSP Source URLs (`android-gs-caimito-6.1-android15`)

1. **Komodo MP board DTS (includes `zumapro-caimito-common.dtsi`, zero `gpio_keys` overrides)**:
   - `https://android.googlesource.com/kernel/devices/google/caimito/+/android-gs-caimito-6.1-android15/dts/google/zumapro-komodo-mp.dts`
   - `https://android.googlesource.com/kernel/devices/google/caimito/+/android-gs-caimito-6.1-android15/dts/google/zumapro-caimito-common.dtsi`
2. **`gpio_keys` pin numbers (`gpa4-0` Power, `gpa4-1` VolDown, `gpa6-2` VolUp)**:
   - `https://android.googlesource.com/kernel/devices/google/zumapro/+/android-gs-caimito-6.1-android15/dts/zumapro-common.dtsi` (lines 18–63)
3. **`pinctrl@154D0000`, `pmu_system_controller@15460000`, `pixel-reboot` (`reboot-cmd-offset = <0x0810>`)**:
   - `https://android.googlesource.com/kernel/devices/google/zumapro/+/android-gs-caimito-6.1-android15/dts/zumapro.dtsi` (lines 247–250, 305–319, 503–510)
4. **PSCI 1.0 SMC method**:
   - `https://android.googlesource.com/kernel/devices/google/zumapro/+/android-gs-caimito-6.1-android15/dts/zumapro-cpu.dtsi` (lines 158–162)
5. **`zumapro_pin_alive[]` bank offsets (`gpa4 = 0x80`, `gpa6 = 0xA0`) & `bank_type_7` (`DAT = +0x04`)**:
   - `https://android.googlesource.com/kernel/google-modules/soc/gs/+/android-gs-caimito-6.1-android15/drivers/pinctrl/gs/pinctrl-gs.c` (lines 67–70, 417–430)
   - `https://android.googlesource.com/kernel/google-modules/soc/gs/+/android-gs-caimito-6.1-android15/drivers/pinctrl/gs/pinctrl-samsung.c` (lines 672–685, 1440–1441)
   - `https://android.googlesource.com/kernel/common/+/refs/heads/android14-6.1/arch/arm64/boot/dts/exynos/exynos-pinctrl.h` (`EXYNOS_PIN_FUNC_EINT = 0xf`)
6. **Tensor G4 Reboot Driver (`EXYNOS_PMU_SYSIP_DAT0 = 0x0810`, `REBOOT_MODE_BOOTLOADER = 0xFC`, `set_priv_reg`)**:
   - `https://android.googlesource.com/kernel/google-modules/power/reset/+/android-gs-caimito-6.1-android15/pixel-zuma-reboot.c` (lines 23–63)
   - `https://android.googlesource.com/kernel/google-modules/power/reset/+/android-gs-caimito-6.1-android15/Kbuild` (`CONFIG_SOC_ZUMA` -> `pixel-zuma-reboot.o`)
7. **EL3 Privileged Register SMC (`SMC_CMD_PRIV_REG = 0x82000504`, `PRIV_REG_OPTION_WRITE = 1`)**:
   - `https://android.googlesource.com/kernel/google-modules/soc/gs/+/android-gs-caimito-6.1-android15/drivers/soc/google/exynos-pd_el3.c` (lines 44–54)
   - `https://android.googlesource.com/kernel/google-modules/soc/gs/+/android-gs-caimito-6.1-android15/include/soc/google/exynos-el3_mon.h` (lines 21–23)
   - `https://android.googlesource.com/kernel/google-modules/soc/gs/+/android-gs-caimito-6.1-android15/include/linux/soc/samsung/exynos-smc.h` (line 45)
   - `https://android.googlesource.com/kernel/google-modules/soc/gs/+/android-gs-caimito-6.1-android15/drivers/soc/google/exynos-pmu-if.c` (lines 51–61)

---

## 5. Caveats & Hardware Notes

1. **PMU_ALIVE TZPC Protection**: On Tensor G4, `exynos-pmu-if.c` reads `PMU_ALIVE` via direct MMIO (`regmap_read`), but **writes** go through EL3 `SMC_CMD_PRIV_REG` (`0x82000504`) because `PMU_ALIVE` write access is TZPC-guarded at EL3. `rebootWithMode` tries `SMC_CMD_PRIV_REG` first and only falls back to direct `hwWrite32 0x15460810` if EL3 returns non-zero.
2. **MAX77779 Scratchpad (`GBMS_TAG_RSBM`)**: `pixel-zuma-reboot.c` also mirrors `val | BIT(31)` into MAX77779 scratchpad (`RSBM_ADDR = 0`) for surviving full PMIC cold power-offs. Across a PSCI reset (`0x84000009` / `0xC4000012`), `PMU_ALIVE` (`EXYNOS_PMU_SYSIP_DAT0`) stays powered and is read directly by ABL.
3. **Pin Mux State**: ABL already configures `gpa4-0`, `gpa4-1`, and `gpa6-2` as input/EINT with pull-ups for boot-time Fastboot combo detection, so `readButtons` intentionally performs **read-only** MMIO on `GPA4DAT` and `GPA6DAT` without perturbing `CON`/`PUD`.

---

## 6. Verification Performed

- Compiled `SiloGpio.lean` → `drivers/gpio/build/SiloGpio.c` via `lean -c` with **zero errors/warnings** and all 5 `decodeButtons` `decide` proofs checked.
- Verified **zero** `lean_nat*` / `lean_int*` / `lean_string*` symbols in `SiloGpio.c` and verified all MMIO/SMC addresses are inlined as compile-time integer literals (zero reliance on `initialize_*`).
- Cross-compiled `SiloGpio.c` → `drivers/gpio/build/SiloGpio.o` (`--target=aarch64-unknown-none-elf -ffreestanding -nostdinc -I ../../include`) with zero errors; `nm -u` shows only `el2_hw_read32`, `el2_hw_write32`, `el2_smc4` (plus GC-stripped `initialize_Init`, `lean_alloc_ctor`, `lean_dec_ref`).
