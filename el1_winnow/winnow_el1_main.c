/* Freestanding PIE EL1 Host for Winnow Wallet (`WinnowEl1` + `WinnowApp` + `ln_fb_core`) */
#include <stdint.h>
#include <stddef.h>
#include "lean/lean.h"
#include "ln_fb_core.h"
#include "ln_unikernel_wire.h"

#define WINNOW_INIT_MAGIC    0x57494E3130303031ULL /* "WIN10001" */
#define ACT_BACK_TO_SILO     27ULL

#define WINNOW_HEAP_END_OFF  0x00C80000ULL /* ~9.7 MiB Perceus heap; 512 KiB stack -> 0x00D00000 */
#define FB_ARENA_OFFSET      0x00D00000ULL /* 13 MiB + ~18 MiB FB arena fits within 32 MiB guestSize */
#define FB_STR_ARENA_CAP     65536u
#define FB_GLYPH_CACHE_BYTES (1024u * 1024u)
#define WINNOW_JSON_BUF_CAP  32768u

extern uint8_t _el1_bss_end[];

extern volatile uintptr_t g_winnow_shared_base;
extern volatile uint8_t   g_winnow_exit_requested;

extern lean_object * initialize_winnow__el1_WinnowEl1(uint8_t builtin);
extern lean_object * ln_uk_init_state(void);
extern lean_object * ln_uk_view_wire(lean_object * st);
extern lean_object * ln_uk_dispatch(lean_object * v, lean_object * path, lean_object * ev);
extern lean_object * ln_uk_step_state(lean_object * st, lean_object * v, lean_object * msg);
extern lean_object * ln_uk_open_kbd(lean_object * st, lean_object * v, lean_object * path, lean_object * cur_val);
extern uint8_t       ln_uk_kbd_active(lean_object * st);
extern lean_object * ln_uk_kbd_path(lean_object * st);
extern lean_object * ln_uk_key_event(lean_object * st, lean_object * v, lean_object * raw);
extern uint64_t      ln_uk_boot_self_test(void);

/* Persistent across warm shm[64]==1 re-entry; cleared on cold boot */
uint64_t g_winnow_init_magic = 0ULL;

static lean_object *     g_state = NULL;
static lean_object *     g_view  = NULL;
static uint64_t          g_vp_packed = 0ULL;
static ln_fb_ctx_t       g_fb_ctx;
static ln_fb_config_t    g_fb_cfg;
static char              g_json_buf[WINNOW_JSON_BUF_CAP];

void * memcpy(void * dst, const void * src, size_t n) {
    uint8_t * d = (uint8_t *)dst;
    const uint8_t * s = (const uint8_t *)src;
    if ((((uintptr_t)d | (uintptr_t)s) & 7u) == 0u) {
        uint64_t * d64 = (uint64_t *)d;
        const uint64_t * s64 = (const uint64_t *)s;
        size_t q = n >> 3;
        for (size_t i = 0u; i < q; i++) d64[i] = s64[i];
        d += q << 3;
        s += q << 3;
        n &= 7u;
    }
    for (size_t i = 0u; i < n; i++) d[i] = s[i];
    return dst;
}

void * memset(void * dst, int c, size_t n) {
    uint8_t * d = (uint8_t *)dst;
    uint8_t b = (uint8_t)c;
    while (n > 0u && (((uintptr_t)d & 7u) != 0u)) {
        *d++ = b;
        n--;
    }
    if (n >= 8u) {
        uint64_t w = (uint64_t)b * 0x0101010101010101ULL;
        uint64_t * d64 = (uint64_t *)d;
        size_t q = n >> 3;
        for (size_t i = 0u; i < q; i++) d64[i] = w;
        d += q << 3;
        n &= 7u;
    }
    for (size_t i = 0u; i < n; i++) d[i] = b;
    return dst;
}

