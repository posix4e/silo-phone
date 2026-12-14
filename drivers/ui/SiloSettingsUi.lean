/-! # SiloSettingsUi — Pure Lean 4 Sub-Page Settings & Security UI

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`)
Display: 1344 × 2992 OLED, 32-bit `ARGB8888`.
Bounds:  Strictly inside the Phone Shell body (`x ∈ [0, 1344)`, `y ∈ [276, 2732)`),
         leaving the persistent top status bar (`170..268`) and 5-app bottom dock (`2740..2956`)
         completely untouched.

Pages:
  - Page `0` (Simple Settings Home):
      * Header (`y = 294..364`): `SETTINGS` + `EL2 CONTROL`
      * Live Shield Status Banner (`y = 382..546`):
          - `SHIELD: LOCKDOWN OK` (emerald, `LOCKDOWN=1 && TRIPPED=0`)
          - `SHIELD: STANDARD`    (cyan,    `LOCKDOWN=0 && TRIPPED=0`)
          - `SHIELD: TRIPPED!`    (red,     `TRIPPED=1`, highest priority)
      * 4 large one-tap toggle cards (`x = 36..1308`, `h = 264`, gap `22`):
          - `0`: `AIRPLANE MODE`     (electrical radio/BT/camera power-off; independent from Lockdown)
          - `1`: `WI-FI`             (immediate RF off + S2MPU DENY-ALL; dimmed/disabled when Airplane ON)
          - `2`: `CELLULAR`          (immediate RF off + S2MPU DENY-ALL; dimmed/disabled when Airplane ON)
          - `3`: `LOCKDOWN (SHIELD)` (S2MPU + random canaries + .text + auto-isolate; independent from Airplane)
      * 4 clean sub-page rows (`x = 36..1308`, `h = 198`, gap `20`):
          - `4`: `Wi-Fi Networks >`       (Page 1)
          - `5`: `Cellular & SIM >`       (Page 2)
          - `6`: `Vault, Beeper & SIP >`  (Page 3)
          - `7`: `Security & Developer >` (Page 4)

  - Page `4` (Security & Developer Sub-Page):
      * Header (`y = 294..394`):
          - `0`: `< BACK` button (`x = 36..300`) returning to Page 0
          - Read-only title panel (`x = 320..1308`): `SECURITY & DEVELOPER`
      * Live Shield Status Summary Strip (`y = 422..554`)
      * `1`: `LOCKDOWN (SHIELD)` toggle card (`y = 582..838`, mirrors Page 0)
      * Live 5-S2MPU v9 Domain Pills Card (`y = 866..1186`):
          - `MODEM`, `WIFI`, `CAM`, `USB`, `DISP` (2 bits each in `s2mpuStates`)
      * Integrity Telemetry Card (`y = 1214..1658`):
          - `CANARY CHECKS` (8-digit decimal), `.TEXT CHECKS` (8-digit decimal)
          - `TRIPS` (4-digit decimal), `LAST` (`0xXXXXXXXX` fault/trip code)
      * `2`: `DEV USB TRAP & DUMP` toggle card (`y = 1686..1966`)
      * `3`: `TRIPWIRE SELF-TEST` button (`y = 1994..2258`; active ONLY when Developer mode is ON)
      * Security Policy Notice Card (`y = 2286..2660`, read-only)

Freestanding ARM64 EL2 invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` / heap allocations (`UInt32` / `UInt64` / `Bool` only).
  - Zero new C externs: reuses existing `el2_fb_fill_rect` and `el2_fb_draw_char` from `pixel_main.c`
    (matching `SiloShell.lean`, `SiloRadioUi.lean`, `SiloHwDash.lean`, and `SiloVault.lean`).
  - Exhaustive kernel-checked `decide` proofs for shell-bounds containment, pairwise non-overlap,
    center + corner hit accuracy, out-of-bounds/gap/read-only misses, 5-S2MPU pill geometry,
    enable-gating rules, and disjoint state-flag bits.
-/

namespace SiloSettingsUi

/-! ## 1. Narrow Framebuffer Boundary (existing externs in `pixel_main.c`) -/

@[extern "el2_fb_fill_rect"]
opaque fbFillRect (x y w h color : UInt32) : BaseIO Unit

@[extern "el2_fb_draw_char"]
opaque fbDrawChar (x y ch scale fg bg : UInt32) : BaseIO Unit

/-! ## 2. Shell Bounds, Page/Control IDs, State Flag Bits & OLED Palette -/

def displayWidth  : UInt64 := 1344
def shellTopY     : UInt64 := 276
def shellBottomY  : UInt64 := 2732
def shellHeight   : UInt64 := 2456 -- 2732 - 276

-- Page IDs
def pageHome      : UInt64 := 0
def pageWifi      : UInt64 := 1
def pageCellular  : UInt64 := 2
def pageVaultApps : UInt64 := 3
def pageSecDev    : UInt64 := 4

-- Page 0 control IDs (`0..7`, `0xFF` = miss)
def p0Airplane    : UInt64 := 0
def p0Wifi        : UInt64 := 1
def p0Cellular    : UInt64 := 2
def p0Lockdown    : UInt64 := 3
def p0RowWifi     : UInt64 := 4
def p0RowCellular : UInt64 := 5
def p0RowVault    : UInt64 := 6
def p0RowSecDev   : UInt64 := 7

-- Page 4 control IDs (`0..3`, `0xFF` = miss)
def p4Back        : UInt64 := 0
def p4Lockdown    : UInt64 := 1
def p4DevUsb      : UInt64 := 2
def p4TripTest    : UInt64 := 3

def btnNone       : UInt64 := 0xFF

-- Shared `stateFlags : UInt32` bit positions
def flagAirplaneOn    : UInt64 := 0x01
def flagWifiOn        : UInt64 := 0x02
def flagCellularOn    : UInt64 := 0x04
def flagLockdownOn    : UInt64 := 0x08
def flagShieldTripped : UInt64 := 0x10
def flagDevModeOn     : UInt64 := 0x20
def flagVaultUnlocked : UInt64 := 0x40

theorem settings_state_flags_disjoint :
    (flagAirplaneOn &&& flagWifiOn) = 0 ∧
    (flagAirplaneOn &&& flagCellularOn) = 0 ∧
    (flagAirplaneOn &&& flagLockdownOn) = 0 ∧
    (flagAirplaneOn &&& flagShieldTripped) = 0 ∧
    (flagAirplaneOn &&& flagDevModeOn) = 0 ∧
    (flagAirplaneOn &&& flagVaultUnlocked) = 0 ∧
    (flagWifiOn &&& flagCellularOn) = 0 ∧
    (flagWifiOn &&& flagLockdownOn) = 0 ∧
    (flagWifiOn &&& flagShieldTripped) = 0 ∧
    (flagWifiOn &&& flagDevModeOn) = 0 ∧
    (flagWifiOn &&& flagVaultUnlocked) = 0 ∧
    (flagCellularOn &&& flagLockdownOn) = 0 ∧
    (flagCellularOn &&& flagShieldTripped) = 0 ∧
    (flagCellularOn &&& flagDevModeOn) = 0 ∧
    (flagCellularOn &&& flagVaultUnlocked) = 0 ∧
    (flagLockdownOn &&& flagShieldTripped) = 0 ∧
    (flagLockdownOn &&& flagDevModeOn) = 0 ∧
    (flagLockdownOn &&& flagVaultUnlocked) = 0 ∧
    (flagShieldTripped &&& flagDevModeOn) = 0 ∧
    (flagShieldTripped &&& flagVaultUnlocked) = 0 ∧
    (flagDevModeOn &&& flagVaultUnlocked) = 0 := by
  decide

-- S2MPU 2-bit domain state values inside `s2mpuStates : UInt32`
def s2mpuOff      : UInt64 := 0 -- powered off / unprobed (slate)
def s2mpuDeny     : UInt64 := 1 -- DENY-ALL (red)
def s2mpuCage     : UInt64 := 2 -- CAGED / allow-list (cyan)
def s2mpuOpen     : UInt64 := 3 -- OPEN warning (amber)

-- Shared horizontal content frame (`36..1308`, width `1272`)
def contentX      : UInt64 := 36
def contentW      : UInt64 := 1272

-- Switch geometry inside toggle cards (right-aligned)
def switchRelX    : UInt64 := 1016 -- absolute x = 1052..1252
def switchW       : UInt64 := 200
def switchH       : UInt64 := 96

-- Page 0 geometry
def p0ToggleH     : UInt64 := 264
def p0RowH        : UInt64 := 198
def p0Btn0Y       : UInt64 := 612  -- 612..876
def p0Btn1Y       : UInt64 := 898  -- 898..1162
def p0Btn2Y       : UInt64 := 1184 -- 1184..1448
def p0Btn3Y       : UInt64 := 1470 -- 1470..1734
def p0Btn4Y       : UInt64 := 1808 -- 1808..2006
def p0Btn5Y       : UInt64 := 2026 -- 2026..2224
def p0Btn6Y       : UInt64 := 2244 -- 2244..2442
def p0Btn7Y       : UInt64 := 2462 -- 2462..2660

-- Page 4 geometry
def p4BackX       : UInt64 := 36
def p4BackY       : UInt64 := 294
def p4BackW       : UInt64 := 264
def p4BackH       : UInt64 := 100  -- 294..394
def p4LockY       : UInt64 := 582
def p4LockH       : UInt64 := 256  -- 582..838
def p4DevY        : UInt64 := 1686
def p4DevH        : UInt64 := 280  -- 1686..1966
def p4TripY       : UInt64 := 1994
def p4TripH       : UInt64 := 264  -- 1994..2258

-- Page 4 S2MPU pill card & 5 pills (`x = 76..1268`, `y = 958..1142`)
def s2mpuCardY    : UInt64 := 866
def s2mpuCardH    : UInt64 := 320  -- 866..1186
def s2mpuPillY    : UInt64 := 958
def s2mpuPillW    : UInt64 := 224
def s2mpuPillH    : UInt64 := 184  -- 958..1142
def s2mpuPillGap  : UInt64 := 18   -- 5*224 + 4*18 = 1192 -> 76..1268
def s2mpuPill0X   : UInt64 := 76

-- 32-bit ARGB8888 OLED palette (matches `SiloShell.lean` / `SiloRadioUi.lean` / `SiloHwDash.lean`)
def colBg          : UInt64 := 0xFF0A101D
def colPanel       : UInt64 := 0xFF10192B
def colPanelDim    : UInt64 := 0xFF0D1422
def colPanelInner  : UInt64 := 0xFF152238
def colBorder      : UInt64 := 0xFF23344E
def colSlate       : UInt64 := 0xFF475870
def colMuted       : UInt64 := 0xFF7D93B0
def colDimText     : UInt64 := 0xFF7B8EA8 -- 5.50:1 on colPanelDim (0xFF0D1422)
def colWhite       : UInt64 := 0xFFE6EDF3
def colPressFg     : UInt64 := 0xFF061019
def colEmerald     : UInt64 := 0xFF00FF9C
def colEmeraldDark : UInt64 := 0xFF0A3327
def colCyan        : UInt64 := 0xFF5CE1E6
def colCyanDark    : UInt64 := 0xFF0D2E38
def colAmber       : UInt64 := 0xFFFFD166
def colAmberDark   : UInt64 := 0xFF33280E
def colRed         : UInt64 := 0xFFFF5C5C
def colRedDark     : UInt64 := 0xFF381218

/-! ## 3. Pure Geometry, Hit-Testing, Bounds & Enable-Gating Helpers -/

def btnX (page b : UInt64) : UInt64 :=
  if page == pageHome then
    if b <= 7 then contentX else 0
  else if page == pageSecDev then
    if b == p4Back then p4BackX
    else if b <= 3 then contentX
    else 0
  else 0

def btnY (page b : UInt64) : UInt64 :=
  if page == pageHome then
    if b == 0 then p0Btn0Y
    else if b == 1 then p0Btn1Y
    else if b == 2 then p0Btn2Y
    else if b == 3 then p0Btn3Y
    else if b == 4 then p0Btn4Y
    else if b == 5 then p0Btn5Y
    else if b == 6 then p0Btn6Y
    else if b == 7 then p0Btn7Y
    else 0
  else if page == pageSecDev then
    if b == 0 then p4BackY
    else if b == 1 then p4LockY
    else if b == 2 then p4DevY
    else if b == 3 then p4TripY
    else 0
  else 0

