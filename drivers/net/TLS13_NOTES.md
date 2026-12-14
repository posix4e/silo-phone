# SiloTls13 — Freestanding Pure-Lean 4 TLS 1.3 Client Notes

Minimal zero-Linux, zero-heap, zero-`.bss`, zero-CA-bundle TLS 1.3 client (`drivers/net/SiloTls13.lean`) enabling Silo EL2 on Google Pixel 9 Pro XL (`komodo`) to reach Beeper and public HTTPS services over Wi-Fi 7 or Exynos 5400 LTE through a Cloudflare Tunnel (Named Tunnel on your domain, with `*.trycloudflare.com` Quick Tunnel fallback).

## 1. Cryptographic Scope & Security Notes

- **Cipher suite**: `TLS_CHACHA20_POLY1305_SHA256` (`0x1303`) exclusively.
- **Key exchange**: `X25519` (`0x001D`, RFC 7748 Montgomery ladder with branchless constant-time `fe_cswap`, `ctMul`, and modular reduction mod $2^{255}-19$ with zero `lean_uint64_mul` / `lean_uint64_div` / `lean_uint64_complement`).
- **Hash / KDF**: `SHA-256` (FIPS 180-4, streaming transcript context), `HMAC-SHA256` (RFC 2104), `HKDF-SHA256` (RFC 5869), `HKDF-Expand-Label` (RFC 8446 §7.1).
- **AEAD**: `ChaCha20-Poly1305` (RFC 8439, constant-time 16-byte tag verification; zero plaintext emitted on tag failure).
- **Server authentication (zero CA bundle)**:
  - Fail-closed: `silo_tls13_build_client_hello_rx` refuses to proceed (`errNoPin = 2`) unless a 32-byte Vault pin has been loaded.
  - `pinMode = 0` (default, Vault slot `7`): SHA-256 of the leaf certificate's DER `SubjectPublicKeyInfo` TLV (`SEQUENCE { AlgorithmIdentifier, BIT STRING }`).
  - `pinMode = 1`: SHA-256 of the full leaf certificate DER.
  - Pin comparison is constant-time across all 32 bytes (XOR accumulator, zero early exit).
  - `CertificateVerify` is bounds-checked and hashed into the transcript (so server `Finished` binds it), while asymmetric `CertificateVerify` signature verification (`ecdsa_secp256r1_sha256` / `ed25519`) is **not yet implemented** and should be added as a follow-up hardening pass to close active cert-replay MITM attacks.
- **Zero-copy secret hygiene**: Ephemeral X25519 private scalar, shared secret, handshake traffic secrets, and `Finished` keys are wiped immediately upon transitioning to application keys; `silo_tls13_wipe()` zeroes `0x84E40000..0x84E410FF`.
- **Middlebox compatibility & post-handshake messages**:
  - Sends 32-byte `legacy_session_id` and record legacy version `0x0301` on `ClientHello`.
  - Omits ALPN so HTTP endpoints (including Cloudflare edge) negotiate HTTP/1.1 cleanly.
  - Ignores legacy `ChangeCipherSpec` (`0x14`) after `ServerHello`, post-handshake `NewSessionTicket` (`hsType = 4`), and `KeyUpdate` (`hsType = 24`).
  - Explicitly rejects `HelloRetryRequest` with `errHrr = 11`.
  - Handles `close_notify` alert cleanly (`state = 7`).

## 2. Exact C Prototypes (`build_pixel.sh` & `pixel_main.c`)

Add to `build_pixel.sh`:
```bash
compile_lean SiloTls13 drivers/net/SiloTls13.lean
```
and add `build/SiloTls13.o` to the `build/ld.lld` object list.

**Zero new C externs** — `SiloTls13.lean` reuses only `el2_net_rx_read8`, `el2_net_tx_read8`, `el2_net_tx_write8`, `el2_hw_read32`, and `el2_hw_write32`.

Add **one line** to `mmio_window_allowed()` in `pixel_main.c`:
```c
if (addr >= 0x84E40000ULL && addr <= 0x84E4FFFCULL) return 1; /* TLS 1.3 Arena scratch (64 KiB, zero .bss) */
```

