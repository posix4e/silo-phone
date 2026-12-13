/-! # SiloHwDash — Pure Lean 4 Pixel 9 Pro XL (`komodo`) Motherboard Chip Matrix Dashboard

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`)
Display: 1344 × 2992 OLED, 32-bit `ARGB8888`.
Bounds:  Strictly inside Track 1's Phone Shell body (`x ∈ [0, 1344)`, `y ∈ [276, 2732)`),
         leaving the persistent top status bar (`170..268`) and 5-app bottom dock (`2740..2956`)
         completely untouched!

Layout inside `y = 276..2732`:
  - Header strip (`y = 292..374`): `KOMODO CHIP MATRIX` + live `XX/14 ONLINE` counter
  - 2-column × 7-row Onboard Chip Matrix (`y = 390..2140`, 14 real motherboard chips):
      * Row 0: `PMIC S2MPG14/15`   | `GAUGE MAX77779`
      * Row 1: `TOUCH S3908`       | `HAPTICS CS40L26A`
      * Row 2: `AUDIO CS35L41 L+R` | `UFS 4.0 + EXT4`
      * Row 3: `USB DWC3 + TCPC`   | `S2MPU v9 FIREWALL`
      * Row 4: `WIFI7 BCM4390`     | `BT 5.4 BCM4390`
      * Row 5: `5G MODEM S5400`    | `CAM GNK+IMX858`
      * Row 6: `NFC ST21 + ST54L`  | `UWB / WLC / FP`
  - Live power telemetry footer (`y = 2156..2268`): `VCELL`, signed `CURR mA`, `TEMP C`, `SOC %`, `DRIVERS: 44 LEAN4`
  - 3 Tactile Action Buttons (`y = 2300..2680`, strictly above dock `y = 2740`):
      * `0`: `PROBE CHIPS` (`36, 2300, 1272, 176`)
      * `1`: `< RADIO/NET` (`36, 2504, 622, 176`)
      * `2`: `< BOOT LOG`  (`686, 2504, 622, 176`)

Freestanding ARM64 EL2 invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` / heap allocations (`UInt32` / `UInt64` / `Bool` only).
  - Reuses existing `el2_fb_fill_rect` / `el2_fb_draw_char` externs (0 new C externs, 0 `lean.h` changes).
  - Exhaustive kernel-checked `decide` proof bundles over `Fin 3` (buttons) and `Fin 14` (chip grid).
-/

namespace SiloHwDash

/-! ## 1. Narrow Framebuffer Boundary (shared with `pixel_main.c`) -/

@[extern "el2_fb_fill_rect"]
opaque fbFillRect (x y w h color : UInt32) : BaseIO Unit

@[extern "el2_fb_draw_char"]
opaque fbDrawChar (x y ch scale fg bg : UInt32) : BaseIO Unit

/-! ## 2. Shell Bounds, Chip Status Codes, Grid & Button Geometry -/

def displayWidth  : UInt64 := 1344
def shellTopY     : UInt64 := 276
def shellBottomY  : UInt64 := 2732
def shellHeight   : UInt64 := 2456

-- Chip status levels (`0..3`)
def stOff         : UInt64 := 0 -- slate
def stSleep       : UInt64 := 1 -- amber
def stReady       : UInt64 := 2 -- cyan
def stOnline      : UInt64 := 3 -- emerald

-- Grid geometry (`2 × 7` = 14 chips inside `y = 390..2140`)
def gridCol0X     : UInt64 := 36
def gridCol1X     : UInt64 := 686  -- 36 + 622 + 28
def gridCellW     : UInt64 := 622  -- 622*2 + 28 = 1272, right = 1308
def gridCellH     : UInt64 := 232  -- 7*232 + 6*18 = 1732 -> y = 396..2128
def gridTopMinY   : UInt64 := 390
def gridBotMaxY   : UInt64 := 2140

-- Button IDs (`0..2`, `0xFF` = miss)
def btnProbeChips : UInt64 := 0
def btnRadioNet   : UInt64 := 1
def btnBootLog    : UInt64 := 2
def btnNone       : UInt64 := 0xFF

-- 3 large tactile buttons strictly inside `y = 2300..2680` (< `2732` < dock `2740`)
def btn0X         : UInt64 := 36
def btn0Y         : UInt64 := 2300
def btn0W         : UInt64 := 1272
def btn0H         : UInt64 := 176  -- 2300..2476
def btn1X         : UInt64 := 36
def btn1Y         : UInt64 := 2504
def btn1W         : UInt64 := 622
def btn1H         : UInt64 := 176  -- 2504..2680
def btn2X         : UInt64 := 686
def btn2Y         : UInt64 := 2504
def btn2W         : UInt64 := 622
def btn2H         : UInt64 := 176  -- 2504..2680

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
def colWhite       : UInt64 := 0xFFE6EDF3
def colMuted       : UInt64 := 0xFF7D93B0
def colSlate       : UInt64 := 0xFF475870
def colPressFg     : UInt64 := 0xFF061019

/-! ## 3. Grid Cell & Action Button Geometry + Hit-Testing (`silo_hwdash_hit_test`) -/

def gridCellX (idx : UInt64) : UInt64 :=
  if (idx &&& 1) == 0 then gridCol0X else gridCol1X

def gridCellY (idx : UInt64) : UInt64 :=
  let r := idx >>> 1
  if r == 0 then 396
  else if r == 1 then 646
  else if r == 2 then 896
  else if r == 3 then 1146
  else if r == 4 then 1396
  else if r == 5 then 1646
  else if r == 6 then 1896
  else 0

def btnX (b : UInt64) : UInt64 :=
  if b == 0 then btn0X
  else if b == 1 then btn1X
  else if b == 2 then btn2X
  else 0

