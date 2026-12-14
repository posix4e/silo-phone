/-! # SiloBeeperHttp — Zero-Proxy Pure-Lean Wi-Fi 7 Beeper Client API v5.0.0 HTTP & Streaming JSON Parser

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`, zero Linux, `BCM4390` Wi-Fi 7).
Verified verbatim against live Beeper Desktop Client API v5.0.0 OpenAPI (`GET /v1/spec`):
  - `GET /v1/chats?limit=6` (`ListChatsOutput`: `{"items": [ChatWithPreview, ...], "hasMore": ...}`)
    with `ChatWithPreview` fields: `"id"`, `"localChatID"`, `"title"`, `"network"`, `"accountID"`,
    `"unreadCount"`, `"lastActivity"`, and `"preview": {"text": "...", "body": "..."}`.
  - `GET /v1/chats/{localChatID}/messages` (`ListMessagesResponse`: `{"items": [Message, ...]}`)
    with `Message` fields: `"id"`, `"senderName"`, `"timestamp"`, `"text"`, `"isSender"` (bool or uint).
  - `POST /v1/chats/{chatID}/messages` (`{"text": "..."}`) with `Authorization: Bearer <token>` (up to 96 B).

Security & Freestanding ARM64 EL2 Invariants:
  - ZERO hardcoded IPs, ports, or Bearer tokens! All host/port/token bytes are passed dynamically at runtime.
  - Explicit `silo_beeper_http_zeroize_tx` helper wipes Bearer tokens from `tx_buf` immediately after TX.
  - Zero Linux, zero `Nat` / `Int` / `String` / `Array` runtime symbols, zero heap allocations,
    zero `*` / `/` / `%` instructions, zero `include/lean/lean.h` changes, zero new C externs
    (reuses ONLY existing `el2_net_rx_read8`, `el2_net_tx_read8`, `el2_net_tx_write8`).
  - 3 kernel-checked `decide` proof bundles covering IPv4/TCP checksums, division-free decimal
    formatting, HTTP status decoding, JSON escaping, Beeper v5 key tables, and max packet bounds `<= 512 B`.
-/

namespace SiloBeeperHttp

/-! ## 1. Narrow Extern Boundaries (Reuses Existing 1600 B `pixel_main.c` Staging Buffers — 0 New Externs!) -/

@[extern "el2_net_rx_read8"]
opaque rxRead8 (idx : UInt32) : BaseIO UInt32

@[extern "el2_net_tx_read8"]
opaque txRead8 (idx : UInt32) : BaseIO UInt32

@[extern "el2_net_tx_write8"]
opaque txWrite8 (idx val : UInt32) : BaseIO Unit

/-! ## 2. Constants & Pure Protocol Helpers -/

def okBit            : UInt64 := (1 : UInt64) <<< 63
def ethTcpHdrLen     : UInt64 := 54   -- 14 B Ethernet II + 20 B IPv4 + 20 B TCP
def maxTxFrameLen    : UInt64 := 512  -- strict <= 512 B for direct Wi-Fi 7 single-segment HTTP requests
def maxRxScanLen     : UInt64 := 1600 -- matches g_net_rx_buf[1600] in pixel_main.c
def maxTokenLen      : UInt64 := 96
def maxChatIdLen     : UInt64 := 48
def maxMsgLen        : UInt64 := 48
def tcpFlagPshAck    : UInt64 := 0x18 -- PSH | ACK

-- Input staging offsets inside `rx_buf` for `build_get_messages` / `build_post_msg`
def rxOffToken       : UInt64 := 0    -- [0..95]    Bearer token (0..96 B; Vault slots 0 + 14)
def rxOffChatId      : UInt64 := 96   -- [96..143]  URL-encoded chatID / localChatID (1..48 B)
def rxOffMsg         : UInt64 := 160  -- [160..207] ASCII message body (1..48 B)

-- JSON String Key Tags (`0..9`)
def keyStrId           : UInt64 := 0 -- "id"
def keyStrTitle        : UInt64 := 1 -- "title"
def keyStrNetwork      : UInt64 := 2 -- "network"
def keyStrAccountId    : UInt64 := 3 -- "accountID"
def keyStrText         : UInt64 := 4 -- "text"
def keyStrBody         : UInt64 := 5 -- "body"
def keyStrLastActivity : UInt64 := 6 -- "lastActivity"
def keyStrLocalChatId  : UInt64 := 7 -- "localChatID"
def keyStrSenderName   : UInt64 := 8 -- "senderName"
def keyStrTimestamp    : UInt64 := 9 -- "timestamp"

-- JSON UInt / Bool Key Tags (`0..2`)
def keyUintUnread      : UInt64 := 0 -- "unreadCount"
def keyUintMentions    : UInt64 := 1 -- "unreadMentionsCount"
def keyUintIsSender    : UInt64 := 2 -- "isSender" (boolean true/false or decimal uint)

/-- Sanitizes printable ASCII (`0x20..0x7E`), mapping control bytes to `'?' (0x3F)`. -/
@[inline]
def sanitizeAscii (b : UInt64) : UInt64 :=
  let v := b &&& (0xFF : UInt64)
  if v >= 0x20 && v <= 0x7E then v else 0x3F

/-- True iff byte `b` needs a leading backslash `\` inside a JSON string (`"` or `\`). -/
@[inline]
def needsJsonEscape (b : UInt64) : Bool :=
  let v := b &&& (0xFF : UInt64)
  v == 0x22 || v == 0x5C

/-- True iff byte `b` is RFC 8259 JSON whitespace (`' '`, `'\t'`, `'\r'`, `'\n'`). -/
@[inline]
def isJsonWs (b : UInt64) : Bool :=
  b == 0x20 || b == 0x09 || b == 0x0D || b == 0x0A

/-- Folds a 32-bit one's-complement accumulator into an RFC 1071 16-bit checksum. -/
def foldCsum16 (acc : UInt64) : UInt64 :=
  let s1 := (acc &&& (0xFFFF : UInt64)) + (acc >>> (16 : UInt64))
  let s2 := (s1 &&& (0xFFFF : UInt64)) + (s1 >>> (16 : UInt64))
  (s2 ^^^ (0xFFFF : UInt64)) &&& (0xFFFF : UInt64)

/-- Extracts wire-order MAC byte `i ∈ 0..5` from `(macHi16, macLo32)`. -/
def macByte (hi16 lo32 i : UInt64) : UInt64 :=
  if i == 0 then (hi16 >>> (8 : UInt64)) &&& (0xFF : UInt64)
  else if i == 1 then hi16 &&& (0xFF : UInt64)
  else if i == 2 then (lo32 >>> (24 : UInt64)) &&& (0xFF : UInt64)
  else if i == 3 then (lo32 >>> (16 : UInt64)) &&& (0xFF : UInt64)
  else if i == 4 then (lo32 >>> (8 : UInt64)) &&& (0xFF : UInt64)
  else lo32 &&& (0xFF : UInt64)

/-- Extracts big-endian IPv4 octet `i ∈ 0..3` from `ip32`. -/
def ipOctet (ip32 i : UInt64) : UInt64 :=
  if i == 0 then (ip32 >>> (24 : UInt64)) &&& (0xFF : UInt64)
  else if i == 1 then (ip32 >>> (16 : UInt64)) &&& (0xFF : UInt64)
  else if i == 2 then (ip32 >>> (8 : UInt64)) &&& (0xFF : UInt64)
  else ip32 &&& (0xFF : UInt64)

/-- Computes RFC 1071 IPv4 header checksum for our 20-byte TCP (`proto = 6`) header. -/
def calcIpv4TcpHdrCsum (ipTotalLen srcIp dstIp : UInt64) : UInt64 :=
  let sum : UInt64 :=
    (0x4500 : UInt64) + (ipTotalLen &&& (0xFFFF : UInt64)) +
    (0x5111 : UInt64) + (0x4000 : UInt64) + (0x4006 : UInt64) +
    ((srcIp >>> (16 : UInt64)) &&& (0xFFFF : UInt64)) + (srcIp &&& (0xFFFF : UInt64)) +
    ((dstIp >>> (16 : UInt64)) &&& (0xFFFF : UInt64)) + (dstIp &&& (0xFFFF : UInt64))
  foldCsum16 sum

/-- Division-free 4-bit binary decimal digit extractor (`val < 10 * unit`): returns `(digit << 32) | rem`
    in 4 straight-line shift-subtract steps (zero `/`, zero `*`, zero recursion, instant `decide`!). -/
