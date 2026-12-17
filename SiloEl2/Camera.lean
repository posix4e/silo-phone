import SiloPlatform.Types
import SiloEl2.Hal
import SiloEl2.Console
import SiloEl2.Oled
import SiloEl2.CameraHw
import SiloEl2.CameraSensor
import SiloEl2.CameraCsis
import SiloEl2.CameraDebayer

/-! Pure Lean 4 Bare-Metal Camera Viewfinder, Live 1080p RAW10 Debayer & USB Frame Capture. -/

namespace SiloEl2

namespace Camera

def camSmptPa     : UInt64 := 0x844C0000 -- 8 KiB SMPT table for S2MPU_ISPFE (8 KiB-aligned)
def camDmaBase    : UInt64 := 0x84600000 -- 4 MiB hardware-caged RAW10 DMA arena (0x84600000..0x849FFFFF)
def camDumpRgbPa  : UInt64 := 0x84A00000 -- 256 KiB RGB24 snapshot staging (0x84A00000..0x84A3FFFF)
def camRaw10Bytes : UInt64 := 2592000    -- 1920 * 1080 * 5 / 4

initialize viewOpenRef    : IO.Ref Bool   ← IO.mkRef false
initialize isStallionRef  : IO.Ref Bool   ← IO.mkRef false
initialize liveOnRef      : IO.Ref Bool   ← IO.mkRef false
initialize sensorSelRef   : IO.Ref UInt32 ← IO.mkRef 2      -- 2=Rear UW IMX858, 1=Front IMX858
initialize patFlagsRef    : IO.Ref UInt32 ← IO.mkRef 0xB0   -- 0xB0=Live 1080p C-PHY, 0xB2=ColorBar
initialize csisPortRef    : IO.Ref UInt32 ← IO.mkRef 1      -- 1=CSIS1 (Rear UW), 6=CSIS6 (Front)
initialize s2mpuArmedRef  : IO.Ref Bool   ← IO.mkRef false
initialize shotsRef       : IO.Ref UInt32 ← IO.mkRef 0
initialize lastSnapSelRef : IO.Ref UInt32 ← IO.mkRef 0
initialize snapBannerUntilMsRef : IO.Ref UInt64 ← IO.mkRef 0
initialize frameCntRef    : IO.Ref UInt32 ← IO.mkRef 0
initialize fpsEstRef      : IO.Ref UInt32 ← IO.mkRef 0
initialize fpsAccRef      : IO.Ref UInt32 ← IO.mkRef 0
initialize fpsT0MsRef     : IO.Ref UInt64 ← IO.mkRef 0
initialize pspanRef       : IO.Ref UInt32 ← IO.mkRef 128
initialize lastNzRef      : IO.Ref Bool   ← IO.mkRef false
initialize lastDiagRef    : IO.Ref String ← IO.mkRef "CAM IDLE"

def isViewfinderOpen : BaseIO Bool := viewOpenRef.get

def getSnapUiStatus : BaseIO (UInt32 × UInt32) := do
  return (← shotsRef.get, ← lastSnapSelRef.get)

def nextSensorSel (isStallion : Bool) (cur : UInt32) : UInt32 :=
  if isStallion then
    if cur == 0 then 1 else if cur == 1 then 2 else 0
  else
    if cur == 2 then 1 else 2

private def csisModeSel (port patFlags : UInt32) : UInt32 :=
  let isCphy := (patFlags &&& 0x10) != 0
  let is2l   := (patFlags &&& 0x40) != 0
  let isLow  := (patFlags &&& 0x80) != 0
  let band : UInt32 :=
    if isCphy then (if isLow then 0x60 else 0x20)
    else if isLow then (if is2l then 0x50 else 0x40)
    else (if is2l then 0x30 else 0x10)
  band + (port &&& 0xF)

private def portForSel (sel : UInt32) : UInt32 :=
  if sel == 1 then 6
  else if sel == 2 then 1
  else 0

private def armS2mpu : BaseIO UInt64 := do
  if ← s2mpuArmedRef.get then return 0x200000002
  let gb := camDmaBase >>> 30
  for w in [:2048] do
    let word := CameraCsis.buildCamDmaSmptWord gb w.toUInt64 camDmaBase 0x00400000
    Hal.wr32 (camSmptPa + w.toUInt64 * 4) word
  Hal.dcacheClean camSmptPa 8192
  let res ← CameraCsis.camCsisS2mpuCage camDmaBase 0x00400000 camSmptPa 1
  if (res >>> 32) == 2 then
    s2mpuArmedRef.set true
  return res

private def clearDmaFrame : BaseIO Unit := do
  Hal.memzero camDmaBase camRaw10Bytes
  Hal.dcacheCivac camDmaBase camRaw10Bytes

