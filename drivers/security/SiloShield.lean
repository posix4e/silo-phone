/-! # SiloShield — Pure-Lean 4 Continuous Security Monitor, Canary Guard, `.text` Integrity & Auto-Isolate Planner

Freestanding bare-metal ARM64 EL2 security subsystem for Google Pixel 9 Pro XL (`komodo` / Tensor G4 / `zumapro`).

Capabilities (0 new C externs, zero heap allocations, zero `Nat`/`Int`/`String` runtime symbols):
  1. **Boot-seeded randomized 64-bit memory canaries** (`silo_shield_canary_expected`,
     `silo_shield_canary_verify`, `silo_shield_canary_check_addr`, `silo_shield_canary_zone_count`):
     9 guard words covering all 8 logical zones — Vault lo/hi (`0`/`1`), EL2 stack (`2`),
     Wi-Fi DMA lo/hi (`3`/`4`), Modem DMA lo/hi (`5`/`6`), and Trusty SHM lo/hi (`7`/`8`) —
     derived via spec-exact 7-round BLAKE3 `KEYED_HASH` with branchless constant-time verify.
  2. **Continuous 5-firewall S2MPU v9 fault monitor** (`silo_shield_poll_all_s2mpu`,
     `silo_shield_read_fault_pa`, `silo_shield_first_set_vid`, `silo_shield_fw_base`):
     Reuses fault-immune `el2_probe_read32` across `HSI1` (`0x12090000`, Modem), `HSI2` (`0x131F0000`,
     UFS/Wi-Fi), `ISPFE` (`0x1C140000`, Camera — strictly guarded on `pd_ispfe` STATUS `0x15462484`
     bit 0 == 1!), `HSI0` (`0x11070000`, USB-C), and `DPUF0` (`0x19870000`, Display).
  3. **Incremental `.text` / read-only policy integrity hasher & verifier** (`silo_shield_hash_init`,
     `silo_shield_hash_step`, `silo_shield_hash_chunk`, `silo_shield_hash_verify`):
     Chunked 7-round BLAKE3 keyed fold so the main UI loop checks slices with zero UI lag.
  4. **Deterministic auto-isolate planner** (`silo_shield_isolation_plan(offenderMask, lockdownOn, devTrapOn)`):
     Maps offender bits to S2MPU `DENY-ALL` targets, radio/camera electrical rail cutoffs, Vault
     decrypted RAM zeroize, red alert banner, and USB-C forensic trap-and-dump trigger (fail-closed
     strictly on `devTrapOn == 1`).
  5. **Modem DM/DBGCORE channel blocker, BT hard-off policy, two-tier cutoff planner & Tripwire Self-Test**:
     - `silo_shield_modem_chan_allowed`: strict default-deny allowlist allowing ONLY verified
       `EXYNOS_CH_ID_FMT_0 (245)`, `FMT_1 (246)`, `BOOT (241)` (only when `bootMode != 0`), and
       `EXYNOS_CH_EX_ID_PDP_0..30 (181..211)` (only when `dataAllowed != 0`); blocks `DUMP (242)`
       and all DM/DBGCORE/CPLOG/unlisted channels unconditionally.
     - `silo_shield_bt_allowed` / `silo_shield_bt_hard_off`: enforces BT hard-off whenever
       Airplane or Lockdown is ON (or user BT enable is 0).
     - `silo_shield_tier_policy`: encodes Tier 1 (normal Wi-Fi/Cell OFF = RF off + S2MPU deny) vs
       Tier 2 (Airplane ON = full electrical power-off of Modem/Wi-Fi/BT/Camera + S2MPU deny),
       universally keeping UFS alive (`bit 8 == 1`).
     - `silo_shield_tripwire_mask`: strictly gated on `devTrapOn == 1` (fail-closed).

Freestanding invariants:
  - 0 new C externs (reuses ONLY existing `el2_probe_read32` from `pixel_boot.S`).
  - 0 heap allocations (`UInt32` / `UInt64` / `Bool` scalars only; zero structs/tuples).
  - All constants are `abbrev`-inlined (zero uninitialized globals, no `initialize_*` required).
-/

namespace SiloShield

/-! ## 1. Narrow Fault-Immune Read Boundary (0 New C Externs) -/

@[extern "el2_probe_read32"]
opaque probeRead32 (addr : UInt64) : BaseIO UInt32

/-! ## 2. Verified Constants (All `abbrev` — Zero Uninitialized Globals) -/

-- Sentinel returned by `el2_probe_read32` on SError/abort (`pixel_boot.S:254`)
abbrev probeFaultMagic : UInt64 := 0xDEADFA17

-- Standard BLAKE3 IV & flags (matching `SiloSecretStore.lean` and official BLAKE3 spec)
abbrev b3Iv0              : UInt64 := 0x6A09E667
abbrev b3Iv1              : UInt64 := 0xBB67AE85
abbrev b3Iv2              : UInt64 := 0x3C6EF372
abbrev b3Iv3              : UInt64 := 0xA54FF53A
abbrev b3Iv4              : UInt64 := 0x510E527F
abbrev b3Iv5              : UInt64 := 0x9B05688C
abbrev b3Iv6              : UInt64 := 0x1F83D9AB
abbrev b3Iv7              : UInt64 := 0x5BE0CD19
abbrev b3Mask32           : UInt64 := 0xFFFFFFFF
abbrev b3FlagsSingle      : UInt64 := 11 -- CHUNK_START(1) | CHUNK_END(2) | ROOT(8)
abbrev b3FlagsKeyedSingle : UInt64 := 27 -- CHUNK_START(1) | CHUNK_END(2) | ROOT(8) | KEYED_HASH(16)

-- Domain-separation tags (LE ASCII)
abbrev canarySalt0   : UInt64 := 0x314E41434F4C4953 -- "SILOCAN1"
abbrev canarySalt1   : UInt64 := 0x3156444C45494853 -- "SHIELDV1"
abbrev canaryKeyMix  : UInt64 := 0x9E3779B97F4A7C15 -- golden-ratio constant
abbrev hashSalt0     : UInt64 := 0x315458544F4C4953 -- "SILOTXT1"
abbrev hashSalt1     : UInt64 := 0x3156485341484F52 -- "ROHASHV1"

-- Canary zones: 8 logical regions = 9 64-bit guard words
abbrev canaryZoneVaultLo   : UInt64 := 0
abbrev canaryZoneVaultHi   : UInt64 := 1
abbrev canaryZoneEl2Stack  : UInt64 := 2
abbrev canaryZoneWifiLo    : UInt64 := 3
abbrev canaryZoneWifiHi    : UInt64 := 4
abbrev canaryZoneModemLo   : UInt64 := 5
abbrev canaryZoneModemHi   : UInt64 := 6
abbrev canaryZoneTrustyLo  : UInt64 := 7
abbrev canaryZoneTrustyHi  : UInt64 := 8
abbrev canaryZoneCount     : UInt64 := 9

-- Tensor G4 (`zumapro` / `komodo`) S2MPU v9 bases (verified in `SiloS2mpu.lean`)
abbrev fwIdHsi1            : UInt64 := 0
abbrev fwIdHsi2            : UInt64 := 1
abbrev fwIdIspfe           : UInt64 := 2
abbrev fwIdHsi0            : UInt64 := 3
abbrev fwIdDpuf0           : UInt64 := 4
abbrev s2mpuFwCount        : UInt64 := 5

abbrev s2mpuHsi1Base       : UInt64 := 0x12090000 -- PCIe 0: Exynos 5400 5G Modem (always-on)
abbrev s2mpuHsi2Base       : UInt64 := 0x131F0000 -- UFS + PCIe 1 Wi-Fi (always-on)
abbrev s2mpuIspfeBase      : UInt64 := 0x1C140000 -- Camera ISP FE S0 (gated on pd_ispfe!)
abbrev s2mpuHsi0Base       : UInt64 := 0x11070000 -- USB-C DWC3
abbrev s2mpuDpuf0Base      : UInt64 := 0x19870000 -- Display DPU F0
abbrev pmuIspfeStatus      : UInt64 := 0x15462484 -- pd_ispfe STATUS (bit 0 == 1 ON, `SiloCameraCsis.lean`)

