# SiloCameraCsis — Pure-Lean Tensor G4 (`komodo`) `pd_ispfe`, Exynos v8.1 MIPI D/C-PHY, `CSIS` CSI-2 Receiver & `ISPFE CSIS_CORE` WDMA Cage (Track CAM-A + Track LP-3)

Pure Lean 4 (zero Linux, zero ISP firmware blobs, zero `Nat`/`Int`/`String` runtime symbols, zero heap allocations, zero new C externs, zero changes to `include/lean/lean.h`) bare-metal **Tensor G4 `pd_ispfe` power-domain bring-up**, **EL3 TZPC restore**, **Exynos CSIS v8.0/v8.1 (`0x08010000`) MIPI DCPHY (both 4-lane D-PHY & 3-trio C-PHY + per-group analog bias/PLL)**, **CSIS CSI-2 receiver**, **`ISPFE CSIS_CORE LOCH0..6` WDMA monitor**, and **S2MPU v9 Camera DMA cage (`CAM_DMA_BASE = 0x84600000`, 4 MiB)** driver for **Google Pixel 9 Pro XL (`komodo` / `zumapro`)**.

Verified verbatim against AOSP `android-gs-caimito-6.1-android16` and Samsung Exynos CSIS v8.0:
- `kernel/devices/google/zumapro/dts/zumapro-pm-domains.dtsi` (`pd_ispfe@15462480`, `need_smc = <0x1C010204>`)
- `kernel/devices/google/zuma/dts/zuma-isp.dtsi` (`sysreg_csis_reset@1C020500`, `mipi_phy_csis0..8`, `isolation = <0x3ebc>`, `lwis_isp_fe@1C000000`)
- `kernel/devices/google/zuma/dts/zuma-isp-event-info.dtsi` & `include/dt-bindings/lwis/platform/zuma/isp_fe.h`
  (`CSIS_INT0 @ +0x14`, `CSIS_INT1 @ +0x1C`, `FS_INT @ +0x24`, `FE_INT @ +0x2C`, `CSIS_CORE LOCH0 @ 0x1C320424`)
- `kernel/devices/google/zuma/dts/zuma-s2mpu.dtsi` (`s2mpu_s0/s1/s2_ispfe @ 0x1C140000 / 0x1C180000 / 0x1C1C0000`)
- `kernel/google-modules/soc/gs/drivers/soc/google/cal-if/zuma/flexpmu_cal_local_zuma.h` (`ispfe_on[]`, `ispfe_off[]`)
- `kernel/google-modules/soc/gs/drivers/soc/google/cal-if/{pmucal_local.c,pmucal_rae.c}` (`PMU_ALIVE` written via `SMC_CMD_PRIV_REG`)
- `kernel/google-modules/soc/gs/drivers/soc/google/exynos-pd_el3.c`, `include/soc/google/exynos-el3_mon.h`, `include/linux/soc/samsung/exynos-smc.h`
  (`SMC_CMD_PREPARE_PD_ONOFF = 0x82000410`, `EXYNOS_WAKEUP_PD_DOWN = 1`, `RUNTIME_PM_TZPC_GROUP = 2`)
- `kernel/google-modules/soc/gs/drivers/phy/samsung/phy-exynos-mipi.c` (`__set_phy_cfg_0504_0001_dcphy`, `isolation`)
- `kernel/google-modules/soc/gs/drivers/soc/google/cal-if/zuma/cmucal-sfr.c` (`CMU_TOP`, `CMU_ISPFE`)

---

## 1. Verified Tensor G4 `pd_ispfe` / `CSIS` / `MIPI DCPHY` / `S2MPU` Memory Map

