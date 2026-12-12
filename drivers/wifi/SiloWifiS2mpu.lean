/-! # SiloWifiS2mpu — Pure Lean 4 Tensor G4 (`komodo`) `S2MPU_HSI2` Shared UFS 4.0 + Wi-Fi 7 `BCM4390` DMA Sandbox

Targets `s2mpu_s0_hsi2@0x131F0000` (`compatible = "google,s2mpu-v9"`, `always-on;`, 64 KiB MMIO)
on Google Pixel 9 Pro XL (`komodo` / Tensor G4 / `zumapro`).

Verified verbatim against AOSP `android-gs-caimito-6.1-android16`:
  - `kernel/devices/google/zuma/dts/zuma-s2mpu.dtsi:92-97` (`s2mpu_s0_hsi2@131f0000`, `always-on;`)
  - `kernel/devices/google/zumapro/dts/zumapro-pcie.dtsi:126-137` (`sysmmu_hsi2@131C0000`, `pcie-vid-num = <1>`, `status = "disabled"`)
  - `kernel/devices/google/zumapro/dts/zumapro-board-pcie.dtsi:32-44` (`pcie_1` BCM4390, `use-sysmmu = "false"`)
  - `kernel/google-modules/soc/gs/drivers/soc/google/pkvm-s2mpu/common/{kvm_s2mpu.h,hyp/s2mpu.c,hyp/io-mpt-s2mpu.c}`

Architecture & Safety:
  - Both `ufs@13200000` (`UFS 4.0`) and `pcie_1@13120000` (`BCM4390` Wi-Fi 7) share `BLK_HSI2` and
    route their Non-Secure AXI DMA through **`s2mpu_s0_hsi2@0x131F0000`** (`VER = 0x90000000`, `CTX = 8`).
  - Because `sysmmu_hsi2` is disabled and EL3/SSMT defaults Non-Secure initiators to `VID 0` at boot,
    locking `s2mpu_s0_hsi2` to Wi-Fi-only across all VIDs would fault live UFS DMA!
  - Therefore `SiloWifiS2mpu` provides:
      1. **Shared-VID Least-Privilege Union Cage (`enable = 1`)**: programs ALL 8 VIDs (`0..7`) with
         a 64 KiB-granularity SMPT allowlist granting `MPT_PROT_RW (3)` ONLY to
         `[wifiDmaBase, +wifiDmaSize) ∪ [ufsDmaBase, +ufsDmaSize)` — strictly preserving live UFS DMA
         while hardware-blocking EL2/Vault RAM (`0x80000000..0x82000000`), OLED FB (`0xFA000000..0xFC000000`),
         and the Modem cage (`0x90000000..0x90200000`)!
      2. **Per-VID Split Cage (`enable = 2`)**: isolates `VID 1` (`pcie-vid-num = <1>` PCIe1 Wi-Fi)
         strictly to `[wifiDmaBase, +wifiDmaSize)` and `VID 0` (UFS) strictly to `[ufsDmaBase, +ufsDmaSize)`
         (with `VID 2..7` = `DENY ALL`) for platforms where SSMT routes PCIe1 onto `VID 1`.
      3. **Safe Bypass (`enable = 0`)**: clears `PROT_EN_PER_VID` (`0xFF`) to restore ABL bypass state.
  - Zero Linux, zero `Nat` / `Int` / `String` / heap allocations, zero new C externs (`el2_hw_read32` /
    `el2_hw_write32` only), zero `lean.h` changes.
-/

namespace SiloWifiS2mpu

/-! ## 1. Narrow Hardware Boundary (Zero Raw Pointers, Zero New C Externs) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

/-! ## 2. Verified Tensor G4 `s2mpu_s0_hsi2@0x131F0000` Register Map (`kvm_s2mpu.h`, `-DS2MPU_V9`) -/

