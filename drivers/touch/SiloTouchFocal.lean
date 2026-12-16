/-! # SiloTouchFocal — Pure Lean 4 Exynos SPI20 + FocalTech FT3683U Touch Driver

Target: Google Pixel 10a (`stallion`, Tensor G4 / `zumapro`)
Bus:    `spi_20: spi@111D0000` (`BLK_HSI0 USI2_HSI0`, 8-bit SPI Mode 0, manual CS)
IC:     FocalTech `FT3683U` (`compatible = "focaltech,ts"`, `FTS_BUS_TYPE_SPI_V2`)
DTS:    `zuma-stallion-common-touch.dtsi` (`LDO4M = 3.3 V`, `LDO25M = 1.8 V`,
        `TS1_RESET_L = GPP1[1]`, `TS1_INT_L = GPN0[0]`, `1080 x 2424`)
Wire:   `focaltech_spi.c` (`READ_CMD = 0x80 | DATA_CRC_EN(0x20) = 0xA0`,
        3 dummy bytes, Kermit CRC-16 poly `0x8408` init `0xFFFF`, `CS_HIGH_DELAY = 150 us`)

Freestanding ARM64 EL2 constraints:
  - Manifest-checked MMIO only via `hwRead32` / `hwWrite32` (zero raw pointers in Lean).
  - Strictly `UInt32` / `UInt64` (zero `Nat`, zero heap allocation).
-/

namespace SiloTouchFocal

/-! ## 1. Narrow Hardware Boundary (shared with `pixel_main.c`) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

@[extern "el2_delay_ms"]
opaque delayMs (ms : UInt64) : BaseIO Unit

/-! ## 2. Verified Tensor G4 (`zumapro` / `stallion`) Hardware Constants -/

def spi20Base      : UInt64 := 0x111D0000
def regChCfg       : UInt64 := 0x00
def regModeCfg     : UInt64 := 0x08
def regSlaveSel    : UInt64 := 0x0C
def regIntEn       : UInt64 := 0x10
def regStatus      : UInt64 := 0x14
def regTxData      : UInt64 := 0x18
def regRxData      : UInt64 := 0x1C
def regPacketCnt   : UInt64 := 0x20
def regPendingClr  : UInt64 := 0x24
def regSwapCfg     : UInt64 := 0x28
def regFbClk       : UInt64 := 0x2C
def regUsiCon      : UInt64 := 0xC4

def gpioGpp1Con    : UInt64 := 0x10840020 -- TS1_RESET_L = GPP1[1]
def gpioGpp1Dat    : UInt64 := 0x10840024
def gpioGpn0Con    : UInt64 := 0x15060000 -- TS1_INT_L   = GPN0[0] (input mux)
def gpioGpn0Dat    : UInt64 := 0x15060004 -- TS1_INT_L   = GPN0[0] (active-low)

def stallionWidth  : UInt64 := 1080
def stallionHeight : UInt64 := 2424

def ftsReadCmdCrc  : UInt64 := 0xA0 -- 0x80 | DATA_CRC_EN(0x20)
def ftsReadCmdRaw  : UInt64 := 0x80
def ftsCmdTouch    : UInt64 := 0x01
def ftsRegChipIdH  : UInt64 := 0xA3
def ftsRegChipIdL  : UInt64 := 0x9F
def ftsRegFwMajor  : UInt64 := 0xA6

/-! ## 3. Pure Kermit CRC-16 & Touch Frame Decoder (Zero `Nat`, Zero Heap) -/

private def crcKermitStep (c : UInt64) : UInt64 :=
  (if (c &&& 1) != 0 then (c >>> 1) ^^^ 0x8408 else (c >>> 1)) &&& 0xFFFF

/-- One-byte update of Kermit CRC-16 (LSB-first, init `0xFFFF`, poly `0x8408`). -/
def crcKermitByte (crc b : UInt64) : UInt64 :=
  let c0 := (crc ^^^ (b &&& 0xFF)) &&& 0xFFFF
  let c1 := crcKermitStep c0
  let c2 := crcKermitStep c1
  let c3 := crcKermitStep c2
  let c4 := crcKermitStep c3
  let c5 := crcKermitStep c4
  let c6 := crcKermitStep c5
  let c7 := crcKermitStep c6
  crcKermitStep c7