abbrev s2mpuRegFaultStatus : UInt64 := 0x2000
abbrev s2mpuRegFaultPaLo0  : UInt64 := 0x2004
abbrev s2mpuRegFaultPaHi0  : UInt64 := 0x2008
abbrev s2mpuRegFaultInfo0  : UInt64 := 0x2010

-- Offender bitmask (input to `isolationPlan`)
abbrev offBitHsi1Modem     : UInt64 := 1       -- 1 <<< 0
abbrev offBitHsi2Wifi      : UInt64 := 2       -- 1 <<< 1
abbrev offBitIspfeCam      : UInt64 := 4       -- 1 <<< 2
abbrev offBitHsi0Usb       : UInt64 := 8       -- 1 <<< 3
abbrev offBitDpuf0Disp     : UInt64 := 16      -- 1 <<< 4
abbrev offBitCanary        : UInt64 := 32      -- 1 <<< 5
abbrev offBitTextHash      : UInt64 := 64      -- 1 <<< 6
abbrev offBitModemChan     : UInt64 := 128     -- 1 <<< 7
abbrev offBitTripwire      : UInt64 := 256     -- 1 <<< 8
abbrev offMaskAll          : UInt64 := 0x1FF

-- Isolation action bitmask (output of `isolationPlan`)
abbrev actDenyHsi1Modem    : UInt64 := 0x00001 -- bit 0: S2MPU HSI1 DENY-ALL
abbrev actDenyHsi2Wifi     : UInt64 := 0x00002 -- bit 1: S2MPU HSI2 DENY-ALL (breach only; shared w/ UFS)
abbrev actDenyIspfeCam     : UInt64 := 0x00004 -- bit 2: S2MPU ISPFE DENY-ALL (if pd_ispfe ON)
abbrev actDenyHsi0Usb      : UInt64 := 0x00008 -- bit 3: S2MPU HSI0 DENY-ALL (skipped if devTrap==1 to allow dump)
abbrev actDenyDpuf0Disp    : UInt64 := 0x00010 -- bit 4: S2MPU DPUF0 DENY-ALL
abbrev actRailOffModem     : UInt64 := 0x00100 -- bit 8: electrical power-off Exynos 5400
abbrev actRailOffWifi      : UInt64 := 0x00200 -- bit 9: WL_REG_ON LOW + PCIE1_PERST# LOW
abbrev actRailOffBt        : UInt64 := 0x00400 -- bit 10: BT_REG_ON LOW + gpp24-3 latch
abbrev actRailOffCamera    : UInt64 := 0x00800 -- bit 11: SLG51002 + S2MPG15 + CSIS off
abbrev actVaultZeroize     : UInt64 := 0x10000 -- bit 16: vault_hard_lock_zeroize()
abbrev actAlertBanner      : UInt64 := 0x20000 -- bit 17: red SHIELD: TRIPPED! banner
abbrev actUsbForensicDump  : UInt64 := 0x40000 -- bit 18: USB-C 18d1:5110 trap-and-dump (ONLY devTrapOn == 1!)
abbrev actHaltCpu          : UInt64 := 0x80000 -- bit 19: quarantine halt on canary/.text breach (devTrapOn != 1)

-- Two-tier radio/cutoff policy bitmask (output of `tierPolicy`)
abbrev tierWifiRfOn        : UInt64 := 0x001   -- bit 0
abbrev tierCellRfOn        : UInt64 := 0x002   -- bit 1
abbrev tierWifiS2mpuDeny   : UInt64 := 0x004   -- bit 2
abbrev tierCellS2mpuDeny   : UInt64 := 0x008   -- bit 3
abbrev tierModemRailOff    : UInt64 := 0x010   -- bit 4
abbrev tierWifiRailOff     : UInt64 := 0x020   -- bit 5
abbrev tierBtRailOff       : UInt64 := 0x040   -- bit 6
abbrev tierCamRailOff      : UInt64 := 0x080   -- bit 7
abbrev tierUfsKeepAlive    : UInt64 := 0x100   -- bit 8 (always 1!)
abbrev tierShieldActive    : UInt64 := 0x200   -- bit 9

-- Verified Exynos 5400 IPC channel IDs (`SiloModemIpc.lean`, `SiloModemPktProc.lean`, `pixel_main.c`)
abbrev exynosChPdpFirst    : UInt64 := 181     -- EXYNOS_CH_EX_ID_PDP_0
abbrev exynosChPdpLast     : UInt64 := 211     -- EXYNOS_CH_EX_ID_PDP_30
abbrev exynosChBoot        : UInt64 := 241     -- EXYNOS_CH_ID_BOOT (Stage-2 UDL only)
abbrev exynosChDump        : UInt64 := 242     -- EXYNOS_CH_ID_DUMP (always DENIED)
abbrev exynosChFmt0        : UInt64 := 245     -- EXYNOS_CH_ID_FMT_0 (SIM0 SIT RCM)
abbrev exynosChFmt1        : UInt64 := 246     -- EXYNOS_CH_ID_FMT_1 (eSIM1 SIT RCM)

/-! ## 3. Scalar-Only 7-Round BLAKE3 Compression & Branchless Equality (Zero Heap Allocation) -/

@[inline]
private def rotr32 (x : UInt64) (n : UInt64) : UInt64 :=
  ((x >>> n) ||| (x <<< (32 - n))) &&& b3Mask32

@[inline]
private def rotl64 (x : UInt64) (n : UInt64) : UInt64 :=
  (x <<< n) ||| (x >>> (64 - n))

/-- Branchless constant-time 64-bit equality returning `1` if `a == b`, else `0`. -/
@[inline]
def ctEq64 (a b : UInt64) : UInt64 :=
  let diff := a ^^^ b
  let nz := (diff ||| (0 - diff)) >>> 63
  nz ^^^ 1

set_option maxRecDepth 8192 in
/-- Spec-exact scalar-only 7-round BLAKE3 single-block compression returning the low 64 bits
    (`(v0 ^ v8) | ((v1 ^ v9) << 32)`). Takes 4 × `UInt64` chaining words (`k0..k3`) and
    2 × `UInt64` message words (`w0..w1`, `m4..m15 = 0`). Zero heap allocations / zero structs. -/
