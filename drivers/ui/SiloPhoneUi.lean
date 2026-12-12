/-! # SiloPhoneUi — Pure Lean 4 Zero-Allocation Interactive Phone Dialer & Touch-Test UI

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`)
Display: 1344 × 2992 OLED, 32-bit `ARGB8888`, punch-hole camera at `y = 0..150`
         (ALL UI geometry and rendering strictly clamped to `y >= 170`).

Freestanding ARM64 EL2 invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` / heap allocations in compiled C
    (`UInt32` / `UInt64` / `Bool` only; compiles cleanly against `include/lean/lean.h`).
  - Narrow framebuffer boundary: `el2_fb_fill_rect` and `el2_fb_draw_char` (zero raw pointers).
  - Kernel-checked `decide` proofs that:
      1. Every button center (and interior corners) hits its exact key code `0..15`.
      2. No two buttons among `0..15` ever overlap (`∀ i j : Fin 16, i ≠ j → ...`).
      3. Every button lies strictly within safe OLED bounds (`y >= 170`, `x + w <= 1344`, `y + h <= 2992`).
      4. Dial buffer state machine preserves leading zeros, handles `*`/`#`, undoes on backspace,
         and safely clamps underflow (`0`) and overflow (`15`).
-/

namespace SiloPhoneUi

/-! ## 1. Narrow Framebuffer Boundary (implemented in C in `pixel_main.c`) -/

@[extern "el2_fb_fill_rect"]
opaque fbFillRect (x y w h color : UInt32) : BaseIO Unit

@[extern "el2_fb_draw_char"]
opaque fbDrawChar (x y ch scale fg bg : UInt32) : BaseIO Unit

/-! ## 2. Display Geometry, Safe Zone & OLED Palette Constants -/

def displayWidth  : UInt64 := 1344
def displayHeight : UInt64 := 2992
def safeTopY      : UInt64 := 170  -- strictly below punch-hole camera (y = 0..150)

-- Key codes (`0..15` valid buttons, `0xFF` = miss)
def key0        : UInt64 := 0
def key1        : UInt64 := 1
def key2        : UInt64 := 2
def key3        : UInt64 := 3
def key4        : UInt64 := 4
def key5        : UInt64 := 5
def key6        : UInt64 := 6
def key7        : UInt64 := 7
def key8        : UInt64 := 8
def key9        : UInt64 := 9
def keyStar     : UInt64 := 10
def keyHash     : UInt64 := 11
def keyCall     : UInt64 := 12
def keyDel      : UInt64 := 13
def keyVault    : UInt64 := 14
def keyFastboot : UInt64 := 15
def keyNone     : UInt64 := 0xFF

-- Status flag bits for `drawDialer`
def flagVaultUnlocked : UInt64 := 0x01
def flagUfsOnline     : UInt64 := 0x02
def flagTouchOnline   : UInt64 := 0x04
def flagCallActive    : UInt64 := 0x08
def flagTouchPressed  : UInt64 := 0x10

-- 32-bit ARGB8888 OLED dark palette (matches `pixel_main.c`)
def colBg          : UInt64 := 0xFF0A101D
def colPanel       : UInt64 := 0xFF10192B
def colPanelBorder : UInt64 := 0xFF23344E
def colKeyBg       : UInt64 := 0xFF152238
def colKeyBorder   : UInt64 := 0xFF2A4060
def colKeyPressFg  : UInt64 := 0xFF061019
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

-- 3×4 Keypad layout: 3 cols × 376 px + 2 gaps × 44 px = 1216 px, centered in 1344 px (margin = 64 px)
def keyCol0X : UInt64 := 64
def keyCol1X : UInt64 := 484
def keyCol2X : UInt64 := 904
def keyW     : UInt64 := 376
def keyH     : UInt64 := 312
def keyRow0Y : UInt64 := 720
def keyRow1Y : UInt64 := 1072
def keyRow2Y : UInt64 := 1424
def keyRow3Y : UInt64 := 1776

-- 2×2 Action grid: 2 cols × 586 px + 1 gap × 44 px = 1216 px (aligned with keypad edges 64..1280)
def actCol0X : UInt64 := 64
def actCol1X : UInt64 := 694
def actW     : UInt64 := 586
def actH     : UInt64 := 260
def actRow0Y : UInt64 := 2152
def actRow1Y : UInt64 := 2456

/-! ## 3. Button Geometry & Deterministic Hit-Testing (`hitTest`) -/

/-- Left X coordinate of button `k ∈ 0..15`. -/
def btnX (k : UInt64) : UInt64 :=
  if k == 1 || k == 4 || k == 7 || k == 10 then keyCol0X
  else if k == 2 || k == 5 || k == 8 || k == 0 then keyCol1X
  else if k == 3 || k == 6 || k == 9 || k == 11 then keyCol2X
  else if k == 12 || k == 14 then actCol0X
  else if k == 13 || k == 15 then actCol1X
  else 0

