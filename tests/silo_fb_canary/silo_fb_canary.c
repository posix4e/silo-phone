/*
 * silo_fb_canary.c — Host macOS ARM64 Real-Framebuffer Structural Occlusion & Contrast Canary
 *
 * Compiles and links the REAL Pure-Lean 4 UI drivers (via lean4-stack-v4 -c) against:
 *   - 1344 x 2992 ARGB8888 framebuffer (15.34 MiB)
 *   - 1344 x 2992 16-bit ownerId shadow buffer (7.67 MiB)
 *   - Emitted glyph ring: (ownerId, charCode, x, y, scale, fg, bg, layer)
 *
 * Performs structural auditVisual checks (zero OCR, zero golden hashes):
 *   1. Non-blank frame & hash check
 *   2. Safe-area & chrome-leak checks (punch-hole y < 170, status bar 170..268,
 *      app body 276..2732, dock 2740..2956)
 *   3. 16-bit ownerId interior & corner ownership check (catches occlusion & ghost buttons)
 *   4. Hit-test <-> paint match (probing real *_hit_test / *_btn_bounds exports +
 *      pixel_main.c overlay-first touch precedence)
 *   5. Pairwise interactive control non-overlap & cross-owner glyph-bbox collision check
 *   6. Exact WCAG 2.1 relative-luminance contrast ratio (minContrastX10 >= 45 / 4.5:1)
 *      plus final-framebuffer glyph visibility check (catches fg==bg or erased glyphs)
 *
 * Strictly host-only (0 bytes added to silo-pixel-boot.img).
 */

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "lean/lean.h"
#include "font8x8.h"

/* ============================================================================
 * Display & Chrome Geometry Constants (pixel_main.c / SiloShell.lean)
 * ============================================================================ */

#define FB_W            1344u
#define FB_H            2992u
#define FB_PIXELS       (FB_W * FB_H)

#define SAFE_TOP_Y      170u
#define STATUS_TOP_Y    170u
#define STATUS_BOT_Y    268u
#define APP_TOP_Y       276u
#define APP_BOT_Y       2732u
#define DOCK_TOP_Y      2740u
#define DOCK_BOT_Y      2956u

#define FB_BG           0xFF0A101Du
#define FB_GREEN        0xFF00FF9Cu
#define FB_AMBER        0xFFFFD166u
#define FB_RED          0xFFFF5C5Cu
#define FB_WHITE        0xFFE6EDF3u
#define FB_CYAN         0xFF5CE1E6u

/* ============================================================================
 * Minimal Lean 4 Host Runtime Stubs
 * ============================================================================ */

static uint64_t g_secret_wipes = 0;

lean_object * lean_alloc_ctor(unsigned tag, unsigned num_objs, unsigned scalar_sz) {
    size_t payload = sizeof(lean_object *) * (size_t)num_objs + (size_t)scalar_sz;
    lean_object * o = (lean_object *)calloc(1u, sizeof(lean_object) + payload);
    if (!o) {
        fprintf(stderr, "FATAL: OOM in lean_alloc_ctor\n");
        exit(2);
    }
    o->m_rc = 1;
    o->m_cs_sz = (unsigned)(sizeof(lean_object) + payload);
    o->m_other = num_objs;
    o->m_tag = tag;
    return o;
}

void lean_free_small_object(lean_object * o) {
    free(o);
}

void lean_dec_ref(lean_object * o) {
    if (!o || o->m_rc <= 0) return;
    o->m_rc--;
    if (o->m_rc == 0) {
        for (unsigned i = 0; i < o->m_other; i++) {
            lean_object * child = ((lean_ctor_object *)o)->m_objs[i];
            if (child && !lean_is_scalar(child)) lean_dec_ref(child);
        }
        free(o);
    }
}

void el2_record_secret_wipe(size_t bytes) {
    g_secret_wipes += (uint64_t)bytes;
}

lean_obj_res initialize_Init(uint8_t builtin, lean_obj_arg w) {
    (void)builtin; (void)w;
    return lean_box(0);
}

lean_obj_res initialize_Init_Data_CT(uint8_t builtin, lean_obj_arg w) {
    (void)builtin; (void)w;
    return lean_box(0);
}

/* Unused hardware/network stubs required by SiloBeeper / SiloVault link closure */
uint32_t el2_beeper_rx_read8(uint32_t idx) { (void)idx; return 0u; }
uint32_t el2_net_rx_read8(uint32_t idx)    { (void)idx; return 0u; }
uint32_t el2_net_tx_read8(uint32_t idx)    { (void)idx; return 0u; }
lean_obj_res el2_net_tx_write8(uint32_t idx, uint32_t val) {
    (void)idx; (void)val;
    return lean_box(0);
}
uint32_t el2_dma_read32(uint64_t offset)   { (void)offset; return 0u; }

/* ============================================================================
 * Beeper v3 Fixture Backing (mirrors pixel_main.c:1330-1369)
 * ============================================================================ */

typedef struct {
    uint8_t present;
    uint8_t network;
    uint8_t unread;
    uint8_t hour;
    uint8_t minute;
    uint8_t flags;
    char    sender[24];
    char    preview[80];
} beeper_slot_t;

typedef struct {
    uint8_t present;
    uint8_t is_sender;
    uint8_t network;
    uint8_t hour;
    uint8_t minute;
    uint8_t flags;
    char    sender[24];
    char    text[96];
} beeper_msg_t;

typedef struct {
    uint8_t present;
    uint8_t network;
    char    label[24];
} beeper_acct_t;

static beeper_slot_t g_beeper_slots[6];
static beeper_msg_t  g_beeper_msgs[6];
static beeper_acct_t g_beeper_accts[6];
static char g_beeper_new_recip[48];
static char g_beeper_new_msg[48];

uint64_t el2_beeper_slot_meta(uint32_t slot) {
    if (slot < 6u) {
        if (!g_beeper_slots[slot].present) return 0ULL;
        const beeper_slot_t * s = &g_beeper_slots[slot];
        return (1ULL << 40) |
               ((uint64_t)s->flags  << 32) |
               ((uint64_t)s->minute << 24) |
               ((uint64_t)s->hour   << 16) |
               ((uint64_t)s->unread <<  8) |
               ((uint64_t)s->network);
    }
    if (slot >= 8u && slot < 14u) {
        const beeper_msg_t * m = &g_beeper_msgs[slot - 8u];
        if (!m->present) return 0ULL;
        return (1ULL << 40) |
               ((uint64_t)m->flags      << 32) |
               ((uint64_t)m->minute     << 24) |
               ((uint64_t)m->hour       << 16) |
               ((uint64_t)m->network    <<  8) |
               ((uint64_t)(m->is_sender & 1u));
    }
    if (slot >= 16u && slot < 22u) {
        const beeper_acct_t * a = &g_beeper_accts[slot - 16u];
        if (!a->present) return 0ULL;
        return (1ULL << 40) | (uint64_t)(a->network & 0xFFu);
    }
    return 0ULL;
}

uint32_t el2_beeper_slot_char(uint32_t slot, uint32_t field, uint32_t idx) {
    if (field == 5u && slot == 0u && idx < 48u) return (uint32_t)(uint8_t)g_beeper_new_recip[idx];
    if (field == 6u && slot == 0u && idx < 48u) return (uint32_t)(uint8_t)g_beeper_new_msg[idx];
    if (slot >= 6u) return 0u;
    if (field == 0u && idx < 24u) return (uint32_t)(uint8_t)g_beeper_slots[slot].sender[idx];
    if (field == 1u && idx < 80u) return (uint32_t)(uint8_t)g_beeper_slots[slot].preview[idx];
    if (field == 2u && idx < 24u) return (uint32_t)(uint8_t)g_beeper_msgs[slot].sender[idx];
    if (field == 3u && idx < 96u) return (uint32_t)(uint8_t)g_beeper_msgs[slot].text[idx];
    if (field == 4u && idx < 24u) return (uint32_t)(uint8_t)g_beeper_accts[slot].label[idx];
    return 0u;
}

static void beeper_clear_fixtures(void) {
    memset(g_beeper_slots, 0, sizeof(g_beeper_slots));
    memset(g_beeper_msgs, 0, sizeof(g_beeper_msgs));
    memset(g_beeper_accts, 0, sizeof(g_beeper_accts));
    memset(g_beeper_new_recip, 0, sizeof(g_beeper_new_recip));
    memset(g_beeper_new_msg, 0, sizeof(g_beeper_new_msg));
}

static void copy_cstr(char * dst, size_t cap, const char * src) {
    size_t n = strlen(src);
    if (n >= cap) n = cap - 1u;
    memcpy(dst, src, n);
    dst[n] = '\0';
}

static void beeper_seed_fixtures(void) {
    beeper_clear_fixtures();
    static const struct { uint8_t net, unr, h, m; const char * s, * p; } rows[6] = {
        { 1u, 2u, 14u, 32u, "Alice",   "Meet at 14:00 near the station?" },
        { 2u, 1u, 14u, 15u, "Bob",     "Sent the draft doc over Signal." },
        { 3u, 0u, 13u, 50u, "Ops",     "Deploy green on staging cluster." },
        { 4u, 0u, 12u, 10u, "Carol",   "On my way in 10 min." },
        { 5u, 3u, 11u, 42u, "DevTeam", "Check the canary report." },
        { 0u, 0u,  9u,  5u, "System",  "Direct link verified." },
    };
    for (int i = 0; i < 6; i++) {
        g_beeper_slots[i].present = 1u;
        g_beeper_slots[i].network = rows[i].net;
        g_beeper_slots[i].unread  = rows[i].unr;
        g_beeper_slots[i].hour    = rows[i].h;
        g_beeper_slots[i].minute  = rows[i].m;
        copy_cstr(g_beeper_slots[i].sender, sizeof(g_beeper_slots[i].sender), rows[i].s);
        copy_cstr(g_beeper_slots[i].preview, sizeof(g_beeper_slots[i].preview), rows[i].p);
    }
    static const struct { uint8_t out, net, h, m; const char * s, * t; } msgs[6] = {
        { 0u, 1u, 14u, 20u, "Alice", "Are you free today?" },
        { 1u, 1u, 14u, 22u, "",      "Yes, after 13:30." },
        { 0u, 1u, 14u, 25u, "Alice", "Great, coffee at 14:00?" },
        { 1u, 1u, 14u, 28u, "",      "Sounds good!" },
        { 0u, 1u, 14u, 30u, "Alice", "Bringing the notes too." },
        { 0u, 1u, 14u, 32u, "Alice", "Meet at 14:00 near the station?" },
    };
    for (int i = 0; i < 6; i++) {
        g_beeper_msgs[i].present   = 1u;
        g_beeper_msgs[i].is_sender = msgs[i].out;
        g_beeper_msgs[i].network   = msgs[i].net;
        g_beeper_msgs[i].hour      = msgs[i].h;
        g_beeper_msgs[i].minute    = msgs[i].m;
        copy_cstr(g_beeper_msgs[i].sender, sizeof(g_beeper_msgs[i].sender), msgs[i].s);
        copy_cstr(g_beeper_msgs[i].text, sizeof(g_beeper_msgs[i].text), msgs[i].t);
    }
    static const struct { uint8_t net; const char * l; } accts[6] = {
        { 1u, "WhatsApp" }, { 2u, "Signal" }, { 3u, "Slack" },
        { 4u, "SMS/RCS" },  { 5u, "Matrix" }, { 6u, "Telegram" },
    };
    for (int i = 0; i < 6; i++) {
        g_beeper_accts[i].present = 1u;
        g_beeper_accts[i].network = accts[i].net;
        copy_cstr(g_beeper_accts[i].label, sizeof(g_beeper_accts[i].label), accts[i].l);
    }
    copy_cstr(g_beeper_new_recip, sizeof(g_beeper_new_recip), "alice@example.org");
    copy_cstr(g_beeper_new_msg, sizeof(g_beeper_new_msg), "Hello from Silo OS");
}

/* ============================================================================
 * External Pure-Lean 4 UI Driver Declarations
 * ============================================================================ */