def btnW (page b : UInt64) : UInt64 :=
  if page == pageHome then
    if b <= 7 then contentW else 0
  else if page == pageSecDev then
    if b == p4Back then p4BackW
    else if b <= 3 then contentW
    else 0
  else 0

def btnH (page b : UInt64) : UInt64 :=
  if page == pageHome then
    if b <= 3 then p0ToggleH
    else if b <= 7 then p0RowH
    else 0
  else if page == pageSecDev then
    if b == 0 then p4BackH
    else if b == 1 then p4LockH
    else if b == 2 then p4DevH
    else if b == 3 then p4TripH
    else 0
  else 0

def btnCenterX (page b : UInt64) : UInt64 :=
  btnX page b + (btnW page b >>> 1)

def btnCenterY (page b : UInt64) : UInt64 :=
  btnY page b + (btnH page b >>> 1)

def pillX (idx : UInt64) : UInt64 :=
  if idx == 0 then s2mpuPill0X
  else if idx == 1 then s2mpuPill0X + 242
  else if idx == 2 then s2mpuPill0X + 484
  else if idx == 3 then s2mpuPill0X + 726
  else if idx == 4 then s2mpuPill0X + 968
  else s2mpuPill0X

def inRect (x y rx ry rw rh : UInt64) : Bool :=
  x >= rx && x < rx + rw && y >= ry && y < ry + rh

def inBtn (page x y b : UInt64) : Bool :=
  inRect x y (btnX page b) (btnY page b) (btnW page b) (btnH page b)

def rectsOverlap (x1 y1 w1 h1 x2 y2 w2 h2 : UInt64) : Bool :=
  x1 < x2 + w2 && x2 < x1 + w1 && y1 < y2 + h2 && y2 < y1 + h1

def buttonsOverlap (page i j : UInt64) : Bool :=
  rectsOverlap (btnX page i) (btnY page i) (btnW page i) (btnH page i)
               (btnX page j) (btnY page j) (btnW page j) (btnH page j)

def rectInShellBounds (rx ry rw rh : UInt64) : Bool :=
  rw > 0 && rh > 0 &&
  rx + rw <= displayWidth &&
  ry >= shellTopY &&
  ry + rh < shellBottomY

def buttonInShellBounds (page b : UInt64) : Bool :=
  rectInShellBounds (btnX page b) (btnY page b) (btnW page b) (btnH page b)

def pillInCardBounds (idx : UInt64) : Bool :=
  let px := pillX idx
  px >= contentX + 16 &&
  px + s2mpuPillW <= contentX + contentW - 16 &&
  s2mpuPillY >= s2mpuCardY + 60 &&
  s2mpuPillY + s2mpuPillH <= s2mpuCardY + s2mpuCardH - 16 &&
  rectInShellBounds px s2mpuPillY s2mpuPillW s2mpuPillH

def pillsOverlap (i j : UInt64) : Bool :=
  rectsOverlap (pillX i) s2mpuPillY s2mpuPillW s2mpuPillH
               (pillX j) s2mpuPillY s2mpuPillW s2mpuPillH

/-- Deterministic pure-Lean hit-testing for Settings pages.
    - `page == 0` (Home): returns `0..7` or `0xFF`.
    - `page == 4` (Security & Developer): returns `0..3` or `0xFF`.
    - Any other page returns `0xFF`. -/
@[export silo_settings_hit_test]
def settingsHitTest (page x y : UInt32) : UInt32 :=
  let p64 := page.toUInt64
  let x64 := x.toUInt64
  let y64 := y.toUInt64
  if y64 < shellTopY || y64 >= shellBottomY || x64 >= displayWidth then
    btnNone.toUInt32
  else if p64 == pageHome then
    if inBtn pageHome x64 y64 0 then 0
    else if inBtn pageHome x64 y64 1 then 1
    else if inBtn pageHome x64 y64 2 then 2
    else if inBtn pageHome x64 y64 3 then 3
    else if inBtn pageHome x64 y64 4 then 4
    else if inBtn pageHome x64 y64 5 then 5
    else if inBtn pageHome x64 y64 6 then 6
    else if inBtn pageHome x64 y64 7 then 7
    else btnNone.toUInt32
  else if p64 == pageSecDev then
    if inBtn pageSecDev x64 y64 0 then 0
    else if inBtn pageSecDev x64 y64 1 then 1
    else if inBtn pageSecDev x64 y64 2 then 2
    else if inBtn pageSecDev x64 y64 3 then 3
    else btnNone.toUInt32
  else
    btnNone.toUInt32

/-- Returns packed `(x <<< 48) ||| (y <<< 32) ||| (w <<< 16) ||| h` for dirty-rect cache cleans,
    or `0` when `(page, btnId)` is not a valid control. -/
@[export silo_settings_btn_bounds]
def settingsBtnBounds (page btnId : UInt32) : UInt64 :=
  let p := page.toUInt64
  let b := btnId.toUInt64
  let valid :=
    (p == pageHome && b <= 7) ||
    (p == pageSecDev && b <= 3)
  if !valid then 0
  else
    ((btnX p b &&& 0xFFFF) <<< 48) |||
    ((btnY p b &&& 0xFFFF) <<< 32) |||
    ((btnW p b &&& 0xFFFF) <<< 16) |||
    (btnH p b &&& 0xFFFF)

/-- Returns `1` if `(page, btnId)` is active under `stateFlags`, `0` if disabled/invalid.
    - Page 0: `WI-FI` (`1`) and `CELLULAR` (`2`) are disabled when `flagAirplaneOn` is set.
    - Page 4: `TRIPWIRE SELF-TEST` (`3`) is disabled when `flagDevModeOn` is clear. -/
@[export silo_settings_is_btn_enabled]
def settingsIsBtnEnabled (page btnId stateFlags : UInt32) : UInt32 :=
  let p := page.toUInt64
  let b := btnId.toUInt64
  let f := stateFlags.toUInt64
  let airOn := (f &&& flagAirplaneOn) != 0
  let devOn := (f &&& flagDevModeOn) != 0
  if p == pageHome then
    if b > 7 then 0
    else if (b == p0Wifi || b == p0Cellular) && airOn then 0
    else 1
  else if p == pageSecDev then
    if b > 3 then 0
    else if b == p4TripTest && !devOn then 0
    else 1
  else
    0

/-- Helper extracting the 2-bit state (`0..3`) of S2MPU domain `idx ∈ 0..4`. -/
def s2mpuDomainState (s2mpuStates idx : UInt64) : UInt64 :=
  (s2mpuStates >>> (idx <<< 1)) &&& 0x3

/-! ### Kernel-Verified `decide` Proof Bundles -/

theorem settings_p0_all_buttons_in_shell_bounds :
    ∀ b : Fin 8, buttonInShellBounds pageHome (UInt64.ofNat b.val) = true := by
  decide

theorem settings_p0_buttons_never_overlap :
    ∀ i j : Fin 8, i ≠ j →
      buttonsOverlap pageHome (UInt64.ofNat i.val) (UInt64.ofNat j.val) = false := by
  decide

theorem settings_p0_all_centers_hit_exact :
    ∀ b : Fin 8,
      let bu := UInt64.ofNat b.val
      settingsHitTest 0 (btnCenterX pageHome bu).toUInt32 (btnCenterY pageHome bu).toUInt32 = bu.toUInt32 := by
  decide

theorem settings_p0_all_corners_hit_exact :
    ∀ b : Fin 8,
      let bu := UInt64.ofNat b.val
      settingsHitTest 0 (btnX pageHome bu).toUInt32 (btnY pageHome bu).toUInt32 = bu.toUInt32 ∧
      settingsHitTest 0 (btnX pageHome bu + btnW pageHome bu - 1).toUInt32
                        (btnY pageHome bu + btnH pageHome bu - 1).toUInt32 = bu.toUInt32 := by
  decide

theorem settings_p4_all_buttons_in_shell_bounds :
    ∀ b : Fin 4, buttonInShellBounds pageSecDev (UInt64.ofNat b.val) = true := by
  decide

theorem settings_p4_buttons_never_overlap :
    ∀ i j : Fin 4, i ≠ j →
      buttonsOverlap pageSecDev (UInt64.ofNat i.val) (UInt64.ofNat j.val) = false := by
  decide

theorem settings_p4_all_centers_hit_exact :
    ∀ b : Fin 4,
      let bu := UInt64.ofNat b.val
      settingsHitTest 4 (btnCenterX pageSecDev bu).toUInt32 (btnCenterY pageSecDev bu).toUInt32 = bu.toUInt32 := by
  decide

theorem settings_p4_all_corners_hit_exact :
    ∀ b : Fin 4,
      let bu := UInt64.ofNat b.val
      settingsHitTest 4 (btnX pageSecDev bu).toUInt32 (btnY pageSecDev bu).toUInt32 = bu.toUInt32 ∧
      settingsHitTest 4 (btnX pageSecDev bu + btnW pageSecDev bu - 1).toUInt32
                        (btnY pageSecDev bu + btnH pageSecDev bu - 1).toUInt32 = bu.toUInt32 := by
  decide

theorem settings_p4_s2mpu_pills_in_bounds :
    ∀ i : Fin 5, pillInCardBounds (UInt64.ofNat i.val) = true := by
  decide

theorem settings_p4_s2mpu_pills_never_overlap :
    ∀ i j : Fin 5, i ≠ j →
      pillsOverlap (UInt64.ofNat i.val) (UInt64.ofNat j.val) = false := by
  decide

theorem settings_chrome_banners_gaps_and_other_pages_miss :
    -- Outside shell bounds / dock / status bar
    settingsHitTest 0 672 0 = 0xFF ∧
    settingsHitTest 0 672 220 = 0xFF ∧
    settingsHitTest 0 672 275 = 0xFF ∧
    settingsHitTest 0 672 2732 = 0xFF ∧
    settingsHitTest 0 672 2850 = 0xFF ∧
    settingsHitTest 0 1344 700 = 0xFF ∧
    -- Page 0 header, shield banner, side margins, inter-card gaps
    settingsHitTest 0 672 330 = 0xFF ∧
    settingsHitTest 0 672 460 = 0xFF ∧
    settingsHitTest 0 672 580 = 0xFF ∧
    settingsHitTest 0 20 744 = 0xFF ∧
    settingsHitTest 0 1320 744 = 0xFF ∧
    settingsHitTest 0 672 886 = 0xFF ∧
    settingsHitTest 0 672 1172 = 0xFF ∧
    settingsHitTest 0 672 1458 = 0xFF ∧
    settingsHitTest 0 672 1770 = 0xFF ∧
    settingsHitTest 0 672 2016 = 0xFF ∧
    settingsHitTest 0 672 2234 = 0xFF ∧
    settingsHitTest 0 672 2452 = 0xFF ∧
    settingsHitTest 0 672 2700 = 0xFF ∧
    -- Page 4 header title, banner, S2MPU pills, integrity card, gaps, policy footer
    settingsHitTest 4 672 340 = 0xFF ∧
    settingsHitTest 4 672 480 = 0xFF ∧
    settingsHitTest 4 672 565 = 0xFF ∧
    settingsHitTest 4 188 1050 = 0xFF ∧
    settingsHitTest 4 672 1440 = 0xFF ∧
    settingsHitTest 4 672 1672 = 0xFF ∧
    settingsHitTest 4 672 1980 = 0xFF ∧
    settingsHitTest 4 672 2400 = 0xFF ∧
    -- Other pages (1, 2, 3) handled by sibling modules
    settingsHitTest 1 672 700 = 0xFF ∧
    settingsHitTest 2 672 700 = 0xFF ∧
    settingsHitTest 3 672 700 = 0xFF := by
  decide

