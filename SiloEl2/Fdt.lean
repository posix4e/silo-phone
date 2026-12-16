import SiloEl2.Hal

/-! Pure Lean 4 Flattened Device Tree (DTB / FDT) Parser with Stack-Allocated Cursor Structs. -/

namespace SiloEl2

namespace Fdt

private def fdtMagic   : UInt32 := 0xD00DFEED
private def beginNode  : UInt32 := 1
private def endNode    : UInt32 := 2
private def propTag    : UInt32 := 3
private def nopTag     : UInt32 := 4
private def endTag     : UInt32 := 9

/-- Stack-allocatable fixed-layout DTB header metadata. -/
private structure FdtHdr where
  structBase  : UInt64
  structEnd   : UInt64
  stringsBase : UInt64

structure FdtInfo where
  isQemuVirt  : Bool := false
  isStallion  : Bool := false
  uartBase    : UInt64 := 0
  initrdStart : UInt64 := 0
  initrdEnd   : UInt64 := 0
  model       : String := ""

@[inline] private def align4 (off : UInt64) : UInt64 :=
  (off + 3) &&& (~~~(3 : UInt64))

private def readCstr (base : UInt64) (maxBytes : Nat := 128) : BaseIO String := do
  let mut chars : List Char := []
  for i in [:maxBytes] do
    let b ← Hal.rd8 (base + i.toUInt64)
    if b == 0 then break
    chars := Char.ofNat b.toNat :: chars
  return String.ofList chars.reverse

private def eqCstr (base : UInt64) (target : String) : BaseIO Bool := do
  let utf := target.toUTF8
  for i in [:utf.size] do
    let b ← Hal.rd8 (base + i.toUInt64)
    if b != utf.get! i then return false
  let term ← Hal.rd8 (base + utf.size.toUInt64)
  return term == 0

private def startsWithCstr (base : UInt64) (prefixStr : String) : BaseIO Bool := do
  let utf := prefixStr.toUTF8
  for i in [:utf.size] do
    let b ← Hal.rd8 (base + i.toUInt64)
    if b != utf.get! i then return false
  return true

@[inline] private def asciiLower (b : UInt8) : UInt8 :=
  if b >= 65 && b <= 90 then b + 32 else b

private def containsAsciiCi (hay needle : String) : Bool :=
  let h := hay.toUTF8
  let n := needle.toUTF8
  if n.size == 0 || n.size > h.size then false
  else Id.run do
    for i in [:h.size - n.size + 1] do
      let mut ok := true
      for j in [:n.size] do
        if asciiLower (h.get! (i + j)) != asciiLower (n.get! j) then
          ok := false
          break
      if ok then return true
    return false

private def readRegAddr (valPa len : UInt64) : BaseIO UInt64 := do
  if len >= 8 then Hal.rdBe64 valPa
  else if len >= 4 then return (← Hal.rdBe32 valPa).toUInt64
  else return 0

@[noinline] private def checkBounds (hdr : @& FdtHdr) (p : UInt64) : Bool :=
  p >= hdr.structBase && p + 4 <= hdr.structEnd

partial def discover (fdtPa : UInt64) : BaseIO FdtInfo := do
  if fdtPa == 0 then return {}
  let magic ← Hal.rdBe32 fdtPa
  if magic != fdtMagic then return {}

  let totalSz   := (← Hal.rdBe32 (fdtPa + 4)).toUInt64
  let offStruct := (← Hal.rdBe32 (fdtPa + 8)).toUInt64
  let offStr    := (← Hal.rdBe32 (fdtPa + 12)).toUInt64
  let szStruct  := (← Hal.rdBe32 (fdtPa + 36)).toUInt64
  if totalSz < 40 || totalSz > 0x00800000 then return {}

  let hdr : FdtHdr := ⟨fdtPa + offStruct, fdtPa + offStruct + szStruct, fdtPa + offStr⟩
  let mut p := hdr.structBase
  let mut depth : Nat := 0
  let mut curPath := ""
  let mut inPl011 := false
  let mut info : FdtInfo := {}

  for _ in [:262144] do
    if !checkBounds hdr p then break
    let tok ← Hal.rdBe32 p
    p := p + 4
    if tok == endTag then
      break
    else if tok == nopTag then
      continue
    else if tok == beginNode then
      let name ← readCstr p 128
      p := align4 (p + name.toUTF8.size.toUInt64 + 1)
      depth := depth + 1
      curPath := name
      inPl011 := name.startsWith "pl011@"
    else if tok == endNode then
      if depth > 0 then depth := depth - 1
      curPath := ""
      inPl011 := false
    else if tok == propTag then
      if !checkBounds hdr (p + 4) then break
      let plen := (← Hal.rdBe32 p).toUInt64
      let nameOff := (← Hal.rdBe32 (p + 4)).toUInt64
      p := p + 8
      let valPa := p
      p := align4 (p + plen)
      let pnamePa := hdr.stringsBase + nameOff

      if depth == 1 && (← eqCstr pnamePa "model") then
        let m ← readCstr valPa 96
        let isVirt := (m == "linux,dummy-virt")
        let isStal := containsAsciiCi m "stallion" || containsAsciiCi m "pixel 10a"
        info := { info with model := m, isQemuVirt := info.isQemuVirt || isVirt, isStallion := info.isStallion || isStal }
      else if depth == 1 && (← eqCstr pnamePa "compatible") then
        if (← startsWithCstr valPa "linux,dummy-virt") then
          info := { info with isQemuVirt := true }
        else
          let compat ← readCstr valPa 96
          if containsAsciiCi compat "stallion" then
            info := { info with isStallion := true }
      else if (← eqCstr pnamePa "compatible") then
        if (← eqCstr valPa "arm,pl011") then
          inPl011 := true
      else if curPath == "chosen" && (← eqCstr pnamePa "linux,initrd-start") then
        info := { info with initrdStart := ← readRegAddr valPa plen }
      else if curPath == "chosen" && (← eqCstr pnamePa "linux,initrd-end") then
        info := { info with initrdEnd := ← readRegAddr valPa plen }
      else if inPl011 && info.uartBase == 0 && (← eqCstr pnamePa "reg") then
        info := { info with uartBase := ← readRegAddr valPa plen }
    else
      break

  if info.isQemuVirt && info.uartBase == 0 then
    info := { info with uartBase := 0x09000000 }
  return info

end Fdt

end SiloEl2
