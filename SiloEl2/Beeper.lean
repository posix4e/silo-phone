import SiloPlatform.Types
import SiloEl2.Hal
import SiloEl2.Console
import SiloEl2.WifiWpa
import SiloEl2.WifiKexec

/-! Pure Lean 4 Beeper Desktop Client API v5 (`LAN TCP/HTTP/1.0 + Zero-Heap Physical RX + JSON Parser`)
    and `el1_beeper_shm` / `el1_beeper_req` SHM synchronization for interactive EL1 UI. -/

namespace SiloEl2

namespace Beeper

def el1BeeperShmOff   : UInt64 := 0x2000
def el1BeeperShmMagic : UInt32 := 0x42454550 -- "BEEP"
def el1BeeperReqOff   : UInt64 := 0x3800
def hwRxBufPa         : UInt64 := 0x84E20000
def hwRxBufCap        : Nat    := 131072

structure BeeperChat where
  chatId  : ByteArray := ByteArray.emptyWithCapacity 0
  title   : ByteArray := ByteArray.emptyWithCapacity 0
  network : ByteArray := ByteArray.emptyWithCapacity 0
  preview : ByteArray := ByteArray.emptyWithCapacity 0
  unread  : UInt8     := 0

structure BeeperMsg where
  sender   : ByteArray := ByteArray.emptyWithCapacity 0
  text     : ByteArray := ByteArray.emptyWithCapacity 0
  isSender : Bool      := false

structure BeeperState where
  configured    : Bool       := false
  hostIp        : UInt32     := 0
  hostPort      : UInt16     := 23373
  hostMacHi     : UInt32     := 0
  hostMacLo     : UInt32     := 0
  hostMacIp     : UInt32     := 0
  token         : ByteArray  := ByteArray.emptyWithCapacity 0
  httpStatus    : UInt16     := 0
  state         : UInt8      := 0 -- 0=unconf, 1=syncing, 2=ready, 3=err
  gen           : UInt32     := 0
  activeChatIdx : UInt8      := 0xFF
  totalUnread   : UInt8      := 0
  statusMsg     : String     := "Provision Beeper via USB"
  chats         : List BeeperChat := []
  msgs          : List BeeperMsg  := []
  deriving Nonempty

private def getListAt {α : Type} : List α → Nat → Option α
  | [], _ => none
  | x :: _, 0 => some x
  | _ :: xs, n + 1 => getListAt xs n

initialize beeperRef : IO.Ref BeeperState ← IO.mkRef {}
initialize ephemPortRef : IO.Ref UInt16 ← IO.mkRef 52100

private def nextEphemPort : BaseIO UInt16 := do
  let p ← ephemPortRef.get
  let nxt : UInt16 := if p >= 60000 then 52100 else p + 1
  ephemPortRef.set nxt
  return nxt

-- ============================================================================
-- Small Helpers (Byte, Hex, Fixed C-String Writes, RFC 1071 Checksums)
-- ============================================================================

private def fmtIpv4 (ip : UInt32) : String :=
  Nat.repr ((ip >>> 24) &&& 0xFF).toNat ++ "." ++
  Nat.repr ((ip >>> 16) &&& 0xFF).toNat ++ "." ++
  Nat.repr ((ip >>> 8) &&& 0xFF).toNat ++ "." ++
  Nat.repr (ip &&& 0xFF).toNat

private def writeFixedCString (pa maxWithNul : UInt64) (bs : @& ByteArray) : BaseIO UInt8 := do
  if maxWithNul == 0 then return 0
  let cap := maxWithNul.toNat - 1
  let take := if bs.size < cap then bs.size else cap
  for i in [:maxWithNul.toNat] do
    let b : UInt8 ←
      if i < take then
        let ch := WifiWpa.byteAt bs i
        pure (if ch >= 0x20 && ch <= 0x7E then ch else 0x20)
      else pure 0
    Hal.wr8 (pa + i.toUInt64) b
  return take.toUInt8

private def writeFixedStrAscii (pa maxWithNul : UInt64) (s : String) : BaseIO UInt8 :=
  writeFixedCString pa maxWithNul s.toUTF8

private def isUrlSafeByte (b : UInt8) : Bool :=
  (b >= 0x41 && b <= 0x5A) ||
  (b >= 0x61 && b <= 0x7A) ||
  (b >= 0x30 && b <= 0x39) ||
  b == 0x2D || b == 0x5F || b == 0x2E || b == 0x7E

private def hexUpperNibble (v : UInt8) : UInt8 :=
  let n := v &&& 0x0F
  if n < 10 then 0x30 + n else 0x41 + (n - 10)

def urlEncodeByteArray (bs : @& ByteArray) : ByteArray := Id.run do
  let mut out := ByteArray.emptyWithCapacity (bs.size * 3)
  for i in [:bs.size] do
    let b := WifiWpa.byteAt bs i
    if isUrlSafeByte b then
      out := out.push b
    else
      out := out.push 0x25 -- '%'
      out := out.push (hexUpperNibble (b >>> 4))
      out := out.push (hexUpperNibble b)
  return out

def jsonEscapeByteArray (bs : @& ByteArray) : ByteArray := Id.run do
  let mut out := ByteArray.emptyWithCapacity (bs.size * 2)
  for i in [:bs.size] do
    let b := WifiWpa.byteAt bs i
    if b == 0x22 then -- '"'
      out := (out.push 0x5C).push 0x22
    else if b == 0x5C then -- '\'
      out := (out.push 0x5C).push 0x5C
    else if b < 0x20 || b > 0x7E then
      out := out.push 0x20
    else
      out := out.push b
  return out

private def rfc1071Sum (buf : @& ByteArray) (off len : Nat) (init : UInt32 := 0) : UInt32 := Id.run do
  let mut sum := init
  let pairs := len / 2
  for i in [:pairs] do
    let w := ((buf.get! (off + i * 2)).toUInt32 <<< 8) ||| (buf.get! (off + i * 2 + 1)).toUInt32
    sum := sum + w
  if len % 2 == 1 then
    sum := sum + ((buf.get! (off + len - 1)).toUInt32 <<< 8)
  return sum

private def rfc1071Finish (initSum : UInt32) : UInt16 := Id.run do
  let mut s := initSum
  for _ in [:4] do
    let hi := s >>> 16
    if hi == 0 then break
    s := (s &&& 0xFFFF) + hi
  return ~~~s.toUInt16

private def ipv4PseudoSum (srcIp dstIp : UInt32) (proto : UInt8) (l4Len : UInt16) : UInt32 :=
  let m : UInt32 := 0xFFFF
  ((srcIp >>> 16) &&& m) + (srcIp &&& m) +
  ((dstIp >>> 16) &&& m) + (dstIp &&& m) +
  proto.toUInt32 + l4Len.toUInt32

private def writeBe16At (b : ByteArray) (off : Nat) (v : UInt16) : ByteArray :=
  (b.set! off (v >>> 8).toUInt8).set! (off + 1) v.toUInt8

-- ============================================================================
-- L2 ARP + IPv4 TCP Client + Direct Physical-Buffer HTTP/1.0
-- ============================================================================

