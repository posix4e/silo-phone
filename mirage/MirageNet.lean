import Mirage

/-! Pure Lean 4 MirageOS Network Stack (`Ethernet + ARP + IPv4 + UDP + DNS + TCP + HTTP/1.0`).
    Runs 100% inside EL1 over `Mirage.Net.{recv,send}` SPSC L2 Ethernet rings
    and `Mirage.Yield.yield` / `Mirage.Clock.timeMs`. Zero C networking. -/

namespace Mirage.NetStack

def be16 (b : ByteArray) (off : Nat) : UInt16 :=
  ((b.get! off).toUInt16 <<< 8) ||| (b.get! (off + 1)).toUInt16

def be32 (b : ByteArray) (off : Nat) : UInt32 :=
  ((b.get! off).toUInt32 <<< 24) |||
  ((b.get! (off + 1)).toUInt32 <<< 16) |||
  ((b.get! (off + 2)).toUInt32 <<< 8) |||
  (b.get! (off + 3)).toUInt32

def pushBe16 (arr : ByteArray) (v : UInt16) : ByteArray :=
  (arr.push ((v >>> 8).toUInt8)).push (v.toUInt8)

def pushBe32 (arr : ByteArray) (v : UInt32) : ByteArray :=
  (((arr.push ((v >>> 24).toUInt8)).push ((v >>> 16).toUInt8)).push ((v >>> 8).toUInt8)).push (v.toUInt8)

def pushSlice (dst src : ByteArray) (off len : Nat) : ByteArray := Id.run do
  let mut out := dst
  for i in [:len] do
    out := out.push (src.get! (off + i))
  return out

def sliceBytes (src : ByteArray) (off len : Nat) : ByteArray :=
  pushSlice (ByteArray.emptyWithCapacity len) src off len

def pushAscii (dst : ByteArray) (s : String) : ByteArray :=
  let utf := s.toUTF8
  pushSlice dst utf 0 utf.size

def bytesEqSlice (a : ByteArray) (offA : Nat) (b : ByteArray) (offB len : Nat) : Bool := Id.run do
  if a.size < offA + len || b.size < offB + len then
    return false
  for i in [:len] do
    if a.get! (offA + i) != b.get! (offB + i) then
      return false
  return true

def rfc1071Sum (buf : ByteArray) (off len : Nat) (init : UInt32 := 0) : UInt32 := Id.run do
  let mut sum := init
  let pairs := len / 2
  for i in [:pairs] do
    let w := ((buf.get! (off + i * 2)).toUInt32 <<< 8) ||| (buf.get! (off + i * 2 + 1)).toUInt32
    sum := sum + w
  if len % 2 == 1 then
    sum := sum + ((buf.get! (off + len - 1)).toUInt32 <<< 8)
  return sum

def rfc1071Finish (initSum : UInt32) : UInt16 := Id.run do
  let mut s := initSum
  for _ in [:4] do
    let hi := s >>> 16
    if hi == 0 then break
    s := (s &&& 0xFFFF) + hi
  return (~~~(s.toUInt16))

def ipv4PseudoSum (srcIp dstIp : UInt32) (proto : UInt8) (l4Len : UInt16) : UInt32 :=
  let m : UInt32 := 0xFFFF
  ((srcIp >>> 16) &&& m) + (srcIp &&& m) +
  ((dstIp >>> 16) &&& m) + (dstIp &&& m) +
  proto.toUInt32 + l4Len.toUInt32

private def pushEthHdr (dstMac srcMac : ByteArray) (ethType : UInt16) (cap : Nat) : ByteArray :=
  let b := ByteArray.emptyWithCapacity cap
  let b := pushSlice b dstMac 0 6
  let b := pushSlice b srcMac 0 6
  pushBe16 b ethType

private def writeBe16At (b : ByteArray) (off : Nat) (v : UInt16) : ByteArray :=
  (b.set! off ((v >>> 8).toUInt8)).set! (off + 1) (v.toUInt8)

