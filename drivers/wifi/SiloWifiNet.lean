/-! # SiloWifiNet — Pure-Lean 4 802.3 Ethernet II, ARP (`0x0806`), RFC 2131 DHCP Client & Over-The-Air Wi-Fi 7 IPv4/ICMP Stack

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`, Broadcom `BCM4390` Wi-Fi 7, zero Linux).
Companion to `drivers/wifi/SiloWifiFlow.lean` (IPC v9 MsgBuf data plane) and `drivers/net/SiloNet.lean` (DNS/TCP/HTTP):
  1. **802.3 Ethernet II + ARP (`0x0806`)**:
     - `silo_wifinet_build_arp_req`: complete 42-byte broadcast ARP Request in `tx_buf`.
     - `silo_wifinet_build_arp_reply`: complete 42-byte unicast ARP Reply in `tx_buf`.
     - `silo_wifinet_parse_arp`: validates ARP Reply (`oper=2`) or ARP Request (`oper=1`, also stages
       42-byte ARP Reply in `tx_buf` when `TPA == expectedIp`), returning `(kind <<< 60) | senderMac`.
  2. **Pure-Lean RFC 2131 DHCP Client (`UDP 68 -> 67`)**:
     - `silo_wifinet_build_dhcp`: builds complete 342-byte 802.3 + IPv4 (`0.0.0.0 -> 255.255.255.255`,
       RFC 1071 checksum) + UDP (`68 -> 67`, RFC 768 checksum) + BOOTP/DHCP (`DHCPDISCOVER=1` /
       `DHCPREQUEST=3`, BROADCAST flag `0x8000`, magic cookie `0x63825363`, Client-ID + Req-IP +
       Server-ID + PRL `1,3,6` + End `255`). Fits comfortably inside 512 B `tx_buf`!
     - `silo_wifinet_parse_dhcp`: validates `DHCPOFFER (2)` / `DHCPACK (5)` (`sport=67, dport=68`,
       `op=2`, `xid==expectedXid`, magic cookie, TLV opt 53), returning `(1 <<< 63) | (msgType <<< 56) | yiaddr`.
     - `silo_wifinet_dhcp_opt_ip`: extracts 32-bit IPv4 option (`1=Subnet`, `3=Router`, `6=DNS`, `54=ServerID`).
  3. **Pure-Lean Over-The-Air ICMP Echo Ping & 802.3 IPv4 Framing**:
     - `silo_wifinet_build_icmp_ping`: complete 52-byte 802.3 + IPv4 + ICMP Echo Request (`id=0x5110`,
       payload `"SILO-WIFI7"`) with exact RFC 1071 IPv4 & ICMP checksums.
     - `silo_wifinet_parse_icmp_reply`: validates 802.3 + IPv4 + ICMP Echo Reply (`type=0, code=0,
       id=0x5110, seq==expectedSeq`) + checksums, returning `(1 <<< 63) | (ttl <<< 32) | srcIp`.
     - `silo_wifinet_eth_wrap_ipv4`: in-place wraps a `SiloNet` IPv4 packet (`tx_buf[0..ipLen-1]`)
       with a 14-byte 802.3 `0x0800` header for sending DNS/TCP/HTTP directly over Wi-Fi 7!

Freestanding ARM64 EL2 invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` runtime symbols, zero heap allocations,
    zero changes to `include/lean/lean.h`, zero new C externs (reuses `el2_net_rx_read8`,
    `el2_net_tx_read8`, `el2_net_tx_write8`).
  - 4 kernel-checked `decide` proof bundles verifying Ethernet/ARP offsets & round-trip,
    RFC 1071 IPv4/ICMP checksums, RFC 2131 DHCP TLV parsing & UDP checksums, and Eth-wrap bounds.
-/

namespace SiloWifiNet

/-! ## 1. Narrow Extern Boundaries (Reuses Existing `pixel_main.c` Staging Callbacks — 0 New Externs!) -/

/-- Read byte `idx` from the shared network RX staging buffer (`g_net_rx_buf`). -/
@[extern "el2_net_rx_read8"]
opaque wnRxRead8 (idx : UInt32) : BaseIO UInt32

/-- Write byte `val & 0xFF` at `idx` into the shared network TX staging buffer (`g_net_tx_buf`). -/
@[extern "el2_net_tx_write8"]
opaque wnTxWrite8 (idx val : UInt32) : BaseIO Unit

/-- Read byte `idx` from the shared network TX staging buffer (`g_net_tx_buf`, for checksums/shift). -/
@[extern "el2_net_tx_read8"]
opaque wnTxRead8 (idx : UInt32) : BaseIO UInt32

/-! ## 2. 802.3 Ethernet, ARP, IPv4, UDP, ICMP & RFC 2131 DHCP Constants -/

def okBit                : UInt64 := (1 : UInt64) <<< 63

-- 802.3 Ethernet II
def ethHdrLen            : UInt64 := 14
def ethTypeIpv4          : UInt64 := 0x0800
def ethTypeArp           : UInt64 := 0x0806
def ethMaxFrameLen       : UInt64 := 1518

-- ARP (RFC 826)
def arpPayloadLen        : UInt64 := 28
def arpFrameLen          : UInt64 := 42  -- 14 Eth + 28 ARP
def arpHtypeEth          : UInt64 := 1
def arpHlenEth           : UInt64 := 6
def arpPlenIpv4          : UInt64 := 4
def arpOperReq           : UInt64 := 1
def arpOperReply         : UInt64 := 2

-- IPv4 / TCP / UDP / ICMP
def ipv4MinHdrLen        : UInt64 := 20
def ipv4ProtoIcmp        : UInt64 := 1
def ipv4ProtoTcp         : UInt64 := 6
def ipv4ProtoUdp         : UInt64 := 17
def ipv4DefaultTtl       : UInt64 := 64
def udpHdrLen            : UInt64 := 8
def tcpMinHdrLen         : UInt64 := 20
def icmpHdrLen           : UInt64 := 8
def icmpTypeReply        : UInt64 := 0
def icmpTypeRequest      : UInt64 := 8
def icmpSiloId           : UInt64 := 0x5110
def icmpPingPayLen       : UInt64 := 10  -- "SILO-WIFI7"
def icmpPingFrameLen     : UInt64 := 52  -- 14 Eth + 20 IPv4 + 8 ICMP + 10 payload

-- RFC 1035 DNS (UDP:53) & Active TCP / HTTP/1.0 Client
def dnsPortServer        : UInt64 := 53
def dnsPortClient        : UInt64 := 53051 -- 0xCF3B
def dnsHdrLen            : UInt64 := 12
def dnsTypeA             : UInt64 := 1
def dnsClassIn           : UInt64 := 1
def dnsMaxHostLen        : UInt64 := 253   -- RFC 1035 max ASCII hostname length (ethLen <= 313 <= 512)
def dnsMaxLabelLen       : UInt64 := 63    -- RFC 1035 max single label length
def dnsExampleFrameLen   : UInt64 := 71    -- 14 Eth + 20 IPv4 + 8 UDP + 12 DNS + 13 QNAME + 4 QTYPE/CLASS
def dnsIpifyFrameLen     : UInt64 := 73    -- 14 Eth + 20 IPv4 + 8 UDP + 12 DNS + 15 QNAME + 4 QTYPE/CLASS

def tcpFlagFin           : UInt64 := 0x01
def tcpFlagSyn           : UInt64 := 0x02
def tcpFlagRst           : UInt64 := 0x04
def tcpFlagPsh           : UInt64 := 0x08
def tcpFlagAck           : UInt64 := 0x10
def tcpDefaultWindow     : UInt64 := 4096  -- 0x1000
def tcpSynFrameLen       : UInt64 := 54    -- 14 Eth + 20 IPv4 + 20 TCP
def tcpStateSynSent      : UInt64 := 1
def tcpStateEstablished  : UInt64 := 2
def tcpStateFinWait      : UInt64 := 3
def tcpStateClosed       : UInt64 := 4
def httpGetExampleLen    : UInt64 := 56    -- "GET / HTTP/1.0\r\nHost: example.com\r\nConnection: close\r\n\r\n"
def httpGetIpifyLen      : UInt64 := 58    -- "GET / HTTP/1.0\r\nHost: api.ipify.org\r\nConnection: close\r\n\r\n"

-- RFC 2131 DHCP / BOOTP
def dhcpPortServer       : UInt64 := 67
def dhcpPortClient       : UInt64 := 68
def bootpOpRequest       : UInt64 := 1
def bootpOpReply         : UInt64 := 2
def bootpFixedLen        : UInt64 := 236 -- op..file[128] before 4B magic cookie
def bootpMinTotalLen     : UInt64 := 300 -- RFC 2131 standard 300 B BOOTP/DHCP UDP payload
def dhcpMagicCookie      : UInt64 := 0x63825363
def dhcpFrameLen         : UInt64 := 342 -- 14 Eth + 20 IPv4 + 8 UDP + 300 BOOTP/DHCP (<= 512 B!)
def dhcpMinRxLen         : UInt64 := 285 -- 14 + 20 + 8 + 236 + 4 cookie + 3 min option
def dhcpFlagsBroadcast   : UInt64 := 0x8000

def dhcpMsgDiscover      : UInt64 := 1
def dhcpMsgOffer         : UInt64 := 2
def dhcpMsgRequest       : UInt64 := 3
def dhcpMsgAck           : UInt64 := 5
def dhcpMsgNak           : UInt64 := 6

def dhcpOptPad           : UInt64 := 0
def dhcpOptSubnetMask    : UInt64 := 1
def dhcpOptRouter        : UInt64 := 3
def dhcpOptDns           : UInt64 := 6
def dhcpOptReqIp         : UInt64 := 50
def dhcpOptLeaseTime     : UInt64 := 51
def dhcpOptMsgType       : UInt64 := 53
def dhcpOptServerId      : UInt64 := 54
def dhcpOptParamReqList  : UInt64 := 55
def dhcpOptClientId      : UInt64 := 61
def dhcpOptEnd           : UInt64 := 255

-- Saved-Wi-Fi scan-on-unlock best-RSSI selector staging layout in `rx_buf`
-- `[0..131]`: 4 saved SSID slots x 33 B (`len:u8`, `ssid[32]`)
-- `[132..675]`: up to 16 scanned AP entries x 34 B (`len:u8`, `rssi_i8:u8`, `ssid[32]`)
def savedWifiMaxSlots    : UInt64 := 4
def savedWifiSlotStride  : UInt64 := 33
def scanApMaxCount       : UInt64 := 16
def scanApTableOff       : UInt64 := 132 -- 4 * 33
def scanApEntryStride    : UInt64 := 34

/-! ## 3. Pure RFC 1071 Checksum, MAC/IP Packers & Pure Parsers (for `decide` Proofs) -/

/-- Fold a 32-bit one's-complement sum into a 16-bit RFC 1071 Internet Checksum (`~sum16`). -/
def foldCsum16 (acc : UInt64) : UInt64 :=
  let s1 := (acc &&& (0xFFFF : UInt64)) + (acc >>> (16 : UInt64))
  let s2 := (s1 &&& (0xFFFF : UInt64)) + (s1 >>> (16 : UInt64))
  (s2 ^^^ (0xFFFF : UInt64)) &&& (0xFFFF : UInt64)

/-- RFC 768 UDP checksum finalizer: if folded checksum is `0x0000`, transmit `0xFFFF`. -/
def foldUdpCsum16 (acc : UInt64) : UInt64 :=
  let c := foldCsum16 acc
  if c == 0 then 0xFFFF else c

/-- Add big-endian 16-bit word `(hi << 8) | lo` to one's-complement accumulator. -/
@[inline]
def csumAdd16 (acc hi lo : UInt64) : UInt64 :=
  acc + (((hi &&& (0xFF : UInt64)) <<< (8 : UInt64)) ||| (lo &&& (0xFF : UInt64)))

/-- Add a 32-bit big-endian IPv4 address (two 16-bit halves) to one's-complement accumulator. -/
@[inline]
def csumAddIp32 (acc ip : UInt64) : UInt64 :=
  acc + ((ip >>> (16 : UInt64)) &&& (0xFFFF : UInt64)) + (ip &&& (0xFFFF : UInt64))

/-- Pack a 48-bit MAC `(hi16, lo32)` into `[47:0]` of a `UInt64`. -/
def packMac48 (hi16 lo32 : UInt64) : UInt64 :=
  ((hi16 &&& (0xFFFF : UInt64)) <<< (32 : UInt64)) ||| (lo32 &&& (0xFFFFFFFF : UInt64))

/-- Pack `silo_wifinet_parse_arp` return word: `(kind <<< 60) | senderMac48`. -/
def packArpResult (kind macHi16 macLo32 : UInt64) : UInt64 :=
  ((kind &&& (0xF : UInt64)) <<< (60 : UInt64)) ||| packMac48 macHi16 macLo32