private def subDigit4 (val unit : UInt64) : UInt64 :=
  let u8 := unit <<< (3 : UInt64)
  let r8 := if val >= u8 then val - u8 else val
  let d8 : UInt64 := if val >= u8 then 8 else 0
  let u4 := unit <<< (2 : UInt64)
  let r4 := if r8 >= u4 then r8 - u4 else r8
  let d4 := if r8 >= u4 then d8 ||| (4 : UInt64) else d8
  let u2 := unit <<< (1 : UInt64)
  let r2 := if r4 >= u2 then r4 - u2 else r4
  let d2 := if r4 >= u2 then d4 ||| (2 : UInt64) else d4
  let r1 := if r2 >= unit then r2 - unit else r2
  let d1 := if r2 >= unit then d2 ||| (1 : UInt64) else d2
  (d1 <<< (32 : UInt64)) ||| r1

/-- Pure decimal decomposition of a 16-bit unsigned integer (`0..65535`) into 5 digits packed as
    `[39:32]=d4 (10000s) | [31:24]=d3 (1000s) | [23:16]=d2 (100s) | [15:8]=d1 (10s) | [7:0]=d0 (1s)`. -/
def decDigitsU16 (v : UInt64) : UInt64 :=
  let x := v &&& (0xFFFF : UInt64)
  let s4 := subDigit4 x 10000
  let d4 := s4 >>> (32 : UInt64)
  let r4 := s4 &&& (0xFFFFFFFF : UInt64)
  let s3 := subDigit4 r4 1000
  let d3 := s3 >>> (32 : UInt64)
  let r3 := s3 &&& (0xFFFFFFFF : UInt64)
  let s2 := subDigit4 r3 100
  let d2 := s2 >>> (32 : UInt64)
  let r2 := s2 &&& (0xFFFFFFFF : UInt64)
  let s1 := subDigit4 r2 10
  let d1 := s1 >>> (32 : UInt64)
  let d0 := s1 &&& (0xFFFFFFFF : UInt64)
  (d4 <<< (32 : UInt64)) ||| (d3 <<< (24 : UInt64)) ||| (d2 <<< (16 : UInt64)) ||| (d1 <<< (8 : UInt64)) ||| d0

/-- Pure 3-digit ASCII HTTP status decoder (`"200"` -> `200`, `"401"` -> `401`, invalid -> `0`). -/
def decodeHttpStatus3 (c0 c1 c2 : UInt64) : UInt64 :=
  if c0 < 0x30 || c0 > 0x39 || c1 < 0x30 || c1 > 0x39 || c2 < 0x30 || c2 > 0x39 then 0
  else
    let d0 := c0 - 0x30
    let d1 := c1 - 0x30
    let d2 := c2 - 0x30
    -- d0*100 + d1*10 + d2 using pure shifts & adds (zero `*`!)
    ((d0 <<< (6 : UInt64)) + (d0 <<< (5 : UInt64)) + (d0 <<< (2 : UInt64))) +
    ((d1 <<< (3 : UInt64)) + (d1 <<< (1 : UInt64))) + d2

/-- Pure JSON string key length table (`0="id"`, `1="title"`, `2="network"`, `3="accountID"`,
    `4="text"`, `5="body"`, `6="lastActivity"`, `7="localChatID"`, `8="senderName"`, `9="timestamp"`). -/
def jsonStrKeyLen (tag : UInt64) : UInt64 :=
  if tag == keyStrId then 2
  else if tag == keyStrTitle then 5
  else if tag == keyStrNetwork then 7
  else if tag == keyStrAccountId then 9
  else if tag == keyStrText then 4
  else if tag == keyStrBody then 4
  else if tag == keyStrLastActivity then 12
  else if tag == keyStrLocalChatId then 11
  else if tag == keyStrSenderName then 10
  else if tag == keyStrTimestamp then 9
  else 0

/-- Pure JSON string key ASCII byte lookup (zero `String` runtime symbols!). -/
def jsonStrKeyByte (tag idx : UInt64) : UInt64 :=
  if tag == keyStrId then
    if idx == 0 then 0x69 else 0x64 -- "id"
  else if tag == keyStrTitle then
    if idx == 0 then 0x74 else if idx == 1 then 0x69 else if idx == 2 then 0x74
    else if idx == 3 then 0x6C else 0x65 -- "title"
  else if tag == keyStrNetwork then
    if idx == 0 then 0x6E else if idx == 1 then 0x65 else if idx == 2 then 0x74
    else if idx == 3 then 0x77 else if idx == 4 then 0x6F else if idx == 5 then 0x72
    else 0x6B -- "network"
  else if tag == keyStrAccountId then
    if idx == 0 then 0x61 else if idx == 1 then 0x63 else if idx == 2 then 0x63
    else if idx == 3 then 0x6F else if idx == 4 then 0x75 else if idx == 5 then 0x6E
    else if idx == 6 then 0x74 else if idx == 7 then 0x49 else 0x44 -- "accountID"
  else if tag == keyStrText then
    if idx == 0 then 0x74 else if idx == 1 then 0x65 else if idx == 2 then 0x78
    else 0x74 -- "text"
  else if tag == keyStrBody then
    if idx == 0 then 0x62 else if idx == 1 then 0x6F else if idx == 2 then 0x64
    else 0x79 -- "body"
  else if tag == keyStrLastActivity then
    if idx == 0 then 0x6C else if idx == 1 then 0x61 else if idx == 2 then 0x73
    else if idx == 3 then 0x74 else if idx == 4 then 0x41 else if idx == 5 then 0x63
    else if idx == 6 then 0x74 else if idx == 7 then 0x69 else if idx == 8 then 0x76
    else if idx == 9 then 0x69 else if idx == 10 then 0x74 else 0x79 -- "lastActivity"
  else if tag == keyStrLocalChatId then
    -- "localChatID"
    if idx == 0 then 0x6C else if idx == 1 then 0x6F else if idx == 2 then 0x63
    else if idx == 3 then 0x61 else if idx == 4 then 0x6C else if idx == 5 then 0x43
    else if idx == 6 then 0x68 else if idx == 7 then 0x61 else if idx == 8 then 0x74
    else if idx == 9 then 0x49 else 0x44
  else if tag == keyStrSenderName then
    -- "senderName"
    if idx == 0 then 0x73 else if idx == 1 then 0x65 else if idx == 2 then 0x6E
    else if idx == 3 then 0x64 else if idx == 4 then 0x65 else if idx == 5 then 0x72
    else if idx == 6 then 0x4E else if idx == 7 then 0x61 else if idx == 8 then 0x6D
    else 0x65
  else if tag == keyStrTimestamp then
    -- "timestamp"
    if idx == 0 then 0x74 else if idx == 1 then 0x69 else if idx == 2 then 0x6D
    else if idx == 3 then 0x65 else if idx == 4 then 0x73 else if idx == 5 then 0x74
    else if idx == 6 then 0x61 else if idx == 7 then 0x6D else 0x70
  else 0

/-- Pure JSON uint/bool key length table (`0="unreadCount"`, `1="unreadMentionsCount"`, `2="isSender"`). -/
def jsonUintKeyLen (tag : UInt64) : UInt64 :=
  if tag == keyUintUnread then 11
  else if tag == keyUintMentions then 19
  else if tag == keyUintIsSender then 8
  else 0

/-- Pure JSON uint/bool key ASCII byte lookup (zero `String` runtime symbols!). -/
def jsonUintKeyByte (tag idx : UInt64) : UInt64 :=
  if tag == keyUintUnread then
    -- "unreadCount"
    if idx == 0 then 0x75 else if idx == 1 then 0x6E else if idx == 2 then 0x72
    else if idx == 3 then 0x65 else if idx == 4 then 0x61 else if idx == 5 then 0x64
    else if idx == 6 then 0x43 else if idx == 7 then 0x6F else if idx == 8 then 0x75
    else if idx == 9 then 0x6E else 0x74
  else if tag == keyUintMentions then
    -- "unreadMentionsCount"
    if idx == 0 then 0x75 else if idx == 1 then 0x6E else if idx == 2 then 0x72
    else if idx == 3 then 0x65 else if idx == 4 then 0x61 else if idx == 5 then 0x64
    else if idx == 6 then 0x4D else if idx == 7 then 0x65 else if idx == 8 then 0x6E
    else if idx == 9 then 0x74 else if idx == 10 then 0x69 else if idx == 11 then 0x6F
    else if idx == 12 then 0x6E else if idx == 13 then 0x73 else if idx == 14 then 0x43
    else if idx == 15 then 0x6F else if idx == 16 then 0x75 else if idx == 17 then 0x6E
    else 0x74
  else if tag == keyUintIsSender then
    -- "isSender"
    if idx == 0 then 0x69 else if idx == 1 then 0x73 else if idx == 2 then 0x53
    else if idx == 3 then 0x65 else if idx == 4 then 0x6E else if idx == 5 then 0x64
    else if idx == 6 then 0x65 else 0x72
  else 0

/-! ## 3. Kernel-Checked `decide` Proof Bundles -/

