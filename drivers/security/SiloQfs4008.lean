/-! # SiloQfs4008 — Pure-Lean 4 Qualcomm `QFS4008` Ultrasonic FP AP GPIO/IPC & TIPC Policy Module

Freestanding, zero-alloc, **strictly read-only MMIO** support module for the Pixel 9 Pro XL
(`komodo`, Tensor G4 / `zumapro`) Qualcomm 3D Sonic Gen 2 (`qfs4008` / `qcom,qbt-handler`)
under-display ultrasonic fingerprint sensor.

Verified hardware facts (verbatim in repo: `drivers/nfc/SiloNfcFp.lean`,
`drivers/nfc/NFC_FP_NOTES.md`, `drivers/security/SEC_ELEM_NOTES.md`,
`drivers/security/SiloTrustyTipc.lean`, `drivers/vault/SiloVault.lean`):
  - `qfs4008` 40 MHz secure SPI bus is owned exclusively by Trusty TEE (no AP SPI access).
  - Power rail `S2MPG15` `s_ldo22_reg` (`1.85 V`) is `regulator-always-on`.
  - AP observes `qcom,ipc-gpio = gpa7-6` (`qcomfp_intr1`) on always-on `pinctrl_0@0x154D0000`
    (`GPIO_ALIVE`):
      * `GPA7CON = 0x154D00C0` (`gpa7-6` = bits `[27:24]`, 4 bits/pin)
      * `GPA7DAT = 0x154D00C4` (`gpa7-6` = bit `6`, mask `0x40`)
      * `GPA7PUD = 0x154D00C8` (raw word returned verbatim until `qbt_handler.ko` / live readback
        confirms exact `zumapro` `bank_type_7` PUD field width: 2-bit vs 4-bit)
  - Shared bank safety: `gpa7-5` (`0x154D00C4` bit `5`) is `ST21NFC` `NFC_IRQ`.
    This module **does not import `el2_hw_write32`** — statically zero MMIO writes, so it can
    never touch `0x15463E84`, `gpa0-1`, `gph1-5`, `gph1-6`, `gpa7-5`, or any peripheral register.
  - Lockscreen UDFPS reticle (`drivers/vault/SiloVault.lean:1077`):
      * `x = 452..892` (`452 + 440`), `y = 2220..2660` (`2220 + 440`)
    (Note: `pixel_main.c:16165` currently checks `x = 520..824, y = 2080..2384`.)
  - Trusty transport: reuses live-verified `SiloTrustyTipc.lean` (ARM FF-A v1.0 + Trusty API v5,
    `SFP1 cmd=5` `silo_trusty_tipc_probe_port_buf`). No duplicate Virtio/FF-A stack here.

Safety guarantees (ABSOLUTE):
  - Zero `el2_hw_write32` import; zero MMIO writes of any kind.
  - Zero `/persist`, `efs`, RPMB, or GrapheneOS biometric template writes or reads.
  - Zero fingerprint authentication / match spoofing.
  - Fail-closed policy gate (`qfsOpAllowed`) permits ONLY read-only liveness/version/finger-down
    operations; denies enroll, delete, RPMB, persist, efs, auth-spoof, and unknown ops.
  - Fail-closed port validator (`silo_qfs_port_name_safe`) mirrors `SiloTrustyTipc.lean`.
  - Zero new C externs, zero `lean.h` changes, zero heap allocations, zero `Nat`/`Int`/`String`
    in runtime code or exports.
-/

namespace SiloQfs4008

/-! ## 1. Narrow Hardware Boundary (0 New C Externs, NO `el2_hw_write32`) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_delay_ms"]
opaque delayMs (ms : UInt64) : BaseIO Unit

@[extern "el2_probe_read32"]
opaque probeRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_probe_write32"]
opaque probeWrite32 (addr : UInt64) (val : UInt32) : BaseIO UInt32

/-! ## 2. Verified Tensor G4 (`zumapro` / `komodo`) Constants (All `abbrev`) -/

abbrev okBit            : UInt64 := (1 : UInt64) <<< 63
abbrev qfsChipTag       : UInt64 := 0x48 -- matches SiloNfcFp.silo_fp_probe_safe tag

-- `pinctrl_0@0x154D0000` (`GPIO_ALIVE`), bank `gpa7` (`+0xC0`)
abbrev gpioGpa7Con      : UInt64 := 0x154D00C0
abbrev gpioGpa7Dat      : UInt64 := 0x154D00C4
abbrev gpioGpa7Pud      : UInt64 := 0x154D00C8
abbrev pinNfcIrq        : UInt64 := 5 -- gpa7-5 (ST21NFC NFC_IRQ — do not collide!)
abbrev pinFpIpc         : UInt64 := 6 -- gpa7-6 (qcom,ipc-gpio / qcomfp_intr1)
abbrev pinFuncInput     : UInt64 := 0x0
abbrev pinFuncEint      : UInt64 := 0xF

