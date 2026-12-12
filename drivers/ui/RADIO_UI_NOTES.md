# SiloRadioUi — Live Radio, Internet, Wi-Fi 7 & 5G Modem Dashboard Integration Guide

Pure-Lean 4, zero-allocation OLED dashboard (`drivers/ui/SiloRadioUi.lean`) rendering strictly inside Track 1's Phone Shell body (`x ∈ [0, 1344)`, `y ∈ [276, 2732)`), designed to live as a toggleable **`[BOOT LOG | RADIO & NET]`** sub-tab inside the `SYS` (`4`) dock tab so the 5-tab bottom dock stays unchanged.

- **Zero new C externs / zero `lean.h` changes**: Reuses `el2_fb_fill_rect` and `el2_fb_draw_char` already in `pixel_main.c`.
- **Verified freestanding build**: `lean -c` + freestanding AArch64 `clang -I include -Werror=implicit-function-declaration` + `ld64.lld -pie -nostdlib --gc-sections` (**31 KiB ELF**, **0 errors**, **0 `Nat`/`Int`/`String` symbols**, **0 runtime heap allocations**).

---

## 1. Exported C Prototypes (`pixel_main.c`)

```c
/* Pure-Lean 4 Radio & Net Dashboard (drivers/ui/SiloRadioUi.lean) */
extern uint32_t silo_radio_hit_test(uint32_t x, uint32_t y);
extern uint64_t silo_radio_btn_bounds(uint32_t btnId);
extern lean_obj_res silo_radio_draw_btn(uint32_t btnId, uint32_t pressed);
extern lean_obj_res silo_radio_draw(uint32_t netIp, uint32_t httpStatus, uint32_t netPkts,
                                    uint64_t wifiWord, uint64_t modemWord,
                                    uint32_t s2mpuMode, uint32_t pressedBtn);
```

### Parameter Encoding

| Parameter | Encoding |
|---|---|
| `netIp` (`uint32_t`) | Big-endian IPv4 (`(a << 24) \| (b << 16) \| (c << 8) \| d`, e.g. `0x5DB8D822` -> `"93.184.216.34"`). Pass `0` for `"---.---.---.---"`. |
| `httpStatus` (`uint32_t`) | 3-digit HTTP status (`200` emerald, `3xx` cyan, `4xx/5xx` amber, `0` -> `"---"`). |
| `netPkts` (`uint32_t`) | `SNT1` packet count (`0..9999`, rendered 4-digit division-free). |
| `wifiWord` (`uint64_t`) | `(stage << 56) \| (ltssm << 48) \| (phyFlags << 32) \| (did << 16) \| vid` — matches `silo_wifi_pcie1_powerup()` (`ltssm == 0x11` -> green `LINK L0`, `vid == 0x14E4` -> green Broadcom ID; bit 32 = `phyOn`). |
| `modemWord` (`uint64_t`) | `(stage << 56) \| (ltssm << 48) \| (cpActive << 32) \| (did << 16) \| vid` — matches `silo_modem_pcie0_bringup()` (`ltssm == 0x11` -> green `LINK L0`, `vid == 0x144D` -> green Samsung ID; bit 32 = `CP_ACTIVE`). |
| `s2mpuMode` (`uint32_t`) | `0` = **`LOCKED`** (red `DENY ALL`), `1` = **`CAGED 2MB`** (cyan 2 MiB DMA sandbox), `>= 2` = **`OPEN WARN`** (amber). |
| `pressedBtn` (`uint32_t`) | `0..4` to highlight active button, or `0xFF` for none. |

### Button IDs (`silo_radio_hit_test`)

| ID | Button | Geometry (`x, y, w, h`) | Recommended Action |
|---:|---|---|---|
| `0` | `FETCH WEB` | `40, 2160, 614, 252` | Trigger live Pure-Lean DNS + TCP + HTTP GET over `SNT1` (`SiloNet`) |
| `1` | `PROBE WIFI` | `690, 2160, 614, 252` | Call `silo_wifi_pcie1_powerup()` (`SiloWifiPcie`) and store into `g_wifi_word` |
| `2` | `WAKE MODEM` | `40, 2448, 614, 252` | Enable 2 MiB S2MPU cage (`silo_modem_s2mpu_cage(..., 1)`) + call `silo_modem_pcie0_bringup(1)` |
| `3` | `LOCK MODEM` | `690, 2448, 614, 252` | Call `silo_modem_s2mpu_cage(0, 0, 0)` (instant `DENY ALL`, `g_s2mpu_mode = 0`) |
| `4` | `< BOOT LOG` | `920, 294, 384, 84` | Toggle `g_sys_subtab = 0` to return to scrolling boot log inside `SYS` |
| `0xFF` | Miss | Outside buttons | Ignore |

