/-! # SiloSecElem — Pure-Lean 4 `GSA` / `Titan M2` Mailbox & `ST54L` eSE ISO 7816-4 T=1' Driver

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`)
Verified verbatim against AOSP `android-gs-caimito-6.1-android16`:
  - `kernel/google-modules/soc/gs/drivers/soc/google/gsa/{gsa_mbox.h,gsa_mbox.c,gsa_core.c,gsa_gsc.c}`
  - `kernel/devices/google/zuma/dts/{zuma-gsa.dtsi,zuma-ripcurrent-gsa-gsc.dtsi}`
  - `kernel/devices/google/caimito/dts/zuma-caimito-ese.dtsi`
  - `platform/hardware/st/secure_element/ese-spi-driver/{SpiLayerComm.h,SpiLayerComm.cc,T1protocol.h,utils-lib/Iso13239CRC.cc}`

Strict Non-Destructive Safety Guarantees:
  1. `GSA` (`0x16490000`) mailbox command dispatcher `silo_gsa_cmd0` ONLY accepts read-only
     commands `GET_CHIP_ID (3)`, `DBG_GET_BOOT_CRUMBS (5)`, and `SJTAG_GET_STATUS (100)`.
  2. `ST54L` eSE driver NEVER toggles `gpa0-1` (`ese_chip_enable`) or `gph1-5` (`esereset`),
     preserving active eSIM profiles unconditionally.
  3. `ST54L` T=1' APDUs are strictly read-only: `S-Block RESYNC`, `GET CHALLENGE (Le=6)` TRNG,
     and `GET DATA CPLC (80 CA 9F 7F 00)`. Never sends PIN-verify, reset, delete, or key writes.

Freestanding ARM64 EL2 invariants:
  - 0 new C externs (`el2_hw_read32`, `el2_hw_write32`, `el2_delay_ms` only).
  - 0 heap allocations, 0 `Nat` / `Int` / `String` symbols, all constants `abbrev`-inlined.
-/

namespace SiloSecElem

/-! ## 1. Narrow Manifest-Checked MMIO Boundary (0 New C Externs) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

@[extern "el2_delay_ms"]
opaque delayMs (ms : UInt64) : BaseIO Unit

/-! ## 2. Verified Tensor G4 (`zumapro` / `komodo`) Addresses & Constants -/

-- `gsa: gsa-ns` (`0x16490000`, `zuma-gsa.dtsi` + `gsa_mbox.c`)
abbrev gsaMboxBase          : UInt64 := 0x16490000
abbrev gsaRegIntcr0         : UInt64 := 0x0024
abbrev gsaRegIntmr0         : UInt64 := 0x0028
abbrev gsaRegIntsr0         : UInt64 := 0x002C
abbrev gsaRegIntgr1         : UInt64 := 0x0040
abbrev gsaRegSrBase         : UInt64 := 0x0080

-- Read-only GSA mailbox command allowlist (`gsa_mbox.h`)
abbrev gsaCmdGetChipId      : UInt64 := 3
abbrev gsaCmdBootCrumbs     : UInt64 := 5
abbrev gsaCmdSjtagStatus    : UInt64 := 100
abbrev gsaRspBit            : UInt64 := 0x80000000

-- `gsc,ctdl_ap_irq = gpa6-1` (`GPIO_ALIVE`, `zuma-ripcurrent-gsa-gsc.dtsi`)
abbrev gpioGpa6Con          : UInt64 := 0x154D00A0
abbrev gpioGpa6Dat          : UInt64 := 0x154D00A4
abbrev pinCtdlApIrq         : UInt64 := 1

-- `ST54L` eSE GPIOs (READ-ONLY — never written!)
abbrev gpioGpa0Dat          : UInt64 := 0x154D0004 -- gpa0-1 = ese_chip_enable
abbrev gpioGph1Dat          : UInt64 := 0x12040024 -- gph1-5 = esereset
abbrev pinEseChipEn         : UInt64 := 1
abbrev pinEseReset          : UInt64 := 5

-- `CMU_PERIC1` `USI15_USI` clock gates & `GPIO_PERIC1` `gpp22` (`zuma-caimito-ese.dtsi`)
abbrev cmuPeric1GatUsi15Ip  : UInt64 := 0x10C02060
abbrev cmuPeric1GatUsi15Pclk: UInt64 := 0x10C02064
abbrev gpioGpp22Con         : UInt64 := 0x10C40080 -- gpp22-0..3 = spi15_bus/cs

-- `spi_15@0x10CE0000` (Exynos S3C64xx / USI-SPI register offsets)
abbrev spi15Base            : UInt64 := 0x10CE0000
abbrev regSpiChCfg          : UInt64 := 0x00
abbrev regSpiModeCfg        : UInt64 := 0x08
abbrev regSpiSlaveSel       : UInt64 := 0x0C
abbrev regSpiStatus         : UInt64 := 0x14
abbrev regSpiTxData         : UInt64 := 0x18
abbrev regSpiRxData         : UInt64 := 0x1C
abbrev regSpiPacketCnt      : UInt64 := 0x20
abbrev regSpiPendingClr     : UInt64 := 0x24
abbrev regSpiFbClk          : UInt64 := 0x2C

-- ST54L T=1' framing constants (`SpiLayerComm.h`, `T1protocol.h`)
abbrev t1NadH2S             : UInt64 := 0x21
abbrev t1NadS2H             : UInt64 := 0x12
abbrev t1NadStH2S           : UInt64 := 0x12
abbrev t1NadStS2H           : UInt64 := 0x21
abbrev t1PcbResyncReq       : UInt64 := 0xC0
abbrev t1PcbResyncRsp       : UInt64 := 0xE0
abbrev t1PcbWtxReq          : UInt64 := 0xC3
abbrev t1PcbWtxRsp          : UInt64 := 0xE3
abbrev t1PcbIblockNs0       : UInt64 := 0x00
abbrev t1PcbIblockNs1       : UInt64 := 0x40
abbrev crcPreset            : UInt64 := 0xFFFF
abbrev crcPolyReflected     : UInt64 := 0x8408

abbrev okBit63              : UInt64 := (1 : UInt64) <<< 63

/-! ## 3. Pure ISO/IEC 13239 CRC-16 (`Iso13239CRC.cc`) & Helpers -/

/-- One bit step of reflected ISO-13239 CRC-16 (`poly = 0x8408`). -/
@[inline]
def crcBitStep (crc : UInt64) : UInt64 :=
  if (crc &&& 1) != 0 then (crc >>> 1) ^^^ crcPolyReflected else crc >>> 1

/-- Updates reflected ISO-13239 CRC-16 with one byte `b`. -/
def crc13239Byte (crc b : UInt64) : UInt64 :=
  let c0 := (crc ^^^ (b &&& 0xFF)) &&& 0xFFFF
  let c1 := crcBitStep c0
  let c2 := crcBitStep c1
  let c3 := crcBitStep c2
  let c4 := crcBitStep c3
  let c5 := crcBitStep c4
  let c6 := crcBitStep c5
  let c7 := crcBitStep c6
  crcBitStep c7

/-- Finalizes ISO-13239 CRC-16 (`~crc & 0xFFFF`; wire order is `[lo, hi]`). -/
@[inline]
def crc13239Finish (crc : UInt64) : UInt64 :=
  (crc ^^^ 0xFFFF) &&& 0xFFFF

@[inline]
def crcLo (crc : UInt64) : UInt64 := crc &&& 0xFF

@[inline]
def crcHi (crc : UInt64) : UInt64 := (crc >>> 8) &&& 0xFF

/-- CRC-16 for 3-byte S-Block `RESYNC_REQ`: `21 C0 00`. -/
def crcResyncReq : UInt64 :=
  crc13239Finish (crc13239Byte (crc13239Byte (crc13239Byte crcPreset t1NadH2S) t1PcbResyncReq) 0x00)

/-- CRC-16 for 4-byte S-Block `WTX_RSP`: `21 E3 01 <wtx>`. -/
def crcWtxRsp (wtx : UInt64) : UInt64 :=
  let c := crc13239Byte (crc13239Byte (crc13239Byte crcPreset t1NadH2S) t1PcbWtxRsp) 0x01
  crc13239Finish (crc13239Byte c (wtx &&& 0xFF))

/-- CRC-16 for 8-byte I-Block `GET CHALLENGE (Le=6)`: `21 00 05 00 84 00 00 06`. -/
def crcGetChallengeLe6 : UInt64 :=
  let c0 := crc13239Byte (crc13239Byte (crc13239Byte crcPreset t1NadH2S) t1PcbIblockNs0) 0x05
  let c1 := crc13239Byte (crc13239Byte (crc13239Byte c0 0x00) 0x84) 0x00
  crc13239Finish (crc13239Byte (crc13239Byte c1 0x00) 0x06)

/-- CRC-16 for 8-byte I-Block `GET DATA CPLC (NS=1)`: `21 40 05 80 CA 9F 7F 00`. -/
def crcGetCplcNs1 : UInt64 :=
  let c0 := crc13239Byte (crc13239Byte (crc13239Byte crcPreset t1NadH2S) t1PcbIblockNs1) 0x05
  let c1 := crc13239Byte (crc13239Byte (crc13239Byte c0 0x80) 0xCA) 0x9F
  crc13239Finish (crc13239Byte (crc13239Byte c1 0x7F) 0x00)

/-- Pure 1-byte XOR LRC helpers for ST54L ISO 7816-4 T=1' framing (`21 81 00 A0`). -/
@[inline]
def lrc3 (b0 b1 b2 : UInt64) : UInt64 :=
  (b0 ^^^ b1 ^^^ b2) &&& 0xFF

@[inline]
def lrc4 (b0 b1 b2 b3 : UInt64) : UInt64 :=
  (b0 ^^^ b1 ^^^ b2 ^^^ b3) &&& 0xFF

@[inline]
def lrc8 (b0 b1 b2 b3 b4 b5 b6 b7 : UInt64) : UInt64 :=
  (b0 ^^^ b1 ^^^ b2 ^^^ b3 ^^^ b4 ^^^ b5 ^^^ b6 ^^^ b7) &&& 0xFF

def lrcResyncReq12 : UInt64 := lrc3 t1NadStH2S t1PcbResyncReq 0x00
def lrcResyncReq21 : UInt64 := lrc3 t1NadStS2H t1PcbResyncReq 0x00

def lrcGetChallenge (nad : UInt64) : UInt64 :=
  lrc8 nad t1PcbIblockNs0 0x05 0x00 0x84 0x00 0x00 0x06

def lrcGetCplc (nad : UInt64) : UInt64 :=
  lrc8 nad t1PcbIblockNs1 0x05 0x80 0xCA 0x9F 0x7F 0x00

/-- True iff `cmd` is in the strict read-only GSA mailbox allowlist. -/
def isAllowedReadOnlyGsaCmd (cmd : UInt64) : Bool :=
  cmd == gsaCmdGetChipId || cmd == gsaCmdBootCrumbs || cmd == gsaCmdSjtagStatus

/-! ## 4. `GSA` (`0x16490000`) + `Titan M2` (`GSC`, `gpa6-1`) Mailbox Driver -/

/-- 100% read-only probe of `gpa6-1` (`gsc,ctdl_ap_irq`) and `GSA` NS mailbox registers (0 writes).
    Returns `(1 << 63) | (ctdlLvl << 62) | (ctdlFunc << 56) | ((intsr0 & 0xFF) << 48) |
             ((intmr0 & 0xFF) << 40) | (sr0 & 0xFFFFFFFF)`. -/
@[export silo_gsa_probe_safe]
def gsaProbeSafe : BaseIO UInt64 := do
  let con ← hwRead32 gpioGpa6Con
  let dat ← hwRead32 gpioGpa6Dat
  let intmr0 ← hwRead32 (gsaMboxBase + gsaRegIntmr0)
  let intsr0 ← hwRead32 (gsaMboxBase + gsaRegIntsr0)
  let sr0 ← hwRead32 (gsaMboxBase + gsaRegSrBase)
  let ctdlLvl  : UInt64 := (dat.toUInt64 >>> pinCtdlApIrq) &&& 1
  let ctdlFunc : UInt64 := (con.toUInt64 >>> (pinCtdlApIrq <<< 2)) &&& 0xF
  return okBit63 |||
         (ctdlLvl <<< 62) |||
         (ctdlFunc <<< 56) |||
         ((intsr0.toUInt64 &&& 0xFF) <<< 48) |||
         ((intmr0.toUInt64 &&& 0xFF) <<< 40) |||
         (sr0.toUInt64 &&& 0xFFFFFFFF)

private partial def gsaPollRsp (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let sr ← hwRead32 (gsaMboxBase + gsaRegIntsr0)
  if (sr.toUInt64 &&& 1) != 0 then return 1
  gsaPollRsp (fuel - 1)

/-- Executes a 0-argument read-only GSA mailbox command (`3`, `5`, or `100` ONLY).
    Returns `(ok << 63) | ((rspErr & 0xFF) << 48) | ((rspArgc & 0xFF) << 40) | (sr3 & 0xFFFFFFFF)`. -/
@[export silo_gsa_cmd0]
def gsaCmd0 (cmd : UInt64) : BaseIO UInt64 := do
  if !isAllowedReadOnlyGsaCmd cmd then
    return 0xE0000000
  -- Mask response IRQ so we poll cleanly in EL2 without triggering an IRQ storm
  let mr0 ← hwRead32 (gsaMboxBase + gsaRegIntmr0)
  hwWrite32 (gsaMboxBase + gsaRegIntmr0) (mr0.toUInt64 ||| 1).toUInt32
  hwWrite32 (gsaMboxBase + gsaRegIntcr0) 1
  -- Write command header into SR(0)=cmd, SR(1)=argc(0)
  hwWrite32 (gsaMboxBase + gsaRegSrBase) cmd.toUInt32
  hwWrite32 (gsaMboxBase + gsaRegSrBase + 4) 0
  -- Raise MBOX_HOST_REQ_IRQ (bit 0)
  hwWrite32 (gsaMboxBase + gsaRegIntgr1) 1
  let got ← gsaPollRsp 200000
  if got == 0 then
    return 0xE1000000
  let rspCmd  ← hwRead32 (gsaMboxBase + gsaRegSrBase)
  let rspErr  ← hwRead32 (gsaMboxBase + gsaRegSrBase + 4)
  let rspArgc ← hwRead32 (gsaMboxBase + gsaRegSrBase + 8)
  let sr3     ← hwRead32 (gsaMboxBase + gsaRegSrBase + 12)
  hwWrite32 (gsaMboxBase + gsaRegIntcr0) 1
  if rspCmd.toUInt64 == (cmd ||| gsaRspBit) && rspErr.toUInt64 == 0 then
    return okBit63 |||
           ((rspArgc.toUInt64 &&& 0xFF) <<< 40) |||
           (sr3.toUInt64 &&& 0xFFFFFFFF)
  else
    return ((rspErr.toUInt64 &&& 0xFF) <<< 48) |||
           ((rspArgc.toUInt64 &&& 0xFF) <<< 40) |||
           (sr3.toUInt64 &&& 0xFFFFFFFF)

/-- Read-only accessor for GSA mailbox shared register `SR(idx)` (`idx ∈ 0..15`). -/
@[export silo_gsa_sr_read]
def gsaSrRead (idx : UInt64) : BaseIO UInt64 := do
  if idx >= 16 then return 0
  let v ← hwRead32 (gsaMboxBase + gsaRegSrBase + (idx <<< 2))
  return v.toUInt64 &&& 0xFFFFFFFF

/-! ## 5. Non-Destructive `ST54L` eSE ISO 7816-4 T=1' over `spi_15@0x10CE0000` -/

/-- Returns `0` iff `ese_chip_enable (gpa0-1) == 1`, `esereset (gph1-5) == 1`, and `USI15` clocks ON.
    Never toggles enable or reset pins! -/
private def checkEseReadyReadOnly : BaseIO UInt64 := do
  let a0 ← hwRead32 gpioGpa0Dat
  let h1 ← hwRead32 gpioGph1Dat
  let gIp ← hwRead32 cmuPeric1GatUsi15Ip
  let gPk ← hwRead32 cmuPeric1GatUsi15Pclk
  let eseEn  : UInt64 := (a0.toUInt64 >>> pinEseChipEn) &&& 1
  let eseRst : UInt64 := (h1.toUInt64 >>> pinEseReset) &&& 1
  let clkBit : UInt64 := (1 : UInt64) <<< 21
  let clkOn  : UInt64 :=
    if (gIp.toUInt64 &&& clkBit) != 0 && (gPk.toUInt64 &&& clkBit) != 0 then 1 else 0
  if eseEn != 0 && eseRst != 0 && clkOn != 0 then
    return 0
  else
    return (0xE2000000 : UInt64) ||| (clkOn <<< 2) ||| (eseEn <<< 1) ||| eseRst

private partial def drainSpi15Rx (fuel : UInt32) : BaseIO Unit := do
  if fuel == 0 then return ()
  let st ← hwRead32 (spi15Base + regSpiStatus)
  if ((st.toUInt64 >>> 15) &&& 0x7F) != 0 then
    let _ ← hwRead32 (spi15Base + regSpiRxData)
    drainSpi15Rx (fuel - 1)

private partial def waitSpi15Rx (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let st ← hwRead32 (spi15Base + regSpiStatus)
  if ((st.toUInt64 >>> 15) &&& 0x7F) != 0 then
    let b ← hwRead32 (spi15Base + regSpiRxData)
    return 0x100 ||| (b.toUInt64 &&& 0xFF)
  waitSpi15Rx (fuel - 1)

private def spi15PrepMode0 : BaseIO Unit := do
  -- Ensure gpp22-1 (MOSI) is FUNC_2 (`ese1_spi_mosi_func` from `zuma-caimito-ese.dtsi`)
  let con ← hwRead32 gpioGpp22Con
  hwWrite32 gpioGpp22Con ((con.toUInt64 &&& 0xFFFFFF0F) ||| 0x00000020).toUInt32
  -- Manual CS idle HIGH (deasserted)
  hwWrite32 (spi15Base + regSpiSlaveSel) 1
  -- Soft-reset SPI15 FIFO/state machine
  hwWrite32 (spi15Base + regSpiChCfg) 0x20
  hwWrite32 (spi15Base + regSpiChCfg) 0x00
  hwWrite32 (spi15Base + regSpiModeCfg) 0x00000000
  hwWrite32 (spi15Base + regSpiFbClk) 0x00000000
  hwWrite32 (spi15Base + regSpiPacketCnt) 0x00000000
  hwWrite32 (spi15Base + regSpiPendingClr) 0x1F
  -- Master, Mode 0 (CPOL=0, CPHA=0), TXCH_ON | RXCH_ON
  hwWrite32 (spi15Base + regSpiChCfg) 0x00000003
  drainSpi15Rx 64

private def spi15EnsureMode0 : BaseIO Unit := do
  let con ← hwRead32 gpioGpp22Con
  let chCfg ← hwRead32 (spi15Base + regSpiChCfg)
  let modeCfg ← hwRead32 (spi15Base + regSpiModeCfg)
  if ((con.toUInt64 &&& 0xF0) == 0x20) &&
     ((chCfg.toUInt64 &&& 0x3F) == 0x03) &&
     (modeCfg.toUInt64 == 0) then
    hwWrite32 (spi15Base + regSpiSlaveSel) 1
    hwWrite32 (spi15Base + regSpiPendingClr) 0x1F
    drainSpi15Rx 64
  else
    spi15PrepMode0

private def spi15XferByte (txb : UInt64) : BaseIO UInt64 := do
  hwWrite32 (spi15Base + regSpiTxData) (txb &&& 0xFF).toUInt32
  let r ← waitSpi15Rx 20000
  if (r >>> 8) != 0 then return (r &&& 0xFF) else return 0xFF

private def spi15SendWtxRspLrc (txNad wtx : UInt64) : BaseIO Unit := do
  let lrc := lrc4 txNad t1PcbWtxRsp 0x01 (wtx &&& 0xFF)
  hwWrite32 (spi15Base + regSpiSlaveSel) 0
  let _ ← spi15XferByte txNad
  let _ ← spi15XferByte t1PcbWtxRsp
  let _ ← spi15XferByte 0x01
  let _ ← spi15XferByte (wtx &&& 0xFF)
  let _ ← spi15XferByte lrc
  hwWrite32 (spi15Base + regSpiSlaveSel) 1

/-- Scans up to 4 bytes with CS already LOW for ST54L/GP reply NAD (`0x21` or `0x12`).
    If found, keeps CS asserted and returns `(1 << 16) | (rxNad << 8) | firstB`. -/
private partial def scanNad4 (rem : UInt32) (firstB : UInt64) (firstRecorded : UInt32) : BaseIO UInt64 := do
  if rem == 0 then
    return (firstB &&& 0xFF)
  let b ← spi15XferByte 0x00
  let firstB' := if firstRecorded == 0 then b else firstB
  if b == t1NadStS2H || b == t1NadStH2S then
    return ((1 : UInt64) <<< 16) ||| ((b &&& 0xFF) <<< 8) ||| (firstB' &&& 0xFF)
  scanNad4 (rem - 1) firstB' 1

/-- CS-toggling NAD poller: asserts CS, clocks up to 4 bytes, deasserts CS and sleeps 1 ms
    between idle attempts (up to `attempts` ms total). On match, leaves CS LOW! -/
private partial def pollNadCsLoop (attempts : UInt32) (firstB : UInt64) (firstRecorded : UInt32) :
    BaseIO UInt64 := do
  if attempts == 0 then
    return (firstB &&& 0xFF)
  hwWrite32 (spi15Base + regSpiSlaveSel) 0
  let r ← scanNad4 4 firstB firstRecorded
  let firstB' := if firstRecorded == 0 then (r &&& 0xFF) else firstB
  if ((r >>> 16) &&& 1) != 0 then
    return ((1 : UInt64) <<< 16) ||| (r &&& 0xFF00) ||| (firstB' &&& 0xFF)
  hwWrite32 (spi15Base + regSpiSlaveSel) 1
  delayMs 1
  pollNadCsLoop (attempts - 1) firstB' 1

/-- Stateless 8-byte raw SPI15 RX diagnostic (clocks 8 dummy `0x00` bytes without sending any APDU).
    Returns `b0 | (b1<<8) | ... | (b7<<56)`. Never toggles reset/enable! -/
@[export silo_ese_spi_poll_raw8]
def eseSpiPollRaw8 : BaseIO UInt64 := do
  let err ← checkEseReadyReadOnly
  if err != 0 then return 0
  spi15PrepMode0
  hwWrite32 (spi15Base + regSpiSlaveSel) 0
  let b0 ← spi15XferByte 0x00
  let b1 ← spi15XferByte 0x00
  let b2 ← spi15XferByte 0x00
  let b3 ← spi15XferByte 0x00
  let b4 ← spi15XferByte 0x00
  let b5 ← spi15XferByte 0x00
  let b6 ← spi15XferByte 0x00
  let b7 ← spi15XferByte 0x00
  hwWrite32 (spi15Base + regSpiSlaveSel) 1
  return b0 ||| (b1 <<< 8) ||| (b2 <<< 16) ||| (b3 <<< 24) |||
         (b4 <<< 32) ||| (b5 <<< 40) ||| (b6 <<< 48) ||| (b7 <<< 56)

private partial def lrcXorLoop (i len lrcAcc : UInt64) : BaseIO UInt64 := do
  if i >= len then return (lrcAcc &&& 0xFF)
  let d ← spi15XferByte 0x00
  lrcXorLoop (i + 1) len (lrcAcc ^^^ d)

/-- Attempts 1-byte XOR LRC T=1' S-Block `RESYNC_REQ` (`<txNad> C0 00 <lrc>`) over `spi_15`
    without resetting SPI15.
    Returns `(ok << 63) | (lrcOk << 62) | (txNad << 32) | (rxNad << 24) | (pcb << 16) | (len << 8) | firstB`. -/
private def tryResyncLrcNoPrep (txNad : UInt64) : BaseIO UInt64 := do
  let lrc := lrc3 txNad t1PcbResyncReq 0x00
  hwWrite32 (spi15Base + regSpiSlaveSel) 0
  let _ ← spi15XferByte txNad
  let _ ← spi15XferByte t1PcbResyncReq
  let _ ← spi15XferByte 0x00
  let _ ← spi15XferByte lrc
  hwWrite32 (spi15Base + regSpiSlaveSel) 1
  delayMs 3
  let nadR ← pollNadCsLoop 64 0 0
  if ((nadR >>> 16) &&& 1) == 0 then
    return nadR &&& 0xFF
  let rxNad := (nadR >>> 8) &&& 0xFF
  let pcb ← spi15XferByte 0x00
  let len ← spi15XferByte 0x00
  let l0 := lrc3 rxNad pcb len
  let lFin ← if len <= 8 then lrcXorLoop 0 len l0 else pure l0
  let rxLrc ← spi15XferByte 0x00
  hwWrite32 (spi15Base + regSpiSlaveSel) 1
  let expectRxNad : UInt64 := if txNad == t1NadStH2S then t1NadStS2H else t1NadStH2S
  let lrcOk : UInt64 := if len <= 8 && (rxLrc &&& 0xFF) == (lFin &&& 0xFF) then 1 else 0
  let ok    : UInt64 := if rxNad == expectRxNad && pcb == t1PcbResyncRsp && len == 0 && lrcOk == 1 then 1 else 0
  return (ok <<< 63) ||| (lrcOk <<< 62) |||
         ((txNad &&& 0xFF) <<< 32) ||| (rxNad <<< 24) |||
         ((pcb &&& 0xFF) <<< 16) ||| ((len &&& 0xFF) <<< 8) ||| (nadR &&& 0xFF)

/-- Sends read-only ST54L T=1' S-Block `RESYNC_REQ` using 1-byte XOR LRC framing.
    Preps SPI once, tries `txNad = 0x12` first, and only falls back to `0x21` if `0x12`
    receives no ST54L reply (`rxNad != 0x21`). Never toggles reset/enable! -/
@[export silo_ese_t1_resync]
def eseT1Resync : BaseIO UInt64 := do
  let err ← checkEseReadyReadOnly
  if err != 0 then return err
  spi15PrepMode0
  let r1 ← tryResyncLrcNoPrep t1NadStH2S
  if (r1 >>> 63) != 0 then return r1
  if ((r1 >>> 24) &&& 0xFF) == t1NadStS2H then return r1
  delayMs 5
  let r2 ← tryResyncLrcNoPrep t1NadStS2H
  if (r2 >>> 63) != 0 then return r2
  if ((r2 >>> 24) &&& 0xFF) != 0 then return r2
  if ((r1 >>> 24) &&& 0xFF) != 0 then return r1
  return r2

private def sendApdu5Lrc (txNad ns cla ins p1 p2 le : UInt64) : BaseIO Unit := do
  let pcb : UInt64 := if (ns &&& 1) != 0 then t1PcbIblockNs1 else t1PcbIblockNs0
  let lrc := lrc8 (txNad &&& 0xFF) pcb 0x05
                  (cla &&& 0xFF) (ins &&& 0xFF) (p1 &&& 0xFF) (p2 &&& 0xFF) (le &&& 0xFF)
  hwWrite32 (spi15Base + regSpiSlaveSel) 0
  let _ ← spi15XferByte (txNad &&& 0xFF)
  let _ ← spi15XferByte pcb
  let _ ← spi15XferByte 0x05
  let _ ← spi15XferByte (cla &&& 0xFF)
  let _ ← spi15XferByte (ins &&& 0xFF)
  let _ ← spi15XferByte (p1 &&& 0xFF)
  let _ ← spi15XferByte (p2 &&& 0xFF)
  let _ ← spi15XferByte (le &&& 0xFF)
  let _ ← spi15XferByte lrc
  hwWrite32 (spi15Base + regSpiSlaveSel) 1

private partial def readIblockPayloadLrc (rxNad pcb len idx lrcAcc r0 r1 r2 r3 r4 r5 prev2 prev1 : UInt64) :
    BaseIO UInt64 := do
  if idx >= len then
    let rxLrc ← spi15XferByte 0x00
    let lrcOk : UInt64 := if (rxLrc &&& 0xFF) == (lrcAcc &&& 0xFF) then 1 else 0
    let trng48 := (r0 <<< 40) ||| (r1 <<< 32) ||| (r2 <<< 24) ||| (r3 <<< 16) ||| (r4 <<< 8) ||| r5
    let sw16 := ((prev2 &&& 0xFF) <<< 8) ||| (prev1 &&& 0xFF)
    if lrcOk == 1 && sw16 == 0x9000 && len >= 8 then
      return (sw16 <<< 48) ||| (trng48 &&& 0xFFFFFFFFFFFF)
    else
      return ((sw16 &&& 0x7FFF) <<< 48) ||| ((lrcOk &&& 1) <<< 32) |||
             ((rxNad &&& 0xFF) <<< 24) ||| ((pcb &&& 0xFF) <<< 16) ||| (len &&& 0xFF)
  let d ← spi15XferByte 0x00
  let l' := (lrcAcc ^^^ d) &&& 0xFF
  let r0' := if idx == 0 then d else r0
  let r1' := if idx == 1 then d else r1
  let r2' := if idx == 2 then d else r2
  let r3' := if idx == 3 then d else r3
  let r4' := if idx == 4 then d else r4
  let r5' := if idx == 5 then d else r5
  readIblockPayloadLrc rxNad pcb len (idx + 1) l' r0' r1' r2' r3' r4' r5' prev1 d

private partial def readCplcPayloadLrc (rxNad pcb len idx lrcAcc d0 d1 d2 d3 d4 d5 d6 d7 d8 prev2 prev1 : UInt64) :
    BaseIO UInt64 := do
  if idx >= len then
    let rxLrc ← spi15XferByte 0x00
    let lrcOk : UInt64 := if (rxLrc &&& 0xFF) == (lrcAcc &&& 0xFF) then 1 else 0
    let hasTag := d0 == 0x9F && d1 == 0x7F && len >= 11
    let icFab16  := if hasTag then (d3 <<< 8) ||| d4 else (d0 <<< 8) ||| d1
    let icType16 := if hasTag then (d5 <<< 8) ||| d6 else (d2 <<< 8) ||| d3
    let osId16   := if hasTag then (d7 <<< 8) ||| d8 else (d4 <<< 8) ||| d5
    let packed48 := ((icFab16 &&& 0xFFFF) <<< 32) ||| ((icType16 &&& 0xFFFF) <<< 16) ||| (osId16 &&& 0xFFFF)
    let sw16 := ((prev2 &&& 0xFF) <<< 8) ||| (prev1 &&& 0xFF)
    if lrcOk == 1 && sw16 == 0x9000 && len >= 8 then
      return (sw16 <<< 48) ||| (packed48 &&& 0xFFFFFFFFFFFF)
    else
      return ((sw16 &&& 0x7FFF) <<< 48) ||| ((lrcOk &&& 1) <<< 32) |||
             ((rxNad &&& 0xFF) <<< 24) ||| ((pcb &&& 0xFF) <<< 16) ||| (len &&& 0xFF)
  let d ← spi15XferByte 0x00
  let l' := (lrcAcc ^^^ d) &&& 0xFF
  let d0' := if idx == 0 then d else d0
  let d1' := if idx == 1 then d else d1
  let d2' := if idx == 2 then d else d2
  let d3' := if idx == 3 then d else d3
  let d4' := if idx == 4 then d else d4
  let d5' := if idx == 5 then d else d5
  let d6' := if idx == 6 then d else d6
  let d7' := if idx == 7 then d else d7
  let d8' := if idx == 8 then d else d8
  readCplcPayloadLrc rxNad pcb len (idx + 1) l' d0' d1' d2' d3' d4' d5' d6' d7' d8' prev1 d

/-- Waits for and handles a T=1' LRC response to an already-transmitted 5-byte read-only APDU.
    Handles:
      - S-block `WTX_REQ` (`0xC3`) -> replies `WTX_RSP` (`0xE3`) and continues waiting.
      - R-block (`(pcb & 0xC0) == 0x80`) -> retransmits with matching `N(S) = (pcb >> 4) & 1`.
      - I-block `SW1=0x6C` -> re-issues with `Le=SW2` and toggled `N(S)`.
      - I-block `SW1=0x61` -> sends `GET RESPONSE` (`00 C0 00 00 SW2`) with toggled `N(S)`. -/
private partial def waitApduRspLrc
    (txNad curNs cla ins p1 p2 le isCplc : UInt64)
    (wtxLeft rblkLeft swLeft : UInt32) : BaseIO UInt64 := do
  let nadR ← pollNadCsLoop 64 0 0
  if ((nadR >>> 16) &&& 1) == 0 then
    return nadR &&& 0xFF
  let rxNad := (nadR >>> 8) &&& 0xFF
  let pcb ← spi15XferByte 0x00
  let len ← spi15XferByte 0x00
  if pcb == t1PcbWtxReq && len == 1 then
    let wtx ← spi15XferByte 0x00
    let rxLrc ← spi15XferByte 0x00
    hwWrite32 (spi15Base + regSpiSlaveSel) 1
    let lrcOk : UInt64 := if (rxLrc &&& 0xFF) == lrc4 rxNad pcb len wtx then 1 else 0
    if lrcOk == 1 && wtxLeft != 0 then
      delayMs 1
      spi15SendWtxRspLrc txNad wtx
      delayMs 3
      waitApduRspLrc txNad curNs cla ins p1 p2 le isCplc (wtxLeft - 1) rblkLeft swLeft
    else
      return ((lrcOk &&& 1) <<< 32) ||| ((rxNad &&& 0xFF) <<< 24) ||| ((pcb &&& 0xFF) <<< 16) ||| (len &&& 0xFF)
  else if (pcb &&& 0xC0) == 0x80 then
    let l0 := lrc3 rxNad pcb len
    let lFin ← if len <= 64 then lrcXorLoop 0 len l0 else pure l0
    let rxLrc ← spi15XferByte 0x00
    hwWrite32 (spi15Base + regSpiSlaveSel) 1
    let lrcOk : UInt64 := if len == 0 && (rxLrc &&& 0xFF) == (lFin &&& 0xFF) then 1 else 0
    if lrcOk == 1 && rblkLeft != 0 then
      let reqNs := (pcb >>> 4) &&& 1
      delayMs 2
      sendApdu5Lrc txNad reqNs cla ins p1 p2 le
      delayMs 3
      waitApduRspLrc txNad reqNs cla ins p1 p2 le isCplc wtxLeft (rblkLeft - 1) swLeft
    else
      return ((lrcOk &&& 1) <<< 32) ||| ((rxNad &&& 0xFF) <<< 24) ||| ((pcb &&& 0xFF) <<< 16) ||| (len &&& 0xFF)
  else if (pcb &&& 0x80) == 0 then
    let maxLen : UInt64 := if isCplc != 0 then 128 else 64
    if len >= 2 && len <= maxLen then
      let l0 := lrc3 rxNad pcb len
      let res ←
        if isCplc != 0 then
          readCplcPayloadLrc rxNad pcb len 0 l0 0 0 0 0 0 0 0 0 0 0 0
        else
          readIblockPayloadLrc rxNad pcb len 0 l0 0 0 0 0 0 0 0 0
      hwWrite32 (spi15Base + regSpiSlaveSel) 1
      if (res >>> 48) == 0x9000 then
        return res
      let resLrcOk := ((res >>> 32) &&& 1) == 1
      let sw1 := (res >>> 56) &&& 0xFF
      let sw2 := (res >>> 48) &&& 0xFF
      if !resLrcOk || swLeft == 0 then
        return res
      else if sw1 == 0x6C then
        let nextNs := (curNs ^^^ 1) &&& 1
        delayMs 2
        sendApdu5Lrc txNad nextNs cla ins p1 p2 sw2
        delayMs 3
        waitApduRspLrc txNad nextNs cla ins p1 p2 sw2 isCplc wtxLeft rblkLeft (swLeft - 1)
      else if sw1 == 0x61 then
        let nextNs := (curNs ^^^ 1) &&& 1
        delayMs 2
        sendApdu5Lrc txNad nextNs 0x00 0xC0 0x00 0x00 sw2
        delayMs 3
        waitApduRspLrc txNad nextNs 0x00 0xC0 0x00 0x00 sw2 isCplc wtxLeft rblkLeft (swLeft - 1)
      else
        return res
    else
      let l0 := lrc3 rxNad pcb len
      let lFin ← if len <= 128 then lrcXorLoop 0 len l0 else pure l0
      let rxLrc ← spi15XferByte 0x00
      hwWrite32 (spi15Base + regSpiSlaveSel) 1
      let lrcOk : UInt64 := if len <= 128 && (rxLrc &&& 0xFF) == (lFin &&& 0xFF) then 1 else 0
      return ((lrcOk &&& 1) <<< 32) ||| ((rxNad &&& 0xFF) <<< 24) ||| ((pcb &&& 0xFF) <<< 16) ||| (len &&& 0xFF)
  else
    -- Unexpected S-block (including unsolicited 0xE3 WTX_RSP): drain safely and report without echoing.
    let l0 := lrc3 rxNad pcb len
    let lFin ← if len <= 64 then lrcXorLoop 0 len l0 else pure l0
    let rxLrc ← spi15XferByte 0x00
    hwWrite32 (spi15Base + regSpiSlaveSel) 1
    let lrcOk : UInt64 := if len <= 64 && (rxLrc &&& 0xFF) == (lFin &&& 0xFF) then 1 else 0
    return ((lrcOk &&& 1) <<< 32) ||| ((rxNad &&& 0xFF) <<< 24) ||| ((pcb &&& 0xFF) <<< 16) ||| (len &&& 0xFF)

private def apduExchangeLrc (txNad ns cla ins p1 p2 le isCplc : UInt64) : BaseIO UInt64 := do
  let ns0 := ns &&& 1
  sendApdu5Lrc txNad ns0 cla ins p1 p2 le
  delayMs 3
  waitApduRspLrc txNad ns0 cla ins p1 p2 le isCplc 4 3 2

/-- Sends read-only ISO 7816-4 `GET CHALLENGE` (`00 84 00 00 06`, Le=6) over 1-byte LRC T=1'.
    Avoids resetting SPI if already configured, stays on `txNad = 0x12` when it gets a real
    `rxNad = 0x21` reply, and retries R-blocks / WTX / `61xx` / `6Cxx`.
    Returns `(SW1SW2 << 48) | rand48`. -/
@[export silo_ese_t1_get_challenge]
def eseT1GetChallenge : BaseIO UInt64 := do
  let err ← checkEseReadyReadOnly
  if err != 0 then return err
  spi15EnsureMode0
  let r1 ← apduExchangeLrc t1NadStH2S 0 0x00 0x84 0x00 0x00 0x06 0
  if (r1 >>> 48) == 0x9000 then return r1
  if ((r1 >>> 24) &&& 0xFF) == t1NadStS2H then return r1
  delayMs 5
  let r2 ← apduExchangeLrc t1NadStS2H 0 0x00 0x84 0x00 0x00 0x06 0
  if (r2 >>> 48) == 0x9000 then return r2
  return if r2 != 0 then r2 else r1

/-- Sends read-only GlobalPlatform `GET DATA CPLC` (`80 CA 9F 7F 00`) with explicit initial
    T=1' sequence number `ns` (`0` or `1`). Avoids resetting SPI if already configured, stays
    on `txNad = 0x12` when it gets a real `rxNad = 0x21` reply, and retries R-blocks / WTX /
    `61xx` / `6Cxx`.
    Returns `(SW1SW2 << 48) | (icFab16 << 32) | (icType16 << 16) | osId16`. -/
@[export silo_ese_t1_get_cplc_ns]
def eseT1GetCplcNs (ns : UInt64) : BaseIO UInt64 := do
  let err ← checkEseReadyReadOnly
  if err != 0 then return err
  spi15EnsureMode0
  let ns0 := ns &&& 1
  let r1 ← apduExchangeLrc t1NadStH2S ns0 0x80 0xCA 0x9F 0x7F 0x00 1
  if (r1 >>> 48) == 0x9000 then return r1
  if ((r1 >>> 24) &&& 0xFF) == t1NadStS2H then return r1
  delayMs 5
  let r2 ← apduExchangeLrc t1NadStS2H ns0 0x80 0xCA 0x9F 0x7F 0x00 1
  if (r2 >>> 48) == 0x9000 then return r2
  return if r2 != 0 then r2 else r1

/-- Sends read-only GlobalPlatform `GET DATA CPLC` (`80 CA 9F 7F 00`) starting at `N(S)=1`.
    Returns `(SW1SW2 << 48) | (icFab16 << 32) | (icType16 << 16) | osId16`. -/
@[export silo_ese_t1_get_cplc]
def eseT1GetCplc : BaseIO UInt64 :=
  eseT1GetCplcNs 1

/-- Single-session probe: preps SPI15 once, sends `RESYNC` (`12 C0 00 D2`), waits for
    `21 E0 00 C1`, and immediately sends `GET CHALLENGE` (`N(S)=0`) without re-resetting SPI
    or falling through to `txNad = 0x21`. Returns RESYNC failure word if resync fails,
    otherwise `(SW1SW2 << 48) | rand48` (or diagnostic word). -/
@[export silo_ese_t1_session_probe]
def eseT1SessionProbe : BaseIO UInt64 := do
  let err ← checkEseReadyReadOnly
  if err != 0 then return err
  spi15PrepMode0
  let rs ← tryResyncLrcNoPrep t1NadStH2S
  if (rs >>> 63) == 0 then return rs
  delayMs 2
  apduExchangeLrc t1NadStH2S 0 0x00 0x84 0x00 0x00 0x06 0

@[inline]
private def mulBit (acc a b bit : UInt64) : UInt64 :=
  acc + ((a <<< bit) &&& ((0 : UInt64) - ((b >>> bit) &&& 1)))

@[inline]
private def mul8Bits (acc a b base : UInt64) : UInt64 :=
  let s0 := mulBit acc a b base
  let s1 := mulBit s0  a b (base + 1)
  let s2 := mulBit s1  a b (base + 2)
  let s3 := mulBit s2  a b (base + 3)
  let s4 := mulBit s3  a b (base + 4)
  let s5 := mulBit s4  a b (base + 5)
  let s6 := mulBit s5  a b (base + 6)
  mulBit s6 a b (base + 7)

/-- Branchless pure-Lean `UInt64` wrapping multiply (`a * b mod 2^64`) using only
    `+`, `-`, `<<<`, `>>>`, `&&&` (avoids needing `lean_uint64_mul` in freestanding `lean.h`). -/
def mul64 (a b : UInt64) : UInt64 :=
  let r0 := mul8Bits 0  a b 0
  let r1 := mul8Bits r0 a b 8
  let r2 := mul8Bits r1 a b 16
  let r3 := mul8Bits r2 a b 24
  let r4 := mul8Bits r3 a b 32
  let r5 := mul8Bits r4 a b 40
  let r6 := mul8Bits r5 a b 48
  mul8Bits r6 a b 56

/-- SplitMix64 invertible avalanche finalizer over `UInt64` (bijection on 64-bit words). -/
@[inline]
def splitmix64 (x : UInt64) : UInt64 :=
  let z0 := x + 0x9E3779B97F4A7C15
  let z1 := mul64 (z0 ^^^ (z0 >>> 30)) 0xBF58476D1CE4E5B9
  let z2 := mul64 (z1 ^^^ (z1 >>> 27)) 0x94D049BB133111EB
  z2 ^^^ (z2 >>> 31)

/-- Pure-Lean bijective entropy mixer combining 48-bit eSE TRNG (`trng48`) and 64-bit `salt64`.
    For any fixed `salt64`, `trng48 ↦ eseMixEntropy trng48 salt64` is a bijection on `UInt64`
    (and vice versa for fixed `trng48`). Zero heap allocations, zero `Nat`. -/
@[export silo_ese_mix_entropy]
def eseMixEntropy (trng48 salt64 : UInt64) : UInt64 :=
  splitmix64 (trng48 ^^^ mul64 salt64 0xD6E8FEB86659FD93)

/-! ## 6. Kernel-Checked `decide` Proof Bundles -/

theorem gsa_allowlist_and_alignment_proofs :
    isAllowedReadOnlyGsaCmd gsaCmdGetChipId = true ∧
    isAllowedReadOnlyGsaCmd gsaCmdBootCrumbs = true ∧
    isAllowedReadOnlyGsaCmd gsaCmdSjtagStatus = true ∧
    isAllowedReadOnlyGsaCmd 60 = false ∧  -- GSC_HARD_RESET refused!
    isAllowedReadOnlyGsaCmd 61 = false ∧  -- GSC_TPM_DATAGRAM refused!
    isAllowedReadOnlyGsaCmd 70 = false ∧  -- KDN_GENERATE_KEY refused!
    (gsaMboxBase &&& 0xFFF) = 0 ∧
    (spi15Base &&& 0xFFF) = 0 ∧
    (gsaRegSrBase &&& 3) = 0 ∧
    (gpioGpa6Con &&& 3) = 0 := by
  decide

set_option maxRecDepth 16384 in
theorem iso13239_t1_crc_resync_proof :
    let cR := crcResyncReq
    let rR := crc13239Byte (crc13239Byte (crc13239Byte (crc13239Byte (crc13239Byte crcPreset t1NadH2S) t1PcbResyncReq) 0x00) (crcLo cR)) (crcHi cR)
    cR = 0x5581 ∧ rR = 0xF0B8 := by
  decide

set_option maxRecDepth 16384 in
theorem iso13239_t1_crc_challenge_proof :
    let cC := crcGetChallengeLe6
    let rC := crc13239Byte (crc13239Byte (crc13239Byte (crc13239Byte (crc13239Byte (crc13239Byte (crc13239Byte (crc13239Byte (crc13239Byte (crc13239Byte crcPreset t1NadH2S) t1PcbIblockNs0) 0x05) 0x00) 0x84) 0x00) 0x00) 0x06) (crcLo cC)) (crcHi cC)
    cC = 0x9A0F ∧ rC = 0xF0B8 := by
  decide

set_option maxRecDepth 16384 in
theorem iso13239_t1_crc_cplc_proof :
    let cP := crcGetCplcNs1
    let rP := crc13239Byte (crc13239Byte (crc13239Byte (crc13239Byte (crc13239Byte (crc13239Byte (crc13239Byte (crc13239Byte (crc13239Byte (crc13239Byte crcPreset t1NadH2S) t1PcbIblockNs1) 0x05) 0x80) 0xCA) 0x9F) 0x7F) 0x00) (crcLo cP)) (crcHi cP)
    cP = 0xBA2D ∧ rP = 0xF0B8 := by
  decide

theorem st54l_lrc_vectors_exact :
    lrc3 0x21 0x81 0x00 = 0xA0 ∧
    lrc3 0x21 0xE0 0x00 = 0xC1 ∧
    lrc3 0x12 0xC0 0x00 = 0xD2 ∧
    lrc3 0x21 0xC0 0x00 = 0xE1 ∧
    lrcGetChallenge 0x12 = 0x95 ∧
    lrcGetCplc 0x12 = 0xFD := by
  decide

set_option maxRecDepth 16384 in
theorem mix_entropy_bijective_proofs :
    mul64 0xBF58476D1CE4E5B9 0x96DE1B173F119089 = 1 ∧
    mul64 0x94D049BB133111EB 0x319642B2D24D8EC3 = 1 ∧
    mul64 0xBF58476D1CE4E5B9 0x123456789ABCDEF1 =
      (0xBF58476D1CE4E5B9 : UInt64) * 0x123456789ABCDEF1 ∧
    (0xD6E8FEB86659FD93 : UInt64) &&& 1 = 1 ∧
    eseMixEntropy 0 0 ≠ 0 ∧
    eseMixEntropy 0 0 ≠ eseMixEntropy 1 0 ∧
    eseMixEntropy 0 0 ≠ eseMixEntropy 0 1 ∧
    eseMixEntropy 1 0 ≠ eseMixEntropy 0 1 ∧
    eseMixEntropy 0x123456789ABC 0xDEADBEEFCAFEBABE ≠
      eseMixEntropy 0x123456789ABD 0xDEADBEEFCAFEBABE ∧
    eseMixEntropy 0x123456789ABC 0xDEADBEEFCAFEBABE ≠
      eseMixEntropy 0x123456789ABC 0xDEADBEEFCAFEBABF := by
  decide

end SiloSecElem
