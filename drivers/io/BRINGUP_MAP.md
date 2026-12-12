# Silo EL2 Track 3 — `komodo` (Tensor G4 / `zumapro`) I/O Bring-Up Map

Verified directly against AOSP `android-gs-caimito-6.1-android16`:
- `kernel/devices/google/zumapro/dts/{zumapro.dtsi,zumapro-pcie.dtsi,zumapro-usb.dtsi,zumapro-rmem.dtsi,zumapro-usi.dtsi,zumapro-pinctrl.dtsi,zumapro-board-pcie.dtsi,zumapro-board-pcie-cp-s5400-a1.dtsi,zumapro-board-cp-s5400-sit.dtsi}`
- `kernel/devices/google/zuma/dts/{zuma-ufs.dtsi,zuma-usb.dtsi,zuma-s2mpu.dtsi,zuma-cp-s5300-sit.dtsi,max777x9-tcpc.dtsi}`
- `kernel/devices/google/caimito/dts/{zumapro-komodo-mp.dts,zumapro-caimito-common.dtsi,zuma-caimito-usb.dtsi,zuma-caimito-typec.dtsi,zuma-caimito-wlan.dtsi}`
- `kernel/google-modules/soc/gs/drivers/{ufs/,usb/dwc3/,phy/samsung/,pci/controller/dwc/,soc/google/s2mpu/}`
- `kernel/google-modules/radio/samsung/s5400/{modem_ctrl_s5100.c,modem_ctrl.h,s51xx_pcie.c,link_device_memory_sbd.c,include/sbd.h,shm_ipc.c}`

---

## Executive Summary & Recommended Bring-Up Order

| Priority | Subsystem | Base PA | ABL Handoff State | Pure-Lean Effort | Strategic Value |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **1 (Now)** | **UFS (`ufs@13200000`)** | `0x13200000` | **Link + clocks + `ufs-vcc` already UP** from ABL boot load | **~250–350 LOC** on top of `SiloUfs.lean` for read-only UTRL `READ(10)` | Immediate persistent raw block reads (GPT, kernel/assets, audit logs) with zero PHY CAL |
| **2 (Next)** | **USB-C `DWC3` Device Gadget** (`usb@11210000`) | `0x11210000` | **`pd_hsi0` + PHY + `eusb-repeater` already configured in Device mode** by ABL `fastboot` | **~450–650 LOC** (CDC-ACM or 2-EP Bulk IN/OUT) | Live interactive host-Mac console, telemetry stream, and fast iteration without OLED-only debugging |
| **3 (Optional)** | **USB-C `DWC3` Host xHCI** (`usb@11210000`) | `0x11210000` | Requires role swap via `max77759tcpc@0x25` (`hsi2c_6`) + `eusb-repeater@0x3E` (`hsi2c_9`) | **~1,200–1,800 LOC** (xHCI + CDC-ACM/UVC) | Cleanest zero-Linux path to external cellular (Quectel AT/QMI) or UVC camera |
| **4 (Defer / Cage in EL1)** | **Native Exynos 5400 5G Modem** (`cpif` + `pcie@12100000`) | `0x12100000` + `cp_rmem*` | **Powered OFF** at EL2 entry; requires GPIO/S5910 + Gen3 PCIe CAL + multi-stage FW + proprietary SIT | **~12,000–20,000+ LOC** (blocked by closed `cbd` + `SIT` protocol) | Cage in EL1 Blob VM via Stage-2 + `HVC(MODEM_SMS)` instead of reimplementing in EL2 |

> **Shared EL2 S2MPU Note:** On `komodo`, `s2mpu_s0_hsi0@11070000` (USB), `s2mpu_s0_hsi1@12090000` (PCIe0/Modem, `always-on`), and `s2mpu_s0_hsi2@131f0000` (UFS + PCIe1/Wi-Fi, `always-on`) are `google,s2mpu-v9` blocks normally enabled by `pkvm_s2mpu-v9` during Linux boot (`CTRL0` at offset `+0x00`, bit `0` = `ENABLE`). Because Silo EL2 replaces Linux/pKVM, ABL leaves non-secure S2MPU blocks in bypass (`CTRL0[0] == 0`) or open for ABL DMA. Always probe `CTRL0` (`base + 0x00`) before first DMA and log it.

---

## 1. UFS Storage (`ufs@13200000`) — Immediate Win

