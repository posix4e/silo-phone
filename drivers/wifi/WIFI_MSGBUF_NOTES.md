# SiloWifiMsgBuf — Pure-Lean Broadcom `PCIE_SHARED_VERSION_7` Host DMA Rings, MsgBuf IPC, 802.11 EScan & On-Chip WPA2-PSK Join + `SWF1` USB-C CLI

Pure Lean 4 (zero Linux, zero `Nat`/`Int`/`String` runtime symbols, zero heap allocations, zero changes to `include/lean/lean.h`, **zero new C externs**, **zero hardcoded SSIDs or passphrases**) Broadcom `BCM4390` (`14E4:4438`) `PCIE_SHARED_VERSION_7` Host DMA ring allocator, IOCTL/EScan/WPA2-PSK builder & parser, IEEE 802.11 `wl_bss_info_t` / Beacon IE parser, and `SWF1` (`0x57 0x46`, `"WF"`) USB-C Wi-Fi binary multiplexer + macOS `wifi_ctl.py` CLI.

Verified verbatim against AOSP `android-gs-caimito-6.1-android16` `google-modules/wlan/bcmdhd/bcm4390`:
- `include/bcmpcie.h`: `pciedev_shared_t` (`lines 367-435`), `ring_info_t` (`lines 311-345`, `0x4C` B), `ring_mem_t` (`lines 296-303`, `0x10` B), `PCIE_SHARED_VERSION_5..10`, `PCIE_SHARED_TRAP`, `PCIE_SHARED_DMA_INDEX`, `PCIE_SHARED_2BYTE_INDICES`, `PCIE_SHARED_HOSTRDY_SUPPORT`, `PCIE_SHARED_DAR`.
- `include/bcmmsgbuf.h`: `H2DRING_CTRL_SUB_ITEMSIZE=40`, `H2DRING_RXPOST_ITEMSIZE=32`, `D2HRING_CTRL_CMPLT_ITEMSIZE=24`, `D2HRING_TXCMPLT_ITEMSIZE=24 (pre-rev7: 16)`, `D2HRING_RXCMPLT_ITEMSIZE=40 (pre-rev7: 32)`, `ioctl_req_msg_t` (`0x09`), `ioctl_resp_evt_buf_post_msg_t` (`0x0B`/`0x0D`), `ioctl_comp_resp_msg_t` (`0x0C`), `wlevent_req_msg_t` (`0x0E`).
- `include/wlioctl_defs.h` & `include/wlioctl.h`: `WLC_UP (2)`, `WLC_SET_INFRA (20)`, `WLC_SET_AUTH (22)`, `WLC_SET_SSID (26)`, `WLC_SCAN (50)`, `WLC_SET_WSEC (134)`, `WLC_SET_WPA_AUTH (165)`, `WLC_GET_VAR (262)`, `WLC_SET_VAR (263)`, `WLC_SET_WSEC_PMK (268)`, `AES_ENABLED (0x04)`, `WPA2_AUTH_PSK (0x80)`, `WSEC_PASSPHRASE (1)`, `wl_escan_params_v1_t` (`72 B`), `wlc_ssid_t` (`36 B`), `wsec_pmk_t` (`262 B`, 4B-aligned `264 B`), and `wl_bss_info_t` (v109/v110).

---

## 1. Verification Summary

- **Lean Compiler:** `lean -c` (`lean4-secret-handles`) → **0 errors, 0 warnings**.
- **AArch64 Cross-Compile & Freestanding Link (`ld64.lld -pie -nostdlib --gc-sections`):**
  - Linked all **20** exported `silo_wifi_*` functions into a **13 KiB** standalone ARM64 ELF using **ONLY the 3 existing `SiloNet` 512 B buffer callbacks** (`el2_net_rx_read8`, `el2_net_tx_read8`, `el2_net_tx_write8`).
  - **0 `Nat`/`Int`/`String` symbols**, **0 `lean_*` runtime symbols in linked ELF**, **0 `lean.h` changes**, **0 new C externs**.
