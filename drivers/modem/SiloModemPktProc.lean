/-! # SiloModemPktProc — Pure-Lean 4 Exynos 5400 `PKTPROC` UL/DL `RMNET0` IPv4 Data Plane

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`, Samsung `Exynos 5400` 5G Baseband `144D:A5A5`).
Companion to `SiloModemPcie.lean` (GB 3 `S2MPU_HSI1` cage `[0xE8000000, 0xEB000000)`) and
`SiloModemControl.lean` (`SIT` control plane + `SMD1` USB-C bridge):
  1. **Exynos 5400 `PKTPROC` UL/DL Ring Descriptors (verbatim AOSP `cpif_s5400`)**:
     - `silo_modem_pktproc_build_ul_desc`: encodes 32-byte `struct pktproc_desc_ul` in `tx_buf[0..31]`
       for Queue `0` (`HIPRIO`, `1760 x 1024 B`, `0x21C01000` / `0x21C90000`) or Queue `1` (`NORM`,
       `880 x 2048 B`, `0x21C0EC00` / `0x21E48000`), with extended `lcid = EXYNOS_CH_EX_ID_PDP_0 + cid - 1`
       (`181` = `0xB5` for `rmnet0`), optional `CP_PADDING = 76`, and `last_desc` governed by `endBitOwner`.
     - `silo_modem_pktproc_parse_dl_desc`: validates 16-byte `struct pktproc_desc_sktbuf` in `rx_buf[0..15]`
       for DL Queues `0..3` (`2048 x 2048 B`, `0x20100000 + q*0x6C0000`), returning
       `(1 <<< 63) | (status <<< 48) | (chId <<< 40) | (pktLen <<< 24) | buffOff`.
     - `silo_modem_pktproc_build_dl_desc`: emits recycled 16-byte `struct pktproc_desc_sktbuf` in
       `tx_buf[0..15]` with `HEAD` (`0x80` at idx `0`) and `RINGEND` (`0x08` at idx `2047`) control bits.
  2. **Raw Layer-3 `RMNET0` IPv4 / ICMP / UDP / RFC 1035 DNS (NO Ethernet Header!)**:
     - `silo_modem_rmnet_build_icmp_ping`: writes 38-byte raw Layer-3 IPv4 + ICMP Echo Request
       (`id = 0x5110`, payload `"SILO-5G-NR"`) with exact RFC 1071 IPv4 & ICMP checksums into `tx_buf[0..37]`.
     - `silo_modem_rmnet_parse_icmp_reply`: validates raw Layer-3 IPv4 + ICMP Echo Reply in `rx_buf`,
       returning `(1 <<< 63) | (ttl <<< 32) | srcIp`.
     - `silo_modem_rmnet_build_dns_query`: writes raw Layer-3 IPv4 + UDP (`53051 -> 53`) + RFC 1035 DNS A query
       (`hostTag = 0` -> `example.com` 57 B; `hostTag = 1` -> `one.one.one.one` 61 B) with RFC 768 UDP checksum.
     - `silo_modem_rmnet_parse_dns_reply`: validates raw IPv4 + UDP (`53 -> 53051`) + RFC 1035 DNS response
       (skipping questions and non-A RRs), returning `(1 <<< 63) | resolvedIpv4`.

Freestanding ARM64 EL2 invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` runtime symbols, zero heap allocations,
    zero changes to `include/lean/lean.h`, zero new C externs (reuses ONLY `el2_net_rx_read8`,
    `el2_net_tx_read8`, `el2_net_tx_write8`).
  - 4 kernel-checked `decide` proof bundles covering `rmnet0` channel mapping, GB 3 memory cage
    containment & non-overlap across all DL/UL rings, UL/DL descriptor bitfields, and RFC 1071 checksums.
-/

namespace SiloModemPktProc

/-! ## 1. Narrow Extern Boundaries (Zero New C Externs) -/

@[extern "el2_net_rx_read8"]
opaque ppRxRead8 (idx : UInt32) : BaseIO UInt32

@[extern "el2_net_tx_write8"]
opaque ppTxWrite8 (idx val : UInt32) : BaseIO Unit

@[extern "el2_net_tx_read8"]
opaque ppTxRead8 (idx : UInt32) : BaseIO UInt32

/-! ## 2. Verbatim Exynos 5400 `PKTPROC` & Raw IPv4 `RMNET` Constants -/

def okBit               : UInt64 := (1 : UInt64) <<< 63

-- S2MPU_HSI1 GB 3 PKTPROC regions (`[0xE8000000, 0xEA000000)`)
def pktprocDlApBase     : UInt64 := 0xE8000000
def pktprocDlSize       : UInt64 := 0x01C00000 -- 28 MiB (`0xE8000000..0xE9C00000`)
def pktprocUlApBase     : UInt64 := 0xE9C00000
def pktprocUlSize       : UInt64 := 0x00400000 --  4 MiB (`0xE9C00000..0xEA000000`)
def pktprocCpBase       : UInt64 := 0x20000000
def pktprocCpToApDelta  : UInt64 := 0xC8000000
def pktprocCageEnd      : UInt64 := 0xEA000000

-- Extended RMNET channel IDs (`include/dt-bindings/soc/google/exynos-cpif.h`)
def exynosChExPdp0      : UInt64 := 181        -- 0xB5 (`rmnet0` when `AP_CAP_0_CH_EXTENSION_BIT` active)
def exynosChExPdpMax    : UInt64 := 211        -- 0xD3 (`rmnet30`, CID 31)
def cpUlPadding         : UInt64 := 76         -- `CP_PADDING` (`link_tx_pktproc.h`)
def maskSendDataIrq     : UInt64 := 0x0081     -- `mask2int(MASK_SEND_DATA) = 0x0080 | 0x0001`