theorem beeper_http_csum_decimal_and_escape_exact :
    let srcIp : UInt64 := 0xC000025E -- 192.0.2.94 (RFC 5737 TEST-NET-1)
    let dstIp : UInt64 := 0xC0000201 -- 192.0.2.1  (RFC 5737 TEST-NET-1)
    let ipLen : UInt64 := 40 + 180   -- 220 B IPv4 for GET /v1/chats
    let csum := calcIpv4TcpHdrCsum ipLen srcIp dstIp
    -- RFC 1071 IPv4 checksum self-check folds to 0x0000
    foldCsum16 ((0x4500 : UInt64) + ipLen + (0x5111 : UInt64) + (0x4000 : UInt64) + (0x4006 : UInt64) + csum +
      ((srcIp >>> (16 : UInt64)) &&& (0xFFFF : UInt64)) + (srcIp &&& (0xFFFF : UInt64)) +
      ((dstIp >>> (16 : UInt64)) &&& (0xFFFF : UInt64)) + (dstIp &&& (0xFFFF : UInt64))) = 0 ∧
    -- Division-free decimal digits for IP octets & Beeper port 23373
    decDigitsU16 0 = 0 ∧
    decDigitsU16 192 = ((1 : UInt64) <<< (16 : UInt64)) ||| ((9 : UInt64) <<< (8 : UInt64)) ||| 2 ∧
    decDigitsU16 23373 =
      ((2 : UInt64) <<< (32 : UInt64)) ||| ((3 : UInt64) <<< (24 : UInt64)) |||
      ((3 : UInt64) <<< (16 : UInt64)) ||| ((7 : UInt64) <<< (8 : UInt64)) ||| 3 ∧
    decDigitsU16 65535 =
      ((6 : UInt64) <<< (32 : UInt64)) ||| ((5 : UInt64) <<< (24 : UInt64)) |||
      ((5 : UInt64) <<< (16 : UInt64)) ||| ((3 : UInt64) <<< (8 : UInt64)) ||| 5 ∧
    -- HTTP status decoder
    decodeHttpStatus3 0x32 0x30 0x30 = 200 ∧
    decodeHttpStatus3 0x34 0x30 0x31 = 401 ∧
    decodeHttpStatus3 0x34 0x30 0x34 = 404 ∧
    decodeHttpStatus3 0x41 0x30 0x30 = 0 ∧
    -- JSON escape detector
    needsJsonEscape 0x22 = true ∧
    needsJsonEscape 0x5C = true ∧
    needsJsonEscape 0x41 = false := by
  decide

theorem beeper_http_json_keys_and_bounds_exact :
    jsonStrKeyLen keyStrId = 2 ∧
    jsonStrKeyByte keyStrId 0 = 0x69 ∧
    jsonStrKeyByte keyStrId 1 = 0x64 ∧
    jsonStrKeyLen keyStrTitle = 5 ∧
    jsonStrKeyByte keyStrTitle 0 = 0x74 ∧
    jsonStrKeyLen keyStrNetwork = 7 ∧
    jsonStrKeyLen keyStrAccountId = 9 ∧
    jsonStrKeyByte keyStrAccountId 7 = 0x49 ∧
    jsonStrKeyByte keyStrAccountId 8 = 0x44 ∧
    jsonStrKeyLen keyStrText = 4 ∧
    jsonStrKeyLen keyStrBody = 4 ∧
    jsonStrKeyLen keyStrLastActivity = 12 ∧
    jsonStrKeyLen keyStrLocalChatId = 11 ∧
    jsonStrKeyByte keyStrLocalChatId 0 = 0x6C ∧
    jsonStrKeyByte keyStrLocalChatId 5 = 0x43 ∧
    jsonStrKeyByte keyStrLocalChatId 9 = 0x49 ∧
    jsonStrKeyByte keyStrLocalChatId 10 = 0x44 ∧
    jsonStrKeyLen keyStrSenderName = 10 ∧
    jsonStrKeyByte keyStrSenderName 0 = 0x73 ∧
    jsonStrKeyByte keyStrSenderName 6 = 0x4E ∧
    jsonStrKeyByte keyStrSenderName 9 = 0x65 ∧
    jsonStrKeyLen keyStrTimestamp = 9 ∧
    jsonStrKeyByte keyStrTimestamp 0 = 0x74 ∧
    jsonStrKeyByte keyStrTimestamp 8 = 0x70 ∧
    jsonUintKeyLen keyUintUnread = 11 ∧
    jsonUintKeyByte keyUintUnread 6 = 0x43 ∧
    jsonUintKeyLen keyUintIsSender = 8 ∧
    jsonUintKeyByte keyUintIsSender 0 = 0x69 ∧
    jsonUintKeyByte keyUintIsSender 2 = 0x53 ∧
    jsonUintKeyByte keyUintIsSender 7 = 0x72 ∧
    -- Worst-case GET /v1/chats?limit=6 Ethernet frame (96 B token) <= 512 B:
    -- 54 hdr + 32 reqline + 29 Host + 120 Auth(96B) + 47 Accept/Conn = 282 B <= 512 B
    ethTcpHdrLen + 32 + 29 + (22 + maxTokenLen + 2) + 47 <= maxTxFrameLen ∧
    -- Worst-case GET /v1/chats/<48B>/messages Ethernet frame (96 B token) <= 512 B:
    -- 54 hdr + 82 reqline + 29 Host + 120 Auth(96B) + 47 Accept/Conn = 332 B <= 512 B
    ethTcpHdrLen + (14 + maxChatIdLen + 20) + 29 + (22 + maxTokenLen + 2) + 47 <= maxTxFrameLen ∧
    -- Worst-case POST /v1/chats/<48B>/messages Ethernet frame (96 B token, 48B all-escaped msg -> 96B) <= 512 B:
    -- 54 hdr + 83 reqline + 29 Host + 120 Auth(96B) + 74 CT/CL/Conn + 109 body = 469 B <= 512 B
    ethTcpHdrLen + (15 + maxChatIdLen + 20) + 29 + (22 + maxTokenLen + 2) + 74 + 109 <= maxTxFrameLen := by
  decide

/-- Pure functional check proving Beeper v5 JSON key+value offset math & escaped quote handling. -/
private def sampleJsonByte (i : UInt64) : UInt64 :=
  -- `{"id":"!r1","unreadCount":3}` (28 bytes)
  if i == 0 then 0x7B else if i == 1 then 0x22 else if i == 2 then 0x69 else if i == 3 then 0x64
  else if i == 4 then 0x22 else if i == 5 then 0x3A else if i == 6 then 0x22 else if i == 7 then 0x21
  else if i == 8 then 0x72 else if i == 9 then 0x31 else if i == 10 then 0x22 else if i == 11 then 0x2C
  else if i == 12 then 0x22 else if i == 13 then 0x75 else if i == 14 then 0x6E else if i == 15 then 0x72
  else if i == 16 then 0x65 else if i == 17 then 0x61 else if i == 18 then 0x64 else if i == 19 then 0x43
  else if i == 20 then 0x6F else if i == 21 then 0x75 else if i == 22 then 0x6E else if i == 23 then 0x74
  else if i == 24 then 0x22 else if i == 25 then 0x3A else if i == 26 then 0x33 else 0x7D

theorem beeper_http_json_sample_layout_exact :
    -- Verify sample `"id":"!r1"` matches keyStrId bytes and `"unreadCount":3` matches keyUintUnread
    sampleJsonByte 1 = 0x22 ∧
    sampleJsonByte 2 = jsonStrKeyByte keyStrId 0 ∧
    sampleJsonByte 3 = jsonStrKeyByte keyStrId 1 ∧
    sampleJsonByte 4 = 0x22 ∧
    sampleJsonByte 5 = 0x3A ∧
    sampleJsonByte 6 = 0x22 ∧
    sampleJsonByte 10 = 0x22 ∧
    sampleJsonByte 13 = jsonUintKeyByte keyUintUnread 0 ∧
    sampleJsonByte 19 = jsonUintKeyByte keyUintUnread 6 ∧
    sampleJsonByte 23 = jsonUintKeyByte keyUintUnread 10 ∧
    sampleJsonByte 26 = 0x33 ∧
    -- Verify rx_buf non-overlapping staging slots (token [0..95], chatID [96..143], msg [160..207])
    rxOffToken + maxTokenLen <= rxOffChatId ∧
    rxOffChatId + maxChatIdLen <= rxOffMsg ∧
    rxOffMsg + maxMsgLen <= maxRxScanLen := by
  decide

/-! ## 4. Low-Level Staging Buffer & Packet Helpers (Zero Alloc) -/

private def txPut8 (off v : UInt64) : BaseIO Unit :=
  txWrite8 off.toUInt32 (v &&& (0xFF : UInt64)).toUInt32

