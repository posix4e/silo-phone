/-! Pure Lean 4 Hardware Abstraction & Memory Primitives for Silo EL2. -/

namespace SiloEl2Core

namespace Hal

@[extern "el2_hal_rd8"]  opaque rd8  (pa : UInt64) : BaseIO UInt8
@[extern "el2_hal_rd16"] opaque rd16 (pa : UInt64) : BaseIO UInt16
@[extern "el2_hal_rd32"] opaque rd32 (pa : UInt64) : BaseIO UInt32
@[extern "el2_hal_rd64"] opaque rd64 (pa : UInt64) : BaseIO UInt64

@[extern "el2_hal_wr8"]  opaque wr8  (pa : UInt64) (v : UInt8)  : BaseIO Unit
@[extern "el2_hal_wr16"] opaque wr16 (pa : UInt64) (v : UInt16) : BaseIO Unit
@[extern "el2_hal_wr32"] opaque wr32 (pa : UInt64) (v : UInt32) : BaseIO Unit
@[extern "el2_hal_wr64"] opaque wr64 (pa : UInt64) (v : UInt64) : BaseIO Unit

@[extern "el2_hal_read_bytes"]  opaque readBytes  (pa : UInt64) (len : UInt32) : BaseIO ByteArray
@[extern "el2_hal_write_bytes"] opaque writeBytes (pa : UInt64) (ba : @& ByteArray) (off len : UInt32) : BaseIO Unit
@[extern "el2_hal_memzero"]     opaque memzero    (pa len : UInt64) : BaseIO Unit
@[extern "el2_hal_memmove"]     opaque memmove    (dst src len : UInt64) : BaseIO Unit

@[extern "el2_hal_mmu_l1_pa"]      opaque mmuL1Pa      : BaseIO UInt64
@[extern "el2_hal_mmu_l2_gb3_pa"]  opaque mmuL2Gb3Pa   : BaseIO UInt64
@[extern "el2_hal_s2_l1_pa"]       opaque s2L1Pa       : BaseIO UInt64
@[extern "el2_hal_s2_l2_pa"]       opaque s2L2Pa       : BaseIO UInt64
@[extern "el2_hal_ret_ctx_active"] opaque retCtxActive : BaseIO UInt64

@[extern "el2_hal_cntpct"]     opaque cntpct    : BaseIO UInt64
@[extern "el2_hal_cntfrq"]     opaque cntfrq    : BaseIO UInt64
@[extern "el2_hal_mmfr0"]      opaque mmfr0     : BaseIO UInt64
@[extern "el2_hal_current_el"] opaque currentEl : BaseIO UInt64
@[extern "el2_hal_cpu_id"]     opaque cpuId     : BaseIO UInt64
@[extern "el2_hal_dmb"]        opaque dmb       : BaseIO Unit
@[extern "el2_hal_ic_iallu"]   opaque icIallu   : BaseIO Unit
@[extern "el2_hal_enable_dit"] opaque enableDit : BaseIO UInt64

@[extern "el2_hal_dcache_clean"]   opaque dcacheClean   (pa sz : UInt64) : BaseIO Unit
@[extern "el2_hal_dcache_civac"]   opaque dcacheCivac   (pa sz : UInt64) : BaseIO Unit
@[extern "el2_hal_enable_mmu"]     opaque enableMmu     (l1 tcr : UInt64) : BaseIO Unit
@[extern "el2_hal_install_stage2"] opaque installStage2 (l1 vtcr : UInt64) : BaseIO Unit
@[extern "el2_hal_enter_el1"]      opaque enterEl1      (entry sp a0 a1 a2 a3 : UInt64) : BaseIO Unit
@[extern "el2_hal_call_el1"]       opaque callEl1       (entry sp a0 a1 a2 a3 : UInt64) : BaseIO UInt64
@[extern "el2_hal_return_el1"]     opaque returnEl1     (retVal : UInt64) : BaseIO Unit
@[extern "el2_hal_psci_off"]       opaque psciOff       : BaseIO Unit
@[extern "el2_hal_kexec_jump"]     opaque kexecJump     (src dst len fdt cleanLen : UInt64) : BaseIO Unit

def timeMs : BaseIO UInt64 := do
  let cnt ← cntpct
  let frq ← cntfrq
  return (cnt * 1000) / frq

def delayMs (ms : UInt64) : BaseIO Unit := do
  let frq ← cntfrq
  let start ← cntpct
  let ticks := (frq * ms) / 1000
  for _ in [:20000000] do
    let now ← cntpct
    if now - start >= ticks then return ()

def rdBe32 (pa : UInt64) : BaseIO UInt32 := do
  let b0 ← rd8 pa
  let b1 ← rd8 (pa + 1)
  let b2 ← rd8 (pa + 2)
  let b3 ← rd8 (pa + 3)
  return (b0.toUInt32 <<< 24) ||| (b1.toUInt32 <<< 16) ||| (b2.toUInt32 <<< 8) ||| b3.toUInt32