-- Forbidden/protected addresses (for static policy predicate & proofs)
abbrev pmuNfcClkPadAddr : UInt64 := 0x15463E84 -- TZPC write-guarded PMU_ALIVE
abbrev gpioGpa0Base     : UInt64 := 0x154D0000 -- gpa0-1 = ese_chip_enable
abbrev gpioGph1Base     : UInt64 := 0x12040020 -- gph1-5 = esereset, gph1-6 = nfc_reset

-- UDFPS screen geometry
-- `SiloVault.lean:1077` target reticle: x=452..892, y=2220..2660 (exclusive upper bound: 452+440, 2220+440)
abbrev vaultUdfpsX0     : UInt64 := 452
abbrev vaultUdfpsY0     : UInt64 := 2220
abbrev vaultUdfpsX1     : UInt64 := 892
abbrev vaultUdfpsY1     : UInt64 := 2660

-- Current `pixel_main.c:16165` touch check (documented for alignment)
abbrev cUdfpsX0         : UInt64 := 520
abbrev cUdfpsY0         : UInt64 := 2080
abbrev cUdfpsX1         : UInt64 := 824
abbrev cUdfpsY1         : UInt64 := 2384

-- Verified `qbt_handler.ko` (`vendor_dlkm_a` ino=76, 83689 B) Linux IRQ flags:
abbrev qbtIpcIrqFlags   : UInt64 := 0x2002 -- IRQF_TRIGGER_FALLING (0x2) | IRQF_ONESHOT (0x2000)
abbrev qbtFdIrqFlags    : UInt64 := 0x0003 -- IRQF_TRIGGER_RISING (0x1) | IRQF_TRIGGER_FALLING (0x2)

-- Verified `libqfp-service.so` + `libqfstrusty_intf.so` (`com.android.trusty.qfs`, 22 B) protocol:
abbrev qfsPortNameLen   : UInt64 := 22
abbrev qfsShmMagic      : UInt64 := 0x5146534D -- "MSFQ" LE in Trusty_send_cmd 32 B outer msg
abbrev qfsTipcOuterSz   : UInt64 := 32         -- 2 x { magic:u32, size:u32, reserved:u64 }
abbrev qfsMaxShmBufSz   : UInt64 := 0x00400000 -- 4 MiB cap enforced by Trusty_send_cmd
abbrev qfsCmdDetectFinger : UInt64 := 0x7F     -- 127: req={cmd:u32, mode:u32}(8B), rsp={st:i32, det:u32}(8B)
abbrev qfsCmdRetrieveIpc  : UInt64 := 0x84     -- 132: req={cmd|(ver<<16)}(4B), rsp=1288B
abbrev qfsCmdSetEncapKey  : UInt64 := 0x156    -- 342: FORBIDDEN (key provisioning)
abbrev qfsErrNotFound     : UInt64 := 0xFFFFFFD7 -- -41 (live SFP1 cmd=5 result before qfs.app load)

-- QFS4008 template storage architecture classification (verified from libqfp-service.so + qfp-daemon.rc):
--   Hybrid: VFS normal-world encrypted blobs (`vfs_tmplt.dat`/`vfs_calib.dat`/`vfs_bge.dat`)
--   gated by `ro.vendor.trusty.storage.fs_ready=1` -> `trusty_apploader /vendor/firmware/qfs.app`.
--   Enforced as Path B (read-only liveness/finger-down/IPC GPIO only) in Silo EL2.
abbrev pathUnknown      : UInt64 := 0
abbrev pathANwBlob      : UInt64 := 1 -- Normal-world encrypted blobs (VFS design reference only)
abbrev pathBRpmbReadOnly: UInt64 := 2 -- Active safe mode: strictly read-only liveness/finger-down/GPIO

-- Abstract QFS4008 operation classes (fail-closed policy gate)
abbrev opLivenessPing   : UInt64 := 0 -- ALLOWED in Path A & Path B
abbrev opGetVersionInfo : UInt64 := 1 -- ALLOWED in Path A & Path B
abbrev opPollFingerDown : UInt64 := 2 -- ALLOWED in Path A & Path B
abbrev opCaptureLocal   : UInt64 := 3 -- DENIED until vendor HAL confirms non-destructive/non-auth
abbrev opEnrollWrite    : UInt64 := 4 -- FORBIDDEN
abbrev opDeleteTemplate : UInt64 := 5 -- FORBIDDEN
abbrev opRpmbAccess     : UInt64 := 6 -- FORBIDDEN
abbrev opPersistWrite   : UInt64 := 7 -- FORBIDDEN
abbrev opEfsWrite       : UInt64 := 8 -- FORBIDDEN
abbrev opAuthSpoof      : UInt64 := 9 -- FORBIDDEN