private def buildArpRequestFrame (myMacHi myMacLo myIp targetIp : UInt32) : ByteArray := Id.run do
  let mut f := ByteArray.emptyWithCapacity 42
  for _ in [:6] do f := f.push 0xFF
  f := SiloPlatform.pushBe16 f myMacHi.toUInt16
  f := SiloPlatform.pushBe32 f myMacLo
  f := SiloPlatform.pushBe16 f 0x0806
  f := SiloPlatform.pushBe16 f 1
  f := SiloPlatform.pushBe16 f 0x0800
  f := (f.push 6).push 4
  f := SiloPlatform.pushBe16 f 1
  f := SiloPlatform.pushBe16 f myMacHi.toUInt16
  f := SiloPlatform.pushBe32 f myMacLo
  f := SiloPlatform.pushBe32 f myIp
  for _ in [:6] do f := f.push 0
  f := SiloPlatform.pushBe32 f targetIp
  return f

private def parseArpReplyFor (eth : @& ByteArray) (wantIp : UInt32) : Option (UInt32 × UInt32) :=
  if eth.size < 42 then none
  else if SiloPlatform.read16Be eth 12 != 0x0806 then none
  else if SiloPlatform.read16Be eth 14 != 1 || SiloPlatform.read16Be eth 16 != 0x0800 then none
  else if eth.get! 18 != 6 || eth.get! 19 != 4 then none
  else if SiloPlatform.read16Be eth 20 != 2 then none
  else if SiloPlatform.read32Be eth 28 != wantIp then none
  else some ((SiloPlatform.read16Be eth 22).toUInt32, SiloPlatform.read32Be eth 24)

private partial def arpWaitLoop
    (wRef : IO.Ref WifiKexec.WdevState) (req : @& ByteArray) (nextHop : UInt32)
    (t0 nextTx : UInt64) (rem : Nat) : BaseIO (Option (UInt32 × UInt32)) := do
  if rem == 0 then return none
  let now ← Hal.timeMs
  if now - t0 >= 1800 then return none
  let nextTx' := if now >= nextTx then now + 250 else nextTx
  if now >= nextTx then
    let _ ← WifiKexec.txEthFrame wRef req
  let _ ← WifiKexec.drainTxCmpl wRef
  match ← WifiKexec.pollRxEth wRef with
  | some eth =>
    WifiKexec.maybeReplyArp wRef eth
    match parseArpReplyFor eth nextHop with
    | some (mhi, mlo) =>
      let b1 ← beeperRef.get
      beeperRef.set { b1 with hostMacHi := mhi, hostMacLo := mlo, hostMacIp := nextHop }
      return some (mhi, mlo)
    | none => arpWaitLoop wRef req nextHop t0 nextTx' (rem - 1)
  | none =>
    Hal.delayMs 3
    arpWaitLoop wRef req nextHop t0 nextTx' (rem - 1)

private def resolveNextHopMac (wRef : IO.Ref WifiKexec.WdevState) (dstIp : UInt32) : BaseIO (Option (UInt32 × UInt32)) := do
  let w ← wRef.get
  if !w.active || w.dhcpIp == 0 then return none
  let nextHop :=
    if w.dhcpMask != 0 && (dstIp &&& w.dhcpMask) == (w.dhcpIp &&& w.dhcpMask) then dstIp
    else if w.gwIp != 0 then w.gwIp
    else dstIp
  let b ← beeperRef.get
  if b.hostMacIp == nextHop && (b.hostMacHi != 0 || b.hostMacLo != 0) then
    return some (b.hostMacHi, b.hostMacLo)
  if nextHop == w.gwIp && (w.gwMacHi != 0 || w.gwMacLo != 0) then
    return some (w.gwMacHi, w.gwMacLo)
  let req := buildArpRequestFrame w.myMacHi w.myMacLo w.dhcpIp nextHop
  let t0 ← Hal.timeMs
  arpWaitLoop wRef req nextHop t0 t0 600

private def pushBe16B (b : ByteArray) (v : UInt16) : ByteArray :=
  (b.push (v >>> 8).toUInt8).push v.toUInt8

private def pushBe32B (b : ByteArray) (v : UInt32) : ByteArray :=
  (((b.push (v >>> 24).toUInt8).push (v >>> 16).toUInt8).push (v >>> 8).toUInt8).push v.toUInt8

private def buildIpv4TcpFrame
    (dstMacHi dstMacLo myMacHi myMacLo srcIp dstIp : UInt32)
    (sport dport : UInt16) (seq ack : UInt32) (flags : UInt8) (win : UInt16)
    (pay : @& ByteArray) : ByteArray := Id.run do
  let tcpLen : UInt16 := (20 + pay.size).toUInt16
  let totLen : UInt16 := 20 + tcpLen
  let mut f := ByteArray.emptyWithCapacity (14 + totLen.toNat)
  f := pushBe16B f dstMacHi.toUInt16
  f := pushBe32B f dstMacLo
  f := pushBe16B f myMacHi.toUInt16
  f := pushBe32B f myMacLo
  f := pushBe16B f 0x0800
  let ipStart := f.size
  f := (f.push 0x45).push 0x00
  f := pushBe16B f totLen
  f := pushBe16B f (seq &&& 0xFFFF).toUInt16
  f := pushBe16B f 0x4000
  f := (f.push 64).push 6
  f := pushBe16B f 0
  f := pushBe32B f srcIp
  f := pushBe32B f dstIp
  let ipCsum := rfc1071Finish (rfc1071Sum f ipStart 20)
  f := writeBe16At f (ipStart + 10) ipCsum
  let tStart := f.size
  f := pushBe16B f sport
  f := pushBe16B f dport
  f := pushBe32B f seq
  f := pushBe32B f ack
  f := (f.push 0x50).push flags
  f := pushBe16B f win
  f := pushBe16B f 0
  f := pushBe16B f 0
  for i in [:pay.size] do
    f := f.push (pay.get! i)
  let psum := ipv4PseudoSum srcIp dstIp 6 tcpLen
  let tCsum := rfc1071Finish (rfc1071Sum f tStart tcpLen.toNat psum)
  writeBe16At f (tStart + 16) tCsum

private structure ParsedTcp where
  flags : UInt8
  seq   : UInt32
  ack   : UInt32
  tOff  : Nat
  dOff  : Nat
  len   : Nat

private def parseTcpSegmentMeta (eth : @& ByteArray) (wantSrcIp wantDstIp : UInt32) (wantSport wantDport : UInt16) :
    Option ParsedTcp :=
  if eth.size < 54 then none
  else if SiloPlatform.read16Be eth 12 != 0x0800 then none
  else if eth.get! 23 != 6 then none
  else
    let ihl := ((eth.get! 14) &&& 0x0F).toNat * 4
    let ipTot := (SiloPlatform.read16Be eth 16).toNat
    if ihl < 20 || ipTot < ihl + 20 || 14 + ipTot > eth.size then none
    else if SiloPlatform.read32Be eth 26 != wantSrcIp || SiloPlatform.read32Be eth 30 != wantDstIp then none
    else
      let tOff := 14 + ihl
      if SiloPlatform.read16Be eth tOff != wantSport || SiloPlatform.read16Be eth (tOff + 2) != wantDport then none
      else
        let doff := ((eth.get! (tOff + 12) >>> 4) &&& 0x0F).toNat * 4
        if doff < 20 || tOff + doff > 14 + ipTot then none
        else
          let payLen := (14 + ipTot) - (tOff + doff)
          some {
            flags := eth.get! (tOff + 13)
            seq   := SiloPlatform.read32Be eth (tOff + 4)
            ack   := SiloPlatform.read32Be eth (tOff + 8)
            tOff  := tOff + doff
            dOff  := doff
            len   := payLen
          }

private def writeSliceToPhys (dstPa : UInt64) (src : @& ByteArray) (srcOff len : Nat) : BaseIO Unit := do
  for i in [:len] do
    Hal.wr8 (dstPa + i.toUInt64) (src.get! (srcOff + i))

