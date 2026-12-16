/-! # SiloCallUi — Pure Lean 4 Live In-Call OLED Screen

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`)
Display: 1344 × 2992 OLED, 32-bit `ARGB8888`.
Bounds:  Strictly inside Track 1's Phone Shell body (`x ∈ [0, 1344)`, `y ∈ [276, 2732)`),
         leaving the persistent top status bar (`170..268`) and 5-app bottom dock (`2740..2956`)
         completely untouched!

Layout inside `y = 276..2732`:
  - Call Route & State Card (`y = 304..616`):
      * Route badge: `WI-FI 7 SIP/RTP` (emerald, `routeMode == 0`) or `5G MODEM SIT` (cyan, `routeMode != 0`)
      * Call State headline: `DIALING...` / `RINGING...` / `IN CALL MM:SS` / `CALL ENDED` / `INCOMING CALL`
      * Audio route & mute telemetry (`MIC:LIVE`/`[MUTED]`, `SPK:CS35L41`/`EAR:CS40L26`)
  - Dialed Number & Audio VU Card (`y = 656..1260`):
      * Centered dialed number from packed 15-digit BCD `dialBuf`/`dialLen` (matches `SiloPhoneUi`)
      * Live RTP packet count (`0000..9999`) + segmented 15-bar Audio VU meter (`vuLevel ∈ 0..15`)
  - Live Acoustic Equalizer & Security Strip (`y = 1300..1860`):
      * 9-bar dynamic voice activity visualizer driven by `vuLevel` & `rtpPkts`
  - 4 Large Tactile In-Call Buttons (`callState != 5`, `y = 1920..2660`, strictly above dock `y = 2740`):
      * `0`: `MUTE`     (`48, 1920, 392, 340`) — toggleable active highlight
      * `1`: `SPEAKER`  (`476, 1920, 392, 340`) — `CS35L41` / `CS40L26A` audio route toggle
      * `2`: `DTMF`     (`904, 1920, 392, 340`) — send live in-call DTMF tone
      * `3`: `END CALL` (`48, 2320, 1248, 340`) — crimson hangup bar (`SIP BYE` / `SIT_HANGUP`)
  - 2 Large Tactile Incoming-Call Buttons (`callState == 5`, `y = 1960..2640`, strictly above dock `y = 2740`):
      * `4`: `ANSWER`   (`690, 1960, 606, 680`) — emerald solid (`0xFF065F46`, `6.50:1` w/ white)
      * `5`: `DECLINE`  (`48, 1960, 606, 680`)  — crimson solid (`0xFFB91C2C`, `5.44:1` w/ white)

Freestanding ARM64 EL2 invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` / heap allocations (`UInt32` / `UInt64` / `Bool` only).
  - Reuses existing `el2_fb_fill_rect` / `el2_fb_draw_char` externs (0 new C externs, 0 `lean.h` changes).
  - Exhaustive `decide` proof bundles over `Fin 4` & `Fin 6`: non-overlap within each screen state,
    Shell containment `[276, 2732)`, exact center + interior corner hit-tests, and WCAG contrast >= 4.5.
-/

namespace SiloCallUi

/-! ## 1. Narrow Framebuffer Boundary (shared with `pixel_main.c`) -/

@[extern "el2_fb_fill_rect"]
opaque fbFillRect (x y w h color : UInt32) : BaseIO Unit

@[extern "el2_fb_draw_char"]
opaque fbDrawChar (x y ch scale fg bg : UInt32) : BaseIO Unit

/-! ## 2. Shell Bounds, Call States, Button IDs & OLED Palette -/

def displayWidth  : UInt64 := 1344
def shellTopY     : UInt64 := 276
def shellBottomY  : UInt64 := 2732
def shellHeight   : UInt64 := 2456

-- Call state codes (`callState : UInt32`)
def stateIdle     : UInt64 := 0
def stateDialing  : UInt64 := 1
def stateRinging  : UInt64 := 2
def stateInCall   : UInt64 := 3
def stateEnded    : UInt64 := 4
def stateIncoming : UInt64 := 5

-- Route mode codes (`routeMode : UInt32`)
def routeWifiSip  : UInt64 := 0 -- WI-FI 7 SIP/RTP (emerald)
def routeModemSit : UInt64 := 1 -- 5G MODEM SIT (cyan)

-- In-call status flag bits (`flags : UInt32`)
def flagMuted     : UInt64 := 0x01
def flagSpeaker   : UInt64 := 0x02
def flagDtmfSent  : UInt64 := 0x04

-- In-call & incoming button IDs (`0..5`, `0xFF` = miss)
def btnMute       : UInt64 := 0
def btnSpeaker    : UInt64 := 1
def btnDtmf       : UInt64 := 2
def btnEndCall    : UInt64 := 3
def btnAnswer     : UInt64 := 4
def btnDecline    : UInt64 := 5
def btnNone       : UInt64 := 0xFF

