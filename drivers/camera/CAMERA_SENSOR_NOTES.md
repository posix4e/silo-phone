# SiloCameraSensor — Pure-Lean MCLK Audit, Width-Exact `Sony IMX858` (D-PHY & C-PHY MIPI TX, 30 FPS) / `Samsung S5KGNK` Driver & `SCM1` USB-C Live Inspector

Pure Lean 4 (zero Linux, zero `Nat`/`Int`/`String` runtime symbols, zero heap allocations, zero changes to `include/lean/lean.h`, **zero new C externs**, **zero new `mmio_window_allowed()` entries**) MCLK + MIPI CCS/SMIA streaming driver and `SCM1` (`"CM"`) USB-C live camera inspector for Google Pixel 9 Pro XL (`komodo` / Tensor G4 `zumapro`).

Verified verbatim against AOSP `android-gs-caimito-6.1-android16` + mainline Linux MIPI CCS (`drivers/media/i2c/ccs/ccs-regs.h`, `ccs-core.c`, `imx258.c`, `imx412.c`, `imx477.c`, `imx708.c`):
- `kernel/devices/google/caimito/dts/zuma-komodo-camera.dtsi`
- `kernel/devices/google/zumapro/dts/zumapro-pinctrl.dtsi`
- `google-modules/soc/gs/drivers/soc/google/cal-if/zuma/{cmucal-sfr.c,cmucal-node.c,cmucal-qch.c,ra.c}`
- `google-modules/soc/gs/drivers/clk/gs/clk-zuma.c`

| Sensor | `sensorSel` | HSI2C Bus | 7-bit Addr | DTS Reg Width | Chip ID | MCLK Clock & Pin |
|---|---|---|---|---|---|---|
| **Rear 50 MP `Samsung S5KGNK`** (`sensor-boitata`) | `0` | `hsi2c_5@0x108C0000` | `0x3D` | `16b addr / 16b val` | `0x0000 = 0x08EF` | `CIS_CLK3` (`24.576 MHz`) on `gpp9-0` (`0x10840120`) |
| **Front 42 MP `Sony IMX858`** (`sensor-taotie-front`) | `1` | `hsi2c_3@0x108A0000` | `0x1A` | `16b addr / 8b val` | `0x0016 = 0x0858` | `CIS_CLK1` (`24.576 MHz`) on `gpp5-0` (`0x108400A0`) |

---

## 1. Track LP-2 & CAM-FINAL-B Hardware Fixes (Live-Proven on Pixel 9 Pro XL)

### A. Verbatim AOSP `CMU_TOP@0x26040000` + `GPIO_PERIC0@0x10840000` MCLK (`silo_cam_sensor_enable_mclk`)
- `GATE_DFTMUX_CMU_CIS_CLK1/3` (`CMU_TOP+0x3008`/`0x3010`) uses `VCLK_QCH_DIS` = **`0x00000006`** (`CLOCK_REQ | IGNORE_FORCE_PM_EN`, `clk-zuma.c:111-131` + `ra.c:499-504`) + `GAT` (`0x203C`/`0x2044`) = `0x00300000` (`MANUAL | CG_VAL`, `AUTO_CG=0`), `MUX=0` (`OSCCLK 24.576 MHz`), `DIV=0` (`÷1`).
- `gpp5-0` (`0x108400A0`, Front `CIS_CLK1`) & `gpp9-0` (`0x10840120`, Rear `CIS_CLK3`): `EXYNOS_PIN_FUNC_2`, `PULL_NONE`, **`ZUMA_PIN_DRV_X3` (`+0x0C = 0x2`)**.