/-- Top Y coordinate of button `k ∈ 0..15`. -/
def btnY (k : UInt64) : UInt64 :=
  if k == 1 || k == 2 || k == 3 then keyRow0Y
  else if k == 4 || k == 5 || k == 6 then keyRow1Y
  else if k == 7 || k == 8 || k == 9 then keyRow2Y
  else if k == 10 || k == 0 || k == 11 then keyRow3Y
  else if k == 12 || k == 13 then actRow0Y
  else if k == 14 || k == 15 then actRow1Y
  else 0

/-- Width of button `k ∈ 0..15`. -/
def btnW (k : UInt64) : UInt64 :=
  if k <= 11 then keyW
  else if k <= 15 then actW
  else 0

/-- Height of button `k ∈ 0..15`. -/
def btnH (k : UInt64) : UInt64 :=
  if k <= 11 then keyH
  else if k <= 15 then actH
  else 0

/-- Horizontal center of button `k ∈ 0..15`. -/
def btnCenterX (k : UInt64) : UInt64 :=
  btnX k + (btnW k >>> 1)

/-- Vertical center of button `k ∈ 0..15`. -/
def btnCenterY (k : UInt64) : UInt64 :=
  btnY k + (btnH k >>> 1)

/-- True iff point `(x, y)` falls inside `[rx, rx + rw) × [ry, ry + rh)`. -/
def inRect (x y rx ry rw rh : UInt64) : Bool :=
  x >= rx && x < rx + rw && y >= ry && y < ry + rh

/-- True iff point `(x, y)` falls inside button `k`. -/
def inBtn (x y k : UInt64) : Bool :=
  inRect x y (btnX k) (btnY k) (btnW k) (btnH k)

/-- True iff two axis-aligned rectangles overlap with positive area. -/
def rectsOverlap (x1 y1 w1 h1 x2 y2 w2 h2 : UInt64) : Bool :=
  x1 < x2 + w2 && x2 < x1 + w1 && y1 < y2 + h2 && y2 < y1 + h1

/-- True iff buttons `i` and `j` overlap. -/
def buttonsOverlap (i j : UInt64) : Bool :=
  rectsOverlap (btnX i) (btnY i) (btnW i) (btnH i) (btnX j) (btnY j) (btnW j) (btnH j)

/-- True iff button `k` lies strictly inside the safe OLED area (`y >= 170`, `1344 × 2992`). -/
def buttonInSafeBounds (k : UInt64) : Bool :=
  btnW k > 0 && btnH k > 0 &&
  btnX k + btnW k <= displayWidth &&
  btnY k >= safeTopY &&
  btnY k + btnH k <= displayHeight

/-- Deterministic pure-Lean hit-testing over the 3×4 dialer + 2×2 action grid.
    Returns key code `0..15` on hit, or `0xFF` (`keyNone`) on miss. -/
@[export silo_ui_hit_test]
def hitTest (x y : UInt32) : UInt32 :=
  let x64 := x.toUInt64
  let y64 := y.toUInt64
  if y64 < keyRow0Y || y64 >= actRow1Y + actH || x64 < keyCol0X || x64 >= keyCol2X + keyW then
    keyNone.toUInt32
  else if inBtn x64 y64 1  then 1
  else if inBtn x64 y64 2  then 2
  else if inBtn x64 y64 3  then 3
  else if inBtn x64 y64 4  then 4
  else if inBtn x64 y64 5  then 5
  else if inBtn x64 y64 6  then 6
  else if inBtn x64 y64 7  then 7
  else if inBtn x64 y64 8  then 8
  else if inBtn x64 y64 9  then 9
  else if inBtn x64 y64 10 then 10
  else if inBtn x64 y64 0  then 0
  else if inBtn x64 y64 11 then 11
  else if inBtn x64 y64 12 then 12
  else if inBtn x64 y64 13 then 13
  else if inBtn x64 y64 14 then 14
  else if inBtn x64 y64 15 then 15
  else keyNone.toUInt32

/-! ### Kernel-Verified Layout & Hit-Test Proofs (`decide`) -/

/-- Every button `0..15` has its geometric center hit its exact key code. -/
theorem all_button_centers_hit_exact_key :
    ∀ k : Fin 16,
      hitTest (btnCenterX (UInt64.ofNat k.val)).toUInt32
              (btnCenterY (UInt64.ofNat k.val)).toUInt32 =
        (UInt64.ofNat k.val).toUInt32 := by
  decide

/-- Every button's top-left and bottom-right interior corners hit its exact key code. -/
theorem all_button_corners_hit_exact_key :
    ∀ k : Fin 16,
      let ku := UInt64.ofNat k.val
      hitTest (btnX ku).toUInt32 (btnY ku).toUInt32 = ku.toUInt32 ∧
      hitTest (btnX ku + btnW ku - 1).toUInt32 (btnY ku + btnH ku - 1).toUInt32 = ku.toUInt32 := by
  decide

/-- No two distinct buttons among `0..15` ever overlap. -/
theorem buttons_never_overlap :
    ∀ i j : Fin 16, i ≠ j →
      buttonsOverlap (UInt64.ofNat i.val) (UInt64.ofNat j.val) = false := by
  decide

