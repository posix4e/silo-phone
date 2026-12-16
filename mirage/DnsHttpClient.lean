import Mirage
import MirageNet

/-! Pure Lean 4 MirageOS DNS + HTTP Client Unikernel.
    - When `Mirage.Net.linkUp` is true (live Pixel 10a Wi-Fi): performs real ARP
      resolution for the gateway/DNS, DNS A-record query for `example.com`, and
      TCP 3-way handshake + HTTP/1.0 GET purely in Lean 4 over BCM4390 L2 rings.
    - When `linkUp` is false (offline QEMU `-initrd` test): exercises exact same
      ARP/DNS/TCP/HTTP packet builders & parsers via `loopbackInject`. -/

open Mirage.NetStack

private def ip4U32 (a b c d : UInt8) : UInt32 :=
  (a.toUInt32 <<< 24) ||| (b.toUInt32 <<< 16) ||| (c.toUInt32 <<< 8) ||| d.toUInt32

private def runLoopbackSelftest (myMac : ByteArray) (t0 : UInt64) : BaseIO UInt64 := do
  let myIp := ip4U32 10 0 2 15
  let gwIp := ip4U32 10 0 2 2
  let gwMac := ((((ByteArray.emptyWithCapacity 6 |>.push 0x52 |>.push 0x54).push 0x00).push 0x12).push 0x34).push 0x56
  let pubIp := ip4U32 93 184 215 14

  -- 1. Inject synthetic ARP Reply from gwIp -> myMac
  let mut arp := ByteArray.emptyWithCapacity 42
  arp := pushSlice arp myMac 0 6
  arp := pushSlice arp gwMac 0 6
  arp := pushBe16 arp 0x0806
  arp := pushBe16 arp 1
  arp := pushBe16 arp 0x0800
  arp := (arp.push 6).push 4
  arp := pushBe16 arp 2
  arp := pushSlice arp gwMac 0 6
  arp := pushBe32 arp gwIp
  arp := pushSlice arp myMac 0 6
  arp := pushBe32 arp myIp
  let _ ← Mirage.Net.loopbackInject arp
  let rxArp ← Mirage.Net.recv
  let some parsedMac := parseArpReply rxArp gwIp
    | do Mirage.Console.println "[MIRAGE/NET] FAIL loopback arp"; return 1
  if !bytesEqSlice parsedMac 0 gwMac 0 6 then
    Mirage.Console.println "[MIRAGE/NET] FAIL loopback arp mac"
    return 1

  -- 2. Inject synthetic DNS A response: example.com -> 93.184.215.14
  let qPkt := buildDnsQueryA 0x5110 ["example", "com"]
  let mut dnsResp := ByteArray.emptyWithCapacity 64
  dnsResp := pushBe16 dnsResp 0x5110
  dnsResp := pushBe16 dnsResp 0x8180
  dnsResp := pushBe16 dnsResp 1
  dnsResp := pushBe16 dnsResp 1
  dnsResp := pushBe16 dnsResp 0
  dnsResp := pushBe16 dnsResp 0
  dnsResp := pushSlice dnsResp qPkt 12 (qPkt.size - 12)
  dnsResp := pushBe16 dnsResp 0xC00C -- name pointer to offset 12
  dnsResp := pushBe16 dnsResp 1      -- TYPE A
  dnsResp := pushBe16 dnsResp 1      -- CLASS IN
  dnsResp := pushBe32 dnsResp 60     -- TTL
  dnsResp := pushBe16 dnsResp 4      -- RDLENGTH
  dnsResp := pushBe32 dnsResp pubIp
  let dnsEth := buildIpv4Udp gwMac myMac gwIp myIp 53 53053 dnsResp
  let _ ← Mirage.Net.loopbackInject dnsEth
  let rxDns ← Mirage.Net.recv
  let some (_, _, udpPay) := parseIpv4Udp rxDns myIp 53053
    | do Mirage.Console.println "[MIRAGE/NET] FAIL loopback udp"; return 2
  let some resolved := parseDnsAnswerA udpPay 0x5110
    | do Mirage.Console.println "[MIRAGE/NET] FAIL loopback dns"; return 2

  -- 3. Inject synthetic TCP HTTP response
  let httpBody := pushAscii (ByteArray.emptyWithCapacity 32) "HTTP/1.1 200 OK\r\n\r\nHello Mirage"
  let tcpEth := buildIpv4Tcp gwMac myMac pubIp myIp 80 54321 0xCAFE0001 0x51100002 0x18 8192 httpBody
  let _ ← Mirage.Net.loopbackInject tcpEth
  let rxTcp ← Mirage.Net.recv
  let some seg := parseIpv4Tcp rxTcp pubIp myIp 80 54321
    | do Mirage.Console.println "[MIRAGE/NET] FAIL loopback tcp"; return 3
  let stLine := extractStatusLine seg.payload

  let t1 ← Mirage.Clock.timeMs
  let live ← Mirage.Heap.liveBytes
  let peak ← Mirage.Heap.peakBytes
  Mirage.Console.puts "[MIRAGE/NET] LOOPBACK PASS arp=OK dns=example.com->"
  Mirage.Console.puts (Mirage.Net.formatIp4 resolved)
  Mirage.Console.puts " http=\""
  Mirage.Console.puts stLine
  Mirage.Console.puts "\" rx="
  Mirage.Console.puts (Nat.repr seg.payload.size)
  Mirage.Console.puts "B dt_ms="
  Mirage.Console.puts (Nat.repr (t1 - t0).toNat)
  Mirage.Console.puts " heap_live="
  Mirage.Console.puts (Nat.repr live.toNat)
  Mirage.Console.puts "B heap_peak="
  Mirage.Console.puts (Nat.repr peak.toNat)
  Mirage.Console.println "B"
  return 0