---

## 2. `build_pixel.sh` Additions

```bash
"$LEAN_UNIFIED" -c build/SiloRadioUi.c drivers/ui/SiloRadioUi.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloRadioUi.o build/SiloRadioUi.c
# Add build/SiloRadioUi.o to the final $LD link command
```

---

## 3. Drop-In `SYS` Sub-Tab & Dirty-Rect Touch Hook (`pixel_main.c`)

Inside the `SYS` tab (`activeApp == 4`), maintain `static int g_sys_subtab = 0;` (`0 = BOOT LOG`, `1 = RADIO & NET`). Draw a matching top-right `RADIO & NET >` button at `(920, 294, 384, 84)` when on `BOOT LOG` so tapping the same top-right corner flips cleanly between `BOOT LOG` and `RADIO & NET`:

```c
/* Inside SYS tab when g_sys_subtab == 1 (RADIO & NET): */
uint32_t rb = silo_radio_hit_test(tx, ty);
if (rb != g_prev_radio_btn) {
    if (g_prev_radio_btn != 0xFFu) {
        uint64_t b = silo_radio_btn_bounds(g_prev_radio_btn);
        (void)silo_radio_draw_btn(g_prev_radio_btn, 0);
        if (b) fb_flush_rows((uint32_t)((b >> 32) & 0xFFFFu), (uint32_t)(b & 0xFFFFu));
    }
    g_prev_radio_btn = rb;
    if (rb != 0xFFu) {
        if (!g_hw.is_qemu_virt) (void)silo_haptics_click();
        uint64_t b = silo_radio_btn_bounds(rb);
        (void)silo_radio_draw_btn(rb, 1);
        if (b) fb_flush_rows((uint32_t)((b >> 32) & 0xFFFFu), (uint32_t)(b & 0xFFFFu));

        if (rb == 0u) {
            /* FETCH WEB: start Pure-Lean DNS + TCP + HTTP/1.1 GET over SNT1 */
            trigger_snt1_web_fetch();
        } else if (rb == 1u) {
            /* PROBE WIFI: opt-in BCM4390 PCIe1 bring-up */
            g_wifi_word = silo_wifi_pcie1_powerup();
        } else if (rb == 2u) {
            /* WAKE MODEM: cage S2MPU v9 to 2 MiB DMA ring, then bring up Exynos 5400 */
            (void)silo_modem_s2mpu_cage(g_modem_dma_pa, 0x200000ULL, 1u);
            g_s2mpu_mode = 1u;
            g_modem_word = silo_modem_pcie0_bringup(1u);
        } else if (rb == 3u) {
            /* LOCK MODEM: snap S2MPU v9 HSI1 back to strict DENY ALL */
            (void)silo_modem_s2mpu_cage(0ULL, 0ULL, 0u);
            g_s2mpu_mode = 0u;
        } else if (rb == 4u) {
            /* Switch back to BOOT LOG inside SYS */
            g_sys_subtab = 0;
            g_prev_radio_btn = 0xFFu;
            render_sys_bootlog();
            fb_flush_rows(276, 2456);
        }

        if (g_sys_subtab == 1) {
            (void)silo_radio_draw(g_net_dns_ip, g_net_http_status, g_net_pkts,
                                  g_wifi_word, g_modem_word, g_s2mpu_mode, rb);
            fb_flush_rows(276, 2456);
        }
    }
}
```

---

## 4. Verification Summary

- **6 kernel-checked `decide` theorem suites**:
  - `radio_all_buttons_in_shell_bounds` (`∀ b : Fin 5`, `x + w <= 1344`, `y >= 276`, `y + h < 2732`)
  - `radio_buttons_never_overlap` (`∀ i j : Fin 5, i ≠ j`)
  - `radio_all_centers_hit_exact` & `radio_all_corners_hit_exact` (`∀ b : Fin 5`)
  - `radio_chrome_cards_and_gaps_miss`
  - `radio_telemetry_word_decode_exact`
- **AArch64 freestanding build + link**: `lean4-secret-handles` `-c` + `clang -Werror=implicit-function-declaration` + `ld64.lld -pie -nostdlib --gc-sections` (**31 KiB**, **0 errors**, **0 `Nat`/`Int`/`String` symbols**, **0 heap runtime required**).
- **4,021,248-pixel host verification**: Verified exact division-free IPv4 formatting (`0x5DB8D822 -> "93.184.216.34"`), strict Shell body bounds `[276, 2732)` across all states, exact per-button dirty-rect bounds, and exact pixel counts for all 5 buttons with 0 heap allocations.