-- 4 large tactile buttons inside `y = 1920..2660`:
-- Row 0 (`y = 1920..2260`, h = 340): 3 × 392 + 2 × 36 = 1248 px centered at x = 48..1296
def btnRow0Y      : UInt64 := 1920
def btnRow0H      : UInt64 := 340
def btnTopW       : UInt64 := 392
def btn0X         : UInt64 := 48
def btn1X         : UInt64 := 476
def btn2X         : UInt64 := 904
-- Row 1 (`y = 2320..2660`, h = 340): full-width END CALL bar x = 48..1296 (w = 1248)
def btnEndX       : UInt64 := 48
def btnEndY       : UInt64 := 2320
def btnEndW       : UInt64 := 1248
def btnEndH       : UInt64 := 340
-- 2 large tactile incoming buttons (`y = 1960..2640`, h = 680, gap = 36 px, x = 48..1296):
def btnIncY       : UInt64 := 1960
def btnIncW       : UInt64 := 606
def btnIncH       : UInt64 := 680
def btnDeclineX   : UInt64 := 48
def btnAnswerX    : UInt64 := 690

-- 32-bit ARGB8888 OLED palette (matches `SiloShell.lean`)
def colBg          : UInt64 := 0xFF0A101D
def colPanel       : UInt64 := 0xFF10192B
def colPanelInner  : UInt64 := 0xFF152238
def colBorder      : UInt64 := 0xFF23344E
def colEmerald     : UInt64 := 0xFF00FF9C
def colEmeraldBtn  : UInt64 := 0xFF065F46 -- 6.50:1 with colWhite (0xFFE6EDF3)
def colEmeraldDark : UInt64 := 0xFF0A3327
def colCyan        : UInt64 := 0xFF5CE1E6
def colCyanDark    : UInt64 := 0xFF0D2E38
def colAmber       : UInt64 := 0xFFFFD166
def colAmberDark   : UInt64 := 0xFF33280E
def colRed         : UInt64 := 0xFFFF5C5C
def colRedDark     : UInt64 := 0xFF381218
def colCrimson     : UInt64 := 0xFFB91C2C -- 5.44:1 with colWhite (0xFFE6EDF3)
def colCrimsonHi   : UInt64 := 0xFFFF4D5E
def colWhite       : UInt64 := 0xFFE6EDF3
def colMuted       : UInt64 := 0xFF7D93B0
def colPressFg     : UInt64 := 0xFF061019

/-! ## 3. Button Geometry & Deterministic Hit-Testing (`silo_call_ui_hit_test`) -/

def btnX (b : UInt64) : UInt64 :=
  if b == 0 then btn0X
  else if b == 1 then btn1X
  else if b == 2 then btn2X
  else if b == 3 then btnEndX
  else if b == 4 then btnAnswerX
  else if b == 5 then btnDeclineX
  else 0

def btnY (b : UInt64) : UInt64 :=
  if b <= 2 then btnRow0Y
  else if b == 3 then btnEndY
  else if b == 4 || b == 5 then btnIncY
  else 0

def btnW (b : UInt64) : UInt64 :=
  if b <= 2 then btnTopW
  else if b == 3 then btnEndW
  else if b == 4 || b == 5 then btnIncW
  else 0

def btnH (b : UInt64) : UInt64 :=
  if b <= 2 then btnRow0H
  else if b == 3 then btnEndH
  else if b == 4 || b == 5 then btnIncH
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

def btnInShellBounds (b : UInt64) : Bool :=
  btnW b > 0 && btnH b > 0 &&
  btnX b + btnW b <= displayWidth &&
  btnY b >= shellTopY &&
  btnY b >= 1920 &&
  btnY b + btnH b <= 2660 &&
  btnY b + btnH b < shellBottomY

/-- Deterministic hit-testing for the 4 in-call buttons (`y = 1920..2660`).
    Returns `0` (`MUTE`), `1` (`SPEAKER`), `2` (`DTMF`), `3` (`END CALL`), or `0xFF` on miss. -/
@[export silo_call_ui_hit_test]
def callUiHitTest (x y : UInt32) : UInt32 :=
  let x64 := x.toUInt64
  let y64 := y.toUInt64
  if y64 < btnRow0Y || y64 >= btnEndY + btnEndH || x64 < btn0X || x64 >= btnEndX + btnEndW then
    btnNone.toUInt32
  else if inBtn x64 y64 0 then 0
  else if inBtn x64 y64 1 then 1
  else if inBtn x64 y64 2 then 2
  else if inBtn x64 y64 3 then 3
  else btnNone.toUInt32

/-- Deterministic state-aware hit-testing:
    - `callState == 5` (`INCOMING CALL`): returns `4` (`ANSWER`), `5` (`DECLINE`), or `0xFF`.
    - Otherwise: delegates to `silo_call_ui_hit_test` (`0..3` or `0xFF`). -/
@[export silo_call_ui_hit_test_state]
def callUiHitTestState (callState x y : UInt32) : UInt32 :=
  if callState.toUInt64 == stateIncoming then
    let x64 := x.toUInt64
    let y64 := y.toUInt64
    if inBtn x64 y64 btnAnswer then btnAnswer.toUInt32
    else if inBtn x64 y64 btnDecline then btnDecline.toUInt32
    else btnNone.toUInt32
  else
    callUiHitTest x y

