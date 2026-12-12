# Silo EL2 — Beeper Messaging Architecture (`SBP1` + USB-C Host Proxy)

## 1. Overview & Design Goals

Silo EL2 runs directly on Google Pixel 9 Pro XL (`komodo`, Tensor G4) at ARM64 **EL2** with **zero Linux**, calibrated 60 FPS touch (`1344 × 2992`), `@[secret]` constant-time hardware-zeroized crypto (`lean4-secret-handles`), and a live bidirectional **High-Speed USB-C Bulk gadget (`VID=0x18D1, PID=0x5110`, `EP1 OUT 0x01`, `EP1 IN 0x81`)**.

To bring unified multi-network messaging (**iMessage, WhatsApp, Signal, SMS/RCS, Slack, Telegram, Matrix**) onto Silo EL2 immediately — without waiting for a full bare-metal Wi-Fi/5G TCP + TLS 1.3 + Olm/Megolm E2EE stack — we split responsibilities cleanly across a formally verified **Silo Beeper Protocol v1 (`SBP1`)** boundary:

```
┌──────────────────────────────────────────────────────────────────────┐
│  Beeper Cloud / Bridges (iMessage, WhatsApp, Signal, SMS, Slack...) │
└───────────────────┬───────────────────────────────┬──────────────────┘
                    │ (Option A: Recommended)       │ (Option B: Direct)
                    ▼                               ▼
     ┌────────────────────────────┐  ┌────────────────────────────────┐
     │ Beeper Desktop v4 Local API│  │ Matrix Client-Server v3 API    │
     │ http://127.0.0.1:23373     │  │ https://matrix.beeper.com      │
     │ (local Olm/Megolm E2EE)    │  │ (or Pantalaimon E2EE daemon)   │
     └──────────────┬─────────────┘  └───────────────┬────────────────┘
                    └───────────────┬────────────────┘
                                    ▼
                 ┌─────────────────────────────────────┐
                 │  beeper_usb_proxy.py (macOS Host)   │
                 │  Zero pip deps (ctypes libusb-1.0)  │
                 └──────┬──────────────────────▲───────┘
        EP1 OUT (0x01)  │ SBP1 binary frames   │ EP1 IN (0x81)
        Inbox / Status  │ (<= 64 B, CRC-16)    │ Replies / Receipts
                        ▼                      │
┌──────────────────────────────────────────────────────────────────────┐
│  Google Pixel 9 Pro XL — Silo EL2 (Pure Lean 4, Zero Linux)          │
│  • SiloUsb.lean       : DWC3 HS Bulk 18d1:5110                       │
│  • SiloBeeper.lean    : SBP1 CRC-16 validator, @[secret] token auth, │
│                         OLED Inbox + Quick-Reply UI (y >= 170)       │
│  • SiloHaptics.lean   : Tactile click + incoming-message beep        │
│  • SiloTouch / Acpm   : 60 FPS S3908 calibrated touch                │
└──────────────────────────────────────────────────────────────────────┘
```

---

## 2. How Beeper Exposes Messages (and How E2EE & Auth Work Safely)

Beeper is built on **Matrix** (`matrix.beeper.com`) with server-side and self-hosted bridges (`mautrix-*`) for iMessage, WhatsApp, Signal, Google Messages/SMS, Slack, Telegram, Instagram, and Discord. There are two clean integration paths — `beeper_usb_proxy.py` supports **both**:

### Option A (Recommended Today): Beeper Desktop v4 Local API / `beeper-mcp`
Beeper Desktop v4+ exposes an authenticated local HTTP API (default `http://127.0.0.1:23373`, Bearer token generated in **Beeper Desktop → Settings → Developers / Local API** — the exact same API wrapped by `beeper-mcp`):
- **Fetch inbox**: `GET /v1/chats?limit=4` (returns `id`, `network`, `title`, `unreadCount`, `isEncrypted`, `isMuted`, `preview.{id,text,timestamp}`).
- **Send reply**: `POST /v1/chats/{chatID}/messages` with `{"text": "ON MY WAY"}`.
- **Mark read**: `POST /v1/chats/{chatID}/read`.

**Why Option A is ideal for USB-C bring-up:**
- Beeper's Matrix rooms use **Olm v2 / Megolm v1 E2EE** (`m.room.encrypted`). Beeper Desktop **already holds the verified cross-signing & Megolm session keys locally** and exposes decrypted message previews over `127.0.0.1` only.
- No extra crypto daemon or recovery-key extraction is required on the Mac host.

### Option B: Matrix Client-Server API (`/v3`)
For headless hosts or direct homeserver access (`https://matrix.beeper.com` or a local E2EE-terminating proxy such as **Pantalaimon** at `http://127.0.0.1:8009`):
- **Incremental sync**: `GET /_matrix/client/v3/sync?timeout=5000&since=<next_batch>&filter=<compact_timeline_filter>`
  - Extracts `m.room.name`, `m.room.encryption`, `m.room.member` (bridge user IDs like `@imessage_...`, `@whatsapp_...`, `@signal_...`, `@gmessages_...`, `@slack_...` identify the exact network badge), `unread_notifications.notification_count`, and latest `m.room.message` / `m.room.encrypted` events.
