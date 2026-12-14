# Native Google Fi VoLTE / IMS Feasibility Audit (`komodo` / Exynos 5400)

Read-only feasibility audit grounded in `drivers/modem/SiloModemControl.lean`, `drivers/modem/modem_ctl.py`, `drivers/modem/SiloModemPktProc.lean`, `drivers/modem/MODEM_TOC_NOTES.md`, `drivers/modem/MODEM_CONTROL_NOTES.md`, `drivers/modem/MODEM_REGRESSION_NOTES.md`, and `drivers/audio/AUDIO_NOTES.md` (baseline `main` @ `51febfe`).

## Executive Verdict

**Native bare-metal Google Fi VoLTE/IMS is NOT feasible in the short term.** It requires a full carrier IMS stack on top of our existing LTE data plane (`PKTPROC` + `SIT` + `ISIM` AKA + IKEv2/ESP IPSec + IMS SIP/SDP/Preconditions + RTP/AMR-WB + live Exynos 5400 `VSS` voice DSP <-> Tensor G4 AoC TDM audio routing). By contrast, **over-the-top SIP/RTP VoIP (`drivers/phone/SiloSipPhone.lean` + `sip_gateway.py` + PSTN SIP trunk) works today** over both Wi-Fi 7 and Google Fi LTE data (`h2g2`).

| Layer | Current Repo Status | Native VoLTE/IMS Requirement | Blocker Severity |
|---|---|---|---|
| Baseband boot & `us_tmo_fi` manifest | **LIVE** (`SiloModemControl.lean`, `0x4600`, `0x4605`, `UDL` stages `1..15` incl. `VSS` stage `5`) | Same CP boot + `us_tmo_fi` carrier config | Ready (note Stage 3/5 Trusty ordering invariant in `MODEM_REGRESSION_NOTES.md`) |
| `apn=ims` dedicated PDP context | **Partial** (`0x0600` `SIT_SETUP_DATA_CALL` exists for `h2g2`, `apn_type=1`) | Dedicated `apn="ims"` PDN (`IPV6` or `IPV4V6`, `apn_type` IMS bit, P-CSCF via PCO `0x060D` / `sit_pdp_data_call_item`) | Medium — missing PCO parser + P-CSCF extraction + multi-PDN routing |
| `ISIM` (`app[1]`, `SIT_APP_TYPE_NAMES[5]="ISIM"`) & IMS AKA | **Missing** (`0x0208` `SIT_SIM_IO` only listed in `SIT_MSG_NAMES`; no encoder/parser; no `AUTHENTICATE` APDU) | Read `EF_IMPI`, `EF_IMPU`, `EF_DOMAIN`, `EF_IST`, `EF_PCSCF` + run Milenage/AKA (`AUTHENTICATE` APDU -> `RES`/`CK`/`IK`/`AUTS`) | **High** — no UICC logical-channel/APDU (`SIT_SIM_IO` / `TRANSMIT_APDU_CHANNEL`) implementation |
| IPSec Security Association (RFC 3329 / 3GPP TS 33.203) | **Missing** (zero ESP/HMAC-SHA1-96/AES-CBC/NULL-enc IPSec engine; `SiloTls13` is TLS 1.3 only) | Per-port `Security-Client`/`Security-Server`/`Security-Verify` negotiation, dual unidirectional ESP SAs (`port_c`/`port_s`) over IPv6/IPv4 (or TCP fallback for large `INVITE`) | **High** — carrier P-CSCF rejects unencrypted/non-IPSec `REGISTER` |
| IMS SIP Signaling (RFC 3261 + 3GPP IMS extensions) | **Partial** (`SiloSipPhone.lean` implements IPv4 UDP SIP + MD5 Digest + `REGISTER`/`INVITE`/`ACK`/`BYE`) | IPv6 UDP+TCP transport, `AKAv1-MD5` (`Authorization` w/ `algorithm=AKAv1-MD5`), `P-Preferred-Identity`, `P-Access-Network-Info`, `Service-Route`, `Route`, `Path`, `Contact` `+g.3gpp.icsi-ref`, `Require: sec-agree, precondition`, `PRACK`/`UPDATE` (`100rel`), `SUBSCRIBE`/`NOTIFY` `reg` event | **High** — far beyond classic RFC 2617 MD5 PSTN SIP |
| Media (RTP/RTCP + AMR-WB/EVS) & `VSS` Audio Path | **Blocked** (`CS35L41` needs live AoC TDM clocks; `SiloSipPhone` does G.711 PCMU only; zero `VSS` audio channel control) | Dedicated QCI=1 bearer + modem `VSS` DSP audio path (AMR-NB/WB or EVS) bridged to Tensor G4 AoC + `CS35L41` speaker / `DMIC` mic | **Very High** — requires AoC bring-up **and** reverse-engineered Exynos 5400 `VSS` / AP audio IPC |
| Circuit-Switched (CS) fallback (`SIT_DIAL 0x0001`) | **Unwired stub** (`silo_modem_sit_build_dial` builds a 20 B legacy RCM frame, never transmitted) | US carriers (T-Mobile / Google Fi) shut down 2G/3G CS voice; `0x0001` does **not** place voice calls on LTE-only (`0x00000080`) | **Hard blocker** (legacy CS path dead on carrier) |

