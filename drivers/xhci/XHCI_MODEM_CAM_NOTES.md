# Silo EL2 Track C — Pure-Lean USB-C Host `xHCI`, `max77759tcpc@0x25`, External 5G Modem/UVC & Internal Camera Readiness (`komodo` / Tensor G4)

Pure Lean 4 (zero Linux, zero `Nat`/`Int`/`String` runtime symbols, zero heap allocations, zero changes to `include/lean/lean.h`) bare-metal **USB-C Type-C PD (`max77759tcpc@0x25`)** + **Synopsys DWC3 / xHCI 1.1+ Host Controller** (`usb@11210000`) + **External 5G Modem (Quectel RM520N-GL / CDC-ACM) & UVC Camera** foundation for **Google Pixel 9 Pro XL (`komodo` / Tensor G4 / `zumapro`)**.

Verified verbatim against AOSP `android-gs-caimito-6.1-android16` & `android14-6.1`:
- `kernel/devices/google/caimito/dts/zuma-caimito-typec.dtsi`, `zuma-caimito-usb.dtsi`, `zuma-komodo-camera.dtsi`
- `kernel/devices/google/zuma/dts/max777x9-tcpc.dtsi`, `zuma-usb.dtsi`, `zuma-isp.dtsi`
- `kernel/devices/google/zumapro/dts/zumapro-usi.dtsi`, `zumapro-pm-domains.dtsi`
- `kernel/google-modules/soc/gs/drivers/usb/typec/tcpm/google/{tcpci_max77759.c,tcpci_max77759_vendor_reg.h,tcpci_max77779_vendor_reg.h}`
- `kernel/common/include/linux/usb/tcpci.h`

---

## 1. Verified `max77759tcpc@0x25` Register Map (`hsi2c_6@0x108D0000`)

In `zuma-caimito-typec.dtsi:12-17` & `max777x9-tcpc.dtsi:8-11`:
- **Bus:** `hsi2c_6@0x108D0000` (already enabled by ABL & already in `mmio_window_allowed()` — shared with `max77779fg@0x36` and `max77779sp@0x60`!).
- **7-bit I2C Slave Address:** `0x25` (`HSI2C_SLV_ADDR_MAS = 0x25 << 10 = 0x9400`).
- **IRQ pin (optional):** `gpa8-3` (`GPIO_ACTIVE_LOW`, polled cleanly in EL2 without GIC).

### USB-IF Standard TCPCI Registers (`include/linux/usb/tcpci.h`)

| Reg | Width | Name | Key Bitfields |
|---:|:---:|---|---|
| `0x00` | 16-bit LE | `TCPC_VENDOR_ID` | Maxim Integrated / ADI = `0x0B6A` |
| `0x02` | 16-bit LE | `TCPC_PRODUCT_ID` | MAX77759 / MAX77779 PID |
| `0x04` | 16-bit LE | `TCPC_BCD_DEV` | Silicon revision |
| `0x10` | 16-bit LE | `TCPC_ALERT` | `[0]` CC_STATUS, `[1]` POWER_STATUS, `[9]` FAULT, `[15]` VENDOR_ALERT |
| `0x19` | 8-bit | `TCPC_TCPC_CTRL` | `[0]` Plug Orientation (`0` = CC1, `1` = CC2) |
| `0x1A` | 8-bit | `TCPC_ROLE_CTRL` | `[6]` DRP, `[5:4]` Rp value (`0`=Def, `1`=1.5A, `2`=3.0A), `[3:2]` CC2, `[1:0]` CC1 (`0`=Ra, `1`=Rp, `2`=Rd, `3`=Open). Host Rp 1.5A = **`0x15`**. |
| `0x1C` | 8-bit | `TCPC_POWER_CTRL` | `[0]` VCONN_EN, `[4]` AUTO_DISCHARGE, `[6]` VBUS_VOLT_MON |
| `0x1D` | 8-bit | `TCPC_CC_STATUS` | `[5]` TOGGLING, `[4]` TERM (`0`=Rp, `1`=Rd), `[3:2]` CC2_STATE, `[1:0]` CC1_STATE |
| `0x1E` | 8-bit | `TCPC_POWER_STATUS` | `[6]` UNINIT, `[4]` SOURCING_VBUS, `[3]` VBUS_DET, `[2]` VBUS_PRES, `[1]` VCONN_PRES, `[0]` SINKING_VBUS |
| `0x1F` | 8-bit | `TCPC_FAULT_STATUS` | Latched fault bits (RW1C) |
| `0x20` | 8-bit | `TCPC_EXTENDED_STATUS` | `[0]` `VSAFE0V` |
| `0x23` | 8-bit | `TCPC_COMMAND` | `0x44`=DisableSinkVBUS, `0x55`=SinkVBUS, `0x66`=DisableSrcVBUS, `0x77`=SrcVBUSDefault (5V), `0x99`=Look4Connection |
| `0x70` | 16-bit LE | `TCPC_VBUS_VOLTAGE` | `[9:0]` raw count × `25 mV` (e.g. `200` = `5000 mV`) |

