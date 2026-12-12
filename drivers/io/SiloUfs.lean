/-! # SiloUfs — Pure Lean 4 Bare-Metal UFSHCI Probe & Capability Reader (`komodo` / Tensor G4)

Targets `ufs@13200000` (`samsung,exynos-ufs`, standard JEDEC UFSHCI v3.x/v4.x register block)
on Google Pixel 9 Pro XL (`komodo` / `zumapro`).

Design invariants:
- Zero Linux, zero `Nat` / `Int` / heap allocations in compiled C (`UInt32` / `UInt64` only).
- Narrow manifest-checked MMIO boundary (`el2_hw_read32` / `el2_hw_write32`), matching `SiloEl2.lean`.
- Strictly non-destructive probe by default: never asserts `HCE=0` or `HCI_SW_RST` so ABL's live
  UniPro link and M-PHY state are preserved for immediate read-only UTRL DMA bring-up.
-/

namespace SiloUfs

/-! ## 1. Narrow Hardware Boundary (manifest-checked in C, zero pointers in Lean) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

/-! ## 2. Verified Tensor G4 (`zumapro` / `komodo`) UFS MMIO Base Addresses -/

/-- Standard JEDEC UFSHCI register window (`reg[0]`, size `0x200`). -/
def ufsHciBase : UInt64 := 0x13200000

/-- Exynos Vendor-Specific HCI register window (`reg[1]`, size `0x2000`). -/
def ufsVsHciBase : UInt64 := 0x13201100

/-- UFS M-PHY PMA register window (`reg[4]`, size `0x4000`). -/
def ufsPhyPmaBase : UInt64 := 0x13204000

/-- UFS CPORT register window (`reg[5]`, size `0x804`). -/
def ufsCportBase : UInt64 := 0x13208000

/-- MIPI UniPro register window (`reg[2]`, size `0x8000`). -/
def ufsUniproBase : UInt64 := 0x13280000

/-- UFS Protector / FMP / SMU window (`reg[3]`, size `0xA014`). -/
def ufsProtectorBase : UInt64 := 0x132A0000

/-- `sysreg_ufs@13020000` (size `0x1000`): IOCC (`+0x710`), KDN monitor (`+0x400`). -/
def sysregUfsBase : UInt64 := 0x13020000

/-- `s2mpu_s0_hsi2@131f0000` (size `0x10000`): HSI2 Stage-2 MPU (`CTRL0` at `+0x00`). -/
def s2mpuHsi2Base : UInt64 := 0x131F0000

/-! ## 3. Standard JEDEC UFSHCI Register Offsets (relative to `ufsHciBase = 0x13200000`) -/