void * memmove(void * dst, const void * src, size_t n) {
    uint8_t * d = (uint8_t *)dst;
    const uint8_t * s = (const uint8_t *)src;
    if (d == s || n == 0u) return dst;
    if (d < s) return memcpy(dst, src, n);
    d += n; s += n;
    if ((((uintptr_t)d | (uintptr_t)s) & 7u) == 0u) {
        size_t q = n >> 3;
        for (size_t i = 0u; i < q; i++) {
            d -= 8u; s -= 8u;
            *(uint64_t *)d = *(const uint64_t *)s;
        }
        n &= 7u;
    }
    for (size_t i = 0u; i < n; i++) *--d = *--s;
    return dst;
}

static int str_eq_c(const char * a, const char * b) {
    while (*a && *b) {
        if (*a != *b) return 0;
        a++; b++;
    }
    return *a == *b;
}

static uintptr_t align16(uintptr_t addr) {
    return (addr + (uintptr_t)15u) & ~(uintptr_t)15u;
}

static uint64_t call_hvc(uint64_t op, uint64_t a0, uint64_t a1, uint64_t a2) {
    register uint64_t x0 __asm__("x0") = op;
    register uint64_t x1 __asm__("x1") = a0;
    register uint64_t x2 __asm__("x2") = a1;
    register uint64_t x3 __asm__("x3") = a2;
    __asm__ __volatile__("hvc #0" : "+r"(x0) : "r"(x1), "r"(x2), "r"(x3) : "memory");
    return x0;
}

static uint64_t fnv1a64(const void * data, size_t len) {
    const uint8_t * p = (const uint8_t *)data;
    uint64_t h = 14695981039346656037ULL;
    size_t i = 0u;
    if ((((uintptr_t)p & 7u) == 0u) && len >= 8u) {
        for (; i + 8u <= len; i += 8u) {
            uint64_t w = *(const uint64_t *)(p + i);
            h ^= (w & 0xFFu);         h *= 1099511628211ULL;
            h ^= ((w >> 8) & 0xFFu);  h *= 1099511628211ULL;
            h ^= ((w >> 16) & 0xFFu); h *= 1099511628211ULL;
            h ^= ((w >> 24) & 0xFFu); h *= 1099511628211ULL;
            h ^= ((w >> 32) & 0xFFu); h *= 1099511628211ULL;
            h ^= ((w >> 40) & 0xFFu); h *= 1099511628211ULL;
            h ^= ((w >> 48) & 0xFFu); h *= 1099511628211ULL;
            h ^= ((w >> 56) & 0xFFu); h *= 1099511628211ULL;
        }
    }
    for (; i < len; i++) {
        h ^= (uint64_t)p[i];
        h *= 1099511628211ULL;
    }
    return (h == 0ULL) ? 1ULL : h;
}

static uint64_t fb_hash_fast_u64(const uint32_t * fb, size_t fb_bytes) {
    uint64_t h = 14695981039346656037ULL;
    size_t nwords = fb_bytes >> 3;
    const uint64_t * p = (const uint64_t *)fb;
    size_t step = (nwords > 16384u) ? (nwords / 16384u) : 1u;
    for (size_t i = 0u; i < nwords; i += step) {
        h ^= p[i];
        h *= 1099511628211ULL;
    }
    return (h == 0ULL) ? 1ULL : h;
}

struct winnow_arena {
    uint32_t *          fb;
    uint16_t *          owner;
    ln_fb_glyph_t *     glyphs;
    ln_fb_node_t *      nodes;
    ln_fb_json_node_t * json_nodes;
    char *              str_arena;
    ln_ttf_scratch_t *  ttf_scratch;
    ln_fb_issue_t *     issues;
    void *              glyph_cache;
    size_t              fb_bytes;
    size_t              owner_bytes;
    size_t              glyph_cache_bytes;
    int                 ok;
};

