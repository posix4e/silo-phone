/-! # SiloRadioUi — Pure Lean 4 Live Radio, Internet, Wi-Fi 7 & 5G Modem Dashboard UI

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`)
Display: 1344 × 2992 OLED, 32-bit `ARGB8888`.
Bounds:  Strictly inside Track 1's Phone Shell body (`x ∈ [0, 1344)`, `y ∈ [276, 2732)`),
         keeping the persistent top status bar (`170..268`) and 5-app bottom dock (`2740..2956`)
         completely untouched!

Layout inside `y = 276..2732`:
  - Top sub-tab header (`y = 290..382`): `RADIO & NET` active header + Button `4` (`BOOT LOG`)
  - Card 1 (`y = 404..944`):  PURE-LEAN INTERNET (`SNT1` USB-C NAT: `10.51.10.2`, DNS IP `a.b.c.d`, HTTP status, pkts)
  - Card 2 (`y = 972..1512`): WI-FI 7 (`BCM4390` PCIe1 / HSI2: PHY state, `LTSSM`, `VID:DID`, stage)
  - Card 3 (`y = 1540..2000`): 5G MODEM (`EXYNOS 5400` PCIe0 / HSI1: `S2MPU v9` badge, `CP_ACTIVE`, `LTSSM`, `VID:DID`)
  - Standalone Action (`y = 2024..2136`):
      * `5`: `BOOT 5G MODEM` (full-width standalone button triggering Exynos 5400 boot-online flow)
  - 2×2 Action Buttons (`y = 2160..2700`):
      * `0`: `FETCH WEB`   (triggers live Pure-Lean DNS + TCP + HTTP GET over `SNT1`)
      * `1`: `PROBE WIFI`  (triggers `silo_wifi_pcie1_powerup`)
      * `2`: `WAKE MODEM`  (triggers `silo_modem_pcie0_bringup` inside S2MPU cage)
      * `3`: `LOCK MODEM`  (snaps `s2mpu_s0_hsi1` back to `DENY ALL`)
      * `4`: `BOOT LOG`    (top-right sub-tab toggle back to scrolling console inside `SYS`)

Freestanding ARM64 EL2 invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` / heap allocations (`UInt32` / `UInt64` / `Bool` only).
  - Reuses existing `el2_fb_fill_rect` / `el2_fb_draw_char` externs (0 new C externs, 0 `lean.h` changes).
  - Kernel-checked `decide` proofs over `Fin 6` for safe Shell bounds, pairwise non-overlap,
    and exact center + interior corner hit-testing.
-/

namespace SiloRadioUi

/-! ## 1. Narrow Framebuffer Boundary (shared with `pixel_main.c`) -/

@[extern "el2_fb_fill_rect"]
opaque fbFillRect (x y w h color : UInt32) : BaseIO Unit

@[extern "el2_fb_draw_char"]
opaque fbDrawChar (x y ch scale fg bg : UInt32) : BaseIO Unit

/-! ## 2. Shell Body Bounds, Button IDs & OLED Palette Constants -/

def displayWidth  : UInt64 := 1344
def shellTopY     : UInt64 := 276
def shellBottomY  : UInt64 := 2732
def shellHeight   : UInt64 := 2456 -- 2732 - 276

-- Button IDs (`0..5` valid, `0xFF` = miss)
def btnFetchWeb   : UInt64 := 0
def btnProbeWifi  : UInt64 := 1
def btnWakeModem  : UInt64 := 2
def btnLockModem  : UInt64 := 3
def btnBootLog    : UInt64 := 4
def btnBootModem  : UInt64 := 5
def btnNone       : UInt64 := 0xFF

-- S2MPU v9 mode codes (`s2mpuMode : UInt32`)
def s2mpuLocked   : UInt64 := 0 -- DENY ALL (red)
def s2mpuCaged2Mb : UInt64 := 1 -- CAGED 2MB (cyan)

-- PCIe vendor / LTSSM constants
def ltssmL0       : UInt64 := 0x11
def vidBroadcom   : UInt64 := 0x14E4
def vidSamsung    : UInt64 := 0x144D

-- Button geometry (strictly inside `x ∈ [0, 1344)`, `y ∈ [276, 2732)`)
-- 2×2 action grid aligned with cards (`x = 40..1304`, width = 1264 = 614*2 + 36)
def actCol0X      : UInt64 := 40
def actCol1X      : UInt64 := 690
def actW          : UInt64 := 614
def actH          : UInt64 := 252
def actRow0Y      : UInt64 := 2160 -- 2160..2412
def actRow1Y      : UInt64 := 2448 -- 2448..2700

-- Top-right sub-tab button `4` (`BOOT LOG`, non-overlapping beside `RADIO & NET`, `SETTINGS >`, `HW CHIPS >`)
def subTabX       : UInt64 := 352
def subTabY       : UInt64 := 294
def subTabW       : UInt64 := 284
def subTabH       : UInt64 := 84

-- Standalone full-width button `5` (`BOOT 5G MODEM`, `x = 40..1304, y = 2024..2136`)
def bootModemBtnX : UInt64 := 40
def bootModemBtnY : UInt64 := 2024
def bootModemBtnW : UInt64 := 1264
def bootModemBtnH : UInt64 := 112

-- 32-bit ARGB8888 OLED palette (matches `SiloShell.lean`)
def colBg          : UInt64 := 0xFF0A101D
def colPanel       : UInt64 := 0xFF10192B
def colPanelInner  : UInt64 := 0xFF152238
def colBorder      : UInt64 := 0xFF23344E
def colEmerald     : UInt64 := 0xFF00FF9C
def colEmeraldDark : UInt64 := 0xFF0A3327
def colCyan        : UInt64 := 0xFF5CE1E6
def colCyanDark    : UInt64 := 0xFF0D2E38
def colAmber       : UInt64 := 0xFFFFD166
def colAmberDark   : UInt64 := 0xFF33280E
def colRed         : UInt64 := 0xFFFF5C5C
def colRedDark     : UInt64 := 0xFF381218
def colWhite       : UInt64 := 0xFFE6EDF3
def colMuted       : UInt64 := 0xFF7D93B0
def colPressFg     : UInt64 := 0xFF061019

