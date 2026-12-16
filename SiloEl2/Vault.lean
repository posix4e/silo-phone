import SiloPlatform.Types

/-! Pure Lean 4 Layer-3 (`@[secret]`, `@*`, `StackAlloc`, `CT.*`, `declassify%`, `SecretBuffer`)
    SDV1 HMAC-MD5 Cryptographic Engine & MVP PIN-Gated Secret Verification. -/

namespace SiloEl2

namespace Vault

@[secret]
structure DevKey where
  lo : UInt32
  hi : UInt32

@[secret]
structure Md5Words where
  a : UInt32
  b : UInt32
  c : UInt32
  d : UInt32

@[inline, secret]
private def rotl32 (x : UInt32) (s : @pub UInt32) : UInt32 :=
  (x <<< s) ||| (x >>> ((32 : UInt32) - s))

@[inline, secret]
private def sF (a b c d x : UInt32) (k s : @pub UInt32) : UInt32 :=
  b + rotl32 (a + ((b &&& c) ||| ((~~~b) &&& d)) + x + k) s

@[inline, secret]
private def sG (a b c d x : UInt32) (k s : @pub UInt32) : UInt32 :=
  b + rotl32 (a + ((d &&& b) ||| ((~~~d) &&& c)) + x + k) s

@[inline, secret]
private def sH (a b c d x : UInt32) (k s : @pub UInt32) : UInt32 :=
  b + rotl32 (a + (b ^^^ c ^^^ d) + x + k) s

@[inline, secret]
private def sI (a b c d x : UInt32) (k s : @pub UInt32) : UInt32 :=
  b + rotl32 (a + (c ^^^ (b ||| (~~~d))) + x + k) s

@[inline, secret]
private def md5Block16
    (a0 b0 c0 d0 : UInt32)
    (x0 x1 x2 x3 x4 x5 x6 x7 x8 x9 x10 x11 x12 x13 x14 x15 : UInt32) :
    UInt32 × UInt32 × UInt32 × UInt32 :=
  let a := a0; let b := b0; let c := c0; let d := d0
  -- Round 1
  let a := sF a b c d x0  0xd76aa478 7
  let d := sF d a b c x1  0xe8c7b756 12
  let c := sF c d a b x2  0x242070db 17
  let b := sF b c d a x3  0xc1bdceee 22
  let a := sF a b c d x4  0xf57c0faf 7
  let d := sF d a b c x5  0x4787c62a 12
  let c := sF c d a b x6  0xa8304613 17
  let b := sF b c d a x7  0xfd469501 22
  let a := sF a b c d x8  0x698098d8 7
  let d := sF d a b c x9  0x8b44f7af 12
  let c := sF c d a b x10 0xffff5bb1 17
  let b := sF b c d a x11 0x895cd7be 22
  let a := sF a b c d x12 0x6b901122 7
  let d := sF d a b c x13 0xfd987193 12
  let c := sF c d a b x14 0xa679438e 17
  let b := sF b c d a x15 0x49b40821 22
  -- Round 2
  let a := sG a b c d x1  0xf61e2562 5
  let d := sG d a b c x6  0xc040b340 9
  let c := sG c d a b x11 0x265e5a51 14
  let b := sG b c d a x0  0xe9b6c7aa 20
  let a := sG a b c d x5  0xd62f105d 5
  let d := sG d a b c x10 0x02441453 9
  let c := sG c d a b x15 0xd8a1e681 14
  let b := sG b c d a x4  0xe7d3fbc8 20
  let a := sG a b c d x9  0x21e1cde6 5
  let d := sG d a b c x14 0xc33707d6 9
  let c := sG c d a b x3  0xf4d50d87 14
  let b := sG b c d a x8  0x455a14ed 20
  let a := sG a b c d x13 0xa9e3e905 5
  let d := sG d a b c x2  0xfcefa3f8 9
  let c := sG c d a b x7  0x676f02d9 14
  let b := sG b c d a x12 0x8d2a4c8a 20
  -- Round 3
  let a := sH a b c d x5  0xfffa3942 4
  let d := sH d a b c x8  0x8771f681 11
  let c := sH c d a b x11 0x6d9d6122 16
  let b := sH b c d a x14 0xfde5380c 23
  let a := sH a b c d x1  0xa4beea44 4
  let d := sH d a b c x4  0x4bdecfa9 11
  let c := sH c d a b x7  0xf6bb4b60 16
  let b := sH b c d a x10 0xbebfbc70 23
  let a := sH a b c d x13 0x289b7ec6 4
  let d := sH d a b c x0  0xeaa127fa 11
  let c := sH c d a b x3  0xd4ef3085 16
  let b := sH b c d a x6  0x04881d05 23
  let a := sH a b c d x9  0xd9d4d039 4
  let d := sH d a b c x12 0xe6db99e5 11
  let c := sH c d a b x15 0x1fa27cf8 16
  let b := sH b c d a x2  0xc4ac5665 23
  -- Round 4
  let a := sI a b c d x0  0xf4292244 6
  let d := sI d a b c x7  0x432aff97 10
  let c := sI c d a b x14 0xab9423a7 15
  let b := sI b c d a x5  0xfc93a039 21
  let a := sI a b c d x12 0x655b59c3 6
  let d := sI d a b c x3  0x8f0ccc92 10
  let c := sI c d a b x10 0xffeff47d 15
  let b := sI b c d a x1  0x85845dd1 21
  let a := sI a b c d x8  0x6fa87e4f 6
  let d := sI d a b c x15 0xfe2ce6e0 10
  let c := sI c d a b x6  0xa3014314 15
  let b := sI b c d a x13 0x4e0811a1 21
  let a := sI a b c d x4  0xf7537e82 6
  let d := sI d a b c x11 0xbd3af235 10
  let c := sI c d a b x2  0x2ad7d2bb 15
  let b := sI b c d a x9  0xeb86d391 21
  (a0 + a, b0 + b, c0 + c, d0 + d)

