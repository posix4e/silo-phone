/-! # SiloModemBoot — Pure-Lean 4 5G Modem `Exynos 5400` Stage-1 `BOOT` CRC-32 Verifier & Staging Prep

Bare-metal ARM64 EL2 read-only verifier and staging validator for Google Pixel 9 Pro XL
(`komodo`, Tensor G4 / `zumapro`) `Exynos 5400` (`144D:A5A5`) Stage-1 `BOOT` (`TOC[1] BOOT`
from `modem_a/images/.../modem.bin`: `boff = 0x410`, `size = 0x21C00` = `138,240 B`,
`crc = 0xa4e13c35`).

Capabilities:
  1. **Bit-exact IEEE 802.3 Reflected CRC-32 (`0xEDB88320`)**:
     - `silo_modem_boot_crc32_word(crcIn, wordLE, nBytes)` for 1..4 LE bytes (unrolled 8-bit step).
     - `silo_modem_boot_crc32_dma(crcIn, dmaOff, byteLen)` streaming over up to a 4 KiB UFS DMA block
       via `el2_dma_read32` (handles both 4-byte aligned offsets like `0x410` and arbitrary unaligned
       offsets / tail bytes while issuing strictly 4-byte-aligned DMA reads).
     - `silo_modem_boot_crc32_match(rawSeedFF, rawSeed0, expectedCrc)` distinguishing standard
       IEEE 802.3 (`~crc(~0)`) vs uninverted / seed-0 (`crc(~0)`, `crc(0)`, `~crc(0)`) conventions.
  2. **Exynos 5400 Stage-1 `BOOT` (`<= 256 KiB`) `S2MPU_HSI1` Containment & Descriptor Prep**:
     - `silo_modem_boot_stage1_check(bootSize, stage1Phys, cageBase, cageSize)` mathematically
       verifying `BOOT` fits inside `[cageBase, cageBase + cageSize) ⊆ [0x84200000, 0x84400000)`
       (`S2MPU_HSI1` 2 MiB cage, disjoint from EL2, Wi-Fi `0x84000000`, Camera `0x84600000`, OLED).
     - `silo_modem_boot_stage1_desc(bootSize, stage1Phys, bootCmd)` building a validated Stage-1
       `CMD_INIT_START` / `msi_reg_type` transfer descriptor disjoint from SBD SHMEM rings
       `[0x84200000, 0x84250000)`.
     - `silo_modem_boot_classify_boot_hdr(w0, w1, w2, w3)` inspecting the first 16 bytes of
       `TOC[1] BOOT` (ARM32/ARM64 vector, ELF, Samsung signed/DER, Exynos PBL, all-zero, erased).

Freestanding ARM64 EL2 invariants:
  - Strictly **100% READ-ONLY**: imports ONLY `el2_dma_read32` (0 new C externs, 0 `lean.h` changes).
  - Zero `Nat` / `Int` / `String` runtime symbols, zero heap allocations, zero uninitialized globals
    (all constants are `abbrev`-inlined; no `initialize_*` call required).
-/

namespace SiloModemBoot

/-! ## 1. Narrow Read-Only DMA Boundary (Bounds-Checked in `pixel_main.c`) -/

@[extern "el2_dma_read32"]
opaque dmaRead32 (offset : UInt64) : BaseIO UInt32

/-! ## 2. Verified Constants (All `abbrev` — Zero Uninitialized Globals) -/

-- IEEE 802.3 reflected CRC-32 polynomial (bit-reversed 0x04C11DB7)
abbrev crc32PolyReflected : UInt64 := 0xEDB88320
abbrev crc32Mask32        : UInt64 := 0xFFFFFFFF

-- CRC-32 convention match codes returned by `silo_modem_boot_crc32_match`
abbrev crcMatchNone       : UInt64 := 0
abbrev crcMatchIeee8023   : UInt64 := 1 -- standard IEEE 802.3: ~crc(0xFFFFFFFF, data)
abbrev crcMatchRawSeedFF  : UInt64 := 2 -- uninverted crc(0xFFFFFFFF, data)
abbrev crcMatchRawSeed0   : UInt64 := 3 -- Linux crc32_le(0, data)
abbrev crcMatchInvSeed0   : UInt64 := 4 -- ~crc(0, data)

-- Max single-call UFS DMA block span
abbrev ufsBlockBytes      : UInt64 := 4096

-- Exynos 5400 2 MiB `S2MPU_HSI1` Modem DMA Cage bounds (`[0x84200000, 0x84400000)`)
-- Disjoint from EL2 (< 0x84000000), Wi-Fi S2MPU_HSI2 ([0x84000000, 0x84200000)),
-- Camera ISPFE (0x84600000..), and OLED framebuffer (>= 0x90000000).
abbrev modemCageMinBase   : UInt64 := 0x84200000
abbrev modemCageMaxSize   : UInt64 := 0x00200000
abbrev modemCageMaxEnd    : UInt64 := 0x84400000

-- SBD SHMEM control/ring reservation inside `MODEM_DMA_BASE` (`[0x84200000, 0x84250000)`)
-- Stage-1 `BOOT` staging defaults to `0x84280000` (`regionId = 8`, 512 KiB `STAGE1_IMG_BUF`).
abbrev modemSbdRingEnd    : UInt64 := 0x84250000
abbrev stage1MinSize      : UInt64 := 4
abbrev stage1MaxSize      : UInt64 := 0x00040000 -- 256 KiB (`TOC[1] BOOT` = 0x21C00 = 138,240 B)
abbrev pageAlignMask      : UInt64 := 0x00000FFF

