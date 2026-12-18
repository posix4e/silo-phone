import SiloEl2.Hal
import SiloEl2.Console
import SiloEl2.Gicv3

/-! Pure Lean 4 Tensor G4 (`stallion` & `komodo`) GPIO Buttons, OLED Sleep/Wake,
    PSCI `SYSTEM_OFF`, and `MAX77779` Fuel Gauge / Charger / TCPC VBUS Driver. -/

namespace SiloEl2

namespace Power

-- GPIO_ALIVE (`pinctrl_0@154D0000`) button lines (verified on both komodo & stallion)
private def gpa4DatAddr : UInt64 := 0x154D0084
private def gpa6DatAddr : UInt64 := 0x154D00A4
private def gpa4PowerMask   : UInt32 := 0x00000001 -- gpa4-0 (KEY_POWER, active-low)
private def gpa4VolDownMask : UInt32 := 0x00000002 -- gpa4-1 (KEY_VOLUMEDOWN, active-low)
private def gpa6VolUpMask   : UInt32 := 0x00000004 -- gpa6-2 (KEY_VOLUMEUP, active-low)

def btnPower   : UInt64 := 1
def btnVolUp   : UInt64 := 2
def btnVolDown : UInt64 := 4

def psciSystemOffFid : UInt64 := 0x84000008

-- `hsi2c_6@0x108D0000` (always-on BLK_PERIC0, ABL active)
private def hsi2c6Base        : UInt64 := 0x108D0000
private def i2cRegCtl         : UInt64 := 0x0000
private def i2cRegFifoCtl     : UInt64 := 0x0004
private def i2cRegIntEn       : UInt64 := 0x0020
private def i2cRegIntStat     : UInt64 := 0x0024
private def i2cRegFifoStat    : UInt64 := 0x0030
private def i2cRegTxData      : UInt64 := 0x0034
private def i2cRegRxData      : UInt64 := 0x0038
private def i2cRegConf        : UInt64 := 0x0040
private def i2cRegAutoConf    : UInt64 := 0x0044
private def i2cRegTransStat   : UInt64 := 0x0050
private def i2cRegAddr        : UInt64 := 0x0070

private def addrTcpc : UInt64 := 0x25 -- max77759tcpc
private def addrFg   : UInt64 := 0x36 -- max77779fg
private def addrChg  : UInt64 := 0x69 -- max77779chrg

private def regFgRepSoc     : UInt64 := 0x07
private def regFgVCell      : UInt64 := 0x1A
private def regFgTemp       : UInt64 := 0x1B
private def regFgAvgCurrent : UInt64 := 0x1D
private def regChgDetails01 : UInt64 := 0xB8
private def regChgDetails02 : UInt64 := 0xB9
private def regTcpcPwrStat  : UInt64 := 0x1E

private def okBit : UInt64 := (1 : UInt64) <<< 63

structure ButtonState where
  prevMask        : UInt64 := 0
  pwrDownMs       : UInt64 := 0
  pwrHeldFired    : Bool   := false
  volDownMs       : UInt64 := 0
  volDownFired    : Bool   := false
  screenSleeping  : Bool   := false
  deriving Inhabited

structure ButtonActions where
  sleepToggle     : Bool := false
  powerOff        : Bool := false
  volUpPress      : Bool := false
  volDownFastboot : Bool := false

initialize btnStateRef    : IO.Ref ButtonState ← IO.mkRef {}
initialize batPctRef      : IO.Ref UInt32 ← IO.mkRef 255
initialize vcellMvRef     : IO.Ref UInt64 ← IO.mkRef 0
initialize currMaS16Ref   : IO.Ref UInt64 ← IO.mkRef 0
initialize tempDcS16Ref   : IO.Ref UInt64 ← IO.mkRef 0
initialize chgDtls01Ref   : IO.Ref UInt64 ← IO.mkRef 0
initialize chgDtls02Ref   : IO.Ref UInt64 ← IO.mkRef 0
initialize chargingRef    : IO.Ref Bool   ← IO.mkRef false
initialize vbusPresRef    : IO.Ref Bool   ← IO.mkRef true
initialize fgOnlineRef    : IO.Ref Bool   ← IO.mkRef false
initialize lastPollMsRef  : IO.Ref UInt64 ← IO.mkRef 0

