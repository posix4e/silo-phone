/-! # SiloS2mpu — Pure Lean 4 Tensor G4 (`komodo` / `zumapro`) S2MPU v9 DMA Firewall Driver

Targets Samsung/Google S2MPU v9 (`compatible = "google,s2mpu-v9"`, `S2MPU_VERSION_9 = 0x90000000`)
on Google Pixel 9 Pro XL (`komodo` / `zumapro`).

Verified verbatim against AOSP `kernel/google-modules/soc/gs` (`android-gs-caimito-6.1-android16`
and `android-16.0.0_r0.9`):
  - `drivers/soc/google/pkvm-s2mpu/pkvm-s2mpu-v9/Kbuild` (`-DS2MPU_V9`)
  - `drivers/soc/google/pkvm-s2mpu/common/kvm_s2mpu.h`
  - `drivers/soc/google/pkvm-s2mpu/common/hyp/s2mpu.c`
  - `drivers/soc/google/pkvm-s2mpu/common/hyp/io-mpt-s2mpu.c`
  - `drivers/soc/google/pkvm-s2mpu/pkvm-s2mpu-v9/pkvm-s2mpu-faults-v9.c`
  - `kernel/devices/google/zuma/dts/zuma-s2mpu.dtsi`

Design invariants:
  - Zero Linux, zero `Nat` / `Int` / heap allocations in compiled C (`UInt32` / `UInt64` only).
  - Narrow manifest-checked MMIO boundary (`el2_hw_read32` / `el2_hw_write32`), matching `SiloEl2.lean`.
  - Directly accessible from Non-Secure EL2 (`REG_NS_*`, 64 KiB window per S2MPU; zero EL3 SMCs needed).
  - Non-destructive probe (`silo_s2mpu_probe`) plus pure-Lean FMPT/SMPT v9 entry builders and
    kernel-checked `decide` + universal proofs that Silo's carved-out EL2 private RAM region
    (`arenaBase .. arenaBase + 16 MiB`) is strictly `MPT_PROT_NONE` (`NO_ACCESS`) for untrusted
    DMA masters!
-/

namespace SiloS2mpu

/-! ## 1. Narrow Hardware Boundary (manifest-checked in C, zero pointers in Lean) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

/-! ## 2. Verified Tensor G4 (`zumapro` / `komodo`) S2MPU v9 Base Addresses (64 KiB each) -/

/-- `s2mpu_s0_hsi0@11070000` (USB-C DWC3; powered ON by ABL at fastboot handoff). -/
def s2mpuHsi0Base  : UInt64 := 0x11070000

/-- `s2mpu_s0_hsi1@12090000` (PCIe 0 — Exynos 5400 5G modem; `always-on`). -/
def s2mpuHsi1Base  : UInt64 := 0x12090000

/-- `s2mpu_s0_hsi2@131f0000` (UFS + PCIe 1 Wi-Fi; `always-on`). -/
def s2mpuHsi2Base  : UInt64 := 0x131F0000

/-- `s2mpu_s0_dpuf0@19870000` (Display DPU F0; `pd_dpuf0`, powered ON by ABL for OLED splash). -/
def s2mpuDpuf0Base : UInt64 := 0x19870000

/-- `s2mpu_s0_ispfe@1c140000` (Camera ISP FE S0; `pd_ispfe`, typically OFF at boot!). -/
def s2mpuIspfeBase : UInt64 := 0x1C140000

/-- Each S2MPU v9 MMIO window is 64 KiB (`S2MPU_MMIO_SIZE = SZ_64K`). -/
def s2mpuMmioSize  : UInt64 := 0x00010000

/-! ## 3. Exact S2MPU v9 Non-Secure Register Offsets (`kvm_s2mpu.h`, `-DS2MPU_V9`) -/

def regCtrl0                 : UInt64 := 0x0000 -- REG_NS_CTRL0 (V9 flags; written 0 on init)
def regCtrl1                 : UInt64 := 0x0004 -- REG_NS_CTRL1 (legacy v1/v2; unused on v9)
def regCfgMptw               : UInt64 := 0x0010 -- REG_NS_V9_CFG_MPTW_ATTRIBUTE / REG_NS_CFG
def regIntEnPerVidSet        : UInt64 := 0x0020 -- REG_NS_INTERRUPT_ENABLE_PER_VID_SET
def regIntClear              : UInt64 := 0x002C -- REG_NS_INTERRUPT_CLEAR
def regV9ProtEnPerVidSet     : UInt64 := 0x0050 -- REG_NS_V9_CTRL_PROT_EN_PER_VID_SET (enable)
def regV9ProtEnPerVidClr     : UInt64 := 0x0054 -- REG_NS_V9_CTRL_PROT_EN_PER_VID_CLR (bypass)
def regVersion               : UInt64 := 0x0060 -- REG_NS_VERSION (0x9000xxxx on v9)
def regInfo                  : UInt64 := 0x0064 -- REG_NS_INFO ([15:0] NUM_SET)
def regStatus                : UInt64 := 0x0068 -- REG_NS_STATUS ([0] BUSY, [1] ON_INVALIDATING)
def regV9ErrRespPerVidSet    : UInt64 := 0x0070 -- REG_NS_V9_CTRL_ERR_RESP_T_PER_VID_SET (DECERR)
def regNumContext            : UInt64 := 0x0100 -- REG_NS_NUM_CONTEXT ([3:0] context count)
def regContextCfgValidVid    : UInt64 := 0x0104 -- REG_NS_CONTEXT_CFG_VALID_VID (must write before L1!)

def regAllInvalidation       : UInt64 := 0x1000 -- REG_NS_ALL_INVALIDATION (BIT(0))
def regRangeInvalidation     : UInt64 := 0x1020 -- REG_NS_RANGE_INVALIDATION (BIT(0))
def regRangeInvStartPpn      : UInt64 := 0x1024 -- REG_NS_RANGE_INVALIDATION_START_PPN (pa >> 12)
def regRangeInvEndPpn        : UInt64 := 0x1028 -- REG_NS_RANGE_INVALIDATION_END_PPN (pa >> 12)
def regV9InvBarrierCmd       : UInt64 := 0x102C -- REG_NS_V9_INVALIDATION_BARRIER_CMD
def regV9InvBarrierComp      : UInt64 := 0x1030 -- REG_NS_V9_INVALIDATION_BARRIER_COMP

