# SiloBluetooth — Onboard Broadcom `BCM4390` Bluetooth 5.4 HCI UART Notes

Target: **Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`, zero Linux)**  
Driver: `drivers/bt/SiloBluetooth.lean` (7 exports, 4 kernel-checked `decide` proof bundles, 0 `lean_*` runtime symbols reachable from exports, 0 new C externs).

---

## 1. Verified AOSP `android-gs-caimito-6.1-android16` Hardware Map

Every register address, bitmask, clock, and GPIO power sequence below is verified verbatim from the Pixel 9 Pro XL (`zumapro-komodo-mp.dts` -> `zumapro-caimito-common.dtsi` -> `zumapro-board-bluetooth.dtsi`) device tree and Google/Samsung kernel drivers:

| Resource | Exact Address / Value | AOSP Source Citation |
|---|---|---|
| **Bluetooth HCI UART** | **`serial_18: serial@155D0000`** (`BLK_ALIVE APM_USI1_INT_UART`, 4 KiB, **256 B FIFO**, dedicated non-GPIO BT pads, always-on domain!) | `zumapro-board-bluetooth.dtsi:60-62`; `zumapro-usi.dtsi:65, 985-1004` |
| **SYSREG USI1 Mux** | `SYSREG_APM` (`0x154204E0`) + `0x04` = **`0x154204E4`** (`USI_SW_CONF[2:0] = 0x1` UART) | `zumapro-usi.dtsi:81-84, 1000-1001`; `exynos_tty.c:299-300, 2656` |
| **CMU_APM Base** | **`0x15400000`** (`BLK_ALIVE`, always-on) | `cal-if/zuma/cmucal-sfr.c:22` |
| **CMU_APM Parent Muxes** | `MUX_CLKCMU_APM_FUNC = 0x15401000` (READ-ONLY!), `MUX_CLKCMU_APM_FUNCSRC = 0x15401004` (READ-ONLY!) — **never modified** so shared `APM_NOC` & `APM_I3C_PMIC` clocks stay untouched! | `cmucal-sfr.c:113-114`; `cmucal-node.c:171-181, 1560-1566` |
| **CMU_APM Private UART Div** | `DIV_CLK_APM_USI1_UART = 0x15401818` (`DIVRATIO[6:0]`, `BUSY[16]`, `AUTO[28]`) — dynamically normalized to **`24.576 MHz`** (`/1` for `OSCCLK_APM`, `/16` for `PLL_ALV_DIV2`, `/8` for `DIV4`, `/4` for `DIV8`, `/2` for `DIV16`) | `cmucal-sfr.c:406, 4984-4986`; `cmucal-node.c:1563`; `zumapro.dtsi:125, 138` |
| **CMU_APM Gates & QCH** | `GATE_APM_FUNC = 0x154020D4`, `GOUT_IPCLK = 0x154020F4`, `GOUT_PCLK = 0x154020F8`, `GOUT_RSTNSYNC = 0x15402148` (`MANUAL[20]=1, CG_VAL[21]=1, AUTO[28]=0` -> `0x00300000`), `QCH_APM_USI1_UART_INT = 0x1540306C` (`ENABLE[0]=0, CLOCK_REQ[1]=1`) | `cmucal-sfr.c:670, 688-695, 2882, 5766-5846, 12394-12396` |
| **`BT_REG_ON`** (`shutdown-gpios`) | **`gpn8-0`** (`GPIO_CUSTOM_ALIVE 0x15060000` + `0x100`: `CON=0x15060100`, `DAT=0x15060104`, `PUD=0x15060108`, `ACTIVE_HIGH`) | `zumapro-board-bluetooth.dtsi:12-20, 69`; `pinctrl-gs.c:437-447` |
| **`BT_DEV_WAKE`** (`device-wakeup-gpios`) | **`gpn9-0`** (`GPIO_CUSTOM_ALIVE 0x15060000` + `0x120`: `CON=0x15060120`, `DAT=0x15060124`, `PUD=0x15060128`, `ACTIVE_HIGH`) | `zumapro-board-bluetooth.dtsi:21-28, 71`; `pinctrl-gs.c:437-448` |
| **`BT_HOST_WAKE`** (`host-wakeup-gpios`) | **`gpa5-6`** (`GPIO_FAR_ALIVE 0x154E0000` + `0x00`: `CON=0x154E0000`, `DAT=0x154E0004` bit 6, **read-only** so `gpa5-0..3` Modem/WLAN lines are never disturbed!) | `zumapro-board-bluetooth.dtsi:31-37, 70`; `pinctrl-gs.c:452-454` |
| **`BT_BLE_DBO_LE`** (`bt-ble-dbo-le-gpios`) | **`gpp24-3`** (`GPIO_PERIC1 0x10C40000` + `0x60`: `CON=0x10C40060[15:12]`, `DAT=0x10C40064[3]`, `PUD=0x10C40068[15:12]`, **RMW pin 3 only**!) — **hardware D-Flip-Flop latch clock for `BT_REG_ON`!** (`LOW -> HIGH -> LOW` latches `gpn8-0` onto `BCM4390`) | `zumapro-board-bluetooth.dtsi:52-59, 72`; `pinctrl-gs.c:537`; `nitrous.c:570-583, 614-647` |
| **Power Rails** | `BCM4390` BT shares the always-on `VSYS_PWR_WLAN_BT` / `VDDIO_1V8` board rails — `nitrous.c` uses **zero PMIC regulator calls**, only `BT_REG_ON` LOW -> `gpp24-3` latch pulse (30 ms) -> `BT_REG_ON` HIGH -> `gpp24-3` latch pulse + `BT_DEV_WAKE` HIGH (120 ms)! | `google-modules/bluetooth/broadcom/nitrous.c:570-659`; `zuma-caimito-pmic.dtsi:193` |
| **UART Pinmux Safety** | `serial_18` (`APM_USI1_INT_UART`) uses dedicated internal/BT pads (NO `pinctrl-0` on `serial_18` in `zumapro-usi.dtsi:986-1004`). **Do NOT mux `gpa3-0..3`** — `gpa3-2/3` are `S5910_BB` SPMI for the Exynos 5400 5G modem! | `zumapro-usi.dtsi:985-1004`; `drivers/modem/MODEM_PCIE_NOTES.md:49-50` |
| **Baud Rate (`115200 8N1`)** | `24,576,000 / (16 * 115200) - 1 = 12.333` -> **`UBRDIV = 12` (`+0x28`), `UFRACVAL = 5` (`+0x2C`, `.has_fracval = 1`)** -> achieved `115,380` baud (`+0.16%` error), `UMCON = 0x11` (auto RTS/CTS AFC enabled), `USI_CON (+0xC4)` pulsed `1 -> 0`, `USI_OPTION (+0xC8) = 0x2` (`CLKREQ_ON`) | `exynos_tty.c:289-295, 1906-1938, 2268-2341, 3273-3296`; `serial_s3c.h` |

---

## 2. Exact `mmio_window_allowed()` Additions (`pixel_main.c`)

`GPIO_CUSTOM_ALIVE` (`0x15060000..0x15060FFC`) and `GPIO_FAR_ALIVE` (`0x154E0000..0x154E0FFC`) are **already allowed** in `pixel_main.c`. Add these **3 always-on `BLK_ALIVE` windows** (100% SError-safe):

```c
/* CMU_APM (BLK_ALIVE always-on: APM_USI1_INT_UART divider, gates, QCH) */
if (addr >= 0x15400000ULL && addr <= 0x15403FFCULL) return 1;
/* SYSREG_APM (BLK_ALIVE always-on: USI_SW_CONF for serial_18 @ 0x154204E4) */
if (addr >= 0x15420000ULL && addr <= 0x15420FFCULL) return 1;
/* serial_18 (BLK_ALIVE APM_USI1_INT_UART @ 0x155D0000, BCM4390 Bluetooth 5.4 HCI UART) */
if (addr >= 0x155D0000ULL && addr <= 0x155D0FFCULL) return 1;
```

---

## 3. Drop-In Integration (`build_pixel.sh` & `pixel_main.c`)

### `build_pixel.sh` (2 lines + link `.o`)
```bash
"$LEAN_UNIFIED" -c build/SiloBluetooth.c drivers/bt/SiloBluetooth.lean
"$CC" $CFLAGS -c build/SiloBluetooth.c -o build/SiloBluetooth.o
```
*(Add `build/SiloBluetooth.o` to the linker command. Reuses ONLY `el2_hw_read32`, `el2_hw_write32`, `el2_delay_ms` — 0 `lean.h` changes!)*

### C Prototypes (`pixel_main.c`)
```c
extern uint64_t silo_bt_probe_safe(void);
extern uint64_t silo_bt_power_and_hci_probe(void);
extern uint64_t silo_bt_read_bd_addr(void);
extern void     silo_bt_power_off(void);
extern uint64_t silo_bt_le_scan_start(void);
extern uint64_t silo_bt_le_scan_stop(void);
extern uint64_t silo_bt_le_poll_adv(void);
```

### Usage & Bit Unpacking
```c
/* 1. Default boot (100% read-only, 0 writes, 0 delays, SError-safe): */
uint64_t bt_safe = silo_bt_probe_safe();
/* [63:56]='B'(0x42) | [55:48]=(hostWake<<2)|(devWake<<1)|regOn |
   [47:40]=(funcMux<<4)|sysregSw | [39:32]=divRatio | [31:16]=clkBits | [15:0]=conBits */