-- Exynos 5400 `link_device_memory.h` boot command codes
abbrev cmdInitStart       : UInt64 := 0x0001
abbrev cmdInitEnd         : UInt64 := 0x0002
abbrev cmdPhoneStart      : UInt64 := 0x0008
abbrev cmdPifInitDone     : UInt64 := 0x000D
abbrev cmdNormalPowerOff  : UInt64 := 0x000F

-- Exynos 5400 `SHMEM_IPC` (`0xEA400000`) legacy FMT/RAW queues, control msgs & `STD_UDL` constants
abbrev shmIpcMagic        : UInt64 := 0x000000AA
abbrev shmFmtHtOff        : UInt64 := 0x0008
abbrev shmRawHtOff        : UInt64 := 0x0018
abbrev shmSrinfoPtrOff    : UInt64 := 0x0064
abbrev shmCapPtrOff       : UInt64 := 0x0070
abbrev shmCapOff          : UInt64 := 0x00A0
abbrev shmAp2cpMsgOff     : UInt64 := 0x0800
abbrev shmCp2apMsgOff     : UInt64 := 0x0804
abbrev shmAp2cpStatusOff  : UInt64 := 0x0808
abbrev shmCp2apStatusOff  : UInt64 := 0x080C
abbrev shmFmtTxqOff       : UInt64 := 0x001000
abbrev shmFmtTxqSize      : UInt64 := 0x001000
abbrev shmFmtRxqOff       : UInt64 := 0x002000
abbrev shmFmtRxqSize      : UInt64 := 0x001000
abbrev shmRawTxqOff       : UInt64 := 0x003000
abbrev shmRawTxqSize      : UInt64 := 0x1FD000
abbrev shmRawRxqOff       : UInt64 := 0x200000
abbrev shmRawRxqSize      : UInt64 := 0x200000
abbrev shmSrinfoOff       : UInt64 := 0x400000
abbrev ipcCmdInitStart    : UInt64 := 0x00C1
abbrev ipcCmdInitEnd      : UInt64 := 0x00C2
abbrev ipcCmdPhoneStart   : UInt64 := 0x00C8
abbrev ipcCmdPifInitDone  : UInt64 := 0x00CD
abbrev doorbellAp2cpMsg   : UInt64 := 0x00010000
abbrev stdUdlMss48k       : UInt64 := 0xC000
abbrev stdUdlMss32k       : UInt64 := 0x7D00
abbrev exynosBootSync     : UInt64 := 0xABCD
abbrev exynosBootCfgSingle: UInt64 := 0xC000
abbrev exynosBootChId     : UInt64 := 241 -- EXYNOS_CH_ID_BOOT
abbrev exynosHdrBytes     : UInt64 := 12

-- `TOC[1] BOOT` header classification codes returned by `silo_modem_boot_classify_boot_hdr`
abbrev bootHdrUnknown     : UInt64 := 0
abbrev bootHdrArm32Vec    : UInt64 := 1 -- ARM32 branch / LDR PC vector table (0xEAxxxxxx / 0xE59FFxxx)
abbrev bootHdrArm64Vec    : UInt64 := 2 -- AArch64 B #imm26 (0x14xxxxxx..0x17xxxxxx) or NOP (0xD503201F)
abbrev bootHdrElf         : UInt64 := 3 -- ELF magic (0x464C457F)
abbrev bootHdrSamSigned   : UInt64 := 4 -- Samsung signed / ASN.1 DER / SIGN / CERT / SECU / BL1_ / CPBL
abbrev bootHdrExynosPbl   : UInt64 := 5 -- Exynos 16-byte PBL / SBOOT header (size/version/sig-offset)
abbrev bootHdrAllZero     : UInt64 := 6 -- All-zero (unloaded DMA buffer)
abbrev bootHdrErasedFF    : UInt64 := 7 -- 0xFFFFFFFF erased flash / bus fault

/-! ## 3. Pure Spec Functions (Shared Between Runtime Exports & Kernel `decide` Proofs) -/

/-- Single reflected CRC-32 bit step (`0xEDB88320`). -/
@[inline]
def crc32BitPure (crc : UInt64) : UInt64 :=
  if (crc &&& 1) != 0 then
    (crc >>> 1) ^^^ crc32PolyReflected
  else
    crc >>> 1

/-- Unrolled 8-bit reflected IEEE 802.3 CRC-32 update for one byte (zero recursion, zero alloc). -/
@[inline]
def crc32BytePure (crc byte : UInt64) : UInt64 :=
  let c0 := (crc &&& crc32Mask32) ^^^ (byte &&& 0xFF)
  let c1 := crc32BitPure c0
  let c2 := crc32BitPure c1
  let c3 := crc32BitPure c2
  let c4 := crc32BitPure c3
  let c5 := crc32BitPure c4
  let c6 := crc32BitPure c5
  let c7 := crc32BitPure c6
  crc32BitPure c7

