# `SiloBeeperHttp.lean` — Direct Wi-Fi 7 Beeper Client API v5.0.0 Integration Notes

Pure-Lean 4 HTTP/1.0 request builder & streaming JSON parser for **Beeper Client API v5.0.0** (`GET /v1/chats?limit=4` and `POST /v1/chats/{chatID}/messages`) over Wi-Fi 7 TCP (`SiloWifiNet` + `SiloWifiFlow`) — **zero Python proxy required** at runtime.

- **Source**: `drivers/beeper/SiloBeeperHttp.lean`
- **Exports**: 6 C-ABI functions (`silo_beeper_http_*`), 0 new C externs, 0 `include/lean/lean.h` changes, 0 heap allocations, 0 `Nat`/`Int`/`String`/`Array` symbols.
- **Reused staging externs** (already in `pixel_main.c`): `el2_net_rx_read8`, `el2_net_tx_read8`, `el2_net_tx_write8` (`1600 B` `g_net_rx_buf` / `g_net_tx_buf`).
- **Kernel-checked proofs**: 3 `decide` bundles (`beeper_http_csum_decimal_and_escape_exact`, `beeper_http_keys_and_bounds_verified`, `beeper_http_json_sample_layout_exact`).

---

## 1. `build_pixel.sh` Addition (2 lines)

In step 1 (Lean -> C):
```bash
"$LEAN_UNIFIED" -c build/SiloBeeperHttp.c drivers/beeper/SiloBeeperHttp.lean
```

In step 3 (compile + link into `silo_el2.elf`):
```bash
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -Wno-unused-variable -Wno-unused-parameter -o build/SiloBeeperHttp.o build/SiloBeeperHttp.c
```
Add `build/SiloBeeperHttp.o` to the final `"$LD"` object list (alongside `build/SiloBeeper.o` and `build/SiloWifiNet.o`).

---

## 2. Exact C Prototypes for `pixel_main.c`

```c
/* Pure-Lean 4 Beeper Client API v5.0.0 HTTP/1.0 + Streaming JSON (drivers/beeper/SiloBeeperHttp.lean) */

/* Builds <= 512 B Ethernet+IPv4+TCP PSH|ACK for `GET /v1/chats?limit=4 HTTP/1.0` in g_net_tx_buf.
 * Reads optional Bearer token from g_net_rx_buf[0..tokenLen-1] (pass tokenLen=0 to omit Authorization).
 * Returns total Ethernet frame length (54 + httpLen), or 0 if tokenLen > 64. */
extern uint64_t silo_beeper_http_build_get_chats(
    uint32_t srcMacHi16, uint32_t srcMacLo32,
    uint32_t dstMacHi16, uint32_t dstMacLo32,
    uint32_t srcIp, uint32_t dstIp,
    uint32_t dstPort, uint32_t srcPort,
    uint32_t seq, uint32_t ack,
    uint32_t tokenLen);

/* Builds <= 512 B Ethernet+IPv4+TCP PSH|ACK for `POST /v1/chats/<chatID>/messages HTTP/1.0` in g_net_tx_buf.
 * Staging layout in g_net_rx_buf:
 *   [0..tokenLen-1]        Bearer token (0..64 B; 0 omits Authorization header)
 *   [64..64+chatIdLen-1]   URL-encoded chatID (1..48 B, e.g. `!room%3Abeeper.com`)
 *   [128..128+msgLen-1]    ASCII reply text (1..48 B; `"` and `\` are auto JSON-escaped)
 * Returns total Ethernet frame length (54 + httpLen), or 0 on invalid bounds. */
extern uint64_t silo_beeper_http_build_post_msg(
    uint32_t srcMacHi16, uint32_t srcMacLo32,
    uint32_t dstMacHi16, uint32_t dstMacLo32,
    uint32_t srcIp, uint32_t dstIp,
    uint32_t dstPort, uint32_t srcPort,
    uint32_t seq, uint32_t ack,
    uint32_t tokenLen, uint32_t chatIdLen, uint32_t msgLen);

