/* Freestanding ARM64 PIE EL1 C Shim for NetGuest + TlsProxyGuest */
#include <stdint.h>
#include <stddef.h>
#include "lean/lean.h"
#include "ln_unikernel_abi.h"
#include "../../el1_fb/ln_cap_abi.h"
#include "../../SiloGuests/Common/ln_service_abi.h"

extern uint8_t _el1_bss_end[];

extern lean_object * initialize_silo__guests_NetGuest_Main(uint8_t builtin);
extern uint64_t      silo_net_guest_main(void);

static uintptr_t g_shared_base = 0u;
static uint64_t  g_cap_seq_id  = 100ULL;

/* Private 72 KiB TLS/handshake scratch arena inside NetGuest's own EL1 .bss */
#define NG_PRIV_ARENA_SIZE (72u * 1024u)
static uint8_t g_tls_priv_arena[NG_PRIV_ARENA_SIZE];

static inline uint64_t hvc3(uint64_t op, uint64_t a0, uint64_t a1, uint64_t a2) {
    register uint64_t x0 __asm__("x0") = op;
    register uint64_t x1 __asm__("x1") = a0;
    register uint64_t x2 __asm__("x2") = a1;
    register uint64_t x3 __asm__("x3") = a2;
    __asm__ __volatile__("hvc #0" : "+r"(x0) : "r"(x1), "r"(x2), "r"(x3) : "memory");
    return x0;
}

static void dcache_civac_range(uintptr_t addr, size_t len) {
    uintptr_t p = addr & ~(uintptr_t)63u;
    uintptr_t end = addr + len;
    while (p < end) {
        __asm__ __volatile__("dc civac, %0" :: "r"(p) : "memory");
        p += 64u;
    }
    __asm__ __volatile__("dsb sy" ::: "memory");
}

static void put_u64_dec(char * dst, size_t cap, size_t * pos, uint64_t v) {
    char tmp[24];
    int n = 0;
    if (v == 0ULL) tmp[n++] = '0';
    else {
        while (v > 0ULL && n < 24) {
            tmp[n++] = (char)('0' + (v % 10ULL));
            v /= 10ULL;
        }
    }
    while (n > 0 && *pos + 1u < cap) {
        dst[(*pos)++] = tmp[--n];
    }
    dst[*pos] = '\0';
}

static void put_str(char * dst, size_t cap, size_t * pos, const char * s) {
    while (*s != '\0' && *pos + 1u < cap) {
        dst[(*pos)++] = *s++;
    }
    dst[*pos] = '\0';
}

static void put_hex_u64(char * dst, size_t cap, size_t * pos, uint64_t v) {
    static const char hx[] = "0123456789abcdef";
    put_str(dst, cap, pos, "0x");
    for (int sh = 60; sh >= 0 && *pos + 1u < cap; sh -= 4) {
        dst[(*pos)++] = hx[(v >> (unsigned)sh) & 0xfu];
    }
    dst[*pos] = '\0';
}