-- PKTPROC DL Queue Geometry (`pktproc_info_v2`, 4 queues, `SKTBUF` mode = 1)
def dlNumQueues         : UInt64 := 4
def dlNumDesc           : UInt64 := 2048
def dlSlotSize          : UInt64 := 2048
def dlDescSize          : UInt64 := 16
def dlMaxPktSize        : UInt64 := 1584
def dlBuffSpan          : UInt64 := 0x00400000 -- 2048 * 2048 B = 4 MiB per queue
def dlQueueStride       : UInt64 := 0x006C0000
def dlDescRingSpan      : UInt64 := 0x00008000 -- 2048 * 16 B = 32 KiB
def dlCtrlHead          : UInt64 := 0x80       -- `control[7]` at idx 0
def dlCtrlRingEnd       : UInt64 := 0x08       -- `control[3]` at idx 2047
def dlWord1Head         : UInt64 := 0x00008000
def dlWord1RingEnd      : UInt64 := 0x00000800
def dlStatusDone        : UInt64 := 0x01
def dlStatusIgnr        : UInt64 := 0x10

-- PKTPROC UL Queue Geometry (`pktproc_info_ul`, 2 queues, 32 B descriptors)
def ulNumQueues         : UInt64 := 2
def ulDescSize          : UInt64 := 32
def ulQ0NumDesc         : UInt64 := 1760
def ulQ0SlotSize        : UInt64 := 1024
def ulQ0DescCpBase      : UInt64 := 0x21C01000
def ulQ0BuffCpBase      : UInt64 := 0x21C90000
def ulQ1NumDesc         : UInt64 := 880
def ulQ1SlotSize        : UInt64 := 2048
def ulQ1DescCpBase      : UInt64 := 0x21C0EC00
def ulQ1BuffCpBase      : UInt64 := 0x21E48000

-- Raw Layer-3 IPv4 / ICMP / UDP / RFC 1035 DNS Constants (no 14 B Ethernet header)
def ipv4MinHdrLen       : UInt64 := 20
def ipv4ProtoIcmp       : UInt64 := 1
def ipv4ProtoUdp        : UInt64 := 17
def ipv4DefaultTtl      : UInt64 := 64
def icmpHdrLen          : UInt64 := 8
def icmpTypeReply       : UInt64 := 0
def icmpTypeRequest     : UInt64 := 8
def icmpSiloId          : UInt64 := 0x5110
def icmpPingPayLen      : UInt64 := 10         -- `"SILO-5G-NR"`
def rmnetIcmpPingLen    : UInt64 := 38         -- 20 IPv4 + 8 ICMP + 10 payload
def udpHdrLen           : UInt64 := 8
def dnsPortServer       : UInt64 := 53
def dnsPortClient       : UInt64 := 53051      -- 0xCF3B
def dnsHdrLen           : UInt64 := 12
def dnsTypeA            : UInt64 := 1
def dnsClassIn          : UInt64 := 1
def rmnetDnsExampleLen  : UInt64 := 57         -- 20 IPv4 + 8 UDP + 12 DNS + 13 QNAME + 4
def rmnetDnsOneOneLen   : UInt64 := 61         -- 20 IPv4 + 8 UDP + 12 DNS + 17 QNAME + 4

-- Synthetic L2 Ethernet II <-> raw L3 `rmnet` framing (matches `SiloWifiNet` / `SiloBeeperHttp` / `SiloSipPhone`)
def ethHdrLen           : UInt64 := 14
def ethTypeIpv4         : UInt64 := 0x0800
def ethMaxFrameLen      : UInt64 := 1518
def rmnetMaxIpv4Len     : UInt64 := 1504       -- 14 + 1504 = 1518 (strictly inside 1600 B staging buffers)
def rmnetDstMacHi16     : UInt64 := 0x0200     -- 02:00:00:51:10:01 (locally administered unicast AP)
def rmnetDstMacLo32     : UInt64 := 0x00511001
def rmnetSrcMacHi16     : UInt64 := 0x0200     -- 02:00:00:54:00:01 (locally administered unicast CP)
def rmnetSrcMacLo32     : UInt64 := 0x00540001

/-! ## 3. Pure Channel, Address Geometry, Descriptor Word & Checksum Helpers -/

/-- Maps PDP Context ID `cid (1..31)` to Exynos CPIF channel ID (`181..211` when `chExt = true`, `1..31` legacy). -/
def cidToRmnetCh (cid : UInt64) (chExt : Bool) : UInt64 :=
  if cid >= 1 && cid <= 31 then
    if chExt then 180 + cid else cid
  else 0

/-- CP descriptor base address for DL queue `q` (`0..3`). -/
@[inline]
def dlDescCpBase (q : UInt64) : UInt64 :=
  (0x20001000 : UInt64) + ((q &&& 3) <<< 15)

/-- CP packet buffer base address for DL queue `q` (`0..3`), stride `0x006C0000` without integer multiply. -/
def dlBuffCpBase (q : UInt64) : UInt64 :=
  let qi := q &&& 3
  if qi == 0 then 0x20100000
  else if qi == 1 then 0x207C0000
  else if qi == 2 then 0x20E80000
  else 0x21540000

def dlDescApAddr (q idx : UInt64) : UInt64 :=
  dlDescCpBase q + pktprocCpToApDelta + ((idx &&& 0x7FF) <<< 4)

def dlBuffApAddr (q idx : UInt64) : UInt64 :=
  dlBuffCpBase q + pktprocCpToApDelta + ((idx &&& 0x7FF) <<< 11)

def ulNumDesc (q : UInt64) : UInt64 :=
  if q == 0 then ulQ0NumDesc else if q == 1 then ulQ1NumDesc else 0

def ulSlotSize (q : UInt64) : UInt64 :=
  if q == 0 then ulQ0SlotSize else if q == 1 then ulQ1SlotSize else 0

