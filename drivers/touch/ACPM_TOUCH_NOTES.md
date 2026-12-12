# Silo EL2 Track B — Pure Lean 4 ACPM Mailbox + S2MPG14 Touch Power-On (`komodo` / Tensor G4)

Pure Lean 4 (zero Linux, zero `Nat`/`Int` runtime symbols, zero heap allocations) bare-metal Exynos ACPM IPC transport and Samsung `S2MPG14` PMIC power-on driver for bringing up the Synaptics S3908 (`S3908TG`) touchscreen on **Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`)**.

---

## 1. Why `acpm_mfd_bus@15500000` Is Not the AP2APM Mailbox

Live device tree on Pixel 9 Pro XL (`komodo`) exposes:
- `/proc/device-tree/acpm_mfd_bus@15500000/s2mpg14mfd@0`
- `/proc/device-tree/acpm_mfd_bus@15510000/s2mpg15mfd@0`

In AOSP `zumapro.dtsi` and `s2mpg14-register.h`:
- `0x15500000` is the `VGPIO_I3C_BASE` / SPEEDY-I3C hardware block owned by the **APM (Active Power Management) Cortex-M firmware**, represented in Linux DT as a virtual bus (`compatible = "google,i2c-acpm"`).
- AP-side Linux (`s2mpg14-core.c` → `acpm_mfd.c` → `acpm_ipc.c`) **never touches `0x15500000` for PMIC register I/O**. Instead, all `s2mpg14_read_reg` / `s2mpg14_update_reg` calls go through **`acpm_ipc`** (`0x15110000` AP2APM mailbox + `0x15700000` APM SRAM) over **ACPM IPC Channel `2`** (`acpm-ipc-channel = <2>` in `zuma-pmic.dtsi:30`).

---

## 2. Exact MMIO Windows Required in `mmio_window_allowed()`

All addresses are verified verbatim from `kernel/devices/google/zumapro/dts/zumapro.dtsi`, `zumapro-usi.dtsi`, `zuma-usb.dtsi`, and `drivers/soc/google/cal-if/zuma/cmucal-sfr.c`:

| Window | Physical Range | Size | Owner / Purpose |
|---|---|---|---|
| **AP2APM Mailbox** (`acpm_ipc` reg[0]) | `0x15110000 .. 0x15110FFC` | 4 KiB | `INTCR0` (`+0x24`), `INTMR0` (`+0x28`), `INTSR0` (`+0x2C`), `INTGR1`/`APM_INTGR` (`+0x40`) |
| **APM Non-Secure SRAM** (`acpm_ipc` reg[1]) | `0x15705000 .. 0x15757FFC` | 332 KiB | Live `struct acpm_framework` (`0x1570A000`) + IPC channel descriptors + TX/RX rings (`dump-base = 0x15705000`, `dump-size = 0x53000`; full SRAM starts at `0x15700000`, first 20 KiB is secure) |
| **`CMU_HSI0`** (`pd_hsi0` clocks) | `0x11000000 .. 0x11003FFC` | 16 KiB | `USI2_HSI0` (`spi_20`) mux (`+0x101C`), div (`+0x181C`), gates (`+0x20BC`, `+0x20FC`, `+0x2100`, `+0x2120`), QCH (`+0x30CC`) |
| **`SYSREG_HSI0`** | `0x11021000 .. 0x11021FFC` | 4 KiB | `USI2_HSI0` `USI_SW_CONF` at `0x1102101C` (`0x2` = SPI, `0x4` = I2C) |
| **`GPIO_PERIC0`** (`pinctrl_11`) | `0x10840000 .. 0x10840FFC` | 4 KiB | `TS1_RESET_L` = `GPP1[1]` (`CON` `+0x20`, `DAT` `+0x24`) |
| **`spi_20`** (`USI2_HSI0`) *(already allowed)* | `0x111D0000 .. 0x111D0FFC` | 4 KiB | `USI_CON` (`+0xC4`) + Exynos SPI registers |

> **Scope isolation:** `silo_acpm_mfd_read`, `silo_acpm_mfd_write`, `silo_acpm_mfd_update`, and `silo_acpm_probe_chipid` ONLY touch the first two windows (`0x15110000..0x15110FFC` and `0x15705000..0x15757FFC`). `silo_acpm_power_on_touch` uses all six.

---

## 3. ACPM SRAM Address Discovery (Fixed `zumapro` Base + Optional FDT)

From `kernel/devices/google/zumapro/dts/zumapro.dtsi:554-570`:

```dts
acpm_ipc {
    compatible = "google,gs-acpm-ipc";
    reg = <0x0 0x15110000 0x01000>, /* AP2APM MAILBOX */
          <0x0 0x15700000 0x58000>, /* APM SRAM region from AP view */
          <0x0 0x1542048C 0x00014>; /* SYSREG_APM.ALIVE_FRC_CTRL0 */
    initdata-base = <0xA000>;
    dump-base = <0x15705000>;       /* Non-secure world base addr */
    dump-size = <0x53000>;          /* Non-secure SRAM size: 332KB */
    acpm-ipc-channel = <12>;
};
```

Because `zumapro` has fixed physical silicon addresses for `acpm_ipc` (`mbox = 0x15110000`, `sram = 0x15700000`, `initdata-base = 0xA000`), `SiloAcpm.lean` reads the live APM firmware's **`struct acpm_framework` at `0x1570A000`** (`0x15700000 + 0xA000`) and **dynamically discovers** the TX/RX ring addresses, queue length, and element size for IPC channel `2` at runtime — so APM firmware updates that shift SRAM ring addresses never break EL2.

If FDT discovery is ever desired for multi-SoC support, `fdt.c` can parse node `compatible = "google,gs-acpm-ipc"`:
- `reg[0]` → AP2APM mailbox base (`0x15110000`)
- `reg[1]` → APM SRAM base (`0x15700000`)
- `initdata-base` → 32-bit offset (`0xA000`)

### Exact APM SRAM Struct Offsets (`fw_header/framework.h`, `CONFIG_GS_ACPM_MODULE`)

All pointers in APM SRAM are 32-bit offsets relative to `sram_base = 0x15700000`:

| Struct & Field | Byte Offset | Meaning (from AP perspective) |
|---|---:|---|
| `acpm_framework.ipc_channels` | `+0x08` | SRAM offset of `struct ipc_channel[]` array |
| `acpm_framework.ipc_ap_max` | `+0x18` | Number of AP IPC channels (`<= 32`) |
| `sizeof(struct ipc_channel)` | `0x48` (72 B) | Stride between channel descriptors |
| `ipc_channel.id` | `+0x00` | Channel ID (match `2` for `s2mpg14mfd`) |
| `ipc_channel.ch.rx_rear` | `+0x10` | **AP `tx_ch.rear`** offset (APM consumes TX) |
| `ipc_channel.ch.rx_front` | `+0x14` | **AP `tx_ch.front`** offset (AP produces TX) |
| `ipc_channel.ch.rx_base` | `+0x18` | **AP `tx_ch.base`** offset (ring base) |
| `ipc_channel.ch.tx_rear` | `+0x28` | **AP `rx_ch.rear`** offset (AP consumes RX) |
| `ipc_channel.ch.tx_front` | `+0x2C` | **AP `rx_ch.front`** offset (APM produces RX) |
| `ipc_channel.ch.tx_base` | `+0x30` | **AP `rx_ch.base`** offset (ring base) |
| `ipc_channel.ch.q_len` | `+0x34` | Ring depth (entries, `>= 3`) |
| `ipc_channel.ch.q_elem_size` | `+0x38` | Entry size in **bytes** (typically `16` = 4 × `u32`) |

### AP2APM Mailbox Register Map (`0x15110000`, `acpm_ipc.h:105-117`)

| Offset | Name | Alias | Usage |
|---:|---|---|---|
| `+0x0024` | `INTCR0` | `AP_INTCR` | Write `1 << ch_id` to clear pending APM→AP IRQ |
| `+0x0028` | `INTMR0` | `AP_INTMR` | Set bit `1 << ch_id` to mask AP GIC IRQ (polled mode) |
| `+0x002C` | `INTSR0` | `AP_INTSR` | Raw APM→AP interrupt status |
| `+0x0040` | `INTGR1` | `APM_INTGR` | **Doorbell:** write `1 << ch_id` (`0x04` for ch 2) to wake APM |

---

## 4. Exact `acpm_mfd` Packet Format (`acpm_mfd.c` & `acpm_mfd.h`)

Each IPC message is 4 × 32-bit little-endian words (`cmd[0..3]`) written to `tx_base + q_elem_size * tx_front`:

- **`cmd[0]`**:
  - `[7:0]` = `reg` (8-bit PMIC register address)
  - `[11:8]` = `type` (PMIC block / slave ID: `0x0` = TOP/COMMON, `0x1` = `I2C_ADDR_PMIC`)
  - `[15:12]` = `channel` (SPEEDY/I3C PMIC channel: `0` = `S2MPG14` main, `1` = `S2MPG15` sub)
  - `[21:16]` = `seq_num` (**MUST be `1..63`, never `0`!** `ACPM_IPC_PROTOCOL_SEQ_NUM = 16`)
- **`cmd[1]`** (request):
  - `FUNC_READ (0)`: `0x00000000`
  - `FUNC_WRITE (1)`: `0x00000001 | ((val & 0xFF) << 8)`
  - `FUNC_UPDATE (2)`: `0x00000002 | ((val & 0xFF) << 8) | ((mask & 0xFF) << 16)`
- **`cmd[2]`** = `0`, **`cmd[3]`** = `0`
- **Response** (`rx_base + q_elem_size * rx_rear`, matched by `(r0 >> 16) & 0x3F == seq_num`):
  - `dest` (for `FUNC_READ`): `(r1 >> 8) & 0xFF`
  - `ret`: `(r1 >> 24) & 0xFF` (`0` = OK; `1` = APM `speedy_rx` fail; `2` = APM `speedy_tx` fail)

---

## 5. Exact `S2MPG14` Registers for `LDO4M` (3.3 V) and `LDO25M` (1.8 V)

Verified from `include/linux/mfd/samsung/s2mpg14-register.h`, `drivers/regulator/s2mpg14-regulator.c:238-281`, `drivers/mfd/s2mpg14-core.c:53-129`, `zuma-pmic.dtsi`, and `zuma-caimito-common-touch.dtsi`:

| Parameter | `LDO4M` (`PP3300_L4M_TS1_AVDD`) | `LDO25M` (`PP1800_L25M_TS1_DVDD`) |
|---|---|---|
| ACPM IPC Channel | `2` | `2` |
| PMIC SPEEDY Channel | `0` (`S2MPG14`) | `0` (`S2MPG14`) |
| Slave Type (`i2c->addr`) | `0x01` (`I2C_ADDR_PMIC`) | `0x01` (`I2C_ADDR_PMIC`) |
| Control Register | `0x2E` (`S2MPG14_PM_L4M_CTRL`) | `0x43` (`S2MPG14_PM_L25M_CTRL`) |
| Voltage Group (`min / step`) | Group 5: `1.80 V / 25 mV` (`64` steps) | Group 4: `0.70 V / 25 mV` (`64` steps) |
| Target Voltage & `vsel` (`[5:0]`) | **3.30 V** → `(3300 - 1800) / 25 = 60 = 0x3C` | **1.80 V** → `(1800 - 700) / 25 = 44 = 0x2C` |
| `vsel_mask` | `0x3F` | `0x3F` |
| `enable_mask` (`s2mpg14-regulator.c`) | **`0x80`** (`_MASK(_7)` = `BIT(7)`, **1-bit enable**) | **`0x80`** (`_MASK(_7)` = `BIT(7)`, **1-bit enable**) |
| Expected Readback (ON) | `0xBC` (`0x80 \| 0x3C`, ignoring bit 6) | `0xAC` (`0x80 \| 0x2C`, ignoring bit 6) |
| Power-On Order (`syna_spi_enable_regulator`) | **1st** (AVDD) | **2nd** (DVDD) |

> **Important hardware detail:** Unlike some S2MPG14 LDOs (e.g. LDO5M/LDO6M which use 2-bit `enable_mask = 0xC0`), **both `LDO4M` and `LDO25M` use 1-bit `S2MPG14_REG_ENABLE_MASK_7 = BIT(7) = 0x80`** (`s2mpg14-regulator.c:239,281`). Updating only `vsel_mask = 0x3F` and `enable_mask = 0x80` preserves bit 6 untouched.

Also available for non-destructive ACPM liveness probing: `S2MPG14_COMMON_CHIPID` (`ch = 0`, `type = 0x00` `I2C_ADDR_TOP`, `reg = 0x0B`).

---

## 6. `CMU_HSI0` (`0x11000000`), `SYSREG_HSI0`, and `TS1_RESET_L` Bring-Up

Verified from `drivers/soc/google/cal-if/zuma/cmucal-sfr.c`, `cmucal-node.c`, `cmucal-vclklut.c`, and `cal-if/ra.c`:

| Register | Physical Addr | Action in `silo_acpm_power_on_touch` |
|---|---|---|
| `CLK_CON_MUX_MUX_CLK_HSI0_USI2` | `0x1100101C` | Set `SELECT[0] = 1` (`OSCCLK_HSI0` = 24.576 MHz, independent of `CMU_TOP`), poll `BUSY[16] == 0` |
| `CLK_CON_GAT_GATE_CLK_HSI0_USI2` | `0x11002120` | Ungate: set `CG_VAL[21] = 1`, clear `AUTO_CG[28] = 0` |
| `CLK_CON_DIV_DIV_CLK_HSI0_USI2` | `0x1100181C` | Set `DIVRATIO[3:0] = 0` (÷1 → 24.576 MHz IPCLK → **6.144 MHz SPI SCLK** < 10 MHz max), poll `BUSY[16] == 0` |
| `CLK_CON_GAT_..._RSTNSYNC_CLK_HSI0_USI2_...` | `0x110020BC` | Ungate (`CG_VAL[21] = 1`, `AUTO_CG[28] = 0`) |
| `CLK_CON_GAT_..._USI2_HSI0_IPCLKPORT_IPCLK` | `0x110020FC` | Ungate (`CG_VAL[21] = 1`, `AUTO_CG[28] = 0`) |
| `CLK_CON_GAT_..._USI2_HSI0_IPCLKPORT_PCLK` | `0x11002100` | Ungate (`CG_VAL[21] = 1`, `AUTO_CG[28] = 0`) |
| `QCH_CON_USI2_HSI0_QCH` | `0x110030CC` | Clear `ENABLE[0] = 0`, set `CLOCK_REQ[1] = 1` (force Q-channel active) |
| `SYSREG_HSI0 + 0x101C` | `0x1102101C` | Glitch-free SPI select: write `0x4` (`I2C`) → `USI_CON (0x111D00C4) = 0` → write `0x2` (`SPI`) |
| `GPIO_PERIC0` `GPP1_CON` / `GPP1_DAT` | `0x10840020` / `0x10840024` | `GPP1[1]` (`TS1_RESET_L`) output: hold low during rail ramp & ≥2 ms, release high, wait ≥50 ms |

---

## 7. Integration Guide (`build_pixel.sh` & `pixel_main.c`)

1. **Allow MMIO windows in `mmio_window_allowed()` (`pixel_main.c`)**:
   ```c
   /* acpm_ipc AP2APM mailbox & non-secure APM SRAM (zumapro.dtsi) */
   if (addr >= 0x15110000ULL && addr <= 0x15110FFCULL) return 1;
   if (addr >= 0x15705000ULL && addr <= 0x15757FFCULL) return 1;
   /* CMU_HSI0 (USI2 clocks), SYSREG_HSI0 (USI2 mux), GPIO_PERIC0 (TS1_RESET_L) */
   if (addr >= 0x11000000ULL && addr <= 0x11003FFCULL) return 1;
   if (addr >= 0x11021000ULL && addr <= 0x11021FFCULL) return 1;
   if (addr >= 0x10840000ULL && addr <= 0x10840FFCULL) return 1;
   ```

2. **Compile & link `drivers/touch/SiloAcpm.lean` in `build_pixel.sh`**:
   ```bash
   "$LEAN_SECRET" -c build/SiloAcpm.c drivers/touch/SiloAcpm.lean
   "$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloAcpm.o build/SiloAcpm.c
   # Add build/SiloAcpm.o to the final $LD command
   ```

3. **Call before `silo_touch_init()` in `pixel_main.c`**:
   ```c
   extern uint64_t silo_acpm_probe_chipid(void);
   extern uint64_t silo_acpm_mfd_read(uint64_t pmicCh, uint64_t slaveType, uint64_t reg);
   extern uint64_t silo_acpm_mfd_update(uint64_t pmicCh, uint64_t slaveType, uint64_t reg, uint64_t val, uint64_t mask);
   extern uint64_t silo_acpm_power_on_touch(void);

   uint64_t pwr_st = silo_acpm_power_on_touch();
   /* Success: (pwr_st >> 32) == 0 -> ldo4 = pwr_st & 0xFF (0xBC), ldo25 = (pwr_st >> 16) & 0xFF (0xAC).
    * Error:   (pwr_st >> 48) == 0xDEAD -> stage in bits [31:16], detail in bits [15:0]. */
   uint64_t touch_raw = silo_touch_init();
   uint64_t touch_p   = touch_raw >> 48; /* NOTE: SiloTouch.lean packs proto in bits [63:48]! */
   ```

   *(Note: In existing `pixel_main.c:572-574`, `touch_p` was compared directly against `1`/`2`, whereas `SiloTouch.lean:336-338` packs `proto` in bits `[63:48]`; shifting `touch_raw >> 48` fixes protocol detection when S3908 comes online!)*

---

## 8. Verified AOSP Source References (`android-gs-caimito-6.1-android16`)

- `android.googlesource.com/kernel/google-modules/soc/gs`:
  - `drivers/soc/google/acpm/acpm_ipc.c`, `acpm_ipc.h`, `acpm_mfd.c`, `fw_header/framework.h`
  - `include/soc/google/acpm_mfd.h`, `include/soc/google/acpm_ipc_ctrl.h`
  - `include/linux/mfd/samsung/s2mpg14-register.h`, `s2mpg14.h`
  - `drivers/regulator/s2mpg14-regulator.c`, `drivers/mfd/s2mpg14-core.c`
  - `drivers/soc/google/cal-if/zuma/cmucal-sfr.c`, `cmucal-node.c`, `cmucal-vclk.c`, `cmucal-vclklut.c`, `cal-if/ra.c`
- `android.googlesource.com/kernel/devices/google/zumapro`:
  - `dts/zumapro.dtsi` (`acpm_ipc@15110000`, SRAM `0x15700000`, `initdata-base = 0xA000`, `acpm_mfd_bus@15500000`)
  - `dts/zumapro-usi.dtsi` (`spi_20@111D0000`, `USI2_HSI0`, `0x101C`)
- `android.googlesource.com/kernel/devices/google/zuma`:
  - `dts/zuma-pmic.dtsi` (`s2mpg14mfd@0`, `acpm-ipc-channel = <2>`, `acpm-speedy-channel = <0>`, `LDO4M`, `LDO25M`)
- `android.googlesource.com/kernel/devices/google/caimito`:
  - `dts/zuma-caimito-common-touch.dtsi` (`m_ldo4_reg` 3.3 V, `m_ldo25_reg` 1.8 V, `gpp1 1`, `reset-active-ms = 2`, `reset-delay-ms = 50`)
- `android.googlesource.com/kernel/google-modules/touch/synaptics_touch`:
  - `syna_gtd/syna_tcm2_platform_spi.c` (`syna_spi_enable_regulator`, `syna_spi_hw_reset`)
