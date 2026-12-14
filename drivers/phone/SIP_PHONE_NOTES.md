# SiloSipPhone — Pure-Lean RFC 3261 SIP + SDP + RFC 3550 RTP (G.711 µ-law PCMU) VoIP Phone Over Wi-Fi 7

Pure Lean 4 (zero Linux, zero `Nat`/`Int`/`String` runtime symbols, zero heap allocations, zero floats, zero `lean_uint64_mul`, zero changes to `include/lean/lean.h`, **zero new C externs**) VoIP phone engine riding directly over 802.3/IPv4/UDP on Google Pixel 9 Pro XL (`komodo`):
- **ITU-T G.711 µ-law Codec & 8 kHz Tone/DTMF Synthesizer** (`silo_sip_ulaw_encode`, `silo_sip_ulaw_decode`, `silo_sip_synth_pcm_sample`): bit-exact 14-bit linear PCM <-> 8-bit µ-law across all 256 codes + quarter-wave sine LUT for `0=440Hz`, `1=880Hz`, `2=ringback 440+480Hz`, `3=silence`, and all 12 dual-tone DTMF ASCII digits (`'0'..'9'`, `'*'`, `'#'` — note `'5'` is `0x35u`, NOT `5u`!).
- **RFC 3261 SIP + RFC 4566 SDP Client (`UDP 5060 -> 5060` or custom `<dstPort>`, `<= 512 B` @ 5060)**:
  - `silo_sip_build_invite` / `silo_sip_build_invite_port`: complete 802.3 + IPv4 + UDP + `INVITE sip:<num>@<dstIp>[:<dstPort>] SIP/2.0` + SDP (`m=audio 5062 RTP/AVP 0`, `a=rtpmap:0 PCMU/8000`) with exact RFC 1071 IPv4 & RFC 768 UDP checksums (`<= 512 B` worst-case @ 5060; `<= 524 B` worst-case for 5-digit custom ports).
  - `silo_sip_build_ack_or_bye` / `silo_sip_build_ack_or_bye_port`: complete 802.3 + IPv4 + UDP `SIP ACK` (`isBye=0`) or `SIP BYE` (`isBye=1`) with distinct RFC 3261 `Via` branch suffixes (`callIdLo16`, `^0xACE0`, `^0xBEEF`).
  - `silo_sip_parse_response`: validates IPv4 + UDP checksums & bounds, parses `SIP/2.0 NNN` (`100..699`, e.g. `100` Trying, `180` Ringing, `200` OK, `401`/`407` Auth, `486` Busy, `487` Terminated, `603` Decline) OR incoming remote `BYE` + SDP `m=audio <rtpPort>`.
- **RFC 3550 RTP G.711 µ-law PCMU Voice Engine (`UDP 5062 <-> remoteRtpPort`, `214 B` = 20 ms @ 8 kHz)**:
  - `silo_sip_build_rtp_pcmu`: builds `214 B` frames with **continuous cross-packet tone phase** (`mulU16Mod ts step`, zero `lean_uint64_mul`).
  - `silo_sip_rtp_payload_offset`: returns byte offset of G.711 µ-law payload in `rx_buf` (typically `54`; skips CSRC & RTP header extension `X=1`, `0` on invalid).
  - `silo_sip_parse_rtp_pcmu`: validates incoming `V=2, PT=0` RTP packets (IPv4 + UDP checksums, CSRC, `X=1` extension) and returns `(1<<63) | (peakAmp<<48) | (payLen<<32) | (seq<<16) | ssrcLo16`.

---

## 1. Fixes & Audit Summary (2026-12-14)

### A. `drivers/phone/SiloSipPhone.lean` (11 exports, 8 original ABI-exact + 3 new)
1. **Continuous RTP phase (`mulU16Mod`):** Replaced broken `initP1 := (seq & 0xFF) << 8` (which caused severe 20 ms boundary phase clicks) with unrolled 16-bit modular shift-add `ts * freqStep mod 65536` (zero `lean_uint64_mul`, zero `Nat`/heap allocs).
2. **Custom SIP destination port:** Added `silo_sip_build_invite_port` and `silo_sip_build_ack_or_bye_port` (`dstPort == 0` defaults to `5060`; omits `:5060` for default port so existing `5060` output stays `<= 512 B`).
3. **Distinct RFC 3261 `Via` branches:** `INVITE` uses `callId & 0xFFFF`, 2xx `ACK` uses `(callId ^ 0xACE0) & 0xFFFF`, `BYE` uses `(callId ^ 0xBEEF) & 0xFFFF`.
4. **Stricter RX validation:** `parseSipResponse` now enforces `ethHdrLen + ipTotalLen <= rlen`, `udpOff + udpLen <= ethHdrLen + ipTotalLen`, non-zero RFC 768 UDP checksum verification, and `100 <= status <= 699`. `parseRtpPcmu` now skips RTP `X=1` header extensions via shared `rtpResolvePayloadOff` (also exported as `silo_sip_rtp_payload_offset`).