private def pushIpv4Hdr (b : ByteArray) (srcIp dstIp : UInt32) (proto : UInt8) (totLen : UInt16) (ident : UInt16) : ByteArray :=
  let hdrStart := b.size
  let b := (b.push 0x45).push 0x00
  let b := pushBe16 b totLen
  let b := pushBe16 b ident
  let b := pushBe16 b 0x4000
  let b := (b.push 64).push proto
  let b := pushBe16 b 0
  let b := pushBe32 b srcIp
  let b := pushBe32 b dstIp
  let csum := rfc1071Finish (rfc1071Sum b hdrStart 20)
  writeBe16At b (hdrStart + 10) csum

-- ============================================================================
-- ARP
-- ============================================================================

def buildArpRequest (srcMac : ByteArray) (srcIp targetIp : UInt32) : ByteArray := Id.run do
  let mut f := ByteArray.emptyWithCapacity 42
  for _ in [:6] do
    f := f.push 0xFF
  f := pushSlice f srcMac 0 6
  f := pushBe16 f 0x0806
  f := pushBe16 f 1
  f := pushBe16 f 0x0800
  f := (f.push 6).push 4
  f := pushBe16 f 1
  f := pushSlice f srcMac 0 6
  f := pushBe32 f srcIp
  for _ in [:6] do
    f := f.push 0
  f := pushBe32 f targetIp
  return f

def parseArpReply (frame : ByteArray) (wantIp : UInt32) : Option ByteArray :=
  if frame.size < 42 then none
  else if be16 frame 12 != 0x0806 then none
  else if be16 frame 14 != 1 || be16 frame 16 != 0x0800 then none
  else if frame.get! 18 != 6 || frame.get! 19 != 4 then none
  else if be16 frame 20 != 2 then none
  else if be32 frame 28 != wantIp then none
  else some (sliceBytes frame 22 6)

def arpResolve (myMac : ByteArray) (myIp targetIp : UInt32) (timeoutMs : UInt64 := 1000) : BaseIO (Option ByteArray) := do
  let req := buildArpRequest myMac myIp targetIp
  let t0 ← Mirage.Clock.timeMs
  let _ ← Mirage.Net.send req
  let mut nextTx : UInt64 := t0 + 350
  for _ in [:20000] do
    let rx ← Mirage.Net.recv
    if rx.size >= 42 then
      match parseArpReply rx targetIp with
      | some mac => return some mac
      | none => pure ()
    else
      Mirage.Yield.yield
    let now ← Mirage.Clock.timeMs
    if now >= t0 + timeoutMs then
      return none
    if now >= nextTx then
      let _ ← Mirage.Net.send req
      nextTx := now + 350
  return none

-- ============================================================================
-- IPv4 + UDP + DNS (A-Record)
-- ============================================================================

def buildIpv4Udp (srcMac dstMac : ByteArray) (srcIp dstIp : UInt32)
    (srcPort dstPort : UInt16) (payload : ByteArray) (ident : UInt16 := 0x4D01) : ByteArray :=
  let udpLen := (8 + payload.size).toUInt16
  let ipLen  := (20 + 8 + payload.size).toUInt16
  let b := pushEthHdr dstMac srcMac 0x0800 (14 + ipLen.toNat)
  let b := pushIpv4Hdr b srcIp dstIp 17 ipLen ident
  let b := pushBe16 b srcPort
  let b := pushBe16 b dstPort
  let b := pushBe16 b udpLen
  let b := pushBe16 b 0 -- IPv4 UDP checksum 0 allowed per RFC 768
  pushSlice b payload 0 payload.size

def parseIpv4Udp (frame : ByteArray) (wantDstIp : UInt32) (wantDstPort : UInt16) :
    Option (UInt32 × UInt16 × ByteArray) :=
  if frame.size < 42 then none
  else if be16 frame 12 != 0x0800 then none
  else
    let verIhl := frame.get! 14
    let ihl := (verIhl &&& 0x0F).toNat * 4
    if (verIhl >>> 4) != 4 || ihl < 20 || frame.size < 14 + ihl + 8 then none
    else if frame.get! 23 != 17 then none -- proto UDP
    else if be32 frame 30 != wantDstIp then none
    else
      let udpOff := 14 + ihl
      let dstP := be16 frame (udpOff + 2)
      let udpLen := (be16 frame (udpOff + 4)).toNat
      if dstP != wantDstPort || udpLen < 8 || frame.size < udpOff + udpLen then none
      else
        let srcIp := be32 frame 26
        let srcP := be16 frame udpOff
        let pay := sliceBytes frame (udpOff + 8) (udpLen - 8)
        some (srcIp, srcP, pay)

