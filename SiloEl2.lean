import Init.Data.CT

/-! # Silo EL2 — Pure Lean 4 Unikernel & Drivers on Tensor G4 (`komodo`)

Zero Linux. Compiles directly to freestanding ARM64 EL2 machine code via `lean4-secret` (`secret-v1`).
Includes:
  1. Manifest-checked MMIO boundary (`Hw.read32` / `Hw.write32`, matching `silo-os/Kernel/Hw.lean`).
  2. Kernel-proved Stage-2 memory isolation & SMC filter policies.
  3. `@[secret]` constant-time vault verification (`target("+nofp+nosimd")`, zeroed GPRs, `lean_wipe_free_ctor`).
  4. Pure Lean 4 Tensor G4 Watchdog driver (`watchdog_cl0@10060000`, `watchdog_cl1@10070000`).
  5. Pure Lean 4 Exynos HSI2C (`hsi2c@108D0000`) + Maxim `max77779fg@0x36` live Battery Fuel Gauge driver.
-/

namespace SiloEl2

/-! ## 1. Narrow Hardware Boundary (manifest-checked in C, zero pointers in Lean) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

@[extern "el2_uart_puts_tag"]
opaque logEvent (tag : UInt64) (a : UInt64) (b : UInt64) : BaseIO Unit

@[extern "el2_device_copy_word"]
opaque copyOutWord (offset : UInt64) : BaseIO UInt64

@[extern "el2_device_write_word"]
opaque writeReplyWord (offset : UInt64) (val : UInt64) : BaseIO Unit

/-! ## 2. Pure Lean 4 Tensor G4 Watchdog Driver (`s3c2410-wdt`) -/

def wdtCl0Base : UInt64 := 0x10060000
def wdtCl1Base : UInt64 := 0x10070000

/-- Disables and pets both Tensor G4 cluster watchdogs (`WTCON=0`, `WTCNT=0xFFFF`). -/
@[export silo_wdt_tame]
def wdtTame : BaseIO UInt64 := do
  let c0 ← hwRead32 wdtCl0Base
  let c1 ← hwRead32 wdtCl1Base
  -- Clear ENABLE (bit 5) and RESET (bit 0), reload WTCNT (+0x08) & clear int (+0x0C)
  hwWrite32 (wdtCl0Base + 0x00) (c0 &&& 0xFFFFFFDE)
  hwWrite32 (wdtCl0Base + 0x08) 0x0000FFFF
  hwWrite32 (wdtCl0Base + 0x0C) 1
  hwWrite32 (wdtCl1Base + 0x00) (c1 &&& 0xFFFFFFDE)
  hwWrite32 (wdtCl1Base + 0x08) 0x0000FFFF
  hwWrite32 (wdtCl1Base + 0x0C) 1
  return ((c1.toUInt64 <<< 32) ||| c0.toUInt64)

/-! ## 3. Pure Lean 4 Exynos HSI2C (`hsi2c@108D0000`) + `max77779fg@0x36` Fuel Gauge Driver -/

def hsi2cBase : UInt64 := 0x108D0000
def fgSlaveAddr : UInt32 := 0x36

private partial def pollTransDone (fuel : UInt32) : BaseIO UInt32 := do
  if fuel == 0 then return 0
  let st ← hwRead32 (hsi2cBase + 0x24) -- HSI2C_INT_STATUS
  -- Bit 7 = TRANS_DONE, bits 8..11 = errors (ABORT/NO_DEV_ACK/NO_DEV/TIMEOUT)
  if (st &&& 0x0F80) != 0 then
    hwWrite32 (hsi2cBase + 0x24) st
    return st
  else
    pollTransDone (fuel - 1)