### 1.1 Verified MMIO Memory Map (`zuma-ufs.dtsi`)

| Region | Base PA | Size | Purpose |
| :--- | :--- | :--- | :--- |
| **HCI Standard (`reg[0]`)** | `0x13200000` | `0x0200` | Standard JEDEC UFSHCI v3.x/v4.x register block |
| **VS_HCI (`reg[1]`)** | `0x13201100` | `0x2000` | Exynos Vendor-Specific HCI (`ufs-vs-regs.h`) |
| **PHY PMA (`reg[4]`)** | `0x13204000` | `0x4000` | UFS M-PHY PMA (note: `0x13204000`, not `0x13208000`) |
| **CPORT (`reg[5]`)** | `0x13208000` | `0x0804` | CPORT debug/control |
| **UniPro (`reg[2]`)** | `0x13280000` | `0x8000` | MIPI UniPro registers (`PA_ActiveTxDataLanes` `+0x3180`, `PA_ActiveRxDataLanes` `+0x3200`) |
| **UFSP / FMP (`reg[3]`)** | `0x132A0000` | `0xA014` | UFS Flash Memory Protector / SMU |
| **`sysreg_ufs`** | `0x13020000` | `0x1000` | IOCC (`+0x710`, mask `0x3`, val `0x3`), `HSI2_KDN_CONTROL_MONITOR` (`+0x400`) |
| **`s2mpu_s0_hsi2`** | `0x131F0000` | `0x10000` | HSI2 Stage-2 MPU (`CTRL0` `+0x00`, `FAULT_STATUS` `+0x2000`) |
| **PMU `ufs-phy-iso`** | `0x15463EC0` | `0x0004` | PMU alive `0x15460000 + 0x3EC0` (`mask=0x1, val=0x1` bypasses isolation) |
| **`ufs_fixed_vcc`** | `gpp0-1` | GPIO | Fixed VCC regulator, active high |

### 1.2 Standard JEDEC UFSHCI Registers (`0x13200000`)

| Offset | Name | Key Fields |
| :--- | :--- | :--- |
| `0x000` | `CAP` | `[4:0]` `NUTRS` (slots-1), `[18:16]` `NUTMRS`, `[23]` `AUTOH8`, `[24]` `64AS`, `[28]` `CS` |
| `0x008` | `VER` | `[15:8]` major, `[7:4]` minor, `[3:0]` suffix |
| `0x010` | `HCPID` | Product ID |
| `0x014` | `HCMID` | Manufacturer ID |
| `0x018` | `AHIT` | Auto-Hibernate Idle Timer (`[9:0]` timer, `[12:10]` scale; write `0` to disable AH8 during polled I/O) |
| `0x020` | `IS` | `[0]` `UTRCS` (UTRL complete), `[10]` `UCCS` (UIC cmd complete), `[2]` `UE` (UIC err) |
| `0x024` | `IE` | Interrupt enable mask (keep `0` for polled EL2 mode; `IS` still latches!) |
| `0x030` | `HCS` | `[0]` `DP` (Device Present), `[1]` `UTRLRDY`, `[2]` `UTMRLRDY`, `[3]` `UCRDY`, `[10:8]` `UPMCRS` |
| `0x034` | `HCE` | `[0]` `HCE` (Host Controller Enable), `[1]` `CGE` (Crypto General Enable) |
| `0x050` / `0x054` | `UTRLBA` / `UTRLBAU` | 64-bit physical base address (1 KiB aligned) of UTP Transfer Request List |
| `0x058` | `UTRLDBR` | UTP Transfer Request List Doorbell (write `1 << slot`, poll until bit clears to `0`) |
| `0x05C` | `UTRLCLR` | Clear pending slot (works cleanly: `fixed-prdt-req_list-ocs` is set in `zuma-ufs.dtsi`) |
| `0x060` | `UTRLRSR` | UTRL Run-Stop (`1` = running) |
| `0x090`..`0x09C` | `UICCMD` / `UCMDARG1..3` | UIC DME commands (`0x01` `DME_GET`, `0x17` `DME_HIBERNATE_EXIT`) |
| `0x100` | `CCAP` | Crypto Capability |

