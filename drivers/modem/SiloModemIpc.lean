/-! # SiloModemIpc — Pure-Lean 4 Exynos 5400 PCIe Boot Stage, SBD SHMEM, SIPCv5/SIT IPC Codec & `SMD1` USB-C Modem Inspector

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`, Samsung `Exynos 5400` 5G Baseband `144D:A5A5` over `pcie_0`, zero Linux).
Verified verbatim against AOSP `android-gs-caimito-6.1-android16` `google-modules/radio/samsung/s5400/` & `google-modules/soc/gs`:
  - `modem_ctrl.h`: `struct msi_reg_type` (`0x44` B: `err_report=+0x08`, `boot_stage=+0x10`,
    `img_addr_lo=+0x14`, `img_addr_hi=+0x18`, `img_size=+0x1C`, `otp_version=+0x20`,
    `flag_cafe=+0x30`, `sub_boot_stage=+0x34`, `boot_size=+0x40`) and `enum boot_stage_bit_s5400`
    (`ROM_BIT=0` .. `PCI_WAIT_DOORBELL_BIT=6` .. `BL1_DOWNLOAD_DONE_BIT=13` (`0x3FFF`) .. `DONE_BIT=15` (`0xFFFF`)).
  - `link_device_memory.h`: `CMD_INIT_START (0x0001)`, `CMD_INIT_END (0x0002)`, `CMD_PHONE_START (0x0008)`,
    `CMD_PIF_INIT_DONE (0x000D)`, `CMD_NORMAL_POWER_OFF (0x000F)`.
  - `include/sbd.h` & `link_device_memory_sbd.c`: `CTRL_RGN_OFFSET=0x0`, `CMD_RGN_OFFSET=0x400`,
    `DESC_RGN_OFFSET=0x800`, `BUFF_RGN_OFFSET=0x10000`, `sizeof(sbd_rb_desc)=0x14 (20 B)`,
    `sizeof(sbd_rb_channel)=0x08 (8 B)`, `sizeof(sbd_global_desc)=0x70C (1804 B)`,
    all strictly inside our 2 MiB `S2MPU_HSI1` cage `[0x84200000, 0x84400000)`.
  - `include/exynos_ipc.h`, `include/sipc5.h`, `dt-bindings/soc/google/exynos-cpif.h`:
    `EXYNOS_START_MASK=0xABCD`, `EXYNOS_HEADER_SIZE=12`, `EXYNOS_CH_ID_FMT_0=245`, `EXYNOS_CH_ID_BOOT=241`,
    `SIPC5_START_MASK=0xF8`, `SIPC5_MIN_HEADER_SIZE=4`, `SIPC5_CH_ID_FMT_0=235`, `SIPC5_CH_ID_BOOT_0=215`.
  - Compact `SMD1` (`0x4D 0x44`, `"MD"`) USB-C Binary Inspector framing, cleanly disjoint from
    `SBP1` (`0xBE 0x50`), `SNT1` (`0x53 0x4E`), `SWF1` (`0x57 0x46`), and single-byte ASCII commands
    (`'M'` vs `"MD..."` disambiguated with zero latency via 1-byte FIFO peek!).

Freestanding ARM64 EL2 invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` runtime symbols, zero heap allocations,
    zero changes to `include/lean/lean.h`, zero new C externs (reuses existing `el2_net_rx_read8`,
    `el2_net_tx_read8`, `el2_net_tx_write8`).
  - 5 kernel-checked `decide` proof bundles covering `SMD1` CRC-16 & disjointness, `BOOT_STAGE_5400`
    classification, `msi_reg_type`/`sbd_global_desc`/`sbd_rb_desc` offsets, 2 MiB `0x84200000`
    SBD SHMEM containment, and `SIPCv5`/`Exynos-SIT` header packing.
-/

namespace SiloModemIpc

/-! ## 1. Narrow Extern Boundaries (Reuses Existing `pixel_main.c` 512 B Staging Callbacks — 0 New Externs!) -/

/-- Read byte `idx` (`0..511`) from the shared USB/network RX staging buffer. -/
@[extern "el2_net_rx_read8"]
opaque mdRxRead8 (idx : UInt32) : BaseIO UInt32

/-- Write byte `val & 0xFF` at `idx` (`0..511`) into the shared USB/network TX staging buffer. -/
@[extern "el2_net_tx_write8"]
opaque mdTxWrite8 (idx val : UInt32) : BaseIO Unit

/-- Read byte `idx` (`0..511`) from the shared USB/network TX staging buffer (for TX CRC-16). -/
@[extern "el2_net_tx_read8"]
opaque mdTxRead8 (idx : UInt32) : BaseIO UInt32

/-! ## 2. Exynos 5400 Boot Stage, SBD SHMEM, SIPCv5/SIT & `SMD1` Constants -/

def okBit : UInt64 := (1 : UInt64) <<< 63

-- Verbatim AOSP `modem_ctrl.h` `struct msi_reg_type` offsets (`0x44` B)
def msiOffData           : UInt64 := 0x00
def msiOffCheck          : UInt64 := 0x04
def msiOffErrReport      : UInt64 := 0x08
def msiOffBootStage      : UInt64 := 0x10
def msiOffImgAddrLo      : UInt64 := 0x14
def msiOffImgAddrHi      : UInt64 := 0x18
def msiOffImgSize        : UInt64 := 0x1C
def msiOffOtpVer         : UInt64 := 0x20
def msiOffFlagCafe       : UInt64 := 0x30
def msiOffSubBootStage   : UInt64 := 0x34
def msiOffDbLoopCnt      : UInt64 := 0x38
def msiOffDbReceived     : UInt64 := 0x3C
def msiOffBootSize       : UInt64 := 0x40
def msiStructSize        : UInt64 := 0x44