static void fill_cfg_for_vp(ln_fb_config_t * cfg, uint64_t vp_packed) {
    ln_fb_default_config(cfg);
    uint32_t w = (uint32_t)((vp_packed >> 16) & 0xFFFFu);
    uint32_t h = (uint32_t)(vp_packed & 0xFFFFu);
    if ((w == 1080u && h == 2424u) || (w == 1344u && h == 2992u)) {
        cfg->width_px = (int)w;
        cfg->height_px = (int)h;
        cfg->scale = (w == 1344u) ? 3.25f : 2.75f;
    } else {
        cfg->width_px = 1080;
        cfg->height_px = 2424;
        cfg->scale = 2.75f;
    }
    cfg->safe_top_px = 152;
    cfg->safe_bottom_px = cfg->height_px - 36;
    cfg->dark = 1;
    cfg->text_scale = 1.0f;
}

static void layout_arena(const ln_fb_config_t * cfg, uint64_t guest_base, uint64_t guest_limit,
                         struct winnow_arena * a) {
    size_t npx = (size_t)cfg->width_px * (size_t)cfg->height_px;
    a->fb_bytes          = npx * sizeof(uint32_t);
    a->owner_bytes       = npx * sizeof(uint16_t);
    a->glyph_cache_bytes = (size_t)FB_GLYPH_CACHE_BYTES;

    uintptr_t limit = (uintptr_t)guest_limit;
    uintptr_t cur = align16((uintptr_t)(guest_base + FB_ARENA_OFFSET));
    a->fb          = (uint32_t *)cur;          cur = align16(cur + a->fb_bytes);
    a->owner       = (uint16_t *)cur;          cur = align16(cur + a->owner_bytes);
    a->glyphs      = (ln_fb_glyph_t *)cur;     cur = align16(cur + (size_t)LN_FB_MAX_GLYPHS * sizeof(ln_fb_glyph_t));
    a->nodes       = (ln_fb_node_t *)cur;      cur = align16(cur + (size_t)LN_FB_MAX_NODES * sizeof(ln_fb_node_t));
    a->json_nodes  = (ln_fb_json_node_t *)cur; cur = align16(cur + (size_t)LN_FB_MAX_JSON_NODES * sizeof(ln_fb_json_node_t));
    a->str_arena   = (char *)cur;              cur = align16(cur + (size_t)FB_STR_ARENA_CAP);
    a->ttf_scratch = (ln_ttf_scratch_t *)cur;  cur = align16(cur + sizeof(ln_ttf_scratch_t));
    a->issues      = (ln_fb_issue_t *)cur;     cur = align16(cur + (size_t)LN_FB_MAX_ISSUES * sizeof(ln_fb_issue_t));
    a->glyph_cache = (void *)cur;              cur = align16(cur + a->glyph_cache_bytes);

    a->ok = (cur >= (uintptr_t)guest_base && cur <= limit);
}

static int setup_fb_for_vp(uint64_t vp_req, uint64_t guest_base, uint64_t guest_limit,
                           struct winnow_arena * a) {
    fill_cfg_for_vp(&g_fb_cfg, vp_req);
    layout_arena(&g_fb_cfg, guest_base, guest_limit, a);
    if (!a->ok) return -1;
    if (g_vp_packed == vp_req) {
        return 0;
    }
    memset(a->fb, 0, a->fb_bytes);
    memset(a->owner, 0, a->owner_bytes);
    memset(a->glyph_cache, 0, a->glyph_cache_bytes);
    if (ln_fb_init(&g_fb_ctx, &g_fb_cfg, a->fb, a->owner,
                   a->glyphs, LN_FB_MAX_GLYPHS,
                   a->nodes, LN_FB_MAX_NODES,
                   a->json_nodes, LN_FB_MAX_JSON_NODES,
                   a->str_arena, FB_STR_ARENA_CAP,
                   a->ttf_scratch) != 0) {
        return -1;
    }
    ln_fb_set_glyph_cache(&g_fb_ctx, a->glyph_cache, a->glyph_cache_bytes);
    g_vp_packed = vp_req;
    return 0;
}

static int g_scroll_focus_pending = 0;

static int find_focused_node_idx(void) {
    for (int i = 0; i < g_fb_ctx.node_count; i++) {
        if (g_fb_ctx.nodes[i].focused) return i;
    }
    return -1;
}

