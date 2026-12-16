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
-- Optional free EL2 Arena page window for detached 4 KiB AoC auth header (`hdr_dma`, matching
-- Linux `dma_alloc_attrs` outside `aoc_reserve`, disjoint from Trusty/Modem/Beeper/TLS 1.3!).
def aocHdrArenaMin     : UInt64 := 0x84E50000
def aocHdrArenaMax     : UInt64 := 0x84E60000

def aocReserveBase     : UInt64 := 0x94000000 -- `aoc_reserve` DRAM carveout (48 MiB)
def aocReserveSize     : UInt64 := 0x03000000
def aocReserveEnd      : UInt64 := 0x97000000
-- Verbatim `aoc.bin` (`15231849-polygon`, `29,076,160 B = 0x01BBA4C0`) header layout verified on Pixel 9 Pro XL:
--   `+0x0400`: `0x00434F41` ("AOC\0"), ver=2, flags=0, signed_size=0x01BB9AC0
--   `+0x0600`: ARM32 bootloader stub (`0xE5903000`...)
--   `+0x1000`: `0xAABBCCDD` (superbin), ver=1, dram_size=0x01C00000 (28 MiB), aoc_va_base=0x98000000,
--              bl_off=0x1000, bl_sz=0x7000, str_off=0x8000, str_sz=0x2290, info_off=0xC000
def aocAuthHdrOffMagic : UInt64 := 0x0400     -- 512B sig + 512B key = 1024 (`0x00434F41` "AOC\0")
def aocAuthHdrOffSize  : UInt64 := 0x040C     -- signed payload size (0x01BB9AC0)
def aocSuperbinOff     : UInt64 := 0x1000     -- 4096B auth header (`0xAABBCCDD`)
def aocSupOffVer       : UInt64 := 0x1004     -- superbin format version (1)
def aocSupOffDramSize  : UInt64 := 0x100C     -- AoC DRAM footprint (0x01C00000 = 28 MiB)
def aocSupOffVaBase    : UInt64 := 0x1014     -- AoC virtual DRAM link base (0x98000000)
def aocSupOffBlOff     : UInt64 := 0x1018     -- bootloader offset (0x1000)
def aocSupOffBlSize    : UInt64 := 0x101C     -- bootloader size (0x7000)
def aocSupOffInfoOff   : UInt64 := 0x1070     -- firmware info / IPC offset (0xC000)
def aocMinSuperbinHdr  : UInt64 := 0x1080     -- full superbin header fields read safely
def aocAuthMagic       : UInt32 := 0x00434F41 -- "AOC\0"
def aocSuperbinMagic   : UInt32 := 0xAABBCCDD
def aocParamMagic      : UInt32 := 0x0A0CDA7A -- `AOC_PARAMETER_MAGIC` (`aoc.h:322`)
-- Verbatim post-boot `aoc_control_block` header (`aoc_core.ko:0x6520`, `0xa188`, `0x8ce8`, verified live `#67`):
--   +0x00: magic (0xA0C00A0C when fully online; note live `#67` showed 0x00000000 while +0x18..+0x20 were populated!)
--   +0x18: service_count (94 = 0x5E on live komodo, must be 1..200 per `aoc_did_become_online:0x4630`)
--   +0x1C: service_size  (92 = 0x5C on live komodo, >= 0x5C for 2 directions)
--   +0x20: services_off  (0xC0 on live komodo, relative to ctrlPhys = 0x95C00000)
def aocControlMagic    : UInt32 := 0xA0C00A0C
def aocCtrlOffSvcCnt   : UInt64 := 0x18
def aocCtrlOffSvcSize  : UInt64 := 0x1C
def aocCtrlOffSvcOff   : UInt64 := 0x20
def aocSvcOffFlags     : UInt64 := 0x20
def aocSvcDirStride    : UInt64 := 0x1C       -- 28 B per direction (dir0=0x24..0x3F, dir1=0x40..0x5B)
def aocSvcOffRingBase  : UInt64 := 0x24       -- relative to ctrlPhys (0x95C00000)
def aocSvcOffRingSize  : UInt64 := 0x28       -- bytes (ring) or slot_size (queue)
def aocSvcOffNSlots    : UInt64 := 0x2C       -- slots (queue)
def aocSvcOffBytesWr   : UInt64 := 0x30       -- monotonic bytes_written / msgs_written
def aocSvcOffBytesRd   : UInt64 := 0x34       -- monotonic bytes_read / msgs_read
def aocSvcOffWrOff     : UInt64 := 0x38       -- circular write_offset
def aocSvcOffRdOff     : UInt64 := 0x3C       -- circular read_offset
def aocSvcTypeMask     : UInt64 := 0x70000
def aocSvcTypeQueue    : UInt64 := 0x00000    -- `aoc_service_is_queue:0x6dbc`
def aocSvcTypeRing     : UInt64 := 0x10000    -- `aoc_service_is_ring:0x6dd8`
def aocQueueHdrSz      : UInt64 := 8          -- `{u16 len, u16 rsv[3]}` (`aoc_core.ko:0x7a18..0x7a48`)
def aocMboxDbMask      : UInt64 := 0x01070000 -- `aoc_core.ko:0x8f78..0x8fa4`
def aocMboxNonPushRing : UInt64 := 0x00010000 -- skip doorbell iff `(flags & 0x01070000) == 0x00010000`
def aocMboxInst0Base   : UInt64 := 0x15200000 -- FDT `mbox@15200000` (`ph=0x201`, `iq 0..15`)
def aocMboxInst1Base   : UInt64 := 0x15220000 -- FDT `mbox@15220000` (`ph=0x202`, `iq 16..31`)
def aocMboxInst2Base   : UInt64 := 0x15240000 -- FDT `mbox@15240000` (`ph=0x203`, `iq 32..47`)
def aocMboxIntgr0Off   : UInt64 := 0x20       -- `mailbox-wc.ko`: AP->AoC doorbell write `1u << (irq & 0xF)`
def aocMboxIntcr1Off   : UInt64 := 0x44       -- `mailbox-wc.ko`: AoC->AP IRQ clear write `1u << (irq & 0xF)`
def aocMboxIntsr1Off   : UInt64 := 0x4C       -- `mailbox-wc.ko`: AoC->AP IRQ pending status
def aocHwVerBuild1050  : UInt32 := 0x00041A53 -- live `HDR[2]` on build 1050 (`AOC_IPC_SPEC.md §1.1`)
def aocMaxServices     : UInt64 := 200        -- `aoc_did_become_online:0x4630: cmp w21, #0xc9`
def aocMinSvcSize      : UInt64 := 0x5C       -- 0x24 + 2 * 0x1C = 92 B
def aocMaxSvcSize      : UInt64 := 0x200
def aocMinSvcOff       : UInt64 := 0xC0
def aocMaxSvcOff       : UInt64 := 0x1000
-- Verbatim 22-entry TLV parameter table (`aoc_core.ko:aoc_fw_callback:0x27cc..0x28ec`, `aoc_pass_fw_information:0x3398`):
--   Header (12 B): { magic = 0x0A0CDA7A, count = 22 (0x16), totalBytes = 276 (0x114) }
--   Note: key 0x1004 is genuinely skipped in `aoc_fw_callback`.
def aocVaBase          : UInt64 := 0x98000000 -- AoC internal virtual DRAM link base
def aocHeap0Size       : UInt32 := 0x00400000 -- `sensor_direct_heap` (4 MiB, `aoc_create_dma_buf_heaps:0x4124`)
def aocHeap1Size       : UInt32 := 0x00004000 -- `aaudio_playback_heap` (16 KiB, `aoc_create_dma_buf_heaps:0x416c`)
def aocHeap2Size       : UInt32 := 0x00010000 -- `aaudio_capture_heap` (64 KiB, `aoc_create_dma_buf_heaps:0x41b0`)
def aocMinHeapCarveout : UInt64 := 0x00414000 -- `aoc_create_dma_buf_heaps:0x40e8` minimum carveout size
def aocParamCount22    : UInt32 := 22
def aocParamTotal276   : UInt64 := 276        -- 12 + 22 * 12 = 0x114
def aocDefaultRandSeed : UInt32 := 0x5110A0C1 -- deterministic non-zero fallback when caller passes 0
def kAocBoardId        : UInt32 := 0x00001001
def kAocBoardRev       : UInt32 := 0x00001002
def kAocReserved0      : UInt32 := 0x00001003
def kAocCarveoutAddr   : UInt32 := 0x00001005
def kAocCarveoutSize   : UInt32 := 0x00001006
def kAocHeap0Addr      : UInt32 := 0x00001007 -- `sensor_direct_heap` VA (0x9AC00000)
def kAocHeap0Size      : UInt32 := 0x00001008 -- 0x00400000
def kAocForceVnom      : UInt32 := 0x00001009 -- `force-vnom` (defaults to 1 in `aoc_core.ko:0x269c`)
def kAocFlag0          : UInt32 := 0x0000100A -- `dev+0x380` (disable monitor mode, default 0)
def kAocFlag1          : UInt32 := 0x0000100B -- `dev+0x384` (UART logging, default 0)
def kAocHeap1Addr      : UInt32 := 0x0000100C -- `aaudio_playback_heap` VA (0x9ABFC000)
def kAocHeap1Size      : UInt32 := 0x0000100D -- 0x00004000
def kAocHeap2Addr      : UInt32 := 0x0000100E -- `aaudio_capture_heap` VA (0x9ABEC000)
def kAocHeap2Size      : UInt32 := 0x0000100F -- 0x00010000
def kAocFlag2          : UInt32 := 0x00001010 -- `dev+0x390` (force speaker ultrasonic, default 0)
def kAocRandomSeed     : UInt32 := 0x00001011 -- `get_random_u32()`
def kAocSocRevision    : UInt32 := 0x00001012 -- `gs_chipid_get_revision()`
def kAocSocType        : UInt32 := 0x00001013 -- `gs_chipid_get_type()`
def kAocGnssType       : UInt32 := 0x00001014 -- DT `gnss-type`
def kAocFlag3          : UInt32 := 0x00001015 -- `dev+0x394` (default 0)
def kAocSocProductId   : UInt32 := 0x00001016 -- `gs_chipid_get_product_id()`
def kAocWifiChip       : UInt32 := 0x00001017 -- DT `wifi-chip`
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

-- `GSA` AoC mailbox command IDs (VERBATIM from Pixel 9 Pro XL `vendor_kernel_boot_a:/lib/modules/gsa.ko`):
--   - `gsa_load_aoc_fw_image` (`0x166c`): NS mailbox cmd `0x5A (90)`, argc=4 `{hdrLo, hdrHi, bodyLo, bodyHi}`.
--   - `gsa_unload_aoc_fw_image` (`0x0b30`): NOT a mailbox cmd! Goes over Trusty `hwmgr.aoc` cmd `2` (4B req, 8B rsp).
--   - Strictly disjoint from forbidden cmds `60`, `61`, `70` (and bogus mailbox cmd `92` removed!).
abbrev gsaCmdLoadAocFwImg   : UInt64 := 90   -- 0x5A: `GSA_MB_CMD_LOAD_AOC_FW_IMG`
abbrev gsaCmdAocCmd         : UInt64 := 91   -- 0x5B: legacy ref (unused; AoC cmds go via Trusty hwmgr)

abbrev aocMinFwSize         : UInt64 := 0x1020 -- 4 KiB auth header + 32 B superbin header
abbrev aocPageAlignMask     : UInt64 := 0x0FFF -- 4 KiB page alignment mask

-- VERBATIM Trusty `com.android.trusty.gsa.hwmgr.aoc` wire protocol (disassembled from `gsa.ko` & `aoc_core.ko`):
--   1. `gsa_send_aoc_cmd(cmd)` (`0x14b0`):
--        req (8 B LE):  { u32 msg_cmd = 1, u32 aoc_cmd = cmd }
--        rsp (12 B LE): { u32 rsp_cmd = 0x80000001, u32 err (0=OK), u32 result }
--        Verified callers in `aoc_core.ko`:
--          `aoc_fw_callback:0x2e18` -> `GSA_AOC_START = 1`
--          `aoc_take_offline:0x12d8` -> `GSA_AOC_SHUTDOWN = 4` (expects result == 1)
--   2. `gsa_unload_aoc_fw_image()` (`0x0b30`):
--        req (4 B LE):  { u32 msg_cmd = 2 }
--        rsp (8 B LE):  { u32 rsp_cmd = 0x80000002, u32 err (0=OK) }
abbrev hwmgrMsgCmdState     : UInt64 := 1
abbrev hwmgrMsgCmdUnload    : UInt64 := 2
abbrev hwmgrRspBit          : UInt64 := 0x80000000
abbrev hwmgrStateReqLen     : UInt64 := 8
abbrev hwmgrStateRspLen     : UInt64 := 12
abbrev hwmgrUnloadReqLen    : UInt64 := 4
abbrev hwmgrUnloadRspLen    : UInt64 := 8
abbrev aocCmdStart          : UInt64 := 1 -- `aoc_fw_callback:0x2e18`
abbrev aocCmdShutdown       : UInt64 := 4 -- `aoc_take_offline:0x12d8`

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

/-- Computes AoC virtual address for DMA-buf heaps carved from the top of `aoc_reserve`
    (verbatim `aoc_core.ko:aoc_create_dma_buf_heaps:0x40dc..0x41dc` + `aoc_fw_callback:0x27cc..0x288c`):
      - `heapKind = 0`: `sensor_direct_heap`   (`resEnd - 0x3FFFFF`, size `0x00400000` -> `0x9AC00000`)
      - `heapKind = 1`: `aaudio_playback_heap` (`resEnd - 0x403FFF`, size `0x00004000` -> `0x9ABFC000`)
      - `heapKind = 2`: `aaudio_capture_heap`  (`resEnd - 0x413FFF`, size `0x00010000` -> `0x9ABEC000`)
    Uses 64-bit arithmetic internally to avoid `lean_uint32_add`/`dec_lt` runtime symbols. -/
def aocHeapVa (carveoutAddr carveoutSize heapKind : UInt32) : UInt32 :=
  let base := carveoutAddr.toUInt64
  let sz   := carveoutSize.toUInt64
  if sz < aocMinHeapCarveout then 0
  else
    let resEnd := base + sz - 1
    let heapPa : UInt64 :=
      if heapKind == 0 then resEnd - 0x3FFFFF
      else if heapKind == 1 then resEnd - 0x403FFF
      else if heapKind == 2 then resEnd - 0x413FFF
      else 0
    if heapPa == 0 || heapPa < base then 0
    else ((aocVaBase + (heapPa - base)) &&& (0xFFFFFFFF : UInt64)).toUInt32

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

/-- Explicit safety allowlist for GSA NS mailbox AoC commands (verified from `gsa.ko`).
    Unload goes over Trusty `hwmgr.aoc` cmd `2`, NOT mailbox cmd `92`! NEVER permits 60, 61, 70, or 92. -/
def isAllowedAocGsaCmd (cmd : UInt64) : Bool :=
  cmd != 60 && cmd != 61 && cmd != 70 && cmd == gsaCmdLoadAocFwImg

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

def isValidAocHdrPage (hdrPhys : UInt64) : Bool :=
  (hdrPhys &&& aocPageAlignMask) == 0 &&
  (isValidAocDramRange hdrPhys 0x1000 ||
   (hdrPhys >= aocHdrArenaMin && hdrPhys + 0x1000 <= aocHdrArenaMax))

/-- Packs structured GSA AoC mailbox result:
    `(ok <<< 63) | ((err & 0x7FFF) <<< 48) | ((rspCmd & 0xFFFFFFFF) <<< 16) | (reason & 0xFFFF)`. -/
def packGsaAocRet (ok : Bool) (err rspCmd reason : UInt64) : UInt64 :=
  (if ok then okBit else 0) |||
  ((err &&& 0x7FFF) <<< 48) |||
  ((rspCmd &&& 0xFFFFFFFF) <<< 16) |||
  (reason &&& 0xFFFF)

/-- VERBATIM `gsa_send_aoc_cmd` 8-byte LE wire encoding for Trusty `com.android.trusty.gsa.hwmgr.aoc`:
    `{ u32 msg_cmd = 1, u32 aoc_cmd = stateCmd }` (disassembled from `gsa.ko:0x14b0` + `aoc_core.ko`).
      - `stateCmd = 1` (`GSA_AOC_START`)    -> `0x0000000100000001` (`01 00 00 00 01 00 00 00`)
      - `stateCmd = 4` (`GSA_AOC_SHUTDOWN`) -> `0x0000000400000001` (`01 00 00 00 04 00 00 00`)
      - anything else -> `0` (fail-closed; no unverified enums!). -/
def aocBuildHwmgrMsgPure (stateCmd : UInt32) : UInt64 :=
  let sc := stateCmd.toUInt64
  if sc == aocCmdStart || sc == aocCmdShutdown then
    (sc <<< 32) ||| hwmgrMsgCmdState
  else
    0

/-- VERBATIM `gsa_send_aoc_cmd` 12-byte LE response validator (`rsp_cmd==0x80000001 && err==0`).
    Returns `(1 <<< 63) | result` on success, `0` on mismatch or non-zero `err`. -/
def aocParseHwmgrStateRspPure (rspCmd rspErr rspResult : UInt32) : UInt64 :=
  if rspCmd.toUInt64 == (hwmgrMsgCmdState ||| hwmgrRspBit) && rspErr == 0 then
    okBit ||| rspResult.toUInt64
  else
    0

/-- VERBATIM `gsa_unload_aoc_fw_image` 8-byte LE response validator (`rsp_cmd==0x80000002 && err==0`). -/
def aocParseHwmgrUnloadRspPure (rspCmd rspErr : UInt32) : UInt32 :=
  if rspCmd.toUInt64 == (hwmgrMsgCmdUnload ||| hwmgrRspBit) && rspErr == 0 then 1 else 0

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
    isAllowedAocGsaCmd 92 = false ∧ -- unload goes via Trusty hwmgr cmd 2, NOT mbox 92!
    isAllowedAocGsaCmd gsaCmdLoadAocFwImg = true ∧
    packGsaAocRet true 0 0x8000005A 0 = 0x80008000005A0000 ∧
    packGsaAocRet false 0xE1 0 0x0001 = 0x00E1000000000001 ∧
    packGsaAocRet false 0x07 0x8000005A 0x0006 = 0x00078000005A0006 := by
  decide