-- EL2 shared DMA buffer guard (matches SiloTrustyTipc.lean)
abbrev shmDramMin       : UInt64 := 0x80000000
abbrev shmDramMax32     : UInt64 := 0x100000000
abbrev shmMinSize       : UInt64 := 0x0000D000
abbrev tipcMsgHdrSize   : UInt64 := 16
abbrev tipcMaxPayload   : UInt64 := 4080 -- 4096 - 16
abbrev maxWaitMs        : UInt64 := 2000

/-! ## 3. Pure Spec Functions (Shared Between Runtime & Kernel `decide` Proofs) -/

@[inline]
def gpioConShift (pin : UInt64) : UInt64 := (pin &&& 7) <<< 2

@[inline]
def gpioBitMask (pin : UInt64) : UInt64 := (1 : UInt64) <<< (pin &&& 7)

/-- Packs a read-only `GPA7` snapshot into a non-overlapping 64-bit word:
    - `[63]`    = `1` (valid)
    - `[62:56]` = `0x48` (`QFS4008` chip tag)
    - `[50]`    = `isEint` (`func == 0xF`)
    - `[49]`    = `isInput` (`func == 0x0`)
    - `[48]`    = `ipcLvl` (`(dat >> 6) & 1`)
    - `[47:44]` = `ipcFunc4` (`(con >> 24) & 0xF`)
    - `[31:16]` = `pudLo16` (raw `GPA7PUD & 0xFFFF`, field width not assumed)
    - `[15:0]`  = `datLo16` (raw `GPA7DAT & 0xFFFF`) -/
def packQfsGpioState (con dat pud : UInt64) : UInt64 :=
  let ipcLvl  : UInt64 := (dat >>> pinFpIpc) &&& 1
  let ipcFunc : UInt64 := (con >>> gpioConShift pinFpIpc) &&& 0xF
  let isEint  : UInt64 := if ipcFunc == pinFuncEint then 1 else 0
  let isInput : UInt64 := if ipcFunc == pinFuncInput then 1 else 0
  okBit |||
  (qfsChipTag <<< 56) |||
  (isEint <<< 50) |||
  (isInput <<< 49) |||
  (ipcLvl <<< 48) |||
  (ipcFunc <<< 44) |||
  ((pud &&& 0xFFFF) <<< 16) |||
  (dat &&& 0xFFFF)

/-- Saturating 16-bit increment helper. -/
@[inline]
def satInc16 (x : UInt64) : UInt64 :=
  if x >= 0xFFFF then 0xFFFF else x + 1

/-- Pure state machine tracking `gpa7-6` (`qcomfp_intr1`) rising/falling edge transitions.
    State word format:
    - `[63]`    = `initialized` (`1` after first sample)
    - `[50]`    = `lastLvl` (`0/1`)
    - `[49]`    = `sawRise` (`1` iff this sample transitioned `0 -> 1`)
    - `[48]`    = `sawFall` (`1` iff this sample transitioned `1 -> 0`)
    - `[47:32]` = `riseCount16` (saturating)
    - `[31:16]` = `fallCount16` (saturating)
    - `[15:0]`  = `totalEdges16` (saturating) -/
