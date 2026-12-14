/-! # SiloShell — Pure Lean 4 Unified Phone Shell (Persistent Status Bar + 5-App Bottom Dock)

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`)
Display: 1344 × 2992 OLED, 32-bit `ARGB8888`, punch-hole camera at `y = 0..150`
         (ALL chrome strictly at `y >= 170`).

Vertical layout (disjoint zones enabling tear-free dirty-rect redraws):
  - `y = 0..169`    : Punch-hole camera safe band (untouched)
  - `y = 170..268`  : Persistent top status bar (`SILO OS`, VAULT, UFS, USB, NET, MSG, UP, BAT%)
  - `y = 276..2732` : App content canvas (`silo_shell_draw_app_bg` clears ONLY this region)
  - `y = 2740..2956`: Persistent 5-app bottom dock (`PHONE | BEEPER | CAM | VAULT | SYS`)

Freestanding ARM64 EL2 invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` / heap allocations in compiled C (`UInt32` / `UInt64` / `Bool`).
  - Narrow framebuffer externs: `el2_fb_fill_rect`, `el2_fb_draw_char` (shared with `SiloPhoneUi.lean`).
  - Kernel-checked `decide` proofs that dock buttons never overlap, every button center & corner hits
    its exact app ID (`0..4`), and all dock buttons stay strictly inside `x ∈ [0, 1344)` & `y ∈ [2740, 2992)`.
-/

namespace SiloShell

/-! ## 1. Narrow Framebuffer Boundary (implemented in `pixel_main.c`) -/

@[extern "el2_fb_fill_rect"]
opaque fbFillRect (x y w h color : UInt32) : BaseIO Unit

@[extern "el2_fb_draw_char"]
opaque fbDrawChar (x y ch scale fg bg : UInt32) : BaseIO Unit

/-! ## 2. Display Geometry, App IDs, Status Flags & OLED Palette -/

def displayWidth  : UInt64 := 1344
def displayHeight : UInt64 := 2992
def safeTopY      : UInt64 := 170

-- Shell chrome vertical bands
def statusTopY    : UInt64 := 170
def statusHeight  : UInt64 := 98    -- y = 170..268
def appTopY       : UInt64 := 276
def appHeight     : UInt64 := 2456  -- y = 276..2732
def dockTopY      : UInt64 := 2740
def dockHeight    : UInt64 := 216   -- y = 2740..2956

-- App IDs (`0..4` valid dock buttons, `0xFF` = miss)
def appPhone      : UInt64 := 0
def appBeeper     : UInt64 := 1
def appCam        : UInt64 := 2
def appVault      : UInt64 := 3
def appSys        : UInt64 := 4
def appNone       : UInt64 := 0xFF

-- Status bar flag bits (`flags : UInt32`)
def flagVaultUnlocked : UInt64 := 0x01
def flagUfsOnline     : UInt64 := 0x02
def flagUsbOnline     : UInt64 := 0x04
def flagNetOnline     : UInt64 := 0x08
def flagBattCharging  : UInt64 := 0x10

theorem status_flags_disjoint :
    (flagBattCharging &&&
      (flagVaultUnlocked ||| flagUfsOnline ||| flagUsbOnline ||| flagNetOnline)) = 0 := by
  decide

-- 5 symmetric dock buttons: 5 × 240 + 4 × 24 = 1296 px, centered in 1344 px (margin = 24 px)
def dockBtnW      : UInt64 := 240
def dockBtnH      : UInt64 := 172
def dockBtnYVal   : UInt64 := 2762  -- y = 2762..2934 (strictly inside [2740, 2956])
def dockBtn0X     : UInt64 := 24
def dockBtn1X     : UInt64 := 288
def dockBtn2X     : UInt64 := 552
def dockBtn3X     : UInt64 := 816
def dockBtn4X     : UInt64 := 1080

-- 32-bit ARGB8888 OLED palette (matches `SiloPhoneUi.lean` & `pixel_main.c`)
def colBg          : UInt64 := 0xFF0A101D
def colChrome      : UInt64 := 0xFF0D1526
def colPanel       : UInt64 := 0xFF131F36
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

/-! ## 3. Dock Button Geometry & Deterministic Hit-Testing -/

/-- Left X coordinate of dock button `a ∈ 0..4`. -/
def dockBtnX (a : UInt64) : UInt64 :=
  if a == 0 then dockBtn0X
  else if a == 1 then dockBtn1X
  else if a == 2 then dockBtn2X
  else if a == 3 then dockBtn3X
  else if a == 4 then dockBtn4X
  else 0

