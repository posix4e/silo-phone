# SiloNet — Pure-Lean 4 Networking Stack (`SNT1` IPv4/ICMP/UDP/TCP) & Safe Tensor G4 PCIe Wi-Fi / 5G Modem Probe

Pure Lean 4 (zero Linux, zero `Nat`/`Int`/`String` runtime symbols, zero heap allocations, zero changes to `include/lean/lean.h`) bare-metal **IPv4 + RFC 1071 Internet Checksum + ICMP Echo (Ping) + UDP Echo + TCP probe** stack multiplexed over Silo EL2's live USB-C Bulk gadget (`18d1:5110`), paired with a **strictly read-only, non-destructive Tensor G4 PCIe Wi-Fi (`BCM4390`) & 5G Modem (`Exynos 5400`) power-domain/S2MPU probe**.

---

## 1. Verification Summary

- **Lean Compiler:** `lean -c` (`lean4-secret-handles`) → **0 errors, 0 warnings**.
- **AArch64 Cross-Compile:** `clang --target=aarch64-unknown-none-elf -ffreestanding -O2 -I include -DNDEBUG -Werror=implicit-function-declaration` → **0 errors, 0 warnings** (`SiloNet.o` = 110 KiB).
- **Freestanding Link & Symbol Audit (`ld64.lld -pie -nostdlib --gc-sections`):**
  - Linked all **20** exported `silo_net_*` functions into a 21 KiB standalone ARM64 ELF with **ONLY the 4 existing external callbacks** (`el2_hw_read32`, `el2_net_rx_read8`, `el2_net_tx_write8`, `el2_net_tx_read8`).
  - **0 `Nat` / `Int` / `String` symbols**, **0 `lean_alloc_ctor` / `lean_dec_ref` / heap calls** after `--gc-sections`, **0 changes to `include/lean/lean.h`**, **0 new C externs** for Track 2A.
- **Kernel-Checked `decide` Proofs (9 theorems in `SiloNet.lean`):**
  1. `rfc1071_ipv4_canonical_vector` — RFC 1071 canonical IPv4 header (`0xB861` compute & `0x0000` verify, single-bit corruption rejected).
  2. `icmp_echo_request_reply_roundtrip` — Full IPv4 + ICMP Echo Request → Echo Reply round-trip across Silo tunnel IPs (`10.51.10.1 <-> 10.51.10.2`), `0xFFFF` carry-wrap edge cases, and rejection of non-Echo-Request types.
  3. `udp_header_packing_and_rfc768_checksum` — Wire-byte order packing (`silo_net_build_udp_hdr`), RFC 768 IPv4 pseudo-header checksum verification, and RFC 768 `0x0000 -> 0xFFFF` zero-checksum substitution.
  4. `tcp_checksum_and_header_packing` — RFC 9293 TCP pseudo-header checksum & header word 0 wire packing (`SYN -> RST+ACK`).
  5. `crc16_ccitt_standard_vector` — CRC-16-CCITT `"123456789" == 0x29B1` and precomputed `SNT1` magic seed `0xEFE9`.
  6. `snt1_disjoint_and_header_roundtrip` — Proves `SNT1` magic `0x53 0x4E` is strictly disjoint from console commands (`'F'`, `'P'`, `'U'`, `'B'`, `'H'`) and Beeper `SBP1` (`0xBE 0x50`), plus header round-trip and length/magic rejection.
  7. `pcie_probe_strictly_safe_and_gated` — Proves every register touched by `silo_net_probe_pcie_pds` is 4-byte aligned, in `PMU_ALIVE` or always-on S2MPU v9, strictly disjoint from PCIe 0/1 ELBI/DBI/PHY space, and `silo_net_pcie_elbi_safe` blocks ELBI access whenever PHY isolation is active.
  8. `dns_query_and_reply_parse_verified` — Proves RFC 1035 DNS A-record query sizes (`65`/`67`/`68 B <= 512 B`), UDP checksum verification, `TYPE=A / CLASS=IN / RDLENGTH=4` extraction, and rejection of wrong TXID, `QR=0`, `NXDOMAIN`, and CNAME-only replies.
  9. `tcp_client_http_state_machine_and_checksums` — Proves active TCP `SYN` (`MSS=460` option `0x020401CC`, `dataOff=6`) & `FIN|ACK` checksums fold to `0x0000`, HTTP/1.0 GET lengths (`56`/`58`/`59 B`) fit in 1 `SNT1` frame, and shift-and-add HTTP status parser decodes `200`/`301`/`404` while rejecting malformed input.
