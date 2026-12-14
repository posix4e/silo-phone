import Init.Data.CT

/-! # SiloBeeper — Pure Lean 4 Beeper Protocol, `@[secret]` Auth & OLED Inbox UI

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`)
Display: 1344 × 2992 OLED, 32-bit `ARGB8888`, punch-hole camera at `y = 0..150`
         (ALL UI geometry and rendering strictly clamped to `y >= 170`).
Transport: Bidirectional High-Speed USB-C Bulk (`VID=0x18D1, PID=0x5110`,
           `EP1 OUT 0x01` Mac -> Silo EL2, `EP1 IN 0x81` Silo EL2 -> Mac),
           designed to upgrade seamlessly to direct TLS/Matrix over cellular/Wi-Fi.

Freestanding ARM64 EL2 invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` / heap allocations in compiled C
    (`UInt32` / `UInt64` / `Bool` only; compiles cleanly against `include/lean/lean.h`).
  - Narrow hardware/UI boundaries: reuses `el2_fb_fill_rect` & `el2_fb_draw_char`
    from `SiloPhoneUi.lean`, plus read-only byte/slot accessors (`el2_beeper_rx_read8`,
    `el2_beeper_slot_meta`, `el2_beeper_slot_char`) with zero raw pointers in Lean.
  - `@[secret]` constant-time 256-bit `BeeperSessionKey` verification (`target("+nofp+nosimd")`,
    zeroed caller-saved GPRs, `lean_wipe_free_ctor`).
  - Kernel-checked `decide` proofs for:
      1. CRC-16-CCITT test vector & header/frame round-trips for `MSG_QUICK_REPLY`,
         `MSG_READ_RECEIPT`, `MSG_ACK`, and `MSG_PING`.
      2. Strict rejection of invalid magic bytes (including ASCII console commands `'F'`,
         `'P'`, `'U'`, `'B'`), unknown message types, oversized payloads (`> 56 B`), and
         out-of-bounds inbox metadata (`slot >= 4`, `network >= 8`, `unread > 99`,
         `hour > 23`, `minute > 59`).
      3. Non-overlapping OLED touch hit-testing (`∀ i j : Fin 11, i ≠ j → ...`),
         exact center & corner hits for every button (`0..10`), safe OLED bounds (`y >= 170`),
         and punch-hole / inter-button gap misses (`0xFF`).
-/

namespace SiloBeeper

/-! ## 1. Narrow Extern Boundaries (implemented in `pixel_main.c`) -/

@[extern "el2_fb_fill_rect"]
opaque fbFillRect (x y w h color : UInt32) : BaseIO Unit

@[extern "el2_fb_draw_char"]
opaque fbDrawChar (x y ch scale fg bg : UInt32) : BaseIO Unit

/-- Read byte `idx` (`0..63`) from the current incoming USB Bulk OUT frame staging buffer. -/
@[extern "el2_beeper_rx_read8"]
opaque rxRead8 (idx : UInt32) : BaseIO UInt32

/-- Read packed metadata for inbox thread `slot ∈ 0..3`:
    `[7:0]=network`, `[15:8]=unread`, `[23:16]=hour`, `[31:24]=minute`,
    `[39:32]=flags`, `[40]=present`. Returns `0` if empty or out of range. -/
@[extern "el2_beeper_slot_meta"]
opaque slotMeta (slot : UInt32) : BaseIO UInt64

/-- Read ASCII character `idx` from thread `slot ∈ 0..3`:
    `field = 0` -> sender (`idx ∈ 0..15`), `field = 1` -> preview (`idx ∈ 0..31`).
    Returns sanitized printable ASCII (`0x20..0x7E`) or `0` for end-of-string. -/
@[extern "el2_beeper_slot_char"]
opaque slotChar (slot field idx : UInt32) : BaseIO UInt32

/-- Reuses existing `pixel_main.c` 512 B staging buffers (0 new C externs!) for free-text
    `MSG_TEXT_REPLY` encoding & Wi-Fi 7 UDP/5110 `SBP1` framing. -/
@[extern "el2_net_rx_read8"]
opaque netRxRead8 (idx : UInt32) : BaseIO UInt32

@[extern "el2_net_tx_write8"]
opaque netTxWrite8 (idx val : UInt32) : BaseIO Unit

@[extern "el2_net_tx_read8"]
opaque netTxRead8 (idx : UInt32) : BaseIO UInt32

/-! ## 2. Silo Beeper Protocol v1 (`SBP1`) Constants -/

-- Framing magic: `0xBE 0x50` (0xBE is non-ASCII, never collides with 'F','P','U','B' console bytes)
def magic0 : UInt64 := 0xBE
def magic1 : UInt64 := 0x50

def headerLen     : UInt64 := 8
def maxPayloadLen : UInt64 := 56
def maxFrameLen   : UInt64 := 64

-- Message types (`1..8`)
def msgInboxItem    : UInt64 := 1  -- Mac -> Silo: upsert thread slot (54 B payload)
def msgSyncStatus   : UInt64 := 2  -- Mac -> Silo: bridge/unread sync status (6 B payload)
def msgQuickReply   : UInt64 := 3  -- Silo -> Mac: quick reply (4 B payload)
def msgComposeReply : UInt64 := 4  -- Silo -> Mac: custom text reply (2..50 B payload)
def msgReadReceipt  : UInt64 := 5  -- Silo -> Mac: mark slot read (2 B payload)
def msgAck          : UInt64 := 6  -- Bidirectional: ACK/NACK (4 B payload)
def msgPing         : UInt64 := 7  -- Bidirectional: heartbeat (0 or 4 B payload)
def msgTextReply    : UInt64 := 8  -- Silo -> Mac: QWERTY free-text reply ([slot, textLen(1..48), ascii...])

-- Wireless Wi-Fi 7 UDP transport constants
def beeperUdpPort   : UInt64 := 5110 -- 0x13F6 (matches USB PID 0x5110!)
def maxTextReplyLen : UInt64 := 48   -- max 48 ASCII chars -> 50 B payload -> 58 B SBP1 frame <= 64 B

-- Payload lengths
def inboxPayloadLen   : UInt64 := 54
def syncPayloadLen    : UInt64 := 6
def quickReplyPayLen  : UInt64 := 4
def readReceiptPayLen : UInt64 := 2
def ackPayloadLen     : UInt64 := 4

-- Inbox item flags
def itemFlagAlertBeep : UInt64 := 0x01 -- New message arrival -> trigger SiloHaptics beep
def itemFlagE2ee      : UInt64 := 0x02 -- End-to-end encrypted room/bridge
def itemFlagMuted     : UInt64 := 0x04 -- Thread muted (suppress beep)
def itemFlagPinned    : UInt64 := 0x08 -- Pinned conversation

-- Network badge IDs (`0..7`)
def netImessage : UInt64 := 0
def netWhatsApp : UInt64 := 1
def netSignal   : UInt64 := 2
def netSms      : UInt64 := 3
def netSlack    : UInt64 := 4
def netTelegram : UInt64 := 5
def netMatrix   : UInt64 := 6
def netOther    : UInt64 := 7

-- Bounds
def maxSlots      : UInt64 := 4
def maxNetworkId  : UInt64 := 7
def maxUnread     : UInt64 := 99
def maxQuickReply : UInt64 := 4  -- 0=OK, 1=ON MY WAY, 2=CALL ME, 3=YES, 4=NO

-- Validation error codes (bit 63 = 0 on error, bit 63 = 1 on ok)
def errBadMagic   : UInt64 := 1
def errBadType    : UInt64 := 2
def errBadLen     : UInt64 := 3
def errBadCrc     : UInt64 := 4
def errBadMeta    : UInt64 := 5

def okFlagBit     : UInt64 := (1 : UInt64) <<< 63

/-! ## 3. CRC-16-CCITT (Poly `0x1021`, Init `0xFFFF`, Division-Free Bitwise) -/

def crc16Init : UInt64 := 0xFFFF
def crc16Poly : UInt64 := 0x1021

@[inline]
def crc16Bit (crc : UInt64) : UInt64 :=
  if (crc &&& 0x8000) != 0 then
    ((crc <<< 1) ^^^ crc16Poly) &&& 0xFFFF
  else
    (crc <<< 1) &&& 0xFFFF

/-- Updates CRC-16-CCITT with one byte (`byte & 0xFF`). Straight-line 8-bit unroll. -/
def crc16Byte (crc byte : UInt64) : UInt64 :=
  let c0 := (crc ^^^ ((byte &&& 0xFF) <<< 8)) &&& 0xFFFF
  let c1 := crc16Bit c0
  let c2 := crc16Bit c1
  let c3 := crc16Bit c2
  let c4 := crc16Bit c3
  let c5 := crc16Bit c4
  let c6 := crc16Bit c5
  let c7 := crc16Bit c6
  crc16Bit c7

@[export silo_beeper_crc16_byte]
def crc16ByteExport (crc byte : UInt32) : UInt32 :=
  (crc16Byte crc.toUInt64 byte.toUInt64).toUInt32

def crc16Word2 (crc w : UInt64) : UInt64 :=
  let c0 := crc16Byte crc (w &&& 0xFF)
  crc16Byte c0 ((w >>> 8) &&& 0xFF)

def crc16Word4 (crc w : UInt64) : UInt64 :=
  let c0 := crc16Word2 crc w
  crc16Word2 c0 (w >>> 16)

def crc16Word6 (crc w : UInt64) : UInt64 :=
  let c0 := crc16Word4 crc w
  crc16Word2 c0 (w >>> 32)

/-! ## 4. Pure-Lean Wire Header Parser, Metadata Validator & Packet Encoders -/

/-- Checks whether `(msgType, payloadLen)` satisfies the `SBP1` length invariants. -/
def validPayloadLenForType (msgType payloadLen : UInt64) : Bool :=
  if payloadLen > maxPayloadLen then false
  else if msgType == msgInboxItem then payloadLen == inboxPayloadLen
  else if msgType == msgSyncStatus then payloadLen == syncPayloadLen
  else if msgType == msgQuickReply then payloadLen == quickReplyPayLen
  else if msgType == msgComposeReply then payloadLen >= 2 && payloadLen <= 50
  else if msgType == msgReadReceipt then payloadLen == readReceiptPayLen
  else if msgType == msgAck then payloadLen == ackPayloadLen
  else if msgType == msgPing then payloadLen == 0 || payloadLen == 4
  else if msgType == msgTextReply then payloadLen >= 3 && payloadLen <= 50
  else false

/-- Parses and validates an 8-byte little-endian `SBP1` frame header packed in `hdrWord`.
    On success (bit 63 = 1):
      `[63]=1 | [47:32]=crc16 | [31:24]=payloadLen | [23:16]=seq | [15:8]=flags | [7:0]=msgType`.
    On error (bit 63 = 0): returns `errBadMagic` (1), `errBadType` (2), or `errBadLen` (3). -/
@[export silo_beeper_parse_header]
def parseHeader (hdrWord : UInt64) : UInt64 :=
  let b0 := hdrWord &&& 0xFF
  let b1 := (hdrWord >>> 8) &&& 0xFF
  let msgType := (hdrWord >>> 16) &&& 0xFF
  let flags := (hdrWord >>> 24) &&& 0xFF
  let seq := (hdrWord >>> 32) &&& 0xFF
  let payloadLen := (hdrWord >>> 40) &&& 0xFF
  let crc16 := (hdrWord >>> 48) &&& 0xFFFF
  if b0 != magic0 || b1 != magic1 then
    errBadMagic
  else if msgType < msgInboxItem || msgType > msgTextReply then
    errBadType
  else if !validPayloadLenForType msgType payloadLen then
    errBadLen
  else
    okFlagBit ||| (crc16 <<< 32) ||| (payloadLen <<< 24) ||| (seq <<< 16) ||| (flags <<< 8) ||| msgType

/-- Validates the first 6 bytes (`metaWord`) of a `MSG_INBOX_ITEM` payload:
    `[7:0]=slot (0..3)`, `[15:8]=network (0..7)`, `[23:16]=unread (0..99)`,
    `[31:24]=hour (0..23)`, `[39:32]=minute (0..59)`.
    Returns `okFlagBit | (metaWord & 0xFFFFFFFFFF)` if valid, else `errBadMeta` (5). -/