def regFaultStatus           : UInt64 := 0x2000 -- REG_NS_FAULT_STATUS ([7:0] VID bitmap)

def regV9PmmuInfo            : UInt64 := 0x3100 -- REG_NS_V9_PMMU_INFO
def regV9SwalkerInfo         : UInt64 := 0x3104 -- REG_NS_V9_SWALKER_INFO
def regV9MptcInfo            : UInt64 := 0x3C00 -- REG_NS_V9_MPTC_INFO

/-- `REG_NS_FAULT_PA_LOW(vid)` (`0x2004 + vid * 0x20`, `vid ∈ 0..7`). -/
def regFaultPaLow (vid : UInt64) : UInt64 :=
  (0x2004 : UInt64) + ((vid &&& 0x7) <<< 5)

/-- `REG_NS_FAULT_PA_HIGH(vid)` (`0x2008 + vid * 0x20`, `vid ∈ 0..7`). -/
def regFaultPaHigh (vid : UInt64) : UInt64 :=
  (0x2008 : UInt64) + ((vid &&& 0x7) <<< 5)

/-- `REG_NS_FAULT_INFO(vid)` (`0x2010 + vid * 0x20`, `vid ∈ 0..7`). -/
def regFaultInfo (vid : UInt64) : UInt64 :=
  (0x2010 : UInt64) + ((vid &&& 0x7) <<< 5)

/-- `REG_NS_FAULT_INFO1(vid)` (`0x2014 + vid * 0x20`, AXI ID). -/
def regFaultInfo1 (vid : UInt64) : UInt64 :=
  (0x2014 : UInt64) + ((vid &&& 0x7) <<< 5)

/-- `REG_NS_FAULT_INFO2(vid)` (`0x2018 + vid * 0x20`, PMMU_ID + STREAM_ID). -/
def regFaultInfo2 (vid : UInt64) : UInt64 :=
  (0x2018 : UInt64) + ((vid &&& 0x7) <<< 5)

/-- `REG_NS_L1ENTRY_L2TABLE_ADDR(vid, gb)` (`0x4000 + vid * 0x200 + gb * 0x8`). -/
def regL1EntryL2Addr (vid gb : UInt64) : UInt64 :=
  (0x4000 : UInt64) + ((vid &&& 0x7) <<< 9) + ((gb &&& 0x3F) <<< 3)

/-- `REG_NS_L1ENTRY_ATTR(vid, gb)` (`0x4004 + vid * 0x200 + gb * 0x8`). -/
def regL1EntryAttr (vid gb : UInt64) : UInt64 :=
  (0x4004 : UInt64) + ((vid &&& 0x7) <<< 9) + ((gb &&& 0x3F) <<< 3)

/-! ## 4. Architectural Constants & Bitfield Masks (`kvm_s2mpu.h`) -/

def nrVids           : UInt64 := 8
def allVidsBitmap    : UInt32 := 0x000000FF -- GENMASK(7, 0)
def nrGigabytes      : UInt64 := 64         -- 64 GiB PA space (36-bit)
def roGbFirst        : UInt64 := 4          -- RO_GIGABYTES_FIRST (non-DRAM hole, reset NONE)
def roGbLast         : UInt64 := 33         -- RO_GIGABYTES_LAST

def versionV9        : UInt32 := 0x90000000 -- S2MPU_VERSION_9
def versionCheckMask : UInt32 := 0xFFFF0000 -- MAJOR | MINOR | REV (ignores RTL[7:0])
def statusBusyMask   : UInt32 := 0x00000003 -- STATUS_BUSY(0) | STATUS_ON_INVALIDATING(1)
def numContextMask   : UInt32 := 0x0000000F -- NUM_CONTEXT_MASK

/-- S2MPU MPT access permissions (`enum mpt_prot`). -/
def mptProtNone : UInt32 := 0 -- NO_ACCESS (DMA blocked!)
def mptProtR    : UInt32 := 1 -- Read-only
def mptProtW    : UInt32 := 2 -- Write-only
def mptProtRW   : UInt32 := 3 -- Read/Write

/-- S2MPU v9 SMPT granularity encodings (`L1ENTRY_ATTR_GRAN_*`). -/
def gran4K  : UInt32 := 0 -- 4 KiB pages (128 KiB SMPT per 1 GiB, 32768 u32 words)
def gran64K : UInt32 := 1 -- 64 KiB pages (8 KiB SMPT per 1 GiB, 2048 u32 words)
def gran2M  : UInt32 := 2 -- 2 MiB (SMPT nibble encoding only)

/-- Silo EL2 carved-out private RAM size: 16 MiB (blocks `0..7` × 2 MiB, matching `SiloEl2.lean`). -/
def siloPrivateSize : UInt64 := 0x01000000 -- 16 MiB
def gbSize          : UInt64 := 0x40000000 -- 1 GiB

/-! ## 5. Pure-Lean S2MPU v9 Entry Builders & DMA Firewall Policy -/

/-- True if `base` is one of the 5 verified Tensor G4 S2MPU v9 hardware blocks. -/
def isKnownS2mpuBase (base : UInt64) : Bool :=
  base == s2mpuHsi0Base ||
  base == s2mpuHsi1Base ||
  base == s2mpuHsi2Base ||
  base == s2mpuDpuf0Base ||
  base == s2mpuIspfeBase

/-- True if `off` is a 4-byte aligned register offset inside the 64 KiB S2MPU MMIO window. -/
def isValidS2mpuOffset (off : UInt64) : Bool :=
  (off &&& 3) == 0 && off < s2mpuMmioSize

/-- True if `version` reports S2MPU v9 (`(version & 0xFFFF0000) == 0x90000000`). -/
def isS2mpuV9 (ver : UInt32) : Bool :=
  (ver &&& versionCheckMask) == versionV9