static int find_kbd_node_idx(void) {
    for (int i = 0; i < g_fb_ctx.node_count; i++) {
        if (str_eq_c(g_fb_ctx.nodes[i].role, "button") &&
            str_eq_c(g_fb_ctx.nodes[i].label, "OK")) {
            return i;
        }
    }
    return -1;
}

static void sync_focus_from_lean_state(void) {
    lean_inc(g_state);
    if (!ln_uk_kbd_active(g_state)) {
        ln_fb_set_focus(&g_fb_ctx, NULL, 0);
        return;
    }
    int fpath[LN_FB_MAX_DEPTH];
    int flen = 0;
    lean_inc(g_state);
    lean_object * plist = ln_uk_kbd_path(g_state);
    lean_object * cur = plist;
    while (!lean_is_scalar(cur) && flen < LN_FB_MAX_DEPTH) {
        size_t v = lean_unbox(lean_ctor_get(cur, 0));
        fpath[flen++] = (int)v;
        cur = lean_ctor_get(cur, 1);
    }
    lean_dec(plist);
    ln_fb_set_focus(&g_fb_ctx, flen > 0 ? fpath : NULL, flen);
}

static int render_state_now(void) {
    sync_focus_from_lean_state();
    lean_inc(g_state);
    lean_object * pair = ln_uk_view_wire(g_state);
    lean_object * view = lean_ctor_get(pair, 0);
    lean_object * wire = lean_ctor_get(pair, 1);
    lean_inc(view);
    if (g_view != NULL) lean_dec(g_view);
    g_view = view;
    int jlen = ln_uk_wire_to_json(wire, g_json_buf, (int)sizeof(g_json_buf));
    lean_dec_ref(pair);
    if (jlen <= 0) return -1;
    int rc = ln_fb_render_wire_json(&g_fb_ctx, g_json_buf, jlen);
    if (rc == 0 && g_scroll_focus_pending) {
        g_scroll_focus_pending = 0;
        int fi = find_focused_node_idx();
        if (fi >= 0) (void)ln_fb_scroll_into_view(&g_fb_ctx, fi);
        int ki = find_kbd_node_idx();
        if (ki >= 0) (void)ln_fb_scroll_into_view(&g_fb_ctx, ki);
    }
    return rc;
}

static lean_object * build_wire_path(const ln_fb_node_t * node) {
    lean_object * path = lean_box(0);
    for (int i = node->wire_path_len - 1; i >= 0; i--) {
        int idx = node->wire_path[i];
        lean_object * cons = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(cons, 0, lean_box((size_t)(idx >= 0 ? idx : 0)));
        lean_ctor_set(cons, 1, path);
        path = cons;
    }
    return path;
}

static void dispatch_tap_at(int x, int y) {
    int hit = ln_fb_hit_test(&g_fb_ctx, x, y);
    if (hit < 0 || hit >= g_fb_ctx.node_count) return;
    const ln_fb_node_t * node = &g_fb_ctx.nodes[hit];

    if (str_eq_c(node->role, "input") || str_eq_c(node->role, "field") ||
        str_eq_c(node->role, "secureField") || str_eq_c(node->role, "textArea")) {
        int is_sec = str_eq_c(node->role, "secureField");
        ln_fb_set_focus(&g_fb_ctx, node->wire_path, node->wire_path_len);
        g_scroll_focus_pending = 1;
        lean_object * path = build_wire_path(node);
        lean_object * cur_val = lean_mk_string(is_sec ? "" : node->value);
        lean_inc(g_view);
        g_state = ln_uk_open_kbd(g_state, g_view, path, cur_val);
        return;
    }

    lean_object * path = NULL;
    lean_object * ev = NULL;
    if (str_eq_c(node->role, "navBack") || str_eq_c(node->role, "nav_back") ||
        str_eq_c(node->role, "dismiss")) {
        path = build_wire_path(node);
        ev = lean_box(5); /* Event.dismiss */
    } else if (str_eq_c(node->role, "disclosure")) {
        path = build_wire_path(node);
        ev = lean_alloc_ctor(3, 0, 1);
        lean_ctor_set_uint8(ev, 0u, node->toggle_on ? 0u : 1u);
    } else if (str_eq_c(node->role, "stepper")) {
        int delta = ln_fb_stepper_hit_delta(&g_fb_ctx, hit, x, y);
        if (delta == 0) return;
        int next_v = node->option_selected + delta;
        if (next_v < 0) next_v = 0;
        path = build_wire_path(node);
        ev = lean_alloc_ctor(4, 1, 0);
        lean_ctor_set(ev, 0, lean_box((size_t)next_v));
    } else {
        ln_uk_node_to_event(node, &path, &ev);
    }

    lean_inc(g_view);
    lean_object * opt_msg = ln_uk_dispatch(g_view, path, ev);
    if (!lean_is_scalar(opt_msg) && lean_obj_tag(opt_msg) == 1u) {
        lean_object * msg = lean_ctor_get(opt_msg, 0);
        lean_inc(msg);
        lean_dec_ref(opt_msg);
        lean_inc(g_view);
        g_state = ln_uk_step_state(g_state, g_view, msg);
        sync_focus_from_lean_state();
    } else {
        lean_dec(opt_msg);
    }
}