/-- Returns packed `(x <<< 48) ||| (y <<< 32) ||| (w <<< 16) ||| h` for dirty-rect scanline flush. -/
@[export silo_call_ui_btn_bounds]
def callUiBtnBounds (btnId : UInt32) : UInt64 :=
  let b := btnId.toUInt64
  if b > 5 then 0
  else
    ((btnX b &&& 0xFFFF) <<< 48) |||
    ((btnY b &&& 0xFFFF) <<< 32) |||
    ((btnW b &&& 0xFFFF) <<< 16) |||
    (btnH b &&& 0xFFFF)

/-! ### Exhaustive Kernel-Checked `decide` Proofs Over `Fin 4` & `Fin 6` -/

theorem call_all_buttons_in_shell_bounds :
    ∀ b : Fin 6, btnInShellBounds (UInt64.ofNat b.val) = true := by
  decide

theorem call_buttons_never_overlap :
    ∀ i j : Fin 4, i ≠ j →
      buttonsOverlap (UInt64.ofNat i.val) (UInt64.ofNat j.val) = false := by
  decide

theorem incoming_buttons_never_overlap :
    buttonsOverlap btnAnswer btnDecline = false := by
  decide

theorem incoming_centers_and_corners_hit_exact :
    callUiHitTestState 5 (btnCenterX btnAnswer).toUInt32 (btnCenterY btnAnswer).toUInt32 = 4 ∧
    callUiHitTestState 5 (btnCenterX btnDecline).toUInt32 (btnCenterY btnDecline).toUInt32 = 5 ∧
    callUiHitTestState 5 (btnX btnAnswer).toUInt32 (btnY btnAnswer).toUInt32 = 4 ∧
    callUiHitTestState 5 (btnX btnAnswer + btnW btnAnswer - 1).toUInt32
                         (btnY btnAnswer + btnH btnAnswer - 1).toUInt32 = 4 ∧
    callUiHitTestState 5 (btnX btnDecline).toUInt32 (btnY btnDecline).toUInt32 = 5 ∧
    callUiHitTestState 5 (btnX btnDecline + btnW btnDecline - 1).toUInt32
                         (btnY btnDecline + btnH btnDecline - 1).toUInt32 = 5 ∧
    callUiHitTestState 5 672 2300 = 0xFF ∧
    callUiHitTestState 5 672 2750 = 0xFF ∧
    callUiHitTestState 5 672 200 = 0xFF ∧
    callUiHitTestState 3 (btnCenterX btnEndCall).toUInt32 (btnCenterY btnEndCall).toUInt32 = 3 := by
  decide

/-! ### Exact WCAG 2.1 Relative-Luminance Contrast Check (Kernel `Prop` Only — 100% Erased, Zero C Code) -/

private def incomingWcagProp : Prop :=
  let srgbByteToMilliLin (v : UInt64) : Nat :=
    -- Precomputed exact round(10000 * linear_sRGB(c/255)) for palette bytes
    let x := v.toNat
    if x <= 10 then (x * 10000) / 3294
    else if x == 0x10 then 52 else if x == 0x19 then 97 else if x == 0x1C then 116
    else if x == 0x2B then 242 else if x == 0x2C then 252 else if x == 0x46 then 612
    else if x == 0x4D then 742 else if x == 0x5E then 1119 else if x == 0x5F then 1144
    else if x == 0x9C then 3325 else if x == 0xB9 then 4851 else if x == 0xE6 then 7913
    else if x == 0xED then 8469 else if x == 0xF3 then 8963 else if x == 0xFF then 10000
    else 0
  let relLum10k (argb : UInt64) : Nat :=
    let r := srgbByteToMilliLin ((argb >>> 16) &&& 0xFF)
    let g := srgbByteToMilliLin ((argb >>> 8) &&& 0xFF)
    let b := srgbByteToMilliLin (argb &&& 0xFF)
    (2126 * r + 7152 * g + 722 * b) / 10000
  let wcagAtLeast45 (fg bg : UInt64) : Bool :=
    let l1 := relLum10k fg
    let l2 := relLum10k bg
    let hi := if l1 >= l2 then l1 else l2
    let lo := if l1 >= l2 then l2 else l1
    (hi + 500) * 10 >= (lo + 500) * 45
  (wcagAtLeast45 colWhite colEmeraldBtn &&
   wcagAtLeast45 colPressFg colEmerald &&
   wcagAtLeast45 colWhite colCrimson &&
   wcagAtLeast45 colPressFg colCrimsonHi &&
   wcagAtLeast45 colEmerald colPanel &&
   wcagAtLeast45 colWhite colPanel) = true

theorem incoming_wcag_contrast_ge_4_5 : incomingWcagProp := by
  unfold incomingWcagProp
  decide

theorem call_all_centers_hit_exact :
    ∀ b : Fin 4,
      let bu := UInt64.ofNat b.val
      callUiHitTest (btnCenterX bu).toUInt32 (btnCenterY bu).toUInt32 = bu.toUInt32 := by
  decide

theorem call_all_corners_hit_exact :
    ∀ b : Fin 4,
      let bu := UInt64.ofNat b.val
      callUiHitTest (btnX bu).toUInt32 (btnY bu).toUInt32 = bu.toUInt32 ∧
      callUiHitTest (btnX bu + btnW bu - 1).toUInt32
                    (btnY bu + btnH bu - 1).toUInt32 = bu.toUInt32 := by
  decide