/-- Top Y coordinate of dock button `a ∈ 0..4`. -/
def dockBtnY (a : UInt64) : UInt64 :=
  if a <= 4 then dockBtnYVal else 0

/-- Width of dock button `a ∈ 0..4`. -/
def dockBtnWidth (a : UInt64) : UInt64 :=
  if a <= 4 then dockBtnW else 0

/-- Height of dock button `a ∈ 0..4`. -/
def dockBtnHeight (a : UInt64) : UInt64 :=
  if a <= 4 then dockBtnH else 0

def dockCenterX (a : UInt64) : UInt64 :=
  dockBtnX a + (dockBtnWidth a >>> 1)

def dockCenterY (a : UInt64) : UInt64 :=
  dockBtnY a + (dockBtnHeight a >>> 1)

def inRect (x y rx ry rw rh : UInt64) : Bool :=
  x >= rx && x < rx + rw && y >= ry && y < ry + rh

def inDockBtn (x y a : UInt64) : Bool :=
  inRect x y (dockBtnX a) (dockBtnY a) (dockBtnWidth a) (dockBtnHeight a)

def rectsOverlap (x1 y1 w1 h1 x2 y2 w2 h2 : UInt64) : Bool :=
  x1 < x2 + w2 && x2 < x1 + w1 && y1 < y2 + h2 && y2 < y1 + h1

def dockButtonsOverlap (i j : UInt64) : Bool :=
  rectsOverlap (dockBtnX i) (dockBtnY i) (dockBtnWidth i) (dockBtnHeight i)
               (dockBtnX j) (dockBtnY j) (dockBtnWidth j) (dockBtnHeight j)

def dockButtonInSafeBounds (a : UInt64) : Bool :=
  dockBtnWidth a > 0 && dockBtnHeight a > 0 &&
  dockBtnX a + dockBtnWidth a <= displayWidth &&
  dockBtnY a >= dockTopY &&
  dockBtnY a + dockBtnHeight a < displayHeight

/-- Deterministic pure-Lean hit-testing for the 5-app bottom dock (`y = 2740..2956`).
    Returns `0` (PHONE), `1` (BEEPER), `2` (CAM), `3` (VAULT), `4` (SYS), or `0xFF` on miss. -/
@[export silo_shell_dock_hit_test]
def dockHitTest (x y : UInt32) : UInt32 :=
  let x64 := x.toUInt64
  let y64 := y.toUInt64
  if y64 < dockBtnYVal || y64 >= dockBtnYVal + dockBtnH || x64 < dockBtn0X || x64 >= dockBtn4X + dockBtnW then
    appNone.toUInt32
  else if inDockBtn x64 y64 0 then 0
  else if inDockBtn x64 y64 1 then 1
  else if inDockBtn x64 y64 2 then 2
  else if inDockBtn x64 y64 3 then 3
  else if inDockBtn x64 y64 4 then 4
  else appNone.toUInt32

/-! ### Kernel-Verified Dock Layout & Hit-Test Proofs (`decide`) -/

theorem all_dock_centers_hit_exact_app :
    ∀ a : Fin 5,
      dockHitTest (dockCenterX (UInt64.ofNat a.val)).toUInt32
                  (dockCenterY (UInt64.ofNat a.val)).toUInt32 =
        (UInt64.ofNat a.val).toUInt32 := by
  decide

theorem all_dock_corners_hit_exact_app :
    ∀ a : Fin 5,
      let au := UInt64.ofNat a.val
      dockHitTest (dockBtnX au).toUInt32 (dockBtnY au).toUInt32 = au.toUInt32 ∧
      dockHitTest (dockBtnX au + dockBtnWidth au - 1).toUInt32
                  (dockBtnY au + dockBtnHeight au - 1).toUInt32 = au.toUInt32 := by
  decide

theorem dock_buttons_never_overlap :
    ∀ i j : Fin 5, i ≠ j →
      dockButtonsOverlap (UInt64.ofNat i.val) (UInt64.ofNat j.val) = false := by
  decide

theorem all_dock_buttons_in_safe_bounds :
    ∀ a : Fin 5, dockButtonInSafeBounds (UInt64.ofNat a.val) = true := by
  decide

theorem status_app_and_gaps_miss_dock :
    dockHitTest 144 0 = 0xFF ∧
    dockHitTest 144 200 = 0xFF ∧
    dockHitTest 672 1500 = 0xFF ∧
    dockHitTest 672 2732 = 0xFF ∧
    dockHitTest 276 2848 = 0xFF ∧
    dockHitTest 540 2848 = 0xFF ∧
    dockHitTest 804 2848 = 0xFF ∧
    dockHitTest 1068 2848 = 0xFF := by
  decide

