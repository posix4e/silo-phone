import SiloPlatform.Types
import SiloEl2.Hal
import SiloEl2.Console
import SiloEl2.Vault
import SiloEl2.VaultStore
import SiloEl2.TrustyTipc
import SiloEl2.SecElem

/-! # SiloEl2.KeyBackend — Unified 3-Tier NIST P-256 Key Backend

Provides the unified P-256 hardware/EL2 key backend matching `LeanNative.Native.Client.Key`:
  `create (appId, keyId, access, hardware)`
  `publicKey (appId, keyId) -> pub65 (0x04 || x32 || y32)`
  `agree (appId, keyId, peerPub65) -> dh32`
  `sign (appId, keyId, input) -> sig64 (raw r32 || s32)`
  `delete (appId, keyId)`
  `info (appId, keyId) -> { backed, access, pub65 }`

3-Tier Architecture:
  - **Tier 3 (Titan M2 / StrongBox eSE)**: `SecElem` TRNG entropy seed hook + reserved StrongBox APDU slot.
  - **Tier 2 (Trusty KeyMint `com.android.trusty.keymaster`)**: Parameterized `TrustyTipc` client for
    `KM_GET_VERSION_2`/`KM_GET_VERSION`, `KM_ADD_RNG_ENTROPY`, `KM_GENERATE_KEY`, `KM_EXPORT_KEY`,
    `KM_BEGIN_OPERATION` / `KM_UPDATE_OPERATION` / `KM_FINISH_OPERATION` (`AGREE_KEY` & `SIGN`),
    and `KM_DELETE_KEY`. Cleanly falls back to Tier 1 on QEMU or if TIPC port is unavailable.
  - **Tier 1 (EL2 `@[secret]` P-256)**: Constant-time 4-limb `UInt64` Montgomery NIST P-256
    (zero big-`Nat`, Renes–Costello–Batina complete addition, `@[secret scrub]` kernels,
    RFC 6979 deterministic + optional TRNG-hedged ECDSA-SHA256, ECDH), sealed inside `VaultStore`.
-/

namespace SiloEl2

namespace KeyBackend

/-! ## 1. Public Interface Types -/

inductive Access where
  | unlocked
  | userPresence
  deriving Inhabited

def Access.toUInt8 : Access → UInt8
  | .unlocked     => 0
  | .userPresence => 1

instance : BEq Access where
  beq a b := a.toUInt8 == b.toUInt8

def Access.ofUInt8? : UInt8 → Option Access
  | 0 => some .unlocked
  | 1 => some .userPresence
  | _ => none

inductive Hardware where
  | required
  | preferred
  deriving Inhabited

def Hardware.toUInt8 : Hardware → UInt8
  | .required  => 0
  | .preferred => 1

instance : BEq Hardware where
  beq a b := a.toUInt8 == b.toUInt8

inductive Backed where
  | secureEnclave
  | strongbox
  | keymint
  | el2Vault
  | software
  deriving Inhabited

def Backed.toUInt8 : Backed → UInt8
  | .secureEnclave => 0
  | .strongbox     => 1
  | .keymint       => 2
  | .el2Vault      => 3
  | .software      => 4

instance : BEq Backed where
  beq a b := a.toUInt8 == b.toUInt8

def Backed.ofUInt8? : UInt8 → Option Backed
  | 0 => some .secureEnclave
  | 1 => some .strongbox
  | 2 => some .keymint
  | 3 => some .el2Vault
  | 4 => some .software
  | _ => none

inductive SignInput where
  | message (msg : ByteArray)
  | digest32 (d : ByteArray)

structure KeyInfo where
  backed : Backed := .el2Vault
  access : Access := .unlocked
  pub65  : ByteArray := ByteArray.emptyWithCapacity 0
  deriving Inhabited

inductive KeyPurpose where
  | sign
  | agree
  | both
  deriving Inhabited

def KeyPurpose.toUInt8 : KeyPurpose → UInt8
  | .sign  => 0
  | .agree => 1
  | .both  => 2

instance : BEq KeyPurpose where
  beq a b := a.toUInt8 == b.toUInt8

inductive KeyErr where
  | locked
  | notFound
  | alreadyExists
  | invalidInput
  | unsupported
  | backendError
  | cryptoError
  deriving Inhabited

def KeyErr.toUInt8 : KeyErr → UInt8
  | .locked        => 0
  | .notFound      => 1
  | .alreadyExists => 2
  | .invalidInput  => 3
  | .unsupported   => 4
  | .backendError  => 5
  | .cryptoError   => 6

instance : BEq KeyErr where
  beq a b := a.toUInt8 == b.toUInt8

structure BackendConfig where
  isQemuVirt              : Bool := true
  useTrusty               : Bool := true
  trustyStorageProxyReady : Bool := false
  useStrongbox            : Bool := false
  trustyShmPa             : UInt64 := TrustyTipc.shmDefaultPa
  trustyShmSz             : UInt64 := TrustyTipc.shmDefaultSz
  drbgCtrRef              : IO.Ref UInt64
  storeRef                : IO.Ref VaultStore.Store

/-! ## 2. Pure-Lean SHA-256 & HMAC-SHA256 (FIPS 180-4 / RFC 2104, Zero MMIO) -/

private def sha256K (i : Nat) : UInt32 :=
  match i with
  | 0  => 0x428a2f98 | 1  => 0x71374491 | 2  => 0xb5c0fbcf | 3  => 0xe9b5dba5
  | 4  => 0x3956c25b | 5  => 0x59f111f1 | 6  => 0x923f82a4 | 7  => 0xab1c5ed5
  | 8  => 0xd807aa98 | 9  => 0x12835b01 | 10 => 0x243185be | 11 => 0x550c7dc3
  | 12 => 0x72be5d74 | 13 => 0x80deb1fe | 14 => 0x9bdc06a7 | 15 => 0xc19bf174
  | 16 => 0xe49b69c1 | 17 => 0xefbe4786 | 18 => 0x0fc19dc6 | 19 => 0x240ca1cc
  | 20 => 0x2de92c6f | 21 => 0x4a7484aa | 22 => 0x5cb0a9dc | 23 => 0x76f988da
  | 24 => 0x983e5152 | 25 => 0xa831c66d | 26 => 0xb00327c8 | 27 => 0xbf597fc7
  | 28 => 0xc6e00bf3 | 29 => 0xd5a79147 | 30 => 0x06ca6351 | 31 => 0x14292967
  | 32 => 0x27b70a85 | 33 => 0x2e1b2138 | 34 => 0x4d2c6dfc | 35 => 0x53380d13
  | 36 => 0x650a7354 | 37 => 0x766a0abb | 38 => 0x81c2c92e | 39 => 0x92722c85
  | 40 => 0xa2bfe8a1 | 41 => 0xa81a664b | 42 => 0xc24b8b70 | 43 => 0xc76c51a3
  | 44 => 0xd192e819 | 45 => 0xd6990624 | 46 => 0xf40e3585 | 47 => 0x106aa070
  | 48 => 0x19a4c116 | 49 => 0x1e376c08 | 50 => 0x2748774c | 51 => 0x34b0bcb5
  | 52 => 0x391c0cb3 | 53 => 0x4ed8aa4a | 54 => 0x5b9cca4f | 55 => 0x682e6ff3
  | 56 => 0x748f82ee | 57 => 0x78a5636f | 58 => 0x84c87814 | 59 => 0x8cc70208
  | 60 => 0x90befffa | 61 => 0xa4506ceb | 62 => 0xbef9a3f7 | _  => 0xc67178f2

@[inline] private def rotr32 (x : UInt32) (n : UInt32) : UInt32 :=
  (x >>> n) ||| (x <<< ((32 : UInt32) - n))

private def mkFillBytes (n : Nat) (v : UInt8) : ByteArray := Id.run do
  let mut out := ByteArray.emptyWithCapacity n
  for _ in [:n] do out := out.push v
  return out

@[inline] private def readU32Be (b : @& ByteArray) (idx : Nat) : UInt32 :=
  let o := idx * 4
  ((b.get! o).toUInt32 <<< 24) |||
  ((b.get! (o + 1)).toUInt32 <<< 16) |||
  ((b.get! (o + 2)).toUInt32 <<< 8) |||
  (b.get! (o + 3)).toUInt32

@[inline] private def writeU32Be (b : ByteArray) (idx : Nat) (v : UInt32) : ByteArray :=
  let o := idx * 4
  let b0 := b.set! o (v >>> 24).toUInt8
  let b1 := b0.set! (o + 1) (v >>> 16).toUInt8
  let b2 := b1.set! (o + 2) (v >>> 8).toUInt8
  b2.set! (o + 3) v.toUInt8

def sha256 (msg : @& ByteArray) : ByteArray := Id.run do
  let n := msg.size
  let bitLen : UInt64 := n.toUInt64 <<< 3
  let padZero := (55 - (n % 64) + 64) % 64
  let total := n + 1 + padZero + 8
  let mut padded := ByteArray.emptyWithCapacity total
  for i in [:n] do
    padded := padded.push (msg.get! i)
  padded := padded.push 0x80
  for _ in [:padZero] do
    padded := padded.push 0
  for i in [:8] do
    padded := padded.push ((bitLen >>> ((7 - i) * 8).toUInt64).toUInt8)
  let mut h0 : UInt32 := 0x6a09e667
  let mut h1 : UInt32 := 0xbb67ae85
  let mut h2 : UInt32 := 0x3c6ef372
  let mut h3 : UInt32 := 0xa54ff53a
  let mut h4 : UInt32 := 0x510e527f
  let mut h5 : UInt32 := 0x9b05688c
  let mut h6 : UInt32 := 0x1f83d9ab
  let mut h7 : UInt32 := 0x5be0cd19
  let blocks := total / 64
  for bi in [:blocks] do
    let off := bi * 64
    let mut w := mkFillBytes 256 0
    for i in [:16] do
      let j := off + i * 4
      let wi : UInt32 :=
        ((padded.get! j).toUInt32 <<< 24) |||
        ((padded.get! (j + 1)).toUInt32 <<< 16) |||
        ((padded.get! (j + 2)).toUInt32 <<< 8) |||
        (padded.get! (j + 3)).toUInt32
      w := writeU32Be w i wi
    for i in [16:64] do
      let w15 := readU32Be w (i - 15)
      let w2  := readU32Be w (i - 2)
      let s0 := rotr32 w15 7 ^^^ rotr32 w15 18 ^^^ (w15 >>> 3)
      let s1 := rotr32 w2 17 ^^^ rotr32 w2 19 ^^^ (w2 >>> 10)
      w := writeU32Be w i (readU32Be w (i - 16) + s0 + readU32Be w (i - 7) + s1)
    let mut a := h0; let mut b := h1; let mut c := h2; let mut d := h3
    let mut e := h4; let mut f := h5; let mut g := h6; let mut h := h7
    for i in [:64] do
      let bigS1 := rotr32 e 6 ^^^ rotr32 e 11 ^^^ rotr32 e 25
      let ch := (e &&& f) ^^^ ((~~~e) &&& g)
      let temp1 := h + bigS1 + ch + sha256K i + readU32Be w i
      let bigS0 := rotr32 a 2 ^^^ rotr32 a 13 ^^^ rotr32 a 22
      let maj := (a &&& b) ^^^ (a &&& c) ^^^ (b &&& c)
      let temp2 := bigS0 + maj
      h := g; g := f; f := e; e := d + temp1
      d := c; c := b; b := a; a := temp1 + temp2
    h0 := h0 + a; h1 := h1 + b; h2 := h2 + c; h3 := h3 + d
    h4 := h4 + e; h5 := h5 + f; h6 := h6 + g; h7 := h7 + h
  let mut out := ByteArray.emptyWithCapacity 32
  for hw in [h0, h1, h2, h3, h4, h5, h6, h7] do
    out := (((out.push (hw >>> 24).toUInt8).push (hw >>> 16).toUInt8).push (hw >>> 8).toUInt8).push hw.toUInt8
  return out

def hmacSha256 (key msg : @& ByteArray) : ByteArray := Id.run do
  let k0 := if key.size > 64 then sha256 key else key
  let mut ipad := ByteArray.emptyWithCapacity (64 + msg.size)
  let mut opad := ByteArray.emptyWithCapacity (64 + 32)
  for i in [:64] do
    let kb : UInt8 := if i < k0.size then k0.get! i else 0
    ipad := ipad.push (kb ^^^ 0x36)
    opad := opad.push (kb ^^^ 0x5C)
  for i in [:msg.size] do
    ipad := ipad.push (msg.get! i)
  let inner := sha256 ipad
  for i in [:32] do
    opad := opad.push (inner.get! i)
  return sha256 opad

/-! ## 3. Tier 1: Constant-Time 4-Limb `UInt64` Montgomery NIST P-256 (`@[secret]`) -/

@[secret]
structure Fe256 where
  l0 : UInt64
  l1 : UInt64
  l2 : UInt64
  l3 : UInt64

-- P-256 constants (4 little-endian UInt64 limbs)
private def pLimb0 : UInt64 := 0xFFFFFFFFFFFFFFFF
private def pLimb1 : UInt64 := 0x00000000FFFFFFFF
private def pLimb2 : UInt64 := 0x0000000000000000
private def pLimb3 : UInt64 := 0xFFFFFFFF00000001
private def muP    : UInt64 := 0x0000000000000001

private def nLimb0 : UInt64 := 0xF3B9CAC2FC632551
private def nLimb1 : UInt64 := 0xBCE6FAADA7179E84
private def nLimb2 : UInt64 := 0xFFFFFFFFFFFFFFFF
private def nLimb3 : UInt64 := 0xFFFFFFFF00000000
private def muN    : UInt64 := 0xCCD1C8AAEE00BC4F

private def mkFeP (_ : Unit := ()) : @* Fe256 := ⟨pLimb0, pLimb1, pLimb2, pLimb3⟩
private def mkFeN (_ : Unit := ()) : @* Fe256 := ⟨nLimb0, nLimb1, nLimb2, nLimb3⟩