def ulDescCpBase (q : UInt64) : UInt64 :=
  if q == 0 then ulQ0DescCpBase else if q == 1 then ulQ1DescCpBase else 0

def ulBuffCpBase (q : UInt64) : UInt64 :=
  if q == 0 then ulQ0BuffCpBase else if q == 1 then ulQ1BuffCpBase else 0

def ulDescApAddr (q idx : UInt64) : UInt64 :=
  ulDescCpBase q + pktprocCpToApDelta + (idx <<< 5)

def ulBuffApAddr (q idx : UInt64) : UInt64 :=
  if q == 0 then ulQ0BuffCpBase + pktprocCpToApDelta + (idx <<< 10)
  else if q == 1 then ulQ1BuffCpBase + pktprocCpToApDelta + (idx <<< 11)
  else 0

/-- Pure UL descriptor buffer CP address (`sktbuf_point`) using shifts only. -/
def ulSktbufCpAddr (q descIdx : UInt64) : UInt64 :=
  if q == 0 then ulQ0BuffCpBase + (descIdx <<< 10)
  else if q == 1 then ulQ1BuffCpBase + (descIdx <<< 11)
  else 0

/-- Pure UL 32-byte descriptor word builders (`pktproc_desc_ul`) for proofs and TX writer. -/
def ulDescWord0 (pktLen padEn : UInt64) : UInt64 :=
  let pad := if padEn != 0 then cpUlPadding else 0
  (pktLen + pad) &&& 0xFFFFF

def ulDescWord4 (endBitOwner : UInt64) : UInt64 :=
  if endBitOwner == 0 then 1 else 0

def ulDescWord5 (chId : UInt64) : UInt64 :=
  (chId &&& 0xFF) <<< 8

/-- Pure DL 16-byte descriptor control word (`word1` of `pktproc_desc_sktbuf`). -/
def dlDescWord1 (descIdx : UInt64) : UInt64 :=
  (if descIdx == 0 then dlWord1Head else 0) |||
  (if descIdx == 2047 then dlWord1RingEnd else 0)

/-- Fold 32-bit one's-complement sum twice and return `~sum16 & 0xFFFF`. -/
def rfc1071Fold (acc : UInt64) : UInt64 :=
  let s1 := (acc &&& (0xFFFF : UInt64)) + (acc >>> (16 : UInt64))
  let s2 := (s1 &&& (0xFFFF : UInt64)) + (s1 >>> (16 : UInt64))
  (s2 ^^^ (0xFFFF : UInt64)) &&& (0xFFFF : UInt64)

def foldUdpCsum16 (acc : UInt64) : UInt64 :=
  let c := rfc1071Fold acc
  if c == 0 then 0xFFFF else c

@[inline]
def csumAdd16 (acc hi lo : UInt64) : UInt64 :=
  acc + (((hi &&& 0xFF) <<< 8) ||| (lo &&& 0xFF))

@[inline]
def csumAddIp32 (acc ip : UInt64) : UInt64 :=
  acc + ((ip >>> 16) &&& 0xFFFF) + (ip &&& 0xFFFF)

def ipv4HdrCsumPure (totalLen idWord flagsFrag ttl proto srcIp dstIp : UInt64) : UInt64 :=
  let s0 : UInt64 := 0x4500
  let s1 := s0 + (totalLen &&& 0xFFFF)
  let s2 := s1 + (idWord &&& 0xFFFF)
  let s3 := s2 + (flagsFrag &&& 0xFFFF)
  let s4 := s3 + (((ttl &&& 0xFF) <<< 8) ||| (proto &&& 0xFF))
  let s5 := csumAddIp32 s4 srcIp
  let s6 := csumAddIp32 s5 dstIp
  rfc1071Fold s6

/-- Pure RFC 1071 checksum for the 18-byte `"SILO-5G-NR"` ICMP Echo packet (`type`, `code=0`, `id=0x5110`, `seq`).
    Payload words: `"SI"=0x5349, "LO"=0x4C4F, "-5"=0x2D35, "G-"=0x472D, "NR"=0x4E52`. -/
def icmp5gPingCsumPure (icmpType seq : UInt64) : UInt64 :=
  let s0 := (icmpType &&& 0xFF) <<< 8
  let s1 := s0 + icmpSiloId + (seq &&& 0xFFFF)
  let s2 := s1 + 0x5349 + 0x4C4F + 0x2D35 + 0x472D + 0x4E52
  rfc1071Fold s2

/-- Validates a 14 B Ethernet II + IPv4 frame header for L2->L3 stripping.
    Returns trimmed IPv4 `totalLen` (`20..1504`) if valid, or `0` on bad EtherType/version/IHL/length. -/
def rmnetEthToL3Check (ethLen ethType verIhl ipTotLen : UInt64) : UInt64 :=
  if ethLen < ethHdrLen + ipv4MinHdrLen || ethLen > ethMaxFrameLen then 0
  else if ethType != ethTypeIpv4 then 0
  else if (verIhl >>> 4) != 4 then 0
  else
    let ihl := verIhl &&& 0x0F
    if ihl < 5 then 0
    else
      let ipHdrLen := ihl <<< 2
      if ipTotLen < ipHdrLen || ipTotLen > rmnetMaxIpv4Len then 0
      else if ethHdrLen + ipTotLen > ethLen then 0
      else ipTotLen

/-- Validates a raw Layer-3 IPv4 packet header for L3->L2 Ethernet II wrapping.
    Returns total Ethernet frame length `14 + ipTotLen` (`34..1518`) if valid, or `0` on error. -/