theorem settings_enable_gating_independent :
    -- Airplane ON disables Wi-Fi & Cellular, keeps Lockdown ON/enabled
    settingsIsBtnEnabled 0 0 0x01 = 1 ∧
    settingsIsBtnEnabled 0 1 0x01 = 0 ∧
    settingsIsBtnEnabled 0 2 0x01 = 0 ∧
    settingsIsBtnEnabled 0 3 0x01 = 1 ∧
    -- Lockdown ON does NOT disable Airplane, Wi-Fi, or Cellular
    settingsIsBtnEnabled 0 0 0x08 = 1 ∧
    settingsIsBtnEnabled 0 1 0x08 = 1 ∧
    settingsIsBtnEnabled 0 2 0x08 = 1 ∧
    settingsIsBtnEnabled 0 3 0x08 = 1 ∧
    -- Tripwire Self-Test requires Developer mode ON (bit 5 = 0x20)
    settingsIsBtnEnabled 4 3 0x00 = 0 ∧
    settingsIsBtnEnabled 4 3 0x08 = 0 ∧
    settingsIsBtnEnabled 4 3 0x20 = 1 ∧
    settingsIsBtnEnabled 4 3 0x28 = 1 := by
  decide

theorem settings_bounds_pack_exact :
    settingsBtnBounds 0 0 = ((36 : UInt64) <<< 48) ||| ((612 : UInt64) <<< 32) ||| ((1272 : UInt64) <<< 16) ||| 264 ∧
    settingsBtnBounds 4 0 = ((36 : UInt64) <<< 48) ||| ((294 : UInt64) <<< 32) ||| ((264 : UInt64) <<< 16) ||| 100 ∧
    settingsBtnBounds 0 8 = 0 ∧
    settingsBtnBounds 4 4 = 0 ∧
    settingsBtnBounds 1 0 = 0 := by
  decide

theorem settings_s2mpu_decode_exact :
    let sample : UInt64 :=
      ((3 : UInt64) <<< 8) ||| ((1 : UInt64) <<< 6) |||
      ((0 : UInt64) <<< 4) ||| ((1 : UInt64) <<< 2) ||| (2 : UInt64)
    s2mpuDomainState sample 0 = 2 ∧
    s2mpuDomainState sample 1 = 1 ∧
    s2mpuDomainState sample 2 = 0 ∧
    s2mpuDomainState sample 3 = 1 ∧
    s2mpuDomainState sample 4 = 3 := by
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

private def hexDigitAscii (n : UInt64) : UInt64 :=
  let v := n &&& 0xF
  if v <= 9 then 0x30 + v else 0x37 + v

private def drawHex8 (x y scale fg bg val : UInt64) : BaseIO Unit := do
  let s1 := scale <<< 3
  let s2 := s1 <<< 1
  let s4 := s2 <<< 1
  drawCh x y (hexDigitAscii (val >>> 28)) scale fg bg
  drawCh (x + s1) y (hexDigitAscii (val >>> 24)) scale fg bg
  drawCh (x + s2) y (hexDigitAscii (val >>> 20)) scale fg bg
  drawCh (x + s2 + s1) y (hexDigitAscii (val >>> 16)) scale fg bg
  drawCh (x + s4) y (hexDigitAscii (val >>> 12)) scale fg bg
  drawCh (x + s4 + s1) y (hexDigitAscii (val >>> 8)) scale fg bg
  drawCh (x + s4 + s2) y (hexDigitAscii (val >>> 4)) scale fg bg
  drawCh (x + s4 + s2 + s1) y (hexDigitAscii val) scale fg bg

private partial def countUnit (val unit acc : UInt64) : UInt64 :=
  if val >= unit && acc < 9 then
    countUnit (val - unit) unit (acc + 1)
  else
    acc

private partial def subUnit (val unit count : UInt64) : UInt64 :=
  if count == 0 then val
  else subUnit (val - unit) unit (count - 1)

private def drawDec4 (x y scale fg bg val : UInt64) : BaseIO Unit := do
  let v := if val <= 9999 then val else 9999
  let d3 := countUnit v 1000 0
  let r3 := subUnit v 1000 d3
  let d2 := countUnit r3 100 0
  let r2 := subUnit r3 100 d2
  let d1 := countUnit r2 10 0
  let r1 := subUnit r2 10 d1
  let s1 := scale <<< 3
  let s2 := s1 <<< 1
  drawCh x y (0x30 + d3) scale fg bg
  drawCh (x + s1) y (0x30 + d2) scale fg bg
  drawCh (x + s2) y (0x30 + d1) scale fg bg
  drawCh (x + s2 + s1) y (0x30 + r1) scale fg bg

private def drawDec8 (x y scale fg bg val : UInt64) : BaseIO Unit := do
  let v := if val <= 99999999 then val else 99999999
  let d7 := countUnit v 10000000 0
  let r7 := subUnit v 10000000 d7
  let d6 := countUnit r7 1000000 0
  let r6 := subUnit r7 1000000 d6
  let d5 := countUnit r6 100000 0
  let r5 := subUnit r6 100000 d5
  let d4 := countUnit r5 10000 0
  let r4 := subUnit r5 10000 d4
  let d3 := countUnit r4 1000 0
  let r3 := subUnit r4 1000 d3
  let d2 := countUnit r3 100 0
  let r2 := subUnit r3 100 d2
  let d1 := countUnit r2 10 0
  let r1 := subUnit r2 10 d1
  let s1 := scale <<< 3
  let s2 := s1 <<< 1
  let s4 := s2 <<< 1
  drawCh x y (0x30 + d7) scale fg bg
  drawCh (x + s1) y (0x30 + d6) scale fg bg
  drawCh (x + s2) y (0x30 + d5) scale fg bg
  drawCh (x + s2 + s1) y (0x30 + d4) scale fg bg
  drawCh (x + s4) y (0x30 + d3) scale fg bg
  drawCh (x + s4 + s1) y (0x30 + d2) scale fg bg
  drawCh (x + s4 + s2) y (0x30 + d1) scale fg bg
  drawCh (x + s4 + s2 + s1) y (0x30 + r1) scale fg bg

/-! ## 5. Shared Widgets (Shield Banner, Tactile Switch, Sub-Page Row, S2MPU Pill) -/

/-- Draws the live Shield Status Banner inside `(contentX, y, contentW, h)`. -/
private def drawShieldBanner (y h flags compact : UInt64) : BaseIO Unit := do
  let tripped  := (flags &&& flagShieldTripped) != 0
  let lockdown := (flags &&& flagLockdownOn) != 0
  let bg :=
    if tripped then colRedDark
    else if lockdown then colEmeraldDark
    else colCyanDark
  let accent :=
    if tripped then colRed
    else if lockdown then colEmerald
    else colCyan
  drawBorderBox contentX y contentW h 3 bg accent
  fillRect (contentX + 3) (y + 3) 16 (h - 6) accent

  let titleY := if compact != 0 then y + 26 else y + 38
  let subY   := if compact != 0 then y + 82 else y + 104
  let badgeY := y + ((h - 64) >>> 1)

  if tripped then
    -- "SHIELD: TRIPPED!" (16 × 32 = 512 px)
    drawPacked (contentX + 44) titleY 4 colRed bg
      (pack8 0x53 0x48 0x49 0x45 0x4C 0x44 0x3A 0x20) 8
    drawPacked (contentX + 300) titleY 4 colRed bg
      (pack8 0x54 0x52 0x49 0x50 0x50 0x45 0x44 0x21) 8
    -- "AUTO-ISOLATE ENGAGED - CHECK SEC & DEV" (38 chars)
    drawPacked (contentX + 44) subY 2 colWhite bg
      (pack8 0x41 0x55 0x54 0x4F 0x2D 0x49 0x53 0x4F) 8
    drawPacked (contentX + 172) subY 2 colWhite bg
      (pack8 0x4C 0x41 0x54 0x45 0x20 0x45 0x4E 0x47) 8
    drawPacked (contentX + 300) subY 2 colWhite bg
      (pack8 0x41 0x47 0x45 0x44 0x20 0x2D 0x20 0x43) 8
    drawPacked (contentX + 428) subY 2 colWhite bg
      (pack8 0x48 0x45 0x43 0x4B 0x20 0x53 0x45 0x43) 8
    drawPacked (contentX + 556) subY 2 colWhite bg
      (pack8 0x20 0x26 0x20 0x44 0x45 0x56 0x20 0x20) 6
    drawBorderBox (contentX + 1042) badgeY 192 64 2 colRed colWhite
    drawPacked (contentX + 1078) (badgeY + 20) 3 colPressFg colRed
      (pack8 0x41 0x4C 0x45 0x52 0x54 0x20 0x20 0x20) 5
  else if lockdown then
    -- "SHIELD: LOCKDOWN OK" (19 × 32 = 608 px)
    drawPacked (contentX + 44) titleY 4 colEmerald bg
      (pack8 0x53 0x48 0x49 0x45 0x4C 0x44 0x3A 0x20) 8
    drawPacked (contentX + 300) titleY 4 colEmerald bg
      (pack8 0x4C 0x4F 0x43 0x4B 0x44 0x4F 0x57 0x4E) 8
    drawPacked (contentX + 556) titleY 4 colEmerald bg
      (pack4 0x20 0x4F 0x4B 0x20) 3
    -- "S2MPU + CANARIES + .TEXT VERIFIED" (33 chars)
    drawPacked (contentX + 44) subY 2 colWhite bg
      (pack8 0x53 0x32 0x4D 0x50 0x55 0x20 0x2B 0x20) 8
    drawPacked (contentX + 172) subY 2 colWhite bg
      (pack8 0x43 0x41 0x4E 0x41 0x52 0x49 0x45 0x53) 8
    drawPacked (contentX + 300) subY 2 colWhite bg
      (pack8 0x20 0x2B 0x20 0x2E 0x54 0x45 0x58 0x54) 8
    drawPacked (contentX + 428) subY 2 colWhite bg
      (pack8 0x20 0x56 0x45 0x52 0x49 0x46 0x49 0x45) 8
    drawCh (contentX + 556) subY 0x44 2 colWhite bg
    drawBorderBox (contentX + 1042) badgeY 192 64 2 colEmerald colWhite
    drawPacked (contentX + 1078) (badgeY + 20) 3 colPressFg colEmerald
      (pack8 0x41 0x52 0x4D 0x45 0x44 0x20 0x20 0x20) 5
  else
    -- "SHIELD: STANDARD" (16 × 32 = 512 px)
    drawPacked (contentX + 44) titleY 4 colCyan bg
      (pack8 0x53 0x48 0x49 0x45 0x4C 0x44 0x3A 0x20) 8
    drawPacked (contentX + 300) titleY 4 colCyan bg
      (pack8 0x53 0x54 0x41 0x4E 0x44 0x41 0x52 0x44) 8
    -- "TAP LOCKDOWN FOR CONTINUOUS INTEGRITY" (37 chars)
    drawPacked (contentX + 44) subY 2 colMuted bg
      (pack8 0x54 0x41 0x50 0x20 0x4C 0x4F 0x43 0x4B) 8
    drawPacked (contentX + 172) subY 2 colMuted bg
      (pack8 0x44 0x4F 0x57 0x4E 0x20 0x46 0x4F 0x52) 8
    drawPacked (contentX + 300) subY 2 colMuted bg
      (pack8 0x20 0x43 0x4F 0x4E 0x54 0x49 0x4E 0x55) 8
    drawPacked (contentX + 428) subY 2 colMuted bg
      (pack8 0x4F 0x55 0x53 0x20 0x49 0x4E 0x54 0x45) 8
    drawPacked (contentX + 556) subY 2 colMuted bg
      (pack8 0x47 0x52 0x49 0x54 0x59 0x20 0x20 0x20) 5
    drawBorderBox (contentX + 1042) badgeY 192 64 2 colPanelInner colCyan
    drawPacked (contentX + 1102) (badgeY + 20) 3 colCyan colPanelInner
      (pack4 0x53 0x54 0x44 0x20) 3