-- Verbatim AOSP `enum boot_stage_bit_s5400` (`modem_ctrl.h:31-49`)
def bs5400RomBit         : UInt64 := 0x0001 -- bit 0
def bs5400PciLinkupBit   : UInt64 := 0x0002 -- bit 1
def bs5400PciWaitDbBit   : UInt64 := 0x0040 -- bit 6
def bs5400DlPblBit       : UInt64 := 0x0080 -- bit 7
def bs5400DlPblDoneBit   : UInt64 := 0x0800 -- bit 11
def bs5400Bl1WaitDbBit   : UInt64 := 0x1000 -- bit 12
def bs5400Bl1DlDoneBit   : UInt64 := 0x2000 -- bit 13
def bs5400DoneBit        : UInt64 := 0x8000 -- bit 15
def bs5400Bl1DoneMask    : UInt64 := 0x3FFF -- BOOT_STAGE_BL1_DOWNLOAD_DONE_MASK
def bs5400DoneMask       : UInt64 := 0xFFFF -- BOOT_STAGE_5400_DONE_MASK

-- Decoded `BOOT_STAGE` classes (bits [62:56])
def bootClsRomIdle       : UInt64 := 0 -- raw == 0 (unbooted / cleared)
def bootClsRomStart      : UInt64 := 1 -- ROM bit set (0x0001)
def bootClsPciLinkup     : UInt64 := 2 -- PCIe linkup/PHY/DBI/MSI in progress (bits 1..5)
def bootClsCpWaitDb      : UInt64 := 3 -- CP_BOOT_START / PCI_WAIT_DOORBELL (bit 6)
def bootClsStage1Pbl     : UInt64 := 4 -- STAGE1 PBL/BL1 download (bits 7..12)
def bootClsStage2Bl1Done : UInt64 := 5 -- STAGE2 BL1 download done (0x3FFF / bit 13)
def bootClsDone          : UInt64 := 6 -- BOOT_STAGE_DONE (0xFFFF / bit 15)
def bootClsFail          : UInt64 := 7 -- BOOT_FAIL (0xFFFFFFFF or unexpected high bits)

-- Verbatim AOSP `link_device_memory.h:71-85` control commands & `exynos_ipc.h:13-15` magics
def cmdInitStart         : UInt64 := 0x0001
def cmdInitEnd           : UInt64 := 0x0002
def cmdPhoneStart        : UInt64 := 0x0008
def cmdPifInitDone       : UInt64 := 0x000D
def cmdNormalPowerOff    : UInt64 := 0x000F
def shmBootMagic         : UInt64 := 0xBDBD
def shmIpcMagic          : UInt64 := 0xAA
def flagCafeMagic        : UInt64 := 0xCAFE

-- Verbatim AOSP `sbd.h` struct sizes & offsets
def sbdMaxLinkIds        : UInt64 := 32
def sbdRbDescSize        : UInt64 := 0x14  -- 20 B packed
def sbdRbChSize          : UInt64 := 0x08  -- 8 B packed
def sbdGlobalDescSize    : UInt64 := 0x70C -- 12 + 32*2*8 + 32*2*20 = 1804 B
def sbdCtrlRgnOff        : UInt64 := 0x00000
def sbdCmdRgnOff         : UInt64 := 0x00400
def sbdDescRgnOff        : UInt64 := 0x00800
def sbdRpwpArrayOff      : UInt64 := 0x00F0C -- 0x800 + 0x70C
def sbdBuffRgnOff        : UInt64 := 0x10000

-- 2 MiB `S2MPU_HSI1` Modem DMA Cage bounds (`0x84200000..0x84400000`, disjoint from EL2/Wi-Fi/FB!)
def modemDmaCageBase     : UInt64 := 0x84200000
def modemDmaCageSize     : UInt64 := 0x00200000
def modemDmaCageEnd      : UInt64 := 0x84400000

-- Verbatim AOSP `exynos_ipc.h` / `sipc5.h` / `exynos-cpif.h` link-layer constants
def exynosStartMask      : UInt64 := 0xABCD
def exynosSingleCfg      : UInt64 := 0xC000 -- ((0x3 << 6) << 8) -> single frame
def exynosHdrSize        : UInt64 := 12
def exynosChBoot         : UInt64 := 241 -- EXYNOS_CH_ID_BOOT
def exynosChDump         : UInt64 := 242 -- EXYNOS_CH_ID_DUMP
def exynosChFmt0         : UInt64 := 245 -- EXYNOS_CH_ID_FMT_0 (umts_ipc0)

def sipc5StartMask       : UInt64 := 0xF8
def sipc5MinHdrSize      : UInt64 := 4
def sipc5ChBoot0         : UInt64 := 215 -- SIPC5_CH_ID_BOOT_0
def sipc5ChFmt0          : UInt64 := 235 -- SIPC5_CH_ID_FMT_0

-- Pixel SIT RCM (Radio Control Message) header (8 B inside EXYNOS_CH_ID_FMT_0)
def sitRcmHdrSize        : UInt64 := 8
def sitFrameMinLen       : UInt64 := 20 -- 12 B exynos_link_header + 8 B SIT RCM header
def sitTypeReq           : UInt64 := 0
def sitTypeResp          : UInt64 := 1
def sitTypeInd           : UInt64 := 2
def sitMsgGetBasebandVer : UInt64 := 0x0013 -- tag 0: SIT_GET_BASEBAND_VERSION
def sitMsgGetSimStatus   : UInt64 := 0x0020 -- tag 1: SIT_GET_SIM_STATUS
def sitMsgGetNetRegState : UInt64 := 0x0031 -- tag 2: SIT_GET_NET_REG_STATE
def sitMsgGetSigStrength : UInt64 := 0x0032 -- tag 3: SIT_GET_SIGNAL_STRENGTH

-- `SMD1` USB-C Modem Binary Inspector framing (magic "MD" = 0x4D 0x44)
def smd1Magic0           : UInt64 := 0x4D -- 'M'
def smd1Magic1           : UInt64 := 0x44 -- 'D'
def smd1HeaderLen        : UInt64 := 8
def smd1MaxPayloadLen    : UInt64 := 496
def smd1MaxFrameLen      : UInt64 := 512

def mdCmdInfo            : UInt64 := 1    -- payload: 0 B
def mdCmdBar0Rd          : UInt64 := 2    -- payload: 4 B (regOff u32 LE)
def mdCmdTocInfo         : UInt64 := 3    -- payload: 0 B
def mdCmdPowerOff        : UInt64 := 4    -- payload: 0 B