- **Python Host Bridge, NAT Gateway & Live Wire Parity:**
  - `python3 drivers/net/host_net_bridge.py --self-test` → **10/10 PASS**.
  - Cross-tested **actual compiled Lean 4 `SiloNet.c`** (`libsilonet_host.dylib`) against `UserspaceNatGateway`:
    - Deterministic loopback PASSED across all 3 host tags (`example.com`, `api.ipify.org`, `cloudflare.com`) + compressed `0xC0xx` CNAME→A DNS replies.
    - **Live real-internet end-to-end test PASSED:** compiled Lean 4 `SiloNet.c` resolved `example.com` via `udp://1.1.1.1:53` (`104.20.23.154`), completed a real TCP 3-way handshake on port 80, sent `GET / HTTP/1.0`, parsed **`HTTP/1.1 200 OK`** (`status == 200`, 448 B), and tore down cleanly with `FIN+ACK`!

---

## 2. Verified AOSP Tensor G4 (`komodo` / `zumapro`) PCIe PMU Offsets & Safe MMIO Windows

Verified verbatim against AOSP `android-gs-caimito-6.1-android16`:
- `kernel/devices/google/zumapro/dts/zumapro.dtsi` (`pmu_system_controller@15460000`, size `0x10000`)
- `kernel/devices/google/zumapro/dts/zumapro-pm-domains.dtsi` (`pd_hsi0@15462A80`, `pd_hsi1@15462B00`; **no `pd_hsi2`** — HSI2 is always-on!)
- `kernel/devices/google/zumapro/dts/zumapro-pcie.dtsi` (`pcie_0@12100000`, `pcie_1@13120000`)
- `kernel/devices/google/zuma/dts/zuma-board-pcie.dtsi` & `zuma-s2mpu.dtsi`
- `kernel/google-modules/soc/gs/drivers/soc/google/cal-if/zuma/flexpmu_cal_local_zuma.h` & `flexpmu_cal_p2vmap_zuma.h`
- `kernel/google-modules/soc/gs/drivers/pci/controller/dwc/{pcie-exynos-rc.c,pcie-exynos-rc.h,pcie-exynos-common.h}`

### A. Strictly Safe Read-Only Probe Addresses (Used by `silo_net_probe_pcie_pds`)

All 8 reads sit inside **always-on `PMU_ALIVE` (`0x15460000`)** or **always-on S2MPU v9** blocks (`zuma-s2mpu.dtsi:89,96`), verified directly readable via 32-bit MMIO from Non-Secure EL2 (`DEFINE_PHY(0x15460000)` in `flexpmu_cal_p2vmap_zuma.h:61` and live silicon S2MPU boot log):