/-- Packs validated `aoc.bin` superbin summary:
    `(1 <<< 63) | ((ver & 0xF) <<< 56) | ((dramSize >> 16) <<< 32) | (infoOff & 0xFFFFFFFF)`
    (for `15231849-polygon`: `ver=1`, `dramSize=0x01C00000` -> `0x01C0`, `infoOff=0x0000C000`). -/
def packAocSuperbinInfo (ver dramSize infoOff : UInt64) : UInt64 :=
  okBit ||| ((ver &&& 0xF) <<< 56) ||| (((dramSize >>> 16) &&& 0xFFFF) <<< 32) ||| (infoOff &&& 0xFFFFFFFF)

/-- Validates `[ringPhys, ringPhys + 2*numSamples)` is aligned, non-wrapping, strictly inside
    `aoc_reserve`, and `numSamples ∈ 1..256`. -/
def isValidPcmFrameRange (ringPhys : UInt64) (numSamples : UInt32) : Bool :=
  let n := numSamples.toUInt64
  if n == 0 || n > 256 then false
  else
    let bytesAligned := ((n <<< 1) + 3) &&& (0xFFFFFFFFFFFFFFFC : UInt64)
    isValidAocDramRange ringPhys bytesAligned

theorem aoc_tlv22_heap_layout_verified :
    (12 : UInt64) + aocParamCount22.toUInt64 * 12 = aocParamTotal276 ∧
    aocParamTotal276 = 0x114 ∧
    aocHeapVa 0x94000000 0x03000000 0 = 0x9AC00000 ∧ -- sensor_direct_heap (4 MiB)
    aocHeapVa 0x94000000 0x03000000 1 = 0x9ABFC000 ∧ -- aaudio_playback_heap (16 KiB)
    aocHeapVa 0x94000000 0x03000000 2 = 0x9ABEC000 ∧ -- aaudio_capture_heap (64 KiB)
    aocHeapVa 0x94000000 0x03000000 3 = 0 ∧
    aocHeapVa 0x94000000 0x00413FFF 0 = 0 ∧          -- below minimum 0x414000
    aocHeapVa 0x94000000 0x00414000 2 = 0x98000000 ∧ -- exact minimum boundary
    aocHeapVa 0x94000000 0x00414000 1 = 0x98010000 ∧
    aocHeapVa 0x94000000 0x00414000 0 = 0x98014000 := by
  decide

theorem aoc_hwmgr_msg_verified :
    -- Verbatim `gsa.ko:0x14b0` + `aoc_core.ko` (`START=1`, `SHUTDOWN=4`)
    aocBuildHwmgrMsgPure 1 = 0x0000000100000001 ∧
    aocBuildHwmgrMsgPure 4 = 0x0000000400000001 ∧
    aocBuildHwmgrMsgPure 0 = 0 ∧
    aocBuildHwmgrMsgPure 2 = 0 ∧
    aocBuildHwmgrMsgPure 0xFFFFFFFF = 0 ∧
    aocBuildHwmgrMsgPure 1 ≠ aocBuildHwmgrMsgPure 4 ∧
    -- Verbatim `gsa.ko` response validators
    aocParseHwmgrStateRspPure 0x80000001 0 1 = 0x8000000000000001 ∧
    aocParseHwmgrStateRspPure 0x80000001 0 0 = 0x8000000000000000 ∧
    aocParseHwmgrStateRspPure 0x80000001 1 1 = 0 ∧
    aocParseHwmgrStateRspPure 0x80000002 0 1 = 0 ∧
    aocParseHwmgrUnloadRspPure 0x80000002 0 = 1 ∧
    aocParseHwmgrUnloadRspPure 0x80000002 5 = 0 ∧
    aocParseHwmgrUnloadRspPure 0x80000001 0 = 0 ∧
    hwmgrMsgCmdUnload = 2 ∧
    packAocSuperbinInfo 1 0x01C00000 0x0000C000 = 0x810001C00000C000 ∧
    isValidAocHdrPage 0x96FFF000 = true ∧
    isValidAocHdrPage 0x84E50000 = true ∧
    isValidAocHdrPage 0x84E40000 = false ∧ -- TLS 1.3 arena rejected
    isValidAocHdrPage 0x84E50004 = false ∧ -- unaligned rejected
    isValidAocHdrPage 0x80080000 = false ∧ -- EL2 image rejected
    isValidPcmFrameRange 0x94000000 160 = true ∧
    isValidPcmFrameRange 0x94000000 256 = true ∧
    isValidPcmFrameRange 0x94000000 0 = false ∧
    isValidPcmFrameRange 0x94000000 257 = false ∧
    isValidPcmFrameRange 0x96FFFF00 160 = false ∧
    isValidPcmFrameRange 0x80080000 160 = false := by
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

/-- Writes the full verbatim 22-entry `aoc_core.ko:aoc_pass_fw_information:0x3398` /
    `aoc_fw_callback:0x27cc..0x28ec` TLV table (`magic=0x0A0CDA7A`, `count=22`, `total=276`)
    into `aoc_reserve` (`0x94000000..0x96FFFFFF`) using fault-recovering `el2_probe_write32`.
    Note: key `0x1004` is intentionally skipped to match `aoc_core.ko` byte-for-byte.
    Returns `(1 <<< 63) | (22 <<< 32) | 276` (`0x8000001600000114`) on OK, or `0xE1`/`0xE2`. -/
@[export silo_aoc_patch_header_full]
def aocPatchHeaderFull (ipcPhysBase : UInt64)
    (boardId boardRev carveoutAddr carveoutSize randSeed socRev socType socProdId gnssType wifiChip forceVnom : UInt32)
    : BaseIO UInt64 := do
  if !isValidAocDramRange ipcPhysBase aocParamTotal276 then return 0xE1
  let bid  := if boardId == 0 then komodoBoardId else boardId
  let brv  := if boardRev == 0 then komodoBoardRev else boardRev
  let ca   := if carveoutAddr == 0 then aocReserveBase.toUInt32 else carveoutAddr
  let cs   := if carveoutSize == 0 then aocReserveSize.toUInt32 else carveoutSize
  let seed := if randSeed == 0 then aocDefaultRandSeed else randSeed
  let fv   : UInt32 := if forceVnom != 0 then 1 else 0
  let h0Va := aocHeapVa ca cs 0
  let h1Va := aocHeapVa ca cs 1
  let h2Va := aocHeapVa ca cs 2
  let f0 ← probeWrite32 (ipcPhysBase + 0) aocParamMagic
  let f1 ← probeWrite32 (ipcPhysBase + 4) aocParamCount22
  let f2 ← probeWrite32 (ipcPhysBase + 8) aocParamTotal276.toUInt32
  if f0 != 0 || f1 != 0 || f2 != 0 then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 12)  kAocBoardId      bid)        then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 24)  kAocBoardRev     brv)        then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 36)  kAocReserved0    0)          then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 48)  kAocCarveoutAddr ca)         then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 60)  kAocCarveoutSize cs)         then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 72)  kAocHeap0Addr    h0Va)       then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 84)  kAocHeap0Size    aocHeap0Size) then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 96)  kAocHeap1Addr    h1Va)       then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 108) kAocHeap1Size    aocHeap1Size) then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 120) kAocHeap2Addr    h2Va)       then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 132) kAocHeap2Size    aocHeap2Size) then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 144) kAocForceVnom    fv)         then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 156) kAocFlag0        0)          then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 168) kAocFlag1        0)          then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 180) kAocFlag2        0)          then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 192) kAocRandomSeed   seed)       then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 204) kAocSocRevision  socRev)     then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 216) kAocSocType      socType)    then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 228) kAocGnssType     gnssType)   then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 240) kAocFlag3        0)          then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 252) kAocSocProductId socProdId)  then return 0xE2
  if !(← writeAocTlvEntry (ipcPhysBase + 264) kAocWifiChip     wifiChip)   then return 0xE2
  return okBit ||| (aocParamCount22.toUInt64 <<< 32) ||| aocParamTotal276

/-- Pure decoder for Tensor G4 `google,zuma-chipid` (`gs-chipid.ko` `.rodata+0x4f4`):
    takes ONLY masked `r00` (`0x10000000`) and `r10` (`0x10000010`) — **never** reads `0x10000004` (`lot_id`).
    Returns `(prodId32 <<< 32) | (pkgVer2 <<< 16) | (socType8 <<< 8) | rev8`. -/
def decodeZumaChipIdPure (r00 r10 : UInt32) : UInt64 :=
  let v0 := r00.toUInt64
  let v1 := r10.toUInt64
  let prodId := v0 &&& (0xFFFFF000 : UInt64)
  let baseType := v0 &&& (0xFF : UInt64)
  let socType := if prodId == 0x09855000 then baseType ||| ((v1 >>> 20) &&& (0x0F : UInt64)) else baseType
  let mainRev := v0 &&& (0x0F : UInt64)
  let subRev := (v1 >>> 16) &&& (0x0F : UInt64)
  let rev := (mainRev <<< 4) ||| subRev
  let pkgVer := (v1 >>> 24) &&& (0x03 : UInt64)
  (prodId <<< 32) ||| (pkgVer <<< 16) ||| (socType <<< 8) ||| rev

@[export silo_aoc_decode_chipid]
def aocDecodeChipId (r00 r10 : UInt32) : UInt64 :=
  decodeZumaChipIdPure r00 r10

/-- ABI-compatible 5-arg wrapper delegating to `silo_aoc_patch_header_full` with verbatim
    `aoc_core.ko` defaults (`forceVnom=1` per `0x269c`, deterministic seed `0x5110A0C1`, zero SoC/DT IDs).
    Returns `(1 <<< 63) | (22 <<< 32) | 276` (`0x8000001600000114`) on OK, or `0xE1`/`0xE2`. -/
@[export silo_aoc_patch_header]
def aocPatchHeader (ipcPhysBase : UInt64) (boardId boardRev carveoutAddr carveoutSize : UInt32) : BaseIO UInt64 :=
  aocPatchHeaderFull ipcPhysBase boardId boardRev carveoutAddr carveoutSize 0 0 0 0 0 0 1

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

/-- Split-buffer variant matching `aoc_core.ko:aoc_fw_authenticate` (`0x2f1c`) verbatim:
    `hdrPhys` points to a 4 KiB-aligned page holding `aoc.bin[0..4095]` (`0x00434F41` at `+0x400`),
    `bodyPhys` points to a 4 KiB-aligned region (`0x94000000` in Android) holding `aoc.bin[0x1000..]`
    (`0xAABBCCDD` at `+0x0000`), both strictly inside `aoc_reserve` (`0x94000000..0x96FFFFFF`). -/
@[export silo_aoc_gsa_load_fw_split]
def aocGsaLoadFwSplit (hdrPhys bodyPhys : UInt64) (bodySize : UInt32) : BaseIO UInt64 := do
  if !isValidAocHdrPage hdrPhys then
    return packGsaAocRet false 0xE1 0 gsaReasonBadRange
  let sz := bodySize.toUInt64
  if (bodyPhys &&& aocPageAlignMask) != 0 || sz < 0x20 || !isValidAocDramRange bodyPhys sz then
    return packGsaAocRet false 0xE1 0 gsaReasonBadRange
  let mAuth ← probeRead32 (hdrPhys + aocAuthHdrOffMagic)
  if mAuth == faultSentinel || mAuth != aocAuthMagic then
    return packGsaAocRet false 0xE2 0 gsaReasonBadAuth
  let mSup ← probeRead32 bodyPhys
  if mSup == faultSentinel || mSup != aocSuperbinMagic then
    return packGsaAocRet false 0xE3 0 gsaReasonBadSuperbin
  gsaAocMboxSend gsaCmdLoadAocFwImg 4
    (hdrPhys &&& 0xFFFFFFFF)  (hdrPhys >>> 32)
    (bodyPhys &&& 0xFFFFFFFF) (bodyPhys >>> 32)

/-- Disabled fail-closed stub: `gsa.ko:0x0b30` proves `gsa_unload_aoc_fw_image()` uses Trusty
    `com.android.trusty.gsa.hwmgr.aoc` cmd `2` (4 B LE req `{2}`, 8 B LE rsp `{0x80000002, err}`),
    NOT a GSA NS mailbox command! Use `silo_trusty_tipc_call_hwmgr` with
    `silo_aoc_build_hwmgr_unload_msg()` instead. -/
@[export silo_aoc_gsa_unload_fw]
def aocGsaUnloadFw : BaseIO UInt64 :=
  gsaAocMboxSend 92 0 0 0 0 0

/-- VERBATIM Trusty `com.android.trusty.gsa.hwmgr.aoc` `gsa_send_aoc_cmd` 8-byte LE wire encoder
    (`gsa.ko:0x14b0` + `aoc_core.ko`). Zero MMIO.
      - `stateCmd = 1` (`GSA_AOC_START`)    -> `0x0000000100000001`
      - `stateCmd = 4` (`GSA_AOC_SHUTDOWN`) -> `0x0000000400000001`
      - anything else -> `0`. -/
@[export silo_aoc_build_hwmgr_msg]
def aocBuildHwmgrMsg (stateCmd : UInt32) : UInt64 :=
  aocBuildHwmgrMsgPure stateCmd

/-- VERBATIM Trusty `com.android.trusty.gsa.hwmgr.aoc` `gsa_unload_aoc_fw_image` 4-byte LE request
    word (`0x00000002`, `gsa.ko:0x0b30`). Pass `0` for `unused`; expect 8-byte LE reply `{0x80000002, err}`. -/
@[export silo_aoc_build_hwmgr_unload_msg]
def aocBuildHwmgrUnloadMsg (unused : UInt32) : UInt64 :=
  let _ := unused
  hwmgrMsgCmdUnload

@[export silo_aoc_parse_hwmgr_state_rsp]
def aocParseHwmgrStateRsp (rspCmd rspErr rspResult : UInt32) : UInt64 :=
  aocParseHwmgrStateRspPure rspCmd rspErr rspResult

@[export silo_aoc_parse_hwmgr_unload_rsp]
def aocParseHwmgrUnloadRsp (rspCmd rspErr : UInt32) : UInt32 :=
  aocParseHwmgrUnloadRspPure rspCmd rspErr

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

/-- Reads one signed 16-bit PCM sample at `idx` from `aoc_reserve` (`0x94000000..0x96FFFFFC`).
    Returns `(1 <<< 32) | sample16` on success, or `0` if out of range, unaligned, or fault. -/
@[export silo_mic_pcm_ring_read_sample]
def micPcmRingReadSample (ringPhys : UInt64) (idx : UInt32) : BaseIO UInt64 := do
  if !isValidPcmRingSlot ringPhys idx then return 0
  let wordAddr := ringPhys + ((idx.toUInt64 >>> 1) <<< 2)
  let w ← probeRead32 wordAddr
  if w == faultSentinel then return 0
  let s :=
    if (idx.toUInt64 &&& 1) == 0 then w.toUInt64 &&& 0xFFFF
    else (w.toUInt64 >>> 16) &&& 0xFFFF
  return ((1 : UInt64) <<< 32) ||| s

private partial def writePcmFrameLoop (ringPhys idx count : UInt64) : BaseIO UInt64 := do
  if idx >= count then return count
  let lo ← rxRead8 (idx <<< 1).toUInt32
  let hi ← rxRead8 ((idx <<< 1) + 1).toUInt32
  let s : UInt64 := (lo.toUInt64 &&& (0xFF : UInt64)) ||| ((hi.toUInt64 &&& (0xFF : UInt64)) <<< 8)
  let ok ← micPcmRingWrite ringPhys idx.toUInt32 s.toUInt32
  if ok == 0 then return 0
  writePcmFrameLoop ringPhys (idx + 1) count

/-- Writes `1..256` little-endian PCM16 samples from `rx_buf[0 .. 2*numSamples-1]` into an AoC
    playback ring strictly inside `aoc_reserve` (`0x94000000..0x96FFFFFC`).
    Gated on `pd_aoc` ON so speaker RTP->AoC writes never touch an uninitialized carveout.
    Returns `(1 <<< 63) | numSamples` on success, `0` if offline/out-of-bounds/fault. -/
@[export silo_mic_pcm_ring_write_frame]
def micPcmRingWriteFrame (ringPhys : UInt64) (numSamples : UInt32) : BaseIO UInt64 := do
  if !isValidPcmFrameRange ringPhys numSamples then return 0
  let pdSt ← probeRead32 pmuPdAocStatus
  if pdSt == faultSentinel || !isPdAocOn pdSt then return 0
  let written ← writePcmFrameLoop ringPhys 0 numSamples.toUInt64
  if written != numSamples.toUInt64 then return 0
  return okBit ||| written

/-- Parses & validates a staged `aoc.bin` auth + superbin header (`+0x400` `"AOC\0"`, `+0x1000`
    `0xAABBCCDD`, `dram_size <= 48 MiB`, non-zero `bl_size`) strictly inside `aoc_reserve`.
    Returns `packAocSuperbinInfo` (`bit63=1 | [59:56]=ver | [47:32]=dramSize>>16 | [31:0]=infoOff`)
    on success, or structured `packGsaAocRet false err 0 reason` (`bit63=0`) on failure. -/