private partial def waitForFirstFrame (port : UInt32) (fuel : UInt32) : BaseIO (UInt64 × UInt64) := do
  if fuel == 0 then
    let pf ← CameraCsis.camCsisPollFrame port
    let wd ← CameraCsis.camCsisWdmaStatus port
    return (pf, wd)
  let pf ← CameraCsis.camCsisPollFrame port
  let wd ← CameraCsis.camCsisWdmaStatus port
  let fcnt := ((pf >>> 8) &&& 0xFF)
  let dmaDone := (wd >>> 59) &&& 1
  if fcnt > 0 || dmaDone != 0 then
    return (pf, wd)
  Hal.delayMs 15
  waitForFirstFrame port (fuel - 1)

def startPipeline (isStallion : Bool) (sel patFlags : UInt32) : BaseIO String := do
  isStallionRef.set isStallion
  CameraCsis.camCsisQemuRef.set false
  let port := portForSel sel
  let (pmicR, slgR, sensR, uwR) ←
    if isStallion then
      let p ← CameraHw.acpmEnableRailsStallion
      let s ← if sel == 0 then CameraHw.slg51002InitStallionAll else CameraHw.slg51002InitStallion
      let f ← if sel == 0 then CameraHw.probeSensorsStallionAll else CameraHw.probeSensorsStallion
      if sel == 0 then
        let _ ← CameraSensor.enableMclk 0
      let _ ← CameraSensor.enableMclk 1
      let _ ← CameraSensor.enableMclk 2
      pure (p, s, f, f)
    else
      let p ← CameraHw.acpmEnableRails
      let s ← CameraHw.slg51002Init
      let f ← CameraHw.probeSensors
      let u ← CameraHw.probeUw
      let _ ← CameraSensor.enableMclk 0
      let _ ← CameraSensor.enableMclk 1
      let _ ← CameraSensor.enableMclk 2
      pure (p, s, f, u)
  let ponR ← CameraCsis.camCsisPowerOn
  let s2R  ← armS2mpu
  clearDmaFrame
  let csisMode : UInt32 := if isStallion then 0x80 + (port &&& 0xF) else csisModeSel port patFlags
  let csisR ← CameraCsis.camCsisInit csisMode 1920 1080 camDmaBase
  let wdmaR ← CameraCsis.camCsisWdmaArm port 1920 1080 camDmaBase
  let strmR ←
    if isStallion then
      if sel == 0 then CameraSensor.startS5kGn8Stream1080p patFlags
      else CameraSensor.startImx712Stream1080p sel (patFlags &&& 0x0F)
    else CameraSensor.startStream sel patFlags
  sensorSelRef.set sel
  patFlagsRef.set patFlags
  csisPortRef.set port
  liveOnRef.set true
  frameCntRef.set 0
  fpsEstRef.set 0
  fpsAccRef.set 0
  fpsT0MsRef.set (← Hal.timeMs)
  let (pfR, wdR) ← waitForFirstFrame port 12
  let mipiR ← CameraSensor.dumpMipiRegsFor isStallion sel
  let summary :=
    "CAM UP: board=" ++ (if isStallion then "stallion" else "komodo") ++
    " sel=" ++ Nat.repr sel.toNat ++
    " port=" ++ Nat.repr port.toNat ++
    " slg=" ++ Console.hex64Str slgR ++
    " sens=" ++ Console.hex64Str sensR ++
    " uw=" ++ Console.hex64Str uwR ++
    " pon=" ++ Console.hex64Str ponR ++
    " s2=" ++ Console.hex64Str s2R ++
    " csis=" ++ Console.hex64Str csisR ++
    " wdma=" ++ Console.hex64Str wdmaR ++
    " strm=" ++ Console.hex64Str strmR ++
    " pf=" ++ Console.hex64Str pfR ++
    " wd=" ++ Console.hex64Str wdR ++
    " mipi=" ++ Console.hex64Str mipiR ++
    " pmic=" ++ Console.hex64Str pmicR ++ "\n"
  lastDiagRef.set summary
  return summary

def stopPipeline : BaseIO Unit := do
  if ← liveOnRef.get then
    let isStal ← isStallionRef.get
    if !isStal || (← sensorSelRef.get) == 0 then
      let _ ← CameraSensor.stopStreamFor isStal 0
    let _ ← CameraSensor.stopStream 1
    let _ ← CameraSensor.stopStream 2
    let _ ← CameraCsis.camCsisPowerOff
    CameraHw.powerOff
    liveOnRef.set false
    s2mpuArmedRef.set false

