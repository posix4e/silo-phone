# Silo EL2 Track C — DWC3 USB-C High-Speed Gadget & VolDown→Fastboot Reboot Root Cause

Verified directly against AOSP `android-gs-caimito-6.1-android15` / `android16` and `android14-6.1`:
- USB / DWC3: `drivers/usb/dwc3/{core.h,gadget.h,gadget.c,ep0.c}`, `dts/{zuma-usb.dtsi,zumapro-usb.dtsi,zuma-caimito-usb.dtsi}`
- Reboot & GPIO: `power/reset/{pixel-zuma-reboot.c,pixel-gs101-reboot.c}`, `bms/{max77779_sp.c,max77779_sp_i2c.c,max77779_sp.h,max77779_v20240115_regs.h}`, `dts/{zumapro.dtsi,zumapro-common.dtsi,zumapro-caimito-common.dtsi,zumapro-komodo-mp.dts,zuma-max777xx.dtsi,zuma-caimito-battery.dtsi}`, `pinctrl/gs/{pinctrl-gs.c,pinctrl-samsung.c}`, `drivers/firmware/psci/psci.c`

---

## Part 1 — Pure-Lean DWC3 USB-C High-Speed Device Gadget (`SiloUsb.lean`)

### 1.1 Verified DWC3 MMIO Windows (`usb@11210000`)

Add this manifest window to `mmio_window_allowed(uint64_t addr)` in `pixel_main.c`:

```c
/* usb@11210000 Synopsys DWC3 Global + Device + DEPCMD registers (0xC100..0xCFFC) */
if (addr >= 0x1121C000ULL && addr <= 0x1121CFFCULL) return 1;

/* Optional read-only S2MPU check: s2mpu_s0_hsi0@11070000 CTRL0 (+0x00, bit 0 == 0 means bypass) */
if (addr >= 0x11070000ULL && addr <= 0x1107000CULL) return 1;
```

> **QEMU Pre-Flight Mock Note (`g_hw.is_qemu_virt` in `el2_hw_read32`):**
> Add these lines inside `if (g_hw.is_qemu_virt)` so `silo_usb_probe()` and `silo_usb_init()` pass cleanly in QEMU without timing out:
> ```c
> if (addr == 0x1121C120ULL) return 0x5533330Au; /* DWC3 GSNPSID mock */
> if (addr == 0x1121C70CULL) return 0x00400000u; /* DSTS: DEVCTRLHLT=1, HS */
> if (addr == 0x1121C704ULL) return 0x00000000u; /* DCTL: CSFTRST cleared */
> if (addr >= 0x1121C800ULL && addr <= 0x1121C8FCULL) return 0x00000000u; /* DEPCMD: CMDACT=0 */
> ```

Key DWC3 registers touched by `SiloUsb.lean`:

| Physical Addr | Offset | Register | Role |
| :--- | :--- | :--- | :--- |
| `0x1121C100` | `0xC100` | `GSBUSCFG0` | Enable AXI `INCR4/8/16` bursts (`\|= 0xF`) |
| `0x1121C110` | `0xC110` | `GCTL` | Ensure `PRTCAPDIR[13:12] = 2` (Device); **never** touch `CORESOFTRESET` (bit 11) |
| `0x1121C120` | `0xC120` | `GSNPSID` | Non-destructive liveness probe (`0x5533xxxx` / `0x3331xxxx` when `pd_hsi0` is live) |
| `0x1121C400..0C` | `0xC400..0C` | `GEVNT*(0)` | Event Buffer 0 (`4096 B`, `GEVNTSIZ = 0x80001000` polled `INTMASK=1`) |
| `0x1121C700` | `0xC700` | `DCFG` | High-Speed (`DEVSPD[2:0] = 0`), `DEVADDR[9:3]` updated on `SET_ADDRESS` |
| `0x1121C704` | `0xC704` | `DCTL` | Pulse `CSFTRST` (bit 30) only; set `RUN_STOP` (bit 31) to attach to Mac |
| `0x1121C708` | `0xC708` | `DEVTEN` | `0x080F`: `DISCONN \| USBRST \| CONNDONE \| ULSTCNG \| EVNTOVERFLOW` |
| `0x1121C70C` | `0xC70C` | `DSTS` | `DEVCTRLHLT` (bit 22), `CONNECTSPD[2:0]` (`0=HS`, `1=FS`) |
| `0x1121C720` | `0xC720` | `DALEPENA` | `0x03` (EP0 OUT/IN), expanded to `0x0F` (+ EP1 OUT/IN) on `SET_CONFIGURATION(1)` |
| `0x1121C800..3C` | `0xC800 + 0x10*n` | `DEPCMD*(0..3)` | Physical EP0 OUT (`0`), EP0 IN (`1`), EP1 OUT (`2`), EP1 IN (`3`) |

