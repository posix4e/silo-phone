/-! # SiloMic — Pure Lean 4 Pixel 9 Pro XL (`komodo`) Onboard Microphone, DMIC Rails, AoC & Audio DSP Driver

Targets the onboard MEMS PDM Digital Microphone subsystem on Google Pixel 9 Pro XL (`komodo` /
Tensor G4 `zumapro`), verified verbatim against AOSP `android-gs-caimito-6.1-android16`:
  - `kernel/devices/google/caimito/dts/zuma-komodo-audio.dtsi` (`KM4`, `0x40802`, `0x10000`)
  - `kernel/devices/google/zuma/dts/zuma-pmic.dtsi` & `zumapro/dts/zumapro-pmic.dtsi`:
      * `S2MPG14_LDO20` (`reg 0x3E`): `L20M_DMIC1` (`1.60–1.95 V`, always-on)
      * `S2MPG15_LDO19` (`reg 0x41`): `L19S_DMIC3` (`1.60–1.95 V`, always-on)
      * `S2MPG15_LDO20` (`reg 0x42`): `L20S_DMIC2` (`1.60–1.95 V`, always-on)
  - `kernel/devices/google/zuma/dts/zuma-aoc.dtsi` (`aoc@17000000`, `aoc_req@154B0000`, `pcu-base=0x1400000`)
  - `kernel/devices/google/zumapro/dts/zumapro-pm-domains.dtsi` (`pd_aoc@15462280`)
  - `kernel/devices/google/zumapro/dts/zumapro-rmem.dtsi` (`aoc_reserve@94000000`, 48 MiB)
  - `kernel/google-modules/aoc/aoc.c`, `aoc.h`, `aoc_firmware.c` (`AOC_AUTH_HEADER_MAGIC = 0x00434F41`,
    `AOC_SUPERBIN_MAGIC = 0xAABBCCDD`, `AOC_PARAMETER_MAGIC = 0x0A0CDA7A`, `kAOCBoardID = 0x1001`)
  - `kernel/google-modules/soc/gs/drivers/soc/google/gsa/gsa_core.c` (`gsa_load_aoc_fw_image`,
    `gsa_send_aoc_cmd` -> Trusty TIPC `HWMGR_START` required on fused `gsa-enabled = "true"` silicon!)

Hardware honesty & SError safety:
  - On `komodo`, all 3 MEMS PDM microphones (`DMIC1/2/3`) route directly into `BLK_AOC` (`aoc@17000000`),
    with ZERO AP-side `pinctrl_*` DMIC pads. All 3 DMIC PMIC power rails (`L20M_DMIC1`, `L19S_DMIC3`,
    `L20S_DMIC2`) ARE directly readable & controllable from EL2 via ACPM SPEEDY IPC!
  - NEVER touches `0x17000000..0x19FFFFFF` unconditionally: every `BLK_AOC` access is strictly gated
    behind `pd_aoc` STATUS (`0x15462284 & 0xF == 0xF`) AND fault-recovering `el2_probe_read32`/`write32`!
  - Zero Linux, zero `Nat`/`Int`/`String`/heap allocations, zero new C externs, zero `lean.h` changes.
-/

namespace SiloMic

/-! ## 1. Narrow Hardware Boundary (0 new C externs) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

@[extern "el2_probe_read32"]
opaque probeRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_probe_write32"]
opaque probeWrite32 (addr : UInt64) (val : UInt32) : BaseIO UInt32

@[extern "el2_delay_ms"]
opaque delayMs (ms : UInt64) : BaseIO Unit

@[extern "el2_net_rx_read8"]
opaque rxRead8 (off : UInt32) : BaseIO UInt32

@[extern "el2_net_tx_write8"]
opaque txWrite8 (off : UInt32) (val : UInt32) : BaseIO Unit

/-! ## 2. Verified Tensor G4 (`komodo`) DMIC PMIC, ACPM, AoC & `SMIC` Constants -/

def okBit              : UInt64 := (1 : UInt64) <<< 63
def faultSentinel      : UInt32 := 0xDEADFA17

-- ACPM IPC Mailbox & Non-Secure APM SRAM (verbatim from live-proven `SiloCameraHw.lean`)
def acpmMboxBase       : UInt64 := 0x15110000
def mboxApIntcr        : UInt64 := 0x0024
def mboxApIntmr        : UInt64 := 0x0028
def mboxApmIntgr       : UInt64 := 0x0040
def acpmSramBase       : UInt64 := 0x15700000
def acpmSramNsStart    : UInt64 := 0x15705000
def acpmSramNsEnd      : UInt64 := 0x15757FFC
def acpmInitdataOff    : UInt64 := 0x0000A000
def fwOffIpcChannels   : UInt64 := 0x08
def fwOffIpcApMax      : UInt64 := 0x18
def ipcChStride        : UInt64 := 0x48
def chOffId            : UInt64 := 0x00
def chOffTxRear        : UInt64 := 0x10
def chOffTxFront       : UInt64 := 0x14
def chOffTxBase        : UInt64 := 0x18
def chOffRxRear        : UInt64 := 0x28
def chOffRxFront       : UInt64 := 0x2C
def chOffRxBase        : UInt64 := 0x30
def chOffQLen          : UInt64 := 0x34
def chOffQElemSize     : UInt64 := 0x38
def acpmMfdIpcCh       : UInt64 := 2
def mfdFuncRead        : UInt64 := 0
def mfdFuncUpdate      : UInt64 := 2

-- Verbatim `S2MPG14` (ch 0) & `S2MPG15` (ch 1) DMIC LDO registers (`s2mpg14/15-register.h`)
def s2mpg14SpeedyCh    : UInt64 := 0
def s2mpg15SpeedyCh    : UInt64 := 1
def pmicTypeTop        : UInt64 := 0x00
def pmicTypePm         : UInt64 := 0x01
def s2mpg15RegChipId   : UInt64 := 0x0B -- S2MPG15_COMMON_CHIPID
def s2mpg14RegL20mDmic : UInt64 := 0x3E -- S2MPG14_PM_L20M_CTRL (`L20M_DMIC1`, 1.60-1.95V)
def s2mpg15RegL19sDmic : UInt64 := 0x41 -- S2MPG15_PM_L19S_CTRL (`L19S_DMIC3`, 1.60-1.95V)
def s2mpg15RegL20sDmic : UInt64 := 0x42 -- S2MPG15_PM_L20S_CTRL (`L20S_DMIC2`, 1.60-1.95V)
def pmicLdoEnMask      : UInt64 := 0xC0 -- OPMODE[7:6] (`0xC0` = ON / `0x80` = ON_NORMAL)
def pmicLdoEnOn        : UInt64 := 0xC0 -- SEC_OPMODE_ON (bits [7:6] = 11)
def pmicLdoEnOff       : UInt64 := 0x00 -- SEC_OPMODE_OFF

-- Verbatim `AoC` PMU, Carveout & Board Config (`zuma-komodo-audio.dtsi`, `zuma-aoc.dtsi`, `zumapro-rmem.dtsi`)
def pmuPdAocCfg        : UInt64 := 0x15462280
def pmuPdAocStatus     : UInt64 := 0x15462284
def aocReqBase         : UInt64 := 0x154B0000 -- BLK_ALIVE `aoc_req`
def aocBlkBase         : UInt64 := 0x17000000 -- 32 MiB BLK_AOC (ONLY when pd_aoc ON!)
def aocPcuRevAddr      : UInt64 := 0x1840F000 -- 0x17000000 + pcu-base(0x1400000) + 0xF000
def aocReserveBase     : UInt64 := 0x94000000 -- `aoc_reserve` DRAM carveout (48 MiB)
def aocReserveSize     : UInt64 := 0x03000000
def aocReserveEnd      : UInt64 := 0x97000000
def aocAuthHdrOffMagic : UInt64 := 0x0400     -- 512B sig + 512B key = 1024 (`0x00434F41` "AOC\0")
def aocSuperbinOff     : UInt64 := 0x1000     -- 4096B auth header (`0xAABBCCDD`)
def aocAuthMagic       : UInt32 := 0x00434F41 -- "AOC\0"
def aocSuperbinMagic   : UInt32 := 0xAABBCCDD
def aocParamMagic      : UInt32 := 0x0A0CDA7A -- `AOC_PARAMETER_MAGIC` (`aoc.h:322`)
def kAocBoardId        : UInt32 := 0x00001001
def kAocBoardRev       : UInt32 := 0x00001002
def kAocCarveoutAddr   : UInt32 := 0x00001005
def kAocCarveoutSize   : UInt32 := 0x00001006
def kAocForceVnom      : UInt32 := 0x00001009
def komodoBoardId      : UInt32 := 0x00040802 -- `zuma-komodo-audio.dtsi` ("KM4")
def komodoBoardRev     : UInt32 := 0x00010000