- **Kernel-Checked `decide` Proofs (7 theorem suites in `SiloWifiMsgBuf.lean`):**
  1. `swf1_crc16_disjoint_and_roundtrip` — CRC-16-CCITT `"123456789" == 0x29B1`, `"WF" == 0xA225`, magic disjointness, `WF_CMD_* (1..6)` round-trip & malformed length rejection.
  2. `pcie_shared_v7_header_decode_verified` — `PCIE_SHARED_VERSION_7` (`v5..10`) capability decode, alignment & `TRAP`/`ASSERT` rejection.
  3. `broadcom_ioctl_req_32b_layout_exact` — Exact 32-byte core `MSG_TYPE_IOCTLPTR_REQ (0x09)` word packing (`WLC_GET_VAR`, `WLC_SCAN`).
  4. `escan_bss_offsets_and_packing_exact` — `wl_bss_info_t` offset invariants & packed EScan return word decode.
  5. `pcie_shared_and_ring_info_offsets_verified` — Exact AOSP `pciedev_shared_t`, `ring_info_t` (`0x4C`), and `ring_mem_t` (`0x10`) offsets & word packing.
  6. `dma_cage_ring_layout_non_overlapping_and_contained` — All 14 Host DMA regions (`0..13`) strictly aligned, non-overlapping, and contained inside the 2 MiB `S2MPU_HSI2` cage `[0x90200000, 0x90400000)` (`end = 0x90232000`).
  7. `wlc_getvar_escan_and_wpa2_payload_encoding_exact` — Exact `WLC_*` command IDs, `varTag 0..8` payload sizes, `wsec_pmk_t` (`264 B`) / `wlc_ssid_t` (`36 B`) / `escan` (`78 B`) bounds (`<= 512 B`), and `ioctl_resp_evt_buf_post_msg_t` packing.
- **Host CLI & Compiled Lean Wire Parity:**
  - `python3 drivers/wifi/wifi_ctl.py --self-test` → **9/9 PASS**.
  - Cross-tested **actual compiled Lean 4 `SiloWifiMsgBuf.c`** (`libwifimsgbuf.dylib`) against `wifi_ctl.py`: **100% bit-for-bit parity** on all 5 `ring_mem_t` descriptors, all 14 DMA cage bases, `ring_info_t` parsing, `WLC_GET_VAR "ver"` / `"cur_etheraddr"` / `"escan"` / `WLC_UP` / `sup_wpa` / WPA2 IOCTLs, dynamic `WLC_SET_WSEC_PMK` + `silo_wifi_zeroize_tx_range`, `WLC_SET_SSID`, `ioctl_comp_resp_msg_t`, `WF_CMD_SCAN_REQ`, and `WF_CMD_JOIN_REQ`.

---

## 2. Verified AOSP `BCM4390` Struct Offsets & 2 MiB `S2MPU_HSI2` Host DMA Cage Map

### A. `pciedev_shared_t` (`TCM[shared_addr]`, `bcmpcie.h:367`)
| Offset | Field | Notes |
|---|---|---|
| `+0x00` | `flags` (`u32`) | `[7:0]` = version (`7` on BCM4390); bit 10 = `TRAP`; bit 16 = `DMA_INDEX`; bit 20 = `2BYTE_INDICES`; bit 28 = `HOSTRDY` |
| `+0x04` | `trap_addr` (`u32`) | Non-zero if ARMCA7 trapped |
| `+0x08` | `assert_exp_addr` (`u32`) | Assert expression TCM pointer |
| `+0x14` | `console_addr` (`u32`) | `hnd_cons_t` ring buffer in TCM (live firmware console!) |
| `+0x18` | `msgtrace_addr` (`u32`) | Msgtrace header TCM pointer |
| `+0x1C` | `fwid` (`u32`) | Firmware build ID |
| `+0x28` | `h2d_mb_data_ptr` (`u32`) | H2D mailbox word in TCM |
| `+0x2C` | `d2h_mb_data_ptr` (`u32`) | D2H mailbox word in TCM |
| `+0x30` | `rings_info_ptr` (`u32`) | TCM pointer to `ring_info_t` |
| `+0x34` | `host_dma_scratch_buffer_len` (`u32`) | Host writes `4096` |
| `+0x38` | `host_dma_scratch_buffer` (`sh_addr_t`) | Host writes `0x90206000` (lo/hi u32) |
| `+0x50` | `flags2` (`u32`) | Extended firmware capability flags |
| `+0x54` | `host_cap` (`u32`) | Host capability flags |