private def matchAsciiLowerAtMem (pa : UInt64) (pos len : Nat) (needleLower : String) : BaseIO Bool := do
  let nb := needleLower.toUTF8
  if pos + nb.size > len then return false
  for i in [:nb.size] do
    let b ← Hal.rd8 (pa + (pos + i).toUInt64)
    let lo := if b >= 0x41 && b <= 0x5A then b + 32 else b
    if lo != nb.get! i then return false
  return true

private def scanHttpHeadersMem (pa : UInt64) (totLen : Nat) : BaseIO (UInt16 × Nat × Bool × Nat) := do
  let mut hdrEnd : Nat := 0
  for i in [:totLen] do
    if i + 4 <= totLen then
      let b0 ← Hal.rd8 (pa + i.toUInt64)
      let b1 ← Hal.rd8 (pa + (i + 1).toUInt64)
      let b2 ← Hal.rd8 (pa + (i + 2).toUInt64)
      let b3 ← Hal.rd8 (pa + (i + 3).toUInt64)
      if b0 == 13 && b1 == 10 && b2 == 13 && b3 == 10 then
        hdrEnd := i + 4
        break
  if hdrEnd == 0 then return (0, 0, false, 0)
  let mut status : UInt16 := 0
  let mut spIdx : Nat := 0
  for i in [:hdrEnd] do
    let b ← Hal.rd8 (pa + i.toUInt64)
    if b == 13 || b == 10 then break
    if b == 0x20 && spIdx == 0 then
      spIdx := i + 1
      break
  if spIdx > 0 && spIdx + 3 <= hdrEnd then
    let c0 ← Hal.rd8 (pa + spIdx.toUInt64)
    let c1 ← Hal.rd8 (pa + (spIdx + 1).toUInt64)
    let c2 ← Hal.rd8 (pa + (spIdx + 2).toUInt64)
    if c0 >= 0x30 && c0 <= 0x39 && c1 >= 0x30 && c1 <= 0x39 && c2 >= 0x30 && c2 <= 0x39 then
      status := ((c0 - 0x30).toNat * 100 + (c1 - 0x30).toNat * 10 + (c2 - 0x30).toNat).toUInt16
  let mut hasCl := false
  let mut clVal : Nat := 0
  for i in [:hdrEnd] do
    if i == 0 || (← Hal.rd8 (pa + (i - 1).toUInt64)) == 10 then
      if ← matchAsciiLowerAtMem pa i hdrEnd "content-length:" then
        hasCl := true
        let mut p := i + 15
        while p < hdrEnd do
          let ch ← Hal.rd8 (pa + p.toUInt64)
          if ch == 0x20 || ch == 0x09 then p := p + 1
          else break
        while p < hdrEnd do
          let ch ← Hal.rd8 (pa + p.toUInt64)
          if ch >= 0x30 && ch <= 0x39 then
            clVal := clVal * 10 + (ch - 0x30).toNat
            p := p + 1
          else break
        break
  return (status, hdrEnd, hasCl, clVal)

private structure TcpRxAcc where
  srvSeq : UInt32
  rxLen  : Nat := 0
  hdrEnd : Nat := 0
  status : UInt16 := 0
  hasCl  : Bool := false
  clVal  : Nat := 0
  done   : Bool := false

