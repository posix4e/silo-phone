# SiloSettingsUi — Sub-Page Settings & Security UI Integration Spec

Pure-Lean 4, zero-allocation OLED Settings UI (`drivers/ui/SiloSettingsUi.lean`) covering **Page 0 (Simple Settings Home)** and **Page 4 (Security & Developer Sub-Page)** strictly inside the Phone Shell canvas (`x ∈ [0, 1344)`, `y ∈ [276, 2732)`). Top status bar (`170..268`) and 5-app bottom dock (`2740..2956`) are never touched.

- **Zero new C externs / zero `lean.h` changes**: Reuses existing `el2_fb_fill_rect` and `el2_fb_draw_char` from `pixel_main.c` (note: `pixel_main.c` does not export `el2_fb_draw_str_scaled`; strings use the same `pack8`/`drawPacked` pattern as `SiloShell.lean`, `SiloRadioUi.lean`, `SiloHwDash.lean`, and `SiloVault.lean`).
- **Offline verified (`/tmp/silo_settings/`)**: `lean4-stack-v4 -c` + freestanding AArch64 `clang -Os -Werror=implicit-function-declaration` + `build/ld.lld -pie -nostdlib --no-dynamic-linker --gc-sections` -> **30 KiB PIE ELF**, **0 undefined symbols**, **0 Lean runtime / `Nat` / `Int` / `String` / heap / mul / div symbols**.

---

## 1. Exported C Prototypes (`pixel_main.c`)

```c
/* Pure-Lean 4 Sub-Page Settings UI (drivers/ui/SiloSettingsUi.lean) */
extern uint32_t silo_settings_hit_test(uint32_t page, uint32_t x, uint32_t y);
extern uint64_t silo_settings_btn_bounds(uint32_t page, uint32_t btnId);
extern uint32_t silo_settings_is_btn_enabled(uint32_t page, uint32_t btnId, uint32_t stateFlags);
extern lean_obj_res silo_settings_draw_home(uint32_t stateFlags, uint32_t pressedBtn);
extern lean_obj_res silo_settings_draw_sec_dev(uint32_t stateFlags,
                                               uint32_t s2mpuStates,
                                               uint32_t canaryChecks,
                                               uint32_t textChecks,
                                               uint32_t tripCount,
                                               uint32_t tripCode,
                                               uint32_t pressedBtn);
```

### `build_pixel.sh` Additions

```bash
compile_lean SiloSettingsUi drivers/ui/SiloSettingsUi.lean
# Add build/SiloSettingsUi.o to the final $LD link command.
```

---

## 2. Parameter Contracts

### `stateFlags` (`uint32_t`, shared across Page 0 and Page 4)

| Bit | Mask | Name | UI Effect |
|---:|---|---|---|
| `0` | `0x01` | `flagAirplaneOn` | Airplane Mode ON (electrical radio/BT/cam power-off). Dims/disables Wi-Fi (`1`) & Cellular (`2`) on Page 0 and shows `AIR` badges on rows `4`/`5`. **Independent from Lockdown.** |
| `1` | `0x02` | `flagWifiOn` | Wi-Fi enabled (ignored/shown disabled when bit `0` is set). |
| `2` | `0x04` | `flagCellularOn` | Cellular enabled (ignored/shown disabled when bit `0` is set). |
| `3` | `0x08` | `flagLockdownOn` | Lockdown (Shield) ON — continuous S2MPU + random canaries + `.text` integrity + auto-isolate even while radios are ON. **Independent from Airplane Mode.** |
| `4` | `0x10` | `flagShieldTripped` | Red `SHIELD: TRIPPED!` alert banner (highest priority over `LOCKDOWN OK` and `STANDARD`). |
| `5` | `0x20` | `flagDevModeOn` | Developer USB Trap-and-Dump enabled. Unlocks `TRIPWIRE SELF-TEST` button (`page=4, btnId=3`). |
| `6` | `0x40` | `flagVaultUnlocked` | Optional badge on Page 0 row `6` (`OPEN` emerald vs `LOCK` muted). |

Banner priority:
- `flagShieldTripped != 0` -> red `SHIELD: TRIPPED!` (`ALERT`)
- else `flagLockdownOn != 0` -> emerald `SHIELD: LOCKDOWN OK` (`ARMED`)
- else -> cyan `SHIELD: STANDARD` (`STD`)

### `s2mpuStates` (`uint32_t`, Page 4 live 5-S2MPU domain pills)

2 bits per domain (`0`=`OFF` slate, `1`=`DENY` red, `2`=`CAGE` cyan, `3`=`OPEN` amber):

