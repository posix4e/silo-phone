# Silo EL2 Camera `FLIP` Bring-Up Notes (Track A: Rear Ultra-Wide `IMX858`, Track B: Rear Main `S5KGNK` Audit)

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`, zero Linux, freestanding Pure-Lean 4).
Zero new C externs, zero `include/lean/lean.h` changes, zero `Nat`/`Int`/`String`/heap runtime symbols, zero `lean_uint64_mul`/`lean_uint64_div`.

---

## 1. Track A — Rear Ultra-Wide (`sensor-taotie-uw`, Sony `IMX858`, `sensorSel = 2`)

Front Selfie (`sensor-taotie-front`, `hsi2c_3 0x1A`) already streams live 1920×1080 3-trio C-PHY v1.2 on `CSIS6` (`writeImx858TaotieMode4`). Rear Ultra-Wide (`sensor-taotie-uw`, 48 MP @ `hsi2c_2 0x10890000`, `addr = 0x1A`) uses the **exact same Sony IMX858 (`taotie`) silicon**, enabling a working rear camera `FLIP` while Rear Main `S5KGNK` awaits full indirect T&P sequences.

### Hardware Map & Verification Status

| Item | Value | Source / Verification Status |
|---|---|---|
| Sensor node / silicon | `sensor-taotie-uw` (`Sony IMX858`, Model ID `0x0016 = 0x0858`, `16b addr / 8b val`) | `CAMERA_NOTES.md:25`, `zuma-komodo-camera.dtsi` |
| HSI2C bus / slave | `hsi2c_2 @ 0x10890000`, 7-bit addr `0x1A` (companion `eeprom@0x50`, `act@0x0F`) | Verified (`SiloCameraHw.lean:89`, `SiloCamera.lean:67,75`, `CAMERA_NOTES.md:25`) |
| I2C pinmux | `gpp4-0/1` (`0x10840080`), **`EXYNOS_PIN_FUNC_3 (0x33)` + `PULL_NONE`** | Verified (`SiloCameraHw.lean:8`, `CAMERA_HW_NOTES.md:19`) |
| Reset GPIO | `gpp4-2` (`0x10840080/84`), strict bit-2 RMW preserving `gpp4-0/1` & `gpp4-3..7` | Verified (`CAMERA_NOTES.md:25`); `gpp6-3` audio amp reset untouched |
| `SLG51002` rails | `MATRIX_CONF_A (0x110D) = 0x3B` (`LDO1\|LDO2\|LDO4\|LDO5\|LDO6`) | **Live-verified on silicon (`#27`, `#29`)**: `LDO2` (2.85 V) + `LDO6` (1.15 V) factory OTP defaults power `taotie-uw` rock-solid with ZERO VSEL writes! `LDO3/LDO7` (Tele) remain OFF |
| `SLG51002` `LDO2`/`LDO6` VSEL regs | **Not needed (OTP defaults verified live)** | Zero VSEL writes required for `LDO2`/`LDO6` (`0x0F`, `0x1A`, `0x50` all ACK + full 1080p streaming) |
| `CMU_PERIC0` USI2 | `MUX=0x10800660`, `DIV=0x10801814`, `IP=0x10802078`, `P=0x1080207C`, `RST=0x108020D4`, `QCH=0x10803078` | **Live-verified on silicon (`#27`)**: `SCAN2=0x030000501a0f0401`, `UW=0xc000000000160858` |
| `SYSREG_PERIC0` USI2 | `0x10821004` (`USI_I2C_SW_CONF = 0x4`) | **Live-verified on silicon (`#27`)** |
| `CMU_TOP` `CIS_CLK0` (`MCLK1`) | `MUX=0x26041010`, `DIV=0x26041810`, `GAT=0x26042038`, `QCH=0x26043004` (`VCLK_QCH_DIS=0x6`) | **Live-verified on silicon (`#27`)**: `MCLK=0x8030000000020006` |
| MCLK pin | `gpp3-0` (`0x10840060`), `FUNC_2`, `PULL_NONE`, `ZUMA_PIN_DRV_X3 (0x2)` | **Live-verified on silicon (`#27`)** |
| `CSIS` PHY index | **`CSIS1 @ 0x1C050000` (`LOCH1 @ 0x1C320800`)** | **Live-verified & locked (`decodeSensorSelPort 2 = 1`, `#27`, `#29`)**: `init=0x5c61096000f10801`, `FSFE=0x0303`, `FCNT=3`, zero `SOT_HS`/`SOT_SYNC`/`CRC`/`ECC`, `2,073,600/2,073,600` non-zero pixels! |

