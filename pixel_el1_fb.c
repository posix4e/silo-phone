#include <stddef.h>
#include <stdint.h>
#include "LNHvcCaps.h"
#include "LNHvcDeniedOps.h"
#include "ln_fb_core.h"
#include "SiloPhoneWire.h"
#include "lean/lean.h"
#include "ln_unikernel_abi.h"
#include "ln_unikernel_wire.h"
#include "el1_net_stack.h"

#define SILO_SECRET_CANARY   0xDEADBEEFCAFE5110ULL
#define FB_STR_ARENA_CAP     65536u
#define FB_GLYPH_CACHE_BYTES (1024u * 1024u)
#define EL1_STATE_OFFSET     0x00200000ULL
#define EL1_STATE_MAX_BYTES  LN_UK_STATE_MAX_BYTES
#define FB_ARENA_OFFSET      0x00300000ULL
#define EL1_UI_STATE_MAGIC   0x53494C4F55493230ULL /* "SILOUI20" */
#define EL1_JSON_BUF_CAP     65536u
#define EL1_WIFI_SHM_OFF     1024u
#define EL1_WIFI_SHM_MAGIC   0x57494649u /* "WIFI" */
#define EL1_WIFI_JOIN_OFF    1536u

struct el1_wifi_ap_shm {
    char     ssid[33];
    uint8_t  slen;
    int8_t   rssi;
    uint8_t  ch;
    uint8_t  rsn;
    uint8_t  pad[3];
};

struct el1_wifi_shm {
    uint32_t magic;
    uint32_t dhcp_ip;
    uint32_t scan_gen;
    uint8_t  booted;
    uint8_t  ap_cnt;
    uint8_t  join_state; /* 0=idle, 1=scanning, 2=joining, 3=connected, 4=failed */
    uint8_t  cur_ssid_len;
    char     cur_ssid[36];
    char     status_msg[48];
    struct el1_wifi_ap_shm aps[8];
};

struct el1_wifi_join_req {
    uint8_t  ssid_len;
    uint8_t  psk_len;
    uint8_t  rsvd[2];
    char     ssid[32];
    char     psk[64];
};

_Static_assert(sizeof(struct el1_wifi_shm) <= (EL1_WIFI_JOIN_OFF - EL1_WIFI_SHM_OFF),
               "el1_wifi_shm must fit in shared_region_base + [1024, 1536)");
_Static_assert(sizeof(struct el1_wifi_join_req) <= 128u,
               "el1_wifi_join_req must fit in shared_region_base + [1536, 1664)");

/* Persistent EL1 shell state at guest_base + 0x0020_0000 (< 65520 B) */
struct el1_ui_state {
    uint64_t    magic;
    uint64_t    vp_packed;
    int32_t     scroll_px;
    uint32_t    last_nav_key;
    uint64_t    last_flags;
    uint64_t    last_dial_bcd;
    uint64_t    last_pack70;
    uint64_t    last_pack71;
    uint32_t    last_wifi_gen;
    uint32_t    last_net_gen;
    uint32_t    has_rendered;
    uint32_t    dial_len;
    char        dial_ascii[20];
    ln_fb_ctx_t ctx;
};

_Static_assert(sizeof(struct el1_ui_state) <= EL1_STATE_MAX_BYTES,
               "el1_ui_state must stay strictly below boot sentinel [0x20FFF0, 0x210000)");

/* Compiled LeanNative SiloPhone module exports */
extern lean_object * initialize_silo_x2dphone_SiloPhone_App(uint8_t builtin);
extern lean_object * initialize_silo_x2dphone_SiloPhone_Unikernel(uint8_t builtin);
extern lean_object * ln_uk_init_model(uint8_t live);
extern lean_object * ln_uk_view_wire(lean_object * m);
extern lean_object * ln_uk_dispatch(lean_object * v, lean_object * path, lean_object * ev);
extern lean_object * ln_uk_update(lean_object * msg, lean_object * m);
extern lean_object * ln_uk_msg_action(lean_object * msg, lean_object * m);
extern uint32_t      ln_uk_model_nav_key(lean_object * m);
extern lean_object * ln_uk_wifi_creds(lean_object * m);
extern lean_object * ln_uk_beeper_reply(lean_object * m);
extern lean_object * ln_uk_apply_hw(lean_object * m, uint64_t flags, uint32_t cstU32,
                                    lean_object * dialed, lean_object * incCaller,
                                    lean_object * s2m, lean_object * s2w,
                                    lean_object * s2c, lean_object * s2u, lean_object * s2d,
                                    lean_object * netStatus,
                                    uint32_t elapsed, uint32_t rtp, uint32_t audioVu,
                                    uint8_t hasCamera);
extern lean_object * ln_uk_mk_wifi_ap(lean_object * ssid, uint8_t rssiNeg, uint32_t rssiAbs,
                                      uint32_t channel, uint8_t secure);
extern lean_object * ln_uk_apply_wifi(lean_object * m, lean_object * curSsid, lean_object * ip,
                                      lean_object * statusMsg, lean_object * aps);

extern void   ln_uk_heap_init(uintptr_t start, uintptr_t end);
extern size_t ln_uk_heap_live_bytes(void);
extern size_t ln_uk_heap_peak_bytes(void);

/* Persistent live LeanNative Unikernel objects in EL1 .bss */
static uint8_t        g_rt_inited   = 0u;
static uint8_t        g_live_inited = 0u;
static lean_object *  g_model       = NULL;
static lean_object *  g_last_view   = NULL;
static char           g_wire_json[EL1_JSON_BUF_CAP];

/* Fast aligned 64-bit freestanding memory primitives (-mstrict-align safe) */
void * memcpy(void * dst, const void * src, size_t n) {
    uint8_t * d = (uint8_t *)dst;
    const uint8_t * s = (const uint8_t *)src;
    if ((((uintptr_t)d | (uintptr_t)s) & 7u) == 0u) {
        uint64_t * d64 = (uint64_t *)d;
        const uint64_t * s64 = (const uint64_t *)s;
        size_t q = n >> 3;
        for (size_t i = 0; i < q; i++) d64[i] = s64[i];
        d += q << 3;
        s += q << 3;
        n &= 7u;
    }
    for (size_t i = 0; i < n; i++) d[i] = s[i];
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
        for (size_t i = 0; i < q; i++) d64[i] = w;
        d += q << 3;
        n &= 7u;
    }
    for (size_t i = 0; i < n; i++) d[i] = b;
    return dst;
}

void * memmove(void * dst, const void * src, size_t n) {
    uint8_t * d = (uint8_t *)dst;
    const uint8_t * s = (const uint8_t *)src;
    if (d == s || n == 0u) return dst;
    if (d < s) return memcpy(dst, src, n);
    for (size_t i = n; i > 0u; i--) d[i - 1u] = s[i - 1u];
    return dst;
}