/* Explicitly zeroizes g_net_tx_buf[startOff..startOff+len-1] after TX to wipe Bearer tokens. */
extern void silo_beeper_http_zeroize_tx(uint32_t startOff, uint32_t len);

/* Parses `HTTP/1.x NNN` status code from g_net_rx_buf[0..bufLen-1] (returns e.g. 200, 401, 404, or 0). */
extern uint32_t silo_beeper_http_parse_status(uint32_t bufLen);

/* Scans g_net_rx_buf[startOff..bufLen-1] for `"<key>":"<val>"` (handles whitespace around `:` and `\"`/`\\`).
 * keyTag: 0="id", 1="title", 2="network", 3="accountID", 4="text", 5="body", 6="lastActivity".
 * Returns 0 if not found, else:
 *   bit 63       = 1 (found)
 *   bits 62..48  = valLen (15-bit byte length in g_net_rx_buf)
 *   bits 47..32  = valOff (16-bit start offset in g_net_rx_buf)
 *   bits 31..0   = nextOff (byte offset immediately after closing `"`) */
extern uint64_t silo_beeper_http_find_json_str(
    uint32_t bufLen, uint32_t keyTag, uint32_t startOff);

/* Scans g_net_rx_buf[startOff..bufLen-1] for `"<key>":<uint>` (keyTag: 0="unreadCount", 1="unreadMentionsCount").
 * Returns 0 if not found, else:
 *   bit 63       = 1 (found)
 *   bits 62..32  = numVal (31-bit unsigned integer)
 *   bits 31..0   = nextOff (byte offset after last decimal digit) */
extern uint64_t silo_beeper_http_find_json_uint(
    uint32_t bufLen, uint32_t keyTag, uint32_t startOff);
```

---

## 3. Token Zeroization Hygiene (Mandatory)

`pixel_main.c` does not expose `el2_net_rx_write8` to Lean, so **both** staging buffers must be wiped immediately after packet construction & TX:

```c
/* 1. Copy Bearer token temporarily from SiloVault Slot 0 into g_net_rx_buf[0..tok_len-1] */
uint64_t flen = silo_beeper_http_build_get_chats(
    src_mac_hi, src_mac_lo, dst_mac_hi, dst_mac_lo,
    src_ip, dst_ip, dst_port, src_port, seq, ack, tok_len);

/* 2. Wipe token copy in g_net_rx_buf IMMEDIATELY after build_* returns */
volatile uint8_t *rx_wipe = (volatile uint8_t *)g_net_rx_buf;
for (uint32_t i = 0; i < tok_len; i++) rx_wipe[i] = 0;