def btnY (b : UInt64) : UInt64 :=
  if b == 0 then btn0Y
  else if b == 1 then btn1Y
  else if b == 2 then btn2Y
  else 0

def btnW (b : UInt64) : UInt64 :=
  if b == 0 then btn0W
  else if b == 1 then btn1W
  else if b == 2 then btn2W
  else 0

def btnH (b : UInt64) : UInt64 :=
  if b == 0 then btn0H
  else if b == 1 then btn1H
  else if b == 2 then btn2H
  else 0

def btnCenterX (b : UInt64) : UInt64 := btnX b + (btnW b >>> 1)
def btnCenterY (b : UInt64) : UInt64 := btnY b + (btnH b >>> 1)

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
  btnY b >= 2300 &&
  btnY b + btnH b <= 2680 &&
  btnY b + btnH b < shellBottomY

def gridCellInBounds (idx : UInt64) : Bool :=
  idx < 14 &&
  gridCellX idx + gridCellW <= displayWidth &&
  gridCellY idx >= gridTopMinY &&
  gridCellY idx + gridCellH <= gridBotMaxY

def gridCellsOverlap (i j : UInt64) : Bool :=
  rectsOverlap (gridCellX i) (gridCellY i) gridCellW gridCellH
               (gridCellX j) (gridCellY j) gridCellW gridCellH

/-- Deterministic hit-testing for the 3 Hardware Dashboard action buttons (`y = 2300..2680`).
    Returns `0` (`PROBE CHIPS`), `1` (`< RADIO/NET`), `2` (`< BOOT LOG`), or `0xFF` on miss. -/
@[export silo_hwdash_hit_test]
def hwDashHitTest (x y : UInt32) : UInt32 :=
  let x64 := x.toUInt64
  let y64 := y.toUInt64
  if y64 < btn0Y || y64 >= btn1Y + btn1H || x64 < btn0X || x64 >= btn0X + btn0W then
    btnNone.toUInt32
  else if inBtn x64 y64 0 then 0
  else if inBtn x64 y64 1 then 1
  else if inBtn x64 y64 2 then 2
  else btnNone.toUInt32

/-- Returns packed `(x <<< 48) ||| (y <<< 32) ||| (w <<< 16) ||| h` for dirty-rect scanline flush. -/
@[export silo_hwdash_btn_bounds]
def hwDashBtnBounds (btnId : UInt32) : UInt64 :=
  let b := btnId.toUInt64
  if b > 2 then 0
  else
    ((btnX b &&& 0xFFFF) <<< 48) |||
    ((btnY b &&& 0xFFFF) <<< 32) |||
    ((btnW b &&& 0xFFFF) <<< 16) |||
    (btnH b &&& 0xFFFF)

/-! ### Exhaustive Kernel-Checked `decide` Proofs Over `Fin 3` & `Fin 14` -/

theorem hwdash_all_buttons_in_shell_bounds :
    ∀ b : Fin 3, btnInShellBounds (UInt64.ofNat b.val) = true := by
  decide

theorem hwdash_buttons_never_overlap :
    ∀ i j : Fin 3, i ≠ j →
      buttonsOverlap (UInt64.ofNat i.val) (UInt64.ofNat j.val) = false := by
  decide

theorem hwdash_all_centers_hit_exact :
    ∀ b : Fin 3,
      let bu := UInt64.ofNat b.val
      hwDashHitTest (btnCenterX bu).toUInt32 (btnCenterY bu).toUInt32 = bu.toUInt32 := by
  decide

theorem hwdash_all_corners_hit_exact :
    ∀ b : Fin 3,
      let bu := UInt64.ofNat b.val
      hwDashHitTest (btnX bu).toUInt32 (btnY bu).toUInt32 = bu.toUInt32 ∧
      hwDashHitTest (btnX bu + btnW bu - 1).toUInt32
                    (btnY bu + btnH bu - 1).toUInt32 = bu.toUInt32 := by
  decide

theorem hwdash_grid_all_14_cells_in_bounds :
    ∀ idx : Fin 14, gridCellInBounds (UInt64.ofNat idx.val) = true := by
  decide

theorem hwdash_grid_cells_never_overlap :
    ∀ i j : Fin 14, i ≠ j →
      gridCellsOverlap (UInt64.ofNat i.val) (UInt64.ofNat j.val) = false := by
  decide

theorem hwdash_chrome_grid_and_gaps_miss :
    hwDashHitTest 672 0 = 0xFF ∧
    hwDashHitTest 672 200 = 0xFF ∧
    hwDashHitTest 672 1000 = 0xFF ∧
    hwDashHitTest 672 2200 = 0xFF ∧
    hwDashHitTest 672 2490 = 0xFF ∧
    hwDashHitTest 672 2592 = 0xFF ∧
    hwDashHitTest 672 2750 = 0xFF := by
  decide

/-! ## 4. Chip Status Resolution & Zero-Allocation Formatting Helpers -/