| Block | Physical Base | Size | Owner / Access Rule |
|---|---:|---:|---|
| **`PMU_ALIVE` `ISPFE_CONFIGURATION`** | `0x15462480` | 4 B | Always-on; **must write via EL3 `SMC_CMD_PRIV_REG (0x82000504, 0x15462480, 1, val)`** (`pmucal_rae.c:149`) |
| **`PMU_ALIVE` `ISPFE_STATUS`** | `0x15462484` | 4 B | Always-on read (`bit 0 == 1` when `pd_ispfe` ON, `0` when OFF) |
| **`PMU_ALIVE` `MIPI_PHY_CSIS_ISO`** | `0x15463EBC` | 4 B | Always-on (`isolation = <0x3ebc>` in `zuma-isp.dtsi`); bit 0 = `1` bypass via `SMC_CMD_PRIV_REG` |
| **EL3 `D_TZPC_ISPFE` Restore / Save** | `0x1C010204` | SMC | **`SMC_CMD_PREPARE_PD_ONOFF = 0x82000410`**: `(1, 0x1C010204, 2)` after PD ON; `(0, 0x1C010204, 2)` before PD OFF! |
| **`CMU_TOP` `CLKCMU_ISPFE_NOC`** | `0x260420E4` | 4 B | Always-on (already allowlisted) — ungate before bringing up `BLK_ISPFE` |
| **`CMU_ISPFE`** | `0x1C000000` | `0x4000` | `pd_ispfe`: `+0x0600` NOC_USER, `+0x0800` CTRL_OPT (clear bit 24 on off), `+0x20B8` ISPFE, `+0x20CC..+0x20E8` CSIS0..7, `+0x2024` CSIS8, `+0x213C..+0x214C` SYSMMU, `+0x2150` SYSREG |
| **`SYSREG_CSIS_RESET`** | `0x1C020500` | 8 B | `pd_ispfe`: bits `[8:0]` release `mipi_phy_csis0..8` reset |
| **`CSIS0..CSIS8` Links** | `0x1C040000 + ctx*0x10000` | `0x90000` | `pd_ispfe`: `+0x00` VERSION, `+0x04` CMN_CTRL, `+0x0C` UPD_SDW, `+0x10/+0x14` INT0, `+0x18/+0x1C` INT1, `+0x20/+0x24` FS_INT, `+0x28/+0x2C` FE_INT, `+0x40` ISP_CONFIG_CH0 (`RAW10=0x2B`), `+0x44` ISP_RESOL_CH0, `+0x500` FRM_CNT_CH0, `+0x700` PHY_STATUS, `+0x704` PHY_CMN_CTRL |
| **`MIPI DCPHY` Bias & Lanes** | `0x1C101000` | `0x3000` | `pd_ispfe`: 3 group-local BIAS/PLL blocks (`0x1C101000` for `csis0..1`, `0x1C102000` for `csis2..4`, `0x1C103000` for `csis5..8`: `M_BIAS_CON0..4` + `M_PLL_CON5..9`); 6 full 4-lane D-PHY / 3-trio C-PHY ports (`csis0=0x1C101200`, `csis1=0x1C101700`, `csis2=0x1C102200`, `csis3=0x1C102700`, `csis5=0x1C103100`, `csis7=0x1C103700`) initialized with exact Exynos v8.0/v8.1 (`0x08010000`) `__set_phy_cfg_0800_0000_dphy` & `_cphy` timings (`SC/SD_GNR_CON1=0x3D40`, `ANA_CON1=0xA0F0/0xB349`, `ANA_CON3=0x8600`) |
| **`S2MPU_S0/S1/S2_ISPFE`** | `0x1C14/18/1C0000` | 3 × 64 KiB | `pd_ispfe`: Stage-2 DMA firewalls (`0x1C140000` already allowlisted; add `0x1C180000`, `0x1C1C0000`) |
| **`ISPFE CSIS_CORE`** | `0x1C320000` | `0x3000` | `pd_ispfe`: `0x1C32008C`/`0x94` CMN_CTL, `0x1C320110`/`0x11C` EBUF_CTL, `0x1C320400 + ch*0x400` (`LOCH0..6`): `+0x04/+0x10` ABORT, `+0x24/+0x30` IMG_PROC (`[0]=SOF [1]=EOF [4]=DMA_DONE [5]=FRAME_DONE`), `+0x38/+0x44` IMG_ERR (`[3]=EBUF_OVF [5]=WDMA_ERR [12]=WDMA_CSR_CHECK_FAIL`) |