Key Exynos `VS_HCI` (`0x13201100`) registers (`ufs-vs-regs.h`):
- `+0x00` `HCI_TXPRDT_ENTRY_SIZE`, `+0x04` `HCI_RXPRDT_ENTRY_SIZE` (PRDT size granularity; Exynos sets `PRDT_SET_SIZE(12)` = 4 KiB)
- `+0x40` `HCI_UTRL_NEXUS_TYPE` (`0xFFFFFFFF`), `+0x50` `HCI_SW_RST` (**do NOT touch** during non-destructive probe!)
- `+0x60` `HCI_DATA_REORDER` (`0xA`), `+0x6C` `HCI_AXIDMA_RWDATA_BURST_LEN`
- `+0x118` `HCI_SMU_RD_ABORT_MATCH_INFO`, `+0x11C` `HCI_SMU_WR_ABORT_MATCH_INFO` (check if SMU aborts DMA!)
- `+0x50C` `HCI_AH8_STATE` (Auto-Hibern8 FSM state)

### 1.3 ABL Handoff & Pure-Lean Read-Only Block Read Path

1. **Does ABL leave the UFS link up?**
   Yes — ABL loads `boot_a` / `vendor_boot_a` / `init_boot_a` (or fastboot metadata) from UFS right before jumping to EL2, so `ufs_fixed_vcc`, `pd_hsi2`, PMU `ufs-phy-iso` (`0x15463EC0`), `sysreg_ufs` IOCC (`0x13020710`), M-PHY calibration, and the 2-lane HS-G4 UniPro link are already live.
   - **Rule #1:** Never assert `HCE = 0` or `HCI_SW_RST` (`0x13201150`), because resetting forces a full Exynos M-PHY CAL (`zuma/ufs-cal-snr-zuma.h`) + `DME_LINKSTARTUP` + HS-G4 power mode negotiation.
   - **Step 1 (Done in `SiloUfs.lean`):** Add `0x13200000..0x132001FC` to `mmio_window_allowed()` in `pixel_main.c` and call `silo_ufs_probe_caps()`, `silo_ufs_probe_status()`, `silo_ufs_probe_utrl_base()`, `silo_ufs_probe_runtime()`, and `silo_ufs_dme_get(0x1560, 0)` (`PA_ActiveTxDataLanes`). Verify `HCE[0]=1`, `HCS.DP=1`, `HCS.UTRLRDY=1`.
2. **Exynos/Pixel FMP & PRDT Entry-Size Check (CRITICAL before first `READ(10)`):**
   - Check `HSI2_KDN_CONTROL_MONITOR` (`0x13020400`: `MKE=bit0`, `DT=bit1`, `RDY=bit2`) and `VS_HCI` `+0x00/+0x04`.
   - In Linux (`ufs-exynos-crypto.c`), `SMC_CMD_FMP_SECURITY(CFG_DESCTYPE_3)` switches PRDT entries from standard 16 B (`ufshcd_sg_entry`) to **128 B** (`struct pixel_ufs_prdt_entry`: 16 B standard SG + 16 B IV + 16 B nonce + 80 B reserved, with `CRYPTO_ENABLE = bit 31` of `des3`). If ABL left `DESCTYPE=0`, PRDT entries are standard 16 B; if ABL called `CFG_DESCTYPE_3`, stride is 128 B (`CRYPTO_ENABLE=0` bypasses encryption for raw/unencrypted LUNs like GPT, `boot_a`, `modem_a`).
   - If `HCI_SMU_RD_ABORT_MATCH_INFO` (`0x13201218`) trips on first read, call `SMC_CMD_SMU(SMU_INIT, SMU_EMBEDDED)` (or inspect `HCE.CGE`).
3. **Minimal Read-Only `READ(10)` via UTRL + `@* DeviceRegion` (~250–350 LOC):**
   - If `AHIT != 0`, write `0` to `AHIT` (`0x18`) and check `HCI_AH8_STATE` (`0x1320160C`); if in Hibern8, issue `DME_HIBERNATE_EXIT` (`0x17`).
   - Stop UTRL (`UTRLRSR = 0`), program `UTRLBA` / `UTRLBAU` to a 1 KiB-aligned 1-slot UTRD in EL2's `@* DeviceRegion` DMA buffer (clean D-cache!), set `UTRLRSR = 1`.
   - Issue **NOP OUT** UPIU (`txn=0x00`) in slot 0 -> write `UTRLDBR = 1` -> poll `UTRLDBR & 1 == 0` -> verify `OCS == 0` and `NOP IN` (`0x20`).
   - Issue **SCSI `READ(10)`** Command UPIU (`txn=0x01`, `LUN=0`, `flags=READ (0x40)`, CDB `[0x28, 0, LBA3..0, 0, 0, 1, 0]` for 1×4 KiB logical block) with 1 PRDT pointing to a 4 KiB-aligned DMA buffer -> ring `UTRLDBR = 1` -> poll completion -> invalidate D-cache -> parse GPT signature `"EFI PART"` at LBA 1!

