/* Freestanding Lean 4.35.0 runtime extensions & Silo EL2 HVC bridges for Winnow EL1 */
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include "lean/lean.h"

#define WINNOW_SHM_RNG_OFF  0x00040000ULL
#define WINNOW_SHM_KV_OFF   0x00040100ULL
#define WINNOW_SHM_NET_OFF  0x00041000ULL
#define WINNOW_KV_MAX_KEY   64u
#define WINNOW_KV_MAX_VAL   2048u
#define WINNOW_NET_MAX_REQ  2048u
#define WINNOW_NET_MAX_RESP 16000u

#define HVC_TIME_MS         9ULL
#define HVC_WINNOW_RNG      11ULL
#define HVC_WINNOW_KV       12ULL
#define HVC_WINNOW_NET      13ULL

volatile uintptr_t g_winnow_shared_base = 0u;
volatile uint8_t   g_winnow_exit_requested = 0u;

static inline uint64_t winnow_hvc(uint64_t op, uint64_t a0, uint64_t a1, uint64_t a2) {
    register uint64_t x0 __asm__("x0") = op;
    register uint64_t x1 __asm__("x1") = a0;
    register uint64_t x2 __asm__("x2") = a1;
    register uint64_t x3 __asm__("x3") = a2;
    __asm__ __volatile__("hvc #0" : "+r"(x0) : "r"(x1), "r"(x2), "r"(x3) : "memory");
    return x0;
}

static inline void dcache_civac_range(uintptr_t addr, size_t len) {
    uintptr_t p = addr & ~(uintptr_t)63u;
    uintptr_t end = addr + len;
    while (p < end) {
        __asm__ __volatile__("dc civac, %0" :: "r"(p) : "memory");
        p += 64u;
    }
    __asm__ __volatile__("dsb sy" ::: "memory");
}

/* ============================================================================
 * Missing Lean 4.35.0 Array / ByteArray / String / Float / Nat ABI symbols
 * ============================================================================ */

lean_obj_res lean_copy_expand_array(lean_obj_arg a, bool expand) {
    size_t sz = lean_array_size(a);
    size_t cap = lean_array_capacity(a);
    size_t new_cap = expand ? (cap == 0u ? 4u : cap * 2u) : cap;
    if (new_cap < sz) new_cap = sz;
    size_t bytes = sizeof(lean_array_object) + sizeof(lean_object *) * new_cap;
    lean_array_object * dst = (lean_array_object *)ln_uk_alloc_bytes(bytes);
    dst->m_header.m_rc = 1;
    dst->m_header.m_cs_sz = 0;
    dst->m_header.m_other = 0;
    dst->m_header.m_tag = LEAN_ARRAY_TAG;
    dst->m_size = sz;
    dst->m_capacity = new_cap;
    lean_object ** s = lean_array_cptr(a);
    for (size_t i = 0u; i < sz; i++) {
        lean_inc(s[i]);
        dst->m_data[i] = s[i];
    }
    lean_dec(a);
    return (lean_object *)dst;
}

lean_obj_res lean_array_get_panic(lean_obj_arg def_val) {
    return def_val;
}

lean_obj_res lean_array_set_panic(lean_obj_arg a, lean_obj_arg v) {
    lean_dec(v);
    return a;
}

size_t lean_usize_once_cold(size_t * loc, lean_once_cell_t * tok, size_t (*init)(void)) {
    if (tok->state == 0) {
        *loc = init();
        tok->state = 1;
    }
    return *loc;
}

double lean_float_once_cold(double * loc, lean_once_cell_t * tok, double (*init)(void)) {
    if (tok->state == 0) {
        *loc = init();
        tok->state = 1;
    }
    return *loc;
}

lean_obj_res lean_byte_array_copy_slice(b_lean_obj_arg src, b_lean_obj_arg soff,
                                        lean_obj_arg dst, b_lean_obj_arg doff,
                                        b_lean_obj_arg len, uint8_t exact) {
    size_t s_off = lean_is_scalar(soff) ? lean_unbox(soff) : 0u;
    size_t d_off = lean_is_scalar(doff) ? lean_unbox(doff) : 0u;
    size_t n     = lean_is_scalar(len) ? lean_unbox(len) : 0u;
    size_t s_sz  = lean_sarray_size(src);
    if (s_off >= s_sz || n == 0u) return dst;
    if (n > s_sz - s_off) n = s_sz - s_off;

    size_t d_sz  = lean_sarray_size(dst);
    size_t new_sz = d_off + n;
    size_t req_sz = new_sz > d_sz ? new_sz : d_sz;
    size_t cap    = lean_sarray_capacity(dst);

    lean_obj_res out;
    if (req_sz > cap) {
        size_t new_cap = exact ? req_sz : (cap * 2u > req_sz ? cap * 2u : req_sz);
        out = lean_copy_sarray(dst, new_cap);
    } else if (!lean_is_exclusive(dst)) {
        out = lean_copy_sarray(dst, cap);
    } else {
        out = dst;
    }

    const uint8_t * sp = ((const lean_sarray_object *)src)->m_data + s_off;
    uint8_t * dp = lean_sarray_cptr(out);
    if (d_off > d_sz) {
        for (size_t i = d_sz; i < d_off; i++) dp[i] = 0u;
    }
    if (sp != dp + d_off) {
        if (dp + d_off < sp) {
            for (size_t i = 0u; i < n; i++) dp[d_off + i] = sp[i];
        } else {
            for (size_t i = n; i > 0u; i--) dp[d_off + i - 1u] = sp[i - 1u];
        }
    }
    lean_sarray_set_size(out, req_sz);
    return out;
}

uint64_t lean_byte_array_hash(b_lean_obj_arg a) {
    size_t sz = lean_sarray_size(a);
    const uint8_t * p = ((const lean_sarray_object *)a)->m_data;
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0u; i < sz; i++) {
        h ^= (uint64_t)p[i];
        h *= 1099511628211ULL;
    }
    return h;
}

uint64_t lean_string_hash(b_lean_obj_arg s) {
    size_t sz = lean_string_byte_size(s);
    const uint8_t * p = (const uint8_t *)lean_string_cstr(s);
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0u; i < sz; i++) {
        h ^= (uint64_t)p[i];
        h *= 1099511628211ULL;
    }
    return h;
}

uint8_t lean_string_dec_lt(b_lean_obj_arg s1, b_lean_obj_arg s2) {
    size_t n1 = lean_string_byte_size(s1);
    size_t n2 = lean_string_byte_size(s2);
    const uint8_t * p1 = (const uint8_t *)lean_string_cstr(s1);
    const uint8_t * p2 = (const uint8_t *)lean_string_cstr(s2);
    size_t m = n1 < n2 ? n1 : n2;
    for (size_t i = 0u; i < m; i++) {
        if (p1[i] != p2[i]) return p1[i] < p2[i] ? 1u : 0u;
    }
    return n1 < n2 ? 1u : 0u;
}

static size_t utf8_char_len_at(const uint8_t * p, size_t max_b, size_t pos) {
    if (pos >= max_b) return 0u;
    uint8_t b0 = p[pos];
    if (b0 < 0x80u) return 1u;
    if ((b0 & 0xE0u) == 0xC0u) return (pos + 2u <= max_b) ? 2u : (max_b - pos);
    if ((b0 & 0xF0u) == 0xE0u) return (pos + 3u <= max_b) ? 3u : (max_b - pos);
    if ((b0 & 0xF8u) == 0xF0u) return (pos + 4u <= max_b) ? 4u : (max_b - pos);
    return 1u;
}

