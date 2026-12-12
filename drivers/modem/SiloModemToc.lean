/-! # SiloModemToc — Pure-Lean 4 100% Read-Only UFS `modem_a` & Samsung TOC Scanner

Bare-metal ARM64 EL2 read-only scanner for locating Google Pixel 9 Pro XL (`komodo`,
Tensor G4 / `zumapro`) `Exynos 5400` 5G baseband partitions (`modem_a`, `modem_b`,
`modem_userdata`, `efs`, `efs_backup`, `abl_a`) and parsing Samsung's `modem.img`
32-byte `TOC` (`struct toc_element`, `MAX_TOC_INDEX = 16`) directly from UFS 4.0 flash
with zero Linux and **without ever issuing a UFS write command**.

Verified against Samsung Shannon / Exynos `cpif`/`cbd` `modem.img` binary format:
  - 16 × 32-byte `toc_element` entries (`512` bytes total at LBA 0, byte offset 0 of `modem_a`):
    - `+0..+11`: `char name[12]` (NUL-padded ASCII: `"TOC"`, `"BOOT"`, `"MAIN"`, `"VSS"`, `"NV"`, ...)
    - `+12..+15`: `uint32_t b_offset` (byte offset inside `modem_a` partition)
    - `+16..+19`: `uint32_t m_offset` (target CP RAM / SHMEM load offset)
    - `+20..+23`: `uint32_t size` (section size in bytes)
    - `+24..+27`: `uint32_t crc` (section CRC-32 / checksum)
    - `+28..+31`: `uint32_t toc_count` (in entry 0 = total entry count in `[2, 16]`; in entries `1..N-1` = index/flags)

Freestanding ARM64 EL2 invariants:
  - Strictly **READ-ONLY**: imports ONLY `el2_dma_read32` (0 new C externs, 0 `lean.h` changes).
  - Zero `Nat` / `Int` / `String` symbols, zero heap allocations, zero uninitialized globals
    (all constants are `abbrev`-inlined; no `initialize_*` call required).
-/

namespace SiloModemToc

/-! ## 1. Narrow Read-Only DMA Boundary (Bounds-Checked in `pixel_main.c`) -/

@[extern "el2_dma_read32"]
opaque dmaRead32 (offset : UInt64) : BaseIO UInt32

@[inline]
private def dmaRead64 (offset : UInt64) : BaseIO UInt64 := do
  let lo ← dmaRead32 offset
  let hi ← dmaRead32 (offset + 4)
  return lo.toUInt64 ||| (hi.toUInt64 <<< 32)

/-! ## 2. Verified UEFI GPT & Samsung `modem.img` TOC Constants (All `abbrev`) -/

-- UEFI GPT Partition Entry layout (128 bytes each, up to 32 per 4 KiB UFS LBA)
abbrev gptEntriesPerBlock : UInt64 := 32
abbrev gptFirstLbaOff     : UInt64 := 32
abbrev gptLastLbaOff      : UInt64 := 40
abbrev gptNameOff         : UInt64 := 56

-- GPT target tags for `silo_modem_gpt_find_modem`
abbrev gptTagModemA       : UInt64 := 0  -- "modem_a"
abbrev gptTagModemB       : UInt64 := 1  -- "modem_b"
abbrev gptTagModemUserdata: UInt64 := 2  -- "modem_userdata"
abbrev gptTagEfs          : UInt64 := 3  -- "efs"
abbrev gptTagEfsBackup    : UInt64 := 4  -- "efs_backup"
abbrev gptTagAblA         : UInt64 := 5  -- "abl_a"