### B. `ring_info_t` (`TCM[rings_info_ptr]`, `bcmpcie.h:311`, `0x4C` B)
| Offset | Field | Host Init Action |
|---|---|---|
| `+0x00` | `ringmem_ptr` (`u32`) | Read from TCM: base of `ring_mem_t[5]` (`5 * 16 B`) |
| `+0x04..+0x10` | `h2d_w/r_idx_ptr`, `d2h_w/r_idx_ptr` | Read from TCM (2-byte or 4-byte indices when `!DMA_INDEX`) |
| `+0x14` | `h2d_w_idx_hostaddr` (`u64`) | Write `silo_wifi_msgbuf_ring_base(0x90200000, 5)` = `0x90205000` |
| `+0x1C` | `h2d_r_idx_hostaddr` (`u64`) | Write `silo_wifi_msgbuf_ring_base(0x90200000, 6)` = `0x90205400` |
| `+0x24` | `d2h_w_idx_hostaddr` (`u64`) | Write `silo_wifi_msgbuf_ring_base(0x90200000, 7)` = `0x90205800` |
| `+0x2C` | `d2h_r_idx_hostaddr` (`u64`) | Write `silo_wifi_msgbuf_ring_base(0x90200000, 8)` = `0x90205C00` |
| `+0x34` | `max_tx_flowrings` (`u16`) | Read from TCM (`max_subrings`) |

### C. Host DMA Cage `[0x90200000, 0x90400000)` (`silo_wifi_msgbuf_ring_base`)
| `ringId` | Region | Phys Addr | Size | Purpose |
|---:|---|---:|---:|---|
| `0` | `H2D_CTRL_SUBMIT` | `0x90200000` | 4 KiB | 64 × 40 B (rev7) / 32 B (pre-rev7) H2D control descriptors |
| `1` | `H2D_RXPOST` | `0x90201000` | 4 KiB | 64 × 32 B H2D RX buffer posts |
| `2` | `D2H_CTRL_COMPLETE` | `0x90202000` | 4 KiB | 64 × 24 B D2H IOCTL completions & WL events |
| `3` | `D2H_TX_COMPLETE` | `0x90203000` | 4 KiB | 64 × 24 B (rev7) / 16 B (pre-rev7) D2H TX status |
| `4` | `D2H_RX_COMPLETE` | `0x90204000` | 4 KiB | 64 × 40 B (rev7) / 32 B (pre-rev7) D2H RX completions |
| `5..8` | `h2d/d2h w/r_idx` | `0x90205000..0x90205FFF` | 4 × 1 KiB | Host DMA ring index arrays (`DMA_INDEX`) |
| `9` | `DMA_SCRATCH_BUF` | `0x90206000` | 4 KiB | `host_dma_scratch_buffer` |
| `10` | `IOCTL_REQ_BUF` | `0x90207000` | 4 KiB | IOCTL request payload buffer (zeroize after `WLC_SET_WSEC_PMK`!) |
| `11` | `IOCTL_RESP_BUF` | `0x90208000` | 8 KiB | `MSG_TYPE_IOCTLRESP_BUF_POST (0x0B)` response buffer |
| `12` | `EVENT_BUF_POOL` | `0x9020A000` | 32 KiB | 16 × 2 KiB `MSG_TYPE_EVENT_BUF_POST (0x0D)` buffers (`WLC_E_ESCAN_RESULT`) |
| `13` | `RX_DATA_BUF_POOL` | `0x90212000` | 128 KiB | 64 × 2 KiB RX data packet buffers (`end = 0x90232000 < 0x90400000`) |

---

## 3. `SWF1` (`0x57 0x46`, `"WF"`) Wire Specification

8-byte little-endian header (max 512 B = 1 HS USB Bulk packet):
- `[0]=0x57 'W'`, `[1]=0x46 'F'`, `[2]=cmd_type`, `[3]=seq`, `[4..5]=payload_len LE`, `[6..7]=crc16 LE`

| Req `cmd_type` | Payload | Reply `cmd_type` | Reply Payload |
|---|---|---|---|
| `1` `WF_INFO_REQ` | 0 B | `0x81` `WF_ACK_INFO` | 40 B (`pcie8\|bar8\|chipId4\|caps4\|erom8\|s2mpu8`) |
| `2` `WF_BAR0_RD` | 8 B (`winAddr4\|regOff4`) | `0x82` `WF_ACK_BAR0_RD` | 12 B (`winAddr4\|regOff4\|val4`) |
| `3` `WF_TCM_WRITE` | `8 + 1..480 B` | `0x83` `WF_ACK_TCM_WRITE` | 8 B (`tcmOff4\|statusAndWritten4`) |
| `4` `WF_ARM_BOOT` | 8 B (`resetVec4\|nvramOff4`) | `0x84` `WF_ACK_ARM_BOOT` | 8 B (`status4\|sharedPtr4`) |
| `5` `WF_CMD_SCAN_REQ` | 0 B | `0x85` `WF_ACK_SCAN` | `4..496 B`: `status u8\|count u8\|flags u16\|{ssidLen,ch,rssiI8,rsn,bssid[6],ssid}[]` |
| `6` `WF_CMD_JOIN_REQ` | `2 + ssidLen + pskLen B` (`1..32`, `0\|8..64`) | `0x86` `WF_ACK_JOIN` | 8 B (`stepMask\|(status<<16)`, `linkState\|(fwErr<<16)`) |