private def b3CompressLo64
    (k0 k1 k2 k3 w0 w1 counter blockLen flags : UInt64) : UInt64 := Id.run do
  let m0 : UInt64 := w0 &&& b3Mask32
  let m1 : UInt64 := (w0 >>> 32) &&& b3Mask32
  let m2 : UInt64 := w1 &&& b3Mask32
  let m3 : UInt64 := (w1 >>> 32) &&& b3Mask32
  let z  : UInt64 := 0
  let mut v0  : UInt64 := k0 &&& b3Mask32
  let mut v1  : UInt64 := (k0 >>> 32) &&& b3Mask32
  let mut v2  : UInt64 := k1 &&& b3Mask32
  let mut v3  : UInt64 := (k1 >>> 32) &&& b3Mask32
  let mut v4  : UInt64 := k2 &&& b3Mask32
  let mut v5  : UInt64 := (k2 >>> 32) &&& b3Mask32
  let mut v6  : UInt64 := k3 &&& b3Mask32
  let mut v7  : UInt64 := (k3 >>> 32) &&& b3Mask32
  let mut v8  : UInt64 := b3Iv0
  let mut v9  : UInt64 := b3Iv1
  let mut v10 : UInt64 := b3Iv2
  let mut v11 : UInt64 := b3Iv3
  let mut v12 : UInt64 := counter &&& b3Mask32
  let mut v13 : UInt64 := (counter >>> 32) &&& b3Mask32
  let mut v14 : UInt64 := blockLen &&& b3Mask32
  let mut v15 : UInt64 := flags &&& b3Mask32
  -- Round 0: [0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15]
  v0 := (v0+v4+m0) &&& b3Mask32; v12 := rotr32 (v12^^^v0) 16; v8 := (v8+v12) &&& b3Mask32; v4 := rotr32 (v4^^^v8) 12; v0 := (v0+v4+m1) &&& b3Mask32; v12 := rotr32 (v12^^^v0) 8; v8 := (v8+v12) &&& b3Mask32; v4 := rotr32 (v4^^^v8) 7
  v1 := (v1+v5+m2) &&& b3Mask32; v13 := rotr32 (v13^^^v1) 16; v9 := (v9+v13) &&& b3Mask32; v5 := rotr32 (v5^^^v9) 12; v1 := (v1+v5+m3) &&& b3Mask32; v13 := rotr32 (v13^^^v1) 8; v9 := (v9+v13) &&& b3Mask32; v5 := rotr32 (v5^^^v9) 7
  v2 := (v2+v6+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v2) 16; v10 := (v10+v14) &&& b3Mask32; v6 := rotr32 (v6^^^v10) 12; v2 := (v2+v6+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v2) 8; v10 := (v10+v14) &&& b3Mask32; v6 := rotr32 (v6^^^v10) 7
  v3 := (v3+v7+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v3) 16; v11 := (v11+v15) &&& b3Mask32; v7 := rotr32 (v7^^^v11) 12; v3 := (v3+v7+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v3) 8; v11 := (v11+v15) &&& b3Mask32; v7 := rotr32 (v7^^^v11) 7
  v0 := (v0+v5+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v0) 16; v10 := (v10+v15) &&& b3Mask32; v5 := rotr32 (v5^^^v10) 12; v0 := (v0+v5+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v0) 8; v10 := (v10+v15) &&& b3Mask32; v5 := rotr32 (v5^^^v10) 7
  v1 := (v1+v6+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v1) 16; v11 := (v11+v12) &&& b3Mask32; v6 := rotr32 (v6^^^v11) 12; v1 := (v1+v6+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v1) 8; v11 := (v11+v12) &&& b3Mask32; v6 := rotr32 (v6^^^v11) 7
  v2 := (v2+v7+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v2) 16; v8 := (v8+v13) &&& b3Mask32; v7 := rotr32 (v7^^^v8) 12; v2 := (v2+v7+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v2) 8; v8 := (v8+v13) &&& b3Mask32; v7 := rotr32 (v7^^^v8) 7
  v3 := (v3+v4+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v3) 16; v9 := (v9+v14) &&& b3Mask32; v4 := rotr32 (v4^^^v9) 12; v3 := (v3+v4+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v3) 8; v9 := (v9+v14) &&& b3Mask32; v4 := rotr32 (v4^^^v9) 7
  -- Round 1: [2,6,3,10,7,0,4,13,1,11,12,5,9,14,15,8]
  v0 := (v0+v4+m2) &&& b3Mask32; v12 := rotr32 (v12^^^v0) 16; v8 := (v8+v12) &&& b3Mask32; v4 := rotr32 (v4^^^v8) 12; v0 := (v0+v4+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v0) 8; v8 := (v8+v12) &&& b3Mask32; v4 := rotr32 (v4^^^v8) 7
  v1 := (v1+v5+m3) &&& b3Mask32; v13 := rotr32 (v13^^^v1) 16; v9 := (v9+v13) &&& b3Mask32; v5 := rotr32 (v5^^^v9) 12; v1 := (v1+v5+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v1) 8; v9 := (v9+v13) &&& b3Mask32; v5 := rotr32 (v5^^^v9) 7
  v2 := (v2+v6+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v2) 16; v10 := (v10+v14) &&& b3Mask32; v6 := rotr32 (v6^^^v10) 12; v2 := (v2+v6+m0) &&& b3Mask32; v14 := rotr32 (v14^^^v2) 8; v10 := (v10+v14) &&& b3Mask32; v6 := rotr32 (v6^^^v10) 7
  v3 := (v3+v7+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v3) 16; v11 := (v11+v15) &&& b3Mask32; v7 := rotr32 (v7^^^v11) 12; v3 := (v3+v7+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v3) 8; v11 := (v11+v15) &&& b3Mask32; v7 := rotr32 (v7^^^v11) 7
  v0 := (v0+v5+m1) &&& b3Mask32; v15 := rotr32 (v15^^^v0) 16; v10 := (v10+v15) &&& b3Mask32; v5 := rotr32 (v5^^^v10) 12; v0 := (v0+v5+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v0) 8; v10 := (v10+v15) &&& b3Mask32; v5 := rotr32 (v5^^^v10) 7
  v1 := (v1+v6+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v1) 16; v11 := (v11+v12) &&& b3Mask32; v6 := rotr32 (v6^^^v11) 12; v1 := (v1+v6+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v1) 8; v11 := (v11+v12) &&& b3Mask32; v6 := rotr32 (v6^^^v11) 7
  v2 := (v2+v7+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v2) 16; v8 := (v8+v13) &&& b3Mask32; v7 := rotr32 (v7^^^v8) 12; v2 := (v2+v7+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v2) 8; v8 := (v8+v13) &&& b3Mask32; v7 := rotr32 (v7^^^v8) 7
  v3 := (v3+v4+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v3) 16; v9 := (v9+v14) &&& b3Mask32; v4 := rotr32 (v4^^^v9) 12; v3 := (v3+v4+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v3) 8; v9 := (v9+v14) &&& b3Mask32; v4 := rotr32 (v4^^^v9) 7
  -- Round 2: [3,4,10,12,13,2,7,14,6,5,9,0,11,15,8,1]
  v0 := (v0+v4+m3) &&& b3Mask32; v12 := rotr32 (v12^^^v0) 16; v8 := (v8+v12) &&& b3Mask32; v4 := rotr32 (v4^^^v8) 12; v0 := (v0+v4+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v0) 8; v8 := (v8+v12) &&& b3Mask32; v4 := rotr32 (v4^^^v8) 7
  v1 := (v1+v5+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v1) 16; v9 := (v9+v13) &&& b3Mask32; v5 := rotr32 (v5^^^v9) 12; v1 := (v1+v5+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v1) 8; v9 := (v9+v13) &&& b3Mask32; v5 := rotr32 (v5^^^v9) 7
  v2 := (v2+v6+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v2) 16; v10 := (v10+v14) &&& b3Mask32; v6 := rotr32 (v6^^^v10) 12; v2 := (v2+v6+m2) &&& b3Mask32; v14 := rotr32 (v14^^^v2) 8; v10 := (v10+v14) &&& b3Mask32; v6 := rotr32 (v6^^^v10) 7
  v3 := (v3+v7+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v3) 16; v11 := (v11+v15) &&& b3Mask32; v7 := rotr32 (v7^^^v11) 12; v3 := (v3+v7+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v3) 8; v11 := (v11+v15) &&& b3Mask32; v7 := rotr32 (v7^^^v11) 7
  v0 := (v0+v5+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v0) 16; v10 := (v10+v15) &&& b3Mask32; v5 := rotr32 (v5^^^v10) 12; v0 := (v0+v5+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v0) 8; v10 := (v10+v15) &&& b3Mask32; v5 := rotr32 (v5^^^v10) 7
  v1 := (v1+v6+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v1) 16; v11 := (v11+v12) &&& b3Mask32; v6 := rotr32 (v6^^^v11) 12; v1 := (v1+v6+m0) &&& b3Mask32; v12 := rotr32 (v12^^^v1) 8; v11 := (v11+v12) &&& b3Mask32; v6 := rotr32 (v6^^^v11) 7
  v2 := (v2+v7+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v2) 16; v8 := (v8+v13) &&& b3Mask32; v7 := rotr32 (v7^^^v8) 12; v2 := (v2+v7+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v2) 8; v8 := (v8+v13) &&& b3Mask32; v7 := rotr32 (v7^^^v8) 7
  v3 := (v3+v4+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v3) 16; v9 := (v9+v14) &&& b3Mask32; v4 := rotr32 (v4^^^v9) 12; v3 := (v3+v4+m1) &&& b3Mask32; v14 := rotr32 (v14^^^v3) 8; v9 := (v9+v14) &&& b3Mask32; v4 := rotr32 (v4^^^v9) 7
  -- Round 3: [10,7,12,9,14,3,13,15,4,0,11,2,5,8,1,6]
  v0 := (v0+v4+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v0) 16; v8 := (v8+v12) &&& b3Mask32; v4 := rotr32 (v4^^^v8) 12; v0 := (v0+v4+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v0) 8; v8 := (v8+v12) &&& b3Mask32; v4 := rotr32 (v4^^^v8) 7
  v1 := (v1+v5+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v1) 16; v9 := (v9+v13) &&& b3Mask32; v5 := rotr32 (v5^^^v9) 12; v1 := (v1+v5+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v1) 8; v9 := (v9+v13) &&& b3Mask32; v5 := rotr32 (v5^^^v9) 7
  v2 := (v2+v6+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v2) 16; v10 := (v10+v14) &&& b3Mask32; v6 := rotr32 (v6^^^v10) 12; v2 := (v2+v6+m3) &&& b3Mask32; v14 := rotr32 (v14^^^v2) 8; v10 := (v10+v14) &&& b3Mask32; v6 := rotr32 (v6^^^v10) 7
  v3 := (v3+v7+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v3) 16; v11 := (v11+v15) &&& b3Mask32; v7 := rotr32 (v7^^^v11) 12; v3 := (v3+v7+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v3) 8; v11 := (v11+v15) &&& b3Mask32; v7 := rotr32 (v7^^^v11) 7
  v0 := (v0+v5+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v0) 16; v10 := (v10+v15) &&& b3Mask32; v5 := rotr32 (v5^^^v10) 12; v0 := (v0+v5+m0) &&& b3Mask32; v15 := rotr32 (v15^^^v0) 8; v10 := (v10+v15) &&& b3Mask32; v5 := rotr32 (v5^^^v10) 7
  v1 := (v1+v6+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v1) 16; v11 := (v11+v12) &&& b3Mask32; v6 := rotr32 (v6^^^v11) 12; v1 := (v1+v6+m2) &&& b3Mask32; v12 := rotr32 (v12^^^v1) 8; v11 := (v11+v12) &&& b3Mask32; v6 := rotr32 (v6^^^v11) 7
  v2 := (v2+v7+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v2) 16; v8 := (v8+v13) &&& b3Mask32; v7 := rotr32 (v7^^^v8) 12; v2 := (v2+v7+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v2) 8; v8 := (v8+v13) &&& b3Mask32; v7 := rotr32 (v7^^^v8) 7
  v3 := (v3+v4+m1) &&& b3Mask32; v14 := rotr32 (v14^^^v3) 16; v9 := (v9+v14) &&& b3Mask32; v4 := rotr32 (v4^^^v9) 12; v3 := (v3+v4+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v3) 8; v9 := (v9+v14) &&& b3Mask32; v4 := rotr32 (v4^^^v9) 7
  -- Round 4: [12,13,9,11,15,10,14,8,7,2,5,3,0,1,6,4]
  v0 := (v0+v4+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v0) 16; v8 := (v8+v12) &&& b3Mask32; v4 := rotr32 (v4^^^v8) 12; v0 := (v0+v4+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v0) 8; v8 := (v8+v12) &&& b3Mask32; v4 := rotr32 (v4^^^v8) 7
  v1 := (v1+v5+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v1) 16; v9 := (v9+v13) &&& b3Mask32; v5 := rotr32 (v5^^^v9) 12; v1 := (v1+v5+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v1) 8; v9 := (v9+v13) &&& b3Mask32; v5 := rotr32 (v5^^^v9) 7
  v2 := (v2+v6+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v2) 16; v10 := (v10+v14) &&& b3Mask32; v6 := rotr32 (v6^^^v10) 12; v2 := (v2+v6+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v2) 8; v10 := (v10+v14) &&& b3Mask32; v6 := rotr32 (v6^^^v10) 7
  v3 := (v3+v7+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v3) 16; v11 := (v11+v15) &&& b3Mask32; v7 := rotr32 (v7^^^v11) 12; v3 := (v3+v7+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v3) 8; v11 := (v11+v15) &&& b3Mask32; v7 := rotr32 (v7^^^v11) 7
  v0 := (v0+v5+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v0) 16; v10 := (v10+v15) &&& b3Mask32; v5 := rotr32 (v5^^^v10) 12; v0 := (v0+v5+m2) &&& b3Mask32; v15 := rotr32 (v15^^^v0) 8; v10 := (v10+v15) &&& b3Mask32; v5 := rotr32 (v5^^^v10) 7
  v1 := (v1+v6+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v1) 16; v11 := (v11+v12) &&& b3Mask32; v6 := rotr32 (v6^^^v11) 12; v1 := (v1+v6+m3) &&& b3Mask32; v12 := rotr32 (v12^^^v1) 8; v11 := (v11+v12) &&& b3Mask32; v6 := rotr32 (v6^^^v11) 7
  v2 := (v2+v7+m0) &&& b3Mask32; v13 := rotr32 (v13^^^v2) 16; v8 := (v8+v13) &&& b3Mask32; v7 := rotr32 (v7^^^v8) 12; v2 := (v2+v7+m1) &&& b3Mask32; v13 := rotr32 (v13^^^v2) 8; v8 := (v8+v13) &&& b3Mask32; v7 := rotr32 (v7^^^v8) 7
  v3 := (v3+v4+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v3) 16; v9 := (v9+v14) &&& b3Mask32; v4 := rotr32 (v4^^^v9) 12; v3 := (v3+v4+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v3) 8; v9 := (v9+v14) &&& b3Mask32; v4 := rotr32 (v4^^^v9) 7
  -- Round 5: [9,14,11,5,8,12,15,1,13,3,0,10,2,6,4,7]
  v0 := (v0+v4+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v0) 16; v8 := (v8+v12) &&& b3Mask32; v4 := rotr32 (v4^^^v8) 12; v0 := (v0+v4+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v0) 8; v8 := (v8+v12) &&& b3Mask32; v4 := rotr32 (v4^^^v8) 7
  v1 := (v1+v5+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v1) 16; v9 := (v9+v13) &&& b3Mask32; v5 := rotr32 (v5^^^v9) 12; v1 := (v1+v5+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v1) 8; v9 := (v9+v13) &&& b3Mask32; v5 := rotr32 (v5^^^v9) 7
  v2 := (v2+v6+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v2) 16; v10 := (v10+v14) &&& b3Mask32; v6 := rotr32 (v6^^^v10) 12; v2 := (v2+v6+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v2) 8; v10 := (v10+v14) &&& b3Mask32; v6 := rotr32 (v6^^^v10) 7
  v3 := (v3+v7+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v3) 16; v11 := (v11+v15) &&& b3Mask32; v7 := rotr32 (v7^^^v11) 12; v3 := (v3+v7+m1) &&& b3Mask32; v15 := rotr32 (v15^^^v3) 8; v11 := (v11+v15) &&& b3Mask32; v7 := rotr32 (v7^^^v11) 7
  v0 := (v0+v5+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v0) 16; v10 := (v10+v15) &&& b3Mask32; v5 := rotr32 (v5^^^v10) 12; v0 := (v0+v5+m3) &&& b3Mask32; v15 := rotr32 (v15^^^v0) 8; v10 := (v10+v15) &&& b3Mask32; v5 := rotr32 (v5^^^v10) 7
  v1 := (v1+v6+m0) &&& b3Mask32; v12 := rotr32 (v12^^^v1) 16; v11 := (v11+v12) &&& b3Mask32; v6 := rotr32 (v6^^^v11) 12; v1 := (v1+v6+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v1) 8; v11 := (v11+v12) &&& b3Mask32; v6 := rotr32 (v6^^^v11) 7
  v2 := (v2+v7+m2) &&& b3Mask32; v13 := rotr32 (v13^^^v2) 16; v8 := (v8+v13) &&& b3Mask32; v7 := rotr32 (v7^^^v8) 12; v2 := (v2+v7+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v2) 8; v8 := (v8+v13) &&& b3Mask32; v7 := rotr32 (v7^^^v8) 7
  v3 := (v3+v4+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v3) 16; v9 := (v9+v14) &&& b3Mask32; v4 := rotr32 (v4^^^v9) 12; v3 := (v3+v4+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v3) 8; v9 := (v9+v14) &&& b3Mask32; v4 := rotr32 (v4^^^v9) 7
  -- Round 6: [11,15,5,0,1,9,8,6,14,10,2,12,3,4,7,13]
  v0 := (v0+v4+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v0) 16; v8 := (v8+v12) &&& b3Mask32; v4 := rotr32 (v4^^^v8) 12; v0 := (v0+v4+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v0) 8; v8 := (v8+v12) &&& b3Mask32; v4 := rotr32 (v4^^^v8) 7
  v1 := (v1+v5+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v1) 16; v9 := (v9+v13) &&& b3Mask32; v5 := rotr32 (v5^^^v9) 12; v1 := (v1+v5+m0) &&& b3Mask32; v13 := rotr32 (v13^^^v1) 8; v9 := (v9+v13) &&& b3Mask32; v5 := rotr32 (v5^^^v9) 7
  v2 := (v2+v6+m1) &&& b3Mask32; v14 := rotr32 (v14^^^v2) 16; v10 := (v10+v14) &&& b3Mask32; v6 := rotr32 (v6^^^v10) 12; v2 := (v2+v6+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v2) 8; v10 := (v10+v14) &&& b3Mask32; v6 := rotr32 (v6^^^v10) 7
  v3 := (v3+v7+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v3) 16; v11 := (v11+v15) &&& b3Mask32; v7 := rotr32 (v7^^^v11) 12; v3 := (v3+v7+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v3) 8; v11 := (v11+v15) &&& b3Mask32; v7 := rotr32 (v7^^^v11) 7
  v0 := (v0+v5+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v0) 16; v10 := (v10+v15) &&& b3Mask32; v5 := rotr32 (v5^^^v10) 12; v0 := (v0+v5+z)  &&& b3Mask32; v15 := rotr32 (v15^^^v0) 8; v10 := (v10+v15) &&& b3Mask32; v5 := rotr32 (v5^^^v10) 7
  v1 := (v1+v6+m2) &&& b3Mask32; v12 := rotr32 (v12^^^v1) 16; v11 := (v11+v12) &&& b3Mask32; v6 := rotr32 (v6^^^v11) 12; v1 := (v1+v6+z)  &&& b3Mask32; v12 := rotr32 (v12^^^v1) 8; v11 := (v11+v12) &&& b3Mask32; v6 := rotr32 (v6^^^v11) 7
  v2 := (v2+v7+m3) &&& b3Mask32; v13 := rotr32 (v13^^^v2) 16; v8 := (v8+v13) &&& b3Mask32; v7 := rotr32 (v7^^^v8) 12; v2 := (v2+v7+z)  &&& b3Mask32; v13 := rotr32 (v13^^^v2) 8; v8 := (v8+v13) &&& b3Mask32; v7 := rotr32 (v7^^^v8) 7
  v3 := (v3+v4+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v3) 16; v9 := (v9+v14) &&& b3Mask32; v4 := rotr32 (v4^^^v9) 12; v3 := (v3+v4+z)  &&& b3Mask32; v14 := rotr32 (v14^^^v3) 8; v9 := (v9+v14) &&& b3Mask32; v4 := rotr32 (v4^^^v9) 7
  let lo := (v0 ^^^ v8) &&& b3Mask32
  let hi := (v1 ^^^ v9) &&& b3Mask32
  return lo ||| (hi <<< 32)

