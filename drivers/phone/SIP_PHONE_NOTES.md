# SiloSipPhone — Pure-Lean 4 RFC 3261 SIP + RFC 2617 Digest Auth + RTP (G.711 µ-law PCMU) VoIP Phone

Pure Lean 4 (zero Linux, zero `Nat`/`Int`/`String`/`Array` runtime symbols, zero heap allocations, zero floats, zero `lean_uint64_mul`/`div`/`mod`/`complement`, zero changes to `include/lean/lean.h`, **zero new C externs**) VoIP phone engine riding directly over 802.3/IPv4/UDP on Google Pixel 9 Pro XL (`komodo`):
- **ITU-T G.711 µ-law Codec & 8 kHz Tone/DTMF Synthesizer** (`silo_sip_ulaw_encode`, `silo_sip_ulaw_decode`, `silo_sip_synth_pcm_sample`): bit-exact 14-bit linear PCM <-> 8-bit µ-law across all 256 codes + quarter-wave sine LUT for `0=440Hz`, `1=880Hz`, `2=ringback 440+480Hz`, `3=silence`, and all 12 dual-tone DTMF ASCII digits (`'0'..'9'`, `'*'`, `'#'` — note `'5'` is `0x35u`, NOT `5u`!).
- **RFC 3261 SIP + RFC 4566 SDP Client (`UDP 5060 -> 5060` or custom `<dstPort>`)**:
  - `silo_sip_build_invite` / `silo_sip_build_invite_port`: complete 802.3 + IPv4 + UDP + `INVITE sip:<num>@<dstIp>[:<dstPort>] SIP/2.0` + SDP (`m=audio 5062 RTP/AVP 0`, `a=rtpmap:0 PCMU/8000`) (`<= 512 B` worst-case @ 5060; `<= 524 B` worst-case for 5-digit custom ports).
  - `silo_sip_build_ack_or_bye` / `silo_sip_build_ack_or_bye_port`: complete `SIP ACK` (`isBye=0`) or `SIP BYE` (`isBye=1`) with distinct RFC 3261 `Via` branch suffixes (`callIdLo16`, `^0xACE0`, `^0xBEEF`).
  - `silo_sip_parse_response`: validates IPv4 + UDP checksums & bounds, parses `SIP/2.0 NNN` (`100..699`, e.g. `100`, `180`, `200`, `401`, `407`, `486`, `487`, `603`) OR incoming remote `BYE` + SDP `m=audio <rtpPort>`.
- **RFC 1321 MD5 + RFC 2617 Digest Auth + `REGISTER` + Auth `INVITE`** (5 new exports, zero heap allocs, zero `.bss` added):
  - `silo_sip_md5`: streaming multi-block MD5 over `rx_buf[0..inLen-1]` (`inLen <= 1024`), outputs 16 B raw (`tx[0..15]`) + 32 B lowercase hex (`tx[16..47]`), wipes scratch (`tx[1520..1599]`).
  - `silo_sip_build_digest_auth`: computes `HA1 = MD5(user:realm:pass)`, `HA2 = MD5(method:uri)`, `response = MD5(HA1:nonce:HA2)` into `tx[0..31]`, wipes scratch (`tx[1424..1599]`).
  - `silo_sip_parse_auth_challenge`: validates IPv4+UDP checksums and `401`/`407` status, parses `WWW-Authenticate:` / `Proxy-Authenticate:` `realm="..."` (`tx[0..realmLen-1]`) and `nonce="..."` (`tx[64..64+nonceLen-1]`).
  - `silo_sip_build_register`: full `REGISTER sip:<domain>[:<port>] SIP/2.0` builder with optional `Authorization:` / `Proxy-Authorization:` Digest header, custom username/domain/port, `Expires`, distinct `Via` branches, and scratch wipe.
  - `silo_sip_build_invite_auth`: full authenticated `INVITE sip:<num>@<domain>[:<port>] SIP/2.0` + SDP builder with optional `Authorization:` / `Proxy-Authorization:` Digest header, custom username/domain/port, CRLF/quote sanitization, and scratch wipe.