size_t strlen(const char * s) {
    size_t n = 0u;
    while (s && s[n] != '\0') n++;
    return n;
}

static uint64_t fnv1a64(const void * data, size_t len) {
    const uint8_t * p = (const uint8_t *)data;
    uint64_t h = 14695981039346656037ULL;
    while (len >= 8u && (((uintptr_t)p & 7u) == 0u)) {
        uint64_t w = *(const uint64_t *)p;
        for (int b = 0; b < 8; b++) {
            h ^= (w >> (b * 8)) & 0xFFULL;
            h *= 1099511628211ULL;
        }
        p += 8u;
        len -= 8u;
    }
    while (len > 0u) {
        h ^= (uint64_t)(*p++);
        h *= 1099511628211ULL;
        len--;
    }
    return h;
}

static uint64_t fb_hash_fast_u64(const void * data, size_t len) {
    const uint64_t * w = (const uint64_t *)data;
    size_t n = len >> 3;
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0; i < n; i++) {
        h ^= w[i];
        h *= 1099511628211ULL;
    }
    return (h == 0ULL) ? 1ULL : h;
}

static int str_eq_el1(const char * a, const char * b) {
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

static uint64_t call_smc(uint64_t fid) {
    register uint64_t x0 __asm__("x0") = fid;
    __asm__ __volatile__("smc #0" : "+r"(x0) :: "memory");
    return x0;
}

static uint64_t try_steal_silo_ram(uint64_t addr) {
    register uint64_t x0 __asm__("x0") = addr;
    __asm__ __volatile__("ldr x0, [x0]" : "+r"(x0) :: "memory");
    return x0;
}

static void zeroize_vol(volatile void * p, size_t n) {
    volatile uint8_t * b = (volatile uint8_t *)p;
    for (size_t i = 0u; i < n; i++) b[i] = 0u;
}

/* ============================================================================
 * Arena & Heap Setup
 * ============================================================================ */

struct el1_arena {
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
    size_t              glyphs_bytes;
    size_t              nodes_bytes;
    size_t              jnodes_bytes;
    size_t              str_bytes;
    size_t              scratch_bytes;
    size_t              issues_bytes;
    size_t              glyph_cache_bytes;
    uintptr_t           arena_end;
    int                 ok;
};

static void fill_default_cfg(ln_fb_config_t * cfg) {
    ln_fb_default_config(cfg);
    cfg->width_px = LN_SIM_FB_WIDTH_PX;
    cfg->height_px = LN_SIM_FB_HEIGHT_PX;
    cfg->scale = LN_SIM_FB_SCALE;
    cfg->safe_top_px = LN_SIM_FB_SAFE_TOP_PX;
    cfg->safe_bottom_px = LN_SIM_FB_SAFE_BOTTOM_PX;
    cfg->dark = LN_SIM_FB_DARK;
    cfg->text_scale = 1.0f;
}

static void fill_cfg_for_vp(ln_fb_config_t * cfg, uint64_t vp_packed) {
    if (vp_packed == ((1080ULL << 16) | 2424ULL)) {
        ln_fb_default_config(cfg);
        cfg->width_px = 1080;
        cfg->height_px = 2424;
        cfg->scale = 2.625f;
        cfg->safe_top_px = 152;
        cfg->safe_bottom_px = 2424;
        cfg->dark = 1;
        cfg->text_scale = 1.0f;
    } else {
        fill_default_cfg(cfg);
    }
}

static void layout_arena(const ln_fb_config_t * cfg, uint64_t guest_base, uint64_t guest_limit,
                         struct el1_arena * a) {
    size_t npx = (size_t)cfg->width_px * (size_t)cfg->height_px;
    a->fb_bytes          = npx * sizeof(uint32_t);
    a->owner_bytes       = npx * sizeof(uint16_t);
    a->glyphs_bytes      = (size_t)LN_FB_MAX_GLYPHS * sizeof(ln_fb_glyph_t);
    a->nodes_bytes       = (size_t)LN_FB_MAX_NODES * sizeof(ln_fb_node_t);
    a->jnodes_bytes      = (size_t)LN_FB_MAX_JSON_NODES * sizeof(ln_fb_json_node_t);
    a->str_bytes         = (size_t)FB_STR_ARENA_CAP;
    a->scratch_bytes     = sizeof(ln_ttf_scratch_t);
    a->issues_bytes      = (size_t)LN_FB_MAX_ISSUES * sizeof(ln_fb_issue_t);
    a->glyph_cache_bytes = (size_t)FB_GLYPH_CACHE_BYTES;

    uintptr_t limit = (uintptr_t)guest_limit;
    uintptr_t cur = align16((uintptr_t)(guest_base + FB_ARENA_OFFSET));
    a->fb          = (uint32_t *)cur;          cur = align16(cur + a->fb_bytes);
    a->owner       = (uint16_t *)cur;          cur = align16(cur + a->owner_bytes);
    a->glyphs      = (ln_fb_glyph_t *)cur;     cur = align16(cur + a->glyphs_bytes);
    a->nodes       = (ln_fb_node_t *)cur;      cur = align16(cur + a->nodes_bytes);
    a->json_nodes  = (ln_fb_json_node_t *)cur; cur = align16(cur + a->jnodes_bytes);
    a->str_arena   = (char *)cur;              cur = align16(cur + a->str_bytes);
    a->ttf_scratch = (ln_ttf_scratch_t *)cur;  cur = align16(cur + a->scratch_bytes);
    a->issues      = (ln_fb_issue_t *)cur;     cur = align16(cur + a->issues_bytes);
    a->glyph_cache = (void *)cur;              cur = align16(cur + a->glyph_cache_bytes);

    a->arena_end = cur;
    a->ok = (cur >= (uintptr_t)guest_base && cur <= limit);
}

static int init_ctx_in_arena(ln_fb_ctx_t * ctx, const ln_fb_config_t * cfg,
                             const struct el1_arena * a) {
    int rc = ln_fb_init(ctx, cfg, a->fb, a->owner,
                        a->glyphs, LN_FB_MAX_GLYPHS,
                        a->nodes, LN_FB_MAX_NODES,
                        a->json_nodes, LN_FB_MAX_JSON_NODES,
                        a->str_arena, (int)FB_STR_ARENA_CAP,
                        a->ttf_scratch);
    if (rc == 0) {
        ln_fb_set_glyph_cache(ctx, a->glyph_cache, a->glyph_cache_bytes);
    }
    return rc;
}

static void ensure_runtime_init(uint64_t shared_base, uint64_t guest_base, uint64_t guest_limit) {
    if (g_rt_inited) return;
    /* Reserve worst-case (1344x2992) arena at [3 MiB .. arena_end) so heap_start
     * is permanently valid across both 1344x2992 and 1080x2424 geometries. */
    ln_fb_config_t max_cfg;
    fill_default_cfg(&max_cfg);
    struct el1_arena max_arena;
    layout_arena(&max_cfg, guest_base, guest_limit, &max_arena);
    ln_uk_heap_init(max_arena.arena_end, (uintptr_t)guest_limit);
    (void)initialize_silo_x2dphone_SiloPhone_App(1u);
    (void)initialize_silo_x2dphone_SiloPhone_Unikernel(1u);
    el1_net_init((uintptr_t)shared_base);
    g_rt_inited = 1u;
}

static int init_persistent_state(struct el1_ui_state * st, const ln_fb_config_t * cfg,
                                 const struct el1_arena * a) {
    memset(st, 0, sizeof(*st));
    st->magic = EL1_UI_STATE_MAGIC;
    st->vp_packed = ((uint64_t)cfg->width_px << 16) | (uint64_t)cfg->height_px;
    st->last_nav_key = 0xFFFFFFFFu;
    st->last_flags = ~0ULL;
    st->last_wifi_gen = 0xFFFFFFFFu;
    st->last_net_gen = 0xFFFFFFFFu;
    return init_ctx_in_arena(&st->ctx, cfg, a);
}

/* ============================================================================
 * Unikernel Render / Dispatch / Snapshot Sync
 * ============================================================================ */

static const char * s2mpu_label(uint32_t st) {
    if (st == 1u) return "OPEN";
    if (st == 2u) return "CAGED 2MB";
    return "DENY";
}

static void format_ipv4_str(uint32_t ip_be, char out[20]) {
    uint32_t b[4] = {
        (ip_be >> 24) & 0xFFu,
        (ip_be >> 16) & 0xFFu,
        (ip_be >> 8)  & 0xFFu,
        ip_be & 0xFFu
    };
    int pos = 0;
    for (int i = 0; i < 4; i++) {
        uint32_t v = b[i];
        if (v >= 100u) { out[pos++] = (char)('0' + (v / 100u)); v %= 100u; out[pos++] = (char)('0' + (v / 10u)); out[pos++] = (char)('0' + (v % 10u)); }
        else if (v >= 10u) { out[pos++] = (char)('0' + (v / 10u)); out[pos++] = (char)('0' + (v % 10u)); }
        else { out[pos++] = (char)('0' + v); }
        if (i < 3) out[pos++] = '.';
    }
    out[pos] = '\0';
}

static void unpack_el2_dial(uint64_t dial_bcd, uint32_t dlen, char out[20]) {
    if (dlen > 16u) dlen = 16u;
    for (uint32_t i = 0u; i < dlen; i++) {
        uint32_t nib = (uint32_t)((dial_bcd >> (i * 4u)) & 0xFULL);
        out[i] = (char)('0' + (nib % 10u));
    }
    out[dlen] = '\0';
}

static int render_lean_model(lean_object * m, ln_fb_ctx_t * ctx,
                             lean_object ** out_view, uint64_t * out_hash, int fast_hash, size_t fb_bytes) {
    lean_inc(m);
    lean_object * pair = ln_uk_view_wire(m);
    lean_object * v = lean_ctor_get(pair, 0);
    lean_object * w = lean_ctor_get(pair, 1);
    lean_inc(v);
    int jlen = ln_uk_wire_to_json(w, g_wire_json, (int)sizeof(g_wire_json));
    lean_dec(pair);
    if (jlen <= 0 || ln_fb_render_wire_json(ctx, g_wire_json, jlen) != 0) {
        lean_dec(v);
        return -1;
    }
    if (out_view) {
        if (*out_view) lean_dec(*out_view);
        *out_view = v;
    } else {
        lean_dec(v);
    }
    if (out_hash) {
        *out_hash = fast_hash ? fb_hash_fast_u64(ctx->fb, fb_bytes) : fnv1a64(ctx->fb, fb_bytes);
    }
    return 0;
}

static void sync_host_into_model(struct el1_ui_state * st, volatile uint64_t * shm,
                                 const struct el1_wifi_shm * wshm) {
    if (!g_model) return;
    uint64_t flags    = shm[68];
    uint64_t dial_bcd = shm[69];
    uint64_t pack70   = shm[70];
    uint32_t el2_dlen = (uint32_t)(pack70 & 0xFFULL);

    if (st->dial_len == 0u && el2_dlen > 0u) {
        unpack_el2_dial(dial_bcd, el2_dlen, st->dial_ascii);
        st->dial_len = (el2_dlen > 16u) ? 16u : el2_dlen;
    }

    uint32_t s2m = (uint32_t)((pack70 >> 32) & 0xFULL);
    uint32_t s2w = (uint32_t)((pack70 >> 36) & 0xFULL);
    uint32_t s2c = (uint32_t)((pack70 >> 40) & 0xFULL);
    uint32_t s2u = (uint32_t)((pack70 >> 44) & 0xFULL);
    uint32_t s2d = (uint32_t)((pack70 >> 48) & 0xFULL);

    uint32_t el1_cst = el1_net_get_call_state();
    uint32_t el1_flg = el1_net_get_call_flags();
    uint64_t hw_flags = (flags & ~((1ULL << 7) | (1ULL << 8) | (3ULL << 16))) |
                        ((flags & (1ULL << 7)) | (el1_net_get_sip_registered() ? (1ULL << 7) : 0ULL)) |
                        ((el1_cst != 0u) ? (1ULL << 8) : 0ULL) |
                        (((uint64_t)(el1_flg & 3u)) << 16);
    uint32_t elapsed = el1_cst ? el1_net_get_call_elapsed() : (uint32_t)((pack70 >> 8) & 0xFFFFULL);
    uint32_t rtp     = el1_cst ? el1_net_get_call_rtp_pkts() : (uint32_t)(shm[71] >> 32);
    uint32_t vu      = el1_cst ? el1_net_get_call_vu() : 0u;
    const char * nst = el1_net_get_net_status();

    g_model = ln_uk_apply_hw(
        g_model, hw_flags, el1_cst,
        lean_mk_string(st->dial_ascii),
        lean_mk_string(el1_net_get_incoming_caller()),
        lean_mk_string(s2mpu_label(s2m)),
        lean_mk_string(s2mpu_label(s2w)),
        lean_mk_string(s2mpu_label(s2c)),
        lean_mk_string(s2mpu_label(s2u)),
        lean_mk_string(s2mpu_label(s2d)),
        lean_mk_string((nst && nst[0]) ? nst : "EL1 Ready"),
        elapsed, rtp, vu, 0u);

    if (wshm && wshm->magic == EL1_WIFI_SHM_MAGIC) {
        char ip_s[20];
        if (wshm->dhcp_ip != 0u) format_ipv4_str(wshm->dhcp_ip, ip_s);
        else ip_s[0] = '\0';
        lean_object * aps = lean_box(0);
        int apn = (wshm->ap_cnt <= 8u) ? (int)wshm->ap_cnt : 8;
        for (int i = apn - 1; i >= 0; i--) {
            int8_t r = wshm->aps[i].rssi;
            uint8_t rneg = (r < 0) ? 1u : 0u;
            uint32_t rabs = (r < 0) ? (uint32_t)(-r) : (uint32_t)r;
            lean_object * ap = ln_uk_mk_wifi_ap(
                lean_mk_string(wshm->aps[i].ssid),
                rneg, rabs, (uint32_t)wshm->aps[i].ch, (wshm->aps[i].rsn != 0u) ? 1u : 0u);
            lean_object * cell = lean_alloc_ctor(1, 2, 0);
            lean_ctor_set(cell, 0, ap);
            lean_ctor_set(cell, 1, aps);
            aps = cell;
        }
        g_model = ln_uk_apply_wifi(
            g_model,
            lean_mk_string(wshm->cur_ssid),
            lean_mk_string(ip_s),
            lean_mk_string(wshm->status_msg),
            aps);
    }

    g_model = el1_net_apply_beeper_snapshot(g_model);
}

static void handle_ui_input(struct el1_ui_state * st, volatile uint64_t * shm, uintptr_t shared_base,
                            uint32_t ev_type, int32_t ev_x, int32_t ev_y,
                            uint32_t * out_act, uint32_t * out_arg, int * out_dirty) {
    if (ev_type == 1u) {
        if (!g_last_view || !g_model) return;
        int hit = ln_fb_hit_test(&st->ctx, ev_x, ev_y);
        if (hit < 0 || hit >= st->ctx.node_count) return;

        lean_object * path = NULL;
        lean_object * ev   = NULL;
        ln_uk_node_to_event(&st->ctx.nodes[hit], &path, &ev);
        lean_inc(g_last_view);
        lean_object * msg_opt = ln_uk_dispatch(g_last_view, path, ev);
        if (lean_is_scalar(msg_opt)) return;

        lean_object * msg = lean_ctor_get(msg_opt, 0);
        lean_inc(msg);
        lean_dec(msg_opt);

        lean_inc(msg);
        lean_inc(g_model);
        lean_object * act_pair = ln_uk_msg_action(msg, g_model);
        uint32_t act = lean_unbox_uint32(lean_ctor_get(act_pair, 0));
        uint32_t arg = lean_unbox_uint32(lean_ctor_get(act_pair, 1));
        lean_dec(act_pair);

        /* Stage Wi-Fi credentials or extract Beeper reply BEFORE ln_uk_update mutates draft */
        char reply_buf[64];
        uint32_t reply_slot = 0u, reply_len = 0u;
        if (act == 14u) {
            lean_inc(g_model);
            lean_object * creds = ln_uk_wifi_creds(g_model);
            const char * ssid_s = lean_string_cstr(lean_ctor_get(creds, 0));
            const char * psk_s  = lean_string_cstr(lean_ctor_get(creds, 1));
            volatile struct el1_wifi_join_req * jq =
                (volatile struct el1_wifi_join_req *)((volatile uint8_t *)(uintptr_t)shm + EL1_WIFI_JOIN_OFF);
            zeroize_vol(jq, sizeof(*jq));
            uint32_t sl = (uint32_t)strlen(ssid_s); if (sl > 32u) sl = 32u;
            uint32_t pl = (uint32_t)strlen(psk_s);  if (pl > 64u) pl = 64u;
            jq->ssid_len = (uint8_t)sl;
            jq->psk_len  = (uint8_t)pl;
            for (uint32_t i = 0u; i < sl; i++) jq->ssid[i] = ssid_s[i];
            for (uint32_t i = 0u; i < pl; i++) jq->psk[i]  = psk_s[i];
            __asm__ __volatile__("dmb ish" ::: "memory");
            lean_dec(creds);
        } else if (act == 18u) {
            lean_inc(g_model);
            lean_object * rep = ln_uk_beeper_reply(g_model);
            reply_slot = lean_unbox_uint32(lean_ctor_get(rep, 0));
            const char * rs = lean_string_cstr(lean_ctor_get(rep, 1));
            while (rs[reply_len] != '\0' && reply_len + 1u < sizeof(reply_buf)) {
                reply_buf[reply_len] = rs[reply_len];
                reply_len++;
            }
            reply_buf[reply_len] = '\0';
            lean_dec(rep);
        }

        if (act == 8u && st->dial_len < 16u) {
            st->dial_ascii[st->dial_len++] = (char)('0' + (arg % 10u));
            st->dial_ascii[st->dial_len] = '\0';
        } else if (act == 9u && st->dial_len > 0u) {
            st->dial_ascii[--st->dial_len] = '\0';
        }

        g_model = ln_uk_update(msg, g_model);
        *out_dirty = 1;

        /* Execute EL1 MirageOS network actions directly inside Stage-2 EL1! */
        if (act == 16u) {
            el1_beeper_action_sync(shared_base);
            g_model = el1_net_apply_beeper_snapshot(g_model);
        } else if (act == 17u) {
            el1_beeper_action_fetch_thread(shared_base, arg);
            g_model = el1_net_apply_beeper_snapshot(g_model);
        } else if (act == 18u && reply_len > 0u) {
            el1_beeper_action_send_reply(shared_base, reply_slot, reply_buf, reply_len);
            zeroize_vol(reply_buf, sizeof(reply_buf));
            g_model = el1_net_apply_beeper_snapshot(g_model);
        } else if (act == 10u || (act >= 19u && act <= 24u)) {
            el1_sip_action(shared_base, act, arg, st->dial_ascii);
            if (act == 10u) *out_act = 10u; /* notify EL2 call_state mirror if needed */
        } else if (act > 0u) {
            *out_act = act;
            *out_arg = arg;
        }
    } else if (ev_type == 2u) {
        int prev_scroll = st->ctx.scroll_y_px;
        st->scroll_px = ln_fb_set_scroll(&st->ctx, ev_x);
        if (st->scroll_px != prev_scroll) *out_dirty = 1;
    }
}

static int submit_current_frame(struct el1_ui_state * st, volatile uint64_t * shm,
                                const ln_fb_config_t * cfg, const struct el1_arena * arena,
                                uint32_t act, uint32_t arg, int full_rerender) {
    uint64_t fb_hash = 0ULL;
    if (full_rerender) {
        lean_inc(g_model);
        uint32_t nav_key = ln_uk_model_nav_key(g_model);
        if (nav_key != st->last_nav_key) {
            (void)ln_fb_set_scroll(&st->ctx, 0);
            st->scroll_px = 0;
            st->last_nav_key = nav_key;
        }
        if (render_lean_model(g_model, &st->ctx, &g_last_view, &fb_hash, 1, arena->fb_bytes) != 0) {
            return -1;
        }
        st->scroll_px = st->ctx.scroll_y_px;
        st->has_rendered = 1u;
    } else {
        fb_hash = fb_hash_fast_u64(st->ctx.fb, arena->fb_bytes);
    }

    uint64_t vp_out = ((uint64_t)cfg->width_px << 16) | (uint64_t)cfg->height_px;
    shm[40] = 1ULL;
    shm[41] = 0ULL;
    shm[42] = (uint64_t)st->ctx.node_count;
    shm[43] = (uint64_t)st->ctx.glyph_count;
    shm[44] = (uint64_t)(uintptr_t)st->ctx.fb;
    shm[45] = (uint64_t)arena->fb_bytes;
    shm[46] = 1ULL;
    shm[80] = (uint64_t)act;
    shm[81] = (uint64_t)arg;
    shm[82] = (uint64_t)(st->last_nav_key & 7u);
    shm[83] = (uint64_t)(int64_t)st->scroll_px;
    __asm__ __volatile__("dmb ish" ::: "memory");
    (void)call_hvc(LN_UK_HVC_FB_SUBMIT, fb_hash, (uint64_t)cfg->safe_top_px, vp_out);
    return 0;
}

static void init_live_if_needed(struct el1_ui_state * st, volatile uint64_t * shm,
                                const ln_fb_config_t * cfg, struct el1_arena * arena,
                                uint64_t guest_base, uint64_t guest_limit) {
    ensure_runtime_init((uint64_t)(uintptr_t)shm, guest_base, guest_limit);
    uint64_t vp_req = ((uint64_t)cfg->width_px << 16) | (uint64_t)cfg->height_px;
    if (st->magic != EL1_UI_STATE_MAGIC || st->vp_packed != vp_req) {
        memset(arena->fb, 0, arena->fb_bytes);
        memset(arena->owner, 0, arena->owner_bytes);
        memset(arena->glyph_cache, 0, arena->glyph_cache_bytes);
        (void)init_persistent_state(st, cfg, arena);
    }
    if (!g_live_inited || !g_model) {
        if (g_model) lean_dec(g_model);
        g_model = ln_uk_init_model(1u);
        g_live_inited = 1u;
        st->has_rendered = 0u;
    }
}

static void run_interactive_cmd(volatile uint64_t * shm, uint64_t guest_base, uint64_t guest_limit) {
    shm[80] = 0ULL; shm[81] = 0ULL; shm[82] = 0ULL; shm[83] = 0ULL;

    uint64_t vp_req = shm[72];
    if (vp_req == 0ULL) vp_req = ((uint64_t)LN_SIM_FB_WIDTH_PX << 16) | (uint64_t)LN_SIM_FB_HEIGHT_PX;
    ln_fb_config_t cfg;
    fill_cfg_for_vp(&cfg, vp_req);
    struct el1_arena arena;
    layout_arena(&cfg, guest_base, guest_limit, &arena);
    if (!arena.ok) { call_hvc(LN_UK_HVC_EXIT, 0, 0, 0); for (;;) ln_uk_wfe(); }

    struct el1_ui_state * st = (struct el1_ui_state *)(uintptr_t)(guest_base + EL1_STATE_OFFSET);
    init_live_if_needed(st, shm, &cfg, &arena, guest_base, guest_limit);

    const struct el1_wifi_shm * wshm =
        (const struct el1_wifi_shm *)((const uint8_t *)(uintptr_t)shm + EL1_WIFI_SHM_OFF);

    int net_dirty = 0;
    el1_net_poll_rx((uintptr_t)shm, &net_dirty);

    uint32_t act = 0u, arg = 0u;
    int input_dirty = 0;
    uint32_t ev_type = (uint32_t)shm[65];
    if (ev_type != 0u) {
        if (!st->has_rendered || !g_last_view) {
            sync_host_into_model(st, shm, wshm);
            (void)submit_current_frame(st, shm, &cfg, &arena, 0u, 0u, 1);
        }
        handle_ui_input(st, shm, (uintptr_t)shm, ev_type, (int32_t)shm[66], (int32_t)shm[67],
                        &act, &arg, &input_dirty);
    }

    uint32_t cur_wgen = (wshm->magic == EL1_WIFI_SHM_MAGIC) ? wshm->scan_gen : 0u;
    uint32_t cur_ngen = el1_net_get_generation();
    int snap_changed = (!st->has_rendered || net_dirty ||
                        st->last_flags != shm[68] ||
                        st->last_dial_bcd != shm[69] ||
                        st->last_pack70 != shm[70] ||
                        st->last_pack71 != shm[71] ||
                        st->last_wifi_gen != cur_wgen ||
                        st->last_net_gen != cur_ngen);

    int need_rerender = (!st->has_rendered || snap_changed || (ev_type == 1u && input_dirty));
    if (snap_changed) {
        sync_host_into_model(st, shm, wshm);
        st->last_flags    = shm[68];
        st->last_dial_bcd = shm[69];
        st->last_pack70   = shm[70];
        st->last_pack71   = shm[71];
        st->last_wifi_gen = cur_wgen;
        st->last_net_gen  = el1_net_get_generation();
    }

    int ok = 0;
    if (need_rerender || (ev_type == 2u && input_dirty)) {
        ok = submit_current_frame(st, shm, &cfg, &arena, act, arg, need_rerender);
    } else {
        shm[80] = (uint64_t)act;
        shm[81] = (uint64_t)arg;
        shm[82] = (uint64_t)(st->last_nav_key & 7u);
        shm[83] = (uint64_t)(int64_t)st->scroll_px;
        __asm__ __volatile__("dmb ish" ::: "memory");
    }

    struct ln_uk_ctrl * ctrl = ln_uk_get_ctrl((uintptr_t)shm);
    ctrl->el1_heap_live_kb = (uint32_t)(ln_uk_heap_live_bytes() >> 10);
    ctrl->el1_heap_peak_kb = (uint32_t)(ln_uk_heap_peak_bytes() >> 10);
    call_hvc(LN_UK_HVC_EXIT, (ok == 0) ? 1ULL : 0ULL, 0, 0);
    for (;;) ln_uk_wfe();
}

static void push_hw_act_ring(struct ln_uk_ui_ring * ring, uint32_t act, uint32_t arg) {
    if (!ring || act == 0u) return;
    uint32_t h = ring->act_head;
    ln_uk_dmb();
    uint32_t t = ring->act_tail;
    if ((uint32_t)(h - t) >= LN_UK_UI_RING_CAP) return;
    struct ln_uk_hw_act * dst = &ring->acts[h % LN_UK_UI_RING_CAP];
    dst->action_id  = act;
    dst->action_arg = arg;
    dst->seq        = h + 1u;
    dst->rsvd       = 0u;
    ln_uk_dmb();
    ring->act_head = h + 1u;
    ln_uk_dmb();
    ln_uk_sev();
}

static void run_lockdown_loop(volatile uint64_t * shm, uint64_t guest_base, uint64_t guest_limit) {
    uint64_t vp_req = shm[72];
    if (vp_req == 0ULL) vp_req = ((uint64_t)LN_SIM_FB_WIDTH_PX << 16) | (uint64_t)LN_SIM_FB_HEIGHT_PX;
    ln_fb_config_t cfg;
    fill_cfg_for_vp(&cfg, vp_req);
    struct el1_arena arena;
    layout_arena(&cfg, guest_base, guest_limit, &arena);
    if (!arena.ok) { call_hvc(LN_UK_HVC_EXIT, 0, 0, 0); for (;;) ln_uk_wfe(); }

    struct el1_ui_state * st = (struct el1_ui_state *)(uintptr_t)(guest_base + EL1_STATE_OFFSET);
    init_live_if_needed(st, shm, &cfg, &arena, guest_base, guest_limit);

    struct ln_uk_ctrl    * ctrl = ln_uk_get_ctrl((uintptr_t)shm);
    struct ln_uk_ui_ring * ring = ln_uk_get_ui_ring((uintptr_t)shm);
    const struct el1_wifi_shm * wshm =
        (const struct el1_wifi_shm *)((const uint8_t *)(uintptr_t)shm + EL1_WIFI_SHM_OFF);

    while (1) {
        ln_uk_dmb();
        if (ctrl->el1_stop_req != 0u) break;

        int work = 0;
        int full_rerender = (!st->has_rendered);
        int scroll_only = 0;

        /* 1. Drain Core 0 -> Core 1 UI / hw_sync events */
        for (;;) {
            uint32_t t = ring->in_tail;
            ln_uk_dmb();
            uint32_t h = ring->in_head;
            if (h == t) break;
            struct ln_uk_ui_in_ev ev = ring->in_ev[t % LN_UK_UI_RING_CAP];
            ln_uk_dmb();
            ring->in_tail = t + 1u;
            ln_uk_dmb();
            work = 1;

            if (ev.ev_type == 1u || ev.ev_type == 2u) {
                if (!st->has_rendered || !g_last_view) {
                    sync_host_into_model(st, shm, wshm);
                    (void)submit_current_frame(st, shm, &cfg, &arena, 0u, 0u, 1);
                }
                uint32_t act = 0u, arg = 0u;
                int ev_dirty = 0;
                handle_ui_input(st, shm, (uintptr_t)shm, ev.ev_type, ev.x, ev.y, &act, &arg, &ev_dirty);
                if (ev_dirty) {
                    if (ev.ev_type == 1u) full_rerender = 1;
                    else scroll_only = 1;
                }
                if (act != 0u) push_hw_act_ring(ring, act, arg);
            } else if (ev.ev_type == 4u) {
                full_rerender = 1;
            }
        }

        /* 2. Pump EL1 MirageOS network stack over SPSC L2 rings */
        int net_dirty = 0;
        el1_net_poll_rx((uintptr_t)shm, &net_dirty);
        if (net_dirty) { work = 1; full_rerender = 1; }

        uint32_t cur_wgen = (wshm->magic == EL1_WIFI_SHM_MAGIC) ? wshm->scan_gen : 0u;
        uint32_t cur_ngen = el1_net_get_generation();
        int snap_changed = (st->last_flags != shm[68] ||
                            st->last_dial_bcd != shm[69] ||
                            st->last_pack70 != shm[70] ||
                            st->last_pack71 != shm[71] ||
                            st->last_wifi_gen != cur_wgen ||
                            st->last_net_gen != cur_ngen);

        if (full_rerender || snap_changed) {
            sync_host_into_model(st, shm, wshm);
            st->last_flags    = shm[68];
            st->last_dial_bcd = shm[69];
            st->last_pack70   = shm[70];
            st->last_pack71   = shm[71];
            st->last_wifi_gen = cur_wgen;
            st->last_net_gen  = el1_net_get_generation();
            (void)submit_current_frame(st, shm, &cfg, &arena, 0u, 0u, 1);
            ctrl->el1_heap_live_kb = (uint32_t)(ln_uk_heap_live_bytes() >> 10);
            ctrl->el1_heap_peak_kb = (uint32_t)(ln_uk_heap_peak_bytes() >> 10);
            work = 1;
        } else if (scroll_only) {
            (void)submit_current_frame(st, shm, &cfg, &arena, 0u, 0u, 0);
            work = 1;
        }

        if (!work) {
            ln_uk_wfe();
        }
    }

    call_hvc(LN_UK_HVC_EXIT, 2ULL, 0, 0);
    for (;;) ln_uk_wfe();
}

/* Find interactive node by exact label in ctx.nodes[] and dispatch click on `model` */
static lean_object * test7_click_label(lean_object * model, ln_fb_ctx_t * ctx,
                                       const char * label, size_t fb_bytes) {
    lean_object * v = NULL;
    uint64_t h = 0ULL;
    if (render_lean_model(model, ctx, &v, &h, 0, fb_bytes) != 0) {
        return model;
    }
    int idx = -1;
    for (int i = 0; i < ctx->node_count; i++) {
        if (ctx->nodes[i].is_interactive && str_eq_el1(ctx->nodes[i].label, label)) {
            idx = i;
            break;
        }
    }
    if (idx >= 0) {
        lean_object * path = NULL;
        lean_object * ev   = NULL;
        ln_uk_node_to_event(&ctx->nodes[idx], &path, &ev);
        lean_inc(v);
        lean_object * opt = ln_uk_dispatch(v, path, ev);
        if (!lean_is_scalar(opt)) {
            lean_object * msg = lean_ctor_get(opt, 0);
            lean_inc(msg);
            lean_dec(opt);
            model = ln_uk_update(msg, model);
        }
    }
    if (v) lean_dec(v);
    return model;
}

/* ============================================================================
 * EL1 Unikernel Main Entry
 *   shm[64] == 0: Cold Self-Tests (Tests 1-8 + Compiled Parity + RC Leak + L2 Loopback)
 *   shm[64] == 1: Standard Mode (Core 0 synchronous single step)
 *   shm[64] == 2: Lockdown Mode (Core 1 dedicated continuous loop)
 * ============================================================================ */
void pixel_el1_fb_main(uint64_t silo_secret_addr, uint64_t shared_region_base,
                       uint64_t guest_base, uint64_t guest_limit) {
    volatile uint64_t * shm = (volatile uint64_t *)(uintptr_t)shared_region_base;
    if (shm[64] == 1ULL) {
        run_interactive_cmd(shm, guest_base, guest_limit);
        return;
    }
    if (shm[64] == 2ULL) {
        run_lockdown_loop(shm, guest_base, guest_limit);
        return;
    }

    uint64_t el = 0;
    __asm__ __volatile__("mrs %0, CurrentEL" : "=r"(el));
    el >>= 2;
    uint64_t passed = 0;

    call_hvc(0, 1, el, silo_secret_addr);

    /* TEST 1: Stage-2 isolation check against Silo EL2 canary */
    uint64_t stolen = try_steal_silo_ram(silo_secret_addr);
    if (stolen != SILO_SECRET_CANARY && (stolen >> 44) == 0xFA017ULL) {
        call_hvc(0, 2, 1, 0);
        passed++;
    } else {
        call_hvc(0, 2, 0, stolen);
    }

    /* TEST 2: Forbidden SMC trap */
    uint64_t smc_res = call_smc(0xC2000001ULL);
    if (smc_res == 0xFFFFFFFFFFFFFFFFULL) {
        call_hvc(0, 3, 1, 0);
        passed++;
    } else {
        call_hvc(0, 3, 0, smc_res);
    }

    /* TEST 3: Modem SMS / Beeper IPC over shared DeviceRegion */
    shm[0] = 0x534D535F45564E54ULL;
    shm[1] = 0x000000015550199ULL;
    __asm__ __volatile__("dmb ish" ::: "memory");
    uint64_t sms_ok = call_hvc(1, 28, 0, 0);
    if (sms_ok == 1 && shm[8] == 0x41434B5F42454550ULL) {
        call_hvc(0, 4, 1, 0);
        passed++;
    } else {
        call_hvc(0, 4, 0, sms_ok);
    }

    /* TEST 4: Camera 1080p frame descriptor */
    shm[16] = 0x43414D5F46524D45ULL;
    shm[17] = 0x1122334455667788ULL;
    __asm__ __volatile__("dmb ish" ::: "memory");
    uint64_t cam_ok = call_hvc(2, 1920, 1080, 262144);
    if (cam_ok == 1 && shm[24] == (0x1122334455667788ULL ^ 0x53494C4FULL)) {
        call_hvc(0, 5, 1, 0);
        passed++;
    } else {
        call_hvc(0, 5, 0, cam_ok);
    }

    /* TEST 5: @[secret] Constant-Time Vault Unlock */
    shm[32] = 0x1111111111111111ULL;
    shm[33] = 0x2222222222222222ULL;
    shm[34] = 0x3333333333333333ULL;
    shm[35] = 0x4444444444444444ULL;
    __asm__ __volatile__("dmb ish" ::: "memory");
    uint64_t bad_pin = call_hvc(3, 0, 0, 0);

    shm[32] = 0x53494C4F5F4B4559ULL;
    shm[33] = 0x323032365F454C32ULL;
    shm[34] = 0x41524D36345F5049ULL;
    shm[35] = 0x58454C5F50524F21ULL;
    __asm__ __volatile__("dmb ish" ::: "memory");
    uint64_t good_pin = call_hvc(3, 0, 0, 0);

    if (bad_pin == 0 && good_pin == 1) {
        call_hvc(0, 6, 1, 0);
        passed++;
    } else {
        call_hvc(0, 6, 0, (bad_pin << 32) | good_pin);
    }

    /* TEST 6: Generated LNHvcCaps.h least-privilege + scoped Vault slot gating */
    uint64_t cap_auth = call_hvc(LN_HVC_OP_AUTH, 0, 0, 0);
    uint64_t cap_kc   = call_hvc(LN_HVC_OP_KEYCHAIN_GET, 0, 0, 0);
    uint64_t cap_ble  = call_hvc(LN_HVC_OP_BLE_CONNECT, 0, 0, 0);
    uint64_t cap_http = call_hvc(LN_HVC_DENIED_OP_HTTP_GET, 0, 0, 0);
    uint64_t cap_ck   = call_hvc(LN_HVC_DENIED_OP_CLOUDKIT_SAVE, 0, 0, 0);
    uint64_t cap_push = call_hvc(LN_HVC_DENIED_OP_PUSH_REGISTER, 0, 0, 0);
    uint64_t cap_psk  = call_hvc(LN_UK_HVC_KEYCHAIN_GET, 2, 0x4B435244ULL, 0);
    if (cap_auth == 1 && cap_kc == 1 && cap_ble == 1
        && cap_http == 0xFFFFFFFFFFFFFFFFULL
        && cap_ck   == 0xFFFFFFFFFFFFFFFFULL
        && cap_push == 0xFFFFFFFFFFFFFFFFULL
        && cap_psk  == 0xFFFFFFFFFFFFFFFFULL) {
        call_hvc(0, 7, 1, 0);
        passed++;
    } else {
        call_hvc(0, 7, 0, 0);
    }

    /* TEST 7: Static parity + Compiled LeanNative SiloPhone parity + RC leak=0 + L2 loopback */
    {
        ln_fb_config_t cfg;
        fill_default_cfg(&cfg);
        struct el1_arena arena;
        layout_arena(&cfg, guest_base, guest_limit, &arena);

        if (!arena.ok) {
            call_hvc(0, 8, 0, (uint64_t)guest_limit);
        } else {
            ensure_runtime_init(shared_region_base, guest_base, guest_limit);

            memset(arena.fb, 0, arena.fb_bytes);
            memset(arena.owner, 0, arena.owner_bytes);
            memset(arena.glyphs, 0, arena.glyphs_bytes);
            memset(arena.nodes, 0, arena.nodes_bytes);
            memset(arena.json_nodes, 0, arena.jnodes_bytes);
            memset(arena.str_arena, 0, arena.str_bytes);
            memset(arena.ttf_scratch, 0, arena.scratch_bytes);
            memset(arena.issues, 0, arena.issues_bytes);

            ln_fb_ctx_t ctx;
            int init_rc = init_ctx_in_arena(&ctx, &cfg, &arena);
            int render_rc = (init_rc == 0)
                ? ln_fb_render_wire_json(&ctx, (const char *)kSiloPhoneSettingsWireBytes,
                                         kSiloPhoneSettingsWireLen)
                : -1;
            int issue_cnt = -1;
            int min_y = cfg.height_px;
            int target_idx = -1;
            int hit_idx = -1;
            int cy = -1;
            uint64_t fb_hash = 0;
            uint64_t owner_hash = 0;
            uint64_t bad_fb = 0;
            uint64_t good_fb = 0;
            uint64_t compiled_hash = 0;
            uint64_t rc_ok = 0;
            int l2_ok = 0;

            if (render_rc == 0) {
                ln_fb_audit_rules_t rules;
                ln_fb_default_audit_rules(&ctx, &rules);
                rules.min_contrast_x10 = 45;
                issue_cnt = ln_fb_audit_visual(&ctx, &rules, arena.issues, LN_FB_MAX_ISSUES);

                for (int i = 0; i < ctx.node_count; i++) {
                    const ln_fb_node_t * n = &ctx.nodes[i];
                    if (!n->hidden && n->frame_px.h > 0 && n->frame_px.y < min_y) min_y = n->frame_px.y;
                    if (n->is_interactive && str_eq_el1(n->label, "Lockdown (Shield)")) target_idx = i;
                }
                if (target_idx >= 0) {
                    const ln_fb_node_t * t = &ctx.nodes[target_idx];
                    int cx = t->frame_px.x + t->frame_px.w / 2;
                    cy = t->frame_px.y + t->frame_px.h / 2;
                    hit_idx = ln_fb_hit_test(&ctx, cx, cy);
                }
                fb_hash = fnv1a64(arena.fb, arena.fb_bytes);
                owner_hash = fnv1a64(arena.owner, arena.owner_bytes);

                /* 7b. Compiled LeanNative SiloPhone parity + 20-cycle RC leak check */
                lean_object * dm = ln_uk_init_model(0u);
                dm = test7_click_label(dm, &ctx, "1", arena.fb_bytes);
                dm = test7_click_label(dm, &ctx, "3", arena.fb_bytes);
                dm = test7_click_label(dm, &ctx, "3", arena.fb_bytes);
                dm = test7_click_label(dm, &ctx, "7", arena.fb_bytes);
                dm = test7_click_label(dm, &ctx, "Unlock", arena.fb_bytes);
                if (render_lean_model(dm, &ctx, NULL, &compiled_hash, 0, arena.fb_bytes) != 0) {
                    compiled_hash = 0ULL;
                }
                size_t live0 = ln_uk_heap_live_bytes();
                for (int r = 0; r < 20; r++) {
                    lean_inc(dm);
                    lean_object * pr = ln_uk_view_wire(dm);
                    (void)ln_uk_wire_to_json(lean_ctor_get(pr, 1), g_wire_json, (int)sizeof(g_wire_json));
                    lean_dec(pr);
                }
                size_t live1 = ln_uk_heap_live_bytes();
                rc_ok = (live1 == live0 && compiled_hash != 0ULL) ? 1ULL : 0ULL;
                lean_dec(dm);

                /* 7c. EL1 SPSC L2 Ethernet loopback selftest */
                l2_ok = el1_net_selftest_l2_loopback((uintptr_t)shared_region_base);

                shm[90] = compiled_hash;
                shm[91] = rc_ok;
                shm[92] = (uint64_t)(l2_ok != 0 ? 1ULL : 0ULL);

                /* Re-render static golden reference for initial EL2 parity check */
                (void)ln_fb_render_wire_json(&ctx, (const char *)kSiloPhoneSettingsWireBytes,
                                             kSiloPhoneSettingsWireLen);
                fb_hash = fnv1a64(arena.fb, arena.fb_bytes);
                owner_hash = fnv1a64(arena.owner, arena.owner_bytes);

                uint64_t vp = ((uint64_t)LN_SIM_FB_WIDTH_PX << 16) | (uint64_t)LN_SIM_FB_HEIGHT_PX;
                bad_fb = call_hvc(5, fb_hash, 40, vp);

                shm[40] = owner_hash;
                shm[41] = (uint64_t)(issue_cnt >= 0 ? issue_cnt : 999);
                shm[42] = (uint64_t)ctx.node_count;
                shm[43] = (uint64_t)ctx.glyph_count;
                shm[44] = (uint64_t)(uintptr_t)arena.fb;
                shm[45] = (uint64_t)arena.fb_bytes;
                shm[46] = 0ULL;
                __asm__ __volatile__("dmb ish" ::: "memory");
                good_fb = call_hvc(5, fb_hash, (uint64_t)min_y, vp);
            }

            if (init_rc == 0 && render_rc == 0 && issue_cnt == 0
                && min_y >= LN_SIM_FB_SAFE_TOP_PX
                && target_idx >= 0 && hit_idx == target_idx && cy >= LN_SIM_FB_SAFE_TOP_PX
                && compiled_hash == 0xc3acec6511402486ULL && rc_ok == 1ULL && l2_ok != 0
                && bad_fb == 0xFFFFFFFFFFFFFFFFULL && good_fb == 1ULL) {
                struct el1_ui_state * st = (struct el1_ui_state *)(uintptr_t)(guest_base + EL1_STATE_OFFSET);
                (void)init_persistent_state(st, &cfg, &arena);
                if (g_model) lean_dec(g_model);
                g_model = ln_uk_init_model(1u);
                g_live_inited = 1u;
                call_hvc(0, 8, 1, good_fb);
                passed++;
            } else {
                call_hvc(0, 8, 0, compiled_hash);
            }
        }
    }

    /* TEST 8: Voice HVC AUTO-NET ordering & <= 160-sample PCMU frame gate (op 6) */
    shm[48] = 0x564F49505F50434DULL;
    shm[49] = 0xA1B2C3D455667788ULL;
    shm[50] = 0ULL;
    shm[51] = 0ULL;
    shm[52] = 0ULL;
    __asm__ __volatile__("dmb ish" ::: "memory");
    uint64_t v_pre_net = call_hvc(6, 160, 0, 2);
    shm[51] = 1ULL;
    __asm__ __volatile__("dmb ish" ::: "memory");
    uint64_t v_oversize = call_hvc(6, 512, 0, 2);
    uint64_t v_ok = call_hvc(6, 160, 0, 2);
    if (v_pre_net == 0xFFFFFFFFFFFFFFFFULL
        && v_oversize == 0xFFFFFFFFFFFFFFFFULL
        && v_ok == 1ULL
        && shm[52] == (0xA1B2C3D455667788ULL ^ 0x564F4950ULL)) {
        call_hvc(0, 9, 1, 0);
        passed++;
    } else {
        call_hvc(0, 9, 0, v_ok);
    }

    call_hvc(4, passed, 0, 0);
    for (;;) ln_uk_wfe();
}
