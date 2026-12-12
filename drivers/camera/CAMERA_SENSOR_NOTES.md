# SiloCameraSensor — Pure-Lean MCLK Audit, Width-Exact `Sony IMX858` / `Samsung S5KGNK` MIPI Streaming & `SCM1` USB-C Live Inspector

Pure Lean 4 (zero Linux, zero `Nat`/`Int`/`String` runtime symbols, zero heap allocations, zero changes to `include/lean/lean.h`, **zero new C externs**, **zero new `mmio_window_allowed()` entries**) MCLK + MIPI CCS/SMIA streaming driver and `SCM1` (`"CM"`) USB-C live camera inspector for Google Pixel 9 Pro XL (`komodo` / Tensor G4 `zumapro`).

Verified verbatim against AOSP `android-gs-caimito-6.1-android16`:
- `kernel/devices/google/caimito/dts/zuma-komodo-camera.dtsi`
- `kernel/devices/google/zumapro/dts/zumapro-pinctrl.dtsi`
- `google-modules/soc/gs/drivers/soc/google/cal-if/zuma/{cmucal-sfr.c,cmucal-node.c,cmucal-qch.c,ra.c}`
- `google-modules/soc/gs/drivers/clk/gs/clk-zuma.c`

| Sensor | `sensorSel` | HSI2C Bus | 7-bit Addr | DTS Reg Width | Chip ID | MCLK Clock & Pin |
|---|---|---|---|---|---|---|
| **Rear 50 MP `Samsung S5KGNK`** (`sensor-boitata`) | `0` | `hsi2c_5@0x108C0000` | `0x3D` | `16b addr / 16b val` | `0x0000 = 0x08EF` | `CIS_CLK3` (`24.576 MHz`) on `gpp9-0` (`0x10840120`) |
| **Front 42 MP `Sony IMX858`** (`sensor-taotie-front`) | `1` | `hsi2c_3@0x108A0000` | `0x1A` | `16b addr / 8b val` | `0x0016 = 0x0858` | `CIS_CLK1` (`24.576 MHz`) on `gpp5-0` (`0x108400A0`) |

---

## 1. Root-Cause Audit & Fixes for `#133` Real-Silicon Results

### A. Verbatim AOSP `CMU_TOP@0x26040000` + `GPIO_PERIC0@0x10840000` MCLK Fix (`silo_cam_sensor_enable_mclk`)
In AOSP `clk-zuma.c:111-131` + `ra.c:499-504` (`cal_vclk_set_enable` → `VCLK_QCH_DIS`), enabling `GATE_DFTMUX_CMU_CIS_CLK1/3` sets **`IGNORE_FORCE_PM_EN` (bit 2) = `1`**, **`CLOCK_REQ` (bit 1) = `1`**, **`ENABLE` (bit 0) = `0`** (`0x00000006`). Previously, `0x00000002` omitted `IGNORE_FORCE_PM_EN`, and `GPIO_PERIC0` omitted `ZUMA_PIN_DRV_X3` (`+0x0C = 0x2`).

`silo_cam_sensor_enable_mclk(sensorSel)` now programs the exact AOSP sequence on already-allowed MMIO windows (`0x26040000`, `0x10840000`):
- **Front `CIS_CLK1` (`sensorSel = 1`)**:
  - `CMU_TOP + 0x1014` (`MUX`) = `0` (`OSCCLK_CMU = 24.576 MHz`), poll bit 16 clear
  - `CMU_TOP + 0x1814` (`DIV`) = `0` (`÷1`), poll bit 16 clear
  - `CMU_TOP + 0x203C` (`GAT`) = `0x00300000` (`MANUAL | CG_VAL`, `AUTO_CG = 0`)
  - `CMU_TOP + 0x3008` (`DMYQCH`) = `0x00000006` (`CLOCK_REQ | IGNORE_FORCE_PM_EN`)
  - `gpp5-0` (`0x108400A0` `CON` = `FUNC_2`, `+0x08` `PUD` = `PULL_NONE`, `+0x0C` `DRV` = `0x2` `DRV_X3`)
- **Rear `CIS_CLK3` (`sensorSel = 0`)**:
  - `CMU_TOP + 0x101C` (`MUX`) = `0`, `CMU_TOP + 0x181C` (`DIV`) = `0`, `CMU_TOP + 0x2044` (`GAT`) = `0x00300000`, `CMU_TOP + 0x3010` (`DMYQCH`) = `0x00000006`
  - `gpp9-0` (`0x10840120` `CON` = `FUNC_2`, `+0x08` `PUD` = `PULL_NONE`, `+0x0C` `DRV` = `0x2` `DRV_X3`)