> **Why ABL Handoff Works Without PHY/TCPC Re-Init:**
> Right after `fastboot boot`, ABL has already powered `pd_hsi0`, tuned `usbdrd_phy0` (`eUSB2 v0x701`), negotiated UFP/Sink on `max77759tcpc@0x25`, and programmed `eusb-repeater@0x3E` in Device mode (`0x50 = 0x0A`). By pulsing **only `DCTL.CSFTRST`** (and **never `GCTL.CORESOFTRST`**), DWC3 resets its device FSM & FIFOs while leaving the USB2/eUSB2 PHY and Type-C link completely intact.

### 1.2 16 KiB DMA Buffer Layout (`g_usb_dma`, 4 KiB-aligned)

All DMA structures and driver state live inside a single 16 KiB (`0x4000` bytes), 4 KiB-aligned physical buffer passed once to `silo_usb_init(dmaPhysBase)`. Lean accesses it exclusively by bounds-checked 4-byte offsets via `el2_usb_dma_read32` / `el2_usb_dma_write32` / `el2_usb_dma_sync`:

| Offset | Size | Purpose |
| :--- | :--- | :--- |
| `0x0000` | `0x1000` (4096 B) | Event Buffer 0 (`GEVNTADRLO/HI`, 1024 × 32-bit event slots) |
| `0x1000` | `0x0040` (64 B) | EP0 TRB (`CONTROL_SETUP` / `CONTROL_DATA` / `CONTROL_STATUS2` / `CONTROL_STATUS3`) |
| `0x1040` | `0x0040` (64 B) | Bulk OUT (`EP1 OUT`, physical EP 2) TRB |
| `0x1080` | `0x0040` (64 B) | Bulk IN (`EP1 IN`, physical EP 3) TRB |
| `0x1100` | `0x0040` (64 B) | 8-byte EP0 USB `SETUP` packet buffer (cacheline-isolated) |
| `0x1200` | `0x0200` (512 B) | EP0 Control Data buffer (Device / DevQual / Config / OtherSpeed / String 0..3) |
| `0x1400` | `0x0400` (1024 B) | Bulk OUT (`EP1 OUT`) 512 B RX payload buffer |
| `0x1800` | `0x0400` (1024 B) | Bulk IN (`EP1 IN`) 512 B TX payload buffer |
| `0x1C00` | `0x004C` (76 B) | CPU-only Driver Control Block (`dmaPhysLo/Hi`, `evtOffset`, `ep0State`, `configured`, `devAddr`, `speed`, `bulkInBusy`, `bulkOutReady/Len/Pos/Active`, `rscIdx`, counters) |

### 1.3 C & Assembly Integration Snippet (`pixel_main.c` + `build_pixel.sh`)

#### 1. Add DMA boundary functions to `pixel_main.c`:

```c
/* Exported from drivers/usb/SiloUsb.lean */
extern uint64_t silo_usb_probe(void);
extern uint64_t silo_usb_init(uint64_t dmaPhysBase);
extern uint64_t silo_usb_poll(void);
extern uint64_t silo_usb_tx_word(uint64_t word, uint64_t nbytes);
extern uint64_t silo_usb_rx_word(void);
extern uint64_t silo_usb_rx_byte(void);
extern uint64_t silo_usb_status(void);

#define USB_DMA_SIZE 0x4000ULL
static uint8_t g_usb_dma[USB_DMA_SIZE] __attribute__((aligned(4096)));

uint32_t el2_usb_dma_read32(uint64_t off) {
    if ((off & 3ULL) != 0 || off + 4ULL > USB_DMA_SIZE) return 0;
    return *(volatile uint32_t *)(uintptr_t)(g_usb_dma + off);
}

lean_obj_res el2_usb_dma_write32(uint64_t off, uint32_t val) {
    if ((off & 3ULL) != 0 || off + 4ULL > USB_DMA_SIZE) return lean_box(0);
    *(volatile uint32_t *)(uintptr_t)(g_usb_dma + off) = val;
    return lean_box(0);
}

lean_obj_res el2_usb_dma_sync(uint64_t off, uint64_t len, uint64_t dir) {
    if (off >= USB_DMA_SIZE) return lean_box(0);
    if (len > USB_DMA_SIZE - off) len = USB_DMA_SIZE - off;
    uint64_t start = ((uint64_t)(uintptr_t)g_usb_dma + off) & ~63ULL;
    uint64_t end   = (uint64_t)(uintptr_t)g_usb_dma + off + len;
    for (uint64_t a = start; a < end; a += 64ULL) {
        if (dir == 0) {
            __asm__ __volatile__("dc cvac, %0" :: "r"(a) : "memory");  /* CPU -> DWC3 */
        } else {
            __asm__ __volatile__("dc civac, %0" :: "r"(a) : "memory"); /* DWC3 -> CPU */
        }
    }
    __asm__ __volatile__("dsb sy" ::: "memory");
    return lean_box(0);
}
```

