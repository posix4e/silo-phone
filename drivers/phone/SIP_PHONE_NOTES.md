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

- **Incoming SIP Request Parser, Reply Builder & Live PCM16 RTP Helpers** (4 new exports, zero heap allocs, zero `.bss` added, zero new C externs):
  - `silo_sip_parse_incoming`: parses incoming `INVITE` (`1`), `CANCEL` (`2`), `BYE` (`3`), `ACK` (`4`) in `rx_buf[0..ethLen-1]` (validates IPv4+UDP checksums, extracts `Via`/`From`/`To`/`Call-ID`, packed 15-digit caller BCD matching `SiloCallUi`, `CSeq`, src IP/port, SDP `m=audio <rtpPort>`, and `callId32` into `tx_buf[1024..1423]`).
  - `silo_sip_build_incoming_reply`: builds `180 Ringing`, `200 OK` (+ `Contact:` + SDP `m=audio 5062 RTP/AVP 0` for `INVITE`), `486 Busy Here`, `487 Request Terminated` (always `CSeq: <n> INVITE`), `603 Decline`, or `200 OK` to `CANCEL`/`BYE` into `tx_buf[0..1023]` without modifying `tx_buf[1024..1423]`.
  - `silo_sip_build_rtp_pcm_buf`: encodes up to 160 signed 16-bit LE PCM samples staged in `rx_buf[0..sampleCount*2-1]` (AoC `DMIC` capture) into a `214 B` RFC 3550 RTP G.711 µ-law PCMU frame in `tx_buf[0..213]` (pads short buffers with `0xFF` silence).
  - `silo_sip_decode_rtp_pcm_buf`: decodes incoming RTP PCMU payload in `rx_buf[0..ethLen-1]` into up to 160 signed 16-bit LE PCM samples written to `tx_buf[0..count*2-1]` (for AoC `CS35L41` playback; returns sample count `0..160`).
- **`SiloCallUi.lean` Incoming Call State (`stateIncoming = 5`)**:
  - `silo_call_ui_hit_test_state(callState, x, y)`: returns `4` (`ANSWER`), `5` (`DECLINE`), or `0xFF` when `callState == 5`; delegates to existing `silo_call_ui_hit_test(x, y)` otherwise (100% ABI-compatible).
  - `silo_call_ui_btn_bounds(0..5)` and `silo_call_ui_draw_btn(0..5, pressed, active)` extended for `4=ANSWER` (`690, 1960, 606, 680`, emerald `#065F46` w/ white `6.50:1`, pressed `#00FF9C` w/ `#061019` `14.40:1`) and `5=DECLINE` (`48, 1960, 606, 680`, crimson `#B91C2C` w/ white `5.44:1`, pressed `#FF4D5E` w/ `#061019` `5.91:1`), strictly inside Shell `[276, 2732)` above dock `y = 2740`.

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

- `tx_buf[1024..1423]`: **Incoming SIP context block (`400 B`)** — strictly disjoint from `silo_sip_build_incoming_reply` output (`tx_buf[0..1023]`), `build_rtp_pcm_buf` (`0..213`), `decode_rtp_pcm_buf` (`0..319`), and Digest scratch (`1424..1599`):
  - `1024..1119` (`96 B`): `Via` value (`len` at `1416`)
  - `1120..1215` (`96 B`): `From` value (`len` at `1417`)
  - `1216..1311` (`96 B`): `To` value (`len` at `1418`)
  - `1312..1375` (`64 B`): `Call-ID` value (`len` at `1419`)
  - `1376..1383` (`8 B`): Caller packed 15-digit BCD (BE `uint64_t`, exact `SiloCallUi` `dialBuf` format)
  - `1384..1399` (`16 B`): Raw caller digits ASCII (0-padded, `0..15` chars; `len` at `1420`)
  - `1400..1403` (`4 B`): `CSeq` number (BE `uint32_t`)
  - `1404..1407` (`4 B`): Source IPv4 (BE `uint32_t`)
  - `1408..1409` (`2 B`): Source UDP port (BE `uint16_t`)
  - `1410..1411` (`2 B`): SDP `m=audio <rtpPort>` (BE `uint16_t`, `0` if absent)
  - `1412..1415` (`4 B`): `callId32` (BE `uint32_t`: leading 8 hex chars or XOR-rot hash)
  - `1416..1423` (`8 B`): `viaLen`, `fromLen`, `toLen`, `callIdLen`, `callerDigitsLen`, `methodKind` (`1=INVITE, 2=CANCEL, 3=BYE, 4=ACK`), `flags` (`bit0=fromHasPlus, bit1=toHasTag, bit2=hasSdp`), `reserved (0)`.
- `tx_buf[1424..1455]`: `HA1` hex (32 B)
- `tx_buf[1456..1487]`: `HA2` hex (32 B)
- `tx_buf[1488..1519]`: Digest `response` hex (32 B)
- `tx_buf[1520..1535]`: MD5 state `A, B, C, D` (16 B LE u32)
- `tx_buf[1536..1599]`: MD5 64-byte block buffer
- Output frame limit enforced strictly at `<= 1420 B` (`sipTxFrameMax`), never colliding with scratch or MTU `1518 B` (and `<= 1024 B` for `silo_sip_build_incoming_reply`).