/* SiloShell */
extern uint32_t silo_shell_dock_hit_test(uint32_t x, uint32_t y);
extern lean_obj_res silo_shell_draw_status_bar(uint32_t batteryPct, uint32_t flags,
                                               uint32_t unreadCount, uint32_t uptimeSec);
extern lean_obj_res silo_shell_draw_dock(uint32_t activeApp, uint32_t pressedApp,
                                         uint32_t unreadCount);
extern lean_obj_res silo_shell_draw_app_bg(void);

/* SiloPhoneUi */
extern uint32_t silo_ui_hit_test(uint32_t x, uint32_t y);
extern uint64_t silo_ui_dial_step(uint64_t state, uint32_t key);
extern uint64_t silo_ui_dial_state_buf(uint64_t state);
extern uint32_t silo_ui_dial_state_len(uint64_t state);
extern lean_obj_res silo_ui_draw_dialer(uint32_t batteryPct, uint32_t flags,
                                        uint64_t dialBuf, uint32_t dialLen,
                                        uint32_t pressedKey, uint32_t touchX, uint32_t touchY);

/* SiloCallUi */
extern uint32_t silo_call_ui_hit_test(uint32_t x, uint32_t y);
extern uint32_t silo_call_ui_hit_test_state(uint32_t callState, uint32_t x, uint32_t y);
extern uint64_t silo_call_ui_btn_bounds(uint32_t btnId);
extern lean_obj_res silo_call_ui_draw(uint32_t callState, uint32_t routeMode,
                                      uint64_t dialBuf, uint32_t dialLen,
                                      uint32_t elapsedSec, uint32_t rtpPkts,
                                      uint32_t vuLevel, uint32_t flags, uint32_t pressedBtn);

/* SiloKeyboard */
extern uint32_t silo_kbd_hit_test(uint32_t x, uint32_t y, uint32_t mode);
extern uint64_t silo_kbd_key_bounds(uint32_t code, uint32_t mode);
extern lean_obj_res silo_kbd_draw(uint32_t mode, uint32_t pressedCode);

/* SiloRadioUi */
extern uint32_t silo_radio_hit_test(uint32_t x, uint32_t y);
extern uint64_t silo_radio_btn_bounds(uint32_t btnId);
extern lean_obj_res silo_radio_draw(uint32_t netIp, uint32_t httpStatus, uint32_t netPkts,
                                    uint64_t wifiWord, uint64_t modemWord,
                                    uint32_t s2mpuMode, uint32_t pressedBtn);

/* SiloHwDash */
extern uint32_t silo_hwdash_hit_test(uint32_t x, uint32_t y);
extern uint64_t silo_hwdash_btn_bounds(uint32_t btnId);
extern lean_obj_res silo_hwdash_draw(uint32_t onlineMask, uint32_t audioMask,
                                     uint64_t btWord, uint64_t nfcWord, uint64_t compWord,
                                     uint32_t battMv, uint32_t battMaSigned,
                                     uint32_t tempDeciC, uint32_t pressedBtn);

/* SiloSettingsUi */
extern uint32_t silo_settings_hit_test(uint32_t page, uint32_t x, uint32_t y);
extern uint64_t silo_settings_btn_bounds(uint32_t page, uint32_t btnId);
extern uint32_t silo_settings_is_btn_enabled(uint32_t page, uint32_t btnId, uint32_t stateFlags);
extern lean_obj_res silo_settings_draw_home(uint32_t stateFlags, uint32_t pressedBtn);
extern lean_obj_res silo_settings_draw_sec_dev(uint32_t stateFlags, uint32_t s2mpuStates,
                                               uint32_t canaryChecks, uint32_t textChecks,
                                               uint32_t tripCount, uint32_t tripCode,
                                               uint32_t pressedBtn);

/* SiloBeeper v3 */
extern uint32_t silo_beeper_pack_ui_flags(uint32_t baseFlags, uint32_t syncStatus);
extern uint32_t silo_beeper_v2_hit_test(uint32_t view, uint32_t kbdOpen, uint32_t x, uint32_t y);
extern lean_obj_res silo_beeper_draw_inbox_v2(uint32_t uiFlags, uint32_t selectedSlot,
                                              uint32_t pressedBtn, uint32_t totalUnread);
extern lean_obj_res silo_beeper_draw_thread_v2(uint32_t selectedSlot, uint32_t uiFlags,
                                               uint32_t pressedBtn, uint32_t kbdOpen,
                                               uint32_t draftLen);
extern lean_obj_res silo_beeper_draw_new_chat_v3(uint32_t acctSel, uint32_t focusField,
                                                 uint32_t uiFlags, uint32_t pressedBtn,
                                                 uint32_t kbdOpen, uint32_t recipLen,
                                                 uint32_t draftLen);

/* SiloVault */
extern uint32_t silo_vault_hit_test(uint32_t x, uint32_t y);
extern lean_obj_res silo_vault_draw(uint32_t unlocked, uint32_t pinLen, uint32_t keyFp32,
                                    uint64_t gptHash64, uint32_t wipeCount, uint32_t pressedKey);
extern uint32_t silo_vault_lock_hit_test(uint32_t x, uint32_t y);
extern uint32_t silo_vault_lock_hit_test_mode(uint32_t mode, uint32_t x, uint32_t y);
extern uint64_t silo_vault_lock_btn_bounds(uint32_t key);
extern lean_obj_res silo_vault_lock_draw(uint32_t mode, uint32_t pinLen, uint32_t fpStatus,
                                         uint32_t udStatus, uint32_t clockPacked,
                                         uint32_t datePacked, uint32_t pressedKey);
extern uint32_t silo_vault_pack_clock(uint32_t valid, uint32_t src, uint32_t hour, uint32_t min);
extern uint32_t silo_vault_pack_date(uint32_t year, uint32_t mon, uint32_t day);

/* ============================================================================
 * Real Framebuffer, 16-bit ownerId Shadow Buffer & Glyph Ring
 * ============================================================================ */

enum {
    LAYER_CHROME_STATUS = 1,
    LAYER_CHROME_DOCK   = 2,
    LAYER_APP           = 3,
    LAYER_FULLSCREEN    = 4,
    LAYER_OVERLAY       = 5
};

enum {
    OWNER_BG            = 0,
    OWNER_APP_STATIC    = 1,
    OWNER_STATUS_STATIC = 2,
    OWNER_DOCK_STATIC   = 3,
    OWNER_KBD_BG        = 4,
    OWNER_OVERLAY_MISC  = 5,
    OWNER_CTRL_BASE     = 16
};

#define MAX_CTRLS   96u
#define MAX_GLYPHS  32768u
#define MAX_ISSUES  1024u

typedef struct {
    uint16_t owner_id;
    uint32_t hit_id;
    uint32_t x, y, w, h;
    uint8_t  is_overlay;
    uint8_t  disabled;
    char     name[40];
} ctrl_t;

typedef struct {
    uint16_t owner_id;
    uint8_t  ch;
    uint8_t  scale;
    uint8_t  layer;
    uint8_t  _pad;
    uint16_t x, y;
    uint32_t fg, bg;
} glyph_ev_t;

typedef enum {
    ISS_BLANK = 0,
    ISS_SAFE_TOP,
    ISS_CHROME_LEAK,
    ISS_OOB,
    ISS_OWNER_OCCLUSION,
    ISS_OWNER_MISSING,
    ISS_HIT_MISMATCH,
    ISS_CTRL_OVERLAP,
    ISS_GLYPH_COLLISION,
    ISS_GLYPH_ERASED,
    ISS_LOW_CONTRAST,
    ISS_RING_OVERFLOW
} issue_kind_t;

static const char * issue_kind_str(issue_kind_t k) {
    switch (k) {
        case ISS_BLANK:           return "BLANK_FRAME";
        case ISS_SAFE_TOP:        return "SAFE_TOP_VIOLATION";
        case ISS_CHROME_LEAK:     return "CHROME_LEAK";
        case ISS_OOB:             return "OUT_OF_BOUNDS";
        case ISS_OWNER_OCCLUSION: return "OWNER_OCCLUSION";
        case ISS_OWNER_MISSING:   return "OWNER_UNPAINTED";
        case ISS_HIT_MISMATCH:    return "HIT_PAINT_MISMATCH";
        case ISS_CTRL_OVERLAP:    return "CONTROL_OVERLAP";
        case ISS_GLYPH_COLLISION: return "GLYPH_COLLISION";
        case ISS_GLYPH_ERASED:    return "GLYPH_ERASED";
        case ISS_LOW_CONTRAST:    return "LOW_CONTRAST";
        case ISS_RING_OVERFLOW:   return "GLYPH_RING_OVERFLOW";
    }
    return "UNKNOWN";
}

typedef struct {
    issue_kind_t kind;
    uint32_t x, y, w, h;
    uint32_t fg, bg;
    int      contrast_x10;
    uint8_t  scale;
    uint8_t  ch;
    uint32_t count;
    char     ctrl[40];
    char     detail[128];
} issue_t;

static uint32_t   g_fb[FB_PIXELS];
static uint16_t   g_owner[FB_PIXELS];
static glyph_ev_t g_glyphs[MAX_GLYPHS];
static uint32_t   g_glyph_count = 0;
static uint32_t   g_glyph_overflow = 0;

static ctrl_t     g_ctrls[MAX_CTRLS];
static uint32_t   g_ctrl_count = 0;

static issue_t    g_issues[MAX_ISSUES];
static uint32_t   g_issue_count = 0;

static uint8_t    g_layer = LAYER_APP;
static uint16_t   g_explicit_owner = 0; /* 0 = auto-classify from g_ctrls */
static uint8_t    g_allow_full_bg_clear = 0;
static uint32_t   g_safe_top_leaks = 0;
static uint32_t   g_chrome_leaks = 0;
static uint32_t   g_oob_leaks = 0;
static uint32_t   g_first_safe_x = 0, g_first_safe_y = 0, g_first_safe_w = 0, g_first_safe_h = 0;
static uint32_t   g_first_chr_x = 0, g_first_chr_y = 0, g_first_chr_w = 0, g_first_chr_h = 0;
static uint8_t    g_first_chr_layer = 0;
static uint32_t   g_first_oob_x = 0, g_first_oob_y = 0, g_first_oob_w = 0, g_first_oob_h = 0;

static const char * owner_name(uint16_t oid) {
    if (oid == OWNER_BG) return "BG";
    if (oid == OWNER_APP_STATIC) return "APP_STATIC";
    if (oid == OWNER_STATUS_STATIC) return "STATUS_STATIC";
    if (oid == OWNER_DOCK_STATIC) return "DOCK_STATIC";
    if (oid == OWNER_KBD_BG) return "KBD_BG";
    if (oid == OWNER_OVERLAY_MISC) return "OVERLAY_MISC";
    for (uint32_t i = 0; i < g_ctrl_count; i++) {
        if (g_ctrls[i].owner_id == oid) return g_ctrls[i].name;
    }
    return "UNKNOWN";
}

static void record_issue_dedup(issue_kind_t kind, const char * ctrl,
                               uint32_t x, uint32_t y, uint32_t w, uint32_t h,
                               uint32_t fg, uint32_t bg, int cx10,
                               uint8_t scale, uint8_t ch, const char * detail) {
    /* Deduplicate noisy per-glyph contrast/erased reports per (kind, ctrl, fg, bg, scale) */
    if (kind == ISS_LOW_CONTRAST || kind == ISS_GLYPH_ERASED) {
        for (uint32_t i = 0; i < g_issue_count; i++) {
            issue_t * it = &g_issues[i];
            if (it->kind == kind && strcmp(it->ctrl, ctrl) == 0 &&
                it->fg == fg && it->bg == bg && it->scale == scale) {
                it->count++;
                return;
            }
        }
    }
    if (g_issue_count >= MAX_ISSUES) return;
    issue_t * it = &g_issues[g_issue_count++];
    memset(it, 0, sizeof(*it));
    it->kind = kind;
    it->x = x; it->y = y; it->w = w; it->h = h;
    it->fg = fg; it->bg = bg;
    it->contrast_x10 = cx10;
    it->scale = scale;
    it->ch = ch;
    it->count = 1u;
    copy_cstr(it->ctrl, sizeof(it->ctrl), ctrl);
    copy_cstr(it->detail, sizeof(it->detail), detail);
}