-- Montgomery constants mod p (R = 2^256 mod p)
private def mkFeOneP (_ : Unit := ()) : @* Fe256 := ⟨0x0000000000000001, 0xFFFFFFFF00000000, 0xFFFFFFFFFFFFFFFF, 0x00000000FFFFFFFE⟩
private def mkFeR2P  (_ : Unit := ()) : @* Fe256 := ⟨0x0000000000000003, 0xFFFFFFFBFFFFFFFF, 0xFFFFFFFFFFFFFFFE, 0x00000004FFFFFFFD⟩
private def mkFeBP   (_ : Unit := ()) : @* Fe256 := ⟨0xD89CDF6229C4BDDF, 0xACF005CD78843090, 0xE5A220ABF7212ED6, 0xDC30061D04874834⟩
private def mkFeGxP  (_ : Unit := ()) : @* Fe256 := ⟨0x79E730D418A9143C, 0x75BA95FC5FEDB601, 0x79FB732B77622510, 0x18905F76A53755C6⟩
private def mkFeGyP  (_ : Unit := ()) : @* Fe256 := ⟨0xDDF25357CE95560A, 0x8B4AB8E4BA19E45C, 0xD2E88688DD21F325, 0x8571FF1825885D85⟩

-- Montgomery constants mod n (R = 2^256 mod n)
private def mkFeOneN (_ : Unit := ()) : @* Fe256 := ⟨0x0C46353D039CDAAF, 0x4319055258E8617B, 0x0000000000000000, 0x00000000FFFFFFFF⟩
private def mkFeR2N  (_ : Unit := ()) : @* Fe256 := ⟨0x83244C95BE79EEA2, 0x4699799C49BD6FA6, 0x2845B2392B6BEC59, 0x66E12D94F3D95620⟩

@[inline, secret]
private def eqMask64 (a b : @pub UInt64) : UInt64 :=
  let d : @pub UInt64 := a ^^^ b
  let nz : @pub UInt64 := (d ||| ((0 : UInt64) - d)) >>> (63 : UInt64)
  (0 : UInt64) - ((1 : UInt64) - nz)

@[inline, secret]
private def selectLimb4 (wordIdx : @pub UInt64) (o0 o1 o2 o3 : UInt64) : UInt64 :=
  let m0 := eqMask64 wordIdx 0
  let m1 := eqMask64 wordIdx 1
  let m2 := eqMask64 wordIdx 2
  let m3 := eqMask64 wordIdx 3
  (o0 &&& m0) ||| (o1 &&& m1) ||| (o2 &&& m2) ||| (o3 &&& m3)

/-- Branchless 64-bit add with carry-in `c ∈ {0, 1}` -> `(sum, cout ∈ {0, 1})`. -/
@[inline, secret]
private def addc64 (x y c : UInt64) : UInt64 × UInt64 :=
  let s1 := x + y
  let c1 := ((x &&& y) ||| ((x ||| y) &&& (s1 ^^^ 0xFFFFFFFFFFFFFFFF))) >>> 63
  let s2 := s1 + c
  let c2 := ((s1 &&& c) ||| ((s1 ||| c) &&& (s2 ^^^ 0xFFFFFFFFFFFFFFFF))) >>> 63
  (s2, c1 ||| c2)

/-- Branchless 64-bit subtract with borrow-in `br ∈ {0, 1}` -> `(diff, bout ∈ {0, 1})`. -/
@[inline, secret]
private def subb64 (x y br : UInt64) : UInt64 × UInt64 :=
  let nx := x ^^^ 0xFFFFFFFFFFFFFFFF
  let d1 := x - y
  let b1 := ((nx &&& y) ||| ((nx ||| y) &&& d1)) >>> 63
  let nd1 := d1 ^^^ 0xFFFFFFFFFFFFFFFF
  let d2 := d1 - br
  let b2 := ((nd1 &&& br) ||| ((nd1 ||| br) &&& d2)) >>> 63
  (d2, b1 ||| b2)

/-- Branchless 64x64 -> 128-bit unsigned product `(lo, hi)`. -/
@[inline, secret]
private def mul64x64 (a b : UInt64) : UInt64 × UInt64 :=
  let m32 : @pub UInt64 := 0xFFFFFFFF
  let s32 : @pub UInt64 := 32
  let a0 := a &&& m32
  let a1 := a >>> s32
  let b0 := b &&& m32
  let b1 := b >>> s32
  let p0 := a0 * b0
  let p1 := a0 * b1
  let p2 := a1 * b0
  let p3 := a1 * b1
  let mid := (p0 >>> s32) + (p1 &&& m32) + (p2 &&& m32)
  let lo := (p0 &&& m32) ||| (mid <<< s32)
  let hi := p3 + (p1 >>> s32) + (p2 >>> s32) + (mid >>> s32)
  (lo, hi)

/-- Constant-time 4-limb `(a + b) mod m` returning limb `wordIdx` (`0..3`).
    Computes `d = (a + b) - m` in 1 pass, then adds back `(m & mask)` if `a + b < m`,
    matching `feSubModWordKernel` register pressure (0 spills on ARM64 & x86_64). -/
@[noinline, secret scrub]
def feAddModWordKernel (a b m : @& Fe256) (wordIdx : @pub UInt64) : UInt64 :=
  let (s0, c0) := addc64 a.l0 b.l0 0
  let (d0, r0) := subb64 s0 m.l0 0
  let (s1, c1) := addc64 a.l1 b.l1 c0
  let (d1, r1) := subb64 s1 m.l1 r0
  let (s2, c2) := addc64 a.l2 b.l2 c1
  let (d2, r2) := subb64 s2 m.l2 r1
  let (s3, c3) := addc64 a.l3 b.l3 c2
  let (d3, r3) := subb64 s3 m.l3 r2
  let (_, br)  := subb64 c3 0 r3
  let mask : UInt64 := (0 : UInt64) - br -- all-1s if (a + b) < m (add m back)
  let (o0, k0) := addc64 d0 (m.l0 &&& mask) 0
  let (o1, k1) := addc64 d1 (m.l1 &&& mask) k0
  let (o2, k2) := addc64 d2 (m.l2 &&& mask) k1
  let (o3, _)  := addc64 d3 (m.l3 &&& mask) k2
  declassify% "p256 add w" (selectLimb4 wordIdx o0 o1 o2 o3)

/-- Constant-time 4-limb `(a - b) mod m` returning limb `wordIdx` (`0..3`). -/
@[noinline, secret scrub]
def feSubModWordKernel (a b m : @& Fe256) (wordIdx : @pub UInt64) : UInt64 :=
  let (d0, r0) := subb64 a.l0 b.l0 0
  let (d1, r1) := subb64 a.l1 b.l1 r0
  let (d2, r2) := subb64 a.l2 b.l2 r1
  let (d3, r3) := subb64 a.l3 b.l3 r2
  let mask : UInt64 := (0 : UInt64) - r3 -- all-1s if borrow (add m)
  let (s0, c0) := addc64 d0 (m.l0 &&& mask) 0
  let (s1, c1) := addc64 d1 (m.l1 &&& mask) c0
  let (s2, c2) := addc64 d2 (m.l2 &&& mask) c1
  let (s3, _)  := addc64 d3 (m.l3 &&& mask) c2
  declassify% "p256 sub w" (selectLimb4 wordIdx s0 s1 s2 s3)

@[inline, secret]
private def selectLimb2 (sel : @pub UInt64) (v0 v1 : UInt64) : UInt64 :=
  let m0 := eqMask64 sel 0
  let m1 := eqMask64 sel 1
  (v0 &&& m0) ||| (v1 &&& m1)

/-- Constant-time 64x64 -> 128-bit product `a[idxA] * b[idxB]` returning low (`wordIdx=0`) or high (`wordIdx=1`) limb.
    Only 2 scalar operands (`aW, bW`) -> 0 spills on both ARM64 and 14-GPR x86_64. -/
@[noinline, secret scrub]
def feMul64WordKernel (a b : @& Fe256) (idxA idxB wordIdx : @pub UInt64) : UInt64 :=
  let aW := selectLimb4 idxA a.l0 a.l1 a.l2 a.l3
  let bW := selectLimb4 idxB b.l0 b.l1 b.l2 b.l3
  let (lo, hi) := mul64x64 aW bW
  declassify% "p256 m64 w" (selectLimb2 wordIdx lo hi)

/-- Constant-time 256-bit `x + y`, returning limb `wordIdx ∈ 0..3` or carry-out `0/1` for `wordIdx = 4`. -/
@[noinline, secret scrub]
def feAddCarryWordKernel (x y : @& Fe256) (wordIdx : @pub UInt64) : UInt64 :=
  let (s0, c0) := addc64 x.l0 y.l0 0
  let (s1, c1) := addc64 x.l1 y.l1 c0
  let (s2, c2) := addc64 x.l2 y.l2 c1
  let (s3, c3) := addc64 x.l3 y.l3 c2
  let out := selectLimb4 wordIdx s0 s1 s2 s3
  let out := out ||| (c3 &&& eqMask64 wordIdx 4)
  declassify% "p256 addc w" out

/-- Constant-time final Montgomery reduction `(pHi + qmHi + (pLo != 0 ? 1 : 0)) mod m`, word `wordIdx`. -/
@[noinline, secret scrub]
def feMontFinalWordKernel (pHi qmHi m pLo : @& Fe256) (wordIdx : @pub UInt64) : UInt64 :=
  let pLoAny := pLo.l0 ||| pLo.l1 ||| pLo.l2 ||| pLo.l3
  let cIn : UInt64 := (1 : UInt64) - CT.isZero64 pLoAny
  let (s0, c0) := addc64 pHi.l0 qmHi.l0 cIn
  let (d0, r0) := subb64 s0 m.l0 0
  let (s1, c1) := addc64 pHi.l1 qmHi.l1 c0
  let (d1, r1) := subb64 s1 m.l1 r0
  let (s2, c2) := addc64 pHi.l2 qmHi.l2 c1
  let (d2, r2) := subb64 s2 m.l2 r1
  let (s3, c3) := addc64 pHi.l3 qmHi.l3 c2
  let (d3, r3) := subb64 s3 m.l3 r2
  let (_, br)  := subb64 c3 0 r3
  let mask : UInt64 := (0 : UInt64) - br
  let (o0, k0) := addc64 d0 (m.l0 &&& mask) 0
  let (o1, k1) := addc64 d1 (m.l1 &&& mask) k0
  let (o2, k2) := addc64 d2 (m.l2 &&& mask) k1
  let (o3, _)  := addc64 d3 (m.l3 &&& mask) k2
  declassify% "p256 mfin w" (selectLimb4 wordIdx o0 o1 o2 o3)

-- (-p)^(-1) mod 2^256 and (-n)^(-1) mod 2^256 for 256-bit Montgomery reduction
private def mkMu256P (_ : Unit := ()) : @* Fe256 :=
  ⟨0x0000000000000001, 0x0000000100000000, 0x0000000000000000, 0xFFFFFFFF00000002⟩

private def mkMu256N (_ : Unit := ()) : @* Fe256 :=
  ⟨0xCCD1C8AAEE00BC4F, 0x48C944087D74D2E4, 0x50FE77ECC588C6F6, 0x60D06633A9D6281C⟩

/-- Constant-time bit-selected mux: returns `a[wordIdx]` if `bit(bitSrc, bitIdx) == 1`, else `b[wordIdx]`.
    Keeps secret scalar bit strictly inside `@[secret scrub]`. -/
@[noinline, secret scrub]
def feCselectBitWordKernel (bitSrc : @& Fe256) (bitIdx : @pub UInt64)
    (a b : @& Fe256) (wordIdx : @pub UInt64) : UInt64 :=
  let limbIdx : @pub UInt64 := bitIdx >>> (6 : UInt64)
  let shift   : @pub UInt64 := bitIdx &&& (63 : UInt64)
  let w := selectLimb4 limbIdx bitSrc.l0 bitSrc.l1 bitSrc.l2 bitSrc.l3
  let bit := (w >>> shift) &&& 1
  let mask : UInt64 := (0 : UInt64) - bit
  let nmask := mask ^^^ 0xFFFFFFFFFFFFFFFF
  let va := selectLimb4 wordIdx a.l0 a.l1 a.l2 a.l3
  let vb := selectLimb4 wordIdx b.l0 b.l1 b.l2 b.l3
  declassify% "p256 csel w" ((va &&& mask) ||| (vb &&& nmask))

/-- Constant-time `a == 0` check inside `@[secret scrub]`. Returns `1` iff zero. -/
@[noinline, secret scrub]
def feIsZeroKernel (a : @& Fe256) : UInt64 :=
  let acc := a.l0 ||| a.l1 ||| a.l2 ||| a.l3
  declassify% "p256 iszero" (CT.isZero64 acc)

/-- Constant-time unsigned `a < b` check inside `@[secret scrub]`. Returns `1` iff `a < b`. -/
@[noinline, secret scrub]
def feLtKernel (a b : @& Fe256) : UInt64 :=
  let (_, r0) := subb64 a.l0 b.l0 0
  let (_, r1) := subb64 a.l1 b.l1 r0
  let (_, r2) := subb64 a.l2 b.l2 r1
  let (_, r3) := subb64 a.l3 b.l3 r2
  declassify% "p256 lt" r3

/-- Constant-time `a == b` check inside `@[secret scrub]`. Returns `1` iff equal. -/
@[noinline, secret scrub]
def feEqKernel (a b : @& Fe256) : UInt64 :=
  let d := (a.l0 ^^^ b.l0) ||| (a.l1 ^^^ b.l1) ||| (a.l2 ^^^ b.l2) ||| (a.l3 ^^^ b.l3)
  declassify% "p256 eq" (CT.isZero64 d)

/-- Declassifies a public `Fe256` limb (`pub65` / `sig64` / `dh32` output only). -/
@[noinline, secret scrub]
def feReadWordPublicKernel (a : @& Fe256) (wordIdx : @pub UInt64) : UInt64 :=
  declassify% "p256 pub w" (selectLimb4 wordIdx a.l0 a.l1 a.l2 a.l3)

/-! ### Wrappers over `@[secret scrub]` kernels -/