static int cap_call_json(const char * cap_name, const char * args_json, char * resp_out, size_t resp_cap) {
    static char req_json[4096];
    if (g_shared_base == 0u || resp_cap == 0u) return 0;

    struct ln_cap_json_ring * req  = ln_cap_get_req_ring(g_shared_base);
    struct ln_cap_json_ring * resp = ln_cap_get_resp_ring(g_shared_base);

    dcache_civac_range((uintptr_t)req, 192u);
    dcache_civac_range((uintptr_t)resp, 192u);
    if (req->magic != LN_CAP_JSON_RING_MAGIC || resp->magic != LN_CAP_JSON_RING_MAGIC) {
        return 0;
    }

    uint64_t id = g_cap_seq_id++;
    size_t pos = 0u;
    put_str(req_json, sizeof(req_json), &pos, "{\"id\":");
    put_u64_dec(req_json, sizeof(req_json), &pos, id);
    put_str(req_json, sizeof(req_json), &pos, ",\"name\":\"");
    put_str(req_json, sizeof(req_json), &pos, cap_name);
    put_str(req_json, sizeof(req_json), &pos, "\",\"args\":");
    put_str(req_json, sizeof(req_json), &pos, args_json);
    put_str(req_json, sizeof(req_json), &pos, "}");

    uint32_t slot_idx = req->head % LN_CAP_JSON_RING_SLOTS;
    if (ln_cap_json_push(req, id, (const uint8_t *)req_json, (uint32_t)pos, 0u) != 0) {
        return 0;
    }
    dcache_civac_range((uintptr_t)&req->slots[slot_idx], 64u + pos);
    dcache_civac_range((uintptr_t)req, 192u);

    if (ln_cap_hvc_call(0ULL, 0ULL) == 0ULL) return 0;

    dcache_civac_range((uintptr_t)resp, 192u);
    while (resp->tail != resp->head) {
        uint32_t ridx = resp->tail % LN_CAP_JSON_RING_SLOTS;
        dcache_civac_range((uintptr_t)&resp->slots[ridx], sizeof(struct ln_cap_json_slot));
        uint64_t out_id = 0ULL;
        uint32_t out_len = 0u;
        uint32_t out_flags = 0u;
        if (ln_cap_json_pop(resp, &out_id, (uint8_t *)resp_out, (uint32_t)(resp_cap - 1u),
                            &out_len, &out_flags) == 1) {
            dcache_civac_range((uintptr_t)resp, 192u);
            if (out_id == id && out_len < resp_cap) {
                resp_out[out_len] = '\0';
                return 1;
            }
        } else {
            break;
        }
    }
    return 0;
}

static int hex_nibble(char c) {
    if (c >= '0' && c <= '9') return (int)(c - '0');
    if (c >= 'a' && c <= 'f') return (int)(c - 'a' + 10);
    if (c >= 'A' && c <= 'F') return (int)(c - 'A' + 10);
    return -1;
}

static int extract_json_str(const char * json, const char * key, char * out, size_t cap) {
    size_t klen = 0u;
    while (key[klen] != '\0') klen++;
    for (size_t i = 0u; json[i] != '\0'; i++) {
        size_t j = 0u;
        while (j < klen && json[i + j] == key[j]) j++;
        if (j == klen) {
            const char * p = json + i + klen;
            while (*p == ' ' || *p == ':') p++;
            if (*p != '"') continue;
            p++;
            size_t oi = 0u;
            while (*p != '\0' && *p != '"' && oi + 1u < cap) {
                out[oi++] = *p++;
            }
            out[oi] = '\0';
            return (*p == '"') ? 1 : 0;
        }
    }
    return 0;
}

/* Console / timer / scheduler externs */
LEAN_EXPORT lean_object * ng_console_puts(b_lean_obj_arg s) {
    size_t sz = lean_string_size(s);
    if (sz > 1u) {
        ln_uk_console_write(lean_string_cstr(s), sz - 1u);
    }
    return lean_box(0);
}

LEAN_EXPORT uint64_t ng_time_ms(void) {
    return ln_uk_time_ms();
}

LEAN_EXPORT lean_object * ng_yield(void) {
    ln_uk_yield();
    return lean_box(0);
}

LEAN_EXPORT lean_object * ng_net_kick(void) {
    ln_uk_net_kick();
    return lean_box(0);
}