/-- Pack `silo_wifinet_parse_dhcp` return word: `(1 <<< 63) | (msgType <<< 56) | yiaddr`. -/
def packDhcpResult (msgType yiaddr : UInt64) : UInt64 :=
  okBit ||| ((msgType &&& (0x7F : UInt64)) <<< (56 : UInt64)) ||| (yiaddr &&& (0xFFFFFFFF : UInt64))

/-- Pack `silo_wifinet_parse_icmp_reply` return word: `(1 <<< 63) | (ttl <<< 32) | srcIp`. -/
def packIcmpReplyResult (ttl srcIp : UInt64) : UInt64 :=
  okBit ||| ((ttl &&& (0xFF : UInt64)) <<< (32 : UInt64)) ||| (srcIp &&& (0xFFFFFFFF : UInt64))

/-- Pack `silo_wifinet_handle_tcp_rx` return word:
    `(1 <<< 63) | (nextState <<< 56) | (httpStatus <<< 44) | (txEthLen <<< 32) | peerNextSeq`. -/
def packTcpRxResult (nextState httpStatus txEthLen peerNextSeq : UInt64) : UInt64 :=
  okBit |||
  ((nextState &&& (0x7F : UInt64)) <<< (56 : UInt64)) |||
  ((httpStatus &&& (0xFFF : UInt64)) <<< (44 : UInt64)) |||
  ((txEthLen &&& (0xFFF : UInt64)) <<< (32 : UInt64)) |||
  (peerNextSeq &&& (0xFFFFFFFF : UInt64))

/-- Branchless ASCII 3-digit HTTP status parser (no `lean_uint64_mul`, returns `0` if invalid). -/
def parseHttpStatus3Pure (c0 c1 c2 : UInt64) : UInt64 :=
  if c0 >= 0x30 && c0 <= 0x39 && c1 >= 0x30 && c1 <= 0x39 && c2 >= 0x30 && c2 <= 0x39 then
    let d0 := c0 - 0x30
    let d1 := c1 - 0x30
    let d2 := c2 - 0x30
    ((d0 <<< 6) + (d0 <<< 5) + (d0 <<< 2)) + ((d1 <<< 3) + (d1 <<< 1)) + d2
  else 0

/-- Pure RFC 793 TCP SYN header checksum (20-byte header, no options, `flags=0x02`, `win=4096`). -/
def tcpSynCsumPure (srcIp dstIp srcPort dstPort iss : UInt64) : UInt64 :=
  let s0 := csumAddIp32 (csumAddIp32 0 srcIp) dstIp + ipv4ProtoTcp + tcpMinHdrLen
  let s1 := s0 + (srcPort &&& 0xFFFF) + (dstPort &&& 0xFFFF)
  let s2 := s1 + ((iss >>> 16) &&& 0xFFFF) + (iss &&& 0xFFFF)
  let s3 := s2 + 0x5002 + tcpDefaultWindow
  foldCsum16 s3

/-- Pure RFC 793 TCP ACK/FIN|ACK header checksum (20-byte header, `win=4096`). -/
def tcpAckCsumPure (srcIp dstIp srcPort dstPort seq ack flags : UInt64) : UInt64 :=
  let s0 := csumAddIp32 (csumAddIp32 0 srcIp) dstIp + ipv4ProtoTcp + tcpMinHdrLen
  let s1 := s0 + (srcPort &&& 0xFFFF) + (dstPort &&& 0xFFFF)
  let s2 := s1 + ((seq >>> 16) &&& 0xFFFF) + (seq &&& 0xFFFF)
  let s3 := s2 + ((ack >>> 16) &&& 0xFFFF) + (ack &&& 0xFFFF)
  let s4 := s3 + ((0x5000 : UInt64) ||| (flags &&& 0xFF)) + tcpDefaultWindow
  foldCsum16 s4

/-- Pack `silo_wifinet_parse_tcp_seg` return word:
    `(1 <<< 63) | (tcpFlags8 <<< 52) | (payLen12 <<< 40) | (payOff8 <<< 32) | segSeq32`. -/
def packTcpSegResult (tcpFlags payLen payOff segSeq : UInt64) : UInt64 :=
  okBit |||
  ((tcpFlags &&& (0xFF : UInt64)) <<< (52 : UInt64)) |||
  ((payLen &&& (0xFFF : UInt64)) <<< (40 : UInt64)) |||
  ((payOff &&& (0xFF : UInt64)) <<< (32 : UInt64)) |||
  (segSeq &&& (0xFFFFFFFF : UInt64))

/-- Pure IPv4 header checksum over the 10 big-endian 16-bit words of a standard 20-byte IPv4 header
    (with checksum field zeroed). Used both by TX builders and kernel `decide` proofs. -/
def ipv4HdrCsumPure (totalLen idWord flagsFrag ttl proto srcIp dstIp : UInt64) : UInt64 :=
  let s0 : UInt64 := 0x4500
  let s1 := s0 + (totalLen &&& (0xFFFF : UInt64))
  let s2 := s1 + (idWord &&& (0xFFFF : UInt64))
  let s3 := s2 + (flagsFrag &&& (0xFFFF : UInt64))
  let s4 := s3 + (((ttl &&& (0xFF : UInt64)) <<< (8 : UInt64)) ||| (proto &&& (0xFF : UInt64)))
  let s5 := csumAddIp32 s4 srcIp
  let s6 := csumAddIp32 s5 dstIp
  foldCsum16 s6

/-- Pure RFC 1071 checksum for our 18-byte ICMP Echo packet (`type`, `code=0`, `id=0x5110`, `seq`,
    payload `"SILO-WIFI7"` = `5349 4C4F 2D57 4946 4937`). -/
def icmpSiloPingCsumPure (icmpType seq : UInt64) : UInt64 :=
  let s0 := (icmpType &&& (0xFF : UInt64)) <<< (8 : UInt64)
  let s1 := s0 + icmpSiloId + (seq &&& (0xFFFF : UInt64))
  let s2 := s1 + 0x5349 + 0x4C4F + 0x2D57 + 0x4946 + 0x4937
  foldCsum16 s2

/-- Byte offset of saved SSID slot `slot` (`slot * 33`, mul-free) inside `rx_buf[0..131]`. -/
@[inline]
def savedSsidOff (slot : UInt64) : UInt64 :=
  (slot <<< 5) + slot

/-- Byte offset of scanned AP entry `apIdx` (`132 + apIdx * 34`, mul-free) inside `rx_buf[132..675]`. -/
@[inline]
def scanApOff (apIdx : UInt64) : UInt64 :=
  scanApTableOff + (apIdx <<< 5) + (apIdx <<< 1)

/-- Order-preserving unsigned rank for two's-complement `int8_t` RSSI dBm (`-128 -> 0`, `-1 -> 127`, `0 -> 128`). -/
@[inline]
def rssiSignedRank (rssiU8 : UInt64) : UInt64 :=
  (rssiU8 &&& 0xFF) ^^^ 0x80

/-- Pack `silo_wifinet_select_best_saved_ap` result word:
    `(1 <<< 63) | (rssiU8 <<< 16) | (apIdx <<< 8) | savedSlot`. -/
@[inline]
def packBestSavedAp (savedSlot apIdx rssiU8 : UInt64) : UInt64 :=
  okBit |||
  ((rssiU8 &&& 0xFF) <<< 16) |||
  ((apIdx &&& 0xFF) <<< 8) |||
  (savedSlot &&& 0xFF)

/-- Pure 1-step best-RSSI candidate update (strict `>` preserves earlier match on ties). -/
def selectBestCandidate (curBest candSaved candAp candRssiU8 : UInt64) : UInt64 :=
  if (curBest &&& okBit) == 0 then
    packBestSavedAp candSaved candAp candRssiU8
  else
    let curRssi := (curBest >>> 16) &&& 0xFF
    if rssiSignedRank candRssiU8 > rssiSignedRank curRssi then
      packBestSavedAp candSaved candAp candRssiU8
    else
      curBest

/-! ## 4. Staging Buffer Byte Helpers (`g_net_rx_buf` / `g_net_tx_buf`) -/

@[inline]
private def rxByte (off : UInt64) : BaseIO UInt64 := do
  let b ← wnRxRead8 off.toUInt32
  return b.toUInt64 &&& 0xFF

@[inline]
private def txByte (off val : UInt64) : BaseIO Unit :=
  wnTxWrite8 off.toUInt32 (val &&& 0xFF).toUInt32

@[inline]
private def txReadByte (off : UInt64) : BaseIO UInt64 := do
  let b ← wnTxRead8 off.toUInt32
  return b.toUInt64 &&& 0xFF

private def rxReadU16BE (off : UInt64) : BaseIO UInt64 := do
  let b0 ← rxByte off
  let b1 ← rxByte (off + 1)
  return (b0 <<< 8) ||| b1

private def rxReadU32BE (off : UInt64) : BaseIO UInt64 := do
  let hi ← rxReadU16BE off
  let lo ← rxReadU16BE (off + 2)
  return (hi <<< 16) ||| lo

private def txWriteU16BE (off val : UInt64) : BaseIO Unit := do
  txByte off (val >>> 8)
  txByte (off + 1) val

private def txWriteU32BE (off val : UInt64) : BaseIO Unit := do
  txByte off (val >>> 24)
  txByte (off + 1) (val >>> 16)
  txByte (off + 2) (val >>> 8)
  txByte (off + 3) val

private def txWriteMac (off hi16 lo32 : UInt64) : BaseIO Unit := do
  txByte off (hi16 >>> 8)
  txByte (off + 1) hi16
  txByte (off + 2) (lo32 >>> 24)
  txByte (off + 3) (lo32 >>> 16)
  txByte (off + 4) (lo32 >>> 8)
  txByte (off + 5) lo32

private def txWriteBcastMac (off : UInt64) : BaseIO Unit := do
  txByte off 0xFF; txByte (off + 1) 0xFF; txByte (off + 2) 0xFF
  txByte (off + 3) 0xFF; txByte (off + 4) 0xFF; txByte (off + 5) 0xFF

private def txWriteZeroMac (off : UInt64) : BaseIO Unit := do
  txByte off 0; txByte (off + 1) 0; txByte (off + 2) 0
  txByte (off + 3) 0; txByte (off + 4) 0; txByte (off + 5) 0

private def rxReadMacHi16 (off : UInt64) : BaseIO UInt64 :=
  rxReadU16BE off

private def rxReadMacLo32 (off : UInt64) : BaseIO UInt64 :=
  rxReadU32BE (off + 2)

private partial def txZeroRangeLoop (pos stop : UInt64) : BaseIO Unit := do
  if pos >= stop then return ()
  txByte pos 0
  txZeroRangeLoop (pos + 1) stop

/-- Accumulate RFC 1071 16-bit big-endian words over `tx_buf[pos .. stop-1]` (handles odd trailing byte). -/
private partial def csumTxRangeLoop (pos stop acc : UInt64) : BaseIO UInt64 := do
  if pos >= stop then return acc
  let hi ← txReadByte pos
  if pos + 1 < stop then
    let lo ← txReadByte (pos + 1)
    csumTxRangeLoop (pos + 2) stop (csumAdd16 acc hi lo)
  else
    return csumAdd16 acc hi 0

/-- Accumulate RFC 1071 16-bit big-endian words over `rx_buf[pos .. stop-1]` (handles odd trailing byte). -/
private partial def csumRxRangeLoop (pos stop acc : UInt64) : BaseIO UInt64 := do
  if pos >= stop then return acc
  let hi ← rxByte pos
  if pos + 1 < stop then
    let lo ← rxByte (pos + 1)
    csumRxRangeLoop (pos + 2) stop (csumAdd16 acc hi lo)
  else
    return csumAdd16 acc hi 0

/-- Shift `tx_buf[0 .. rem-1]` right by 14 bytes (backwards copy so in-place shift is overlap-safe!). -/
private partial def txShiftRight14Loop (rem : UInt64) : BaseIO Unit := do
  if rem == 0 then return ()
  let idx := rem - 1
  let b ← txReadByte idx
  txByte (idx + ethHdrLen) b
  txShiftRight14Loop idx

/-! ## 5. 802.3 Ethernet II + ARP (`0x0806`) Exports -/

/-- Build a complete 42-byte broadcast 802.3 + ARP Request (`0x0806`, `oper=1`) in `tx_buf[0..41]`.
    `srcMacHi16`/`srcMacLo32`: big-endian MAC (e.g. `00:90:4c:12:d0:01` -> `0x0090`, `0x4c12d001`).
    `srcIp`/`dstIp`: big-endian IPv4 (e.g. `192.168.1.1` -> `0xC0A80101`).
    Returns `42` (total Ethernet frame length). -/