### D. Return Packing for `silo_sip_parse_incoming(ethLen)`

`[63]=ok (1) | [62:56]=methodKind (1=INVITE, 2=CANCEL, 3=BYE, 4=ACK) | [55:48]=callerDigitsLen (0..15) | [47:32]=cseqLo16 | [31:16]=sdpRtpPort | [15:0]=srcUdpPort` (`0` if invalid/unsupported/header overflow).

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

## 3. Verification Log (Wave 7 — 2026-12-15)

- **`lean4-stack-v4 -c` + freestanding AArch64 `clang`** (`-Os -fpie -mstrict-align -ffunction-sections -fdata-sections -DNDEBUG -w`): **0 errors, 0 warnings** for both `SiloSipPhone.lean` and `SiloCallUi.lean`.
- **Kernel-checked `decide` proof bundles:**
  - `SiloSipPhone.lean` (**9/9 PASS**, adding `sip_incoming_packing_and_bcd_verified` covering `tx_buf` disjoint layout, `packIncomingResult`, `isValidSipHdrChar`, `asciiToBcdNibble`, `hexNibbleVal`).
  - `SiloCallUi.lean` (**ALL PASS**, including `call_all_buttons_in_shell_bounds` over `Fin 6`, `call_buttons_never_overlap` over `Fin 4`, `incoming_buttons_never_overlap`, `incoming_centers_and_corners_hit_exact`, and kernel `Prop` `incoming_wcag_contrast_ge_4_5`!).
- **Freestanding AArch64 `ld.lld -pie -nostdlib --no-dynamic-linker --gc-sections`:**
  - `SiloSipPhone.elf`: **`54,944 B` (`53.7 KiB`)**, `.text = 34,024 B`, `.rodata = 532 B`, **`.bss = 9 B`** (**0 B `.bss` added**), **`UNDEF = 0`**, **0 `lean_*` runtime symbols**, **20/20** `silo_sip_*` exports pass zero-alloc body scan.
  - `SiloCallUi.elf`: **`12,872 B` (`12.6 KiB`)**, `.text = 8,560 B`, `.rodata = 12 B`, **`.bss = 0 B`**, **`UNDEF = 0`**, **0 `lean_*` runtime symbols**, **5/5** `silo_call_ui_*` exports pass zero-alloc body scan.
- **`python3 drivers/phone/sip_gateway.py --self-test`:** **22/22 PASS** (all 16 prior tests + `--print-twiml-bin` exact 4-line XML, unified outbound trunk + inbound Twilio SIP Domain `401` `REGISTER` + CRLF/OPTIONS NAT keepalive, Pixel `REGISTER` `<= 512 B` + `Expires: 0` deregister + `480`, inbound Twilio `INVITE -> Pixel <= 512 B INVITE -> 180 -> 200 -> ACK -> bidir RTP -> BYE`, inbound `407` `REGISTER` + Pixel `486`/`603` Decline + ACK + Twilio `CANCEL -> 200/487`, and `CallBridgeRouter` directory/prefix routing + `inject_inbound_call` + bidir RTP + hangup).
- **Compiled host `.dylib` (`SiloSipPhone.c` + `SiloCallUi.c`) E2E <-> `sip_gateway.py`:** **6/6 PASS** (`md5` parity + scratch wipe, outbound `407` Digest `REGISTER`+`INVITE -> 100/180/200 -> ACK -> RTP -> BYE`, incoming `INVITE -> 180 -> 200 -> ACK -> PCM16 build/decode RTP <-> -> BYE` with `tx_buf[1024..1423]` preservation verified, incoming `486 Busy Here` + ACK, incoming Twilio `CANCEL -> 200(CANCEL)/487(INVITE)`, and `SiloCallUi` `stateIncoming=5` bounds `276..2731` + hit-testing).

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

/* Wave 7 exports (Incoming SIP request parser, reply builder & live PCM16 RTP buffers) */
extern uint64_t silo_sip_parse_incoming(uint32_t ethLen);
extern uint64_t silo_sip_build_incoming_reply(uint32_t replyCode,
                                              uint32_t srcMacHi16, uint32_t srcMacLo32,
                                              uint32_t dstMacHi16, uint32_t dstMacLo32,
                                              uint32_t srcIp, uint32_t dstIp,
                                              uint32_t dstPort, uint32_t toTag16);
extern uint64_t silo_sip_build_rtp_pcm_buf(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                           uint32_t dstMacHi16, uint32_t dstMacLo32,
                                           uint32_t srcIp, uint32_t dstIp, uint32_t dstPort,
                                           uint32_t seq, uint32_t ts, uint32_t ssrc,
                                           uint32_t sampleCount);
extern uint32_t silo_sip_decode_rtp_pcm_buf(uint32_t ethLen);

