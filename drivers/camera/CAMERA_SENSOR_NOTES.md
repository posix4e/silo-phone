# SiloCameraSensor — Pure-Lean `Sony IMX858` (Front 42 MP `0x0858`) & `Samsung S5KGNK` (Rear 50 MP `0x08EF`) MIPI CSI-2 Streaming & Color-Bar Driver

Pure Lean 4 (zero Linux, zero `Nat`/`Int`/`String` runtime symbols, zero heap allocations, zero changes to `include/lean/lean.h`, **zero new C externs**, **zero new `mmio_window_allowed()` entries**) MIPI CCS/SMIA streaming & hardware test-pattern driver for the Google Pixel 9 Pro XL (`komodo`) cameras.

Verified verbatim against AOSP `android-gs-caimito-6.1-android16` `devices/google/caimito/dts/zuma-komodo-camera.dtsi`:
- **Rear 50 MP `Samsung S5KGNK`** (`sensorSel = 0`, `sensor-boitata`): `hsi2c_5@0x108C0000` (`addr=0x3D`), `reg-addr-bitwidth = <16>`, `reg-value-bitwidth = <16>`, `CIS_CLK3` (`24.576 MHz` = `0x1893` 8.8 fixed point), live Chip ID `0x0000 = 0x08EF`.
- **Front 42 MP `Sony IMX858`** (`sensorSel = 1`, `sensor-taotie-front`): `hsi2c_3@0x108A0000` (`addr=0x1A`), `reg-addr-bitwidth = <16>`, `reg-value-bitwidth = <8>`, `CIS_CLK1` (`24.576 MHz` = `0x1893` 8.8 fixed point), live Chip ID `0x0016 = 0x0858`.

---

## 1. Verification Summary

- **Lean Compiler:** `lean -c` (`lean4-secret-handles`) → **0 errors, 0 warnings**.
- **AArch64 Cross-Compile & Freestanding Link (`ld64.lld -pie -nostdlib --gc-sections`):**
  - Linked all **5** exported `silo_cam_sensor_*` functions into a **6.7 KiB** standalone ARM64 ELF using **ONLY** `el2_hw_read32`, `el2_hw_write32`, and `el2_delay_ms`.
  - **0 `Nat`/`Int`/`String`/`Array`/`alloc_object` symbols** in `SiloCameraSensor.o`; **0 `lean_*` runtime symbols** in linked ELF; **0 `lean.h` changes**; **0 new C externs**; **0 new MMIO windows** (uses always-on `hsi2c_3@0x108A0000` & `hsi2c_5@0x108C0000` already allowed).
- **Kernel-Checked `decide` Proofs (3 suites in `SiloCameraSensor.lean`):**
  1. `ccs_smia_registers_and_exck_freq_verified` — CCS/SMIA register addresses & exact `24.576 MHz` 8.8 fixed-point `EXCK_FREQ = 0x1893` (`24 = 0x18`, `round(0.576 * 256) = 147 = 0x93`), D-PHY 4-lane (`0x02`/`0x03`), `RAW10 (0x0A0A)`.
  2. `sensor_stream_return_packing_exact` — Exact bit-field packing of `silo_cam_sensor_start_stream` & `silo_cam_sensor_probe_info`.
  3. `sensor_bus_and_pattern_invariants_verified` — Strict mapping to always-on `hsi2c_5`/`hsi2c_3` (never `0x1Cxxxxxx`), `0x3D`/`0x1A` addresses, `640×480` preview geometry (`375 KiB` RAW10/frame), and test-pattern selectors (`0 = live`, `2 = color bars`).
- **Host C Mock Exynos HSI2C Smoke Test (compiled `SiloCameraSensor.c`):** **4/4 PASS** (live probe on both `IMX858=0x0858` & `S5KGNK=0x08EF`, `STREAM_ON` + `FRAME_COUNT` tick verification + `EXCK_FREQ=0x1893` + 4-lane D-PHY + color-bar pattern `2`, live `set_pattern(2 <-> 0)` toggle, and clean `SW_STANDBY` `stop_stream`).

---

## 2. Drop-In Integration Guide for `@integrator`

### A. `build_pixel.sh` (3 lines)
```bash
"$LEAN_UNIFIED" -c build/SiloCameraSensor.c drivers/camera/SiloCameraSensor.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloCameraSensor.o build/SiloCameraSensor.c
# Add build/SiloCameraSensor.o to the $LD link command!
```

### B. `pixel_main.c` — Extern Prototypes (All 5 Exports, 0 New C Externs!)
```c
/* Exported from drivers/camera/SiloCameraSensor.lean (sensorSel: 0=Rear S5KGNK, 1=Front IMX858) */
extern uint64_t silo_cam_sensor_probe_info(uint32_t sensorSel);
extern uint64_t silo_cam_sensor_start_stream(uint32_t sensorSel, uint32_t testPattern);
extern uint32_t silo_cam_sensor_stop_stream(uint32_t sensorSel);
extern uint32_t silo_cam_sensor_set_pattern(uint32_t sensorSel, uint32_t patMode);
extern uint64_t silo_cam_sensor_read_reg(uint32_t sensorSel, uint32_t reg16, uint32_t widthBytes);
```

### C. Recommended Live Bring-Up Sequence (Paired with `SiloCameraHw`, `SiloCameraCsis`, `SiloCameraDebayer`)
```c
/* 1. Power on rails + SLG51002 + CIS_CLK + sensor resets (already proven live on silicon!): */
(void)silo_cam_hw_acpm_enable_rails();
(void)silo_cam_hw_slg51002_init();
(void)silo_cam_hw_probe_sensors();

/* 2. Inspect live CCS/SMIA sensor status before streaming: */
uint64_t info_f = silo_cam_sensor_probe_info(1u); /* Front IMX858: modelId=(info>>16)&0xFFFF */
uint64_t info_r = silo_cam_sensor_probe_info(0u); /* Rear S5KGNK */

/* 3. Power up CSIS/D-PHY/WDMA (SiloCameraCsis) for 640x480 RAW10 into 0x84600000, THEN start sensor: */
uint64_t st = silo_cam_sensor_start_stream(1u /* Front IMX858 */, 2u /* 2=Color Bars, 0=Live */);
/* streaming = (st >> 63); fcAfter = (st >> 48) & 0xFF; fcBefore = (st >> 40) & 0xFF;
   modeSel = (st >> 32) & 0xFF; outW = (st >> 16) & 0xFFFF; outH = st & 0xFFFF; */

/* 4. Live toggle between hardware color bars (2) and real scene light (0): */
(void)silo_cam_sensor_set_pattern(1u, 0u);

/* 5. Clean teardown before leaving CAM tab or calling 'C' (silo_cam_hw_power_off): */
(void)silo_cam_sensor_stop_stream(1u);
```