### B. `drivers/phone/sip_gateway.py` (Zero pip deps)
1. **Thread safety & non-blocking ringing:** Added `self._lock` and replaced blocking `time.sleep(ring_ms)` inside `_sip_loop` with a cancellable `threading.Timer`.
2. **Full SIP lifecycle:** Added `OPTIONS -> 200 OK`, idempotent `INVITE` retransmit handling (`180` while ringing, `200`+SDP while answered), `CANCEL -> 200 OK + 487 Request Terminated`, and idempotent `BYE -> 200 OK` with per-call stats (`rtp_rx`, `rtp_tx`, `peak`, `jitter`).
3. **Compact responses (`<= 512 B` Eth):** `s=-`, `sip:s@...`, omitted `Contact:`/`To:`-tag on `100 Trying`, omitted `Contact:` on `BYE`/`CANCEL`. Verified in self-test test #3.
4. **RTP media modes:** `--mode echo` (default, symmetric RTP), `--mode tone --tone-hz 440` (paced 20 ms outbound PCMU sine wave), `--mode bridge --bridge-peer IP:PORT` (raw UDP PCMU relay), plus optional `--greeting-ms 600` (440/660 Hz confirmation burst on `ACK` so RX VU/packets light up even if Pixel TX is muted).
5. **Fixed `--pixel-ip` keepalive `Via:` header:** Uses routed LAN IP (`srv._local_ip_for(args.pixel_ip)`) instead of `0.0.0.0`.

### C. Hardware Audio & Cellular Honesty
- **`CS35L41` L/R speakers (`MASK=3`):** Online on `spi_19@0x111C0000`, currently held in safe standby mute (`PWR_CTRL1=0`, `AMP_DIG_VOL_CTRL=0xA678`). Per `drivers/audio/AUDIO_NOTES.md`, `CS35L41` has **no** standalone internal tone/sine generator (`DAC_PCM1_SRC` requires live AoC TDM `BCLK`/`FSYNC` or a loaded `.wmfw` DSP patch). Until AoC firmware (`aoc.bin` + Trusty API v5 `com.android.trusty.gsa.hwmgr.aoc` `START`) supplies live clocks, Silo **cannot** output audible PCMU audio through `CS35L41` bare-metal.
- **What works live today on `komodo`:**
  - Full Wi-Fi 7 SIP + RTP PCMU signaling & media (`INVITE -> 100/180/200 -> ACK -> 20 ms RTP -> BYE -> 200`).
  - Incoming RTP G.711 µ-law decoding via `silo_sip_rtp_payload_offset` + `silo_sip_ulaw_decode` into a PCM16 ring buffer (ready for `silo_mic_pcm_ring_write` once AoC DMA clocks run) + real peak amplitude OLED VU meter (`0..15`).
  - Tactile/buzz cues via `CS40L26A@0x43` LRA haptics (`ui_haptic_ring` / `ui_haptic_dtmf` / `SiloHaptics.silo_haptics_play_rom`) on `180 Ringing`, `200 OK` connected, and hangup/timeout.
- **Cellular-only calls:** `silo_modem_sit_build_dial` is never transmitted over `SMD1`, and Google Fi LTE requires VoLTE/IMS (not CS voice). Fail cleanly when no SIP server is configured instead of entering a stuck `DIALING` state.

---

## 2. Verification Log

- **`lean4-stack-v4 -c` + freestanding AArch64 `clang`** (`-Os -fpie -mstrict-align -DNDEBUG -Werror=implicit-function-declaration -w`): **0 errors, 0 warnings**; all **5** kernel-checked `decide` proof bundles pass:
  1. `g711_ulaw_and_synth_verified`
  2. `sip_sdp_packing_and_lengths_verified`
  3. `rtp_pcmu_framing_and_checksum_verified`
  4. `dial_sanitizer_and_hex_verified`
  5. `rtp_phase_continuity_and_port_verified` (new)