@[export silo_wifinet_build_arp_req]
def buildArpReq (srcMacHi16 srcMacLo32 srcIp dstIp : UInt32) : BaseIO UInt64 := do
  let mhi := srcMacHi16.toUInt64
  let mlo := srcMacLo32.toUInt64
  let sip := srcIp.toUInt64
  let dip := dstIp.toUInt64
  -- 802.3 Ethernet header (14 B)
  txWriteBcastMac 0
  txWriteMac 6 mhi mlo
  txWriteU16BE 12 ethTypeArp
  -- ARP payload (28 B)
  txWriteU16BE 14 arpHtypeEth
  txWriteU16BE 16 ethTypeIpv4
  txByte 18 arpHlenEth
  txByte 19 arpPlenIpv4
  txWriteU16BE 20 arpOperReq
  txWriteMac 22 mhi mlo
  txWriteU32BE 28 sip
  txWriteZeroMac 32
  txWriteU32BE 38 dip
  return arpFrameLen

/-- Build a complete 42-byte unicast 802.3 + ARP Reply (`0x0806`, `oper=2`) in `tx_buf[0..41]`.
    Returns `42`. -/
@[export silo_wifinet_build_arp_reply]
def buildArpReply (srcMacHi16 srcMacLo32 dstMacHi16 dstMacLo32 srcIp dstIp : UInt32) : BaseIO UInt64 := do
  let smhi := srcMacHi16.toUInt64
  let smlo := srcMacLo32.toUInt64
  let dmhi := dstMacHi16.toUInt64
  let dmlo := dstMacLo32.toUInt64
  txWriteMac 0 dmhi dmlo
  txWriteMac 6 smhi smlo
  txWriteU16BE 12 ethTypeArp
  txWriteU16BE 14 arpHtypeEth
  txWriteU16BE 16 ethTypeIpv4
  txByte 18 arpHlenEth
  txByte 19 arpPlenIpv4
  txWriteU16BE 20 arpOperReply
  txWriteMac 22 smhi smlo
  txWriteU32BE 28 srcIp.toUInt64
  txWriteMac 32 dmhi dmlo
  txWriteU32BE 38 dstIp.toUInt64
  return arpFrameLen

/-- Parse an incoming 802.3 + ARP (`0x0806`) frame in `rx_buf[0 .. rxLen-1]`:
    - **ARP Reply (`oper=2`)**: matches `expectedIp == 0 || senderIp == expectedIp`;
      returns `(2 <<< 60) | (senderMacHi16 <<< 32) | senderMacLo32`.
    - **ARP Request (`oper=1`)**: when `expectedIp != 0 && targetIp == expectedIp`, stages a
      42-byte ARP Reply in `tx_buf[0..41]` (with `dstMac=senderMac`, `SPA=expectedIp`, `THA=senderMac`,
      `TPA=senderIp`; caller stamps local 6-byte Wi-Fi MAC into `tx_buf[6..11]` & `tx_buf[22..27]` or
      calls `silo_wifinet_build_arp_reply`) and returns `(1 <<< 60) | (senderMacHi16 <<< 32) | senderMacLo32`.
    - Returns `0` if invalid, wrong EtherType/proto, or IP does not match `expectedIp`. -/
@[export silo_wifinet_parse_arp]
def parseArp (rxLen32 expectedIp32 : UInt32) : BaseIO UInt64 := do
  let rlen := rxLen32.toUInt64
  if rlen < arpFrameLen || rlen > ethMaxFrameLen then return 0
  let etype ← rxReadU16BE 12
  if etype != ethTypeArp then return 0
  let htype ← rxReadU16BE 14
  let ptype ← rxReadU16BE 16
  let hlen  ← rxByte 18
  let plen  ← rxByte 19
  if htype != arpHtypeEth || ptype != ethTypeIpv4 || hlen != arpHlenEth || plen != arpPlenIpv4 then
    return 0
  let oper  ← rxReadU16BE 20
  let smHi  ← rxReadMacHi16 22
  let smLo  ← rxReadMacLo32 22
  let spa   ← rxReadU32BE 28
  let tpa   ← rxReadU32BE 38
  let expIp := expectedIp32.toUInt64
  if oper == arpOperReply then
    if expIp != 0 && spa != expIp then return 0
    return packArpResult arpOperReply smHi smLo
  else if oper == arpOperReq then
    if expIp == 0 || tpa != expIp then return 0
    -- Stage 42-byte ARP Reply template in tx_buf[0..41]
    txWriteMac 0 smHi smLo
    txWriteZeroMac 6
    txWriteU16BE 12 ethTypeArp
    txWriteU16BE 14 arpHtypeEth
    txWriteU16BE 16 ethTypeIpv4
    txByte 18 arpHlenEth
    txByte 19 arpPlenIpv4
    txWriteU16BE 20 arpOperReply
    txWriteZeroMac 22
    txWriteU32BE 28 expIp
    txWriteMac 32 smHi smLo
    txWriteU32BE 38 spa
    return packArpResult arpOperReq smHi smLo
  else
    return 0

/-! ## 6. Pure-Lean RFC 2131 DHCP Client (`UDP 68 -> 67`) Exports -/

/-- Build a complete 342-byte 802.3 + IPv4 + UDP + BOOTP/DHCP frame in `tx_buf[0..341]`
    (fits inside 512 B staging buffer and satisfies RFC 2131 300-byte BOOTP payload minimum):
    - `msgType = 1` (`DHCPDISCOVER`): options `53=1`, `61=<eth+mac>`, `55=1,3,6`, `255`.
    - `msgType = 3` (`DHCPREQUEST`):  options `53=3`, `61=<eth+mac>`, `50=<reqIp>`, `54=<srvIp>`,
      `55=1,3,6`, `255`.
    Computes exact RFC 1071 IPv4 header checksum and RFC 768 UDP checksum (over IPv4 pseudo-header).
    Returns `342`, or `0` on unsupported `msgType`. -/
@[export silo_wifinet_build_dhcp]
def buildDhcp (msgType32 srcMacHi16 srcMacLo32 xid32 reqIp32 srvIp32 : UInt32) : BaseIO UInt64 := do
  let mtype := msgType32.toUInt64
  if mtype != dhcpMsgDiscover && mtype != dhcpMsgRequest then return 0
  let mhi := srcMacHi16.toUInt64
  let mlo := srcMacLo32.toUInt64
  let xid := xid32.toUInt64
  let rip := reqIp32.toUInt64
  let sip := srvIp32.toUInt64
  let ipTotalLen : UInt64 := ipv4MinHdrLen + udpHdrLen + bootpMinTotalLen -- 328
  let udpTotalLen : UInt64 := udpHdrLen + bootpMinTotalLen                -- 308
  -- 1. 802.3 Ethernet II header (0..13)
  txWriteBcastMac 0
  txWriteMac 6 mhi mlo
  txWriteU16BE 12 ethTypeIpv4
  -- 2. IPv4 header (14..33): 0.0.0.0 -> 255.255.255.255
  let ipId := xid &&& 0xFFFF
  let ipCsum := ipv4HdrCsumPure ipTotalLen ipId 0 ipv4DefaultTtl ipv4ProtoUdp 0 0xFFFFFFFF
  txByte 14 0x45
  txByte 15 0x00
  txWriteU16BE 16 ipTotalLen
  txWriteU16BE 18 ipId
  txWriteU16BE 20 0x0000
  txByte 22 ipv4DefaultTtl
  txByte 23 ipv4ProtoUdp
  txWriteU16BE 24 ipCsum
  txWriteU32BE 26 0x00000000
  txWriteU32BE 30 0xFFFFFFFF
  -- 3. UDP header (34..41): 68 -> 67 (checksum filled after BOOTP/options written)
  txWriteU16BE 34 dhcpPortClient
  txWriteU16BE 36 dhcpPortServer
  txWriteU16BE 38 udpTotalLen
  txWriteU16BE 40 0x0000
  -- 4. BOOTP/DHCP payload (42..341 = 300 B)
  txZeroRangeLoop 42 dhcpFrameLen
  txByte 42 bootpOpRequest
  txByte 43 arpHtypeEth
  txByte 44 arpHlenEth
  txByte 45 0
  txWriteU32BE 46 xid
  txWriteU16BE 50 0
  txWriteU16BE 52 dhcpFlagsBroadcast
  txWriteMac 70 mhi mlo -- chaddr[0..5] = 42 + 28 = 70
  -- 5. DHCP Magic Cookie (278..281)
  txWriteU32BE 278 dhcpMagicCookie
  -- 6. DHCP TLV Options (282..)
  -- Opt 53: DHCP Message Type
  txByte 282 dhcpOptMsgType; txByte 283 1; txByte 284 mtype
  -- Opt 61: Client Identifier (htype=1 + 6B MAC)
  txByte 285 dhcpOptClientId; txByte 286 7; txByte 287 arpHtypeEth
  txWriteMac 288 mhi mlo
  let optPos : UInt64 ←
    if mtype == dhcpMsgRequest then do
      -- Opt 50: Requested IP Address
      txByte 294 dhcpOptReqIp; txByte 295 4; txWriteU32BE 296 rip
      -- Opt 54: Server Identifier
      txByte 300 dhcpOptServerId; txByte 301 4; txWriteU32BE 302 sip
      pure (306 : UInt64)
    else
      pure (294 : UInt64)
  -- Opt 55: Parameter Request List (1=Subnet, 3=Router, 6=DNS)
  txByte optPos dhcpOptParamReqList
  txByte (optPos + 1) 3
  txByte (optPos + 2) dhcpOptSubnetMask
  txByte (optPos + 3) dhcpOptRouter
  txByte (optPos + 4) dhcpOptDns
  -- Opt 255: End
  txByte (optPos + 5) dhcpOptEnd
  -- 7. Compute exact RFC 768 UDP checksum (pseudo-header: src=0.0.0.0, dst=255.255.255.255, proto=17, len=308)
  let pseudoAcc := csumAddIp32 (csumAddIp32 0 0x00000000) 0xFFFFFFFF + ipv4ProtoUdp + udpTotalLen
  let udpAcc ← csumTxRangeLoop 34 dhcpFrameLen pseudoAcc
  txWriteU16BE 40 (foldUdpCsum16 udpAcc)
  return dhcpFrameLen

/-- Internal helper: validate Eth/IPv4/UDP/BOOTP reply header in `rx_buf[0 .. rlen-1]`
    and return `bootpOff` (normally `42`) or `0` on invalid header. -/
private def validateDhcpReplyHdr (rlen : UInt64) : BaseIO UInt64 := do
  if rlen < dhcpMinRxLen || rlen > ethMaxFrameLen then return 0
  let etype ← rxReadU16BE 12
  if etype != ethTypeIpv4 then return 0
  let verIhl ← rxByte 14
  if (verIhl >>> 4) != 4 then return 0
  let ihl := verIhl &&& 0xF
  if ihl < 5 then return 0
  let ipHdrLen := ihl <<< 2
  let proto ← rxByte 23
  if proto != ipv4ProtoUdp then return 0
  let udpOff := ethHdrLen + ipHdrLen
  let bootpOff := udpOff + udpHdrLen
  if bootpOff + bootpFixedLen + 4 > rlen then return 0
  let sport ← rxReadU16BE udpOff
  let dport ← rxReadU16BE (udpOff + 2)
  if sport != dhcpPortServer || dport != dhcpPortClient then return 0
  let op ← rxByte bootpOff
  let htype ← rxByte (bootpOff + 1)
  let hlen ← rxByte (bootpOff + 2)
  if op != bootpOpReply || htype != arpHtypeEth || hlen != arpHlenEth then return 0
  let cookie ← rxReadU32BE (bootpOff + bootpFixedLen)
  if cookie != dhcpMagicCookie then return 0
  return bootpOff

/-- Walk DHCP TLV options in `rx_buf[pos .. limit-1]` looking for option `targetOpt` with length `>= minLen`.
    Returns `(1 << 63) | dataOff` if found, or `0` if absent / truncated. -/
private partial def findDhcpOptLoop (pos limit fuel targetOpt minLen : UInt64) : BaseIO UInt64 := do
  if fuel == 0 || pos >= limit then return 0
  let code ← rxByte pos
  if code == dhcpOptPad then
    findDhcpOptLoop (pos + 1) limit (fuel - 1) targetOpt minLen
  else if code == dhcpOptEnd then
    return 0
  else if pos + 2 > limit then
    return 0
  else
    let olen ← rxByte (pos + 1)
    let dataOff := pos + 2
    let nextPos := dataOff + olen
    if nextPos > limit then return 0
    if code == targetOpt && olen >= minLen then
      return okBit ||| dataOff
    findDhcpOptLoop nextPos limit (fuel - 1) targetOpt minLen

/-- Parse an incoming 802.3 + IPv4 + UDP (67->68) + BOOTP/DHCP reply in `rx_buf[0 .. rxLen-1]`.
    Validates `xid == expectedXid`, DHCP magic cookie `0x63825363`, and option 53 (`OFFER=2`, `ACK=5`, etc.).
    Returns `(1 <<< 63) | (dhcpMsgType <<< 56) | yiaddr` (or `0` on mismatch/invalid). -/
