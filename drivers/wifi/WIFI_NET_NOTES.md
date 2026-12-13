# SiloWifiNet — Pure-Lean 802.3 Ethernet II, ARP, RFC 2131 DHCP, ICMP, RFC 1035 DNS & Active TCP/HTTP/1.0 Client Over Untethered Wi-Fi 7

Pure Lean 4 (zero Linux, zero `Nat`/`Int`/`String` runtime symbols, zero heap allocations, zero changes to `include/lean/lean.h`, **zero new C externs**) complete Layer-2/Layer-3/Layer-4/Layer-7 networking stack for untethered Wi-Fi 7 (`BCM4390` IPC v9 MsgBuf data plane) on Google Pixel 9 Pro XL (`komodo`):
- **802.3 Ethernet II + ARP (`0x0806`)** — broadcast ARP Request, unicast ARP Reply, and incoming ARP Request auto-reply staging.
- **RFC 2131 DHCP Client (`UDP 68 -> 67`)** — 342-byte `DHCPDISCOVER` & `DHCPREQUEST` (valid RFC 1071 IPv4 + RFC 768 UDP checksums, `BROADCAST=0x8000`, Client-ID `61`, PRL `1,3,6`), plus `DHCPOFFER`/`DHCPACK` parser & TLV IP extractor (`Subnet=1`, `Router=3`, `DNS=6`, `ServerID=54`).
- **Over-the-Air ICMP Echo Ping (`id=0x5110`, `"SILO-WIFI7"`)** — 52-byte Echo Request builder & checksum-verified Echo Reply parser (live-verified `4–5 ms` RTT to `1.1.1.1` over untethered Wi-Fi 7!).
- **Untethered RFC 1035 DNS Client (`UDP 53051 -> 53`, Track W8)** — builds complete `71 B` (`hostTag=0` `"example.com"`) / `73 B` (`hostTag=1` `"api.ipify.org"`) 802.3+IPv4+UDP+DNS A queries with valid IPv4 & UDP checksums, and parses DNS replies including `0xC0xx` compressed pointers and `CNAME -> A` chains!
- **Untethered Active TCP + HTTP/1.0 GET Client (Track W8)** — builds `54 B` `SYN` frames and drives the full `SYN_SENT (1) -> SYN|ACK -> PSH|ACK HTTP/1.0 GET / (110 B / 112 B) -> ESTABLISHED (2) -> HTTP/1.x NNN (e.g. 200) -> FIN|ACK (54 B) -> FIN_WAIT (3) -> CLOSED (4)` state machine directly over 802.3 Wi-Fi 7 frames, safely tolerating `>512 B` HTTP responses inside a `512 B` staging buffer!
- **Multi-Segment TCP Stream Helpers (Track B-DIRECT-B)** — `silo_wifinet_build_tcp_ack` (`54 B` `ACK` / `FIN|ACK`) & `silo_wifinet_parse_tcp_seg` (validates up to `1518 B` MSS segments even from a `64..512 B` header staging slice!) for multi-kilobyte direct Wi-Fi 7 HTTP/JSON responses (e.g. Zero-Proxy Beeper Desktop `GET /v1/chats?limit=4`).
- **In-Place 802.3 IPv4 Wrapper (`silo_wifinet_eth_wrap_ipv4`)** — wraps any `tx_buf[0..ipLen-1]` IPv4 packet in a 14-byte Ethernet II header.

---

## 1. Verification Summary

- **Lean Compiler:** `lean4-secret-handles` `-c` → **0 errors, 0 warnings**, all **6 kernel-checked `decide` proof bundles** pass:
  1. `eth_arp_offsets_and_roundtrip_verified`
  2. `rfc1071_ipv4_icmp_checksum_verified`
  3. `dhcp_bootp_offsets_tlv_and_udp_csum_verified`
  4. `icmp_ping_and_eth_wrap_invariants_verified`
  5. `dns_tcp_http_wifi7_framing_and_checksums_verified` (`71 B`/`73 B` DNS, `54 B` TCP SYN RFC 793 checksum `verify == 0`, `110 B`/`112 B` HTTP/1.0 GET, branchless ASCII status parser `200`/`301`/`404`, non-overlapping `packTcpRxResult`).
  6. `tcp_multi_seg_ack_and_parse_verified` (`54 B` `ACK`/`FIN|ACK` RFC 793 checksums `verify == 0`, `1440 B` MSS `packTcpSegResult` layout).
- **AArch64 Cross-Compile & Freestanding Link (`ld64.lld -pie -nostdlib --gc-sections`):**
  - Linked all **15** exported `silo_wifinet_*` functions into a **19 KiB** standalone ARM64 ELF using **ONLY the 3 existing buffer callbacks** (`el2_net_rx_read8`, `el2_net_tx_read8`, `el2_net_tx_write8`).
  - **0 forbidden symbols** (`Nat`/`Int`/`String`/`Array`/`alloc_object`/`lean_uint64_mul`/`lean_uint32_once`) in `.o`; **0 `lean_*` runtime symbols** in linked ELF; **0 `lean.h` changes**; **0 new C externs**.
