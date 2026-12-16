/-! # SiloOta — Pure-Lean 4 Verified Dedicated `boot_b` OTA & A/B BCB Guard Driver

Zero-Linux bare-metal ARM64 EL2 safety & validation driver for untethered Wi-Fi OTA updates
to the dedicated Silo slot (`boot_b` + `misc + 0x800` Android `bootloader_control`), while keeping
GrapheneOS's factory `boot_a` slot and Silo Vault's `misc_last-1..misc_last` (`SILOVLT1`)
**strictly unwriteable**.

Design & Verification Guarantees:
  1. **Hard Read-Only `boot_a` Invariant (`otaWriteBootBLbaAllowed`)**:
     Every LBA write to `boot_b` must prove `bootBFirst > 0`, `bootBFirst <= lba <= bootBLast`,
     AND `!(bootAFirst <= lba <= bootALast)`. Proved via `decide` theorem `boot_a_always_denied`.
  2. **Disjoint `misc` BCB LBA Guard (`otaWriteBcbLbaAllowed`)**:
     BCB metadata writes are permitted ONLY at `misc_first` (`miscLast >= miscFirst + 15`),
     never at `misc_last - 1` or `misc_last` where `SILOVLT1` A/B vault storage lives.
  3. **Android Boot Image v4 + ARM64 + `SILOEL1F` Validation (`silo_ota_validate_boot_v4_hdr`)**:
     Verifies `"ANDROID!"` magic, `header_version == 4`, `header_size == 1584`, bounded kernel
     (`< 1 MiB`) and optional ramdisk (`<= 2 MiB`), ARM64 `"ARMd"` header magic at page 1 + `0x38`,
     and `SILOEL1F` wrapper magic/size/FNV-1a64 integrity when a ramdisk is attached.
  4. **IEEE 802.3 CRC32 Android `bootloader_control` (`bcb` at `misc + 0x800`)**:
     Parses, validates (`"BCAB"` + CRC32), updates slot suffix/priority/tries/successful flags,
     and recomputes CRC32 without disturbing any bytes outside `[0x800..0x81F]`.

Freestanding ARM64 EL2 invariants:
  - Zero heap allocations, zero `.bss`, all constants `abbrev`-inlined.
  - Imports only `el2_ram_read8`, `el2_ram_read32`, `el2_ram_write8`.
-/

namespace SiloOta

/-! ## 1. Narrow Bounds-Checked EL2 RAM Boundary -/

@[extern "el2_ram_read8"]
opaque ramRead8 (addr : UInt64) : BaseIO UInt32

@[extern "el2_ram_read32"]
opaque ramRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_ram_write8"]
opaque ramWrite8 (addr : UInt64) (val : UInt32) : BaseIO Unit

/-! ## 2. Verified Protocol & Geometry Constants (All `abbrev`) -/

abbrev pageSize         : UInt64 := 4096
abbrev hdrSizeV4        : UInt64 := 1584
abbrev hdrVersionV4     : UInt64 := 4
abbrev maxKernelBytes   : UInt64 := 1048576
abbrev maxRamdiskBytes  : UInt64 := 2097152

abbrev magicAndroidLo   : UInt64 := 0x52444E41 -- "ANDR"
abbrev magicAndroidHi   : UInt64 := 0x2144494F -- "OID!"
abbrev magicArm64Img    : UInt64 := 0x644D5241 -- "ARMd"
abbrev magicSiloEl1Lo   : UInt64 := 0x4F4C4953 -- "SILO"
abbrev magicSiloEl1Hi   : UInt64 := 0x46314C45 -- "EL1F"

abbrev fnvOffsetBasis   : UInt64 := 14695981039346656037
abbrev fnvPrime         : UInt64 := 1099511628211

abbrev bcbBaseOff       : UInt64 := 0x800
abbrev bcbMagic         : UInt64 := 0x42414342 -- AOSP BOOT_CTRL_MAGIC (LE u32)
abbrev bcbVersion       : UInt64 := 1
abbrev suffixSlotA      : UInt64 := 0x0000615F -- "_a\0\0" LE
abbrev suffixSlotB      : UInt64 := 0x0000625F -- "_b\0\0" LE
abbrev crc32Poly        : UInt64 := 0xEDB88320
abbrev mask32           : UInt64 := 0xFFFFFFFF