---

## 2. USB-C `DWC3` (`usb@11210000`) — Best Interactive Debug & External I/O Path

### 2.1 Verified MMIO & Companion IC Map (`zuma-usb.dtsi`, `zumapro-usb.dtsi`, `zuma-caimito-usb.dtsi`, `zuma-caimito-typec.dtsi`)

| Component | Address / Bus | Size | Notes |
| :--- | :--- | :--- | :--- |
| **`usb@11210000` / `dwc3`** | `0x11210000` | `0x10000` | Synopsys DWC3 (`samsung,exynos9-dwusb`, `maximum-speed = "super-speed"`, `force_gen1`) |
| — xHCI Host window | `0x11210000` | `0x8000` | Standard xHCI (`CAPLENGTH` `+0x00`, `HCSPARAMS1` `+0x04`, `HCCPARAMS1` `+0x10`) |
| — DWC3 Global window | `0x1121C100` | `0x0600` | `GSBUSCFG0` `+0xC100`, `GCTL` `+0xC110`, `GSTS` `+0xC118`, `GSNPSID` `+0xC120`, `GUSB2PHYCFG0` `+0xC200`, `GUSB3PIPECTL0` `+0xC2C0`, `GEVNT*(0)` `+0xC400..0xC40C` |
| — DWC3 Device window | `0x1121C700` | `0x0500` | `DCFG` `+0xC700`, `DCTL` `+0xC704`, `DEVTEN` `+0xC708`, `DSTS` `+0xC70C`, `DALEPENA` `+0xC720`, `DEPCMD*(n)` `+0xC800 + 0x10*n` |
| **`usbdrd_phy0`** | `0x11100000`..`0x11140800` | 5 regs | Combo USBDP (`0x801`) + eUSB2 (`0x701`) PHY; PMU isol `0x15463EB0` / `0x15463EB4` |
| **`sysreg_hsi0`** | `0x11020000` | `0x10000` | HSI0 system control / bus coherency |
| **`s2mpu_s0_hsi0`** | `0x11070000` | `0x10000` | HSI0 Stage-2 MPU (`CTRL0` `+0x00`) |
| **`xhci_dma_dram`** | `0x97000000` | `0x400000` | 4 MiB reserved DMA DRAM (`xhci_dma@17BC0000` 256 KiB SRAM, `xhci_dma_buffer@17BB5000` 44 KiB) |
| **`max77759tcpc@0x25`** | **`hsi2c_6@0x108D0000`** | I2C `0x25` | Type-C PD/CC/VBUS controller — **shares the exact I2C bus already working in `SiloEl2.lean` (`max77779fg@0x36`)!** |
| **`eusb-repeater@0x3E`** | `hsi2c_9@0x10C90000` | I2C `0x3E` | Samsung eUSB2-to-USB2 repeater (`eusb_mode_control` reg `0x50` = `0x0A`, `gph1-0`) |

### 2.2 ABL Handoff State After `fastboot boot`

When booting via `fastboot boot silo-pixel-boot.img`, ABL **just ran its USB fastboot gadget on `0x11210000`**. Before jumping to EL2, ABL stops its fastboot transfer (`DCTL.RUN_STOP = 0`), but:
- `pd_hsi0` power domain and `usbdrd_phy0` reference clocks (`19.2 MHz`) are **typically left powered** (verify by reading `GSNPSID` at `0x1121C120`: a live controller returns `0x5533xxxx` / `0x3331xxxx`; if `pd_hsi0` was gated, an SError or `0x0` occurs — probe cautiously after confirming `pd_hsi0` PMU status).
- `max77759tcpc@0x25` is already negotiated as **UFP/Sink** with the host Mac connected.
- `eusb-repeater@0x3E` is already initialized in **Device mode** with Komodo's eUSB2 tuning parameters.

### 2.3 Option A — USB-C Device Gadget (CDC-ACM or Raw Bulk Console): **RECOMMENDED FIRST**