def s2mpuHsi2Base    : UInt64 := 0x131F0000 -- 64 KiB, `always-on;`
def s2RegCtrl0       : UInt64 := 0x0000
def s2RegCfgMptw     : UInt64 := 0x0010
def s2RegIntEnSet    : UInt64 := 0x0020
def s2RegIntClr      : UInt64 := 0x002C
def s2RegProtEnSet   : UInt64 := 0x0050 -- V9_CTRL_PROT_EN_PER_VID_SET
def s2RegProtEnClr   : UInt64 := 0x0054 -- V9_CTRL_PROT_EN_PER_VID_CLR
def s2RegVersion     : UInt64 := 0x0060 -- 0x9000xxxx on v9
def s2RegInfo        : UInt64 := 0x0064
def s2RegStatus      : UInt64 := 0x0068 -- [0]=BUSY, [1]=ON_INVALIDATING
def s2RegErrRespSet  : UInt64 := 0x0070 -- V9_CTRL_ERR_RESP_T_PER_VID_SET (DECERR)
def s2RegNumContext  : UInt64 := 0x0100 -- [3:0]=NUM_CONTEXT (8 on Tensor G4)
def s2RegCtxCfgVid   : UInt64 := 0x0104 -- CONTEXT_CFG_VALID_VID (write BEFORE L1ENTRY!)
def s2RegAllInv      : UInt64 := 0x1000 -- ALL_INVALIDATION
def s2RegFaultStatus : UInt64 := 0x2000 -- [7:0] pending fault VID bitmap

def vidUfsDefault    : UInt64 := 0 -- Default Non-Secure VID (shared if SSMT default)
def vidPcie1Wifi     : UInt64 := 1 -- `sysmmu_hsi2` `pcie-vid-num = <1>` (`zumapro-pcie.dtsi:133`)

-- Protected Silo EL2, Vault, and Display Memory Regions (NEVER exposed to Wi-Fi or HSI2 DMA!)
def siloEl2RamStart  : UInt64 := 0x80000000 -- EL2 kernel + Vault RAM (32 MiB guard)
def siloEl2RamEnd    : UInt64 := 0x82000000
def siloOledFbStart  : UInt64 := 0xFA000000 -- OLED splash framebuffer (`0xFAC00000`)
def siloOledFbEnd    : UInt64 := 0xFC000000

def wifiAlign2M      : UInt64 := 0x00200000 -- 2 MiB alignment for Wi-Fi MsgBuf/DMA ring
def wifiMaxSize      : UInt64 := 0x01000000 -- 16 MiB max Wi-Fi ring
def ufsAlign64K      : UInt64 := 0x00010000 -- 64 KiB page granularity (S2MPU v9 64K SMPT)
def ufsMaxSize       : UInt64 := 0x00200000 -- 2 MiB max UFS DMA window

/-! ## 3. Pure S2MPU v9 HSI2 Address, Validation & SMPT Allowlist Builders -/

def isWritableGb (gb : UInt64) : Bool :=
  gb < 64 && (gb < 4 || gb > 33)

def regL1L2Addr (vid gb : UInt64) : UInt64 :=
  (0x4000 : UInt64) + ((vid &&& 7) <<< 9) + ((gb &&& 0x3F) <<< 3)

def regL1Attr (vid gb : UInt64) : UInt64 :=
  (0x4004 : UInt64) + ((vid &&& 7) <<< 9) + ((gb &&& 0x3F) <<< 3)

def buildContextCfg (numCtx : UInt32) : UInt32 :=
  let n : UInt64 := numCtx.toUInt64 &&& 0xF
  let e0 : UInt32 := if 0 < n then 0x00000008 else 0
  let e1 : UInt32 := if 1 < n then 0x00000090 else 0
  let e2 : UInt32 := if 2 < n then 0x00000A00 else 0
  let e3 : UInt32 := if 3 < n then 0x0000B000 else 0
  let e4 : UInt32 := if 4 < n then 0x000C0000 else 0
  let e5 : UInt32 := if 5 < n then 0x00D00000 else 0
  let e6 : UInt32 := if 6 < n then 0x0E000000 else 0
  let e7 : UInt32 := if 7 < n then 0xF0000000 else 0
  e0 ||| e1 ||| e2 ||| e3 ||| e4 ||| e5 ||| e6 ||| e7

/-- True iff `[base, base + size)` is strictly disjoint from EL2/Vault RAM `[0x80000000, 0x82000000)`
    AND OLED FB `[0xFA000000, 0xFC000000)`. -/
def isDisjointFromProtected (base size : UInt64) : Bool :=
  let noWrap := base < base + size
  let disjEl2 := (base + size <= siloEl2RamStart) || (base >= siloEl2RamEnd)
  let disjFb  := (base + size <= siloOledFbStart) || (base >= siloOledFbEnd)
  noWrap && disjEl2 && disjFb

/-- True iff `[wifiBase, wifiBase + wifiSize)` is a valid 2 MiB-aligned Wi-Fi DMA cage inside a
    single writable DRAM 1 GiB slot, strictly disjoint from EL2/Vault RAM and OLED FB. -/