/-- Draws a large tactile pill switch at `(sx, sy, 200, 96)`. -/
private def drawSwitch (sx sy : UInt64) (isOn isDisabled : Bool) (accentCol accentDark : UInt64) : BaseIO Unit := do
  let trackBg :=
    if isDisabled then colPanelDim
    else if isOn then accentDark
    else colPanelInner
  let trackBd :=
    if isDisabled then colSlate
    else if isOn then accentCol
    else colSlate
  let thumbCol :=
    if isDisabled then colSlate
    else if isOn then accentCol
    else colMuted
  drawBorderBox sx sy switchW switchH 3 trackBg trackBd
  if isDisabled then
    fillRect (sx + 10) (sy + 10) 76 (switchH - 20) thumbCol
    drawPacked (sx + 102) (sy + 36) 3 colDimText trackBg (pack4 0x4F 0x46 0x46 0x20) 3
  else if isOn then
    fillRect (sx + switchW - 86) (sy + 10) 76 (switchH - 20) thumbCol
    drawPacked (sx + 30) (sy + 36) 3 accentCol trackBg (pack4 0x4F 0x4E 0x20 0x20) 2
  else
    fillRect (sx + 10) (sy + 10) 76 (switchH - 20) thumbCol
    drawPacked (sx + 102) (sy + 36) 3 colMuted trackBg (pack4 0x4F 0x46 0x46 0x20) 3

/-- Draws the frame and switch of a toggle card; returns the interior background color. -/
private def drawToggleCardFrame
    (y h : UInt64) (isOn isDisabled isPressed : Bool) (accentCol accentDark : UInt64) : BaseIO UInt64 := do
  let bg :=
    if isDisabled then colPanelDim
    else if isPressed then colPanelInner
    else colPanel
  let bd :=
    if isDisabled then colBorder
    else if isPressed then colWhite
    else if isOn then accentCol
    else colBorder
  drawBorderBox contentX y contentW h 3 bg bd
  let barCol :=
    if isDisabled then colSlate
    else if isOn then accentCol
    else colBorder
  fillRect (contentX + 3) (y + 3) 12 (h - 6) barCol
  drawSwitch (contentX + switchRelX) (y + ((h - switchH) >>> 1)) isOn isDisabled accentCol accentDark
  return bg

/-- Draws one clean toggle card for Page 0 (`0..3`). -/
private def drawP0AirplaneCard (flags pressedBtn : UInt64) : BaseIO Unit := do
  let isOn := (flags &&& flagAirplaneOn) != 0
  let isDown := pressedBtn == p0Airplane
  let bg ← drawToggleCardFrame p0Btn0Y p0ToggleH isOn false isDown colAmber colAmberDark
  let titleCol := if isOn then colAmber else colWhite
  -- "AIRPLANE MODE" (13 chars)
  drawPacked (contentX + 40) (p0Btn0Y + 46) 4 titleCol bg
    (pack8 0x41 0x49 0x52 0x50 0x4C 0x41 0x4E 0x45) 8
  drawPacked (contentX + 296) (p0Btn0Y + 46) 4 titleCol bg
    (pack8 0x20 0x4D 0x4F 0x44 0x45 0x20 0x20 0x20) 5
  -- "Electrical radio, BT & camera power-off" (39 chars)
  drawPacked (contentX + 40) (p0Btn0Y + 116) 2 colMuted bg
    (pack8 0x45 0x6C 0x65 0x63 0x74 0x72 0x69 0x63) 8
  drawPacked (contentX + 168) (p0Btn0Y + 116) 2 colMuted bg
    (pack8 0x61 0x6C 0x20 0x72 0x61 0x64 0x69 0x6F) 8
  drawPacked (contentX + 296) (p0Btn0Y + 116) 2 colMuted bg
    (pack8 0x2C 0x20 0x42 0x54 0x20 0x26 0x20 0x63) 8
  drawPacked (contentX + 424) (p0Btn0Y + 116) 2 colMuted bg
    (pack8 0x61 0x6D 0x65 0x72 0x61 0x20 0x70 0x6F) 8
  drawPacked (contentX + 552) (p0Btn0Y + 116) 2 colMuted bg
    (pack8 0x77 0x65 0x72 0x2D 0x6F 0x66 0x66 0x20) 7
  -- "Independent from Lockdown Shield" (32 chars)
  drawPacked (contentX + 40) (p0Btn0Y + 150) 2 colMuted bg
    (pack8 0x49 0x6E 0x64 0x65 0x70 0x65 0x6E 0x64) 8
  drawPacked (contentX + 168) (p0Btn0Y + 150) 2 colMuted bg
    (pack8 0x65 0x6E 0x74 0x20 0x66 0x72 0x6F 0x6D) 8
  drawPacked (contentX + 296) (p0Btn0Y + 150) 2 colMuted bg
    (pack8 0x20 0x4C 0x6F 0x63 0x6B 0x64 0x6F 0x77) 8
  drawPacked (contentX + 424) (p0Btn0Y + 150) 2 colMuted bg
    (pack8 0x6E 0x20 0x53 0x68 0x69 0x65 0x6C 0x64) 8
  -- Status line
  if isOn then
    drawPacked (contentX + 40) (p0Btn0Y + 196) 2 colAmber bg
      (pack8 0x53 0x54 0x41 0x54 0x55 0x53 0x3A 0x20) 8
    drawPacked (contentX + 168) (p0Btn0Y + 196) 2 colAmber bg
      (pack8 0x52 0x41 0x44 0x49 0x4F 0x2F 0x42 0x54) 8
    drawPacked (contentX + 296) (p0Btn0Y + 196) 2 colAmber bg
      (pack8 0x2F 0x43 0x41 0x4D 0x20 0x50 0x4F 0x57) 8
    drawPacked (contentX + 424) (p0Btn0Y + 196) 2 colAmber bg
      (pack8 0x45 0x52 0x20 0x43 0x55 0x54 0x20 0x20) 6
  else
    drawPacked (contentX + 40) (p0Btn0Y + 196) 2 colEmerald bg
      (pack8 0x53 0x54 0x41 0x54 0x55 0x53 0x3A 0x20) 8
    drawPacked (contentX + 168) (p0Btn0Y + 196) 2 colEmerald bg
      (pack8 0x52 0x41 0x44 0x49 0x4F 0x20 0x50 0x4F) 8
    drawPacked (contentX + 296) (p0Btn0Y + 196) 2 colEmerald bg
      (pack8 0x57 0x45 0x52 0x20 0x41 0x4C 0x4C 0x4F) 8
    drawPacked (contentX + 424) (p0Btn0Y + 196) 2 colEmerald bg
      (pack4 0x57 0x45 0x44 0x20) 3

private def drawP0WifiCard (flags pressedBtn : UInt64) : BaseIO Unit := do
  let airOn := (flags &&& flagAirplaneOn) != 0
  let isOn := !airOn && ((flags &&& flagWifiOn) != 0)
  let isDown := pressedBtn == p0Wifi
  let bg ← drawToggleCardFrame p0Btn1Y p0ToggleH isOn airOn isDown colCyan colCyanDark
  let titleCol := if airOn then colDimText else if isOn then colCyan else colWhite
  let descCol := if airOn then colDimText else colMuted
  -- "WI-FI" (5 chars)
  drawPacked (contentX + 40) (p0Btn1Y + 46) 4 titleCol bg
    (pack8 0x57 0x49 0x2D 0x46 0x49 0x20 0x20 0x20) 5
  -- "Immediate RF off + S2MPU DENY-ALL" (33 chars)
  drawPacked (contentX + 40) (p0Btn1Y + 116) 2 descCol bg
    (pack8 0x49 0x6D 0x6D 0x65 0x64 0x69 0x61 0x74) 8
  drawPacked (contentX + 168) (p0Btn1Y + 116) 2 descCol bg
    (pack8 0x65 0x20 0x52 0x46 0x20 0x6F 0x66 0x66) 8
  drawPacked (contentX + 296) (p0Btn1Y + 116) 2 descCol bg
    (pack8 0x20 0x2B 0x20 0x53 0x32 0x4D 0x50 0x55) 8
  drawPacked (contentX + 424) (p0Btn1Y + 116) 2 descCol bg
    (pack8 0x20 0x44 0x45 0x4E 0x59 0x2D 0x41 0x4C) 8
  drawCh (contentX + 552) (p0Btn1Y + 116) 0x4C 2 descCol bg
  if airOn then
    -- "Disabled while Airplane Mode is ON" (34 chars)
    drawPacked (contentX + 40) (p0Btn1Y + 150) 2 colDimText bg
      (pack8 0x44 0x69 0x73 0x61 0x62 0x6C 0x65 0x64) 8
    drawPacked (contentX + 168) (p0Btn1Y + 150) 2 colDimText bg
      (pack8 0x20 0x77 0x68 0x69 0x6C 0x65 0x20 0x41) 8
    drawPacked (contentX + 296) (p0Btn1Y + 150) 2 colDimText bg
      (pack8 0x69 0x72 0x70 0x6C 0x61 0x6E 0x65 0x20) 8
    drawPacked (contentX + 424) (p0Btn1Y + 150) 2 colDimText bg
      (pack8 0x4D 0x6F 0x64 0x65 0x20 0x69 0x73 0x20) 8
    drawPacked (contentX + 552) (p0Btn1Y + 150) 2 colDimText bg
      (pack4 0x4F 0x4E 0x20 0x20) 2
    drawPacked (contentX + 40) (p0Btn1Y + 196) 2 colDimText bg
      (pack8 0x53 0x54 0x41 0x54 0x55 0x53 0x3A 0x20) 8
    drawPacked (contentX + 168) (p0Btn1Y + 196) 2 colDimText bg
      (pack8 0x44 0x49 0x53 0x41 0x42 0x4C 0x45 0x44) 8
    drawPacked (contentX + 296) (p0Btn1Y + 196) 2 colDimText bg
      (pack8 0x20 0x28 0x41 0x49 0x52 0x50 0x4C 0x41) 8
    drawPacked (contentX + 424) (p0Btn1Y + 196) 2 colDimText bg
      (pack4 0x4E 0x45 0x29 0x20) 3
  else
    -- "BCM4390 PCIe1 / HSI2 hardware gate" (34 chars)
    drawPacked (contentX + 40) (p0Btn1Y + 150) 2 descCol bg
      (pack8 0x42 0x43 0x4D 0x34 0x33 0x39 0x30 0x20) 8
    drawPacked (contentX + 168) (p0Btn1Y + 150) 2 descCol bg
      (pack8 0x50 0x43 0x49 0x65 0x31 0x20 0x2F 0x20) 8
    drawPacked (contentX + 296) (p0Btn1Y + 150) 2 descCol bg
      (pack8 0x48 0x53 0x49 0x32 0x20 0x68 0x61 0x72) 8
    drawPacked (contentX + 424) (p0Btn1Y + 150) 2 descCol bg
      (pack8 0x64 0x77 0x61 0x72 0x65 0x20 0x67 0x61) 8
    drawPacked (contentX + 552) (p0Btn1Y + 150) 2 descCol bg
      (pack4 0x74 0x65 0x20 0x20) 2
    let stCol := if isOn then colCyan else colRed
    drawPacked (contentX + 40) (p0Btn1Y + 196) 2 stCol bg
      (pack8 0x53 0x54 0x41 0x54 0x55 0x53 0x3A 0x20) 8
    if isOn then
      drawPacked (contentX + 168) (p0Btn1Y + 196) 2 stCol bg
        (pack8 0x52 0x46 0x20 0x41 0x43 0x54 0x49 0x56) 8
      drawCh (contentX + 296) (p0Btn1Y + 196) 0x45 2 stCol bg
    else
      drawPacked (contentX + 168) (p0Btn1Y + 196) 2 stCol bg
        (pack8 0x52 0x46 0x20 0x4F 0x46 0x46 0x20 0x2B) 8
      drawPacked (contentX + 296) (p0Btn1Y + 196) 2 stCol bg
        (pack8 0x20 0x53 0x32 0x4D 0x50 0x55 0x20 0x44) 8
      drawPacked (contentX + 424) (p0Btn1Y + 196) 2 stCol bg
        (pack4 0x45 0x4E 0x59 0x20) 3