### Live Silicon Verification Results (`#27`, `#29`)
- `CAM HW ON`: `UW=0xc000000000160858` (`IMX858 0x0858` ACK on `hsi2c_2 0x1A`), `SCAN2=0x030000501a0f0401` (`0x0F`, `0x1A`, `0x50` all ACK).
- `cam_ctl.py --scan-uw`: `MCLK=0x8030000000020006`, `streaming=1 mode=1 FC: 0xff -> 0x01 1920x1080 RAW10`, exact port **`CSIS1 (0x1C050000)`**, `PHY=0x81 (CLK=LP11, DAT_HS=[012])`, `FSFE=0x0303`, `FCNT=3`, `INT0=0x0048` (`ERR_WRONG_CFG|bit6`, zero `SOT_HS`/`SOT_SYNC`/`CRC`/`ECC`).
- `cam_ctl.py --rear-uw --save-png /tmp/uw_live.png`: **`2,592,000 / 2,592,000 B`** (`1,024,960 B` RGB24 PNG, `bayer=rggb`), `min=57 max=849 mean=67.36 stddev=33.71 nonzero=2073600/2073600 (100%) p1=61 p50=66 p99=71 ped=61`.
- Fixed `camCsisPollFrame` to read `LOCH[idx] + 0x24` (`LOCH1` for `CSIS1`, `LOCH6` for `CSIS6`) instead of hardcoded `LOCH0 + 0x24`, and locked `decodeSensorSelPort 2 = 1`.

---

## 2. Exported C Prototypes (Modified Modules Only)

All existing exports remain 100% ABI-compatible. Two new exports were added (44 total across `SiloCameraHw` + `SiloCameraSensor` + `SiloCameraCsis`):

```c
/* drivers/camera/SiloCameraHw.lean (7 exports; +1 new) */
extern uint64_t silo_cam_hw_acpm_enable_rails(void);
extern uint64_t silo_cam_hw_slg51002_init(void);          /* MATRIX_CONF_A=0x3B -> 0x80B131030000033B */
extern uint64_t silo_cam_hw_read_sensor16(uint64_t hsi2cBase, uint32_t addr7, uint32_t reg16);
extern uint64_t silo_cam_hw_probe_sensors(void);          /* Legacy layout preserved (Rear GNK + Front IMX858 + SLG16) */
extern uint64_t silo_cam_hw_probe_uw(void);               /* NEW: (ok<<63)|(isSony<<62)|(reg<<16)|chipId for hsi2c_2 0x1A */
extern uint64_t silo_cam_hw_i2c_scan(uint64_t busBase);   /* Now auto-configures hsi2c_2 as well as hsi2c_3/4/5 */
extern lean_obj_res silo_cam_hw_power_off(void);          /* Now disables CIS_CLK0/gpp3-0 & asserts gpp4-2 low; preserves gpp6-3 */

/* drivers/camera/SiloCameraSensor.lean (20 exports; all 9 sensor functions now accept sensorSel = 2!) */
/* sensorSel: 0 = Rear S5KGNK (hsi2c_5 0x3D), 1 = Front IMX858 (hsi2c_3 0x1A), 2 = Rear UW IMX858 (hsi2c_2 0x1A) */
extern uint64_t silo_cam_sensor_enable_mclk(uint32_t sensorSel);      /* sel=2 -> CIS_CLK0 / gpp3-0 */
extern uint64_t silo_cam_sensor_probe_info(uint32_t sensorSel);
extern uint64_t silo_cam_sensor_start_stream(uint32_t sensorSel, uint32_t patFlags); /* sel=2, 0xB0 -> MODE_4 1080p C-PHY */
extern uint32_t silo_cam_sensor_stop_stream(uint32_t sensorSel);
extern uint32_t silo_cam_sensor_set_pattern(uint32_t sensorSel, uint32_t patMode);
extern uint64_t silo_cam_sensor_read_reg(uint32_t sensorSel, uint32_t reg16, uint32_t widthBytes);
extern uint32_t silo_cam_sensor_write_reg(uint32_t sensorSel, uint32_t reg16, uint32_t val16, uint32_t widthBytes);
extern uint64_t silo_cam_sensor_dump_mipi_regs(uint32_t sensorSel);
extern uint32_t silo_cam_sensor_set_cphy_timing(uint32_t sensorSel, uint32_t autoMode,
                                                uint32_t t3Prebegin, uint32_t t3Prepare);

/* drivers/camera/SiloCameraCsis.lean (17 exports; +1 new) */
/* Fixes: CSIS4 (Group 1, rstMask 0x1C) & CSIS8 (Group 2, rstMask 0x1A0) coherent combo init;
 *        CSIS_CORE LOCH + 0x008C routes actual `idx <<< 24 | 0x200` (fixing CSIS7/8 on LOCH0!). */
extern uint64_t silo_cam_csis_scan_all9_cphy(uint32_t startPort); /* NEW: 0,4,8 C-PHY-aware 9-port scan */
```