### Track LP-3 Architecture Note (`komodo` Physical Ports & `ISPFE CSIS_CORE`)
- **`komodo` Sensor-to-CSIS Wiring (`zuma-komodo-camera.dtsi` + `zuma-isp.dtsi`):** `zuma-komodo-camera.dtsi` lists the 4 sensors on `hsi2c_1/2/3/5` without static `phy-id` properties (Google's userspace camera HAL binds logical sensors to `csis0..8` at runtime). `SiloCameraCsis.lean` supports BOTH default `sensorSel=0/1` AND explicit `0x10..0x18` (4-lane D-PHY `CSIS0..8`) / `0x20..0x28` (3-trio C-PHY `CSIS0..8`), and `silo_cam_csis_scan_activity()` probes all 6 full-width ports (`0,1,2,3,5,7`) simultaneously for `PHY_STATUS` HS activity, `FS_INT`, `FE_INT`, `INT_SRC0/1`, and `FRM_CNT_CH0`!
- **Exynos v8.1 DCPHY Fix:** Live silicon reported `CSIS0_VERSION = 0x08010000` (v8.1). Upgrading from v5.4 to exact Exynos v8.0/v8.1 DCPHY sequences adds `M_BIAS_CON4`, `M_PLL_CON5..9`, `SC/SD_GNR_CON1 = 0x3D40`, `SC/SD_ANA_CON1 = 0xA0F0`, `SC/SD_ANA_CON3 = 0x8600` (bit 15), per-group bias selection (`0x1C101000`/`2000`/`3000`), and full 3-trio C-PHY support!
- **`ISPFE CSIS_CORE` (`0x1C320000`) WDMA:** Unlike Samsung Exynos's open-source `CSIS_DMAX`, Tensor G4's `ISPFE CSIS_CORE` non-IRQ WDMA descriptor registers are proprietary to Google's userspace HAL on `vendor_a`. `silo_cam_csis_wdma_arm()` / `silo_cam_csis_wdma_status()` safely validate `CAM_DMA_BASE = 0x84600000`, arm all verbatim AOSP `CSIS_CORE` `CMN`/`EBUF`/`LOCH0..6` `IMG_PROC` + `IMG_ERR` monitors, read `0x1C320000` + `S2MPU_ISPFE` fault status cleanly (zero unverified CSR writes!), and pair with `silo_cam_csis_read_reg()` for live inspection once MIPI HS packets arrive.

**STRICT SError Safety Invariant:** Every function in `SiloCameraCsis.lean` checks `PMU_ALIVE ISPFE_STATUS (0x15462484) & 1 != 0` BEFORE touching any `0x1Cxxxxxx` address, and `silo_cam_csis_power_on()` executes `exynos_pd_tz_restore(0x1C010204)` immediately after `ISPFE_STATUS` reports ON so `D_TZPC_ISPFE` allows Non-Secure EL2 access.

---

## 2. Camera DMA Isolation & Kernel-Checked Proofs

`CAM_DMA_BASE = 0x84600000` (`4 MiB`, `[0x84600000, 0x84A00000)`) sits in Non-Secure DRAM strictly disjoint from:
- **EL2 Kernel + Vault RAM:** `[0x80000000, 0x82000000)`
- **Wi-Fi 7 BCM4390 DMA:** `[0x84000000, 0x84200000)`
- **5G Modem Exynos 5400 DMA:** `[0x84200000, 0x84400000)`
- **OLED Splash Framebuffer:** `[0xFA000000, 0xFC000000)`

All **5 kernel-checked theorems** (1 universal + 4 `decide`) pass with zero `sorry`:
1. **`cam_dma_cage_never_exposes_el2_ram`** (universal proof): for ANY `(dmaBase, dmaSize)` and ANY `pa ∈ [0x80000000, 0x82000000)`, `camDmaPageProt = 0`.
2. **`ispfe_pmu_csis_dphy_offsets_verified`** (`by decide`): verifies `PMU_ALIVE`, `SMC_CMD_PREPARE_PD_ONOFF`, `0x1C010204`, `SYSREG_CSIS_RESET`, `CSIS0..7`, `MIPI DCPHY`, and `isValidIspfeAddr`.
3. **`cam_dma_84600000_disjoint_and_smpt_exact`** (`by decide`): proves `[0x84600000, 0x84A00000)` gets `RW (3)` (GB 2, 64K SMPT words `140..147 = 0xDDDDDDDD`), while EL2, Wi-Fi, Modem, OLED FB, and adjacent pages ALL resolve to `NO_ACCESS (0)`.
4. **`raw10_stride_and_csis_register_encoding_exact`** (`by decide`): verifies division-free 16-byte-aligned `RAW10` strides (`640 -> 800 B`, `1280 -> 1600 B`, `1920 -> 2400 B`, `4080 -> 5104 B`) and `ISP_CONFIG_CH0`/`ISP_RESOL_CH0`/`CSIS_CMN_CTRL` bitfields.
5. **`csis_v8_dcphy_and_wdma_loch_verified`** (`by decide`): verifies all 3 per-group DCPHY BIAS/PLL bases (`0x1C101000`/`2000`/`3000` for ports `0..8`) and exact `CSIS_CORE LOCH0..6` `IMG_PROC`/`IMG_ERR`/`CMN`/`EBUF` offsets!

---

## 3. Integration Guide for `@integrator` (`build_pixel.sh` & `pixel_main.c`)

### All 10 Exported C Prototypes (Zero New C Externs, Zero `lean.h` Changes & Zero New `mmio_window_allowed()` Ranges Beyond Wave 9!)
Verified with `lean -c`, freestanding AArch64 `clang -Werror=implicit-function-declaration`, `ld.lld -pie -nostdlib --no-dynamic-linker --gc-sections` (**13 KiB ARM64 PIE ELF, 0 errors, 0 `Nat`/`Int`/`String`/`alloc` symbols**), and live-asserted host C smoke test:

```c
/* Exported from drivers/camera/SiloCameraCsis.lean (8 prior + 2 Track LP-3 exports) */
extern uint64_t silo_cam_csis_power_on(void);
extern uint32_t silo_cam_csis_power_off(void);
extern uint64_t silo_cam_csis_build_smpt_word(uint64_t gb, uint64_t wordIdx,
                                              uint64_t dmaBasePhys, uint64_t dmaSizeBytes);
extern uint64_t silo_cam_csis_s2mpu_cage(uint64_t dmaBasePhys, uint64_t dmaSizeBytes,
                                         uint64_t smptPa, uint32_t allow);
extern uint64_t silo_cam_csis_init(uint32_t sensorSel, uint32_t width, uint32_t height,
                                   uint64_t dstPhys);
extern uint64_t silo_cam_csis_poll_frame(uint32_t csisIdx);
extern uint64_t silo_cam_csis_scan_activity(void);
extern uint32_t silo_cam_csis_read_reg(uint64_t addr);
/* Track LP-3: ISPFE CSIS_CORE LOCH0..6 WDMA Arm & Status */
extern uint64_t silo_cam_csis_wdma_arm(uint32_t csisIdx, uint32_t width, uint32_t height,
                                       uint64_t dstPhys);
extern uint64_t silo_cam_csis_wdma_status(uint32_t csisIdx);
```

### Required `mmio_window_allowed()` Additions (`pixel_main.c`)
```c
    /* Camera pd_ispfe power control & MIPI CSIS PHY isolation (PMU_ALIVE, always-on) */
    if (addr == 0x15462480ULL || addr == 0x15463EBCULL) return 1;
    /* BLK_ISPFE (ONLY accessed while pd_ispfe ON + EL3 TZPC 0x1C010204 restored!) */
    if (addr >= 0x1C000000ULL && addr <= 0x1C003FFCULL) return 1; /* CMU_ISPFE */
    if (addr >= 0x1C020000ULL && addr <= 0x1C020FFCULL) return 1; /* SYSREG_ISPFE / CSIS_RESET */
    if (addr >= 0x1C040000ULL && addr <= 0x1C0C0FFCULL) return 1; /* CSIS0..CSIS8 links */
    if (addr >= 0x1C101000ULL && addr <= 0x1C103FFCULL) return 1; /* MIPI DCPHY bias & csis0..8 */
    if (addr >= 0x1C180000ULL && addr <= 0x1C18FFFCULL) return 1; /* s2mpu_s1_ispfe */
    if (addr >= 0x1C1C0000ULL && addr <= 0x1C1CFFFCULL) return 1; /* s2mpu_s2_ispfe */
    if (addr >= 0x1C320000ULL && addr <= 0x1C322FFCULL) return 1; /* ISPFE CSIS_CORE LOCH0..6 */
```

### Live Silicon Bring-Up & Physical Port Auto-Detection Sequence (`CAM` Tab / USB)
1. Power rails + sensors via Track C3 (`silo_cam_hw_acpm_enable_rails()` + `silo_cam_hw_slg51002_init()` + `silo_cam_hw_probe_sensors()`).
2. Power ON `pd_ispfe`: `uint64_t pon = silo_cam_csis_power_on();` (expect `[63:56] == 0xCA`, `CSIS0_VERSION` in `[31:0]`).
3. Start sensor streaming via Track CAM-B (`silo_cam_sensor_start_stream(sensorSel, testPattern)`).
4. Auto-detect which physical MIPI port (`0, 1, 2, 3, 5, 7`) lights up HS lanes / `FS_INT`:
   ```c
   uint64_t act = silo_cam_csis_scan_activity();
   uint32_t port = (uint32_t)((act >> 48) & 0xFFu); /* 0..7 if active, 0xFF if idle */
   uint32_t sel  = (port <= 8u) ? (0x10u + port) : sensorSel; /* override to live detected port! */
   uint64_t ci   = silo_cam_csis_init(sel, 640u, 480u, 0x84600000ULL);
   uint64_t pf   = silo_cam_csis_poll_frame((uint32_t)((ci >> 48) & 0xFu));
   ```
5. When leaving `CAM` tab or stopping capture: stop sensor (`silo_cam_sensor_stop_stream`), call `silo_cam_csis_power_off()`, then `silo_cam_hw_power_off()`.

### Optional QEMU Pre-Flight Mock (`pixel_main.c`)
- In `el2_smc4` (`g_hw.is_qemu_virt`): handle `fid == 0x82000504 && a1 == 0x15462480` (setting `g_qemu_ispfe_status = (a3 & 1) ? 0xFu : 0u`) and `fid == 0x82000410` (returning `0`).
- In `el2_hw_read32` (`g_hw.is_qemu_virt`): return `g_qemu_ispfe_status` for `0x15462484ULL`, `0x08000000u` for `0x1C040000ULL`/`0x1C050000ULL`, and `0xF1u` for `0x1C040700ULL..0x1C0B0700ULL`.