### Maxim Vendor Registers (`tcpci_max77759_vendor_reg.h` / `tcpci_max77779_vendor_reg.h`)

| Reg | Width | Name | Value / Purpose |
|---:|:---:|---|---|
| `0x80..0x81` | 8-bit | `TCPC_VENDOR_ALERT{,2}` | Vendor interrupt status |
| `0x92` | 8-bit | `TCPC_VENDOR_EXTBST_CTRL` | `BIT(0)` = `EXT_BST_EN` (**5V external OTG boost**, up to 900 mA–1 A; `max777x9-tcpc.dtsi:43`) |
| `0x93` | 8-bit | `TCPC_VENDOR_USBSW_CTRL` | `0x09` = `USBSW_CONNECT` (D+/D- mux ON), `0x00` = `USBSW_DISCONNECT` |
| `0x94` | 8-bit | `TCPC_VENDOR_SBUSW_CTRL` | SBU1/SBU2 orientation crossbar |

---

## 2. Verified xHCI MMIO Windows (`usb@11210000`) & Device-Mode Safety

In `zuma-usb.dtsi:184-216`, Synopsys DWC3 (`usb@11210000`) spans a 64 KiB (`0x10000`) MMIO region:
- **`0x11210000 .. 0x1121001C`**: xHCI **Capability Registers** (read-only: `CAPLENGTH/HCIVERSION`, `HCSPARAMS1..3`, `HCCPARAMS1`, `DBOFF`, `RTSOFF`, `HCCPARAMS2`) — **100% safe to read even while DWC3 is running our active `18d1:5110` USB-C Device console!**
- **`0x11210020 .. 0x112104FF`**: xHCI **Operational + Root Hub `PORTSC` Registers** (`USBCMD`, `USBSTS`, `CRCR`, `DCBAAP`, `CONFIG`, `PORTSC(0..N)`).
- **`0x11210400 .. 0x11210FFF`**: xHCI **Runtime (`RTSOFF`) & Doorbell (`DBOFF`) Registers** (exact offsets read dynamically from `RTSOFF`/`DBOFF`).
- **`0x1121C000 .. 0x1121CFFC`** *(already allowed)*: DWC3 Global + Device registers (`GCTL` at `+0xC110`, `GSNPSID` at `+0xC120`).

### Exact Window to Add in `mmio_window_allowed()` (`pixel_main.c`)
```c
    /* usb@11210000 xHCI Capability + Operational + Runtime + Doorbell (0x0000..0x1FFC) */
    if (addr >= 0x11210000ULL && addr <= 0x11211FFCULL) return 1;
```
> **Note:** `hsi2c_6@0x108D0000..0x108D0FFC` and DWC3 `0x1121C000..0x1121CFFC` are ALREADY in `mmio_window_allowed()`. No other MMIO windows are needed for `silo_tcpc_probe`, `silo_tcpc_read_vbus_mv`, `silo_xhci_probe`, `silo_xhci_probe_offsets`, or `silo_xhci_host_init`!

---

## 3. On-Demand Host Mode Flip (Quectel RM520N-GL 5G Modem + UVC Camera)