/-! ## 3. Button Geometry & Deterministic Hit-Testing (`silo_radio_hit_test`) -/

def btnX (b : UInt64) : UInt64 :=
  if b == 0 || b == 2 then actCol0X
  else if b == 1 || b == 3 then actCol1X
  else if b == 4 then subTabX
  else if b == 5 then bootModemBtnX
  else 0

def btnY (b : UInt64) : UInt64 :=
  if b == 0 || b == 1 then actRow0Y
  else if b == 2 || b == 3 then actRow1Y
  else if b == 4 then subTabY
  else if b == 5 then bootModemBtnY
  else 0

def btnW (b : UInt64) : UInt64 :=
  if b <= 3 then actW
  else if b == 4 then subTabW
  else if b == 5 then bootModemBtnW
  else 0

def btnH (b : UInt64) : UInt64 :=
  if b <= 3 then actH
  else if b == 4 then subTabH
  else if b == 5 then bootModemBtnH
  else 0

def btnCenterX (b : UInt64) : UInt64 :=
  btnX b + (btnW b >>> 1)

def btnCenterY (b : UInt64) : UInt64 :=
  btnY b + (btnH b >>> 1)

def inRect (x y rx ry rw rh : UInt64) : Bool :=
  x >= rx && x < rx + rw && y >= ry && y < ry + rh

def inBtn (x y b : UInt64) : Bool :=
  inRect x y (btnX b) (btnY b) (btnW b) (btnH b)

def rectsOverlap (x1 y1 w1 h1 x2 y2 w2 h2 : UInt64) : Bool :=
  x1 < x2 + w2 && x2 < x1 + w1 && y1 < y2 + h2 && y2 < y1 + h1

def buttonsOverlap (i j : UInt64) : Bool :=
  rectsOverlap (btnX i) (btnY i) (btnW i) (btnH i)
               (btnX j) (btnY j) (btnW j) (btnH j)

def buttonInShellBounds (b : UInt64) : Bool :=
  btnW b > 0 && btnH b > 0 &&
  btnX b + btnW b <= displayWidth &&
  btnY b >= shellTopY &&
  btnY b + btnH b < shellBottomY

/-- Deterministic pure-Lean hit-testing for the Radio & Net dashboard buttons.
    Returns `0` (FETCH WEB), `1` (PROBE WIFI), `2` (WAKE MODEM), `3` (LOCK MODEM),
    `4` (BOOT LOG sub-tab), `5` (BOOT 5G MODEM), or `0xFF` on miss. -/
@[export silo_radio_hit_test]
def radioHitTest (x y : UInt32) : UInt32 :=
  let x64 := x.toUInt64
  let y64 := y.toUInt64
  if y64 < shellTopY || y64 >= shellBottomY || x64 >= displayWidth then
    btnNone.toUInt32
  else if inBtn x64 y64 0 then 0
  else if inBtn x64 y64 1 then 1
  else if inBtn x64 y64 2 then 2
  else if inBtn x64 y64 3 then 3
  else if inBtn x64 y64 4 then 4
  else if inBtn x64 y64 5 then 5
  else btnNone.toUInt32

/-- Returns packed `(x <<< 48) ||| (y <<< 32) ||| (w <<< 16) ||| h` for dirty-rect cache cleans. -/
@[export silo_radio_btn_bounds]
def radioBtnBounds (btnId : UInt32) : UInt64 :=
  let b := btnId.toUInt64
  if b > 5 then 0
  else
    ((btnX b &&& 0xFFFF) <<< 48) |||
    ((btnY b &&& 0xFFFF) <<< 32) |||
    ((btnW b &&& 0xFFFF) <<< 16) |||
    (btnH b &&& 0xFFFF)

/-! ### Kernel-Verified Layout & Hit-Test Proofs Over `Fin 6` (`decide`) -/

theorem radio_all_buttons_in_shell_bounds :
    ∀ b : Fin 6, buttonInShellBounds (UInt64.ofNat b.val) = true := by
  decide

theorem radio_buttons_never_overlap :
    ∀ i j : Fin 6, i ≠ j →
      buttonsOverlap (UInt64.ofNat i.val) (UInt64.ofNat j.val) = false := by
  decide

theorem radio_all_centers_hit_exact :
    ∀ b : Fin 6,
      let bu := UInt64.ofNat b.val
      radioHitTest (btnCenterX bu).toUInt32 (btnCenterY bu).toUInt32 = bu.toUInt32 := by
  decide

theorem radio_all_corners_hit_exact :
    ∀ b : Fin 6,
      let bu := UInt64.ofNat b.val
      radioHitTest (btnX bu).toUInt32 (btnY bu).toUInt32 = bu.toUInt32 ∧
      radioHitTest (btnX bu + btnW bu - 1).toUInt32
                   (btnY bu + btnH bu - 1).toUInt32 = bu.toUInt32 := by
  decide

theorem radio_chrome_cards_and_gaps_miss :
    radioHitTest 347 2286 = 0 ∧
    radioHitTest 494 336 = 4 ∧
    radioHitTest 188 336 = 0xFF ∧
    radioHitTest 810 336 = 0xFF ∧
    radioHitTest 1144 336 = 0xFF ∧
    radioHitTest 672 2080 = 5 ∧
    radioHitTest 672 0 = 0xFF ∧
    radioHitTest 672 200 = 0xFF ∧
    radioHitTest 672 600 = 0xFF ∧
    radioHitTest 672 1200 = 0xFF ∧
    radioHitTest 672 1800 = 0xFF ∧
    radioHitTest 672 2012 = 0xFF ∧
    radioHitTest 672 2148 = 0xFF ∧
    radioHitTest 20 2080 = 0xFF ∧
    radioHitTest 1320 2080 = 0xFF ∧
    radioHitTest 672 2280 = 0xFF ∧
    radioHitTest 347 2430 = 0xFF ∧
    radioHitTest 672 2800 = 0xFF := by
  decide

/-! ## 4. Pure Telemetry Word Decoders + `decide` Proofs -/

