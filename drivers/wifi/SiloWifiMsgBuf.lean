/-! # SiloWifiMsgBuf — Pure-Lean 4 Broadcom `PCIE_SHARED_VERSION_7` Host DMA Ring Init, MsgBuf IPC, 802.11 EScan & On-Chip WPA2-PSK Join + `SWF1` USB-C Codec

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`, Broadcom `BCM4390` `14E4:4438` over `pcie_1`).
Verified verbatim against AOSP `android-gs-caimito-6.1-android16` `google-modules/wlan/bcmdhd/bcm4390`:
  - `include/bcmpcie.h`:
    - `pciedev_shared_t` (`flags=+0x00`, `trap_addr=+0x04`, `assert_exp_addr=+0x08`,
      `console_addr=+0x14`, `msgtrace_addr=+0x18`, `fwid=+0x1C`, `h2d_mb_data_ptr=+0x28`,
      `d2h_mb_data_ptr=+0x2C`, `rings_info_ptr=+0x30`, `host_dma_scratch_buffer_len=+0x34`,
      `host_dma_scratch_buffer=+0x38`, `flags2=+0x50`, `host_cap=+0x54`)
    - `ring_info_t` (`0x4C` B: `ringmem_ptr=+0x00`, `h2d_w_idx_ptr=+0x04`, `h2d_r_idx_ptr=+0x08`,
      `d2h_w_idx_ptr=+0x0C`, `d2h_r_idx_ptr=+0x10`, `h2d_w_idx_hostaddr=+0x14`,
      `h2d_r_idx_hostaddr=+0x1C`, `d2h_w_idx_hostaddr=+0x24`, `d2h_r_idx_hostaddr=+0x2C`,
      `max_tx_flowrings=+0x34`)
    - `ring_mem_t` (`0x10` B: `idx=+0x00`, `type=+0x02`, `rsvd=+0x03`, `max_item=+0x04`,
      `len_items=+0x06`, `base_addr=+0x08`) for all 5 common rings inside the 2 MiB
      `S2MPU_HSI2` Wi-Fi DMA cage `[0x90200000, 0x90400000)`!
  - `include/bcmmsgbuf.h`: `MSG_TYPE_IOCTLPTR_REQ (0x09)` 40-byte `ioctl_req_msg_t` (32 B core + 8 B `rsvd1`),
    `MSG_TYPE_IOCTLPTR_REQ_ACK (0x0A)`, `MSG_TYPE_IOCTLRESP_BUF_POST (0x0B)` 40-byte `ioctl_resp_evt_buf_post_msg_t`,
    `MSG_TYPE_IOCTL_CMPLT (0x0C)` 24-byte `ioctl_comp_resp_msg_t`, `MSG_TYPE_EVENT_BUF_POST (0x0D)`,
    `MSG_TYPE_WL_EVENT (0x0E)` 24-byte `wlevent_req_msg_t`.
  - `include/wlioctl.h` & `include/wlioctl_defs.h`:
    - `WLC_UP (2)`, `WLC_SET_INFRA (20)`, `WLC_SET_AUTH (22)`, `WLC_SET_SSID (26)`, `WLC_SCAN (50)`,
      `WLC_SET_WSEC (134)`, `WLC_SET_WPA_AUTH (165)`, `WLC_GET_VAR (262)`, `WLC_SET_VAR (263)`,
      `WLC_SET_WSEC_PMK (268)`, `AES_ENABLED (0x04)`, `WPA2_AUTH_PSK (0x80)`, `WSEC_PASSPHRASE (1)`.
    - `wl_escan_params_v1_t` (`72 B`), `wlc_ssid_t` (`36 B`), `wsec_pmk_t` (`262 B`, 4B-aligned `264 B`),
      and `wl_bss_info_t` (v109/v110) + IEEE 802.11 Beacon/Probe-Response IEs.

Security & Freestanding ARM64 EL2 Invariants:
  - ZERO hardcoded Wi-Fi SSIDs or passphrases! Credentials arrive only at runtime over `SWF1`
    and are explicitly zeroized via `silo_wifi_zeroize_tx_range`.
  - Zero Linux, zero `Nat` / `Int` / `String` runtime symbols, zero heap allocations,
    zero changes to `include/lean/lean.h`, zero new C externs (reuses existing `el2_net_rx_read8`,
    `el2_net_tx_read8`, `el2_net_tx_write8` over 512-byte static RX/TX staging buffers).
  - Compact `SWF1` (`0x57 0x46`, `"WF"`) USB-C Wi-Fi Binary Frame Codec, cleanly disjoint from
    `SBP1` (`0xBE 0x50`), `SNT1` (`0x53 0x4E`), and single-byte ASCII commands.
  - 7 kernel-checked `decide` proof bundles covering CRC-16/`SWF1`, `PCIE_SHARED_VERSION_7`,
    `pciedev_shared_t`/`ring_info_t`/`ring_mem_t` offsets, non-overlapping 2 MiB DMA cage layout,
    32B/40B `MSG_TYPE_IOCTLPTR_REQ`, `WLC_GET_VAR`/`escan`/WPA2-PSK payloads, and 802.11 EScan parsing.
-/

namespace SiloWifiMsgBuf

/-! ## 1. Narrow Extern Boundaries (Reuses Existing `pixel_main.c` 512 B Staging Callbacks — 0 New Externs!) -/

/-- Read byte `idx` (`0..511`) from the shared 512 B USB Bulk OUT staging buffer. -/
@[extern "el2_net_rx_read8"]
opaque wifiRxRead8 (idx : UInt32) : BaseIO UInt32

/-- Write byte `val & 0xFF` at `idx` (`0..511`) into the shared 512 B USB Bulk IN staging buffer. -/
@[extern "el2_net_tx_write8"]
opaque wifiTxWrite8 (idx val : UInt32) : BaseIO Unit

/-- Read byte `idx` (`0..511`) from the shared 512 B USB Bulk IN staging buffer (for TX CRC-16). -/
@[extern "el2_net_tx_read8"]
opaque wifiTxRead8 (idx : UInt32) : BaseIO UInt32

/-! ## 2. Broadcom PCIe MsgBuf, Host DMA Cage, 802.11, WPA2-PSK & `SWF1` Constants -/

def okBit : UInt64 := (1 : UInt64) <<< 63

-- Broadcom PCIE_SHARED_VERSION & capability flags (bcmpcie.h:45-120)
def pcieSharedVerMask    : UInt64 := 0x000000FF
def pcieSharedVerMin     : UInt64 := 5
def pcieSharedVer7       : UInt64 := 7
def pcieSharedVerMax     : UInt64 := 10
def pcieSharedAssert     : UInt64 := 0x00000200
def pcieSharedTrap       : UInt64 := 0x00000400
def pcieSharedDmaIndex   : UInt64 := 0x00010000
def pcieShared2ByteIdx   : UInt64 := 0x00100000
def pcieSharedIdma       : UInt64 := 0x00400000
def pcieSharedUseMb      : UInt64 := 0x02000000
def pcieSharedHostRdy    : UInt64 := 0x10000000
def pcieSharedDar        : UInt64 := 0x80000000

-- Verified `pciedev_shared_t` byte offsets in dongle TCM (bcmpcie.h:367-435)
def shOffFlags           : UInt64 := 0x00
def shOffTrapAddr        : UInt64 := 0x04
def shOffAssertExpAddr   : UInt64 := 0x08
def shOffAssertFileAddr  : UInt64 := 0x0C
def shOffAssertLine      : UInt64 := 0x10
def shOffConsoleAddr     : UInt64 := 0x14
def shOffMsgTraceAddr    : UInt64 := 0x18
def shOffFwid            : UInt64 := 0x1C
def shOffH2dMbDataPtr    : UInt64 := 0x28
def shOffD2hMbDataPtr    : UInt64 := 0x2C
def shOffRingsInfoPtr    : UInt64 := 0x30
def shOffScratchBufLen   : UInt64 := 0x34
def shOffScratchBufAddr  : UInt64 := 0x38
def shOffFlags2          : UInt64 := 0x50
def shOffHostCap         : UInt64 := 0x54

-- Verified `ring_info_t` byte offsets in dongle TCM (bcmpcie.h:311-345, sizeof = 0x4C = 76 B)
def riOffRingMemPtr      : UInt64 := 0x00
def riOffH2dWIdxPtr      : UInt64 := 0x04
def riOffH2dRIdxPtr      : UInt64 := 0x08
def riOffD2hWIdxPtr      : UInt64 := 0x0C
def riOffD2hRIdxPtr      : UInt64 := 0x10
def riOffH2dWIdxHost     : UInt64 := 0x14
def riOffH2dRIdxHost     : UInt64 := 0x1C
def riOffD2hWIdxHost     : UInt64 := 0x24
def riOffD2hRIdxHost     : UInt64 := 0x2C
def riOffMaxSubrings     : UInt64 := 0x34 -- max_tx_flowrings
def riOffMaxSubQueues    : UInt64 := 0x36
def riOffMaxCplRings     : UInt64 := 0x38
def riOffMaxVdevs        : UInt64 := 0x3A
def riStructSize         : UInt64 := 0x4C

-- Verified `ring_mem_t` byte offsets in dongle TCM (bcmpcie.h:296-303, sizeof = 0x10 = 16 B)
def rmOffIdx             : UInt64 := 0x00
def rmOffType            : UInt64 := 0x02
def rmOffRsvd            : UInt64 := 0x03
def rmOffMaxItem         : UInt64 := 0x04
def rmOffLenItems        : UInt64 := 0x06
def rmOffBaseAddrLo      : UInt64 := 0x08
def rmOffBaseAddrHi      : UInt64 := 0x0C
def rmStructSize         : UInt64 := 0x10

-- Broadcom Common Message Rings (bcmpcie.h:184-209)
def ringH2dCtrlSubmit    : UInt64 := 0
def ringH2dRxPost        : UInt64 := 1
def ringD2hCtrlComplete  : UInt64 := 2
def ringD2hTxComplete    : UInt64 := 3
def ringD2hRxComplete    : UInt64 := 4
def ringMaxItemsDefault  : UInt64 := 64

-- Host DMA index arrays & scratch/IOCTL/event/RX region IDs inside the 2 MiB S2MPU_HSI2 cage
def dmaRegH2dWIdx        : UInt64 := 5
def dmaRegH2dRIdx        : UInt64 := 6
def dmaRegD2hWIdx        : UInt64 := 7
def dmaRegD2hRIdx        : UInt64 := 8
def dmaRegScratchBuf     : UInt64 := 9
def dmaRegIoctlReqBuf    : UInt64 := 10
def dmaRegIoctlRespBuf   : UInt64 := 11
def dmaRegEventPool      : UInt64 := 12
def dmaRegRxDataPool     : UInt64 := 13

-- S2MPU_HSI2 Wi-Fi 2 MiB DMA cage bounds (strictly outside EL2 / Vault / OLED RAM!)
def wifiDmaCageBase      : UInt64 := 0x90200000
def wifiDmaCageSize      : UInt64 := 0x00200000 -- 2 MiB
def wifiDmaCageEnd       : UInt64 := 0x90400000

-- Broadcom MsgBuf message types (bcmmsgbuf.h:250-275)
def msgTypeIoctlPtrReq   : UInt64 := 0x09
def msgTypeIoctlPtrAck   : UInt64 := 0x0A
def msgTypeIoctlRespPost : UInt64 := 0x0B
def msgTypeIoctlCmplt    : UInt64 := 0x0C
def msgTypeEventBufPost  : UInt64 := 0x0D
def msgTypeWlEvent       : UInt64 := 0x0E
def ioctlReqMsgLen       : UInt64 := 32 -- Core 32 B ioctl_req_msg_t (preserved for Proof 3)
def ioctlCtrlSubItemLen  : UInt64 := 40 -- Full BCM4390 H2DRING_CTRL_SUB_ITEMSIZE (32 B + rsvd1[2])
def ioctlCtrlCplItemLen  : UInt64 := 24 -- D2HRING_CTRL_CMPLT_ITEMSIZE

-- Broadcom WLC ioctl command numbers & WPA2-PSK constants (wlioctl_defs.h & wlioctl.h)
def wlcUp                : UInt64 := 2
def wlcSetInfra          : UInt64 := 20
def wlcSetAuth           : UInt64 := 22
def wlcSetSsid           : UInt64 := 26
def wlcScan              : UInt64 := 50
def wlcSetWsec           : UInt64 := 134
def wlcSetWpaAuth        : UInt64 := 165
def wlcGetVar            : UInt64 := 262
def wlcSetVar            : UInt64 := 263
def wlcSetWsecPmk        : UInt64 := 268
def wlcEEscanResult      : UInt64 := 69

def aesEnabled           : UInt64 := 0x04 -- AES_ENABLED
def wpa2AuthPsk          : UInt64 := 0x80 -- WPA2_AUTH_PSK
def wsecPassphraseFlag   : UInt64 := 1    -- WSEC_PASSPHRASE
def wsecMinPskLen        : UInt64 := 8
def wsecMaxPskLen        : UInt64 := 64
def wsecPmkPayloadLen    : UInt64 := 264  -- sizeof(wsec_pmk_t)=262 padded to 4B alignment
def wlcSsidPayloadLen    : UInt64 := 36   -- uint32 SSID_len + uint8 SSID[32]
def escanReqVerV1        : UInt64 := 1    -- ESCAN_REQ_VERSION_V1
def wlScanActionStart    : UInt64 := 1    -- WL_SCAN_ACTION_START
def dot11BssTypeAny      : UInt64 := 2    -- DOT11_BSSTYPE_ANY
def wlEscanV1StructLen   : UInt64 := 72   -- sizeof(wl_escan_params_v1_t) with 0 explicit channels

-- Broadcom `silo_wifi_build_ioctl_getvar` varTag selectors
def varTagVer            : UInt64 := 0 -- WLC_GET_VAR "ver\0"
def varTagCurEtherAddr   : UInt64 := 1 -- WLC_GET_VAR "cur_etheraddr\0"
def varTagEscan          : UInt64 := 2 -- WLC_SET_VAR "escan\0" + wl_escan_params_v1_t
def varTagWlcUp          : UInt64 := 3 -- WLC_UP (2)
def varTagSupWpa         : UInt64 := 4 -- WLC_SET_VAR "sup_wpa\0" + uint32(1)
def varTagSetInfra       : UInt64 := 5 -- WLC_SET_INFRA (20) = 1
def varTagSetAuth        : UInt64 := 6 -- WLC_SET_AUTH (22) = 0 (open)
def varTagSetWsec        : UInt64 := 7 -- WLC_SET_WSEC (134) = 4 (AES_ENABLED)
def varTagSetWpaAuth     : UInt64 := 8 -- WLC_SET_WPA_AUTH (165) = 0x80 (WPA2_AUTH_PSK)

-- Broadcom wl_bss_info_t verified offsets (wlioctl.h:376-416)
def wlBssVer109          : UInt64 := 109
def wlBssVer110          : UInt64 := 110
def wlBssMinLen          : UInt64 := 0x7C -- 124 B up to ie_length
def wlBssOffSsidLen      : UInt64 := 0x12
def wlBssOffSsid         : UInt64 := 0x13
def wlBssOffChanspec     : UInt64 := 0x48
def wlBssOffRssi         : UInt64 := 0x4E
def wlBssOffCtlCh        : UInt64 := 0x58
def wlBssOffIeOffset     : UInt64 := 0x74
def wlBssOffIeLength     : UInt64 := 0x78

-- IEEE 802.11 Information Element tags
def ieTagSsid            : UInt64 := 0x00
def ieTagDsParam         : UInt64 := 0x03
def ieTagRsn             : UInt64 := 0x30 -- WPA2 / WPA3 RSN IE

-- SWF1 USB-C Wi-Fi Binary Frame constants (magic "WF" = 0x57 0x46)
def swf1Magic0           : UInt64 := 0x57 -- 'W'
def swf1Magic1           : UInt64 := 0x46 -- 'F'
def swf1HeaderLen        : UInt64 := 8
def swf1MaxTcmChunk      : UInt64 := 480  -- 8 B SWF1 hdr + 8 B tcm hdr + 480 B chunk = 496 <= 512 B
def swf1MaxPayloadLen    : UInt64 := 496
def swf1MaxFrameLen      : UInt64 := 512

-- SWF1 Request commands (Mac -> Silo EL2)
def wfCmdInfoReq         : UInt64 := 1    -- payload: 0 B
def wfCmdBar0Rd          : UInt64 := 2    -- payload: 8 B (winAddr LE | regOff LE)
def wfCmdTcmWrite        : UInt64 := 3    -- payload: 8 + 1..480 B (tcmOff LE | chunkLen u16 | flags u16 | data)
def wfCmdArmBoot         : UInt64 := 4    -- payload: 8 B (armResetVec LE | nvramOff LE)
def wfCmdScanReq         : UInt64 := 5    -- payload: 0 B (triggers live BCM4390 escan)
def wfCmdJoinReq         : UInt64 := 6    -- payload: 2 + ssidLen(1..32) + pskLen(0|8..64) B (dynamic, never hardcoded!)

-- SWF1 Reply commands (Silo EL2 -> Mac)
def wfAckInfo            : UInt64 := 0x81 -- payload: 40 B (pcie8 | bar8 | chipId4 | caps4 | erom8 | s2mpu8)
def wfAckBar0Rd          : UInt64 := 0x82 -- payload: 12 B (winAddr4 | regOff4 | val4)
def wfAckTcmWrite        : UInt64 := 0x83 -- payload: 8 B  (tcmOff4 | statusAndWritten4)
def wfAckArmBoot         : UInt64 := 0x84 -- payload: 8 B  (status4 | sharedPtr4)
def wfAckScan            : UInt64 := 0x85 -- payload: 4..496 B (status u8 | bssCount u8 | flags u16 | packed BSS recs)
def wfAckJoin            : UInt64 := 0x86 -- payload: 8 B  (stepMask_and_status u32 | linkState_and_err u32)

-- SWF1 error codes (bit 63 = 0)
def wfErrBadMagic        : UInt64 := 1
def wfErrBadCmd          : UInt64 := 2
def wfErrBadLen          : UInt64 := 3
def wfErrBadCrc          : UInt64 := 4

/-! ## 3. CRC-16-CCITT (Poly `0x1021`, Init `0xFFFF`, Precomputed `"WF"` Seed `0xA225`) -/

def crc16Init     : UInt64 := 0xFFFF
def crc16Poly     : UInt64 := 0x1021
/-- Precomputed CRC-16-CCITT after feeding `SWF1` magic `[0x57, 0x46]` (proved equal by `decide`). -/
def crc16AfterWf  : UInt64 := 0xA225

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

def crc16Swf1Prefix (cmdType seq payloadLen : UInt64) : UInt64 :=
  let c2 := crc16Byte crc16AfterWf (cmdType &&& 0xFF)
  let c3 := crc16Byte c2 (seq &&& 0xFF)
  let c4 := crc16Byte c3 (payloadLen &&& 0xFF)
  crc16Byte c4 ((payloadLen >>> 8) &&& 0xFF)

/-! ## 4. Pure Broadcom `PCIE_SHARED_VERSION_7` Header, Host DMA Ring Layout & MsgBuf Packers -/

/-- Validate Broadcom `pciedev_shared_t` header (`flags`, `trapAddr`, `ringInfoAddr`).
    Checks `PCIE_SHARED_VERSION ∈ 5..10` (v7 on BCM4390), 4-byte aligned non-zero `ringInfoAddr`,
    and absence of `PCIE_SHARED_TRAP` / `PCIE_SHARED_ASSERT`.
    Returns:
      `[63]`     = `1` iff valid & healthy (no trap/assert, version 5..10, valid ring_info ptr)
      `[55:48]`  = `version` (`flags & 0xFF`)
      `[47:40]`  = `capMask` (`bit0=DMA_INDEX`, `bit1=2BYTE_INDICES`, `bit2=HOSTRDY`, `bit3=DAR`,
                              `bit4=USE_MB`, `bit5=IDMA`, `bit6=TRAP`, `bit7=ASSERT`)
      `[39:32]`  = `1` if `trapAddr != 0` else `0`
      `[31:0]`   = `ringInfoAddr` -/
def parseSharedHdrPure (flags trapAddr ringInfoAddr : UInt64) : UInt64 :=
  let ver := flags &&& pcieSharedVerMask
  let b0 : UInt64 := if (flags &&& pcieSharedDmaIndex) != 0 then 0x01 else 0
  let b1 : UInt64 := if (flags &&& pcieShared2ByteIdx) != 0 then 0x02 else 0
  let b2 : UInt64 := if (flags &&& pcieSharedHostRdy)  != 0 then 0x04 else 0
  let b3 : UInt64 := if (flags &&& pcieSharedDar)      != 0 then 0x08 else 0
  let b4 : UInt64 := if (flags &&& pcieSharedUseMb)    != 0 then 0x10 else 0
  let b5 : UInt64 := if (flags &&& pcieSharedIdma)     != 0 then 0x20 else 0
  let b6 : UInt64 := if (flags &&& pcieSharedTrap)     != 0 then 0x40 else 0
  let b7 : UInt64 := if (flags &&& pcieSharedAssert)   != 0 then 0x80 else 0
  let capMask := b0 ||| b1 ||| b2 ||| b3 ||| b4 ||| b5 ||| b6 ||| b7
  let trapNz : UInt64 := if trapAddr != 0 then 1 else 0
  let verOk := ver >= pcieSharedVerMin && ver <= pcieSharedVerMax
  let ringOk := ringInfoAddr != 0 && (ringInfoAddr &&& 3) == 0
  let healthy := (b6 == 0) && (b7 == 0)
  let validFlag : UInt64 := if verOk && ringOk && healthy then okBit else 0
  validFlag ||| (ver <<< 48) ||| (capMask <<< 40) ||| (trapNz <<< 32) ||| (ringInfoAddr &&& 0xFFFFFFFF)

@[export silo_wifi_parse_shared_hdr]
def parseSharedHdrExport (flags trapAddr ringInfoAddr : UInt32) : UInt64 :=
  parseSharedHdrPure flags.toUInt64 trapAddr.toUInt64 ringInfoAddr.toUInt64

/-- Pure host DMA offset inside the 2 MiB `S2MPU_HSI2` Wi-Fi cage (`0x90200000..0x90400000`).
    All 5 common rings are 4 KiB-aligned (`0x00000..0x05000`), followed by 1 KiB-aligned H2D/D2H
    `w_idx`/`r_idx` host DMA index arrays (`0x05000..0x06000`), 4 KiB DMA scratch (`0x06000`),
    4 KiB IOCTL request buffer (`0x07000`), 8 KiB IOCTL response buffer (`0x08000`),
    32 KiB event buffer pool (`0x0A000`), and 128 KiB RX data buffer pool (`0x12000..0x32000`). -/
def msgbufRegionOffsetPure (ringId : UInt64) : UInt64 :=
  if ringId == 0 then 0x00000       -- H2D_CTRL_SUBMIT   (4 KiB: 64 * 40 B = 2560 B)
  else if ringId == 1 then 0x01000  -- H2D_RXPOST        (4 KiB: 64 * 32 B = 2048 B)
  else if ringId == 2 then 0x02000  -- D2H_CTRL_COMPLETE (4 KiB: 64 * 24 B = 1536 B)
  else if ringId == 3 then 0x03000  -- D2H_TX_COMPLETE   (4 KiB: 64 * 24 B = 1536 B)
  else if ringId == 4 then 0x04000  -- D2H_RX_COMPLETE   (4 KiB: 64 * 40 B = 2560 B)
  else if ringId == 5 then 0x05000  -- h2d_w_idx_hostaddr (1 KiB)
  else if ringId == 6 then 0x05400  -- h2d_r_idx_hostaddr (1 KiB)
  else if ringId == 7 then 0x05800  -- d2h_w_idx_hostaddr (1 KiB)
  else if ringId == 8 then 0x05C00  -- d2h_r_idx_hostaddr (1 KiB)
  else if ringId == 9 then 0x06000  -- host_dma_scratch_buffer (4 KiB)
  else if ringId == 10 then 0x07000 -- IOCTL_REQ_BUF  (4 KiB)
  else if ringId == 11 then 0x08000 -- IOCTL_RESP_BUF (8 KiB)
  else if ringId == 12 then 0x0A000 -- EVENT_BUF_POOL (32 KiB: 16 * 2 KiB)
  else if ringId == 13 then 0x12000 -- RX_DATA_POOL   (128 KiB: 64 * 2 KiB)
  else 0xFFFFFFFF

/-- Byte size allocated for each DMA region `0..13` inside the 2 MiB `S2MPU_HSI2` cage. -/
def msgbufRegionSizePure (ringId : UInt64) : UInt64 :=
  if ringId <= 4 then 0x01000       -- 4 KiB per common ring
  else if ringId <= 8 then 0x00400  -- 1 KiB per H2D/D2H index array
  else if ringId <= 10 then 0x01000 -- 4 KiB scratch / IOCTL req
  else if ringId == 11 then 0x02000 -- 8 KiB IOCTL resp
  else if ringId == 12 then 0x08000 -- 32 KiB event pool
  else if ringId == 13 then 0x20000 -- 128 KiB RX data pool
  else 0

/-- Compute the exact aligned host DMA physical address inside `dmaBase` (typically `0x90200000`)
    for common rings `0..4`, index arrays `5..8`, scratch `9`, IOCTL req/resp `10..11`,
    and event/RX buffer pools `12..13`. Returns `0` for `ringId > 13` or unaligned `dmaBase`. -/
def msgbufRingBasePure (dmaBase ringId : UInt64) : UInt64 :=
  if (dmaBase &&& 0xFFF) != 0 || ringId > 13 then 0
  else dmaBase + msgbufRegionOffsetPure ringId

@[export silo_wifi_msgbuf_ring_base]
def msgbufRingBaseExport (dmaBase : UInt64) (ringId : UInt32) : UInt64 :=
  msgbufRingBasePure dmaBase ringId.toUInt64

/-- Broadcom `ring_mem_t.type` for common rings `0..4` (`bcmpcie.h:199-209`). -/
def commonRingTypePure (ringId : UInt64) : UInt64 :=
  if ringId == 0 then 0x01      -- BCMPCIE_H2D_RING_TYPE_CTRL_SUBMIT
  else if ringId == 1 then 0x03 -- BCMPCIE_H2D_RING_TYPE_RXBUFPOST
  else if ringId == 2 then 0x01 -- BCMPCIE_D2H_RING_TYPE_CTRL_CPL
  else if ringId == 3 then 0x02 -- BCMPCIE_D2H_RING_TYPE_TX_CPL
  else if ringId == 4 then 0x03 -- BCMPCIE_D2H_RING_TYPE_RX_CPL
  else 0

/-- Broadcom `ring_mem_t.len_items` for common rings `0..4` (`bcmmsgbuf.h:86-100`).
    `rev7 != 0` selects BCM4390 `PCIE_SHARED_VERSION_7` sizes (`40/32/24/24/40`);
    `rev7 == 0` selects pre-rev7 sizes (`32/32/24/16/32`). Both fit in 4 KiB for 64 items. -/
def commonRingItemLenPure (ringId rev7 : UInt64) : UInt64 :=
  if ringId == 0 then (if rev7 != 0 then 40 else 32)
  else if ringId == 1 then 32
  else if ringId == 2 then 24
  else if ringId == 3 then (if rev7 != 0 then 24 else 16)
  else if ringId == 4 then (if rev7 != 0 then 40 else 32)
  else 0

/-- Pure 64-bit word 0 of 16-byte `ring_mem_t` (`idx | type | rsvd | max_item | len_items`). -/
def ringMemWord0Pure (ringId maxItem itemLen : UInt64) : UInt64 :=
  (ringId &&& (0xFFFF : UInt64)) |||
  (((commonRingTypePure ringId) &&& (0xFF : UInt64)) <<< (16 : UInt64)) |||
  ((maxItem &&& (0xFFFF : UInt64)) <<< (32 : UInt64)) |||
  ((itemLen &&& (0xFFFF : UInt64)) <<< (48 : UInt64))

/-- Pure 64-bit word packers for the Broadcom `ioctl_req_msg_t` (`bcmmsgbuf.h:423`):
      Word 0 (`+0x00..+0x07`): `cmn_msg_hdr_t` (`msg_type=0x09`, `if_id=0`, `flags=0`, `epoch=0`, `reqId`)
      Word 1 (`+0x08..+0x0F`): `cmd` (`[31:0]`), `transId` (`[47:32]`), `input_buf_len` (`[63:48]`)
      Word 2 (`+0x10..+0x17`): `output_buf_len` (`[15:0]`), `rsvd[3]` (`[63:16] = 0`)
      Word 3 (`+0x18..+0x1F`): `host_input_buf_addr` (`low_addr` `[31:0]`, `high_addr` `[63:32]`)
      Word 4 (`+0x20..+0x27`): `rsvd1[2] = 0` (completes 40-byte `H2DRING_CTRL_SUB_ITEMSIZE`) -/
def ioctlReqWord0 (reqId : UInt64) : UInt64 :=
  msgTypeIoctlPtrReq ||| ((reqId &&& 0xFFFFFFFF) <<< 32)

def ioctlReqWord1 (cmd transId bufLen : UInt64) : UInt64 :=
  (cmd &&& (0xFFFFFFFF : UInt64)) |||
  ((transId &&& (0xFFFF : UInt64)) <<< (32 : UInt64)) |||
  ((bufLen &&& (0xFFFF : UInt64)) <<< (48 : UInt64))

def ioctlReqWord2 (bufLen : UInt64) : UInt64 :=
  bufLen &&& 0xFFFF

def ioctlReqWord3 (dmaAddrLo dmaAddrHi : UInt64) : UInt64 :=
  (dmaAddrLo &&& (0xFFFFFFFF : UInt64)) ||| ((dmaAddrHi &&& (0xFFFFFFFF : UInt64)) <<< (32 : UInt64))

/-- Pure 64-bit word 0 & 1 packers for 40-byte `ioctl_resp_evt_buf_post_msg_t` (`bcmmsgbuf.h:443`). -/
def ioctlRespPostWord0 (msgType reqId : UInt64) : UInt64 :=
  (msgType &&& (0xFF : UInt64)) ||| ((reqId &&& (0xFFFFFFFF : UInt64)) <<< (32 : UInt64))

def ioctlRespPostWord1 (bufLen : UInt64) : UInt64 :=
  bufLen &&& 0xFFFF

/-- Pure metadata lookup `(cmd, payloadLen, outBufLen)` for `silo_wifi_build_ioctl_getvar`. -/
def getvarCmdPure (varTag : UInt64) : UInt64 :=
  if varTag == varTagVer || varTag == varTagCurEtherAddr then wlcGetVar
  else if varTag == varTagEscan || varTag == varTagSupWpa then wlcSetVar
  else if varTag == varTagWlcUp then wlcUp
  else if varTag == varTagSetInfra then wlcSetInfra
  else if varTag == varTagSetAuth then wlcSetAuth
  else if varTag == varTagSetWsec then wlcSetWsec
  else if varTag == varTagSetWpaAuth then wlcSetWpaAuth
  else 0

def getvarPayLenPure (varTag : UInt64) : UInt64 :=
  if varTag == varTagVer then 4             -- "ver\0"
  else if varTag == varTagCurEtherAddr then 14 -- "cur_etheraddr\0"
  else if varTag == varTagEscan then 78     -- "escan\0" (6) + wl_escan_params_v1_t (72)
  else if varTag == varTagWlcUp then 4      -- uint32(0)
  else if varTag == varTagSupWpa then 12    -- "sup_wpa\0" (8) + uint32(1) (4)
  else if varTag == varTagSetInfra then 4   -- uint32(1)
  else if varTag == varTagSetAuth then 4    -- uint32(0)
  else if varTag == varTagSetWsec then 4    -- uint32(4) AES_ENABLED
  else if varTag == varTagSetWpaAuth then 4 -- uint32(0x80) WPA2_AUTH_PSK
  else 0

def getvarOutLenPure (varTag : UInt64) : UInt64 :=
  if varTag == varTagVer then 256
  else if varTag == varTagCurEtherAddr then 64
  else getvarPayLenPure varTag

/-! ## 5. Pure `SWF1` (`0x57 0x46`, `"WF"`) Header Parser & Builder -/

/-- Build 8-byte `SWF1` wire header packed into `UInt64` (byte 0 at `[7:0]` .. byte 7 at `[63:56]`):
      `[0]=0x57 'W' | [1]=0x46 'F' | [2]=cmdType | [3]=seq | [4..5]=payloadLen LE | [6..7]=crc16 LE` -/
def buildSwf1Hdr (cmdType seq payloadLen crc16 : UInt64) : UInt64 :=
  swf1Magic0 |||
  (swf1Magic1 <<< 8) |||
  ((cmdType &&& 0xFF) <<< 16) |||
  ((seq &&& 0xFF) <<< 24) |||
  ((payloadLen &&& 0xFFFF) <<< 32) |||
  ((crc16 &&& 0xFFFF) <<< 48)

@[export silo_wifi_swf1_build_hdr]
def buildSwf1HdrExport (cmdType seq payloadLen crc16 : UInt32) : UInt64 :=
  buildSwf1Hdr cmdType.toUInt64 seq.toUInt64 payloadLen.toUInt64 crc16.toUInt64

/-- Validate `SWF1` `(cmdType, payloadLen)` framing invariants for both requests and replies. -/
def validSwf1CmdAndLen (cmdType payloadLen : UInt64) : Bool :=
  if payloadLen > swf1MaxPayloadLen then false
  else if cmdType == wfCmdInfoReq || cmdType == wfCmdScanReq then payloadLen == 0
  else if cmdType == wfCmdBar0Rd || cmdType == wfCmdArmBoot then payloadLen == 8
  else if cmdType == wfCmdTcmWrite then payloadLen >= 9 && payloadLen <= (8 + swf1MaxTcmChunk)
  else if cmdType == wfCmdJoinReq then payloadLen >= 3 && payloadLen <= 98
  else if cmdType == wfAckInfo then payloadLen == 40
  else if cmdType == wfAckBar0Rd then payloadLen == 12
  else if cmdType == wfAckTcmWrite || cmdType == wfAckArmBoot || cmdType == wfAckJoin then payloadLen == 8
  else if cmdType == wfAckScan then payloadLen >= 4 && payloadLen <= swf1MaxPayloadLen
  else false

/-- Parse an 8-byte `SWF1` wire header packed into `UInt64`.
    Returns:
      - On success: `(1 << 63) | (crc16 << 32) | (payloadLen << 16) | (seq << 8) | cmdType`
      - On failure: error code `1..3` (bit 63 = 0). -/
def parseSwf1Hdr (hdrWord : UInt64) : UInt64 :=
  let m0   := hdrWord &&& 0xFF
  let m1   := (hdrWord >>> 8) &&& 0xFF
  let cmd  := (hdrWord >>> 16) &&& 0xFF
  let seq  := (hdrWord >>> 24) &&& 0xFF
  let plen := (hdrWord >>> 32) &&& 0xFFFF
  let crc  := (hdrWord >>> 48) &&& 0xFFFF
  if m0 != swf1Magic0 || m1 != swf1Magic1 then wfErrBadMagic
  else if !validSwf1CmdAndLen cmd plen then
    let isKnown :=
      cmd == wfCmdInfoReq || cmd == wfCmdBar0Rd || cmd == wfCmdTcmWrite || cmd == wfCmdArmBoot ||
      cmd == wfCmdScanReq || cmd == wfCmdJoinReq ||
      cmd == wfAckInfo || cmd == wfAckBar0Rd || cmd == wfAckTcmWrite || cmd == wfAckArmBoot ||
      cmd == wfAckScan || cmd == wfAckJoin
    if isKnown then wfErrBadLen else wfErrBadCmd
  else
    okBit ||| (crc <<< 32) ||| (plen <<< 16) ||| (seq <<< 8) ||| cmd

@[export silo_wifi_swf1_parse_hdr]
def parseSwf1HdrExport (hdrWord : UInt64) : UInt64 :=
  parseSwf1Hdr hdrWord

/-! ## 6. Buffer Helpers, Ring Builders, IOCTL/WPA2-PSK Builders, 802.11 EScan & `SWF1` Codec -/

@[inline]
private def rxByte (off : UInt64) : BaseIO UInt64 := do
  let b ← wifiRxRead8 off.toUInt32
  return b.toUInt64 &&& 0xFF

@[inline]
private def txByte (off val : UInt64) : BaseIO Unit :=
  wifiTxWrite8 off.toUInt32 (val &&& 0xFF).toUInt32

@[inline]
private def txReadByte (off : UInt64) : BaseIO UInt64 := do
  let b ← wifiTxRead8 off.toUInt32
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

private partial def txZeroRangeLoop (pos stop : UInt64) : BaseIO Unit := do
  if pos >= stop then return ()
  txByte pos 0
  txZeroRangeLoop (pos + 1) stop

private partial def rxToTxCopyLoop (src dst rem : UInt64) : BaseIO Unit := do
  if rem == 0 then return ()
  let b ← rxByte src
  txByte dst b
  rxToTxCopyLoop (src + 1) (dst + 1) (rem - 1)

private partial def crcRxRangeLoop (pos stop crc : UInt64) : BaseIO UInt64 := do
  if pos >= stop then return crc
  let b ← rxByte pos
  crcRxRangeLoop (pos + 1) stop (crc16Byte crc b)

private partial def crcTxRangeLoop (pos stop crc : UInt64) : BaseIO UInt64 := do
  if pos >= stop then return crc
  let b ← txReadByte pos
  crcTxRangeLoop (pos + 1) stop (crc16Byte crc b)

/-- Build exact 16-byte Broadcom `ring_mem_t` (`bcmpcie.h:296`) for common ring `ringId ∈ 0..4`
    into `tx_buf[0..15]`, pointing `base_addr` at `msgbufRingBasePure dmaBase ringId`.
    Caller (`pixel_main.c`) copies `tx_buf[0..15]` (4 × u32) into `TCM[ringmem_ptr + ringId * 16]`.
    Returns `(1 << 63) | (max_item << 48) | (len_items << 32) | (ringType << 16) | ringId`, or `0`. -/
@[export silo_wifi_msgbuf_build_ring_mem]
def buildRingMem (dmaBase : UInt64) (ringId32 rev732 : UInt32) : BaseIO UInt64 := do
  let rid := ringId32.toUInt64
  if rid > 4 then return 0
  let base := msgbufRingBasePure dmaBase rid
  if base == 0 then return 0
  let rtype := commonRingTypePure rid
  let itemLen := commonRingItemLenPure rid rev732.toUInt64
  let w0 := ringMemWord0Pure rid ringMaxItemsDefault itemLen
  txWriteU64LE 0 w0
  txWriteU64LE 8 base
  return okBit ||| (ringMaxItemsDefault <<< 48) ||| (itemLen <<< 32) ||| (rtype <<< 16) ||| rid

/-- Parse a `ring_info_t` (`bcmpcie.h:311`) snapshot loaded into `rx_buf[0 .. ringInfoLen-1]`.
    Validates minimum length (`>= 0x36` = 54 B) and 4-byte aligned non-zero `ringmem_ptr`,
    `h2d_w_idx_ptr`, and `d2h_w_idx_ptr`.
    Returns `(1 << 63) | (max_tx_flowrings << 32) | (ringmem_ptr & 0xFFFFFFFF)` or `0`. -/
@[export silo_wifi_parse_ring_info]
def parseRingInfo (ringInfoLen32 : UInt32) : BaseIO UInt64 := do
  let rlen := ringInfoLen32.toUInt64
  if rlen < 0x36 || rlen > swf1MaxFrameLen then return 0
  let ringmemPtr ← rxReadU32LE riOffRingMemPtr
  let h2dWPtr    ← rxReadU32LE riOffH2dWIdxPtr
  let d2hWPtr    ← rxReadU32LE riOffD2hWIdxPtr
  let maxSub     ← rxReadU16LE riOffMaxSubrings
  if ringmemPtr == 0 || (ringmemPtr &&& 3) != 0 then return 0
  if h2dWPtr == 0 || (h2dWPtr &&& 3) != 0 then return 0
  if d2hWPtr == 0 || (d2hWPtr &&& 3) != 0 then return 0
  return okBit ||| ((maxSub &&& 0xFFFF) <<< 32) ||| (ringmemPtr &&& 0xFFFFFFFF)

/-- Build a valid 32-byte Broadcom `MSG_TYPE_IOCTLPTR_REQ (0x09)` H2D control ring descriptor
    into `tx_buf[0..31]` (`bcmmsgbuf.h:423`). (Preserved verbatim for Track W3 compatibility!)
    Returns `(1 << 63) | (32 << 32) | ((transId & 0xFFFF) << 16) | (cmd & 0xFFFF)`. -/
@[export silo_wifi_build_ioctl_req]
def buildIoctlReq (cmd reqId transId bufLen dmaAddrLo dmaAddrHi : UInt32) : BaseIO UInt64 := do
  let c  := cmd.toUInt64
  let r  := reqId.toUInt64
  let t  := transId.toUInt64
  let bl := bufLen.toUInt64
  let lo := dmaAddrLo.toUInt64
  let hi := dmaAddrHi.toUInt64
  txWriteU64LE 0  (ioctlReqWord0 r)
  txWriteU64LE 8  (ioctlReqWord1 c t bl)
  txWriteU64LE 16 (ioctlReqWord2 bl)
  txWriteU64LE 24 (ioctlReqWord3 lo hi)
  return okBit ||| (ioctlReqMsgLen <<< 32) ||| ((t &&& 0xFFFF) <<< 16) ||| (c &&& 0xFFFF)

/-- Internal helper: write 40-byte `ioctl_req_msg_t` into `tx_buf[0..39]`. -/
private def writeIoctlDesc40 (cmd reqId transId inLen outLen ioctlBufPhys : UInt64) : BaseIO Unit := do
  txWriteU64LE 0  (ioctlReqWord0 reqId)
  txWriteU64LE 8  (ioctlReqWord1 cmd transId inLen)
  txWriteU64LE 16 (ioctlReqWord2 outLen)
  txWriteU64LE 24 ioctlBufPhys
  txWriteU64LE 32 0 -- rsvd1[2] = 0 (completes 40-byte H2DRING_CTRL_SUB_ITEMSIZE)

/-- Build BOTH the 40-byte `MSG_TYPE_IOCTLPTR_REQ (0x09)` descriptor (`tx_buf[0..39]`, first 32 B
    are core `ioctl_req_msg_t`) AND the exact Broadcom IOCTL payload (`tx_buf[40 .. 40+payLen-1]`)!
    `varTag` values:
      - `0` -> `WLC_GET_VAR (262)` `"ver\0"` (4 B, out 256 B)
      - `1` -> `WLC_GET_VAR (262)` `"cur_etheraddr\0"` (14 B, out 64 B)
      - `2` -> `WLC_SET_VAR (263)` `"escan\0"` + 72 B `wl_escan_params_v1_t` (78 B)
      - `3` -> `WLC_UP (2)` (4 B zero)
      - `4` -> `WLC_SET_VAR (263)` `"sup_wpa\0"` + `uint32(1)` (12 B, on-chip WPA2 supplicant)
      - `5` -> `WLC_SET_INFRA (20)` + `uint32(1)` (4 B)
      - `6` -> `WLC_SET_AUTH (22)` + `uint32(0)` (4 B, open auth)
      - `7` -> `WLC_SET_WSEC (134)` + `uint32(4)` (4 B, `AES_ENABLED`)
      - `8` -> `WLC_SET_WPA_AUTH (165)` + `uint32(0x80)` (4 B, `WPA2_AUTH_PSK`)
    Returns `(1 << 63) | (cmd << 32) | (40 << 16) | payLen`, or `0` on invalid `varTag`. -/
@[export silo_wifi_build_ioctl_getvar]
def buildIoctlGetVar (varTag32 reqId32 transId32 : UInt32) (ioctlBufPhys : UInt64) : BaseIO UInt64 := do
  let vt := varTag32.toUInt64
  let cmd := getvarCmdPure vt
  let payLen := getvarPayLenPure vt
  if cmd == 0 || payLen == 0 then return 0
  let outLen := getvarOutLenPure vt
  let rid := reqId32.toUInt64
  let tid := transId32.toUInt64
  writeIoctlDesc40 cmd rid tid payLen outLen ioctlBufPhys
  let p := ioctlCtrlSubItemLen -- 40
  if vt == varTagVer then
    -- "ver\0"
    txByte (p + 0) 0x76; txByte (p + 1) 0x65; txByte (p + 2) 0x72; txByte (p + 3) 0x00
  else if vt == varTagCurEtherAddr then
    -- "cur_etheraddr\0"
    txByte (p + 0)  0x63; txByte (p + 1)  0x75; txByte (p + 2)  0x72; txByte (p + 3)  0x5F
    txByte (p + 4)  0x65; txByte (p + 5)  0x74; txByte (p + 6)  0x68; txByte (p + 7)  0x65
    txByte (p + 8)  0x72; txByte (p + 9)  0x61; txByte (p + 10) 0x64; txByte (p + 11) 0x64
    txByte (p + 12) 0x72; txByte (p + 13) 0x00
  else if vt == varTagEscan then
    -- "escan\0" (6 B) + wl_escan_params_v1_t (72 B = 0x48)
    txByte (p + 0) 0x65; txByte (p + 1) 0x73; txByte (p + 2) 0x63
    txByte (p + 3) 0x61; txByte (p + 4) 0x6E; txByte (p + 5) 0x00
    let e := p + 6
    txZeroRangeLoop e (e + wlEscanV1StructLen)
    txWriteU32LE (e + 0) escanReqVerV1            -- version = 1
    txWriteU16LE (e + 4) wlScanActionStart        -- action  = WL_SCAN_ACTION_START (1)
    txWriteU16LE (e + 6) (tid &&& 0xFFFF)         -- sync_id = transId
    -- params (e + 8): ssid={0, ""}, bssid=+0x24 = FF:FF:FF:FF:FF:FF, bss_type=+0x2A = 2 (ANY), scan_type=0
    let sp := e + 8
    txByte (sp + 0x24) 0xFF; txByte (sp + 0x25) 0xFF; txByte (sp + 0x26) 0xFF
    txByte (sp + 0x27) 0xFF; txByte (sp + 0x28) 0xFF; txByte (sp + 0x29) 0xFF
    txByte (sp + 0x2A) dot11BssTypeAny
    txByte (sp + 0x2B) 0x00
    -- nprobes=-1, active_time=-1, passive_time=-1, home_time=-1, channel_num=0 (default all channels)
    txWriteU32LE (sp + 0x2C) 0xFFFFFFFF
    txWriteU32LE (sp + 0x30) 0xFFFFFFFF
    txWriteU32LE (sp + 0x34) 0xFFFFFFFF
    txWriteU32LE (sp + 0x38) 0xFFFFFFFF
    txWriteU32LE (sp + 0x3C) 0x00000000
  else if vt == varTagWlcUp then
    txWriteU32LE p 0
  else if vt == varTagSupWpa then
    -- "sup_wpa\0" + uint32(1)
    txByte (p + 0) 0x73; txByte (p + 1) 0x75; txByte (p + 2) 0x70; txByte (p + 3) 0x5F
    txByte (p + 4) 0x77; txByte (p + 5) 0x70; txByte (p + 6) 0x61; txByte (p + 7) 0x00
    txWriteU32LE (p + 8) 1
  else if vt == varTagSetInfra then
    txWriteU32LE p 1
  else if vt == varTagSetAuth then
    txWriteU32LE p 0
  else if vt == varTagSetWsec then
    txWriteU32LE p aesEnabled
  else
    txWriteU32LE p wpa2AuthPsk
  return okBit ||| (cmd <<< 32) ||| (ioctlCtrlSubItemLen <<< 16) ||| payLen

/-- Build 40-byte `ioctl_resp_evt_buf_post_msg_t` (`bcmmsgbuf.h:443`) into `tx_buf[0..39]` for
    `MSG_TYPE_IOCTLRESP_BUF_POST (0x0B)` or `MSG_TYPE_EVENT_BUF_POST (0x0D)`.
    Returns `(1 << 63) | (40 << 32) | ((bufLen & 0xFFFF) << 16) | msgType` or `0`. -/
@[export silo_wifi_build_ioctl_resp_post]
def buildIoctlRespPost (msgType32 reqId32 bufLen32 : UInt32) (bufPhys : UInt64) : BaseIO UInt64 := do
  let mt := msgType32.toUInt64 &&& 0xFF
  let bl := bufLen32.toUInt64 &&& 0xFFFF
  if (mt != msgTypeIoctlRespPost && mt != msgTypeEventBufPost) || bl == 0 || bufPhys == 0 then
    return 0
  txWriteU64LE 0  (ioctlRespPostWord0 mt reqId32.toUInt64)
  txWriteU64LE 8  (ioctlRespPostWord1 bl)
  txWriteU64LE 16 bufPhys
  txWriteU64LE 24 0
  txWriteU64LE 32 0
  return okBit ||| (ioctlCtrlSubItemLen <<< 32) ||| (bl <<< 16) ||| mt

/-- Parse a 24-byte D2H control completion (`MSG_TYPE_IOCTL_CMPLT = 0x0C`,
    `MSG_TYPE_IOCTLPTR_REQ_ACK = 0x0A`, `MSG_TYPE_IOCTLRESP_BUF_POST = 0x0B`, or
    `MSG_TYPE_WL_EVENT = 0x0E`) located in `rx_buf[0 .. respLen-1]` (`bcmmsgbuf.h:801`).
    Returns:
      `[63]`    = `1` iff valid completion with `status == 0` (`BCMPCIE_SUCCESS`)
      `[55:48]` = `msg_type`
      `[47:32]` = `status & 0xFFFF` (signed 16-bit completion status)
      `[31:16]` = `trans_id` (or `seqnum` for `MSG_TYPE_WL_EVENT`)
      `[15:0]`  = `resp_len` (or `event_data_len` for `MSG_TYPE_WL_EVENT`)
    Returns `0` if `respLen < 24` or unrecognized `msg_type`. -/
@[export silo_wifi_parse_ioctl_resp]
def parseIoctlResp (respLen32 : UInt32) : BaseIO UInt64 := do
  let rlen := respLen32.toUInt64
  if rlen < ioctlCtrlCplItemLen || rlen > swf1MaxFrameLen then return 0
  let mt ← rxByte 0
  let known := mt == msgTypeIoctlCmplt || mt == msgTypeIoctlPtrAck ||
               mt == msgTypeIoctlRespPost || mt == msgTypeWlEvent
  if !known then return 0
  let status16 ← rxReadU16LE 8
  let dataLen  ← rxReadU16LE 12
  let transId  ← rxReadU16LE 14
  let okFlag : UInt64 := if status16 == 0 then okBit else 0
  return okFlag ||| (mt <<< 48) ||| (status16 <<< 32) ||| (transId <<< 16) ||| dataLen

/-- Dynamically build `WLC_SET_WSEC_PMK (268)` (`wsec_pmk_t`, 264 B 4B-aligned) + 40-byte
    `MSG_TYPE_IOCTLPTR_REQ (0x09)` descriptor in `tx_buf[0..303]`.
    Reads the WPA2-PSK passphrase (`8..64 B`) dynamically from `rx_buf[pskRxOff .. pskRxOff+pskLen-1]`
    (NEVER hardcoded in source!). Caller must call `silo_wifi_zeroize_tx_range(40, 264)` immediately
    after copying to DMA and zeroize the DMA buffer after `WLC_SET_WSEC_PMK` completes!
    Returns `(1 << 63) | (268 << 32) | (40 << 16) | 264`, or `0` on invalid bounds/length. -/
@[export silo_wifi_build_wsec_pmk]
def buildWsecPmk (pskRxOff32 pskLen32 reqId32 transId32 : UInt32) (ioctlBufPhys : UInt64) : BaseIO UInt64 := do
  let srcOff := pskRxOff32.toUInt64
  let plen   := pskLen32.toUInt64
  if plen < wsecMinPskLen || plen > wsecMaxPskLen || srcOff + plen > swf1MaxFrameLen then
    return 0
  writeIoctlDesc40 wlcSetWsecPmk reqId32.toUInt64 transId32.toUInt64 wsecPmkPayloadLen wsecPmkPayloadLen ioctlBufPhys
  let p := ioctlCtrlSubItemLen -- 40
  txZeroRangeLoop p (p + wsecPmkPayloadLen)
  txWriteU16LE (p + 0) plen                -- wsec_pmk_t.key_len
  txWriteU16LE (p + 2) wsecPassphraseFlag  -- wsec_pmk_t.flags = WSEC_PASSPHRASE (1)
  rxToTxCopyLoop srcOff (p + 4) plen       -- wsec_pmk_t.key[0..plen-1]
  -- opt_len at p + 260 is already 0 from txZeroRangeLoop
  return okBit ||| (wlcSetWsecPmk <<< 32) ||| (ioctlCtrlSubItemLen <<< 16) ||| wsecPmkPayloadLen

/-- Dynamically build `WLC_SET_SSID (26)` (`wlc_ssid_t`, 36 B) + 40-byte `MSG_TYPE_IOCTLPTR_REQ (0x09)`
    descriptor in `tx_buf[0..75]`, reading the SSID (`1..32 B`) from `rx_buf[ssidRxOff ..]`.
    Returns `(1 << 63) | (26 << 32) | (40 << 16) | 36`, or `0` on invalid bounds/length. -/
@[export silo_wifi_build_set_ssid]
def buildSetSsid (ssidRxOff32 ssidLen32 reqId32 transId32 : UInt32) (ioctlBufPhys : UInt64) : BaseIO UInt64 := do
  let srcOff := ssidRxOff32.toUInt64
  let slen   := ssidLen32.toUInt64
  if slen == 0 || slen > 32 || srcOff + slen > swf1MaxFrameLen then
    return 0
  writeIoctlDesc40 wlcSetSsid reqId32.toUInt64 transId32.toUInt64 wlcSsidPayloadLen wlcSsidPayloadLen ioctlBufPhys
  let p := ioctlCtrlSubItemLen -- 40
  txZeroRangeLoop p (p + wlcSsidPayloadLen)
  txWriteU32LE p slen                  -- wlc_ssid_t.SSID_len
  rxToTxCopyLoop srcOff (p + 4) slen   -- wlc_ssid_t.SSID[0..slen-1]
  return okBit ||| (wlcSetSsid <<< 32) ||| (ioctlCtrlSubItemLen <<< 16) ||| wlcSsidPayloadLen

/-- Explicitly zeroize `tx_buf[startOff .. startOff+len-1]` (clamped to 512 B) to scrub
    WPA2-PSK credentials from EL2 RAM immediately after `WLC_SET_WSEC_PMK` DMA handoff. -/
@[export silo_wifi_zeroize_tx_range]
def zeroizeTxRange (startOff32 len32 : UInt32) : BaseIO UInt64 := do
  let s := startOff32.toUInt64
  let l := len32.toUInt64
  if s >= swf1MaxFrameLen then return 0
  let stop := if s + l <= swf1MaxFrameLen then s + l else swf1MaxFrameLen
  txZeroRangeLoop s stop
  return stop - s

/-- Scan inside a single 802.11 RSN IE body (`pos .. stop`) for WPA3-SAE AKM OUI `00-0F-AC-08`. -/
private partial def scanRsnForSaeLoop (pos stop : UInt64) : BaseIO UInt64 := do
  if pos + 4 > stop then return 0
  let b0 ← rxByte pos
  let b1 ← rxByte (pos + 1)
  let b2 ← rxByte (pos + 2)
  let b3 ← rxByte (pos + 3)
  if b0 == 0x00 && b1 == 0x0F && b2 == 0xAC && b3 == 0x08 then
    return 1
  scanRsnForSaeLoop (pos + 1) stop

/-- Walk IEEE 802.11 Information Element TLVs (`[tag, len, data[len]]`) in `rx_buf[pos .. limit-1]`.
    Accumulates packed `(ssidLen << 48) | (channel << 40) | (rsnFlag << 24) | ssidOff`. -/
private partial def scanBeaconIesLoop (pos limit fuel ssidLen ssidOff ch rsnFlag : UInt64) : BaseIO UInt64 := do
  if fuel == 0 || pos + 2 > limit then
    return (ssidLen <<< 48) ||| (ch <<< 40) ||| (rsnFlag <<< 24) ||| (ssidOff &&& 0xFFFFFF)
  let tag ← rxByte pos
  let len ← rxByte (pos + 1)
  let dataOff := pos + 2
  let nextPos := dataOff + len
  if nextPos > limit then
    return (ssidLen <<< 48) ||| (ch <<< 40) ||| (rsnFlag <<< 24) ||| (ssidOff &&& 0xFFFFFF)
  let (ssidLen', ssidOff') :=
    if tag == ieTagSsid && ssidLen == 0 && len > 0 && len <= 32 then (len, dataOff)
    else (ssidLen, ssidOff)
  let ch' ←
    if tag == ieTagDsParam && ch == 0 && len >= 1 then rxByte dataOff
    else pure ch
  let rsnFlag' ←
    if tag == ieTagRsn then do
      let sae ← scanRsnForSaeLoop dataOff nextPos
      pure (rsnFlag ||| 1 ||| (if sae != 0 then 2 else 0))
    else pure rsnFlag
  scanBeaconIesLoop nextPos limit (fuel - 1) ssidLen' ssidOff' ch' rsnFlag'

/-- Pure-Lean IEEE 802.11 `wl_bss_info_t` (v109/v110) / Beacon IE parser over `rx_buf[rxOff .. rxOff+rxLen-1]`.
    Extracts SSID length & offset (header `+0x12/+0x13` with IE Tag `0x00` fallback), channel
    (`ctl_ch +0x58` / `chanspec +0x48` / DS Tag `0x03`), `RSSI` low byte (`+0x4E`, signed dBm),
    and `rsnFlag` (`bit 0` = WPA2 RSN Tag `0x30`, `bit 1` = WPA3 SAE `00-0F-AC-08`).
    Returns:
      `(1 << 63) | (ssidLen << 48) | (channel << 40) | (rssiU8 << 32) | (rsnFlag << 24) | ssidOff`
    or `0` on invalid/truncated record. -/
@[export silo_wifi_parse_escan_bss]
def parseEscanBss (rxOff32 rxLen32 : UInt32) : BaseIO UInt64 := do
  let rxOff := rxOff32.toUInt64
  let rxLen := rxLen32.toUInt64
  if rxLen < wlBssMinLen || rxOff + rxLen > swf1MaxFrameLen then return 0
  let ver    ← rxReadU32LE rxOff
  let recLen ← rxReadU32LE (rxOff + 4)
  if ver < wlBssVer109 || ver > 116 || recLen < wlBssMinLen then
    return 0
  let rawSsidLen ← rxByte (rxOff + wlBssOffSsidLen)
  let ssidLen := if rawSsidLen <= 32 then rawSsidLen else 32
  let ssidOff := rxOff + wlBssOffSsid
  let chanspec ← rxReadU16LE (rxOff + wlBssOffChanspec)
  let ctlCh    ← rxByte (rxOff + wlBssOffCtlCh)
  let ch0 := if ctlCh != 0 then ctlCh else (chanspec &&& 0xFF)
  let rssi16 ← rxReadU16LE (rxOff + wlBssOffRssi)
  let rssiU8 := rssi16 &&& 0xFF
  let ieOffRel ← rxReadU16LE (rxOff + wlBssOffIeOffset)
  let ieLen    ← rxReadU32LE (rxOff + wlBssOffIeLength)
  let effLen := if recLen <= rxLen then recLen else rxLen
  let recEnd := rxOff + effLen
  let ieStart := rxOff + ieOffRel
  let ieRes ←
    if ieOffRel >= wlBssMinLen && ieStart <= recEnd then
      let ieStop := if ieStart + ieLen <= recEnd then ieStart + ieLen else recEnd
      scanBeaconIesLoop ieStart ieStop 32 ssidLen ssidOff ch0 0
    else
      pure ((ssidLen <<< 48) ||| (ch0 <<< 40) ||| (ssidOff &&& 0xFFFFFF))
  let fSsidLen := (ieRes >>> 48) &&& 0xFF
  let fCh      := (ieRes >>> 40) &&& 0xFF
  let fRsn     := (ieRes >>> 24) &&& 0xFF
  let fSsidOff := ieRes &&& 0xFFFFFF
  return okBit ||| (fSsidLen <<< 48) ||| (fCh <<< 40) ||| (rssiU8 <<< 32) ||| (fRsn <<< 24) ||| fSsidOff

/-- Validate an incoming `SWF1` USB-C Wi-Fi command frame in `rx_buf[0 .. frameLen-1]`.
    Verifies `"WF"` magic, request cmd (`1..6`), exact payload length, and full CRC-16-CCITT.
    Returns on success:
      `(1 << 63) | (arg0_u32 << 32) | (payloadLen << 16) | (seq << 8) | cmdType`
    Returns error code `1..4` (bit 63 = 0) on failure. -/
@[export silo_wifi_swf1_validate_rx]
def validateSwf1Rx (frameLen32 : UInt32) : BaseIO UInt64 := do
  let frameLen := frameLen32.toUInt64
  if frameLen < swf1HeaderLen || frameLen > swf1MaxFrameLen then return wfErrBadLen
  let b0 ← rxByte 0
  let b1 ← rxByte 1
  let b2 ← rxByte 2
  let b3 ← rxByte 3
  let b4 ← rxByte 4
  let b5 ← rxByte 5
  let b6 ← rxByte 6
  let b7 ← rxByte 7
  let hdrWord : UInt64 :=
    b0 ||| (b1 <<< 8) ||| (b2 <<< 16) ||| (b3 <<< 24) |||
    (b4 <<< 32) ||| (b5 <<< 40) ||| (b6 <<< 48) ||| (b7 <<< 56)
  let parsed := parseSwf1Hdr hdrWord
  if (parsed &&& okBit) == 0 then return parsed
  let cmd   := parsed &&& 0xFF
  let seq   := (parsed >>> 8) &&& 0xFF
  let plen  := (parsed >>> 16) &&& 0xFFFF
  let rxCrc := (parsed >>> 32) &&& 0xFFFF
  if cmd < wfCmdInfoReq || cmd > wfCmdJoinReq then return wfErrBadCmd
  if swf1HeaderLen + plen != frameLen then return wfErrBadLen
  let c0 := crc16Swf1Prefix cmd seq plen
  let calcCrc ← crcRxRangeLoop swf1HeaderLen frameLen c0
  if calcCrc != rxCrc then return wfErrBadCrc
  let arg0 ← if plen >= 4 then rxReadU32LE swf1HeaderLen else pure 0
  return okBit ||| (arg0 <<< 32) ||| (plen <<< 16) ||| (seq <<< 8) ||| cmd

/-- Parse a validated `SWF1 WF_CMD_JOIN_REQ (6)` frame in `rx_buf[0 .. frameLen-1]`:
    payload layout at `rx_buf[8..]`: `ssidLen u8 (1..32) | pskLen u8 (0 or 8..64) | ssid | psk`.
    Returns `(1 << 63) | (pskOff << 40) | (pskLen << 32) | (ssidOff << 16) | ssidLen`, or `0`. -/
@[export silo_wifi_swf1_parse_join_req]
def parseSwf1JoinReq (frameLen32 : UInt32) : BaseIO UInt64 := do
  let flen := frameLen32.toUInt64
  if flen < 11 || flen > 106 then return 0 -- 8 hdr + 2 len + 1..32 ssid + 0..64 psk
  let ssidLen ← rxByte 8
  let pskLen  ← rxByte 9
  let pskOk := pskLen == 0 || (pskLen >= wsecMinPskLen && pskLen <= wsecMaxPskLen)
  if ssidLen == 0 || ssidLen > 32 || !pskOk then return 0
  if 10 + ssidLen + pskLen != flen then return 0
  let ssidOff : UInt64 := 10
  let pskOff  : UInt64 := 10 + ssidLen
  return okBit ||| (pskOff <<< 40) ||| (pskLen <<< 32) ||| (ssidOff <<< 16) ||| ssidLen

/-- Read first 32-bit LE argument (`rx_buf[8..11]`) of a validated `SWF1` command frame:
    `winAddr` (`WF_BAR0_RD`), `tcmOff` (`WF_TCM_WRITE`), or `armResetVec` (`WF_ARM_BOOT`). -/
@[export silo_wifi_swf1_rx_arg0]
def swf1RxArg0 (frameLen32 : UInt32) : BaseIO UInt32 := do
  if frameLen32.toUInt64 < 12 then return 0
  let v ← rxReadU32LE 8
  return v.toUInt32

/-- Read second 32-bit LE argument (`rx_buf[12..15]`) of a validated `SWF1` command frame:
    `regOff` (`WF_BAR0_RD`), `chunkLen | (flags << 16)` (`WF_TCM_WRITE`), or `nvramOff` (`WF_ARM_BOOT`). -/
@[export silo_wifi_swf1_rx_arg1]
def swf1RxArg1 (frameLen32 : UInt32) : BaseIO UInt32 := do
  if frameLen32.toUInt64 < 16 then return 0
  let v ← rxReadU32LE 12
  return v.toUInt32

private def finalizeTxSwf1 (ackType seq payloadLen : UInt64) : BaseIO UInt64 := do
  let c0 := crc16Swf1Prefix ackType seq payloadLen
  let crc ← crcTxRangeLoop swf1HeaderLen (swf1HeaderLen + payloadLen) c0
  let hdr := buildSwf1Hdr ackType seq payloadLen crc
  txWriteU64LE 0 hdr
  return swf1HeaderLen + payloadLen

/-- Build a 48-byte `SWF1 WF_INFO_ACK (0x81)` reply into `tx_buf[0..47]` carrying full
    `BCM4390` PCIe/BAR/ChipCommon/EROM/S2MPU telemetry with CRC-16-CCITT. Returns `48`. -/
@[export silo_wifi_swf1_build_info_ack]
def buildSwf1InfoAck (seq32 : UInt32) (pcieWord barWord eromWord s2mpuWord : UInt64)
    (chipId32 caps32 : UInt32) : BaseIO UInt64 := do
  txWriteU64LE 8  pcieWord
  txWriteU64LE 16 barWord
  txWriteU32LE 24 chipId32.toUInt64
  txWriteU32LE 28 caps32.toUInt64
  txWriteU64LE 32 eromWord
  txWriteU64LE 40 s2mpuWord
  finalizeTxSwf1 wfAckInfo seq32.toUInt64 40

/-- Build a `SWF1` reply for `WF_BAR0_RD_ACK (0x82)` (12 B payload -> 20 B frame) or
    `WF_TCM_WRITE_ACK (0x83)` / `WF_ARM_BOOT_ACK (0x84)` / `WF_ACK_JOIN (0x86)`
    (8 B payload -> 16 B frame). Returns total `SWF1` frame length (`16` or `20`). -/
@[export silo_wifi_swf1_build_ack12]
def buildSwf1Ack12 (ackType32 seq32 w0 w1 w2 : UInt32) : BaseIO UInt64 := do
  let ack := ackType32.toUInt64 &&& 0xFF
  txWriteU32LE 8  w0.toUInt64
  txWriteU32LE 12 w1.toUInt64
  if ack == wfAckBar0Rd then
    txWriteU32LE 16 w2.toUInt64
    finalizeTxSwf1 ack seq32.toUInt64 12
  else
    finalizeTxSwf1 ack seq32.toUInt64 8

/-! ## 7. Kernel-Checked `decide` Proof Bundles (7 Suites) -/

set_option maxRecDepth 16384

/-- Proof 1: CRC-16-CCITT `"123456789" == 0x29B1`, precomputed `"WF"` seed `0xA225`,
    `SWF1` magic disjointness from `SBP1` (`0xBE 0x50`), `SNT1` (`0x53 0x4E`), and ASCII console
    cmds (`'F'/'P'/'U'/'B'/'H'/'R'/'w'/'m'/'L'`), plus header round-trip & malformed rejection. -/
theorem swf1_crc16_disjoint_and_roundtrip :
    let c := crc16Byte crc16Init 0x31
    let c := crc16Byte c 0x32
    let c := crc16Byte c 0x33
    let c := crc16Byte c 0x34
    let c := crc16Byte c 0x35
    let c := crc16Byte c 0x36
    let c := crc16Byte c 0x37
    let c := crc16Byte c 0x38
    let c := crc16Byte c 0x39
    let hInfo := buildSwf1Hdr wfCmdInfoReq 5 0 (crc16Swf1Prefix wfCmdInfoReq 5 0)
    let pInfo := parseSwf1Hdr hInfo
    let hTcm  := buildSwf1Hdr wfCmdTcmWrite 0x2A 488 0x1234
    let pTcm  := parseSwf1Hdr hTcm
    let hScan := buildSwf1Hdr wfCmdScanReq 7 0 0xABCD
    let pScan := parseSwf1Hdr hScan
    let hJoin := buildSwf1Hdr wfCmdJoinReq 8 24 0x4321
    let pJoin := parseSwf1Hdr hJoin
    c == 0x29B1 &&
    crc16Byte (crc16Byte crc16Init swf1Magic0) swf1Magic1 == crc16AfterWf &&
    swf1Magic0 != 0xBE && swf1Magic0 != 0x53 &&
    swf1Magic0 != 0x46 && swf1Magic0 != 0x50 && swf1Magic0 != 0x55 &&
    swf1Magic0 != 0x42 && swf1Magic0 != 0x48 && swf1Magic0 != 0x52 &&
    swf1Magic0 != 0x77 && swf1Magic0 != 0x6D && swf1Magic0 != 0x4C &&
    (pInfo &&& okBit) != 0 && (pInfo &&& 0xFF) == wfCmdInfoReq && ((pInfo >>> 8) &&& 0xFF) == 5 &&
    (pTcm &&& okBit) != 0 && ((pTcm >>> 16) &&& 0xFFFF) == 488 && ((pTcm >>> 32) &&& 0xFFFF) == 0x1234 &&
    (pScan &&& okBit) != 0 && (pScan &&& 0xFF) == wfCmdScanReq &&
    (pJoin &&& okBit) != 0 && (pJoin &&& 0xFF) == wfCmdJoinReq && ((pJoin >>> 16) &&& 0xFFFF) == 24 &&
    parseSwf1Hdr (buildSwf1Hdr wfCmdTcmWrite 1 489 0) == wfErrBadLen &&
    parseSwf1Hdr (buildSwf1Hdr wfCmdBar0Rd 1 4 0) == wfErrBadLen &&
    parseSwf1Hdr (buildSwf1Hdr wfCmdScanReq 1 1 0) == wfErrBadLen &&
    parseSwf1Hdr (buildSwf1Hdr wfCmdJoinReq 1 2 0) == wfErrBadLen &&
    parseSwf1Hdr (buildSwf1Hdr wfCmdJoinReq 1 99 0) == wfErrBadLen &&
    parseSwf1Hdr (buildSwf1Hdr 0x7F 1 0 0) == wfErrBadCmd &&
    parseSwf1Hdr 0x0000000000004E53 == wfErrBadMagic &&
    parseSwf1Hdr 0x00000000000050BE == wfErrBadMagic := by
  decide

/-- Proof 2: Broadcom `PCIE_SHARED_VERSION_7` header decode validates versions `5..10`, extracts
    exact capability bitmask & `ring_info` pointer, and rejects traps, asserts, bad versions,
    and misaligned/null ring pointers. -/
theorem pcie_shared_v7_header_decode_verified :
    let flagsV7 : UInt64 := pcieSharedVer7 ||| pcieSharedDmaIndex ||| pcieShared2ByteIdx |||
                            pcieSharedHostRdy ||| pcieSharedDar
    let okV7 := parseSharedHdrPure flagsV7 0 0x0023F800
    let trapped := parseSharedHdrPure (flagsV7 ||| pcieSharedTrap) 0x0023F000 0x0023F800
    let badVer := parseSharedHdrPure (3 ||| pcieSharedHostRdy) 0 0x0023F800
    let badAlign := parseSharedHdrPure flagsV7 0 0x0023F802
    let nullRing := parseSharedHdrPure flagsV7 0 0
    (okV7 &&& okBit) != 0 &&
    ((okV7 >>> 48) &&& 0xFF) == 7 &&
    ((okV7 >>> 40) &&& 0xFF) == 0x0F &&
    (okV7 &&& 0xFFFFFFFF) == 0x0023F800 &&
    (trapped &&& okBit) == 0 &&
    ((trapped >>> 46) &&& 1) == 1 &&
    ((trapped >>> 32) &&& 0xFF) == 1 &&
    (badVer &&& okBit) == 0 &&
    (badAlign &&& okBit) == 0 &&
    (nullRing &&& okBit) == 0 := by
  decide

/-- Proof 3: Broadcom `MSG_TYPE_IOCTLPTR_REQ (0x09)` 32-byte `ioctl_req_msg_t` word packing matches
    AOSP `bcmmsgbuf.h:423` for `WLC_GET_VAR (262)` and `WLC_SCAN (50)` with 64-bit DMA address. -/
theorem broadcom_ioctl_req_32b_layout_exact :
    let w0 := ioctlReqWord0 0x00001234
    let w1 := ioctlReqWord1 wlcGetVar 0x0042 256
    let w2 := ioctlReqWord2 256
    let w3 := ioctlReqWord3 0x90204000 0x00000000
    let scanW1 := ioctlReqWord1 wlcScan 0x0007 128
    (w0 &&& 0xFF) == 0x09 &&
    ((w0 >>> 32) &&& 0xFFFFFFFF) == 0x00001234 &&
    (w1 &&& 0xFFFFFFFF) == 262 &&
    ((w1 >>> 32) &&& 0xFFFF) == 0x0042 &&
    ((w1 >>> 48) &&& 0xFFFF) == 256 &&
    (w2 &&& 0xFFFF) == 256 &&
    (w2 >>> 16) == 0 &&
    (w3 &&& 0xFFFFFFFF) == 0x90204000 &&
    (w3 >>> 32) == 0 &&
    (scanW1 &&& 0xFFFFFFFF) == 50 &&
    ioctlReqMsgLen == 32 := by
  decide

/-- Pure 802.11 `wl_bss_info_t` result packer & validator used in Proof 4. -/
def packEscanResultPure (ssidLen ch rssiU8 rsnFlag ssidOff : UInt64) : UInt64 :=
  okBit |||
  ((ssidLen &&& 0xFF) <<< 48) |||
  ((ch &&& 0xFF) <<< 40) |||
  ((rssiU8 &&& 0xFF) <<< 32) |||
  ((rsnFlag &&& 0xFF) <<< 24) |||
  (ssidOff &&& 0xFFFFFF)

/-- Proof 4: IEEE 802.11 `wl_bss_info_t` offset invariants (`wlioctl.h:376-416`) & EScan packed
    return word round-trip (e.g. SSID len 11, ch 36, RSSI -55 dBm = `0xC9`, WPA3 RSN = 3). -/
theorem escan_bss_offsets_and_packing_exact :
    let r := packEscanResultPure 11 36 0xC9 3 0x13
    wlBssOffSsid == wlBssOffSsidLen + 1 &&
    wlBssOffChanspec == 0x48 &&
    wlBssOffRssi == 0x4E &&
    wlBssOffCtlCh == 0x58 &&
    wlBssOffIeOffset == 0x74 &&
    wlBssOffIeLength == 0x78 &&
    wlBssMinLen == 0x7C &&
    (r &&& okBit) != 0 &&
    ((r >>> 48) &&& 0xFF) == 11 &&
    ((r >>> 40) &&& 0xFF) == 36 &&
    ((r >>> 32) &&& 0xFF) == 0xC9 &&
    ((r >>> 24) &&& 0xFF) == 3 &&
    (r &&& 0xFFFFFF) == 0x13 := by
  decide

/-- Proof 5: Exact AOSP `bcm4390` `bcmpcie.h` struct offsets for `pciedev_shared_t`,
    `ring_info_t`, and `ring_mem_t`, plus `ring_mem_t` word packing for all 5 common rings. -/
theorem pcie_shared_and_ring_info_offsets_verified :
    let rm0 := ringMemWord0Pure 0 64 (commonRingItemLenPure 0 1)
    let rm2 := ringMemWord0Pure 2 64 (commonRingItemLenPure 2 1)
    let rm3Pre := ringMemWord0Pure 3 64 (commonRingItemLenPure 3 0)
    -- pciedev_shared_t (bcmpcie.h:367-435)
    shOffFlags == 0x00 && shOffTrapAddr == 0x04 && shOffAssertExpAddr == 0x08 &&
    shOffConsoleAddr == 0x14 && shOffMsgTraceAddr == 0x18 && shOffFwid == 0x1C &&
    shOffH2dMbDataPtr == 0x28 && shOffD2hMbDataPtr == 0x2C && shOffRingsInfoPtr == 0x30 &&
    shOffScratchBufLen == 0x34 && shOffScratchBufAddr == 0x38 &&
    shOffFlags2 == 0x50 && shOffHostCap == 0x54 &&
    -- ring_info_t (bcmpcie.h:311-345, sizeof=0x4C)
    riOffRingMemPtr == 0x00 && riOffH2dWIdxPtr == 0x04 && riOffH2dRIdxPtr == 0x08 &&
    riOffD2hWIdxPtr == 0x0C && riOffD2hRIdxPtr == 0x10 &&
    riOffH2dWIdxHost == 0x14 && riOffH2dRIdxHost == 0x1C &&
    riOffD2hWIdxHost == 0x24 && riOffD2hRIdxHost == 0x2C &&
    riOffMaxSubrings == 0x34 && riStructSize == 0x4C &&
    -- ring_mem_t (bcmpcie.h:296-303, sizeof=0x10)
    rmOffIdx == 0x00 && rmOffType == 0x02 && rmOffMaxItem == 0x04 &&
    rmOffLenItems == 0x06 && rmOffBaseAddrLo == 0x08 && rmOffBaseAddrHi == 0x0C &&
    rmStructSize == 0x10 &&
    -- Packed ring_mem_t word 0 checks
    (rm0 &&& 0xFFFF) == 0 && ((rm0 >>> 16) &&& 0xFF) == 1 &&
    ((rm0 >>> 32) &&& 0xFFFF) == 64 && ((rm0 >>> 48) &&& 0xFFFF) == 40 &&
    (rm2 &&& 0xFFFF) == 2 && ((rm2 >>> 48) &&& 0xFFFF) == 24 &&
    (rm3Pre &&& 0xFFFF) == 3 && ((rm3Pre >>> 48) &&& 0xFFFF) == 16 := by
  decide

/-- Helper for Proof 6: check region `i` ends before or at region `i+1`, is aligned, and fits in cage. -/
def dmaRegionPairValid (dmaBase i : UInt64) : Bool :=
  let a := msgbufRingBasePure dmaBase i
  let sa := msgbufRegionSizePure i
  let b := msgbufRingBasePure dmaBase (i + 1)
  a >= wifiDmaCageBase && (a + sa) <= b && (a &&& 0x3FF) == 0 && sa > 0

/-- Proof 6: All 14 Host DMA regions (`0..4` common rings, `5..8` H2D/D2H index arrays, `9` scratch,
    `10..11` IOCTL req/resp, `12..13` event & RX pools) are strictly non-overlapping, properly aligned,
    fit 64 items per ring (both rev7 and pre-rev7), and lie strictly within `[0x90200000, 0x90400000)`! -/
theorem dma_cage_ring_layout_non_overlapping_and_contained :
    let b := wifiDmaCageBase
    let lastEnd := msgbufRingBasePure b 13 + msgbufRegionSizePure 13
    dmaRegionPairValid b 0 && dmaRegionPairValid b 1 && dmaRegionPairValid b 2 &&
    dmaRegionPairValid b 3 && dmaRegionPairValid b 4 && dmaRegionPairValid b 5 &&
    dmaRegionPairValid b 6 && dmaRegionPairValid b 7 && dmaRegionPairValid b 8 &&
    dmaRegionPairValid b 9 && dmaRegionPairValid b 10 && dmaRegionPairValid b 11 &&
    dmaRegionPairValid b 12 &&
    -- All 5 common rings are 4 KiB-aligned and easily fit 64 * max_item_len (64 * 40 = 2560 <= 4096)
    (msgbufRingBasePure b 0 &&& 0xFFF) == 0 && (msgbufRingBasePure b 1 &&& 0xFFF) == 0 &&
    (msgbufRingBasePure b 2 &&& 0xFFF) == 0 && (msgbufRingBasePure b 3 &&& 0xFFF) == 0 &&
    (msgbufRingBasePure b 4 &&& 0xFFF) == 0 &&
    (64 * 40 : UInt64) <= msgbufRegionSizePure 0 &&
    -- Entire layout stays strictly inside the 2 MiB S2MPU_HSI2 cage [0x90200000, 0x90400000)
    lastEnd == 0x90232000 && lastEnd <= wifiDmaCageEnd &&
    -- Out-of-range ringId and unaligned dmaBase rejected
    msgbufRingBasePure b 14 == 0 &&
    msgbufRingBasePure (b + 1) 0 == 0 := by
  decide

/-- Proof 7: Broadcom `WLC_GET_VAR` (`"ver"`, `"cur_etheraddr"`), `WLC_SET_VAR` (`"escan"`,
    `"sup_wpa"`), `WLC_UP`, and FullMAC WPA2-PSK IOCTL command IDs, payload lengths, and
    `ioctl_resp_evt_buf_post_msg_t` word packing match AOSP `wlioctl_defs.h` / `wlioctl.h` / `bcmmsgbuf.h`. -/
theorem wlc_getvar_escan_and_wpa2_payload_encoding_exact :
    let rp0 := ioctlRespPostWord0 msgTypeIoctlRespPost 0x55
    let rp1 := ioctlRespPostWord1 8192
    let ev0 := ioctlRespPostWord0 msgTypeEventBufPost 0x77
    -- Command IDs (wlioctl_defs.h)
    wlcUp == 2 && wlcSetInfra == 20 && wlcSetAuth == 22 && wlcSetSsid == 26 &&
    wlcScan == 50 && wlcSetWsec == 134 && wlcSetWpaAuth == 165 &&
    wlcGetVar == 262 && wlcSetVar == 263 && wlcSetWsecPmk == 268 &&
    aesEnabled == 4 && wpa2AuthPsk == 0x80 && wsecPassphraseFlag == 1 &&
    -- varTag -> (cmd, payLen, outLen)
    getvarCmdPure varTagVer == wlcGetVar && getvarPayLenPure varTagVer == 4 && getvarOutLenPure varTagVer == 256 &&
    getvarCmdPure varTagCurEtherAddr == wlcGetVar && getvarPayLenPure varTagCurEtherAddr == 14 && getvarOutLenPure varTagCurEtherAddr == 64 &&
    getvarCmdPure varTagEscan == wlcSetVar && getvarPayLenPure varTagEscan == 78 &&
    getvarCmdPure varTagWlcUp == wlcUp && getvarPayLenPure varTagWlcUp == 4 &&
    getvarCmdPure varTagSupWpa == wlcSetVar && getvarPayLenPure varTagSupWpa == 12 &&
    getvarCmdPure varTagSetInfra == wlcSetInfra && getvarCmdPure varTagSetAuth == wlcSetAuth &&
    getvarCmdPure varTagSetWsec == wlcSetWsec && getvarCmdPure varTagSetWpaAuth == wlcSetWpaAuth &&
    getvarCmdPure 9 == 0 && getvarPayLenPure 9 == 0 &&
    -- All descriptors + payloads fit strictly inside the 512 B tx_buf staging buffer
    ioctlCtrlSubItemLen + wsecPmkPayloadLen <= swf1MaxFrameLen &&
    ioctlCtrlSubItemLen + wlcSsidPayloadLen <= swf1MaxFrameLen &&
    ioctlCtrlSubItemLen + getvarPayLenPure varTagEscan <= swf1MaxFrameLen &&
    -- Response/event buffer post descriptor words
    (rp0 &&& 0xFF) == 0x0B && ((rp0 >>> 32) &&& 0xFFFFFFFF) == 0x55 &&
    (rp1 &&& 0xFFFF) == 8192 &&
    (ev0 &&& 0xFF) == 0x0D && ((ev0 >>> 32) &&& 0xFFFFFFFF) == 0x77 := by
  decide

end SiloWifiMsgBuf
