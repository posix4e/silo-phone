# SiloWifiNet — Pure-Lean 802.3 Ethernet II, ARP, RFC 2131 DHCP Client & Untethered Wi-Fi 7 IPv4/ICMP Stack

Pure Lean 4 (zero Linux, zero `Nat`/`Int`/`String` runtime symbols, zero heap allocations, zero changes to `include/lean/lean.h`, **zero new C externs**) Layer-2/Layer-3 networking stack for untethered Wi-Fi 7 (`BCM4390` IPC v9 MsgBuf data plane) on Google Pixel 9 Pro XL (`komodo`):
- **802.3 Ethernet II + ARP (`0x0806`)** — broadcast ARP Request, unicast ARP Reply, and incoming ARP Request auto-reply staging.
- **RFC 2131 DHCP Client (`UDP 68 -> 67`)** — 342-byte `DHCPDISCOVER` & `DHCPREQUEST` (valid RFC 1071 IPv4 + RFC 768 UDP checksums, `BROADCAST=0x8000`, Client-ID `61`, PRL `1,3,6`), plus `DHCPOFFER`/`DHCPACK` parser & TLV IP extractor (`Subnet=1`, `Router=3`, `DNS=6`, `ServerID=54`).
- **Over-the-Air ICMP Echo Ping (`id=0x5110`, `"SILO-WIFI7"`)** — 52-byte Echo Request builder & checksum-verified Echo Reply parser.
- **In-Place 802.3 IPv4 Wrapper (`silo_wifinet_eth_wrap_ipv4`)** — wraps existing `SiloNet.lean` DNS/TCP/HTTP IPv4 packets directly into Ethernet II frames for untethered Wi-Fi 7 Internet access (no USB NAT needed!).

---

## 1. Verification Summary

- **Lean Compiler:** `lean -c` (`lean4-secret-handles`) → **0 errors, 0 warnings**.
- **AArch64 Cross-Compile & Freestanding Link (`ld64.lld -pie -nostdlib --gc-sections`):**
  - Linked all **9** exported `silo_wifinet_*` functions into an **11 KiB** standalone ARM64 ELF using **ONLY the 3 existing `SiloNet` buffer callbacks** (`el2_net_rx_read8`, `el2_net_tx_read8`, `el2_net_tx_write8`).
  - **0 `Nat`/`Int`/`String`/`Array`/`alloc_object` symbols** in `SiloWifiNet.o`; **0 `lean_*` runtime symbols** in linked ELF; **0 `lean.h` changes**; **0 new C externs**.
- **Kernel-Checked `decide` Proofs (4 suites in `SiloWifiNet.lean`):**
  1. `eth_arp_offsets_and_roundtrip_verified` — 802.3 (`14 B`, `0x0806`/`0x0800`) + ARP (`28 B`, `42 B` total) offsets & MAC/kind return word packing (`00:90:4c:12:d0:01`, `02:11:22:33:44:55`).
  2. `rfc1071_ipv4_icmp_checksum_verified` — RFC 1071 vector (`0xB861` & verify `== 0`), 328-byte DHCP IPv4 header checksum, and 18-byte ICMP Echo Request/Reply (`"SILO-WIFI7"`) checksums.
  3. `dhcp_bootp_offsets_tlv_and_udp_csum_verified` — RFC 2131 offsets (`342 B <= 512 B`, cookie `0x63825363` at `+278`), `OFFER`/`ACK` result packing, UDP zero-to-`0xFFFF` rule, and pure TLV option walking (`opt 53/54/1/3/6` with PADs & END).
  4. `icmp_ping_and_eth_wrap_invariants_verified` — 52-byte ICMP Ping layout, reply word decode, and `eth_wrap_ipv4` bounds (`20..1504 B` IPv4 → `34..1518 B` 802.3).
- **Host C End-to-End Smoke Test (compiled `SiloWifiNet.c`):** **5/5 PASS** (ARP req/reply + auto-reply staging, DHCP DISCOVER/REQUEST with independent IPv4 & UDP checksum verification `== 0`, DHCP OFFER/ACK + Subnet/Router/DNS/ServerID extraction including 512 B truncation resilience, ICMP Echo Request -> Reply round-trip & corruption rejection, in-place 802.3 IPv4 wrapping).

---

## 2. Drop-In Integration Guide for `@integrator`

### A. `build_pixel.sh` (3 lines)
```bash
"$LEAN_UNIFIED" -c build/SiloWifiNet.c drivers/wifi/SiloWifiNet.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloWifiNet.o build/SiloWifiNet.c
# Add build/SiloWifiNet.o to the $LD link command!
```