-- Compute coarse histogram p98 span + raw 10-bit stats (`min, max, mean*100, std*100, nz, tot`)
private def analyzeRaw10Stats (scratchBase : UInt64) :
    BaseIO (Bool × UInt32 × UInt32 × UInt32 × UInt32 × UInt32 × UInt32 × UInt32) := do
  Hal.dcacheCivac camDmaBase camRaw10Bytes
  let histPa := scratchBase + 0x7000
  Hal.memzero histPa 256 -- 64 * 4 B bins
  let mut mn : UInt32 := 1023
  let mut mx : UInt32 := 0
  let mut sum : UInt64 := 0
  let mut nz : UInt32 := 0
  let mut tot : UInt32 := 0
  -- Sample 57 x 76 = 4,332 raw pixels across 1920x1080
  for rIdx in [:57] do
    let sy : UInt64 := ((rIdx.toUInt64 * 1080) / 57) &&& (~~~(1 : UInt64))
    let rowPa := camDmaBase + sy * 2400
    for cIdx in [:76] do
      let sx : UInt64 := cIdx.toUInt64 * 24 + 48
      let boff := (sx >>> 2) * 5
      let b0 := (← Hal.rd8 (rowPa + boff)).toUInt32
      let b1 := (← Hal.rd8 (rowPa + boff + 1)).toUInt32
      let b2 := (← Hal.rd8 (rowPa + boff + 2)).toUInt32
      let b3 := (← Hal.rd8 (rowPa + boff + 3)).toUInt32
      let b4 := (← Hal.rd8 (rowPa + boff + 4)).toUInt32
      let w0 := b0 ||| (b1 <<< 8) ||| (b2 <<< 16) ||| (b3 <<< 24)
      let u0 := CameraDebayer.raw10Unpack4 w0.toUInt64 b4.toUInt64
      let v0 := (u0 &&& 0x3FF).toUInt32
      tot := tot + 1
      if v0 != 0 then
        nz := nz + 1
        let bin := (v0 >>> 4) &&& 0x3F
        let bPa := histPa + bin.toUInt64 * 4
        Hal.wr32 bPa ((← Hal.rd32 bPa) + 1)
      if v0 < mn then mn := v0
      if v0 > mx then mx := v0
      sum := sum + v0.toUInt64
  if nz == 0 then
    return (false, 0, 0, 0, 0, 0, tot, 128)
  -- Second pass for MAD-based stddev estimate * 100 (overflow-safe)
  let mean100 : UInt32 := ((sum * 100) / tot.toUInt64).toUInt32
  let mean := (sum / tot.toUInt64).toUInt32
  let mut absSum : UInt64 := 0
  for rIdx in [:57] do
    let sy : UInt64 := ((rIdx.toUInt64 * 1080) / 57) &&& (~~~(1 : UInt64))
    let rowPa := camDmaBase + sy * 2400
    for cIdx in [:76] do
      let sx : UInt64 := cIdx.toUInt64 * 24 + 48
      let boff := (sx >>> 2) * 5
      let b0 := (← Hal.rd8 (rowPa + boff)).toUInt32
      let b4 := (← Hal.rd8 (rowPa + boff + 4)).toUInt32
      let v0 := (b0 <<< 2) ||| (b4 &&& 3)
      let diff := if v0 >= mean then v0 - mean else mean - v0
      absSum := absSum + diff.toUInt64
  let std100 : UInt32 := (((absSum * 125) / tot.toUInt64)).toUInt32 -- ~1.25 * MAD ≈ sigma * 100
  -- p98 histogram span
  let target : UInt32 := (nz * 98) / 100
  let mut acc : UInt32 := 0
  let mut p98 : UInt32 := 176
  for bi in [:64] do
    acc := acc + (← Hal.rd32 (histPa + bi.toUInt64 * 4))
    if acc >= target then
      p98 := bi.toUInt32 * 16 + 16
      break
  let mut pspan : UInt32 := if p98 > 64 then p98 - 64 else 64
  if pspan < 64 then pspan := 64
  if pspan > 960 then pspan := 960
  let hasVar := mx > mn
  return (hasVar, mn, mx, mean100, std100, nz, tot, pspan)

private def vpRect (fb : @& Hal.FbSurface) : (UInt32 × UInt32 × UInt32 × UInt32) :=
  let scale4 := fb.width >= 1216 + 64
  let vpW : UInt32 := if scale4 then 1216 else 912
  let vpH : UInt32 := if scale4 then 912 else 684
  let vpX : UInt32 := if fb.width >= vpW then (fb.width - vpW) / 2 else 0
  let vpY : UInt32 := Oled.trustedTopY + 180
  (vpX, vpY, vpW, vpH)