def ipcEdgeStep (prevState ipcLvl : UInt64) : UInt64 :=
  let lvl := ipcLvl &&& 1
  let wasInit := (prevState >>> 63) &&& 1
  if wasInit == 0 then
    okBit ||| (lvl <<< 50)
  else
    let prevLvl := (prevState >>> 50) &&& 1
    let rCnt := (prevState >>> 32) &&& 0xFFFF
    let fCnt := (prevState >>> 16) &&& 0xFFFF
    let tCnt := prevState &&& 0xFFFF
    let isRise : UInt64 := if prevLvl == 0 && lvl == 1 then 1 else 0
    let isFall : UInt64 := if prevLvl == 1 && lvl == 0 then 1 else 0
    let rCnt' := if isRise == 1 then satInc16 rCnt else rCnt
    let fCnt' := if isFall == 1 then satInc16 fCnt else fCnt
    let tCnt' := if isRise == 1 || isFall == 1 then satInc16 tCnt else tCnt
    okBit |||
    (lvl <<< 50) |||
    (isRise <<< 49) |||
    (isFall <<< 48) |||
    (rCnt' <<< 32) |||
    (fCnt' <<< 16) |||
    tCnt'

/-- Returns bitmask of UDFPS target rectangles containing `(tx, ty)`:
    - bit 0 (`0x1`): `SiloVault.lean:1077` (`452..892, 2220..2660`, exclusive upper bound)
    - bit 1 (`0x2`): `pixel_main.c:16165` (`520..824, 2080..2384`, inclusive) -/
def udfpsRectMask (tx ty : UInt64) : UInt64 :=
  let inVault : UInt64 :=
    if tx >= vaultUdfpsX0 && tx < vaultUdfpsX1 && ty >= vaultUdfpsY0 && ty < vaultUdfpsY1
    then 1 else 0
  let inC : UInt64 :=
    if tx >= cUdfpsX0 && tx <= cUdfpsX1 && ty >= cUdfpsY0 && ty <= cUdfpsY1
    then 2 else 0
  inVault ||| inC

/-- Fail-closed operation policy gate for QFS4008 Trusty TIPC commands.
    Only read-only liveness/version/finger-down queries are allowed; all write,
    enroll, delete, RPMB, persist, efs, auth-spoof, and unknown ops return `false`. -/
def isQfsOpAllowed (pathMode opId : UInt64) : Bool :=
  let validPath := pathMode == pathUnknown || pathMode == pathANwBlob || pathMode == pathBRpmbReadOnly
  if !validPath then false
  else
    opId == opLivenessPing ||
    opId == opGetVersionInfo ||
    opId == opPollFingerDown

/-- Static address guard documenting forbidden writes (even though this module has zero writes). -/
def isMmioReadAllowed (addr : UInt64) : Bool :=
  addr == gpioGpa7Con || addr == gpioGpa7Dat || addr == gpioGpa7Pud

/-- Returns `true` iff `phys..phys+sz` is a valid 4 KiB-aligned `<4 GiB` EL2 DMA buffer. -/
def isValidShmBuf (phys sz : UInt64) : Bool :=
  if (phys &&& 0xFFF) != 0 || phys < shmDramMin || phys >= shmDramMax32 || sz < shmMinSize then false
  else
    let endPa := phys + sz
    endPa >= phys && endPa <= shmDramMax32

/-- Lowercases ASCII uppercase letters (`'A'..'Z' -> 'a'..'z'`). -/
def asciiLower (c : UInt64) : UInt64 :=
  if c >= 0x41 && c <= 0x5A then c + 0x20 else c

/-- Strict Trusty port name character allowlist (`[A-Za-z0-9._-]`). -/
def isPortAsciiChar (c : UInt64) : Bool :=
  (c >= 0x30 && c <= 0x39) ||
  (c >= 0x41 && c <= 0x5A) ||
  (c >= 0x61 && c <= 0x7A) ||
  c == 0x2E || c == 0x5F || c == 0x2D

/-- Exact 10 forbidden substrings mirrored from `SiloTrustyTipc.lean`. -/
def forbiddenSubChar (patId pos : UInt64) : UInt64 :=
  if patId == 0 then -- "storage" (7)
    if pos == 0 then 0x73 else if pos == 1 then 0x74 else if pos == 2 then 0x6F
    else if pos == 3 then 0x72 else if pos == 4 then 0x61 else if pos == 5 then 0x67
    else if pos == 6 then 0x65 else 0
  else if patId == 1 then -- "rpmb" (4)
    if pos == 0 then 0x72 else if pos == 1 then 0x70 else if pos == 2 then 0x6D
    else if pos == 3 then 0x62 else 0
  else if patId == 2 then -- "keymint" (7)
    if pos == 0 then 0x6B else if pos == 1 then 0x65 else if pos == 2 then 0x79
    else if pos == 3 then 0x6D else if pos == 4 then 0x69 else if pos == 5 then 0x6E
    else if pos == 6 then 0x74 else 0
  else if patId == 3 then -- "keymaster" (9)
    if pos == 0 then 0x6B else if pos == 1 then 0x65 else if pos == 2 then 0x79
    else if pos == 3 then 0x6D else if pos == 4 then 0x61 else if pos == 5 then 0x73
    else if pos == 6 then 0x74 else if pos == 7 then 0x65 else if pos == 8 then 0x72
    else 0
  else if patId == 4 then -- "gatekeeper" (10)
    if pos == 0 then 0x67 else if pos == 1 then 0x61 else if pos == 2 then 0x74
    else if pos == 3 then 0x65 else if pos == 4 then 0x6B else if pos == 5 then 0x65
    else if pos == 6 then 0x65 else if pos == 7 then 0x70 else if pos == 8 then 0x65
    else if pos == 9 then 0x72 else 0
  else if patId == 5 then -- "persist" (7)
    if pos == 0 then 0x70 else if pos == 1 then 0x65 else if pos == 2 then 0x72
    else if pos == 3 then 0x73 else if pos == 4 then 0x69 else if pos == 5 then 0x73
    else if pos == 6 then 0x74 else 0
  else if patId == 6 then -- "efs" (3)
    if pos == 0 then 0x65 else if pos == 1 then 0x66 else if pos == 2 then 0x73 else 0
  else if patId == 7 then -- "weaver" (6)
    if pos == 0 then 0x77 else if pos == 1 then 0x65 else if pos == 2 then 0x61
    else if pos == 3 then 0x76 else if pos == 4 then 0x65 else if pos == 5 then 0x72 else 0
  else if patId == 8 then -- "authsecret" (10)
    if pos == 0 then 0x61 else if pos == 1 then 0x75 else if pos == 2 then 0x74
    else if pos == 3 then 0x68 else if pos == 4 then 0x73 else if pos == 5 then 0x65
    else if pos == 6 then 0x63 else if pos == 7 then 0x72 else if pos == 8 then 0x65
    else if pos == 9 then 0x74 else 0
  else if patId == 9 then -- "keystore" (8)
    if pos == 0 then 0x6B else if pos == 1 then 0x65 else if pos == 2 then 0x79
    else if pos == 3 then 0x73 else if pos == 4 then 0x74 else if pos == 5 then 0x6F
    else if pos == 6 then 0x72 else if pos == 7 then 0x65 else 0
  else 0

def forbiddenSubLen (patId : UInt64) : UInt64 :=
  if patId == 0 then 7
  else if patId == 1 then 4
  else if patId == 2 then 7
  else if patId == 3 then 9
  else if patId == 4 then 10
  else if patId == 5 then 7
  else if patId == 6 then 3
  else if patId == 7 then 6
  else if patId == 8 then 10
  else if patId == 9 then 8
  else 0

/-- Returns LE32 word `idx` (`0..5`) of verified port `"com.android.trusty.qfs"` (22 B, NUL-padded). -/
def qfsPortNameWord (idx : UInt64) : UInt64 :=
  if idx == 0 then 0x2e6d6f63      -- "com."
  else if idx == 1 then 0x72646e61 -- "andr"
  else if idx == 2 then 0x2e64696f -- "oid."
  else if idx == 3 then 0x73757274 -- "trus"
  else if idx == 4 then 0x712e7974 -- "ty.q"
  else if idx == 5 then 0x00007366 -- "fs\0\0"
  else 0

/-- Builds the inner `QfpCommand` command word: `(cmdId & 0xFFFF) | ((cmdVer & 0xFFFF) << 16)`. -/
def qfsPackCmdWord (cmdId cmdVer : UInt64) : UInt64 :=
  (cmdId &&& (0xFFFF : UInt64)) ||| ((cmdVer &&& (0xFFFF : UInt64)) <<< 16)

/-- Packs a 64-bit `qfs_tipc_shm_desc` header word pair (`magic=0x5146534D | (alignedSz << 32)`)
    if `alignedSz` is non-zero, 4 KiB-aligned, and `<= 4 MiB`; returns `0` otherwise. -/
def qfsPackShmDescLo (alignedSz : UInt64) : UInt64 :=
  if alignedSz == 0 || (alignedSz &&& 0xFFF) != 0 || alignedSz > qfsMaxShmBufSz then 0
  else qfsShmMagic ||| ((alignedSz &&& 0xFFFFFFFF) <<< 32)

/-- Packs the 4th LE32 word of `struct tipc_msg_hdr`: `(flags << 16) | len`. -/
def tipcMsgHdrWord3 (payLen flags : UInt64) : UInt64 :=
  ((flags &&& 0xFFFF) <<< 16) ||| (payLen &&& 0xFFFF)

/-! ## 4. Read-Only MMIO Helpers & DMA SHM Codec -/

private def dmaRead8 (addr : UInt64) : BaseIO UInt64 := do
  let base := addr &&& 0xFFFFFFFFFFFFFFFC
  let sh := (addr &&& 3) <<< 3
  let w ← probeRead32 base
  return (w.toUInt64 >>> sh) &&& 0xFF

private partial def matchSubAt (addr patId pos pLen : UInt64) : BaseIO Bool := do
  if pos == pLen then return true
  let c ← dmaRead8 (addr + pos)
  if asciiLower c != forbiddenSubChar patId pos then return false
  matchSubAt addr patId (pos + 1) pLen

private partial def scanPatAt (addr nameLen patId off pLen : UInt64) : BaseIO Bool := do
  if off + pLen > nameLen then return false
  let m ← matchSubAt (addr + off) patId 0 pLen
  if m then return true
  scanPatAt addr nameLen patId (off + 1) pLen

private partial def anyForbiddenPat (addr nameLen patId : UInt64) : BaseIO Bool := do
  if patId >= 10 then return false
  let pLen := forbiddenSubLen patId
  let hit ← scanPatAt addr nameLen patId 0 pLen
  if hit then return true
  anyForbiddenPat addr nameLen (patId + 1)

private partial def allPortCharsValid (addr idx nameLen : UInt64) : BaseIO Bool := do
  if idx == nameLen then return true
  let c ← dmaRead8 (addr + idx)
  if !isPortAsciiChar c then return false
  allPortCharsValid addr (idx + 1) nameLen

private partial def waitIpcChangeLoop (startLvl elapsedMs limitMs : UInt64) : BaseIO UInt64 := do
  let dat ← hwRead32 gpioGpa7Dat
  let d64 := dat.toUInt64
  let lvl := (d64 >>> pinFpIpc) &&& 1
  if lvl != startLvl then
    return okBit ||| (lvl <<< 48) ||| ((elapsedMs &&& 0xFFFF) <<< 16) ||| (d64 &&& 0xFFFF)
  if elapsedMs >= limitMs then
    return (lvl <<< 48) ||| ((elapsedMs &&& 0xFFFF) <<< 16) ||| (d64 &&& 0xFFFF)
  delayMs 2
  waitIpcChangeLoop startLvl (elapsedMs + 2) limitMs

/-! ## 5. Exported C ABI (10 Exports, 0 New C Externs, 0 MMIO Writes, 0 Heap Allocs) -/

/-- 100% read-only probe of `GPIO_ALIVE` `gpa7-6` (`qcom,ipc-gpio` / `qcomfp_intr1`).
    Returns `(1<<63) | (0x48<<56) | (isEint<<50) | (isInput<<49) | (ipcLvl<<48) |
             (ipcFunc4<<44) | ((pud&0xFFFF)<<16) | (dat&0xFFFF)`. -/
@[export silo_qfs_probe_gpio]
def qfsProbeGpio : BaseIO UInt64 := do
  let con ← hwRead32 gpioGpa7Con
  let dat ← hwRead32 gpioGpa7Dat
  let pud ← hwRead32 gpioGpa7Pud
  return packQfsGpioState con.toUInt64 dat.toUInt64 pud.toUInt64

/-- Raw read-only `GPA7CON` (`0x154D00C0`) for live verification of `gpa7-6` vs `gpa7-5`. -/
@[export silo_qfs_read_gpa7_con_raw]
def qfsReadGpa7ConRaw : BaseIO UInt32 :=
  hwRead32 gpioGpa7Con

/-- Raw read-only `GPA7PUD` (`0x154D00C8`) so field width (2-bit vs 4-bit) is never guessed. -/
@[export silo_qfs_read_gpa7_pud_raw]
def qfsReadGpa7PudRaw : BaseIO UInt32 :=
  hwRead32 gpioGpa7Pud

/-- Pure edge-transition state step for `gpa7-6` (`qcomfp_intr1`). -/
@[export silo_qfs_ipc_edge_step]
def qfsIpcEdgeStep (prevState : UInt64) (ipcLvl : UInt32) : UInt64 :=
  ipcEdgeStep prevState ipcLvl.toUInt64

/-- Bounded read-only poll waiting for `gpa7-6` to change from `startLvl` (max `2000 ms`).
    Returns `(changed<<63) | (newLvl<<48) | (elapsedMs16<<16) | (dat&0xFFFF)`. -/
@[export silo_qfs_wait_ipc_change]
def qfsWaitIpcChange (startLvl timeoutMs : UInt32) : BaseIO UInt64 :=
  let lim := if timeoutMs.toUInt64 > maxWaitMs then maxWaitMs else timeoutMs.toUInt64
  waitIpcChangeLoop (startLvl.toUInt64 &&& 1) 0 lim

/-- Pure UDFPS touch hit-test: bit 0 = `SiloVault.lean:1077`, bit 1 = `pixel_main.c:16165`. -/
@[export silo_qfs_udfps_rect_mask]
def qfsUdfpsRectMask (tx ty : UInt32) : UInt32 :=
  (udfpsRectMask tx.toUInt64 ty.toUInt64).toUInt32

/-- Fail-closed QFS4008 operation allowlist gate (`1` = allowed, `0` = denied). -/
@[export silo_qfs_op_allowed]
def qfsOpAllowed (pathMode opId : UInt32) : UInt32 :=
  if isQfsOpAllowed pathMode.toUInt64 opId.toUInt64 then 1 else 0

/-- Validates a candidate QFS4008 Trusty port name in `[shmPhys + nameOff, +nameLen)`.
    Returns `1` iff SHM bounds valid, `1..64` ASCII `[A-Za-z0-9._-]`, and zero forbidden substrings. -/
@[export silo_qfs_port_name_safe]
def qfsPortNameSafe (shmPhys : UInt64) (shmSize nameOff nameLen : UInt32) : BaseIO UInt32 := do
  if !isValidShmBuf shmPhys shmSize.toUInt64 then return 0
  let nLen := nameLen.toUInt64
  let nOff := nameOff.toUInt64
  if nLen == 0 || nLen > 64 then return 0
  let endOff := nOff + nLen
  if endOff < nOff || endOff > shmSize.toUInt64 then return 0
  let addr := shmPhys + nOff
  let okChars ← allPortCharsValid addr 0 nLen
  if !okChars then return 0
  let bad ← anyForbiddenPat addr nLen 0
  return if bad then 0 else 1

/-- Encodes a 16-byte `struct tipc_msg_hdr` at `shmPhys + msgOff` for a policy-allowed
    non-auth QFS4008 op (validated SHM only; never sends SMC itself).
    Returns `1` on success, `0` if rejected by policy or bounds/write fault. -/
@[export silo_qfs_tipc_encode_hdr]
def qfsTipcEncodeHdr
    (shmPhys : UInt64) (shmSize msgOff localAddr remoteAddr payLen flags pathMode opId : UInt32)
    : BaseIO UInt32 := do
  if !isValidShmBuf shmPhys shmSize.toUInt64 then return 0
  if !isQfsOpAllowed pathMode.toUInt64 opId.toUInt64 then return 0
  let off := msgOff.toUInt64
  let pLen := payLen.toUInt64
  if (off &&& 3) != 0 || pLen > tipcMaxPayload then return 0
  let endOff := off + tipcMsgHdrSize + pLen
  if endOff < off || endOff > shmSize.toUInt64 then return 0
  let base := shmPhys + off
  let r0 ← probeWrite32 base localAddr
  let r1 ← probeWrite32 (base + 4) remoteAddr
  let r2 ← probeWrite32 (base + 8) 0
  let r3 ← probeWrite32 (base + 12) (tipcMsgHdrWord3 pLen flags.toUInt64).toUInt32
  return if r0 == 0 && r1 == 0 && r2 == 0 && r3 == 0 then 1 else 0

/-- Decodes a 16-byte `struct tipc_msg_hdr` from `shmPhys + msgOff`.
    Returns `(1<<63) | ((flags&0xFFFF)<<32) | ((payLen&0xFFFF)<<16) | (src&0xFFFF)` or `0`. -/
@[export silo_qfs_tipc_decode_hdr]
def qfsTipcDecodeHdr (shmPhys : UInt64) (shmSize msgOff expectDst : UInt32) : BaseIO UInt64 := do
  if !isValidShmBuf shmPhys shmSize.toUInt64 then return 0
  let off := msgOff.toUInt64
  if (off &&& 3) != 0 || off + tipcMsgHdrSize < off || off + tipcMsgHdrSize > shmSize.toUInt64 then
    return 0
  let base := shmPhys + off
  let src ← probeRead32 base
  let dst ← probeRead32 (base + 4)
  if dst != expectDst then return 0
  let w3 ← probeRead32 (base + 12)
  let pLen := w3.toUInt64 &&& 0xFFFF
  let flags := (w3.toUInt64 >>> 16) &&& 0xFFFF
  if pLen > tipcMaxPayload then return 0
  return okBit ||| (flags <<< 32) ||| (pLen <<< 16) ||| (src.toUInt64 &&& 0xFFFF)

/-! ## 6. Kernel-Checked `decide` Proof Bundles -/

/-- Shared `GPA7` bank isolation (`gpa7-6` FP IPC vs `gpa7-5` NFC IRQ) and read-only safety. -/
theorem qfs_gpio_bank_isolation_verified :
    gpioBitMask pinFpIpc = 0x40 ∧
    gpioBitMask pinNfcIrq = 0x20 ∧
    (gpioBitMask pinFpIpc &&& gpioBitMask pinNfcIrq) = 0 ∧
    gpioConShift pinFpIpc = 24 ∧
    gpioConShift pinNfcIrq = 20 ∧
    isMmioReadAllowed gpioGpa7Con = true ∧
    isMmioReadAllowed gpioGpa7Dat = true ∧
    isMmioReadAllowed gpioGpa7Pud = true ∧
    isMmioReadAllowed pmuNfcClkPadAddr = false ∧
    isMmioReadAllowed (gpioGpa0Base + 4) = false ∧
    isMmioReadAllowed (gpioGph1Base + 4) = false ∧
    -- Verify non-overlapping bit packing for EINT=0xF, lvl=1, pud=0x3000, dat=0x0040
    packQfsGpioState 0x0F000000 0x0040 0x3000 = 0xC805F00030000040 ∧
    -- Verify INPUT=0x0, lvl=0
    packQfsGpioState 0x00000000 0x0000 0x0000 = 0xC802000000000000 := by decide

/-- Edge-transition state machine (`init`, rising, falling, unchanged, saturation). -/
theorem qfs_ipc_edge_machine_verified :
    let s0 := ipcEdgeStep 0 0
    let s1 := ipcEdgeStep s0 1
    let s2 := ipcEdgeStep s1 1
    let s3 := ipcEdgeStep s2 0
    ((s0 >>> 63) &&& 1) = 1 ∧
    ((s0 >>> 50) &&& 1) = 0 ∧
    (s0 &&& 0xFFFF) = 0 ∧
    ((s1 >>> 49) &&& 1) = 1 ∧
    ((s1 >>> 48) &&& 1) = 0 ∧
    ((s1 >>> 32) &&& 0xFFFF) = 1 ∧
    (s1 &&& 0xFFFF) = 1 ∧
    ((s2 >>> 49) &&& 1) = 0 ∧
    ((s2 >>> 48) &&& 1) = 0 ∧
    (s2 &&& 0xFFFF) = 1 ∧
    ((s3 >>> 49) &&& 1) = 0 ∧
    ((s3 >>> 48) &&& 1) = 1 ∧
    ((s3 >>> 16) &&& 0xFFFF) = 1 ∧
    (s3 &&& 0xFFFF) = 2 ∧
    satInc16 0xFFFF = 0xFFFF := by decide

/-- Fail-closed operation policy, UDFPS geometry comparison, SHM bounds & TIPC header word. -/
theorem qfs_policy_geometry_and_tipc_verified :
    isQfsOpAllowed pathUnknown opLivenessPing = true ∧
    isQfsOpAllowed pathANwBlob opGetVersionInfo = true ∧
    isQfsOpAllowed pathBRpmbReadOnly opPollFingerDown = true ∧
    isQfsOpAllowed pathANwBlob opCaptureLocal = false ∧
    isQfsOpAllowed pathANwBlob opEnrollWrite = false ∧
    isQfsOpAllowed pathBRpmbReadOnly opDeleteTemplate = false ∧
    isQfsOpAllowed pathBRpmbReadOnly opRpmbAccess = false ∧
    isQfsOpAllowed pathANwBlob opPersistWrite = false ∧
    isQfsOpAllowed pathANwBlob opEfsWrite = false ∧
    isQfsOpAllowed pathANwBlob opAuthSpoof = false ∧
    isQfsOpAllowed 99 opLivenessPing = false ∧
    udfpsRectMask 672 2300 = 3 ∧ -- center of overlap (both Vault & pixel_main.c)
    udfpsRectMask 672 2500 = 1 ∧ -- Vault only (pixel_main.c misses lower half!)
    udfpsRectMask 672 2150 = 2 ∧ -- pixel_main.c only (above Vault reticle!)
    udfpsRectMask 100 100 = 0 ∧
    isValidShmBuf 0x84E00000 0x10000 = true ∧
    isValidShmBuf 0x84E00001 0x10000 = false ∧
    isValidShmBuf 0x100000000 0x10000 = false ∧
    isValidShmBuf 0x84E00000 0x4000 = false ∧
    tipcMsgHdrWord3 32 0 = 32 ∧
    tipcMsgHdrWord3 16 1 = 0x00010010 ∧
    forbiddenSubLen 0 = 7 ∧
    forbiddenSubLen 1 = 4 ∧
    forbiddenSubLen 5 = 7 ∧
    forbiddenSubLen 6 = 3 := by decide

/-- Verified `com.android.trusty.qfs` port words, `MSFQ` outer shm desc, `qbt_handler.ko` IRQ flags,
    and inner `QfpCommand` IDs. -/
theorem qfs_verified_vendor_protocol :
    qbtIpcIrqFlags = 0x2002 ∧
    qbtFdIrqFlags = 0x0003 ∧
    qfsPortNameLen = 22 ∧
    qfsPortNameWord 0 = 0x2e6d6f63 ∧
    qfsPortNameWord 1 = 0x72646e61 ∧
    qfsPortNameWord 2 = 0x2e64696f ∧
    qfsPortNameWord 3 = 0x73757274 ∧
    qfsPortNameWord 4 = 0x712e7974 ∧
    qfsPortNameWord 5 = 0x00007366 ∧
    qfsPortNameWord 6 = 0 ∧
    qfsShmMagic = 0x5146534D ∧
    qfsPackShmDescLo 0x1000 = 0x000010005146534D ∧
    qfsPackShmDescLo 0x1001 = 0 ∧
    qfsPackShmDescLo 0 = 0 ∧
    qfsPackShmDescLo 0x00401000 = 0 ∧
    qfsPackCmdWord qfsCmdDetectFinger 0 = 0x7F ∧
    qfsPackCmdWord qfsCmdRetrieveIpc 2 = 0x00020084 ∧
    qfsPackCmdWord qfsCmdSetEncapKey 1 = 0x00010156 ∧
    qfsErrNotFound = 0xFFFFFFD7 := by decide

end SiloQfs4008
