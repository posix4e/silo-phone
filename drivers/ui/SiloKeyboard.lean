/-! # SiloKeyboard — Pure Lean 4 Zero-Allocation Touch QWERTY & Symbol Keyboard

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`)
Display: 1344 × 2992 OLED, 32-bit `ARGB8888`.
Bounds:  `y = 1860..2716` (strictly inside `y >= 1860 && y + h <= 2730`, cleanly above the
         `SiloShell` bottom dock at `y = 2740..2956`!).

Layout (31 keys, `0..30`):
  - Row 0 (`0..9`):   Alpha `Q W E R T Y U I O P`       | Sym `1 2 3 4 5 6 7 8 9 0`
  - Row 1 (`10..18`): Alpha `A S D F G H J K L`         | Sym `@ # - / : ; ( ) &`
  - Row 2 (`19..27`): `[123/ABC]` | `Z X C V B N M` (Sym `* + ! ? $ _ '`) | `[DEL]`
  - Row 3 (`28..30`): `[SPACE]` | `.` (Sym `,`) | `[SEND]`

Key return codes (`silo_kbd_hit_test`):
  - Printable ASCII: `'A'..'Z'` (`0x41..0x5A`), `'0'..'9'` (`0x30..0x39`), `' '` (`0x20`),
    `'.'` (`0x2E`), `','` (`0x2C`), `'@'`, `'#'`, `'-'`, `'/'`, `':'`, `';'`, `'('`, `')'`,
    `'&'`, `'*'`, `'+'`, `'!'`, `'?'`, `'$'`, `'_'`, `'\''`
  - Control codes: `0x08` (`DEL`), `0x0D` (`SEND`), `0x0F` (`MODE_TOGGLE` `123/ABC`), `0xFF` (miss)