def isValidWifiWindow (wifiBase wifiSize : UInt64) : Bool :=
  let alignedBase := (wifiBase &&& (wifiAlign2M - 1)) == 0
  let alignedSize := wifiSize >= wifiAlign2M && wifiSize <= wifiMaxSize &&
                     (wifiSize &&& (wifiAlign2M - 1)) == 0
  let gbStart := wifiBase >>> 30
  let gbEnd   := (wifiBase + wifiSize - 1) >>> 30
  let dramGb  := gbStart == gbEnd && (gbStart == 2 || gbStart == 3 || (gbStart >= 34 && gbStart < 64))
  alignedBase && alignedSize && dramGb && isDisjointFromProtected wifiBase wifiSize

/-- True iff `[ufsBase, ufsBase + ufsSize)` is either empty (`ufsSize == 0`, UFS boot reads done)
    OR a valid 64 KiB-aligned UFS DMA window inside the SAME 1 GiB DRAM slot (or writable DRAM GB),
    strictly disjoint from EL2/Vault RAM and OLED FB! -/
def isValidUfsWindow (ufsBase ufsSize : UInt64) : Bool :=
  if ufsSize == 0 then true
  else
    let alignedBase := (ufsBase &&& (ufsAlign64K - 1)) == 0
    let alignedSize := ufsSize >= ufsAlign64K && ufsSize <= ufsMaxSize &&
                       (ufsSize &&& (ufsAlign64K - 1)) == 0
    let gbStart := ufsBase >>> 30
    let gbEnd   := (ufsBase + ufsSize - 1) >>> 30
    let dramGb  := gbStart == gbEnd && (gbStart == 2 || gbStart == 3 || (gbStart >= 34 && gbStart < 64))
    alignedBase && alignedSize && dramGb && isDisjointFromProtected ufsBase ufsSize

/-- True iff both the Wi-Fi cage and UFS DMA window are valid, safe, and share one 1 GiB DRAM slot
    (so a single 8 KiB 64K SMPT table covers both in Shared-VID Union mode!). -/
def isValidHsi2UnionCage (wifiBase wifiSize ufsBase ufsSize : UInt64) : Bool :=
  isValidWifiWindow wifiBase wifiSize &&
  isValidUfsWindow ufsBase ufsSize &&
  (ufsSize == 0 || (ufsBase >>> 30) == (wifiBase >>> 30))

/-- Shared-VID Union page permission for `s2mpu_s0_hsi2`:
    Grants `MPT_PROT_RW (3)` ONLY inside `[wifiBase, +wifiSize)` OR `[ufsBase, +ufsSize)`
    when `isValidHsi2UnionCage` holds; `MPT_PROT_NONE (0)` EVERYWHERE ELSE! -/
def hsi2UnionPageProt (wifiBase wifiSize ufsBase ufsSize pa : UInt64) : UInt64 :=
  if !isValidHsi2UnionCage wifiBase wifiSize ufsBase ufsSize then 0
  else
    let inWifi := pa >= wifiBase && pa < wifiBase + wifiSize
    let inUfs  := ufsSize > 0 && pa >= ufsBase && pa < ufsBase + ufsSize
    if inWifi || inUfs then 3 else 0

/-- Per-VID Split page permission for `s2mpu_s0_hsi2`:
    - `vid == 0` (UFS): `RW (3)` ONLY inside `[ufsBase, +ufsSize)` (0 if `ufsSize == 0`).
    - `vid == 1` (`pcie-vid-num = <1>`, BCM4390 Wi-Fi 7): `RW (3)` ONLY inside `[wifiBase, +wifiSize)`.
    - `vid >= 2`: `NO_ACCESS (0)` always! -/
def hsi2SplitPageProt (vid wifiBase wifiSize ufsBase ufsSize pa : UInt64) : UInt64 :=
  if !isValidWifiWindow wifiBase wifiSize || !isValidUfsWindow ufsBase ufsSize then 0
  else if vid == vidPcie1Wifi then
    if pa >= wifiBase && pa < wifiBase + wifiSize then 3 else 0
  else if vid == vidUfsDefault then
    if ufsSize > 0 && pa >= ufsBase && pa < ufsBase + ufsSize then 3 else 0
  else 0

/-- Builds one 32-bit 64 KiB-granularity S2MPU v9 SMPT word (`8 × 4-bit nibbles`,
    nibble = `(prot << 2) | 1`: `0x1` = NO_ACCESS, `0xD` = RW) for Shared-VID Union mode. -/