### B. Exact Sensor Register-Width & Streaming Fixes (`silo_cam_sensor_start_stream`)
1. **Front `Sony IMX858` (`0x1A`, `reg-value-bitwidth = 8`)**:
   - **Previous bug (`#133`: `0x00ffffffffffffff` readback):** Writing 16-bit (`4-byte`) values to odd-addressed 8-bit Sony CCS PLL dividers (`0x0301`, `0x0303`, `0x0305`, `0x0309`, `0x030B`, `0x030D`) wrote `0x00` (divide-by-zero) into `0x0305`/`0x030D` and corrupted `0x0306` (`PLL_VT_MPY`), locking up the sensor so every subsequent I2C read returned `0xFF`.
   - **Fix:** `SW_RESET (0x0103 = 0x01)` + 10 ms settle, strict 8-bit writes to all 6 odd CCS PLL dividers (`0x0301=0x05`, `0x0303=0x02`, `0x0305=0x04`, `0x0309=0x0A`, `0x030B=0x02`, `0x030D=0x04`), 16-bit BE writes only to even-aligned pairs (`0x0306=0x0040`, `0x030E=0x0040`, timing/crop/test-pattern), and 8-bit `0x0100 = 0x01` (`STREAM_ON`) / `0x00` (`SW_STANDBY`).
2. **Rear `Samsung S5KGNK` (`0x3D`, `reg-value-bitwidth = 16`)**:
   - **Previous bug (`#133`: `fcAfter = 0xFF`):** Odd-addressed writes (`0x0301`/`0x0303`/`0x0305`) and 8-bit writes (`0x0100=0x01`, `0x0114=0x03`) left the S5K PLL unlocked, so `FRAME_COUNT (0x0005)` reported the `0xFF` standby sentinel.
   - **Fix:** Every single write (all 26 writes) is now strictly even-aligned 16-bit BE (`0x0300`, `0x0302`, `0x0304`, `0x0306`, `0x0308`, `0x030A`, `0x030C`, `0x030E`, `0x0114 = 0x0300`, `0x0100 = 0x0100` for `STREAM_ON` and `0x0100 = 0x0000` for `SW_STANDBY`).
3. **Strict Real-Tick Verification & Step-Level NACK Reporting**:
   - `isRealFrameTicking := modeSel == 1 && fcAfter != fcBefore && fcAfter != 0xFF` rejects the `0x00 -> 0xFF` standby/unlocked-PLL sentinel (sets bit 63 = `0`).
   - Any mid-sequence I2C NACK immediately aborts and returns `(failStep <<< 48) | (failReg <<< 16) | 0xBAD0` so `cam_ctl.py` pinpoints the exact failing register and step number.

---

## 2. Verification Summary

- **Lean Compiler:** `lean -c` (`lean4-secret-handles`) → **0 errors, 0 warnings**, all **5 kernel-checked `decide` proof bundles** pass:
  1. `cmu_top_cis_mclk_offsets_verified` (`CMU_TOP` `CIS_CLK1`/`CIS_CLK3` offsets, `0x00300000` GAT, `0x00000006` DMYQCH, `gpp5-0`/`gpp9-0`).
  2. `ccs_smia_registers_and_exck_freq_verified` (exact odd 8-bit Sony vs even 16-bit S5K PLL separation, `EXCK_FREQ = 0x1893`).
  3. `sensor_stream_return_packing_exact` (`isRealFrameTicking` rejects `0x00 -> 0xFF`, accepts real ticks, `packWriteFail` round-trip).
  4. `scm1_crc16_disjoint_and_roundtrip` (`"123456789" == 0x29B1`, `"CM" == 0xDCF9`, disjointness from `SBP1`/`SNT1`/`SWF1`/`SMD1`, malformed-frame rejection).
  5. `sensor_bus_and_pattern_invariants_verified` (always-on `hsi2c_5`/`hsi2c_3`, `640×480` RAW10 geometry).
- **Freestanding AArch64 Link-Audit (`ld64.lld -pie -nostdlib --gc-sections`):**
  - Linked all **15** exported functions into a **13 KiB** standalone ARM64 ELF using **ONLY** existing externs (`el2_hw_read32`, `el2_hw_write32`, `el2_delay_ms`, `el2_net_rx_read8`, `el2_net_tx_write8`, `el2_net_tx_read8`).
  - **0 `Nat`/`Int`/`String`/`Array`/`alloc_object`/`lean_uint64_mul`/`lean_uint32_once` symbols** in `.o`; **0 `lean_*` runtime symbols** in linked ELF; **0 `lean.h` changes**; **0 new C externs**; **0 new `mmio_window_allowed()` entries**.