Freestanding ARM64 EL2 invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` / heap allocations (`UInt32` / `UInt64` / `Bool` only).
  - Dirty-rect single-key redraw (`silo_kbd_draw_key`) eliminates full-screen flash on tap.
  - Exhaustive kernel `decide` proofs over `Fin 31` for non-overlap, safe bounds, exact hit-testing,
    and unique code-to-key-slot inversion on both alpha and numeric/symbol pages.
-/

namespace SiloKeyboard

/-! ## 1. Narrow Framebuffer Boundary (shared with `pixel_main.c`) -/

@[extern "el2_fb_fill_rect"]
opaque fbFillRect (x y w h color : UInt32) : BaseIO Unit

@[extern "el2_fb_draw_char"]
opaque fbDrawChar (x y ch scale fg bg : UInt32) : BaseIO Unit

/-! ## 2. Geometry, Control Codes & OLED Palette Constants -/

def displayWidth  : UInt64 := 1344
def kbdTopY       : UInt64 := 1860
def kbdBottomY    : UInt64 := 2716 -- <= 2730 (strictly above bottom dock at y = 2740)
def kbdMaxY       : UInt64 := 2730
def kbdHeight     : UInt64 := 856  -- 2716 - 1860

-- Control key return codes
def codeDel        : UInt64 := 0x08
def codeSend       : UInt64 := 0x0D
def codeModeToggle : UInt64 := 0x0F
def codeSpace      : UInt64 := 0x20
def codeMiss       : UInt64 := 0xFF

-- Row vertical geometry: 4 rows × 188 px + 3 gaps × 22 px = 818 px inside [1878..2696]
def rowH    : UInt64 := 188
def row0Y   : UInt64 := 1878 -- 1878..2066
def row1Y   : UInt64 := 2088 -- 2088..2276
def row2Y   : UInt64 := 2298 -- 2298..2486
def row3Y   : UInt64 := 2508 -- 2508..2696

-- Row 0 (10 keys, w=118, gap=14 -> pitch=132, x0=19, right=1325)
def r0KeyW  : UInt64 := 118
-- Row 1 (9 keys, w=126, gap=16 -> pitch=142, x0=41, right=1303)
def r1KeyW  : UInt64 := 126
-- Row 2 (123=19..203 w=184, 7 keys w=118 pitch=132 x0=219..1129, DEL=1145..1325 w=180)
def r2ModeX : UInt64 := 19
def r2ModeW : UInt64 := 184
def r2DelX  : UInt64 := 1145
def r2DelW  : UInt64 := 180
-- Row 3 (SPACE=19..799 w=780, DOT=815..975 w=160, SEND=991..1325 w=334)
def r3SpcX  : UInt64 := 19
def r3SpcW  : UInt64 := 780
def r3DotX  : UInt64 := 815
def r3DotW  : UInt64 := 160
def r3SndX  : UInt64 := 991
def r3SndW  : UInt64 := 334

-- 32-bit ARGB8888 OLED palette (matches `SiloShell.lean` & `SiloPhoneUi.lean`)
def colKbdBg       : UInt64 := 0xFF0C1322
def colKeyBg       : UInt64 := 0xFF17253D
def colKeyBorder   : UInt64 := 0xFF2B4163
def colSpecBg      : UInt64 := 0xFF1D2C44
def colPressBg     : UInt64 := 0xFF00FF9C
def colPressFg     : UInt64 := 0xFF061019
def colEmerald     : UInt64 := 0xFF00FF9C
def colEmeraldDark : UInt64 := 0xFF0A3327
def colAmber       : UInt64 := 0xFFFFD166
def colAmberDark   : UInt64 := 0xFF33280E
def colCyan        : UInt64 := 0xFF5CE1E6
def colCyanDark    : UInt64 := 0xFF0D2E38
def colWhite       : UInt64 := 0xFFE6EDF3
def colMuted       : UInt64 := 0xFF9AB0CA -- 6.31:1 on colSpecBg (0xFF1D2C44)
def colBorder      : UInt64 := 0xFF23344E

/-! ## 3. Key Geometry (`0..30`) & Dual-Page Code Maps (Total, Zero-Multiplication) -/

/-- Left X coordinate of key `k ∈ 0..30` (pure table, zero multiplication). -/
def kbdKeyX (k : UInt64) : UInt64 :=
  if k == 0 then 19
  else if k == 1 then 151
  else if k == 2 then 283
  else if k == 3 then 415
  else if k == 4 then 547
  else if k == 5 then 679
  else if k == 6 then 811
  else if k == 7 then 943
  else if k == 8 then 1075
  else if k == 9 then 1207
  else if k == 10 then 41
  else if k == 11 then 183
  else if k == 12 then 325
  else if k == 13 then 467
  else if k == 14 then 609
  else if k == 15 then 751
  else if k == 16 then 893
  else if k == 17 then 1035
  else if k == 18 then 1177
  else if k == 19 then r2ModeX
  else if k == 20 then 219
  else if k == 21 then 351
  else if k == 22 then 483
  else if k == 23 then 615
  else if k == 24 then 747
  else if k == 25 then 879
  else if k == 26 then 1011
  else if k == 27 then r2DelX
  else if k == 28 then r3SpcX
  else if k == 29 then r3DotX
  else if k == 30 then r3SndX
  else 0

/-- Top Y coordinate of key `k ∈ 0..30`. -/
def kbdKeyY (k : UInt64) : UInt64 :=
  if k <= 9 then row0Y
  else if k <= 18 then row1Y
  else if k <= 27 then row2Y
  else if k <= 30 then row3Y
  else 0

/-- Width of key `k ∈ 0..30`. -/
def kbdKeyW (k : UInt64) : UInt64 :=
  if k <= 9 then r0KeyW
  else if k <= 18 then r1KeyW
  else if k == 19 then r2ModeW
  else if k <= 26 then r0KeyW
  else if k == 27 then r2DelW
  else if k == 28 then r3SpcW
  else if k == 29 then r3DotW
  else if k == 30 then r3SndW
  else 0

/-- Height of key `k ∈ 0..30`. -/
def kbdKeyH (k : UInt64) : UInt64 :=
  if k <= 30 then rowH else 0

def kbdCenterX (k : UInt64) : UInt64 :=
  kbdKeyX k + (kbdKeyW k >>> 1)

def kbdCenterY (k : UInt64) : UInt64 :=
  kbdKeyY k + (kbdKeyH k >>> 1)

/-- Returns ASCII / control code for key slot `k ∈ 0..30` on page `mode` (`0` = Upper Alpha, `2` = Lower Alpha, `1`/other = Sym/Num). -/
def kbdKeyCode (k mode : UInt64) : UInt64 :=
  if k == 19 then codeModeToggle
  else if k == 27 then codeDel
  else if k == 28 then codeSpace
  else if k == 30 then codeSend
  else if mode == 0 then
    -- Uppercase Alpha QWERTY page
    if k == 0 then 0x51       -- 'Q'
    else if k == 1 then 0x57  -- 'W'
    else if k == 2 then 0x45  -- 'E'
    else if k == 3 then 0x52  -- 'R'
    else if k == 4 then 0x54  -- 'T'
    else if k == 5 then 0x59  -- 'Y'
    else if k == 6 then 0x55  -- 'U'
    else if k == 7 then 0x49  -- 'I'
    else if k == 8 then 0x4F  -- 'O'
    else if k == 9 then 0x50  -- 'P'
    else if k == 10 then 0x41 -- 'A'
    else if k == 11 then 0x53 -- 'S'
    else if k == 12 then 0x44 -- 'D'
    else if k == 13 then 0x46 -- 'F'
    else if k == 14 then 0x47 -- 'G'
    else if k == 15 then 0x48 -- 'H'
    else if k == 16 then 0x4A -- 'J'
    else if k == 17 then 0x4B -- 'K'
    else if k == 18 then 0x4C -- 'L'
    else if k == 20 then 0x5A -- 'Z'
    else if k == 21 then 0x58 -- 'X'
    else if k == 22 then 0x43 -- 'C'
    else if k == 23 then 0x56 -- 'V'
    else if k == 24 then 0x42 -- 'B'
    else if k == 25 then 0x4E -- 'N'
    else if k == 26 then 0x4D -- 'M'
    else if k == 29 then 0x2E -- '.'
    else codeMiss
  else if mode == 2 then
    -- Lowercase Alpha QWERTY page (for case-sensitive Wi-Fi SSIDs & WPA2 passwords)
    if k == 0 then 0x71       -- 'q'
    else if k == 1 then 0x77  -- 'w'
    else if k == 2 then 0x65  -- 'e'
    else if k == 3 then 0x72  -- 'r'
    else if k == 4 then 0x74  -- 't'
    else if k == 5 then 0x79  -- 'y'
    else if k == 6 then 0x75  -- 'u'
    else if k == 7 then 0x69  -- 'i'
    else if k == 8 then 0x6F  -- 'o'
    else if k == 9 then 0x70  -- 'p'
    else if k == 10 then 0x61 -- 'a'
    else if k == 11 then 0x73 -- 's'
    else if k == 12 then 0x64 -- 'd'
    else if k == 13 then 0x66 -- 'f'
    else if k == 14 then 0x67 -- 'g'
    else if k == 15 then 0x68 -- 'h'
    else if k == 16 then 0x6A -- 'j'
    else if k == 17 then 0x6B -- 'k'
    else if k == 18 then 0x6C -- 'l'
    else if k == 20 then 0x7A -- 'z'
    else if k == 21 then 0x78 -- 'x'
    else if k == 22 then 0x63 -- 'c'
    else if k == 23 then 0x76 -- 'v'
    else if k == 24 then 0x62 -- 'b'
    else if k == 25 then 0x6E -- 'n'
    else if k == 26 then 0x6D -- 'm'
    else if k == 29 then 0x2E -- '.'
    else codeMiss
  else
    -- Numeric / Symbol page (`123`)
    if k == 0 then 0x31       -- '1'
    else if k == 1 then 0x32  -- '2'
    else if k == 2 then 0x33  -- '3'
    else if k == 3 then 0x34  -- '4'
    else if k == 4 then 0x35  -- '5'
    else if k == 5 then 0x36  -- '6'
    else if k == 6 then 0x37  -- '7'
    else if k == 7 then 0x38  -- '8'
    else if k == 8 then 0x39  -- '9'
    else if k == 9 then 0x30  -- '0'
    else if k == 10 then 0x40 -- '@'
    else if k == 11 then 0x23 -- '#'
    else if k == 12 then 0x2D -- '-'
    else if k == 13 then 0x2F -- '/'
    else if k == 14 then 0x3A -- ':'
    else if k == 15 then 0x3B -- ';'
    else if k == 16 then 0x28 -- '('
    else if k == 17 then 0x29 -- ')'
    else if k == 18 then 0x26 -- '&'
    else if k == 20 then 0x2A -- '*'
    else if k == 21 then 0x2B -- '+'
    else if k == 22 then 0x21 -- '!'
    else if k == 23 then 0x3F -- '?'
    else if k == 24 then 0x24 -- '$'
    else if k == 25 then 0x5F -- '_'
    else if k == 26 then 0x27 -- '\''
    else if k == 29 then 0x2C -- ','
    else codeMiss

/-- Maps an ASCII / control key code back to its unique key slot `0..30` on `mode`, or `0xFF`. -/
def kbdCodeToIndex64 (code mode : UInt64) : UInt64 :=
  if code == codeModeToggle then 19
  else if code == codeDel then 27
  else if code == codeSpace then 28
  else if code == codeSend then 30
  else if mode == 0 then
    if code == 0x51 then 0
    else if code == 0x57 then 1
    else if code == 0x45 then 2
    else if code == 0x52 then 3
    else if code == 0x54 then 4
    else if code == 0x59 then 5
    else if code == 0x55 then 6
    else if code == 0x49 then 7
    else if code == 0x4F then 8
    else if code == 0x50 then 9
    else if code == 0x41 then 10
    else if code == 0x53 then 11
    else if code == 0x44 then 12
    else if code == 0x46 then 13
    else if code == 0x47 then 14
    else if code == 0x48 then 15
    else if code == 0x4A then 16
    else if code == 0x4B then 17
    else if code == 0x4C then 18
    else if code == 0x5A then 20
    else if code == 0x58 then 21
    else if code == 0x43 then 22
    else if code == 0x56 then 23
    else if code == 0x42 then 24
    else if code == 0x4E then 25
    else if code == 0x4D then 26
    else if code == 0x2E then 29
    else codeMiss
  else if mode == 2 then
    if code == 0x71 then 0
    else if code == 0x77 then 1
    else if code == 0x65 then 2
    else if code == 0x72 then 3
    else if code == 0x74 then 4
    else if code == 0x79 then 5
    else if code == 0x75 then 6
    else if code == 0x69 then 7
    else if code == 0x6F then 8
    else if code == 0x70 then 9
    else if code == 0x61 then 10
    else if code == 0x73 then 11
    else if code == 0x64 then 12
    else if code == 0x66 then 13
    else if code == 0x67 then 14
    else if code == 0x68 then 15
    else if code == 0x6A then 16
    else if code == 0x6B then 17
    else if code == 0x6C then 18
    else if code == 0x7A then 20
    else if code == 0x78 then 21
    else if code == 0x63 then 22
    else if code == 0x76 then 23
    else if code == 0x62 then 24
    else if code == 0x6E then 25
    else if code == 0x6D then 26
    else if code == 0x2E then 29
    else codeMiss
  else
    if code == 0x31 then 0
    else if code == 0x32 then 1
    else if code == 0x33 then 2
    else if code == 0x34 then 3
    else if code == 0x35 then 4
    else if code == 0x36 then 5
    else if code == 0x37 then 6
    else if code == 0x38 then 7
    else if code == 0x39 then 8
    else if code == 0x30 then 9
    else if code == 0x40 then 10
    else if code == 0x23 then 11
    else if code == 0x2D then 12
    else if code == 0x2F then 13
    else if code == 0x3A then 14
    else if code == 0x3B then 15
    else if code == 0x28 then 16
    else if code == 0x29 then 17
    else if code == 0x26 then 18
    else if code == 0x2A then 20
    else if code == 0x2B then 21
    else if code == 0x21 then 22
    else if code == 0x3F then 23
    else if code == 0x24 then 24
    else if code == 0x5F then 25
    else if code == 0x27 then 26
    else if code == 0x2C then 29
    else codeMiss

def inRect (x y rx ry rw rh : UInt64) : Bool :=
  x >= rx && x < rx + rw && y >= ry && y < ry + rh

def inKbdKey (x y k : UInt64) : Bool :=
  inRect x y (kbdKeyX k) (kbdKeyY k) (kbdKeyW k) (kbdKeyH k)

def rectsOverlap (x1 y1 w1 h1 x2 y2 w2 h2 : UInt64) : Bool :=
  x1 < x2 + w2 && x2 < x1 + w1 && y1 < y2 + h2 && y2 < y1 + h1

def kbdKeysOverlap (i j : UInt64) : Bool :=
  rectsOverlap (kbdKeyX i) (kbdKeyY i) (kbdKeyW i) (kbdKeyH i)
               (kbdKeyX j) (kbdKeyY j) (kbdKeyW j) (kbdKeyH j)

def kbdKeyInSafeBounds (k : UInt64) : Bool :=
  kbdKeyW k > 0 && kbdKeyH k > 0 &&
  kbdKeyX k + kbdKeyW k <= displayWidth &&
  kbdKeyY k >= kbdTopY &&
  kbdKeyY k + kbdKeyH k <= kbdMaxY

/-- Deterministic hit-testing returning the geometric key slot `0..30`, or `0xFF` on miss. -/
def kbdHitIndex64 (x y : UInt64) : UInt64 :=
  if y < row0Y || y >= row3Y + rowH || x < 19 || x >= 1325 then
    codeMiss
  else if y < row0Y + rowH then
    if inKbdKey x y 0 then 0
    else if inKbdKey x y 1 then 1
    else if inKbdKey x y 2 then 2
    else if inKbdKey x y 3 then 3
    else if inKbdKey x y 4 then 4
    else if inKbdKey x y 5 then 5
    else if inKbdKey x y 6 then 6
    else if inKbdKey x y 7 then 7
    else if inKbdKey x y 8 then 8
    else if inKbdKey x y 9 then 9
    else codeMiss
  else if y >= row1Y && y < row1Y + rowH then
    if inKbdKey x y 10 then 10
    else if inKbdKey x y 11 then 11
    else if inKbdKey x y 12 then 12
    else if inKbdKey x y 13 then 13
    else if inKbdKey x y 14 then 14
    else if inKbdKey x y 15 then 15
    else if inKbdKey x y 16 then 16
    else if inKbdKey x y 17 then 17
    else if inKbdKey x y 18 then 18
    else codeMiss
  else if y >= row2Y && y < row2Y + rowH then
    if inKbdKey x y 19 then 19
    else if inKbdKey x y 20 then 20
    else if inKbdKey x y 21 then 21
    else if inKbdKey x y 22 then 22
    else if inKbdKey x y 23 then 23
    else if inKbdKey x y 24 then 24
    else if inKbdKey x y 25 then 25
    else if inKbdKey x y 26 then 26
    else if inKbdKey x y 27 then 27
    else codeMiss
  else if y >= row3Y && y < row3Y + rowH then
    if inKbdKey x y 28 then 28
    else if inKbdKey x y 29 then 29
    else if inKbdKey x y 30 then 30
    else codeMiss
  else
    codeMiss

/-- Deterministic touch hit-testing for the QWERTY / Symbol keyboard (`y = 1860..2716`).
    - `mode == 0`: Alpha QWERTY (`'A'..'Z'`, `' '`, `'.'`, `0x08`=DEL, `0x0D`=SEND, `0x0F`=123)
    - `mode != 0`: Numeric/Symbol (`'0'..'9'`, `@ # - / : ; ( ) & * + ! ? $ _ '`, `' '`, `','`, `0x08`, `0x0D`, `0x0F`=ABC)
    - Miss: `0xFF`. -/
