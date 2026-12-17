/* Freestanding Lean 4.35.0 runtime extensions & Unified CapBroker (HVC 0x0200) bridges for MailVault v3 EL1 */
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include "lean/lean.h"
#include "ln_cap_abi.h"

#define MV_KV_MAX_KEY       64u
#define MV_KV_MAX_VAL       4096u
#define MV_NET_MAX_URL      768u
#define MV_NET_MAX_HDRS     2048u
#define MV_NET_MAX_BODY     6144u
#define MV_NET_MAX_RESP     7680u

#define HVC_NET_KICK        8ULL
#define HVC_TIME_MS         9ULL
#define HVC_LOG             10ULL

volatile uintptr_t g_mv_shared_base = 0u;
volatile uint8_t   g_mv_exit_requested = 0u;

static inline uint64_t mv_hvc(uint64_t op, uint64_t a0, uint64_t a1, uint64_t a2) {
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
 * Lazy Thunk support (uses normal 1-obj ctor tag 0=uneval, 1=eval)
 * ============================================================================ */

lean_obj_res lean_mk_thunk(lean_obj_arg c) {
    lean_object * t = lean_alloc_ctor(0u, 1u, 0u);
    lean_ctor_set(t, 0u, c);
    return t;
}

lean_obj_res lean_thunk_pure(lean_obj_arg v) {
    lean_object * t = lean_alloc_ctor(1u, 1u, 0u);
    lean_ctor_set(t, 0u, v);
    return t;
}

b_lean_obj_res lean_thunk_get(b_lean_obj_arg t) {
    if (lean_ptr_tag(t) == 0u) {
        lean_object * fn = lean_ctor_get((lean_object *)t, 0u);
        lean_object * val = lean_apply_1(fn, lean_box(0));
        if (lean_is_persistent(t)) lean_mark_persistent(val);
        lean_ctor_set((lean_object *)t, 0u, val);
        lean_ctor_set_tag((lean_object *)t, 1u);
    }
    return lean_ctor_get((lean_object *)t, 0u);
}

lean_obj_res lean_thunk_get_own(b_lean_obj_arg t) {
    lean_object * v = (lean_object *)lean_thunk_get(t);
    lean_inc(v);
    return v;
}

lean_object * lean_apply_7(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3, lean_object * a4, lean_object * a5, lean_object * a6, lean_object * a7) {
    lean_object * args[7] = { a1, a2, a3, a4, a5, a6, a7 };
    return lean_apply_n(f, 7u, args);
}
lean_object * lean_apply_8(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3, lean_object * a4, lean_object * a5, lean_object * a6, lean_object * a7, lean_object * a8) {
    lean_object * args[8] = { a1, a2, a3, a4, a5, a6, a7, a8 };
    return lean_apply_n(f, 8u, args);
}
lean_object * lean_apply_9(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3, lean_object * a4, lean_object * a5, lean_object * a6, lean_object * a7, lean_object * a8, lean_object * a9) {
    lean_object * args[9] = { a1, a2, a3, a4, a5, a6, a7, a8, a9 };
    return lean_apply_n(f, 9u, args);
}
lean_object * lean_apply_10(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3, lean_object * a4, lean_object * a5, lean_object * a6, lean_object * a7, lean_object * a8, lean_object * a9, lean_object * a10) {
    lean_object * args[10] = { a1, a2, a3, a4, a5, a6, a7, a8, a9, a10 };
    return lean_apply_n(f, 10u, args);
}
lean_object * lean_apply_11(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3, lean_object * a4, lean_object * a5, lean_object * a6, lean_object * a7, lean_object * a8, lean_object * a9, lean_object * a10, lean_object * a11) {
    lean_object * args[11] = { a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11 };
    return lean_apply_n(f, 11u, args);
}
lean_object * lean_apply_12(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3, lean_object * a4, lean_object * a5, lean_object * a6, lean_object * a7, lean_object * a8, lean_object * a9, lean_object * a10, lean_object * a11, lean_object * a12) {
    lean_object * args[12] = { a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12 };
    return lean_apply_n(f, 12u, args);
}

/* ============================================================================
 * Lean 4.35.0 Array / ByteArray / String / Float / Nat ABI symbols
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

lean_obj_res lean_array_get_panic(lean_obj_arg def_val) { return def_val; }
lean_obj_res lean_array_set_panic(lean_obj_arg a, lean_obj_arg v) { lean_dec(v); return a; }

size_t lean_usize_once_cold(size_t * loc, lean_once_cell_t * tok, size_t (*init)(void)) {
    if (tok->state == 0) { *loc = init(); tok->state = 1; }
    return *loc;
}

double lean_float_once_cold(double * loc, lean_once_cell_t * tok, double (*init)(void)) {
    if (tok->state == 0) { *loc = init(); tok->state = 1; }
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

    size_t d_sz   = lean_sarray_size(dst);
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
    for (size_t i = 0u; i < sz; i++) { h ^= (uint64_t)p[i]; h *= 1099511628211ULL; }
    return h;
}

uint64_t lean_string_hash(b_lean_obj_arg s) {
    size_t sz = lean_string_byte_size(s);
    const uint8_t * p = (const uint8_t *)lean_string_cstr(s);
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0u; i < sz; i++) { h ^= (uint64_t)p[i]; h *= 1099511628211ULL; }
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
    if (pos >= max_b) { if (out_adv) *out_adv = 0u; return 0u; }
    uint8_t b0 = p[pos];
    if (b0 < 0x80u) { if (out_adv) *out_adv = 1u; return (uint32_t)b0; }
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
    if (cp <= 0x7Fu) { out[0] = (uint8_t)cp; return 1u; }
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
    return utf8_decode_bytes((const uint8_t *)lean_string_cstr(s), lean_string_byte_size(s), pos, NULL);
}

uint32_t lean_string_utf8_get(b_lean_obj_arg s, b_lean_obj_arg i) {
    if (!lean_is_scalar(i)) return 0u;
    return lean_string_utf8_get_fast(s, i);
}

lean_obj_res lean_string_utf8_next_fast(b_lean_obj_arg s, b_lean_obj_arg i) {
    size_t pos = lean_unbox(i);
    size_t adv = utf8_char_len_at((const uint8_t *)lean_string_cstr(s), lean_string_byte_size(s), pos);
    return lean_box(pos + (adv > 0u ? adv : 1u));
}

lean_obj_res lean_string_utf8_next(b_lean_obj_arg s, b_lean_obj_arg i) {
    if (!lean_is_scalar(i)) return lean_box(0u);
    size_t pos = lean_unbox(i);
    if (pos >= lean_string_byte_size(s)) return lean_box(pos + 1u);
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
    while (*n >= '0' && *n <= '9') { acc = acc * 10u + (size_t)(*n - '0'); n++; }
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
    else while (ipart > 0ULL && tn < 24) { tmp[tn++] = (char)('0' + (ipart % 10ULL)); ipart /= 10ULL; }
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
    if (e > 0) { for (int64_t i = 0; i < e && i < 1024; i++) a *= 2.0; }
    else if (e < 0) { for (int64_t i = 0; i < -e && i < 1024; i++) a *= 0.5; }
    return a;
}

/* ============================================================================
 * Unified Stage-2 CapBroker (`HVC_CAP_CALL = 0x0200` + `ln_cap_abi.h`) Bridges
 * Zero bespoke HVC 14..17! Strictly namespaced under `appId = "nu.wuli.mailvault"`.
 * ============================================================================ */

LEAN_EXPORT uint64_t mv_hvc_time_ms(void) {
    return mv_hvc(HVC_TIME_MS, 0ULL, 0ULL, 0ULL);
}

static char     g_mv_cap_req_json[LN_CAP_JSON_SLOT_MAX + 1u];
static char     g_mv_cap_resp_json[LN_CAP_JSON_SLOT_MAX + 1u];
static char     g_mv_cap_field_buf[LN_CAP_JSON_SLOT_MAX + 1u];
static uint8_t  g_mv_cap_body_buf[MV_NET_MAX_RESP + 32u];
static uint64_t g_mv_cap_next_id = 1ULL;

static inline int mv_hex_nibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return 10 + (c - 'a');
    if (c >= 'A' && c <= 'F') return 10 + (c - 'A');
    return -1;
}

static size_t mv_hex_decode(const char * hex, size_t hex_len, uint8_t * out, size_t out_cap) {
    size_t n = 0u;
    for (size_t i = 0u; i + 1u < hex_len && n < out_cap; i += 2u) {
        int hi = mv_hex_nibble(hex[i]);
        int lo = mv_hex_nibble(hex[i + 1u]);
        if (hi < 0 || lo < 0) break;
        out[n++] = (uint8_t)((hi << 4) | lo);
    }
    return n;
}

static bool mv_buf_append_str(char * buf, size_t cap, size_t * pos, const char * s) {
    while (*s) {
        if (*pos + 1u >= cap) return false;
        buf[(*pos)++] = *s++;
    }
    buf[*pos] = '\0';
    return true;
}

static bool mv_buf_append_u64(char * buf, size_t cap, size_t * pos, uint64_t v) {
    char tmp[24];
    int n = 0;
    if (v == 0ULL) tmp[n++] = '0';
    else { while (v > 0ULL && n < 24) { tmp[n++] = (char)('0' + (v % 10ULL)); v /= 10ULL; } }
    if (*pos + (size_t)n >= cap) return false;
    while (n > 0) buf[(*pos)++] = tmp[--n];
    buf[*pos] = '\0';
    return true;
}

static bool mv_buf_append_json_esc(char * buf, size_t cap, size_t * pos, const uint8_t * s, size_t len) {
    static const char hx[] = "0123456789abcdef";
    for (size_t i = 0u; i < len; i++) {
        uint8_t c = s[i];
        if (c == '"' || c == '\\') {
            if (*pos + 2u >= cap) return false;
            buf[(*pos)++] = '\\'; buf[(*pos)++] = (char)c;
        } else if (c == '\n') {
            if (*pos + 2u >= cap) return false;
            buf[(*pos)++] = '\\'; buf[(*pos)++] = 'n';
        } else if (c == '\r') {
            if (*pos + 2u >= cap) return false;
            buf[(*pos)++] = '\\'; buf[(*pos)++] = 'r';
        } else if (c == '\t') {
            if (*pos + 2u >= cap) return false;
            buf[(*pos)++] = '\\'; buf[(*pos)++] = 't';
        } else if (c < 0x20u) {
            if (*pos + 6u >= cap) return false;
            buf[(*pos)++] = '\\'; buf[(*pos)++] = 'u';
            buf[(*pos)++] = '0'; buf[(*pos)++] = '0';
            buf[(*pos)++] = hx[(c >> 4) & 0xFu]; buf[(*pos)++] = hx[c & 0xFu];
        } else {
            if (*pos + 1u >= cap) return false;
            buf[(*pos)++] = (char)c;
        }
    }
    buf[*pos] = '\0';
    return true;
}