-- Renders 1080p RAW10 into OLED rectangle (`4x` 1216x912 or `3x` 912x684) AND optionally packs 304x228 RGB24 into camDumpRgbPa
private def debayer1080pFrame
    (fb : @& Hal.FbSurface) (dstX dstY : UInt32) (isFront colorbar dumpRgb : Bool) (pspan : UInt32) :
    BaseIO Unit := do
  let fbStridePx : UInt64 := fb.stride.toUInt64 >>> 2
  let scale4 : Bool := fb.width >= 1216 + 64
  let scaleU : UInt64 := if scale4 then 4 else 3
  let rotMirror : Bool := isFront
  let outW : Nat := 304
  let outH : Nat := 228
  let mut rgbOff : UInt64 := 0
  for rIdx in [:outH] do
    let byU : UInt64 := rIdx.toUInt64
    let dy : UInt64 := dstY.toUInt64 + byU * scaleU
    let r0Pa := fb.fbBase + ((dy + 0) * fbStridePx + dstX.toUInt64) * 4
    let r1Pa := fb.fbBase + ((dy + 1) * fbStridePx + dstX.toUInt64) * 4
    let r2Pa := fb.fbBase + ((dy + 2) * fbStridePx + dstX.toUInt64) * 4
    let r3Pa := fb.fbBase + ((dy + 3) * fbStridePx + dstX.toUInt64) * 4
    for bx in [:outW] do
      let bxU : UInt64 := bx.toUInt64
      let sy0 : UInt64 :=
        if rotMirror then (((303 - bxU) * 1078) / 303) &&& (~~~(1 : UInt64))
        else ((bxU * 1078) / 303) &&& (~~~(1 : UInt64))
      let sy : UInt64 := if sy0 == 620 || sy0 == 622 then 618 else sy0
      let sx : UInt64 := (((227 - byU) * 1916) / 227) &&& (~~~(1 : UInt64))
      let row0 := camDmaBase + sy * 2400
      let row1 := row0 + 2400
      let boff := (sx >>> 2) * 5
      let k := (sx >>> 1) &&& 1
      let a0 := (← Hal.rd8 (row0 + boff)).toUInt64
      let a1 := (← Hal.rd8 (row0 + boff + 1)).toUInt64
      let a2 := (← Hal.rd8 (row0 + boff + 2)).toUInt64
      let a3 := (← Hal.rd8 (row0 + boff + 3)).toUInt64
      let a4 := (← Hal.rd8 (row0 + boff + 4)).toUInt64
      let b0 := (← Hal.rd8 (row1 + boff)).toUInt64
      let b1 := (← Hal.rd8 (row1 + boff + 1)).toUInt64
      let b2 := (← Hal.rd8 (row1 + boff + 2)).toUInt64
      let b3 := (← Hal.rd8 (row1 + boff + 3)).toUInt64
      let b4 := (← Hal.rd8 (row1 + boff + 4)).toUInt64
      let w0 := a0 ||| (a1 <<< 8) ||| (a2 <<< 16) ||| (a3 <<< 24)
      let w1 := b0 ||| (b1 <<< 8) ||| (b2 <<< 16) ||| (b3 <<< 24)
      let u0 := CameraDebayer.raw10Unpack4 w0 a4
      let u1 := CameraDebayer.raw10Unpack4 w1 b4
      let sh := k * 32
      let p00 := (u0 >>> sh) &&& 0x3FF
      let p01 := (u0 >>> (sh + 16)) &&& 0x3FF
      let p10 := (u1 >>> sh) &&& 0x3FF
      let p11 := (u1 >>> (sh + 16)) &&& 0x3FF
      let ped : UInt64 := if colorbar then 0 else 64
      let q00 := if p00 > ped then p00 - ped else 0
      let q01 := if p01 > ped then p01 - ped else 0
      let q10 := if p10 > ped then p10 - ped else 0
      let q11 := if p11 > ped then p11 - ped else 0
      let span64 := pspan.toUInt64
      let r0 := (q00 * 2 * 255) / span64
      let g0 := (((q01 + q10) >>> 1) * 255) / span64
      let b0c := (((q11 * 3) >>> 1) * 255) / span64
      let r := if r0 > 255 then 255 else r0
      let g := if g0 > 255 then 255 else g0
      let b := if b0c > 255 then 255 else b0c
      let argb : UInt64 := (0xFF000000 : UInt64) ||| (r <<< 16) ||| (g <<< 8) ||| b
      if scale4 then
        let argb64 : UInt64 := (argb <<< 32) ||| argb
        let xOff := bxU * 16
        Hal.wr64 (r0Pa + xOff) argb64; Hal.wr64 (r0Pa + xOff + 8) argb64
        Hal.wr64 (r1Pa + xOff) argb64; Hal.wr64 (r1Pa + xOff + 8) argb64
        Hal.wr64 (r2Pa + xOff) argb64; Hal.wr64 (r2Pa + xOff + 8) argb64
        Hal.wr64 (r3Pa + xOff) argb64; Hal.wr64 (r3Pa + xOff + 8) argb64
      else
        let argb32 : UInt32 := argb.toUInt32
        let xOff := bxU * 12
        Hal.wr32 (r0Pa + xOff) argb32; Hal.wr32 (r0Pa + xOff + 4) argb32; Hal.wr32 (r0Pa + xOff + 8) argb32
        Hal.wr32 (r1Pa + xOff) argb32; Hal.wr32 (r1Pa + xOff + 4) argb32; Hal.wr32 (r1Pa + xOff + 8) argb32
        Hal.wr32 (r2Pa + xOff) argb32; Hal.wr32 (r2Pa + xOff + 4) argb32; Hal.wr32 (r2Pa + xOff + 8) argb32
      if dumpRgb then
        Hal.wr8 (camDumpRgbPa + rgbOff) r.toUInt8
        Hal.wr8 (camDumpRgbPa + rgbOff + 1) g.toUInt8
        Hal.wr8 (camDumpRgbPa + rgbOff + 2) b.toUInt8
        rgbOff := rgbOff + 3