@[export silo_kbd_hit_test]
def kbdHitTest (x y mode : UInt32) : UInt32 :=
  let idx := kbdHitIndex64 x.toUInt64 y.toUInt64
  if idx == codeMiss then codeMiss.toUInt32
  else (kbdKeyCode idx mode.toUInt64).toUInt32

/-- Returns packed `(x <<< 48) ||| (y <<< 32) ||| (w <<< 16) ||| h` for key `code` on `mode`,
    or `0` if invalid — lets C flush ONLY the dirty key's cache lines! -/
@[export silo_kbd_key_bounds]
def kbdKeyBounds (code mode : UInt32) : UInt64 :=
  let idx := kbdCodeToIndex64 code.toUInt64 mode.toUInt64
  if idx == codeMiss then 0
  else
    ((kbdKeyX idx &&& 0xFFFF) <<< 48) |||
    ((kbdKeyY idx &&& 0xFFFF) <<< 32) |||
    ((kbdKeyW idx &&& 0xFFFF) <<< 16) |||
    (kbdKeyH idx &&& 0xFFFF)

/-! ### Exhaustive Kernel-Checked `decide` Proofs Over All 31 Keys (`Fin 31`) -/

/-- No two distinct keys among `0..30` (930 ordered pairs) ever overlap. -/
theorem kbd_keys_never_overlap :
    ∀ i j : Fin 31, i ≠ j →
      kbdKeysOverlap (UInt64.ofNat i.val) (UInt64.ofNat j.val) = false := by
  decide