def buildDnsQueryA (txId : UInt16) (labels : List String) : ByteArray := Id.run do
  let mut q := ByteArray.emptyWithCapacity 64
  q := pushBe16 q txId
  q := pushBe16 q 0x0100 -- RD=1
  q := pushBe16 q 1      -- QDCOUNT=1
  q := pushBe16 q 0      -- ANCOUNT=0
  q := pushBe16 q 0      -- NSCOUNT=0
  q := pushBe16 q 0      -- ARCOUNT=0
  for lbl in labels do
    let u := lbl.toUTF8
    q := q.push u.size.toUInt8
    q := pushSlice q u 0 u.size
  q := q.push 0
  q := pushBe16 q 1 -- QTYPE=A
  q := pushBe16 q 1 -- QCLASS=IN
  return q

private def skipDnsName (pkt : ByteArray) (startOff : Nat) : Option Nat := Id.run do
  let mut p := startOff
  for _ in [:64] do
    if p >= pkt.size then return none
    let len := (pkt.get! p).toNat
    if len == 0 then
      return some (p + 1)
    if (len &&& 0xC0) == 0xC0 then
      if p + 1 >= pkt.size then return none
      return some (p + 2)
    p := p + 1 + len
  return none

def parseDnsAnswerA (pkt : ByteArray) (wantTxId : UInt16) : Option UInt32 := Id.run do
  if pkt.size < 12 then return none
  if be16 pkt 0 != wantTxId then return none
  let flags := be16 pkt 2
  if (flags &&& 0x8000) == 0 || (flags &&& 0x000F) != 0 then return none
  let qdCnt := (be16 pkt 4).toNat
  let anCnt := (be16 pkt 6).toNat
  if anCnt == 0 then return none
  let mut p : Nat := 12
  for _ in [:qdCnt] do
    match skipDnsName pkt p with
    | none => return none
    | some nextP =>
      if nextP + 4 > pkt.size then return none
      p := nextP + 4
  for _ in [:anCnt] do
    match skipDnsName pkt p with
    | none => return none
    | some rrOff =>
      if rrOff + 10 > pkt.size then return none
      let rtype := be16 pkt rrOff
      let rclass := be16 pkt (rrOff + 2)
      let rdlen := (be16 pkt (rrOff + 8)).toNat
      let rdataOff := rrOff + 10
      if rdataOff + rdlen > pkt.size then return none
      if rtype == 1 && rclass == 1 && rdlen == 4 then
        return some (be32 pkt rdataOff)
      p := rdataOff + rdlen
  return none

def dnsResolveA (myMac dstMac : ByteArray) (myIp dnsIp : UInt32) (labels : List String)
    (txId : UInt16 := 0x5110) (srcPort : UInt16 := 53053) (timeoutMs : UInt64 := 1200) : BaseIO (Option UInt32) := do
  let qry := buildDnsQueryA txId labels
  let pkt := buildIpv4Udp myMac dstMac myIp dnsIp srcPort 53 qry 0x4D02
  let t0 ← Mirage.Clock.timeMs
  let _ ← Mirage.Net.send pkt
  let mut nextTx : UInt64 := t0 + 450
  for _ in [:25000] do
    let rx ← Mirage.Net.recv
    if rx.size >= 54 then
      match parseIpv4Udp rx myIp srcPort with
      | some (_, sPort, pay) =>
        if sPort == 53 then
          match parseDnsAnswerA pay txId with
          | some ip => return some ip
          | none => pure ()
      | none => pure ()
    else
      Mirage.Yield.yield
    let now ← Mirage.Clock.timeMs
    if now >= t0 + timeoutMs then
      return none
    if now >= nextTx then
      let _ ← Mirage.Net.send pkt
      nextTx := now + 450
  return none