static void dispatch_key_at(const uint8_t * bytes, uint32_t len) {
    if (!bytes || len == 0u || len > 32u || g_view == NULL) return;
    lean_object * ba = lean_alloc_sarray(1, (size_t)len, (size_t)len);
    uint8_t * dst = lean_sarray_cptr(ba);
    for (uint32_t i = 0u; i < len; i++) dst[i] = bytes[i];
    lean_inc(g_view);
    g_state = ln_uk_key_event(g_state, g_view, ba);
    if (bytes[0] == 0x09u) {
        g_scroll_focus_pending = 1;
    }
    sync_focus_from_lean_state();
}

static void append_str(char * buf, int * pos, int cap, const char * s) {
    while (*s && *pos + 1 < cap) buf[(*pos)++] = *s++;
    buf[*pos] = '\0';
}

static void append_u64(char * buf, int * pos, int cap, uint64_t v) {
    char tmp[24];
    int n = 0;
    if (v == 0ULL) tmp[n++] = '0';
    else while (v > 0ULL && n < 24) { tmp[n++] = (char)('0' + (v % 10ULL)); v /= 10ULL; }
    while (n > 0 && *pos + 1 < cap) buf[(*pos)++] = tmp[--n];
    buf[*pos] = '\0';
}

static void append_hex64(char * buf, int * pos, int cap, uint64_t v) {
    static const char hx[] = "0123456789abcdef";
    append_str(buf, pos, cap, "0x");
    int started = 0;
    for (int i = 60; i >= 0; i -= 4) {
        uint8_t d = (uint8_t)((v >> i) & 0xFULL);
        if (d != 0u || started || i == 0) {
            started = 1;
            if (*pos + 1 < cap) buf[(*pos)++] = hx[d];
        }
    }
    buf[*pos] = '\0';
}

extern uint8_t _el1_start[];
void winnow_el1_exc_panic(uint64_t esr, uint64_t elr, uint64_t far, const uint64_t * regs) {
    char msg[224];
    int mp = 0;
    uint64_t base = (uint64_t)(uintptr_t)_el1_start;
    uint64_t lr = regs[5];
    append_str(msg, &mp, (int)sizeof(msg), "[WINNOW/EXC] esr=");
    append_hex64(msg, &mp, (int)sizeof(msg), esr);
    append_str(msg, &mp, (int)sizeof(msg), " elr_off=");
    append_hex64(msg, &mp, (int)sizeof(msg), elr >= base ? elr - base : elr);
    append_str(msg, &mp, (int)sizeof(msg), " far=");
    append_hex64(msg, &mp, (int)sizeof(msg), far);
    append_str(msg, &mp, (int)sizeof(msg), " lr_off=");
    append_hex64(msg, &mp, (int)sizeof(msg), lr >= base ? lr - base : lr);
    append_str(msg, &mp, (int)sizeof(msg), " x0=");
    append_hex64(msg, &mp, (int)sizeof(msg), regs[0]);
    append_str(msg, &mp, (int)sizeof(msg), " x1=");
    append_hex64(msg, &mp, (int)sizeof(msg), regs[1]);
    append_str(msg, &mp, (int)sizeof(msg), " x19=");
    append_hex64(msg, &mp, (int)sizeof(msg), regs[2]);
    append_str(msg, &mp, (int)sizeof(msg), " x22=");
    append_hex64(msg, &mp, (int)sizeof(msg), regs[3]);
    append_str(msg, &mp, (int)sizeof(msg), "\n");
    __asm__ __volatile__("dmb ish" ::: "memory");
    (void)call_hvc(10ULL, (uint64_t)(uintptr_t)msg, (uint64_t)mp, 0ULL);
    call_hvc(4, 0ULL, 0ULL, 0ULL);
    for (;;) __asm__ __volatile__("wfe");
}