-- Samsung `modem.img` 32-byte TOC entry layout (`MAX_TOC_INDEX = 16`, 512 B total at LBA 0)
abbrev tocMaxEntries      : UInt64 := 16
abbrev tocMinEntries      : UInt64 := 2
abbrev tocEntryBytes      : UInt64 := 32  -- shift left by 5
abbrev tocOffName0        : UInt64 := 0
abbrev tocOffName1        : UInt64 := 4
abbrev tocOffName2        : UInt64 := 8
abbrev tocOffBOffset      : UInt64 := 12
abbrev tocOffMOffset      : UInt64 := 16
abbrev tocOffSize         : UInt64 := 20
abbrev tocOffCrc          : UInt64 := 24
abbrev tocOffCount        : UInt64 := 28

-- TOC section target tags for `silo_modem_toc_find_section`
abbrev secTagBoot         : UInt64 := 0  -- "BOOT"
abbrev secTagMain         : UInt64 := 1  -- "MAIN"
abbrev secTagVss          : UInt64 := 2  -- "VSS"
abbrev secTagNv           : UInt64 := 3  -- "NV"
abbrev secTagOffset       : UInt64 := 4  -- "OFFSET"
abbrev secTagBoot2        : UInt64 := 5  -- "BOOT_2"
abbrev secTagMain2        : UInt64 := 6  -- "MAIN_2"
abbrev secTagSignHash     : UInt64 := 7  -- "SIGN" or "HASH"

/-! ## 3. Pure Spec Functions (Shared Between Runtime Scanners & Kernel `decide` Proofs) -/

/-- Exact UTF-16LE GPT partition name matcher over up to 8 32-bit LE words (`w0..w7`):
    - `0`: `"modem_a"`, `1`: `"modem_b"`, `2`: `"modem_userdata"`,
    - `3`: `"efs"`, `4`: `"efs_backup"`, `5`: `"abl_a"`. -/
def matchModemGptName (targetTag w0 w1 w2 w3 w4 w5 w6 w7 : UInt64) : Bool :=
  if targetTag == gptTagModemA then
    -- "modem_a\0" -> [0x006f006d, 0x00650064, 0x005f006d, 0x00000061]
    w0 == 0x006f006d && w1 == 0x00650064 && w2 == 0x005f006d && w3 == 0x00000061
  else if targetTag == gptTagModemB then
    -- "modem_b\0" -> [0x006f006d, 0x00650064, 0x005f006d, 0x00000062]
    w0 == 0x006f006d && w1 == 0x00650064 && w2 == 0x005f006d && w3 == 0x00000062
  else if targetTag == gptTagModemUserdata then
    -- "modem_userdata\0" -> 14 chars (even), NUL in low 16 bits of w7
    w0 == 0x006f006d && w1 == 0x00650064 && w2 == 0x005f006d && w3 == 0x00730075 &&
    w4 == 0x00720065 && w5 == 0x00610064 && w6 == 0x00610074 && (w7 &&& 0xFFFF) == 0
  else if targetTag == gptTagEfs then
    -- "efs\0" -> [0x00660065, 0x00000073]
    w0 == 0x00660065 && w1 == 0x00000073
  else if targetTag == gptTagEfsBackup then
    -- "efs_backup\0" -> 10 chars (even), NUL in low 16 bits of w5
    w0 == 0x00660065 && w1 == 0x005f0073 && w2 == 0x00610062 &&
    w3 == 0x006b0063 && w4 == 0x00700075 && (w5 &&& 0xFFFF) == 0
  else if targetTag == gptTagAblA then
    -- "abl_a\0" -> [0x00620061, 0x005f006c, 0x00000061]
    w0 == 0x00620061 && w1 == 0x005f006c && w2 == 0x00000061
  else
    false

@[inline]
def packGptFindResult (entryIdx firstLba : UInt64) : UInt64 :=
  ((1 : UInt64) <<< 63) ||| ((entryIdx &&& 0x7F) <<< 56) ||| (firstLba &&& 0x00FFFFFFFFFFFFFF)

/-- Byte offset of Samsung `TOC` entry `idx` (`0..15`) inside LBA 0: `idx * 32 = idx <<< 5`. -/
@[inline]
def tocEntryOffset (idx : UInt64) : UInt64 :=
  idx <<< 5