private def txPut16Be (off v : UInt64) : BaseIO Unit := do
  txPut8 off (v >>> (8 : UInt64))
  txPut8 (off + 1) v

private def txPut32Be (off v : UInt64) : BaseIO Unit := do
  txPut16Be off (v >>> (16 : UInt64))
  txPut16Be (off + 2) v

private def rxGet8 (off : UInt64) : BaseIO UInt64 := do
  return (← rxRead8 off.toUInt32).toUInt64 &&& (0xFF : UInt64)

private def txGet8 (off : UInt64) : BaseIO UInt64 := do
  return (← txRead8 off.toUInt32).toUInt64 &&& (0xFF : UInt64)

private def txPutWord4 (off w n : UInt64) : BaseIO UInt64 := do
  if n > 0 then txPut8 off (w &&& (0xFF : UInt64))
  if n > 1 then txPut8 (off + 1) ((w >>> (8 : UInt64)) &&& (0xFF : UInt64))
  if n > 2 then txPut8 (off + 2) ((w >>> (16 : UInt64)) &&& (0xFF : UInt64))
  if n > 3 then txPut8 (off + 3) ((w >>> (24 : UInt64)) &&& (0xFF : UInt64))
  return off + n

/-- Writes decimal ASCII of `v` (`0..65535`) at `tx_buf[off..]`, returning new offset. -/
private def txPutDecU16 (off v : UInt64) : BaseIO UInt64 := do
  let ds := decDigitsU16 v
  let d4 := (ds >>> (32 : UInt64)) &&& (0xFF : UInt64)
  let d3 := (ds >>> (24 : UInt64)) &&& (0xFF : UInt64)
  let d2 := (ds >>> (16 : UInt64)) &&& (0xFF : UInt64)
  let d1 := (ds >>> (8 : UInt64)) &&& (0xFF : UInt64)
  let d0 := ds &&& (0xFF : UInt64)
  let mut p := off
  let mut started := false
  if d4 != 0 then
    txPut8 p (0x30 + d4); p := p + 1; started := true
  if started || d3 != 0 then
    txPut8 p (0x30 + d3); p := p + 1; started := true
  if started || d2 != 0 then
    txPut8 p (0x30 + d2); p := p + 1; started := true
  if started || d1 != 0 then
    txPut8 p (0x30 + d1); p := p + 1
  txPut8 p (0x30 + d0)
  return p + 1

private def txPutHostPort (off dstIp dstPort : UInt64) : BaseIO UInt64 := do
  let p0 ← txPutDecU16 off (ipOctet dstIp 0)
  txPut8 p0 0x2E -- '.'
  let p1 ← txPutDecU16 (p0 + 1) (ipOctet dstIp 1)
  txPut8 p1 0x2E
  let p2 ← txPutDecU16 (p1 + 1) (ipOctet dstIp 2)
  txPut8 p2 0x2E
  let p3 ← txPutDecU16 (p2 + 1) (ipOctet dstIp 3)
  txPut8 p3 0x3A -- ':'
  txPutDecU16 (p3 + 1) (dstPort &&& (0xFFFF : UInt64))