private def drawP0CellularCard (flags pressedBtn : UInt64) : BaseIO Unit := do
  let airOn := (flags &&& flagAirplaneOn) != 0
  let isOn := !airOn && ((flags &&& flagCellularOn) != 0)
  let isDown := pressedBtn == p0Cellular
  let bg ← drawToggleCardFrame p0Btn2Y p0ToggleH isOn airOn isDown colCyan colCyanDark
  let titleCol := if airOn then colDimText else if isOn then colCyan else colWhite
  let descCol := if airOn then colDimText else colMuted
  -- "CELLULAR" (8 chars)
  drawPacked (contentX + 40) (p0Btn2Y + 46) 4 titleCol bg
    (pack8 0x43 0x45 0x4C 0x4C 0x55 0x4C 0x41 0x52) 8
  -- "Immediate RF off + S2MPU DENY-ALL" (33 chars)
  drawPacked (contentX + 40) (p0Btn2Y + 116) 2 descCol bg
    (pack8 0x49 0x6D 0x6D 0x65 0x64 0x69 0x61 0x74) 8
  drawPacked (contentX + 168) (p0Btn2Y + 116) 2 descCol bg
    (pack8 0x65 0x20 0x52 0x46 0x20 0x6F 0x66 0x66) 8
  drawPacked (contentX + 296) (p0Btn2Y + 116) 2 descCol bg
    (pack8 0x20 0x2B 0x20 0x53 0x32 0x4D 0x50 0x55) 8
  drawPacked (contentX + 424) (p0Btn2Y + 116) 2 descCol bg
    (pack8 0x20 0x44 0x45 0x4E 0x59 0x2D 0x41 0x4C) 8
  drawCh (contentX + 552) (p0Btn2Y + 116) 0x4C 2 descCol bg
  if airOn then
    drawPacked (contentX + 40) (p0Btn2Y + 150) 2 colDimText bg
      (pack8 0x44 0x69 0x73 0x61 0x62 0x6C 0x65 0x64) 8
    drawPacked (contentX + 168) (p0Btn2Y + 150) 2 colDimText bg
      (pack8 0x20 0x77 0x68 0x69 0x6C 0x65 0x20 0x41) 8
    drawPacked (contentX + 296) (p0Btn2Y + 150) 2 colDimText bg
      (pack8 0x69 0x72 0x70 0x6C 0x61 0x6E 0x65 0x20) 8
    drawPacked (contentX + 424) (p0Btn2Y + 150) 2 colDimText bg
      (pack8 0x4D 0x6F 0x64 0x65 0x20 0x69 0x73 0x20) 8
    drawPacked (contentX + 552) (p0Btn2Y + 150) 2 colDimText bg
      (pack4 0x4F 0x4E 0x20 0x20) 2
    drawPacked (contentX + 40) (p0Btn2Y + 196) 2 colDimText bg
      (pack8 0x53 0x54 0x41 0x54 0x55 0x53 0x3A 0x20) 8
    drawPacked (contentX + 168) (p0Btn2Y + 196) 2 colDimText bg
      (pack8 0x44 0x49 0x53 0x41 0x42 0x4C 0x45 0x44) 8
    drawPacked (contentX + 296) (p0Btn2Y + 196) 2 colDimText bg
      (pack8 0x20 0x28 0x41 0x49 0x52 0x50 0x4C 0x41) 8
    drawPacked (contentX + 424) (p0Btn2Y + 196) 2 colDimText bg
      (pack4 0x4E 0x45 0x29 0x20) 3
  else
    -- "Exynos 5400 PCIe0 / HSI1 hardware gate" (38 chars)
    drawPacked (contentX + 40) (p0Btn2Y + 150) 2 descCol bg
      (pack8 0x45 0x78 0x79 0x6E 0x6F 0x73 0x20 0x35) 8
    drawPacked (contentX + 168) (p0Btn2Y + 150) 2 descCol bg
      (pack8 0x34 0x30 0x30 0x20 0x50 0x43 0x49 0x65) 8
    drawPacked (contentX + 296) (p0Btn2Y + 150) 2 descCol bg
      (pack8 0x30 0x20 0x2F 0x20 0x48 0x53 0x49 0x31) 8
    drawPacked (contentX + 424) (p0Btn2Y + 150) 2 descCol bg
      (pack8 0x20 0x68 0x61 0x72 0x64 0x77 0x61 0x72) 8
    drawPacked (contentX + 552) (p0Btn2Y + 150) 2 descCol bg
      (pack8 0x65 0x20 0x67 0x61 0x74 0x65 0x20 0x20) 6
    let stCol := if isOn then colCyan else colRed
    drawPacked (contentX + 40) (p0Btn2Y + 196) 2 stCol bg
      (pack8 0x53 0x54 0x41 0x54 0x55 0x53 0x3A 0x20) 8
    if isOn then
      drawPacked (contentX + 168) (p0Btn2Y + 196) 2 stCol bg
        (pack8 0x52 0x46 0x20 0x41 0x43 0x54 0x49 0x56) 8
      drawCh (contentX + 296) (p0Btn2Y + 196) 0x45 2 stCol bg
    else
      drawPacked (contentX + 168) (p0Btn2Y + 196) 2 stCol bg
        (pack8 0x52 0x46 0x20 0x4F 0x46 0x46 0x20 0x2B) 8
      drawPacked (contentX + 296) (p0Btn2Y + 196) 2 stCol bg
        (pack8 0x20 0x53 0x32 0x4D 0x50 0x55 0x20 0x44) 8
      drawPacked (contentX + 424) (p0Btn2Y + 196) 2 stCol bg
        (pack4 0x45 0x4E 0x59 0x20) 3

/-- Shared Lockdown (Shield) toggle card used on both Page 0 and Page 4. -/
private def drawLockdownCard (y h flags : UInt64) (isDown : Bool) : BaseIO Unit := do
  let isOn := (flags &&& flagLockdownOn) != 0
  let tripped := (flags &&& flagShieldTripped) != 0
  let accent := if tripped then colRed else colEmerald
  let accentDark := if tripped then colRedDark else colEmeraldDark
  let bg ← drawToggleCardFrame y h isOn false isDown accent accentDark
  let titleCol := if tripped then colRed else if isOn then colEmerald else colWhite
  -- "LOCKDOWN (SHIELD)" (17 chars)
  drawPacked (contentX + 40) (y + 44) 4 titleCol bg
    (pack8 0x4C 0x4F 0x43 0x4B 0x44 0x4F 0x57 0x4E) 8
  drawPacked (contentX + 296) (y + 44) 4 titleCol bg
    (pack8 0x20 0x28 0x53 0x48 0x49 0x45 0x4C 0x44) 8
  drawCh (contentX + 552) (y + 44) 0x29 4 titleCol bg
  -- "S2MPU + random canaries + .text checks" (38 chars)
  drawPacked (contentX + 40) (y + 114) 2 colMuted bg
    (pack8 0x53 0x32 0x4D 0x50 0x55 0x20 0x2B 0x20) 8
  drawPacked (contentX + 168) (y + 114) 2 colMuted bg
    (pack8 0x72 0x61 0x6E 0x64 0x6F 0x6D 0x20 0x63) 8
  drawPacked (contentX + 296) (y + 114) 2 colMuted bg
    (pack8 0x61 0x6E 0x61 0x72 0x69 0x65 0x73 0x20) 8
  drawPacked (contentX + 424) (y + 114) 2 colMuted bg
    (pack8 0x2B 0x20 0x2E 0x74 0x65 0x78 0x74 0x20) 8
  drawPacked (contentX + 552) (y + 114) 2 colMuted bg
    (pack8 0x63 0x68 0x65 0x63 0x6B 0x73 0x20 0x20) 6
  -- "Auto-isolate ON even while radios run" (37 chars)
  drawPacked (contentX + 40) (y + 148) 2 colMuted bg
    (pack8 0x41 0x75 0x74 0x6F 0x2D 0x69 0x73 0x6F) 8
  drawPacked (contentX + 168) (y + 148) 2 colMuted bg
    (pack8 0x6C 0x61 0x74 0x65 0x20 0x4F 0x4E 0x20) 8
  drawPacked (contentX + 296) (y + 148) 2 colMuted bg
    (pack8 0x65 0x76 0x65 0x6E 0x20 0x77 0x68 0x69) 8
  drawPacked (contentX + 424) (y + 148) 2 colMuted bg
    (pack8 0x6C 0x65 0x20 0x72 0x61 0x64 0x69 0x6F) 8
  drawPacked (contentX + 552) (y + 148) 2 colMuted bg
    (pack8 0x73 0x20 0x72 0x75 0x6E 0x20 0x20 0x20) 5
  -- Status line
  if tripped then
    drawPacked (contentX + 40) (y + 194) 2 colRed bg
      (pack8 0x53 0x54 0x41 0x54 0x55 0x53 0x3A 0x20) 8
    drawPacked (contentX + 168) (y + 194) 2 colRed bg
      (pack8 0x54 0x52 0x49 0x50 0x50 0x45 0x44 0x20) 8
    drawPacked (contentX + 296) (y + 194) 2 colRed bg
      (pack8 0x2D 0x20 0x49 0x53 0x4F 0x4C 0x41 0x54) 8
    drawPacked (contentX + 424) (y + 194) 2 colRed bg
      (pack4 0x45 0x44 0x21 0x20) 3
  else if isOn then
    drawPacked (contentX + 40) (y + 194) 2 colEmerald bg
      (pack8 0x49 0x4E 0x44 0x45 0x50 0x45 0x4E 0x44) 8
    drawPacked (contentX + 168) (y + 194) 2 colEmerald bg
      (pack8 0x45 0x4E 0x54 0x20 0x4F 0x46 0x20 0x41) 8
    drawPacked (contentX + 296) (y + 194) 2 colEmerald bg
      (pack8 0x49 0x52 0x50 0x4C 0x41 0x4E 0x45 0x20) 8
    drawPacked (contentX + 424) (y + 194) 2 colEmerald bg
      (pack8 0x4D 0x4F 0x44 0x45 0x20 0x20 0x20 0x20) 4
  else
    drawPacked (contentX + 40) (y + 194) 2 colCyan bg
      (pack8 0x53 0x54 0x41 0x54 0x55 0x53 0x3A 0x20) 8
    drawPacked (contentX + 168) (y + 194) 2 colCyan bg
      (pack8 0x53 0x54 0x41 0x4E 0x44 0x41 0x52 0x44) 8
    drawPacked (contentX + 296) (y + 194) 2 colCyan bg
      (pack8 0x20 0x28 0x54 0x41 0x50 0x20 0x54 0x4F) 8
    drawPacked (contentX + 424) (y + 194) 2 colCyan bg
      (pack8 0x20 0x41 0x52 0x4D 0x29 0x20 0x20 0x20) 5

/-- Draws one sub-page navigation row on Page 0 (`4..7`). -/
private def drawSubPageRowFrame (y accentCol : UInt64) (isDown : Bool) : BaseIO UInt64 := do
  let bg := if isDown then colPanelInner else colPanel
  let bd := if isDown then accentCol else colBorder
  drawBorderBox contentX y contentW p0RowH 3 bg bd
  fillRect (contentX + 3) (y + 3) 10 (p0RowH - 6) accentCol
  -- Right chevron '>' (scale 4)
  drawCh (contentX + 1200) (y + 83) 0x3E 4 (if isDown then colWhite else accentCol) bg
  return bg

private def drawP0Badge (y textCol bgCol packed len : UInt64) : BaseIO Unit := do
  drawBorderBox (contentX + 1018) (y + 72) 154 54 2 bgCol textCol
  let pad := (((154 : UInt64) - (len <<< 4)) >>> 1)
  drawPacked (contentX + 1018 + pad) (y + 91) 2 textCol bgCol packed len

