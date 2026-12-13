# SiloSipPhone — Pure-Lean RFC 3261 SIP + SDP + RFC 3550 RTP (G.711 µ-law PCMU) VoIP Phone Over Untethered Wi-Fi 7

Pure Lean 4 (zero Linux, zero `Nat`/`Int`/`String` runtime symbols, zero heap allocations, zero floats, zero `lean_uint64_mul`, zero changes to `include/lean/lean.h`, **zero new C externs**) complete VoIP phone engine riding directly over untethered Wi-Fi 7 (`BCM4390` 802.3/IPv4/UDP) on Google Pixel 9 Pro XL (`komodo`):
- **ITU-T G.711 µ-law Codec & 8 kHz Tone/DTMF Synthesizer** (`silo_sip_ulaw_encode`, `silo_sip_ulaw_decode`, `silo_sip_synth_pcm_sample`): bit-exact 14-bit linear PCM <-> 8-bit µ-law across all 256 codes + quarter-wave sine LUT for 440 Hz/880 Hz voice test tones, US 440+480 Hz ringback, and all 12 dual-tone DTMF digits (`'0'..'9'`, `'*'`, `'#'`).
- **RFC 3261 SIP + RFC 4566 SDP Client (`UDP 5060 -> 5060`, guaranteed `<= 512 B`!)**:
  - `silo_sip_build_invite`: complete 802.3 + IPv4 + UDP + `INVITE sip:<num>@<dstIp> SIP/2.0` + SDP (`m=audio 5062 RTP/AVP 0`, `a=rtpmap:0 PCMU/8000`) with exact RFC 1071 IPv4 & RFC 768 UDP checksums (`~462 B` typical, `512 B` absolute worst-case with 15-char IPs + 16-digit number!).
  - `silo_sip_build_ack_or_bye`: complete 802.3 + IPv4 + UDP `SIP ACK` (`isBye=0`) or `SIP BYE` (`isBye=1`, `~283 B`).
  - `silo_sip_parse_response`: parses `SIP/2.0 NNN` (`100` Trying, `180` Ringing, `200` OK, `401`/`407` Auth, `486` Busy, `603` Decline) OR incoming remote `BYE` + SDP `m=audio <rtpPort>`.
- **RFC 3550 RTP G.711 µ-law PCMU Voice Engine (`UDP 5062 <-> remoteRtpPort`, `214 B` = 20 ms @ 8 kHz)**:
  - `silo_sip_build_rtp_pcmu`: builds `214 B` (`14 Eth + 20 IPv4 + 8 UDP + 12 RTP + 160 B PCMU`) frames.
  - `silo_sip_parse_rtp_pcmu`: validates incoming `V=2, PT=0` RTP packets and returns peak audio amplitude (`0..32767`) for the OLED voice VU meter.

---

## 1. Verification Summary

- **Lean Compiler:** `lean4-secret-handles` `-c` → **0 errors, 0 warnings**, all **4 kernel-checked `decide` proof bundles** pass:
  1. `g711_ulaw_and_synth_verified` (ITU-T G.711 µ-law `0 -> 0xFF -> 0`, sign symmetry, exact level round-trip, sine LUT peaks `±16384`, DTMF `'5'` step verification).
  2. `sip_sdp_packing_and_lengths_verified` (`100`/`180`/`200`/`486` status parsing, dotted-IPv4 & SDP `Content-Length`, `packSipRespResult` bit fields).
  3. `rtp_pcmu_framing_and_checksum_verified` (`214 B` frame geometry, IPv4 checksum `verify == 0`, `packRtpRxResult` non-overlapping fields).
  4. `dial_sanitizer_and_hex_verified` (dial-digit sanitizer & lowercase hex emitter).
- **Freestanding AArch64 Link-Audit (`ld64.lld -pie -nostdlib --gc-sections`):**
  - Linked all **8** exported `silo_sip_*` functions into an **18 KiB** standalone ARM64 PIE ELF using **ONLY the 3 existing buffer externs** (`el2_net_rx_read8`, `el2_net_tx_read8`, `el2_net_tx_write8`).
  - **0 forbidden symbols** (`Nat`/`Int`/`String`/`Array`/`alloc_object`/`lean_uint64_mul`/`lean_uint32_once`) in `.o`; **0 `lean_*` runtime symbols** in linked ELF; **0 `lean.h` changes**; **0 new C externs**.
- **`sip_gateway.py --self-test`:** **5/5 PASS** (G.711 µ-law, RFC 2617 Digest auth, live loopback `INVITE -> 100/180/200 -> ACK -> 10x RTP PCMU -> BYE -> 200 OK`).
- **Compiled Lean `.dylib` <-> Live `SiloSipEchoServer` Loopback Call:** **4/4 PASS** (bit-exact G.711 parity across all 256 codes, `462 B` INVITE `<= 512 B` & `512 B` worst-case, `100/180/200` SDP port extraction, `283 B` ACK, 10× `214 B` voice/DTMF/silence RTP PCMU echoed with `peak >= 10000`, `283 B` BYE -> `200 OK`).

---

## 2. Drop-In Integration Guide for `@integrator`

### A. `build_pixel.sh` (3 lines)
```bash
"$LEAN_UNIFIED" -c build/SiloSipPhone.c drivers/phone/SiloSipPhone.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloSipPhone.o build/SiloSipPhone.c
# Add build/SiloSipPhone.o to the $LD link command!
```