private def feAddMod (a b m : @& Fe256) : @* Fe256 :=
  ⟨feAddModWordKernel a b m 0, feAddModWordKernel a b m 1,
   feAddModWordKernel a b m 2, feAddModWordKernel a b m 3⟩

private def feSubMod (a b m : @& Fe256) : @* Fe256 :=
  ⟨feSubModWordKernel a b m 0, feSubModWordKernel a b m 1,
   feSubModWordKernel a b m 2, feSubModWordKernel a b m 3⟩

private def mul64Lo (a b : @& Fe256) (idxA idxB : UInt64) : UInt64 :=
  feMul64WordKernel a b idxA idxB 0

private def mul64Hi (a b : @& Fe256) (idxA idxB : UInt64) : UInt64 :=
  feMul64WordKernel a b idxA idxB 1

private def feAdd256 (x y : @& Fe256) : @* Fe256 :=
  ⟨feAddCarryWordKernel x y 0, feAddCarryWordKernel x y 1,
   feAddCarryWordKernel x y 2, feAddCarryWordKernel x y 3⟩

private def feMul256Low (a b : @& Fe256) : @* Fe256 :=
  let s0 : @* Fe256 := ⟨mul64Lo a b 0 0, mul64Hi a b 0 0, mul64Lo a b 0 2, mul64Hi a b 0 2⟩
  let t1 : @* Fe256 := ⟨0, mul64Lo a b 0 1, mul64Hi a b 0 1, mul64Lo a b 0 3⟩
  let t2 : @* Fe256 := ⟨0, mul64Lo a b 1 0, mul64Hi a b 1 0, mul64Lo a b 1 2⟩
  let t3 : @* Fe256 := ⟨0, 0, mul64Lo a b 1 1, mul64Hi a b 1 1⟩
  let t4 : @* Fe256 := ⟨0, 0, mul64Lo a b 2 0, mul64Hi a b 2 0⟩
  let t5 : @* Fe256 := ⟨0, 0, 0, mul64Lo a b 2 1⟩
  let t6 : @* Fe256 := ⟨0, 0, 0, mul64Lo a b 3 0⟩
  feAdd256 (feAdd256 (feAdd256 (feAdd256 (feAdd256 (feAdd256 s0 t1) t2) t3) t4) t5) t6

private def feMul256High (a b : @& Fe256) : @* Fe256 :=
  let s0 : @* Fe256 := ⟨mul64Lo a b 0 0, mul64Hi a b 0 0, mul64Lo a b 0 2, mul64Hi a b 0 2⟩
  let t1 : @* Fe256 := ⟨0, mul64Lo a b 0 1, mul64Hi a b 0 1, mul64Lo a b 0 3⟩
  let c1 := feAddCarryWordKernel s0 t1 4; let s1 := feAdd256 s0 t1
  let t2 : @* Fe256 := ⟨0, mul64Lo a b 1 0, mul64Hi a b 1 0, mul64Lo a b 1 2⟩
  let c2 := feAddCarryWordKernel s1 t2 4; let s2 := feAdd256 s1 t2
  let t3 : @* Fe256 := ⟨0, 0, mul64Lo a b 1 1, mul64Hi a b 1 1⟩
  let c3 := feAddCarryWordKernel s2 t3 4; let s3 := feAdd256 s2 t3
  let t4 : @* Fe256 := ⟨0, 0, mul64Lo a b 2 0, mul64Hi a b 2 0⟩
  let c4 := feAddCarryWordKernel s3 t4 4; let s4 := feAdd256 s3 t4
  let t5 : @* Fe256 := ⟨0, 0, 0, mul64Lo a b 2 1⟩
  let c5 := feAddCarryWordKernel s4 t5 4; let s5 := feAdd256 s4 t5
  let t6 : @* Fe256 := ⟨0, 0, 0, mul64Lo a b 3 0⟩
  let c6 := feAddCarryWordKernel s5 t6 4
  let cLoSum := c1 + c2 + c3 + c4 + c5 + c6
  let h0 : @* Fe256 := ⟨mul64Lo a b 1 3, mul64Hi a b 1 3, mul64Lo a b 3 3, mul64Hi a b 3 3⟩
  let h1 : @* Fe256 := ⟨mul64Lo a b 2 2, mul64Hi a b 2 2, 0, 0⟩
  let h2 : @* Fe256 := ⟨mul64Lo a b 3 1, mul64Hi a b 3 1, 0, 0⟩
  let h3 : @* Fe256 := ⟨mul64Hi a b 0 3, mul64Lo a b 2 3, mul64Hi a b 2 3, 0⟩
  let h4 : @* Fe256 := ⟨mul64Hi a b 1 2, mul64Lo a b 3 2, mul64Hi a b 3 2, 0⟩
  let h5 : @* Fe256 := ⟨mul64Hi a b 2 1, 0, 0, 0⟩
  let h6 : @* Fe256 := ⟨mul64Hi a b 3 0, 0, 0, 0⟩
  let h7 : @* Fe256 := ⟨cLoSum, 0, 0, 0⟩
  feAdd256 (feAdd256 (feAdd256 (feAdd256 (feAdd256 (feAdd256 (feAdd256 h0 h1) h2) h3) h4) h5) h6) h7

private def feMontMulWithMu256 (a b m mu256 : @& Fe256) : @* Fe256 :=
  let pLo := feMul256Low a b
  let pHi := feMul256High a b
  let q := feMul256Low pLo mu256
  let qmHi := feMul256High q m
  ⟨feMontFinalWordKernel pHi qmHi m pLo 0, feMontFinalWordKernel pHi qmHi m pLo 1,
   feMontFinalWordKernel pHi qmHi m pLo 2, feMontFinalWordKernel pHi qmHi m pLo 3⟩

@[inline] private def feAddP (a b : @& Fe256) : @* Fe256 :=
  let m := mkFeP (); feAddMod a b m
@[inline] private def feSubP (a b : @& Fe256) : @* Fe256 :=
  let m := mkFeP (); feSubMod a b m
@[inline] private def feMulP (a b : @& Fe256) : @* Fe256 :=
  let m := mkFeP (); let mu := mkMu256P (); feMontMulWithMu256 a b m mu
@[inline] private def feSqrP (a : @& Fe256) : @* Fe256 :=
  let m := mkFeP (); let mu := mkMu256P (); feMontMulWithMu256 a a m mu

@[inline] private def feAddN (a b : @& Fe256) : @* Fe256 :=
  let m := mkFeN (); feAddMod a b m
@[inline] private def feMulN (a b : @& Fe256) : @* Fe256 :=
  let m := mkFeN (); let mu := mkMu256N (); feMontMulWithMu256 a b m mu
@[inline] private def feSqrN (a : @& Fe256) : @* Fe256 :=
  let m := mkFeN (); let mu := mkMu256N (); feMontMulWithMu256 a a m mu

@[inline] private def feToMontP (a : @& Fe256) : @* Fe256 :=
  let r2 := mkFeR2P (); feMulP a r2
@[inline] private def feFromMontP (a : @& Fe256) : @* Fe256 :=
  let one : @* Fe256 := ⟨1, 0, 0, 0⟩
  feMulP a one

@[inline] private def feToMontN (a : @& Fe256) : @* Fe256 :=
  let r2 := mkFeR2N (); feMulN a r2
@[inline] private def feFromMontN (a : @& Fe256) : @* Fe256 :=
  let one : @* Fe256 := ⟨1, 0, 0, 0⟩
  feMulN a one

private def feCselectBit (bitSrc : @& Fe256) (bitIdx : UInt64) (a b : @& Fe256) : @* Fe256 :=
  ⟨feCselectBitWordKernel bitSrc bitIdx a b 0, feCselectBitWordKernel bitSrc bitIdx a b 1,
   feCselectBitWordKernel bitSrc bitIdx a b 2, feCselectBitWordKernel bitSrc bitIdx a b 3⟩

private def feFromBytesBe (ba : @& ByteArray) (off : Nat := 0) : @* Fe256 :=
  let rd64Be := fun (p : Nat) =>
    ((ba.get! p).toUInt64 <<< 56) ||| ((ba.get! (p + 1)).toUInt64 <<< 48) |||
    ((ba.get! (p + 2)).toUInt64 <<< 40) ||| ((ba.get! (p + 3)).toUInt64 <<< 32) |||
    ((ba.get! (p + 4)).toUInt64 <<< 24) ||| ((ba.get! (p + 5)).toUInt64 <<< 16) |||
    ((ba.get! (p + 6)).toUInt64 <<< 8)  ||| (ba.get! (p + 7)).toUInt64
  ⟨rd64Be (off + 24), rd64Be (off + 16), rd64Be (off + 8), rd64Be off⟩

private def feToBytesBe (a : @& Fe256) : ByteArray := Id.run do
  let w3 := feReadWordPublicKernel a 3
  let w2 := feReadWordPublicKernel a 2
  let w1 := feReadWordPublicKernel a 1
  let w0 := feReadWordPublicKernel a 0
  let mut out := ByteArray.emptyWithCapacity 32
  for w in [w3, w2, w1, w0] do
    for i in [:8] do
      out := out.push ((w >>> ((7 - i) * 8).toUInt64).toUInt8)
  return out

private def fePowModLoop (base acc : @& Fe256) (exp : @& Vault.Words4) (m mu256 : @& Fe256) (bit : Nat) : @* Fe256 :=
  let acc' := feMontMulWithMu256 acc acc m mu256
  let acc'' :=
    let limb := match bit / 64 with | 0 => exp.w0 | 1 => exp.w1 | 2 => exp.w2 | _ => exp.w3
    if ((limb >>> (bit % 64).toUInt64) &&& 1) != 0 then
      feMontMulWithMu256 acc' base m mu256
    else
      acc'
  match bit with
  | 0 => acc''
  | b + 1 => fePowModLoop base acc'' exp m mu256 b

/-- Constant-time modular inversion `x^(-1) mod p` (Montgomery domain) via Fermat `x^(p-2)`. -/
private def feInvMontP (x : @& Fe256) : @* Fe256 :=
  let expPMinus2 : Vault.Words4 := ⟨pLimb0 - 2, pLimb1, pLimb2, pLimb3⟩
  let one := mkFeOneP ()
  let m := mkFeP ()
  let mu := mkMu256P ()
  fePowModLoop x one expPMinus2 m mu 255

/-- Constant-time modular inversion `x^(-1) mod n` (Montgomery domain) via Fermat `x^(n-2)`. -/
private def feInvMontN (x : @& Fe256) : @* Fe256 :=
  let expNMinus2 : Vault.Words4 := ⟨nLimb0 - 2, nLimb1, nLimb2, nLimb3⟩
  let one := mkFeOneN ()
  let m := mkFeN ()
  let mu := mkMu256N ()
  fePowModLoop x one expNMinus2 m mu 255

/-! ### Complete Projective P-256 Point Arithmetic (Renes–Costello–Batina 2015, Alg. 4) -/

@[secret]
structure ProjPoint where
  x : Fe256
  y : Fe256
  z : Fe256

private def cloneFe (a : @& Fe256) : @* Fe256 :=
  ⟨feReadWordPublicKernel a 0, feReadWordPublicKernel a 1,
   feReadWordPublicKernel a 2, feReadWordPublicKernel a 3⟩

private def mkProjInf (_ : Unit := ()) : @* ProjPoint :=
  let z0 : @* Fe256 := ⟨0, 0, 0, 0⟩
  let z1 := cloneFe z0
  ⟨z0, mkFeOneP (), z1⟩

private def mkProjG (_ : Unit := ()) : @* ProjPoint :=
  ⟨mkFeGxP (), mkFeGyP (), mkFeOneP ()⟩

private def cloneProj (p : @& ProjPoint) : @* ProjPoint :=
  ⟨cloneFe p.x, cloneFe p.y, cloneFe p.z⟩

/-- Complete projective point addition on NIST P-256 (`a = -3`, Renes–Costello–Batina 2015 Alg. 4).
    Handles `P = O`, `Q = O`, `P = Q`, `P = -Q` identically with zero branches. -/
private def pointAdd (p1 p2 : @& ProjPoint) : @* ProjPoint :=
  let bp := mkFeBP ()
  let t0 := feMulP p1.x p2.x
  let t1 := feMulP p1.y p2.y
  let t2 := feMulP p1.z p2.z
  let t3 := feAddP p1.x p1.y
  let t4 := feAddP p2.x p2.y
  let t3 := feMulP t3 t4
  let t4 := feAddP t0 t1
  let t3 := feSubP t3 t4
  let t4 := feAddP p1.y p1.z
  let x3 := feAddP p2.y p2.z
  let t4 := feMulP t4 x3
  let x3 := feAddP t1 t2
  let t4 := feSubP t4 x3
  let x3 := feAddP p1.x p1.z
  let y3 := feAddP p2.x p2.z
  let x3 := feMulP x3 y3
  let y3 := feAddP t0 t2
  let y3 := feSubP x3 y3
  let z3 := feMulP bp t2
  let x3 := feSubP y3 z3
  let z3 := feAddP x3 x3
  let x3 := feAddP x3 z3
  let z3 := feSubP t1 x3
  let x3 := feAddP t1 x3
  let y3 := feMulP bp y3
  let t1 := feAddP t2 t2
  let t2 := feAddP t1 t2
  let y3 := feSubP y3 t2
  let y3 := feSubP y3 t0
  let t1 := feAddP y3 y3
  let y3 := feAddP t1 y3
  let t1 := feAddP t0 t0
  let t0 := feAddP t1 t0
  let t0 := feSubP t0 t2
  let t1 := feMulP t4 y3
  let t2 := feMulP t0 y3
  let y3 := feMulP x3 z3
  let y3 := feAddP y3 t2
  let x3 := feMulP t3 x3
  let x3 := feSubP x3 t1
  let z3 := feMulP t4 z3
  let t1 := feMulP t3 t0
  let z3 := feAddP z3 t1
  ⟨x3, y3, z3⟩

