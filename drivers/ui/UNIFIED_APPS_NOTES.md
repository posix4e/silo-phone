# Unified Apps Integration Guide — `SiloCameraOps` (`CAM` Tab) & `SiloCallUi` (`PHONE` Tab)

Pure-Lean 4, zero-allocation drivers ready to drop into `build_pixel.sh` and `pixel_main.c`:
- **`drivers/camera/SiloCameraOps.lean`** — packed 64-bit Camera Operations state machine for the `CAM` tab (`LENS`, `LIVE/BAR`, `EV+`, `SHUTTER`, `EV-`, `RE-LOCK CSIS6`).
- **`drivers/ui/SiloCallUi.lean`** — live In-Call OLED screen strictly inside Track 1's Phone Shell (`x ∈ [0, 1344)`, `y ∈ [276, 2732)`) for the `PHONE` tab whenever `callState != IDLE`.

- **Zero new C externs / zero `lean.h` changes / zero `initialize_*` calls needed**: `SiloCameraOps` has 0 external dependencies; `SiloCallUi` reuses `el2_fb_fill_rect` and `el2_fb_draw_char` already in `pixel_main.c`.
- **Verified freestanding build + link**: `lean4-secret-handles` `lean -c` + freestanding AArch64 `clang -I include -Werror=implicit-function-declaration` + `ld64.lld -pie -nostdlib --gc-sections` (**18 KiB combined ELF**, **0 errors**, **0 `Nat`/`Int`/`String` symbols**, **0 runtime heap allocations**).

---

## 1. Exported C Prototypes (`pixel_main.c`)

```c
/* Pure-Lean 4 Camera Operations State Machine (drivers/camera/SiloCameraOps.lean) */
extern uint64_t silo_cam_ops_init(void);
extern uint64_t silo_cam_ops_step(uint64_t state, uint32_t btnId);
extern uint64_t silo_cam_ops_set_status(uint64_t state, uint32_t streamActive, uint32_t csisLock);
extern uint32_t silo_cam_ops_get_field(uint64_t state, uint32_t fieldId);

/* Pure-Lean 4 Live In-Call OLED Screen (drivers/ui/SiloCallUi.lean) */
extern uint32_t silo_call_ui_hit_test(uint32_t x, uint32_t y);
extern uint64_t silo_call_ui_btn_bounds(uint32_t btnId);
extern lean_obj_res silo_call_ui_draw_btn(uint32_t btnId, uint32_t pressed, uint32_t active);
extern lean_obj_res silo_call_ui_draw(uint32_t callState, uint32_t routeMode,
                                      uint64_t dialBuf, uint32_t dialLen,
                                      uint32_t elapsedSec, uint32_t rtpPkts,
                                      uint32_t vuLevel, uint32_t flags,
                                      uint32_t pressedBtn);
```

### `build_pixel.sh` Additions

```bash
"$LEAN_UNIFIED" -c build/SiloCameraOps.c drivers/camera/SiloCameraOps.lean
"$LEAN_UNIFIED" -c build/SiloCallUi.c    drivers/ui/SiloCallUi.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloCameraOps.o build/SiloCameraOps.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloCallUi.o    build/SiloCallUi.c
# Add build/SiloCameraOps.o build/SiloCallUi.o to the final $LD link command
```

---

## 2. Wiring `SiloCameraOps` into the `CAM` Tab (`activeApp == 2`)

### Field IDs (`silo_cam_ops_get_field(state, fieldId)`)

| `fieldId` | Field | Values |
|---:|---|---|
| `0` | `lens` | `0` = FRONT IMX858 C-PHY, `1` = REAR S5KGNK |
| `1` | `pattern` | `0` = LIVE, `1` = COLORBAR |
| `2` | `evStep` | `0..4` (`-2..+2 EV`, default `2` = `0 EV`) |
| `3` | `shotCount` | `0..999` (saturating) |
| `4` | `frozen` | `0` = live viewfinder, `1` = captured preview |
| `5` | `patFlags` | `0xB0` (golden C-PHY LIVE) or `0xB2` (golden C-PHY COLORBAR) for `silo_cam_sensor_start_stream` |
| `6` | `streamActive` | `0` / `1` |
| `7` | `csisLock` | `0` / `1` |
| `8` | `actionReq` | Bitmask: `0x01`=restart sensor, `0x02`=capture snap, `0x04`=re-lock CSIS6, `0x08`=EV changed |