/-- Every button lies strictly below the punch-hole camera (`y >= 170`) and inside `1344 × 2992`. -/
theorem all_buttons_in_safe_oled_bounds :
    ∀ k : Fin 16, buttonInSafeBounds (UInt64.ofNat k.val) = true := by
  decide

/-- Points inside the punch-hole camera band (`y < 170`) and gaps between buttons return `0xFF`. -/
theorem punch_hole_and_gaps_miss :
    hitTest 672 0 = 0xFF ∧
    hitTest 672 75 = 0xFF ∧
    hitTest 672 150 = 0xFF ∧
    hitTest 672 169 = 0xFF ∧
    hitTest 462 876 = 0xFF ∧
    hitTest 882 876 = 0xFF ∧
    hitTest 252 1052 = 0xFF ∧
    hitTest 672 2282 = 0xFF := by
  decide

/-! ## 4. Pure-Lean Zero-Allocation Dial Buffer State Machine (15 BCD Digits in `UInt64` + `len : UInt32`) -/

def dialMaxLen  : UInt64 := 15
def dialBufMask : UInt64 := 0x0FFFFFFFFFFFFFFF  -- 60 bits = 15 × 4-bit BCD nibbles

/-- Appends dialable key (`0..9`, `10='*'`, `11='#'`) to `buf` if `len < 15`.
    Most-recent digit is shifted into bits `[3:0]` so `9, 1, 1` packs cleanly as `0x911`. -/
@[export silo_ui_dial_append_buf]
def dialAppendBuf (buf : UInt64) (len : UInt32) (key : UInt32) : UInt64 :=
  let len64 := len.toUInt64
  let key64 := key.toUInt64
  if len64 < dialMaxLen && key64 <= keyHash then
    ((buf <<< 4) ||| (key64 &&& 0xF)) &&& dialBufMask
  else
    buf &&& dialBufMask

/-- Returns updated dial buffer length after appending `key` (clamped to `15`). -/
@[export silo_ui_dial_append_len]
def dialAppendLen (len : UInt32) (key : UInt32) : UInt32 :=
  let len64 := len.toUInt64
  let key64 := key.toUInt64
  if len64 < dialMaxLen && key64 <= keyHash then
    (len64 + 1).toUInt32
  else if len64 <= dialMaxLen then
    len
  else
    dialMaxLen.toUInt32

/-- Removes the most-recently entered digit from `buf` if `len > 0`. -/
@[export silo_ui_dial_backspace_buf]
def dialBackspaceBuf (buf : UInt64) (len : UInt32) : UInt64 :=
  if len.toUInt64 == 0 then 0
  else (buf &&& dialBufMask) >>> 4

/-- Returns updated dial buffer length after backspace (clamped at `0`). -/
@[export silo_ui_dial_backspace_len]
def dialBackspaceLen (len : UInt32) : UInt32 :=
  let len64 := len.toUInt64
  if len64 == 0 then 0
  else if len64 <= dialMaxLen then (len64 - 1).toUInt32
  else (dialMaxLen - 1).toUInt32

/-- Clears the dial buffer (returns `0`). -/
@[export silo_ui_dial_clear_buf]
def dialClearBuf (_buf : UInt64) : UInt64 := 0

/-- Clears the dial buffer length (returns `0`). -/
@[export silo_ui_dial_clear_len]
def dialClearLen (_len : UInt32) : UInt32 := 0

/-- Extracts the `idx`-th entered digit left-to-right (`0 <= idx < len`) as `0..11`,
    or `0xFF` if `idx >= len` or `len > 15`. -/
@[export silo_ui_dial_get_digit]
def dialGetDigit (buf : UInt64) (len : UInt32) (idx : UInt32) : UInt32 :=
  let len64 := len.toUInt64
  let idx64 := idx.toUInt64
  if len64 == 0 || len64 > dialMaxLen || idx64 >= len64 then
    keyNone.toUInt32
  else
    let shift := (len64 - 1 - idx64) <<< 2
    ((buf >>> shift) &&& 0xF).toUInt32

/-- Packs `(buf, len)` into a single `UInt64`: bits `[63:60]` = `len`, bits `[59:0]` = 15 BCD digits. -/
def dialStatePack (buf : UInt64) (len : UInt32) : UInt64 :=
  let l := if len.toUInt64 <= dialMaxLen then len.toUInt64 else dialMaxLen
  (l <<< 60) ||| (buf &&& dialBufMask)

/-- Extracts the 60-bit BCD digit payload from a packed dial state. -/
@[export silo_ui_dial_state_buf]
def dialStateBuf (state : UInt64) : UInt64 :=
  state &&& dialBufMask

/-- Extracts the digit count (`0..15`) from a packed dial state. -/
@[export silo_ui_dial_state_len]
def dialStateLen (state : UInt64) : UInt32 :=
  ((state >>> 60) &&& 0xF).toUInt32