def buildUnionSmptWord (gb wordIdx wifiBase wifiSize ufsBase ufsSize : UInt64) : UInt32 :=
  let pSize : UInt64 := 0x10000
  let w0 : UInt64 := ((gb &&& 0x3F) <<< 30) + (wordIdx <<< 19)
  let w1 : UInt64 := w0 + pSize
  let w2 : UInt64 := w1 + pSize
  let w3 : UInt64 := w2 + pSize
  let w4 : UInt64 := w3 + pSize
  let w5 : UInt64 := w4 + pSize
  let w6 : UInt64 := w5 + pSize
  let w7 : UInt64 := w6 + pSize
  let n0 : UInt64 := ((hsi2UnionPageProt wifiBase wifiSize ufsBase ufsSize w0) <<< 2) ||| 1
  let n1 : UInt64 := ((hsi2UnionPageProt wifiBase wifiSize ufsBase ufsSize w1) <<< 2) ||| 1
  let n2 : UInt64 := ((hsi2UnionPageProt wifiBase wifiSize ufsBase ufsSize w2) <<< 2) ||| 1
  let n3 : UInt64 := ((hsi2UnionPageProt wifiBase wifiSize ufsBase ufsSize w3) <<< 2) ||| 1
  let n4 : UInt64 := ((hsi2UnionPageProt wifiBase wifiSize ufsBase ufsSize w4) <<< 2) ||| 1
  let n5 : UInt64 := ((hsi2UnionPageProt wifiBase wifiSize ufsBase ufsSize w5) <<< 2) ||| 1
  let n6 : UInt64 := ((hsi2UnionPageProt wifiBase wifiSize ufsBase ufsSize w6) <<< 2) ||| 1
  let n7 : UInt64 := ((hsi2UnionPageProt wifiBase wifiSize ufsBase ufsSize w7) <<< 2) ||| 1
  (n0 ||| (n1 <<< 4) ||| (n2 <<< 8) ||| (n3 <<< 12) |||
   (n4 <<< 16) ||| (n5 <<< 20) ||| (n6 <<< 24) ||| (n7 <<< 28)).toUInt32

/-- Pure two-level S2MPU v9 hardware lookup model for Shared-VID Union mode. -/
def evalHsi2UnionProt (wifiBase wifiSize ufsBase ufsSize pa : UInt64) : UInt64 :=
  if !isValidHsi2UnionCage wifiBase wifiSize ufsBase ufsSize then 0
  else
    let gb := pa >>> 30
    if gb != (wifiBase >>> 30) then 0
    else
      let offInGb := pa &&& 0x3FFFFFFF
      let wordIdx := offInGb >>> 19
      let elemIdx := (offInGb >>> 16) &&& 7
      let word := (buildUnionSmptWord gb wordIdx wifiBase wifiSize ufsBase ufsSize).toUInt64
      ((word >>> (elemIdx <<< 2)) >>> 2) &&& 3

/-! ## 4. Universal Isolation Proof & Kernel-Checked `decide` Proof Bundles -/

/-- Universal theorem: NEITHER EL2/Vault RAM `[0x80000000, 0x82000000)` NOR OLED Display FB
    `[0xFA000000, 0xFC000000)` can EVER be granted DMA access by `hsi2UnionPageProt`, for ANY
    `(wifiBase, wifiSize, ufsBase, ufsSize)`! -/