During normal boot, **ONLY call the read-only probes** (`silo_tcpc_probe()`, `silo_tcpc_read_vbus_mv()`, `silo_xhci_probe()`, `silo_xhci_probe_offsets()`) so our live USB-C Device console (`18d1:5110`) stays uninterrupted!

When switching to **USB-C Host Mode on demand** (e.g. triggered by a dedicated UI button or console command after detaching the Mac host and plugging in a USB-C hub / Quectel RM520N-GL 5G modem / UVC camera):

1. **Halt Device mode cleanly:** Clear `DCTL.RUN_STOP` (`0x1121C704` bit 31 = `0`) and wait for `DSTS.DEVCTRLHLT` (`0x1121C70C` bit 22 = `1`).
2. **Switch `max77759tcpc@0x25` to DFP / 5V VBUS Source:** Call `silo_tcpc_enable_host_vbus()`:
   - Writes `TCPC_ROLE_CTRL (0x1A) = 0x15` (Rp 1.5A on CC1 & CC2, DRP=0).
   - Writes `TCPC_COMMAND (0x23) = 0x44` (`DISABLE_SINK_VBUS`), waits 5 ms.
   - Writes `TCPC_VENDOR_USBSW_CTRL (0x93) = 0x09` (`USBSW_CONNECT`).
   - Writes `TCPC_VENDOR_EXTBST_CTRL (0x92) = 0x01` (`EXT_BST_EN`), waits 10 ms.
   - Writes `TCPC_COMMAND (0x23) = 0x77` (`SRC_VBUS_DEFAULT`, 5V on VBUS).
   - *(Optional high-speed eUSB2 repeater check: `eusb-repeater@0x3E` on `hsi2c_9@0x10C90000`, reg `0x50` `eusb_mode_control` — already tuned by ABL, keep `eusb_repeater` active when host port resets; `EUSBCON_REG_CMN_CTRL (0x11110004)` bit 10 `phy_cfg_rptr_mode` remains `1`.)*
3. **Flip DWC3 to Host & Initialize xHCI Rings:** Call `silo_xhci_host_init((uint64_t)(uintptr_t)g_usb_dma_arena)`:
   - Sets `DWC3 GCTL.PRTCAPDIR[13:12] = 1` (Host mode, preserving all other `GCTL` bits).
   - Halts & resets xHCI (`USBCMD.HCRST`), waits for `CNR == 0`.
   - Initializes 64-byte aligned **DCBAA (`0x0000`), Command Ring (`0x0100`, 64 TRBs), ERST (`0x0500`), Event Ring (`0x0600`, 64 TRBs), EP0 (`0x0A00`), Bulk OUT (`0x0C00`), Bulk IN (`0x0E00`), Input/Device Contexts (`0x1000..0x1FFF`), Scratchpad (`0x2000`), Control/UVC Buffer (`0x3000`), and AT TX/RX Buffers (`0x3800..0x3BFF`)** inside the existing 16 KiB `g_usb_dma_arena` (verified non-overlapping by Lean `decide` proof `xhci_dma_layout_aligned_and_disjoint`).
   - Starts `USBCMD.R/S = 1` and self-tests the Command + Event Rings via a live **`NO_OP_CMD` (TRB 23)** -> **`CMD_COMPLETION` (TRB 33, `CC_SUCCESS = 1`)**!
4. **Enumerate External 5G Modem or UVC Camera:**
   - Poll `silo_xhci_port_status(port)` for `PORTSC.CCS (bit 0) == 1` + `PORTSC.PED (bit 1) == 1`.
   - Call `silo_xhci_cmd_enable_slot()` -> `slotId`, classify device/interfaces with `silo_xhci_classify_device(vid, pid, devClass)` (`0x2C7C:0x0801` = Quectel RM520N-GL, `0x02` = CDC-ACM, `0x0E`/`0xEF` = UVC camera) and `silo_xhci_classify_interface(...)`.
   - Send AT commands (`"AT\r\n"`, `"AT+CSQ\r\n"`, `"ATI\r\n"`) via `silo_xhci_submit_bulk_at(slotId, dci, cmdWord, len)` and parse UVC MJPEG/YUY2 payload headers via `silo_xhci_parse_uvc_hdr(hdrLen, bmInfo)`.