/-- Single-word zero-allocation state transition for a key press `0..15`:
    - `0..11` (`0..9`, `*`, `#`): appends digit (up to 15)
    - `13` (`DEL`): backspaces one digit
    - `12` (`CALL`), `14` (`VAULT`), `15` (`FASTBOOT`), `0xFF`: preserves buffer for caller action. -/
@[export silo_ui_dial_step]
def dialStep (state : UInt64) (key : UInt32) : UInt64 :=
  let buf := dialStateBuf state
  let len := dialStateLen state
  let k64 := key.toUInt64
  if k64 <= keyHash then
    dialStatePack (dialAppendBuf buf len key) (dialAppendLen len key)
  else if k64 == keyDel then
    dialStatePack (dialBackspaceBuf buf len) (dialBackspaceLen len)
  else
    state

/-- Maps a 4-bit BCD dial nibble (`0..11`) to its ASCII code (`'0'..'9'`, `'*'`, `'#'`). -/
def digitToAscii (d : UInt64) : UInt64 :=
  if d <= 9 then 0x30 + d
  else if d == 10 then 0x2A  -- '*'
  else if d == 11 then 0x23  -- '#'
  else 0x20                  -- ' '

/-! ### Kernel-Verified Dial Buffer Proofs (`decide`) -/

theorem dial_append_911 :
    let s1 := dialStep 0 9
    let s2 := dialStep s1 1
    let s3 := dialStep s2 1
    dialStateBuf s3 = 0x911 ∧
    dialStateLen s3 = 3 ∧
    dialGetDigit (dialStateBuf s3) (dialStateLen s3) 0 = 9 ∧
    dialGetDigit (dialStateBuf s3) (dialStateLen s3) 1 = 1 ∧
    dialGetDigit (dialStateBuf s3) (dialStateLen s3) 2 = 1 := by
  decide

theorem dial_preserves_leading_zeros :
    let s1 := dialStep 0 0
    let s2 := dialStep s1 0
    let s3 := dialStep s2 7
    dialStateLen s3 = 3 ∧
    dialGetDigit (dialStateBuf s3) (dialStateLen s3) 0 = 0 ∧
    dialGetDigit (dialStateBuf s3) (dialStateLen s3) 1 = 0 ∧
    dialGetDigit (dialStateBuf s3) (dialStateLen s3) 2 = 7 := by
  decide

theorem dial_star_hash_and_backspace :
    let s1 := dialStep 0 10
    let s2 := dialStep s1 0
    let s3 := dialStep s2 11
    let s4 := dialStep s3 13
    dialStateLen s3 = 3 ∧
    dialGetDigit (dialStateBuf s3) (dialStateLen s3) 0 = 10 ∧
    dialGetDigit (dialStateBuf s3) (dialStateLen s3) 2 = 11 ∧
    digitToAscii 10 = 0x2A ∧
    digitToAscii 11 = 0x23 ∧
    dialStateLen s4 = 2 ∧
    dialStateBuf s4 = dialStateBuf s2 := by
  decide

theorem dial_underflow_and_overflow_safe :
    dialStep 0 13 = 0 ∧
    dialBackspaceBuf 0 0 = 0 ∧
    dialBackspaceLen 0 = 0 ∧
    dialAppendLen 15 5 = 15 ∧
    dialAppendBuf 0x123456789ABCDEF 15 5 = 0x123456789ABCDEF ∧
    dialClearBuf 0x911 = 0 ∧
    dialClearLen 3 = 0 := by
  decide

/-! ## 5. Zero-Allocation Framebuffer Drawing Primitives -/

@[inline]
private def fillRect (x y w h color : UInt64) : BaseIO Unit :=
  fbFillRect x.toUInt32 y.toUInt32 w.toUInt32 h.toUInt32 color.toUInt32

@[inline]
private def drawCh (x y ch scale fg bg : UInt64) : BaseIO Unit :=
  fbDrawChar x.toUInt32 y.toUInt32 ch.toUInt32 scale.toUInt32 fg.toUInt32 bg.toUInt32

/-- Draws a filled rectangle with a crisp `t`-pixel border. -/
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

/-- Draws `len` (up to 8) ASCII bytes packed little-endian in `packed` at `(x, y)` (zero heap). -/
@[inline]
private def drawPacked (x y scale fg bg packed len : UInt64) : BaseIO Unit :=
  drawPackedLoop x y (scale <<< 3) scale fg bg packed len

/-- Division-free base-10 digit extraction (counts subtractions of `unit`, max 9). -/
private partial def countUnit (val unit acc : UInt64) : UInt64 :=
  if val >= unit && acc < 9 then
    countUnit (val - unit) unit (acc + 1)
  else
    acc

private partial def subUnit (val unit count : UInt64) : UInt64 :=
  if count == 0 then val
  else subUnit (val - unit) unit (count - 1)

/-- Draws a 2-digit zero-padded decimal number (`00..99`) without division/modulo. -/
private def drawDec2 (x y scale fg bg val : UInt64) : BaseIO Unit := do
  let step := scale <<< 3
  let v := if val <= 99 then val else 99
  let d1 := countUnit v 10 0
  let r1 := subUnit v 10 d1
  drawCh x y (0x30 + d1) scale fg bg
  drawCh (x + step) y (0x30 + r1) scale fg bg