| Physical Address | Block / Register | Verified AOSP Source | Bit Semantics |
|---:|---|---|---|
| `0x15462A84` | `PMU_ALIVE + 0x2A84` (`HSI0_STATUS`) | `zumapro-pm-domains.dtsi:214`, `flexpmu_cal_local_zuma.h:2432` | `bit 0 = 1`: `pd_hsi0` (USB-C DWC3) powered ON |
| `0x15462B04` | `PMU_ALIVE + 0x2B04` (`HSI1_STATUS`) | `zumapro-pm-domains.dtsi:225`, `flexpmu_cal_local_zuma.h:2522` | `bit 0 = 1`: `pd_hsi1` (PCIe 0 Modem fabric) powered ON |
| `0x15463EC4` | `PMU_ALIVE + 0x3EC4` (`PCIE0_PHY_CTRL`) | `zumapro-pcie.dtsi:57`, `pcie-exynos-common.h:52-53` | `bit 0`: `0` = `PCIE_PHY_ISOLATION` (OFF/isolated), `1` = `PCIE_PHY_BYPASS` (active) |
| `0x15463EC8` | `PMU_ALIVE + 0x3EC8` (`PCIE1_PHY_CTRL`) | `zumapro-pcie.dtsi:125`, `pcie-exynos-common.h:52-53` | `bit 0`: `0` = `PCIE_PHY_ISOLATION` (OFF/isolated), `1` = `PCIE_PHY_BYPASS` (active) |
| `0x12090060` | `s2mpu_s0_hsi1` `REG_NS_VERSION` | `zuma-s2mpu.dtsi:89` (`always-on`) | `0x9000xxxx` confirms HSI1 S2MPU v9 online |
| `0x12090050` | `s2mpu_s0_hsi1` `PROT_EN_PER_VID_SET` | `kvm_s2mpu.h` | `0xFF` confirms Exynos 5400 5G Modem DMA-locked (`DENY ALL`) |
| `0x131F0060` | `s2mpu_s0_hsi2` `REG_NS_VERSION` | `zuma-s2mpu.dtsi:96` (`always-on`) | `0x9000xxxx` confirms HSI2 always-on fabric online (UFS + PCIe 1) |
| `0x131F0050` | `s2mpu_s0_hsi2` `PROT_EN_PER_VID_SET` | `kvm_s2mpu.h` | VID protection bitmap guarding UFS + BCM4390 Wi-Fi 7 |

### B. Powered-Off / Clock-Gated PCIe Controller Windows (DO NOT TOUCH at Boot!)

| Controller | Endpoint | ELBI / SOC / PCS / UDBG / PHY | DBI / Config Space | Control GPIOs | Safety Rule |
|---|---|---|---|---|---|
| `pcie_0` (`HSI1`) | **Samsung Exynos 5400 5G Modem** (`1` lane Gen3, `zuma-board-pcie-cp-s5400-a0.dtsi:22`) | `0x12100000..0x12171000` (`elbi@12100000`) | `0x12400000..0x12781000` (`cfg@40FFE000`) | `PERST = gph0-0` | **DO NOT READ** while `(0x15463EC4 & 1) == 0` or clocks gated (causes SError/NoC hang!). Keep locked behind `s2mpu_s0_hsi1` (`DENY ALL`). |
| `pcie_1` (`HSI2`) | **Broadcom BCM4390 Wi-Fi 7** (`1` lane Gen3, `zuma-board-pcie.dtsi:30-43`) | `0x13100000..0x13163000` (`elbi@13120000`) | `0x13400000..0x13781000` (`cfg@60FFE000`) | `PERST = gph3-0`, `WLAN_REG_ON = gph3-4` | **DO NOT READ** while `(0x15463EC8 & 1) == 0` or `CMU_HSI2` PCIe clocks are gated! Gate all future ELBI access via `silo_net_pcie_elbi_safe(probe, 1)`. |

---

## 3. `SNT1` (`0x53 0x4E`) USB-C Network Framing Spec

Cleanly multiplexed onto the existing High-Speed USB-C Bulk gadget (`18d1:5110`, `EP1 OUT 0x01`, `EP1 IN 0x81`):
- **Magic byte 0 = `0x53` (`'S'`)**, **Magic byte 1 = `0x4E` (`'N'`)**: strictly disjoint from ASCII single-byte commands `'F'` (`0x46`), `'P'` (`0x50`), `'U'` (`0x55`), `'B'` (`0x42`), `'H'` (`0x48`) and Beeper `SBP1` (`0xBE 0x50`).
- **Default Tunnel Subnet:** `10.51.10.0/24` — Mac Host = `10.51.10.1` (`0x0A330A01`), Pixel 9 Pro XL Silo EL2 = `10.51.10.2` (`0x0A330A02`).
- **MTU:** `504` bytes (`8 B SNT1 header + 504 B IPv4 packet = 512 B` = 1 USB 2.0 High-Speed Bulk MaxPacketSize, zero fragmentation).