private def drawButtonBox (fb : @& Hal.FbSurface) (x y w h : UInt32) (title : String) (fill border fg : UInt32) : BaseIO Unit := do
  Oled.fillRect fb x y w h border
  Oled.fillRect fb (x + 4) (y + 4) (w - 8) (h - 8) fill
  let tlen := title.toUTF8.size.toUInt32
  let tx := if w > tlen * 24 then x + (w - tlen * 24) / 2 else x + 12
  let ty := if h > 24 then y + (h - 24) / 2 else y + 12
  Oled.drawString fb tx ty 3 title fg fill

private def drawChrome (fb : @& Hal.FbSurface) (hasLive : Bool) : BaseIO Unit := do
  let sel ← sensorSelRef.get
  let pat ← patFlagsRef.get
  let port ← csisPortRef.get
  let fps ← fpsEstRef.get
  let shots ← shotsRef.get
  let snapSel ← lastSnapSelRef.get
  let snapUntil ← snapBannerUntilMsRef.get
  let now ← Hal.timeMs
  let isStal ← isStallionRef.get
  let w := fb.width
  let topY := Oled.trustedTopY + 12
  Oled.fillRect fb 24 topY (w - 48) 120 Oled.colCardBg
  let sensorName :=
    if isStal then (if sel == 0 then "S5KGN8" else "IMX712")
    else (if sel == 0 then "S5KGNK" else "IMX858")
  let lensStr :=
    if sel == 1 then "FRONT " ++ sensorName ++ " 1080P"
    else if sel == 2 then "REAR UW " ++ sensorName ++ " 1080P"
    else "REAR MAIN " ++ sensorName ++ " 1080P"
  let modeStr := if (pat &&& 2) != 0 then "COLORBAR" else "LIVE"
  let liveCol := if hasLive then Oled.colGreen else Oled.colAmber
  Oled.drawString fb 48 (topY + 20) 3 lensStr Oled.colWhite Oled.colCardBg
  if shots > 0 && now < snapUntil then
    let sTag := if snapSel == 1 then "FRONT" else if snapSel == 2 then "UW" else "MAIN"
    Oled.drawString fb 48 (topY + 68) 2
      ("SAVED #" ++ Nat.repr shots.toNat ++ " (" ++ sTag ++ " 304x228 RGB24 IN RAM)")
      Oled.colGreen Oled.colCardBg
  else
    Oled.drawString fb 48 (topY + 68) 2
      ("CSIS" ++ Nat.repr port.toNat ++ " | " ++ modeStr ++ " | FPS=" ++ Nat.repr fps.toNat ++ " | SHOTS=" ++ Nat.repr shots.toNat)
      liveCol Oled.colCardBg

  let btnY : UInt32 := fb.height - 240
  let btnH : UInt32 := 140
  let pad : UInt32 := 24
  let bw : UInt32 := (w - pad * 5) / 4
  Oled.fillRect fb 0 (btnY - 24) w 264 Oled.colBlack
  drawButtonBox fb pad btnY bw btnH "FLIP" Oled.colCardBg Oled.colCyan Oled.colWhite
  drawButtonBox fb (pad * 2 + bw) btnY bw btnH "SNAP" Oled.colGreen Oled.colWhite Oled.colBlack
  drawButtonBox fb (pad * 3 + bw * 2) btnY bw btnH (if (pat &&& 2) != 0 then "LIVE" else "BARS") Oled.colCardBg Oled.colAmber Oled.colWhite
  drawButtonBox fb (pad * 4 + bw * 3) btnY bw btnH "EXIT" 0xFF7F1D1D Oled.colRed Oled.colWhite
  Oled.flushRows fb.fbBase fb.stride topY (fb.height - topY)

def tickViewfinder (fb : @& Hal.FbSurface) (_isStallion : Bool) (scratchBase : UInt64) : BaseIO Unit := do
  if !(← viewOpenRef.get) || !(← liveOnRef.get) then return ()
  let port ← csisPortRef.get
  let _ ← CameraCsis.camCsisPollFrame port
  let _ ← CameraCsis.camCsisWdmaStatus port
  let sel ← sensorSelRef.get
  let pat ← patFlagsRef.get
  let (hasVar, _, _, _, _, _, _, pspan) ← analyzeRaw10Stats scratchBase
  lastNzRef.set hasVar
  pspanRef.set pspan
  let (vpX, vpY, vpW, vpH) := vpRect fb
  if hasVar then
    debayer1080pFrame fb vpX vpY (sel == 1) ((pat &&& 2) != 0) false pspan
    Oled.flushRows fb.fbBase fb.stride vpY vpH
  else
    Oled.fillRect fb vpX vpY vpW vpH 0xFF0B1220
    let msgX := if vpW > 600 then vpX + (vpW - 600) / 2 else vpX + 16
    Oled.drawString fb msgX (vpY + vpH / 2) 3 "WAITING FOR MIPI FRAME..." Oled.colMuted 0xFF0B1220
    Oled.flushRows fb.fbBase fb.stride vpY vpH
  let fcnt := (← frameCntRef.get) + 1
  frameCntRef.set fcnt
  let now ← Hal.timeMs
  let t0 ← fpsT0MsRef.get
  if hasVar then
    let acc := (← fpsAccRef.get) + 1
    fpsAccRef.set acc
    if now - t0 >= 1000 then
      fpsEstRef.set acc
      fpsAccRef.set 0
      fpsT0MsRef.set now
      drawChrome fb true
  else if fcnt == 1 then
    drawChrome fb false
  let snapUntil ← snapBannerUntilMsRef.get
  if snapUntil != 0 && now >= snapUntil then
    snapBannerUntilMsRef.set 0
    drawChrome fb hasVar