/-- Draws a 3-digit right-aligned decimal number (`  0`..`100`) without division/modulo. -/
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

/-- Draws a 4-digit zero-padded decimal number (`0000..9999`) without division/modulo. -/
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

/-! ## 6. Status Bar, Dial Display, Keypad & Touch Crosshair Renderers -/

/-- Renders the crisp top status bar strictly at `y = 188..300` (below punch-hole camera):
    brand label + VAULT lock badge + UFS badge + Touch badge + Battery % gauge. -/
private def drawStatusBar (batteryPct flags : UInt64) : BaseIO Unit := do
  -- Emerald top accent line strictly at y = 170..176
  fillRect 48 170 1248 6 colEmerald
  -- Status bar container (y = 188..300)
  drawBorderBox 48 188 1248 112 2 colPanel colPanelBorder

  -- Left title: "SILO EL2" (scale 3 -> 8 × 24 = 192 px, x = 72..264, y = 232)
  drawPacked 72 232 3 colEmerald colPanel
    (pack8 0x53 0x49 0x4C 0x4F 0x20 0x45 0x4C 0x32) 8

  -- Badge 1: VAULT lock state (x = 292, y = 210, w = 232, h = 68)
  let vaultOk := (flags &&& flagVaultUnlocked) != 0
  let vBg := if vaultOk then colEmeraldDark else colAmberDark
  let vFg := if vaultOk then colEmerald else colAmber
  drawBorderBox 292 210 232 68 2 vBg vFg
  if vaultOk then
    -- "VAULT:OK"
    drawPacked 312 232 3 vFg vBg
      (pack8 0x56 0x41 0x55 0x4C 0x54 0x3A 0x4F 0x4B) 8
  else
    -- "VAULT:LK"
    drawPacked 312 232 3 vFg vBg
      (pack8 0x56 0x41 0x55 0x4C 0x54 0x3A 0x4C 0x4B) 8

  -- Badge 2: UFS status (x = 540, y = 210, w = 192, h = 68)
  let ufsOk := (flags &&& flagUfsOnline) != 0
  let uBg := if ufsOk then colEmeraldDark else colPanel
  let uFg := if ufsOk then colEmerald else colMuted
  drawBorderBox 540 210 192 68 2 uBg uFg
  if ufsOk then
    -- "UFS:OK"
    drawPacked 564 232 3 uFg uBg
      (pack8 0x55 0x46 0x53 0x3A 0x4F 0x4B 0x20 0x20) 6
  else
    -- "UFS:--"
    drawPacked 564 232 3 uFg uBg
      (pack8 0x55 0x46 0x53 0x3A 0x2D 0x2D 0x20 0x20) 6

  -- Badge 3: Touch status (x = 748, y = 210, w = 192, h = 68)
  let tchOk := (flags &&& flagTouchOnline) != 0
  let tBg := if tchOk then colCyanDark else colAmberDark
  let tFg := if tchOk then colCyan else colAmber
  drawBorderBox 748 210 192 68 2 tBg tFg
  if tchOk then
    -- "TCH:ON"
    drawPacked 772 232 3 tFg tBg
      (pack8 0x54 0x43 0x48 0x3A 0x4F 0x4E 0x20 0x20) 6
  else
    -- "TCH:--"
    drawPacked 772 232 3 tFg tBg
      (pack8 0x54 0x43 0x48 0x3A 0x2D 0x2D 0x20 0x20) 6

  -- Badge 4: Battery % + mini charge bar (x = 956, y = 210, w = 316, h = 68)
  let batKnown := batteryPct <= 100
  let bBg :=
    if !batKnown then colPanel
    else if batteryPct >= 30 then colEmeraldDark
    else if batteryPct >= 15 then colAmberDark
    else colRedDark
  let bFg :=
    if !batKnown then colMuted
    else if batteryPct >= 30 then colEmerald
    else if batteryPct >= 15 then colAmber
    else colRed
  drawBorderBox 956 210 316 68 2 bBg bFg
  -- "BAT:" (4 chars = 96 px, x = 976..1072, y = 224)
  drawPacked 976 224 3 bFg bBg (pack4 0x42 0x41 0x54 0x3A) 4
  if batKnown then
    drawDec3Spaced 1072 224 3 bFg bBg batteryPct
    drawCh 1144 224 0x25 3 bFg bBg -- '%'
    -- Mini battery bar (x = 976, y = 258, w = 276, h = 10): fill = batteryPct * 2 + batteryPct/2 (~250 px at 100%)
    fillRect 976 258 276 10 colBg
    let fillW := (batteryPct <<< 1) + (batteryPct >>> 1) + (batteryPct >>> 2) -- 0..275 px
    if fillW > 0 then
      let clamped := if fillW <= 276 then fillW else 276
      fillRect 976 258 clamped 10 bFg
  else
    -- " --%"
    drawPacked 1072 224 3 bFg bBg (pack4 0x20 0x2D 0x2D 0x25) 4
    fillRect 976 258 276 10 colBg