static int rect_contains_rect(uint32_t ax, uint32_t ay, uint32_t aw, uint32_t ah,
                              uint32_t bx, uint32_t by, uint32_t bw, uint32_t bh) {
    return bx >= ax && by >= ay &&
           (uint64_t)bx + bw <= (uint64_t)ax + aw &&
           (uint64_t)by + bh <= (uint64_t)ay + ah;
}

static int rects_overlap(uint32_t ax, uint32_t ay, uint32_t aw, uint32_t ah,
                         uint32_t bx, uint32_t by, uint32_t bw, uint32_t bh) {
    return (uint64_t)ax < (uint64_t)bx + bw &&
           (uint64_t)bx < (uint64_t)ax + aw &&
           (uint64_t)ay < (uint64_t)by + bh &&
           (uint64_t)by < (uint64_t)ay + ah;
}

static uint16_t default_static_owner(void) {
    if (g_layer == LAYER_CHROME_STATUS) return OWNER_STATUS_STATIC;
    if (g_layer == LAYER_CHROME_DOCK)   return OWNER_DOCK_STATIC;
    if (g_layer == LAYER_OVERLAY)       return OWNER_OVERLAY_MISC;
    return OWNER_APP_STATIC;
}

static uint16_t classify_owner_for_prim(uint32_t x, uint32_t y, uint32_t w, uint32_t h, int is_bg_fill) {
    if (g_explicit_owner != 0) return g_explicit_owner;
    if (is_bg_fill) return OWNER_BG;
    /* Assign to smallest non-overlay control strictly containing this primitive (same layer pass) */
    uint16_t best_oid = 0;
    uint64_t best_area = ~0ULL;
    for (uint32_t i = 0; i < g_ctrl_count; i++) {
        const ctrl_t * c = &g_ctrls[i];
        int match_layer = (g_layer == LAYER_OVERLAY) ? c->is_overlay : !c->is_overlay;
        if (!match_layer) continue;
        if (rect_contains_rect(c->x, c->y, c->w, c->h, x, y, w, h)) {
            uint64_t area = (uint64_t)c->w * (uint64_t)c->h;
            if (area < best_area) {
                best_area = area;
                best_oid = c->owner_id;
            }
        }
    }
    return best_oid ? best_oid : default_static_owner();
}

static void track_bounds(uint32_t x, uint32_t y, uint32_t w, uint32_t h, int is_full_bg, int is_space_glyph) {
    if (w == 0 || h == 0) return;
    if ((uint64_t)x + w > FB_W || (uint64_t)y + h > FB_H) {
        if (!is_space_glyph) {
            if (g_oob_leaks == 0) {
                g_first_oob_x = x; g_first_oob_y = y; g_first_oob_w = w; g_first_oob_h = h;
            }
            g_oob_leaks++;
        }
    }
    if (!is_full_bg && !is_space_glyph && y < SAFE_TOP_Y) {
        if (g_safe_top_leaks == 0) {
            g_first_safe_x = x; g_first_safe_y = y; g_first_safe_w = w; g_first_safe_h = h;
        }
        g_safe_top_leaks++;
    }
    if (!is_space_glyph) {
        if (g_layer == LAYER_APP) {
            if (y < APP_TOP_Y || (uint64_t)y + h > APP_BOT_Y) {
                if (g_chrome_leaks == 0) {
                    g_first_chr_x = x; g_first_chr_y = y; g_first_chr_w = w; g_first_chr_h = h;
                    g_first_chr_layer = g_layer;
                }
                g_chrome_leaks++;
            }
        } else if (g_layer == LAYER_CHROME_STATUS) {
            if (y < STATUS_TOP_Y || (uint64_t)y + h > STATUS_BOT_Y) {
                if (g_chrome_leaks == 0) {
                    g_first_chr_x = x; g_first_chr_y = y; g_first_chr_w = w; g_first_chr_h = h;
                    g_first_chr_layer = g_layer;
                }
                g_chrome_leaks++;
            }
        } else if (g_layer == LAYER_CHROME_DOCK) {
            if (y < DOCK_TOP_Y || (uint64_t)y + h > DOCK_BOT_Y) {
                if (g_chrome_leaks == 0) {
                    g_first_chr_x = x; g_first_chr_y = y; g_first_chr_w = w; g_first_chr_h = h;
                    g_first_chr_layer = g_layer;
                }
                g_chrome_leaks++;
            }
        } else if (g_layer == LAYER_OVERLAY) {
            if (y < APP_TOP_Y || (uint64_t)y + h > APP_BOT_Y) {
                if (g_chrome_leaks == 0) {
                    g_first_chr_x = x; g_first_chr_y = y; g_first_chr_w = w; g_first_chr_h = h;
                    g_first_chr_layer = g_layer;
                }
                g_chrome_leaks++;
            }
        }
    }
}

static void host_fill_rect_raw(uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t color) {
    if (w == 0 || h == 0 || x >= FB_W || y >= FB_H) return;
    int is_full_bg = (g_allow_full_bg_clear && x == 0 && y == 0 && w == FB_W && h == FB_H && color == FB_BG);
    int is_canvas_bg = (w >= FB_W && h >= 800u && color == FB_BG);
    int is_kbd_bg = (g_explicit_owner == OWNER_KBD_BG);
    track_bounds(x, y, w, h, is_full_bg, 0);
    uint16_t oid = classify_owner_for_prim(x, y, w, h, is_full_bg || is_canvas_bg || is_kbd_bg);

    uint32_t x1 = (x + w > FB_W) ? FB_W : (x + w);
    uint32_t y1 = (y + h > FB_H) ? FB_H : (y + h);
    for (uint32_t py = y; py < y1; py++) {
        uint32_t * prow = &g_fb[py * FB_W];
        uint16_t * orow = &g_owner[py * FB_W];
        for (uint32_t px = x; px < x1; px++) {
            prow[px] = color;
            orow[px] = oid;
        }
    }
}

lean_obj_res el2_fb_fill_rect(uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t color) {
    host_fill_rect_raw(x, y, w, h, color);
    return lean_box(0);
}

lean_obj_res el2_fb_draw_char(uint32_t x, uint32_t y, uint32_t ch,
                              uint32_t scale, uint32_t fg, uint32_t bg) {
    if (scale == 0) return lean_box(0);
    uint32_t gw = 8u * scale;
    uint32_t gh = 8u * scale;
    uint8_t c8 = (uint8_t)(ch & 0xFFu);
    int is_space = (c8 == 0x20u || c8 == 0u);
    track_bounds(x, y, gw, gh, 0, is_space);
    uint16_t oid = classify_owner_for_prim(x, y, gw, gh, 0);

    if (g_glyph_count < MAX_GLYPHS) {
        glyph_ev_t * g = &g_glyphs[g_glyph_count++];
        g->owner_id = oid;
        g->ch = c8;
        g->scale = (uint8_t)(scale > 255u ? 255u : scale);
        g->layer = g_layer;
        g->_pad = 0;
        g->x = (uint16_t)(x > 65535u ? 65535u : x);
        g->y = (uint16_t)(y > 65535u ? 65535u : y);
        g->fg = fg;
        g->bg = bg;
    } else {
        g_glyph_overflow++;
    }

    uint8_t idx = (ch >= 32u && ch <= 126u) ? (uint8_t)(ch - 32u) : 0u;
    for (uint32_t row = 0; row < 8u; row++) {
        uint8_t bits = font8x8[idx][row];
        for (uint32_t col = 0; col < 8u; col++) {
            uint32_t color = (bits & (0x80u >> col)) ? fg : bg;
            for (uint32_t sy = 0; sy < scale; sy++) {
                uint32_t py = y + row * scale + sy;
                if (py >= FB_H) continue;
                uint32_t * dst = &g_fb[py * FB_W];
                uint16_t * odst = &g_owner[py * FB_W];
                for (uint32_t sx = 0; sx < scale; sx++) {
                    uint32_t px = x + col * scale + sx;
                    if (px < FB_W) {
                        dst[px] = color;
                        odst[px] = oid;
                    }
                }
            }
        }
    }
    return lean_box(0);
}

/* Exact mirrors of pixel_main.c helpers (lines 1447-1499, 14988-15000) */
static void host_draw_str_scaled(uint32_t x, uint32_t y, const char * s, uint32_t scale,
                                 uint32_t fg, uint32_t bg) {
    uint32_t cx = x;
    while (*s) {
        (void)el2_fb_draw_char(cx, y, (uint32_t)(uint8_t)(*s++), scale, fg, bg);
        cx += 8u * scale;
    }
}

static void host_settings_draw_pill(uint32_t x, uint32_t y, uint32_t w, uint32_t h,
                                    const char * label, uint32_t scale,
                                    uint32_t bg, uint32_t fg, uint32_t border) {
    host_fill_rect_raw(x, y, w, h, border);
    host_fill_rect_raw(x + 3u, y + 3u, w - 6u, h - 6u, bg);
    uint32_t len = (uint32_t)strlen(label);
    uint32_t tw = len * 8u * scale;
    uint32_t th = 8u * scale;
    uint32_t tx = (w > tw) ? (x + ((w - tw) >> 1)) : (x + 8u);
    uint32_t ty = (h > th) ? (y + ((h - th) >> 1)) : (y + 8u);
    host_draw_str_scaled(tx, ty, label, scale, fg, bg);
}

static void host_beeper_draw_bar(const char * hdr, const char * buf, uint32_t len) {
    /* Exact pixel_main.c:1456-1499 geometry */
    g_explicit_owner = OWNER_OVERLAY_MISC;
    host_fill_rect_raw(48u, 1732u, 1248u, 112u, 0xFF10192Bu);
    host_fill_rect_raw(48u, 1732u, 1248u, 3u, FB_CYAN);
    host_fill_rect_raw(48u, 1841u, 1248u, 3u, FB_CYAN);
    host_fill_rect_raw(48u, 1732u, 3u, 112u, FB_CYAN);
    host_fill_rect_raw(1293u, 1732u, 3u, 112u, FB_CYAN);
    host_draw_str_scaled(68u, 1776u, hdr, 3u, FB_GREEN, 0xFF10192Bu);
    uint32_t start = (len > 36u) ? (len - 36u) : 0u;
    uint32_t cx = 164u;
    for (uint32_t i = start; i < len && cx + 24u < 1156u; i++) {
        (void)el2_fb_draw_char(cx, 1776u, (uint32_t)(uint8_t)buf[i], 3u, FB_WHITE, 0xFF10192Bu);
        cx += 24u;
    }
    if (cx + 16u < 1156u) {
        host_fill_rect_raw(cx, 1774u, 14u, 28u, FB_GREEN);
    }
    /* Close [X] button (x = 1170..1286, y = 1744..1832) */
    g_explicit_owner = 0; /* auto-classify into registered overlay close button */
    host_fill_rect_raw(1170u, 1744u, 116u, 88u, 0xFF381218u);
    host_draw_str_scaled(1212u, 1772u, "X", 4u, FB_RED, 0xFF381218u);
}

/* ============================================================================
 * WCAG 2.1 Relative Luminance & Contrast Ratio
 * ============================================================================ */

static double srgb_to_lin(uint8_t c8) {
    double c = (double)c8 / 255.0;
    return (c <= 0.04045) ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4);
}

static double rel_lum(uint32_t argb) {
    uint8_t r = (uint8_t)((argb >> 16) & 0xFFu);
    uint8_t g = (uint8_t)((argb >> 8)  & 0xFFu);
    uint8_t b = (uint8_t)(argb & 0xFFu);
    return 0.2126 * srgb_to_lin(r) + 0.7152 * srgb_to_lin(g) + 0.0722 * srgb_to_lin(b);
}

static double wcag_contrast(uint32_t fg, uint32_t bg) {
    double l1 = rel_lum(fg);
    double l2 = rel_lum(bg);
    if (l1 < l2) { double t = l1; l1 = l2; l2 = t; }
    return (l1 + 0.05) / (l2 + 0.05);
}

/* ============================================================================
 * Scene Management & Control Registration
 * ============================================================================ */

