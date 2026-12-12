# SiloShell & SiloKeyboard — Unified Phone Shell Integration Guide

Pure-Lean 4, zero-allocation persistent Phone Shell (`drivers/ui/SiloShell.lean`) + on-screen touch QWERTY/Symbol Keyboard (`drivers/ui/SiloKeyboard.lean`) for Google Pixel 9 Pro XL (`1344 × 2992`, 32-bit `ARGB8888`, strictly `y >= 170`).

- **Backward compatibility**: `drivers/ui/SiloPhoneUi.lean` is completely untouched.
- **Zero new C externs / zero `lean.h` changes**: Both modules reuse `el2_fb_fill_rect` and `el2_fb_draw_char` already implemented in `pixel_main.c`.
- **Compiler verified**: `lean -c` + freestanding AArch64 `clang -I include -Werror=implicit-function-declaration` (**0 errors**, **0 `Nat`/`Int`/`String` symbols**, **0 runtime heap allocations**).

---

## 1. Disjoint Vertical Screen Map (`1344 × 2992` OLED)

| Y Band | Height | Owner | Dirty-Rect Redraw API |
|---|---:|---|---|
| `0 .. 169` | 170 px | Punch-hole camera safe zone | **Untouched** |
| `170 .. 268` | 98 px | **Persistent Top Status Bar** (`SILO OS`, `VLT`, `UFS`, `USB`, `NET`, `MSG`, `UP`, `BAT%`) | `silo_shell_draw_status_bar(...)` |
| `276 .. 2732` | 2456 px | **App Content Canvas** (`PHONE`, `BEEPER`, `CAM`, `VAULT`, `SYS`) | `silo_shell_draw_app_bg()` + active app |
| `1860 .. 2716` | 856 px | **QWERTY / Symbol Keyboard** (inside app canvas, e.g., Beeper Compose) | `silo_kbd_draw(...)` / `silo_kbd_draw_key(...)` |
| `2740 .. 2956` | 216 px | **Persistent 5-App Bottom Dock** (`PHONE \| BEEPER \| CAM \| VAULT \| SYS`) | `silo_shell_draw_dock(...)` |

---

## 2. Exported C Prototypes (`pixel_main.c`)

```c
/* Unified Phone Shell (drivers/ui/SiloShell.lean) */
extern uint32_t silo_shell_dock_hit_test(uint32_t x, uint32_t y);
extern lean_obj_res silo_shell_draw_status_bar(uint32_t batteryPct, uint32_t flags,
                                               uint32_t unreadCount, uint32_t uptimeSec);
extern lean_obj_res silo_shell_draw_dock(uint32_t activeApp, uint32_t pressedApp,
                                         uint32_t unreadCount);
extern lean_obj_res silo_shell_draw_chrome(uint32_t activeApp, uint32_t pressedApp,
                                           uint32_t batteryPct, uint32_t flags,
                                           uint32_t unreadCount, uint32_t uptimeSec);
extern lean_obj_res silo_shell_draw_app_bg(void);

/* On-Screen Touch QWERTY + Symbol Keyboard (drivers/ui/SiloKeyboard.lean) */
extern uint32_t silo_kbd_hit_test(uint32_t x, uint32_t y, uint32_t mode);
extern uint64_t silo_kbd_key_bounds(uint32_t code, uint32_t mode);
extern lean_obj_res silo_kbd_draw_key(uint32_t code, uint32_t mode, uint32_t pressed);
extern lean_obj_res silo_kbd_draw(uint32_t mode, uint32_t pressedCode);
```

### App IDs (`silo_shell_dock_hit_test` / `activeApp`)

| ID | Dock Button | App Screen (`y = 276..2732`) |
|---:|---|---|
| `0` | `PHONE` | Phone Dialer (`SiloPhoneUi`) |
| `1` | `BEEPER` | Beeper Inbox + Quick-Reply / QWERTY Compose (`SiloBeeper` + `SiloKeyboard`) |
| `2` | `CAM` | Camera Viewfinder (`SiloCamera`) |
| `3` | `VAULT` | PIN Unlock + UFS BLAKE3 (`SiloVault`) |
| `4` | `SYS` | Diagnostic Console + Net/Hardware status (`SiloNet` / probes) |
| `0xFF` | Miss | Outside dock |

### Status Bar `flags` Bitmask

| Bit | Mask | Badge |
|---:|---|---|
| 0 | `0x01` | `VLT:OK` (emerald) vs `VLT:LK` (amber) |
| 1 | `0x02` | `UFS:OK` (emerald) vs `UFS:--` (muted) |
| 2 | `0x04` | `USB:OK` (cyan) vs `USB:--` (muted) |
| 3 | `0x08` | `NET:OK` (cyan) vs `NET:--` (muted) |

