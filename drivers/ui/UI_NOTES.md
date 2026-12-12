# SiloPhoneUi — Integration Guide for `pixel_main.c` & `build_pixel.sh`

Pure-Lean 4, zero-allocation interactive phone dialer, status bar, and touch-test UI targeting the Google Pixel 9 Pro XL (`komodo`) OLED (`1344 × 2992`, 32-bit `ARGB8888`).

- **Source**: `drivers/ui/SiloPhoneUi.lean`
- **Punch-hole safe zone**: All UI geometry, text, and crosshair rendering stay strictly at `y >= 170` (punch-hole camera occupies `y = 0..150`).
- **Zero-allocation freestanding C**: Compiles with `lean -c` and freestanding AArch64 `clang -I include` with **0 errors**, **0 `Nat`/`Int`/`String` symbols**, **0 runtime heap allocations**, and **0 changes needed to `include/lean/lean.h`**.

---

## 1. Required C Externs in `pixel_main.c`

`SiloPhoneUi.lean` imports two narrow framebuffer primitives (returning `lean_box(0)` for `BaseIO Unit`):

```c
lean_obj_res el2_fb_fill_rect(uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t color) {
    fb_fill_rect(x, y, w, h, color);
    return lean_box(0);
}

lean_obj_res el2_fb_draw_char(uint32_t x, uint32_t y, uint32_t ch,
                              uint32_t scale, uint32_t fg, uint32_t bg) {
    if (!g_hw.fb_base || scale == 0) return lean_box(0);
    uint8_t idx = (ch >= 32u && ch <= 126u) ? (uint8_t)(ch - 32u) : 0u;
    for (uint32_t row = 0; row < 8u; row++) {
        uint8_t bits = font8x8[idx][row];
        for (uint32_t col = 0; col < 8u; col++) {
            uint32_t color = (bits & (0x80u >> col)) ? fg : bg;
            for (uint32_t sy = 0; sy < scale; sy++) {
                uint32_t py = y + row * scale + sy;
                if (py >= g_hw.fb_height) continue;
                volatile uint32_t * dst = (volatile uint32_t *)(uintptr_t)(
                    g_hw.fb_base + (uint64_t)py * g_hw.fb_stride);
                for (uint32_t sx = 0; sx < scale; sx++) {
                    uint32_t px = x + col * scale + sx;
                    if (px < g_hw.fb_width) dst[px] = color;
                }
            }
        }
    }
    return lean_box(0);
}
```

> **Note**: On QEMU (`g_hw.fb_base == 0`), both externs are clean no-ops, so `silo_ui_*` can be called safely in QEMU pre-flight tests too.

---

## 2. Exported C Prototypes (`SiloPhoneUi.lean`)

Add these `extern` declarations to `pixel_main.c`:

```c
/* Pure-Lean 4 Phone Dialer & Touch-Test UI (drivers/ui/SiloPhoneUi.lean) */
extern uint32_t silo_ui_hit_test(uint32_t x, uint32_t y);

extern uint64_t silo_ui_dial_append_buf(uint64_t buf, uint32_t len, uint32_t key);
extern uint32_t silo_ui_dial_append_len(uint32_t len, uint32_t key);
extern uint64_t silo_ui_dial_backspace_buf(uint64_t buf, uint32_t len);
extern uint32_t silo_ui_dial_backspace_len(uint32_t len);
extern uint64_t silo_ui_dial_clear_buf(uint64_t buf);
extern uint32_t silo_ui_dial_clear_len(uint32_t len);
extern uint32_t silo_ui_dial_get_digit(uint64_t buf, uint32_t len, uint32_t idx);

/* Single-word packed state convenience API: [63:60]=len (0..15), [59:0]=15×4-bit BCD digits */
extern uint64_t silo_ui_dial_state_buf(uint64_t state);
extern uint32_t silo_ui_dial_state_len(uint64_t state);
extern uint64_t silo_ui_dial_step(uint64_t state, uint32_t key);

/* Framebuffer renderers (all draw strictly at y >= 170) */
extern lean_obj_res silo_ui_draw_dialer(uint32_t batteryPct, uint32_t flags,
                                        uint64_t dialBuf, uint32_t dialLen,
                                        uint32_t pressedKey,
                                        uint32_t touchX, uint32_t touchY);
extern lean_obj_res silo_ui_draw_key(uint32_t keyCode, uint32_t pressed);
extern lean_obj_res silo_ui_draw_crosshair(uint32_t touchX, uint32_t touchY);
```