theorem crcKermitByte_test_56 : crcKermitByte 0xFFFF 0x56 = 0x3834 := by decide

private def clampCoord (v lim : UInt64) : UInt64 :=
  if v >= lim then lim - 1 else v

private def mapEventFlag (flag : UInt64) : UInt64 :=
  if flag == 0 || flag == 2 then 1 -- DOWN / CONTACT
  else if flag == 1 then 2         -- UP
  else 0

/-- Decodes the primary touch slot from an FT3683U `0x01` touch frame:
    - `TOUCH_PROTOCOL_v2` (`etype = 2`): 16-bit high-res coords shifted `>> 4` -> pixels
    - `TOUCH_DEFAULT` (`etype = 0`): 12-bit coords -> pixels
    Returns `(st <<< 32) | (y <<< 16) | x` (`st = 1` DOWN/CONTACT, `2` UP, `0` NONE). -/
def decodeFocalFrame (b1 b3 b4 b5 b6 b7 b8 : UInt64) : UInt64 :=
  let etype := (b1 >>> 4) &&& 0x0F
  let evNum := b1 &&& 0x0F
  if evNum > 10 then
    0
  else if evNum == 0 then
    if etype == 2 || etype == 0 then ((3 : UInt64) <<< 32) else 0
  else if etype == 2 then
    let st := mapEventFlag ((b4 >>> 6) &&& 0x03)
    if st == 0 then 0
    else
      let rawX := ((b4 &&& 0x0F) <<< 12) ||| ((b5 &&& 0xFF) <<< 4) ||| ((b8 >>> 4) &&& 0x0F)
      let rawY := ((b6 &&& 0x0F) <<< 12) ||| ((b7 &&& 0xFF) <<< 4) ||| (b8 &&& 0x0F)
      let x := clampCoord (rawX >>> 4) stallionWidth
      let y := clampCoord (rawY >>> 4) stallionHeight
      (st <<< 32) ||| (y <<< 16) ||| x
  else if etype == 0 then
    let st := mapEventFlag ((b3 >>> 6) &&& 0x03)
    if st == 0 then 0
    else
      let x := clampCoord (((b3 &&& 0x0F) <<< 8) ||| (b4 &&& 0xFF)) stallionWidth
      let y := clampCoord (((b5 &&& 0x0F) <<< 8) ||| (b6 &&& 0xFF)) stallionHeight
      (st <<< 32) ||| (y <<< 16) ||| x
  else
    0

theorem decodeFocalFrame_v2_down :
    decodeFocalFrame 0x21 0x00 0x02 0x1C 0x04 0xB0 0x57 =
      ((1 : UInt64) <<< 32) ||| ((1200 : UInt64) <<< 16) ||| (540 : UInt64) := by
  decide

theorem decodeFocalFrame_v2_up :
    decodeFocalFrame 0x21 0x00 0x42 0x1C 0x04 0xB0 0x00 =
      ((2 : UInt64) <<< 32) ||| ((1200 : UInt64) <<< 16) ||| (540 : UInt64) := by
  decide

theorem decodeFocalFrame_default_contact :
    decodeFocalFrame 0x01 0x81 0x2C 0x03 0xE8 0x00 0x00 =
      ((1 : UInt64) <<< 32) ||| ((1000 : UInt64) <<< 16) ||| (300 : UInt64) := by
  decide

theorem decodeFocalFrame_empty :
    decodeFocalFrame 0x20 0x00 0x00 0x00 0x00 0x00 0x00 =
      ((3 : UInt64) <<< 32) := by
  decide

theorem decodeFocalFrame_v2_lift_cached :
    decodeFocalFrame 0x20 0x00 0x42 0x2B 0x08 0xDC 0x39 =
      ((3 : UInt64) <<< 32) := by
  decide

/-! ## 4. Polled Exynos SPI20 Master (`spi@111D0000`, Mode 0, Manual CS) -/

private partial def spinDelay (iters : UInt32) : BaseIO Unit := do
  if iters == 0 then return ()
  let _ ← hwRead32 (spi20Base + regStatus)
  spinDelay (iters - 1)