static uint32_t utf8_decode_bytes(const uint8_t * p, size_t max_b, size_t pos, size_t * out_adv) {
    if (pos >= max_b) {
        if (out_adv) *out_adv = 0u;
        return 0u;
    }
    uint8_t b0 = p[pos];
    if (b0 < 0x80u) {
        if (out_adv) *out_adv = 1u;
        return (uint32_t)b0;
    }
    if ((b0 & 0xE0u) == 0xC0u && pos + 1u < max_b) {
        if (out_adv) *out_adv = 2u;
        return (((uint32_t)b0 & 0x1Fu) << 6) | ((uint32_t)p[pos + 1u] & 0x3Fu);
    }
    if ((b0 & 0xF0u) == 0xE0u && pos + 2u < max_b) {
        if (out_adv) *out_adv = 3u;
        return (((uint32_t)b0 & 0x0Fu) << 12) |
               (((uint32_t)p[pos + 1u] & 0x3Fu) << 6) |
               ((uint32_t)p[pos + 2u] & 0x3Fu);
    }
    if ((b0 & 0xF8u) == 0xF0u && pos + 3u < max_b) {
        if (out_adv) *out_adv = 4u;
        return (((uint32_t)b0 & 0x07u) << 18) |
               (((uint32_t)p[pos + 1u] & 0x3Fu) << 12) |
               (((uint32_t)p[pos + 2u] & 0x3Fu) << 6) |
               ((uint32_t)p[pos + 3u] & 0x3Fu);
    }
    if (out_adv) *out_adv = 1u;
    return 0xFFFDu;
}

static size_t utf8_encode_cp(uint32_t cp, uint8_t out[4]) {
    if (cp <= 0x7Fu) {
        out[0] = (uint8_t)cp;
        return 1u;
    }
    if (cp <= 0x7FFu) {
        out[0] = (uint8_t)(0xC0u | (cp >> 6));
        out[1] = (uint8_t)(0x80u | (cp & 0x3Fu));
        return 2u;
    }
    if (cp <= 0xFFFFu) {
        out[0] = (uint8_t)(0xE0u | (cp >> 12));
        out[1] = (uint8_t)(0x80u | ((cp >> 6) & 0x3Fu));
        out[2] = (uint8_t)(0x80u | (cp & 0x3Fu));
        return 3u;
    }
    out[0] = (uint8_t)(0xF0u | (cp >> 18));
    out[1] = (uint8_t)(0x80u | ((cp >> 12) & 0x3Fu));
    out[2] = (uint8_t)(0x80u | ((cp >> 6) & 0x3Fu));
    out[3] = (uint8_t)(0x80u | (cp & 0x3Fu));
    return 4u;
}

uint32_t lean_string_utf8_get_fast(b_lean_obj_arg s, b_lean_obj_arg i) {
    size_t pos = lean_unbox(i);
    size_t max_b = lean_string_byte_size(s);
    return utf8_decode_bytes((const uint8_t *)lean_string_cstr(s), max_b, pos, NULL);
}

uint32_t lean_string_utf8_get(b_lean_obj_arg s, b_lean_obj_arg i) {
    if (!lean_is_scalar(i)) return 0u;
    return lean_string_utf8_get_fast(s, i);
}

lean_obj_res lean_string_utf8_next_fast(b_lean_obj_arg s, b_lean_obj_arg i) {
    size_t pos = lean_unbox(i);
    size_t max_b = lean_string_byte_size(s);
    size_t adv = utf8_char_len_at((const uint8_t *)lean_string_cstr(s), max_b, pos);
    return lean_box(pos + (adv > 0u ? adv : 1u));
}

lean_obj_res lean_string_utf8_next(b_lean_obj_arg s, b_lean_obj_arg i) {
    if (!lean_is_scalar(i)) return lean_box(0u);
    size_t pos = lean_unbox(i);
    size_t max_b = lean_string_byte_size(s);
    if (pos >= max_b) return lean_box(pos + 1u);
    return lean_string_utf8_next_fast(s, i);
}

lean_obj_res lean_string_utf8_prev(b_lean_obj_arg s, b_lean_obj_arg i) {
    if (!lean_is_scalar(i)) return lean_box(0u);
    size_t pos = lean_unbox(i);
    size_t max_b = lean_string_byte_size(s);
    if (pos == 0u) return lean_box(0u);
    if (pos > max_b) pos = max_b;
    const uint8_t * p = (const uint8_t *)lean_string_cstr(s);
    pos--;
    while (pos > 0u && (p[pos] & 0xC0u) == 0x80u) pos--;
    return lean_box(pos);
}

lean_obj_res lean_string_push(lean_obj_arg s, uint32_t c) {
    uint8_t enc[4];
    size_t clen = utf8_encode_cp(c, enc);
    size_t old_b = lean_string_byte_size(s);
    const char * src = lean_string_cstr(s);
    size_t new_b = old_b + clen;
    size_t sz = sizeof(lean_string_object) + new_b + 1u;
    lean_string_object * o = (lean_string_object *)ln_uk_alloc_bytes(sz);
    o->m_header.m_rc = 1;
    o->m_header.m_cs_sz = 0;
    o->m_header.m_other = 0;
    o->m_header.m_tag = LEAN_STRING_TAG;
    o->m_size = new_b + 1u;
    o->m_capacity = new_b + 1u;
    o->m_length = lean_unbox(lean_string_length(s)) + 1u;
    for (size_t i = 0u; i < old_b; i++) o->m_data[i] = src[i];
    for (size_t i = 0u; i < clen; i++) o->m_data[old_b + i] = (char)enc[i];
    o->m_data[new_b] = '\0';
    lean_dec(s);
    return (lean_object *)o;
}

lean_obj_res lean_string_utf8_set(lean_obj_arg s, b_lean_obj_arg i, uint32_t c) {
    if (!lean_is_scalar(i)) return s;
    size_t pos = lean_unbox(i);
    size_t old_b = lean_string_byte_size(s);
    if (pos >= old_b) return s;
    const uint8_t * src = (const uint8_t *)lean_string_cstr(s);
    size_t old_clen = utf8_char_len_at(src, old_b, pos);
    uint8_t enc[4];
    size_t new_clen = utf8_encode_cp(c, enc);
    size_t new_b = old_b - old_clen + new_clen;
    size_t sz = sizeof(lean_string_object) + new_b + 1u;
    lean_string_object * o = (lean_string_object *)ln_uk_alloc_bytes(sz);
    o->m_header.m_rc = 1;
    o->m_header.m_cs_sz = 0;
    o->m_header.m_other = 0;
    o->m_header.m_tag = LEAN_STRING_TAG;
    o->m_size = new_b + 1u;
    o->m_capacity = new_b + 1u;
    o->m_length = lean_unbox(lean_string_length(s));
    size_t k = 0u;
    for (size_t j = 0u; j < pos; j++) o->m_data[k++] = (char)src[j];
    for (size_t j = 0u; j < new_clen; j++) o->m_data[k++] = (char)enc[j];
    for (size_t j = pos + old_clen; j < old_b; j++) o->m_data[k++] = (char)src[j];
    o->m_data[k] = '\0';
    lean_dec(s);
    return (lean_object *)o;
}

lean_obj_res lean_string_utf8_extract(b_lean_obj_arg s, b_lean_obj_arg b, b_lean_obj_arg e) {
    size_t max_b = lean_string_byte_size(s);
    size_t sb = lean_is_scalar(b) ? lean_unbox(b) : 0u;
    size_t eb = lean_is_scalar(e) ? lean_unbox(e) : max_b;
    if (sb > max_b) sb = max_b;
    if (eb > max_b) eb = max_b;
    if (sb >= eb) return lean_mk_string_from_bytes("", 0u);
    return lean_mk_string_from_bytes(lean_string_cstr(s) + sb, eb - sb);
}