- **Zero-alloc export scan:** **11/11** `LEAN_EXPORT silo_sip_*` bodies have **0** `lean_alloc_ctor`/`lean_mk_string`/`lean_nat_`/`lean_uint32_dec_le`/`lean_uint32_add`/`lean_uint64_mul`/`lean_alloc_closure`/`lean_apply_` calls.
- **`build/ld.lld -pie -nostdlib --no-dynamic-linker --gc-sections`:** **20 KiB** standalone ARM64 PIE ELF, **0 undefined symbols**, **0 `lean_*` runtime symbols**, uses **only** `el2_net_rx_read8`, `el2_net_tx_read8`, `el2_net_tx_write8`.
- **`python3 drivers/phone/sip_gateway.py --self-test`:** **7/7 PASS** (G.711 symmetry/accuracy, RFC 2617 Digest, `INVITE -> 100/180/200 (<=512B Eth) -> ACK`, 10× RTP PCMU echo, idempotent `BYE -> 200`, `OPTIONS` + `INVITE` retransmit + `CANCEL -> 200/487`, paced `--mode tone` RTP PCMU).
- **Compiled `SiloSipPhone.c` host `.dylib` <-> `SiloSipEchoServer` E2E:** **5/5 PASS** (256-code decode + 479-sample encode bit-exact G.711 parity; `worst5060=512B`, `custom5080=503B`; custom-port full call with continuous phase `max_jump=6488` and distinct `ACK`/`BYE` `Via` branches; RTP `X=1` extension skip `offset=62`; corrupted UDP checksum & status `700` rejection).

---

## 3. Exact C Extern Prototypes (`pixel_main.c` — 0 New C Externs)

```c
/* Exported from drivers/phone/SiloSipPhone.lean (reuses el2_net_rx_read8/tx_read8/tx_write8) */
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
```

---

## 4. Exact `pixel_main.c` Integration Patch Spec (for `@integrator-3`)

1. **Add SIP port + call timer + RX PCM ring state** (near `g_sip_server_ip`, line `1549`, and `g_call_state`, line `10956`):
   - `static uint32_t g_sip_server_port = 5060u;`
   - `static uint64_t g_call_state_since_cnt = 0ULL;`
   - `static uint64_t g_call_last_rtp_tx = 0ULL;` (moved out of function static so reset per call)
   - `static uint64_t g_call_last_sec_cnt = 0ULL;`
   - `static uint32_t g_call_last_err = 0u;` (`0=ok, 1=no_sip_host, 2=arp_fail, 3=timeout, 4=remote_reject, 5=no_wifi_or_volte`)
   - `static int16_t  g_call_rx_pcm[160];` (latest decoded 20 ms PCM16 frame, ready for future AoC DMA playback via `silo_mic_pcm_ring_write`; CS35L41 stays muted until AoC TDM clocks are active)