static bool mv_buf_append_hex(char * buf, size_t cap, size_t * pos, const uint8_t * data, size_t len) {
    static const char hx[] = "0123456789abcdef";
    if (*pos + len * 2u >= cap) return false;
    for (size_t i = 0u; i < len; i++) {
        buf[(*pos)++] = hx[(data[i] >> 4) & 0xFu];
        buf[(*pos)++] = hx[data[i] & 0xFu];
    }
    buf[*pos] = '\0';
    return true;
}

static inline size_t mv_cstrlen(const char * s) {
    size_t n = 0u;
    while (s[n] != '\0') n++;
    return n;
}

static inline int mv_memeq(const void * a, const void * b, size_t n) {
    const uint8_t * pa = (const uint8_t *)a;
    const uint8_t * pb = (const uint8_t *)b;
    for (size_t i = 0u; i < n; i++) {
        if (pa[i] != pb[i]) return 0;
    }
    return 1;
}

static bool mv_cap_call_json(const char * cap_name, const char * args_json) {
    if (g_mv_shared_base == 0u) return false;
    struct ln_cap_json_ring * req = ln_cap_get_req_ring(g_mv_shared_base);
    struct ln_cap_json_ring * resp = ln_cap_get_resp_ring(g_mv_shared_base);

    dcache_civac_range((uintptr_t)req, 192u);
    dcache_civac_range((uintptr_t)resp, 192u);
    if (req->magic != LN_CAP_JSON_RING_MAGIC || resp->magic != LN_CAP_JSON_RING_MAGIC) {
        return false;
    }

    uint64_t id = g_mv_cap_next_id++;
    size_t pos = 0u;
    if (!mv_buf_append_str(g_mv_cap_req_json, sizeof(g_mv_cap_req_json), &pos, "{\"id\":") ||
        !mv_buf_append_u64(g_mv_cap_req_json, sizeof(g_mv_cap_req_json), &pos, id) ||
        !mv_buf_append_str(g_mv_cap_req_json, sizeof(g_mv_cap_req_json), &pos, ",\"name\":\"") ||
        !mv_buf_append_json_esc(g_mv_cap_req_json, sizeof(g_mv_cap_req_json), &pos,
                                (const uint8_t *)cap_name, mv_cstrlen(cap_name)) ||
        !mv_buf_append_str(g_mv_cap_req_json, sizeof(g_mv_cap_req_json), &pos, "\",\"args\":") ||
        !mv_buf_append_str(g_mv_cap_req_json, sizeof(g_mv_cap_req_json), &pos, args_json) ||
        !mv_buf_append_str(g_mv_cap_req_json, sizeof(g_mv_cap_req_json), &pos, "}")) {
        return false;
    }
    if (pos > LN_CAP_JSON_SLOT_MAX) return false;

    uint32_t slot_idx = req->head % LN_CAP_JSON_RING_SLOTS;
    if (ln_cap_json_push(req, id, (const uint8_t *)g_mv_cap_req_json, (uint32_t)pos, 0u) != 0) {
        return false;
    }
    dcache_civac_range((uintptr_t)&req->slots[slot_idx], 64u + pos);
    dcache_civac_range((uintptr_t)req, 192u);

    uint64_t proc = ln_cap_hvc_call(0ULL, 0ULL);
    if (proc == 0ULL) return false;

    dcache_civac_range((uintptr_t)resp, 192u);
    while (resp->tail != resp->head) {
        uint32_t ridx = resp->tail % LN_CAP_JSON_RING_SLOTS;
        dcache_civac_range((uintptr_t)&resp->slots[ridx], sizeof(struct ln_cap_json_slot));
        uint64_t out_id = 0ULL;
        uint32_t out_len = 0u;
        uint32_t out_flags = 0u;
        if (ln_cap_json_pop(resp, &out_id, (uint8_t *)g_mv_cap_resp_json, LN_CAP_JSON_SLOT_MAX,
                            &out_len, &out_flags) == 1) {
            dcache_civac_range((uintptr_t)resp, 192u);
            if (out_id == id && out_len <= LN_CAP_JSON_SLOT_MAX) {
                g_mv_cap_resp_json[out_len] = '\0';
                return true;
            }
        } else {
            break;
        }
    }
    return false;
}

static const char * mv_skip_ws(const char * p) {
    while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
    return p;
}

static const char * mv_skip_json_val(const char * p) {
    p = mv_skip_ws(p);
    if (*p == '"') {
        p++;
        while (*p && *p != '"') {
            if (*p == '\\' && p[1]) p += 2;
            else p++;
        }
        if (*p == '"') p++;
        return p;
    }
    if (*p == '{' || *p == '[') {
        int depth = 1;
        p++;
        while (*p && depth > 0) {
            if (*p == '"') {
                p++;
                while (*p && *p != '"') {
                    if (*p == '\\' && p[1]) p += 2;
                    else p++;
                }
                if (*p == '"') p++;
            } else if (*p == '{' || *p == '[') {
                depth++; p++;
            } else if (*p == '}' || *p == ']') {
                depth--; p++;
            } else {
                p++;
            }
        }
        return p;
    }
    while (*p && *p != ',' && *p != '}' && *p != ']' && *p != ' ' && *p != '\t' && *p != '\r' && *p != '\n') {
        p++;
    }
    return p;
}

static const char * mv_find_obj_field(const char * obj, const char * key) {
    const char * p = mv_skip_ws(obj);
    if (*p != '{') return NULL;
    p++;
    size_t klen = mv_cstrlen(key);
    while (*p) {
        p = mv_skip_ws(p);
        if (*p == '}') return NULL;
        if (*p == ',') { p++; continue; }
        if (*p != '"') return NULL;
        p++;
        const char * kstart = p;
        while (*p && *p != '"') {
            if (*p == '\\' && p[1]) p += 2;
            else p++;
        }
        size_t cur_klen = (size_t)(p - kstart);
        if (*p == '"') p++;
        p = mv_skip_ws(p);
        if (*p != ':') return NULL;
        p = mv_skip_ws(p + 1);
        if (cur_klen == klen && mv_memeq(kstart, key, klen)) {
            return p;
        }
        p = mv_skip_json_val(p);
    }
    return NULL;
}

static int mv_parse_json_str(const char * val_ptr, char * out, size_t out_cap) {
    if (!val_ptr) return -1;
    const char * p = mv_skip_ws(val_ptr);
    if (*p != '"') return -1;
    p++;
    size_t n = 0u;
    while (*p && *p != '"') {
        uint8_t ch;
        if (*p == '\\' && p[1]) {
            p++;
            if (*p == 'n') ch = '\n';
            else if (*p == 'r') ch = '\r';
            else if (*p == 't') ch = '\t';
            else if (*p == 'u' && p[1] && p[2] && p[3] && p[4]) {
                int a = mv_hex_nibble(p[1]), b = mv_hex_nibble(p[2]);
                int c = mv_hex_nibble(p[3]), d = mv_hex_nibble(p[4]);
                uint32_t cp = (a >= 0 && b >= 0 && c >= 0 && d >= 0)
                    ? (uint32_t)((a << 12) | (b << 8) | (c << 4) | d) : '?';
                p += 4;
                if (cp <= 0x7Fu) {
                    if (n + 1u < out_cap) out[n++] = (char)cp;
                } else if (cp <= 0x7FFu) {
                    if (n + 2u < out_cap) {
                        out[n++] = (char)(0xC0u | (cp >> 6));
                        out[n++] = (char)(0x80u | (cp & 0x3Fu));
                    }
                } else {
                    if (n + 3u < out_cap) {
                        out[n++] = (char)(0xE0u | (cp >> 12));
                        out[n++] = (char)(0x80u | ((cp >> 6) & 0x3Fu));
                        out[n++] = (char)(0x80u | (cp & 0x3Fu));
                    }
                }
                p++;
                continue;
            } else {
                ch = (uint8_t)*p;
            }
            p++;
        } else {
            ch = (uint8_t)*p++;
        }
        if (n + 1u < out_cap) out[n++] = (char)ch;
    }
    out[n] = '\0';
    return (int)n;
}

static bool mv_result_bool(const char * key, bool def_val) {
    const char * res = mv_find_obj_field(g_mv_cap_resp_json, "result");
    if (!res) return def_val;
    const char * val = mv_find_obj_field(res, key);
    if (!val) return def_val;
    val = mv_skip_ws(val);
    if (mv_memeq(val, "true", 4)) return true;
    if (mv_memeq(val, "false", 5)) return false;
    return def_val;
}

static bool mv_result_u64(const char * key, uint64_t * out) {
    const char * res = mv_find_obj_field(g_mv_cap_resp_json, "result");
    if (!res) return false;
    const char * val = mv_find_obj_field(res, key);
    if (!val) return false;
    val = mv_skip_ws(val);
    if (*val < '0' || *val > '9') return false;
    uint64_t v = 0ULL;
    while (*val >= '0' && *val <= '9') {
        v = v * 10ULL + (uint64_t)(*val - '0');
        val++;
    }
    *out = v;
    return true;
}

static bool mv_result_i64(const char * key, int64_t * out) {
    const char * res = mv_find_obj_field(g_mv_cap_resp_json, "result");
    if (!res) return false;
    const char * val = mv_find_obj_field(res, key);
    if (!val) return false;
    val = mv_skip_ws(val);
    bool neg = false;
    if (*val == '-') { neg = true; val++; }
    if (*val < '0' || *val > '9') return false;
    uint64_t v = 0ULL;
    while (*val >= '0' && *val <= '9') {
        v = v * 10ULL + (uint64_t)(*val - '0');
        val++;
    }
    *out = neg ? -(int64_t)v : (int64_t)v;
    return true;
}

static int mv_result_str(const char * key, char * out, size_t out_cap) {
    const char * res = mv_find_obj_field(g_mv_cap_resp_json, "result");
    if (!res) return -1;
    const char * val = mv_find_obj_field(res, key);
    return mv_parse_json_str(val, out, out_cap);
}

/* `clock.now` via CapBroker (replaces bespoke HVC 17) */
LEAN_EXPORT uint64_t mv_hvc_wall_ms(void) {
    if (!mv_cap_call_json("clock.now", "{}")) return 0ULL;
    uint64_t wall_ms = 0ULL;
    if (mv_result_u64("wallMs", &wall_ms)) return wall_ms;
    return 0ULL;
}

/* `clock.timezone` via CapBroker -> two's-complement signed UTC offset seconds */
LEAN_EXPORT uint64_t mv_cap_timezone_offset_sec(void) {
    if (!mv_cap_call_json("clock.timezone", "{}")) return 0ULL;
    int64_t off_sec = 0;
    if (mv_result_i64("offset", &off_sec)) return (uint64_t)off_sec;
    return 0ULL;
}