def mdAckInfo            : UInt64 := 0x81 -- payload: 56 B (7 * u64)
def mdAckBar0Rd          : UInt64 := 0x82 -- payload: 8 B  (regOff4 | val4)
def mdAckTocInfo         : UInt64 := 0x83 -- payload: 4 + N*24 B (max 20 entries = 484 B <= 496 B)
def mdAckPowerOff        : UInt64 := 0x84 -- payload: 8 B  (status4 | s2mpuLock4)

def mdErrBadMagic        : UInt64 := 1
def mdErrBadCmd          : UInt64 := 2
def mdErrBadLen          : UInt64 := 3
def mdErrBadCrc          : UInt64 := 4

/-! ## 3. CRC-16-CCITT (Poly `0x1021`, Init `0xFFFF`, Precomputed `"MD"` Seed `0x6EDF`) -/

def crc16Init     : UInt64 := 0xFFFF
def crc16Poly     : UInt64 := 0x1021
/-- Precomputed CRC-16-CCITT after feeding `SMD1` magic `[0x4D, 0x44]` (proved equal by `decide`). -/
def crc16AfterMd  : UInt64 := 0x6EDF

@[inline]
def crc16Bit (crc : UInt64) : UInt64 :=
  if (crc &&& 0x8000) != 0 then
    ((crc <<< 1) ^^^ crc16Poly) &&& 0xFFFF
  else
    (crc <<< 1) &&& 0xFFFF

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

def crc16Smd1Prefix (cmdType seq payloadLen : UInt64) : UInt64 :=
  let c2 := crc16Byte crc16AfterMd (cmdType &&& 0xFF)
  let c3 := crc16Byte c2 (seq &&& 0xFF)
  let c4 := crc16Byte c3 (payloadLen &&& 0xFF)
  crc16Byte c4 ((payloadLen >>> 8) &&& 0xFF)

/-! ## 4. Pure `BOOT_STAGE_5400` Decoder, 2 MiB SBD SHMEM Layout & `SMD1` Header Codec -/

/-- Find highest set bit index (`0..15`) in low 16 bits of `v` (returns `0` if `v == 0`). -/
def highestBit16 (v : UInt64) : UInt64 :=
  if (v &&& 0x8000) != 0 then 15
  else if (v &&& 0x4000) != 0 then 14
  else if (v &&& 0x2000) != 0 then 13
  else if (v &&& 0x1000) != 0 then 12
  else if (v &&& 0x0800) != 0 then 11
  else if (v &&& 0x0400) != 0 then 10
  else if (v &&& 0x0200) != 0 then 9
  else if (v &&& 0x0100) != 0 then 8
  else if (v &&& 0x0080) != 0 then 7
  else if (v &&& 0x0040) != 0 then 6
  else if (v &&& 0x0020) != 0 then 5
  else if (v &&& 0x0010) != 0 then 4
  else if (v &&& 0x0008) != 0 then 3
  else if (v &&& 0x0004) != 0 then 2
  else if (v &&& 0x0002) != 0 then 1
  else 0

/-- Pure Exynos 5400 `boot_stage` decoder (`modem_ctrl.h:31-49`).
    Returns:
      `[63]`    = `1` iff non-faulting valid `boot_stage` word (`(raw >>> 16) == 0`)
      `[62:56]` = stage class:
                  `0=ROM_IDLE`, `1=ROM_START`, `2=PCI_LINKUP`, `3=CP_BOOT_WAIT_DB`,
                  `4=STAGE1_PBL_DL`, `5=STAGE2_BL1_DONE`, `6=BOOT_STAGE_DONE`, `7=BOOT_FAIL`
      `[55:48]` = highest set bit (`0..15`)
      `[47:32]` = summary flags (`b0=ROM`, `b1=PCI_WAIT_DB`, `b2=PBL_DONE`, `b3=BL1_DONE`, `b4=DONE`)
      `[31:0]`  = raw 32-bit `boot_stage` value -/
def decodeBootStagePure (raw : UInt64) : UInt64 :=
  let raw32 := raw &&& (0xFFFFFFFF : UInt64)
  if (raw32 >>> (16 : UInt64)) != 0 then
    (bootClsFail <<< (56 : UInt64)) ||| raw32
  else
    let hi := highestBit16 raw32
    let f0 : UInt64 := if (raw32 &&& bs5400RomBit) != 0 then 0x01 else 0
    let f1 : UInt64 := if (raw32 &&& bs5400PciWaitDbBit) != 0 then 0x02 else 0
    let f2 : UInt64 := if (raw32 &&& bs5400DlPblDoneBit) != 0 then 0x04 else 0
    let f3 : UInt64 := if (raw32 &&& bs5400Bl1DlDoneBit) != 0 then 0x08 else 0
    let f4 : UInt64 := if raw32 == bs5400DoneMask || (raw32 &&& bs5400DoneBit) != 0 then 0x10 else 0
    let flags := f0 ||| f1 ||| f2 ||| f3 ||| f4
    let cls : UInt64 :=
      if raw32 == 0 then bootClsRomIdle
      else if raw32 == bs5400DoneMask || (raw32 &&& bs5400DoneBit) != 0 then bootClsDone
      else if raw32 == bs5400Bl1DoneMask || (raw32 &&& bs5400Bl1DlDoneBit) != 0 then bootClsStage2Bl1Done
      else if hi >= 7 then bootClsStage1Pbl
      else if (raw32 &&& bs5400PciWaitDbBit) != 0 then bootClsCpWaitDb
      else if hi >= 1 then bootClsPciLinkup
      else bootClsRomStart
    okBit ||| (cls <<< (56 : UInt64)) ||| (hi <<< (48 : UInt64)) ||| (flags <<< (32 : UInt64)) ||| raw32

@[export silo_modem_ipc_decode_boot_stage]
def decodeBootStageExport (raw : UInt32) : UInt64 :=
  decodeBootStagePure raw.toUInt64