/-- Validates Samsung `TOC` header entry 0 (`name == "TOC\0..."`, `tocCount ∈ [2, 16]`, `size > 0`):
    returns `(1 <<< 63) | ((tocCount & 0x7FFF) <<< 48) | (toc0Size & 0xFFFFFFFF)`, or `0` if invalid. -/
def packTocValidate (nameW0 tocCount toc0Size : UInt64) : UInt64 :=
  if nameW0 != 0x00434F54 then 0
  else if tocCount < tocMinEntries || tocCount > tocMaxEntries then 0
  else if toc0Size == 0 then 0
  else
    ((1 : UInt64) <<< 63) |||
    ((tocCount &&& 0x7FFF) <<< 48) |||
    (toc0Size &&& 0xFFFFFFFF)

/-- Exact ASCII `toc_element.name[12]` matcher over `w0`, `w1` (NUL-terminated):
    - `0`: `"BOOT"`, `1`: `"MAIN"`, `2`: `"VSS"`, `3`: `"NV"`,
    - `4`: `"OFFSET"`, `5`: `"BOOT_2"`, `6`: `"MAIN_2"`, `7`: `"SIGN"` or `"HASH"`. -/
def matchTocSectionName (secTag w0 w1 : UInt64) : Bool :=
  if secTag == secTagBoot then
    w0 == 0x544F4F42 && (w1 &&& 0xFF) == 0
  else if secTag == secTagMain then
    w0 == 0x4E49414D && (w1 &&& 0xFF) == 0
  else if secTag == secTagVss then
    w0 == 0x00535356
  else if secTag == secTagNv then
    (w0 &&& 0x00FFFFFF) == 0x0000564E
  else if secTag == secTagOffset then
    w0 == 0x5346464F && (w1 &&& 0x00FFFFFF) == 0x00005445
  else if secTag == secTagBoot2 then
    w0 == 0x544F4F42 && (w1 &&& 0x00FFFFFF) == 0x0000325F
  else if secTag == secTagMain2 then
    w0 == 0x4E49414D && (w1 &&& 0x00FFFFFF) == 0x0000325F
  else if secTag == secTagSignHash then
    (w0 == 0x4E474953 || w0 == 0x48534148) && (w1 &&& 0xFF) == 0
  else
    false

/-- Packs Samsung TOC section search result:
    `(1 <<< 63) | ((entryIdx & 0x7F) <<< 56) | (((size >>> 12) & 0xFFFFFF) <<< 32) | ((bOffset >>> 12) & 0xFFFFFFFF)`. -/
@[inline]
def packTocSectionResult (entryIdx size bOffset : UInt64) : UInt64 :=
  ((1 : UInt64) <<< 63) |||
  ((entryIdx &&& 0x7F) <<< 56) |||
  (((size >>> 12) &&& 0xFFFFFF) <<< 32) |||
  ((bOffset >>> 12) &&& 0xFFFFFFFF)

/-! ## 4. Exported Read-Only UFS DMA Scanners (Zero Heap Allocs, Zero New C Externs) -/

private partial def modemGptScanLoop (dmaOff limit targetTag idx : UInt64) : BaseIO UInt64 := do
  if idx >= limit then return 0
  let entryOff := dmaOff + (idx <<< 7)
  let g0 ← dmaRead32 (entryOff + 0)
  let g1 ← dmaRead32 (entryOff + 4)
  let g2 ← dmaRead32 (entryOff + 8)
  let g3 ← dmaRead32 (entryOff + 12)
  if (g0.toUInt64 ||| g1.toUInt64 ||| g2.toUInt64 ||| g3.toUInt64) != 0 then
    let nOff := entryOff + gptNameOff
    let w0 ← dmaRead32 (nOff + 0)
    let w1 ← dmaRead32 (nOff + 4)
    let w2 ← dmaRead32 (nOff + 8)
    let w3 ← dmaRead32 (nOff + 12)
    let w4 ← dmaRead32 (nOff + 16)
    let w5 ← dmaRead32 (nOff + 20)
    let w6 ← dmaRead32 (nOff + 24)
    let w7 ← dmaRead32 (nOff + 28)
    if matchModemGptName targetTag
         w0.toUInt64 w1.toUInt64 w2.toUInt64 w3.toUInt64
         w4.toUInt64 w5.toUInt64 w6.toUInt64 w7.toUInt64 then
      let firstLba ← dmaRead64 (entryOff + gptFirstLbaOff)
      return packGptFindResult idx firstLba
  modemGptScanLoop dmaOff limit targetTag (idx + 1)