lean_obj_res lean_string_data(lean_obj_arg s) {
    size_t max_b = lean_string_byte_size(s);
    const uint8_t * p = (const uint8_t *)lean_string_cstr(s);
    lean_object * rev = lean_box(0);
    size_t pos = 0u;
    while (pos < max_b) {
        size_t adv = 0u;
        uint32_t cp = utf8_decode_bytes(p, max_b, pos, &adv);
        lean_object * node = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(node, 0, lean_box_uint32(cp));
        lean_ctor_set(node, 1, rev);
        rev = node;
        pos += (adv > 0u ? adv : 1u);
    }
    lean_dec(s);
    /* reverse rev in-place */
    lean_object * list = lean_box(0);
    while (!lean_is_scalar(rev)) {
        lean_object * next = lean_ctor_get(rev, 1);
        lean_ctor_set(rev, 1, list);
        list = rev;
        rev = next;
    }
    return list;
}

lean_obj_res lean_cstr_to_nat(const char * n) {
    size_t acc = 0u;
    if (!n) return lean_box(0u);
    while (*n >= '0' && *n <= '9') {
        acc = acc * 10u + (size_t)(*n - '0');
        n++;
    }
    return lean_box(acc & LEAN_MAX_SMALL_NAT);
}

lean_obj_res lean_nat_pow(b_lean_obj_arg a, b_lean_obj_arg b) {
    size_t base = lean_unbox(a);
    size_t exp = lean_unbox(b);
    size_t res = 1u;
    while (exp > 0u) {
        if (exp & 1u) res *= base;
        base *= base;
        exp >>= 1;
    }
    return lean_box(res & LEAN_MAX_SMALL_NAT);
}

lean_obj_res lean_float_to_string(double a) {
    if (a != a) return lean_mk_string("NaN");
    char buf[64];
    int k = 0;
    if (a < 0.0) { buf[k++] = '-'; a = -a; }
    if ((a - a) != 0.0) {
        buf[k++] = 'i'; buf[k++] = 'n'; buf[k++] = 'f';
        return lean_mk_string_from_bytes(buf, (size_t)k);
    }
    uint64_t ipart = (uint64_t)a;
    double frac = a - (double)ipart;
    char tmp[32];
    int tn = 0;
    if (ipart == 0ULL) tmp[tn++] = '0';
    else {
        while (ipart > 0ULL && tn < 24) {
            tmp[tn++] = (char)('0' + (ipart % 10ULL));
            ipart /= 10ULL;
        }
    }
    while (tn > 0) buf[k++] = tmp[--tn];
    buf[k++] = '.';
    uint64_t f = (uint64_t)(frac * 1000.0 + 0.5);
    if (f >= 1000ULL) f = 999ULL;
    buf[k++] = (char)('0' + (f / 100ULL) % 10ULL);
    buf[k++] = (char)('0' + (f / 10ULL) % 10ULL);
    buf[k++] = (char)('0' + f % 10ULL);
    return lean_mk_string_from_bytes(buf, (size_t)k);
}

double lean_float_scaleb(double a, b_lean_obj_arg b) {
    int64_t e = lean_scalar_to_int64(b);
    if (e > 0) {
        for (int64_t i = 0; i < e && i < 1024; i++) a *= 2.0;
    } else if (e < 0) {
        for (int64_t i = 0; i < -e && i < 1024; i++) a *= 0.5;
    }
    return a;
}

/* ============================================================================
 * Silo EL2 HVC Syscall Shims exported to WinnowEl1.lean
 * ============================================================================ */

LEAN_EXPORT uint64_t winnow_hvc_time_ms(void) {
    return winnow_hvc(HVC_TIME_MS, 0ULL, 0ULL, 0ULL);
}

LEAN_EXPORT lean_obj_res winnow_hvc_rng_bytes(uint32_t n) {
    if (n > 64u) n = 64u;
    lean_obj_res arr = lean_alloc_sarray(1u, (size_t)n, (size_t)n);
    uint8_t * dst = lean_sarray_cptr(arr);
    if (n == 0u || g_winnow_shared_base == 0u) return arr;
    uintptr_t buf = g_winnow_shared_base + WINNOW_SHM_RNG_OFF;
    dcache_civac_range(buf, 64u);
    uint64_t got = winnow_hvc(HVC_WINNOW_RNG, (uint64_t)n, 0ULL, 0ULL);
    dcache_civac_range(buf, 64u);
    const volatile uint8_t * src = (const volatile uint8_t *)buf;
    for (uint32_t i = 0u; i < n; i++) {
        dst[i] = (got > 0ULL) ? src[i] : (uint8_t)(i * 17u + 3u);
    }
    return arr;
}

LEAN_EXPORT lean_obj_res winnow_hvc_kv_get(b_lean_obj_arg key) {
    if (g_winnow_shared_base == 0u) return lean_alloc_sarray(1u, 0u, 0u);
    size_t klen = lean_string_byte_size(key);
    if (klen == 0u || klen > WINNOW_KV_MAX_KEY) return lean_alloc_sarray(1u, 0u, 0u);
    uintptr_t kv = g_winnow_shared_base + WINNOW_SHM_KV_OFF;
    volatile uint32_t * hdr = (volatile uint32_t *)kv;
    volatile uint8_t * kbuf = (volatile uint8_t *)(kv + 8u);
    const char * ks = lean_string_cstr(key);
    hdr[0] = (uint32_t)klen;
    hdr[1] = 0u;
    for (size_t i = 0u; i < klen; i++) kbuf[i] = (uint8_t)ks[i];
    dcache_civac_range(kv, 256u);
    uint64_t vlen = winnow_hvc(HVC_WINNOW_KV, 0ULL, (uint64_t)klen, 0ULL);
    dcache_civac_range(kv, 8u + WINNOW_KV_MAX_KEY + WINNOW_KV_MAX_VAL);
    if (vlen == 0xFFFFFFFFFFFFFFFFULL || vlen > WINNOW_KV_MAX_VAL) {
        return lean_alloc_sarray(1u, 0u, 0u);
    }
    lean_obj_res out = lean_alloc_sarray(1u, (size_t)vlen, (size_t)vlen);
    uint8_t * dst = lean_sarray_cptr(out);
    const volatile uint8_t * vbuf = (const volatile uint8_t *)(kv + 72u);
    for (size_t i = 0u; i < (size_t)vlen; i++) dst[i] = vbuf[i];
    return out;
}

LEAN_EXPORT uint8_t winnow_hvc_kv_put(b_lean_obj_arg key, b_lean_obj_arg val) {
    if (g_winnow_shared_base == 0u) return 0u;
    size_t klen = lean_string_byte_size(key);
    size_t vlen = lean_sarray_size(val);
    if (klen == 0u || klen > WINNOW_KV_MAX_KEY || vlen > WINNOW_KV_MAX_VAL) return 0u;
    uintptr_t kv = g_winnow_shared_base + WINNOW_SHM_KV_OFF;
    volatile uint32_t * hdr = (volatile uint32_t *)kv;
    volatile uint8_t * kbuf = (volatile uint8_t *)(kv + 8u);
    volatile uint8_t * vbuf = (volatile uint8_t *)(kv + 72u);
    const char * ks = lean_string_cstr(key);
    const uint8_t * vs = ((const lean_sarray_object *)val)->m_data;
    hdr[0] = (uint32_t)klen;
    hdr[1] = (uint32_t)vlen;
    for (size_t i = 0u; i < klen; i++) kbuf[i] = (uint8_t)ks[i];
    for (size_t i = 0u; i < vlen; i++) vbuf[i] = vs[i];
    dcache_civac_range(kv, 72u + vlen);
    uint64_t ok = winnow_hvc(HVC_WINNOW_KV, 1ULL, (uint64_t)klen, (uint64_t)vlen);
    return ok ? 1u : 0u;
}

