/-! # SiloExt4 — Pure-Lean 4 100% Read-Only `ext4` Filesystem Reader

Bare-metal ARM64 EL2 read-only `ext4` parser targeting Google Pixel 9 Pro XL (`komodo`,
Tensor G4 / `zumapro`) `vendor_a` (`LBA 0x0e85e6`, uncompressed `ext4`) and `vendor_dlkm_a`
(`LBA 0x1242e6`, uncompressed `ext4`) to locate factory Broadcom `BCM4390` Wi-Fi 7 firmware
(`fw_bcmdhd*.bin`, `bcmdhd*.cal`, `bcmdhd_clm.blob`) directly from UFS 4.0 with zero Linux.

Verified against the Linux kernel `ext4` on-disk specification (`fs/ext4/ext4.h` &
`fs/ext4/ext4_extents.h`):
  - `ext4_super_block` at byte offset `1024 (0x400)` of block 0 (`s_magic = 0xEF53` at `+56`,
    `s_log_block_size = 2` for 4 KiB blocks at `+24`, `s_inodes_per_group` at `+40`,
    `s_inode_size` at `+88`, `s_feature_incompat` at `+96`, `s_desc_size` at `+254`).
  - `ext4_group_desc` (32 B or 64 B) starting at block 1: `bg_inode_table_lo` (`+8`) and
    `bg_inode_table_hi` (`+40` when `descSize >= 64`).
  - `ext4_inode`: `i_mode` (`+0`), `i_size_lo` (`+4`), `i_flags` (`+32`), inline 60-byte
    `ext4_extent_header` (`eh_magic = 0xF30A` at `+40`, `eh_entries` `+42`, `eh_max` `+44`,
    `eh_depth` `+46`, entries at `+52 + 12*i`).
  - External 4 KiB extent leaf/index blocks (`eh_magic = 0xF30A` at `+0`, up to 340 entries
    at `+12 + 12*i`) for multi-extent large files (`eh_depth >= 1`).
  - Linear `ext4_dir_entry_2` directory blocks (`inode` u32 `+0`, `rec_len` u16 `+4`,
    `name_len` u8 `+6`, `file_type` u8 `+7`, 4-byte-aligned ASCII `name[]` at `+8`).

Freestanding ARM64 EL2 invariants:
  - Strictly **READ-ONLY**: imports ONLY `el2_dma_read32` (0 new C externs, 0 `lean.h` changes).
  - Zero `Nat` / `Int` / `String` symbols, zero heap allocations, zero uninitialized globals
    (all constants are `abbrev`-inlined; no `initialize_*` call required).
-/

namespace SiloExt4

/-! ## 1. Narrow Read-Only DMA Boundary (Bounds-Checked in `pixel_main.c`) -/

@[extern "el2_dma_read32"]
opaque dmaRead32 (offset : UInt64) : BaseIO UInt32

/-! ## 2. Verified `ext4` On-Disk Constants (All `abbrev`) -/

abbrev ext4BlockSize       : UInt64 := 4096
abbrev ext4SuperOff        : UInt64 := 1024  -- 0x400 inside partition block 0
abbrev ext4Magic           : UInt64 := 0xEF53
abbrev ext4LogBlkSz4K      : UInt64 := 2     -- 1024 <<< 2 = 4096
abbrev ext4Incompat64Bit   : UInt64 := 0x0080

-- Superblock field offsets relative to `ext4SuperOff (0x400)`
abbrev sbOffLogBlkSize     : UInt64 := 24    -- +0x418 (u32)
abbrev sbOffInodesPerGrp   : UInt64 := 40    -- +0x428 (u32)
abbrev sbOffMagic          : UInt64 := 56    -- +0x438 (u16 in low 16 bits)
abbrev sbOffInodeSize      : UInt64 := 88    -- +0x458 (u16 in low 16 bits)
abbrev sbOffFeatIncompat   : UInt64 := 96    -- +0x460 (u32)
abbrev sbOffDescSizeWord   : UInt64 := 252   -- +0x4FC (`s_desc_size` u16 in HIGH 16 bits = +254!)

-- Group descriptor offsets
abbrev gdtOffInodeTblLo    : UInt64 := 8     -- u32
abbrev gdtOffInodeTblHi    : UInt64 := 40    -- u32 (valid iff descSize >= 64)

-- Inode & Extent Tree constants
abbrev inoOffMode          : UInt64 := 0     -- u16 in low 16 bits
abbrev inoOffSizeLo        : UInt64 := 4     -- u32
abbrev inoOffFlags         : UInt64 := 32    -- u32
abbrev inoOffBlock         : UInt64 := 40    -- 60-byte `i_block` (extent header starts here)
abbrev modeTypeDir         : UInt64 := 4     -- S_IFDIR >> 12 == 0x4

abbrev extHeaderMagic      : UInt64 := 0xF30A
abbrev extHeaderSize       : UInt64 := 12
abbrev extEntrySize        : UInt64 := 12
abbrev extMaxInlineEntries : UInt64 := 4     -- (60 - 12) / 12 = 4
abbrev extMaxBlockEntries  : UInt64 := 340   -- (4096 - 12) / 12 = 340
abbrev extInvalidDepth     : UInt64 := 0x7F
abbrev extUnwrittenFlag    : UInt64 := 0x8000