C declarations (`pixel_main.c`):
```c
/* 1. Reset session state & wipe 0x84E40000..0x84E410FF. pinMode: 0=leaf SPKI SHA-256, 1=leaf cert DER SHA-256. */
uint64_t silo_tls13_init(uint32_t pinMode);

/* 2. Copy 32-byte Vault slot 7 SHA-256 pin from g_net_rx_buf[0..31] into Arena PIN_BUF. Returns 1 on OK. */
uint64_t silo_tls13_set_pin_rx(void);

/* 3. Build RFC 8446 ClientHello into TX_REC_BUF and g_net_tx_buf[0..recLen-1].
 *    Inputs in g_net_rx_buf:
 *      [0 .. sniLen-1] : ASCII SNI hostname (1..128 B)
 *      [128 .. 159]    : 32 B ephemeral X25519 private key entropy (e.g. eSE TRNG)
 *      [160 .. 191]    : 32 B ClientHello random (also derives legacy_session_id)
 *    Returns TLS record length, or 0 on error (check silo_tls13_last_error()). */
uint64_t silo_tls13_build_client_hello_rx(uint32_t sniLen);

/* 4. Feed 1..1500 raw TCP stream bytes from g_net_rx_buf[0..chunkLen-1].
 *    Reassembles one TLS record boundary per call; advance caller offset by consumedBytes
 *    and loop while offset < avail.
 *    Return word:
 *      bit 63     : OK (1) or ERR (0 -> read silo_tls13_last_error())
 *      bits 59:56 : state (0=IDLE, 1=CH_SENT, 2=SH_OK, 3=EE_OK, 4=CERT_OK, 5=CV_OK, 6=ESTABLISHED, 7=CLOSED, 15=ERR)
 *      bits 47:32 : txPendingLen (ClientFinished; flush via silo_tls13_read_tx_chunk BEFORE sending AppData!)
 *      bits 31:16 : ptAvailLen (decrypted AppData; drain via silo_tls13_read_pt_chunk!)
 *      bits 15:0  : consumedBytes */
uint64_t silo_tls13_feed_rx(uint32_t chunkLen);

/* 5. Copy up to maxLen (<=1500) B from Arena TX_REC_BUF[off..] into g_net_tx_buf. Returns bytes copied. */
uint64_t silo_tls13_read_tx_chunk(uint32_t off, uint32_t maxLen);

/* 6. Copy up to maxLen (<=1500) B of decrypted AppData into g_net_tx_buf (advances cursor). Returns bytes copied. */
uint64_t silo_tls13_read_pt_chunk(uint32_t maxLen);

/* 7. Encrypt plaintext (1..1400 B in g_net_rx_buf[0..ptLen-1]) as TLS 1.3 AppData record into
 *    TX_REC_BUF and g_net_tx_buf[0..recLen-1]. Returns recLen (= ptLen + 22), or 0 on error. */
uint64_t silo_tls13_encrypt_appdata_rx(uint32_t ptLen);

/* 8. Encrypt TLS 1.3 close_notify Alert (24 B) into TX_REC_BUF + g_net_tx_buf. Returns 24, or 0. */
uint64_t silo_tls13_build_close_notify(void);

/* 9. Wipe session secrets (0x84E40000..0x84E410FF) and mark state=CLOSED (7). */
uint64_t silo_tls13_wipe(void);

/* 10. Inspect session state / last error code. */
uint64_t silo_tls13_get_state(void);
uint64_t silo_tls13_last_error(void);
```

### Dynamic ASCII Hostname DNS Builder (`drivers/wifi/SiloWifiNet.lean`)

Existing exports (`silo_wifinet_build_dns_query`, `silo_wifinet_parse_dns_reply`, etc.) remain ABI-unchanged. New export:
```c
/* Put ASCII hostname (1..253 B, labels 1..63 B, chars [A-Za-z0-9._-], no leading/trailing '.' or '..')
 * in g_net_rx_buf[0 .. hostLen-1]. Writes 802.3 + IPv4 + UDP(53051->53) + DNS A query to
 * g_net_tx_buf[0 .. 60+hostLen-1] and returns 60 + hostLen (or 0 on invalid hostname).
 * For LTE rmnet (raw IPv4), transmit g_net_tx_buf[14 .. ethLen-1]. */
uint64_t silo_wifinet_build_dns_query_rx(
    uint32_t srcMacHi16, uint32_t srcMacLo32,
    uint32_t dstMacHi16, uint32_t dstMacLo32,
    uint32_t srcIp, uint32_t dnsIp,
    uint32_t txId, uint32_t hostLen);
```

### Error Codes (`silo_tls13_last_error()`)