/-- True if 1 GiB slot `gb` has writable FMPT registers (GBs `4..33` are hardware RO = NONE). -/
def isWritableGb (gb : UInt64) : Bool :=
  gb < nrGigabytes && (gb < roGbFirst || gb > roGbLast)

/-- Computes `REG_NS_CONTEXT_CFG_VALID_VID` matching `hyp/s2mpu.c:__context_cfg_valid_vid`.
    Allocates context slot `c` to `VID = c` with `VALID` bit (`bit 3`) set for all `c < numCtx`. -/
def buildContextCfg (numCtx : UInt32) : UInt32 :=
  let n : UInt64 := (numCtx &&& numContextMask).toUInt64
  let e0 : UInt32 := if 0 < n then 0x00000008 else 0
  let e1 : UInt32 := if 1 < n then 0x00000090 else 0
  let e2 : UInt32 := if 2 < n then 0x00000A00 else 0
  let e3 : UInt32 := if 3 < n then 0x0000B000 else 0
  let e4 : UInt32 := if 4 < n then 0x000C0000 else 0
  let e5 : UInt32 := if 5 < n then 0x00D00000 else 0
  let e6 : UInt32 := if 6 < n then 0x0E000000 else 0
  let e7 : UInt32 := if 7 < n then 0xF0000000 else 0
  e0 ||| e1 ||| e2 ||| e3 ||| e4 ||| e5 ||| e6 ||| e7

/-- Encodes `REG_NS_L1ENTRY_L2TABLE_ADDR`: `smptPa >> 4` (`L1ENTRY_L2TABLE_ADDR_SHIFT = 4`). -/
@[inline]
def buildL1L2TableAddr (smptPa : UInt64) : UInt32 :=
  (smptPa >>> 4).toUInt32

/-- Encodes 1 GiB flat `REG_NS_L1ENTRY_ATTR`: `prot << 1`, `L2TABLE_EN = 0`. -/
@[inline]
def buildL1Attr1G (prot : UInt32) : UInt32 :=
  ((prot.toUInt64 &&& 3) <<< 1).toUInt32

/-- Encodes L2 SMPT `REG_NS_L1ENTRY_ATTR` for S2MPU v9:
    `L1ENTRY_ATTR_GRAN_MASK = BIT(3)`, `L1ENTRY_ATTR_L2TABLE_EN = BIT(0)`.
    Yields `0x00000001` for 4 KiB SMPT and `0x00000009` for 64 KiB SMPT. -/
@[inline]
def buildL1AttrL2V9 (gran : UInt32) : UInt32 :=
  (((gran.toUInt64 &&& 1) <<< 3) ||| 1).toUInt32

/-- Encodes one 4-bit S2MPU v9 SMPT entry (nibble):
    bits `[3:2]` = `prot` (`MPT_ACCESS_SHIFT = 2`), bits `[1:0]` = `gran`. -/
@[inline]
def buildSmptNibbleV9 (prot gran : UInt32) : UInt32 :=
  (((prot.toUInt64 &&& 3) <<< 2) ||| (gran.toUInt64 &&& 3)).toUInt32

/-- Replicates one 4-bit S2MPU v9 SMPT nibble across all 8 entries in a 32-bit SMPT word.
    Matches `kvm_s2mpu.h` `mpt_prot_doubleword[]` for `-DS2MPU_V9`. -/
def smptUniformWordV9 (prot gran : UInt32) : UInt32 :=
  let nib  : UInt64 := (buildSmptNibbleV9 prot gran).toUInt64
  let byte : UInt64 := (nib <<< 4) ||| nib
  let hw   : UInt64 := (byte <<< 8) ||| byte
  ((hw <<< 16) ||| hw).toUInt32

/-- Extracts the 2-bit access permission (`0..3`) for element `elemIdx ∈ 0..7` from a v9 SMPT word. -/
def extractSmptProtV9 (word : UInt32) (elemIdx : UInt32) : UInt32 :=
  let sh : UInt64 := (elemIdx.toUInt64 &&& 7) <<< 2
  (((word.toUInt64 >>> sh) >>> 2) &&& 3).toUInt32

/-- Extracts the 2-bit granularity (`0..3`) for element `elemIdx ∈ 0..7` from a v9 SMPT word. -/
def extractSmptGranV9 (word : UInt32) (elemIdx : UInt32) : UInt32 :=
  let sh : UInt64 := (elemIdx.toUInt64 &&& 7) <<< 2
  ((word.toUInt64 >>> sh) &&& 3).toUInt32

/-- True iff physical address `pa` lies inside Silo's 16 MiB carved-out EL2 private RAM arena
    `[arenaBase, arenaBase + 16 MiB)`. -/
def isInSiloPrivateRam (arenaBase pa : UInt64) : Bool :=
  pa >= arenaBase && pa < arenaBase + siloPrivateSize

/-- Core Silo DMA firewall policy:
    ANY address inside `[arenaBase, arenaBase + 16 MiB)` MUST be `MPT_PROT_NONE` (`0 = NO_ACCESS`),
    regardless of `defaultProt`. Addresses outside receive `defaultProt &&& 3`. -/
def dmaPageProt (arenaBase pa : UInt64) (defaultProt : UInt32) : UInt32 :=
  if isInSiloPrivateRam arenaBase pa then mptProtNone else (defaultProt &&& 3)

/-- Page size in bytes for SMPT granularity (`0` = 4 KiB, `1` = 64 KiB). -/
def smptPageShift (gran : UInt32) : UInt64 :=
  if (gran &&& 1) == 0 then 12 else 16

/-- Number of `UInt32` words in one 1 GiB S2MPU v9 SMPT table:
    - 4 KiB gran: `32768` words (`128 KiB`, 1 word = 8 × 4 KiB = 32 KiB)
    - 64 KiB gran: `2048` words (`8 KiB`, 1 word = 8 × 64 KiB = 512 KiB). -/
def smptNumWordsV9 (gran : UInt32) : UInt64 :=
  if (gran &&& 1) == 0 then 32768 else 2048