def enterViewfinder (fb : @& Hal.FbSurface) (isStallion : Bool) (scratchBase : UInt64) : BaseIO String := do
  isStallionRef.set isStallion
  viewOpenRef.set true
  Oled.fillRect fb 0 Oled.trustedTopY fb.width (fb.height - Oled.trustedTopY) Oled.colBlack
  drawChrome fb false
  let msg ← startPipeline isStallion (← sensorSelRef.get) (← patFlagsRef.get)
  tickViewfinder fb isStallion scratchBase
  return msg

def handleViewfinderTap (fb : @& Hal.FbSurface) (isStallion : Bool) (_scratchBase : UInt64) (x y : UInt32) : BaseIO Bool := do
  if !(← viewOpenRef.get) then return false
  let btnY : UInt32 := fb.height - 240
  let btnH : UInt32 := 140
  if y < btnY || y > btnY + btnH then return false
  let w := fb.width
  let pad : UInt32 := 24
  let bw : UInt32 := (w - pad * 5) / 4
  let bIdx : UInt32 :=
    if x >= pad && x < pad + bw then 0
    else if x >= pad * 2 + bw && x < pad * 2 + bw * 2 then 1
    else if x >= pad * 3 + bw * 2 && x < pad * 3 + bw * 3 then 2
    else if x >= pad * 4 + bw * 3 && x < pad * 4 + bw * 4 then 3
    else 0xFF
  if bIdx == 0 then -- FLIP (stallion: Main S5KGN8 -> Front IMX712 -> Rear UW IMX712; komodo: Rear UW <-> Front)
    stopPipeline
    let nextSel := nextSensorSel isStallion (← sensorSelRef.get)
    let _ ← startPipeline isStallion nextSel (← patFlagsRef.get)
    drawChrome fb (← lastNzRef.get)
    return false
  else if bIdx == 1 then -- SNAPSHOT / SHUTTER
    let curSel ← sensorSelRef.get
    shotsRef.set ((← shotsRef.get) + 1)
    lastSnapSelRef.set curSel
    let now ← Hal.timeMs
    snapBannerUntilMsRef.set (now + 2500)
    let (vpX, vpY, vpW, vpH) := vpRect fb
    debayer1080pFrame fb vpX vpY (curSel == 1) (((← patFlagsRef.get) &&& 2) != 0) true (← pspanRef.get)
    Oled.fillRect fb vpX vpY vpW 10 Oled.colWhite
    Oled.fillRect fb vpX (vpY + vpH - 10) vpW 10 Oled.colWhite
    Oled.fillRect fb vpX vpY 10 vpH Oled.colWhite
    Oled.fillRect fb (vpX + vpW - 10) vpY 10 vpH Oled.colWhite
    Oled.flushRows fb.fbBase fb.stride vpY vpH
    Hal.delayMs 35
    debayer1080pFrame fb vpX vpY (curSel == 1) (((← patFlagsRef.get) &&& 2) != 0) false (← pspanRef.get)
    Oled.flushRows fb.fbBase fb.stride vpY vpH
    drawChrome fb (← lastNzRef.get)
    return false
  else if bIdx == 2 then -- LIVE <-> COLORBARS
    let curPat ← patFlagsRef.get
    let nextPat : UInt32 := curPat ^^^ 2
    patFlagsRef.set nextPat
    let patMode : UInt32 := if (nextPat &&& 2) != 0 then 2 else 0
    let _ ←
      if isStallion then CameraSensor.setPatternStallion (← sensorSelRef.get) patMode
      else CameraSensor.setPattern (← sensorSelRef.get) patMode
    drawChrome fb (← lastNzRef.get)
    return false
  else if bIdx == 3 then -- EXIT
    stopPipeline
    viewOpenRef.set false
    return true -- caller re-renders EL1 FB UI
  return false