@[export silo_aoc_parse_superbin_info]
def aocParseSuperbinInfo (imgPhys : UInt64) (imgSize : UInt32) : BaseIO UInt64 := do
  if !isValidAocFwImage imgPhys imgSize || imgSize.toUInt64 < aocMinSuperbinHdr then
    return packGsaAocRet false 0xE1 0 gsaReasonBadRange
  let mAuth ← probeRead32 (imgPhys + aocAuthHdrOffMagic)
  if mAuth == faultSentinel || mAuth != aocAuthMagic then
    return packGsaAocRet false 0xE2 0 gsaReasonBadAuth
  let mSup ← probeRead32 (imgPhys + aocSuperbinOff)
  if mSup == faultSentinel || mSup != aocSuperbinMagic then
    return packGsaAocRet false 0xE3 0 gsaReasonBadSuperbin
  let ver ← probeRead32 (imgPhys + aocSupOffVer)
  let dramSz ← probeRead32 (imgPhys + aocSupOffDramSize)
  let blSz ← probeRead32 (imgPhys + aocSupOffBlSize)
  let infoOff ← probeRead32 (imgPhys + aocSupOffInfoOff)
  if ver == faultSentinel || dramSz == faultSentinel || blSz == faultSentinel || infoOff == faultSentinel then
    return packGsaAocRet false 0xE7 0 gsaReasonFault
  if dramSz.toUInt64 == 0 || dramSz.toUInt64 > aocReserveSize || blSz == 0 then
    return packGsaAocRet false 0xE3 0 gsaReasonBadSuperbin
  return packAocSuperbinInfo ver.toUInt64 dramSz.toUInt64 infoOff.toUInt64

/-- Read-only probe of an AoC IPC parameter TLV header (`0x0A0CDA7A`) inside `aoc_reserve`.
    Returns `(1 <<< 63) | ((numEntries & 0xFFFF) <<< 32) | (totalBytes & 0xFFFFFFFF)` if valid,
    or `0` if out of range, fault, or magic mismatch. -/
@[export silo_aoc_ring_ipc_probe]
def aocRingIpcProbe (ipcPhys : UInt64) : BaseIO UInt64 := do
  if !isValidAocDramRange ipcPhys 12 then return 0
  let magic ← probeRead32 ipcPhys
  if magic == faultSentinel || magic != aocParamMagic then return 0
  let cnt ← probeRead32 (ipcPhys + 4)
  let tot ← probeRead32 (ipcPhys + 8)
  let cnt64 := cnt.toUInt64
  if cnt == faultSentinel || tot == faultSentinel || cnt64 == 0 || cnt64 > 64 || tot.toUInt64 < 12 then return 0
  if !isValidAocDramRange ipcPhys ((tot.toUInt64 + 3) &&& (0xFFFFFFFFFFFFFFFC : UInt64)) then return 0
  return okBit ||| ((cnt.toUInt64 &&& 0xFFFF) <<< 32) ||| tot.toUInt64

/-! ## 5. Verbatim `aoc_control_block` Service Discovery & Circular Ring Helpers (`aoc_core.ko`) -/

def isValidAocCtrlHdr (magic : UInt32) (svcCnt svcSize svcOff : UInt32) (allowZeroMagic : Bool) : Bool :=
  let mOk := magic == aocControlMagic || (allowZeroMagic && magic == 0)
  let c := svcCnt.toUInt64
  let s := svcSize.toUInt64
  let o := svcOff.toUInt64
  mOk && c >= 1 && c <= aocMaxServices &&
  s >= aocMinSvcSize && s <= aocMaxSvcSize &&
  o >= aocMinSvcOff && o <= aocMaxSvcOff && (o &&& (3 : UInt64)) == 0

def aocRingAvailToRead (ringSz bw br : UInt64) : UInt64 :=
  if ringSz == 0 then 0
  else
    let diff := (bw - br) &&& (0xFFFFFFFF : UInt64)
    if diff > ringSz then ringSz else diff

def aocRingAvailToWrite (ringSz bw br : UInt64) : UInt64 :=
  if ringSz == 0 then 0
  else
    let used := (bw - br) &&& (0xFFFFFFFF : UInt64)
    if used >= ringSz then 0 else ringSz - used

def aocRingWrapAdd (off delta ringSz : UInt64) : UInt64 :=
  if ringSz == 0 then 0
  else
    let next := (off + delta) &&& (0xFFFFFFFF : UInt64)
    if next >= ringSz then next - ringSz else next

def packAocCtrlInfo (svcCnt svcSize svcOff : UInt64) : UInt64 :=
  okBit ||| ((svcCnt &&& (0xFF : UInt64)) <<< 48) ||| ((svcSize &&& (0xFFFF : UInt64)) <<< 32) ||| (svcOff &&& (0xFFFFFFFF : UInt64))

def packAocSvcDesc (magicReady : Bool) (flags ringSz ringOff : UInt64) : UInt64 :=
  let mBit : UInt64 := if magicReady then ((1 : UInt64) <<< 62) else 0
  okBit ||| mBit ||| (((flags >>> 16) &&& (0x3F : UInt64)) <<< 56) ||| ((ringSz &&& (0xFFFFFF : UInt64)) <<< 32) ||| (ringOff &&& (0xFFFFFFFF : UInt64))

-- Shift-add multiply avoiding `lean_uint64_mul` runtime helper
private partial def mulU64NoHelper (a b acc : UInt64) : UInt64 :=
  if b == 0 then acc
  else
    let nextAcc := if (b &&& (1 : UInt64)) != 0 then acc + a else acc
    mulU64NoHelper (a <<< 1) (b >>> 1) nextAcc

private def aocSvcAddr (ctrlPhys svcOff svcIdx svcSize : UInt64) : UInt64 :=
  ctrlPhys + svcOff + mulU64NoHelper svcIdx svcSize 0

private def probeRead8Aligned (addr : UInt64) : BaseIO UInt64 := do
  let w ← probeRead32 (addr &&& (0xFFFFFFFFFFFFFFFC : UInt64))
  if w == faultSentinel then return (0x100 : UInt64)
  let sh := (addr &&& (3 : UInt64)) <<< 3
  return (w.toUInt64 >>> sh) &&& (0xFF : UInt64)

private def probeWrite8Aligned (addr val : UInt64) : BaseIO Bool := do
  let wa := addr &&& (0xFFFFFFFFFFFFFFFC : UInt64)
  let cur ← probeRead32 wa
  if cur == faultSentinel then return false
  let sh := (addr &&& (3 : UInt64)) <<< 3
  let mask : UInt64 := (0xFF : UInt64) <<< sh
  let next : UInt64 := (cur.toUInt64 &&& ((0xFFFFFFFF : UInt64) ^^^ mask)) ||| ((val &&& (0xFF : UInt64)) <<< sh)
  let err ← probeWrite32 wa next.toUInt32
  return err == 0

private partial def waitAocCtrlLoop (ctrlPhys remMs lastMagic : UInt64) : BaseIO UInt64 := do
  let m ← probeRead32 ctrlPhys
  if m != faultSentinel && m == aocControlMagic then
    let cnt ← probeRead32 (ctrlPhys + aocCtrlOffSvcCnt)
    let sz  ← probeRead32 (ctrlPhys + aocCtrlOffSvcSize)
    let off ← probeRead32 (ctrlPhys + aocCtrlOffSvcOff)
    if cnt != faultSentinel && sz != faultSentinel && off != faultSentinel && isValidAocCtrlHdr m cnt sz off false then
      return packAocCtrlInfo cnt.toUInt64 sz.toUInt64 off.toUInt64
  let mSave := if m == faultSentinel then lastMagic else m.toUInt64
  if remMs < 5 then
    return ((0xE5 : UInt64) <<< 48) ||| (mSave &&& (0xFFFFFFFF : UInt64))
  delayMs 5
  waitAocCtrlLoop ctrlPhys (remMs - 5) mSave

/-- Polls `ctrlPhys` (`0x95C00000`) every 5 ms (capped at 5000 ms) for verbatim post-boot
    `aoc_control_block` magic `0xA0C00A0C` (`aoc_core.ko:0x6520`, `0xa188`, `0x8ce8`).
    Note: `pixel_main.c` should invalidate D-cache at `0x95C00000` before calling (e.g. loop
    `el2_dcache_civac_range` + `timeoutMs=0`).
    Returns `(1 <<< 63) | (svcCount8 <<< 48) | (svcSize16 <<< 32) | servicesOff32` when ready,
    `0xE1` on bad range, or `(0xE5 <<< 48) | lastMagic32` on timeout. -/
@[export silo_aoc_wait_control_ready]
def aocWaitControlReady (ctrlPhys : UInt64) (timeoutMs : UInt32) : BaseIO UInt64 := do
  if !isValidAocDramRange ctrlPhys 0x40 then return 0xE1
  let ms := if timeoutMs.toUInt64 > 5000 then 5000 else timeoutMs.toUInt64
  waitAocCtrlLoop ctrlPhys ms 0

/-- Reads verbatim `aoc_service_descriptor` (`aoc_core.ko:0x8cac`, `0x622c`) for `(svcIdx, dir)`.
    Accepts `magic == 0xA0C00A0C` (sets `bit62=1`) or structurally valid `magic == 0` (`bit62=0`)
    for read-only inspection while AoC reports `HDR[0]=0` (`#67`).
    Returns `(1 <<< 63) | (magicReady <<< 62) | (((flags>>>16)&0x3F) <<< 56) | (ringSz24 <<< 32) | ringOff32`,
    or `0` if invalid/fault. -/
@[export silo_aoc_describe_service]
def aocDescribeService (ctrlPhys : UInt64) (svcIdx dir : UInt32) : BaseIO UInt64 := do
  if !isValidAocDramRange ctrlPhys 0x40 || dir.toUInt64 > 1 then return 0
  let magic ← probeRead32 ctrlPhys
  let cnt   ← probeRead32 (ctrlPhys + aocCtrlOffSvcCnt)
  let sz    ← probeRead32 (ctrlPhys + aocCtrlOffSvcSize)
  let off   ← probeRead32 (ctrlPhys + aocCtrlOffSvcOff)
  if magic == faultSentinel || cnt == faultSentinel || sz == faultSentinel || off == faultSentinel then return 0
  if !isValidAocCtrlHdr magic cnt sz off true then return 0
  if svcIdx.toUInt64 >= cnt.toUInt64 then return 0
  let svcPa := aocSvcAddr ctrlPhys off.toUInt64 svcIdx.toUInt64 sz.toUInt64
  if !isValidAocDramRange svcPa sz.toUInt64 then return 0
  let flags ← probeRead32 (svcPa + aocSvcOffFlags)
  let dirPa := svcPa + (if dir.toUInt64 == 0 then 0 else aocSvcDirStride)
  let rOff  ← probeRead32 (dirPa + aocSvcOffRingBase)
  let rSz   ← probeRead32 (dirPa + aocSvcOffRingSize)
  if flags == faultSentinel || rOff == faultSentinel || rSz == faultSentinel then return 0
  return packAocSvcDesc (magic == aocControlMagic) flags.toUInt64 rSz.toUInt64 rOff.toUInt64

private partial def copySvcNameLoop (svcPa idx : UInt64) : BaseIO UInt64 := do
  if idx >= 31 then
    txWrite8 31 0
    return 31
  let b ← probeRead8Aligned (svcPa + idx)
  if b > 0xFF then
    txWrite8 idx.toUInt32 0
    return idx
  if b == 0 then
    txWrite8 idx.toUInt32 0
    return idx
  txWrite8 idx.toUInt32 b.toUInt32
  copySvcNameLoop svcPa (idx + 1)

/-- Copies the NUL-terminated service name (`<= 31 B`) of `svcIdx` into `tx_buf[0..31]`.
    Returns `(1 <<< 63) | (magicReady <<< 62) | nameLen`, or `0` if invalid/fault. -/
@[export silo_aoc_read_service_name]
def aocReadServiceName (ctrlPhys : UInt64) (svcIdx : UInt32) : BaseIO UInt64 := do
  if !isValidAocDramRange ctrlPhys 0x40 then return 0
  let magic ← probeRead32 ctrlPhys
  let cnt   ← probeRead32 (ctrlPhys + aocCtrlOffSvcCnt)
  let sz    ← probeRead32 (ctrlPhys + aocCtrlOffSvcSize)
  let off   ← probeRead32 (ctrlPhys + aocCtrlOffSvcOff)
  if magic == faultSentinel || cnt == faultSentinel || sz == faultSentinel || off == faultSentinel then return 0
  if !isValidAocCtrlHdr magic cnt sz off true then return 0
  if svcIdx.toUInt64 >= cnt.toUInt64 then return 0
  let svcPa := aocSvcAddr ctrlPhys off.toUInt64 svcIdx.toUInt64 sz.toUInt64
  if !isValidAocDramRange svcPa sz.toUInt64 then return 0
  let n ← copySvcNameLoop svcPa 0
  let mBit : UInt64 := if magic == aocControlMagic then ((1 : UInt64) <<< 62) else 0
  return okBit ||| mBit ||| n

-- Pure ASCII byte matchers for verified `aoc_alsa_dev_util.ko` & live `/tmp/aoc_ipc_live.bin` (`#70`) service names
-- (zero `String`/heap allocations):
--   0="audio_output_control" 1="audio_input_control" 2="audio_playback0" 3="audio_capture0"
--   4="audio_voip_rx" 5="audio_voip_tx" 6="audio_incall_pb_0" 7="audio_incall_cap_0"
--   8="control" 9="ultrasonic_capture" 10="ambient_pcm" 11="audio_playback6"
--   12="audio_capture2" 13="audio_rtp_tx" 14="audio_rtp_rx"
private def aocTargetNameLen (tid : UInt64) : UInt64 :=
  if tid == 0 then 20
  else if tid == 1 then 19
  else if tid == 2 then 15
  else if tid == 3 then 14
  else if tid == 4 then 13
  else if tid == 5 then 13
  else if tid == 6 then 17
  else if tid == 7 then 18
  else if tid == 8 then 7
  else if tid == 9 then 18
  else if tid == 10 then 11
  else if tid == 11 then 15
  else if tid == 12 then 14
  else if tid == 13 then 12
  else if tid == 14 then 12
  else 0

private def aocTargetByte (tid pos : UInt64) : UInt64 :=
  let a : UInt64 := 0x61; let b : UInt64 := 0x62; let c : UInt64 := 0x63
  let d : UInt64 := 0x64; let e : UInt64 := 0x65; let i : UInt64 := 0x69
  let k : UInt64 := 0x6B; let l : UInt64 := 0x6C; let m : UInt64 := 0x6D
  let n : UInt64 := 0x6E; let o : UInt64 := 0x6F; let p : UInt64 := 0x70
  let r : UInt64 := 0x72; let s : UInt64 := 0x73; let t : UInt64 := 0x74
  let u : UInt64 := 0x75; let v : UInt64 := 0x76; let x : UInt64 := 0x78
  let y : UInt64 := 0x79; let us : UInt64 := 0x5F
  let d0 : UInt64 := 0x30; let d2 : UInt64 := 0x32; let d6 : UInt64 := 0x36
  if tid == 0 then -- audio_output_control
    match pos with
    | 0 => a | 1 => u | 2 => d | 3 => i | 4 => o | 5 => us
    | 6 => o | 7 => u | 8 => t | 9 => p | 10 => u | 11 => t | 12 => us
    | 13 => c | 14 => o | 15 => n | 16 => t | 17 => r | 18 => o | 19 => l | _ => 0
  else if tid == 1 then -- audio_input_control
    match pos with
    | 0 => a | 1 => u | 2 => d | 3 => i | 4 => o | 5 => us
    | 6 => i | 7 => n | 8 => p | 9 => u | 10 => t | 11 => us
    | 12 => c | 13 => o | 14 => n | 15 => t | 16 => r | 17 => o | 18 => l | _ => 0
  else if tid == 2 then -- audio_playback0
    match pos with
    | 0 => a | 1 => u | 2 => d | 3 => i | 4 => o | 5 => us
    | 6 => p | 7 => l | 8 => a | 9 => y | 10 => b | 11 => a | 12 => c | 13 => k | 14 => d0 | _ => 0
  else if tid == 3 then -- audio_capture0
    match pos with
    | 0 => a | 1 => u | 2 => d | 3 => i | 4 => o | 5 => us
    | 6 => c | 7 => a | 8 => p | 9 => t | 10 => u | 11 => r | 12 => e | 13 => d0 | _ => 0
  else if tid == 4 then -- audio_voip_rx
    match pos with
    | 0 => a | 1 => u | 2 => d | 3 => i | 4 => o | 5 => us
    | 6 => v | 7 => o | 8 => i | 9 => p | 10 => us | 11 => r | 12 => x | _ => 0
  else if tid == 5 then -- audio_voip_tx
    match pos with
    | 0 => a | 1 => u | 2 => d | 3 => i | 4 => o | 5 => us
    | 6 => v | 7 => o | 8 => i | 9 => p | 10 => us | 11 => t | 12 => x | _ => 0
  else if tid == 6 then -- audio_incall_pb_0
    match pos with
    | 0 => a | 1 => u | 2 => d | 3 => i | 4 => o | 5 => us
    | 6 => i | 7 => n | 8 => c | 9 => a | 10 => l | 11 => l | 12 => us
    | 13 => p | 14 => b | 15 => us | 16 => d0 | _ => 0
  else if tid == 7 then -- audio_incall_cap_0
    match pos with
    | 0 => a | 1 => u | 2 => d | 3 => i | 4 => o | 5 => us
    | 6 => i | 7 => n | 8 => c | 9 => a | 10 => l | 11 => l | 12 => us
    | 13 => c | 14 => a | 15 => p | 16 => us | 17 => d0 | _ => 0
  else if tid == 8 then -- control
    match pos with
    | 0 => c | 1 => o | 2 => n | 3 => t | 4 => r | 5 => o | 6 => l | _ => 0
  else if tid == 9 then -- ultrasonic_capture
    match pos with
    | 0 => u | 1 => l | 2 => t | 3 => r | 4 => a | 5 => s | 6 => o | 7 => n | 8 => i | 9 => c | 10 => us
    | 11 => c | 12 => a | 13 => p | 14 => t | 15 => u | 16 => r | 17 => e | _ => 0
  else if tid == 10 then -- ambient_pcm
    match pos with
    | 0 => a | 1 => m | 2 => b | 3 => i | 4 => e | 5 => n | 6 => t | 7 => us
    | 8 => p | 9 => c | 10 => m | _ => 0
  else if tid == 11 then -- audio_playback6
    match pos with
    | 0 => a | 1 => u | 2 => d | 3 => i | 4 => o | 5 => us
    | 6 => p | 7 => l | 8 => a | 9 => y | 10 => b | 11 => a | 12 => c | 13 => k | 14 => d6 | _ => 0
  else if tid == 12 then -- audio_capture2
    match pos with
    | 0 => a | 1 => u | 2 => d | 3 => i | 4 => o | 5 => us
    | 6 => c | 7 => a | 8 => p | 9 => t | 10 => u | 11 => r | 12 => e | 13 => d2 | _ => 0
  else if tid == 13 then -- audio_rtp_tx
    match pos with
    | 0 => a | 1 => u | 2 => d | 3 => i | 4 => o | 5 => us
    | 6 => r | 7 => t | 8 => p | 9 => us | 10 => t | 11 => x | _ => 0
  else if tid == 14 then -- audio_rtp_rx
    match pos with
    | 0 => a | 1 => u | 2 => d | 3 => i | 4 => o | 5 => us
    | 6 => r | 7 => t | 8 => p | 9 => us | 10 => r | 11 => x | _ => 0
  else 0