---

## 1. Detailed Layer-by-Layer Audit

### 1.1 Existing `SIT` Opcodes & Frame Format Mismatch
Audit of `drivers/modem/SiloModemControl.lean` vs `drivers/modem/modem_ctl.py` reveals a **critical framing mismatch** in the legacy call/SMS builders:
- Live-verified Exynos 5400 `SIT` requests (`0x0600`, `0x0602`, `0x0603`, `0x0701`, `0x0710`, `0x074F`, `0x0800`, `0x0902`, `0x0928`, `0x093F`, `0x0949`, `0x4600`, `0x4605`) use **`writeSitReqHdr24`**: 12 B `exynos_link_header` (`0xABCD`, `ch_id=245`/`246`) + **12 B RCM REQ header (`<BBHHIBB`: type, res, msg_id, rcm_len, token32, err, res)**.
- Legacy voice/SIM/SMS helpers (`silo_modem_sit_build_dial` `0x0001`, `silo_modem_sit_build_call_ctrl` `0x0002..0x0004`/`0x0020`/`0x0031`/`0x0032`, `silo_modem_sit_build_sms_submit` `0x0040`, `silo_modem_sit_parse_sim_and_reg`) still use **`writeSitHdr20`** (an **8 B** legacy RCM header) and outdated `msg_id` values (`0x0020` instead of `0x0200` `SIT_GET_SIM_STATUS`, `0x0031` instead of `0x0701` `SIT_GET_PS_REG_STATE`, `0x0032` instead of `0x0900` `SIT_GET_SIGNAL_STRENGTH`, `0x0013` instead of `0x0901` `SIT_GET_BASEBAND_VERSION`).
- `SIT_DIAL` (`0x0001`), `SIT_HANGUP` (`0x0002`), `SIT_ANSWER` (`0x0003`), `SIT_GET_CURRENT_CALLS` (`0x0004`), and `SIT_IND_CALL_STATE` (`0x0005`) are listed in `modem_ctl.py` `SIT_MSG_NAMES`, but **have never been verified live** on Exynos 5400 under `24 B` framing, and on Google Fi / T-Mobile US they only handle modem-internal IMS calls (if IMS is already registered in CP/vendor `ImsService`), not raw CS dialing.
- **Note on `modem_ctl.py` privacy guard:** `SIT_PRIVACY_REDACTED_IDS` (`modem_ctl.py:408`) properly redacts `0x0200..0x0250` (including `SIT_SIM_IO 0x0208` and `ISIM` reads), `0x0401/0x0402`, `0x090A`, and `0x4602` so subscriber identifiers (IMSI/ICCID/IMPI/IMEI) are never logged. Any future read-only `ISIM` probe must preserve this redaction strictly.

### 1.2 `apn=ims` Dedicated PDP Context & P-CSCF Discovery
What exists today:
- `SiloModemControl.lean` exposes `silo_modem_build_setup_data` (`0x0600`, `234 B` payload) and `silo_modem_parse_setup_data_v4` / `silo_modem_parse_setup_data_v6`.
- `modem_ctl.py` exposes `decode_data_call_item` (`modem_ctl.py:1272-1314`) and knows `SIT_IND_PCO_DATA` (`0x060D`), `SIT_ALLOC_PDU_SESSION` (`0x061A`), `SIT_REL_PDU_SESSION` (`0x061B`), and `SIT_IND_DATA_CALL_LIST_CHANGED` (`0x0604`).