/-- Scans up to `min(numEntries, 32)` 128-byte UEFI GPT entries in `g_ufs_dma_buf[dmaOff ..]`
    for Pixel 9 Pro XL baseband/boot partitions:
    `0="modem_a"`, `1="modem_b"`, `2="modem_userdata"`, `3="efs"`, `4="efs_backup"`, `5="abl_a"`.
    Returns `(1 <<< 63) | (entryIdx <<< 56) | (firstLba & 0x00FFFFFFFFFFFFFF)`, or `0` if not found. -/
@[export silo_modem_gpt_find_modem]
def gptFindModem (dmaOff : UInt64) (numEntries targetTag : UInt32) : BaseIO UInt64 := do
  let n64 := numEntries.toUInt64
  let limit := if n64 <= gptEntriesPerBlock then n64 else gptEntriesPerBlock
  modemGptScanLoop dmaOff limit targetTag.toUInt64 0

/-- Returns `last_lba` of GPT entry `entryIdx` (`0..31`) in `g_ufs_dma_buf[dmaOff ..]`, or `0`. -/
@[export silo_modem_gpt_entry_last_lba]
def gptEntryLastLba (dmaOff : UInt64) (entryIdx : UInt32) : BaseIO UInt64 := do
  let idx64 := entryIdx.toUInt64
  if idx64 >= gptEntriesPerBlock then return 0
  dmaRead64 (dmaOff + (idx64 <<< 7) + gptLastLbaOff)

/-- Validates Samsung `modem.img` `TOC` header at LBA 0 (`g_ufs_dma_buf[dmaOff ..]`):
    checks `entry[0].name == "TOC\0"`, `toc_count ∈ [2, 16]`, `entry[0].size > 0`.
    Returns `(1 <<< 63) | (tocCount <<< 48) | (toc0Size & 0xFFFFFFFF)`, or `0` if invalid. -/
@[export silo_modem_toc_validate]
def tocValidate (dmaOff : UInt64) : BaseIO UInt64 := do
  let nameW0   ← dmaRead32 (dmaOff + tocOffName0)
  let toc0Size ← dmaRead32 (dmaOff + tocOffSize)
  let tocCount ← dmaRead32 (dmaOff + tocOffCount)
  return packTocValidate nameW0.toUInt64 tocCount.toUInt64 toc0Size.toUInt64

private partial def tocScanLoop (dmaOff tocCount secTag idx : UInt64) : BaseIO UInt64 := do
  if idx >= tocCount || idx >= tocMaxEntries then return 0
  let eOff := dmaOff + tocEntryOffset idx
  let w0 ← dmaRead32 (eOff + tocOffName0)
  let w1 ← dmaRead32 (eOff + tocOffName1)
  if matchTocSectionName secTag w0.toUInt64 w1.toUInt64 then
    let bOff ← dmaRead32 (eOff + tocOffBOffset)
    let sz   ← dmaRead32 (eOff + tocOffSize)
    return packTocSectionResult idx sz.toUInt64 bOff.toUInt64
  tocScanLoop dmaOff tocCount secTag (idx + 1)