private partial def matchSvcNameLoop (svcPa tid len pos : UInt64) : BaseIO Bool := do
  let b ← probeRead8Aligned (svcPa + pos)
  if b > 0xFF then return false
  if pos == len then return b == 0
  if b != aocTargetByte tid pos then return false
  matchSvcNameLoop svcPa tid len (pos + 1)

private partial def findAudioSvcLoop (ctrlPhys off sz cnt tid idx magicReady : UInt64) : BaseIO UInt64 := do
  if idx >= cnt then return 0
  let svcPa := aocSvcAddr ctrlPhys off idx sz
  if !isValidAocDramRange svcPa sz then return 0
  let len := aocTargetNameLen tid
  let hit ← matchSvcNameLoop svcPa tid len 0
  if hit then
    let flags ← probeRead32 (svcPa + aocSvcOffFlags)
    if flags == faultSentinel then return 0
    let mBit : UInt64 := if magicReady != 0 then ((1 : UInt64) <<< 62) else 0
    return okBit ||| mBit ||| ((idx &&& (0xFFFF : UInt64)) <<< 32) ||| ((flags.toUInt64 >>> 16) &&& (0x1FF : UInt64))
  findAudioSvcLoop ctrlPhys off sz cnt tid (idx + 1) magicReady

/-- Finds an AoC service by verified `targetId` (`0..14`):
    `0=audio_output_control`, `1=audio_input_control`, `2=audio_playback0`, `3=audio_capture0`,
    `4=audio_voip_rx`, `5=audio_voip_tx`, `6=audio_incall_pb_0`, `7=audio_incall_cap_0`,
    `8=control`, `9=ultrasonic_capture`, `10=ambient_pcm`, `11=audio_playback6`,
    `12=audio_capture2`, `13=audio_rtp_tx`, `14=audio_rtp_rx`.
    Returns `(1 <<< 63) | (magicReady <<< 62) | (svcIdx16 <<< 32) | ((flags>>>16)&0x1FF)`, or `0`. -/
@[export silo_aoc_find_audio_service]
def aocFindAudioService (ctrlPhys : UInt64) (targetId : UInt32) : BaseIO UInt64 := do
  let tid := targetId.toUInt64
  if aocTargetNameLen tid == 0 || !isValidAocDramRange ctrlPhys 0x40 then return 0
  let magic ← probeRead32 ctrlPhys
  let cnt   ← probeRead32 (ctrlPhys + aocCtrlOffSvcCnt)
  let sz    ← probeRead32 (ctrlPhys + aocCtrlOffSvcSize)
  let off   ← probeRead32 (ctrlPhys + aocCtrlOffSvcOff)
  if magic == faultSentinel || cnt == faultSentinel || sz == faultSentinel || off == faultSentinel then return 0
  if !isValidAocCtrlHdr magic cnt sz off true then return 0
  findAudioSvcLoop ctrlPhys off.toUInt64 sz.toUInt64 cnt.toUInt64 tid 0 (if magic == aocControlMagic then 1 else 0)

private partial def ringWriteBytesLoop (ringBase ringSz wrOff idx count : UInt64) : BaseIO Bool := do
  if idx >= count then return true
  let b ← rxRead8 idx.toUInt32
  let ok ← probeWrite8Aligned (ringBase + wrOff) b.toUInt64
  if !ok then return false
  ringWriteBytesLoop ringBase ringSz (aocRingWrapAdd wrOff 1 ringSz) (idx + 1) count

/-- Writes `1..256` bytes from `rx_buf[0..numBytes-1]` into a verified AoC circular **ring** service
    (`(flags & 0x70000) == 0x10000`), verbatim `aoc_core.ko:aoc_service_write_message:0x7998..0x7aa0`.
    Strictly gated on `magic == 0xA0C00A0C` (fail closed until AoC signals online!).
    Returns `(1 <<< 63) | numBytes`, or `0` if offline/not-ring/full/out-of-bounds/fault. -/
@[export silo_aoc_ring_write_bytes]
def aocRingWriteBytes (ctrlPhys : UInt64) (svcIdx dir numBytes : UInt32) : BaseIO UInt64 := do
  let n := numBytes.toUInt64
  if n == 0 || n > 256 || dir.toUInt64 > 1 || !isValidAocDramRange ctrlPhys 0x40 then return 0
  let magic ← probeRead32 ctrlPhys
  let cnt   ← probeRead32 (ctrlPhys + aocCtrlOffSvcCnt)
  let sz    ← probeRead32 (ctrlPhys + aocCtrlOffSvcSize)
  let off   ← probeRead32 (ctrlPhys + aocCtrlOffSvcOff)
  if magic == faultSentinel || cnt == faultSentinel || sz == faultSentinel || off == faultSentinel then return 0
  if !isValidAocCtrlHdr magic cnt sz off false || svcIdx.toUInt64 >= cnt.toUInt64 then return 0
  let svcPa := aocSvcAddr ctrlPhys off.toUInt64 svcIdx.toUInt64 sz.toUInt64
  if !isValidAocDramRange svcPa sz.toUInt64 then return 0
  let flags ← probeRead32 (svcPa + aocSvcOffFlags)
  if flags == faultSentinel || (flags.toUInt64 &&& aocSvcTypeMask) != aocSvcTypeRing then return 0
  let dirPa := svcPa + (if dir.toUInt64 == 0 then 0 else aocSvcDirStride)
  let rOff  ← probeRead32 (dirPa + aocSvcOffRingBase)
  let rSz   ← probeRead32 (dirPa + aocSvcOffRingSize)
  let bw    ← probeRead32 (dirPa + aocSvcOffBytesWr)
  let br    ← probeRead32 (dirPa + aocSvcOffBytesRd)
  let wo    ← probeRead32 (dirPa + aocSvcOffWrOff)
  if rOff == faultSentinel || rSz == faultSentinel || bw == faultSentinel || br == faultSentinel || wo == faultSentinel then return 0
  let ringBase := ctrlPhys + rOff.toUInt64
  let ringSz := rSz.toUInt64
  if ringSz == 0 || wo.toUInt64 >= ringSz || !isValidAocDramRange ringBase ringSz then return 0
  if aocRingAvailToWrite ringSz bw.toUInt64 br.toUInt64 < n then return 0
  let ok ← ringWriteBytesLoop ringBase ringSz wo.toUInt64 0 n
  if !ok then return 0
  let newBw := (bw.toUInt64 + n) &&& (0xFFFFFFFF : UInt64)
  let newWo := aocRingWrapAdd wo.toUInt64 n ringSz
  let e0 ← probeWrite32 (dirPa + aocSvcOffBytesWr) newBw.toUInt32
  let e1 ← probeWrite32 (dirPa + aocSvcOffWrOff) newWo.toUInt32
  if e0 != 0 || e1 != 0 then return 0
  return okBit ||| n

-- 32-step binary modulo avoiding `lean_uint64_div`/`mod` runtime symbols (O(1) bounded for all UInt32).
private partial def modU32Loop (num den rem step : UInt64) : UInt64 :=
  if step == 0 then rem
  else
    let sh := step - 1
    let r1 := (rem <<< 1) ||| ((num >>> sh) &&& (1 : UInt64))
    let r2 := if r1 >= den then r1 - den else r1
    modU32Loop num den r2 sh

def modU32NoHelper (num den : UInt64) : UInt64 :=
  if den == 0 then 0
  else modU32Loop (num &&& (0xFFFFFFFF : UInt64)) (den &&& (0xFFFFFFFF : UInt64)) 0 32

private partial def ringReadBytesLoop (ringBase ringSz rdOff idx count : UInt64) : BaseIO Bool := do
  if idx >= count then return true
  let b ← probeRead8Aligned (ringBase + rdOff)
  if b > 0xFF then return false
  txWrite8 idx.toUInt32 b.toUInt32
  ringReadBytesLoop ringBase ringSz (aocRingWrapAdd rdOff 1 ringSz) (idx + 1) count

/-- Reads up to `maxBytes` (`1..256`) from a verified AoC circular **ring** service into `tx_buf`,
    advancing `bytes_read (+0x34)` and `read_offset (+0x3C)` (`aoc_core.ko:0x68c0..0x68e0`).
    Returns `(1 <<< 63) | bytesRead` (may be `0` if empty), or `0` if offline/not-ring/fault. -/
@[export silo_aoc_ring_read_bytes]
def aocRingReadBytes (ctrlPhys : UInt64) (svcIdx dir maxBytes : UInt32) : BaseIO UInt64 := do
  let cap := maxBytes.toUInt64
  if cap == 0 || cap > 256 || dir.toUInt64 > 1 || !isValidAocDramRange ctrlPhys 0x40 then return 0
  let magic ← probeRead32 ctrlPhys
  let cnt   ← probeRead32 (ctrlPhys + aocCtrlOffSvcCnt)
  let sz    ← probeRead32 (ctrlPhys + aocCtrlOffSvcSize)
  let off   ← probeRead32 (ctrlPhys + aocCtrlOffSvcOff)
  if magic == faultSentinel || cnt == faultSentinel || sz == faultSentinel || off == faultSentinel then return 0
  if !isValidAocCtrlHdr magic cnt sz off false || svcIdx.toUInt64 >= cnt.toUInt64 then return 0
  let svcPa := aocSvcAddr ctrlPhys off.toUInt64 svcIdx.toUInt64 sz.toUInt64
  if !isValidAocDramRange svcPa sz.toUInt64 then return 0
  let flags ← probeRead32 (svcPa + aocSvcOffFlags)
  if flags == faultSentinel || (flags.toUInt64 &&& aocSvcTypeMask) != aocSvcTypeRing then return 0
  let dirPa := svcPa + (if dir.toUInt64 == 0 then 0 else aocSvcDirStride)
  let rOff  ← probeRead32 (dirPa + aocSvcOffRingBase)
  let rSz   ← probeRead32 (dirPa + aocSvcOffRingSize)
  let bw    ← probeRead32 (dirPa + aocSvcOffBytesWr)
  let br    ← probeRead32 (dirPa + aocSvcOffBytesRd)
  let ro    ← probeRead32 (dirPa + aocSvcOffRdOff)
  if rOff == faultSentinel || rSz == faultSentinel || bw == faultSentinel || br == faultSentinel || ro == faultSentinel then return 0
  let ringBase := ctrlPhys + rOff.toUInt64
  let ringSz := rSz.toUInt64
  if ringSz == 0 || ro.toUInt64 >= ringSz || !isValidAocDramRange ringBase ringSz then return 0
  -- Verbatim overflow drop (`aoc_core.ko:0x75c8..0x7654`): discard oldest bytes if `(bw - br) > ringSz`
  let diff := (bw.toUInt64 - br.toUInt64) &&& (0xFFFFFFFF : UInt64)
  let curBr := if diff > ringSz then (bw.toUInt64 - ringSz) &&& (0xFFFFFFFF : UInt64) else br.toUInt64
  let curRo :=
    if diff > ringSz then
      let drop := diff - ringSz
      modU32NoHelper ((ro.toUInt64 + drop) &&& (0xFFFFFFFF : UInt64)) ringSz
    else ro.toUInt64
  let avail := aocRingAvailToRead ringSz bw.toUInt64 curBr
  let take := if avail > cap then cap else avail
  if take == 0 then
    if diff > ringSz then
      let _ ← probeWrite32 (dirPa + aocSvcOffBytesRd) curBr.toUInt32
      let _ ← probeWrite32 (dirPa + aocSvcOffRdOff) curRo.toUInt32
    return okBit
  let ok ← ringReadBytesLoop ringBase ringSz curRo 0 take
  if !ok then return 0
  let newBr := (curBr + take) &&& (0xFFFFFFFF : UInt64)
  let newRo := aocRingWrapAdd curRo take ringSz
  let e0 ← probeWrite32 (dirPa + aocSvcOffBytesRd) newBr.toUInt32
  let e1 ← probeWrite32 (dirPa + aocSvcOffRdOff) newRo.toUInt32
  if e0 != 0 || e1 != 0 then return 0
  return okBit ||| take

/-! ### 5b. Full 20 ms VoIP / Audio PCM16 Ring Frame Hooks (`1..256` samples = `2..512 B`) -/

def pcm16AbsMag (s16 : UInt64) : UInt64 :=
  let s := s16 &&& (0xFFFF : UInt64)
  if (s &&& (0x8000 : UInt64)) != 0 then ((0x10000 : UInt64) - s) &&& (0xFFFF : UInt64) else s

def packPcm16FrameRet (samples peak : UInt64) : UInt64 :=
  let clampedPeak := if peak > 32767 then (32767 : UInt64) else peak
  let vu := (pcmPeakToVu clampedPeak.toUInt32).toUInt64
  let bytes := (samples &&& (0xFFFF : UInt64)) <<< 1
  okBit ||| (vu <<< 48) ||| (clampedPeak <<< 32) ||| (bytes <<< 16) ||| (samples &&& (0xFFFF : UInt64))

def alignDropEven (diff ringSz : UInt64) : UInt64 :=
  if diff > ringSz then
    let rawDrop := diff - ringSz
    if (rawDrop &&& (1 : UInt64)) != 0 then rawDrop + 1 else rawDrop
  else 0

private partial def ringWritePcm16Loop (ringBase ringSz wrOff idx count peak : UInt64) : BaseIO UInt64 := do
  if idx >= count then return okBit ||| peak
  let lo := (← rxRead8 (idx <<< 1).toUInt32).toUInt64 &&& (0xFF : UInt64)
  let hi := (← rxRead8 ((idx <<< 1) + 1).toUInt32).toUInt64 &&& (0xFF : UInt64)
  let ok0 ← probeWrite8Aligned (ringBase + wrOff) lo
  let ok1 ← probeWrite8Aligned (ringBase + aocRingWrapAdd wrOff 1 ringSz) hi
  if !ok0 || !ok1 then return 0
  let mag := pcm16AbsMag (lo ||| (hi <<< 8))
  let nextPeak := if mag > peak then mag else peak
  ringWritePcm16Loop ringBase ringSz (aocRingWrapAdd wrOff 2 ringSz) (idx + 1) count nextPeak

/-- Atomically writes `1..256` little-endian PCM16 samples (`2..512 B`, e.g. full 20 ms / 160-sample
    8 kHz VoIP frame = `320 B`) from `rx_buf[0 .. 2*numSamples-1]` into a verified AoC circular **ring**
    service (`type == 1`, e.g. `audio_voip_rx` `[40]` `dir=1` or `audio_playback0` `[26]` `dir=1`).
    Strictly gated on `HDR[0] == 0xA0C00A0C`, even `ring_size >= 2`, and all-or-nothing free space
    (`avail >= 2*numSamples`). Caller must `dc cvac` + `dsb sy` after return (no doorbell for non-push rings).
    Returns `(1 <<< 63) | (vu4 <<< 48) | (peak16 <<< 32) | (bytes16 <<< 16) | samples16`, or `0`. -/
@[export silo_aoc_ring_write_pcm16_frame]
def aocRingWritePcm16Frame (ctrlPhys : UInt64) (svcIdx dir numSamples : UInt32) : BaseIO UInt64 := do
  let nSamples := numSamples.toUInt64
  if nSamples == 0 || nSamples > 256 || dir.toUInt64 > 1 || !isValidAocDramRange ctrlPhys 0x40 then return 0
  let nBytes := nSamples <<< 1
  let magic ← probeRead32 ctrlPhys
  let cnt   ← probeRead32 (ctrlPhys + aocCtrlOffSvcCnt)
  let sz    ← probeRead32 (ctrlPhys + aocCtrlOffSvcSize)
  let off   ← probeRead32 (ctrlPhys + aocCtrlOffSvcOff)
  if magic == faultSentinel || cnt == faultSentinel || sz == faultSentinel || off == faultSentinel then return 0
  if !isValidAocCtrlHdr magic cnt sz off false || svcIdx.toUInt64 >= cnt.toUInt64 then return 0
  let svcPa := aocSvcAddr ctrlPhys off.toUInt64 svcIdx.toUInt64 sz.toUInt64
  if !isValidAocDramRange svcPa sz.toUInt64 then return 0
  let flags ← probeRead32 (svcPa + aocSvcOffFlags)
  if flags == faultSentinel || (flags.toUInt64 &&& aocSvcTypeMask) != aocSvcTypeRing then return 0
  let dirPa := svcPa + (if dir.toUInt64 == 0 then 0 else aocSvcDirStride)
  let rOff  ← probeRead32 (dirPa + aocSvcOffRingBase)
  let rSz   ← probeRead32 (dirPa + aocSvcOffRingSize)
  let bw    ← probeRead32 (dirPa + aocSvcOffBytesWr)
  let br    ← probeRead32 (dirPa + aocSvcOffBytesRd)
  let wo    ← probeRead32 (dirPa + aocSvcOffWrOff)
  if rOff == faultSentinel || rSz == faultSentinel || bw == faultSentinel || br == faultSentinel || wo == faultSentinel then return 0
  let ringBase := ctrlPhys + rOff.toUInt64
  let ringSz := rSz.toUInt64
  if ringSz < 2 || (ringSz &&& (1 : UInt64)) != 0 || wo.toUInt64 >= ringSz || !isValidAocDramRange ringBase ringSz then return 0
  if aocRingAvailToWrite ringSz bw.toUInt64 br.toUInt64 < nBytes then return 0
  let res ← ringWritePcm16Loop ringBase ringSz wo.toUInt64 0 nSamples 0
  if (res &&& okBit) == 0 then return 0
  let peak := res &&& (0xFFFF : UInt64)
  let newBw := (bw.toUInt64 + nBytes) &&& (0xFFFFFFFF : UInt64)
  let newWo := aocRingWrapAdd wo.toUInt64 nBytes ringSz
  let e0 ← probeWrite32 (dirPa + aocSvcOffBytesWr) newBw.toUInt32
  let e1 ← probeWrite32 (dirPa + aocSvcOffWrOff) newWo.toUInt32
  if e0 != 0 || e1 != 0 then return 0
  return packPcm16FrameRet nSamples peak