#### 2. Probe, initialize, and poll inside `pixel_main.c`:

```c
/* One-shot probe & init right after the UFS / Touch probes */
uint64_t usb_p = silo_usb_probe();
uint64_t usb_i = 0;
if ((usb_p >> 32) != 0 && (usb_p >> 32) != 0xFFFFFFFFULL) {
    usb_i = silo_usb_init((uint64_t)(uintptr_t)g_usb_dma);
}
con_puts("USB DWC3 0x11210000: ID="); con_puthex(usb_p >> 32);
con_puts(" DSTS="); con_puthex(usb_p & 0xFFFFFFFFULL);
con_puts(" INIT="); con_puthex(usb_i); con_puts("\n");

/* Inside the live telemetry for (;;) loop: */
if ((usb_i >> 32) != 0) {
    (void)silo_usb_poll();
    /* Echo any host console byte back over EP1 IN, or handle single-key commands */
    uint64_t rxb = silo_usb_rx_byte();
    if (rxb >> 8) {
        uint8_t ch = (uint8_t)(rxb & 0xFFu);
        (void)silo_usb_tx_word((uint64_t)ch, 1);
    }
}
```

#### 3. Add to `build_pixel.sh`:

```bash
"$LEAN_SECRET" -c build/SiloUsb.c drivers/usb/SiloUsb.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloUsb.o build/SiloUsb.c
# Append build/SiloUsb.o to the final $LD command
```

#### 4. Connect from Mac host:

```bash
python3 drivers/usb/host_console.py
# Or just verify USB enumeration & descriptors:
python3 drivers/usb/host_console.py --probe
# Or check via macOS ioreg:
ioreg -p IOUSB -l -w 0 | grep -A 10 "Silo EL2 Console"
```

### 1.4 Verification Performed on `SiloUsb.lean`

- Compiled with `lean -c` → **0 errors, 0 warnings**, all 4 `decide` theorem blocks verified (`dwc3_offsets_valid`, `dma_offsets_valid`, `event_decoders_correct`, `vid_pid_and_cfg_len_correct`).
- Verified **0 `lean_nat*` / `lean_int*` / `lean_string*` / `lean_array*` / `lean_*_once`** symbols in `build/SiloUsb.c`.
- Cross-compiled with freestanding `aarch64-unknown-none-elf` `clang -I ../../include` → **0 errors**.
- `nm -u build/SiloUsb.o` shows ONLY `el2_hw_read32`, `el2_hw_write32`, `el2_usb_dma_read32`, `el2_usb_dma_write32`, `el2_usb_dma_sync` (plus GC-stripped `initialize_Init`, `lean_alloc_ctor`, `lean_dec_ref`).

---

## Part 2 — Root-Cause & Fix: Why `silo_reboot_to_fastboot` Didn't Land in Fastboot on VolDown

### 2.1 Check A — `KEY_VOLUMEDOWN` GPIO Pin Verification on `komodo` (`zumapro`)

Verified directly against AOSP `android-gs-caimito-6.1-android15`:
- `zumapro-komodo-mp.dts` → `zumapro-caimito-common.dtsi` → `zumapro-common.dtsi` (zero board overrides on `gpio_keys` or `gpa4`/`gpa6`):
  - `KEY_VOLUMEDOWN` (code 114): **`gpa4-1`**, `EXYNOS_PIN_FUNC_EINT (0xF)`, `EXYNOS_PIN_PULL_NONE (0)` (external 1.8 V board pull-up), active-low.
  - `KEY_POWER` (code 116): **`gpa4-0`**, `EXYNOS_PIN_FUNC_EINT (0xF)`, `EXYNOS_PIN_PULL_UP (3)`, active-low.
  - `KEY_VOLUMEUP` (code 115): **`gpa6-2`**, `EXYNOS_PIN_FUNC_EINT (0xF)`, `EXYNOS_PIN_PULL_NONE (0)` (external pull-up), active-low.