/-- Bit-exact IEEE 802.3 CRC-32 update for `nBytes` (`0..4`, clamped at `4`) little-endian bytes
    of `wordLE` (byte 0 = `[7:0]`, byte 1 = `[15:8]`, byte 2 = `[23:16]`, byte 3 = `[31:24]`).
    Operates on raw running CRC state `crcIn` (no implicit pre/post XOR):
    - Standard IEEE 802.3: start `0xFFFFFFFF`, stream chunks, finalize with `crc ^^^ 0xFFFFFFFF`.
    - Seed-0 `crc32_le(0)`: start `0x00000000`, stream chunks, no final XOR. -/
def crc32WordPure (crcIn wordLE nBytes : UInt64) : UInt64 :=
  let c0 := crcIn &&& crc32Mask32
  if nBytes == 0 then c0
  else
    let c1 := crc32BytePure c0 (wordLE &&& 0xFF)
    if nBytes == 1 then c1
    else
      let c2 := crc32BytePure c1 ((wordLE >>> 8) &&& 0xFF)
      if nBytes == 2 then c2
      else
        let c3 := crc32BytePure c2 ((wordLE >>> 16) &&& 0xFF)
        if nBytes == 3 then c3
        else crc32BytePure c3 ((wordLE >>> 24) &&& 0xFF)

/-- Compares raw running CRC-32 states (seeded with `0xFFFFFFFF` and `0x00000000`) against
    `expectedCrc` (e.g. `TOC[1].crc = 0xa4e13c35`) to identify which Samsung TOC CRC-32
    convention matches on live silicon:
    `1` = IEEE 802.3 (`~rawSeedFF`), `2` = `rawSeedFF`, `3` = `rawSeed0`, `4` = `~rawSeed0`, `0` = none. -/
def crc32MatchPure (rawSeedFF rawSeed0 expectedCrc : UInt64) : UInt64 :=
  let exp := expectedCrc &&& crc32Mask32
  let sFF := rawSeedFF &&& crc32Mask32
  let s0  := rawSeed0 &&& crc32Mask32
  if (sFF ^^^ crc32Mask32) == exp then crcMatchIeee8023
  else if sFF == exp then crcMatchRawSeedFF
  else if s0 == exp then crcMatchRawSeed0
  else if (s0 ^^^ crc32Mask32) == exp then crcMatchInvSeed0
  else crcMatchNone

/-- Validates that an Exynos 5400 Stage-1 `BOOT` image (`4 <= bootSize <= 256 KiB`) staged at
    `stage1Phys` fits strictly inside `[cageBase, cageBase + cageSize) ⊆ [0x84200000, 0x84400000)`
    (`S2MPU_HSI1` 2 MiB modem cage), with 4 KiB page alignment and zero 64-bit wraparound.
    Guarantees complete disjointness from EL2 (`< 0x84000000`), Wi-Fi (`[0x84000000, 0x84200000)`),
    Camera `ISPFE` (`0x84600000..`), and OLED framebuffer (`>= 0x90000000`).
    Returns `1` iff SAFE, `0` otherwise. -/
def stage1CheckPure (bootSize stage1Phys cageBase cageSize : UInt64) : UInt64 :=
  if bootSize < stage1MinSize || bootSize > stage1MaxSize then 0
  else if (stage1Phys &&& pageAlignMask) != 0 then 0
  else if (cageBase &&& pageAlignMask) != 0 then 0
  else if cageSize == 0 || cageSize > modemCageMaxSize then 0
  else
    let stage1End := stage1Phys + bootSize
    let cageEnd   := cageBase + cageSize
    if stage1End <= stage1Phys || cageEnd <= cageBase then 0
    else if cageBase < modemCageMinBase || cageEnd > modemCageMaxEnd then 0
    else if stage1Phys < cageBase || stage1End > cageEnd then 0
    else 1

@[inline]
def isValidBootCmd (bootCmd : UInt64) : Bool :=
  bootCmd == cmdInitStart ||
  bootCmd == cmdInitEnd ||
  bootCmd == cmdPhoneStart ||
  bootCmd == cmdPifInitDone ||
  bootCmd == cmdNormalPowerOff

/-- Builds a validated 64-bit Exynos 5400 Stage-1 transfer descriptor for `CMD_INIT_START` /
    `msi_reg_type` (`img_addr_lo/hi`, `img_size`, `boot_size`), additionally enforcing
    `stage1Phys >= 0x84250000` so the image never overwrites SBD SHMEM control/ring regions
    `[0x84200000, 0x84250000)`.
    Returns:
      `[63]`    = `1` (VALID)
      `[62:48]` = `bootCmd & 0x7FFF` (e.g. `0x0001` = `CMD_INIT_START`)
      `[47:32]` = `(stage1Phys - 0x84200000) >>> 12` (4 KiB page offset; `0x0080` for `0x84280000`)
      `[31:0]`  = `bootSize` (bytes, e.g. `0x00021C00`)
    or `0` if any safety or command check fails. -/
def stage1DescPure (bootSize stage1Phys bootCmd : UInt64) : UInt64 :=
  if !isValidBootCmd bootCmd then 0
  else if stage1Phys < modemSbdRingEnd then 0
  else if stage1CheckPure bootSize stage1Phys modemCageMinBase modemCageMaxSize == 0 then 0
  else
    let pageOff := (stage1Phys - modemCageMinBase) >>> 12
    ((1 : UInt64) <<< 63) |||
    ((bootCmd &&& 0x7FFF) <<< 48) |||
    ((pageOff &&& 0xFFFF) <<< 32) |||
    (bootSize &&& crc32Mask32)