private partial def pollRxByte (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let fs ← hwRead32 (hsi2cBase + 0x30) -- HSI2C_FIFO_STATUS
  if (fs &&& ((1 : UInt32) <<< 24)) == 0 then -- RX_FIFO_EMPTY == 0
    let b ← hwRead32 (hsi2cBase + 0x38) -- HSI2C_RX_DATA
    return ((1 : UInt64) <<< 8) ||| (b &&& 0xFF).toUInt64
  else
    pollRxByte (fuel - 1)

private partial def drainRxFifo (fuel : UInt32) : BaseIO Unit := do
  if fuel == 0 then return ()
  let fs ← hwRead32 (hsi2cBase + 0x30)
  if (fs &&& ((1 : UInt32) <<< 24)) == 0 then
    let _ ← hwRead32 (hsi2cBase + 0x38)
    drainRxFifo (fuel - 1)
  else
    return ()

/-- Reads a 16-bit little-endian register from Maxim `max77779fg` (`0x36`) on `hsi2c@108D0000`.
    Returns `(1 <<< 32) | val16` on success, or `errStatus` (top 32 bits = 0) on error. -/
@[export silo_fg_read16]
def fgRead16 (reg : UInt64) : BaseIO UInt64 := do
  -- Clear stale status & drain RX FIFO without resetting ABL's clock dividers
  let st0 ← hwRead32 (hsi2cBase + 0x24)
  hwWrite32 (hsi2cBase + 0x24) st0
  drainRxFifo 32

  -- Phase 1: Write 1-byte register index (no STOP -> repeated START)
  hwWrite32 (hsi2cBase + 0x70) (fgSlaveAddr <<< 10) -- HSI2C_SLV_ADDR_MAS(0x36)
  hwWrite32 (hsi2cBase + 0x04) 0x00010013           -- RXFIFO_EN | TXFIFO_EN | trig=1
  let ctl0 ← hwRead32 (hsi2cBase + 0x00)
  let ctlTx := (ctl0 &&& 0xFFFFFF3F) ||| 0x00000089 -- TXCHON(7) | MASTER(3) | FUNC_I2C(0)
  hwWrite32 (hsi2cBase + 0x00) ctlTx
  let conf0 ← hwRead32 (hsi2cBase + 0x40)
  hwWrite32 (hsi2cBase + 0x40) (conf0 ||| 0x80000000) -- AUTO_MODE(31)
  -- CRITICAL on Exynos HSI2C: INT_STATUS only latches bits enabled in INT_ENABLE!
  -- (Safe in polled mode because DAIF masks IRQs at the CPU.)
  hwWrite32 (hsi2cBase + 0x20) 0x0FC3               -- TRANS_DONE | errs | TRAILING | RX/TX
  hwWrite32 (hsi2cBase + 0x44) (0x80000000 ||| 1)   -- MASTER_RUN(31) | len=1 (no STOP)
  hwWrite32 (hsi2cBase + 0x34) (reg.toUInt32 &&& 0xFF)

  let stTx ← pollTransDone 200000
  if (stTx &&& 0x0080) == 0 then
    let ts ← hwRead32 (hsi2cBase + 0x50)
    hwWrite32 (hsi2cBase + 0x20) 0
    return (0x10000000 : UInt64) ||| ((ts.toUInt64 &&& 0xFFFF) <<< 16) ||| (stTx.toUInt64 &&& 0xFFFF)

  -- Phase 2: Read 2 bytes with STOP_AFTER_TRANS
  let ctlRx := (ctl0 &&& 0xFFFFFF3F) ||| 0x00000049 -- RXCHON(6) | MASTER(3) | FUNC_I2C(0)
  hwWrite32 (hsi2cBase + 0x00) ctlRx
  hwWrite32 (hsi2cBase + 0x44) (0x80030000 ||| 2)   -- MASTER_RUN(31) | STOP(17) | READ(16) | len=2

  let r0 ← pollRxByte 200000
  let r1 ← pollRxByte 200000
  let _ ← pollTransDone 200000
  hwWrite32 (hsi2cBase + 0x20) 0
  if (r0 >>> 8) == 1 && (r1 >>> 8) == 1 then
    let lo := r0 &&& 0xFF
    let hi := r1 &&& 0xFF
    let val16 : UInt64 := (hi <<< 8) ||| lo
    return ((1 : UInt64) <<< 32) ||| val16
  else
    let ts ← hwRead32 (hsi2cBase + 0x50)
    return (0x20000000 : UInt64) ||| (ts.toUInt64 &&& 0xFFFF)

/-! ## 4. Stage-2 Memory Partitioning Policy (relative 2 MiB blocks from runtime `arena_base`) -/

def permUnmapped : UInt64 := 0
def permSharedRwNx : UInt64 := 1
def permGuestRwx : UInt64 := 2

@[export silo_stage2_policy]
def stage2Policy (blockIdx : UInt64) : UInt64 :=
  if blockIdx < 8 then permUnmapped
  else if blockIdx == 16 then permSharedRwNx
  else if blockIdx >= 24 && blockIdx < 48 then permGuestRwx
  else permUnmapped

theorem silo_ram_never_mapped (b : UInt64) (h : b < 8) : stage2Policy b = permUnmapped := by
  simp [stage2Policy, h]

theorem shared_region_is_rwnx : stage2Policy 16 = permSharedRwNx := by
  decide

/-- Pixel-specific Stage-2 policy placing EL1's 32 MiB cage at `+0x0C00_0000..+0x0DFF_FFFF`
    (blocks `96..111`), completely disjoint from EL2, Wi-Fi/Modem/Camera/Trusty DMA,
    OLED backbuffers, ABL initrd/FDT, and AoC/xHCI reservations. -/
@[export silo_pixel_stage2_policy]
def pixelStage2Policy (blockIdx : UInt64) : UInt64 :=
  if blockIdx == 16 then permSharedRwNx
  else if blockIdx >= 96 && blockIdx < 112 then permGuestRwx
  else permUnmapped

theorem pixel_el2_and_dma_never_mapped :
    pixelStage2Policy 0 = permUnmapped ∧
    pixelStage2Policy 15 = permUnmapped ∧
    pixelStage2Policy 32 = permUnmapped ∧
    pixelStage2Policy 33 = permUnmapped ∧
    pixelStage2Policy 35 = permUnmapped ∧
    pixelStage2Policy 39 = permUnmapped ∧
    pixelStage2Policy 40 = permUnmapped ∧
    pixelStage2Policy 48 = permUnmapped ∧
    pixelStage2Policy 64 = permUnmapped ∧
    pixelStage2Policy 80 = permUnmapped ∧
    pixelStage2Policy 95 = permUnmapped ∧
    pixelStage2Policy 112 = permUnmapped ∧
    pixelStage2Policy 160 = permUnmapped := by
  decide

theorem pixel_shared_and_guest_verified :
    pixelStage2Policy 16 = permSharedRwNx ∧
    pixelStage2Policy 96 = permGuestRwx ∧
    pixelStage2Policy 111 = permGuestRwx := by
  decide

/-! ## 5. SMC / PSCI Filter Policy -/

def psciVersion : UInt64 := 0x84000000
def psciSystemOff : UInt64 := 0x84000008

@[export silo_filter_smc]
def filterSmc (fid : UInt64) : UInt64 :=
  if fid == psciVersion || fid == psciSystemOff then 1 else 0

theorem vendor_smc_blocked : filterSmc 0xC2000001 = 0 := by
  decide

/-! ## 6. `@[secret]` Constant-Time Vault Key Check -/

@[secret]
structure VaultKey where
  w0 : UInt64
  w1 : UInt64
  w2 : UInt64
  w3 : UInt64

@[secret]
def VaultKey.ctEq (a b : @& VaultKey) : UInt64 :=
  let d := (a.w0 ^^^ b.w0) ||| (a.w1 ^^^ b.w1) ||| (a.w2 ^^^ b.w2) ||| (a.w3 ^^^ b.w3)
  declassify% "vault pin verification verdict" (CT.isZero64 d)

@[secret]
def checkPinWords (w0 w1 w2 w3 : UInt64) : UInt64 :=
  let expected : @* VaultKey := ⟨0x53494C4F5F4B4559, 0x323032365F454C32, 0x41524D36345F5049, 0x58454C5F50524F21⟩
  let entered  : @* VaultKey := ⟨w0, w1, w2, w3⟩
  VaultKey.ctEq entered expected

@[export silo_verify_pin]
def verifyPin (w0 w1 w2 w3 : UInt64) : UInt64 :=
  checkPinWords w0 w1 w2 w3

/-! ## 7. HVC Doorbell IPC Dispatcher -/

@[export silo_handle_hvc]
def handleHvc (op arg0 arg1 arg2 : UInt64) : BaseIO UInt64 := do
  if op == 0 then
    logEvent (100 + arg0) arg1 arg2
    return 0
  else if op == 1 then
    let magic ← copyOutWord 0
    let sender ← copyOutWord 8
    logEvent 1 magic arg0
    if magic == 0x534D535F45564E54 && arg0 > 0 && arg0 <= 160 then
      writeReplyWord 64 0x41434B5F42454550
      logEvent 11 sender arg0
      return 1
    else
      return 0
  else if op == 2 then
    let frameMagic ← copyOutWord 128
    let checksum ← copyOutWord 136
    logEvent 2 frameMagic arg2
    if frameMagic == 0x43414D5F46524D45 && arg0 > 0 && arg1 > 0 && arg2 <= 0x100000 then
      writeReplyWord 192 (checksum ^^^ 0x53494C4F)
      logEvent 22 arg0 arg1
      return 1
    else
      return 0
  else if op == 3 then
    let w0 ← copyOutWord 256
    let w1 ← copyOutWord 264
    let w2 ← copyOutWord 272
    let w3 ← copyOutWord 280
    let ok := verifyPin w0 w1 w2 w3
    logEvent 3 ok 0
    return ok
  else if op == 4 then
    logEvent 4 arg0 0
    return 0x51100000
  else
    logEvent 99 op 0
    return 0xFFFFFFFFFFFFFFFF

end SiloEl2