def rmnetL3ToEthCheck (l3Len verIhl ipTotLen : UInt64) : UInt64 :=
  if l3Len < ipv4MinHdrLen || l3Len > dlMaxPktSize then 0
  else if (verIhl >>> 4) != 4 then 0
  else
    let ihl := verIhl &&& 0x0F
    if ihl < 5 then 0
    else
      let ipHdrLen := ihl <<< 2
      if ipTotLen < ipHdrLen || ipTotLen > l3Len then 0
      else if ipTotLen > rmnetMaxIpv4Len then 0
      else ethHdrLen + ipTotLen

/-! ## 4. Staging Buffer Byte Helpers (`g_net_rx_buf` / `g_net_tx_buf`) -/

@[inline]
private def rxByte (off : UInt64) : BaseIO UInt64 := do
  let b ← ppRxRead8 off.toUInt32
  return b.toUInt64 &&& 0xFF

@[inline]
private def txByte (off val : UInt64) : BaseIO Unit :=
  ppTxWrite8 off.toUInt32 (val &&& 0xFF).toUInt32

@[inline]
private def txReadByte (off : UInt64) : BaseIO UInt64 := do
  let b ← ppTxRead8 off.toUInt32
  return b.toUInt64 &&& 0xFF

private def rxReadLe32 (off : UInt64) : BaseIO UInt64 := do
  let b0 ← rxByte off
  let b1 ← rxByte (off + 1)
  let b2 ← rxByte (off + 2)
  let b3 ← rxByte (off + 3)
  return b0 ||| (b1 <<< 8) ||| (b2 <<< 16) ||| (b3 <<< 24)

private def txWriteLe32 (off val : UInt64) : BaseIO Unit := do
  txByte off val
  txByte (off + 1) (val >>> 8)
  txByte (off + 2) (val >>> 16)
  txByte (off + 3) (val >>> 24)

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

private def txReadU16BE (off : UInt64) : BaseIO UInt64 := do
  let b0 ← txReadByte off
  let b1 ← txReadByte (off + 1)
  return (b0 <<< 8) ||| b1

private def txWriteMac (off hi16 lo32 : UInt64) : BaseIO Unit := do
  txByte off (hi16 >>> 8)
  txByte (off + 1) hi16
  txByte (off + 2) (lo32 >>> 24)
  txByte (off + 3) (lo32 >>> 16)
  txByte (off + 4) (lo32 >>> 8)
  txByte (off + 5) lo32

private partial def txShiftLeft14Loop (idx ipLen : UInt64) : BaseIO Unit := do
  if idx >= ipLen then return ()
  let b ← txReadByte (ethHdrLen + idx)
  txByte idx b
  txShiftLeft14Loop (idx + 1) ipLen

private partial def copyRxToTxAt14Loop (idx ipLen : UInt64) : BaseIO Unit := do
  if idx >= ipLen then return ()
  let b ← rxByte idx
  txByte (ethHdrLen + idx) b
  copyRxToTxAt14Loop (idx + 1) ipLen

private partial def csumTxRangeLoop (pos stop acc : UInt64) : BaseIO UInt64 := do
  if pos >= stop then return acc
  let hi ← txReadByte pos
  if pos + 1 < stop then
    let lo ← txReadByte (pos + 1)
    csumTxRangeLoop (pos + 2) stop (csumAdd16 acc hi lo)
  else
    return csumAdd16 acc hi 0

private partial def csumRxRangeLoop (pos stop acc : UInt64) : BaseIO UInt64 := do
  if pos >= stop then return acc
  let hi ← rxByte pos
  if pos + 1 < stop then
    let lo ← rxByte (pos + 1)
    csumRxRangeLoop (pos + 2) stop (csumAdd16 acc hi lo)
  else
    return csumAdd16 acc hi 0

/-! ## 5. Exported `PKTPROC` UL / DL Descriptor Codecs -/

/-- Build a 32-byte `struct pktproc_desc_ul` descriptor in `tx_buf[0..31]`.
    Returns `(1 <<< 63) | 32` on valid arguments, or `0` on out-of-range queue/index/length. -/
@[export silo_modem_pktproc_build_ul_desc]
def buildUlDesc (qIdx32 descIdx32 pktLen32 chId32 endBitOwner32 padEn32 : UInt32) : BaseIO UInt64 := do
  let q     := qIdx32.toUInt64
  let idx   := descIdx32.toUInt64
  let plen  := pktLen32.toUInt64
  let ch    := chId32.toUInt64
  let ebo   := endBitOwner32.toUInt64
  let padEn := padEn32.toUInt64
  if q > 1 then return 0
  if idx >= ulNumDesc q then return 0
  if ch > 255 then return 0
  if plen < ipv4MinHdrLen || plen > dlMaxPktSize then return 0
  let pad : UInt64 := if padEn != 0 then cpUlPadding else 0
  let totSize := plen + pad
  if totSize > ulSlotSize q then return 0
  let w0 := ulDescWord0 plen padEn
  let w2 := ulSktbufCpAddr q idx
  let w4 := ulDescWord4 ebo
  let w5 := ulDescWord5 ch
  txWriteLe32 0 w0
  txWriteLe32 4 w0
  txWriteLe32 8 w2
  txWriteLe32 12 0
  txWriteLe32 16 w4
  txWriteLe32 20 w5
  txWriteLe32 24 0
  txWriteLe32 28 0
  return okBit ||| ulDescSize

/-- Parse & validate a 16-byte `struct pktproc_desc_sktbuf` descriptor from `rx_buf[0..15]`
    for DL queue `qIdx (0..3)`.
    Returns `(1 <<< 63) | (status <<< 48) | (chId <<< 40) | (pktLen <<< 24) | buffOff`, or `0`. -/