/-- Classifies the first 16 bytes (`w0..w3`, little-endian) of Samsung `modem_a` `TOC[1] BOOT`:
    - `1` = ARM32 vector (`0xEAxxxxxx` branch / `0xE59FFxxx` `LDR PC, [PC, #imm]`)
    - `2` = AArch64 vector (`0x14xxxxxx..0x17xxxxxx` `B #imm26` / `0xD503201F` `NOP`)
    - `3` = ELF (`0x464C457F`)
    - `4` = Samsung Signed / ASN.1 DER / ASCII magic (`SIGN`, `CERT`, `SECU`, `SAMS`, `BL1_`, `CPBL`, `BOOT`, `PBL_`, `HTBS`, `0xCAFEBABE`, DER `0x8230`)
    - `5` = Exynos 16-byte PBL / SBOOT structured header (small header/version/offset + Stage-1 size)
    - `6` = All-zero (`0, 0, 0, 0`)
    - `7` = Erased flash / bus fault (`0xFFFFFFFF, 0xFFFFFFFF`)
    - `0` = Unknown (non-zero raw header; inspect `w0..w3` verbatim) -/
def classifyBootHdrPure (w0 w1 w2 w3 : UInt64) : UInt64 :=
  let a0 := w0 &&& crc32Mask32
  let a1 := w1 &&& crc32Mask32
  let a2 := w2 &&& crc32Mask32
  let a3 := w3 &&& crc32Mask32
  if a0 == 0 && a1 == 0 && a2 == 0 && a3 == 0 then
    bootHdrAllZero
  else if a0 == crc32Mask32 && a1 == crc32Mask32 then
    bootHdrErasedFF
  else if a0 == 0x464C457F then
    bootHdrElf
  else if (a0 &&& 0xFF000000) == 0xEA000000 || (a0 &&& 0xFFFFF000) == 0xE59FF000 then
    bootHdrArm32Vec
  else if (a0 &&& 0xFC000000) == 0x14000000 || a0 == 0xD503201F then
    bootHdrArm64Vec
  else if (a0 &&& 0x0000FFFF) == 0x00008230 || -- ASN.1 DER SEQUENCE (0x30 0x82)
          a0 == 0x4E474953 || -- "SIGN"
          a0 == 0x54524543 || -- "CERT"
          a0 == 0x55434553 || -- "SECU"
          a0 == 0x534D4153 || -- "SAMS"
          a0 == 0x5F314C42 || -- "BL1_"
          a0 == 0x4C425043 || -- "CPBL"
          a0 == 0x544F4F42 || -- "BOOT"
          a0 == 0x5F4C4250 || -- "PBL_"
          a0 == 0x53425448 || -- "HTBS" (Samsung Secure Boot Header)
          a0 == 0xCAFEBABE then
    bootHdrSamSigned
  else if (a0 == 0x00000010 || a0 == 0x00000200 || a0 == 0x00000400 ||
           a0 == 0x00000800 || a0 == 0x00001000) && (a1 != 0 || a2 != 0 || a3 != 0) then
    bootHdrExynosPbl
  else if a0 >= 1 && a0 <= 0x00001000 && a1 >= 0x00001000 && a1 <= stage1MaxSize then
    bootHdrExynosPbl
  else
    bootHdrUnknown

/-! ### 3b. Pure `STD_UDL` Protocol Codec & Legacy SHMEM Ring Arithmetic -/

/-- Exynos IPC 8-byte alignment tail padding (`exynos_calc_padding_size` in `exynos_ipc.h`). -/
@[inline]
def exynosPad8Pure (len : UInt64) : UInt64 :=
  let r := len &&& 7
  if r == 0 then 0 else 8 - r

@[inline]
private def udlStageNib (stageId : UInt64) : UInt64 :=
  (stageId <<< 4) &&& 0xFFF0

/-- `STD_UDL` Stage Start request (`0xA100 | (stage<<4)`, or `0xA400` for END stage `0xF`). -/
def stdUdlStartReqPure (stageId : UInt64) : UInt64 :=
  if (stageId &&& 0xFFFFFFFF) == 0xF then 0xA400
  else 0xA100 ||| udlStageNib stageId

/-- `STD_UDL` Stage Start expected CP reply (`0xC100 | (stage<<4)`, or `0xC400` for END stage `0xF`). -/
def stdUdlStartExpPure (stageId : UInt64) : UInt64 :=
  if (stageId &&& 0xFFFFFFFF) == 0xF then 0xC400
  else 0xC100 ||| udlStageNib stageId

/-- `STD_UDL` binary chunk header `dl_cmd` (`0xA10B | (stage<<4)`). -/
def stdUdlChunkCmdPure (stageId : UInt64) : UInt64 :=
  0xA10B ||| udlStageNib stageId

/-- `STD_UDL` binary chunk ACK expected from CP (`0xC10B | (stage<<4)`). -/
def stdUdlChunkExpPure (stageId : UInt64) : UInt64 :=
  0xC10B ||| udlStageNib stageId

/-- `STD_UDL` Send-CRC command (`0xA301 | (stage<<4)`). -/
def stdUdlCrcCmdPure (stageId : UInt64) : UInt64 :=
  0xA301 ||| udlStageNib stageId

/-- `STD_UDL` Send-CRC expected CP reply (`0xC300 | (stage<<4)`). -/
def stdUdlCrcExpPure (stageId : UInt64) : UInt64 :=
  0xC300 ||| udlStageNib stageId