private def drawP0RowWifi (flags pressedBtn : UInt64) : BaseIO Unit := do
  let airOn := (flags &&& flagAirplaneOn) != 0
  let wifiOn := !airOn && ((flags &&& flagWifiOn) != 0)
  let bg ← drawSubPageRowFrame p0Btn4Y colCyan (pressedBtn == p0RowWifi)
  -- "Wi-Fi Networks" (14 chars)
  drawPacked (contentX + 40) (p0Btn4Y + 48) 4 colWhite bg
    (pack8 0x57 0x69 0x2D 0x46 0x69 0x20 0x4E 0x65) 8
  drawPacked (contentX + 296) (p0Btn4Y + 48) 4 colWhite bg
    (pack8 0x74 0x77 0x6F 0x72 0x6B 0x73 0x20 0x20) 6
  -- "SSIDs, RF status & connection controls" (38 chars)
  drawPacked (contentX + 40) (p0Btn4Y + 120) 2 colMuted bg
    (pack8 0x53 0x53 0x49 0x44 0x73 0x2C 0x20 0x52) 8
  drawPacked (contentX + 168) (p0Btn4Y + 120) 2 colMuted bg
    (pack8 0x46 0x20 0x73 0x74 0x61 0x74 0x75 0x73) 8
  drawPacked (contentX + 296) (p0Btn4Y + 120) 2 colMuted bg
    (pack8 0x20 0x26 0x20 0x63 0x6F 0x6E 0x6E 0x65) 8
  drawPacked (contentX + 424) (p0Btn4Y + 120) 2 colMuted bg
    (pack8 0x63 0x74 0x69 0x6F 0x6E 0x20 0x63 0x6F) 8
  drawPacked (contentX + 552) (p0Btn4Y + 120) 2 colMuted bg
    (pack8 0x6E 0x74 0x72 0x6F 0x6C 0x73 0x20 0x20) 6
  if airOn then
    drawP0Badge p0Btn4Y colDimText colPanelDim (pack4 0x41 0x49 0x52 0x20) 3
  else if wifiOn then
    drawP0Badge p0Btn4Y colCyan colCyanDark (pack4 0x4F 0x4E 0x20 0x20) 2
  else
    drawP0Badge p0Btn4Y colMuted colPanelInner (pack4 0x4F 0x46 0x46 0x20) 3

private def drawP0RowCellular (flags pressedBtn : UInt64) : BaseIO Unit := do
  let airOn := (flags &&& flagAirplaneOn) != 0
  let cellOn := !airOn && ((flags &&& flagCellularOn) != 0)
  let bg ← drawSubPageRowFrame p0Btn5Y colAmber (pressedBtn == p0RowCellular)
  -- "Cellular & SIM" (14 chars)
  drawPacked (contentX + 40) (p0Btn5Y + 48) 4 colWhite bg
    (pack8 0x43 0x65 0x6C 0x6C 0x75 0x6C 0x61 0x72) 8
  drawPacked (contentX + 296) (p0Btn5Y + 48) 4 colWhite bg
    (pack8 0x20 0x26 0x20 0x53 0x49 0x4D 0x20 0x20) 6
  -- "SIM state, 5G modem & carrier settings" (38 chars)
  drawPacked (contentX + 40) (p0Btn5Y + 120) 2 colMuted bg
    (pack8 0x53 0x49 0x4D 0x20 0x73 0x74 0x61 0x74) 8
  drawPacked (contentX + 168) (p0Btn5Y + 120) 2 colMuted bg
    (pack8 0x65 0x2C 0x20 0x35 0x47 0x20 0x6D 0x6F) 8
  drawPacked (contentX + 296) (p0Btn5Y + 120) 2 colMuted bg
    (pack8 0x64 0x65 0x6D 0x20 0x26 0x20 0x63 0x61) 8
  drawPacked (contentX + 424) (p0Btn5Y + 120) 2 colMuted bg
    (pack8 0x72 0x72 0x69 0x65 0x72 0x20 0x73 0x65) 8
  drawPacked (contentX + 552) (p0Btn5Y + 120) 2 colMuted bg
    (pack8 0x74 0x74 0x69 0x6E 0x67 0x73 0x20 0x20) 6
  if airOn then
    drawP0Badge p0Btn5Y colDimText colPanelDim (pack4 0x41 0x49 0x52 0x20) 3
  else if cellOn then
    drawP0Badge p0Btn5Y colAmber colAmberDark (pack4 0x4F 0x4E 0x20 0x20) 2
  else
    drawP0Badge p0Btn5Y colMuted colPanelInner (pack4 0x4F 0x46 0x46 0x20) 3

private def drawP0RowVault (flags pressedBtn : UInt64) : BaseIO Unit := do
  let unlocked := (flags &&& flagVaultUnlocked) != 0
  let bg ← drawSubPageRowFrame p0Btn6Y colEmerald (pressedBtn == p0RowVault)
  -- "Vault, Beeper & SIP" (19 chars)
  drawPacked (contentX + 40) (p0Btn6Y + 48) 4 colWhite bg
    (pack8 0x56 0x61 0x75 0x6C 0x74 0x2C 0x20 0x42) 8
  drawPacked (contentX + 296) (p0Btn6Y + 48) 4 colWhite bg
    (pack8 0x65 0x65 0x70 0x65 0x72 0x20 0x26 0x20) 8
  drawPacked (contentX + 552) (p0Btn6Y + 48) 4 colWhite bg
    (pack4 0x53 0x49 0x50 0x20) 3
  -- "Key vault, messaging bridge & SIP line" (38 chars)
  drawPacked (contentX + 40) (p0Btn6Y + 120) 2 colMuted bg
    (pack8 0x4B 0x65 0x79 0x20 0x76 0x61 0x75 0x6C) 8
  drawPacked (contentX + 168) (p0Btn6Y + 120) 2 colMuted bg
    (pack8 0x74 0x2C 0x20 0x6D 0x65 0x73 0x73 0x61) 8
  drawPacked (contentX + 296) (p0Btn6Y + 120) 2 colMuted bg
    (pack8 0x67 0x69 0x6E 0x67 0x20 0x62 0x72 0x69) 8
  drawPacked (contentX + 424) (p0Btn6Y + 120) 2 colMuted bg
    (pack8 0x64 0x67 0x65 0x20 0x26 0x20 0x53 0x49) 8
  drawPacked (contentX + 552) (p0Btn6Y + 120) 2 colMuted bg
    (pack8 0x50 0x20 0x6C 0x69 0x6E 0x65 0x20 0x20) 6
  if unlocked then
    drawP0Badge p0Btn6Y colEmerald colEmeraldDark (pack4 0x4F 0x50 0x45 0x4E) 4
  else
    drawP0Badge p0Btn6Y colMuted colPanelInner (pack4 0x4C 0x4F 0x43 0x4B) 4

private def drawP0RowSecDev (flags pressedBtn : UInt64) : BaseIO Unit := do
  let tripped := (flags &&& flagShieldTripped) != 0
  let devOn := (flags &&& flagDevModeOn) != 0
  let accent := if tripped then colRed else if devOn then colAmber else colEmerald
  let bg ← drawSubPageRowFrame p0Btn7Y accent (pressedBtn == p0RowSecDev)
  -- "Security & Developer" (20 chars)
  drawPacked (contentX + 40) (p0Btn7Y + 48) 4 colWhite bg
    (pack8 0x53 0x65 0x63 0x75 0x72 0x69 0x74 0x79) 8
  drawPacked (contentX + 296) (p0Btn7Y + 48) 4 colWhite bg
    (pack8 0x20 0x26 0x20 0x44 0x65 0x76 0x65 0x6C) 8
  drawPacked (contentX + 552) (p0Btn7Y + 48) 4 colWhite bg
    (pack4 0x6F 0x70 0x65 0x72) 4
  -- "S2MPU pills, integrity & USB trap-dump" (38 chars)
  drawPacked (contentX + 40) (p0Btn7Y + 120) 2 colMuted bg
    (pack8 0x53 0x32 0x4D 0x50 0x55 0x20 0x70 0x69) 8
  drawPacked (contentX + 168) (p0Btn7Y + 120) 2 colMuted bg
    (pack8 0x6C 0x6C 0x73 0x2C 0x20 0x69 0x6E 0x74) 8
  drawPacked (contentX + 296) (p0Btn7Y + 120) 2 colMuted bg
    (pack8 0x65 0x67 0x72 0x69 0x74 0x79 0x20 0x26) 8
  drawPacked (contentX + 424) (p0Btn7Y + 120) 2 colMuted bg
    (pack8 0x20 0x55 0x53 0x42 0x20 0x74 0x72 0x61) 8
  drawPacked (contentX + 552) (p0Btn7Y + 120) 2 colMuted bg
    (pack8 0x70 0x2D 0x64 0x75 0x6D 0x70 0x20 0x20) 6
  if tripped then
    drawP0Badge p0Btn7Y colRed colRedDark (pack8 0x54 0x52 0x49 0x50 0x21 0x20 0x20 0x20) 5
  else if devOn then
    drawP0Badge p0Btn7Y colAmber colAmberDark (pack4 0x44 0x45 0x56 0x20) 3
  else
    drawP0Badge p0Btn7Y colEmerald colEmeraldDark (pack4 0x50 0x47 0x34 0x20) 3

/-- Draws one live S2MPU domain pill inside the Page 4 firewall card. -/
private def drawS2mpuPill
    (idx stateVal namePacked nameLen subPacked : UInt64) : BaseIO Unit := do
  let px := pillX idx
  let bg :=
    if stateVal == s2mpuDeny then colRedDark
    else if stateVal == s2mpuCage then colCyanDark
    else if stateVal == s2mpuOpen then colAmberDark
    else colPanelDim
  let bd :=
    if stateVal == s2mpuDeny then colRed
    else if stateVal == s2mpuCage then colCyan
    else if stateVal == s2mpuOpen then colAmber
    else colSlate
  let fg :=
    if stateVal == s2mpuDeny then colRed
    else if stateVal == s2mpuCage then colCyan
    else if stateVal == s2mpuOpen then colAmber
    else colMuted
  drawBorderBox px s2mpuPillY s2mpuPillW s2mpuPillH 3 bg bd
  let nameX := px + ((s2mpuPillW - ((nameLen <<< 4) + (nameLen <<< 3))) >>> 1)
  drawPacked nameX (s2mpuPillY + 32) 3 colWhite bg namePacked nameLen
  drawPacked (px + 80) (s2mpuPillY + 68) 2 colMuted bg subPacked 4
  fillRect (px + 28) (s2mpuPillY + 100) (s2mpuPillW - 56) 2 bd
  if stateVal == s2mpuDeny then
    drawPacked (px + 64) (s2mpuPillY + 124) 3 fg bg (pack4 0x44 0x45 0x4E 0x59) 4
  else if stateVal == s2mpuCage then
    drawPacked (px + 64) (s2mpuPillY + 124) 3 fg bg (pack4 0x43 0x41 0x47 0x45) 4
  else if stateVal == s2mpuOpen then
    drawPacked (px + 64) (s2mpuPillY + 124) 3 fg bg (pack4 0x4F 0x50 0x45 0x4E) 4
  else
    drawPacked (px + 76) (s2mpuPillY + 124) 3 fg bg (pack4 0x4F 0x46 0x46 0x20) 3