/-- Resolves status level (`0=OFF`, `1=SLEEP`, `2=READY`, `3=ONLINE`) for chip `idx ∈ 0..13`. -/
def chipStatus (idx onlineMask audioMask btWord nfcWord compWord : UInt64) : UInt64 :=
  let bitSet := ((onlineMask >>> idx) &&& 1) != 0
  if idx == 4 then
    -- AUDIO CS35L41 L+R: mask 3 = L+R ONLINE, 1 or 2 = single-channel READY
    let am := audioMask &&& 3
    if am == 3 then stOnline
    else if am != 0 || bitSet then stReady
    else stOff
  else if idx == 9 then
    -- BT 5.4 BCM4390: bit 63 set = HCI ONLINE, non-zero = READY, else SLEEP
    if (btWord >>> 63) == 1 || bitSet then stOnline
    else if btWord != 0 then stReady
    else stSleep
  else if idx == 10 then
    -- 5G MODEM S5400: bit 10 = ONLINE, else if S2MPU active (bit 7) = SLEEP (caged)
    if bitSet then stOnline
    else if ((onlineMask >>> 7) &&& 1) != 0 then stSleep
    else stOff
  else if idx == 11 then
    -- CAM GNK+IMX858: bit 11 = ONLINE, else READY when PMIC online
    if bitSet then stOnline
    else if (onlineMask &&& 1) != 0 then stReady
    else stOff
  else if idx == 12 then
    -- NFC ST21 + ST54L: bit 63 = NCI 2.0 ONLINE, non-zero = READY, else SLEEP
    if (nfcWord >>> 63) == 1 || bitSet then stOnline
    else if nfcWord != 0 then stReady
    else stSleep
  else if idx == 13 then
    -- UWB / WLC / FP: bit 63 = ONLINE, non-zero = READY, else SLEEP
    if (compWord >>> 63) == 1 || bitSet then stOnline
    else if compWord != 0 then stReady
    else stSleep
  else
    if bitSet then stOnline else stOff

private partial def countOnlineLoop (idx acc onlineMask audioMask btWord nfcWord compWord : UInt64) : UInt64 :=
  if idx >= 14 then acc
  else
    let st := chipStatus idx onlineMask audioMask btWord nfcWord compWord
    let acc' := if st >= stReady then acc + 1 else acc
    countOnlineLoop (idx + 1) acc' onlineMask audioMask btWord nfcWord compWord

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
  if v <= 9 then 0x30 + v else 0x37 + v

private def drawHex2 (x y scale fg bg val : UInt64) : BaseIO Unit := do
  let step := scale <<< 3
  drawCh x y (hexDigitAscii (val >>> 4)) scale fg bg
  drawCh (x + step) y (hexDigitAscii val) scale fg bg

private def drawHex4 (x y scale fg bg val : UInt64) : BaseIO Unit := do
  let step := scale <<< 3
  drawHex2 x y scale fg bg (val >>> 8)
  drawHex2 (x + (step <<< 1)) y scale fg bg val

private def drawHex8 (x y scale fg bg val : UInt64) : BaseIO Unit := do
  let step := scale <<< 3
  drawHex4 x y scale fg bg (val >>> 16)
  drawHex4 (x + (step <<< 2)) y scale fg bg val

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

/-! ## 5. Dirty-Rect Single-Button Renderer (`silo_hwdash_draw_btn`) -/

/-- Redraws ONLY Hardware Dashboard button `btnId ∈ 0..2` (`0=PROBE CHIPS`, `1=< RADIO/NET`,
    `2=< BOOT LOG`) in normal (`pressed == 0`) or highlighted (`pressed != 0`) state. -/
@[export silo_hwdash_draw_btn]
def hwDashDrawBtn (btnId pressed : UInt32) : BaseIO Unit := do
  let b := btnId.toUInt64
  if b > 2 then return ()
  let x := btnX b
  let y := btnY b
  let w := btnW b
  let h := btnH b
  let isDown := pressed.toUInt64 != 0

  if b == btnProbeChips then
    let bg := if isDown then colEmerald else colEmeraldDark
    let bd := if isDown then colWhite else colEmerald
    let fg := if isDown then colPressFg else colEmerald
    let subFg := if isDown then colPressFg else colWhite
    drawBorderBox x y w h 4 bg bd
    -- "PROBE CHIPS" (11 × 40 = 440 px at scale 5 -> x + 416, y + 44)
    drawPacked (x + 416) (y + 44) 5 fg bg
      (pack8 0x50 0x52 0x4F 0x42 0x45 0x20 0x43 0x48) 8
    drawPacked (x + 736) (y + 44) 5 fg bg (pack4 0x49 0x50 0x53 0x20) 3
    -- Subtitle: "BT + NFC + STEREO AUDIO + SENSORS" (33 × 16 = 528 px at scale 2 -> x + 372, y + 118)
    drawPacked (x + 372) (y + 118) 2 subFg bg (pack8 0x42 0x54 0x20 0x2B 0x20 0x4E 0x46 0x43) 8
    drawPacked (x + 500) (y + 118) 2 subFg bg (pack8 0x20 0x2B 0x20 0x53 0x54 0x45 0x52 0x45) 8
    drawPacked (x + 628) (y + 118) 2 subFg bg (pack8 0x4F 0x20 0x41 0x55 0x44 0x49 0x4F 0x20) 8
    drawPacked (x + 756) (y + 118) 2 subFg bg (pack8 0x2B 0x20 0x53 0x45 0x4E 0x53 0x4F 0x52) 8
    drawCh (x + 884) (y + 118) 0x53 2 subFg bg
  else if b == btnRadioNet then
    let bg := if isDown then colCyan else colCyanDark
    let bd := if isDown then colWhite else colCyan
    let fg := if isDown then colPressFg else colCyan
    drawBorderBox x y w h 4 bg bd
    -- "< RADIO/NET" (11 × 32 = 352 px at scale 4 -> x + 135, y + 72)
    drawPacked (x + 135) (y + 72) 4 fg bg
      (pack8 0x3C 0x20 0x52 0x41 0x44 0x49 0x4F 0x2F) 8
    drawPacked (x + 391) (y + 72) 4 fg bg (pack4 0x4E 0x45 0x54 0x20) 3
  else
    -- btnBootLog (2)
    let bg := if isDown then colWhite else colPanelInner
    let bd := if isDown then colCyan else colBorder
    let fg := if isDown then colPressFg else colWhite
    drawBorderBox x y w h 4 bg bd
    -- "< BOOT LOG" (10 × 32 = 320 px at scale 4 -> x + 151, y + 72)
    drawPacked (x + 151) (y + 72) 4 fg bg
      (pack8 0x3C 0x20 0x42 0x4F 0x4F 0x54 0x20 0x4C) 8
    drawPacked (x + 407) (y + 72) 4 fg bg (pack4 0x4F 0x47 0x20 0x20) 2