What is missing for `apn=ims`:
1. **Verified `apn_type` bitmask for `IMS`:** `h2g2` uses `apn_type=1` (`DEFAULT`). The exact Exynos 5400 `SIT` `apn_type` bit value for `IMS` (and whether `cid` must be distinct from the `h2g2` CID, e.g., second PDN over `CH 181+`) must be verified against `vendor.radio.protocol.sit.base.so` (never guessed).
2. **IPv6 L3 stack for `rmnet`:** Carrier `ims` PDNs on T-Mobile US / Google Fi are typically **IPv6-only** (`pdp_type=2`, `IPV6` with 464XLAT absent on IMS). `SiloSipPhone.lean` currently implements IPv4 Ethernet/UDP only (`ethTypeIpv4 = 0x0800`); native IMS needs a bare-metal IPv6 header + UDP/TCP + NDP/SLAAC framing layer on top of `SiloModemPktProc`.
3. **P-CSCF discovery:** `decode_data_call_item` parses IPv4/IPv6/DNS (`buf[0x19..0x41]`) and MTU (`buf[0x7F]`/`buf[0x103]`), but does **not** decode P-CSCF addresses (neither from `sit_pdp_data_call_item` tail offsets nor from `SIT_IND_PCO_DATA 0x060D` PCO IE `0x0001` IPv6 P-CSCF / `0x000C` IPv4 P-CSCF).
4. **Multi-PDN demux:** `SiloModemPktProc.lean` currently focuses on the single default data PDN (`EXYNOS_CH_EX_ID_PDP_0 = 181`). Separating `h2g2` traffic from `ims` traffic requires a second `CH_EX_ID` channel ID / `cid` mapping.

### 1.3 `ISIM` (`app[1]`) & IMS AKA Authentication
What exists today:
- `modem_ctl.py:442` defines `SIT_APP_TYPE_NAMES[5] = "ISIM"`, and `decode_sim_status` (`modem_ctl.py:784-839`) reports per-app `app_type`, `app_state`, and PIN counters (skipping AID/label/ICCID bytes for privacy).
- `SIT_SIM_IO (0x0208)` is named in `SIT_MSG_NAMES` only — **no payload builder or parser exists** in Lean or Python.

What is missing:
- **UICC Logical Channel / APDU opcodes:** Reading `ISIM` (`EF_IMPI` `6F02`, `EF_DOMAIN` `6F03`, `EF_IMPU` `6F04`, `EF_IST` `6F07`, `EF_PCSCF` `6F09`) and running `3GPP AKA` (`AUTHENTICATE` INS `0x88` with `RAND || AUTN` -> `RES || CK || IK` or resync `AUTS`) requires verifying the exact `SIT` opcodes for `OPEN_LOGICAL_CHANNEL`, `CLOSE_LOGICAL_CHANNEL`, `SIM_TRANSMIT_APDU_CHANNEL`, and `SIM_AUTHENTICATION` in `vendor.radio.protocol.sit.*` (none are currently implemented in `SiloModemControl.lean` or `modem_ctl.py`).
- **Privacy invariant:** `IMPI`/`IMPU` and derived `CK`/`IK`/`RES` are subscriber/cryptographic secrets — they must stay in RAM/zeroized scratch only (never printed over USB-C logs or committed).

### 1.4 IPSec (`sec-agree`, 3GPP TS 33.203 / RFC 3329)
- In Google Fi / T-Mobile US VoLTE, `ims` `REGISTER` sends `Require: sec-agree`, `Proxy-Require: sec-agree`, and `Security-Client: ipsec-3gpp;alg=hmac-sha-1-96;ealg=aes-cbc;...` (and `null` ealg on some profiles).
- On `401 Unauthorized`, the P-CSCF returns `WWW-Authenticate: Digest ... algorithm=AKAv1-MD5`, `nonce=base64(RAND || AUTN || MAC)`, plus `Security-Server` with server SPIs (`spi-c`/`spi-s`) and ports (`port-c`/`port-s`).
- The UE must compute `CK`/`IK` via `ISIM` AKA, establish **4 unidirectional ESP SAs** (client->server & server->client for protected `port-c` and `port-s`), send the second `REGISTER` **ESP-encapsulated**, and support TCP fallback when IMS SIP messages exceed the ~1300 B MTU (`P-Access-Network-Info`, `Contact` tags, SDP preconditions).
- **Current repo gap:** Zero IPSec/ESP, zero `HMAC-SHA1-96`, zero `AES-CBC`, zero IPv6 fragmentation, zero IMS `AKAv1-MD5` (`SiloSipPhone.lean` implements classic RFC 2617 MD5 only).

