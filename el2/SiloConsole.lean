import SiloHal

/-! Pure Lean 4 UART Console, Boot Log Ring & EL1 MirageOS Console Capture.
    Stores ring/capture state cleanly in fixed RAM scratch above EL2 heap
    (`scratchBase` = `0x46400000` QEMU / `0x86400000` Pixel) with zero C globals. -/

namespace SiloEl2Core

namespace Console

/- Layout inside 64 KiB `scratchBase` (`0x46400000` / `0x86400000`):
     +0x0000..+0x3FFF : 16 KiB `bootLog` ASCII bytes
     +0x4000..+0x41FF : 512 B `el1ConCap` capture buffer
     +0x4200..+0x42FF : header scalars (each 8 B aligned LE):
       +0x4200 = uartBase
       +0x4208 = bootLogLen
       +0x4210 = el1ConCapLen
-/
def bootLogOff      : UInt64 := 0x0000
def bootLogCap      : Nat    := 16384
def el1CapOff       : UInt64 := 0x4000
def el1CapMax       : Nat    := 512
def hdrUartOff      : UInt64 := 0x4200
def hdrBootLenOff   : UInt64 := 0x4208
def hdrEl1CapLenOff : UInt64 := 0x4210

def init (scratchBase uartBase : UInt64) : BaseIO Unit := do
  Hal.memzero scratchBase 0x4300
  Hal.wr64 (scratchBase + hdrUartOff) uartBase

def uartPutc (scratchBase : UInt64) (b : UInt8) : BaseIO Unit := do
  let uart ← Hal.rd64 (scratchBase + hdrUartOff)
  if uart != 0 then
    for _ in [:100000] do
      let fr ← Hal.rd32 (uart + 0x18)
      if (fr &&& 0x20) == 0 then break
    Hal.wr32 uart b.toUInt32

def emitByte (scratchBase : UInt64) (b : UInt8) (toBootLog : Bool := true) : BaseIO Unit := do
  if b == 10 then
    uartPutc scratchBase 13
  uartPutc scratchBase b
  if toBootLog then
    let len ← Hal.rd64 (scratchBase + hdrBootLenOff)
    if len.toNat + 1 < bootLogCap then
      Hal.wr8 (scratchBase + bootLogOff + len) b
      Hal.wr64 (scratchBase + hdrBootLenOff) (len + 1)

def puts (scratchBase : UInt64) (s : String) : BaseIO Unit := do
  let utf := s.toUTF8
  for i in [:utf.size] do
    emitByte scratchBase (utf.get! i) true

def println (scratchBase : UInt64) (s : String) : BaseIO Unit := do
  puts scratchBase s
  emitByte scratchBase 10 true

def putDec (scratchBase : UInt64) (n : UInt64) : BaseIO Unit :=
  puts scratchBase (Nat.repr n.toNat)

def hex64Str (v : UInt64) : String := Id.run do
  let digits := "0123456789abcdef".toUTF8
  let mut chars : List Char := []
  for i in [:16] do
    let nib := ((v >>> ((15 - i).toUInt64 * 4)) &&& 0xF).toNat
    chars := Char.ofNat (digits.get! nib).toNat :: chars
  return "0x" ++ String.ofList chars.reverse

def putHex64 (scratchBase : UInt64) (v : UInt64) : BaseIO Unit :=
  puts scratchBase (hex64Str v)

def bootLogLen (scratchBase : UInt64) : BaseIO UInt32 := do
  return (← Hal.rd64 (scratchBase + hdrBootLenOff)).toUInt32

def clearEl1Capture (scratchBase : UInt64) : BaseIO Unit := do
  Hal.wr64 (scratchBase + hdrEl1CapLenOff) 0
  Hal.wr8 (scratchBase + el1CapOff) 0

def pushEl1Capture (scratchBase : UInt64) (b : UInt8) : BaseIO Unit := do
  let len ← Hal.rd64 (scratchBase + hdrEl1CapLenOff)
  if len.toNat + 1 < el1CapMax then
    Hal.wr8 (scratchBase + el1CapOff + len) b
    Hal.wr64 (scratchBase + hdrEl1CapLenOff) (len + 1)

def readEl1Capture (scratchBase : UInt64) : BaseIO ByteArray := do
  let len ← Hal.rd64 (scratchBase + hdrEl1CapLenOff)
  if len == 0 then return ByteArray.emptyWithCapacity 0
  Hal.readBytes (scratchBase + el1CapOff) len.toUInt32

end Console

end SiloEl2Core