@[inline, secret]
private def ctEqMd5 (x y : @& Md5Words) : UInt64 :=
  let d : UInt64 :=
    (x.a ^^^ y.a).toUInt64 ||| ((x.b ^^^ y.b).toUInt64 <<< 32)
  CT.isZero64 d

@[inline, secret]
private def hmacMd5TagCore (k : @& DevKey) (h01 h23 h4ph0 : @pub UInt64) (ph1 : @pub UInt32) : UInt64 :=
  -- Inner MD5: ipad(64) || hdr20(20) || ph(8) = 92 bytes (2 blocks)
  let ipad : UInt32 := 0x36363636
  let (ia, ib, ic, id) :=
    md5Block16 0x67452301 0xefcdab89 0x98badcfe 0x10325476
      (k.lo ^^^ ipad) (k.hi ^^^ ipad) ipad ipad ipad ipad ipad ipad
      ipad ipad ipad ipad ipad ipad ipad ipad
  let h0 : @pub UInt32 := h01.toUInt32
  let h1 : @pub UInt32 := (h01 >>> (32 : UInt64)).toUInt32
  let h2 : @pub UInt32 := h23.toUInt32
  let h3 : @pub UInt32 := (h23 >>> (32 : UInt64)).toUInt32
  let h4 : @pub UInt32 := h4ph0.toUInt32
  let phLo : @pub UInt32 := (h4ph0 >>> (32 : UInt64)).toUInt32
  let (ia, ib, ic, id) :=
    md5Block16 ia ib ic id
      h0 h1 h2 h3 h4 phLo ph1 0x00000080
      0 0 0 0 0 0 736 0
  -- Outer MD5: opad(64) || innerDigest(16) = 80 bytes (2 blocks)
  let opad : UInt32 := 0x5c5c5c5c
  let (oa, ob, oc, od) :=
    md5Block16 0x67452301 0xefcdab89 0x98badcfe 0x10325476
      (k.lo ^^^ opad) (k.hi ^^^ opad) opad opad opad opad opad opad
      opad opad opad opad opad opad opad opad
  let (oa, ob, _, _) :=
    md5Block16 oa ob oc od
      ia ib ic id 0x00000080 0 0 0
      0 0 0 0 0 0 640 0
  oa.toUInt64 ||| (ob.toUInt64 <<< (32 : UInt64))

