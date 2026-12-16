import Init.Data.CT

/-! # SiloSecretStore — Pure-Lean 4 Authenticated Encrypted Secret Store (`@[secret]` + `@*` + BLAKE3 AEAD + `SVL1`)

Bare-metal ARM64 EL2 authenticated encrypted secret store for Google Pixel 9 Pro XL (`komodo`,
Tensor G4 / `zumapro`) built on the unified **`lean4-secret-handles`** compiler (`@*` linear
uniqueness handles + `@[secret]` constant-time & automatic `lean_wipe_free_ctor` zeroization):

  1. **Domain-Separated BLAKE3 KDF (`@[secret]` + `@*` Linear Handles)**:
     - Consumes a fresh linear `@* StoreCap` (`"SILO_SECRET_STORE_V1_2026_EL2_9P"`) to derive
       a 256-bit `@* SecretKey` master key via BLAKE3 `KEYED_HASH(cap, pinPacked || pinLen)`,
       then derives independent 256-bit subkeys `encKey` (`"SILO_ENC"`) and `macKey` (`"SILO_MAC"`)
       in place via `@*` reuse and wipes every secret object on return via `lean_wipe_free_ctor`.
  2. **Encrypt-then-MAC BLAKE3-XOF + BLAKE3-MAC AEAD (`silo_secret_seal_slot`, `silo_secret_open_slot`)**:
     - Encrypts up to 48 B plaintext + 16 B ASCII label in slots `0..7` with a per-slot 64-bit nonce
       using BLAKE3-XOF keystream (`CTR = 0` for bytes `0..31`, `CTR = 1` for bytes `32..47`).
     - Authenticates the full 76-byte prefix `magic(2) || slot(1) || flags(1) || nonce(8) || label(16) || ct(48)`
       via spec-exact 2-block `BLAKE3_KEYED_HASH(macKey, record[0..75])` -> 128-bit MAC tag.
     - Sealed record layout (**92 bytes** = 4 B header + 88 B authenticated body):
       `[0..1] magic=0x534C LE | [2] slot (0..7) | [3] flags (0x80 | ptLen) | [4..11] nonce (8B) |`
       `[12..27] label (16B) | [28..75] ciphertext (48B) | [76..91] tag (16B)`.
     - `silo_secret_open_slot` verifies the 128-bit tag in **strict constant time (`@[secret]`,
       `CT.isZero64` + `CT.mask64` + `declassify%`, 0 NEON/FP instructions)**; any 1-bit tamper
       in magic/slot/flags/nonce/label/ciphertext/tag or wrong PIN zeroes `tx_buf[0..63]` and returns `0`.
  3. **`SVL1` (`0x56 0x4C`, `"VL"`) USB-C Vault Binary Protocol**:
     - Disjoint from `SBP1` (`0xBE 0x50`), `SNT1` (`0x53 0x4E`), `SWF1` (`0x57 0x46`),
       `SMD1` (`0x4D 0x44`), `SCM1` (`0x43 0x4D`), and 1-byte ASCII commands (`'V'` vs `"VL..."`).
     - Supports `STATUS (1)`, `UNLOCK (2)`, `LOCK (3)`, `PUT (4)`, `GET (5)`, `DELETE (6)`,
       `LIST (7)`, `EXPORT (8)`, and `IMPORT (9)` for RAM-only sealed persistence across reboots!