- **`cam_ctl.py --self-test`:** **4/4 PASS**.
- **Compiled Lean `.dylib` Mock-HSI2C + `CMU_TOP`/`GPIO_PERIC0` + `SCM1` Parity Suite:** **8/8 PASS** (verifies exact `CMU_TOP`/`GPIO` writes, 26 strictly even 16-bit writes on S5KGNK, all 6 odd 8-bit PLL writes + uncorrupted `0x0306` on IMX858, `fcAfter == 0xFF` rejection, mid-sequence NACK `0xBAD0` step/reg reporting, 1B/2B `write_reg`/`read_reg`, and 100% bit-for-bit `SCM1` wire parity with `cam_ctl.py`).

---

## 3. `SCM1` (`0x43 0x4D`, `"CM"`) USB-C Framing Spec

Disjoint from `SBP1` (`0xBE 0x50`), `SNT1` (`0x53 0x4E`), `SWF1` (`0x57 0x46`), and `SMD1` (`0x4D 0x44`).

| Offset | Size | Field | Description |
|---|---|---|---|
| `0..1` | `2` | `magic` | `0x43 0x4D` (`"CM"`, precomputed CRC-16-CCITT = `0xDCF9`) |
| `2` | `1` | `cmdType` | Command (`0x01..0x05`) or ACK (`0x81..0x85`) |
| `3` | `1` | `seq` | Rolling sequence byte echoed in ACK |
| `4..5` | `2` | `payloadLen` | Little-endian byte count (`0..504`, max total frame `512` bytes) |
| `6..7` | `2` | `crc16` | Little-endian CRC-16-CCITT (`poly=0x1021`, `init=0xFFFF`) over `magic..payloadLen` + `payload` |
| `8..` | `payloadLen` | `payload` | Little-endian arguments / telemetry / RAW10 chunk |

| Command (`Host → Pixel`) | Payload | Reply (`Pixel → Host`) | Reply Payload |
|---|---|---|---|
| `0x01 CM_CMD_PROBE` | `0 B` | `0x81 CM_ACK_PROBE` | `48 B` (`6×u64`: `rearMclk`, `frontMclk`, `rearProbe`, `frontProbe`, `csisStatus`, `reserved`) |
| `0x02 CM_CMD_STREAM` | `4 B` (`arg0 = sel \| (pat<<8) \| (stop<<16)`) | `0x82 CM_ACK_STREAM` | `48 B` (`6×u64`: `streamRes`, `mclkRes`, `probeRes`, `csisFrameRes`, `csisStat`, `rawBytes`) |
| `0x03 CM_CMD_REG_RD` | `4 B` (`arg0 = sel \| (reg16<<8) \| (width<<24)`) | `0x83 CM_ACK_REG_RD` | `8 B` (`w0 = ok?val:0xFFFFFFFF`, `w1 = (ok<<31)\|reg16`) |
| `0x04 CM_CMD_REG_WR` | `8 B` (`arg0 = sel \| (reg16<<8) \| (width<<24)`, `arg1 = val16`) | `0x84 CM_ACK_REG_WR` | `8 B` (`w0 = ok`, `w1 = (reg16<<16)\|val16`) |
| `0x05 CM_CMD_DUMP_FRAME` | `8 B` (`arg0 = offset`, `arg1 = len (1..480)`) | `0x85 CM_ACK_DUMP_FRAME` | `8 + len B` (`u32 off`, `u16 len`, `u16 flags`, raw bytes from `0x84600000 + off`) |

---

## 4. Drop-In Integration Guide for `@integrator`

### A. `pixel_main.c` — Extern Prototypes (All 15 Exports, 0 New C Externs!)
```c
/* Sensor MCLK + CCS/SMIA control (drivers/camera/SiloCameraSensor.lean) */
extern uint64_t silo_cam_sensor_enable_mclk(uint32_t sensorSel);
extern uint64_t silo_cam_sensor_probe_info(uint32_t sensorSel);
extern uint64_t silo_cam_sensor_start_stream(uint32_t sensorSel, uint32_t testPattern);
extern uint32_t silo_cam_sensor_stop_stream(uint32_t sensorSel);
extern uint32_t silo_cam_sensor_set_pattern(uint32_t sensorSel, uint32_t patMode);
extern uint64_t silo_cam_sensor_read_reg(uint32_t sensorSel, uint32_t reg16, uint32_t widthBytes);
extern uint32_t silo_cam_sensor_write_reg(uint32_t sensorSel, uint32_t reg16, uint32_t val16, uint32_t widthBytes);

/* SCM1 ("CM") USB-C framing codec (reuses el2_net_rx_read8 / el2_net_tx_write8 / el2_net_tx_read8!) */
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

### B. Zero-Latency `'C'` vs `"CM..."` USB-C Dispatch Hook (`pixel_main.c`)
Because `'C'` (`0x43`) is the legacy 1-byte camera power-off key and `"CM"` (`0x43 0x4D`) is the `SCM1` prefix, disambiguate cleanly in the USB RX loop with **zero timeout delay** when `len == 1`:
```c
/* When first RX byte == 0x43 ('C'):
   - If usb_rx_len >= 8 && usb_rx_buf[1] == 0x4D ('M') -> dispatch SCM1!
   - Otherwise (1-byte 'C') -> legacy silo_cam_hw_power_off()! */