/-- Builds the exact 32-bit S2MPU v9 SMPT word at index `wordIdx` inside 1 GiB slot `gb`,
    carving out `[arenaBase, arenaBase + 16 MiB)` as `MPT_PROT_NONE` (`NO_ACCESS`) and
    assigning `defaultProt` to all other pages in the 1 GiB slot.
    Zero heap allocations; packs all 8 consecutive 4-bit SMPT entries in branch-free shifts. -/
def buildSmptWordV9 (gb wordIdx : UInt64) (gran : UInt32) (arenaBase : UInt64)
    (defaultProt : UInt32) : UInt32 :=
  let g      := gran &&& 1
  let pShift := smptPageShift g
  let pSize  : UInt64 := (1 : UInt64) <<< pShift
  let w0     : UInt64 := ((gb &&& 0x3F) <<< 30) + (wordIdx <<< (pShift + 3))
  let w1     : UInt64 := w0 + pSize
  let w2     : UInt64 := w1 + pSize
  let w3     : UInt64 := w2 + pSize
  let w4     : UInt64 := w3 + pSize
  let w5     : UInt64 := w4 + pSize
  let w6     : UInt64 := w5 + pSize
  let w7     : UInt64 := w6 + pSize
  let n0 : UInt64 := (buildSmptNibbleV9 (dmaPageProt arenaBase w0 defaultProt) g).toUInt64
  let n1 : UInt64 := (buildSmptNibbleV9 (dmaPageProt arenaBase w1 defaultProt) g).toUInt64
  let n2 : UInt64 := (buildSmptNibbleV9 (dmaPageProt arenaBase w2 defaultProt) g).toUInt64
  let n3 : UInt64 := (buildSmptNibbleV9 (dmaPageProt arenaBase w3 defaultProt) g).toUInt64
  let n4 : UInt64 := (buildSmptNibbleV9 (dmaPageProt arenaBase w4 defaultProt) g).toUInt64
  let n5 : UInt64 := (buildSmptNibbleV9 (dmaPageProt arenaBase w5 defaultProt) g).toUInt64
  let n6 : UInt64 := (buildSmptNibbleV9 (dmaPageProt arenaBase w6 defaultProt) g).toUInt64
  let n7 : UInt64 := (buildSmptNibbleV9 (dmaPageProt arenaBase w7 defaultProt) g).toUInt64
  (n0 ||| (n1 <<< 4) ||| (n2 <<< 8) ||| (n3 <<< 12) |||
   (n4 <<< 16) ||| (n5 <<< 20) ||| (n6 <<< 24) ||| (n7 <<< 28)).toUInt32

/-- Builds the FMPT (L1) attribute register value for 1 GiB slot `gb`:
    - Hardware RO hole (`4..33`) or out-of-range GBs: `1G NO_ACCESS` (`0`).
    - The 1 GiB slot containing `arenaBase`: if `defaultProt == 0`, stays `1G NO_ACCESS`;
      otherwise enables L2 SMPT (`buildL1AttrL2V9 gran`) so `[arenaBase, arenaBase + 16 MiB)`
      is carved out as `NO_ACCESS`!
    - All other writable 1 GiB slots: `1G defaultProt`. -/
def buildFmptAttrForGb (gb arenaBase : UInt64) (gran defaultProt : UInt32) : UInt32 :=
  if !isWritableGb gb then
    buildL1Attr1G mptProtNone
  else if gb == (arenaBase >>> 30) then
    if (defaultProt &&& 3) == mptProtNone then
      buildL1Attr1G mptProtNone
    else
      buildL1AttrL2V9 gran
  else
    buildL1Attr1G defaultProt

/-- Pure model of S2MPU v9 hardware two-level (FMPT + SMPT) permission resolution for physical
    address `pa`. Returns the effective 2-bit `mpt_prot` (`0` = DMA blocked, `3` = RW). -/
def evalS2mpuProtV9 (arenaBase pa : UInt64) (gran defaultProt : UInt32) : UInt32 :=
  let gb := pa >>> 30
  if gb >= nrGigabytes then
    mptProtNone
  else
    let l1 := (buildFmptAttrForGb gb arenaBase gran defaultProt).toUInt64
    if (l1 &&& 1) == 0 then
      -- 1 GiB flat mapping: bits [2:1] hold protection
      ((l1 >>> 1) &&& 3).toUInt32
    else
      -- L2 SMPT walk: bit 3 holds granularity (0 = 4 KiB, 1 = 64 KiB)
      let l2Gran  := ((l1 >>> 3) &&& 1).toUInt32
      let pShift  := smptPageShift l2Gran
      let offInGb := pa &&& 0x3FFFFFFF
      let wordIdx := offInGb >>> (pShift + 3)
      let elemIdx := ((offInGb >>> pShift) &&& 7).toUInt32
      let word    := buildSmptWordV9 gb wordIdx l2Gran arenaBase defaultProt
      extractSmptProtV9 word elemIdx

/-! ## 6. Kernel-Checked Proofs (`decide` + Universal Isolation Theorems) -/

/-- Universal theorem: for ANY 64-bit `arenaBase` (with `arenaBase + 16 MiB` non-wrapping),
    ANY physical address `pa` inside Silo's 16 MiB carved-out EL2 private RAM, and ANY
    `defaultProt`, `dmaPageProt` returns `mptProtNone` (`NO_ACCESS`). -/
theorem silo_private_ram_always_no_access
    (arenaBase pa : UInt64) (defaultProt : UInt32)
    (hlo : arenaBase ≤ pa) (hhi : pa < arenaBase + siloPrivateSize) :
    dmaPageProt arenaBase pa defaultProt = mptProtNone := by
  have h1 : (pa >= arenaBase) = true := by
    simp [ge_iff_le, hlo]
  have h2 : (pa < arenaBase + siloPrivateSize) = true := by
    simp [hhi]
  simp [dmaPageProt, isInSiloPrivateRam, h1, h2]