private def pointCselectBit (k : @& Fe256) (bitIdx : UInt64) (a b : @& ProjPoint) : @* ProjPoint :=
  ⟨feCselectBit k bitIdx a.x b.x,
   feCselectBit k bitIdx a.y b.y,
   feCselectBit k bitIdx a.z b.z⟩

private def pointMulLoop (k : @& Fe256) (r0 r1 : @& ProjPoint) (bit : Nat) : @* ProjPoint :=
  let sum := pointAdd r0 r1
  let d0  := pointAdd r0 r0
  let d1  := pointAdd r1 r1
  let r0' := pointCselectBit k bit.toUInt64 sum d0
  let r1' := pointCselectBit k bit.toUInt64 d1 sum
  match bit with
  | 0 => r0'
  | b + 1 => pointMulLoop k r0' r1' b

/-- Constant-time 256-bit scalar multiplication `k * P` via complete-addition Montgomery ladder. -/
private def pointMul (k : @& Fe256) (base : @& ProjPoint) : @* ProjPoint :=
  let inf := mkProjInf ()
  let r1 := cloneProj base
  pointMulLoop k inf r1 255

/-- Validates uncompressed SEC1 `pub65` (`0x04 || x || y`), verifies `0 <= x, y < p`,
    `y^2 ≡ x^3 - 3x + b (mod p)`, and converts to Montgomery projective point. -/
private def parsePub65ToProj (pub65 : @& ByteArray) : Option (@* ProjPoint) :=
  if pub65.size != 65 || pub65.get! 0 != 0x04 then none
  else
    let x := feFromBytesBe pub65 1
    let y := feFromBytesBe pub65 33
    let fp := mkFeP ()
    if feLtKernel x fp != 1 || feLtKernel y fp != 1 then none
    else
      let xm := feToMontP x
      let ym := feToMontP y
      let lhs := feSqrP ym
      let x2 := feSqrP xm
      let x3 := feMulP x2 xm
      let threeX := feAddP (feAddP xm xm) xm
      let rhs := feAddP (feSubP x3 threeX) (mkFeBP ())
      if feEqKernel lhs rhs != 1 then none
      else some ⟨xm, ym, mkFeOneP ()⟩

/-- Converts non-infinity projective point to `(pub65, x32)`. -/
private def projToSec1AndX (pt : @& ProjPoint) : Option (ByteArray × ByteArray) :=
  if feIsZeroKernel pt.z == 1 then none
  else Id.run do
    let zi := feInvMontP pt.z
    let xm := feMulP pt.x zi
    let ym := feMulP pt.y zi
    let x := feFromMontP xm
    let y := feFromMontP ym
    let xBytes := feToBytesBe x
    let yBytes := feToBytesBe y
    let mut pub := ByteArray.emptyWithCapacity 65
    pub := pub.push 0x04
    for i in [:32] do pub := pub.push (xBytes.get! i)
    for i in [:32] do pub := pub.push (yBytes.get! i)
    return some (pub, xBytes)

/-- Validates scalar `d` (`1 <= d < n`). -/
private def isValidScalar (d : @& Fe256) : Bool :=
  let fn := mkFeN ()
  feIsZeroKernel d == 0 && feLtKernel d fn == 1

/-- Pure P-256 public key derivation `d * G -> pub65`. -/
def p256PublicKey (priv32 : @& ByteArray) : Option ByteArray :=
  if priv32.size != 32 then none
  else
    let d := feFromBytesBe priv32 0
    if !isValidScalar d then none
    else
      let g := mkProjG ()
      let pt := pointMul d g
      match projToSec1AndX pt with
      | some (pub65, _) => some pub65
      | none => none

/-- Pure P-256 ECDH (`d * peerPub65 -> dh32`). -/
def p256Agree (priv32 peerPub65 : @& ByteArray) : Option ByteArray :=
  if priv32.size != 32 then none
  else
    let d := feFromBytesBe priv32 0
    if !isValidScalar d then none
    else
      match parsePub65ToProj peerPub65 with
      | none => none
      | some peerPt =>
        let sharedPt := pointMul d peerPt
        match projToSec1AndX sharedPt with
        | some (_, dh32) => some dh32
        | none => none

private def concatBytes (xs : List ByteArray) : ByteArray := Id.run do
  let mut tot := 0
  for x in xs do tot := tot + x.size
  let mut out := ByteArray.emptyWithCapacity tot
  for x in xs do
    for i in [:x.size] do out := out.push (x.get! i)
  return out

private def reduceDigestModNBytes (digest32 : @& ByteArray) : ByteArray :=
  let fn := mkFeN ()
  let hRaw := feFromBytesBe digest32 0
  let hRed := if feLtKernel hRaw fn == 1 then hRaw else feSubMod hRaw fn fn
  feToBytesBe hRed

private def rfc6979LoopBytes (kAcc vAcc : ByteArray) : Nat → ByteArray
  | 0 => mkFillBytes 32 0x01
  | f + 1 =>
    let vNext := hmacSha256 kAcc vAcc
    let cand := feFromBytesBe vNext 0
    if isValidScalar cand then vNext
    else
      let zero1 := (ByteArray.emptyWithCapacity 1).push 0x00
      let kNext := hmacSha256 kAcc (concatBytes [vNext, zero1])
      let vNext2 := hmacSha256 kNext vNext
      rfc6979LoopBytes kNext vNext2 f

/-- RFC 6979 Section 2.3.2 `bits2octets` reduction (`mod n`) + Section 3.2 deterministic nonce `k`,
    with optional RFC 6979 Section 3.6 additional entropy `extra32`. -/
private def rfc6979NonceBytes (priv32 digest32 extra32 : @& ByteArray) : ByteArray :=
  let hBytes := reduceDigestModNBytes digest32
  let v0 := mkFillBytes 32 0x01
  let k0 := mkFillBytes 32 0x00
  let zero1 := (ByteArray.emptyWithCapacity 1).push 0x00
  let one1  := (ByteArray.emptyWithCapacity 1).push 0x01
  let k1 := hmacSha256 k0 (concatBytes [v0, zero1, priv32, hBytes, extra32])
  let v1 := hmacSha256 k1 v0
  let k2 := hmacSha256 k1 (concatBytes [v1, one1, priv32, hBytes, extra32])
  let v2 := hmacSha256 k2 v1
  rfc6979LoopBytes k2 v2 1000

/-- Pure P-256 ECDSA signature over `digest32` returning raw 64-byte `r || s`. -/
def p256SignDigest (priv32 digest32 : @& ByteArray) (extra32 : @& ByteArray := ByteArray.emptyWithCapacity 0) :
    Option ByteArray :=
  if priv32.size != 32 || digest32.size != 32 then none
  else
    let d := feFromBytesBe priv32 0
    if !isValidScalar d then none
    else
      let fn := mkFeN ()
      let k := feFromBytesBe (rfc6979NonceBytes priv32 digest32 extra32) 0
      let g := mkProjG ()
      let rPt := pointMul k g
      match projToSec1AndX rPt with
      | none => none
      | some (_, rxBytes) =>
        let rx := feFromBytesBe rxBytes 0
        let r := if feLtKernel rx fn == 1 then rx else feSubMod rx fn fn
        if feIsZeroKernel r == 1 then none
        else
          let hRaw := feFromBytesBe digest32 0
          let z := if feLtKernel hRaw fn == 1 then hRaw else feSubMod hRaw fn fn
          let km := feToMontN k
          let kInvM := feInvMontN km
          let rm := feToMontN r
          let dm := feToMontN d
          let zm := feToMontN z
          let rdm := feMulN rm dm
          let numM := feAddN zm rdm
          let sm := feMulN kInvM numM
          let s := feFromMontN sm
          if feIsZeroKernel s == 1 then none
          else Id.run do
            let rBytes := feToBytesBe r
            let sBytes := feToBytesBe s
            let mut sig := ByteArray.emptyWithCapacity 64
            for i in [:32] do sig := sig.push (rBytes.get! i)
            for i in [:32] do sig := sig.push (sBytes.get! i)
            return some sig

/-- Pure P-256 ECDSA signature verification over `digest32`, `sig64` (`r || s`), and `pub65`. -/
def p256VerifyDigest (pub65 digest32 sig64 : @& ByteArray) : Bool :=
  if sig64.size != 64 || digest32.size != 32 then false
  else
    match parsePub65ToProj pub65 with
    | none => false
    | some qPt =>
      let r := feFromBytesBe sig64 0
      let s := feFromBytesBe sig64 32
      if !isValidScalar r || !isValidScalar s then false
      else
        let fn := mkFeN ()
        let hRaw := feFromBytesBe digest32 0
        let z := if feLtKernel hRaw fn == 1 then hRaw else feSubMod hRaw fn fn
        let sm := feToMontN s
        let w := feInvMontN sm
        let zm := feToMontN z
        let rm := feToMontN r
        let u1 := feFromMontN (feMulN zm w)
        let u2 := feFromMontN (feMulN rm w)
        let g := mkProjG ()
        let p1 := pointMul u1 g
        let p2 := pointMul u2 qPt
        let sumPt := pointAdd p1 p2
        match projToSec1AndX sumPt with
        | none => false
        | some (_, rxBytes) =>
          let rx := feFromBytesBe rxBytes 0
          let v := if feLtKernel rx fn == 1 then rx else feSubMod rx fn fn
          feEqKernel v r == 1

private partial def genScalarLoop (attempt : Nat) (curSeed : ByteArray) : ByteArray :=
  let cand := Id.run do
    let inp := curSeed.push attempt.toUInt8
    let dig := Vault.b3HashPublicBytes inp inp.size
    let mut c := ByteArray.emptyWithCapacity 32
    for w in [dig.w0, dig.w1, dig.w2, dig.w3] do
      for i in [:8] do
        c := c.push ((w >>> (i * 8).toUInt64).toUInt8)
    return c
  let fe := feFromBytesBe cand 0
  if isValidScalar fe then cand
  else genScalarLoop (attempt + 1) cand

/-- BLAKE3-DRBG scalar generation `d ∈ [1, n-1]` seeded with `SecElem.seedBlake3Drbg` (hardware ST54L TRNG when available). -/
private def generateP256Scalar (cfg : BackendConfig) (appId keyId : String) : BaseIO ByteArray := do
  let ctr ← cfg.drbgCtrRef.get
  cfg.drbgCtrRef.set (ctr + 1)
  let salt := ctr ^^^ Hal.fnv1a64Bytes (appId ++ ":" ++ keyId).toUTF8
  let (_, seed32) ← SecElem.seedBlake3Drbg cfg.isQemuVirt salt
  return genScalarLoop 0 seed32

/-! ## 4. Tier 2: Trusty KeyMint (`com.android.trusty.keymaster`) Client -/

def keymintPortName : String := "com.android.trusty.keymaster"

private abbrev kmRespBit : UInt32 := 1
private abbrev kmStopBit : UInt32 := 2
private abbrev kmShift   : UInt32 := 2

private abbrev kmCmdGenerateKey     : UInt32 := (0  <<< kmShift)
private abbrev kmCmdBeginOp         : UInt32 := (1  <<< kmShift)
private abbrev kmCmdUpdateOp        : UInt32 := (2  <<< kmShift)
private abbrev kmCmdFinishOp        : UInt32 := (3  <<< kmShift)
private abbrev kmCmdAbortOp         : UInt32 := (4  <<< kmShift)
private abbrev kmCmdExportKey       : UInt32 := (6  <<< kmShift)
private abbrev kmCmdGetVersion      : UInt32 := (7  <<< kmShift)
private abbrev kmCmdAddRngEntropy   : UInt32 := (8  <<< kmShift)
private abbrev kmCmdDeleteKey       : UInt32 := (10 <<< kmShift)
private abbrev kmCmdGetVersion2     : UInt32 := (28 <<< kmShift)

-- Keymaster Authorization Tags (AOSP keymaster_defs.h)
private abbrev kmTagPurpose         : UInt32 := 0x20000001
private abbrev kmTagAlgorithm       : UInt32 := 0x10000002
private abbrev kmTagKeySize         : UInt32 := 0x30000003
private abbrev kmTagDigest          : UInt32 := 0x20000005
private abbrev kmTagEcCurve         : UInt32 := 0x1000000A
private abbrev kmTagNoAuthRequired  : UInt32 := 0x700001F7
private abbrev kmTagUserAuthType    : UInt32 := 0x100001F8
private abbrev kmTagAppId           : UInt32 := 0x90000259

private abbrev kmPurposeSign        : UInt32 := 2
private abbrev kmPurposeAgreeKey    : UInt32 := 6
private abbrev kmAlgEc              : UInt32 := 3
private abbrev kmCurveP256          : UInt32 := 1
private abbrev kmDigestNone         : UInt32 := 0
private abbrev kmDigestSha256       : UInt32 := 4
private abbrev kmKeyFormatX509      : UInt32 := 0
private abbrev kmUserAuthAny        : UInt32 := 3

private def pushU32Le (b : ByteArray) (v : UInt32) : ByteArray :=
  (((b.push v.toUInt8).push (v >>> 8).toUInt8).push (v >>> 16).toUInt8).push (v >>> 24).toUInt8

private def pushU64Le (b : ByteArray) (v : UInt64) : ByteArray :=
  pushU32Le (pushU32Le b v.toUInt32) (v >>> 32).toUInt32

private def pushBlobU32 (b : ByteArray) (blob : @& ByteArray) : ByteArray := Id.run do
  let mut out := pushU32Le b blob.size.toUInt32
  for i in [:blob.size] do out := out.push (blob.get! i)
  return out

private def takeBlobU32 (b : @& ByteArray) (off : Nat) : Option (ByteArray × Nat) :=
  if off + 4 > b.size then none
  else
    let n := (SiloPlatform.read32Le b off).toNat
    if off + 4 + n > b.size then none
    else
      let out := Id.run do
        let mut a := ByteArray.emptyWithCapacity n
        for i in [:n] do a := a.push (b.get! (off + 4 + i))
        return a
      some (out, off + 4 + n)