/-- Constant-time, register-packed (6 args), stack-scrubbed SDV1 HMAC-MD5 verification kernel (returns `1` or `0`). -/
@[export silo_vault_verify_sdv1, noinline, secret scrub]
def verifySdv1Kernel (key : UInt64) (h01 h23 h4ph0 : @pub UInt64) (ph1 : @pub UInt32) (got : @pub UInt64) : UInt64 :=
  let dk : @* DevKey := ⟨key.toUInt32, (key >>> (32 : UInt64)).toUInt32⟩
  let exp := hmacMd5TagCore dk h01 h23 h4ph0 ph1
  declassify% "sdv1 auth verdict" (CT.isZero64 (exp ^^^ got))

/-- Constant-time, register-packed (5 args), stack-scrubbed SDV1 HMAC-MD5 reply signing kernel. -/
@[export silo_vault_sign_sdv1, noinline, secret scrub]
def signSdv1Kernel (key : UInt64) (h01 h23 h4ph0 : @pub UInt64) (ph1 : @pub UInt32) : UInt64 :=
  let dk : @* DevKey := ⟨key.toUInt32, (key >>> (32 : UInt64)).toUInt32⟩
  let tag := hmacMd5TagCore dk h01 h23 h4ph0 ph1
  declassify% "sdv1 reply tag" tag

/-- Wraps a 20-byte SDV1 header + 64-bit payload FNV-1a digest into `verifySdv1Kernel`. -/
def verifySdv1 (key : UInt64) (hdr20 : @& ByteArray) (ph : UInt64) (gotAuth : UInt64) : Bool :=
  let h01 := SiloPlatform.read64Le hdr20 0
  let h23 := SiloPlatform.read64Le hdr20 8
  let h4 := SiloPlatform.read32Le hdr20 16
  let h4ph0 := h4.toUInt64 ||| ((ph &&& 0xFFFFFFFF) <<< 32)
  verifySdv1Kernel key h01 h23 h4ph0 (ph >>> 32).toUInt32 gotAuth == 1

/-- Wraps a 20-byte SDV1 header + 64-bit payload FNV-1a digest into `signSdv1Kernel`. -/
def signSdv1 (key : UInt64) (hdr20 : @& ByteArray) (ph : UInt64) : UInt64 :=
  let h01 := SiloPlatform.read64Le hdr20 0
  let h23 := SiloPlatform.read64Le hdr20 8
  let h4 := SiloPlatform.read32Le hdr20 16
  let h4ph0 := h4.toUInt64 ||| ((ph &&& 0xFFFFFFFF) <<< 32)
  signSdv1Kernel key h01 h23 h4ph0 (ph >>> 32).toUInt32

@[noinline, secret]
private def ctEqDevKey (a b : @& DevKey) : UInt64 :=
  let d : UInt64 :=
    (a.lo ^^^ b.lo).toUInt64 ||| ((a.hi ^^^ b.hi).toUInt64 <<< (32 : UInt64))
  CT.isZero64 d

/-- Constant-time, stack-wiped 8-byte PIN comparison kernel (`LEAN_STACK_CTOR` + `CT.isZero64`, returns `1`/`0`). -/
@[export silo_vault_verify_pin64, noinline, secret scrub]
def verifyPinWordsCt (storedPinLo storedPinHi guessPinLo guessPinHi : UInt32) : UInt64 :=
  let stored : @* DevKey := ⟨storedPinLo, storedPinHi⟩
  let guess  : @* DevKey := ⟨guessPinLo, guessPinHi⟩
  declassify% "pin words eq" (ctEqDevKey stored guess)

def verifyPinWords (storedPinLo storedPinHi guessPinLo guessPinHi : UInt32) : Bool :=
  verifyPinWordsCt storedPinLo storedPinHi guessPinLo guessPinHi == 1