/-- Every key lies strictly within `x ∈ [0, 1344]` and `y >= 1860 ∧ y + h <= 2730`. -/
theorem kbd_all_keys_in_safe_bounds :
    ∀ k : Fin 31, kbdKeyInSafeBounds (UInt64.ofNat k.val) = true := by
  decide

/-- Every key center hits its exact ASCII/control code on the Alpha QWERTY page. -/
theorem kbd_all_centers_hit_exact_alpha :
    ∀ k : Fin 31,
      let ku := UInt64.ofNat k.val
      kbdHitTest (kbdCenterX ku).toUInt32 (kbdCenterY ku).toUInt32 0 =
        (kbdKeyCode ku 0).toUInt32 := by
  decide

/-- Every key center hits its exact ASCII/control code on the Numeric/Symbol page. -/
theorem kbd_all_centers_hit_exact_sym :
    ∀ k : Fin 31,
      let ku := UInt64.ofNat k.val
      kbdHitTest (kbdCenterX ku).toUInt32 (kbdCenterY ku).toUInt32 1 =
        (kbdKeyCode ku 1).toUInt32 := by
  decide

/-- Every Alpha key code uniquely inverts back to its exact slot (`0..30`) for dirty-rect redraw. -/
theorem kbd_code_to_index_roundtrip_alpha :
    ∀ k : Fin 31,
      let ku := UInt64.ofNat k.val
      kbdCodeToIndex64 (kbdKeyCode ku 0) 0 = ku := by
  decide