/-- `STD_UDL` Stage Done request (`0xA00B | ((stage<<4)&0x5FF0)` if `isBoot != 0`, else `0xA10D | ((stage<<4)&0x5EF0)`). -/
def stdUdlDoneReqPure (stageId isBoot : UInt64) : UInt64 :=
  let s4 := (stageId <<< 4) &&& 0xFFFFFFFF
  if isBoot != 0 then 0xA00B ||| (s4 &&& 0x5FF0)
  else 0xA10D ||| (s4 &&& 0x5EF0)

/-- `STD_UDL` Stage Done expected CP reply (`0xC00B | ((stage<<4)&0x3FF0)` if `isBoot != 0`, else `0xC10D | ((stage<<4)&0x3EF0)`). -/
def stdUdlDoneExpPure (stageId isBoot : UInt64) : UInt64 :=
  let s4 := (stageId <<< 4) &&& 0xFFFFFFFF
  if isBoot != 0 then 0xC00B ||| (s4 &&& 0x3FF0)
  else 0xC10D ||| (s4 &&& 0x3EF0)

/-- Packed `(exp << 32) | req` for `opKind`: `0=START`, `1=CHUNK`, `2=CRC`, `3=DONE` (else `0`). -/
def stdUdlCmdPairPure (opKind stageId isBoot : UInt64) : UInt64 :=
  if opKind == 0 then
    ((stdUdlStartExpPure stageId &&& 0xFFFFFFFF) <<< 32) ||| (stdUdlStartReqPure stageId &&& 0xFFFFFFFF)
  else if opKind == 1 then
    ((stdUdlChunkExpPure stageId &&& 0xFFFFFFFF) <<< 32) ||| (stdUdlChunkCmdPure stageId &&& 0xFFFFFFFF)
  else if opKind == 2 then
    ((stdUdlCrcExpPure stageId &&& 0xFFFFFFFF) <<< 32) ||| (stdUdlCrcCmdPure stageId &&& 0xFFFFFFFF)
  else if opKind == 3 then
    ((stdUdlDoneExpPure stageId isBoot &&& 0xFFFFFFFF) <<< 32) ||| (stdUdlDoneReqPure stageId isBoot &&& 0xFFFFFFFF)
  else 0

/-- Circular buffer available TX write space (`circ_get_space`: leaves 1 sentinel byte). Returns `0` on invalid pointers. -/
def circSpacePure (qsize head tail : UInt64) : UInt64 :=
  if qsize == 0 || head >= qsize || tail >= qsize then 0
  else
    let used := if head >= tail then head - tail else (qsize - tail) + head
    if used + 1 >= qsize then 0 else qsize - used - 1

/-- Circular buffer readable RX byte count (`circ_get_usage`). Returns `0` on invalid pointers. -/
def circUsagePure (qsize head tail : UInt64) : UInt64 :=
  if qsize == 0 || head >= qsize || tail >= qsize then 0
  else if head >= tail then head - tail
  else (qsize - tail) + head

/-- Encodes legacy AP2CP/CP2AP interrupt command (`cmd2int(cmd) = MASK_INT_VALID | MASK_CMD_VALID | (cmd & 0x3F)`). -/
@[inline]
def ipcCmdToIntPure (cmd : UInt64) : UInt64 :=
  0xC0 ||| (cmd &&& 0x3F)

/-- Advance circular buffer pointer `ptr` by `delta` modulo `qsize` (`circ_new_ptr`). -/
def circAdvancePure (qsize ptr delta : UInt64) : UInt64 :=
  if qsize == 0 || ptr >= qsize || delta >= qsize then 0
  else
    let s := ptr + delta
    if s >= qsize then s - qsize else s

/-! ## 4. Runtime Exports (`el2_dma_read32` Only — 0 New C Externs, 0 Heap Allocs) -/

@[export silo_modem_boot_crc32_word]
def crc32WordExport (crcIn wordLE nBytes : UInt32) : UInt32 :=
  (crc32WordPure crcIn.toUInt64 wordLE.toUInt64 nBytes.toUInt64).toUInt32

private partial def crc32DmaLoop (crc curOff rem fuel : UInt64) : BaseIO UInt64 := do
  if rem == 0 || fuel == 0 then
    return crc
  let w ← dmaRead32 curOff
  if rem >= 4 then
    let c' := crc32WordPure crc w.toUInt64 4
    crc32DmaLoop c' (curOff + 4) (rem - 4) (fuel - 1)
  else
    return crc32WordPure crc w.toUInt64 rem

/-- Streams IEEE 802.3 CRC-32 (`0xEDB88320`) across `byteLen` bytes (clamped to `4096`)
    starting at `g_ufs_dma_buf[dmaOff ..]` via `el2_dma_read32`.
    Handles both 4-byte-aligned offsets (e.g. `0x1000`, `0x1410` for `TOC[1] BOOT` `boff=0x410`)
    and arbitrary unaligned byte offsets while always issuing 4-byte-aligned `el2_dma_read32` calls. -/