@[export silo_wifinet_parse_dhcp]
def parseDhcp (rxLen32 expectedXid32 : UInt32) : BaseIO UInt64 := do
  let rlen := rxLen32.toUInt64
  let bootpOff ← validateDhcpReplyHdr rlen
  if bootpOff == 0 then return 0
  let xid ← rxReadU32BE (bootpOff + 4)
  if xid != expectedXid32.toUInt64 then return 0
  let yiaddr ← rxReadU32BE (bootpOff + 16)
  let optsStart := bootpOff + bootpFixedLen + 4
  let found ← findDhcpOptLoop optsStart rlen 64 dhcpOptMsgType 1
  if (found &&& okBit) == 0 then return 0
  let mtype ← rxByte (found &&& 0xFFFF)
  if mtype == 0 then return 0
  return packDhcpResult mtype yiaddr

/-- Extract a 32-bit big-endian IPv4 option (`optCode`: `1=SubnetMask`, `3=Router`, `6=DNS`, `54=ServerID`,
    `51=LeaseTime`) from a DHCP reply in `rx_buf[0 .. rxLen-1]`.
    Returns `(1 <<< 63) | valueBe32` if found, or `0` if absent/invalid. -/
@[export silo_wifinet_dhcp_opt_ip]
def dhcpOptIp (rxLen32 optCode32 : UInt32) : BaseIO UInt64 := do
  let rlen := rxLen32.toUInt64
  let bootpOff ← validateDhcpReplyHdr rlen
  if bootpOff == 0 then return 0
  let optsStart := bootpOff + bootpFixedLen + 4
  let found ← findDhcpOptLoop optsStart rlen 64 (optCode32.toUInt64 &&& 0xFF) 4
  if (found &&& okBit) == 0 then return 0
  let v ← rxReadU32BE (found &&& 0xFFFF)
  return okBit ||| (v &&& 0xFFFFFFFF)

/-! ## 7. Over-The-Air ICMP Ping & 802.3 IPv4 Framing Exports -/

/-- Build a complete 52-byte 802.3 + IPv4 + ICMP Echo Request (`id=0x5110`, payload `"SILO-WIFI7"`)
    with valid RFC 1071 IPv4 & ICMP checksums in `tx_buf[0..51]`. Returns `52`. -/
@[export silo_wifinet_build_icmp_ping]
def buildIcmpPing (srcMacHi16 srcMacLo32 dstMacHi16 dstMacLo32 srcIp dstIp seq : UInt32) : BaseIO UInt64 := do
  let smhi := srcMacHi16.toUInt64
  let smlo := srcMacLo32.toUInt64
  let dmhi := dstMacHi16.toUInt64
  let dmlo := dstMacLo32.toUInt64
  let sip  := srcIp.toUInt64
  let dip  := dstIp.toUInt64
  let sq   := seq.toUInt64 &&& 0xFFFF
  let ipTotalLen : UInt64 := ipv4MinHdrLen + icmpHdrLen + icmpPingPayLen -- 38
  let ipCsum := ipv4HdrCsumPure ipTotalLen icmpSiloId 0x4000 ipv4DefaultTtl ipv4ProtoIcmp sip dip
  let icmpCsum := icmpSiloPingCsumPure icmpTypeRequest sq
  -- 802.3 Ethernet header (0..13)
  txWriteMac 0 dmhi dmlo
  txWriteMac 6 smhi smlo
  txWriteU16BE 12 ethTypeIpv4
  -- IPv4 header (14..33)
  txByte 14 0x45
  txByte 15 0x00
  txWriteU16BE 16 ipTotalLen
  txWriteU16BE 18 icmpSiloId
  txWriteU16BE 20 0x4000 -- DF
  txByte 22 ipv4DefaultTtl
  txByte 23 ipv4ProtoIcmp
  txWriteU16BE 24 ipCsum
  txWriteU32BE 26 sip
  txWriteU32BE 30 dip
  -- ICMP Echo Request (34..51): type=8, code=0, csum, id=0x5110, seq, "SILO-WIFI7"
  txByte 34 icmpTypeRequest
  txByte 35 0
  txWriteU16BE 36 icmpCsum
  txWriteU16BE 38 icmpSiloId
  txWriteU16BE 40 sq
  txByte 42 0x53; txByte 43 0x49; txByte 44 0x4C; txByte 45 0x4F; txByte 46 0x2D -- "SILO-"
  txByte 47 0x57; txByte 48 0x49; txByte 49 0x46; txByte 50 0x49; txByte 51 0x37 -- "WIFI7"
  return icmpPingFrameLen

/-- Validate an incoming 802.3 + IPv4 + ICMP Echo Reply (`type=0, code=0, id=0x5110, seq==expectedSeq`)
    in `rx_buf[0 .. rxLen-1]`, verifying IPv4 header checksum and ICMP RFC 1071 checksum.
    Returns `(1 <<< 63) | (ttl <<< 32) | srcIp`, or `0` on mismatch/invalid. -/
@[export silo_wifinet_parse_icmp_reply]
def parseIcmpReply (rxLen32 expectedDstIp32 expectedSeq32 : UInt32) : BaseIO UInt64 := do
  let rlen := rxLen32.toUInt64
  if rlen < ethHdrLen + ipv4MinHdrLen + icmpHdrLen || rlen > ethMaxFrameLen then return 0
  let etype ← rxReadU16BE 12
  if etype != ethTypeIpv4 then return 0
  let verIhl ← rxByte 14
  if (verIhl >>> 4) != 4 then return 0
  let ihl := verIhl &&& 0xF
  if ihl < 5 then return 0
  let ipHdrLen := ihl <<< 2
  let ipTotalLen ← rxReadU16BE 16
  if ipTotalLen < ipHdrLen + icmpHdrLen || ethHdrLen + ipTotalLen > rlen then return 0
  let proto ← rxByte 23
  if proto != ipv4ProtoIcmp then return 0
  let ipHdrAcc ← csumRxRangeLoop ethHdrLen (ethHdrLen + ipHdrLen) 0
  if foldCsum16 ipHdrAcc != 0 then return 0
  let ttl ← rxByte 22
  let srcIp ← rxReadU32BE 26
  let dstIp ← rxReadU32BE 30
  let expDst := expectedDstIp32.toUInt64
  if expDst != 0 && dstIp != expDst then return 0
  let icmpOff := ethHdrLen + ipHdrLen
  let icmpEnd := ethHdrLen + ipTotalLen
  let itype ← rxByte icmpOff
  let icode ← rxByte (icmpOff + 1)
  if itype != icmpTypeReply || icode != 0 then return 0
  let iid ← rxReadU16BE (icmpOff + 4)
  let iseq ← rxReadU16BE (icmpOff + 6)
  if iid != icmpSiloId || iseq != (expectedSeq32.toUInt64 &&& 0xFFFF) then return 0
  let icmpAcc ← csumRxRangeLoop icmpOff icmpEnd 0
  if foldCsum16 icmpAcc != 0 then return 0
  return packIcmpReplyResult ttl srcIp

/-- In-place wrap an IPv4 packet in `tx_buf[0 .. ipLen-1]` (e.g. built by `SiloNet` DNS/TCP/HTTP)
    with a 14-byte 802.3 Ethernet II (`0x0800`) header at `tx_buf[0..13]`, shifting the IPv4 bytes
    safely to `tx_buf[14 .. 14+ipLen-1]`. Returns `14 + ipLen`, or `0` if `ipLen < 20` or `> 1504`. -/
@[export silo_wifinet_eth_wrap_ipv4]
def ethWrapIpv4 (dstMacHi16 dstMacLo32 srcMacHi16 srcMacLo32 ipLen32 : UInt32) : BaseIO UInt64 := do
  let ipLen := ipLen32.toUInt64
  if ipLen < ipv4MinHdrLen || ethHdrLen + ipLen > ethMaxFrameLen then return 0
  txShiftRight14Loop ipLen
  txWriteMac 0 dstMacHi16.toUInt64 dstMacLo32.toUInt64
  txWriteMac 6 srcMacHi16.toUInt64 srcMacLo32.toUInt64
  txWriteU16BE 12 ethTypeIpv4
  return ethHdrLen + ipLen

/-! ## 8. Untethered Wi-Fi 7 RFC 1035 DNS (`UDP:53`) & Active TCP / HTTP/1.0 Client Exports -/

/-- Write RFC 1035 QNAME at `tx_buf[off..]`:
    - `hostTag = 0` -> `\x07example\x03com\x00` (13 B)
    - `hostTag = 1` -> `\x03api\x05ipify\x03org\x00` (15 B)
    Returns QNAME byte length (`13` or `15`), or `0` on unknown `hostTag`. -/
private def txWriteDnsQname (off hostTag : UInt64) : BaseIO UInt64 := do
  if hostTag == 0 then
    txByte off 7
    txByte (off + 1) 0x65; txByte (off + 2) 0x78; txByte (off + 3) 0x61; txByte (off + 4) 0x6D
    txByte (off + 5) 0x70; txByte (off + 6) 0x6C; txByte (off + 7) 0x65 -- "example"
    txByte (off + 8) 3
    txByte (off + 9) 0x63; txByte (off + 10) 0x6F; txByte (off + 11) 0x6D -- "com"
    txByte (off + 12) 0
    return 13
  else if hostTag == 1 then
    txByte off 3
    txByte (off + 1) 0x61; txByte (off + 2) 0x70; txByte (off + 3) 0x69 -- "api"
    txByte (off + 4) 5
    txByte (off + 5) 0x69; txByte (off + 6) 0x70; txByte (off + 7) 0x69
    txByte (off + 8) 0x66; txByte (off + 9) 0x79 -- "ipify"
    txByte (off + 10) 3
    txByte (off + 11) 0x6F; txByte (off + 12) 0x72; txByte (off + 13) 0x67 -- "org"
    txByte (off + 14) 0
    return 15
  else
    return 0

/-- Build a complete 802.3 + IPv4 + UDP (`53051 -> 53`) + RFC 1035 DNS A query in `tx_buf`:
    - `hostTag = 0` -> `"example.com"` (`71 B`), `hostTag = 1` -> `"api.ipify.org"` (`73 B`).
    Computes exact RFC 1071 IPv4 header checksum and RFC 768 UDP checksum.
    Returns total Ethernet frame length (`71` / `73`), or `0` on invalid `hostTag`. -/
@[export silo_wifinet_build_dns_query]
def buildDnsQuery (srcMacHi16 srcMacLo32 dstMacHi16 dstMacLo32 srcIp dnsIp txId hostTag : UInt32) : BaseIO UInt64 := do
  let htag := hostTag.toUInt64
  if htag > 1 then return 0
  let qnameLen : UInt64 := if htag == 0 then 13 else 15
  let dnsLen   : UInt64 := dnsHdrLen + qnameLen + 4
  let udpLen   : UInt64 := udpHdrLen + dnsLen
  let ipLen    : UInt64 := ipv4MinHdrLen + udpLen
  let ethLen   : UInt64 := ethHdrLen + ipLen
  let sip := srcIp.toUInt64
  let dip := dnsIp.toUInt64
  let tid := txId.toUInt64 &&& 0xFFFF
  -- 1. 802.3 Ethernet II header (0..13)
  txWriteMac 0 dstMacHi16.toUInt64 dstMacLo32.toUInt64
  txWriteMac 6 srcMacHi16.toUInt64 srcMacLo32.toUInt64
  txWriteU16BE 12 ethTypeIpv4
  -- 2. IPv4 header (14..33)
  let ipCsum := ipv4HdrCsumPure ipLen tid 0x4000 ipv4DefaultTtl ipv4ProtoUdp sip dip
  txByte 14 0x45; txByte 15 0x00
  txWriteU16BE 16 ipLen; txWriteU16BE 18 tid; txWriteU16BE 20 0x4000
  txByte 22 ipv4DefaultTtl; txByte 23 ipv4ProtoUdp
  txWriteU16BE 24 ipCsum
  txWriteU32BE 26 sip; txWriteU32BE 30 dip
  -- 3. UDP header (34..41)
  txWriteU16BE 34 dnsPortClient; txWriteU16BE 36 dnsPortServer
  txWriteU16BE 38 udpLen; txWriteU16BE 40 0x0000
  -- 4. RFC 1035 DNS Header (42..53): RD=1 (`0x0100`), QDCOUNT=1
  txWriteU16BE 42 tid; txWriteU16BE 44 0x0100
  txWriteU16BE 46 1; txWriteU16BE 48 0; txWriteU16BE 50 0; txWriteU16BE 52 0
  -- 5. Question: QNAME + QTYPE=A(1) + QCLASS=IN(1)
  let _ ← txWriteDnsQname 54 htag
  txWriteU16BE (54 + qnameLen) dnsTypeA
  txWriteU16BE (54 + qnameLen + 2) dnsClassIn
  -- 6. RFC 768 UDP checksum over pseudo-header + UDP header/payload
  let pseudo := csumAddIp32 (csumAddIp32 0 sip) dip + ipv4ProtoUdp + udpLen
  let acc ← csumTxRangeLoop 34 ethLen pseudo
  txWriteU16BE 40 (foldUdpCsum16 acc)
  return ethLen