/-- Every Numeric/Symbol key code uniquely inverts back to its exact slot (`0..30`). -/
theorem kbd_code_to_index_roundtrip_sym :
    ∀ k : Fin 31,
      let ku := UInt64.ofNat k.val
      kbdCodeToIndex64 (kbdKeyCode ku 1) 1 = ku := by
  decide

/-- Every key center hits its exact ASCII/control code on the Lowercase Alpha QWERTY page. -/
theorem kbd_all_centers_hit_exact_lower :
    ∀ k : Fin 31,
      let ku := UInt64.ofNat k.val
      kbdHitTest (kbdCenterX ku).toUInt32 (kbdCenterY ku).toUInt32 2 =
        (kbdKeyCode ku 2).toUInt32 := by
  decide

/-- Every Lowercase Alpha key code uniquely inverts back to its exact slot (`0..30`). -/
theorem kbd_code_to_index_roundtrip_lower :
    ∀ k : Fin 31,
      let ku := UInt64.ofNat k.val
      kbdCodeToIndex64 (kbdKeyCode ku 2) 2 = ku := by
  decide

/-- Points outside the keyboard band (punch-hole, app body, bottom dock) and key gaps return `0xFF`. -/
theorem kbd_outside_and_gaps_miss :
    kbdHitTest 672 0 0 = 0xFF ∧
    kbdHitTest 672 1859 0 = 0xFF ∧
    kbdHitTest 672 2740 0 = 0xFF ∧
    kbdHitTest 144 1950 0 = 0xFF ∧
    kbdHitTest 672 2076 0 = 0xFF ∧
    kbdHitTest 807 2600 0 = 0xFF := by
  decide