static void publish_fb_and_exit(volatile uint64_t * shm, const struct winnow_arena * a,
                                int render_ok, uint64_t fast_mode,
                                uint64_t act_id, uint64_t ret_val) {
    uint64_t vp_out = ((uint64_t)g_fb_cfg.width_px << 16) | (uint64_t)g_fb_cfg.height_px;
    uint64_t fb_hash = 0ULL;
    if (render_ok) {
        fb_hash = fast_mode ? fb_hash_fast_u64(a->fb, a->fb_bytes)
                            : fnv1a64(a->fb, a->fb_bytes);
    }
    shm[40] = fast_mode ? 1ULL : fnv1a64(a->owner, a->owner_bytes);
    shm[41] = render_ok ? 0ULL : 1ULL;
    shm[42] = (uint64_t)g_fb_ctx.node_count;
    shm[43] = (uint64_t)g_fb_ctx.glyph_count;
    shm[44] = (uint64_t)(uintptr_t)g_fb_ctx.fb;
    shm[45] = (uint64_t)a->fb_bytes;
    shm[46] = fast_mode;
    shm[80] = act_id;
    shm[81] = 0ULL;
    shm[82] = 0ULL;
    shm[83] = (uint64_t)(int64_t)(g_fb_ctx.modal_active ? g_fb_ctx.modal_scroll_y_px : g_fb_ctx.scroll_y_px);
    __asm__ __volatile__("dmb ish" ::: "memory");
    if (render_ok) {
        (void)call_hvc(5, fb_hash, (uint64_t)g_fb_cfg.safe_top_px, vp_out);
    }
    call_hvc(4, ret_val, 0, 0);
    for (;;) __asm__ __volatile__("wfe");
}