/-! ## 6. 14-Chip Matrix Cell & Power Telemetry Renderers -/

private def drawChipCardShell (x y st : UInt64) : BaseIO Unit := do
  let acc :=
    if st == stOnline then colEmerald
    else if st == stReady then colCyan
    else if st == stSleep then colAmber
    else colSlate
  let pBg :=
    if st == stOnline then colEmeraldDark
    else if st == stReady then colCyanDark
    else if st == stSleep then colAmberDark
    else colPanelInner
  let bd := if st == stOnline then colEmerald else if st == stReady then colCyan else colBorder
  drawBorderBox x y gridCellW gridCellH 2 colPanel bd
  -- Left vertical status stripe
  fillRect (x + 2) (y + 2) 8 (gridCellH - 4) acc
  -- Top-right status pill (w = 136, h = 40 at x + 468, y + 18)
  drawBorderBox (x + 468) (y + 18) 136 40 2 pBg acc
  -- Crisp status dot inside pill
  fillRect (x + 478) (y + 32) 12 12 acc
  if st == stOnline then
    drawPacked (x + 498) (y + 30) 2 acc pBg (pack8 0x4F 0x4E 0x4C 0x49 0x4E 0x45 0x20 0x20) 6
  else if st == stReady then
    drawPacked (x + 498) (y + 30) 2 acc pBg (pack8 0x52 0x45 0x41 0x44 0x59 0x20 0x20 0x20) 5
  else if st == stSleep then
    drawPacked (x + 498) (y + 30) 2 acc pBg (pack8 0x53 0x4C 0x45 0x45 0x50 0x20 0x20 0x20) 5
  else
    drawPacked (x + 498) (y + 30) 2 acc pBg (pack4 0x4F 0x46 0x46 0x20) 3