---

## 3. Exact `pixel_main.c` Wiring Spec for `@integrator`

### A. `mmio_window_allowed()` (`pixel_main.c:3754`)
Add a single line right before `0x108A0000` (`CMU_PERIC0 0x10800000..3FFC`, `SYSREG_PERIC0 0x10821000..1FFC`, `GPIO_PERIC0 0x10840000..0FFC`, and `CMU_TOP 0x26041000..3FFC` are already allowlisted!):
```c
    if (addr >= 0x10890000ULL && addr <= 0x10890FFCULL) return 1; /* Camera hsi2c_2 (Rear UW taotie-uw) */
```

### B. Extern Declaration (`pixel_main.c:438` & `454`)
```c
extern uint64_t silo_cam_hw_probe_uw(void);
extern uint64_t silo_cam_csis_scan_all9_cphy(uint32_t startPort);
```

### C. `cam_live_enter()` / `cam_live_leave()` / Blit & EV (`pixel_main.c:12412, 12820, 13069, 13163..13288, 17276`)
1. Track UW port & ID:
   ```c
   static uint32_t g_cam_uw_id   = 0u;
   static uint32_t g_cam_uw_port = 0xFFu; /* Filled by first live scan_all9_cphy, or hardcode after Phase C! */
   ```
2. Helper predicate: `int is_imx = (g_cam_sensor_sel == 1u || g_cam_sensor_sel == 2u);`
   - `cam_live_enter` (`pixel_main.c:13164`): allow `g_cam_sensor_sel = (sensor_sel <= 2u) ? sensor_sel : 1u;`
   - Probe UW (`pixel_main.c:13180`): `uint64_t uw_r = silo_cam_hw_probe_uw(); if (uw_r >> 63) g_cam_uw_id = (uint32_t)(uw_r & 0xFFFFu);`
   - Enable MCLK (`pixel_main.c:13190`): also call `(void)silo_cam_sensor_enable_mclk(2u);`
   - Target port (`pixel_main.c:13193`):
     - `sel == 1u -> 6u` (Front IMX858)
     - `sel == 0u -> 0u` (Rear S5KGNK)
     - `sel == 2u -> (g_cam_uw_port <= 8u) ? g_cam_uw_port : 0u` (and after `start_stream(2u, 0xB0u)`, if `g_cam_uw_port > 8u`, run `silo_cam_csis_scan_all9_cphy(0/4/8)` with `sel=1` stopped to auto-lock `g_cam_uw_port`!)
   - Dimensions (`pixel_main.c:13207-13208, 13281-13282, 17346`): `(is_imx && (g_cam_test_pat & 0x10u)) ? 1920u : 640u` (and `1080u : 480u`).
   - Leave (`pixel_main.c:13241`): also call `(void)silo_cam_sensor_stop_stream(2u);`
   - EV (`pixel_main.c:12820`): apply to `g_cam_sensor_sel` when `g_cam_sensor_sel == 1u || g_cam_sensor_sel == 2u`.
   - Top strip label (`pixel_main.c:13069`): `sel==1 ? "FRONT 1080P" : (sel==2 ? "REAR UW 1080P" : "REAR 640P")`.
   - Portrait rotation (`pixel_main.c:17283`): non-mirrored upright (`rot_mode = 1u`) for Rear UW (`sel == 2u`), mirrored (`0u`) for Front (`sel == 1u`).
3. **`FLIP` button (`pixel_main.c:17276-17292`)**:
   ```c
   g_cam_sensor_sel    = (g_cam_sensor_sel == 1u) ? 2u : 1u; /* Front IMX858 <-> Rear UW IMX858 */
   g_cam_test_pat      = 0xB0u; /* Golden 1080p 3T C-PHY AUTO 393M */
   g_cam_rot_mode      = (g_cam_sensor_sel == 1u) ? 0u : 1u; /* Front mirrored, Rear UW upright */
   ```
   *(Keep Rear Main `S5KGNK sel=0` reachable via `cam_ctl.py --stream rear` while Track B progresses.)*