- **RFC 3550 RTP G.711 µ-law PCMU Voice Engine (`UDP 5062 <-> remoteRtpPort`, `214 B` = 20 ms @ 8 kHz)**:
  - `silo_sip_build_rtp_pcmu`: continuous cross-packet tone phase (`mulU16Mod ts step`, zero `lean_uint64_mul`).
  - `silo_sip_rtp_payload_offset`: returns byte offset of G.711 µ-law payload in `rx_buf` (typically `54`; skips CSRC & `X=1` extension, `0` on invalid).
  - `silo_sip_parse_rtp_pcmu`: validates `V=2, PT=0` RTP packets and returns `(1<<63) | (peakAmp<<48) | (payLen<<32) | (seq<<16) | ssrcLo16`.

---

## 1. Buffer Layouts (`g_net_rx_buf[1600]` & `g_net_tx_buf[1600]`)

### A. Input Parameter Block in `rx_buf[0..303]` (for Digest / `REGISTER` / `INVITE` auth)

| Offset | Max Len | Field | Sanitization / Notes |
|---:|---:|---|---|
| `0..31` | `32 B` | `num` | Dialed number or extension (defaults to `"100"` if `numLen == 0`; allows `[A-Za-z0-9+\-._*#]`) |
| `32..63` | `32 B` | `user` | SIP username / auth ID (fallback `'s'` in `From:`/`Contact:` if `userLen == 0`) |
| `64..127` | `64 B` | `domain` | Registrar hostname or dotted IPv4 (fallback dotted `dstIp` if `domLen == 0`; allows `[A-Za-z0-9.\-]`) |
| `128..175` | `48 B` | `pass` | Raw SIP password from Vault slot `15` (hashed verbatim, never echoed in headers; caller must zeroize `rx_buf` after call!) |
| `176..239` | `64 B` | `realm` | From `401`/`407` challenge (`0x20..0x7E` excluding `"` / `\r` / `\n`) |
| `240..303` | `64 B` | `nonce` | From `401`/`407` challenge (`0x20..0x7E` excluding `"` / `\r` / `\n`) |

### B. `lens64` Bit-Packing (used by `silo_sip_build_digest_auth`, `silo_sip_build_register`, `silo_sip_build_invite_auth`)

`[7:0]=numLen | [15:8]=userLen | [23:16]=domLen | [31:24]=passLen | [39:32]=realmLen | [47:40]=nonceLen | [48]=isProxy (0=Authorization, 1=Proxy-Authorization) | [49]=includeAuth`

### C. Internal Scratch in `tx_buf[1424..1599]` (Wiped to `0x00` Before Return)

- `tx_buf[1424..1455]`: `HA1` hex (32 B)
- `tx_buf[1456..1487]`: `HA2` hex (32 B)
- `tx_buf[1488..1519]`: Digest `response` hex (32 B)
- `tx_buf[1520..1535]`: MD5 state `A, B, C, D` (16 B LE u32)
- `tx_buf[1536..1599]`: MD5 64-byte block buffer
- Output frame limit enforced strictly at `<= 1420 B` (`sipTxFrameMax`), never colliding with scratch or MTU `1518 B`.

---

## 2. Locked Vault Slot Allocation (`SiloSecretStore.lean`, 16 slots `0..15`, 48 B max each)

Agreed across `@beeper-v3`, `@phone-sip`, and `@integrator` (zero `SiloSecretStore.lean` edits needed):

| Slot | Label | Owner | Contents |
|---:|---|---|---|
| `0`, `14` | `beeper_tok` / `beeper_tok2` | Beeper | OAuth token bytes `0..47` and `48..95` |
| `1` | `beeper_host` | Beeper | LAN `ip:port` |
| `2/3, 8/9, 10/11, 12/13` | `wifi_ssid*` / `wifi_psk*` | Wi-Fi | 4 saved Wi-Fi profiles |
| `4` | `cam_cfg` | Camera | Camera preferences |
| `5` | `sip_host` | SIP Phone | `A.B.C.D[:PORT]` or `hostname[:PORT]` (default port `5060`; e.g., `atlanta.voip.ms:5060` or `sip.telnyx.com`) |
| `6` | `beeper_pub` | Beeper v3 | Public HTTPS hostname[:port] (`<= 48 B`) |
| `7` | `beeper_pin` | Beeper v3 | 32 B raw leaf SPKI SHA-256 TLS 1.3 pin |
| `15` | `sip_auth` | SIP Phone | `user:password` (`<= 48 B`, split at first `':'`; optional — omit slot `15` for unauthenticated LAN echo testing) |

---

## 3. Verification Log (2026-12-14)