/-! ## 4. Zero-Allocation Drawing Helpers -/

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

private partial def countUnit (val unit acc : UInt64) : UInt64 :=
  if val >= unit && acc < 9 then
    countUnit (val - unit) unit (acc + 1)
  else
    acc

private partial def subUnit (val unit count : UInt64) : UInt64 :=
  if count == 0 then val
  else subUnit (val - unit) unit (count - 1)

private def drawDec2 (x y scale fg bg val : UInt64) : BaseIO Unit := do
  let step := scale <<< 3
  let v := if val <= 99 then val else 99
  let d1 := countUnit v 10 0
  let r1 := subUnit v 10 d1
  drawCh x y (0x30 + d1) scale fg bg
  drawCh (x + step) y (0x30 + r1) scale fg bg

private def drawDec3Spaced (x y scale fg bg val : UInt64) : BaseIO Unit := do
  let step := scale <<< 3
  let v := if val <= 999 then val else 999
  let d2 := countUnit v 100 0
  let r2 := subUnit v 100 d2
  let d1 := countUnit r2 10 0
  let r1 := subUnit r2 10 d1
  let c2 := if d2 == 0 then 0x20 else 0x30 + d2
  let c1 := if d2 == 0 && d1 == 0 then 0x20 else 0x30 + d1
  drawCh x y c2 scale fg bg
  drawCh (x + step) y c1 scale fg bg
  drawCh (x + (step <<< 1)) y (0x30 + r1) scale fg bg

/-- Draws uptime formatted as `MM:SS` (clamped at `99:59` = `5999` s) without division/modulo. -/
private def drawUptimeMmSs (x y scale fg bg sec : UInt64) : BaseIO Unit := do
  let step := scale <<< 3
  let clamped := if sec <= 5999 then sec else 5999
  let m10 := countUnit clamped 600 0
  let rem1 := subUnit clamped 600 m10
  let m1 := countUnit rem1 60 0
  let rem2 := subUnit rem1 60 m1
  let s10 := countUnit rem2 10 0
  let s1 := subUnit rem2 10 s10
  drawCh x y (0x30 + m10) scale fg bg
  drawCh (x + step) y (0x30 + m1) scale fg bg
  drawCh (x + (step <<< 1)) y 0x3A scale fg bg -- ':'
  drawCh (x + (step <<< 1) + step) y (0x30 + s10) scale fg bg
  drawCh (x + (step <<< 2)) y (0x30 + s1) scale fg bg

/-! ## 5. Persistent Top Status Bar (`y = 170..268`) -/

/-- Dirty-rect redraw of ONLY the persistent top status bar (`y = 170..268`).
    Never erases app content (`y = 276..2732`) or bottom dock (`y = 2740..2956`). -/