### B. Sony `IMX858` MIPI TX Enable, 30 FPS Dual-PLL & D-PHY / C-PHY Switch (`silo_cam_sensor_start_stream`)
Building on Wave 10 (`#142`, where `IMX858` locked and ticked live at ~180–210 FPS), Track CAM-FINAL-B closes every MIPI TX gap so differential HS lanes reliably leave `LP11` into Tensor G4 `CSIS v8.1`:
1. **Dual-PLL Mode (`0x0310 = 0x01`, per `imx477.c:634` & `imx708.c:340`) & Empirically Calibrated 30.00 FPS Timing**:
   - **VT PLL:** `pre=4 (0x0305)`, `mpy=96 (0x0306=0x0060)` → `589.824 MHz` VCO; `LINE_LENGTH_PCK (0x0342) = 4800 (0x12C0)`, `FRM_LENGTH_LINES (0x0340) = 4096 (0x1000)` → `589,824,000 / (4800 × 4096) = 30.00 FPS` (calibrated directly from `#142`'s empirical `195 FPS` @ `MPY=64, 1200×1600`!), `COARSE_INTEG_TIME = 0x0C00`.
   - **OP (MIPI TX) PLL:** `pre=4 (0x030D)`, `mpy=120 (0x030E=0x0078)`, `op_pix=10 (0x0309)`, `op_sys=2 (0x030B)` → `737.28 MHz` OP VCO (`~737 Mbps/lane` D-PHY or `~737 Msps/trio` C-PHY, right in Tensor G4 `CSIS v8.1` `HS_SETTLE` sweet spot!).
2. **MIPI TX PHY Control, Bitrate & Strict D-PHY vs C-PHY Timing Separation (`ccs-regs.h:272-349`)**:
   - `0x0110` (`CSI_CH_ID`) = `0x00` (VC0), `0x0112..0x0113` = `0x0A0A` (RAW10).
   - **C-PHY v1.2 (`cphyMode = 1`, Track CAM-8B fix for `#165` `ERR_SOT_SYNC_HS = 0x7`):**
     - **NEVER writes D-PHY `0x080A..0x0819`!**
     - Explicitly clears calibration preambles & scrambling for `<= 1.5 Gsps` C-PHY v1.2: `0x0830 = 0` (`PHY_PERIODIC_CALIBRATION_CTRL`), `0x0832 = 0` (`PHY_INIT_CALIBRATION_CTRL`), `0x0834 = 0` (`CPHY_CALIBRATION_MODE = Format 1`), `0x0835 = 0` (`T3_CALPREAMBLE_LENGTH`), `0x0870 = 0` (`SCRAMBLING_CTRL = OFF`).
     - When `autoPhy = 1`: writes **`0x0808 = 0x00` (`CCS_PHY_CTRL_AUTO`)** WITHOUT touching `0x0841..0x0851` so Sony's internal C-PHY ROM calculates exact silicon timings from `EXCK_FREQ` & `REQ_LINK_RATE`!
     - When `autoPhy = 0`: writes verbatim CCS C-PHY manual timing registers (`0x0841` `T3_PREBEGIN = 0x1C` / `0x20`, `0x0842` `T3_POST = 0x0A`, `0x084E` `T3_PREPARE = 0x0047` / `0x005F`, `0x0850` `T3_LPX = 0x003F` / `0x005F`) + `0x0808 = 0x02`.
   - `testPattern32` bit flags (100% backward-compatible with `0 = live`, `2 = color bars`):
     - `bits [3:0]`: test pattern (`0=live`, `1=solid`, `2=100% color bars`, `3=fade`, `4=PN9`).
     - **`bit 4 (0x10)` = `cphyMode`**: `0` = D-PHY (`0x0111=0x02`, `0x0114=0x03`/`0x01`); `1` = 3-trio C-PHY (`0x0111=0x03`, `0x0114=0x02`).
     - **`bit 5 (0x20)` = `autoPhy`**: `0` = `MANUAL (0x0808=0x02)`; `1` = `CCS AUTO (0x0808=0x00)` (leaves timing regs untouched!).
     - **`bit 6 (0x40)` = `twoLane`**: selects **2-lane D-PHY (`0x0114 = 0x01`)** with `REQ_LINK_BIT_RATE_MBPS` scaled cleanly (`1474 Mbps = 0x05C2` normal, `786 Mbps = 0x0312` low-rate).
     - **`bit 7 (0x80)` = `lowRate`**: selects conservative **`~393 Mbps/lane`** OP PLL (`MPY = 64 = 0x0040`, `393.22 MHz` OP VCO, `REQ_LINK_BIT_RATE_MBPS`: `0x0624` 4L / `0x0312` 2L / `0x049B` 3T C-PHY).
   - **17th Export `silo_cam_sensor_set_cphy_timing(sensorSel, autoMode, t3Prebegin, t3Prepare) -> uint32_t`**: live stop -> clear cal/scram -> apply `AUTO` (`0x0808=0`) or `MANUAL` (`0x0841`/`0x084E` + `0x0808=2`) -> restart -> verify live `FRAME_COUNT` ticking (`1` = OK)!
3. **Strict 1:1 `640×480` ROI + Zero Scaling/Binning Mismatch**:
   - `X_ADDR_START=0, X_ADDR_END=639, Y_ADDR_START=0, Y_ADDR_END=479`, `DIG_CROP_X/Y_OFFSET=0, DIG_CROP_W=640, DIG_CROP_H=480`, `X_OUT=640, Y_OUT=480`, `SCALE_MODE (0x0401)=0`, `SCALE_M (0x0404)=0x0010`, `BINNING (0x0900/0901)=0x00/0x11`.
4. **Live MIPI TX Diagnostic (`silo_cam_sensor_dump_mipi_regs`)**:
   - Reads `0x0100`, `0x0111`, `0x0114`, `0x0808`, `0x0820..21`, `0x0005` in one call and returns:
     `(okBit) | (okMask[5:0] <<< 56) | (fc <<< 48) | (linkRateH <<< 32) | (phyCtrl <<< 24) | (lane <<< 16) | (sig <<< 8) | modeSel`.

---

## 2. Verification Summary

- **Lean Compiler:** `lean4-secret-handles` `-c` → **0 errors, 0 warnings**, all **6 kernel-checked `decide` proof bundles** pass:
  1. `cmu_top_cis_mclk_offsets_verified`
  2. `ccs_smia_registers_and_exck_freq_verified`
  3. `sensor_stream_return_packing_exact`
  4. `scm1_crc16_disjoint_and_roundtrip`
  5. `sensor_bus_and_pattern_invariants_verified`
  6. `imx858_mipi_tx_cphy_and_30fps_verified` (`0x0110/0111/0114/0310/0808/0820..0822`, D-PHY `2948 Mbps` vs C-PHY `2211 Msps`, `589,824,000 == 30 * 4800 * 4096`, `packMipiRegsDump`).
- **Freestanding AArch64 Link-Audit (`ld64.lld -pie -nostdlib --gc-sections`):**
  - Linked all **17** exported functions into a **16 KiB** standalone ARM64 ELF using **ONLY** existing externs (`el2_hw_read32`, `el2_hw_write32`, `el2_delay_ms`, `el2_net_rx_read8`, `el2_net_tx_write8`, `el2_net_tx_read8`).
  - **0 forbidden symbols** in `.o`; **0 `lean_*` runtime symbols** in linked ELF; **0 `lean.h` changes**; **0 new C externs**; **0 new `mmio_window_allowed()` entries**.
- **`cam_ctl.py --self-test`:** **8/8 PASS** (adds `CM_CMD_CSIS_RD (7)` / `CM_CMD_CSIS_WR (8)`, `--golden-cphy` (`0xB0`), `raw16` `1280 B/row` PNG decode & pixel stats).
- **Compiled Lean `.dylib` Parity Suite:** **PASS** (100% bit-for-bit parity on `CM_CMD_CSIS_RD (7)`/`CM_ACK_CSIS_RD (0x87)` and `CM_CMD_CSIS_WR (8)`/`CM_ACK_CSIS_WR (0x88)` + offline `raw16` CLI PNG verification).

---

## 3. Drop-In Integration Prototypes (`pixel_main.c`, All 17 Exports, 0 New C Externs)

```c
/* Sensor MCLK + CCS/SMIA control (drivers/camera/SiloCameraSensor.lean) */
extern uint64_t silo_cam_sensor_enable_mclk(uint32_t sensorSel);
extern uint64_t silo_cam_sensor_probe_info(uint32_t sensorSel);
extern uint64_t silo_cam_sensor_start_stream(uint32_t sensorSel, uint32_t patFlags);
extern uint32_t silo_cam_sensor_stop_stream(uint32_t sensorSel);
extern uint32_t silo_cam_sensor_set_pattern(uint32_t sensorSel, uint32_t patMode);
extern uint64_t silo_cam_sensor_read_reg(uint32_t sensorSel, uint32_t reg16, uint32_t widthBytes);
extern uint32_t silo_cam_sensor_write_reg(uint32_t sensorSel, uint32_t reg16, uint32_t val16, uint32_t widthBytes);
extern uint64_t silo_cam_sensor_dump_mipi_regs(uint32_t sensorSel);
extern uint32_t silo_cam_sensor_set_cphy_timing(uint32_t sensorSel, uint32_t autoMode,
                                                uint32_t t3Prebegin, uint32_t t3Prepare);

/* SCM1 CM_CMD_SWEEP_CPHY (cmd == 6, 4B arg0 = hsSettle | calMode<<8 | autoMode<<16 | t3Prebegin<<24):
   (void)silo_cam_sensor_set_cphy_timing(1u, (arg0 >> 16) & 0xFFu, (arg0 >> 24) & 0xFFu, 0u);
   uint64_t diag = silo_cam_csis_cphy_set_settle(6u, arg0 & 0xFFu, (arg0 >> 8) & 0xFFu);
   tx_len = silo_cam_scm1_build_ack8(0x86u, seq, (uint32_t)diag, (uint32_t)(diag >> 32)); */

/* SCM1 CM_CMD_CSIS_RD (cmd == 7, 4B arg0 = addr32):
   uint32_t val = (uint32_t)silo_cam_csis_read_reg(arg0);
   tx_len = silo_cam_scm1_build_ack8(0x87u, seq, arg0, val); */

/* SCM1 CM_CMD_CSIS_WR (cmd == 8, 8B arg0 = addr32, arg1 = val32):
   uint32_t ok = silo_cam_csis_write_reg(arg0, arg1);
   uint32_t rb = (uint32_t)silo_cam_csis_read_reg(arg0);
   tx_len = silo_cam_scm1_build_ack8(0x88u, seq, ok, rb); */

/* SCM1 ("CM") USB-C framing codec (reuses el2_net_rx_read8 / el2_net_tx_write8 / el2_net_tx_read8) */
extern uint64_t silo_cam_scm1_build_hdr(uint32_t cmdType, uint32_t seq, uint32_t payloadLen, uint32_t crc16);
extern uint64_t silo_cam_scm1_parse_hdr(uint64_t hdrWord);
extern uint64_t silo_cam_scm1_validate_rx(uint32_t frameLen);
extern uint32_t silo_cam_scm1_rx_arg0(uint32_t frameLen);
extern uint32_t silo_cam_scm1_rx_arg1(uint32_t frameLen);
extern uint64_t silo_cam_scm1_build_ack48(uint32_t ackType, uint32_t seq,
    uint64_t w0, uint64_t w1, uint64_t w2, uint64_t w3, uint64_t w4, uint64_t w5);
extern uint64_t silo_cam_scm1_build_ack8(uint32_t ackType, uint32_t seq, uint32_t w0, uint32_t w1);
extern uint64_t silo_cam_scm1_finalize_dump(uint32_t seq, uint32_t off, uint32_t chunkLen, uint32_t flags);
```

---

## 4. `cam_ctl.py` Host CLI Examples (Zero Pip Deps, macOS `libusb-1.0` + Stdlib PNG)

```bash
python3 drivers/camera/cam_ctl.py --self-test
python3 drivers/camera/cam_ctl.py --probe
python3 drivers/camera/cam_ctl.py --stream front --colorbar                    # 4-lane D-PHY, 2948 Mbps, 40 FPS
python3 drivers/camera/cam_ctl.py --stream front --colorbar --2lane            # 2-lane D-PHY, 1474 Mbps
python3 drivers/camera/cam_ctl.py --stream front --colorbar --low-rate         # 4-lane D-PHY, 1572 Mbps (393M/lane)
python3 drivers/camera/cam_ctl.py --stream front --colorbar --2lane --low-rate # 2-lane D-PHY, 786 Mbps (393M/lane)
python3 drivers/camera/cam_ctl.py --stream front --colorbar --cphy             # 3-trio C-PHY, 2211 Msps
python3 drivers/camera/cam_ctl.py --stream front --colorbar --cphy --low-rate  # 3-trio C-PHY, 1179 Msps (393M/trio)
python3 drivers/camera/cam_ctl.py --stream front --golden-cphy --colorbar      # Proven zero-CRC C-PHY tuple (0x66)
python3 drivers/camera/cam_ctl.py --ispfe-rd 0x1c320000 64 --nonzero-only    # Live ISPFE / CSIS_CORE register map
python3 drivers/camera/cam_ctl.py --ispfe-wr 0x1c320400 0x00000001           # Guarded ISPFE register poke + readback
python3 drivers/camera/cam_ctl.py --capture-png /tmp/live.png --raw-fmt raw10 --bayer bggr
python3 drivers/camera/cam_ctl.py --dump-frame /tmp/frame.raw --save-png /tmp/frame.png --raw-fmt raw16 --bayer bggr
python3 drivers/camera/cam_ctl.py --sweep-cphy                               # Live CSIS6 hsSettle x calMode x AUTO/MAN sweep!
python3 drivers/camera/cam_ctl.py --reg-rd front 0x0820 2               # verify REQ_LINK_BIT_RATE_MBPS
python3 drivers/camera/cam_ctl.py --dump-frame /tmp/frame.raw --save-png /tmp/frame.png --bayer bggr
python3 drivers/camera/cam_ctl.py --save-png /tmp/live.png              # direct live capture -> RGB24 PNG
python3 drivers/camera/cam_ctl.py --raw-in /tmp/frame.raw --save-png /tmp/frame.png --bayer rggb
```
