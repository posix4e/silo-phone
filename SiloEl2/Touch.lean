import SiloEl2.Hal
import SiloEl2.Console

/-! Pure Lean 4 Pixel 10a (`stallion`) FocalTech `FT3683U` Touch + Exynos ACPM Power-On Driver.

- Owns `Hal.SpiTouchBus` (`@*`) covering SPI20 (`0x111D0000`) and GPIO reset/INT lines.
- Powers on `S2MPG14 LDO4M` (3.3 V) & `LDO25M` (1.8 V) via ACPM mailbox (`0x15110000`) +
  APM SRAM (`0x15700000`) and ungates `CMU_HSI0 USI2_HSI0` clocks on real hardware.
- Includes Kermit CRC-16 + `FT3683U` frame decoding with `by decide` proofs and
  `ln_uk_ui_ring` (`sharedBase + 0x1000`) SPSC event pushing.
-/

namespace SiloEl2

namespace Touch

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
def gpioGpn0Con    : UInt64 := 0x15060000 -- TS1_INT_L   = GPN0[0]
def gpioGpn0Dat    : UInt64 := 0x15060004

def stallionWidth  : UInt64 := 1080
def stallionHeight : UInt64 := 2424

def ftsReadCmdCrc  : UInt64 := 0xA0
def ftsReadCmdRaw  : UInt64 := 0x80
def ftsCmdTouch    : UInt64 := 0x01
def ftsRegChipIdH  : UInt64 := 0xA3
def ftsRegChipIdL  : UInt64 := 0x9F
def ftsRegFwMajor  : UInt64 := 0xA6

def uiRingOff      : UInt64 := 0x1000
def uiRingCap      : UInt32 := 32
def uiEvTap        : UInt32 := 1
def uiEvScroll     : UInt32 := 2

def mkStallionTouchBus (_ : Unit := ()) : @* Hal.SpiTouchBus :=
  Hal.mkSpiTouchBus spi20Base gpioGpp1Con gpioGpp1Dat gpioGpn0Con gpioGpn0Dat

/-! ## 1. ACPM Mailbox + S2MPG14 + CMU_HSI0 Constants & Formal Proofs -/

def acpmMboxBase       : UInt64 := 0x15110000
def mboxApIntcr        : UInt64 := 0x0024
def mboxApIntmr        : UInt64 := 0x0028
def mboxApIntsr        : UInt64 := 0x002C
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

def acpmMfdIpcChannel  : UInt64 := 2
def mfdFuncRead        : UInt64 := 0
def mfdFuncUpdate      : UInt64 := 2
def s2mpg14SpeedyCh    : UInt64 := 0
def s2mpg14TypePm      : UInt64 := 0x01
def s2mpg14RegL4mCtrl  : UInt64 := 0x2E
def s2mpg14RegL25mCtrl : UInt64 := 0x43
def s2mpg14VselMask    : UInt64 := 0x3F
def s2mpg14EnableMask  : UInt64 := 0x80
def s2mpg14L4mVsel3v3  : UInt64 := 0x3C
def s2mpg14L25mVsel1v8 : UInt64 := 0x2C

def cmuHsi0MuxUsi2     : UInt64 := 0x1100101C
def cmuHsi0DivUsi2     : UInt64 := 0x1100181C
def cmuHsi0GatRstUsi2  : UInt64 := 0x110020BC
def cmuHsi0GatIpUsi2   : UInt64 := 0x110020FC
def cmuHsi0GatPcUsi2   : UInt64 := 0x11002100
def cmuHsi0GatUsi2     : UInt64 := 0x11002120
def cmuHsi0QchUsi2     : UInt64 := 0x110030CC
def sysregHsi0Usi2     : UInt64 := 0x1102101C
def spi20UsiCon        : UInt64 := 0x111D00C4

private def errTag     : UInt64 := 0xDEAD000000000000

def packMfdCmd0 (seqNum pmicCh slaveType reg : UInt64) : UInt64 :=
  ((seqNum &&& 0x3F) <<< 16) ||| ((pmicCh &&& 0x0F) <<< 12) |||
  ((slaveType &&& 0x0F) <<< 8) ||| (reg &&& 0xFF)