-- ============================================================================
-- TCP + HTTP/1.0 GET
-- ============================================================================

structure TcpSeg where
  srcPort : UInt16
  dstPort : UInt16
  seq     : UInt32
  ack     : UInt32
  flags   : UInt8
  payload : ByteArray

def buildIpv4Tcp (srcMac dstMac : ByteArray) (srcIp dstIp : UInt32)
    (srcPort dstPort : UInt16) (seq ack : UInt32) (flags : UInt8)
    (win : UInt16) (payload : ByteArray) (ident : UInt16 := 0x4D10) : ByteArray :=
  let tcpLen := (20 + payload.size).toUInt16
  let ipLen  := (20 + 20 + payload.size).toUInt16
  let b := pushEthHdr dstMac srcMac 0x0800 (14 + ipLen.toNat)
  let b := pushIpv4Hdr b srcIp dstIp 6 ipLen ident
  let tcpStart := b.size
  let b := pushBe16 b srcPort
  let b := pushBe16 b dstPort
  let b := pushBe32 b seq
  let b := pushBe32 b ack
  let b := (b.push 0x50).push flags
  let b := pushBe16 b win
  let b := pushBe16 b 0 -- csum placeholder
  let b := pushBe16 b 0 -- urgent
  let b := pushSlice b payload 0 payload.size
  let psum := ipv4PseudoSum srcIp dstIp 6 tcpLen
  let tcsum := rfc1071Finish (rfc1071Sum b tcpStart tcpLen.toNat psum)
  writeBe16At b (tcpStart + 16) tcsum

def parseIpv4Tcp (frame : ByteArray) (wantSrcIp wantDstIp : UInt32)
    (wantSrcPort wantDstPort : UInt16) : Option TcpSeg :=
  if frame.size < 54 then none
  else if be16 frame 12 != 0x0800 then none
  else
    let verIhl := frame.get! 14
    let ihl := (verIhl &&& 0x0F).toNat * 4
    let totLen := (be16 frame 16).toNat
    if (verIhl >>> 4) != 4 || ihl < 20 || totLen < ihl + 20 || frame.size < 14 + totLen then none
    else if frame.get! 23 != 6 then none -- proto TCP
    else if be32 frame 26 != wantSrcIp || be32 frame 30 != wantDstIp then none
    else
      let tcpOff := 14 + ihl
      let sp := be16 frame tcpOff
      let dp := be16 frame (tcpOff + 2)
      let doff := ((frame.get! (tcpOff + 12)) >>> 4).toNat * 4
      if sp != wantSrcPort || dp != wantDstPort || doff < 20 || totLen < ihl + doff then none
      else
        let payOff := tcpOff + doff
        let payLen := totLen - ihl - doff
        some {
          srcPort := sp
          dstPort := dp
          seq     := be32 frame (tcpOff + 4)
          ack     := be32 frame (tcpOff + 8)
          flags   := (frame.get! (tcpOff + 13)) &&& 0x3F
          payload := sliceBytes frame payOff payLen
        }

def extractStatusLine (payload : ByteArray) : String := Id.run do
  let lim := if payload.size < 64 then payload.size else 64
  let mut chars : List Char := []
  for i in [:lim] do
    let byte := payload.get! i
    if byte == 13 || byte == 10 then
      return String.ofList chars.reverse
    if byte >= 32 && byte <= 126 then
      chars := Char.ofNat byte.toNat :: chars
  return String.ofList chars.reverse

def buildHttpGetReq (host path : String) : ByteArray :=
  let b := ByteArray.emptyWithCapacity 128
  let b := pushAscii b "GET "
  let b := pushAscii b path
  let b := pushAscii b " HTTP/1.0\r\nHost: "
  let b := pushAscii b host
  pushAscii b "\r\nUser-Agent: SiloMirage/1\r\nConnection: close\r\n\r\n"