/-- Linear (`@*`) `SecretBuffer` PIN allocation, comparison (`ctEq`), and wipe-on-drop exercise. -/
def verifyPinSecretBuf (storedPinLo storedPinHi guessPinLo guessPinHi : UInt32) : Bool :=
  let a := SecretBuffer.alloc 8
  let a := SecretBuffer.uset a 0 storedPinLo.toUInt8
  let a := SecretBuffer.uset a 1 (storedPinLo >>> (8 : UInt32)).toUInt8
  let a := SecretBuffer.uset a 2 (storedPinLo >>> (16 : UInt32)).toUInt8
  let a := SecretBuffer.uset a 3 (storedPinLo >>> (24 : UInt32)).toUInt8
  let a := SecretBuffer.uset a 4 storedPinHi.toUInt8
  let a := SecretBuffer.uset a 5 (storedPinHi >>> (8 : UInt32)).toUInt8
  let a := SecretBuffer.uset a 6 (storedPinHi >>> (16 : UInt32)).toUInt8
  let a := SecretBuffer.uset a 7 (storedPinHi >>> (24 : UInt32)).toUInt8
  let b := SecretBuffer.alloc 8
  let b := SecretBuffer.uset b 0 guessPinLo.toUInt8
  let b := SecretBuffer.uset b 1 (guessPinLo >>> (8 : UInt32)).toUInt8
  let b := SecretBuffer.uset b 2 (guessPinLo >>> (16 : UInt32)).toUInt8
  let b := SecretBuffer.uset b 3 (guessPinLo >>> (24 : UInt32)).toUInt8
  let b := SecretBuffer.uset b 4 guessPinHi.toUInt8
  let b := SecretBuffer.uset b 5 (guessPinHi >>> (8 : UInt32)).toUInt8
  let b := SecretBuffer.uset b 6 (guessPinHi >>> (16 : UInt32)).toUInt8
  let b := SecretBuffer.uset b 7 (guessPinHi >>> (24 : UInt32)).toUInt8
  let eq := declassify% "pin buf ctEq" (SecretBuffer.ctEq a b)
  let bZero := SecretBuffer.alloc 0
  let nZero := SecretBuffer.size bZero
  let _ := SecretBuffer.wipe a
  let _ := SecretBuffer.wipe b
  eq == 1 && nZero == 0

/-- PIN-gated `DevKey` reveal state with bounded attempts and terminal lockout. -/
structure VaultRevealGate where
  attemptsRemaining : UInt32 := 5
  lockedOut         : Bool   := false
  unlocked          : Bool   := false

/-- Checks a PIN attempt via `@* SecretBuffer` `ctEq` (`verifyPinSecretBuf`) + constant-time
    `verifyPinWordsCt` (`silo_vault_verify_pin64`), wipes all secret buffers on exit,
    and reveals `devKey` strictly when unlocked (else returns `0`). -/
def attemptRevealDevKey (gate : VaultRevealGate)
    (guessPin0 guessPin1 expectedPin0 expectedPin1 devKey : UInt64) : VaultRevealGate × UInt64 :=
  if gate.lockedOut || gate.attemptsRemaining == 0 then
    ({ attemptsRemaining := 0, lockedOut := true, unlocked := false }, 0)
  else
    let expLo := expectedPin0.toUInt32
    let expHi := expectedPin1.toUInt32
    let gLo := guessPin0.toUInt32
    let gHi := guessPin1.toUInt32
    let bufOk := verifyPinSecretBuf expLo expHi gLo gHi
    let ctOk := verifyPinWordsCt expLo expHi gLo gHi == 1
    if bufOk && ctOk then
      ({ attemptsRemaining := gate.attemptsRemaining, lockedOut := false, unlocked := true }, devKey)
    else
      let rem := gate.attemptsRemaining - 1
      ({ attemptsRemaining := rem, lockedOut := rem == 0, unlocked := false }, 0)

end Vault

end SiloEl2