-- Firmware header classification codes for `silo_ext4_check_fw_magic`
abbrev fwMagicUnknown         : UInt64 := 0
abbrev fwMagicArmVec          : UInt64 := 1  -- ARM32 B (0xEAxxxxxx) or LDR pc,[pc,#] (0xE59FFxxx)
abbrev fwMagicElf             : UInt64 := 2  -- "\x7FELF" (0x464C457F)
abbrev fwMagicBcmTrx          : UInt64 := 3  -- Broadcom "HDR0" (0x30524448) / "TRX0" (0x30585254)
abbrev fwMagicCompressed      : UInt64 := 4  -- LZ4 frame/legacy or gzip (0x8B1F)
abbrev fwMagicSignedContainer : UInt64 := 5  -- "FWHD" / "SIGN" / "AVB0" / "RSA0" / ASN.1 DER 0x8230

-- Directory target tags for `silo_ext4_dir_find_tag`
abbrev dirTagFirmware      : UInt64 := 0  -- "firmware"
abbrev dirTagEtc           : UInt64 := 1  -- "etc"
abbrev dirTagWifi          : UInt64 := 2  -- "wifi"
abbrev dirTagFwBcmdhdBin   : UInt64 := 3  -- "fw_bcmdhd.bin"
abbrev dirTagBcmdhdCal     : UInt64 := 4  -- "bcmdhd.cal"
abbrev dirTagBcmdhdClmBlob : UInt64 := 5  -- "bcmdhd_clm.blob"
abbrev dirTagSynadhd       : UInt64 := 6  -- "synadhd"
abbrev dirTagBcmdhd        : UInt64 := 7  -- "bcmdhd"
abbrev dirTagWlan          : UInt64 := 8  -- "wlan"
abbrev dirTagFwBcmdhd4390  : UInt64 := 9  -- "fw_bcmdhd_4390.bin"
abbrev dirTagBcmdhd4390Cal : UInt64 := 10 -- "bcmdhd_4390.cal"
abbrev dirTagCaimito       : UInt64 := 11 -- "caimito"
abbrev dirTagKomodo        : UInt64 := 12 -- "komodo"
abbrev dirTagLib           : UInt64 := 13 -- "lib"
abbrev dirTagModules       : UInt64 := 14 -- "modules"
-- Track LP-1 camera sensor table browser tags (15..24)
abbrev dirTagCamera        : UInt64 := 15 -- "camera"
abbrev dirTagLib64         : UInt64 := 16 -- "lib64"
abbrev dirTagBin           : UInt64 := 17 -- "bin"
abbrev dirTagSensors       : UInt64 := 18 -- "sensors"
abbrev dirTagTuning        : UInt64 := 19 -- "tuning"
abbrev dirTagBoitata       : UInt64 := 20 -- "boitata"
abbrev dirTagTaotie        : UInt64 := 21 -- "taotie"
abbrev dirTagGnk           : UInt64 := 22 -- "gnk"
abbrev dirTagImx858        : UInt64 := 23 -- "imx858"
abbrev dirTagHw            : UInt64 := 24 -- "hw"

/-! ## 3. Pure Spec Functions (Shared Between Runtime Scanners & Kernel `decide` Proofs) -/

/-- Validates and packs `ext4_super_block` fields into one `UInt64`:
    `(1 <<< 63) | ((effDescSize & 0x7FFF) <<< 48) | ((inodeSize & 0xFFFF) <<< 32) | (inodesPerGroup & 0xFFFFFFFF)`,
    or `0` if invalid or block size != 4 KiB. -/
def packExt4Super (magic logBlkSz inodesPerGrp inodeSz featIncompat rawDescSz : UInt64) : UInt64 :=
  if magic != ext4Magic then 0
  else if logBlkSz != ext4LogBlkSz4K then 0
  else if inodesPerGrp == 0 then 0
  else if inodeSz < 128 || inodeSz > 1024 || (inodeSz &&& 3) != 0 then 0
  else
    let effDescSz :=
      if (featIncompat &&& ext4Incompat64Bit) != 0 && rawDescSz >= 64 && (rawDescSz &&& 3) == 0 then
        rawDescSz
      else
        32
    ((1 : UInt64) <<< 63) |||
    ((effDescSz &&& 0x7FFF) <<< 48) |||
    ((inodeSz &&& 0xFFFF) <<< 32) |||
    (inodesPerGrp &&& 0xFFFFFFFF)

/-- Computes `groupIdx * descSize` without multiplication for standard 32 B / 64 B / 128 B
    ext4 block group descriptors. -/
def gdtEntryOffset (groupIdx descSize : UInt64) : UInt64 :=
  if descSize == 32 then groupIdx <<< 5
  else if descSize == 64 then groupIdx <<< 6
  else if descSize == 128 then groupIdx <<< 7
  else 0xFFFF  -- reject unsupported descriptor size cleanly

/-- Packs `ext4_inode` summary word:
    `(isDir <<< 63) | ((ehDepth & 0x7F) <<< 56) | ((ehEntries & 0xFF) <<< 48) | (sizeLo & 0xFFFFFFFF)`.
    If `ehMagic != 0xF30A`, sets `ehDepth = 0x7F` and `ehEntries = 0`. -/
def packInodeInfo (mode sizeLo ehMagic ehEntries ehDepth : UInt64) : UInt64 :=
  let isDir : UInt64 := if ((mode >>> 12) &&& 0xF) == modeTypeDir then 1 else 0
  let (d, e) :=
    if ehMagic == extHeaderMagic then
      (ehDepth &&& 0x7F, ehEntries &&& 0xFF)
    else
      (extInvalidDepth, 0)
  (isDir <<< 63) ||| (d <<< 56) ||| (e <<< 48) ||| (sizeLo &&& 0xFFFFFFFF)

/-- Packs an `ext4_extent` (when `ehDepth == 0`) or `ext4_extent_idx` (when `ehDepth > 0`) entry:
    `(isUnwritten <<< 63) | ((eeLen & 0x7FFF) <<< 48) | ((eeBlock & 0xFFFF) <<< 32) | (eeStartLo & 0xFFFFFFFF)`.
    - For `ehDepth == 0`: `w0 = ee_block`, `w1 = (ee_start_hi << 16) | ee_len`, `w2 = ee_start_lo`.
      Per Linux `fs/ext4/ext4_extents.h`, `rawLen > 0x8000` (`32769..65535`) denotes an unwritten
      (zero-filled) extent of length `rawLen - 0x8000`; `rawLen <= 0x7FFF` is initialized.
      (Bit 63 = `isUnwritten` is 100% backward-compatible with callers masking `(ext >> 48) & 0x7FFF`.)
    - For `ehDepth > 0`:  `w0 = ei_block`, `w1 = ei_leaf_lo`, `w2 = ei_leaf_hi`
      (returns `isUnwritten = 0`, `eeLen = 1`, `eeStartLo = ei_leaf_lo`). -/
def packExtentEntry (ehDepth w0 w1 w2 : UInt64) : UInt64 :=
  let eeBlock := w0 &&& 0xFFFF
  if ehDepth == 0 then
    let rawLen := w1 &&& 0xFFFF
    let (unwritten, eeLen) :=
      if rawLen > extUnwrittenFlag then
        ((1 : UInt64), rawLen - extUnwrittenFlag)
      else if rawLen == extUnwrittenFlag then
        ((0 : UInt64), 0x7FFF)
      else
        ((0 : UInt64), rawLen)
    let eeStartLo := w2 &&& 0xFFFFFFFF
    (unwritten <<< 63) ||| ((eeLen &&& 0x7FFF) <<< 48) ||| (eeBlock <<< 32) ||| eeStartLo
  else
    let eiLeafLo := w1 &&& 0xFFFFFFFF
    ((1 : UInt64) <<< 48) ||| (eeBlock <<< 32) ||| eiLeafLo

/-- Unpacks the block count (`ee_len`, `0..32767`) from a packed extent word. -/
@[export silo_ext4_extent_unpack_len]
def extentUnpackLen (ext : UInt64) : UInt32 :=
  ((ext >>> 48) &&& 0x7FFF).toUInt32

/-- Unpacks the logical 4 KiB file block offset (`ee_block`) from a packed extent word.
    Callers MUST write extent block `b` to byte offset `(lblock + b) * 4096` (NOT sequential
    `written`), zero-filling any sparse gaps between extents! -/
@[export silo_ext4_extent_unpack_lblock]
def extentUnpackLblock (ext : UInt64) : UInt32 :=
  ((ext >>> 32) &&& 0xFFFF).toUInt32

/-- Unpacks the physical 4 KiB partition block (`ee_start_lo` or `ei_leaf_lo`) from a packed extent. -/
@[export silo_ext4_extent_unpack_pblock]
def extentUnpackPblock (ext : UInt64) : UInt32 :=
  (ext &&& 0xFFFFFFFF).toUInt32

/-- Returns `1` iff the packed leaf extent is an ext4 unwritten (zero-filled) extent (`raw ee_len > 32768`). -/
@[export silo_ext4_extent_is_unwritten]
def extentIsUnwritten (ext : UInt64) : UInt32 :=
  ((ext >>> 63) &&& 1).toUInt32

/-- Computes exact byte offset inside the file/TCM for block `blockInExtent` of packed extent `ext`:
    `((ee_block + blockInExtent) <<< 12)`. -/
@[export silo_ext4_extent_byte_offset]
def extentByteOffset (ext : UInt64) (blockInExtent : UInt32) : UInt64 :=
  (((ext >>> 32) &&& 0xFFFF) + blockInExtent.toUInt64) <<< 12

/-- Returns `1` iff `hdr` (from `silo_ext4_extent_block_header`) is a valid leaf block (`eh_depth == 0`). -/
@[export silo_ext4_extent_block_is_leaf]
def extentBlockIsLeaf (hdr : UInt64) : UInt32 :=
  if (hdr >>> 63) == 1 && ((hdr >>> 32) &&& 0xFFFF) == 0 then 1 else 0

/-- Classifies the first 16 bytes (`w0..w3`, little-endian) of a firmware file read from `ext4`:
    - `1`: Raw ARM32 exception vector (`B <imm24>` `0xEAxxxxxx` or `LDR pc, [pc, #imm]` `0xE59FFxxx`)
    - `2`: ELF (`0x464C457F`, `"\x7FELF"`)
    - `3`: Broadcom `HDR0` (`0x30524448`) or `TRX0` (`0x30585254`)
    - `4`: Compressed container (`LZ4` `0x184D2204`/`0x184C2102` or `gzip` `0x8B1F`)
    - `5`: Signed firmware container (`"FWHD"`, `"SIGN"`, `"AVB0"`, `"RSA0"`, or ASN.1 DER `0x8230`)
    - `0`: Unknown / raw encrypted / opaque binary (inspect raw `w0..w3`). -/
@[export silo_ext4_check_fw_magic]
def checkFwMagic (w0 w1 w2 w3 : UInt32) : UInt32 :=
  let u0 := w0.toUInt64
  let u1 := w1.toUInt64
  let _  := w2.toUInt64 ^^^ w3.toUInt64
  if (u0 &&& 0xFF000000) == 0xEA000000 || (u0 &&& 0xFFFFF000) == 0xE59FF000 then
    fwMagicArmVec.toUInt32
  else if u0 == 0x464C457F then
    fwMagicElf.toUInt32
  else if u0 == 0x30524448 || u0 == 0x30585254 then
    fwMagicBcmTrx.toUInt32
  else if u0 == 0x184D2204 || u0 == 0x184C2102 || (u0 &&& 0xFFFF) == 0x8B1F then
    fwMagicCompressed.toUInt32
  else if u0 == 0x44485746 || u0 == 0x4E474953 || u0 == 0x30425641 ||
          u0 == 0x30415352 || (u0 &&& 0xFFFF) == 0x8230 ||
          ((u1 &&& 0xFF000000) == 0xEA000000 && u0 != 0 && u0 != 0xFFFFFFFF) then
    fwMagicSignedContainer.toUInt32
  else
    fwMagicUnknown.toUInt32

/-- Exact `ext4_dir_entry_2` ASCII filename matcher over `nameLen` and up to 5 32-bit LE words
    (`w0..w4`), strictly masking the final partial word because `ext4_dir_entry_2` padding bytes
    beyond `name_len` are not guaranteed zero. -/
def matchDirTagWords (tag nameLen w0 w1 w2 w3 w4 : UInt64) : Bool :=
  if tag == dirTagFirmware then
    nameLen == 8 && w0 == 0x6d726966 && w1 == 0x65726177
  else if tag == dirTagEtc then
    nameLen == 3 && (w0 &&& 0x00FFFFFF) == 0x00637465
  else if tag == dirTagWifi then
    nameLen == 4 && w0 == 0x69666977
  else if tag == dirTagFwBcmdhdBin then
    nameLen == 13 && w0 == 0x625f7766 && w1 == 0x68646d63 &&
    w2 == 0x69622e64 && (w3 &&& 0x000000FF) == 0x0000006e
  else if tag == dirTagBcmdhdCal then
    nameLen == 10 && w0 == 0x646d6362 && w1 == 0x632e6468 &&
    (w2 &&& 0x0000FFFF) == 0x00006c61
  else if tag == dirTagBcmdhdClmBlob then
    nameLen == 15 && w0 == 0x646d6362 && w1 == 0x635f6468 &&
    w2 == 0x622e6d6c && (w3 &&& 0x00FFFFFF) == 0x00626f6c
  else if tag == dirTagSynadhd then
    nameLen == 7 && w0 == 0x616e7973 && (w1 &&& 0x00FFFFFF) == 0x00646864
  else if tag == dirTagBcmdhd then
    nameLen == 6 && w0 == 0x646d6362 && (w1 &&& 0x0000FFFF) == 0x00006468
  else if tag == dirTagWlan then
    nameLen == 4 && w0 == 0x6e616c77
  else if tag == dirTagFwBcmdhd4390 then
    nameLen == 18 && w0 == 0x625f7766 && w1 == 0x68646d63 &&
    w2 == 0x33345f64 && w3 == 0x622e3039 && (w4 &&& 0x0000FFFF) == 0x00006e69
  else if tag == dirTagBcmdhd4390Cal then
    nameLen == 15 && w0 == 0x646d6362 && w1 == 0x345f6468 &&
    w2 == 0x2e303933 && (w3 &&& 0x00FFFFFF) == 0x006c6163
  else if tag == dirTagCaimito then
    nameLen == 7 && w0 == 0x6d696163 && (w1 &&& 0x00FFFFFF) == 0x006f7469
  else if tag == dirTagKomodo then
    nameLen == 6 && w0 == 0x6f6d6f6b && (w1 &&& 0x0000FFFF) == 0x00006f64
  else if tag == dirTagLib then
    nameLen == 3 && (w0 &&& 0x00FFFFFF) == 0x0062696c
  else if tag == dirTagModules then
    nameLen == 7 && w0 == 0x75646f6d && (w1 &&& 0x00FFFFFF) == 0x0073656c
  else if tag == dirTagCamera then
    nameLen == 6 && w0 == 0x656d6163 && (w1 &&& 0x0000FFFF) == 0x00006172
  else if tag == dirTagLib64 then
    nameLen == 5 && w0 == 0x3662696c && (w1 &&& 0x000000FF) == 0x00000034
  else if tag == dirTagBin then
    nameLen == 3 && (w0 &&& 0x00FFFFFF) == 0x006e6962
  else if tag == dirTagSensors then
    nameLen == 7 && w0 == 0x736e6573 && (w1 &&& 0x00FFFFFF) == 0x0073726f
  else if tag == dirTagTuning then
    nameLen == 6 && w0 == 0x696e7574 && (w1 &&& 0x0000FFFF) == 0x0000676e
  else if tag == dirTagBoitata then
    nameLen == 7 && w0 == 0x74696f62 && (w1 &&& 0x00FFFFFF) == 0x00617461
  else if tag == dirTagTaotie then
    nameLen == 6 && w0 == 0x746f6174 && (w1 &&& 0x0000FFFF) == 0x00006569
  else if tag == dirTagGnk then
    nameLen == 3 && (w0 &&& 0x00FFFFFF) == 0x006b6e67
  else if tag == dirTagImx858 then
    nameLen == 6 && w0 == 0x38786d69 && (w1 &&& 0x0000FFFF) == 0x00003835
  else if tag == dirTagHw then
    nameLen == 2 && (w0 &&& 0x0000FFFF) == 0x00007768
  else
    false

/-- Prefix match predicate for `silo_ext4_dir_find_prefix`:
    - When `pfx4 == 0`: wildcard matches any active non-empty entry (`nameLen >= 1`).
    - When `pfx4 != 0`: matches entries with `nameLen >= 4` whose first 4 ASCII bytes equal `pfx4`. -/
@[inline]
def matchDirPrefixWord (pfx4 nameLen w0 : UInt64) : Bool :=
  if pfx4 == 0 then nameLen >= 1
  else nameLen >= 4 && w0 == pfx4

@[inline]
def packDirTagResult (fileType inodeNum : UInt64) : UInt64 :=
  ((1 : UInt64) <<< 63) ||| ((fileType &&& 0xFF) <<< 48) ||| (inodeNum &&& 0xFFFFFFFF)

@[inline]
def packDirPrefixResult (nameLen nameByteOff inodeNum : UInt64) : UInt64 :=
  ((1 : UInt64) <<< 63) |||
  ((nameLen &&& 0x7F) <<< 56) |||
  ((nameByteOff &&& 0xFFFF) <<< 40) |||
  (inodeNum &&& 0xFFFFFFFF)

/-- Packs the `entryIdx`-th valid directory entry result for `silo_ext4_dir_entry_at`:
    `(1 <<< 63) | ((fileType & 0x7F) <<< 56) | ((nameLen & 0xFF) <<< 48) | ((nameByteOff & 0xFFFF) <<< 32) | inodeNum`. -/
@[inline]
def packDirEntryAt (fileType nameLen nameByteOff inodeNum : UInt64) : UInt64 :=
  ((1 : UInt64) <<< 63) |||
  ((fileType &&& 0x7F) <<< 56) |||
  ((nameLen &&& 0xFF) <<< 48) |||
  ((nameByteOff &&& 0xFFFF) <<< 32) |||
  (inodeNum &&& 0xFFFFFFFF)

/-- Checks 4 byte-aligned positions (`b = 0..3`) inside a 64-bit sliding window `(cur | nxt << 32)`
    starting at word byte offset `basePos = w <<< 2` for 4-byte LE pattern `pat4`, honoring
    `pos >= startOff` and `pos + 4 <= 4096`. Returns `(1 <<< 63) | pos` on first hit, else `0`. -/
def matchWindow4 (cur nxt pat4 basePos startOff : UInt64) : UInt64 :=
  let m32 : UInt64 := 0xFFFFFFFF
  let win : UInt64 := (cur &&& m32) ||| ((nxt &&& m32) <<< 32)
  let p0 := basePos
  if p0 >= startOff && p0 + 4 <= ext4BlockSize && (win &&& m32) == pat4 then
    ((1 : UInt64) <<< 63) ||| p0
  else
    let p1 := basePos + 1
    if p1 >= startOff && p1 + 4 <= ext4BlockSize && ((win >>> 8) &&& m32) == pat4 then
      ((1 : UInt64) <<< 63) ||| p1
    else
      let p2 := basePos + 2
      if p2 >= startOff && p2 + 4 <= ext4BlockSize && ((win >>> 16) &&& m32) == pat4 then
        ((1 : UInt64) <<< 63) ||| p2
      else
        let p3 := basePos + 3
        if p3 >= startOff && p3 + 4 <= ext4BlockSize && ((win >>> 24) &&& m32) == pat4 then
          ((1 : UInt64) <<< 63) ||| p3
        else
          0

/-! ## 4. Exported Read-Only `ext4` DMA Parsers (Zero Heap Allocs, Zero New C Externs) -/

/-- Parses `ext4_super_block` at `g_ufs_dma_buf[dmaOff + 1024 ..]` (from partition block 0).
    Returns `(1 <<< 63) | (descSize <<< 48) | (inodeSize <<< 32) | inodesPerGroup`, or `0` if invalid. -/
@[export silo_ext4_parse_super]
def parseSuper (dmaOff : UInt64) : BaseIO UInt64 := do
  let sb := dmaOff + ext4SuperOff
  let logBlkSz   ← dmaRead32 (sb + sbOffLogBlkSize)
  let inoPerGrp  ← dmaRead32 (sb + sbOffInodesPerGrp)
  let magicWord  ← dmaRead32 (sb + sbOffMagic)
  let inoSzWord  ← dmaRead32 (sb + sbOffInodeSize)
  let featInc    ← dmaRead32 (sb + sbOffFeatIncompat)
  let descWord   ← dmaRead32 (sb + sbOffDescSizeWord)
  let magic      := magicWord.toUInt64 &&& 0xFFFF
  let inodeSz    := inoSzWord.toUInt64 &&& 0xFFFF
  let rawDescSz  := (descWord.toUInt64 >>> 16) &&& 0xFFFF
  return packExt4Super magic logBlkSz.toUInt64 inoPerGrp.toUInt64
                       inodeSz featInc.toUInt64 rawDescSz

/-- Reads the starting 4 KiB block number of block group `groupIdx`'s inode table from a
    GDT block in `g_ufs_dma_buf[dmaOff ..]` (partition block 1 for groups 0..63/127).
    Handles both 32-byte (`bg_inode_table_lo` only) and 64-byte (`hi <<< 32 | lo`) descriptors. -/
@[export silo_ext4_gdt_inode_table]
def gdtInodeTable (dmaOff : UInt64) (groupIdx descSize : UInt32) : BaseIO UInt64 := do
  let ds := descSize.toUInt64
  let off := gdtEntryOffset groupIdx.toUInt64 ds
  if off + 12 > ext4BlockSize then return 0
  let lo ← dmaRead32 (dmaOff + off + gdtOffInodeTblLo)
  if ds >= 64 then
    if off + 44 > ext4BlockSize then return 0
    let hi ← dmaRead32 (dmaOff + off + gdtOffInodeTblHi)
    return (hi.toUInt64 <<< 32) ||| lo.toUInt64
  else
    return lo.toUInt64

/-- Reads summary metadata for the `ext4_inode` at `g_ufs_dma_buf[dmaOff + inoOffsetBytes ..]`:
    returns `(isDir <<< 63) | (ehDepth <<< 56) | (ehEntries <<< 48) | (sizeLo & 0xFFFFFFFF)`.
    (`ehDepth == 0x7F` if `eh_magic != 0xF30A`.) -/
@[export silo_ext4_inode_info]
def inodeInfo (dmaOff : UInt64) (inoOffsetBytes : UInt32) : BaseIO UInt64 := do
  let off := inoOffsetBytes.toUInt64
  if (off &&& 3) != 0 || off + 64 > ext4BlockSize then return 0
  let base := dmaOff + off
  let wMode ← dmaRead32 (base + inoOffMode)
  let wSize ← dmaRead32 (base + inoOffSizeLo)
  let wEh0  ← dmaRead32 (base + inoOffBlock + 0)
  let wEh1  ← dmaRead32 (base + inoOffBlock + 4)
  let mode      := wMode.toUInt64 &&& 0xFFFF
  let ehMagic   := wEh0.toUInt64 &&& 0xFFFF
  let ehEntries := (wEh0.toUInt64 >>> 16) &&& 0xFFFF
  let ehDepth   := (wEh1.toUInt64 >>> 16) &&& 0xFFFF
  return packInodeInfo mode wSize.toUInt64 ehMagic ehEntries ehDepth

/-- Reads inline extent (or index) entry `extIdx` (`0..3`) from an `ext4_inode` at
    `g_ufs_dma_buf[dmaOff + inoOffsetBytes ..]`.
    Returns `(eeLen <<< 48) | (eeBlock <<< 32) | eeStartLo` (when `eh_depth > 0`, `eeStartLo`
    holds `ei_leaf_lo` and `eeLen = 1`), or `0` if invalid/out of range. -/
@[export silo_ext4_inode_extent]
def inodeExtent (dmaOff : UInt64) (inoOffsetBytes extIdx : UInt32) : BaseIO UInt64 := do
  let off := inoOffsetBytes.toUInt64
  let idx := extIdx.toUInt64
  if (off &&& 3) != 0 || off + 100 > ext4BlockSize || idx >= extMaxInlineEntries then return 0
  let ehBase := dmaOff + off + inoOffBlock
  let wEh0 ← dmaRead32 (ehBase + 0)
  let wEh1 ← dmaRead32 (ehBase + 4)
  let ehMagic   := wEh0.toUInt64 &&& 0xFFFF
  let ehEntries := (wEh0.toUInt64 >>> 16) &&& 0xFFFF
  let ehDepth   := (wEh1.toUInt64 >>> 16) &&& 0xFFFF
  if ehMagic != extHeaderMagic || idx >= ehEntries then return 0
  -- entry offset = 12 + idx * 12 = 12 + (idx <<< 3) + (idx <<< 2)
  let eOff := ehBase + extHeaderSize + (idx <<< 3) + (idx <<< 2)
  let w0 ← dmaRead32 (eOff + 0)
  let w1 ← dmaRead32 (eOff + 4)
  let w2 ← dmaRead32 (eOff + 8)
  return packExtentEntry ehDepth w0.toUInt64 w1.toUInt64 w2.toUInt64

/-- Reads the `ext4_extent_header` at offset `0` of an external 4 KiB extent leaf/index block
    in `g_ufs_dma_buf[dmaOff ..]`.
    Returns `(1 <<< 63) | (ehDepth <<< 32) | (ehMax <<< 16) | ehEntries`, or `0` if magic != `0xF30A`. -/
@[export silo_ext4_extent_block_header]
def extentBlockHeader (dmaOff : UInt64) : BaseIO UInt64 := do
  let wEh0 ← dmaRead32 (dmaOff + 0)
  let wEh1 ← dmaRead32 (dmaOff + 4)
  let ehMagic   := wEh0.toUInt64 &&& 0xFFFF
  if ehMagic != extHeaderMagic then return 0
  let ehEntries := (wEh0.toUInt64 >>> 16) &&& 0xFFFF
  let ehMax     := wEh1.toUInt64 &&& 0xFFFF
  let ehDepth   := (wEh1.toUInt64 >>> 16) &&& 0xFFFF
  return ((1 : UInt64) <<< 63) ||| (ehDepth <<< 32) ||| (ehMax <<< 16) ||| ehEntries

/-- Reads extent (or index) entry `extIdx` (`0..339`) from an external 4 KiB extent block
    (`eh_magic == 0xF30A` at offset `0` of `g_ufs_dma_buf[dmaOff ..]`).
    Returns `(eeLen <<< 48) | (eeBlock <<< 32) | eeStartLo`, or `0` if invalid/out of range. -/
@[export silo_ext4_extent_block_entry]
def extentBlockEntry (dmaOff : UInt64) (extIdx : UInt32) : BaseIO UInt64 := do
  let idx := extIdx.toUInt64
  if idx >= extMaxBlockEntries then return 0
  let wEh0 ← dmaRead32 (dmaOff + 0)
  let wEh1 ← dmaRead32 (dmaOff + 4)
  let ehMagic   := wEh0.toUInt64 &&& 0xFFFF
  let ehEntries := (wEh0.toUInt64 >>> 16) &&& 0xFFFF
  let ehDepth   := (wEh1.toUInt64 >>> 16) &&& 0xFFFF
  if ehMagic != extHeaderMagic || idx >= ehEntries then return 0
  let relOff := extHeaderSize + (idx <<< 3) + (idx <<< 2)
  if relOff + extEntrySize > ext4BlockSize then return 0
  let eOff := dmaOff + relOff
  let w0 ← dmaRead32 (eOff + 0)
  let w1 ← dmaRead32 (eOff + 4)
  let w2 ← dmaRead32 (eOff + 8)
  return packExtentEntry ehDepth w0.toUInt64 w1.toUInt64 w2.toUInt64

private partial def dirScanTagLoop (dmaOff tag pos fuel : UInt64) : BaseIO UInt64 := do
  if fuel == 0 || pos + 8 > ext4BlockSize || (pos &&& 3) != 0 then return 0
  let ino32 ← dmaRead32 (dmaOff + pos + 0)
  let meta32 ← dmaRead32 (dmaOff + pos + 4)
  let recLen   := meta32.toUInt64 &&& 0xFFFF
  let nameLen  := (meta32.toUInt64 >>> 16) &&& 0xFF
  let fileType := (meta32.toUInt64 >>> 24) &&& 0xFF
  if recLen < 8 || (recLen &&& 3) != 0 || pos + recLen > ext4BlockSize then return 0
  let ino := ino32.toUInt64
  if ino != 0 && nameLen > 0 && nameLen <= 20 && pos + 8 + nameLen <= ext4BlockSize then
    let nOff := dmaOff + pos + 8
    let w0 ← dmaRead32 (nOff + 0)
    let w1 ← if nameLen > 4  then dmaRead32 (nOff + 4)  else pure 0
    let w2 ← if nameLen > 8  then dmaRead32 (nOff + 8)  else pure 0
    let w3 ← if nameLen > 12 then dmaRead32 (nOff + 12) else pure 0
    let w4 ← if nameLen > 16 then dmaRead32 (nOff + 16) else pure 0
    if matchDirTagWords tag nameLen w0.toUInt64 w1.toUInt64 w2.toUInt64 w3.toUInt64 w4.toUInt64 then
      return packDirTagResult fileType ino
  dirScanTagLoop dmaOff tag (pos + recLen) (fuel - 1)

/-- Walks a 4 KiB `ext4_dir_entry_2` directory block at `g_ufs_dma_buf[dmaOff ..]` to locate
    known Pixel `vendor_a` Wi-Fi path component `nameTag` (`0..14`):
    `0="firmware"`, `1="etc"`, `2="wifi"`, `3="fw_bcmdhd.bin"`, `4="bcmdhd.cal"`,
    `5="bcmdhd_clm.blob"`, `6="synadhd"`, `7="bcmdhd"`, `8="wlan"`, `9="fw_bcmdhd_4390.bin"`,
    `10="bcmdhd_4390.cal"`, `11="caimito"`, `12="komodo"`, `13="lib"`, `14="modules"`.
    Returns `(1 <<< 63) | (fileType <<< 48) | inodeNum`, or `0` if not found. -/
@[export silo_ext4_dir_find_tag]
def dirFindTag (dmaOff : UInt64) (nameTag : UInt32) : BaseIO UInt64 :=
  dirScanTagLoop dmaOff nameTag.toUInt64 0 512

private partial def dirScanPrefixLoop (dmaOff pfx4 remSkip pos fuel : UInt64) : BaseIO UInt64 := do
  if fuel == 0 || pos + 8 > ext4BlockSize || (pos &&& 3) != 0 then return 0
  let ino32  ← dmaRead32 (dmaOff + pos + 0)
  let meta32 ← dmaRead32 (dmaOff + pos + 4)
  let recLen  := meta32.toUInt64 &&& 0xFFFF
  let nameLen := (meta32.toUInt64 >>> 16) &&& 0xFF
  if recLen < 8 || (recLen &&& 3) != 0 || pos + recLen > ext4BlockSize then return 0
  let ino := ino32.toUInt64
  if ino != 0 && nameLen > 0 && pos + 8 + nameLen <= ext4BlockSize then
    let w0 ← if pos + 12 <= ext4BlockSize then dmaRead32 (dmaOff + pos + 8) else pure 0
    if matchDirPrefixWord pfx4 nameLen w0.toUInt64 then
      if remSkip == 0 then
        return packDirPrefixResult nameLen (pos + 8) ino
      else
        return ← dirScanPrefixLoop dmaOff pfx4 (remSkip - 1) (pos + recLen) (fuel - 1)
  dirScanPrefixLoop dmaOff pfx4 remSkip (pos + recLen) (fuel - 1)

/-- Walks a 4 KiB `ext4_dir_entry_2` directory block at `g_ufs_dma_buf[dmaOff ..]` to find the
    `(skipMatches)`-th entry whose first 4 ASCII bytes match `pfx4` (or ANY active entry when
    `pfx4 == 0`, enabling full directory listing!).
    Returns `(1 <<< 63) | ((nameLen & 0x7F) <<< 56) | ((nameByteOffset & 0xFFFF) <<< 40) | inodeNum`,
    or `0` if not found. -/
@[export silo_ext4_dir_find_prefix]
def dirFindPrefix (dmaOff : UInt64) (pfx4 skipMatches : UInt32) : BaseIO UInt64 :=
  dirScanPrefixLoop dmaOff pfx4.toUInt64 skipMatches.toUInt64 0 512

private partial def dirEntryAtLoop (dmaOff remIdx pos fuel : UInt64) : BaseIO UInt64 := do
  if fuel == 0 || pos + 8 > ext4BlockSize || (pos &&& 3) != 0 then return 0
  let ino32  ← dmaRead32 (dmaOff + pos + 0)
  let meta32 ← dmaRead32 (dmaOff + pos + 4)
  let recLen   := meta32.toUInt64 &&& 0xFFFF
  let nameLen  := (meta32.toUInt64 >>> 16) &&& 0xFF
  let fileType := (meta32.toUInt64 >>> 24) &&& 0xFF
  if recLen < 8 || (recLen &&& 3) != 0 || pos + recLen > ext4BlockSize then return 0
  let ino := ino32.toUInt64
  if ino != 0 && nameLen > 0 && pos + 8 + nameLen <= ext4BlockSize then
    if remIdx == 0 then
      return packDirEntryAt fileType nameLen (pos + 8) ino
    else
      return ← dirEntryAtLoop dmaOff (remIdx - 1) (pos + recLen) (fuel - 1)
  dirEntryAtLoop dmaOff remIdx (pos + recLen) (fuel - 1)

/-- Returns the `entryIdx`-th valid non-deleted `ext4_dir_entry_2` in a 4 KiB directory block at
    `g_ufs_dma_buf[dmaOff ..]` as:
    `(1 <<< 63) | ((fileType & 0x7F) <<< 56) | ((nameLen & 0xFF) <<< 48) | ((nameByteOff & 0xFFFF) <<< 32) | inodeNum`,
    or `0` when past the last valid entry. -/
@[export silo_ext4_dir_entry_at]
def dirEntryAt (dmaOff : UInt64) (entryIdx : UInt32) : BaseIO UInt64 :=
  dirEntryAtLoop dmaOff entryIdx.toUInt64 0 512

private partial def findBytes4Loop (dmaOff pat4 startOff w cur : UInt64) : BaseIO UInt64 := do
  if w >= 1024 then return 0
  let nxt ← if w + 1 < 1024 then dmaRead32 (dmaOff + ((w + 1) <<< 2)) else pure 0
  let hit := matchWindow4 cur nxt.toUInt64 pat4 (w <<< 2) startOff
  if hit != 0 then return hit
  findBytes4Loop dmaOff pat4 startOff (w + 1) nxt.toUInt64

/-- Zero-allocation byte-aligned 4-byte LE pattern scanner over a 4 KiB DMA block at
    `g_ufs_dma_buf[dmaOff .. dmaOff + 4095]`, starting at byte offset `startOff` (`0..4092`).
    Finds patterns at ANY byte alignment (`+0/+1/+2/+3`, e.g., Samsung `0x6028`/`0x6F12` or Sony
    `0x0100`/`0x034C` register tables inside vendor camera blobs!).
    Returns `(1 <<< 63) | matchByteOffset`, or `0` if not found. -/
@[export silo_ext4_find_bytes4]
def findBytes4 (dmaOff : UInt64) (pat4 startOff : UInt32) : BaseIO UInt64 := do
  let s64 := startOff.toUInt64
  if s64 + 4 > ext4BlockSize then return 0
  let w0 := s64 >>> 2
  let cur ← dmaRead32 (dmaOff + (w0 <<< 2))
  findBytes4Loop dmaOff pat4.toUInt64 s64 w0 cur.toUInt64

/-! ## 5. Kernel-Checked `decide` Proof Bundles -/

/-- Superblock validation & packing (both 32-byte and 64-byte group descriptors) + invalid rejection. -/
theorem ext4_superblock_parse_proofs :
    -- 64-bit ext4 (descSize=64, inodeSize=256, inodesPerGroup=8192)
    packExt4Super 0xEF53 2 8192 256 0x00C2 64 =
      (((1 : UInt64) <<< 63) ||| ((64 : UInt64) <<< 48) ||| ((256 : UInt64) <<< 32) ||| 8192) ∧
    -- 32-bit ext4 without INCOMPAT_64BIT falls back cleanly to descSize=32
    packExt4Super 0xEF53 2 8192 256 0x0042 0 =
      (((1 : UInt64) <<< 63) ||| ((32 : UInt64) <<< 48) ||| ((256 : UInt64) <<< 32) ||| 8192) ∧
    -- Invalid magic / non-4K block size / zero inodes rejected
    packExt4Super 0xDEAD 2 8192 256 0x00C2 64 = 0 ∧
    packExt4Super 0xEF53 0 8192 256 0x00C2 64 = 0 ∧
    packExt4Super 0xEF53 2 0    256 0x00C2 64 = 0 := by decide

/-- Block Group Descriptor offsets for 32-byte and 64-byte descriptors. -/
theorem ext4_gdt_offset_proofs :
    gdtEntryOffset 0 32 = 0 ∧
    gdtEntryOffset 5 32 = 160 ∧
    gdtEntryOffset 0 64 = 0 ∧
    gdtEntryOffset 7 64 = 448 ∧
    gdtEntryOffset 63 64 = 4032 := by decide

/-- Inode header (`0xF30A`) and extent entry packing for both `eh_depth == 0` (leaf) and
    `eh_depth == 1` (index -> child leaf block). -/
theorem ext4_inode_and_extent_proofs :
    -- Directory inode (S_IFDIR = 0x41ED), eh_magic=0xF30A, entries=1, depth=0, size=4096
    packInodeInfo 0x41ED 4096 0xF30A 1 0 =
      (((1 : UInt64) <<< 63) ||| ((0 : UInt64) <<< 56) ||| ((1 : UInt64) <<< 48) ||| 4096) ∧
    -- Large regular file (S_IFREG = 0x81A4), depth=1, entries=2, size=1572864 (1.5 MiB)
    packInodeInfo 0x81A4 1572864 0xF30A 2 1 =
      (((0 : UInt64) <<< 63) ||| ((1 : UInt64) <<< 56) ||| ((2 : UInt64) <<< 48) ||| 1572864) ∧
    -- Non-extent inode (bad eh_magic) flagged with ehDepth=0x7F, ehEntries=0
    packInodeInfo 0xA1FF 20 0x0000 0 0 =
      (((0 : UInt64) <<< 63) ||| ((0x7F : UInt64) <<< 56) ||| 20) ∧
    -- Depth-0 initialized extent: ee_block=46, ee_len=384, ee_start_lo=0x1234
    packExtentEntry 0 46 384 0x1234 =
      (((384 : UInt64) <<< 48) ||| ((46 : UInt64) <<< 32) ||| 0x1234) ∧
    -- Depth-0 unwritten extent (raw ee_len = 0x8000 + 12 = 0x800C): bit 63 set, len = 12!
    packExtentEntry 0 100 (0x8000 ||| 12) 0x2000 =
      (((1 : UInt64) <<< 63) ||| ((12 : UInt64) <<< 48) ||| ((100 : UInt64) <<< 32) ||| 0x2000) ∧
    -- Depth-1 index extent: ei_block=0, ei_leaf_lo=0x5678
    packExtentEntry 1 0 0x5678 0 =
      (((1 : UInt64) <<< 48) ||| ((0 : UInt64) <<< 32) ||| 0x5678) ∧
    -- Depth-2 root index extent: ei_block=300, ei_leaf_lo=0x9ABC
    packExtentEntry 2 300 0x9ABC 0 =
      (((1 : UInt64) <<< 48) ||| ((300 : UInt64) <<< 32) ||| 0x9ABC) := by decide

/-- Extent unpacking (logical byte offset for sparse holes, unwritten flag, depth-2 leaf detection)
    and firmware container magic classification. -/
theorem ext4_sparse_and_fw_magic_proofs :
    let eInit := packExtentEntry 0 569 46 0x101F00
    let eUnwr := packExtentEntry 0 520 (0x8000 ||| 16) 0x101E00
    extentUnpackLen eInit = 46 ∧
    extentUnpackLblock eInit = 569 ∧
    extentUnpackPblock eInit = 0x101F00 ∧
    extentIsUnwritten eInit = 0 ∧
    extentByteOffset eInit 0 = 0x239000 ∧
    extentByteOffset eInit 45 = 0x266000 ∧
    extentUnpackLen eUnwr = 16 ∧
    extentIsUnwritten eUnwr = 1 ∧
    extentBlockIsLeaf (((1 : UInt64) <<< 63) ||| 12) = 1 ∧
    extentBlockIsLeaf (((1 : UInt64) <<< 63) ||| ((1 : UInt64) <<< 32) ||| 4) = 0 ∧
    checkFwMagic 0xEA000018 0 0 0 = 1 ∧
    checkFwMagic 0xE59FF018 0 0 0 = 1 ∧
    checkFwMagic 0x464C457F 0 0 0 = 2 ∧
    checkFwMagic 0x30524448 0 0 0 = 3 ∧
    checkFwMagic 0x30585254 0 0 0 = 3 ∧
    checkFwMagic 0x184D2204 0 0 0 = 4 ∧
    checkFwMagic 0x00088B1F 0 0 0 = 4 ∧
    checkFwMagic 0x30425641 0 0 0 = 5 ∧
    checkFwMagic 0xBA62F2DB 0x11223344 0 0 = 0 := by decide

/-- `ext4_dir_entry_2` exact name matching (even with non-zero stale padding bytes!) & prefix scan. -/
theorem ext4_dir_entry_and_prefix_proofs :
    -- Exact matches with non-zero trailing stale bytes beyond name_len!
    matchDirTagWords dirTagFirmware      8  0x6d726966 0x65726177 0 0 0 = true ∧
    matchDirTagWords dirTagEtc           3  0xFF637465 0 0 0 0 = true ∧
    matchDirTagWords dirTagWifi          4  0x69666977 0 0 0 0 = true ∧
    matchDirTagWords dirTagFwBcmdhdBin   13 0x625f7766 0x68646d63 0x69622e64 0xABCDEF6e 0 = true ∧
    matchDirTagWords dirTagBcmdhdCal     10 0x646d6362 0x632e6468 0xDEAD6c61 0 0 = true ∧
    matchDirTagWords dirTagBcmdhdClmBlob 15 0x646d6362 0x635f6468 0x622e6d6c 0x99626f6c 0 = true ∧
    matchDirTagWords dirTagFwBcmdhd4390  18 0x625f7766 0x68646d63 0x33345f64 0x622e3039 0xCAFE6e69 = true ∧
    matchDirTagWords dirTagKomodo        6  0x6f6d6f6b 0x12346f64 0 0 0 = true ∧
    -- Rejects length mismatch ("etc2" != "etc") and wrong tag
    matchDirTagWords dirTagEtc           4  0x32637465 0 0 0 0 = false ∧
    matchDirTagWords dirTagWifi          4  0x6e616c77 0 0 0 0 = false ∧
    -- Prefix matching ("fw_b" = 0x625f7766) & wildcard (pfx4 = 0)
    matchDirPrefixWord 0x625f7766 18 0x625f7766 = true ∧
    matchDirPrefixWord 0x625f7766 3  0x625f7766 = false ∧
    matchDirPrefixWord 0          1  0x0000002e = true := by decide

/-- Track LP-1 proofs: camera directory tags `15..24`, `silo_ext4_dir_entry_at` bit-packing,
    and byte-aligned `silo_ext4_find_bytes4` sliding 64-bit window matching. -/
theorem ext4_camera_tags_dir_at_and_find_bytes4_proofs :
    -- Camera directory tags 15..24 (with non-zero stale padding bytes beyond name_len!)
    matchDirTagWords dirTagCamera  6 0x656d6163 0xBEEF6172 0 0 0 = true ∧
    matchDirTagWords dirTagLib64   5 0x3662696c 0xDEADBE34 0 0 0 = true ∧
    matchDirTagWords dirTagBin     3 0xCC6e6962 0 0 0 0 = true ∧
    matchDirTagWords dirTagSensors 7 0x736e6573 0xFF73726f 0 0 0 = true ∧
    matchDirTagWords dirTagTuning  6 0x696e7574 0xAAAA676e 0 0 0 = true ∧
    matchDirTagWords dirTagBoitata 7 0x74696f62 0xBB617461 0 0 0 = true ∧
    matchDirTagWords dirTagTaotie  6 0x746f6174 0xCCCC6569 0 0 0 = true ∧
    matchDirTagWords dirTagGnk     3 0xDD6b6e67 0 0 0 0 = true ∧
    matchDirTagWords dirTagImx858  6 0x38786d69 0xEEEE3835 0 0 0 = true ∧
    matchDirTagWords dirTagHw      2 0xFFFF7768 0 0 0 0 = true ∧
    matchDirTagWords dirTagHw      3 0x00317768 0 0 0 0 = false ∧
    -- `packDirEntryAt`: fileType=2 (DIR), nameLen=6 ("camera"), nameByteOff=0x28, ino=420
    packDirEntryAt 2 6 0x28 420 =
      (((1 : UInt64) <<< 63) ||| ((2 : UInt64) <<< 56) ||| ((6 : UInt64) <<< 48) |||
       ((0x28 : UInt64) <<< 32) ||| 420) ∧
    -- `matchWindow4`: aligned (+0), unaligned (+1/+2/+3) across word boundary, and startOff skip
    matchWindow4 0x6F126028 0x00000000 0x6F126028 0x100 0x100 = (((1 : UInt64) <<< 63) ||| 0x100) ∧
    matchWindow4 0x126028AA 0x0000006F 0x6F126028 0x100 0x100 = (((1 : UInt64) <<< 63) ||| 0x101) ∧
    matchWindow4 0x6028AAAA 0x00006F12 0x6F126028 0x100 0x100 = (((1 : UInt64) <<< 63) ||| 0x102) ∧
    matchWindow4 0x28AAAAAA 0x006F1260 0x6F126028 0x100 0x100 = (((1 : UInt64) <<< 63) ||| 0x103) ∧
    matchWindow4 0x6F126028 0x00000000 0x6F126028 0x100 0x101 = 0 ∧
    matchWindow4 0x034C0100 0x00000000 0x034C0100 4092  4092  = (((1 : UInt64) <<< 63) ||| 4092) ∧
    matchWindow4 0x00000000 0x034C0100 0x034C0100 4092  4093  = 0 := by decide

end SiloExt4