LEAN_EXPORT lean_object * ng_cap_random_bytes(uint32_t count) {
    static char args[64];
    static char resp[4096];
    static char hexbuf[2048];
    if (count > 512u) count = 512u;

    lean_obj_res arr = lean_alloc_sarray(1u, (size_t)count, (size_t)count);
    uint8_t * dst = lean_sarray_cptr(arr);

    size_t apos = 0u;
    put_str(args, sizeof(args), &apos, "{\"count\":");
    put_u64_dec(args, sizeof(args), &apos, (uint64_t)count);
    put_str(args, sizeof(args), &apos, "}");

    if (cap_call_json("random.bytes", args, resp, sizeof(resp)) &&
        extract_json_str(resp, "\"hex\":", hexbuf, sizeof(hexbuf))) {
        size_t ok_bytes = 0u;
        for (uint32_t i = 0u; i < count; i++) {
            int hi = hex_nibble(hexbuf[i * 2u]);
            int lo = (hi >= 0) ? hex_nibble(hexbuf[i * 2u + 1u]) : -1;
            if (hi < 0 || lo < 0) break;
            dst[i] = (uint8_t)((hi << 4) | lo);
            ok_bytes++;
        }
        if (ok_bytes == (size_t)count) return arr;
    }

    /* Hardware CNTPCT_EL0 mixer fallback if CapBroker ring is not active */
    uint64_t z = 0u;
    __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(z));
    z ^= g_cap_seq_id++ * 0x9E3779B97F4A7C15ULL;
    for (uint32_t i = 0u; i < count; i++) {
        z += 0x9E3779B97F4A7C15ULL;
        uint64_t x = z;
        x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9ULL;
        x = (x ^ (x >> 27)) * 0x94D049BB133111EBULL;
        x ^= (x >> 31);
        dst[i] = (uint8_t)(x & 0xFFu);
    }
    return arr;
}

LEAN_EXPORT lean_object * ng_vault_unseal(b_lean_obj_arg app_id, b_lean_obj_arg origin, b_lean_obj_arg kind) {
    if (g_shared_base != 0u) {
        volatile struct ln_svc_vault_shm * v =
            (volatile struct ln_svc_vault_shm *)(uintptr_t)(g_shared_base + (uintptr_t)LN_SVC_VAULT_SHM_OFF);
        volatile uint8_t * raw = (volatile uint8_t *)v;
        for (size_t i = 0u; i < sizeof(*v); i++) raw[i] = 0u;
        v->magic = LN_SVC_VAULT_MAGIC;
        v->op    = LN_VAULT_OP_UNSEAL;
        const char * aid = lean_string_cstr(app_id);
        const char * org = lean_string_cstr(origin);
        const char * knd = lean_string_cstr(kind);
        size_t al = 0u, ol = 0u, kl = 0u;
        while (aid[al] != '\0' && al + 1u < sizeof(v->app_id)) { v->app_id[al] = (uint8_t)aid[al]; al++; }
        while (org[ol] != '\0' && ol + 1u < sizeof(v->origin)) { v->origin[ol] = (uint8_t)org[ol]; ol++; }
        while (knd[kl] != '\0' && kl + 1u < sizeof(v->in_buf)) { v->in_buf[kl] = (uint8_t)knd[kl]; kl++; }
        v->app_id_len = (uint32_t)al;
        v->origin_len = (uint32_t)ol;
        v->in_len     = (uint32_t)kl;
        dcache_civac_range((uintptr_t)v, sizeof(*v));
        uint64_t rc = ln_svc_hvc_vault_unseal(LN_SVC_VAULT_SHM_OFF, (uint64_t)ol);
        dcache_civac_range((uintptr_t)v, sizeof(*v));
        if (rc != 0ULL && v->magic == LN_SVC_VAULT_MAGIC && v->status == 1u &&
            v->out_len > 0u && v->out_len <= sizeof(v->out_buf)) {
            lean_obj_res out = lean_alloc_sarray(1u, (size_t)v->out_len, (size_t)v->out_len);
            uint8_t * dst = lean_sarray_cptr(out);
            for (uint32_t i = 0u; i < v->out_len; i++) dst[i] = v->out_buf[i];
            for (size_t i = 0u; i < sizeof(v->out_buf); i++) v->out_buf[i] = 0u;
            dcache_civac_range((uintptr_t)v->out_buf, sizeof(v->out_buf));
            return out;
        }
        for (size_t i = 0u; i < sizeof(v->out_buf); i++) v->out_buf[i] = 0u;
        dcache_civac_range((uintptr_t)v->out_buf, sizeof(v->out_buf));
    }
    return lean_alloc_sarray(1u, 0u, 0u);
}