static void scene_reset(uint8_t layer, uint8_t allow_full_bg) {
    memset(g_fb, 0, sizeof(g_fb));
    memset(g_owner, 0, sizeof(g_owner));
    g_glyph_count = 0;
    g_glyph_overflow = 0;
    g_ctrl_count = 0;
    g_issue_count = 0;
    g_layer = layer;
    g_explicit_owner = 0;
    g_allow_full_bg_clear = allow_full_bg;
    g_safe_top_leaks = 0;
    g_chrome_leaks = 0;
    g_oob_leaks = 0;
    g_first_chr_layer = 0;
}

static uint16_t register_ctrl(uint32_t hit_id, uint32_t x, uint32_t y, uint32_t w, uint32_t h,
                              uint8_t is_overlay, uint8_t disabled, const char * name) {
    if (g_ctrl_count >= MAX_CTRLS) {
        fprintf(stderr, "FATAL: MAX_CTRLS exceeded\n");
        exit(2);
    }
    ctrl_t * c = &g_ctrls[g_ctrl_count];
    c->owner_id = (uint16_t)(OWNER_CTRL_BASE + g_ctrl_count);
    c->hit_id = hit_id;
    c->x = x; c->y = y; c->w = w; c->h = h;
    c->is_overlay = is_overlay;
    c->disabled = disabled;
    copy_cstr(c->name, sizeof(c->name), name);
    g_ctrl_count++;
    return c->owner_id;
}

static uint16_t register_ctrl_packed(uint32_t hit_id, uint64_t packed,
                                     uint8_t is_overlay, uint8_t disabled, const char * name) {
    uint32_t x = (uint32_t)((packed >> 48) & 0xFFFFu);
    uint32_t y = (uint32_t)((packed >> 32) & 0xFFFFu);
    uint32_t w = (uint32_t)((packed >> 16) & 0xFFFFu);
    uint32_t h = (uint32_t)(packed & 0xFFFFu);
    return register_ctrl(hit_id, x, y, w, h, is_overlay, disabled, name);
}

/* Register SiloKeyboard's 31 keys via real silo_kbd_hit_test / silo_kbd_key_bounds */
static uint32_t g_active_kbd_mode = 0;
static uint16_t register_kbd_ctrls(uint32_t mode) {
    static const uint32_t r0_alpha[10] = {'Q','W','E','R','T','Y','U','I','O','P'};
    static const uint32_t r0_lower[10] = {'q','w','e','r','t','y','u','i','o','p'};
    static const uint32_t r0_sym[10]   = {'1','2','3','4','5','6','7','8','9','0'};
    static const uint32_t r1_alpha[9]  = {'A','S','D','F','G','H','J','K','L'};
    static const uint32_t r1_lower[9]  = {'a','s','d','f','g','h','j','k','l'};
    static const uint32_t r1_sym[9]    = {'@','#','-','/',':',';','(',')','&'};
    static const uint32_t r2_alpha[7]  = {'Z','X','C','V','B','N','M'};
    static const uint32_t r2_lower[7]  = {'z','x','c','v','b','n','m'};
    static const uint32_t r2_sym[7]    = {'*','+','!','?','$','_','\''};
    g_active_kbd_mode = mode;

    uint16_t first = 0;
    const uint32_t * r0 = (mode == 0u) ? r0_alpha : ((mode == 2u) ? r0_lower : r0_sym);
    const uint32_t * r1 = (mode == 0u) ? r1_alpha : ((mode == 2u) ? r1_lower : r1_sym);
    const uint32_t * r2 = (mode == 0u) ? r2_alpha : ((mode == 2u) ? r2_lower : r2_sym);
    uint32_t dot = (mode == 1u) ? (uint32_t)',' : (uint32_t)'.';

    for (int i = 0; i < 10; i++) {
        char nm[32]; snprintf(nm, sizeof(nm), "KBD_%c", (char)r0[i]);
        uint16_t oid = register_ctrl_packed(r0[i], silo_kbd_key_bounds(r0[i], mode), 1u, 0u, nm);
        if (i == 0) first = oid;
    }
    for (int i = 0; i < 9; i++) {
        char nm[32]; snprintf(nm, sizeof(nm), "KBD_%c", (char)r1[i]);
        register_ctrl_packed(r1[i], silo_kbd_key_bounds(r1[i], mode), 1u, 0u, nm);
    }
    register_ctrl_packed(0x0Fu, silo_kbd_key_bounds(0x0Fu, mode), 1u, 0u, "KBD_MODE");
    for (int i = 0; i < 7; i++) {
        char nm[32]; snprintf(nm, sizeof(nm), "KBD_%c", (char)r2[i]);
        register_ctrl_packed(r2[i], silo_kbd_key_bounds(r2[i], mode), 1u, 0u, nm);
    }
    register_ctrl_packed(0x08u, silo_kbd_key_bounds(0x08u, mode), 1u, 0u, "KBD_DEL");
    register_ctrl_packed(0x20u, silo_kbd_key_bounds(0x20u, mode), 1u, 0u, "KBD_SPACE");
    {
        char nm[32]; snprintf(nm, sizeof(nm), "KBD_%c", (char)dot);
        register_ctrl_packed(dot, silo_kbd_key_bounds(dot, mode), 1u, 0u, nm);
    }
    register_ctrl_packed(0x0Du, silo_kbd_key_bounds(0x0Du, mode), 1u, 0u, "KBD_SEND");
    return first;
}

static uint32_t kbd_hit_cb(uint32_t x, uint32_t y) {
    return silo_kbd_hit_test(x, y, g_active_kbd_mode);
}

/* ============================================================================
 * Structural auditVisual Engine (zero OCR, zero golden hashes)
 * ============================================================================ */

typedef uint32_t (*hit_fn_t)(uint32_t x, uint32_t y);

typedef struct {
    int total_issues;
    int occlusion_issues;
    int hit_issues;
    int chrome_issues;
    int contrast_issues;
    int erased_issues;
    int collision_issues;
    int min_contrast_x10;
    uint32_t glyphs_checked;
    uint64_t frame_hash;
} audit_summary_t;