/-- Allowed RFC 1035 / SRV hostname label character (`A-Z`, `a-z`, `0-9`, `-`, `_`). -/
def isDnsLabelChar (c : UInt64) : Bool :=
  (c >= 0x30 && c <= 0x39) || -- '0'..'9'
  (c >= 0x41 && c <= 0x5A) || -- 'A'..'Z'
  (c >= 0x61 && c <= 0x7A) || -- 'a'..'z'
  c == 0x2D || c == 0x5F      -- '-' or '_'

/-- Pure 1-step validator state for ASCII hostnames:
    returns next `curLabelLen` (`1..63` on label char, `0` right after `.`), or `0xFF` on error. -/
def dnsHostStep (curLabelLen c : UInt64) : UInt64 :=
  if c == 0x2E then -- '.'
    if curLabelLen == 0 || curLabelLen > dnsMaxLabelLen then 0xFF else 0
  else if isDnsLabelChar c then
    let nxt := curLabelLen + 1
    if nxt > dnsMaxLabelLen then 0xFF else nxt
  else
    0xFF

private partial def validateDnsHostLoop (idx hostLen curLabelLen : UInt64) : BaseIO Bool := do
  if idx >= hostLen then
    return curLabelLen >= 1 && curLabelLen <= dnsMaxLabelLen
  let c ← rxByte idx
  let nxt := dnsHostStep curLabelLen c
  if nxt == 0xFF then return false
  validateDnsHostLoop (idx + 1) hostLen nxt

private partial def txWriteDnsQnameFromRxLoop
    (dstBase idx hostLen lenPos curLen : UInt64) : BaseIO Unit := do
  if idx >= hostLen then
    txByte lenPos curLen
    txByte (dstBase + hostLen + 1) 0
    return ()
  let c ← rxByte idx
  if c == 0x2E then
    txByte lenPos curLen
    txWriteDnsQnameFromRxLoop dstBase (idx + 1) hostLen (dstBase + idx + 1) 0
  else
    txByte (dstBase + idx + 1) c
    txWriteDnsQnameFromRxLoop dstBase (idx + 1) hostLen lenPos (curLen + 1)

/-- Build a complete 802.3 + IPv4 + UDP (`53051 -> 53`) + RFC 1035 DNS A query in `tx_buf`
    from an arbitrary ASCII hostname placed in `rx_buf[0 .. hostLen-1]`:
    - Validates `1 <= hostLen <= 253`, labels `1..63 B`, chars `[A-Za-z0-9._-]`, no leading/trailing `.` or `..`.
    - Writes QNAME at `tx_buf[54 .. 54 + hostLen + 1]` (`qnameLen = hostLen + 2`).
    - Computes exact RFC 1071 IPv4 header checksum and RFC 768 UDP checksum.
    - Returns total Ethernet frame length (`60 + hostLen`, `<= 313 <= 512`), or `0` on invalid hostname.
    - For LTE `rmnet` (raw IPv4 without Ethernet header), transmit `tx_buf[14 .. ethLen-1]`. -/
@[export silo_wifinet_build_dns_query_rx]
def buildDnsQueryRx (srcMacHi16 srcMacLo32 dstMacHi16 dstMacLo32 srcIp dnsIp txId hostLen : UInt32) : BaseIO UInt64 := do
  let hlen := hostLen.toUInt64
  if hlen == 0 || hlen > dnsMaxHostLen then return 0
  let ok ← validateDnsHostLoop 0 hlen 0
  if !ok then return 0
  let qnameLen : UInt64 := hlen + 2
  let dnsLen   : UInt64 := dnsHdrLen + qnameLen + 4
  let udpLen   : UInt64 := udpHdrLen + dnsLen
  let ipLen    : UInt64 := ipv4MinHdrLen + udpLen
  let ethLen   : UInt64 := ethHdrLen + ipLen
  let sip := srcIp.toUInt64
  let dip := dnsIp.toUInt64
  let tid := txId.toUInt64 &&& 0xFFFF
  -- 1. 802.3 Ethernet II header (0..13)
  txWriteMac 0 dstMacHi16.toUInt64 dstMacLo32.toUInt64
  txWriteMac 6 srcMacHi16.toUInt64 srcMacLo32.toUInt64
  txWriteU16BE 12 ethTypeIpv4
  -- 2. IPv4 header (14..33)
  let ipCsum := ipv4HdrCsumPure ipLen tid 0x4000 ipv4DefaultTtl ipv4ProtoUdp sip dip
  txByte 14 0x45; txByte 15 0x00
  txWriteU16BE 16 ipLen; txWriteU16BE 18 tid; txWriteU16BE 20 0x4000
  txByte 22 ipv4DefaultTtl; txByte 23 ipv4ProtoUdp
  txWriteU16BE 24 ipCsum
  txWriteU32BE 26 sip; txWriteU32BE 30 dip
  -- 3. UDP header (34..41)
  txWriteU16BE 34 dnsPortClient; txWriteU16BE 36 dnsPortServer
  txWriteU16BE 38 udpLen; txWriteU16BE 40 0x0000
  -- 4. RFC 1035 DNS Header (42..53): RD=1 (`0x0100`), QDCOUNT=1
  txWriteU16BE 42 tid; txWriteU16BE 44 0x0100
  txWriteU16BE 46 1; txWriteU16BE 48 0; txWriteU16BE 50 0; txWriteU16BE 52 0
  -- 5. Question: dynamic QNAME + QTYPE=A(1) + QCLASS=IN(1)
  txWriteDnsQnameFromRxLoop 54 0 hlen 54 0
  txWriteU16BE (54 + qnameLen) dnsTypeA
  txWriteU16BE (54 + qnameLen + 2) dnsClassIn
  -- 6. RFC 768 UDP checksum over pseudo-header + UDP header/payload
  let pseudo := csumAddIp32 (csumAddIp32 0 sip) dip + ipv4ProtoUdp + udpLen
  let acc ← csumTxRangeLoop 34 ethLen pseudo
  txWriteU16BE 40 (foldUdpCsum16 acc)
  return ethLen

/-- Skip a DNS domain name starting at `rx_buf[pos]` (supports RFC 1035 label chains AND `0xC0xx` pointers).
    Returns next byte offset (`> pos` and `<= limit`), or `0` on malformed/truncated name. -/
private partial def skipDnsNameLoop (pos limit fuel : UInt64) : BaseIO UInt64 := do
  if fuel == 0 || pos >= limit then return 0
  let b ← rxByte pos
  if b == 0 then
    return pos + 1
  else if (b &&& 0xC0) == 0xC0 then
    if pos + 2 > limit then return 0
    return pos + 2
  else if (b &&& 0xC0) != 0 then
    return 0
  else
    let nxt := pos + 1 + b
    if nxt > limit then return 0
    skipDnsNameLoop nxt limit (fuel - 1)

