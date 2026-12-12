# Silo EL2 Track 2 — Pure Lean 4 Touchscreen Driver (`komodo` / Tensor G4)

Pure Lean 4 (zero Linux, zero `Nat` runtime symbols, zero heap allocations on the hot path) polled Exynos SPI master and Synaptics TouchComm coordinate decoder for **Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`)**.

## 1. Verified Hardware Identification

From AOSP `kernel/devices/google/caimito` (`android-gs-caimito-6.1-android15-qpr2` / `android-gs-caimito-6.1-android16`):

| Property | Value | Source |
|---|---|---|
| **Touchscreen IC** | **Synaptics ClearPad S3908 (`S3908TG`)** | `dts/zuma-komodo-touch.dtsi` (`synaptics,suffix-fw-name = "S3908TG"`) |
| **DT Node** | `/spi@111D0000/touchscreen@0` (`&spi_20`, `reg = <0>`) | `dts/zumapro-usi.dtsi`, `dts/zuma-caimito-common-touch.dtsi` |
| **DT Compatible** | `"synaptics,tcm-spi"` | `dts/zuma-caimito-common-touch.dtsi` |
| **Linux Driver** | `kernel/google-modules/touch/synaptics_touch/syna_gtd` (`syna_touch.ko`) | `BUILD.bazel`, `insmod_cfg/init.insmod.komodo.cfg` |
| **SPI Controller** | `samsung,exynos-spi` (`BLK_HSI0 USI2_HSI0`, 64-byte FIFO) | `dts/zumapro-usi.dtsi`, `drivers/spi/spi-s3c64xx.c` |
| **SPI Bus Config** | SPI Mode 0 (`CPOL=0, CPHA=0`), 10 MHz max, manual CS (`cs-mode = 0`), `cs-clock-delay = 2`, `fb-delay = 0` | `dts/zuma-caimito-common-touch.dtsi` |
| **Panel Resolution** | `1344 × 2992` (`17 × 38` channels, 19 px/mm) | `dts/zuma-komodo-touch.dtsi` |

---

## 2. Exact MMIO Windows & Pin Map

### Required Window (for `spiInit`, `spiXferByte`, `spiReadRegs`, `touchInit`, `pollTouch`, `pollTouchV2`)

| Peripheral | Physical Base | Size | Purpose |
|---|---|---|---|
| `spi_20` (`BLK_HSI0 USI2_HSI0`) | `0x111D0000` | `0x1000` (4 KiB) | Exynos SPI controller registers + `USI_CON` (`+0xC4`) |

### Optional Auxiliary Windows (only if calling opt-in mux/reset/IRQ helpers)

| Peripheral | Physical Base | Offset(s) | Signal / Purpose |
|---|---|---|---|
| `SYSREG_HSI0` | `0x11020000` | `+0x101C` (`0x1102101C`) | `USI2_HSI0` `USI_SW_CONF`: bits `[2:0]` = `0x2` (`USI_SPI_SW_CONF`), `0x4` (`USI_I2C_SW_CONF`) |
| `GPIO_PERIC0` (`pinctrl_11`) | `0x10840000` | `gpp1`: `+0x20` (`CON`), `+0x24` (`DAT`) | `TS1_RESET_L` = `GPP1[1]` (active-low: 2 ms low, 50 ms post-release wait) |
| `GPIO_CUSTOM_ALIVE` (`pinctrl_1`) | `0x15060000` | `gpn0`: `+0x00` (`CON`), `+0x04` (`DAT`) | `TS1_INT_L` = `GPN0[0]` (active-low ATTN/IRQ) |
| `pd_hsi0` / `CMU_HSI0` | `0x15462A80` / `0x11000000` | — | Power domain (`cal_id = 0xB1380018`) & clocks `VDOUT_CLK_HSI0_USI2_USI`, `GATE_HSI0_USI2_USI` |

---

## 3. Exynos SPI Controller Register Map (`0x111D0000`)

Verified from `kernel/google-modules/soc/gs/drivers/spi/spi-s3c64xx.c` (`compatible = "samsung,exynos-spi"`, `exynos_spi_port_config`):

- `rx_lvl_offset = 15`, `tx_st_done = 25`, `clk_from_cmu = true`, `high_speed = true`
- `samsung,spi-fifosize = <64>` → `fifo_lvl_mask = (64 << 1) - 1 = 0x7F`

| Offset | Register | Key Bitfields |
|---:|---|---|
| `0x00` | `CH_CFG` | `[6]` `HS_EN`, `[5]` `SW_RST`, `[4]` `SLAVE` (`0`=master), `[3]` `CPOL_L`, `[2]` `CPHA_B`, `[1]` `RXCH_ON`, `[0]` `TXCH_ON` |
| `0x04` | `CLK_CFG` | Unused (`clk_from_cmu = true`; CMU provides `4 × SCLK` = 40 MHz for 10 MHz SPI) |
| `0x08` | `MODE_CFG` | `[30:29]` `CH_TSZ` (`0`=byte), `[28:19]` `TRAILCNT` (`0x3FF`), `[18:17]` `BUS_TSZ` (`0`=byte), `[3]` `LOOPBACK`, `[2]` `RXDMA_ON`, `[1]` `TXDMA_ON`, `[0]` `4BURST` |
| `0x0C` | `SLAVE_SEL` | `[9:4]` `NSC_CNT`, `[1]` `AUTO`, `[0]` `SIG_INACT` (`0`=CS low/asserted, `1`=CS high/idle) |
| `0x10` | `INT_EN` | `0` for polled mode |
| `0x14` | `STATUS` | `[25]` `TX_DONE`, `[21:15]` `RX_FIFO_LVL` (`0x7F`), `[12:6]` `TX_FIFO_LVL` (`0x7F`), `[5:2]` overrun/underrun errs, `[1]` `RX_FIFORDY`, `[0]` `TX_FIFORDY` |
| `0x18` | `TX_DATA` | 32-bit write pushes byte into TX FIFO (in byte mode) |
| `0x1C` | `RX_DATA` | 32-bit read pops byte from RX FIFO (in byte mode) |
| `0x20` | `PACKET_CNT` | `[16]` `PACKET_CNT_EN`, `[15:0]` byte count (clocks exact number of bytes in CPU mode) |
| `0x24` | `PENDING_CLR` | `[4:0]` error/trailing clear (write mask `0x1F`, then write `0`) |
| `0x28` | `SWAP_CFG` | `0` for 8-bit transfers |
| `0x2C` | `FB_CLK` | `[1:0]` feedback clock delay (`0` per DTS) |
| `0xC4` | `USI_CON` | `[0]` active-high `USI_RESET` (reset default is `1`; write `0` to release before SPI transactions) |
| `0xC8` | `USI_OPTION` | `[2]` `HWACG_CLKSTOP_ON`, `[1]` `HWACG_CLKREQ_ON` |

---

## 4. Synaptics S3908 TouchComm SPI Protocol

Verified from `syna_gtd/tcm/synaptics_touchcom_core_v1.c`, `core_v2.c`, `func_base.c`, and `func_touch.c`:

- **Protocol Detection (`syna_tcm_detect_device`)**:
  1. Write 1-byte `0x02` (`CMD_IDENTIFY`) in a CS-framed SPI write.
  2. Read 4-byte startup header `[b0, b1, b2, b3]` in a separate CS-framed SPI read (sending dummy `0xFF`).
  3. **TCM v1**: `b0 == 0xA5` (`TCM_V1_MESSAGE_MARKER`), `code = b1`, `payload_len = b2 | (b3 << 8)`.
  4. **TCM v2**: `crc6(header[0..3], 32) == 0` (polynomial `0x03`, init `0x3F`), `code = b0`, `payload_len = b1 | (b2 << 8)`.
- **Deterministic Touch Report Layout (`CMD_SET_TOUCH_REPORT_CONFIG = 0x26`)**:
  `touchInit` programs a compact, byte-aligned 14-byte TouchComm report descriptor:
  ```text
  0x18, 0x08,   // TOUCH_REPORT_NUM_OF_ACTIVE_OBJECTS (8b)
  0x01,         // TOUCH_REPORT_FOREACH_ACTIVE_OBJECT
  0x06, 0x08,   //   TOUCH_REPORT_OBJECT_N_INDEX (8b)
  0x07, 0x08,   //   TOUCH_REPORT_OBJECT_N_CLASSIFICATION (8b: 0=LIFT, 1=FINGER, ...)
  0x08, 0x10,   //   TOUCH_REPORT_OBJECT_N_X_POSITION (16b LE)
  0x09, 0x10,   //   TOUCH_REPORT_OBJECT_N_Y_POSITION (16b LE)
  0x03,         // TOUCH_REPORT_FOREACH_END
  0x00          // TOUCH_REPORT_END
  ```
  followed by `CMD_ENABLE_REPORT (0x05)` with payload `[0x11]` (`REPORT_TOUCH`).
- **TCM v1 Read Transaction (`pollTouch`)**:
  1. CS-framed 4-byte header read → `[0xA5, 0x11, len_lo, len_hi]`.
  2. Bus turnaround delay (`TAT_DELAY_US` ~50–100 µs).
  3. CS-framed continued read → `[0xA5, 0x03 (STATUS_CONTINUED_READ), payload..., 0x5A (EOM)]`.
  4. Extracts first active object (`num_active != 0 && classification != 0`), clamps to `1344 × 2992`, and returns:
     `(pressed <<< 32) | (y <<< 16) | x`.

---

## 5. ABL Handoff Caveats: Power Rails, Reset, Clocks, Firmware & TBN

1. **PMIC Power Rails (CRITICAL — likely OFF at ABL handoff)**:
   - `AVDD` = `S2MPG14_LDO4` (`m_ldo4_reg`, `PP3300_L4M_TS1_AVDD`, **3.3 V**)
   - `DVDD` = `S2MPG14_LDO25` (`m_ldo25_reg`, `PP1800_L25M_TS1_DVDD`, **1.8 V**)
   - In `zuma-pmic.dtsi` and `zuma-caimito-pmic.dtsi`, **neither `m_ldo4_reg` nor `m_ldo25_reg` has `regulator-boot-on` or `regulator-always-on`**. In Linux, `syna_spi_power_on()` enables `AVDD` then `DVDD` through the S2MPG14 PMIC regulator driver (which talks to the APM via Exynos ACPM mailbox / SPMI-I3C). Unless ABL explicitly enabled those two S2MPG14 LDOs before `fastboot boot`, the S3908 will be unpowered and `spi@111D0000` will read all `0x00` or `0xFF` until an ACPM/S2MPG14 power-on command enables `LDO4M` (3.3 V) and `LDO25M` (1.8 V).
2. **Hardware Reset GPIO (`TS1_RESET_L`)**:
   - `GPP1[1]` (`GPIO_PERIC0` at `0x10840020` / `0x10840024`), active-low. After power rails stabilize, `syna_spi_hw_reset()` holds `TS1_RESET_L` low for `2 ms`, releases high, and waits `50 ms` (`synaptics,reset-active-ms = <2>`, `synaptics,reset-delay-ms = <50>`). `touchHwReset` implements this sequence once `0x10840000..0x10840FFC` is allowed.
3. **`BLK_HSI0` Power Domain, USI2 Mux & Clocks**:
   - `spi@111D0000` lives in `pd_hsi0` (`0x15462A80`), the same block as the USB controller ABL uses for `fastboot`, so `pd_hsi0` itself is powered on at fastboot handoff.
   - However, `SYSREG_HSI0 + 0x101C` (`0x1102101C`) must select `USI_SPI_SW_CONF (0x2)` (available via `touchConfigureUsiMux`), and the CMU `VDOUT_CLK_HSI0_USI2_USI` / `GATE_HSI0_USI2_USI` (`CMU_HSI0` `0x11000000`) clock gate must be unmasked for SCLK to toggle. If `GATE_HSI0_USI2_USI` is left gated by ABL, `waitRxFifoAtLeast` will safely time out and return `0` without hanging EL2.
4. **Firmware Persistence (NO Host Firmware Load Required)**:
   - Unlike TDDI/HDL panels, **Synaptics S3908 (`S3908TG`) stores Application Firmware in on-chip flash**. Once `AVDD`/`DVDD` are up and `TS1_RESET_L` is released, the IC boots directly from internal flash into `MODE_APPLICATION_FIRMWARE (0x01)` and emits `REPORT_IDENTIFY (0x10)` on SPI. No firmware download from EL2 is required.
5. **Touch Bus Negotiator (`tbn,mode = <2>`)**:
   - Under Android/Linux, `spi@111D0000` is shared with the Always-On Compute (AOC) co-processor for LPWG/AOD via `touch_bus_negotiator` (`CONFIG_TOUCHSCREEN_TBN_AOC_CHANNEL_MODE=y`). In zero-Linux EL2, AOC firmware is never loaded by Linux, so there is no AOC bus contention (though pin mux defaults for the shared `GPB10[4..7]` SPI lines should be verified on live hardware if MISO stays stuck).

---

## 6. Integration Notes (when wiring into `silo-el2`)

1. Add the SPI20 window to `mmio_window_allowed()` in `pixel_main.c`:
   ```c
   if (addr >= 0x111D0000ULL && addr <= 0x111D0FFCULL) return 1; /* spi_20 (USI2_HSI0) */
   ```
   (Optionally also allow `0x11021000..0x11021FFC`, `0x10840000..0x10840FFC`, `0x15060000..0x15060FFC` if invoking `silo_touch_configure_usi_mux`, `silo_touch_hw_reset`, or `silo_touch_attn_active`.)
2. Compile `drivers/touch/SiloTouch.lean` alongside `SiloEl2.lean`:
   ```bash
   "$LEAN_SECRET" -c build/SiloTouch.c drivers/touch/SiloTouch.lean
   "$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloTouch.o build/SiloTouch.c
   ```
3. C extern declarations:
   ```c
   extern uint64_t silo_spi_init(void);
   extern uint64_t silo_spi_xfer_byte(uint64_t tx);
   extern uint64_t silo_spi_read_regs(uint64_t cmd, uint64_t nBytes);
   extern uint64_t silo_touch_init(void);
   extern uint64_t silo_touch_poll(void);          /* (pressed << 32) | (y << 16) | x */
   extern uint64_t silo_touch_poll_v2(uint64_t seqBit);
   ```

---

## 7. Verified AOSP Source References

- `android.googlesource.com/kernel/devices/google/caimito` (`android-gs-caimito-6.1-android15-qpr2`):
  - `dts/zumapro-komodo-mp.dts`, `dts/zumapro-komodo-common.dtsi`
  - `dts/zuma-komodo-touch.dtsi` (`S3908TG`, `1344x2992`, `17x38`)
  - `dts/zuma-caimito-common-touch.dtsi` (`&spi_20`, `synaptics,tcm-spi`, `m_ldo4_reg`/`m_ldo25_reg`, `gpp1 1`, `gpn0 0`, `tbn`)
  - `dts/zuma-caimito-pmic.dtsi`, `BUILD.bazel`, `insmod_cfg/init.insmod.komodo.cfg`
- `android.googlesource.com/kernel/devices/google/zumapro` (`android-gs-caimito-6.1-android16`):
  - `dts/zumapro-usi.dtsi` (`spi_20: spi@111D0000`, `USI2_HSI0`, `samsung,usi-offset = <0x101C>`, `fifosize = <64>`)
  - `dts/zumapro-pm-domains.dtsi` (`pd_hsi0@15462A80`, `cmu_id = 0x11000000`)
  - `dts/zumapro.dtsi`, `dts/zumapro-pinctrl.dtsi` (`pinctrl_1@15060000`, `pinctrl_11@10840000`)
- `android.googlesource.com/kernel/devices/google/zuma` (`android-gs-caimito-6.1-android16`):
  - `dts/zuma-usb.dtsi` (`sysreg_hsi0@11020000`)
  - `dts/zuma-pmic.dtsi` (`S2MPG14_LDO4`, `S2MPG14_LDO25`)
- `android.googlesource.com/kernel/google-modules/soc/gs` (`android-gs-caimito-6.1-android16`):
  - `drivers/spi/spi-s3c64xx.c` (Exynos SPI register map, `flush_fifo`, `enable_datapath`, `exynos_usi_init`, `exynos_spi_port_config`)
  - `drivers/pinctrl/gs/pinctrl-gs.c` (`zumapro_pin_peric0` `gpp1` @ `0x20`, `zumapro_pin_custom` `gpn0` @ `0x00`)
- `android.googlesource.com/kernel/google-modules/touch/synaptics_touch` (`android-gs-caimito-6.1-android16`):
  - `syna_gtd/syna_tcm2.c`, `syna_gtd/syna_tcm2_platform_spi.c`
  - `syna_gtd/tcm/synaptics_touchcom_core_dev.h`, `core_v1.c`, `core_v2.c`, `func_base.c`, `func_touch.c`, `func_touch.h`