@[export silo_modem_boot_crc32_dma]
def crc32DmaExport (crcIn : UInt32) (dmaOff : UInt64) (byteLen : UInt32) : BaseIO UInt32 := do
  let lenRaw := byteLen.toUInt64
  let len := if lenRaw > ufsBlockBytes then ufsBlockBytes else lenRaw
  if len == 0 then
    return crcIn
  let leadSkip := dmaOff &&& 3
  let alignedOff := dmaOff - leadSkip
  if leadSkip == 0 then
    let res ← crc32DmaLoop crcIn.toUInt64 alignedOff len 1025
    return res.toUInt32
  else
    let firstAvail := 4 - leadSkip
    let take := if len < firstAvail then len else firstAvail
    let w0 ← dmaRead32 alignedOff
    let shifted := w0.toUInt64 >>> (leadSkip <<< 3)
    let c1 := crc32WordPure crcIn.toUInt64 shifted take
    let res ← crc32DmaLoop c1 (alignedOff + 4) (len - take) 1025
    return res.toUInt32

@[export silo_modem_boot_crc32_match]
def crc32MatchExport (rawSeedFF rawSeed0 expectedCrc : UInt32) : UInt32 :=
  (crc32MatchPure rawSeedFF.toUInt64 rawSeed0.toUInt64 expectedCrc.toUInt64).toUInt32

@[export silo_modem_boot_stage1_check]
def stage1CheckExport (bootSize : UInt32) (stage1Phys cageBase cageSize : UInt64) : UInt32 :=
  (stage1CheckPure bootSize.toUInt64 stage1Phys cageBase cageSize).toUInt32

@[export silo_modem_boot_stage1_desc]
def stage1DescExport (bootSize : UInt32) (stage1Phys : UInt64) (bootCmd : UInt32) : UInt64 :=
  stage1DescPure bootSize.toUInt64 stage1Phys bootCmd.toUInt64

@[export silo_modem_boot_classify_boot_hdr]
def classifyBootHdrExport (w0 w1 w2 w3 : UInt32) : UInt32 :=
  (classifyBootHdrPure w0.toUInt64 w1.toUInt64 w2.toUInt64 w3.toUInt64).toUInt32

@[export silo_modem_udl_pad8]
def udlPad8Export (len : UInt32) : UInt32 :=
  (exynosPad8Pure len.toUInt64).toUInt32

@[export silo_modem_udl_cmd_pair]
def udlCmdPairExport (opKind stageId isBoot : UInt32) : UInt64 :=
  stdUdlCmdPairPure opKind.toUInt64 stageId.toUInt64 isBoot.toUInt64

@[export silo_modem_udl_circ_space]
def udlCircSpaceExport (qsize head tail : UInt32) : UInt32 :=
  (circSpacePure qsize.toUInt64 head.toUInt64 tail.toUInt64).toUInt32

@[export silo_modem_udl_circ_usage]
def udlCircUsageExport (qsize head tail : UInt32) : UInt32 :=
  (circUsagePure qsize.toUInt64 head.toUInt64 tail.toUInt64).toUInt32

@[export silo_modem_udl_circ_advance]
def udlCircAdvanceExport (qsize ptr delta : UInt32) : UInt32 :=
  (circAdvancePure qsize.toUInt64 ptr.toUInt64 delta.toUInt64).toUInt32

/-! ## 5. Kernel-Checked `decide` Proof Bundles -/

set_option maxRecDepth 4096 in
/-- Canonical IEEE 802.3 CRC-32 (`0xEDB88320`) vector `"123456789" == 0xCBF43926`,
    chunk-split invariance (4+4+1 vs 2+3+4), zero-length identity, and convention matcher. -/
theorem modem_boot_crc32_ieee_canonical_proofs :
    -- Standard 4+4+1 word streaming of ASCII "123456789":
    -- "1234" LE = 0x34333231, "5678" LE = 0x38373635, "9" LE = 0x00000039
    ((crc32WordPure
       (crc32WordPure
         (crc32WordPure 0xFFFFFFFF 0x34333231 4)
         0x38373635 4)
       0x00000039 1) ^^^ 0xFFFFFFFF) = 0xCBF43926 ∧
    -- Arbitrary 2+3+4 split ("12", "345", "6789") produces identical 0xCBF43926
    ((crc32WordPure
       (crc32WordPure
         (crc32WordPure 0xFFFFFFFF 0x00003231 2)
         0x00353433 3)
       0x39383736 4) ^^^ 0xFFFFFFFF) = 0xCBF43926 ∧
    -- nBytes == 0 leaves state untouched; nBytes > 4 clamps safely to 4
    crc32WordPure 0x12345678 0xDEADBEEF 0 = 0x12345678 ∧
    crc32WordPure 0xFFFFFFFF 0x34333231 99 = crc32WordPure 0xFFFFFFFF 0x34333231 4 ∧
    -- Convention matcher distinguishes all 4 variants + mismatch
    crc32MatchPure (0xCBF43926 ^^^ 0xFFFFFFFF) 0x11223344 0xCBF43926 = crcMatchIeee8023 ∧
    crc32MatchPure 0xA4E13C35 0x11223344 0xA4E13C35 = crcMatchRawSeedFF ∧
    crc32MatchPure 0x11223344 0xA4E13C35 0xA4E13C35 = crcMatchRawSeed0 ∧
    crc32MatchPure 0x11223344 (0xA4E13C35 ^^^ 0xFFFFFFFF) 0xA4E13C35 = crcMatchInvSeed0 ∧
    crc32MatchPure 0x11223344 0x55667788 0xA4E13C35 = crcMatchNone := by decide