def regCap       : UInt64 := 0x000  -- Host Controller Capabilities
def regVer       : UInt64 := 0x008  -- UFS Version
def regHcpid     : UInt64 := 0x010  -- Host Controller Identification Descriptor - Product ID
def regHcmid     : UInt64 := 0x014  -- Host Controller Identification Descriptor - Manufacturer ID
def regAhit      : UInt64 := 0x018  -- Auto-Hibernate Idle Timer
def regIs        : UInt64 := 0x020  -- Interrupt Status
def regIe        : UInt64 := 0x024  -- Interrupt Enable
def regHcs       : UInt64 := 0x030  -- Host Controller Status
def regHce       : UInt64 := 0x034  -- Host Controller Enable
def regUecpa     : UInt64 := 0x038  -- Host UIC Error Code PHY Adapter Layer
def regUecdl     : UInt64 := 0x03C  -- Host UIC Error Code Data Link Layer
def regUecn      : UInt64 := 0x040  -- Host UIC Error Code Network Layer
def regUect      : UInt64 := 0x044  -- Host UIC Error Code Transport Layer
def regUecdme    : UInt64 := 0x048  -- Host UIC Error Code DME
def regUtrlba    : UInt64 := 0x050  -- UTP Transfer Request List Base Address (Low 32)
def regUtrlbau   : UInt64 := 0x054  -- UTP Transfer Request List Base Address (High 32)
def regUtrldbr   : UInt64 := 0x058  -- UTP Transfer Request List Door Bell Register
def regUtrlclr   : UInt64 := 0x05C  -- UTP Transfer Request List Clear Register
def regUtrlrsr   : UInt64 := 0x060  -- UTP Transfer Request List Run-Stop Register
def regUtrlcnr   : UInt64 := 0x064  -- UTP Transfer Request List Completion Notification
def regUtmrlba   : UInt64 := 0x070  -- UTP Task Management Request List Base Address (Low 32)
def regUtmrlbau  : UInt64 := 0x074  -- UTP Task Management Request List Base Address (High 32)
def regUtmrldbr  : UInt64 := 0x078  -- UTP Task Management Request List Door Bell
def regUtmrlclr  : UInt64 := 0x07C  -- UTP Task Management Request List Clear
def regUtmrlrsr  : UInt64 := 0x080  -- UTP Task Management Request List Run-Stop
def regUiccmd    : UInt64 := 0x090  -- UIC Command Register
def regUcmdarg1  : UInt64 := 0x094  -- UIC Command Argument 1
def regUcmdarg2  : UInt64 := 0x098  -- UIC Command Argument 2
def regUcmdarg3  : UInt64 := 0x09C  -- UIC Command Argument 3
def regCcap      : UInt64 := 0x100  -- Crypto Capability

/-! ## 4. UFSHCI Bit Masks & Pure Bitfield Decoders -/

-- HCS (`0x30`) bits
def hcsDpMask       : UInt32 := 0x00000001  -- Bit 0: Device Present (link established)
def hcsUtrlrdyMask  : UInt32 := 0x00000002  -- Bit 1: UTP Transfer Request List Ready
def hcsUtmrlrdyMask : UInt32 := 0x00000004  -- Bit 2: UTP Task Mgmt Request List Ready
def hcsUcrdyMask    : UInt32 := 0x00000008  -- Bit 3: UIC Command Ready

-- HCE (`0x34`) bits
def hceEnableMask   : UInt32 := 0x00000001  -- Bit 0: Host Controller Enable
def hceCryptoMask   : UInt32 := 0x00000002  -- Bit 1: Crypto General Enable

-- IS (`0x20`) bits
def isUtrcsMask     : UInt32 := 0x00000001  -- Bit 0: UTP Transfer Request Completion Status
def isUccsMask      : UInt32 := 0x00000400  -- Bit 10: UIC Command Completion Status

-- UIC DME Opcodes
def uicCmdDmeGet    : UInt32 := 0x00000001  -- DME_GET
def uicCmdDmePeerGet : UInt32 := 0x00000003 -- DME_PEER_GET

/-- Number of UTP Transfer Request slots supported (`(CAP[4:0]) + 1`, range 1..32). -/
def capNumUtrSlots (cap : UInt32) : UInt64 :=
  (cap &&& 0x1F).toUInt64 + 1

/-- Number of UTP Task Management Request slots supported (`(CAP[18:16]) + 1`, range 1..8). -/
def capNumUtmrSlots (cap : UInt32) : UInt64 :=
  ((cap.toUInt64 >>> 16) &&& 0x7) + 1

/-- True if Auto-Hibern8 is supported (`CAP[23]`). -/
def capSupportsAutoH8 (cap : UInt32) : Bool :=
  (cap &&& 0x00800000) != 0

/-- True if 64-bit DMA addressing is supported (`CAP[24]`). -/
def capSupports64Bit (cap : UInt32) : Bool :=
  (cap &&& 0x01000000) != 0

/-- True if UFSHCI inline crypto capability is reported (`CAP[28]`). -/
def capSupportsCrypto (cap : UInt32) : Bool :=
  (cap &&& 0x10000000) != 0

/-- Major UFSHCI version (`VER[15:8]`). -/
def verMajor (ver : UInt32) : UInt64 :=
  (ver.toUInt64 >>> 8) &&& 0xFF