@[export mirage_main]
def mirageMain : BaseIO UInt64 := do
  let t0 ← Mirage.Clock.timeMs
  let myMac ← Mirage.Net.mac
  let up ← Mirage.Net.linkUp
  let myIp ← Mirage.Net.ipv4
  if !up || myIp == 0 then
    return ← runLoopbackSelftest myMac t0

  let gwIp ← Mirage.Net.gwIp
  let mask ← Mirage.Net.netmask
  let dnsIp ← Mirage.Net.dnsIp
  let cfIp := ip4U32 1 1 1 1
  let nextHopIp := if gwIp != 0 then gwIp else if dnsIp != 0 then dnsIp else cfIp

  let some gwMac ← arpResolve myMac myIp nextHopIp 900
    | do Mirage.Console.println "[MIRAGE/NET] FAIL live arp"; return 1

  let mut useDns := if dnsIp != 0 then dnsIp else cfIp
  let mut dnsMac := gwMac
  if useDns != nextHopIp && mask != 0 && (useDns &&& mask) == (myIp &&& mask) then
    match ← arpResolve myMac myIp useDns 600 with
    | some m => dnsMac := m
    | none =>
      useDns := cfIp
      dnsMac := gwMac

  let srcUdp : UInt16 := (52000 + (t0.toNat % 4000)).toUInt16
  let mut resolvedOpt ← dnsResolveA myMac dnsMac myIp useDns ["example", "com"] 0x5110 srcUdp 1000
  if resolvedOpt.isNone && useDns != cfIp then
    resolvedOpt ← dnsResolveA myMac gwMac myIp cfIp ["example", "com"] 0x5111 (srcUdp + 1) 1000

  let some resolvedIp := resolvedOpt
    | do Mirage.Console.println "[MIRAGE/NET] FAIL live dns"; return 2

  let srcTcp : UInt16 := (56000 + (t0.toNat % 4000)).toUInt16
  let some (stLine, rxBytes) ← httpGet myMac gwMac myIp resolvedIp "example.com" "/" srcTcp 1800
    | do
      Mirage.Console.puts "[MIRAGE/NET] FAIL live http dns=example.com->"
      Mirage.Console.println (Mirage.Net.formatIp4 resolvedIp)
      return 3

  let t1 ← Mirage.Clock.timeMs
  let live ← Mirage.Heap.liveBytes
  let peak ← Mirage.Heap.peakBytes
  Mirage.Console.puts "[MIRAGE/NET] LIVE PASS arp=OK dns=example.com->"
  Mirage.Console.puts (Mirage.Net.formatIp4 resolvedIp)
  Mirage.Console.puts " http=\""
  Mirage.Console.puts stLine
  Mirage.Console.puts "\" rx="
  Mirage.Console.puts (Nat.repr rxBytes)
  Mirage.Console.puts "B dt_ms="
  Mirage.Console.puts (Nat.repr (t1 - t0).toNat)
  Mirage.Console.puts " heap_live="
  Mirage.Console.puts (Nat.repr live.toNat)
  Mirage.Console.puts "B heap_peak="
  Mirage.Console.puts (Nat.repr peak.toNat)
  Mirage.Console.println "B"
  return 0