@[export silo_shell_draw_status_bar]
def drawStatusBar (batteryPct flags unreadCount uptimeSec : UInt32) : BaseIO Unit := do
  let bat := batteryPct.toUInt64
  let flg := flags.toUInt64
  let unr := unreadCount.toUInt64
  let ups := uptimeSec.toUInt64

  -- Top 4px emerald hairline + dark chrome backdrop + bottom 2px divider (y = 170..268)
  fillRect 0 statusTopY displayWidth 4 colEmerald
  fillRect 0 (statusTopY + 4) displayWidth 92 colChrome
  fillRect 0 (statusTopY + 96) displayWidth 2 colBorder

  -- 1. Brand label "SILO OS" (scale 3 -> 7 × 24 = 168 px, x = 24..192, y = 208)
  drawPacked 24 208 3 colEmerald colChrome
    (pack8 0x53 0x49 0x4C 0x4F 0x20 0x4F 0x53 0x20) 7

  -- 2. VAULT pill (x = 212, y = 192, w = 136, h = 54)
  let vOk := (flg &&& flagVaultUnlocked) != 0
  let vBg := if vOk then colEmeraldDark else colAmberDark
  let vFg := if vOk then colEmerald else colAmber
  drawBorderBox 212 192 136 54 2 vBg vFg
  if vOk then
    drawPacked 232 211 2 vFg vBg (pack8 0x56 0x4C 0x54 0x3A 0x4F 0x4B 0x20 0x20) 6 -- "VLT:OK"
  else
    drawPacked 232 211 2 vFg vBg (pack8 0x56 0x4C 0x54 0x3A 0x4C 0x4B 0x20 0x20) 6 -- "VLT:LK"

  -- 3. UFS pill (x = 360, y = 192, w = 124, h = 54)
  let uOk := (flg &&& flagUfsOnline) != 0
  let uBg := if uOk then colEmeraldDark else colPanel
  let uFg := if uOk then colEmerald else colMuted
  drawBorderBox 360 192 124 54 2 uBg uFg
  if uOk then
    drawPacked 374 211 2 uFg uBg (pack8 0x55 0x46 0x53 0x3A 0x4F 0x4B 0x20 0x20) 6 -- "UFS:OK"
  else
    drawPacked 374 211 2 uFg uBg (pack8 0x55 0x46 0x53 0x3A 0x2D 0x2D 0x20 0x20) 6 -- "UFS:--"

  -- 4. USB pill (x = 496, y = 192, w = 124, h = 54)
  let usbOk := (flg &&& flagUsbOnline) != 0
  let usbBg := if usbOk then colCyanDark else colPanel
  let usbFg := if usbOk then colCyan else colMuted
  drawBorderBox 496 192 124 54 2 usbBg usbFg
  if usbOk then
    drawPacked 510 211 2 usbFg usbBg (pack8 0x55 0x53 0x42 0x3A 0x4F 0x4B 0x20 0x20) 6 -- "USB:OK"
  else
    drawPacked 510 211 2 usbFg usbBg (pack8 0x55 0x53 0x42 0x3A 0x2D 0x2D 0x20 0x20) 6 -- "USB:--"

  -- 5. NET pill (x = 632, y = 192, w = 124, h = 54)
  let nOk := (flg &&& flagNetOnline) != 0
  let nBg := if nOk then colCyanDark else colPanel
  let nFg := if nOk then colCyan else colMuted
  drawBorderBox 632 192 124 54 2 nBg nFg
  if nOk then
    drawPacked 646 211 2 nFg nBg (pack8 0x4E 0x45 0x54 0x3A 0x4F 0x4B 0x20 0x20) 6 -- "NET:OK"
  else
    drawPacked 646 211 2 nFg nBg (pack8 0x4E 0x45 0x54 0x3A 0x2D 0x2D 0x20 0x20) 6 -- "NET:--"

  -- 6. Unread Beeper badge (x = 768, y = 192, w = 132, h = 54): "MSG:XX"
  let hasUnr := unr > 0
  let mBg := if hasUnr then colAmberDark else colPanel
  let mFg := if hasUnr then colAmber else colMuted
  drawBorderBox 768 192 132 54 2 mBg mFg
  drawPacked 786 211 2 mFg mBg (pack4 0x4D 0x53 0x47 0x3A) 4 -- "MSG:"
  drawDec2 850 211 2 mFg mBg unr

  -- 7. Uptime readout (x = 912, y = 192, w = 160, h = 54): "UP MM:SS"
  drawBorderBox 912 192 160 54 2 colPanel colBorder
  drawPacked 928 211 2 colMuted colPanel (pack4 0x55 0x50 0x20 0x20) 3 -- "UP "
  drawUptimeMmSs 976 211 2 colWhite colPanel ups

  -- 8. Battery % + charging indicator + mini charge bar (x = 1084, y = 192, w = 236, h = 54)
  let batKnown := bat <= 100
  let batChg := (flg &&& flagBattCharging) != 0
  let bBg :=
    if !batKnown then colPanel
    else if batChg then (if bat >= 95 then colEmeraldDark else colCyanDark)
    else if bat >= 30 then colEmeraldDark
    else if bat >= 15 then colAmberDark
    else colRedDark
  let bFg :=
    if !batKnown then colMuted
    else if batChg then (if bat >= 95 then colEmerald else colCyan)
    else if bat >= 30 then colEmerald
    else if bat >= 15 then colAmber
    else colRed
  drawBorderBox 1084 192 236 54 2 bBg bFg
  if batKnown && batChg then
    drawPacked 1102 200 2 bFg bBg (pack4 0x43 0x48 0x47 0x3A) 4 -- "CHG:"
  else
    drawPacked 1102 200 2 bFg bBg (pack4 0x42 0x41 0x54 0x3A) 4 -- "BAT:"
  if batKnown then
    drawDec3Spaced 1166 200 2 bFg bBg bat
    drawCh 1214 200 0x25 2 bFg bBg -- '%'
    fillRect 1102 226 200 10 colBg
    let fillW := bat <<< 1 -- 0..200 px (zero multiplication)
    if fillW > 0 then
      fillRect 1102 226 fillW 10 bFg
  else
    drawPacked 1166 200 2 bFg bBg (pack4 0x20 0x2D 0x2D 0x25) 4 -- " --%"
    fillRect 1102 226 200 10 colBg