- **Send message**: `PUT /_matrix/client/v3/rooms/{roomId}/send/m.room.message/{txnId}` with `{"msgtype": "m.text", "body": "..."}`.
- **Read receipt**: `POST /_matrix/client/v3/rooms/{roomId}/receipt/m.read/{eventId}`.
- **E2EE note**: If connected directly to `matrix.beeper.com` without Pantalaimon/vodozemac, `m.room.encrypted` events are surfaced cleanly on the Pixel OLED with `[E2E]` badge + diagnostic notice (`[E2EE: use Beeper Local API]`) rather than failing silently.

### Safe Token & Key Handling
1. **Mac Host Credentials**:
   - Pass tokens via macOS Keychain (`security find-generic-password`) into `BEEPER_TOKEN` / `MATRIX_ACCESS_TOKEN` environment variables — never hardcoded in source or logged in `--jsonl` audit output.
   - Beeper Desktop Local API binds strictly to loopback (`127.0.0.1`).
2. **Silo EL2 `@[secret]` Session Keys (`SiloBeeper.lean`)**:
   - `BeeperSessionKey` (256-bit, 4 × `UInt64`) is marked `@[secret]` and passed as a linear `@*` handle using `Init.Data.CT.isZero64`.
   - Compiled by `lean4-secret-handles` with:
     - `LEAN_SECRET_FN_ATTR` (`target("+nofp+nosimd")`, `zero_call_used_regs("used")`) — no secret material ever enters NEON/FP registers or leaks across caller-saved GPRs.
     - `lean_ct_barrier_u64` — constant-time comparison preventing timing side channels.
     - `lean_wipe_free_ctor` — explicit volatile zeroization of both 32-byte key objects before freeing, tracked by `el2_record_secret_wipe`.
   - Today this authenticates USB proxy session binding (`silo_beeper_verify_token`); when Silo upgrades to standalone TLS/Megolm, the exact same `@[secret]` linear-handle mechanism protects TLS traffic keys and Megolm ratchet keys in EL2 private RAM (further DMA-isolated from untrusted peripherals by `SiloS2mpu`).

---

## 3. `SBP1` Wire Protocol over USB-C Bulk `18d1:5110`

### Coexistence with Existing Console Commands
`pixel_main.c` currently processes single-byte ASCII commands on `EP1 OUT` (`'F'` = Fastboot, `'P'` = Replay Boot Log, `'U'` = Toggle Dialer UI). We add `'B'` (`0x42`) to toggle the Beeper Inbox UI (`ui_mode = 2`), while **every `SBP1` binary frame begins with `0xBE 0x50`**:
- `0xBE` is outside 7-bit printable ASCII (`0x20..0x7E`), so binary frames **never** collide with `'F'`, `'P'`, `'U'`, `'B'`, or console text!
- On `EP1 IN` (`0x81`), `beeper_usb_proxy.py`'s `SbpStreamParser` scans for `0xBE 0x50` + valid length + valid **CRC-16/CCITT-FALSE**, seamlessly ignoring interleaved ASCII boot logs or debug lines.
- Every frame is `8..64` bytes, fitting inside a single 512-byte High-Speed USB Bulk packet and mapping cleanly to `silo_usb_tx_word` (8 B chunks) and `silo_usb_rx_byte` (byte stream).

### Frame Layout (Little-Endian)

| Offset | Size | Field | Description |
|-------:|-----:|-------|-------------|
| `0` | 1 B | `magic0` | `0xBE` (SOF sync byte) |
| `1` | 1 B | `magic1` | `0x50` (`'P'`) |
| `2` | 1 B | `msgType` | Message ID `1..7` (see table below) |
| `3` | 1 B | `flags` | Per-message flag bitmask |
| `4` | 1 B | `seq` | Rolling sequence number (`0..255`) |
| `5` | 1 B | `payloadLen` | `0..56` bytes (type-checked by Lean `validPayloadLenForType`) |
| `6..7` | 2 B | `crc16` | CRC-16/CCITT-FALSE (`poly=0x1021, init=0xFFFF`) over `hdr[0..5] || payload[0..payloadLen-1]` |
| `8..` | `0..56` B | `payload` | Message-specific payload |

### Message Catalog