def rdBe64 (pa : UInt64) : BaseIO UInt64 := do
  let hi ← rdBe32 pa
  let lo ← rdBe32 (pa + 4)
  return (hi.toUInt64 <<< 32) ||| lo.toUInt64

def fnv1a64Mem (pa : UInt64) (len : Nat) : BaseIO UInt64 := do
  let mut h : UInt64 := 14695981039346656037
  let prime : UInt64 := 1099511628211
  for i in [:len] do
    let b ← rd8 (pa + i.toUInt64)
    h := (h ^^^ b.toUInt64) * prime
  return h

def fnv1a64Bytes (ba : ByteArray) (len : Nat := ba.size) : UInt64 := Id.run do
  let n := if len < ba.size then len else ba.size
  let mut h : UInt64 := 14695981039346656037
  let prime : UInt64 := 1099511628211
  for i in [:n] do
    h := (h ^^^ (ba.get! i).toUInt64) * prime
  return h

def baRd16Le (b : ByteArray) (off : Nat) : UInt16 :=
  (b.get! off).toUInt16 ||| ((b.get! (off + 1)).toUInt16 <<< 8)

def baRd32Le (b : ByteArray) (off : Nat) : UInt32 :=
  (b.get! off).toUInt32 |||
  ((b.get! (off + 1)).toUInt32 <<< 8) |||
  ((b.get! (off + 2)).toUInt32 <<< 16) |||
  ((b.get! (off + 3)).toUInt32 <<< 24)

def baRd64Le (b : ByteArray) (off : Nat) : UInt64 :=
  (baRd32Le b off).toUInt64 ||| ((baRd32Le b (off + 4)).toUInt64 <<< 32)

def baRd16Be (b : ByteArray) (off : Nat) : UInt16 :=
  ((b.get! off).toUInt16 <<< 8) ||| (b.get! (off + 1)).toUInt16

def baRd32Be (b : ByteArray) (off : Nat) : UInt32 :=
  ((b.get! off).toUInt32 <<< 24) |||
  ((b.get! (off + 1)).toUInt32 <<< 16) |||
  ((b.get! (off + 2)).toUInt32 <<< 8) |||
  (b.get! (off + 3)).toUInt32

def wr16LeMem (pa : UInt64) (v : UInt16) : BaseIO Unit := do
  wr8 pa (v.toUInt8)
  wr8 (pa + 1) ((v >>> 8).toUInt8)

def wr32LeMem (pa : UInt64) (v : UInt32) : BaseIO Unit := do
  wr8 pa v.toUInt8
  wr8 (pa + 1) ((v >>> 8).toUInt8)
  wr8 (pa + 2) ((v >>> 16).toUInt8)
  wr8 (pa + 3) ((v >>> 24).toUInt8)

def wr64LeMem (pa : UInt64) (v : UInt64) : BaseIO Unit := do
  wr32LeMem pa v.toUInt32
  wr32LeMem (pa + 4) ((v >>> 32).toUInt32)

def rd16LeMem (pa : UInt64) : BaseIO UInt16 := do
  let b0 ← rd8 pa
  let b1 ← rd8 (pa + 1)
  return b0.toUInt16 ||| (b1.toUInt16 <<< 8)

def rd32LeMem (pa : UInt64) : BaseIO UInt32 := do
  let b0 ← rd8 pa
  let b1 ← rd8 (pa + 1)
  let b2 ← rd8 (pa + 2)
  let b3 ← rd8 (pa + 3)
  return b0.toUInt32 ||| (b1.toUInt32 <<< 8) ||| (b2.toUInt32 <<< 16) ||| (b3.toUInt32 <<< 24)

def rd64LeMem (pa : UInt64) : BaseIO UInt64 := do
  let lo ← rd32LeMem pa
  let hi ← rd32LeMem (pa + 4)
  return lo.toUInt64 ||| (hi.toUInt64 <<< 32)

def baPushBe16 (b : ByteArray) (v : UInt16) : ByteArray :=
  (b.push ((v >>> 8).toUInt8)).push v.toUInt8

def baPushBe32 (b : ByteArray) (v : UInt32) : ByteArray :=
  (((b.push ((v >>> 24).toUInt8)).push ((v >>> 16).toUInt8)).push ((v >>> 8).toUInt8)).push v.toUInt8

def baPushLe32 (b : ByteArray) (v : UInt32) : ByteArray :=
  (((b.push v.toUInt8).push ((v >>> 8).toUInt8)).push ((v >>> 16).toUInt8)).push ((v >>> 24).toUInt8)

def baPushLe64 (b : ByteArray) (v : UInt64) : ByteArray :=
  baPushLe32 (baPushLe32 b v.toUInt32) ((v >>> 32).toUInt32)

end Hal

end SiloEl2Core