/* `random.bytes` via CapBroker (replaces bespoke HVC 14) */
LEAN_EXPORT lean_obj_res mv_hvc_rng_bytes(uint32_t n) {
    if (n > 4096u) n = 4096u;
    if (n == 0u || g_mv_shared_base == 0u) return lean_alloc_sarray(1u, 0u, 0u);
    char args[64];
    size_t pos = 0u;
    mv_buf_append_str(args, sizeof(args), &pos, "{\"count\":");
    mv_buf_append_u64(args, sizeof(args), &pos, (uint64_t)n);
    mv_buf_append_str(args, sizeof(args), &pos, "}");
    if (!mv_cap_call_json("random.bytes", args)) return lean_alloc_sarray(1u, 0u, 0u);
    int slen = mv_result_str("hex", g_mv_cap_field_buf, sizeof(g_mv_cap_field_buf));
    if (slen < (int)(n * 2u)) return lean_alloc_sarray(1u, 0u, 0u);
    lean_obj_res arr = lean_alloc_sarray(1u, (size_t)n, (size_t)n);
    uint8_t * dst = lean_sarray_cptr(arr);
    if (mv_hex_decode(g_mv_cap_field_buf, (size_t)slen, dst, (size_t)n) != (size_t)n) {
        lean_dec(arr);
        return lean_alloc_sarray(1u, 0u, 0u);
    }
    return arr;
}

/* `keychain.get` via CapBroker namespaced to `nu.wuli.mailvault` (replaces HVC 15 subOp 0) */
LEAN_EXPORT lean_obj_res mv_hvc_kv_get(b_lean_obj_arg key) {
    if (g_mv_shared_base == 0u) return lean_alloc_sarray(1u, 0u, 0u);
    size_t klen = lean_string_byte_size(key);
    if (klen == 0u || klen > MV_KV_MAX_KEY) return lean_alloc_sarray(1u, 0u, 0u);
    char args[512];
    size_t pos = 0u;
    const uint8_t * ks = (const uint8_t *)lean_string_cstr(key);
    if (!mv_buf_append_str(args, sizeof(args), &pos, "{\"service\":\"nu.wuli.mailvault\",\"key\":\"") ||
        !mv_buf_append_json_esc(args, sizeof(args), &pos, ks, klen) ||
        !mv_buf_append_str(args, sizeof(args), &pos, "\",\"hex\":true}")) {
        return lean_alloc_sarray(1u, 0u, 0u);
    }
    if (!mv_cap_call_json("keychain.get", args)) return lean_alloc_sarray(1u, 0u, 0u);
    int slen = mv_result_str("hex", g_mv_cap_field_buf, sizeof(g_mv_cap_field_buf));
    if (slen <= 0) return lean_alloc_sarray(1u, 0u, 0u);
    size_t vlen = mv_hex_decode(g_mv_cap_field_buf, (size_t)slen, g_mv_cap_body_buf, MV_KV_MAX_VAL);
    lean_obj_res out = lean_alloc_sarray(1u, vlen, vlen);
    uint8_t * dst = lean_sarray_cptr(out);
    for (size_t i = 0u; i < vlen; i++) dst[i] = g_mv_cap_body_buf[i];
    return out;
}

/* `keychain.set` via CapBroker namespaced to `nu.wuli.mailvault` (replaces HVC 15 subOp 1) */
LEAN_EXPORT uint8_t mv_hvc_kv_put(b_lean_obj_arg key, b_lean_obj_arg val) {
    if (g_mv_shared_base == 0u) return 0u;
    size_t klen = lean_string_byte_size(key);
    size_t vlen = lean_sarray_size(val);
    if (klen == 0u || klen > MV_KV_MAX_KEY || vlen > MV_KV_MAX_VAL) return 0u;
    static char kv_args[9216];
    size_t pos = 0u;
    const uint8_t * ks = (const uint8_t *)lean_string_cstr(key);
    const uint8_t * vs = ((const lean_sarray_object *)val)->m_data;
    if (!mv_buf_append_str(kv_args, sizeof(kv_args), &pos, "{\"service\":\"nu.wuli.mailvault\",\"key\":\"") ||
        !mv_buf_append_json_esc(kv_args, sizeof(kv_args), &pos, ks, klen) ||
        !mv_buf_append_str(kv_args, sizeof(kv_args), &pos, "\",\"hex\":\"") ||
        !mv_buf_append_hex(kv_args, sizeof(kv_args), &pos, vs, vlen) ||
        !mv_buf_append_str(kv_args, sizeof(kv_args), &pos, "\"}")) {
        return 0u;
    }
    if (!mv_cap_call_json("keychain.set", kv_args)) return 0u;
    return mv_result_bool("ok", false) ? 1u : 0u;
}

/* `keychain.delete` via CapBroker namespaced to `nu.wuli.mailvault` (replaces HVC 15 subOp 2) */
LEAN_EXPORT uint8_t mv_hvc_kv_del(b_lean_obj_arg key) {
    if (g_mv_shared_base == 0u) return 0u;
    size_t klen = lean_string_byte_size(key);
    if (klen == 0u || klen > MV_KV_MAX_KEY) return 0u;
    char args[512];
    size_t pos = 0u;
    const uint8_t * ks = (const uint8_t *)lean_string_cstr(key);
    if (!mv_buf_append_str(args, sizeof(args), &pos, "{\"service\":\"nu.wuli.mailvault\",\"key\":\"") ||
        !mv_buf_append_json_esc(args, sizeof(args), &pos, ks, klen) ||
        !mv_buf_append_str(args, sizeof(args), &pos, "\"}")) {
        return 0u;
    }
    if (!mv_cap_call_json("keychain.delete", args)) return 0u;
    return mv_result_bool("ok", false) ? 1u : 0u;
}

/* Wi-Fi link/DHCP status via standard HVC_NET_KICK (8) + shared Wi-Fi status block (zero HVC 16) */
LEAN_EXPORT uint32_t mv_hvc_net_status(void) {
    if (g_mv_shared_base == 0u) return 0u;
    (void)mv_hvc(HVC_NET_KICK, 0ULL, 0ULL, 0ULL);
    dcache_civac_range(g_mv_shared_base + 1024u, 64u);
    const volatile uint32_t * wshm = (const volatile uint32_t *)(g_mv_shared_base + 1024u);
    if (wshm[0] == 0x57494649u) {
        uint32_t dhcp_ip = wshm[1];
        uint8_t booted = *((const volatile uint8_t *)(g_mv_shared_base + 1024u + 12u));
        uint32_t st = (booted ? 1u : 0u) | (dhcp_ip != 0u ? 2u : 0u);
        if (st != 0u) return st;
    }
    dcache_civac_range(g_mv_shared_base + 0x0800u, 64u);
    const volatile uint64_t * ctrl64 = (const volatile uint64_t *)(g_mv_shared_base + 0x0800u);
    if (*ctrl64 == 0x4C4E554B30303031ULL) {
        uint8_t link_up = *((const volatile uint8_t *)(g_mv_shared_base + 0x0800u + 34u));
        uint32_t ip = *((const volatile uint32_t *)(g_mv_shared_base + 0x0800u + 36u));
        if (link_up && ip != 0u) return 3u;
    }
    return 0u;
}

static lean_obj_res mk_u32_ba_pair(uint32_t st, lean_obj_arg ba) {
    lean_object * p = lean_alloc_ctor(0u, 2u, 0u);
    lean_ctor_set(p, 0u, lean_box_uint32(st));
    lean_ctor_set(p, 1u, ba);
    return p;
}