def wordStage (w : UInt64) : UInt64 := (w >>> 56) &&& 0xFF
def wordLtssm (w : UInt64) : UInt64 := (w >>> 48) &&& 0xFF
def wordFlags (w : UInt64) : UInt64 := (w >>> 32) &&& 0xFFFF
def wordDid   (w : UInt64) : UInt64 := (w >>> 16) &&& 0xFFFF
def wordVid   (w : UInt64) : UInt64 := w &&& 0xFFFF

theorem radio_telemetry_word_decode_exact :
    let wifiSample  : UInt64 := 0x05110001444114E4
    let modemSample : UInt64 := 0x06110001A540144D
    wordStage wifiSample = 0x05 ∧
    wordLtssm wifiSample = 0x11 ∧
    wordFlags wifiSample = 0x0001 ∧
    wordDid wifiSample = 0x4441 ∧
    wordVid wifiSample = 0x14E4 ∧
    wordStage modemSample = 0x06 ∧
    wordLtssm modemSample = 0x11 ∧
    wordFlags modemSample = 0x0001 ∧
    wordDid modemSample = 0xA540 ∧
    wordVid modemSample = 0x144D := by
  decide

/-! ## 5. Zero-Allocation Drawing & Division-Free Formatting Primitives -/

@[inline]
private def fillRect (x y w h color : UInt64) : BaseIO Unit :=
  fbFillRect x.toUInt32 y.toUInt32 w.toUInt32 h.toUInt32 color.toUInt32

@[inline]
private def drawCh (x y ch scale fg bg : UInt64) : BaseIO Unit :=
  fbDrawChar x.toUInt32 y.toUInt32 ch.toUInt32 scale.toUInt32 fg.toUInt32 bg.toUInt32

private def drawBorderBox (x y w h t fillCol borderCol : UInt64) : BaseIO Unit := do
  fillRect x y w h borderCol
  fillRect (x + t) (y + t) (w - (t <<< 1)) (h - (t <<< 1)) fillCol

@[inline]
private def pack4 (c0 c1 c2 c3 : UInt64) : UInt64 :=
  c0 ||| (c1 <<< 8) ||| (c2 <<< 16) ||| (c3 <<< 24)

@[inline]
private def pack8 (c0 c1 c2 c3 c4 c5 c6 c7 : UInt64) : UInt64 :=
  c0 ||| (c1 <<< 8) ||| (c2 <<< 16) ||| (c3 <<< 24) |||
  (c4 <<< 32) ||| (c5 <<< 40) ||| (c6 <<< 48) ||| (c7 <<< 56)

private partial def drawPackedLoop (x y step scale fg bg packed rem : UInt64) : BaseIO Unit := do
  if rem == 0 then return ()
  drawCh x y (packed &&& 0xFF) scale fg bg
  drawPackedLoop (x + step) y step scale fg bg (packed >>> 8) (rem - 1)

@[inline]
private def drawPacked (x y scale fg bg packed len : UInt64) : BaseIO Unit :=
  drawPackedLoop x y (scale <<< 3) scale fg bg packed len

private def hexDigitAscii (n : UInt64) : UInt64 :=
  let v := n &&& 0xF
  if v <= 9 then 0x30 + v else 0x37 + v -- '0'..'9', 'A'..'F'

private def drawHex2 (x y scale fg bg val : UInt64) : BaseIO Unit := do
  let step := scale <<< 3
  drawCh x y (hexDigitAscii (val >>> 4)) scale fg bg
  drawCh (x + step) y (hexDigitAscii val) scale fg bg

private def drawHex4 (x y scale fg bg val : UInt64) : BaseIO Unit := do
  let step := scale <<< 3
  drawCh x y (hexDigitAscii (val >>> 12)) scale fg bg
  drawCh (x + step) y (hexDigitAscii (val >>> 8)) scale fg bg
  drawCh (x + (step <<< 1)) y (hexDigitAscii (val >>> 4)) scale fg bg
  drawCh (x + (step <<< 1) + step) y (hexDigitAscii val) scale fg bg

private partial def countUnit (val unit acc : UInt64) : UInt64 :=
  if val >= unit && acc < 9 then
    countUnit (val - unit) unit (acc + 1)
  else
    acc

private partial def subUnit (val unit count : UInt64) : UInt64 :=
  if count == 0 then val
  else subUnit (val - unit) unit (count - 1)

private def drawDec3 (x y scale fg bg val : UInt64) : BaseIO Unit := do
  let step := scale <<< 3
  let v := if val <= 999 then val else 999
  let d2 := countUnit v 100 0
  let r2 := subUnit v 100 d2
  let d1 := countUnit r2 10 0
  let r1 := subUnit r2 10 d1
  drawCh x y (0x30 + d2) scale fg bg
  drawCh (x + step) y (0x30 + d1) scale fg bg
  drawCh (x + (step <<< 1)) y (0x30 + r1) scale fg bg

private def drawDec4 (x y scale fg bg val : UInt64) : BaseIO Unit := do
  let step := scale <<< 3
  let v := if val <= 9999 then val else 9999
  let d3 := countUnit v 1000 0
  let r3 := subUnit v 1000 d3
  let d2 := countUnit r3 100 0
  let r2 := subUnit r3 100 d2
  let d1 := countUnit r2 10 0
  let r1 := subUnit r2 10 d1
  drawCh x y (0x30 + d3) scale fg bg
  drawCh (x + step) y (0x30 + d2) scale fg bg
  drawCh (x + (step <<< 1)) y (0x30 + d1) scale fg bg
  drawCh (x + (step <<< 1) + step) y (0x30 + r1) scale fg bg

/-- Draws one decimal IPv4 octet (`0..255`) without leading zeros or division; returns next X. -/
private def drawOctet (x y scale fg bg oct : UInt64) : BaseIO UInt64 := do
  let step := scale <<< 3
  let v := oct &&& 0xFF
  let d2 := countUnit v 100 0
  let r2 := subUnit v 100 d2
  let d1 := countUnit r2 10 0
  let r1 := subUnit r2 10 d1
  if d2 > 0 then
    drawCh x y (0x30 + d2) scale fg bg
    drawCh (x + step) y (0x30 + d1) scale fg bg
    drawCh (x + (step <<< 1)) y (0x30 + r1) scale fg bg
    return x + (step <<< 1) + step
  else if d1 > 0 then
    drawCh x y (0x30 + d1) scale fg bg
    drawCh (x + step) y (0x30 + r1) scale fg bg
    return x + (step <<< 1)
  else
    drawCh x y (0x30 + r1) scale fg bg
    return x + step