theorem call_chrome_cards_and_gaps_miss :
    callUiHitTest 672 0 = 0xFF ∧
    callUiHitTest 672 200 = 0xFF ∧
    callUiHitTest 672 800 = 0xFF ∧
    callUiHitTest 672 1919 = 0xFF ∧
    callUiHitTest 458 2090 = 0xFF ∧
    callUiHitTest 886 2090 = 0xFF ∧
    callUiHitTest 672 2290 = 0xFF ∧
    callUiHitTest 672 2750 = 0xFF := by
  decide

/-! ## 4. Zero-Allocation Drawing & Division-Free Formatting Primitives -/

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

/-- Draws elapsed call duration formatted as `MM:SS` (clamped at `99:59`) without division. -/
private def drawMmSs (x y scale fg bg sec : UInt64) : BaseIO Unit := do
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

private def bcdToAscii (d : UInt64) : UInt64 :=
  if d <= 9 then 0x30 + d
  else if d == 10 then 0x2A -- '*'
  else if d == 11 then 0x23 -- '#'
  else 0x20

private partial def drawDialDigitsLoop (x y fg bg buf len idx : UInt64) : BaseIO Unit := do
  if idx >= len then return ()
  let shift := (len - 1 - idx) <<< 2
  let d := (buf >>> shift) &&& 0xF
  drawCh x y (bcdToAscii d) 8 fg bg
  drawDialDigitsLoop (x + 72) y fg bg buf len (idx + 1)

/-! ## 5. Dirty-Rect Single-Button Renderer (`silo_call_ui_draw_btn`) -/

/-- Redraws ONLY call button `btnId ∈ 0..5`:
    - `0` (`MUTE`):    active highlight when muted (`active != 0`)
    - `1` (`SPEAKER`): active highlight when speaker active (`active != 0`)
    - `2` (`DTMF`):    highlight on tap (`pressed != 0`) or recent tone (`active != 0`)
    - `3` (`END CALL`): full-width crimson hangup bar
    - `4` (`ANSWER`):  large emerald incoming-call accept button (`6.50:1` white / `14.40:1` pressed)
    - `5` (`DECLINE`): large crimson incoming-call reject button (`5.44:1` white / `5.91:1` pressed). -/