LEAN_EXPORT uint8_t winnow_hvc_kv_del(b_lean_obj_arg key) {
    if (g_winnow_shared_base == 0u) return 0u;
    size_t klen = lean_string_byte_size(key);
    if (klen == 0u || klen > WINNOW_KV_MAX_KEY) return 0u;
    uintptr_t kv = g_winnow_shared_base + WINNOW_SHM_KV_OFF;
    volatile uint32_t * hdr = (volatile uint32_t *)kv;
    volatile uint8_t * kbuf = (volatile uint8_t *)(kv + 8u);
    const char * ks = lean_string_cstr(key);
    hdr[0] = (uint32_t)klen;
    hdr[1] = 0u;
    for (size_t i = 0u; i < klen; i++) kbuf[i] = (uint8_t)ks[i];
    dcache_civac_range(kv, 128u);
    uint64_t ok = winnow_hvc(HVC_WINNOW_KV, 2ULL, (uint64_t)klen, 0ULL);
    return ok ? 1u : 0u;
}

LEAN_EXPORT uint32_t winnow_hvc_net_status(void) {
    if (g_winnow_shared_base == 0u) return 0u;
    uintptr_t nm = g_winnow_shared_base + WINNOW_SHM_NET_OFF;
    (void)winnow_hvc(HVC_WINNOW_NET, 0ULL, 0ULL, 0ULL);
    dcache_civac_range(nm, 64u);
    const volatile uint32_t * hdr = (const volatile uint32_t *)nm;
    return hdr[0]; /* bit 0=wifi_up, bit 1=dhcp_up */
}

LEAN_EXPORT lean_obj_res winnow_hvc_signet_get(b_lean_obj_arg path) {
    if (g_winnow_shared_base == 0u) return lean_mk_string("");
    size_t plen = lean_string_byte_size(path);
    if (plen == 0u || plen > WINNOW_NET_MAX_REQ) return lean_mk_string("");
    uintptr_t nm = g_winnow_shared_base + WINNOW_SHM_NET_OFF;
    volatile uint32_t * hdr = (volatile uint32_t *)nm;
    volatile uint8_t * pbuf = (volatile uint8_t *)(nm + 64u);
    const char * ps = lean_string_cstr(path);
    hdr[0] = 0u; hdr[1] = 0u; hdr[2] = (uint32_t)plen;
    for (size_t i = 0u; i < plen; i++) pbuf[i] = (uint8_t)ps[i];
    dcache_civac_range(nm, 64u + plen);
    uint64_t ok = winnow_hvc(HVC_WINNOW_NET, 1ULL, (uint64_t)plen, 0ULL);
    dcache_civac_range(nm, 64u + WINNOW_NET_MAX_RESP);
    if (ok == 0ULL) return lean_mk_string("");
    uint32_t http_st = hdr[1];
    uint32_t rlen = hdr[2];
    if (http_st < 200u || http_st >= 300u || rlen == 0u || rlen > WINNOW_NET_MAX_RESP) {
        return lean_mk_string("");
    }
    return lean_mk_string_from_bytes((const char *)(nm + 64u), (size_t)rlen);
}

LEAN_EXPORT lean_obj_res winnow_hvc_signet_post(b_lean_obj_arg path, b_lean_obj_arg body) {
    static char post_out[WINNOW_NET_MAX_RESP + 32u];
    if (g_winnow_shared_base == 0u) return lean_mk_string("ERR:0:no_shm");
    size_t plen = lean_string_byte_size(path);
    size_t blen = lean_string_byte_size(body);
    if (plen == 0u || plen > 512u || blen == 0u || blen > 1200u) {
        return lean_mk_string("ERR:0:bad_len");
    }
    uintptr_t nm = g_winnow_shared_base + WINNOW_SHM_NET_OFF;
    volatile uint32_t * hdr = (volatile uint32_t *)nm;
    volatile uint8_t * pbuf = (volatile uint8_t *)(nm + 64u);
    const char * ps = lean_string_cstr(path);
    const char * bs = lean_string_cstr(body);
    hdr[0] = 0u; hdr[1] = 0u; hdr[2] = (uint32_t)plen; hdr[3] = 0u;
    for (size_t i = 0u; i < plen; i++) pbuf[i] = (uint8_t)ps[i];
    for (size_t i = 0u; i < blen; i++) pbuf[plen + i] = (uint8_t)bs[i];
    dcache_civac_range(nm, 64u + plen + blen);
    uint64_t ok = winnow_hvc(HVC_WINNOW_NET, 2ULL, (uint64_t)plen, (uint64_t)blen);
    dcache_civac_range(nm, 64u + WINNOW_NET_MAX_RESP);
    uint32_t http_st = hdr[1];
    uint32_t rlen = hdr[2];
    uint32_t tls_err = hdr[3];
    if (rlen > WINNOW_NET_MAX_RESP) rlen = WINNOW_NET_MAX_RESP;
    size_t op = 0u;
    if (ok != 0ULL && http_st >= 200u && http_st < 300u && rlen > 0u) {
        post_out[op++] = 'O'; post_out[op++] = 'K'; post_out[op++] = ':';
        for (size_t i = 0u; i < (size_t)rlen; i++) post_out[op++] = (char)pbuf[i];
        return lean_mk_string_from_bytes(post_out, op);
    }
    post_out[op++] = 'E'; post_out[op++] = 'R'; post_out[op++] = 'R'; post_out[op++] = ':';
    uint32_t code = (http_st > 0u) ? http_st : tls_err;
    if (http_st == 0u) {
        post_out[op++] = 'n'; post_out[op++] = 'e'; post_out[op++] = 't'; post_out[op++] = ':';
    }
    char tmp[16];
    int tn = 0;
    if (code == 0u) tmp[tn++] = '0';
    else { uint32_t v = code; while (v > 0u && tn < 16) { tmp[tn++] = (char)('0' + (v % 10u)); v /= 10u; } }
    while (tn > 0) post_out[op++] = tmp[--tn];
    if (rlen > 0u) {
        post_out[op++] = ':';
        for (size_t i = 0u; i < (size_t)rlen; i++) post_out[op++] = (char)pbuf[i];
    }
    return lean_mk_string_from_bytes(post_out, op);
}

LEAN_EXPORT lean_obj_res winnow_hvc_request_exit_silo(void) {
    g_winnow_exit_requested = 1u;
    return lean_box(0);
}

LEAN_EXPORT lean_obj_res winnow_hvc_log(b_lean_obj_arg s) {
    size_t sz = lean_string_byte_size(s);
    if (sz > 0u) {
        (void)winnow_hvc(10ULL, (uint64_t)(uintptr_t)lean_string_cstr(s), (uint64_t)sz, 0ULL);
    }
    return lean_box(0);
}

/* ============================================================================
 * Lean 4.35.0 Init / Std / Array / List / String Runtime Completion
 * ============================================================================ */

static lean_sarray_object g_empty_bytearray_obj = {
    { 0, 0, 1u, LEAN_SARRAY_TAG },
    0u, 0u
};
lean_object * l_ByteArray_empty = (lean_object *)&g_empty_bytearray_obj;

static lean_array_object g_empty_array_obj = {
    { 0, 0, 0u, LEAN_ARRAY_TAG },
    0u, 0u
};

lean_object * l_Array_instInhabited___redArg(void) {
    return (lean_object *)&g_empty_array_obj;
}

lean_object * l_outOfBounds___redArg(lean_object * def_val) {
    return def_val;
}

lean_object * lean_mk_thunk(lean_object * f) {
    lean_object * res = lean_apply_1(f, lean_box(0));
    return res;
}