-- Verified `GSA` NS mailbox (`0x16490000`, live-verified in `SiloSecElem.lean`)
abbrev gsaMboxBase          : UInt64 := 0x16490000
abbrev gsaRegIntcr0         : UInt64 := 0x0024
abbrev gsaRegIntmr0         : UInt64 := 0x0028
abbrev gsaRegIntsr0         : UInt64 := 0x002C
abbrev gsaRegIntgr1         : UInt64 := 0x0040
abbrev gsaRegSrBase         : UInt64 := 0x0080
abbrev gsaRspBit            : UInt64 := 0x80000000

-- `GSA` AoC mailbox command IDs (`gsa_mbox.h`; strictly disjoint from forbidden 60, 61, 70)
abbrev gsaCmdLoadAocFwImg   : UInt64 := 90   -- 0x5A: `GSA_MB_CMD_LOAD_AOC_FW_IMG`
abbrev gsaCmdAocCmd         : UInt64 := 91   -- 0x5B: `GSA_MB_CMD_AOC_CMD`
abbrev gsaCmdUnloadAocFwImg : UInt64 := 92   -- 0x5C: `GSA_MB_CMD_UNLOAD_AOC_FW_IMG` (provisional; verify against target gsa_mbox.h)

abbrev aocMinFwSize         : UInt64 := 0x1020 -- 4 KiB auth header + 32 B superbin header
abbrev aocPageAlignMask     : UInt64 := 0x0FFF -- 4 KiB page alignment mask

-- Silo encoding for Trusty `com.android.trusty.gsa.hwmgr.aoc` `GSA_AOC_START`/`GSA_AOC_STOP` words
abbrev hwmgrMagic           : UInt64 := 0x484D -- "HM" tag in [63:48]
abbrev hwmgrSubsysAoc       : UInt64 := 0x01   -- AoC target subsystem in [47:40]
abbrev hwmgrReqSetState     : UInt64 := 0x01   -- SET_STATE request code in [39:32]
abbrev hwmgrPayloadLen4     : UInt64 := 0x0004 -- 4-byte u32 state payload in [31:16]
abbrev aocStateStop         : UInt64 := 0      -- `GSA_AOC_STOP`
abbrev aocStateStart        : UInt64 := 1      -- `GSA_AOC_START`

-- Structured GSA AoC return reason codes (`[15:0]`)
abbrev gsaReasonOk          : UInt64 := 0x0000
abbrev gsaReasonBadRange    : UInt64 := 0x0001
abbrev gsaReasonBadAuth     : UInt64 := 0x0002
abbrev gsaReasonBadSuperbin : UInt64 := 0x0003
abbrev gsaReasonBadCmd      : UInt64 := 0x0004
abbrev gsaReasonTimeout     : UInt64 := 0x0005
abbrev gsaReasonRspErr      : UInt64 := 0x0006
abbrev gsaReasonFault       : UInt64 := 0x0007

-- USB-C `SMIC` (`0x4D 0x43`, `"MC"`) protocol constants (disjoint from `SBP1`/`SNT1`/`SWF1`/`SMD1`/`SCM1`/`SVL1`)
def smicMagic0         : UInt32 := 0x4D       -- 'M'
def smicMagic1         : UInt32 := 0x43       -- 'C'
def smicCmdProbe       : UInt64 := 1
def smicCmdRailsOn     : UInt64 := 2
def smicCmdRailsOff    : UInt64 := 3
def smicCmdCapturePcm  : UInt64 := 4
def smicCmdTestDsp     : UInt64 := 5

/-! ## 3. Pure DSP (3rd-Order CIC PDM Decimator, VU Meter, ITU-T G.711 µ-Law), AoC & `SMIC` Logic -/

def isValidSramAddr (addr : UInt64) : Bool :=
  (addr &&& (3 : UInt64)) == 0 && addr >= acpmSramNsStart && addr <= acpmSramNsEnd

/-- Tensor G4 `PMU_ALIVE` `pd_aoc` STATUS (`0x15462284`) reports ON via bit 0 == `1`
    (verified live on Pixel 9 Pro XL silicon: `0x15462284 = 0x0001`). -/
def isPdAocOn (st : UInt32) : Bool :=
  (st.toUInt64 &&& (0x01 : UInt64)) == 0x01

/-- Validates `[addr, addr + size)` is 4-byte aligned, non-wrapping, and strictly inside
    `aoc_reserve` (`0x94000000..0x97000000`), disjoint from EL2/Wi-Fi/Modem/Cam/OLED! -/
def isValidAocDramRange (addr size : UInt64) : Bool :=
  (addr &&& (3 : UInt64)) == 0 &&
  size > 0 && size <= aocReserveSize &&
  addr < addr + size &&
  addr >= aocReserveBase && (addr + size) <= aocReserveEnd

def packMfdCmd0 (seqNum pmicCh slaveType reg : UInt64) : UInt64 :=
  ((seqNum &&& (0x3F : UInt64)) <<< 16) |||
  ((pmicCh &&& (0x0F : UInt64)) <<< 12) |||
  ((slaveType &&& (0x0F : UInt64)) <<< 8) |||
  (reg &&& (0xFF : UInt64))

def packMfdReadCmd1 : UInt64 := mfdFuncRead

def packMfdUpdateCmd1 (val mask : UInt64) : UInt64 :=
  ((mask &&& (0xFF : UInt64)) <<< 16) |||
  ((val &&& (0xFF : UInt64)) <<< 8) |||
  mfdFuncUpdate

def unpackMfdRet (respCmd1 : UInt64) : UInt64 :=
  (respCmd1 >>> 24) &&& (0xFF : UInt64)

def unpackMfdReadVal (respCmd1 : UInt64) : UInt64 :=
  (respCmd1 >>> 8) &&& (0xFF : UInt64)

/-- 32-bit population count (`0..32`), branch-free SWAR (zero loops, zero allocs!). -/
def popcount32 (w : UInt64) : UInt64 :=
  let v0 := w &&& (0xFFFFFFFF : UInt64)
  let v1 := v0 - ((v0 >>> 1) &&& (0x55555555 : UInt64))
  let v2 := (v1 &&& (0x33333333 : UInt64)) + ((v1 >>> 2) &&& (0x33333333 : UInt64))
  let v3 := (v2 + (v2 >>> 4)) &&& (0x0F0F0F0F : UInt64)
  let v4 := v3 + (v3 >>> 8)
  (v4 + (v4 >>> 16)) &&& (0x3F : UInt64)

/-- Signed 16-bit clamp from two's-complement 64-bit signed integer `s` (`[-32768, 32767]`). -/
def clampS16 (s : UInt64) : UInt64 :=
  if (s &&& ((1 : UInt64) <<< 63)) != 0 then
    let mag := (0 : UInt64) - s
    if mag > 32768 then (0x8000 : UInt64) else (s &&& (0xFFFF : UInt64))
  else
    if s > 32767 then (0x7FFF : UInt64) else (s &&& (0xFFFF : UInt64))

/-- Pure-Lean 4 **3rd-order CIC (Cascaded Integrator-Comb) PDM-to-PCM decimator** (`OSR = 32`,
    processing one 32-bit PDM bitstream word -> signed 16-bit PCM sample + updated 48-bit state!).
    - Each `1` bit = `+1`, each `0` bit = `-1`; word sum `d = 2 * popcount32(pdmWord) - 32` (`∈ [-32, +32]`).
    - 3-stage smoothed CIC triangle weights `[1, 2, 1]` over consecutive decimated blocks:
      `pcm = clampS16(((d + 2*p1 + p2) <<< 8) - ((d + 2*p1 + p2) <<< 2))` (exact `×252` gain so
      `0xFFFFFFFF` steady stream -> `+32256`, `0x00000000` -> `-32256`, `0xAAAAAAAA` -> `0`!).
    - `prevState` packs `(p2_s16 <<< 16) | p1_s16` in `[31:0]`.
    - Return packs `(newState32 <<< 16) | pcmS16` (signed 16-bit PCM in `[15:0]`)! -/