def packMfdUpdateCmd1 (val mask : UInt64) : UInt64 :=
  mfdFuncUpdate ||| ((val &&& 0xFF) <<< 8) ||| ((mask &&& 0xFF) <<< 16)

@[inline] def unpackMfdDest (respCmd1 : UInt64) : UInt64 := (respCmd1 >>> 8) &&& 0xFF
@[inline] def unpackMfdRet (respCmd1 : UInt64) : UInt64 := (respCmd1 >>> 24) &&& 0xFF

theorem packMfdCmd0_ldo4m :
    packMfdCmd0 1 s2mpg14SpeedyCh s2mpg14TypePm s2mpg14RegL4mCtrl = 0x0001012E := by
  decide

theorem packMfdUpdateCmd1_ldo4m :
    packMfdUpdateCmd1 s2mpg14L4mVsel3v3 s2mpg14VselMask = 0x003F3C02 := by
  decide

/-! ## 2. Pure Kermit CRC-16 & `FT3683U` Touch Frame Decoder + Proofs -/

private def crcKermitStep (c : UInt64) : UInt64 :=
  (if (c &&& 1) != 0 then (c >>> 1) ^^^ 0x8408 else (c >>> 1)) &&& 0xFFFF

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
  if flag == 0 || flag == 2 then 1
  else if flag == 1 then 2
  else 0

/-- Decodes primary touch slot from an `FT3683U` `0x01` frame -> `(st <<< 32) | (y <<< 16) | x`. -/
def decodeFocalFrame (b1 b3 b4 b5 b6 b7 b8 : UInt64) : UInt64 :=
  let etype := (b1 >>> 4) &&& 0x0F
  let evNum := b1 &&& 0x0F
  if evNum > 10 then 0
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
  else 0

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
    decodeFocalFrame 0x20 0x00 0x00 0x00 0x00 0x00 0x00 = ((3 : UInt64) <<< 32) := by
  decide

/-! ## 3. ACPM Power-On & USI2 Clock/Pinmux Bring-Up -/

private partial def mboxSpinDelay (iters : UInt32) : BaseIO Unit := do
  if iters == 0 then return ()
  let _ ← Hal.rd32 (acpmMboxBase + mboxApIntsr)
  mboxSpinDelay (iters - 1)

private def isValidSramAddr (addr : UInt64) : Bool :=
  addr >= acpmSramNsStart && addr <= acpmSramNsEnd && (addr &&& 3) == 0

private partial def addStride (acc elemSize : UInt64) (idx : UInt32) : UInt64 :=
  if idx == 0 then acc else addStride (acc + elemSize) elemSize (idx - 1)

private def ringNext (idx qLen : UInt64) : UInt64 :=
  let nxt := idx + 1
  if nxt < qLen then nxt else 0

private partial def scanChannels (descAddr targetCh : UInt64) (rem : UInt32) : BaseIO UInt64 := do
  if rem == 0 then return 0
  if !(isValidSramAddr descAddr) || !(isValidSramAddr (descAddr + chOffQElemSize)) then return 0
  let id32 ← Hal.rd32 (descAddr + chOffId)
  if id32.toUInt64 == targetCh then return descAddr
  scanChannels (descAddr + ipcChStride) targetCh (rem - 1)

private def findIpcChannelDesc (targetCh : UInt64) : BaseIO UInt64 := do
  let initdataAddr := acpmSramBase + acpmInitdataOff
  let chArrayOff := (← Hal.rd32 (initdataAddr + fwOffIpcChannels)).toUInt64
  let ipcApMax   := (← Hal.rd32 (initdataAddr + fwOffIpcApMax)).toUInt64
  if ipcApMax == 0 || ipcApMax > 32 then return 0
  let firstDesc := acpmSramBase + chArrayOff
  if !(isValidSramAddr firstDesc) then return 0
  scanChannels firstDesc targetCh ipcApMax.toUInt32