/-- Verify all S2MPU v9 register offsets are 4-byte aligned and within the 64 KiB MMIO window. -/
theorem s2mpu_v9_offsets_valid :
    isValidS2mpuOffset regCtrl0 = true ∧
    isValidS2mpuOffset regCtrl1 = true ∧
    isValidS2mpuOffset regCfgMptw = true ∧
    isValidS2mpuOffset regIntEnPerVidSet = true ∧
    isValidS2mpuOffset regIntClear = true ∧
    isValidS2mpuOffset regV9ProtEnPerVidSet = true ∧
    isValidS2mpuOffset regV9ProtEnPerVidClr = true ∧
    isValidS2mpuOffset regVersion = true ∧
    isValidS2mpuOffset regInfo = true ∧
    isValidS2mpuOffset regStatus = true ∧
    isValidS2mpuOffset regV9ErrRespPerVidSet = true ∧
    isValidS2mpuOffset regNumContext = true ∧
    isValidS2mpuOffset regContextCfgValidVid = true ∧
    isValidS2mpuOffset regAllInvalidation = true ∧
    isValidS2mpuOffset regRangeInvalidation = true ∧
    isValidS2mpuOffset regRangeInvStartPpn = true ∧
    isValidS2mpuOffset regRangeInvEndPpn = true ∧
    isValidS2mpuOffset regV9InvBarrierCmd = true ∧
    isValidS2mpuOffset regV9InvBarrierComp = true ∧
    isValidS2mpuOffset regFaultStatus = true ∧
    isValidS2mpuOffset (regFaultPaLow 7) = true ∧
    isValidS2mpuOffset (regFaultInfo2 7) = true ∧
    isValidS2mpuOffset (regL1EntryL2Addr 0 0) = true ∧
    isValidS2mpuOffset (regL1EntryAttr 7 63) = true ∧
    regL1EntryAttr 7 63 = 0x4FFC := by
  decide

/-- Verify S2MPU v9 encodings match AOSP `kvm_s2mpu.h` (`-DS2MPU_V9`) bit-for-bit. -/
theorem s2mpu_v9_encodings_match_aosp :
    smptUniformWordV9 mptProtNone gran4K  = 0x00000000 ∧
    smptUniformWordV9 mptProtR    gran4K  = 0x44444444 ∧
    smptUniformWordV9 mptProtW    gran4K  = 0x88888888 ∧
    smptUniformWordV9 mptProtRW   gran4K  = 0xCCCCCCCC ∧
    smptUniformWordV9 mptProtNone gran64K = 0x11111111 ∧
    smptUniformWordV9 mptProtR    gran64K = 0x55555555 ∧
    smptUniformWordV9 mptProtW    gran64K = 0x99999999 ∧
    smptUniformWordV9 mptProtRW   gran64K = 0xDDDDDDDD ∧
    buildL1Attr1G mptProtNone = 0x00000000 ∧
    buildL1Attr1G mptProtRW   = 0x00000006 ∧
    buildL1AttrL2V9 gran4K    = 0x00000001 ∧
    buildL1AttrL2V9 gran64K   = 0x00000009 ∧
    buildContextCfg 8         = 0xFEDCBA98 ∧
    buildContextCfg 4         = 0x0000BA98 ∧
    isWritableGb 2 = true ∧
    isWritableGb 3 = true ∧
    isWritableGb 4 = false ∧
    isWritableGb 33 = false ∧
    isWritableGb 34 = true := by
  decide

/-- Zero-`Nat` exhaustive checker for 8 consecutive SMPT words (`w0 .. w0 + 7`). -/
private def checkSmptWords8 (gb w0 : UInt64) (g : UInt32) (arenaBase : UInt64)
    (expected : UInt32) : Bool :=
  (buildSmptWordV9 gb (w0 + 0) g arenaBase mptProtRW == expected) &&
  (buildSmptWordV9 gb (w0 + 1) g arenaBase mptProtRW == expected) &&
  (buildSmptWordV9 gb (w0 + 2) g arenaBase mptProtRW == expected) &&
  (buildSmptWordV9 gb (w0 + 3) g arenaBase mptProtRW == expected) &&
  (buildSmptWordV9 gb (w0 + 4) g arenaBase mptProtRW == expected) &&
  (buildSmptWordV9 gb (w0 + 5) g arenaBase mptProtRW == expected) &&
  (buildSmptWordV9 gb (w0 + 6) g arenaBase mptProtRW == expected) &&
  (buildSmptWordV9 gb (w0 + 7) g arenaBase mptProtRW == expected)

/-- Zero-`Nat` exhaustive checker for 32 consecutive SMPT words (16 MiB at 64 KiB gran). -/
private def checkSmptWords32 (gb w0 : UInt64) (g : UInt32) (arenaBase : UInt64)
    (expected : UInt32) : Bool :=
  checkSmptWords8 gb (w0 + 0)  g arenaBase expected &&
  checkSmptWords8 gb (w0 + 8)  g arenaBase expected &&
  checkSmptWords8 gb (w0 + 16) g arenaBase expected &&
  checkSmptWords8 gb (w0 + 24) g arenaBase expected

/-- Zero-`Nat` exhaustive checker for 128 consecutive SMPT words. -/
private def checkSmptWords128 (gb w0 : UInt64) (g : UInt32) (arenaBase : UInt64)
    (expected : UInt32) : Bool :=
  checkSmptWords32 gb (w0 + 0)  g arenaBase expected &&
  checkSmptWords32 gb (w0 + 32) g arenaBase expected &&
  checkSmptWords32 gb (w0 + 64) g arenaBase expected &&
  checkSmptWords32 gb (w0 + 96) g arenaBase expected

/-- Exhaustive zero-`Nat` verifier over ALL SMPT words covering `[arenaBase, arenaBase + 16 MiB)`
    for a given `gran` (`0` = 4K -> all 512 words / 4096 pages; `1` = 64K -> all 32 words / 256 pages).
    Returns `true` iff EVERY SINGLE SMPT word inside Silo's 16 MiB private RAM equals
    `smptUniformWordV9 mptProtNone gran` (every nibble = `NO_ACCESS`). -/