### B. `pixel_main.c` — Extern Prototypes (All 8 Exports, 0 New C Externs!)
```c
/* Exported from drivers/phone/SiloSipPhone.lean (reuses el2_net_rx_read8/tx_read8/tx_write8) */
extern uint32_t silo_sip_ulaw_encode(uint32_t pcm16);
extern uint32_t silo_sip_ulaw_decode(uint32_t ulaw);
extern uint32_t silo_sip_synth_pcm_sample(uint32_t phase, uint32_t freqStep);
extern uint64_t silo_sip_build_invite(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                      uint32_t dstMacHi16, uint32_t dstMacLo32,
                                      uint32_t srcIp, uint32_t dstIp,
                                      uint32_t callId, uint32_t cseq, uint32_t numLen);
extern uint64_t silo_sip_build_ack_or_bye(uint32_t isBye,
                                          uint32_t srcMacHi16, uint32_t srcMacLo32,
                                          uint32_t dstMacHi16, uint32_t dstMacLo32,
                                          uint32_t srcIp, uint32_t dstIp,
                                          uint32_t callId, uint32_t cseq, uint32_t numLen);
extern uint64_t silo_sip_parse_response(uint32_t ethLen, uint32_t expectedCallId);
extern uint64_t silo_sip_build_rtp_pcmu(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                        uint32_t dstMacHi16, uint32_t dstMacLo32,
                                        uint32_t srcIp, uint32_t dstIp, uint32_t dstPort,
                                        uint32_t seq, uint32_t ts, uint32_t ssrc, uint32_t toneCode);
extern uint64_t silo_sip_parse_rtp_pcmu(uint32_t ethLen, uint32_t expectedDstPort);
```

### C. Compact Drop-In `PHONE` Tab Call Flow Over Wi-Fi 7 (`pixel_main.c`)
```c
/* 1. Copy dialed number from PHONE keypad buffer into g_net_rx_buf[0..numLen-1], then send SIP INVITE: */
uint32_t inv_len = (uint32_t)silo_sip_build_invite(
    g_my_mac_hi, g_my_mac_lo, g_gw_mac_hi, g_gw_mac_lo,
    g_my_ip, g_sip_server_ip, g_call_id, 1u, num_len);
if (inv_len) wifi_tx_eth_frame(g_net_tx_buf, inv_len);

/* 2. On incoming Wi-Fi 7 RX frame in g_net_rx_buf[0..rx_len-1]: */
uint64_t sr = silo_sip_parse_response(rx_len, g_call_id);
if (sr >> 63) {
    uint32_t is_bye = (uint32_t)((sr >> 48) & 1u);
    uint32_t status = (uint32_t)((sr >> 32) & 0xFFFFu);
    uint32_t rtp_port = (uint32_t)(sr & 0xFFFFu);
    if (status == 200u) {
        g_remote_rtp_port = rtp_port ? rtp_port : 5062u;
        /* Copy dial number back to g_net_rx_buf[0..num_len-1], send SIP ACK: */
        uint32_t ack_len = (uint32_t)silo_sip_build_ack_or_bye(
            0u, g_my_mac_hi, g_my_mac_lo, g_gw_mac_hi, g_gw_mac_lo,
            g_my_ip, g_sip_server_ip, g_call_id, 1u, num_len);
        if (ack_len) wifi_tx_eth_frame(g_net_tx_buf, ack_len);
        g_call_active = 1u;
    } else if (is_bye) {
        g_call_active = 0u;
    }
}

/* 3. While g_call_active: every 20 ms send 214 B RTP PCMU frame + parse echoed RTP for OLED VU meter: */
uint32_t rtp_len = (uint32_t)silo_sip_build_rtp_pcmu(
    g_my_mac_hi, g_my_mac_lo, g_gw_mac_hi, g_gw_mac_lo,
    g_my_ip, g_sip_server_ip, g_remote_rtp_port, g_rtp_seq++, g_rtp_ts += 160u, 0x5110BEEFu, g_dtmf_tone);
if (rtp_len) wifi_tx_eth_frame(g_net_tx_buf, rtp_len);

uint64_t rr = silo_sip_parse_rtp_pcmu(rx_len, 5062u);
if (rr >> 63) {
    uint32_t peak_amp = (uint32_t)((rr >> 48) & 0x7FFFu); /* 0..32767 -> OLED VU bar! */
}

/* 4. On Hangup button: send SIP BYE (isBye = 1, cseq = 2): */
uint32_t bye_len = (uint32_t)silo_sip_build_ack_or_bye(
    1u, g_my_mac_hi, g_my_mac_lo, g_gw_mac_hi, g_gw_mac_lo,
    g_my_ip, g_sip_server_ip, g_call_id, 2u, num_len);
if (bye_len) wifi_tx_eth_frame(g_net_tx_buf, bye_len);
```

---

## 3. Running `sip_gateway.py` on macOS (Zero Pip Deps)

```bash
# 1. Run full loopback self-test
python3 drivers/phone/sip_gateway.py --self-test

# 2. Run live LAN/Wi-Fi 7 SIP + RTP PCMU voice echo server for Pixel 9 Pro XL
python3 drivers/phone/sip_gateway.py --echo-server --bind 0.0.0.0 --port 5060 --rtp-port 5062

# 3. Optional: bridge to a real PSTN SIP trunk (Twilio / VoIP.ms / Telnyx; password via env ONLY!)
SIP_PASSWORD='...' python3 drivers/phone/sip_gateway.py --trunk-host sip.example.net --trunk-user myuser
```