### D. `SCM1` Dispatch (`pixel_main.c:13442-13521`)
1. `CM_CMD_STREAM` (`13452`): widen `uint32_t sel = arg0 & 0x3u; if (sel > 2u) return;` and map `p_use = (sel == 1u) ? 6u : ((sel == 2u) ? ((g_cam_uw_port <= 8u) ? g_cam_uw_port : 0u) : 0u);`. When `sel == 2u` and `!stop` and `g_cam_uw_port > 8u`, call `silo_cam_csis_scan_all9_cphy(0/4/8)` after `start_stream(2u, pat)` to detect and latch the live Rear UW port (and pass `port` into `cam_csis_mode_sel(p_use, pat)` + `wdma_arm`!).
2. `CM_CMD_REG_RD` (`13503`) & `CM_CMD_REG_WR` (`13513`): widen `uint32_t sel = arg0 & 0x3u; if (sel > 2u) return;` so `cam_ctl.py --reg-rd uw 0x0016 2` works live.
3. Optional `CM_CMD_PROBE` (`13445`): keep 48 B layout compatible; log `uw_r` and `scan2 = silo_cam_hw_i2c_scan(0x10890000ULL)` on USB serial `'c'` command.

---

## 4. Phase C Live Bring-Up Runbook

```bash
# 1. Probe Rear UW Chip ID on hsi2c_2 0x1A (expect model=0x0858)
python3 drivers/camera/cam_ctl.py --reg-rd uw 0x0016 2

# 2. Stop Front IMX858, stream Rear UW IMX858 (1080p 3T C-PHY 0xB0), scan all 9 CSIS0..8 ports
python3 drivers/camera/cam_ctl.py --scan-uw

# 3. Once physical CSIS port is confirmed & latched, capture a live Rear UW PNG (adjust --bayer if needed)
python3 drivers/camera/cam_ctl.py --rear-uw --save-png /tmp/uw_live.png
```

---

## 5. Track B — Read-Only `S5KGNK` (`sensor-boitata` @ `hsi2c_5 0x3D`) Investigation

### Findings from `vendor_a` & `com.google.pixel.camera.hal.apex` (`#16`, `#21`)
- `vendor_a:/etc/camera/` and `vendor_a:/lib64/*cam*/*lyric*` do **not** exist directly.
- All Pixel 9 Pro XL camera HAL binaries and tuning trees reside inside **`vendor_a:/apex/com.google.pixel.camera.hal.apex`** (ino `15`, `303,616,000 B`, uncompressed ext4 `apex_payload.img` at offset `0x1000`):
  - `apex:/lib64/liblyric_base.so` (ino `260`, `1,451,704 B`, extracted to `/tmp/silo_cam_ext/liblyric_base.so`): **0 hits** for `taotie|boitata|s5kgnk|imx858|csis|slg51002|hsi2c|cis_clk|gpp`.
  - `apex:/lib64/libgooglecamerahal.so` (ino `246`, `335,424 B`): Android HAL wrapper.
  - `apex:/etc/lib64/camera/`: contains ISP/3A protobuf tuning trees (`komodo_rear_boitata_normal*.binarypb`, `komodo_rear_taotie_wide*.binarypb`, `komodo_front_taotie_normal*.binarypb`: `BlcStaticParam`, `ByrDnsStaticParam`, `DmscStaticParam`, `DpcStaticParam` — **not** I2C sensor init tables).
  - **`apex:/lib64/liblyric_hwl.so` (ino `261`, `22,990,872 B`, depth=1)**: the actual location of the `S5KGNK` (`sensor-boitata`) hardware sensor mode tables and ISPFE `CSIS_CORE`/`LOCH` sequences.
  - `vendor_dlkm_a:/lib/modules/lwis.ko` (ino `55`, `568,393 B`): kernel LWIS transport driver (no per-sensor register tables).
  - `vendor_dlkm_a:/lib/modules/pinctrl-slg51002.ko` (ino `74`, `24,889 B`, extracted): GPIO1..4 only — no `LDO` VSEL registers.

### What Is Required for Live `S5KGNK` (50 MP Rear Main) Streaming
1. **Extract `S5KGNK` (`boitata`) indirect T&P table from `apex:/lib64/liblyric_hwl.so`** (not dumped in Phase A due to 23 MB USB transfer time; can be streamed or scanned offline once extracted via GPT/APEX reader):
   - Samsung ISOCELL `S5KGNK` (`reg-addr-bitwidth=16`, `reg-value-bitwidth=16`) replaces the current ~20-reg SMIA stub (`SiloCameraSensor.lean:1088-1117`) with indirect SRAM/T&P page programming:
     - `0xFCFC` page unlock (`0x4000` / `0x2000` / `0x2001`)
     - `0x6028` = indirect write page (`uint16_t BE`)
     - `0x602A` = indirect write address pointer (`uint16_t BE`)
     - `0x6F12` = auto-incrementing 16-bit BE data port (typically thousands of words covering PLL, analog trims, Dual-Pixel PDAF, Tetra2pixel binning, C-PHY/D-PHY TX tuning, and frame timing!)
     - `0x602C` / `0x602E` / `0x6F12` for indirect readback.
