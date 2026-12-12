/-! # SiloNet — Pure Lean 4 Networking Stack (IPv4 / ICMP / UDP / TCP over `SNT1` USB-C Tunnel) + Safe Tensor G4 PCIe Wi-Fi / 5G Modem Power-Domain Probe

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`, zero Linux).
Transport:
  - Immediate live data plane: `SNT1` (`0x53 0x4E`, `"SN"`) framing multiplexed cleanly
    over the active High-Speed USB-C Bulk gadget (`18d1:5110`, `EP1 OUT 0x01`, `EP1 IN 0x81`),
    strictly disjoint from single-byte ASCII commands (`'F'`, `'P'`, `'U'`, `'B'`, `'H'`)
    and Beeper `SBP1` (`0xBE 0x50`).
  - Untethered silicon readiness: Safe, read-only power-domain & S2MPU v9 probe for
    PCIe 0 (Samsung Exynos 5400 5G Modem, `pcie_0@0x12100000`, `PMU_ALIVE + 0x3EC4`) and
    PCIe 1 (Broadcom BCM4390 Wi-Fi 7, `pcie_1@0x13120000`, `PMU_ALIVE + 0x3EC8`), verified
    verbatim against AOSP `android-gs-caimito-6.1-android16` (`zumapro-pm-domains.dtsi`,
    `zumapro-pcie.dtsi`, `flexpmu_cal_local_zuma.h`, `pcie-exynos-rc.c`, `zuma-s2mpu.dtsi`).

Freestanding ARM64 EL2 invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` runtime symbols, zero heap allocations,
    zero modifications to `include/lean/lean.h` (all arithmetic in `UInt64`, verified
    by freestanding `ld.lld --gc-sections` link test!).
  - Reuses existing `el2_hw_read32` MMIO extern plus 3 tiny bounds-checked byte accessors
    (`el2_net_rx_read8`, `el2_net_tx_write8`, `el2_net_tx_read8`) over 512-byte static
    RX/TX staging buffers.
  - Kernel-checked `decide` proofs for:
      1. RFC 1071 Internet Checksum (standard IPv4 header vector `0xB861` & verification `0x0000`).
      2. ICMP Echo Request -> Echo Reply round-trip (IPv4 src/dst swap, type `8 -> 0`,
         valid recomputed IPv4 & ICMP checksums, ID/Seq preservation).
      3. UDP header packing (`silo_net_build_udp_hdr`) & RFC 768 pseudo-header checksum
         (including `0x0000 -> 0xFFFF` zero-checksum rule).
      4. TCP pseudo-header checksum & header packing (`SYN -> RST+ACK` probe).
      5. CRC-16-CCITT standard test vector (`"123456789"` -> `0x29B1`), `SNT1` (`0x53 0x4E`)
         magic disjointness from ASCII console & `SBP1`, and header round-trip.
      6. Non-destructive PCIe probe safety: every probed MMIO address sits strictly inside
         `PMU_ALIVE` or always-on S2MPU v9 blocks and NEVER touches PCIe ELBI/DBI/PHY space.
-/

namespace SiloNet

/-! ## 1. Narrow Extern Boundaries (implemented in `pixel_main.c`) -/

/-- Manifest-checked 32-bit MMIO read (already implemented in `pixel_main.c`). -/
@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

/-- Read byte `idx` (`0..511`) from the incoming `SNT1` USB Bulk OUT staging buffer. -/
@[extern "el2_net_rx_read8"]
opaque netRxRead8 (idx : UInt32) : BaseIO UInt32

/-- Write byte `val & 0xFF` at `idx` (`0..511`) into the outgoing `SNT1` USB Bulk IN staging buffer. -/
@[extern "el2_net_tx_write8"]
opaque netTxWrite8 (idx val : UInt32) : BaseIO Unit

/-- Read byte `idx` (`0..511`) from the outgoing `SNT1` USB Bulk IN staging buffer (for TX CRC-16). -/
@[extern "el2_net_tx_read8"]
opaque netTxRead8 (idx : UInt32) : BaseIO UInt32

/-! ## 2. Protocol & Hardware Constants -/

-- Default Silo USB-C IPv4 tunnel addresses (10.51.10.0/24; 51.10 matches USB PID 0x5110)
def hostIpv4Default   : UInt64 := 0x0A330A01 -- 10.51.10.1 (Mac host)
def deviceIpv4Default : UInt64 := 0x0A330A02 -- 10.51.10.2 (Pixel 9 Pro XL Silo EL2)

-- SNT1 USB-C Network Frame constants (magic "SN" = 0x53 0x4E)
def snt1Magic0        : UInt64 := 0x53 -- 'S'
def snt1Magic1        : UInt64 := 0x4E -- 'N'
def snt1HeaderLen     : UInt64 := 8
def snt1MaxPayloadLen : UInt64 := 504  -- 8 + 504 = 512 B (1 USB 2.0 HS Bulk packet)
def snt1MaxFrameLen   : UInt64 := 512

-- SNT1 frame types
def snt1TypeIpv4      : UInt64 := 1 -- Raw IPv4 packet (ICMP/UDP/TCP)
def snt1TypeHelloReq  : UInt64 := 2 -- Mac -> Silo link + PCIe status query
def snt1TypeHelloAck  : UInt64 := 3 -- Silo -> Mac 16-byte link + PCIe probe reply
def snt1TypeError     : UInt64 := 4 -- Silo -> Mac error status

-- IPv4 / ICMP / UDP / TCP protocol constants
def ipProtoIcmp       : UInt64 := 1
def ipProtoTcp        : UInt64 := 6
def ipProtoUdp        : UInt64 := 17
def ipv4MinHdrLen     : UInt64 := 20
def icmpHdrLen        : UInt64 := 8
def udpHdrLen         : UInt64 := 8
def tcpMinHdrLen      : UInt64 := 20
def icmpTypeEchoReply : UInt64 := 0
def icmpTypeEchoReq   : UInt64 := 8
def ipv4DefaultTtl    : UInt64 := 64
def tcpFlagFin        : UInt64 := 0x01
def tcpFlagSyn        : UInt64 := 0x02
def tcpFlagRst        : UInt64 := 0x04
def tcpFlagPsh        : UInt64 := 0x08
def tcpFlagAck        : UInt64 := 0x10

-- Track 2A: RFC 1035 DNS Client & Active TCP / HTTP/1.1 GET Client constants
def dnsServerIpv4     : UInt64 := 0x01010101 -- 1.1.1.1 (proxied by Mac NAT gateway)
def dnsSrcPort        : UInt64 := 53051      -- Ephemeral client UDP port for DNS
def dnsDstPort        : UInt64 := 53         -- Standard DNS UDP port
def dnsHdrLen         : UInt64 := 12
def dnsTypeA          : UInt64 := 1
def dnsClassIn        : UInt64 := 1
def tcpMssOptionWord  : UInt64 := 0x020401CC -- TCP Option Kind=2, Len=4, MSS=460 (fits 1 SNT1 frame!)
def tcpStateClosed    : UInt64 := 0
def tcpStateSynSent   : UInt64 := 1
def tcpStateEstab     : UInt64 := 2
def tcpStateFinWait   : UInt64 := 3
def tcpStateDone      : UInt64 := 4

-- Status / error codes (bit 63 = 1 on success, bit 63 = 0 on error)
def okBit             : UInt64 := (1 : UInt64) <<< 63
def errBadMagic       : UInt64 := 1
def errBadFrameType   : UInt64 := 2
def errBadFrameLen    : UInt64 := 3
def errBadCrc         : UInt64 := 4
def errBadIpVerIhl    : UInt64 := 5
def errBadIpLen       : UInt64 := 6
def errBadIpCsum      : UInt64 := 7
def errBadProto       : UInt64 := 8
def errBadL4Hdr       : UInt64 := 9
def errBadL4Csum      : UInt64 := 10

-- Tensor G4 (zumapro) PMU_ALIVE & S2MPU v9 verified physical addresses
-- Verified verbatim from AOSP android-gs-caimito-6.1-android16:
--   zumapro.dtsi, zumapro-pm-domains.dtsi, zumapro-pcie.dtsi,
--   flexpmu_cal_local_zuma.h, pcie-exynos-common.h, zuma-s2mpu.dtsi
def pmuAliveBase      : UInt64 := 0x15460000
def pmuHsi0Status     : UInt64 := 0x15462A84 -- pd_hsi0@15462A80 + 0x04 (USB-C), bit 0 = ON
def pmuHsi1Status     : UInt64 := 0x15462B04 -- pd_hsi1@15462B00 + 0x04 (PCIe0 Modem), bit 0 = ON
def pmuPcie0PhyCtrl   : UInt64 := 0x15463EC4 -- pcie_0@12100000 pmu-offset=0x3EC4, bit 0: 0=ISOL, 1=BYPASS
def pmuPcie1PhyCtrl   : UInt64 := 0x15463EC8 -- pcie_1@13120000 pmu-offset=0x3EC8, bit 0: 0=ISOL, 1=BYPASS
def s2mpuHsi1Base     : UInt64 := 0x12090000 -- s2mpu_s0_hsi1 (PCIe0 Exynos 5400 5G Modem, always-on)
def s2mpuHsi2Base     : UInt64 := 0x131F0000 -- s2mpu_s0_hsi2 (UFS + PCIe1 BCM4390 Wi-Fi 7, always-on)
def s2mpuRegProtEn    : UInt64 := 0x0050     -- REG_NS_V9_CTRL_PROT_EN_PER_VID_SET
def s2mpuRegVersion   : UInt64 := 0x0060     -- REG_NS_VERSION (0x9000xxxx = S2MPU v9)
def pcie0ElbiBase     : UInt64 := 0x12100000 -- Exynos 5400 Modem PCIe 0 ELBI (DO NOT TOUCH while isolated!)
def pcie1ElbiBase     : UInt64 := 0x13120000 -- BCM4390 Wi-Fi 7 PCIe 1 ELBI (DO NOT TOUCH while isolated!)

/-! ## 3. CRC-16-CCITT (Poly `0x1021`, Init `0xFFFF`, Zero-Table Division-Free) -/

def crc16Init       : UInt64 := 0xFFFF
def crc16Poly       : UInt64 := 0x1021
/-- Precomputed CRC-16-CCITT after feeding `SNT1` magic bytes `[0x53, 0x4E]` (proved equal by `decide`). -/
def crc16AfterMagic : UInt64 := 0xEFE9

@[inline]
def crc16Bit (crc : UInt64) : UInt64 :=
  if (crc &&& 0x8000) != 0 then
    ((crc <<< 1) ^^^ crc16Poly) &&& 0xFFFF
  else
    (crc <<< 1) &&& 0xFFFF

/-- Update CRC-16-CCITT with one byte (`byte & 0xFF`). Straight-line 8-bit unroll. -/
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

@[export silo_net_crc16_byte]
def crc16ByteExport (crc byte : UInt32) : UInt32 :=
  (crc16Byte crc.toUInt64 byte.toUInt64).toUInt32

def crc16HeaderPrefix (frameType seq payloadLen : UInt64) : UInt64 :=
  let c2 := crc16Byte crc16AfterMagic (frameType &&& 0xFF)
  let c3 := crc16Byte c2 (seq &&& 0xFF)
  let c4 := crc16Byte c3 (payloadLen &&& 0xFF)
  crc16Byte c4 ((payloadLen >>> 8) &&& 0xFF)

/-! ## 4. Pure-Lean RFC 1071 Internet Checksum, IPv4, ICMP, UDP & TCP Builders -/

/-- Add both 16-bit halves of a big-endian 32-bit word (`w & 0xFFFFFFFF`) into a 64-bit accumulator. -/
@[inline]
def rfc1071AddWord32 (acc w : UInt64) : UInt64 :=
  acc + ((w >>> 16) &&& 0xFFFF) + (w &&& 0xFFFF)

/-- Fold one's-complement sum into 16 bits with end-around carry (two folds handle any <= 64 KiB packet). -/
@[inline]
def rfc1071Fold (sum : UInt64) : UInt64 :=
  let s1 : UInt64 := (sum &&& (0xFFFF : UInt64)) + (sum >>> (16 : UInt64))
  (s1 &&& (0xFFFF : UInt64)) + (s1 >>> (16 : UInt64))