private partial def skipDnsQuestionsLoop (pos limit rem : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return pos
  let p1 ← skipDnsNameLoop pos limit 32
  if p1 == 0 || p1 + 4 > limit then return 0
  skipDnsQuestionsLoop (p1 + 4) limit (rem - 1)

private partial def findDnsARecordLoop (pos limit rem : UInt64) : BaseIO UInt64 := do
  if rem == 0 || pos >= limit then return 0
  let p1 ← skipDnsNameLoop pos limit 32
  if p1 == 0 || p1 + 10 > limit then return 0
  let rtype  ← rxReadU16BE p1
  let rclass ← rxReadU16BE (p1 + 2)
  let rdlen  ← rxReadU16BE (p1 + 8)
  let rdata  := p1 + 10
  if rdata + rdlen > limit then return 0
  if rtype == dnsTypeA && rclass == dnsClassIn && rdlen == 4 then
    let ip ← rxReadU32BE rdata
    return okBit ||| (ip &&& 0xFFFFFFFF)
  findDnsARecordLoop (rdata + rdlen) limit (rem - 1)

/-- Parse an incoming 802.3 + IPv4 + UDP (`sport=53`) + RFC 1035 DNS reply in `rx_buf[0 .. ethLen-1]`.
    Validates IPv4 header checksum, `sport==53`, `txId==expectedTxId`, `QR==1`, `RCODE==0`, skips
    questions & any non-A records (e.g. `CNAME`), and returns `(1 <<< 63) | resolvedIpv4BE` (or `0`). -/
@[export silo_wifinet_parse_dns_reply]
def parseDnsReply (ethLen32 expectedTxId32 : UInt32) : BaseIO UInt64 := do
  let rlen := ethLen32.toUInt64
  if rlen < ethHdrLen + ipv4MinHdrLen + udpHdrLen + dnsHdrLen || rlen > ethMaxFrameLen then return 0
  let etype ← rxReadU16BE 12
  if etype != ethTypeIpv4 then return 0
  let verIhl ← rxByte 14
  if (verIhl >>> 4) != 4 then return 0
  let ihl := verIhl &&& 0xF
  if ihl < 5 then return 0
  let ipHdrLen := ihl <<< 2
  let ipTotalLen ← rxReadU16BE 16
  if ipTotalLen < ipHdrLen + udpHdrLen + dnsHdrLen || ethHdrLen + ipTotalLen > rlen then return 0
  let proto ← rxByte 23
  if proto != ipv4ProtoUdp then return 0
  let ipAcc ← csumRxRangeLoop ethHdrLen (ethHdrLen + ipHdrLen) 0
  if foldCsum16 ipAcc != 0 then return 0
  let udpOff := ethHdrLen + ipHdrLen
  let sport ← rxReadU16BE udpOff
  let udpLen ← rxReadU16BE (udpOff + 4)
  if sport != dnsPortServer || udpLen < udpHdrLen + dnsHdrLen then return 0
  let dnsOff := udpOff + udpHdrLen
  let dnsEnd := udpOff + udpLen
  if dnsEnd > ethHdrLen + ipTotalLen then return 0
  let tid ← rxReadU16BE dnsOff
  let flags ← rxReadU16BE (dnsOff + 2)
  if tid != (expectedTxId32.toUInt64 &&& 0xFFFF) then return 0
  if (flags &&& 0x8000) == 0 || (flags &&& 0x000F) != 0 then return 0 -- require QR=1 & RCODE=0
  let qdCount ← rxReadU16BE (dnsOff + 4)
  let anCount ← rxReadU16BE (dnsOff + 6)
  if qdCount > 8 || anCount == 0 then return 0
  let anStart ← skipDnsQuestionsLoop (dnsOff + dnsHdrLen) dnsEnd qdCount
  if anStart == 0 then return 0
  let maxScan := if anCount > 16 then (16 : UInt64) else anCount
  findDnsARecordLoop anStart dnsEnd maxScan

/-- Write complete 802.3 + IPv4 + 20-byte TCP frame into `tx_buf[0 .. 54+payLen-1]`.
    Caller writes any TCP payload bytes into `tx_buf[54 .. 54+payLen-1]` BEFORE calling this helper! -/
private def buildEthIpv4TcpFrame
    (srcMacHi srcMacLo dstMacHi dstMacLo srcIp dstIp srcPort dstPort seqNum ackNum tcpFlags payLen : UInt64)
    : BaseIO UInt64 := do
  let tcpLen : UInt64 := tcpMinHdrLen + payLen
  let ipLen  : UInt64 := ipv4MinHdrLen + tcpLen
  let ethLen : UInt64 := ethHdrLen + ipLen
  let ipId   : UInt64 := (seqNum ^^^ ackNum) &&& 0xFFFF
  let ipCsum := ipv4HdrCsumPure ipLen ipId 0x4000 ipv4DefaultTtl ipv4ProtoTcp srcIp dstIp
  -- 1. 802.3 Ethernet II header (0..13)
  txWriteMac 0 dstMacHi dstMacLo
  txWriteMac 6 srcMacHi srcMacLo
  txWriteU16BE 12 ethTypeIpv4
  -- 2. IPv4 header (14..33)
  txByte 14 0x45; txByte 15 0x00
  txWriteU16BE 16 ipLen; txWriteU16BE 18 ipId; txWriteU16BE 20 0x4000
  txByte 22 ipv4DefaultTtl; txByte 23 ipv4ProtoTcp
  txWriteU16BE 24 ipCsum
  txWriteU32BE 26 srcIp; txWriteU32BE 30 dstIp
  -- 3. 20-byte TCP header (34..53), checksum filled over pseudo-header + header + payload
  txWriteU16BE 34 srcPort; txWriteU16BE 36 dstPort
  txWriteU32BE 38 seqNum;  txWriteU32BE 42 ackNum
  txByte 46 0x50; txByte 47 (tcpFlags &&& 0xFF)
  txWriteU16BE 48 tcpDefaultWindow
  txWriteU16BE 50 0x0000; txWriteU16BE 52 0x0000
  let pseudo := csumAddIp32 (csumAddIp32 0 srcIp) dstIp + ipv4ProtoTcp + tcpLen
  let acc ← csumTxRangeLoop 34 ethLen pseudo
  txWriteU16BE 50 (foldCsum16 acc)
  return ethLen

/-- Write `"GET / HTTP/1.0\r\nHost: <host>\r\nConnection: close\r\n\r\n"` at `tx_buf[54..]`.
    Returns payload length (`56` for `example.com`, `58` for `api.ipify.org`). -/
private def txWriteHttpGet (hostTag : UInt64) : BaseIO UInt64 := do
  -- "GET / HTTP/1.0\r\nHost: " (22 B at 54..75)
  txByte 54 0x47; txByte 55 0x45; txByte 56 0x54; txByte 57 0x20
  txByte 58 0x2F; txByte 59 0x20; txByte 60 0x48; txByte 61 0x54
  txByte 62 0x54; txByte 63 0x50; txByte 64 0x2F; txByte 65 0x31
  txByte 66 0x2E; txByte 67 0x30; txByte 68 0x0D; txByte 69 0x0A
  txByte 70 0x48; txByte 71 0x6F; txByte 72 0x73; txByte 73 0x74
  txByte 74 0x3A; txByte 75 0x20
  let p : UInt64 ←
    if hostTag == 1 then do
      -- "api.ipify.org" (13 B at 76..88)
      txByte 76 0x61; txByte 77 0x70; txByte 78 0x69; txByte 79 0x2E
      txByte 80 0x69; txByte 81 0x70; txByte 82 0x69; txByte 83 0x66; txByte 84 0x79; txByte 85 0x2E
      txByte 86 0x6F; txByte 87 0x72; txByte 88 0x67
      pure (89 : UInt64)
    else do
      -- "example.com" (11 B at 76..86)
      txByte 76 0x65; txByte 77 0x78; txByte 78 0x61; txByte 79 0x6D; txByte 80 0x70
      txByte 81 0x6C; txByte 82 0x65; txByte 83 0x2E; txByte 84 0x63; txByte 85 0x6F; txByte 86 0x6D
      pure (87 : UInt64)
  -- "\r\nConnection: close\r\n\r\n" (23 B)
  txByte p 0x0D; txByte (p + 1) 0x0A
  txByte (p + 2) 0x43; txByte (p + 3) 0x6F; txByte (p + 4) 0x6E; txByte (p + 5) 0x6E
  txByte (p + 6) 0x65; txByte (p + 7) 0x63; txByte (p + 8) 0x74; txByte (p + 9) 0x69
  txByte (p + 10) 0x6F; txByte (p + 11) 0x6E; txByte (p + 12) 0x3A; txByte (p + 13) 0x20
  txByte (p + 14) 0x63; txByte (p + 15) 0x6C; txByte (p + 16) 0x6F; txByte (p + 17) 0x73; txByte (p + 18) 0x65
  txByte (p + 19) 0x0D; txByte (p + 20) 0x0A; txByte (p + 21) 0x0D; txByte (p + 22) 0x0A
  return (p + 23) - 54

/-- Build a complete 54-byte 802.3 + IPv4 + TCP `SYN` frame in `tx_buf[0..53]`. Returns `54`. -/
@[export silo_wifinet_build_tcp_syn]
def buildTcpSyn
    (srcMacHi16 srcMacLo32 dstMacHi16 dstMacLo32 srcIp dstIp srcPort dstPort iss : UInt32) : BaseIO UInt64 :=
  buildEthIpv4TcpFrame
    srcMacHi16.toUInt64 srcMacLo32.toUInt64 dstMacHi16.toUInt64 dstMacLo32.toUInt64
    srcIp.toUInt64 dstIp.toUInt64
    (srcPort.toUInt64 &&& 0xFFFF) (dstPort.toUInt64 &&& 0xFFFF)
    iss.toUInt64 0 tcpFlagSyn 0

/-- Pure-Lean active TCP + HTTP/1.0 state machine over 802.3 Ethernet in `rx_buf[0 .. ethLen-1]`:
    - `state = 1` (`SYN_SENT`): validates `SYN|ACK` (`ack == expectedAck`) -> writes 802.3 + IPv4 + TCP
      `PSH|ACK` HTTP/1.0 `GET /` (`hostTag=0 -> example.com`, `1 -> api.ipify.org`) into `tx_buf` -> `nextState = 2`.
    - `state = 2` (`ESTABLISHED`): parses `"HTTP/1.x NNN"` status code (e.g. `200`) -> writes 54-byte
      `FIN|ACK` into `tx_buf` -> `nextState = 3`; ignores pure zero-length ACKs cleanly (`txEthLen = 0`).
    - `state = 3` (`FIN_WAIT`): ACKs peer `FIN` if present -> `nextState = 4` (`CLOSED`).
    Returns `(1 <<< 63) | (nextState <<< 56) | (httpStatus <<< 44) | (txEthLen <<< 32) | peerNextSeq` (or `0`). -/
@[export silo_wifinet_handle_tcp_rx]
def handleTcpRx
    (ethLen32 srcMacHi16 srcMacLo32 dstMacHi16 dstMacLo32 srcIp32 dstIp32
     localPort32 expectedAck32 state32 hostTag32 : UInt32) : BaseIO UInt64 := do
  let rlen := ethLen32.toUInt64
  if rlen < tcpSynFrameLen || rlen > ethMaxFrameLen then return 0
  let etype ← rxReadU16BE 12
  if etype != ethTypeIpv4 then return 0
  let verIhl ← rxByte 14
  if (verIhl >>> 4) != 4 then return 0
  let ihl := verIhl &&& 0xF
  if ihl < 5 then return 0
  let ipHdrLen := ihl <<< 2
  let ipTotalLen ← rxReadU16BE 16
  if ipTotalLen < ipHdrLen + tcpMinHdrLen then return 0
  let proto ← rxByte 23
  if proto != ipv4ProtoTcp then return 0
  let ipAcc ← csumRxRangeLoop ethHdrLen (ethHdrLen + ipHdrLen) 0
  if foldCsum16 ipAcc != 0 then return 0
  let rxSrcIp ← rxReadU32BE 26
  let rxDstIp ← rxReadU32BE 30
  let localIp := srcIp32.toUInt64
  let peerIp  := dstIp32.toUInt64
  if localIp != 0 && rxDstIp != localIp then return 0
  if peerIp != 0 && rxSrcIp != peerIp then return 0
  let tcpOff := ethHdrLen + ipHdrLen
  let tcpLen := ipTotalLen - ipHdrLen
  if tcpOff + tcpMinHdrLen > rlen then return 0
  let rxSport ← rxReadU16BE tcpOff
  let rxDport ← rxReadU16BE (tcpOff + 2)
  let lport := localPort32.toUInt64 &&& 0xFFFF
  if rxDport != lport then return 0
  let dataOffByte ← rxByte (tcpOff + 12)
  let tcpHdrLen := (dataOffByte >>> 4) <<< 2
  if tcpHdrLen < tcpMinHdrLen || tcpHdrLen > tcpLen || tcpOff + tcpHdrLen > rlen then return 0
  let isComplete := ethHdrLen + ipTotalLen <= rlen
  if isComplete then
    let tcpPseudo := csumAddIp32 (csumAddIp32 0 rxSrcIp) rxDstIp + ipv4ProtoTcp + tcpLen
    let tcpAcc ← csumRxRangeLoop tcpOff (ethHdrLen + ipTotalLen) tcpPseudo
    if foldCsum16 tcpAcc != 0 then return 0
  let peerSeq ← rxReadU32BE (tcpOff + 4)
  let peerAck ← rxReadU32BE (tcpOff + 8)
  let flags   ← rxByte (tcpOff + 13)
  let payOff  := tcpOff + tcpHdrLen
  let payLen  := tcpLen - tcpHdrLen
  let st      := state32.toUInt64
  let expAck  := expectedAck32.toUInt64
  let smhi := srcMacHi16.toUInt64; let smlo := srcMacLo32.toUInt64
  let dmhi := dstMacHi16.toUInt64; let dmlo := dstMacLo32.toUInt64
  if (flags &&& tcpFlagRst) != 0 then
    return packTcpRxResult tcpStateClosed 0 0 peerSeq
  if st == tcpStateSynSent then
    if !isComplete then return 0
    if (flags &&& (tcpFlagSyn ||| tcpFlagAck)) != (tcpFlagSyn ||| tcpFlagAck) then return 0
    if peerAck != expAck then return 0
    let peerNext := (peerSeq + 1) &&& 0xFFFFFFFF
    let httpLen ← txWriteHttpGet hostTag32.toUInt64
    let txLen ← buildEthIpv4TcpFrame smhi smlo dmhi dmlo rxDstIp rxSrcIp lport rxSport
                  expAck peerNext (tcpFlagPsh ||| tcpFlagAck) httpLen
    return packTcpRxResult tcpStateEstablished 0 txLen peerNext
  else if st == tcpStateEstablished then
    let finInc : UInt64 := if (flags &&& tcpFlagFin) != 0 then 1 else 0
    let peerNext := (peerSeq + payLen + finInc) &&& 0xFFFFFFFF
    let availPay := if rlen > payOff then rlen - payOff else 0
    if payLen == 0 && finInc == 0 then
      return packTcpRxResult tcpStateEstablished 0 0 peerNext
    let httpStatus : UInt64 ←
      if availPay >= 12 then do
        let h0 ← rxByte payOff; let h1 ← rxByte (payOff + 1)
        let h2 ← rxByte (payOff + 2); let h3 ← rxByte (payOff + 3); let h4 ← rxByte (payOff + 4)
        if h0 == 0x48 && h1 == 0x54 && h2 == 0x54 && h3 == 0x50 && h4 == 0x2F then do
          let d0 ← rxByte (payOff + 9); let d1 ← rxByte (payOff + 10); let d2 ← rxByte (payOff + 11)
          pure (parseHttpStatus3Pure d0 d1 d2)
        else pure 0
      else pure 0
    if httpStatus != 0 then
      let txLen ← buildEthIpv4TcpFrame smhi smlo dmhi dmlo rxDstIp rxSrcIp lport rxSport
                    peerAck peerNext (tcpFlagFin ||| tcpFlagAck) 0
      return packTcpRxResult tcpStateFinWait httpStatus txLen peerNext
    else if !isComplete then
      return 0
    else if finInc != 0 then
      let txLen ← buildEthIpv4TcpFrame smhi smlo dmhi dmlo rxDstIp rxSrcIp lport rxSport
                    peerAck peerNext (tcpFlagFin ||| tcpFlagAck) 0
      return packTcpRxResult tcpStateClosed 0 txLen peerNext
    else
      let txLen ← buildEthIpv4TcpFrame smhi smlo dmhi dmlo rxDstIp rxSrcIp lport rxSport
                    peerAck peerNext tcpFlagAck 0
      return packTcpRxResult tcpStateEstablished 0 txLen peerNext
  else if st == tcpStateFinWait then
    if !isComplete then return 0
    let finInc : UInt64 := if (flags &&& tcpFlagFin) != 0 then 1 else 0
    let peerNext := (peerSeq + payLen + finInc) &&& 0xFFFFFFFF
    if finInc != 0 then
      let txLen ← buildEthIpv4TcpFrame smhi smlo dmhi dmlo rxDstIp rxSrcIp lport rxSport
                    peerAck peerNext tcpFlagAck 0
      return packTcpRxResult tcpStateClosed 0 txLen peerNext
    return packTcpRxResult tcpStateClosed 0 0 peerNext
  else
    return 0

/-- Build a complete `54 B` 802.3 + IPv4 + TCP `ACK` (`isFin=0`, flags=`0x10`) or `FIN|ACK`
    (`isFin!=0`, flags=`0x11`) in `tx_buf[0..53]` with exact RFC 1071 IPv4 + RFC 793 TCP checksums.
    Returns `54`. -/
@[export silo_wifinet_build_tcp_ack]
def buildTcpAck
    (isFin32 srcMacHi16 srcMacLo32 dstMacHi16 dstMacLo32
     srcIp dstIp srcPort dstPort seq ack : UInt32) : BaseIO UInt64 :=
  let fl : UInt64 := if isFin32 != 0 then (tcpFlagFin ||| tcpFlagAck) else tcpFlagAck
  buildEthIpv4TcpFrame
    srcMacHi16.toUInt64 srcMacLo32.toUInt64 dstMacHi16.toUInt64 dstMacLo32.toUInt64
    srcIp.toUInt64 dstIp.toUInt64
    (srcPort.toUInt64 &&& 0xFFFF) (dstPort.toUInt64 &&& 0xFFFF)
    seq.toUInt64 ack.toUInt64 fl 0

/-- Validate an incoming 802.3 + IPv4 + TCP segment for multi-segment HTTP/JSON streaming
    (supports full 1500 B MSS Ethernet frames even when `rx_buf` holds only the first 64..512 B header!).
    Verifies EthType `0x0800`, IPv4 header checksum `== 0`, `proto=6`, optional `srcIp`/`sport`/`dport` filters,
    and full RFC 793 TCP checksum when the complete frame fits within `<= 512 B`.
    Returns `(1 <<< 63) | (tcpFlags8 <<< 52) | (payLen12 <<< 40) | (payOff8 <<< 32) | segSeq32` (or `0`). -/
@[export silo_wifinet_parse_tcp_seg]
def parseTcpSeg (ethLen32 expectedSrcIp32 expectedSrcPort32 expectedDstPort32 : UInt32) : BaseIO UInt64 := do
  let rlen := ethLen32.toUInt64
  if rlen < tcpSynFrameLen || rlen > ethMaxFrameLen then return 0
  let etype ← rxReadU16BE 12
  if etype != ethTypeIpv4 then return 0
  let verIhl ← rxByte 14
  if (verIhl >>> 4) != 4 then return 0
  let ihl := verIhl &&& 0xF
  if ihl < 5 then return 0
  let ipHdrLen := ihl <<< 2
  let ipTotalLen ← rxReadU16BE 16
  if ipTotalLen < ipHdrLen + tcpMinHdrLen then return 0
  let proto ← rxByte 23
  if proto != ipv4ProtoTcp then return 0
  let ipAcc ← csumRxRangeLoop ethHdrLen (ethHdrLen + ipHdrLen) 0
  if foldCsum16 ipAcc != 0 then return 0
  let rxSrcIp ← rxReadU32BE 26
  let rxDstIp ← rxReadU32BE 30
  let expSip := expectedSrcIp32.toUInt64
  if expSip != 0 && rxSrcIp != expSip then return 0
  let tcpOff := ethHdrLen + ipHdrLen
  let tcpLen := ipTotalLen - ipHdrLen
  if tcpOff + tcpMinHdrLen > rlen then return 0
  let rxSport ← rxReadU16BE tcpOff
  let rxDport ← rxReadU16BE (tcpOff + 2)
  let expSp := expectedSrcPort32.toUInt64 &&& 0xFFFF
  let expDp := expectedDstPort32.toUInt64 &&& 0xFFFF
  if expSp != 0 && rxSport != expSp then return 0
  if expDp != 0 && rxDport != expDp then return 0
  let dataOffByte ← rxByte (tcpOff + 12)
  let tcpHdrLen := (dataOffByte >>> 4) <<< 2
  if tcpHdrLen < tcpMinHdrLen || tcpHdrLen > tcpLen then return 0
  let payOff := tcpOff + tcpHdrLen
  if payOff > 255 || payOff > rlen then return 0
  let payLen := tcpLen - tcpHdrLen
  -- Verify full RFC 793 TCP checksum when complete frame fits strictly inside 512 B staging buffer
  if ethHdrLen + ipTotalLen <= 512 && ethHdrLen + ipTotalLen <= rlen then
    let tcpPseudo := csumAddIp32 (csumAddIp32 0 rxSrcIp) rxDstIp + ipv4ProtoTcp + tcpLen
    let tcpAcc ← csumRxRangeLoop tcpOff (ethHdrLen + ipTotalLen) tcpPseudo
    if foldCsum16 tcpAcc != 0 then return 0
  let segSeq ← rxReadU32BE (tcpOff + 4)
  let tcpFlags ← rxByte (tcpOff + 13)
  return packTcpSegResult tcpFlags payLen payOff segSeq

/-! ## 8b. Saved-Wi-Fi Scan-On-Unlock Best-RSSI Selector -/

private partial def eqRxSlicesLoop (aOff bOff idx len : UInt64) : BaseIO Bool := do
  if idx >= len then return true
  let ba ← rxByte (aOff + idx)
  let bb ← rxByte (bOff + idx)
  if ba != bb then return false
  eqRxSlicesLoop aOff bOff (idx + 1) len

private partial def matchSavedForApLoop
    (savedIdx savedCount apIdx apOff apLen apRssi best : UInt64) : BaseIO UInt64 := do
  if savedIdx >= savedCount then return best
  let sOff := savedSsidOff savedIdx
  let sLen ← rxByte sOff
  if sLen >= 1 && sLen <= 32 && sLen == apLen then
    let eq ← eqRxSlicesLoop (sOff + 1) (apOff + 2) 0 sLen
    if eq then
      let nextBest := selectBestCandidate best savedIdx apIdx apRssi
      -- First matching saved slot wins for this AP entry; move on to next AP
      return nextBest
  matchSavedForApLoop (savedIdx + 1) savedCount apIdx apOff apLen apRssi best

private partial def selectBestSavedApLoop
    (apIdx apCount savedCount best : UInt64) : BaseIO UInt64 := do
  if apIdx >= apCount then return best
  let aOff := scanApOff apIdx
  let aLen ← rxByte aOff
  let aRssi ← rxByte (aOff + 1)
  if aLen >= 1 && aLen <= 32 then
    let nextBest ← matchSavedForApLoop 0 savedCount apIdx aOff aLen aRssi best
    selectBestSavedApLoop (apIdx + 1) apCount savedCount nextBest
  else
    selectBestSavedApLoop (apIdx + 1) apCount savedCount best

/-- Pure-Lean zero-alloc strongest-RSSI selector across up to `4` saved SSIDs and up to `16` scanned APs.
    Staging layout in `rx_buf` (fits strictly inside `g_net_rx_buf[1600]`, max `676 B`):
      - `rx_buf[slot*33 + 0]`: `savedLen` (`0`=empty/skip, `1..32`=active)
      - `rx_buf[slot*33 + 1 .. +savedLen]`: exact saved SSID bytes (`slot ∈ 0..savedCount-1`)
      - `rx_buf[132 + ap*34 + 0]`: `apLen` (`0`=skip, `1..32`=valid)
      - `rx_buf[132 + ap*34 + 1]`: `rssiU8` (two's-complement `int8_t` dBm, e.g. `-50`=`0xCE`, `-80`=`0xB0`)
      - `rx_buf[132 + ap*34 + 2 .. +1+apLen]`: exact scanned SSID bytes (`ap ∈ 0..apCount-1`).
    Returns `0` if invalid args or no match, else `(1 <<< 63) | (rssiU8 <<< 16) | (apIdx <<< 8) | savedSlot`. -/
@[export silo_wifinet_select_best_saved_ap]
def selectBestSavedAp (savedCount32 apCount32 : UInt32) : BaseIO UInt64 := do
  let sc := savedCount32.toUInt64
  let ac := apCount32.toUInt64
  if sc == 0 || sc > savedWifiMaxSlots || ac == 0 || ac > scanApMaxCount then return 0
  selectBestSavedApLoop 0 ac sc 0

/-! ## 9. Kernel-Checked `decide` Proof Bundles (6 Suites) -/

set_option maxRecDepth 16384

/-- Sample 29-byte RFC 2131 DHCPACK option block:
    `53,1,5 | 0(PAD) | 54,4,192.168.1.1 | 1,4,255.255.255.0 | 3,4,192.168.1.1 | 6,4,1.1.1.1 | 255`. -/
def sampleDhcpAckOptByte (i : UInt64) : UInt64 :=
  if i == 0 then 53 else if i == 1 then 1 else if i == 2 then 5
  else if i == 3 then 0
  else if i == 4 then 54 else if i == 5 then 4 else if i == 6 then 192 else if i == 7 then 168 else if i == 8 then 1 else if i == 9 then 1
  else if i == 10 then 1 else if i == 11 then 4 else if i == 12 then 255 else if i == 13 then 255 else if i == 14 then 255 else if i == 15 then 0
  else if i == 16 then 3 else if i == 17 then 4 else if i == 18 then 192 else if i == 19 then 168 else if i == 20 then 1 else if i == 21 then 1
  else if i == 22 then 6 else if i == 23 then 4 else if i == 24 then 1 else if i == 25 then 1 else if i == 26 then 1 else if i == 27 then 1
  else if i == 28 then 255
  else 0

/-- Pure 1-step DHCP TLV scanner over `sampleDhcpAckOptByte` (zero closures, zero `List`/`Nat`!). -/
def stepDhcpOptPure (pos limit targetOpt minLen : UInt64) : UInt64 :=
  if (pos &&& okBit) != 0 || pos >= limit then pos
  else
    let code := sampleDhcpAckOptByte pos
    if code == dhcpOptPad then pos + 1
    else if code == dhcpOptEnd then limit
    else if pos + 2 > limit then limit
    else
      let olen := sampleDhcpAckOptByte (pos + 1)
      let dataOff := pos + 2
      let nextPos := dataOff + olen
      if nextPos > limit then limit
      else if code == targetOpt && olen >= minLen then okBit ||| dataOff
      else nextPos

/-- Unrolled 8-step pure `UInt64` DHCP TLV walker (zero closures, zero `List`/`Option`/`Nat`!). -/
def findDhcpOpt8Pure (start limit targetOpt minLen : UInt64) : UInt64 :=
  let s1 := stepDhcpOptPure start limit targetOpt minLen
  let s2 := stepDhcpOptPure s1 limit targetOpt minLen
  let s3 := stepDhcpOptPure s2 limit targetOpt minLen
  let s4 := stepDhcpOptPure s3 limit targetOpt minLen
  let s5 := stepDhcpOptPure s4 limit targetOpt minLen
  let s6 := stepDhcpOptPure s5 limit targetOpt minLen
  let s7 := stepDhcpOptPure s6 limit targetOpt minLen
  let s8 := stepDhcpOptPure s7 limit targetOpt minLen
  if (s8 &&& okBit) != 0 then s8 else 0

/-- Pure 32-bit big-endian reader over `sampleDhcpAckOptByte` (for Proof 3). -/
def rdBe32Sample (off : UInt64) : UInt64 :=
  ((sampleDhcpAckOptByte off) <<< 24) |||
  ((sampleDhcpAckOptByte (off + 1)) <<< 16) |||
  ((sampleDhcpAckOptByte (off + 2)) <<< 8) |||
  (sampleDhcpAckOptByte (off + 3))

/-- Proof 1: 802.3 Ethernet II (`14 B`, `0x0806`/`0x0800`) & ARP (`28 B`, `42 B` total) constants
    and ARP Request/Reply packed return word round-trip for test STA MAC `00:90:4c:12:d0:01`
    and synthetic gateway MAC `02:11:22:33:44:55`. -/
theorem eth_arp_offsets_and_roundtrip_verified :
    let pixelMac := packMac48 0x0090 0x4C12D001
    let gwReply  := packArpResult arpOperReply 0x0211 0x22334455
    let gwReq    := packArpResult arpOperReq   0x0211 0x22334455
    ethHdrLen == 14 && arpPayloadLen == 28 && arpFrameLen == ethHdrLen + arpPayloadLen &&
    ethTypeArp == 0x0806 && ethTypeIpv4 == 0x0800 &&
    arpHtypeEth == 1 && arpHlenEth == 6 && arpPlenIpv4 == 4 &&
    pixelMac == 0x000000904C12D001 &&
    ((gwReply >>> 60) &&& 0xF) == 2 &&
    ((gwReply >>> 32) &&& 0xFFFF) == 0x0211 &&
    (gwReply &&& 0xFFFFFFFF) == 0x22334455 &&
    ((gwReq >>> 60) &&& 0xF) == 1 &&
    (gwReq &&& 0xFFFFFFFFFFFF) == 0x0000021122334455 := by
  decide

/-- Proof 2: RFC 1071 one's-complement checksum folding verified on the classic RFC 1071 IPv4 vector
    (`0x4500 0073 0000 4000 4011 0000 C0A8 0001 C0A8 00C7 -> 0xB861`, verify-pass `== 0x0000`),
    on our 328-byte DHCP IPv4 header, AND on our 18-byte ICMP Echo Request/Reply (`"SILO-WIFI7"`). -/
theorem rfc1071_ipv4_icmp_checksum_verified :
    let rfcCsum := ipv4HdrCsumPure 0x0073 0x0000 0x4000 64 17 0xC0A80001 0xC0A800C7
    let rfcVerify := foldCsum16 (0x4500 + 0x0073 + 0x0000 + 0x4000 + 0x4011 + rfcCsum +
                                 0xC0A8 + 0x0001 + 0xC0A8 + 0x00C7)
    let dhcpIpCsum := ipv4HdrCsumPure 328 0x1234 0 64 17 0x00000000 0xFFFFFFFF
    let dhcpIpVerify := foldCsum16 (0x4500 + 328 + 0x1234 + 0 + 0x4011 + dhcpIpCsum +
                                    0 + 0 + 0xFFFF + 0xFFFF)
    let pingReqCsum := icmpSiloPingCsumPure icmpTypeRequest 1
    let pingReqVerify := foldCsum16 (0x0800 + pingReqCsum + 0x5110 + 1 +
                                     0x5349 + 0x4C4F + 0x2D57 + 0x4946 + 0x4937)
    let pingRepCsum := icmpSiloPingCsumPure icmpTypeReply 1
    let pingRepVerify := foldCsum16 (0x0000 + pingRepCsum + 0x5110 + 1 +
                                     0x5349 + 0x4C4F + 0x2D57 + 0x4946 + 0x4937)
    rfcCsum == 0xB861 && rfcVerify == 0 &&
    dhcpIpVerify == 0 &&
    pingReqVerify == 0 && pingRepVerify == 0 &&
    pingReqCsum != pingRepCsum := by
  decide

/-- Proof 3: RFC 2131 DHCP frame layout (`342 B <= 512 B`), magic cookie `0x63825363`,
    `OFFER`/`ACK` result word packing, UDP zero-to-`0xFFFF` checksum rule, and TLV option walking
    for `opt=53` (ACK=5), `opt=1` (255.255.255.0), `opt=3` (192.168.1.1), `opt=6` (1.1.1.1),
    and `opt=54` (192.168.1.1) with intervening PAD bytes and END sentinel. -/
theorem dhcp_bootp_offsets_tlv_and_udp_csum_verified :
    let offerRes := packDhcpResult dhcpMsgOffer 0xC0A80132
    let ackRes   := packDhcpResult dhcpMsgAck   0xC0A80132
    let pMsg     := findDhcpOpt8Pure 0 29 dhcpOptMsgType 1
    let pSrv     := findDhcpOpt8Pure 0 29 dhcpOptServerId 4
    let pMask    := findDhcpOpt8Pure 0 29 dhcpOptSubnetMask 4
    let pRouter  := findDhcpOpt8Pure 0 29 dhcpOptRouter 4
    let pDns     := findDhcpOpt8Pure 0 29 dhcpOptDns 4
    let pMiss    := findDhcpOpt8Pure 0 29 99 4
    dhcpFrameLen == 342 && dhcpFrameLen <= 512 &&
    ethHdrLen + ipv4MinHdrLen + udpHdrLen + bootpFixedLen == 278 &&
    dhcpMagicCookie == 0x63825363 &&
    dhcpPortClient == 68 && dhcpPortServer == 67 &&
    foldUdpCsum16 0xFFFF == 0xFFFF &&
    (offerRes &&& okBit) != 0 && ((offerRes >>> 56) &&& 0x7F) == 2 && (offerRes &&& 0xFFFFFFFF) == 0xC0A80132 &&
    (ackRes &&& okBit) != 0 && ((ackRes >>> 56) &&& 0x7F) == 5 && (ackRes &&& 0xFFFFFFFF) == 0xC0A80132 &&
    (pMsg &&& okBit) != 0 && sampleDhcpAckOptByte (pMsg &&& 0xFFFF) == dhcpMsgAck &&
    (pSrv &&& okBit) != 0 && rdBe32Sample (pSrv &&& 0xFFFF) == 0xC0A80101 &&
    (pMask &&& okBit) != 0 && rdBe32Sample (pMask &&& 0xFFFF) == 0xFFFFFF00 &&
    (pRouter &&& okBit) != 0 && rdBe32Sample (pRouter &&& 0xFFFF) == 0xC0A80101 &&
    (pDns &&& okBit) != 0 && rdBe32Sample (pDns &&& 0xFFFF) == 0x01010101 &&
    pMiss == 0 := by
  decide

/-- Proof 4: Over-the-air ICMP Echo Ping (`52 B`, `id=0x5110`, `"SILO-WIFI7"`) reply packing
    and 802.3 IPv4 Ethernet wrapper framing invariants. -/
theorem icmp_ping_and_eth_wrap_invariants_verified :
    let rep := packIcmpReplyResult 57 0x01010101
    icmpPingFrameLen == ethHdrLen + ipv4MinHdrLen + icmpHdrLen + icmpPingPayLen &&
    icmpPingFrameLen == 52 && icmpSiloId == 0x5110 &&
    (rep &&& okBit) != 0 &&
    ((rep >>> 32) &&& 0xFF) == 57 &&
    (rep &&& 0xFFFFFFFF) == 0x01010101 &&
    ethHdrLen + ipv4MinHdrLen == 34 &&
    ethHdrLen + 1504 == ethMaxFrameLen := by
  decide

/-- Proof 5: Untethered Wi-Fi 7 RFC 1035 DNS (`71 B` `example.com` / `73 B` `api.ipify.org`),
    active TCP `SYN` (`54 B`) RFC 793 checksum round-trip (`verify == 0`), HTTP/1.0 `GET` lengths
    (`110 B` / `112 B`), branchless HTTP status parser (`"200"==200`, `"301"==301`, `"404"==404`,
    non-digits rejected), and `packTcpRxResult` non-overlapping bit-field packing. -/
theorem dns_tcp_http_wifi7_framing_and_checksums_verified :
    let synIpCsum := ipv4HdrCsumPure 40 0x1234 0x4000 64 ipv4ProtoTcp 0xC0A8025E 0x5DB8D822
    let synIpVerify := foldCsum16 (0x4500 + 40 + 0x1234 + 0x4000 + 0x4006 + synIpCsum +
                                   0xC0A8 + 0x025E + 0x5DB8 + 0xD822)
    let synTcpCsum := tcpSynCsumPure 0xC0A8025E 0x5DB8D822 53051 80 0x11223344
    let synTcpVerify := foldCsum16 (0xC0A8 + 0x025E + 0x5DB8 + 0xD822 + ipv4ProtoTcp + tcpMinHdrLen +
                                    53051 + 80 + 0x1122 + 0x3344 + 0x5002 + tcpDefaultWindow + synTcpCsum)
    let res := packTcpRxResult tcpStateFinWait 200 54 0xAABBCCDD
    dnsExampleFrameLen == 71 && dnsIpifyFrameLen == 73 &&
    tcpSynFrameLen == 54 && tcpSynFrameLen + httpGetExampleLen == 110 &&
    tcpSynFrameLen + httpGetIpifyLen == 112 &&
    synIpVerify == 0 && synTcpVerify == 0 &&
    parseHttpStatus3Pure 0x32 0x30 0x30 == 200 &&
    parseHttpStatus3Pure 0x33 0x30 0x31 == 301 &&
    parseHttpStatus3Pure 0x34 0x30 0x34 == 404 &&
    parseHttpStatus3Pure 0x41 0x30 0x30 == 0 &&
    (res &&& okBit) != 0 &&
    ((res >>> 56) &&& 0x7F) == 3 &&
    ((res >>> 44) &&& 0xFFF) == 200 &&
    ((res >>> 32) &&& 0xFFF) == 54 &&
    (res &&& 0xFFFFFFFF) == 0xAABBCCDD := by
  decide

/-- Proof 6: Multi-segment TCP `ACK`/`FIN|ACK` (`54 B`) RFC 793 checksum verification (`verify == 0`)
    and `silo_wifinet_parse_tcp_seg` non-overlapping packed bit layout (`1440 B` full MSS payload at `payOff=54`). -/
theorem tcp_multi_seg_ack_and_parse_verified :
    let ackCsum := tcpAckCsumPure 0xC0A8025E 0xC0A80265 53051 23373 0x11223345 0xAABBCCDD tcpFlagAck
    let ackVerify := foldCsum16 (0xC0A8 + 0x025E + 0xC0A8 + 0x0265 + ipv4ProtoTcp + tcpMinHdrLen +
                                 53051 + 23373 + 0x1122 + 0x3345 + 0xAABB + 0xCCDD +
                                 0x5010 + tcpDefaultWindow + ackCsum)
    let finCsum := tcpAckCsumPure 0xC0A8025E 0xC0A80265 53051 23373 0x11223345 0xAABBCCDD (tcpFlagFin ||| tcpFlagAck)
    let finVerify := foldCsum16 (0xC0A8 + 0x025E + 0xC0A8 + 0x0265 + ipv4ProtoTcp + tcpMinHdrLen +
                                 53051 + 23373 + 0x1122 + 0x3345 + 0xAABB + 0xCCDD +
                                 0x5011 + tcpDefaultWindow + finCsum)
    let seg := packTcpSegResult (tcpFlagPsh ||| tcpFlagAck) 1440 54 0xAABBCCDD
    ackVerify == 0 && finVerify == 0 && ackCsum != finCsum &&
    (seg &&& okBit) != 0 &&
    ((seg >>> 52) &&& 0xFF) == 0x18 &&
    ((seg >>> 40) &&& 0xFFF) == 1440 &&
    ((seg >>> 32) &&& 0xFF) == 54 &&
    (seg &&& 0xFFFFFFFF) == 0xAABBCCDD := by
  decide

/-- Proof 7: Saved-Wi-Fi best-RSSI selector offsets (disjoint, <= 676 B), signed `int8_t` RSSI rank
    ordering, tie-breaking, and non-overlapping packed result word. -/
theorem saved_wifi_best_rssi_selector_verified :
    let b0 := selectBestCandidate 0 2 0 0xB0       -- -80 dBm (slot 2, ap 0)
    let b1 := selectBestCandidate b0 0 1 0xCE      -- -50 dBm (slot 0, ap 1) -> beats -80!
    let b2 := selectBestCandidate b1 1 2 0xA6      -- -90 dBm (slot 1, ap 2) -> ignored
    let b3 := selectBestCandidate b2 3 3 0xCE      -- -50 dBm tie -> keeps earlier winner!
    let b4 := selectBestCandidate b3 3 4 0xD8      -- -40 dBm (slot 3, ap 4) -> beats -50!
    savedSsidOff 0 == 0 &&
    savedSsidOff 1 == 33 &&
    savedSsidOff 2 == 66 &&
    savedSsidOff 3 == 99 &&
    savedSsidOff 4 == scanApTableOff &&
    scanApOff 0 == 132 &&
    scanApOff 1 == 166 &&
    scanApOff 15 + scanApEntryStride == 676 &&
    676 <= 1600 &&
    rssiSignedRank 0xDD > rssiSignedRank 0xC9 &&    -- -35 > -55
    rssiSignedRank 0xC9 > rssiSignedRank 0xB8 &&    -- -55 > -72
    rssiSignedRank 0xB8 > rssiSignedRank 0xA4 &&    -- -72 > -92
    rssiSignedRank 0xA4 > rssiSignedRank 0x80 &&    -- -92 > -128
    (b1 &&& okBit) != 0 &&
    ((b1 >>> 16) &&& 0xFF) == 0xCE &&
    ((b1 >>> 8) &&& 0xFF) == 1 &&
    (b1 &&& 0xFF) == 0 &&
    b2 == b1 &&
    b3 == b1 &&
    (b4 &&& okBit) != 0 &&
    ((b4 >>> 16) &&& 0xFF) == 0xD8 &&
    ((b4 >>> 8) &&& 0xFF) == 4 &&
    (b4 &&& 0xFF) == 3 := by
  decide

/-- Proof 8: Dynamic ASCII hostname DNS A-record validation (`dnsHostStep` / `isDnsLabelChar`)
    and exact Ethernet frame length bound (`60 + hostLen <= 313 <= 512`). -/
theorem dns_dynamic_rx_qname_verified :
    let s1 := dnsHostStep 0 0x61  -- 'a' -> 1
    let s2 := dnsHostStep s1 0x2D -- '-' -> 2
    let s3 := dnsHostStep s2 0x31 -- '1' -> 3
    let s4 := dnsHostStep s3 0x2E -- '.' -> 0
    let s5 := dnsHostStep s4 0x5F -- '_' -> 1
    let s6 := dnsHostStep s5 0x5A -- 'Z' -> 2
    s1 == 1 && s2 == 2 && s3 == 3 && s4 == 0 && s5 == 1 && s6 == 2 &&
    dnsHostStep 0 0x2E == 0xFF &&      -- leading '.' rejected
    dnsHostStep 3 0x2F == 0xFF &&      -- '/' rejected
    dnsHostStep 63 0x61 == 0xFF &&     -- 64-byte label rejected
    dnsHostStep 62 0x61 == 63 &&       -- 63-byte label accepted
    dnsHostStep 63 0x2E == 0 &&        -- '.' after 63-byte label accepted
    ethHdrLen + ipv4MinHdrLen + udpHdrLen + dnsHdrLen + (11 + 2) + 4 == dnsExampleFrameLen &&
    ethHdrLen + ipv4MinHdrLen + udpHdrLen + dnsHdrLen + (13 + 2) + 4 == dnsIpifyFrameLen &&
    ethHdrLen + ipv4MinHdrLen + udpHdrLen + dnsHdrLen + (dnsMaxHostLen + 2) + 4 == 313 &&
    313 <= 512 := by
  decide

end SiloWifiNet