- **Compiled Lean `.dylib` End-to-End Smoke Test:** **PASS** (all prior DNS/TCP/HTTP tests + `build_tcp_ack` `ACK`/`FIN|ACK` checksums `== 0`, `<512 B` L4 tamper/port rejection, and `1494 B` MSS `1440 B` payload parsed cleanly from a `64 B` header slice).
- **`drivers/beeper/beeper_direct_setup.py --self-test`:** **3/3 PASS** (IPv4 `host:port` validation, `SVL1` unlock + Slot 0 `beeper_token` / Slot 1 `beeper_host` framing & CRC rejection, direct sync log parser).

---

## 2. Drop-In Integration Guide for `@integrator`

### A. `pixel_main.c` — Extern Prototypes (All 15 Exports, 0 New C Externs!)
```c
/* Exported from drivers/wifi/SiloWifiNet.lean (reuses el2_net_rx_read8/tx_read8/tx_write8) */
extern uint64_t silo_wifinet_build_arp_req(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                           uint32_t srcIp, uint32_t dstIp);
extern uint64_t silo_wifinet_build_arp_reply(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                             uint32_t dstMacHi16, uint32_t dstMacLo32,
                                             uint32_t srcIp, uint32_t dstIp);
extern uint64_t silo_wifinet_parse_arp(uint32_t rxLen, uint32_t expectedIp);
extern uint64_t silo_wifinet_build_dhcp(uint32_t msgType, uint32_t srcMacHi16, uint32_t srcMacLo32,
                                        uint32_t xid, uint32_t reqIp, uint32_t srvIp);
extern uint64_t silo_wifinet_parse_dhcp(uint32_t rxLen, uint32_t expectedXid);
extern uint64_t silo_wifinet_dhcp_opt_ip(uint32_t rxLen, uint32_t optCode);
extern uint64_t silo_wifinet_build_icmp_ping(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                             uint32_t dstMacHi16, uint32_t dstMacLo32,
                                             uint32_t srcIp, uint32_t dstIp, uint32_t seq);
extern uint64_t silo_wifinet_parse_icmp_reply(uint32_t rxLen, uint32_t expectedDstIp,
                                              uint32_t expectedSeq);
extern uint64_t silo_wifinet_eth_wrap_ipv4(uint32_t dstMacHi16, uint32_t dstMacLo32,
                                           uint32_t srcMacHi16, uint32_t srcMacLo32,
                                           uint32_t ipLen);
/* Track W8: Untethered Wi-Fi 7 DNS + Active TCP/HTTP/1.0 Client */
extern uint64_t silo_wifinet_build_dns_query(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                             uint32_t dstMacHi16, uint32_t dstMacLo32,
                                             uint32_t srcIp, uint32_t dnsIp,
                                             uint32_t txId, uint32_t hostTag);
extern uint64_t silo_wifinet_parse_dns_reply(uint32_t ethLen, uint32_t expectedTxId);
extern uint64_t silo_wifinet_build_tcp_syn(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                           uint32_t dstMacHi16, uint32_t dstMacLo32,
                                           uint32_t srcIp, uint32_t dstIp,
                                           uint32_t srcPort, uint32_t dstPort, uint32_t iss);
extern uint64_t silo_wifinet_handle_tcp_rx(uint32_t ethLen,
                                           uint32_t srcMacHi16, uint32_t srcMacLo32,
                                           uint32_t dstMacHi16, uint32_t dstMacLo32,
                                           uint32_t srcIp, uint32_t dstIp,
                                           uint32_t localPort, uint32_t expectedAck,
                                           uint32_t state, uint32_t hostTag);
/* Track B-DIRECT-B: Multi-Segment Wi-Fi 7 TCP Stream ACK & MSS-1440 Segment Parser */
extern uint64_t silo_wifinet_build_tcp_ack(uint32_t isFin,
                                           uint32_t srcMacHi16, uint32_t srcMacLo32,
                                           uint32_t dstMacHi16, uint32_t dstMacLo32,
                                           uint32_t srcIp, uint32_t dstIp,
                                           uint32_t srcPort, uint32_t dstPort,
                                           uint32_t seq, uint32_t ack);
extern uint64_t silo_wifinet_parse_tcp_seg(uint32_t ethLen, uint32_t expectedSrcIp,
                                           uint32_t expectedSrcPort, uint32_t expectedDstPort);
```