/-! ## 4. Zero-Allocation Dirty-Rect Single-Key & Full Keyboard Renderers -/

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

/-- Renders a single key slot `idx ∈ 0..30` in normal (`isDown = false`) or pressed (`isDown = true`) state. -/
private def drawKeyByIndex (idx mode : UInt64) (isDown : Bool) : BaseIO Unit := do
  if idx > 30 then return ()
  let x := kbdKeyX idx
  let y := kbdKeyY idx
  let w := kbdKeyW idx
  let h := kbdKeyH idx
  let code := kbdKeyCode idx mode

  if idx == 19 then
    -- Mode toggle: "abc" on upper page (0), "123" on lower page (2), "ABC" on symbol page (1)
    let bg := if isDown then colCyan else colCyanDark
    let bd := if isDown then colWhite else colCyan
    let fg := if isDown then colPressFg else colCyan
    drawBorderBox x y w h 3 bg bd
    -- 3 chars × 32 px (scale 4) = 96 px -> centered in w=184 at x + 44, y + 78
    if mode == 0 then
      drawPacked (x + 44) (y + 78) 4 fg bg (pack4 0x61 0x62 0x63 0x20) 3 -- "abc"
    else if mode == 2 then
      drawPacked (x + 44) (y + 78) 4 fg bg (pack4 0x31 0x32 0x33 0x20) 3 -- "123"
    else
      drawPacked (x + 44) (y + 78) 4 fg bg (pack4 0x41 0x42 0x43 0x20) 3 -- "ABC"
  else if idx == 27 then
    -- DEL key
    let bg := if isDown then colAmber else colAmberDark
    let bd := if isDown then colWhite else colAmber
    let fg := if isDown then colPressFg else colAmber
    drawBorderBox x y w h 3 bg bd
    -- "DEL" (3 × 32 = 96 px -> centered in w=180 at x + 42, y + 78)
    drawPacked (x + 42) (y + 78) 4 fg bg (pack4 0x44 0x45 0x4C 0x20) 3
  else if idx == 28 then
    -- SPACE bar
    let bg := if isDown then colPressBg else colSpecBg
    let bd := if isDown then colWhite else colKeyBorder
    let fg := if isDown then colPressFg else colMuted
    drawBorderBox x y w h 3 bg bd
    -- "SPACE" (5 × 32 = 160 px -> centered in w=780 at x + 310, y + 78)
    drawPacked (x + 310) (y + 78) 4 fg bg
      (pack8 0x53 0x50 0x41 0x43 0x45 0x20 0x20 0x20) 5
  else if idx == 30 then
    -- SEND button (vivid emerald)
    let bg := if isDown then colEmerald else colEmeraldDark
    let bd := if isDown then colWhite else colEmerald
    let fg := if isDown then colPressFg else colEmerald
    drawBorderBox x y w h 4 bg bd
    -- "SEND" (4 × 40 = 160 px at scale 5 -> centered in w=334 at x + 87, y + 74)
    drawPacked (x + 87) (y + 74) 5 fg bg (pack4 0x53 0x45 0x4E 0x44) 4
  else
    -- Standard single-character key (scale 6 -> 48×48 px glyph, centered in keycap)
    let bg := if isDown then colPressBg else colKeyBg
    let bd := if isDown then colWhite else colKeyBorder
    let fg := if isDown then colPressFg else colWhite
    drawBorderBox x y w h 3 bg bd
    let cx := x + ((w - 48) >>> 1)
    let cy := y + ((h - 48) >>> 1)
    drawCh cx cy code 6 fg bg