- **Why:** Reuses ABL's existing UFP/Device PHY & eUSB repeater state — **no VBUS boost, no TCPC role swap, no eUSB2 repeater reprogramming, no SuperSpeed lane orientation switch** (start in USB 2.0 High-Speed `DCFG.DEVSPD = 0` for maximum simplicity).
- **Minimal Bring-Up Sequence (~450–650 LOC in pure Lean + DMA ring):**
  1. Read `GSNPSID` (`+0xC120`), `GCTL` (`+0xC110`), `DSTS` (`+0xC70C`), `s2mpu_s0_hsi0` (`0x11070000`). Confirm `GCTL.PRTCAPDIR[13:12] == 2` (Device).
  2. Clear `DCTL.RUN_STOP` (bit 31), then pulse **Device Soft Reset** `DCTL.CSFTRST` (bit 30) and poll until bit 30 clears (**do NOT set `GCTL.CORESOFTRST`**, which resets PHY state).
  3. Set `GSBUSCFG0` (`+0xC100`) burst enables (`INCRBRSTEN | INCR16BRSTEN`), configure `DCFG` (`+0xC700`) for High-Speed (`DEVSPD = 0`), `DEVADDR = 0`.
  4. Program Event Buffer 0 (`GEVNTADRLO/HI` `+0xC400/+0xC404`, `GEVNTSIZ` `+0xC408` = `4096`, `GEVNTCOUNT` `+0xC40C` = `0`) in a 4 KiB-aligned non-cached/cache-cleaned DMA buffer.
  5. Enable device events in `DEVTEN` (`+0xC708`: `USBRST`, `CONNECTDONE`, `DISSCONNEVT`).
  6. Initialize physical EP0 OUT (`n=0`) & EP0 IN (`n=1`) via `DEPCMD`: `DEPSTARTCFG(0x9)` -> `DEPCFG(0x1)` (64 B MPS) -> `DEPXFERCFG(0x2)` -> set `DALEPENA` (`+0xC720`) = `0x3` -> queue 8-byte SETUP TRB (`DEPSTRTXFER(0x6)`).
  7. Set `DCTL.RUN_STOP = 1` -> host Mac sees USB connect, sends `GET_DESCRIPTOR` / `SET_ADDRESS` / `SET_CONFIGURATION`.
  8. Expose either **CDC-ACM** (shows up natively on macOS as `/dev/cu.usbmodem*` with zero host driver!) or **2-EP Bulk IN/OUT** (vendor class `0xFF`, fastboot-style, trivial Python `pyusb` host tool).

### 2.4 Option B — USB-C Host xHCI (for External Quectel Modem / UVC Camera)

- **Additional Hardware Steps Required Beyond Device Mode:**
  1. **Type-C DFP / VBUS 5V (`max77759tcpc@0x25` on `hsi2c_6@0x108D0000`):** Switch TCPC CC pins to Rp (Source), read CC1/CC2 polarity, and enable 5V VBUS (`extboost` / MAX77759 reverse boost mode `0xA` up to 900 mA–1.5 A) — *or* temporarily bypass VBUS control using a powered USB-C OTG hub.
  2. **eUSB2 Repeater Host Mode (`eusb-repeater@0x3E` on `hsi2c_9@0x10C90000`):** Reconfigure repeater from Device to Host mode and apply host PHY tuning (`phy-exynos-usbdrd-eusb.c`).
  3. **DWC3 Role Switch:** Set `GCTL.PRTCAPDIR[13:12] = 1` (Host) and configure `GUSB2PHYCFG0` / `GUSB3PIPECTL0`.
  4. **xHCI Stack (`0x11210000..0x11217FFF`, DMA in `xhci_dma_dram@97000000`):** `USBCMD.HCRST`, `DCBAAP`, `CRCR` (Command Ring), `ERSTBA` (Interrupter 0 Event Ring), `PORTSC` port reset, `Enable Slot` -> `Address Device` -> `Configure Endpoint`, plus USB class driver (CDC-ACM for Quectel AT commands / QMI/MBIM for IP data, or UVC bulk/isoch).
- **Effort:** **~1,200–1,800 LOC** total (still far cleaner and smaller than native Exynos 5400!).

---

## 3. Native Exynos 5400 5G Modem (`cpif` + `pcie@12100000`)