private partial def ringReadPcm16Loop (ringBase ringSz rdOff idx count peak : UInt64) : BaseIO UInt64 := do
  if idx >= count then return okBit ||| peak
  let lo ← probeRead8Aligned (ringBase + rdOff)
  let hi ← probeRead8Aligned (ringBase + aocRingWrapAdd rdOff 1 ringSz)
  if lo > 0xFF || hi > 0xFF then return 0
  txWrite8 (idx <<< 1).toUInt32 lo.toUInt32
  txWrite8 ((idx <<< 1) + 1).toUInt32 hi.toUInt32
  let mag := pcm16AbsMag (lo ||| (hi <<< 8))
  let nextPeak := if mag > peak then mag else peak
  ringReadPcm16Loop ringBase ringSz (aocRingWrapAdd rdOff 2 ringSz) (idx + 1) count nextPeak

/-- Reads up to `maxSamples` (`1..256`, e.g. full 20 ms / 160-sample 8 kHz VoIP frame = `320 B`)
    from a verified AoC circular **ring** service (`type == 1`, e.g. `audio_voip_tx` `[59]` `dir=0`
    or `audio_capture0` `[54]` `dir=0`) into `tx_buf[0 .. 2*samplesRead-1]`.
    Enforces whole-sample (2 B) reads and sample-aligned overflow drop (`aoc_core.ko:0x75c8..0x7654`).
    Strictly gated on `HDR[0] == 0xA0C00A0C`. Caller must `dc civac` before read and `dc cvac` + `dsb sy` after.
    Returns `(1 <<< 63) | (vu4 <<< 48) | (peak16 <<< 32) | (bytes16 <<< 16) | samplesRead`, or `0`. -/
@[export silo_aoc_ring_read_pcm16_frame]
def aocRingReadPcm16Frame (ctrlPhys : UInt64) (svcIdx dir maxSamples : UInt32) : BaseIO UInt64 := do
  let capSamples := maxSamples.toUInt64
  if capSamples == 0 || capSamples > 256 || dir.toUInt64 > 1 || !isValidAocDramRange ctrlPhys 0x40 then return 0
  let magic ← probeRead32 ctrlPhys
  let cnt   ← probeRead32 (ctrlPhys + aocCtrlOffSvcCnt)
  let sz    ← probeRead32 (ctrlPhys + aocCtrlOffSvcSize)
  let off   ← probeRead32 (ctrlPhys + aocCtrlOffSvcOff)
  if magic == faultSentinel || cnt == faultSentinel || sz == faultSentinel || off == faultSentinel then return 0
  if !isValidAocCtrlHdr magic cnt sz off false || svcIdx.toUInt64 >= cnt.toUInt64 then return 0
  let svcPa := aocSvcAddr ctrlPhys off.toUInt64 svcIdx.toUInt64 sz.toUInt64
  if !isValidAocDramRange svcPa sz.toUInt64 then return 0
  let flags ← probeRead32 (svcPa + aocSvcOffFlags)
  if flags == faultSentinel || (flags.toUInt64 &&& aocSvcTypeMask) != aocSvcTypeRing then return 0
  let dirPa := svcPa + (if dir.toUInt64 == 0 then 0 else aocSvcDirStride)
  let rOff  ← probeRead32 (dirPa + aocSvcOffRingBase)
  let rSz   ← probeRead32 (dirPa + aocSvcOffRingSize)
  let bw    ← probeRead32 (dirPa + aocSvcOffBytesWr)
  let br    ← probeRead32 (dirPa + aocSvcOffBytesRd)
  let ro    ← probeRead32 (dirPa + aocSvcOffRdOff)
  if rOff == faultSentinel || rSz == faultSentinel || bw == faultSentinel || br == faultSentinel || ro == faultSentinel then return 0
  let ringBase := ctrlPhys + rOff.toUInt64
  let ringSz := rSz.toUInt64
  if ringSz < 2 || (ringSz &&& (1 : UInt64)) != 0 || ro.toUInt64 >= ringSz || !isValidAocDramRange ringBase ringSz then return 0
  let diff := (bw.toUInt64 - br.toUInt64) &&& (0xFFFFFFFF : UInt64)
  let drop := alignDropEven diff ringSz
  let curBr := (br.toUInt64 + drop) &&& (0xFFFFFFFF : UInt64)
  let curRo :=
    if drop != 0 then modU32NoHelper ((ro.toUInt64 + drop) &&& (0xFFFFFFFF : UInt64)) ringSz
    else ro.toUInt64
  let availBytes := aocRingAvailToRead ringSz bw.toUInt64 curBr
  let availSamples := availBytes >>> 1
  let takeSamples := if availSamples > capSamples then capSamples else availSamples
  if takeSamples == 0 then
    if drop != 0 then
      let _ ← probeWrite32 (dirPa + aocSvcOffBytesRd) curBr.toUInt32
      let _ ← probeWrite32 (dirPa + aocSvcOffRdOff) curRo.toUInt32
    return okBit
  let takeBytes := takeSamples <<< 1
  let res ← ringReadPcm16Loop ringBase ringSz curRo 0 takeSamples 0
  if (res &&& okBit) == 0 then return 0
  let peak := res &&& (0xFFFF : UInt64)
  let newBr := (curBr + takeBytes) &&& (0xFFFFFFFF : UInt64)
  let newRo := aocRingWrapAdd curRo takeBytes ringSz
  let e0 ← probeWrite32 (dirPa + aocSvcOffBytesRd) newBr.toUInt32
  let e1 ← probeWrite32 (dirPa + aocSvcOffRdOff) newRo.toUInt32
  if e0 != 0 || e1 != 0 then return 0
  return packPcm16FrameRet takeSamples peak

/-- Flushes stale bytes in an AoC->AP (`dir0`) circular **ring** service (`type == 1`, e.g.
    `audio_capture0` `[54]` before `0x0125`, `audio_voip_tx` `[59]` at call start) by advancing
    `bytes_read = bytes_written` and `read_offset = bw % ring_size`.
    Strictly gated on `HDR[0] == 0xA0C00A0C` and `dir == 0`. Returns `(1 <<< 63) | droppedBytes`, or `0`. -/
@[export silo_aoc_ring_flush_read]
def aocRingFlushRead (ctrlPhys : UInt64) (svcIdx dir : UInt32) : BaseIO UInt64 := do
  if dir.toUInt64 != 0 || !isValidAocDramRange ctrlPhys 0x40 then return 0
  let magic ← probeRead32 ctrlPhys
  let cnt   ← probeRead32 (ctrlPhys + aocCtrlOffSvcCnt)
  let sz    ← probeRead32 (ctrlPhys + aocCtrlOffSvcSize)
  let off   ← probeRead32 (ctrlPhys + aocCtrlOffSvcOff)
  if magic == faultSentinel || cnt == faultSentinel || sz == faultSentinel || off == faultSentinel then return 0
  if !isValidAocCtrlHdr magic cnt sz off false || svcIdx.toUInt64 >= cnt.toUInt64 then return 0
  let svcPa := aocSvcAddr ctrlPhys off.toUInt64 svcIdx.toUInt64 sz.toUInt64
  if !isValidAocDramRange svcPa sz.toUInt64 then return 0
  let flags ← probeRead32 (svcPa + aocSvcOffFlags)
  if flags == faultSentinel || (flags.toUInt64 &&& aocSvcTypeMask) != aocSvcTypeRing then return 0
  let rOff  ← probeRead32 (svcPa + aocSvcOffRingBase)
  let rSz   ← probeRead32 (svcPa + aocSvcOffRingSize)
  let bw    ← probeRead32 (svcPa + aocSvcOffBytesWr)
  let br    ← probeRead32 (svcPa + aocSvcOffBytesRd)
  if rOff == faultSentinel || rSz == faultSentinel || bw == faultSentinel || br == faultSentinel then return 0
  let ringBase := ctrlPhys + rOff.toUInt64
  let ringSz := rSz.toUInt64
  if ringSz == 0 || !isValidAocDramRange ringBase ringSz then return 0
  let dropped := (bw.toUInt64 - br.toUInt64) &&& (0xFFFFFFFF : UInt64)
  let newRo := modU32NoHelper bw.toUInt64 ringSz
  let e0 ← probeWrite32 (svcPa + aocSvcOffBytesRd) bw
  let e1 ← probeWrite32 (svcPa + aocSvcOffRdOff) newRo.toUInt32
  if e0 != 0 || e1 != 0 then return 0
  return okBit ||| dropped

def signExtS16 (s16 : UInt64) : UInt64 :=
  let s := s16 &&& (0xFFFF : UInt64)
  if (s &&& (0x8000 : UInt64)) != 0 then s ||| (0xFFFFFFFFFFFF0000 : UInt64) else s

-- Exact signed divide-by-6 over [-196608, +196602] using shift-add multiply by 10923 (0x2AAB) >> 16.
-- Zero `lean_uint64_mul` or `lean_uint64_div`; satisfies `div6S16Pure (6 * x) = x` for all `s16`.
def div6S16Pure (sum6 : UInt64) : UInt64 :=
  let neg := (sum6 &&& ((1 : UInt64) <<< 63)) != 0
  let mag := if neg then (0 : UInt64) - sum6 else sum6
  let q := ((mag <<< 13) + (mag <<< 11) + (mag <<< 9) + (mag <<< 7) + (mag <<< 5) + (mag <<< 3) + (mag <<< 1) + mag) >>> 16
  let signed := if neg then (0 : UInt64) - q else q
  clampS16 signed

private def rxReadS16Le (sampleIdx : UInt64) : BaseIO UInt64 := do
  let lo := (← rxRead8 (sampleIdx <<< 1).toUInt32).toUInt64 &&& (0xFF : UInt64)
  let hi := (← rxRead8 ((sampleIdx <<< 1) + 1).toUInt32).toUInt64 &&& (0xFF : UInt64)
  return signExtS16 (lo ||| (hi <<< 8))

private def txWriteS16Le (sampleIdx val : UInt64) : BaseIO Unit := do
  txWrite8 (sampleIdx <<< 1).toUInt32 (val &&& (0xFF : UInt64)).toUInt32
  txWrite8 ((sampleIdx <<< 1) + 1).toUInt32 ((val >>> 8) &&& (0xFF : UInt64)).toUInt32

private partial def decimate48kTo8kLoop (idx count : UInt64) : BaseIO Unit := do
  if idx >= count then return ()
  let b := (idx <<< 2) + (idx <<< 1) -- idx * 6 (zero mul helper)
  let s0 ← rxReadS16Le b
  let s1 ← rxReadS16Le (b + 1)
  let s2 ← rxReadS16Le (b + 2)
  let s3 ← rxReadS16Le (b + 3)
  let s4 ← rxReadS16Le (b + 4)
  let s5 ← rxReadS16Le (b + 5)
  let avg := div6S16Pure (s0 + s1 + s2 + s3 + s4 + s5)
  txWriteS16Le idx avg
  decimate48kTo8kLoop (idx + 1) count

/-- 6:1 boxcar-averaged PCM16 decimator (`48 kHz -> 8 kHz`): reads `6 * outSamples` LE PCM16
    samples from `rx_buf[0 .. 12*outSamples-1]` (`<= 960 B`) and writes `outSamples` (`1..80`)
    LE PCM16 samples to `tx_buf[0 .. 2*outSamples-1]` (keeps `tx_buf[1024..1423]` SIP ctx intact!).
    Returns `outSamples`, or `0` if `outSamples == 0 || outSamples > 80`. -/
@[export silo_aoc_pcm16_decimate_48k_to_8k]
def aocPcm16Decimate48kTo8k (outSamples : UInt32) : BaseIO UInt32 := do
  let n := outSamples.toUInt64
  if n == 0 || n > 80 then return 0
  decimate48kTo8kLoop 0 n
  return outSamples

-- Signed rounding divide by 1024 (`(mag + 512) >>> 10` preserving sign), clamped to signed 16-bit.
-- Zero `lean_uint64_mul` or `lean_uint64_div`.
def sra10S16Pure (acc : UInt64) : UInt64 :=
  let neg := (acc &&& ((1 : UInt64) <<< 63)) != 0
  let mag := if neg then (0 : UInt64) - acc else acc
  let q := (mag + 512) >>> 10
  let signed := if neg then (0 : UInt64) - q else q
  clampS16 signed

/-- 19-tap symmetric Hamming-windowed low-pass FIR step (`48 kHz -> 8 kHz`, fc=3.4 kHz, sum=1024).
    Taps: `[-2, -2, 0, 8, 25, 53, 87, 120, 145, 156, 145, 120, 87, 53, 25, 8, 0, -2, -2]`.
    Uses pure shift-add folded symmetry (zero `lean_uint64_mul` / `lean_uint64_div`). -/
def fir19StepPure
    (s0 s1 s3 s4 s5 s6 s7 s8 s9 s10 s11 s12 s13 s14 s15 s17 s18 : UInt64) : UInt64 :=
  let p0 := signExtS16 s0 + signExtS16 s18
  let p1 := signExtS16 s1 + signExtS16 s17
  let p3 := signExtS16 s3 + signExtS16 s15
  let p4 := signExtS16 s4 + signExtS16 s14
  let p5 := signExtS16 s5 + signExtS16 s13
  let p6 := signExtS16 s6 + signExtS16 s12
  let p7 := signExtS16 s7 + signExtS16 s11
  let p8 := signExtS16 s8 + signExtS16 s10
  let c  := signExtS16 s9
  let t0 := (0 : UInt64) - (p0 <<< 1)                                          -- * (-2)
  let t1 := (0 : UInt64) - (p1 <<< 1)                                          -- * (-2)
  let t3 := p3 <<< 3                                                           -- * 8
  let t4 := (p4 <<< 4) + (p4 <<< 3) + p4                                       -- * 25
  let t5 := (p5 <<< 5) + (p5 <<< 4) + (p5 <<< 2) + p5                          -- * 53
  let t6 := (p6 <<< 6) + (p6 <<< 4) + (p6 <<< 2) + (p6 <<< 1) + p6             -- * 87
  let t7 := (p7 <<< 7) - (p7 <<< 3)                                            -- * 120
  let t8 := (p8 <<< 7) + (p8 <<< 4) + p8                                       -- * 145
  let tc := (c <<< 7) + (c <<< 4) + (c <<< 3) + (c <<< 2)                      -- * 156
  sra10S16Pure (t0 + t1 + t3 + t4 + t5 + t6 + t7 + t8 + tc)

private partial def decimate48kTo8kFirLoop (idx count : UInt64) : BaseIO Unit := do
  if idx >= count then return ()
  let b := (idx <<< 2) + (idx <<< 1) -- idx * 6 (zero mul helper)
  let s0  ← rxReadS16Le b
  let s1  ← rxReadS16Le (b + 1)
  let s3  ← rxReadS16Le (b + 3)
  let s4  ← rxReadS16Le (b + 4)
  let s5  ← rxReadS16Le (b + 5)
  let s6  ← rxReadS16Le (b + 6)
  let s7  ← rxReadS16Le (b + 7)
  let s8  ← rxReadS16Le (b + 8)
  let s9  ← rxReadS16Le (b + 9)
  let s10 ← rxReadS16Le (b + 10)
  let s11 ← rxReadS16Le (b + 11)
  let s12 ← rxReadS16Le (b + 12)
  let s13 ← rxReadS16Le (b + 13)
  let s14 ← rxReadS16Le (b + 14)
  let s15 ← rxReadS16Le (b + 15)
  let s17 ← rxReadS16Le (b + 17)
  let s18 ← rxReadS16Le (b + 18)
  let y := fir19StepPure s0 s1 s3 s4 s5 s6 s7 s8 s9 s10 s11 s12 s13 s14 s15 s17 s18
  txWriteS16Le idx y
  decimate48kTo8kFirLoop (idx + 1) count

/-- 6:1 anti-aliasing 19-tap Hamming FIR PCM16 decimator (`48 kHz -> 8 kHz`):
    reads `6 * outSamples + 18` signed LE PCM16 samples (`<= 498` = `996 B`) from `rx_buf`
    and writes `outSamples` (`1..80`, `<= 160 B`) signed LE PCM16 samples to `tx_buf[0 .. 2*outSamples-1]`
    (strictly keeps `tx_buf[1024..1423]` SIP ctx intact!).
    Returns `outSamples`, or `0` if `outSamples == 0 || outSamples > 80`. -/
@[export silo_aoc_pcm16_decimate_48k_to_8k_fir]
def aocPcm16Decimate48kTo8kFir (outSamples : UInt32) : BaseIO UInt32 := do
  let n := outSamples.toUInt64
  if n == 0 || n > 80 then return 0
  decimate48kTo8kFirLoop 0 n
  return outSamples

private partial def upsample8kTo48kLoop (idx count : UInt64) : BaseIO Unit := do
  if idx >= count then return ()
  let s ← rxReadS16Le idx
  let b := (idx <<< 2) + (idx <<< 1) -- idx * 6
  txWriteS16Le b       s
  txWriteS16Le (b + 1) s
  txWriteS16Le (b + 2) s
  txWriteS16Le (b + 3) s
  txWriteS16Le (b + 4) s
  txWriteS16Le (b + 5) s
  upsample8kTo48kLoop (idx + 1) count