/-- Draws a big-endian IPv4 `UInt32` (`a.b.c.d`) division-free at `(x, y)`. -/
private def drawIpv4Be (x y scale fg bg ipBe : UInt64) : BaseIO Unit := do
  let step := scale <<< 3
  let x1 ← drawOctet x y scale fg bg ((ipBe >>> 24) &&& 0xFF)
  drawCh x1 y 0x2E scale fg bg -- '.'
  let x2 ← drawOctet (x1 + step) y scale fg bg ((ipBe >>> 16) &&& 0xFF)
  drawCh x2 y 0x2E scale fg bg
  let x3 ← drawOctet (x2 + step) y scale fg bg ((ipBe >>> 8) &&& 0xFF)
  drawCh x3 y 0x2E scale fg bg
  let _ ← drawOctet (x3 + step) y scale fg bg (ipBe &&& 0xFF)

/-! ## 6. Dirty-Rect Single-Button Renderer (`silo_radio_draw_btn`) -/

/-- Redraws ONLY button `btnId ∈ 0..5` (`0=FETCH WEB`, `1=PROBE WIFI`, `2=WAKE MODEM`,
    `3=LOCK MODEM`, `4=BOOT LOG`, `5=BOOT 5G MODEM`) in normal (`pressed == 0`) or highlighted
    (`pressed != 0`) state. -/
@[export silo_radio_draw_btn]
def radioDrawBtn (btnId pressed : UInt32) : BaseIO Unit := do
  let b := btnId.toUInt64
  if b > 5 then return ()
  let x := btnX b
  let y := btnY b
  let w := btnW b
  let h := btnH b
  let isDown := pressed.toUInt64 != 0

  if b == btnFetchWeb then
    let bg := if isDown then colEmerald else colEmeraldDark
    let bd := if isDown then colWhite else colEmerald
    let fg := if isDown then colPressFg else colEmerald
    drawBorderBox x y w h 4 bg bd
    -- "FETCH WEB" (9 × 32 = 288 px at scale 4 -> x + 163, y + 110)
    drawPacked (x + 163) (y + 110) 4 fg bg
      (pack8 0x46 0x45 0x54 0x43 0x48 0x20 0x57 0x45) 8
    drawCh (x + 419) (y + 110) 0x42 4 fg bg -- 'B'
  else if b == btnProbeWifi then
    let bg := if isDown then colCyan else colCyanDark
    let bd := if isDown then colWhite else colCyan
    let fg := if isDown then colPressFg else colCyan
    drawBorderBox x y w h 4 bg bd
    -- "PROBE WIFI" (10 × 32 = 320 px at scale 4 -> x + 147, y + 110)
    drawPacked (x + 147) (y + 110) 4 fg bg
      (pack8 0x50 0x52 0x4F 0x42 0x45 0x20 0x57 0x49) 8
    drawPacked (x + 403) (y + 110) 4 fg bg (pack4 0x46 0x49 0x20 0x20) 2
  else if b == btnWakeModem then
    let bg := if isDown then colAmber else colAmberDark
    let bd := if isDown then colWhite else colAmber
    let fg := if isDown then colPressFg else colAmber
    drawBorderBox x y w h 4 bg bd
    -- "WAKE MODEM" (10 × 32 = 320 px at scale 4 -> x + 147, y + 110)
    drawPacked (x + 147) (y + 110) 4 fg bg
      (pack8 0x57 0x41 0x4B 0x45 0x20 0x4D 0x4F 0x44) 8
    drawPacked (x + 403) (y + 110) 4 fg bg (pack4 0x45 0x4D 0x20 0x20) 2
  else if b == btnLockModem then
    let bg := if isDown then colRed else colRedDark
    let bd := if isDown then colWhite else colRed
    let fg := if isDown then colPressFg else colRed
    drawBorderBox x y w h 4 bg bd
    -- "LOCK MODEM" (10 × 32 = 320 px at scale 4 -> x + 147, y + 110)
    drawPacked (x + 147) (y + 110) 4 fg bg
      (pack8 0x4C 0x4F 0x43 0x4B 0x20 0x4D 0x4F 0x44) 8
    drawPacked (x + 403) (y + 110) 4 fg bg (pack4 0x45 0x4D 0x20 0x20) 2
  else if b == btnBootLog then
    -- btnBootLog (4): compact sub-tab button (284 × 84)
    let bg := if isDown then colWhite else colPanelInner
    let bd := if isDown then colCyan else colBorder
    let fg := if isDown then colPressFg else colWhite
    drawBorderBox x y w h 3 bg bd
    -- "< BOOT LOG" (10 × 24 = 240 px at scale 3 -> x + 22, y + 30)
    drawPacked (x + 22) (y + 30) 3 fg bg
      (pack8 0x3C 0x20 0x42 0x4F 0x4F 0x54 0x20 0x4C) 8
    drawPacked (x + 214) (y + 30) 3 fg bg (pack4 0x4F 0x47 0x20 0x20) 2
  else
    -- btnBootModem (5): standalone full-width button (1264 × 112)
    let bg := if isDown then colEmerald else colEmeraldDark
    let bd := if isDown then colWhite else colEmerald
    let fg := if isDown then colPressFg else colEmerald
    drawBorderBox x y w h 4 bg bd
    -- "BOOT 5G MODEM" (13 × 32 = 416 px at scale 4 -> x + 424, y + 40)
    drawPacked (x + 424) (y + 40) 4 fg bg
      (pack8 0x42 0x4F 0x4F 0x54 0x20 0x35 0x47 0x20) 8
    drawPacked (x + 680) (y + 40) 4 fg bg
      (pack8 0x4D 0x4F 0x44 0x45 0x4D 0x20 0x20 0x20) 5

/-! ## 7. Hardware Cards & Full Dashboard Renderer (`silo_radio_draw`) -/