@[export silo_call_ui_draw_btn]
def callUiDrawBtn (btnId pressed active : UInt32) : BaseIO Unit := do
  let b := btnId.toUInt64
  if b > 5 then return ()
  let x := btnX b
  let y := btnY b
  let w := btnW b
  let h := btnH b
  let isDown := pressed.toUInt64 != 0
  let isAct  := active.toUInt64 != 0

  if b == btnMute then
    let bg := if isDown then colAmber else if isAct then colRedDark else colPanelInner
    let bd := if isDown then colWhite else if isAct then colRed else colBorder
    let fg := if isDown then colPressFg else if isAct then colRed else colWhite
    let subFg := if isDown then colPressFg else if isAct then colRed else colMuted
    drawBorderBox x y w h 4 bg bd
    -- "MUTE" (4 × 40 = 160 px at scale 5 -> x + 116, y + 118)
    drawPacked (x + 116) (y + 118) 5 fg bg (pack4 0x4D 0x55 0x54 0x45) 4
    if isAct then
      -- "MUTED" (5 × 24 = 120 px at scale 3 -> x + 136, y + 216)
      drawPacked (x + 136) (y + 216) 3 subFg bg
        (pack8 0x4D 0x55 0x54 0x45 0x44 0x20 0x20 0x20) 5
    else
      -- "MIC ON" (6 × 24 = 144 px at scale 3 -> x + 124, y + 216)
      drawPacked (x + 124) (y + 216) 3 subFg bg
        (pack8 0x4D 0x49 0x43 0x20 0x4F 0x4E 0x20 0x20) 6
  else if b == btnSpeaker then
    let bg := if isDown then colCyan else if isAct then colCyanDark else colPanelInner
    let bd := if isDown then colWhite else if isAct then colCyan else colBorder
    let fg := if isDown then colPressFg else if isAct then colCyan else colWhite
    let subFg := if isDown then colPressFg else if isAct then colCyan else colMuted
    drawBorderBox x y w h 4 bg bd
    -- "SPEAKER" (7 × 32 = 224 px at scale 4 -> x + 84, y + 122)
    drawPacked (x + 84) (y + 122) 4 fg bg
      (pack8 0x53 0x50 0x45 0x41 0x4B 0x45 0x52 0x20) 7
    if isAct then
      -- "CS35L41" (7 × 24 = 168 px at scale 3 -> x + 112, y + 216)
      drawPacked (x + 112) (y + 216) 3 subFg bg
        (pack8 0x43 0x53 0x33 0x35 0x4C 0x34 0x31 0x20) 7
    else
      -- "CS40L26" (7 × 24 = 168 px at scale 3 -> x + 112, y + 216)
      drawPacked (x + 112) (y + 216) 3 subFg bg
        (pack8 0x43 0x53 0x34 0x30 0x4C 0x32 0x36 0x20) 7
  else if b == btnDtmf then
    let bg := if isDown then colEmerald else if isAct then colEmeraldDark else colPanelInner
    let bd := if isDown then colWhite else if isAct then colEmerald else colBorder
    let fg := if isDown then colPressFg else if isAct then colEmerald else colWhite
    let subFg := if isDown then colPressFg else colMuted
    drawBorderBox x y w h 4 bg bd
    -- "DTMF" (4 × 40 = 160 px at scale 5 -> x + 116, y + 118)
    drawPacked (x + 116) (y + 118) 5 fg bg (pack4 0x44 0x54 0x4D 0x46) 4
    -- "TONE" (4 × 24 = 96 px at scale 3 -> x + 148, y + 216)
    drawPacked (x + 148) (y + 216) 3 subFg bg (pack4 0x54 0x4F 0x4E 0x45) 4
  else if b == btnEndCall then
    -- btnEndCall (3): full-width crimson hangup bar (1248 × 340)
    let bg := if isDown then colCrimsonHi else colCrimson
    let bd := if isDown then colWhite else colRed
    let fg := if isDown then colPressFg else colWhite -- 5.91:1 pressed / 5.44:1 normal
    drawBorderBox x y w h 5 bg bd
    -- "END CALL" (8 × 56 = 448 px at scale 7 -> x + 400, y + 116)
    drawPacked (x + 400) (y + 116) 7 fg bg
      (pack8 0x45 0x4E 0x44 0x20 0x43 0x41 0x4C 0x4C) 8
    -- "SIP BYE / SIT HANGUP" (20 × 24 = 480 px at scale 3 -> x + 384, y + 224)
    drawPacked (x + 384) (y + 224) 3 fg bg
      (pack8 0x53 0x49 0x50 0x20 0x42 0x59 0x45 0x20) 8
    drawPacked (x + 576) (y + 224) 3 fg bg
      (pack8 0x2F 0x20 0x53 0x49 0x54 0x20 0x48 0x41) 8
    drawPacked (x + 768) (y + 224) 3 fg bg
      (pack4 0x4E 0x47 0x55 0x50) 4
  else if b == btnAnswer then
    -- btnAnswer (4): large emerald incoming-call accept button (606 × 680)
    let bg := if isDown then colEmerald else colEmeraldBtn
    let bd := if isDown then colWhite else colEmerald
    let fg := if isDown then colPressFg else colWhite -- 14.40:1 pressed / 6.50:1 normal
    drawBorderBox x y w h 6 bg bd
    -- "ANSWER" (6 × 48 = 288 px at scale 6 -> x + 159, y + 266)
    drawPacked (x + 159) (y + 266) 6 fg bg
      (pack8 0x41 0x4E 0x53 0x57 0x45 0x52 0x20 0x20) 6
    -- "PICK UP" (7 × 24 = 168 px at scale 3 -> x + 219, y + 368)
    drawPacked (x + 219) (y + 368) 3 fg bg
      (pack8 0x50 0x49 0x43 0x4B 0x20 0x55 0x50 0x20) 7
  else
    -- btnDecline (5): large crimson incoming-call reject button (606 × 680)
    let bg := if isDown then colCrimsonHi else colCrimson
    let bd := if isDown then colWhite else colRed
    let fg := if isDown then colPressFg else colWhite -- 5.91:1 pressed / 5.44:1 normal
    drawBorderBox x y w h 6 bg bd
    -- "DECLINE" (7 × 48 = 336 px at scale 6 -> x + 135, y + 266)
    drawPacked (x + 135) (y + 266) 6 fg bg
      (pack8 0x44 0x45 0x43 0x4C 0x49 0x4E 0x45 0x20) 7
    -- "REJECT CALL" (11 × 24 = 264 px at scale 3 -> x + 171, y + 368)
    drawPacked (x + 171) (y + 368) 3 fg bg
      (pack8 0x52 0x45 0x4A 0x45 0x43 0x54 0x20 0x43) 8
    drawPacked (x + 363) (y + 368) 3 fg bg
      (pack4 0x41 0x4C 0x4C 0x20) 3

/-! ## 6. Live In-Call Cards, VU Meter & Full Renderer (`silo_call_ui_draw`) -/

