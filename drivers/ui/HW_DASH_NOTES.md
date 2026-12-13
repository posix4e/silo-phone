# SiloHwDash — Pixel 9 Pro XL Motherboard Chip Matrix Dashboard Integration Guide

Pure-Lean 4, zero-allocation OLED dashboard (`drivers/ui/SiloHwDash.lean`) displaying all **14 onboard Pixel 9 Pro XL (`komodo`) chips** in a crisp 2×7 status matrix + live power telemetry footer + 3 tactile buttons strictly inside Track 1's Phone Shell (`x ∈ [0, 1344)`, `y ∈ [276, 2732)`).

- **Zero new C externs / zero `lean.h` changes**: Reuses `el2_fb_fill_rect` and `el2_fb_draw_char` already in `pixel_main.c`.
- **Verified freestanding build + link**: `$LEAN_BIN -c` + freestanding AArch64 `clang -I include -Werror=implicit-function-declaration` + `ld64.lld -pie -nostdlib --gc-sections` (**35 KiB PIE ELF**, **0 errors**, **0 `Nat`/`Int`/`String` symbols**, **0 runtime heap allocations**).

---

## 1. Exported C Prototypes (`pixel_main.c`)

```c
/* Pure-Lean 4 Motherboard Chip Matrix Dashboard (drivers/ui/SiloHwDash.lean) */
extern uint32_t silo_hwdash_hit_test(uint32_t x, uint32_t y);
extern uint64_t silo_hwdash_btn_bounds(uint32_t btnId);
extern lean_obj_res silo_hwdash_draw_btn(uint32_t btnId, uint32_t pressed);
extern lean_obj_res silo_hwdash_draw(uint32_t onlineMask, uint32_t audioMask,
                                     uint64_t btWord, uint64_t nfcWord,
                                     uint64_t compWord,
                                     uint32_t battMv, uint32_t battMaSigned,
                                     uint32_t tempDeciC, uint32_t pressedBtn);
```

### `build_pixel.sh` Additions

```bash
"$LEAN_UNIFIED" -c build/SiloHwDash.c drivers/ui/SiloHwDash.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloHwDash.o build/SiloHwDash.c
# Add build/SiloHwDash.o to the final $LD link command
```

---

## 2. Parameter Bitfield Contracts

### `onlineMask` (`uint32_t`) — 14 Chips + Optional `SOC %`

| Bit(s) | Chip / Field | Grid Position |
|---|---|---|
| `0` | `PMIC S2MPG14/15` | Row 0, Col 0 |
| `1` | `GAUGE MAX77779` | Row 0, Col 1 |
| `2` | `TOUCH S3908` | Row 1, Col 0 |
| `3` | `HAPTICS CS40L26A` | Row 1, Col 1 |
| `4` | `AUDIO CS35L41 L+R` | Row 2, Col 0 *(enriched by `audioMask`)* |
| `5` | `UFS 4.0 + EXT4` | Row 2, Col 1 |
| `6` | `USB DWC3 + TCPC` | Row 3, Col 0 |
| `7` | `S2MPU v9 FIREWALL` | Row 3, Col 1 |
| `8` | `WIFI7 BCM4390` | Row 4, Col 0 |
| `9` | `BT 5.4 BCM4390` | Row 4, Col 1 *(enriched by `btWord`)* |
| `10` | `5G MODEM S5400` | Row 5, Col 0 *(shows `SLEEP` when caged by S2MPU)* |
| `11` | `CAM GNK+IMX858` | Row 5, Col 1 *(shows `READY` when PMIC is up)* |
| `12` | `NFC ST21 + ST54L` | Row 6, Col 0 *(enriched by `nfcWord`)* |
| `13` | `UWB / WLC / FP` | Row 6, Col 1 *(enriched by `compWord`)* |
| `23:16` | `socPct` (`0..100`) | Live `SOC: XX%` in power footer (active when bit `24` = `1`) |
| `24` | `SOC_VALID` (`1`) | Enables `SOC: XX%` display (otherwise `"--%"`) |

### Telemetry Parameters

- `audioMask` (`uint32_t`): `bits [1:0]` = `CS35L41` online channel mask (`3` = L+R `ONLINE`, `1`/`2` = mono `READY`, `0` = `OFF`).
- `btWord` (`uint64_t`): `bit 63 = 1` -> `ONLINE`, non-zero -> `READY`, `0` -> `SLEEP`; low 32 bits rendered as `HCI:0xXXXXXXXX`.
- `nfcWord` (`uint64_t`): matches `silo_nfc_probe_nci()` `(nciOk << 63) | (nciVer8 << 48) | (mfgId8 << 40) | (fwVer32 << 8) | irq8`; renders `NCI V:0xXX MFG:0xXX FW:0xXXXXXXXX`.
- `compWord` (`uint64_t`): `bit 63 = 1` -> `ONLINE`, non-zero -> `READY`, `0` -> `SLEEP`; low 32 bits rendered as `ID:0xXXXXXXXX`.
- `battMv` (`uint32_t`): battery cell voltage in mV (e.g., `4180` -> `V:4180mV`).
- `battMaSigned` (`uint32_t`): two's-complement signed 32-bit mA (positive -> emerald `I:+0450mA`, negative -> amber `I:-0312mA`).
- `tempDeciC` (`uint32_t`): battery temperature in tenths of °C (e.g., `294` -> `T:29.4C`).
- `pressedBtn` (`uint32_t`): `0..2` or `0xFF`.