| Code | Name | Meaning |
|---:|---|---|
| `0` | `errNone` | OK |
| `1` | `errBadArg` | Invalid SNI/chunk/plaintext length or uninitialized magic |
| `2` | `errNoPin` | Refused handshake: Vault pin not set |
| `3` | `errBadState` | Operation invalid in current state |
| `4` | `errRecTooBig` | Record length exceeds 16640 B / `REC_BUF` |
| `5` | `errBadRecType` | Unexpected outer TLS record ContentType |
| `6` | `errBadSuite` | Server did not select `0x1303` (`TLS_CHACHA20_POLY1305_SHA256`) |
| `7` | `errBadVer` | Server did not select TLS 1.3 (`0x0304`) |
| `8` | `errNoKeyShare` | Missing or non-X25519 `key_share` |
| `9` | `errAlert` | Fatal / non-`close_notify` TLS alert received |
| `10` | `errAeadFail` | Poly1305 AEAD tag verification failed |
| `11` | `errHrr` | Server sent `HelloRetryRequest` |
| `12` | `errBadCert` | Malformed `Certificate` / X.509 DER structure |
| `13` | `errPinFail` | Constant-time SHA-256 pin mismatch |
| `14` | `errFinFail` | Server `Finished` HMAC mismatch |
| `15` | `errBadHsOrder` | Unexpected handshake message type/order |
| `16` | `errHsOverflow` | Handshake message exceeded 22 KiB `HS_RX_BUF` |
| `17` | `errBadPtType` | Inner plaintext ContentType invalid/all-zero |

## 3. EL2 Arena Scratch Map (`0x84E40000..0x84E4FFFF`, 64 KiB)

Strictly disjoint from Trusty SHM (`0x84E00000..0x84E0FFFF`), Modem UDL (`0x84E10000..0x84E1C03F`), and Beeper HTTP accumulator (`0x84E20000..0x84E3FFFF`). Zero `.bss` allocated.

| Offset Range | Size | Purpose |
|---|---:|---|
| `0x0000..0x003F` | 64 B | Header: `magic`, `state`, `pinMode`, `pinSet`, `lastErr`, `hsRxLen`, `sniLen`, `appMode`, `cSeq` (64b), `sSeq` (64b), `recRxLen`, `ptOutLen`, `ptOutOff`, `certOk` |
| `0x0100..0x011F` | 32 B | `PIN_BUF` (expected 32 B SHA-256 pin from Vault slot `7`) |
| `0x0120..0x019F` | 128 B | `SNI_BUF` (ASCII hostname) |
| `0x01A0..0x01BF` | 32 B | `CLI_PRIV` (wiped after HS key derivation) |
| `0x01C0..0x01DF` | 32 B | `CLI_PUB` (ephemeral X25519 pubkey) |
| `0x01E0..0x01FF` | 32 B | `SRV_PUB` (server X25519 pubkey) |
| `0x0200..0x021F` | 32 B | `SHARED_SEC` (wiped after HS key derivation) |
| `0x0220..0x023F` | 32 B | `CLI_SID` (`legacy_session_id`) |
| `0x0240..0x025F` | 32 B | `STAGE_SEC` (`early` / `hs` / `master_secret`, wiped after `Finished`) |
| `0x0260..0x028B` | 44 B | Active client `key[32]` (`0x260`) + `iv[12]` (`0x280`) |
| `0x0290..0x02BB` | 44 B | Active server `key[32]` (`0x290`) + `iv[12]` (`0x2B0`) |
| `0x02C0..0x02FF` | 64 B | `C_FIN_KEY` + `S_FIN_KEY` (wiped after `Finished`) |
| `0x0300..0x033F` | 64 B | `C_HS_TRAFFIC` + `S_HS_TRAFFIC` (wiped after `Finished`) |
| `0x0340..0x03BF` | 128 B | `TH_CTX` (running SHA-256 transcript context) |
| `0x03C0..0x043F` | 128 B | `SHA_TMP` (snapshot/one-shot SHA-256 context) |
| `0x0440..0x04FF` | 192 B | `HMAC_CTX` (`128 B`) + padded HMAC key (`64 B`) |
| `0x0500..0x057F` | 128 B | `D0..D3` (four 32 B digest scratch slots) |
| `0x0580..0x05FF` | 128 B | `HKDF_LABEL` (`HkdfLabel` + ASCII label scratch) |
| `0x0600..0x06FF` | 256 B | ChaCha20 state, working state, keystream/OTK, nonce, tag, AAD |
| `0x0700..0x0FFF` | 2304 B | X25519 16-limb `UInt64` scratch + `t[32]` (also reused by SHA-256 `W[64]` when X25519 is idle) |
| `0x1000..0x10FF` | 256 B | Poly1305 `r[5]`, `h[5]`, `s[4]`, `pad[16]`, partial block |
| `0x1100..0x17FF` | 1792 B | `TX_REC_BUF` (outbound `ClientHello`, `ClientFinished`, AppData records up to 1400 B PT) |
| `0x2000..0x67FF` | 18432 B | `REC_BUF` (inbound TLS record ciphertext; holds decrypted AppData in-place) |
| `0x6800..0xBFFF` | 22528 B | `HS_RX_BUF` (reassembled plaintext handshake messages / full cert chain) |
| `0xC000..0xFFFF` | 16384 B | Reserved headroom |