/-! ## 4. Pure Core Functions (Shared Between Kernel Proofs & C Exports) -/

/-- Boot-seeded randomized 64-bit memory canary for guard slot `zoneId ∈ 0..8`. -/
def canaryExpected (bootSeed zoneId : UInt64) : UInt64 :=
  b3CompressLo64
    bootSeed (rotl64 bootSeed 17 ^^^ canaryKeyMix) canarySalt0 canarySalt1
    zoneId canarySalt0 zoneId 16 b3FlagsKeyedSingle

/-- Branchless constant-time canary verifier (`true` iff `observed` equals expected canary). -/
@[inline]
def canaryVerify (bootSeed zoneId observed : UInt64) : UInt64 :=
  ctEq64 observed (canaryExpected bootSeed zoneId)

/-- Initial state for incremental `.text` / read-only policy hashing. -/
def hashInit (bootSeed : UInt64) : UInt64 :=
  b3CompressLo64
    bootSeed (bootSeed ^^^ hashSalt0) hashSalt0 hashSalt1
    hashSalt1 0 0 8 b3FlagsKeyedSingle

/-- One incremental keyed BLAKE3 integrity step folding `word` at position `idx` into `state`. -/
def hashStep (state word idx : UInt64) : UInt64 :=
  b3CompressLo64
    state (rotl64 state 17 ^^^ canaryKeyMix) hashSalt0 hashSalt1
    word idx idx 16 b3FlagsKeyedSingle