2. **Fix Vault Slot 5 (`sip_host`) loading** (`pixel_main.c:13662-13673`):
   - Slot 5 is already named `"sip_host"` in `vault_default_slot_label()` (`pixel_main.c:9663`).
   - Do NOT rely on `settings_parse_host_port()` for default port — it unconditionally defaults to `23373u` (Beeper's port, line `13103`)!
   - Parse with `parse_ipv4_port_ascii(tmp, n, &sip, &sport)` first (handles `A.B.C.D:PORT`), else check no `':'` and parse with `settings_parse_host_port` + force `sport = 5060u`. Store `g_sip_server_port = sport ? sport : 5060u;` (and reset MAC to `0` so ARP runs fresh).

3. **Fix `call_start_from_dialer()` (`pixel_main.c:11532-11563`) — NO blind `g_wifi_gw_ip` fallback:**
   - Remove `uint32_t dst_ip = g_sip_server_ip ? g_sip_server_ip : g_wifi_gw_ip;` in ALL 5 places (`11544`, `11568`, `11606`, `11668`, `16101`).
   - Require `uint32_t dst_ip = g_sip_server_ip;` and `uint32_t dst_port = g_sip_server_port ? g_sip_server_port : 5060u;`.
   - If `dst_ip == 0u`: do NOT enter `DIALING`! Set `g_call_state = 0u; g_call_last_err = 1u;`, push USB log `"SIP CALL ERR: no sip_host (set vault slot 5 A.B.C.D:5060)\n"`, and return.
   - If `!net_is_wifi_ready() && !(net_is_cell_v4_ready() && net_is_public_ipv4(dst_ip))`: do NOT fake `g_call_route = 1` (`silo_modem_sit_build_dial` is never transmitted and Fi LTE lacks CS voice)! Set `g_call_state = 0u; g_call_last_err = 5u;` and log `"SIP CALL ERR: need Wi-Fi or public SIP host over LTE\n"`.
   - On Wi-Fi LAN (`!use_cell`), if `(g_sip_server_mac_hi | g_sip_server_mac_lo) == 0u`, resolve `dst_ip` via ARP **without clobbering `g_beeper_direct_mac_hi/lo`** (save/restore around `wifi_resolve_lan_mac(dst_ip, &ldmhi, &ldmlo)` — otherwise packets go to the router MAC instead of `192.168.2.114`!). If ARP fails, fail cleanly with `g_call_last_err = 2u` instead of falling back to `g_wifi_gw_mac_*`.
   - Build INVITE via `silo_sip_build_invite_port(..., dst_port, g_call_id, 1u, g_call_num_len)` and check `ilen >= 100ULL && ilen <= 640ULL` (was `<= 512ULL`).
   - Record `cntpct_el0` in `g_call_state_since_cnt`, `g_call_last_rtp_tx = 0ULL`, `g_call_last_sec_cnt = cnt`.

4. **Fix `call_hangup_active()` (`pixel_main.c:11565-11585`) & DTMF key (`16273`):**
   - Return immediately if `g_call_state == 0u`.
   - Send `BYE` via `silo_sip_build_ack_or_bye_port(1u, ..., g_sip_server_port, g_call_id, 2u, g_call_num_len)` with `blen <= 640ULL` (only if `g_sip_server_ip != 0u`).
   - Line `16273`: change `g_call_dtmf_tone = (g_call_flags & 0x04u) ? 5u : 0u;` to **`0x35u`** (`'5'`, because `SiloSipPhone` maps ASCII `'0'..'9'`, `'*'`, `'#'` and `5u` fell through to 440 Hz!).

5. **Fix `wifi_poll_bg_udp_and_sip()` (`pixel_main.c:11587-11691`):**
   - **Timeout BEFORE early-return:** Check `DIALING` (`1`) / `RINGING` (`2`) timeout even if Wi-Fi drops: if `cnt - g_call_state_since_cnt >= 10ULL * frq`, call `call_hangup_active()` (or clear `g_call_state = 0u`), set `g_call_last_err = 3u`, emit `ui_haptic_click()`, log `"SIP CALL TIMEOUT (10s)\n"`, and set `*ui_need_redraw = 1`.
   - **Increment `g_call_elapsed_sec`:** When `g_call_state == 3u` and `cnt - g_call_last_sec_cnt >= frq`, advance `g_call_last_sec_cnt += frq; g_call_elapsed_sec++; *ui_need_redraw = 1;`.
   - **Widen RX buffer & drain burst:** Change `static uint8_t bg_eth[512];` to `static uint8_t bg_eth[1536];` (handles any SIP/SDP response without truncation) and loop up to `4` `net_l2_rx_frame` reads per call so `100`/`180`/`200` bursts aren't dropped.
   - **Protect configured `sip_host`:** In UDP/5060 auto-learn (`11643-11649`), only overwrite `g_sip_server_ip` when `g_call_state == 0u && g_sip_server_ip == 0u` (or refresh `g_sip_server_mac_*` when `src_ip == g_sip_server_ip`).
   - **Handle `4xx/5xx/6xx` responses:** In `silo_sip_parse_response`, if `st >= 400u`, clear `g_call_state = 0u; g_call_flags = 0u; g_call_last_err = 4u;`, log status, and redraw!
   - **200 OK -> `ACK` with `_port`:** Use `silo_sip_build_ack_or_bye_port(0u, ..., g_sip_server_port, g_call_id, 1u, g_call_num_len)` (`alen <= 640ULL`), set `g_call_last_sec_cnt = cnt; g_call_last_rtp_tx = 0ULL;`, trigger `ui_haptic_click()` confirmation.
   - **RTP TX (`MUTE`):** When `g_call_flags & 1u` (muted), send `toneCode = 3u` (G.711 silence `0xFF`) or skip TX (sending silence keeps NAT pinhole open).
   - **RTP RX decode + VU:** When `silo_sip_parse_rtp_pcmu(rlen, 5062u)` sets bit 63, call `uint32_t poff = silo_sip_rtp_payload_offset(rlen);` and decode up to 160 samples into `g_call_rx_pcm[i] = (int16_t)silo_sip_ulaw_decode(bg_eth[poff + i]);`. Update `g_call_vu_level` and `g_call_rtp_pkts` (note: CS35L41 playback stays gated on AoC TDM clocks — emit throttled `ui_haptic_beep()` only if desired on call connect, not per-packet).

---

## 5. Running `sip_gateway.py` on macOS (`192.168.2.114`)

```bash
# 1. Self-test (7/7 PASS, zero pip deps)
python3 drivers/phone/sip_gateway.py --self-test

# 2. Live LAN/Wi-Fi 7 echo server with 600 ms 440/660 Hz greeting burst on ACK
python3 drivers/phone/sip_gateway.py --echo-server \
  --bind 192.168.2.114 --port 5060 --rtp-port 5062 \
  --greeting-ms 600 --pixel-ip 192.168.2.94

# 3. Continuous 440 Hz tone mode (tests Pixel RX RTP VU & decode even if TX muted)
python3 drivers/phone/sip_gateway.py --echo-server \
  --bind 192.168.2.114 --port 5060 --rtp-port 5062 --mode tone --tone-hz 440

# 4. Optional PSTN SIP trunk proxy (password via environment variable ONLY)
SIP_PASSWORD='...' python3 drivers/phone/sip_gateway.py \
  --bind 192.168.2.114 --trunk-host sip.example.net --trunk-user myuser
```