## 4. Cloudflare Tunnel Setup (Named Tunnel + Quick Tunnel Fallback)

Expose your local Beeper Desktop API (`http://127.0.0.1:23373`) over public HTTPS (`443`) using `cloudflared` — zero router port forwarding required:

### Option A: Named Tunnel (recommended — stable hostname on your domain)
```bash
cloudflared tunnel login
cloudflared tunnel create silo-beeper
cloudflared tunnel route dns silo-beeper beeper.yourdomain.example
```
Create `~/.cloudflared/config.yml`:
```yaml
tunnel: <TUNNEL_UUID>
credentials-file: /path/to/<TUNNEL_UUID>.json
ingress:
  - hostname: beeper.yourdomain.example
    service: http://127.0.0.1:23373
  - service: http_status:404
```
Run:
```bash
cloudflared tunnel run silo-beeper
```

### Option B: Quick Tunnel (fallback — ephemeral `*.trycloudflare.com` hostname)
```bash
cloudflared tunnel --url http://127.0.0.1:23373
```
Note: Quick Tunnel hostnames change on restart, so re-run `beeper_direct_setup.py --public-host <host> --fetch-pin` whenever the hostname or certificate SPKI rotates.

### Provision Vault Slots on Silo EL2
- Slot `6` (`beeper_pub`): public HTTPS hostname (e.g. `beeper.yourdomain.example`, max 48 B; slot `1` stays intact for LAN failover).
- Slot `7` (`beeper_pin`): 32-byte raw leaf SPKI SHA-256 hash:
  ```bash
  openssl s_client -servername beeper.yourdomain.example -connect beeper.yourdomain.example:443 </dev/null 2>/dev/null \
    | openssl x509 -pubkey -noout | openssl pkey -pubin -outform DER | openssl dgst -sha256 -binary
  ```
  (Or use `drivers/beeper/beeper_direct_setup.py --public-host ... --fetch-pin` to extract and seal directly via `SVL1` without printing secrets.)

## 5. Offline Verification Summary

- **Freestanding AArch64 build** (`lean4-stack-v4/bin/lean -c` + `clang -Os --target=aarch64-unknown-none-elf -ffreestanding` + `build/ld.lld -pie -nostdlib --no-dynamic-linker --gc-sections`):
  - `UNDEF=0`
  - `.text = 25,876 B`, `.rodata = 268 B`, `.data = 0 B`, `.bss = 0 B` (live code+rodata = `26,144 B` / `25.53 KiB`, budget `<= 32 KiB`; standalone PIE incl. `.relro_padding` = `28,424 B` / `27.76 KiB`).
  - `nm -u build/SiloTls13.o`: only the 5 existing `el2_*` callbacks (plus unreachable `initialize_Init`, `lean_alloc_ctor`, `lean_dec_ref` stripped by `--gc-sections`).
- **Kernel-checked `decide` proofs**: 4 theorem bundles passing in `SiloTls13.lean` (SHA-256 constants/IVs/sigma/Ch/Maj/Arena bounds, ChaCha20 §2.1.1 + Poly1305 §2.5.2 clamping + `ctMul16`, X25519 RFC 7748 clamping + `4*p` bias, TLS 1.3 RFC 8446 constants/`HkdfLabel`/result packing) + 8 suites passing in `SiloWifiNet.lean` (incl. Proof 8 for `silo_wifinet_build_dns_query_rx`).
- **Host C/Python real TLS 1.3 smoke test** (`/tmp/silo_tls13/run_test.py` + RSA-2048/20 KiB stress test):
  - All 11 RFC KATs PASS (`SHA-256` empty/abc/112 B, `HMAC-SHA256` RFC 4231 TC2, `HKDF-Extract` RFC 5869 TC1, `ChaCha20` RFC 8439 §2.3.2, `Poly1305` padded AEAD, `X25519` RFC 7748 Alice/Bob/shared + iter-1).
  - Real OpenSSL 3.x TLS 1.3 handshakes PASS with `heap_allocs=0`: fail-closed without pin (`err=2`), ECDSA P-256 `GET` (1400 B chunks), `POST /v1/chats/start` (1-byte-at-a-time fragmentation!), 1-bit SPKI pin tamper rejected (`err=13`), leaf cert DER `pinMode=1` pass + 1-bit tamper rejected (`err=13`), 1-bit ciphertext tamper rejected (`err=10`), and RSA-2048 (800 B DER) + 20 KiB multi-record HTTP response (20,061 B exact).
  - Dynamic DNS `silo_wifinet_build_dns_query_rx` PASS (`foo-bar.trycloudflare.com`, IPv4 checksum valid, 7 negative cases rejected).