### 3.1 Verified PCIe Bus Assignment (`zumapro-pcie.dtsi`, `zumapro-board-pcie.dtsi`, `zuma-caimito-wlan.dtsi`)

| PCIe Controller | Channel | Lanes / Speed | Attached Device | Key Base Addresses | IOMMU / S2MPU |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`pcie_0@12100000`** | `ch-num = 0` (HSI1) | **Gen3 x2** (`a1.dtsi`) | **Samsung Exynos 5400 5G Modem** (`EP_SAMSUNG_MODEM`) | ELBI `0x12100000`, SOC `0x12110000`, PCS `0x12120000`, UDBG `0x12130000`, PHY `0x12140000`, I/A `0x12170000`, SYSREG `0x12020000`, DBI `0x12400000`, Cfg `0x40FFE000`, MMIO `0x40000000` (`16 MiB`), PMU `0x15463EC4` | `sysmmu_hsi1@12060000` (`okay`), `s2mpu_s0_hsi1@12090000` (`always-on`) |
| **`pcie_1@13120000`** | `ch-num = 1` (HSI2) | **Gen3 x1** | **Broadcom BCM4390a0 Wi-Fi** (`EP_BCM_WIFI`) | ELBI `0x13120000`, SOC `0x13130000`, PCS `0x13140000`, UDBG `0x13150000`, PHY `0x13160000`, I/A `0x13100000`, SYSREG `0x13020000`, DBI `0x13400000`, Cfg `0x60FFE000`, MMIO `0x60000000` (`16 MiB`), PMU `0x15463EC8` | `sysmmu_hsi2@131C0000` (`disabled`), `s2mpu_s0_hsi2@131F0000` (`always-on`) |

### 3.2 Exact Power-On GPIOs & S5910 Bit-Bang SPMI (`zumapro-board-cp-s5400-sit.dtsi`, `modem_ctrl_s5100.c`)

| Signal | Direction | GPIO | Pinctrl Block Base PA | Role |
| :--- | :--- | :--- | :--- | :--- |
| `PCIE0_PERST` | AP -> CP | `gph0-0` | `pinctrl_8` (`0x12040000`) | PCIe Ch0 reset (`perst-delay-us = 18000`) |
| `AP2CP_CP_PWR_ON` | AP -> CP | `gpp12-2` | `pinctrl_11` (`0x10840000`) | Modem main power enable |
| `AP2CP_NRESET_N` | AP -> CP | `gpp12-3` | `pinctrl_11` (`0x10840000`) | Modem cold reset (active low) |
| `AP2CP_PM_WRST_N` | AP -> CP | `gpp8-3` | `pinctrl_11` (`0x10840000`) | CP PMIC warm reset |
| `AP2CP_WAKEUP` | AP -> CP | `gpp16-0` | `pinctrl_11` (`0x10840000`) | PCIe L1.2 / sleep wake AP->CP |
| `AP2CP_DUMP_NOTI` | AP -> CP | `gpp16-1` | `pinctrl_11` (`0x10840000`) | Crash dump request |
| `AP2CP_PDA_ACTIVE` | AP -> CP | `gpp16-2` | `pinctrl_11` (`0x10840000`) | AP alive indicator |
| `AP2CP_CP_WRST_N` | AP -> CP | `gpp16-3` | `pinctrl_11` (`0x10840000`) | CP warm reset |
| `AP2CP_PARTIAL_RST_N` | AP -> CP | `gpp21-6` | `pinctrl_12` (`0x10C40000`) | Partial reset |
| `CP2AP_CP_PS_HOLD` | CP -> AP | `gpa5-0` | `pinctrl_2` (`0x154E0000`) | Modem power-good hold |
| `CP2AP_WAKEUP` | CP -> AP | `gpa5-1` | `pinctrl_2` (`0x154E0000`) | PCIe wake CP->AP |
| `CP2AP_PHONE_ACTIVE` | CP -> AP | `gpa5-2` | `pinctrl_2` (`0x154E0000`) | Modem booted & active |
| `CP2AP_CP_WRST_N` | CP -> AP | `gpa7-3` | `pinctrl_0` (`0x154D0000`) | CP warm reset status (`XEINT_17`) |
| `S5910_BB` SPMI | Bit-bang | `gpa3-2` (CLK), `gpa3-3` (DAT) | `pinctrl_0` (`0x154D0000`) | 10 µs bit-bang SPMI to CP PMIC (`0x00`) & S5910 clock buffer (`0x05`) |