/-- Complete RFC 1071 checksum: fold carries and bitwise-invert low 16 bits. -/
@[inline]
def rfc1071Finish (sum : UInt64) : UInt64 :=
  (rfc1071Fold sum ^^^ 0xFFFF) &&& 0xFFFF

/-- Pure RFC 1071 IPv4 header checksum over 5 big-endian 32-bit header words (`w0..w4`).
    Automatically masks out the existing checksum halfword (`w2[15:0]`). -/
def ipv4HeaderChecksum (w0 w1 w2 w3 w4 : UInt64) : UInt64 :=
  let s0 := rfc1071AddWord32 0 w0
  let s1 := rfc1071AddWord32 s0 w1
  let s2 := rfc1071AddWord32 s1 (w2 &&& 0xFFFF0000)
  let s3 := rfc1071AddWord32 s2 w3
  let s4 := rfc1071AddWord32 s3 w4
  rfc1071Finish s4

@[export silo_net_ipv4_checksum]
def ipv4HeaderChecksumExport (w0 w1 w2 w3 w4 : UInt32) : UInt32 :=
  (ipv4HeaderChecksum w0.toUInt64 w1.toUInt64 w2.toUInt64 w3.toUInt64 w4.toUInt64).toUInt32

/-- Verify RFC 1071 checksum over a complete 20-byte IPv4 header (including its checksum field).
    Returns `true` iff the folded one's-complement complement is `0x0000`. -/
def ipv4VerifyHeaderChecksum (w0 w1 w2 w3 w4 : UInt64) : Bool :=
  let s0 := rfc1071AddWord32 0 w0
  let s1 := rfc1071AddWord32 s0 w1
  let s2 := rfc1071AddWord32 s1 w2
  let s3 := rfc1071AddWord32 s2 w3
  let s4 := rfc1071AddWord32 s3 w4
  rfc1071Finish s4 == 0

/-- IPv4 pseudo-header accumulator for UDP (proto=17) or TCP (proto=6). -/
@[inline]
def ipv4PseudoHeaderSum (srcIp dstIp proto l4Len : UInt64) : UInt64 :=
  let s0 := rfc1071AddWord32 0 srcIp
  let s1 := rfc1071AddWord32 s0 dstIp
  s1 + (proto &&& 0xFF) + (l4Len &&& 0xFFFF)

/-- Pure RFC 768 UDP checksum over IPv4 pseudo-header + UDP header + pre-summed payload.
    Per RFC 768, a computed checksum of `0x0000` is transmitted as `0xFFFF`. -/
def udpChecksumPure (srcIp dstIp srcPort dstPort udpLen payloadSum : UInt64) : UInt64 :=
  let pseudo := ipv4PseudoHeaderSum srcIp dstIp ipProtoUdp udpLen
  let hdrSum := (srcPort &&& 0xFFFF) + (dstPort &&& 0xFFFF) + (udpLen &&& 0xFFFF)
  let csum   := rfc1071Finish (pseudo + hdrSum + payloadSum)
  if csum == 0 then 0xFFFF else csum

@[export silo_net_udp_checksum]
def udpChecksumExport (srcIp dstIp srcPort dstPort udpLen payloadSum : UInt32) : UInt32 :=
  (udpChecksumPure srcIp.toUInt64 dstIp.toUInt64 srcPort.toUInt64
                   dstPort.toUInt64 udpLen.toUInt64 payloadSum.toUInt64).toUInt32

/-- Pack an 8-byte RFC 768 UDP header into a single `UInt64` in **wire-byte order**:
      byte 0 `[7:0]`   = `srcPort[15:8]`,  byte 1 `[15:8]`  = `srcPort[7:0]`
      byte 2 `[23:16]` = `dstPort[15:8]`,  byte 3 `[31:24]` = `dstPort[7:0]`
      byte 4 `[39:32]` = `udpLen[15:8]`,   byte 5 `[47:40]` = `udpLen[7:0]`
      byte 6 `[55:48]` = `checksum[15:8]`, byte 7 `[63:56]` = `checksum[7:0]`
    Pushing `(hdr >> (i * 8)) & 0xFF` for `i = 0..7` emits exact big-endian network bytes. -/
def buildUdpHdr (srcPort dstPort udpLen checksum : UInt64) : UInt64 :=
  let b0 := (srcPort  >>> 8) &&& 0xFF
  let b1 := srcPort          &&& 0xFF
  let b2 := (dstPort  >>> 8) &&& 0xFF
  let b3 := dstPort          &&& 0xFF
  let b4 := (udpLen   >>> 8) &&& 0xFF
  let b5 := udpLen           &&& 0xFF
  let b6 := (checksum >>> 8) &&& 0xFF
  let b7 := checksum         &&& 0xFF
  b0 ||| (b1 <<< 8) ||| (b2 <<< 16) ||| (b3 <<< 24) |||
  (b4 <<< 32) ||| (b5 <<< 40) ||| (b6 <<< 48) ||| (b7 <<< 56)

@[export silo_net_build_udp_hdr]
def buildUdpHdrExport (srcPort dstPort udpLen checksum : UInt32) : UInt64 :=
  buildUdpHdr srcPort.toUInt64 dstPort.toUInt64 udpLen.toUInt64 checksum.toUInt64

/-- Unpack big-endian 16-bit field at wire byte offset `byteOff ∈ {0,2,4,6}` from a wire-order `UInt64`. -/
def unpackWireU16 (word : UInt64) (byteOff : UInt64) : UInt64 :=
  let hi := (word >>> (byteOff <<< 3)) &&& 0xFF
  let lo := (word >>> ((byteOff + 1) <<< 3)) &&& 0xFF
  (hi <<< 8) ||| lo

/-- Pure ICMP checksum over `(type, code, idSeq, payloadSum)`. -/
def icmpChecksumPure (icmpType icmpCode idSeq payloadSum : UInt64) : UInt64 :=
  let typeCode := ((icmpType &&& 0xFF) <<< 8) ||| (icmpCode &&& 0xFF)
  rfc1071Finish (typeCode + rfc1071AddWord32 payloadSum idSeq)