---

## 4. Internal MIPI CSI Camera & Internal 5G Modem Readiness Note (`komodo`)

Verified directly from `zuma-komodo-camera.dtsi`, `zuma-isp.dtsi`, `zumapro-usi.dtsi`, and `zumapro-pm-domains.dtsi`:

### Internal Camera Sensors (Pixel 9 Pro XL Rear/Front MIPI CSI-2 Array)
| Camera Role | DT Node (`zuma-komodo-camera.dtsi`) | HSI2C Bus & Physical Base | 7-bit I2C Addr | Reset GPIO | Companion EEPROM / OIS |
|---|---|---|---|---|---|
| **Main Wide (50 MP)** | `sensor-boitata` | `hsi2c_5` @ `0x108C0000` | `0x3D` | `gpp10-2` + `s2mpg14_gpio 0/1` | `eeprom-djinn` / `ois-djinn` @ `0x24`, `act-cornerfolk` @ `0x0C` |
| **Front Selfie (42 MP)** | `sensor-taotie-front` | `hsi2c_3` @ `0x108A0000` | `0x1A` | `gpp6-2` | `eeprom` @ `0x51`, `act` @ `0x0C` |
| **Ultra-Wide (48 MP)** | `sensor-taotie-uw` | `hsi2c_2` @ `0x10890000` | `0x1A` | `gpp4-2` | `eeprom` @ `0x50`, `act` @ `0x0F` |
| **5× Telephoto (48 MP)** | `sensor-taotie-tele` | `hsi2c_1` @ `0x10880000` | `0x33` | `gpp2-2` | `eeprom-humbaba` @ `0x61` |

- **MIPI D-PHY / C-PHY & ISP Front-End:** `sysreg_csis_reset@1C020500`, `mipi_phy_csis0..8@1C101200..1C103C00`, `lwis_isp_fe@1C000000`, DMA guarded by `s2mpu_s0/s1/s2_ispfe@1C140000/1C180000/1C1C0000`.
- **Power Domain Blocker:** All CSI/ISPFE registers sit inside **`pd_ispfe@15462480`** (which requires EL3 `need_smc = 0x1C010204` + ACPM power-on + camera PMIC LDO rails + proprietary sensor init register tables). **Do NOT probe `0x1C000000..0x1C1FFFFC` while `pd_ispfe` is off.**
- **Takeaway:** An external USB-C **UVC camera** over our pure-Lean xHCI Host stack gives zero-blob live frames immediately, while internal MIPI CSI bring-up cleanly starts later by probing `hsi2c_5@0x108C0000` (`0x3D`) after enabling camera PMIC rails via `SiloAcpm`.

### Internal Exynos 5400 5G Modem (`PCIe 0` / `s2mpu_s0_hsi1@12090000`)
- Currently **hardware DMA-locked** (`silo_s2mpu_lockdown_deny_all(0x12090000)` enforced at boot!).
- Booting the internal Exynos 5400 baseband requires loading the multi-megabyte signed `modem.img` from UFS (`modem_a` GPT partition — which our UFS driver can now read!) and speaking Samsung CP-IPC over PCIe 0. Until then, an external **Quectel RM520N-GL** over USB-C xHCI provides standard zero-blob **AT commands (`AT+CSQ`, `ATD`, `AT+CMGS`)** while keeping the internal baseband completely isolated behind S2MPU v9!

---

## 5. Integration Guide for `@integrator` (`build_pixel.sh` & `pixel_main.c`)

### Exported C Prototypes (Zero New C Externs Required!)
`SiloXhci.lean` reuses ONLY the 6 externs already implemented in `pixel_main.c` (`el2_hw_read32`, `el2_hw_write32`, `el2_delay_ms`, `el2_usb_dma_read32`, `el2_usb_dma_write32`, `el2_usb_dma_sync`). Verified with `lean4-secret-handles` (`lean4-unified`), freestanding AArch64 `clang -Werror=implicit-function-declaration`, and `ld64.lld --gc-sections` (**0 errors, 0 `Nat`/`Int`/`String`/heap symbols, 0 `lean.h` changes**):