/-- Pure active-low decoder for Pixel 10a (`stallion`) / 9 Pro XL (`komodo`) GPIO keys. -/
def decodeButtons (gpa4Dat gpa6Dat : UInt32) : UInt64 :=
  let bPower   : UInt64 := if (gpa4Dat &&& gpa4PowerMask) == 0 then btnPower else 0
  let bVolUp   : UInt64 := if (gpa6Dat &&& gpa6VolUpMask) == 0 then btnVolUp else 0
  let bVolDown : UInt64 := if (gpa4Dat &&& gpa4VolDownMask) == 0 then btnVolDown else 0
  bPower ||| bVolUp ||| bVolDown

def readButtons (isQemuVirt : Bool) : BaseIO UInt64 := do
  if isQemuVirt then return 0
  let p4 ← Hal.probeRd32 gpa4DatAddr
  let p6 ← Hal.probeRd32 gpa6DatAddr
  if p4 == 0xDEADFA17 || p6 == 0xDEADFA17 then return 0
  return decodeButtons p4 p6

/-- Pure GPIO debounce + short/long-press state machine (`>= 3000ms` Power => `SYSTEM_OFF`,
    short Power => OLED sleep/wake toggle, VolUp rising edge => tab cycle, VolDown `>= 150ms` => fastboot). -/