- `pinctrl-gs.c` (`zumapro_pin_alive`, `bank_type_7`: `CON=+0x00, DAT=+0x04, PUD=+0x08, DRV=+0x0C`):
  - `pinctrl_0` (`GPIO_ALIVE`) = `0x154D0000`
  - `gpa4` bank offset = `0x80` → `GPA4CON = 0x154D0080`, **`GPA4DAT = 0x154D0084`** (bit 1 = VolDown, bit 0 = Power), `GPA4PUD = 0x154D0088`.
  - `gpa6` bank offset = `0xA0` → `GPA6CON = 0x154D00A0`, **`GPA6DAT = 0x154D00A4`** (bit 2 = VolUp), `GPA6PUD = 0x154D00A8`.
- **Conclusion on GPIO:** `gpa4-1` (`0x154D0084` bit 1) **IS** the exact right pin.
- **Hardening check for `GPA4CON` / `GPA4PUD`:** `zumapro-pinctrl.dtsi` also lists `uart19_bus` on `gpa4-0..3` (`func=2`). While ABL normally leaves `gpa4-1` as `INPUT (0x0)` or `EINT (0xF)` (because ABL reads it for the Fastboot button combo), log `GPA4CON (0x154D0080)`, `GPA4DAT (0x154D0084)`, and `GPA4PUD (0x154D0088)` at boot and ensure `GPA4CON[7:4]` is `0x0` (INPUT) or `0xF` (EINT) — do **not** drive `GPA4CON` to `OUTPUT (0x1)` and keep `GPA4PUD[7:4] = 0x0` (external pull-up).

### 2.2 Check B — The Real Root Cause: Missing `max77779sp@0x60` (`GBMS_TAG_RSBM`) + Cold PSCI Reset

Look at what AOSP `pixel-zuma-reboot.c:45-61` ACTUALLY executes on `adb reboot bootloader`:

```c
#define EXYNOS_PMU_SYSIP_DAT0   (0x0810)
#define BMS_RSBM_VALID          BIT(31)   /* 0x80000000 */
/* REBOOT_MODE_BOOTLOADER = 0xFC */

static void pixel_reboot_mode_set(u32 val)
{
    phys_addr_t reboot_cmd_addr = pmu_alive_base + reboot_cmd_offset; /* 0x15460810 */
    u32 mode;

    set_priv_reg(reboot_cmd_addr, val);        /* 1. PMU_ALIVE SYSIP_DAT0 = 0x000000FC */

    mode = val | BMS_RSBM_VALID;               /* 2. RSBM = 0x800000FC (BIT(31) | 0xFC) */
    gbms_storage_write(GBMS_TAG_RSBM, &mode, sizeof(mode)); /* -> max77779sp@0x60! */
}
```

And then `pixel_restart_handler` falls through to `drivers/firmware/psci/psci.c:psci_sys_reset()` (priority 129):
- Because `reboot_mode` remains `REBOOT_COLD` for `"bootloader"`, Linux calls **`PSCI_0_2_FN_SYSTEM_RESET` (`0x84000009`)**.
- **CRITICAL FACT (proven by `pixel-gs101-reboot.c:210-217`):**
  On Tensor SoCs, a cold reset (`PSCI_0_2_FN_SYSTEM_RESET = 0x84000009` / dropping `PS_HOLD` low) **power-cycles the SoC PMIC rails and WIPES `EXYNOS_PMU_SYSIP_DAT0` (`0x15460810`)!**
  - `EXYNOS_PMU_SYSIP_DAT0` ONLY survives a **WARM** reset (`PSCI_1_1_FN64_SYSTEM_RESET2 = 0xC4000012, x1 = 0, x2 = 0`).
  - Across a **COLD** reset (`PSCI_0_2_FN_SYSTEM_RESET = 0x84000009`), ABL reads **`GBMS_TAG_RSBM`** from the **battery-backed MAX77779 Scratchpad (`max77779sp@0x60`)**!