private partial def drawDialDigitsLoop (x y fg bg buf len idx : UInt64) : BaseIO Unit := do
  if idx >= len then return ()
  let d := (dialGetDigit buf len.toUInt32 idx.toUInt32).toUInt64
  drawCh x y (digitToAscii d) 8 fg bg
  drawDialDigitsLoop (x + 72) y fg bg buf len (idx + 1)

/-- Renders the dial number display + live touch-test readout panel (`y = 328..668`). -/
private def drawDialDisplay (flags dialBuf dialLen pressedKey touchX touchY : UInt64) : BaseIO Unit := do
  let calling := (flags &&& flagCallActive) != 0
  let cardBorder := if calling then colEmerald else colPanelBorder
  drawBorderBox 48 328 1248 340 3 colPanel cardBorder

  -- Top caption inside dial card (y = 352, scale 3)
  if calling then
    -- "DIALING " + "[EL2]"
    drawPacked 80 352 3 colEmerald colPanel
      (pack8 0x44 0x49 0x41 0x4C 0x49 0x4E 0x47 0x20) 8
    drawPacked 272 352 3 colEmerald colPanel
      (pack8 0x5B 0x45 0x4C 0x32 0x20 0x53 0x45 0x43) 8
    drawPacked 464 352 3 colEmerald colPanel
      (pack4 0x55 0x52 0x45 0x5D) 4
  else
    -- "SECURE D" + "IALER [E" + "L2]"
    drawPacked 80 352 3 colCyan colPanel
      (pack8 0x53 0x45 0x43 0x55 0x52 0x45 0x20 0x44) 8
    drawPacked 272 352 3 colCyan colPanel
      (pack8 0x49 0x41 0x4C 0x45 0x52 0x20 0x5B 0x45) 8
    drawPacked 464 352 3 colCyan colPanel
      (pack4 0x4C 0x32 0x5D 0x20) 3

  -- Right side length counter: "LEN:XX/15" (9 chars = 216 px, x = 1048..1264)
  let clampedLen := if dialLen <= dialMaxLen then dialLen else dialMaxLen
  drawPacked 1048 352 3 colMuted colPanel (pack4 0x4C 0x45 0x4E 0x3A) 4
  drawDec2 1144 352 3 colWhite colPanel clampedLen
  drawPacked 1192 352 3 colMuted colPanel (pack4 0x2F 0x31 0x35 0x20) 3

  -- Main dialed number area (y = 438, scale 8 -> 64×64 px glyphs, 72 px pitch)
  if clampedLen == 0 then
    -- Centered "ENTER NUMBER" (12 chars × 40 px = 480 px at scale 5 -> x = 432, y = 452)
    drawPacked 432 452 5 colMuted colPanel
      (pack8 0x45 0x4E 0x54 0x45 0x52 0x20 0x4E 0x55) 8
    drawPacked 752 452 5 colMuted colPanel
      (pack4 0x4D 0x42 0x45 0x52) 4
  else
    -- totalW = clampedLen * 72 - 8 = (clampedLen << 6) + (clampedLen << 3) - 8
    let totalW : UInt64 := (clampedLen <<< 6) + (clampedLen <<< 3) - 8
    let startX : UInt64 := (48 : UInt64) + (((1248 : UInt64) - totalW) >>> 1)
    let digFg := if calling then colEmerald else colWhite
    drawDialDigitsLoop startX 438 digFg colPanel dialBuf clampedLen 0

  -- Divider hairline + live touch-test coordinate readout (y = 566..644)
  fillRect 76 566 1192 2 colPanelBorder
  let touched := (flags &&& flagTouchPressed) != 0
  if touched then
    -- "TOUCH X:" (8 chars, x = 80..272) + XXXX (96 px) + " Y:" (72 px) + YYYY (96 px) + "  KEY:" + XX
    drawPacked 80 594 3 colCyan colPanel
      (pack8 0x54 0x4F 0x55 0x43 0x48 0x20 0x58 0x3A) 8
    drawDec4 272 594 3 colWhite colPanel touchX
    drawPacked 368 594 3 colCyan colPanel (pack4 0x20 0x59 0x3A 0x20) 3
    drawDec4 440 594 3 colWhite colPanel touchY
    drawPacked 584 594 3 colCyan colPanel
      (pack8 0x4B 0x45 0x59 0x3A 0x20 0x20 0x20 0x20) 4
    if pressedKey <= 15 then
      drawDec2 680 594 3 colEmerald colPanel pressedKey
    else
      drawPacked 680 594 3 colMuted colPanel (pack4 0x2D 0x2D 0x20 0x20) 2
  else
    -- "TOUCH: READY  (TAP KEYS OR SCREEN)"
    drawPacked 80 594 3 colMuted colPanel
      (pack8 0x54 0x4F 0x55 0x43 0x48 0x3A 0x20 0x52) 8
    drawPacked 272 594 3 colMuted colPanel
      (pack8 0x45 0x41 0x44 0x59 0x20 0x20 0x28 0x54) 8
    drawPacked 464 594 3 colMuted colPanel
      (pack8 0x41 0x50 0x20 0x4B 0x45 0x59 0x53 0x29) 8