private def drawRouteAndStateCard (callState routeMode elapsedSec flags : UInt64) : BaseIO Unit := do
  let isLive := callState == stateInCall || callState == stateIncoming
  let cardBd :=
    if isLive then colEmerald
    else if callState == stateEnded then colRed
    else colBorder
  drawBorderBox 48 304 1248 312 3 colPanel cardBd

  -- Centered Route Badge (x = 342, y = 330, w = 660, h = 68)
  if routeMode == routeWifiSip then
    drawBorderBox 342 330 660 68 2 colEmeraldDark colEmerald
    -- "WI-FI 7  SIP/RTP" (16 × 24 = 384 px at scale 3 -> x = 480, y = 352)
    drawPacked 480 352 3 colEmerald colEmeraldDark
      (pack8 0x57 0x49 0x2D 0x46 0x49 0x20 0x37 0x20) 8
    drawPacked 672 352 3 colEmerald colEmeraldDark
      (pack8 0x20 0x53 0x49 0x50 0x2F 0x52 0x54 0x50) 8
  else
    drawBorderBox 342 330 660 68 2 colCyanDark colCyan
    -- "5G MODEM  SIT" (13 × 24 = 312 px at scale 3 -> x = 516, y = 352)
    drawPacked 516 352 3 colCyan colCyanDark
      (pack8 0x35 0x47 0x20 0x4D 0x4F 0x44 0x45 0x4D) 8
    drawPacked 708 352 3 colCyan colCyanDark
      (pack8 0x20 0x20 0x53 0x49 0x54 0x20 0x20 0x20) 5

  -- Centered Call State Headline (scale 5 -> 40 px/char, y = 434)
  if callState == stateDialing then
    -- "DIALING..." (10 × 40 = 400 px -> x = 472)
    drawPacked 472 434 5 colAmber colPanel
      (pack8 0x44 0x49 0x41 0x4C 0x49 0x4E 0x47 0x2E) 8
    drawPacked 792 434 5 colAmber colPanel (pack4 0x2E 0x2E 0x20 0x20) 2
  else if callState == stateRinging then
    -- "RINGING..." (10 × 40 = 400 px -> x = 472)
    drawPacked 472 434 5 colCyan colPanel
      (pack8 0x52 0x49 0x4E 0x47 0x49 0x4E 0x47 0x2E) 8
    drawPacked 792 434 5 colCyan colPanel (pack4 0x2E 0x2E 0x20 0x20) 2
  else if callState == stateInCall then
    -- "IN CALL  MM:SS" (14 × 40 = 560 px -> x = 392)
    drawPacked 392 434 5 colEmerald colPanel
      (pack8 0x49 0x4E 0x20 0x43 0x41 0x4C 0x4C 0x20) 8
    drawCh 712 434 0x20 5 colEmerald colPanel
    drawMmSs 752 434 5 colWhite colPanel elapsedSec
  else if callState == stateEnded then
    -- "CALL ENDED" (10 × 40 = 400 px -> x = 472)
    drawPacked 472 434 5 colRed colPanel
      (pack8 0x43 0x41 0x4C 0x4C 0x20 0x45 0x4E 0x44) 8
    drawPacked 792 434 5 colRed colPanel (pack4 0x45 0x44 0x20 0x20) 2
  else if callState == stateIncoming then
    -- "INCOMING CALL" (13 × 40 = 520 px -> x = 412)
    drawPacked 412 434 5 colEmerald colPanel
      (pack8 0x49 0x4E 0x43 0x4F 0x4D 0x49 0x4E 0x47) 8
    drawPacked 732 434 5 colEmerald colPanel
      (pack8 0x20 0x43 0x41 0x4C 0x4C 0x20 0x20 0x20) 5
  else
    -- "CALL IDLE" (9 × 40 = 360 px -> x = 492)
    drawPacked 492 434 5 colMuted colPanel
      (pack8 0x43 0x41 0x4C 0x4C 0x20 0x49 0x44 0x4C) 8
    drawCh 812 434 0x45 5 colMuted colPanel

  -- Bottom audio state line inside card (y = 544, scale 3)
  let muted := (flags &&& flagMuted) != 0
  let spk   := (flags &&& flagSpeaker) != 0
  if callState == stateIncoming then
    -- "RINGING" (7 × 24 = 168 px -> x = 168)
    drawPacked 168 544 3 colCyan colPanel
      (pack8 0x52 0x49 0x4E 0x47 0x49 0x4E 0x47 0x20) 7
  else if muted then
    drawPacked 168 544 3 colRed colPanel
      (pack8 0x5B 0x4D 0x49 0x43 0x20 0x4D 0x55 0x54) 8 -- "[MIC MUT"
    drawPacked 360 544 3 colRed colPanel (pack4 0x45 0x44 0x5D 0x20) 3
  else
    drawPacked 168 544 3 colEmerald colPanel
      (pack8 0x4D 0x49 0x43 0x3A 0x20 0x4C 0x49 0x56) 8 -- "MIC: LIV"
    drawCh 360 544 0x45 3 colEmerald colPanel
  if spk then
    drawPacked 816 544 3 colCyan colPanel
      (pack8 0x53 0x50 0x4B 0x3A 0x43 0x53 0x33 0x35) 8 -- "SPK:CS35"
    drawPacked 1008 544 3 colCyan colPanel (pack4 0x4C 0x34 0x31 0x20) 3
  else
    drawPacked 816 544 3 colMuted colPanel
      (pack8 0x45 0x41 0x52 0x3A 0x43 0x53 0x34 0x30) 8 -- "EAR:CS40"
    drawPacked 1008 544 3 colMuted colPanel (pack4 0x4C 0x32 0x36 0x20) 3

private partial def drawVuSegmentsLoop (x idx vuClamped : UInt64) : BaseIO Unit := do
  if idx >= 15 then return ()
  let lit := idx < vuClamped
  let col :=
    if !lit then colPanelInner
    else if idx < 9 then colEmerald
    else if idx < 13 then colAmber
    else colRed
  fillRect x 1064 64 76 col
  drawVuSegmentsLoop (x + 77) (idx + 1) vuClamped