double round(double x) {
    if (x != x) return x;
    return (x >= 0.0) ? (double)(int64_t)(x + 0.5) : (double)(int64_t)(x - 0.5);
}

double l_Float_ofScientific(lean_object * m_obj, uint8_t s, lean_object * e_obj) {
    double val = (double)lean_unbox(m_obj);
    size_t exp = lean_unbox(e_obj);
    lean_dec(m_obj);
    lean_dec(e_obj);
    double factor = 1.0;
    for (size_t i = 0u; i < exp && i < 308u; i++) factor *= 10.0;
    return s ? (val / factor) : (val * factor);
}

lean_object * l_Int_toNat(b_lean_obj_arg a) {
    int64_t v = lean_scalar_to_int64(a);
    return lean_box(v > 0 ? (size_t)v : 0u);
}

uint64_t lean_int64_of_int(b_lean_obj_arg a) {
    return (uint64_t)lean_scalar_to_int64(a);
}

uint8_t lean_int64_dec_lt(uint64_t a, uint64_t b) {
    return ((int64_t)a < (int64_t)b) ? 1u : 0u;
}

uint8_t lean_int64_dec_le(uint64_t a, uint64_t b) {
    return ((int64_t)a <= (int64_t)b) ? 1u : 0u;
}

uint8_t l_ByteArray_isEmpty(b_lean_obj_arg b) {
    return (lean_sarray_size(b) == 0u) ? 1u : 0u;
}

lean_object * l_Array_ofFn___redArg(lean_object * n_obj, lean_object * f) {
    size_t n = lean_unbox(n_obj);
    lean_dec(n_obj);
    size_t bytes = sizeof(lean_array_object) + sizeof(lean_object *) * n;
    lean_array_object * dst = (lean_array_object *)ln_uk_alloc_bytes(bytes);
    dst->m_header.m_rc = 1;
    dst->m_header.m_cs_sz = 0;
    dst->m_header.m_other = 0;
    dst->m_header.m_tag = LEAN_ARRAY_TAG;
    dst->m_size = n;
    dst->m_capacity = n;
    for (size_t i = 0u; i < n; i++) {
        lean_inc(f);
        dst->m_data[i] = lean_apply_1(f, lean_box(i));
    }
    lean_dec(f);
    return (lean_object *)dst;
}

lean_object * l_Array_insertIdxIfInBounds___redArg(lean_object * a, b_lean_obj_arg idx_obj, lean_object * v) {
    size_t n = lean_array_size(a);
    size_t idx = lean_is_scalar(idx_obj) ? lean_unbox(idx_obj) : (n + 1u);
    if (idx > n) {
        lean_dec(v);
        return a;
    }
    size_t bytes = sizeof(lean_array_object) + sizeof(lean_object *) * (n + 1u);
    lean_array_object * dst = (lean_array_object *)ln_uk_alloc_bytes(bytes);
    dst->m_header.m_rc = 1;
    dst->m_header.m_cs_sz = 0;
    dst->m_header.m_other = 0;
    dst->m_header.m_tag = LEAN_ARRAY_TAG;
    dst->m_size = n + 1u;
    dst->m_capacity = n + 1u;
    for (size_t i = 0u; i < idx; i++) {
        lean_object * e = lean_array_uget_borrowed(a, i);
        lean_inc(e);
        dst->m_data[i] = e;
    }
    dst->m_data[idx] = v;
    for (size_t i = idx; i < n; i++) {
        lean_object * e = lean_array_uget_borrowed(a, i);
        lean_inc(e);
        dst->m_data[i + 1u] = e;
    }
    lean_dec(a);
    return (lean_object *)dst;
}

lean_object * l_Char_utf8Size(uint32_t c) {
    if (c <= 0x7Fu) return lean_box(1u);
    if (c <= 0x7FFu) return lean_box(2u);
    if (c <= 0xFFFFu) return lean_box(3u);
    return lean_box(4u);
}

lean_object * lean_string_utf8_extract_fast(b_lean_obj_arg s, b_lean_obj_arg b, b_lean_obj_arg e) {
    return lean_string_utf8_extract(s, b, e);
}

lean_object * l_String_decLE___boxed(b_lean_obj_arg a, b_lean_obj_arg b) {
    uint8_t eq = lean_string_dec_eq(a, b);
    uint8_t lt = lean_string_dec_lt(a, b);
    return lean_box((eq || lt) ? 1u : 0u);
}

lean_object * lean_array_get_borrowed(b_lean_obj_arg def_val, b_lean_obj_arg a, b_lean_obj_arg i) {
    if (lean_is_scalar(i)) {
        size_t idx = lean_unbox(i);
        if (idx < lean_array_size(a)) return lean_array_uget_borrowed(a, idx);
    }
    return (lean_object *)def_val;
}

lean_object * lean_array_mk(lean_object * xs) {
    size_t n = 0u;
    lean_object * cur = xs;
    while (!lean_is_scalar(cur)) {
        n++;
        cur = lean_ctor_get(cur, 1);
    }
    size_t bytes = sizeof(lean_array_object) + sizeof(lean_object *) * n;
    lean_array_object * arr = (lean_array_object *)ln_uk_alloc_bytes(bytes);
    arr->m_header.m_rc = 1;
    arr->m_header.m_cs_sz = 0;
    arr->m_header.m_other = 0;
    arr->m_header.m_tag = LEAN_ARRAY_TAG;
    arr->m_size = n;
    arr->m_capacity = n;
    cur = xs;
    for (size_t i = 0u; i < n; i++) {
        lean_object * h = lean_ctor_get(cur, 0);
        lean_inc(h);
        arr->m_data[i] = h;
        cur = lean_ctor_get(cur, 1);
    }
    lean_dec(xs);
    return (lean_object *)arr;
}

lean_object * l_Array_append___redArg(lean_object * a1, b_lean_obj_arg a2) {
    size_t n1 = lean_array_size(a1);
    size_t n2 = lean_array_size(a2);
    if (n2 == 0u) return a1;
    size_t bytes = sizeof(lean_array_object) + sizeof(lean_object *) * (n1 + n2);
    lean_array_object * dst = (lean_array_object *)ln_uk_alloc_bytes(bytes);
    dst->m_header.m_rc = 1;
    dst->m_header.m_cs_sz = 0;
    dst->m_header.m_other = 0;
    dst->m_header.m_tag = LEAN_ARRAY_TAG;
    dst->m_size = n1 + n2;
    dst->m_capacity = n1 + n2;
    for (size_t i = 0u; i < n1; i++) {
        lean_object * e = lean_array_uget_borrowed(a1, i);
        lean_inc(e);
        dst->m_data[i] = e;
    }
    for (size_t i = 0u; i < n2; i++) {
        lean_object * e = lean_array_uget_borrowed(a2, i);
        lean_inc(e);
        dst->m_data[n1 + i] = e;
    }
    lean_dec(a1);
    return (lean_object *)dst;
}

lean_object * l_Array_extract___redArg(b_lean_obj_arg a, b_lean_obj_arg b_obj, b_lean_obj_arg e_obj) {
    size_t sz = lean_array_size(a);
    size_t b = lean_is_scalar(b_obj) ? lean_unbox(b_obj) : 0u;
    size_t e = lean_is_scalar(e_obj) ? lean_unbox(e_obj) : sz;
    if (b > sz) b = sz;
    if (e > sz) e = sz;
    size_t n = (e > b) ? (e - b) : 0u;
    size_t bytes = sizeof(lean_array_object) + sizeof(lean_object *) * n;
    lean_array_object * dst = (lean_array_object *)ln_uk_alloc_bytes(bytes);
    dst->m_header.m_rc = 1;
    dst->m_header.m_cs_sz = 0;
    dst->m_header.m_other = 0;
    dst->m_header.m_tag = LEAN_ARRAY_TAG;
    dst->m_size = n;
    dst->m_capacity = n;
    for (size_t i = 0u; i < n; i++) {
        lean_object * elem = lean_array_uget_borrowed(a, b + i);
        lean_inc(elem);
        dst->m_data[i] = elem;
    }
    return (lean_object *)dst;
}