@[export silo_modem_pktproc_parse_dl_desc]
def parseDlDesc (qIdx32 : UInt32) : BaseIO UInt64 := do
  let q := qIdx32.toUInt64
  if q >= dlNumQueues then return 0
  let w0 ← rxReadLe32 0
  let w1 ← rxReadLe32 4
  let w2 ← rxReadLe32 8
  let w3 ← rxReadLe32 12
  let cpPaddr := w0 ||| ((w1 &&& 0x0F) <<< 32)
  let status  := (w1 >>> 16) &&& 0xFF
  let pktLen  := w2 &&& 0xFFFF
  let chId    := (w3 >>> 16) &&& 0xFF
  if (status &&& dlStatusDone) == 0 || (status &&& dlStatusIgnr) != 0 then return 0
  if pktLen < 1 || pktLen > dlMaxPktSize then return 0
  let buffBase := dlBuffCpBase q
  if cpPaddr < buffBase then return 0
  let buffOff := cpPaddr - buffBase
  if buffOff + pktLen > dlBuffSpan then return 0
  return okBit |||
         (status <<< 48) |||
         (chId <<< 40) |||
         (pktLen <<< 24) |||
         (buffOff &&& 0xFFFFFF)

/-- Build a recycled 16-byte `struct pktproc_desc_sktbuf` descriptor in `tx_buf[0..15]`
    for DL queue `qIdx (0..3)` and descriptor slot `descIdx (0..2047)`.
    Returns `(1 <<< 63) | 16`, or `0` on invalid arguments. -/
@[export silo_modem_pktproc_build_dl_desc]
def buildDlDesc (qIdx32 descIdx32 : UInt32) : BaseIO UInt64 := do
  let q   := qIdx32.toUInt64
  let idx := descIdx32.toUInt64
  if q >= dlNumQueues || idx >= dlNumDesc then return 0
  let cpPaddr := dlBuffCpBase q + (idx <<< 11)
  let w1 := dlDescWord1 idx
  txWriteLe32 0 cpPaddr
  txWriteLe32 4 w1
  txWriteLe32 8 0
  txWriteLe32 12 0
  return okBit ||| dlDescSize

/-! ## 6. Raw Layer-3 `RMNET0` IPv4 / ICMP / DNS Exports -/

/-- Build a 38-byte raw Layer-3 IPv4 + ICMP Echo Request (`id=0x5110`, payload `"SILO-5G-NR"`)
    into `tx_buf[0..37]` (no Ethernet header). Returns `(1 <<< 63) | 38`. -/
@[export silo_modem_rmnet_build_icmp_ping]
def buildRmnetIcmpPing (srcIp32 dstIp32 seq32 : UInt32) : BaseIO UInt64 := do
  let sip := srcIp32.toUInt64
  let dip := dstIp32.toUInt64
  let sq  := seq32.toUInt64 &&& 0xFFFF
  let ipCsum   := ipv4HdrCsumPure rmnetIcmpPingLen icmpSiloId 0x4000 ipv4DefaultTtl ipv4ProtoIcmp sip dip
  let icmpCsum := icmp5gPingCsumPure icmpTypeRequest sq
  -- Raw Layer-3 IPv4 header (0..19)
  txByte 0 0x45
  txByte 1 0x00
  txWriteU16BE 2 rmnetIcmpPingLen
  txWriteU16BE 4 icmpSiloId
  txWriteU16BE 6 0x4000 -- DF
  txByte 8 ipv4DefaultTtl
  txByte 9 ipv4ProtoIcmp
  txWriteU16BE 10 ipCsum
  txWriteU32BE 12 sip
  txWriteU32BE 16 dip
  -- ICMP Echo Request (20..37): type=8, code=0, csum, id=0x5110, seq, "SILO-5G-NR"
  txByte 20 icmpTypeRequest
  txByte 21 0
  txWriteU16BE 22 icmpCsum
  txWriteU16BE 24 icmpSiloId
  txWriteU16BE 26 sq
  txByte 28 0x53; txByte 29 0x49; txByte 30 0x4C; txByte 31 0x4F; txByte 32 0x2D -- "SILO-"
  txByte 33 0x35; txByte 34 0x47; txByte 35 0x2D; txByte 36 0x4E; txByte 37 0x52 -- "5G-NR"
  return okBit ||| rmnetIcmpPingLen

/-- Validate an incoming raw Layer-3 IPv4 + ICMP Echo Reply (`type=0, code=0, id=0x5110, seq==expectedSeq`)
    in `rx_buf[0..pktLen-1]`. Returns `(1 <<< 63) | (ttl <<< 32) | srcIp`, or `0`. -/
@[export silo_modem_rmnet_parse_icmp_reply]
def parseRmnetIcmpReply (pktLen32 expectedSeq32 : UInt32) : BaseIO UInt64 := do
  let rlen := pktLen32.toUInt64
  if rlen < ipv4MinHdrLen + icmpHdrLen || rlen > dlMaxPktSize then return 0
  let verIhl ← rxByte 0
  if (verIhl >>> 4) != 4 then return 0
  let ihl := verIhl &&& 0x0F
  if ihl < 5 then return 0
  let ipHdrLen := ihl <<< 2
  let totLen ← rxReadU16BE 2
  if totLen < ipHdrLen + icmpHdrLen || totLen > rlen then return 0
  let proto ← rxByte 9
  if proto != ipv4ProtoIcmp then return 0
  let ipAcc ← csumRxRangeLoop 0 ipHdrLen 0
  if rfc1071Fold ipAcc != 0 then return 0
  let ttl   ← rxByte 8
  let srcIp ← rxReadU32BE 12
  let icmpOff := ipHdrLen
  let itype ← rxByte icmpOff
  let icode ← rxByte (icmpOff + 1)
  if itype != icmpTypeReply || icode != 0 then return 0
  let iid ← rxReadU16BE (icmpOff + 4)
  let iseq ← rxReadU16BE (icmpOff + 6)
  if iid != icmpSiloId || iseq != (expectedSeq32.toUInt64 &&& 0xFFFF) then return 0
  let icmpAcc ← csumRxRangeLoop icmpOff totLen 0
  if rfc1071Fold icmpAcc != 0 then return 0
  return okBit ||| ((ttl &&& 0xFF) <<< 32) ||| (srcIp &&& 0xFFFFFFFF)