```
Offset  Size  Field        Description
------  ----  -----------  --------------------------------------------------------------
0       1     magic0       0x53 ('S')
1       1     magic1       0x4E ('N')
2       1     frame_type   1=IPV4_PKT, 2=HELLO_REQ, 3=HELLO_ACK, 4=ERROR
3       1     seq          Sequence number 0..255 (echoed in reply)
4       2     payload_len  Payload length in bytes, uint16 LE (0..504)
6       2     crc16        CRC-16-CCITT (poly 0x1021, init 0xFFFF), uint16 LE,
                           computed over bytes[0..5] concatenated with payload[0..len-1]
8       N     payload      - type 1: raw IPv4 packet (ICMP Echo / UDP Echo / TCP probe)
                           - type 2: empty (0 bytes)
                           - type 3: 16 bytes: dev_ip(4B BE) | host_ip(4B BE) | pcie_probe(8B LE)
```

---

## 4. Drop-In Integration Guide for `@integrator`

### A. `build_pixel.sh` (3 lines)
```bash
# 1. Lean -> C:
"$LEAN_UNIFIED" -c build/SiloNet.c drivers/net/SiloNet.lean
# 2. C -> freestanding ARM64 .o:
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloNet.o build/SiloNet.c
# 3. Link: add build/SiloNet.o to the $LD command!
```

### B. `pixel_main.c` — Narrow `mmio_window_allowed()` Addition (4 exact read-only PMU regs)
`s2mpu_s0_hsi1` (`0x12090000..0x1209FFFC`) and `s2mpu_s0_hsi2` (`0x131F0000..0x131FFFFC`) are ALREADY allowed. Add only:
```c
    /* PMU_ALIVE read-only HSI0/HSI1 PD status & PCIe 0/1 PHY isolation status (SiloNet.lean) */
    if (addr == 0x15462A84ULL || addr == 0x15462B04ULL ||
        addr == 0x15463EC4ULL || addr == 0x15463EC8ULL) return 1;
```

### C. `pixel_main.c` — QEMU Pre-Flight Mocks (`el2_hw_read32` when `g_hw.is_qemu_virt`)
```c
        if (addr == 0x15462A84ULL) return 0x00000001u; /* HSI0_STATUS: ON */
        if (addr == 0x15462B04ULL) return 0x00000001u; /* HSI1_STATUS: ON */
        if (addr == 0x15463EC4ULL) return 0x00000000u; /* PCIE0 (Modem) PHY: ISOLATED */
        if (addr == 0x15463EC8ULL) return 0x00000000u; /* PCIE1 (Wi-Fi) PHY: ISOLATED */
```