private def drawChipCell
    (idx onlineMask audioMask btWord nfcWord compWord : UInt64) : BaseIO Unit := do
  let x  := gridCellX idx
  let y  := gridCellY idx
  let st := chipStatus idx onlineMask audioMask btWord nfcWord compWord
  drawChipCardShell x y st

  let tx := x + 24
  let titleCol := if st >= stReady then colWhite else colMuted

  if idx == 0 then
    -- Row 0 Col 0: "PMIC S2MPG14/15"
    drawPacked tx (y + 28) 3 titleCol colPanel (pack8 0x50 0x4D 0x49 0x43 0x20 0x53 0x32 0x4D) 8
    drawPacked (tx + 192) (y + 28) 3 titleCol colPanel (pack8 0x50 0x47 0x31 0x34 0x2F 0x31 0x35 0x20) 7
    drawPacked tx (y + 104) 2 colCyan colPanel (pack8 0x41 0x43 0x50 0x4D 0x20 0x43 0x48 0x32) 8
    drawPacked (tx + 128) (y + 104) 2 colMuted colPanel (pack8 0x20 0x7C 0x20 0x53 0x50 0x45 0x45 0x44) 8
    drawCh (tx + 256) (y + 104) 0x59 2 colMuted colPanel
    drawPacked tx (y + 158) 2 colMuted colPanel (pack8 0x43 0x48 0x49 0x50 0x49 0x44 0x3A 0x30) 8
    drawPacked (tx + 128) (y + 158) 2 colEmerald colPanel (pack8 0x78 0x31 0x30 0x20 0x4C 0x34 0x2F 0x4C) 8
    drawPacked (tx + 256) (y + 158) 2 colEmerald colPanel (pack4 0x32 0x35 0x20 0x20) 2
  else if idx == 1 then
    -- Row 0 Col 1: "GAUGE MAX77779"
    drawPacked tx (y + 28) 3 titleCol colPanel (pack8 0x47 0x41 0x55 0x47 0x45 0x20 0x4D 0x41) 8
    drawPacked (tx + 192) (y + 28) 3 titleCol colPanel (pack8 0x58 0x37 0x37 0x37 0x37 0x39 0x20 0x20) 6
    drawPacked tx (y + 104) 2 colCyan colPanel (pack8 0x48 0x53 0x49 0x32 0x43 0x36 0x20 0x30) 8
    drawPacked (tx + 128) (y + 104) 2 colMuted colPanel (pack8 0x78 0x33 0x36 0x2F 0x36 0x36 0x2F 0x36) 8
    drawCh (tx + 256) (y + 104) 0x30 2 colMuted colPanel
    drawPacked tx (y + 158) 2 colMuted colPanel (pack8 0x52 0x45 0x50 0x53 0x4F 0x43 0x20 0x2B) 8
    drawPacked (tx + 128) (y + 158) 2 colEmerald colPanel (pack8 0x20 0x52 0x53 0x42 0x4D 0x20 0x4F 0x4B) 8
  else if idx == 2 then
    -- Row 1 Col 0: "TOUCH S3908"
    drawPacked tx (y + 28) 3 titleCol colPanel (pack8 0x54 0x4F 0x55 0x43 0x48 0x20 0x53 0x33) 8
    drawPacked (tx + 192) (y + 28) 3 titleCol colPanel (pack4 0x39 0x30 0x38 0x20) 3
    drawPacked tx (y + 104) 2 colCyan colPanel (pack8 0x53 0x50 0x49 0x32 0x30 0x20 0x54 0x43) 8
    drawPacked (tx + 128) (y + 104) 2 colMuted colPanel (pack8 0x4D 0x20 0x56 0x31 0x20 0x36 0x30 0x48) 8
    drawCh (tx + 256) (y + 104) 0x5A 2 colMuted colPanel
    drawPacked tx (y + 158) 2 colMuted colPanel (pack8 0x30 0x78 0x31 0x31 0x31 0x44 0x30 0x30) 8
    drawPacked (tx + 128) (y + 158) 2 colEmerald colPanel (pack8 0x30 0x30 0x20 0x48 0x44 0x52 0x3A 0x41) 8
    drawCh (tx + 256) (y + 158) 0x35 2 colEmerald colPanel
  else if idx == 3 then
    -- Row 1 Col 1: "HAPTICS CS40L26"
    drawPacked tx (y + 28) 3 titleCol colPanel (pack8 0x48 0x41 0x50 0x54 0x49 0x43 0x53 0x20) 8
    drawPacked (tx + 192) (y + 28) 3 titleCol colPanel (pack8 0x43 0x53 0x34 0x30 0x4C 0x32 0x36 0x20) 7
    drawPacked tx (y + 104) 2 colCyan colPanel (pack8 0x48 0x53 0x49 0x32 0x43 0x39 0x20 0x30) 8
    drawPacked (tx + 128) (y + 104) 2 colMuted colPanel (pack8 0x78 0x34 0x33 0x20 0x48 0x41 0x4C 0x4F) 8
    drawPacked tx (y + 158) 2 colMuted colPanel (pack8 0x44 0x45 0x56 0x49 0x44 0x3A 0x34 0x30) 8
    drawPacked (tx + 128) (y + 158) 2 colEmerald colPanel (pack8 0x41 0x32 0x36 0x30 0x20 0x41 0x31 0x20) 7
  else if idx == 4 then
    -- Row 2 Col 0: "AUDIO CS35L41"
    drawPacked tx (y + 28) 3 titleCol colPanel (pack8 0x41 0x55 0x44 0x49 0x4F 0x20 0x43 0x53) 8
    drawPacked (tx + 192) (y + 28) 3 titleCol colPanel (pack8 0x33 0x35 0x4C 0x34 0x31 0x20 0x20 0x20) 5
    drawPacked tx (y + 104) 2 colCyan colPanel (pack8 0x53 0x50 0x49 0x31 0x39 0x20 0x4C 0x2B) 8
    drawPacked (tx + 128) (y + 104) 2 colMuted colPanel (pack8 0x52 0x20 0x4D 0x41 0x53 0x4B 0x3A 0x30) 8
    drawCh (tx + 256) (y + 104) 0x78 2 colMuted colPanel
    drawHex2 (tx + 272) (y + 104) 2 colEmerald colPanel (audioMask &&& 0xFF)
    drawPacked tx (y + 158) 2 colMuted colPanel (pack8 0x44 0x45 0x56 0x49 0x44 0x3A 0x30 0x33) 8
    drawPacked (tx + 128) (y + 158) 2 colEmerald colPanel (pack8 0x35 0x41 0x34 0x30 0x20 0x42 0x32 0x20) 7
  else if idx == 5 then
    -- Row 2 Col 1: "UFS 4.0 + EXT4"
    drawPacked tx (y + 28) 3 titleCol colPanel (pack8 0x55 0x46 0x53 0x20 0x34 0x2E 0x30 0x20) 8
    drawPacked (tx + 192) (y + 28) 3 titleCol colPanel (pack8 0x2B 0x20 0x45 0x58 0x54 0x34 0x20 0x20) 6
    drawPacked tx (y + 104) 2 colCyan colPanel (pack8 0x55 0x46 0x53 0x48 0x43 0x49 0x20 0x30) 8
    drawPacked (tx + 128) (y + 104) 2 colMuted colPanel (pack8 0x78 0x31 0x33 0x32 0x30 0x30 0x30 0x30) 8
    drawCh (tx + 256) (y + 104) 0x30 2 colMuted colPanel
    drawPacked tx (y + 158) 2 colMuted colPanel (pack8 0x47 0x50 0x54 0x20 0x33 0x34 0x20 0x2B) 8
    drawPacked (tx + 128) (y + 158) 2 colEmerald colPanel (pack8 0x20 0x42 0x4C 0x41 0x4B 0x45 0x33 0x20) 7
  else if idx == 6 then
    -- Row 3 Col 0: "USB DWC3 + TCPC"
    drawPacked tx (y + 28) 3 titleCol colPanel (pack8 0x55 0x53 0x42 0x20 0x44 0x57 0x43 0x33) 8
    drawPacked (tx + 192) (y + 28) 3 titleCol colPanel (pack8 0x20 0x2B 0x20 0x54 0x43 0x50 0x43 0x20) 7
    drawPacked tx (y + 104) 2 colCyan colPanel (pack8 0x31 0x38 0x44 0x31 0x3A 0x35 0x31 0x31) 8
    drawPacked (tx + 128) (y + 104) 2 colMuted colPanel (pack8 0x30 0x20 0x54 0x43 0x50 0x43 0x3A 0x32) 8
    drawCh (tx + 256) (y + 104) 0x35 2 colMuted colPanel
    drawPacked tx (y + 158) 2 colMuted colPanel (pack8 0x44 0x57 0x43 0x33 0x3A 0x33 0x33 0x33) 8
    drawPacked (tx + 128) (y + 158) 2 colEmerald colPanel (pack8 0x31 0x33 0x31 0x33 0x30 0x20 0x48 0x53) 8
  else if idx == 7 then
    -- Row 3 Col 1: "S2MPU V9 FW"
    drawPacked tx (y + 28) 3 titleCol colPanel (pack8 0x53 0x32 0x4D 0x50 0x55 0x20 0x56 0x39) 8
    drawPacked (tx + 192) (y + 28) 3 titleCol colPanel (pack8 0x20 0x46 0x49 0x52 0x45 0x57 0x4C 0x20) 7
    drawPacked tx (y + 104) 2 colCyan colPanel (pack8 0x48 0x53 0x49 0x30 0x2F 0x31 0x2F 0x32) 8
    drawPacked (tx + 128) (y + 104) 2 colMuted colPanel (pack8 0x2F 0x44 0x50 0x55 0x20 0x53 0x4D 0x50) 8
    drawCh (tx + 256) (y + 104) 0x54 2 colMuted colPanel
    drawPacked tx (y + 158) 2 colMuted colPanel (pack8 0x56 0x45 0x52 0x3A 0x39 0x30 0x30 0x30) 8
    drawPacked (tx + 128) (y + 158) 2 colEmerald colPanel (pack8 0x30 0x30 0x30 0x30 0x20 0x43 0x41 0x47) 8
    drawCh (tx + 256) (y + 158) 0x45 2 colEmerald colPanel
  else if idx == 8 then
    -- Row 4 Col 0: "WIFI7 BCM4390"
    drawPacked tx (y + 28) 3 titleCol colPanel (pack8 0x57 0x49 0x46 0x49 0x37 0x20 0x42 0x43) 8
    drawPacked (tx + 192) (y + 28) 3 titleCol colPanel (pack8 0x4D 0x34 0x33 0x39 0x30 0x20 0x20 0x20) 5
    drawPacked tx (y + 104) 2 colCyan colPanel (pack8 0x50 0x43 0x49 0x45 0x31 0x20 0x48 0x53) 8
    drawPacked (tx + 128) (y + 104) 2 colMuted colPanel (pack8 0x49 0x32 0x20 0x44 0x48 0x43 0x50 0x2B) 8
    drawPacked (tx + 256) (y + 104) 2 colMuted colPanel (pack4 0x54 0x43 0x50 0x20) 3
    drawPacked tx (y + 158) 2 colMuted colPanel (pack8 0x56 0x49 0x44 0x3A 0x31 0x34 0x45 0x34) 8
    drawPacked (tx + 128) (y + 158) 2 colEmerald colPanel (pack8 0x3A 0x34 0x34 0x34 0x31 0x20 0x4C 0x30) 8
  else if idx == 9 then
    -- Row 4 Col 1: "BT 5.4 BCM4390"
    drawPacked tx (y + 28) 3 titleCol colPanel (pack8 0x42 0x54 0x20 0x35 0x2E 0x34 0x20 0x42) 8
    drawPacked (tx + 192) (y + 28) 3 titleCol colPanel (pack8 0x43 0x4D 0x34 0x33 0x39 0x30 0x20 0x20) 6
    drawPacked tx (y + 104) 2 colCyan colPanel (pack8 0x55 0x41 0x52 0x54 0x20 0x48 0x43 0x49) 8
    drawPacked (tx + 128) (y + 104) 2 colMuted colPanel (pack8 0x20 0x7C 0x20 0x4C 0x45 0x20 0x53 0x43) 8
    drawPacked (tx + 256) (y + 104) 2 colMuted colPanel (pack4 0x41 0x4E 0x20 0x20) 2
    drawPacked tx (y + 158) 2 colMuted colPanel (pack8 0x48 0x43 0x49 0x3A 0x30 0x78 0x20 0x20) 6
    drawHex8 (tx + 96) (y + 158) 2 (if st >= stReady then colEmerald else colMuted) colPanel (btWord &&& 0xFFFFFFFF)
  else if idx == 10 then
    -- Row 5 Col 0: "5G MODEM S5400"
    drawPacked tx (y + 28) 3 titleCol colPanel (pack8 0x35 0x47 0x20 0x4D 0x4F 0x44 0x45 0x4D) 8
    drawPacked (tx + 192) (y + 28) 3 titleCol colPanel (pack8 0x20 0x53 0x35 0x34 0x30 0x30 0x20 0x20) 6
    drawPacked tx (y + 104) 2 colCyan colPanel (pack8 0x50 0x43 0x49 0x45 0x30 0x20 0x48 0x53) 8
    drawPacked (tx + 128) (y + 104) 2 colMuted colPanel (pack8 0x49 0x31 0x20 0x7C 0x20 0x53 0x49 0x54) 8
    drawPacked tx (y + 158) 2 colMuted colPanel (pack8 0x56 0x49 0x44 0x3A 0x31 0x34 0x34 0x44) 8
    drawPacked (tx + 128) (y + 158) 2 colAmber colPanel (pack8 0x20 0x53 0x32 0x4D 0x50 0x55 0x20 0x56) 8
    drawCh (tx + 256) (y + 158) 0x39 2 colAmber colPanel
  else if idx == 11 then
    -- Row 5 Col 1: "CAM GNK+IMX858"
    drawPacked tx (y + 28) 3 titleCol colPanel (pack8 0x43 0x41 0x4D 0x20 0x47 0x4E 0x4B 0x2B) 8
    drawPacked (tx + 192) (y + 28) 3 titleCol colPanel (pack8 0x49 0x4D 0x58 0x38 0x35 0x38 0x20 0x20) 6
    drawPacked tx (y + 104) 2 colCyan colPanel (pack8 0x43 0x53 0x49 0x53 0x36 0x20 0x43 0x2D) 8
    drawPacked (tx + 128) (y + 104) 2 colMuted colPanel (pack8 0x50 0x48 0x59 0x20 0x33 0x2D 0x54 0x52) 8
    drawPacked (tx + 256) (y + 104) 2 colMuted colPanel (pack4 0x49 0x4F 0x20 0x20) 2
    drawPacked tx (y + 158) 2 colMuted colPanel (pack8 0x49 0x32 0x43 0x33 0x2F 0x35 0x20 0x49) 8
    drawPacked (tx + 128) (y + 158) 2 colEmerald colPanel (pack8 0x53 0x50 0x46 0x45 0x20 0x44 0x4D 0x41) 8
  else if idx == 12 then
    -- Row 6 Col 0: "NFC ST21+ST54L"
    drawPacked tx (y + 28) 3 titleCol colPanel (pack8 0x4E 0x46 0x43 0x20 0x53 0x54 0x32 0x31) 8
    drawPacked (tx + 192) (y + 28) 3 titleCol colPanel (pack8 0x2B 0x53 0x54 0x35 0x34 0x4C 0x20 0x20) 6
    drawPacked tx (y + 104) 2 colCyan colPanel (pack8 0x4E 0x43 0x49 0x20 0x56 0x3A 0x30 0x78) 8
    drawHex2 (tx + 128) (y + 104) 2 colWhite colPanel ((nfcWord >>> 48) &&& 0xFF)
    drawPacked (tx + 176) (y + 104) 2 colMuted colPanel (pack8 0x4D 0x46 0x47 0x3A 0x30 0x78 0x20 0x20) 6
    drawHex2 (tx + 272) (y + 104) 2 colWhite colPanel ((nfcWord >>> 40) &&& 0xFF)
    drawPacked tx (y + 158) 2 colMuted colPanel (pack8 0x46 0x57 0x3A 0x30 0x78 0x20 0x20 0x20) 5
    drawHex8 (tx + 80) (y + 158) 2 (if st >= stReady then colEmerald else colMuted) colPanel ((nfcWord >>> 8) &&& 0xFFFFFFFF)
  else
    -- Row 6 Col 1: "UWB / WLC / FP"
    drawPacked tx (y + 28) 3 titleCol colPanel (pack8 0x55 0x57 0x42 0x20 0x2F 0x20 0x57 0x4C) 8
    drawPacked (tx + 192) (y + 28) 3 titleCol colPanel (pack8 0x43 0x20 0x2F 0x20 0x46 0x50 0x20 0x20) 6
    drawPacked tx (y + 104) 2 colCyan colPanel (pack8 0x53 0x50 0x49 0x2F 0x49 0x32 0x43 0x20) 8
    drawPacked (tx + 128) (y + 104) 2 colMuted colPanel (pack8 0x43 0x4F 0x4D 0x50 0x41 0x4E 0x49 0x4F) 8
    drawCh (tx + 256) (y + 104) 0x4E 2 colMuted colPanel
    drawPacked tx (y + 158) 2 colMuted colPanel (pack8 0x49 0x44 0x3A 0x30 0x78 0x20 0x20 0x20) 5
    drawHex8 (tx + 80) (y + 158) 2 (if st >= stReady then colEmerald else colMuted) colPanel (compWord &&& 0xFFFFFFFF)