/-! ## 6. Persistent 5-App Bottom Dock (`y = 2740..2956`) -/

private def drawDockBtn (a activeApp pressedApp unreadCount : UInt64) : BaseIO Unit := do
  let x := dockBtnX a
  let y := dockBtnY a
  let w := dockBtnWidth a
  let h := dockBtnHeight a
  let isActive := a == activeApp
  let isDown := a == pressedApp

  let accent :=
    if a == appPhone then colEmerald
    else if a == appBeeper then colAmber
    else if a == appCam then colCyan
    else if a == appVault then colEmerald
    else colWhite
  let darkBg :=
    if a == appPhone then colEmeraldDark
    else if a == appBeeper then colAmberDark
    else if a == appCam then colCyanDark
    else if a == appVault then colEmeraldDark
    else colPanel

  let bg :=
    if isDown then accent
    else if isActive then darkBg
    else colPanel
  let bd :=
    if isDown then colWhite
    else if isActive then accent
    else colBorder
  let fg :=
    if isDown then colPressFg
    else if isActive then accent
    else colMuted

  drawBorderBox x y w h 3 bg bd
  -- Active top accent bar inside button
  if isActive && !isDown then
    fillRect (x + 28) (y + 10) 184 6 accent

  -- Centered button label (scale 3 -> 24 px/char, y = y + 74)
  if a == appPhone then
    -- "PHONE" (5 × 24 = 120 px -> x + 60)
    drawPacked (x + 60) (y + 74) 3 fg bg
      (pack8 0x50 0x48 0x4F 0x4E 0x45 0x20 0x20 0x20) 5
  else if a == appBeeper then
    -- "BEEPER" (6 × 24 = 144 px -> x + 48)
    drawPacked (x + 48) (y + 74) 3 fg bg
      (pack8 0x42 0x45 0x45 0x50 0x45 0x52 0x20 0x20) 6
    -- Unread indicator badge dot on top-right corner of BEEPER button
    if unreadCount > 0 then
      fillRect (x + 194) (y + 18) 26 26 colRed
      drawCh (x + 199) (y + 23) 0x21 2 colPressFg colRed -- '!' (6.33:1 on colRed)
  else if a == appCam then
    -- "CAM" (3 × 24 = 72 px -> x + 84)
    drawPacked (x + 84) (y + 74) 3 fg bg
      (pack4 0x43 0x41 0x4D 0x20) 3
  else if a == appVault then
    -- "VAULT" (5 × 24 = 120 px -> x + 60)
    drawPacked (x + 60) (y + 74) 3 fg bg
      (pack8 0x56 0x41 0x55 0x4C 0x54 0x20 0x20 0x20) 5
  else
    -- "SYS" (3 × 24 = 72 px -> x + 84)
    drawPacked (x + 84) (y + 74) 3 fg bg
      (pack4 0x53 0x59 0x53 0x20) 3

private partial def drawDockLoop (a activeApp pressedApp unreadCount : UInt64) : BaseIO Unit := do
  if a >= 5 then return ()
  drawDockBtn a activeApp pressedApp unreadCount
  drawDockLoop (a + 1) activeApp pressedApp unreadCount

/-- Dirty-rect redraw of ONLY the persistent 5-app bottom dock (`y = 2740..2956`). -/
@[export silo_shell_draw_dock]
def drawDock (activeApp pressedApp unreadCount : UInt32) : BaseIO Unit := do
  fillRect 0 dockTopY displayWidth 2 colBorder
  fillRect 0 (dockTopY + 2) displayWidth (dockHeight - 2) colChrome
  drawDockLoop 0 activeApp.toUInt64 pressedApp.toUInt64 unreadCount.toUInt64

/-- Draws ONLY the shell chrome (persistent top status bar `y = 170..268` + bottom dock `y = 2740..2956`).
    Leaves the app content canvas (`y = 276..2732`) completely untouched for tear-free dirty-rect updates! -/
@[export silo_shell_draw_chrome]
def drawChrome
    (activeApp pressedApp batteryPct flags unreadCount uptimeSec : UInt32) : BaseIO Unit := do
  drawStatusBar batteryPct flags unreadCount uptimeSec
  drawDock activeApp pressedApp unreadCount

/-- Clears ONLY the app content canvas (`y = 276..2732`) without touching status bar or bottom dock. -/
@[export silo_shell_draw_app_bg]
def drawAppBg : BaseIO Unit :=
  fillRect 0 appTopY displayWidth appHeight colBg

end SiloShell
