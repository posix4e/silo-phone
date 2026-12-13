# Silo Phone (`silo-el2`)

**Zero-Linux, Pure-Lean 4 ARM64 EL2 Unikernel Phone OS for Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`).**

Silo EL2 boots directly at ARM64 **EL2** via RAM-only `fastboot boot` (zero flash modification, zero Linux kernel) into a ~578 KiB freestanding image compiled from **40 pure-Lean 4 hardware drivers** with **zero dynamic Lean runtime symbols** and **zero heap allocations** in the driver path.

Security-sensitive state (crypto keys, vault PIN checks, secret handles) uses the `lean4-secret-handles` compiler extensions:
- **`@[secret]`**: constant-time compilation (`PSTATE.DIT`, no FP/SIMD spills, automatic register & buffer zeroization)
- **`@*` linear uniqueness types**: single-ownership resource and DMA/buffer handles checked at compile time
- **Compile-time `decide` proofs**: register offsets, DMA layouts, wire protocols, and state-machine invariants verified by the Lean kernel at build time

---

## Live-Verified Hardware Bring-Up (Google Pixel 9 Pro XL / Tensor G4)

| Subsystem | Pure-Lean 4 Driver(s) | Silicon / Protocol | Live Hardware Status |
| :--- | :--- | :--- | :--- |
| **EL2 Hypervisor & Vault** | `SiloEl2.lean` | ARM64 Stage-2 MMU, SMC trap, HVC IPC, `@[secret]` CT verify, fault-safe MMIO probe & auto-Fastboot panic recovery | **Verified** — 5/5 isolation & vault checks live at `CurrentEL=2`, `PSTATE.DIT=1`; `el2_probe_read32` caught & recovered 17 real hardware aborts with zero crash; `el2_panic` auto-reboots cleanly to Fastboot |
| **OLED Display & 5-App Shell** | `SiloPhoneUi.lean`, `SiloShell.lean`, `SiloKeyboard.lean`, `SiloRadioUi.lean`, `SiloCallUi.lean` | `DECON0` + `DPP0` (`1344x2992` BGRA, 60 FPS), EL2 Normal-WB MMU, QWERTY, Live In-Call UI | **Verified** — 60 FPS live 5-App Shell (Phone + Live In-Call VU/Mute/Speaker/DTMF/Hangup, Beeper Messages, Camera, Vault, Sys/Radio) |
| **Capacitive Touchscreen** | `SiloTouch.lean`, `SiloAcpm.lean` | Synaptics `S3908` (`SPI20`, TCM v1) + `S2MPG14` ACPM rails (`LDO4M`/`LDO25M`) | **Verified** — live multi-touch (`13440x29920`) driving the dialer & QWERTY keyboard |
| **Physical Buttons & Power** | `SiloGpio.lean` | `GPA` / `GPH` GPIO (`VolUp`, `VolDown` Fastboot failsafe, 3 s `Power` / USB `'O'` `PSCI SYSTEM_OFF`) | **Verified** — hardware `VolDown` reboot-to-fastboot failsafe + clean camera/modem teardown before `PSCI SYSTEM_OFF` |
| **Haptics & Audio** | `SiloHaptics.lean`, `SiloAudio.lean` | Cirrus `CS40L26A` (`ID=0x40A260A1`) + Dual `CS35L41` (`ID=0x035A40B2`) | **Verified** — live haptic click feedback & smart amp bring-up |
| **UFS 4.0 Storage & `ext4`** | `SiloUfs.lean`, `SiloUfsRead.lean`, `SiloUfsScan.lean`, `SiloExt4.lean` | `UFS 0x13200000`, `NOP_IN`, GPT LUN0, Android `super` LP, read-only `ext4` | **Verified** — streams multi-MB sparse `ext4` firmware directly from `vendor_a` |
| **Hardware Crypto Vault & Secret Store** | `SiloVault.lean`, `SiloSecretStore.lean` | Pure-Lean BLAKE3 + `@*` linear handle + `@[secret]` CT PIN & 8-slot BLAKE3-XOF/MAC AEAD (`SVL1`) | **Verified Live on Silicon** — `vault_ctl.py` sub-millisecond (`0.31–0.69 ms`) unlock (`FP=0x656aeb25`), put/get/list, encrypted `.silo` export -> wipe -> import exact round-trip, and fail-closed lock rejection (`total_wipes=20`, 0 NEON/FP, 0 branches) |
| **USB-C, Networking & Beeper** | `SiloUsb.lean`, `SiloNet.lean`, `SiloBeeper.lean`, `SiloBeeperHttp.lean`, `SiloXhci.lean` | `DWC_usb31` (`18d1:5110`), TCPC `0x25`, xHCI, Pure-Lean IPv4/UDP/DNS/TCP/HTTP (`SNT1`), Beeper `SBP1` (USB-C & UDP/5110), **Direct Zero-Proxy Beeper Client API v5.0.0 HTTP/1.0 + Streaming JSON** | **Verified Live on Silicon** — live `example.com` DNS + TCP + `HTTP/1.1 200 OK`; wireless Wi-Fi 7 `SBP1` over UDP/5110 (`bpUnread=7`); **direct zero-proxy Wi-Fi 7 TCP `GET /v1/chats?limit=4` from Pixel straight to Beeper Desktop (`HTTP 401`, `326 B`, `10 ms` RTT, Bearer token sealed in Vault Slot 0 & zeroized immediately after TX, `beeper_direct_setup.py`)** |
| **VoIP Phone Calls (SIP/RTP)** | `SiloSipPhone.lean`, `SiloCallUi.lean` | Pure-Lean RFC 3261 `SIP` + `SDP` + RFC 3550 `RTP` ITU-T G.711 µ-law PCMU over Wi-Fi 7 (`sip_gateway.py`) | **Verified Live on Silicon** — untethered Wi-Fi 7 LAN ARP + SIP auto-pairing + full `INVITE -> 100/180/200 OK -> ACK -> 75/75 bidirectional 20 ms RTP PCMU voice frames (160 B, peak=16764, jitter=14.25 ms, OLED VU=7/15) -> BYE -> 200 OK` |
| **Wi-Fi 7 (`BCM4390` B1)** | `SiloWifiPcie.lean`, `SiloWifiS2mpu.lean`, `SiloWifiMsgBuf.lean`, `SiloWifiFlow.lean`, `SiloWifiNet.lean` | Tensor G4 PCIe1 RC (`DBI`/`DBI2` + BOOKER NCI), BAR2 TCM, IPC v9 5-ring DMA, CLM, `escan`, WPA2-PSK, Flowring TX/RX, 802.3/ARP/DHCP/ICMP/DNS/TCP/HTTP | **Verified Live on Silicon** — 100% UFS `ext4` firmware boot, 19/19 CLM chunks, live scan & WPA2-PSK 4-way handshake (`WLC_E_PSK_SUP` keyed + PMK zeroization), live untethered RFC 2131 DHCP lease, LAN ARP auto-responder, ICMP Ping (`4–5 ms`), **live untethered RFC 1035 DNS (`example.com`, `2–9 ms`) + active TCP + `HTTP/1.1 200 OK` (`12–18 ms`) directly over Wi-Fi 7 with zero USB NAT** |
| **5G Modem (`Exynos 5400`)** | `SiloModemPcie.lean`, `SiloModemToc.lean`, `SiloModemIpc.lean`, `SiloModemBoot.lean`, `SiloModemControl.lean`, `SiloS2mpu.lean` | PCIe0 RC (`144D:A5A5`), `s5910` SPMI, BAR0/BAR2 + iATU + MSI, `S2MPU v9` 2 MiB cage (`0x84200000`), UFS `modem_a` TOC + `BOOT` CRC-32 + Stage-1 BootROM + Pixel `SIT` Dial/SMS/SIM (`SMD1`) | **Verified Live on Silicon** — `modem_ctl.py` live `PCIe0 S_L0` (`144D:A5A5`, `1.75 ms`), BAR0 (`0x40000000`) & BAR2 (`0x40400000`), `S2MPU_HSI1` 2 MiB 64K SMPT cage (`0x0000000200000002`) + inbound SHMEM/MSI (`0x551d002084200000`, `ROM_READY=0xFF`), **live Exynos 5400 Stage-1 `BOOT` (`138,240 B` `TOC[1] BOOT` DMA-fetched from `0x84280000`, cryptographically verified & executed -> `BL1_DOWNLOAD_DONE`, `boot_stage=0x00003FFF [STAGE2_BL1_DONE]`, `err_report=0` in `295.65 ms`!)**, live `s5910` SIM (`eSE_EN=1, eSE_RST=1`), Pixel `SIT` Dial (`36 B`) & 3GPP SMS-SUBMIT (`39 B`), clean `S2MPU` `DENY ALL` power-off (`216.96 ms`) |
| **Camera Subsystem** | `SiloCamera.lean`, `SiloCameraHw.lean`, `SiloCameraCsis.lean`, `SiloCameraSensor.lean`, `SiloCameraDebayer.lean`, `SiloCameraOps.lean` | `S2MPG15` ACPM, `SLG51002` PMIC (`0x75`), `CMU_TOP` `CIS_CLK1/3` (`VCLK_QCH_DIS=0x06`), `pd_ispfe` + EL3 TZPC, all-9 `CSIS0..8` v8.1 + `LOCH6` `WDMA` + `S2MPU_ISPFE` (`0x84600000`), `SCM1` USB-C inspector, `RAW10` debayer, 6-button Ops state machine | **Verified Live on Silicon** — `cam_ctl.py --discover-wdma` & `--stream`: live `SLG51002` (`PATN_ID=0xB13103`), Front 42 MP Sony `IMX858` (`0x0858`), **zero-CRC-error live 3-trio MIPI C-PHY frame lock on `CSIS6` (`INT0=0x0000`, `FSFE=0x0101`, `FCNT=4`, 14/14 `--sweep-cphy` locks)**, fault-safe `ISPFE` WDMA scan recovering 17 real hardware aborts in `0x1C300000` & decoding 159 live regs across `CSIS_CORE`/`LOCH0`/`LOCH6`/`PDMA`, **live `LOCH6` (`0x1C321C00`) `WDMA_CSR_CHECK` clamped to `0x849FFFE0` (`+0x154`) & 32-entry Base PA Ring sanitized to `0x84600000` (`+0x1C0..+0x2BC`)**, 6/6 hang-free warm-idle `K -> C -> K` cycling, `SiloCameraOps`, Rear 50 MP `S5KGNK`, and `RAW10` OLED blitter |

---

## Repository Layout

- `SiloEl2.lean` — Core EL2 hypervisor policy, HVC IPC dispatcher, and `@[secret]` vault verification
- `drivers/` — 40 freestanding Pure-Lean 4 drivers and companion hardware bring-up notes:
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
This compiles all 40 Pure-Lean 4 drivers to freestanding ARM64 C, links the position-independent EL2 image, packs `build/silo-pixel-boot.img` (Android Header v4), and boots `build/silo-pixel.Image` under `qemu-system-aarch64 -M virt,virtualization=on,gic-version=3` to verify all 5 EL2 isolation & `@[secret]` vault self-tests plus all 5 phone pillars and direct Beeper HTTP/JSON.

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

# Live BCM4390 Wi-Fi 7 1-command bring-up (UFS firmware boot -> WPA2-PSK join -> DHCP/ARP/Ping/DNS/HTTP)
# (credentials are passed only at runtime and immediately zeroized in EL2 RAM)
python3 drivers/wifi/wifi_ctl.py --connect "<SSID>" --psk "<PASSPHRASE>"

# 1. Operate Camera: Golden zero-CRC C-PHY stream, fault-safe ISPFE WDMA discovery & PNG capture (SCM1)
python3 drivers/camera/cam_ctl.py --probe
python3 drivers/camera/cam_ctl.py --stream front --colorbar --golden-cphy
python3 drivers/camera/cam_ctl.py --discover-wdma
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
python3 drivers/phone/sip_gateway.py --echo-server --pixel-ip <PIXEL_IP> --port 5060 --rtp-port 5062
# Or bridge to a real PSTN SIP trunk (password via env ONLY):
SIP_PASSWORD="<password>" python3 drivers/phone/sip_gateway.py --trunk-host sip.example.net --trunk-user myuser

# 5. Connect to Beeper: Direct Zero-Proxy Wi-Fi 7 (provisions Vault Slot 0/1, then Pixel talks directly to Beeper Desktop!)
BEEPER_TOKEN="<local_api_token>" python3 drivers/beeper/beeper_direct_setup.py --host <LAN_IP> --port 23373 --pin 1337
# Or use the optional USB-C / Wi-Fi 7 UDP/5110 proxy:
BEEPER_TOKEN="<local_api_token>" python3 drivers/beeper/beeper_usb_proxy.py --auto-beeper --pixel-ip <PIXEL_IP> --wifi-port 5110

# Return cleanly to Fastboot over USB-C (or hold Volume Down; hold Power 3 s for PSCI SYSTEM_OFF)
python3 drivers/usb/silo_ctl.py reboot-fb
```

---

## Security Notes
- No Wi-Fi credentials, API tokens, or device serial numbers are stored in this repository.
- Runtime Wi-Fi join credentials (`WF_CMD_JOIN_REQ`) are scrub-zeroized across EL2 buffers, stack, and DMA RAM immediately after `WLC_SET_WSEC_PMK` handoff.
- `S2MPU v9` DMA firewall cages untrusted PCIe/peripheral DMA masters and enforces `DENY ALL` lockdown on the modem by default.