### D. `pixel_main.c` — Extern Prototypes & 3 Tiny Buffer Callbacks (Zero Heap Allocation)
```c
/* Exported from drivers/net/SiloNet.lean */
extern uint32_t silo_net_crc16_byte(uint32_t crc, uint32_t byte);
extern uint32_t silo_net_ipv4_checksum(uint32_t w0, uint32_t w1, uint32_t w2, uint32_t w3, uint32_t w4);
extern uint32_t silo_net_udp_checksum(uint32_t srcIp, uint32_t dstIp, uint32_t srcPort,
                                      uint32_t dstPort, uint32_t udpLen, uint32_t payloadSum);
extern uint64_t silo_net_build_udp_hdr(uint32_t srcPort, uint32_t dstPort, uint32_t udpLen, uint32_t checksum);
extern uint32_t silo_net_tcp_checksum(uint32_t srcIp, uint32_t dstIp, uint32_t tcpLen,
                                      uint32_t w0, uint32_t w1, uint32_t w2, uint32_t w3,
                                      uint32_t w4, uint32_t payloadSum);
extern uint64_t silo_net_build_tcp_hdr_w0(uint32_t srcPort, uint32_t dstPort, uint32_t seqNum);
extern uint64_t silo_net_build_snt1_hdr(uint32_t frameType, uint32_t seq, uint32_t payloadLen, uint32_t crc16);
extern uint64_t silo_net_parse_snt1_hdr(uint64_t hdrWord);
extern uint64_t silo_net_probe_pcie_pds(void);
extern uint32_t silo_net_pcie_elbi_safe(uint64_t probeWord, uint32_t ch);
extern uint64_t silo_net_handle_icmp_ping(uint32_t ipOff, uint32_t ipLen);
extern uint64_t silo_net_handle_udp_echo(uint32_t ipOff, uint32_t ipLen);
extern uint64_t silo_net_handle_tcp_probe(uint32_t ipOff, uint32_t ipLen);
extern uint64_t silo_net_handle_snt1_frame(uint32_t frameLen);
/* Track 2A: Pure-Lean RFC 1035 DNS Client + Active TCP / HTTP/1.1 GET Client (0 new C externs!) */
extern uint32_t silo_net_http_req_len(uint32_t hostTag);
extern uint64_t silo_net_build_dns_query(uint32_t txId, uint32_t hostTag);
extern uint64_t silo_net_parse_dns_reply(uint32_t frameLen, uint32_t expectedTxId);
extern uint64_t silo_net_build_tcp_syn(uint32_t dstIp, uint32_t dstPort, uint32_t srcPort, uint32_t iss);
extern uint64_t silo_net_http_payload_span(uint32_t frameLen);
extern uint64_t silo_net_handle_tcp_rx(uint32_t frameLen, uint32_t expectedDstIp,
                                       uint32_t localPort, uint32_t expectedAck, uint32_t state);

/* Static 512-byte SNT1 RX/TX staging buffers */
static uint8_t  g_net_rx_buf[512];
static uint8_t  g_net_tx_buf[512];
static uint32_t g_net_rx_pos  = 0;
static uint32_t g_net_rx_need = 0;
static uint32_t g_net_rx_pkts = 0;
static uint32_t g_net_tx_pkts = 0;

uint32_t el2_net_rx_read8(uint32_t idx) {
    return (idx < 512u) ? (uint32_t)g_net_rx_buf[idx] : 0u;
}
uint32_t el2_net_tx_read8(uint32_t idx) {
    return (idx < 512u) ? (uint32_t)g_net_tx_buf[idx] : 0u;
}
lean_obj_res el2_net_tx_write8(uint32_t idx, uint32_t val) {
    if (idx < 512u) g_net_tx_buf[idx] = (uint8_t)(val & 0xFFu);
    return lean_box(0);
}

/* Feed one byte from EP1 OUT; returns 1 if consumed by SNT1 multiplexer, 0 otherwise. */
static int net_rx_feed_byte(uint8_t b) {
    if (g_net_rx_pos == 0u) {
        if (b != 0x53u) return 0; /* Not 'S' -> fall through to SBP1 / ASCII cmds */
        g_net_rx_buf[0] = b;
        g_net_rx_pos = 1u;
        g_net_rx_need = 8u;
        return 1;
    }
    if (g_net_rx_pos == 1u && b != 0x4Eu) {
        g_net_rx_pos = 0u;
        g_net_rx_need = 0u;
        return 0; /* Stray 'S' not followed by 'N' */
    }
    if (g_net_rx_pos < 512u) g_net_rx_buf[g_net_rx_pos++] = b;
    if (g_net_rx_pos == 6u) {
        uint32_t plen = (uint32_t)g_net_rx_buf[4] | ((uint32_t)g_net_rx_buf[5] << 8);
        if (plen > 504u) { g_net_rx_pos = 0u; g_net_rx_need = 0u; return 1; }
        g_net_rx_need = 8u + plen;
    }
    if (g_net_rx_pos >= g_net_rx_need) {
        uint64_t r = silo_net_handle_snt1_frame(g_net_rx_pos);
        g_net_rx_pos = 0u;
        g_net_rx_need = 0u;
        if (r >> 63) {
            uint32_t tx_len = (uint32_t)((r >> 32) & 0xFFFFULL);
            g_net_rx_pkts++;
            g_net_tx_pkts++;
            for (uint32_t i = 0; i < tx_len && i < 512u; i++) {
                usb_ring_push((char)g_net_tx_buf[i]);
            }
        }
    }
    return 1;
}
```

