# Silo Phone (`silo-el2`)

**Zero-Linux, Pure-Lean 4 ARM64 EL2 Unikernel Phone OS for Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`).**

Silo EL2 boots directly at ARM64 **EL2** via RAM-only `fastboot boot` (zero flash modification, zero Linux kernel) into a ~553 KiB freestanding image compiled from **39 pure-Lean 4 hardware drivers** with **zero dynamic Lean runtime symbols** and **zero heap allocations** in the driver path.

Security-sensitive state (crypto keys, vault PIN checks, secret handles) uses the `lean4-secret-handles` compiler extensions:
- **`@[secret]`**: constant-time compilation (`PSTATE.DIT`, no FP/SIMD spills, automatic register & buffer zeroization)
- **`@*` linear uniqueness types**: single-ownership resource and DMA/buffer handles checked at compile time
- **Compile-time `decide` proofs**: register offsets, DMA layouts, wire protocols, and state-machine invariants verified by the Lean kernel at build time

---

## Live-Verified Hardware Bring-Up (Google Pixel 9 Pro XL / Tensor G4)

| Subsystem | Pure-Lean 4 Driver(s) | Silicon / Protocol | Live Hardware Status |
| :--- | :--- | :--- | :--- |
| **EL2 Hypervisor & Vault** | `SiloEl2.lean` | ARM64 Stage-2 MMU, SMC trap, HVC IPC, `@[secret]` CT verify | **Verified** — 5/5 isolation & vault checks live at `CurrentEL=2`, `PSTATE.DIT=1` |
| **OLED Display & 5-App Shell** | `SiloPhoneUi.lean`, `SiloShell.lean`, `SiloKeyboard.lean`, `SiloRadioUi.lean`, `SiloCallUi.lean` | `DECON0` + `DPP0` (`1344x2992` BGRA, 60 FPS), EL2 Normal-WB MMU, QWERTY, Live In-Call UI | **Verified** — 60 FPS live 5-App Shell (Phone + Live In-Call VU/Mute/Speaker/DTMF/Hangup, Beeper Messages, Camera, Vault, Sys/Radio) |
| **Capacitive Touchscreen** | `SiloTouch.lean`, `SiloAcpm.lean` | Synaptics `S3908` (`SPI20`, TCM v1) + `S2MPG14` ACPM rails (`LDO4M`/`LDO25M`) | **Verified** — live multi-touch (`13440x29920`) driving the dialer & QWERTY keyboard |
| **Physical Buttons** | `SiloGpio.lean` | `GPA` / `GPH` GPIO (`VolUp`, `VolDown` Fastboot failsafe, `Power`) | **Verified** — hardware `VolDown` reboot-to-fastboot failsafe |
| **Haptics & Audio** | `SiloHaptics.lean`, `SiloAudio.lean` | Cirrus `CS40L26A` (`ID=0x40A260A1`) + Dual `CS35L41` (`ID=0x035A40B2`) | **Verified** — live haptic click feedback & smart amp bring-up |
| **UFS 4.0 Storage & `ext4`** | `SiloUfs.lean`, `SiloUfsRead.lean`, `SiloUfsScan.lean`, `SiloExt4.lean` | `UFS 0x13200000`, `NOP_IN`, GPT LUN0, Android `super` LP, read-only `ext4` | **Verified** — streams multi-MB sparse `ext4` firmware directly from `vendor_a` |
| **Hardware Crypto Vault & Secret Store** | `SiloVault.lean`, `SiloSecretStore.lean` | Pure-Lean BLAKE3 + `@*` linear handle + `@[secret]` CT PIN & 8-slot BLAKE3-XOF/MAC AEAD (`SVL1`) | **Verified** — live GPT LUN0 BLAKE3 digest, constant-time PIN unlock/wipe, 8-slot authenticated encrypted secret store (`vault_ctl.py`, 0 NEON/FP, 0 branches, 92/92-byte tamper rejection, encrypted `.silo` export/import) |
| **USB-C, Networking & Beeper** | `SiloUsb.lean`, `SiloNet.lean`, `SiloBeeper.lean`, `SiloXhci.lean` | `DWC_usb31` (`18d1:5110`), TCPC `0x25`, xHCI, Pure-Lean IPv4/UDP/DNS/TCP/HTTP (`SNT1`), Beeper `SBP1` (`MSG_TEXT_REPLY` + UDP/5110) | **Verified** — live `example.com` DNS + TCP + `HTTP/1.1 200 OK`, full free-text QWERTY Beeper bridge over USB-C & untethered Wi-Fi 7 UDP/5110 (`beeper_usb_proxy.py --auto-beeper` live Beeper Client API 5.0.0 detection) |
| **VoIP Phone Calls (SIP/RTP)** | `SiloSipPhone.lean`, `SiloCallUi.lean` | Pure-Lean RFC 3261 `SIP` + `SDP` + RFC 3550 `RTP` ITU-T G.711 µ-law PCMU over Wi-Fi 7 (`sip_gateway.py`) | **Verified** — end-to-end `INVITE -> 100/180/200 OK -> ACK -> 214 B 20 ms RTP PCMU voice/DTMF -> BYE` + optional PSTN SIP trunk proxy + live `SiloCallUi` VU meter |
| **Wi-Fi 7 (`BCM4390` B1)** | `SiloWifiPcie.lean`, `SiloWifiS2mpu.lean`, `SiloWifiMsgBuf.lean`, `SiloWifiFlow.lean`, `SiloWifiNet.lean` | Tensor G4 PCIe1 RC (`DBI`/`DBI2` + BOOKER NCI), BAR2 TCM, IPC v9 5-ring DMA, CLM, `escan`, WPA2-PSK, Flowring TX/RX, 802.3/ARP/DHCP/ICMP/DNS/TCP/HTTP | **Verified** — 100% UFS `ext4` firmware boot (862 ms), 19/19 CLM chunks, live scan & WPA2-PSK 4-way handshake (`WLC_E_PSK_SUP` keyed + PMK zeroization), live untethered RFC 2131 DHCP lease, ARP, ICMP Ping to gateway & `1.1.1.1` (`4 ms`), **live untethered RFC 1035 DNS (`example.com`, `2 ms`) + active TCP 3-way handshake + `HTTP/1.1 200 OK` (`12 ms`) directly over Wi-Fi 7 with zero USB NAT** |
| **5G Modem (`Exynos 5400`)** | `SiloModemPcie.lean`, `SiloModemToc.lean`, `SiloModemIpc.lean`, `SiloModemBoot.lean`, `SiloModemControl.lean`, `SiloS2mpu.lean` | PCIe0 RC (`144D:A5A5`), `s5910` SPMI, BAR0/BAR2 + iATU + MSI, `S2MPU v9` 2 MiB cage (`0x84200000`), UFS `modem_a` TOC + `BOOT` CRC-32 + Stage-1 BootROM + Pixel `SIT` Dial/SMS/SIM (`SMD1`) | **Verified** — live `PCIe0 S_L0` (`144D:A5A5`), BAR0 (`64 KiB @ 0x40000000`) & BAR2 (`1 MiB @ 0x40400000`), 10/10 Samsung `modem.bin` TOC sections + `138,240 B` `TOC[1] BOOT` streamed off UFS 4.0, fail-closed Stage-1 PCIe BootROM handoff (`0x84280000`), Pixel `SIT` cellular Dial/Hangup/Answer/SIM & 3GPP TS 23.040/23.038 SMS-SUBMIT GSM-7 (`modem_ctl.py`), clean `S2MPU` `DENY ALL` power-off |
| **Camera Subsystem** | `SiloCamera.lean`, `SiloCameraHw.lean`, `SiloCameraCsis.lean`, `SiloCameraSensor.lean`, `SiloCameraDebayer.lean`, `SiloCameraOps.lean` | `S2MPG15` ACPM, `SLG51002` PMIC (`0x75`), `CMU_TOP` `CIS_CLK1/3` (`VCLK_QCH_DIS=0x06`), `pd_ispfe` + EL3 TZPC, all-9 `CSIS0..8` v8.1 + `S2MPU_ISPFE` (`0x84600000`), `SCM1` USB-C inspector, `RAW10` debayer, 6-button Ops state machine | **Verified** — live `SLG51002` (`PATN_ID=0xB13103`), Front 42 MP Sony `IMX858` (`0x0858`, live 3-trio MIPI C-PHY CCS `AUTO`), **100% zero-CRC-error live MIPI C-PHY 3-trio frame lock on `CSIS6` (`0x1C0A0000`: `INT0=0x0000`, `FS_INT=0x01`, `FE_INT=0x01`, `FRM_CNT_CH0=4` in 80 ms, 14/14 `--sweep-cphy` locks), 6/6 hang-free warm-idle `K -> C -> K` power cycling**, fault-safe EL2 `ISPFE` peek/poke (`--ispfe-rd`/`--ispfe-wr`), `SiloCameraOps` (`LENS`/`LIVE-BAR`/`EV±`/`SHUTTER`/`RE-LOCK`), Rear 50 MP Samsung `S5KGNK` (`0x08EF`), and `RAW10` OLED blitter |

---

## Repository Layout

- `SiloEl2.lean` — Core EL2 hypervisor policy, HVC IPC dispatcher, and `@[secret]` vault verification
- `drivers/` — 39 freestanding Pure-Lean 4 drivers and companion hardware bring-up notes:
  - `audio/`, `beeper/`, `camera/`, `gpio/`, `haptics/`, `io/`, `modem/`, `net/`, `phone/`, `security/`, `touch/`, `ui/`, `usb/`, `vault/`, `wifi/`, `xhci/`
- `pixel_boot.S`, `pixel_main.c`, `pixel_blob_vm.c`, `pixel.ld` — Position-independent ARM64 EL2 boot entry, MMU/Stage-2 setup, and driver integration harness
- `el2_boot.S`, `el2_main.c`, `blob_vm.c`, `link.ld` — Standalone QEMU EL2 hypervisor build
- `include/lean/lean.h` — Minimal freestanding zero-allocation Lean 4 C runtime header
- `mkbootv4.py` — Android Boot Image Header v4 packer
- `build_pixel.sh` / `build.sh` — Freestanding build & automated QEMU pre-flight scripts

---

## Building & QEMU Pre-Flight

### Prerequisites
- `lean4-secret-handles` Lean 4 compiler binary (set via `LEAN_BIN=/path/to/lean`, or installed on `PATH`)
- Lean 4 toolchain (`clang` + `ld64.lld` for `aarch64-unknown-none-elf`)
- `qemu-system-aarch64` (for automated pre-flight verification)
- `python3` (standard library only; `libusb-1.0` for host USB-C tools)

### Build & Run QEMU Pre-Flight
```bash
export LEAN_BIN=/path/to/lean4-secret-handles/bin/lean
./build_pixel.sh
```
This compiles all 39 Pure-Lean 4 drivers to freestanding ARM64 C, links the position-independent EL2 image, packs `build/silo-pixel-boot.img` (Android Header v4), and boots `build/silo-pixel.Image` under `qemu-system-aarch64 -M virt,virtualization=on,gic-version=3` to verify all 5 EL2 isolation & `@[secret]` vault self-tests plus all 5 phone pillars.

---

## Safe RAM-Only Boot on Pixel 9 Pro XL (`komodo`)

> **Never flash** `silo-pixel-boot.img` to persistent partitions. Always use RAM-only `fastboot boot` so a reboot restores stock Android cleanly.

```bash
# Boot into RAM from bootloader/fastboot mode
fastboot boot build/silo-pixel-boot.img

