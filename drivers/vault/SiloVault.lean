import Init.Data.CT

/-! # SiloVault — Encrypted UFS Vault (`@[secret]` + `@*` Unique Handles + Pure-Lean BLAKE3)

Showcases the unified **`lean4-secret-handles`** Lean 4 compiler (`uniqueness-v2-handles` +
`secret-v1` + ARM64 `lean.h`) in bare-metal ARM64 EL2 production code on Google Pixel 9 Pro XL
(`komodo`, Tensor G4 / `zumapro`):

  1. **Pure-Lean BLAKE3 Compression & 4096-Byte UFS Block Merkle Hash** (`blake3Compress`,
     `silo_vault_blake3_64`, `silo_vault_hash_ufs_dma`, `silo_vault_hash_ufs_dma_word`):
     - Spec-exact 7-round BLAKE3 compression (`MSG_PERMUTATION`) + 4-chunk Merkle tree over
       `UInt64` (masked 32-bit lanes), using `@*` unique in-place state updates (`Hash256`) so
       hashing a real 4096-byte UFS block (LUN 0 LBA 1 GPT at `dma + 0x1000`) via `el2_dma_read32`
       reuses each chunk's 32-byte chaining value in place across all 16 blocks!
     - Kernel-checked `decide` proofs verifying the official BLAKE3 test vectors:
       - Empty input `""` (`af1349b9f5f9a1a6...`)
       - 64-byte input `0..63` (`4eed7141ea4a5cd4...`)
       - `KEYED_HASH` (`"whats the Elvish word for friend"`, `""` -> `92b2b75604ed3c76...`)
       - Full 4096-byte 4-chunk Merkle tree (`i % 251` -> `015094013f57a527...`)
  2. **Linear `@*` + `@[secret]` Vault Unlock Engine** (`silo_vault_unlock_pin`,
     `silo_vault_status`, `silo_vault_pin_step`):
     - Linear `@*` `VaultCap` capability and `@[secret]` `PinKey` 256-bit key material.
     - 100% branchless, constant-time `@[secret]` BLAKE3 `KEYED_HASH` key derivation +
       `CT.isZero64` / `CT.select64` verification under `LEAN_SECRET_FN_ATTR` (`+nofp+nosimd`,
       `zero_call_used_regs("used")`), with automatic `lean_wipe_free_ctor` zeroization of
       every consumed secret object on exit (recording every wiped byte via `el2_record_secret_wipe`).
  3. **Pure-Lean Vault App OLED UI** (`silo_vault_draw`, `silo_vault_hit_test`):
     - Fits cleanly inside the Phone Shell content area (`y = 276..2732`, `x = 0..1344`),
       strictly below the top status bar (`y < 276`) and above the bottom dock (`y >= 2732`).
     - Exhaustive kernel `decide` proofs for button non-overlap (`∀ i j : Fin 15`), center &
       corner hit accuracy, and strict shell-bounds containment.

