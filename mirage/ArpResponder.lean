import Mirage

/-! Example 2: Pure-Lean MirageOS-style L2 Ethernet / ARP Responder EL1 Unikernel.
    Parses and crafts 42-byte IEEE 802.3 + ARP frames purely in Lean 4 `ByteArray`
    over the lock-free Stage-2 `ln_spsc_l2_{rx,tx}` rings. Zero C networking, zero UI. -/

private def be16 (b : ByteArray) (off : Nat) : UInt16 :=
  ((b.get! off).toUInt16 <<< 8) ||| (b.get! (off + 1)).toUInt16

private def pushBe16 (arr : ByteArray) (v : UInt16) : ByteArray :=
  (arr.push ((v >>> 8).toUInt8)).push (v.toUInt8)

private def pushBytes (dst : ByteArray) (src : ByteArray) (off len : Nat) : ByteArray := Id.run do
  let mut out := dst
  for i in [:len] do
    out := out.push (src.get! (off + i))
  return out

private def pushIp4 (arr : ByteArray) (a b c d : UInt8) : ByteArray :=
  (((arr.push a).push b).push c).push d

private def bytesEqSlice (a : ByteArray) (offA : Nat) (b : ByteArray) (offB len : Nat) : Bool := Id.run do
  for i in [:len] do
    if a.get! (offA + i) != b.get! (offB + i) then
      return false
  return true

/-- Build a 42-byte Ethernet + ARP Request frame asking for 10.0.2.15 from 10.0.2.2. -/
private def buildArpRequest : ByteArray := Id.run do
  let mut f := ByteArray.emptyWithCapacity 42
  -- Dst MAC: ff:ff:ff:ff:ff:ff
  for _ in [:6] do
    f := f.push 0xFF
  -- Src MAC: 52:54:00:12:34:56
  f := (((((f.push 0x52).push 0x54).push 0x00).push 0x12).push 0x34).push 0x56
  -- Ethertype 0x0806 (ARP)
  f := pushBe16 f 0x0806
  -- HTYPE=1, PTYPE=0x0800, HLEN=6, PLEN=4, OPER=1 (Request)
  f := pushBe16 f 1
  f := pushBe16 f 0x0800
  f := (f.push 6).push 4
  f := pushBe16 f 1
  -- Sender MAC + IP (10.0.2.2)
  f := (((((f.push 0x52).push 0x54).push 0x00).push 0x12).push 0x34).push 0x56
  f := pushIp4 f 10 0 2 2
  -- Target MAC (00..) + IP (10.0.2.15)
  for _ in [:6] do
    f := f.push 0
  f := pushIp4 f 10 0 2 15
  return f

/-- Handle an incoming Ethernet frame; if ARP Request for 10.0.2.15, build 42-byte Reply. -/
private def handleArpFrame (frame myMac : ByteArray) : Option ByteArray :=
  if frame.size < 42 then none
  else if be16 frame 12 != 0x0806 then none
  else if be16 frame 14 != 1 || be16 frame 16 != 0x0800 then none
  else if frame.get! 18 != 6 || frame.get! 19 != 4 then none
  else if be16 frame 20 != 2 then
    -- ARP Request (oper == 1) targeting our IP 10.0.2.15
    if be16 frame 20 == 1 &&
       frame.get! 38 == 10 && frame.get! 39 == 0 && frame.get! 40 == 2 && frame.get! 41 == 15 then
      some <| Id.run do
        let mut r := ByteArray.emptyWithCapacity 42
        r := pushBytes r frame 22 6       -- Eth dst = requester MAC
        r := pushBytes r myMac 0 6        -- Eth src = our MAC
        r := pushBe16 r 0x0806            -- Ethertype ARP
        r := pushBe16 r 1                 -- HTYPE Ethernet
        r := pushBe16 r 0x0800            -- PTYPE IPv4
        r := (r.push 6).push 4            -- HLEN=6, PLEN=4
        r := pushBe16 r 2                 -- OPER=2 (Reply)
        r := pushBytes r myMac 0 6        -- SHA = our MAC
        r := pushBytes r frame 38 4       -- SPA = 10.0.2.15
        r := pushBytes r frame 22 6       -- THA = requester MAC
        r := pushBytes r frame 28 4       -- TPA = requester IP
        return r
    else
      none
  else
    none

@[export mirage_main]
def mirageMain : BaseIO UInt64 := do
  let t0 ← Mirage.Clock.timeMs
  let myMac ← Mirage.Net.mac
  let req := buildArpRequest
  let injected ← Mirage.Net.loopbackInject req
  if !injected then
    Mirage.Console.println "[MIRAGE/ARP] FAIL inject"
    return 1
  let rx ← Mirage.Net.recv
  match handleArpFrame rx myMac with
  | none =>
    Mirage.Console.println "[MIRAGE/ARP] FAIL parse"
    return 2
  | some reply =>
    let okLen := reply.size == 42
    let okEth := be16 reply 12 == 0x0806
    let okOp  := be16 reply 20 == 2
    let okMac := bytesEqSlice reply 22 myMac 0 6
    let okTpa := reply.get! 38 == 10 && reply.get! 39 == 0 && reply.get! 40 == 2 && reply.get! 41 == 2
    let sent ← Mirage.Net.send reply
    let t1 ← Mirage.Clock.timeMs
    let live ← Mirage.Heap.liveBytes
    let peak ← Mirage.Heap.peakBytes
    if okLen && okEth && okOp && okMac && okTpa && sent then
      Mirage.Console.puts "[MIRAGE/ARP] PASS rx=42B tx=42B dt_ms="
      Mirage.Console.puts (Nat.repr (t1 - t0).toNat)
      Mirage.Console.puts " heap_live="
      Mirage.Console.puts (Nat.repr live.toNat)
      Mirage.Console.puts "B heap_peak="
      Mirage.Console.puts (Nat.repr peak.toNat)
      Mirage.Console.println "B"
      return 0
    else
      Mirage.Console.println "[MIRAGE/ARP] FAIL verify"
      return 3