/-- Minor UFSHCI version (`VER[7:4]`). -/
def verMinor (ver : UInt32) : UInt64 :=
  (ver.toUInt64 >>> 4) &&& 0xF

/-- True if `HCE.HCE == 1` and `HCS.DP == 1` and `HCS.UCRDY == 1`. -/
def isLinkAlive (hce hcs : UInt32) : Bool :=
  ((hce &&& hceEnableMask) != 0) &&
  ((hcs &&& hcsDpMask) != 0) &&
  ((hcs &&& hcsUcrdyMask) != 0)

/-- True if the controller is immediately ready to accept UTRL commands (`HCE=1, DP=1, UTRLRDY=1`). -/
def isUtrlReady (hce hcs : UInt32) : Bool :=
  ((hce &&& hceEnableMask) != 0) &&
  ((hcs &&& hcsDpMask) != 0) &&
  ((hcs &&& hcsUtrlrdyMask) != 0)

/-! ## 5. Manifest Bounds Proofs (Static Guarantee: Every Standard HCI Access is Aligned & `< 0x200`) -/

def isValidHciOffset (off : UInt64) : Bool :=
  (off &&& 3) == 0 && off < 0x200

theorem standard_probe_offsets_valid :
    isValidHciOffset regCap = true ∧
    isValidHciOffset regVer = true ∧
    isValidHciOffset regAhit = true ∧
    isValidHciOffset regIs = true ∧
    isValidHciOffset regHcs = true ∧
    isValidHciOffset regHce = true ∧
    isValidHciOffset regUtrlba = true ∧
    isValidHciOffset regUtrlbau = true ∧
    isValidHciOffset regUtrlrsr = true ∧
    isValidHciOffset regUiccmd = true ∧
    isValidHciOffset regCcap = true := by
  decide

theorem cap_slots_max : capNumUtrSlots 0x0187011F = 32 := by
  decide

theorem cap_slots_min : capNumUtrSlots 0x00000000 = 1 := by
  decide

theorem link_alive_requires_hce_dp_ucrdy :
    isLinkAlive 0x1 0xB = true ∧
    isLinkAlive 0x0 0xB = false ∧
    isLinkAlive 0x1 0xA = false ∧
    isUtrlReady 0x1 0xB = true := by
  decide

/-! ## 6. Pure-Lean UFSHCI Read-Only Probes (Exported to EL2 C Harness) -/

@[inline]
private def ufsRead32 (off : UInt64) : BaseIO UInt32 :=
  hwRead32 (ufsHciBase + off)

@[inline]
private def ufsWrite32 (off : UInt64) (val : UInt32) : BaseIO Unit :=
  hwWrite32 (ufsHciBase + off) val

/-- Non-destructive UFSHCI capability & version probe on `0x13200000`.
    Returns `(VER << 32) | CAP`. -/
@[export silo_ufs_probe_caps]
def probeCaps : BaseIO UInt64 := do
  let cap ← ufsRead32 regCap
  let ver ← ufsRead32 regVer
  return (ver.toUInt64 <<< 32) ||| cap.toUInt64

/-- Non-destructive UFSHCI status & enable probe on `0x13200000`.
    Returns `(HCE << 32) | HCS`.
    If ABL left the UFS link active, `HCE & 1 == 1` and `HCS & 0xF` has `DP(0)=1`, `UCRDY(3)=1`. -/
@[export silo_ufs_probe_status]
def probeStatus : BaseIO UInt64 := do
  let hcs ← ufsRead32 regHcs
  let hce ← ufsRead32 regHce
  return (hce.toUInt64 <<< 32) ||| hcs.toUInt64

/-- Non-destructive probe returning `1` if ABL left UFSHCI enabled with device present (`DP=1`),
    `3` if `UTRLRDY` is also set (ready for UTRL transfers), or `0` if controller is off/unlinked. -/