---

## 4. Drop-In Integration Guide for `@integrator` (`pixel_main.c`)

### A. All 20 Exported Prototypes (0 New C Externs Required!)
```c
/* Existing 10 exports (preserved verbatim) */
extern uint64_t silo_wifi_parse_shared_hdr(uint32_t flags, uint32_t trapAddr, uint32_t ringInfoAddr);
extern uint64_t silo_wifi_build_ioctl_req(uint32_t cmd, uint32_t reqId, uint32_t transId,
                                          uint32_t bufLen, uint32_t dmaAddrLo, uint32_t dmaAddrHi);
extern uint64_t silo_wifi_parse_escan_bss(uint32_t rxOff, uint32_t rxLen);
extern uint64_t silo_wifi_swf1_build_hdr(uint32_t cmdType, uint32_t seq, uint32_t payloadLen, uint32_t crc16);
extern uint64_t silo_wifi_swf1_parse_hdr(uint64_t hdrWord);
extern uint64_t silo_wifi_swf1_validate_rx(uint32_t frameLen);
extern uint32_t silo_wifi_swf1_rx_arg0(uint32_t frameLen);
extern uint32_t silo_wifi_swf1_rx_arg1(uint32_t frameLen);
extern uint64_t silo_wifi_swf1_build_info_ack(uint32_t seq, uint64_t pcieWord, uint64_t barWord,
                                              uint64_t eromWord, uint64_t s2mpuWord,
                                              uint32_t chipId, uint32_t caps);
extern uint64_t silo_wifi_swf1_build_ack12(uint32_t ackType, uint32_t seq,
                                           uint32_t w0, uint32_t w1, uint32_t w2);

/* New Track WF-C + WPA2-PSK Addendum exports (10) */
extern uint64_t silo_wifi_msgbuf_ring_base(uint64_t dmaBase, uint32_t ringId);
extern uint64_t silo_wifi_msgbuf_build_ring_mem(uint64_t dmaBase, uint32_t ringId, uint32_t rev7);
extern uint64_t silo_wifi_parse_ring_info(uint32_t ringInfoLen);
extern uint64_t silo_wifi_build_ioctl_getvar(uint32_t varTag, uint32_t reqId, uint32_t transId,
                                             uint64_t ioctlBufPhys);
extern uint64_t silo_wifi_build_ioctl_resp_post(uint32_t msgType, uint32_t reqId, uint32_t bufLen,
                                                uint64_t bufPhys);
extern uint64_t silo_wifi_parse_ioctl_resp(uint32_t respLen);
extern uint64_t silo_wifi_build_wsec_pmk(uint32_t pskRxOff, uint32_t pskLen, uint32_t reqId,
                                         uint32_t transId, uint64_t ioctlBufPhys);
extern uint64_t silo_wifi_build_set_ssid(uint32_t ssidRxOff, uint32_t ssidLen, uint32_t reqId,
                                         uint32_t transId, uint64_t ioctlBufPhys);
extern uint64_t silo_wifi_zeroize_tx_range(uint32_t startOff, uint32_t len);
extern uint64_t silo_wifi_swf1_parse_join_req(uint32_t frameLen);
```

### B. Host Ring Init + `WLC_GET_VAR "ver"` / `"cur_etheraddr"` + On-Chip WPA2-PSK Join Flow
1. **Zero the 200 KiB DMA window** (`0x90200000..0x90232000`, inside the armed `S2MPU_HSI2` 2 MiB cage) and cache-clean (`dc civac`).
2. **Read `pciedev_shared_t`** at `TCM[shared_addr]` (`flags=+0x00`, `trap_addr=+0x04`, `rings_info_ptr=+0x30`) and validate with `silo_wifi_parse_shared_hdr(flags, trap_addr, rings_info_ptr)`.
3. **Read `ring_info_t`** (`76 B` at `TCM[rings_info_ptr]`) into `g_net_rx_buf[0..75]` and parse via `silo_wifi_parse_ring_info(76)` → extracts `ringmem_ptr` and `max_tx_flowrings`.
4. **Write host DMA pointers to TCM**:
   - Write `host_dma_scratch_buffer_len = 4096` (`+0x34`) and `host_dma_scratch_buffer = silo_wifi_msgbuf_ring_base(0x90200000, 9)` (`+0x38`).
   - Write `h2d_w/r_idx_hostaddr` & `d2h_w/r_idx_hostaddr` (`+0x14..+0x33` in `ring_info_t`) using `ringId = 5..8`.
   - For `r = 0..4`: call `silo_wifi_msgbuf_build_ring_mem(0x90200000, r, 1)` and write the 4 × `u32` from `g_net_tx_buf[0..15]` to `TCM[ringmem_ptr + r * 16]`.
   - Ring `HOSTRDY` / H2D doorbell (`silo_wifi_bcm_ring_h2d_doorbell(pcie2_base, 1)`).