private def handleHttpRxSegment
    (wRef : IO.Ref WifiKexec.WdevState) (dstMacHi dstMacLo dstIp : UInt32)
    (sport dstPort : UInt16) (mySeq : UInt32)
    (rxBufPa : UInt64) (rxCap : Nat) (acc0 : TcpRxAcc)
    (seg : ParsedTcp) (eth : @& ByteArray) : BaseIO (Bool × TcpRxAcc) := do
  let w ← wRef.get
  let mut acc := acc0
  let mut rxHappened := false
  if seg.len > 0 then
    if seg.seq == acc.srvSeq then
      let space := if rxCap > acc.rxLen then rxCap - acc.rxLen else 0
      let take := if seg.len <= space then seg.len else space
      if take > 0 then
        writeSliceToPhys (rxBufPa + acc.rxLen.toUInt64) eth seg.tOff take
      acc := { acc with rxLen := acc.rxLen + take, srvSeq := acc.srvSeq + seg.len.toUInt32 }
      rxHappened := true
    else if seg.seq < acc.srvSeq && (acc.srvSeq - seg.seq).toNat < seg.len then
      let skip := (acc.srvSeq - seg.seq).toNat
      let remLen := seg.len - skip
      let space := if rxCap > acc.rxLen then rxCap - acc.rxLen else 0
      let take := if remLen <= space then remLen else space
      if take > 0 then
        writeSliceToPhys (rxBufPa + acc.rxLen.toUInt64) eth (seg.tOff + skip) take
      acc := { acc with rxLen := acc.rxLen + take, srvSeq := acc.srvSeq + remLen.toUInt32 }
      rxHappened := true
    if acc.hdrEnd == 0 && acc.rxLen >= 16 then
      let (st, he, hcl, cl) ← scanHttpHeadersMem rxBufPa acc.rxLen
      if he > 0 then
        acc := { acc with hdrEnd := he, status := st, hasCl := hcl, clVal := cl }
    let empty := ByteArray.emptyWithCapacity 0
    let ackFrm := buildIpv4TcpFrame dstMacHi dstMacLo w.myMacHi w.myMacLo w.dhcpIp dstIp
      sport dstPort mySeq acc.srvSeq 0x10 32768 empty
    let _ ← WifiKexec.txEthFrame wRef ackFrm
  if acc.hdrEnd > 0 && acc.hasCl && acc.rxLen >= acc.hdrEnd + acc.clVal then
    acc := { acc with done := true }
  else if (seg.flags &&& 0x04) != 0 then
    acc := { acc with done := true }
  else if (seg.flags &&& 0x01) != 0 then
    let srv' := acc.srvSeq + 1
    let empty := ByteArray.emptyWithCapacity 0
    let finAck := buildIpv4TcpFrame dstMacHi dstMacLo w.myMacHi w.myMacLo w.dhcpIp dstIp
      sport dstPort mySeq srv' 0x11 32768 empty
    let _ ← WifiKexec.txEthFrame wRef finAck
    acc := { acc with srvSeq := srv', done := true }
  return (rxHappened, acc)

private partial def synWaitLoop
    (wRef : IO.Ref WifiKexec.WdevState) (synFrm : @& ByteArray)
    (dstIp myIp : UInt32) (dstPort sport : UInt16) (mySeq0 : UInt32)
    (t0 nextSyn : UInt64) (rem : Nat) : BaseIO (Option UInt32) := do
  if rem == 0 then return none
  let now ← Hal.timeMs
  if now - t0 >= 2500 then return none
  let nextSyn' := if now >= nextSyn then now + 300 else nextSyn
  if now >= nextSyn then
    let _ ← WifiKexec.txEthFrame wRef synFrm
  let _ ← WifiKexec.drainTxCmpl wRef
  match ← WifiKexec.pollRxEth wRef with
  | some eth =>
    WifiKexec.maybeReplyArp wRef eth
    match parseTcpSegmentMeta eth dstIp myIp dstPort sport with
    | some seg =>
      if (seg.flags &&& 0x12) == 0x12 && seg.ack == mySeq0 then
        return some (seg.seq + 1)
      synWaitLoop wRef synFrm dstIp myIp dstPort sport mySeq0 t0 nextSyn' (rem - 1)
    | none =>
      synWaitLoop wRef synFrm dstIp myIp dstPort sport mySeq0 t0 nextSyn' (rem - 1)
  | none =>
    Hal.delayMs 2
    synWaitLoop wRef synFrm dstIp myIp dstPort sport mySeq0 t0 nextSyn' (rem - 1)

private partial def rxHttpLoop
    (wRef : IO.Ref WifiKexec.WdevState) (dstMacHi dstMacLo dstIp myIp : UInt32)
    (sport dstPort : UInt16) (mySeq : UInt32) (rxBufPa : UInt64) (rxCap : Nat)
    (t0 lastRxMs : UInt64) (acc : TcpRxAcc) (rem : Nat) : BaseIO TcpRxAcc := do
  if rem == 0 || acc.done then return acc
  let now ← Hal.timeMs
  if now - t0 >= 4500 then return acc
  if acc.rxLen > 0 && now - lastRxMs >= 900 then return acc
  let _ ← WifiKexec.drainTxCmpl wRef
  match ← WifiKexec.pollRxEth wRef with
  | some eth =>
    WifiKexec.maybeReplyArp wRef eth
    match parseTcpSegmentMeta eth dstIp myIp dstPort sport with
    | some seg =>
      let (rxOk, acc') ← handleHttpRxSegment wRef dstMacHi dstMacLo dstIp sport dstPort mySeq
        rxBufPa rxCap acc seg eth
      let lastRx' := if rxOk then now else lastRxMs
      rxHttpLoop wRef dstMacHi dstMacLo dstIp myIp sport dstPort mySeq rxBufPa rxCap t0 lastRx' acc' (rem - 1)
    | none =>
      rxHttpLoop wRef dstMacHi dstMacLo dstIp myIp sport dstPort mySeq rxBufPa rxCap t0 lastRxMs acc (rem - 1)
  | none =>
    Hal.delayMs 2
    rxHttpLoop wRef dstMacHi dstMacLo dstIp myIp sport dstPort mySeq rxBufPa rxCap t0 lastRxMs acc (rem - 1)

private def httpRequestAfterSyn
    (wRef : IO.Ref WifiKexec.WdevState) (dstMacHi dstMacLo dstIp myIp : UInt32)
    (sport dstPort : UInt16) (mySeq0 srvSeq0 : UInt32)
    (reqBytes : @& ByteArray) (rxBufPa : UInt64) (rxCap : Nat) : BaseIO (UInt16 × Nat × Nat) := do
  let w1 ← wRef.get
  let empty := ByteArray.emptyWithCapacity 0
  let ackFrm := buildIpv4TcpFrame dstMacHi dstMacLo w1.myMacHi w1.myMacLo myIp dstIp
    sport dstPort mySeq0 srvSeq0 0x10 32768 empty
  let _ ← WifiKexec.txEthFrame wRef ackFrm
  let wReq ← wRef.get
  let reqTxSlot := wReq.txSlot &&& 63
  let reqTxPa := WifiKexec.txDataPoolPa + reqTxSlot.toUInt64 * 2048
  let reqFrm := buildIpv4TcpFrame dstMacHi dstMacLo wReq.myMacHi wReq.myMacLo myIp dstIp
    sport dstPort mySeq0 srvSeq0 0x18 32768 reqBytes
  let _ ← WifiKexec.txEthFrame wRef reqFrm
  let mySeq := mySeq0 + reqBytes.size.toUInt32

  let tRx0 ← Hal.timeMs
  let acc ← rxHttpLoop wRef dstMacHi dstMacLo dstIp myIp sport dstPort mySeq rxBufPa rxCap
    tRx0 tRx0 { srvSeq := srvSeq0 } 2400

  let _ ← WifiKexec.drainTxCmpl wRef
  Hal.memzero reqTxPa 2048
  Hal.dcacheCivac reqTxPa 2048

  if acc.hdrEnd == 0 || acc.rxLen <= acc.hdrEnd then
    return (acc.status, 0, 0)
  return (acc.status, acc.hdrEnd, acc.rxLen - acc.hdrEnd)

private def httpRequestToPhysBufOnce
    (wRef : IO.Ref WifiKexec.WdevState) (dstIp : UInt32) (dstPort : UInt16)
    (reqBytes : @& ByteArray) (rxBufPa : UInt64) (rxCap : Nat) : BaseIO (UInt16 × Nat × Nat) := do
  if reqBytes.size == 0 || reqBytes.size > 1460 then return (0, 0, 0)
  match ← resolveNextHopMac wRef dstIp with
  | none => return (0, 0, 0)
  | some (dstMacHi, dstMacLo) =>
    let w0 ← wRef.get
    let myIp := w0.dhcpIp
    let sport ← nextEphemPort
    let ticks ← Hal.cntpct
    let iss : UInt32 := 0x42450000 + (ticks &&& 0xFFFF).toUInt32
    let mySeq0 : UInt32 := iss + 1
    let empty := ByteArray.emptyWithCapacity 0
    let synFrm := buildIpv4TcpFrame dstMacHi dstMacLo w0.myMacHi w0.myMacLo myIp dstIp
      sport dstPort iss 0 0x02 32768 empty
    let tSyn0 ← Hal.timeMs
    match ← synWaitLoop wRef synFrm dstIp myIp dstPort sport mySeq0 tSyn0 tSyn0 900 with
    | none => return (0, 0, 0)
    | some srvSeq0 =>
      httpRequestAfterSyn wRef dstMacHi dstMacLo dstIp myIp sport dstPort mySeq0 srvSeq0 reqBytes rxBufPa rxCap

private def httpRequestToPhysBuf
    (wRef : IO.Ref WifiKexec.WdevState) (dstIp : UInt32) (dstPort : UInt16)
    (reqBytes : @& ByteArray) (rxBufPa : UInt64) (rxCap : Nat) : BaseIO (UInt16 × Nat × Nat) := do
  let r1 ← httpRequestToPhysBufOnce wRef dstIp dstPort reqBytes rxBufPa rxCap
  if r1.1 != 0 then return r1
  Hal.delayMs 80
  httpRequestToPhysBufOnce wRef dstIp dstPort reqBytes rxBufPa rxCap

-- ============================================================================
-- Physical-Buffer Streaming JSON Parser (Chats & Messages, Zero-Heap)
-- ============================================================================

private def skipWs (pa : UInt64) (pos0 endIdx : Nat) : BaseIO Nat := do
  let mut pos := pos0
  while pos < endIdx do
    let b ← Hal.rd8 (pa + pos.toUInt64)
    if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D then pos := pos + 1
    else break
  return pos

private def hexDigitVal (b : UInt8) : Option UInt32 :=
  if b >= 0x30 && b <= 0x39 then some (b - 0x30).toUInt32
  else if b >= 0x41 && b <= 0x46 then some (b - 0x41 + 10).toUInt32
  else if b >= 0x61 && b <= 0x66 then some (b - 0x61 + 10).toUInt32
  else none

private def readJsonString (pa : UInt64) (pos0 endIdx maxOut : Nat) : BaseIO (ByteArray × Nat) := do
  if pos0 >= endIdx || (← Hal.rd8 (pa + pos0.toUInt64)) != 0x22 then
    return (ByteArray.emptyWithCapacity 0, pos0)
  let mut out := ByteArray.emptyWithCapacity (if maxOut > 0 then maxOut else 16)
  let mut p := pos0 + 1
  while p < endIdx do
    let b ← Hal.rd8 (pa + p.toUInt64)
    if b == 0x22 then
      return (out, p + 1)
    if b == 0x5C && p + 1 < endIdx then
      let e ← Hal.rd8 (pa + (p + 1).toUInt64)
      let mut pushByte : Option UInt8 := none
      let mut adv : Nat := 2
      if e == 0x22 || e == 0x5C || e == 0x2F then pushByte := some e
      else if e == 0x6E || e == 0x74 then pushByte := some 0x20
      else if e == 0x72 then pushByte := none
      else if e == 0x75 && p + 5 < endIdx then
        adv := 6
        let b2 ← Hal.rd8 (pa + (p + 2).toUInt64)
        let b3 ← Hal.rd8 (pa + (p + 3).toUInt64)
        let b4 ← Hal.rd8 (pa + (p + 4).toUInt64)
        let b5 ← Hal.rd8 (pa + (p + 5).toUInt64)
        let h0 := hexDigitVal b2
        let h1 := hexDigitVal b3
        let h2 := hexDigitVal b4
        let h3 := hexDigitVal b5
        match h0, h1, h2, h3 with
        | some d0, some d1, some d2, some d3 =>
          let cp := (d0 <<< 12) ||| (d1 <<< 8) ||| (d2 <<< 4) ||| d3
          if cp >= 0x20 && cp <= 0x7E then pushByte := some cp.toUInt8
          else if cp == 0x2018 || cp == 0x2019 then pushByte := some 0x27
          else if cp == 0x201C || cp == 0x201D then pushByte := some 0x22
          else pushByte := some 0x3F
        | _, _, _, _ => pushByte := some 0x3F
      else pushByte := some e
      if let some ch := pushByte then
        if out.size < maxOut then out := out.push ch
      p := p + adv
    else if b >= 0x80 then
      -- Collapse multi-byte UTF-8 sequence into one '?' placeholder
      p := p + 1
      while p < endIdx do
        let cont ← Hal.rd8 (pa + p.toUInt64)
        if (cont &&& 0xC0) == 0x80 then p := p + 1 else break
      if out.size < maxOut then out := out.push 0x3F
    else
      if b >= 0x20 && b <= 0x7E && out.size < maxOut then
        out := out.push b
      p := p + 1
  return (out, p)

private def skipJsonString (pa : UInt64) (pos0 endIdx : Nat) : BaseIO Nat := do
  if pos0 >= endIdx || (← Hal.rd8 (pa + pos0.toUInt64)) != 0x22 then return pos0
  let mut p := pos0 + 1
  while p < endIdx do
    let b ← Hal.rd8 (pa + p.toUInt64)
    if b == 0x5C then p := p + 2
    else if b == 0x22 then return p + 1
    else p := p + 1
  return p

private def findCompositeEnd (pa : UInt64) (pos0 endIdx : Nat) (openCh closeCh : UInt8) : BaseIO Nat := do
  if pos0 >= endIdx || (← Hal.rd8 (pa + pos0.toUInt64)) != openCh then return pos0
  let mut depth : Nat := 1
  let mut p := pos0 + 1
  while p < endIdx && depth > 0 do
    let b ← Hal.rd8 (pa + p.toUInt64)
    if b == 0x22 then
      p ← skipJsonString pa p endIdx
    else
      if b == openCh then depth := depth + 1
      else if b == closeCh then depth := depth - 1
      p := p + 1
  return p

private def skipJsonValue (pa : UInt64) (pos0 endIdx : Nat) : BaseIO Nat := do
  let p ← skipWs pa pos0 endIdx
  if p >= endIdx then return p
  let b ← Hal.rd8 (pa + p.toUInt64)
  if b == 0x22 then skipJsonString pa p endIdx
  else if b == 0x7B then findCompositeEnd pa p endIdx 0x7B 0x7D
  else if b == 0x5B then findCompositeEnd pa p endIdx 0x5B 0x5D
  else
    let mut q := p
    while q < endIdx do
      let ch ← Hal.rd8 (pa + q.toUInt64)
      if ch == 0x2C || ch == 0x7D || ch == 0x5D || ch == 0x20 || ch == 0x09 || ch == 0x0A || ch == 0x0D then
        break
      q := q + 1
    return q

private def readJsonUInt (pa : UInt64) (pos0 endIdx : Nat) : BaseIO (UInt64 × Nat) := do
  let mut p ← skipWs pa pos0 endIdx
  let mut val : UInt64 := 0
  while p < endIdx do
    let b ← Hal.rd8 (pa + p.toUInt64)
    if b >= 0x30 && b <= 0x39 then
      val := val * 10 + (b - 0x30).toUInt64
      p := p + 1
    else break
  return (val, p)

private def isTrueAtMem (pa : UInt64) (pos endIdx : Nat) : BaseIO Bool := do
  if pos + 4 > endIdx then return false
  return (← Hal.rd8 (pa + pos.toUInt64)) == 0x74 &&
    (← Hal.rd8 (pa + (pos + 1).toUInt64)) == 0x72 &&
    (← Hal.rd8 (pa + (pos + 2).toUInt64)) == 0x75 &&
    (← Hal.rd8 (pa + (pos + 3).toUInt64)) == 0x65

private def asciiEqBytes (bs : @& ByteArray) (s : String) : Bool :=
  WifiWpa.bytesEq bs s.toUTF8

private def parsePreviewText (pa : UInt64) (objStart objEnd : Nat) : BaseIO ByteArray := do
  let mut p ← skipWs pa (objStart + 1) (objEnd - 1)
  while p < objEnd - 1 do
    p ← skipWs pa p (objEnd - 1)
    if p >= objEnd - 1 then break
    let ch ← Hal.rd8 (pa + p.toUInt64)
    if ch == 0x2C then p := p + 1
    else if ch == 0x22 then
      let (key, pAfterK) ← readJsonString pa p objEnd 32
      let pCol ← skipWs pa pAfterK objEnd
      if pCol < objEnd && (← Hal.rd8 (pa + pCol.toUInt64)) == 0x3A then
        let pVal ← skipWs pa (pCol + 1) objEnd
        if asciiEqBytes key "text" && pVal < objEnd && (← Hal.rd8 (pa + pVal.toUInt64)) == 0x22 then
          let (txt, _) ← readJsonString pa pVal objEnd 55
          return txt
        p ← skipJsonValue pa pVal objEnd
      else p := pCol + 1
    else p := p + 1
  return ByteArray.emptyWithCapacity 0

private def parseOneChatObj (pa : UInt64) (objStart objEnd : Nat) : BaseIO BeeperChat := do
  let mut chat : BeeperChat := {}
  let mut p ← skipWs pa (objStart + 1) (objEnd - 1)
  while p < objEnd - 1 do
    p ← skipWs pa p (objEnd - 1)
    if p >= objEnd - 1 then break
    let ch ← Hal.rd8 (pa + p.toUInt64)
    if ch == 0x2C then p := p + 1
    else if ch == 0x22 then
      let (key, pAfterK) ← readJsonString pa p objEnd 32
      let pCol ← skipWs pa pAfterK objEnd
      if pCol >= objEnd || (← Hal.rd8 (pa + pCol.toUInt64)) != 0x3A then
        p := pCol + 1
      else
        let pVal ← skipWs pa (pCol + 1) objEnd
        if asciiEqBytes key "id" && pVal < objEnd && (← Hal.rd8 (pa + pVal.toUInt64)) == 0x22 then
          let (v, pNxt) ← readJsonString pa pVal objEnd 47
          chat := { chat with chatId := v }
          p := pNxt
        else if asciiEqBytes key "title" && pVal < objEnd && (← Hal.rd8 (pa + pVal.toUInt64)) == 0x22 then
          let (v, pNxt) ← readJsonString pa pVal objEnd 35
          chat := { chat with title := v }
          p := pNxt
        else if asciiEqBytes key "network" && pVal < objEnd && (← Hal.rd8 (pa + pVal.toUInt64)) == 0x22 then
          let (v, pNxt) ← readJsonString pa pVal objEnd 15
          chat := { chat with network := v }
          p := pNxt
        else if asciiEqBytes key "unreadCount" then
          let (u, pNxt) ← readJsonUInt pa pVal objEnd
          chat := { chat with unread := if u > 255 then 255 else u.toUInt8 }
          p := pNxt
        else if asciiEqBytes key "preview" && pVal < objEnd && (← Hal.rd8 (pa + pVal.toUInt64)) == 0x7B then
          let subEnd ← findCompositeEnd pa pVal objEnd 0x7B 0x7D
          let prev ← parsePreviewText pa pVal subEnd
          chat := { chat with preview := prev }
          p := subEnd
        else
          p ← skipJsonValue pa pVal objEnd
    else
      p := p + 1
  return chat

private def parseOneMsgObj (pa : UInt64) (objStart objEnd : Nat) : BaseIO BeeperMsg := do
  let mut msg : BeeperMsg := {}
  let mut p ← skipWs pa (objStart + 1) (objEnd - 1)
  while p < objEnd - 1 do
    p ← skipWs pa p (objEnd - 1)
    if p >= objEnd - 1 then break
    let ch ← Hal.rd8 (pa + p.toUInt64)
    if ch == 0x2C then p := p + 1
    else if ch == 0x22 then
      let (key, pAfterK) ← readJsonString pa p objEnd 32
      let pCol ← skipWs pa pAfterK objEnd
      if pCol >= objEnd || (← Hal.rd8 (pa + pCol.toUInt64)) != 0x3A then
        p := pCol + 1
      else
        let pVal ← skipWs pa (pCol + 1) objEnd
        if asciiEqBytes key "senderName" && pVal < objEnd && (← Hal.rd8 (pa + pVal.toUInt64)) == 0x22 then
          let (v, pNxt) ← readJsonString pa pVal objEnd 27
          msg := { msg with sender := v }
          p := pNxt
        else if asciiEqBytes key "text" && pVal < objEnd && (← Hal.rd8 (pa + pVal.toUInt64)) == 0x22 then
          let (v, pNxt) ← readJsonString pa pVal objEnd 127
          msg := { msg with text := v }
          p := pNxt
        else if asciiEqBytes key "isSender" then
          let isMe ← isTrueAtMem pa pVal objEnd
          msg := { msg with isSender := isMe }
          p ← skipJsonValue pa pVal objEnd
        else
          p ← skipJsonValue pa pVal objEnd
    else
      p := p + 1
  return msg

private def findItemsArrayStart (pa : UInt64) (len : Nat) : BaseIO (Nat × Nat) := do
  let p0 ← skipWs pa 0 len
  if p0 >= len then return (0, 0)
  let b0 ← Hal.rd8 (pa + p0.toUInt64)
  if b0 == 0x5B then
    let arrEnd ← findCompositeEnd pa p0 len 0x5B 0x5D
    return (p0 + 1, if arrEnd > 0 then arrEnd - 1 else len)
  if b0 != 0x7B then return (0, 0)
  let objEnd ← findCompositeEnd pa p0 len 0x7B 0x7D
  let mut p ← skipWs pa (p0 + 1) (if objEnd > 0 then objEnd - 1 else len)
  while p < objEnd - 1 do
    p ← skipWs pa p (objEnd - 1)
    if p >= objEnd - 1 then break
    let ch ← Hal.rd8 (pa + p.toUInt64)
    if ch == 0x2C then p := p + 1
    else if ch == 0x22 then
      let (key, pAfterK) ← readJsonString pa p objEnd 32
      let pCol ← skipWs pa pAfterK objEnd
      if pCol < objEnd && (← Hal.rd8 (pa + pCol.toUInt64)) == 0x3A then
        let pVal ← skipWs pa (pCol + 1) objEnd
        if asciiEqBytes key "items" && pVal < objEnd && (← Hal.rd8 (pa + pVal.toUInt64)) == 0x5B then
          let arrEnd ← findCompositeEnd pa pVal objEnd 0x5B 0x5D
          return (pVal + 1, if arrEnd > 0 then arrEnd - 1 else objEnd)
        p ← skipJsonValue pa pVal objEnd
      else p := pCol + 1
    else p := p + 1
  return (0, 0)

def parseChatsFromMem (pa : UInt64) (len : Nat) : BaseIO (List BeeperChat) := do
  let (aStart, aEnd) ← findItemsArrayStart pa len
  if aEnd <= aStart then return []
  let mut out : List BeeperChat := []
  let mut cnt : Nat := 0
  let mut p := aStart
  while p < aEnd && cnt < 6 do
    p ← skipWs pa p aEnd
    if p >= aEnd then break
    let ch ← Hal.rd8 (pa + p.toUInt64)
    if ch == 0x2C then p := p + 1
    else if ch == 0x7B then
      let oEnd ← findCompositeEnd pa p aEnd 0x7B 0x7D
      let chat ← parseOneChatObj pa p oEnd
      if chat.chatId.size > 0 then
        out := chat :: out
        cnt := cnt + 1
      p := oEnd
    else
      p ← skipJsonValue pa p aEnd
  return out.reverse

def parseMessagesFromMem (pa : UInt64) (len : Nat) : BaseIO (List BeeperMsg) := do
  let (aStart, aEnd) ← findItemsArrayStart pa len
  if aEnd <= aStart then return []
  let mut out : List BeeperMsg := []
  let mut cnt : Nat := 0
  let mut p := aStart
  while p < aEnd && cnt < 8 do
    p ← skipWs pa p aEnd
    if p >= aEnd then break
    let ch ← Hal.rd8 (pa + p.toUInt64)
    if ch == 0x2C then p := p + 1
    else if ch == 0x7B then
      let oEnd ← findCompositeEnd pa p aEnd 0x7B 0x7D
      let msg ← parseOneMsgObj pa p oEnd
      out := msg :: out
      cnt := cnt + 1
      p := oEnd
    else
      p ← skipJsonValue pa p aEnd
  return out

-- ============================================================================
-- SHM Sync (`sharedBase + 0x2000`, `struct el1_beeper_shm`)
-- ============================================================================

def syncEl1BeeperShm (sharedBase : UInt64) : BaseIO Unit := do
  if sharedBase == 0 then return ()
  let b ← beeperRef.get
  let base := sharedBase + el1BeeperShmOff
  let chatN : Nat := if b.chats.length <= 6 then b.chats.length else 6
  let msgN  : Nat := if b.msgs.length <= 8 then b.msgs.length else 8
  Hal.wr32 (base + 0) el1BeeperShmMagic
  Hal.wr32 (base + 4) b.gen
  Hal.wr16LeMem (base + 8) b.httpStatus
  Hal.wr8 (base + 10) (if b.configured then 1 else 0)
  Hal.wr8 (base + 11) b.state
  Hal.wr8 (base + 12) chatN.toUInt8
  Hal.wr8 (base + 13) msgN.toUInt8
  Hal.wr8 (base + 14) b.activeChatIdx
  Hal.wr8 (base + 15) b.totalUnread
  let hostStr :=
    if b.configured && b.hostIp != 0 then fmtIpv4 b.hostIp ++ ":" ++ Nat.repr b.hostPort.toNat
    else ""
  let _ ← writeFixedStrAscii (base + 16) 24 hostStr
  let _ ← writeFixedStrAscii (base + 40) 48 b.statusMsg
  Hal.wr64 (base + 88) 0

  for i in [:6] do
    let slotPa := base + 96 + (i.toUInt64 * 160)
    match getListAt b.chats i with
    | some c =>
      let cidLen ← writeFixedCString (slotPa + 0) 48 c.chatId
      let tLen ← writeFixedCString (slotPa + 48) 36 c.title
      let nLen ← writeFixedCString (slotPa + 84) 16 c.network
      let _ ← writeFixedCString (slotPa + 100) 56 c.preview
      Hal.wr8 (slotPa + 156) cidLen
      Hal.wr8 (slotPa + 157) tLen
      Hal.wr8 (slotPa + 158) nLen
      Hal.wr8 (slotPa + 159) c.unread
    | none =>
      Hal.memzero slotPa 160

  for i in [:8] do
    let slotPa := base + 1056 + (i.toUInt64 * 160)
    match getListAt b.msgs i with
    | some m =>
      let sLen ← writeFixedCString (slotPa + 0) 28 m.sender
      let txLen ← writeFixedCString (slotPa + 28) 128 m.text
      Hal.wr8 (slotPa + 156) sLen
      Hal.wr8 (slotPa + 157) txLen
      Hal.wr8 (slotPa + 158) (if m.isSender then 1 else 0)
      Hal.wr8 (slotPa + 159) 0
    | none =>
      Hal.memzero slotPa 160

  Hal.dcacheCivac base 2432

def getSummaryFlags : BaseIO (UInt8 × UInt16) := do
  let b ← beeperRef.get
  return (b.totalUnread, b.httpStatus)

-- ============================================================================
-- HTTP/1.0 Request Builders & Public Beeper Operations
-- ============================================================================

private def pushAscii (dst : ByteArray) (s : String) : ByteArray := Id.run do
  let utf := s.toUTF8
  let mut out := dst
  for i in [:utf.size] do
    out := out.push (utf.get! i)
  return out

private def pushBytes (dst src : @& ByteArray) : ByteArray := Id.run do
  let mut out := dst
  for i in [:src.size] do
    out := out.push (src.get! i)
  return out

private def buildBeeperGetReq (hostIp : UInt32) (hostPort : UInt16) (path : String) (token : @& ByteArray) : ByteArray :=
  let hostHdr := fmtIpv4 hostIp ++ ":" ++ Nat.repr hostPort.toNat
  let r := ByteArray.emptyWithCapacity (96 + path.length + hostHdr.length + token.size)
  let r := pushAscii r ("GET " ++ path ++ " HTTP/1.0\r\nHost: " ++ hostHdr ++ "\r\nAuthorization: Bearer ")
  let r := pushBytes r token
  pushAscii r "\r\nConnection: close\r\n\r\n"

private def buildBeeperPostMsgReq (hostIp : UInt32) (hostPort : UInt16) (chatId text : @& ByteArray)
    (token : @& ByteArray) : ByteArray :=
  let encId := urlEncodeByteArray chatId
  let escTxt := jsonEscapeByteArray text
  let body := pushAscii (pushBytes (pushAscii (ByteArray.emptyWithCapacity (12 + escTxt.size)) "{\"text\":\"") escTxt) "\"}"
  let hostHdr := fmtIpv4 hostIp ++ ":" ++ Nat.repr hostPort.toNat
  let r := ByteArray.emptyWithCapacity (180 + encId.size + token.size + body.size)
  let r := pushAscii r "POST /v1/chats/"
  let r := pushBytes r encId
  let r := pushAscii r ("/messages HTTP/1.0\r\nHost: " ++ hostHdr ++ "\r\nAuthorization: Bearer ")
  let r := pushBytes r token
  let r := pushAscii r ("\r\nContent-Type: application/json\r\nContent-Length: " ++ Nat.repr body.size ++ "\r\nConnection: close\r\n\r\n")
  pushBytes r body

def syncChats (sharedBase : UInt64) (wRef : IO.Ref WifiKexec.WdevState) : BaseIO String := do
  let b0 ← beeperRef.get
  let w ← wRef.get
  if !b0.configured || b0.hostIp == 0 || b0.token.size == 0 then
    beeperRef.set { b0 with state := 3, statusMsg := "Provision Beeper via USB", gen := b0.gen + 1 }
    syncEl1BeeperShm sharedBase
    return "BEEPER SYNC: ERR not_configured\n"
  if !w.active || w.dhcpIp == 0 then
    beeperRef.set { b0 with state := 3, statusMsg := "Join Wi-Fi first", gen := b0.gen + 1 }
    syncEl1BeeperShm sharedBase
    return "BEEPER SYNC: ERR wifi_down\n"

  let req := buildBeeperGetReq b0.hostIp b0.hostPort "/v1/chats?limit=6" b0.token
  let hostIp := b0.hostIp
  let hostPort := b0.hostPort
  beeperRef.set { b0 with state := 1, statusMsg := "Syncing chats...", gen := b0.gen + 1 }
  syncEl1BeeperShm sharedBase
  let (st, bOff, bLen) ← httpRequestToPhysBuf wRef hostIp hostPort req hwRxBufPa hwRxBufCap
  if st != 200 || bLen == 0 then
    let bErr ← beeperRef.get
    beeperRef.set { bErr with httpStatus := st, state := 3, statusMsg := "HTTP " ++ Nat.repr st.toNat, gen := bErr.gen + 1 }
    syncEl1BeeperShm sharedBase
    return "BEEPER SYNC: ERR http=" ++ Nat.repr st.toNat ++ " len=" ++ Nat.repr bLen ++ "\n"

  let chats ← parseChatsFromMem (hwRxBufPa + bOff.toUInt64) bLen
  let mut totUnread : Nat := 0
  for c in chats do
    totUnread := totUnread + c.unread.toNat
  let u8 : UInt8 := if totUnread > 255 then 255 else totUnread.toUInt8
  let bDone ← beeperRef.get
  beeperRef.set { bDone with
    httpStatus := st
    state := 2
    chats := chats
    totalUnread := u8
    statusMsg := "Synced " ++ Nat.repr chats.length ++ " chats"
    gen := bDone.gen + 1
  }
  syncEl1BeeperShm sharedBase
  return "BEEPER SYNC: OK http=" ++ Nat.repr st.toNat ++ " chats=" ++ Nat.repr chats.length ++
    " unread=" ++ Nat.repr u8.toNat ++ "\n"

def syncMessages (sharedBase : UInt64) (wRef : IO.Ref WifiKexec.WdevState) (chatIdx : UInt8) : BaseIO String := do
  let b0 ← beeperRef.get
  let w ← wRef.get
  if !b0.configured || b0.hostIp == 0 || b0.token.size == 0 then
    return "BEEPER MSGS: ERR not_configured\n"
  if !w.active || w.dhcpIp == 0 then
    return "BEEPER MSGS: ERR wifi_down\n"
  let idx := chatIdx.toNat
  let some chat := getListAt b0.chats idx
    | return "BEEPER MSGS: ERR bad_chat_idx\n"
  let encId := urlEncodeByteArray chat.chatId
  let encStr := match String.fromUTF8? encId with | some s => s | none => ""
  let path := "/v1/chats/" ++ encStr ++ "/messages?limit=8"
  let req := buildBeeperGetReq b0.hostIp b0.hostPort path b0.token
  let hostIp := b0.hostIp
  let hostPort := b0.hostPort

  let b1 ← beeperRef.get
  beeperRef.set { b1 with activeChatIdx := chatIdx, state := 1, statusMsg := "Loading messages...", gen := b1.gen + 1 }
  syncEl1BeeperShm sharedBase
  let (st, bOff, bLen) ← httpRequestToPhysBuf wRef hostIp hostPort req hwRxBufPa hwRxBufCap
  if st != 200 || bLen == 0 then
    let bErr ← beeperRef.get
    beeperRef.set { bErr with httpStatus := st, state := 3, statusMsg := "Msg HTTP " ++ Nat.repr st.toNat, gen := bErr.gen + 1 }
    syncEl1BeeperShm sharedBase
    return "BEEPER MSGS: ERR http=" ++ Nat.repr st.toNat ++ "\n"

  let msgs ← parseMessagesFromMem (hwRxBufPa + bOff.toUInt64) bLen
  let bDone ← beeperRef.get
  beeperRef.set { bDone with
    httpStatus := st
    state := 2
    activeChatIdx := chatIdx
    msgs := msgs
    statusMsg := "Loaded " ++ Nat.repr msgs.length ++ " msgs"
    gen := bDone.gen + 1
  }
  syncEl1BeeperShm sharedBase
  return "BEEPER MSGS: OK http=" ++ Nat.repr st.toNat ++ " chat=" ++ Nat.repr idx ++ " msgs=" ++ Nat.repr msgs.length ++ "\n"

def sendReplyFromEl1Shm (sharedBase : UInt64) (wRef : IO.Ref WifiKexec.WdevState) : BaseIO String := do
  if sharedBase == 0 then return "BEEPER SEND: ERR no_shared\n"
  let reqPa := sharedBase + el1BeeperReqOff
  Hal.dcacheCivac reqPa 256
  let chatIdx ← Hal.rd8 (reqPa + 0)
  let mLen := (← Hal.rd8 (reqPa + 1)).toNat
  let text ← if mLen > 0 && mLen <= 120 then Hal.readBytes (reqPa + 4) mLen.toUInt32 else pure (ByteArray.emptyWithCapacity 0)
  Hal.memzero reqPa 256
  Hal.dcacheCivac reqPa 256
  if text.size == 0 then
    return "BEEPER SEND: ERR empty_msg\n"
  let b0 ← beeperRef.get
  let w ← wRef.get
  if !b0.configured || !w.active || w.dhcpIp == 0 then
    return "BEEPER SEND: ERR offline\n"
  let idx := chatIdx.toNat
  let some chat := getListAt b0.chats idx
    | return "BEEPER SEND: ERR bad_chat_idx\n"
  let chatIdCopy := pushBytes (ByteArray.emptyWithCapacity chat.chatId.size) chat.chatId
  let tokCopy := pushBytes (ByteArray.emptyWithCapacity b0.token.size) b0.token
  let hostIp := b0.hostIp
  let hostPort := b0.hostPort

  let b1 ← beeperRef.get
  beeperRef.set { b1 with state := 1, statusMsg := "Sending reply...", gen := b1.gen + 1 }
  syncEl1BeeperShm sharedBase
  let req := buildBeeperPostMsgReq hostIp hostPort chatIdCopy text tokCopy
  let (st, _, _) ← httpRequestToPhysBuf wRef hostIp hostPort req hwRxBufPa hwRxBufCap
  if st == 200 || st == 201 || st == 202 then
    let _ ← syncMessages sharedBase wRef chatIdx
    return "BEEPER SEND: OK http=" ++ Nat.repr st.toNat ++ "\n"
  let bErr ← beeperRef.get
  beeperRef.set { bErr with httpStatus := st, state := 3, statusMsg := "Send HTTP " ++ Nat.repr st.toNat, gen := bErr.gen + 1 }
  syncEl1BeeperShm sharedBase
  return "BEEPER SEND: ERR http=" ++ Nat.repr st.toNat ++ "\n"

def provision
    (sharedBase : UInt64) (wRef : IO.Ref WifiKexec.WdevState)
    (hostIp : UInt32) (hostPort : UInt16) (token : @& ByteArray) : BaseIO String := do
  if hostIp == 0 || hostPort == 0 || token.size == 0 || token.size > 96 then
    return "BEEPER CFG: ERR bad_args\n"
  let b0 ← beeperRef.get
  let tokCopy := pushBytes (ByteArray.emptyWithCapacity token.size) token
  beeperRef.set { b0 with
    configured := true
    hostIp := hostIp
    hostPort := hostPort
    hostMacHi := 0
    hostMacLo := 0
    hostMacIp := 0
    token := tokCopy
    state := 0
    statusMsg := "Configured"
    gen := b0.gen + 1
  }
  syncEl1BeeperShm sharedBase
  let w ← wRef.get
  if w.active && w.dhcpIp != 0 then
    let sMsg ← syncChats sharedBase wRef
    return "BEEPER CFG: OK port=" ++ Nat.repr hostPort.toNat ++ " -> " ++ sMsg
  return "BEEPER CFG: OK port=" ++ Nat.repr hostPort.toNat ++ " waiting_wifi=1\n"

-- ============================================================================
-- QEMU Self-Test
-- ============================================================================

def selfTestBeeper (scratchBase : UInt64) : BaseIO Bool := do
  let enc := urlEncodeByteArray "!eT:abc_1-2.3~".toUTF8
  let encOk := asciiEqBytes enc "%21eT%3Aabc_1-2.3~"
  let esc := jsonEscapeByteArray "hi \"a\"\\b\nc".toUTF8
  let escOk := asciiEqBytes esc "hi \\\"a\\\"\\\\b c"

  let chatsJson := ("{\"items\":[{\"id\":\"!r1:beeper.com\",\"title\":\"Alice Smith\",\"network\":\"iMessage\",\"unreadCount\":2,\"participants\":{\"items\":[{\"id\":\"!fake:id\",\"fullName\":\"ShouldNotClobber\"}]},\"preview\":{\"text\":\"Hey there\"}}]}").toUTF8
  let bufPa := scratchBase + 0x20000
  Hal.writeBytes bufPa chatsJson 0 chatsJson.size.toUInt32
  let chats ← parseChatsFromMem bufPa chatsJson.size
  let chatsOk :=
    match getListAt chats 0 with
    | some c =>
      asciiEqBytes c.chatId "!r1:beeper.com" &&
      asciiEqBytes c.title "Alice Smith" &&
      asciiEqBytes c.network "iMessage" &&
      asciiEqBytes c.preview "Hey there" &&
      c.unread == 2
    | none => false

  let msgsJson := ("{\"items\":[{\"senderName\":\"Alice\",\"text\":\"Newest msg\",\"isSender\":false},{\"senderName\":\"Me\",\"text\":\"Older msg\",\"isSender\":true}]}").toUTF8
  Hal.writeBytes bufPa msgsJson 0 msgsJson.size.toUInt32
  let msgs ← parseMessagesFromMem bufPa msgsJson.size
  let msgsOk :=
    match getListAt msgs 0, getListAt msgs 1 with
    | some m0, some m1 =>
      asciiEqBytes m0.text "Older msg" && m0.isSender &&
      asciiEqBytes m1.text "Newest msg" && !m1.isSender
    | _, _ => false

  let ok := encOk && escOk && chatsOk && msgsOk
  Console.puts scratchBase "QEMU Beeper     : "
  Console.println scratchBase (if ok then "PASS" else "FAIL")
  return ok

end Beeper

end SiloEl2