/-- Serializes a Keymaster `AuthorizationSet` (AOSP `authorization_set.cpp` format). -/
private def serializeAuthSet (u32Params : List (UInt32 × UInt32)) (bytesParams : List (UInt32 × ByteArray)) :
    ByteArray := Id.run do
  let mut indirect := ByteArray.emptyWithCapacity 64
  let mut elems := ByteArray.emptyWithCapacity 128
  let mut cnt : Nat := 0
  for (tag, v) in u32Params do
    if (tag &&& 0xF0000000) == 0x70000000 then
      -- KM_BOOL (7 << 28): AOSP authorization_set.cpp serializes 4B tag + 1B uint8 boolean!
      elems := (pushU32Le elems tag).push (if v != 0 then 1 else 0)
    else
      elems := pushU32Le (pushU32Le elems tag) v
    cnt := cnt + 1
  for (tag, ba) in bytesParams do
    let off := indirect.size.toUInt32
    for i in [:ba.size] do indirect := indirect.push (ba.get! i)
    elems := pushU32Le (pushU32Le (pushU32Le elems tag) ba.size.toUInt32) off
    cnt := cnt + 1
  let mut out := pushBlobU32 (ByteArray.emptyWithCapacity 256) indirect
  out := pushU32Le out cnt.toUInt32
  out := pushU32Le out elems.size.toUInt32
  for i in [:elems.size] do out := out.push (elems.get! i)
  return out

private def appendBytesRaw (dst : ByteArray) (src : @& ByteArray) : ByteArray := Id.run do
  let mut out := dst
  for i in [:src.size] do out := out.push (src.get! i)
  return out

private def buildKmMsg (cmd : UInt32) (payload : @& ByteArray) : ByteArray := Id.run do
  let mut out := pushU32Le (ByteArray.emptyWithCapacity (4 + payload.size)) (cmd ||| kmStopBit)
  for i in [:payload.size] do out := out.push (payload.get! i)
  return out

/-- Last Trusty KeyMint diagnostic `(stage, raw_keymaster_error_t)` for `'T'` probe reporting. -/
initialize lastKmDiagRef : IO.Ref (String × UInt32) ← IO.mkRef ("none", 0)

def getLastKmDiag : BaseIO (String × UInt32) :=
  lastKmDiagRef.get

def fmtKmErrSigned (errU32 : UInt32) : String :=
  if errU32 >= 0x80000000 then
    "-" ++ Nat.repr ((0 - errU32).toNat)
  else
    Nat.repr errU32.toNat

private def parseKmRspResult (expectedCmd : UInt32) (rsp : @& ByteArray) : Except UInt32 ByteArray :=
  if rsp.size < 8 then .error 0xFFFFFFFC -- short response
  else
    let hdr := SiloPlatform.read32Le rsp 0
    let err := SiloPlatform.read32Le rsp 4
    if (hdr &&& (kmRespBit ||| (0xFFFFFFFF <<< kmShift))) != (expectedCmd ||| kmRespBit) then
      .error 0xFFFFFFFB -- cmd mismatch
    else if err != 0 then
      .error err
    else
      let out := Id.run do
        let mut a := ByteArray.emptyWithCapacity (rsp.size - 8)
        for i in [8:rsp.size] do a := a.push (rsp.get! i)
        return a
      .ok out

private def parseKmRsp (expectedCmd : UInt32) (rsp : @& ByteArray) : Option ByteArray :=
  match parseKmRspResult expectedCmd rsp with
  | .ok body => some body
  | .error _ => none

/-- 26-byte X.509 SubjectPublicKeyInfo (SPKI) DER prefix for uncompressed NIST P-256 (`91` bytes total). -/
private def p256SpkiDerPrefix : ByteArray := ByteArray.mk #[
  0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
  0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00
]

/-- Encodes uncompressed 65-byte SEC1 P-256 point (`0x04 || x32 || y32`) as a 91-byte X.509 SPKI DER
    matching KeyMint 3.0 `KM_PURPOSE_AGREE_KEY` peer public key input requirements. -/
def encodeP256SpkiDer (pub65 : @& ByteArray) : Option ByteArray :=
  if pub65.size != 65 || pub65.get! 0 != 0x04 then none
  else
    let out := appendBytesRaw (appendBytesRaw (ByteArray.emptyWithCapacity 91) p256SpkiDerPrefix) pub65
    if out.size == 91 then some out else none

private def matchBytesAt (haystack needle : @& ByteArray) (off : Nat) : Bool :=
  if off + needle.size > haystack.size then false
  else Id.run do
    for i in [:needle.size] do
      if haystack.get! (off + i) != needle.get! i then return false
    return true

/-- Extracts uncompressed 65-byte SEC1 P-256 point (`0x04 || x || y`) from X.509 SPKI DER, raw 65B,
    or a full X.509 certificate containing embedded P-256 SubjectPublicKeyInfo. -/
private def extractP256Pub65FromSpki (der : @& ByteArray) : Option ByteArray :=
  if der.size == 65 && der.get! 0 == 0x04 then some der
  else if der.size == 91 && matchBytesAt der p256SpkiDerPrefix 0 && der.get! 26 == 0x04 then
    let out := Id.run do
      let mut a := ByteArray.emptyWithCapacity 65
      for i in [:65] do a := a.push (der.get! (26 + i))
      return a
    some out
  else if der.size >= 68 then
    -- Standard P-256 SubjectPublicKeyInfo ends with BIT STRING `03 42 00 04 <64 bytes>` (91 bytes total)
    let tailOff := der.size - 65
    if der.get! (tailOff - 3) == 0x03 && der.get! (tailOff - 2) == 0x42 &&
       der.get! (tailOff - 1) == 0x00 && der.get! tailOff == 0x04 then
      let out := Id.run do
        let mut a := ByteArray.emptyWithCapacity 65
        for i in [:65] do a := a.push (der.get! (tailOff + i))
        return a
      some out
    else Id.run do
      let limit := if der.size >= 91 then der.size - 91 + 1 else 0
      for off in [:limit] do
        if matchBytesAt der p256SpkiDerPrefix off && der.get! (off + 26) == 0x04 then
          let mut a := ByteArray.emptyWithCapacity 65
          for i in [:65] do a := a.push (der.get! (off + 26 + i))
          if (parsePub65ToProj a).isSome then
            return some a
      return none
  else none

/-- Converts ASN.1 DER ECDSA `(r, s)` sequence to raw 64-byte `r || s`, or passes through raw 64B. -/
private def derSigToRaw64 (sig : @& ByteArray) : Option ByteArray := Id.run do
  if sig.size == 64 then return some sig
  if sig.size < 8 || sig.get! 0 != 0x30 then return none
  let mut pos : Nat := 2
  if (sig.get! 1 &&& 0x80) != 0 then
    pos := 2 + (sig.get! 1 &&& 0x7F).toNat
  if pos + 2 > sig.size || sig.get! pos != 0x02 then return none
  let rLen := (sig.get! (pos + 1)).toNat
  let rOff := pos + 2
  if rOff + rLen + 2 > sig.size then return none
  let sPos := rOff + rLen
  if sig.get! sPos != 0x02 then return none
  let sLen := (sig.get! (sPos + 1)).toNat
  let sOff := sPos + 2
  if sOff + sLen > sig.size then return none
  let mut out := ByteArray.emptyWithCapacity 64
  let copyInt32 := fun (dst : ByteArray) (srcOff srcLen : Nat) => Id.run do
    let mut a := dst
    let mut off := srcOff
    let mut len := srcLen
    while len > 32 && sig.get! off == 0 do
      off := off + 1
      len := len - 1
    if len > 32 then return (false, a)
    for _ in [:32 - len] do a := a.push 0
    for i in [:len] do a := a.push (sig.get! (off + i))
    return (true, a)
  let (okR, out1) := copyInt32 out rOff rLen
  if !okR then return none
  let (okS, out2) := copyInt32 out1 sOff sLen
  if !okS then return none
  return some out2

/-- Probes Trusty KeyMint (`com.android.trusty.keymaster`) version handshake.
    Returns `none` on QEMU or if TIPC port is unavailable. -/
def kmHandshake (cfg : BackendConfig) : BaseIO (Option (UInt32 × UInt32 × UInt32)) := do
  if cfg.isQemuVirt || !cfg.useTrusty then return none
  let req := buildKmMsg kmCmdGetVersion2 (pushU32Le (ByteArray.emptyWithCapacity 4) 4)
  let (metaR, rsps) ← TrustyTipc.trustyCallPortSeq cfg.isQemuVirt keymintPortName
    cfg.trustyShmPa cfg.trustyShmSz [req] 256
  match rsps with
  | [rsp0] =>
    if (metaR >>> 63) == 1 then
      match parseKmRsp kmCmdGetVersion2 rsp0 with
      | some body =>
        if body.size >= 12 then
          return some (SiloPlatform.read32Le body 0, SiloPlatform.read32Le body 4, SiloPlatform.read32Le body 8)
      | none => pure ()
    pure ()
  | _ => pure ()
  let req1 := buildKmMsg kmCmdGetVersion (ByteArray.emptyWithCapacity 0)
  let (meta1, rsps1) ← TrustyTipc.trustyCallPortSeq cfg.isQemuVirt keymintPortName
    cfg.trustyShmPa cfg.trustyShmSz [req1] 256
  if (meta1 >>> 63) == 0 then return none
  match rsps1 with
  | [rsp1] =>
    match parseKmRsp kmCmdGetVersion rsp1 with
    | none => return none
    | some body =>
      if body.size < 3 then return none
      return some ((body.get! 0).toUInt32, (body.get! 1).toUInt32, (body.get! 2).toUInt32)
  | _ => return none

/-! ### 4b. KeyMint 3.0 CBOR Port (`com.android.trusty.keymint`, `kmr_wire`) Client -/

def keymintCborPortName : String := "com.android.trusty.keymint"

abbrev kmOpGetHwInfo     : UInt32 := 0x11
abbrev kmOpAddRngEntropy : UInt32 := 0x12
abbrev kmOpGenerateKey   : UInt32 := 0x13
abbrev kmOpDeleteKey     : UInt32 := 0x17
abbrev kmOpBegin         : UInt32 := 0x1A
abbrev kmOpFinish        : UInt32 := 0x33
abbrev kmOpAbort         : UInt32 := 0x34
abbrev kmOpSetHalInfo    : UInt32 := 0x81
abbrev kmOpSetHalVersion : UInt32 := 0x84

abbrev kmTagCreationDatetime : UInt32 := 0x600002BD
abbrev kmTagCertNotBefore    : UInt32 := 0x600003F0
abbrev kmTagCertNotAfter     : UInt32 := 0x600003F1

abbrev kmErrOk                     : UInt32 := 0
abbrev kmErrKeymasterNotConfigured : UInt32 := 0xFFFFFFC0

abbrev kmDefaultOsVersion        : UInt32 := 150000
abbrev kmDefaultOsPatchlevel     : UInt32 := 202501
abbrev kmDefaultVendorPatchlevel : UInt32 := 20250105
abbrev kmDefaultCreationMs       : UInt64 := 1735689600000
abbrev kmDefaultCertNotBefore    : UInt64 := 0
abbrev kmDefaultCertNotAfter     : UInt64 := 4102444800000

private inductive KmCborParam where
  | u32   (tag : UInt32) (v : UInt32)
  | u64   (tag : UInt32) (v : UInt64)
  | bool  (tag : UInt32) (v : Bool := true)
  | bytes (tag : UInt32) (v : ByteArray)

/-- Minimal RFC 8949 CBOR AST for `kmr_wire` KeyMint 3.0 IPC messages (uses `List` for bare-metal EL2 runtime). -/
inductive CborVal where
  | uint  (v : UInt64)
  | neg   (n : UInt64) -- represents (-1 - n)
  | bytes (b : ByteArray)
  | text  (utf : ByteArray)
  | arr   (xs : List CborVal)
  | map   (kvs : List (CborVal × CborVal))
  | tag   (t : UInt64) (v : CborVal)
  | bool  (b : Bool)
  | null
  deriving BEq, Inhabited

def CborVal.i32 (w : UInt32) : CborVal :=
  if (w &&& 0x80000000) == 0 then .uint w.toUInt64
  else .neg (~~~w).toUInt64

def CborVal.asU64 : CborVal → Option UInt64
  | .uint v => some v
  | _ => none

def CborVal.asI32 : CborVal → Option UInt32
  | .uint v => if v <= 0x7FFFFFFF then some v.toUInt32 else none
  | .neg n  => if n <= 0x7FFFFFFF then some (~~~n.toUInt32) else none
  | _ => none

def CborVal.asBytes : CborVal → Option ByteArray
  | .bytes b => some b
  | _ => none

def CborVal.asTextBytes : CborVal → Option ByteArray
  | .text utf => some utf
  | _ => none

def CborVal.asBool : CborVal → Option Bool
  | .bool b => some b
  | _ => none

def CborVal.asArr : CborVal → Option (List CborVal)
  | .arr xs => some xs
  | _ => none

def CborVal.opt : Option CborVal → CborVal
  | none   => .arr []
  | some v => .arr [v]

def asciiBytesToString (b : @& ByteArray) : String := Id.run do
  let mut chars : List Char := []
  for i in [:b.size] do
    let c := b.get! i
    if c >= 0x20 && c <= 0x7E then
      chars := Char.ofNat c.toNat :: chars
  return String.ofList chars.reverse

private def copySlice (b : @& ByteArray) (start stop : Nat) : ByteArray := Id.run do
  let mut out := ByteArray.emptyWithCapacity (stop - start)
  for i in [start:stop] do
    out := out.push (b.get! i)
  return out

private def cborPushHead (out : ByteArray) (major : UInt8) (val : UInt64) : ByteArray :=
  let m := major <<< 5
  if val <= 23 then
    out.push (m ||| val.toUInt8)
  else if val <= 0xFF then
    (out.push (m ||| 24)).push val.toUInt8
  else if val <= 0xFFFF then
    ((out.push (m ||| 25)).push (val >>> 8).toUInt8).push val.toUInt8
  else if val <= 0xFFFFFFFF then
    let b := out.push (m ||| 26)
    let b := b.push (val >>> 24).toUInt8
    let b := b.push (val >>> 16).toUInt8
    let b := b.push (val >>> 8).toUInt8
    b.push val.toUInt8
  else
    let b := out.push (m ||| 27)
    let b := b.push (val >>> 56).toUInt8
    let b := b.push (val >>> 48).toUInt8
    let b := b.push (val >>> 40).toUInt8
    let b := b.push (val >>> 32).toUInt8
    let b := b.push (val >>> 24).toUInt8
    let b := b.push (val >>> 16).toUInt8
    let b := b.push (val >>> 8).toUInt8
    b.push val.toUInt8