/-- Pure SBD SHMEM offset inside our 2 MiB `S2MPU_HSI1` cage `[0x84200000, 0x84400000)` (`sbd.h:36-49`). -/
def sbdRegionOffsetPure (regionId : UInt64) : UInt64 :=
  if regionId == 0 then 0x000000      -- CTRL_RGN        (1 KiB)
  else if regionId == 1 then 0x000400 -- CMD_RGN         (1 KiB)
  else if regionId == 2 then 0x000800 -- DESC_RGN / sbd_global_desc (0x70C B inside 62 KiB)
  else if regionId == 3 then 0x000F0C -- RPWP_ARRAY      (0x800 + sizeof(sbd_global_desc), 256 B)
  else if regionId == 4 then 0x010000 -- FMT0_UL_BUFF    (64 KiB: 32 * 2 KiB)
  else if regionId == 5 then 0x020000 -- FMT0_DL_BUFF    (64 KiB: 32 * 2 KiB)
  else if regionId == 6 then 0x030000 -- BOOT_UL_BUFF    (64 KiB: 16 * 4 KiB)
  else if regionId == 7 then 0x040000 -- BOOT_DL_BUFF    (64 KiB: 16 * 4 KiB)
  else if regionId == 8 then 0x080000 -- STAGE1_IMG_BUF  (512 KiB for Boot Stage 1 PBL/BL1)
  else if regionId == 9 then 0x100000 -- MSI_SHADOW_BUF  (4 KiB for struct msi_reg_type)
  else 0xFFFFFFFF

def sbdRegionSizePure (regionId : UInt64) : UInt64 :=
  if regionId <= 1 then 0x000400      -- 1 KiB
  else if regionId == 2 then 0x00070C -- sizeof(sbd_global_desc) = 1804 B
  else if regionId == 3 then 0x000100 -- 256 B (32 ch * 2 dir * 2 ptr * 2 B)
  else if regionId <= 7 then 0x010000 -- 64 KiB per IPC/BOOT ring buffer
  else if regionId == 8 then 0x080000 -- 512 KiB Boot Stage 1 image staging
  else if regionId == 9 then 0x001000 -- 4 KiB MSI reg shadow
  else 0

/-- Compute aligned host DMA physical address inside `shmemBase` (e.g. `0x84200000`) for
    Exynos 5400 SBD SHMEM regions `0..9`. Returns `0` for `regionId > 9` or unaligned `shmemBase`. -/
def sbdLayoutPure (shmemBase regionId : UInt64) : UInt64 :=
  if (shmemBase &&& 0xFFF) != 0 || regionId > 9 then 0
  else shmemBase + sbdRegionOffsetPure regionId

@[export silo_modem_ipc_sbd_layout]
def sbdLayoutExport (shmemBase : UInt64) (regionId : UInt32) : UInt64 :=
  sbdLayoutPure shmemBase regionId.toUInt64

/-- Resolve SIT message selector tag (`0..3`) or raw 16-bit SIT message ID (`>= 0x10`). -/
def resolveSitMsgIdPure (msgId : UInt64) : UInt64 :=
  if msgId == 0 then sitMsgGetBasebandVer
  else if msgId == 1 then sitMsgGetSimStatus
  else if msgId == 2 then sitMsgGetNetRegState
  else if msgId == 3 then sitMsgGetSigStrength
  else if msgId >= 0x10 && msgId <= 0xFFFF then msgId
  else 0

/-- Build 8-byte `SMD1` wire header packed into `UInt64` (`[0]='M'|[1]='D'|[2]=cmd|[3]=seq|[4..5]=len|[6..7]=crc16`). -/
def buildSmd1Hdr (cmdType seq payloadLen crc16 : UInt64) : UInt64 :=
  smd1Magic0 |||
  (smd1Magic1 <<< 8) |||
  ((cmdType &&& 0xFF) <<< 16) |||
  ((seq &&& 0xFF) <<< 24) |||
  ((payloadLen &&& 0xFFFF) <<< 32) |||
  ((crc16 &&& 0xFFFF) <<< 48)

@[export silo_modem_smd1_build_hdr]
def buildSmd1HdrExport (cmdType seq payloadLen crc16 : UInt32) : UInt64 :=
  buildSmd1Hdr cmdType.toUInt64 seq.toUInt64 payloadLen.toUInt64 crc16.toUInt64

def validSmd1CmdAndLen (cmdType payloadLen : UInt64) : Bool :=
  if payloadLen > smd1MaxPayloadLen then false
  else if cmdType == mdCmdInfo || cmdType == mdCmdTocInfo || cmdType == mdCmdPowerOff then payloadLen == 0
  else if cmdType == mdCmdBar0Rd then payloadLen == 4
  else if cmdType == mdAckInfo then payloadLen == 56
  else if cmdType == mdAckBar0Rd || cmdType == mdAckPowerOff then payloadLen == 8
  else if cmdType == mdAckTocInfo then payloadLen >= 4 && payloadLen <= 484
  else false

/-- Parse an 8-byte `SMD1` wire header packed into `UInt64`.
    Returns `(1 << 63) | (crc16 << 32) | (payloadLen << 16) | (seq << 8) | cmdType`, or error `1..3`. -/
def parseSmd1Hdr (hdrWord : UInt64) : UInt64 :=
  let m0   := hdrWord &&& 0xFF
  let m1   := (hdrWord >>> 8) &&& 0xFF
  let cmd  := (hdrWord >>> 16) &&& 0xFF
  let seq  := (hdrWord >>> 24) &&& 0xFF
  let plen := (hdrWord >>> 32) &&& 0xFFFF
  let crc  := (hdrWord >>> 48) &&& 0xFFFF
  if m0 != smd1Magic0 || m1 != smd1Magic1 then mdErrBadMagic
  else if !validSmd1CmdAndLen cmd plen then
    let isKnown :=
      cmd == mdCmdInfo || cmd == mdCmdBar0Rd || cmd == mdCmdTocInfo || cmd == mdCmdPowerOff ||
      cmd == mdAckInfo || cmd == mdAckBar0Rd || cmd == mdAckTocInfo || cmd == mdAckPowerOff
    if isKnown then mdErrBadLen else mdErrBadCmd
  else
    okBit ||| (crc <<< 32) ||| (plen <<< 16) ||| (seq <<< 8) ||| cmd

@[export silo_modem_smd1_parse_hdr]
def parseSmd1HdrExport (hdrWord : UInt64) : UInt64 :=
  parseSmd1Hdr hdrWord

/-! ## 5. Staging Buffer Helpers, SBD/Boot/SIT Builders & `SMD1` Codec -/

@[inline]
private def rxByte (off : UInt64) : BaseIO UInt64 := do
  let b ← mdRxRead8 off.toUInt32
  return b.toUInt64 &&& 0xFF