### Drop-In `CAM` Tab Touch Handler

```c
static uint64_t g_cam_ops = 0; /* initialize once at boot: g_cam_ops = silo_cam_ops_init(); */

/* On touch hit `btn = silo_camera_hit_test(tx, ty)` inside CAM tab (activeApp == 2): */
if (btn <= 5u) {
    if (!g_hw.is_qemu_virt) (void)silo_haptics_click();
    g_cam_ops = silo_cam_ops_step(g_cam_ops, btn);

    uint32_t lens     = silo_cam_ops_get_field(g_cam_ops, 0);
    uint32_t ev_step  = silo_cam_ops_get_field(g_cam_ops, 2);
    uint32_t patflags = silo_cam_ops_get_field(g_cam_ops, 5);
    uint32_t act      = silo_cam_ops_get_field(g_cam_ops, 8);

    if (act & 0x04u) {
        /* Re-lock CSIS6 C-PHY 3-trio pipeline */
        uint64_t lock_ok = cam_relock_csis6(lens);
        g_cam_ops = silo_cam_ops_set_status(g_cam_ops, 1u, (lock_ok >> 32) ? 1u : 0u);
    }
    if (act & 0x01u) {
        /* Apply golden C-PHY patFlags (0xB0 live / 0xB2 colorbar) to sensor */
        (void)silo_cam_sensor_start_stream(lens, patflags);
    }
    if (act & 0x02u) {
        /* Shutter snap: freeze current debayered frame + double-pulse tactile feedback */
        (void)silo_camera_draw_shutter(1);
        fb_flush_rows(2260, 440);
    }
    if (act & 0x08u) {
        /* Forward ev_step (0..4 => -2..+2 EV) into debayer exposure gain */
        g_cam_ev_step = ev_step;
    }
}

/* In live viewfinder refresh loop: skip DMA frame overwrite when frozen == 1 */
if (silo_cam_ops_get_field(g_cam_ops, 4) == 0u) {
    refresh_live_camera_frame();
}
```

---

## 3. Wiring `SiloCallUi` into the `PHONE` Tab (`activeApp == 0`)

### Call State, Route & Flag Codes

| Parameter | Values |
|---|---|
| `callState` | `0`=`IDLE` (show `SiloPhoneUi` dialer), `1`=`DIALING...`, `2`=`RINGING...`, `3`=`IN CALL MM:SS`, `4`=`CALL ENDED` |
| `routeMode` | `0`=`WI-FI 7 SIP/RTP` (emerald), `1`=`5G MODEM SIT` (cyan) |
| `flags` | `bit 0` (`0x01`)=`MUTED`, `bit 1` (`0x02`)=`SPEAKER` (`CS35L41`), `bit 2` (`0x04`)=`DTMF` active |
| `vuLevel` | `0..15` (drives both 15-bar segmented VU meter and 9-bar voice visualizer) |

### Button IDs (`silo_call_ui_hit_test(tx, ty)`)

| ID | Button | Bounds (`x, y, w, h`) | Action |
|---:|---|---|---|
| `0` | `MUTE` | `48, 1920, 392, 340` | Toggle `g_call_flags ^= 0x01u` (mute/unmute RTP/SIT uplink) |
| `1` | `SPEAKER` | `476, 1920, 392, 340` | Toggle `g_call_flags ^= 0x02u` (`CS35L41` speaker vs `CS40L26A` earpiece) |
| `2` | `DTMF` | `904, 1920, 392, 340` | Play `silo_audio_dtmf_tone(...)` + send in-call RTP/SIT DTMF event |
| `3` | `END CALL` | `48, 2320, 1248, 340` | Send `SIP BYE` / `SIT_HANGUP`, transition `callState = 4 -> 0` (back to Dialer) |