private partial def waitTxFifoEmpty (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let st ← hwRead32 (spi20Base + regStatus)
  if ((st.toUInt64 >>> 6) &&& 0x7F) == 0 then return 1
  else waitTxFifoEmpty (fuel - 1)

private partial def drainRxFifo (fuel : UInt32) : BaseIO Unit := do
  if fuel == 0 then return ()
  let st ← hwRead32 (spi20Base + regStatus)
  if ((st.toUInt64 >>> 15) &&& 0x7F) == 0 then return ()
  else
    let _ ← hwRead32 (spi20Base + regRxData)
    drainRxFifo (fuel - 1)

private partial def waitRxFifoAtLeast (needed : UInt64) (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let st ← hwRead32 (spi20Base + regStatus)
  if ((st.toUInt64 >>> 15) &&& 0x7F) >= needed then return 1
  else waitRxFifoAtLeast needed (fuel - 1)

private def spiFlushFifo : BaseIO Unit := do
  let ch0 ← hwRead32 (spi20Base + regChCfg)
  hwWrite32 (spi20Base + regChCfg) (ch0 &&& 0xFFFFFFFC)
  hwWrite32 (spi20Base + regPacketCnt) 0
  let ch1 ← hwRead32 (spi20Base + regChCfg)
  hwWrite32 (spi20Base + regChCfg) ((ch1 ||| 0x00000020) &&& 0xFFFFFFBF)
  let _ ← waitTxFifoEmpty 10000
  drainRxFifo 128
  let ch2 ← hwRead32 (spi20Base + regChCfg)
  hwWrite32 (spi20Base + regChCfg) (ch2 &&& 0xFFFFFFDF)
  let m0 ← hwRead32 (spi20Base + regModeCfg)
  hwWrite32 (spi20Base + regModeCfg) (m0 &&& 0xFFFFFFF9)

private def spiInit : BaseIO Unit := do
  hwWrite32 (spi20Base + regUsiCon) 0
  hwWrite32 (spi20Base + regSlaveSel) 0x00000001
  hwWrite32 (spi20Base + regIntEn) 0
  hwWrite32 (spi20Base + regPacketCnt) 0
  hwWrite32 (spi20Base + regPendingClr) 0x0000001F
  hwWrite32 (spi20Base + regPendingClr) 0
  hwWrite32 (spi20Base + regChCfg) 0x00000000
  hwWrite32 (spi20Base + regSwapCfg) 0x00000000
  hwWrite32 (spi20Base + regFbClk) 0x00000000
  hwWrite32 (spi20Base + regModeCfg) 0x1FF80000
  spiFlushFifo

private def spiCsAssert : BaseIO Unit := do
  hwWrite32 (spi20Base + regSlaveSel) 0x00000000
  spinDelay 64

private def spiCsDeassert : BaseIO Unit := do
  hwWrite32 (spi20Base + regSlaveSel) 0x00000001
  spinDelay 1500 -- CS_HIGH_DELAY = 150 us

private def spiXferByte (tx : UInt64) : BaseIO UInt64 := do
  hwWrite32 (spi20Base + regChCfg) 0x00000000
  hwWrite32 (spi20Base + regPacketCnt) 0x00000000
  hwWrite32 (spi20Base + regPacketCnt) 0x00000001
  hwWrite32 (spi20Base + regPacketCnt) 0x00010001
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

private def ftsResetPulse : BaseIO Unit := do
  let con ← hwRead32 gpioGpp1Con
  hwWrite32 gpioGpp1Con ((con &&& 0xFFFFFF0F) ||| 0x00000010) -- GPP1[1] output
  let dat0 ← hwRead32 gpioGpp1Dat
  hwWrite32 gpioGpp1Dat (dat0 &&& 0xFFFFFFFD) -- active-low reset asserted
  delayMs 2
  hwWrite32 gpioGpp1Dat (dat0 ||| 0x00000002) -- released high
  delayMs 150

/-! ## 5. FocalTech FT3683U SPI-V2 Wire Transactions -/

/-- Reads 1 register byte from `addr` using FT3683U SPI-V2 framing.
    Returns `(ok <<< 32) | ((rx3 &&& 0xFF) <<< 16) | (d0 &&& 0xFF)`. -/
def ftsReadReg1 (addr useCrc : UInt64) : BaseIO UInt64 := do
  let ctrl := if useCrc != 0 then ftsReadCmdCrc else ftsReadCmdRaw
  spiCsAssert
  let _ ← spiXferByte addr
  let _ ← spiXferByte ctrl
  let _ ← spiXferByte 0x00
  let r3 ← spiXferByte 0x01
  let _ ← spiXferByte 0x00 -- dummy 0
  let _ ← spiXferByte 0x00 -- dummy 1
  let _ ← spiXferByte 0x00 -- dummy 2
  let rd0 ← spiXferByte 0x00
  let d0 := rd0 &&& 0xFF
  let rx3 := r3 &&& 0xFF
  let okCrc : UInt64 ←
    if useCrc != 0 then do
      let rcLo ← spiXferByte 0x00
      let rcHi ← spiXferByte 0x00
      let cRead := ((rcHi &&& 0xFF) <<< 8) ||| (rcLo &&& 0xFF)
      let cCalc := crcKermitByte 0xFFFF d0
      if (rcLo >>> 8) == 1 && (rcHi >>> 8) == 1 && cRead == cCalc then pure 1 else pure 0
    else
      pure 1
  spiCsDeassert
  let xferOk : UInt64 := if (r3 >>> 8) == 1 && (rd0 >>> 8) == 1 && (rx3 &&& 0xA0) == 0 && okCrc == 1 then 1 else 0
  return (xferOk <<< 32) ||| (rx3 <<< 16) ||| d0

private def isValidChipByte (b : UInt64) : Bool :=
  b != 0 && b != 0xFF

private def tryProbeIds (useCrc : UInt64) : BaseIO UInt64 := do
  let rh ← ftsReadReg1 ftsRegChipIdH useCrc
  let rl ← ftsReadReg1 ftsRegChipIdL useCrc
  let okH := rh >>> 32
  let okL := rl >>> 32
  let rx3 := (rh >>> 16) &&& 0xFF
  let idH := rh &&& 0xFF
  let idL := rl &&& 0xFF
  if okH == 1 && okL == 1 && isValidChipByte idH && isValidChipByte idL then
    let rf ← ftsReadReg1 ftsRegFwMajor useCrc
    let fwVer := if (rf >>> 32) == 1 then (rf &&& 0xFF) else 0
    let crcMode : UInt64 := if useCrc != 0 then 1 else 2
    return ((1 : UInt64) <<< 48) ||| (crcMode <<< 40) ||| (fwVer <<< 16) ||| (idH <<< 8) ||| idL
  else
    return (rx3 <<< 32) ||| (idH <<< 8) ||| idL

private partial def pollProbeLoop (triesLeft : UInt32) : BaseIO UInt64 := do
  if triesLeft == 0 then return 0
  let pCrc ← tryProbeIds 1
  if (pCrc >>> 48) == 1 then
    return pCrc
  let rx3 := (pCrc >>> 32) &&& 0xFF
  if (rx3 &&& 0xA0) == 0 then
    let pRaw ← tryProbeIds 0
    if (pRaw >>> 48) == 1 then
      return pRaw
  if triesLeft == 1 then
    return pCrc
  delayMs 10
  pollProbeLoop (triesLeft - 1)

/-- Initializes `spi_20@0x111D0000` and probes FocalTech `FT3683U` (`0xA3`, `0x9F`, `0xA6`).
    Returns `(1 <<< 48) | (crcMode <<< 40) | (fwVer <<< 16) | (idH <<< 8) | idL` on success,
    or `(rx3 <<< 32) | (idH <<< 8) | idL` (top 16 bits = 0) on failure. -/
@[export silo_focal_init]
def focalInit : BaseIO UInt64 := do
  let gpnCon ← hwRead32 gpioGpn0Con
  hwWrite32 gpioGpn0Con (gpnCon &&& 0xFFFFFFF0)
  spiInit
  let r1 ← pollProbeLoop 15
  if (r1 >>> 48) == 1 then
    return r1
  ftsResetPulse
  pollProbeLoop 15

/-- Reads 12-byte touch frame from `0x01`, optionally checking Kermit CRC-16.
    Returns `(ok <<< 56) | (rx3 <<< 48) | (b1 <<< 40) | (b4 <<< 32) | (b5 <<< 24) | (b6 <<< 16) | (b7 <<< 8) | b8`
    if `peekMode == 1`, or decoded `(st <<< 32) | (y <<< 16) | x` if `peekMode == 0`. -/
private def readTouchFrame (crcMode peekMode : UInt64) : BaseIO UInt64 := do
  let useCrc : UInt64 := if crcMode == 2 then 0 else 1
  let ctrl := if useCrc != 0 then ftsReadCmdCrc else ftsReadCmdRaw
  spiCsAssert
  let _ ← spiXferByte ftsCmdTouch
  let _ ← spiXferByte ctrl
  let _ ← spiXferByte 0x00
  let r3 ← spiXferByte 12
  let _ ← spiXferByte 0x00 -- dummy 0
  let _ ← spiXferByte 0x00 -- dummy 1
  let _ ← spiXferByte 0x00 -- dummy 2
  let rb0 ← spiXferByte 0x00; let b0 := rb0 &&& 0xFF
  let rb1 ← spiXferByte 0x00; let b1 := rb1 &&& 0xFF
  let rb2 ← spiXferByte 0x00; let b2 := rb2 &&& 0xFF
  let rb3 ← spiXferByte 0x00; let b3 := rb3 &&& 0xFF
  let rb4 ← spiXferByte 0x00; let b4 := rb4 &&& 0xFF
  let rb5 ← spiXferByte 0x00; let b5 := rb5 &&& 0xFF
  let rb6 ← spiXferByte 0x00; let b6 := rb6 &&& 0xFF
  let rb7 ← spiXferByte 0x00; let b7 := rb7 &&& 0xFF
  let rb8 ← spiXferByte 0x00; let b8 := rb8 &&& 0xFF
  let rb9 ← spiXferByte 0x00; let b9 := rb9 &&& 0xFF
  let rb10 ← spiXferByte 0x00; let b10 := rb10 &&& 0xFF
  let rb11 ← spiXferByte 0x00; let b11 := rb11 &&& 0xFF
  let rx3 := r3 &&& 0xFF
  let crcOk : UInt64 ←
    if useCrc != 0 then do
      let rcLo ← spiXferByte 0x00
      let rcHi ← spiXferByte 0x00
      let c0 := crcKermitByte 0xFFFF b0
      let c1 := crcKermitByte c0 b1
      let c2 := crcKermitByte c1 b2
      let c3 := crcKermitByte c2 b3
      let c4 := crcKermitByte c3 b4
      let c5 := crcKermitByte c4 b5
      let c6 := crcKermitByte c5 b6
      let c7 := crcKermitByte c6 b7
      let c8 := crcKermitByte c7 b8
      let c9 := crcKermitByte c8 b9
      let c10 := crcKermitByte c9 b10
      let cCalc := crcKermitByte c10 b11
      let cRead := ((rcHi &&& 0xFF) <<< 8) ||| (rcLo &&& 0xFF)
      if (rcLo >>> 8) == 1 && (rcHi >>> 8) == 1 && cCalc == cRead then pure 1 else pure 0
    else
      pure 1
  spiCsDeassert
  if peekMode != 0 then
    return ((crcOk &&& 0xFF) <<< 56) ||| (rx3 <<< 48) ||| (b1 <<< 40) |||
           (b4 <<< 32) ||| (b5 <<< 24) ||| (b6 <<< 16) ||| (b7 <<< 8) ||| b8
  else if (r3 >>> 8) == 1 && (rx3 &&& 0xA0) == 0 && crcOk == 1 then
    return decodeFocalFrame b1 b3 b4 b5 b6 b7 b8
  else
    return 0

@[export silo_focal_poll]
def focalPoll (crcMode : UInt64) : BaseIO UInt64 :=
  readTouchFrame crcMode 0

@[export silo_focal_peek_frame]
def focalPeekFrame (crcMode : UInt64) : BaseIO UInt64 :=
  readTouchFrame crcMode 1

end SiloTouchFocal