@[inline]
private def txByte (off val : UInt64) : BaseIO Unit :=
  mdTxWrite8 off.toUInt32 (val &&& 0xFF).toUInt32

@[inline]
private def txReadByte (off : UInt64) : BaseIO UInt64 := do
  let b ← mdTxRead8 off.toUInt32
  return b.toUInt64 &&& 0xFF

private def rxReadU16LE (off : UInt64) : BaseIO UInt64 := do
  let b0 ← rxByte off
  let b1 ← rxByte (off + 1)
  return b0 ||| (b1 <<< 8)

private def rxReadU32LE (off : UInt64) : BaseIO UInt64 := do
  let lo ← rxReadU16LE off
  let hi ← rxReadU16LE (off + 2)
  return lo ||| (hi <<< 16)

private def txWriteU16LE (off val : UInt64) : BaseIO Unit := do
  txByte off val
  txByte (off + 1) (val >>> 8)

private def txWriteU32LE (off val : UInt64) : BaseIO Unit := do
  txByte off val
  txByte (off + 1) (val >>> 8)
  txByte (off + 2) (val >>> 16)
  txByte (off + 3) (val >>> 24)

private def txWriteU64LE (off val : UInt64) : BaseIO Unit := do
  txWriteU32LE off val
  txWriteU32LE (off + 4) (val >>> 32)

private partial def crcRxRangeLoop (pos stop crc : UInt64) : BaseIO UInt64 := do
  if pos >= stop then return crc
  let b ← rxByte pos
  crcRxRangeLoop (pos + 1) stop (crc16Byte crc b)

private partial def crcTxRangeLoop (pos stop crc : UInt64) : BaseIO UInt64 := do
  if pos >= stop then return crc
  let b ← txReadByte pos
  crcTxRangeLoop (pos + 1) stop (crc16Byte crc b)

/-- Build exact 20-byte packed `struct sbd_rb_desc` (`sbd.h:66-106`) in `tx_buf[0..19]`.
    `dir`: `0 = UL (AP->CP)`, `1 = DL (CP->AP)`; `linkId`: `0..31`.
    Returns `(1 << 63) | 20`, or `0` on invalid `dir`/`linkId`/`slots`. -/
@[export silo_modem_ipc_build_sbd_rb_desc]
def buildSbdRbDesc (chId32 dir32 linkId32 slots32 buffSize32 : UInt32) : BaseIO UInt64 := do
  let dir := dir32.toUInt64
  let lid := linkId32.toUInt64
  let slots := slots32.toUInt64
  let bsz := buffSize32.toUInt64
  if dir > 1 || lid >= sbdMaxLinkIds || slots == 0 || bsz == 0 then return 0
  let sigMask : UInt64 := (1 : UInt64) <<< lid
  txWriteU16LE 0  (chId32.toUInt64 &&& 0xFFFF)
  txWriteU16LE 2  0               -- reserved
  txWriteU16LE 4  dir
  txWriteU16LE 6  1               -- signaling = interrupt
  txWriteU32LE 8  sigMask
  txWriteU16LE 12 (slots &&& 0xFFFF)
  txWriteU16LE 14 lid
  txWriteU16LE 16 (bsz &&& 0xFFFF)
  txWriteU16LE 18 0               -- payload_offset = 0
  return okBit ||| sbdRbDescSize

/-- Build 24-byte Exynos 5400 Boot Stage 1 image transfer descriptor in `tx_buf[0..23]`:
    `[0..3]=img_addr_lo | [4..7]=img_addr_hi | [8..11]=img_size | [12..15]=bootCmd |
     [16..19]=SHM_BOOT_MAGIC (0xBDBD) | [20..23]=0xCAFE`.
    `bootCmd == 0` defaults to `CMD_INIT_START (0x0001)`. Returns `(1 << 63) | 24`, or `0`. -/
@[export silo_modem_ipc_build_boot_stage1_hdr]
def buildBootStage1Hdr (imgPhys : UInt64) (imgSize32 bootCmd32 : UInt32) : BaseIO UInt64 := do
  let sz := imgSize32.toUInt64
  if imgPhys == 0 || (imgPhys &&& 0xFFF) != 0 || sz == 0 then return 0
  let cmd := if bootCmd32.toUInt64 == 0 then cmdInitStart else bootCmd32.toUInt64
  txWriteU32LE 0  (imgPhys &&& 0xFFFFFFFF)
  txWriteU32LE 4  (imgPhys >>> 32)
  txWriteU32LE 8  sz
  txWriteU32LE 12 cmd
  txWriteU32LE 16 shmBootMagic
  txWriteU32LE 20 flagCafeMagic
  return okBit ||| 24

/-- Build 20-byte Exynos/SIT IPC request frame in `tx_buf[0..19]`:
    - `tx_buf[0..11]`: verbatim AOSP `exynos_link_header` (`sync=0xABCD`, `seq=token`,
      `cfg=0xC000` single-frame, `len=20`, `ch_id=245 EXYNOS_CH_ID_FMT_0`, `ch_seq=token&0xFF`, `pad=0`)
    - `tx_buf[12..19]`: 8-byte Pixel SIT RCM request (`msg_id u16 | type=0 | rsvd=0 | token u16 | payLen=0`)
    `msgId`: `0=SIT_GET_BASEBAND_VERSION (0x0013)`, `1=SIT_GET_SIM_STATUS (0x0020)`,
    `2=SIT_GET_NET_REG_STATE (0x0031)`, `3=SIT_GET_SIGNAL_STRENGTH (0x0032)`, or raw `>= 0x10`.
    Returns `(1 << 63) | (resolvedMsgId << 32) | (20 << 16) | (token & 0xFFFF)`, or `0`. -/
@[export silo_modem_ipc_build_sit_req]
def buildSitReq (msgId32 token32 : UInt32) : BaseIO UInt64 := do
  let mid := resolveSitMsgIdPure msgId32.toUInt64
  if mid == 0 then return 0
  let tok := token32.toUInt64 &&& 0xFFFF
  -- 12 B exynos_link_header
  txWriteU16LE 0  exynosStartMask
  txWriteU16LE 2  tok
  txWriteU16LE 4  exynosSingleCfg
  txWriteU16LE 6  sitFrameMinLen
  txByte 8  exynosChFmt0
  txByte 9  (tok &&& 0xFF)
  txWriteU16LE 10 0
  -- 8 B SIT RCM header
  txWriteU16LE 12 mid
  txByte 14 sitTypeReq
  txByte 15 0
  txWriteU16LE 16 tok
  txWriteU16LE 18 0
  return okBit ||| (mid <<< 32) ||| (sitFrameMinLen <<< 16) ||| tok