private def drawHeader (pressedBtn : UInt64) : BaseIO Unit := do
  -- Active left sub-tab pill: "RADIO & NET" (x = 40..336, y = 294..378)
  drawBorderBox 40 294 296 84 2 colCyanDark colCyan
  fillRect 42 370 292 6 colCyan
  drawPacked 56 320 3 colCyan colCyanDark
    (pack8 0x52 0x41 0x44 0x49 0x4F 0x20 0x26 0x20) 8 -- "RADIO & "
  drawPacked 248 320 3 colCyan colCyanDark
    (pack4 0x4E 0x45 0x54 0x20) 3                    -- "NET"
  radioDrawBtn btnBootLog.toUInt32 (if pressedBtn == btnBootLog then 1 else 0)

/-- Card 1 (`y = 404..944`): PURE-LEAN INTERNET (`SNT1` USB-C NAT). -/
private def drawInternetCard (netIp httpStatus netPkts : UInt64) : BaseIO Unit := do
  let httpOk := httpStatus == 200
  let cardBd := if httpOk then colEmerald else colBorder
  drawBorderBox 40 404 1264 540 3 colPanel cardBd

  -- Title: "PURE-LEAN INTERNET" (18 × 24 = 432 px at scale 3, x = 72, y = 438)
  drawPacked 72 438 3 colCyan colPanel
    (pack8 0x50 0x55 0x52 0x45 0x2D 0x4C 0x45 0x41) 8 -- "PURE-LEA"
  drawPacked 264 438 3 colCyan colPanel
    (pack8 0x4E 0x20 0x49 0x4E 0x54 0x45 0x52 0x4E) 8 -- "N INTERN"
  drawPacked 456 438 3 colCyan colPanel
    (pack4 0x45 0x54 0x20 0x20) 2                     -- "ET"

  -- Right status badge (x = 996, y = 424, w = 276, h = 58)
  let pBg := if httpOk then colEmeraldDark else if netPkts > 0 then colCyanDark else colPanelInner
  let pFg := if httpOk then colEmerald else if netPkts > 0 then colCyan else colMuted
  drawBorderBox 996 424 276 58 2 pBg pFg
  if httpOk then
    drawPacked 1038 441 3 pFg pBg
      (pack8 0x48 0x54 0x54 0x50 0x20 0x32 0x30 0x30) 8 -- "HTTP 200"
  else
    drawPacked 1038 441 3 pFg pBg
      (pack8 0x53 0x4E 0x54 0x31 0x20 0x4E 0x41 0x54) 8 -- "SNT1 NAT"

  fillRect 72 504 1200 2 colBorder

  -- Row 1: "LOCAL IP : 10.51.10.2"
  drawPacked 72 532 3 colMuted colPanel
    (pack8 0x4C 0x4F 0x43 0x41 0x4C 0x20 0x49 0x50) 8
  drawPacked 264 532 3 colMuted colPanel (pack4 0x20 0x3A 0x20 0x20) 3
  drawIpv4Be 336 532 3 colWhite colPanel 0x0A330A02 -- 10.51.10.2

  -- Row 2: "DNS IP   : a.b.c.d" (or "---.---.---.---")
  drawPacked 72 604 3 colMuted colPanel
    (pack8 0x44 0x4E 0x53 0x20 0x49 0x50 0x20 0x20) 8
  drawPacked 264 604 3 colMuted colPanel (pack4 0x20 0x3A 0x20 0x20) 3
  if netIp != 0 then
    drawIpv4Be 336 604 3 colEmerald colPanel netIp
  else
    drawPacked 336 604 3 colMuted colPanel
      (pack8 0x2D 0x2D 0x2D 0x2E 0x2D 0x2D 0x2D 0x2E) 8
    drawPacked 528 604 3 colMuted colPanel
      (pack8 0x2D 0x2D 0x2D 0x2E 0x2D 0x2D 0x2D 0x20) 7

  -- Row 3: "HTTP     : 200      PKTS : 0004"
  drawPacked 72 676 3 colMuted colPanel
    (pack8 0x48 0x54 0x54 0x50 0x20 0x20 0x20 0x20) 8
  drawPacked 264 676 3 colMuted colPanel (pack4 0x20 0x3A 0x20 0x20) 3
  if httpStatus != 0 then
    let stCol :=
      if httpStatus == 200 then colEmerald
      else if httpStatus >= 300 && httpStatus < 400 then colCyan
      else colAmber
    drawDec3 336 676 3 stCol colPanel httpStatus
  else
    drawPacked 336 676 3 colMuted colPanel (pack4 0x2D 0x2D 0x2D 0x20) 3
  drawPacked 552 676 3 colMuted colPanel
    (pack8 0x50 0x4B 0x54 0x53 0x20 0x3A 0x20 0x20) 7 -- "PKTS : "
  drawDec4 720 676 3 colWhite colPanel netPkts

  -- Row 4: Live response status banner (x = 72, y = 752, w = 1200, h = 76)
  let sBg := if httpOk then colEmeraldDark else if netIp != 0 || netPkts > 0 then colCyanDark else colPanelInner
  let sFg := if httpOk then colEmerald else if netIp != 0 || netPkts > 0 then colCyan else colMuted
  drawBorderBox 72 752 1200 76 2 sBg sFg
  if httpOk then
    -- "ONLINE: HTTP 200 OK VIA SNT1 NAT"
    drawPacked 104 778 3 sFg sBg (pack8 0x4F 0x4E 0x4C 0x49 0x4E 0x45 0x3A 0x20) 8
    drawPacked 296 778 3 sFg sBg (pack8 0x48 0x54 0x54 0x50 0x20 0x32 0x30 0x30) 8
    drawPacked 488 778 3 sFg sBg (pack8 0x20 0x4F 0x4B 0x20 0x56 0x49 0x41 0x20) 8
    drawPacked 680 778 3 sFg sBg (pack8 0x53 0x4E 0x54 0x31 0x20 0x4E 0x41 0x54) 8
  else if httpStatus != 0 then
    -- "HTTP STATUS RECEIVED VIA SNT1"
    drawPacked 104 778 3 sFg sBg (pack8 0x48 0x54 0x54 0x50 0x20 0x53 0x54 0x41) 8
    drawPacked 296 778 3 sFg sBg (pack8 0x54 0x55 0x53 0x20 0x52 0x45 0x43 0x56) 8
    drawPacked 488 778 3 sFg sBg (pack8 0x20 0x56 0x49 0x41 0x20 0x53 0x4E 0x54) 8
    drawCh 680 778 0x31 3 sFg sBg
  else if netIp != 0 then
    -- "DNS RESOLVED - READY FOR HTTP"
    drawPacked 104 778 3 sFg sBg (pack8 0x44 0x4E 0x53 0x20 0x52 0x45 0x53 0x4F) 8
    drawPacked 296 778 3 sFg sBg (pack8 0x4C 0x56 0x45 0x44 0x20 0x2D 0x20 0x52) 8
    drawPacked 488 778 3 sFg sBg (pack8 0x45 0x41 0x44 0x59 0x20 0x46 0x4F 0x52) 8
    drawPacked 680 778 3 sFg sBg (pack8 0x20 0x48 0x54 0x54 0x50 0x20 0x20 0x20) 5
  else if netPkts > 0 then
    -- "SNT1 TUNNEL LIVE - TAP FETCH WEB"
    drawPacked 104 778 3 sFg sBg (pack8 0x53 0x4E 0x54 0x31 0x20 0x54 0x55 0x4E) 8
    drawPacked 296 778 3 sFg sBg (pack8 0x4E 0x45 0x4C 0x20 0x4C 0x49 0x56 0x45) 8
    drawPacked 488 778 3 sFg sBg (pack8 0x20 0x2D 0x20 0x46 0x45 0x54 0x43 0x48) 8
    drawPacked 680 778 3 sFg sBg (pack4 0x20 0x57 0x45 0x42) 4
  else
    -- "IDLE - TAP FETCH WEB FOR DNS+HTTP"
    drawPacked 104 778 3 sFg sBg (pack8 0x49 0x44 0x4C 0x45 0x20 0x2D 0x20 0x54) 8
    drawPacked 296 778 3 sFg sBg (pack8 0x41 0x50 0x20 0x46 0x45 0x54 0x43 0x48) 8
    drawPacked 488 778 3 sFg sBg (pack8 0x20 0x57 0x45 0x42 0x20 0x42 0x45 0x4C) 8
    drawPacked 680 778 3 sFg sBg (pack4 0x4F 0x57 0x20 0x20) 2

  -- Footer hint (scale 2, y = 868): "USB-C BULK 18D1:5110 | GW 10.51.10.1"
  drawPacked 72 868 2 colMuted colPanel (pack8 0x55 0x53 0x42 0x2D 0x43 0x20 0x42 0x55) 8
  drawPacked 200 868 2 colMuted colPanel (pack8 0x4C 0x4B 0x20 0x31 0x38 0x44 0x31 0x3A) 8
  drawPacked 328 868 2 colMuted colPanel (pack8 0x35 0x31 0x31 0x30 0x20 0x7C 0x20 0x47) 8
  drawPacked 456 868 2 colMuted colPanel (pack8 0x57 0x20 0x31 0x30 0x2E 0x35 0x31 0x2E) 8
  drawPacked 584 868 2 colMuted colPanel (pack4 0x31 0x30 0x2E 0x31) 4

