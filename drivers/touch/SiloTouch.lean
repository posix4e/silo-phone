/-! # SiloTouch — Pure Lean 4 Exynos SPI20 + Synaptics S3908 (`S3908TG`) Touch Driver

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`)
Bus:    `/proc/device-tree/spi@111D0000/touchscreen@0` (`spi_20`, `BLK_HSI0 USI2_HSI0`)
IC:     Synaptics ClearPad S3908 (`S3908TG`), `compatible = "synaptics,tcm-spi"`
Driver: `kernel/google-modules/touch/synaptics_touch/syna_gtd` (`syna_touch.ko`)
SPI:    `kernel/google-modules/soc/gs/drivers/spi/spi-s3c64xx.c` (`samsung,exynos-spi`)

Freestanding ARM64 EL2 constraints:
  - Manifest-checked MMIO only via `hwRead32` / `hwWrite32` (zero raw pointers in Lean).
  - Zero `Nat` loops or `Nat` arithmetic — strictly `UInt32` / `UInt64` so the generated C
    contains zero `lean_nat_*` symbols and compiles cleanly against `include/lean/lean.h`.
  - Zero heap allocation on the hot path (`pollTouch`).
-/

namespace SiloTouch

/-! ## 1. Narrow Hardware Boundary (shared with `pixel_main.c`) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

@[extern "el2_delay_ms"]
opaque delayMs (ms : UInt64) : BaseIO Unit

/-! ## 2. Verified Tensor G4 (`zumapro`) Hardware Constants -/

/-- `spi_20: spi@111D0000` (`BLK_HSI0 USI2_HSI0`, 4 KiB window, 64-byte FIFO). -/
def spi20Base : UInt64 := 0x111D0000

/-- Exynos S3C64xx / USI-SPI register offsets (`drivers/spi/spi-s3c64xx.c`). -/
def regChCfg      : UInt64 := 0x00  -- CH_CFG: HS_EN(6) SW_RST(5) SLAVE(4) CPOL_L(3) CPHA_B(2) RXCH_ON(1) TXCH_ON(0)
def regClkCfg     : UInt64 := 0x04  -- CLK_CFG (unused when clk_from_cmu = true on Exynos/Tensor)
def regModeCfg    : UInt64 := 0x08  -- MODE_CFG: CH_TSZ(30:29) TRAILCNT(28:19) BUS_TSZ(18:17) LOOPBACK(3) RXDMA(2) TXDMA(1) 4BURST(0)
def regSlaveSel   : UInt64 := 0x0C  -- SLAVE_SEL / CS_REG: NSC_CNT(9:4) AUTO(1) SIG_INACT(0)
def regIntEn      : UInt64 := 0x10  -- INT_EN (0 in polled mode)
def regStatus     : UInt64 := 0x14  -- STATUS: TX_DONE(25) RX_FIFO_LVL(21:15) TX_FIFO_LVL(12:6) ERR(5:2) RDY(1:0)
def regTxData     : UInt64 := 0x18  -- TX_DATA
def regRxData     : UInt64 := 0x1C  -- RX_DATA
def regPacketCnt  : UInt64 := 0x20  -- PACKET_CNT: PACKET_CNT_EN(16) | COUNT(15:0)
def regPendingClr : UInt64 := 0x24  -- PENDING_CLR: TX_UND(4) TX_OVR(3) RX_UND(2) RX_OVR(1) TRAIL(0)
def regSwapCfg    : UInt64 := 0x28  -- SWAP_CFG (0 for 8-bit byte transfers)
def regFbClk      : UInt64 := 0x2C  -- FB_CLK (0 per samsung,spi-feedback-delay = <0>)
def regUsiCon     : UInt64 := 0xC4  -- USI_CON: bit 0 = active-high USI_RESET (write 0 to release)
def regUsiOption  : UInt64 := 0xC8  -- USI_OPTION: HWACG_CLKSTOP_ON(2) HWACG_CLKREQ_ON(1)

/-- Optional auxiliary platform registers (outside `0x111D0000`, require explicit manifest opt-in). -/
def sysregHsi0Usi2 : UInt64 := 0x1102101C -- SYSREG_HSI0 (0x11020000) + 0x101C (USI2_HSI0 SW_CONF)
def gpioGpp1Con    : UInt64 := 0x10840020 -- GPIO_PERIC0 (0x10840000) + 0x20: TS1_RESET_L = GPP1[1]
def gpioGpp1Dat    : UInt64 := 0x10840024 -- GPP1_DAT bit 1 (active-low reset)
def gpioGpn0Con    : UInt64 := 0x15060000 -- GPIO_CUSTOM_ALIVE (0x15060000) + 0x00: TS1_INT_L = GPN0[0]
def gpioGpn0Dat    : UInt64 := 0x15060004 -- GPN0_DAT bit 0 (active-low ATTN/IRQ)

/-- Komodo panel geometry (`dts/zuma-komodo-touch.dtsi`). -/
def displayWidth  : UInt64 := 1344
def displayHeight : UInt64 := 2992

/-- Synaptics TouchComm constants (`syna_gtd/tcm/synaptics_touchcom_core_dev.h`, `core_v1.c`). -/
def tcmV1Marker         : UInt64 := 0xA5
def tcmV1Padding        : UInt64 := 0x5A
def tcmStatusIdle       : UInt64 := 0x00
def tcmStatusOk         : UInt64 := 0x01
def tcmStatusContRead   : UInt64 := 0x03
def tcmStatusNoReport   : UInt64 := 0x04
def tcmStatusAck        : UInt64 := 0x07
def tcmReportIdentify   : UInt64 := 0x10
def tcmReportTouch      : UInt64 := 0x11
def tcmCmdContinueWrite : UInt64 := 0x01
def tcmCmdIdentify      : UInt64 := 0x02
def tcmCmdEnableReport  : UInt64 := 0x05
def tcmCmdTcm2Ack       : UInt64 := 0x07
def tcmCmdTcm2GetReport : UInt64 := 0x0A
def tcmCmdRunAppFw      : UInt64 := 0x14
def tcmCmdGetAppInfo    : UInt64 := 0x20
def tcmCmdSetTouchCfg   : UInt64 := 0x26
def tcmCmdExitDeepSleep : UInt64 := 0x2D

/-! ## 3. Pure Lean 4 Polled Exynos SPI Master (`spi@111D0000`) -/

private partial def spinDelay (iters : UInt32) : BaseIO Unit := do
  if iters == 0 then return ()
  -- Read SPI_STATUS as a side-effect-free MMIO pacing barrier so clang cannot elide the loop.
  let _ ← hwRead32 (spi20Base + regStatus)
  spinDelay (iters - 1)

private partial def waitTxFifoEmpty (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let st ← hwRead32 (spi20Base + regStatus)
  let txLvl : UInt64 := (st.toUInt64 >>> 6) &&& 0x7F
  if txLvl == 0 then return 1
  else waitTxFifoEmpty (fuel - 1)

private partial def drainRxFifo (fuel : UInt32) : BaseIO Unit := do
  if fuel == 0 then return ()
  let st ← hwRead32 (spi20Base + regStatus)
  let rxLvl : UInt64 := (st.toUInt64 >>> 15) &&& 0x7F
  if rxLvl == 0 then return ()
  else
    let _ ← hwRead32 (spi20Base + regRxData)
    drainRxFifo (fuel - 1)

private partial def waitRxFifoAtLeast (needed : UInt64) (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let st ← hwRead32 (spi20Base + regStatus)
  let rxLvl : UInt64 := (st.toUInt64 >>> 15) &&& 0x7F
  if rxLvl >= needed then return 1
  else waitRxFifoAtLeast needed (fuel - 1)

/-- Exact `flush_fifo()` sequence from `drivers/spi/spi-s3c64xx.c:258-304`. -/
def spiFlushFifo : BaseIO Unit := do
  let ch0 ← hwRead32 (spi20Base + regChCfg)
  hwWrite32 (spi20Base + regChCfg) (ch0 &&& 0xFFFFFFFC)       -- clear RXCH_ON | TXCH_ON
  hwWrite32 (spi20Base + regPacketCnt) 0
  let ch1 ← hwRead32 (spi20Base + regChCfg)
  hwWrite32 (spi20Base + regChCfg) ((ch1 ||| 0x00000020) &&& 0xFFFFFFBF) -- set SW_RST(5), clear HS_EN(6)
  let _ ← waitTxFifoEmpty 10000
  drainRxFifo 128
  let ch2 ← hwRead32 (spi20Base + regChCfg)
  hwWrite32 (spi20Base + regChCfg) (ch2 &&& 0xFFFFFFDF)       -- clear SW_RST(5)
  let m0 ← hwRead32 (spi20Base + regModeCfg)
  hwWrite32 (spi20Base + regModeCfg) (m0 &&& 0xFFFFFFF9)      -- clear RXDMA_ON(2) | TXDMA_ON(1)

/-- Initializes `spi@111D0000` in polled 8-bit SPI Mode 0 with manual CS (matches `zuma-caimito-common-touch.dtsi`).
    Returns the `STATUS` register value after initialization. -/
@[export silo_spi_init]
def spiInit : BaseIO UInt64 := do
  -- 1. Release active-high USI_RESET (`exynos_usi_init`: USI_CON = 0).
  hwWrite32 (spi20Base + regUsiCon) 0
  -- 2. Deassert manual CS (SIG_INACT = 1 -> CS high), disable IRQs.
  hwWrite32 (spi20Base + regSlaveSel) 0x00000001
  hwWrite32 (spi20Base + regIntEn) 0
  hwWrite32 (spi20Base + regPacketCnt) 0
  -- 3. Clear all pending error flags (write 1s then write 0 per spi-s3c64xx.c:1469-1470).
  hwWrite32 (spi20Base + regPendingClr) 0x0000001F
  hwWrite32 (spi20Base + regPendingClr) 0
  -- 4. Configure SPI Mode 0 (master, CPOL=0, CPHA=0), 8-bit byte transfers, no swap, fb_delay=0.
  hwWrite32 (spi20Base + regChCfg) 0x00000000
  hwWrite32 (spi20Base + regSwapCfg) 0x00000000
  hwWrite32 (spi20Base + regFbClk) 0x00000000
  -- MODE_CFG: CH_TSZ=byte(0), BUS_TSZ=byte(0), TRAILCNT=0x3FF << 19 (0x1FF80000), polled (no DMA/4BURST).
  hwWrite32 (spi20Base + regModeCfg) 0x1FF80000
  spiFlushFifo
  let st ← hwRead32 (spi20Base + regStatus)
  return st.toUInt64

/-- Asserts manual chip-select low (`SLAVE_SEL = 0`) with `cs-clock-delay` guard. -/
def spiCsAssert : BaseIO Unit := do
  hwWrite32 (spi20Base + regSlaveSel) 0x00000000
  spinDelay 64

/-- Deasserts manual chip-select high (`SLAVE_SEL = 1`). -/
def spiCsDeassert : BaseIO Unit := do
  hwWrite32 (spi20Base + regSlaveSel) 0x00000001
  spinDelay 32

/-- Full-duplex single-byte polled transfer on `spi@111D0000` (caller controls CS).
    Uses `PACKET_CNT_EN | 1` so the controller clocks exactly 8 SCLK cycles and shifts in 1 RX byte.
    Returns `(1 <<< 8) | rxByte` on success, or `0` on timeout. -/
@[export silo_spi_xfer_byte]
def spiXferByte (tx : UInt64) : BaseIO UInt64 := do
  -- Ensure channels off and program exact 1-byte packet count (enable_datapath, spi-s3c64xx.c:568-580).
  hwWrite32 (spi20Base + regChCfg) 0x00000000
  hwWrite32 (spi20Base + regPacketCnt) 0x00000000
  hwWrite32 (spi20Base + regPacketCnt) 0x00000001
  hwWrite32 (spi20Base + regPacketCnt) 0x00010001
  -- Preload TX FIFO before turning TXCH_ON | RXCH_ON on to avoid TX underrun.
  hwWrite32 (spi20Base + regTxData) (tx &&& 0xFF).toUInt32
  hwWrite32 (spi20Base + regChCfg) 0x00000003
  let ok ← waitRxFifoAtLeast 1 4000
  if ok == 1 then
    let rx ← hwRead32 (spi20Base + regRxData)
    hwWrite32 (spi20Base + regChCfg) 0x00000000
    hwWrite32 (spi20Base + regPacketCnt) 0x00000000
    return ((1 : UInt64) <<< 8) ||| (rx.toUInt64 &&& 0xFF)
  else
    hwWrite32 (spi20Base + regChCfg) 0x00000000
    hwWrite32 (spi20Base + regPacketCnt) 0x00000000
    spiFlushFifo
    return 0

private partial def spiReadPackedLoop (rem : UInt32) (shift : UInt64) (acc : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return acc
  let r ← spiXferByte 0xFF
  if (r >>> 8) == 0 then return 0
  let b := r &&& 0xFF
  spiReadPackedLoop (rem - 1) (shift + 8) (acc ||| (b <<< shift))

private partial def spiDrainBytes (rem : UInt32) : BaseIO Unit := do
  if rem == 0 then return ()
  let _ ← spiXferByte 0xFF
  spiDrainBytes (rem - 1)

/-- Generic CS-framed SPI register read on `spi@111D0000`:
    - If `cmd <= 0xFF`, clocks out the 1-byte command `cmd` first, then reads `nBytes` (clamped to 1..8)
      into a little-endian `UInt64` (byte 0 in bits `[7:0]`, byte 1 in bits `[15:8]`, ...).
    - If `cmd > 0xFF` (e.g. `0xFFFFFFFF`), performs a pure read-only CS frame (used by Synaptics TouchComm). -/
@[export silo_spi_read_regs]
def spiReadRegs (cmd : UInt64) (nBytes : UInt64) : BaseIO UInt64 := do
  let count : UInt64 :=
    if nBytes == 0 then 0
    else if nBytes <= 8 then nBytes
    else 8
  if count == 0 then return 0
  spiCsAssert
  if cmd <= 0xFF then
    let ok ← spiXferByte cmd
    if (ok >>> 8) == 0 then
      spiCsDeassert
      return 0
  let packed ← spiReadPackedLoop count.toUInt32 0 0
  spiCsDeassert
  return packed

/-! ## 4. Pure Lean 4 Synaptics TouchComm Protocol (`S3908TG`) & Coordinate Decoder -/

/-- Exact bit-by-bit port of `syna_tcm_crc6()` from `synaptics_touchcom_core_dev.h:1374-1404`
    (initial `r = 0x3F << 2 = 0xFC`, polynomial `0x03 << 2 = 0x0C`). Zero lookup tables / heap. -/
private partial def crc6BitLoop (word : UInt64) (bitPos : UInt64) (rem : UInt32) (r : UInt64) : UInt64 :=
  if rem == 0 then
    (r >>> 2) &&& 0x3F
  else
    let bit := (word >>> bitPos) &&& 1
    let r1 := if bit == 1 then r ^^^ 0x80 else r
    let r2 := (r1 <<< 1) &&& 0xFFFF
    let r3 := if (r2 &&& 0x100) != 0 then r2 ^^^ 0x0C else r2
    crc6BitLoop word (bitPos - 1) (rem - 1) r3

/-- Computes Synaptics TCM v2 6-bit header CRC over `bits` (26 to generate, 32 to verify == 0).
    `b0..b3` are header bytes in wire order (`code`, `len_lo`, `len_hi`, `byte3`). -/
def tcmCrc6 (b0 b1 b2 b3 : UInt64) (bits : UInt32) : UInt64 :=
  let word : UInt64 :=
    ((b0 &&& 0xFF) <<< 24) |||
    ((b1 &&& 0xFF) <<< 16) |||
    ((b2 &&& 0xFF) <<< 8)  |||
    (b3 &&& 0xFF)
  crc6BitLoop word 31 bits 0xFC

/-- One-byte step of CRC-16-CCITT (`poly = 0x1021`, MSB-first, matches `syna_tcm_crc16`). -/
private partial def crc16Bits (rem : UInt32) (r : UInt64) : UInt64 :=
  if rem == 0 then r &&& 0xFFFF
  else
    let r1 := if (r &&& 0x8000) != 0 then ((r <<< 1) ^^^ 0x1021) &&& 0xFFFF else (r <<< 1) &&& 0xFFFF
    crc16Bits (rem - 1) r1

def tcmCrc16Byte (r b : UInt64) : UInt64 :=
  crc16Bits 8 ((r ^^^ ((b &&& 0xFF) <<< 8)) &&& 0xFFFF)

/-- Sends a byte over SPI while updating running CRC-16-CCITT. -/
private def spiTxCrc16 (crc b : UInt64) : BaseIO UInt64 := do
  let _ ← spiXferByte b
  return tcmCrc16Byte crc b

/-- Packs `(state, x, y)` into the canonical EL2 touch word: `(state <<< 32) | (y <<< 16) | x`.
    `state`: `0` = idle/no packet, `1` = finger down/move, `2` = explicit finger lift. -/
def packTouch (state x y : UInt64) : UInt64 :=
  ((state &&& 3) <<< 32) ||| ((y &&& 0xFFFF) <<< 16) ||| (x &&& 0xFFFF)

/-- Pure decoder for our configured TouchComm `REPORT_TOUCH (0x11)` payload:
    - Byte 0: `num_active` (`TOUCH_REPORT_NUM_OF_ACTIVE_OBJECTS`, 8b)
    - Byte 1: `obj_idx` (`TOUCH_REPORT_OBJECT_N_INDEX`, 8b)
    - Byte 2: `classification` (`TOUCH_REPORT_OBJECT_N_CLASSIFICATION`, 8b; 0=LIFT, 1=FINGER, ...)
    - Bytes 3..4: `x` (`TOUCH_REPORT_OBJECT_N_X_POSITION`, 16b LE, raw `0..max_x`)
    - Bytes 5..6: `y` (`TOUCH_REPORT_OBJECT_N_Y_POSITION`, 16b LE, raw `0..max_y`)
    Returns `packTouch 1 xRaw yRaw` when finger is active, or `packTouch 2 0 0` on explicit lift. -/
def decodeTouchPayload (payloadLo : UInt64) : UInt64 :=
  let numActive := payloadLo &&& 0xFF
  let cls       := (payloadLo >>> 16) &&& 0xFF
  let xRaw      := (payloadLo >>> 24) &&& 0xFFFF
  let yRaw      := (payloadLo >>> 40) &&& 0xFFFF
  if numActive == 0 || cls == 0 then
    packTouch 2 0 0
  else
    packTouch 1 xRaw yRaw

theorem packTouch_zero : packTouch 0 0 0 = 0 := by
  decide

theorem decodeTouchPayload_finger :
    decodeTouchPayload
      ((1 : UInt64) ||| ((0 : UInt64) <<< 8) ||| ((1 : UInt64) <<< 16) |||
       ((672 : UInt64) <<< 24) ||| ((1496 : UInt64) <<< 40)) =
      packTouch 1 672 1496 := by
  decide

theorem decodeTouchPayload_lift :
    decodeTouchPayload
      ((1 : UInt64) ||| ((0 : UInt64) <<< 8) ||| ((0 : UInt64) <<< 16) |||
       ((672 : UInt64) <<< 24) ||| ((1496 : UInt64) <<< 40)) = packTouch 2 0 0 := by
  decide

/-- Polls for a TCM v1 command response (`code < 0x10 && code != 0x00`), draining any intermediate reports. -/
private partial def tcmV1WaitResp (tries : UInt32) : BaseIO UInt64 := do
  if tries == 0 then return 0
  delayMs 2
  let hdr ← spiReadRegs 0xFFFFFFFF 4
  let m    := hdr &&& 0xFF
  let code := (hdr >>> 8) &&& 0xFF
  let b2   := (hdr >>> 16) &&& 0xFF
  let b3   := (hdr >>> 24) &&& 0xFF
  let len  := b2 ||| (b3 <<< 8)
  if m != tcmV1Marker || code == tcmStatusIdle then
    tcmV1WaitResp (tries - 1)
  else if code >= tcmReportIdentify then
    if len > 0 && len <= 256 then
      spinDelay 500
      spiCsAssert
      spiDrainBytes (len + 3).toUInt32
      spiCsDeassert
    tcmV1WaitResp (tries - 1)
  else
    if len > 0 && len <= 256 then
      spinDelay 500
      spiCsAssert
      spiDrainBytes (len + 3).toUInt32
      spiCsDeassert
    return hdr

private partial def spiSendZeros (rem : UInt32) : BaseIO Unit := do
  if rem == 0 then return ()
  let _ ← spiXferByte 0x00
  spiSendZeros (rem - 1)

/-- Sends `rem` zero bytes in safe 15-byte `CMD_CONTINUE_WRITE (0x01)` chunks (16 B total/frame). -/
private partial def tcmV1ContinueWriteZeros (rem : UInt64) : BaseIO Unit := do
  if rem == 0 then return ()
  let chunk : UInt64 := if rem >= 15 then 15 else rem
  spinDelay 500
  spiCsAssert
  let _ ← spiXferByte tcmCmdContinueWrite -- 0x01
  spiSendZeros chunk.toUInt32
  spiCsDeassert
  tcmV1ContinueWriteZeros (rem - chunk)

/-- Polls for the `CMD_GET_APPLICATION_INFO (0x20)` response header (up to `tries * 2 ms`),
    returning the 4-byte header without draining its payload when `code == STATUS_OK`. -/
private partial def tcmV1WaitAppInfoHdr (tries : UInt32) : BaseIO UInt64 := do
  if tries == 0 then return 0
  delayMs 2
  let hdr ← spiReadRegs 0xFFFFFFFF 4
  let m    : UInt64 := hdr &&& 0xFF
  let code : UInt64 := (hdr >>> 8) &&& 0xFF
  let b2   : UInt64 := (hdr >>> 16) &&& 0xFF
  let b3   : UInt64 := (hdr >>> 24) &&& 0xFF
  let len  : UInt64 := b2 ||| (b3 <<< 8)
  if m != tcmV1Marker || code == tcmStatusIdle then
    tcmV1WaitAppInfoHdr (tries - 1)
  else if code == tcmStatusOk then
    return hdr
  else
    if len > 0 && len <= 256 then
      spinDelay 500
      spiCsAssert
      spiDrainBytes (len + 3).toUInt32
      spiCsDeassert
    tcmV1WaitAppInfoHdr (tries - 1)

/-- Queries `CMD_GET_APPLICATION_INFO (0x20)` in TCM v1 and returns packed:
    `(maxCfgSize <<< 32) | (maxY <<< 16) | maxX`
    (offsets `12..13`, `32..33`, `34..35` in `struct tcm_application_info`). -/
private def tcmV1GetAppInfo : BaseIO UInt64 := do
  spiCsAssert
  let _ ← spiXferByte tcmCmdGetAppInfo -- 0x20
  let _ ← spiXferByte 0x00
  let _ ← spiXferByte 0x00
  spiCsDeassert
  let hdr ← tcmV1WaitAppInfoHdr 25
  let m    : UInt64 := hdr &&& 0xFF
  let code : UInt64 := (hdr >>> 8) &&& 0xFF
  let b2   : UInt64 := (hdr >>> 16) &&& 0xFF
  let b3   : UInt64 := (hdr >>> 24) &&& 0xFF
  let len  : UInt64 := b2 ||| (b3 <<< 8)
  if m == tcmV1Marker && code == tcmStatusOk && len >= 36 && len <= 256 then
    spinDelay 500
    spiCsAssert
    let _  ← spiXferByte 0xFF -- 0xA5
    let _  ← spiXferByte 0xFF -- 0x03
    let _  ← spiReadPackedLoop 8 0 0     -- bytes 0..7
    let w1 ← spiReadPackedLoop 8 0 0     -- bytes 8..15  (`max_touch_report_config_size` = 12..13)
    let _  ← spiReadPackedLoop 8 0 0     -- bytes 16..23 (`customer_config_id[0..7]`)
    let _  ← spiReadPackedLoop 8 0 0     -- bytes 24..31 (`customer_config_id[8..15]`)
    let w4 ← spiReadPackedLoop 4 0 0     -- bytes 32..35 (`max_x` = 32..33, `max_y` = 34..35)
    let extra : UInt64 := len - 36 + 1
    spiDrainBytes extra.toUInt32
    spiCsDeassert
    let sz   : UInt64 := (w1 >>> 32) &&& 0xFFFF
    let cfgS : UInt64 := if sz >= 14 && sz <= 512 then sz else 128
    let maxX : UInt64 := w4 &&& 0xFFFF
    let maxY : UInt64 := (w4 >>> 16) &&& 0xFFFF
    return (cfgS <<< 32) ||| (maxY <<< 16) ||| maxX
  else
    if m == tcmV1Marker && len > 0 && len <= 256 then
      spinDelay 500
      spiCsAssert
      spiDrainBytes (len + 3).toUInt32
      spiCsDeassert
    return ((128 : UInt64) <<< 32) ||| ((2991 : UInt64) <<< 16) ||| 1343

/-- Sends a TCM v1 `CMD_SET_TOUCH_REPORT_CONFIG (0x26)` zero-padded to exact `totalLen`,
    chunked with `CMD_CONTINUE_WRITE (0x01)` so it fits within any S3908 `max_write_size >= 16`. -/
private def tcmV1SendTouchReportConfig (totalLen : UInt64) : BaseIO UInt64 := do
  delayMs 5
  -- First CS frame: 3-byte header + first 13 config bytes (16 bytes total)
  spiCsAssert
  let _ ← spiXferByte tcmCmdSetTouchCfg  -- 0x26
  let _ ← spiXferByte (totalLen &&& 0xFF)
  let _ ← spiXferByte ((totalLen >>> 8) &&& 0xFF)
  let _ ← spiXferByte 0x18               -- 0: TOUCH_REPORT_NUM_OF_ACTIVE_OBJECTS
  let _ ← spiXferByte 0x08               -- 1: 8 bits
  let _ ← spiXferByte 0x01               -- 2: TOUCH_REPORT_FOREACH_ACTIVE_OBJECT
  let _ ← spiXferByte 0x06               -- 3: TOUCH_REPORT_OBJECT_N_INDEX
  let _ ← spiXferByte 0x08               -- 4: 8 bits
  let _ ← spiXferByte 0x07               -- 5: TOUCH_REPORT_OBJECT_N_CLASSIFICATION
  let _ ← spiXferByte 0x08               -- 6: 8 bits
  let _ ← spiXferByte 0x08               -- 7: TOUCH_REPORT_OBJECT_N_X_POSITION
  let _ ← spiXferByte 0x10               -- 8: 16 bits
  let _ ← spiXferByte 0x09               -- 9: TOUCH_REPORT_OBJECT_N_Y_POSITION
  let _ ← spiXferByte 0x10               -- 10: 16 bits
  let _ ← spiXferByte 0x03               -- 11: TOUCH_REPORT_FOREACH_END
  let _ ← spiXferByte 0x00               -- 12: TOUCH_REPORT_END
  spiCsDeassert
  -- Remaining `totalLen - 13` zero bytes via `CMD_CONTINUE_WRITE (0x01)` in 16-byte chunks
  let padLen : UInt64 := if totalLen > 13 then totalLen - 13 else 0
  tcmV1ContinueWriteZeros padLen
  tcmV1WaitResp 25

/-- Sends a TCM v1 `CMD_EXIT_DEEP_SLEEP (0x2D)` and `CMD_ENABLE_REPORT (0x05)` for `REPORT_TOUCH (0x11)`. -/
private def tcmV1EnableTouchReport : BaseIO UInt64 := do
  delayMs 5
  spiCsAssert
  let _ ← spiXferByte tcmCmdExitDeepSleep -- 0x2D
  let _ ← spiXferByte 0x00
  let _ ← spiXferByte 0x00
  spiCsDeassert
  let _ ← tcmV1WaitResp 15
  delayMs 5
  spiCsAssert
  let _ ← spiXferByte tcmCmdEnableReport -- 0x05
  let _ ← spiXferByte 0x01               -- payload_len = 1 (lo)
  let _ ← spiXferByte 0x00               -- payload_len = 1 (hi)
  let _ ← spiXferByte tcmReportTouch     -- 0x11
  spiCsDeassert
  tcmV1WaitResp 25

/-- Polls for a valid TCM v2 4-byte response header (`crc6 == 0`). -/
private partial def tcmV2WaitResp (tries : UInt32) : BaseIO UInt64 := do
  if tries == 0 then return 0
  spinDelay 2000
  let hdr ← spiReadRegs 0xFFFFFFFF 4
  let b0 := hdr &&& 0xFF
  let b1 := (hdr >>> 8) &&& 0xFF
  let b2 := (hdr >>> 16) &&& 0xFF
  let b3 := (hdr >>> 24) &&& 0xFF
  if tcmCrc6 b0 b1 b2 b3 32 == 0 && b0 != tcmStatusIdle && (b0 != 0 || b1 != 0 || b2 != 0 || b3 != 0) then
    return hdr
  tcmV2WaitResp (tries - 1)

/-- Sends TCM v2 `CMD_SET_TOUCH_REPORT_CONFIG (0x26)` with CRC-6 header + big-endian CRC-16-CCITT trailer. -/
private def tcmV2SendTouchReportConfig (seqBit : UInt64) : BaseIO UInt64 := do
  let b3Base : UInt64 := (seqBit &&& (1 : UInt64)) <<< 6
  let b3 := b3Base ||| tcmCrc6 tcmCmdSetTouchCfg 0x0E 0x00 b3Base 26
  spiCsAssert
  let mut crc : UInt64 := 0xFFFF
  crc ← spiTxCrc16 crc tcmCmdSetTouchCfg
  crc ← spiTxCrc16 crc 0x0E
  crc ← spiTxCrc16 crc 0x00
  crc ← spiTxCrc16 crc b3
  crc ← spiTxCrc16 crc 0x18
  crc ← spiTxCrc16 crc 0x08
  crc ← spiTxCrc16 crc 0x01
  crc ← spiTxCrc16 crc 0x06
  crc ← spiTxCrc16 crc 0x08
  crc ← spiTxCrc16 crc 0x07
  crc ← spiTxCrc16 crc 0x08
  crc ← spiTxCrc16 crc 0x08
  crc ← spiTxCrc16 crc 0x10
  crc ← spiTxCrc16 crc 0x09
  crc ← spiTxCrc16 crc 0x10
  crc ← spiTxCrc16 crc 0x03
  crc ← spiTxCrc16 crc 0x00
  let _ ← spiXferByte ((crc >>> 8) &&& 0xFF)
  let _ ← spiXferByte (crc &&& 0xFF)
  spiCsDeassert
  tcmV2WaitResp 3

/-- Sends TCM v2 `CMD_ENABLE_REPORT (0x05)` for `REPORT_TOUCH (0x11)` with CRC-6 + CRC-16-CCITT. -/
private def tcmV2EnableTouchReport (seqBit : UInt64) : BaseIO UInt64 := do
  let b3Base : UInt64 := (seqBit &&& (1 : UInt64)) <<< 6
  let b3 := b3Base ||| tcmCrc6 tcmCmdEnableReport 0x01 0x00 b3Base 26
  spiCsAssert
  let mut crc : UInt64 := 0xFFFF
  crc ← spiTxCrc16 crc tcmCmdEnableReport
  crc ← spiTxCrc16 crc 0x01
  crc ← spiTxCrc16 crc 0x00
  crc ← spiTxCrc16 crc b3
  crc ← spiTxCrc16 crc tcmReportTouch
  let _ ← spiXferByte ((crc >>> 8) &&& 0xFF)
  let _ ← spiXferByte (crc &&& 0xFF)
  spiCsDeassert
  tcmV2WaitResp 3

/-- Configures compact touch report format + enables `REPORT_TOUCH (0x11)` for TCM v1 or v2.
    Returns `(cfgCode <<< 48) | (enCode <<< 32) | (maxY <<< 16) | maxX`. -/
@[export silo_touch_cfg_enable]
def touchCfgEnable (proto : UInt64) : BaseIO UInt64 := do
  if proto == 1 then
    let appInfo ← tcmV1GetAppInfo
    let cfgSz : UInt64 := (appInfo >>> 32) &&& 0xFFFF
    let maxXY : UInt64 := appInfo &&& 0xFFFFFFFF
    let cfgHdr ← tcmV1SendTouchReportConfig cfgSz
    let enHdr  ← tcmV1EnableTouchReport
    let cfgCode := (cfgHdr >>> 8) &&& 0xFF
    let enCode  := (enHdr >>> 8) &&& 0xFF
    return (cfgCode <<< 48) ||| (enCode <<< 32) ||| maxXY
  else if proto == 2 then
    let cfgHdr ← tcmV2SendTouchReportConfig 1
    let enHdr  ← tcmV2EnableTouchReport 0
    let cfgCode := cfgHdr &&& 0xFF
    let enCode  := enHdr &&& 0xFF
    return (cfgCode <<< 48) ||| (enCode <<< 32) ||| ((2991 : UInt64) <<< 16) ||| 1343
  else
    return 0

/-- Raw 8-byte SPI read-only peek for live TouchComm debugging on console. -/
@[export silo_touch_peek_raw]
def touchPeekRaw : BaseIO UInt64 :=
  spiReadRegs 0xFFFFFFFF 8

/-- Initializes SPI20 and probes the Synaptics S3908 (`S3908TG`) using the exact
    `syna_tcm_detect_device()` startup sequence (`write 0x02`, `read 4`).
    Returns `(proto <<< 48) | (code <<< 32) | rawHeader32`, where `proto = 1` (TCM v1), `2` (TCM v2), `0` (none). -/
@[export silo_touch_init]
def touchInit : BaseIO UInt64 := do
  let _ ← spiInit
  -- `syna_tcm_detect_device()` writes 1-byte magic 0x02 (CMD_IDENTIFY), then reads 4-byte startup header.
  spiCsAssert
  let _ ← spiXferByte tcmCmdIdentify
  spiCsDeassert
  spinDelay 4000
  let hdr ← spiReadRegs 0xFFFFFFFF 4
  let b0 := hdr &&& 0xFF
  let b1 := (hdr >>> 8) &&& 0xFF
  let b2 := (hdr >>> 16) &&& 0xFF
  let b3 := (hdr >>> 24) &&& 0xFF
  if b0 == tcmV1Marker then
    -- Drain any startup REPORT_IDENTIFY payload if present before configuring reports.
    let len := b2 ||| (b3 <<< 8)
    if len > 0 && len <= 256 then
      spinDelay 500
      spiCsAssert
      spiDrainBytes (len + 3).toUInt32
      spiCsDeassert
    return ((1 : UInt64) <<< 48) ||| (b1 <<< 32) ||| (hdr &&& 0xFFFFFFFF)
  else if tcmCrc6 b0 b1 b2 b3 32 == 0 && (b0 != 0 || b1 != 0 || b2 != 0 || b3 != 0) then
    return ((2 : UInt64) <<< 48) ||| (b0 <<< 32) ||| (hdr &&& 0xFFFFFFFF)
  else
    return hdr &&& 0xFFFFFFFF

/-- Polls one Synaptics S3908 (`S3908TG`) TouchComm v1 frame over `spi@111D0000`.
    Returns `(pressed <<< 32) | (y <<< 16) | x` (`pressed = 1` when active touch, `0` otherwise). -/
@[export silo_touch_poll]
def pollTouch : BaseIO UInt64 := do
  -- 1. Read 4-byte TCM v1 message header: [0xA5, code, len_lo, len_hi].
  let hdr ← spiReadRegs 0xFFFFFFFF 4
  let marker := hdr &&& 0xFF
  let code   := (hdr >>> 8) &&& 0xFF
  let b2     := (hdr >>> 16) &&& 0xFF
  let b3     := (hdr >>> 24) &&& 0xFF
  let len    := b2 ||| (b3 <<< 8)
  if marker != tcmV1Marker then
    return 0
  if len == 0 || len == 0xFFFF then
    return 0
  -- 2. Bus turnaround delay (TAT_DELAY_US ~50-100 us) before continued read.
  spinDelay 500
  -- 3. Continued read: [0xA5, 0x03 (STATUS_CONTINUED_READ), payload[0..len-1], 0x5A (EOM)].
  spiCsAssert
  let m2r ← spiXferByte 0xFF
  let c2r ← spiXferByte 0xFF
  let m2 := m2r &&& 0xFF
  let c2 := c2r &&& 0xFF
  if m2 != tcmV1Marker || c2 != tcmStatusContRead then
    spiCsDeassert
    return 0
  if code == tcmReportTouch && len >= 7 then
    -- Read first 7 payload bytes packed LE: numActive(0), idx(1), cls(2), x(3..4), y(5..6).
    let payloadLo ← spiReadPackedLoop 7 0 0
    -- Drain remaining payload bytes + EOM (0x5A) so the touch IC packet state resets cleanly.
    let extra : UInt64 := len - 7 + 1
    let drainCap : UInt64 := if extra <= 256 then extra else 256
    spiDrainBytes drainCap.toUInt32
    spiCsDeassert
    return decodeTouchPayload payloadLo
  else
    -- Non-touch report (e.g. REPORT_IDENTIFY) or lift frame (code == 0x11 && len < 7): drain payload + EOM.
    let drainCap : UInt64 := if len + 1 <= 256 then len + 1 else 256
    spiDrainBytes drainCap.toUInt32
    spiCsDeassert
    if code == tcmReportTouch then return packTouch 2 0 0 else return 0

/-- Polls one TouchComm v2 report frame using `CMD_TCM2_GET_REPORT (0x0A)` + `CMD_TCM2_ACK (0x07)` + CRC-6 header check.
    `seqBit` is the alternating 1-bit TCM v2 sequence toggle (`0` or `1`).
    Returns `(pressed <<< 32) | (y <<< 16) | x`. -/
@[export silo_touch_poll_v2]
def pollTouchV2 (seqBit : UInt64) : BaseIO UInt64 := do
  let b3Base : UInt64 := (seqBit &&& (1 : UInt64)) <<< 6
  let b3 := b3Base ||| tcmCrc6 tcmCmdTcm2GetReport 0 0 b3Base 26
  -- Step 1: Send 4-byte CMD_TCM2_GET_REPORT header.
  spiCsAssert
  let _ ← spiXferByte tcmCmdTcm2GetReport
  let _ ← spiXferByte 0x00
  let _ ← spiXferByte 0x00
  let _ ← spiXferByte b3
  spiCsDeassert
  spinDelay 1500
  -- Read 4-byte response header (`code`, `len_lo`, `len_hi`, `byte3`).
  let hdr ← spiReadRegs 0xFFFFFFFF 4
  let code := hdr &&& 0xFF
  let b1   := (hdr >>> 8) &&& 0xFF
  let b2   := (hdr >>> 16) &&& 0xFF
  let hb3  := (hdr >>> 24) &&& 0xFF
  let len  := b1 ||| (b2 <<< 8)
  if tcmCrc6 code b1 b2 hb3 32 != 0 then
    return 0
  if code == tcmReportTouch && len >= 7 && len <= 256 then
    -- Step 2: Send CMD_TCM2_ACK with toggled sequence bit to read continued payload.
    let seq2 := (seqBit ^^^ 1) &&& 1
    let a3Base : UInt64 := seq2 <<< 6
    let a3 := a3Base ||| tcmCrc6 tcmCmdTcm2Ack 0 0 a3Base 26
    spinDelay 1500
    spiCsAssert
    let _ ← spiXferByte tcmCmdTcm2Ack
    let _ ← spiXferByte 0x00
    let _ ← spiXferByte 0x00
    let _ ← spiXferByte a3
    spiCsDeassert
    spinDelay 1500
    spiCsAssert
    let chdr ← spiReadPackedLoop 4 0 0
    let c0 := chdr &&& 0xFF
    let c1 := (chdr >>> 8) &&& 0xFF
    let c2 := (chdr >>> 16) &&& 0xFF
    let c3 := (chdr >>> 24) &&& 0xFF
    if tcmCrc6 c0 c1 c2 c3 32 != 0 then
      spiCsDeassert
      return 0
    let payloadLo ← spiReadPackedLoop 7 0 0
    let extra : UInt64 := len - 7 + 2 -- remaining payload + 2-byte CRC-16
    let drainCap : UInt64 := if extra <= 256 then extra else 256
    spiDrainBytes drainCap.toUInt32
    spiCsDeassert
    return decodeTouchPayload payloadLo
  else
    return 0

/-! ## 5. Optional Auxiliary Platform Helpers (Require Manifest Opt-In for SYSREG/GPIO Windows) -/

/-- Configures `SYSREG_HSI0 + 0x101C` (`USI2_HSI0`) to SPI mode (`USI_SPI_SW_CONF = 0x2`)
    following the CS-glitch-free sequence in `spi-s3c64xx.c:1970-1976`.
    Requires `0x11021000..0x11021FFC` in `mmio_window_allowed`. -/
@[export silo_touch_configure_usi_mux]
def touchConfigureUsiMux : BaseIO Unit := do
  let cur ← hwRead32 sysregHsi0Usi2
  let base := cur &&& 0xFFFFFFF8
  hwWrite32 sysregHsi0Usi2 (base ||| 0x4) -- USI_I2C_SW_CONF while resetting USI_CON
  hwWrite32 (spi20Base + regUsiCon) 0     -- clear USI_RESET
  hwWrite32 sysregHsi0Usi2 (base ||| 0x2) -- USI_SPI_SW_CONF

/-- Pulses `TS1_RESET_L` (`GPP1[1]` at `0x10840020..0x10840024`) active-low then releases high.
    Requires `0x10840000..0x10840FFC` in `mmio_window_allowed`. -/
@[export silo_touch_hw_reset]
def touchHwReset : BaseIO Unit := do
  let con ← hwRead32 gpioGpp1Con
  -- Set GPP1[1] (bits [7:4]) to 0x1 (output).
  hwWrite32 gpioGpp1Con ((con &&& 0xFFFFFF0F) ||| 0x00000010)
  let dat0 ← hwRead32 gpioGpp1Dat
  hwWrite32 gpioGpp1Dat (dat0 &&& 0xFFFFFFFD) -- assert TS1_RESET_L low (~2 ms)
  spinDelay 40000
  hwWrite32 gpioGpp1Dat (dat0 ||| 0x00000002) -- release TS1_RESET_L high (~50 ms)
  spinDelay 1000000

/-- Returns `1` if `TS1_INT_L` (`GPN0[0]` at `0x15060004`, active-low) is asserted, else `0`.
    Requires `0x15060000..0x15060FFC` in `mmio_window_allowed`. -/
@[export silo_touch_attn_active]
def touchAttnActive : BaseIO UInt64 := do
  let dat ← hwRead32 gpioGpn0Dat
  if (dat &&& 0x00000001) == 0 then return 1 else return 0

end SiloTouch