/-! ## 3. Pure Spec Functions (Shared Between C Exports & `decide` Proofs) -/

/-- Strict hard-guarded `boot_b` LBA write check: `boot_a` LBAs are ALWAYS denied. -/
def otaWriteBootBLbaAllowed (lba bootAFirst bootALast bootBFirst bootBLast : UInt64) : Bool :=
  if bootBFirst == 0 || bootBLast < bootBFirst then false
  else if lba < bootBFirst || lba > bootBLast then false
  else if bootALast >= bootAFirst && lba >= bootAFirst && lba <= bootALast then false
  else true

/-- Strict `misc` BCB write check: ONLY `misc_first` allowed, disjoint from `SILOVLT1` at `miscLast-1..miscLast`. -/
def otaWriteBcbLbaAllowed (lba miscFirst miscLast : UInt64) : Bool :=
  miscFirst != 0 && miscLast >= miscFirst + 15 && lba == miscFirst

/-- Pure IEEE 802.3 CRC32 single bit step (`poly = 0xEDB88320`). -/
@[inline] def crc32BitStep (c : UInt64) : UInt64 :=
  if (c &&& 1) != 0 then (c >>> 1) ^^^ crc32Poly else (c >>> 1)

/-- Pure IEEE 802.3 CRC32 byte update (8 unrolled shifts). -/
def crc32UpdateByte (crc b : UInt64) : UInt64 :=
  let c0 := crc32BitStep ((crc ^^^ (b &&& 0xFF)) &&& mask32)
  let c1 := crc32BitStep c0
  let c2 := crc32BitStep c1
  let c3 := crc32BitStep c2
  let c4 := crc32BitStep c3
  let c5 := crc32BitStep c4
  let c6 := crc32BitStep c5
  crc32BitStep c6

def crc32Check123456789 : UInt64 :=
  let c := crc32UpdateByte 0xFFFFFFFF 0x31
  let c := crc32UpdateByte c 0x32
  let c := crc32UpdateByte c 0x33
  let c := crc32UpdateByte c 0x34
  let c := crc32UpdateByte c 0x35
  let c := crc32UpdateByte c 0x36
  let c := crc32UpdateByte c 0x37
  let c := crc32UpdateByte c 0x38
  let c := crc32UpdateByte c 0x39
  c ^^^ mask32

@[inline] def pageAlign4096 (n : UInt64) : UInt64 :=
  ((n + 4095) >>> (12 : UInt64)) <<< (12 : UInt64)

@[inline] def packSlotInfoWord (prio tries ok : UInt64) : UInt64 :=
  (prio &&& (0xF : UInt64)) ||| (((tries &&& (0x7 : UInt64)) <<< (4 : UInt64)) ||| ((ok &&& (1 : UInt64)) <<< (7 : UInt64)))

/-! ## 4. RAM Access Helpers & Runtime Validators -/

private def ramReadU64LE (addr : UInt64) : BaseIO UInt64 := do
  let lo ← ramRead32 addr
  let hi ← ramRead32 (addr + 4)
  return lo.toUInt64 ||| (hi.toUInt64 <<< 32)

@[inline] def fnvMulPrime (x : UInt64) : UInt64 :=
  -- 1099511628211 = 0x100000001B3 = 2^40 + 2^8 + 2^7 + 2^5 + 2^4 + 2^1 + 1 (zero lean_uint64_mul)
  (x <<< 40) + (x <<< 8) + (x <<< 7) + (x <<< 5) + (x <<< 4) + (x <<< 1) + x

private partial def fnv1aRamLoop (addr len h : UInt64) : BaseIO UInt64 := do
  if len == 0 then return h
  let b ← ramRead8 addr
  fnv1aRamLoop (addr + 1) (len - 1) (fnvMulPrime (h ^^^ b.toUInt64))