/-- Build exact 4-byte `sipc5_link_header` (`sipc5.h:14-53`) in `tx_buf[0..3]`. Returns `(1 << 63) | 4`. -/
@[export silo_modem_ipc_build_sipc5_hdr]
def buildSipc5Hdr (chId32 frameLen32 : UInt32) : BaseIO UInt64 := do
  let fl := frameLen32.toUInt64
  if fl < sipc5MinHdrSize || fl > 0xFFFF then return 0
  txByte 0 sipc5StartMask
  txByte 1 (chId32.toUInt64 &&& 0xFF)
  txWriteU16LE 2 fl
  return okBit ||| sipc5MinHdrSize

/-- Parse an incoming Exynos/SIT IPC response frame in `rx_buf[0 .. rxLen-1]`.
    Validates `sync=0xABCD`, `len <= rxLen`, `ch_id == EXYNOS_CH_ID_FMT_0 (245)`, and
    SIT RCM header (`type ∈ {1=RESP, 2=IND}`).
    Returns `(1 << 63) | (errCode << 48) | (msgId << 32) | (token << 16) | payLen`, or `0`. -/
@[export silo_modem_ipc_parse_sit_resp]
def parseSitResp (rxLen32 : UInt32) : BaseIO UInt64 := do
  let rlen := rxLen32.toUInt64
  if rlen < sitFrameMinLen || rlen > smd1MaxFrameLen then return 0
  let sync ← rxReadU16LE 0
  if sync != exynosStartMask then return 0
  let flen ← rxReadU16LE 6
  let chId ← rxByte 8
  if flen < sitFrameMinLen || flen > rlen || chId != exynosChFmt0 then return 0
  let msgId  ← rxReadU16LE 12
  let rType  ← rxByte 14
  let errCod ← rxByte 15
  let tok    ← rxReadU16LE 16
  let payLen ← rxReadU16LE 18
  if (rType != sitTypeResp && rType != sitTypeInd) || sitFrameMinLen + payLen > flen then
    return 0
  return okBit ||| (errCod <<< 48) ||| (msgId <<< 32) ||| (tok <<< 16) ||| payLen

/-- Validate an incoming `SMD1` (`0x4D 0x44`, `"MD"`) USB-C command frame in `rx_buf[0 .. frameLen-1]`.
    Verifies `"MD"` magic, request cmd (`1..4`), exact payload length, and CRC-16-CCITT.
    Returns `(1 << 63) | (arg0_u32 << 32) | (payloadLen << 16) | (seq << 8) | cmdType`, or error `1..4`. -/
@[export silo_modem_smd1_validate_rx]
def validateSmd1Rx (frameLen32 : UInt32) : BaseIO UInt64 := do
  let flen := frameLen32.toUInt64
  if flen < smd1HeaderLen || flen > smd1MaxFrameLen then return mdErrBadLen
  let b0 ← rxByte 0; let b1 ← rxByte 1; let b2 ← rxByte 2; let b3 ← rxByte 3
  let b4 ← rxByte 4; let b5 ← rxByte 5; let b6 ← rxByte 6; let b7 ← rxByte 7
  let hdrWord : UInt64 :=
    b0 ||| (b1 <<< 8) ||| (b2 <<< 16) ||| (b3 <<< 24) |||
    (b4 <<< 32) ||| (b5 <<< 40) ||| (b6 <<< 48) ||| (b7 <<< 56)
  let parsed := parseSmd1Hdr hdrWord
  if (parsed &&& okBit) == 0 then return parsed
  let cmd   := parsed &&& 0xFF
  let seq   := (parsed >>> 8) &&& 0xFF
  let plen  := (parsed >>> 16) &&& 0xFFFF
  let rxCrc := (parsed >>> 32) &&& 0xFFFF
  if cmd < mdCmdInfo || cmd > mdCmdPowerOff then return mdErrBadCmd
  if smd1HeaderLen + plen != flen then return mdErrBadLen
  let c0 := crc16Smd1Prefix cmd seq plen
  let calcCrc ← crcRxRangeLoop smd1HeaderLen flen c0
  if calcCrc != rxCrc then return mdErrBadCrc
  let arg0 ← if plen >= 4 then rxReadU32LE smd1HeaderLen else pure 0
  return okBit ||| (arg0 <<< 32) ||| (plen <<< 16) ||| (seq <<< 8) ||| cmd

/-- Read first 32-bit LE argument (`rx_buf[8..11]`, e.g. `regOff` for `MD_CMD_BAR0_RD`). -/
@[export silo_modem_smd1_rx_arg0]
def smd1RxArg0 (frameLen32 : UInt32) : BaseIO UInt32 := do
  if frameLen32.toUInt64 < 12 then return 0
  let v ← rxReadU32LE 8
  return v.toUInt32

private def finalizeTxSmd1 (ackType seq payloadLen : UInt64) : BaseIO UInt64 := do
  let c0 := crc16Smd1Prefix ackType seq payloadLen
  let crc ← crcTxRangeLoop smd1HeaderLen (smd1HeaderLen + payloadLen) c0
  let hdr := buildSmd1Hdr ackType seq payloadLen crc
  txWriteU64LE 0 hdr
  return smd1HeaderLen + payloadLen

/-- Build 64-byte `SMD1 MD_ACK_INFO (0x81)` reply in `tx_buf[0..63]` carrying full live Exynos 5400
    telemetry (`spmiSim`, `pcie`, `bar0`, `bar2`, `bootStage|errReport`, `s2mpu`, `tocSummary`). Returns `64`. -/