private def checkAllArenaSmptWordsBlocked (arenaBase : UInt64) (gran : UInt32) : Bool :=
  let g         := gran &&& 1
  let gb        := arenaBase >>> 30
  let pShift    := smptPageShift g
  let startWord := (arenaBase &&& 0x3FFFFFFF) >>> (pShift + 3)
  let expected  := smptUniformWordV9 mptProtNone g
  if g == 0 then
    checkSmptWords128 gb (startWord + 0)   g arenaBase expected &&
    checkSmptWords128 gb (startWord + 128) g arenaBase expected &&
    checkSmptWords128 gb (startWord + 256) g arenaBase expected &&
    checkSmptWords128 gb (startWord + 384) g arenaBase expected
  else
    checkSmptWords32 gb startWord g arenaBase expected

/-- Kernel-checked `decide` proof: ALL 32 SMPT words (all 256 × 64 KiB pages = full 16 MiB)
    of Silo's EL2 private RAM are strictly `NO_ACCESS` (`0x11111111`) across low DRAM (`0x80000000`,
    `0x90000000`, `0xC0000000`) and high DRAM (`0x880000000`, GB 34)! -/
theorem arena_all_64k_smpt_words_blocked :
    checkAllArenaSmptWordsBlocked 0x80000000 gran64K = true ∧
    checkAllArenaSmptWordsBlocked 0x90000000 gran64K = true ∧
    checkAllArenaSmptWordsBlocked 0xC0000000 gran64K = true ∧
    checkAllArenaSmptWordsBlocked 0x880000000 gran64K = true := by
  decide

/-- Kernel-checked `decide` proof: ALL 512 SMPT words (all 4096 × 4 KiB pages = full 16 MiB)
    of Silo's EL2 private RAM are strictly `NO_ACCESS` (`0x00000000`) at 4 KiB granularity! -/
theorem arena_all_4k_smpt_words_blocked :
    checkAllArenaSmptWordsBlocked 0x80000000 gran4K = true ∧
    checkAllArenaSmptWordsBlocked 0x90000000 gran4K = true := by
  decide

/-- End-to-end hardware two-level walk `decide` proof:
    Even when an untrusted DMA master (modem `hsi1`, Wi-Fi/UFS `hsi2`, USB `hsi0`, camera `ispfe`)
    is granted `MPT_PROT_RW` elsewhere, the S2MPU v9 FMPT+SMPT walk resolves to `MPT_PROT_NONE`
    (`0 = NO_ACCESS`) across Silo's entire 16 MiB private RAM (`arenaBase .. arenaBase + 16 MiB - 1`),
    while preserving `MPT_PROT_RW` (`3`) for the shared DeviceRegion (`+32 MiB`), Guest RAM (`+48 MiB`),
    and the OLED splash framebuffer (`0xFAC00000`, GB 3)! -/
theorem silo_arena_dma_blocked_end_to_end :
    -- 4 KiB SMPT walk on arenaBase = 0x88000000 (GB 2)
    evalS2mpuProtV9 0x88000000 0x88000000 gran4K  mptProtRW = mptProtNone ∧
    evalS2mpuProtV9 0x88000000 0x88001000 gran4K  mptProtRW = mptProtNone ∧
    evalS2mpuProtV9 0x88000000 0x887FFFF0 gran4K  mptProtRW = mptProtNone ∧
    evalS2mpuProtV9 0x88000000 0x88FFF000 gran4K  mptProtRW = mptProtNone ∧
    evalS2mpuProtV9 0x88000000 0x88FFFFFF gran4K  mptProtRW = mptProtNone ∧
    -- Adjacent pages immediately outside 16 MiB arena remain RW
    evalS2mpuProtV9 0x88000000 0x87FFF000 gran4K  mptProtRW = mptProtRW ∧
    evalS2mpuProtV9 0x88000000 0x89000000 gran4K  mptProtRW = mptProtRW ∧
    evalS2mpuProtV9 0x88000000 0x8A000000 gran4K  mptProtRW = mptProtRW ∧ -- block 16 shared
    evalS2mpuProtV9 0x88000000 0x8B000000 gran4K  mptProtRW = mptProtRW ∧ -- block 24 guest
    evalS2mpuProtV9 0x88000000 0xFAC00000 gran4K  mptProtRW = mptProtRW ∧ -- GB 3 OLED FB
    -- 64 KiB SMPT walk on arenaBase = 0x88000000 (GB 2)
    evalS2mpuProtV9 0x88000000 0x88000000 gran64K mptProtRW = mptProtNone ∧
    evalS2mpuProtV9 0x88000000 0x887FFFF0 gran64K mptProtRW = mptProtNone ∧
    evalS2mpuProtV9 0x88000000 0x88FFFFFF gran64K mptProtRW = mptProtNone ∧
    evalS2mpuProtV9 0x88000000 0x87FF0000 gran64K mptProtRW = mptProtRW ∧
    evalS2mpuProtV9 0x88000000 0x89000000 gran64K mptProtRW = mptProtRW ∧
    -- High DRAM (GB 34, 0x8_8000_0000) + RO hole (GB 4..33) always blocked
    evalS2mpuProtV9 0x880000000 0x880000000 gran64K mptProtRW = mptProtNone ∧
    evalS2mpuProtV9 0x880000000 0x880FFFFFF gran64K mptProtRW = mptProtNone ∧
    evalS2mpuProtV9 0x880000000 0x881000000 gran64K mptProtRW = mptProtRW ∧
    evalS2mpuProtV9 0x88000000  0x100000000 gran64K mptProtRW = mptProtNone := by
  decide

/-! ## 7. Exported Pure Builders (Callable from EL2 C Harness with Zero Heap Allocations) -/

/-- Exported pure SMPT v9 word builder for C static table initialization.
    Returns the 32-bit SMPT word in the low 32 bits of `UInt64`. -/
@[export silo_s2mpu_build_smpt_word]
def exportBuildSmptWord (gb wordIdx gran arenaBase defaultProt : UInt64) : UInt64 :=
  (buildSmptWordV9 gb wordIdx gran.toUInt32 arenaBase defaultProt.toUInt32).toUInt64

/-- Exported pure FMPT (L1) attribute builder for 1 GiB slot `gb`. -/
@[export silo_s2mpu_build_fmpt_attr]
def exportBuildFmptAttr (gb arenaBase gran defaultProt : UInt64) : UInt64 :=
  (buildFmptAttrForGb gb arenaBase gran.toUInt32 defaultProt.toUInt32).toUInt64