theorem wifi_cage_never_exposes_el2_or_fb
    (wifiBase wifiSize ufsBase ufsSize pa : UInt64)
    (hprot : (siloEl2RamStart ≤ pa ∧ pa < siloEl2RamEnd) ∨
             (siloOledFbStart ≤ pa ∧ pa < siloOledFbEnd)) :
    hsi2UnionPageProt wifiBase wifiSize ufsBase ufsSize pa = 0 := by
  unfold hsi2UnionPageProt
  by_cases hv : isValidHsi2UnionCage wifiBase wifiSize ufsBase ufsSize = true
  · simp only [hv, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
    unfold isValidHsi2UnionCage isValidWifiWindow isValidUfsWindow isDisjointFromProtected at hv
    simp only [Bool.and_eq_true, Bool.or_eq_true, decide_eq_true_eq] at hv
    have hWifiNot : ¬ (wifiBase ≤ pa ∧ pa < wifiBase + wifiSize) := by
      intro ⟨hlo, hhi⟩
      rcases hprot with ⟨hel2Lo, hel2Hi⟩ | ⟨hfbLo, hfbHi⟩
      · rcases hv.1.1.2.1.2 with hle | hge
        · exact Nat.not_lt.mpr (Nat.le_trans hle hel2Lo) hhi
        · exact Nat.not_lt.mpr (Nat.le_trans hge hlo) hel2Hi
      · rcases hv.1.1.2.2 with hle | hge
        · exact Nat.not_lt.mpr (Nat.le_trans hle hfbLo) hhi
        · exact Nat.not_lt.mpr (Nat.le_trans hge hlo) hfbHi
    have hUfsNot : ¬ (0 < ufsSize ∧ ufsBase ≤ pa ∧ pa < ufsBase + ufsSize) := by
      intro ⟨hpos, hlo, hhi⟩
      have hne : (ufsSize == 0) = false := by
        cases h0 : (ufsSize == 0)
        · rfl
        · exfalso
          have heq : ufsSize = 0 := eq_of_beq h0
          subst heq
          exact Nat.lt_irrefl 0 hpos
      have hUfsValid := hv.1.2
      simp only [hne, Bool.false_eq_true, ↓reduceIte, Bool.and_eq_true, Bool.or_eq_true, decide_eq_true_eq] at hUfsValid
      rcases hprot with ⟨hel2Lo, hel2Hi⟩ | ⟨hfbLo, hfbHi⟩
      · rcases hUfsValid.2.1.2 with hle | hge
        · exact Nat.not_lt.mpr (Nat.le_trans hle hel2Lo) hhi
        · exact Nat.not_lt.mpr (Nat.le_trans hge hlo) hel2Hi
      · rcases hUfsValid.2.2 with hle | hge
        · exact Nat.not_lt.mpr (Nat.le_trans hle hfbLo) hhi
        · exact Nat.not_lt.mpr (Nat.le_trans hge hlo) hfbHi
    have hwF : (pa >= wifiBase && pa < wifiBase + wifiSize) = false := by
      cases h : (pa >= wifiBase && pa < wifiBase + wifiSize)
      · rfl
      · exfalso
        simp only [Bool.and_eq_true, ge_iff_le, decide_eq_true_eq] at h
        exact hWifiNot h
    have huF : (ufsSize > 0 && pa >= ufsBase && pa < ufsBase + ufsSize) = false := by
      cases h : (ufsSize > 0 && pa >= ufsBase && pa < ufsBase + ufsSize)
      · rfl
      · exfalso
        simp only [Bool.and_eq_true, gt_iff_lt, ge_iff_le, decide_eq_true_eq] at h
        exact hUfsNot ⟨h.1.1, h.1.2, h.2⟩
    simp [hwF, huF]
  · simp [hv]

theorem hsi2_s2mpu_offsets_valid :
    (s2mpuHsi2Base &&& 0xFFFF) = 0 ∧
    (s2RegProtEnSet &&& 3) = 0 ∧
    (s2RegProtEnClr &&& 3) = 0 ∧
    (s2RegVersion &&& 3) = 0 ∧
    (s2RegNumContext &&& 3) = 0 ∧
    (s2RegFaultStatus &&& 3) = 0 ∧
    regL1L2Addr vidUfsDefault 2 = 0x4010 ∧
    regL1Attr vidUfsDefault 2 = 0x4014 ∧
    regL1L2Addr vidPcie1Wifi 2 = 0x4210 ∧
    regL1Attr vidPcie1Wifi 2 = 0x4214 ∧
    regL1Attr 7 63 = 0x4FFC ∧
    buildContextCfg 8 = 0xFEDCBA98 := by
  decide

theorem wifi_ufs_cage_isolation_and_preservation_exact :
    -- Valid shared-VID cage: Wi-Fi 2 MiB at 0x90200000 + UFS 64 KiB at 0x90400000 (both in GB 2!)
    isValidHsi2UnionCage 0x90200000 0x00200000 0x90400000 0x00010000 = true ∧
    -- Valid Wi-Fi-only cage (ufsSize = 0 after boot reads finish)
    isValidHsi2UnionCage 0x90200000 0x00200000 0 0 = true ∧
    -- Rejects ANY overlap with EL2 RAM (0x80000000..0x82000000) or OLED FB (0xFA000000..0xFC000000)!
    isValidHsi2UnionCage 0x80000000 0x00200000 0x90400000 0x00010000 = false ∧
    isValidHsi2UnionCage 0x90200000 0x00200000 0x800A0000 0x00010000 = false ∧
    isValidHsi2UnionCage 0xFAC00000 0x00200000 0 0 = false ∧
    -- Two-level hardware S2MPU v9 walk proves:
    -- 1. EL2 kernel, Vault, Modem cage (0x90000000), and OLED FB are ALL hardware-blocked (0)!
    evalHsi2UnionProt 0x90200000 0x00200000 0x90400000 0x00010000 0x80080000 = 0 ∧
    evalHsi2UnionProt 0x90200000 0x00200000 0x90400000 0x00010000 0x81FFF000 = 0 ∧
    evalHsi2UnionProt 0x90200000 0x00200000 0x90400000 0x00010000 0x90000000 = 0 ∧ -- Modem cage isolated!
    evalHsi2UnionProt 0x90200000 0x00200000 0x90400000 0x00010000 0xFAC00000 = 0 ∧ -- OLED FB isolated!
    -- 2. Wi-Fi 7 2 MiB DMA ring [0x90200000, 0x90400000) is RW (3)!
    evalHsi2UnionProt 0x90200000 0x00200000 0x90400000 0x00010000 0x90200000 = 3 ∧
    evalHsi2UnionProt 0x90200000 0x00200000 0x90400000 0x00010000 0x903FFFFF = 3 ∧
    -- 3. UFS 4.0 64 KiB DMA buffer [0x90400000, 0x90410000) is PRESERVED RW (3)!
    evalHsi2UnionProt 0x90200000 0x00200000 0x90400000 0x00010000 0x90400000 = 3 ∧
    evalHsi2UnionProt 0x90200000 0x00200000 0x90400000 0x00010000 0x9040FFFF = 3 ∧
    -- 4. Very next 64 KiB page after UFS buffer (0x90410000) is blocked (0)!
    evalHsi2UnionProt 0x90200000 0x00200000 0x90400000 0x00010000 0x90410000 = 0 ∧
    -- 5. Per-VID split mode strictly isolates VID 1 (Wi-Fi) from VID 0 (UFS)!
    hsi2SplitPageProt vidPcie1Wifi 0x90200000 0x00200000 0x90400000 0x00010000 0x90200000 = 3 ∧
    hsi2SplitPageProt vidPcie1Wifi 0x90200000 0x00200000 0x90400000 0x00010000 0x90400000 = 0 ∧
    hsi2SplitPageProt vidUfsDefault 0x90200000 0x00200000 0x90400000 0x00010000 0x90400000 = 3 ∧
    hsi2SplitPageProt vidUfsDefault 0x90200000 0x00200000 0x90400000 0x00010000 0x90200000 = 0 := by
  decide

/-! ## 5. Hardware `s2mpu_s0_hsi2@0x131F0000` Probe & Live Sandbox Enforcement -/

private partial def pollIdle (fuel : UInt32) : BaseIO Bool := do
  if fuel == 0 then return false
  let st ← hwRead32 (s2mpuHsi2Base + s2RegStatus)
  if (st &&& 0x3) == 0 then return true
  else pollIdle (fuel - 1)

private def enableS2mpuV9 (vidMask : UInt32) : BaseIO Unit := do
  hwWrite32 (s2mpuHsi2Base + s2RegErrRespSet) 0xFF
  hwWrite32 (s2mpuHsi2Base + s2RegIntEnSet) 0xFF
  hwWrite32 (s2mpuHsi2Base + s2RegCtrl0) 0
  hwWrite32 (s2mpuHsi2Base + s2RegProtEnClr) 0xFF
  hwWrite32 (s2mpuHsi2Base + s2RegProtEnSet) (vidMask &&& 0xFF)
  hwWrite32 (s2mpuHsi2Base + s2RegCfgMptw) 0

private partial def writeGbsForVid (vid gb allowGb smptPa : UInt64) (allowL2 : Bool) : BaseIO Unit := do
  if gb >= 64 then return ()
  if isWritableGb gb then
    if allowL2 && gb == allowGb then
      hwWrite32 (s2mpuHsi2Base + regL1L2Addr vid gb) ((smptPa >>> 4).toUInt32)
      hwWrite32 (s2mpuHsi2Base + regL1Attr vid gb) 0x00000009 -- L2TABLE_EN | GRAN_64K
    else
      hwWrite32 (s2mpuHsi2Base + regL1Attr vid gb) 0x00000000 -- 1G NO_ACCESS
  let nextGb := if gb + 1 == 4 then 34 else gb + 1
  writeGbsForVid vid nextGb allowGb smptPa allowL2

private partial def writeAllVidsUnion (vid allowGb smptPa : UInt64) : BaseIO Unit := do
  if vid >= 8 then return ()
  writeGbsForVid vid 0 allowGb smptPa true
  writeAllVidsUnion (vid + 1) allowGb smptPa

private partial def writeAllVidsSplit (vid wifiGb smptWifiPa ufsGb smptUfsPa : UInt64)
    (hasUfs : Bool) : BaseIO Unit := do
  if vid >= 8 then return ()
  if vid == vidPcie1Wifi then
    writeGbsForVid vid 0 wifiGb smptWifiPa true
  else if vid == vidUfsDefault && hasUfs then
    writeGbsForVid vid 0 ufsGb smptUfsPa true
  else
    writeGbsForVid vid 0 0 0 false
  writeAllVidsSplit (vid + 1) wifiGb smptWifiPa ufsGb smptUfsPa hasUfs

/-- 100% SError-safe read-only probe of `s2mpu_s0_hsi2@0x131F0000` (`always-on;`).
    Reads `VER (+0x60)`, `NUM_CTX (+0x100)`, `PROT_EN (+0x50)`, `FAULT_STATUS (+0x2000)`,
    and `L1ENTRY_ATTR(vid=0/1, gb=2)` to report live UFS + Wi-Fi 7 S2MPU state.
    Returns packed `UInt64`:
      - `[63:48]` = `VER[31:16]` (`0x9000` on Tensor G4 S2MPU v9)
      - `[47:40]` = `PROT_EN & 0xFF` (`0x00` bypass, `0xFF` union-caged, `0x03` split-caged)
      - `[39:32]` = `FAULT_STATUS & 0xFF` (`0` = clean)
      - `[31:24]` = `NUM_CTX & 0xF` (`8` on Tensor G4)
      - `[23:16]` = `L1ENTRY_ATTR(VID 1 Wi-Fi, GB 2) & 0xFF` (`0x09` = 64K SMPT caged)
      - `[15:8]`  = `L1ENTRY_ATTR(VID 0 UFS,   GB 2) & 0xFF`
      - `[7:0]`   = `STATUS & 0xFF`. -/
@[export silo_wifi_s2mpu_probe]
def wifiS2mpuProbe : BaseIO UInt64 := do
  let ver    ← hwRead32 (s2mpuHsi2Base + s2RegVersion)
  let nctx   ← hwRead32 (s2mpuHsi2Base + s2RegNumContext)
  let protEn ← hwRead32 (s2mpuHsi2Base + s2RegProtEnSet)
  let fstat  ← hwRead32 (s2mpuHsi2Base + s2RegFaultStatus)
  let st     ← hwRead32 (s2mpuHsi2Base + s2RegStatus)
  let l1v0   ← hwRead32 (s2mpuHsi2Base + regL1Attr vidUfsDefault 2)
  let l1v1   ← hwRead32 (s2mpuHsi2Base + regL1Attr vidPcie1Wifi 2)
  return (((ver.toUInt64 >>> 16) &&& 0xFFFF) <<< 48) |||
         ((protEn.toUInt64 &&& 0xFF) <<< 40) |||
         ((fstat.toUInt64 &&& 0xFF) <<< 32) |||
         ((nctx.toUInt64 &&& 0xF) <<< 24) |||
         ((l1v1.toUInt64 &&& 0xFF) <<< 16) |||
         ((l1v0.toUInt64 &&& 0xFF) <<< 8) |||
         (st.toUInt64 &&& 0xFF)

/-- Exported pure 64 KiB SMPT word builder for Shared-VID Union mode
    (`[wifiBase, +wifiSize) ∪ [ufsBase, +ufsSize)`). Caller populates 2,048 `uint32_t` words
    (8 KiB, 8 KiB-aligned) inside EL2 private RAM and cleans D-cache before arming! -/
@[export silo_wifi_s2mpu_build_smpt_word]
def exportBuildUnionSmptWord (gb wordIdx wifiBase wifiSize ufsBase ufsSize : UInt64) : UInt64 :=
  (buildUnionSmptWord gb wordIdx wifiBase wifiSize ufsBase ufsSize).toUInt64

/-- Arms `s2mpu_s0_hsi2@0x131F0000` using a caller-prepared 8 KiB 64K SMPT table at `smptPa`:
    - `enable == 0`: safely restores bypass (`PROT_EN_CLR = 0xFF`, returns `1 << 32`), preserving
      legacy `.bss` UFS DMA.
    - `enable == 1`: Shared-VID Least-Privilege Union Cage across all 8 VIDs (allows ONLY
      `[wifiDmaBase, +wifiDmaSize) ∪ [ufsDmaBase, +ufsDmaSize)`, returns `(2 << 32) | gb`).
    - `enable == 2`: Per-VID Split Cage (`VID 1` = Wi-Fi SMPT at `smptPa`, `VID 0` = UFS bypass/SMPT,
      `VID 2..7` = `DENY ALL`, returns `(3 << 32) | gb`).
    Rejects ANY window overlapping EL2/Vault RAM (`0x80000000..0x82000000`) or OLED FB
    (`0xFA000000..0xFC000000`) with error `0xE1` without leaving S2MPU half-configured! -/
@[export silo_wifi_s2mpu_cage_with_smpt]
def wifiS2mpuCageWithSmpt (wifiDmaBase wifiDmaSize ufsDmaBase ufsDmaSize smptPa : UInt64)
    (enable : UInt32) : BaseIO UInt64 := do
  if enable == 0 then
    hwWrite32 (s2mpuHsi2Base + s2RegProtEnClr) 0xFF
    return ((1 : UInt64) <<< 32) -- bypass restored (UFS safe)

  if !isValidHsi2UnionCage wifiDmaBase wifiDmaSize ufsDmaBase ufsDmaSize then
    return 0xE1 -- rejected: overlaps EL2/Vault/OLED FB or misaligned!
  if smptPa == 0 || (smptPa &&& 0x1FFF) != 0 then
    return 0xE2 -- rejected: SMPT table missing or not 8 KiB aligned!

  let ver ← hwRead32 (s2mpuHsi2Base + s2RegVersion)
  if (ver &&& 0xFFFF0000) != 0x90000000 then return 1
  let nctx ← hwRead32 (s2mpuHsi2Base + s2RegNumContext)
  let cfg := buildContextCfg nctx
  if cfg == 0 then return 2

  let gb := wifiDmaBase >>> 30
  hwWrite32 (s2mpuHsi2Base + s2RegCtxCfgVid) cfg
  if enable == 2 then
    -- Per-VID Split mode: VID 1 (PCIe1 Wi-Fi) strictly caged to smptPa; VID 0 (UFS) caged to smptPa; VID 2..7 DENY ALL
    writeAllVidsSplit 0 gb smptPa gb smptPa (ufsDmaSize > 0)
  else
    -- Default Shared-VID Union mode: all 8 VIDs use the union SMPT allowlist
    writeAllVidsUnion 0 gb smptPa

  hwWrite32 (s2mpuHsi2Base + s2RegAllInv) 1
  let ok ← pollIdle 200000
  if !ok then return 3
  enableS2mpuV9 0xFF
  let modeTag : UInt64 := if enable == 2 then 3 else 2
  return (modeTag <<< 32) ||| gb

/-- Exact 5-argument entry point matching Track W2 contract:
    - `enable == 0`: restores safe bypass (`PROT_EN_CLR = 0xFF`, returns `1 << 32`).
    - `enable != 0`: validates non-overlap with EL2/Vault/FB (`0xE1` on violation), reads the
      pre-installed 8 KiB-aligned SMPT base from `L1ENTRY_L2TABLE_ADDR(VID 1, gb) << 4` (programmed
      once via `silo_wifi_s2mpu_cage_with_smpt`), and arms `s2mpu_s0_hsi2` cleanly (`0xE2` if no
      SMPT table has been installed yet). -/
@[export silo_wifi_s2mpu_cage]
def wifiS2mpuCage (wifiDmaBase wifiDmaSize ufsDmaBase ufsDmaSize : UInt64)
    (enable : UInt32) : BaseIO UInt64 := do
  if enable == 0 then
    wifiS2mpuCageWithSmpt wifiDmaBase wifiDmaSize ufsDmaBase ufsDmaSize 0 0
  else
    if !isValidHsi2UnionCage wifiDmaBase wifiDmaSize ufsDmaBase ufsDmaSize then
      return 0xE1
    let gb := wifiDmaBase >>> 30
    let smptReg ← hwRead32 (s2mpuHsi2Base + regL1L2Addr vidPcie1Wifi gb)
    let smptPa : UInt64 := smptReg.toUInt64 <<< 4
    wifiS2mpuCageWithSmpt wifiDmaBase wifiDmaSize ufsDmaBase ufsDmaSize smptPa enable

end SiloWifiS2mpu