/-- Dirty-rect single-key highlight / unhighlight: redraws ONLY the single key matching `keyCode`
    (the exact value returned by `silo_kbd_hit_test`), eliminating full-screen flash on tap! -/
@[export silo_kbd_draw_key]
def kbdDrawKey (keyCode mode pressed : UInt32) : BaseIO Unit := do
  let idx := kbdCodeToIndex64 keyCode.toUInt64 mode.toUInt64
  if idx == codeMiss then return ()
  drawKeyByIndex idx mode.toUInt64 (pressed.toUInt64 != 0)

private partial def drawAllKeysLoop (idx mode pressedIdx : UInt64) : BaseIO Unit := do
  if idx >= 31 then return ()
  drawKeyByIndex idx mode (idx == pressedIdx)
  drawAllKeysLoop (idx + 1) mode pressedIdx

/-- Draws the entire QWERTY / Symbol keyboard (`y = 1860..2716`, cleanly above bottom dock).
    Pass `pressedCode = 0xFF` when no key is currently held. -/
@[export silo_kbd_draw]
def kbdDraw (mode pressedCode : UInt32) : BaseIO Unit := do
  fillRect 0 kbdTopY displayWidth 2 colBorder
  fillRect 0 (kbdTopY + 2) displayWidth (kbdHeight - 2) colKbdBg
  let pIdx := kbdCodeToIndex64 pressedCode.toUInt64 mode.toUInt64
  drawAllKeysLoop 0 mode.toUInt64 pIdx

end SiloKeyboard