private def txWriteRmnetDnsQname (off hostTag : UInt64) : BaseIO UInt64 := do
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
    txByte (off + 1) 0x6F; txByte (off + 2) 0x6E; txByte (off + 3) 0x65 -- "one"
    txByte (off + 4) 3
    txByte (off + 5) 0x6F; txByte (off + 6) 0x6E; txByte (off + 7) 0x65 -- "one"
    txByte (off + 8) 3
    txByte (off + 9) 0x6F; txByte (off + 10) 0x6E; txByte (off + 11) 0x65 -- "one"
    txByte (off + 12) 3
    txByte (off + 13) 0x6F; txByte (off + 14) 0x6E; txByte (off + 15) 0x65 -- "one"
    txByte (off + 16) 0
    return 17
  else
    return 0

/-- Build a raw Layer-3 IPv4 + UDP (`53051 -> 53`) + RFC 1035 DNS A query into `tx_buf`:
    - `hostTag = 0` -> `"example.com"` (`57 B`), `hostTag = 1` -> `"one.one.one.one"` (`61 B`).
    Computes exact RFC 1071 IPv4 header checksum and RFC 768 UDP checksum over IPv4 pseudo-header.
    Returns `(1 <<< 63) | totLen`, or `0` on invalid `hostTag`. -/
@[export silo_modem_rmnet_build_dns_query]
def buildRmnetDnsQuery (srcIp32 dstIp32 txid32 hostTag32 : UInt32) : BaseIO UInt64 := do
  let htag := hostTag32.toUInt64
  if htag > 1 then return 0
  let qnameLen : UInt64 := if htag == 0 then 13 else 17
  let dnsLen   : UInt64 := dnsHdrLen + qnameLen + 4
  let udpLen   : UInt64 := udpHdrLen + dnsLen
  let totLen   : UInt64 := ipv4MinHdrLen + udpLen
  let sip := srcIp32.toUInt64
  let dip := dstIp32.toUInt64
  let tid := txid32.toUInt64 &&& 0xFFFF
  -- 1. Raw Layer-3 IPv4 header (0..19)
  let ipCsum := ipv4HdrCsumPure totLen tid 0x4000 ipv4DefaultTtl ipv4ProtoUdp sip dip
  txByte 0 0x45; txByte 1 0x00
  txWriteU16BE 2 totLen; txWriteU16BE 4 tid; txWriteU16BE 6 0x4000
  txByte 8 ipv4DefaultTtl; txByte 9 ipv4ProtoUdp
  txWriteU16BE 10 ipCsum
  txWriteU32BE 12 sip; txWriteU32BE 16 dip
  -- 2. UDP header (20..27)
  txWriteU16BE 20 dnsPortClient; txWriteU16BE 22 dnsPortServer
  txWriteU16BE 24 udpLen; txWriteU16BE 26 0x0000
  -- 3. RFC 1035 DNS Header (28..39): RD=1 (`0x0100`), QDCOUNT=1
  txWriteU16BE 28 tid; txWriteU16BE 30 0x0100
  txWriteU16BE 32 1; txWriteU16BE 34 0; txWriteU16BE 36 0; txWriteU16BE 38 0
  -- 4. Question: QNAME + QTYPE=A(1) + QCLASS=IN(1)
  let _ ← txWriteRmnetDnsQname 40 htag
  txWriteU16BE (40 + qnameLen) dnsTypeA
  txWriteU16BE (40 + qnameLen + 2) dnsClassIn
  -- 5. RFC 768 UDP checksum over IPv4 pseudo-header + UDP header/payload
  let pseudo := csumAddIp32 (csumAddIp32 0 sip) dip + ipv4ProtoUdp + udpLen
  let acc ← csumTxRangeLoop 20 totLen pseudo
  txWriteU16BE 26 (foldUdpCsum16 acc)
  return okBit ||| totLen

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

/-- Validate an incoming raw Layer-3 IPv4 + UDP (`sport=53, dport=53051`) + RFC 1035 DNS reply
    in `rx_buf[0..pktLen-1]`. Returns `(1 <<< 63) | resolvedIpv4`, or `0`. -/
@[export silo_modem_rmnet_parse_dns_reply]
def parseRmnetDnsReply (pktLen32 expectedTxid32 : UInt32) : BaseIO UInt64 := do
  let rlen := pktLen32.toUInt64
  if rlen < ipv4MinHdrLen + udpHdrLen + dnsHdrLen || rlen > dlMaxPktSize then return 0
  let verIhl ← rxByte 0
  if (verIhl >>> 4) != 4 then return 0
  let ihl := verIhl &&& 0x0F
  if ihl < 5 then return 0
  let ipHdrLen := ihl <<< 2
  let totLen ← rxReadU16BE 2
  if totLen < ipHdrLen + udpHdrLen + dnsHdrLen || totLen > rlen then return 0
  let proto ← rxByte 9
  if proto != ipv4ProtoUdp then return 0
  let ipAcc ← csumRxRangeLoop 0 ipHdrLen 0
  if rfc1071Fold ipAcc != 0 then return 0
  let udpOff := ipHdrLen
  let sport ← rxReadU16BE udpOff
  let dport ← rxReadU16BE (udpOff + 2)
  let udpLen ← rxReadU16BE (udpOff + 4)
  if sport != dnsPortServer || dport != dnsPortClient || udpLen < udpHdrLen + dnsHdrLen then return 0
  let dnsOff := udpOff + udpHdrLen
  let dnsEnd := udpOff + udpLen
  if dnsEnd > totLen then return 0
  let tid ← rxReadU16BE dnsOff
  let flags ← rxReadU16BE (dnsOff + 2)
  if tid != (expectedTxid32.toUInt64 &&& 0xFFFF) then return 0
  if (flags &&& 0x800F) != 0x8000 then return 0 -- require QR=1 & RCODE=0
  let qdCount ← rxReadU16BE (dnsOff + 4)
  let anCount ← rxReadU16BE (dnsOff + 6)
  if qdCount > 8 || anCount == 0 then return 0
  let anStart ← skipDnsQuestionsLoop (dnsOff + dnsHdrLen) dnsEnd qdCount
  if anStart == 0 then return 0
  let maxScan := if anCount > 16 then (16 : UInt64) else anCount
  findDnsARecordLoop anStart dnsEnd maxScan