# Inspect live boot & peripheral logs over USB-C (18d1:5110)
python3 drivers/usb/silo_ctl.py log

# Live Pure-Lean DNS + TCP + HTTP fetch over USB-C NAT bridge
python3 drivers/net/host_net_bridge.py --fetch-test

# Live BCM4390 Wi-Fi 7 UFS firmware boot, 802.11 scan, dynamic WPA2-PSK join, and untethered DHCP/ARP/Ping
# (credentials are passed only at runtime and immediately zeroized in EL2 RAM)
python3 drivers/wifi/wifi_ctl.py --boot-ufs
python3 drivers/wifi/wifi_ctl.py --scan
python3 drivers/wifi/wifi_ctl.py --join "<SSID>" --psk "<PASSPHRASE>"
# Then trigger untethered Wi-Fi 7 DHCP + ARP + ICMP Ping ('d') or Camera HW I2C probe ('c'/'C') over USB-C!

# 1. Operate Camera: Golden zero-CRC C-PHY stream, live ISPFE peek/poke & PNG capture (SCM1)
python3 drivers/camera/cam_ctl.py --probe
python3 drivers/camera/cam_ctl.py --stream front --colorbar --golden-cphy
python3 drivers/camera/cam_ctl.py --ispfe-rd 0x1c320000 32 --nonzero-only
python3 drivers/camera/cam_ctl.py --capture-png /tmp/live.png