/-- Exported base address validation helper (`1` if known Tensor G4 S2MPU base, else `0`). -/
@[export silo_s2mpu_is_known_base]
def exportIsKnownBase (base : UInt64) : UInt64 :=
  if isKnownS2mpuBase base then 1 else 0

/-! ## 8. Non-Destructive Hardware Probes & Live S2MPU v9 Enforcement -/

/-- Non-destructive S2MPU v9 probe on MMIO base `base`.
    Reads ONLY `REG_NS_CTRL0` (`+0x00`), `REG_NS_VERSION` (`+0x60`), and `REG_NS_INFO` (`+0x64`).
    Returns packed `UInt64`:
      - `[63:32]` = `REG_NS_VERSION` (`0x9000xxxx` on Tensor G4 S2MPU v9)
      - `[31:16]` = `REG_NS_CTRL0 & 0xFFFF`
      - `[15:0]`  = `REG_NS_INFO & 0xFFFF` (`INFO_NUM_SET_MASK`)
    IMPORTANT: Only call on powered-ON S2MPUs (`hsi0`, `hsi1`, `hsi2`, `dpuf0`).
    Do NOT probe `ispfe@1c140000` while `pd_ispfe` (`0x15462484`) is powered off! -/
@[export silo_s2mpu_probe]
def probe (base : UInt64) : BaseIO UInt64 := do
  let ctrl0 ← hwRead32 (base + regCtrl0)
  let ver   ← hwRead32 (base + regVersion)
  let info  ← hwRead32 (base + regInfo)
  let lo : UInt64 := ((ctrl0 &&& 0xFFFF).toUInt64 <<< 16) ||| (info &&& 0xFFFF).toUInt64
  return (ver.toUInt64 <<< 32) ||| lo

/-- Non-destructive extended S2MPU v9 status probe on MMIO base `base`.
    Reads `REG_NS_STATUS` (`+0x68`), `REG_NS_FAULT_STATUS` (`+0x2000`),
    `REG_NS_NUM_CONTEXT` (`+0x100`), and `REG_NS_V9_CTRL_PROT_EN_PER_VID_SET` (`+0x50`).
    Returns packed `UInt64`:
      - `[63:32]` = `REG_NS_STATUS`
      - `[23:16]` = `REG_NS_FAULT_STATUS & 0xFF`
      - `[11:8]`  = `REG_NS_NUM_CONTEXT & 0xF`
      - `[7:0]`   = `REG_NS_V9_CTRL_PROT_EN_PER_VID_SET & 0xFF` (enabled VID bitmap). -/
@[export silo_s2mpu_probe_status]
def probeStatus (base : UInt64) : BaseIO UInt64 := do
  let st     ← hwRead32 (base + regStatus)
  let fstat  ← hwRead32 (base + regFaultStatus)
  let nctx   ← hwRead32 (base + regNumContext)
  let protEn ← hwRead32 (base + regV9ProtEnPerVidSet)
  let lo : UInt64 :=
    ((fstat &&& 0xFF).toUInt64 <<< 16) |||
    ((nctx &&& 0xF).toUInt64 <<< 8) |||
    (protEn &&& 0xFF).toUInt64
  return (st.toUInt64 <<< 32) ||| lo

/-- Polls `REG_NS_STATUS` (`+0x68`) until `STATUS_BUSY | STATUS_ON_INVALIDATING` clears. -/
private partial def pollIdle (base : UInt64) (fuel : UInt32) : BaseIO Bool := do
  if fuel == 0 then
    return false
  let st ← hwRead32 (base + regStatus)
  if (st &&& statusBusyMask) == 0 then
    return true
  else
    pollIdle base (fuel - 1)

/-- Performs S2MPU v9 full cache invalidation (`REG_NS_ALL_INVALIDATION`) and waits for idle. -/
private def invalidateAll (base : UInt64) : BaseIO Bool := do
  hwWrite32 (base + regAllInvalidation) 1
  pollIdle base 200000

/-- Writes S2MPU v9 control registers matching AOSP `hyp/s2mpu.c:__set_control_regs_v9`. -/
private def enableControlRegsV9 (base : UInt64) : BaseIO Unit := do
  hwWrite32 (base + regV9ErrRespPerVidSet) allVidsBitmap -- DECERR on fault
  hwWrite32 (base + regIntEnPerVidSet) allVidsBitmap     -- enable fault IRQs for VID 0..7
  hwWrite32 (base + regCtrl0) 0                          -- strict check mode
  hwWrite32 (base + regV9ProtEnPerVidSet) allVidsBitmap  -- enable Stage-2 checking for VID 0..7
  hwWrite32 (base + regCfgMptw) 0                        -- default MPTW bus attributes

/-- Writes `L1ENTRY_ATTR = 1G prot` across all writable GBs (`0..3`, `34..63`) for one `vid`. -/
private partial def writeAllGbsProtForVid (base vid gb : UInt64) (l1Attr : UInt32) : BaseIO Unit := do
  if gb >= nrGigabytes then
    return ()
  if isWritableGb gb then
    hwWrite32 (base + regL1EntryAttr vid gb) l1Attr
  let nextGb := if gb + 1 == roGbFirst then roGbLast + 1 else gb + 1
  writeAllGbsProtForVid base vid nextGb l1Attr

/-- Writes `L1ENTRY_ATTR = 1G prot` across all 8 VIDs and all writable GBs. -/
private partial def writeAllVidsProt (base vid : UInt64) (l1Attr : UInt32) : BaseIO Unit := do
  if vid >= nrVids then
    return ()
  writeAllGbsProtForVid base vid 0 l1Attr
  writeAllVidsProt base (vid + 1) l1Attr

/-- Writes FMPT L1 entries for one `vid` using `buildFmptAttrForGb` and `smptPa` for the
    1 GiB slot containing `arenaBase` (matching `io-mpt-s2mpu.c:init_with_mpt`). -/