/* `http.request` via CapBroker (EL2 origin/SPKI pin + CF-Access injection; replaces bespoke HVC 16) */
LEAN_EXPORT lean_obj_res mv_cap_http_request(b_lean_obj_arg method, b_lean_obj_arg url,
                                             b_lean_obj_arg extra_hdrs, b_lean_obj_arg body) {
    if (g_mv_shared_base == 0u) {
        return mk_u32_ba_pair(0u, lean_alloc_sarray(1u, 0u, 0u));
    }
    size_t mlen = lean_string_byte_size(method);
    size_t ulen = lean_string_byte_size(url);
    size_t hlen = lean_string_byte_size(extra_hdrs);
    size_t blen = lean_sarray_size(body);
    if (mlen == 0u || mlen > 16u || ulen == 0u || ulen > MV_NET_MAX_URL ||
        hlen > MV_NET_MAX_HDRS || blen > MV_NET_MAX_BODY) {
        return mk_u32_ba_pair(0u, lean_alloc_sarray(1u, 0u, 0u));
    }
    static char http_args[LN_CAP_JSON_SLOT_MAX];
    size_t pos = 0u;
    const uint8_t * ms = (const uint8_t *)lean_string_cstr(method);
    const uint8_t * us = (const uint8_t *)lean_string_cstr(url);
    const uint8_t * hs = (const uint8_t *)lean_string_cstr(extra_hdrs);
    const uint8_t * bs = ((const lean_sarray_object *)body)->m_data;

    if (!mv_buf_append_str(http_args, sizeof(http_args), &pos, "{\"url\":\"") ||
        !mv_buf_append_json_esc(http_args, sizeof(http_args), &pos, us, ulen) ||
        !mv_buf_append_str(http_args, sizeof(http_args), &pos, "\",\"method\":\"") ||
        !mv_buf_append_json_esc(http_args, sizeof(http_args), &pos, ms, mlen) ||
        !mv_buf_append_str(http_args, sizeof(http_args), &pos, "\",\"maxBytes\":") ||
        !mv_buf_append_u64(http_args, sizeof(http_args), &pos, (uint64_t)MV_NET_MAX_RESP) ||
        !mv_buf_append_str(http_args, sizeof(http_args), &pos, ",\"headers\":{")) {
        return mk_u32_ba_pair(0u, lean_alloc_sarray(1u, 0u, 0u));
    }

    /* Convert "Key: Value\r\n" lines into a JSON headers object */
    bool first_hdr = true;
    size_t i = 0u;
    while (i < hlen) {
        size_t line_start = i;
        while (i < hlen && hs[i] != '\n') i++;
        size_t line_end = i;
        if (i < hlen && hs[i] == '\n') i++;
        if (line_end > line_start && hs[line_end - 1u] == '\r') line_end--;
        if (line_end <= line_start) continue;
        size_t col = line_start;
        while (col < line_end && hs[col] != ':') col++;
        if (col >= line_end) continue;
        size_t k_s = line_start, k_e = col;
        while (k_s < k_e && (hs[k_s] == ' ' || hs[k_s] == '\t')) k_s++;
        while (k_e > k_s && (hs[k_e - 1u] == ' ' || hs[k_e - 1u] == '\t')) k_e--;
        size_t v_s = col + 1u, v_e = line_end;
        while (v_s < v_e && (hs[v_s] == ' ' || hs[v_s] == '\t')) v_s++;
        while (v_e > v_s && (hs[v_e - 1u] == ' ' || hs[v_e - 1u] == '\t')) v_e--;
        if (k_e <= k_s) continue;
        if (!first_hdr && !mv_buf_append_str(http_args, sizeof(http_args), &pos, ",")) {
            return mk_u32_ba_pair(0u, lean_alloc_sarray(1u, 0u, 0u));
        }
        first_hdr = false;
        if (!mv_buf_append_str(http_args, sizeof(http_args), &pos, "\"") ||
            !mv_buf_append_json_esc(http_args, sizeof(http_args), &pos, hs + k_s, k_e - k_s) ||
            !mv_buf_append_str(http_args, sizeof(http_args), &pos, "\":\"") ||
            !mv_buf_append_json_esc(http_args, sizeof(http_args), &pos, hs + v_s, v_e - v_s) ||
            !mv_buf_append_str(http_args, sizeof(http_args), &pos, "\"")) {
            return mk_u32_ba_pair(0u, lean_alloc_sarray(1u, 0u, 0u));
        }
    }
    if (!mv_buf_append_str(http_args, sizeof(http_args), &pos, "}")) {
        return mk_u32_ba_pair(0u, lean_alloc_sarray(1u, 0u, 0u));
    }
    if (blen > 0u) {
        if (!mv_buf_append_str(http_args, sizeof(http_args), &pos, ",\"body\":\"") ||
            !mv_buf_append_hex(http_args, sizeof(http_args), &pos, bs, blen) ||
            !mv_buf_append_str(http_args, sizeof(http_args), &pos, "\"")) {
            return mk_u32_ba_pair(0u, lean_alloc_sarray(1u, 0u, 0u));
        }
    }
    if (!mv_buf_append_str(http_args, sizeof(http_args), &pos, "}")) {
        return mk_u32_ba_pair(0u, lean_alloc_sarray(1u, 0u, 0u));
    }

    if (!mv_cap_call_json("http.request", http_args)) {
        return mk_u32_ba_pair(0u, lean_alloc_sarray(1u, 0u, 0u));
    }
    uint64_t http_st = 0ULL;
    if (!mv_result_u64("status", &http_st) || http_st == 0ULL) {
        return mk_u32_ba_pair(0u, lean_alloc_sarray(1u, 0u, 0u));
    }
    int hex_len = mv_result_str("body", g_mv_cap_field_buf, sizeof(g_mv_cap_field_buf));
    size_t rlen = 0u;
    if (hex_len > 0) {
        rlen = mv_hex_decode(g_mv_cap_field_buf, (size_t)hex_len, g_mv_cap_body_buf, MV_NET_MAX_RESP);
    }
    lean_obj_res out = lean_alloc_sarray(1u, rlen, rlen);
    uint8_t * dst = lean_sarray_cptr(out);
    for (size_t j = 0u; j < rlen; j++) dst[j] = g_mv_cap_body_buf[j];
    return mk_u32_ba_pair((uint32_t)http_st, out);
}

/* Hardware P-256 `Device.key` via CapBroker `key.{create,public,agree,delete}` */
LEAN_EXPORT lean_obj_res mv_cap_key_create(b_lean_obj_arg key_id) {
    if (g_mv_shared_base == 0u) return lean_alloc_sarray(1u, 0u, 0u);
    size_t klen = lean_string_byte_size(key_id);
    if (klen == 0u || klen > MV_KV_MAX_KEY) return lean_alloc_sarray(1u, 0u, 0u);
    char args[256];
    size_t pos = 0u;
    const uint8_t * ks = (const uint8_t *)lean_string_cstr(key_id);
    if (!mv_buf_append_str(args, sizeof(args), &pos, "{\"key\":\"") ||
        !mv_buf_append_json_esc(args, sizeof(args), &pos, ks, klen) ||
        !mv_buf_append_str(args, sizeof(args), &pos, "\",\"curve\":\"p256\",\"access\":\"unlocked\",\"hardware\":\"required\"}")) {
        return lean_alloc_sarray(1u, 0u, 0u);
    }
    if (!mv_cap_call_json("key.create", args) || !mv_result_bool("ok", false)) {
        return lean_alloc_sarray(1u, 0u, 0u);
    }
    int slen = mv_result_str("publicKey", g_mv_cap_field_buf, sizeof(g_mv_cap_field_buf));
    if (slen != 130) return lean_alloc_sarray(1u, 0u, 0u);
    lean_obj_res out = lean_alloc_sarray(1u, 65u, 65u);
    uint8_t * dst = lean_sarray_cptr(out);
    if (mv_hex_decode(g_mv_cap_field_buf, 130u, dst, 65u) != 65u) {
        lean_dec(out);
        return lean_alloc_sarray(1u, 0u, 0u);
    }
    return out;
}

LEAN_EXPORT lean_obj_res mv_cap_key_public(b_lean_obj_arg key_id) {
    if (g_mv_shared_base == 0u) return lean_alloc_sarray(1u, 0u, 0u);
    size_t klen = lean_string_byte_size(key_id);
    if (klen == 0u || klen > MV_KV_MAX_KEY) return lean_alloc_sarray(1u, 0u, 0u);
    char args[256];
    size_t pos = 0u;
    const uint8_t * ks = (const uint8_t *)lean_string_cstr(key_id);
    if (!mv_buf_append_str(args, sizeof(args), &pos, "{\"key\":\"") ||
        !mv_buf_append_json_esc(args, sizeof(args), &pos, ks, klen) ||
        !mv_buf_append_str(args, sizeof(args), &pos, "\"}")) {
        return lean_alloc_sarray(1u, 0u, 0u);
    }
    if (!mv_cap_call_json("key.public", args) || !mv_result_bool("ok", false)) {
        return lean_alloc_sarray(1u, 0u, 0u);
    }
    int slen = mv_result_str("publicKey", g_mv_cap_field_buf, sizeof(g_mv_cap_field_buf));
    if (slen != 130) return lean_alloc_sarray(1u, 0u, 0u);
    lean_obj_res out = lean_alloc_sarray(1u, 65u, 65u);
    uint8_t * dst = lean_sarray_cptr(out);
    if (mv_hex_decode(g_mv_cap_field_buf, 130u, dst, 65u) != 65u) {
        lean_dec(out);
        return lean_alloc_sarray(1u, 0u, 0u);
    }
    return out;
}

LEAN_EXPORT lean_obj_res mv_cap_key_agree(b_lean_obj_arg key_id, b_lean_obj_arg peer_pub65) {
    if (g_mv_shared_base == 0u) return lean_alloc_sarray(1u, 0u, 0u);
    size_t klen = lean_string_byte_size(key_id);
    size_t plen = lean_sarray_size(peer_pub65);
    if (klen == 0u || klen > MV_KV_MAX_KEY || plen != 65u) return lean_alloc_sarray(1u, 0u, 0u);
    char args[384];
    size_t pos = 0u;
    const uint8_t * ks = (const uint8_t *)lean_string_cstr(key_id);
    const uint8_t * ps = ((const lean_sarray_object *)peer_pub65)->m_data;
    if (!mv_buf_append_str(args, sizeof(args), &pos, "{\"key\":\"") ||
        !mv_buf_append_json_esc(args, sizeof(args), &pos, ks, klen) ||
        !mv_buf_append_str(args, sizeof(args), &pos, "\",\"peerPublicKey\":\"") ||
        !mv_buf_append_hex(args, sizeof(args), &pos, ps, 65u) ||
        !mv_buf_append_str(args, sizeof(args), &pos, "\"}")) {
        return lean_alloc_sarray(1u, 0u, 0u);
    }
    if (!mv_cap_call_json("key.agree", args) || !mv_result_bool("ok", false)) {
        return lean_alloc_sarray(1u, 0u, 0u);
    }
    int slen = mv_result_str("sharedSecret", g_mv_cap_field_buf, sizeof(g_mv_cap_field_buf));
    if (slen != 64) return lean_alloc_sarray(1u, 0u, 0u);
    lean_obj_res out = lean_alloc_sarray(1u, 32u, 32u);
    uint8_t * dst = lean_sarray_cptr(out);
    if (mv_hex_decode(g_mv_cap_field_buf, 64u, dst, 32u) != 32u) {
        lean_dec(out);
        return lean_alloc_sarray(1u, 0u, 0u);
    }
    return out;
}

LEAN_EXPORT uint8_t mv_cap_key_delete(b_lean_obj_arg key_id) {
    if (g_mv_shared_base == 0u) return 0u;
    size_t klen = lean_string_byte_size(key_id);
    if (klen == 0u || klen > MV_KV_MAX_KEY) return 0u;
    char args[256];
    size_t pos = 0u;
    const uint8_t * ks = (const uint8_t *)lean_string_cstr(key_id);
    if (!mv_buf_append_str(args, sizeof(args), &pos, "{\"key\":\"") ||
        !mv_buf_append_json_esc(args, sizeof(args), &pos, ks, klen) ||
        !mv_buf_append_str(args, sizeof(args), &pos, "\"}")) {
        return 0u;
    }
    if (!mv_cap_call_json("key.delete", args)) return 0u;
    return mv_result_bool("ok", false) ? 1u : 0u;
}

/* Raw CapBroker JSON probe (for boot self-test isolation & denial verification) */
LEAN_EXPORT lean_obj_res mv_cap_raw_call(b_lean_obj_arg cap_name, b_lean_obj_arg args_json) {
    if (g_mv_shared_base == 0u) return lean_mk_string("");
    if (!mv_cap_call_json(lean_string_cstr(cap_name), lean_string_cstr(args_json))) {
        return lean_mk_string("");
    }
    return lean_mk_string(g_mv_cap_resp_json);
}

LEAN_EXPORT lean_obj_res mv_hvc_request_exit_silo(void) {
    g_mv_exit_requested = 1u;
    return lean_box(0);
}