/-- Pure ICMP Echo Request (`type=8, code=0`) -> Echo Reply (`type=0, code=0`) checksum builder.
    Given `reqTypeCode = (type << 8) | code`, `idSeq = (id << 16) | seq`, and `payloadSum`
    (one's-complement sum of payload 16-bit words), returns:
      - `(1 << 63) | (replyCsum << 32) | idSeq` if valid Echo Request (`type=8, code=0`),
      - `0` otherwise. -/
def icmpBuildEchoReplyPure (reqTypeCode idSeq payloadSum : UInt64) : UInt64 :=
  if reqTypeCode != (icmpTypeEchoReq <<< 8) then 0
  else
    let replyCsum := rfc1071Finish (rfc1071AddWord32 payloadSum idSeq)
    okBit ||| (replyCsum <<< 32) ||| (idSeq &&& 0xFFFFFFFF)

/-- Pure TCP checksum (RFC 9293) over IPv4 pseudo-header + 5 TCP header words (checksum cleared) + payload sum. -/
def tcpChecksumPure (srcIp dstIp tcpLen w0 w1 w2 w3 w4 payloadSum : UInt64) : UInt64 :=
  let pseudo := ipv4PseudoHeaderSum srcIp dstIp ipProtoTcp tcpLen
  let s0 := rfc1071AddWord32 pseudo w0
  let s1 := rfc1071AddWord32 s0 w1
  let s2 := rfc1071AddWord32 s1 w2
  let s3 := rfc1071AddWord32 s2 w3
  let s4 := rfc1071AddWord32 s3 (w4 &&& 0x0000FFFF) -- w4[31:16]=checksum, w4[15:0]=urgPtr
  rfc1071Finish (s4 + payloadSum)

@[export silo_net_tcp_checksum]
def tcpChecksumExport (srcIp dstIp tcpLen w0 w1 w2 w3 w4 payloadSum : UInt32) : UInt32 :=
  (tcpChecksumPure srcIp.toUInt64 dstIp.toUInt64 tcpLen.toUInt64
                   w0.toUInt64 w1.toUInt64 w2.toUInt64 w3.toUInt64 w4.toUInt64
                   payloadSum.toUInt64).toUInt32

/-- Pack first 8 bytes of a TCP header (`srcPort`, `dstPort`, `seqNum`) into wire-order `UInt64`. -/
def buildTcpHdrW0 (srcPort dstPort seqNum : UInt64) : UInt64 :=
  let b0 := (srcPort >>> 8)  &&& 0xFF
  let b1 := srcPort          &&& 0xFF
  let b2 := (dstPort >>> 8)  &&& 0xFF
  let b3 := dstPort          &&& 0xFF
  let b4 := (seqNum  >>> 24) &&& 0xFF
  let b5 := (seqNum  >>> 16) &&& 0xFF
  let b6 := (seqNum  >>> 8)  &&& 0xFF
  let b7 := seqNum           &&& 0xFF
  b0 ||| (b1 <<< 8) ||| (b2 <<< 16) ||| (b3 <<< 24) |||
  (b4 <<< 32) ||| (b5 <<< 40) ||| (b6 <<< 48) ||| (b7 <<< 56)

@[export silo_net_build_tcp_hdr_w0]
def buildTcpHdrW0Export (srcPort dstPort seqNum : UInt32) : UInt64 :=
  buildTcpHdrW0 srcPort.toUInt64 dstPort.toUInt64 seqNum.toUInt64

/-! ## 5. `SNT1` (`0x53 0x4E`, `"SN"`) USB-C Network Frame Header Parser & Builder -/

/-- Build an 8-byte `SNT1` wire header packed into `UInt64` (byte 0 at `[7:0]` .. byte 7 at `[63:56]`):
      `[0]=0x53 'S' | [1]=0x4E 'N' | [2]=frameType | [3]=seq | [4..5]=payloadLen LE | [6..7]=crc16 LE` -/
def buildSnt1Hdr (frameType seq payloadLen crc16 : UInt64) : UInt64 :=
  snt1Magic0 |||
  (snt1Magic1 <<< 8) |||
  ((frameType &&& 0xFF) <<< 16) |||
  ((seq &&& 0xFF) <<< 24) |||
  ((payloadLen &&& 0xFFFF) <<< 32) |||
  ((crc16 &&& 0xFFFF) <<< 48)

@[export silo_net_build_snt1_hdr]
def buildSnt1HdrExport (frameType seq payloadLen crc16 : UInt32) : UInt64 :=
  buildSnt1Hdr frameType.toUInt64 seq.toUInt64 payloadLen.toUInt64 crc16.toUInt64

/-- Validate `frameType` and `payloadLen` invariants for an incoming `SNT1` frame. -/
def validSnt1TypeAndLen (frameType payloadLen : UInt64) : Bool :=
  if payloadLen > snt1MaxPayloadLen then false
  else if frameType == snt1TypeIpv4 then payloadLen >= ipv4MinHdrLen
  else if frameType == snt1TypeHelloReq then payloadLen == 0
  else if frameType == snt1TypeHelloAck then payloadLen == 16
  else if frameType == snt1TypeError then payloadLen == 4
  else false

/-- Parse an 8-byte `SNT1` wire header packed into `UInt64`.
    Returns:
      - On success: `(1 << 63) | (crc16 << 32) | (payloadLen << 16) | (seq << 8) | frameType`
      - On failure: error code `1..3` (bit 63 = 0). -/
def parseSnt1Hdr (hdrWord : UInt64) : UInt64 :=
  let m0   := hdrWord &&& 0xFF
  let m1   := (hdrWord >>> 8) &&& 0xFF
  let ftyp := (hdrWord >>> 16) &&& 0xFF
  let seq  := (hdrWord >>> 24) &&& 0xFF
  let plen := (hdrWord >>> 32) &&& 0xFFFF
  let crc  := (hdrWord >>> 48) &&& 0xFFFF
  if m0 != snt1Magic0 || m1 != snt1Magic1 then errBadMagic
  else if ftyp < snt1TypeIpv4 || ftyp > snt1TypeError then errBadFrameType
  else if !validSnt1TypeAndLen ftyp plen then errBadFrameLen
  else
    okBit |||
    (crc <<< 32) |||
    (plen <<< 16) |||
    (seq <<< 8) |||
    ftyp

@[export silo_net_parse_snt1_hdr]
def parseSnt1HdrExport (hdrWord : UInt64) : UInt64 :=
  parseSnt1Hdr hdrWord

/-! ## 6. Safe Non-Destructive Tensor G4 PCIe Wi-Fi (`BCM4390`) & 5G Modem (`Exynos 5400`) Probe -/

/-- Pure predicate proving an MMIO address is in our safe always-on `PMU_ALIVE` / S2MPU v9 probe set
    and strictly disjoint from powered-off PCIe 0 / PCIe 1 ELBI/DBI/PHY registers. -/
def isSafePcieProbeAddr (addr : UInt64) : Bool :=
  (addr &&& 3) == 0 &&
  (addr == pmuHsi0Status || addr == pmuHsi1Status ||
   addr == pmuPcie0PhyCtrl || addr == pmuPcie1PhyCtrl ||
   addr == (s2mpuHsi1Base + s2mpuRegProtEn) || addr == (s2mpuHsi1Base + s2mpuRegVersion) ||
   addr == (s2mpuHsi2Base + s2mpuRegProtEn) || addr == (s2mpuHsi2Base + s2mpuRegVersion))

/-- Pure helper checking if an address falls inside PCIe 0 (`zumapro-pcie.dtsi`:
    ELBI/SOC/PCS/UDBG/PHY/IA `0x12100000..0x12180000` + DBI `0x12400000..0x12781000`)
    or PCIe 1 (IA/ELBI/SOC/PCS/UDBG/PHY `0x13100000..0x13170000` + DBI `0x13400000..0x13781000`).
    Note: `s2mpu_s0_hsi2` (`0x131F0000`) sits safely outside PCIe 1 controller space. -/
def isPcieControllerMmio (addr : UInt64) : Bool :=
  (addr >= 0x12100000 && addr < 0x12180000) ||
  (addr >= 0x12400000 && addr < 0x12781000) ||
  (addr >= 0x13100000 && addr < 0x13170000) ||
  (addr >= 0x13400000 && addr < 0x13781000)

/-- Pack raw `PMU_ALIVE` + S2MPU v9 probe readings into a single self-describing 64-bit telemetry word:
      `[63:48]` = `0x534E` ("SN" valid probe tag)
      `[47:40]` = `HSI0_STATUS & 0xFF` (USB-C PD)
      `[39:32]` = `HSI1_STATUS & 0xFF` (PCIe0 Modem PD)
      `[31:24]` = `((pcie1Phy & 0xF) << 4) | (pcie0Phy & 0xF)` (PMU +0x3EC8 / +0x3EC4)
      `[23:16]` = `s2Hsi2Prot & 0xFF` (UFS + Wi-Fi S2MPU PROT_EN)
      `[15:8]`  = `s2Hsi1Prot & 0xFF` (5G Modem S2MPU PROT_EN; 0xFF = DENY ALL)
      `[7]`     = `modemDmaLocked` (`(s2Hsi1Prot & 0xFF) == 0xFF`)
      `[6]`     = `s2Hsi2V9` (`(s2Hsi2Ver & 0xFFFF0000) == 0x90000000`)
      `[5]`     = `s2Hsi1V9` (`(s2Hsi1Ver & 0xFFFF0000) == 0x90000000`)
      `[4]`     = `pcie1PhyBypass` (BCM4390 Wi-Fi PHY un-isolated)
      `[3]`     = `pcie0PhyBypass` (Exynos 5400 Modem PHY un-isolated)
      `[2]`     = `hsi2AlwaysOn` (HSI2 always-on fabric verified via S2MPU v9)
      `[1]`     = `hsi1PdOn` (`(hsi1St & 1) != 0`)
      `[0]`     = `hsi0PdOn` (`(hsi0St & 1) != 0`) -/
def packPcieProbeWord (hsi0St hsi1St pcie0Phy pcie1Phy s2Hsi1Ver s2Hsi1Prot s2Hsi2Ver s2Hsi2Prot : UInt64) : UInt64 :=
  let b0 : UInt64 := if (hsi0St &&& 1) != 0 then 0x01 else 0
  let b1 : UInt64 := if (hsi1St &&& 1) != 0 then 0x02 else 0
  let s2Hsi1Ok := (s2Hsi1Ver &&& 0xFFFF0000) == 0x90000000
  let s2Hsi2Ok := (s2Hsi2Ver &&& 0xFFFF0000) == 0x90000000
  let b2 : UInt64 := if s2Hsi2Ok then 0x04 else 0
  let b3 : UInt64 := if (pcie0Phy &&& 1) != 0 then 0x08 else 0
  let b4 : UInt64 := if (pcie1Phy &&& 1) != 0 then 0x10 else 0
  let b5 : UInt64 := if s2Hsi1Ok then 0x20 else 0
  let b6 : UInt64 := if s2Hsi2Ok then 0x40 else 0
  let b7 : UInt64 := if (s2Hsi1Prot &&& 0xFF) == 0xFF then 0x80 else 0
  let flags : UInt64 := b0 ||| b1 ||| b2 ||| b3 ||| b4 ||| b5 ||| b6 ||| b7
  let phyNibbles : UInt64 := ((pcie1Phy &&& 0xF) <<< 4) ||| (pcie0Phy &&& 0xF)
  ((0x534E : UInt64) <<< 48) |||
  ((hsi0St &&& 0xFF) <<< 40) |||
  ((hsi1St &&& 0xFF) <<< 32) |||
  (phyNibbles <<< 24) |||
  ((s2Hsi2Prot &&& 0xFF) <<< 16) |||
  ((s2Hsi1Prot &&& 0xFF) <<< 8) |||
  flags

/-- Safe, strictly read-only probe of Tensor G4 PCIe Wi-Fi (`BCM4390`, `pcie_1@0x13120000`)
    and 5G Modem (`Exynos 5400`, `pcie_0@0x12100000`) power domains, PHY isolation bits,
    and S2MPU v9 firewall status. NEVER reads or writes PCIe ELBI/DBI registers! -/
@[export silo_net_probe_pcie_pds]
def probePciePds : BaseIO UInt64 := do
  let hsi0St     ← hwRead32 pmuHsi0Status
  let hsi1St     ← hwRead32 pmuHsi1Status
  let pcie0Phy   ← hwRead32 pmuPcie0PhyCtrl
  let pcie1Phy   ← hwRead32 pmuPcie1PhyCtrl
  let s2Hsi1Ver  ← hwRead32 (s2mpuHsi1Base + s2mpuRegVersion)
  let s2Hsi1Prot ← hwRead32 (s2mpuHsi1Base + s2mpuRegProtEn)
  let s2Hsi2Ver  ← hwRead32 (s2mpuHsi2Base + s2mpuRegVersion)
  let s2Hsi2Prot ← hwRead32 (s2mpuHsi2Base + s2mpuRegProtEn)
  return packPcieProbeWord hsi0St.toUInt64 hsi1St.toUInt64 pcie0Phy.toUInt64 pcie1Phy.toUInt64
                           s2Hsi1Ver.toUInt64 s2Hsi1Prot.toUInt64 s2Hsi2Ver.toUInt64 s2Hsi2Prot.toUInt64

/-- Safety gate: returns `1` ONLY if PCIe channel `ch` (`0`=Modem `pcie_0`, `1`=Wi-Fi `pcie_1`)
    has BOTH its subsystem power domain ON AND its PMU PHY isolation released (`PCIE_PHY_BYPASS`). -/
def pcieElbiSafePure (probeWord ch : UInt64) : UInt64 :=
  if (probeWord >>> 48) != 0x534E then 0
  else if ch == 0 then
    if ((probeWord >>> 1) &&& 1) == 1 && ((probeWord >>> 3) &&& 1) == 1 then 1 else 0
  else if ch == 1 then
    if ((probeWord >>> 2) &&& 1) == 1 && ((probeWord >>> 4) &&& 1) == 1 then 1 else 0
  else 0

@[export silo_net_pcie_elbi_safe]
def pcieElbiSafeExport (probeWord : UInt64) (ch : UInt32) : UInt32 :=
  (pcieElbiSafePure probeWord ch.toUInt64).toUInt32

/-! ## 7. Zero-Allocation Buffer Helpers & Live IPv4 / ICMP / UDP / TCP Packet Handlers -/

@[inline]
private def rxByte (off : UInt64) : BaseIO UInt64 := do
  let b ← netRxRead8 off.toUInt32
  return b.toUInt64 &&& 0xFF

@[inline]
private def txByte (off val : UInt64) : BaseIO Unit :=
  netTxWrite8 off.toUInt32 (val &&& 0xFF).toUInt32

@[inline]
private def txReadByte (off : UInt64) : BaseIO UInt64 := do
  let b ← netTxRead8 off.toUInt32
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
  txWriteU16BE off (val >>> 16)
  txWriteU16BE (off + 2) val

private def txWriteU32LE (off val : UInt64) : BaseIO Unit := do
  txByte off val
  txByte (off + 1) (val >>> 8)
  txByte (off + 2) (val >>> 16)
  txByte (off + 3) (val >>> 24)

private def txWriteU64LE (off val : UInt64) : BaseIO Unit := do
  txWriteU32LE off val
  txWriteU32LE (off + 4) (val >>> 32)

/-- Compute RFC 1071 one's-complement sum over `rx_buf[pos .. pos+rem-1]`.
    Handles trailing odd byte by zero-padding low octet per RFC 1071 Section 4.1. -/
private partial def rxSumRangeLoop (pos rem acc : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return acc
  if rem == 1 then
    let b0 ← rxByte pos
    return acc + (b0 <<< 8)
  let w ← rxReadU16BE pos
  rxSumRangeLoop (pos + 2) (rem - 2) (acc + w)

/-- Copy `rem` bytes from `rx_buf[srcOff..]` to `tx_buf[dstOff..]` while accumulating RFC 1071 sum. -/
private partial def copyRxToTxAndSumLoop (srcOff dstOff rem acc : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return acc
  if rem == 1 then
    let b0 ← rxByte srcOff
    txByte dstOff b0
    return acc + (b0 <<< 8)
  let b0 ← rxByte srcOff
  let b1 ← rxByte (srcOff + 1)
  txByte dstOff b0
  txByte (dstOff + 1) b1
  copyRxToTxAndSumLoop (srcOff + 2) (dstOff + 2) (rem - 2) (acc + ((b0 <<< 8) ||| b1))

private partial def crcRxRangeLoop (pos stop crc : UInt64) : BaseIO UInt64 := do
  if pos >= stop then return crc
  let b ← rxByte pos
  crcRxRangeLoop (pos + 1) stop (crc16Byte crc b)

private partial def crcTxRangeLoop (pos stop crc : UInt64) : BaseIO UInt64 := do
  if pos >= stop then return crc
  let b ← txReadByte pos
  crcTxRangeLoop (pos + 1) stop (crc16Byte crc b)

/-- Write a clean 20-byte IPv4 reply header at `tx_buf[ipOff..ipOff+19]` with computed RFC 1071 checksum. -/
private def writeIpv4ReplyHeader (ipOff totalLen ipId proto srcIp dstIp : UInt64) : BaseIO Unit := do
  let w0 : UInt64 := 0x45000000 ||| (totalLen &&& 0xFFFF)
  let w1 : UInt64 := ((ipId &&& 0xFFFF) <<< 16) ||| 0x4000 -- DF flag set
  let w2NoCsum : UInt64 := (ipv4DefaultTtl <<< 24) ||| ((proto &&& 0xFF) <<< 16)
  let csum := ipv4HeaderChecksum w0 w1 w2NoCsum srcIp dstIp
  let w2 : UInt64 := w2NoCsum ||| csum
  txWriteU32BE ipOff w0
  txWriteU32BE (ipOff + 4) w1
  txWriteU32BE (ipOff + 8) w2
  txWriteU32BE (ipOff + 12) srcIp
  txWriteU32BE (ipOff + 16) dstIp

/-- Validate an IPv4 packet header in `rx_buf[ipOff .. ipOff+ipLen-1]`.
    Returns `(1 << 63) | (ihlBytes << 16) | proto` on success, or error code (bit 63 = 0). -/
private def validateIpv4Packet (ipOff ipLen : UInt64) : BaseIO UInt64 := do
  if ipLen < ipv4MinHdrLen || ipOff + ipLen > snt1MaxFrameLen then
    return errBadIpLen
  let vihl ← rxByte ipOff
  let ver := (vihl >>> 4) &&& 0xF
  let ihl := vihl &&& 0xF
  if ver != 4 || ihl < 5 then
    return errBadIpVerIhl
  let ihlBytes := ihl <<< 2
  if ihlBytes > ipLen then
    return errBadIpLen
  let totLen ← rxReadU16BE (ipOff + 2)
  if totLen != ipLen then
    return errBadIpLen
  let hdrSum ← rxSumRangeLoop ipOff ihlBytes 0
  if rfc1071Finish hdrSum != 0 then
    return errBadIpCsum
  let proto ← rxByte (ipOff + 9)
  return okBit ||| (ihlBytes <<< 16) ||| proto

/-- Core IPv4 + ICMP Echo Request (Ping) handler over `rx_buf`/`tx_buf`. -/
private def handleIcmpPingCore (ipOff ipLen : UInt64) : BaseIO UInt64 := do
  let v ← validateIpv4Packet ipOff ipLen
  if (v &&& okBit) == 0 then return v
  let proto := v &&& 0xFF
  let ihlBytes := (v >>> 16) &&& 0xFF
  if proto != ipProtoIcmp then return errBadProto
  let icmpLen := ipLen - ihlBytes
  if icmpLen < icmpHdrLen then return errBadL4Hdr
  let icmpOff := ipOff + ihlBytes
  let icmpType ← rxByte icmpOff
  let icmpCode ← rxByte (icmpOff + 1)
  if icmpType != icmpTypeEchoReq || icmpCode != 0 then
    return errBadL4Hdr
  let icmpSum ← rxSumRangeLoop icmpOff icmpLen 0
  if rfc1071Finish icmpSum != 0 then
    return errBadL4Csum
  let ipId   ← rxReadU16BE (ipOff + 4)
  let srcIp  ← rxReadU32BE (ipOff + 12)
  let dstIp  ← rxReadU32BE (ipOff + 16)
  let icmpId ← rxReadU16BE (icmpOff + 4)
  let icmpSq ← rxReadU16BE (icmpOff + 6)
  let replyIpLen := ipv4MinHdrLen + icmpLen
  let txIcmpOff  := ipOff + ipv4MinHdrLen
  let payLen     := icmpLen - icmpHdrLen
  let paySum ← copyRxToTxAndSumLoop (icmpOff + icmpHdrLen) (txIcmpOff + icmpHdrLen) payLen 0
  let idSeq  := (icmpId <<< 16) ||| icmpSq
  let replyCsum := icmpChecksumPure icmpTypeEchoReply 0 idSeq paySum
  writeIpv4ReplyHeader ipOff replyIpLen ipId ipProtoIcmp dstIp srcIp
  txByte txIcmpOff icmpTypeEchoReply
  txByte (txIcmpOff + 1) 0
  txWriteU16BE (txIcmpOff + 2) replyCsum
  txWriteU16BE (txIcmpOff + 4) icmpId
  txWriteU16BE (txIcmpOff + 6) icmpSq
  return okBit ||| (replyIpLen <<< 32) ||| idSeq

/-- Pure-Lean IPv4 + ICMP Echo Request (Ping) handler over `rx_buf`/`tx_buf`.
    Returns `(1 << 63) | (replyIpLen << 32) | (icmpId << 16) | icmpSeq` on success, or error code. -/
@[export silo_net_handle_icmp_ping]
def handleIcmpPing (ipOff ipLen : UInt32) : BaseIO UInt64 :=
  handleIcmpPingCore ipOff.toUInt64 ipLen.toUInt64

/-- Core IPv4 + UDP Echo handler over `rx_buf`/`tx_buf`. -/
private def handleUdpEchoCore (ipOff ipLen : UInt64) : BaseIO UInt64 := do
  let v ← validateIpv4Packet ipOff ipLen
  if (v &&& okBit) == 0 then return v
  let proto := v &&& 0xFF
  let ihlBytes := (v >>> 16) &&& 0xFF
  if proto != ipProtoUdp then return errBadProto
  let l4Avail := ipLen - ihlBytes
  if l4Avail < udpHdrLen then return errBadL4Hdr
  let udpOff := ipOff + ihlBytes
  let srcPort ← rxReadU16BE udpOff
  let dstPort ← rxReadU16BE (udpOff + 2)
  let udpLen  ← rxReadU16BE (udpOff + 4)
  let rxCsum  ← rxReadU16BE (udpOff + 6)
  if udpLen < udpHdrLen || udpLen > l4Avail then return errBadL4Hdr
  let ipId  ← rxReadU16BE (ipOff + 4)
  let srcIp ← rxReadU32BE (ipOff + 12)
  let dstIp ← rxReadU32BE (ipOff + 16)
  if rxCsum != 0 then
    let udpSegSum ← rxSumRangeLoop udpOff udpLen 0
    let pseudo := ipv4PseudoHeaderSum srcIp dstIp ipProtoUdp udpLen
    if rfc1071Finish (pseudo + udpSegSum) != 0 then
      return errBadL4Csum
  let replyIpLen := ipv4MinHdrLen + udpLen
  let txUdpOff   := ipOff + ipv4MinHdrLen
  let payLen     := udpLen - udpHdrLen
  let paySum ← copyRxToTxAndSumLoop (udpOff + udpHdrLen) (txUdpOff + udpHdrLen) payLen 0
  let replyCsum := udpChecksumPure dstIp srcIp dstPort srcPort udpLen paySum
  let udpHdrWord := buildUdpHdr dstPort srcPort udpLen replyCsum
  writeIpv4ReplyHeader ipOff replyIpLen ipId ipProtoUdp dstIp srcIp
  txWriteU64LE txUdpOff udpHdrWord
  return okBit ||| (replyIpLen <<< 32) ||| (dstPort <<< 16) ||| srcPort

/-- Pure-Lean IPv4 + UDP Echo handler over `rx_buf`/`tx_buf`.
    Returns `(1 << 63) | (replyIpLen << 32) | (rxDstPort << 16) | rxSrcPort`. -/
@[export silo_net_handle_udp_echo]
def handleUdpEcho (ipOff ipLen : UInt32) : BaseIO UInt64 :=
  handleUdpEchoCore ipOff.toUInt64 ipLen.toUInt64

/-- Core stateless IPv4 + TCP probe handler (`SYN -> RST+ACK`). -/
private def handleTcpProbeCore (ipOff ipLen : UInt64) : BaseIO UInt64 := do
  let v ← validateIpv4Packet ipOff ipLen
  if (v &&& okBit) == 0 then return v
  let proto := v &&& 0xFF
  let ihlBytes := (v >>> 16) &&& 0xFF
  if proto != ipProtoTcp then return errBadProto
  let tcpLen := ipLen - ihlBytes
  if tcpLen < tcpMinHdrLen then return errBadL4Hdr
  let tcpOff := ipOff + ihlBytes
  let ipId  ← rxReadU16BE (ipOff + 4)
  let srcIp ← rxReadU32BE (ipOff + 12)
  let dstIp ← rxReadU32BE (ipOff + 16)
  let tcpSegSum ← rxSumRangeLoop tcpOff tcpLen 0
  let pseudo := ipv4PseudoHeaderSum srcIp dstIp ipProtoTcp tcpLen
  if rfc1071Finish (pseudo + tcpSegSum) != 0 then
    return errBadL4Csum
  let srcPort ← rxReadU16BE tcpOff
  let dstPort ← rxReadU16BE (tcpOff + 2)
  let rxSeq   ← rxReadU32BE (tcpOff + 4)
  let flags   ← rxByte (tcpOff + 13)
  if (flags &&& tcpFlagRst) != 0 then return errBadL4Hdr
  let ackNum := if (flags &&& tcpFlagSyn) != 0 || (flags &&& tcpFlagFin) != 0 then
    (rxSeq + 1) &&& 0xFFFFFFFF
  else
    rxSeq
  let w0 : UInt64 := (dstPort <<< 16) ||| srcPort
  let w1 : UInt64 := 0
  let w2 : UInt64 := ackNum
  let w3 : UInt64 := ((0x50 : UInt64) <<< 24) ||| ((tcpFlagRst ||| tcpFlagAck) <<< 16)
  let csum := tcpChecksumPure dstIp srcIp tcpMinHdrLen w0 w1 w2 w3 0 0
  let w4 : UInt64 := csum <<< 16
  let replyIpLen : UInt64 := ipv4MinHdrLen + tcpMinHdrLen
  let txTcpOff   := ipOff + ipv4MinHdrLen
  writeIpv4ReplyHeader ipOff replyIpLen ipId ipProtoTcp dstIp srcIp
  txWriteU32BE txTcpOff w0
  txWriteU32BE (txTcpOff + 4) w1
  txWriteU32BE (txTcpOff + 8) w2
  txWriteU32BE (txTcpOff + 12) w3
  txWriteU32BE (txTcpOff + 16) w4
  return okBit ||| (replyIpLen <<< 32) ||| (dstPort <<< 16) ||| srcPort

/-- Stateless IPv4 + TCP probe handler (`SYN -> RST+ACK`).
    Returns `(1 << 63) | (40 << 32) | (rxDstPort << 16) | rxSrcPort`. -/
@[export silo_net_handle_tcp_probe]
def handleTcpProbe (ipOff ipLen : UInt32) : BaseIO UInt64 :=
  handleTcpProbeCore ipOff.toUInt64 ipLen.toUInt64

/-- Finalize an outgoing `SNT1` reply in `tx_buf[0 .. 8+payloadLen-1]` with exact CRC-16-CCITT. -/
private def finalizeTxSnt1Frame (frameType seq payloadLen : UInt64) : BaseIO UInt64 := do
  let c0 := crc16HeaderPrefix frameType seq payloadLen
  let crc ← crcTxRangeLoop snt1HeaderLen (snt1HeaderLen + payloadLen) c0
  let hdr := buildSnt1Hdr frameType seq payloadLen crc
  txWriteU64LE 0 hdr
  return snt1HeaderLen + payloadLen

/-- End-to-end pure-Lean `SNT1` USB-C network frame handler!
    Validates `rx_buf[0 .. frameLen-1]` (`"SN"` magic, type, length, full CRC-16-CCITT):
      - `SNT1_TYPE_HELLO_REQ (2)`: writes 24-byte `SNT1_TYPE_HELLO_ACK (3)` containing
        `deviceIp (10.51.10.2)` + `hostIp (10.51.10.1)` + live `silo_net_probe_pcie_pds()` word!
      - `SNT1_TYPE_IPV4 (1)`: dispatches ICMP Ping (`1`), UDP Echo (`17`), or TCP probe (`6`),
        writing the complete `SNT1`-framed IPv4 reply into `tx_buf[0 .. txFrameLen-1]`.
    Returns:
      - On success: `(1 << 63) | (protoOrType << 48) | (txFrameLen << 32) | detail32`
      - On failure: error code `1..10` (bit 63 = 0). -/
@[export silo_net_handle_snt1_frame]
def handleSnt1Frame (frameLen32 : UInt32) : BaseIO UInt64 := do
  let frameLen := frameLen32.toUInt64
  if frameLen < snt1HeaderLen || frameLen > snt1MaxFrameLen then
    return errBadFrameLen
  let b0 ← rxByte 0
  let b1 ← rxByte 1
  let b2 ← rxByte 2
  let b3 ← rxByte 3
  let b4 ← rxByte 4
  let b5 ← rxByte 5
  let b6 ← rxByte 6
  let b7 ← rxByte 7
  let hdrWord : UInt64 :=
    b0 ||| (b1 <<< 8) ||| (b2 <<< 16) ||| (b3 <<< 24) |||
    (b4 <<< 32) ||| (b5 <<< 40) ||| (b6 <<< 48) ||| (b7 <<< 56)
  let parsed := parseSnt1Hdr hdrWord
  if (parsed &&& okBit) == 0 then return parsed
  let ftyp  := parsed &&& 0xFF
  let seq   := (parsed >>> 8) &&& 0xFF
  let plen  := (parsed >>> 16) &&& 0xFFFF
  let rxCrc := (parsed >>> 32) &&& 0xFFFF
  if snt1HeaderLen + plen != frameLen then
    return errBadFrameLen
  let c0 := crc16HeaderPrefix ftyp seq plen
  let calcCrc ← crcRxRangeLoop snt1HeaderLen frameLen c0
  if calcCrc != rxCrc then
    return errBadCrc
  if ftyp == snt1TypeHelloReq then
    let pcieWord ← probePciePds
    txWriteU32BE snt1HeaderLen deviceIpv4Default
    txWriteU32BE (snt1HeaderLen + 4) hostIpv4Default
    txWriteU64LE (snt1HeaderLen + 8) pcieWord
    let txLen ← finalizeTxSnt1Frame snt1TypeHelloAck seq 16
    return okBit ||| (snt1TypeHelloAck <<< 48) ||| (txLen <<< 32) ||| (pcieWord &&& 0xFFFFFFFF)
  if ftyp == snt1TypeIpv4 then
    let p ← rxByte (snt1HeaderLen + 9)
    let res ←
      if p == ipProtoIcmp then handleIcmpPingCore snt1HeaderLen plen
      else if p == ipProtoUdp then handleUdpEchoCore snt1HeaderLen plen
      else if p == ipProtoTcp then handleTcpProbeCore snt1HeaderLen plen
      else pure errBadProto
    if (res &&& okBit) == 0 then return res
    let replyIpLen := (res >>> 32) &&& 0xFFFF
    let detail32   := res &&& 0xFFFFFFFF
    let txLen ← finalizeTxSnt1Frame snt1TypeIpv4 seq replyIpLen
    return okBit ||| (p <<< 48) ||| (txLen <<< 32) ||| detail32
  return errBadFrameType

/-! ## 7B. Track 2A: Pure-Lean RFC 1035 DNS Client & Active TCP + HTTP/1.1 GET State Machine -/

private def txReadU16BE (off : UInt64) : BaseIO UInt64 := do
  let b0 ← txReadByte off
  let b1 ← txReadByte (off + 1)
  return (b0 <<< 8) ||| b1

/-- Compute RFC 1071 one's-complement sum over `tx_buf[pos .. pos+rem-1]`. -/
private partial def txSumRangeLoop (pos rem acc : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return acc
  if rem == 1 then
    let b0 ← txReadByte pos
    return acc + (b0 <<< 8)
  let w ← txReadU16BE pos
  txSumRangeLoop (pos + 2) (rem - 2) (acc + w)

/-- Write `rem` (`0..8`) little-endian packed bytes from `word` into `tx_buf[off..]`. -/
private partial def txWritePackedLoop (off word rem : UInt64) : BaseIO Unit := do
  if rem == 0 then return ()
  txByte off (word &&& 0xFF)
  txWritePackedLoop (off + 1) (word >>> 8) (rem - 1)

/-- Normalized host tag (`0`=example.com, `1`=api.ipify.org, `2`=cloudflare.com). -/
@[inline]
def normHostTag (hostTag : UInt64) : UInt64 :=
  if hostTag == 1 then 1 else if hostTag == 2 then 2 else 0

/-- RFC 1035 QNAME byte length for `hostTag ∈ {0, 1, 2}`. -/
def dnsQnameLen (hostTag : UInt64) : UInt64 :=
  let t := normHostTag hostTag
  if t == 1 then 15      -- "\x03api\x05ipify\x03org\x00"
  else if t == 2 then 16 -- "\x0acloudflare\x03com\x00"
  else 13                -- "\x07example\x03com\x00"

/-- HTTP/1.0 GET request byte length for `hostTag ∈ {0, 1, 2}`. -/
def httpReqLen (hostTag : UInt64) : UInt64 :=
  let t := normHostTag hostTag
  if t == 1 then 58      -- "GET / HTTP/1.0\r\nHost: api.ipify.org\r\nConnection: close\r\n\r\n"
  else if t == 2 then 59 -- "GET / HTTP/1.0\r\nHost: cloudflare.com\r\nConnection: close\r\n\r\n"
  else 56                -- "GET / HTTP/1.0\r\nHost: example.com\r\nConnection: close\r\n\r\n"

@[export silo_net_http_req_len]
def httpReqLenExport (hostTag : UInt32) : UInt32 :=
  (httpReqLen hostTag.toUInt64).toUInt32

/-- Write RFC 1035 QNAME for `hostTag` into `tx_buf[off..]`, returning bytes written. -/
private def txWriteDnsQname (off hostTag : UInt64) : BaseIO UInt64 := do
  let t := normHostTag hostTag
  if t == 1 then
    -- "\x03api\x05ipify\x03org\x00" (15 B)
    txWritePackedLoop off 0x6970690569706103 8
    txWritePackedLoop (off + 8) 0x000067726F037966 7
    return 15
  else if t == 2 then
    -- "\x0acloudflare\x03com\x00" (16 B)
    txWritePackedLoop off 0x6C6664756F6C630A 8
    txWritePackedLoop (off + 8) 0x006D6F6303657261 8
    return 16
  else
    -- "\x07example\x03com\x00" (13 B)
    txWritePackedLoop off 0x656C706D61786507 8
    txWritePackedLoop (off + 8) 0x000000006D6F6303 5
    return 13

/-- Write complete HTTP GET request (`"GET / HTTP/1.0\r\nHost: <host>\r\nConnection: close\r\n\r\n"`)
    into `tx_buf[off..]`, returning bytes written (`56`, `58`, or `59`). -/
private def txWriteHttpGet (off hostTag : UInt64) : BaseIO UInt64 := do
  -- Prefix: "GET / HTTP/1.0\r\nHost: " (22 B)
  txWritePackedLoop off 0x5448202F20544547 8
  txWritePackedLoop (off + 8) 0x0A0D302E312F5054 8
  txWritePackedLoop (off + 16) 0x0000203A74736F48 6
  let t := normHostTag hostTag
  let hostLen ←
    if t == 1 then do
      -- "api.ipify.org" (13 B)
      txWritePackedLoop (off + 22) 0x666970692E697061 8
      txWritePackedLoop (off + 30) 0x00000067726F2E79 5
      pure (13 : UInt64)
    else if t == 2 then do
      -- "cloudflare.com" (14 B)
      txWritePackedLoop (off + 22) 0x616C6664756F6C63 8
      txWritePackedLoop (off + 30) 0x00006D6F632E6572 6
      pure (14 : UInt64)
    else do
      -- "example.com" (11 B)
      txWritePackedLoop (off + 22) 0x2E656C706D617865 8
      txWritePackedLoop (off + 30) 0x00000000006D6F63 3
      pure (11 : UInt64)
  let sufOff := off + 22 + hostLen
  -- Suffix: "\r\nConnection: close\r\n\r\n" (23 B)
  txWritePackedLoop sufOff 0x63656E6E6F430A0D 8
  txWritePackedLoop (sufOff + 8) 0x6C63203A6E6F6974 8
  txWritePackedLoop (sufOff + 16) 0x000A0D0A0D65736F 7
  return 22 + hostLen + 23

/-- Build a complete `SNT1`-framed IPv4 + UDP (sport `53051`, dport `53`, dst `1.1.1.1`) +
    RFC 1035 DNS A-record query into `tx_buf[0 .. txLen-1]`:
      `hostTag = 0 -> "example.com"` (`65` B),
      `hostTag = 1 -> "api.ipify.org"` (`67` B),
      `hostTag = 2 -> "cloudflare.com"` (`68` B).
    Returns the total `SNT1` frame length in bytes (`65..68`). -/
@[export silo_net_build_dns_query]
def buildDnsQuery (txId32 hostTag32 : UInt32) : BaseIO UInt64 := do
  let txId := txId32.toUInt64 &&& 0xFFFF
  let hostTag := hostTag32.toUInt64
  let ipOff  := snt1HeaderLen
  let udpOff := ipOff + ipv4MinHdrLen
  let dnsOff := udpOff + udpHdrLen
  -- RFC 1035 DNS Header (12 bytes): ID, Flags=0x0100 (RD=1), QDCOUNT=1, AN=0, NS=0, AR=0
  txWriteU16BE dnsOff txId
  txWriteU16BE (dnsOff + 2) 0x0100
  txWriteU16BE (dnsOff + 4) 1
  txWriteU16BE (dnsOff + 6) 0
  txWriteU16BE (dnsOff + 8) 0
  txWriteU16BE (dnsOff + 10) 0
  -- Question: QNAME + QTYPE=A(1) + QCLASS=IN(1)
  let qlen ← txWriteDnsQname (dnsOff + dnsHdrLen) hostTag
  let qtail := dnsOff + dnsHdrLen + qlen
  txWriteU16BE qtail dnsTypeA
  txWriteU16BE (qtail + 2) dnsClassIn
  let dnsLen := dnsHdrLen + qlen + 4
  let udpLen := udpHdrLen + dnsLen
  let ipLen  := ipv4MinHdrLen + udpLen
  -- Compute RFC 768 UDP checksum over exact TX DNS payload bytes
  let paySum ← txSumRangeLoop dnsOff dnsLen 0
  let udpCsum := udpChecksumPure deviceIpv4Default dnsServerIpv4 dnsSrcPort dnsDstPort udpLen paySum
  let udpHdrWord := buildUdpHdr dnsSrcPort dnsDstPort udpLen udpCsum
  writeIpv4ReplyHeader ipOff ipLen txId ipProtoUdp deviceIpv4Default dnsServerIpv4
  txWriteU64LE udpOff udpHdrWord
  finalizeTxSnt1Frame snt1TypeIpv4 (txId &&& 0xFF) ipLen

/-- Validate an incoming `SNT1` IPv4 frame in `rx_buf[0 .. frameLen-1]`.
    Returns `(1 << 63) | (ihlBytes << 32) | (ipLen << 16) | proto` on success, or `0` on failure. -/
private def validateRxSnt1Ipv4 (frameLen : UInt64) : BaseIO UInt64 := do
  if frameLen < snt1HeaderLen + ipv4MinHdrLen || frameLen > snt1MaxFrameLen then return 0
  let b0 ← rxByte 0
  let b1 ← rxByte 1
  let b2 ← rxByte 2
  let b3 ← rxByte 3
  let b4 ← rxByte 4
  let b5 ← rxByte 5
  let b6 ← rxByte 6
  let b7 ← rxByte 7
  let hdrWord : UInt64 :=
    b0 ||| (b1 <<< 8) ||| (b2 <<< 16) ||| (b3 <<< 24) |||
    (b4 <<< 32) ||| (b5 <<< 40) ||| (b6 <<< 48) ||| (b7 <<< 56)
  let parsed := parseSnt1Hdr hdrWord
  if (parsed &&& okBit) == 0 then return 0
  let ftyp  := parsed &&& 0xFF
  let seq   := (parsed >>> 8) &&& 0xFF
  let plen  := (parsed >>> 16) &&& 0xFFFF
  let rxCrc := (parsed >>> 32) &&& 0xFFFF
  if ftyp != snt1TypeIpv4 || snt1HeaderLen + plen != frameLen then return 0
  let c0 := crc16HeaderPrefix ftyp seq plen
  let calcCrc ← crcRxRangeLoop snt1HeaderLen frameLen c0
  if calcCrc != rxCrc then return 0
  let v ← validateIpv4Packet snt1HeaderLen plen
  if (v &&& okBit) == 0 then return 0
  let proto := v &&& 0xFF
  let ihlBytes := (v >>> 16) &&& 0xFF
  return okBit ||| (ihlBytes <<< 32) ||| (plen <<< 16) ||| proto

/-- Bounded RFC 1035 domain-name skipper in `rx_buf[pos .. limit-1]`.
    Handles both normal length-prefixed labels (`1..63`) and compression pointers (`0xC0xx`, 2 bytes).
    Returns the new byte offset after the name, or `0xFFFF` on malformed/truncated name. -/
private partial def skipDnsNameLoop (pos limit fuel : UInt64) : BaseIO UInt64 := do
  if fuel == 0 || pos >= limit then return 0xFFFF
  let len ← rxByte pos
  if len == 0 then
    return pos + 1
  if (len &&& 0xC0) == 0xC0 then
    -- RFC 1035 Section 4.1.4 message compression pointer (2 bytes)
    if pos + 2 <= limit then return pos + 2 else return 0xFFFF
  if len > 63 then return 0xFFFF
  let nextPos := pos + 1 + len
  if nextPos > limit then return 0xFFFF
  skipDnsNameLoop nextPos limit (fuel - 1)

/-- Skip `rem` DNS Question records (`QNAME + QTYPE(2) + QCLASS(2)`). -/
private partial def skipDnsQuestionsLoop (pos limit rem : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return pos
  let afterName ← skipDnsNameLoop pos limit 64
  if afterName == 0xFFFF || afterName + 4 > limit then return 0xFFFF
  skipDnsQuestionsLoop (afterName + 4) limit (rem - 1)

/-- Scan `rem` DNS Answer RRs for the first `TYPE=A (1), CLASS=IN (1), RDLENGTH=4` record.
    Returns `(1 << 32) | ipv4BE` if found, or `0` otherwise. -/
private partial def scanDnsAnswersLoop (pos limit rem : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return 0
  let afterName ← skipDnsNameLoop pos limit 64
  if afterName == 0xFFFF || afterName + 10 > limit then return 0
  let rtype  ← rxReadU16BE afterName
  let rclass ← rxReadU16BE (afterName + 2)
  let rdlen  ← rxReadU16BE (afterName + 8)
  let rdataOff := afterName + 10
  if rdataOff + rdlen > limit then return 0
  if rtype == dnsTypeA && rclass == dnsClassIn && rdlen == 4 then
    let ipBE ← rxReadU32BE rdataOff
    return ((1 : UInt64) <<< 32) ||| ipBE
  scanDnsAnswersLoop (rdataOff + rdlen) limit (rem - 1)

/-- Pure-Lean RFC 1035 DNS A-record response parser over `rx_buf[0 .. frameLen-1]`.
    Validates `SNT1` CRC-16, IPv4 checksum, UDP checksum (if non-zero) & `srcPort == 53`,
    checks DNS `txId == expectedTxId`, `QR == 1`, `RCODE == 0`, skips questions and
    compressed name pointers (`0xC0xx`), and returns `(1 << 32) | resolvedIpv4BE` for the
    first `TYPE=A, CLASS=IN, RDLENGTH=4` answer (or `0` on mismatch/error). -/
@[export silo_net_parse_dns_reply]
def parseDnsReply (frameLen32 expectedTxId32 : UInt32) : BaseIO UInt64 := do
  let frameLen := frameLen32.toUInt64
  let expId := expectedTxId32.toUInt64 &&& 0xFFFF
  let v ← validateRxSnt1Ipv4 frameLen
  if (v &&& okBit) == 0 then return 0
  let proto := v &&& 0xFF
  let ipLen := (v >>> 16) &&& 0xFFFF
  let ihlBytes := (v >>> 32) &&& 0xFF
  if proto != ipProtoUdp then return 0
  let l4Avail := ipLen - ihlBytes
  if l4Avail < udpHdrLen + dnsHdrLen then return 0
  let udpOff := snt1HeaderLen + ihlBytes
  let srcPort ← rxReadU16BE udpOff
  let udpLen  ← rxReadU16BE (udpOff + 4)
  let rxCsum  ← rxReadU16BE (udpOff + 6)
  if srcPort != dnsDstPort || udpLen < udpHdrLen + dnsHdrLen || udpLen > l4Avail then return 0
  if rxCsum != 0 then
    let srcIp ← rxReadU32BE (snt1HeaderLen + 12)
    let dstIp ← rxReadU32BE (snt1HeaderLen + 16)
    let udpSegSum ← rxSumRangeLoop udpOff udpLen 0
    let pseudo := ipv4PseudoHeaderSum srcIp dstIp ipProtoUdp udpLen
    if rfc1071Finish (pseudo + udpSegSum) != 0 then return 0
  let dnsOff := udpOff + udpHdrLen
  let dnsEnd := udpOff + udpLen
  let rxTxId  ← rxReadU16BE dnsOff
  let flags   ← rxReadU16BE (dnsOff + 2)
  let qdCount ← rxReadU16BE (dnsOff + 4)
  let anCount ← rxReadU16BE (dnsOff + 6)
  -- Require matching ID, QR=1 (response), RCODE=0 (NOERROR), and at least 1 answer
  if rxTxId != expId then return 0
  if (flags &&& 0x8000) == 0 || (flags &&& 0x000F) != 0 then return 0
  if anCount == 0 || qdCount > 8 || anCount > 16 then return 0
  let ansOff ← skipDnsQuestionsLoop (dnsOff + dnsHdrLen) dnsEnd qdCount
  if ansOff == 0xFFFF then return 0
  scanDnsAnswersLoop ansOff dnsEnd anCount

/-- Build a complete `SNT1`-framed IPv4 + TCP `SYN` packet (24-byte TCP header with `MSS=460`
    option `0x020401CC`, `ipLen=44`, `snt1Len=52`) into `tx_buf[0..51]`.
    Returns the `SNT1` frame length (`52`). -/
@[export silo_net_build_tcp_syn]
def buildTcpSyn (dstIp32 dstPort32 srcPort32 iss32 : UInt32) : BaseIO UInt64 := do
  let dstIp   := dstIp32.toUInt64
  let dstPort := dstPort32.toUInt64 &&& 0xFFFF
  let srcPort := srcPort32.toUInt64 &&& 0xFFFF
  let iss     := iss32.toUInt64
  let ipOff   := snt1HeaderLen
  let tcpOff  := ipOff + ipv4MinHdrLen
  let tcpLen : UInt64 := 24 -- 20 B base header + 4 B MSS=460 option
  let ipLen  : UInt64 := ipv4MinHdrLen + tcpLen
  let w0 : UInt64 := (srcPort <<< 16) ||| dstPort
  let w1 : UInt64 := iss
  let w2 : UInt64 := 0
  let w3 : UInt64 := ((0x60 : UInt64) <<< 24) ||| (tcpFlagSyn <<< 16) ||| 460
  let optSum := rfc1071AddWord32 0 tcpMssOptionWord
  let csum := tcpChecksumPure deviceIpv4Default dstIp tcpLen w0 w1 w2 w3 0 optSum
  let w4 : UInt64 := csum <<< 16
  writeIpv4ReplyHeader ipOff ipLen (iss &&& 0xFFFF) ipProtoTcp deviceIpv4Default dstIp
  txWriteU32BE tcpOff w0
  txWriteU32BE (tcpOff + 4) w1
  txWriteU32BE (tcpOff + 8) w2
  txWriteU32BE (tcpOff + 12) w3
  txWriteU32BE (tcpOff + 16) w4
  txWriteU32BE (tcpOff + 20) tcpMssOptionWord
  finalizeTxSnt1Frame snt1TypeIpv4 (iss &&& 0xFF) ipLen

/-- Pure 3-digit ASCII HTTP status code parser (`"HTTP/1.x DDD"` -> `DDD ∈ 100..599`, or `0`). -/
def parseHttpStatusPure (b0 b1 b2 b3 b4 b5 b6 b8 d0 d1 d2 : UInt64) : UInt64 :=
  -- Check "HTTP/1." and space at offset 8
  if b0 != 0x48 || b1 != 0x54 || b2 != 0x54 || b3 != 0x50 ||
     b4 != 0x2F || b5 != 0x31 || b6 != 0x2E || b8 != 0x20 then 0
  else if d0 < 0x30 || d0 > 0x39 || d1 < 0x30 || d1 > 0x39 || d2 < 0x30 || d2 > 0x39 then 0
  else
    let h := d0 - 0x30
    let t := d1 - 0x30
    let o := d2 - 0x30
    -- Shift-and-add (zero mul): 100*h = 64h + 32h + 4h, 10*t = 8t + 2t
    ((h <<< 6) + (h <<< 5) + (h <<< 2)) + ((t <<< 3) + (t <<< 1)) + o

/-- Read & parse 3-digit HTTP status code at `rx_buf[off .. off+11]` (returns `0` if not HTTP/1.x). -/
private def rxParseHttpStatus (off payLen : UInt64) : BaseIO UInt64 := do
  if payLen < 12 then return 0
  let b0 ← rxByte off
  let b1 ← rxByte (off + 1)
  let b2 ← rxByte (off + 2)
  let b3 ← rxByte (off + 3)
  let b4 ← rxByte (off + 4)
  let b5 ← rxByte (off + 5)
  let b6 ← rxByte (off + 6)
  let b8 ← rxByte (off + 8)
  let d0 ← rxByte (off + 9)
  let d1 ← rxByte (off + 10)
  let d2 ← rxByte (off + 11)
  return parseHttpStatusPure b0 b1 b2 b3 b4 b5 b6 b8 d0 d1 d2

/-- Helper returning `(payloadLen << 32) | payloadOffset` inside `rx_buf` for the current
    validated `SNT1` IPv4/TCP frame (or `0` if invalid/no payload), enabling `pixel_main.c`
    to extract an ASCII HTTP body preview directly with ZERO new C externs. -/
@[export silo_net_http_payload_span]
def httpPayloadSpan (frameLen32 : UInt32) : BaseIO UInt64 := do
  let frameLen := frameLen32.toUInt64
  let v ← validateRxSnt1Ipv4 frameLen
  if (v &&& okBit) == 0 then return 0
  let proto := v &&& 0xFF
  let ipLen := (v >>> 16) &&& 0xFFFF
  let ihlBytes := (v >>> 32) &&& 0xFF
  if proto != ipProtoTcp then return 0
  let tcpLen := ipLen - ihlBytes
  if tcpLen < tcpMinHdrLen then return 0
  let tcpOff := snt1HeaderLen + ihlBytes
  let doffByte ← rxByte (tcpOff + 12)
  let tcpHdrBytes := ((doffByte >>> 4) &&& 0xF) <<< 2
  if tcpHdrBytes < tcpMinHdrLen || tcpHdrBytes > tcpLen then return 0
  let payOff := tcpOff + tcpHdrBytes
  let payLen := tcpLen - tcpHdrBytes
  return (payLen <<< 32) ||| payOff

/-- Helper to write a 20-byte TCP header + optional payload (already in `tx_buf[tcpOff+20..]`)
    and wrap into a complete `SNT1` IPv4 frame. Returns `txFrameLen`. -/
private def buildTxTcpSegment (dstIp srcPort dstPort seqNum ackNum flags payLen seqByte : UInt64) : BaseIO UInt64 := do
  let ipOff  := snt1HeaderLen
  let tcpOff := ipOff + ipv4MinHdrLen
  let tcpLen := tcpMinHdrLen + payLen
  let ipLen  := ipv4MinHdrLen + tcpLen
  let w0 : UInt64 := (srcPort <<< 16) ||| dstPort
  let w1 : UInt64 := seqNum &&& 0xFFFFFFFF
  let w2 : UInt64 := ackNum &&& 0xFFFFFFFF
  let w3 : UInt64 := ((0x50 : UInt64) <<< 24) ||| ((flags &&& 0xFF) <<< 16) ||| 460
  let paySum ← txSumRangeLoop (tcpOff + tcpMinHdrLen) payLen 0
  let csum := tcpChecksumPure deviceIpv4Default dstIp tcpLen w0 w1 w2 w3 0 paySum
  let w4 : UInt64 := csum <<< 16
  writeIpv4ReplyHeader ipOff ipLen (seqNum &&& 0xFFFF) ipProtoTcp deviceIpv4Default dstIp
  txWriteU32BE tcpOff w0
  txWriteU32BE (tcpOff + 4) w1
  txWriteU32BE (tcpOff + 8) w2
  txWriteU32BE (tcpOff + 12) w3
  txWriteU32BE (tcpOff + 16) w4
  finalizeTxSnt1Frame snt1TypeIpv4 (seqByte &&& 0xFF) ipLen

/-- Pure-Lean Active TCP Client + HTTP/1.1 GET State Machine (`silo_net_handle_tcp_rx`):
    - `state & 0xF` = current client state (`1`=SYN_SENT, `2`=ESTABLISHED, `3`=FIN_WAIT).
    - `(state >>> 8) & 0x3` = optional `hostTag` (`0`=example.com, `1`=api.ipify.org, `2`=cloudflare.com).
    Validates incoming `SNT1` IPv4/TCP frame in `rx_buf[0 .. frameLen-1]` (CRC-16, IPv4 & TCP
    RFC 9293 checksums, matching `srcIp == expectedDstIp` and `dstPort == localPort`):
      - **`SYN_SENT (1)` + `SYN|ACK` (`ack == expectedAck`)**: writes `SNT1` TCP `PSH|ACK` carrying
        `"GET / HTTP/1.0\r\nHost: <host>\r\nConnection: close\r\n\r\n"` into `tx_buf`, transitions to `ESTABLISHED (2)`.
      - **`ESTABLISHED (2)` + HTTP payload**: parses 3-digit HTTP status code (e.g. `200`, `301`, `404`),
        writes `SNT1` TCP `FIN|ACK` into `tx_buf`, transitions to `FIN_WAIT (3)` (or stays `2` if empty ACK).
      - **`FIN_WAIT (3)`**: sends final `ACK` if peer sent `FIN`, transitions to `DONE (4)`.
    Returns on success (bit 63 = 1):
      `[63]=1 | [59:56]=nextState | [55:44]=httpStatus (12b) | [43:32]=txFrameLen (12b) | [31:0]=peerNextSeq`
    Returns `0` (bit 63 = 0) on invalid packet / mismatch / RST. -/
@[export silo_net_handle_tcp_rx]
def handleTcpRx (frameLen32 expectedDstIp32 localPort32 expectedAck32 state32 : UInt32) : BaseIO UInt64 := do
  let frameLen := frameLen32.toUInt64
  let expIp    := expectedDstIp32.toUInt64
  let locPort  := localPort32.toUInt64 &&& 0xFFFF
  let expAck   := expectedAck32.toUInt64
  let stRaw    := state32.toUInt64
  let curState := stRaw &&& 0xF
  let hostTag  := (stRaw >>> 8) &&& 0x3
  let v ← validateRxSnt1Ipv4 frameLen
  if (v &&& okBit) == 0 then return 0
  let proto := v &&& 0xFF
  let ipLen := (v >>> 16) &&& 0xFFFF
  let ihlBytes := (v >>> 32) &&& 0xFF
  if proto != ipProtoTcp then return 0
  let tcpLen := ipLen - ihlBytes
  if tcpLen < tcpMinHdrLen then return 0
  let srcIp ← rxReadU32BE (snt1HeaderLen + 12)
  let dstIp ← rxReadU32BE (snt1HeaderLen + 16)
  if srcIp != expIp then return 0
  let tcpOff := snt1HeaderLen + ihlBytes
  let tcpSegSum ← rxSumRangeLoop tcpOff tcpLen 0
  let pseudo := ipv4PseudoHeaderSum srcIp dstIp ipProtoTcp tcpLen
  if rfc1071Finish (pseudo + tcpSegSum) != 0 then return 0
  let remotePort ← rxReadU16BE tcpOff
  let rxDstPort  ← rxReadU16BE (tcpOff + 2)
  if rxDstPort != locPort then return 0
  let rxSeq ← rxReadU32BE (tcpOff + 4)
  let rxAck ← rxReadU32BE (tcpOff + 8)
  let doffByte ← rxByte (tcpOff + 12)
  let tcpHdrBytes := ((doffByte >>> 4) &&& 0xF) <<< 2
  if tcpHdrBytes < tcpMinHdrLen || tcpHdrBytes > tcpLen then return 0
  let flags ← rxByte (tcpOff + 13)
  if (flags &&& tcpFlagRst) != 0 then return 0
  let payOff := tcpOff + tcpHdrBytes
  let payLen := tcpLen - tcpHdrBytes
  if curState == tcpStateSynSent then
    -- Expect SYN|ACK acknowledging our SYN (rxAck == iss + 1 == expectedAck)
    if (flags &&& (tcpFlagSyn ||| tcpFlagAck)) != (tcpFlagSyn ||| tcpFlagAck) then return 0
    if rxAck != expAck then return 0
    let peerNextSeq := (rxSeq + 1) &&& 0xFFFFFFFF
    let txPayOff := snt1HeaderLen + ipv4MinHdrLen + tcpMinHdrLen
    let reqLen ← txWriteHttpGet txPayOff hostTag
    let txLen ← buildTxTcpSegment expIp locPort remotePort expAck peerNextSeq (tcpFlagPsh ||| tcpFlagAck) reqLen 2
    return okBit ||| (tcpStateEstab <<< 56) ||| (txLen <<< 32) ||| peerNextSeq
  if curState == tcpStateEstab then
    if (flags &&& tcpFlagAck) == 0 then return 0
    let finInc : UInt64 := if (flags &&& tcpFlagFin) != 0 then 1 else 0
    let peerNextSeq := (rxSeq + payLen + finInc) &&& 0xFFFFFFFF
    if payLen == 0 && finInc == 0 then
      -- Pure ACK of our HTTP GET; stay in ESTABLISHED and wait for HTTP response segment
      return okBit ||| (tcpStateEstab <<< 56) ||| peerNextSeq
    let httpStatus ← rxParseHttpStatus payOff payLen
    let txLen ← buildTxTcpSegment expIp locPort remotePort rxAck peerNextSeq (tcpFlagFin ||| tcpFlagAck) 0 3
    return okBit ||| (tcpStateFinWait <<< 56) ||| ((httpStatus &&& 0xFFF) <<< 44) ||| (txLen <<< 32) ||| peerNextSeq
  if curState == tcpStateFinWait then
    let finInc : UInt64 := if (flags &&& tcpFlagFin) != 0 then 1 else 0
    let peerNextSeq := (rxSeq + payLen + finInc) &&& 0xFFFFFFFF
    if finInc != 0 then
      let txLen ← buildTxTcpSegment expIp locPort remotePort rxAck peerNextSeq tcpFlagAck 0 4
      return okBit ||| (tcpStateDone <<< 56) ||| (txLen <<< 32) ||| peerNextSeq
    return okBit ||| (tcpStateDone <<< 56) ||| peerNextSeq
  return 0

/-! ## 8. Kernel-Checked `decide` Proofs -/

set_option maxRecDepth 16384

/-- Proof 1: RFC 1071 canonical IPv4 header checksum test vector (`4500 0073 0000 4000 4011 [b861] c0a8 0001 c0a8 00c7`):
    computes exact checksum `0xB861` and verifies header-with-checksum folds to `0x0000`. -/
theorem rfc1071_ipv4_canonical_vector :
    ipv4HeaderChecksum 0x45000073 0x00004000 0x40110000 0xC0A80001 0xC0A800C7 == 0xB861 &&
    ipv4HeaderChecksum 0x45000073 0x00004000 0x4011DEAD 0xC0A80001 0xC0A800C7 == 0xB861 &&
    ipv4VerifyHeaderChecksum 0x45000073 0x00004000 0x4011B861 0xC0A80001 0xC0A800C7 == true &&
    ipv4VerifyHeaderChecksum 0x45000073 0x00004000 0x4011B860 0xC0A80001 0xC0A800C7 == false := by
  decide

/-- Pure end-to-end IPv4 + ICMP Echo Request -> Echo Reply round-trip check. -/
def verifyIcmpEchoRoundtrip (srcIp dstIp ipId icmpId icmpSeq payW0 payW1 : UInt64) : Bool :=
  let totalLen : UInt64 := 36 -- 20 B IPv4 + 8 B ICMP + 8 B payload
  let idSeq := ((icmpId &&& 0xFFFF) <<< 16) ||| (icmpSeq &&& 0xFFFF)
  let paySum := rfc1071AddWord32 (rfc1071AddWord32 0 payW0) payW1
  let reqW0 : UInt64 := 0x45000000 ||| totalLen
  let reqW1 : UInt64 := ((ipId &&& 0xFFFF) <<< 16) ||| 0x4000
  let reqW2NoCsum : UInt64 := (ipv4DefaultTtl <<< 24) ||| (ipProtoIcmp <<< 16)
  let reqIpCsum := ipv4HeaderChecksum reqW0 reqW1 reqW2NoCsum srcIp dstIp
  let reqIcmpCsum := icmpChecksumPure icmpTypeEchoReq 0 idSeq paySum
  let reqIpOk := ipv4VerifyHeaderChecksum reqW0 reqW1 (reqW2NoCsum ||| reqIpCsum) srcIp dstIp
  let reqIcmpOk := rfc1071Finish ((icmpTypeEchoReq <<< 8) + reqIcmpCsum + rfc1071AddWord32 paySum idSeq) == 0
  let rep := icmpBuildEchoReplyPure (icmpTypeEchoReq <<< 8) idSeq paySum
  let repOkBit := (rep &&& okBit) != 0
  let repIcmpCsum := (rep >>> 32) &&& 0xFFFF
  let repIdSeq := rep &&& 0xFFFFFFFF
  let repIpCsum := ipv4HeaderChecksum reqW0 reqW1 reqW2NoCsum dstIp srcIp
  let repIpOk := ipv4VerifyHeaderChecksum reqW0 reqW1 (reqW2NoCsum ||| repIpCsum) dstIp srcIp
  let repIcmpOk := rfc1071Finish (repIcmpCsum + rfc1071AddWord32 paySum repIdSeq) == 0
  let nonReqRejected := icmpBuildEchoReplyPure 0 idSeq paySum == 0
  reqIpOk && reqIcmpOk && repOkBit && repIdSeq == idSeq && repIpOk && repIcmpOk && nonReqRejected

/-- Proof 2: ICMP Echo Request -> Echo Reply round-trip across Silo tunnel IPs (`10.51.10.1 <-> 10.51.10.2`),
    carry-wrapping edge cases (`0xFFFF`), and rejection of non-Echo-Request ICMP types. -/
theorem icmp_echo_request_reply_roundtrip :
    verifyIcmpEchoRoundtrip hostIpv4Default deviceIpv4Default 0x1234 0x5110 1 0x53494C4F 0x454C3221 == true &&
    verifyIcmpEchoRoundtrip hostIpv4Default deviceIpv4Default 0xFFFF 0xFFFF 0xFFFF 0xFFFF0000 0x0000FFFF == true &&
    verifyIcmpEchoRoundtrip 0xC0A80101 0x08080808 0x0001 0x0001 0x0001 0x00000000 0x00000000 == true := by
  decide

/-- Proof 3: UDP header wire packing (`silo_net_build_udp_hdr`) unpacks exact big-endian fields,
    and RFC 768 UDP pseudo-header checksum verifies cleanly AND maps `0x0000 -> 0xFFFF`. -/
theorem udp_header_packing_and_rfc768_checksum :
    let h := buildUdpHdr 0x1388 0x0007 0x0010 0xABCD
    let c := udpChecksumPure hostIpv4Default deviceIpv4Default 5000 7 12 (rfc1071AddWord32 0 0x53494C4F)
    let pseudo := ipv4PseudoHeaderSum hostIpv4Default deviceIpv4Default ipProtoUdp 12
    let verifyC := rfc1071Finish (pseudo + 5000 + 7 + 12 + c + rfc1071AddWord32 0 0x53494C4F)
    let rawSum := ipv4PseudoHeaderSum 0 0 ipProtoUdp 8 + 0 + 0 + 8
    let zeroPayload := rfc1071Finish rawSum &&& 0xFFFF
    let zeroRuleCsum := udpChecksumPure 0 0 0 0 8 zeroPayload
    unpackWireU16 h 0 == 0x1388 &&
    unpackWireU16 h 2 == 0x0007 &&
    unpackWireU16 h 4 == 0x0010 &&
    unpackWireU16 h 6 == 0xABCD &&
    c != 0 &&
    verifyC == 0 &&
    zeroRuleCsum == 0xFFFF := by
  decide

/-- Proof 4: TCP pseudo-header checksum & header word 0 packing verify to `0x0000` on `SYN -> RST+ACK`. -/
theorem tcp_checksum_and_header_packing :
    let w0 : UInt64 := ((80 : UInt64) <<< 16) ||| (54321 : UInt64)
    let w1 : UInt64 := 0
    let w2 : UInt64 := 0x01020305
    let w3 : UInt64 := ((0x50 : UInt64) <<< 24) ||| ((tcpFlagRst ||| tcpFlagAck) <<< 16)
    let csum := tcpChecksumPure deviceIpv4Default hostIpv4Default 20 w0 w1 w2 w3 0 0
    let w4 : UInt64 := csum <<< 16
    let verifySum := ipv4PseudoHeaderSum deviceIpv4Default hostIpv4Default ipProtoTcp 20 +
                     rfc1071AddWord32 0 w0 + rfc1071AddWord32 0 w1 + rfc1071AddWord32 0 w2 +
                     rfc1071AddWord32 0 w3 + rfc1071AddWord32 0 w4
    let hdr0 := buildTcpHdrW0 80 54321 0x11223344
    rfc1071Finish verifySum == 0 &&
    unpackWireU16 hdr0 0 == 80 &&
    unpackWireU16 hdr0 2 == 54321 &&
    unpackWireU16 hdr0 4 == 0x1122 &&
    unpackWireU16 hdr0 6 == 0x3344 := by
  decide

/-- Proof 5a: CRC-16-CCITT matches the standard `"123456789"` -> `0x29B1` check vector,
    and `crc16AfterMagic` (`0xEFE9`) matches `crc16Byte (crc16Byte 0xFFFF 0x53) 0x4E`. -/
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
    (c == 0x29B1) && (crc16Byte (crc16Byte crc16Init snt1Magic0) snt1Magic1 == crc16AfterMagic) := by
  decide

/-- Proof 5b: `SNT1` (`0x53 0x4E`) magic is strictly disjoint from all ASCII console commands
    (`'F'`, `'P'`, `'U'`, `'B'`, `'H'`) and Beeper `SBP1` (`0xBE 0x50`), and `buildSnt1Hdr` /
    `parseSnt1Hdr` round-trip while rejecting bad magic / bad lengths. -/
theorem snt1_disjoint_and_header_roundtrip :
    let hdr := buildSnt1Hdr snt1TypeIpv4 0x42 84 0xBEEF
    let parsed := parseSnt1Hdr hdr
    let helloHdr := buildSnt1Hdr snt1TypeHelloReq 7 0 (crc16HeaderPrefix snt1TypeHelloReq 7 0)
    let parsedHello := parseSnt1Hdr helloHdr
    snt1Magic0 != 0x46 && snt1Magic0 != 0x50 && snt1Magic0 != 0x55 &&
    snt1Magic0 != 0x42 && snt1Magic0 != 0x48 && snt1Magic0 != 0xBE &&
    (parsed &&& okBit) != 0 &&
    (parsed &&& 0xFF) == snt1TypeIpv4 &&
    ((parsed >>> 8) &&& 0xFF) == 0x42 &&
    ((parsed >>> 16) &&& 0xFFFF) == 84 &&
    ((parsed >>> 32) &&& 0xFFFF) == 0xBEEF &&
    (parsedHello &&& okBit) != 0 &&
    parseSnt1Hdr (buildSnt1Hdr snt1TypeIpv4 1 12 0) == errBadFrameLen &&
    parseSnt1Hdr (buildSnt1Hdr snt1TypeIpv4 1 505 0) == errBadFrameLen &&
    parseSnt1Hdr 0x00000000000050BE == errBadMagic := by
  decide

/-- Proof 6: Non-destructive PCIe probe safety — every register read by `silo_net_probe_pcie_pds`
    is 4-byte aligned, in `PMU_ALIVE` or always-on S2MPU v9, and strictly disjoint from PCIe 0/1
    ELBI/DBI/PHY space; `silo_net_pcie_elbi_safe` blocks ELBI access whenever PHY isolation is active. -/
theorem pcie_probe_strictly_safe_and_gated :
    let isolated := packPcieProbeWord 1 1 0 0 0x90000000 0xFF 0x90000000 0x00
    let wifiReady := packPcieProbeWord 1 1 0 1 0x90000000 0xFF 0x90000000 0x00
    let modemReady := packPcieProbeWord 1 1 1 0 0x90000000 0x00 0x90000000 0x00
    isSafePcieProbeAddr pmuHsi0Status &&
    isSafePcieProbeAddr pmuHsi1Status &&
    isSafePcieProbeAddr pmuPcie0PhyCtrl &&
    isSafePcieProbeAddr pmuPcie1PhyCtrl &&
    isSafePcieProbeAddr (s2mpuHsi1Base + s2mpuRegVersion) &&
    isSafePcieProbeAddr (s2mpuHsi1Base + s2mpuRegProtEn) &&
    isSafePcieProbeAddr (s2mpuHsi2Base + s2mpuRegVersion) &&
    isSafePcieProbeAddr (s2mpuHsi2Base + s2mpuRegProtEn) &&
    !isPcieControllerMmio pmuHsi0Status &&
    !isPcieControllerMmio pmuHsi1Status &&
    !isPcieControllerMmio pmuPcie0PhyCtrl &&
    !isPcieControllerMmio pmuPcie1PhyCtrl &&
    !isPcieControllerMmio (s2mpuHsi1Base + s2mpuRegVersion) &&
    !isPcieControllerMmio (s2mpuHsi2Base + s2mpuRegVersion) &&
    isPcieControllerMmio pcie0ElbiBase &&
    isPcieControllerMmio pcie1ElbiBase &&
    pcieElbiSafePure isolated 0 == 0 &&
    pcieElbiSafePure isolated 1 == 0 &&
    ((isolated >>> 7) &&& 1) == 1 &&
    pcieElbiSafePure wifiReady 0 == 0 &&
    pcieElbiSafePure wifiReady 1 == 1 &&
    pcieElbiSafePure modemReady 0 == 1 &&
    pcieElbiSafePure modemReady 1 == 0 := by
  decide

/-- Pure DNS answer header/RR validator used in Proof 7. -/
def dnsAnswerMatchPure (rxTxId expTxId flags rtype rclass rdlen ipBE : UInt64) : UInt64 :=
  if rxTxId != expTxId then 0
  else if (flags &&& 0x8000) == 0 || (flags &&& 0x000F) != 0 then 0
  else if rtype == dnsTypeA && rclass == dnsClassIn && rdlen == 4 then
    ((1 : UInt64) <<< 32) ||| ipBE
  else 0

/-- Proof 7: RFC 1035 DNS query frame sizes fit cleanly inside 1 HS USB `SNT1` packet (`<= 512 B`),
    DNS UDP checksums verify to `0x0000`, and A-record response parsing accepts `TYPE=A/IN/4`
    (`93.184.216.34 = 0x5DB8D822`) while rejecting wrong TXID, `QR=0`, `NXDOMAIN`, and CNAME-only. -/
theorem dns_query_and_reply_parse_verified :
    let q0Len := snt1HeaderLen + ipv4MinHdrLen + udpHdrLen + dnsHdrLen + dnsQnameLen 0 + 4
    let q1Len := snt1HeaderLen + ipv4MinHdrLen + udpHdrLen + dnsHdrLen + dnsQnameLen 1 + 4
    let q2Len := snt1HeaderLen + ipv4MinHdrLen + udpHdrLen + dnsHdrLen + dnsQnameLen 2 + 4
    let dnsUdpLen := udpHdrLen + dnsHdrLen + dnsQnameLen 0 + 4
    let sampleDnsSum := rfc1071AddWord32 0 0x12340100 + rfc1071AddWord32 0 0x00010000
    let csum := udpChecksumPure deviceIpv4Default dnsServerIpv4 dnsSrcPort dnsDstPort dnsUdpLen sampleDnsSum
    let verifyUdp := rfc1071Finish (ipv4PseudoHeaderSum deviceIpv4Default dnsServerIpv4 ipProtoUdp dnsUdpLen +
                                    dnsSrcPort + dnsDstPort + dnsUdpLen + csum + sampleDnsSum)
    q0Len == 65 && q1Len == 67 && q2Len == 68 &&
    q2Len <= snt1MaxFrameLen &&
    verifyUdp == 0 &&
    dnsAnswerMatchPure 0x1234 0x1234 0x8180 dnsTypeA dnsClassIn 4 0x5DB8D822 == 0x000000015DB8D822 &&
    dnsAnswerMatchPure 0x9999 0x1234 0x8180 dnsTypeA dnsClassIn 4 0x5DB8D822 == 0 &&
    dnsAnswerMatchPure 0x1234 0x1234 0x0100 dnsTypeA dnsClassIn 4 0x5DB8D822 == 0 &&
    dnsAnswerMatchPure 0x1234 0x1234 0x8183 dnsTypeA dnsClassIn 4 0x5DB8D822 == 0 &&
    dnsAnswerMatchPure 0x1234 0x1234 0x8180 5 dnsClassIn 4 0x5DB8D822 == 0 := by
  decide

/-- Proof 8: Active TCP Client + HTTP/1.1 GET (`SYN` with `MSS=460` -> `PSH|ACK` HTTP GET ->
    HTTP status `200`/`301`/`404` decode -> `FIN|ACK`) checksums fold to `0x0000` and state
    lengths fit cleanly inside 1 HS USB `SNT1` frame (`<= 512 B`). -/
theorem tcp_client_http_state_machine_and_checksums :
    let dstIp : UInt64 := 0x5DB8D822 -- 93.184.216.34
    let srcPort : UInt64 := 51100
    let dstPort : UInt64 := 80
    let iss : UInt64 := 0x10203040
    -- 1. Verify TCP SYN (24 B header with MSS=460 option) checksum folds to 0x0000
    let synW0 : UInt64 := (srcPort <<< 16) ||| dstPort
    let synW3 : UInt64 := ((0x60 : UInt64) <<< 24) ||| (tcpFlagSyn <<< 16) ||| 460
    let optSum := rfc1071AddWord32 0 tcpMssOptionWord
    let synCsum := tcpChecksumPure deviceIpv4Default dstIp 24 synW0 iss 0 synW3 0 optSum
    let synVerify := rfc1071Finish (ipv4PseudoHeaderSum deviceIpv4Default dstIp ipProtoTcp 24 +
                                    rfc1071AddWord32 0 synW0 + rfc1071AddWord32 0 iss +
                                    rfc1071AddWord32 0 synW3 + synCsum + optSum)
    -- 2. Verify TCP FIN|ACK checksum folds to 0x0000
    let finW3 : UInt64 := ((0x50 : UInt64) <<< 24) ||| ((tcpFlagFin ||| tcpFlagAck) <<< 16) ||| 460
    let finCsum := tcpChecksumPure deviceIpv4Default dstIp 20 synW0 (iss + 57) 0x55667788 finW3 0 0
    let finVerify := rfc1071Finish (ipv4PseudoHeaderSum deviceIpv4Default dstIp ipProtoTcp 20 +
                                    rfc1071AddWord32 0 synW0 + rfc1071AddWord32 0 (iss + 57) +
                                    rfc1071AddWord32 0 0x55667788 + rfc1071AddWord32 0 finW3 + finCsum)
    -- 3. Verify HTTP/1.1 200, HTTP/1.0 301, HTTP/1.1 404 status parsing & rejection
    let st200 := parseHttpStatusPure 0x48 0x54 0x54 0x50 0x2F 0x31 0x2E 0x20 0x32 0x30 0x30
    let st301 := parseHttpStatusPure 0x48 0x54 0x54 0x50 0x2F 0x31 0x2E 0x20 0x33 0x30 0x31
    let st404 := parseHttpStatusPure 0x48 0x54 0x54 0x50 0x2F 0x31 0x2E 0x20 0x34 0x30 0x34
    let stBad := parseHttpStatusPure 0x47 0x45 0x54 0x20 0x2F 0x20 0x48 0x20 0x32 0x30 0x30
    synVerify == 0 && finVerify == 0 &&
    httpReqLen 0 == 56 && httpReqLen 1 == 58 && httpReqLen 2 == 59 &&
    (snt1HeaderLen + ipv4MinHdrLen + tcpMinHdrLen + httpReqLen 2) <= snt1MaxFrameLen &&
    st200 == 200 && st301 == 301 && st404 == 404 && stBad == 0 := by
  decide

end SiloNet