/-- Locates a Samsung `TOC` section (`0="BOOT"`, `1="MAIN"`, `2="VSS"`, `3="NV"`,
    `4="OFFSET"`, `5="BOOT_2"`, `6="MAIN_2"`, `7="SIGN"/"HASH"`) in `g_ufs_dma_buf[dmaOff ..]`.
    Returns `(1 <<< 63) | (entryIdx <<< 56) | ((size >>> 12) <<< 32) | (bOffset >>> 12)`,
    or `0` if TOC invalid or section absent. -/
@[export silo_modem_toc_find_section]
def tocFindSection (dmaOff : UInt64) (secTag : UInt32) : BaseIO UInt64 := do
  let hdr ← tocValidate dmaOff
  if (hdr >>> 63) == 0 then return 0
  let tocCount := (hdr >>> 48) &&& 0x7FFF
  tocScanLoop dmaOff tocCount secTag.toUInt64 1

/-- Reads exact 32-bit byte `b_offset` (`+12`) of TOC entry `entryIdx` (`0..15`). -/
@[export silo_modem_toc_entry_boff]
def tocEntryBOffset (dmaOff : UInt64) (entryIdx : UInt32) : BaseIO UInt64 := do
  let idx := entryIdx.toUInt64
  if idx >= tocMaxEntries then return 0
  let v ← dmaRead32 (dmaOff + tocEntryOffset idx + tocOffBOffset)
  return v.toUInt64

/-- Reads exact 32-bit target RAM `m_offset` (`+16`) of TOC entry `entryIdx` (`0..15`). -/
@[export silo_modem_toc_entry_m_offset]
def tocEntryMOffset (dmaOff : UInt64) (entryIdx : UInt32) : BaseIO UInt64 := do
  let idx := entryIdx.toUInt64
  if idx >= tocMaxEntries then return 0
  let v ← dmaRead32 (dmaOff + tocEntryOffset idx + tocOffMOffset)
  return v.toUInt64

/-- Reads exact 32-bit byte `size` (`+20`) of TOC entry `entryIdx` (`0..15`). -/
@[export silo_modem_toc_entry_size]
def tocEntrySize (dmaOff : UInt64) (entryIdx : UInt32) : BaseIO UInt64 := do
  let idx := entryIdx.toUInt64
  if idx >= tocMaxEntries then return 0
  let v ← dmaRead32 (dmaOff + tocEntryOffset idx + tocOffSize)
  return v.toUInt64

/-- Reads exact 32-bit `crc` (`+24`) of TOC entry `entryIdx` (`0..15`). -/
@[export silo_modem_toc_entry_crc]
def tocEntryCrc (dmaOff : UInt64) (entryIdx : UInt32) : BaseIO UInt32 := do
  let idx := entryIdx.toUInt64
  if idx >= tocMaxEntries then return 0
  dmaRead32 (dmaOff + tocEntryOffset idx + tocOffCrc)

/-- Reads 32-bit LE word `wordIdx` (`0..2`) of the 12-byte ASCII `name[12]` of TOC entry `entryIdx`
    (`0..15`) so C can print EVERY live TOC entry name on Pixel 9 Pro XL silicon. -/
@[export silo_modem_toc_entry_name_word]
def tocEntryNameWord (dmaOff : UInt64) (entryIdx wordIdx : UInt32) : BaseIO UInt32 := do
  let idx := entryIdx.toUInt64
  let wi  := wordIdx.toUInt64
  if idx >= tocMaxEntries || wi >= 3 then return 0
  dmaRead32 (dmaOff + tocEntryOffset idx + (wi <<< 2))

/-! ## 5. Kernel-Checked `decide` Proof Bundles -/