### B. `pixel_main.c` — Extern Prototypes (All 9 Exports, 0 New C Externs!)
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
```

### C. MAC & IPv4 Representation Convention
- **MAC** (`00:90:4c:12:d0:01` from live `WLC_GET_VAR "cur_etheraddr"`):
  - `macHi16 = (mac[0] << 8) | mac[1]` (`0x0090`)
  - `macLo32 = (mac[2] << 24) | (mac[3] << 16) | (mac[4] << 8) | mac[5]` (`0x4C12D001`)
- **IPv4** (`192.168.1.50`): big-endian host `uint32_t` = `0xC0A80132` (matches `SiloNet.lean`!).

### D. Buffer Size Note (`512 B` Works Out-Of-The-Box; Optional `1600 B` for Full MTU HTTP)
- All `SiloWifiNet` TX frames (`42 B` ARP, `342 B` DHCP DISCOVER/REQUEST, `52 B` ICMP Ping, ~`80 B` DNS/TCP SYN/HTTP GET) fit strictly inside the existing **512-byte** `g_net_tx_buf[512]`!
- `silo_wifinet_parse_dhcp` / `silo_wifinet_dhcp_opt_ip` safely tolerate routers that send >512 B DHCP replies truncated to `512 B` in `g_net_rx_buf[512]` (standard options 53/1/3/6/54 sit at bytes `282..~360`).
- For receiving full-MTU HTTP responses over Wi-Fi, expanding `g_net_rx_buf`/`g_net_tx_buf` (and the `512u` clamp in `el2_net_rx_read8`/`el2_net_tx_read8`/`el2_net_tx_write8`) from `512` to `1600` bytes is supported natively (`ethMaxFrameLen = 1518`).

### E. End-to-End Untethered Wi-Fi 7 Bring-Up Sequence (Paired with `SiloWifiFlow.lean`)
```c
/* 1. DHCP DISCOVER -> OFFER -> REQUEST -> ACK (over Broadcast TX flowring) */
uint32_t xid = 0x5110BEEFu;
uint32_t len = (uint32_t)silo_wifinet_build_dhcp(1u, myMacHi, myMacLo, xid, 0u, 0u); /* 342 B */
wifi_tx_eth_frame(g_net_tx_buf, len);
/* Poll RX frames -> copy Eth frame into g_net_rx_buf[0..rx_len-1]: */
uint64_t dr = silo_wifinet_parse_dhcp(rx_len, xid);
if ((dr >> 63) && (((dr >> 56) & 0x7Fu) == 2u)) { /* DHCPOFFER */
    uint32_t offer_ip = (uint32_t)(dr & 0xFFFFFFFFULL);
    uint64_t srv = silo_wifinet_dhcp_opt_ip(rx_len, 54u);
    uint32_t srv_ip = (srv >> 63) ? (uint32_t)(srv & 0xFFFFFFFFULL) : 0u;
    len = (uint32_t)silo_wifinet_build_dhcp(3u, myMacHi, myMacLo, xid, offer_ip, srv_ip);
    wifi_tx_eth_frame(g_net_tx_buf, len);
    /* Wait for DHCPACK (msgType == 5): extract yiaddr, router (opt 3), dns (opt 6), mask (opt 1)! */
}

/* 2. ARP Resolve Gateway MAC */
len = (uint32_t)silo_wifinet_build_arp_req(myMacHi, myMacLo, my_ip, gw_ip); /* 42 B */
wifi_tx_eth_frame(g_net_tx_buf, len);
/* On RX Ethernet frame: */
uint64_t ar = silo_wifinet_parse_arp(rx_len, gw_ip);
if (((ar >> 60) & 0xFu) == 2u) { /* ARP Reply! */
    gwMacHi = (uint32_t)((ar >> 32) & 0xFFFFULL);
    gwMacLo = (uint32_t)(ar & 0xFFFFFFFFULL);
}
/* Also answer incoming ARP Requests for my_ip: */
uint64_t ar_req = silo_wifinet_parse_arp(rx_len, my_ip);
if (((ar_req >> 60) & 0xFu) == 1u) {
    /* Stamp local Wi-Fi MAC into tx_buf[6..11] & tx_buf[22..27] (or call build_arp_reply) & TX 42 B! */
    uint32_t peerHi = (uint32_t)((ar_req >> 32) & 0xFFFFULL);
    uint32_t peerLo = (uint32_t)(ar_req & 0xFFFFFFFFULL);
    uint32_t peerIp = ((uint32_t)g_net_rx_buf[28] << 24) | ((uint32_t)g_net_rx_buf[29] << 16)
                    | ((uint32_t)g_net_rx_buf[30] << 8)  | (uint32_t)g_net_rx_buf[31];
    (void)silo_wifinet_build_arp_reply(myMacHi, myMacLo, peerHi, peerLo, my_ip, peerIp);
    wifi_tx_eth_frame(g_net_tx_buf, 42u);
}

/* 3. Live Over-The-Air ICMP Ping to 1.1.1.1 (via Gateway MAC) */
len = (uint32_t)silo_wifinet_build_icmp_ping(myMacHi, myMacLo, gwMacHi, gwMacLo, my_ip, 0x01010101u, 1u);
wifi_tx_eth_frame(g_net_tx_buf, len);
/* On RX: uint64_t pr = silo_wifinet_parse_icmp_reply(rx_len, my_ip, 1u); -> ttl=(pr>>32)&0xFF, srcIp=pr&0xFFFFFFFF */

/* 4. Live Untethered DNS + TCP + HTTP GET via SiloNet.lean + silo_wifinet_eth_wrap_ipv4! */
/* Build IPv4 packet in g_net_tx_buf[0..ipLen-1] (e.g. strip 8B SNT1 header from SiloNet TX or copy IPv4 to offset 0),
   then call silo_wifinet_eth_wrap_ipv4(gwMacHi, gwMacLo, myMacHi, myMacLo, ipLen) -> transmits 14+ipLen B over Wi-Fi 7! */
```