static uint64_t fnv1a_fb_hash(void) {
    uint64_t h = 14695981039346656037ULL;
    for (uint32_t i = 0; i < FB_PIXELS; i += 7u) {
        h ^= (uint64_t)g_fb[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static void run_audit(hit_fn_t app_hit_fn, int check_contrast_45, audit_summary_t * out) {
    memset(out, 0, sizeof(*out));
    out->min_contrast_x10 = 999;

    /* 1. Blank frame check */
    uint32_t first_col = g_fb[0];
    int varied = 0;
    for (uint32_t i = 1; i < FB_PIXELS; i += 31u) {
        if (g_fb[i] != first_col) { varied = 1; break; }
    }
    out->frame_hash = fnv1a_fb_hash();
    if (!varied || out->frame_hash == 0) {
        record_issue_dedup(ISS_BLANK, "FRAME", 0, 0, FB_W, FB_H, 0, 0, 0, 0, 0,
                           "uniform or zero-hash framebuffer");
    }

    if (g_glyph_overflow > 0) {
        char d[128];
        snprintf(d, sizeof(d), "%u glyphs dropped (increase MAX_GLYPHS)", g_glyph_overflow);
        record_issue_dedup(ISS_RING_OVERFLOW, "GLYPH_RING", 0, 0, 0, 0, 0, 0, 0, 0, 0, d);
    }

    /* 2. Safe-area / punch-hole / chrome-leak / OOB checks */
    if (g_safe_top_leaks > 0) {
        char d[128];
        snprintf(d, sizeof(d), "%u primitives painted at y<%u (first %u,%u %ux%u)",
                 g_safe_top_leaks, SAFE_TOP_Y,
                 g_first_safe_x, g_first_safe_y, g_first_safe_w, g_first_safe_h);
        record_issue_dedup(ISS_SAFE_TOP, "SAFE_TOP",
                           g_first_safe_x, g_first_safe_y, g_first_safe_w, g_first_safe_h,
                           0, 0, 0, 0, 0, d);
    }
    if (g_chrome_leaks > 0) {
        char d[128];
        snprintf(d, sizeof(d), "%u primitives leaked outside layer=%u band (first %u,%u %ux%u)",
                 g_chrome_leaks, g_first_chr_layer,
                 g_first_chr_x, g_first_chr_y, g_first_chr_w, g_first_chr_h);
        record_issue_dedup(ISS_CHROME_LEAK, "CHROME_BAND",
                           g_first_chr_x, g_first_chr_y, g_first_chr_w, g_first_chr_h,
                           0, 0, 0, 0, 0, d);
    }
    if (g_oob_leaks > 0) {
        char d[128];
        snprintf(d, sizeof(d), "%u primitives exceeded 1344x2992 (first %u,%u %ux%u)",
                 g_oob_leaks, g_first_oob_x, g_first_oob_y, g_first_oob_w, g_first_oob_h);
        record_issue_dedup(ISS_OOB, "DISPLAY",
                           g_first_oob_x, g_first_oob_y, g_first_oob_w, g_first_oob_h,
                           0, 0, 0, 0, 0, d);
    }

    /* 3. Pairwise interactive control non-overlap */
    for (uint32_t i = 0; i < g_ctrl_count; i++) {
        for (uint32_t j = i + 1u; j < g_ctrl_count; j++) {
            const ctrl_t * a = &g_ctrls[i];
            const ctrl_t * b = &g_ctrls[j];
            if (rects_overlap(a->x, a->y, a->w, a->h, b->x, b->y, b->w, b->h)) {
                char d[128];
                snprintf(d, sizeof(d), "%s (%u,%u %ux%u) overlaps %s (%u,%u %ux%u)",
                         a->name, a->x, a->y, a->w, a->h, b->name, b->x, b->y, b->w, b->h);
                record_issue_dedup(ISS_CTRL_OVERLAP, a->name, a->x, a->y, a->w, a->h,
                                   0, 0, 0, 0, 0, d);
            }
        }
    }

    /* 4. checkOwnerId & checkHitMatchesPaint on every registered interactive control */
    for (uint32_t i = 0; i < g_ctrl_count; i++) {
        const ctrl_t * c = &g_ctrls[i];
        if (c->w == 0 || c->h == 0) continue;

        uint32_t cx = c->x + (c->w >> 1);
        uint32_t cy = c->y + (c->h >> 1);
        uint32_t pad_x = (c->w >= 32u) ? 8u : (c->w / 4u);
        uint32_t pad_y = (c->h >= 32u) ? 8u : (c->h / 4u);
        uint32_t pts[5][2] = {
            { cx, cy },
            { c->x + pad_x, c->y + pad_y },
            { c->x + c->w - 1u - pad_x, c->y + pad_y },
            { c->x + pad_x, c->y + c->h - 1u - pad_y },
            { c->x + c->w - 1u - pad_x, c->y + c->h - 1u - pad_y },
        };

        uint32_t owned = 0, total = 0;
        uint16_t intruder = 0;
        uint32_t intruder_cnt = 0;
        uint32_t y_end = (c->y + c->h > FB_H) ? FB_H : (c->y + c->h);
        uint32_t x_end = (c->x + c->w > FB_W) ? FB_W : (c->x + c->w);
        /* Stride 2x2 is 4x faster and still catches even tiny 4px slivers accurately */
        for (uint32_t py = c->y; py < y_end; py += 2u) {
            const uint16_t * orow = &g_owner[py * FB_W];
            for (uint32_t px = c->x; px < x_end; px += 2u) {
                uint16_t o = orow[px];
                total++;
                if (o == c->owner_id) {
                    owned++;
                } else {
                    if (intruder_cnt == 0 || (o != OWNER_BG && intruder == OWNER_BG)) {
                        intruder = o;
                    }
                    intruder_cnt++;
                }
            }
        }

        int probe_fail = 0;
        for (int p = 0; p < 5; p++) {
            uint32_t px = pts[p][0], py = pts[p][1];
            if (px < FB_W && py < FB_H && g_owner[py * FB_W + px] != c->owner_id) {
                probe_fail++;
                if (intruder_cnt == 0) intruder = g_owner[py * FB_W + px];
            }
        }

        double pct = total ? (100.0 * (double)owned / (double)total) : 0.0;
        if (owned == 0) {
            char d[128];
            snprintf(d, sizeof(d), "0%% owned at (%u,%u %ux%u); covered by %s",
                     c->x, c->y, c->w, c->h, owner_name(intruder));
            record_issue_dedup(ISS_OWNER_MISSING, c->name, c->x, c->y, c->w, c->h,
                               0, 0, 0, 0, 0, d);
        } else if (probe_fail > 0 || pct < 90.0) {
            char d[128];
            snprintf(d, sizeof(d), "%.1f%% owned (%d/5 probes stolen) at (%u,%u %ux%u); intruder=%s",
                     pct, probe_fail, c->x, c->y, c->w, c->h, owner_name(intruder));
            record_issue_dedup(ISS_OWNER_OCCLUSION, c->name, c->x, c->y, c->w, c->h,
                               0, 0, 0, 0, 0, d);
        }

        if (app_hit_fn && !c->is_overlay) {
            uint32_t got = app_hit_fn(cx, cy);
            if (got != c->hit_id) {
                char d[128];
                snprintf(d, sizeof(d), "hit(%u,%u)=%u (0x%X), expected %u (0x%X)",
                         cx, cy, got, got, c->hit_id, c->hit_id);
                record_issue_dedup(ISS_HIT_MISMATCH, c->name, c->x, c->y, c->w, c->h,
                                   0, 0, 0, 0, 0, d);
            }
        }
    }

    /* 5. Cross-owner non-space glyph collision check (pairwise with spatial y-sort skip) */
    for (uint32_t i = 0; i < g_glyph_count; i++) {
        const glyph_ev_t * a = &g_glyphs[i];
        if (a->ch == 0x20u || a->ch == 0u) continue;
        uint32_t aw = 8u * a->scale, ah = 8u * a->scale;
        for (uint32_t j = i + 1u; j < g_glyph_count; j++) {
            const glyph_ev_t * b = &g_glyphs[j];
            if (b->ch == 0x20u || b->ch == 0u) continue;
            if (a->owner_id == b->owner_id) continue;
            uint32_t bw = 8u * b->scale, bh = 8u * b->scale;
            if (rects_overlap(a->x, a->y, aw, ah, b->x, b->y, bw, bh)) {
                char d[128];
                snprintf(d, sizeof(d), "'%c' (%s) collides with '%c' (%s) at (%u,%u)",
                         (a->ch >= 32 && a->ch <= 126) ? a->ch : '?', owner_name(a->owner_id),
                         (b->ch >= 32 && b->ch <= 126) ? b->ch : '?', owner_name(b->owner_id),
                         a->x, a->y);
                record_issue_dedup(ISS_GLYPH_COLLISION, owner_name(a->owner_id),
                                   a->x, a->y, aw, ah, a->fg, a->bg, 0, a->scale, a->ch, d);
                break; /* one collision report per glyph is enough */
            }
        }
    }

    /* 6. Exact WCAG 2.1 contrast ratio & final-FB glyph survival check */
    for (uint32_t i = 0; i < g_glyph_count; i++) {
        const glyph_ev_t * g = &g_glyphs[i];
        if (g->ch == 0x20u || g->ch == 0u) continue;
        out->glyphs_checked++;

        double cr = wcag_contrast(g->fg, g->bg);
        int cx10 = (int)floor(cr * 10.0 + 1e-9);
        if (cx10 < out->min_contrast_x10) out->min_contrast_x10 = cx10;

        if (check_contrast_45 && cx10 < 45) {
            char d[128];
            snprintf(d, sizeof(d), "WCAG %.2f:1 (x10=%d < 45) fg=0x%08X bg=0x%08X ch='%c' scale=%u",
                     cr, cx10, g->fg, g->bg,
                     (g->ch >= 32 && g->ch <= 126) ? g->ch : '?', g->scale);
            record_issue_dedup(ISS_LOW_CONTRAST, owner_name(g->owner_id),
                               g->x, g->y, 8u * g->scale, 8u * g->scale,
                               g->fg, g->bg, cx10, g->scale, g->ch, d);
        }

        /* Verify at least one 'on' font bit actually survived in final g_fb with color == g->fg */
        uint8_t idx = (g->ch >= 32u && g->ch <= 126u) ? (uint8_t)(g->ch - 32u) : 0u;
        int has_on_bit = 0, seen_fg = 0;
        for (uint32_t row = 0; row < 8u && !seen_fg; row++) {
            uint8_t bits = font8x8[idx][row];
            for (uint32_t col = 0; col < 8u; col++) {
                if (bits & (0x80u >> col)) {
                    has_on_bit = 1;
                    uint32_t px = (uint32_t)g->x + col * g->scale + (g->scale >> 1);
                    uint32_t py = (uint32_t)g->y + row * g->scale + (g->scale >> 1);
                    if (px < FB_W && py < FB_H && g_fb[py * FB_W + px] == g->fg) {
                        seen_fg = 1;
                        break;
                    }
                }
            }
        }
        if (has_on_bit && (!seen_fg || g->fg == g->bg)) {
            char d[128];
            snprintf(d, sizeof(d), "glyph '%c' erased or fg==bg (fg=0x%08X bg=0x%08X) at (%u,%u)",
                     (g->ch >= 32 && g->ch <= 126) ? g->ch : '?', g->fg, g->bg, g->x, g->y);
            record_issue_dedup(ISS_GLYPH_ERASED, owner_name(g->owner_id),
                               g->x, g->y, 8u * g->scale, 8u * g->scale,
                               g->fg, g->bg, cx10, g->scale, g->ch, d);
        }
    }

    /* Tally categories */
    out->total_issues = (int)g_issue_count;
    for (uint32_t i = 0; i < g_issue_count; i++) {
        switch (g_issues[i].kind) {
            case ISS_OWNER_OCCLUSION:
            case ISS_OWNER_MISSING:
            case ISS_CTRL_OVERLAP:    out->occlusion_issues++; break;
            case ISS_HIT_MISMATCH:    out->hit_issues++; break;
            case ISS_SAFE_TOP:
            case ISS_CHROME_LEAK:
            case ISS_OOB:             out->chrome_issues++; break;
            case ISS_LOW_CONTRAST:    out->contrast_issues++; break;
            case ISS_GLYPH_ERASED:    out->erased_issues++; break;
            case ISS_GLYPH_COLLISION: out->collision_issues++; break;
            default: break;
        }
    }
}

static void print_scene_report(const char * name, int expect_fail, const char * expect_kind,
                               const audit_summary_t * sum) {
    int ok = 0;
    if (!expect_fail) {
        ok = (sum->total_issues == 0);
    } else {
        for (uint32_t i = 0; i < g_issue_count; i++) {
            if (strcmp(issue_kind_str(g_issues[i].kind), expect_kind) == 0) {
                ok = 1;
                break;
            }
        }
    }
    const char * tag = expect_fail ? (ok ? "NEG_PASS" : "NEG_FAIL") : (ok ? "PASS" : "FAIL");
    printf("[%s] %-36s glyphs=%-4u minCR=%d.%d  occ=%d hit=%d chr=%d col=%d ers=%d cr<4.5=%d  hash=%016llx\n",
           tag, name, sum->glyphs_checked,
           sum->min_contrast_x10 / 10, sum->min_contrast_x10 % 10,
           sum->occlusion_issues, sum->hit_issues, sum->chrome_issues,
           sum->collision_issues, sum->erased_issues, sum->contrast_issues,
           (unsigned long long)sum->frame_hash);

    for (uint32_t i = 0; i < g_issue_count; i++) {
        const issue_t * it = &g_issues[i];
        printf("    - %-19s %-22s (x%u) %s\n",
               issue_kind_str(it->kind), it->ctrl, it->count, it->detail);
    }
}

/* ============================================================================
 * Grounded Silo Journey Scenes
 * ============================================================================ */

static void draw_shell_chrome_std(uint32_t active_app, uint32_t unread) {
    uint16_t saved = g_explicit_owner;
    g_explicit_owner = 0;
    g_layer = LAYER_CHROME_STATUS;
    (void)silo_shell_draw_status_bar(85u, 0x1Fu, unread, 125u);
    g_layer = LAYER_CHROME_DOCK;
    (void)silo_shell_draw_dock(active_app, 0xFFu, unread);
    g_layer = LAYER_APP;
    g_explicit_owner = saved;
}

/* Overlay-first touch precedence matching pixel_main.c:19345-19353 */
static uint32_t radio_current_touch_dispatch(uint32_t x, uint32_t y) {
    if (x >= 984u && x < 1304u && y >= 294u && y < 378u) return 101u; /* HW CHIPS > */
    if (x >= 652u && x < 968u && y >= 294u && y < 378u)  return 100u; /* SETTINGS > */
    return silo_radio_hit_test(x, y);
}

/* Pre-51febfe overlay-first touch precedence matching pixel_main.c~1:18077-18086 */
static uint32_t radio_old_touch_dispatch(uint32_t x, uint32_t y) {
    if (x >= 960u && x < 1304u && y >= 286u && y < 364u) return 101u; /* HW CHIPS > */
    if (x >= 596u && x < 940u && y >= 286u && y < 364u)  return 100u; /* SETTINGS > */
    return silo_radio_hit_test(x, y);
}

static void register_radio_ctrls(uint16_t * oid_settings, uint16_t * oid_hwchips) {
    register_ctrl_packed(0u, silo_radio_btn_bounds(0u), 0u, 0u, "RADIO_FETCH_WEB");
    register_ctrl_packed(1u, silo_radio_btn_bounds(1u), 0u, 0u, "RADIO_PROBE_WIFI");
    register_ctrl_packed(2u, silo_radio_btn_bounds(2u), 0u, 0u, "RADIO_WAKE_MODEM");
    register_ctrl_packed(3u, silo_radio_btn_bounds(3u), 0u, 0u, "RADIO_LOCK_MODEM");
    register_ctrl_packed(4u, silo_radio_btn_bounds(4u), 0u, 0u, "RADIO_BOOT_LOG");
    register_ctrl_packed(5u, silo_radio_btn_bounds(5u), 0u, 0u, "RADIO_BOOT_MODEM");
    *oid_settings = register_ctrl(100u, 652u, 294u, 316u, 84u, 1u, 0u, "OVL_SETTINGS_GT");
    *oid_hwchips  = register_ctrl(101u, 984u, 294u, 320u, 84u, 1u, 0u, "OVL_HW_CHIPS_GT");
}

static void draw_radio_hw_chips_pill(uint32_t x, uint32_t y, uint32_t w, uint32_t h,
                                     uint32_t tx, uint32_t ty) {
    host_fill_rect_raw(x, y, w, h, 0xFF0E2A20u);
    host_fill_rect_raw(x, y, w, 3u, FB_GREEN);
    host_fill_rect_raw(x, y + h - 3u, w, 3u, FB_GREEN);
    host_fill_rect_raw(x, y, 3u, h, FB_GREEN);
    host_fill_rect_raw(x + w - 3u, y, 3u, h, FB_GREEN);
    host_draw_str_scaled(tx, ty, "HW CHIPS >", 3u, FB_GREEN, 0xFF0E2A20u);
}

static uint32_t settings_page0_hit(uint32_t x, uint32_t y) { return silo_settings_hit_test(0u, x, y); }
static uint32_t settings_page4_hit(uint32_t x, uint32_t y) { return silo_settings_hit_test(4u, x, y); }
static uint32_t beeper_v0_hit(uint32_t x, uint32_t y)      { return silo_beeper_v2_hit_test(0u, 0u, x, y); }
static uint32_t beeper_v1_k0_hit(uint32_t x, uint32_t y)   { return silo_beeper_v2_hit_test(1u, 0u, x, y); }
static uint32_t beeper_v1_k1_hit(uint32_t x, uint32_t y)   {
    if (y >= 1732u && y <= 1844u && x >= 1160u) return 99u; /* compose [X] */
    if (y >= 1860u && y < 2716u) return silo_kbd_hit_test(x, y, g_active_kbd_mode);
    return silo_beeper_v2_hit_test(1u, 1u, x, y);
}
static uint32_t beeper_v2_k0_hit(uint32_t x, uint32_t y)   { return silo_beeper_v2_hit_test(2u, 0u, x, y); }
static uint32_t beeper_v2_k1_hit(uint32_t x, uint32_t y)   {
    if (y >= 1732u && y <= 1844u && x >= 1160u) return 99u; /* new chat bar [X] */
    if (y >= 1860u && y < 2716u) return silo_kbd_hit_test(x, y, g_active_kbd_mode);
    return silo_beeper_v2_hit_test(2u, 1u, x, y);
}
static uint32_t call_ui_incoming_hit(uint32_t x, uint32_t y) { return silo_call_ui_hit_test_state(5u, x, y); }
static uint32_t vault_lock_bfu_hit(uint32_t x, uint32_t y) { return silo_vault_lock_hit_test_mode(0u, x, y); }
static uint32_t vault_lock_afu_hit(uint32_t x, uint32_t y) { return silo_vault_lock_hit_test_mode(1u, x, y); }

static void maybe_dump_fb_ppm(const char * env_name) {
    const char * path = getenv(env_name);
    if (!path || !path[0]) return;
    FILE * f = fopen(path, "wb");
    if (!f) {
        fprintf(stderr, "WARN: cannot open %s for PPM dump\n", path);
        return;
    }
    fprintf(f, "P6\n%u %u\n255\n", FB_W, FB_H);
    uint8_t row[FB_W * 3u];
    for (uint32_t y = 0; y < FB_H; y++) {
        const uint32_t * src = &g_fb[y * FB_W];
        for (uint32_t x = 0; x < FB_W; x++) {
            uint32_t p = src[x];
            row[x * 3u + 0u] = (uint8_t)((p >> 16) & 0xFFu);
            row[x * 3u + 1u] = (uint8_t)((p >> 8)  & 0xFFu);
            row[x * 3u + 2u] = (uint8_t)(p & 0xFFu);
        }
        if (fwrite(row, 1u, sizeof(row), f) != sizeof(row)) {
            fprintf(stderr, "WARN: short write dumping %s\n", path);
            break;
        }
    }
    fclose(f);
}

static void register_settings_home_ctrls(uint32_t flags) {
    static const char * names[8] = {
        "SET_AIRPLANE", "SET_WIFI", "SET_CELLULAR", "SET_LOCKDOWN",
        "SET_ROW_WIFI", "SET_ROW_CELL", "SET_ROW_VAULT", "SET_ROW_SECDEV"
    };
    for (uint32_t b = 0; b < 8u; b++) {
        uint8_t dis = (silo_settings_is_btn_enabled(0u, b, flags) == 0u) ? 1u : 0u;
        register_ctrl_packed(b, silo_settings_btn_bounds(0u, b), 0u, dis, names[b]);
    }
}

static void register_settings_secdev_ctrls(uint32_t flags) {
    static const char * names[4] = {
        "SEC_BACK", "SEC_LOCKDOWN", "SEC_DEV_USB", "SEC_TRIPWIRE"
    };
    for (uint32_t b = 0; b < 4u; b++) {
        uint8_t dis = (silo_settings_is_btn_enabled(4u, b, flags) == 0u) ? 1u : 0u;
        register_ctrl_packed(b, silo_settings_btn_bounds(4u, b), 0u, dis, names[b]);
    }
}

static void register_beeper_inbox_ctrls(void) {
    register_ctrl(0u, 24u,  384u, 1296u, 372u, 0u, 0u, "BPR_CHAT_0");
    register_ctrl(1u, 24u,  774u, 1296u, 372u, 0u, 0u, "BPR_CHAT_1");
    register_ctrl(2u, 24u, 1164u, 1296u, 372u, 0u, 0u, "BPR_CHAT_2");
    register_ctrl(3u, 24u, 1554u, 1296u, 372u, 0u, 0u, "BPR_CHAT_3");
    register_ctrl(4u, 24u, 1944u, 1296u, 372u, 0u, 0u, "BPR_CHAT_4");
    register_ctrl(5u, 24u, 2334u, 1296u, 372u, 0u, 0u, "BPR_CHAT_5");
    register_ctrl(6u, 1108u, 292u, 196u, 66u, 0u, 0u, "BPR_SYNC");
    register_ctrl(7u,  900u, 292u, 192u, 66u, 0u, 0u, "BPR_NEW_CHAT");
}

static void register_beeper_thread_ctrls(int kbd_open) {
    register_ctrl(0u,   32u,  292u,  200u,  66u, 0u, 0u, "BPR_BACK");
    register_ctrl(1u, 1064u,  292u,  240u,  66u, 0u, 0u, "BPR_REFRESH");
    if (!kbd_open) {
        register_ctrl(2u,   24u, 2520u, 1016u, 188u, 0u, 0u, "BPR_COMPOSE");
        register_ctrl(3u, 1060u, 2520u,  260u, 188u, 0u, 0u, "BPR_SEND");
    } else {
        register_ctrl(99u, 1170u, 1744u, 116u, 88u, 1u, 0u, "BPR_BAR_CLOSE_X");
    }
}

static void register_beeper_newchat_ctrls(int kbd_open) {
    register_ctrl(0u,   32u,  292u,  200u,  66u, 0u, 0u, "BPR_NEW_BACK");
    register_ctrl(1u, 1064u,  292u,  240u,  66u, 0u, 0u, "BPR_NEW_START");
    register_ctrl(2u,   24u,  434u,  416u, 136u, 0u, 0u, "BPR_ACCT_0");
    register_ctrl(3u,  464u,  434u,  416u, 136u, 0u, 0u, "BPR_ACCT_1");
    register_ctrl(4u,  904u,  434u,  416u, 136u, 0u, 0u, "BPR_ACCT_2");
    register_ctrl(5u,   24u,  594u,  416u, 136u, 0u, 0u, "BPR_ACCT_3");
    register_ctrl(6u,  464u,  594u,  416u, 136u, 0u, 0u, "BPR_ACCT_4");
    register_ctrl(7u,  904u,  594u,  416u, 136u, 0u, 0u, "BPR_ACCT_5");
    register_ctrl(8u,   24u,  820u, 1296u, 200u, 0u, 0u, "BPR_NEW_RECIP");
    register_ctrl(9u,   24u, 1120u, 1296u, 200u, 0u, 0u, "BPR_NEW_MSG");
    if (!kbd_open) {
        register_ctrl(10u, 24u, 2500u, 1296u, 200u, 0u, 0u, "BPR_NEW_START_BIG");
    } else {
        register_ctrl(99u, 1170u, 1744u, 116u, 88u, 1u, 0u, "BPR_BAR_CLOSE_X");
    }
}

static void register_phone_dialer_ctrls(void) {
    /* Exact SiloPhoneUi.lean:80-129 geometry (cross-checked via silo_ui_hit_test) */
    static const struct { uint32_t k, x, y, w, h; const char * nm; } keys[16] = {
        { 1u,  64u,  720u, 376u, 312u, "DIAL_1" },
        { 2u, 484u,  720u, 376u, 312u, "DIAL_2" },
        { 3u, 904u,  720u, 376u, 312u, "DIAL_3" },
        { 4u,  64u, 1072u, 376u, 312u, "DIAL_4" },
        { 5u, 484u, 1072u, 376u, 312u, "DIAL_5" },
        { 6u, 904u, 1072u, 376u, 312u, "DIAL_6" },
        { 7u,  64u, 1424u, 376u, 312u, "DIAL_7" },
        { 8u, 484u, 1424u, 376u, 312u, "DIAL_8" },
        { 9u, 904u, 1424u, 376u, 312u, "DIAL_9" },
        {10u,  64u, 1776u, 376u, 312u, "DIAL_STAR" },
        { 0u, 484u, 1776u, 376u, 312u, "DIAL_0" },
        {11u, 904u, 1776u, 376u, 312u, "DIAL_HASH" },
        {12u,  64u, 2152u, 586u, 260u, "DIAL_CALL" },
        {13u, 694u, 2152u, 586u, 260u, "DIAL_DEL" },
        {14u,  64u, 2456u, 586u, 260u, "DIAL_VAULT" },
        {15u, 694u, 2456u, 586u, 260u, "DIAL_FASTBOOT" },
    };
    for (int i = 0; i < 16; i++) {
        register_ctrl(keys[i].k, keys[i].x, keys[i].y, keys[i].w, keys[i].h, 0u, 0u, keys[i].nm);
    }
}

static void register_vault_lock_ctrls(int is_afu) {
    static const char * names[15] = {
        "LK_0", "LK_1", "LK_2", "LK_3", "LK_4", "LK_5", "LK_6", "LK_7", "LK_8", "LK_9",
        "LK_CLR", "LK_DEL", "LK_UNLOCK", "LK_HARD_LOCK", "LK_UDFPS"
    };
    for (uint32_t k = 0; k < 15u; k++) {
        /* In BFU mode, HARD LOCK (13) is suppressed by silo_vault_lock_hit_test_mode(0,...) -> 0xFF */
        uint32_t expected_hit = (!is_afu && k == 13u) ? 0xFFu : k;
        register_ctrl_packed(expected_hit, silo_vault_lock_btn_bounds(k), 0u,
                             (!is_afu && k == 13u) ? 1u : 0u, names[k]);
    }
}

static void register_vault_app_ctrls(void) {
    /* Exact SiloVault.lean:715-745 geometry (cross-checked via silo_vault_hit_test) */
    static const struct { uint32_t k, x, y, w, h; const char * nm; } keys[15] = {
        { 1u,  64u, 1100u, 376u, 264u, "VLT_1" },
        { 2u, 484u, 1100u, 376u, 264u, "VLT_2" },
        { 3u, 904u, 1100u, 376u, 264u, "VLT_3" },
        { 4u,  64u, 1396u, 376u, 264u, "VLT_4" },
        { 5u, 484u, 1396u, 376u, 264u, "VLT_5" },
        { 6u, 904u, 1396u, 376u, 264u, "VLT_6" },
        { 7u,  64u, 1692u, 376u, 264u, "VLT_7" },
        { 8u, 484u, 1692u, 376u, 264u, "VLT_8" },
        { 9u, 904u, 1692u, 376u, 264u, "VLT_9" },
        {10u,  64u, 1988u, 376u, 264u, "VLT_CLR" },
        { 0u, 484u, 1988u, 376u, 264u, "VLT_0" },
        {11u, 904u, 1988u, 376u, 264u, "VLT_DEL" },
        {12u,  64u, 2310u, 376u, 320u, "VLT_VERIFY" },
        {13u, 484u, 2310u, 376u, 320u, "VLT_LOCK" },
        {14u, 904u, 2310u, 376u, 320u, "VLT_HASH_GPT" },
    };
    for (int i = 0; i < 15; i++) {
        register_ctrl(keys[i].k, keys[i].x, keys[i].y, keys[i].w, keys[i].h, 0u, 0u, keys[i].nm);
    }
}

/* ============================================================================
 * Main Canary Runner
 * ============================================================================ */

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1e6;
}

int main(void) {
    double t0 = now_ms();
    int hard_failures = 0;      /* occlusion / hit-mismatch / chrome-leak / negative-control failures */
    int contrast_findings = 0;  /* scenes with WCAG < 4.5:1 findings (reported clearly) */
    audit_summary_t sum;

    printf("=== Silo Real-Framebuffer Structural Occlusion & Contrast Canary ===\n");
    printf("FB=%ux%u ARGB8888 (%.2f MiB) + ownerId 16-bit (%.2f MiB) + glyph ring (%u slots)\n\n",
           FB_W, FB_H,
           (double)(FB_PIXELS * sizeof(uint32_t)) / (1024.0 * 1024.0),
           (double)(FB_PIXELS * sizeof(uint16_t)) / (1024.0 * 1024.0),
           MAX_GLYPHS);

    /* 1. SiloRadioUi + pixel_main.c (CURRENT 51febfe non-overlapping header) */
    {
        uint16_t oid_s = 0, oid_h = 0;
        scene_reset(LAYER_APP, 0u);
        register_radio_ctrls(&oid_s, &oid_h);
        (void)silo_shell_draw_app_bg();
        (void)silo_radio_draw(0x5DB8D822u, 200u, 4u, (1ULL << 63) | 0x14E4u, (1ULL << 63) | 0x144Du, 1u, 0xFFu);
        g_layer = LAYER_OVERLAY;
        g_explicit_owner = oid_s;
        host_settings_draw_pill(652u, 294u, 316u, 84u, "SETTINGS >", 3u, 0xFF33280Eu, FB_AMBER, FB_AMBER);
        g_explicit_owner = oid_h;
        draw_radio_hw_chips_pill(984u, 294u, 320u, 84u, 1024u, 324u);
        g_explicit_owner = 0;
        draw_shell_chrome_std(4u, 2u);
        run_audit(radio_current_touch_dispatch, 1, &sum);
        print_scene_report("radio-current-51febfe", 0, NULL, &sum);
        if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
        if (sum.contrast_issues) contrast_findings++;
    }

    /* 2. SiloRadioUi + pixel_main.c WITH LTE IP banner (g_cell_data_up=1) */
    {
        uint16_t oid_s = 0, oid_h = 0;
        scene_reset(LAYER_APP, 0u);
        register_radio_ctrls(&oid_s, &oid_h);
        (void)silo_shell_draw_app_bg();
        (void)silo_radio_draw(0x5DB8D822u, 200u, 4u, (1ULL << 63) | 0x14E4u, (1ULL << 63) | 0x144Du, 1u, 0xFFu);
        g_layer = LAYER_OVERLAY;
        g_explicit_owner = oid_s;
        host_settings_draw_pill(652u, 294u, 316u, 84u, "SETTINGS >", 3u, 0xFF33280Eu, FB_AMBER, FB_AMBER);
        g_explicit_owner = oid_h;
        draw_radio_hw_chips_pill(984u, 294u, 320u, 84u, 1024u, 324u);
        g_explicit_owner = OWNER_OVERLAY_MISC;
        host_fill_rect_raw(616u, 1942u, 668u, 38u, 0xFF0A3327u);
        host_draw_str_scaled(632u, 1953u, "LTE 255.255.255.255 PING 9999ms DNS OK", 2u, FB_GREEN, 0xFF0A3327u);
        g_explicit_owner = 0;
        draw_shell_chrome_std(4u, 2u);
        run_audit(radio_current_touch_dispatch, 1, &sum);
        print_scene_report("radio-current-with-lte-banner", 0, NULL, &sum);
        if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
        if (sum.contrast_issues) contrast_findings++;
    }

    /* 3. PLANTED-DEFECT NEGATIVE CONTROL: pre-51febfe SiloRadioUi btnBootLog occlusion!
     *    Old btnBootLog (920..1304, 294..378) painted over by old SETTINGS > (596..940, 286..364)
     *    and old HW CHIPS > (960..1304, 286..364). Must deterministically FAIL occlusion + hit! */
    {
        scene_reset(LAYER_APP, 0u);
        register_ctrl_packed(0u, silo_radio_btn_bounds(0u), 0u, 0u, "RADIO_FETCH_WEB");
        register_ctrl_packed(1u, silo_radio_btn_bounds(1u), 0u, 0u, "RADIO_PROBE_WIFI");
        register_ctrl_packed(2u, silo_radio_btn_bounds(2u), 0u, 0u, "RADIO_WAKE_MODEM");
        register_ctrl_packed(3u, silo_radio_btn_bounds(3u), 0u, 0u, "RADIO_LOCK_MODEM");
        uint16_t oid_old_bootlog = register_ctrl(4u, 920u, 294u, 384u, 84u, 0u, 0u, "OLD_RADIO_BOOT_LOG");
        register_ctrl_packed(5u, silo_radio_btn_bounds(5u), 0u, 0u, "RADIO_BOOT_MODEM");
        uint16_t oid_old_set = register_ctrl(100u, 596u, 286u, 344u, 78u, 1u, 0u, "OLD_SETTINGS_GT");
        uint16_t oid_old_hwc = register_ctrl(101u, 960u, 286u, 344u, 78u, 1u, 0u, "OLD_HW_CHIPS_GT");
        (void)silo_shell_draw_app_bg();
        (void)silo_radio_draw(0x5DB8D822u, 200u, 4u, 0ULL, 0ULL, 0u, 0xFFu);
        /* Simulate pre-51febfe btnBootLog painting at (920,294,384,84) */
        g_explicit_owner = oid_old_bootlog;
        host_settings_draw_pill(920u, 294u, 384u, 84u, "< BOOT LOG", 3u, 0xFF152238u, FB_WHITE, 0xFF23344Eu);
        /* Now old pixel_main.c paints SETTINGS > and HW CHIPS > directly on top! */
        g_layer = LAYER_OVERLAY;
        g_explicit_owner = oid_old_set;
        host_settings_draw_pill(596u, 286u, 344u, 78u, "SETTINGS >", 3u, 0xFF33280Eu, FB_AMBER, FB_AMBER);
        g_explicit_owner = oid_old_hwc;
        draw_radio_hw_chips_pill(960u, 286u, 344u, 78u, 994u, 314u);
        g_explicit_owner = 0;
        draw_shell_chrome_std(4u, 0u);
        run_audit(radio_old_touch_dispatch, 1, &sum);
        print_scene_report("NEG-pre-51febfe-btnBootLog-occl", 1, "OWNER_OCCLUSION", &sum);
        if (sum.occlusion_issues == 0 || sum.hit_issues == 0) {
            fprintf(stderr, "FATAL: Negative control failed to catch pre-51febfe btnBootLog occlusion!\n");
            hard_failures++;
        }
    }

    /* 4. PLANTED-DEFECT NEGATIVE CONTROL: chrome leak + low contrast (1.08:1) */
    {
        scene_reset(LAYER_APP, 0u);
        (void)silo_shell_draw_app_bg();
        host_fill_rect_raw(100u, 200u, 120u, 40u, FB_RED); /* leak into status bar! */
        host_draw_str_scaled(100u, 400u, "LOW", 3u, 0xFF182235u, 0xFF10192Bu); /* ~1.1:1 */
        run_audit(NULL, 1, &sum);
        print_scene_report("NEG-chrome-leak-and-low-cr", 1, "CHROME_LEAK", &sum);
        if (sum.chrome_issues == 0 || sum.contrast_issues == 0) {
            fprintf(stderr, "FATAL: Negative control failed to catch chrome leak / low contrast!\n");
            hard_failures++;
        }
    }

    /* 5. SiloSettingsUi Home (default: Wi-Fi ON, Cell ON, Airplane OFF, Lockdown OFF) */
    {
        uint32_t flags = 0x02u | 0x04u;
        scene_reset(LAYER_APP, 0u);
        register_settings_home_ctrls(flags);
        (void)silo_shell_draw_app_bg();
        (void)silo_settings_draw_home(flags, 0xFFu);
        draw_shell_chrome_std(4u, 0u);
        run_audit(settings_page0_hit, 1, &sum);
        print_scene_report("settings-home-default", 0, NULL, &sum);
        if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
        if (sum.contrast_issues) contrast_findings++;
    }

    /* 6. SiloSettingsUi Home (Airplane ON + Lockdown ON -> Wi-Fi/Cell disabled) */
    {
        uint32_t flags = 0x01u | 0x02u | 0x04u | 0x08u;
        scene_reset(LAYER_APP, 0u);
        register_settings_home_ctrls(flags);
        (void)silo_shell_draw_app_bg();
        (void)silo_settings_draw_home(flags, 0xFFu);
        draw_shell_chrome_std(4u, 0u);
        run_audit(settings_page0_hit, 1, &sum);
        print_scene_report("settings-home-airplane-lockdown", 0, NULL, &sum);
        if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
        if (sum.contrast_issues) contrast_findings++;
    }

    /* 7. SiloSettingsUi Sec/Dev (Prod, Lockdown ON, S2MPU mixed) */
    {
        uint32_t flags = 0x08u;
        uint32_t s2 = (1u) | (1u << 2) | (0u << 4) | (2u << 6) | (3u << 8); /* DENY/DENY/OFF/CAGE/OPEN */
        scene_reset(LAYER_APP, 0u);
        register_settings_secdev_ctrls(flags);
        (void)silo_shell_draw_app_bg();
        (void)silo_settings_draw_sec_dev(flags, s2, 1234u, 5678u, 0u, 0u, 0xFFu);
        draw_shell_chrome_std(4u, 0u);
        run_audit(settings_page4_hit, 1, &sum);
        print_scene_report("settings-secdev-prod", 0, NULL, &sum);
        if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
        if (sum.contrast_issues) contrast_findings++;
    }

    /* 8. SiloSettingsUi Sec/Dev (Dev ON + Tripped) */
    {
        uint32_t flags = 0x08u | 0x10u | 0x20u;
        uint32_t s2 = (1u) | (1u << 2) | (1u << 4) | (1u << 6) | (3u << 8);
        scene_reset(LAYER_APP, 0u);
        register_settings_secdev_ctrls(flags);
        (void)silo_shell_draw_app_bg();
        (void)silo_settings_draw_sec_dev(flags, s2, 42u, 99u, 1u, 0xDEADBEEFu, 0xFFu);
        draw_shell_chrome_std(4u, 0u);
        run_audit(settings_page4_hit, 1, &sum);
        print_scene_report("settings-secdev-dev-tripped", 0, NULL, &sum);
        if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
        if (sum.contrast_issues) contrast_findings++;
    }

    /* 9. SiloBeeper v3 Inbox (populated: + NEW, SYNC, 6 cards) */
    beeper_seed_fixtures();
    {
        uint32_t uif = silo_beeper_pack_ui_flags(0x03u, 1u);
        scene_reset(LAYER_APP, 0u);
        register_beeper_inbox_ctrls();
        (void)silo_beeper_draw_inbox_v2(uif, 0u, 0xFFu, 6u);
        draw_shell_chrome_std(1u, 6u);
        run_audit(beeper_v0_hit, 1, &sum);
        print_scene_report("beeper-v3-inbox-populated", 0, NULL, &sum);
        if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
        if (sum.contrast_issues) contrast_findings++;
    }

    /* 10. SiloBeeper v3 Inbox (empty state / NEED TOKEN) */
    {
        beeper_clear_fixtures();
        uint32_t uif = silo_beeper_pack_ui_flags(0x01u, 4u);
        scene_reset(LAYER_APP, 0u);
        register_beeper_inbox_ctrls();
        (void)silo_beeper_draw_inbox_v2(uif, 0u, 0xFFu, 0u);
        draw_shell_chrome_std(1u, 0u);
        run_audit(beeper_v0_hit, 1, &sum);
        print_scene_report("beeper-v3-inbox-empty-401", 0, NULL, &sum);
        if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
        if (sum.contrast_issues) contrast_findings++;
    }

    /* 11. SiloBeeper v3 Thread View (keyboard closed, 6 bubbles) */
    beeper_seed_fixtures();
    {
        uint32_t uif = silo_beeper_pack_ui_flags(0x03u, 1u);
        scene_reset(LAYER_APP, 0u);
        register_beeper_thread_ctrls(0);
        (void)silo_beeper_draw_thread_v2(0u, uif, 0xFFu, 0u, 0u);
        draw_shell_chrome_std(1u, 2u);
        run_audit(beeper_v1_k0_hit, 1, &sum);
        print_scene_report("beeper-v3-thread-kbd-closed", 0, NULL, &sum);
        if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
        if (sum.contrast_issues) contrast_findings++;
    }

    /* 12. SiloBeeper v3 Thread View + compose bar + SiloKeyboard (modes 0/2/1) */
    for (uint32_t km = 0; km < 3u; km++) {
        uint32_t uif = silo_beeper_pack_ui_flags(0x03u, 1u);
        char nm[40];
        snprintf(nm, sizeof(nm), "beeper-v3-thread-kbd-mode%u", km);
        scene_reset(LAYER_APP, 0u);
        register_beeper_thread_ctrls(1);
        register_kbd_ctrls(km);
        (void)silo_beeper_draw_thread_v2(0u, uif, 0xFFu, 1u, 2u);
        g_layer = LAYER_OVERLAY;
        g_explicit_owner = OWNER_KBD_BG;
        host_fill_rect_raw(0u, 1732u, FB_W, 2732u - 1732u, FB_BG);
        host_beeper_draw_bar("S0> ", "OK", 2u);
        g_explicit_owner = 0;
        (void)silo_kbd_draw(km, 0xFFu);
        draw_shell_chrome_std(1u, 2u);
        run_audit(beeper_v1_k1_hit, 1, &sum);
        /* Also verify every keyboard key hits itself via silo_kbd_hit_test */
        for (uint32_t i = 0; i < g_ctrl_count; i++) {
            if (g_ctrls[i].is_overlay && strncmp(g_ctrls[i].name, "KBD_", 4) == 0) {
                uint32_t cx = g_ctrls[i].x + (g_ctrls[i].w >> 1);
                uint32_t cy = g_ctrls[i].y + (g_ctrls[i].h >> 1);
                if (kbd_hit_cb(cx, cy) != g_ctrls[i].hit_id) {
                    fprintf(stderr, "FATAL: %s kbd hit mismatch\n", g_ctrls[i].name);
                    hard_failures++;
                }
            }
        }
        print_scene_report(nm, 0, NULL, &sum);
        if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
        if (sum.contrast_issues) contrast_findings++;
    }

    /* 13. SiloBeeper v3 Screen 2 (+ NEW Chat, keyboard closed) */
    {
        uint32_t uif = silo_beeper_pack_ui_flags(0x03u, 1u);
        scene_reset(LAYER_APP, 0u);
        register_beeper_newchat_ctrls(0);
        (void)silo_beeper_draw_new_chat_v3(0u, 0u, uif, 0xFFu, 0u, 17u, 18u);
        draw_shell_chrome_std(1u, 2u);
        run_audit(beeper_v2_k0_hit, 1, &sum);
        print_scene_report("beeper-v3-newchat-kbd-closed", 0, NULL, &sum);
        if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
        if (sum.contrast_issues) contrast_findings++;
    }

    /* 14. SiloBeeper v3 Screen 2 (+ NEW Chat + new_chat_bar + SiloKeyboard mode 0) */
    {
        uint32_t uif = silo_beeper_pack_ui_flags(0x03u, 1u);
        scene_reset(LAYER_APP, 0u);
        register_beeper_newchat_ctrls(1);
        register_kbd_ctrls(0u);
        (void)silo_beeper_draw_new_chat_v3(0u, 0u, uif, 0xFFu, 1u, 17u, 18u);
        g_layer = LAYER_OVERLAY;
        g_explicit_owner = OWNER_KBD_BG;
        host_fill_rect_raw(0u, 1732u, FB_W, 2732u - 1732u, FB_BG);
        host_beeper_draw_bar("TO> ", "alice@example.org", 17u);
        g_explicit_owner = 0;
        (void)silo_kbd_draw(0u, 0xFFu);
        draw_shell_chrome_std(1u, 2u);
        run_audit(beeper_v2_k1_hit, 1, &sum);
        print_scene_report("beeper-v3-newchat-kbd-open", 0, NULL, &sum);
        if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
        if (sum.contrast_issues) contrast_findings++;
    }

    /* 15. SiloPhoneUi Dialer + SiloShell chrome */
    {
        uint64_t st = 0;
        st = silo_ui_dial_step(st, 5u);
        st = silo_ui_dial_step(st, 5u);
        st = silo_ui_dial_step(st, 5u);
        st = silo_ui_dial_step(st, 1u);
        st = silo_ui_dial_step(st, 2u);
        st = silo_ui_dial_step(st, 3u);
        st = silo_ui_dial_step(st, 4u);
        scene_reset(LAYER_FULLSCREEN, 0u);
        register_phone_dialer_ctrls();
        (void)silo_ui_draw_dialer(85u, 0x07u, silo_ui_dial_state_buf(st),
                                  silo_ui_dial_state_len(st), 0xFFu, 0u, 0u);
        draw_shell_chrome_std(0u, 0u);
        run_audit(silo_ui_hit_test, 1, &sum);
        print_scene_report("phone-dialer", 0, NULL, &sum);
        if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
        if (sum.contrast_issues) contrast_findings++;
    }

    /* 16. SiloCallUi active call */
    {
        uint64_t st = 0;
        st = silo_ui_dial_step(st, 5u);
        st = silo_ui_dial_step(st, 5u);
        st = silo_ui_dial_step(st, 5u);
        st = silo_ui_dial_step(st, 1u);
        st = silo_ui_dial_step(st, 2u);
        st = silo_ui_dial_step(st, 3u);
        st = silo_ui_dial_step(st, 4u);
        scene_reset(LAYER_APP, 0u);
        register_ctrl_packed(0u, silo_call_ui_btn_bounds(0u), 0u, 0u, "CALL_MUTE");
        register_ctrl_packed(1u, silo_call_ui_btn_bounds(1u), 0u, 0u, "CALL_SPEAKER");
        register_ctrl_packed(2u, silo_call_ui_btn_bounds(2u), 0u, 0u, "CALL_DTMF");
        register_ctrl_packed(3u, silo_call_ui_btn_bounds(3u), 0u, 0u, "CALL_END");
        (void)silo_call_ui_draw(3u, 0u, silo_ui_dial_state_buf(st),
                                silo_ui_dial_state_len(st), 83u, 142u, 9u, 0x02u, 0xFFu);
        draw_shell_chrome_std(0u, 0u);
        run_audit(silo_call_ui_hit_test, 1, &sum);
        print_scene_report("call-ui-active", 0, NULL, &sum);
        if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
        if (sum.contrast_issues) contrast_findings++;
    }

    /* 16b. SiloCallUi incoming call (caller ID + ANSWER/DECLINE, unpressed/pressed/unknown) */
    {
        uint64_t st = 0;
        st = silo_ui_dial_step(st, 5u);
        st = silo_ui_dial_step(st, 5u);
        st = silo_ui_dial_step(st, 5u);
        st = silo_ui_dial_step(st, 0u);
        st = silo_ui_dial_step(st, 1u);
        st = silo_ui_dial_step(st, 9u);
        st = silo_ui_dial_step(st, 9u);
        static const struct {
            const char * name;
            uint32_t has_caller;
            uint32_t pressed;
            const char * dump_env;
        } cases[4] = {
            { "call-ui-incoming",                 1u, 0xFFu, "SILO_CANARY_DUMP_INCOMING_PPM" },
            { "call-ui-incoming-answer-pressed",  1u, 4u,    NULL },
            { "call-ui-incoming-decline-pressed", 1u, 5u,    NULL },
            { "call-ui-incoming-unknown",         0u, 0xFFu, NULL },
        };
        for (int ci = 0; ci < 4; ci++) {
            uint64_t dbuf = cases[ci].has_caller ? silo_ui_dial_state_buf(st) : 0ULL;
            uint32_t dlen = cases[ci].has_caller ? silo_ui_dial_state_len(st) : 0u;
            scene_reset(LAYER_APP, 0u);
            register_ctrl_packed(4u, silo_call_ui_btn_bounds(4u), 0u, 0u, "CALL_ANSWER");
            register_ctrl_packed(5u, silo_call_ui_btn_bounds(5u), 0u, 0u, "CALL_DECLINE");
            (void)silo_call_ui_draw(5u, 0u, dbuf, dlen, 2u, 0u, 0u, 0u, cases[ci].pressed);
            draw_shell_chrome_std(0u, 0u);
            if (cases[ci].dump_env) maybe_dump_fb_ppm(cases[ci].dump_env);
            run_audit(call_ui_incoming_hit, 1, &sum);
            print_scene_report(cases[ci].name, 0, NULL, &sum);
            if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
            if (sum.contrast_issues) contrast_findings++;
        }
    }

    /* 17. SiloHwDash + pixel_main.c footer strip */
    {
        scene_reset(LAYER_APP, 0u);
        register_ctrl_packed(0u, silo_hwdash_btn_bounds(0u), 0u, 0u, "HWDASH_PROBE_CHIPS");
        register_ctrl_packed(1u, silo_hwdash_btn_bounds(1u), 0u, 0u, "HWDASH_RADIO_NET");
        register_ctrl_packed(2u, silo_hwdash_btn_bounds(2u), 0u, 0u, "HWDASH_BOOT_LOG");
        (void)silo_shell_draw_app_bg();
        (void)silo_hwdash_draw(0x01553FFFu, 3u, 0ULL, 0ULL, 0ULL, 4120u, 320u, 285u, 0xFFu);
        g_layer = LAYER_OVERLAY;
        g_explicit_owner = OWNER_OVERLAY_MISC;
        host_fill_rect_raw(36u, 2688u, 1272u, 36u, 0xFF0A141Cu);
        host_draw_str_scaled(52u, 2698u, "MIC DMIC1/2/3: ON (3/3)", 2u, FB_GREEN, 0xFF0A141Cu);
        host_draw_str_scaled(480u, 2698u, "AOC PD: ON", 2u, FB_CYAN, 0xFF0A141Cu);
        host_draw_str_scaled(740u, 2698u, "48 PURE-LEAN4 DRIVERS", 2u, FB_CYAN, 0xFF0A141Cu);
        g_explicit_owner = 0;
        draw_shell_chrome_std(4u, 0u);
        run_audit(silo_hwdash_hit_test, 1, &sum);
        print_scene_report("hwdash-14chip-matrix", 0, NULL, &sum);
        if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
        if (sum.contrast_issues) contrast_findings++;
    }

    /* 18. SiloVault BFU Lock Screen (mode=0, PIN pad 0..14) */
    {
        uint32_t clk = silo_vault_pack_clock(1u, 1u, 14u, 30u);
        uint32_t dt  = silo_vault_pack_date(2026u, 12u, 14u);
        scene_reset(LAYER_FULLSCREEN, 1u);
        register_vault_lock_ctrls(0);
        (void)silo_vault_lock_draw(0u, 4u, 0u, 0u, clk, dt, 0xFFu);
        run_audit(vault_lock_bfu_hit, 1, &sum);
        print_scene_report("vault-bfu-lock", 0, NULL, &sum);
        if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
        if (sum.contrast_issues) contrast_findings++;
    }

    /* 19. SiloVault AFU Lock Screen (mode=1, all 15 controls active) */
    {
        uint32_t clk = silo_vault_pack_clock(1u, 2u, 14u, 30u);
        uint32_t dt  = silo_vault_pack_date(2026u, 12u, 14u);
        scene_reset(LAYER_FULLSCREEN, 1u);
        register_vault_lock_ctrls(1);
        (void)silo_vault_lock_draw(1u, 0u, 0u, 1u, clk, dt, 0xFFu);
        run_audit(vault_lock_afu_hit, 1, &sum);
        print_scene_report("vault-afu-lock", 0, NULL, &sum);
        if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
        if (sum.contrast_issues) contrast_findings++;
    }

    /* 20. SiloVault In-Shell PIN Pad */
    {
        scene_reset(LAYER_APP, 0u);
        register_vault_app_ctrls();
        (void)silo_shell_draw_app_bg();
        (void)silo_vault_draw(0u, 4u, 0x12345678u, 0xABCDEF0123456789ULL, 3u, 0xFFu);
        draw_shell_chrome_std(3u, 0u);
        run_audit(silo_vault_hit_test, 1, &sum);
        print_scene_report("vault-app-locked", 0, NULL, &sum);
        if (sum.occlusion_issues || sum.hit_issues || sum.chrome_issues || sum.collision_issues || sum.erased_issues) hard_failures++;
        if (sum.contrast_issues) contrast_findings++;
    }

    double elapsed_ms = now_ms() - t0;
    printf("\n=== Summary: elapsed=%.1f ms  structural_failures=%d  scenes_with_wcag_lt_4.5=%d ===\n",
           elapsed_ms, hard_failures, contrast_findings);
    /* Sanity-check dock hit-test symmetry */
    for (uint32_t a = 0; a < 5u; a++) {
        uint32_t cx = 24u + a * 264u + 120u;
        uint32_t cy = 2762u + 86u;
        if (silo_shell_dock_hit_test(cx, cy) != a) {
            fprintf(stderr, "FATAL: dock hit mismatch for app %u\n", a);
            hard_failures++;
        }
    }
    return (hard_failures == 0 && contrast_findings == 0) ? 0 : (hard_failures ? 1 : 3);
}