| Bits | Pill | Domain | Hardware Ref |
|---|---|---|---|
| `[1:0]` | `MODEM` | `HSI1` | `s2mpu_s0_hsi1` (`0x12090000`) |
| `[3:2]` | `WIFI` | `HSI2` | Wi-Fi PCIe1 S2MPU |
| `[5:4]` | `CAM` | `ISPF` | `s2mpu_s0_ispfe` (`0x1C140000`) |
| `[7:6]` | `USB` | `HSI0` | USB / HSI0 S2MPU |
| `[9:8]` | `DISP` | `DPU0` | `s2mpu_s0_dpuf0` (`0x19870000`) — **do NOT `deny_all` while OLED is live** |

### Integrity Counters (Page 4)

- `canaryChecks`: 8-digit decimal (`00000000..99999999`, clamped above `99999999`).
- `textChecks`: 8-digit decimal (`00000000..99999999`, clamped above `99999999`).
- `tripCount`: 4-digit decimal (`0000..9999`, clamped above `9999`).
- `tripCode`: 32-bit hex rendered as `0xXXXXXXXX` (emerald when `0`, red when non-zero).

---

## 3. Control IDs & Bounds

### Page `0` — Simple Settings Home (`silo_settings_hit_test(0, x, y)`)

| `btnId` | Control | Bounds `(x, y, w, h)` | Action / Enable Rule |
|---:|---|---|---|
| `0` | `AIRPLANE MODE` toggle | `(36, 612, 1272, 264)` | Always enabled; cuts/restores radio/BT/cam power independently of Lockdown. |
| `1` | `WI-FI` toggle | `(36, 898, 1272, 264)` | Disabled when `flagAirplaneOn != 0`; toggles Wi-Fi RF + S2MPU `DENY-ALL`. |
| `2` | `CELLULAR` toggle | `(36, 1184, 1272, 264)` | Disabled when `flagAirplaneOn != 0`; toggles Cellular RF + S2MPU `DENY-ALL`. |
| `3` | `LOCKDOWN (SHIELD)` toggle | `(36, 1470, 1272, 264)` | Always enabled; toggles continuous S2MPU + canary + `.text` shield independently of Airplane. |
| `4` | `Wi-Fi Networks >` | `(36, 1808, 1272, 198)` | Navigate to Settings Page `1`. |
| `5` | `Cellular & SIM >` | `(36, 2026, 1272, 198)` | Navigate to Settings Page `2`. |
| `6` | `Vault, Beeper & SIP >` | `(36, 2244, 1272, 198)` | Navigate to Settings Page `3`. |
| `7` | `Security & Developer >` | `(36, 2462, 1272, 198)` | Navigate to Settings Page `4`. |
| `0xFF` | Miss | — | Chrome, header, shield banner, side margins, gaps. |

### Page `4` — Security & Developer (`silo_settings_hit_test(4, x, y)`)

| `btnId` | Control | Bounds `(x, y, w, h)` | Action / Enable Rule |
|---:|---|---|---|
| `0` | `< BACK` | `(36, 294, 264, 100)` | Always enabled; return to Page `0`. |
| `1` | `LOCKDOWN (SHIELD)` toggle | `(36, 582, 1272, 256)` | Always enabled; mirrors Page 0 Lockdown toggle. |
| `2` | `DEV USB TRAP & DUMP` toggle | `(36, 1686, 1272, 280)` | Always enabled; toggles `flagDevModeOn` (gates button `3`). |
| `3` | `TRIPWIRE SELF-TEST` | `(36, 1994, 1272, 264)` | **Enabled ONLY when `flagDevModeOn != 0`**; dimmed otherwise. |
| `0xFF` | Miss | — | Header title, banner, 5 S2MPU pills, telemetry card, policy footer, gaps. |

Pages `1`, `2`, `3` return `0xFF` from `silo_settings_hit_test` so sibling sub-pages own their own hit-testing.

`silo_settings_btn_bounds(page, btnId)` returns `(x << 48) | (y << 32) | (w << 16) | h`, or `0` for invalid `(page, btnId)`.

---

## 4. Exact `pixel_main.c` Wiring Spec