void winnow_el1_main(uint64_t silo_secret_addr, uint64_t shared_region_base,
                     uint64_t guest_base, uint64_t guest_limit) {
    (void)silo_secret_addr;
    g_winnow_shared_base = (uintptr_t)shared_region_base;
    g_winnow_exit_requested = 0u;
    volatile uint64_t * shm = (volatile uint64_t *)(uintptr_t)shared_region_base;

    uint64_t vp_req = shm[72];
    if (vp_req == 0ULL) vp_req = (1080ULL << 16) | 2424ULL;
    struct winnow_arena arena;

    if (shm[64] == 1ULL && g_winnow_init_magic == WINNOW_INIT_MAGIC) {
        uint64_t ev_type = shm[65];
        uint64_t ev_x    = shm[66];
        uint64_t ev_y    = shm[67];
        if (setup_fb_for_vp(vp_req, guest_base, guest_limit, &arena) != 0) {
            call_hvc(4, 0ULL, 0ULL, 0ULL);
            for (;;) __asm__ __volatile__("wfe");
        }
        int did_scroll = 0;
        if (ev_type == 1ULL) {
            dispatch_tap_at((int)ev_x, (int)ev_y);
        } else if (ev_type == 2ULL) {
            int prev = g_fb_ctx.modal_active ? g_fb_ctx.modal_scroll_y_px : g_fb_ctx.scroll_y_px;
            int next = ln_fb_set_scroll(&g_fb_ctx, (int)(int64_t)ev_x);
            did_scroll = (next != prev);
        } else if (ev_type == 3ULL) {
            uint32_t klen = (uint32_t)((ev_x <= 32ULL) ? ev_x : 32ULL);
            const uint8_t * kbytes = (const uint8_t *)(uintptr_t)(shm + 73);
            dispatch_key_at(kbytes, klen);
        }
        int ok = 1;
        if (!did_scroll) {
            ok = (render_state_now() == 0);
        }
        uint64_t act = g_winnow_exit_requested ? ACT_BACK_TO_SILO : 0ULL;
        publish_fb_and_exit(shm, &arena, ok, 1ULL, act, ok ? 1ULL : 0ULL);
    }

    /* Cold boot & self-test init path (shm[64] == 0) */
    uintptr_t h_start = ((uintptr_t)_el1_bss_end + 63u) & ~(uintptr_t)63u;
    uintptr_t h_end   = (uintptr_t)(guest_base + WINNOW_HEAP_END_OFF);
    ln_uk_heap_init(h_start, h_end);

    lean_object * init_res = initialize_winnow__el1_WinnowEl1(0u);
    if (!lean_io_result_is_ok(init_res)) {
        call_hvc(4, 0ULL, 0ULL, 0ULL);
        for (;;) __asm__ __volatile__("wfe");
    }
    lean_dec_ref(init_res);

    uint64_t bmask = ln_uk_boot_self_test();
    uint64_t passed = ((bmask & 1ULL) ? 1ULL : 0ULL) + ((bmask & 2ULL) ? 1ULL : 0ULL) + ((bmask & 4ULL) ? 1ULL : 0ULL);
    uint64_t step_mask = (bmask & 7ULL);
    int niss = -1;
    g_state = ln_uk_init_state();
    if (g_state != NULL && setup_fb_for_vp(vp_req, guest_base, guest_limit, &arena) == 0) {
        if (render_state_now() == 0) {
            passed++;
            step_mask |= 8ULL;
            ln_fb_audit_rules_t rules;
            ln_fb_default_audit_rules(&g_fb_ctx, &rules);
            niss = ln_fb_audit_visual(&g_fb_ctx, &rules, arena.issues, LN_FB_MAX_ISSUES);
            if (niss == 0) { passed++; step_mask |= 16ULL; }
        }
    }
    g_winnow_init_magic = WINNOW_INIT_MAGIC;
    char msg[160];
    int mp = 0;
    append_str(msg, &mp, (int)sizeof(msg), "[WINNOW/SIGNET] passed=");
    append_u64(msg, &mp, (int)sizeof(msg), passed);
    append_str(msg, &mp, (int)sizeof(msg), "/5 mask=");
    append_u64(msg, &mp, (int)sizeof(msg), step_mask);
    append_str(msg, &mp, (int)sizeof(msg), " iss=");
    append_u64(msg, &mp, (int)sizeof(msg), (uint64_t)(niss < 0 ? 99 : niss));
    if (niss > 0) {
        append_str(msg, &mp, (int)sizeof(msg), " k=");
        append_str(msg, &mp, (int)sizeof(msg), arena.issues[0].kind);
        append_str(msg, &mp, (int)sizeof(msg), ":");
        append_str(msg, &mp, (int)sizeof(msg), arena.issues[0].label);
    }
    append_str(msg, &mp, (int)sizeof(msg), " nodes=");
    append_u64(msg, &mp, (int)sizeof(msg), (uint64_t)g_fb_ctx.node_count);
    append_str(msg, &mp, (int)sizeof(msg), " glyphs=");
    append_u64(msg, &mp, (int)sizeof(msg), (uint64_t)g_fb_ctx.glyph_count);
    append_str(msg, &mp, (int)sizeof(msg), "\n");
    __asm__ __volatile__("dmb ish" ::: "memory");
    (void)call_hvc(10ULL, (uint64_t)(uintptr_t)msg, (uint64_t)mp, 0ULL);
    publish_fb_and_exit(shm, &arena, (g_view != NULL), 0ULL, 0ULL, passed);
}