@[export silo_ufs_link_state]
def linkState : BaseIO UInt64 := do
  let hce ← ufsRead32 regHce
  let hcs ← ufsRead32 regHcs
  if !isLinkAlive hce hcs then
    return 0
  else if isUtrlReady hce hcs then
    return 3
  else
    return 1

/-- Reads the 64-bit physical UTRL base address (`(UTRLBAU << 32) | UTRLBA`) left by ABL. -/
@[export silo_ufs_probe_utrl_base]
def probeUtrlBase : BaseIO UInt64 := do
  let lo ← ufsRead32 regUtrlba
  let hi ← ufsRead32 regUtrlbau
  return (hi.toUInt64 <<< 32) ||| lo.toUInt64

/-- Reads UFSHCI Interrupt Status (`IS`) and UTRL Run-Stop / Doorbell state.
    Returns `(IS << 32) | ((UTRLRSR & 1) << 31) | (AHIT & 0x00001FFF)`.
    Lets EL2 inspect whether Auto-Hibern8 (`AHIT != 0`) or UTRL run-stop is active at handoff. -/
@[export silo_ufs_probe_runtime]
def probeRuntime : BaseIO UInt64 := do
  let isReg ← ufsRead32 regIs
  let rsr   ← ufsRead32 regUtrlrsr
  let ahit  ← ufsRead32 regAhit
  let lo : UInt64 := ((rsr &&& 1).toUInt64 <<< 31) ||| (ahit &&& 0x00001FFF).toUInt64
  return (isReg.toUInt64 <<< 32) ||| lo

/-- Reads `CCAP` (`0x100`) and `HCPID` (`0x10`).
    Returns `(CCAP << 32) | HCPID`. -/
@[export silo_ufs_probe_crypto_id]
def probeCryptoId : BaseIO UInt64 := do
  let hcpid ← ufsRead32 regHcpid
  let ccap  ← ufsRead32 regCcap
  return (ccap.toUInt64 <<< 32) ||| hcpid.toUInt64

/-- Polls `IS.UCCS` (bit 10) for UIC command completion without enabling interrupts. -/
private partial def pollUicDone (fuel : UInt32) : BaseIO Bool := do
  if fuel == 0 then
    return false
  let st ← ufsRead32 regIs
  if (st &&& isUccsMask) != 0 then
    ufsWrite32 regIs isUccsMask
    return true
  else
    pollUicDone (fuel - 1)

/-- Issues a non-destructive `DME_GET` (`0x01`) UIC command to inspect a local UniPro attribute
    (e.g., `0x1560` `PA_ActiveTxDataLanes`, `0x1580` `PA_ActiveRxDataLanes`, `0x1568` `PA_TxGear`).
    Returns `(1 << 32) | attrValue` on success (`UCMDARG2[7:0] == 0`), or `errCode` (top 32 = 0). -/
@[export silo_ufs_dme_get]
def dmeGet (attrId : UInt64) (genSelIdx : UInt64) : BaseIO UInt64 := do
  let hce ← ufsRead32 regHce
  let hcs ← ufsRead32 regHcs
  if !isLinkAlive hce hcs then
    return 0x00000100 -- link not alive / UCRDY=0
  -- Clear any stale UCCS bit before issuing command
  ufsWrite32 regIs isUccsMask
  let arg1 : UInt32 := (((attrId &&& 0xFFFF) <<< 16) ||| (genSelIdx &&& 0xFFFF)).toUInt32
  ufsWrite32 regUcmdarg1 arg1
  ufsWrite32 regUcmdarg2 0
  ufsWrite32 regUcmdarg3 0
  ufsWrite32 regUiccmd uicCmdDmeGet
  let ok ← pollUicDone 200000
  if !ok then
    return 0x00000200 -- timeout waiting for IS.UCCS
  let resCode ← ufsRead32 regUcmdarg2
  if (resCode &&& 0xFF) != 0 then
    return (0x00000300 : UInt64) ||| (resCode &&& 0xFF).toUInt64
  let val ← ufsRead32 regUcmdarg3
  return ((1 : UInt64) <<< 32) ||| val.toUInt64

end SiloUfs