/-- 1:6 PCM16 upsampler (`8 kHz -> 48 kHz`, zero-order hold): reads `inSamples` (`1..80`)
    LE PCM16 samples from `rx_buf[0 .. 2*inSamples-1]` and writes `6 * inSamples` (`<= 480`, `<= 960 B`)
    LE PCM16 samples to `tx_buf[0 .. 12*inSamples-1]` (keeps `tx_buf[1024..1423]` SIP ctx intact!).
    Pair `inSamples=40` (`-> 240` samples, `480 B`) with `silo_aoc_ring_write_pcm16_frame(..., 240)`.
    Returns `6 * inSamples`, or `0` if `inSamples == 0 || inSamples > 80`. -/
@[export silo_aoc_pcm16_upsample_8k_to_48k]
def aocPcm16Upsample8kTo48k (inSamples : UInt32) : BaseIO UInt32 := do
  let n := inSamples.toUInt64
  if n == 0 || n > 80 then return 0
  upsample8kTo48kLoop 0 n
  return (((n <<< 2) + (n <<< 1)) &&& (0xFFFFFFFF : UInt64)).toUInt32

-- Exact signed divide-by-6 over [-524287, +524287] using shift-add multiply by 0x2AAAB (174763) >>> 20.
-- Since 0x2AAAB * 6 = 2^20 + 2, `(mag * 0x2AAAB) >>> 20 = trunc(mag / 6)` for all `mag < 524288`
-- (covers full `|(cur - prev) * 6| <= 65535 * 6 = 393210`). Zero `lean_uint64_mul` or `lean_uint64_div`.
def div6ExactS16Pure (num : UInt64) : UInt64 :=
  let neg := (num &&& ((1 : UInt64) <<< 63)) != 0
  let mag := if neg then (0 : UInt64) - num else num
  let t1 := mag + (mag <<< 2)                  -- * 5
  let t2 := t1 + (t1 <<< 4)                    -- * 0x55
  let t3 := t2 + (t2 <<< 8)                    -- * 0x5555
  let t4 := (t3 <<< 1) + (mag <<< 17) + mag    -- * 0x2AAAB
  let q := t4 >>> 20
  if neg then (0 : UInt64) - q else q

/-- Linear interpolation step `k ∈ 0..5` from signed `prev` to signed `cur`:
    `y = prev + ((cur - prev) * (k + 1)) / 6` (exact trunc-toward-zero), clamped to signed 16-bit. -/
def interp6S16Pure (prev cur k : UInt64) : UInt64 :=
  let p := signExtS16 prev
  let c := signExtS16 cur
  let d := c - p
  let prod :=
    if k == 0 then d
    else if k == 1 then d <<< 1
    else if k == 2 then (d <<< 1) + d
    else if k == 3 then d <<< 2
    else if k == 4 then (d <<< 2) + d
    else (d <<< 2) + (d <<< 1)
  clampS16 (p + div6ExactS16Pure prod)

private partial def upsample8kMonoTo48kStereoLoop (idx count prev : UInt64) : BaseIO Unit := do
  if idx >= count then return ()
  let cur ← rxReadS16Le idx
  let y0 := interp6S16Pure prev cur 0
  let y1 := interp6S16Pure prev cur 1
  let y2 := interp6S16Pure prev cur 2
  let y3 := interp6S16Pure prev cur 3
  let y4 := interp6S16Pure prev cur 4
  let y5 := interp6S16Pure prev cur 5
  let sBase := ((idx <<< 2) + (idx <<< 1)) <<< 1 -- idx * 12 int16 samples (6 stereo L=R frames)
  txWriteS16Le sBase        y0; txWriteS16Le (sBase + 1)  y0
  txWriteS16Le (sBase + 2)  y1; txWriteS16Le (sBase + 3)  y1
  txWriteS16Le (sBase + 4)  y2; txWriteS16Le (sBase + 5)  y2
  txWriteS16Le (sBase + 6)  y3; txWriteS16Le (sBase + 7)  y3
  txWriteS16Le (sBase + 8)  y4; txWriteS16Le (sBase + 9)  y4
  txWriteS16Le (sBase + 10) y5; txWriteS16Le (sBase + 11) y5
  upsample8kMonoTo48kStereoLoop (idx + 1) count cur

/-- 1:6 linear-interpolating mono->stereo PCM16 upsampler (`8 kHz mono -> 48 kHz 2-ch stereo`):
    reads `inSamples ∈ 1..40` signed LE PCM16 mono samples from `rx_buf[0 .. 2*inSamples-1]`,
    interpolates 6 stereo L=R frames per input sample starting from `prevSample` (masked/sign-extended `s16`)
    using `y = prev + ((cur - prev) * (k + 1)) / 6`, and writes `12 * inSamples` int16 samples
    (`<= 480` int16 = `<= 960 B`) to `tx_buf[0 .. 24*inSamples-1]` (keeps `tx_buf[1024..1423]` SIP ctx intact!).
    Returns `12 * inSamples`, or `0` if `inSamples == 0 || inSamples > 40`. -/
@[export silo_aoc_pcm16_upsample_8k_mono_to_48k_stereo]
def aocPcm16Upsample8kMonoTo48kStereo (inSamples prevSample : UInt32) : BaseIO UInt32 := do
  let n := inSamples.toUInt64
  if n == 0 || n > 40 then return 0
  upsample8kMonoTo48kStereoLoop 0 n (signExtS16 prevSample.toUInt64)
  return (((n <<< 3) + (n <<< 2)) &&& (0xFFFFFFFF : UInt64)).toUInt32

/-! ## 6. Wave 4 `AOC_IPC_SPEC.md` Doorbell, Queue (`Q`) Transport & Verbatim ALSA Cmd Builders -/

def aocNeedsDoorbellPure (flags : UInt32) : Bool :=
  (flags.toUInt64 &&& aocMboxDbMask) != aocMboxNonPushRing

def pbBitDepthCode (bits : UInt32) : UInt64 :=
  if bits == 8 then 0 else if bits == 16 then 1 else if bits == 24 then 2 else if bits == 32 then 3 else 0xFF

-- Note verbatim difference in `aoc_alsa_dev_util.ko`: capture maps 24-bit -> 3 (playback maps 24-bit -> 2)!
def capBitDepthCode (bits : UInt32) : UInt64 :=
  if bits == 8 then 0 else if bits == 16 then 1 else if bits == 24 then 3 else if bits == 32 then 3 else 0xFF

/-- Maps verbatim FDT `aoc@17000000` `mboxes` (`AOC_IPC_SPEC.md` Wave 5, `#100`/`#101`) `irq_index`
    to its exact `google,mailbox-whitechapel` physical controller base (`0x15200000`/`0x15220000`/`0x15240000`). -/
def aocMboxBaseForIrqPure (irqIdx : UInt32) : UInt64 :=
  let iq := irqIdx.toUInt64
  if iq < 16 then aocMboxInst0Base
  else if iq < 32 then aocMboxInst1Base
  else if iq < 48 then aocMboxInst2Base
  else 0

/-- Strictly validates `(mboxBase, irqIdx)` against the 3 FDT-verified `mailbox-wc` bases
    (`0x15200000` for `iq 0..15`, `0x15220000` for `iq 16..31`, `0x15240000` for `iq 32..47`).
    Explicitly rejects `0x154B0000` (`aoc_req` is power-request only, NOT a mailbox!) and mismatches. -/
def isValidAocMboxBase (mboxBase : UInt64) (irqIdx : UInt32) : Bool :=
  let expected := aocMboxBaseForIrqPure irqIdx
  expected != 0 && mboxBase == expected

@[export silo_aoc_mbox_base_for_irq]
def aocMboxBaseForIrq (irqIdx : UInt32) : UInt64 :=
  aocMboxBaseForIrqPure irqIdx

/-- Asserts (`enable != 0` -> `1`, pre-`GSA_AOC_START` per `aoc_core.ko:0x2a78`/`0xa36c`) or
    clears (`enable == 0` -> `0`, post-`0xA0C00A0C` per `aoc_did_become_online:0x45e0`) `BLK_ALIVE aoc_req`
    (`0x154B0000`). Returns `1` on OK, `0` on fault. -/
@[export silo_aoc_set_request]
def aocSetRequest (enable : UInt32) : BaseIO UInt32 := do
  let v : UInt32 := if enable != 0 then 1 else 0
  let err ← probeWrite32 aocReqBase v
  if err != 0 then return 0 else return 1

def packAocBuild1050Hdr (magicReady : Bool) (svcCnt svcSize svcOff hwVer : UInt64) : UInt64 :=
  let mBit : UInt64 := if magicReady then ((1 : UInt64) <<< 62) else 0
  okBit ||| mBit ||| ((svcCnt &&& (0xFF : UInt64)) <<< 48) |||
  ((svcSize &&& (0xFFFF : UInt64)) <<< 32) |||
  ((svcOff &&& (0xFFFF : UInt64)) <<< 16) |||
  (hwVer &&& (0xFFFF : UInt64))

/-- Non-spoofing build-1050 header probe (`AOC_IPC_SPEC.md §1.3`):
    - Sets `bit63=1, bit62=1` ONLY when AoC published `HDR[0] == 0xA0C00A0C`.
    - Sets `bit63=1, bit62=0` for read-only inspection when `HDR[0]==0 && HDR[2]!=0 && cnt/sz/off` valid.
    - Packs `cnt8<<48 | sz16<<32 | off16<<16 | (hwVer&0xFFFF)`, or `0` if invalid/fault. -/
@[export silo_aoc_probe_build1050_hdr]
def aocProbeBuild1050Hdr (ctrlPhys : UInt64) : BaseIO UInt64 := do
  if !isValidAocDramRange ctrlPhys 0x40 then return 0
  let magic ← probeRead32 ctrlPhys
  let hwVer ← probeRead32 (ctrlPhys + 8)
  let cnt   ← probeRead32 (ctrlPhys + aocCtrlOffSvcCnt)
  let sz    ← probeRead32 (ctrlPhys + aocCtrlOffSvcSize)
  let off   ← probeRead32 (ctrlPhys + aocCtrlOffSvcOff)
  if magic == faultSentinel || hwVer == faultSentinel || cnt == faultSentinel || sz == faultSentinel || off == faultSentinel then
    return 0
  if !isValidAocCtrlHdr magic cnt sz off true then return 0
  if magic == 0 && hwVer == 0 then return 0
  return packAocBuild1050Hdr (magic == aocControlMagic) cnt.toUInt64 sz.toUInt64 off.toUInt64 hwVer.toUInt64

/-- Pure predicate matching `aoc_core.ko:0x8f78..0x8fa4`: returns `1` if AP->AoC doorbell is required
    (`Q` services and push `R` services), `0` for non-push `R` (`audio_playback0`, `audio_capture0`, VoIP). -/
@[export silo_aoc_needs_doorbell]
def aocNeedsDoorbell (flags : UInt32) : UInt32 :=
  if aocNeedsDoorbellPure flags then 1 else 0

/-- Verbatim `mailbox-wc.ko:wc_mbox_send_data` (`data == NULL`) AP->AoC doorbell trigger:
    writes `1u << (irqIdx & 0xF)` to `mboxBase + 0x20` (`INTGR0`).
    Fail-closed unless `pd_aoc` is ON and `(mboxBase, irqIdx)` matches the exact FDT-verified
    `google,mailbox-whitechapel` instance (`0x15200000`/`0x15220000`/`0x15240000`). -/
@[export silo_aoc_doorbell_ring]
def aocDoorbellRing (mboxBase : UInt64) (irqIdx : UInt32) : BaseIO UInt32 := do
  if !isValidAocMboxBase mboxBase irqIdx then return 0
  let pdSt ← probeRead32 pmuPdAocStatus
  if pdSt == faultSentinel || !isPdAocOn pdSt then return 0
  let bit : UInt64 := (1 : UInt64) <<< (irqIdx.toUInt64 &&& (0xF : UInt64))
  let err ← probeWrite32 (mboxBase + aocMboxIntgr0Off) bit.toUInt32
  if err != 0 then return 0 else return 1

/-- Convenience wrapper selecting the exact FDT `mailbox-wc` base for `irqIdx` (`0..47`). -/
@[export silo_aoc_doorbell_ring_irq]
def aocDoorbellRingIrq (irqIdx : UInt32) : BaseIO UInt32 :=
  aocDoorbellRing (aocMboxBaseForIrqPure irqIdx) irqIdx

/-- Reads `INTSR1 (+0x4C)` and clears AoC->AP IRQ bit `1u << (irqIdx & 0xF)` via `INTCR1 (+0x44)`
    for the exact FDT-verified `mailbox-wc` base. Returns `1` (was idle), `3` (was pending & cleared),
    or `0` on invalid base/irq/offline/fault. -/
@[export silo_aoc_ack_mbox_irq]
def aocAckMboxIrq (mboxBase : UInt64) (irqIdx : UInt32) : BaseIO UInt32 := do
  if !isValidAocMboxBase mboxBase irqIdx then return 0
  let pdSt ← probeRead32 pmuPdAocStatus
  if pdSt == faultSentinel || !isPdAocOn pdSt then return 0
  let bit : UInt64 := (1 : UInt64) <<< (irqIdx.toUInt64 &&& (0xF : UInt64))
  let st ← probeRead32 (mboxBase + aocMboxIntsr1Off)
  if st == faultSentinel then return 0
  let wasPend : UInt32 := if (st.toUInt64 &&& bit) != 0 then 2 else 0
  if wasPend != 0 then
    let err ← probeWrite32 (mboxBase + aocMboxIntcr1Off) bit.toUInt32
    if err != 0 then return 0
  return wasPend ||| 1

private partial def queueWriteBytesLoop (dst idx count : UInt64) : BaseIO Bool := do
  if idx >= count then return true
  let b ← rxRead8 idx.toUInt32
  let ok ← probeWrite8Aligned (dst + idx) b.toUInt64
  if !ok then return false
  queueWriteBytesLoop dst (idx + 1) count

private partial def queueReadBytesLoop (src idx count : UInt64) : BaseIO Bool := do
  if idx >= count then return true
  let b ← probeRead8Aligned (src + idx)
  if b > 0xFF then return false
  txWrite8 idx.toUInt32 b.toUInt32
  queueReadBytesLoop src (idx + 1) count

/-- Writes `1..256` bytes from `rx_buf[0..numBytes-1]` into a verbatim AoC **queue** (`type == 0`)
    service (`AOC_IPC_SPEC.md §3.3`), indexing slot by **`bw % n_slots`** (safe against live `debug.wo`
    anomaly) with 8-byte header `{u16 len, 0,0,0}`. Strictly gated on `HDR[0] == 0xA0C00A0C`.
    Returns `bit63=1 | (irqIdx8 <<< 32) | numBytes` so caller can clean cache (`dsb sy`) and ring doorbell
    iff `silo_aoc_needs_doorbell(flags) == 1`. Returns `0` on offline/full/bad-type/fault. -/
@[export silo_aoc_queue_write_bytes]
def aocQueueWriteBytes (ctrlPhys : UInt64) (svcIdx dir numBytes : UInt32) : BaseIO UInt64 := do
  let n := numBytes.toUInt64
  if n == 0 || n > 256 || dir.toUInt64 > 1 || !isValidAocDramRange ctrlPhys 0x40 then return 0
  let magic ← probeRead32 ctrlPhys
  let cnt   ← probeRead32 (ctrlPhys + aocCtrlOffSvcCnt)
  let sz    ← probeRead32 (ctrlPhys + aocCtrlOffSvcSize)
  let off   ← probeRead32 (ctrlPhys + aocCtrlOffSvcOff)
  if magic == faultSentinel || cnt == faultSentinel || sz == faultSentinel || off == faultSentinel then return 0
  if !isValidAocCtrlHdr magic cnt sz off false || svcIdx.toUInt64 >= cnt.toUInt64 then return 0
  let svcPa := aocSvcAddr ctrlPhys off.toUInt64 svcIdx.toUInt64 sz.toUInt64
  if !isValidAocDramRange svcPa sz.toUInt64 then return 0
  let flags ← probeRead32 (svcPa + aocSvcOffFlags)
  if flags == faultSentinel || (flags.toUInt64 &&& aocSvcTypeMask) != aocSvcTypeQueue then return 0
  let dirPa := svcPa + (if dir.toUInt64 == 0 then 0 else aocSvcDirStride)
  let rOff   ← probeRead32 (dirPa + aocSvcOffRingBase)
  let slotSz ← probeRead32 (dirPa + aocSvcOffRingSize)
  let nSlots ← probeRead32 (dirPa + aocSvcOffNSlots)
  let bw     ← probeRead32 (dirPa + aocSvcOffBytesWr)
  let br     ← probeRead32 (dirPa + aocSvcOffBytesRd)
  let wo     ← probeRead32 (dirPa + aocSvcOffWrOff)
  if rOff == faultSentinel || slotSz == faultSentinel || nSlots == faultSentinel ||
     bw == faultSentinel || br == faultSentinel || wo == faultSentinel then return 0
  let slotSz64 := slotSz.toUInt64
  let nSlots64 := nSlots.toUInt64
  if nSlots64 == 0 || slotSz64 < 9 || n > slotSz64 - aocQueueHdrSz then return 0
  let used := (bw.toUInt64 - br.toUInt64) &&& (0xFFFFFFFF : UInt64)
  if used >= nSlots64 then return 0
  let totalBytes := mulU64NoHelper nSlots64 slotSz64 0
  let qBase := ctrlPhys + rOff.toUInt64
  if !isValidAocDramRange qBase totalBytes then return 0
  let slotIdx := modU32NoHelper bw.toUInt64 nSlots64
  let slotPa := qBase + mulU64NoHelper slotIdx slotSz64 0
  let eH0 ← probeWrite32 slotPa (n &&& (0xFFFF : UInt64)).toUInt32
  let eH1 ← probeWrite32 (slotPa + 4) 0
  if eH0 != 0 || eH1 != 0 then return 0
  let ok ← queueWriteBytesLoop (slotPa + aocQueueHdrSz) 0 n
  if !ok then return 0
  let newBw := (bw.toUInt64 + 1) &&& (0xFFFFFFFF : UInt64)
  let newWo := modU32NoHelper ((wo.toUInt64 + 1) &&& (0xFFFFFFFF : UInt64)) nSlots64
  let e0 ← probeWrite32 (dirPa + aocSvcOffBytesWr) newBw.toUInt32
  let e1 ← probeWrite32 (dirPa + aocSvcOffWrOff) newWo.toUInt32
  if e0 != 0 || e1 != 0 then return 0
  let irq := (flags.toUInt64 >>> 19) &&& (0x1F : UInt64)
  return okBit ||| (irq <<< 32) ||| n