private partial def drawChipGridLoop
    (idx onlineMask audioMask btWord nfcWord compWord : UInt64) : BaseIO Unit := do
  if idx >= 14 then return ()
  drawChipCell idx onlineMask audioMask btWord nfcWord compWord
  drawChipGridLoop (idx + 1) onlineMask audioMask btWord nfcWord compWord

/-- Draws live power telemetry footer (`y = 2156..2268`): `VCELL`, signed `CURR mA`, `TEMP C`,
    `SOC %` (from `onlineMask[23:16]` when `onlineMask[24] == 1`), and `DRIVERS: 44 LEAN4`. -/
private def drawPowerFooter (onlineMask battMv battMaSigned tempDeciC : UInt64) : BaseIO Unit := do
  drawBorderBox 36 2156 1272 112 2 colPanel colBorder

  -- Row 1 (scale 3 = 24 px/char, y = 2174): VCELL + CURR + TEMP + SOC
  -- "V:" (48 px) + 4180 (96 px) + "mV" (48 px) -> x = 60..252
  drawPacked 60 2174 3 colMuted colPanel (pack4 0x56 0x3A 0x20 0x20) 2
  drawDec4 108 2174 3 colWhite colPanel battMv
  drawPacked 204 2174 3 colMuted colPanel (pack4 0x6D 0x56 0x20 0x20) 2

  -- Signed current: "I:+0450mA" or "I:-0312mA" -> x = 292..508
  drawPacked 292 2174 3 colMuted colPanel (pack4 0x49 0x3A 0x20 0x20) 2
  let isNeg := (battMaSigned &&& 0x80000000) != 0
  let magMa := if isNeg then ((0 : UInt64) - battMaSigned) &&& 0xFFFFFFFF else battMaSigned &&& 0x7FFFFFFF
  let maCol := if isNeg then colAmber else colEmerald
  drawCh 340 2174 (if isNeg then 0x2D else 0x2B) 3 maCol colPanel -- '-' or '+'
  drawDec4 364 2174 3 maCol colPanel magMa
  drawPacked 460 2174 3 colMuted colPanel (pack4 0x6D 0x41 0x20 0x20) 2

  -- Temperature in tenths of C (`tempDeciC = 294` -> "T:29.4C") -> x = 548..716
  drawPacked 548 2174 3 colMuted colPanel (pack4 0x54 0x3A 0x20 0x20) 2
  let tClamped := if tempDeciC <= 999 then tempDeciC else 999
  let t10 := countUnit tClamped 100 0
  let rem1 := subUnit tClamped 100 t10
  let t1 := countUnit rem1 10 0
  let rem2 := subUnit rem1 10 t1
  drawCh 596 2174 (0x30 + t10) 3 colCyan colPanel
  drawCh 620 2174 (0x30 + t1) 3 colCyan colPanel
  drawCh 644 2174 0x2E 3 colCyan colPanel -- '.'
  drawCh 668 2174 (0x30 + rem2) 3 colCyan colPanel
  drawCh 692 2174 0x43 3 colMuted colPanel -- 'C'

  -- SOC % (from `onlineMask[23:16]` when bit 24 set, else "--%") -> x = 756..948
  drawPacked 756 2174 3 colMuted colPanel (pack4 0x53 0x4F 0x43 0x3A) 4
  let socValid := ((onlineMask >>> 24) &&& 1) != 0
  let socPct := (onlineMask >>> 16) &&& 0xFF
  if socValid && socPct <= 100 then
    let socCol := if socPct >= 30 then colEmerald else if socPct >= 15 then colAmber else colRed
    drawDec3Spaced 852 2174 3 socCol colPanel socPct
    drawCh 924 2174 0x25 3 socCol colPanel -- '%'
  else
    drawPacked 852 2174 3 colMuted colPanel (pack4 0x20 0x2D 0x2D 0x25) 4

  -- Right tag on Row 1: "44 LEAN4" (x = 1040..1232)
  drawPacked 1040 2174 3 colEmerald colPanel
    (pack8 0x34 0x34 0x20 0x4C 0x45 0x41 0x4E 0x34) 8

  -- Row 2 (scale 2 = 16 px/char, y = 2228): "DRIVERS: 44 LEAN4  |  ZERO LINUX  |  KOMODO TENSOR G4 EL2"
  drawPacked 60 2228 2 colMuted colPanel (pack8 0x44 0x52 0x49 0x56 0x45 0x52 0x53 0x3A) 8
  drawPacked 188 2228 2 colCyan colPanel  (pack8 0x20 0x34 0x34 0x20 0x4C 0x45 0x41 0x4E) 8
  drawPacked 316 2228 2 colMuted colPanel (pack8 0x34 0x20 0x20 0x7C 0x20 0x20 0x5A 0x45) 8
  drawPacked 444 2228 2 colMuted colPanel (pack8 0x52 0x4F 0x20 0x4C 0x49 0x4E 0x55 0x58) 8
  drawPacked 572 2228 2 colMuted colPanel (pack8 0x20 0x20 0x7C 0x20 0x20 0x4B 0x4F 0x4D) 8
  drawPacked 700 2228 2 colMuted colPanel (pack8 0x4F 0x44 0x4F 0x20 0x54 0x45 0x4E 0x53) 8
  drawPacked 828 2228 2 colMuted colPanel (pack8 0x4F 0x52 0x20 0x47 0x34 0x20 0x45 0x4C) 8
  drawCh 956 2228 0x32 2 colMuted colPanel