private def drawNumberAndVuCard
    (callState routeMode dialBuf dialLen rtpPkts vuLevel : UInt64) : BaseIO Unit := do
  drawBorderBox 48 656 1248 604 3 colPanel colBorder

  -- Dialed number (centered at y = 736, scale 8 -> 64×64 glyphs, 72 px pitch)
  let clampedLen := if dialLen <= 15 then dialLen else 15
  if clampedLen == 0 then
    if callState == stateIncoming then
      -- "UNKNOWN CALLER" (14 × 40 = 560 px at scale 5 -> x = 392, y = 748)
      drawPacked 392 748 5 colWhite colPanel
        (pack8 0x55 0x4E 0x4B 0x4E 0x4F 0x57 0x4E 0x20) 8
      drawPacked 712 748 5 colWhite colPanel
        (pack8 0x43 0x41 0x4C 0x4C 0x45 0x52 0x20 0x20) 6
    else
      -- "UNKNOWN NUMBER" (14 × 40 = 560 px at scale 5 -> x = 392, y = 748)
      drawPacked 392 748 5 colMuted colPanel
        (pack8 0x55 0x4E 0x4B 0x4E 0x4F 0x57 0x4E 0x20) 8
      drawPacked 712 748 5 colMuted colPanel
        (pack8 0x4E 0x55 0x4D 0x42 0x45 0x52 0x20 0x20) 6
  else
    let totalW : UInt64 := (clampedLen <<< 6) + (clampedLen <<< 3) - 8
    let startX : UInt64 := (48 : UInt64) + (((1248 : UInt64) - totalW) >>> 1)
    let numFg := if callState == stateInCall || callState == stateIncoming then colWhite else colCyan
    drawDialDigitsLoop startX 736 numFg colPanel dialBuf clampedLen 0

  fillRect 88 866 1168 2 colBorder

  -- Live RTP Packet Counter & Codec Row (y = 906, scale 3)
  if callState == stateIncoming then
    drawPacked 96 906 3 colEmerald colPanel
      (pack8 0x49 0x4E 0x43 0x4F 0x4D 0x49 0x4E 0x47) 8 -- "INCOMING"
    drawPacked 288 906 3 colEmerald colPanel
      (pack8 0x20 0x43 0x41 0x4C 0x4C 0x20 0x20 0x20) 5
  else
    drawPacked 96 906 3 colMuted colPanel
      (pack8 0x52 0x54 0x50 0x20 0x50 0x4B 0x54 0x53) 8 -- "RTP PKTS"
    drawPacked 288 906 3 colMuted colPanel (pack4 0x3A 0x20 0x20 0x20) 2
    drawDec4 336 906 3 colWhite colPanel rtpPkts
  drawPacked 816 906 3 colMuted colPanel
    (pack8 0x43 0x4F 0x44 0x45 0x43 0x3A 0x20 0x50) 8 -- "CODEC: P"
  drawPacked 1008 906 3 colCyan colPanel
    (pack8 0x43 0x4D 0x55 0x20 0x38 0x4B 0x20 0x20) 6 -- "CMU 8K"

  -- Segmented 15-bar Audio VU Level Meter (vuLevel ∈ 0..15)
  let vuClamped := if vuLevel <= 15 then vuLevel else 15
  drawPacked 96 1004 3 colCyan colPanel
    (pack8 0x41 0x55 0x44 0x49 0x4F 0x20 0x56 0x55) 8 -- "AUDIO VU"
  drawDec2 1104 1004 3 colWhite colPanel vuClamped
  drawPacked 1152 1004 3 colMuted colPanel (pack4 0x2F 0x31 0x35 0x20) 3 -- "/15"
  drawVuSegmentsLoop 96 0 vuClamped

  -- Route security assurance line (y = 1192, scale 2)
  if routeMode == routeWifiSip then
    drawPacked 96 1192 2 colMuted colPanel (pack8 0x50 0x55 0x52 0x45 0x2D 0x4C 0x45 0x41) 8
    drawPacked 224 1192 2 colMuted colPanel (pack8 0x4E 0x20 0x53 0x49 0x50 0x2F 0x52 0x54) 8
    drawPacked 352 1192 2 colMuted colPanel (pack8 0x50 0x20 0x7C 0x20 0x57 0x49 0x2D 0x46) 8
    drawPacked 480 1192 2 colMuted colPanel (pack8 0x49 0x20 0x37 0x20 0x42 0x43 0x4D 0x34) 8
    drawPacked 608 1192 2 colMuted colPanel (pack4 0x33 0x39 0x30 0x20) 3
  else
    drawPacked 96 1192 2 colMuted colPanel (pack8 0x45 0x58 0x59 0x4E 0x4F 0x53 0x20 0x35) 8
    drawPacked 224 1192 2 colMuted colPanel (pack8 0x34 0x30 0x30 0x20 0x53 0x49 0x54 0x20) 8
    drawPacked 352 1192 2 colMuted colPanel (pack8 0x7C 0x20 0x53 0x32 0x4D 0x50 0x55 0x20) 8
    drawPacked 480 1192 2 colMuted colPanel (pack8 0x56 0x39 0x20 0x43 0x41 0x47 0x45 0x44) 8