### Keyboard Return Codes (`silo_kbd_hit_test(x, y, mode)`)

- `mode == 0` (Alpha QWERTY): `'A'..'Z'` (`0x41..0x5A`), `' '` (`0x20`), `'.'` (`0x2E`), `0x08` (`DEL`), `0x0D` (`SEND`), `0x0F` (`123` mode toggle), `0xFF` (miss).
- `mode != 0` (Numeric / Symbol): `'0'..'9'` (`0x30..0x39`), `'@'`, `'#'`, `'-'`, `'/'`, `':'`, `';'`, `'('`, `')'`, `'&'`, `'*'`, `'+'`, `'!'`, `'?'`, `'$'`, `'_'`, `'\''`, `' '` (`0x20`), `','` (`0x2C`), `0x08` (`DEL`), `0x0D` (`SEND`), `0x0F` (`ABC` mode toggle), `0xFF` (miss).

---

## 3. `build_pixel.sh` Additions

```bash
"$LEAN_UNIFIED" -c build/SiloShell.c drivers/ui/SiloShell.lean
"$LEAN_UNIFIED" -c build/SiloKeyboard.c drivers/ui/SiloKeyboard.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloShell.o build/SiloShell.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloKeyboard.o build/SiloKeyboard.c
# Add build/SiloShell.o build/SiloKeyboard.o to the final $LD link command
```

---

## 4. Tear-Free Dirty-Rect Flush Helper + App Switcher & QWERTY Compose Loop

Cleaning only the modified framebuffer scanlines before DECON0 trigger makes single-key taps and 1 Hz status-bar updates instantaneous and flash-free:

```c
static void fb_flush_rows(uint32_t y0, uint32_t h) {
    if (!g_hw.fb_base || y0 >= g_hw.fb_height || h == 0) return;
    if (y0 + h > g_hw.fb_height) h = g_hw.fb_height - y0;
    uint64_t start = g_hw.fb_base + (uint64_t)y0 * g_hw.fb_stride;
    uint64_t bytes = (uint64_t)h * g_hw.fb_stride;
    el2_dcache_clean_range(start, bytes);
    /* Trigger DECON0 shadow register update (same as fb_flush() without full 16 MiB clean) */
    decon_trigger_update();
}
```

### Unified Touch Dispatch (Dock + Active App + QWERTY Compose + `CS40L26A` Tactile Clicks)

