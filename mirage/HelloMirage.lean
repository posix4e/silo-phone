import Mirage

/-! Example 1: Ultra-tiny MirageOS-style EL1 Unikernel (~4-10 KiB).
    Zero graphics, zero fonts, zero filesystem, zero libc. -/

private def fib (n : Nat) (a b : UInt64) : UInt64 :=
  match n with
  | 0 => a
  | k + 1 => fib k b (a + b)

@[export mirage_main]
def mirageMain : BaseIO UInt64 := do
  let t0 ← Mirage.Clock.timeMs
  let f30 := fib 30 0 1
  let live ← Mirage.Heap.liveBytes
  let peak ← Mirage.Heap.peakBytes
  let t1 ← Mirage.Clock.timeMs
  Mirage.Console.puts "[MIRAGE/HELLO] boot_ms="
  Mirage.Console.puts (Nat.repr t0.toNat)
  Mirage.Console.puts " fib30="
  Mirage.Console.puts (Nat.repr f30.toNat)
  Mirage.Console.puts " heap_live="
  Mirage.Console.puts (Nat.repr live.toNat)
  Mirage.Console.puts "B heap_peak="
  Mirage.Console.puts (Nat.repr peak.toNat)
  Mirage.Console.puts "B dt_ms="
  Mirage.Console.println (Nat.repr (t1 - t0).toNat)
  return 0