/-- Draws the Page 4 Developer USB Trap-and-Dump toggle card (`btnId == 2`). -/
private def drawP4DevUsbCard (flags pressedBtn : UInt64) : BaseIO Unit := do
  let devOn := (flags &&& flagDevModeOn) != 0
  let isDown := pressedBtn == p4DevUsb
  let bg ← drawToggleCardFrame p4DevY p4DevH devOn false isDown colAmber colAmberDark
  let titleCol := if devOn then colAmber else colWhite
  -- "DEV USB TRAP & DUMP" (19 chars)
  drawPacked (contentX + 40) (p4DevY + 46) 4 titleCol bg
    (pack8 0x44 0x45 0x56 0x20 0x55 0x53 0x42 0x20) 8
  drawPacked (contentX + 296) (p4DevY + 46) 4 titleCol bg
    (pack8 0x54 0x52 0x41 0x50 0x20 0x26 0x20 0x44) 8
  drawPacked (contentX + 552) (p4DevY + 46) 4 titleCol bg
    (pack4 0x55 0x4D 0x50 0x20) 3
  -- "Capture fault context & dump over USB-C" (39 chars)
  drawPacked (contentX + 40) (p4DevY + 120) 2 colMuted bg
    (pack8 0x43 0x61 0x70 0x74 0x75 0x72 0x65 0x20) 8
  drawPacked (contentX + 168) (p4DevY + 120) 2 colMuted bg
    (pack8 0x66 0x61 0x75 0x6C 0x74 0x20 0x63 0x6F) 8
  drawPacked (contentX + 296) (p4DevY + 120) 2 colMuted bg
    (pack8 0x6E 0x74 0x65 0x78 0x74 0x20 0x26 0x20) 8
  drawPacked (contentX + 424) (p4DevY + 120) 2 colMuted bg
    (pack8 0x64 0x75 0x6D 0x70 0x20 0x6F 0x76 0x65) 8
  drawPacked (contentX + 552) (p4DevY + 120) 2 colMuted bg
    (pack8 0x72 0x20 0x55 0x53 0x42 0x2D 0x43 0x20) 7
  -- "Required to arm Tripwire Self-Test" (34 chars)
  drawPacked (contentX + 40) (p4DevY + 156) 2 colMuted bg
    (pack8 0x52 0x65 0x71 0x75 0x69 0x72 0x65 0x64) 8
  drawPacked (contentX + 168) (p4DevY + 156) 2 colMuted bg
    (pack8 0x20 0x74 0x6F 0x20 0x61 0x72 0x6D 0x20) 8
  drawPacked (contentX + 296) (p4DevY + 156) 2 colMuted bg
    (pack8 0x54 0x72 0x69 0x70 0x77 0x69 0x72 0x65) 8
  drawPacked (contentX + 424) (p4DevY + 156) 2 colMuted bg
    (pack8 0x20 0x53 0x65 0x6C 0x66 0x2D 0x54 0x65) 8
  drawPacked (contentX + 552) (p4DevY + 156) 2 colMuted bg
    (pack4 0x73 0x74 0x20 0x20) 2
  if devOn then
    drawPacked (contentX + 40) (p4DevY + 208) 2 colAmber bg
      (pack8 0x4D 0x4F 0x44 0x45 0x3A 0x20 0x44 0x45) 8
    drawPacked (contentX + 168) (p4DevY + 208) 2 colAmber bg
      (pack8 0x56 0x20 0x4F 0x4E 0x20 0x28 0x53 0x45) 8
    drawPacked (contentX + 296) (p4DevY + 208) 2 colAmber bg
      (pack8 0x4C 0x46 0x2D 0x54 0x45 0x53 0x54 0x20) 8
    drawPacked (contentX + 424) (p4DevY + 208) 2 colAmber bg
      (pack8 0x41 0x52 0x4D 0x45 0x44 0x29 0x20 0x20) 6
  else
    drawPacked (contentX + 40) (p4DevY + 208) 2 colEmerald bg
      (pack8 0x4D 0x4F 0x44 0x45 0x3A 0x20 0x4F 0x46) 8
    drawPacked (contentX + 168) (p4DevY + 208) 2 colEmerald bg
      (pack8 0x46 0x20 0x28 0x50 0x52 0x4F 0x44 0x55) 8
    drawPacked (contentX + 296) (p4DevY + 208) 2 colEmerald bg
      (pack8 0x43 0x54 0x49 0x4F 0x4E 0x20 0x53 0x41) 8
    drawPacked (contentX + 424) (p4DevY + 208) 2 colEmerald bg
      (pack4 0x46 0x45 0x29 0x20) 3

/-- Draws the Page 4 Tripwire Self-Test action button (`btnId == 3`).
    Active ONLY when `flagDevModeOn` is set; otherwise dimmed/disabled. -/
private def drawP4TripwireBtn (flags pressedBtn : UInt64) : BaseIO Unit := do
  let devOn := (flags &&& flagDevModeOn) != 0
  let isDown := devOn && (pressedBtn == p4TripTest)
  let bg :=
    if !devOn then colPanelDim
    else if isDown then colRed
    else colRedDark
  let bd :=
    if !devOn then colSlate
    else if isDown then colWhite
    else colRed
  let titleCol :=
    if !devOn then colDimText
    else if isDown then colPressFg
    else colRed
  let subCol :=
    if !devOn then colDimText
    else if isDown then colPressFg
    else colWhite
  drawBorderBox contentX p4TripY contentW p4TripH 4 bg bd
  -- "TRIPWIRE SELF-TEST" (18 × 32 = 576 px -> centered at contentX + 348)
  drawPacked (contentX + 348) (p4TripY + 74) 4 titleCol bg
    (pack8 0x54 0x52 0x49 0x50 0x57 0x49 0x52 0x45) 8
  drawPacked (contentX + 604) (p4TripY + 74) 4 titleCol bg
    (pack8 0x20 0x53 0x45 0x4C 0x46 0x2D 0x54 0x45) 8
  drawPacked (contentX + 860) (p4TripY + 74) 4 titleCol bg
    (pack4 0x53 0x54 0x20 0x20) 2
  if devOn then
    -- "INJECT SYNTHETIC FAULT TO VERIFY AUTO-ISOLATE" (45 × 16 = 720 px -> contentX + 276)
    drawPacked (contentX + 276) (p4TripY + 162) 2 subCol bg
      (pack8 0x49 0x4E 0x4A 0x45 0x43 0x54 0x20 0x53) 8
    drawPacked (contentX + 404) (p4TripY + 162) 2 subCol bg
      (pack8 0x59 0x4E 0x54 0x48 0x45 0x54 0x49 0x43) 8
    drawPacked (contentX + 532) (p4TripY + 162) 2 subCol bg
      (pack8 0x20 0x46 0x41 0x55 0x4C 0x54 0x20 0x54) 8
    drawPacked (contentX + 660) (p4TripY + 162) 2 subCol bg
      (pack8 0x4F 0x20 0x56 0x45 0x52 0x49 0x46 0x59) 8
    drawPacked (contentX + 788) (p4TripY + 162) 2 subCol bg
      (pack8 0x20 0x41 0x55 0x54 0x4F 0x2D 0x49 0x53) 8
    drawPacked (contentX + 916) (p4TripY + 162) 2 subCol bg
      (pack8 0x4F 0x4C 0x41 0x54 0x45 0x20 0x20 0x20) 5
  else
    -- "ENABLE DEV USB TRAP & DUMP TO UNLOCK" (36 × 16 = 576 px -> contentX + 348)
    drawPacked (contentX + 348) (p4TripY + 162) 2 subCol bg
      (pack8 0x45 0x4E 0x41 0x42 0x4C 0x45 0x20 0x44) 8
    drawPacked (contentX + 476) (p4TripY + 162) 2 subCol bg
      (pack8 0x45 0x56 0x20 0x55 0x53 0x42 0x20 0x54) 8
    drawPacked (contentX + 604) (p4TripY + 162) 2 subCol bg
      (pack8 0x52 0x41 0x50 0x20 0x26 0x20 0x44 0x55) 8
    drawPacked (contentX + 732) (p4TripY + 162) 2 subCol bg
      (pack8 0x4D 0x50 0x20 0x54 0x4F 0x20 0x55 0x4E) 8
    drawPacked (contentX + 860) (p4TripY + 162) 2 subCol bg
      (pack4 0x4C 0x4F 0x43 0x4B) 4

/-! ## 6. Exported Page Renderers (`silo_settings_draw_home`, `silo_settings_draw_sec_dev`) -/

/-- Renders Settings Page 0 (Simple Settings Home) strictly inside `x ∈ [0, 1344)`, `y ∈ [276, 2732)`. -/
@[export silo_settings_draw_home]
def settingsDrawHome (stateFlags pressedBtn : UInt32) : BaseIO Unit := do
  let f := stateFlags.toUInt64
  let p := pressedBtn.toUInt64
  -- Clear ONLY the Shell app canvas
  fillRect 0 shellTopY displayWidth shellHeight colBg

  -- Header strip (`y = 294..364`)
  fillRect contentX 294 contentW 70 colBg
  drawPacked contentX 310 4 colWhite colBg
    (pack8 0x53 0x45 0x54 0x54 0x49 0x4E 0x47 0x53) 8 -- "SETTINGS"
  drawPacked (contentX + 1044) 322 2 colMuted colBg
    (pack8 0x45 0x4C 0x32 0x20 0x43 0x4F 0x4E 0x54) 8 -- "EL2 CONT"
  drawPacked (contentX + 1172) 322 2 colMuted colBg
    (pack4 0x52 0x4F 0x4C 0x20) 3                    -- "ROL"
  fillRect contentX 364 contentW 2 colBorder

  -- Live Shield Status Banner (`y = 382..546`)
  drawShieldBanner 382 164 f 0

  -- Section header: "QUICK CONTROLS" (`y = 572..596`)
  drawPacked contentX 572 2 colCyan colBg
    (pack8 0x51 0x55 0x49 0x43 0x4B 0x20 0x43 0x4F) 8
  drawPacked (contentX + 128) 572 2 colCyan colBg
    (pack8 0x4E 0x54 0x52 0x4F 0x4C 0x53 0x20 0x20) 6

  -- 4 large one-tap toggle cards (`0..3`)
  drawP0AirplaneCard f p
  drawP0WifiCard f p
  drawP0CellularCard f p
  drawLockdownCard p0Btn3Y p0ToggleH f (p == p0Lockdown)

  -- Section header: "SUB-PAGES" (`y = 1766..1790`)
  drawPacked contentX 1766 2 colCyan colBg
    (pack8 0x53 0x55 0x42 0x2D 0x50 0x41 0x47 0x45) 8
  drawCh (contentX + 128) 1766 0x53 2 colCyan colBg

  -- 4 clean sub-page navigation rows (`4..7`)
  drawP0RowWifi f p
  drawP0RowCellular f p
  drawP0RowVault f p
  drawP0RowSecDev f p

