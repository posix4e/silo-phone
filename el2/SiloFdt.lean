import SiloHal

/-! Pure Lean 4 Flattened Device Tree (DTB `0xD00DFEED`) Parser.
    Replaces `fdt.c` (~611 LOC C) cleanly in ~130 LOC Lean. -/

namespace SiloEl2Core

structure FdtInfo where
  isQemuVirt  : Bool
  uartBase    : UInt64
  initrdStart : UInt64
  initrdEnd   : UInt64
  fbBase      : UInt64
  model       : String

namespace Fdt

private def readCStr (pa : UInt64) (maxLen : Nat := 64) : BaseIO String := do
  let mut chars : List Char := []
  for i in [:maxLen] do
    let b ← Hal.rd8 (pa + i.toUInt64)
    if b == 0 then break
    if b >= 32 && b <= 126 then
      chars := Char.ofNat b.toNat :: chars
  return String.ofList chars.reverse

private def align4 (v : UInt64) : UInt64 := (v + 3) &&& (~~~(3 : UInt64))

private def readCellPair (pa : UInt64) (ac sc plen : UInt32) : BaseIO (UInt64 × UInt64) := do
  if plen < (ac + sc) * 4 then return (0, 0)
  let base ←
    if ac == 2 then Hal.rdBe64 pa
    else if ac == 1 then (·.toUInt64) <$> Hal.rdBe32 pa
    else pure 0
  let szOff := pa + (ac * 4).toUInt64
  let size ←
    if sc == 2 then Hal.rdBe64 szOff
    else if sc == 1 then (·.toUInt64) <$> Hal.rdBe32 szOff
    else pure 0
  return (base, size)

private def hasSubstr (s pat : String) : Bool := Id.run do
  let sb := s.toUTF8
  let pb := pat.toUTF8
  if pb.size == 0 then return true
  if sb.size < pb.size then return false
  for i in [:sb.size - pb.size + 1] do
    let mut ok := true
    for j in [:pb.size] do
      if sb.get! (i + j) != pb.get! j then
        ok := false
        break
    if ok then return true
  return false

private def propListHas (pa : UInt64) (plen : UInt32) (needle : String) : BaseIO Bool := do
  let mut off : UInt32 := 0
  for _ in [:16] do
    if off >= plen then break
    let item ← readCStr (pa + off.toUInt64) (plen - off).toNat
    if hasSubstr item needle then return true
    off := off + item.utf8ByteSize.toUInt32 + 1
  return false

def discover (fdtPa : UInt64) : BaseIO FdtInfo := do
  let empty : FdtInfo := {
    isQemuVirt := false, uartBase := 0, initrdStart := 0, initrdEnd := 0, fbBase := 0, model := ""
  }
  if fdtPa == 0 then return empty
  let magic ← Hal.rdBe32 fdtPa
  if magic != 0xD00DFEED then return empty

  let offStruct ← Hal.rdBe32 (fdtPa + 8)
  let offStrings ← Hal.rdBe32 (fdtPa + 12)
  let szStruct ← Hal.rdBe32 (fdtPa + 36)
  let structBase := fdtPa + offStruct.toUInt64
  let strBase := fdtPa + offStrings.toUInt64
  let structEnd := structBase + szStruct.toUInt64

  let mut p := structBase
  let mut depth : Nat := 0
  let mut inChosen := false
  let mut isVirt := false
  let mut uart : UInt64 := 0
  let mut initrdS : UInt64 := 0
  let mut initrdE : UInt64 := 0
  let mut fbPa : UInt64 := 0
  let mut modelStr := ""

  -- Per-node state
  let mut curAc : UInt32 := 2
  let mut curSc : UInt32 := 2
  let mut parentAc : UInt32 := 2
  let mut parentSc : UInt32 := 2
  let mut curPl011 := false
  let mut curFb := false
  let mut curRegBase : UInt64 := 0

  for _ in [:25000] do
    if p + 4 > structEnd then break
    let tok ← Hal.rdBe32 p
    p := p + 4
    if tok == 1 then -- FDT_BEGIN_NODE
      let nodeName ← readCStr p 64
      let mut nameLen : UInt64 := 0
      for i in [:256] do
        let b ← Hal.rd8 (p + i.toUInt64)
        if b == 0 then
          nameLen := i.toUInt64 + 1
          break
      p := align4 (p + nameLen)
      parentAc := curAc
      parentSc := curSc
      curAc := 2
      curSc := 2
      if depth == 1 then
        inChosen := (nodeName == "chosen")
      curPl011 := hasSubstr nodeName "pl011"
      curFb := hasSubstr nodeName "framebuffer" || hasSubstr nodeName "cont_splash"
      curRegBase := 0
      depth := depth + 1
    else if tok == 2 then -- FDT_END_NODE
      if curPl011 && curRegBase != 0 && uart == 0 then
        uart := curRegBase
      if curFb && curRegBase != 0 && fbPa == 0 then
        fbPa := curRegBase
      if depth == 2 then inChosen := false
      if depth > 0 then depth := depth - 1
      curAc := parentAc
      curSc := parentSc
    else if tok == 3 then -- FDT_PROP
      if p + 8 > structEnd then break
      let plen ← Hal.rdBe32 p
      let nameOff ← Hal.rdBe32 (p + 4)
      let dpa := p + 8
      p := align4 (dpa + plen.toUInt64)
      let pname ← readCStr (strBase + nameOff.toUInt64) 48
      if pname == "#address-cells" && plen == 4 then
        curAc ← Hal.rdBe32 dpa
      else if pname == "#size-cells" && plen == 4 then
        curSc ← Hal.rdBe32 dpa
      else if depth == 1 && pname == "model" && plen > 0 then
        modelStr ← readCStr dpa 63
        if hasSubstr modelStr "linux,dummy-virt" || hasSubstr modelStr "QEMU" then
          isVirt := true
      else if depth == 1 && pname == "compatible" then
        if ← propListHas dpa plen "linux,dummy-virt" then isVirt := true
      else if pname == "compatible" then
        if ← propListHas dpa plen "arm,pl011" then curPl011 := true
        if ← propListHas dpa plen "simple-framebuffer" then curFb := true
      else if pname == "reg" then
        let (b, _) ← readCellPair dpa parentAc parentSc plen
        if b != 0 then curRegBase := b
      else if inChosen && depth == 2 && pname == "linux,initrd-start" then
        if plen == 8 then initrdS ← Hal.rdBe64 dpa
        else if plen == 4 then initrdS := (← Hal.rdBe32 dpa).toUInt64
      else if inChosen && depth == 2 && pname == "linux,initrd-end" then
        if plen == 8 then initrdE ← Hal.rdBe64 dpa
        else if plen == 4 then initrdE := (← Hal.rdBe32 dpa).toUInt64
    else if tok == 4 then
      pure () -- FDT_NOP
    else if tok == 9 then
      break -- FDT_END
    else
      break

  if isVirt && uart == 0 then
    uart := 0x09000000
  return {
    isQemuVirt := isVirt
    uartBase := uart
    initrdStart := initrdS
    initrdEnd := initrdE
    fbBase := fbPa
    model := modelStr
  }

end Fdt

end SiloEl2Core