2. **Confirm exact `S5KGNK` PHY mode & `CSIS` port**: `zuma-komodo-camera.dtsi` (or `liblyric_hwl.so` / live `scan_all9_cphy` while streaming) — note `S5KGNK` on modern Pixels typically runs 3-trio C-PHY (not 4-lane D-PHY!) and uses `LDO1` (2.25 V) + `LDO4` (2.95 V) + `LDO5` (2.90 V) + `S2MPG14_GPIO0` DVDD.
3. **Footprint discipline (`boot.img` hard max `1,048,576 B`):**
   - Do **not** unroll thousands of `i2cWrite16Val16` calls like `writeImx858Init0..7` (which already makes `SiloCameraSensor.o` ~140 KiB!).
   - Instead, encode any future `S5KGNK` T&P sequence as a **compact packed `0x6F12` burst/RLE table** read via a tiny Pure-Lean loop (or store the table in an unused read-only UFS/Arena region loaded on demand).

---

## 6. Offline Verification Metrics

- **Lean Compiler:** `$HOME/.elan/toolchains/lean4-stack-v4/bin/lean -c` + freestanding AArch64 `clang -Os -ffreestanding -nostdinc -fpie -mstrict-align -fdata-sections -ffunction-sections -Werror=implicit-function-declaration`:
  - `SiloCameraHw.lean`: **7 exports**, **4 `decide` proofs**, `.o` `81,680 B -> 91,624 B`
  - `SiloCameraSensor.lean`: **20 exports**, **8 `decide` proofs**, `.o` `137,000 B -> 143,128 B`
  - `SiloCameraCsis.lean`: **17 exports**, **10 `decide` proofs**, `.o` `121,872 B -> 135,112 B`
- **Combined Freestanding ELF Link Audit (`ld.lld -pie -nostdlib --no-dynamic-linker --gc-sections`, all 44 `silo_cam_*` exports):**
  - Linked ELF: **`62,968 B`** (baseline `55,128 B`, net delta **`+7,840 B`** = `+7.7 KiB`)
  - **`UNDEF = 0`**, **0 forbidden symbols** (`lean_alloc`/`lean_dec`/`lean_nat`/`lean_int`/`lean_string`/`lean_uint64_mul`/`lean_uint64_div`/`malloc`/`free`/`memcpy`/`memset`)
- **Host C Smoke Tests:**
  - `/tmp/silo_cam_flip_verify/smoke_uw` (before `sel=2` lock): **ALL ASSERTIONS PASSED** (`SLG51002 MATRIX_CONF_A=0x3B` with zero unverified VSEL writes, `gpp6-3` audio reset strictly preserved, `gpp4-0/1 FUNC_3` + `gpp4-2` reset preserving `gpp4-3..7`, `CIS_CLK0` on `gpp3-0`, `start_stream(2, 0xB0)` writing `IMX858 MODE_4` strictly to `hsi2c_2 0x1A`, `CSIS4`/`CSIS8` bounds + `LOCH0 link=7` + `scan_all9_cphy` + `powerOff`).
  - `/tmp/silo_cam_flip_verify/smoke_csis1` (after `sel=2 -> CSIS1` lock): **PASS** (`ci=0x5c01096000f10801`, `pf=0x21000000000f1130`, reading `LOCH1 0x1C320824` instead of `LOCH0`).
- **Live Silicon Verification (`#27`, `#29`):** Rear UW `IMX858` on `hsi2c_2 0x1A` -> `CSIS1 (0x1C050000)` -> `LOCH1` captured **`2,592,000 / 2,592,000 B`** (`2,073,600 / 2,073,600` non-zero pixels, zero `SOT_HS`/`SOT_SYNC`/`CRC`/`ECC`, smooth ambient luminance gradient in `/tmp/uw_live.png`).
- **`python3 drivers/camera/cam_ctl.py --self-test`:** **13/13 PASS** (includes Rear UW aliases, `hsi2c_2 0x10890000` safety, `0xB0` golden C-PHY framing, and 9-port CSIS scan helpers).