/-- Renders Settings Page 4 (Security & Developer Sub-Page) strictly inside `x ∈ [0, 1344)`, `y ∈ [276, 2732)`. -/
@[export silo_settings_draw_sec_dev]
def settingsDrawSecDev
    (stateFlags s2mpuStates canaryChecks textChecks tripCount tripCode pressedBtn : UInt32) : BaseIO Unit := do
  let f := stateFlags.toUInt64
  let s2 := s2mpuStates.toUInt64
  let p := pressedBtn.toUInt64
  let tripped := (f &&& flagShieldTripped) != 0
  let devOn := (f &&& flagDevModeOn) != 0

  -- Clear ONLY the Shell app canvas
  fillRect 0 shellTopY displayWidth shellHeight colBg

  -- Header `< BACK` button (`0`: `x = 36..300, y = 294..394`)
  let backDown := p == p4Back
  let backBg := if backDown then colWhite else colPanelInner
  let backBd := if backDown then colCyan else colBorder
  let backFg := if backDown then colPressFg else colWhite
  drawBorderBox p4BackX p4BackY p4BackW p4BackH 3 backBg backBd
  -- "< BACK" (6 × 24 = 144 px -> centered at x + 60, y + 38)
  drawPacked (p4BackX + 60) (p4BackY + 38) 3 backFg backBg
    (pack8 0x3C 0x20 0x42 0x41 0x43 0x4B 0x20 0x20) 6

  -- Header title panel (`x = 320..1308, y = 294..394`)
  drawBorderBox 320 294 988 100 3 colPanel (if tripped then colRed else colBorder)
  -- "SECURITY & DEVELOPER" (20 × 24 = 480 px)
  drawPacked 356 332 3 colWhite colPanel
    (pack8 0x53 0x45 0x43 0x55 0x52 0x49 0x54 0x59) 8
  drawPacked 548 332 3 colWhite colPanel
    (pack8 0x20 0x26 0x20 0x44 0x45 0x56 0x45 0x4C) 8
  drawPacked 740 332 3 colWhite colPanel
    (pack4 0x4F 0x50 0x45 0x52) 4
  if tripped then
    drawBorderBox 1126 318 152 52 2 colRedDark colRed
    drawPacked 1162 336 2 colRed colRedDark (pack8 0x54 0x52 0x49 0x50 0x21 0x20 0x20 0x20) 5
  else if devOn then
    drawBorderBox 1126 318 152 52 2 colAmberDark colAmber
    drawPacked 1178 336 2 colAmber colAmberDark (pack4 0x44 0x45 0x56 0x20) 3
  else
    drawBorderBox 1126 318 152 52 2 colEmeraldDark colEmerald
    drawPacked 1170 336 2 colEmerald colEmeraldDark (pack4 0x50 0x52 0x4F 0x44) 4

  -- Compact live Shield Status Summary Strip (`y = 422..554`)
  drawShieldBanner 422 132 f 1

  -- Lockdown (Shield) toggle (`1`: `y = 582..838`)
  drawLockdownCard p4LockY p4LockH f (p == p4Lockdown)

  -- Live 5-S2MPU Domain Pills Card (`y = 866..1186`)
  drawBorderBox contentX s2mpuCardY contentW s2mpuCardH 3 colPanel colBorder
  -- "S2MPU V9 DOMAIN FIREWALLS" (25 chars)
  drawPacked (contentX + 40) (s2mpuCardY + 34) 3 colCyan colPanel
    (pack8 0x53 0x32 0x4D 0x50 0x55 0x20 0x56 0x39) 8
  drawPacked (contentX + 232) (s2mpuCardY + 34) 3 colCyan colPanel
    (pack8 0x20 0x44 0x4F 0x4D 0x41 0x49 0x4E 0x20) 8
  drawPacked (contentX + 424) (s2mpuCardY + 34) 3 colCyan colPanel
    (pack8 0x46 0x49 0x52 0x45 0x57 0x41 0x4C 0x4C) 8
  drawCh (contentX + 616) (s2mpuCardY + 34) 0x53 3 colCyan colPanel
  drawPacked (contentX + 986) (s2mpuCardY + 40) 2 colMuted colPanel
    (pack8 0x4C 0x49 0x56 0x45 0x20 0x48 0x57 0x20) 8
  drawPacked (contentX + 1114) (s2mpuCardY + 40) 2 colMuted colPanel
    (pack8 0x53 0x54 0x41 0x54 0x45 0x20 0x20 0x20) 5

  drawS2mpuPill 0 (s2mpuDomainState s2 0) (pack8 0x4D 0x4F 0x44 0x45 0x4D 0x20 0x20 0x20) 5 (pack4 0x48 0x53 0x49 0x31)
  drawS2mpuPill 1 (s2mpuDomainState s2 1) (pack4 0x57 0x49 0x46 0x49) 4 (pack4 0x48 0x53 0x49 0x32)
  drawS2mpuPill 2 (s2mpuDomainState s2 2) (pack4 0x43 0x41 0x4D 0x20) 3 (pack4 0x49 0x53 0x50 0x46)
  drawS2mpuPill 3 (s2mpuDomainState s2 3) (pack4 0x55 0x53 0x42 0x20) 3 (pack4 0x48 0x53 0x49 0x30)
  drawS2mpuPill 4 (s2mpuDomainState s2 4) (pack4 0x44 0x49 0x53 0x50) 4 (pack4 0x44 0x50 0x55 0x30)

  -- Integrity Telemetry Card (`y = 1214..1658`)
  let tc := tripCount.toUInt64
  let tCode := tripCode.toUInt64
  let intBd := if tripped || tc > 0 || tCode != 0 then colRed else colBorder
  drawBorderBox contentX 1214 contentW 444 3 colPanel intBd
  -- "INTEGRITY TELEMETRY" (19 chars)
  drawPacked (contentX + 40) 1248 3 colCyan colPanel
    (pack8 0x49 0x4E 0x54 0x45 0x47 0x52 0x49 0x54) 8
  drawPacked (contentX + 232) 1248 3 colCyan colPanel
    (pack8 0x59 0x20 0x54 0x45 0x4C 0x45 0x4D 0x45) 8
  drawPacked (contentX + 424) 1248 3 colCyan colPanel
    (pack4 0x54 0x52 0x59 0x20) 3
  if tripped || tc > 0 then
    drawBorderBox (contentX + 1080) 1236 152 48 2 colRedDark colRed
    drawPacked (contentX + 1124) 1252 2 colRed colRedDark (pack4 0x54 0x52 0x49 0x50) 4
  else if (f &&& flagLockdownOn) != 0 then
    drawBorderBox (contentX + 1080) 1236 152 48 2 colEmeraldDark colEmerald
    drawPacked (contentX + 1124) 1252 2 colEmerald colEmeraldDark (pack4 0x50 0x41 0x53 0x53) 4
  else
    drawBorderBox (contentX + 1080) 1236 152 48 2 colPanelInner colSlate
    drawPacked (contentX + 1124) 1252 2 colMuted colPanelInner (pack4 0x49 0x44 0x4C 0x45) 4

  -- Left metric tile: Canary checks (`x = 76..658, y = 1310..1534`)
  drawBorderBox 76 1310 582 224 2 colPanelInner colBorder
  drawPacked 112 1344 2 colMuted colPanelInner
    (pack8 0x43 0x41 0x4E 0x41 0x52 0x59 0x20 0x43) 8
  drawPacked 240 1344 2 colMuted colPanelInner
    (pack8 0x48 0x45 0x43 0x4B 0x53 0x20 0x20 0x20) 5
  drawDec8 112 1398 4 colEmerald colPanelInner canaryChecks.toUInt64
  drawPacked 112 1480 2 colMuted colPanelInner
    (pack8 0x52 0x41 0x4E 0x44 0x4F 0x4D 0x49 0x5A) 8
  drawPacked 240 1480 2 colMuted colPanelInner
    (pack8 0x45 0x44 0x20 0x47 0x55 0x41 0x52 0x44) 8
  drawPacked 368 1480 2 colMuted colPanelInner
    (pack8 0x20 0x57 0x4F 0x52 0x44 0x53 0x20 0x20) 6

  -- Right metric tile: .text checks (`x = 686..1268, y = 1310..1534`)
  drawBorderBox 686 1310 582 224 2 colPanelInner colBorder
  drawPacked 722 1344 2 colMuted colPanelInner
    (pack8 0x2E 0x54 0x45 0x58 0x54 0x20 0x43 0x48) 8
  drawPacked 850 1344 2 colMuted colPanelInner
    (pack8 0x45 0x43 0x4B 0x53 0x20 0x20 0x20 0x20) 4
  drawDec8 722 1398 4 colCyan colPanelInner textChecks.toUInt64
  drawPacked 722 1480 2 colMuted colPanelInner
    (pack8 0x45 0x4C 0x32 0x20 0x43 0x4F 0x44 0x45) 8
  drawPacked 850 1480 2 colMuted colPanelInner
    (pack8 0x20 0x48 0x41 0x53 0x48 0x20 0x53 0x57) 8
  drawPacked 978 1480 2 colMuted colPanelInner
    (pack8 0x45 0x45 0x50 0x53 0x20 0x20 0x20 0x20) 4

  -- Bottom trip/fault readout row (`y = 1574..1618`)
  drawPacked 76 1580 3 colMuted colPanel
    (pack8 0x54 0x52 0x49 0x50 0x53 0x3A 0x20 0x20) 7
  drawDec4 244 1580 3 (if tc > 0 then colRed else colWhite) colPanel tc
  drawPacked 686 1580 3 colMuted colPanel
    (pack8 0x4C 0x41 0x53 0x54 0x3A 0x20 0x30 0x78) 8
  drawHex8 878 1580 3 (if tCode != 0 then colRed else colEmerald) colPanel tCode

  -- Developer USB Trap-and-Dump toggle (`2`: `y = 1686..1966`)
  drawP4DevUsbCard f p

  -- Tripwire Self-Test button (`3`: `y = 1994..2258`)
  drawP4TripwireBtn f p

  -- Security Policy Notice Card (`y = 2286..2660`, read-only)
  drawBorderBox contentX 2286 contentW 374 3 colPanel colBorder
  drawPacked (contentX + 40) 2324 3 colCyan colPanel
    (pack8 0x53 0x48 0x49 0x45 0x4C 0x44 0x20 0x50) 8
  drawPacked (contentX + 232) 2324 3 colCyan colPanel
    (pack8 0x4F 0x4C 0x49 0x43 0x59 0x20 0x20 0x20) 5
  fillRect (contentX + 40) 2370 (contentW - 80) 2 colBorder

  -- "1. Airplane cuts radio, BT & camera power."
  drawPacked (contentX + 40) 2404 2 colMuted colPanel
    (pack8 0x31 0x2E 0x20 0x41 0x69 0x72 0x70 0x6C) 8
  drawPacked (contentX + 168) 2404 2 colMuted colPanel
    (pack8 0x61 0x6E 0x65 0x20 0x63 0x75 0x74 0x73) 8
  drawPacked (contentX + 296) 2404 2 colMuted colPanel
    (pack8 0x20 0x72 0x61 0x64 0x69 0x6F 0x2C 0x20) 8
  drawPacked (contentX + 424) 2404 2 colMuted colPanel
    (pack8 0x42 0x54 0x20 0x26 0x20 0x63 0x61 0x6D) 8
  drawPacked (contentX + 552) 2404 2 colMuted colPanel
    (pack8 0x65 0x72 0x61 0x20 0x70 0x6F 0x77 0x65) 8
  drawPacked (contentX + 680) 2404 2 colMuted colPanel
    (pack4 0x72 0x2E 0x20 0x20) 2

  -- "2. Lockdown runs independently with radios ON."
  drawPacked (contentX + 40) 2456 2 colMuted colPanel
    (pack8 0x32 0x2E 0x20 0x4C 0x6F 0x63 0x6B 0x64) 8
  drawPacked (contentX + 168) 2456 2 colMuted colPanel
    (pack8 0x6F 0x77 0x6E 0x20 0x72 0x75 0x6E 0x73) 8
  drawPacked (contentX + 296) 2456 2 colMuted colPanel
    (pack8 0x20 0x69 0x6E 0x64 0x65 0x70 0x65 0x6E) 8
  drawPacked (contentX + 424) 2456 2 colMuted colPanel
    (pack8 0x64 0x65 0x6E 0x74 0x6C 0x79 0x20 0x77) 8
  drawPacked (contentX + 552) 2456 2 colMuted colPanel
    (pack8 0x69 0x74 0x68 0x20 0x72 0x61 0x64 0x69) 8
  drawPacked (contentX + 680) 2456 2 colMuted colPanel
    (pack8 0x6F 0x73 0x20 0x4F 0x4E 0x2E 0x20 0x20) 6

  -- "3. Tripwire Self-Test needs Dev USB mode ON."
  drawPacked (contentX + 40) 2508 2 colMuted colPanel
    (pack8 0x33 0x2E 0x20 0x54 0x72 0x69 0x70 0x77) 8
  drawPacked (contentX + 168) 2508 2 colMuted colPanel
    (pack8 0x69 0x72 0x65 0x20 0x53 0x65 0x6C 0x66) 8
  drawPacked (contentX + 296) 2508 2 colMuted colPanel
    (pack8 0x2D 0x54 0x65 0x73 0x74 0x20 0x6E 0x65) 8
  drawPacked (contentX + 424) 2508 2 colMuted colPanel
    (pack8 0x65 0x64 0x73 0x20 0x44 0x65 0x76 0x20) 8
  drawPacked (contentX + 552) 2508 2 colMuted colPanel
    (pack8 0x55 0x53 0x42 0x20 0x6D 0x6F 0x64 0x65) 8
  drawPacked (contentX + 680) 2508 2 colMuted colPanel
    (pack4 0x20 0x4F 0x4E 0x2E) 4

  -- "4. Do NOT deny-all DISP while OLED is live."
  drawPacked (contentX + 40) 2560 2 colAmber colPanel
    (pack8 0x34 0x2E 0x20 0x44 0x6F 0x20 0x4E 0x4F) 8
  drawPacked (contentX + 168) 2560 2 colAmber colPanel
    (pack8 0x54 0x20 0x64 0x65 0x6E 0x79 0x2D 0x61) 8
  drawPacked (contentX + 296) 2560 2 colAmber colPanel
    (pack8 0x6C 0x6C 0x20 0x44 0x49 0x53 0x50 0x20) 8
  drawPacked (contentX + 424) 2560 2 colAmber colPanel
    (pack8 0x77 0x68 0x69 0x6C 0x65 0x20 0x4F 0x4C) 8
  drawPacked (contentX + 552) 2560 2 colAmber colPanel
    (pack8 0x45 0x44 0x20 0x69 0x73 0x20 0x6C 0x69) 8
  drawPacked (contentX + 680) 2560 2 colAmber colPanel
    (pack4 0x76 0x65 0x2E 0x20) 3

end SiloSettingsUi