/-- Returns classic telephone sub-label packed ASCII (up to 4 chars) for keypad key `0..11`. -/
private def keySubLabel (k : UInt64) : UInt64 :=
  if k == 2 then pack4 0x41 0x42 0x43 0x20      -- "ABC"
  else if k == 3 then pack4 0x44 0x45 0x46 0x20 -- "DEF"
  else if k == 4 then pack4 0x47 0x48 0x49 0x20 -- "GHI"
  else if k == 5 then pack4 0x4A 0x4B 0x4C 0x20 -- "JKL"
  else if k == 6 then pack4 0x4D 0x4E 0x4F 0x20 -- "MNO"
  else if k == 7 then pack4 0x50 0x51 0x52 0x53 -- "PQRS"
  else if k == 8 then pack4 0x54 0x55 0x56 0x20 -- "TUV"
  else if k == 9 then pack4 0x57 0x58 0x59 0x5A -- "WXYZ"
  else if k == 0 then pack4 0x2B 0x20 0x20 0x20 -- "+"
  else 0

private def keySubLabelLen (k : UInt64) : UInt64 :=
  if k == 7 || k == 9 then 4
  else if k == 2 || k == 3 || k == 4 || k == 5 || k == 6 || k == 8 then 3
  else if k == 0 then 1
  else 0

/-- Renders a single button `k ∈ 0..15` in normal (`pressed == 0`) or highlighted (`pressed != 0`) state. -/
@[export silo_ui_draw_key]
def drawKeyByCode (keyCode : UInt32) (pressed : UInt32) : BaseIO Unit := do
  let k := keyCode.toUInt64
  if k > 15 then return ()
  let x := btnX k
  let y := btnY k
  let w := btnW k
  let h := btnH k
  let isDown := pressed.toUInt64 != 0

  if k <= 11 then
    let bg := if isDown then colEmerald else colKeyBg
    let bd := if isDown then colWhite else colKeyBorder
    let fg := if isDown then colKeyPressFg else colWhite
    let subFg := if isDown then colKeyPressFg else colMuted
    drawBorderBox x y w h 3 bg bd
    -- Primary digit at scale 10 (80×80 px), centered in w = 376 -> x + 148, y + 84
    drawCh (x + 148) (y + 84) (digitToAscii k) 10 fg bg
    -- Sub-label at scale 3 (24 px/char), centered at y + 216
    let slen := keySubLabelLen k
    if slen > 0 then
      let sw := (slen <<< 4) + (slen <<< 3) -- slen * 24
      let sx := x + ((w - sw) >>> 1)
      drawPacked sx (y + 216) 3 subFg bg (keySubLabel k) slen
  else if k == keyCall then
    let bg := if isDown then colEmerald else colEmeraldDark
    let bd := if isDown then colWhite else colEmerald
    let fg := if isDown then colKeyPressFg else colEmerald
    drawBorderBox x y w h 4 bg bd
    -- "CALL" (4 chars × 40 px = 160 px at scale 5 -> x + 213, y + 110)
    drawPacked (x + 213) (y + 110) 5 fg bg (pack4 0x43 0x41 0x4C 0x4C) 4
  else if k == keyDel then
    let bg := if isDown then colAmber else colAmberDark
    let bd := if isDown then colWhite else colAmber
    let fg := if isDown then colKeyPressFg else colAmber
    drawBorderBox x y w h 4 bg bd
    -- "DEL" (3 chars × 40 px = 120 px at scale 5 -> x + 233, y + 110)
    drawPacked (x + 233) (y + 110) 5 fg bg (pack4 0x44 0x45 0x4C 0x20) 3
  else if k == keyVault then
    let bg := if isDown then colCyan else colCyanDark
    let bd := if isDown then colWhite else colCyan
    let fg := if isDown then colKeyPressFg else colCyan
    drawBorderBox x y w h 4 bg bd
    -- "VAULT" (5 chars × 40 px = 200 px at scale 5 -> x + 193, y + 110)
    drawPacked (x + 193) (y + 110) 5 fg bg
      (pack8 0x56 0x41 0x55 0x4C 0x54 0x20 0x20 0x20) 5
  else
    -- keyFastboot (15)
    let bg := if isDown then colRed else colRedDark
    let bd := if isDown then colWhite else colRed
    let fg := if isDown then colKeyPressFg else colRed
    drawBorderBox x y w h 4 bg bd
    -- "FASTBOOT" (8 chars × 40 px = 320 px at scale 5 -> x + 133, y + 110)
    drawPacked (x + 133) (y + 110) 5 fg bg
      (pack8 0x46 0x41 0x53 0x54 0x42 0x4F 0x4F 0x54) 8