Freestanding invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` symbols, zero closures in compiled AArch64 `.o`.
  - Zero changes needed to `include/lean/lean.h`.
  - Reuses existing narrow C externs: `el2_dma_read32`, `el2_fb_fill_rect`, `el2_fb_draw_char`.
-/

namespace SiloVault

/-! ## 1. Narrow Hardware & Framebuffer Boundaries (Zero Raw Pointers in Lean) -/

@[extern "el2_dma_read32"]
opaque dmaRead32 (offset : UInt64) : BaseIO UInt32

@[extern "el2_fb_fill_rect"]
opaque fbFillRect (x y w h color : UInt32) : BaseIO Unit

@[extern "el2_fb_draw_char"]
opaque fbDrawChar (x y ch scale fg bg : UInt32) : BaseIO Unit

/-! ## 2. Pure-Lean BLAKE3 Constants, `Hash256`, & 32-Bit Lane Primitives -/

-- Standard BLAKE3 Initialization Vector (identical to SHA-256)
abbrev iv0 : UInt64 := 0x6A09E667
abbrev iv1 : UInt64 := 0xBB67AE85
abbrev iv2 : UInt64 := 0x3C6EF372
abbrev iv3 : UInt64 := 0xA54FF53A
abbrev iv4 : UInt64 := 0x510E527F
abbrev iv5 : UInt64 := 0x9B05688C
abbrev iv6 : UInt64 := 0x1F83D9AB
abbrev iv7 : UInt64 := 0x5BE0CD19

-- Packed IV as 4 × UInt64 (each holds two 32-bit LE words: lo | (hi <<< 32))
abbrev iv01 : UInt64 := iv0 ||| (iv1 <<< 32)
abbrev iv23 : UInt64 := iv2 ||| (iv3 <<< 32)
abbrev iv45 : UInt64 := iv4 ||| (iv5 <<< 32)
abbrev iv67 : UInt64 := iv6 ||| (iv7 <<< 32)

-- BLAKE3 Domain Separation Flags
abbrev flagChunkStart : UInt64 := 1   -- 1 <<< 0
abbrev flagChunkEnd   : UInt64 := 2   -- 1 <<< 1
abbrev flagParent     : UInt64 := 4   -- 1 <<< 2
abbrev flagRoot       : UInt64 := 8   -- 1 <<< 3
abbrev flagKeyedHash  : UInt64 := 16  -- 1 <<< 4

abbrev mask32 : UInt64 := 0xFFFFFFFF

/-- 256-bit BLAKE3 chaining value / digest packed as 4 little-endian `UInt64` words (32 B). -/
structure Hash256 where
  w0 : UInt64
  w1 : UInt64
  w2 : UInt64
  w3 : UInt64

/-- Fresh unique `@* Hash256` initialized to the BLAKE3 IV (`noinline` so each call allocates
    a fresh unique struct rather than sharing a closed constant). -/
@[noinline]
def Hash256.initIV (_ : Unit) : @* Hash256 :=
  ⟨iv01, iv23, iv45, iv67⟩

@[inline]
def Hash256.pickWord (h : @& Hash256) (wordIdx : UInt64) : UInt64 :=
  if wordIdx < 1 then h.w0
  else if wordIdx < 2 then h.w1
  else if wordIdx < 3 then h.w2
  else h.w3

/-! ## 3. Pure-Lean BLAKE3 7-Round Compression (`blake3Compress`)

First-order, zero-closure, branchless 7-round BLAKE3 compression.
Takes `cv : @* Hash256` linearly and updates it **in place** via Lean's `@*` reset-reuse
optimization (`lean_is_exclusive` elided -> zero allocations inside chunk loops!). -/

/-- One BLAKE3 quarter-round `G(a, b, c, d, mx, my)` on 32-bit-masked `UInt64` lanes.
    Returns scalar-only `Hash256` (uses `lean_ctor_set_uint64` only, never `lean_ctor_set`)
    and is `@[inline]` so LCNF eliminates the struct completely into pure register ops. -/
@[inline]
private def b3G (a b c d mx my : UInt64) : Hash256 :=
  let a := (a + b + mx) &&& mask32
  let t1 := (d ^^^ a) &&& mask32
  let d := ((t1 >>> 16) ||| (t1 <<< 16)) &&& mask32
  let c := (c + d) &&& mask32
  let t2 := (b ^^^ c) &&& mask32
  let b := ((t2 >>> 12) ||| (t2 <<< 20)) &&& mask32
  let a := (a + b + my) &&& mask32
  let t3 := (d ^^^ a) &&& mask32
  let d := ((t3 >>> 8) ||| (t3 <<< 24)) &&& mask32
  let c := (c + d) &&& mask32
  let t4 := (b ^^^ c) &&& mask32
  let b := ((t4 >>> 7) ||| (t4 <<< 25)) &&& mask32
  ⟨a, b, c, d⟩

set_option maxRecDepth 8192 in
/-- Spec-exact 7-round BLAKE3 compression (`MSG_PERMUTATION = [2,6,3,10,7,0,4,13,1,11,12,5,9,14,15,8]`).
    Linearly consumes `cv : @* Hash256` and returns the updated 256-bit chaining value in place
    (zero heap allocations per call via `@*` reuse, zero closures, zero branches). -/
@[noinline]
def blake3Compress
    (cv : @* Hash256)
    (w0 w1 w2 w3 w4 w5 w6 w7 : UInt64)
    (counter blockLen flags : UInt64) : @* Hash256 := Id.run do
  let m0  := w0 &&& mask32; let m1  := (w0 >>> 32) &&& mask32
  let m2  := w1 &&& mask32; let m3  := (w1 >>> 32) &&& mask32
  let m4  := w2 &&& mask32; let m5  := (w2 >>> 32) &&& mask32
  let m6  := w3 &&& mask32; let m7  := (w3 >>> 32) &&& mask32
  let m8  := w4 &&& mask32; let m9  := (w4 >>> 32) &&& mask32
  let m10 := w5 &&& mask32; let m11 := (w5 >>> 32) &&& mask32
  let m12 := w6 &&& mask32; let m13 := (w6 >>> 32) &&& mask32
  let m14 := w7 &&& mask32; let m15 := (w7 >>> 32) &&& mask32
  let mut v0  := cv.w0 &&& mask32
  let mut v1  := (cv.w0 >>> 32) &&& mask32
  let mut v2  := cv.w1 &&& mask32
  let mut v3  := (cv.w1 >>> 32) &&& mask32
  let mut v4  := cv.w2 &&& mask32
  let mut v5  := (cv.w2 >>> 32) &&& mask32
  let mut v6  := cv.w3 &&& mask32
  let mut v7  := (cv.w3 >>> 32) &&& mask32
  let mut v8  := iv0
  let mut v9  := iv1
  let mut v10 := iv2
  let mut v11 := iv3
  let mut v12 := counter &&& mask32
  let mut v13 := (counter >>> 32) &&& mask32
  let mut v14 := blockLen &&& mask32
  let mut v15 := flags &&& mask32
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
  let o0 : UInt64 := ((v0 ^^^ v8)  &&& mask32) ||| (((v1 ^^^ v9)  &&& mask32) <<< 32)
  let o1 : UInt64 := ((v2 ^^^ v10) &&& mask32) ||| (((v3 ^^^ v11) &&& mask32) <<< 32)
  let o2 : UInt64 := ((v4 ^^^ v12) &&& mask32) ||| (((v5 ^^^ v13) &&& mask32) <<< 32)
  let o3 : UInt64 := ((v6 ^^^ v14) &&& mask32) ||| (((v7 ^^^ v15) &&& mask32) <<< 32)
  return { cv with w0 := o0, w1 := o1, w2 := o2, w3 := o3 }

/-- Hashes a single block of `len` bytes (`0 <= len <= 64`, passed as 8 little-endian `UInt64`
    words `w0..w7`) using standard BLAKE3 and returns 64-bit digest word `wordIdx ∈ {0..3}`. -/
@[export silo_vault_blake3_64]
def blake3Hash64 (w0 w1 w2 w3 w4 w5 w6 w7 len wordIdx : UInt64) : UInt64 :=
  let clampedLen := if len <= 64 then len else 64
  let h := blake3Compress (Hash256.initIV ()) w0 w1 w2 w3 w4 w5 w6 w7
    0 clampedLen (flagChunkStart ||| flagChunkEnd ||| flagRoot)
  h.pickWord wordIdx

/-- Keyed BLAKE3 over a single <= 64-byte block (pure non-secret version for vector proofs). -/
def blake3KeyedHash64
    (k01 k23 k45 k67 w0 w1 w2 w3 w4 w5 w6 w7 len wordIdx : UInt64) : UInt64 :=
  let clampedLen := if len <= 64 then len else 64
  let keyCv : @* Hash256 := ⟨k01, k23, k45, k67⟩
  let h := blake3Compress keyCv w0 w1 w2 w3 w4 w5 w6 w7
    0 clampedLen (flagChunkStart ||| flagChunkEnd ||| flagRoot ||| flagKeyedHash)
  h.pickWord wordIdx

/-! ### 4096-Byte (4-Chunk) BLAKE3 Merkle Tree over UFS DMA (`el2_dma_read32`) -/

/-- Default UFS 4096-byte data block offset inside `g_ufs_dma_buf` (`SiloUfsRead.dmaDataOff`). -/
abbrev ufsDmaDataOff : UInt64 := 0x1000

/-- Reads a 64-bit little-endian word from `g_ufs_dma_buf[off .. off+7]`. -/
@[inline]
private def dmaRead64 (off : UInt64) : BaseIO UInt64 := do
  let lo ← dmaRead32 off
  let hi ← dmaRead32 (off + 4)
  return lo.toUInt64 ||| (hi.toUInt64 <<< 32)

/-- Compresses all 16 × 64-byte blocks of one 1024-byte BLAKE3 chunk from `g_ufs_dma_buf`
    at `baseOff + chunkIdx * 1024`, updating `cv : @* Hash256` **in place** across all 16 blocks! -/
private partial def hashUfsChunkLoop
    (baseOff chunkIdx blockIdx : UInt64) (cv : @* Hash256) : BaseIO (@* Hash256) := do
  let off := baseOff + (chunkIdx <<< 10) + (blockIdx <<< 6)
  let w0 ← dmaRead64 (off + 0)
  let w1 ← dmaRead64 (off + 8)
  let w2 ← dmaRead64 (off + 16)
  let w3 ← dmaRead64 (off + 24)
  let w4 ← dmaRead64 (off + 32)
  let w5 ← dmaRead64 (off + 40)
  let w6 ← dmaRead64 (off + 48)
  let w7 ← dmaRead64 (off + 56)
  let fl := (if blockIdx < 1 then flagChunkStart else 0) |||
            (if blockIdx >= 15 then flagChunkEnd else 0)
  let cv' := blake3Compress cv w0 w1 w2 w3 w4 w5 w6 w7 chunkIdx 64 fl
  if blockIdx >= 15 then
    return cv'
  else
    hashUfsChunkLoop baseOff chunkIdx (blockIdx + 1) cv'

/-- Hashes an exact 4096-byte UFS block at `g_ufs_dma_buf[dmaOffset .. dmaOffset + 4095]`
    using the exact 4-chunk BLAKE3 Merkle tree (chunks 0..3 -> parent01, parent23 -> root)
    and returns 64-bit digest word `wordIdx ∈ {0, 1, 2, 3}`. -/
@[export silo_vault_hash_ufs_dma_word]
def hashUfsDmaWord (dmaOffset wordIdx : UInt64) : BaseIO UInt64 := do
  let c0 ← hashUfsChunkLoop dmaOffset 0 0 (Hash256.initIV ())
  let c1 ← hashUfsChunkLoop dmaOffset 1 0 (Hash256.initIV ())
  let p01 := blake3Compress (Hash256.initIV ())
    c0.w0 c0.w1 c0.w2 c0.w3 c1.w0 c1.w1 c1.w2 c1.w3 0 64 flagParent
  let c2 ← hashUfsChunkLoop dmaOffset 2 0 (Hash256.initIV ())
  let c3 ← hashUfsChunkLoop dmaOffset 3 0 (Hash256.initIV ())
  let p23 := blake3Compress (Hash256.initIV ())
    c2.w0 c2.w1 c2.w2 c2.w3 c3.w0 c3.w1 c3.w2 c3.w3 0 64 flagParent
  let root := blake3Compress (Hash256.initIV ())
    p01.w0 p01.w1 p01.w2 p01.w3 p23.w0 p23.w1 p23.w2 p23.w3 0 64 (flagParent ||| flagRoot)
  return root.pickWord wordIdx

/-- Hashes the 4096-byte UFS block at `g_ufs_dma_buf[dmaOffset .. dmaOffset + 4095]`
    (pass `0x1000` for LUN 0 LBA 1 GPT!) and returns the first 64 bits (`digest[0..7]` LE). -/
@[export silo_vault_hash_ufs_dma]
def hashUfsDma (dmaOffset : UInt64) : BaseIO UInt64 :=
  hashUfsDmaWord dmaOffset 0

/-! ### Pure 4096-Byte Merkle Tree (for Kernel-Checked Official Test Vector Proof) -/

/-- Exact `i % 251` for `i < 4096` without division/modulo (zero `lean_uint64_mod` symbols). -/
private def mod251Step (x : UInt64) : UInt64 :=
  let x := if x >= 2008 then x - 2008 else x  -- 8 * 251
  let x := if x >= 1004 then x - 1004 else x  -- 4 * 251
  let x := if x >= 502  then x - 502  else x  -- 2 * 251
  let x := if x >= 251  then x - 251  else x  -- 1 * 251
  if x >= 251 then x - 251 else x

private def patternWord64 (off : UInt64) : UInt64 :=
  (mod251Step (off + 0)) |||
  (mod251Step (off + 1) <<< 8) |||
  (mod251Step (off + 2) <<< 16) |||
  (mod251Step (off + 3) <<< 24) |||
  (mod251Step (off + 4) <<< 32) |||
  (mod251Step (off + 5) <<< 40) |||
  (mod251Step (off + 6) <<< 48) |||
  (mod251Step (off + 7) <<< 56)

private def pureChunkBlock (seed chunkIdx blockIdx : UInt64) (cv : @* Hash256) : @* Hash256 :=
  let off := seed + (chunkIdx <<< 10) + (blockIdx <<< 6)
  let fl := (if blockIdx < 1 then flagChunkStart else 0) |||
            (if blockIdx >= 15 then flagChunkEnd else 0)
  blake3Compress cv
    (patternWord64 (off + 0))  (patternWord64 (off + 8))
    (patternWord64 (off + 16)) (patternWord64 (off + 24))
    (patternWord64 (off + 32)) (patternWord64 (off + 40))
    (patternWord64 (off + 48)) (patternWord64 (off + 56))
    chunkIdx 64 fl

private def pureChunk16 (seed chunkIdx : UInt64) : @* Hash256 :=
  let cv := Hash256.initIV ()
  let cv := pureChunkBlock seed chunkIdx 0  cv
  let cv := pureChunkBlock seed chunkIdx 1  cv
  let cv := pureChunkBlock seed chunkIdx 2  cv
  let cv := pureChunkBlock seed chunkIdx 3  cv
  let cv := pureChunkBlock seed chunkIdx 4  cv
  let cv := pureChunkBlock seed chunkIdx 5  cv
  let cv := pureChunkBlock seed chunkIdx 6  cv
  let cv := pureChunkBlock seed chunkIdx 7  cv
  let cv := pureChunkBlock seed chunkIdx 8  cv
  let cv := pureChunkBlock seed chunkIdx 9  cv
  let cv := pureChunkBlock seed chunkIdx 10 cv
  let cv := pureChunkBlock seed chunkIdx 11 cv
  let cv := pureChunkBlock seed chunkIdx 12 cv
  let cv := pureChunkBlock seed chunkIdx 13 cv
  let cv := pureChunkBlock seed chunkIdx 14 cv
  pureChunkBlock seed chunkIdx 15 cv

private def blake3Hash4096Pattern (seed wordIdx : UInt64) : UInt64 :=
  let c0 := pureChunk16 seed 0
  let c1 := pureChunk16 seed 1
  let p01 := blake3Compress (Hash256.initIV ())
    c0.w0 c0.w1 c0.w2 c0.w3 c1.w0 c1.w1 c1.w2 c1.w3 0 64 flagParent
  let c2 := pureChunk16 seed 2
  let c3 := pureChunk16 seed 3
  let p23 := blake3Compress (Hash256.initIV ())
    c2.w0 c2.w1 c2.w2 c2.w3 c3.w0 c3.w1 c3.w2 c3.w3 0 64 flagParent
  let root := blake3Compress (Hash256.initIV ())
    p01.w0 p01.w1 p01.w2 p01.w3 p23.w0 p23.w1 p23.w2 p23.w3 0 64 (flagParent ||| flagRoot)
  root.pickWord wordIdx

/-! ### Kernel-Checked Official BLAKE3 Specification Test Vector Proofs -/

set_option maxRecDepth 16384 in
/-- Official BLAKE3 test vector: empty input `""` ->
    `af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262`. -/
theorem blake3_empty_vector_w0 :
    blake3Hash64 0 0 0 0 0 0 0 0 0 0 = 0xa6a1f9f5b94913af := by decide
set_option maxRecDepth 16384 in
theorem blake3_empty_vector_w1 :
    blake3Hash64 0 0 0 0 0 0 0 0 0 1 = 0x49c9dc36ea4d40a0 := by decide
set_option maxRecDepth 16384 in
theorem blake3_empty_vector_w2 :
    blake3Hash64 0 0 0 0 0 0 0 0 0 2 = 0xb712c1adc925cb9b := by decide
set_option maxRecDepth 16384 in
theorem blake3_empty_vector_w3 :
    blake3Hash64 0 0 0 0 0 0 0 0 0 3 = 0x62321fe4ca939acc := by decide

set_option maxRecDepth 16384 in
/-- Official BLAKE3 test vector: 64-byte input `[0x00, 0x01, ..., 0x3f]` ->
    `4eed7141ea4a5cd4b788606bd23f46e212af9cacebacdc7d1f4c6dc7f2511b98`. -/
theorem blake3_64byte_vector_w0 :
    blake3Hash64
      0x0706050403020100 0x0f0e0d0c0b0a0908 0x1716151413121110 0x1f1e1d1c1b1a1918
      0x2726252423222120 0x2f2e2d2c2b2a2928 0x3736353433323130 0x3f3e3d3c3b3a3938
      64 0 = 0xd45c4aea4171ed4e := by decide
set_option maxRecDepth 16384 in
theorem blake3_64byte_vector_w1 :
    blake3Hash64
      0x0706050403020100 0x0f0e0d0c0b0a0908 0x1716151413121110 0x1f1e1d1c1b1a1918
      0x2726252423222120 0x2f2e2d2c2b2a2928 0x3736353433323130 0x3f3e3d3c3b3a3938
      64 1 = 0xe2463fd26b6088b7 := by decide
set_option maxRecDepth 16384 in
theorem blake3_64byte_vector_w2 :
    blake3Hash64
      0x0706050403020100 0x0f0e0d0c0b0a0908 0x1716151413121110 0x1f1e1d1c1b1a1918
      0x2726252423222120 0x2f2e2d2c2b2a2928 0x3736353433323130 0x3f3e3d3c3b3a3938
      64 2 = 0x7ddcacebac9caf12 := by decide
set_option maxRecDepth 16384 in
theorem blake3_64byte_vector_w3 :
    blake3Hash64
      0x0706050403020100 0x0f0e0d0c0b0a0908 0x1716151413121110 0x1f1e1d1c1b1a1918
      0x2726252423222120 0x2f2e2d2c2b2a2928 0x3736353433323130 0x3f3e3d3c3b3a3938
      64 3 = 0x981b51f2c76d4c1f := by decide

set_option maxRecDepth 16384 in
/-- Official BLAKE3 `KEYED_HASH` vector: key = `"whats the Elvish word for friend"`, msg = `""` ->
    `92b2b75604ed3c761f9d6f62392c8a9227ad0ea3f09573e783f1498a4ed60d26`. -/
theorem blake3_keyed_empty_vector :
    blake3KeyedHash64
      0x6874207374616877 0x687369766c452065 0x6f662064726f7720 0x646e656972662072
      0 0 0 0 0 0 0 0 0 0 = 0x763ced0456b7b292 ∧
    blake3KeyedHash64
      0x6874207374616877 0x687369766c452065 0x6f662064726f7720 0x646e656972662072
      0 0 0 0 0 0 0 0 0 3 = 0x260dd64e8a49f183 := by decide

set_option maxRecDepth 32768 in
/-- Official BLAKE3 4096-byte (4-chunk Merkle tree) test vector: `byte[i] = i % 251` ->
    `015094013f57a5277b59d8475c0501042c0b642e531b0a1c8f58d2163229e969`. -/
theorem blake3_4096byte_merkle_vector :
    blake3Hash4096Pattern 0 0 = 0x27a5573f01945001 ∧
    blake3Hash4096Pattern 0 1 = 0x0401055c47d8597b ∧
    blake3Hash4096Pattern 0 2 = 0x1c0a1b532e640b2c ∧
    blake3Hash4096Pattern 0 3 = 0x69e9293216d2588f := by decide

/-! ## 4. Linear `@*` + `@[secret]` Vault Unlock Engine

Exercises BOTH halves of the unified **`lean4-secret-handles`** compiler:
  - `@*` linear uniqueness (`VaultCap`, `PinKey`): every capability and derived key is
    single-use; any attempt to duplicate or retain a reference is rejected at compile time.
  - `@[secret]` confidentiality, constant-time checking, and automatic zeroization:
    emits `LEAN_SECRET_FN_ATTR` (`__attribute__((zero_call_used_regs("used"), target("+nofp+nosimd")))`),
    forbids secret-dependent branches / variable-time ops, and emits `lean_wipe_free_ctor`
    on every consumed `VaultCap` and `PinKey` (recording every wiped byte in `el2_record_secret_wipe`). -/

/-- Linear `@*` + `@[secret]` capability carrying the 256-bit vault KDF salt/key.
    Must be linearly consumed by `derivePinKey` and is automatically wiped on exit. -/
@[secret]
structure VaultCap where
  s0 : UInt64
  s1 : UInt64
  s2 : UInt64
  s3 : UInt64

/-- Linear `@*` + `@[secret]` 256-bit derived PIN key material.
    Automatically zeroized via `lean_wipe_free_ctor(..., 0, 32)` on consumption. -/
@[secret]
structure PinKey where
  w0 : UInt64
  w1 : UInt64
  w2 : UInt64
  w3 : UInt64

/-- Mints a fresh linear `@* VaultCap` holding the 256-bit Silo EL2 vault KDF key.
    Takes a `Unit` argument (a 0-ary constant is shared and therefore forbidden from `@*`). -/
@[secret, noinline]
private def mintVaultCap (_ : Unit) : @* VaultCap :=
  ⟨0x53494C4F5F564155, 0x4C545F4B45595F31, 0x323032365F454C32, 0x4B4F4D4F444F5F39⟩

set_option maxRecDepth 8192 in
/-- Linearly consumes `cap : @* VaultCap` to derive a fresh 256-bit `@* PinKey` via branchless,
    constant-time BLAKE3 `KEYED_HASH` (`flags = CHUNK_START | CHUNK_END | ROOT | KEYED_HASH = 27`,
    `len = 16`). `cap` is linearly consumed (zeroized/reused in place via `@*` + `@[secret]`). -/
@[secret, noinline]
private def derivePinKey (cap : @* VaultCap) (pinPacked pinLen : UInt64) : @* PinKey := Id.run do
  let m0  := pinPacked &&& 0xFFFFFFFF
  let m1  := (pinPacked >>> 32) &&& 0xFFFFFFFF
  let m2  := pinLen &&& 0xFFFFFFFF
  let m3  := (pinLen >>> 32) &&& 0xFFFFFFFF
  let m4  : UInt64 := 0; let m5  : UInt64 := 0
  let m6  : UInt64 := 0; let m7  : UInt64 := 0
  let m8  : UInt64 := 0; let m9  : UInt64 := 0
  let m10 : UInt64 := 0; let m11 : UInt64 := 0
  let m12 : UInt64 := 0; let m13 : UInt64 := 0
  let m14 : UInt64 := 0; let m15 : UInt64 := 0
  let mut v0  := cap.s0 &&& 0xFFFFFFFF
  let mut v1  := (cap.s0 >>> 32) &&& 0xFFFFFFFF
  let mut v2  := cap.s1 &&& 0xFFFFFFFF
  let mut v3  := (cap.s1 >>> 32) &&& 0xFFFFFFFF
  let mut v4  := cap.s2 &&& 0xFFFFFFFF
  let mut v5  := (cap.s2 >>> 32) &&& 0xFFFFFFFF
  let mut v6  := cap.s3 &&& 0xFFFFFFFF
  let mut v7  := (cap.s3 >>> 32) &&& 0xFFFFFFFF
  let mut v8  : UInt64 := 0x6A09E667
  let mut v9  : UInt64 := 0xBB67AE85
  let mut v10 : UInt64 := 0x3C6EF372
  let mut v11 : UInt64 := 0xA54FF53A
  let mut v12 : UInt64 := 0
  let mut v13 : UInt64 := 0
  let mut v14 : UInt64 := 16
  let mut v15 : UInt64 := 27  -- CHUNK_START | CHUNK_END | ROOT | KEYED_HASH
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
  let o0 : UInt64 := ((v0 ^^^ v8)  &&& mask32) ||| (((v1 ^^^ v9)  &&& mask32) <<< 32)
  let o1 : UInt64 := ((v2 ^^^ v10) &&& mask32) ||| (((v3 ^^^ v11) &&& mask32) <<< 32)
  let o2 : UInt64 := ((v4 ^^^ v12) &&& mask32) ||| (((v5 ^^^ v13) &&& mask32) <<< 32)
  let o3 : UInt64 := ((v6 ^^^ v14) &&& mask32) ||| (((v7 ^^^ v15) &&& mask32) <<< 32)
  return ⟨o0, o1, o2, o3⟩

/-- Mints a fresh linear `@* PinKey` holding the expected 256-bit BLAKE3 `KEYED_HASH` digest
    for default touchscreen PIN `1337` (4 BCD digits: `pinPacked = 0x1337`, `pinLen = 4`). -/
@[secret, noinline]
private def expectedPinKey (_ : Unit) : @* PinKey :=
  ⟨0x1ae31dec6e915c3f, 0xea4f77f3670cf644, 0x0b670f0808dd9f18, 0xb95007725fa5f382⟩

/-- Constant-time verification of two linear `@* PinKey` values.
    Both `derived` and `expected` are consumed and automatically zeroized via
    `lean_wipe_free_ctor(..., 0, 32)` on return.
    Returns `(1 <<< 32) | keyFingerprint32` on match, or `0` on mismatch (leaking 0 key bits). -/
@[secret, noinline]
private def verifyAndWipePinKeys (derived : @* PinKey) (expected : @* PinKey) : UInt64 :=
  let diff :=
    (derived.w0 ^^^ expected.w0) |||
    (derived.w1 ^^^ expected.w1) |||
    (derived.w2 ^^^ expected.w2) |||
    (derived.w3 ^^^ expected.w3)
  let ok := CT.isZero64 diff
  let okMask := CT.mask64 ok
  let fp32 := expected.w0 &&& 0xFFFFFFFF
  let result := CT.select64 okMask (((1 : UInt64) <<< 32) ||| fp32) 0
  declassify% "vault pin unlock verdict and fingerprint" result

/-- Constant-time `@[secret]` end-to-end vault PIN verification pipeline:
    `mintVaultCap` -> `derivePinKey` -> `verifyAndWipePinKeys`.
    Zeroizes every secret struct via `lean_wipe_free_ctor` + clears caller-saved GPRs on exit. -/
@[secret]
private def unlockPinSecret (pinPacked pinLen : UInt64) : UInt64 :=
  let cap : @* VaultCap := mintVaultCap ()
  let derived : @* PinKey := derivePinKey cap pinPacked pinLen
  let expected : @* PinKey := expectedPinKey ()
  verifyAndWipePinKeys derived expected

/-- Public FFI entry point for touchscreen PIN unlock (`4 <= pinLen <= 8`, BCD digits in `pinPacked`).
    Default demo PIN: `1337` (`pinPacked = 0x1337`, `pinLen = 4`).
    Returns `(unlocked <<< 32) | keyFingerprint32` (`0x00000001_6e915c3f` on match, `0` on failure). -/
@[export silo_vault_unlock_pin]
def unlockPin (pinPacked pinLen : UInt64) : UInt64 :=
  if pinLen < 4 || pinLen > 8 then 0
  else unlockPinSecret pinPacked pinLen

/-- Packs live Vault telemetry into a single `UInt64`:
    - bits `[63:32]` = `0x564C5431` (`"VLT1"` magic)
    - bits `[31:16]` = `wipeCount &&& 0xFFFF`
    - bit  `[8]`     = `pinReady` (`4 <= pinLen <= 8`)
    - bits `[7:4]`   = `pinLen &&& 0xF`
    - bit  `[0]`     = `unlocked != 0` -/
@[export silo_vault_status]
def vaultStatus (unlocked pinLen wipeCount : UInt64) : UInt64 :=
  let uBit := if unlocked != 0 then (1 : UInt64) else 0
  let l4   := if pinLen <= 8 then pinLen else 8
  let rdy  := if pinLen >= 4 && pinLen <= 8 then ((1 : UInt64) <<< 8) else 0
  ((0x564C5431 : UInt64) <<< 32) ||| ((wipeCount &&& 0xFFFF) <<< 16) ||| rdy ||| (l4 <<< 4) ||| uBit

/-! ### Kernel-Checked PIN Unlock & Zero-Leakage Proofs -/

set_option maxRecDepth 16384 in
theorem vault_unlock_correct_pin_1337 :
    unlockPin 0x1337 4 = 0x000000016e915c3f := by decide

set_option maxRecDepth 16384 in
theorem vault_unlock_wrong_pin_zero_leak :
    unlockPin 0x0000 4 = 0 ∧
    unlockPin 0x1338 4 = 0 ∧
    unlockPin 0x1337 5 = 0 ∧
    unlockPin 0x133 3 = 0 ∧
    unlockPin 0x123456789 9 = 0 := by decide

/-! ### Zero-Allocation Vault PIN Entry State Machine (1 `UInt64`: `[35:32]=len`, `[31:0]=8 BCD digits`) -/

abbrev vaultPinMaxLen : UInt64 := 8
abbrev vaultPinMask   : UInt64 := 0xFFFFFFFF

-- Vault UI Button Codes (`0..14` valid buttons, `0xFF` = miss)
abbrev vKey0       : UInt64 := 0
abbrev vKey1       : UInt64 := 1
abbrev vKey2       : UInt64 := 2
abbrev vKey3       : UInt64 := 3
abbrev vKey4       : UInt64 := 4
abbrev vKey5       : UInt64 := 5
abbrev vKey6       : UInt64 := 6
abbrev vKey7       : UInt64 := 7
abbrev vKey8       : UInt64 := 8
abbrev vKey9       : UInt64 := 9
abbrev vKeyClr     : UInt64 := 10
abbrev vKeyDel     : UInt64 := 11
abbrev vKeyVerify  : UInt64 := 12
abbrev vKeyLock    : UInt64 := 13
abbrev vKeyHashGpt : UInt64 := 14
abbrev vKeyNone    : UInt64 := 0xFF

/-- Single-word zero-allocation state transition for Vault PIN entry:
    - `key 0..9`: appends BCD digit (up to 8 digits)
    - `key 10 (CLR)` or `key 13 (LOCK)`: clears PIN state to `0`
    - `key 11 (DEL)`: backspaces one digit
    - `key 12 (VERIFY)` / `key 14 (HASH-GPT)` / `0xFF`: preserves state. -/
@[export silo_vault_pin_step]
def vaultPinStep (state : UInt64) (key : UInt32) : UInt64 :=
  let buf := state &&& vaultPinMask
  let len := (state >>> 32) &&& 0xF
  let k64 := key.toUInt64
  if k64 <= vKey9 then
    if len < vaultPinMaxLen then
      let nbuf := ((buf <<< 4) ||| (k64 &&& 0xF)) &&& vaultPinMask
      ((len + 1) <<< 32) ||| nbuf
    else
      (vaultPinMaxLen <<< 32) ||| buf
  else if k64 == vKeyDel then
    if len == 0 then 0
    else ((len - 1) <<< 32) ||| (buf >>> 4)
  else if k64 == vKeyClr || k64 == vKeyLock then
    0
  else
    state

set_option maxRecDepth 16384 in
theorem vault_pin_step_enter_1337_and_backspace :
    let s1 := vaultPinStep 0 1
    let s2 := vaultPinStep s1 3
    let s3 := vaultPinStep s2 3
    let s4 := vaultPinStep s3 7
    let s5 := vaultPinStep s4 9
    let s6 := vaultPinStep s5 11
    s4 = ((4 : UInt64) <<< 32 ||| 0x1337) ∧
    s6 = s4 ∧
    vaultPinStep s4 10 = 0 ∧
    unlockPin (s4 &&& 0xFFFFFFFF) ((s4 >>> 32) &&& 0xF) = 0x000000016e915c3f := by decide

/-! ## 5. Pure-Lean Vault App OLED UI (Fits Phone Shell Content Area `y = 276..2732`) -/

abbrev displayWidth  : UInt64 := 1344
abbrev shellTopY     : UInt64 := 276   -- strictly below Track 1 persistent top status bar (y = 170..268)
abbrev shellBotY     : UInt64 := 2732  -- strictly above Track 1 persistent bottom dock (y = 2740..2956)

-- OLED dark palette (matches SiloPhoneUi / pixel_main.c)
abbrev colBg          : UInt64 := 0xFF0A101D
abbrev colPanel       : UInt64 := 0xFF10192B
abbrev colPanelBorder : UInt64 := 0xFF23344E
abbrev colKeyBg       : UInt64 := 0xFF152238
abbrev colKeyBorder   : UInt64 := 0xFF2A4060
abbrev colKeyPressFg  : UInt64 := 0xFF061019
abbrev colEmerald     : UInt64 := 0xFF00FF9C
abbrev colEmeraldDark : UInt64 := 0xFF0A3327
abbrev colCyan        : UInt64 := 0xFF5CE1E6
abbrev colCyanDark    : UInt64 := 0xFF0D2E38
abbrev colAmber       : UInt64 := 0xFFFFD166
abbrev colAmberDark   : UInt64 := 0xFF33280E
abbrev colRed         : UInt64 := 0xFFFF5C5C
abbrev colRedDark     : UInt64 := 0xFF381218
abbrev colWhite       : UInt64 := 0xFFE6EDF3
abbrev colMuted       : UInt64 := 0xFF7D93B0

-- Vault UI geometry (all strictly inside x ∈ [64, 1280], y ∈ [296, 2630] ⊂ [276, 2732])
abbrev col0X : UInt64 := 64
abbrev col1X : UInt64 := 484
abbrev col2X : UInt64 := 904
abbrev btnW  : UInt64 := 376

-- 3×4 PIN Keypad (12 buttons: 0..9, CLR=10, DEL=11)
abbrev padRow0Y : UInt64 := 1100
abbrev padRow1Y : UInt64 := 1396
abbrev padRow2Y : UInt64 := 1692
abbrev padRow3Y : UInt64 := 1988
abbrev padH     : UInt64 := 264

-- 3 Action Buttons (VERIFY=12, LOCK=13, HASH-GPT=14)
abbrev actRowY  : UInt64 := 2310
abbrev actH     : UInt64 := 320

@[inline] def btnX (k : UInt64) : UInt64 :=
  if k == vKey1 || k == vKey4 || k == vKey7 || k == vKeyClr || k == vKeyVerify then col0X
  else if k == vKey2 || k == vKey5 || k == vKey8 || k == vKey0 || k == vKeyLock then col1X
  else col2X

@[inline] def btnY (k : UInt64) : UInt64 :=
  if k == vKey1 || k == vKey2 || k == vKey3 then padRow0Y
  else if k == vKey4 || k == vKey5 || k == vKey6 then padRow1Y
  else if k == vKey7 || k == vKey8 || k == vKey9 then padRow2Y
  else if k == vKeyClr || k == vKey0 || k == vKeyDel then padRow3Y
  else actRowY

@[inline] def btnH (k : UInt64) : UInt64 :=
  if k <= vKeyDel then padH else actH

@[inline] def inRect (x y rx ry rw rh : UInt64) : Bool :=
  x >= rx && x < rx + rw && y >= ry && y < ry + rh

/-- Deterministic Vault App touch hit-tester (`1344 × 2992`, strictly inside `y ∈ [276, 2732)`).
    Returns `0..9` (digits), `10` (`CLR`), `11` (`DEL`), `12` (`VERIFY`), `13` (`LOCK`),
    `14` (`HASH-GPT`), or `0xFF` (`vKeyNone`) for miss / outside Shell content area. -/
@[export silo_vault_hit_test]
def vaultHitTest (x y : UInt32) : UInt32 :=
  let x64 := x.toUInt64
  let y64 := y.toUInt64
  if y64 < shellTopY || y64 >= shellBotY || x64 >= displayWidth then
    vKeyNone.toUInt32
  else if inRect x64 y64 col0X padRow0Y btnW padH then vKey1.toUInt32
  else if inRect x64 y64 col1X padRow0Y btnW padH then vKey2.toUInt32
  else if inRect x64 y64 col2X padRow0Y btnW padH then vKey3.toUInt32
  else if inRect x64 y64 col0X padRow1Y btnW padH then vKey4.toUInt32
  else if inRect x64 y64 col1X padRow1Y btnW padH then vKey5.toUInt32
  else if inRect x64 y64 col2X padRow1Y btnW padH then vKey6.toUInt32
  else if inRect x64 y64 col0X padRow2Y btnW padH then vKey7.toUInt32
  else if inRect x64 y64 col1X padRow2Y btnW padH then vKey8.toUInt32
  else if inRect x64 y64 col2X padRow2Y btnW padH then vKey9.toUInt32
  else if inRect x64 y64 col0X padRow3Y btnW padH then vKeyClr.toUInt32
  else if inRect x64 y64 col1X padRow3Y btnW padH then vKey0.toUInt32
  else if inRect x64 y64 col2X padRow3Y btnW padH then vKeyDel.toUInt32
  else if inRect x64 y64 col0X actRowY  btnW actH then vKeyVerify.toUInt32
  else if inRect x64 y64 col1X actRowY  btnW actH then vKeyLock.toUInt32
  else if inRect x64 y64 col2X actRowY  btnW actH then vKeyHashGpt.toUInt32
  else vKeyNone.toUInt32

/-! ### Kernel-Checked UI Geometry & Non-Overlap Proofs -/

private def rectsDisjoint (x1 y1 w1 h1 x2 y2 w2 h2 : UInt64) : Bool :=
  (x1 + w1 <= x2) || (x2 + w2 <= x1) || (y1 + h1 <= y2) || (y2 + h2 <= y1)

/-- Every Vault button `0..14` hits its exact key code at its geometric center. -/
theorem all_vault_button_centers_hit_exact_key :
    ∀ k : Fin 15,
      let k64 : UInt64 := UInt64.ofNat k.val
      let cx := (btnX k64 + (btnW >>> 1)).toUInt32
      let cy := (btnY k64 + (btnH k64 >>> 1)).toUInt32
      vaultHitTest cx cy = k64.toUInt32 := by decide

/-- All 4 interior corners of every Vault button `0..14` hit its exact key code. -/
theorem all_vault_button_corners_hit_exact_key :
    ∀ k : Fin 15,
      let k64 : UInt64 := UInt64.ofNat k.val
      let x0 := btnX k64
      let y0 := btnY k64
      let x1 := x0 + btnW - 1
      let y1 := y0 + btnH k64 - 1
      vaultHitTest x0.toUInt32 y0.toUInt32 = k64.toUInt32 ∧
      vaultHitTest x1.toUInt32 y0.toUInt32 = k64.toUInt32 ∧
      vaultHitTest x0.toUInt32 y1.toUInt32 = k64.toUInt32 ∧
      vaultHitTest x1.toUInt32 y1.toUInt32 = k64.toUInt32 := by decide

/-- No two distinct Vault buttons among `0..14` ever overlap. -/
theorem vault_buttons_never_overlap :
    ∀ i j : Fin 15, i ≠ j →
      let ki : UInt64 := UInt64.ofNat i.val
      let kj : UInt64 := UInt64.ofNat j.val
      rectsDisjoint (btnX ki) (btnY ki) btnW (btnH ki)
                    (btnX kj) (btnY kj) btnW (btnH kj) = true := by decide

/-- Every Vault button lies strictly inside the Phone Shell content area (`y ∈ [276, 2732]`). -/
theorem all_vault_buttons_in_shell_bounds :
    ∀ k : Fin 15,
      let k64 : UInt64 := UInt64.ofNat k.val
      btnX k64 + btnW <= displayWidth ∧
      btnY k64 >= shellTopY ∧
      btnY k64 + btnH k64 <= shellBotY := by decide

/-- Top status bar (`y < 276`), bottom dock (`y >= 2732`), and inter-button gaps miss (`0xFF`). -/
theorem shell_chrome_and_gaps_miss :
    vaultHitTest 500 200 = 0xFF ∧
    vaultHitTest 500 2800 = 0xFF ∧
    vaultHitTest 460 1200 = 0xFF ∧
    vaultHitTest 500 1370 = 0xFF ∧
    vaultHitTest 500 2280 = 0xFF := by decide

/-! ### Framebuffer Drawing Helpers (Zero Heap / Zero `String` Allocations) -/

@[inline]
private def fillRect64 (x y w h color : UInt64) : BaseIO Unit :=
  fbFillRect x.toUInt32 y.toUInt32 w.toUInt32 h.toUInt32 color.toUInt32

@[inline]
private def drawCh (x y ch scale fg bg : UInt64) : BaseIO Unit :=
  fbDrawChar x.toUInt32 y.toUInt32 ch.toUInt32 scale.toUInt32 fg.toUInt32 bg.toUInt32

private def drawBorderBox (x y w h border fill : UInt64) : BaseIO Unit := do
  fillRect64 x y w h border
  if w > 8 && h > 8 then
    fillRect64 (x + 4) (y + 4) (w - 8) (h - 8) fill

@[inline]
private def hexAscii (nibble : UInt64) : UInt64 :=
  let n := nibble &&& 0xF
  if n < 10 then 48 + n else 55 + n  -- '0'..'9', 'A'..'F'

/-- Draws `nDigits` uppercase hex digits of `val` (MSB first) at `(x, y)` with `scale`. -/
private partial def drawHexDigits (x y val nDigits scale fg bg : UInt64) : BaseIO Unit := do
  if nDigits == 0 then return ()
  let step := scale <<< 3  -- 8 * scale pixels per glyph
  let shift := (nDigits - 1) <<< 2
  drawCh x y (hexAscii ((val >>> shift) &&& 0xF)) scale fg bg
  drawHexDigits (x + step) y val (nDigits - 1) scale fg bg

private partial def subCount (rem step acc : UInt64) : UInt64 :=
  if rem >= step then subCount (rem - step) step (acc + 1)
  else (acc <<< 32) ||| rem

/-- Draws a 3-digit decimal number (`0..999`, clamped) without division (`*`/`/` not in `lean.h`). -/
private def drawDec3 (x y val scale fg bg : UInt64) : BaseIO Unit := do
  let step := scale <<< 3
  let v := if val > 999 then 999 else val
  let hr := subCount v 100 0
  let h  := hr >>> 32
  let tr := subCount (hr &&& 0xFFFFFFFF) 10 0
  let t  := tr >>> 32
  let o  := tr &&& 0xFFFFFFFF
  drawCh x                  y (48 + h) scale fg bg
  drawCh (x + step)         y (48 + t) scale fg bg
  drawCh (x + (step <<< 1)) y (48 + o) scale fg bg

/-- Draws up to 8 ASCII characters packed little-endian in one `UInt64` (0 = stop). -/
private def drawPack8 (x y packed scale fg bg : UInt64) : BaseIO Unit := do
  let step := scale <<< 3
  let c0 := packed &&& 0xFF
  if c0 != 0 then drawCh x y c0 scale fg bg
  let c1 := (packed >>> 8) &&& 0xFF
  if c1 != 0 then drawCh (x + step) y c1 scale fg bg
  let c2 := (packed >>> 16) &&& 0xFF
  if c2 != 0 then drawCh (x + (step <<< 1)) y c2 scale fg bg
  let c3 := (packed >>> 24) &&& 0xFF
  if c3 != 0 then drawCh (x + step + (step <<< 1)) y c3 scale fg bg
  let c4 := (packed >>> 32) &&& 0xFF
  if c4 != 0 then drawCh (x + (step <<< 2)) y c4 scale fg bg
  let c5 := (packed >>> 40) &&& 0xFF
  if c5 != 0 then drawCh (x + (step <<< 2) + step) y c5 scale fg bg
  let c6 := (packed >>> 48) &&& 0xFF
  if c6 != 0 then drawCh (x + (step <<< 2) + (step <<< 1)) y c6 scale fg bg
  let c7 := (packed >>> 56) &&& 0xFF
  if c7 != 0 then drawCh (x + (step <<< 2) + (step <<< 1) + step) y c7 scale fg bg

/-- Draws a single Vault button `k ∈ 0..14` with highlight when `pressed == true`. -/
private def drawVaultBtn (k : UInt64) (pressed : Bool) : BaseIO Unit := do
  let x := btnX k
  let y := btnY k
  let w := btnW
  let h := btnH k
  let bg :=
    if k == vKeyVerify then if pressed then colEmerald else colEmeraldDark
    else if k == vKeyLock then if pressed then colRed else colRedDark
    else if k == vKeyHashGpt then if pressed then colCyan else colCyanDark
    else if k == vKeyClr || k == vKeyDel then if pressed then colAmber else colAmberDark
    else if pressed then colEmerald else colKeyBg
  let border :=
    if pressed then colWhite
    else if k == vKeyVerify then colEmerald
    else if k == vKeyLock then colRed
    else if k == vKeyHashGpt then colCyan
    else if k == vKeyClr || k == vKeyDel then colAmber
    else colKeyBorder
  let fg :=
    if pressed then colKeyPressFg
    else if k == vKeyVerify then colEmerald
    else if k == vKeyLock then colRed
    else if k == vKeyHashGpt then colCyan
    else if k == vKeyClr || k == vKeyDel then colAmber
    else colWhite
  drawBorderBox x y w h border bg
  if k <= vKey9 then
    -- Single large digit (scale 10 -> 80×80 px, centered in 376×264)
    drawCh (x + 148) (y + 92) (48 + k) 10 fg bg
  else if k == vKeyClr then
    -- "CLR" (3 chars at scale 6 -> 144×48 px)
    drawPack8 (x + 116) (y + 108) 0x0000000000524C43 6 fg bg
  else if k == vKeyDel then
    -- "DEL"
    drawPack8 (x + 116) (y + 108) 0x00000000004C4544 6 fg bg
  else if k == vKeyVerify then
    -- "VERIFY" (6 chars at scale 5 -> 240×40 px)
    drawPack8 (x + 68) (y + 140) 0x0000594649524556 5 fg bg
  else if k == vKeyLock then
    -- "LOCK" (4 chars at scale 6 -> 192×48 px)
    drawPack8 (x + 92) (y + 136) 0x000000004B434F4C 6 fg bg
  else
    -- "HASH-GPT" (8 chars at scale 4 -> 256×32 px)
    drawPack8 (x + 60) (y + 144) 0x5450472D48534148 4 fg bg

/-- Draws the 8 PIN entry indicator boxes (`idx < pinLen` filled emerald, never echoes cleartext). -/
private partial def drawPinDots (idx pinLen : UInt64) : BaseIO Unit := do
  if idx >= 8 then return ()
  let dx := (120 : UInt64) + (idx <<< 7) + (idx <<< 3)  -- 120 + idx * 136
  let filled := idx < pinLen
  let border := if filled then colEmerald else colPanelBorder
  let fill   := if filled then colEmeraldDark else colBg
  drawBorderBox dx 952 96 88 border fill
  if filled then
    fillRect64 (dx + 28) 976 40 40 colEmerald
  drawPinDots (idx + 1) pinLen

/-- Draws the complete Pure-Lean Vault App UI inside the Phone Shell content area
    (`y = 276..2732`, `x = 0..1344`), leaving the top status bar and bottom dock untouched:
    - `unlocked`   : `0` = LOCKED, `1` = UNLOCKED
    - `pinLen`     : number of entered PIN digits (`0..8`)
    - `keyFp32`    : 32-bit key fingerprint returned by `silo_vault_unlock_pin` (`0` if locked)
    - `gptHash64`  : live 64-bit BLAKE3 fingerprint of UFS LUN 0 LBA 1 GPT (`silo_vault_hash_ufs_dma`)
    - `wipeCount`  : live `total_secret_wipes` count from `pixel_main.c`
    - `pressedKey` : currently pressed button `0..14` or `0xFF` for none. -/
@[export silo_vault_draw]
def drawVault (unlocked pinLen keyFp32 : UInt32) (gptHash64 : UInt64)
    (wipeCount pressedKey : UInt32) : BaseIO Unit := do
  let isUnlocked := unlocked.toUInt64 != 0
  let pLen64 := pinLen.toUInt64
  let pk64 := pressedKey.toUInt64

  -- Clear ONLY the Phone Shell content area (y = 276..2732)
  fillRect64 0 shellTopY displayWidth (shellBotY - shellTopY) colBg

  -- 1. Header & Lock Status Card (x = 64..1280, y = 296..576)
  let cardBorder := if isUnlocked then colEmerald else colAmber
  drawBorderBox 64 296 1216 280 cardBorder colPanel
  -- "SILO VAULT  @[secret] + @*" (scale 4 -> 32 px/char)
  drawPack8 104 324 0x4156204F4C495320 4 colWhite colPanel   -- " SILO VA"
  drawPack8 360 324 0x0000402020544C55 4 colWhite colPanel   -- "ULT  @"
  drawPack8 552 324 0x5D7465726365735B 4 colCyan  colPanel   -- "[secret]"
  drawPack8 840 324 0x0000002A40202B20 4 colEmerald colPanel -- " + @*"

  -- Status badge (LOCKED vs UNLOCKED)
  if isUnlocked then
    drawBorderBox 104 388 380 84 colEmerald colEmeraldDark
    drawPack8 156 414 0x44454B434F4C4E55 4 colEmerald colEmeraldDark -- "UNLOCKED"
  else
    drawBorderBox 104 388 380 84 colAmber colAmberDark
    drawPack8 188 414 0x000044454B434F4C 4 colAmber colAmberDark     -- "LOCKED"

  -- Key Fingerprint ("FP:0xXXXXXXXX")
  drawPack8 524 414 0x00000078303A5046 4 colMuted colPanel -- "FP:0x"
  drawHexDigits 684 414 keyFp32.toUInt64 8 4 (if isUnlocked then colEmerald else colMuted) colPanel

  -- @[secret] Wipe Telemetry ("WIPES:NNN  ZEROIZED")
  drawPack8 104 504 0x00003A5345504957 4 colMuted colPanel -- "WIPES:"
  drawDec3  296 504 wipeCount.toUInt64 4 colCyan colPanel
  drawPack8 432 504 0x44455A494F52455A 4 colEmerald colPanel -- "ZEROIZED"

  -- 2. UFS GPT BLAKE3 Fingerprint Card (x = 64..1280, y = 604..844)
  drawBorderBox 64 604 1216 240 colPanelBorder colPanel
  drawPack8 104 636 0x2054504720534655 4 colCyan  colPanel -- "UFS GPT "
  drawPack8 360 636 0x2D33454B414C4220 4 colWhite colPanel -- " BLAKE3-"
  drawPack8 616 636 0x0000000000363532 4 colWhite colPanel -- "256"
  drawPack8 104 732 0x000000003A334220 5 colMuted colPanel -- " B3:"
  if gptHash64 != 0 then
    drawHexDigits 280 732 gptHash64 16 5 colEmerald colPanel
  else
    drawPack8 280 732 0x5341482050415420 5 colAmber colPanel -- " TAP HAS"
    drawPack8 600 732 0x0000005450472D48 5 colAmber colPanel -- "H-GPT"

  -- 3. PIN Entry Bar (x = 64..1280, y = 872..1068)
  drawBorderBox 64 872 1216 196 colPanelBorder colPanel
  drawPack8 104 892 0x3428204E49502020 3 colMuted colPanel -- "  PIN (4"
  drawPack8 296 892 0x000000494420382D 3 colMuted colPanel -- "-8 DI"
  drawPack8 416 892 0x0000002953544947 3 colMuted colPanel -- "GITS)"
  drawPinDots 0 pLen64

  -- 4. 3×4 PIN Keypad (0..9, CLR, DEL)
  drawVaultBtn vKey1 (pk64 == vKey1)
  drawVaultBtn vKey2 (pk64 == vKey2)
  drawVaultBtn vKey3 (pk64 == vKey3)
  drawVaultBtn vKey4 (pk64 == vKey4)
  drawVaultBtn vKey5 (pk64 == vKey5)
  drawVaultBtn vKey6 (pk64 == vKey6)
  drawVaultBtn vKey7 (pk64 == vKey7)
  drawVaultBtn vKey8 (pk64 == vKey8)
  drawVaultBtn vKey9 (pk64 == vKey9)
  drawVaultBtn vKeyClr (pk64 == vKeyClr)
  drawVaultBtn vKey0 (pk64 == vKey0)
  drawVaultBtn vKeyDel (pk64 == vKeyDel)

  -- 5. Action Buttons (VERIFY, LOCK, HASH-GPT)
  drawVaultBtn vKeyVerify (pk64 == vKeyVerify)
  drawVaultBtn vKeyLock (pk64 == vKeyLock)
  drawVaultBtn vKeyHashGpt (pk64 == vKeyHashGpt)

/-! ## 6. Full-Screen Boot PIN (BFU) & AFU Lock Screen (`1344 × 2992`, Zero Alloc) -/

-- Full-screen safe bounds (Pixel 9 Pro XL: clear top punch-hole camera `y >= 170` and bottom gesture edge)
abbrev displayHeight : UInt64 := 2992
abbrev lockSafeTopY  : UInt64 := 170
abbrev lockSafeBotY  : UInt64 := 2920

-- Lock screen modes & status codes
abbrev lockModeBootBfu : UInt64 := 0   -- Before First Unlock: PIN only, UDFPS gated
abbrev lockModeAfu     : UInt64 := 1   -- After First Unlock: PIN or UDFPS + HARD LOCK

abbrev lockTimeSrcNone : UInt64 := 0
abbrev lockTimeSrcRtc  : UInt64 := 1
abbrev lockTimeSrcNitz : UInt64 := 2

abbrev lockFpIdle      : UInt64 := 0
abbrev lockFpWrongPin  : UInt64 := 1
abbrev lockFpPinReq    : UInt64 := 2
abbrev lockFpUnlocked  : UInt64 := 3
abbrev lockFpHardLock  : UInt64 := 4
abbrev lockFpThrottle  : UInt64 := 5

abbrev lockUdBfuGated  : UInt64 := 0
abbrev lockUdReady     : UInt64 := 1
abbrev lockUdScanning  : UInt64 := 2
abbrev lockUdUnavail   : UInt64 := 3
abbrev lockUdRetry     : UInt64 := 4

-- Lock screen button codes (`0..14`, `0xFF` = miss)
abbrev lkKeyUnlock   : UInt64 := 12
abbrev lkKeyHardLock : UInt64 := 13
abbrev lkKeyUdfps    : UInt64 := 14

-- Symmetric 3-column geometry (`96 + 352 + 48 + 352 + 48 + 352 + 96 = 1344`)
abbrev lkCol0X    : UInt64 := 96
abbrev lkCol1X    : UInt64 := 496
abbrev lkCol2X    : UInt64 := 896
abbrev lkBtnW     : UInt64 := 352
abbrev lkPadH     : UInt64 := 220
abbrev lkRow0Y    : UInt64 := 856
abbrev lkRow1Y    : UInt64 := 1104
abbrev lkRow2Y    : UInt64 := 1352
abbrev lkRow3Y    : UInt64 := 1600
abbrev lkActY     : UInt64 := 1864
abbrev lkActH     : UInt64 := 180
abbrev lkUnlockW  : UInt64 := 752  -- spans col 0 + gap + col 1 (`96..848`)

-- Lower-center QFS4008 ultrasonic fingerprint target zone (`x = 452..892`, `y = 2220..2660`)
abbrev lkUdfpsX   : UInt64 := 452
abbrev lkUdfpsY   : UInt64 := 2220
abbrev lkUdfpsW   : UInt64 := 440
abbrev lkUdfpsH   : UInt64 := 440

@[inline] def lkBtnX (k : UInt64) : UInt64 :=
  if k == vKey1 || k == vKey4 || k == vKey7 || k == vKeyClr || k == lkKeyUnlock then lkCol0X
  else if k == vKey2 || k == vKey5 || k == vKey8 || k == vKey0 then lkCol1X
  else if k == lkKeyUdfps then lkUdfpsX
  else lkCol2X

@[inline] def lkBtnY (k : UInt64) : UInt64 :=
  if k == vKey1 || k == vKey2 || k == vKey3 then lkRow0Y
  else if k == vKey4 || k == vKey5 || k == vKey6 then lkRow1Y
  else if k == vKey7 || k == vKey8 || k == vKey9 then lkRow2Y
  else if k == vKeyClr || k == vKey0 || k == vKeyDel then lkRow3Y
  else if k == lkKeyUnlock || k == lkKeyHardLock then lkActY
  else lkUdfpsY

@[inline] def lkBtnWidth (k : UInt64) : UInt64 :=
  if k == lkKeyUnlock then lkUnlockW
  else if k == lkKeyUdfps then lkUdfpsW
  else lkBtnW

@[inline] def lkBtnHeight (k : UInt64) : UInt64 :=
  if k <= vKeyDel then lkPadH
  else if k == lkKeyUnlock || k == lkKeyHardLock then lkActH
  else lkUdfpsH

/-- Packs live clock fields into one `UInt32`:
    `bit 31 = valid`, `bits [25:24] = src (0=NONE, 1=RTC, 2=NITZ)`,
    `bits [15:8] = hour (0..23)`, `bits [7:0] = min (0..59)`.
    Out-of-range hour/min clears `valid` cleanly to `0`. -/
def packLockClock (valid src hour min : UInt64) : UInt64 :=
  if valid != 0 && hour <= 23 && min <= 59 then
    ((1 : UInt64) <<< 31) ||| ((src &&& 0x03) <<< 24) ||| (hour <<< 8) ||| min
  else
    0

/-- Packs Gregorian date into one `UInt32`:
    `bits [31:16] = year`, `bits [15:8] = mon (1..12)`, `bits [7:0] = day (1..31)`.
    Returns `0` if invalid. -/
def packLockDate (year mon day : UInt64) : UInt64 :=
  if year >= 2000 && year <= 2099 && mon >= 1 && mon <= 12 && day >= 1 && day <= 31 then
    (year <<< 16) ||| (mon <<< 8) ||| day
  else
    0

@[export silo_vault_pack_clock]
def packLockClockExport (valid src hour min : UInt32) : UInt32 :=
  (packLockClock valid.toUInt64 src.toUInt64 hour.toUInt64 min.toUInt64).toUInt32

@[export silo_vault_pack_date]
def packLockDateExport (year mon day : UInt32) : UInt32 :=
  (packLockDate year.toUInt64 mon.toUInt64 day.toUInt64).toUInt32

/-- Full-screen Lock Screen touch hit-tester (`1344 × 2992`).
    Returns `0..9`, `10` (`CLR`), `11` (`DEL`), `12` (`UNLOCK`), `13` (`HARD LOCK`),
    `14` (`UDFPS` ultrasonic target), or `0xFF` (miss). -/
@[export silo_vault_lock_hit_test]
def lockHitTest (x y : UInt32) : UInt32 :=
  let x64 := x.toUInt64
  let y64 := y.toUInt64
  if x64 >= displayWidth || y64 >= displayHeight || y64 < lockSafeTopY || y64 >= lockSafeBotY then
    vKeyNone.toUInt32
  else if inRect x64 y64 lkCol0X  lkRow0Y  lkBtnW    lkPadH   then vKey1.toUInt32
  else if inRect x64 y64 lkCol1X  lkRow0Y  lkBtnW    lkPadH   then vKey2.toUInt32
  else if inRect x64 y64 lkCol2X  lkRow0Y  lkBtnW    lkPadH   then vKey3.toUInt32
  else if inRect x64 y64 lkCol0X  lkRow1Y  lkBtnW    lkPadH   then vKey4.toUInt32
  else if inRect x64 y64 lkCol1X  lkRow1Y  lkBtnW    lkPadH   then vKey5.toUInt32
  else if inRect x64 y64 lkCol2X  lkRow1Y  lkBtnW    lkPadH   then vKey6.toUInt32
  else if inRect x64 y64 lkCol0X  lkRow2Y  lkBtnW    lkPadH   then vKey7.toUInt32
  else if inRect x64 y64 lkCol1X  lkRow2Y  lkBtnW    lkPadH   then vKey8.toUInt32
  else if inRect x64 y64 lkCol2X  lkRow2Y  lkBtnW    lkPadH   then vKey9.toUInt32
  else if inRect x64 y64 lkCol0X  lkRow3Y  lkBtnW    lkPadH   then vKeyClr.toUInt32
  else if inRect x64 y64 lkCol1X  lkRow3Y  lkBtnW    lkPadH   then vKey0.toUInt32
  else if inRect x64 y64 lkCol2X  lkRow3Y  lkBtnW    lkPadH   then vKeyDel.toUInt32
  else if inRect x64 y64 lkCol0X  lkActY   lkUnlockW lkActH   then lkKeyUnlock.toUInt32
  else if inRect x64 y64 lkCol2X  lkActY   lkBtnW    lkActH   then lkKeyHardLock.toUInt32
  else if inRect x64 y64 lkUdfpsX lkUdfpsY lkUdfpsW  lkUdfpsH then lkKeyUdfps.toUInt32
  else vKeyNone.toUInt32

/-- Mode-aware Lock Screen hit-tester:
    - In `mode == 0` (Boot/BFU): `HARD LOCK` (`13`) is suppressed (`0xFF`); `UDFPS` (`14`) still
      reports `14` so the caller can flash `"BFU: PIN FIRST"`.
    - In `mode != 0` (AFU): all 15 controls (`0..14`) are active. -/
@[export silo_vault_lock_hit_test_mode]
def lockHitTestMode (mode x y : UInt32) : UInt32 :=
  let k := lockHitTest x y
  if mode.toUInt64 == lockModeBootBfu && k.toUInt64 == lkKeyHardLock then
    vKeyNone.toUInt32
  else
    k

/-- Returns packed `(x << 48) | (y << 32) | (w << 16) | h` for lock-screen button `0..14`, or `0`. -/
@[export silo_vault_lock_btn_bounds]
def lockBtnBounds (key : UInt32) : UInt64 :=
  let k := key.toUInt64
  if k > lkKeyUdfps then 0
  else (lkBtnX k <<< 48) ||| (lkBtnY k <<< 32) ||| (lkBtnWidth k <<< 16) ||| lkBtnHeight k

/-! ### Kernel-Checked Lock Screen Geometry, Mode & Clock Proofs -/

theorem all_lock_button_centers_hit_exact_key :
    ∀ k : Fin 15,
      let k64 : UInt64 := UInt64.ofNat k.val
      let cx := (lkBtnX k64 + (lkBtnWidth k64 >>> 1)).toUInt32
      let cy := (lkBtnY k64 + (lkBtnHeight k64 >>> 1)).toUInt32
      lockHitTest cx cy = k64.toUInt32 := by decide

theorem all_lock_button_corners_hit_exact_key :
    ∀ k : Fin 15,
      let k64 : UInt64 := UInt64.ofNat k.val
      let x0 := lkBtnX k64
      let y0 := lkBtnY k64
      let x1 := x0 + lkBtnWidth k64 - 1
      let y1 := y0 + lkBtnHeight k64 - 1
      lockHitTest x0.toUInt32 y0.toUInt32 = k64.toUInt32 ∧
      lockHitTest x1.toUInt32 y0.toUInt32 = k64.toUInt32 ∧
      lockHitTest x0.toUInt32 y1.toUInt32 = k64.toUInt32 ∧
      lockHitTest x1.toUInt32 y1.toUInt32 = k64.toUInt32 := by decide

theorem lock_buttons_never_overlap :
    ∀ i j : Fin 15, i ≠ j →
      let ki : UInt64 := UInt64.ofNat i.val
      let kj : UInt64 := UInt64.ofNat j.val
      rectsDisjoint (lkBtnX ki) (lkBtnY ki) (lkBtnWidth ki) (lkBtnHeight ki)
                    (lkBtnX kj) (lkBtnY kj) (lkBtnWidth kj) (lkBtnHeight kj) = true := by decide

theorem all_lock_buttons_in_safe_bounds :
    ∀ k : Fin 15,
      let k64 : UInt64 := UInt64.ofNat k.val
      lkBtnX k64 + lkBtnWidth k64 <= displayWidth ∧
      lkBtnY k64 >= lockSafeTopY ∧
      lkBtnY k64 + lkBtnHeight k64 <= lockSafeBotY := by decide

theorem lock_mode_and_clock_proofs :
    -- HARD LOCK suppressed in Boot/BFU (0), active in AFU (1)
    lockHitTestMode 0 1072 1954 = 0xFF ∧
    lockHitTestMode 1 1072 1954 = 13 ∧
    -- UDFPS zone hits 14 in both modes; clock header & punch-hole margin miss
    lockHitTestMode 0 672 2440 = 14 ∧
    lockHitTestMode 1 672 2440 = 14 ∧
    lockHitTest 672 100 = 0xFF ∧
    lockHitTest 672 400 = 0xFF ∧
    lockHitTest 672 2950 = 0xFF ∧
    -- Clock & date packing validation
    packLockClock 1 lockTimeSrcRtc 23 59 = 0x8100173B ∧
    packLockClock 1 lockTimeSrcNitz 24 0 = 0 ∧
    packLockClock 0 lockTimeSrcRtc 12 30 = 0 ∧
    packLockDate 2026 12 14 = 0x07EA0C0E ∧
    packLockDate 1999 12 14 = 0 ∧
    packLockDate 2026 13 14 = 0 := by decide

/-! ### Full-Screen Lock Screen Renderer (Zero Heap Allocations, Zero Division) -/

private def drawDec2 (x y val scale fg bg : UInt64) : BaseIO Unit := do
  let step := scale <<< 3
  let v := if val > 99 then 99 else val
  let tr := subCount v 10 0
  let t : UInt64 := tr >>> 32
  let o : UInt64 := tr &&& 0xFFFFFFFF
  drawCh x          y (48 + t) scale fg bg
  drawCh (x + step) y (48 + o) scale fg bg

private def drawDec4 (x y val scale fg bg : UInt64) : BaseIO Unit := do
  let step := scale <<< 3
  let v := if val > 9999 then 9999 else val
  let r1 := subCount v 1000 0
  let th : UInt64 := r1 >>> 32
  let r2 := subCount (r1 &&& 0xFFFFFFFF) 100 0
  let h  : UInt64 := r2 >>> 32
  let r3 := subCount (r2 &&& 0xFFFFFFFF) 10 0
  let t  : UInt64 := r3 >>> 32
  let o  : UInt64 := r3 &&& 0xFFFFFFFF
  drawCh x                         y (48 + th) scale fg bg
  drawCh (x + step)                y (48 + h)  scale fg bg
  drawCh (x + (step <<< 1))        y (48 + t)  scale fg bg
  drawCh (x + step + (step <<< 1)) y (48 + o)  scale fg bg

private partial def drawLockPinDots (idx pinLen : UInt64) (accent : UInt64) : BaseIO Unit := do
  if idx >= 8 then return ()
  let dx := (152 : UInt64) + (idx <<< 7) + (idx <<< 2)  -- 152 + idx * 132
  let filled := idx < pinLen
  let border := if filled then accent else colPanelBorder
  let fill   := if filled then colKeyBg else colBg
  drawBorderBox dx 644 88 80 border fill
  if filled then
    fillRect64 (dx + 24) 664 40 40 accent
  drawLockPinDots (idx + 1) pinLen accent

private def drawLockBtn (mode k : UInt64) (pressed : Bool) : BaseIO Unit := do
  let isAfu := mode != lockModeBootBfu
  let x := lkBtnX k
  let y := lkBtnY k
  let w := lkBtnWidth k
  let h := lkBtnHeight k
  let bg :=
    if k == lkKeyUnlock then if pressed then colEmerald else colEmeraldDark
    else if k == lkKeyHardLock then
      if isAfu then if pressed then colRed else colRedDark else colPanel
    else if k == vKeyClr || k == vKeyDel then if pressed then colAmber else colAmberDark
    else if pressed then colCyan else colKeyBg
  let border :=
    if pressed then colWhite
    else if k == lkKeyUnlock then colEmerald
    else if k == lkKeyHardLock then if isAfu then colRed else colPanelBorder
    else if k == vKeyClr || k == vKeyDel then colAmber
    else colKeyBorder
  let fg :=
    if pressed then colKeyPressFg
    else if k == lkKeyUnlock then colEmerald
    else if k == lkKeyHardLock then if isAfu then colRed else colMuted
    else if k == vKeyClr || k == vKeyDel then colAmber
    else colWhite
  drawBorderBox x y w h border bg
  if k <= vKey9 then
    drawCh (x + 140) (y + 74) (48 + k) 9 fg bg
  else if k == vKeyClr then
    drawPack8 (x + 104) (y + 86) 0x0000000000524C43 6 fg bg  -- "CLR"
  else if k == vKeyDel then
    drawPack8 (x + 104) (y + 86) 0x00000000004C4544 6 fg bg  -- "DEL"
  else if k == lkKeyUnlock then
    drawPack8 (x + 232) (y + 66) 0x00004B434F4C4E55 6 fg bg  -- "UNLOCK"
  else if isAfu then
    drawPack8 (x + 112) (y + 42) 0x0000000044524148 4 fg bg  -- "HARD"
    drawPack8 (x + 112) (y + 102) 0x000000004B434F4C 4 fg bg -- "LOCK"
  else
    drawPack8 (x + 48)  (y + 74) 0x4546415320554642 4 fg bg  -- "BFU SAFE"

/-- Draws the lower-center QFS4008 ultrasonic fingerprint target reticle (`440 × 440` at `452, 2220`). -/
private def drawUdfpsTarget (mode udStatus : UInt64) (pressed : Bool) : BaseIO Unit := do
  let isAfu := mode != lockModeBootBfu
  let accent :=
    if pressed then colWhite
    else if udStatus == lockUdScanning then colCyan
    else if udStatus == lockUdRetry then colRed
    else if udStatus == lockUdReady && isAfu then colEmerald
    else if udStatus == lockUdUnavail then colAmber
    else colPanelBorder
  let fill := if pressed then colCyanDark else colPanel
  drawBorderBox lkUdfpsX lkUdfpsY lkUdfpsW lkUdfpsH accent fill
  -- Concentric ultrasonic target rings + simplified ridge bars (zero trig/floats)
  drawBorderBox (lkUdfpsX + 56)  (lkUdfpsY + 56)  328 328 accent colBg
  drawBorderBox (lkUdfpsX + 108) (lkUdfpsY + 108) 224 224 accent fill
  drawBorderBox (lkUdfpsX + 156) (lkUdfpsY + 156) 128 128 accent colBg
  fillRect64 (lkUdfpsX + 196) (lkUdfpsY + 188) 48 64 accent

  -- Label & status lines strictly below target (`y = 2690..2810`)
  drawPack8 480 2692 0x4553205350464455 4 colWhite colBg  -- "UDFPS SE"
  drawPack8 736 2692 0x00000000524F534E 4 colWhite colBg  -- "NSOR"
  if udStatus == lockUdBfuGated || !isAfu then
    drawPack8 448 2756 0x4E4950203A554642 4 colAmber colBg -- "BFU: PIN"
    drawPack8 704 2756 0x0000545352494620 4 colAmber colBg -- " FIRST"
  else if udStatus == lockUdScanning then
    drawPack8 496 2756 0x474E494E4E414353 4 colCyan colBg  -- "SCANNING"
    drawPack8 752 2756 0x00000000002E2E2E 4 colCyan colBg  -- "..."
  else if udStatus == lockUdUnavail then
    drawPack8 480 2756 0x5350464455204F4E 4 colAmber colBg -- "NO UDFPS"
    drawPack8 736 2756 0x0000000054455920 4 colAmber colBg -- " YET"
  else if udStatus == lockUdRetry then
    drawPack8 544 2756 0x5046205952544552 4 colRed colBg   -- "RETRY FP"
  else
    drawPack8 480 2756 0x4553204843554F54 4 colEmerald colBg -- "TOUCH SE"
    drawPack8 736 2756 0x00000000524F534E 4 colEmerald colBg -- "NSOR"

/-- Renders the full-screen **Boot PIN (BFU)** or **AFU Lock Screen** (`1344 × 2992`):
    - `mode`       : `0` = Boot/BFU Lock Screen, `1` = AFU Lock Screen
    - `pinLen`     : entered PIN digits `0..8` (never echoes cleartext)
    - `fpStatus`   : `0`=idle, `1`=wrong PIN, `2`=PIN req (BFU), `3`=unlocked, `4`=hard lock, `5`=throttled
    - `udStatus`   : `0`=BFU gated, `1`=ready, `2`=scanning, `3`=unavailable, `4`=retry
    - `clockPacked`: `(valid<<31)|(src<<24)|(hour<<8)|min` (`src`: `0`=NONE, `1`=RTC, `2`=NITZ)
    - `datePacked` : `(year<<16)|(mon<<8)|day` (or `0` when unknown)
    - `pressedKey` : `0..14` or `0xFF`. -/
@[export silo_vault_lock_draw]
def drawLockScreen
    (mode pinLen fpStatus udStatus clockPacked datePacked pressedKey : UInt32) : BaseIO Unit := do
  let m64 := mode.toUInt64
  let isAfu := m64 != lockModeBootBfu
  let accent := if isAfu then colCyan else colAmber
  let clk := clockPacked.toUInt64
  let dt  := datePacked.toUInt64
  let pk  := pressedKey.toUInt64
  let st  := fpStatus.toUInt64

  -- Full OLED clear (`1344 × 2992`)
  fillRect64 0 0 displayWidth displayHeight colBg

  -- 1. Security mode pill (`y = 192..268`, clear of punch-hole cutout `y < 170`)
  drawBorderBox 240 192 864 76 accent (if isAfu then colCyanDark else colAmberDark)
  if isAfu then
    drawPack8 480 214 0x000044454B434F4C 4 colCyan colCyanDark -- "LOCKED"
    drawPack8 672 214 0x0000554641202D20 4 colCyan colCyanDark -- " - AFU"
  else
    drawPack8 368 214 0x4E495020544F4F42 4 colAmber colAmberDark -- "BOOT PIN"
    drawPack8 624 214 0x202D204B434F4C20 4 colAmber colAmberDark -- " LOCK - "
    drawPack8 880 214 0x0000000000554642 4 colAmber colAmberDark -- "BFU"

  -- 2. Clock & date header (`y = 304..590`)
  drawBorderBox 96 304 1152 288 colPanelBorder colPanel
  let timeValid := (clk >>> 31) != 0
  let timeSrc := (clk >>> 24) &&& 0x03
  if timeValid then
    let hh := (clk >>> 8) &&& 0xFF
    let mm := clk &&& 0xFF
    drawDec2 312 332 hh 18 colWhite colPanel
    drawCh   600 332 58 18 accent   colPanel -- ':'
    drawDec2 744 332 mm 18 colWhite colPanel
  else
    drawCh 312 332 45 18 colMuted colPanel -- '-'
    drawCh 456 332 45 18 colMuted colPanel -- '-'
    drawCh 600 332 58 18 accent   colPanel -- ':'
    drawCh 744 332 45 18 colMuted colPanel -- '-'
    drawCh 888 332 45 18 colMuted colPanel -- '-'

  if dt != 0 then
    let yr := (dt >>> 16) &&& 0xFFFF
    let mo := (dt >>> 8) &&& 0xFF
    let dy := dt &&& 0xFF
    drawDec4 384 512 yr 4 colMuted colPanel
    drawCh   512 512 45 4 colMuted colPanel -- '-'
    drawDec2 544 512 mo 4 colMuted colPanel
    drawCh   608 512 45 4 colMuted colPanel -- '-'
    drawDec2 640 512 dy 4 colMuted colPanel
  else
    drawPack8 416 512 0x00454D4954204F4E 4 colMuted colPanel -- "NO TIME"

  if timeSrc == lockTimeSrcRtc then
    drawPack8 768 512 0x0000000000435452 4 colEmerald colPanel -- "RTC"
  else if timeSrc == lockTimeSrcNitz then
    drawPack8 768 512 0x000000005A54494E 4 colCyan colPanel    -- "NITZ"

  -- 3. Non-echoing 8-digit PIN indicator bar (`y = 620..748`)
  drawBorderBox 96 620 1152 128 colPanelBorder colPanel
  drawLockPinDots 0 pinLen.toUInt64 accent

  -- 4. Status strip (`y = 772..832`)
  if st == lockFpWrongPin then
    drawPack8 400 784 0x495020474E4F5257 4 colRed colBg      -- "WRONG PI"
    drawPack8 656 784 0x52544552202D204E 4 colRed colBg      -- "N - RETR"
    drawPack8 912 784 0x0000000000000059 4 colRed colBg      -- "Y"
  else if st == lockFpPinReq then
    drawPack8 384 784 0x55514552204E4950 4 colAmber colBg    -- "PIN REQU"
    drawPack8 640 784 0x4642282044455249 4 colAmber colBg    -- "IRED (BF"
    drawPack8 896 784 0x0000000000002955 4 colAmber colBg    -- "U)"
  else if st == lockFpHardLock then
    drawPack8 416 784 0x504957205359454B 4 colRed colBg      -- "KEYS WIP"
    drawPack8 672 784 0x2955464228204445 4 colRed colBg      -- "ED (BFU)"
  else if st == lockFpThrottle then
    drawPack8 416 784 0x54202D2054494157 4 colAmber colBg    -- "WAIT - T"
    drawPack8 672 784 0x44454C54544F5248 4 colAmber colBg    -- "HROTTLED"
  else if st == lockFpUnlocked then
    drawPack8 544 784 0x44454B434F4C4E55 4 colEmerald colBg  -- "UNLOCKED"
  else
    drawPack8 368 784 0x2D34205245544E45 4 colMuted colBg    -- "ENTER 4-"
    drawPack8 624 784 0x2054494749442038 4 colMuted colBg    -- "8 DIGIT "
    drawPack8 880 784 0x00000000004E4950 4 colMuted colBg    -- "PIN"

  -- 5. 3×4 PIN Keypad (`0..9`, `CLR`, `DEL`)
  drawLockBtn m64 vKey1 (pk == vKey1)
  drawLockBtn m64 vKey2 (pk == vKey2)
  drawLockBtn m64 vKey3 (pk == vKey3)
  drawLockBtn m64 vKey4 (pk == vKey4)
  drawLockBtn m64 vKey5 (pk == vKey5)
  drawLockBtn m64 vKey6 (pk == vKey6)
  drawLockBtn m64 vKey7 (pk == vKey7)
  drawLockBtn m64 vKey8 (pk == vKey8)
  drawLockBtn m64 vKey9 (pk == vKey9)
  drawLockBtn m64 vKeyClr (pk == vKeyClr)
  drawLockBtn m64 vKey0 (pk == vKey0)
  drawLockBtn m64 vKeyDel (pk == vKeyDel)

  -- 6. Primary actions: `UNLOCK` + `HARD LOCK`
  drawLockBtn m64 lkKeyUnlock (pk == lkKeyUnlock)
  drawLockBtn m64 lkKeyHardLock (pk == lkKeyHardLock)

  -- 7. Lower-center UDFPS ultrasonic fingerprint target + status text
  drawUdfpsTarget m64 udStatus.toUInt64 (pk == lkKeyUdfps)

end SiloVault