```c
/* Persistent Settings UI state */
static uint32_t g_settings_page = 0u;           /* 0=Home, 1=WiFi, 2=Cell, 3=Vault/Beeper/SIP, 4=Sec&Dev */
static uint32_t g_settings_flags = 0u;          /* SILO_SET_F_* bits matching SiloSettingsUi */
static uint32_t g_settings_prev_btn = 0xFFu;

#define SILO_SET_F_AIRPLANE  (1u << 0)
#define SILO_SET_F_WIFI      (1u << 1)
#define SILO_SET_F_CELL      (1u << 2)
#define SILO_SET_F_LOCKDOWN  (1u << 3)
#define SILO_SET_F_TRIPPED   (1u << 4)
#define SILO_SET_F_DEV_USB   (1u << 5)
#define SILO_SET_F_VAULT_OPN (1u << 6)

static uint32_t settings_pack_s2mpu_states(void) {
    /* Map live S2MPU hardware modes into 2-bit codes: 0=OFF, 1=DENY, 2=CAGE, 3=OPEN.
     * Keep DISP (bits [9:8]) accurately reflecting DPU0 (never deny_all while OLED is active). */
    return ((g_s2mpu_modem_state & 3u) << 0) |
           ((g_s2mpu_wifi_state  & 3u) << 2) |
           ((g_s2mpu_cam_state   & 3u) << 4) |
           ((g_s2mpu_usb_state   & 3u) << 6) |
           ((g_s2mpu_disp_state  & 3u) << 8);
}

static void render_settings_ui(uint32_t pressed) {
    uint32_t f = g_settings_flags;
    if (g_vault_unlocked) f |= SILO_SET_F_VAULT_OPN;
    else                  f &= ~SILO_SET_F_VAULT_OPN;
    if (g_shield_tripped) f |= SILO_SET_F_TRIPPED;
    else                  f &= ~SILO_SET_F_TRIPPED;

    if (g_settings_page == 0u) {
        (void)silo_settings_draw_home(f, pressed);
    } else if (g_settings_page == 4u) {
        (void)silo_settings_draw_sec_dev(f,
                                         settings_pack_s2mpu_states(),
                                         g_shield_canary_checks,
                                         g_shield_text_checks,
                                         g_shield_trip_count,
                                         g_shield_last_trip_code,
                                         pressed);
    }
    fb_flush_rows(276u, 2456u);
}

/* Touch handler when Settings screen is active (pages 0 or 4): */
static void handle_settings_touch(uint32_t tx, uint32_t ty, int is_down) {
    if (!is_down) {
        if (g_settings_prev_btn != 0xFFu) {
            g_settings_prev_btn = 0xFFu;
            render_settings_ui(0xFFu);
        }
        return;
    }
    uint32_t btn = silo_settings_hit_test(g_settings_page, tx, ty);
    if (btn == g_settings_prev_btn) return;
    g_settings_prev_btn = btn;
    if (btn == 0xFFu) { render_settings_ui(0xFFu); return; }

    /* Respect enable gating (Wi-Fi/Cellular dimmed in Airplane; Self-Test dimmed unless Dev ON) */
    if (!silo_settings_is_btn_enabled(g_settings_page, btn, g_settings_flags)) {
        return;
    }
    if (!g_hw.is_qemu_virt) (void)silo_haptics_click();
    render_settings_ui(btn);

    if (g_settings_page == 0u) {
        switch (btn) {
        case 0u: /* AIRPLANE MODE (independent from Lockdown) */
            g_settings_flags ^= SILO_SET_F_AIRPLANE;
            if (g_settings_flags & SILO_SET_F_AIRPLANE) {
                /* Cut radio/BT/camera power + lock radio S2MPUs immediately */
                settings_apply_airplane_on();
            } else {
                settings_apply_airplane_off();
            }
            break;
        case 1u: /* WI-FI (immediate RF off + S2MPU DENY-ALL when turning OFF) */
            g_settings_flags ^= SILO_SET_F_WIFI;
            settings_apply_wifi((g_settings_flags & SILO_SET_F_WIFI) != 0u);
            break;
        case 2u: /* CELLULAR (immediate RF off + S2MPU DENY-ALL when turning OFF) */
            g_settings_flags ^= SILO_SET_F_CELL;
            settings_apply_cellular((g_settings_flags & SILO_SET_F_CELL) != 0u);
            break;
        case 3u: /* LOCKDOWN (SHIELD) (independent from Airplane) */
            g_settings_flags ^= SILO_SET_F_LOCKDOWN;
            settings_apply_lockdown((g_settings_flags & SILO_SET_F_LOCKDOWN) != 0u);
            break;
        case 4u: g_settings_page = 1u; g_settings_prev_btn = 0xFFu; break; /* Wi-Fi Networks */
        case 5u: g_settings_page = 2u; g_settings_prev_btn = 0xFFu; break; /* Cellular & SIM */
        case 6u: g_settings_page = 3u; g_settings_prev_btn = 0xFFu; break; /* Vault, Beeper & SIP */
        case 7u: g_settings_page = 4u; g_settings_prev_btn = 0xFFu; break; /* Security & Developer */
        default: break;
        }
        render_settings_ui(0xFFu);
    } else if (g_settings_page == 4u) {
        switch (btn) {
        case 0u: /* < BACK */
            g_settings_page = 0u;
            g_settings_prev_btn = 0xFFu;
            break;
        case 1u: /* LOCKDOWN (SHIELD) */
            g_settings_flags ^= SILO_SET_F_LOCKDOWN;
            settings_apply_lockdown((g_settings_flags & SILO_SET_F_LOCKDOWN) != 0u);
            break;
        case 2u: /* DEV USB TRAP & DUMP */
            g_settings_flags ^= SILO_SET_F_DEV_USB;
            settings_apply_dev_usb_trap((g_settings_flags & SILO_SET_F_DEV_USB) != 0u);
            break;
        case 3u: /* TRIPWIRE SELF-TEST (already gated by silo_settings_is_btn_enabled) */
            if (g_settings_flags & SILO_SET_F_DEV_USB) {
                shield_run_tripwire_self_test();
            }
            break;
        default: break;
        }
        render_settings_ui(0xFFu);
    }
}
```