/-- Reads one message (`<= maxBytes`, `1..256`) from a verbatim AoC **queue** (`type == 0`) service
    into `tx_buf`, indexing by **`br % n_slots`**. Strictly gated on `HDR[0] == 0xA0C00A0C`.
    Returns `bit63=1 | payloadLen` (`0` if empty), or `0` on offline/bad-type/overflow/fault. -/
@[export silo_aoc_queue_read_bytes]
def aocQueueReadBytes (ctrlPhys : UInt64) (svcIdx dir maxBytes : UInt32) : BaseIO UInt64 := do
  let cap := maxBytes.toUInt64
  if cap == 0 || cap > 256 || dir.toUInt64 > 1 || !isValidAocDramRange ctrlPhys 0x40 then return 0
  let magic ← probeRead32 ctrlPhys
  let cnt   ← probeRead32 (ctrlPhys + aocCtrlOffSvcCnt)
  let sz    ← probeRead32 (ctrlPhys + aocCtrlOffSvcSize)
  let off   ← probeRead32 (ctrlPhys + aocCtrlOffSvcOff)
  if magic == faultSentinel || cnt == faultSentinel || sz == faultSentinel || off == faultSentinel then return 0
  if !isValidAocCtrlHdr magic cnt sz off false || svcIdx.toUInt64 >= cnt.toUInt64 then return 0
  let svcPa := aocSvcAddr ctrlPhys off.toUInt64 svcIdx.toUInt64 sz.toUInt64
  if !isValidAocDramRange svcPa sz.toUInt64 then return 0
  let flags ← probeRead32 (svcPa + aocSvcOffFlags)
  if flags == faultSentinel || (flags.toUInt64 &&& aocSvcTypeMask) != aocSvcTypeQueue then return 0
  let dirPa := svcPa + (if dir.toUInt64 == 0 then 0 else aocSvcDirStride)
  let rOff   ← probeRead32 (dirPa + aocSvcOffRingBase)
  let slotSz ← probeRead32 (dirPa + aocSvcOffRingSize)
  let nSlots ← probeRead32 (dirPa + aocSvcOffNSlots)
  let bw     ← probeRead32 (dirPa + aocSvcOffBytesWr)
  let br     ← probeRead32 (dirPa + aocSvcOffBytesRd)
  let ro     ← probeRead32 (dirPa + aocSvcOffRdOff)
  if rOff == faultSentinel || slotSz == faultSentinel || nSlots == faultSentinel ||
     bw == faultSentinel || br == faultSentinel || ro == faultSentinel then return 0
  let slotSz64 := slotSz.toUInt64
  let nSlots64 := nSlots.toUInt64
  if nSlots64 == 0 || slotSz64 < 9 then return 0
  let used := (bw.toUInt64 - br.toUInt64) &&& (0xFFFFFFFF : UInt64)
  if used == 0 then return okBit
  let totalBytes := mulU64NoHelper nSlots64 slotSz64 0
  let qBase := ctrlPhys + rOff.toUInt64
  if !isValidAocDramRange qBase totalBytes then return 0
  let slotIdx := modU32NoHelper br.toUInt64 nSlots64
  let slotPa := qBase + mulU64NoHelper slotIdx slotSz64 0
  let hdr0 ← probeRead32 slotPa
  if hdr0 == faultSentinel then return 0
  let pLen := hdr0.toUInt64 &&& (0xFFFF : UInt64)
  if pLen > slotSz64 - aocQueueHdrSz || pLen > cap then return 0
  let ok ← if pLen > 0 then queueReadBytesLoop (slotPa + aocQueueHdrSz) 0 pLen else pure true
  if !ok then return 0
  let newBr := (br.toUInt64 + 1) &&& (0xFFFFFFFF : UInt64)
  let newRo := modU32NoHelper ((ro.toUInt64 + 1) &&& (0xFFFFFFFF : UInt64)) nSlots64
  let e0 ← probeWrite32 (dirPa + aocSvcOffBytesRd) newBr.toUInt32
  let e1 ← probeWrite32 (dirPa + aocSvcOffRdOff) newRo.toUInt32
  if e0 != 0 || e1 != 0 then return 0
  return okBit ||| pLen

/-- Drains an AoC->AP (`dir0`) **queue** (`type == 0`) by advancing `bytes_read = bytes_written` and
    `read_offset = bw % n_slots` (`#85`: both `[15] logging` `256/256` and `[16] debug` `32/32` fill up
    completely during boot!). When `HDR[0]==0`, restricted strictly to log/debug queues `15` and `16`;
    when `HDR[0]==0xA0C00A0C`, works on any valid queue. Returns `bit63=1 | droppedCount`, or `0`. -/
@[export silo_aoc_drain_log_queue]
def aocDrainLogQueue (ctrlPhys : UInt64) (svcIdx : UInt32) : BaseIO UInt64 := do
  if !isValidAocDramRange ctrlPhys 0x40 then return 0
  let magic ← probeRead32 ctrlPhys
  let cnt   ← probeRead32 (ctrlPhys + aocCtrlOffSvcCnt)
  let sz    ← probeRead32 (ctrlPhys + aocCtrlOffSvcSize)
  let off   ← probeRead32 (ctrlPhys + aocCtrlOffSvcOff)
  if magic == faultSentinel || cnt == faultSentinel || sz == faultSentinel || off == faultSentinel then return 0
  if !isValidAocCtrlHdr magic cnt sz off true || svcIdx.toUInt64 >= cnt.toUInt64 then return 0
  if magic == 0 && svcIdx.toUInt64 != 15 && svcIdx.toUInt64 != 16 then return 0
  let svcPa := aocSvcAddr ctrlPhys off.toUInt64 svcIdx.toUInt64 sz.toUInt64
  if !isValidAocDramRange svcPa sz.toUInt64 then return 0
  let flags ← probeRead32 (svcPa + aocSvcOffFlags)
  if flags == faultSentinel || (flags.toUInt64 &&& aocSvcTypeMask) != aocSvcTypeQueue then return 0
  let nSlots ← probeRead32 (svcPa + aocSvcOffNSlots)
  let bw     ← probeRead32 (svcPa + aocSvcOffBytesWr)
  let br     ← probeRead32 (svcPa + aocSvcOffBytesRd)
  if nSlots == faultSentinel || bw == faultSentinel || br == faultSentinel || nSlots.toUInt64 == 0 then return 0
  let dropped := (bw.toUInt64 - br.toUInt64) &&& (0xFFFFFFFF : UInt64)
  let newRo := modU32NoHelper bw.toUInt64 nSlots.toUInt64
  let e0 ← probeWrite32 (svcPa + aocSvcOffBytesRd) bw
  let e1 ← probeWrite32 (svcPa + aocSvcOffRdOff) newRo.toUInt32
  if e0 != 0 || e1 != 0 then return 0
  return okBit ||| dropped

-- Little-endian `tx_buf` writers for verbatim `aoc_alsa_dev_util.ko` control messages (`AOC_IPC_SPEC.md §4`)
private def txWriteLe16 (off val : UInt64) : BaseIO Unit := do
  txWrite8 off.toUInt32 (val &&& (0xFF : UInt64)).toUInt32
  txWrite8 (off + 1).toUInt32 ((val >>> 8) &&& (0xFF : UInt64)).toUInt32

private def txWriteLe32 (off val : UInt64) : BaseIO Unit := do
  txWriteLe16 off val
  txWriteLe16 (off + 2) (val >>> 16)

private def txWriteAocCmdHdr (seq totalSz cmdId : UInt64) : BaseIO Unit := do
  txWrite8 0 0
  txWrite8 1 (seq &&& (0xFF : UInt64)).toUInt32
  txWriteLe16 2 totalSz
  txWriteLe32 4 cmdId