@[export silo_beeper_validate_inbox_meta]
def validateInboxMeta (metaWord : UInt64) : UInt64 :=
  let slot    := metaWord &&& 0xFF
  let network := (metaWord >>> 8) &&& 0xFF
  let unread  := (metaWord >>> 16) &&& 0xFF
  let hour    := (metaWord >>> 24) &&& 0xFF
  let minute  := (metaWord >>> 32) &&& 0xFF
  if slot >= maxSlots || network > maxNetworkId || unread > maxUnread ||
     hour > 23 || minute > 59 then
    errBadMeta
  else
    okFlagBit ||| (metaWord &&& 0xFFFFFFFFFF)

/-- Packs the first 6 header bytes (before CRC-16). -/
@[inline]
def packHeaderPrefix (msgType flags seq payloadLen : UInt64) : UInt64 :=
  magic0 |||
  (magic1 <<< 8) |||
  ((msgType &&& 0xFF) <<< 16) |||
  ((flags &&& 0xFF) <<< 24) |||
  ((seq &&& 0xFF) <<< 32) |||
  ((payloadLen &&& 0xFF) <<< 40)

/-- Encodes the 4-byte payload of `MSG_QUICK_REPLY` (clamping out-of-range inputs safely). -/
@[export silo_beeper_encode_quick_reply_pay]
def encodeQuickReplyPay (slot replyId : UInt32) : UInt64 :=
  let s := if slot.toUInt64 < maxSlots then slot.toUInt64 else 0
  let r := if replyId.toUInt64 <= maxQuickReply then replyId.toUInt64 else 0
  s ||| (r <<< 8)

/-- Encodes the complete 8-byte header (with CRC-16-CCITT) for `MSG_QUICK_REPLY`.
    Transmit via `silo_usb_tx_word(hdr, 8)` followed by `silo_usb_tx_word(pay, 4)`. -/
@[export silo_beeper_encode_quick_reply_hdr]
def encodeQuickReplyHdr (slot replyId seq : UInt32) : UInt64 :=
  let pfx := packHeaderPrefix msgQuickReply 0 seq.toUInt64 quickReplyPayLen
  let pay := encodeQuickReplyPay slot replyId
  let crc := crc16Word4 (crc16Word6 crc16Init pfx) pay
  pfx ||| (crc <<< 48)

/-- Encodes the 2-byte payload of `MSG_READ_RECEIPT`. -/
@[export silo_beeper_encode_read_receipt_pay]
def encodeReadReceiptPay (slot : UInt32) : UInt64 :=
  if slot.toUInt64 < maxSlots then slot.toUInt64 else 0

/-- Encodes the complete 8-byte header (with CRC-16-CCITT) for `MSG_READ_RECEIPT`.
    Transmit via `silo_usb_tx_word(hdr, 8)` followed by `silo_usb_tx_word(pay, 2)`. -/
@[export silo_beeper_encode_read_receipt_hdr]
def encodeReadReceiptHdr (slot seq : UInt32) : UInt64 :=
  let pfx := packHeaderPrefix msgReadReceipt 0 seq.toUInt64 readReceiptPayLen
  let pay := encodeReadReceiptPay slot
  let crc := crc16Word2 (crc16Word6 crc16Init pfx) pay
  pfx ||| (crc <<< 48)

/-- Encodes the 4-byte payload of `MSG_ACK`: `[ackType, ackSeq, status, 0]`. -/
@[export silo_beeper_encode_ack_pay]
def encodeAckPay (ackType ackSeq status : UInt32) : UInt64 :=
  (ackType.toUInt64 &&& (0xFF : UInt64)) |||
  ((ackSeq.toUInt64 &&& (0xFF : UInt64)) <<< 8) |||
  ((status.toUInt64 &&& (0xFF : UInt64)) <<< 16)

/-- Encodes the complete 8-byte header (with CRC-16-CCITT) for `MSG_ACK`. -/
@[export silo_beeper_encode_ack_hdr]
def encodeAckHdr (ackType ackSeq status seq : UInt32) : UInt64 :=
  let pfx := packHeaderPrefix msgAck 0 seq.toUInt64 ackPayloadLen
  let pay := encodeAckPay ackType ackSeq status
  let crc := crc16Word4 (crc16Word6 crc16Init pfx) pay
  pfx ||| (crc <<< 48)

/-- Encodes the complete 8-byte header (with CRC-16-CCITT) for a 0-payload `MSG_PING`. -/
@[export silo_beeper_encode_ping_hdr]
def encodePingHdr (seq : UInt32) : UInt64 :=
  let pfx := packHeaderPrefix msgPing 0 seq.toUInt64 0
  let crc := crc16Word6 crc16Init pfx
  pfx ||| (crc <<< 48)

/-! ### Stateful Frame Validator over `el2_beeper_rx_read8` -/