def httpGet (myMac nextHopMac : ByteArray) (myIp dstIp : UInt32) (host path : String)
    (srcPort : UInt16) (timeoutMs : UInt64 := 1800) : BaseIO (Option (String × Nat)) := do
  let isn : UInt32 := 0x51100001
  let syn := buildIpv4Tcp myMac nextHopMac myIp dstIp srcPort 80 isn 0 0x02 8192 (ByteArray.emptyWithCapacity 0) 0x4D20
  let t0 ← Mirage.Clock.timeMs
  let _ ← Mirage.Net.send syn
  let mut nextTx : UInt64 := t0 + 450
  let mut srvSeqOpt : Option UInt32 := none
  for _ in [:25000] do
    let rx ← Mirage.Net.recv
    if rx.size >= 54 then
      match parseIpv4Tcp rx dstIp myIp 80 srcPort with
      | some seg =>
        if (seg.flags &&& 0x12) == 0x12 then
          srvSeqOpt := some (seg.seq + 1)
          break
      | none => pure ()
    else
      Mirage.Yield.yield
    let now ← Mirage.Clock.timeMs
    if now >= t0 + timeoutMs then
      return none
    if now >= nextTx then
      let _ ← Mirage.Net.send syn
      nextTx := now + 450

  let srvSeq ← match srvSeqOpt with
    | none => return none
    | some s => pure s

  let ackSeq := isn + 1
  let ackF := buildIpv4Tcp myMac nextHopMac myIp dstIp srcPort 80 ackSeq srvSeq 0x10 8192 (ByteArray.emptyWithCapacity 0) 0x4D21
  let _ ← Mirage.Net.send ackF

  let reqBytes := buildHttpGetReq host path
  let reqF := buildIpv4Tcp myMac nextHopMac myIp dstIp srcPort 80 ackSeq srvSeq 0x18 8192 reqBytes 0x4D22
  let _ ← Mirage.Net.send reqF

  let myNextSeq := ackSeq + reqBytes.size.toUInt32
  let mut gotStatus := ""
  let mut totalRx : Nat := 0
  let mut curSrvSeq := srvSeq
  let mut gotData := false
  for _ in [:30000] do
    let rx ← Mirage.Net.recv
    if rx.size >= 54 then
      match parseIpv4Tcp rx dstIp myIp 80 srcPort with
      | some seg =>
        if seg.payload.size > 0 then
          if !gotData then
            gotStatus := extractStatusLine seg.payload
            gotData := true
          totalRx := totalRx + seg.payload.size
          curSrvSeq := seg.seq + seg.payload.size.toUInt32
          if (seg.flags &&& 0x01) != 0 then
            curSrvSeq := curSrvSeq + 1
            let finAck := buildIpv4Tcp myMac nextHopMac myIp dstIp srcPort 80 myNextSeq curSrvSeq 0x10 8192 (ByteArray.emptyWithCapacity 0) 0x4D23
            let _ ← Mirage.Net.send finAck
            return some (gotStatus, totalRx)
          else
            -- ACK and initiate clean close right after receiving first HTTP response chunk
            let finF := buildIpv4Tcp myMac nextHopMac myIp dstIp srcPort 80 myNextSeq curSrvSeq 0x11 8192 (ByteArray.emptyWithCapacity 0) 0x4D24
            let _ ← Mirage.Net.send finF
            return some (gotStatus, totalRx)
        else if gotData && (seg.flags &&& 0x01) != 0 then
          let finAck := buildIpv4Tcp myMac nextHopMac myIp dstIp srcPort 80 myNextSeq (seg.seq + 1) 0x10 8192 (ByteArray.emptyWithCapacity 0) 0x4D25
          let _ ← Mirage.Net.send finAck
          return some (gotStatus, totalRx)
      | none => pure ()
    else
      Mirage.Yield.yield
    let now ← Mirage.Clock.timeMs
    if now >= t0 + timeoutMs then
      if gotData then return some (gotStatus, totalRx)
      return none
  if gotData then return some (gotStatus, totalRx)
  return none

end Mirage.NetStack