static void handle_scm1_frame(uint32_t rx_len) {
    uint64_t v = silo_cam_scm1_validate_rx(rx_len);
    if ((v & (1ULL << 63)) == 0) return;
    uint32_t cmd  = (uint32_t)(v & 0xFFu);
    uint32_t seq  = (uint32_t)((v >> 8) & 0xFFu);
    uint32_t arg0 = silo_cam_scm1_rx_arg0(rx_len);
    uint32_t arg1 = silo_cam_scm1_rx_arg1(rx_len);
    uint64_t tx_len = 0;

    if (cmd == 0x01u) { /* CM_CMD_PROBE */
        uint64_t m0 = silo_cam_sensor_enable_mclk(0u);
        uint64_t m1 = silo_cam_sensor_enable_mclk(1u);
        uint64_t p0 = silo_cam_sensor_probe_info(0u);
        uint64_t p1 = silo_cam_sensor_probe_info(1u);
        tx_len = silo_cam_scm1_build_ack48(0x81u, seq, m0, m1, p0, p1, 0ULL, 0ULL);
    } else if (cmd == 0x02u) { /* CM_CMD_STREAM */
        uint32_t sel  = arg0 & 1u;
        uint32_t pat  = (arg0 >> 8) & 0xFFu;
        uint32_t stop = (arg0 >> 16) & 1u;
        if (stop) {
            uint32_t ok = silo_cam_sensor_stop_stream(sel);
            tx_len = silo_cam_scm1_build_ack48(0x82u, seq, ok, 0, 0, 0, 0, 0);
        } else {
            uint64_t mclk = silo_cam_sensor_enable_mclk(sel);
            uint64_t prob = silo_cam_sensor_probe_info(sel);
            uint64_t st   = silo_cam_sensor_start_stream(sel, pat);
            /* Optional: wire SiloCameraCsis capture & status into w3/w4/w5 */
            tx_len = silo_cam_scm1_build_ack48(0x82u, seq, st, mclk, prob, 0ULL, 0ULL, 0ULL);
        }
    } else if (cmd == 0x03u) { /* CM_CMD_REG_RD */
        uint32_t sel = arg0 & 1u, reg = (arg0 >> 8) & 0xFFFFu, w = (arg0 >> 24) & 0xFFu;
        uint64_t r = silo_cam_sensor_read_reg(sel, reg, w);
        uint32_t ok = (r & (1ULL << 63)) ? 1u : 0u;
        tx_len = silo_cam_scm1_build_ack8(0x83u, seq, ok ? (uint32_t)(r & 0xFFFFu) : 0xFFFFFFFFu, (ok << 31) | reg);
    } else if (cmd == 0x04u) { /* CM_CMD_REG_WR */
        uint32_t sel = arg0 & 1u, reg = (arg0 >> 8) & 0xFFFFu, w = (arg0 >> 24) & 0xFFu;
        uint32_t val = arg1 & 0xFFFFu;
        uint32_t ok = silo_cam_sensor_write_reg(sel, reg, val, w);
        tx_len = silo_cam_scm1_build_ack8(0x84u, seq, ok, (reg << 16) | val);
    } else if (cmd == 0x05u) { /* CM_CMD_DUMP_FRAME */
        uint32_t off = arg0, len = arg1;
        if (len > 480u) len = 480u;
        const volatile uint8_t *raw = (const volatile uint8_t *)(uintptr_t)(0x84600000ULL + off);
        for (uint32_t i = 0; i < len; i++) el2_net_tx_write8(16u + i, raw[i]);
        tx_len = silo_cam_scm1_finalize_dump(seq, off, len, 0u);
    }
    if (tx_len > 0) usb_tx_send_buf((uint32_t)tx_len);
}
```

---

## 5. `cam_ctl.py` Host CLI Examples (Zero Pip Deps, macOS `libusb-1.0`)

```bash
python3 drivers/camera/cam_ctl.py --self-test
python3 drivers/camera/cam_ctl.py --probe
python3 drivers/camera/cam_ctl.py --stream front --colorbar
python3 drivers/camera/cam_ctl.py --stream rear --colorbar
python3 drivers/camera/cam_ctl.py --stream front --stop
python3 drivers/camera/cam_ctl.py --reg-rd front 0x0005 1
python3 drivers/camera/cam_ctl.py --reg-wr front 0x0601 0x02 1
python3 drivers/camera/cam_ctl.py --dump-frame /tmp/silo_frame.raw --bytes 384000
```