### Drop-In `PHONE` Tab Render & Touch Hook

```c
/* Render PHONE tab body (y = 276..2732): */
if (g_call_state == 0u) {
    render_phone_dialer(); /* existing SiloPhoneUi */
} else {
    (void)silo_call_ui_draw(g_call_state, g_call_route,
                            silo_ui_dial_state_buf(dial_state),
                            silo_ui_dial_state_len(dial_state),
                            g_call_elapsed_sec, g_call_rtp_pkts,
                            g_call_vu_level, g_call_flags, g_prev_call_btn);
    fb_flush_rows(276, 2456);
}

/* On touch inside PHONE tab when g_call_state != 0: */
uint32_t cb = silo_call_ui_hit_test(tx, ty);
if (cb != g_prev_call_btn) {
    if (g_prev_call_btn != 0xFFu) {
        uint64_t b = silo_call_ui_btn_bounds(g_prev_call_btn);
        uint32_t act = (g_prev_call_btn == 0u) ? (g_call_flags & 1u)
                     : (g_prev_call_btn == 1u) ? ((g_call_flags >> 1) & 1u) : 0u;
        (void)silo_call_ui_draw_btn(g_prev_call_btn, 0u, act);
        if (b) fb_flush_rows((uint32_t)((b >> 32) & 0xFFFFu), (uint32_t)(b & 0xFFFFu));
    }
    g_prev_call_btn = cb;
    if (cb != 0xFFu) {
        if (!g_hw.is_qemu_virt) (void)silo_haptics_click();
        if (cb == 0u) {
            g_call_flags ^= 0x01u; /* MUTE */
        } else if (cb == 1u) {
            g_call_flags ^= 0x02u; /* SPEAKER */
        } else if (cb == 2u) {
            g_call_flags |= 0x04u; /* DTMF */
            if (!g_hw.is_qemu_virt) (void)silo_audio_dtmf_tone(5u);
        } else if (cb == 3u) {
            /* END CALL -> SIP BYE / SIT_HANGUP */
            hangup_active_call();
            g_call_state = 0u;
            g_call_flags = 0u;
            g_prev_call_btn = 0xFFu;
            render_phone_dialer();
            fb_flush_rows(276, 2456);
        }
        if (g_call_state != 0u) {
            uint64_t b = silo_call_ui_btn_bounds(cb);
            uint32_t act = (cb == 0u) ? (g_call_flags & 1u)
                         : (cb == 1u) ? ((g_call_flags >> 1) & 1u) : 1u;
            (void)silo_call_ui_draw_btn(cb, 1u, act);
            if (b) fb_flush_rows((uint32_t)((b >> 32) & 0xFFFFu), (uint32_t)(b & 0xFFFFu));
        }
    }
}
```

---

## 4. Verification Summary

- **`SiloCameraOps.lean` kernel `decide` proofs**: `cam_ops_init_defaults` (`camOpsInitVal = 0x08`), `cam_ops_lens_and_pattern_transitions` (`0xB0` / `0xB2`), `cam_ops_ev_clamping`, `cam_ops_shutter_capture_unfreeze_and_saturation` (`999`), and `cam_ops_relock_and_status_update`.
- **`SiloCallUi.lean` kernel `decide` proofs** (over `Fin 4`): `call_all_buttons_in_shell_bounds` (`y ∈ [1920, 2660] ⊂ [276, 2732)`), `call_buttons_never_overlap`, `call_all_centers_hit_exact`, `call_all_corners_hit_exact`, and `call_chrome_cards_and_gaps_miss`.
- **AArch64 freestanding build + link + 4M-pixel host smoke test**: **18 KiB** combined ELF (`ld64.lld --gc-sections`, **0 `Nat`/`Int`/`String`**, **0 heap runtime**), **0 pixel writes outside `[276, 2732)`**, **0 allocations**, and all **4,021,248** pixels verified.