/-- Card 2 (`y = 972..1512`): WI-FI 7 (`BCM4390` PCIe1 / HSI2). -/
private def drawWifiCard (wifiWord : UInt64) : BaseIO Unit := do
  let stage := wordStage wifiWord
  let ltssm := wordLtssm wifiWord
  let flags := wordFlags wifiWord
  let did   := wordDid wifiWord
  let vid   := wordVid wifiWord
  let isL0  := ltssm == ltssmL0
  let phyOn := isL0 || ((flags &&& 1) != 0) || stage >= 2

  let cardBd := if isL0 then colEmerald else colBorder
  drawBorderBox 40 972 1264 540 3 colPanel cardBd

  -- Title: "WI-FI 7  BCM4390"
  drawPacked 72 1006 3 colCyan colPanel (pack8 0x57 0x49 0x2D 0x46 0x49 0x20 0x37 0x20) 8
  drawPacked 264 1006 3 colCyan colPanel (pack8 0x20 0x42 0x43 0x4D 0x34 0x33 0x39 0x30) 8

  -- Right PHY/Link badge (x = 996, y = 992, w = 276, h = 58)
  let pBg := if isL0 then colEmeraldDark else if phyOn then colCyanDark else colAmberDark
  let pFg := if isL0 then colEmerald else if phyOn then colCyan else colAmber
  drawBorderBox 996 992 276 58 2 pBg pFg
  if isL0 then
    drawPacked 1050 1009 3 pFg pBg (pack8 0x4C 0x49 0x4E 0x4B 0x20 0x4C 0x30 0x20) 7 -- "LINK L0"
  else if phyOn then
    drawPacked 1062 1009 3 pFg pBg (pack8 0x50 0x48 0x59 0x20 0x4F 0x4E 0x20 0x20) 6 -- "PHY ON"
  else
    drawPacked 1038 1009 3 pFg pBg (pack8 0x49 0x53 0x4F 0x4C 0x41 0x54 0x45 0x44) 8 -- "ISOLATED"

  fillRect 72 1072 1200 2 colBorder

  -- Row 1: "PCIE1 PHY : ON / ISOLATED"
  drawPacked 72 1102 3 colMuted colPanel (pack8 0x50 0x43 0x49 0x45 0x31 0x20 0x50 0x48) 8
  drawPacked 264 1102 3 colMuted colPanel (pack4 0x59 0x20 0x3A 0x20) 4
  if phyOn then
    drawPacked 360 1102 3 colEmerald colPanel (pack8 0x4F 0x4E 0x20 0x28 0x48 0x53 0x49 0x32) 8 -- "ON (HSI2"
    drawCh 552 1102 0x29 3 colEmerald colPanel
  else
    drawPacked 360 1102 3 colAmber colPanel (pack8 0x49 0x53 0x4F 0x4C 0x41 0x54 0x45 0x44) 8

  -- Row 2: "LTSSM     : 0xXX (L0 UP / DOWN)"
  drawPacked 72 1176 3 colMuted colPanel (pack8 0x4C 0x54 0x53 0x53 0x4D 0x20 0x20 0x20) 8
  drawPacked 264 1176 3 colMuted colPanel (pack4 0x20 0x20 0x3A 0x20) 4
  let lCol := if isL0 then colEmerald else colWhite
  drawPacked 360 1176 3 lCol colPanel (pack4 0x30 0x78 0x20 0x20) 2
  drawHex2 408 1176 3 lCol colPanel ltssm
  if isL0 then
    drawPacked 480 1176 3 colEmerald colPanel (pack8 0x28 0x4C 0x30 0x20 0x55 0x50 0x29 0x20) 7
  else
    drawPacked 480 1176 3 colMuted colPanel (pack8 0x28 0x44 0x4F 0x57 0x4E 0x29 0x20 0x20) 6

  -- Row 3: "VID : DID : 14E4:XXXX"
  drawPacked 72 1250 3 colMuted colPanel (pack8 0x56 0x49 0x44 0x20 0x3A 0x20 0x44 0x49) 8
  drawPacked 264 1250 3 colMuted colPanel (pack4 0x44 0x20 0x3A 0x20) 4
  let idCol := if vid == vidBroadcom then colEmerald else colMuted
  drawHex4 360 1250 3 idCol colPanel vid
  drawCh 456 1250 0x3A 3 idCol colPanel -- ':'
  drawHex4 480 1250 3 idCol colPanel did

  -- Row 4: "STAGE     : 0xXX   S2MPU_HSI2: V9"
  drawPacked 72 1326 3 colMuted colPanel (pack8 0x53 0x54 0x41 0x47 0x45 0x20 0x20 0x20) 8
  drawPacked 264 1326 3 colMuted colPanel (pack4 0x20 0x20 0x3A 0x20) 4
  drawPacked 360 1326 3 colWhite colPanel (pack4 0x30 0x78 0x20 0x20) 2
  drawHex2 408 1326 3 colWhite colPanel stage
  drawPacked 528 1326 3 colMuted colPanel (pack8 0x53 0x32 0x4D 0x50 0x55 0x5F 0x48 0x32) 8 -- "S2MPU_H2"
  drawPacked 720 1326 3 colCyan colPanel (pack4 0x3A 0x56 0x39 0x20) 3                    -- ":V9"

  -- Footer hint (scale 2, y = 1434)
  drawPacked 72 1434 2 colMuted colPanel (pack8 0x50 0x4D 0x55 0x20 0x30 0x78 0x31 0x35) 8
  drawPacked 200 1434 2 colMuted colPanel (pack8 0x34 0x36 0x33 0x45 0x43 0x38 0x20 0x7C) 8
  drawPacked 328 1434 2 colMuted colPanel (pack8 0x20 0x42 0x52 0x4F 0x41 0x44 0x43 0x4F) 8
  drawPacked 456 1434 2 colMuted colPanel (pack8 0x4D 0x20 0x30 0x78 0x31 0x34 0x45 0x34) 8