### 1.5 Exynos 5400 `VSS` Firmware & Audio DSP Channel
What exists today:
- `MODEM_TOC_NOTES.md:17,39,151` and `modem_ctl.py:120,129,216` confirm `modem_a` contains the `VSS` (Voice Sub-System) firmware section (TOC tag `2`, `UDL` stage `5` with `UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_CRC | UDL_FLAG_DONE = 0x0F`). So the **modem-side `VSS` firmware IS already loaded during `AUTO-NET`**.
- `drivers/audio/AUDIO_NOTES.md` confirms the dual `CS35L41` L/R speakers (`MASK=3`) are online in standby mute (`PWR_CTRL1=0`, `AMP_DIG_VOL_CTRL=0xA678`), **cannot** generate internal tones without external TDM `BCLK`/`FSYNC`, and await Tensor G4 AoC bring-up (`aoc.bin` + Trusty `com.android.trusty.gsa.hwmgr.aoc` strictly **after** `AUTO-NET`).

What is missing for native VoLTE audio:
1. **No `VSS`/audio control `SIT` opcodes:** Zero audio path, mute, volume, wideband/EVS, or `CP <-> AoC` DAI setup opcodes exist in `SiloModemControl.lean` or `modem_ctl.py`.
2. **No AoC `CP <-> AP` voice mailbox / TDM graph:** Even once AoC boots for PCM playback/capture (`@audio-aoc` track), routing live `VSS` voice frames directly between Exynos 5400 `VSS` and AoC (`CS35L41`/`DMIC`) requires reverse-engineering Google's `aoc_cp` / `vss` TDM link parameters (or capturing PCM in EL2 if a SHMEM ring exists).
3. **No AMR-NB / AMR-WB / EVS codec:** T-Mobile/Google Fi VoLTE negotiates `EVS` or `AMR-WB` (`16 kHz`) / `AMR-NB` (`8 kHz`), rarely `PCMU`. `SiloSipPhone.lean` implements G.711 µ-law `PCMU` only.
4. **No dedicated QCI=1 bearer handling / RTCP / SRVCC / E911.**

---

## 2. Recommended Path Forward

1. **Immediate (Working Today — Pure-Lean Over Wi-Fi 7 & Fi LTE Data):**
   Use `drivers/phone/SiloSipPhone.lean` (RFC 3261 + RFC 2617 MD5 Digest + `REGISTER` + `INVITE` auth + G.711 PCMU RTP) paired with a PSTN SIP trunk (e.g., VoIP.ms / Telnyx / Twilio, via `sip_gateway.py --trunk-host` or directly over LTE/Wi-Fi once dynamic DNS `silo_wifinet_build_dns_query_rx` is wired and credentials are sealed in Vault slots `5` + `15`).
2. **Audio Track (Parallel — `@audio-aoc`):**
   Complete Tensor G4 AoC bring-up (`aoc.bin` + post-`AUTO-NET` Trusty `hwmgr.aoc`) so `SiloSipPhone`'s decoded `g_call_rx_pcm[160]` (`8 kHz` PCM16) plays live on `CS35L41` and `DMIC` feeds real mic PCM into outbound RTP.
3. **Future Research Milestones (Only If Pursuing Native Carrier VoLTE Later):**
   - Step 1: Reverse-engineer `vendor.radio.protocol.sit.*` for `24 B` `SIT_SIM_IO`/`OPEN_LOGICAL_CHANNEL`/`SIM_AUTH`, `apn_type=IMS` bitmask, and PCO (`0x060D`) P-CSCF TLV layout (read-only, keeping `SIT_PRIVACY_REDACTED_IDS` enforced).
   - Step 2: Test read-only `apn=ims` `IPV6` PDP activation + P-CSCF extraction over `modem_ctl.py` (without risking the primary `h2g2` PDN).
   - Step 3: Add minimal IPv6 + UDP/TCP framing + `HMAC-SHA1-96` + `AES-CBC`/`NULL` ESP + `AKAv1-MD5` in Pure Lean 4.
   - Step 4: Probe `VSS` <-> AoC voice path (or software AMR-WB codec + RTP on QCI=1 bearer).
   - Step 5: Implement IMS `REGISTER` (`sec-agree`) -> `INVITE` (`precondition`/`100rel`) -> `ACK` -> `BYE`.
   - Note: Treat E911 / carrier IMS certification explicitly out of scope for experimental bare-metal firmware.