LEAN_EXPORT lean_object * ng_vault_sign(b_lean_obj_arg app_id, b_lean_obj_arg origin,
                                        b_lean_obj_arg key_id, b_lean_obj_arg digest32) {
    size_t dlen = lean_sarray_size(digest32);
    if (dlen != 32u || g_shared_base == 0u) return lean_alloc_sarray(1u, 0u, 0u);

    volatile struct ln_svc_vault_shm * v =
        (volatile struct ln_svc_vault_shm *)(uintptr_t)(g_shared_base + (uintptr_t)LN_SVC_VAULT_SHM_OFF);
    volatile uint8_t * raw = (volatile uint8_t *)v;
    for (size_t i = 0u; i < sizeof(*v); i++) raw[i] = 0u;

    v->magic = LN_SVC_VAULT_MAGIC;
    v->op    = LN_VAULT_OP_SIGN;
    const char * aid = lean_string_cstr(app_id);
    const char * org = lean_string_cstr(origin);
    const char * kid = lean_string_cstr(key_id);
    size_t al = 0u, ol = 0u, kl = 0u;
    while (aid[al] != '\0' && al + 1u < sizeof(v->app_id)) { v->app_id[al] = (uint8_t)aid[al]; al++; }
    while (org[ol] != '\0' && ol + 1u < sizeof(v->origin)) { v->origin[ol] = (uint8_t)org[ol]; ol++; }
    while (kid[kl] != '\0' && kl + 1u < sizeof(v->key_id)) { v->key_id[kl] = (uint8_t)kid[kl]; kl++; }
    v->app_id_len = (uint32_t)al;
    v->origin_len = (uint32_t)ol;
    v->key_id_len = (uint32_t)kl;
    v->in_len     = 32u;
    const uint8_t * dig = lean_sarray_cptr(digest32);
    for (size_t i = 0u; i < 32u; i++) v->in_buf[i] = dig[i];
    dcache_civac_range((uintptr_t)v, sizeof(*v));

    uint64_t rc = ln_svc_hvc_vault_sign(LN_SVC_VAULT_SHM_OFF, 32ULL);
    dcache_civac_range((uintptr_t)v, sizeof(*v));
    if (rc != 0ULL && v->magic == LN_SVC_VAULT_MAGIC && v->status == 1u && v->out_len == 64u) {
        lean_obj_res out = lean_alloc_sarray(1u, 64u, 64u);
        uint8_t * dst = lean_sarray_cptr(out);
        for (size_t i = 0u; i < 64u; i++) dst[i] = v->out_buf[i];
        return out;
    }
    return lean_alloc_sarray(1u, 0u, 0u);
}

LEAN_EXPORT lean_object * ng_ipc_notify(uint64_t target, uint64_t reason) {
    (void)hvc3(LN_HVC_IPC_NOTIFY, target, reason, 0ULL);
    return lean_box(0);
}

LEAN_EXPORT lean_object * ng_net_mac(void) {
    lean_obj_res arr = lean_alloc_sarray(1u, 6u, 6u);
    uint8_t * dst = lean_sarray_cptr(arr);
    uint8_t nz = 0u;
    if (g_shared_base != 0u) {
        struct ln_uk_ctrl * ctrl = ln_uk_get_ctrl(g_shared_base);
        for (uint32_t i = 0u; i < 6u; i++) {
            dst[i] = ctrl->net_mac[i];
            nz |= dst[i];
        }
    }
    if (nz == 0u) {
        dst[0] = 0x02u; dst[1] = 0x53u; dst[2] = 0x49u;
        dst[3] = 0x4Cu; dst[4] = 0x4Fu; dst[5] = 0x02u;
    }
    return arr;
}

LEAN_EXPORT uint8_t ng_net_link_up(void) {
    if (g_shared_base == 0u) return 0u;
    return ln_uk_get_ctrl(g_shared_base)->net_link_up ? 1u : 0u;
}

LEAN_EXPORT uint32_t ng_net_ip(void) {
    return (g_shared_base != 0u) ? ln_uk_get_ctrl(g_shared_base)->net_ip_be : 0u;
}

LEAN_EXPORT uint32_t ng_net_gw(void) {
    return (g_shared_base != 0u) ? ln_uk_get_ctrl(g_shared_base)->net_gw_be : 0u;
}