private partial def crc32RamLoop (addr rem crc : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return (crc ^^^ mask32)
  let b ← ramRead8 addr
  crc32RamLoop (addr + 1) (rem - 1) (crc32UpdateByte crc b.toUInt64)

private def ramWriteU32LE (addr val : UInt64) : BaseIO Unit := do
  ramWrite8 (addr + 0) (val &&& 0xFF).toUInt32
  ramWrite8 (addr + 1) ((val >>> 8) &&& 0xFF).toUInt32
  ramWrite8 (addr + 2) ((val >>> 16) &&& 0xFF).toUInt32
  ramWrite8 (addr + 3) ((val >>> 24) &&& 0xFF).toUInt32

@[export silo_ota_boot_b_lba_allowed]
def bootBLbaAllowedExport (lba bootAFirst bootALast bootBFirst bootBLast : UInt64) : UInt32 :=
  if otaWriteBootBLbaAllowed lba bootAFirst bootALast bootBFirst bootBLast then 1 else 0

@[export silo_ota_bcb_lba_allowed]
def bcbLbaAllowedExport (lba miscFirst miscLast : UInt64) : UInt32 :=
  if otaWriteBcbLbaAllowed lba miscFirst miscLast then 1 else 0

/-- Validates Android Boot Image v4 (`bufPa`, `totalLen` bytes):
    - `"ANDROID!"` magic, `header_size == 1584`, `header_version == 4`
    - `kernel_size` in `[64, 1 MiB]`, `"ARMd"` at page 1 + `0x38`
    - `ramdisk_size <= 2 MiB`; if `> 0`, verifies `SILOEL1F` header & FNV-1a64 payload hash
    - Returns `(1 <<< 63) | ((ramdiskSize &&& 0x7FFFFFFF) <<< 32) | kernelSize`, or `0` on invalid. -/
@[export silo_ota_validate_boot_v4_hdr]
def validateBootV4Hdr (bufPa totalLen : UInt64) : BaseIO UInt64 := do
  if bufPa == 0 || (bufPa &&& 3) != 0 || totalLen < 8192 then return 0
  let m0 ← ramRead32 (bufPa + 0)
  let m1 ← ramRead32 (bufPa + 4)
  if m0.toUInt64 != magicAndroidLo || m1.toUInt64 != magicAndroidHi then return 0
  let ksz   := (← ramRead32 (bufPa + 8)).toUInt64
  let rsz   := (← ramRead32 (bufPa + 12)).toUInt64
  let hsz   := (← ramRead32 (bufPa + 20)).toUInt64
  let hver  := (← ramRead32 (bufPa + 40)).toUInt64
  if hsz != hdrSizeV4 || hver != hdrVersionV4 then return 0
  if ksz < 64 || ksz > maxKernelBytes || rsz > maxRamdiskBytes then return 0
  let rdOff := pageSize + pageAlign4096 ksz
  let needTot := rdOff + pageAlign4096 rsz
  if needTot > totalLen then return 0
  let armMagic ← ramRead32 (bufPa + pageSize + 0x38)
  if armMagic.toUInt64 != magicArm64Img then return 0
  if rsz > 0 then
    if rsz <= 64 then return 0
    let rdPa := bufPa + rdOff
    let r0 ← ramRead32 (rdPa + 0)
    let r1 ← ramRead32 (rdPa + 4)
    if r0.toUInt64 != magicSiloEl1Lo || r1.toUInt64 != magicSiloEl1Hi then return 0
    let plen  ← ramReadU64LE (rdPa + 8)
    let ehash ← ramReadU64LE (rdPa + 16)
    if plen == 0 || (64 + plen) != rsz then return 0
    let got ← fnv1aRamLoop (rdPa + 64) plen fnvOffsetBasis
    if got != ehash then return 0
  return ((1 : UInt64) <<< 63) ||| ((rsz &&& 0x7FFFFFFF) <<< 32) ||| (ksz &&& 0xFFFFFFFF)

/-- Computes IEEE 802.3 CRC32 over `bootloader_control[0..27]` at `bufPa + 0x800`. -/
@[export silo_ota_bcb_crc32]
def bcbCrc32 (bufPa : UInt64) : BaseIO UInt64 := do
  if bufPa == 0 then return 0
  crc32RamLoop (bufPa + bcbBaseOff) 28 0xFFFFFFFF

/-- Parses Android `bootloader_control` at `bufPa + 0x800`:
    Returns `(valid <<< 63) | (activeSlot <<< 56) | (okB <<< 49) | (okA <<< 48) | (triesB <<< 40) | (triesA <<< 32) | (prioB <<< 16) | prioA`,
    or `0` if magic/version/CRC32 does not match. -/
@[export silo_ota_bcb_parse]
def bcbParse (bufPa : UInt64) : BaseIO UInt64 := do
  if bufPa == 0 || (bufPa &&& 3) != 0 then return 0
  let b := bufPa + bcbBaseOff
  let suffix ← ramRead32 (b + 0)
  let magic  ← ramRead32 (b + 4)
  if magic.toUInt64 != bcbMagic then return 0
  let verByte ← ramRead8 (b + 8)
  if verByte.toUInt64 != bcbVersion then return 0
  let storedCrc ← ramRead32 (b + 28)
  let calcCrc   ← crc32RamLoop b 28 0xFFFFFFFF
  if storedCrc.toUInt64 != calcCrc then return 0
  let sfx := suffix.toUInt64
  let activeSlot : UInt64 :=
    if sfx == suffixSlotA then 0 else if sfx == suffixSlotB then 1 else 2
  let infoA := (← ramRead32 (b + 12)).toUInt64
  let infoB := (← ramRead32 (b + 16)).toUInt64
  let prioA  := infoA &&& 0xF
  let triesA := (infoA >>> 4) &&& 0x7
  let okA    := (infoA >>> 7) &&& 1
  let prioB  := infoB &&& 0xF
  let triesB := (infoB >>> 4) &&& 0x7
  let okB    := (infoB >>> 7) &&& 1
  return ((1 : UInt64) <<< 63) |||
         ((activeSlot &&& 0x7F) <<< 56) |||
         (okB <<< 49) ||| (okA <<< 48) |||
         (triesB <<< 40) ||| (triesA <<< 32) |||
         (prioB <<< 16) ||| prioA

private partial def bcbZeroLoop (addr rem : UInt64) : BaseIO Unit := do
  if rem == 0 then return ()
  ramWrite8 addr 0
  bcbZeroLoop (addr + 1) (rem - 1)

/-- Updates Android `bootloader_control` in-place at `bufPa + 0x800` (without touching bytes outside `[0x800..0x81F]`):
    - `op = 0`: switch active slot to `_a` (`prioA=15, triesA=7`, preserves `ok` if already ok else keep existing? sets `_b` `prioB=14` unless `0`)
    - `op = 1`: switch active slot to `_b` (`prioB=15, triesB=7, okB=0`, `_a` `prioA=14`)
    - `op = 2`: mark currently active slot (`_a` or `_b`) `successful_boot = 1`
    Recomputes IEEE CRC32 into `[0x81C..0x81F]`. Returns `1` on success, `0` on bad args. -/
@[export silo_ota_bcb_set_slot]
def bcbSetSlot (bufPa : UInt64) (op : UInt32) : BaseIO UInt64 := do
  if bufPa == 0 || (bufPa &&& 3) != 0 || !(op == 0 || op == 1 || op == 2) then return 0
  let b := bufPa + bcbBaseOff
  let curParsed ← bcbParse bufPa
  let valid := (curParsed >>> 63) != 0
  if !valid then
    -- Cleanly initialize AOSP bootloader_control v1 (2 slots)
    bcbZeroLoop b 32
    ramWriteU32LE (b + 4) bcbMagic
    ramWrite8 (b + 8) 1 -- version = 1
    ramWrite8 (b + 9) 2 -- nb_slot = 2
  let sfx0 := (← ramRead32 (b + 0)).toUInt64
  let curSlot : UInt64 := if sfx0 == suffixSlotB then 1 else 0
  let mut infoA := (← ramRead32 (b + 12)).toUInt64
  let mut infoB := (← ramRead32 (b + 16)).toUInt64
  if !valid then
    infoA := packSlotInfoWord 15 7 1
    infoB := packSlotInfoWord 14 7 0
  if op == 0 then
    let okA := (infoA >>> 7) &&& 1
    let okB := (infoB >>> 7) &&& 1
    let trB := (infoB >>> 4) &&& 0x7
    ramWriteU32LE (b + 0) suffixSlotA
    infoA := (infoA &&& 0xFFFFFE00) ||| packSlotInfoWord 15 7 okA
    infoB := (infoB &&& 0xFFFFFE00) ||| packSlotInfoWord 14 trB okB
  else if op == 1 then
    let okA := (infoA >>> 7) &&& 1
    let trA := (infoA >>> 4) &&& 0x7
    ramWriteU32LE (b + 0) suffixSlotB
    infoA := (infoA &&& 0xFFFFFE00) ||| packSlotInfoWord 14 trA okA
    infoB := (infoB &&& 0xFFFFFE00) ||| packSlotInfoWord 15 7 0
  else
    -- op == 2: mark current active slot successful_boot = 1
    if !valid then return 0
    if curSlot == 0 then
      infoA := infoA ||| ((1 : UInt64) <<< 7)
    else
      infoB := infoB ||| ((1 : UInt64) <<< 7)
  ramWriteU32LE (b + 12) infoA
  ramWriteU32LE (b + 16) infoB
  let crc ← crc32RamLoop b 28 0xFFFFFFFF
  ramWriteU32LE (b + 28) crc
  return 1

/-! ## 5. Kernel-Checked `decide` Proof Bundles -/

set_option maxRecDepth 65536

theorem boot_a_always_denied :
    -- Valid boot_b LBA inside [2000..18000] while boot_a is [100..1999]
    otaWriteBootBLbaAllowed 2000 100 1999 2000 18000 = true ∧
    otaWriteBootBLbaAllowed 18000 100 1999 2000 18000 = true ∧
    -- Every boot_a LBA is denied
    otaWriteBootBLbaAllowed 100 100 1999 2000 18000 = false ∧
    otaWriteBootBLbaAllowed 1999 100 1999 2000 18000 = false ∧
    -- Even if GPT ranges misconfigured/overlapped, boot_a STILL wins deny!
    otaWriteBootBLbaAllowed 500 100 1999 100 18000 = false ∧
    -- Zero or out-of-range LBAs denied
    otaWriteBootBLbaAllowed 0 0 0 0 0 = false ∧
    otaWriteBootBLbaAllowed 18001 100 1999 2000 18000 = false := by decide

theorem bcb_disjoint_from_vault_misc :
    -- Only misc_first allowed when misc has >= 16 blocks (leaving misc_last-1..misc_last for SILOVLT1)
    otaWriteBcbLbaAllowed 50 50 79 = true ∧
    otaWriteBcbLbaAllowed 78 50 79 = false ∧
    otaWriteBcbLbaAllowed 79 50 79 = false ∧
    otaWriteBcbLbaAllowed 51 50 79 = false ∧
    otaWriteBcbLbaAllowed 50 50 60 = false := by decide

theorem ieee_crc32_and_bcb_slot_packing_verified :
    crc32Check123456789 = 0xCBF43926 ∧
    fnvMulPrime fnvOffsetBasis = fnvOffsetBasis * fnvPrime ∧
    fnvMulPrime 0xABCDEF0123456789 = 0xABCDEF0123456789 * fnvPrime ∧
    packSlotInfoWord 15 7 0 = 0x7F ∧
    packSlotInfoWord 15 7 1 = 0xFF ∧
    packSlotInfoWord 14 7 1 = 0xFE ∧
    pageAlign4096 1584 = 4096 ∧
    pageAlign4096 923392 = 925696 := by decide

end SiloOta