/-- Branchless constant-time integrity hash verifier (`1` iff match, `0` iff mismatch). -/
@[inline]
def hashVerify (computed expected : UInt64) : UInt64 :=
  ctEq64 computed expected

/-- Maps S2MPU firewall ID `0..4` to its verified Tensor G4 MMIO base address (or `0` if invalid). -/
def fwBase (fwId : UInt64) : UInt64 :=
  if fwId == fwIdHsi1 then s2mpuHsi1Base
  else if fwId == fwIdHsi2 then s2mpuHsi2Base
  else if fwId == fwIdIspfe then s2mpuIspfeBase
  else if fwId == fwIdHsi0 then s2mpuHsi0Base
  else if fwId == fwIdDpuf0 then s2mpuDpuf0Base
  else 0

/-- Returns lowest set VID index `0..7` in `REG_NS_FAULT_STATUS & 0xFF`, or `8` if none. -/
def firstSetVid (fstat : UInt64) : UInt64 :=
  let b := fstat &&& 0xFF
  if (b &&& 0x01) != 0 then 0
  else if (b &&& 0x02) != 0 then 1
  else if (b &&& 0x04) != 0 then 2
  else if (b &&& 0x08) != 0 then 3
  else if (b &&& 0x10) != 0 then 4
  else if (b &&& 0x20) != 0 then 5
  else if (b &&& 0x40) != 0 then 6
  else if (b &&& 0x80) != 0 then 7
  else 8

/-- On-demand Tripwire Self-Test offender mask: **fail-closed strictly on `devTrapOn == 1`**. -/
@[inline]
def tripwireMask (devTrapOn : UInt64) : UInt64 :=
  if devTrapOn == 1 then offBitTripwire else 0

/-- Deterministic auto-isolate planner mapping `(offenderMask, lockdownOn, devTrapOn)` to an
    action bitmask:
    - `lockdownOn != 0` is **fail-secure** (any nonzero value enables auto-isolation).
    - `devTrapOn == 1` is **fail-closed** (USB-C forensic trap-and-dump & tripwire require exact `1`).
    - When `offBitHsi0Usb` fires with `devTrapOn == 1`, `actDenyHsi0Usb` is deferred so the
      forensic dump can flush over USB-C (`18d1:5110`) before host-side quarantine.
    - When `offBitTripwire` fires (only possible when `devTrapOn == 1`), emits non-destructive
      `actAlertBanner | actUsbForensicDump`. -/
def isolationPlan (offenderMask lockdownOn devTrapOn : UInt64) : UInt64 :=
  let devOk := devTrapOn == 1
  let m0 := offenderMask &&& offMaskAll
  let m := if devOk then m0 else m0 &&& (offBitTripwire ^^^ 0xFFFFFFFFFFFFFFFF)
  if m == 0 then 0
  else if lockdownOn == 0 then
    actAlertBanner ||| (if devOk then actUsbForensicDump else 0)
  else
    let allRails := actRailOffModem ||| actRailOffWifi ||| actRailOffBt ||| actRailOffCamera
    let denyUsbIfNoDev := if devOk then 0 else actDenyHsi0Usb
    let a0 : UInt64 := actAlertBanner ||| (if devOk then actUsbForensicDump else 0)
    let a1 := if (m &&& (offBitHsi1Modem ||| offBitModemChan)) != 0 then
                a0 ||| actDenyHsi1Modem ||| actRailOffModem ||| actVaultZeroize
              else a0
    let a2 := if (m &&& offBitHsi2Wifi) != 0 then
                a1 ||| actDenyHsi2Wifi ||| actRailOffWifi ||| actRailOffBt ||| actVaultZeroize
              else a1
    let a3 := if (m &&& offBitIspfeCam) != 0 then
                a2 ||| actDenyIspfeCam ||| actRailOffCamera ||| actVaultZeroize
              else a2
    let a4 := if (m &&& offBitHsi0Usb) != 0 then
                a3 ||| denyUsbIfNoDev ||| allRails ||| actVaultZeroize
              else a3
    let a5 := if (m &&& offBitDpuf0Disp) != 0 then
                a4 ||| actDenyDpuf0Disp ||| allRails ||| actVaultZeroize
              else a4
    if (m &&& (offBitCanary ||| offBitTextHash)) != 0 then
      let allFw := actDenyHsi1Modem ||| actDenyHsi2Wifi ||| actDenyIspfeCam |||
                   actDenyDpuf0Disp ||| denyUsbIfNoDev
      let halt := if devOk then 0 else actHaltCpu
      a5 ||| allFw ||| allRails ||| actVaultZeroize ||| halt
    else a5