/-- Strict containment of Exynos 5400 Stage-1 `BOOT` (`0x21C00` B .. `0x40000` B) inside the
    2 MiB `S2MPU_HSI1` cage `[0x84200000, 0x84400000)` and rejection of EL2 / Wi-Fi / Camera / OLED / wrap. -/
theorem modem_boot_stage1_cage_containment_proofs :
    -- Real Pixel 9 Pro XL TOC[1] BOOT (0x21C00 = 138,240 B) at 0x84280000 passes
    stage1CheckPure 0x21C00 0x84280000 0x84200000 0x200000 = 1 ∧
    -- Exact 256 KiB max size right up to top edge 0x84400000 passes
    stage1CheckPure 0x40000 0x843C0000 0x84200000 0x200000 = 1 ∧
    -- Overflowing 0x84400000 by 1 page fails
    stage1CheckPure 0x40000 0x843C1000 0x84200000 0x200000 = 0 ∧
    -- Oversized (> 256 KiB) or tiny (< 4 B) fails
    stage1CheckPure 0x40004 0x84280000 0x84200000 0x200000 = 0 ∧
    stage1CheckPure 0       0x84280000 0x84200000 0x200000 = 0 ∧
    -- Unaligned stage1Phys (e.g. 0x410 offset) fails
    stage1CheckPure 0x21C00 0x84280410 0x84200000 0x200000 = 0 ∧
    -- Touching Wi-Fi cage (0x84000000), EL2 RAM (0x80000000), Camera (0x84600000), OLED (0x90000000), or 64-bit wrap fails
    stage1CheckPure 0x21C00 0x84000000 0x84000000 0x200000 = 0 ∧
    stage1CheckPure 0x21C00 0x80000000 0x80000000 0x200000 = 0 ∧
    stage1CheckPure 0x21C00 0x84600000 0x84600000 0x200000 = 0 ∧
    stage1CheckPure 0x21C00 0x90000000 0x90000000 0x200000 = 0 ∧
    stage1CheckPure 0x21C00 0xFFFFFFFFFFFFF000 0x84200000 0x200000 = 0 := by decide

/-- Stage-1 `CMD_INIT_START` descriptor packing & SBD SHMEM ring protection (`>= 0x84250000`). -/
theorem modem_boot_stage1_desc_proofs :
    stage1DescPure 0x21C00 0x84280000 cmdInitStart =
      (((1 : UInt64) <<< 63) ||| ((0x0001 : UInt64) <<< 48) ||| ((0x0080 : UInt64) <<< 32) ||| 0x00021C00) ∧
    -- Rejects staging into SBD CTRL/CMD/DESC/FMT0/BOOT rings [0x84200000, 0x84250000)
    stage1DescPure 0x21C00 0x84200000 cmdInitStart = 0 ∧
    stage1DescPure 0x21C00 0x84240000 cmdInitStart = 0 ∧
    -- Rejects invalid bootCmd
    stage1DescPure 0x21C00 0x84280000 0x9999 = 0 := by decide

/-- `TOC[1] BOOT` header classifier covers ARM32/ARM64 vectors, ELF, Samsung signed/DER, Exynos PBL, zero, and erased. -/
theorem modem_boot_hdr_classifier_proofs :
    classifyBootHdrPure 0xEA000018 0xE59FF018 0xE59FF018 0xE59FF018 = bootHdrArm32Vec ∧
    classifyBootHdrPure 0xE59FF014 0x00000000 0x00000000 0x00000000 = bootHdrArm32Vec ∧
    classifyBootHdrPure 0x14000040 0xD503201F 0x00000000 0x00000000 = bootHdrArm64Vec ∧
    classifyBootHdrPure 0x464C457F 0x00010102 0x00000000 0x00000000 = bootHdrElf ∧
    classifyBootHdrPure 0x04038230 0x01020304 0x05060708 0x090A0B0C = bootHdrSamSigned ∧
    classifyBootHdrPure 0x4E474953 0x00021C00 0x00000001 0x00000000 = bootHdrSamSigned ∧
    classifyBootHdrPure 0x53425448 0x00021C00 0x00000001 0x00000000 = bootHdrSamSigned ∧
    classifyBootHdrPure 0x00000010 0x00021C00 0x00000400 0x12345678 = bootHdrExynosPbl ∧
    classifyBootHdrPure 0x00000002 0x00021C00 0x00000000 0x00000000 = bootHdrExynosPbl ∧
    classifyBootHdrPure 0x00000000 0x00000000 0x00000000 0x00000000 = bootHdrAllZero ∧
    classifyBootHdrPure 0xFFFFFFFF 0xFFFFFFFF 0xFFFFFFFF 0xFFFFFFFF = bootHdrErasedFF ∧
    classifyBootHdrPure 0x12345678 0x9ABCDEF0 0x0FEDCBA9 0x87654321 = bootHdrUnknown := by decide

/-- Verifies exact `STD_UDL` stage commands (`0=BOOT`, `1=TOC`, `2=PSP`, `3=MAIN`, `0xF=END`),
    8-byte Exynos IPC padding, and circular ring buffer space/usage/wraparound for `RAW_TXQ`/`RAW_RXQ`. -/