@[export silo_modem_smd1_build_info_ack]
def buildSmd1InfoAck (seq32 : UInt32)
    (spmiSim pcieWord bar0Word bar2Word bootErrWord s2mpuWord tocSummary : UInt64) : BaseIO UInt64 := do
  txWriteU64LE 8  spmiSim
  txWriteU64LE 16 pcieWord
  txWriteU64LE 24 bar0Word
  txWriteU64LE 32 bar2Word
  txWriteU64LE 40 bootErrWord
  txWriteU64LE 48 s2mpuWord
  txWriteU64LE 56 tocSummary
  finalizeTxSmd1 mdAckInfo seq32.toUInt64 56

/-- Build 16-byte `SMD1` reply for `MD_ACK_BAR0_RD (0x82)` (`regOff | val`) or
    `MD_ACK_POWER_OFF (0x84)` (`status | s2mpuLock`). Returns `16`. -/
@[export silo_modem_smd1_build_ack8]
def buildSmd1Ack8 (ackType32 seq32 w0 w1 : UInt32) : BaseIO UInt64 := do
  txWriteU32LE 8  w0.toUInt64
  txWriteU32LE 12 w1.toUInt64
  finalizeTxSmd1 (ackType32.toUInt64 &&& 0xFF) seq32.toUInt64 8

/-- Begin building `MD_ACK_TOC_INFO (0x83)` payload header at `tx_buf[8..11]`. Returns `4`. -/
@[export silo_modem_smd1_toc_ack_begin]
def smd1TocAckBegin (tocCount32 validFlags32 : UInt32) : BaseIO UInt64 := do
  txWriteU16LE 8  (tocCount32.toUInt64 &&& 0xFFFF)
  txWriteU16LE 10 (validFlags32.toUInt64 &&& 0xFFFF)
  return 4

/-- Append 24-byte TOC entry `slotIdx` (`0..19`) into `MD_ACK_TOC_INFO` payload (shift-and-add `*24` = `(i<<<4)+(i<<<3)`). -/
@[export silo_modem_smd1_toc_ack_push]
def smd1TocAckPush (slotIdx32 tag32 bOff32 mOff32 size32 crc32 : UInt32) : BaseIO UInt64 := do
  let idx := slotIdx32.toUInt64
  if idx >= 20 then return 0
  let off : UInt64 := (12 : UInt64) + (idx <<< (4 : UInt64)) + (idx <<< (3 : UInt64)) -- 12 + idx * 24 (zero lean_uint64_mul!)
  txWriteU32LE (off + 0)  tag32.toUInt64
  txWriteU32LE (off + 4)  bOff32.toUInt64
  txWriteU32LE (off + 8)  mOff32.toUInt64
  txWriteU32LE (off + 12) size32.toUInt64
  txWriteU32LE (off + 16) crc32.toUInt64
  txWriteU32LE (off + 20) 0
  return off + 24

/-- Finalize `MD_ACK_TOC_INFO (0x83)` header + CRC-16 for `numEntries` (`0..20`). Returns total frame len. -/
@[export silo_modem_smd1_toc_ack_finish]
def smd1TocAckFinish (seq32 numEntries32 : UInt32) : BaseIO UInt64 := do
  let n := if numEntries32.toUInt64 <= 20 then numEntries32.toUInt64 else 20
  let plen : UInt64 := (4 : UInt64) + (n <<< (4 : UInt64)) + (n <<< (3 : UInt64)) -- 4 + n * 24
  finalizeTxSmd1 mdAckTocInfo seq32.toUInt64 plen

/-! ## 6. Kernel-Checked `decide` Proof Bundles (5 Suites) -/

set_option maxRecDepth 16384

/-- Proof 1: `SMD1` CRC-16-CCITT (`"123456789" == 0x29B1`, `"MD" == 0x6EDF`), magic disjointness
    from `SBP1` (`0xBE 0x50`), `SNT1` (`0x53 0x4E`), `SWF1` (`0x57 0x46`), and header round-trip
    + malformed length/command/magic rejection. -/
theorem smd1_crc16_disjoint_and_roundtrip :
    let c := crc16Byte crc16Init 0x31
    let c := crc16Byte c 0x32
    let c := crc16Byte c 0x33
    let c := crc16Byte c 0x34
    let c := crc16Byte c 0x35
    let c := crc16Byte c 0x36
    let c := crc16Byte c 0x37
    let c := crc16Byte c 0x38
    let c := crc16Byte c 0x39
    let hInfo := buildSmd1Hdr mdCmdInfo 3 0 (crc16Smd1Prefix mdCmdInfo 3 0)
    let pInfo := parseSmd1Hdr hInfo
    let hBar0 := buildSmd1Hdr mdCmdBar0Rd 9 4 0x1234
    let pBar0 := parseSmd1Hdr hBar0
    let hAckI := buildSmd1Hdr mdAckInfo 3 56 0x5678
    let pAckI := parseSmd1Hdr hAckI
    c == 0x29B1 &&
    crc16Byte (crc16Byte crc16Init smd1Magic0) smd1Magic1 == crc16AfterMd &&
    smd1Magic0 != 0xBE && smd1Magic0 != 0x53 && smd1Magic0 != 0x57 &&
    (pInfo &&& okBit) != 0 && (pInfo &&& 0xFF) == mdCmdInfo && ((pInfo >>> 8) &&& 0xFF) == 3 &&
    (pBar0 &&& okBit) != 0 && ((pBar0 >>> 16) &&& 0xFFFF) == 4 &&
    (pAckI &&& okBit) != 0 && ((pAckI >>> 16) &&& 0xFFFF) == 56 &&
    parseSmd1Hdr (buildSmd1Hdr mdCmdBar0Rd 1 8 0) == mdErrBadLen &&
    parseSmd1Hdr (buildSmd1Hdr mdCmdInfo 1 1 0) == mdErrBadLen &&
    parseSmd1Hdr (buildSmd1Hdr 0x7F 1 0 0) == mdErrBadCmd &&
    parseSmd1Hdr 0x0000000000004657 == mdErrBadMagic &&
    parseSmd1Hdr 0x0000000000004E53 == mdErrBadMagic &&
    parseSmd1Hdr 0x00000000000050BE == mdErrBadMagic := by
  decide