/-- Strict default-deny Modem IPC channel policy:
    - Allows ONLY verified `EXYNOS_CH_ID_FMT_0 (245)`, `FMT_1 (246)`, `BOOT (241)` (iff `bootMode != 0`),
      and `EXYNOS_CH_EX_ID_PDP_0..30 (181..211)` (iff `dataAllowed != 0`).
    - Explicitly blocks `EXYNOS_CH_ID_DUMP (242)` and every DM / DBGCORE / CPLOG / unlisted channel. -/
def modemChanAllowed (chId bootMode dataAllowed : UInt64) : UInt64 :=
  if chId == exynosChFmt0 || chId == exynosChFmt1 then 1
  else if chId == exynosChBoot && bootMode != 0 then 1
  else if chId >= exynosChPdpFirst && chId <= exynosChPdpLast && dataAllowed != 0 then 1
  else 0

/-- BT hard-off policy: returns `1` (keep BT powered OFF) whenever Airplane or Lockdown is ON. -/
@[inline]
def btHardOff (airplaneOn lockdownOn : UInt64) : UInt64 :=
  if airplaneOn != 0 || lockdownOn != 0 then 1 else 0

/-- Returns `1` iff Bluetooth may be enabled (`airplaneOn == 0 && lockdownOn == 0 && btUserEn != 0`). -/
@[inline]
def btAllowed (airplaneOn lockdownOn btUserEn : UInt64) : UInt64 :=
  if airplaneOn == 0 && lockdownOn == 0 && btUserEn != 0 then 1 else 0

/-- Two-tier radio/hardware cutoff planner:
    - Tier 1 (`airplaneOn == 0`): normal Wi-Fi/Cell OFF disables RF and asserts S2MPU deny
      (keeps modem/Wi-Fi rails ready for fast re-enable).
    - Tier 2 (`airplaneOn != 0`): full electrical power-off of Modem, Wi-Fi, BT, and Camera +
      S2MPU deny, universally keeping UFS alive (`tierUfsKeepAlive = 0x100`). -/
def tierPolicy (airplaneOn lockdownOn wifiEn cellEn : UInt64) : UInt64 :=
  let ap := airplaneOn != 0
  let ld := lockdownOn != 0
  let wifiOn := !ap && (wifiEn != 0)
  let cellOn := !ap && (cellEn != 0)
  (if wifiOn then tierWifiRfOn else tierWifiS2mpuDeny) |||
  (if cellOn then tierCellRfOn else tierCellS2mpuDeny) |||
  (if ap then tierModemRailOff ||| tierWifiRailOff ||| tierCamRailOff else 0) |||
  (if ap || ld then tierBtRailOff else 0) |||
  tierUfsKeepAlive |||
  (if ld then tierShieldActive else 0)

/-! ## 5. Hardware & Memory Polling Helpers (Reuses `el2_probe_read32` Only) -/

/-- Reads `REG_NS_FAULT_STATUS` via `el2_probe_read32`.
    Returns `(isProbeErr << 32) | (fstat & 0xFF)`. -/
private def probeFwFaultStatus (base : UInt64) : BaseIO UInt64 := do
  let raw ← probeRead32 (base + s2mpuRegFaultStatus)
  let r := raw.toUInt64
  if r == probeFaultMagic then return (1 : UInt64) <<< 32
  else return r &&& 0xFF

private def probeFwFaultInfo (base vid : UInt64) : BaseIO UInt64 := do
  let off := s2mpuRegFaultInfo0 + ((vid &&& 7) <<< 5)
  let raw ← probeRead32 (base + off)
  let r := raw.toUInt64
  if r == probeFaultMagic then return 0
  else return r &&& b3Mask32

private def checkPdIspfeOn : BaseIO Bool := do
  let st ← probeRead32 pmuIspfeStatus
  let s := st.toUInt64
  return (s != probeFaultMagic) && ((s &&& 1) != 0)