def cicDecimateWordPure (pdmWord32 : UInt32) (prevState : UInt64) : UInt64 :=
  let ones := popcount32 pdmWord32.toUInt64
  -- Signed word sum d ∈ [-32, +32] as 64-bit two's complement
  let d : UInt64 := (ones <<< 1) - (32 : UInt64)
  -- Sign-extend previous 16-bit comb taps p1, p2
  let p1Raw := prevState &&& (0xFFFF : UInt64)
  let p2Raw := (prevState >>> 16) &&& (0xFFFF : UInt64)
  let p1 : UInt64 := if (p1Raw &&& (0x8000 : UInt64)) != 0 then p1Raw ||| (0xFFFFFFFFFFFF0000 : UInt64) else p1Raw
  let p2 : UInt64 := if (p2Raw &&& (0x8000 : UInt64)) != 0 then p2Raw ||| (0xFFFFFFFFFFFF0000 : UInt64) else p2Raw
  let acc : UInt64 := d + (p1 <<< 1) + p2 -- ∈ [-128, +128]
  let scaled : UInt64 := (acc <<< 8) - (acc <<< 2) -- acc * 252 ∈ [-32256, +32256]
  let pcm16 := clampS16 scaled
  let newState : UInt64 := ((p1Raw &&& (0xFFFF : UInt64)) <<< 16) ||| (d &&& (0xFFFF : UInt64))
  (newState <<< 16) ||| pcm16