- **Why `SiloGpio.lean` failed to land in Fastboot:**
  1. `SiloGpio.lean` **only** wrote `EXYNOS_PMU_SYSIP_DAT0` (`0x15460810 = 0xFC`) and **never wrote `GBMS_TAG_RSBM = 0x800000FC`** to `max77779sp@0x60`.
  2. `SiloGpio.lean` then called **`PSCI_0_2_FN_SYSTEM_RESET` (`0x84000009`, COLD reset)** **first** (only falling back to `SYSTEM_RESET2` warm reset if `0x84000009` returned!).
  3. The cold PMIC reset wiped `SYSIP_DAT0`, and `max77779sp@0x60` had no `BMS_RSBM_VALID` (`BIT(31)`) fastboot tag — so ABL booted normal Android instead of Fastboot!

### 2.3 Verified Exact I2C Wire Sequence for `max77779sp@0x60` (`GBMS_TAG_RSBM`)

`max77779sp@0x60` (`zuma-max777xx.dtsi`, enabled in `zuma-caimito-battery.dtsi`) sits on **`hsi2c_6@0x108D0000`** — the **exact same I2C bus** already proven working in `SiloEl2.lean` for `max77779fg@0x36`!

From `max77779_sp_i2c.c`, `max77779_sp.c`, `max77779_sp.h`, and `max77779_v20240115_regs.h`:
- **I2C Bus:** `hsi2c_6@0x108D0000` (already allowed in `mmio_window_allowed`)
- **7-bit Slave Address:** **`0x60`** (`HSI2C_SLV_ADDR_MAS = 0x60 << 10 = 0x00018000`)
- **Register Width:** 8-bit register index, **16-bit little-endian** value (`REGMAP_ENDIAN_NATIVE` on ARM64)
- **Registers:**
  - `MAX77779_SP_PAGE_CTRL = 0x70` (selects 256-byte scratchpad page `0..3`)
  - `MAX77779_SP_DATA = 0x80` (`RSBM_ADDR = 0`, `RS_TAG_LENGTH = 4` → `base = 0x80 + (0 / 2) = 0x80`, spans `reg 0x80` and `reg 0x81`)
- **Payload:** `mode = REBOOT_MODE_BOOTLOADER | BMS_RSBM_VALID = 0x000000FC | 0x80000000 = 0x800000FC` → 4 LE bytes `[0xFC, 0x00, 0x00, 0x80]`

**Exact 2-Transaction Write Sequence (matches `max77779_sp_wr` byte-for-byte):**
1. **Select Page 0 (`MAX77779_SP_PAGE_CTRL = 0x70` ← `0x0000`):**
   - HSI2C `AUTO_MODE`, `SLV_ADDR = 0x60 << 10`, `STOP_AFTER_TRANS | len = 3` (`0x80020003`)
   - TX FIFO bytes: `0x70`, `0x00`, `0x00` → poll `TRANS_DONE` (bit 7).
2. **Write `RSBM = 0x800000FC` (`MAX77779_SP_DATA = 0x80`, 4 bytes LE):**
   - HSI2C `AUTO_MODE`, `SLV_ADDR = 0x60 << 10`, `STOP_AFTER_TRANS | len = 5` (`0x80020005`)
   - TX FIFO bytes: `0x80`, `0xFC`, `0x00`, `0x00`, `0x80` → poll `TRANS_DONE` (bit 7).
   - *(Equivalently, two 3-byte 16-bit LE writes: `[0x80, 0xFC, 0x00]` then `[0x81, 0x00, 0x80]`.)*
3. **Also write `EXYNOS_PMU_SYSIP_DAT0` (`0x15460810` ← `0x000000FC`):**
   - `SMC_CMD_PRIV_REG (0x82000504, 0x15460810, 1, 0xFC)` (fallback `hwWrite32 0x15460810 0xFC`).
4. **Reset via PSCI:**
   - Call **`PSCI_0_2_FN_SYSTEM_RESET` (`0x84000009, 0, 0, 0`)** (exact `adb reboot bootloader` sequence — ABL reads `RSBM = 0x800000FC` from `max77779sp@0x60` and drops straight into Fastboot!).
   - Fallback (or primary if I2C `RSBM` write returned `0`): **`PSCI_1_1_FN64_SYSTEM_RESET2` (`0xC4000012, 0, 0, 0`)** (`SYSTEM_WARM_RESET`, preserves `EXYNOS_PMU_SYSIP_DAT0 = 0xFC`).

### 2.4 Drop-In Pure-Lean Fix Snippet for `drivers/gpio/SiloGpio.lean`

