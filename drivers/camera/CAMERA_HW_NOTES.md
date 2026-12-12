# SiloCameraHw — Pure-Lean Pixel 9 Pro XL (`komodo`) Real Camera Sensor Power-On, `hsi2c_3/4/5` Scanner & Live Chip-ID Reader (Track C2 + Track C3)

Pure Lean 4 (zero Linux, zero `Nat`/`Int`/`String` runtime symbols, zero heap allocations, zero new C externs, zero changes to `include/lean/lean.h`) bare-metal camera power-up (`S2MPG15` + `S2MPG14` ACPM rails → `SLG51002@0x75` Camera PMIC → `CMU_TOP` `CIS_CLK` MCLK → `XRESET#` release), 7-bit I2C bus scanner (`silo_cam_hw_i2c_scan`), and live 16-bit sensor Chip-ID reader for **Rear 50 MP Wide (`GNK` / `sensor-boitata` @ `0x3D`)** and **Front 42 MP (`Taotie` @ `0x1A`)**.

Verified verbatim against AOSP `android-gs-caimito-6.1-android16`:
- `kernel/devices/google/caimito/dts/zuma-komodo-camera.dtsi`
- `kernel/devices/google/caimito/dts/zuma-caimito-camera-pmic.dtsi`
- `kernel/devices/google/zumapro/dts/zumapro-usi.dtsi` & `zumapro-pinctrl.dtsi`
- `kernel/google-modules/soc/gs/include/linux/mfd/samsung/{s2mpg15-register.h,s2mpg14-register.h}`
- `kernel/google-modules/soc/gs/drivers/mfd/s2mpg1415-gpio.c`
- `kernel/google-modules/soc/gs/include/linux/mfd/slg51002.h`, `drivers/mfd/slg51002-core.c`, `drivers/regulator/slg51002-regulator.c`
- `kernel/google-modules/soc/gs/drivers/soc/google/cal-if/zuma/{cmucal-sfr.c,cmucal-node.c}`
- `kernel/google-modules/soc/gs/drivers/pinctrl/gs/pinctrl-gs.c`

---

## 1. Track C3 Root-Cause Fixes (Why `SLG51002` / `GNK` / `Taotie` Returned `0` in `#76`)

1. **Primary Bug (All 3 Camera Buses Disconnected from Pins!):** In `zumapro-pinctrl.dtsi`, EVERY `BLK_PERIC0` camera I2C bus (`hsi2c1_bus..hsi2c5_bus`: `gpp2/4/6/8/10` pins `0, 1`) uses **`EXYNOS_PIN_FUNC_3` (`0x33`)** + `EXYNOS_PIN_PULL_NONE` (`pud[7:0] = 0`, external board pull-ups) — NOT `EXYNOS_PIN_FUNC_2` (`0x22`)! Track C2 wrote `0x22` on `gpp6`, `gpp8`, and `gpp10`, so none of `hsi2c_3/4/5` were muxed onto the external SDA/SCL pins.
2. **`SLG51002` CS Wake Settle (`slg51002-core.c:685`):** `SLG51002` datasheet turn-on time from `CS HIGH` (`S2MPG15_GPIO0`) to I2C Ready is **10 ms** (`SLEEP_10000_USEC`); raised delay from `5 ms` → **`12 ms`**.
3. **`SLG51002` Chip-ID Order, LDO4/5 VSELs & `SW_TEST_MODE` (`slg51002-core.c:251-294,504`, `slg51002-regulator.c:80-88`):**
   - `PATN_ID_B0..B2` (`0x1105..0x1107`) packs as `(B2 << 16) | (B1 << 8) | B0` (`REVISION_AA = 0xAFDA01`, `REVISION_AB = 0xB13103`).
   - Added `LDO4_VSEL (0x2500) = 0xAF` (2.95 V) and `LDO5_VSEL (0x2700) = 0xAA` (2.90 V) alongside `LDO1_VSEL (0x2000) = 0x69` (2.25 V) per `zuma-komodo-camera.dtsi:14-39`.
   - Added `SW_TEST_MODE` unlock (`0x111A..0x111D <- 0x45, 0x53, 0x54, 0x4D` `"ESTM"`, exit `0x1119 <- 0x00`) around `GPIO1_CTRL (0x1710)` & `GPIO2_CTRL (0x1711)` when `chip_id != 0xB13103`.