### Key Codes (`0..15`, miss = `0xFF`)

| Key Code | Button | Grid Position (`1344 × 2992`) |
|---|---|---|
| `1`, `2`, `3` | `1`, `2 (ABC)`, `3 (DEF)` | Row 0: `y = 720..1032`, cols `64`, `484`, `904` (`376 × 312`) |
| `4`, `5`, `6` | `4 (GHI)`, `5 (JKL)`, `6 (MNO)` | Row 1: `y = 1072..1384`, cols `64`, `484`, `904` (`376 × 312`) |
| `7`, `8`, `9` | `7 (PQRS)`, `8 (TUV)`, `9 (WXYZ)` | Row 2: `y = 1424..1736`, cols `64`, `484`, `904` (`376 × 312`) |
| `10`, `0`, `11` | `*`, `0 (+)`, `#` | Row 3: `y = 1776..2088`, cols `64`, `484`, `904` (`376 × 312`) |
| `12`, `13` | `CALL`, `DEL` | Action Row 0: `y = 2152..2412`, cols `64`, `694` (`586 × 260`) |
| `14`, `15` | `VAULT`, `FASTBOOT` | Action Row 1: `y = 2456..2716`, cols `64`, `694` (`586 × 260`) |
| `0xFF` | Miss / none | Punch-hole (`y < 170`), status bar, dial card, or gaps |

### Status `flags` Bitmask for `silo_ui_draw_dialer`

| Bit | Mask | Meaning |
|---|---|---|
| 0 | `0x01` | `VAULT:OK` (emerald) if set, `VAULT:LK` (amber) if clear |
| 1 | `0x02` | `UFS:OK` (emerald) if set, `UFS:--` (muted) if clear |
| 2 | `0x04` | `TCH:ON` (cyan) if set, `TCH:--` (amber) if clear |
| 3 | `0x08` | `DIALING [EL2 SECURE]` active highlight on dial display |
| 4 | `0x10` | Touch active — shows live `TOUCH X:XXXX Y:YYYY KEY:XX` + cyan/emerald crosshair |

`batteryPct`: `0..100` renders `BAT: XX%` with a color-coded charge bar (`>=30%` emerald, `15..29%` amber, `<15%` red); pass `0xFF` (or any `> 100`) if the fuel gauge read failed (`BAT: --%`).

---

## 3. `build_pixel.sh` Additions

1. Step 1 (Lean → C):
   ```bash
   "$LEAN_SECRET" -c build/SiloPhoneUi.c drivers/ui/SiloPhoneUi.lean
   ```
2. Step 3 (C → AArch64 `.o` + link):
   ```bash
   "$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloPhoneUi.o build/SiloPhoneUi.c
   ```
   and include `build/SiloPhoneUi.o` in the `$LD` command line.

---

## 4. Recommended Integration Hook in `pixel_main.c`

In the live post-boot loop (or toggled via Volume Up between console telemetry and interactive Phone UI):