partial def cborEncodeInto (out : ByteArray) : @& CborVal → ByteArray
  | .uint v => cborPushHead out 0 v
  | .neg n  => cborPushHead out 1 n
  | .bytes b =>
    let h := cborPushHead out 2 b.size.toUInt64
    appendBytesRaw h b
  | .text utf =>
    let h := cborPushHead out 3 utf.size.toUInt64
    appendBytesRaw h utf
  | .arr xs => Id.run do
    let mut b := cborPushHead out 4 xs.length.toUInt64
    for x in xs do
      b := cborEncodeInto b x
    return b
  | .map kvs => Id.run do
    let mut b := cborPushHead out 5 kvs.length.toUInt64
    for (k, v) in kvs do
      b := cborEncodeInto b k
      b := cborEncodeInto b v
    return b
  | .tag t v =>
    cborEncodeInto (cborPushHead out 6 t) v
  | .bool true  => out.push 0xF5
  | .bool false => out.push 0xF4
  | .null       => out.push 0xF6

def cborEncode (v : @& CborVal) : ByteArray :=
  cborEncodeInto (ByteArray.emptyWithCapacity 64) v

private def cborReadArg (b : @& ByteArray) (off : Nat) (ai : UInt8) : Option (UInt64 × Nat) :=
  if ai < 24 then
    some (ai.toUInt64, off)
  else if ai == 24 then
    if off + 1 <= b.size then some ((b.get! off).toUInt64, off + 1) else none
  else if ai == 25 then
    if off + 2 <= b.size then
      let v := ((b.get! off).toUInt64 <<< 8) ||| (b.get! (off + 1)).toUInt64
      some (v, off + 2)
    else none
  else if ai == 26 then
    if off + 4 <= b.size then
      let v :=
        ((b.get! off).toUInt64 <<< 24) |||
        ((b.get! (off + 1)).toUInt64 <<< 16) |||
        ((b.get! (off + 2)).toUInt64 <<< 8) |||
        (b.get! (off + 3)).toUInt64
      some (v, off + 4)
    else none
  else if ai == 27 then
    if off + 8 <= b.size then
      let v :=
        ((b.get! off).toUInt64 <<< 56) |||
        ((b.get! (off + 1)).toUInt64 <<< 48) |||
        ((b.get! (off + 2)).toUInt64 <<< 40) |||
        ((b.get! (off + 3)).toUInt64 <<< 32) |||
        ((b.get! (off + 4)).toUInt64 <<< 24) |||
        ((b.get! (off + 5)).toUInt64 <<< 16) |||
        ((b.get! (off + 6)).toUInt64 <<< 8) |||
        (b.get! (off + 7)).toUInt64
      some (v, off + 8)
    else none
  else
    none

private def cborDecListLoop (dec : ByteArray → Nat → Option (CborVal × Nat))
    (b : @& ByteArray) (off : Nat) : Nat → Option (List CborVal × Nat)
  | 0 => some ([], off)
  | n + 1 => do
    let (v, off2) ← dec b off
    let (rest, off3) ← cborDecListLoop dec b off2 n
    some (v :: rest, off3)

private def cborDecMapLoop (dec : ByteArray → Nat → Option (CborVal × Nat))
    (b : @& ByteArray) (off : Nat) : Nat → Option (List (CborVal × CborVal) × Nat)
  | 0 => some ([], off)
  | n + 1 => do
    let (k, off2) ← dec b off
    let (v, off3) ← dec b off2
    let (rest, off4) ← cborDecMapLoop dec b off3 n
    some ((k, v) :: rest, off4)

partial def cborDecodeAt (b : @& ByteArray) (off : Nat) : Option (CborVal × Nat) := do
  if off >= b.size then none
  else
    let hdr := b.get! off
    let major := hdr >>> 5
    let ai := hdr &&& 0x1F
    let pos := off + 1
    if major == 7 then
      if ai == 20 then some (.bool false, pos)
      else if ai == 21 then some (.bool true, pos)
      else if ai == 22 || ai == 23 then some (.null, pos)
      else if ai == 24 && pos + 1 <= b.size then some (.null, pos + 1)
      else if ai == 25 && pos + 2 <= b.size then some (.null, pos + 2)
      else if ai == 26 && pos + 4 <= b.size then some (.null, pos + 4)
      else if ai == 27 && pos + 8 <= b.size then some (.null, pos + 8)
      else none
    else
      let (arg, pos2) ← cborReadArg b pos ai
      if major == 0 then some (.uint arg, pos2)
      else if major == 1 then some (.neg arg, pos2)
      else if major == 2 then
        let len := arg.toNat
        if pos2 + len <= b.size then
          some (.bytes (copySlice b pos2 (pos2 + len)), pos2 + len)
        else none
      else if major == 3 then
        let len := arg.toNat
        if pos2 + len <= b.size then
          some (.text (copySlice b pos2 (pos2 + len)), pos2 + len)
        else none
      else if major == 4 then
        let cnt := arg.toNat
        if cnt > 4096 then none
        else do
          let (xs, pos3) ← cborDecListLoop cborDecodeAt b pos2 cnt
          some (.arr xs, pos3)
      else if major == 5 then
        let cnt := arg.toNat
        if cnt > 4096 then none
        else do
          let (kvs, pos3) ← cborDecMapLoop cborDecodeAt b pos2 cnt
          some (.map kvs, pos3)
      else if major == 6 then do
        let (inner, pos3) ← cborDecodeAt b pos2
        some (.tag arg inner, pos3)
      else none

def cborDecode (b : @& ByteArray) : Option CborVal := do
  let (v, endOff) ← cborDecodeAt b 0
  if endOff == b.size then some v else none

private def kmParamToCbor : KmCborParam → CborVal
  | .u32 tag v   => .arr [CborVal.i32 tag, .uint v.toUInt64]
  | .u64 tag v   => .arr [CborVal.i32 tag, .uint v]
  | .bool tag b  => .arr [CborVal.i32 tag, .bool b]
  | .bytes tag v => .arr [CborVal.i32 tag, .bytes v]

private def kmParamsToCborList : List KmCborParam → List CborVal
  | [] => []
  | p :: rest => kmParamToCbor p :: kmParamsToCborList rest

private def kmReqCbor (opCode : UInt32) (fields : List CborVal) : ByteArray :=
  cborEncode (.arr [CborVal.i32 opCode, .arr fields])

def buildKmCborSetHalInfoReq (osVersion : UInt32 := kmDefaultOsVersion)
    (osPatchlevel : UInt32 := kmDefaultOsPatchlevel)
    (vendorPatchlevel : UInt32 := kmDefaultVendorPatchlevel) : ByteArray :=
  kmReqCbor kmOpSetHalInfo [
    .uint osVersion.toUInt64,
    .uint osPatchlevel.toUInt64,
    .uint vendorPatchlevel.toUInt64
  ]

def buildKmCborSetHalVersionReq (aidlVersion : UInt32 := 3) : ByteArray :=
  kmReqCbor kmOpSetHalVersion [.uint aidlVersion.toUInt64]

def buildKmCborGetHwInfoReq : ByteArray :=
  kmReqCbor kmOpGetHwInfo []

def parseKmCborGetHwInfo (rspBody : List CborVal) :
    Option (UInt32 × UInt32 × String × String × Bool) :=
  match rspBody with
  | [hwVal] =>
    match hwVal.asArr with
    | some [verVal, secVal, nameVal, authorVal, tsVal] => do
      let ver ← verVal.asI32
      let sec ← secVal.asI32
      let nameUtf ← nameVal.asTextBytes
      let authUtf ← authorVal.asTextBytes
      let tsReq ← tsVal.asBool
      return (ver, sec, asciiBytesToString nameUtf, asciiBytesToString authUtf, tsReq)
    | _ => none
  | _ => none

def buildKmCborAddRngEntropyReq (entropy : @& ByteArray) : ByteArray :=
  kmReqCbor kmOpAddRngEntropy [.bytes entropy]

def buildKmCborGenerateKeyReq (appId : String) (access : Access) (purpose : UInt32) : ByteArray :=
  let purposeParams : List KmCborParam :=
    if purpose == kmPurposeAgreeKey then
      [.u32 kmTagPurpose kmPurposeAgreeKey]
    else
      [.u32 kmTagPurpose kmPurposeSign,
       .u32 kmTagDigest kmDigestNone,
       .u32 kmTagDigest kmDigestSha256]
  let authParam : KmCborParam :=
    match access with
    | .unlocked     => .bool kmTagNoAuthRequired true
    | .userPresence => .u32 kmTagUserAuthType kmUserAuthAny
  let allParams := purposeParams ++ [
    .u32 kmTagAlgorithm kmAlgEc,
    .u32 kmTagKeySize 256,
    .u32 kmTagEcCurve kmCurveP256,
    authParam,
    .u64 kmTagCreationDatetime kmDefaultCreationMs,
    .u64 kmTagCertNotBefore kmDefaultCertNotBefore,
    .u64 kmTagCertNotAfter kmDefaultCertNotAfter,
    .bytes kmTagAppId appId.toUTF8
  ]
  kmReqCbor kmOpGenerateKey [.arr (kmParamsToCborList allParams), CborVal.opt none]

def buildKmCborDeleteKeyReq (keyBlob : @& ByteArray) : ByteArray :=
  kmReqCbor kmOpDeleteKey [.bytes keyBlob]

def buildKmCborBeginReq (appId : String) (purpose : UInt32) (digest? : Option UInt32)
    (keyBlob : @& ByteArray) : ByteArray :=
  let digestParams : List KmCborParam :=
    match digest? with
    | some d => [.u32 kmTagDigest d]
    | none   => []
  let addParams := kmParamsToCborList (digestParams ++ [.bytes kmTagAppId appId.toUTF8])
  kmReqCbor kmOpBegin [CborVal.i32 purpose, .bytes keyBlob, .arr addParams, CborVal.opt none]

def buildKmCborFinishReq (opHandle : CborVal) (inputData : @& ByteArray) : ByteArray :=
  kmReqCbor kmOpFinish [
    opHandle,
    CborVal.opt (some (CborVal.bytes inputData)),
    CborVal.opt none,
    CborVal.opt none,
    CborVal.opt none,
    CborVal.opt none
  ]

def buildKmCborAbortReq (opHandle : CborVal) : ByteArray :=
  kmReqCbor kmOpAbort [opHandle]

def parseKmCborRsp (expectedOp : UInt32) (raw : @& ByteArray) :
    Except (Option UInt32 × String) (List CborVal) :=
  match cborDecode raw with
  | none => .error (none, "cbor_dec=" ++ Nat.repr raw.size)
  | some root =>
    match root.asArr with
    | none => .error (none, "cbor_not_arr")
    | some [errVal, optVal] =>
      match errVal.asI32 with
      | none => .error (none, "cbor_bad_err")
      | some errCode =>
        if errCode != kmErrOk then
          .error (some errCode, "km=" ++ fmtKmErrSigned errCode)
        else
          match optVal.asArr with
          | none => .error (none, "cbor_rsp_opt")
          | some [enumVal] =>
            match enumVal.asArr with
            | none => .error (none, "cbor_enum_not_arr")
            | some [opVal, bodyVal] =>
              match opVal.asI32 with
              | none => .error (none, "cbor_bad_op")
              | some gotOp =>
                if gotOp != expectedOp then
                  .error (none, "cbor_op=" ++ Console.hex64Str gotOp.toUInt64)
                else
                  match bodyVal.asArr with
                  | none => .error (none, "cbor_body_not_arr")
                  | some bodyList => .ok bodyList
            | some other => .error (none, "cbor_enum_sz=" ++ Nat.repr other.length)
          | some other => .error (none, "cbor_opt_sz=" ++ Nat.repr other.length)
    | some other => .error (none, "cbor_top=" ++ Nat.repr other.length)

private def findCertPub65 : List CborVal → Option ByteArray
  | [] => none
  | cVal :: rest =>
    match cVal.asArr with
    | some [derVal] =>
      match derVal.asBytes with
      | some der =>
        match extractP256Pub65FromSpki der with
        | some pub65 => some pub65
        | none => findCertPub65 rest
      | none => findCertPub65 rest
    | _ => findCertPub65 rest

def extractKmCborGeneratedKey (rspBody : List CborVal) : Option (ByteArray × ByteArray) := do
  match rspBody with
  | [kcrVal] =>
    match ← kcrVal.asArr with
    | [blobVal, _charsVal, certsVal] =>
      let keyBlob ← blobVal.asBytes
      let certs ← certsVal.asArr
      let pub65 ← findCertPub65 certs
      return (keyBlob, pub65)
    | _ => none
  | _ => none

/-- Queries Trusty KeyMint 3.0 CBOR port (`com.android.trusty.keymint`) hardware info (`DeviceGetHardwareInfo = 0x11`).
    Does not touch secure storage (`Port::TamperProof`), so it is safe before Linux `storageproxyd`. -/
def kmGetHardwareInfo (cfg : BackendConfig) :
    BaseIO (Except String (UInt32 × UInt32 × String × String × Bool)) := do
  if cfg.isQemuVirt || !cfg.useTrusty then
    return .error "unsup"
  let req := buildKmCborGetHwInfoReq
  let (metaR, rsps) ← TrustyTipc.trustyCallKeymintCbor cfg.isQemuVirt keymintCborPortName
    cfg.trustyShmPa cfg.trustyShmSz [req]
  if (metaR >>> 63) == 0 then
    return .error ("tipc=" ++ Console.hex64Str metaR)
  match rsps with
  | [rsp0] =>
    match parseKmCborRsp kmOpGetHwInfo rsp0 with
    | .ok body =>
      match parseKmCborGetHwInfo body with
      | some info => return .ok info
      | none => return .error "badHwBody"
    | .error (_, diag) => return .error diag
  | _ => return .error ("cnt=" ++ Nat.repr rsps.length)