LEAN_EXPORT lean_obj_res mv_hvc_log(b_lean_obj_arg s) {
    size_t sz = lean_string_byte_size(s);
    if (sz > 0u) {
        (void)mv_hvc(HVC_LOG, (uint64_t)(uintptr_t)lean_string_cstr(s), (uint64_t)sz, 0ULL);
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

lean_object * l_outOfBounds___redArg(lean_object * def_val) { return def_val; }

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

uint64_t lean_int64_of_int(b_lean_obj_arg a) { return (uint64_t)lean_scalar_to_int64(a); }
uint8_t lean_int64_dec_lt(uint64_t a, uint64_t b) { return ((int64_t)a < (int64_t)b) ? 1u : 0u; }
uint8_t lean_int64_dec_le(uint64_t a, uint64_t b) { return ((int64_t)a <= (int64_t)b) ? 1u : 0u; }
uint8_t l_ByteArray_isEmpty(b_lean_obj_arg b) { return (lean_sarray_size(b) == 0u) ? 1u : 0u; }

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
    if (idx > n) { lean_dec(v); return a; }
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
    return lean_box((lean_string_dec_eq(a, b) || lean_string_dec_lt(a, b)) ? 1u : 0u);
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
    while (!lean_is_scalar(cur)) { n++; cur = lean_ctor_get(cur, 1); }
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
    while (n > 0u && !lean_is_scalar(cur)) { cur = lean_ctor_get(cur, 1); n--; }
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
        lean_inc(h); lean_inc(t); lean_dec_ref(cur);
        arr = lean_array_push(arr, h);
        cur = t; n--;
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
        lean_inc(h); lean_inc(t); lean_dec_ref(cur);
        arr = lean_array_push(arr, h);
        cur = t; idx--;
    }
    if (lean_is_scalar(cur)) {
        lean_dec(arr);
        lean_inc((lean_object *)full);
        return (lean_object *)full;
    }
    lean_object * tail = lean_ctor_get(cur, 1);
    lean_inc(tail); lean_dec_ref(cur);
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
        lean_inc(h); lean_inc(t); lean_dec_ref(cur);
        if (pos == idx) { h = lean_apply_1(f, h); applied = 1; }
        lean_object * node = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(node, 0, h);
        lean_ctor_set(node, 1, rev);
        rev = node; cur = t; pos++;
        if (applied) break;
    }
    if (!applied) lean_dec(f);
    lean_object * out = cur;
    while (!lean_is_scalar(rev)) {
        lean_object * next = lean_ctor_get(rev, 1);
        lean_ctor_set(rev, 1, out);
        out = rev; rev = next;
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
        lean_inc(h); lean_inc(t); lean_dec_ref(cur);
        lean_object * pair = lean_alloc_ctor(0, 2, 0);
        lean_ctor_set(pair, 0, h);
        lean_ctor_set(pair, 1, lean_box(i++));
        lean_object * node = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(node, 0, pair);
        lean_ctor_set(node, 1, rev);
        rev = node; cur = t;
    }
    lean_object * out = lean_box(0);
    while (!lean_is_scalar(rev)) {
        lean_object * next = lean_ctor_get(rev, 1);
        lean_ctor_set(rev, 1, out);
        out = rev; rev = next;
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
        lean_inc(hx); lean_inc(tx); lean_inc(hy); lean_inc(ty);
        lean_dec_ref(cx); lean_dec_ref(cy);
        lean_object * pair = lean_alloc_ctor(0, 2, 0);
        lean_ctor_set(pair, 0, hx);
        lean_ctor_set(pair, 1, hy);
        lean_object * node = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(node, 0, pair);
        lean_ctor_set(node, 1, rev);
        rev = node; cx = tx; cy = ty;
    }
    lean_dec(cx); lean_dec(cy);
    lean_object * out = lean_box(0);
    while (!lean_is_scalar(rev)) {
        lean_object * next = lean_ctor_get(rev, 1);
        lean_ctor_set(rev, 1, out);
        out = rev; rev = next;
    }
    return out;
}