**Cold Power-On Sequence (`gpio_power_offon_cp` in `modem_ctrl_s5100.c`):**
1. Pulse `AP2CP_WAKEUP=1` (10 ms) -> `0`; drive `NRESET=0`, (if re-powering: S5910 SPMI slave `0x05` `on_seq`: `0x211←0x47`, `0x236←0x0E`, `0x215←0x7F`, `0x20E←0x00`), `CP_WRST_N=0`, `CP_PWR=0` (30 ms), `PM_WRST_N=0` (50 ms).
2. Assert in order: `PM_WRST_N=1` (10 ms) -> `CP_PWR=1` (10 ms) -> `NRESET=1` (10 ms) -> `CP_WRST_N=1`.
3. Poll `CP2AP_CP_PS_HOLD` (`gpa5-0`) high.

### 3.3 Exact `cp_rmem*` Shared-Memory Layout & Boot / SIT Ring Protocol (`zumapro-rmem.dtsi`, `zuma-cp-s5300-sit.dtsi`, `modem_ctrl.h`, `include/sbd.h`)

| Reserved Memory | Physical Base | Size | Sub-Regions & Protocol Layout |
| :--- | :--- | :--- | :--- |
| **`cp_rmem`** (`rmem 0`) | `0xEA400000` | `12 MiB` (`0x00C00000`) | **`SHMEM_IPC`** (`+0x0`, `8 MiB`, cached): `+0x0000` `CTRL_RGN` (1 KiB, legacy FMT/RAW head/tail `+0x8/+0x18`), `+0x0400` `CMD_RGN` (1 KiB), **`+0x0800` `DRAM_V1` control messages** (`ap2cp_msg` `+0x800`, `cp2ap_msg` `+0x804`, `ap2cp_united_status` `+0x808`, `cp2ap_united_status` `+0x80C`, `ap2cp_kerneltime` `+0x824`), `+0x0800..0xFFFF` `struct sbd_global_desc` (up to 32 SBD bidirectional ring channels: `umts_ipc` ch `FMT_0`, `umts_rfs0`, `umts_boot0`, `rmnet`, etc.), `+0x10000..` SBD buffers, `+0x400000` `srinfo` (`3 MiB`).<br>**`SHMEM_GNSS_FW`** (`+0x800000`, `4 MiB`). |
| **`cp_msi_rmem`** (`rmem 1`) | `0xF6200000` | `4 KiB` (`0x1000`) | **`SHMEM_MSI`** (uncached) — `struct msi_reg_type`: `+0x00 msi_data`, `+0x04 msi_check`, `+0x08 err_report`, `+0x10 boot_stage` (`enum boot_stage_bit_s5400`), `+0x14 img_addr_lo`, `+0x18 img_addr_hi`, `+0x1C img_size`, `+0x20 otp_version`, `+0x30 flag_cafe`. |
| **`cp_rmem_1`** (`rmem 2`) | `0xE8000000` | `32 MiB` (`0x02000000`) | **`SHMEM_PKTPROC` (DL)** (`+0x0`, `28 MiB`: info `+0x0`, desc `+0x1000` (`0xFF000`), 4 DL queues, buff `+0x100000` (`27 MiB`), CP view `0x20000000`).<br>**`SHMEM_PKTPROC_UL` (UL)** (`+0x1C00000`, `4 MiB`: info `+0x0`, desc `+0x1000`, 2 UL queues, buff `+0x90000`). |
| **`cp_aoc_rmem`** (`rmem 3`) | `0x197FD000` | `12 KiB` (`0x3000`) | **`SHMEM_VSS`** (AoC voice audio mailbox, uncached). |