private partial def readRxWordLoop (base idx rem acc : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return acc
  let b ← rxRead8 (base + idx).toUInt32
  let acc' := acc ||| ((b.toUInt64 &&& 0xFF) <<< (idx <<< 3))
  readRxWordLoop base (idx + 1) (rem - 1) acc'

private partial def crcRxRangeLoop (pos stop crc : UInt64) : BaseIO UInt64 := do
  if pos >= stop then return crc
  let b ← rxRead8 pos.toUInt32
  crcRxRangeLoop (pos + 1) stop (crc16Byte crc b.toUInt64)

/-- Validates a staged incoming USB Bulk OUT frame of `frameLen` bytes (`8..64`).
    Checks magic, message type, exact length, full CRC-16-CCITT, and inbox metadata bounds.
    Returns on success (bit 63 = 1):
      `[63]=1 | [48]=shouldBeep | [47:40]=slot | [31:24]=payloadLen |
       [23:16]=seq | [15:8]=flags | [7:0]=msgType`.
    Returns error code `1..5` (bit 63 = 0) on any violation. -/
@[export silo_beeper_validate_frame]
def validateFrame (frameLen : UInt32) : BaseIO UInt64 := do
  let flen := frameLen.toUInt64
  if flen < headerLen || flen > maxFrameLen then
    return errBadLen
  let hdrWord ← readRxWordLoop 0 0 8 0
  let parsed := parseHeader hdrWord
  if (parsed &&& okFlagBit) == 0 then
    return parsed
  let msgType    := parsed &&& 0xFF
  let flags      := (parsed >>> 8) &&& 0xFF
  let seq        := (parsed >>> 16) &&& 0xFF
  let payloadLen := (parsed >>> 24) &&& 0xFF
  let expectedCrc := (parsed >>> 32) &&& 0xFFFF
  if flen != headerLen + payloadLen then
    return errBadLen
  let crcHdr ← crcRxRangeLoop 0 6 crc16Init
  let crcFull ← crcRxRangeLoop headerLen (headerLen + payloadLen) crcHdr
  if crcFull != expectedCrc then
    return errBadCrc
  if msgType == msgInboxItem then
    let metaWord ← readRxWordLoop headerLen 0 6 0
    let mres := validateInboxMeta metaWord
    if (mres &&& okFlagBit) == 0 then
      return errBadMeta
    let slot := metaWord &&& 0xFF
    let shouldBeep : UInt64 :=
      if (flags &&& itemFlagAlertBeep) != 0 && (flags &&& itemFlagMuted) == 0 then 1 else 0
    return okFlagBit ||| (shouldBeep <<< 48) ||| (slot <<< 40) |||
           (payloadLen <<< 24) ||| (seq <<< 16) ||| (flags <<< 8) ||| msgType
  else
    return okFlagBit ||| (payloadLen <<< 24) ||| (seq <<< 16) ||| (flags <<< 8) ||| msgType

/-! ## 5. `@[secret]` Constant-Time Beeper Session Token Check -/

/-- 256-bit Beeper proxy / Matrix session binding key.
    Compiled with `target("+nofp+nosimd")`, `zero_call_used_regs("used")`,
    and zeroized via `lean_wipe_free_ctor` when the linear `@*` handle drops. -/
@[secret]
structure BeeperSessionKey where
  k0 : UInt64
  k1 : UInt64
  k2 : UInt64
  k3 : UInt64

@[secret]
def BeeperSessionKey.ctEq (a b : @& BeeperSessionKey) : UInt64 :=
  let d := (a.k0 ^^^ b.k0) ||| (a.k1 ^^^ b.k1) ||| (a.k2 ^^^ b.k2) ||| (a.k3 ^^^ b.k3)
  declassify% "beeper session token match" (CT.isZero64 d)

@[secret]
def checkSessionWords (w0 w1 w2 w3 : UInt64) : UInt64 :=
  -- Default provisioned Silo-EL2 <-> Mac USB proxy pairing token (ASCII: "SILO_BEEPER_2026_PROXY_KEY_EL2!!")
  let expected : @* BeeperSessionKey :=
    ⟨0x53494C4F5F424545, 0x5045525F32303236, 0x5F50524F58595F4B, 0x45595F454C322121⟩
  let presented : @* BeeperSessionKey := ⟨w0, w1, w2, w3⟩
  BeeperSessionKey.ctEq presented expected

/-- Constant-time verification of a 256-bit Beeper proxy/session token (`1` = valid, `0` = reject). -/
@[export silo_beeper_verify_token]
def verifySessionToken (w0 w1 w2 w3 : UInt64) : UInt64 :=
  checkSessionWords w0 w1 w2 w3

/-! ## 6. OLED Display Geometry, Palette & Touch Hit-Testing (`1344 × 2992`, `y >= 170`) -/

def displayWidth  : UInt64 := 1344
def displayHeight : UInt64 := 2992
def safeTopY      : UInt64 := 170  -- strictly below punch-hole camera (y = 0..150)

-- Interactive button IDs (`0..10`, `0xFF` = miss)
def btnThread0    : UInt64 := 0
def btnThread1    : UInt64 := 1
def btnThread2    : UInt64 := 2
def btnThread3    : UInt64 := 3
def btnReplyOk    : UInt64 := 4    -- "OK"
def btnReplyOmw   : UInt64 := 5    -- "ON MY WAY"
def btnReplyCall  : UInt64 := 6    -- "CALL ME"
def btnReplyYes   : UInt64 := 7    -- "YES"
def btnReplyNo    : UInt64 := 8    -- "NO"
def btnDialer     : UInt64 := 9    -- Switch back to Dialer UI
def btnMarkRead   : UInt64 := 10   -- Send explicit read receipt / refresh
def btnNone       : UInt64 := 0xFF

-- UI flags passed to `drawInbox` (bits 0..2 backward-compatible; bits 6..4 carry optional syncStatus 0..7)
def uiFlagProxyOnline  : UInt64 := 0x01
def uiFlagE2eeActive   : UInt64 := 0x02
def uiFlagTouchPressed : UInt64 := 0x04
def syncStatusShift    : UInt64 := 4
def syncStatusMask     : UInt64 := 0x70

-- Actionable sync status codes packed into `uiFlags[6:4]`
def syncStatusUnknown   : UInt64 := 0 -- legacy callers (uiFlags 0x00..0x07)
def syncStatusOk        : UInt64 := 1 -- "SYNCED N CHATS"
def syncStatusNeedToken : UInt64 := 2 -- "NEED TOKEN (401)"
def syncStatusOffline   : UInt64 := 3 -- "OFFLINE / NO WIFI"
def syncStatusTimeout   : UInt64 := 4 -- "HOST TIMEOUT"
def syncStatusNoHost    : UInt64 := 5 -- "NO HOST (SLOT 1)"
def syncStatusHttpErr   : UInt64 := 6 -- "HTTP SYNC ERROR"
def syncStatusSyncing   : UInt64 := 7 -- "SYNCING CHATS..."

@[inline]
def extractSyncStatus (uiFlags : UInt64) : UInt64 :=
  (uiFlags >>> syncStatusShift) &&& 0x7

/-- Packs `baseFlags` (bits 0..2) with `syncStatus` (0..7 in bits 6..4) for `silo_beeper_draw_inbox`. -/
@[export silo_beeper_pack_ui_flags]
def packUiFlags (baseFlags syncStatus : UInt32) : UInt32 :=
  let b := baseFlags.toUInt64 &&& 0x0F
  let s := syncStatus.toUInt64 &&& 0x07
  (b ||| (s <<< syncStatusShift)).toUInt32

/-- Maps `beeper_wifi_direct_sync` return value (`int32_t` cast to `uint32_t`) to `syncStatus` (`1..6`).
    - `rc >= 0` -> `1` (`SYNC_OK`)
    - `rc == -1` or `-6` -> `3` (`SYNC_OFFLINE`)
    - `rc == -2` -> `5` (`SYNC_NO_HOST`)
    - `rc == -3` or `-4` -> `4` (`SYNC_TIMEOUT`)
    - `rc == -401` or `-403` -> `2` (`SYNC_NEED_TOKEN`)
    - otherwise -> `6` (`SYNC_HTTP_ERR`) -/
@[export silo_beeper_sync_status_from_rc]
def syncStatusFromRc (rc : UInt32) : UInt32 :=
  let v := rc.toUInt64
  if v < 0x80000000 then syncStatusOk.toUInt32
  else if v == 0xFFFFFFFF || v == 0xFFFFFFFA then syncStatusOffline.toUInt32 -- -1, -6
  else if v == 0xFFFFFFFE then syncStatusNoHost.toUInt32                     -- -2
  else if v == 0xFFFFFFFD || v == 0xFFFFFFFC then syncStatusTimeout.toUInt32 -- -3, -4
  else if v == 0xFFFFFE6F || v == 0xFFFFFE6D then syncStatusNeedToken.toUInt32 -- -401, -403
  else syncStatusHttpErr.toUInt32

theorem beeper_sync_status_mapping_exact :
    extractSyncStatus (packUiFlags 0x03 2).toUInt64 = 2 ∧
    (packUiFlags 0x03 2 &&& 0x0F) = 0x03 ∧
    syncStatusFromRc 0 = 1 ∧
    syncStatusFromRc 4 = 1 ∧
    syncStatusFromRc 0xFFFFFFFF = 3 ∧
    syncStatusFromRc 0xFFFFFFFA = 3 ∧
    syncStatusFromRc 0xFFFFFFFE = 5 ∧
    syncStatusFromRc 0xFFFFFFFD = 4 ∧
    syncStatusFromRc 0xFFFFFFFC = 4 ∧
    syncStatusFromRc 0xFFFFFE6F = 2 ∧
    syncStatusFromRc 0xFFFFFE6D = 2 ∧
    syncStatusFromRc 0xFFFFFE0C = 6 := by -- -500
  decide

-- 32-bit ARGB8888 OLED dark palette (matches `SiloPhoneUi.lean` & `pixel_main.c`)
def colBg          : UInt64 := 0xFF0A101D
def colPanel       : UInt64 := 0xFF10192B
def colPanelSel    : UInt64 := 0xFF14283D
def colPanelBorder : UInt64 := 0xFF23344E
def colBtnBg       : UInt64 := 0xFF152238
def colBtnBorder   : UInt64 := 0xFF2A4060
def colPressFg     : UInt64 := 0xFF061019
def colEmerald     : UInt64 := 0xFF00FF9C
def colEmeraldDark : UInt64 := 0xFF0A3327
def colCyan        : UInt64 := 0xFF5CE1E6
def colCyanDark    : UInt64 := 0xFF0D2E38
def colBlue        : UInt64 := 0xFF4DA3FF
def colBlueDark    : UInt64 := 0xFF0E2544
def colIndigo      : UInt64 := 0xFF7B8CFF
def colIndigoDark  : UInt64 := 0xFF1B1F4A
def colPurple      : UInt64 := 0xFFC084FC
def colPurpleDark  : UInt64 := 0xFF2E1647
def colAmber       : UInt64 := 0xFFFFD166
def colAmberDark   : UInt64 := 0xFF33280E
def colRed         : UInt64 := 0xFFFF5C5C
def colRedDark     : UInt64 := 0xFF381218
def colWhite       : UInt64 := 0xFFE6EDF3
def colMuted       : UInt64 := 0xFF7D93B0

-- Geometry constants (every widget sits strictly within x ∈ [48..1296], y ∈ [170..2800])
def cardX   : UInt64 := 48
def cardW   : UInt64 := 1248
def cardH   : UInt64 := 304
def cardY0  : UInt64 := 328
def cardY1  : UInt64 := 660
def cardY2  : UInt64 := 992
def cardY3  : UInt64 := 1324

-- Status feedback strip between inbox and quick replies (`y = 1656..1796`, non-interactive)
def statusStripY : UInt64 := 1656
def statusStripH : UInt64 := 140

-- Quick-reply grid (`y = 1828..2340`)
def qrRow0Y : UInt64 := 1828
def qrRow1Y : UInt64 := 2100
def qrH     : UInt64 := 240

-- Bottom navigation bar (`y = 2380..2640`)
def navRowY : UInt64 := 2380
def navH    : UInt64 := 260

/-- Left X coordinate of button `b ∈ 0..10`. -/
def btnX (b : UInt64) : UInt64 :=
  if b <= 3 then cardX
  else if b == 4 then 48
  else if b == 5 then 692
  else if b == 6 then 48
  else if b == 7 then 560
  else if b == 8 then 944
  else if b == 9 then 48
  else if b == 10 then 692
  else 0

/-- Top Y coordinate of button `b ∈ 0..10`. -/
def btnY (b : UInt64) : UInt64 :=
  if b == 0 then cardY0
  else if b == 1 then cardY1
  else if b == 2 then cardY2
  else if b == 3 then cardY3
  else if b == 4 || b == 5 then qrRow0Y
  else if b == 6 || b == 7 || b == 8 then qrRow1Y
  else if b == 9 || b == 10 then navRowY
  else 0

/-- Width of button `b ∈ 0..10`. -/
def btnW (b : UInt64) : UInt64 :=
  if b <= 3 then cardW
  else if b == 4 || b == 5 then 604
  else if b == 6 then 480
  else if b == 7 || b == 8 then 352
  else if b == 9 || b == 10 then 604
  else 0

/-- Height of button `b ∈ 0..10`. -/
def btnH (b : UInt64) : UInt64 :=
  if b <= 3 then cardH
  else if b <= 8 then qrH
  else if b <= 10 then navH
  else 0

def btnCenterX (b : UInt64) : UInt64 :=
  btnX b + (btnW b >>> 1)

def btnCenterY (b : UInt64) : UInt64 :=
  btnY b + (btnH b >>> 1)

def inRect (x y rx ry rw rh : UInt64) : Bool :=
  x >= rx && x < rx + rw && y >= ry && y < ry + rh

def inBtn (x y b : UInt64) : Bool :=
  inRect x y (btnX b) (btnY b) (btnW b) (btnH b)

def rectsOverlap (x1 y1 w1 h1 x2 y2 w2 h2 : UInt64) : Bool :=
  x1 < x2 + w2 && x2 < x1 + w1 && y1 < y2 + h2 && y2 < y1 + h1

def buttonsOverlap (i j : UInt64) : Bool :=
  rectsOverlap (btnX i) (btnY i) (btnW i) (btnH i) (btnX j) (btnY j) (btnW j) (btnH j)

def buttonInSafeBounds (b : UInt64) : Bool :=
  btnW b > 0 && btnH b > 0 &&
  btnX b + btnW b <= displayWidth &&
  btnY b >= safeTopY &&
  btnY b + btnH b <= displayHeight

/-- Deterministic pure-Lean touch hit-testing for the Beeper Inbox + Quick-Reply UI.
    Returns `0..3` (thread select), `4..8` (quick reply), `9` (DIALER), `10` (MARK READ),
    or `0xFF` (miss). -/
@[export silo_beeper_hit_test]
def hitTest (x y : UInt32) : UInt32 :=
  let x64 := x.toUInt64
  let y64 := y.toUInt64
  if y64 < cardY0 || y64 >= navRowY + navH || x64 < cardX || x64 >= cardX + cardW then
    btnNone.toUInt32
  else if inBtn x64 y64 0  then 0
  else if inBtn x64 y64 1  then 1
  else if inBtn x64 y64 2  then 2
  else if inBtn x64 y64 3  then 3
  else if inBtn x64 y64 4  then 4
  else if inBtn x64 y64 5  then 5
  else if inBtn x64 y64 6  then 6
  else if inBtn x64 y64 7  then 7
  else if inBtn x64 y64 8  then 8
  else if inBtn x64 y64 9  then 9
  else if inBtn x64 y64 10 then 10
  else btnNone.toUInt32

/-- Maps a quick-reply button (`4..8`) to its `SBP1` `replyId` (`0..4`), or `0xFF` otherwise. -/
@[export silo_beeper_btn_to_reply]
def buttonToReplyId (btn : UInt32) : UInt32 :=
  let b := btn.toUInt64
  if b >= btnReplyOk && b <= btnReplyNo then
    (b - btnReplyOk).toUInt32
  else
    btnNone.toUInt32

/-! ## 7. Kernel-Verified Protocol & UI Layout Proofs (`decide`) -/

section CrcProofs
set_option maxRecDepth 16384

/-- Standard CRC-16/CCITT-FALSE check over `"123456789"` == `0x29B1`. -/
theorem crc16_ccitt_standard_vector :
    let c := crc16Byte crc16Init 0x31
    let c := crc16Byte c 0x32
    let c := crc16Byte c 0x33
    let c := crc16Byte c 0x34
    let c := crc16Byte c 0x35
    let c := crc16Byte c 0x36
    let c := crc16Byte c 0x37
    let c := crc16Byte c 0x38
    let c := crc16Byte c 0x39
    c = 0x29B1 := by
  decide

/-- Every `(slot ∈ 0..3, replyId ∈ 0..4)` quick-reply header parses cleanly with exact CRC-16,
    `msgType = 3`, `payloadLen = 4`, and matches its encoded payload. -/
theorem quick_reply_roundtrip_all_slots_and_replies :
    ∀ (s : Fin 4) (r : Fin 5),
      let su := (UInt64.ofNat s.val).toUInt32
      let ru := (UInt64.ofNat r.val).toUInt32
      let hdr := encodeQuickReplyHdr su ru 0x42
      let pay := encodeQuickReplyPay su ru
      let parsed := parseHeader hdr
      let expectedCrc := crc16Word4 (crc16Word6 crc16Init hdr) pay
      (parsed &&& okFlagBit) = okFlagBit ∧
      (parsed &&& 0xFF) = msgQuickReply ∧
      ((parsed >>> 16) &&& 0xFF) = 0x42 ∧
      ((parsed >>> 24) &&& 0xFF) = quickReplyPayLen ∧
      ((parsed >>> 32) &&& 0xFFFF) = expectedCrc ∧
      (pay &&& 0xFF) = UInt64.ofNat s.val ∧
      ((pay >>> 8) &&& 0xFF) = UInt64.ofNat r.val := by
  decide

/-- Every `slot ∈ 0..3` read-receipt frame parses cleanly with exact CRC-16,
    `msgType = 5`, `payloadLen = 2`. -/
theorem read_receipt_roundtrip_all_slots :
    ∀ (s : Fin 4),
      let su := (UInt64.ofNat s.val).toUInt32
      let hdr := encodeReadReceiptHdr su 0x19
      let pay := encodeReadReceiptPay su
      let parsed := parseHeader hdr
      let expectedCrc := crc16Word2 (crc16Word6 crc16Init hdr) pay
      (parsed &&& okFlagBit) = okFlagBit ∧
      (parsed &&& 0xFF) = msgReadReceipt ∧
      ((parsed >>> 24) &&& 0xFF) = readReceiptPayLen ∧
      ((parsed >>> 32) &&& 0xFFFF) = expectedCrc ∧
      (pay &&& 0xFF) = UInt64.ofNat s.val := by
  decide

/-- ACK and PING encoders produce valid `SBP1` headers with matching CRCs. -/
theorem ack_and_ping_headers_valid :
    let ah := encodeAckHdr 1 7 0 9
    let ap := encodeAckPay 1 7 0
    let aparsed := parseHeader ah
    let ph := encodePingHdr 3
    let pparsed := parseHeader ph
    (aparsed &&& okFlagBit) = okFlagBit ∧
    (aparsed &&& 0xFF) = msgAck ∧
    ((aparsed >>> 32) &&& 0xFFFF) = crc16Word4 (crc16Word6 crc16Init ah) ap ∧
    (pparsed &&& okFlagBit) = okFlagBit ∧
    (pparsed &&& 0xFF) = msgPing ∧
    ((pparsed >>> 32) &&& 0xFFFF) = crc16Word6 crc16Init ph := by
  decide

end CrcProofs

/-- Legacy single-byte ASCII commands (`'F'`, `'P'`, `'U'`, `'B'`), invalid types, and
    oversized/mismatched payload lengths are strictly rejected by `parseHeader`. -/
theorem bad_magic_type_and_len_rejected :
    parseHeader 0x0000000000000046 = errBadMagic ∧ -- 'F'
    parseHeader 0x0000000000000050 = errBadMagic ∧ -- 'P'
    parseHeader 0x0000000000000055 = errBadMagic ∧ -- 'U'
    parseHeader 0x0000000000000042 = errBadMagic ∧ -- 'B'
    parseHeader (packHeaderPrefix 0 0 1 4) = errBadType ∧
    parseHeader (packHeaderPrefix 9 0 1 4) = errBadType ∧
    parseHeader (packHeaderPrefix msgTextReply 0 1 2) = errBadLen ∧
    parseHeader (packHeaderPrefix msgTextReply 0 1 51) = errBadLen ∧
    parseHeader (packHeaderPrefix msgInboxItem 0 1 57) = errBadLen ∧
    parseHeader (packHeaderPrefix msgInboxItem 0 1 10) = errBadLen ∧
    parseHeader (packHeaderPrefix msgQuickReply 0 1 5) = errBadLen := by
  decide

private def packInboxMeta (slot net unread hr mn : UInt64) : UInt64 :=
  slot ||| (net <<< 8) ||| (unread <<< 16) ||| (hr <<< 24) ||| (mn <<< 32)

/-- Inbox metadata validator enforces exact bounds on slot, network, unread, hour, minute. -/
theorem inbox_meta_bounds_enforced :
    -- Valid: slot=3, net=4(Slack), unread=99, 23:59
    (validateInboxMeta (packInboxMeta 3 4 99 23 59) &&& okFlagBit) = okFlagBit ∧
    -- Invalid slot=4
    validateInboxMeta (packInboxMeta 4 0 1 12 30) = errBadMeta ∧
    -- Invalid network=8
    validateInboxMeta (packInboxMeta 0 8 1 12 30) = errBadMeta ∧
    -- Invalid unread=100
    validateInboxMeta (packInboxMeta 0 1 100 12 30) = errBadMeta ∧
    -- Invalid hour=24
    validateInboxMeta (packInboxMeta 0 1 1 24 30) = errBadMeta ∧
    -- Invalid minute=60
    validateInboxMeta (packInboxMeta 0 1 1 12 60) = errBadMeta := by
  decide

/-- Every interactive button `0..10` has its center hit its exact button ID. -/
theorem all_beeper_centers_hit_exact_btn :
    ∀ b : Fin 11,
      hitTest (btnCenterX (UInt64.ofNat b.val)).toUInt32
              (btnCenterY (UInt64.ofNat b.val)).toUInt32 =
        (UInt64.ofNat b.val).toUInt32 := by
  decide

/-- Every interactive button's top-left and bottom-right interior corners hit its exact ID. -/
theorem all_beeper_corners_hit_exact_btn :
    ∀ b : Fin 11,
      let bu := UInt64.ofNat b.val
      hitTest (btnX bu).toUInt32 (btnY bu).toUInt32 = bu.toUInt32 ∧
      hitTest (btnX bu + btnW bu - 1).toUInt32 (btnY bu + btnH bu - 1).toUInt32 = bu.toUInt32 := by
  decide

/-- No two distinct interactive buttons among `0..10` ever overlap. -/
theorem beeper_buttons_never_overlap :
    ∀ i j : Fin 11, i ≠ j →
      buttonsOverlap (UInt64.ofNat i.val) (UInt64.ofNat j.val) = false := by
  decide

/-- Every interactive button lies strictly below the punch-hole camera (`y >= 170`)
    and inside the Pixel 9 Pro XL OLED bounds (`1344 × 2992`). -/
theorem all_beeper_buttons_in_safe_oled_bounds :
    ∀ b : Fin 11, buttonInSafeBounds (UInt64.ofNat b.val) = true := by
  decide

/-- Punch-hole camera band (`y < 170`), header, status strip, and inter-button gaps miss (`0xFF`). -/
theorem beeper_punch_hole_and_gaps_miss :
    hitTest 672 0 = 0xFF ∧
    hitTest 672 150 = 0xFF ∧
    hitTest 672 169 = 0xFF ∧
    hitTest 672 240 = 0xFF ∧
    hitTest 672 646 = 0xFF ∧
    hitTest 672 1720 = 0xFF ∧
    hitTest 672 1950 = 0xFF ∧
    hitTest 544 2220 = 0xFF ∧
    hitTest 672 2510 = 0xFF ∧
    hitTest 672 2750 = 0xFF := by
  decide

/-- Quick-reply button mapping covers `4..8 -> 0..4` and rejects non-reply buttons. -/
theorem quick_reply_button_mapping :
    buttonToReplyId 4 = 0 ∧
    buttonToReplyId 5 = 1 ∧
    buttonToReplyId 6 = 2 ∧
    buttonToReplyId 7 = 3 ∧
    buttonToReplyId 8 = 4 ∧
    buttonToReplyId 0 = 0xFF ∧
    buttonToReplyId 9 = 0xFF ∧
    buttonToReplyId 10 = 0xFF := by
  decide

/-! ## 8. Zero-Allocation Framebuffer Drawing Helpers -/

@[inline]
private def fillRect (x y w h color : UInt64) : BaseIO Unit :=
  fbFillRect x.toUInt32 y.toUInt32 w.toUInt32 h.toUInt32 color.toUInt32

@[inline]
private def drawCh (x y ch scale fg bg : UInt64) : BaseIO Unit :=
  fbDrawChar x.toUInt32 y.toUInt32 ch.toUInt32 scale.toUInt32 fg.toUInt32 bg.toUInt32

private def drawBorderBox (x y w h t fillCol borderCol : UInt64) : BaseIO Unit := do
  fillRect x y w h borderCol
  fillRect (x + t) (y + t) (w - (t <<< 1)) (h - (t <<< 1)) fillCol

@[inline]
private def pack4 (c0 c1 c2 c3 : UInt64) : UInt64 :=
  c0 ||| (c1 <<< 8) ||| (c2 <<< 16) ||| (c3 <<< 24)

@[inline]
private def pack8 (c0 c1 c2 c3 c4 c5 c6 c7 : UInt64) : UInt64 :=
  c0 ||| (c1 <<< 8) ||| (c2 <<< 16) ||| (c3 <<< 24) |||
  (c4 <<< 32) ||| (c5 <<< 40) ||| (c6 <<< 48) ||| (c7 <<< 56)

private partial def drawPackedLoop (x y step scale fg bg packed rem : UInt64) : BaseIO Unit := do
  if rem == 0 then return ()
  drawCh x y (packed &&& 0xFF) scale fg bg
  drawPackedLoop (x + step) y step scale fg bg (packed >>> 8) (rem - 1)

@[inline]
private def drawPacked (x y scale fg bg packed len : UInt64) : BaseIO Unit :=
  drawPackedLoop x y (scale <<< 3) scale fg bg packed len

private partial def countUnit (val unit acc : UInt64) : UInt64 :=
  if val >= unit && acc < 9 then
    countUnit (val - unit) unit (acc + 1)
  else
    acc

private partial def subUnit (val unit count : UInt64) : UInt64 :=
  if count == 0 then val
  else subUnit (val - unit) unit (count - 1)

private def drawDec2 (x y scale fg bg val : UInt64) : BaseIO Unit := do
  let step := scale <<< 3
  let v := if val <= 99 then val else 99
  let d1 := countUnit v 10 0
  let r1 := subUnit v 10 d1
  drawCh x y (0x30 + d1) scale fg bg
  drawCh (x + step) y (0x30 + r1) scale fg bg

private def drawDec3Spaced (x y scale fg bg val : UInt64) : BaseIO Unit := do
  let step := scale <<< 3
  let v := if val <= 999 then val else 999
  let d2 := countUnit v 100 0
  let r2 := subUnit v 100 d2
  let d1 := countUnit r2 10 0
  let r1 := subUnit r2 10 d1
  let c2 := if d2 == 0 then 0x20 else 0x30 + d2
  let c1 := if d2 == 0 && d1 == 0 then 0x20 else 0x30 + d1
  drawCh x y c2 scale fg bg
  drawCh (x + step) y c1 scale fg bg
  drawCh (x + (step <<< 1)) y (0x30 + r1) scale fg bg

/-- Draws up to `maxChars` sanitized ASCII characters read via `el2_beeper_slot_char`. -/
private partial def drawSlotTextLoop
    (slot field idx maxChars x y step scale fg bg : UInt64) : BaseIO Unit := do
  if idx >= maxChars then return ()
  let ch32 ← slotChar slot.toUInt32 field.toUInt32 idx.toUInt32
  let ch := ch32.toUInt64 &&& 0xFF
  if ch == 0 then return ()
  let safeCh := if ch >= 0x20 && ch <= 0x7E then ch else 0x20
  drawCh x y safeCh scale fg bg
  drawSlotTextLoop slot field (idx + 1) maxChars (x + step) y step scale fg bg

/-! ## 9. Network Badge Styles & Beeper OLED UI Renderer -/

private def netLabelPacked (net : UInt64) : UInt64 :=
  if net == netImessage then pack4 0x49 0x4D 0x53 0x47      -- "IMSG"
  else if net == netWhatsApp then pack4 0x57 0x41 0x50 0x50 -- "WAPP"
  else if net == netSignal then pack4 0x53 0x47 0x4E 0x4C   -- "SGNL"
  else if net == netSms then pack4 0x53 0x4D 0x53 0x20      -- "SMS "
  else if net == netSlack then pack4 0x53 0x4C 0x43 0x4B    -- "SLCK"
  else if net == netTelegram then pack4 0x54 0x47 0x52 0x4D -- "TGRM"
  else if net == netMatrix then pack4 0x4D 0x54 0x52 0x58   -- "MTRX"
  else pack4 0x4F 0x54 0x48 0x52                            -- "OTHR"

private def netFgColor (net : UInt64) : UInt64 :=
  if net == netImessage then colBlue
  else if net == netWhatsApp then colEmerald
  else if net == netSignal then colIndigo
  else if net == netSms then colCyan
  else if net == netSlack then colPurple
  else if net == netTelegram then colCyan
  else if net == netMatrix then colAmber
  else colMuted

private def netBgColor (net : UInt64) : UInt64 :=
  if net == netImessage then colBlueDark
  else if net == netWhatsApp then colEmeraldDark
  else if net == netSignal then colIndigoDark
  else if net == netSms then colCyanDark
  else if net == netSlack then colPurpleDark
  else if net == netTelegram then colCyanDark
  else if net == netMatrix then colAmberDark
  else colPanel

/-- Renders the Beeper top header bar (`y = 170..300`, strictly below punch-hole camera). -/
private def drawHeaderBar (batteryPct uiFlags totalUnread : UInt64) : BaseIO Unit := do
  -- Top cyan accent stripe strictly at y = 170..176
  fillRect 48 170 1248 6 colCyan
  -- Header box (y = 188..300)
  drawBorderBox 48 188 1248 112 2 colPanel colPanelBorder

  -- Brand: "BEEPER" (6 chars × 32 px = 192 px at scale 4 -> x = 72..264, y = 228)
  drawPacked 72 228 4 colCyan colPanel
    (pack8 0x42 0x45 0x45 0x50 0x45 0x52 0x20 0x20) 6

  -- Badge 1: Link / Sync Status (`x = 296, y = 210, w = 212, h = 68`)
  let usbOk := (uiFlags &&& uiFlagProxyOnline) != 0
  let sstat := extractSyncStatus uiFlags
  let uBg :=
    if sstat == syncStatusNeedToken || sstat == syncStatusHttpErr then colRedDark
    else if sstat == syncStatusOffline || sstat == syncStatusTimeout || sstat == syncStatusNoHost then colAmberDark
    else if sstat == syncStatusSyncing then colCyanDark
    else if sstat == syncStatusOk || usbOk then colEmeraldDark
    else colAmberDark
  let uFg :=
    if sstat == syncStatusNeedToken || sstat == syncStatusHttpErr then colRed
    else if sstat == syncStatusOffline || sstat == syncStatusTimeout || sstat == syncStatusNoHost then colAmber
    else if sstat == syncStatusSyncing then colCyan
    else if sstat == syncStatusOk || usbOk then colEmerald
    else colAmber
  drawBorderBox 296 210 212 68 2 uBg uFg
  if sstat == syncStatusNeedToken then
    -- "401ERR"
    drawPacked 330 232 3 uFg uBg (pack8 0x34 0x30 0x31 0x45 0x52 0x52 0x20 0x20) 6
  else if sstat == syncStatusOffline then
    -- "NO NET"
    drawPacked 330 232 3 uFg uBg (pack8 0x4E 0x4F 0x20 0x4E 0x45 0x54 0x20 0x20) 6
  else if sstat == syncStatusTimeout then
    -- "TMOERR"
    drawPacked 330 232 3 uFg uBg (pack8 0x54 0x4D 0x4F 0x45 0x52 0x52 0x20 0x20) 6
  else if sstat == syncStatusNoHost then
    -- "NOHOST"
    drawPacked 330 232 3 uFg uBg (pack8 0x4E 0x4F 0x48 0x4F 0x53 0x54 0x20 0x20) 6
  else if sstat == syncStatusHttpErr then
    -- "APIERR"
    drawPacked 330 232 3 uFg uBg (pack8 0x41 0x50 0x49 0x45 0x52 0x52 0x20 0x20) 6
  else if sstat == syncStatusSyncing then
    -- "SYNC.."
    drawPacked 330 232 3 uFg uBg (pack8 0x53 0x59 0x4E 0x43 0x2E 0x2E 0x20 0x20) 6
  else if sstat == syncStatusOk then
    -- "API:OK"
    drawPacked 330 232 3 uFg uBg (pack8 0x41 0x50 0x49 0x3A 0x4F 0x4B 0x20 0x20) 6
  else if usbOk then
    -- "USB:ON"
    drawPacked 330 232 3 uFg uBg
      (pack8 0x55 0x53 0x42 0x3A 0x4F 0x4E 0x20 0x20) 6
  else
    -- "USB:--"
    drawPacked 330 232 3 uFg uBg
      (pack8 0x55 0x53 0x42 0x3A 0x2D 0x2D 0x20 0x20) 6

  -- Badge 2: E2EE Vault Key (`x = 524, y = 210, w = 212, h = 68`)
  let e2eOk := (uiFlags &&& uiFlagE2eeActive) != 0
  let eBg := if e2eOk then colCyanDark else colPanel
  let eFg := if e2eOk then colCyan else colMuted
  drawBorderBox 524 210 212 68 2 eBg eFg
  if e2eOk then
    -- "E2E:OK"
    drawPacked 558 232 3 eFg eBg
      (pack8 0x45 0x32 0x45 0x3A 0x4F 0x4B 0x20 0x20) 6
  else
    -- "E2E:--"
    drawPacked 558 232 3 eFg eBg
      (pack8 0x45 0x32 0x45 0x3A 0x2D 0x2D 0x20 0x20) 6

  -- Badge 3: Unread Count (`x = 752, y = 210, w = 224, h = 68`)
  let hasUnread := totalUnread > 0
  let nBg := if hasUnread then colAmberDark else colPanel
  let nFg := if hasUnread then colAmber else colMuted
  drawBorderBox 752 210 224 68 2 nBg nFg
  -- "NEW:" + XX
  drawPacked 776 232 3 nFg nBg (pack4 0x4E 0x45 0x57 0x3A) 4
  drawDec2 876 232 3 nFg nBg totalUnread

  -- Badge 4: Battery % (`x = 992, y = 210, w = 280, h = 68`)
  let batKnown := batteryPct <= 100
  let bBg :=
    if !batKnown then colPanel
    else if batteryPct >= 30 then colEmeraldDark
    else if batteryPct >= 15 then colAmberDark
    else colRedDark
  let bFg :=
    if !batKnown then colMuted
    else if batteryPct >= 30 then colEmerald
    else if batteryPct >= 15 then colAmber
    else colRed
  drawBorderBox 992 210 280 68 2 bBg bFg
  drawPacked 1012 232 3 bFg bBg (pack4 0x42 0x41 0x54 0x3A) 4
  if batKnown then
    drawDec3Spaced 1108 232 3 bFg bBg batteryPct
    drawCh 1180 232 0x25 3 bFg bBg -- '%'
  else
    drawPacked 1108 232 3 bFg bBg (pack4 0x20 0x2D 0x2D 0x25) 4

/-- Renders one inbox thread card (`slot ∈ 0..3`) at its exact hit-test rectangle. -/
private def drawThreadCard (slot selectedSlot pressedBtn : UInt64) : BaseIO Unit := do
  let x := btnX slot
  let y := btnY slot
  let w := btnW slot
  let h := btnH slot
  let isSel := slot == selectedSlot
  let isDown := slot == pressedBtn
  let sm ← slotMeta slot.toUInt32
  let present := (sm >>> 40) &&& 1
  let net     := sm &&& 0xFF
  let unread  := (sm >>> 8) &&& 0xFF
  let hour    := (sm >>> 16) &&& 0xFF
  let minute  := (sm >>> 24) &&& 0xFF
  let flags   := (sm >>> 32) &&& 0xFF

  let bg :=
    if isDown then colEmeraldDark
    else if isSel then colPanelSel
    else colPanel
  let bd :=
    if isDown then colWhite
    else if isSel then colEmerald
    else if unread > 0 && present == 1 then colCyan
    else colPanelBorder
  let thick : UInt64 := if isSel || isDown then 4 else 2
  drawBorderBox x y w h thick bg bd

  -- Left active accent bar on selected thread
  if isSel then
    fillRect (x + 6) (y + 20) 10 (h - 40) colEmerald

  if present == 0 then
    -- Empty slot placeholder
    drawPacked (x + 48) (y + 132) 3 colMuted bg
      (pack8 0x5B 0x45 0x4D 0x50 0x54 0x59 0x20 0x54) 8
    drawPacked (x + 240) (y + 132) 3 colMuted bg
      (pack8 0x48 0x52 0x45 0x41 0x44 0x20 0x53 0x4C) 8
    drawPacked (x + 432) (y + 132) 3 colMuted bg
      (pack4 0x4F 0x54 0x5D 0x20) 3
  else
    -- Row 1 (y + 28): Network badge pill + Sender + E2E + Time + Unread pill
    let nFg := netFgColor net
    let nBg := netBgColor net
    drawBorderBox (x + 32) (y + 26) 152 64 2 nBg nFg
    drawPacked (x + 60) (y + 46) 3 nFg nBg (netLabelPacked net) 4

    -- Sender (up to 16 chars at scale 4 -> 32 px/char = 512 px, x + 208 .. x + 720)
    drawSlotTextLoop slot 0 0 16 (x + 208) (y + 42) 32 4 colWhite bg

    -- E2EE indicator if set (x + 760, scale 3)
    if (flags &&& itemFlagE2ee) != 0 then
      drawPacked (x + 760) (y + 46) 3 colEmerald bg
        (pack8 0x5B 0x45 0x32 0x45 0x5D 0x20 0x20 0x20) 5

    -- Timestamp HH:MM (x + 920, scale 3 -> 5 chars × 24 = 120 px)
    drawDec2 (x + 920) (y + 46) 3 colMuted bg hour
    drawCh (x + 968) (y + 46) 0x3A 3 colMuted bg -- ':'
    drawDec2 (x + 992) (y + 46) 3 colMuted bg minute

    -- Unread pill (x + 1096, w = 120, h = 60)
    if unread > 0 then
      drawBorderBox (x + 1096) (y + 28) 120 60 2 colEmeraldDark colEmerald
      drawDec2 (x + 1132) (y + 46) 3 colEmerald colEmeraldDark unread
    else
      drawBorderBox (x + 1096) (y + 28) 120 60 2 colBg colPanelBorder
      drawPacked (x + 1132) (y + 46) 3 colMuted colBg (pack4 0x4F 0x4B 0x20 0x20) 2

    -- Hairline divider inside card
    fillRect (x + 32) (y + 112) (w - 64) 2 colPanelBorder

    -- Row 2 (y + 152): Message preview (up to 32 chars at scale 4 -> 32 px/char = 1024 px, or scale 3 -> 24 px = 768 px)
    -- Use scale 4? 32 * 32 = 1024 <= 1184 px! Crisp & super readable on 6.8" OLED!
    let prevFg := if unread > 0 then colWhite else colMuted
    drawSlotTextLoop slot 1 0 32 (x + 40) (y + 156) 32 4 prevFg bg

private partial def countPresentSlotsLoop (slot acc : UInt64) : BaseIO UInt64 := do
  if slot >= maxSlots then return acc
  let sm ← slotMeta slot.toUInt32
  let add : UInt64 := if ((sm >>> 40) &&& 1) == 1 then 1 else 0
  countPresentSlotsLoop (slot + 1) (acc + add)

/-- Renders an actionable empty-state / error status banner in the top card slot (`y = 328..632`). -/
private def drawEmptyStatusBanner (uiFlags presentCount : UInt64) : BaseIO Unit := do
  let x := cardX
  let y := cardY0
  let w := cardW
  let h := cardH
  let rawStat := extractSyncStatus uiFlags
  let usbOk := (uiFlags &&& uiFlagProxyOnline) != 0
  let sstat :=
    if rawStat != syncStatusUnknown then rawStat
    else if usbOk then syncStatusOk
    else syncStatusUnknown
  let isErr := sstat == syncStatusNeedToken || sstat == syncStatusHttpErr
  let isWarn := sstat == syncStatusOffline || sstat == syncStatusTimeout ||
                sstat == syncStatusNoHost || sstat == syncStatusUnknown
  let bg :=
    if isErr then colRedDark
    else if isWarn then colAmberDark
    else if sstat == syncStatusSyncing then colCyanDark
    else colEmeraldDark
  let fg :=
    if isErr then colRed
    else if isWarn then colAmber
    else if sstat == syncStatusSyncing then colCyan
    else colEmerald
  drawBorderBox x y w h 4 bg fg
  fillRect 56 352 12 256 fg
  if sstat == syncStatusNeedToken then
    -- "NEED TOKEN (401)" (scale 5 -> x+56, y+68)
    drawPacked (x + 56) (y + 68) 5 fg bg (pack8 0x4E 0x45 0x45 0x44 0x20 0x54 0x4F 0x4B) 8
    drawPacked (x + 376) (y + 68) 5 fg bg (pack8 0x45 0x4E 0x20 0x28 0x34 0x30 0x31 0x29) 8
    -- "SET VAULT SLOT 0 OR RE-AUTH" (scale 3 -> x+56, y+176)
    drawPacked (x + 56) (y + 176) 3 colWhite bg (pack8 0x53 0x45 0x54 0x20 0x56 0x41 0x55 0x4C) 8
    drawPacked (x + 248) (y + 176) 3 colWhite bg (pack8 0x54 0x20 0x53 0x4C 0x4F 0x54 0x20 0x30) 8
    drawPacked (x + 440) (y + 176) 3 colWhite bg (pack8 0x20 0x4F 0x52 0x20 0x52 0x45 0x2D 0x41) 8
    drawPacked (x + 632) (y + 176) 3 colWhite bg (pack4 0x55 0x54 0x48 0x20) 3
  else if sstat == syncStatusOffline then
    -- "OFFLINE / NO WIFI"
    drawPacked (x + 56) (y + 68) 5 fg bg (pack8 0x4F 0x46 0x46 0x4C 0x49 0x4E 0x45 0x20) 8
    drawPacked (x + 376) (y + 68) 5 fg bg (pack8 0x2F 0x20 0x4E 0x4F 0x20 0x57 0x49 0x46) 8
    drawCh (x + 696) (y + 68) 0x49 5 fg bg
    -- "CONNECT WI-FI IN SETTINGS"
    drawPacked (x + 56) (y + 176) 3 colWhite bg (pack8 0x43 0x4F 0x4E 0x4E 0x45 0x43 0x54 0x20) 8
    drawPacked (x + 248) (y + 176) 3 colWhite bg (pack8 0x57 0x49 0x2D 0x46 0x49 0x20 0x49 0x4E) 8
    drawPacked (x + 440) (y + 176) 3 colWhite bg (pack8 0x20 0x53 0x45 0x54 0x54 0x49 0x4E 0x47) 8
    drawCh (x + 632) (y + 176) 0x53 3 colWhite bg
  else if sstat == syncStatusTimeout then
    -- "HOST TIMEOUT"
    drawPacked (x + 56) (y + 68) 5 fg bg (pack8 0x48 0x4F 0x53 0x54 0x20 0x54 0x49 0x4D) 8
    drawPacked (x + 376) (y + 68) 5 fg bg (pack4 0x45 0x4F 0x55 0x54) 4
    -- "CHECK SLOT 1 IP & :23373"
    drawPacked (x + 56) (y + 176) 3 colWhite bg (pack8 0x43 0x48 0x45 0x43 0x4B 0x20 0x53 0x4C) 8
    drawPacked (x + 248) (y + 176) 3 colWhite bg (pack8 0x4F 0x54 0x20 0x31 0x20 0x49 0x50 0x20) 8
    drawPacked (x + 440) (y + 176) 3 colWhite bg (pack8 0x26 0x20 0x3A 0x32 0x33 0x33 0x37 0x33) 8
  else if sstat == syncStatusNoHost then
    -- "NO HOST (SLOT 1)"
    drawPacked (x + 56) (y + 68) 5 fg bg (pack8 0x4E 0x4F 0x20 0x48 0x4F 0x53 0x54 0x20) 8
    drawPacked (x + 376) (y + 68) 5 fg bg (pack8 0x28 0x53 0x4C 0x4F 0x54 0x20 0x31 0x29) 8
    -- "UNLOCK VAULT & SET IP:PORT"
    drawPacked (x + 56) (y + 176) 3 colWhite bg (pack8 0x55 0x4E 0x4C 0x4F 0x43 0x4B 0x20 0x56) 8
    drawPacked (x + 248) (y + 176) 3 colWhite bg (pack8 0x41 0x55 0x4C 0x54 0x20 0x26 0x20 0x53) 8
    drawPacked (x + 440) (y + 176) 3 colWhite bg (pack8 0x45 0x54 0x20 0x49 0x50 0x3A 0x50 0x4F) 8
    drawPacked (x + 632) (y + 176) 3 colWhite bg (pack4 0x52 0x54 0x20 0x20) 2
  else if sstat == syncStatusHttpErr then
    -- "HTTP SYNC ERROR"
    drawPacked (x + 56) (y + 68) 5 fg bg (pack8 0x48 0x54 0x54 0x50 0x20 0x53 0x59 0x4E) 8
    drawPacked (x + 376) (y + 68) 5 fg bg (pack8 0x43 0x20 0x45 0x52 0x52 0x4F 0x52 0x20) 7
    -- "CHECK BEEPER DESKTOP API"
    drawPacked (x + 56) (y + 176) 3 colWhite bg (pack8 0x43 0x48 0x45 0x43 0x4B 0x20 0x42 0x45) 8
    drawPacked (x + 248) (y + 176) 3 colWhite bg (pack8 0x45 0x50 0x45 0x52 0x20 0x44 0x45 0x53) 8
    drawPacked (x + 440) (y + 176) 3 colWhite bg (pack8 0x4B 0x54 0x4F 0x50 0x20 0x41 0x50 0x49) 8
  else if sstat == syncStatusSyncing then
    -- "SYNCING CHATS..."
    drawPacked (x + 56) (y + 68) 5 fg bg (pack8 0x53 0x59 0x4E 0x43 0x49 0x4E 0x47 0x20) 8
    drawPacked (x + 376) (y + 68) 5 fg bg (pack8 0x43 0x48 0x41 0x54 0x53 0x2E 0x2E 0x2E) 8
    -- "CONTACTING BEEPER DESKTOP"
    drawPacked (x + 56) (y + 176) 3 colWhite bg (pack8 0x43 0x4F 0x4E 0x54 0x41 0x43 0x54 0x49) 8
    drawPacked (x + 248) (y + 176) 3 colWhite bg (pack8 0x4E 0x47 0x20 0x42 0x45 0x45 0x50 0x45) 8
    drawPacked (x + 440) (y + 176) 3 colWhite bg (pack8 0x52 0x20 0x44 0x45 0x53 0x4B 0x54 0x4F) 8
    drawCh (x + 632) (y + 176) 0x50 3 colWhite bg
  else if sstat == syncStatusOk then
    -- "SYNCED N CHATS"
    drawPacked (x + 56) (y + 68) 5 fg bg (pack8 0x53 0x59 0x4E 0x43 0x45 0x44 0x20 0x20) 7
    drawCh (x + 336) (y + 68) (0x30 + (if presentCount <= 9 then presentCount else 9)) 5 fg bg
    drawPacked (x + 376) (y + 68) 5 fg bg (pack8 0x20 0x43 0x48 0x41 0x54 0x53 0x20 0x20) 6
    -- "NO RECENT MESSAGES IN INBOX"
    drawPacked (x + 56) (y + 176) 3 colWhite bg (pack8 0x4E 0x4F 0x20 0x52 0x45 0x43 0x45 0x4E) 8
    drawPacked (x + 248) (y + 176) 3 colWhite bg (pack8 0x54 0x20 0x4D 0x45 0x53 0x53 0x41 0x47) 8
    drawPacked (x + 440) (y + 176) 3 colWhite bg (pack8 0x45 0x53 0x20 0x49 0x4E 0x20 0x49 0x4E) 8
    drawPacked (x + 632) (y + 176) 3 colWhite bg (pack4 0x42 0x4F 0x58 0x20) 3
  else
    -- "NOT SYNCED YET"
    drawPacked (x + 56) (y + 68) 5 fg bg (pack8 0x4E 0x4F 0x54 0x20 0x53 0x59 0x4E 0x43) 8
    drawPacked (x + 376) (y + 68) 5 fg bg (pack8 0x45 0x44 0x20 0x59 0x45 0x54 0x20 0x20) 6
    -- "CONNECT WI-FI OR USB PROXY"
    drawPacked (x + 56) (y + 176) 3 colWhite bg (pack8 0x43 0x4F 0x4E 0x4E 0x45 0x43 0x54 0x20) 8
    drawPacked (x + 248) (y + 176) 3 colWhite bg (pack8 0x57 0x49 0x2D 0x46 0x49 0x20 0x4F 0x52) 8
    drawPacked (x + 440) (y + 176) 3 colWhite bg (pack8 0x20 0x55 0x53 0x42 0x20 0x50 0x52 0x4F) 8
    drawPacked (x + 632) (y + 176) 3 colWhite bg (pack4 0x58 0x59 0x20 0x20) 2

private partial def drawAllThreadsLoop (slot selectedSlot pressedBtn : UInt64) : BaseIO Unit := do
  if slot >= maxSlots then return ()
  drawThreadCard slot selectedSlot pressedBtn
  drawAllThreadsLoop (slot + 1) selectedSlot pressedBtn

/-- Renders the quick-reply & sync feedback strip (`y = 1656..1796`, right side `x>=860` kept clear
    for `pixel_main.c:beeper_draw_compose_pill`). -/
private def drawStatusStrip (selectedSlot lastReplyId uiFlags presentCount : UInt64) : BaseIO Unit := do
  drawBorderBox cardX statusStripY cardW statusStripH 2 colPanel colPanelBorder
  -- Left: "THREAD #X" (scale 3 -> x = 80..296, y = 1712)
  drawPacked 80 1712 3 colCyan colPanel
    (pack8 0x54 0x48 0x52 0x45 0x41 0x44 0x20 0x23) 8
  let sNum := if selectedSlot < maxSlots then selectedSlot + 1 else 1
  drawCh 272 1712 (0x30 + sNum) 3 colWhite colPanel

  -- Middle feedback status (x = 360..840, y = 1712, scale 3 -> max 20 chars)
  if lastReplyId == 0 then
    -- "SENT: OK"
    drawPacked 360 1712 3 colEmerald colPanel
      (pack8 0x53 0x45 0x4E 0x54 0x3A 0x20 0x4F 0x4B) 8
  else if lastReplyId == 1 then
    -- "SENT: ON MY WAY"
    drawPacked 360 1712 3 colEmerald colPanel
      (pack8 0x53 0x45 0x4E 0x54 0x3A 0x20 0x4F 0x4E) 8
    drawPacked 552 1712 3 colEmerald colPanel
      (pack8 0x20 0x4D 0x59 0x20 0x57 0x41 0x59 0x20) 7
  else if lastReplyId == 2 then
    -- "SENT: CALL ME"
    drawPacked 360 1712 3 colEmerald colPanel
      (pack8 0x53 0x45 0x4E 0x54 0x3A 0x20 0x43 0x41) 8
    drawPacked 552 1712 3 colEmerald colPanel
      (pack8 0x4C 0x4C 0x20 0x4D 0x45 0x20 0x20 0x20) 5
  else if lastReplyId == 3 then
    -- "SENT: YES"
    drawPacked 360 1712 3 colEmerald colPanel
      (pack8 0x53 0x45 0x4E 0x54 0x3A 0x20 0x59 0x45) 8
    drawCh 552 1712 0x53 3 colEmerald colPanel
  else if lastReplyId == 4 then
    -- "SENT: NO"
    drawPacked 360 1712 3 colEmerald colPanel
      (pack8 0x53 0x45 0x4E 0x54 0x3A 0x20 0x4E 0x4F) 8
  else if lastReplyId == 5 then
    -- "READ RECEIPT SENT"
    drawPacked 360 1712 3 colCyan colPanel
      (pack8 0x52 0x45 0x41 0x44 0x20 0x52 0x45 0x43) 8
    drawPacked 552 1712 3 colCyan colPanel
      (pack8 0x45 0x49 0x50 0x54 0x20 0x53 0x45 0x4E) 8
    drawCh 744 1712 0x54 3 colCyan colPanel
  else
    let sstat := extractSyncStatus uiFlags
    if sstat == syncStatusOk then
      -- "SYNCED N CHATS" (14 chars -> ends at 696 < 860)
      drawPacked 360 1712 3 colEmerald colPanel (pack8 0x53 0x59 0x4E 0x43 0x45 0x44 0x20 0x20) 7
      drawCh 528 1712 (0x30 + (if presentCount <= 9 then presentCount else 9)) 3 colEmerald colPanel
      drawPacked 552 1712 3 colEmerald colPanel (pack8 0x20 0x43 0x48 0x41 0x54 0x53 0x20 0x20) 6
    else if sstat == syncStatusNeedToken then
      -- "NEED TOKEN (401)" (16 chars -> ends at 744 < 860)
      drawPacked 360 1712 3 colRed colPanel (pack8 0x4E 0x45 0x45 0x44 0x20 0x54 0x4F 0x4B) 8
      drawPacked 552 1712 3 colRed colPanel (pack8 0x45 0x4E 0x20 0x28 0x34 0x30 0x31 0x29) 8
    else if sstat == syncStatusOffline then
      -- "OFFLINE / NO WIFI" (17 chars -> ends at 768 < 860)
      drawPacked 360 1712 3 colAmber colPanel (pack8 0x4F 0x46 0x46 0x4C 0x49 0x4E 0x45 0x20) 8
      drawPacked 552 1712 3 colAmber colPanel (pack8 0x2F 0x20 0x4E 0x4F 0x20 0x57 0x49 0x46) 8
      drawCh 744 1712 0x49 3 colAmber colPanel
    else if sstat == syncStatusTimeout then
      -- "HOST TIMEOUT"
      drawPacked 360 1712 3 colAmber colPanel (pack8 0x48 0x4F 0x53 0x54 0x20 0x54 0x49 0x4D) 8
      drawPacked 552 1712 3 colAmber colPanel (pack4 0x45 0x4F 0x55 0x54) 4
    else if sstat == syncStatusNoHost then
      -- "NO HOST (SLOT 1)"
      drawPacked 360 1712 3 colAmber colPanel (pack8 0x4E 0x4F 0x20 0x48 0x4F 0x53 0x54 0x20) 8
      drawPacked 552 1712 3 colAmber colPanel (pack8 0x28 0x53 0x4C 0x4F 0x54 0x20 0x31 0x29) 8
    else if sstat == syncStatusHttpErr then
      -- "HTTP SYNC ERROR"
      drawPacked 360 1712 3 colRed colPanel (pack8 0x48 0x54 0x54 0x50 0x20 0x53 0x59 0x4E) 8
      drawPacked 552 1712 3 colRed colPanel (pack8 0x43 0x20 0x45 0x52 0x52 0x4F 0x52 0x20) 7
    else if sstat == syncStatusSyncing then
      -- "SYNCING..."
      drawPacked 360 1712 3 colCyan colPanel (pack8 0x53 0x59 0x4E 0x43 0x49 0x4E 0x47 0x2E) 8
      drawPacked 552 1712 3 colCyan colPanel (pack4 0x2E 0x2E 0x20 0x20) 2
    else
      -- "TAP REPLY OR SEND" (17 chars -> ends at 768 < 860, no overlap with compose pill!)
      drawPacked 360 1712 3 colMuted colPanel (pack8 0x54 0x41 0x50 0x20 0x52 0x45 0x50 0x4C) 8
      drawPacked 552 1712 3 colMuted colPanel (pack8 0x59 0x20 0x4F 0x52 0x20 0x53 0x45 0x4E) 8
      drawCh 744 1712 0x44 3 colMuted colPanel

/-- Renders quick-reply buttons (`4..8`) and bottom nav buttons (`9..10`). -/
private def drawActionButton (b pressedBtn : UInt64) : BaseIO Unit := do
  let x := btnX b
  let y := btnY b
  let w := btnW b
  let h := btnH b
  let isDown := b == pressedBtn

  if b == btnReplyOk then
    let bg := if isDown then colEmerald else colEmeraldDark
    let bd := if isDown then colWhite else colEmerald
    let fg := if isDown then colPressFg else colEmerald
    drawBorderBox x y w h 4 bg bd
    -- "OK" (2 × 48 = 96 px at scale 6 -> x + 254, y + 96)
    drawPacked (x + 254) (y + 96) 6 fg bg (pack4 0x4F 0x4B 0x20 0x20) 2
  else if b == btnReplyOmw then
    let bg := if isDown then colCyan else colCyanDark
    let bd := if isDown then colWhite else colCyan
    let fg := if isDown then colPressFg else colCyan
    drawBorderBox x y w h 4 bg bd
    -- "ON MY WAY" (9 × 40 = 360 px at scale 5 -> x + 122, y + 100)
    drawPacked (x + 122) (y + 100) 5 fg bg
      (pack8 0x4F 0x4E 0x20 0x4D 0x59 0x20 0x57 0x41) 8
    drawCh (x + 442) (y + 100) 0x59 5 fg bg
  else if b == btnReplyCall then
    let bg := if isDown then colAmber else colAmberDark
    let bd := if isDown then colWhite else colAmber
    let fg := if isDown then colPressFg else colAmber
    drawBorderBox x y w h 4 bg bd
    -- "CALL ME" (7 × 40 = 280 px at scale 5 -> x + 100, y + 100)
    drawPacked (x + 100) (y + 100) 5 fg bg
      (pack8 0x43 0x41 0x4C 0x4C 0x20 0x4D 0x45 0x20) 7
  else if b == btnReplyYes then
    let bg := if isDown then colEmerald else colBtnBg
    let bd := if isDown then colWhite else colEmerald
    let fg := if isDown then colPressFg else colWhite
    drawBorderBox x y w h 4 bg bd
    -- "YES" (3 × 48 = 144 px at scale 6 -> x + 104, y + 96)
    drawPacked (x + 104) (y + 96) 6 fg bg (pack4 0x59 0x45 0x53 0x20) 3
  else if b == btnReplyNo then
    let bg := if isDown then colRed else colRedDark
    let bd := if isDown then colWhite else colRed
    let fg := if isDown then colPressFg else colRed
    drawBorderBox x y w h 4 bg bd
    -- "NO" (2 × 48 = 96 px at scale 6 -> x + 128, y + 96)
    drawPacked (x + 128) (y + 96) 6 fg bg (pack4 0x4E 0x4F 0x20 0x20) 2
  else if b == btnDialer then
    let bg := if isDown then colBlue else colBlueDark
    let bd := if isDown then colWhite else colBlue
    let fg := if isDown then colPressFg else colBlue
    drawBorderBox x y w h 4 bg bd
    -- "< DIALER" (8 × 40 = 320 px at scale 5 -> x + 142, y + 110)
    drawPacked (x + 142) (y + 110) 5 fg bg
      (pack8 0x3C 0x20 0x44 0x49 0x41 0x4C 0x45 0x52) 8
  else if b == btnMarkRead then
    let bg := if isDown then colPurple else colPurpleDark
    let bd := if isDown then colWhite else colPurple
    let fg := if isDown then colPressFg else colPurple
    drawBorderBox x y w h 4 bg bd
    -- "MARK READ" (9 × 40 = 360 px at scale 5 -> x + 122, y + 110)
    drawPacked (x + 122) (y + 110) 5 fg bg
      (pack8 0x4D 0x41 0x52 0x4B 0x20 0x52 0x45 0x41) 8
    drawCh (x + 442) (y + 110) 0x44 5 fg bg

private partial def drawActionButtonsLoop (b pressedBtn : UInt64) : BaseIO Unit := do
  if b > 10 then return ()
  drawActionButton b pressedBtn
  drawActionButtonsLoop (b + 1) pressedBtn

/-- Renders touch crosshair clamped strictly inside safe OLED zone (`y >= 170`). -/
private def drawCrosshair (touchX touchY : UInt64) : BaseIO Unit := do
  if touchX >= displayWidth || touchY < safeTopY || touchY >= displayHeight then
    return ()
  let hx0 := if touchX >= 24 then touchX - 24 else 0
  let hx1 := if touchX + 24 <= displayWidth then touchX + 24 else displayWidth
  let hy0 :=
    if touchY + 2 > displayHeight then displayHeight - 4
    else if touchY >= safeTopY + 2 then touchY - 2
    else safeTopY
  fillRect hx0 hy0 (hx1 - hx0) 4 colCyan
  let vx0 :=
    if touchX + 2 > displayWidth then displayWidth - 4
    else if touchX >= 2 then touchX - 2
    else 0
  let vy0 := if touchY >= safeTopY + 24 then touchY - 24 else safeTopY
  let vy1 := if touchY + 24 <= displayHeight then touchY + 24 else displayHeight
  fillRect vx0 vy0 4 (vy1 - vy0) colCyan
  fillRect vx0 hy0 4 4 colWhite

private def drawFooter : BaseIO Unit := do
  -- "SILO-EL2 BEEPER | USB 18D1:5110 | VOL+: MODE" (44 chars × 24 = 1056 px -> x = 144, y = 2728)
  drawPacked 144 2728 3 colMuted colBg
    (pack8 0x53 0x49 0x4C 0x4F 0x2D 0x45 0x4C 0x32) 8
  drawPacked 336 2728 3 colMuted colBg
    (pack8 0x20 0x42 0x45 0x45 0x50 0x45 0x52 0x20) 8
  drawPacked 528 2728 3 colMuted colBg
    (pack8 0x7C 0x20 0x55 0x53 0x42 0x20 0x31 0x38) 8
  drawPacked 720 2728 3 colMuted colBg
    (pack8 0x44 0x31 0x3A 0x35 0x31 0x31 0x30 0x20) 8
  drawPacked 912 2728 3 colMuted colBg
    (pack8 0x7C 0x20 0x56 0x4F 0x4C 0x2B 0x3A 0x20) 8
  drawPacked 1104 2728 3 colMuted colBg
    (pack4 0x4D 0x4F 0x44 0x45) 4

/-- Full pure-Lean OLED renderer for the Pixel 9 Pro XL (`1344 × 2992`, `y >= 170`) Beeper Inbox UI.
    - `batteryPct`   : `0..100` (or `> 100` if unknown)
    - `uiFlags`      : bit 0 = proxy online, bit 1 = E2EE active, bit 2 = touch pressed,
                       bits 6..4 = `syncStatus` (`0`=legacy, `1`=OK, `2`=401, `3`=OFFLINE, `4`=TIMEOUT, `5`=NO HOST, `6`=HTTP ERR, `7`=SYNCING)
    - `selectedSlot` : active thread index `0..3`
    - `pressedBtn`   : `0..10` to highlight pressed button, or `0xFF` for none
    - `totalUnread`  : `0..99`
    - `lastReplyId`  : `0..4` ("SENT: ..."), `5` ("READ RECEIPT SENT"), `0xFF` (sync/idle banner)
    - `touchX/Y`     : calibrated touch coordinates (`0..1343`, `0..2991`) -/
@[export silo_beeper_draw_inbox]
def drawInbox
    (batteryPct uiFlags selectedSlot pressedBtn totalUnread lastReplyId touchX touchY : UInt32) :
    BaseIO Unit := do
  -- Clear safe OLED area (`y = 170..2992`) without touching punch-hole camera (`y = 0..169`)
  fillRect 0 safeTopY displayWidth (displayHeight - safeTopY) colBg
  let flags64 := uiFlags.toUInt64
  let presentCount ← countPresentSlotsLoop 0 0
  drawHeaderBar batteryPct.toUInt64 flags64 totalUnread.toUInt64
  if presentCount == 0 then
    drawEmptyStatusBanner flags64 0
    drawAllThreadsLoop 1 selectedSlot.toUInt64 pressedBtn.toUInt64
  else
    drawAllThreadsLoop 0 selectedSlot.toUInt64 pressedBtn.toUInt64
  drawStatusStrip selectedSlot.toUInt64 lastReplyId.toUInt64 flags64 presentCount
  drawActionButtonsLoop 4 pressedBtn.toUInt64
  drawFooter
  if (flags64 &&& uiFlagTouchPressed) != 0 then
    drawCrosshair touchX.toUInt64 touchY.toUInt64

/-! ## 9. Free-Text QWERTY `MSG_TEXT_REPLY (0x08)` & Untethered Wi-Fi 7 UDP `SBP1` Transport -/

/-- Sanitizes an input byte into printable ASCII (`0x20..0x7E`), mapping non-printable to `'?' (0x3F)`. -/
@[inline]
def sanitizeAsciiByte (b : UInt64) : UInt64 :=
  let v := b &&& 0xFF
  if v >= 0x20 && v <= 0x7E then v else 0x3F

/-- Folds a 32-bit one's-complement sum into a 16-bit RFC 1071 checksum (`~sum16 & 0xFFFF`). -/
def foldCsum16 (acc : UInt64) : UInt64 :=
  let s1 := (acc &&& (0xFFFF : UInt64)) + (acc >>> (16 : UInt64))
  let s2 := (s1 &&& (0xFFFF : UInt64)) + (s1 >>> (16 : UInt64))
  (s2 ^^^ (0xFFFF : UInt64)) &&& (0xFFFF : UInt64)

/-- RFC 768 UDP checksum finalizer: maps `0x0000` to `0xFFFF`. -/
def finalizeUdpCsum (acc : UInt64) : UInt64 :=
  let c := foldCsum16 acc
  if c == 0 then 0xFFFF else c

/-- Extracts wire-order MAC byte `idx ∈ 0..5` from `(macHi16, macLo32)`. -/
def macWireByte (macHi16 macLo32 idx : UInt64) : UInt64 :=
  if idx == 0 then (macHi16 >>> 8) &&& 0xFF
  else if idx == 1 then macHi16 &&& 0xFF
  else if idx == 2 then (macLo32 >>> 24) &&& 0xFF
  else if idx == 3 then (macLo32 >>> 16) &&& 0xFF
  else if idx == 4 then (macLo32 >>> 8) &&& 0xFF
  else macLo32 &&& 0xFF

/-- Extracts big-endian IPv4 byte `idx ∈ 0..3` from `ip32`. -/
def ipWireByte (ip32 idx : UInt64) : UInt64 :=
  if idx == 0 then (ip32 >>> 24) &&& 0xFF
  else if idx == 1 then (ip32 >>> 16) &&& 0xFF
  else if idx == 2 then (ip32 >>> 8) &&& 0xFF
  else ip32 &&& 0xFF

/-- Computes exact 16-bit IPv4 header checksum for our fixed 20-byte UDP/SBP1 IPv4 header:
    `45 00 | ipTotalLen | 51 10 | 40 00 | 40 11 | 00 00 | srcIp | dstIp`. -/
def calcIpv4UdpHdrCsum (ipTotalLen srcIp dstIp : UInt64) : UInt64 :=
  let sum : UInt64 :=
    (0x4500 : UInt64) + (ipTotalLen &&& (0xFFFF : UInt64)) + (0x5110 : UInt64) + (0x4000 : UInt64) + (0x4011 : UInt64) +
    ((srcIp >>> (16 : UInt64)) &&& (0xFFFF : UInt64)) + (srcIp &&& (0xFFFF : UInt64)) +
    ((dstIp >>> (16 : UInt64)) &&& (0xFFFF : UInt64)) + (dstIp &&& (0xFFFF : UInt64))
  foldCsum16 sum

/-- Pure reference CRC-16 for a 2-char `MSG_TEXT_REPLY` (`slot`, `c0`, `c1`, `seq`) for kernel proof. -/
def textReply2Hdr (slot c0 c1 seq : UInt64) : UInt64 :=
  let pfx := packHeaderPrefix msgTextReply 0 seq 4
  let crc0 := crc16Word6 crc16Init pfx
  let crc1 := crc16Byte crc0 (slot &&& 3)
  let crc2 := crc16Byte crc1 2
  let crc3 := crc16Byte crc2 (sanitizeAsciiByte c0)
  let crc4 := crc16Byte crc3 (sanitizeAsciiByte c1)
  pfx ||| (crc4 <<< 48)

section Track5Proofs
set_option maxRecDepth 16384

theorem text_reply_framing_and_crc_exact :
    let hdr := textReply2Hdr 1 0x48 0x49 0x15 -- slot=1, "HI", seq=0x15
    let parsed := parseHeader hdr
    (parsed &&& okFlagBit) = okFlagBit ∧
    (parsed &&& 0xFF) = msgTextReply ∧
    ((parsed >>> 16) &&& 0xFF) = 0x15 ∧
    ((parsed >>> 24) &&& 0xFF) = 4 ∧
    headerLen + 2 + maxTextReplyLen = 58 ∧
    headerLen + 2 + maxTextReplyLen <= maxFrameLen ∧
    validPayloadLenForType msgTextReply 3 = true ∧
    validPayloadLenForType msgTextReply 50 = true ∧
    validPayloadLenForType msgTextReply 2 = false ∧
    validPayloadLenForType msgTextReply 51 = false ∧
    sanitizeAsciiByte 0x41 = 0x41 ∧
    sanitizeAsciiByte 0x0A = 0x3F := by
  decide

theorem wifi7_udp_sbp1_wrap_unwrap_and_csum_exact :
    let srcIp : UInt64 := 0xC0A8025E -- 192.168.2.94
    let dstIp : UInt64 := 0xC0A80201 -- 192.168.2.1
    let ipLen : UInt64 := 28 + 12    -- 40 B IPv4 for 12 B MSG_QUICK_REPLY
    let csum := calcIpv4UdpHdrCsum ipLen srcIp dstIp
    -- Verify RFC 1071 checksum self-check folds to 0x0000 when added back!
    foldCsum16 ((0x4500 : UInt64) + ipLen + (0x5110 : UInt64) + (0x4000 : UInt64) + (0x4011 : UInt64) + csum +
      ((srcIp >>> (16 : UInt64)) &&& (0xFFFF : UInt64)) + (srcIp &&& (0xFFFF : UInt64)) +
      ((dstIp >>> (16 : UInt64)) &&& (0xFFFF : UInt64)) + (dstIp &&& (0xFFFF : UInt64))) = 0 ∧
    finalizeUdpCsum 0xFFFF = 0xFFFF ∧
    beeperUdpPort = 5110 ∧
    42 + maxFrameLen = 106 ∧
    42 + maxFrameLen <= 512 ∧
    macWireByte 0x0090 0x4C12D001 0 = 0x00 ∧
    macWireByte 0x0090 0x4C12D001 1 = 0x90 ∧
    macWireByte 0x0090 0x4C12D001 5 = 0x01 ∧
    ipWireByte srcIp 0 = 192 ∧
    ipWireByte srcIp 3 = 94 := by
  decide

end Track5Proofs

private def netPut8 (off v : UInt64) : BaseIO Unit :=
  netTxWrite8 off.toUInt32 (v &&& 0xFF).toUInt32

private def netPut16Be (off v : UInt64) : BaseIO Unit := do
  netPut8 off (v >>> 8)
  netPut8 (off + 1) v

private def netGetRx8 (off : UInt64) : BaseIO UInt64 := do
  return (← netRxRead8 off.toUInt32).toUInt64 &&& 0xFF

private def netGetRx16Be (off : UInt64) : BaseIO UInt64 := do
  let hi ← netGetRx8 off
  let lo ← netGetRx8 (off + 1)
  return (hi <<< 8) ||| lo

private partial def encodeTextBodyLoop (idx textLen crc : UInt64) : BaseIO UInt64 := do
  if idx >= textLen then return crc
  let ch := sanitizeAsciiByte (← netGetRx8 idx)
  netPut8 (10 + idx) ch
  encodeTextBodyLoop (idx + 1) textLen (crc16Byte crc ch)

/-- Encodes a free-text QWERTY **`MSG_TEXT_REPLY (0x08)`** `SBP1` frame into `tx_buf[0 .. 9 + textLen]`:
      - Reads `textLen` (`1..48`) ASCII bytes from `rx_buf[0 .. textLen - 1]` (via `el2_net_rx_read8`).
      - Writes `[0xBE, 0x50, 0x08, 0x00, seq, 2 + textLen, crcLo, crcHi, slot, textLen, ascii...]`.
    Returns total frame length (`10 + textLen`, `11..58` B), or `0` if `textLen == 0 || textLen > 48`. -/
@[export silo_beeper_encode_text_reply]
def encodeTextReply (slot textLen seq : UInt32) : BaseIO UInt64 := do
  let tlen := textLen.toUInt64
  if tlen == 0 || tlen > maxTextReplyLen then return 0
  let s := if slot.toUInt64 < maxSlots then slot.toUInt64 else 0
  let payLen := 2 + tlen
  let pfx := packHeaderPrefix msgTextReply 0 seq.toUInt64 payLen
  netPut8 0 magic0
  netPut8 1 magic1
  netPut8 2 msgTextReply
  netPut8 3 0
  netPut8 4 (seq.toUInt64 &&& 0xFF)
  netPut8 5 payLen
  netPut8 8 s
  netPut8 9 tlen
  let crc0 := crc16Byte (crc16Byte (crc16Word6 crc16Init pfx) s) tlen
  let crcFinal ← encodeTextBodyLoop 0 tlen crc0
  netPut8 6 (crcFinal &&& 0xFF)
  netPut8 7 ((crcFinal >>> 8) &&& 0xFF)
  return headerLen + payLen

private partial def writeMacNetLoop (dstOff hi16 lo32 idx : UInt64) : BaseIO Unit := do
  if idx >= 6 then return ()
  netPut8 (dstOff + idx) (macWireByte hi16 lo32 idx)
  writeMacNetLoop dstOff hi16 lo32 (idx + 1)

private partial def writeIpNetLoop (dstOff ip32 idx : UInt64) : BaseIO Unit := do
  if idx >= 4 then return ()
  netPut8 (dstOff + idx) (ipWireByte ip32 idx)
  writeIpNetLoop dstOff ip32 (idx + 1)

private partial def copySbpAndSumUdpLoop (idx sbpLen acc : UInt64) : BaseIO UInt64 := do
  if idx >= sbpLen then return acc
  let b0 ← netGetRx8 idx
  netPut8 (42 + idx) b0
  if idx + 1 < sbpLen then
    let b1 ← netGetRx8 (idx + 1)
    netPut8 (42 + idx + 1) b1
    copySbpAndSumUdpLoop (idx + 2) sbpLen (acc + ((b0 <<< 8) ||| b1))
  else
    return acc + (b0 <<< 8)

/-- Wraps an `SBP1` frame (staged in `rx_buf[0 .. sbpLen - 1]`, `8..64` B) inside a complete
    802.3 Ethernet II + IPv4 + UDP (`sport 5110 -> dstPort`) frame in `tx_buf[0 .. 41 + sbpLen]`
    with valid RFC 1071 IPv4 and RFC 768 UDP checksums for untethered Wi-Fi 7 (`BCM4390`) transport!
    Returns total Ethernet frame length (`42 + sbpLen`, `50..106` B), or `0` on invalid `sbpLen`. -/
@[export silo_beeper_build_udp_sbp1]
def buildUdpSbp1
    (srcMacHi16 srcMacLo32 dstMacHi16 dstMacLo32 srcIp dstIp dstPort sbpLen : UInt32) :
    BaseIO UInt64 := do
  let slen := sbpLen.toUInt64
  if slen < headerLen || slen > maxFrameLen then return 0
  let sIp := srcIp.toUInt64
  let dIp := dstIp.toUInt64
  let dPort := dstPort.toUInt64 &&& 0xFFFF
  let ipTotalLen := 28 + slen
  let udpLen := 8 + slen

  -- 1. 802.3 Ethernet II header (14 B)
  writeMacNetLoop 0 dstMacHi16.toUInt64 dstMacLo32.toUInt64 0
  writeMacNetLoop 6 srcMacHi16.toUInt64 srcMacLo32.toUInt64 0
  netPut16Be 12 0x0800 -- EtherType IPv4

  -- 2. IPv4 header (20 B @ 14..33)
  netPut8 14 0x45
  netPut8 15 0x00
  netPut16Be 16 ipTotalLen
  netPut16Be 18 0x5110
  netPut16Be 20 0x4000 -- DF
  netPut8 22 64        -- TTL
  netPut8 23 17        -- UDP
  let ipCsum := calcIpv4UdpHdrCsum ipTotalLen sIp dIp
  netPut16Be 24 ipCsum
  writeIpNetLoop 26 sIp 0
  writeIpNetLoop 30 dIp 0

  -- 3. UDP header (8 B @ 34..41) + SBP1 payload (@ 42..42+slen-1)
  netPut16Be 34 beeperUdpPort
  netPut16Be 36 dPort
  netPut16Be 38 udpLen
  netPut16Be 40 0

  -- RFC 768 UDP pseudo-header + UDP header + payload sum
  let udpPseudo : UInt64 :=
    ((sIp >>> (16 : UInt64)) &&& (0xFFFF : UInt64)) + (sIp &&& (0xFFFF : UInt64)) +
    ((dIp >>> (16 : UInt64)) &&& (0xFFFF : UInt64)) + (dIp &&& (0xFFFF : UInt64)) +
    (17 : UInt64) + udpLen +
    beeperUdpPort + dPort + udpLen
  let udpSum ← copySbpAndSumUdpLoop 0 slen udpPseudo
  netPut16Be 40 (finalizeUdpCsum udpSum)
  return 42 + slen

private partial def copyRxRangeToTxLoop (srcOff idx count : UInt64) : BaseIO Unit := do
  if idx >= count then return ()
  let b ← netGetRx8 (srcOff + idx)
  netPut8 idx b
  copyRxRangeToTxLoop srcOff (idx + 1) count

/-- Validates an incoming Wi-Fi 7 802.3 + IPv4 + UDP (`dport 5110`) packet in `rx_buf[0 .. ethLen - 1]`
    carrying an `SBP1` (`0xBE 0x50`) frame, copies the unwrapped `SBP1` bytes into `tx_buf[0 .. sbpLen - 1]`,
    and returns `(1 <<< 63) | ((sbpLen &&& 0xFFFF) <<< 32) | (sbpOff &&& 0xFFFFFFFF)` (or `0` if not UDP/5110 SBP1). -/
@[export silo_beeper_unwrap_udp_sbp1]
def unwrapUdpSbp1 (ethLen : UInt32) : BaseIO UInt64 := do
  let elen := ethLen.toUInt64
  if elen < 50 || elen > 512 then return 0
  let ethType ← netGetRx16Be 12
  if ethType != 0x0800 then return 0
  let vihl ← netGetRx8 14
  if (vihl >>> 4) != 4 then return 0
  let ihl := vihl &&& 0xF
  if ihl < 5 then return 0
  let ipHdrLen := ihl <<< 2
  let udpOff := 14 + ipHdrLen
  if udpOff + 8 > elen then return 0
  let proto ← netGetRx8 23
  if proto != 17 then return 0
  let dport ← netGetRx16Be (udpOff + 2)
  if dport != beeperUdpPort then return 0
  let udpLen ← netGetRx16Be (udpOff + 4)
  if udpLen < 8 + headerLen then return 0
  let sbpLen := udpLen - 8
  let sbpOff := udpOff + 8
  if sbpLen > maxFrameLen || sbpOff + sbpLen > elen then return 0
  let m0 ← netGetRx8 sbpOff
  let m1 ← netGetRx8 (sbpOff + 1)
  if m0 != magic0 || m1 != magic1 then return 0
  copyRxRangeToTxLoop sbpOff 0 sbpLen
  return okFlagBit ||| ((sbpLen &&& 0xFFFF) <<< 32) ||| (sbpOff &&& 0xFFFFFFFF)

end SiloBeeper
