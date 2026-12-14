# Silo Real-Framebuffer Structural Occlusion & Contrast Canary

Host-only macOS ARM64 canary (0 bytes added to `silo-pixel-boot.img`).

Compiles the real Pure-Lean 4 UI drivers (`SiloShell`, `SiloPhoneUi`, `SiloCallUi`,
`SiloKeyboard`, `SiloRadioUi`, `SiloHwDash`, `SiloSettingsUi`, `SiloBeeper`, `SiloVault`)
via `lean4-stack-v4 -c` and links them against a real `1344x2992` `ARGB8888` framebuffer,
a 7.67 MiB 16-bit `ownerId` shadow buffer, and an emitted glyph ring (zero OCR, zero
golden-image hashes).

## Checks (`auditVisual`)
- **Safe-area & chrome leaks:** `safeTop = 170` (punch-hole band untouched), status bar
  `170..268`, app canvas `276..2732`, dock `2740..2956`.
- **`ownerId` ownership:** center, 4 inset corners, and >= 90% interior coverage per
  interactive control (catches occlusion, overlays, and unpainted ghost buttons).
- **`hit <-> paint` match:** probes real `*_hit_test` / `*_btn_bounds` exports plus
  `pixel_main.c` overlay-first touch precedence.
- **Pairwise non-overlap & glyph collision:** rejects overlapping controls and
  cross-owner non-space glyph bounding-box collisions.
- **WCAG 2.1 contrast & survival:** exact relative-luminance ratio between each emitted
  glyph's `fg` and `bg` (`minContrastX10 >= 45` / 4.5:1) and verifies every non-space
  glyph's foreground pixels survive into the final framebuffer.

## Negative Controls
- `NEG-pre-51febfe-btnBootLog-occl`: reproduces the pre-`51febfe` header occlusion where
  `SETTINGS >` (`596..940`) and `HW CHIPS >` (`960..1304`) painted over and intercepted
  `btnBootLog` (`920..1304`). Must deterministically fail both `OWNER_OCCLUSION` and
  `HIT_PAINT_MISMATCH`.
- `NEG-chrome-leak-and-low-cr`: injects a status-bar leak (`y = 200`) and a ~1.1:1 glyph.
  Must deterministically fail both `CHROME_LEAK` and `LOW_CONTRAST`.

## Usage
```bash
chmod +x tests/silo_fb_canary/run_canary.sh
./tests/silo_fb_canary/run_canary.sh
```

Exit codes: `0` = all checks pass; `1` = structural failure or negative-control miss;
`3` = zero structural failures, WCAG 2.1 `< 4.5:1` contrast findings reported.