/-- UTF-16LE GPT matching for all 6 modem/EFS/ABL partition names + strict mismatch rejection. -/
theorem modem_gpt_utf16le_proofs :
    matchModemGptName gptTagModemA 0x006f006d 0x00650064 0x005f006d 0x00000061 0 0 0 0 = true ∧
    matchModemGptName gptTagModemB 0x006f006d 0x00650064 0x005f006d 0x00000062 0 0 0 0 = true ∧
    matchModemGptName gptTagModemUserdata 0x006f006d 0x00650064 0x005f006d 0x00730075 0x00720065 0x00610064 0x00610074 0 = true ∧
    matchModemGptName gptTagEfs 0x00660065 0x00000073 0 0 0 0 0 0 = true ∧
    matchModemGptName gptTagEfsBackup 0x00660065 0x005f0073 0x00610062 0x006b0063 0x00700075 0 0 0 = true ∧
    matchModemGptName gptTagAblA 0x00620061 0x005f006c 0x00000061 0 0 0 0 0 = true ∧
    -- Cross-slot & prefix rejections
    matchModemGptName gptTagModemA 0x006f006d 0x00650064 0x005f006d 0x00000062 0 0 0 0 = false ∧
    matchModemGptName gptTagEfs 0x00660065 0x005f0073 0 0 0 0 0 0 = false ∧
    matchModemGptName gptTagModemA 0x006f006d 0x00650064 0x005f006d 0x00730075 0 0 0 0 = false := by decide

/-- Samsung 32-byte `toc_element` layout offsets (`idx * 32`) and header entry 0 validation. -/
theorem modem_toc_layout_and_validate_proofs :
    tocEntryOffset 0 = 0 ∧
    tocEntryOffset 1 = 32 ∧
    tocEntryOffset 5 = 160 ∧
    tocEntryOffset 15 = 480 ∧
    (tocEntryOffset 15 + tocEntryBytes = 512) ∧
    packTocValidate 0x00434F54 6 512 =
      (((1 : UInt64) <<< 63) ||| ((6 : UInt64) <<< 48) ||| 512) ∧
    -- Invalid magic / out-of-range toc_count / zero size rejected
    packTocValidate 0xDEADBEEF 6 512 = 0 ∧
    packTocValidate 0x00434F54 1 512 = 0 ∧
    packTocValidate 0x00434F54 17 512 = 0 ∧
    packTocValidate 0x00434F54 6 0 = 0 := by decide

/-- Samsung `TOC` section name matching (`BOOT`/`MAIN`/`VSS`/`NV`/`OFFSET`/`BOOT_2`/`MAIN_2`/`SIGN`/`HASH`)
    and packed 4 KiB LBA offset/size encoding. -/
theorem modem_toc_section_matching_proofs :
    matchTocSectionName secTagBoot     0x544F4F42 0x00000000 = true ∧
    matchTocSectionName secTagMain     0x4E49414D 0x00000000 = true ∧
    matchTocSectionName secTagVss      0x00535356 0x00000000 = true ∧
    matchTocSectionName secTagNv       0x0000564E 0x00000000 = true ∧
    matchTocSectionName secTagOffset   0x5346464F 0x00005445 = true ∧
    matchTocSectionName secTagBoot2    0x544F4F42 0x0000325F = true ∧
    matchTocSectionName secTagMain2    0x4E49414D 0x0000325F = true ∧
    matchTocSectionName secTagSignHash 0x4E474953 0x00000000 = true ∧
    matchTocSectionName secTagSignHash 0x48534148 0x00000000 = true ∧
    -- Rejects BOOT_2 when searching for BOOT, and rejects MAIN_2 when searching for MAIN
    matchTocSectionName secTagBoot     0x544F4F42 0x0000325F = false ∧
    matchTocSectionName secTagMain     0x4E49414D 0x0000325F = false ∧
    -- Packed section result: idx=2, size=0x04000000 (64 MiB = 0x4000 4K blks), b_offset=0x00020000 (0x20 4K blks)
    packTocSectionResult 2 0x04000000 0x00020000 =
      (((1 : UInt64) <<< 63) ||| ((2 : UInt64) <<< 56) ||| ((0x4000 : UInt64) <<< 32) ||| 0x20) := by decide

end SiloModemToc