LEAN_EXPORT uint32_t ng_net_mask(void) {
    return (g_shared_base != 0u) ? ln_uk_get_ctrl(g_shared_base)->net_mask_be : 0u;
}

LEAN_EXPORT uint32_t ng_net_dns(void) {
    return (g_shared_base != 0u) ? ln_uk_get_ctrl(g_shared_base)->net_dns_be : 0u;
}

/* Bounded Stage-2 shared-memory MemBus externs (2 MiB Stage-2 window) */
#ifndef LN_SHM_TOTAL_BYTES
#define LN_SHM_TOTAL_BYTES (2ULL * 1024ULL * 1024ULL)
#endif
static inline int shm_in_range(uint64_t off, uint64_t len) {
    return g_shared_base != 0u && off <= LN_SHM_TOTAL_BYTES && len <= (LN_SHM_TOTAL_BYTES - off);
}

LEAN_EXPORT uint8_t ng_shm_rd8(uint64_t off) {
    if (!shm_in_range(off, 1ULL)) return 0u;
    return *(volatile const uint8_t *)(uintptr_t)(g_shared_base + off);
}

LEAN_EXPORT lean_object * ng_shm_wr8(uint64_t off, uint8_t v) {
    if (shm_in_range(off, 1ULL)) *(volatile uint8_t *)(uintptr_t)(g_shared_base + off) = v;
    return lean_box(0);
}