/-- Full pure-Lean renderer for the Pixel 9 Pro XL Motherboard Chip Matrix Dashboard.
    Strictly contained within Track 1's Phone Shell body (`x ∈ [0, 1344)`, `y ∈ [276, 2732)`). -/
@[export silo_hwdash_draw]
def hwDashDraw
    (onlineMask audioMask : UInt32)
    (btWord nfcWord compWord : UInt64)
    (battMv battMaSigned tempDeciC pressedBtn : UInt32) : BaseIO Unit := do
  -- Clear ONLY the Phone Shell app canvas (`y = 276..2732`)
  fillRect 0 shellTopY displayWidth shellHeight colBg

  let om := onlineMask.toUInt64
  let am := audioMask.toUInt64
  let upCnt := countOnlineLoop 0 0 om am btWord nfcWord compWord

  -- Top header strip (`y = 292..374`)
  drawBorderBox 36 292 1272 82 2 colCyanDark colCyan
  fillRect 38 366 1268 6 colCyan
  -- "KOMODO CHIP MATRIX" (18 × 24 = 432 px at scale 3 -> x = 64, y = 318)
  drawPacked 64 318 3 colCyan colCyanDark (pack8 0x4B 0x4F 0x4D 0x4F 0x44 0x4F 0x20 0x43) 8
  drawPacked 256 318 3 colCyan colCyanDark (pack8 0x48 0x49 0x50 0x20 0x4D 0x41 0x54 0x52) 8
  drawPacked 448 318 3 colCyan colCyanDark (pack4 0x49 0x58 0x20 0x20) 2
  -- Right live count pill: "XX/14 READY" (x = 976..1284, y = 306..358)
  let cntCol := if upCnt >= 10 then colEmerald else if upCnt >= 6 then colCyan else colAmber
  let cntBg  := if upCnt >= 10 then colEmeraldDark else if upCnt >= 6 then colCyanDark else colAmberDark
  drawBorderBox 976 306 308 52 2 cntBg cntCol
  drawDec2 1002 320 3 cntCol cntBg upCnt
  drawPacked 1050 320 3 cntCol cntBg (pack8 0x2F 0x31 0x34 0x20 0x4C 0x49 0x56 0x45) 8 -- "/14 LIVE"

  -- 14-chip motherboard matrix (`y = 396..2128`)
  drawChipGridLoop 0 om am btWord nfcWord compWord

  -- Live power telemetry footer (`y = 2156..2268`)
  drawPowerFooter om battMv.toUInt64 battMaSigned.toUInt64 tempDeciC.toUInt64

  -- 3 tactile action buttons (`y = 2300..2680`)
  let pb := pressedBtn.toUInt64
  hwDashDrawBtn 0 (if pb == 0 then 1 else 0)
  hwDashDrawBtn 1 (if pb == 1 then 1 else 0)
  hwDashDrawBtn 2 (if pb == 2 then 1 else 0)

end SiloHwDash