Freestanding ARM64 EL2 invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` runtime symbols, zero closures, zero `lean.h` changes.
  - Zero new C externs (reuses existing `el2_net_rx_read8`, `el2_net_tx_read8`, `el2_net_tx_write8`,
    plus `rt_bare` 32 B slot recycling `lean_alloc_ctor` / `lean_free_small_object` / `lean_dec_ref` / `el2_record_secret_wipe`).
  - Zero uninitialized globals (all constants are `abbrev`-inlined; no `initialize_*` required).
-/

namespace SiloSecretStore

/-! ## 1. Narrow Staging Buffer Boundary (0 New C Externs — Reuses Existing 512 B Callbacks) -/

@[extern "el2_net_rx_read8"]
opaque rxRead8 (idx : UInt32) : BaseIO UInt32

@[extern "el2_net_tx_read8"]
opaque txRead8 (idx : UInt32) : BaseIO UInt32

@[extern "el2_net_tx_write8"]
opaque txWrite8 (idx val : UInt32) : BaseIO Unit

/-! ## 2. Verified Constants (All `abbrev` — Zero Uninitialized Globals) -/

-- Standard BLAKE3 IV & domain flags
abbrev b3Iv0           : UInt64 := 0x6A09E667
abbrev b3Iv1           : UInt64 := 0xBB67AE85
abbrev b3Iv2           : UInt64 := 0x3C6EF372
abbrev b3Iv3           : UInt64 := 0xA54FF53A
abbrev b3Mask32        : UInt64 := 0xFFFFFFFF

abbrev b3FlagChunkStart : UInt64 := 1   -- 1 <<< 0
abbrev b3FlagChunkEnd   : UInt64 := 2   -- 1 <<< 1
abbrev b3FlagRoot       : UInt64 := 8   -- 1 <<< 3
abbrev b3FlagKeyedHash  : UInt64 := 16  -- 1 <<< 4

abbrev b3FlagsKeyedSingle : UInt64 := 27 -- CHUNK_START | CHUNK_END | ROOT | KEYED_HASH
abbrev b3FlagsKeyedStart  : UInt64 := 17 -- CHUNK_START | KEYED_HASH
abbrev b3FlagsKeyedEndRt  : UInt64 := 26 -- CHUNK_END | ROOT | KEYED_HASH

-- KDF 32-byte salt: "SILO_SECRET_STORE_V1_2026_EL2_9P" (LE UInt64 words)
abbrev kdfSalt0 : UInt64 := 0x4345535F4F4C4953 -- "SILO_SEC"
abbrev kdfSalt1 : UInt64 := 0x524F54535F544552 -- "RET_STOR"
abbrev kdfSalt2 : UInt64 := 0x3230325F31565F45 -- "E_V1_202"
abbrev kdfSalt3 : UInt64 := 0x50395F324C455f36 -- "6_EL2_9P"

-- KDF subkey domain tags (8-byte LE ASCII)
abbrev kdfDomEnc : UInt64 := 0x434E455F4F4C4953 -- "SILO_ENC"
abbrev kdfDomMac : UInt64 := 0x43414D5F4F4C4953 -- "SILO_MAC"

-- Sealed slot record constants (92 bytes = 4 B header + 88 B nonce|label|ct|tag body)
-- v3 supports 16 AEAD slots (0..15) inside the existing 4096 B `SILOVLT1` A/B UFS block:
--   [0..31]     header (32 B: magic="SILOVLT1", ver, seq, occMask u32, rsv, nonceCtr)
--   [32..767]   slots 0..7  (8 × 92 = 736 B, backward-compatible with v1/v2)
--   [768..799]  v2 PIN metadata + v2 auto_net (32 B, preserved verbatim)
--   [800..863]  SILOCFG3 config block (64 B)
--   [864..1599] slots 8..15 (8 × 92 = 736 B)
--   [1600..4087] reserved (zeroed)
--   [4088..4095] BLAKE3-256 tag[0..7] (8 B)
abbrev slotMagic16      : UInt64 := 0x534C -- 'L' (0x4C), 'S' (0x53) in LE
abbrev slotFlagOccupied : UInt64 := 0x80
abbrev slotMaxCount     : UInt64 := 16     -- slots 0..15 (v3)
abbrev slotLegacyCount  : UInt64 := 8      -- slots 0..7  (v1/v2 backward-compatible)
abbrev slotLabelBytes   : UInt64 := 16
abbrev slotMaxPtBytes   : UInt64 := 48
abbrev slotRecordBytes  : UInt64 := 92     -- 4 + 8 + 16 + 48 + 16
abbrev slotMacInputLen  : UInt64 := 76     -- 4 + 8 + 16 + 48
abbrev okBit63          : UInt64 := (1 : UInt64) <<< 63

-- SILOVLT1 v1/v2/v3 container layout constants
abbrev vltMagic         : UInt64 := 0x31544C564F4C4953 -- "SILOVLT1" LE
abbrev vltBlockBytes    : UInt64 := 4096
abbrev vltHeaderOff     : UInt64 := 0
abbrev vltHeaderBytes   : UInt64 := 32
abbrev vltSlotsLoOff    : UInt64 := 32     -- slots 0..7: [32..767]
abbrev vltSlotsLoBytes  : UInt64 := 736    -- 8 × 92
abbrev vltV2MetaOff     : UInt64 := 768    -- v2 PIN metadata + auto_net: [768..799]
abbrev vltV2MetaBytes   : UInt64 := 32
abbrev vltCfg3Off       : UInt64 := 800    -- SILOCFG3 block: [800..863]
abbrev vltCfg3Bytes     : UInt64 := 64
abbrev vltSlotsHiOff    : UInt64 := 864    -- slots 8..15: [864..1599]
abbrev vltSlotsHiBytes  : UInt64 := 736    -- 8 × 92
abbrev vltTagOff        : UInt64 := 4088   -- BLAKE3 tag: [4088..4095]
abbrev vltTagBytes      : UInt64 := 8
abbrev vltVer1          : UInt64 := 1
abbrev vltVer2          : UInt64 := 2
abbrev vltVer3          : UInt64 := 3

-- SILOCFG3 (64-byte config record at SILOVLT1[800..863])
abbrev cfg3Magic        : UInt64 := 0x334746434F4C4953 -- "SILOCFG3" LE
abbrev cfg3MagicLo      : UInt64 := 0x4F4C4953         -- "SILO" LE
abbrev cfg3MagicHi      : UInt64 := 0x33474643         -- "CFG3" LE
abbrev cfg3Version      : UInt64 := 3
abbrev cfg3FlagAutoNet  : UInt64 := 1      -- bit 0
abbrev cfg3FlagWifiEn   : UInt64 := 2      -- bit 1
abbrev cfg3FlagCellEn   : UInt64 := 4      -- bit 2
abbrev cfg3FlagAirplane : UInt64 := 8      -- bit 3: full electrical radio/BT/camera power-off
abbrev cfg3FlagLockdown : UInt64 := 16     -- bit 4: continuous Shield (S2MPU + canaries + .text + auto-isolate)
abbrev cfg3FlagDevTrap  : UInt64 := 32     -- bit 5: developer USB-C forensic trap-and-dump + tripwire gate
abbrev cfg3FlagSecMask  : UInt64 := 56     -- bits [5:3] (8 | 16 | 32 = 0x38)
abbrev cfg3FlagAllMask  : UInt64 := 63     -- bits [5:0] (0x3F)
abbrev cfg3DefaultFlags : UInt64 := 7      -- auto_net=1, wifi_en=1, cell_en=1 (sec flags=0)
abbrev cfg3DefaultSlot  : UInt64 := 1      -- cell_slot=1
abbrev cfg3DefaultPdp   : UInt64 := 1      -- 1=IP default, 2=IPV6
abbrev cfg3RatLte       : UInt64 := 0x00000080 -- LTE default
abbrev cfg3RatNrLte     : UInt64 := 0x000403FE -- NR+LTE
abbrev cfg3DefaultHaptic : UInt64 := 1     -- 0=OFF, 1=SOFT (default), 2=MED
abbrev cfg3DefaultHome  : UInt64 := 0      -- 0=PHONE..4=SYS
abbrev cfg3MaxApnBytes  : UInt64 := 32
abbrev cfg3DefApnLen    : UInt64 := 4      -- "h2g2"
abbrev cfg3DefApnByte0  : UInt64 := 0x68   -- 'h'
abbrev cfg3DefApnByte1  : UInt64 := 0x32   -- '2'
abbrev cfg3DefApnByte2  : UInt64 := 0x67   -- 'g'
abbrev cfg3DefApnByte3  : UInt64 := 0x32   -- '2'

-- Up to 4 saved Wi-Fi networks use AEAD slot pairs: (2/3, 8/9, 10/11, 12/13)
abbrev wifiMaxProfiles  : UInt64 := 4

-- SVL1 ("VL", 0x56 0x4C) USB-C Vault Binary Protocol constants
abbrev svl1Magic0      : UInt64 := 0x56 -- 'V'
abbrev svl1Magic1      : UInt64 := 0x4C -- 'L'
abbrev svl1HdrBytes    : UInt64 := 8
abbrev svl1MaxPayload  : UInt64 := 496
abbrev svl1MaxFrame    : UInt64 := 512

-- Disjointness reference magics
abbrev sbp1Magic0 : UInt64 := 0xBE
abbrev sbp1Magic1 : UInt64 := 0x50
abbrev snt1Magic0 : UInt64 := 0x53
abbrev snt1Magic1 : UInt64 := 0x4E
abbrev swf1Magic0 : UInt64 := 0x57
abbrev swf1Magic1 : UInt64 := 0x46
abbrev smd1Magic0 : UInt64 := 0x4D
abbrev smd1Magic1 : UInt64 := 0x44
abbrev scm1Magic0 : UInt64 := 0x43
abbrev scm1Magic1 : UInt64 := 0x4D

-- SVL1 command & reply opcodes
abbrev vlCmdStatus  : UInt64 := 1
abbrev vlCmdUnlock  : UInt64 := 2
abbrev vlCmdLock    : UInt64 := 3
abbrev vlCmdPut     : UInt64 := 4
abbrev vlCmdGet     : UInt64 := 5
abbrev vlCmdDelete  : UInt64 := 6
abbrev vlCmdList    : UInt64 := 7
abbrev vlCmdExport  : UInt64 := 8
abbrev vlCmdImport  : UInt64 := 9

abbrev vlAckStatus  : UInt64 := 0x81
abbrev vlAckUnlock  : UInt64 := 0x82
abbrev vlAckLock    : UInt64 := 0x83
abbrev vlAckPut     : UInt64 := 0x84
abbrev vlAckGet     : UInt64 := 0x85
abbrev vlAckDelete  : UInt64 := 0x86
abbrev vlAckList    : UInt64 := 0x87
abbrev vlAckExport  : UInt64 := 0x88
abbrev vlAckImport  : UInt64 := 0x89

abbrev vlErrBadMagic : UInt64 := 1
abbrev vlErrBadCmd   : UInt64 := 2
abbrev vlErrBadLen   : UInt64 := 3
abbrev vlErrBadCrc   : UInt64 := 4
abbrev vlStatusMagic : UInt64 := 0x314C5653 -- "SVL1" LE

/-! ## 3. Linear `@*` + `@[secret]` Key Structures & Branchless BLAKE3 Compression -/

/-- Linear `@*` + `@[secret]` 256-bit key/chaining state (40 B scalar-only with domain guard
    word so it never aliases public 32 B `Words4` structs).
    Automatically zeroized via `lean_wipe_free_ctor(..., 0, 40)` when consumed. -/
@[secret]
structure SecretKey where
  w0  : UInt64
  w1  : UInt64
  w2  : UInt64
  w3  : UInt64
  pad : UInt64

/-- Public 32-byte (4 × `UInt64`) scalar-only word bundle (same 32 B slab size as `SecretKey`,
    recycled immediately by `rt_bare` with zero heap growth). -/
structure Words4 where
  w0 : UInt64
  w1 : UInt64
  w2 : UInt64
  w3 : UInt64

/-- Pure BLAKE3 quarter-round `G(a, b, c, d, mx, my)` on 32-bit-masked `UInt64` lanes.
    `@[inline]` eliminates the temporary `Words4` completely into pure registers. -/
@[inline]
private def b3G (a b c d mx my : UInt64) : Words4 :=
  let a := (a + b + mx) &&& b3Mask32
  let t1 := (d ^^^ a) &&& b3Mask32
  let d := ((t1 >>> 16) ||| (t1 <<< 16)) &&& b3Mask32
  let c := (c + d) &&& b3Mask32
  let t2 := (b ^^^ c) &&& b3Mask32
  let b := ((t2 >>> 12) ||| (t2 <<< 20)) &&& b3Mask32
  let a := (a + b + my) &&& b3Mask32
  let t3 := (d ^^^ a) &&& b3Mask32
  let d := ((t3 >>> 8) ||| (t3 <<< 24)) &&& b3Mask32
  let c := (c + d) &&& b3Mask32
  let t4 := (b ^^^ c) &&& b3Mask32
  let b := ((t4 >>> 7) ||| (t4 <<< 25)) &&& b3Mask32
  ⟨a, b, c, d⟩

/-- Mints a fresh linear `@* SecretKey` holding the 256-bit Silo Secret Store KDF salt. -/
@[secret, noinline]
private def mintStoreCap (_ : Unit) : @* SecretKey :=
  ⟨kdfSalt0, kdfSalt1, kdfSalt2, kdfSalt3, 0⟩

set_option maxRecDepth 8192 in
/-- Spec-exact branchless `@[secret]` 7-round BLAKE3 compression updating `cv : @* SecretKey`
    **in place** via `@*` linear reuse (`LEAN_SECRET_FN_ATTR`: `+nofp+nosimd`, zero caller-saved GPRs). -/
@[secret, noinline]
private def b3CompressSecret
    (cv : @* SecretKey)
    (w0 w1 w2 w3 w4 w5 w6 w7 : UInt64)
    (counter blockLen flags : UInt64) : @* SecretKey := Id.run do
  let m0  := w0 &&& b3Mask32; let m1  := (w0 >>> 32) &&& b3Mask32
  let m2  := w1 &&& b3Mask32; let m3  := (w1 >>> 32) &&& b3Mask32
  let m4  := w2 &&& b3Mask32; let m5  := (w2 >>> 32) &&& b3Mask32
  let m6  := w3 &&& b3Mask32; let m7  := (w3 >>> 32) &&& b3Mask32
  let m8  := w4 &&& b3Mask32; let m9  := (w4 >>> 32) &&& b3Mask32
  let m10 := w5 &&& b3Mask32; let m11 := (w5 >>> 32) &&& b3Mask32
  let m12 := w6 &&& b3Mask32; let m13 := (w6 >>> 32) &&& b3Mask32
  let m14 := w7 &&& b3Mask32; let m15 := (w7 >>> 32) &&& b3Mask32
  let mut v0  := cv.w0 &&& b3Mask32
  let mut v1  := (cv.w0 >>> 32) &&& b3Mask32
  let mut v2  := cv.w1 &&& b3Mask32
  let mut v3  := (cv.w1 >>> 32) &&& b3Mask32
  let mut v4  := cv.w2 &&& b3Mask32
  let mut v5  := (cv.w2 >>> 32) &&& b3Mask32
  let mut v6  := cv.w3 &&& b3Mask32
  let mut v7  := (cv.w3 >>> 32) &&& b3Mask32
  let mut v8  : UInt64 := b3Iv0
  let mut v9  : UInt64 := b3Iv1
  let mut v10 : UInt64 := b3Iv2
  let mut v11 : UInt64 := b3Iv3
  let mut v12 := counter &&& b3Mask32
  let mut v13 := (counter >>> 32) &&& b3Mask32
  let mut v14 := blockLen &&& b3Mask32
  let mut v15 := flags &&& b3Mask32
  -- Round 0: [0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15]
  ⟨v0, v4, v8,  v12⟩ := b3G v0 v4 v8  v12 m0  m1
  ⟨v1, v5, v9,  v13⟩ := b3G v1 v5 v9  v13 m2  m3
  ⟨v2, v6, v10, v14⟩ := b3G v2 v6 v10 v14 m4  m5
  ⟨v3, v7, v11, v15⟩ := b3G v3 v7 v11 v15 m6  m7
  ⟨v0, v5, v10, v15⟩ := b3G v0 v5 v10 v15 m8  m9
  ⟨v1, v6, v11, v12⟩ := b3G v1 v6 v11 v12 m10 m11
  ⟨v2, v7, v8,  v13⟩ := b3G v2 v7 v8  v13 m12 m13
  ⟨v3, v4, v9,  v14⟩ := b3G v3 v4 v9  v14 m14 m15
  -- Round 1: [2,6,3,10,7,0,4,13,1,11,12,5,9,14,15,8]
  ⟨v0, v4, v8,  v12⟩ := b3G v0 v4 v8  v12 m2  m6
  ⟨v1, v5, v9,  v13⟩ := b3G v1 v5 v9  v13 m3  m10
  ⟨v2, v6, v10, v14⟩ := b3G v2 v6 v10 v14 m7  m0
  ⟨v3, v7, v11, v15⟩ := b3G v3 v7 v11 v15 m4  m13
  ⟨v0, v5, v10, v15⟩ := b3G v0 v5 v10 v15 m1  m11
  ⟨v1, v6, v11, v12⟩ := b3G v1 v6 v11 v12 m12 m5
  ⟨v2, v7, v8,  v13⟩ := b3G v2 v7 v8  v13 m9  m14
  ⟨v3, v4, v9,  v14⟩ := b3G v3 v4 v9  v14 m15 m8
  -- Round 2: [3,4,10,12,13,2,7,14,6,5,9,0,11,15,8,1]
  ⟨v0, v4, v8,  v12⟩ := b3G v0 v4 v8  v12 m3  m4
  ⟨v1, v5, v9,  v13⟩ := b3G v1 v5 v9  v13 m10 m12
  ⟨v2, v6, v10, v14⟩ := b3G v2 v6 v10 v14 m13 m2
  ⟨v3, v7, v11, v15⟩ := b3G v3 v7 v11 v15 m7  m14
  ⟨v0, v5, v10, v15⟩ := b3G v0 v5 v10 v15 m6  m5
  ⟨v1, v6, v11, v12⟩ := b3G v1 v6 v11 v12 m9  m0
  ⟨v2, v7, v8,  v13⟩ := b3G v2 v7 v8  v13 m11 m15
  ⟨v3, v4, v9,  v14⟩ := b3G v3 v4 v9  v14 m8  m1
  -- Round 3: [10,7,12,9,14,3,13,15,4,0,11,2,5,8,1,6]
  ⟨v0, v4, v8,  v12⟩ := b3G v0 v4 v8  v12 m10 m7
  ⟨v1, v5, v9,  v13⟩ := b3G v1 v5 v9  v13 m12 m9
  ⟨v2, v6, v10, v14⟩ := b3G v2 v6 v10 v14 m14 m3
  ⟨v3, v7, v11, v15⟩ := b3G v3 v7 v11 v15 m13 m15
  ⟨v0, v5, v10, v15⟩ := b3G v0 v5 v10 v15 m4  m0
  ⟨v1, v6, v11, v12⟩ := b3G v1 v6 v11 v12 m11 m2
  ⟨v2, v7, v8,  v13⟩ := b3G v2 v7 v8  v13 m5  m8
  ⟨v3, v4, v9,  v14⟩ := b3G v3 v4 v9  v14 m1  m6
  -- Round 4: [12,13,9,11,15,10,14,8,7,2,5,3,0,1,6,4]
  ⟨v0, v4, v8,  v12⟩ := b3G v0 v4 v8  v12 m12 m13
  ⟨v1, v5, v9,  v13⟩ := b3G v1 v5 v9  v13 m9  m11
  ⟨v2, v6, v10, v14⟩ := b3G v2 v6 v10 v14 m15 m10
  ⟨v3, v7, v11, v15⟩ := b3G v3 v7 v11 v15 m14 m8
  ⟨v0, v5, v10, v15⟩ := b3G v0 v5 v10 v15 m7  m2
  ⟨v1, v6, v11, v12⟩ := b3G v1 v6 v11 v12 m5  m3
  ⟨v2, v7, v8,  v13⟩ := b3G v2 v7 v8  v13 m0  m1
  ⟨v3, v4, v9,  v14⟩ := b3G v3 v4 v9  v14 m6  m4
  -- Round 5: [9,14,11,5,8,12,15,1,13,3,0,10,2,6,4,7]
  ⟨v0, v4, v8,  v12⟩ := b3G v0 v4 v8  v12 m9  m14
  ⟨v1, v5, v9,  v13⟩ := b3G v1 v5 v9  v13 m11 m5
  ⟨v2, v6, v10, v14⟩ := b3G v2 v6 v10 v14 m8  m12
  ⟨v3, v7, v11, v15⟩ := b3G v3 v7 v11 v15 m15 m1
  ⟨v0, v5, v10, v15⟩ := b3G v0 v5 v10 v15 m13 m3
  ⟨v1, v6, v11, v12⟩ := b3G v1 v6 v11 v12 m0  m10
  ⟨v2, v7, v8,  v13⟩ := b3G v2 v7 v8  v13 m2  m6
  ⟨v3, v4, v9,  v14⟩ := b3G v3 v4 v9  v14 m4  m7
  -- Round 6: [11,15,5,0,1,9,8,6,14,10,2,12,3,4,7,13]
  ⟨v0, v4, v8,  v12⟩ := b3G v0 v4 v8  v12 m11 m15
  ⟨v1, v5, v9,  v13⟩ := b3G v1 v5 v9  v13 m5  m0
  ⟨v2, v6, v10, v14⟩ := b3G v2 v6 v10 v14 m1  m9
  ⟨v3, v7, v11, v15⟩ := b3G v3 v7 v11 v15 m8  m6
  ⟨v0, v5, v10, v15⟩ := b3G v0 v5 v10 v15 m14 m10
  ⟨v1, v6, v11, v12⟩ := b3G v1 v6 v11 v12 m2  m12
  ⟨v2, v7, v8,  v13⟩ := b3G v2 v7 v8  v13 m3  m4
  ⟨v3, v4, v9,  v14⟩ := b3G v3 v4 v9  v14 m7  m13
  let o0 : UInt64 := ((v0 ^^^ v8)  &&& b3Mask32) ||| (((v1 ^^^ v9)  &&& b3Mask32) <<< 32)
  let o1 : UInt64 := ((v2 ^^^ v10) &&& b3Mask32) ||| (((v3 ^^^ v11) &&& b3Mask32) <<< 32)
  let o2 : UInt64 := ((v4 ^^^ v12) &&& b3Mask32) ||| (((v5 ^^^ v13) &&& b3Mask32) <<< 32)
  let o3 : UInt64 := ((v6 ^^^ v14) &&& b3Mask32) ||| (((v7 ^^^ v15) &&& b3Mask32) <<< 32)
  return { cv with w0 := o0, w1 := o1, w2 := o2, w3 := o3 }

/-- 2-stage linear `@*` + `@[secret]` KDF:
    `StoreCap -> masterKey = BLAKE3_KEYED(cap, pinPacked || pinLen, 16) -> subKey = BLAKE3_KEYED(masterKey, domain, 8)`.
    Reuses a single 32-byte slot in place across both compressions. -/
@[secret, noinline]
private def deriveSubKeySecret (pinPacked pinLen domain : UInt64) : @* SecretKey :=
  let cap : @* SecretKey := mintStoreCap ()
  let master : @* SecretKey := b3CompressSecret cap pinPacked pinLen 0 0 0 0 0 0 0 16 b3FlagsKeyedSingle
  b3CompressSecret master domain 0 0 0 0 0 0 0 0 8 b3FlagsKeyedSingle

/-- Derives the `@[secret]` master key and returns only its 32-bit public fingerprint after
    automatically wiping the key via `lean_wipe_free_ctor(..., 0, 32)`. -/
@[secret, noinline]
private def kdfFingerprintSecret (pinPacked pinLen : UInt64) : UInt64 :=
  let cap : @* SecretKey := mintStoreCap ()
  let master : @* SecretKey := b3CompressSecret cap pinPacked pinLen 0 0 0 0 0 0 0 16 b3FlagsKeyedSingle
  let fp32 := master.w0 &&& b3Mask32
  declassify% "secret store master key 32-bit fingerprint" (((1 : UInt64) <<< 32) ||| fp32)

/-- XORs a 32-byte chunk (`p0..p3`) with BLAKE3-XOF keystream block `ctr ∈ {0, 1}` derived from
    `encKey`, `nonce`, and `ivWord = slot | (flags << 8) | (0x534C << 16)`.
    Automatically wipes the `@* SecretKey` slot via `lean_wipe_free_ctor(..., 0, 32)`. -/
@[secret, noinline]
private def xofXorBlockSecret
    (pinPacked pinLen nonce ivWord ctr p0 p1 p2 p3 : UInt64) : Words4 :=
  let encKey : @* SecretKey := deriveSubKeySecret pinPacked pinLen kdfDomEnc
  let ks : @* SecretKey := b3CompressSecret encKey nonce ivWord 0 0 0 0 0 0 ctr 16 b3FlagsKeyedSingle
  let o0 := declassify% "aead xof output w0" (p0 ^^^ ks.w0)
  let o1 := declassify% "aead xof output w1" (p1 ^^^ ks.w1)
  let o2 := declassify% "aead xof output w2" (p2 ^^^ ks.w2)
  let o3 := declassify% "aead xof output w3" (p3 ^^^ ks.w3)
  ⟨o0, o1, o2, o3⟩

/-- Computes the 128-bit keyed BLAKE3-MAC tag over the 76-byte authenticated record prefix
    `record[0..75]` (`r0..r9`, 2 standard BLAKE3 blocks: 64 B + 12 B) and wipes `macKey` on exit. -/
@[secret, noinline]
private def computeMacSecret
    (pinPacked pinLen r0 r1 r2 r3 r4 r5 r6 r7 r8 r9 : UInt64) : Words4 :=
  let macKey : @* SecretKey := deriveSubKeySecret pinPacked pinLen kdfDomMac
  let cv1 : @* SecretKey := b3CompressSecret macKey r0 r1 r2 r3 r4 r5 r6 r7 0 64 b3FlagsKeyedStart
  let mac : @* SecretKey := b3CompressSecret cv1 r8 r9 0 0 0 0 0 0 0 12 b3FlagsKeyedEndRt
  let t0 := declassify% "aead mac tag lo" mac.w0
  let t1 := declassify% "aead mac tag hi" mac.w1
  ⟨t0, t1, 0, 0⟩

/-- Strict constant-time 128-bit keyed BLAKE3-MAC verification inside `@[secret]`.
    Computes `mac = BLAKE3_KEYED_HASH(macKey, record[0..75])`, compares `(mac.w0, mac.w1)` against
    `(tagLo, tagHi)` branchlessly via `CT.isZero64` + `CT.mask64` + `CT.select64`, wipes `mac`
    via `lean_wipe_free_ctor(..., 0, 32)`, and declassifies ONLY the 1-bit verdict (`1` or `0`). -/
@[secret, noinline]
private def verifyMacCtSecret
    (pinPacked pinLen r0 r1 r2 r3 r4 r5 r6 r7 r8 r9 tagLo tagHi : UInt64) : UInt64 :=
  let macKey : @* SecretKey := deriveSubKeySecret pinPacked pinLen kdfDomMac
  let cv1 : @* SecretKey := b3CompressSecret macKey r0 r1 r2 r3 r4 r5 r6 r7 0 64 b3FlagsKeyedStart
  let mac : @* SecretKey := b3CompressSecret cv1 r8 r9 0 0 0 0 0 0 0 12 b3FlagsKeyedEndRt
  let diff := (mac.w0 ^^^ tagLo) ||| (mac.w1 ^^^ tagHi)
  let ok := CT.isZero64 diff
  let okMask := CT.mask64 ok
  let verdict := CT.select64 okMask 1 0
  declassify% "aead constant-time mac verification verdict" verdict

/-! ## 4. Pure AEAD Packing & `SVL1` CRC-16 / Header Spec (Shared With Kernel `decide` Proofs) -/

@[inline]
def makeSlotFlags (ptLen : UInt64) : UInt64 :=
  slotFlagOccupied ||| (ptLen &&& 0x3F)

@[inline]
def makeSlotHdr4 (slot flags : UInt64) : UInt64 :=
  slotMagic16 ||| ((slot &&& 0xFF) <<< 16) ||| ((flags &&& 0xFF) <<< 24)

@[inline]
def makeSlotIvWord (slot flags : UInt64) : UInt64 :=
  (slot &&& (0xFF : UInt64)) ||| ((flags &&& (0xFF : UInt64)) <<< 8) ||| (slotMagic16 <<< 16)

/-- Packs the 76-byte authenticated record prefix `hdr4(4) || nonce(8) || lbl(16) || ct(48)`
    into exact LE 64-bit word `idx ∈ {0..9}` matching `record[8*idx .. 8*idx+7]`. -/
@[inline]
def macWord0 (hdr4 nonce : UInt64) : UInt64 :=
  (hdr4 &&& b3Mask32) ||| ((nonce &&& b3Mask32) <<< 32)
@[inline]
def macWord1 (nonce lbl0 : UInt64) : UInt64 :=
  ((nonce >>> 32) &&& b3Mask32) ||| ((lbl0 &&& b3Mask32) <<< 32)
@[inline]
def macWord2 (lbl0 lbl1 : UInt64) : UInt64 :=
  ((lbl0 >>> 32) &&& b3Mask32) ||| ((lbl1 &&& b3Mask32) <<< 32)
@[inline]
def macWord3 (lbl1 ct0 : UInt64) : UInt64 :=
  ((lbl1 >>> 32) &&& b3Mask32) ||| ((ct0 &&& b3Mask32) <<< 32)
@[inline]
def macWord4 (ct0 ct1 : UInt64) : UInt64 :=
  ((ct0 >>> 32) &&& b3Mask32) ||| ((ct1 &&& b3Mask32) <<< 32)
@[inline]
def macWord5 (ct1 ct2 : UInt64) : UInt64 :=
  ((ct1 >>> 32) &&& b3Mask32) ||| ((ct2 &&& b3Mask32) <<< 32)
@[inline]
def macWord6 (ct2 ct3 : UInt64) : UInt64 :=
  ((ct2 >>> 32) &&& b3Mask32) ||| ((ct3 &&& b3Mask32) <<< 32)
@[inline]
def macWord7 (ct3 ct4 : UInt64) : UInt64 :=
  ((ct3 >>> 32) &&& b3Mask32) ||| ((ct4 &&& b3Mask32) <<< 32)
@[inline]
def macWord8 (ct4 ct5 : UInt64) : UInt64 :=
  ((ct4 >>> 32) &&& b3Mask32) ||| ((ct5 &&& b3Mask32) <<< 32)
@[inline]
def macWord9 (ct5 : UInt64) : UInt64 :=
  (ct5 >>> 32) &&& b3Mask32

/-- Unrolled 8-bit CRC-16-CCITT (poly `0x1021`, init `0xFFFF`), bit-identical to `SiloModemIpc` / `SiloCameraSensor`. -/
@[inline]
private def crc16Bit (c : UInt64) : UInt64 :=
  if (c &&& 0x8000) != 0 then ((c <<< 1) ^^^ 0x1021) &&& 0xFFFF
  else (c <<< 1) &&& 0xFFFF

@[inline]
def crc16Byte (crc byte : UInt64) : UInt64 :=
  let c0 := (crc ^^^ ((byte &&& 0xFF) <<< 8)) &&& 0xFFFF
  let c1 := crc16Bit c0
  let c2 := crc16Bit c1
  let c3 := crc16Bit c2
  let c4 := crc16Bit c3
  let c5 := crc16Bit c4
  let c6 := crc16Bit c5
  let c7 := crc16Bit c6
  crc16Bit c7

def buildSvl1Hdr (cmdType seq payloadLen crc16 : UInt64) : UInt64 :=
  svl1Magic0 |||
  (svl1Magic1 <<< 8) |||
  ((cmdType &&& 0xFF) <<< 16) |||
  ((seq &&& 0xFF) <<< 24) |||
  ((payloadLen &&& 0xFFFF) <<< 32) |||
  ((crc16 &&& 0xFFFF) <<< 48)

def validSvl1CmdAndLen (cmdType payloadLen : UInt64) : Bool :=
  if payloadLen > svl1MaxPayload then false
  else if cmdType == vlCmdStatus || cmdType == vlCmdLock || cmdType == vlCmdList then payloadLen == 0
  else if cmdType == vlCmdUnlock then payloadLen == 12
  else if cmdType == vlCmdPut then payloadLen >= 18 && payloadLen <= 66
  else if cmdType == vlCmdGet || cmdType == vlCmdDelete || cmdType == vlCmdExport then payloadLen == 1
  else if cmdType == vlCmdImport then payloadLen == slotRecordBytes
  else if cmdType == vlAckStatus then payloadLen == 16
  else if cmdType == vlAckUnlock || cmdType == vlAckLock || cmdType == vlAckPut ||
          cmdType == vlAckDelete || cmdType == vlAckImport then payloadLen == 8
  else if cmdType == vlAckGet then payloadLen == 2 || (payloadLen >= 18 && payloadLen <= 66)
  else if cmdType == vlAckList then payloadLen == 164 || payloadLen == 324
  else if cmdType == vlAckExport then payloadLen == 4 || payloadLen == slotRecordBytes
  else false

def parseSvl1Hdr (hdrWord : UInt64) : UInt64 :=
  let m0   := hdrWord &&& 0xFF
  let m1   := (hdrWord >>> 8) &&& 0xFF
  let cmd  := (hdrWord >>> 16) &&& 0xFF
  let seq  := (hdrWord >>> 24) &&& 0xFF
  let plen := (hdrWord >>> 32) &&& 0xFFFF
  let crc  := (hdrWord >>> 48) &&& 0xFFFF
  if m0 != svl1Magic0 || m1 != svl1Magic1 then vlErrBadMagic
  else if !validSvl1CmdAndLen cmd plen then
    let isKnown :=
      (cmd >= vlCmdStatus && cmd <= vlCmdImport) ||
      (cmd >= vlAckStatus && cmd <= vlAckImport)
    if isKnown then vlErrBadLen else vlErrBadCmd
  else
    okBit63 ||| (crc <<< 32) ||| (plen <<< 16) ||| (seq <<< 8) ||| cmd

/-! ## 5. Staging Buffer Byte/Word Helpers (`rx_buf` / `tx_buf`) -/

@[inline]
private def rdRx8 (off : UInt64) : BaseIO UInt64 := do
  let b ← rxRead8 off.toUInt32
  return b.toUInt64 &&& 0xFF

@[inline]
private def wrTx8 (off val : UInt64) : BaseIO Unit :=
  txWrite8 off.toUInt32 (val &&& 0xFF).toUInt32

@[inline]
private def rdTx8 (off : UInt64) : BaseIO UInt64 := do
  let b ← txRead8 off.toUInt32
  return b.toUInt64 &&& 0xFF

private def rdRxU32LE (off : UInt64) : BaseIO UInt64 := do
  let b0 ← rdRx8 (off + 0); let b1 ← rdRx8 (off + 1)
  let b2 ← rdRx8 (off + 2); let b3 ← rdRx8 (off + 3)
  return b0 ||| (b1 <<< 8) ||| (b2 <<< 16) ||| (b3 <<< 24)

private def rdRxU64LE (off : UInt64) : BaseIO UInt64 := do
  let lo ← rdRxU32LE off
  let hi ← rdRxU32LE (off + 4)
  return lo ||| (hi <<< 32)

/-- Reads a 64-bit LE word from `rx_buf[base + wordIdx*8 ..]` zero-masking any byte at index `>= ptLen`. -/
private def rdRxPtWord64 (base wordIdx ptLen : UInt64) : BaseIO UInt64 := do
  let off := base + (wordIdx <<< 3)
  let b0 ← if (wordIdx <<< 3) + 0 < ptLen then rdRx8 (off + 0) else pure 0
  let b1 ← if (wordIdx <<< 3) + 1 < ptLen then rdRx8 (off + 1) else pure 0
  let b2 ← if (wordIdx <<< 3) + 2 < ptLen then rdRx8 (off + 2) else pure 0
  let b3 ← if (wordIdx <<< 3) + 3 < ptLen then rdRx8 (off + 3) else pure 0
  let b4 ← if (wordIdx <<< 3) + 4 < ptLen then rdRx8 (off + 4) else pure 0
  let b5 ← if (wordIdx <<< 3) + 5 < ptLen then rdRx8 (off + 5) else pure 0
  let b6 ← if (wordIdx <<< 3) + 6 < ptLen then rdRx8 (off + 6) else pure 0
  let b7 ← if (wordIdx <<< 3) + 7 < ptLen then rdRx8 (off + 7) else pure 0
  return b0 ||| (b1 <<< 8) ||| (b2 <<< 16) ||| (b3 <<< 24) |||
         (b4 <<< 32) ||| (b5 <<< 40) ||| (b6 <<< 48) ||| (b7 <<< 56)

private def wrTxU32LE (off val : UInt64) : BaseIO Unit := do
  wrTx8 (off + 0) (val &&& 0xFF)
  wrTx8 (off + 1) ((val >>> 8) &&& 0xFF)
  wrTx8 (off + 2) ((val >>> 16) &&& 0xFF)
  wrTx8 (off + 3) ((val >>> 24) &&& 0xFF)

private def wrTxU64LE (off val : UInt64) : BaseIO Unit := do
  wrTxU32LE off (val &&& b3Mask32)
  wrTxU32LE (off + 4) ((val >>> 32) &&& b3Mask32)

private partial def zeroTxLoop (off rem : UInt64) : BaseIO Unit := do
  if rem == 0 then return ()
  wrTx8 off 0
  zeroTxLoop (off + 1) (rem - 1)

private partial def crc16RxLoop (off rem crc : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return crc
  let b ← rdRx8 off
  crc16RxLoop (off + 1) (rem - 1) (crc16Byte crc b)

private partial def crc16TxLoop (off rem crc : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return crc
  let b ← rdTx8 off
  crc16TxLoop (off + 1) (rem - 1) (crc16Byte crc b)

/-- Exact `n * 92` using shifts and adds only (zero `lean_uint64_mul` in freestanding C). -/
@[inline]
private def mul92 (n : UInt64) : UInt64 :=
  (n <<< 6) + (n <<< 4) + (n <<< 3) + (n <<< 2)

/-- Maps slot index `0..15` to its exact byte offset inside the 4096 B `SILOVLT1` container:
    - slots `0..7`  -> `[32..767]`   (backward-compatible with v1/v2!)
    - slots `8..15` -> `[864..1599]` (v3 extension after `SILOCFG3` `[800..863]`)
    Returns `0` for `slotId >= 16`. -/
def vltSlotOffset (slotId : UInt64) : UInt64 :=
  if slotId < slotLegacyCount then vltSlotsLoOff + mul92 slotId
  else if slotId < slotMaxCount then vltSlotsHiOff + mul92 (slotId - slotLegacyCount)
  else 0

/-- Validates a `SILOVLT1` header `(version, occMask)` for v1/v2 backward compatibility and v3:
    - v1/v2 (`ver == 1 || ver == 2`): `occMask <= 0xFF` (slots `0..7` only)
    - v3    (`ver == 3`): `occMask <= 0xFFFF` (slots `0..15`). -/
def vltHeaderValid (ver occMask : UInt64) : Bool :=
  if ver == vltVer1 || ver == vltVer2 then occMask <= 0xFF
  else if ver == vltVer3 then occMask <= 0xFFFF
  else false

/-- Maps saved Wi-Fi profile index `0..3` to its AEAD `(pskSlot << 8) | ssidSlot` pair:
    `0 -> (2, 3)`, `1 -> (8, 9)`, `2 -> (10, 11)`, `3 -> (12, 13)`.
    Returns `0xFFFF` if `profileIdx >= 4`. -/
def wifiSlotPair (profileIdx : UInt64) : UInt64 :=
  if profileIdx == 0 then ((3 : UInt64) <<< 8) ||| (2 : UInt64)
  else if profileIdx == 1 then ((9 : UInt64) <<< 8) ||| (8 : UInt64)
  else if profileIdx == 2 then ((11 : UInt64) <<< 8) ||| (10 : UInt64)
  else if profileIdx == 3 then ((13 : UInt64) <<< 8) ||| (12 : UInt64)
  else 0xFFFF

/-- Sanitizes & packs `SILOCFG3` scalar configuration into a single `UInt64`:
    - `[0]`     = `auto_net`   (default `1`)
    - `[1]`     = `wifi_en`    (default `1`)
    - `[2]`     = `cell_en`    (default `1`)
    - `[15:8]`  = `cell_slot`  (`1` or `2`, default `1`)
    - `[23:16]` = `cell_pdp`   (`1`=IP default, `2`=IPV6)
    - `[55:24]` = `cell_rat`   (default `0x00000080` LTE; `0x000403FE` NR+LTE)
    - `[59:56]` = `haptic_lvl` (`0..2`, default `1` SOFT)
    - `[63:60]` = `home_tab`   (`0..4`, default `0` PHONE). -/
def packCfg3Meta (autoNet wifiEn cellEn cellSlot cellPdp cellRat hapticLvl homeTab : UInt64) : UInt64 :=
  let an := if autoNet != 0 then (1 : UInt64) else 0
  let wf := if wifiEn != 0 then (2 : UInt64) else 0
  let cl := if cellEn != 0 then (4 : UInt64) else 0
  let sl := if cellSlot == 1 || cellSlot == 2 then cellSlot else cfg3DefaultSlot
  let pd := if cellPdp == 1 || cellPdp == 2 then cellPdp else cfg3DefaultPdp
  let r32 := cellRat &&& b3Mask32
  let rt := if r32 == 0 then cfg3RatLte else r32
  let hp := if hapticLvl <= 2 then hapticLvl else cfg3DefaultHaptic
  let ht := if homeTab <= 4 then homeTab else cfg3DefaultHome
  an ||| wf ||| cl ||| (sl <<< 8) ||| (pd <<< 16) ||| (rt <<< 24) ||| (hp <<< 56) ||| (ht <<< 60)

def defaultCfg3Meta : UInt64 :=
  packCfg3Meta 1 1 1 cfg3DefaultSlot cfg3DefaultPdp cfg3RatLte cfg3DefaultHaptic cfg3DefaultHome

abbrev defaultCfg3MetaLit : UInt64 := 0x0100000080010107

theorem defaultCfg3Meta_eq_lit : defaultCfg3Meta = defaultCfg3MetaLit := by
  decide

@[inline]
private def validApnByte (b : UInt64) : Bool :=
  b >= 0x21 && b <= 0x7E

@[inline]
private def unpackCfg3Flags (meta64 : UInt64) : UInt64 := meta64 &&& cfg3FlagAllMask

/-- Returns `true` iff the given `SILOCFG3` flag bit is set in `meta64`. -/
@[inline]
def cfg3HasFlag (meta64 flagBit : UInt64) : Bool :=
  (meta64 &&& flagBit) != 0

/-- Sets or clears a single security flag bit within `cfg3FlagSecMask` (`bits [5:3]`),
    preserving all legacy radio/UI fields (`bits [2:0]` and `[63:6]`). -/
@[inline]
def cfg3SetFlag (meta64 flagBit : UInt64) (on : Bool) : UInt64 :=
  let bit := flagBit &&& cfg3FlagSecMask
  if on then meta64 ||| bit else meta64 &&& (bit ^^^ 0xFFFFFFFFFFFFFFFF)

/-- Updates all 3 security flag bits (`airplane`, `lockdown`, `devTrap` at bits `3..5`) in `meta64`,
    preserving `auto_net`/`wifi_en`/`cell_en` (`bits [2:0]`) and all fields in `bits [63:6]`. -/
def cfg3SetSecFlags (meta64 airplane lockdown devTrap : UInt64) : UInt64 :=
  let base := meta64 &&& (cfg3FlagSecMask ^^^ 0xFFFFFFFFFFFFFFFF)
  let ap := if airplane != 0 then cfg3FlagAirplane else 0
  let ld := if lockdown != 0 then cfg3FlagLockdown else 0
  let dt := if devTrap  != 0 then cfg3FlagDevTrap  else 0
  base ||| ap ||| ld ||| dt

/-- Extracts the 3-bit security flags field (`[0]=airplane, [1]=lockdown, [2]=devTrap`). -/
@[inline]
def cfg3GetSecFlags (meta64 : UInt64) : UInt64 :=
  (meta64 &&& cfg3FlagSecMask) >>> 3
@[inline]
private def unpackCfg3Slot (meta64 : UInt64) : UInt64 := (meta64 >>> 8) &&& 0xFF
@[inline]
private def unpackCfg3Pdp (meta64 : UInt64) : UInt64 := (meta64 >>> 16) &&& 0xFF
@[inline]
private def unpackCfg3Rat (meta64 : UInt64) : UInt64 := (meta64 >>> 24) &&& b3Mask32
@[inline]
private def unpackCfg3Haptic (meta64 : UInt64) : UInt64 := (meta64 >>> 56) &&& 0x0F
@[inline]
private def unpackCfg3Home (meta64 : UInt64) : UInt64 := (meta64 >>> 60) &&& 0x0F

private def wrTxDefaultApn (dstOff : UInt64) : BaseIO Unit := do
  wrTx8 (dstOff + 0) cfg3DefApnByte0
  wrTx8 (dstOff + 1) cfg3DefApnByte1
  wrTx8 (dstOff + 2) cfg3DefApnByte2
  wrTx8 (dstOff + 3) cfg3DefApnByte3
  zeroTxLoop (dstOff + 4) (cfg3MaxApnBytes - cfg3DefApnLen)

private partial def checkRxApnLoop (srcOff rem : UInt64) : BaseIO Bool := do
  if rem == 0 then return true
  let b ← rdRx8 srcOff
  if !validApnByte b then return false
  checkRxApnLoop (srcOff + 1) (rem - 1)

private partial def copyRxToTxLoop (srcOff dstOff rem : UInt64) : BaseIO Unit := do
  if rem == 0 then return ()
  let b ← rdRx8 srcOff
  wrTx8 dstOff b
  copyRxToTxLoop (srcOff + 1) (dstOff + 1) (rem - 1)

/-! ## 6. Public Exported C API (16 Exports — 0 New C Externs, 0 `lean.h` Changes) -/

/-- Returns `(1 << 32) | masterKeyFingerprint32` for `4 <= pinLen <= 8`, wiping the derived
    `@* SecretKey` via `lean_wipe_free_ctor(..., 0, 32)` before returning; `0` on invalid length. -/
@[export silo_secret_kdf_fingerprint]
def kdfFingerprintExport (pinPacked pinLen : UInt64) : UInt64 :=
  if pinLen < 4 || pinLen > 8 then 0
  else kdfFingerprintSecret pinPacked pinLen

/-- Authenticated Encrypt (`BLAKE3-XOF CTR=0,1` + `128-bit BLAKE3-MAC` under `@[secret]` + `@*`):
    - Reads `label[0..15]` from `rx_buf[0..15]` and `pt[0..ptLen-1]` from `rx_buf[16..16+ptLen-1]`.
    - Writes the complete **92-byte** sealed record `[magic=0x534C(2), slot(1), flags(1),
      nonce(8), label(16), ct(48), tag(16)]` into `tx_buf[0..91]`.
    - Returns `(1 << 63) | 92`, or `0` on invalid args. -/
@[export silo_secret_seal_slot]
def sealSlotExport (pinPacked pinLen slotId ptLen nonce : UInt64) : BaseIO UInt64 := do
  if pinLen < 4 || pinLen > 8 || slotId >= slotMaxCount || ptLen > slotMaxPtBytes then
    return 0
  let lbl0 ← rdRxU64LE 0
  let lbl1 ← rdRxU64LE 8
  let pt0  ← rdRxPtWord64 16 0 ptLen
  let pt1  ← rdRxPtWord64 16 1 ptLen
  let pt2  ← rdRxPtWord64 16 2 ptLen
  let pt3  ← rdRxPtWord64 16 3 ptLen
  let pt4  ← rdRxPtWord64 16 4 ptLen
  let pt5  ← rdRxPtWord64 16 5 ptLen
  let flags  := makeSlotFlags ptLen
  let hdr4   := makeSlotHdr4 slotId flags
  let ivWord := makeSlotIvWord slotId flags
  let enc0   := xofXorBlockSecret pinPacked pinLen nonce ivWord 0 pt0 pt1 pt2 pt3
  let enc1   := xofXorBlockSecret pinPacked pinLen nonce ivWord 1 pt4 pt5 0 0
  let ct0 := enc0.w0; let ct1 := enc0.w1; let ct2 := enc0.w2; let ct3 := enc0.w3
  let ct4 := enc1.w0; let ct5 := enc1.w1
  let mac := computeMacSecret pinPacked pinLen
    (macWord0 hdr4 nonce) (macWord1 nonce lbl0) (macWord2 lbl0 lbl1) (macWord3 lbl1 ct0)
    (macWord4 ct0 ct1)    (macWord5 ct1 ct2)    (macWord6 ct2 ct3)   (macWord7 ct3 ct4)
    (macWord8 ct4 ct5)    (macWord9 ct5)
  wrTxU32LE 0  hdr4
  wrTxU64LE 4  nonce
  wrTxU64LE 12 lbl0
  wrTxU64LE 20 lbl1
  wrTxU64LE 28 ct0
  wrTxU64LE 36 ct1
  wrTxU64LE 44 ct2
  wrTxU64LE 52 ct3
  wrTxU64LE 60 ct4
  wrTxU64LE 68 ct5
  wrTxU64LE 76 mac.w0
  wrTxU64LE 84 mac.w1
  return okBit63 ||| slotRecordBytes

/-- Authenticated Decrypt (`@[secret]` strict constant-time 128-bit BLAKE3-MAC verify + BLAKE3-XOF):
    - Reads the **92-byte** sealed record from `rx_buf[0..91]`.
    - Rejects any 1-bit tamper in `magic`/`slot`/`flags`/`nonce`/`label`/`ct`/`tag` or wrong PIN
      by wiping `tx_buf[0..63]` to zero and returning `0`.
    - On authentic match, writes `label[0..15]` to `tx_buf[0..15]` and `pt[0..47]` to `tx_buf[16..63]`
      and returns `(1 << 63) | (expectedSlot << 32) | ptLen`. -/
@[export silo_secret_open_slot]
def openSlotExport (pinPacked pinLen expectedSlot : UInt64) : BaseIO UInt64 := do
  if pinLen < 4 || pinLen > 8 || expectedSlot >= slotMaxCount then
    zeroTxLoop 0 64
    return 0
  let hdr4  ← rdRxU32LE 0
  let magic := hdr4 &&& 0xFFFF
  let rSlot := (hdr4 >>> 16) &&& 0xFF
  let flags := (hdr4 >>> 24) &&& 0xFF
  let ptLen := flags &&& 0x3F
  if (magic ^^^ slotMagic16) > 0 || (rSlot ^^^ expectedSlot) > 0 ||
     (flags &&& slotFlagOccupied) < 1 || ptLen > slotMaxPtBytes then
    zeroTxLoop 0 64
    return 0
  let nonce ← rdRxU64LE 4
  let lbl0  ← rdRxU64LE 12
  let lbl1  ← rdRxU64LE 20
  let ct0   ← rdRxU64LE 28
  let ct1   ← rdRxU64LE 36
  let ct2   ← rdRxU64LE 44
  let ct3   ← rdRxU64LE 52
  let ct4   ← rdRxU64LE 60
  let ct5   ← rdRxU64LE 68
  let tagLo ← rdRxU64LE 76
  let tagHi ← rdRxU64LE 84
  let verdict := verifyMacCtSecret pinPacked pinLen
    (macWord0 hdr4 nonce) (macWord1 nonce lbl0) (macWord2 lbl0 lbl1) (macWord3 lbl1 ct0)
    (macWord4 ct0 ct1)    (macWord5 ct1 ct2)    (macWord6 ct2 ct3)   (macWord7 ct3 ct4)
    (macWord8 ct4 ct5)    (macWord9 ct5)        tagLo tagHi
  if verdict < 1 then
    zeroTxLoop 0 64
    return 0
  let ivWord := makeSlotIvWord rSlot flags
  let dec0   := xofXorBlockSecret pinPacked pinLen nonce ivWord 0 ct0 ct1 ct2 ct3
  let dec1   := xofXorBlockSecret pinPacked pinLen nonce ivWord 1 ct4 ct5 0 0
  wrTxU64LE 0  lbl0
  wrTxU64LE 8  lbl1
  wrTxU64LE 16 dec0.w0
  wrTxU64LE 24 dec0.w1
  wrTxU64LE 32 dec0.w2
  wrTxU64LE 40 dec0.w3
  wrTxU64LE 48 dec1.w0
  wrTxU64LE 56 dec1.w1
  return okBit63 ||| (expectedSlot <<< 32) ||| ptLen

/-- Zeroizes `byteLen` bytes of `tx_buf` starting at `startOff` (clamped inside `[0, 512)`).
    Returns exact number of bytes wiped to `0x00`. -/
@[export silo_secret_zeroize_buf]
def zeroizeBufExport (startOff byteLen : UInt32) : BaseIO UInt32 := do
  let s := startOff.toUInt64
  if s >= svl1MaxFrame then return 0
  let avail := svl1MaxFrame - s
  let n := if byteLen.toUInt64 <= avail then byteLen.toUInt64 else avail
  zeroTxLoop s n
  return n.toUInt32

@[export silo_secret_svl1_build_hdr]
def svl1BuildHdrExport (cmdType seq payloadLen crc16 : UInt32) : UInt64 :=
  buildSvl1Hdr cmdType.toUInt64 seq.toUInt64 payloadLen.toUInt64 crc16.toUInt64

@[export silo_secret_svl1_parse_hdr]
def svl1ParseHdrExport (hdrWord : UInt64) : UInt64 :=
  parseSvl1Hdr hdrWord

/-- Validates a complete `SVL1` (`"VL"`) frame in `rx_buf[0..frameLen-1]` (magic + cmd/len + CRC-16).
    Returns `(1 << 63) | (payloadLen << 16) | (seq << 8) | cmdType`, or error `1..4`. -/
@[export silo_secret_svl1_validate_rx]
def svl1ValidateRxExport (frameLen : UInt32) : BaseIO UInt64 := do
  let flen := frameLen.toUInt64
  if flen < svl1HdrBytes || flen > svl1MaxFrame then
    return vlErrBadLen
  let hdrWord ← rdRxU64LE 0
  let parsed  := parseSvl1Hdr hdrWord
  if (parsed >>> 63) == 0 then
    return parsed
  let cmd  := parsed &&& 0xFF
  let seq  := (parsed >>> 8) &&& 0xFF
  let plen := (parsed >>> 16) &&& 0xFFFF
  let want := (parsed >>> 32) &&& 0xFFFF
  if svl1HdrBytes + plen != flen then
    return vlErrBadLen
  let c0 ← crc16RxLoop 0 6 0xFFFF
  let c1 ← crc16RxLoop 8 plen c0
  if c1 != want then
    return vlErrBadCrc
  return okBit63 ||| (plen <<< 16) ||| (seq <<< 8) ||| cmd

/-- Writes the 8-byte `SVL1` header into `tx_buf[0..7]` with computed CRC-16-CCITT over
    `tx_buf[0..5] || tx_buf[8..8+payloadLen-1]` and returns total frame length `8 + payloadLen` (or `0`). -/
@[export silo_secret_svl1_finish_tx]
def svl1FinishTxExport (cmdType seq payloadLen : UInt32) : BaseIO UInt32 := do
  let cmd  := cmdType.toUInt64 &&& 0xFF
  let sq   := seq.toUInt64 &&& 0xFF
  let plen := payloadLen.toUInt64 &&& 0xFFFF
  if !validSvl1CmdAndLen cmd plen then return 0
  wrTx8 0 svl1Magic0
  wrTx8 1 svl1Magic1
  wrTx8 2 cmd
  wrTx8 3 sq
  wrTx8 4 (plen &&& 0xFF)
  wrTx8 5 ((plen >>> 8) &&& 0xFF)
  let c0 ← crc16TxLoop 0 6 0xFFFF
  let c1 ← crc16TxLoop 8 plen c0
  wrTx8 6 (c1 &&& 0xFF)
  wrTx8 7 ((c1 >>> 8) &&& 0xFF)
  return (svl1HdrBytes + plen).toUInt32

/-- Convenience builder for 8-byte `SVL1` ACK frames (`UNLOCK`, `LOCK`, `PUT`, `DELETE`, `IMPORT`). -/
@[export silo_secret_svl1_build_ack8]
def svl1BuildAck8Export (ackType seq w0 w1 : UInt32) : BaseIO UInt32 := do
  wrTxU32LE 8  w0.toUInt64
  wrTxU32LE 12 w1.toUInt64
  svl1FinishTxExport ackType seq 8

/-- Convenience builder for 24-byte `VL_ACK_STATUS` (`0x81`, 16 B payload) in `tx_buf`.
    Byte 9 carries `occMask[7:0]`, byte 10 carries `slotMaxCount (16)`, byte 11 carries `occMask[15:8]`
    (backward-compatible with 8-slot callers when slots `8..15` are empty). -/
@[export silo_secret_svl1_build_status_ack]
def svl1BuildStatusAckExport (seq unlocked occupiedMask wipeCount keyFp32 : UInt32) : BaseIO UInt32 := do
  let occ := occupiedMask.toUInt64
  wrTx8 8  (if unlocked != 0 then 1 else 0)
  wrTx8 9  (occ &&& 0xFF)
  wrTx8 10 slotMaxCount
  wrTx8 11 ((occ >>> 8) &&& 0xFF)
  wrTxU32LE 12 wipeCount.toUInt64
  wrTxU32LE 16 keyFp32.toUInt64
  wrTxU32LE 20 vlStatusMagic
  svl1FinishTxExport vlAckStatus.toUInt32 seq 16

/-- Returns the exact byte offset of AEAD slot `0..15` inside the 4096 B `SILOVLT1` UFS block
    (`32..676` for `0..7`, `864..1508` for `8..15`, or `0` on invalid slot ID). -/
@[export silo_secret_slot_offset]
def slotOffsetExport (slotId : UInt32) : UInt32 :=
  (vltSlotOffset slotId.toUInt64).toUInt32

/-- Returns `1` iff `(ver, occMask)` is a valid `SILOVLT1` v1/v2 (`occMask <= 0xFF`) or
    v3 (`occMask <= 0xFFFF`) header; `0` otherwise. -/
@[export silo_secret_vlt_check_header]
def vltCheckHeaderExport (ver occMask : UInt32) : UInt32 :=
  if vltHeaderValid ver.toUInt64 occMask.toUInt64 then 1 else 0

/-- Returns `(pskSlot << 8) | ssidSlot` for saved Wi-Fi profile `0..3`
    (`0x0302`, `0x0908`, `0x0B0A`, `0x0D0C`), or `0xFFFF` if out of range. -/
@[export silo_secret_wifi_slot_pair]
def wifiSlotPairExport (profileIdx : UInt32) : UInt32 :=
  (wifiSlotPair profileIdx.toUInt64).toUInt32

/-- Packs & sanitizes `SILOCFG3` scalar fields into a single `UInt64` (zero heap allocation). -/
@[export silo_secret_cfg3_pack_meta]
def cfg3PackMetaExport
    (autoNet wifiEn cellEn cellSlot cellPdp cellRat hapticLvl homeTab : UInt32) : UInt64 :=
  packCfg3Meta autoNet.toUInt64 wifiEn.toUInt64 cellEn.toUInt64
    cellSlot.toUInt64 cellPdp.toUInt64 cellRat.toUInt64
    hapticLvl.toUInt64 homeTab.toUInt64

/-- Returns the default packed `SILOCFG3` metadata (`auto_net=1, wifi_en=1, cell_en=1,
    cell_slot=1, cell_pdp=1 (IP), cell_rat=0x00000080 (LTE), haptic_lvl=1, home_tab=0`). -/
@[export silo_secret_cfg3_default_meta]
def cfg3DefaultMetaExport : BaseIO UInt64 :=
  return defaultCfg3MetaLit

/-- Serializes a 64-byte `SILOCFG3` record into `tx_buf[0..63]` (for `SILOVLT1[800..863]`).
    Reads `cell_apn[0..apnLen-1]` from `rx_buf[0..apnLen-1]` (sanitized printable non-space ASCII;
    falls back to `"h2g2"` if `apnLen == 0`, `apnLen > 32`, or any byte is invalid). Returns `64`. -/
@[export silo_secret_cfg3_write_tx]
def cfg3WriteTxExport (meta64 : UInt64) (apnLen : UInt32) : BaseIO UInt32 := do
  let m0 := packCfg3Meta
    (meta64 &&& cfg3FlagAutoNet)
    (meta64 &&& cfg3FlagWifiEn)
    (meta64 &&& cfg3FlagCellEn)
    (unpackCfg3Slot meta64)
    (unpackCfg3Pdp meta64)
    (unpackCfg3Rat meta64)
    (unpackCfg3Haptic meta64)
    (unpackCfg3Home meta64)
  let m := m0 ||| (meta64 &&& cfg3FlagSecMask)
  wrTxU32LE 0 cfg3MagicLo
  wrTxU32LE 4 cfg3MagicHi
  wrTx8 8  cfg3Version
  wrTx8 9  (unpackCfg3Flags m)
  wrTx8 10 (unpackCfg3Slot m)
  wrTx8 11 (unpackCfg3Pdp m)
  wrTxU32LE 12 (unpackCfg3Rat m)
  wrTx8 16 (unpackCfg3Haptic m)
  wrTx8 17 (unpackCfg3Home m)
  wrTx8 19 0
  let alen := apnLen.toUInt64
  let apnOk ←
    if alen >= 1 && alen <= cfg3MaxApnBytes then checkRxApnLoop 0 alen
    else pure false
  if apnOk then
    wrTx8 18 alen
    copyRxToTxLoop 0 20 alen
    zeroTxLoop (20 + alen) (cfg3MaxApnBytes - alen)
  else
    wrTx8 18 cfg3DefApnLen
    wrTxDefaultApn 20
  zeroTxLoop 52 12
  return vltCfg3Bytes.toUInt32

/-- Decodes a 64-byte `SILOCFG3` record from `rx_buf[0..63]` (copied from `SILOVLT1[800..863]`).
    - Writes sanitized NUL-padded `cell_apn[0..31]` to `tx_buf[0..31]`, `apnLen` to `tx_buf[32]`,
      and `magicValid` (`1` = `SILOCFG3` decoded, `0` = legacy v1/v2 fallback) to `tx_buf[33]`.
    - When `SILOCFG3` magic is absent (v1/v2 block), returns defaults with `auto_net = (v2AutoNet != 0)`
      and APN `"h2g2"`.
    - Zero heap allocation; zero plaintext PSKs ever touch `SILOCFG3`. -/
@[export silo_secret_cfg3_read_rx]
def cfg3ReadRxExport (v2AutoNet : UInt32) : BaseIO UInt64 := do
  let mLo ← rdRxU32LE 0
  let mHi ← rdRxU32LE 4
  let ver ← rdRx8 8
  if mLo == cfg3MagicLo && mHi == cfg3MagicHi && ver == cfg3Version then
    let fl   ← rdRx8 9
    let slot ← rdRx8 10
    let pdp  ← rdRx8 11
    let rat  ← rdRxU32LE 12
    let hapt ← rdRx8 16
    let home ← rdRx8 17
    let alen ← rdRx8 18
    let apnOk ←
      if alen >= 1 && alen <= cfg3MaxApnBytes then checkRxApnLoop 20 alen
      else pure false
    if apnOk then
      copyRxToTxLoop 20 0 alen
      zeroTxLoop alen (cfg3MaxApnBytes - alen)
      wrTx8 32 alen
    else
      wrTxDefaultApn 0
      wrTx8 32 cfg3DefApnLen
    wrTx8 33 1
    let base := packCfg3Meta (fl &&& cfg3FlagAutoNet) (fl &&& cfg3FlagWifiEn) (fl &&& cfg3FlagCellEn)
      slot pdp rat hapt home
    return base ||| (fl &&& cfg3FlagSecMask)
  else
    wrTxDefaultApn 0
    wrTx8 32 cfg3DefApnLen
    wrTx8 33 0
    return packCfg3Meta (if v2AutoNet != 0 then 1 else 0) 1 1
      cfg3DefaultSlot cfg3DefaultPdp cfg3RatLte cfg3DefaultHaptic cfg3DefaultHome

/-- Returns `1` iff `cfg3FlagAirplane` (bit 3 = `8`) is set in `meta64`, else `0`. -/
@[export silo_secret_cfg3_get_airplane]
def cfg3GetAirplaneExport (meta64 : UInt64) : UInt32 :=
  if cfg3HasFlag meta64 cfg3FlagAirplane then 1 else 0

/-- Returns `1` iff `cfg3FlagLockdown` (bit 4 = `16`) is set in `meta64`, else `0`. -/
@[export silo_secret_cfg3_get_lockdown]
def cfg3GetLockdownExport (meta64 : UInt64) : UInt32 :=
  if cfg3HasFlag meta64 cfg3FlagLockdown then 1 else 0

/-- Returns `1` iff `cfg3FlagDevTrap` (bit 5 = `32`) is set in `meta64`, else `0`. -/
@[export silo_secret_cfg3_get_devtrap]
def cfg3GetDevTrapExport (meta64 : UInt64) : UInt32 :=
  if cfg3HasFlag meta64 cfg3FlagDevTrap then 1 else 0

/-- Returns packed 3-bit security flags (`[0]=airplane, [1]=lockdown, [2]=devTrap`). -/
@[export silo_secret_cfg3_get_sec_flags]
def cfg3GetSecFlagsExport (meta64 : UInt64) : UInt32 :=
  (cfg3GetSecFlags meta64).toUInt32

/-- Updates the 3 backward-compatible security flags (`bits [5:3]`) without touching
    `auto_net`/`wifi_en`/`cell_en` (`bits [2:0]`) or any higher `SILOCFG3` field (`bits [63:6]`). -/
@[export silo_secret_cfg3_set_sec_flags]
def cfg3SetSecFlagsExport (meta64 : UInt64) (airplane lockdown devTrap : UInt32) : UInt64 :=
  cfg3SetSecFlags meta64 airplane.toUInt64 lockdown.toUInt64 devTrap.toUInt64

/-- Sets or clears a single security flag bit (masked strictly to `cfg3FlagSecMask = 0x38`). -/
@[export silo_secret_cfg3_set_flag]
def cfg3SetFlagExport (meta64 : UInt64) (flagBit on : UInt32) : UInt64 :=
  cfg3SetFlag meta64 flagBit.toUInt64 (on != 0)

/-! ## 7. Kernel-Checked `decide` Proof Bundles -/

/-- Pure AEAD seal + open verification helper for kernel-checked `decide` round-trip & tamper proofs. -/
private def aeadSelfTest
    (pinSeal pinOpen slotSeal slotOpen ptLen nonce : UInt64)
    (lbl0 lbl1 pt0 pt1 pt2 pt3 pt4 pt5 : UInt64)
    (flipSlot flipFlags flipNonce flipLbl flipCt flipTag : UInt64) : UInt64 :=
  let flags  := makeSlotFlags ptLen
  let hdr4   := makeSlotHdr4 slotSeal flags
  let ivWord := makeSlotIvWord slotSeal flags
  let enc0   := xofXorBlockSecret pinSeal 4 nonce ivWord 0 pt0 pt1 pt2 pt3
  let enc1   := xofXorBlockSecret pinSeal 4 nonce ivWord 1 pt4 pt5 0 0
  let ct0 := enc0.w0; let ct1 := enc0.w1; let ct2 := enc0.w2; let ct3 := enc0.w3
  let ct4 := enc1.w0; let ct5 := enc1.w1
  let mac := computeMacSecret pinSeal 4
    (macWord0 hdr4 nonce) (macWord1 nonce lbl0) (macWord2 lbl0 lbl1) (macWord3 lbl1 ct0)
    (macWord4 ct0 ct1)    (macWord5 ct1 ct2)    (macWord6 ct2 ct3)   (macWord7 ct3 ct4)
    (macWord8 ct4 ct5)    (macWord9 ct5)
  -- Apply optional 1-bit tamper masks to test INT-CTXT rejection across every field
  let hdr4'  := makeSlotHdr4 (slotOpen ^^^ flipSlot) (flags ^^^ flipFlags)
  let nonce' := nonce ^^^ flipNonce
  let lbl0'  := lbl0 ^^^ flipLbl
  let ct2'   := ct2 ^^^ flipCt
  let tagLo' := mac.w0 ^^^ flipTag
  let tagHi' := mac.w1
  let ok := verifyMacCtSecret pinOpen 4
    (macWord0 hdr4' nonce') (macWord1 nonce' lbl0') (macWord2 lbl0' lbl1) (macWord3 lbl1 ct0)
    (macWord4 ct0 ct1)      (macWord5 ct1 ct2')     (macWord6 ct2' ct3)   (macWord7 ct3 ct4)
    (macWord8 ct4 ct5)      (macWord9 ct5)          tagLo' tagHi'
  if ok < 1 then 0
  else
    let iv' := makeSlotIvWord (slotOpen ^^^ flipSlot) (flags ^^^ flipFlags)
    let dec0 := xofXorBlockSecret pinOpen 4 nonce' iv' 0 ct0 ct1 ct2' ct3
    let dec1 := xofXorBlockSecret pinOpen 4 nonce' iv' 1 ct4 ct5 0 0
    let diffAll :=
      (dec0.w0 ^^^ pt0) ||| (dec0.w1 ^^^ pt1) ||| (dec0.w2 ^^^ pt2) ||| (dec0.w3 ^^^ pt3) |||
      (dec1.w0 ^^^ pt4) ||| (dec1.w1 ^^^ pt5)
    if diffAll < 1 then 1 else 2

set_option maxRecDepth 262144 in
/-- Kernel-checked BLAKE3 AEAD round-trip proof: sealing 48 bytes with PIN `1337` and opening
    recovers all 6 plaintext `UInt64` words bit-for-bit. -/
theorem secret_store_aead_roundtrip_proof :
    aeadSelfTest 0x1337 0x1337 3 3 48 0x0102030405060708
      0x6B73705F69666977 0x0000000000000031
      0x1111222233334444 0x5555666677778888 0x9999AAAABBBBCCCC
      0xDDDDEEEEFFFF0000 0x123456789ABCDEF0 0xFEDCBA9876543210
      0 0 0 0 0 0 = 1 := by decide

set_option maxRecDepth 262144 in
/-- Kernel-checked 1-bit tamper rejection across slot, flags, and nonce. -/
theorem secret_store_aead_tamper_hdr_nonce_proofs :
    aeadSelfTest 0x1337 0x1337 3 3 48 0x0102030405060708
      0x6B73705F69666977 0 0x1122334455667788 0 0 0 0 0 1 0 0 0 0 0 = 0 ∧
    aeadSelfTest 0x1337 0x1337 3 3 48 0x0102030405060708
      0x6B73705F69666977 0 0x1122334455667788 0 0 0 0 0 0 1 0 0 0 0 = 0 ∧
    aeadSelfTest 0x1337 0x1337 3 3 48 0x0102030405060708
      0x6B73705F69666977 0 0x1122334455667788 0 0 0 0 0 0 0 1 0 0 0 = 0 := by decide

set_option maxRecDepth 262144 in
/-- Kernel-checked 1-bit tamper rejection across label, ciphertext, 128-bit MAC tag, and wrong PIN. -/
theorem secret_store_aead_tamper_body_pin_proofs :
    aeadSelfTest 0x1337 0x1337 3 3 48 0x0102030405060708
      0x6B73705F69666977 0 0x1122334455667788 0 0 0 0 0 0 0 0 1 0 0 = 0 ∧
    aeadSelfTest 0x1337 0x1337 3 3 48 0x0102030405060708
      0x6B73705F69666977 0 0x1122334455667788 0 0 0 0 0 0 0 0 0 1 0 = 0 ∧
    aeadSelfTest 0x1337 0x1337 3 3 48 0x0102030405060708
      0x6B73705F69666977 0 0x1122334455667788 0 0 0 0 0 0 0 0 0 0 1 = 0 ∧
    aeadSelfTest 0x1337 0x1338 3 3 48 0x0102030405060708
      0x6B73705F69666977 0 0x1122334455667788 0 0 0 0 0 0 0 0 0 0 0 = 0 := by decide

set_option maxRecDepth 4096 in
/-- Kernel-checked `SVL1` (`"VL"`) CRC-16-CCITT canonical vector (`"123456789" == 0x29B1`),
    magic disjointness from `SBP1`/`SNT1`/`SWF1`/`SMD1`/`SCM1`, header round-trip, and rejection. -/
theorem svl1_crc16_disjoint_and_framing_proofs :
    -- Canonical CRC-16-CCITT-FALSE ("123456789" == 0x29B1)
    crc16Byte (crc16Byte (crc16Byte (crc16Byte (crc16Byte
      (crc16Byte (crc16Byte (crc16Byte (crc16Byte 0xFFFF 0x31) 0x32) 0x33) 0x34)
      0x35) 0x36) 0x37) 0x38) 0x39 = 0x29B1 ∧
    -- SVL1 ("VL") magic disjoint from all 5 sibling USB-C binary protocols
    (svl1Magic0 != sbp1Magic0 || svl1Magic1 != sbp1Magic1) ∧
    (svl1Magic0 != snt1Magic0 || svl1Magic1 != snt1Magic1) ∧
    (svl1Magic0 != swf1Magic0 || svl1Magic1 != swf1Magic1) ∧
    (svl1Magic0 != smd1Magic0 || svl1Magic1 != smd1Magic1) ∧
    (svl1Magic0 != scm1Magic0 || svl1Magic1 != scm1Magic1) ∧
    -- Valid PUT (66 B) & IMPORT (92 B) header round-trips
    parseSvl1Hdr (buildSvl1Hdr vlCmdPut 7 66 0xABCD) =
      (okBit63 ||| ((0xABCD : UInt64) <<< 32) ||| ((66 : UInt64) <<< 16) ||| ((7 : UInt64) <<< 8) ||| vlCmdPut) ∧
    parseSvl1Hdr (buildSvl1Hdr vlCmdImport 2 92 0x1234) =
      (okBit63 ||| ((0x1234 : UInt64) <<< 32) ||| ((92 : UInt64) <<< 16) ||| ((2 : UInt64) <<< 8) ||| vlCmdImport) ∧
    -- Rejects bad magic, bad cmd, bad payloadLen
    parseSvl1Hdr 0x000000000001444D = vlErrBadMagic ∧
    parseSvl1Hdr (buildSvl1Hdr 0x7F 0 0 0) = vlErrBadCmd ∧
    parseSvl1Hdr (buildSvl1Hdr vlCmdImport 0 88 0) = vlErrBadLen ∧
    -- Accepts both legacy 8-slot (164 B) and v3 16-slot (324 B) VL_ACK_LIST payloads
    validSvl1CmdAndLen vlAckList 164 = true ∧
    validSvl1CmdAndLen vlAckList 324 = true ∧
    validSvl1CmdAndLen vlAckList 160 = false := by decide

/-- Pure non-overlapping interval check `[s1, s1+n1)` vs `[s2, s2+n2)`. -/
private def rangesDisjoint (s1 n1 s2 n2 : UInt64) : Bool :=
  (s1 + n1 <= s2) || (s2 + n2 <= s1)

set_option maxRecDepth 8192 in
/-- Kernel-checked `SILOVLT1` v3 16-slot layout proofs:
    - All 16 slot ranges `[off, off+92)` are pairwise disjoint and never overlap
      the header `[0..31]`, v2 PIN/auto_net metadata `[768..799]`, `SILOCFG3` `[800..863]`,
      or BLAKE3 tag `[4088..4095]`.
    - Slots `0..7` remain at their exact v1/v2 offsets `[32..767]`.
    - Slots `8..15` occupy `[864..1599]` strictly inside the 4096 B UFS block.
    - All 4 saved Wi-Fi slot pairs `(2/3, 8/9, 10/11, 12/13)` are unique, valid, and disjoint. -/
theorem vlt_v3_layout_and_backward_compat_proofs :
    -- Exact contiguous region boundaries
    (vltHeaderOff + vltHeaderBytes == vltSlotsLoOff) ∧
    (vltSlotsLoOff + vltSlotsLoBytes == vltV2MetaOff) ∧
    (vltV2MetaOff + vltV2MetaBytes == vltCfg3Off) ∧
    (vltCfg3Off + vltCfg3Bytes == vltSlotsHiOff) ∧
    (vltSlotsHiOff + vltSlotsHiBytes <= vltTagOff) ∧
    (vltTagOff + vltTagBytes == vltBlockBytes) ∧
    -- Magic split consistency ("SILOCFG3" LE)
    ((cfg3Magic &&& b3Mask32) == cfg3MagicLo) ∧
    (((cfg3Magic >>> 32) &&& b3Mask32) == cfg3MagicHi) ∧
    -- Backward-compatible v1/v2/v3 header validation
    (vltHeaderValid 1 0x00 = true) ∧
    (vltHeaderValid 1 0xFF = true) ∧
    (vltHeaderValid 1 0x100 = false) ∧
    (vltHeaderValid 2 0xFF = true) ∧
    (vltHeaderValid 2 0x100 = false) ∧
    (vltHeaderValid 3 0xFFFF = true) ∧
    (vltHeaderValid 3 0x10000 = false) ∧
    (vltHeaderValid 4 0 = false) ∧
    -- Exact slot 0, 7, 8, 15, and OOB offsets
    (vltSlotOffset 0 = 32) ∧
    (vltSlotOffset 7 = 676) ∧
    (vltSlotOffset 8 = 864) ∧
    (vltSlotOffset 15 = 1508) ∧
    (vltSlotOffset 16 = 0) ∧
    -- All 16 slots avoid header, v2 metadata, cfg3, and tag
    (∀ i : Fin 16,
      let o := vltSlotOffset (UInt64.ofNat i.val)
      rangesDisjoint o slotRecordBytes vltHeaderOff vltHeaderBytes = true ∧
      rangesDisjoint o slotRecordBytes vltV2MetaOff vltV2MetaBytes = true ∧
      rangesDisjoint o slotRecordBytes vltCfg3Off   vltCfg3Bytes   = true ∧
      rangesDisjoint o slotRecordBytes vltTagOff    vltTagBytes    = true ∧
      o + slotRecordBytes <= vltTagOff) ∧
    -- All pairs of distinct slots among 0..15 are strictly disjoint
    (∀ i j : Fin 16, i ≠ j →
      rangesDisjoint (vltSlotOffset (UInt64.ofNat i.val)) slotRecordBytes
                     (vltSlotOffset (UInt64.ofNat j.val)) slotRecordBytes = true) ∧
    -- 4 saved Wi-Fi slot pairs (2/3, 8/9, 10/11, 12/13) are valid and mutually disjoint
    (wifiSlotPair 0 = 0x0302) ∧
    (wifiSlotPair 1 = 0x0908) ∧
    (wifiSlotPair 2 = 0x0B0A) ∧
    (wifiSlotPair 3 = 0x0D0C) ∧
    (wifiSlotPair 4 = 0xFFFF) ∧
    (∀ p q : Fin 4, p ≠ q →
      let pp := wifiSlotPair (UInt64.ofNat p.val)
      let pq := wifiSlotPair (UInt64.ofNat q.val)
      (pp &&& (0xFF : UInt64)) != (pq &&& (0xFF : UInt64)) &&
      (pp &&& (0xFF : UInt64)) != ((pq >>> 8) &&& (0xFF : UInt64)) &&
      ((pp >>> 8) &&& (0xFF : UInt64)) != (pq &&& (0xFF : UInt64)) &&
      ((pp >>> 8) &&& (0xFF : UInt64)) != ((pq >>> 8) &&& (0xFF : UInt64))) := by decide

/-- Kernel-checked `SILOCFG3` pack/unpack round-trip, default values, and field clamping proofs. -/
theorem cfg3_pack_unpack_roundtrip_proofs :
    let d := defaultCfg3Meta
    let n := packCfg3Meta 0 1 1 2 2 cfg3RatNrLte 2 4
    let clamped := packCfg3Meta 9 0 5 9 9 0 9 9
    -- Defaults: auto_net=1, wifi_en=1, cell_en=1, slot=1, pdp=1(IP), rat=LTE(0x80), haptic=1, home=0
    (unpackCfg3Flags d = 0x07) ∧
    (unpackCfg3Slot d = 1) ∧
    (unpackCfg3Pdp d = 1) ∧
    (unpackCfg3Rat d = 0x00000080) ∧
    (unpackCfg3Haptic d = 1) ∧
    (unpackCfg3Home d = 0) ∧
    -- NR+LTE + IPV6 + slot 2 + haptic=2 + home=4 exact round-trip
    (unpackCfg3Flags n = 0x06) ∧
    (unpackCfg3Slot n = 2) ∧
    (unpackCfg3Pdp n = 2) ∧
    (unpackCfg3Rat n = 0x000403FE) ∧
    (unpackCfg3Haptic n = 2) ∧
    (unpackCfg3Home n = 4) ∧
    -- Out-of-range inputs sanitize safely to defaults
    (unpackCfg3Flags clamped = 0x05) ∧
    (unpackCfg3Slot clamped = 1) ∧
    (unpackCfg3Pdp clamped = 1) ∧
    (unpackCfg3Rat clamped = 0x00000080) ∧
    (unpackCfg3Haptic clamped = 1) ∧
    (unpackCfg3Home clamped = 0) ∧
    -- Valid APN bytes accepted, control/space rejected
    (validApnByte cfg3DefApnByte0 = true) ∧
    (validApnByte cfg3DefApnByte1 = true) ∧
    (validApnByte cfg3DefApnByte2 = true) ∧
    (validApnByte cfg3DefApnByte3 = true) ∧
    (validApnByte 0x00 = false) ∧
    (validApnByte 0x20 = false) ∧
    (validApnByte 0x7F = false) := by decide

/-- Kernel-checked `SILOCFG3` backward-compatible security flag bit proofs (`bits [5:3]`):
    - Exact bit values (`8`, `16`, `32`), disjoint from each other and from legacy bits `[2:0]`.
    - Default metadata remains `0x07` (`airplane=0, lockdown=0, devTrap=0`).
    - Setting/clearing any combination of the 3 bits preserves legacy `[2:0]` and `[63:6]`.
    - `cfg3SetFlag` ignores bits outside `cfg3FlagSecMask (0x38)`. -/
theorem cfg3_sec_flags_roundtrip_and_compat_proofs :
    let d := defaultCfg3Meta
    let base := packCfg3Meta 1 0 1 2 2 cfg3RatNrLte 2 4
    let sAll := cfg3SetSecFlags base 1 1 1
    let sLd  := cfg3SetSecFlags base 0 1 0
    let sClr := cfg3SetSecFlags sAll 0 0 0
    let sAp  := cfg3SetFlag base cfg3FlagAirplane true
    let sBad := cfg3SetFlag base 0x07 true
    (cfg3FlagAirplane = 8) ∧
    (cfg3FlagLockdown = 16) ∧
    (cfg3FlagDevTrap  = 32) ∧
    ((cfg3FlagAirplane &&& cfg3FlagLockdown) = 0) ∧
    ((cfg3FlagAirplane &&& cfg3FlagDevTrap) = 0) ∧
    ((cfg3FlagLockdown &&& cfg3FlagDevTrap) = 0) ∧
    ((cfg3FlagSecMask  &&& cfg3DefaultFlags) = 0) ∧
    (cfg3FlagSecMask ||| cfg3DefaultFlags = cfg3FlagAllMask) ∧
    -- Default metadata keeps legacy 0x07 with all 3 security flags cleared
    (unpackCfg3Flags d = 0x07) ∧
    (cfg3GetSecFlags d = 0) ∧
    (cfg3HasFlag d cfg3FlagAirplane = false) ∧
    (cfg3HasFlag d cfg3FlagLockdown = false) ∧
    (cfg3HasFlag d cfg3FlagDevTrap  = false) ∧
    -- All 3 flags set preserves base[2:0] and base[63:6]
    (cfg3GetSecFlags sAll = 0x07) ∧
    (unpackCfg3Flags sAll = 0x3D) ∧
    (unpackCfg3Slot sAll = 2) ∧
    (unpackCfg3Pdp sAll = 2) ∧
    (unpackCfg3Rat sAll = cfg3RatNrLte) ∧
    (unpackCfg3Haptic sAll = 2) ∧
    (unpackCfg3Home sAll = 4) ∧
    -- Single flag toggle & clear round-trip
    (cfg3HasFlag sLd cfg3FlagAirplane = false) ∧
    (cfg3HasFlag sLd cfg3FlagLockdown = true) ∧
    (cfg3HasFlag sLd cfg3FlagDevTrap  = false) ∧
    (sClr = base) ∧
    (cfg3SetFlag sAp cfg3FlagAirplane false = base) ∧
    -- Non-security bit mask rejected by cfg3SetFlag
    (sBad = base) ∧
    -- Exhaustive check over all 8 combinations of (airplane, lockdown, devTrap)
    (∀ i : Fin 8,
      let ap := (UInt64.ofNat i.val) &&& 1
      let ld := ((UInt64.ofNat i.val) >>> 1) &&& 1
      let dt := ((UInt64.ofNat i.val) >>> 2) &&& 1
      let m  := cfg3SetSecFlags base ap ld dt
      cfg3GetSecFlags m = UInt64.ofNat i.val ∧
      (m &&& (cfg3FlagSecMask ^^^ 0xFFFFFFFFFFFFFFFF)) = (base &&& (cfg3FlagSecMask ^^^ 0xFFFFFFFFFFFFFFFF))) := by decide

set_option maxRecDepth 262144 in
/-- Kernel-checked AEAD round-trip proof on an extended v3 slot (`slot 13`, Wi-Fi profile 3 PSK). -/
theorem secret_store_aead_slot13_roundtrip_proof :
    aeadSelfTest 0x1337 0x1337 13 13 32 0x0A0B0C0D0E0F1011
      0x335F6B73705F6677 0
      0x0123456789ABCDEF 0xFEDCBA9876543210 0x13579BDF2468ACE0 0x0ECA8642FDB97531
      0 0 0 0 0 0 0 0 = 1 := by decide

end SiloSecretStore
