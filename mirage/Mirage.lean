/-! Minimal MirageOS/Solo5-style Freestanding EL1 Device Interface for Lean 4.
    Zero graphics, zero fonts, zero libc, zero MMIO: talks only to Silo EL2
    via bounded HVC calls and lock-free SPSC Stage-2 shared rings. -/

namespace Mirage

namespace Console

@[extern "mirage_console_puts"]
opaque puts (s : @& String) : BaseIO Unit

@[inline] def println (s : String) : BaseIO Unit := do
  puts s
  puts "\n"

end Console

namespace Clock

@[extern "mirage_time_ms"]
opaque timeMs : BaseIO UInt64

end Clock

namespace Yield

@[extern "mirage_yield"]
opaque yield : BaseIO Unit

end Yield

namespace Net

@[extern "mirage_net_mac"]
opaque mac : BaseIO ByteArray

@[extern "mirage_net_rx"]
opaque recv : BaseIO ByteArray

@[extern "mirage_net_tx"]
opaque send (frame : @& ByteArray) : BaseIO Bool

@[extern "mirage_net_loopback_inject"]
opaque loopbackInject (frame : @& ByteArray) : BaseIO Bool

@[extern "mirage_net_link_up"]
opaque linkUp : BaseIO Bool

@[extern "mirage_net_ip"]
opaque ipv4 : BaseIO UInt32

@[extern "mirage_net_gw"]
opaque gwIp : BaseIO UInt32

@[extern "mirage_net_mask"]
opaque netmask : BaseIO UInt32

@[extern "mirage_net_dns"]
opaque dnsIp : BaseIO UInt32

def formatIp4 (ip : UInt32) : String :=
  let b0 := ((ip >>> 24) &&& 0xFF).toNat
  let b1 := ((ip >>> 16) &&& 0xFF).toNat
  let b2 := ((ip >>> 8) &&& 0xFF).toNat
  let b3 := (ip &&& 0xFF).toNat
  Nat.repr b0 ++ "." ++ Nat.repr b1 ++ "." ++ Nat.repr b2 ++ "." ++ Nat.repr b3

end Net

namespace Heap

@[extern "mirage_heap_live_bytes"]
opaque liveBytes : BaseIO UInt64

@[extern "mirage_heap_peak_bytes"]
opaque peakBytes : BaseIO UInt64

end Heap

namespace Exit

@[extern "mirage_exit"]
opaque exit (code : UInt64) : BaseIO Unit

end Exit

end Mirage