LEAN_EXPORT uint32_t ng_shm_rd32(uint64_t off) {
    if (!shm_in_range(off, 4ULL)) return 0u;
    const volatile uint8_t * p = (const volatile uint8_t *)(uintptr_t)(g_shared_base + off);
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

LEAN_EXPORT lean_object * ng_shm_wr32(uint64_t off, uint32_t v) {
    if (shm_in_range(off, 4ULL)) {
        volatile uint8_t * p = (volatile uint8_t *)(uintptr_t)(g_shared_base + off);
        p[0] = (uint8_t)(v & 0xFFu); p[1] = (uint8_t)((v >> 8) & 0xFFu);
        p[2] = (uint8_t)((v >> 16) & 0xFFu); p[3] = (uint8_t)((v >> 24) & 0xFFu);
    }
    return lean_box(0);
}

LEAN_EXPORT uint64_t ng_shm_rd64(uint64_t off) {
    if (!shm_in_range(off, 8ULL)) return 0ULL;
    const volatile uint8_t * p = (const volatile uint8_t *)(uintptr_t)(g_shared_base + off);
    uint64_t r = 0ULL;
    for (int i = 0; i < 8; i++) r |= ((uint64_t)p[i]) << (i * 8);
    return r;
}

LEAN_EXPORT lean_object * ng_shm_wr64(uint64_t off, uint64_t v) {
    if (shm_in_range(off, 8ULL)) {
        volatile uint8_t * p = (volatile uint8_t *)(uintptr_t)(g_shared_base + off);
        for (int i = 0; i < 8; i++) p[i] = (uint8_t)((v >> (i * 8)) & 0xFFULL);
    }
    return lean_box(0);
}

LEAN_EXPORT lean_object * ng_shm_read_bytes(uint64_t off, uint32_t len) {
    if (!shm_in_range(off, (uint64_t)len)) return lean_alloc_sarray(1u, 0u, 0u);
    lean_obj_res out = lean_alloc_sarray(1u, (size_t)len, (size_t)len);
    uint8_t * dst = lean_sarray_cptr(out);
    const volatile uint8_t * src = (const volatile uint8_t *)(uintptr_t)(g_shared_base + off);
    for (uint32_t i = 0u; i < len; i++) dst[i] = src[i];
    return out;
}

LEAN_EXPORT lean_object * ng_shm_write_bytes(uint64_t off, b_lean_obj_arg ba, uint32_t src_off, uint32_t len) {
    size_t sz = lean_sarray_size(ba);
    if (src_off <= sz && (size_t)len <= sz - (size_t)src_off && shm_in_range(off, (uint64_t)len)) {
        const uint8_t * src = lean_sarray_cptr(ba) + src_off;
        volatile uint8_t * dst = (volatile uint8_t *)(uintptr_t)(g_shared_base + off);
        for (uint32_t i = 0u; i < len; i++) dst[i] = src[i];
    }
    return lean_box(0);
}

LEAN_EXPORT lean_object * ng_shm_zero(uint64_t off, uint64_t len) {
    if (shm_in_range(off, len)) {
        volatile uint8_t * dst = (volatile uint8_t *)(uintptr_t)(g_shared_base + off);
        for (uint64_t i = 0ULL; i < len; i++) dst[i] = 0u;
    }
    return lean_box(0);
}

LEAN_EXPORT lean_object * ng_shm_move(uint64_t dst_off, uint64_t src_off, uint64_t len) {
    if (shm_in_range(dst_off, len) && shm_in_range(src_off, len)) {
        volatile uint8_t * dst = (volatile uint8_t *)(uintptr_t)(g_shared_base + dst_off);
        const volatile uint8_t * src = (const volatile uint8_t *)(uintptr_t)(g_shared_base + src_off);
        if (dst_off <= src_off) {
            for (uint64_t i = 0ULL; i < len; i++) dst[i] = src[i];
        } else {
            for (uint64_t i = len; i > 0ULL; i--) dst[i - 1ULL] = src[i - 1ULL];
        }
    }
    return lean_box(0);
}

LEAN_EXPORT lean_object * ng_shm_dmb(void) {
    __asm__ __volatile__("dmb sy" ::: "memory");
    return lean_box(0);
}

LEAN_EXPORT lean_object * ng_shm_civac(uint64_t off, uint64_t len) {
    if (shm_in_range(off, len) && len > 0ULL) {
        dcache_civac_range((uintptr_t)(g_shared_base + off), (size_t)len);
    }
    return lean_box(0);
}

/* Bounded private 72 KiB TLS arena externs */
static inline int priv_in_range(uint64_t off, uint64_t len) {
    return off <= NG_PRIV_ARENA_SIZE && len <= (NG_PRIV_ARENA_SIZE - off);
}

LEAN_EXPORT uint8_t ng_priv_rd8(uint64_t off) {
    return priv_in_range(off, 1ULL) ? g_tls_priv_arena[off] : 0u;
}

LEAN_EXPORT lean_object * ng_priv_wr8(uint64_t off, uint8_t v) {
    if (priv_in_range(off, 1ULL)) g_tls_priv_arena[off] = v;
    return lean_box(0);
}

LEAN_EXPORT uint32_t ng_priv_rd32(uint64_t off) {
    if (!priv_in_range(off, 4ULL)) return 0u;
    const uint8_t * p = g_tls_priv_arena + off;
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

LEAN_EXPORT lean_object * ng_priv_wr32(uint64_t off, uint32_t v) {
    if (priv_in_range(off, 4ULL)) {
        uint8_t * p = g_tls_priv_arena + off;
        p[0] = (uint8_t)(v & 0xFFu); p[1] = (uint8_t)((v >> 8) & 0xFFu);
        p[2] = (uint8_t)((v >> 16) & 0xFFu); p[3] = (uint8_t)((v >> 24) & 0xFFu);
    }
    return lean_box(0);
}

LEAN_EXPORT uint64_t ng_priv_rd64(uint64_t off) {
    if (!priv_in_range(off, 8ULL)) return 0ULL;
    const uint8_t * p = g_tls_priv_arena + off;
    uint64_t r = 0ULL;
    for (int i = 0; i < 8; i++) r |= ((uint64_t)p[i]) << (i * 8);
    return r;
}

LEAN_EXPORT lean_object * ng_priv_wr64(uint64_t off, uint64_t v) {
    if (priv_in_range(off, 8ULL)) {
        uint8_t * p = g_tls_priv_arena + off;
        for (int i = 0; i < 8; i++) p[i] = (uint8_t)((v >> (i * 8)) & 0xFFULL);
    }
    return lean_box(0);
}

LEAN_EXPORT lean_object * ng_priv_read_bytes(uint64_t off, uint32_t len) {
    if (!priv_in_range(off, (uint64_t)len)) return lean_alloc_sarray(1u, 0u, 0u);
    lean_obj_res out = lean_alloc_sarray(1u, (size_t)len, (size_t)len);
    uint8_t * dst = lean_sarray_cptr(out);
    for (uint32_t i = 0u; i < len; i++) dst[i] = g_tls_priv_arena[off + i];
    return out;
}

LEAN_EXPORT lean_object * ng_priv_write_bytes(uint64_t off, b_lean_obj_arg ba, uint32_t src_off, uint32_t len) {
    size_t sz = lean_sarray_size(ba);
    if (src_off <= sz && (size_t)len <= sz - (size_t)src_off && priv_in_range(off, (uint64_t)len)) {
        const uint8_t * src = lean_sarray_cptr(ba) + src_off;
        for (uint32_t i = 0u; i < len; i++) g_tls_priv_arena[off + i] = src[i];
    }
    return lean_box(0);
}

LEAN_EXPORT lean_object * ng_priv_zero(uint64_t off, uint64_t len) {
    if (priv_in_range(off, len)) {
        for (uint64_t i = 0ULL; i < len; i++) g_tls_priv_arena[off + i] = 0u;
    }
    return lean_box(0);
}

LEAN_EXPORT lean_object * ng_priv_move(uint64_t dst_off, uint64_t src_off, uint64_t len) {
    if (priv_in_range(dst_off, len) && priv_in_range(src_off, len)) {
        if (dst_off <= src_off) {
            for (uint64_t i = 0ULL; i < len; i++) g_tls_priv_arena[dst_off + i] = g_tls_priv_arena[src_off + i];
        } else {
            for (uint64_t i = len; i > 0ULL; i--) g_tls_priv_arena[dst_off + i - 1ULL] = g_tls_priv_arena[src_off + i - 1ULL];
        }
    }
    return lean_box(0);
}

void net_tls_el1_exc_panic(uint64_t esr, uint64_t elr, uint64_t far, uint64_t sp) {
    char msg[192];
    size_t pos = 0u;
    put_str(msg, sizeof(msg), &pos, "[NETGUEST] EL1 EXCEPTION esr=");
    put_hex_u64(msg, sizeof(msg), &pos, esr);
    put_str(msg, sizeof(msg), &pos, " elr=");
    put_hex_u64(msg, sizeof(msg), &pos, elr);
    put_str(msg, sizeof(msg), &pos, " far=");
    put_hex_u64(msg, sizeof(msg), &pos, far);
    put_str(msg, sizeof(msg), &pos, " sp=");
    put_hex_u64(msg, sizeof(msg), &pos, sp);
    put_str(msg, sizeof(msg), &pos, "\n");
    ln_uk_console_write(msg, pos);
    ln_uk_exit(1ULL);
    for (;;) __asm__ __volatile__("wfe" ::: "memory");
}

void net_tls_el1_boot(uint64_t secret_addr, uint64_t shared_base, uint64_t guest_base, uint64_t guest_limit) {
    (void)secret_addr;
    (void)guest_base;
    g_shared_base = (uintptr_t)shared_base;

    uintptr_t cur_sp = 0u;
    __asm__ __volatile__("mov %0, sp" : "=r"(cur_sp));

    uintptr_t heap_start = ((uintptr_t)_el1_bss_end + (uintptr_t)4095u) & ~(uintptr_t)4095u;
    uintptr_t heap_end = (cur_sp > heap_start + (uintptr_t)131072u)
        ? (cur_sp - (uintptr_t)65536u)
        : (uintptr_t)guest_limit;
    if (heap_end <= heap_start) heap_end = (uintptr_t)guest_limit;
    ln_uk_heap_init(heap_start, heap_end);

    lean_object * init_res = initialize_silo__guests_NetGuest_Main(1u);
    if (init_res) lean_dec(init_res);

    uint64_t rc = silo_net_guest_main();
    ln_uk_exit(rc);
    for (;;) __asm__ __volatile__("wfe" ::: "memory");
}