- **`lean4-stack-v4 -c` + freestanding AArch64 `clang`** (`-Os -fpie -mstrict-align -ffunction-sections -fdata-sections -DNDEBUG -Werror=implicit-function-declaration -w`): **0 errors, 0 warnings**.
- **All 8 kernel-checked `decide` proof bundles PASS:**
  1. `g711_ulaw_and_synth_verified`
  2. `sip_sdp_packing_and_lengths_verified`
  3. `rtp_pcmu_framing_and_checksum_verified`
  4. `dial_sanitizer_and_hex_verified`
  5. `rtp_phase_continuity_and_port_verified`
  6. `md5_rfc1321_and_rfc2617_kat_verified` — kernel `Prop` proof (0 runtime C code emitted!) checking **`MD5("")`**, **`MD5("abc")`**, and **RFC 2617 Section 3.5** (`HA1 = 939e7578ed9e3c518a452acee763bce9`, `HA2 = 39aff3a2bab6126f332b942af96d3366`, 100-byte 2-block `MD5(HA1:nonce:HA2) = 670fd8c2df070c60b045671b8b24ff02`) directly against the exported `md5Step`, `md5MsgIdx`, `md5Shift`, `md5Const`, `md5IvA..D`!
  7. (Combined with #6 above in `md5KatProp`.)
  8. `sip_auth_packing_and_sanitizers_verified` — `packAuthChallengeResult`, `packSipAuthLens`, sanitizer CRLF/quote rejection, non-overlapping scratch bounds.
- **Freestanding AArch64 `build/ld.lld -pie -nostdlib --no-dynamic-linker --gc-sections`:**
  - **ELF total:** `43,360 B` (`42.3 KiB`); **`.text` = `25,752 B` (`0x6498`)**, **`.rodata` = `816 B` (`0x330`)**, **`.bss` = `9 B`** (unchanged pre-existing `parseSipResponse___closed__0`; 0 `.bss` added!).
  - **`UNDEF = 0`**, **0 `lean_*` runtime symbols in ELF**, only `el2_net_rx_read8`, `el2_net_tx_read8`, `el2_net_tx_write8` imported!
  - **Zero-alloc export body scan:** **16/16** `LEAN_EXPORT silo_sip_*` bodies have **0** `lean_alloc_`/`lean_dec_`/`lean_inc_`/`lean_mk_string`/`lean_nat_`/`lean_int_`/`lean_uint64_mul`/`lean_uint64_div`/`lean_uint64_mod`/`lean_uint64_complement`/`lean_uint32_dec_le`/`lean_uint32_add`/`lean_apply_`/`lean_array_` calls.
  - Note: new function sizes: `computeSipDigestToScratch` `628 B`, `parse_auth_challenge` `908 B`, `build_register` `1,584 B`, `build_invite_auth` `1,844 B`.
- **`python3 drivers/phone/sip_gateway.py --self-test`:** **12/12 PASS** (G.711 symmetry/accuracy, RFC 1321 MD5 + RFC 2617 Digest KAT + constant-time `verify_digest_auth` negative tests, unauth `INVITE -> 100/180/200 (<=512B Eth) -> ACK`, 10× RTP PCMU echo, idempotent `BYE -> 200`, `OPTIONS` + `INVITE` retransmit + `CANCEL -> 200/487`, paced `--mode tone`, `REGISTER -> 401 -> wrong-pass 401 -> authed REGISTER -> 200 OK`, `INVITE -> 401 Authorization -> 100/180/200 -> ACK -> RTP -> BYE`, `INVITE -> 407 Proxy-Authorization -> 100/180/200 -> ACK -> RTP -> BYE`, `--greeting-ms` burst, and bidirectional `--mode bridge` relay — fixing a real loopback bug where `bridge_peer` sharing `127.0.0.1` triggered symmetric RTP overwrite!).
- **Compiled `SiloSipPhone.c` host `.dylib` <-> `SiloSipEchoServer` E2E:** **6/6 PASS**:
  - `silo_sip_md5` bit-exact `hashlib.md5` parity across 11 block-boundary lengths (`0, 1, 3, 55, 56, 63, 64, 65, 100, 128, 255`) + scratch wipe.
  - `silo_sip_build_digest_auth` parity across `INVITE`/`REGISTER`, custom port `5080`, domain vs dotted IPv4, special chars in password (`P@ss:w0rd!#9`, `s3cr3t$!`), + scratch wipe.
  - G.711 256-code parity + legacy `INVITE` `worst5060 = 512 B <= 512 B`.
  - Full `401` (`Authorization:`) AND `407` (`Proxy-Authorization:`) E2E: `REGISTER -> 401/407 (corrupt UDP csum rejected) -> authed REGISTER -> 200 OK`, `INVITE -> 401/407 -> authed INVITE -> 100/180/200 -> ACK -> RTP echo -> BYE -> 200` (`401`: `REG=534 B`, `INV=687 B`; `407`: `REG=540 B`, `INV=693 B`).
  - CRLF & quote injection sanitization verified.

---

## 4. Exact C Extern Prototypes (`pixel_main.c` — 0 New C Externs)

```c
/* Existing 11 exports (ABI-identical) */
extern uint32_t silo_sip_ulaw_encode(uint32_t pcm16);
extern uint32_t silo_sip_ulaw_decode(uint32_t ulaw);
extern uint32_t silo_sip_synth_pcm_sample(uint32_t phase, uint32_t freqStep);
extern uint64_t silo_sip_build_invite(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                      uint32_t dstMacHi16, uint32_t dstMacLo32,
                                      uint32_t srcIp, uint32_t dstIp,
                                      uint32_t callId, uint32_t cseq, uint32_t numLen);
extern uint64_t silo_sip_build_invite_port(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                           uint32_t dstMacHi16, uint32_t dstMacLo32,
                                           uint32_t srcIp, uint32_t dstIp, uint32_t dstPort,
                                           uint32_t callId, uint32_t cseq, uint32_t numLen);
extern uint64_t silo_sip_build_ack_or_bye(uint32_t isBye,
                                          uint32_t srcMacHi16, uint32_t srcMacLo32,
                                          uint32_t dstMacHi16, uint32_t dstMacLo32,
                                          uint32_t srcIp, uint32_t dstIp,
                                          uint32_t callId, uint32_t cseq, uint32_t numLen);
extern uint64_t silo_sip_build_ack_or_bye_port(uint32_t isBye,
                                               uint32_t srcMacHi16, uint32_t srcMacLo32,
                                               uint32_t dstMacHi16, uint32_t dstMacLo32,
                                               uint32_t srcIp, uint32_t dstIp, uint32_t dstPort,
                                               uint32_t callId, uint32_t cseq, uint32_t numLen);
extern uint64_t silo_sip_parse_response(uint32_t ethLen, uint32_t expectedCallId);
extern uint64_t silo_sip_build_rtp_pcmu(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                        uint32_t dstMacHi16, uint32_t dstMacLo32,
                                        uint32_t srcIp, uint32_t dstIp, uint32_t dstPort,
                                        uint32_t seq, uint32_t ts, uint32_t ssrc, uint32_t toneCode);
extern uint32_t silo_sip_rtp_payload_offset(uint32_t ethLen);
extern uint64_t silo_sip_parse_rtp_pcmu(uint32_t ethLen, uint32_t expectedDstPort);

/* New 5 exports (RFC 1321 MD5 + RFC 2617 Digest Auth + REGISTER + Auth INVITE) */
extern uint32_t silo_sip_md5(uint32_t inLen);
extern uint32_t silo_sip_build_digest_auth(uint32_t methodKind, uint32_t dstIp, uint32_t dstPort, uint64_t lens64);
extern uint64_t silo_sip_parse_auth_challenge(uint32_t ethLen);
extern uint64_t silo_sip_build_register(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                        uint32_t dstMacHi16, uint32_t dstMacLo32,
                                        uint32_t srcIp, uint32_t dstIp, uint32_t dstPort,
                                        uint32_t callId, uint32_t cseq, uint32_t expires, uint64_t lens64);
extern uint64_t silo_sip_build_invite_auth(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                           uint32_t dstMacHi16, uint32_t dstMacLo32,
                                           uint32_t srcIp, uint32_t dstIp, uint32_t dstPort,
                                           uint32_t callId, uint32_t cseq, uint64_t lens64);
```

---

## 5. `pixel_main.c` Wiring Spec (Digest Auth, `REGISTER`, Vault Slot `15`, Dynamic DNS)

Current `pixel_main.c` (`51febfe`) already has the earlier base SIP fixes applied (`g_sip_server_port`, `silo_sip_build_invite_port`, `silo_sip_build_ack_or_bye_port`, `bg_eth[1536]`, `0x35u` DTMF `'5'`, 10 s timeout, `g_call_elapsed_sec`, `g_call_rx_pcm[160]`, slot `5` loading at `14159-14184`). Add the following for **PSTN trunks & Digest Auth**:

1. **Declare the 5 new externs** above (`silo_sip_md5`, `silo_sip_build_digest_auth`, `silo_sip_parse_auth_challenge`, `silo_sip_build_register`, `silo_sip_build_invite_auth`) and **`@tls-tunnel`'s dynamic DNS builder** from `drivers/wifi/SiloWifiNet.lean`:
   ```c
   extern uint64_t silo_wifinet_build_dns_query_rx(
       uint32_t srcMacHi16, uint32_t srcMacLo32,
       uint32_t dstMacHi16, uint32_t dstMacLo32,
       uint32_t srcIp, uint32_t dnsIp,
       uint32_t txId, uint32_t hostLen);
   ```
   (`silo_wifinet_parse_dns_reply` is unchanged.)

2. **Add SIP auth + domain + registration state** (near `g_sip_server_ip`):
   - `static char g_sip_domain[65]; static uint32_t g_sip_domain_len = 0u;`
   - `static char g_sip_user[33];   static uint32_t g_sip_user_len = 0u;`
   - `static uint8_t g_sip_pass[49]; static uint32_t g_sip_pass_len = 0u;` (wipe with `silo_zero_volatile` on Vault lock!)
   - `static uint32_t g_sip_auth_retried = 0u;` (`0` on initial `INVITE`/`REGISTER`, `1` after retrying `401`/`407` so wrong creds fail cleanly instead of looping!)
   - `static uint32_t g_sip_reg_state = 0u; static uint32_t g_sip_reg_cid = 0u; static uint32_t g_sip_reg_cseq = 0u;`
   - `static uint32_t g_sip_call_cseq = 1u;` (pass `g_sip_call_cseq` to `ACK`/`BYE` when needed; note `sip_gateway.py` matches `Call-ID`).

3. **Vault slot `5` (`sip_host`) + slot `15` (`sip_auth`) loading** (update `vault_default_slot_label()` slot `15` label `"secret_15"` -> `"sip_auth"` and `sip_load_host_from_vault()` at `14159`):
   - In slot `5`: accept either `A.B.C.D[:PORT]` (IPv4 literal, `g_sip_domain_len = 0`) **or** `hostname[:PORT]` (e.g. `atlanta.voip.ms:5060`, store hostname in `g_sip_domain[0..n-1]`, default `g_sip_server_port = 5060u`, set `g_sip_server_ip = 0u` until DNS resolves).
   - In slot `15` (`sip_auth`): read `<= 48 B`, split at first `':'` into `g_sip_user` (`1..32 B`) and `g_sip_pass` (`1..48 B`); zeroize temp stack buffer with `silo_zero_volatile`. Clear `g_sip_pass` on Vault lock.

4. **Dynamic DNS resolution over Wi-Fi & LTE** (when `g_sip_domain_len > 0 && g_sip_server_ip == 0u`):
   - Copy `g_sip_domain[0..g_sip_domain_len-1]` into `g_net_rx_buf[0..]`.
   - Call `uint64_t qlen = silo_wifinet_build_dns_query_rx(smhi, smlo, gmhi, gmlo, src_ip, dns_ip, tx_id, g_sip_domain_len);`.
   - **Wi-Fi:** transmit `g_net_tx_buf[0..qlen-1]` via `wifi_flow_tx_eth_frame`.
   - **LTE (`rmnet` raw IPv4):** transmit `g_net_tx_buf[14..qlen-1]` via `PKTPROC` UL (and prepend a dummy 14 B Eth header before passing the IPv4 DNS reply into `silo_wifinet_parse_dns_reply`).
   - On `(dr >> 63) == 1`, store `g_sip_server_ip = (uint32_t)(dr & 0xFFFFFFFFULL)`. Reset `g_sip_server_mac_hi/lo = 0` so LAN ARP runs if needed (on LTE `use_cell`, route via `rmnet` directly).

5. **Helper `sip_stage_auth_rx(num, nlen, realm, rlen, nonce, nclen)` + `lens64`:**
   - Zero `g_net_rx_buf[0..303]`, copy `num->0`, `g_sip_user->32`, `g_sip_domain->64`, `g_sip_pass->128`, `realm->176`, `nonce->240`.
   - Return `nlen | (g_sip_user_len << 8) | (g_sip_domain_len << 16) | (g_sip_pass_len << 24) | (rlen << 32) | (nclen << 40) | (is_proxy << 48) | (inc_auth << 49)`.
   - Zero `g_net_rx_buf[128..175]` immediately after `silo_sip_build_register` / `silo_sip_build_invite_auth` returns!

6. **Handle `401` / `407` in `wifi_poll_bg_udp_and_sip()` (`pixel_main.c:12184-12224`):**
   - For active `REGISTER` (`g_sip_reg_state == 1u`): match `g_sip_reg_cid`, on `401`/`407` (if `!g_sip_auth_retried && g_sip_user_len > 0 && g_sip_pass_len > 0`), call `silo_sip_parse_auth_challenge(rlen)`, read `realm = g_net_tx_buf[0..rlen-1]` and `nonce = g_net_tx_buf[64..64+nclen-1]` **into local stack buffers** before calling `silo_sip_build_register` (since `build_register` overwrites `g_net_tx_buf`!), increment `g_sip_reg_cseq`, set `g_sip_auth_retried = 1u`, send frame, wipe `g_net_rx_buf[128..175]`. On `200`, set `g_sip_reg_state = 2u` (`REGISTERED`).
   - For active `INVITE` (`g_call_state == 1u || 2u`): on `st == 401u || st == 407u` (if `!g_sip_auth_retried && g_sip_user_len > 0 && g_sip_pass_len > 0`), parse challenge into local `realm[65]`/`nonce[65]`, call `silo_sip_build_invite_auth(..., ++g_sip_call_cseq, lens64)`, set `g_sip_auth_retried = 1u`, refresh `g_call_state_since_cnt`, send frame (`<= 1420 B`), wipe password bytes from `g_net_rx_buf[128..175]`, log `"SIP AUTH RETRY st=401|407\n"` (NEVER log password or auth header!). Otherwise fall through to existing `st >= 400u` reject path.
   - Use `silo_sip_build_invite_auth(..., includeAuth=0)` for initial `INVITE` when `g_sip_user_len > 0 || g_sip_domain_len > 0` (keeping `silo_sip_build_invite_port` when unconfigured for `<= 512 B` LAN echo).
   - **Note on strict trunks (`ACK`/`BYE`):** If a PSTN trunk rejects `ACK`/`BYE` whose `Request-URI` uses IP instead of hostname, route via `sip_gateway.py --trunk-host` (which rewrites URIs & adds `CSeq`/`branch` on `401`/`407`).

7. **Audio / Hardware Honesty:** `CS35L41` stays muted until `@audio-aoc` completes post-`AUTO-NET` Tensor G4 AoC bring-up (`aoc.bin` + Trusty `hwmgr.aoc`). Decoded `g_call_rx_pcm[160]` (`8 kHz` PCM16) + live OLED VU meter + `CS40L26A` LRA haptics work today. For native Google Fi VoLTE/IMS feasibility, see [VOLTE_IMS_NOTES.md](../modem/VOLTE_IMS_NOTES.md).

---

## 6. Running `sip_gateway.py`

```bash
# 1. Self-test (12/12 PASS, zero pip deps)
python3 drivers/phone/sip_gateway.py --self-test

# 2. Unauthenticated LAN echo server with 600 ms 440/660 Hz greeting burst on ACK
python3 drivers/phone/sip_gateway.py --echo-server \
  --bind <mac-lan-ip> --port 5060 --rtp-port 5062 \
  --greeting-ms 600 --pixel-ip <pixel-wifi-ip>

# 3. Authenticated echo server (RFC 2617 MD5 Digest on REGISTER + INVITE; 401 or 407)
SIP_PASSWORD='...' python3 drivers/phone/sip_gateway.py --echo-server \
  --bind <mac-lan-ip> --port 5060 --rtp-port 5062 \
  --require-auth --user alice --realm silo.local --auth-code 401

# 4. Continuous 440 Hz tone mode or raw UDP PCMU bridge mode
python3 drivers/phone/sip_gateway.py --echo-server \
  --bind <mac-lan-ip> --mode tone --tone-hz 440
python3 drivers/phone/sip_gateway.py --echo-server \
  --bind <mac-lan-ip> --mode bridge --bridge-peer <peer-ip>:<peer-port>

# 5. Optional PSTN SIP trunk proxy (VoIP.ms / Telnyx / Twilio; password via env ONLY)
SIP_PASSWORD='...' python3 drivers/phone/sip_gateway.py \
  --bind <mac-lan-ip> --trunk-host sip.example.net --trunk-user myuser
```