private partial def hashChunkLoop (state addr idx rem : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return state
  let w ← probeRead32 addr
  let next := hashStep state w.toUInt64 idx
  hashChunkLoop next (addr + 4) (idx + 1) (rem - 1)

/-! ## 6. Public Exported C ABI (0 New C Externs, Zero Heap Allocations) -/

@[export silo_shield_canary_zone_count]
def exportCanaryZoneCount : BaseIO UInt32 :=
  return canaryZoneCount.toUInt32

@[export silo_shield_canary_expected]
def exportCanaryExpected (bootSeed : UInt64) (zoneId : UInt32) : UInt64 :=
  canaryExpected bootSeed zoneId.toUInt64

@[export silo_shield_canary_verify]
def exportCanaryVerify (bootSeed : UInt64) (zoneId : UInt32) (observed : UInt64) : UInt32 :=
  (canaryVerify bootSeed zoneId.toUInt64 observed).toUInt32

/-- Fault-safe live canary read & constant-time verify at 4-byte aligned `addr`.
    Returns `1` if intact, `0` if corrupted, unaligned, or read fault (`0xDEADFA17`). -/
@[export silo_shield_canary_check_addr]
def exportCanaryCheckAddr (bootSeed : UInt64) (zoneId : UInt32) (addr : UInt64) : BaseIO UInt32 := do
  if (addr &&& 3) != 0 || addr == 0 then return 0
  let lo ← probeRead32 addr
  let hi ← probeRead32 (addr + 4)
  if lo.toUInt64 == probeFaultMagic && hi.toUInt64 == probeFaultMagic then return 0
  let obs := lo.toUInt64 ||| (hi.toUInt64 <<< 32)
  return (canaryVerify bootSeed zoneId.toUInt64 obs).toUInt32

@[export silo_shield_fw_base]
def exportFwBase (fwId : UInt32) : UInt64 :=
  fwBase fwId.toUInt64

@[export silo_shield_first_set_vid]
def exportFirstSetVid (fstat : UInt32) : UInt32 :=
  (firstSetVid fstat.toUInt64).toUInt32

/-- Continuous non-destructive fault poll across all 5 Tensor G4 S2MPU v9 firewalls.
    (`ISPFE @ 0x1C140000` is strictly guarded on `pd_ispfe` STATUS `0x15462484` bit 0 == 1.)
    Returns packed `UInt64`:
      - `[4:0]`   = `faultFwMask` (0=HSI1, 1=HSI2, 2=ISPFE, 3=HSI0, 4=DPUF0)
      - `[10:8]`  = `firstFwId` (0..4, or 7 if none)
      - `[11]`    = `hasFault` (1 if any firewall reports a pending VID fault)
      - `[14:12]` = `firstVid` (0..7 of lowest pending VID on `firstFwId`, else 0)
      - `[15]`    = `ispfeOn` (1 if `pd_ispfe` was powered ON during this poll)
      - `[23:16]` = `firstVidBitmap` (`REG_NS_FAULT_STATUS & 0xFF` of `firstFwId`)
      - `[28:24]` = `probeErrMask` (5-bit bitmap of `0xDEADFA17` read errors)
      - `[63:32]` = `firstFaultInfo` (`REG_NS_FAULT_INFO(firstVid)` of `firstFwId`). -/
@[export silo_shield_poll_all_s2mpu]
def exportPollAllS2mpu : BaseIO UInt64 := do
  let ispfeOn ← checkPdIspfeOn
  let r0 ← probeFwFaultStatus s2mpuHsi1Base
  let r1 ← probeFwFaultStatus s2mpuHsi2Base
  let r2 ← if ispfeOn then probeFwFaultStatus s2mpuIspfeBase else pure 0
  let r3 ← probeFwFaultStatus s2mpuHsi0Base
  let r4 ← probeFwFaultStatus s2mpuDpuf0Base
  let f0 := r0 &&& 0xFF; let e0 := (r0 >>> 32) &&& 1
  let f1 := r1 &&& 0xFF; let e1 := (r1 >>> 32) &&& 1
  let f2 := r2 &&& 0xFF; let e2 := (r2 >>> 32) &&& 1
  let f3 := r3 &&& 0xFF; let e3 := (r3 >>> 32) &&& 1
  let f4 := r4 &&& 0xFF; let e4 := (r4 >>> 32) &&& 1
  let fwMask :=
    (if f0 != 0 then (1 : UInt64) else 0) |||
    (if f1 != 0 then 2 else 0) |||
    (if f2 != 0 then 4 else 0) |||
    (if f3 != 0 then 8 else 0) |||
    (if f4 != 0 then 16 else 0)
  let errMask := e0 ||| (e1 <<< 1) ||| (e2 <<< 2) ||| (e3 <<< 3) ||| (e4 <<< 4)
  let ispfeBit : UInt64 := if ispfeOn then (1 : UInt64) <<< 15 else 0
  if fwMask == 0 then
    return ((7 : UInt64) <<< 8) ||| ispfeBit ||| (errMask <<< 24)
  let firstFw :=
    if f0 != 0 then fwIdHsi1
    else if f1 != 0 then fwIdHsi2
    else if f2 != 0 then fwIdIspfe
    else if f3 != 0 then fwIdHsi0
    else fwIdDpuf0
  let firstBm :=
    if f0 != 0 then f0
    else if f1 != 0 then f1
    else if f2 != 0 then f2
    else if f3 != 0 then f3
    else f4
  let firstVid := firstSetVid firstBm
  let finfo ← probeFwFaultInfo (fwBase firstFw) firstVid
  return fwMask |||
         (firstFw <<< 8) |||
         ((1 : UInt64) <<< 11) |||
         ((firstVid &&& 7) <<< 12) |||
         ispfeBit |||
         (firstBm <<< 16) |||
         (errMask <<< 24) |||
         (finfo <<< 32)

/-- Fault-safe read of latched 64-bit `FAULT_PA` for `(fwId, vid)`.
    Returns `(1 << 63) | faultPa` if valid pending fault, or `0` if none / `pd_ispfe` off / fault. -/
@[export silo_shield_read_fault_pa]
def exportReadFaultPa (fwId vid : UInt32) : BaseIO UInt64 := do
  let id := fwId.toUInt64
  let base := fwBase id
  if base == 0 then return 0
  if id == fwIdIspfe then
    let on ← checkPdIspfeOn
    if !on then return 0
  let v := vid.toUInt64 &&& 7
  let fstat ← probeRead32 (base + s2mpuRegFaultStatus)
  let fs := fstat.toUInt64
  if fs == probeFaultMagic || (fs &&& ((1 : UInt64) <<< v)) == 0 then return 0
  let lo ← probeRead32 (base + s2mpuRegFaultPaLo0 + (v <<< 5))
  let hi ← probeRead32 (base + s2mpuRegFaultPaHi0 + (v <<< 5))
  if lo.toUInt64 == probeFaultMagic && hi.toUInt64 == probeFaultMagic then return 0
  let pa := lo.toUInt64 ||| (hi.toUInt64 <<< 32)
  return ((1 : UInt64) <<< 63) ||| (pa &&& 0x7FFFFFFFFFFFFFFF)

@[export silo_shield_hash_init]
def exportHashInit (bootSeed : UInt64) : UInt64 :=
  hashInit bootSeed

@[export silo_shield_hash_step]
def exportHashStep (state word : UInt64) (idx : UInt32) : UInt64 :=
  hashStep state word idx.toUInt64

/-- Incremental chunk hasher reading `wordCount` 32-bit words via `el2_probe_read32`
    starting at `baseAddr + (startWord * 4)`. Returns updated 64-bit integrity state. -/
@[export silo_shield_hash_chunk]
def exportHashChunk (state baseAddr : UInt64) (startWord wordCount : UInt32) : BaseIO UInt64 := do
  if (baseAddr &&& 3) != 0 || baseAddr == 0 || wordCount == 0 then return state
  let sw := startWord.toUInt64
  hashChunkLoop state (baseAddr + (sw <<< 2)) sw wordCount.toUInt64

@[export silo_shield_hash_verify]
def exportHashVerify (computed expected : UInt64) : UInt32 :=
  (hashVerify computed expected).toUInt32

@[export silo_shield_isolation_plan]
def exportIsolationPlan (offenderMask lockdownOn devTrapOn : UInt32) : UInt32 :=
  (isolationPlan offenderMask.toUInt64 lockdownOn.toUInt64 devTrapOn.toUInt64).toUInt32

@[export silo_shield_modem_chan_allowed]
def exportModemChanAllowed (chId bootMode dataAllowed : UInt32) : UInt32 :=
  (modemChanAllowed chId.toUInt64 bootMode.toUInt64 dataAllowed.toUInt64).toUInt32

@[export silo_shield_bt_allowed]
def exportBtAllowed (airplaneOn lockdownOn btUserEn : UInt32) : UInt32 :=
  (btAllowed airplaneOn.toUInt64 lockdownOn.toUInt64 btUserEn.toUInt64).toUInt32

@[export silo_shield_bt_hard_off]
def exportBtHardOff (airplaneOn lockdownOn : UInt32) : UInt32 :=
  (btHardOff airplaneOn.toUInt64 lockdownOn.toUInt64).toUInt32

@[export silo_shield_tier_policy]
def exportTierPolicy (airplaneOn lockdownOn wifiEn cellEn : UInt32) : UInt32 :=
  (tierPolicy airplaneOn.toUInt64 lockdownOn.toUInt64 wifiEn.toUInt64 cellEn.toUInt64).toUInt32

@[export silo_shield_tripwire_mask]
def exportTripwireMask (devTrapOn : UInt32) : UInt32 :=
  (tripwireMask devTrapOn.toUInt64).toUInt32

/-! ## 7. Kernel-Checked Proofs (`by decide` + Universal Theorems) -/

/-- Universal theorem: UFS keep-alive (`tierUfsKeepAlive = 0x100`) is unconditionally preserved
    across all Airplane, Lockdown, Wi-Fi, and Cellular states. -/
theorem tier_policy_always_keeps_ufs_alive (ap ld wf cl : UInt64) :
    (tierPolicy ap ld wf cl &&& tierUfsKeepAlive) = tierUfsKeepAlive := by
  unfold tierPolicy
  by_cases h1 : ap != 0 <;> by_cases h2 : ld != 0 <;>
    by_cases h3 : wf != 0 <;> by_cases h4 : cl != 0 <;>
    simp [h1, h2, h3, h4] <;> decide

/-- Universal theorem: Tripwire Self-Test mask is strictly `0` unless `devTrapOn == 1`. -/
theorem tripwire_mask_zero_unless_dev_trap_one (d : UInt64) (h : d ≠ 1) :
    tripwireMask d = 0 := by
  unfold tripwireMask
  have hb : (d == 1) = false := by simp [h]
  simp [hb]

set_option maxRecDepth 262144 in
/-- Kernel-checked proof: 7-round BLAKE3 matches official empty-input vector
    (`af1349b9f5f9a1a6...` LE = `0xA6A1F9F5B94913AF`), and all 9 canary guard slots
    are pairwise distinct, non-zero, non-all-ones, and reject 1-bit flips. -/
theorem shield_blake3_and_canary_proofs :
    let stdK0 := b3Iv0 ||| (b3Iv1 <<< 32)
    let stdK1 := b3Iv2 ||| (b3Iv3 <<< 32)
    let stdK2 := b3Iv4 ||| (b3Iv5 <<< 32)
    let stdK3 := b3Iv6 ||| (b3Iv7 <<< 32)
    let seed  := (0x51A05EEDDEADBEEF : UInt64)
    (b3CompressLo64 stdK0 stdK1 stdK2 stdK3 0 0 0 0 b3FlagsSingle = 0xA6A1F9F5B94913AF) ∧
    (∀ i : Fin 9,
      let c := canaryExpected seed (UInt64.ofNat i.val)
      c != 0 && c != 0xFFFFFFFFFFFFFFFF &&
      canaryVerify seed (UInt64.ofNat i.val) c == 1 &&
      canaryVerify seed (UInt64.ofNat i.val) (c ^^^ 1) == 0 &&
      canaryVerify seed (UInt64.ofNat i.val) (c ^^^ ((1 : UInt64) <<< 63)) == 0) ∧
    (∀ i j : Fin 9, i ≠ j →
      canaryExpected seed (UInt64.ofNat i.val) != canaryExpected seed (UInt64.ofNat j.val)) ∧
    (canaryExpected seed 0 != canaryExpected (seed ^^^ 1) 0) := by
  decide

set_option maxRecDepth 262144 in
/-- Kernel-checked incremental `.text` hash sensitivity and constant-time verify proofs. -/
theorem shield_hash_step_sensitivity_proofs :
    let s0 := hashInit 0x123456789ABCDEF0
    let a  := hashStep (hashStep s0 0xD503201F 0) 0xD65F03C0 1
    let b  := hashStep (hashStep s0 0xD65F03C0 0) 0xD503201F 1
    let c  := hashStep (hashStep s0 0xD503201E 0) 0xD65F03C0 1
    let d  := hashStep (hashStep s0 0xD503201F 2) 0xD65F03C0 1
    (a != b) ∧ (a != c) ∧ (a != d) ∧
    (hashVerify a a = 1) ∧
    (hashVerify a (a ^^^ 1) = 0) ∧
    (hashVerify a (a ^^^ ((1 : UInt64) <<< 63)) = 0) ∧
    (ctEq64 0 0 = 1) ∧ (ctEq64 0 1 = 0) := by
  decide

/-- Kernel-checked auto-isolate planner, Tripwire gate, and USB-C forensic dump gating proofs. -/
theorem shield_isolation_plan_proofs :
    -- No offender -> zero actions
    (isolationPlan 0 1 1 = 0) ∧
    (isolationPlan 0 0 0 = 0) ∧
    -- Standard mode (lockdown=0): alert only (plus forensic dump iff devTrap==1)
    (isolationPlan offBitHsi1Modem 0 0 = actAlertBanner) ∧
    (isolationPlan offBitHsi1Modem 0 1 = (actAlertBanner ||| actUsbForensicDump)) ∧
    -- Fail-closed devTrap gate (0, 2, 0xFF NEVER trigger dump or tripwire!)
    (tripwireMask 0 = 0) ∧
    (tripwireMask 2 = 0) ∧
    (tripwireMask 0xFF = 0) ∧
    (tripwireMask 1 = offBitTripwire) ∧
    (isolationPlan offBitTripwire 1 0 = 0) ∧
    (isolationPlan offBitTripwire 1 2 = 0) ∧
    (isolationPlan offBitTripwire 1 1 = (actAlertBanner ||| actUsbForensicDump)) ∧
    ((isolationPlan offBitCanary 1 0 &&& actUsbForensicDump) = 0) ∧
    ((isolationPlan offBitCanary 1 2 &&& actUsbForensicDump) = 0) ∧
    -- Targeted Lockdown isolations
    (isolationPlan offBitHsi1Modem 1 0 =
      (actAlertBanner ||| actDenyHsi1Modem ||| actRailOffModem ||| actVaultZeroize)) ∧
    (isolationPlan offBitModemChan 1 0 =
      (actAlertBanner ||| actDenyHsi1Modem ||| actRailOffModem ||| actVaultZeroize)) ∧
    (isolationPlan offBitHsi2Wifi 1 0 =
      (actAlertBanner ||| actDenyHsi2Wifi ||| actRailOffWifi ||| actRailOffBt ||| actVaultZeroize)) ∧
    (isolationPlan offBitIspfeCam 1 0 =
      (actAlertBanner ||| actDenyIspfeCam ||| actRailOffCamera ||| actVaultZeroize)) ∧
    -- USB fault with devTrap==1 keeps hsi0 alive to flush forensic dump; without devTrap denies hsi0
    ((isolationPlan offBitHsi0Usb 1 1 &&& actDenyHsi0Usb) = 0) ∧
    ((isolationPlan offBitHsi0Usb 1 1 &&& actUsbForensicDump) = actUsbForensicDump) ∧
    ((isolationPlan offBitHsi0Usb 1 0 &&& actDenyHsi0Usb) = actDenyHsi0Usb) ∧
    -- Canary / .text breach triggers full quarantine + Vault zeroize (+ halt iff devTrap != 1)
    ((isolationPlan offBitTextHash 1 0 &&& (actVaultZeroize ||| actHaltCpu ||| actRailOffModem |||
       actRailOffWifi ||| actRailOffBt ||| actRailOffCamera)) =
      (actVaultZeroize ||| actHaltCpu ||| actRailOffModem |||
       actRailOffWifi ||| actRailOffBt ||| actRailOffCamera)) ∧
    ((isolationPlan offBitTextHash 1 1 &&& actHaltCpu) = 0) := by
  decide

set_option maxRecDepth 16384 in
/-- Kernel-checked exhaustive default-deny proof across all 256 Exynos IPC channel IDs:
    ONLY `{181..211 (PDP, dataAllowed=1), 241 (BOOT, bootMode=1), 245 (FMT_0), 246 (FMT_1)}` pass;
    `DUMP (242)` and every DM/DBGCORE/CPLOG/unlisted channel are unconditionally blocked! -/
theorem shield_modem_chan_default_deny_proofs :
    (modemChanAllowed exynosChDump 1 1 = 0) ∧
    (modemChanAllowed exynosChDump 0 0 = 0) ∧
    (modemChanAllowed exynosChBoot 0 1 = 0) ∧
    (modemChanAllowed exynosChBoot 1 0 = 1) ∧
    (modemChanAllowed exynosChFmt0 0 0 = 1) ∧
    (modemChanAllowed exynosChFmt1 0 0 = 1) ∧
    (modemChanAllowed exynosChPdpFirst 0 0 = 0) ∧
    (modemChanAllowed exynosChPdpFirst 0 1 = 1) ∧
    (modemChanAllowed exynosChPdpLast  0 1 = 1) ∧
    (∀ ch : Fin 256,
      let id := UInt64.ofNat ch.val
      (modemChanAllowed id 1 1 = 1) ↔
        (id = 245 ∨ id = 246 ∨ id = 241 ∨ (id >= 181 ∧ id <= 211))) ∧
    (∀ ch : Fin 256,
      let id := UInt64.ofNat ch.val
      (modemChanAllowed id 0 0 = 1) ↔ (id = 245 ∨ id = 246)) := by
  decide

/-- Kernel-checked two-tier cutoff, BT hard-off, firewall base, and `firstSetVid` proofs. -/
theorem shield_two_tier_bt_and_fw_proofs :
    -- Tier 1: normal Wi-Fi off keeps rail ready + S2MPU deny + Cell alive + UFS alive
    (tierPolicy 0 0 0 1 = (tierWifiS2mpuDeny ||| tierCellRfOn ||| tierUfsKeepAlive)) ∧
    -- Tier 1: normal Cell off keeps rail ready + S2MPU deny + Wi-Fi alive + UFS alive
    (tierPolicy 0 0 1 0 = (tierWifiRfOn ||| tierCellS2mpuDeny ||| tierUfsKeepAlive)) ∧
    -- Tier 2: Airplane ON cuts ALL radio/camera rails + S2MPU deny + BT off + UFS alive
    (tierPolicy 1 0 1 1 =
      (tierWifiS2mpuDeny ||| tierCellS2mpuDeny |||
       tierModemRailOff ||| tierWifiRailOff ||| tierBtRailOff ||| tierCamRailOff |||
       tierUfsKeepAlive)) ∧
    -- Lockdown ON independently sets shieldActive + btRailOff without forcing Airplane
    (tierPolicy 0 1 1 1 =
      (tierWifiRfOn ||| tierCellRfOn ||| tierBtRailOff ||| tierUfsKeepAlive ||| tierShieldActive)) ∧
    -- BT hard-off policy
    (btHardOff 1 0 = 1) ∧ (btHardOff 0 1 = 1) ∧ (btHardOff 0 0 = 0) ∧
    (btAllowed 1 0 1 = 0) ∧ (btAllowed 0 1 1 = 0) ∧ (btAllowed 0 0 0 = 0) ∧ (btAllowed 0 0 1 = 1) ∧
    -- Verified Tensor G4 S2MPU v9 bases
    (fwBase 0 = 0x12090000) ∧
    (fwBase 1 = 0x131F0000) ∧
    (fwBase 2 = 0x1C140000) ∧
    (fwBase 3 = 0x11070000) ∧
    (fwBase 4 = 0x19870000) ∧
    (fwBase 5 = 0) ∧
    -- firstSetVid lowest-bit extraction
    (firstSetVid 0x00 = 8) ∧
    (firstSetVid 0x01 = 0) ∧
    (firstSetVid 0x80 = 7) ∧
    (firstSetVid 0x38 = 3) := by
  decide

end SiloShield