**Boot & Runtime Flow:**
1. **Stage 1 (PCIe ROM Boot, `LINK_ATTR_XMIT_BTDLR_PCIE`):** Power on CP -> bring up `pcie_0@12100000` at min speed (`Gen1`) -> enumerate S5400 EP -> map BAR0 (`doorbell_addr`) -> copy signed PBL/BL1 from UFS `modem_a` into `SHMEM_IPC` -> write `img_addr_lo/hi/size` into `0xF6200014..0x1C` -> ring PCIe BAR0 doorbell (`intval_ap2cp_msg = 0`) -> poll `boot_stage` (`0xF6200010`) through `BOOT_STAGE_5400_DOWNLOAD_PBL_DONE_BIT` / `BL1_DOWNLOAD_DONE_BIT` -> tear down & re-link PCIe at max speed (`Gen3 x2`).
2. **Stage 2 (Main Modem + NV Upload):** Stream main baseband binary (`modem.bin`) and NV/EFS files (`nv_protected.bin`, `nv_normal.bin`) over `umts_boot0` / `umts_rfs0` -> wait for `CP2AP_PHONE_ACTIVE` (`gpa5-2`) high and `CMD_INIT_END` in `cp2ap_msg` (`0xEA400804`).
3. **Runtime SMS + Data (`PROTOCOL_SIT` + `SBD` + `PKTPROC`):**
   - Control plane (SIM, registration, SMS PDU, PDP attach): **Samsung SIT binary protocol** over SBD channel `EXYNOS_CH_ID_FMT_0` (`umts_ipc`).
   - Data plane (IPv4/IPv6): **PKTPROC** descriptor rings in `cp_rmem_1` (`0xE8000000` DL, `0xE9C00000` UL), signaled via PCIe BAR0 doorbell (AP->CP) and MSI-X / `cp_msi_rmem` (CP->AP).

### 3.4 Realistic LOC Estimate & Hard Blockers for Native S5400

| Component | Estimated Bare-Metal LOC | Risk / Blocker Level |
| :--- | :--- | :--- |
| Exynos Gen3 PCIe RC + `pcie-exynos-zuma-rc-cal.c` (864 LOC PHY magic) + `sysmmu_hsi1` / ATU | ~2,500–3,500 | High (undocumented HSI1 PHY/PCS calibration & L1.2 handshake) |
| GPIO power-on + S5910 bit-bang SPMI + wake/sleep state machine | ~600 | Low-Medium |
| UFS partition + ext4/f2fs reader (`modem_a` + `efs` NV data) | ~1,500–2,500 | Medium |
| Multi-stage CP Boot Daemon (`cbd` equivalent) + `umts_rfs0` NV file server | ~2,000–3,000 | **Blocker** (proprietary `/vendor/bin/cbd` protocol & NV layout) |
| `cpif` SBD + PKTPROC ring engine + MSI/doorbell | ~1,500–2,000 | Medium (open-source in `s5400/`) |
| **Samsung SIT RIL Control Protocol** (SIM/eSIM, network attach, SMS, PDP) | **~4,000–8,000+** | **Hard Blocker** (closed-source `/vendor/lib64/libsitril.so`, zero public spec) |
| **Total** | **~12,000–20,000+ LOC** | **Not recommended for pure-Lean EL2 v1** |

**Recommended Architecture for Cellular on Silo EL2:**
- **Zero-Linux Cellular:** Use **USB-C Host xHCI** (Track 2B) + external Quectel/Sierra USB modem (standard AT commands + QMI/MBIM, ~1,500 LOC, zero proprietary blobs).
- **Internal S5400 Modem with Formal Isolation:** Keep `pcie@12100000` + `cp_rmem*` assigned exclusively to a **Stage-2-caged EL1 Linux/radio Blob VM**, exposing only validated SMS/IP packets to Silo EL2 over the existing `HVC(MODEM_SMS)` doorbell already implemented in `SiloEl2.lean`!

---

## 4. Integration Checklist for `SiloUfs.lean`

`drivers/io/SiloUfs.lean` has been compile-checked with `lean -c` and freestanding `aarch64-unknown-none-elf` clang with **zero errors**, **zero `Nat`/`Int` symbols**, and **zero missing `lean.h` primitives**.

To wire the live UFS probe into `silo-el2` on `komodo`:
1. Add `0x13200000..0x132001FC` to `mmio_window_allowed()` in `pixel_main.c` (and optionally `0x131F0000..0x131F000C` to inspect `s2mpu_s0_hsi2` `CTRL0`).
2. Compile `drivers/io/SiloUfs.lean` alongside `SiloEl2.lean` in `build_pixel.sh`.
3. Call `silo_ufs_probe_caps()`, `silo_ufs_probe_status()`, `silo_ufs_link_state()`, `silo_ufs_probe_utrl_base()`, `silo_ufs_probe_runtime()`, and `silo_ufs_dme_get(0x1560, 0)` from `pixel_main.c` to print ABL's exact live UFS link state on the OLED console before adding UTRL `READ(10)`.