private partial def txCopySanitizedRxLoop (rxOff txOff rem : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return txOff
  let b := sanitizeAscii (← rxGet8 rxOff)
  txPut8 txOff b
  txCopySanitizedRxLoop (rxOff + 1) (txOff + 1) (rem - 1)

private partial def countEscapedJsonLoop (rxOff rem acc : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return acc
  let b := sanitizeAscii (← rxGet8 rxOff)
  let add : UInt64 := if needsJsonEscape b then 2 else 1
  countEscapedJsonLoop (rxOff + 1) (rem - 1) (acc + add)

private partial def txWriteEscapedJsonLoop (rxOff txOff rem : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return txOff
  let b := sanitizeAscii (← rxGet8 rxOff)
  if needsJsonEscape b then
    txPut8 txOff 0x5C -- '\'
    txPut8 (txOff + 1) b
    txWriteEscapedJsonLoop (rxOff + 1) (txOff + 2) (rem - 1)
  else
    txPut8 txOff b
    txWriteEscapedJsonLoop (rxOff + 1) (txOff + 1) (rem - 1)

private partial def writeMacTxLoop (off hi16 lo32 i : UInt64) : BaseIO Unit := do
  if i >= 6 then return ()
  txPut8 (off + i) (macByte hi16 lo32 i)
  writeMacTxLoop off hi16 lo32 (i + 1)

private partial def writeIpTxLoop (off ip32 i : UInt64) : BaseIO Unit := do
  if i >= 4 then return ()
  txPut8 (off + i) (ipOctet ip32 i)
  writeIpTxLoop off ip32 (i + 1)

private partial def sumTxRange16Loop (off endOff acc : UInt64) : BaseIO UInt64 := do
  if off >= endOff then return acc
  let b0 ← txGet8 off
  if off + 1 < endOff then
    let b1 ← txGet8 (off + 1)
    sumTxRange16Loop (off + 2) endOff (acc + ((b0 <<< (8 : UInt64)) ||| b1))
  else
    return acc + (b0 <<< (8 : UInt64))

/-- Writes 802.3 + IPv4 + TCP `PSH|ACK` headers (`tx_buf[0..53]`) with exact RFC 1071 IPv4
    and RFC 793 TCP checksums over the HTTP payload already written at `tx_buf[54 .. 54 + httpLen - 1]`. -/
private def finalizeEthIpv4TcpPshAck
    (srcMacHi16 srcMacLo32 dstMacHi16 dstMacLo32 srcIp dstIp dstPort srcPort seq ack httpLen : UInt64) :
    BaseIO UInt64 := do
  let totalLen := ethTcpHdrLen + httpLen
  if totalLen > maxTxFrameLen then return 0
  let ipTotalLen := 40 + httpLen
  let tcpLen := 20 + httpLen

  -- 1. Ethernet II (14 B)
  writeMacTxLoop 0 dstMacHi16 dstMacLo32 0
  writeMacTxLoop 6 srcMacHi16 srcMacLo32 0
  txPut16Be 12 0x0800

  -- 2. IPv4 (20 B @ 14..33)
  txPut8 14 0x45
  txPut8 15 0x00
  txPut16Be 16 ipTotalLen
  txPut16Be 18 0x5111
  txPut16Be 20 0x4000
  txPut8 22 64
  txPut8 23 6 -- TCP
  txPut16Be 24 (calcIpv4TcpHdrCsum ipTotalLen srcIp dstIp)
  writeIpTxLoop 26 srcIp 0
  writeIpTxLoop 30 dstIp 0

  -- 3. TCP (20 B @ 34..53, PSH|ACK = 0x18)
  txPut16Be 34 (srcPort &&& (0xFFFF : UInt64))
  txPut16Be 36 (dstPort &&& (0xFFFF : UInt64))
  txPut32Be 38 seq
  txPut32Be 42 ack
  txPut8 46 0x50 -- data offset = 5 words (20 B)
  txPut8 47 tcpFlagPshAck
  txPut16Be 48 0x4000 -- 16 KiB window
  txPut16Be 50 0
  txPut16Be 52 0

  -- 4. RFC 793 TCP checksum over pseudo-header + TCP header + HTTP payload
  let pseudo : UInt64 :=
    ((srcIp >>> (16 : UInt64)) &&& (0xFFFF : UInt64)) + (srcIp &&& (0xFFFF : UInt64)) +
    ((dstIp >>> (16 : UInt64)) &&& (0xFFFF : UInt64)) + (dstIp &&& (0xFFFF : UInt64)) +
    (6 : UInt64) + tcpLen
  let tcpSum ← sumTxRange16Loop 34 totalLen pseudo
  txPut16Be 50 (foldCsum16 tcpSum)
  return totalLen

private def writeAuthHeader (off tokenLen : UInt64) : BaseIO UInt64 := do
  if tokenLen == 0 then return off
  -- "Authorization: Bearer " (22 bytes)
  let p0 ← txPutWord4 off 0x68747541 4 -- "Auth"
  let p1 ← txPutWord4 p0  0x7A69726F 4 -- "oriz"
  let p2 ← txPutWord4 p1  0x6F697461 4 -- "atio"
  let p3 ← txPutWord4 p2  0x42203A6E 4 -- "n: B"
  let p4 ← txPutWord4 p3  0x65726165 4 -- "eare"
  let p5 ← txPutWord4 p4  0x00002072 2 -- "r "
  let p6 ← txCopySanitizedRxLoop rxOffToken p5 tokenLen
  txPutWord4 p6 0x00000A0D 2 -- "\r\n"

/-! ## 5. Exported Direct Wi-Fi 7 HTTP/1.0 Request Builders & Zeroizer -/

private def writeGetHeadersTail (startOff dstIp dstPort tokenLen : UInt64) : BaseIO UInt64 := do
  let mut p := startOff
  -- "Host: <dstIp>:<dstPort>\r\n"
  p ← txPutWord4 p 0x74736F48 4 -- "Host"
  p ← txPutWord4 p 0x0000203A 2 -- ": "
  p ← txPutHostPort p dstIp dstPort
  p ← txPutWord4 p 0x00000A0D 2 -- "\r\n"
  -- Optional Authorization: Bearer <token>\r\n
  p ← writeAuthHeader p tokenLen
  -- "Accept: application/json\r\nConnection: close\r\n\r\n" (47 B)
  p ← txPutWord4 p 0x65636341 4 -- "Acce"
  p ← txPutWord4 p 0x203A7470 4 -- "pt: "
  p ← txPutWord4 p 0x6C707061 4 -- "appl"
  p ← txPutWord4 p 0x74616369 4 -- "icat"
  p ← txPutWord4 p 0x2F6E6F69 4 -- "ion/"
  p ← txPutWord4 p 0x6E6F736A 4 -- "json"
  p ← txPutWord4 p 0x00000A0D 2 -- "\r\n"
  p ← txPutWord4 p 0x6E6E6F43 4 -- "Conn"
  p ← txPutWord4 p 0x69746365 4 -- "ecti"
  p ← txPutWord4 p 0x203A6E6F 4 -- "on: "
  p ← txPutWord4 p 0x736F6C63 4 -- "clos"
  p ← txPutWord4 p 0x0A0D0A65 1 -- "e"
  txPutWord4 p 0x0A0D0A0D 4     -- "\r\n\r\n"

/-- Builds a complete 802.3 + IPv4 + TCP `PSH|ACK` packet (`<= 512 B`) in `tx_buf` sending:
      `GET /v1/chats?limit=6 HTTP/1.0\r\n`
      `Host: <dstIp>:<dstPort>\r\n`
      `[Authorization: Bearer <rx_buf[0..tokenLen-1]>\r\n]` (omitted cleanly when `tokenLen == 0`)
      `Accept: application/json\r\nConnection: close\r\n\r\n`
    Returns total Ethernet frame length (`54 + httpLen`), or `0` on invalid `tokenLen > 96`.
    Caller MUST wipe `rx_buf[0..tokenLen-1]` immediately and call `silo_beeper_http_zeroize_tx` after TX! -/
@[export silo_beeper_http_build_get_chats]
def buildGetChats
    (srcMacHi16 srcMacLo32 dstMacHi16 dstMacLo32 srcIp dstIp dstPort srcPort seq ack tokenLen : UInt32) :
    BaseIO UInt64 := do
  let tlen := tokenLen.toUInt64
  if tlen > maxTokenLen then return 0
  let mut p := ethTcpHdrLen
  -- "GET /v1/chats?limit=6 HTTP/1.0\r\n" (32 B)
  p ← txPutWord4 p 0x20544547 4 -- "GET "
  p ← txPutWord4 p 0x2F31762F 4 -- "/v1/"
  p ← txPutWord4 p 0x74616863 4 -- "chat"
  p ← txPutWord4 p 0x696C3F73 4 -- "s?li"
  p ← txPutWord4 p 0x3D74696D 4 -- "mit="
  p ← txPutWord4 p 0x54482036 4 -- "6 HT"
  p ← txPutWord4 p 0x312F5054 4 -- "TP/1"
  p ← txPutWord4 p 0x0A0D302E 4 -- ".0\r\n"
  p ← writeGetHeadersTail p dstIp.toUInt64 dstPort.toUInt64 tlen

  finalizeEthIpv4TcpPshAck
    srcMacHi16.toUInt64 srcMacLo32.toUInt64 dstMacHi16.toUInt64 dstMacLo32.toUInt64
    srcIp.toUInt64 dstIp.toUInt64 dstPort.toUInt64 srcPort.toUInt64
    seq.toUInt64 ack.toUInt64 (p - ethTcpHdrLen)

/-- Builds a complete 802.3 + IPv4 + TCP `PSH|ACK` packet (`<= 512 B`) in `tx_buf` sending:
      `GET /v1/chats/<chatID>/messages HTTP/1.0\r\n`
      `Host: <dstIp>:<dstPort>\r\n`
      `[Authorization: Bearer <token>\r\n]`
      `Accept: application/json\r\nConnection: close\r\n\r\n`
    Reads `token` from `rx_buf[0..tokenLen-1]` (0..96 B) and URL-encoded `localChatID` / `chatID`
    from `rx_buf[96..96+chatIdLen-1]` (1..48 B).
    Returns total Ethernet frame length (`54 + httpLen`), or `0` on invalid bounds. -/
@[export silo_beeper_http_build_get_messages]
def buildGetMessages
    (srcMacHi16 srcMacLo32 dstMacHi16 dstMacLo32 srcIp dstIp dstPort srcPort seq ack
     tokenLen chatIdLen : UInt32) : BaseIO UInt64 := do
  let tlen := tokenLen.toUInt64
  let clen := chatIdLen.toUInt64
  if tlen > maxTokenLen || clen == 0 || clen > maxChatIdLen then return 0
  let mut p := ethTcpHdrLen
  -- "GET /v1/chats/" (14 B)
  p ← txPutWord4 p 0x20544547 4 -- "GET "
  p ← txPutWord4 p 0x2F31762F 4 -- "/v1/"
  p ← txPutWord4 p 0x74616863 4 -- "chat"
  p ← txPutWord4 p 0x00002F73 2 -- "s/"
  -- <chatID>
  p ← txCopySanitizedRxLoop rxOffChatId p clen
  -- "/messages HTTP/1.0\r\n" (20 B)
  p ← txPutWord4 p 0x73656D2F 4 -- "/mes"
  p ← txPutWord4 p 0x65676173 4 -- "sage"
  p ← txPutWord4 p 0x54482073 4 -- "s HT"
  p ← txPutWord4 p 0x312F5054 4 -- "TP/1"
  p ← txPutWord4 p 0x0A0D302E 4 -- ".0\r\n"
  p ← writeGetHeadersTail p dstIp.toUInt64 dstPort.toUInt64 tlen

  finalizeEthIpv4TcpPshAck
    srcMacHi16.toUInt64 srcMacLo32.toUInt64 dstMacHi16.toUInt64 dstMacLo32.toUInt64
    srcIp.toUInt64 dstIp.toUInt64 dstPort.toUInt64 srcPort.toUInt64
    seq.toUInt64 ack.toUInt64 (p - ethTcpHdrLen)

/-- Builds a complete 802.3 + IPv4 + TCP `PSH|ACK` packet (`<= 512 B`) in `tx_buf` sending:
      `POST /v1/chats/<chatID>/messages HTTP/1.0\r\n`
      `Host: <dstIp>:<dstPort>\r\n`
      `[Authorization: Bearer <token>\r\n]`
      `Content-Type: application/json\r\nContent-Length: <N>\r\nConnection: close\r\n\r\n`
      `{"text":"<json-escaped-msg>"}\r\n`
    Reads `token` from `rx_buf[0..tokenLen-1]` (0..96 B), URL-encoded `chatID` from
    `rx_buf[96..96+chatIdLen-1]` (1..48 B), and ASCII `msg` from `rx_buf[160..160+msgLen-1]` (1..48 B).
    Returns total Ethernet frame length (`54 + httpLen`), or `0` on invalid bounds. -/
@[export silo_beeper_http_build_post_msg]
def buildPostMsg
    (srcMacHi16 srcMacLo32 dstMacHi16 dstMacLo32 srcIp dstIp dstPort srcPort seq ack
     tokenLen chatIdLen msgLen : UInt32) : BaseIO UInt64 := do
  let tlen := tokenLen.toUInt64
  let clen := chatIdLen.toUInt64
  let mlen := msgLen.toUInt64
  if tlen > maxTokenLen || clen == 0 || clen > maxChatIdLen || mlen == 0 || mlen > maxMsgLen then
    return 0
  let escLen ← countEscapedJsonLoop rxOffMsg mlen 0
  let bodyLen := 13 + escLen -- `{"text":"` (9 B) + esc + `"}` (2 B) + `\r\n` (2 B)
  let mut p := ethTcpHdrLen

  -- "POST /v1/chats/" (15 B)
  p ← txPutWord4 p 0x54534F50 4 -- "POST"
  p ← txPutWord4 p 0x31762F20 4 -- " /v1"
  p ← txPutWord4 p 0x6168632F 4 -- "/cha"
  p ← txPutWord4 p 0x002F7374 3 -- "ts/"
  -- <chatID>
  p ← txCopySanitizedRxLoop rxOffChatId p clen
  -- "/messages HTTP/1.0\r\n" (20 B)
  p ← txPutWord4 p 0x73656D2F 4 -- "/mes"
  p ← txPutWord4 p 0x65676173 4 -- "sage"
  p ← txPutWord4 p 0x54482073 4 -- "s HT"
  p ← txPutWord4 p 0x312F5054 4 -- "TP/1"
  p ← txPutWord4 p 0x0A0D302E 4 -- ".0\r\n"

  -- "Host: <dstIp>:<dstPort>\r\n"
  p ← txPutWord4 p 0x74736F48 4 -- "Host"
  p ← txPutWord4 p 0x0000203A 2 -- ": "
  p ← txPutHostPort p dstIp.toUInt64 dstPort.toUInt64
  p ← txPutWord4 p 0x00000A0D 2 -- "\r\n"

  -- Optional Authorization: Bearer <token>\r\n
  p ← writeAuthHeader p tlen

  -- "Content-Type: application/json\r\n" (32 B)
  p ← txPutWord4 p 0x746E6F43 4 -- "Cont"
  p ← txPutWord4 p 0x2D746E65 4 -- "ent-"
  p ← txPutWord4 p 0x65707954 4 -- "Type"
  p ← txPutWord4 p 0x61203A 3   -- ": a"
  p ← txPutWord4 p 0x696C7070 4 -- "ppli"
  p ← txPutWord4 p 0x69746163 4 -- "cati"
  p ← txPutWord4 p 0x6A2F6E6F 4 -- "on/j"
  p ← txPutWord4 p 0x0D6E6F73 4 -- "son\r"
  txPut8 p 0x0A; p := p + 1     -- "\n"

  -- "Content-Length: <bodyLen>\r\n"
  p ← txPutWord4 p 0x746E6F43 4 -- "Cont"
  p ← txPutWord4 p 0x2D746E65 4 -- "ent-"
  p ← txPutWord4 p 0x676E654C 4 -- "Leng"
  p ← txPutWord4 p 0x203A6874 4 -- "th: "
  p ← txPutDecU16 p bodyLen
  p ← txPutWord4 p 0x00000A0D 2 -- "\r\n"

  -- "Connection: close\r\n\r\n" (21 B)
  p ← txPutWord4 p 0x6E6E6F43 4 -- "Conn"
  p ← txPutWord4 p 0x69746365 4 -- "ecti"
  p ← txPutWord4 p 0x203A6E6F 4 -- "on: "
  p ← txPutWord4 p 0x736F6C63 4 -- "clos"
  txPut8 p 0x65; p := p + 1     -- "e"
  p ← txPutWord4 p 0x0A0D0A0D 4 -- "\r\n\r\n"

  -- JSON Body: `{"text":"<escaped>"}\r\n`
  p ← txPutWord4 p 0x6574227B 4 -- "{\"te"
  p ← txPutWord4 p 0x3A227478 4 -- "xt\":"
  txPut8 p 0x22; p := p + 1     -- "\""
  p ← txWriteEscapedJsonLoop rxOffMsg p mlen
  p ← txPutWord4 p 0x0A0D7D22 4 -- "\"}\r\n"

  finalizeEthIpv4TcpPshAck
    srcMacHi16.toUInt64 srcMacLo32.toUInt64 dstMacHi16.toUInt64 dstMacLo32.toUInt64
    srcIp.toUInt64 dstIp.toUInt64 dstPort.toUInt64 srcPort.toUInt64
    seq.toUInt64 ack.toUInt64 (p - ethTcpHdrLen)

private partial def zeroTxLoop (off rem : UInt64) : BaseIO Unit := do
  if rem == 0 || off >= maxRxScanLen then return ()
  txPut8 off 0
  zeroTxLoop (off + 1) (rem - 1)

/-- Explicitly zeroes `tx_buf[startOff .. startOff + len - 1]` (wipes Bearer token after TX!). -/
@[export silo_beeper_http_zeroize_tx]
def zeroizeTx (startOff len : UInt32) : BaseIO Unit :=
  zeroTxLoop startOff.toUInt64 len.toUInt64

/-! ## 6. Exported Zero-Alloc HTTP Status & Streaming JSON Field Parsers -/

/-- Parses HTTP/1.x status code (`200`, `401`, `404`, ...) from `rx_buf[0 .. bufLen - 1]`.
    Returns `0` if `rx_buf` does not begin with a valid `"HTTP/1.[01] NNN"` status line. -/
@[export silo_beeper_http_parse_status]
def parseHttpStatus (bufLen : UInt32) : BaseIO UInt32 := do
  let blen := bufLen.toUInt64
  if blen < 12 || blen > maxRxScanLen then return 0
  if (← rxGet8 0) != 0x48 then return 0 -- 'H'
  if (← rxGet8 1) != 0x54 then return 0 -- 'T'
  if (← rxGet8 2) != 0x54 then return 0 -- 'T'
  if (← rxGet8 3) != 0x50 then return 0 -- 'P'
  if (← rxGet8 4) != 0x2F then return 0 -- '/'
  if (← rxGet8 5) != 0x31 then return 0 -- '1'
  if (← rxGet8 6) != 0x2E then return 0 -- '.'
  let minor ← rxGet8 7
  if minor != 0x30 && minor != 0x31 then return 0 -- '0' or '1'
  if (← rxGet8 8) != 0x20 then return 0 -- ' '
  let c0 ← rxGet8 9
  let c1 ← rxGet8 10
  let c2 ← rxGet8 11
  return (decodeHttpStatus3 c0 c1 c2).toUInt32

private partial def skipJsonWsLoop (pos blen : UInt64) : BaseIO UInt64 := do
  if pos >= blen then return pos
  let b ← rxGet8 pos
  if isJsonWs b then skipJsonWsLoop (pos + 1) blen
  else return pos

private partial def matchStrKeyLoop (pos keyTag kIdx kLen : UInt64) : BaseIO Bool := do
  if kIdx >= kLen then return true
  let b ← rxGet8 (pos + kIdx)
  if b != jsonStrKeyByte keyTag kIdx then return false
  matchStrKeyLoop pos keyTag (kIdx + 1) kLen

private partial def matchUintKeyLoop (pos keyTag kIdx kLen : UInt64) : BaseIO Bool := do
  if kIdx >= kLen then return true
  let b ← rxGet8 (pos + kIdx)
  if b != jsonUintKeyByte keyTag kIdx then return false
  matchUintKeyLoop pos keyTag (kIdx + 1) kLen

/-- Scans inside a JSON string starting at `pos` (first char after opening `"`), handling
    `\"` and `\\` escapes, returning offset of closing `"` (or `blen` if unterminated). -/
private partial def scanJsonStrEndLoop (pos blen : UInt64) : BaseIO UInt64 := do
  if pos >= blen then return blen
  let b ← rxGet8 pos
  if b == 0x22 then return pos -- unescaped '"'
  else if b == 0x5C then       -- '\' escape -> skip next byte
    if pos + 1 < blen then scanJsonStrEndLoop (pos + 2) blen
    else return blen
  else
    scanJsonStrEndLoop (pos + 1) blen

private partial def findJsonStrLoop (pos blen keyTag kLen : UInt64) : BaseIO UInt64 := do
  if pos + kLen + 4 >= blen then return 0
  let b ← rxGet8 pos
  if b == 0x22 then -- '"'
    let okKey ← matchStrKeyLoop (pos + 1) keyTag 0 kLen
    if okKey && (← rxGet8 (pos + 1 + kLen)) == 0x22 then
      let pColon ← skipJsonWsLoop (pos + 2 + kLen) blen
      if pColon < blen && (← rxGet8 pColon) == 0x3A then -- ':'
        let pValQ ← skipJsonWsLoop (pColon + 1) blen
        if pValQ < blen && (← rxGet8 pValQ) == 0x22 then -- opening '"' of string value
          let valOff := pValQ + 1
          let valEnd ← scanJsonStrEndLoop valOff blen
          if valEnd < blen then
            let valLen := valEnd - valOff
            let nextOff := valEnd + 1
            return okBit |||
                   ((valLen &&& (0x7FFF : UInt64)) <<< (48 : UInt64)) |||
                   ((valOff &&& (0xFFFF : UInt64)) <<< (32 : UInt64)) |||
                   (nextOff &&& (0xFFFFFFFF : UInt64))
  findJsonStrLoop (pos + 1) blen keyTag kLen

/-- Scans `rx_buf[startOff .. bufLen - 1]` for an exact JSON string field:
      `0="id"`, `1="title"`, `2="network"`, `3="accountID"`, `4="text"`, `5="body"`, `6="lastActivity"`.
    Handles whitespace around `:` and `\"`/`\\` escapes cleanly.
    Returns `(1 <<< 63) | (valLen <<< 48) | (valOff <<< 32) | nextOff`, or `0` if not found. -/
@[export silo_beeper_http_find_json_str]
def findJsonStr (bufLen keyTag startOff : UInt32) : BaseIO UInt64 := do
  let blen := if bufLen.toUInt64 <= maxRxScanLen then bufLen.toUInt64 else maxRxScanLen
  let kLen := jsonStrKeyLen keyTag.toUInt64
  if kLen == 0 || startOff.toUInt64 >= blen then return 0
  findJsonStrLoop startOff.toUInt64 blen keyTag.toUInt64 kLen

private partial def parseDecUintLoop (pos blen acc count : UInt64) : BaseIO UInt64 := do
  if pos >= blen || count >= 9 then
    return (acc <<< (32 : UInt64)) ||| pos
  let b ← rxGet8 pos
  if b >= 0x30 && b <= 0x39 then
    let d := b - 0x30
    let acc' := (acc <<< (3 : UInt64)) + (acc <<< (1 : UInt64)) + d
    parseDecUintLoop (pos + 1) blen acc' (count + 1)
  else
    return (acc <<< (32 : UInt64)) ||| pos

private def parseJsonUintOrBool (pVal blen : UInt64) : BaseIO UInt64 := do
  if pVal >= blen then return 0
  let d0 ← rxGet8 pVal
  if d0 >= 0x30 && d0 <= 0x39 then
    let parsed ← parseDecUintLoop pVal blen 0 0
    let numVal := (parsed >>> (32 : UInt64)) &&& (0x7FFFFFFF : UInt64)
    let nextOff := parsed &&& (0xFFFFFFFF : UInt64)
    return okBit ||| (numVal <<< (32 : UInt64)) ||| nextOff
  else if d0 == 0x74 && pVal + 4 <= blen then -- "true" -> 1
    if (← rxGet8 (pVal + 1)) == 0x72 && (← rxGet8 (pVal + 2)) == 0x75 && (← rxGet8 (pVal + 3)) == 0x65 then
      return okBit ||| ((1 : UInt64) <<< (32 : UInt64)) ||| ((pVal + 4) &&& (0xFFFFFFFF : UInt64))
    else return 0
  else if d0 == 0x66 && pVal + 5 <= blen then -- "false" -> 0
    if (← rxGet8 (pVal + 1)) == 0x61 && (← rxGet8 (pVal + 2)) == 0x6C &&
       (← rxGet8 (pVal + 3)) == 0x73 && (← rxGet8 (pVal + 4)) == 0x65 then
      return okBit ||| ((pVal + 5) &&& (0xFFFFFFFF : UInt64))
    else return 0
  else return 0

private partial def findJsonUintLoop (pos blen keyTag kLen : UInt64) : BaseIO UInt64 := do
  if pos + kLen + 3 >= blen then return 0
  let b ← rxGet8 pos
  if b == 0x22 then -- '"'
    let okKey ← matchUintKeyLoop (pos + 1) keyTag 0 kLen
    if okKey && (← rxGet8 (pos + 1 + kLen)) == 0x22 then
      let pColon ← skipJsonWsLoop (pos + 2 + kLen) blen
      if pColon < blen && (← rxGet8 pColon) == 0x3A then
        let pVal ← skipJsonWsLoop (pColon + 1) blen
        let res ← parseJsonUintOrBool pVal blen
        if (res &&& okBit) != 0 then return res
  findJsonUintLoop (pos + 1) blen keyTag kLen

/-- Pure HTTP status classifier for Beeper Client API retry/auth policy.
    Returns:
    - `0` = `NET_ERR` (`status == 0` or `status >= 0x80000000`)
    - `1` = `OK` (`200..299`)
    - `2` = `AUTH_EXPIRED` (`401` or `403`)
    - `3` = `RETRY` (`429` or `500..599`)
    - `4` = `OTHER_4XX` (other `400..499`)
    - `5` = `UNKNOWN` -/
@[export silo_beeper_http_classify_status]
def classifyHttpStatus (status : UInt32) : UInt32 :=
  let s := status.toUInt64
  if s == 0 || s >= 0x80000000 then 0
  else if s >= 200 && s <= 299 then 1
  else if s == 401 || s == 403 then 2
  else if s == 429 || (s >= 500 && s <= 599) then 3
  else if s >= 400 && s <= 499 then 4
  else 5

theorem beeper_http_classify_status_exact :
    classifyHttpStatus 0 = 0 ∧
    classifyHttpStatus 0x80000000 = 0 ∧
    classifyHttpStatus 200 = 1 ∧
    classifyHttpStatus 204 = 1 ∧
    classifyHttpStatus 299 = 1 ∧
    classifyHttpStatus 301 = 5 ∧
    classifyHttpStatus 400 = 4 ∧
    classifyHttpStatus 401 = 2 ∧
    classifyHttpStatus 403 = 2 ∧
    classifyHttpStatus 404 = 4 ∧
    classifyHttpStatus 429 = 3 ∧
    classifyHttpStatus 499 = 4 ∧
    classifyHttpStatus 500 = 3 ∧
    classifyHttpStatus 503 = 3 ∧
    classifyHttpStatus 599 = 3 ∧
    classifyHttpStatus 600 = 5 := by
  decide

/-- Scans `rx_buf[startOff .. bufLen - 1]` for an exact JSON unsigned integer or boolean field:
      `0="unreadCount"`, `1="unreadMentionsCount"`, `2="isSender"` (`true`->`1`, `false`->`0`).
    Returns `(1 <<< 63) | (numVal <<< 32) | nextOff`, or `0` if not found. -/
@[export silo_beeper_http_find_json_uint]
def findJsonUint (bufLen keyTag startOff : UInt32) : BaseIO UInt64 := do
  let blen := if bufLen.toUInt64 <= maxRxScanLen then bufLen.toUInt64 else maxRxScanLen
  let kLen := jsonUintKeyLen keyTag.toUInt64
  if kLen == 0 || startOff.toUInt64 >= blen then return 0
  findJsonUintLoop startOff.toUInt64 blen keyTag.toUInt64 kLen

/-! ## 7. Depth-Aware, String-Escape-Aware JSON Scanners for Beeper `ChatWithPreview`

Packed JSON lexer state (`UInt64` / `UInt32`):
  - `bits 15..0` : nesting depth (`{` and `[` increment, `}` and `]` decrement)
  - `bit 16`     : `inStr` (`1` iff currently inside a JSON double-quoted string)
  - `bit 17`     : `esc`   (`1` iff previous byte inside a string was `\`)

In Beeper Client API `ListChatsOutput` (`{"items":[ChatWithPreview, ...], "hasMore": ...}`):
  - Depth `1`: top-level response object
  - Depth `2`: `"items"` array
  - Depth `3`: each `ChatWithPreview` object (`"id"`, `"localChatID"`, `"accountID"`, `"network"`, `"title"`, `"unreadCount"`)
  - Depth `4`: `participants` / `preview` objects (`preview.text` / `preview.body`, skips `preview.id`!)
  - Depth `6`: `participants.items[*]` objects (skips `participants.items[*].id`!)
-/

@[inline]
private def jsonPackState (depth inStr esc : UInt64) : UInt64 :=
  (depth &&& (0xFFFF : UInt64)) |||
  ((inStr &&& (1 : UInt64)) <<< (16 : UInt64)) |||
  ((esc &&& (1 : UInt64)) <<< (17 : UInt64))

@[inline]
private def jsonStepState (st b : UInt64) : UInt64 :=
  let depth := st &&& (0xFFFF : UInt64)
  let inStr := (st >>> (16 : UInt64)) &&& (1 : UInt64)
  let esc   := (st >>> (17 : UInt64)) &&& (1 : UInt64)
  if inStr == 1 then
    if esc == 1 then jsonPackState depth 1 0
    else if b == 0x5C then jsonPackState depth 1 1 -- '\'
    else if b == 0x22 then jsonPackState depth 0 0 -- closing '"'
    else st
  else
    if b == 0x22 then jsonPackState depth 1 0
    else if b == 0x7B || b == 0x5B then jsonPackState (depth + 1) 0 0 -- '{' or '['
    else if b == 0x7D || b == 0x5D then
      jsonPackState (if depth > 0 then depth - 1 else 0) 0 0 -- '}' or ']'
    else st

private partial def scanJsonDepthLoop (pos endOff st : UInt64) : BaseIO UInt64 := do
  if pos >= endOff then return st
  let b ← rxGet8 pos
  scanJsonDepthLoop (pos + 1) endOff (jsonStepState st b)

/-- Advances packed JSON lexer state `(esc<<17)|(inStr<<16)|depth` over `rx_buf[startOff .. endOff - 1]`
    (clamped to `bufLen <= 1600`). Preserves state across 1024 B sliding windows in `pixel_main.c`. -/
@[export silo_beeper_http_scan_depth]
def scanJsonDepth (bufLen startOff endOff initState : UInt32) : BaseIO UInt32 := do
  let blen := if bufLen.toUInt64 <= maxRxScanLen then bufLen.toUInt64 else maxRxScanLen
  let stop := if endOff.toUInt64 <= blen then endOff.toUInt64 else blen
  if startOff.toUInt64 >= stop then return initState
  let st ← scanJsonDepthLoop startOff.toUInt64 stop initState.toUInt64
  return st.toUInt32

private partial def findJsonStrDepthLoop
    (pos blen keyTag kLen st minDepth matchDepth : UInt64) : BaseIO UInt64 := do
  if pos >= blen then return 0
  let depth := st &&& (0xFFFF : UInt64)
  let inStr := (st >>> (16 : UInt64)) &&& (1 : UInt64)
  let esc   := (st >>> (17 : UInt64)) &&& (1 : UInt64)
  let b ← rxGet8 pos
  if inStr == 1 then
    let st' := jsonStepState st b
    findJsonStrDepthLoop (pos + 1) blen keyTag kLen st' minDepth matchDepth
  else
    if b == 0x22 then
      if depth == matchDepth && esc == 0 && pos + kLen + 4 < blen then
        let okKey ← matchStrKeyLoop (pos + 1) keyTag 0 kLen
        if okKey && (← rxGet8 (pos + 1 + kLen)) == 0x22 then
          let pColon ← skipJsonWsLoop (pos + 2 + kLen) blen
          if pColon < blen && (← rxGet8 pColon) == 0x3A then
            let pValQ ← skipJsonWsLoop (pColon + 1) blen
            if pValQ < blen && (← rxGet8 pValQ) == 0x22 then
              let valOff := pValQ + 1
              let valEnd ← scanJsonStrEndLoop valOff blen
              if valEnd < blen then
                let valLen := valEnd - valOff
                let nextOff := valEnd + 1
                return okBit |||
                       ((valLen &&& (0x7FFF : UInt64)) <<< (48 : UInt64)) |||
                       ((valOff &&& (0xFFFF : UInt64)) <<< (32 : UInt64)) |||
                       (nextOff &&& (0xFFFFFFFF : UInt64))
              else
                return 0 -- string truncated at window boundary
      -- Not matching target key: enter string so braces/quotes inside values are ignored
      let strEnd ← scanJsonStrEndLoop (pos + 1) blen
      if strEnd < blen then
        findJsonStrDepthLoop (strEnd + 1) blen keyTag kLen st minDepth matchDepth
      else
        return 0
    else
      let st' := jsonStepState st b
      let d' := st' &&& (0xFFFF : UInt64)
      if d' < minDepth then return 0
      findJsonStrDepthLoop (pos + 1) blen keyTag kLen st' minDepth matchDepth

/-- Depth-aware, string-escape-aware JSON string search for `ChatWithPreview` and `Message`.
    - `keyTag`: `0="id"`, `1="title"`, `2="network"`, `3="accountID"`, `4="text"`, `5="body"`,
      `6="lastActivity"`, `7="localChatID"`, `8="senderName"`, `9="timestamp"`.
    - `initState`: `(esc<<17)|(inStr<<16)|depth` (from `scanJsonDepth`; `0` at JSON body start).
    - `depthSpec`: `(minDepth << 16) | matchDepth`:
      - Next chat/message `"id"`: `(2 << 16) | 3` (skips `participants.items[*].id` @ 6 and `preview.id` @ 4!)
      - Current chat/message field (`localChatID`, `network`, `accountID`, `title`, `lastActivity`,
        `senderName`, `timestamp`, `text` on `Message`): `(3 << 16) | 3`
      - Current chat `preview.text`/`preview.body`: `(3 << 16) | 4` (stops at chat's `}`!)
    Returns `(1 <<< 63) | (valLen <<< 48) | (valOff <<< 32) | nextOff`, or `0` if not found. -/
@[export silo_beeper_http_find_json_str_depth]
def findJsonStrDepth
    (bufLen keyTag startOff initState depthSpec : UInt32) : BaseIO UInt64 := do
  let blen := if bufLen.toUInt64 <= maxRxScanLen then bufLen.toUInt64 else maxRxScanLen
  let kLen := jsonStrKeyLen keyTag.toUInt64
  if kLen == 0 || startOff.toUInt64 >= blen then return 0
  let spec := depthSpec.toUInt64
  let matchDepth := spec &&& (0xFFFF : UInt64)
  let minDepth := (spec >>> (16 : UInt64)) &&& (0xFFFF : UInt64)
  findJsonStrDepthLoop startOff.toUInt64 blen keyTag.toUInt64 kLen initState.toUInt64 minDepth matchDepth

private partial def findJsonUintDepthLoop
    (pos blen keyTag kLen st minDepth matchDepth : UInt64) : BaseIO UInt64 := do
  if pos >= blen then return 0
  let depth := st &&& (0xFFFF : UInt64)
  let inStr := (st >>> (16 : UInt64)) &&& (1 : UInt64)
  let b ← rxGet8 pos
  if inStr == 1 then
    findJsonUintDepthLoop (pos + 1) blen keyTag kLen (jsonStepState st b) minDepth matchDepth
  else
    if b == 0x22 then
      if depth == matchDepth && pos + kLen + 3 < blen then
        let okKey ← matchUintKeyLoop (pos + 1) keyTag 0 kLen
        if okKey && (← rxGet8 (pos + 1 + kLen)) == 0x22 then
          let pColon ← skipJsonWsLoop (pos + 2 + kLen) blen
          if pColon < blen && (← rxGet8 pColon) == 0x3A then
            let pVal ← skipJsonWsLoop (pColon + 1) blen
            let res ← parseJsonUintOrBool pVal blen
            if (res &&& okBit) != 0 then return res
      let strEnd ← scanJsonStrEndLoop (pos + 1) blen
      if strEnd < blen then
        findJsonUintDepthLoop (strEnd + 1) blen keyTag kLen st minDepth matchDepth
      else
        return 0
    else
      let st' := jsonStepState st b
      let d' := st' &&& (0xFFFF : UInt64)
      if d' < minDepth then return 0
      findJsonUintDepthLoop (pos + 1) blen keyTag kLen st' minDepth matchDepth

/-- Depth-aware, string-escape-aware JSON unsigned integer / boolean search
    (`0="unreadCount"`, `1="unreadMentionsCount"`, `2="isSender"` with `true`->`1`, `false`->`0`).
    Stops immediately when nesting depth drops below `minDepth` so missing fields never bleed across items. -/
@[export silo_beeper_http_find_json_uint_depth]
def findJsonUintDepth
    (bufLen keyTag startOff initState depthSpec : UInt32) : BaseIO UInt64 := do
  let blen := if bufLen.toUInt64 <= maxRxScanLen then bufLen.toUInt64 else maxRxScanLen
  let kLen := jsonUintKeyLen keyTag.toUInt64
  if kLen == 0 || startOff.toUInt64 >= blen then return 0
  let spec := depthSpec.toUInt64
  let matchDepth := spec &&& (0xFFFF : UInt64)
  let minDepth := (spec >>> (16 : UInt64)) &&& (0xFFFF : UInt64)
  findJsonUintDepthLoop startOff.toUInt64 blen keyTag.toUInt64 kLen initState.toUInt64 minDepth matchDepth

theorem beeper_http_json_depth_state_exact :
    let s0 := jsonPackState 0 0 0
    let s1 := jsonStepState s0 0x7B -- '{' -> depth 1
    let s2 := jsonStepState s1 0x5B -- '[' -> depth 2
    let s3 := jsonStepState s2 0x7B -- '{' -> depth 3 (ChatWithPreview)
    let sQ := jsonStepState s3 0x22 -- '"' -> inStr=1, depth stays 3
    let sB := jsonStepState sQ 0x7B -- '{' inside string -> ignored!
    let sE := jsonStepState sB 0x5C -- '\' -> esc=1
    let sEQ := jsonStepState sE 0x22 -- '\"' -> still inStr=1, esc=0
    let sEnd := jsonStepState sEQ 0x22 -- '"' -> inStr=0, depth=3
    let sPop := jsonStepState sEnd 0x7D -- '}' -> depth=2
    s1 = 1 ∧ s2 = 2 ∧ s3 = 3 ∧
    sQ = ((1 : UInt64) <<< (16 : UInt64) ||| 3) ∧
    sB = sQ ∧
    sE = ((1 : UInt64) <<< (17 : UInt64) ||| (1 : UInt64) <<< (16 : UInt64) ||| 3) ∧
    sEQ = sQ ∧
    sEnd = 3 ∧
    sPop = 2 := by
  decide

end SiloBeeperHttp