/* 2. On-demand live BCM4390 Bluetooth 5.4 HCI bring-up & probe: */
uint64_t bt = silo_bt_power_and_hci_probe();
uint32_t reset_ok = (uint32_t)((bt >> 63) & 1ULL);
if (reset_ok) {
  uint32_t ver_ok   = (uint32_t)((bt >> 62) & 1ULL);
  uint32_t bd_ok    = (uint32_t)((bt >> 61) & 1ULL);
  uint32_t mfg_id   = (uint32_t)((bt >> 40) & 0xFFFFULL); /* 0x000F = Broadcom */
  uint32_t lmp_sub  = (uint32_t)((bt >> 24) & 0xFFFFULL);
  uint32_t hci_ver  = (uint32_t)((bt >> 16) & 0xFFULL);   /* 0x0D = BT 5.4 */
  uint32_t rx_bytes = (uint32_t)(bt & 0xFFFFULL);
} else {
  /* Non-zero diagnostic word when reset_ok == 0:
     [55:48]=postSysregSw | [47:40]=(postFuncSrc<<4)|postFuncMux |
     [39:32]=postDivRatio | [31:24]=umstat8 |
     [23:16]=(gpp24Dat[3]<<7)|(gpn9Dat[0]<<6)|(gpn8Dat[0]<<5)|(gpa5Dat[6]<<4)|(ufstat&0xF) |
     [15:0]=rx_bytes */
}