lean_object * l_Array_range(lean_object * n_obj) {
    size_t n = lean_unbox(n_obj);
    lean_dec(n_obj);
    size_t bytes = sizeof(lean_array_object) + sizeof(lean_object *) * n;
    lean_array_object * dst = (lean_array_object *)ln_uk_alloc_bytes(bytes);
    dst->m_header.m_rc = 1;
    dst->m_header.m_cs_sz = 0;
    dst->m_header.m_other = 0;
    dst->m_header.m_tag = LEAN_ARRAY_TAG;
    dst->m_size = n;
    dst->m_capacity = n;
    for (size_t i = 0u; i < n; i++) dst->m_data[i] = lean_box(i);
    return (lean_object *)dst;
}

lean_object * l_Array_reverse___redArg(lean_object * a) {
    lean_object * r = lean_ensure_exclusive_array(a);
    size_t n = lean_array_size(r);
    lean_object ** d = lean_array_cptr(r);
    for (size_t i = 0u; i < n / 2u; i++) {
        lean_object * tmp = d[i];
        d[i] = d[n - 1u - i];
        d[n - 1u - i] = tmp;
    }
    return r;
}

lean_object * l_Array_zipIdx___redArg(lean_object * a, lean_object * start_obj) {
    size_t start = lean_unbox(start_obj);
    lean_dec(start_obj);
    size_t n = lean_array_size(a);
    size_t bytes = sizeof(lean_array_object) + sizeof(lean_object *) * n;
    lean_array_object * dst = (lean_array_object *)ln_uk_alloc_bytes(bytes);
    dst->m_header.m_rc = 1;
    dst->m_header.m_cs_sz = 0;
    dst->m_header.m_other = 0;
    dst->m_header.m_tag = LEAN_ARRAY_TAG;
    dst->m_size = n;
    dst->m_capacity = n;
    for (size_t i = 0u; i < n; i++) {
        lean_object * e = lean_array_uget_borrowed(a, i);
        lean_inc(e);
        lean_object * pair = lean_alloc_ctor(0, 2, 0);
        lean_ctor_set(pair, 0, e);
        lean_ctor_set(pair, 1, lean_box(start + i));
        dst->m_data[i] = pair;
    }
    lean_dec(a);
    return (lean_object *)dst;
}

lean_object * l_ByteArray_extract(b_lean_obj_arg a, b_lean_obj_arg b_obj, b_lean_obj_arg e_obj) {
    size_t sz = lean_sarray_size(a);
    size_t b = lean_is_scalar(b_obj) ? lean_unbox(b_obj) : 0u;
    size_t e = lean_is_scalar(e_obj) ? lean_unbox(e_obj) : sz;
    if (b > sz) b = sz;
    if (e > sz) e = sz;
    size_t n = (e > b) ? (e - b) : 0u;
    lean_obj_res out = lean_alloc_sarray(1u, n, n);
    const uint8_t * sp = ((const lean_sarray_object *)a)->m_data + b;
    uint8_t * dp = lean_sarray_cptr(out);
    for (size_t i = 0u; i < n; i++) dp[i] = sp[i];
    return out;
}

lean_object * l_ByteArray_toList(b_lean_obj_arg a) {
    size_t sz = lean_sarray_size(a);
    const uint8_t * p = ((const lean_sarray_object *)a)->m_data;
    lean_object * list = lean_box(0);
    for (size_t i = sz; i > 0u; i--) {
        lean_object * node = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(node, 0, lean_box((size_t)p[i - 1u]));
        lean_ctor_set(node, 1, list);
        list = node;
    }
    return list;
}

lean_object * l_List_foldl___at___00Array_appendList_spec__0___redArg(lean_object * arr, lean_object * xs) {
    lean_object * cur = xs;
    while (!lean_is_scalar(cur)) {
        lean_object * h = lean_ctor_get(cur, 0);
        lean_inc(h);
        arr = lean_array_push(arr, h);
        cur = lean_ctor_get(cur, 1);
    }
    lean_dec(xs);
    return arr;
}

lean_object * l_List_head_x3f___redArg(b_lean_obj_arg xs) {
    if (lean_is_scalar(xs)) return lean_box(0);
    lean_object * h = lean_ctor_get(xs, 0);
    lean_inc(h);
    lean_object * some = lean_alloc_ctor(1, 1, 0);
    lean_ctor_set(some, 0, h);
    return some;
}

lean_object * l_List_get_x21Internal___redArg(lean_object * def_val, b_lean_obj_arg xs, lean_object * idx_obj) {
    size_t idx = lean_is_scalar(idx_obj) ? lean_unbox(idx_obj) : (size_t)-1;
    lean_dec(idx_obj);
    b_lean_obj_arg cur = xs;
    size_t i = 0u;
    while (!lean_is_scalar(cur)) {
        if (i == idx) {
            lean_object * val = lean_ctor_get(cur, 0);
            lean_inc(val);
            lean_dec(def_val);
            return val;
        }
        cur = lean_ctor_get(cur, 1);
        i++;
    }
    return def_val;
}

lean_object * l_List_drop___redArg(b_lean_obj_arg n_obj, b_lean_obj_arg xs) {
    size_t n = lean_is_scalar(n_obj) ? lean_unbox(n_obj) : 0u;
    lean_object * cur = (lean_object *)xs;
    while (n > 0u && !lean_is_scalar(cur)) {
        cur = lean_ctor_get(cur, 1);
        n--;
    }
    lean_inc(cur);
    return cur;
}

lean_object * l___private_Init_Data_List_Impl_0__List_takeTR_go___redArg(b_lean_obj_arg full, lean_object * xs, lean_object * n_obj, lean_object * acc) {
    size_t n = lean_is_scalar(n_obj) ? lean_unbox(n_obj) : 0u;
    lean_dec(n_obj);
    lean_object * cur = xs;
    lean_object * arr = acc;
    while (n > 0u && !lean_is_scalar(cur)) {
        lean_object * h = lean_ctor_get(cur, 0);
        lean_object * t = lean_ctor_get(cur, 1);
        lean_inc(h);
        lean_inc(t);
        lean_dec_ref(cur);
        arr = lean_array_push(arr, h);
        cur = t;
        n--;
    }
    if (lean_is_scalar(cur)) {
        lean_dec(arr);
        lean_inc((lean_object *)full);
        return (lean_object *)full;
    }
    lean_dec(cur);
    return lean_array_to_list(arr);
}

lean_object * l___private_Init_Data_List_Impl_0__List_eraseIdxTR_go___redArg(b_lean_obj_arg full, lean_object * xs, lean_object * idx_obj, lean_object * acc) {
    size_t idx = lean_is_scalar(idx_obj) ? lean_unbox(idx_obj) : (size_t)-1;
    lean_dec(idx_obj);
    lean_object * cur = xs;
    lean_object * arr = acc;
    while (idx > 0u && !lean_is_scalar(cur)) {
        lean_object * h = lean_ctor_get(cur, 0);
        lean_object * t = lean_ctor_get(cur, 1);
        lean_inc(h);
        lean_inc(t);
        lean_dec_ref(cur);
        arr = lean_array_push(arr, h);
        cur = t;
        idx--;
    }
    if (lean_is_scalar(cur)) {
        lean_dec(arr);
        lean_inc((lean_object *)full);
        return (lean_object *)full;
    }
    lean_object * tail = lean_ctor_get(cur, 1);
    lean_inc(tail);
    lean_dec_ref(cur);
    lean_object * out = tail;
    size_t n = lean_array_size(arr);
    for (size_t i = n; i > 0u; i--) {
        lean_object * h = lean_array_uget_borrowed(arr, i - 1u);
        lean_inc(h);
        lean_object * node = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(node, 0, h);
        lean_ctor_set(node, 1, out);
        out = node;
    }
    lean_dec(arr);
    return out;
}