4. **Sensor Boot Sequence & Sony/Samsung Dual Chip-ID Register (`zuma-komodo-camera.dtsi:339-415,619-721`):**
   - Release `RCAM_RST_L` (`gpp10-2`) & `FCAM_RST_L` (`gpp6-2`, strictly preserving `gpp6-3` audio amp reset!) → enable `CIS_CLK3` (`gpp9-0`) & `CIS_CLK1` (`gpp5-0`) @ 24.576 MHz (`OSCCLK_CMU` parent 0) → wait **12 ms** (`>= 9000 us` in `rear_main_camera_power_seq`).
   - Probe Rear `GNK@0x3D` (`hsi2c_5`) at `0x0000` (Samsung S5K, fallback `0x0016`) and Front `Taotie@0x1A` (`hsi2c_3`) at **`0x0016`** (Sony IMX 16-bit Model ID!) with fallback to `0x0000` (Samsung S5K).
5. **Bus Recovery After NACK (`samsung,reset-before-trans;`) + New `silo_cam_hw_i2c_scan`:**
   - Every NACK cleanly soft-resets and re-initializes the HSI2C controller (`i2cInitBus`), preventing stuck states during bus scans or fallback reads.
   - New `@[export silo_cam_hw_i2c_scan] (busBase : UInt64) : BaseIO UInt64` scans 7-bit addresses `0x08..0x77` on any allowed `BLK_PERIC0` camera bus (`hsi2c_3/4/5` auto-configured with `FUNC_3` + clocks) and returns `(count << 56) | (addr3 << 40) | (addr2 << 32) | (addr1 << 24) | (addr0 << 16) | lastIntStat`.
   - Expected live ACKs on `komodo` once rails are up: `hsi2c_4` → `{0x75 (SLG51002), 0x77 (RT6160)}`, `hsi2c_5` → `{0x24 (EEPROM), 0x3D (Rear GNK)}`, `hsi2c_3` → `{0x1A (Front Taotie), 0x51 (EEPROM)}`.

---

## 2. Verification Summary

- **Compiler:** `lean -c` (`lean4-secret-handles`) + freestanding AArch64 `clang -I include -DNDEBUG -Werror=implicit-function-declaration` → **0 errors, 0 warnings**.
- **Freestanding Link & Symbol Audit (`ld64.lld -pie -nostdlib --gc-sections`):**
  - Linked all **6** exported `silo_cam_hw_*` functions into a **12 KiB** standalone ARM64 ELF using **ONLY existing externs** (`el2_hw_read32`, `el2_hw_write32`, `el2_delay_ms`).
  - **0 `Nat`/`Int`/`String` runtime symbols**, **0 `lean_alloc_ctor`/`lean_dec_ref`/heap calls**, **0 `lean.h` changes**, **0 new C externs**.
- **Host End-to-End Smoke Test:** Verified `FUNC_3 (0x33)` + `PULL_NONE` on `gpp6/8/10`, strict preservation of `gpp6-3` (`CS35L41` audio reset), `silo_cam_hw_i2c_scan` discovering `{0x75,0x77}`, `{0x24,0x3D}`, `{0x1A,0x51}`, `silo_cam_hw_slg51002_init() = 0x80b1310300000319`, and `silo_cam_hw_probe_sensors() = 0x80033100858008e1`.
- **Kernel-Checked `decide` Proof Bundles (3 theorems):**
  1. `s2mpg15_acpm_speedy_commands_exact`
  2. `slg51002_register_map_and_vsel_exact` (including `LDO1/4/5` VSELs `0x69`/`0xAF`/`0xAA`, `SW_TEST_MODE`, and `packI2cScanResult`)
  3. `camera_hw_serror_safe_and_gpp6_preserves_audio` (including `hsi2cPeric0SetFunc3Con` = `0x33` + `hsi2cPeric0ClearPud01` strictly preserving `gpp6-3`!)

---

## 3. Verified `BLK_PERIC0` Camera Clock & Pinmux Map (`komodo`)

All verified verbatim against `cmucal-sfr.c`, `zumapro-usi.dtsi`, `zumapro-pinctrl.dtsi`, and `pinctrl-gs.c`:

| Bus | Base Addr | `SYSREG_PERIC0` | Pins (`GPIO_PERIC0`) | Pinmux | `CMU_PERIC0` MUX / DIV / IP / P / RST / QCH | Devices |
|---|---:|---:|---|---|---|----|
| `hsi2c_3` | `0x108A0000` | `0x10821008 = 4` | `gpp6-0/1` (`0x108400C0/C8`) | **`FUNC_3` (`0x33`)**, `PUD=0` | `0x670 / 0x1818 / 0x2080 / 0x2084 / 0x20D8 / 0x307C` | Front 42 MP `Taotie@0x1A`, EEPROM `0x51` |
| `hsi2c_4` | `0x108B0000` | `0x1082100C = 4` | `gpp8-0/1` (`0x10840100/08`) | **`FUNC_3` (`0x33`)**, `PUD=0` | `0x680 / 0x181C / 0x2088 / 0x208C / 0x20DC / 0x3080` | `SLG51002@0x75`, `RT6160@0x77` |
| `hsi2c_5` | `0x108C0000` | `0x10821010 = 4` | `gpp10-0/1` (`0x10840140/48`) | **`FUNC_3` (`0x33`)**, `PUD=0` | `0x690 / 0x1820 / 0x2090 / 0x2094 / 0x20E0 / 0x3084` | Rear 50 MP `GNK@0x3D`, EEPROM `0x24` |

---

## 4. Drop-In Integration Guide for `@integrator` (`pixel_main.c`)

- **ZERO new `mmio_window_allowed()` entries needed for `hsi2c_3/4/5`!** (`0x10800000..3FFC`, `0x10821000..1FFC`, `0x10840000..0FFC`, `0x108A0000..0FFC`, `0x108B0000..0FFC`, `0x108C0000..0FFC`, `0x26041000..3FFC` are ALL already allowlisted in `pixel_main.c`! Optional: `0x10880000..0FFC` / `0x10890000..0FFC` only if later scanning Rear Tele `hsi2c_1` / Ultrawide `hsi2c_2`.)

### All 6 Exported C Prototypes (0 New C Externs!)
```c
extern uint64_t silo_cam_hw_acpm_enable_rails(void);
extern uint64_t silo_cam_hw_slg51002_init(void);
extern uint64_t silo_cam_hw_read_sensor16(uint64_t hsi2cBase, uint32_t addr7, uint32_t reg16);
extern uint64_t silo_cam_hw_probe_sensors(void);
extern uint64_t silo_cam_hw_i2c_scan(uint64_t busBase);
extern void *   silo_cam_hw_power_off(void);
```

### Updated `'c'` Command Diagnostic Hook (`pixel_main.c`)
```c
    } else if (b == 'c') {
        uint64_t pmic_r = silo_cam_hw_acpm_enable_rails();
        uint64_t scan4  = silo_cam_hw_i2c_scan(0x108B0000ULL); /* hsi2c_4: expect 0x75, 0x77 */
        uint64_t slg_r  = silo_cam_hw_slg51002_init();
        uint64_t sens_r = silo_cam_hw_probe_sensors();
        uint64_t scan5  = silo_cam_hw_i2c_scan(0x108C0000ULL); /* hsi2c_5: expect 0x24, 0x3D */
        uint64_t scan3  = silo_cam_hw_i2c_scan(0x108A0000ULL); /* hsi2c_3: expect 0x1A, 0x51 */
        cam_sid = sens_r;
        usb_push_str("CAM HW ON: S2MPG15="); usb_push_hex64(pmic_r);
        usb_push_str(" SLG51002="); usb_push_hex64(slg_r);
        usb_push_str(" SENSORS="); usb_push_hex64(sens_r);
        usb_push_str(" SLG16="); usb_push_hex64((sens_r >> 40) & 0xFFFFULL);
        usb_push_str(" FRONT="); usb_push_hex64((sens_r >> 20) & 0xFFFFULL);
        usb_push_str(" REAR="); usb_push_hex64(sens_r & 0xFFFFULL);
        usb_push_str(" SCAN4="); usb_push_hex64(scan4);
        usb_push_str(" SCAN5="); usb_push_hex64(scan5);
        usb_push_str(" SCAN3="); usb_push_hex64(scan3);
        usb_push_str("\n");
        if (active_app == 2u) ui_need_redraw = 1;
    }
```