/-- Feeds 32 bytes of hardware/DRBG entropy into Trusty KeyMint 3.0 CBOR port (`DeviceAddRngEntropy`). -/
def kmAddRngEntropy (cfg : BackendConfig) (entropy32 : @& ByteArray) : BaseIO Bool := do
  if cfg.isQemuVirt || !cfg.useTrusty || entropy32.size == 0 then return false
  let req := buildKmCborAddRngEntropyReq entropy32
  let (metaR, rsps) ← TrustyTipc.trustyCallKeymintCbor cfg.isQemuVirt keymintCborPortName
    cfg.trustyShmPa cfg.trustyShmSz [req]
  if (metaR >>> 63) == 0 then return false
  match rsps with
  | [rsp0] =>
    match parseKmCborRsp kmOpAddRngEntropy rsp0 with
    | .ok _ => return true
    | .error _ => return false
  | _ => return false

private def kmAbortOpCbor (cfg : BackendConfig) (opHandle : CborVal) : BaseIO Unit := do
  if cfg.isQemuVirt || !cfg.useTrusty || !cfg.trustyStorageProxyReady then return ()
  let _ ← TrustyTipc.trustyCallKeymintCbor cfg.isQemuVirt keymintCborPortName
    cfg.trustyShmPa cfg.trustyShmSz [buildKmCborAbortReq opHandle]

private def kmGenerateAndExportP256 (cfg : BackendConfig) (appId : String) (access : Access)
    (purpose : UInt32) : BaseIO (Option (ByteArray × ByteArray)) := do
  if cfg.isQemuVirt || !cfg.useTrusty then
    lastKmDiagRef.set ("disabled", 0)
    return none
  if !cfg.trustyStorageProxyReady then
    lastKmDiagRef.set ("proxy_req", 0)
    return none
  let genReq := buildKmCborGenerateKeyReq appId access purpose
  let (metaG, rspsG) ← TrustyTipc.trustyCallKeymintCbor cfg.isQemuVirt keymintCborPortName
    cfg.trustyShmPa cfg.trustyShmSz [genReq]
  if (metaG >>> 63) == 0 then
    lastKmDiagRef.set ("gen_tipc", (metaG &&& 0xFFFFFFFF).toUInt32)
    return none
  let [rspG] := rspsG | do
    lastKmDiagRef.set ("gen_nrsp", 0xFFFFFFFA)
    return none
  let genBody? : Option (List CborVal) ←
    match parseKmCborRsp kmOpGenerateKey rspG with
    | .ok body => pure (some body)
    | .error (some errCode, _) =>
      if errCode == kmErrKeymasterNotConfigured then
        let halInfoReq := buildKmCborSetHalInfoReq kmDefaultOsVersion kmDefaultOsPatchlevel kmDefaultVendorPatchlevel
        let halVerReq  := buildKmCborSetHalVersionReq 3
        let (metaC, rspsC) ← TrustyTipc.trustyCallKeymintCbor cfg.isQemuVirt keymintCborPortName
          cfg.trustyShmPa cfg.trustyShmSz [halInfoReq, halVerReq, genReq]
        if (metaC >>> 63) == 0 then
          lastKmDiagRef.set ("cfg_tipc", (metaC &&& 0xFFFFFFFF).toUInt32)
          pure none
        else
          match rspsC with
          | [rspInfo, rspVer, rspG1] =>
            match parseKmCborRsp kmOpSetHalInfo rspInfo, parseKmCborRsp kmOpSetHalVersion rspVer with
            | .ok _, .ok _ =>
              match parseKmCborRsp kmOpGenerateKey rspG1 with
              | .ok body1 => pure (some body1)
              | .error (oc, _) =>
                lastKmDiagRef.set ("gen2", oc.getD 0xFFFFFFFB)
                pure none
            | _, _ =>
              lastKmDiagRef.set ("cfg_err", 0xFFFFFFFB)
              pure none
          | _ =>
            lastKmDiagRef.set ("cfg_cnt", 0xFFFFFFFA)
            pure none
      else
        lastKmDiagRef.set ("gen", errCode)
        pure none
    | .error (none, _) =>
      lastKmDiagRef.set ("gen_cbor", 0xFFFFFFFB)
      pure none
  let some genBody := genBody? | return none
  match extractKmCborGeneratedKey genBody with
  | some (keyBlob, pub65) =>
    let (_, seed32) ← SecElem.seedBlake3Drbg cfg.isQemuVirt (Hal.fnv1a64Bytes appId.toUTF8)
    let _ ← kmAddRngEntropy cfg seed32
    lastKmDiagRef.set ("ok", 0)
    return some (keyBlob, pub65)
  | none =>
    lastKmDiagRef.set ("gen_spki", 0xFFFFFFF9)
    return none

private def kmBeginUpdateFinish (cfg : BackendConfig) (appId : String) (purpose : UInt32)
    (keyBlob inputData : @& ByteArray) : BaseIO (Option ByteArray) := do
  if cfg.isQemuVirt || !cfg.useTrusty || !cfg.trustyStorageProxyReady then return none
  let digest? := if purpose == kmPurposeAgreeKey then none else some kmDigestNone
  let beginReq := buildKmCborBeginReq appId purpose digest? keyBlob
  let (metaB, rspsB) ← TrustyTipc.trustyCallKeymintCbor cfg.isQemuVirt keymintCborPortName
    cfg.trustyShmPa cfg.trustyShmSz [beginReq]
  if (metaB >>> 63) == 0 then
    lastKmDiagRef.set ("beg_tipc", (metaB &&& 0xFFFFFFFF).toUInt32)
    return none
  let [rspB] := rspsB | do
    lastKmDiagRef.set ("beg_nrsp", 0xFFFFFFFA)
    return none
  let beginBody ← match parseKmCborRsp kmOpBegin rspB with
    | .ok b => pure b
    | .error (oc, _) =>
      lastKmDiagRef.set ("begin", oc.getD 0xFFFFFFFB)
      return none
  let [ibrVal] := beginBody | return none
  let some ibr := ibrVal.asArr | return none
  let [_, _, opHandle] := ibr | return none
  let finReq := buildKmCborFinishReq opHandle inputData
  let (metaF, rspsF) ← TrustyTipc.trustyCallKeymintCbor cfg.isQemuVirt keymintCborPortName
    cfg.trustyShmPa cfg.trustyShmSz [finReq]
  if (metaF >>> 63) == 0 then
    lastKmDiagRef.set ("fin_tipc", (metaF &&& 0xFFFFFFFF).toUInt32)
    kmAbortOpCbor cfg opHandle
    return none
  let [rspF] := rspsF | do
    lastKmDiagRef.set ("fin_nrsp", 0xFFFFFFFA)
    kmAbortOpCbor cfg opHandle
    return none
  let finBody ← match parseKmCborRsp kmOpFinish rspF with
    | .ok b => pure b
    | .error (oc, _) =>
      lastKmDiagRef.set ("fin", oc.getD 0xFFFFFFFB)
      kmAbortOpCbor cfg opHandle
      return none
  let [outVal] := finBody | return none
  match outVal.asBytes with
  | some outBlob =>
    lastKmDiagRef.set ("ok", 0)
    return some outBlob
  | none =>
    lastKmDiagRef.set ("fin_blob", 0xFFFFFFF9)
    return none

private def kmDeleteKeyBlob (cfg : BackendConfig) (keyBlob : @& ByteArray) : BaseIO Unit := do
  if cfg.isQemuVirt || !cfg.useTrusty || !cfg.trustyStorageProxyReady then return ()
  let _ ← TrustyTipc.trustyCallKeymintCbor cfg.isQemuVirt keymintCborPortName
    cfg.trustyShmPa cfg.trustyShmSz [buildKmCborDeleteKeyReq keyBlob]

/-! ## 5. Sealed `VaultStore` Key Record Format & Unified 3-Tier API -/

private abbrev keyRecMagic : UInt32 := 0x314B5053 -- "SPK1" LE

private structure SealedKeyRecord where
  backed  : Backed
  access  : Access
  pub65   : ByteArray
  material : ByteArray -- 32B P-256 scalar for el2Vault, or KeyMint keyBlob for keymint

private def pushU16Le (b : ByteArray) (v : UInt16) : ByteArray :=
  (b.push v.toUInt8).push (v >>> 8).toUInt8

private def encodeKeyRecord (r : @& SealedKeyRecord) : ByteArray := Id.run do
  let mut b := pushU32Le (ByteArray.emptyWithCapacity (80 + r.material.size)) keyRecMagic
  b := b.push r.backed.toUInt8
  b := b.push r.access.toUInt8
  b := pushU16Le b r.material.size.toUInt16
  for i in [:65] do b := b.push (r.pub65.get! i)
  for i in [:r.material.size] do b := b.push (r.material.get! i)
  return b

private def decodeKeyRecord (b : @& ByteArray) : Option SealedKeyRecord := Id.run do
  if b.size < 73 then return none
  if SiloPlatform.read32Le b 0 != keyRecMagic then return none
  let some backed := Backed.ofUInt8? (b.get! 4) | return none
  let some access := Access.ofUInt8? (b.get! 5) | return none
  let mLen := (SiloPlatform.read16Le b 6).toNat
  if 73 + mLen != b.size then return none
  let mut pub := ByteArray.emptyWithCapacity 65
  for i in [:65] do pub := pub.push (b.get! (8 + i))
  let mut mat := ByteArray.emptyWithCapacity mLen
  for i in [:mLen] do mat := mat.push (b.get! (73 + i))
  return some { backed := backed, access := access, pub65 := pub, material := mat }

private def mapStoreErr : VaultStore.StoreErr → KeyErr
  | .locked => .locked
  | .notFound => .notFound
  | .badArg => .invalidInput
  | _ => .backendError

/-- Tier 3 StrongBox APDU slot (Titan M2 StrongBox KeyMint APDU reserved; `SecElem` handles TRNG/GSA). -/
private def tryStrongboxCreate (_cfg : BackendConfig) (_appId _keyId : String) (_access : Access) :
    BaseIO (Option SealedKeyRecord) :=
  pure none

/-- Creates a new P-256 keypair scoped to `(appId, keyId)` across Tier 3 -> Tier 2 -> Tier 1.
    Respects KeyMint 3.0 `AGREE_KEY` vs `SIGN` purpose exclusivity and cleanly falls back to
    Tier 1 `el2Vault` whenever KeyMint is unavailable or returns an error. -/
def create (cfg : BackendConfig) (appId keyId : String) (access : Access) (hardware : Hardware)
    (purpose : KeyPurpose := .both) : BaseIO (Except KeyErr KeyInfo) := do
  if appId.isEmpty || keyId.isEmpty then return .error .invalidInput
  match ← VaultStore.getWrappedKey cfg.storeRef appId keyId with
  | .ok _ => return .error .alreadyExists
  | .error .locked => return .error .locked
  | .error .notFound => pure ()
  | .error e => return .error (mapStoreErr e)

  let _ := hardware
  -- Tier 3 (Titan M2 StrongBox APDU slot — reserved)
  let t3 ← if cfg.useStrongbox then tryStrongboxCreate cfg appId keyId access else pure none
  let rec : Option SealedKeyRecord ←
    match t3 with
    | some r => pure (some r)
    | none =>
      -- Tier 2 (Trusty KeyMint 3.0): only attempt for single-purpose `.sign` or `.agree` keys
      -- (KeyMint 3.0 strictly forbids combining AGREE_KEY with SIGN on one EC key).
      let kmOpt ←
        match purpose with
        | .sign  => kmGenerateAndExportP256 cfg appId access kmPurposeSign
        | .agree => kmGenerateAndExportP256 cfg appId access kmPurposeAgreeKey
        | .both  => pure none
      match kmOpt with
      | some (blob, pub65) =>
        pure (some { backed := .keymint, access := access, pub65 := pub65, material := blob })
      | none =>
        -- Tier 1 (EL2 @[secret] P-256 sealed inside VaultStore; supports both SIGN & AGREE)
        let priv32 ← generateP256Scalar cfg appId keyId
        match p256PublicKey priv32 with
        | some pub65 =>
          pure (some { backed := .el2Vault, access := access, pub65 := pub65, material := priv32 })
        | none => pure none
  match rec with
  | none => return .error .cryptoError
  | some r =>
    let blob := encodeKeyRecord r
    match ← VaultStore.putWrappedKey cfg.storeRef appId keyId blob with
    | .ok () => return .ok { backed := r.backed, access := r.access, pub65 := r.pub65 }
    | .error e => return .error (mapStoreErr e)

private def loadRecord (cfg : BackendConfig) (appId keyId : String) :
    BaseIO (Except KeyErr SealedKeyRecord) := do
  if appId.isEmpty || keyId.isEmpty then return .error .invalidInput
  match ← VaultStore.getWrappedKey cfg.storeRef appId keyId with
  | .error e => return .error (mapStoreErr e)
  | .ok blob =>
    match decodeKeyRecord blob with
    | some r => return .ok r
    | none => return .error .backendError

def publicKey (cfg : BackendConfig) (appId keyId : String) : BaseIO (Except KeyErr ByteArray) := do
  match ← loadRecord cfg appId keyId with
  | .error e => return .error e
  | .ok r => return .ok r.pub65

def info (cfg : BackendConfig) (appId keyId : String) : BaseIO (Except KeyErr KeyInfo) := do
  match ← loadRecord cfg appId keyId with
  | .error e => return .error e
  | .ok r => return .ok { backed := r.backed, access := r.access, pub65 := r.pub65 }

