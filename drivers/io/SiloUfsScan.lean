/-! # SiloUfsScan — Pure-Lean 4 Read-Only UFS 4.0 GPT + Android `super` LP Metadata Scanner

100% **READ-ONLY** bare-metal ARM64 EL2 UFS 4.0 partition & Android Dynamic Partition (`liblp`)
locator for Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`).

Purpose:
  Locate factory Broadcom `BCM4390` Wi-Fi 7 firmware & calibration partitions (`super` ->
  `vendor_a` / `vendor_dlkm_a`, plus `persist` / `efs` / `boot_a`) directly on the Pixel's
  own UFS 4.0 flash without Linux and **without ever issuing a UFS write command**.

Verified directly against AOSP `system/core/fs_mgr/liblp/include/liblp/metadata_format.h`:
  - `LP_PARTITION_RESERVED_BYTES = 4096` (`super_first_lba + 0`)
  - `LP_METADATA_GEOMETRY_SIZE   = 4096` (`super_first_lba + 1`, backup at `+ 2`)
  - `LP_METADATA_GEOMETRY_MAGIC  = 0x616C4467` (`"gDla"`, `+0`: magic, `+4`: struct_size,
    `+40`: metadata_max_size, `+44`: metadata_slot_count, `+48`: logical_block_size)
  - `LP_METADATA_HEADER_MAGIC    = 0x414C5030` (`"0PLA"`, slot 0 at `super_first_lba + 3`:
    `+0`: magic, `+4`: major|minor, `+8`: header_size (128 v1.0 / 256 v1.2), `+44`: tables_size,
    `+80`: partitions descriptor, `+92`: extents descriptor)
  - `LpMetadataPartition` (52 B): `+0..35` ASCII name, `+36` attrs, `+40` first_extent_index,
    `+44` num_extents, `+48` group_index
  - `LpMetadataExtent` (24 B): `+0..7` num_sectors (512B), `+8` target_type (`0=LINEAR`, `1=ZERO`),
    `+12..19` target_data (512B sector offset inside `super`), `+20` target_source

Freestanding ARM64 EL2 invariants:
  - Strictly read-only: imports ONLY `el2_dma_read32` (0 new C externs, 0 `lean.h` changes).
  - Zero `Nat` / `Int` / `String` symbols, zero heap allocations, zero uninitialized globals
    (all constants are `abbrev`-inlined; no `initialize_*` call required).
-/

namespace SiloUfsScan

/-! ## 1. Narrow Read-Only DMA Boundary (Bounds-Checked in `pixel_main.c`) -/

@[extern "el2_dma_read32"]
opaque dmaRead32 (offset : UInt64) : BaseIO UInt32

@[inline]
private def dmaRead64 (offset : UInt64) : BaseIO UInt64 := do
  let lo ← dmaRead32 offset
  let hi ← dmaRead32 (offset + 4)
  return lo.toUInt64 ||| (hi.toUInt64 <<< 32)

/-! ## 2. Verified UEFI GPT, AOSP `liblp`, and Filesystem Constants (All `abbrev`) -/

-- UFS 4.0 logical block geometry & DMA buffer size
abbrev ufsBlockSize       : UInt64 := 4096
abbrev ufsSectorsPerBlock : UInt64 := 8      -- 4096 / 512 = 8 (shift by 3)
abbrev ufsDmaDataOff      : UInt64 := 0x1000 -- SiloUfsRead.dmaDataOff

-- UEFI GPT Partition Entry layout (128 bytes each, up to 32 entries per 4 KiB LBA)
abbrev gptEntrySize       : UInt64 := 128
abbrev gptEntriesPerBlock : UInt64 := 32
abbrev gptFirstLbaOff     : UInt64 := 32
abbrev gptLastLbaOff      : UInt64 := 40
abbrev gptNameOff         : UInt64 := 56

-- GPT target tags for `silo_ufs_gpt_find_part`
abbrev gptTagSuper        : UInt64 := 0 -- "super"
abbrev gptTagVendorA      : UInt64 := 1 -- "vendor_a"
abbrev gptTagPersist      : UInt64 := 2 -- "persist"
abbrev gptTagEfs          : UInt64 := 3 -- "efs"
abbrev gptTagVendorDlkmA  : UInt64 := 4 -- "vendor_dlkm_a"
abbrev gptTagBootA        : UInt64 := 5 -- "boot_a"
abbrev gptTagBootB        : UInt64 := 6 -- "boot_b"
abbrev gptTagMisc         : UInt64 := 7 -- "misc"

-- AOSP liblp Geometry & Header constants (`metadata_format.h`)
abbrev lpGeometryMagic      : UInt64 := 0x616C4467 -- "gDla"
abbrev lpGeometryMinSize    : UInt64 := 52
abbrev lpGeometryOffMagic   : UInt64 := 0
abbrev lpGeometryOffSize    : UInt64 := 4
abbrev lpGeometryOffMaxSz   : UInt64 := 40
abbrev lpGeometryOffSlots   : UInt64 := 44
abbrev lpGeometryOffBlkSz   : UInt64 := 48

abbrev lpHeaderMagic        : UInt64 := 0x414C5030 -- "0PLA"
abbrev lpHeaderMajorV10     : UInt64 := 10
abbrev lpHeaderMinSize      : UInt64 := 128        -- v1.0 header_size (v1.2 = 256)
abbrev lpHeaderOffMagic     : UInt64 := 0
abbrev lpHeaderOffVer       : UInt64 := 4
abbrev lpHeaderOffHdrSize   : UInt64 := 8
abbrev lpHeaderOffTabSize   : UInt64 := 44
abbrev lpHeaderOffPartOff   : UInt64 := 80
abbrev lpHeaderOffPartNum   : UInt64 := 84
abbrev lpHeaderOffPartESz   : UInt64 := 88
abbrev lpHeaderOffExtOff    : UInt64 := 92
abbrev lpHeaderOffExtNum    : UInt64 := 96
abbrev lpHeaderOffExtESz    : UInt64 := 100

abbrev lpPartEntrySize      : UInt64 := 52
abbrev lpPartOffFirstExt    : UInt64 := 40
abbrev lpPartOffNumExt      : UInt64 := 44

abbrev lpExtEntrySize       : UInt64 := 24
abbrev lpExtOffNumSectors   : UInt64 := 0
abbrev lpExtOffTargetType   : UInt64 := 8
abbrev lpExtOffTargetData   : UInt64 := 12
abbrev lpTargetTypeLinear   : UInt64 := 0

-- LP target tags for `silo_ufs_lp_find_vendor`
abbrev lpTagVendorA         : UInt64 := 0 -- "vendor_a"
abbrev lpTagVendorDlkmA     : UInt64 := 1 -- "vendor_dlkm_a"
abbrev lpTagVendorB         : UInt64 := 2 -- "vendor_b"
abbrev lpTagSystemA         : UInt64 := 3 -- "system_a"

-- Filesystem superblock magic values & classification codes
abbrev erofsMagic           : UInt64 := 0xE0F5E1E2 -- at byte offset 1024 (0x400)
abbrev ext4Magic16          : UInt64 := 0xEF53     -- u16 at byte offset 1080 (0x438)
abbrev f2fsMagic            : UInt64 := 0xF2F52010 -- at byte offset 1024 (0x400)
abbrev avbMagic             : UInt64 := 0x30425641 -- "AVB0" at byte offset 0 (0x000)

abbrev fsMagicUnknown       : UInt64 := 0
abbrev fsMagicErofs         : UInt64 := 1
abbrev fsMagicExt4          : UInt64 := 2
abbrev fsMagicF2fs          : UInt64 := 3
abbrev fsMagicAvb           : UInt64 := 4

/-! ## 3. Pure Spec Functions (Shared Between Runtime Scanners and `decide` Proofs) -/

/-- Exact UTF-16LE GPT partition name matcher over up to 7 little-endian 32-bit words
    (`w0..w6`, 2 UTF-16LE code units per word, NUL-terminated):
    - `tag 0`: `"super"`
    - `tag 1`: `"vendor_a"`
    - `tag 2`: `"persist"`
    - `tag 3`: `"efs"`
    - `tag 4`: `"vendor_dlkm_a"`
    - `tag 5`: `"boot_a"`
    - `tag 6`: `"boot_b"`
    - `tag 7`: `"misc"` -/
def matchGptNameWords (targetTag w0 w1 w2 w3 w4 w5 w6 : UInt64) : Bool :=
  if targetTag == gptTagSuper then
    -- "super\0" -> [0x00750073, 0x00650070, 0x00000072]
    w0 == 0x00750073 && w1 == 0x00650070 && w2 == 0x00000072
  else if targetTag == gptTagVendorA then
    -- "vendor_a\0" -> [0x00650076, 0x0064006e, 0x0072006f, 0x0061005f, 0x0000]
    w0 == 0x00650076 && w1 == 0x0064006e && w2 == 0x0072006f &&
    w3 == 0x0061005f && (w4 &&& 0xFFFF) == 0
  else if targetTag == gptTagPersist then
    -- "persist\0" -> [0x00650070, 0x00730072, 0x00730069, 0x00000074]
    w0 == 0x00650070 && w1 == 0x00730072 && w2 == 0x00730069 && w3 == 0x00000074
  else if targetTag == gptTagEfs then
    -- "efs\0" -> [0x00660065, 0x00000073]
    w0 == 0x00660065 && w1 == 0x00000073
  else if targetTag == gptTagVendorDlkmA then
    -- "vendor_dlkm_a\0" -> [0x00650076, 0x0064006e, 0x0072006f, 0x0064005f, 0x006b006c, 0x005f006d, 0x00000061]
    w0 == 0x00650076 && w1 == 0x0064006e && w2 == 0x0072006f &&
    w3 == 0x0064005f && w4 == 0x006b006c && w5 == 0x005f006d && w6 == 0x00000061
  else if targetTag == gptTagBootA then
    -- "boot_a\0" -> [0x006f0062, 0x0074006f, 0x0061005f, 0x0000]
    w0 == 0x006f0062 && w1 == 0x0074006f && w2 == 0x0061005f && (w3 &&& 0xFFFF) == 0
  else if targetTag == gptTagBootB then
    -- "boot_b\0" -> [0x006f0062, 0x0074006f, 0x0062005f, 0x0000]
    w0 == 0x006f0062 && w1 == 0x0074006f && w2 == 0x0062005f && (w3 &&& 0xFFFF) == 0
  else if targetTag == gptTagMisc then
    -- "misc\0" -> [0x0069006d, 0x00630073, 0x0000]
    w0 == 0x0069006d && w1 == 0x00630073 && (w2 &&& 0xFFFF) == 0
  else
    false

/-- Packs GPT search result: `(1 <<< 63) | ((entryIdx & 0x7F) <<< 56) | (firstLba & 0x00FFFFFFFFFFFFFF)`. -/
@[inline]
def packGptFindResult (entryIdx firstLba : UInt64) : UInt64 :=
  ((1 : UInt64) <<< 63) ||| ((entryIdx &&& 0x7F) <<< 56) ||| (firstLba &&& 0x00FFFFFFFFFFFFFF)

/-- Validates and packs `LpMetadataGeometry` fields:
    `(1 <<< 63) | ((slotCount & 0x7FFF) <<< 48) | ((metaMaxSize & 0xFFFFFFFF) <<< 16) | (structSize & 0xFFFF)`,
    or `0` if invalid. -/
def packLpGeometry (magic structSize metaMaxSize slotCount logicalBlockSize : UInt64) : UInt64 :=
  if magic != lpGeometryMagic then 0
  else if structSize < lpGeometryMinSize || structSize > ufsBlockSize then 0
  else if metaMaxSize == 0 || (metaMaxSize &&& 0x1FF) != 0 then 0
  else if slotCount == 0 || slotCount > 16 then 0
  else if logicalBlockSize == 0 || (logicalBlockSize &&& 0x1FF) != 0 then 0
  else
    ((1 : UInt64) <<< 63) |||
    ((slotCount &&& 0x7FFF) <<< 48) |||
    ((metaMaxSize &&& 0xFFFFFFFF) <<< 16) |||
    (structSize &&& 0xFFFF)

/-- Exact ASCII `LpMetadataPartition.name[36]` matcher over 4 little-endian 32-bit words (`w0..w3`):
    - `tag 0`: `"vendor_a"`
    - `tag 1`: `"vendor_dlkm_a"`
    - `tag 2`: `"vendor_b"`
    - `tag 3`: `"system_a"` -/
def matchLpNameWords (targetTag w0 w1 w2 w3 : UInt64) : Bool :=
  if targetTag == lpTagVendorA then
    -- "vendor_a\0" -> [0x646e6576, 0x615f726f, 0x00......]
    w0 == 0x646e6576 && w1 == 0x615f726f && (w2 &&& 0xFF) == 0
  else if targetTag == lpTagVendorDlkmA then
    -- "vendor_dlkm_a\0" -> [0x646e6576, 0x645f726f, 0x5f6d6b6c, 0x0061]
    w0 == 0x646e6576 && w1 == 0x645f726f && w2 == 0x5f6d6b6c && (w3 &&& 0xFFFF) == 0x0061
  else if targetTag == lpTagVendorB then
    -- "vendor_b\0" -> [0x646e6576, 0x625f726f, 0x00......]
    w0 == 0x646e6576 && w1 == 0x625f726f && (w2 &&& 0xFF) == 0
  else if targetTag == lpTagSystemA then
    -- "system_a\0" -> [0x74737973, 0x615f6d65, 0x00......]
    w0 == 0x74737973 && w1 == 0x615f6d65 && (w2 &&& 0xFF) == 0
  else
    false

/-- Computes byte offset of entry `idx` inside an LP table (`headerSize + tableOffset + idx * entrySize`)
    without multiplication (uses binary shift-add; `entrySize` is 52 or 24). -/
def mulBySmall (idx stride : UInt64) : UInt64 :=
  if stride == lpPartEntrySize then
    -- 52 = 32 + 16 + 4
    (idx <<< 5) + (idx <<< 4) + (idx <<< 2)
  else if stride == lpExtEntrySize then
    -- 24 = 16 + 8
    (idx <<< 4) + (idx <<< 3)
  else
    -- General fallback for any custom aligned stride (loop-free for 0..63 via helper)
    0

/-- Byte offset of entry `idx` in an LP metadata table relative to the start of `LpMetadataHeader`. -/
@[inline]
def lpTableEntryOffset (headerSize tableOffset entrySize idx : UInt64) : UInt64 :=
  headerSize + tableOffset + mulBySmall idx entrySize

/-- Packs LP partition extent search result:
    `(1 <<< 63) | ((numSectors512 & 0x7FFFFFFF) <<< 32) | (startSector512 & 0xFFFFFFFF)`. -/
@[inline]
def packLpExtentResult (numSectors512 startSector512 : UInt64) : UInt64 :=
  ((1 : UInt64) <<< 63) |||
  ((numSectors512 &&& 0x7FFFFFFF) <<< 32) |||
  (startSector512 &&& 0xFFFFFFFF)

/-- Converts a 512-byte sector offset inside `super` to an absolute 4096-byte UFS LBA:
    `superFirstLba + (sector512 >>> 3)`. -/
@[export silo_ufs_lp_sector_to_lba]
def lpSectorToLba (superFirstLba sector512 : UInt64) : UInt64 :=
  superFirstLba + (sector512 >>> 3)

/-- Computes the 4096-byte UFS LBA of LP metadata slot `slotIdx` (`0` = primary slot A,
    `1` = primary slot B): `superFirstLba + 3 + slotIdx * (metaMaxSize / 4096)`.
    (LBA+0 = 4 KiB reserved, LBA+1 = Primary Geometry, LBA+2 = Backup Geometry, LBA+3 = Slot 0.) -/
@[export silo_ufs_lp_slot_lba]
def lpSlotLba (superFirstLba : UInt64) (metaMaxSize slotIdx : UInt32) : UInt64 :=
  let slotBlocks := metaMaxSize.toUInt64 >>> 12  -- metaMaxSize / 4096
  let s := slotIdx.toUInt64
  -- Supports slotIdx 0..3 without multiplication
  let slotOff :=
    if s == 0 then 0
    else if s == 1 then slotBlocks
    else if s == 2 then slotBlocks <<< 1
    else (slotBlocks <<< 1) + slotBlocks
  superFirstLba + 3 + slotOff

/-- Pure filesystem magic classifier from three 32-bit superblock words:
    - `word0x000` at byte offset `0x000` (`AVB0 = 0x30425641`)
    - `word0x400` at byte offset `0x400` (`EROFS = 0xE0F5E1E2`, `F2FS = 0xF2F52010`)
    - `word0x438` at byte offset `0x438` (`ext4 = 0xEF53` in low 16 bits) -/
def classifyFsMagic (word0x000 word0x400 word0x438 : UInt64) : UInt32 :=
  if word0x400 == erofsMagic then fsMagicErofs.toUInt32
  else if (word0x438 &&& 0xFFFF) == ext4Magic16 then fsMagicExt4.toUInt32
  else if word0x400 == f2fsMagic then fsMagicF2fs.toUInt32
  else if word0x000 == avbMagic then fsMagicAvb.toUInt32
  else fsMagicUnknown.toUInt32

/-! ## 4. Read-Only UFS DMA Scanners (Exported to Freestanding AArch64 EL2 C) -/

private partial def gptScanLoop (dmaOff limit targetTag idx : UInt64) : BaseIO UInt64 := do
  if idx >= limit then return 0
  let entryOff := dmaOff + (idx <<< 7)
  -- Skip unused entries (all-zero Type GUID)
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
    if matchGptNameWords targetTag
         w0.toUInt64 w1.toUInt64 w2.toUInt64 w3.toUInt64
         w4.toUInt64 w5.toUInt64 w6.toUInt64 then
      let firstLba ← dmaRead64 (entryOff + gptFirstLbaOff)
      return packGptFindResult idx firstLba
  gptScanLoop dmaOff limit targetTag (idx + 1)

/-- Scans up to `min(numEntries, 32)` 128-byte GPT partition entries in `g_ufs_dma_buf[dmaOff ..]`
    (typically `dmaOff = 0x1000` after `silo_ufs_read_block` of GPT entry LBA 2, 3, ...).
    - `targetTag`: `0="super"`, `1="vendor_a"`, `2="persist"`, `3="efs"`, `4="vendor_dlkm_a"`, `5="boot_a"`, `6="boot_b"`, `7="misc"`
    - Returns `(1 <<< 63) | (entryIdx <<< 56) | (firstLba & 0x00FFFFFFFFFFFFFF)` if found, else `0`. -/
@[export silo_ufs_gpt_find_part]
def gptFindPart (dmaOff : UInt64) (numEntries targetTag : UInt32) : BaseIO UInt64 := do
  let n64 := numEntries.toUInt64
  let limit := if n64 <= gptEntriesPerBlock then n64 else gptEntriesPerBlock
  gptScanLoop dmaOff limit targetTag.toUInt64 0

/-- Returns the 64-bit `last_lba` of GPT partition entry `entryIdx` (`0..31`) in
    `g_ufs_dma_buf[dmaOff ..]`, or `0` if `entryIdx >= 32`. -/
@[export silo_ufs_gpt_entry_last_lba]
def gptEntryLastLba (dmaOff : UInt64) (entryIdx : UInt32) : BaseIO UInt64 := do
  let idx64 := entryIdx.toUInt64
  if idx64 >= gptEntriesPerBlock then return 0
  dmaRead64 (dmaOff + (idx64 <<< 7) + gptLastLbaOff)

/-- Validates and parses Android `super` `LpMetadataGeometry` at `g_ufs_dma_buf[dmaOff ..]`
    (read from `super_first_lba + 1` on 4 KiB UFS, or backup at `super_first_lba + 2`).
    Returns `(1 <<< 63) | (slotCount <<< 48) | (metaMaxSize <<< 16) | structSize`, or `0` if invalid. -/
@[export silo_ufs_lp_parse_geometry]
def lpParseGeometry (dmaOff : UInt64) : BaseIO UInt64 := do
  let magic   ← dmaRead32 (dmaOff + lpGeometryOffMagic)
  let stSz    ← dmaRead32 (dmaOff + lpGeometryOffSize)
  let maxSz   ← dmaRead32 (dmaOff + lpGeometryOffMaxSz)
  let slots   ← dmaRead32 (dmaOff + lpGeometryOffSlots)
  let blkSz   ← dmaRead32 (dmaOff + lpGeometryOffBlkSz)
  return packLpGeometry magic.toUInt64 stSz.toUInt64 maxSz.toUInt64 slots.toUInt64 blkSz.toUInt64

private partial def lpScanPartitions
    (dmaOff hdrSize partOff partNum extOff extNum targetTag idx : UInt64) : BaseIO UInt64 := do
  if idx >= partNum then return 0
  let pRel := lpTableEntryOffset hdrSize partOff lpPartEntrySize idx
  if pRel + lpPartEntrySize > ufsBlockSize then return 0
  let pAbs := dmaOff + pRel
  let w0 ← dmaRead32 (pAbs + 0)
  let w1 ← dmaRead32 (pAbs + 4)
  let w2 ← dmaRead32 (pAbs + 8)
  let w3 ← dmaRead32 (pAbs + 12)
  if matchLpNameWords targetTag w0.toUInt64 w1.toUInt64 w2.toUInt64 w3.toUInt64 then
    let firstExt ← dmaRead32 (pAbs + lpPartOffFirstExt)
    let numExt   ← dmaRead32 (pAbs + lpPartOffNumExt)
    let fIdx := firstExt.toUInt64
    if numExt.toUInt64 == 0 || fIdx >= extNum then return 0
    let eRel := lpTableEntryOffset hdrSize extOff lpExtEntrySize fIdx
    if eRel + lpExtEntrySize > ufsBlockSize then return 0
    let eAbs := dmaOff + eRel
    let numSectors ← dmaRead64 (eAbs + lpExtOffNumSectors)
    let targetType ← dmaRead32 (eAbs + lpExtOffTargetType)
    let targetData ← dmaRead64 (eAbs + lpExtOffTargetData)
    if targetType.toUInt64 != lpTargetTypeLinear then return 0
    return packLpExtentResult numSectors targetData
  lpScanPartitions dmaOff hdrSize partOff partNum extOff extNum targetTag (idx + 1)

/-- Parses Android `super` `LpMetadataHeader` + `LpMetadataPartition` + `LpMetadataExtent` tables
    from `g_ufs_dma_buf[dmaOff ..]` (read from `super_first_lba + 3` for slot 0).
    - `targetTag`: `0="vendor_a"`, `1="vendor_dlkm_a"`, `2="vendor_b"`, `3="system_a"`
    - Returns `(1 <<< 63) | ((numSectors512 & 0x7FFFFFFF) <<< 32) | (startSector512 & 0xFFFFFFFF)`,
      or `0` if header invalid / partition not found / non-linear extent. -/
@[export silo_ufs_lp_find_vendor]
def lpFindVendor (dmaOff : UInt64) (targetTag : UInt32) : BaseIO UInt64 := do
  let magic    ← dmaRead32 (dmaOff + lpHeaderOffMagic)
  if magic.toUInt64 != lpHeaderMagic then return 0
  let verWord  ← dmaRead32 (dmaOff + lpHeaderOffVer)
  let majorVer := verWord.toUInt64 &&& 0xFFFF
  if majorVer != lpHeaderMajorV10 then return 0
  let hdrSz32  ← dmaRead32 (dmaOff + lpHeaderOffHdrSize)
  let hdrSize  := hdrSz32.toUInt64
  if hdrSize < lpHeaderMinSize || hdrSize > ufsBlockSize || (hdrSize &&& 3) != 0 then return 0
  let partOff  ← dmaRead32 (dmaOff + lpHeaderOffPartOff)
  let partNum  ← dmaRead32 (dmaOff + lpHeaderOffPartNum)
  let partESz  ← dmaRead32 (dmaOff + lpHeaderOffPartESz)
  let extOff   ← dmaRead32 (dmaOff + lpHeaderOffExtOff)
  let extNum   ← dmaRead32 (dmaOff + lpHeaderOffExtNum)
  let extESz   ← dmaRead32 (dmaOff + lpHeaderOffExtESz)
  if partESz.toUInt64 != lpPartEntrySize || extESz.toUInt64 != lpExtEntrySize then return 0
  if (partOff.toUInt64 &&& 3) != 0 || (extOff.toUInt64 &&& 3) != 0 then return 0
  let pLimit := if partNum.toUInt64 <= 64 then partNum.toUInt64 else 64
  lpScanPartitions dmaOff hdrSize partOff.toUInt64 pLimit extOff.toUInt64 extNum.toUInt64
    targetTag.toUInt64 0

/-- Probes the first 4096-byte block of a partition in `g_ufs_dma_buf[dmaOff ..]` and classifies
    its filesystem superblock magic:
    - `1` = `EROFS` (`0xE0F5E1E2` at `+1024`)
    - `2` = `ext4`  (`0xEF53` at `+1080`)
    - `3` = `F2FS`  (`0xF2F52010` at `+1024`)
    - `4` = `AVB0`  (`0x30425641` at `+0`)
    - `0` = unknown. -/
@[export silo_ufs_probe_fs_magic]
def probeFsMagic (dmaOff : UInt64) : BaseIO UInt32 := do
  let w0   ← dmaRead32 (dmaOff + 0x000)
  let w400 ← dmaRead32 (dmaOff + 0x400)
  let w438 ← dmaRead32 (dmaOff + 0x438)
  return classifyFsMagic w0.toUInt64 w400.toUInt64 w438.toUInt64

/-! ## 5. Kernel-Checked `decide` Proof Bundles -/

/-- UTF-16LE GPT name matching accepts exact targets and rejects prefixes/mismatches. -/
theorem gpt_utf16le_name_matching :
    -- Exact matches for all 6 supported targets
    matchGptNameWords gptTagSuper       0x00750073 0x00650070 0x00000072 0 0 0 0 = true ∧
    matchGptNameWords gptTagVendorA     0x00650076 0x0064006e 0x0072006f 0x0061005f 0 0 0 = true ∧
    matchGptNameWords gptTagPersist     0x00650070 0x00730072 0x00730069 0x00000074 0 0 0 = true ∧
    matchGptNameWords gptTagEfs         0x00660065 0x00000073 0 0 0 0 0 = true ∧
    matchGptNameWords gptTagVendorDlkmA 0x00650076 0x0064006e 0x0072006f 0x0064005f 0x006b006c 0x005f006d 0x00000061 = true ∧
    matchGptNameWords gptTagBootA       0x006f0062 0x0074006f 0x0061005f 0 0 0 0 = true ∧
    matchGptNameWords gptTagBootB       0x006f0062 0x0074006f 0x0062005f 0 0 0 0 = true ∧
    matchGptNameWords gptTagMisc        0x0069006d 0x00630073 0 0 0 0 0 = true ∧
    -- Strict NUL-termination rejects extensions like "super_" or "efs_backup" or "vendor_b" or boot_a/boot_b swap
    matchGptNameWords gptTagSuper       0x00750073 0x00650070 0x005f0072 0 0 0 0 = false ∧
    matchGptNameWords gptTagEfs         0x00660065 0x005f0073 0 0 0 0 0 = false ∧
    matchGptNameWords gptTagBootB       0x006f0062 0x0074006f 0x0061005f 0 0 0 0 = false ∧
    matchGptNameWords gptTagBootA       0x006f0062 0x0074006f 0x0062005f 0 0 0 0 = false ∧
    matchGptNameWords gptTagMisc        0x0069006d 0x00630073 0x0000005f 0 0 0 0 = false ∧
    matchGptNameWords gptTagVendorA     0x00650076 0x0064006e 0x0072006f 0x0062005f 0 0 0 = false := by decide

/-- LP Geometry `0x616C4467` validation & bit-packing (A/B 2 slots, 64 KiB max, 52 B struct). -/
theorem lp_geometry_parse_and_reject :
    packLpGeometry 0x616C4467 52 65536 2 4096 =
      (((1 : UInt64) <<< 63) ||| ((2 : UInt64) <<< 48) ||| ((65536 : UInt64) <<< 16) ||| 52) ∧
    packLpGeometry 0xDEADBEEF 52 65536 2 4096 = 0 ∧
    packLpGeometry 0x616C4467 32 65536 2 4096 = 0 ∧
    packLpGeometry 0x616C4467 52 65536 0 4096 = 0 ∧
    packLpGeometry 0x616C4467 52 65535 2 4096 = 0 := by decide

/-- LP Header v1.0 (`128` B) & v1.2 (`256` B) partition (52 B) & extent (24 B) table offsets
    and ASCII partition name matching. -/
theorem lp_header_tables_and_names :
    lpTableEntryOffset 128 0   52 0 = 128 ∧
    lpTableEntryOffset 256 0   52 3 = 412 ∧
    lpTableEntryOffset 256 520 24 2 = 824 ∧
    matchLpNameWords lpTagVendorA     0x646e6576 0x615f726f 0x00000000 0 = true ∧
    matchLpNameWords lpTagVendorDlkmA 0x646e6576 0x645f726f 0x5f6d6b6c 0x00000061 = true ∧
    matchLpNameWords lpTagVendorB     0x646e6576 0x625f726f 0x00000000 0 = true ∧
    matchLpNameWords lpTagSystemA     0x74737973 0x615f6d65 0x00000000 0 = true ∧
    -- Reject cross-slot & suffixed names
    matchLpNameWords lpTagVendorA     0x646e6576 0x625f726f 0x00000000 0 = false ∧
    matchLpNameWords lpTagVendorA     0x646e6576 0x615f726f 0x0000005f 0 = false := by decide

/-- Extent 512-byte sector -> 4096-byte UFS LBA conversion & LP slot LBA addresses. -/
theorem lp_extent_sector_to_ufs_lba :
    lpSectorToLba 0x10000 2048 = 0x10100 ∧
    lpSectorToLba 0x10000 8192 = 0x10400 ∧
    lpSlotLba 0x10000 65536 0 = 0x10003 ∧
    lpSlotLba 0x10000 65536 1 = 0x10013 := by decide

/-- Filesystem superblock magic classification (`EROFS`, `ext4`, `F2FS`, `AVB0`, unknown). -/
theorem fs_magic_classification :
    classifyFsMagic 0          0xE0F5E1E2 0          = 1 ∧
    classifyFsMagic 0          0          0x0001EF53 = 2 ∧
    classifyFsMagic 0          0xF2F52010 0          = 3 ∧
    classifyFsMagic 0x30425641 0          0          = 4 ∧
    classifyFsMagic 0          0          0          = 0 := by decide

end SiloUfsScan