| `msgType` | Name | Direction | `payloadLen` | Payload Layout |
|----------:|------|-----------|-------------:|----------------|
| `1` | `MSG_INBOX_ITEM` | Mac → Silo | `54 B` (62 B total) | `[0]=slot(0..3)`, `[1]=network(0..7)`, `[2]=unread(0..99)`, `[3]=hour(0..23)`, `[4]=minute(0..59)`, `[5]=0`, `[6..21]=sender[16]` ASCII, `[22..53]=preview[32]` ASCII. `flags`: bit 0 = `ALERT_BEEP` (triggers `silo_haptics_beep()` unless bit 2 `MUTED`), bit 1 = `E2EE`, bit 2 = `MUTED`, bit 3 = `PINNED`. |
| `2` | `MSG_SYNC_STATUS` | Mac → Silo | `6 B` (14 B total) | `[0]=totalUnread(0..99)`, `[1]=activeNetworksMask`, `[2]=hour`, `[3]=minute`, `[4..5]=0`. `flags`: bit 0 = `ONLINE`, bit 1 = `E2EE`, bit 2 = `DESKTOP_API`. |
| `3` | `MSG_QUICK_REPLY` | Silo → Mac | `4 B` (12 B total) | `[0]=slot(0..3)`, `[1]=replyId(0..4)` (`0="OK"`, `1="ON MY WAY"`, `2="CALL ME"`, `3="YES"`, `4="NO"`), `[2..3]=0`. |
| `4` | `MSG_COMPOSE_REPLY` | Silo → Mac | `2..50 B` | `[0]=slot(0..3)`, `[1]=textLen(1..48)`, `[2..]=UTF-8/ASCII text`. |
| `5` | `MSG_READ_RECEIPT` | Silo → Mac | `2 B` (10 B total) | `[0]=slot(0..3)`, `[1]=0`. |
| `6` | `MSG_ACK` | Both | `4 B` (12 B total) | `[0]=ackedMsgType`, `[1]=ackedSeq`, `[2]=status` (`0=OK`, `1=ERR_CRC`, `2=ERR_BOUNDS`, `3=ERR_NOT_SENT`), `[3]=0`. |
| `7` | `MSG_PING` | Both | `0` or `4 B` | Link liveness heartbeat. |

### Network Badge Codes (`0..7`)
`0=IMSG` (iMessage, Blue) · `1=WAPP` (WhatsApp, Emerald) · `2=SGNL` (Signal, Indigo) · `3=SMS ` (SMS/RCS, Cyan) · `4=SLCK` (Slack, Purple) · `5=TGRM` (Telegram, Cyan) · `6=MTRX` (Matrix/Beeper, Amber) · `7=OTHR` (Muted).

### Optional JSONL Audit Stream
`beeper_usb_proxy.py --jsonl /tmp/beeper_silo.jsonl` emits one structured JSON object per transmitted/received event (`ts`, `dir`, `type`, `slot`, `net`, `sender`, `unread`, `alert_beep`, `ok`) for observability without exposing auth tokens.

---

## 4. Seamless Upgrade Path: USB-C Proxy → Direct Cellular / Wi-Fi TLS

Because `SiloBeeper.lean` depends **only** on:
1. A bounded 64-byte frame staging buffer (`el2_beeper_rx_read8`),
2. 8-byte word transmission (`encodeQuickReplyHdr/Pay`, `encodeReadReceiptHdr/Pay`), and
3. A 4-slot thread table (`el2_beeper_slot_meta`, `el2_beeper_slot_char`),

it is **100% transport-agnostic**. Upgrading off the Mac USB-C cable happens in three incremental stages with zero UI rewrite:

| Stage | Transport on Silo EL2 | What Changes | What Stays Identical |
|------:|----------------------|--------------|----------------------|
| **Stage 1 (Now)** | USB-C HS Bulk `18d1:5110` → Mac `beeper_usb_proxy.py` | Nothing — runs today on Pixel 9 Pro XL! | `SiloBeeper.lean` UI, hit-test, CRC-16, `@[secret]` token check, `SiloHaptics` alerts |
| **Stage 2 (External 5G / Wi-Fi Relay)** | `SiloXhci.lean` + Quectel RM520N-GL 5G modem (or Wi-Fi) → TLS 1.3 tunnel carrying **`SBP1` frames directly** over a persistent TCP/WSS stream to a user-owned Beeper bridge VM (authenticated by `@[secret] BeeperSessionKey` + TLS client cert) | Swap `silo_usb_tx_word` / `silo_usb_rx_byte` transport hooks in `pixel_main.c` to the TLS socket ring buffer | **100% of `SiloBeeper.lean`**, `SBP1` framing, OLED UI, and Beeper bridge backend |
| **Stage 3 (Standalone Direct Matrix/E2EE)** | Direct TLS 1.3 + HTTP/1.1 to `matrix.beeper.com` + `@[secret]` Megolm/AES-GCM-256 session ratchet in EL2 (or isolated EL1 Blob VM with S2MPU DMA firewall) | Add pure-Lean JSON/TLS/Megolm client populating the same 4-slot `BeeperSlot` table | **100% of `SiloBeeper.lean` OLED Inbox UI, touch hit-testing, and quick-reply UX** |

Stage 2 is especially pragmatic: running the exact same `SBP1` binary frames inside a lightweight TLS 1.3 stream to your own Mac/VPS gives **full untethered 5G Beeper messaging on Silo EL2** immediately once `SiloXhci.lean` brings up IP connectivity, with tiny ~60-byte packets, minimal radio wakeups, and zero JSON parsing inside EL2.