def agree (cfg : BackendConfig) (appId keyId : String) (peerPub65 : @& ByteArray) :
    BaseIO (Except KeyErr ByteArray) := do
  if peerPub65.size != 65 || peerPub65.get! 0 != 0x04 then return .error .invalidInput
  if (parsePub65ToProj peerPub65).isNone then return .error .invalidInput
  match ← loadRecord cfg appId keyId with
  | .error e => return .error e
  | .ok r =>
    match r.backed with
    | .el2Vault =>
      match p256Agree r.material peerPub65 with
      | some dh32 => return .ok dh32
      | none => return .error .cryptoError
    | .keymint =>
      -- KeyMint 3.0 AGREE_KEY requires peer public key as 91-byte X.509 SPKI DER!
      match encodeP256SpkiDer peerPub65 with
      | none => return .error .invalidInput
      | some spki91 =>
        match ← kmBeginUpdateFinish cfg appId kmPurposeAgreeKey r.material spki91 with
        | some dh32 =>
          if dh32.size == 32 then return .ok dh32 else return .error .backendError
        | none => return .error .backendError
    | _ => return .error .unsupported

def sign (cfg : BackendConfig) (appId keyId : String) (input : SignInput) :
    BaseIO (Except KeyErr ByteArray) := do
  let digest32 ←
    match input with
    | .message msg => pure (sha256 msg)
    | .digest32 d =>
      if d.size != 32 then return .error .invalidInput
      pure d
  match ← loadRecord cfg appId keyId with
  | .error e => return .error e
  | .ok r =>
    match r.backed with
    | .el2Vault =>
      match p256SignDigest r.material digest32 with
      | some sig64 => return .ok sig64
      | none => return .error .cryptoError
    | .keymint =>
      match ← kmBeginUpdateFinish cfg appId kmPurposeSign r.material digest32 with
      | some rawOrDer =>
        match derSigToRaw64 rawOrDer with
        | some sig64 => return .ok sig64
        | none => return .error .backendError
      | none => return .error .backendError
    | _ => return .error .unsupported

def delete (cfg : BackendConfig) (appId keyId : String) : BaseIO (Except KeyErr Bool) := do
  match ← loadRecord cfg appId keyId with
  | .error .notFound => return .ok false
  | .error e => return .error e
  | .ok r =>
    if r.backed == .keymint then
      kmDeleteKeyBlob cfg r.material
    match ← VaultStore.deleteWrappedKey cfg.storeRef appId keyId with
    | .ok b => return .ok b
    | .error e => return .error (mapStoreErr e)

/-! ## 6. Known-Answer NIST P-256 ECDH + RFC 6979 ECDSA-SHA256 & KeyBackend Self-Tests -/

private def hexByte (c1 c2 : UInt8) : UInt8 :=
  let nib := fun (c : UInt8) =>
    if c >= 48 && c <= 57 then c - 48
    else if c >= 97 && c <= 102 then c - 87
    else if c >= 65 && c <= 70 then c - 55
    else 0
  (nib c1 <<< 4) ||| nib c2

private def fromHex (s : String) : ByteArray := Id.run do
  let utf := s.toUTF8
  let n := utf.size / 2
  let mut out := ByteArray.emptyWithCapacity n
  for i in [:n] do
    out := out.push (hexByte (utf.get! (2 * i)) (utf.get! (2 * i + 1)))
  return out

private def selfTestKmCbor : Bool :=
  let blob := fromHex "deadbeef"
  let pubA := fromHex "04dad0b65394221cf9b051e1feca5787d098dfe637fc90b9ef945d0c37725811805271a0461cdb8252d61f1c456fa3e59ab1f45b33accf5f58389e0577b8990bb3"
  let pubB := fromHex "04d12dfb5289c8d4f81208b70270398c342296970a0bccb74c736fc7554494bf6356fbf3ca366cc23e8157854c13c58d6aac23f046ada30f8353e74f33039872ab"
  let dh   := fromHex "d6840f6b42f6edafd13116e0e12565202fef8e9ece7dce03812464d04b9442de"
  let cborSample : CborVal := .arr [
    CborVal.i32 kmOpGenerateKey,
    .arr [
      .arr [
        .arr [CborVal.i32 kmTagAppId, .bytes "app".toUTF8],
        .arr [CborVal.i32 kmTagNoAuthRequired, .bool true],
        .arr [CborVal.i32 kmTagCertNotAfter, .uint kmDefaultCertNotAfter]
      ],
      CborVal.opt none
    ]
  ]
  let encSample := cborEncode cborSample
  let appTagCbor := cborEncode (CborVal.i32 kmTagAppId)
  let err64Cbor  := cborEncode (CborVal.i32 kmErrKeymasterNotConfigured)
  let synFakeSpki := (encodeP256SpkiDer pubA).getD (ByteArray.emptyWithCapacity 0)
  let synFakeCert := appendBytesRaw (appendBytesRaw (fromHex "308199a003020102") synFakeSpki) (fromHex "300a06082a8648ce3d040302")
  let synGenRsp := cborEncode (.arr [
    CborVal.i32 0,
    CborVal.opt (some (.arr [
      CborVal.i32 kmOpGenerateKey,
      .arr [
        .arr [
          .bytes blob,
          .arr [],
          .arr [.arr [.bytes synFakeCert]]
        ]
      ]
    ]))
  ])
  let synBeginRsp := cborEncode (.arr [
    CborVal.i32 0,
    CborVal.opt (some (.arr [
      CborVal.i32 kmOpBegin,
      .arr [.arr [.uint 0, .arr [], .neg 42]]
    ]))
  ])
  let synFinishRsp := cborEncode (.arr [
    CborVal.i32 0,
    CborVal.opt (some (.arr [
      CborVal.i32 kmOpFinish,
      .arr [.bytes dh]
    ]))
  ])
  let synErrRsp := cborEncode (.arr [CborVal.i32 kmErrKeymasterNotConfigured, CborVal.opt none])
  let synHwRsp := cborEncode (.arr [
    CborVal.i32 0,
    CborVal.opt (some (.arr [
      CborVal.i32 kmOpGetHwInfo,
      .arr [.arr [
        CborVal.i32 3,
        CborVal.i32 1,
        .text "TEE KeyMint in Rust".toUTF8,
        .text "Google".toUTF8,
        .bool false
      ]]
    ]))
  ])
  cborDecode encSample == some cborSample &&
  buildKmCborGetHwInfoReq == fromHex "821180" &&
  (match parseKmCborRsp kmOpGetHwInfo synHwRsp with
   | .ok bs => parseKmCborGetHwInfo bs == some (3, 1, "TEE KeyMint in Rust", "Google", false)
   | .error _ => false) &&
  appTagCbor == fromHex "3a6ffffda6" &&
  err64Cbor == fromHex "383f" &&
  (buildKmCborGenerateKeyReq "app" .unlocked kmPurposeAgreeKey).size > 32 &&
  (match parseKmCborRsp kmOpGenerateKey synGenRsp with
   | .ok bs => extractKmCborGeneratedKey bs == some (blob, pubA)
   | .error _ => false) &&
  (match parseKmCborRsp kmOpBegin synBeginRsp with
   | .ok [ibrVal] =>
     match ibrVal.asArr with
     | some [_, _, opH] => (buildKmCborFinishReq opH pubB).get! 0 == 0x82
     | _ => false
   | _ => false) &&
  (match parseKmCborRsp kmOpFinish synFinishRsp with
   | .ok [outVal] => outVal.asBytes == some dh
   | _ => false) &&
  (match parseKmCborRsp kmOpGenerateKey synErrRsp with
   | .error (some e, msg) => e == kmErrKeymasterNotConfigured && msg == "km=-64"
   | _ => false)

def selfTestKeyBackend (scratchBase : UInt64) : BaseIO Bool := do
  -- 1. NIST P-256 ECDH Known-Answer Test (2 keypairs, verify pub65 & shared secret symmetry + KAT)
  let dA := fromHex "c88f01f510d9ac3f70a292daa2316de544e9aab8afe84049c62a9c57862d1433"
  let dB := fromHex "c6ef9c5d78ae012a011164acb397ce2088685d8f06bf9be0b283ab46476bee53"
  let expPubA := fromHex "04dad0b65394221cf9b051e1feca5787d098dfe637fc90b9ef945d0c37725811805271a0461cdb8252d61f1c456fa3e59ab1f45b33accf5f58389e0577b8990bb3"
  let expPubB := fromHex "04d12dfb5289c8d4f81208b70270398c342296970a0bccb74c736fc7554494bf6356fbf3ca366cc23e8157854c13c58d6aac23f046ada30f8353e74f33039872ab"
  let expDh   := fromHex "d6840f6b42f6edafd13116e0e12565202fef8e9ece7dce03812464d04b9442de"
  let ecdhOk :=
    match p256PublicKey dA, p256PublicKey dB with
    | some pubA, some pubB =>
      pubA == expPubA && pubB == expPubB &&
      p256Agree dA pubB == some expDh &&
      p256Agree dB pubA == some expDh &&
      (p256Agree dA (mkFillBytes 65 0)).isNone
    | _, _ => false

  -- 2. RFC 6979 Section A.2.5 P-256 ECDSA-SHA256 Known-Answer Test ("sample")
  let xRfc := fromHex "c9afa9d845ba75166b5c215767b1d6934e50c3db36e89b127b8a622b120f6721"
  let expPubRfc := fromHex "0460fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb67903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299"
  let expSigRfc := fromHex "efd48b2aacb6a8fd1140dd9cd45e81d69d2c877b56aaf991c34d0ea84eaf3716f7cb1c942d657c41d436c7a1b6e29f65f3e900dbb9aff4064dc4ab2f843acda8"
  let sampleDig := sha256 "sample".toUTF8
  let ecdsaOk :=
    p256PublicKey xRfc == some expPubRfc &&
    p256SignDigest xRfc sampleDig == some expSigRfc &&
    p256VerifyDigest expPubRfc sampleDig expSigRfc &&
    !p256VerifyDigest expPubRfc (sha256 "tamper".toUTF8) expSigRfc

  -- 3. End-to-end 3-tier KeyBackend + VaultStore lifecycle & cross-app isolation on QEMU
  let (be, _) ← VaultStore.mkRamBackend
  let stRef ← VaultStore.init be
  let unlocked ← VaultStore.unlock stRef 0x11223344 0x55667788 0x0102030405060708 0x1112131415161718
  let ctrRef ← IO.mkRef 1
  let cfg : BackendConfig := {
    isQemuVirt := true
    useTrusty := true
    drbgCtrRef := ctrRef
    storeRef := stRef
  }
  let c1 ← create cfg "app.one" "signing_key" .unlocked .preferred
  let c2 ← create cfg "app.two" "agree_key" .unlocked .required
  let backendOk ←
    match c1, c2 with
    | .ok info1, .ok info2 =>
      let isoReject := match ← publicKey cfg "app.two" "signing_key" with | .error .notFound => true | _ => false
      let sig1 ← sign cfg "app.one" "signing_key" (.message "hello silo".toUTF8)
      let sigOk :=
        match sig1 with
        | .ok s64 => p256VerifyDigest info1.pub65 (sha256 "hello silo".toUTF8) s64
        | .error _ => false
      let dh1 ← agree cfg "app.one" "signing_key" info2.pub65
      let dh2 ← agree cfg "app.two" "agree_key" info1.pub65
      let dhSym :=
        match dh1, dh2 with
        | .ok a, .ok b => a == b && a.size == 32
        | _, _ => false
      let infoCheck :=
        match ← info cfg "app.one" "signing_key" with
        | .ok inf => inf.backed == .el2Vault && inf.pub65 == info1.pub65
        | .error _ => false
      let delCheck := match ← delete cfg "app.one" "signing_key" with | .ok true => true | _ => false
      let goneCheck := match ← publicKey cfg "app.one" "signing_key" with | .error .notFound => true | _ => false
      pure (info1.backed == .el2Vault && info2.backed == .el2Vault && isoReject && sigOk && dhSym && infoCheck && delCheck && goneCheck)
    | _, _ => pure false

  let spkiOk :=
    match encodeP256SpkiDer expPubA with
    | some der91 => der91.size == 91 && extractP256Pub65FromSpki der91 == some expPubA
    | none => false
  let boolAuthOk :=
    -- 4B indirectLen(0) + 4B cnt(1) + 4B elemsSz(5) + 4B tag + 1B bool = 17 bytes
    (serializeAuthSet [(kmTagNoAuthRequired, 1)] []).size == 17
  let kmErrFmtOk := fmtKmErrSigned 0xFFFFFFFD == "-3" && fmtKmErrSigned 0 == "0"
  let cSign ← create cfg "app.one" "km_sign_key" .unlocked .preferred .sign
  let cAgree ← create cfg "app.one" "km_agree_key" .unlocked .preferred .agree
  let purpOk :=
    match cSign, cAgree with
    | .ok _, .ok _ => true
    | _, _ => false
  let allOk := unlocked && ecdhOk && ecdsaOk && backendOk && spkiOk && boolAuthOk && kmErrFmtOk && purpOk && selfTestKmCbor
  if scratchBase != 0 then
    Console.puts scratchBase "QEMU KeyBackend : "
    Console.println scratchBase (if allOk then "PASS (P-256 KATs + RFC6979 + VaultStore isolation)" else "FAIL")
  return allOk

end KeyBackend

@[export silo_sec_self_test]
def selfTestSecAll (scratchBase : UInt64) : BaseIO Bool := do
  let v1 := Vault.selfTestNv1
  let v256 := Vault.selfTestNv1_256
  if scratchBase != 0 then
    Console.puts scratchBase "QEMU Vault256   : "
    Console.println scratchBase (if v1 && v256 then "PASS (SILO_NV1 v1 + 256-bit BLAKE3-KDF)" else "FAIL")
  let vs ← VaultStore.selfTestVaultStore scratchBase
  let se ← SecElem.selfTestSecElem scratchBase
  let tt ← TrustyTipc.selfTestTrustyTipc scratchBase
  let kb ← KeyBackend.selfTestKeyBackend scratchBase
  let ok := v1 && v256 && vs && se && tt && kb
  if scratchBase != 0 then
    if ok then
      Console.println scratchBase "STATUS: ALL SEC CHECKS PASSED!"
    else
      Console.println scratchBase "STATUS: SEC SELF-TEST FAILED!"
  return ok

end SiloEl2