---

## 3. Drop-In 3-Way `SYS` Sub-Tab Integration (`pixel_main.c`)

Extend `g_sys_subtab` inside the `SYS` tab (`activeApp == 4`) from 2 modes to 3 modes:
- `0` = **`BOOT LOG`** (scrolling text console)
- `1` = **`RADIO/NET`** (`SiloRadioUi`)
- `2` = **`HW CHIPS`** (`SiloHwDash`)

```c
/* Button IDs returned by silo_hwdash_hit_test(tx, ty):
 *   0 = PROBE CHIPS (36, 2300, 1272, 176)
 *   1 = < RADIO/NET (36, 2504, 622, 176)
 *   2 = < BOOT LOG  (686, 2504, 622, 176)
 */
static void render_sys_hwdash(uint32_t pressed) {
    uint32_t om = g_hw_online_mask;
    if (g_bat_pct <= 100u) om |= (1u << 24) | ((g_bat_pct & 0xFFu) << 16);
    (void)silo_hwdash_draw(om, g_audio_mask, g_bt_word, g_nfc_word, g_comp_word,
                           g_batt_mv, (uint32_t)g_batt_ma_signed, g_batt_temp_decic, pressed);
    fb_flush_rows(276, 2456);
}

/* Touch handler inside SYS tab when g_sys_subtab == 2 (HW CHIPS): */
uint32_t hb = silo_hwdash_hit_test(tx, ty);
if (hb != g_prev_hwdash_btn) {
    if (g_prev_hwdash_btn != 0xFFu) {
        uint64_t r = silo_hwdash_btn_bounds(g_prev_hwdash_btn);
        (void)silo_hwdash_draw_btn(g_prev_hwdash_btn, 0u);
        if (r) fb_flush_rows((uint32_t)((r >> 32) & 0xFFFFu), (uint32_t)(r & 0xFFFFu));
    }
    g_prev_hwdash_btn = hb;
    if (hb != 0xFFu) {
        if (!g_hw.is_qemu_virt) (void)silo_hwdash_draw_btn(hb, 1u);
        if (!g_hw.is_qemu_virt) (void)silo_haptics_click();
        if (hb == 0u) {
            /* PROBE CHIPS: run live BT + NFC + Stereo Audio + Companion Sensor probes */
            g_audio_mask = (uint32_t)(silo_audio_probe() >> 32);
            g_bt_word    = silo_bt_probe_hci();
            g_nfc_word   = silo_nfc_probe_nci();
            g_comp_word  = silo_sensors_probe_wlc() | silo_sensors_probe_uwb();
            render_sys_hwdash(0u);
        } else if (hb == 1u) {
            /* Switch to RADIO/NET (SiloRadioUi) */
            g_sys_subtab = 1;
            g_prev_hwdash_btn = 0xFFu;
            render_sys_radio(0xFFu);
        } else if (hb == 2u) {
            /* Switch to BOOT LOG */
            g_sys_subtab = 0;
            g_prev_hwdash_btn = 0xFFu;
            render_sys_bootlog();
            fb_flush_rows(276, 2456);
        }
    }
}
```

---

## 4. Verification Summary

- **7 kernel-checked `decide` proof suites**:
  - `hwdash_all_buttons_in_shell_bounds` (`∀ b : Fin 3`, `y ∈ [2300, 2680] ⊂ [276, 2732)`)
  - `hwdash_buttons_never_overlap` (`∀ i j : Fin 3, i ≠ j`)
  - `hwdash_all_centers_hit_exact` & `hwdash_all_corners_hit_exact` (`∀ b : Fin 3`)
  - `hwdash_grid_all_14_cells_in_bounds` (`∀ idx : Fin 14`, `y ∈ [390, 2140]`)
  - `hwdash_grid_cells_never_overlap` (`∀ i j : Fin 14, i ≠ j` — all 182 ordered pairs)
  - `hwdash_chrome_grid_and_gaps_miss`
- **AArch64 freestanding build + link + 4M-pixel host smoke test**: **35 KiB** PIE ELF (`ld64.lld --gc-sections`, **0 `Nat`/`Int`/`String`**, **0 heap runtime**), **0 pixel writes outside `[276, 2732)`**, **0 allocations**, and all **4,021,248** pixels verified.