### E. `pixel_main.c` — USB EP1 OUT Dispatch & Boot Probe Snippet
1. In the USB `EP1 OUT` loop (right after `beeper_rx_feed_byte`):
   ```c
   if (beeper_rx_feed_byte((uint8_t)b, &ui_need_redraw)) continue;
   if (net_rx_feed_byte((uint8_t)b)) continue;
   ```
2. In the boot peripheral probes section (100% safe on both QEMU and live Pixel 9 Pro XL silicon!):
   ```c
   uint32_t net_csum = silo_net_ipv4_checksum(0x45000073u, 0x00004000u, 0x40110000u,
                                              0xC0A80001u, 0xC0A800C7u); /* 0xB861 */
   uint64_t net_udp  = silo_net_build_udp_hdr(5000u, 7u, 16u, 0xABCDu);
   uint64_t pcie_pd  = silo_net_probe_pcie_pds();
   con_puts("Net Stack (SNT1)   : RFC1071="); con_puthex(net_csum);
   con_puts(" UDP="); con_puthex(net_udp);
   con_puts(" PCIePD="); con_puthex(pcie_pd);
   con_puts(" WiFiELBI="); con_putdec(silo_net_pcie_elbi_safe(pcie_pd, 1u));
   con_puts(" ModemELBI="); con_putdec(silo_net_pcie_elbi_safe(pcie_pd, 0u));
   con_puts("\n");
   ```

### F. Track 2A Drop-In `pixel_main.c` Hooks — Live Real Internet Fetch (`'W'` / `FETCH WEB` Button)

Add these compact static client-state variables alongside `g_net_rx_buf`/`g_net_tx_buf` (zero heap allocation, feeds directly into Track 2C `SiloRadioUi.lean` Card 1!):

```c
/* Track 2A Active DNS + TCP/HTTP Client State */
static uint32_t g_net_fetch_stage   = 0; /* 0=IDLE, 1=WAIT_DNS, 2=SYN_SENT, 3=ESTABLISHED, 4=FIN_WAIT */
static uint32_t g_net_host_tag      = 0; /* 0=example.com, 1=api.ipify.org, 2=cloudflare.com */
static uint32_t g_net_dns_txid      = 0x5110u;
static uint32_t g_net_resolved_ip   = 0; /* Big-endian IPv4 (feeds SiloRadioUi netIp!) */
static uint32_t g_net_local_port    = 51100u;
static uint32_t g_net_local_iss     = 0x10203040u;
static uint32_t g_net_http_status   = 0; /* 200, 301, 404 (feeds SiloRadioUi httpStatus!) */
static char     g_net_http_preview[49];

static void net_tx_push_buf(uint32_t tx_len) {
    if (tx_len > 512u) tx_len = 512u;
    for (uint32_t i = 0; i < tx_len; i++) usb_ring_push((char)g_net_tx_buf[i]);
    g_net_tx_pkts++;
}

/* Triggered by USB ASCII command 'W' OR Track 2C SiloRadioUi button 0 ('FETCH WEB') */
static void net_start_web_fetch(uint32_t host_tag) {
    g_net_host_tag    = host_tag % 3u;
    g_net_dns_txid    = (g_net_dns_txid + 1u) & 0xFFFFu;
    g_net_local_port  = 51100u + (g_net_dns_txid & 0xFFu);
    g_net_local_iss  += 0x10001u;
    g_net_resolved_ip = 0;
    g_net_http_status = 0;
    g_net_http_preview[0] = '\0';
    uint32_t tx_len = (uint32_t)silo_net_build_dns_query(g_net_dns_txid, g_net_host_tag);
    if (tx_len >= 8u && tx_len <= 512u) {
        g_net_fetch_stage = 1u; /* WAIT_DNS */
        net_tx_push_buf(tx_len);
    }
}
```