```c
static uint32_t g_active_app = 4;     /* 0=PHONE, 1=BEEPER, 2=CAM, 3=VAULT, 4=SYS */
static uint32_t g_prev_dock  = 0xFFu;
static uint32_t g_kbd_open   = 0;     /* 1 when composing a Beeper message */
static uint32_t g_kbd_mode   = 0;     /* 0=Alpha QWERTY, 1=123/Symbols */
static uint32_t g_prev_key   = 0xFFu;
static char     g_compose[48];
static uint32_t g_compose_len = 0;

/* 1. Dock touch handling (always active across all 5 apps!) */
if (touch >> 32) {
    uint32_t tx = (uint32_t)(touch & 0xFFFFu);
    uint32_t ty = (uint32_t)((touch >> 16) & 0xFFFFu);
    uint32_t d  = silo_shell_dock_hit_test(tx, ty);

    if (d != 0xFFu) {
        if (d != g_prev_dock) {
            g_prev_dock = d;
            if (!g_hw.is_qemu_virt) (void)silo_haptics_click();
            if (d != g_active_app) {
                g_active_app = d;
                g_kbd_open = 0;
                g_prev_key = 0xFFu;
                (void)silo_shell_draw_app_bg();        /* clears ONLY y=276..2732 */
                render_active_app(g_active_app);       /* PHONE/BEEPER/CAM/VAULT/SYS */
                (void)silo_shell_draw_dock(g_active_app, d, g_unread);
                fb_flush();
            } else {
                (void)silo_shell_draw_dock(g_active_app, d, g_unread);
                fb_flush_rows(2740, 216);              /* dock dirty-rect only! */
            }
        }
    } else if (g_active_app == 1 && g_kbd_open) {
        /* 2. Dirty-rect QWERTY keyboard tap handling (ZERO full-screen flash!) */
        uint32_t k = silo_kbd_hit_test(tx, ty, g_kbd_mode);
        if (k != g_prev_key) {
            /* Unhighlight previous key ONLY */
            if (g_prev_key != 0xFFu) {
                uint64_t b = silo_kbd_key_bounds(g_prev_key, g_kbd_mode);
                (void)silo_kbd_draw_key(g_prev_key, g_kbd_mode, 0);
                if (b) fb_flush_rows((uint32_t)((b >> 32) & 0xFFFFu), (uint32_t)(b & 0xFFFFu));
            }
            g_prev_key = k;
            if (k != 0xFFu) {
                if (!g_hw.is_qemu_virt) (void)silo_haptics_click();
                if (k == 0x0Fu) {
                    /* Toggle Alpha <-> 123/Symbols page */
                    g_kbd_mode ^= 1u;
                    (void)silo_kbd_draw(g_kbd_mode, 0xFFu);
                    fb_flush_rows(1860, 856);
                } else if (k == 0x08u) {
                    /* DEL */
                    if (g_compose_len > 0) g_compose_len--;
                    (void)silo_kbd_draw_key(k, g_kbd_mode, 1);
                    redraw_compose_input_bar(g_compose, g_compose_len);
                    fb_flush_rows(1740, 976);
                } else if (k == 0x0Du) {
                    /* SEND composed text over SBP1 / EP1 IN! */
                    (void)silo_kbd_draw_key(k, g_kbd_mode, 1);
                    send_beeper_composed_reply(g_compose, g_compose_len);
                    g_compose_len = 0;
                    redraw_compose_input_bar(g_compose, g_compose_len);
                    fb_flush_rows(1740, 976);
                } else if (k >= 0x20u && k <= 0x7Eu) {
                    /* Printable ASCII */
                    if (g_compose_len < sizeof(g_compose) - 1) {
                        g_compose[g_compose_len++] = (char)k;
                    }
                    uint64_t b = silo_kbd_key_bounds(k, g_kbd_mode);
                    (void)silo_kbd_draw_key(k, g_kbd_mode, 1);
                    redraw_compose_input_bar(g_compose, g_compose_len);
                    if (b) fb_flush_rows((uint32_t)((b >> 32) & 0xFFFFu), (uint32_t)(b & 0xFFFFu));
                    fb_flush_rows(1740, 112); /* compose text bar only */
                }
            }
        }
    }
} else {
    /* Finger lift: unhighlight pressed dock button or pressed key ONLY */
    if (g_prev_dock != 0xFFu) {
        g_prev_dock = 0xFFu;
        (void)silo_shell_draw_dock(g_active_app, 0xFFu, g_unread);
        fb_flush_rows(2740, 216);
    }
    if (g_prev_key != 0xFFu) {
        uint64_t b = silo_kbd_key_bounds(g_prev_key, g_kbd_mode);
        (void)silo_kbd_draw_key(g_prev_key, g_kbd_mode, 0);
        g_prev_key = 0xFFu;
        if (b) fb_flush_rows((uint32_t)((b >> 32) & 0xFFFFu), (uint32_t)(b & 0xFFFFu));
    }
}

/* 3. 1 Hz Status Bar Dirty-Rect Refresh (NEVER touches app canvas or dock!) */
(void)silo_shell_draw_status_bar(bat_pct, shell_flags, g_unread, (uint32_t)sec);
fb_flush_rows(170, 98);
```

---

## 5. Verification Summary

- **`SiloShell.lean` kernel `decide` proofs**:
  - `all_dock_centers_hit_exact_app` (`∀ a : Fin 5`)
  - `all_dock_corners_hit_exact_app` (`∀ a : Fin 5`)
  - `dock_buttons_never_overlap` (`∀ i j : Fin 5, i ≠ j`)
  - `all_dock_buttons_in_safe_bounds` (`x + w <= 1344`, `y >= 2740`, `y + h < 2992`)
  - `status_app_and_gaps_miss_dock`
- **`SiloKeyboard.lean` kernel `decide` proofs**:
  - `kbd_keys_never_overlap` (`∀ i j : Fin 31, i ≠ j` — all 930 ordered pairs)
  - `kbd_all_keys_in_safe_bounds` (`∀ k : Fin 31`, `x + w <= 1344`, `y >= 1860`, `y + h <= 2730`)
  - `kbd_all_centers_hit_exact_alpha` & `kbd_all_centers_hit_exact_sym` (`∀ k : Fin 31`)
  - `kbd_code_to_index_roundtrip_alpha` & `kbd_code_to_index_roundtrip_sym` (bijective key-code inversion for dirty-rect redraw!)
  - `kbd_outside_and_gaps_miss`
- **Build & 4M-pixel runtime verification**: Both compile cleanly with `lean4-secret-handles` + freestanding AArch64 `clang -Werror=implicit-function-declaration` (**0 errors**, **0 `Nat`/`Int`/`String` symbols**, **0 runtime heap allocations**). Exhaustive 4,021,248-pixel host test confirmed strict dirty-rect isolation across chrome, app canvas, keyboard, and single-key highlight redraws.