```c
/* Exported from drivers/xhci/SiloXhci.lean */
extern uint64_t silo_tcpc_probe(void);
extern uint64_t silo_tcpc_read_vbus_mv(void);
extern uint64_t silo_tcpc_enable_host_vbus(void);
extern uint64_t silo_xhci_probe(void);
extern uint64_t silo_xhci_probe_offsets(void);
extern uint64_t silo_xhci_host_init(uint64_t dmaPhysBase);
extern uint64_t silo_xhci_port_status(uint64_t portIdx);
extern uint64_t silo_xhci_cmd_enable_slot(void);
extern uint64_t silo_xhci_poll_event(void);
extern uint64_t silo_xhci_submit_bulk_at(uint64_t slotId, uint64_t dci, uint64_t cmdWord, uint64_t lenBytes);
extern uint64_t silo_xhci_classify_device(uint64_t vid, uint64_t pid, uint64_t devClass);
extern uint64_t silo_xhci_classify_interface(uint64_t ifClass, uint64_t ifSubClass, uint64_t ifProto);
extern uint64_t silo_xhci_parse_uvc_hdr(uint64_t hdrLen, uint64_t bmInfo);
```

### `build_pixel.sh`
```bash
"$LEAN_SECRET" -c build/SiloXhci.c drivers/xhci/SiloXhci.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloXhci.o build/SiloXhci.c
```
and add `build/SiloXhci.o` to `$LD`.

### QEMU Pre-Flight Mocks (`el2_hw_read32` when `g_hw.is_qemu_virt`)
```c
        if (addr == 0x11210000ULL) return 0x01100020u; /* xHCI v1.10, CAPLENGTH=0x20 */
        if (addr == 0x11210004ULL) return 0x02000120u; /* HCSPARAMS1: 2 ports, 32 slots */
        if (addr == 0x11210010ULL) return 0x00400005u; /* HCCPARAMS1: AC64=1, CSZ=1, xECP=0x40 */
        if (addr == 0x11210014ULL) return 0x00000400u; /* DBOFF=0x400 */
        if (addr == 0x11210018ULL) return 0x00000440u; /* RTSOFF=0x440 */
```

### Safe Boot Probe Snippet (Device-Console-Safe!)
```c
uint64_t tcpc_p   = silo_tcpc_probe();
uint64_t tcpc_vb  = silo_tcpc_read_vbus_mv();
uint64_t xhci_cap = silo_xhci_probe();
uint64_t xhci_off = silo_xhci_probe_offsets();
con_puts("TCPC 0x25 (hsi2c6) : ");
if (tcpc_p >> 48) {
    con_puts("VID="); con_puthex(tcpc_p & 0xFFFFULL);
    con_puts(" PID="); con_puthex((tcpc_p >> 16) & 0xFFFFULL);
    con_puts(" CC="); con_puthex((tcpc_p >> 32) & 0xFFULL);
    con_puts(" PWR="); con_puthex((tcpc_p >> 40) & 0xFFULL);
    if (tcpc_vb >> 32) { con_puts(" VBUS="); con_putdec(tcpc_vb & 0xFFFFFFFFULL); con_puts("mV"); }
    con_puts("\n");
} else {
    con_puts("ERR="); con_puthex(tcpc_p); con_puts("\n");
}
con_puts("xHCI 0x11210000    : VER="); con_puthex(xhci_cap >> 48);
con_puts(" CAPLEN="); con_puthex((xhci_cap >> 40) & 0xFFULL);
con_puts(" PORTS="); con_putdec((xhci_cap >> 32) & 0xFFULL);
con_puts(" SLOTS="); con_putdec((xhci_cap >> 24) & 0xFFULL);
con_puts(" DB="); con_puthex(xhci_off & 0xFFFFFFFFULL);
con_puts(" RTS="); con_puthex(xhci_off >> 32); con_puts("\n");
```