Inside `net_rx_feed_byte()` right when `g_net_rx_pos >= g_net_rx_need` (BEFORE falling back to passive `silo_net_handle_snt1_frame(frame_len)`):
```c
    uint32_t flen = g_net_rx_pos;
    g_net_rx_pos = 0u;
    g_net_rx_need = 0u;

    /* 1. Active DNS Reply? */
    if (g_net_fetch_stage == 1u) {
        uint64_t dns = silo_net_parse_dns_reply(flen, g_net_dns_txid);
        if (dns >> 32) {
            g_net_resolved_ip = (uint32_t)(dns & 0xFFFFFFFFULL);
            g_net_rx_pkts++;
            uint32_t syn_len = (uint32_t)silo_net_build_tcp_syn(
                g_net_resolved_ip, 80u, g_net_local_port, g_net_local_iss);
            if (syn_len >= 8u && syn_len <= 512u) {
                g_net_fetch_stage = 2u; /* SYN_SENT */
                net_tx_push_buf(syn_len);
            }
            return 1;
        }
    }
    /* 2. Active TCP Client Reply (SYN_SENT=1, ESTABLISHED=2, FIN_WAIT=3)? */
    if (g_net_fetch_stage >= 2u && g_net_fetch_stage <= 4u) {
        uint32_t tcp_st = (g_net_fetch_stage - 1u) | (g_net_host_tag << 8);
        uint64_t tr = silo_net_handle_tcp_rx(flen, g_net_resolved_ip, g_net_local_port,
                                             g_net_local_iss + 1u, tcp_st);
        if (tr >> 63) {
            uint32_t next_st = (uint32_t)((tr >> 56) & 0xFULL);
            uint32_t hstat   = (uint32_t)((tr >> 44) & 0xFFFULL);
            uint32_t tx_len  = (uint32_t)((tr >> 32) & 0xFFFULL);
            g_net_rx_pkts++;
            if (hstat != 0u) {
                g_net_http_status = hstat;
                uint64_t span = silo_net_http_payload_span(flen);
                uint32_t poff = (uint32_t)(span & 0xFFFFFFFFULL);
                uint32_t plen = (uint32_t)(span >> 32);
                uint32_t n = (plen < 48u) ? plen : 48u;
                for (uint32_t i = 0; i < n && (poff + i) < 512u; i++) {
                    uint8_t c = g_net_rx_buf[poff + i];
                    g_net_http_preview[i] = (c >= 0x20u && c <= 0x7Eu) ? (char)c : ' ';
                }
                g_net_http_preview[n] = '\0';
            }
            if (tx_len >= 8u && tx_len <= 512u) net_tx_push_buf(tx_len);
            g_net_fetch_stage = (next_st >= 4u) ? 0u : (next_st + 1u);
            return 1;
        }
    }
    /* 3. Passive SNT1 server (HELLO_REQ, ICMP Ping, UDP Echo, TCP Probe) */
    uint64_t r = silo_net_handle_snt1_frame(flen);
    if (r >> 63) {
        uint32_t tx_len = (uint32_t)((r >> 32) & 0xFFFFULL);
        g_net_rx_pkts++;
        net_tx_push_buf(tx_len);
    }
```

And in the USB `EP1 OUT` ASCII command dispatch (`pixel_main.c`):
```c
    } else if (b == 'W') {
        net_start_web_fetch(0u); /* Trigger live Pure-Lean DNS + TCP + HTTP GET example.com! */
    }
```