lean_object * l_List_modifyTR___redArg(lean_object * xs, lean_object * idx_obj, lean_object * f) {
    size_t idx = lean_is_scalar(idx_obj) ? lean_unbox(idx_obj) : (size_t)-1;
    lean_dec(idx_obj);
    lean_object * cur = xs;
    lean_object * rev = lean_box(0);
    size_t pos = 0u;
    int applied = 0;
    while (!lean_is_scalar(cur)) {
        lean_object * h = lean_ctor_get(cur, 0);
        lean_object * t = lean_ctor_get(cur, 1);
        lean_inc(h);
        lean_inc(t);
        lean_dec_ref(cur);
        if (pos == idx) {
            h = lean_apply_1(f, h);
            applied = 1;
        }
        lean_object * node = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(node, 0, h);
        lean_ctor_set(node, 1, rev);
        rev = node;
        cur = t;
        pos++;
        if (applied) break;
    }
    if (!applied) lean_dec(f);
    lean_object * out = cur;
    while (!lean_is_scalar(rev)) {
        lean_object * next = lean_ctor_get(rev, 1);
        lean_ctor_set(rev, 1, out);
        out = rev;
        rev = next;
    }
    return out;
}

lean_object * l_List_zipIdxTR___redArg(lean_object * xs, lean_object * start_obj) {
    size_t i = lean_unbox(start_obj);
    lean_dec(start_obj);
    lean_object * cur = xs;
    lean_object * rev = lean_box(0);
    while (!lean_is_scalar(cur)) {
        lean_object * h = lean_ctor_get(cur, 0);
        lean_object * t = lean_ctor_get(cur, 1);
        lean_inc(h);
        lean_inc(t);
        lean_dec_ref(cur);
        lean_object * pair = lean_alloc_ctor(0, 2, 0);
        lean_ctor_set(pair, 0, h);
        lean_ctor_set(pair, 1, lean_box(i++));
        lean_object * node = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(node, 0, pair);
        lean_ctor_set(node, 1, rev);
        rev = node;
        cur = t;
    }
    lean_object * out = lean_box(0);
    while (!lean_is_scalar(rev)) {
        lean_object * next = lean_ctor_get(rev, 1);
        lean_ctor_set(rev, 1, out);
        out = rev;
        rev = next;
    }
    return out;
}

lean_object * l_List_zipWith___at___00List_zip_spec__0___redArg(lean_object * xs, lean_object * ys) {
    lean_object * cx = xs;
    lean_object * cy = ys;
    lean_object * rev = lean_box(0);
    while (!lean_is_scalar(cx) && !lean_is_scalar(cy)) {
        lean_object * hx = lean_ctor_get(cx, 0);
        lean_object * tx = lean_ctor_get(cx, 1);
        lean_object * hy = lean_ctor_get(cy, 0);
        lean_object * ty = lean_ctor_get(cy, 1);
        lean_inc(hx); lean_inc(tx);
        lean_inc(hy); lean_inc(ty);
        lean_dec_ref(cx); lean_dec_ref(cy);
        lean_object * pair = lean_alloc_ctor(0, 2, 0);
        lean_ctor_set(pair, 0, hx);
        lean_ctor_set(pair, 1, hy);
        lean_object * node = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(node, 0, pair);
        lean_ctor_set(node, 1, rev);
        rev = node;
        cx = tx; cy = ty;
    }
    lean_dec(cx);
    lean_dec(cy);
    lean_object * out = lean_box(0);
    while (!lean_is_scalar(rev)) {
        lean_object * next = lean_ctor_get(rev, 1);
        lean_ctor_set(rev, 1, out);
        out = rev;
        rev = next;
    }
    return out;
}

lean_object * l_List_MergeSort_Internal_mergeSortTR_u2082___redArg(lean_object * xs, lean_object * le_fn) {
    lean_object * arr = lean_array_mk(xs);
    size_t n = lean_array_size(arr);
    lean_object ** d = lean_array_cptr(arr);
    /* Stable insertion sort using Lean's le_fn (UI/script lists are tiny) */
    for (size_t i = 1u; i < n; i++) {
        lean_object * key = d[i];
        size_t j = i;
        while (j > 0u) {
            lean_inc(le_fn);
            lean_inc(d[j - 1u]);
            lean_inc(key);
            lean_object * r = lean_apply_2(le_fn, d[j - 1u], key);
            uint8_t le_ok = lean_unbox(r) ? 1u : 0u;
            if (le_ok) break;
            d[j] = d[j - 1u];
            j--;
        }
        d[j] = key;
    }
    lean_dec(le_fn);
    return lean_array_to_list(arr);
}

lean_object * l_Nat_toDigits(lean_object * base_obj, lean_object * n_obj) {
    size_t base = lean_unbox(base_obj);
    size_t n = lean_unbox(n_obj);
    lean_dec(base_obj);
    lean_dec(n_obj);
    if (base < 2u || base > 36u) base = 10u;
    static const char digs[] = "0123456789abcdef";
    if (n == 0u) {
        lean_object * node = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(node, 0, lean_box_uint32('0'));
        lean_ctor_set(node, 1, lean_box(0));
        return node;
    }
    lean_object * out = lean_box(0);
    while (n > 0u) {
        size_t d = n % base;
        n /= base;
        uint32_t cp = (d < 16u) ? (uint32_t)digs[d] : (uint32_t)('a' + (d - 10u));
        lean_object * node = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(node, 0, lean_box_uint32(cp));
        lean_ctor_set(node, 1, out);
        out = node;
    }
    return out;
}

lean_object * l_String_splitOnAux(b_lean_obj_arg s, b_lean_obj_arg sep, lean_obj_arg b_obj,
                                    lean_obj_arg i_obj, lean_obj_arg j_obj, lean_obj_arg acc) {
    (void)i_obj; (void)j_obj;
    size_t sb = lean_string_byte_size(s);
    size_t pb = lean_string_byte_size(sep);
    const char * ss = lean_string_cstr(s);
    const char * sp = lean_string_cstr(sep);
    size_t start = lean_is_scalar(b_obj) ? lean_unbox(b_obj) : 0u;
    lean_dec(b_obj); lean_dec(i_obj); lean_dec(j_obj);
    if (pb == 0u) {
        lean_object * node = lean_alloc_ctor(1, 2, 0);
        lean_inc((lean_object *)s);
        lean_ctor_set(node, 0, (lean_object *)s);
        lean_ctor_set(node, 1, acc);
        return node;
    }
    lean_object * rev = acc;
    size_t pos = start;
    while (pos + pb <= sb) {
        int match = 1;
        for (size_t k = 0u; k < pb; k++) {
            if (ss[pos + k] != sp[k]) { match = 0; break; }
        }
        if (match) {
            lean_object * part = lean_mk_string_from_bytes(ss + start, pos - start);
            lean_object * node = lean_alloc_ctor(1, 2, 0);
            lean_ctor_set(node, 0, part);
            lean_ctor_set(node, 1, rev);
            rev = node;
            pos += pb;
            start = pos;
        } else {
            pos++;
        }
    }
    lean_object * tail = lean_mk_string_from_bytes(ss + start, sb - start);
    lean_object * last = lean_alloc_ctor(1, 2, 0);
    lean_ctor_set(last, 0, tail);
    lean_ctor_set(last, 1, rev);
    lean_object * out = lean_box(0);
    while (!lean_is_scalar(last)) {
        lean_object * next = lean_ctor_get(last, 1);
        lean_ctor_set(last, 1, out);
        out = last;
        last = next;
    }
    return out;
}