def usbDiagAndCaptureStats (isStallion : Bool) (scratchBase : UInt64) (faults : UInt64) : BaseIO String := do
  if isStallion then
    let rep ← CameraHw.probeStallionSensors
    let s1 ← startPipeline true 1 0x00
    let (v1, mn1, mx1, m1, sd1, nz1, t1, _) ← analyzeRaw10Stats scratchBase
    let pf1 ← CameraCsis.camCsisPollFrame 6
    let wd1 ← CameraCsis.camCsisWdmaStatus 6
    stopPipeline
    let s2 ← startPipeline true 2 0x00
    let (v2, mn2, mx2, m2, sd2, nz2, t2, _) ← analyzeRaw10Stats scratchBase
    let pf2 ← CameraCsis.camCsisPollFrame 1
    let wd2 ← CameraCsis.camCsisWdmaStatus 1
    stopPipeline
    return rep ++
      "  " ++ s1 ++
      "  FRONT_1080P: var=" ++ (if v1 then "1" else "0") ++
      " min=" ++ Nat.repr mn1.toNat ++ " max=" ++ Nat.repr mx1.toNat ++
      " mean_x100=" ++ Nat.repr m1.toNat ++ " std_x100=" ++ Nat.repr sd1.toNat ++
      " nz=" ++ Nat.repr nz1.toNat ++ "/" ++ Nat.repr t1.toNat ++
      " pf=" ++ Console.hex64Str pf1 ++ " wd=" ++ Console.hex64Str wd1 ++ "\n" ++
      "  " ++ s2 ++
      "  UW_1080P:    var=" ++ (if v2 then "1" else "0") ++
      " min=" ++ Nat.repr mn2.toNat ++ " max=" ++ Nat.repr mx2.toNat ++
      " mean_x100=" ++ Nat.repr m2.toNat ++ " std_x100=" ++ Nat.repr sd2.toNat ++
      " nz=" ++ Nat.repr nz2.toNat ++ "/" ++ Nat.repr t2.toNat ++
      " pf=" ++ Console.hex64Str pf2 ++ " wd=" ++ Console.hex64Str wd2 ++
      " faults=" ++ Nat.repr faults.toNat ++ "\n"
  let wasLive ← liveOnRef.get
  let s ←
    if !wasLive then
      startPipeline isStallion (← sensorSelRef.get) (← patFlagsRef.get)
    else
      pure ""
  let (hasVar, mn, mx, mean100, std100, nz, tot, pspan) ← analyzeRaw10Stats scratchBase
  let pf ← CameraCsis.camCsisPollFrame (← csisPortRef.get)
  let wd ← CameraCsis.camCsisWdmaStatus (← csisPortRef.get)
  if !wasLive && !(← viewOpenRef.get) then
    stopPipeline
  return s ++
    "CAM STATS: sel=" ++ Nat.repr (← sensorSelRef.get).toNat ++
    " port=" ++ Nat.repr (← csisPortRef.get).toNat ++
    " hasVar=" ++ (if hasVar then "1" else "0") ++
    " min=" ++ Nat.repr mn.toNat ++
    " max=" ++ Nat.repr mx.toNat ++
    " mean_x100=" ++ Nat.repr mean100.toNat ++
    " std_x100=" ++ Nat.repr std100.toNat ++
    " nz=" ++ Nat.repr nz.toNat ++ "/" ++ Nat.repr tot.toNat ++
    " pspan=" ++ Nat.repr pspan.toNat ++
    " pf=" ++ Console.hex64Str pf ++
    " wd=" ++ Console.hex64Str wd ++
    " faults=" ++ Nat.repr faults.toNat ++ "\n"