uint64_t bd = bd_ok ? silo_bt_read_bd_addr() : 0ULL;
/* Print canonical BD_ADDR: %02x:%02x:%02x:%02x:%02x:%02x from (bd>>40)..(bd&0xFF) */

/* 3. Optional zero-idle-power shutdown after probe: */
silo_bt_power_off();

/* 4. On-demand BLE passive scan (requires BT_REG_ON / gpn8-0 HIGH): */
uint64_t sc = silo_bt_le_scan_start();
/* Sends HCI 0x200B (01 0B 20 07 00 60 00 30 00 00 00, passive 60ms/30ms) +
 * HCI 0x200C(1,1) (01 0C 20 02 01 01).
 * Returns (allOk<<63) | (paramsOk<<62) | (enableOk<<61) | rxBytes16. */
uint64_t adv = silo_bt_le_poll_adv();
/* Parses HCI 0x3E subevent 0x02 (LE_Advertising_Report).
 * Returns (ok<<63) | ((rssi&0xFF)<<56) | addr48 (0 on timeout/powered off).
 * Note: negative BLE RSSI (-127..-1 dBm) already has bit 7 = 1, so [63:56] holds
 * the exact signed int8_t dBm alongside ok=1 in bit 63. */
uint64_t st = silo_bt_le_scan_stop();
/* Sends HCI 0x200C(0,0) (01 0C 20 02 00 00); returns (ok<<63) | rxBytes16. */
```

---

## 4. Verification Results

- **Lean 4 (`lean4-stack-v4` `-c`)**: 0 errors; all 4 kernel-checked `decide` proof bundles verified:
  1. `exynos_115200_baud_and_apm_div_verified` (`UBRDIV=12`, `UFRACVAL=5`, `115,380` baud `< 0.2%` error, all 5 `CMU_APM` clock-mux divider cases).
  2. `hci_opcodes_broadcom_and_packing_verified` (`HCI_RESET=0x0C03`, `READ_LOCAL_VERSION=0x1001`, `READ_BD_ADDR=0x1009`, Broadcom `0x000F`, `HCI_Command_Complete` status validation, 48-bit `BD_ADDR` & probe word packing).
  3. `bt_mmio_alignment_and_windows_verified` (4-byte alignment & exact `BLK_ALIVE` offsets).
  4. `ble_scan_opcodes_and_adv_report_verified` (`0x200B`/`0x200C` LE wire bytes `0B 20`/`0C 20`, `0x04 0x3E` / subevent `0x02` constants, `HCI_Command_Complete` validation, `packLeAdvReport`).
- **Offline Zero-Alloc Check + Freestanding AArch64 `ld.lld -pie -nostdlib --gc-sections`**: `ZERO_ALLOC_OK` grep on generated C, `LINK_OK 33K` (combined with `SiloNfcFp` + `SiloBeeperHttp`) with **0 undefined `lean_*` symbols** reachable from exports.
- **Host C Mock-UART Smoke Test (`SMOKE_ALL_PASS`)**: verified exact `01 0B 20 07 00 60 00 30 00 00 00` + `01 0C 20 02 01 01` TX, non-`0x02` LE meta subevent skipping, `0x3E/0x02` report parsing (`11:22:33:44:55:66`, `-55 dBm` -> `0xC900112233445566`), `01 0C 20 02 00 00` stop, and `BT_REG_ON=0` safety guard returning `0`.
- **Previous Bring-Up Host Smoke Test (`3/3 PASS`)**: verified `gpp24-3` D-Flip-Flop rising-edge latch of `BT_REG_ON` (strict RMW preserving `gpp24-0..2`), `MANUAL|CG_VAL` (`0x00300000`) `CMU_APM` clock ungate, 5-divider sweep `{0, 1, 3, 7, 15}` with `UMCON=0x01` (`RTS=1, AFC=0`), `HCI_RESET` (`0x0C03`), `HCI_READ_LOCAL_VERSION_INFO` (`MFG=0x000F` Broadcom, `HCI=0x0D` BT 5.4, `LMP=0x220E`), `HCI_READ_BD_ADDR` (`11:22:33:44:55:66`), worst-case timeout **`<= 350 ms`**, non-zero `resetOk=0` diagnostic word, and clean `silo_bt_power_off`.