private partial def waitTxReady (txFrontAddr txRearAddr rxFrontAddr qLen : UInt64) (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let txf := (← Hal.rd32 txFrontAddr).toUInt64
  let txr := (← Hal.rd32 txRearAddr).toUInt64
  let rxf := (← Hal.rd32 rxFrontAddr).toUInt64
  if txf < qLen && txr < qLen && rxf < qLen then
    let nxt1 := ringNext txf qLen
    let nxt2 := ringNext nxt1 qLen
    if nxt1 != txr && nxt2 != rxf then return 1
  waitTxReady txFrontAddr txRearAddr rxFrontAddr qLen (fuel - 1)

private partial def drainRxMatch
    (chMask rxBaseAddr rxRearAddr rxFrontAddr qLen qElemSize seqNum : UInt64)
    (curRear rxFront : UInt64) (bound : UInt32) : BaseIO UInt64 := do
  if bound == 0 || curRear == rxFront then return 0
  let slot := addStride rxBaseAddr qElemSize curRear.toUInt32
  if !(isValidSramAddr slot) || !(isValidSramAddr (slot + 0x04)) then return 0
  let r0 := (← Hal.rd32 (slot + 0x00)).toUInt64
  let r1 := (← Hal.rd32 (slot + 0x04)).toUInt64
  let nextRear := ringNext curRear qLen
  Hal.wr32 rxRearAddr nextRear.toUInt32
  Hal.wr32 (acpmMboxBase + mboxApIntcr) chMask.toUInt32
  if ((r0 >>> 16) &&& 0x3F) == seqNum then
    return ((1 : UInt64) <<< 32) ||| r1
  drainRxMatch chMask rxBaseAddr rxRearAddr rxFrontAddr qLen qElemSize seqNum nextRear rxFront (bound - 1)

private partial def pollRxResponse
    (chMask rxBaseAddr rxRearAddr rxFrontAddr qLen qElemSize seqNum : UInt64)
    (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let rxFront := (← Hal.rd32 rxFrontAddr).toUInt64
  let rxRear  := (← Hal.rd32 rxRearAddr).toUInt64
  if rxFront < qLen && rxRear < qLen && rxRear != rxFront then
    let res ← drainRxMatch chMask rxBaseAddr rxRearAddr rxFrontAddr qLen qElemSize seqNum rxRear rxFront qLen.toUInt32
    if (res >>> 32) == 1 then return res
  pollRxResponse chMask rxBaseAddr rxRearAddr rxFrontAddr qLen qElemSize seqNum (fuel - 1)

private def acpmIpcTransact (chId cmd0 cmd1 cmd2 cmd3 : UInt64) : BaseIO UInt64 := do
  if chId >= 16 then return errTag ||| 0x00010000
  let desc ← findIpcChannelDesc chId
  if desc == 0 then return errTag ||| 0x00020000
  let txRearAddr  := acpmSramBase + (← Hal.rd32 (desc + chOffTxRear)).toUInt64
  let txFrontAddr := acpmSramBase + (← Hal.rd32 (desc + chOffTxFront)).toUInt64
  let txBaseAddr  := acpmSramBase + (← Hal.rd32 (desc + chOffTxBase)).toUInt64
  let rxRearAddr  := acpmSramBase + (← Hal.rd32 (desc + chOffRxRear)).toUInt64
  let rxFrontAddr := acpmSramBase + (← Hal.rd32 (desc + chOffRxFront)).toUInt64
  let rxBaseAddr  := acpmSramBase + (← Hal.rd32 (desc + chOffRxBase)).toUInt64
  let qLen        := (← Hal.rd32 (desc + chOffQLen)).toUInt64
  let qElemSize   := (← Hal.rd32 (desc + chOffQElemSize)).toUInt64
  if !(isValidSramAddr txRearAddr) || !(isValidSramAddr txFrontAddr) || !(isValidSramAddr txBaseAddr) ||
     !(isValidSramAddr rxRearAddr) || !(isValidSramAddr rxFrontAddr) || !(isValidSramAddr rxBaseAddr) ||
     qLen < 3 || qLen > 64 || qElemSize < 16 || qElemSize > 64 || (qElemSize &&& 3) != 0 then
    return errTag ||| 0x00030000
  let chMask : UInt64 := (1 : UInt64) <<< chId
  let mr ← Hal.rd32 (acpmMboxBase + mboxApIntmr)
  Hal.wr32 (acpmMboxBase + mboxApIntmr) (mr ||| chMask.toUInt32)
  let staleRxFront := (← Hal.rd32 rxFrontAddr).toUInt64
  if staleRxFront < qLen then
    Hal.wr32 rxRearAddr staleRxFront.toUInt32
  Hal.wr32 (acpmMboxBase + mboxApIntcr) chMask.toUInt32
  let txOk ← waitTxReady txFrontAddr txRearAddr rxFrontAddr qLen 100000
  if txOk == 0 then return errTag ||| 0x00040000
  let txFront := (← Hal.rd32 txFrontAddr).toUInt64
  let nextTx  := ringNext txFront qLen
  let txSlot  := addStride txBaseAddr qElemSize txFront.toUInt32
  if !(isValidSramAddr txSlot) || !(isValidSramAddr (txSlot + 0x0C)) then
    return errTag ||| 0x00050000
  let seqNum   : UInt64 := (txFront &&& 0x1F) + 1
  let cmd0Wire : UInt64 := (cmd0 &&& (0xFFC0FFFF : UInt64)) ||| (seqNum <<< 16)
  Hal.wr32 (txSlot + 0x00) cmd0Wire.toUInt32
  Hal.wr32 (txSlot + 0x04) cmd1.toUInt32
  Hal.wr32 (txSlot + 0x08) cmd2.toUInt32
  Hal.wr32 (txSlot + 0x0C) cmd3.toUInt32
  Hal.dmb
  Hal.wr32 txFrontAddr nextTx.toUInt32
  Hal.wr32 (acpmMboxBase + mboxApmIntgr) chMask.toUInt32
  let resp ← pollRxResponse chMask rxBaseAddr rxRearAddr rxFrontAddr qLen qElemSize seqNum 400000
  if (resp >>> 32) == 1 then return resp
  return errTag ||| 0x00060000 ||| (seqNum &&& 0x3F)

def acpmMfdRead (pmicCh slaveType reg : UInt64) : BaseIO UInt64 := do
  let cmd0 := packMfdCmd0 0 pmicCh slaveType reg
  let resp ← acpmIpcTransact acpmMfdIpcChannel cmd0 mfdFuncRead 0 0
  if (resp >>> 32) != 1 then return resp
  let r1 := resp &&& 0xFFFFFFFF
  let ret := unpackMfdRet r1
  if ret != 0 then return errTag ||| 0x00070000 ||| ret
  return ((1 : UInt64) <<< 32) ||| unpackMfdDest r1

def acpmMfdUpdate (pmicCh slaveType reg val mask : UInt64) : BaseIO UInt64 := do
  let cmd0 := packMfdCmd0 0 pmicCh slaveType reg
  let cmd1 := packMfdUpdateCmd1 val mask
  let resp ← acpmIpcTransact acpmMfdIpcChannel cmd0 cmd1 0 0
  if (resp >>> 32) != 1 then return resp
  let ret := unpackMfdRet (resp &&& 0xFFFFFFFF)
  if ret != 0 then return errTag ||| 0x00090000 ||| ret
  return 0

private partial def waitCmuNotBusy (regAddr : UInt64) (fuel : UInt32) : BaseIO Unit := do
  if fuel == 0 then return ()
  let v ← Hal.rd32 regAddr
  if (v &&& 0x00010000) == 0 then return ()
  waitCmuNotBusy regAddr (fuel - 1)

private def cmuUngate (regAddr : UInt64) : BaseIO Unit := do
  let v ← Hal.rd32 regAddr
  Hal.wr32 regAddr ((v &&& 0xEFFFFFFF) ||| 0x00200000)

private def enableHsi0Usi2Clks : BaseIO Unit := do
  let mux0 ← Hal.rd32 cmuHsi0MuxUsi2
  Hal.wr32 cmuHsi0MuxUsi2 ((mux0 &&& 0xEFFFFFFE) ||| 0x00000001)
  waitCmuNotBusy cmuHsi0MuxUsi2 10000
  cmuUngate cmuHsi0GatUsi2
  let div0 ← Hal.rd32 cmuHsi0DivUsi2
  Hal.wr32 cmuHsi0DivUsi2 (div0 &&& 0xEFFFFFF0)
  waitCmuNotBusy cmuHsi0DivUsi2 10000
  cmuUngate cmuHsi0GatRstUsi2
  cmuUngate cmuHsi0GatIpUsi2
  cmuUngate cmuHsi0GatPcUsi2
  let qch0 ← Hal.rd32 cmuHsi0QchUsi2
  Hal.wr32 cmuHsi0QchUsi2 ((qch0 &&& 0xFFFFFFFC) ||| 0x00000002)

private def configureUsi2SpiMux : BaseIO Unit := do
  let cur ← Hal.rd32 sysregHsi0Usi2
  let base := cur &&& 0xFFFFFFF8
  Hal.wr32 sysregHsi0Usi2 (base ||| 0x4)
  Hal.wr32 spi20UsiCon 0
  Hal.wr32 sysregHsi0Usi2 (base ||| 0x2)

def acpmPowerOnTouch (isQemuVirt : Bool) (bus : @& Hal.SpiTouchBus) : BaseIO UInt64 := do
  if isQemuVirt then return 0x00AC00BC
  let con ← Hal.rd32 bus.resetConPa
  Hal.wr32 bus.resetConPa ((con &&& 0xFFFFFF0F) ||| 0x00000010)
  let dat0 ← Hal.rd32 bus.resetDatPa
  Hal.wr32 bus.resetDatPa (dat0 &&& 0xFFFFFFFD)

  let e1 ← acpmMfdUpdate s2mpg14SpeedyCh s2mpg14TypePm s2mpg14RegL4mCtrl s2mpg14L4mVsel3v3 s2mpg14VselMask
  if e1 != 0 then return errTag ||| 0x00110000 ||| (e1 &&& 0xFFFF)
  let e2 ← acpmMfdUpdate s2mpg14SpeedyCh s2mpg14TypePm s2mpg14RegL4mCtrl s2mpg14EnableMask s2mpg14EnableMask
  if e2 != 0 then return errTag ||| 0x00120000 ||| (e2 &&& 0xFFFF)
  mboxSpinDelay 40000

  let e3 ← acpmMfdUpdate s2mpg14SpeedyCh s2mpg14TypePm s2mpg14RegL25mCtrl s2mpg14L25mVsel1v8 s2mpg14VselMask
  if e3 != 0 then return errTag ||| 0x00130000 ||| (e3 &&& 0xFFFF)
  let e4 ← acpmMfdUpdate s2mpg14SpeedyCh s2mpg14TypePm s2mpg14RegL25mCtrl s2mpg14EnableMask s2mpg14EnableMask
  if e4 != 0 then return errTag ||| 0x00140000 ||| (e4 &&& 0xFFFF)
  mboxSpinDelay 40000

  let r4 ← acpmMfdRead s2mpg14SpeedyCh s2mpg14TypePm s2mpg14RegL4mCtrl
  if (r4 >>> 32) != 1 then return errTag ||| 0x00150000 ||| (r4 &&& 0xFFFF)
  let r25 ← acpmMfdRead s2mpg14SpeedyCh s2mpg14TypePm s2mpg14RegL25mCtrl
  if (r25 >>> 32) != 1 then return errTag ||| 0x00160000 ||| (r25 &&& 0xFFFF)

  enableHsi0Usi2Clks
  configureUsi2SpiMux
  Hal.delayMs 5
  let dat1 ← Hal.rd32 bus.resetDatPa
  Hal.wr32 bus.resetDatPa (dat1 ||| 0x00000002)
  Hal.delayMs 60
  return ((r25 &&& 0xFF) <<< 16) ||| (r4 &&& 0xFF)

/-! ## 4. Polled Exynos SPI20 Master & `FT3683U` Wire Protocol -/

private partial def spinDelay (spiBase : UInt64) (iters : UInt32) : BaseIO Unit := do
  if iters == 0 then return ()
  let _ ← Hal.rd32 (spiBase + regStatus)
  spinDelay spiBase (iters - 1)

private partial def waitTxFifoEmpty (spiBase : UInt64) (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let st ← Hal.rd32 (spiBase + regStatus)
  if ((st.toUInt64 >>> 6) &&& 0x7F) == 0 then return 1
  waitTxFifoEmpty spiBase (fuel - 1)

private partial def drainRxFifo (spiBase : UInt64) (fuel : UInt32) : BaseIO Unit := do
  if fuel == 0 then return ()
  let st ← Hal.rd32 (spiBase + regStatus)
  if ((st.toUInt64 >>> 15) &&& 0x7F) == 0 then return ()
  let _ ← Hal.rd32 (spiBase + regRxData)
  drainRxFifo spiBase (fuel - 1)

private partial def waitRxFifoAtLeast (spiBase : UInt64) (needed : UInt64) (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let st ← Hal.rd32 (spiBase + regStatus)
  if ((st.toUInt64 >>> 15) &&& 0x7F) >= needed then return 1
  waitRxFifoAtLeast spiBase needed (fuel - 1)

private def spiFlushFifo (spiBase : UInt64) : BaseIO Unit := do
  let ch0 ← Hal.rd32 (spiBase + regChCfg)
  Hal.wr32 (spiBase + regChCfg) (ch0 &&& 0xFFFFFFFC)
  Hal.wr32 (spiBase + regPacketCnt) 0
  let ch1 ← Hal.rd32 (spiBase + regChCfg)
  Hal.wr32 (spiBase + regChCfg) ((ch1 ||| 0x00000020) &&& 0xFFFFFFBF)
  let _ ← waitTxFifoEmpty spiBase 10000
  drainRxFifo spiBase 128
  let ch2 ← Hal.rd32 (spiBase + regChCfg)
  Hal.wr32 (spiBase + regChCfg) (ch2 &&& 0xFFFFFFDF)
  let m0 ← Hal.rd32 (spiBase + regModeCfg)
  Hal.wr32 (spiBase + regModeCfg) (m0 &&& 0xFFFFFFF9)

private def spiInit (bus : @& Hal.SpiTouchBus) : BaseIO Unit := do
  let s := bus.spiBase
  Hal.wr32 (s + regUsiCon) 0
  Hal.wr32 (s + regSlaveSel) 0x00000001
  Hal.wr32 (s + regIntEn) 0
  Hal.wr32 (s + regPacketCnt) 0
  Hal.wr32 (s + regPendingClr) 0x0000001F
  Hal.wr32 (s + regPendingClr) 0
  Hal.wr32 (s + regChCfg) 0x00000000
  Hal.wr32 (s + regSwapCfg) 0x00000000
  Hal.wr32 (s + regFbClk) 0x00000000
  Hal.wr32 (s + regModeCfg) 0x1FF80000
  spiFlushFifo s

private def spiXferByte (spiBase tx : UInt64) : BaseIO UInt64 := do
  Hal.wr32 (spiBase + regChCfg) 0x00000000
  Hal.wr32 (spiBase + regPacketCnt) 0x00000000
  Hal.wr32 (spiBase + regPacketCnt) 0x00000001
  Hal.wr32 (spiBase + regPacketCnt) 0x00010001
  Hal.wr32 (spiBase + regTxData) (tx &&& 0xFF).toUInt32
  Hal.wr32 (spiBase + regChCfg) 0x00000003
  let ok ← waitRxFifoAtLeast spiBase 1 4000
  if ok == 1 then
    let rx ← Hal.rd32 (spiBase + regRxData)
    Hal.wr32 (spiBase + regChCfg) 0x00000000
    Hal.wr32 (spiBase + regPacketCnt) 0x00000000
    return ((1 : UInt64) <<< 8) ||| (rx.toUInt64 &&& 0xFF)
  else
    Hal.wr32 (spiBase + regChCfg) 0x00000000
    Hal.wr32 (spiBase + regPacketCnt) 0x00000000
    spiFlushFifo spiBase
    return 0

private def ftsReadReg1 (spiBase addr useCrc : UInt64) : BaseIO UInt64 := do
  let ctrl := if useCrc != 0 then ftsReadCmdCrc else ftsReadCmdRaw
  Hal.wr32 (spiBase + regSlaveSel) 0
  spinDelay spiBase 64
  let _ ← spiXferByte spiBase addr
  let _ ← spiXferByte spiBase ctrl
  let _ ← spiXferByte spiBase 0x00
  let r3 ← spiXferByte spiBase 0x01
  let _ ← spiXferByte spiBase 0x00
  let _ ← spiXferByte spiBase 0x00
  let _ ← spiXferByte spiBase 0x00
  let rd0 ← spiXferByte spiBase 0x00
  let d0 := rd0 &&& 0xFF
  let rx3 := r3 &&& 0xFF
  let okCrc : UInt64 ←
    if useCrc != 0 then do
      let rcLo ← spiXferByte spiBase 0x00
      let rcHi ← spiXferByte spiBase 0x00
      let cRead := ((rcHi &&& 0xFF) <<< 8) ||| (rcLo &&& 0xFF)
      if (rcLo >>> 8) == 1 && (rcHi >>> 8) == 1 && cRead == crcKermitByte 0xFFFF d0 then pure 1 else pure 0
    else pure 1
  Hal.wr32 (spiBase + regSlaveSel) 1
  spinDelay spiBase 1500
  let xferOk : UInt64 := if (r3 >>> 8) == 1 && (rd0 >>> 8) == 1 && (rx3 &&& 0xA0) == 0 && okCrc == 1 then 1 else 0
  return (xferOk <<< 32) ||| (rx3 <<< 16) ||| d0

private def tryProbeIds (spiBase useCrc : UInt64) : BaseIO UInt64 := do
  let rh ← ftsReadReg1 spiBase ftsRegChipIdH useCrc
  let rl ← ftsReadReg1 spiBase ftsRegChipIdL useCrc
  let okH := rh >>> 32
  let okL := rl >>> 32
  let rx3 := (rh >>> 16) &&& 0xFF
  let idH := rh &&& 0xFF
  let idL := rl &&& 0xFF
  if okH == 1 && okL == 1 && idH != 0 && idH != 0xFF && idL != 0 && idL != 0xFF then
    let rf ← ftsReadReg1 spiBase ftsRegFwMajor useCrc
    let fwVer := if (rf >>> 32) == 1 then (rf &&& 0xFF) else 0
    let crcMode : UInt64 := if useCrc != 0 then 1 else 2
    return ((1 : UInt64) <<< 48) ||| (crcMode <<< 40) ||| (fwVer <<< 16) ||| (idH <<< 8) ||| idL
  return (rx3 <<< 32) ||| (idH <<< 8) ||| idL

private partial def pollProbeLoop (spiBase : UInt64) (triesLeft : UInt32) : BaseIO UInt64 := do
  if triesLeft == 0 then return 0
  let pCrc ← tryProbeIds spiBase 1
  if (pCrc >>> 48) == 1 then return pCrc
  if ((pCrc >>> 32) &&& 0xA0) == 0 then
    let pRaw ← tryProbeIds spiBase 0
    if (pRaw >>> 48) == 1 then return pRaw
  if triesLeft == 1 then return pCrc
  Hal.delayMs 10
  pollProbeLoop spiBase (triesLeft - 1)

def focalInit (isQemuVirt : Bool) (bus : @& Hal.SpiTouchBus) : BaseIO UInt64 := do
  if isQemuVirt then return ((1 : UInt64) <<< 48) ||| ((1 : UInt64) <<< 40) ||| 0x3683
  let gpnCon ← Hal.rd32 bus.intConPa
  Hal.wr32 bus.intConPa (gpnCon &&& 0xFFFFFFF0)
  spiInit bus
  let r1 ← pollProbeLoop bus.spiBase 15
  if (r1 >>> 48) == 1 then return r1
  let con ← Hal.rd32 bus.resetConPa
  Hal.wr32 bus.resetConPa ((con &&& 0xFFFFFF0F) ||| 0x00000010)
  let dat0 ← Hal.rd32 bus.resetDatPa
  Hal.wr32 bus.resetDatPa (dat0 &&& 0xFFFFFFFD)
  Hal.delayMs 2
  Hal.wr32 bus.resetDatPa (dat0 ||| 0x00000002)
  Hal.delayMs 150
  pollProbeLoop bus.spiBase 15

def focalPoll (isQemuVirt : Bool) (bus : @& Hal.SpiTouchBus) (crcMode : UInt64) : BaseIO UInt64 := do
  if isQemuVirt then return 0
  let spiBase := bus.spiBase
  let useCrc : UInt64 := if crcMode == 2 then 0 else 1
  let ctrl := if useCrc != 0 then ftsReadCmdCrc else ftsReadCmdRaw
  Hal.wr32 (spiBase + regSlaveSel) 0
  spinDelay spiBase 64
  let _ ← spiXferByte spiBase ftsCmdTouch
  let _ ← spiXferByte spiBase ctrl
  let _ ← spiXferByte spiBase 0x00
  let r3 ← spiXferByte spiBase 12
  let _ ← spiXferByte spiBase 0x00
  let _ ← spiXferByte spiBase 0x00
  let _ ← spiXferByte spiBase 0x00
  let _ ← spiXferByte spiBase 0x00
  let b1 := (← spiXferByte spiBase 0x00) &&& 0xFF
  let _ ← spiXferByte spiBase 0x00
  let b3 := (← spiXferByte spiBase 0x00) &&& 0xFF
  let b4 := (← spiXferByte spiBase 0x00) &&& 0xFF
  let b5 := (← spiXferByte spiBase 0x00) &&& 0xFF
  let b6 := (← spiXferByte spiBase 0x00) &&& 0xFF
  let b7 := (← spiXferByte spiBase 0x00) &&& 0xFF
  let b8 := (← spiXferByte spiBase 0x00) &&& 0xFF
  let _ ← spiXferByte spiBase 0x00
  let _ ← spiXferByte spiBase 0x00
  let _ ← spiXferByte spiBase 0x00
  -- Read trailing CRC bytes if enabled so slave framing completes cleanly
  if useCrc != 0 then
    let _ ← spiXferByte spiBase 0x00
    let _ ← spiXferByte spiBase 0x00
  Hal.wr32 (spiBase + regSlaveSel) 1
  spinDelay spiBase 1500
  let rx3 := r3 &&& 0xFF
  if (r3 >>> 8) == 1 && (rx3 &&& 0xA0) == 0 then
    return decodeFocalFrame b1 b3 b4 b5 b6 b7 b8
  return 0

/-! ## 5. `ln_uk_ui_ring` (`sharedBase + 0x1000`) SPSC Push -/

def pushUiRingEvent (sharedBase : UInt64) (evType x y : UInt32) : BaseIO Bool := do
  if sharedBase == 0 then return false
  let ring := sharedBase + uiRingOff
  let h ← Hal.rd32 ring
  Hal.dmb
  let t ← Hal.rd32 (ring + 4)
  if h - t >= uiRingCap then return false
  let slot := h % uiRingCap
  let evPa := ring + 16 + slot.toUInt64 * 16
  Hal.wr32 (evPa + 0) evType
  Hal.wr32 (evPa + 4) x
  Hal.wr32 (evPa + 8) y
  Hal.wr32 (evPa + 12) (h + 1)
  Hal.dmb
  Hal.wr32 ring (h + 1)
  Hal.dmb
  Hal.dcacheCivac ring 1024
  return true

/-! ## 6. Self-Test (QEMU & Hardware) -/

def selfTestTouch (sharedBase scratchBase : UInt64) : BaseIO Bool := do
  let crcOk := crcKermitByte 0xFFFF 0x56 == 0x3834
  let d1 := decodeFocalFrame 0x21 0x00 0x02 0x1C 0x04 0xB0 0x57
  let d2 := decodeFocalFrame 0x21 0x00 0x42 0x1C 0x04 0xB0 0x00
  let d3 := decodeFocalFrame 0x20 0x00 0x00 0x00 0x00 0x00 0x00
  let decOk :=
    d1 == (((1 : UInt64) <<< 32) ||| ((1200 : UInt64) <<< 16) ||| 540) &&
    d2 == (((2 : UInt64) <<< 32) ||| ((1200 : UInt64) <<< 16) ||| 540) &&
    d3 == ((3 : UInt64) <<< 32)

  -- Round-trip push into ln_uk_ui_ring (sharedBase + 0x1000) then reset indices cleanly
  let ring := sharedBase + uiRingOff
  Hal.wr32 ring 0
  Hal.wr32 (ring + 4) 0
  let pushed ← pushUiRingEvent sharedBase uiEvTap 540 1200
  let headAfter ← Hal.rd32 ring
  let evTypeRead ← Hal.rd32 (ring + 16)
  let evXRead ← Hal.rd32 (ring + 20)
  let evYRead ← Hal.rd32 (ring + 24)
  Hal.wr32 ring 0
  Hal.wr32 (ring + 4) 0
  let ringOk := pushed && headAfter == 1 && evTypeRead == uiEvTap && evXRead == 540 && evYRead == 1200

  let ok := crcOk && decOk && ringOk
  Console.puts scratchBase "QEMU Touch      : "
  if ok then Console.println scratchBase "PASS (FT3683U/CRC16/ui_ring)"
  else Console.println scratchBase "FAIL"
  return ok

end Touch

end SiloEl2