5. **Post IOCTL response & event buffers** on Ring 0 (`H2D_CTRL_SUBMIT`):
   - Call `silo_wifi_build_ioctl_resp_post(0x0B, reqId, 8192, silo_wifi_msgbuf_ring_base(0x90200000, 11))` and copy `g_net_tx_buf[0..39]` into Ring 0 slot; repeat with `0x0D` (`EVENT_BUF_POOL` `0x9020A000 + i*2048`).
6. **Send `WLC_GET_VAR "ver"` (`varTag=0`), `"cur_etheraddr"` (`varTag=1`), `WLC_UP` (`varTag=3`), `escan` (`varTag=2`)**:
   - Call `silo_wifi_build_ioctl_getvar(varTag, reqId, transId, ioctlReqPhys)`.
   - Copy payload `g_net_tx_buf[40 .. 40+payLen-1]` to `ioctlReqPhys` (`0x90207000`), copy 40-byte descriptor `g_net_tx_buf[0..39]` to Ring 0 slot, bump `h2d_w_idx[0]`, ring H2D doorbell, poll `D2H_CTRL_COMPLETE` (`0x90202000`), and parse the 24-byte completion via `silo_wifi_parse_ioctl_resp(24)`!
7. **Live WPA2-PSK Join (`SWF1 cmd == 6` `WF_CMD_JOIN_REQ`) — Zero Credential Retention**:
   - Parse dynamic `(ssidOff, ssidLen, pskOff, pskLen)` from `g_net_rx_buf` via `silo_wifi_swf1_parse_join_req(flen)`.
   - Run IOCTL sequence: `varTag=4 (sup_wpa=1)` → `5 (WLC_SET_INFRA=1)` → `6 (WLC_SET_AUTH=0)` → `7 (WLC_SET_WSEC=4 AES)` → `8 (WLC_SET_WPA_AUTH=0x80 WPA2_PSK)`.
   - Call `silo_wifi_build_wsec_pmk(pskOff, pskLen, reqId, transId, ioctlReqPhys)`, submit `WLC_SET_WSEC_PMK (268)`, then **immediately zeroize** `g_net_tx_buf[40..303]` via `silo_wifi_zeroize_tx_range(40, 264)`, zeroize `g_net_rx_buf[pskOff..pskOff+pskLen-1]`, and zeroize `ioctlReqPhys` (`0x90207000`, 264 B) with `dc civac`!
   - Call `silo_wifi_build_set_ssid(ssidOff, ssidLen, reqId, transId, ioctlReqPhys)` and submit `WLC_SET_SSID (26)` to trigger BCM4390's on-chip WPA2 4-way handshake!
   - Reply with `silo_wifi_swf1_build_ack12(0x86, seq, stepMask | (status << 16), linkState | (fwErr << 16), 0)`.

---

## 5. Mac CLI Usage (`drivers/wifi/wifi_ctl.py`)

```bash
# Offline unit tests (9/9, no Pixel attached):
python3 drivers/wifi/wifi_ctl.py --self-test

# Power up BCM4390 PCIe1 + inspect BAR0/BAR2/ChipCommon/EROM/S2MPU live over USB-C:
python3 drivers/wifi/wifi_ctl.py --info --powerup

# Stream factory BCM4390 firmware from UFS ext4 -> BAR2 TCM & monitor ARMCA7 boot + WLC ver/MAC:
python3 drivers/wifi/wifi_ctl.py --boot-ufs

# Trigger live BCM4390 802.11 escan & print discovered AP table (SSID/BSSID/Ch/RSSI/Security):
python3 drivers/wifi/wifi_ctl.py --scan

# Join a live WPA2-PSK Wi-Fi network dynamically (credentials passed over SWF1, zeroized in EL2):
python3 drivers/wifi/wifi_ctl.py --join "MyNetwork" --psk "MyPassphrase"
```