/-- Card 3 (`y = 1540..2000`): 5G MODEM (`EXYNOS 5400` PCIe0 / HSI1 + `S2MPU v9`). -/
private def drawModemCard (modemWord s2mpuMode : UInt64) : BaseIO Unit := do
  let stage := wordStage modemWord
  let ltssm := wordLtssm modemWord
  let flags := wordFlags modemWord
  let did   := wordDid modemWord
  let vid   := wordVid modemWord
  let isL0  := ltssm == ltssmL0
  let cpAct := isL0 || ((flags &&& 1) != 0) || vid == vidSamsung

  let cardBd :=
    if s2mpuMode == s2mpuLocked then colRed
    else if s2mpuMode == s2mpuCaged2Mb then colCyan
    else colAmber
  drawBorderBox 40 1540 1264 460 3 colPanel cardBd

  -- Title: "5G MODEM  EXYNOS 5400"
  drawPacked 72 1574 3 colAmber colPanel (pack8 0x35 0x47 0x20 0x4D 0x4F 0x44 0x45 0x4D) 8
  drawPacked 264 1574 3 colAmber colPanel (pack8 0x20 0x20 0x45 0x58 0x59 0x4E 0x4F 0x53) 8
  drawPacked 456 1574 3 colAmber colPanel (pack8 0x20 0x35 0x34 0x30 0x30 0x20 0x20 0x20) 5

  -- Right S2MPU v9 firewall badge (x = 956, y = 1560, w = 316, h = 58)
  let bBg :=
    if s2mpuMode == s2mpuLocked then colRedDark
    else if s2mpuMode == s2mpuCaged2Mb then colCyanDark
    else colAmberDark
  let bFg :=
    if s2mpuMode == s2mpuLocked then colRed
    else if s2mpuMode == s2mpuCaged2Mb then colCyan
    else colAmber
  drawBorderBox 956 1560 316 58 2 bBg bFg
  if s2mpuMode == s2mpuLocked then
    drawPacked 1042 1577 3 bFg bBg (pack8 0x4C 0x4F 0x43 0x4B 0x45 0x44 0x20 0x20) 6 -- "LOCKED"
  else if s2mpuMode == s2mpuCaged2Mb then
    -- "CAGED 2MB" (9 × 24 = 216 px -> x = 1006)
    drawPacked 1006 1577 3 bFg bBg (pack8 0x43 0x41 0x47 0x45 0x44 0x20 0x32 0x4D) 8
    drawCh 1198 1577 0x42 3 bFg bBg
  else
    -- "OPEN WARN" (9 × 24 = 216 px -> x = 1006)
    drawPacked 1006 1577 3 bFg bBg (pack8 0x4F 0x50 0x45 0x4E 0x20 0x57 0x41 0x52) 8
    drawCh 1198 1577 0x4E 3 bFg bBg

  fillRect 72 1640 1200 2 colBorder

  -- Row 1: "S2MPU V9  : DENY ALL / CAGED 2MB / OPEN WARN"
  drawPacked 72 1670 3 colMuted colPanel (pack8 0x53 0x32 0x4D 0x50 0x55 0x20 0x56 0x39) 8
  drawPacked 264 1670 3 colMuted colPanel (pack4 0x20 0x20 0x3A 0x20) 4
  if s2mpuMode == s2mpuLocked then
    drawPacked 360 1670 3 colRed colPanel (pack8 0x44 0x45 0x4E 0x59 0x20 0x41 0x4C 0x4C) 8
    drawPacked 552 1670 3 colRed colPanel (pack8 0x20 0x28 0x30 0x20 0x44 0x4D 0x41 0x29) 8
  else if s2mpuMode == s2mpuCaged2Mb then
    drawPacked 360 1670 3 colCyan colPanel (pack8 0x32 0x4D 0x42 0x20 0x44 0x4D 0x41 0x20) 8
    drawPacked 552 1670 3 colCyan colPanel (pack8 0x53 0x41 0x4E 0x44 0x42 0x4F 0x58 0x20) 7
  else
    drawPacked 360 1670 3 colAmber colPanel (pack8 0x4F 0x50 0x45 0x4E 0x20 0x57 0x41 0x52) 8
    drawPacked 552 1670 3 colAmber colPanel (pack4 0x4E 0x21 0x20 0x20) 2

  -- Row 2: "CP_ACTIVE : HIGH (AWAKE) / LOW (SLEEP)"
  drawPacked 72 1744 3 colMuted colPanel (pack8 0x43 0x50 0x5F 0x41 0x43 0x54 0x49 0x56) 8
  drawPacked 264 1744 3 colMuted colPanel (pack4 0x45 0x20 0x3A 0x20) 4
  if cpAct then
    drawPacked 360 1744 3 colEmerald colPanel (pack8 0x48 0x49 0x47 0x48 0x20 0x28 0x41 0x57) 8
    drawPacked 552 1744 3 colEmerald colPanel (pack4 0x41 0x4B 0x45 0x29) 4
  else
    drawPacked 360 1744 3 colMuted colPanel (pack8 0x4C 0x4F 0x57 0x20 0x28 0x53 0x4C 0x45) 8
    drawPacked 552 1744 3 colMuted colPanel (pack4 0x45 0x50 0x29 0x20) 3

  -- Row 3: "LTSSM     : 0xXX (L0 UP / DOWN)  STG:0xXX"
  drawPacked 72 1818 3 colMuted colPanel (pack8 0x4C 0x54 0x53 0x53 0x4D 0x20 0x20 0x20) 8
  drawPacked 264 1818 3 colMuted colPanel (pack4 0x20 0x20 0x3A 0x20) 4
  let lCol := if isL0 then colEmerald else colWhite
  drawPacked 360 1818 3 lCol colPanel (pack4 0x30 0x78 0x20 0x20) 2
  drawHex2 408 1818 3 lCol colPanel ltssm
  if isL0 then
    drawPacked 480 1818 3 colEmerald colPanel (pack8 0x28 0x4C 0x30 0x20 0x55 0x50 0x29 0x20) 7
  else
    drawPacked 480 1818 3 colMuted colPanel (pack8 0x28 0x44 0x4F 0x57 0x4E 0x29 0x20 0x20) 6
  drawPacked 696 1818 3 colMuted colPanel (pack8 0x53 0x54 0x47 0x3A 0x30 0x78 0x20 0x20) 6
  drawHex2 840 1818 3 colWhite colPanel stage

  -- Row 4: "VID : DID : 144D:XXXX"
  drawPacked 72 1894 3 colMuted colPanel (pack8 0x56 0x49 0x44 0x20 0x3A 0x20 0x44 0x49) 8
  drawPacked 264 1894 3 colMuted colPanel (pack4 0x44 0x20 0x3A 0x20) 4
  let idCol := if vid == vidSamsung then colEmerald else colMuted
  drawHex4 360 1894 3 idCol colPanel vid
  drawCh 456 1894 0x3A 3 idCol colPanel
  drawHex4 480 1894 3 idCol colPanel did

  -- Footer hint (scale 2, y = 1952, inside card bottom y = 2000)
  drawPacked 72 1952 2 colMuted colPanel (pack8 0x53 0x32 0x4D 0x50 0x55 0x20 0x30 0x78) 8
  drawPacked 200 1952 2 colMuted colPanel (pack8 0x31 0x32 0x30 0x39 0x30 0x30 0x30 0x30) 8
  drawPacked 328 1952 2 colMuted colPanel (pack8 0x20 0x7C 0x20 0x53 0x41 0x4D 0x53 0x55) 8
  drawPacked 456 1952 2 colMuted colPanel (pack8 0x4E 0x47 0x20 0x30 0x78 0x31 0x34 0x34) 8
  drawCh 584 1952 0x44 2 colMuted colPanel -- 'D'