/* SiloCallUi Wave 7 export (stateIncoming = 5; 4 = ANSWER, 5 = DECLINE, 0xFF = miss) */
extern uint32_t silo_call_ui_hit_test_state(uint32_t callState, uint32_t x, uint32_t y);
/* Existing SiloCallUi exports (extended for btnId 4..5 and callState == 5):
 *   silo_call_ui_hit_test(x, y)            -- unchanged (0..3 or 0xFF)
 *   silo_call_ui_btn_bounds(btnId)         -- now supports 0..5
 *   silo_call_ui_draw_btn(btnId, p, act)   -- now supports 0..5
 *   silo_call_ui_draw(callState, ...)      -- callState == 5 renders INCOMING CALL + ANSWER/DECLINE
 */
```

### Wave 7 `pixel_main.c` Incoming Call Wiring Checklist (`@integrator`)

1. **Periodic Pixel `REGISTER` (~45 s):** When Wi-Fi 7 is up and `g_sip_server_ip != 0u`, send `silo_sip_build_register(..., expires=120, ...)` every ~45 s so `sip_gateway.py` keeps the Pixel LAN `(ip, 5060)` fresh in `pixel_registrations`.
2. **Incoming `INVITE` / `CANCEL` / `BYE` / `ACK` in `wifi_poll_bg_udp_and_sip()`:**
   - Copy incoming UDP-5060 frame to `g_net_rx_buf[0..rlen-1]` and call `uint64_t inc = silo_sip_parse_incoming(rlen);` when `silo_sip_parse_response` returns `0`.
   - Decode `mk = (inc >> 56) & 0x7F`, `digLen = (inc >> 48) & 0xFF`, `sdpRtpPort = (inc >> 16) & 0xFFFF`, `srcPort = inc & 0xFFFF`.
   - On `mk == 1` (`INVITE`): if idle (`g_call_state == 0` or `4`), `memcpy(g_sip_inc_ctx, g_net_tx_buf + 1024, 400)`, read caller BCD from `g_sip_inc_ctx[1376-1024]` (BE `uint64_t`), `g_dial_len = digLen`, save `g_call_remote_rtp_port = sdpRtpPort`, `g_call_state = 5u` (`INCOMING`), immediately reply `silo_sip_build_incoming_reply(180u, ..., toTag16)`, trigger `CS40L26A` haptic ring pulse, redraw `silo_call_ui_draw(5u, ...)`. (If already in a call, reply `486u`.)
   - On `mk == 2` (`CANCEL`) while `g_call_state == 5u`: send `silo_sip_build_incoming_reply(200u, ...)` (`CSeq: <n> CANCEL`) AND `silo_sip_build_incoming_reply(487u, ...)` (`CSeq: <n> INVITE`), return to `g_call_state = 4u`.
   - On `mk == 3` (`BYE`): send `silo_sip_build_incoming_reply(200u, ...)` (`CSeq: <n> BYE`), end call cleanly (`g_call_state = 4u`).
   - On touch in `g_call_state == 5u`: call `uint32_t cb = silo_call_ui_hit_test_state(g_call_state, tx, ty);`:
     - `cb == 4u` (`ANSWER`): restore `g_sip_inc_ctx` to `g_net_tx_buf + 1024`, transmit `silo_sip_build_incoming_reply(200u, ..., toTag16)`, transition `g_call_state = 3u` (`IN CALL`) and start AoC <-> RTP PCM bridge!
     - `cb == 5u` (`DECLINE`): restore `g_sip_inc_ctx` to `g_net_tx_buf + 1024`, transmit `silo_sip_build_incoming_reply(486u, ..., toTag16)` (or `603u`), transition `g_call_state = 4u`.
3. **Live AoC PCM16 <-> RTP Bridge:**
   - **TX (AoC `DMIC` -> RTP):** stage 160 signed 16-bit LE PCM samples into `g_net_rx_buf[0..319]`, call `silo_sip_build_rtp_pcm_buf(..., 160u)` -> transmit `g_net_tx_buf[0..213]`.
   - **RX (RTP -> AoC `CS35L41`):** call `uint32_t n = silo_sip_decode_rtp_pcm_buf(rlen)` -> read `n` signed 16-bit LE PCM samples from `g_net_tx_buf[0..2*n-1]`.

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
# 1. Self-test (22/22 PASS, zero pip deps)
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

# 5. Unified outbound Elastic SIP Trunk + Option 2 inbound Twilio Voice SIP Domain (passwords via env ONLY)
SIP_PASSWORD='...' TWILIO_SIP_DOMAIN_PASSWORD='...' python3 drivers/phone/sip_gateway.py \
  --bind <mac-lan-ip> \
  --trunk-host example.pstn.twilio.com --trunk-user myuser --no-register \
  --inbound-sip-host example.sip.twilio.com --inbound-sip-user pixel_user \
  --nat-keepalive-sec 25

# 6. Print exact 4-line Twilio TwiML Bin XML for inbound <Dial><Sip> routing
python3 drivers/phone/sip_gateway.py --print-twiml-bin pixel_user example.sip.twilio.com
```