```c
uint64_t dial_state = 0;       /* packed [63:60]=len, [59:0]=15 BCD digits */
uint32_t ui_flags = 0x01u;     /* bit0=vault unlocked (after 5/5 CT verify) */
if ((ufs_st >> 32) & 1u) ui_flags |= 0x02u; /* UFS HCE=1 */
if (touch_p == 1 || touch_p == 2) ui_flags |= 0x04u;
uint32_t bat_pct = 0xFFu;
uint32_t prev_pressed = 0xFFu;
uint32_t last_tx = 0, last_ty = 0;
int need_redraw = 1;

/* On touch poll result `touch`: */
if (touch >> 32) {
    last_tx = (uint32_t)(touch & 0xFFFFu);
    last_ty = (uint32_t)((touch >> 16) & 0xFFFFu);
    uint32_t key = silo_ui_hit_test(last_tx, last_ty);
    ui_flags |= 0x10u; /* show crosshair + live coordinates */
    if (key != prev_pressed && key != 0xFFu) {
        if (key <= 11u || key == 13u) {
            ui_flags &= ~0x08u; /* clear calling banner on edit */
            dial_state = silo_ui_dial_step(dial_state, key);
        } else if (key == 12u) {
            /* CALL toggles dialing state when buffer non-empty */
            if (silo_ui_dial_state_len(dial_state) > 0) ui_flags ^= 0x08u;
        } else if (key == 14u) {
            /* VAULT toggles / re-runs @[secret] CT verify */
            uint64_t ok = silo_verify_pin(0x53494C4F5F4B4559ULL, 0x323032365F454C32ULL,
                                          0x41524D36345F5049ULL, 0x58454C5F50524F21ULL);
            if (ok) ui_flags ^= 0x01u;
        } else if (key == 15u) {
            /* FASTBOOT button -> clean RSBM/PSCI reboot */
            (void)silo_ui_draw_dialer(bat_pct, ui_flags,
                silo_ui_dial_state_buf(dial_state), silo_ui_dial_state_len(dial_state),
                15u, last_tx, last_ty);
            fb_flush();
            (void)silo_reboot_to_fastboot();
        }
    }
    prev_pressed = key;
    need_redraw = 1;
} else if (prev_pressed != 0xFFu || (ui_flags & 0x10u)) {
    prev_pressed = 0xFFu;
    ui_flags &= ~0x10u;
    need_redraw = 1;
}

/* On 1 Hz battery refresh: */
if (r_soc >> 32) {
    uint32_t pct = (uint32_t)((r_soc & 0xFFFFULL) >> 8);
    if (pct > 100u) pct = 100u;
    if (pct != bat_pct) { bat_pct = pct; need_redraw = 1; }
}

if (need_redraw) {
    (void)silo_ui_draw_dialer(bat_pct, ui_flags,
        silo_ui_dial_state_buf(dial_state), silo_ui_dial_state_len(dial_state),
        prev_pressed, last_tx, last_ty);
    fb_flush();
    need_redraw = 0;
}
```

---

## 5. Verification Summary

- **Kernel `decide` proofs in `SiloPhoneUi.lean`**:
  - `all_button_centers_hit_exact_key`: `∀ k : Fin 16`, center hits exact key `k`.
  - `all_button_corners_hit_exact_key`: `∀ k : Fin 16`, top-left & bottom-right interior corners hit exact key `k`.
  - `buttons_never_overlap`: `∀ i j : Fin 16, i ≠ j`, rectangles never overlap.
  - `all_buttons_in_safe_oled_bounds`: `∀ k : Fin 16`, `y >= 170`, `x + w <= 1344`, `y + h <= 2992`.
  - `punch_hole_and_gaps_miss`: punch-hole camera region and inter-button gaps return `0xFF`.
  - `dial_append_911`, `dial_preserves_leading_zeros`, `dial_star_hash_and_backspace`, `dial_underflow_and_overflow_safe`.
- **Freestanding AArch64 build check**: `lean -c` + `clang --target=aarch64-unknown-none-elf -ffreestanding -I include` passed with **0 errors**, **0 `Nat`/`Int`/`String` symbols**, and **0 runtime heap allocations**.
- **Exhaustive runtime check**: Verified all 4,021,248 pixels of `1344 × 2992` in `silo_ui_hit_test` and every `el2_fb_fill_rect`/`el2_fb_draw_char` call across idle/calling/full-15-digit/corner-touch/punch-hole states (`0` allocations, `0` out-of-bounds or `y < 170` writes).