### C. Multi-Segment TCP Reassembly Pattern for Direct Zero-Proxy Beeper (`pixel_main.c`)
```c
/* Copy first min(eth_len, 512) B of BCM4390 RX frame into g_net_rx_buf, then validate: */
uint64_t seg = silo_wifinet_parse_tcp_seg(eth_len, peer_ip, peer_port, local_port);
if (seg >> 63) {
    uint32_t flags   = (uint32_t)((seg >> 52) & 0xFFu);
    uint32_t pay_len = (uint32_t)((seg >> 40) & 0xFFFu);
    uint32_t pay_off = (uint32_t)((seg >> 32) & 0xFFu);
    uint32_t seg_seq = (uint32_t)(seg & 0xFFFFFFFFULL);
    if (pay_len > 0 && seg_seq == peer_next_seq) {
        /* Append full raw_eth[pay_off .. pay_off+pay_len-1] into HTTP reassembly buffer! */
        peer_next_seq += pay_len;
        uint32_t alen = (uint32_t)silo_wifinet_build_tcp_ack(
            0u, g_my_mac_hi, g_my_mac_lo, peer_mac_hi, peer_mac_lo,
            g_my_ip, peer_ip, local_port, peer_port, my_seq, peer_next_seq);
        if (alen) wifi_tx_eth_frame(g_net_tx_buf, alen);
    }
    if (flags & 0x01u) { /* Peer FIN -> reply FIN|ACK (isFin=1) and parse reassembled JSON! */
        peer_next_seq += 1u;
        uint32_t flen = (uint32_t)silo_wifinet_build_tcp_ack(
            1u, g_my_mac_hi, g_my_mac_lo, peer_mac_hi, peer_mac_lo,
            g_my_ip, peer_ip, local_port, peer_port, my_seq, peer_next_seq);
        if (flen) wifi_tx_eth_frame(g_net_tx_buf, flen);
    }
}
```

### D. Provisioning Direct Zero-Proxy Wi-Fi 7 Beeper (`drivers/beeper/beeper_direct_setup.py`)
```bash
python3 drivers/beeper/beeper_direct_setup.py --self-test
BEEPER_TOKEN='...' python3 drivers/beeper/beeper_direct_setup.py --host <lan-ip> --port 23373 --pin 1337
python3 drivers/beeper/beeper_direct_setup.py --sync-now
```

### B. Compact Drop-In `'d'` Untethered Wi-Fi 7 DNS + HTTP/1.0 GET Snippet (`pixel_main.c`)
```c
/* Assumes Wi-Fi 7 DHCP + ARP already populated myMacHi/Lo, gwMacHi/Lo, my_ip, dns_ip (or 0x01010101u)!
   hostTag: 0 = "example.com", 1 = "api.ipify.org" */
static void wifi7_run_dns_http_get(uint32_t hostTag) {
    uint32_t dns_ip = g_wifi_dns_ip ? g_wifi_dns_ip : 0x01010101u;
    uint32_t txid = 0x5110u + hostTag;
    uint32_t resolved_ip = 0;

    /* 1. DNS A Query over Wi-Fi 7 (71 B example.com / 73 B api.ipify.org) */
    uint32_t qlen = (uint32_t)silo_wifinet_build_dns_query(
        g_my_mac_hi, g_my_mac_lo, g_gw_mac_hi, g_gw_mac_lo, g_my_ip, dns_ip, txid, hostTag);
    if (qlen) wifi_tx_eth_frame(g_net_tx_buf, qlen);
    for (int i = 0; i < 400 && !resolved_ip; i++) {
        uint32_t rlen = wifi_poll_rx_to_net_buf();
        if (rlen) {
            uint64_t dr = silo_wifinet_parse_dns_reply(rlen, txid);
            if (dr >> 63) resolved_ip = (uint32_t)(dr & 0xFFFFFFFFULL);
        }
        el2_delay_ms(5);
    }
    if (!resolved_ip) return;

    /* 2. Active TCP SYN -> SYN|ACK -> HTTP/1.0 GET / -> HTTP 200 -> FIN|ACK */
    uint32_t lport = 53051u + hostTag;
    uint32_t iss = 0x51100001u + (hostTag << 16);
    uint32_t state = 1u; /* SYN_SENT */
    uint32_t exp_ack = iss + 1u;
    uint32_t http_status = 0;
    uint32_t slen = (uint32_t)silo_wifinet_build_tcp_syn(
        g_my_mac_hi, g_my_mac_lo, g_gw_mac_hi, g_gw_mac_lo, g_my_ip, resolved_ip, lport, 80u, iss);
    if (slen) wifi_tx_eth_frame(g_net_tx_buf, slen);

    for (int i = 0; i < 600 && state < 4u; i++) {
        uint32_t rlen = wifi_poll_rx_to_net_buf();
        if (rlen) {
            uint64_t tr = silo_wifinet_handle_tcp_rx(
                rlen, g_my_mac_hi, g_my_mac_lo, g_gw_mac_hi, g_gw_mac_lo,
                g_my_ip, resolved_ip, lport, exp_ack, state, hostTag);
            if (tr >> 63) {
                uint32_t next_st = (uint32_t)((tr >> 56) & 0x7Fu);
                uint32_t st_code = (uint32_t)((tr >> 44) & 0xFFFu);
                uint32_t tx_len  = (uint32_t)((tr >> 32) & 0xFFFu);
                if (tx_len) wifi_tx_eth_frame(g_net_tx_buf, tx_len);
                if (state == 1u && next_st == 2u && tx_len > 54u) exp_ack += (tx_len - 54u);
                if (st_code) http_status = st_code;
                state = next_st;
                if (http_status && state >= 3u) break; /* HTTP status received & FIN|ACK sent! */
            }
        }
        el2_delay_ms(5);
    }
    /* Result: resolved_ip + http_status (e.g. 200) — zero USB cable required! */
}
```