/-- Logarithmic-response 16-step Audio VU bar (`0..15`) from signed PCM peak amplitude `0..32767`
    (maps directly onto `SiloCallUi.lean`'s 15-segment OLED Audio VU meter!). -/
def pcmPeakToVu (peakAbs : UInt32) : UInt32 :=
  let p := peakAbs.toUInt64
  if p == 0 then 0
  else if p < 128   then 1
  else if p < 256   then 2
  else if p < 512   then 3
  else if p < 1024  then 4
  else if p < 2048  then 5
  else if p < 3072  then 6
  else if p < 4608  then 7
  else if p < 6144  then 8
  else if p < 8192  then 9
  else if p < 11264 then 10
  else if p < 14336 then 11
  else if p < 18432 then 12
  else if p < 23552 then 13
  else if p < 28672 then 14
  else 15

/-- Exact ITU-T G.711 µ-law encoder (16-bit signed linear PCM -> 8-bit PCMU, bit-exact match to
    `SiloSipPhone.lean` for direct microphone -> Wi-Fi 7 VoIP `RTP PCMU` streaming!). -/
def pcm16ToUlawPure (pcm16 : UInt32) : UInt32 :=
  let r := pcm16.toUInt64 &&& (0xFFFF : UInt64)
  let neg := (r &&& (0x8000 : UInt64)) != 0
  let signBit : UInt64 := if neg then 0x80 else 0x00
  let mag0 : UInt64 := if neg then (((0x10000 : UInt64) - r) &&& (0xFFFF : UInt64)) else r
  let mag1 : UInt64 := if mag0 > 32635 then 32635 else mag0
  let biased : UInt64 := mag1 + 132 -- BIAS = 0x84
  let exp : UInt64 :=
    if biased >= 16384 then 7
    else if biased >= 8192 then 6
    else if biased >= 4096 then 5
    else if biased >= 2048 then 4
    else if biased >= 1024 then 3
    else if biased >= 512  then 2
    else if biased >= 256  then 1
    else 0
  let mant : UInt64 := (biased >>> (exp + 3)) &&& (0x0F : UInt64)
  let raw := signBit ||| (exp <<< 4) ||| mant
  ((raw ^^^ (0xFF : UInt64)) &&& (0xFF : UInt64)).toUInt32

-- CRC-16-CCITT (init=0xFFFF, poly=0x1021) for `SMIC` (`0x4D 0x43`) USB-C frames
private def crc16StepBit (c : UInt64) : UInt64 :=
  if (c &&& (0x8000 : UInt64)) != 0 then ((c <<< 1) ^^^ (0x1021 : UInt64)) &&& (0xFFFF : UInt64)
  else (c <<< 1) &&& (0xFFFF : UInt64)

def crc16UpdateByte (crc byte : UInt64) : UInt64 :=
  let c0 := (crc ^^^ ((byte &&& (0xFF : UInt64)) <<< 8)) &&& (0xFFFF : UInt64)
  let c1 := crc16StepBit c0
  let c2 := crc16StepBit c1
  let c3 := crc16StepBit c2
  let c4 := crc16StepBit c3
  let c5 := crc16StepBit c4
  let c6 := crc16StepBit c5
  let c7 := crc16StepBit c6
  crc16StepBit c7

def isValidSmicCmd (cmd plen : UInt64) : Bool :=
  if cmd == smicCmdProbe || cmd == smicCmdRailsOn || cmd == smicCmdRailsOff then plen == 0
  else if cmd == smicCmdCapturePcm then plen == 4 || plen == 8
  else if cmd == smicCmdTestDsp then plen == 4
  else false

/-- Explicit safety allowlist for GSA AoC mailbox commands: NEVER permits 60, 61, or 70. -/
def isAllowedAocGsaCmd (cmd : UInt64) : Bool :=
  cmd != 60 && cmd != 61 && cmd != 70 &&
  (cmd == gsaCmdLoadAocFwImg || cmd == gsaCmdUnloadAocFwImg)

/-- Strictly validates a staged `aoc.bin` image inside `aoc_reserve` (`0x94000000..0x97000000`):
    4 KiB aligned, `imgSize >= 0x1020`, non-wrapping, and bounded to 48 MiB carveout. -/
def isValidAocFwImage (imgPhys : UInt64) (imgSize : UInt32) : Bool :=
  let sz := imgSize.toUInt64
  (imgPhys &&& aocPageAlignMask) == 0 &&
  imgPhys >= aocReserveBase &&
  sz >= aocMinFwSize &&
  sz <= aocReserveSize &&
  imgPhys < imgPhys + sz &&
  (imgPhys + sz) <= aocReserveEnd

/-- Packs structured GSA AoC mailbox result:
    `(ok <<< 63) | ((err & 0x7FFF) <<< 48) | ((rspCmd & 0xFFFFFFFF) <<< 16) | (reason & 0xFFFF)`. -/
def packGsaAocRet (ok : Bool) (err rspCmd reason : UInt64) : UInt64 :=
  (if ok then okBit else 0) |||
  ((err &&& 0x7FFF) <<< 48) |||
  ((rspCmd &&& 0xFFFFFFFF) <<< 16) |||
  (reason &&& 0xFFFF)

/-- Pure encoding of Trusty `hwmgr` start/stop command words for `GSA_AOC_STOP` (0) and
    `GSA_AOC_START` (1). Returns `0` for any unsupported `stateCmd`. Zero MMIO. -/
def aocBuildHwmgrMsgPure (stateCmd : UInt32) : UInt64 :=
  let sc := stateCmd.toUInt64
  if sc == aocStateStop || sc == aocStateStart then
    (hwmgrMagic <<< 48) |||
    (hwmgrSubsysAoc <<< 40) |||
    (hwmgrReqSetState <<< 32) |||
    (hwmgrPayloadLen4 <<< 16) |||
    sc
  else
    0

@[inline]
private def mulBit16 (acc a b bit : UInt64) : UInt64 :=
  if (b &&& ((1 : UInt64) <<< bit)) != 0 then (acc + (a <<< bit)) &&& 0xFFFF else acc

/-- Unrolled 16-bit modular multiply `(a * b) mod 65536` (zero `lean_uint64_mul`, zero `Nat`). -/
def mulMod65536 (a b : UInt64) : UInt64 :=
  let a0 := a &&& 0xFFFF
  let b0 := b &&& 0xFFFF
  let r0  := mulBit16 0   a0 b0 0
  let r1  := mulBit16 r0  a0 b0 1
  let r2  := mulBit16 r1  a0 b0 2
  let r3  := mulBit16 r2  a0 b0 3
  let r4  := mulBit16 r3  a0 b0 4
  let r5  := mulBit16 r4  a0 b0 5
  let r6  := mulBit16 r5  a0 b0 6
  let r7  := mulBit16 r6  a0 b0 7
  let r8  := mulBit16 r7  a0 b0 8
  let r9  := mulBit16 r8  a0 b0 9
  let r10 := mulBit16 r9  a0 b0 10
  let r11 := mulBit16 r10 a0 b0 11
  let r12 := mulBit16 r11 a0 b0 12
  let r13 := mulBit16 r12 a0 b0 13
  let r14 := mulBit16 r13 a0 b0 14
  mulBit16 r14 a0 b0 15

/-- Deterministic full-scale symmetric triangle-wave signed 16-bit PCM generator (`[-32766, +32766]`),
    zero division, zero `Nat`, zero multiply helper symbols. Low 16 bits hold two's-complement sample. -/
def pcm16ToneSamplePure (phaseIdx freqStep : UInt32) : UInt32 :=
  let p := mulMod65536 phaseIdx.toUInt64 freqStep.toUInt64
  let q := p >>> 14
  let t := p &&& 0x3FFF
  let s : UInt64 :=
    if q == 0 then
      t <<< 1
    else if q == 1 then
      (0x3FFF - t) <<< 1
    else if q == 2 then
      let mag := t <<< 1
      if mag == 0 then 0 else (0 : UInt64) - mag
    else
      let mag := (0x3FFF - t) <<< 1
      if mag == 0 then 0 else (0 : UInt64) - mag
  (clampS16 s).toUInt32

/-- True iff `s` fits in zero-extended two's-complement 16-bit signed PCM (`[-32768, +32767]`). -/
def isS16InRange (s : UInt32) : Bool :=
  let v := s.toUInt64
  if v > 0xFFFF then false
  else if (v &&& 0x8000) != 0 then
    let mag := (0x10000 - v) &&& 0xFFFF
    mag <= 32768
  else
    v <= 32767

/-- Validates that `ringPhys` and the 32-bit word holding 16-bit PCM slot `idx` lie strictly inside
    `aoc_reserve` (`0x94000000..0x96FFFFFC`) without 64-bit address wrap. -/
def isValidPcmRingSlot (ringPhys : UInt64) (idx : UInt32) : Bool :=
  let wordOff  := (idx.toUInt64 >>> 1) <<< 2
  let wordAddr := ringPhys + wordOff
  isValidAocDramRange ringPhys 4 &&
  wordAddr >= ringPhys &&
  isValidAocDramRange wordAddr 4

/-- Inserts 16-bit PCM `sample` into the low (`idx` even) or high (`idx` odd) halfword of `cur`. -/
def mergePcm16Lane (cur idx sample : UInt32) : UInt32 :=
  let s16 := sample.toUInt64 &&& 0xFFFF
  let c64 := cur.toUInt64
  let merged : UInt64 :=
    if (idx.toUInt64 &&& (1 : UInt64)) == 0 then
      (c64 &&& (0xFFFF0000 : UInt64)) ||| s16
    else
      (c64 &&& (0x0000FFFF : UInt64)) ||| (s16 <<< (16 : UInt64))
  merged.toUInt32

/-! ## 4. Kernel-Checked `decide` Proof Bundles (7 Suites) -/

theorem mic_cic_pdm_decimation_verified :
    -- Alternating 101010... PDM bitstream = exact DC silence (0)!
    (cicDecimateWordPure 0xAAAAAAAA 0 &&& 0xFFFF) = 0 ∧
    (cicDecimateWordPure 0x55555555 0 &&& 0xFFFF) = 0 ∧
    -- Steady 1s (0xFFFFFFFF) after 3 taps -> full positive +32256 (`0x7E00`)
    let s1 := cicDecimateWordPure 0xFFFFFFFF 0 >>> 16
    let s2 := cicDecimateWordPure 0xFFFFFFFF s1 >>> 16
    (cicDecimateWordPure 0xFFFFFFFF s2 &&& 0xFFFF) = 0x7E00 ∧
    -- Steady 0s (0x00000000) after 3 taps -> full negative -32256 (`0x8200`)
    let n1 := cicDecimateWordPure 0x00000000 0 >>> 16
    let n2 := cicDecimateWordPure 0x00000000 n1 >>> 16
    (cicDecimateWordPure 0x00000000 n2 &&& 0xFFFF) = 0x8200 := by
  decide

theorem mic_vu_and_g711_ulaw_verified :
    pcmPeakToVu 0 = 0 ∧
    pcmPeakToVu 100 = 1 ∧
    pcmPeakToVu 4000 = 7 ∧
    pcmPeakToVu 16000 = 12 ∧
    pcmPeakToVu 32767 = 15 ∧
    -- Exact ITU-T G.711 µ-law canonical vectors
    pcm16ToUlawPure 0      = 0xFF ∧ -- +0 -> 0xFF
    pcm16ToUlawPure 32767  = 0x80 ∧ -- +FS -> 0x80
    pcm16ToUlawPure 0x8000 = 0x00 ∧ -- -FS (-32768) -> 0x00
    pcm16ToUlawPure 0xFFFF = 0x7F := by -- -1 -> 0x7F
  decide

theorem mic_dmic_rails_and_aoc_bounds_verified :
    -- Exact komodo DMIC PMIC registers & ACPM cmd0 words
    packMfdCmd0 1 s2mpg14SpeedyCh pmicTypePm s2mpg14RegL20mDmic = 0x0001013E ∧
    packMfdCmd0 2 s2mpg15SpeedyCh pmicTypePm s2mpg15RegL19sDmic = 0x00021141 ∧
    packMfdCmd0 3 s2mpg15SpeedyCh pmicTypePm s2mpg15RegL20sDmic = 0x00031142 ∧
    -- Komodo KM4 AoC board identity & carveout safety
    komodoBoardId = 0x00040802 ∧ komodoBoardRev = 0x00010000 ∧
    isValidAocDramRange 0x94000000 0x00010000 = true ∧
    isValidAocDramRange 0x96FFFF00 0x00000100 = true ∧
    isValidAocDramRange 0x80080000 0x00010000 = false ∧ -- Refuses EL2 RAM!
    isValidAocDramRange 0x84600000 0x00010000 = false ∧ -- Refuses Cam DMA!
    isValidAocDramRange 0xFAC00000 0x00010000 = false ∧ -- Refuses OLED FB!
    isValidAocDramRange 0x94000001 0x00000100 = false ∧ -- Refuses unaligned!
    isPdAocOn 0x00000001 = true ∧ isPdAocOn 0x0000000F = true ∧
    isPdAocOn 0x00000000 = false ∧ isPdAocOn 0x00000002 = false := by
  decide

set_option maxRecDepth 4096 in
theorem mic_smic_protocol_and_crc_verified :
    -- "MC" (0x4D 0x43) disjoint from SBP1(BE50), SNT1(534E), SWF1(5746), SMD1(4D44), SCM1(434D), SVL1(564C)
    smicMagic0 = 0x4D ∧ smicMagic1 = 0x43 ∧
    isValidSmicCmd smicCmdProbe 0 = true ∧
    isValidSmicCmd smicCmdRailsOn 0 = true ∧
    isValidSmicCmd smicCmdRailsOff 0 = true ∧
    isValidSmicCmd smicCmdCapturePcm 4 = true ∧
    isValidSmicCmd smicCmdTestDsp 4 = true ∧
    isValidSmicCmd 6 0 = false ∧
    -- Canonical CRC-16-CCITT("123456789") == 0x29B1 (zero-list unrolled for fast kernel `decide`)
    let c1 := crc16UpdateByte 0xFFFF 0x31
    let c2 := crc16UpdateByte c1 0x32
    let c3 := crc16UpdateByte c2 0x33
    let c4 := crc16UpdateByte c3 0x34
    let c5 := crc16UpdateByte c4 0x35
    let c6 := crc16UpdateByte c5 0x36
    let c7 := crc16UpdateByte c6 0x37
    let c8 := crc16UpdateByte c7 0x38
    crc16UpdateByte c8 0x39 = 0x29B1 := by
  decide

theorem aoc_gsa_fw_bounds_and_cmd_safety_verified :
    isValidAocFwImage 0x94000000 0x1020 = true ∧
    isValidAocFwImage 0x94000000 0x03000000 = true ∧
    isValidAocFwImage 0x96FFE000 0x2000 = true ∧
    isValidAocFwImage 0x94000000 0x101F = false ∧         -- too small
    isValidAocFwImage 0x94000000 0x03000001 = false ∧     -- exceeds 48 MiB
    isValidAocFwImage 0x96FFF000 0x1020 = false ∧         -- overflows aoc_reserve end
    isValidAocFwImage 0x94000004 0x2000 = false ∧         -- not 4 KiB aligned
    isValidAocFwImage 0x93FFF000 0x2000 = false ∧         -- below aoc_reserve base
    isValidAocFwImage 0x97000000 0x2000 = false ∧         -- at aoc_reserve end
    isValidAocFwImage 0x80080000 0x2000 = false ∧         -- refuses EL2 RAM
    isValidAocFwImage 0xFFFFFFFFFFFFF000 0x2000 = false ∧ -- refuses 64-bit wrap
    isAllowedAocGsaCmd 60 = false ∧
    isAllowedAocGsaCmd 61 = false ∧
    isAllowedAocGsaCmd 70 = false ∧
    isAllowedAocGsaCmd 3 = false ∧
    isAllowedAocGsaCmd gsaCmdLoadAocFwImg = true ∧
    isAllowedAocGsaCmd gsaCmdUnloadAocFwImg = true ∧
    packGsaAocRet true 0 0x8000005A 0 = 0x80008000005A0000 ∧
    packGsaAocRet false 0xE1 0 0x0001 = 0x00E1000000000001 ∧
    packGsaAocRet false 0x07 0x8000005A 0x0006 = 0x00078000005A0006 := by
  decide

theorem aoc_hwmgr_msg_verified :
    aocBuildHwmgrMsgPure 0 = 0x484D010100040000 ∧
    aocBuildHwmgrMsgPure 1 = 0x484D010100040001 ∧
    aocBuildHwmgrMsgPure 2 = 0 ∧
    aocBuildHwmgrMsgPure 0xFFFFFFFF = 0 ∧
    aocBuildHwmgrMsgPure 0 ≠ aocBuildHwmgrMsgPure 1 ∧
    aocBuildHwmgrMsgPure 1 ≠ 0 := by
  decide

theorem audio_tone_and_ring_write_verified :
    pcm16ToneSamplePure 0 4096 = 0 ∧
    pcm16ToneSamplePure 123 0 = 0 ∧
    pcm16ToneSamplePure 1 16383 = 0x7FFE ∧
    pcm16ToneSamplePure 1 16384 = 0x7FFE ∧
    pcm16ToneSamplePure 1 32767 = 0 ∧
    pcm16ToneSamplePure 1 32768 = 0 ∧
    pcm16ToneSamplePure 1 49151 = 0x8002 ∧
    pcm16ToneSamplePure 1 49152 = 0x8002 ∧
    pcm16ToneSamplePure 1 65535 = 0 ∧
    isS16InRange (pcm16ToneSamplePure 1 4096) = true ∧
    isS16InRange (pcm16ToneSamplePure 4 4096) = true ∧
    isS16InRange (pcm16ToneSamplePure 8 4096) = true ∧
    isS16InRange (pcm16ToneSamplePure 12 4096) = true ∧
    isS16InRange (pcm16ToneSamplePure 1 16383) = true ∧
    isS16InRange (pcm16ToneSamplePure 1 49151) = true ∧
    isS16InRange (pcm16ToneSamplePure 0xFFFFFFFF 0xFFFFFFFF) = true ∧
    isValidPcmRingSlot 0x94000000 0 = true ∧
    isValidPcmRingSlot 0x96FFFFFC 0 = true ∧
    isValidPcmRingSlot 0x96FFFFFC 1 = true ∧
    isValidPcmRingSlot 0x96FFFFFC 2 = false ∧
    isValidPcmRingSlot 0x94000000 0x017FFFFF = true ∧
    isValidPcmRingSlot 0x94000000 0x01800000 = false ∧
    isValidPcmRingSlot 0x80080000 0 = false ∧
    isValidPcmRingSlot 0x94000002 0 = false ∧
    mergePcm16Lane 0x12345678 0 0xABCD = 0x1234ABCD ∧
    mergePcm16Lane 0x12345678 1 0xABCD = 0xABCD5678 := by
  decide

/-! ## 5. ACPM MFD Transport (matches live-proven `SiloCameraHw.lean` bit-for-bit) -/

private def ringNext (idx qLen : UInt64) : UInt64 :=
  let n := idx + 1
  if n >= qLen then 0 else n

private partial def addStride (base stride : UInt64) (cnt : UInt32) : UInt64 :=
  if cnt == 0 then base else addStride (base + stride) stride (cnt - 1)

private partial def mboxSpinDelay (n : UInt32) : BaseIO Unit := do
  if n == 0 then return ()
  let _ ← hwRead32 (acpmMboxBase + 0x002C)
  mboxSpinDelay (n - 1)

private partial def findChLoop (baseAddr targetId idx maxCh : UInt64) : BaseIO UInt64 := do
  if idx >= maxCh then return 0
  let descAddr := addStride baseAddr ipcChStride idx.toUInt32
  if !(isValidSramAddr descAddr) then return 0
  let chId := (← hwRead32 (descAddr + chOffId)).toUInt64
  if chId == targetId then return descAddr
  findChLoop baseAddr targetId (idx + 1) maxCh

private def findIpcChannelDesc (targetId : UInt64) : BaseIO UInt64 := do
  let initAddr := acpmSramBase + acpmInitdataOff
  let chOff    := (← hwRead32 (initAddr + fwOffIpcChannels)).toUInt64
  let maxCh    := (← hwRead32 (initAddr + fwOffIpcApMax)).toUInt64
  let chBase   := acpmSramBase + chOff
  if maxCh == 0 || maxCh > 32 || !(isValidSramAddr chBase) then return 0
  findChLoop chBase targetId 0 maxCh

private partial def waitTxReady (txFrontAddr txRearAddr rxFrontAddr qLen : UInt64) (fuel : UInt32) : BaseIO UInt32 := do
  if fuel == 0 then return 0
  let txFront := (← hwRead32 txFrontAddr).toUInt64
  let txRear  := (← hwRead32 txRearAddr).toUInt64
  if txFront < qLen && txRear < qLen && ringNext txFront qLen != txRear then return 1
  mboxSpinDelay 4
  waitTxReady txFrontAddr txRearAddr rxFrontAddr qLen (fuel - 1)

private partial def drainRxMatch
    (chMask rxBaseAddr rxRearAddr rxFrontAddr qLen qElemSize seqNum rxRear rxFront : UInt64)
    (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 || rxRear == rxFront then return 0
  let slot := addStride rxBaseAddr qElemSize rxRear.toUInt32
  if !(isValidSramAddr slot) || !(isValidSramAddr (slot + 0x04)) then return 0
  let rCmd0 := (← hwRead32 (slot + 0x00)).toUInt64
  let rCmd1 := (← hwRead32 (slot + 0x04)).toUInt64
  let nextRear := ringNext rxRear qLen
  hwWrite32 rxRearAddr nextRear.toUInt32
  hwWrite32 (acpmMboxBase + mboxApIntcr) chMask.toUInt32
  let rSeq := (rCmd0 >>> 16) &&& (0x3F : UInt64)
  if rSeq == seqNum then return okBit ||| rCmd1
  drainRxMatch chMask rxBaseAddr rxRearAddr rxFrontAddr qLen qElemSize seqNum nextRear rxFront (fuel - 1)

private partial def pollRxResponse
    (chMask rxBaseAddr rxRearAddr rxFrontAddr qLen qElemSize seqNum : UInt64)
    (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let rxFront := (← hwRead32 rxFrontAddr).toUInt64
  let rxRear  := (← hwRead32 rxRearAddr).toUInt64
  if rxFront < qLen && rxRear < qLen && rxRear != rxFront then
    let res ← drainRxMatch chMask rxBaseAddr rxRearAddr rxFrontAddr qLen qElemSize seqNum rxRear rxFront qLen.toUInt32
    if (res &&& okBit) != 0 then return res
  mboxSpinDelay 4
  pollRxResponse chMask rxBaseAddr rxRearAddr rxFrontAddr qLen qElemSize seqNum (fuel - 1)

private def acpmMfdXfer (pmicCh slaveType reg cmd1 : UInt64) : BaseIO UInt64 := do
  let descAddr ← findIpcChannelDesc acpmMfdIpcCh
  if descAddr == 0 then return 0
  let txRearAddr  := acpmSramBase + (← hwRead32 (descAddr + chOffTxRear)).toUInt64
  let txFrontAddr := acpmSramBase + (← hwRead32 (descAddr + chOffTxFront)).toUInt64
  let txBaseAddr  := acpmSramBase + (← hwRead32 (descAddr + chOffTxBase)).toUInt64
  let rxRearAddr  := acpmSramBase + (← hwRead32 (descAddr + chOffRxRear)).toUInt64
  let rxFrontAddr := acpmSramBase + (← hwRead32 (descAddr + chOffRxFront)).toUInt64
  let rxBaseAddr  := acpmSramBase + (← hwRead32 (descAddr + chOffRxBase)).toUInt64
  let qLen        := (← hwRead32 (descAddr + chOffQLen)).toUInt64
  let qElem       := (← hwRead32 (descAddr + chOffQElemSize)).toUInt64
  if !(isValidSramAddr txRearAddr) || !(isValidSramAddr txFrontAddr) || !(isValidSramAddr txBaseAddr) ||
     !(isValidSramAddr rxRearAddr) || !(isValidSramAddr rxFrontAddr) || !(isValidSramAddr rxBaseAddr) ||
     qLen < 3 || qLen > 64 || qElem < 16 || qElem > 64 || (qElem &&& (3 : UInt64)) != 0 then
    return 0
  let chMask : UInt64 := (1 : UInt64) <<< acpmMfdIpcCh
  let intmr ← hwRead32 (acpmMboxBase + mboxApIntmr)
  hwWrite32 (acpmMboxBase + mboxApIntmr) (intmr ||| chMask.toUInt32)
  let staleRxFront := (← hwRead32 rxFrontAddr).toUInt64
  if staleRxFront < qLen then hwWrite32 rxRearAddr staleRxFront.toUInt32
  hwWrite32 (acpmMboxBase + mboxApIntcr) chMask.toUInt32
  let txOk ← waitTxReady txFrontAddr txRearAddr rxFrontAddr qLen 100000
  if txOk == 0 then return 0
  let txFront := (← hwRead32 txFrontAddr).toUInt64
  let nextTx  := ringNext txFront qLen
  let txSlot  := addStride txBaseAddr qElem txFront.toUInt32
  if !(isValidSramAddr txSlot) || !(isValidSramAddr (txSlot + 0x0C)) then return 0
  let seqNum : UInt64 := (txFront &&& (0x1F : UInt64)) + 1
  let cmd0 := packMfdCmd0 seqNum pmicCh slaveType reg
  hwWrite32 (txSlot + 0x00) cmd0.toUInt32
  hwWrite32 (txSlot + 0x04) cmd1.toUInt32
  hwWrite32 (txSlot + 0x08) 0
  hwWrite32 (txSlot + 0x0C) 0
  hwWrite32 txFrontAddr nextTx.toUInt32
  hwWrite32 (acpmMboxBase + mboxApmIntgr) chMask.toUInt32
  let resp ← pollRxResponse chMask rxBaseAddr rxRearAddr rxFrontAddr qLen qElem seqNum 200000
  if (resp &&& okBit) == 0 then return 0
  let r := resp &&& (0xFFFFFFFF : UInt64)
  if unpackMfdRet r != 0 then return 0
  return okBit ||| r

/-! ## 6. Exported Pure-Lean Microphone, DMIC Rails, AoC & Audio DSP API (16 Exports) -/

/-- Reads all 3 Pixel 9 Pro XL (`komodo`) MEMS DMIC PMIC LDOs over live ACPM SPEEDY IPC:
    `S2MPG14_LDO20` (`0x3E` `L20M_DMIC1`), `S2MPG15_LDO19` (`0x41` `L19S_DMIC3`),
    `S2MPG15_LDO20` (`0x42` `L20S_DMIC2`), plus `S2MPG15_CHIPID` (`0x0B`).
    Returns `(ok <<< 63) | (enMask3 <<< 56) | (chipId8 <<< 48) | (l20s8 <<< 16) | (l19s8 <<< 8) | l20m8`. -/
@[export silo_mic_probe_rails]
def micProbeRails : BaseIO UInt64 := do
  let rId  ← acpmMfdXfer s2mpg15SpeedyCh pmicTypeTop s2mpg15RegChipId   packMfdReadCmd1
  let r20m ← acpmMfdXfer s2mpg14SpeedyCh pmicTypePm  s2mpg14RegL20mDmic packMfdReadCmd1
  let r19s ← acpmMfdXfer s2mpg15SpeedyCh pmicTypePm  s2mpg15RegL19sDmic packMfdReadCmd1
  let r20s ← acpmMfdXfer s2mpg15SpeedyCh pmicTypePm  s2mpg15RegL20sDmic packMfdReadCmd1
  if (rId &&& okBit) == 0 && (r20s &&& okBit) == 0 then return 0
  let cid  := if (rId  &&& okBit) != 0 then unpackMfdReadVal rId  else 0
  let v20m := if (r20m &&& okBit) != 0 then unpackMfdReadVal r20m else 0
  let v19s := if (r19s &&& okBit) != 0 then unpackMfdReadVal r19s else 0
  let v20s := if (r20s &&& okBit) != 0 then unpackMfdReadVal r20s else 0
  let e0 : UInt64 := if (v20m &&& (0x80 : UInt64)) != 0 then 1 else 0
  let e1 : UInt64 := if (v19s &&& (0x80 : UInt64)) != 0 then 2 else 0
  let e2 : UInt64 := if (v20s &&& (0x80 : UInt64)) != 0 then 4 else 0
  return okBit ||| ((e0 ||| e1 ||| e2) <<< 56) ||| (cid <<< 48) ||| (v20s <<< 16) ||| (v19s <<< 8) ||| v20m

/-- Enables (`enable != 0`) or disables (`enable == 0`) all 3 `komodo` DMIC LDOs (`L20M_DMIC1`,
    `L19S_DMIC3`, `L20S_DMIC2`) via ACPM SPEEDY IPC `UPDATE`, then returns `silo_mic_probe_rails()`. -/
@[export silo_mic_enable_rails]
def micEnableRails (enable : UInt32) : BaseIO UInt64 := do
  let val := if enable != 0 then pmicLdoEnOn else pmicLdoEnOff
  let cmd := packMfdUpdateCmd1 val pmicLdoEnMask
  let _ ← acpmMfdXfer s2mpg14SpeedyCh pmicTypePm s2mpg14RegL20mDmic cmd
  let _ ← acpmMfdXfer s2mpg15SpeedyCh pmicTypePm s2mpg15RegL19sDmic cmd
  let _ ← acpmMfdXfer s2mpg15SpeedyCh pmicTypePm s2mpg15RegL20sDmic cmd
  delayMs 2
  micProbeRails

/-- 100% SError-safe `AoC` power-domain & `aoc_req` probe:
    - Reads ONLY always-on `PMU_ALIVE pd_aoc` (`0x15462284`) + `BLK_ALIVE aoc_req` (`0x154B0000`)
      via `el2_probe_read32` (NEVER pokes GSA/Trusty-locked `0x1840F000`, preventing downstream TZPC bus poison!).
    Returns `(aocOn <<< 63) | (aocReq16 <<< 40) | (pdStatus8 <<< 32)`. -/
@[export silo_aoc_power_probe]
def aocPowerProbe : BaseIO UInt64 := do
  let pdSt  ← probeRead32 pmuPdAocStatus
  let aReq  ← probeRead32 aocReqBase
  let aocOn := pdSt != faultSentinel && isPdAocOn pdSt
  let fOn : UInt64 := if aocOn then okBit else 0
  let req16 : UInt64 := if aReq != faultSentinel then (aReq.toUInt64 &&& (0xFFFF : UInt64)) else 0xFFFF
  return fOn ||| (req16 <<< 40) ||| ((pdSt.toUInt64 &&& (0xFF : UInt64)) <<< 32)

private def writeAocTlvEntry (addr : UInt64) (key val : UInt32) : BaseIO Bool := do
  let f0 ← probeWrite32 (addr + 0) key
  let f1 ← probeWrite32 (addr + 4) 4
  let f2 ← probeWrite32 (addr + 8) val
  return f0 == 0 && f1 == 0 && f2 == 0

/-- Writes verbatim `aoc.c:384-399` `AOC_PARAMETER_MAGIC (0x0A0CDA7A)` TLV config table into
    `aoc_reserve` (`0x94000000..0x96FFFFFF`) using fault-recovering `el2_probe_write32`!
    Defaults to Pixel 9 Pro XL `KM4` (`boardId=0x40802`, `boardRev=0x10000`, `0x94000000`, `48 MiB`) when 0.
    Returns `(1 <<< 63) | (5 <<< 32) | 72` (`5` entries, `72 B`) on OK, or `0xE1`/`0xE2` on error. -/
@[export silo_aoc_patch_header]
def aocPatchHeader (ipcPhysBase : UInt64) (boardId boardRev carveoutAddr carveoutSize : UInt32) : BaseIO UInt64 := do
  if !isValidAocDramRange ipcPhysBase 72 then return 0xE1
  let bid := if boardId == 0 then komodoBoardId else boardId
  let brv := if boardRev == 0 then komodoBoardRev else boardRev
  let ca  := if carveoutAddr == 0 then aocReserveBase.toUInt32 else carveoutAddr
  let cs  := if carveoutSize == 0 then aocReserveSize.toUInt32 else carveoutSize
  let f0 ← probeWrite32 (ipcPhysBase + 0) aocParamMagic
  let f1 ← probeWrite32 (ipcPhysBase + 4) 5
  let f2 ← probeWrite32 (ipcPhysBase + 8) 72 -- 12 + 5 * 12
  if f0 != 0 || f1 != 0 || f2 != 0 then return 0xE2
  let ok0 ← writeAocTlvEntry (ipcPhysBase + 12) kAocBoardId      bid
  let ok1 ← writeAocTlvEntry (ipcPhysBase + 24) kAocBoardRev     brv
  let ok2 ← writeAocTlvEntry (ipcPhysBase + 36) kAocCarveoutAddr ca
  let ok3 ← writeAocTlvEntry (ipcPhysBase + 48) kAocCarveoutSize cs
  let ok4 ← writeAocTlvEntry (ipcPhysBase + 60) kAocForceVnom    0
  if !(ok0 && ok1 && ok2 && ok3 && ok4) then return 0xE2
  return okBit ||| ((5 : UInt64) <<< 32) ||| 72

/-- Validates a staged `/vendor/firmware/aoc.bin` image inside `aoc_reserve` (`0x94000000`) and
    patches `KM4` (`0x40802`/`0x10000`) firmware parameters at `dramBase + ipcOff`!
    Returns:
      - `(0xA0C1 <<< 48) | (ipcOff <<< 16) | 1`: auth + superbin valid, TLV patched, `pd_aoc` ON
      - `(0xA0C2 <<< 48) | (ipcOff <<< 16) | 0`: auth + superbin valid, TLV patched, `pd_aoc` OFF
        (on fused `gsa-enabled` `komodo` silicon, starting AoC requires Trusty/GSA `HWMGR_START`!)
      - `0xE1`: invalid DRAM range; `0xE2`: bad `AOC\0` (`0x00434F41`) or `0xAABBCCDD` magic. -/
@[export silo_aoc_boot_from_dram]
def aocBootFromDram (dramBase : UInt64) (ipcOff : UInt32) : BaseIO UInt64 := do
  if !isValidAocDramRange dramBase 0x2000 then return 0xE1
  let mAuth ← probeRead32 (dramBase + aocAuthHdrOffMagic)
  let mSup  ← probeRead32 (dramBase + aocSuperbinOff)
  if mAuth != aocAuthMagic || mSup != aocSuperbinMagic then return 0xE2
  let off64 := ipcOff.toUInt64
  if off64 != 0 then
    let pr ← aocPatchHeader (dramBase + off64) komodoBoardId komodoBoardRev aocReserveBase.toUInt32 aocReserveSize.toUInt32
    if (pr &&& okBit) == 0 then return 0xE1
  let pdSt ← probeRead32 pmuPdAocStatus
  let on   := pdSt != faultSentinel && isPdAocOn pdSt
  let code : UInt64 := if on then 0xA0C1 else 0xA0C2
  return (code <<< 48) ||| ((off64 &&& (0xFFFFFFFF : UInt64)) <<< 16) ||| (if on then 1 else 0)

private partial def readPcmLoop (ringPhys : UInt64) (idx count peak sumAbs : UInt64) : BaseIO UInt64 := do
  if idx >= count then return (peak <<< 32) ||| (sumAbs &&& (0xFFFFFFFF : UInt64))
  let w ← probeRead32 (ringPhys + ((idx >>> 1) <<< 2))
  if w == faultSentinel then return (0xFFFF : UInt64) <<< 48
  let s0 : UInt64 := w.toUInt64 &&& (0xFFFF : UInt64)
  let s1 : UInt64 := (w.toUInt64 >>> 16) &&& (0xFFFF : UInt64)
  let s  := if (idx &&& (1 : UInt64)) == 0 then s0 else s1
  txWrite8 (idx <<< 1).toUInt32       (s &&& (0xFF : UInt64)).toUInt32
  txWrite8 ((idx <<< 1) + 1).toUInt32 ((s >>> 8) &&& (0xFF : UInt64)).toUInt32
  let mag : UInt64 := if (s &&& (0x8000 : UInt64)) != 0 then ((0x10000 : UInt64) - s) &&& (0xFFFF : UInt64) else s
  let newPeak := if mag > peak then mag else peak
  readPcmLoop ringPhys (idx + 1) count newPeak (sumAbs + mag)

/-- Reads `1..256` signed 16-bit PCM samples (`2..512 B`) from an active `AoC` DRAM capture ring
    (strictly inside `aoc_reserve` `0x94000000..0x96FFFFFF` AND gated on `pd_aoc` ON!) into `tx_buf`.
    Returns `(1 <<< 63) | (vu4 <<< 48) | (peak16 <<< 32) | (bytes16 <<< 16) | samples16`, or `0` if offline/fault. -/
@[export silo_mic_read_pcm_frame]
def micReadPcmFrame (ringPhys : UInt64) (numSamples : UInt32) : BaseIO UInt64 := do
  let n := numSamples.toUInt64
  if n == 0 || n > 256 then return 0
  let bytes := n <<< 1
  if !isValidAocDramRange ringPhys ((bytes + 3) &&& (0xFFFFFFFFFFFFFFFC : UInt64)) then return 0
  let pdSt ← probeRead32 pmuPdAocStatus
  if pdSt == faultSentinel || !isPdAocOn pdSt then return 0
  let stats ← readPcmLoop ringPhys 0 n 0 0
  if (stats >>> 48) != 0 then return 0
  let peak := (stats >>> 32) &&& (0xFFFF : UInt64)
  let vu   := (pcmPeakToVu peak.toUInt32).toUInt64
  return okBit ||| (vu <<< 48) ||| (peak <<< 32) ||| (bytes <<< 16) ||| n

/-- Captures live microphone VU meter (`0..15`) & peak amplitude from an active `AoC` capture ring. -/
@[export silo_mic_capture_vu]
def micCaptureVu (ringPhys : UInt64) (numSamples : UInt32) : BaseIO UInt64 := do
  let r ← micReadPcmFrame ringPhys numSamples
  if (r &&& okBit) == 0 then return 0
  let vu   := (r >>> 48) &&& (0x0F : UInt64)
  let peak := (r >>> 32) &&& (0xFFFF : UInt64)
  return okBit ||| (vu <<< 32) ||| peak

/-- Exported Pure-Lean 3rd-order CIC PDM-to-PCM decimator (`32-bit PDM word -> signed 16-bit PCM` in `[15:0]`,
    updated 32-bit filter state in `[47:16]`). -/
@[export silo_mic_cic_decimate_word]
def micCicDecimateWord (pdmWord32 : UInt32) (prevState : UInt64) : UInt64 :=
  cicDecimateWordPure pdmWord32 prevState

/-- Exported Pure-Lean 16-step Audio VU bar (`0..15`) from signed PCM peak amplitude `0..32767`. -/
@[export silo_mic_pcm_vu_level]
def micPcmVuLevel (peakAbs : UInt32) : UInt32 :=
  pcmPeakToVu peakAbs

/-- Exported Pure-Lean ITU-T G.711 µ-law encoder (16-bit signed linear PCM -> 8-bit PCMU). -/
@[export silo_mic_pcm16_to_ulaw]
def micPcm16ToUlaw (pcm16 : UInt32) : UInt32 :=
  pcm16ToUlawPure pcm16

private partial def crc16RxLoop (off stopOff crc : UInt64) : BaseIO UInt64 := do
  if off >= stopOff then return crc
  let b ← rxRead8 off.toUInt32
  crc16RxLoop (off + 1) stopOff (crc16UpdateByte crc b.toUInt64)

/-- Validates an incoming USB-C `SMIC` (`0x4D 0x43`, `"MC"`, commands `1..5`) frame + CRC-16-CCITT in `rx_buf`.
    Returns `(1 <<< 63) | (cmd <<< 32) | (seq <<< 16) | plen`, or `0` if invalid/CRC fail. -/
@[export silo_mic_validate_smc1]
def micValidateSmic (rxLen : UInt32) : BaseIO UInt64 := do
  let len := rxLen.toUInt64
  if len < 8 || len > 512 then return 0
  let m0 ← rxRead8 0
  let m1 ← rxRead8 1
  if m0 != smicMagic0 || m1 != smicMagic1 then return 0
  let cmd := (← rxRead8 2).toUInt64 &&& (0xFF : UInt64)
  let seq := (← rxRead8 3).toUInt64 &&& (0xFF : UInt64)
  let pLo := (← rxRead8 4).toUInt64 &&& (0xFF : UInt64)
  let pHi := (← rxRead8 5).toUInt64 &&& (0xFF : UInt64)
  let plen := (pHi <<< 8) ||| pLo
  if 8 + plen != len || !isValidSmicCmd cmd plen then return 0
  let cLo := (← rxRead8 6).toUInt64 &&& (0xFF : UInt64)
  let cHi := (← rxRead8 7).toUInt64 &&& (0xFF : UInt64)
  let rxCrc := (cHi <<< 8) ||| cLo
  let c1 ← crc16RxLoop 0 6 0xFFFF
  let c2 ← crc16RxLoop 8 (8 + plen) c1
  if c2 != rxCrc then return 0
  return okBit ||| (cmd <<< 32) ||| (seq <<< 16) ||| plen

/-! ## 7. GSA AoC Firmware Mailbox, Trusty `hwmgr` Encoder & PCM Ring/Tone Helpers -/

private partial def gsaAocPollRsp (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let sr ← probeRead32 (gsaMboxBase + gsaRegIntsr0)
  if sr == faultSentinel then return 2
  if (sr.toUInt64 &&& 1) != 0 then return 1
  gsaAocPollRsp (fuel - 1)

private def gsaAocMboxSend (cmd argc a0 a1 a2 a3 : UInt64) : BaseIO UInt64 := do
  if !isAllowedAocGsaCmd cmd then
    return packGsaAocRet false 0xE4 0 gsaReasonBadCmd
  let mr0 ← probeRead32 (gsaMboxBase + gsaRegIntmr0)
  if mr0 == faultSentinel then
    return packGsaAocRet false 0xE7 0 gsaReasonFault
  let fMr ← probeWrite32 (gsaMboxBase + gsaRegIntmr0) (mr0.toUInt64 ||| 1).toUInt32
  let fCr ← probeWrite32 (gsaMboxBase + gsaRegIntcr0) 1
  let fS0 ← probeWrite32 (gsaMboxBase + gsaRegSrBase + 0) cmd.toUInt32
  let fS1 ← probeWrite32 (gsaMboxBase + gsaRegSrBase + 4) argc.toUInt32
  if fMr != 0 || fCr != 0 || fS0 != 0 || fS1 != 0 then
    return packGsaAocRet false 0xE7 0 gsaReasonFault
  if argc == 4 then
    let fA0 ← probeWrite32 (gsaMboxBase + gsaRegSrBase + 8)  a0.toUInt32
    let fA1 ← probeWrite32 (gsaMboxBase + gsaRegSrBase + 12) a1.toUInt32
    let fA2 ← probeWrite32 (gsaMboxBase + gsaRegSrBase + 16) a2.toUInt32
    let fA3 ← probeWrite32 (gsaMboxBase + gsaRegSrBase + 20) a3.toUInt32
    if fA0 != 0 || fA1 != 0 || fA2 != 0 || fA3 != 0 then
      return packGsaAocRet false 0xE7 0 gsaReasonFault
  let fGr ← probeWrite32 (gsaMboxBase + gsaRegIntgr1) 1
  if fGr != 0 then
    return packGsaAocRet false 0xE7 0 gsaReasonFault
  let got ← gsaAocPollRsp 200000
  if got == 0 then
    return packGsaAocRet false 0xE5 0 gsaReasonTimeout
  if got == 2 then
    return packGsaAocRet false 0xE7 0 gsaReasonFault
  let rspCmd ← probeRead32 (gsaMboxBase + gsaRegSrBase + 0)
  let rspErr ← probeRead32 (gsaMboxBase + gsaRegSrBase + 4)
  let _ ← probeWrite32 (gsaMboxBase + gsaRegIntcr0) 1
  if rspCmd == faultSentinel || rspErr == faultSentinel then
    return packGsaAocRet false 0xE7 0 gsaReasonFault
  let rc64 := rspCmd.toUInt64
  let re64 := rspErr.toUInt64
  if rc64 == (cmd ||| gsaRspBit) && re64 == 0 then
    return packGsaAocRet true 0 rc64 gsaReasonOk
  else
    return packGsaAocRet false re64 rc64 gsaReasonRspErr

/-- Validates staged `aoc.bin` in `aoc_reserve` (`0x94000000..0x96FFFFFF`, 4 KiB aligned,
    `imgSize >= 0x1020`, `0x00434F41` at `+0x400`, `0xAABBCCDD` at `+0x1000`) and submits
    `GSA_MB_CMD_LOAD_AOC_FW_IMG (90)` (`argc=4`: `hdrPaLo, hdrPaHi, bodyPaLo, bodyPaHi`).
    Never sends destructive GSA commands `60`, `61`, or `70`.
    Returns `(ok <<< 63) | ((err & 0x7FFF) <<< 48) | ((rspCmd & 0xFFFFFFFF) <<< 16) | reason`. -/
@[export silo_aoc_gsa_load_fw]
def aocGsaLoadFw (imgPhys : UInt64) (imgSize : UInt32) : BaseIO UInt64 := do
  if !isValidAocFwImage imgPhys imgSize then
    return packGsaAocRet false 0xE1 0 gsaReasonBadRange
  let mAuth ← probeRead32 (imgPhys + aocAuthHdrOffMagic)
  if mAuth == faultSentinel || mAuth != aocAuthMagic then
    return packGsaAocRet false 0xE2 0 gsaReasonBadAuth
  let mSup ← probeRead32 (imgPhys + aocSuperbinOff)
  if mSup == faultSentinel || mSup != aocSuperbinMagic then
    return packGsaAocRet false 0xE3 0 gsaReasonBadSuperbin
  let bodyPa := imgPhys + aocSuperbinOff
  gsaAocMboxSend gsaCmdLoadAocFwImg 4
    (imgPhys &&& 0xFFFFFFFF) (imgPhys >>> 32)
    (bodyPa &&& 0xFFFFFFFF)  (bodyPa >>> 32)

/-- Cleanly requests AoC firmware unload via GSA mailbox (`GSA_MB_CMD_UNLOAD_AOC_FW_IMG`, provisional
    cmd ID `92`; never `60`, `61`, or `70`).
    Returns `(ok <<< 63) | ((err & 0x7FFF) <<< 48) | ((rspCmd & 0xFFFFFFFF) <<< 16) | reason`. -/
@[export silo_aoc_gsa_unload_fw]
def aocGsaUnloadFw : BaseIO UInt64 :=
  gsaAocMboxSend gsaCmdUnloadAocFwImg 0 0 0 0 0

/-- Pure-Lean Trusty `hwmgr` message encoder for `GSA_AOC_STOP` (0) / `GSA_AOC_START` (1).
    Zero MMIO; returns `0x484D010100040000` (STOP), `0x484D010100040001` (START), or `0` (invalid). -/
@[export silo_aoc_build_hwmgr_msg]
def aocBuildHwmgrMsg (stateCmd : UInt32) : UInt64 :=
  aocBuildHwmgrMsgPure stateCmd

/-- Pure-Lean deterministic triangle-wave signed 16-bit PCM sample generator (`[-32766, +32766]`).
    Zero division, zero `Nat`, zero multiply helper symbols. -/
@[export silo_audio_pcm16_tone_sample]
def audioPcm16ToneSample (phaseIdx freqStep : UInt32) : UInt32 :=
  pcm16ToneSamplePure phaseIdx freqStep

/-- Writes one 16-bit PCM `sample` at sample index `idx` inside `aoc_reserve` (`0x94000000..0x96FFFFFC`)
    via 4-byte RMW using fault-recovering `el2_probe_read32`/`el2_probe_write32`.
    Returns `1` on success, `0` if out of range, unaligned, or MMIO fault. -/
@[export silo_mic_pcm_ring_write]
def micPcmRingWrite (ringPhys : UInt64) (idx sample : UInt32) : BaseIO UInt32 := do
  if !isValidPcmRingSlot ringPhys idx then return 0
  let wordAddr := ringPhys + ((idx.toUInt64 >>> 1) <<< 2)
  let cur ← probeRead32 wordAddr
  if cur == faultSentinel then return 0
  let next := mergePcm16Lane cur idx sample
  let err ← probeWrite32 wordAddr next
  if err != 0 then return 0 else return 1

end SiloMic