```lean
def hsi2c6Base : UInt64 := 0x108D0000
def max77779SpAddr : UInt32 := 0x60

private partial def pollI2cDone (fuel : UInt32) : BaseIO UInt32 := do
  if fuel == 0 then return 0
  let st ← hwRead32 (hsi2c6Base + 0x24)
  if (st &&& 0x0F80) != 0 then
    hwWrite32 (hsi2c6Base + 0x24) st
    return st
  else
    pollI2cDone (fuel - 1)

/-- Writes 16-bit LE `val16` to 8-bit register `reg` of `max77779sp@0x60` on `hsi2c_6@0x108D0000`. -/
private def spWrite16 (reg val16 : UInt64) : BaseIO UInt32 := do
  let st0 ← hwRead32 (hsi2c6Base + 0x24)
  hwWrite32 (hsi2c6Base + 0x24) st0
  hwWrite32 (hsi2c6Base + 0x70) ((max77779SpAddr.toUInt64 <<< 10).toUInt32) -- SLV_ADDR 0x60
  hwWrite32 (hsi2c6Base + 0x04) 0x00010013                                  -- RX/TX FIFO EN
  let ctl0 ← hwRead32 (hsi2c6Base + 0x00)
  hwWrite32 (hsi2c6Base + 0x00) ((ctl0 &&& 0xFFFFFF3F) ||| 0x00000089)      -- TXCHON | MASTER | I2C
  let conf0 ← hwRead32 (hsi2c6Base + 0x40)
  hwWrite32 (hsi2c6Base + 0x40) (conf0 ||| 0x80000000)                      -- AUTO_MODE
  hwWrite32 (hsi2c6Base + 0x20) 0x0FC3                                      -- INT_ENABLE (latches INT_STATUS)
  hwWrite32 (hsi2c6Base + 0x44) 0x80020003                                  -- MASTER_RUN | STOP | len=3
  hwWrite32 (hsi2c6Base + 0x34) (reg &&& 0xFF).toUInt32
  hwWrite32 (hsi2c6Base + 0x34) (val16 &&& 0xFF).toUInt32
  hwWrite32 (hsi2c6Base + 0x34) ((val16 >>> 8) &&& 0xFF).toUInt32
  let st ← pollI2cDone 200000
  hwWrite32 (hsi2c6Base + 0x20) 0
  return st

/-- Writes `GBMS_TAG_RSBM` (`mode | BIT(31)`) to battery-backed `max77779sp@0x60` (`page 0, reg 0x80..0x81`). -/
private def writeMax77779Rsbm (mode : UInt32) : BaseIO UInt64 := do
  let full : UInt64 := mode.toUInt64 ||| 0x80000000 -- BMS_RSBM_VALID = BIT(31)
  let s0 ← spWrite16 0x70 0x0000                    -- MAX77779_SP_PAGE_CTRL = page 0
  let s1 ← spWrite16 0x80 (full &&& 0xFFFF)         -- RSBM[15:0]  = 0x00FC
  let s2 ← spWrite16 0x81 ((full >>> 16) &&& 0xFFFF) -- RSBM[31:16] = 0x8000
  if (s0 &&& 0x0080) != 0 && (s1 &&& 0x0080) != 0 && (s2 &&& 0x0080) != 0 then return 1 else return 0

@[export silo_reboot_with_mode]
def rebootWithMode (mode : UInt32) : BaseIO UInt64 := do
  -- 1. Write PMU_ALIVE EXYNOS_PMU_SYSIP_DAT0 (0x15460810) for warm resets
  let smcRet ← smcCall4 smcCmdPrivReg pmuRebootCmdAddr privRegOptionWrite mode.toUInt64
  if smcRet != 0 then
    hwWrite32 pmuRebootCmdAddr mode
  -- 2. Write battery-backed MAX77779 Scratchpad GBMS_TAG_RSBM (0x80000000 | mode) for cold resets
  let rsbmOk ← writeMax77779Rsbm mode
  -- 3. If RSBM succeeded, cold PSCI reset matches `adb reboot bootloader`; otherwise try warm reset first
  if rsbmOk == 1 then
    let r1 ← smcCall4 psciSystemReset 0 0 0
    let r2 ← smcCall4 psciSystemReset2 0 0 0
    return r1 ||| r2
  else
    let r2 ← smcCall4 psciSystemReset2 0 0 0
    let r1 ← smcCall4 psciSystemReset 0 0 0
    return r2 ||| r1
```