lean_object * l_List_MergeSort_Internal_mergeSortTR_u2082___redArg(lean_object * xs, lean_object * le_fn) {
    lean_object * arr = lean_array_mk(xs);
    size_t n = lean_array_size(arr);
    lean_object ** d = lean_array_cptr(arr);
    for (size_t i = 1u; i < n; i++) {
        lean_object * key = d[i];
        size_t j = i;
        while (j > 0u) {
            lean_inc(le_fn); lean_inc(d[j - 1u]); lean_inc(key);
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
    lean_dec(base_obj); lean_dec(n_obj);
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
        out = last; last = next;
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
        lean_inc(v); lean_dec_ref(opt);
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

lean_object * l_Std_Format_pretty(lean_object * fmt, lean_object * w, lean_object * idx, lean_object * col) {
    lean_dec(fmt); lean_dec(w); lean_dec(idx); lean_dec(col);
    return lean_mk_string("err");
}

lean_object * lean_array_propagate_mark(b_lean_obj_arg ref, lean_obj_arg a) { (void)ref; return a; }
uint32_t lean_int32_of_nat(b_lean_obj_arg a) { return (uint32_t)lean_unbox(a); }
uint32_t lean_int32_neg(uint32_t a) { return (uint32_t)(-(int32_t)a); }
uint64_t lean_int64_of_nat(b_lean_obj_arg a) { return (uint64_t)lean_unbox(a); }
lean_object * lean_int64_to_int_sint(uint64_t a) { return lean_int64_to_int((int64_t)a); }

lean_object * initialize_Std_Async(uint8_t builtin) { (void)builtin; return lean_io_result_mk_ok(lean_box(0)); }
lean_object * initialize_Std_Time(uint8_t builtin) { (void)builtin; return lean_io_result_mk_ok(lean_box(0)); }
lean_object * initialize_Std_Data_HashMap(uint8_t builtin) { (void)builtin; return lean_io_result_mk_ok(lean_box(0)); }
lean_object * initialize_Std_Data_HashSet(uint8_t builtin) { (void)builtin; return lean_io_result_mk_ok(lean_box(0)); }
lean_object * initialize_Std_Sync_Mutex(uint8_t builtin) { (void)builtin; return lean_io_result_mk_ok(lean_box(0)); }
lean_object * initialize_Lean_Data_Json(uint8_t builtin) { (void)builtin; return lean_io_result_mk_ok(lean_box(0)); }
lean_object * initialize_Lean_Data_Json_Parser(uint8_t builtin) { (void)builtin; return lean_io_result_mk_ok(lean_box(0)); }
lean_object * initialize_Lean_Data_Json_Printer(uint8_t builtin) { (void)builtin; return lean_io_result_mk_ok(lean_box(0)); }
lean_object * initialize_Lean_Data_Json_FromToJson(uint8_t builtin) { (void)builtin; return lean_io_result_mk_ok(lean_box(0)); }
lean_object * initialize_Lean_Data_Json_Basic(uint8_t builtin) { (void)builtin; return lean_io_result_mk_ok(lean_box(0)); }
lean_object * initialize_mailvault__el1_LeanNative_CmdCli(uint8_t builtin) { (void)builtin; return lean_io_result_mk_ok(lean_box(0)); }

/* ============================================================================
 * Int fdiv/fmod, List/Option/String helpers, KMP Slice Searcher, Lean.Name
 * ============================================================================ */

lean_object * l_Int_fdiv(b_lean_obj_arg a, b_lean_obj_arg b) {
    int64_t x = lean_scalar_to_int64(a);
    int64_t y = lean_scalar_to_int64(b);
    if (y == 0) return lean_int64_to_int(0);
    int64_t q = x / y;
    int64_t r = x % y;
    if (r != 0 && ((r < 0) != (y < 0))) q -= 1;
    return lean_int64_to_int(q);
}

lean_object * l_Int_fmod(b_lean_obj_arg a, b_lean_obj_arg b) {
    int64_t x = lean_scalar_to_int64(a);
    int64_t y = lean_scalar_to_int64(b);
    if (y == 0) return lean_int64_to_int(x);
    int64_t r = x % y;
    if (r != 0 && ((r < 0) != (y < 0))) r += y;
    return lean_int64_to_int(r);
}

uint8_t l_List_elem___at___00System_Uri_UriEscape_uriEscapeAsciiChar_spec__1(uint32_t c, b_lean_obj_arg xs) {
    b_lean_obj_arg cur = xs;
    while (!lean_is_scalar(cur)) {
        if (lean_unbox_uint32(lean_ctor_get(cur, 0)) == c) return 1u;
        cur = lean_ctor_get(cur, 1);
    }
    return 0u;
}

uint8_t l_Option_instBEq_beq___at___00System_FilePath_isAbsolute_spec__1(b_lean_obj_arg a, b_lean_obj_arg b) {
    if (lean_is_scalar(a) && lean_is_scalar(b)) return 1u;
    if (lean_is_scalar(a) || lean_is_scalar(b)) return 0u;
    return lean_unbox_uint32(lean_ctor_get(a, 0)) == lean_unbox_uint32(lean_ctor_get(b, 0)) ? 1u : 0u;
}

lean_object * l_String_decEq___boxed(b_lean_obj_arg a, b_lean_obj_arg b) {
    return lean_box(lean_string_dec_eq(a, b) ? 1u : 0u);
}

uint8_t l_List_beq___at___00Lean_Syntax_instBEqPreresolved_beq_spec__0(b_lean_obj_arg a, b_lean_obj_arg b) {
    b_lean_obj_arg ca = a, cb = b;
    while (!lean_is_scalar(ca) && !lean_is_scalar(cb)) {
        if (!lean_string_dec_eq(lean_ctor_get(ca, 0), lean_ctor_get(cb, 0))) return 0u;
        ca = lean_ctor_get(ca, 1);
        cb = lean_ctor_get(cb, 1);
    }
    return (lean_is_scalar(ca) && lean_is_scalar(cb)) ? 1u : 0u;
}

lean_object * l_List_getD___redArg(b_lean_obj_arg xs, b_lean_obj_arg idx_obj, b_lean_obj_arg def_val) {
    size_t idx = lean_is_scalar(idx_obj) ? lean_unbox(idx_obj) : (size_t)-1;
    b_lean_obj_arg cur = xs;
    size_t i = 0u;
    while (!lean_is_scalar(cur)) {
        if (i == idx) {
            lean_object * v = lean_ctor_get(cur, 0);
            lean_inc(v);
            return v;
        }
        cur = lean_ctor_get(cur, 1);
        i++;
    }
    lean_inc((lean_object *)def_val);
    return (lean_object *)def_val;
}

lean_object * l_List_getLastD___redArg(b_lean_obj_arg xs, b_lean_obj_arg def_val) {
    if (lean_is_scalar(xs)) {
        lean_inc((lean_object *)def_val);
        return (lean_object *)def_val;
    }
    b_lean_obj_arg cur = xs;
    while (!lean_is_scalar(lean_ctor_get(cur, 1))) {
        cur = lean_ctor_get(cur, 1);
    }
    lean_object * v = lean_ctor_get(cur, 0);
    lean_inc(v);
    return v;
}

lean_object * l_List_eraseDupsBy___redArg(lean_object * eq_fn, lean_object * xs) {
    lean_object * kept = lean_mk_empty_array_with_capacity(lean_box(8u));
    lean_object * cur = xs;
    while (!lean_is_scalar(cur)) {
        lean_object * h = lean_ctor_get(cur, 0);
        lean_object * t = lean_ctor_get(cur, 1);
        lean_inc(h); lean_inc(t); lean_dec_ref(cur);
        int dup = 0;
        size_t n = lean_array_size(kept);
        for (size_t i = 0u; i < n; i++) {
            lean_object * e = lean_array_uget_borrowed(kept, i);
            lean_inc(eq_fn); lean_inc(e); lean_inc(h);
            lean_object * r = lean_apply_2(eq_fn, e, h);
            if (lean_unbox(r)) { dup = 1; break; }
        }
        if (dup) lean_dec(h);
        else kept = lean_array_push(kept, h);
        cur = t;
    }
    lean_dec(eq_fn);
    return lean_array_to_list(kept);
}

lean_object * l_String_Slice_posLE(b_lean_obj_arg slice, lean_object * raw_off) {
    lean_object * str = lean_ctor_get((lean_object *)slice, 0);
    size_t start = lean_unbox(lean_ctor_get((lean_object *)slice, 1));
    size_t stop  = lean_unbox(lean_ctor_get((lean_object *)slice, 2));
    size_t max_b = lean_string_byte_size(str);
    if (stop > max_b) stop = max_b;
    size_t len = (stop > start) ? (stop - start) : 0u;
    size_t rel = lean_is_scalar(raw_off) ? lean_unbox(raw_off) : len;
    lean_dec(raw_off);
    if (rel > len) rel = len;
    const uint8_t * d = (const uint8_t *)lean_string_cstr(str);
    while (rel > 0u && rel < len && ((d[start + rel] & 0xC0u) == 0x80u)) rel--;
    return lean_box(rel);
}

lean_object * l_String_Slice_posGE___redArg(b_lean_obj_arg slice, lean_object * raw_off) {
    lean_object * str = lean_ctor_get((lean_object *)slice, 0);
    size_t start = lean_unbox(lean_ctor_get((lean_object *)slice, 1));
    size_t stop  = lean_unbox(lean_ctor_get((lean_object *)slice, 2));
    size_t max_b = lean_string_byte_size(str);
    if (stop > max_b) stop = max_b;
    size_t len = (stop > start) ? (stop - start) : 0u;
    size_t rel = lean_is_scalar(raw_off) ? lean_unbox(raw_off) : len;
    lean_dec(raw_off);
    if (rel > len) rel = len;
    const uint8_t * d = (const uint8_t *)lean_string_cstr(str);
    while (rel < len && ((d[start + rel] & 0xC0u) == 0x80u)) rel++;
    return lean_box(rel);
}

lean_object * l_String_Slice_pos_x21(b_lean_obj_arg slice, b_lean_obj_arg raw_off) {
    lean_object * str = lean_ctor_get((lean_object *)slice, 0);
    size_t start = lean_unbox(lean_ctor_get((lean_object *)slice, 1));
    size_t stop  = lean_unbox(lean_ctor_get((lean_object *)slice, 2));
    size_t max_b = lean_string_byte_size(str);
    if (stop > max_b) stop = max_b;
    size_t len = (stop > start) ? (stop - start) : 0u;
    size_t rel = lean_is_scalar(raw_off) ? lean_unbox(raw_off) : 0u;
    if (rel > len) rel = len;
    return lean_box(rel);
}

lean_object * l_String_Slice_slice_x21(lean_object * slice, b_lean_obj_arg b_obj, b_lean_obj_arg e_obj) {
    lean_object * str = lean_ctor_get(slice, 0);
    size_t start = lean_unbox(lean_ctor_get(slice, 1));
    size_t stop  = lean_unbox(lean_ctor_get(slice, 2));
    size_t nb = start + (lean_is_scalar(b_obj) ? lean_unbox(b_obj) : 0u);
    size_t ne = start + (lean_is_scalar(e_obj) ? lean_unbox(e_obj) : 0u);
    if (nb > stop) nb = stop;
    if (ne > stop) ne = stop;
    if (ne < nb) ne = nb;
    lean_inc(str);
    lean_dec_ref(slice);
    lean_object * out = lean_alloc_ctor(0, 3, 0);
    lean_ctor_set(out, 0, str);
    lean_ctor_set(out, 1, lean_box(nb));
    lean_ctor_set(out, 2, lean_box(ne));
    return out;
}

lean_object * l_String_Slice_Pos_revSkipWhile___at___00String_Slice_trimRight_spec__0(b_lean_obj_arg slice, lean_object * pos_obj) {
    lean_object * str = lean_ctor_get((lean_object *)slice, 0);
    size_t start = lean_unbox(lean_ctor_get((lean_object *)slice, 1));
    size_t stop  = lean_unbox(lean_ctor_get((lean_object *)slice, 2));
    size_t max_b = lean_string_byte_size(str);
    if (stop > max_b) stop = max_b;
    size_t rel = lean_is_scalar(pos_obj) ? lean_unbox(pos_obj) : 0u;
    lean_dec(pos_obj);
    size_t p = start + rel;
    if (p > stop) p = stop;
    const uint8_t * d = (const uint8_t *)lean_string_cstr(str);
    while (p > start) {
        uint8_t c = d[p - 1u];
        if (c == 0x20u || c == 0x09u || c == 0x0Au || c == 0x0Du) p--;
        else break;
    }
    return lean_box(p - start);
}

lean_object * l_String_Slice_Pattern_ForwardSliceSearcher_buildTable(b_lean_obj_arg pat) {
    lean_object * str = lean_ctor_get((lean_object *)pat, 0);
    size_t start = lean_unbox(lean_ctor_get((lean_object *)pat, 1));
    size_t stop  = lean_unbox(lean_ctor_get((lean_object *)pat, 2));
    size_t max_b = lean_string_byte_size(str);
    if (stop > max_b) stop = max_b;
    size_t n = (stop > start) ? (stop - start) : 0u;
    size_t bytes = sizeof(lean_array_object) + sizeof(lean_object *) * n;
    lean_array_object * arr = (lean_array_object *)ln_uk_alloc_bytes(bytes);
    arr->m_header.m_rc = 1;
    arr->m_header.m_cs_sz = 0;
    arr->m_header.m_other = 0;
    arr->m_header.m_tag = LEAN_ARRAY_TAG;
    arr->m_size = n;
    arr->m_capacity = n;
    if (n == 0u) return (lean_object *)arr;
    const uint8_t * p = (const uint8_t *)lean_string_cstr(str) + start;
    arr->m_data[0] = lean_box(0u);
    for (size_t i = 1u; i < n; i++) {
        size_t guess = lean_unbox(arr->m_data[i - 1u]);
        for (;;) {
            if (p[guess] == p[i]) {
                arr->m_data[i] = lean_box(guess + 1u);
                break;
            }
            if (guess == 0u) {
                arr->m_data[i] = lean_box(0u);
                break;
            }
            guess = lean_unbox(arr->m_data[guess - 1u]);
        }
    }
    return (lean_object *)arr;
}

lean_object * l_Lean_Name_toStringWithToken___at___00Lean_Name_toString_spec__0(lean_object * name, uint8_t escape) {
    (void)escape;
    /* Name: 0=anonymous, 1=str(pre, s), 2=num(pre, n) */
    if (lean_is_scalar(name)) return lean_mk_string("[anonymous]");
    unsigned tag = lean_ptr_tag(name);
    if (tag == 1u) {
        lean_object * s = lean_ctor_get(name, 1);
        lean_inc(s);
        lean_dec_ref(name);
        return s;
    }
    lean_dec(name);
    return lean_mk_string("name");
}

/* ============================================================================
 * Freestanding Lean 4.35.0 `Lean.Json` (TreeMap.Raw BST + RFC 8259 Parser/Printer)
 *
 * Json layout:
 *   0 (scalar): null
 *   1 (0 objs, 1 u8): bool
 *   2 (1 obj): num (JsonNumber: tag 0, [0]=mantissa Int, [1]=exponent Nat)
 *   3 (1 obj): str (String)
 *   4 (1 obj): arr (Array Json)
 *   5 (1 obj): obj (Std.DTreeMap.Internal.Impl String Json:
 *                   tag 1 scalar = leaf; tag 0 (5 objs) = inner(size, k, v, l, r))
 * ============================================================================ */

static int str_cmp_lex(b_lean_obj_arg a, b_lean_obj_arg b) {
    if (a == b) return 0;
    size_t na = lean_string_byte_size(a);
    size_t nb = lean_string_byte_size(b);
    const uint8_t * pa = (const uint8_t *)lean_string_cstr(a);
    const uint8_t * pb = (const uint8_t *)lean_string_cstr(b);
    size_t m = na < nb ? na : nb;
    for (size_t i = 0u; i < m; i++) {
        if (pa[i] != pb[i]) return (pa[i] < pb[i]) ? -1 : 1;
    }
    return (na < nb) ? -1 : ((na > nb) ? 1 : 0);
}

static size_t tm_size(b_lean_obj_arg t) {
    if (lean_is_scalar(t)) return 0u;
    return lean_unbox(lean_ctor_get(t, 0));
}

static lean_object * tm_mk_inner(lean_object * k, lean_object * v, lean_object * l, lean_object * r) {
    size_t sz = 1u + tm_size(l) + tm_size(r);
    lean_object * o = lean_alloc_ctor(0u, 5u, 0u);
    lean_ctor_set(o, 0u, lean_box(sz));
    lean_ctor_set(o, 1u, k);
    lean_ctor_set(o, 2u, v);
    lean_ctor_set(o, 3u, l);
    lean_ctor_set(o, 4u, r);
    return o;
}

static lean_object * tm_insert(lean_object * t, lean_object * k, lean_object * v) {
    if (lean_is_scalar(t)) {
        return tm_mk_inner(k, v, lean_box(1u), lean_box(1u));
    }
    lean_object * tk = lean_ctor_get(t, 1u);
    lean_object * tv = lean_ctor_get(t, 2u);
    lean_object * tl = lean_ctor_get(t, 3u);
    lean_object * tr = lean_ctor_get(t, 4u);
    int c = str_cmp_lex(k, tk);
    if (c == 0) {
        lean_inc(tl); lean_inc(tr);
        lean_dec_ref(t);
        return tm_mk_inner(k, v, tl, tr);
    } else if (c < 0) {
        lean_inc(tk); lean_inc(tv); lean_inc(tl); lean_inc(tr);
        lean_dec_ref(t);
        lean_object * nl = tm_insert(tl, k, v);
        return tm_mk_inner(tk, tv, nl, tr);
    } else {
        lean_inc(tk); lean_inc(tv); lean_inc(tl); lean_inc(tr);
        lean_dec_ref(t);
        lean_object * nr = tm_insert(tr, k, v);
        return tm_mk_inner(tk, tv, tl, nr);
    }
}

static lean_object * tm_lookup_borrowed(b_lean_obj_arg t, b_lean_obj_arg k) {
    b_lean_obj_arg cur = t;
    while (!lean_is_scalar(cur)) {
        int c = str_cmp_lex(k, lean_ctor_get(cur, 1u));
        if (c == 0) return lean_ctor_get(cur, 2u);
        cur = (c < 0) ? lean_ctor_get(cur, 3u) : lean_ctor_get(cur, 4u);
    }
    return NULL;
}

static lean_object * except_ok(lean_object * v) {
    lean_object * o = lean_alloc_ctor(1u, 1u, 0u);
    lean_ctor_set(o, 0u, v);
    return o;
}

static lean_object * except_err(const char * msg) {
    lean_object * o = lean_alloc_ctor(0u, 1u, 0u);
    lean_ctor_set(o, 0u, lean_mk_string(msg));
    return o;
}

lean_object * l_Lean_JsonNumber_fromNat(lean_object * n) {
    lean_object * o = lean_alloc_ctor(0u, 2u, 0u);
    lean_ctor_set(o, 0u, lean_nat_to_int(n));
    lean_ctor_set(o, 1u, lean_box(0u));
    return o;
}

lean_object * l_Lean_Json_mkObj(b_lean_obj_arg kvs) {
    lean_object * tree = lean_box(1u); /* leaf */
    b_lean_obj_arg cur = kvs;
    while (!lean_is_scalar(cur)) {
        lean_object * pair = lean_ctor_get(cur, 0u);
        lean_object * k = lean_ctor_get(pair, 0u);
        lean_object * v = lean_ctor_get(pair, 1u);
        lean_inc(k); lean_inc(v);
        tree = tm_insert(tree, k, v);
        cur = lean_ctor_get(cur, 1u);
    }
    lean_object * obj = lean_alloc_ctor(5u, 1u, 0u);
    lean_ctor_set(obj, 0u, tree);
    return obj;
}

lean_object * l_Lean_Json_getObjVal_x3f(lean_object * j, b_lean_obj_arg k) {
    if (lean_is_scalar(j) || lean_ptr_tag(j) != 5u) {
        lean_dec(j);
        return except_err("object expected");
    }
    lean_object * v = tm_lookup_borrowed(lean_ctor_get(j, 0u), k);
    if (!v) {
        lean_dec_ref(j);
        return except_err("property not found");
    }
    lean_inc(v);
    lean_dec_ref(j);
    return except_ok(v);
}

lean_object * l_Lean_Json_getObjValD(b_lean_obj_arg j, b_lean_obj_arg k) {
    if (lean_is_scalar(j) || lean_ptr_tag(j) != 5u) return lean_box(0u);
    lean_object * v = tm_lookup_borrowed(lean_ctor_get(j, 0u), k);
    if (!v) return lean_box(0u);
    lean_inc(v);
    return v;
}

lean_object * l_Lean_Json_getStr_x3f(lean_object * j) {
    if (lean_is_scalar(j) || lean_ptr_tag(j) != 3u) {
        lean_dec(j);
        return except_err("String expected");
    }
    lean_object * s = lean_ctor_get(j, 0u);
    lean_inc(s);
    lean_dec_ref(j);
    return except_ok(s);
}

lean_object * l_Lean_Json_getBool_x3f(b_lean_obj_arg j) {
    if (lean_is_scalar(j) || lean_ptr_tag(j) != 1u) {
        return except_err("Bool expected");
    }
    uint8_t b = lean_ctor_get_uint8(j, 0u);
    return except_ok(lean_box(b ? 1u : 0u));
}

lean_object * l_Lean_Json_getNat_x3f(lean_object * j) {
    if (lean_is_scalar(j) || lean_ptr_tag(j) != 2u) {
        lean_dec(j);
        return except_err("Nat expected");
    }
    lean_object * jn = lean_ctor_get(j, 0u);
    int64_t m = lean_scalar_to_int64(lean_ctor_get(jn, 0u));
    size_t e = lean_unbox(lean_ctor_get(jn, 1u));
    lean_dec_ref(j);
    if (m < 0 || e != 0u) return except_err("Nat expected");
    return except_ok(lean_box((size_t)m & LEAN_MAX_SMALL_NAT));
}

lean_object * l_Lean_Json_getArr_x3f(lean_object * j) {
    if (lean_is_scalar(j) || lean_ptr_tag(j) != 4u) {
        lean_dec(j);
        return except_err("Array expected");
    }
    lean_object * a = lean_ctor_get(j, 0u);
    lean_inc(a);
    lean_dec_ref(j);
    return except_ok(a);
}

/* Dynamic byte buffer for JSON printing */
struct mv_sbuf {
    char * data;
    size_t len;
    size_t cap;
};

static void sb_init(struct mv_sbuf * sb, size_t init_cap) {
    sb->cap = init_cap > 64u ? init_cap : 64u;
    sb->data = (char *)ln_uk_alloc_bytes(sb->cap);
    sb->len = 0u;
}

static void sb_reserve(struct mv_sbuf * sb, size_t need) {
    if (sb->len + need <= sb->cap) return;
    size_t ncap = sb->cap * 2u;
    while (ncap < sb->len + need) ncap *= 2u;
    char * nd = (char *)ln_uk_alloc_bytes(ncap);
    for (size_t i = 0u; i < sb->len; i++) nd[i] = sb->data[i];
    ln_uk_free_bytes(sb->data, sb->cap);
    sb->data = nd;
    sb->cap = ncap;
}

static void sb_ch(struct mv_sbuf * sb, char c) {
    sb_reserve(sb, 1u);
    sb->data[sb->len++] = c;
}

static void sb_raw(struct mv_sbuf * sb, const char * s) {
    while (*s) sb_ch(sb, *s++);
}

static void sb_u64(struct mv_sbuf * sb, uint64_t v) {
    char tmp[24];
    int n = 0;
    if (v == 0ULL) tmp[n++] = '0';
    else while (v > 0ULL && n < 24) { tmp[n++] = (char)('0' + (v % 10ULL)); v /= 10ULL; }
    while (n > 0) sb_ch(sb, tmp[--n]);
}

static void sb_qstr(struct mv_sbuf * sb, b_lean_obj_arg s) {
    size_t nb = lean_string_byte_size(s);
    const uint8_t * p = (const uint8_t *)lean_string_cstr(s);
    sb_ch(sb, '"');
    for (size_t i = 0u; i < nb; i++) {
        uint8_t c = p[i];
        if (c == '"' || c == '\\') { sb_ch(sb, '\\'); sb_ch(sb, (char)c); }
        else if (c == '\n') sb_raw(sb, "\\n");
        else if (c == '\r') sb_raw(sb, "\\r");
        else if (c == '\t') sb_raw(sb, "\\t");
        else if (c == '\b') sb_raw(sb, "\\b");
        else if (c == '\f') sb_raw(sb, "\\f");
        else if (c < 0x20u) {
            static const char hx[] = "0123456789abcdef";
            sb_raw(sb, "\\u00");
            sb_ch(sb, hx[(c >> 4) & 0xFu]);
            sb_ch(sb, hx[c & 0xFu]);
        } else {
            sb_ch(sb, (char)c);
        }
    }
    sb_ch(sb, '"');
}

static void sb_json(struct mv_sbuf * sb, b_lean_obj_arg j);

static void sb_tm_inorder(struct mv_sbuf * sb, b_lean_obj_arg t, int * first) {
    if (lean_is_scalar(t)) return;
    sb_tm_inorder(sb, lean_ctor_get(t, 3u), first);
    if (!*first) sb_ch(sb, ',');
    *first = 0;
    sb_qstr(sb, lean_ctor_get(t, 1u));
    sb_ch(sb, ':');
    sb_json(sb, lean_ctor_get(t, 2u));
    sb_tm_inorder(sb, lean_ctor_get(t, 4u), first);
}

static void sb_json(struct mv_sbuf * sb, b_lean_obj_arg j) {
    if (lean_is_scalar(j)) {
        sb_raw(sb, "null");
        return;
    }
    switch (lean_ptr_tag(j)) {
        case 1u:
            sb_raw(sb, lean_ctor_get_uint8(j, 0u) ? "true" : "false");
            break;
        case 2u: {
            lean_object * jn = lean_ctor_get(j, 0u);
            int64_t m = lean_scalar_to_int64(lean_ctor_get(jn, 0u));
            size_t e = lean_unbox(lean_ctor_get(jn, 1u));
            if (m < 0) { sb_ch(sb, '-'); m = -m; }
            if (e == 0u) {
                sb_u64(sb, (uint64_t)m);
            } else {
                char digs[24];
                int n = 0;
                uint64_t u = (uint64_t)m;
                if (u == 0ULL) digs[n++] = '0';
                else while (u > 0ULL && n < 24) { digs[n++] = (char)('0' + (u % 10ULL)); u /= 10ULL; }
                if ((size_t)n <= e) {
                    sb_raw(sb, "0.");
                    for (size_t z = 0u; z < e - (size_t)n; z++) sb_ch(sb, '0');
                    for (int i = n - 1; i >= 0; i--) sb_ch(sb, digs[i]);
                } else {
                    for (int i = n - 1; i >= (int)e; i--) sb_ch(sb, digs[i]);
                    sb_ch(sb, '.');
                    for (int i = (int)e - 1; i >= 0; i--) sb_ch(sb, digs[i]);
                }
            }
            break;
        }
        case 3u:
            sb_qstr(sb, lean_ctor_get(j, 0u));
            break;
        case 4u: {
            lean_object * arr = lean_ctor_get(j, 0u);
            size_t n = lean_array_size(arr);
            sb_ch(sb, '[');
            for (size_t i = 0u; i < n; i++) {
                if (i > 0u) sb_ch(sb, ',');
                sb_json(sb, lean_array_uget_borrowed(arr, i));
            }
            sb_ch(sb, ']');
            break;
        }
        case 5u: {
            sb_ch(sb, '{');
            int first = 1;
            sb_tm_inorder(sb, lean_ctor_get(j, 0u), &first);
            sb_ch(sb, '}');
            break;
        }
        default:
            sb_raw(sb, "null");
            break;
    }
}

lean_object * l_Lean_Json_compress(lean_object * j) {
    struct mv_sbuf sb;
    sb_init(&sb, 256u);
    sb_json(&sb, j);
    lean_dec(j);
    lean_object * out = lean_mk_string_from_bytes(sb.data, sb.len);
    ln_uk_free_bytes(sb.data, sb.cap);
    return out;
}

lean_object * l_Lean_Json_pretty(lean_object * j, lean_object * width) {
    lean_dec(width);
    return l_Lean_Json_compress(j);
}

/* RFC 8259 Recursive-Descent JSON Parser */
struct mv_jp {
    const uint8_t * s;
    size_t          len;
    size_t          pos;
    int             depth;
};

static void jp_ws(struct mv_jp * p) {
    while (p->pos < p->len) {
        uint8_t c = p->s[p->pos];
        if (c == ' ' || c == '\t' || c == '\n' || c == '\r') p->pos++;
        else break;
    }
}

static int jp_hex4(struct mv_jp * p, uint32_t * out) {
    if (p->pos + 4u > p->len) return 0;
    uint32_t v = 0u;
    for (int i = 0; i < 4; i++) {
        uint8_t c = p->s[p->pos++];
        uint32_t d;
        if (c >= '0' && c <= '9') d = (uint32_t)(c - '0');
        else if (c >= 'a' && c <= 'f') d = (uint32_t)(c - 'a' + 10);
        else if (c >= 'A' && c <= 'F') d = (uint32_t)(c - 'A' + 10);
        else return 0;
        v = (v << 4) | d;
    }
    *out = v;
    return 1;
}

static lean_object * jp_parse_string_raw(struct mv_jp * p) {
    if (p->pos >= p->len || p->s[p->pos] != '"') return NULL;
    p->pos++;
    struct mv_sbuf sb;
    sb_init(&sb, 64u);
    while (p->pos < p->len) {
        uint8_t c = p->s[p->pos++];
        if (c == '"') {
            lean_object * out = lean_mk_string_from_bytes(sb.data, sb.len);
            ln_uk_free_bytes(sb.data, sb.cap);
            return out;
        }
        if (c < 0x20u) { ln_uk_free_bytes(sb.data, sb.cap); return NULL; }
        if (c == '\\') {
            if (p->pos >= p->len) { ln_uk_free_bytes(sb.data, sb.cap); return NULL; }
            uint8_t e = p->s[p->pos++];
            if (e == '"' || e == '\\' || e == '/') sb_ch(&sb, (char)e);
            else if (e == 'b') sb_ch(&sb, '\b');
            else if (e == 'f') sb_ch(&sb, '\f');
            else if (e == 'n') sb_ch(&sb, '\n');
            else if (e == 'r') sb_ch(&sb, '\r');
            else if (e == 't') sb_ch(&sb, '\t');
            else if (e == 'u') {
                uint32_t cp = 0u;
                if (!jp_hex4(p, &cp)) { ln_uk_free_bytes(sb.data, sb.cap); return NULL; }
                if (cp >= 0xD800u && cp <= 0xDBFFu && p->pos + 6u <= p->len &&
                    p->s[p->pos] == '\\' && p->s[p->pos + 1u] == 'u') {
                    p->pos += 2u;
                    uint32_t lo = 0u;
                    if (!jp_hex4(p, &lo) || lo < 0xDC00u || lo > 0xDFFFu) {
                        ln_uk_free_bytes(sb.data, sb.cap);
                        return NULL;
                    }
                    cp = 0x10000u + (((cp - 0xD800u) << 10) | (lo - 0xDC00u));
                }
                uint8_t u8[4];
                size_t un = utf8_encode_cp(cp, u8);
                for (size_t k = 0u; k < un; k++) sb_ch(&sb, (char)u8[k]);
            } else {
                ln_uk_free_bytes(sb.data, sb.cap);
                return NULL;
            }
        } else {
            sb_ch(&sb, (char)c);
        }
    }
    ln_uk_free_bytes(sb.data, sb.cap);
    return NULL;
}

static lean_object * jp_parse_val(struct mv_jp * p);

static lean_object * jp_parse_num(struct mv_jp * p) {
    int neg = 0;
    if (p->pos < p->len && p->s[p->pos] == '-') { neg = 1; p->pos++; }
    if (p->pos >= p->len || p->s[p->pos] < '0' || p->s[p->pos] > '9') return NULL;
    uint64_t mant = 0ULL;
    size_t frac_digs = 0u;
    if (p->s[p->pos] == '0') {
        p->pos++;
    } else {
        while (p->pos < p->len && p->s[p->pos] >= '0' && p->s[p->pos] <= '9') {
            mant = mant * 10ULL + (uint64_t)(p->s[p->pos++] - '0');
        }
    }
    if (p->pos < p->len && p->s[p->pos] == '.') {
        p->pos++;
        if (p->pos >= p->len || p->s[p->pos] < '0' || p->s[p->pos] > '9') return NULL;
        while (p->pos < p->len && p->s[p->pos] >= '0' && p->s[p->pos] <= '9') {
            mant = mant * 10ULL + (uint64_t)(p->s[p->pos++] - '0');
            frac_digs++;
        }
    }
    int64_t exp_val = -(int64_t)frac_digs;
    if (p->pos < p->len && (p->s[p->pos] == 'e' || p->s[p->pos] == 'E')) {
        p->pos++;
        int eneg = 0;
        if (p->pos < p->len && (p->s[p->pos] == '+' || p->s[p->pos] == '-')) {
            eneg = (p->s[p->pos++] == '-');
        }
        if (p->pos >= p->len || p->s[p->pos] < '0' || p->s[p->pos] > '9') return NULL;
        int64_t ev = 0;
        while (p->pos < p->len && p->s[p->pos] >= '0' && p->s[p->pos] <= '9') {
            if (ev < 1000) ev = ev * 10 + (int64_t)(p->s[p->pos] - '0');
            p->pos++;
        }
        exp_val += eneg ? -ev : ev;
    }
    while (exp_val > 0 && exp_val < 18) { mant *= 10ULL; exp_val--; }
    size_t exp_nat = (exp_val < 0) ? (size_t)(-exp_val) : 0u;
    int64_t sm = neg ? -(int64_t)mant : (int64_t)mant;
    lean_object * jn = lean_alloc_ctor(0u, 2u, 0u);
    lean_ctor_set(jn, 0u, lean_int64_to_int(sm));
    lean_ctor_set(jn, 1u, lean_box(exp_nat));
    lean_object * o = lean_alloc_ctor(2u, 1u, 0u);
    lean_ctor_set(o, 0u, jn);
    return o;
}

static lean_object * jp_parse_val(struct mv_jp * p) {
    if (p->depth > 64) return NULL;
    jp_ws(p);
    if (p->pos >= p->len) return NULL;
    uint8_t c = p->s[p->pos];
    if (c == 'n') {
        if (p->pos + 4u <= p->len && p->s[p->pos+1u]=='u' && p->s[p->pos+2u]=='l' && p->s[p->pos+3u]=='l') {
            p->pos += 4u;
            return lean_box(0u);
        }
        return NULL;
    }
    if (c == 't') {
        if (p->pos + 4u <= p->len && p->s[p->pos+1u]=='r' && p->s[p->pos+2u]=='u' && p->s[p->pos+3u]=='e') {
            p->pos += 4u;
            lean_object * o = lean_alloc_ctor(1u, 0u, 1u);
            lean_ctor_set_uint8(o, 0u, 1u);
            return o;
        }
        return NULL;
    }
    if (c == 'f') {
        if (p->pos + 5u <= p->len && p->s[p->pos+1u]=='a' && p->s[p->pos+2u]=='l' && p->s[p->pos+3u]=='s' && p->s[p->pos+4u]=='e') {
            p->pos += 5u;
            lean_object * o = lean_alloc_ctor(1u, 0u, 1u);
            lean_ctor_set_uint8(o, 0u, 0u);
            return o;
        }
        return NULL;
    }
    if (c == '"') {
        lean_object * s = jp_parse_string_raw(p);
        if (!s) return NULL;
        lean_object * o = lean_alloc_ctor(3u, 1u, 0u);
        lean_ctor_set(o, 0u, s);
        return o;
    }
    if (c == '[') {
        p->pos++;
        p->depth++;
        lean_object * arr = lean_mk_empty_array_with_capacity(lean_box(4u));
        jp_ws(p);
        if (p->pos < p->len && p->s[p->pos] == ']') {
            p->pos++; p->depth--;
            lean_object * o = lean_alloc_ctor(4u, 1u, 0u);
            lean_ctor_set(o, 0u, arr);
            return o;
        }
        for (;;) {
            lean_object * elem = jp_parse_val(p);
            if (!elem) { lean_dec(arr); p->depth--; return NULL; }
            arr = lean_array_push(arr, elem);
            jp_ws(p);
            if (p->pos < p->len && p->s[p->pos] == ',') { p->pos++; continue; }
            if (p->pos < p->len && p->s[p->pos] == ']') { p->pos++; break; }
            lean_dec(arr); p->depth--; return NULL;
        }
        p->depth--;
        lean_object * o = lean_alloc_ctor(4u, 1u, 0u);
        lean_ctor_set(o, 0u, arr);
        return o;
    }
    if (c == '{') {
        p->pos++;
        p->depth++;
        lean_object * tree = lean_box(1u); /* leaf */
        jp_ws(p);
        if (p->pos < p->len && p->s[p->pos] == '}') {
            p->pos++; p->depth--;
            lean_object * o = lean_alloc_ctor(5u, 1u, 0u);
            lean_ctor_set(o, 0u, tree);
            return o;
        }
        for (;;) {
            jp_ws(p);
            lean_object * k = jp_parse_string_raw(p);
            if (!k) { lean_dec(tree); p->depth--; return NULL; }
            jp_ws(p);
            if (p->pos >= p->len || p->s[p->pos] != ':') { lean_dec(k); lean_dec(tree); p->depth--; return NULL; }
            p->pos++;
            lean_object * v = jp_parse_val(p);
            if (!v) { lean_dec(k); lean_dec(tree); p->depth--; return NULL; }
            tree = tm_insert(tree, k, v);
            jp_ws(p);
            if (p->pos < p->len && p->s[p->pos] == ',') { p->pos++; continue; }
            if (p->pos < p->len && p->s[p->pos] == '}') { p->pos++; break; }
            lean_dec(tree); p->depth--; return NULL;
        }
        p->depth--;
        lean_object * o = lean_alloc_ctor(5u, 1u, 0u);
        lean_ctor_set(o, 0u, tree);
        return o;
    }
    if (c == '-' || (c >= '0' && c <= '9')) {
        return jp_parse_num(p);
    }
    return NULL;
}

lean_object * l_Lean_Json_parse(lean_object * s) {
    struct mv_jp p;
    p.s = (const uint8_t *)lean_string_cstr(s);
    p.len = lean_string_byte_size(s);
    p.pos = 0u;
    p.depth = 0;
    lean_object * v = jp_parse_val(&p);
    jp_ws(&p);
    lean_dec_ref(s);
    if (!v || p.pos != p.len) {
        if (v) lean_dec(v);
        return except_err("invalid json");
    }
    return except_ok(v);
}