private partial def drawActionBtnsLoop (b pressedBtn : UInt64) : BaseIO Unit := do
  if b >= 4 then return ()
  radioDrawBtn b.toUInt32 (if b == pressedBtn then 1 else 0)
  drawActionBtnsLoop (b + 1) pressedBtn

/-- Renders the complete Radio & Net Dashboard strictly inside Track 1's Phone Shell body
    (`x ∈ [0, 1344)`, `y ∈ [276, 2732)`). Never touches the status bar (`170..268`) or dock (`2740..2956`). -/
@[export silo_radio_draw]
def radioDraw
    (netIp httpStatus netPkts : UInt32)
    (wifiWord modemWord : UInt64)
    (s2mpuMode pressedBtn : UInt32) : BaseIO Unit := do
  -- Clear ONLY the Shell app body (`y = 276..2732`)
  fillRect 0 shellTopY displayWidth shellHeight colBg
  let pBtn := pressedBtn.toUInt64
  drawHeader pBtn
  drawInternetCard netIp.toUInt64 httpStatus.toUInt64 netPkts.toUInt64
  drawWifiCard wifiWord
  drawModemCard modemWord s2mpuMode.toUInt64
  radioDrawBtn btnBootModem.toUInt32 (if pBtn == btnBootModem then 1 else 0)
  drawActionBtnsLoop 0 pBtn

end SiloRadioUi