### Important Hardware Guardrails

- **Airplane vs Lockdown independence**: toggling `SILO_SET_F_AIRPLANE` must never clear `SILO_SET_F_LOCKDOWN`, and toggling `SILO_SET_F_LOCKDOWN` must never disable `AIRPLANE`, `WI-FI`, or `CELLULAR`.
- **Tripwire Self-Test**: keep gated behind `SILO_SET_F_DEV_USB` both in UI (`silo_settings_is_btn_enabled(4, 3, flags)`) and inside `shield_run_tripwire_self_test()`.
- **Display S2MPU (`DPU0`)**: never issue `silo_s2mpu_lockdown_deny_all(0x19870000ULL)` while the OLED framebuffer is scanning out.
- **Dirty-rect option**: if you want press feedback without redrawing the whole canvas, `silo_settings_btn_bounds(page, btn)` returns the exact row range `(r >> 32) & 0xFFFF` and height `r & 0xFFFF` for `fb_flush_rows()`.

---

## 5. Offline Verification Summary

- **Kernel-checked `decide` proofs (15 theorems)**:
  - `settings_state_flags_disjoint` (all 21 pairs of bits `0..6`)
  - `settings_p0_all_buttons_in_shell_bounds` (`∀ b : Fin 8`)
  - `settings_p0_buttons_never_overlap` (`∀ i j : Fin 8, i ≠ j`)
  - `settings_p0_all_centers_hit_exact` & `settings_p0_all_corners_hit_exact` (`∀ b : Fin 8`)
  - `settings_p4_all_buttons_in_shell_bounds` (`∀ b : Fin 4`)
  - `settings_p4_buttons_never_overlap` (`∀ i j : Fin 4, i ≠ j`)
  - `settings_p4_all_centers_hit_exact` & `settings_p4_all_corners_hit_exact` (`∀ b : Fin 4`)
  - `settings_p4_s2mpu_pills_in_bounds` (`∀ i : Fin 5`) & `settings_p4_s2mpu_pills_never_overlap` (`∀ i j : Fin 5, i ≠ j`)
  - `settings_chrome_banners_gaps_and_other_pages_miss` (status bar, dock, headers, banners, side margins, gaps, S2MPU pills, telemetry, policy footer, Pages `1..3`)
  - `settings_enable_gating_independent`, `settings_bounds_pack_exact`, `settings_s2mpu_decode_exact`
- **Freestanding AArch64 build (`/tmp/silo_settings/`)**:
  - `lean4-stack-v4 -c` -> 0 errors.
  - AArch64 `clang -Os -fno-stack-protector -fpie -mstrict-align -fdata-sections -ffunction-sections -Werror=implicit-function-declaration` -> 0 errors.
  - `build/ld.lld -pie -nostdlib --no-dynamic-linker --gc-sections` -> `test.elf` **30 KiB**, **0 undefined symbols**, **0 `lean_*` / `lean_uint64_mul` / `Nat` / `Int` / `String` / heap / division symbols**.
- **Host smoke & 4M-pixel audit (`/tmp/silo_settings/host_test`, `-Wl,-dead_strip`)**:
  - Rendered 4 Page-0 states (`STANDARD`, `AIRPLANE+LOCKDOWN`, `WIFI+CELL+LOCKDOWN+VAULT`, `TRIPPED+DEV`) and 2 Page-4 states (`PROD`, `DEV+TRIP` with `99999999`, `42`, `3`, `0xDEADBEEF`).
  - Verified every single rendered ASCII string verbatim: **0 glyph overlaps, 0 glyph OOB, 0 fillRect OOB, 0 shell-bounds violations**.
  - Verified all `4,021,248` pixels (`1344 × 2992`): `p0_hit_px=2350656`, `p4_hit_px=1044000`, `other_hits=0`, every button corner matches `silo_settings_btn_bounds` identically.