/-- Strip the 14-byte 802.3 Ethernet II (`0x0800`) header in-place inside `tx_buf[0..ethLen-1]`
    so any `SiloWifiNet` / `SiloBeeperHttp` / `SiloSipPhone` TX frame (`frame[14..]`) can be sent
    directly over raw Layer-3 Cellular `rmnet` (`PKTPROC UL`). Trims any trailing Ethernet padding
    using the IPv4 `totalLen` field. Requires 1600 B `g_net_tx_buf`.
    Returns `(1 <<< 63) | ipTotLen`, or `0` on invalid EtherType/version/IHL/length. -/
@[export silo_modem_rmnet_eth_to_l3]
def rmnetEthToL3 (ethLen32 : UInt32) : BaseIO UInt64 := do
  let elen := ethLen32.toUInt64
  if elen < ethHdrLen + ipv4MinHdrLen || elen > ethMaxFrameLen then return 0
  let etype ← txReadU16BE 12
  let verIhl ← txReadByte 14
  let ipTot ← txReadU16BE 16
  let l3Len := rmnetEthToL3Check elen etype verIhl ipTot
  if l3Len == 0 then return 0
  txShiftLeft14Loop 0 l3Len
  return okBit ||| l3Len

/-- Wrap a raw Layer-3 IPv4 packet from `rx_buf[0..l3Len-1]` (e.g. `RAW_RXQ` / `PKTPROC DL`)
    with a synthetic 14-byte Ethernet II (`0x0800`) header (`dst=02:00:00:51:10:01`,
    `src=02:00:00:54:00:01`) into `tx_buf[0..14+ipTotLen-1]` for zero-change reuse of
    `SiloWifiNet` / `SiloBeeperHttp` / `SiloSipPhone` L2 parsers. Requires 1600 B staging buffers.
    Returns `(1 <<< 63) | (14 + ipTotLen)`, or `0` on invalid IPv4 version/IHL/length. -/
@[export silo_modem_rmnet_l3_to_eth]
def rmnetL3ToEth (l3Len32 : UInt32) : BaseIO UInt64 := do
  let rlen := l3Len32.toUInt64
  if rlen < ipv4MinHdrLen || rlen > dlMaxPktSize then return 0
  let verIhl ← rxByte 0
  let ipTot ← rxReadU16BE 2
  let ethLen := rmnetL3ToEthCheck rlen verIhl ipTot
  if ethLen == 0 then return 0
  let l3Trim := ethLen - ethHdrLen
  txWriteMac 0 rmnetDstMacHi16 rmnetDstMacLo32
  txWriteMac 6 rmnetSrcMacHi16 rmnetSrcMacLo32
  txWriteU16BE 12 ethTypeIpv4
  copyRxToTxAt14Loop 0 l3Trim
  return okBit ||| ethLen

/-! ## 7. Kernel-Checked `decide` Proof Bundles (4 Suites) -/

set_option maxRecDepth 32768

/-- Proof 1: Extended `EXYNOS_CH_EX_ID_PDP_0..30` (`181..211`) and legacy PDP channel mapping. -/
theorem pktproc_rmnet_channel_ids_verified :
    cidToRmnetCh 1 true == 181 &&
    cidToRmnetCh 2 true == 182 &&
    cidToRmnetCh 31 true == 211 &&
    cidToRmnetCh 1 false == 1 &&
    cidToRmnetCh 0 true == 0 &&
    cidToRmnetCh 32 true == 0 := by
  decide

/-- Proof 2: All 4 DL desc/buff rings and both UL desc/buff rings fit strictly inside GB 3
    `[0xE8000000, 0xEA000000)` with zero overlap between info, desc, and buff regions. -/
theorem pktproc_gb3_memory_cage_disjoint_verified :
    pktprocDlApBase == 0xE8000000 &&
    pktprocUlApBase == pktprocDlApBase + pktprocDlSize &&
    pktprocCageEnd  == pktprocUlApBase + pktprocUlSize &&
    pktprocCageEnd  == 0xEA000000 &&
    -- DL info `[0xE8000000, 0xE8001000)` < DL desc Q0..Q3 `[0xE8001000, 0xE8021000)`
    dlDescApAddr 0 0 == 0xE8001000 &&
    dlDescApAddr 0 2047 + dlDescSize == dlDescApAddr 1 0 &&
    dlDescApAddr 1 2047 + dlDescSize == dlDescApAddr 2 0 &&
    dlDescApAddr 2 2047 + dlDescSize == dlDescApAddr 3 0 &&
    dlDescApAddr 3 2047 + dlDescSize == 0xE8021000 &&
    -- DL desc ends strictly below DL buff Q0 (`0xE8100000`), and DL buff Q0..Q3 stay < `0xE9C00000`
    dlBuffApAddr 0 0 == 0xE8100000 &&
    dlBuffApAddr 0 2047 + dlSlotSize <= dlBuffApAddr 1 0 &&
    dlBuffApAddr 1 2047 + dlSlotSize <= dlBuffApAddr 2 0 &&
    dlBuffApAddr 2 2047 + dlSlotSize <= dlBuffApAddr 3 0 &&
    dlBuffApAddr 3 2047 + dlSlotSize <= pktprocUlApBase &&
    -- UL desc Q0..Q1 `[0xE9C01000, 0xE9C15A00)` < UL buff Q0 `[0xE9C90000..)` < UL buff Q1 `[..0xEA000000)`
    ulDescApAddr 0 0 == 0xE9C01000 &&
    ulDescApAddr 0 (ulQ0NumDesc - 1) + ulDescSize == ulDescApAddr 1 0 &&
    ulDescApAddr 1 (ulQ1NumDesc - 1) + ulDescSize == 0xE9C15A00 &&
    ulDescApAddr 1 (ulQ1NumDesc - 1) + ulDescSize < ulBuffApAddr 0 0 &&
    ulBuffApAddr 0 0 == 0xE9C90000 &&
    ulBuffApAddr 0 (ulQ0NumDesc - 1) + ulQ0SlotSize == ulBuffApAddr 1 0 &&
    ulBuffApAddr 1 0 == 0xE9E48000 &&
    ulBuffApAddr 1 (ulQ1NumDesc - 1) + ulQ1SlotSize == pktprocCageEnd := by
  decide