def usbCaptureRgb24Frame (fb : @& Hal.FbSurface) (isStallion : Bool) (scratchBase faults : UInt64) (subcmd : UInt8) :
    BaseIO (String × Option (UInt64 × UInt64)) := do
  if subcmd == 2 || subcmd == 3 then
    let targetSel : UInt32 := if subcmd == 3 then 1 else 2
    stopPipeline
    sensorSelRef.set targetSel
    let msg ← enterViewfinder fb isStallion scratchBase
    return (msg, none)
  if subcmd == 4 then
    stopPipeline
    let nextSel := nextSensorSel isStallion (← sensorSelRef.get)
    let msg ← startPipeline isStallion nextSel (← patFlagsRef.get)
    if ← viewOpenRef.get then drawChrome fb (← lastNzRef.get)
    return (msg, none)
  if subcmd == 5 then
    stopPipeline
    viewOpenRef.set false
    return ("CAM EXIT: powered off\n", none)
  if subcmd == 0x10 then
    let rep ← CameraHw.probeStallionSensors
    let regs ← CameraSensor.probeS5kGn8Regs
    return (rep ++ regs, none)
  if subcmd == 0x11 || subcmd == 0x12 || subcmd == 0x13 then
    stopPipeline
    let _ ← CameraHw.acpmEnableRailsStallion
    let _ ← CameraHw.slg51002InitStallionAll
    let _ ← CameraHw.probeSensorsStallionAll
    let _ ← CameraSensor.enableMclk 0
    let _ ← CameraCsis.camCsisPowerOn
    let _ ← armS2mpu
    let gFact ← CameraSensor.startS5kGn8FactoryStream 2
    Hal.delayMs 30
    let msg ←
      if subcmd == 0x11 then do
        let d03 ← CameraCsis.camCsisScanAll9 0
        pure ("GN8_FACT strm=" ++ Console.hex64Str gFact ++ " dphy03=" ++ Console.hex64Str d03 ++ "\n")
      else if subcmd == 0x12 then do
        let d47 ← CameraCsis.camCsisScanAll9 4
        let d8  ← CameraCsis.camCsisScanAll9 8
        pure ("GN8_FACT strm=" ++ Console.hex64Str gFact ++
          " dphy47=" ++ Console.hex64Str d47 ++ " dphy8=" ++ Console.hex64Str d8 ++ "\n")
      else do
        let c03 ← CameraCsis.camCsisScanAll9Cphy 0
        let c47 ← CameraCsis.camCsisScanAll9Cphy 4
        let c8  ← CameraCsis.camCsisScanAll9Cphy 8
        pure ("GN8_FACT strm=" ++ Console.hex64Str gFact ++
          " cphy=(" ++ Console.hex64Str c03 ++ "," ++ Console.hex64Str c47 ++ "," ++ Console.hex64Str c8 ++ ")\n")
    let _ ← CameraSensor.stopStreamFor isStallion 0
    let _ ← CameraCsis.camCsisPowerOff
    return (msg, none)
  if subcmd == 0x14 then
    stopPipeline
    let s0 ← startPipeline isStallion 0 0x02
    let (v0, mn0, mx0, m0, sd0, nz0, t0, _) ← analyzeRaw10Stats scratchBase
    let pf0 ← CameraCsis.camCsisPollFrame 0
    let wd0 ← CameraCsis.camCsisWdmaStatus 0
    let dg0 ← CameraCsis.camCsisDiagPort 0
    stopPipeline
    return (s0 ++
      "MAIN_1080P: var=" ++ (if v0 then "1" else "0") ++
      " min=" ++ Nat.repr mn0.toNat ++ " max=" ++ Nat.repr mx0.toNat ++
      " mean_x100=" ++ Nat.repr m0.toNat ++ " std_x100=" ++ Nat.repr sd0.toNat ++
      " nz=" ++ Nat.repr nz0.toNat ++ "/" ++ Nat.repr t0.toNat ++
      " pf=" ++ Console.hex64Str pf0 ++ " wd=" ++ Console.hex64Str wd0 ++
      " dg=" ++ Console.hex64Str dg0 ++ " faults=" ++ Nat.repr faults.toNat ++ "\n", none)
  if subcmd == 0x15 then
    stopPipeline
    let s0 ← startPipeline isStallion 0 0x02
    let mut swpOut := s0
    for idx in [:6] do
      let hs : UInt32 := 12 + idx.toUInt32 * 4
      let d ← CameraCsis.camCsisDphySetSettle 0 hs 1 1920 1080
      let _ ← CameraCsis.camCsisWdmaArm 0 1920 1080 camDmaBase
      Hal.delayMs 50
      let w ← CameraCsis.camCsisWdmaStatus 0
      let (_, _, _, _, _, nzs, _, _) ← analyzeRaw10Stats scratchBase
      swpOut := swpOut ++ "  GN8_SWP hs=" ++ Nat.repr hs.toNat ++
        " diag=" ++ Console.hex64Str d ++ " wd=" ++ Console.hex64Str w ++
        " nz=" ++ Nat.repr nzs.toNat ++ "/4332\n"
    stopPipeline
    return (swpOut, none)

  let sel : UInt32 := if subcmd == 7 then 0 else if subcmd == 1 then 1 else 2
  let pat ← patFlagsRef.get
  if !(← liveOnRef.get) || (← sensorSelRef.get) != sel then
    stopPipeline
    let _ ← startPipeline isStallion sel pat
  let port ← csisPortRef.get
  let _ ← CameraCsis.camCsisPollFrame port
  let _ ← CameraCsis.camCsisWdmaStatus port
  let (hasVar, mn, mx, mean100, std100, nz, tot, pspan) ← analyzeRaw10Stats scratchBase
  let (vpX, vpY, _, vpH) := vpRect fb
  debayer1080pFrame fb vpX vpY (sel == 1) ((pat &&& 2) != 0) true pspan
  if ← viewOpenRef.get then
    Oled.flushRows fb.fbBase fb.stride vpY vpH
    drawChrome fb hasVar
  else
    stopPipeline
  let rgbBytes : UInt64 := 304 * 228 * 3
  let hdr :=
    "CAM FRAME: ok=" ++ (if hasVar && nz > 0 then "1" else "0") ++
    " sel=" ++ Nat.repr sel.toNat ++
    " port=" ++ Nat.repr port.toNat ++
    " w=304 h=228 fmt=RGB24 bytes=" ++ Nat.repr rgbBytes.toNat ++
    " min=" ++ Nat.repr mn.toNat ++
    " max=" ++ Nat.repr mx.toNat ++
    " mean_x100=" ++ Nat.repr mean100.toNat ++
    " std_x100=" ++ Nat.repr std100.toNat ++
    " nz=" ++ Nat.repr nz.toNat ++ "/" ++ Nat.repr tot.toNat ++
    " faults=" ++ Nat.repr faults.toNat ++ "\n<DATA>"
  return (hdr, some (camDumpRgbPa, rgbBytes))

end Camera

end SiloEl2