def stepButtonState (st : ButtonState) (curMask nowMs : UInt64) : ButtonState × ButtonActions :=
  let pwrNow  := (curMask &&& btnPower) != 0
  let pwrPrev := (st.prevMask &&& btnPower) != 0
  let upNow   := (curMask &&& btnVolUp) != 0
  let upPrev  := (st.prevMask &&& btnVolUp) != 0
  let dnNow   := (curMask &&& btnVolDown) != 0
  let dnPrev  := (st.prevMask &&& btnVolDown) != 0

  let (pwrDownMs', pwrHeldFired', doPowerOff, doSleepToggle, sleeping') :=
    if pwrNow && !pwrPrev then
      (nowMs, false, false, false, st.screenSleeping)
    else if pwrNow && pwrPrev then
      if !st.pwrHeldFired && nowMs >= st.pwrDownMs && nowMs - st.pwrDownMs >= 3000 then
        (st.pwrDownMs, true, true, false, st.screenSleeping)
      else
        (st.pwrDownMs, st.pwrHeldFired, false, false, st.screenSleeping)
    else if !pwrNow && pwrPrev then
      if !st.pwrHeldFired then
        (0, false, false, true, !st.screenSleeping)
      else
        (0, false, false, false, st.screenSleeping)
    else
      (0, false, false, false, st.screenSleeping)

  let volUpEdge := upNow && !upPrev
  let sleeping'' := if volUpEdge then false else sleeping'

  let (volDownMs', volDownFired', doFastboot) :=
    if dnNow && !dnPrev then
      (nowMs, false, false)
    else if dnNow && dnPrev then
      if !st.volDownFired && nowMs >= st.volDownMs && nowMs - st.volDownMs >= 150 then
        (st.volDownMs, true, true)
      else
        (st.volDownMs, st.volDownFired, false)
    else
      (0, false, false)

  let st' : ButtonState := {
    prevMask := curMask
    pwrDownMs := pwrDownMs'
    pwrHeldFired := pwrHeldFired'
    volDownMs := volDownMs'
    volDownFired := volDownFired'
    screenSleeping := sleeping''
  }
  let act : ButtonActions := {
    sleepToggle := doSleepToggle
    powerOff := doPowerOff
    volUpPress := volUpEdge
    volDownFastboot := doFastboot
  }
  (st', act)

def pollButtons (isQemuVirt : Bool) (nowMs : UInt64) : BaseIO ButtonActions := do
  if isQemuVirt then return {}
  let mask ← readButtons false
  let st ← btnStateRef.get
  let (st', act) := stepButtonState st mask nowMs
  btnStateRef.set st'
  return act

def isScreenSleeping : BaseIO Bool := do
  return (← btnStateRef.get).screenSleeping

def seedQemuSim : BaseIO Unit := do
  batPctRef.set 92
  chargingRef.set false
  fgOnlineRef.set true

def wakeScreen : BaseIO Bool := do
  let st ← btnStateRef.get
  if !st.screenSleeping then return false
  btnStateRef.set { st with screenSleeping := false }
  return true

def toggleSleep : BaseIO Bool := do
  let st ← btnStateRef.get
  let next := !st.screenSleeping
  btnStateRef.set { st with screenSleeping := next }
  return next

/-- Issues PSCI `SYSTEM_OFF` (`0x84000008`) via allowlisted SMC on hardware. -/
def psciSystemOff (isQemuVirt : Bool) : BaseIO Unit := do
  if isQemuVirt then return ()
  let _ ← Hal.smc4Allowlisted false psciSystemOffFid 0 0 0

/-- Enters low-power CPU idle using `CNTHP + WFI` when GICv3 is active, falling back
    to `CNTHCTL_EL2.EVNTEN + WFE` for `ms` milliseconds (zero busy-spin). -/
def idleSleepMs (_isQemuVirt : Bool) (ms : UInt64) : BaseIO Unit := do
  if ms == 0 then return ()
  let frq ← Hal.cntfrq
  let ticks := (frq * ms) / 1000
  if ticks > 0 then
    if ← Gicv3.isReady then
      Gicv3.sleepCnthpTicks ticks
    else
      Hal.idleWait ticks

/-- Interrupt-driven `CNTHP` timer sleep (ensures GICv3 is initialized first on primary core). -/
def waitTimerMs (isQemuVirt : Bool) (ms : UInt64) : BaseIO Unit := do
  if ms == 0 then return ()
  let ready ← if ← Gicv3.isReady then pure true else Gicv3.initPrimary isQemuVirt
  let frq ← Hal.cntfrq
  let ticks := (frq * ms) / 1000
  if ticks > 0 then
    if ready then
      Gicv3.sleepCnthpTicks ticks
    else
      Hal.idleWait ticks

/-! ## MAX77779 Telemetry Scaling (Exact Integer Math, Zero Floats) -/

def scaleVcellMv (raw16 : UInt64) : UInt64 :=
  let v := raw16 &&& 0xFFFF
  (v + (v <<< 2)) >>> 6

def scaleSocPct (raw16 : UInt64) : UInt64 :=
  let p := (raw16 &&& 0xFFFF) >>> 8
  if p > 100 then 100 else p

def scaleCurrMaSigned16 (raw16 : UInt64) : UInt64 :=
  let r := raw16 &&& 0xFFFF
  if (r &&& 0x8000) != 0 then
    let mag := (0x10000 - r) &&& 0xFFFF
    let ma  := (mag + (mag <<< 2)) >>> 4
    (0x10000 - (ma &&& 0xFFFF)) &&& 0xFFFF
  else
    ((r + (r <<< 2)) >>> 4) &&& 0xFFFF

def scaleTempDeciCSigned16 (raw16 : UInt64) : UInt64 :=
  let r := raw16 &&& 0xFFFF
  if (r &&& 0x8000) != 0 then
    let mag := (0x10000 - r) &&& 0xFFFF
    let dc  := ((mag <<< 3) + (mag <<< 1)) >>> 8
    (0x10000 - (dc &&& 0xFFFF)) &&& 0xFFFF
  else
    (((r <<< 3) + (r <<< 1)) >>> 8) &&& 0xFFFF

def isChargingFromRegs (currMaS16 chgDtls02 : UInt64) : Bool :=
  let chgIn := (chgDtls02 &&& 0x30) != 0 -- CHGIN_STS(5) | WCIN_STS(4)
  let posCurr := currMaS16 > 0 && (currMaS16 &&& 0x8000) == 0
  chgIn || posCurr

/-! ## Exynos `hsi2c_6@0x108D0000` Master Transfer (Non-Clobbering) -/

private partial def i2cPollTransDone (bus : UInt64) (fuel : UInt32) : BaseIO UInt32 := do
  if fuel == 0 then return 0
  let st ← Hal.rd32 (bus + i2cRegIntStat)
  if (st.toUInt64 &&& 0x0F80) != 0 then
    Hal.wr32 (bus + i2cRegIntStat) st
    return st
  i2cPollTransDone bus (fuel - 1)

private partial def i2cDrainRx (bus : UInt64) (fuel : UInt32) : BaseIO Unit := do
  if fuel == 0 then return ()
  let fs ← Hal.rd32 (bus + i2cRegFifoStat)
  if (fs.toUInt64 &&& ((1 : UInt64) <<< 24)) == 0 then
    let _ ← Hal.rd32 (bus + i2cRegRxData)
    i2cDrainRx bus (fuel - 1)

private partial def i2cPollRxByte (bus : UInt64) (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let fs ← Hal.rd32 (bus + i2cRegFifoStat)
  if (fs.toUInt64 &&& ((1 : UInt64) <<< 24)) == 0 then
    let b ← Hal.rd32 (bus + i2cRegRxData)
    return ((1 : UInt64) <<< 8) ||| (b.toUInt64 &&& 0xFF)
  i2cPollRxByte bus (fuel - 1)

private def hsi2c6ReadReg (isQemuVirt : Bool) (slaveAddr7 reg8 : UInt64) (read2Bytes : Bool) : BaseIO UInt64 := do
  if isQemuVirt then return 0
  if (← Hal.probeRd32 hsi2c6Base) == 0xDEADFA17 then return 0
  let st0 ← Hal.rd32 (hsi2c6Base + i2cRegIntStat)
  Hal.wr32 (hsi2c6Base + i2cRegIntStat) st0
  i2cDrainRx hsi2c6Base 32

  Hal.wr32 (hsi2c6Base + i2cRegAddr) ((slaveAddr7 &&& 0x7F) <<< 10).toUInt32
  Hal.wr32 (hsi2c6Base + i2cRegFifoCtl) 0x00010013
  let ctl0 ← Hal.rd32 (hsi2c6Base + i2cRegCtl)
  Hal.wr32 (hsi2c6Base + i2cRegCtl) ((ctl0.toUInt64 &&& 0xFFFFFF3F) ||| 0x00000089).toUInt32
  let conf0 ← Hal.rd32 (hsi2c6Base + i2cRegConf)
  Hal.wr32 (hsi2c6Base + i2cRegConf) (conf0.toUInt64 ||| 0x80000000).toUInt32
  Hal.wr32 (hsi2c6Base + i2cRegIntEn) 0x00000FC3
  Hal.wr32 (hsi2c6Base + i2cRegAutoConf) 0x80000001
  Hal.wr32 (hsi2c6Base + i2cRegTxData) (reg8 &&& 0xFF).toUInt32

  let stTx ← i2cPollTransDone hsi2c6Base 60000
  if (stTx.toUInt64 &&& 0x0080) == 0 then
    let ts ← Hal.rd32 (hsi2c6Base + i2cRegTransStat)
    Hal.wr32 (hsi2c6Base + i2cRegIntEn) 0
    return (0x10000000 : UInt64) ||| ((ts.toUInt64 &&& 0xFFFF) <<< 16) ||| (stTx.toUInt64 &&& 0xFFFF)

  Hal.wr32 (hsi2c6Base + i2cRegCtl) ((ctl0.toUInt64 &&& 0xFFFFFF3F) ||| 0x00000049).toUInt32
  let rxLen : UInt32 := if read2Bytes then 2 else 1
  Hal.wr32 (hsi2c6Base + i2cRegAutoConf) (0x80030000 ||| rxLen)

  let r0 ← i2cPollRxByte hsi2c6Base 60000
  let r1 : UInt64 ← if read2Bytes then i2cPollRxByte hsi2c6Base 60000 else pure ((1 : UInt64) <<< 8)
  let _ ← i2cPollTransDone hsi2c6Base 60000
  Hal.wr32 (hsi2c6Base + i2cRegIntEn) 0
  if (r0 >>> 8) == 1 && (r1 >>> 8) == 1 then
    let lo := r0 &&& 0xFF
    let hi := if read2Bytes then (r1 &&& 0xFF) else 0
    return okBit ||| (hi <<< 8) ||| lo
  else
    let ts ← Hal.rd32 (hsi2c6Base + i2cRegTransStat)
    return (0x20000000 : UInt64) ||| (ts.toUInt64 &&& 0xFFFF)

/-- Reads `MAX77759` TCPC `POWER_STATUS(0x1E)` bit 2 (`VBUS_PRES`). Returns `none` if I2C probe unavailable. -/
def readTcpcVbus (isQemuVirt : Bool) : BaseIO (Option Bool) := do
  if isQemuVirt then return none
  let r ← hsi2c6ReadReg false addrTcpc regTcpcPwrStat false
  if (r &&& okBit) == 0 then return none
  let pres := (r &&& 0x04) != 0
  vbusPresRef.set pres
  return some pres

/-- Polls `MAX77779` Fuel Gauge (`0x36`), Charger (`0x69`), and `MAX77759` TCPC (`0x25`).
    Throttled to every 5000 ms unless `force = true`. Returns `true` if UI-visible battery state changed. -/
def pollTelemetry (isQemuVirt : Bool) (nowMs : UInt64) (force : Bool := false) : BaseIO Bool := do
  if isQemuVirt then return false
  let prevMs ← lastPollMsRef.get
  if !force && prevMs != 0 && nowMs < prevMs + 5000 then return false
  lastPollMsRef.set nowMs

  let prevPct ← batPctRef.get
  let prevChg ← chargingRef.get

  let rSoc ← hsi2c6ReadReg false addrFg regFgRepSoc true
  let rVcl ← hsi2c6ReadReg false addrFg regFgVCell true
  let rCur ← hsi2c6ReadReg false addrFg regFgAvgCurrent true
  let rTmp ← hsi2c6ReadReg false addrFg regFgTemp true
  let rD01 ← hsi2c6ReadReg false addrChg regChgDetails01 false
  let rD02 ← hsi2c6ReadReg false addrChg regChgDetails02 false
  let _ ← readTcpcVbus false

  if (rSoc &&& okBit) != 0 then
    fgOnlineRef.set true
    batPctRef.set (scaleSocPct rSoc).toUInt32
  if (rVcl &&& okBit) != 0 then
    vcellMvRef.set (scaleVcellMv rVcl)
  if (rCur &&& okBit) != 0 then
    currMaS16Ref.set (scaleCurrMaSigned16 rCur)
  if (rTmp &&& okBit) != 0 then
    tempDcS16Ref.set (scaleTempDeciCSigned16 rTmp)
  if (rD01 &&& okBit) != 0 then
    chgDtls01Ref.set (rD01 &&& 0xFF)
  if (rD02 &&& okBit) != 0 then
    chgDtls02Ref.set (rD02 &&& 0xFF)

  let chg := isChargingFromRegs (← currMaS16Ref.get) (← chgDtls02Ref.get)
  chargingRef.set chg
  return (← batPctRef.get) != prevPct || chg != prevChg

def getBatteryUi : BaseIO (UInt32 × Bool × Bool) := do
  return (← batPctRef.get, ← chargingRef.get, (← btnStateRef.get).screenSleeping)

private def fmtSigned16 (v : UInt64) : String :=
  if (v &&& 0x8000) != 0 then "-" ++ Nat.repr ((0x10000 - (v &&& 0xFFFF))).toNat
  else "+" ++ Nat.repr (v &&& 0xFFFF).toNat

def statusString (isQemuVirt : Bool) : BaseIO String := do
  -- Non-blocking read-only telemetry: returns cached FG/charger state immediately (<1ms) + live GPIO buttons
  let btns ← readButtons isQemuVirt
  let pct ← batPctRef.get
  let chg ← chargingRef.get
  let vc ← vcellMvRef.get
  let cur ← currMaS16Ref.get
  let tmp ← tempDcS16Ref.get
  let vbus ← vbusPresRef.get
  let fgOn ← fgOnlineRef.get
  let slp ← isScreenSleeping
  let pctStr := if pct <= 100 then Nat.repr pct.toNat ++ "%" else "--"
  return "PWR bat=" ++ pctStr ++
    " fg=" ++ (if fgOn then "1" else "0") ++
    " chg=" ++ (if chg then "1" else "0") ++
    " vcell=" ++ Nat.repr vc.toNat ++ "mV" ++
    " curr=" ++ fmtSigned16 cur ++ "mA" ++
    " temp01=" ++ fmtSigned16 tmp ++
    " vbus=" ++ (if vbus then "1" else "0") ++
    " btns=0x" ++ Nat.repr btns.toNat ++
    " sleep=" ++ (if slp then "1" else "0") ++
    " idle=evnt_wfe\n"

def selfTestPower (scratchBase : UInt64) : BaseIO Bool := do
  let btnOk :=
    decodeButtons 0xFFFFFFFF 0xFFFFFFFF == 0 &&
    decodeButtons 0xFFFFFFFE 0xFFFFFFFF == btnPower &&
    decodeButtons 0xFFFFFFFD 0xFFFFFFFF == btnVolDown &&
    decodeButtons 0xFFFFFFFF 0xFFFFFFFB == btnVolUp &&
    decodeButtons 0xFFFFFFFC 0xFFFFFFFB == (btnPower ||| btnVolDown ||| btnVolUp)
  let s0 : ButtonState := {}
  let (s1, a1) := stepButtonState s0 btnPower 1000
  let (s2, a2) := stepButtonState s1 0 1250
  let shortSleepOk := !a1.sleepToggle && !a1.powerOff && a2.sleepToggle && s2.screenSleeping && !a2.powerOff
  let (s3, a3) := stepButtonState s2 btnPower 2000
  let (_, a4) := stepButtonState s3 btnPower 5100
  let longOffOk := !a3.powerOff && a4.powerOff
  let (_, aUp) := stepButtonState {} btnVolUp 100
  let (sd1, aDn1) := stepButtonState {} btnVolDown 100
  let (_, aDn2) := stepButtonState sd1 btnVolDown 300
  let volOk := aUp.volUpPress && !aDn1.volDownFastboot && aDn2.volDownFastboot
  let scaleOk :=
    scaleVcellMv 0xD000 == 4160 &&
    scaleSocPct 0x5580 == 85 &&
    scaleCurrMaSigned16 3200 == 1000 &&
    scaleCurrMaSigned16 0xF9C0 == 0xFE0C &&
    scaleTempDeciCSigned16 0x1900 == 250 &&
    isChargingFromRegs 500 0 &&
    isChargingFromRegs 0xFE00 0x20 &&
    !isChargingFromRegs 0xFE00 0 &&
    Hal.isSmcAllowlisted psciSystemOffFid 0 0
  let t0 ← Hal.timeMs
  idleSleepMs true 5
  let t1 ← Hal.timeMs
  let wfiSleepOk := t1 >= t0 + 3
  let pStrT ← statusString true
  let pStrF ← statusString false
  let strOk := pStrT.startsWith "PWR bat=" && pStrF.startsWith "PWR bat="
  let ok := btnOk && shortSleepOk && longOffOk && volOk && scaleOk && wfiSleepOk && strOk
  Console.puts scratchBase "QEMU Power/FG   : "
  Console.println scratchBase (if ok then "PASS (GPIO/FG/WFI)" else "FAIL")
  return ok

end Power

end SiloEl2