# 2. Operate 5G Modem (Exynos 5400): UFS TOC, PCIe0 wake, Stage-1 BOOT, SIM, SIT Dial & 3GPP SMS (SMD1)
python3 drivers/modem/modem_ctl.py --toc
python3 drivers/modem/modem_ctl.py --info --wake --boot-stage1
python3 drivers/modem/modem_ctl.py --sim-status
python3 drivers/modem/modem_ctl.py --dial +15551234567
python3 drivers/modem/modem_ctl.py --send-sms +15551234567 "Hello from Silo"
python3 drivers/modem/modem_ctl.py --power-off

# 3. Store Secrets: 8-Slot @[secret] + @* BLAKE3 AEAD Vault with Encrypted .silo Backup (SVL1)
python3 drivers/vault/vault_ctl.py --unlock 1337
python3 drivers/vault/vault_ctl.py --put 0 wifi_psk "my-secret-value"
python3 drivers/vault/vault_ctl.py --list
python3 drivers/vault/vault_ctl.py --get 0
python3 drivers/vault/vault_ctl.py --export backup.silo
python3 drivers/vault/vault_ctl.py --lock

# 4. Make Phone Calls: Pure-Lean RFC 3261 SIP + SDP + RFC 3550 RTP G.711 PCMU over Wi-Fi 7
python3 drivers/phone/sip_gateway.py --echo-server --bind 0.0.0.0 --port 5060 --rtp-port 5062
# Or bridge to a real PSTN SIP trunk (password via env ONLY):
SIP_PASSWORD="<password>" python3 drivers/phone/sip_gateway.py --trunk-host sip.example.net --trunk-user myuser

# 5. Connect to Beeper: Live Beeper Desktop Local API (127.0.0.1:23373) over USB-C OR Untethered Wi-Fi 7 UDP/5110
BEEPER_TOKEN="<local_api_token>" python3 drivers/beeper/beeper_usb_proxy.py --auto-beeper
# Wireless Wi-Fi 7 transport (zero USB cable):
BEEPER_TOKEN="<local_api_token>" python3 drivers/beeper/beeper_usb_proxy.py --auto-beeper --pixel-ip 192.168.2.94 --wifi-port 5110

# Return cleanly to Fastboot over USB-C (or hold Volume Down on device)
python3 drivers/usb/silo_ctl.py reboot-fb
```

---

## Security Notes
- No Wi-Fi credentials, API tokens, or device serial numbers are stored in this repository.
- Runtime Wi-Fi join credentials (`WF_CMD_JOIN_REQ`) are scrub-zeroized across EL2 buffers, stack, and DMA RAM immediately after `WLC_SET_WSEC_PMK` handoff.
- `S2MPU v9` DMA firewall cages untrusted PCIe/peripheral DMA masters and enforces `DENY ALL` lockdown on the modem by default.