private partial def writeAllGbsCarveoutForVid (base vid gb arenaBase smptPa : UInt64)
    (gran defaultProt : UInt32) : BaseIO Unit := do
  if gb >= nrGigabytes then
    return ()
  if isWritableGb gb then
    let attr := buildFmptAttrForGb gb arenaBase gran defaultProt
    if (attr &&& 1) != 0 then
      hwWrite32 (base + regL1EntryL2Addr vid gb) (buildL1L2TableAddr smptPa)
    hwWrite32 (base + regL1EntryAttr vid gb) attr
  let nextGb := if gb + 1 == roGbFirst then roGbLast + 1 else gb + 1
  writeAllGbsCarveoutForVid base vid nextGb arenaBase smptPa gran defaultProt

/-- Writes FMPT L1 carveout entries across all 8 VIDs. -/
private partial def writeAllVidsCarveout (base vid arenaBase smptPa : UInt64)
    (gran defaultProt : UInt32) : BaseIO Unit := do
  if vid >= nrVids then
    return ()
  writeAllGbsCarveoutForVid base vid 0 arenaBase smptPa gran defaultProt
  writeAllVidsCarveout base (vid + 1) arenaBase smptPa gran defaultProt

/-- Locks down an entire S2MPU v9 block to `MPT_PROT_NONE` (`NO_ACCESS`, DECERR on any DMA).
    Ideal for isolating unused untrusted DMA masters (e.g. Exynos 5400 5G modem on `hsi1`).
    Returns:
      - `0` on success
      - `1` if `REG_NS_VERSION` is not S2MPU v9 (`0x9000xxxx`)
      - `2` if `REG_NS_NUM_CONTEXT & 0xF == 0`
      - `3` if invalidation status poll timed out. -/
@[export silo_s2mpu_lockdown_deny_all]
def lockdownDenyAll (base : UInt64) : BaseIO UInt64 := do
  let ver ← hwRead32 (base + regVersion)
  if !isS2mpuV9 ver then
    return 1
  let nctx ← hwRead32 (base + regNumContext)
  let ctxCfg := buildContextCfg nctx
  if ctxCfg == 0 then
    return 2
  -- Must write CONTEXT_CFG_VALID_VID before L1ENTRY_* (hyp/s2mpu.c:156-160)
  hwWrite32 (base + regContextCfgValidVid) ctxCfg
  writeAllVidsProt base 0 (buildL1Attr1G mptProtNone)
  let ok ← invalidateAll base
  if !ok then
    return 3
  enableControlRegsV9 base
  return 0

/-- Arms an S2MPU v9 block with Silo's 16 MiB EL2 private RAM carveout:
    - `[arenaBase, arenaBase + 16 MiB)` is DMA-blocked (`MPT_PROT_NONE`) via L2 SMPT at `smptPa`.
    - All other writable GBs receive `defaultProt` (e.g. `3` = `MPT_PROT_RW`).
    Caller MUST first populate `smptPa` using `silo_s2mpu_build_smpt_word` and clean D-cache to PoC
    (`el2_dcache_clean_range`) before calling this function!
    `smptPa` MUST be aligned to `SMPT_SIZE` (`0x2000` for 64K gran, `0x20000` for 4K gran).
    Returns `0` on success, `1` non-v9, `2` zero contexts, `3` invalidation timeout,
    `4` misaligned `smptPa`. -/
@[export silo_s2mpu_apply_carveout]
def applyCarveout (base arenaBase smptPa gran defaultProt : UInt64) : BaseIO UInt64 := do
  let g := gran.toUInt32 &&& 1
  let alignMask : UInt64 := if g == 0 then 0x1FFFF else 0x1FFF
  if (smptPa &&& alignMask) != 0 then
    return 4
  let ver ← hwRead32 (base + regVersion)
  if !isS2mpuV9 ver then
    return 1
  let nctx ← hwRead32 (base + regNumContext)
  let ctxCfg := buildContextCfg nctx
  if ctxCfg == 0 then
    return 2
  hwWrite32 (base + regContextCfgValidVid) ctxCfg
  writeAllVidsCarveout base 0 arenaBase smptPa g defaultProt.toUInt32
  let ok ← invalidateAll base
  if !ok then
    return 3
  enableControlRegsV9 base
  return 0

/-- Reads latched DMA fault address for `vid` (`0..7`).
    Returns `(1 <<< 63) ||| faultPa` if `vid` has a pending fault in `REG_NS_FAULT_STATUS`,
    or `0` if no fault is pending for `vid`. -/
@[export silo_s2mpu_read_fault_pa]
def readFaultPa (base vid : UInt64) : BaseIO UInt64 := do
  let v := vid &&& 7
  let fstat ← hwRead32 (base + regFaultStatus)
  let bit : UInt64 := (1 : UInt64) <<< v
  if (fstat.toUInt64 &&& bit) == 0 then
    return 0
  let lo ← hwRead32 (base + regFaultPaLow v)
  let hi ← hwRead32 (base + regFaultPaHigh v)
  let pa : UInt64 := (hi.toUInt64 <<< 32) ||| lo.toUInt64
  return ((1 : UInt64) <<< 63) ||| (pa &&& 0x7FFFFFFFFFFFFFFF)

/-- Reads latched `FAULT_INFO` and `FAULT_INFO2` for `vid` (`0..7`).
    Returns `(FAULT_INFO2 <<< 32) ||| FAULT_INFO`. -/
@[export silo_s2mpu_read_fault_info]
def readFaultInfo (base vid : UInt64) : BaseIO UInt64 := do
  let v := vid &&& 7
  let info  ← hwRead32 (base + regFaultInfo v)
  let info2 ← hwRead32 (base + regFaultInfo2 v)
  return (info2.toUInt64 <<< 32) ||| info.toUInt64

/-- Clears latched fault interrupt bits specified by `vidMask` (`[7:0]`). -/
@[export silo_s2mpu_clear_fault]
def clearFault (base vidMask : UInt64) : BaseIO Unit :=
  hwWrite32 (base + regIntClear) (vidMask.toUInt32 &&& allVidsBitmap)

end SiloS2mpu