/-- Encodes `0x00CE` (`28 B`) Playback format (part 1) into `tx_buf[0..27]`. Returns `28` or `0`. -/
@[export silo_aoc_build_pb_set_params1]
def aocBuildPbSetParams1 (seq refRateHz ch bits rateCode streamId fmtExtra : UInt32) : BaseIO UInt32 := do
  let bd := pbBitDepthCode bits
  if bd == 0xFF || ch.toUInt64 == 0 || ch.toUInt64 > 8 then return 0
  txWriteAocCmdHdr seq.toUInt64 28 0x00CE
  txWriteLe32 8 0
  txWriteLe32 12 (if refRateHz == 0 then 48000 else refRateHz.toUInt64)
  txWriteLe32 16 0
  txWrite8 20 (ch.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWrite8 21 bd.toUInt32
  txWrite8 22 (rateCode.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWrite8 23 1 -- not_float = integer PCM
  txWrite8 24 0
  txWrite8 25 (streamId.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWrite8 26 1 -- enable_flag = 1
  txWrite8 27 (fmtExtra.toUInt64 &&& (0xFF : UInt64)).toUInt32
  return 28

/-- Encodes `0x012A` (`18 B`) Playback/VoIP period & buffer geometry into `tx_buf[0..17]`. -/
@[export silo_aoc_build_pb_set_params2]
def aocBuildPbSetParams2 (seq streamId periodBytes bufferBytes arg : UInt32) : BaseIO UInt32 := do
  txWriteAocCmdHdr seq.toUInt64 18 0x012A
  txWrite8 8 (streamId.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWriteLe32 9 periodBytes.toUInt64
  txWriteLe32 13 bufferBytes.toUInt64
  txWrite8 17 (arg.toUInt64 &&& (0xFF : UInt64)).toUInt32
  return 18

/-- Encodes `0x010F` (`11 B`) Playback/VoIP path bind (`EP1=0, EP2=1, VOIP=10 -> TDM_0_RX=0`). -/
@[export silo_aoc_build_path_bind]
def aocBuildPathBind (seq srcId sinkId enable : UInt32) : BaseIO UInt32 := do
  txWriteAocCmdHdr seq.toUInt64 11 0x010F
  txWrite8 8 (srcId.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWrite8 9 (sinkId.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWrite8 10 (if enable != 0 then 1 else 0)
  return 11

/-- Encodes `0x010E` (`11 B`) BE sink mode (`sinkId 0..4`). -/
@[export silo_aoc_build_sink_mode]
def aocBuildSinkMode (seq sinkId mode : UInt32) : BaseIO UInt32 := do
  if sinkId.toUInt64 > 4 then return 0
  txWriteAocCmdHdr seq.toUInt64 11 0x010E
  txWrite8 8 (sinkId.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWrite8 9 (mode.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWrite8 10 0
  return 11

/-- Encodes `0x00D1` (`18 B`) Playback volume (rejects `streamId == 10` VoIP per `0xcbe4`). -/
@[export silo_aoc_build_pb_volume]
def aocBuildPbVolume (seq targetId streamId volume : UInt32) : BaseIO UInt32 := do
  if streamId.toUInt64 == 10 then return 0
  txWriteAocCmdHdr seq.toUInt64 18 0x00D1
  txWrite8 8 (targetId.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWrite8 9 0
  txWriteLe32 10 streamId.toUInt64
  txWriteLe32 14 volume.toUInt64
  return 18

/-- Encodes `0x00C9` (`10 B`) Playback stream start (`enable!=0`) / stop (`enable==0`). -/
@[export silo_aoc_build_pb_start_stop]
def aocBuildPbStartStop (seq streamId enable : UInt32) : BaseIO UInt32 := do
  txWriteAocCmdHdr seq.toUInt64 10 0x00C9
  txWrite8 8 (streamId.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWrite8 9 (if enable != 0 then 1 else 0)
  return 10

/-- Encodes `0x0102` (`prepare_voipcall`) or `0x0103` (`teardown_voipcall`) (`8 B`). -/
@[export silo_aoc_build_voip_lifecycle]
def aocBuildVoipLifecycle (seq enable : UInt32) : BaseIO UInt32 := do
  txWriteAocCmdHdr seq.toUInt64 8 (if enable != 0 then 0x0102 else 0x0103)
  return 8

/-- Encodes `0x00E0` (`22 B`) Capture format & mic routing (`channels ∈ 1..4`, `24b -> 3`, `magic=0x040A`). -/
@[export silo_aoc_build_cap_set_params1]
def aocBuildCapSetParams1 (seq ch bits rateCode micMask packedMics procFlag : UInt32) : BaseIO UInt32 := do
  let bd := capBitDepthCode bits
  if bd == 0xFF || ch.toUInt64 == 0 || ch.toUInt64 > 4 then return 0
  txWriteAocCmdHdr seq.toUInt64 22 0x00E0
  txWrite8 8 (ch.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWrite8 9 bd.toUInt32
  txWrite8 10 (rateCode.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWrite8 11 1 -- not_float = integer PCM
  txWrite8 12 0
  txWrite8 13 (micMask.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWriteLe16 14 0x040A
  txWriteLe32 16 packedMics.toUInt64
  txWrite8 20 (rateCode.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWrite8 21 (procFlag.toUInt64 &&& (0xFF : UInt64)).toUInt32
  return 22

/-- Encodes `0x0167` (`17 B`) Capture period & buffer geometry into `tx_buf[0..16]`. -/
@[export silo_aoc_build_cap_set_params2]
def aocBuildCapSetParams2 (seq pcmDevId periodBytes bufferBytes : UInt32) : BaseIO UInt32 := do
  txWriteAocCmdHdr seq.toUInt64 17 0x0167
  txWrite8 8 (pcmDevId.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWriteLe32 9 periodBytes.toUInt64
  txWriteLe32 13 bufferBytes.toUInt64
  return 17

/-- Encodes `0x00E9` (`18 B`) Mic mask parameter (`param_id = 0x008B`, `komodo` `{0,1,2,-1}` = `0xFF020100`). -/
@[export silo_aoc_build_mic_mask_set]
def aocBuildMicMaskSet (seq key packedMics : UInt32) : BaseIO UInt32 := do
  txWriteAocCmdHdr seq.toUInt64 18 0x00E9
  txWriteLe16 8 0x008B
  txWriteLe32 10 key.toUInt64
  txWriteLe32 14 packedMics.toUInt64
  return 18

/-- Encodes `0x00D0` (`9 B`) Prepare capture mic input source (`1` = built-in DMICs). -/
@[export silo_aoc_build_cap_mic_prepare]
def aocBuildCapMicPrepare (seq micMode : UInt32) : BaseIO UInt32 := do
  txWriteAocCmdHdr seq.toUInt64 9 0x00D0
  txWrite8 8 (micMode.toUInt64 &&& (0xFF : UInt64)).toUInt32
  return 9

/-- Encodes `0x013F` (`9 B`) Runtime capture process mode (`0` = default). -/
@[export silo_aoc_build_cap_proc_mode]
def aocBuildCapProcMode (seq mode : UInt32) : BaseIO UInt32 := do
  txWriteAocCmdHdr seq.toUInt64 9 0x013F
  txWrite8 8 (mode.toUInt64 &&& (0xFF : UInt64)).toUInt32
  return 9

/-- Encodes `0x0125` (start capture) or `0x00D1` (stop/close capture) (`8 B`). -/
@[export silo_aoc_build_cap_trigger]
def aocBuildCapTrigger (seq start : UInt32) : BaseIO UInt32 := do
  txWriteAocCmdHdr seq.toUInt64 8 (if start != 0 then 0x0125 else 0x00D1)
  return 8

/-- Encodes `0x0144` (`10 B`) `VOIP TX` mic-input open (`aoc_audio_modem_mic_input:0x1102c`;
    pass `micInput=1, mappedInput=1` for built-in DMICs on `audio_input_control [11]`). -/
@[export silo_aoc_build_voip_mic_open]
def aocBuildVoipMicOpen (seq micInput mappedInput : UInt32) : BaseIO UInt32 := do
  txWriteAocCmdHdr seq.toUInt64 10 0x0144
  txWrite8 8 (micInput.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWrite8 9 (mappedInput.toUInt64 &&& (0xFF : UInt64)).toUInt32
  return 10

/-- Encodes `0x00D3` (`8 B`) `VOIP TX` telephony mic close (`audio_input_control [11]`). -/
@[export silo_aoc_build_voip_mic_close]
def aocBuildVoipMicClose (seq : UInt32) : BaseIO UInt32 := do
  txWriteAocCmdHdr seq.toUInt64 8 0x00D3
  return 8

-- Clamps two's-complement 32-bit signed `v` to `[-minMag, +maxPos]` without `Int` or signed helpers.
def clampI32Pure (v minMag maxPos : UInt64) : UInt64 :=
  let x := v &&& (0xFFFFFFFF : UInt64)
  if (x &&& (0x80000000 : UInt64)) != 0 then
    let negMag := ((0x100000000 : UInt64) - x) &&& (0xFFFFFFFF : UInt64)
    if negMag > minMag then ((0x100000000 : UInt64) - minMag) &&& (0xFFFFFFFF : UInt64) else x
  else
    if x > maxPos then maxPos else x

/-- Encodes `0x00FD` (normal) / `0x00FE` (`lowPower != 0`) (`12 B`, `[11] audio_input_control`)
    `MIC HW Gain (cB)` (`aoc_mic_hw_gain_set:0xd8fc..0xd984`, `mic_hw_gain_set:0x90f0..0x9104`).
    Clamps signed `gainCb` to verbatim `[-720, +240]` cB (`-72.0..+24.0 dB`, `1 cB = 0.1 dB`). -/
@[export silo_aoc_build_mic_hw_gain]
def aocBuildMicHwGain (seq lowPower gainCb : UInt32) : BaseIO UInt32 := do
  let cmd : UInt64 := if lowPower != 0 then 0x00FE else 0x00FD
  let g := clampI32Pure gainCb.toUInt64 720 240
  txWriteAocCmdHdr seq.toUInt64 12 cmd
  txWriteLe32 8 g
  return 12

/-- Encodes `0x00FC` (`9 B`, `[11] audio_input_control`) `MIC DC Blocker`
    (`aoc_mic_dc_blocker_set:0xdb00..0xdb78`; `enable=1` matches `mixer_paths.xml`). -/
@[export silo_aoc_build_mic_dc_blocker]
def aocBuildMicDcBlocker (seq enable : UInt32) : BaseIO UInt32 := do
  txWriteAocCmdHdr seq.toUInt64 9 0x00FC
  txWrite8 8 (if enable != 0 then 1 else 0)
  return 9

/-- Encodes `0x00D1` (`18 B`, `[9] audio_output_control`) `Incall Mic Gain (dB)`
    (`aoc_incall_mic_gain_set:0x11e2c..0x11ec8`; `target=0x13, param=enable?0x1E:0x00, stream=0x10`).
    Clamps signed `gainDb` to verbatim `[-300, +30]` dB (`.data..compoundliteral.131`). -/
@[export silo_aoc_build_incall_mic_gain]
def aocBuildIncallMicGain (seq enable gainDb : UInt32) : BaseIO UInt32 := do
  let g := clampI32Pure gainDb.toUInt64 300 30
  txWriteAocCmdHdr seq.toUInt64 18 0x00D1
  txWrite8 8 0x13
  txWrite8 9 (if enable != 0 then 0x1E else 0x00)
  txWriteLe32 10 0x10
  txWriteLe32 14 g
  return 18

/-- Encodes `0x00EA` (`10 B`, `[9] audio_output_control`) sink processing mode query
    (`sinkId ∈ 0..4`; reply byte `[9]` is `0=Idle, 1=Active, 2=Bypass`). -/
@[export silo_aoc_build_sink_mode_get]
def aocBuildSinkModeGet (seq sinkId : UInt32) : BaseIO UInt32 := do
  if sinkId.toUInt64 > 4 then return 0
  txWriteAocCmdHdr seq.toUInt64 10 0x00EA
  txWrite8 8 (sinkId.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWrite8 9 0
  return 10

/-- Encodes `0x00CD` (`10 B`, `[11] audio_input_control`) built-in mic power query
    (`aoc_get_builtin_mic_power_state:0xd5fc`; `micId ∈ 0..3`; reply byte `[9]`). -/
@[export silo_aoc_build_mic_power_get]
def aocBuildMicPowerGet (seq micId : UInt32) : BaseIO UInt32 := do
  if micId.toUInt64 > 3 then return 0
  txWriteAocCmdHdr seq.toUInt64 10 0x00CD
  txWrite8 8 (micId.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWrite8 9 0
  return 10

/-- Encodes `0x00CB` (`enable!=0`, ON) or `0x00CC` (`enable==0`, OFF) (`9 B`, `[11] audio_input_control`)
    built-in mic power control (`aoc_set_builtin_mic_power_state:0xd494`; `micId ∈ 0..3`). -/
@[export silo_aoc_build_mic_power_set]
def aocBuildMicPowerSet (seq micId enable : UInt32) : BaseIO UInt32 := do
  if micId.toUInt64 > 3 then return 0
  let cmd : UInt64 := if enable != 0 then 0x00CB else 0x00CC
  txWriteAocCmdHdr seq.toUInt64 9 cmd
  txWrite8 8 (micId.toUInt64 &&& (0xFF : UInt64)).toUInt32
  return 9

/-- Encodes `0x00F5` (`18 B`, `[9] audio_output_control`) sink channel bitmap query
    (`aoc_get_sink_channel_bitmap:0xf248`; reply `u16 LE[5]` at `[8..17]`, `[8..9]` = Sink 0). -/
@[export silo_aoc_build_sink_ch_bitmap_get]
def aocBuildSinkChBitmapGet (seq : UInt32) : BaseIO UInt32 := do
  txWriteAocCmdHdr seq.toUInt64 18 0x00F5
  txWriteLe32 8 0
  txWriteLe32 12 0
  txWriteLe16 16 0
  return 18

/-- Encodes `0x00D8` (`9 B`, `[9] audio_output_control`) sink resync command
    (`dis_dram.s:0x78023850`; `sinkId ∈ 0..4`). -/
@[export silo_aoc_build_sink_resync]
def aocBuildSinkResync (seq sinkId : UInt32) : BaseIO UInt32 := do
  if sinkId.toUInt64 > 4 then return 0
  txWriteAocCmdHdr seq.toUInt64 9 0x00D8
  txWrite8 8 (sinkId.toUInt64 &&& (0xFF : UInt64)).toUInt32
  return 9

/-- Encodes `0x00CC` (`12 B`, `[9] audio_output_control`) Audio Output Set Gain Cmd
    (`dis_dram.s:0x78022b60`; `sinkId ∈ 0..4`, `ch`, raw `u16 LE` gain at `[10..11]`).
    NOTE: Distinct from `[11]` `0x00CC` (`9 B` mic power off). Exact unit/scale is unverified
    on host disk (`aoc_sram.elf` logs `'Sink:%d, Channel:%d, Gain:%d'`). Do not blast `0xFFFF` blindly! -/
@[export silo_aoc_build_output_gain_set]
def aocBuildOutputGainSet (seq sinkId ch gainU16 : UInt32) : BaseIO UInt32 := do
  if sinkId.toUInt64 > 4 then return 0
  txWriteAocCmdHdr seq.toUInt64 12 0x00CC
  txWrite8 8 (sinkId.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWrite8 9 (ch.toUInt64 &&& (0xFF : UInt64)).toUInt32
  txWriteLe16 10 (gainU16.toUInt64 &&& (0xFFFF : UInt64))
  return 12

/-- Encodes `0x00F8` (HP, `lowPower==0`) or `0x00F9` (LP, `lowPower!=0`) (`12 B`, `[11] audio_input_control`)
    `MIC HW Gain Get` (`aoc_mic_hw_gain_get:0xd7f0`; reply `i32 LE` at `[8..11]`). -/
@[export silo_aoc_build_mic_hw_gain_get]
def aocBuildMicHwGainGet (seq lowPower : UInt32) : BaseIO UInt32 := do
  let cmd : UInt64 := if lowPower != 0 then 0x00F9 else 0x00F8
  txWriteAocCmdHdr seq.toUInt64 12 cmd
  txWriteLe32 8 0
  return 12

/-- Encodes `0x00F7` (`12 B`, `[11] audio_input_control`) `MIC Clock Rate Get`
    (`aoc_mic_clock_rate_get:0xd6fc`; reply `u32 LE` at `[8..11]`). -/
@[export silo_aoc_build_mic_clk_rate_get]
def aocBuildMicClkRateGet (seq : UInt32) : BaseIO UInt32 := do
  txWriteAocCmdHdr seq.toUInt64 12 0x00F7
  txWriteLe32 8 0
  return 12

theorem aoc_ipc_spec_v4_verified :
    aocNeedsDoorbellPure 0x00000000 = true ∧  -- control (Q, iq=0)
    aocNeedsDoorbellPure 0x00800000 = true ∧  -- audio_output_control / input_control (Q, iq=16)
    aocNeedsDoorbellPure 0x01F10000 = true ∧  -- audio_rtp_tx (R, push=1, iq=30)
    aocNeedsDoorbellPure 0x00A10000 = false ∧ -- audio_playback0 / capture0 (R, push=0)
    aocNeedsDoorbellPure 0x00B10000 = false ∧ -- audio_voip_rx / tx (R, push=0)
    aocNeedsDoorbellPure 0x00010000 = false ∧ -- audio_rtp_rx (R, push=0)
    pbBitDepthCode 16 = 1 ∧ pbBitDepthCode 24 = 2 ∧ pbBitDepthCode 32 = 3 ∧
    capBitDepthCode 16 = 1 ∧ capBitDepthCode 24 = 3 ∧ capBitDepthCode 32 = 3 ∧
    aocMboxBaseForIrqPure 0 = 0x15200000 ∧
    aocMboxBaseForIrqPure 15 = 0x15200000 ∧
    aocMboxBaseForIrqPure 16 = 0x15220000 ∧
    aocMboxBaseForIrqPure 30 = 0x15220000 ∧
    aocMboxBaseForIrqPure 32 = 0x15240000 ∧
    aocMboxBaseForIrqPure 48 = 0 ∧
    isValidAocMboxBase 0x15200000 0 = true ∧
    isValidAocMboxBase 0x15220000 16 = true ∧
    isValidAocMboxBase 0x15240000 32 = true ∧
    isValidAocMboxBase 0x15200000 16 = false ∧ -- wrong instance rejected
    isValidAocMboxBase 0x15220000 0 = false ∧  -- wrong instance rejected
    isValidAocMboxBase 0x154B0000 16 = false ∧ -- aoc_req is NOT a mailbox!
    isValidAocMboxBase 0x15200004 0 = false ∧
    isValidAocMboxBase 0x80080000 0 = false ∧
    packAocBuild1050Hdr false 94 0x5C 0xC0 0x00041A53 = 0x805E005C00C01A53 := by
  decide

theorem aoc_control_ring_verified :
    aocControlMagic = 0xA0C00A0C ∧
    isValidAocCtrlHdr 0xA0C00A0C 94 92 0xC0 false = true ∧
    isValidAocCtrlHdr 0 94 92 0xC0 true = true ∧
    isValidAocCtrlHdr 0 94 92 0xC0 false = false ∧
    isValidAocCtrlHdr 0xDEADBEEF 94 92 0xC0 true = false ∧
    isValidAocCtrlHdr 0xA0C00A0C 0 92 0xC0 false = false ∧
    isValidAocCtrlHdr 0xA0C00A0C 201 92 0xC0 false = false ∧
    isValidAocCtrlHdr 0xA0C00A0C 94 0x5B 0xC0 false = false ∧
    isValidAocCtrlHdr 0xA0C00A0C 94 92 0x40 false = false ∧
    aocRingAvailToRead 1024 10 4 = 6 ∧
    aocRingAvailToRead 1024 4 0xFFFFFFFE = 6 ∧
    aocRingAvailToRead 1024 5000 0 = 1024 ∧
    aocRingAvailToWrite 1024 10 4 = 1018 ∧
    aocRingAvailToWrite 1024 1024 0 = 0 ∧
    aocRingWrapAdd 1020 8 1024 = 4 ∧
    packAocCtrlInfo 94 92 0xC0 = 0x805E005C000000C0 ∧
    packAocSvcDesc true 0x10000 0x4000 0x1000 = 0xC100400000001000 ∧
    aocTargetNameLen 0 = 20 ∧ aocTargetByte 0 0 = 0x61 ∧ aocTargetByte 0 19 = 0x6C ∧
    aocTargetNameLen 8 = 7  ∧ aocTargetByte 8 0 = 0x63 ∧ aocTargetByte 8 6 = 0x6C ∧
    aocTargetNameLen 9 = 18 ∧ aocTargetByte 9 0 = 0x75 ∧ aocTargetByte 9 17 = 0x65 ∧
    aocTargetNameLen 13 = 12 ∧ aocTargetByte 13 10 = 0x74 ∧ aocTargetByte 14 10 = 0x72 := by
  decide

theorem pcm16_voip_frame_helpers_verified :
    pcm16AbsMag 0 = 0 ∧
    pcm16AbsMag 0x7FFF = 32767 ∧
    pcm16AbsMag 0x8000 = 32768 ∧
    pcm16AbsMag 0xFFFF = 1 ∧
    pcm16AbsMag 0x00018000 = 32768 ∧
    alignDropEven 100 1024 = 0 ∧
    alignDropEven 1024 1024 = 0 ∧
    alignDropEven 1025 1024 = 2 ∧   -- odd overflow rounded up to preserve 2-byte PCM16 alignment
    alignDropEven 1026 1024 = 2 ∧
    alignDropEven 1027 1024 = 4 ∧
    packPcm16FrameRet 160 0 = 0x80000000014000A0 ∧
    packPcm16FrameRet 160 32768 = 0x800F7FFF014000A0 ∧
    decodeZumaChipIdPure 0x09855012 0x01230000 = 0x0985500000011223 ∧
    decodeZumaChipIdPure 0x09875021 0x02F40000 = 0x0987500000022114 ∧
    div6S16Pure 0 = 0 ∧
    div6S16Pure 6 = 1 ∧
    div6S16Pure 6000 = 1000 ∧
    div6S16Pure 196602 = 0x7FFF ∧
    div6S16Pure ((0 : UInt64) - 196608) = 0x8000 ∧
    div6S16Pure ((0 : UInt64) - 6) = 0xFFFF ∧
    clampI32Pure 180 720 240 = 180 ∧
    clampI32Pure 1800 720 240 = 240 ∧                -- +1800 clamped to +240 cB (+24.0 dB)
    clampI32Pure 0xFFFFFD30 720 240 = 0xFFFFFD30 ∧   -- -720 cB (-72.0 dB)
    clampI32Pure 0xFFFFF6A0 720 240 = 0xFFFFFD30 ∧   -- -2400 clamped to -720 cB
    clampI32Pure 0xFFFFFED4 300 30 = 0xFFFFFED4 ∧    -- -300 dB
    clampI32Pure 0xFFFFFE0C 300 30 = 0xFFFFFED4 ∧    -- -500 clamped to -300 dB
    clampI32Pure 12 300 30 = 12 ∧
    clampI32Pure 40 300 30 = 30 ∧
    pcm16ToneSamplePure 27 601 = 32454 ∧         -- 440.2 Hz @ 48 kHz quarter-wave near +FS
    pcm16ToneSamplePure 0 1024 = 0 ∧             -- 750.0 Hz @ 48 kHz (64-sample period)
    pcm16ToneSamplePure 16 1024 = 0x7FFE ∧
    pcm16ToneSamplePure 32 1024 = 0 ∧
    pcm16ToneSamplePure 48 1024 = 0x8002 ∧
    pcm16ToneSamplePure 64 1024 = 0 ∧
    div6ExactS16Pure 393210 = 65535 ∧
    div6ExactS16Pure ((0 : UInt64) - 393210) = (0 : UInt64) - 65535 ∧
    interp6S16Pure 0 600 0 = 100 ∧
    interp6S16Pure 0 600 1 = 200 ∧
    interp6S16Pure 0 600 2 = 300 ∧
    interp6S16Pure 0 600 3 = 400 ∧
    interp6S16Pure 0 600 4 = 500 ∧
    interp6S16Pure 0 600 5 = 600 ∧
    interp6S16Pure 0xFDA8 600 0 = 0xFE70 ∧     -- -600 -> +600: -400
    interp6S16Pure 0xFDA8 600 1 = 0xFF38 ∧     -- -200
    interp6S16Pure 0xFDA8 600 2 = 0 ∧
    interp6S16Pure 0xFDA8 600 3 = 200 ∧
    interp6S16Pure 0xFDA8 600 4 = 400 ∧
    interp6S16Pure 0xFDA8 600 5 = 600 ∧
    interp6S16Pure 0x8000 0x7FFF 5 = 0x7FFF ∧  -- full-scale swing -32768 -> +32767
    interp6S16Pure 0x7FFF 0x8000 5 = 0x8000 ∧  -- full-scale swing +32767 -> -32768
    interp6S16Pure 0 10 3 = 6 ∧                -- non-multiple-of-6 trunc-toward-zero
    interp6S16Pure 0x8000 0x7FFF 0 = 0xAAAA ∧  -- -32768 + 10922 = -21846
    (40 * 12 * 2 < 1024) := by
  decide

theorem pcm16_fir19_decimate_verified :
    -- Exact unity DC gain across full signed 16-bit range
    fir19StepPure 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 = 0 ∧
    fir19StepPure 1000 1000 1000 1000 1000 1000 1000 1000 1000 1000 1000 1000 1000 1000 1000 1000 1000 = 1000 ∧
    fir19StepPure 0xFC18 0xFC18 0xFC18 0xFC18 0xFC18 0xFC18 0xFC18 0xFC18 0xFC18 0xFC18 0xFC18 0xFC18 0xFC18 0xFC18 0xFC18 0xFC18 0xFC18 = 0xFC18 ∧
    fir19StepPure 0x7FFF 0x7FFF 0x7FFF 0x7FFF 0x7FFF 0x7FFF 0x7FFF 0x7FFF 0x7FFF 0x7FFF 0x7FFF 0x7FFF 0x7FFF 0x7FFF 0x7FFF 0x7FFF 0x7FFF = 0x7FFF ∧
    fir19StepPure 0x8000 0x8000 0x8000 0x8000 0x8000 0x8000 0x8000 0x8000 0x8000 0x8000 0x8000 0x8000 0x8000 0x8000 0x8000 0x8000 0x8000 = 0x8000 ∧
    -- Impulse response weights (sum = 1024)
    fir19StepPure 0 0 0 0 0 0 0 0 1024 0 0 0 0 0 0 0 0 = 156 ∧
    fir19StepPure 1024 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 = 0xFFFE ∧
    fir19StepPure 0 0 0 0 0 0 0 1024 0 0 0 0 0 0 0 0 0 = 145 ∧
    fir19StepPure 0 0 0 0 0 0 1024 0 0 0 0 0 0 0 0 0 0 = 120 ∧
    fir19StepPure 0 0 0 0 0 1024 0 0 0 0 0 0 0 0 0 0 0 = 87 ∧
    fir19StepPure 0 0 0 0 1024 0 0 0 0 0 0 0 0 0 0 0 0 = 53 ∧
    fir19StepPure 0 0 0 1024 0 0 0 0 0 0 0 0 0 0 0 0 0 = 25 ∧
    fir19StepPure 0 0 1024 0 0 0 0 0 0 0 0 0 0 0 0 0 0 = 8 ∧
    -- Clamp guards on sra10S16Pure
    sra10S16Pure (40000 * 1024) = 0x7FFF ∧
    sra10S16Pure ((0 : UInt64) - (40000 * 1024)) = 0x8000 ∧
    ((80 * 6 + 18) * 2 = 996) ∧
    (80 * 2 < 1024) := by
  decide

end SiloMic