/* 3. Transmit Ethernet frame over Wi-Fi 7 FlowRing */
if (flen >= 54 && flen <= 512) {
    wifi_flow_tx_eth_frame(g_net_tx_buf, (uint32_t)flen);
    /* 4. Wipe Bearer token out of g_net_tx_buf IMMEDIATELY after TX */
    silo_beeper_http_zeroize_tx(54u, (uint32_t)flen - 54u);
}
```

---

## 4. Drop-In `pixel_main.c` Direct Wi-Fi 7 Sync + Send Flow

Works end-to-end with `@net`'s `SiloWifiNet` TCP helpers (`silo_wifinet_build_tcp_syn`, `silo_wifinet_parse_tcp_synack`, `silo_wifinet_parse_tcp_seg`, `silo_wifinet_build_tcp_ack`) and `beeper_direct_setup.py` (which provisions Vault Slot 0 = `beeper_token` and Slot 1 = `beeper_host`, e.g. `192.0.2.10:23373`).

```c
/* URL-encode ':' -> "%3A" and '!' -> "%21" (or copy RFC 3986 unreserved chars) for /v1/chats/<id>/messages */
static uint32_t beeper_url_encode_chat_id(const uint8_t *in, uint32_t in_len,
                                          uint8_t *out, uint32_t out_cap) {
    static const char hex[] = "0123456789ABCDEF";
    uint32_t o = 0;
    for (uint32_t i = 0; i < in_len && o < out_cap; i++) {
        uint8_t c = in[i];
        int ok = ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
                  (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~');
        if (ok) {
            out[o++] = c;
        } else if (o + 3u <= out_cap) {
            out[o++] = '%';
            out[o++] = (uint8_t)hex[(c >> 4) & 0xFu];
            out[o++] = (uint8_t)hex[c & 0xFu];
        } else {
            break;
        }
    }
    return o;
}

/* Map Beeper v5 network/accountID prefix -> SiloBeeper network badge ID:
 * 1=iMessage, 2=WhatsApp, 3=Signal, 4=SMS/RCS, 5=Slack, 6=Beeper/Matrix */
static uint8_t beeper_map_network_badge(const uint8_t *s, uint32_t len) {
    if (len == 0) return 6u;
    uint8_t c0 = (s[0] >= 'a' && s[0] <= 'z') ? (uint8_t)(s[0] - 32u) : s[0];
    if (c0 == 'I') return 1u; /* iMessage */
    if (c0 == 'W') return 2u; /* WhatsApp */
    if (c0 == 'S') {
        if (len >= 2 && (s[1] == 'i' || s[1] == 'I')) return 3u; /* Signal */
        if (len >= 2 && (s[1] == 'l' || s[1] == 'L')) return 5u; /* Slack */
        return 4u;                                                /* SMS */
    }
    if (c0 == 'R') return 4u; /* RCS */
    return 6u;                /* Beeper / Matrix / Other */
}

/* Direct Wi-Fi 7 HTTP/1.0 GET /v1/chats?limit=4 -> parse into inbox (up to 4 threads) */
static int beeper_wifi_direct_sync(
    uint32_t dst_ip, uint16_t dst_port,
    uint32_t dst_mac_hi, uint32_t dst_mac_lo,
    const uint8_t *token, uint32_t token_len)
{
    static uint8_t http_acc[8192];
    uint32_t acc_len = 0;

    uint32_t src_port = 51200u + (g_beeper_tcp_ephemeral++ & 0x0FFFu);
    uint32_t client_seq = 0x51100001u ^ (uint32_t)el2_cntpct();

    /* 1. TCP 3-way handshake via SiloWifiNet */
    uint64_t syn_len = silo_wifinet_build_tcp_syn(
        g_wifi_mac_hi, g_wifi_mac_lo, dst_mac_hi, dst_mac_lo,
        g_wifi_ip, dst_ip, src_port, dst_port, client_seq);
    wifi_flow_tx_eth_frame(g_net_tx_buf, (uint32_t)syn_len);

    uint32_t server_seq = 0;
    if (!wifi_wait_tcp_synack(dst_ip, dst_port, src_port, client_seq + 1u, &server_seq, 2500u)) {
        return -1;
    }
    client_seq += 1u;
    server_seq += 1u;

    /* 2. Send ACK + HTTP/1.0 GET /v1/chats?limit=4 (PSH|ACK) */
    uint64_t ack_len = silo_wifinet_build_tcp_ack(
        0u, g_wifi_mac_hi, g_wifi_mac_lo, dst_mac_hi, dst_mac_lo,
        g_wifi_ip, dst_ip, src_port, dst_port, client_seq, server_seq);
    wifi_flow_tx_eth_frame(g_net_tx_buf, (uint32_t)ack_len);

    if (token_len > 64u) token_len = 64u;
    for (uint32_t i = 0; i < token_len; i++) g_net_rx_buf[i] = token[i];
    uint64_t req_len = silo_beeper_http_build_get_chats(
        g_wifi_mac_hi, g_wifi_mac_lo, dst_mac_hi, dst_mac_lo,
        g_wifi_ip, dst_ip, dst_port, src_port, client_seq, server_seq, token_len);
    for (uint32_t i = 0; i < token_len; i++) ((volatile uint8_t *)g_net_rx_buf)[i] = 0;
    if (req_len < 54u || req_len > 512u) return -2;

    wifi_flow_tx_eth_frame(g_net_tx_buf, (uint32_t)req_len);
    silo_beeper_http_zeroize_tx(54u, (uint32_t)req_len - 54u);
    client_seq += (uint32_t)req_len - 54u;

    /* 3. Multi-segment TCP RX reassembly using silo_wifinet_parse_tcp_seg + ACK each segment */
    uint64_t deadline = el2_cntpct() + el2_ms_to_ticks(3500u);
    while (el2_cntpct() < deadline && acc_len < sizeof(http_acc)) {
        uint8_t raw_eth[1536];
        uint32_t eth_len = wifi_flow_rx_eth_poll(raw_eth, sizeof(raw_eth));
        if (eth_len < 54u) continue;

        uint32_t stage = (eth_len <= 512u) ? eth_len : 64u;
        for (uint32_t i = 0; i < stage; i++) g_net_rx_buf[i] = raw_eth[i];
        uint64_t seg = silo_wifinet_parse_tcp_seg(eth_len, dst_ip, dst_port, src_port);
        if ((seg >> 63) == 0) continue;

        uint32_t flags   = (uint32_t)((seg >> 52) & 0xFFu);
        uint32_t pay_len = (uint32_t)((seg >> 40) & 0xFFFu);
        uint32_t pay_off = (uint32_t)((seg >> 32) & 0xFFu);
        uint32_t seg_seq = (uint32_t)(seg & 0xFFFFFFFFu);

        if (seg_seq == server_seq && pay_len > 0 && pay_off + pay_len <= eth_len) {
            uint32_t take = pay_len;
            if (acc_len + take > sizeof(http_acc)) take = (uint32_t)sizeof(http_acc) - acc_len;
            for (uint32_t i = 0; i < take; i++) http_acc[acc_len + i] = raw_eth[pay_off + i];
            acc_len += take;
            server_seq += pay_len;
        }
        int got_fin = (flags & 0x01u) != 0;
        if (got_fin) server_seq += 1u;

        if (pay_len > 0 || got_fin) {
            uint64_t a = silo_wifinet_build_tcp_ack(
                got_fin ? 1u : 0u, g_wifi_mac_hi, g_wifi_mac_lo, dst_mac_hi, dst_mac_lo,
                g_wifi_ip, dst_ip, src_port, dst_port, client_seq, server_seq);
            wifi_flow_tx_eth_frame(g_net_tx_buf, (uint32_t)a);
        }
        if (got_fin || (flags & 0x04u)) break; /* FIN or RST */
    }

    /* 4. Parse HTTP status + stream JSON chats in <= 1536 B sliding windows over g_net_rx_buf */
    uint32_t hdr_len = (acc_len < 1536u) ? acc_len : 1536u;
    for (uint32_t i = 0; i < hdr_len; i++) g_net_rx_buf[i] = http_acc[i];
    uint32_t status = silo_beeper_http_parse_status(hdr_len);
    if (status != 200u) return -(int)(status ? status : 999u);

    /* Stream up to 4 chats using silo_beeper_http_find_json_str / find_json_uint */
    uint32_t win_base = 0;
    uint32_t cur = 0;
    uint32_t parsed = 0;
    while (parsed < 4u && win_base < acc_len) {
        uint32_t win_len = acc_len - win_base;
        if (win_len > 1536u) win_len = 1536u;
        for (uint32_t i = 0; i < win_len; i++) g_net_rx_buf[i] = http_acc[win_base + i];

        uint64_t r_id = silo_beeper_http_find_json_str(win_len, 0u /*"id"*/, cur);
        if ((r_id >> 63) == 0) {
            if (win_base + win_len >= acc_len) break;
            win_base += 1024u;
            cur = 0;
            continue;
        }
        uint32_t id_off = (uint32_t)((r_id >> 32) & 0xFFFFu);
        uint32_t id_len = (uint32_t)((r_id >> 48) & 0x7FFFu);
        uint32_t pos    = (uint32_t)(r_id & 0xFFFFFFFFu);

        /* Extract accountID(3)/network(2), title(1), unreadCount(0), preview text(4)/body(5) */
        uint64_t r_net = silo_beeper_http_find_json_str(win_len, 2u /*"network"*/, pos);
        if ((r_net >> 63) == 0) r_net = silo_beeper_http_find_json_str(win_len, 3u /*"accountID"*/, pos);
        uint64_t r_tit = silo_beeper_http_find_json_str(win_len, 1u /*"title"*/, pos);
        uint64_t r_unr = silo_beeper_http_find_json_uint(win_len, 0u /*"unreadCount"*/, pos);
        uint64_t r_txt = silo_beeper_http_find_json_str(win_len, 4u /*"text"*/, pos);
        if ((r_txt >> 63) == 0) r_txt = silo_beeper_http_find_json_str(win_len, 5u /*"body"*/, pos);

        /* Store thread[parsed]: chatID (URL-encoded for POST), badge, title, unread, preview */
        beeper_store_thread(parsed, g_net_rx_buf, id_off, id_len, r_net, r_tit, r_unr, r_txt);
        parsed++;
        cur = (r_txt >> 63) ? (uint32_t)(r_txt & 0xFFFFFFFFu) : pos;
        if (cur > 1024u && win_base + 1024u < acc_len) {
            win_base += 1024u;
            cur -= 1024u;
        }
    }
    return (int)parsed;
}
```

### Sending a Reply (`POST /v1/chats/<chatID>/messages`)
1. Run the same 3-way TCP handshake (`silo_wifinet_build_tcp_syn` -> `parse_tcp_synack` -> `build_tcp_ack`).
2. Stage `token` in `g_net_rx_buf[0..tok_len-1]`, URL-encoded `chatID` (`beeper_url_encode_chat_id`) in `g_net_rx_buf[64..64+cid_len-1]`, and reply ASCII in `g_net_rx_buf[128..128+msg_len-1]`.
3. Call `silo_beeper_http_build_post_msg(...)`, immediately zero `g_net_rx_buf[0..tok_len-1]`, TX the returned frame (`<= 512 B`), immediately call `silo_beeper_http_zeroize_tx(54, flen - 54)`.
4. Read the response segment via `silo_wifinet_parse_tcp_seg`, copy the first chunk into `g_net_rx_buf`, check `silo_beeper_http_parse_status(len) == 200` (or `201`), and send `FIN|ACK` (`silo_wifinet_build_tcp_ack(1, ...)`).

---

## 5. Verification Log

- **Lean -> C**: `lean -c` (lean4-secret-handles) succeeded cleanly with all 3 `decide` proof bundles kernel-checked.
- **Freestanding AArch64**: `clang --target=aarch64-unknown-none-elf -ffreestanding -nostdinc -O2 -fpie -mstrict-align -I ../../include -DNDEBUG -Werror=implicit-function-declaration` -> 0 errors, 0 warnings.
- **Freestanding ELF Link**: `ld64.lld -flavor gnu -pie -nostdlib --gc-sections` across all 6 `silo_beeper_http_*` exports against ONLY `el2_net_rx_read8` / `el2_net_tx_read8` / `el2_net_tx_write8` -> **11 KiB** AArch64 PIE ELF, 0 `Nat`/`Int`/`String`/`Array` symbols, 0 Lean heap runtime symbols.
- **Compiled `.dylib` Smoke Test (6/6 PASS)**:
  1. `GET /v1/chats?limit=4` with Bearer token (`198 B` frame): exact HTTP/1.0 wire bytes, RFC 1071 IPv4 csum `== 0`, RFC 793 TCP csum `== 0`, `zeroize_tx` wiped all token bytes.
  2. `GET /v1/chats?limit=4` with `tokenLen = 0` (`153 B` frame): cleanly omits `Authorization:` header, valid checksums.
  3. `POST /v1/chats/{id}/messages` (`281 B` frame): JSON-escaped `"` and `\`, exact `Content-Length`, valid IPv4 + TCP checksums, `zeroize_tx` wiped token bytes.
  4. Bounds rejection (`tokenLen > 64`, `chatIdLen == 0 / > 48`, `msgLen == 0 / > 48` -> `0`).
  5. `silo_beeper_http_parse_status` (`200`, `401`, `404`, `503`, malformed -> `0`).
  6. `silo_beeper_http_find_json_str` & `silo_beeper_http_find_json_uint` streaming across multi-chat Beeper Client API v5.0.0 `ListChatsOutput` JSON (keys `0..6` + `unreadCount`, whitespace around `:`, `\"` & `\\` escapes inside preview text).