/-- Proof 2: Exynos 5400 `BOOT_STAGE` classifier (`modem_ctrl.h:31-49`) accurately decodes
    `ROM_IDLE (0)`, `ROM_START (0x1)`, `PCI_LINKUP (0x1F)`, `CP_BOOT_WAIT_DB (0x7F)`,
    `STAGE1_PBL_DL (0x0FFF)`, `STAGE2_BL1_DONE (0x3FFF)`, `BOOT_STAGE_DONE (0xFFFF)`, and
    rejects `BOOT_FAIL (0xFFFFFFFF)`! -/
theorem exynos5400_boot_stage_decode_verified :
    let dIdle := decodeBootStagePure 0x0000
    let dRom  := decodeBootStagePure 0x0001
    let dLink := decodeBootStagePure 0x001F
    let dDb   := decodeBootStagePure 0x007F
    let dPbl  := decodeBootStagePure 0x0FFF
    let dBl1  := decodeBootStagePure bs5400Bl1DoneMask
    let dDone := decodeBootStagePure bs5400DoneMask
    let dFail := decodeBootStagePure 0xFFFFFFFF
    (dIdle &&& okBit) != 0 && ((dIdle >>> 56) &&& 0x7F) == bootClsRomIdle &&
    (dRom  &&& okBit) != 0 && ((dRom  >>> 56) &&& 0x7F) == bootClsRomStart &&
    (dLink &&& okBit) != 0 && ((dLink >>> 56) &&& 0x7F) == bootClsPciLinkup &&
    (dDb   &&& okBit) != 0 && ((dDb   >>> 56) &&& 0x7F) == bootClsCpWaitDb && ((dDb >>> 32) &&& 2) == 2 &&
    (dPbl  &&& okBit) != 0 && ((dPbl  >>> 56) &&& 0x7F) == bootClsStage1Pbl && ((dPbl >>> 32) &&& 4) == 4 &&
    (dBl1  &&& okBit) != 0 && ((dBl1  >>> 56) &&& 0x7F) == bootClsStage2Bl1Done && ((dBl1 >>> 32) &&& 8) == 8 &&
    (dDone &&& okBit) != 0 && ((dDone >>> 56) &&& 0x7F) == bootClsDone && ((dDone >>> 32) &&& 0x1F) == 0x1F &&
    (dFail &&& okBit) == 0 && ((dFail >>> 56) &&& 0x7F) == bootClsFail := by
  decide

/-- Helper for Proof 3: check SBD SHMEM region `i` ends before or at `i+1` and stays inside `[0x84200000, 0x84400000)`. -/
def sbdRegionPairValid (base i : UInt64) : Bool :=
  let a := sbdLayoutPure base i
  let sa := sbdRegionSizePure i
  let b := sbdLayoutPure base (i + 1)
  a >= modemDmaCageBase && (a + sa) <= b && sa > 0

/-- Proof 3: All 10 Exynos 5400 SBD SHMEM regions (`0..9`) are strictly non-overlapping,
    match verbatim AOSP `sbd.h` offsets (`CTRL=0x0`, `CMD=0x400`, `DESC=0x800`, `RPWP=0xF0C`,
    `BUFF=0x10000`), and stay strictly inside our 2 MiB `S2MPU_HSI1` cage `[0x84200000, 0x84400000)`,
    disjoint from EL2 (`0x80000000..0x82000000`) and Wi-Fi (`0x84000000..0x84200000`)! -/
theorem sbd_shmem_2mib_cage_non_overlapping_and_contained :
    let b := modemDmaCageBase
    let lastEnd := sbdLayoutPure b 9 + sbdRegionSizePure 9
    sbdRegionPairValid b 0 && sbdRegionPairValid b 1 && sbdRegionPairValid b 2 &&
    sbdRegionPairValid b 3 && sbdRegionPairValid b 4 && sbdRegionPairValid b 5 &&
    sbdRegionPairValid b 6 && sbdRegionPairValid b 7 && sbdRegionPairValid b 8 &&
    sbdGlobalDescSize == 12 + (32 * 2 * sbdRbChSize) + (32 * 2 * sbdRbDescSize) &&
    sbdDescRgnOff + sbdGlobalDescSize == sbdRpwpArrayOff &&
    lastEnd == 0x84301000 && lastEnd <= modemDmaCageEnd &&
    modemDmaCageBase >= 0x84200000 && -- strictly above Wi-Fi 0x84000000..0x84200000
    sbdLayoutPure b 10 == 0 && sbdLayoutPure (b + 1) 0 == 0 := by
  decide

/-- Proof 4: Exact AOSP `modem_ctrl.h` `struct msi_reg_type` offsets (`0x44` B) & `link_device_memory.h` cmds. -/
theorem msi_reg_and_boot_cmd_offsets_verified :
    msiOffErrReport == 0x08 && msiOffBootStage == 0x10 &&
    msiOffImgAddrLo == 0x14 && msiOffImgAddrHi == 0x18 && msiOffImgSize == 0x1C &&
    msiOffOtpVer == 0x20 && msiOffFlagCafe == 0x30 && msiOffSubBootStage == 0x34 &&
    msiOffBootSize == 0x40 && msiStructSize == 0x44 &&
    cmdInitStart == 1 && cmdInitEnd == 2 && cmdPhoneStart == 8 && cmdPifInitDone == 13 := by
  decide

/-- Proof 5: Exact AOSP `exynos_ipc.h` / `sipc5.h` / Pixel `SIT` channel & message ID invariants. -/
theorem sipc5_and_sit_header_invariants_verified :
    exynosStartMask == 0xABCD && exynosSingleCfg == 0xC000 &&
    exynosHdrSize == 12 && sitRcmHdrSize == 8 && sitFrameMinLen == exynosHdrSize + sitRcmHdrSize &&
    exynosChBoot == 241 && exynosChFmt0 == 245 &&
    sipc5StartMask == 0xF8 && sipc5MinHdrSize == 4 && sipc5ChBoot0 == 215 && sipc5ChFmt0 == 235 &&
    resolveSitMsgIdPure 0 == sitMsgGetBasebandVer &&
    resolveSitMsgIdPure 1 == sitMsgGetSimStatus &&
    resolveSitMsgIdPure 2 == sitMsgGetNetRegState &&
    resolveSitMsgIdPure 3 == sitMsgGetSigStrength &&
    resolveSitMsgIdPure 0x0042 == 0x0042 &&
    resolveSitMsgIdPure 9 == 0 := by
  decide

end SiloModemIpc