theorem modem_boot_std_udl_protocol_verified :
    -- Stage 0 (BOOT, isBoot=1): DONE (plus START/CHUNK/DONE invariants)
    stdUdlCmdPairPure 3 0 1 = ((0xC00B : UInt64) <<< 32 ||| 0xA00B) ∧
    stdUdlCmdPairPure 0 0 0 = ((0xC100 : UInt64) <<< 32 ||| 0xA100) ∧
    stdUdlCmdPairPure 1 0 0 = ((0xC10B : UInt64) <<< 32 ||| 0xA10B) ∧
    stdUdlCmdPairPure 3 0 0 = ((0xC10D : UInt64) <<< 32 ||| 0xA10D) ∧
    -- Stage 1 (TOC on PCIe STD_UDL): START / CHUNK / DONE + (isBoot=1 variant)
    stdUdlCmdPairPure 0 1 0 = ((0xC110 : UInt64) <<< 32 ||| 0xA110) ∧
    stdUdlCmdPairPure 1 1 0 = ((0xC11B : UInt64) <<< 32 ||| 0xA11B) ∧
    stdUdlCmdPairPure 3 1 0 = ((0xC11D : UInt64) <<< 32 ||| 0xA11D) ∧
    stdUdlCmdPairPure 3 1 1 = ((0xC01B : UInt64) <<< 32 ||| 0xA01B) ∧
    -- Stage 2 (PSP): START / CHUNK / DONE
    stdUdlCmdPairPure 0 2 0 = ((0xC120 : UInt64) <<< 32 ||| 0xA120) ∧
    stdUdlCmdPairPure 1 2 0 = ((0xC12B : UInt64) <<< 32 ||| 0xA12B) ∧
    stdUdlCmdPairPure 3 2 0 = ((0xC12D : UInt64) <<< 32 ||| 0xA12D) ∧
    -- Stage 3 (MAIN): START / CHUNK / CRC / DONE
    stdUdlCmdPairPure 0 3 0 = ((0xC130 : UInt64) <<< 32 ||| 0xA130) ∧
    stdUdlCmdPairPure 1 3 0 = ((0xC13B : UInt64) <<< 32 ||| 0xA13B) ∧
    stdUdlCmdPairPure 2 3 0 = ((0xC330 : UInt64) <<< 32 ||| 0xA331) ∧
    stdUdlCmdPairPure 3 3 0 = ((0xC13D : UInt64) <<< 32 ||| 0xA13D) ∧
    -- Stage 0xF (END) & invalid opKind
    stdUdlCmdPairPure 0 0xF 0 = ((0xC400 : UInt64) <<< 32 ||| 0xA400) ∧
    stdUdlCmdPairPure 4 0   0 = 0 ∧
    -- Exynos 8-byte alignment padding
    exynosPad8Pure 16 = 0 ∧
    exynosPad8Pure 20 = 4 ∧
    exynosPad8Pure 0xC018 = 0 ∧
    exynosPad8Pure 0xC019 = 7 ∧
    -- Circular queue space / usage / wraparound for RAW_TXQ (0x1FD000) and RAW_RXQ (0x200000)
    circSpacePure shmRawTxqSize 0 0 = shmRawTxqSize - 1 ∧
    circSpacePure shmRawTxqSize 0x1FC000 0x1000 = 0x1FFF ∧
    circUsagePure shmRawRxqSize 0x10 0x1FFFF0 = 0x20 ∧
    circAdvancePure shmRawTxqSize 0x1FCFF0 0x20 = 0x10 ∧
    circAdvancePure shmRawRxqSize 0x1FFFF0 0x10 = 0 ∧
    circSpacePure shmRawTxqSize shmRawTxqSize 0 = 0 := by decide

/-- Verifies post-`0xA400` legacy `SHMEM_IPC` online handshake command encodings (`cmd2int`)
    and non-overlapping `FMT` / `RAW` / header / control-message / capability offsets (`zuma-cp-s5300-sit.dtsi`). -/
theorem modem_boot_online_handshake_verified :
    ipcCmdToIntPure cmdInitStart = ipcCmdInitStart ∧
    ipcCmdToIntPure cmdInitEnd = ipcCmdInitEnd ∧
    ipcCmdToIntPure cmdPhoneStart = ipcCmdPhoneStart ∧
    ipcCmdToIntPure cmdPifInitDone = ipcCmdPifInitDone ∧
    ipcCmdToIntPure 1 = 0x00C1 ∧
    ipcCmdToIntPure 2 = 0x00C2 ∧
    ipcCmdToIntPure 8 = 0x00C8 ∧
    ipcCmdToIntPure 13 = 0x00CD ∧
    shmFmtHtOff + 16 <= shmRawHtOff ∧
    shmRawHtOff + 16 <= shmSrinfoPtrOff ∧
    shmSrinfoPtrOff < shmCapPtrOff ∧
    shmCapPtrOff < shmCapOff ∧
    shmCapOff + 16 <= shmAp2cpMsgOff ∧
    shmAp2cpMsgOff < shmCp2apMsgOff ∧
    shmCp2apMsgOff < shmAp2cpStatusOff ∧
    shmAp2cpStatusOff < shmCp2apStatusOff ∧
    shmCp2apStatusOff + 4 <= shmFmtTxqOff ∧
    shmFmtTxqOff + shmFmtTxqSize <= shmFmtRxqOff ∧
    shmFmtRxqOff + shmFmtRxqSize <= shmRawTxqOff ∧
    shmRawTxqOff + shmRawTxqSize = shmRawRxqOff ∧
    shmRawRxqOff + shmRawRxqSize = shmSrinfoOff := by decide

end SiloModemBoot