/-- Proof 3: Exact UL 32-byte (`pktproc_desc_ul`) & DL 16-byte (`pktproc_desc_sktbuf`) bitfields. -/
theorem pktproc_ul_dl_descriptor_packing_verified :
    ulDescWord0 38 1 == 114 &&
    ulDescWord0 38 0 == 38 &&
    ulDescWord4 0 == 1 &&
    ulDescWord4 1 == 0 &&
    ulDescWord5 181 == 0x0000B500 &&
    ulSktbufCpAddr 0 7 == (0x21C90000 : UInt64) + ((7 : UInt64) <<< 10) &&
    ulSktbufCpAddr 1 7 == (0x21E48000 : UInt64) + ((7 : UInt64) <<< 11) &&
    dlDescWord1 0 == 0x00008000 &&
    dlDescWord1 1 == 0 &&
    dlDescWord1 2047 == 0x00000800 := by
  decide

/-- Proof 4: Canonical 38-byte raw IPv4 + ICMP `"SILO-5G-NR"` ping RFC 1071 checksum round-trip. -/
theorem rmnet_rfc1071_ipv4_icmp_checksum_verified :
    let ipCsum := ipv4HdrCsumPure rmnetIcmpPingLen icmpSiloId 0x4000 ipv4DefaultTtl ipv4ProtoIcmp 0x0A000002 0x01010101
    let ipVerify := rfc1071Fold ((0x4500 : UInt64) + rmnetIcmpPingLen + icmpSiloId + 0x4000 + 0x4001 + ipCsum +
                                 0x0A00 + 0x0002 + 0x0101 + 0x0101)
    let reqCsum := icmp5gPingCsumPure icmpTypeRequest 1
    let reqVerify := rfc1071Fold ((0x0800 : UInt64) + reqCsum + icmpSiloId + 1 +
                                  0x5349 + 0x4C4F + 0x2D35 + 0x472D + 0x4E52)
    let repCsum := icmp5gPingCsumPure icmpTypeReply 1
    let repVerify := rfc1071Fold ((0x0000 : UInt64) + repCsum + icmpSiloId + 1 +
                                  0x5349 + 0x4C4F + 0x2D35 + 0x472D + 0x4E52)
    rmnetIcmpPingLen == 38 &&
    rmnetDnsExampleLen == 57 &&
    rmnetDnsOneOneLen == 61 &&
    ipVerify == 0 && reqVerify == 0 && repVerify == 0 && reqCsum != repCsum := by
  decide

/-- Proof 5: `rmnet16` (`cid=17 -> ch=197`) mapping and L2 <-> L3 IPv4 framing bounds & rejection checks. -/
theorem rmnet_l2_l3_framing_verified :
    cidToRmnetCh 17 true == 197 &&
    ethHdrLen == 14 &&
    ethHdrLen + rmnetMaxIpv4Len == ethMaxFrameLen &&
    rmnetEthToL3Check 54 0x0800 0x45 40 == 40 &&
    rmnetEthToL3Check 60 0x0800 0x45 40 == 40 &&   -- trims trailing 6 B L2 pad
    rmnetEthToL3Check 1514 0x0800 0x45 1500 == 1500 &&
    rmnetEthToL3Check 33 0x0800 0x45 20 == 0 &&
    rmnetEthToL3Check 54 0x0806 0x45 40 == 0 &&    -- rejects ARP
    rmnetEthToL3Check 54 0x0800 0x60 40 == 0 &&    -- rejects IPv6
    rmnetEthToL3Check 54 0x0800 0x44 40 == 0 &&    -- rejects IHL < 5
    rmnetEthToL3Check 54 0x0800 0x45 41 == 0 &&    -- rejects truncated IPv4
    rmnetEthToL3Check 1518 0x0800 0x45 1505 == 0 &&
    rmnetL3ToEthCheck 20 0x45 20 == 34 &&
    rmnetL3ToEthCheck 38 0x45 38 == 52 &&
    rmnetL3ToEthCheck 1500 0x45 1500 == 1514 &&
    rmnetL3ToEthCheck 1584 0x45 1500 == 1514 &&    -- trims trailing L3 pad
    rmnetL3ToEthCheck 19 0x45 19 == 0 &&
    rmnetL3ToEthCheck 40 0x60 40 == 0 &&           -- rejects IPv6
    rmnetL3ToEthCheck 40 0x44 40 == 0 &&           -- rejects IHL < 5
    rmnetL3ToEthCheck 40 0x45 41 == 0 &&           -- rejects truncated IPv4
    rmnetL3ToEthCheck 1505 0x45 1505 == 0 := by    -- exceeds 1518 B Eth max
  decide

end SiloModemPktProc