private partial def drawAllKeysLoop (k pressedKey : UInt64) : BaseIO Unit := do
  if k >= 16 then return ()
  let isDown : UInt32 := if k == pressedKey then 1 else 0
  drawKeyByCode k.toUInt32 isDown
  drawAllKeysLoop (k + 1) pressedKey

/-- Renders a high-visibility touch crosshair strictly inside the safe OLED zone (`y >= 170`). -/
@[export silo_ui_draw_crosshair]
def drawTouchCrosshair (touchX touchY : UInt32) : BaseIO Unit := do
  let tx := touchX.toUInt64
  let ty := touchY.toUInt64
  if tx >= displayWidth || ty < safeTopY || ty >= displayHeight then
    return ()
  -- Horizontal bar (length up to 56 px, thickness 4 px, strictly within [0..1344) × [170..2992))
  let hx0 := if tx >= 28 then tx - 28 else 0
  let hx1 := if tx + 28 <= displayWidth then tx + 28 else displayWidth
  let hy0 :=
    if ty + 2 > displayHeight then displayHeight - 4
    else if ty >= safeTopY + 2 then ty - 2
    else safeTopY
  fillRect hx0 hy0 (hx1 - hx0) 4 colCyan
  -- Vertical bar (length up to 56 px, thickness 4 px, clamped >= safeTopY)
  let vx0 :=
    if tx + 2 > displayWidth then displayWidth - 4
    else if tx >= 2 then tx - 2
    else 0
  let vy0 := if ty >= safeTopY + 28 then ty - 28 else safeTopY
  let vy1 := if ty + 28 <= displayHeight then ty + 28 else displayHeight
  fillRect vx0 vy0 4 (vy1 - vy0) colCyan
  -- Center 16×16 emerald target + 4×4 white core (clamped strictly inside display bounds)
  let bx0 :=
    if tx + 8 > displayWidth then displayWidth - 16
    else if tx >= 8 then tx - 8
    else 0
  let by0 :=
    if ty + 8 > displayHeight then displayHeight - 16
    else if ty >= safeTopY + 8 then ty - 8
    else safeTopY
  fillRect bx0 by0 16 16 colEmerald
  fillRect vx0 hy0 4 4 colWhite

/-- Renders the footer hint strip (`y = 2772..2796`, safely above bottom rounded OLED bezel). -/
private def drawFooter : BaseIO Unit := do
  -- "SILO-EL2" + " PURE-LE" + "AN UI | " + "VOL-: FA" + "STBOOT" (38 chars × 24 = 912 px -> x = 216)
  drawPacked 216 2772 3 colMuted colBg
    (pack8 0x53 0x49 0x4C 0x4F 0x2D 0x45 0x4C 0x32) 8
  drawPacked 408 2772 3 colMuted colBg
    (pack8 0x20 0x50 0x55 0x52 0x45 0x2D 0x4C 0x45) 8
  drawPacked 600 2772 3 colMuted colBg
    (pack8 0x41 0x4E 0x20 0x55 0x49 0x20 0x7C 0x20) 8
  drawPacked 792 2772 3 colMuted colBg
    (pack8 0x56 0x4F 0x4C 0x2D 0x3A 0x20 0x46 0x41) 8
  drawPacked 984 2772 3 colMuted colBg
    (pack8 0x53 0x54 0x42 0x4F 0x4F 0x54 0x20 0x20) 6

/-- Full pure-Lean framebuffer renderer for the Pixel 9 Pro XL (`1344 × 2992`, ARGB8888) phone dialer.
    Draws strictly at `y >= 170` (below punch-hole camera):
      - `batteryPct` : `0..100` (or `> 100` / `0xFF` if unknown)
      - `flags`      : bit 0 = VAULT unlocked, bit 1 = UFS online, bit 2 = Touch online,
                       bit 3 = CALL active, bit 4 = Touch pressed (draw crosshair & live X/Y)
      - `dialBuf`    : packed 15 × 4-bit BCD digits in `[59:0]`
      - `dialLen`    : `0..15`
      - `pressedKey` : `0..15` to highlight active key, or `0xFF` for none
      - `touchX/Y`   : touch coordinates (`0..1343`, `0..2991`) -/
@[export silo_ui_draw_dialer]
def drawDialer
    (batteryPct flags : UInt32)
    (dialBuf : UInt64)
    (dialLen pressedKey touchX touchY : UInt32) : BaseIO Unit := do
  -- Clear safe OLED region (y = 170..2992) without touching punch-hole band y = 0..169
  fillRect 0 safeTopY displayWidth (displayHeight - safeTopY) colBg
  drawStatusBar batteryPct.toUInt64 flags.toUInt64
  drawDialDisplay flags.toUInt64 dialBuf dialLen.toUInt64 pressedKey.toUInt64 touchX.toUInt64 touchY.toUInt64
  drawAllKeysLoop 0 pressedKey.toUInt64
  drawFooter
  if (flags.toUInt64 &&& flagTouchPressed) != 0 then
    drawTouchCrosshair touchX touchY

end SiloPhoneUi