### G. Live Mac Commands (Once Integrated & Booted on Pixel 9 Pro XL)
```bash
# Offline unit tests (10/10, no Pixel attached):
python3 drivers/net/host_net_bridge.py --self-test

# Live SNT1 handshake + real Pixel 9 Pro XL PCIe Wi-Fi / 5G Modem PD telemetry:
python3 drivers/net/host_net_bridge.py --probe

# Real pure-Lean IPv4 ICMP Echo (Ping) over USB-C 18d1:5110:
python3 drivers/net/host_net_bridge.py --ping --count 4 --payload "SILO-EL2-PIXEL9"

# Real pure-Lean IPv4 UDP Echo (verifies RFC 768 checksum + port swap + payload):
python3 drivers/net/host_net_bridge.py --udp-echo --dport 7 --message "Hello Pure-Lean Silo!"

# Real pure-Lean IPv4 TCP SYN -> RST+ACK probe:
python3 drivers/net/host_net_bridge.py --tcp-probe --dport 443

# Track 2A: One-shot real internet fetch test (sends 'W', proxies DNS + TCP/HTTP to real example.com!):
python3 drivers/net/host_net_bridge.py --fetch-test

# Track 2A: Continuous zero-sudo userspace NAT gateway (lets Pixel UI 'FETCH WEB' browse live internet!):
python3 drivers/net/host_net_bridge.py --gateway --dns-upstream 1.1.1.1
```

---

## 5. Roadmap to Full Untethered Wi-Fi 7 / 5G IP & Pure-Lean TLS 1.3

1. **Phase 1 (Complete Today — Live over USB-C `18d1:5110`):**
   - Pure-Lean IPv4 / RFC 1071 / ICMP Echo / UDP Echo / TCP header+checksum over `SNT1` USB-C tunnel (`10.51.10.2 <-> 10.51.10.1`), plus macOS `host_net_bridge.py` (which can be extended with a macOS `utun` fd to route real internet DNS/UDP/TCP straight into Silo EL2!).
   - Safe non-destructive `PMU_ALIVE` + S2MPU v9 probe confirming `BCM4390` Wi-Fi (`pcie_1`) & `Exynos 5400` 5G Modem (`pcie_0`) hardware states without risking SErrors.
2. **Phase 2 (Pure-Lean TCP State Machine + DNS + TLS 1.3 with `@[secret]` / `@*`):**
   - Extend `SiloNet.lean`'s TCP header/checksum layer with a bounded static-TCB (4 sockets) TCP state machine (`SYN_SENT -> ESTABLISHED -> FIN_WAIT`) + UDP DNS client (`port 53`).
   - Pair with `lean4-secret-handles` (`@[secret]` X25519 / ChaCha20-Poly1305 / HKDF + `@*` linear session keys) for zero-allocation TLS 1.3 directly to Matrix/Beeper servers over the `utun` bridge first, then over radio links with zero API changes!
3. **Phase 3 (Untethered Cellular — External Quectel RM520N-GL over USB-C xHCI OR Internal Exynos 5400):**
   - Fastest zero-blob untethered cellular path: pair `SiloNet.lean` IPv4 frames directly with `drivers/xhci/SiloXhci.lean` + external USB-C Quectel RM520N-GL (`MBIM`/`QMI` raw IP framing), keeping internal Exynos 5400 permanently DMA-locked behind `s2mpu_s0_hsi1`!
4. **Phase 4 (Untethered Internal Wi-Fi 7 — Broadcom `BCM4390` on `pcie_1@0x13120000`):**
   - Carve out Silo's 16 MiB EL2 arena in `s2mpu_s0_hsi2@0x131F0000` via `SiloS2mpu.silo_s2mpu_apply_carveout()` FIRST (keeping UFS + Wi-Fi DMA ring strictly outside EL2 private RAM!).
   - Power `BCM4390` rails via `SiloAcpm`, assert `WLAN_REG_ON` (`gph3-4`), ungate `CMU_HSI2` PCIe 1 clocks, release `PMU_ALIVE + 0x3EC8` (`PCIE_PHY_BYPASS = 1`), deassert `PERST` (`gph3-0`), train Gen1/Gen3 PCIe link in `pcie_1` ELBI/DBI (`0x13120000` / `0x13400000`), load `bcmdhd` firmware blob from UFS (`vendor_a` via `SiloUfsRead`), and bind Broadcom `msgbuf` TX/RX Ethernet rings straight into `SiloNet.lean`!