lean_object * l_String_Slice_Pos_skipWhile___at___00String_Slice_trimLeft_spec__0(b_lean_obj_arg slice, lean_object * pos_obj) {
    lean_object * str = lean_ctor_get((lean_object *)slice, 0);
    size_t start = lean_unbox(lean_ctor_get((lean_object *)slice, 1));
    size_t stop  = lean_unbox(lean_ctor_get((lean_object *)slice, 2));
    size_t rel   = lean_unbox(pos_obj);
    lean_dec(pos_obj);
    size_t max_b = lean_string_byte_size(str);
    if (stop > max_b) stop = max_b;
    size_t p = start + rel;
    const uint8_t * d = (const uint8_t *)lean_string_cstr(str);
    while (p < stop && (d[p] == 0x20u || d[p] == 0x09u || d[p] == 0x0Au || d[p] == 0x0Du)) p++;
    return lean_box(p - start);
}

lean_object * l_String_Slice_subslice_x21(b_lean_obj_arg slice, b_lean_obj_arg b_obj, b_lean_obj_arg e_obj) {
    lean_object * str = lean_ctor_get((lean_object *)slice, 0);
    size_t start = lean_unbox(lean_ctor_get((lean_object *)slice, 1));
    size_t stop  = lean_unbox(lean_ctor_get((lean_object *)slice, 2));
    size_t nb = start + lean_unbox(b_obj);
    size_t ne = start + lean_unbox(e_obj);
    if (nb > stop) nb = stop;
    if (ne > stop) ne = stop;
    if (ne < nb) ne = nb;
    lean_inc(str);
    lean_object * out = lean_alloc_ctor(0, 3, 0);
    lean_ctor_set(out, 0, str);
    lean_ctor_set(out, 1, lean_box(nb));
    lean_ctor_set(out, 2, lean_box(ne));
    return out;
}

lean_object * l_String_Slice_toNat_x3f(b_lean_obj_arg slice) {
    lean_object * str = lean_ctor_get((lean_object *)slice, 0);
    size_t start = lean_unbox(lean_ctor_get((lean_object *)slice, 1));
    size_t stop  = lean_unbox(lean_ctor_get((lean_object *)slice, 2));
    size_t max_b = lean_string_byte_size(str);
    if (stop > max_b) stop = max_b;
    if (start >= stop) return lean_box(0);
    const char * d = lean_string_cstr(str);
    size_t acc = 0u;
    for (size_t i = start; i < stop; i++) {
        uint8_t c = (uint8_t)d[i];
        if (c < '0' || c > '9') return lean_box(0);
        acc = acc * 10u + (size_t)(c - '0');
    }
    lean_object * some = lean_alloc_ctor(1, 1, 0);
    lean_ctor_set(some, 0, lean_box(acc & LEAN_MAX_SMALL_NAT));
    return some;
}

lean_object * l_String_Slice_toNat_x21(b_lean_obj_arg slice) {
    lean_object * opt = l_String_Slice_toNat_x3f(slice);
    if (!lean_is_scalar(opt) && lean_obj_tag(opt) == 1u) {
        lean_object * v = lean_ctor_get(opt, 0);
        lean_inc(v);
        lean_dec_ref(opt);
        return v;
    }
    lean_dec(opt);
    return lean_box(0);
}

uint8_t l_List_elem___at___00Lean_Meta_Occurrences_contains_spec__0(b_lean_obj_arg a, b_lean_obj_arg xs) {
    size_t av = lean_unbox(a);
    b_lean_obj_arg cur = xs;
    while (!lean_is_scalar(cur)) {
        if (lean_unbox(lean_ctor_get(cur, 0)) == av) return 1u;
        cur = lean_ctor_get(cur, 1);
    }
    return 0u;
}

uint8_t l_List_elem___at___00System_Uri_UriEscape_uriEscapeAsciiChar_spec__1(uint32_t c, b_lean_obj_arg xs) {
    b_lean_obj_arg cur = xs;
    while (!lean_is_scalar(cur)) {
        if (lean_unbox_uint32(lean_ctor_get(cur, 0)) == c) return 1u;
        cur = lean_ctor_get(cur, 1);
    }
    return 0u;
}

lean_object * l_String_mapAux___at___00__private_Init_System_Uri_0__System_Uri_UriEscape_uriEscapeAsciiChar_uInt8ToHex_spec__0(lean_object * i_obj, lean_object * s) {
    size_t pos = lean_is_scalar(i_obj) ? lean_unbox(i_obj) : 0u;
    lean_dec(i_obj);
    size_t sb = lean_string_byte_size(s);
    if (pos >= sb) return s;
    const char * src = lean_string_cstr(s);
    char buf[64];
    size_t cap = sb < 63u ? sb : 63u;
    for (size_t k = 0u; k < cap; k++) {
        char c = src[k];
        if (k >= pos && c >= 'a' && c <= 'z') c = (char)(c - 'a' + 'A');
        buf[k] = c;
    }
    lean_dec(s);
    return lean_mk_string_from_bytes(buf, cap);
}

uint8_t l_Option_instBEq_beq___at___00System_FilePath_isAbsolute_spec__1(b_lean_obj_arg a, b_lean_obj_arg b) {
    if (lean_is_scalar(a) && lean_is_scalar(b)) return 1u;
    if (lean_is_scalar(a) || lean_is_scalar(b)) return 0u;
    return lean_unbox_uint32(lean_ctor_get(a, 0)) == lean_unbox_uint32(lean_ctor_get(b, 0)) ? 1u : 0u;
}

lean_object * l_Std_Format_pretty(lean_object * fmt, lean_object * w, lean_object * idx, lean_object * col) {
    lean_dec(fmt); lean_dec(w); lean_dec(idx); lean_dec(col);
    return lean_mk_string("err");
}

lean_object * lean_array_propagate_mark(b_lean_obj_arg ref, lean_obj_arg a) {
    (void)ref;
    return a;
}

uint32_t lean_int32_of_nat(b_lean_obj_arg a) {
    return (uint32_t)lean_unbox(a);
}

uint32_t lean_int32_neg(uint32_t a) {
    return (uint32_t)(-(int32_t)a);
}

uint64_t lean_int64_of_nat(b_lean_obj_arg a) {
    return (uint64_t)lean_unbox(a);
}

lean_object * lean_int64_to_int_sint(uint64_t a) {
    return lean_int64_to_int((int64_t)a);
}

lean_object * initialize_Std_Async(uint8_t builtin) { (void)builtin; return lean_io_result_mk_ok(lean_box(0)); }
lean_object * initialize_Std_Time(uint8_t builtin) { (void)builtin; return lean_io_result_mk_ok(lean_box(0)); }
lean_object * initialize_Std_Data_HashMap(uint8_t builtin) { (void)builtin; return lean_io_result_mk_ok(lean_box(0)); }
lean_object * initialize_Std_Data_HashSet(uint8_t builtin) { (void)builtin; return lean_io_result_mk_ok(lean_box(0)); }
lean_object * initialize_Std_Sync_Mutex(uint8_t builtin) { (void)builtin; return lean_io_result_mk_ok(lean_box(0)); }
lean_object * initialize_Lean_Data_Json(uint8_t builtin) { (void)builtin; return lean_io_result_mk_ok(lean_box(0)); }
lean_object * initialize_Lean_Data_Json_Parser(uint8_t builtin) { (void)builtin; return lean_io_result_mk_ok(lean_box(0)); }