private partial def drawEqBarsLoop (x idx vuClamped phase : UInt64) : BaseIO Unit := do
  if idx >= 9 then return ()
  -- Symmetric triangular weighting peaked at center bar 4 (`dist = |idx - 4|`)
  let dist := if idx >= 4 then idx - 4 else 4 - idx
  let rawLevel := if vuClamped > dist then vuClamped - dist else 0
  let jitter := ((phase + idx) &&& 1)
  let eff := if rawLevel > 0 && rawLevel < 15 then rawLevel + jitter else rawLevel
  -- Bar height: 24 + eff * 20 = 24 + (eff << 4) + (eff << 2) -> range 24..324 px inside h=420
  let barH : UInt64 := (24 : UInt64) + (eff <<< 4) + (eff <<< 2)
  let topY : UInt64 := (1580 : UInt64) - (barH >>> 1)
  let barCol :=
    if rawLevel == 0 then colPanelInner
    else if dist <= 1 then colEmerald
    else colCyan
  fillRect x topY 84 barH barCol
  drawEqBarsLoop (x + 120) (idx + 1) vuClamped phase

private def drawVoiceVisualizerCard (callState vuLevel rtpPkts flags : UInt64) : BaseIO Unit := do
  drawBorderBox 48 1300 1248 560 3 colPanel colBorder
  drawPacked 96 1334 3 colMuted colPanel
    (pack8 0x56 0x4F 0x49 0x43 0x45 0x20 0x41 0x43) 8 -- "VOICE AC"
  drawPacked 288 1334 3 colMuted colPanel
    (pack8 0x54 0x49 0x56 0x49 0x54 0x59 0x20 0x20) 6 -- "TIVITY"
  let muted := (flags &&& flagMuted) != 0
  let effVu :=
    if callState == stateIncoming then
      if vuLevel > 0 then (if vuLevel <= 15 then vuLevel else 15)
      else if (rtpPkts &&& 1) == 0 then 9 else 13
    else if callState == stateInCall && !muted then (if vuLevel <= 15 then vuLevel else 15)
    else 0
  -- 9 bars × 84 px + 8 gaps × 36 px = 756 + 288 = 1044 px, centered in 1344 at x = 150
  drawEqBarsLoop 150 0 effVu (rtpPkts &&& 7)

/-- Full pure-Lean renderer for the Live In-Call / Incoming-Call OLED Screen strictly inside
    Track 1's Phone Shell (`x ∈ [0, 1344)`, `y ∈ [276, 2732)`). Never touches status bar (`170..268`)
    or dock (`2740..2956`). When `callState == 5`, renders `INCOMING CALL` + caller ID + `ANSWER` (`4`)
    and `DECLINE` (`5`). -/
@[export silo_call_ui_draw]
def callUiDraw
    (callState routeMode : UInt32)
    (dialBuf : UInt64)
    (dialLen elapsedSec rtpPkts vuLevel flags pressedBtn : UInt32) : BaseIO Unit := do
  fillRect 0 shellTopY displayWidth shellHeight colBg
  let st   := callState.toUInt64
  let rt   := routeMode.toUInt64
  let flg  := flags.toUInt64
  let pBtn := pressedBtn.toUInt64
  let effVu :=
    if st == stateIncoming && vuLevel.toUInt64 == 0 then
      if (elapsedSec.toUInt64 &&& 1) == 0 then (6 : UInt64) else (12 : UInt64)
    else vuLevel.toUInt64
  drawRouteAndStateCard st rt elapsedSec.toUInt64 flg
  drawNumberAndVuCard st rt dialBuf dialLen.toUInt64 rtpPkts.toUInt64 effVu
  drawVoiceVisualizerCard st effVu (if st == stateIncoming then elapsedSec.toUInt64 else rtpPkts.toUInt64) flg
  if st == stateIncoming then
    callUiDrawBtn 5 (if pBtn == 5 then 1 else 0) 0
    callUiDrawBtn 4 (if pBtn == 4 then 1 else 0) 0
  else
    callUiDrawBtn 0 (if pBtn == 0 then 1 else 0) (if (flg &&& flagMuted) != 0 then 1 else 0)
    callUiDrawBtn 1 (if pBtn == 1 then 1 else 0) (if (flg &&& flagSpeaker) != 0 then 1 else 0)
    callUiDrawBtn 2 (if pBtn == 2 then 1 else 0) (if (flg &&& flagDtmfSent) != 0 then 1 else 0)
    callUiDrawBtn 3 (if pBtn == 3 then 1 else 0) 0

/-- Dirty-rect updater for live `IN CALL` telemetry only: elapsed `MM:SS` (`y=434..474`),
    RTP packet count (`y=906..930`), VU readout (`y=1004..1028`), and 15-bar VU meter (`y=1064..1140`).
    Avoids full-screen framebuffer redraws during active calls. -/
@[export silo_call_ui_draw_live_tick]
def callUiDrawLiveTick (elapsedSec rtpPkts vuLevel flags : UInt32) : BaseIO Unit := do
  let flg := flags.toUInt64
  let muted := (flg &&& flagMuted) != 0
  let vuClamped :=
    if muted then (0 : UInt64)
    else if vuLevel.toUInt64 <= 15 then vuLevel.toUInt64
    else 15
  drawMmSs 752 434 5 colWhite colPanel elapsedSec.toUInt64
  drawDec4 336 906 3 colWhite colPanel rtpPkts.toUInt64
  drawDec2 1104 1004 3 colWhite colPanel vuClamped
  drawVuSegmentsLoop 96 0 vuClamped

end SiloCallUi
