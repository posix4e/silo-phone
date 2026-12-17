/* Freestanding Lean 4.35.0 C ABI header for Winnow EL1 Unikernel.
 * Extends ln_uk/include/lean/lean.h with Lean 4.35.0 Array, USize, Float,
 * String UTF-8, ByteArray, and Nat runtime ABI required by Winnow & WinnowApp.
 */
#ifndef LEAN_H
#define LEAN_H

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include <limits.h>

#ifdef __cplusplus
extern "C" {
#endif

#define LEAN_EXPORT __attribute__((visibility("hidden")))
#if defined(__aarch64__)
#define LEAN_NO_SIMD_ATTR __attribute__((target("+nofp+nosimd")))
#define LEAN_SECRET_FN_ATTR __attribute__((zero_call_used_regs("used"), target("+nofp+nosimd")))
#elif defined(__x86_64__)
#define LEAN_NO_SIMD_ATTR __attribute__((target("no-sse,no-mmx")))
#define LEAN_SECRET_FN_ATTR __attribute__((zero_call_used_regs("used"), target("no-sse,no-mmx")))
#else
#define LEAN_NO_SIMD_ATTR
#define LEAN_SECRET_FN_ATTR
#endif
#define LEAN_ALWAYS_INLINE __attribute__((always_inline)) LEAN_NO_SIMD_ATTR
#define LEAN_FP_INLINE static inline __attribute__((always_inline))
#define LEAN_CT_INLINE static inline LEAN_ALWAYS_INLINE
#define LEAN_LIKELY(x)   (__builtin_expect(!!(x), 1))
#define LEAN_UNLIKELY(x) (__builtin_expect(!!(x), 0))
#define LEAN_MAX_CTOR_TAG 243
#define LEAN_CLOSURE_TAG  245
#define LEAN_ARRAY_TAG    246
#define LEAN_SARRAY_TAG   248
#define LEAN_SCALAR_ARRAY_TAG 248u
#define LEAN_STRING_TAG   249
#define LEAN_REF_TAG      251
#define LEAN_EXTERNAL_TAG 254
#define LEAN_SECRET_BUF_TAG 254u

#define LEAN_MAX_SMALL_OBJECT_SIZE 4096u
#define LEAN_LINEAR_MARK_MASK      0x80u

typedef struct {
    int      m_rc;
    unsigned m_cs_sz:16;
    unsigned m_other:8;
    unsigned m_tag:8;
} lean_object;

typedef lean_object * lean_obj_arg;
typedef lean_object * b_lean_obj_arg;
typedef lean_object * u_lean_obj_arg;
typedef lean_object * lean_obj_res;
typedef lean_object * b_lean_obj_res;

#if defined(__GNUC__) || defined(__clang__)
#define LEAN_MAY_ALIAS __attribute__((__may_alias__))
#else
#define LEAN_MAY_ALIAS
#endif

typedef uint64_t LEAN_MAY_ALIAS lean_stack_word_t;

#define LEAN_STACK_CTOR_WORDS(num_ptr_words, scalar_sz) \
    (((sizeof(void*) * (size_t)(num_ptr_words) + (size_t)(scalar_sz)) + 7u) / 8u)

#define LEAN_STACK_CTOR(name, num_ptr_words, scalar_sz) \
    struct { lean_object m_header; lean_stack_word_t m_data[LEAN_STACK_CTOR_WORDS(num_ptr_words, scalar_sz)]; } name

LEAN_CT_INLINE void lean_set_non_heap_header(lean_object * o, size_t sz, unsigned tag, unsigned other) {
    o->m_rc = 0;
    o->m_cs_sz = (unsigned)sz;
    o->m_other = other;
    o->m_tag = tag;
}

LEAN_CT_INLINE void lean_set_non_heap_header_for_big(lean_object * o, unsigned tag, unsigned other) {
    lean_set_non_heap_header(o, 1u, tag, other);
}

LEAN_CT_INLINE lean_object * lean_init_stack_ctor(lean_object * o, size_t total_sz, unsigned tag, unsigned num_objs) {
    lean_set_non_heap_header(o, total_sz, tag, num_objs);
    return o;
}

typedef struct {
    lean_object   m_header;
    lean_object * m_objs[];
} lean_ctor_object;

typedef struct {
    lean_object   m_header;
    size_t        m_size;
    size_t        m_capacity;
    lean_object * m_data[];
} lean_array_object;

typedef struct {
    lean_object   m_header;
    size_t        m_size;
    size_t        m_capacity;
    uint8_t       m_data[];
} lean_sarray_object;

typedef struct {
    lean_object m_header;
    size_t      m_size;
    size_t      m_capacity;
    size_t      m_length;
    char        m_data[];
} lean_string_object;

typedef struct {
    lean_object   m_header;
    void *        m_fun;
    uint16_t      m_arity;
    uint16_t      m_num_fixed;
    lean_object * m_objs[];
} lean_closure_object;

typedef struct {
    lean_object   m_header;
    lean_object * m_value;
} lean_ref_object;

typedef struct {
    uint8_t state;
    uint8_t lock;
} lean_once_cell_t;

#define LEAN_ONCE_CELL_INITIALIZER { 0, 0 }

/* Freestanding Unikernel heap lifecycle + telemetry */
void   ln_uk_heap_init(uintptr_t start, uintptr_t end);
size_t ln_uk_heap_live_bytes(void);
size_t ln_uk_heap_peak_bytes(void);

/* Scalar & header helpers */
static inline LEAN_ALWAYS_INLINE uint8_t lean_is_scalar(const lean_object * o) {
    return (((size_t)o) & 1u) == 1u;
}
static inline LEAN_ALWAYS_INLINE lean_object * lean_box(size_t n) {
    return (lean_object *)((n << 1) | 1u);
}
static inline LEAN_ALWAYS_INLINE size_t lean_unbox(const lean_object * o) {
    return ((size_t)o) >> 1;
}
static inline LEAN_ALWAYS_INLINE unsigned lean_obj_tag(const lean_object * o) {
    if (LEAN_LIKELY(lean_is_scalar(o))) return (unsigned)lean_unbox(o);
    return o->m_tag;
}
static inline LEAN_ALWAYS_INLINE unsigned lean_ptr_tag(const lean_object * o) {
    return o->m_tag;
}
static inline LEAN_ALWAYS_INLINE void lean_set_st_header(lean_object * o, unsigned tag, unsigned other) {
    o->m_rc = 1;
    o->m_cs_sz = 0;
    o->m_other = other;
    o->m_tag = tag;
}
static inline LEAN_ALWAYS_INLINE bool lean_is_persistent(const lean_object * o) {
    return o->m_rc == 0;
}
static inline LEAN_ALWAYS_INLINE bool lean_is_st(const lean_object * o) {
    return o->m_rc > 0;
}
static inline LEAN_ALWAYS_INLINE bool lean_is_exclusive(const lean_object * o) {
    return o->m_rc == 1;
}
static inline LEAN_ALWAYS_INLINE lean_ctor_object * lean_to_ctor(lean_object * o) {
    return (lean_ctor_object *)o;
}
static inline LEAN_ALWAYS_INLINE const lean_ctor_object * lean_to_ctor_c(const lean_object * o) {
    return (const lean_ctor_object *)o;
}
static inline LEAN_ALWAYS_INLINE lean_closure_object * lean_to_closure(lean_object * o) {
    return (lean_closure_object *)o;
}
static inline LEAN_ALWAYS_INLINE lean_array_object * lean_to_array(lean_object * o) {
    return (lean_array_object *)o;
}
static inline LEAN_ALWAYS_INLINE lean_string_object * lean_to_string(lean_object * o) {
    return (lean_string_object *)o;
}
static inline LEAN_ALWAYS_INLINE lean_ref_object * lean_to_ref(lean_object * o) {
    return (lean_ref_object *)o;
}
static inline LEAN_ALWAYS_INLINE unsigned lean_ctor_num_objs(const lean_object * o) {
    return lean_to_ctor_c(o)->m_header.m_other;
}
static inline LEAN_ALWAYS_INLINE lean_object ** lean_ctor_obj_cptr(lean_object * o) {
    return lean_to_ctor(o)->m_objs;
}
static inline LEAN_ALWAYS_INLINE lean_object * const * lean_ctor_obj_cptr_c(const lean_object * o) {
    return lean_to_ctor_c(o)->m_objs;
}

/* Allocator & Perceus RC */
void *        ln_uk_alloc_bytes(size_t sz);
void          ln_uk_free_bytes(void * p, size_t sz);
void          lean_del_object(lean_object * o);
void          lean_dec_ref_cold(lean_object * o);
lean_object * lean_mark_persistent(lean_object * o);
void          lean_internal_panic(const char * msg) __attribute__((noreturn));
void          lean_internal_panic_out_of_memory(void) __attribute__((noreturn));

static inline LEAN_ALWAYS_INLINE void lean_free_small_object(lean_object * o) {
    lean_del_object(o);
}
static inline LEAN_ALWAYS_INLINE void lean_inc_ref(lean_object * o) {
    if (LEAN_LIKELY(o->m_rc > 0)) o->m_rc++;
}
static inline LEAN_ALWAYS_INLINE void lean_inc_ref_n(lean_object * o, size_t n) {
    if (LEAN_LIKELY(o->m_rc > 0)) o->m_rc += (int)n;
}
static inline LEAN_ALWAYS_INLINE void lean_dec_ref(lean_object * o) {
    if (LEAN_LIKELY(o->m_rc > 1)) {
        o->m_rc--;
    } else if (o->m_rc == 1) {
        lean_dec_ref_cold(o);
    }
}
static inline LEAN_ALWAYS_INLINE void lean_inc(lean_object * o) {
    if (!lean_is_scalar(o)) lean_inc_ref(o);
}
static inline LEAN_ALWAYS_INLINE void lean_inc_n(lean_object * o, size_t n) {
    if (!lean_is_scalar(o)) lean_inc_ref_n(o, n);
}
static inline LEAN_ALWAYS_INLINE void lean_dec(lean_object * o) {
    if (!lean_is_scalar(o)) lean_dec_ref(o);
}

/* Constructors */
static inline LEAN_ALWAYS_INLINE lean_object * lean_alloc_ctor(unsigned tag, unsigned num_objs, unsigned scalar_sz) {
    size_t sz = sizeof(lean_ctor_object) + sizeof(void *) * (size_t)num_objs + (size_t)scalar_sz;
    lean_ctor_object * o = (lean_ctor_object *)ln_uk_alloc_bytes(sz);
    o->m_header.m_rc = 1;
    o->m_header.m_cs_sz = (sz <= 65535u) ? (unsigned)sz : 0u;
    o->m_header.m_other = num_objs;
    o->m_header.m_tag = tag;
    return (lean_object *)o;
}
static inline LEAN_ALWAYS_INLINE lean_object * lean_ctor_get(b_lean_obj_arg o, unsigned i) {
    return lean_ctor_obj_cptr(o)[i];
}
static inline LEAN_ALWAYS_INLINE void lean_ctor_set(b_lean_obj_arg o, unsigned i, lean_obj_arg v) {
    lean_ctor_obj_cptr(o)[i] = v;
}
static inline LEAN_ALWAYS_INLINE void lean_ctor_set_tag(b_lean_obj_arg o, uint8_t new_tag) {
    o->m_tag = new_tag;
}
static inline LEAN_ALWAYS_INLINE void lean_ctor_release(b_lean_obj_arg o, unsigned i) {
    lean_object ** objs = lean_ctor_obj_cptr(o);
    lean_dec(objs[i]);
    objs[i] = lean_box(0);
}
static inline LEAN_ALWAYS_INLINE void lean_dec_ref_known(lean_object * o, unsigned objs) {
    if (lean_is_exclusive(o)) {
        for (unsigned i = 0u; i < objs; i++) {
            lean_dec(lean_ctor_get(o, i));
        }
        lean_del_object(o);
    } else {
        lean_dec_ref(o);
    }
}
static inline LEAN_ALWAYS_INLINE uint8_t lean_strict_or(uint8_t b1, uint8_t b2) {
    return b1 || b2;
}
static inline LEAN_ALWAYS_INLINE uint8_t lean_strict_and(uint8_t b1, uint8_t b2) {
    return b1 && b2;
}
static inline LEAN_ALWAYS_INLINE uint8_t lean_ctor_get_uint8(b_lean_obj_arg o, unsigned off) {
    return *((const uint8_t *)lean_ctor_obj_cptr(o) + off);
}
static inline LEAN_ALWAYS_INLINE uint16_t lean_ctor_get_uint16(b_lean_obj_arg o, unsigned off) {
    return *(const uint16_t *)((const uint8_t *)lean_ctor_obj_cptr(o) + off);
}
static inline LEAN_ALWAYS_INLINE uint32_t lean_ctor_get_uint32(b_lean_obj_arg o, unsigned off) {
    return *(const uint32_t *)((const uint8_t *)lean_ctor_obj_cptr(o) + off);
}
static inline LEAN_ALWAYS_INLINE uint64_t lean_ctor_get_uint64(b_lean_obj_arg o, unsigned off) {
    return *(const uint64_t *)((const uint8_t *)lean_ctor_obj_cptr(o) + off);
}
static inline LEAN_ALWAYS_INLINE size_t lean_ctor_get_usize(b_lean_obj_arg o, unsigned i) {
    return *((const size_t *)(lean_ctor_obj_cptr(o) + i));
}
static inline LEAN_ALWAYS_INLINE double lean_ctor_get_float(b_lean_obj_arg o, unsigned off) {
    return *(const double *)((const uint8_t *)lean_ctor_obj_cptr(o) + off);
}
static inline LEAN_ALWAYS_INLINE void lean_ctor_set_uint8(b_lean_obj_arg o, unsigned off, uint8_t v) {
    *((uint8_t *)lean_ctor_obj_cptr(o) + off) = v;
}
static inline LEAN_ALWAYS_INLINE void lean_ctor_set_uint16(b_lean_obj_arg o, unsigned off, uint16_t v) {
    *(uint16_t *)((uint8_t *)lean_ctor_obj_cptr(o) + off) = v;
}
static inline LEAN_ALWAYS_INLINE void lean_ctor_set_uint32(b_lean_obj_arg o, unsigned off, uint32_t v) {
    *(uint32_t *)((uint8_t *)lean_ctor_obj_cptr(o) + off) = v;
}
static inline LEAN_ALWAYS_INLINE void lean_ctor_set_uint64(b_lean_obj_arg o, unsigned off, uint64_t v) {
    *(uint64_t *)((uint8_t *)lean_ctor_obj_cptr(o) + off) = v;
}
static inline LEAN_ALWAYS_INLINE void lean_ctor_set_usize(b_lean_obj_arg o, unsigned i, size_t v) {
    *((size_t *)(lean_ctor_obj_cptr(o) + i)) = v;
}
static inline LEAN_ALWAYS_INLINE void lean_ctor_set_float(b_lean_obj_arg o, unsigned off, double v) {
    *(double *)((uint8_t *)lean_ctor_obj_cptr(o) + off) = v;
}

/* Closures */
static inline LEAN_ALWAYS_INLINE lean_object * lean_alloc_closure(void * fun, unsigned arity, unsigned num_fixed) {
    size_t sz = sizeof(lean_closure_object) + sizeof(void *) * (size_t)num_fixed;
    lean_closure_object * o = (lean_closure_object *)ln_uk_alloc_bytes(sz);
    o->m_header.m_rc = 1;
    o->m_header.m_cs_sz = (sz <= 65535u) ? (unsigned)sz : 0u;
    o->m_header.m_other = 0;
    o->m_header.m_tag = LEAN_CLOSURE_TAG;
    o->m_fun = fun;
    o->m_arity = (uint16_t)arity;
    o->m_num_fixed = (uint16_t)num_fixed;
    return (lean_object *)o;
}
static inline LEAN_ALWAYS_INLINE void lean_closure_set(b_lean_obj_arg o, unsigned i, lean_obj_arg v) {
    lean_to_closure(o)->m_objs[i] = v;
}
static inline LEAN_ALWAYS_INLINE lean_object * lean_closure_get(b_lean_obj_arg o, unsigned i) {
    return lean_to_closure(o)->m_objs[i];
}
static inline LEAN_ALWAYS_INLINE unsigned lean_closure_num_fixed(lean_object * o) {
    return lean_to_closure(o)->m_num_fixed;
}
static inline LEAN_ALWAYS_INLINE unsigned lean_closure_arity(lean_object * o) {
    return lean_to_closure(o)->m_arity;
}
static inline LEAN_ALWAYS_INLINE void * lean_closure_fun(lean_object * o) {
    return lean_to_closure(o)->m_fun;
}
static inline LEAN_ALWAYS_INLINE lean_object ** lean_closure_arg_cptr(lean_object * o) {
    return lean_to_closure(o)->m_objs;
}

lean_object * lean_apply_1(lean_object * f, lean_object * a1);
lean_object * lean_apply_2(lean_object * f, lean_object * a1, lean_object * a2);
lean_object * lean_apply_3(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3);
lean_object * lean_apply_4(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3, lean_object * a4);
lean_object * lean_apply_5(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3, lean_object * a4, lean_object * a5);
lean_object * lean_apply_6(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3, lean_object * a4, lean_object * a5, lean_object * a6);
lean_object * lean_apply_7(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3, lean_object * a4, lean_object * a5, lean_object * a6, lean_object * a7);
lean_object * lean_apply_8(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3, lean_object * a4, lean_object * a5, lean_object * a6, lean_object * a7, lean_object * a8);
lean_object * lean_apply_9(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3, lean_object * a4, lean_object * a5, lean_object * a6, lean_object * a7, lean_object * a8, lean_object * a9);
lean_object * lean_apply_10(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3, lean_object * a4, lean_object * a5, lean_object * a6, lean_object * a7, lean_object * a8, lean_object * a9, lean_object * a10);
lean_object * lean_apply_11(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3, lean_object * a4, lean_object * a5, lean_object * a6, lean_object * a7, lean_object * a8, lean_object * a9, lean_object * a10, lean_object * a11);
lean_object * lean_apply_12(lean_object * f, lean_object * a1, lean_object * a2, lean_object * a3, lean_object * a4, lean_object * a5, lean_object * a6, lean_object * a7, lean_object * a8, lean_object * a9, lean_object * a10, lean_object * a11, lean_object * a12);
lean_object * lean_apply_n(lean_object * f, unsigned n, lean_object ** args);
lean_object * lean_apply_m(lean_object * f, unsigned n, lean_object ** args);

/* Arrays */
lean_obj_res lean_mk_empty_array_with_capacity(b_lean_obj_arg cap);
lean_obj_res lean_mk_array(lean_obj_arg n, lean_obj_arg v);
lean_obj_res lean_array_push(lean_obj_arg a, lean_obj_arg v);
lean_obj_res lean_array_to_list(lean_obj_arg a);
lean_obj_res lean_copy_expand_array(lean_obj_arg a, bool expand);
lean_obj_res lean_array_get_panic(lean_obj_arg def_val);
lean_obj_res lean_array_set_panic(lean_obj_arg a, lean_obj_arg v);

static inline LEAN_ALWAYS_INLINE lean_object ** lean_array_cptr(lean_object * a) {
    return ((lean_array_object *)a)->m_data;
}
static inline LEAN_ALWAYS_INLINE size_t lean_array_size(b_lean_obj_arg a) {
    return ((const lean_array_object *)a)->m_size;
}
static inline LEAN_ALWAYS_INLINE size_t lean_array_capacity(b_lean_obj_arg a) {
    return ((const lean_array_object *)a)->m_capacity;
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_array_get_size(b_lean_obj_arg a) {
    return lean_box(lean_array_size(a));
}
static inline LEAN_ALWAYS_INLINE b_lean_obj_res lean_array_uget_borrowed(b_lean_obj_arg a, size_t i) {
    return ((const lean_array_object *)a)->m_data[i];
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_array_uget(b_lean_obj_arg a, size_t i) {
    lean_object * r = lean_array_uget_borrowed(a, i);
    lean_inc(r);
    return r;
}
static inline LEAN_ALWAYS_INLINE b_lean_obj_res lean_array_fget_borrowed(b_lean_obj_arg a, b_lean_obj_arg i) {
    return ((const lean_array_object *)a)->m_data[lean_unbox(i)];
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_array_fget(b_lean_obj_arg a, b_lean_obj_arg i) {
    return lean_array_uget(a, lean_unbox(i));
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_array_get(lean_obj_arg def_val, b_lean_obj_arg a, b_lean_obj_arg i) {
    if (lean_is_scalar(i)) {
        size_t idx = lean_unbox(i);
        if (idx < lean_array_size(a)) {
            lean_dec(def_val);
            return lean_array_uget(a, idx);
        }
    }
    return def_val;
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_array_get_core(b_lean_obj_arg a, size_t i) {
    return lean_array_uget(a, i);
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_ensure_exclusive_array(lean_obj_arg a) {
    if (lean_is_exclusive(a)) return a;
    return lean_copy_expand_array(a, false);
}
static inline LEAN_ALWAYS_INLINE void lean_array_set_size(u_lean_obj_arg a, size_t sz) {
    lean_to_array(a)->m_size = sz;
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_array_uset(lean_obj_arg a, size_t i, lean_obj_arg v) {
    lean_obj_res r = lean_ensure_exclusive_array(a);
    lean_object ** data = lean_array_cptr(r);
    lean_dec(data[i]);
    data[i] = v;
    return r;
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_array_fset(lean_obj_arg a, b_lean_obj_arg i, lean_obj_arg v) {
    return lean_array_uset(a, lean_unbox(i), v);
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_array_set(lean_obj_arg a, b_lean_obj_arg i, lean_obj_arg v) {
    if (lean_is_scalar(i)) {
        size_t idx = lean_unbox(i);
        if (idx < lean_array_size(a)) return lean_array_uset(a, idx, v);
    }
    lean_dec(v);
    return a;
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_array_uswap(lean_obj_arg a, size_t i, size_t j) {
    if (i == j) return a;
    lean_obj_res r = lean_ensure_exclusive_array(a);
    lean_object ** data = lean_array_cptr(r);
    lean_object * tmp = data[i];
    data[i] = data[j];
    data[j] = tmp;
    return r;
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_array_fswap(lean_obj_arg a, b_lean_obj_arg i, b_lean_obj_arg j) {
    return lean_array_uswap(a, lean_unbox(i), lean_unbox(j));
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_array_swap(lean_obj_arg a, b_lean_obj_arg i, b_lean_obj_arg j) {
    if (lean_is_scalar(i) && lean_is_scalar(j)) {
        size_t ii = lean_unbox(i), jj = lean_unbox(j), sz = lean_array_size(a);
        if (ii < sz && jj < sz) return lean_array_uswap(a, ii, jj);
    }
    return a;
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_array_pop(lean_obj_arg a) {
    lean_obj_res r = lean_ensure_exclusive_array(a);
    size_t sz = lean_array_size(r);
    if (sz == 0u) return r;
    lean_object ** data = lean_array_cptr(r);
    lean_dec(data[sz - 1u]);
    data[sz - 1u] = lean_box(0);
    lean_to_array(r)->m_size = sz - 1u;
    return r;
}

/* Scalar arrays & ByteArray */
static inline LEAN_ALWAYS_INLINE lean_sarray_object * lean_to_sarray(lean_object * o) {
    return (lean_sarray_object *)o;
}
static inline LEAN_ALWAYS_INLINE const lean_sarray_object * lean_to_sarray_c(const lean_object * o) {
    return (const lean_sarray_object *)o;
}
static inline LEAN_ALWAYS_INLINE size_t lean_sarray_size(b_lean_obj_arg o) {
    return lean_to_sarray_c(o)->m_size;
}
static inline LEAN_ALWAYS_INLINE size_t lean_sarray_capacity(b_lean_obj_arg o) {
    return lean_to_sarray_c(o)->m_capacity;
}
static inline LEAN_ALWAYS_INLINE uint8_t * lean_sarray_cptr(lean_object * o) {
    return lean_to_sarray(o)->m_data;
}
static inline LEAN_ALWAYS_INLINE unsigned lean_sarray_elem_size(b_lean_obj_arg o) {
    return o->m_other & (unsigned)(~LEAN_LINEAR_MARK_MASK);
}
static inline LEAN_ALWAYS_INLINE void lean_sarray_set_size(u_lean_obj_arg o, size_t sz) {
    lean_to_sarray(o)->m_size = sz;
}
lean_obj_res lean_alloc_sarray(unsigned elem_size, size_t size, size_t capacity);
lean_obj_res lean_copy_sarray(lean_obj_arg a, size_t cap);
lean_obj_res lean_byte_array_copy(lean_obj_arg a);
lean_obj_res lean_byte_array_push(lean_obj_arg a, uint8_t b);
lean_obj_res lean_byte_array_mk(lean_obj_arg a);
lean_obj_res lean_byte_array_data(lean_obj_arg a);
lean_obj_res lean_byte_array_copy_slice(b_lean_obj_arg src, b_lean_obj_arg soff, lean_obj_arg dst, b_lean_obj_arg doff, b_lean_obj_arg len, uint8_t exact);
uint64_t     lean_byte_array_hash(b_lean_obj_arg a);

static inline LEAN_ALWAYS_INLINE bool lean_sarray_eq(b_lean_obj_arg a1, b_lean_obj_arg a2) {
    if (a1 == a2) return true;
    size_t sz = lean_sarray_size(a1);
    if (sz != lean_sarray_size(a2)) return false;
    unsigned esz = lean_sarray_elem_size(a1);
    const uint8_t * p1 = ((const lean_sarray_object *)a1)->m_data;
    const uint8_t * p2 = ((const lean_sarray_object *)a2)->m_data;
    for (size_t i = 0u; i < sz * (size_t)esz; i++) {
        if (p1[i] != p2[i]) return false;
    }
    return true;
}
static inline LEAN_ALWAYS_INLINE uint8_t lean_sarray_dec_eq(b_lean_obj_arg a1, b_lean_obj_arg a2) {
    return lean_sarray_eq(a1, a2) ? 1u : 0u;
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_copy_byte_array(lean_obj_arg a) {
    return lean_byte_array_copy(a);
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_sarray_ensure_exclusive(lean_obj_arg a) {
    if (lean_is_exclusive(a)) return a;
    return lean_byte_array_copy(a);
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_mk_empty_byte_array(b_lean_obj_arg capacity) {
    if (!lean_is_scalar(capacity)) lean_internal_panic_out_of_memory();
    return lean_alloc_sarray(1u, 0u, lean_unbox(capacity));
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_byte_array_size(b_lean_obj_arg a) {
    return lean_box(lean_sarray_size(a));
}
static inline LEAN_ALWAYS_INLINE uint8_t lean_byte_array_uget(b_lean_obj_arg a, size_t i) {
    return lean_sarray_cptr(a)[i];
}
static inline LEAN_ALWAYS_INLINE uint8_t lean_byte_array_get(b_lean_obj_arg a, b_lean_obj_arg i) {
    if (lean_is_scalar(i)) {
        size_t idx = lean_unbox(i);
        return (idx < lean_sarray_size(a)) ? lean_byte_array_uget(a, idx) : 0u;
    }
    return 0u;
}
static inline LEAN_ALWAYS_INLINE uint8_t lean_byte_array_fget(b_lean_obj_arg a, b_lean_obj_arg i) {
    return lean_byte_array_uget(a, lean_unbox(i));
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_byte_array_uset(lean_obj_arg a, size_t i, uint8_t v) {
    lean_obj_res r = lean_sarray_ensure_exclusive(a);
    lean_sarray_cptr(r)[i] = v;
    return r;
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_byte_array_set(lean_obj_arg a, b_lean_obj_arg i, uint8_t b) {
    if (!lean_is_scalar(i)) return a;
    size_t idx = lean_unbox(i);
    if (idx >= lean_sarray_size(a)) return a;
    return lean_byte_array_uset(a, idx, b);
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_byte_array_fset(lean_obj_arg a, b_lean_obj_arg i, uint8_t b) {
    return lean_byte_array_uset(a, lean_unbox(i), b);
}

/* Strings */
lean_obj_res lean_mk_string_from_bytes(const char * s, size_t sz);
lean_obj_res lean_mk_string(const char * s);
lean_obj_res lean_string_append(lean_obj_arg s1, b_lean_obj_arg s2);
lean_obj_res lean_string_mk(lean_obj_arg cs);
lean_obj_res lean_string_data(lean_obj_arg s);
lean_obj_res lean_string_to_utf8(b_lean_obj_arg s);
uint8_t      lean_string_validate_utf8(b_lean_obj_arg a);
lean_obj_res lean_string_from_utf8_unchecked(lean_obj_arg a);
uint8_t      lean_string_dec_eq(b_lean_obj_arg s1, b_lean_obj_arg s2);
uint8_t      lean_string_dec_lt(b_lean_obj_arg s1, b_lean_obj_arg s2);
uint8_t      lean_string_memcmp(b_lean_obj_arg s1, b_lean_obj_arg s2, b_lean_obj_arg lstart, b_lean_obj_arg rstart, b_lean_obj_arg len);
uint64_t     lean_string_hash(b_lean_obj_arg s);
lean_obj_res lean_string_push(lean_obj_arg s, uint32_t c);
uint32_t     lean_string_utf8_get(b_lean_obj_arg s, b_lean_obj_arg i);
uint32_t     lean_string_utf8_get_fast(b_lean_obj_arg s, b_lean_obj_arg i);
lean_obj_res lean_string_utf8_next(b_lean_obj_arg s, b_lean_obj_arg i);
lean_obj_res lean_string_utf8_next_fast(b_lean_obj_arg s, b_lean_obj_arg i);
lean_obj_res lean_string_utf8_prev(b_lean_obj_arg s, b_lean_obj_arg i);
lean_obj_res lean_string_utf8_set(lean_obj_arg s, b_lean_obj_arg i, uint32_t c);
lean_obj_res lean_string_utf8_extract(b_lean_obj_arg s, b_lean_obj_arg b, b_lean_obj_arg e);

static inline LEAN_ALWAYS_INLINE const char * lean_string_cstr(b_lean_obj_arg o) {
    return ((const lean_string_object *)o)->m_data;
}
static inline LEAN_ALWAYS_INLINE size_t lean_string_size(b_lean_obj_arg o) {
    return ((const lean_string_object *)o)->m_size;
}
static inline LEAN_ALWAYS_INLINE size_t lean_string_byte_size(b_lean_obj_arg o) {
    return lean_string_size(o) - 1u;
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_string_utf8_byte_size(b_lean_obj_arg o) {
    return lean_box(lean_string_byte_size(o));
}
static inline LEAN_ALWAYS_INLINE uint8_t lean_string_utf8_at_end(b_lean_obj_arg o, b_lean_obj_arg i) {
    return (!lean_is_scalar(i) || lean_unbox(i) >= lean_string_byte_size(o)) ? 1u : 0u;
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_string_length(b_lean_obj_arg o) {
    return lean_box(((const lean_string_object *)o)->m_length);
}
static inline LEAN_ALWAYS_INLINE uint8_t lean_string_get_byte_fast(b_lean_obj_arg s, b_lean_obj_arg i) {
    return (uint8_t)lean_string_cstr(s)[lean_unbox(i)];
}

/* Nat (63-bit tagged scalar UI/wallet domain) */
#define LEAN_MAX_SMALL_NAT (((size_t)1 << 63) - 1u)
lean_obj_res lean_cstr_to_nat(const char * n);
lean_obj_res lean_nat_pow(b_lean_obj_arg a, b_lean_obj_arg b);

static inline LEAN_ALWAYS_INLINE lean_obj_res lean_unsigned_to_nat(unsigned n) {
    return lean_box((size_t)n);
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_usize_to_nat(size_t n) {
    return lean_box(n & LEAN_MAX_SMALL_NAT);
}
static inline LEAN_ALWAYS_INLINE size_t lean_usize_of_nat(b_lean_obj_arg n) {
    return lean_unbox(n);
}
static inline LEAN_ALWAYS_INLINE size_t lean_usize_of_nat_mk(lean_obj_arg n) {
    return lean_unbox(n);
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_nat_add(b_lean_obj_arg a, b_lean_obj_arg b) {
    return lean_box(lean_unbox(a) + lean_unbox(b));
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_nat_sub(b_lean_obj_arg a, b_lean_obj_arg b) {
    size_t x = lean_unbox(a), y = lean_unbox(b);
    return lean_box(x > y ? x - y : 0u);
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_nat_mul(b_lean_obj_arg a, b_lean_obj_arg b) {
    return lean_box(lean_unbox(a) * lean_unbox(b));
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_nat_div(b_lean_obj_arg a, b_lean_obj_arg b) {
    size_t y = lean_unbox(b);
    return lean_box(y == 0u ? 0u : lean_unbox(a) / y);
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_nat_mod(b_lean_obj_arg a, b_lean_obj_arg b) {
    size_t y = lean_unbox(b);
    return lean_box(y == 0u ? lean_unbox(a) : lean_unbox(a) % y);
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_nat_land(b_lean_obj_arg a, b_lean_obj_arg b) {
    return lean_box(lean_unbox(a) & lean_unbox(b));
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_nat_lor(b_lean_obj_arg a, b_lean_obj_arg b) {
    return lean_box(lean_unbox(a) | lean_unbox(b));
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_nat_xor(b_lean_obj_arg a, b_lean_obj_arg b) {
    return lean_box(lean_unbox(a) ^ lean_unbox(b));
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_nat_shiftl(b_lean_obj_arg a, b_lean_obj_arg b) {
    size_t s = lean_unbox(b);
    return (s >= 63u) ? lean_box(0u) : lean_box((lean_unbox(a) << s) & LEAN_MAX_SMALL_NAT);
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_nat_shiftr(b_lean_obj_arg a, b_lean_obj_arg b) {
    size_t s = lean_unbox(b);
    return (s >= 63u) ? lean_box(0u) : lean_box(lean_unbox(a) >> s);
}
static inline LEAN_ALWAYS_INLINE uint8_t lean_nat_dec_eq(b_lean_obj_arg a, b_lean_obj_arg b) {
    return lean_unbox(a) == lean_unbox(b);
}
static inline LEAN_ALWAYS_INLINE uint8_t lean_nat_dec_lt(b_lean_obj_arg a, b_lean_obj_arg b) {
    return lean_unbox(a) < lean_unbox(b);
}
static inline LEAN_ALWAYS_INLINE uint8_t lean_nat_dec_le(b_lean_obj_arg a, b_lean_obj_arg b) {
    return lean_unbox(a) <= lean_unbox(b);
}

/* Int */
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_int64_to_int(int64_t n) {
    return (lean_object *)(((uintptr_t)n << 1) | 1u);
}
static inline LEAN_ALWAYS_INLINE int64_t lean_scalar_to_int64(b_lean_obj_arg o) {
    return (int64_t)((intptr_t)o >> 1);
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_nat_to_int(lean_obj_arg a) {
    return lean_int64_to_int((int64_t)lean_unbox(a));
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_int_neg(b_lean_obj_arg a) {
    return lean_int64_to_int(-lean_scalar_to_int64(a));
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_int_add(b_lean_obj_arg a, b_lean_obj_arg b) {
    return lean_int64_to_int(lean_scalar_to_int64(a) + lean_scalar_to_int64(b));
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_int_sub(b_lean_obj_arg a, b_lean_obj_arg b) {
    return lean_int64_to_int(lean_scalar_to_int64(a) - lean_scalar_to_int64(b));
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_int_mul(b_lean_obj_arg a, b_lean_obj_arg b) {
    return lean_int64_to_int(lean_scalar_to_int64(a) * lean_scalar_to_int64(b));
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_int_div(b_lean_obj_arg a, b_lean_obj_arg b) {
    int64_t y = lean_scalar_to_int64(b);
    return lean_int64_to_int(y == 0 ? 0 : lean_scalar_to_int64(a) / y);
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_int_mod(b_lean_obj_arg a, b_lean_obj_arg b) {
    int64_t y = lean_scalar_to_int64(b);
    return lean_int64_to_int(y == 0 ? lean_scalar_to_int64(a) : lean_scalar_to_int64(a) % y);
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_nat_abs(b_lean_obj_arg a) {
    int64_t v = lean_scalar_to_int64(a);
    return lean_box((size_t)(v < 0 ? -v : v));
}
static inline LEAN_ALWAYS_INLINE uint8_t lean_int_dec_eq(b_lean_obj_arg a, b_lean_obj_arg b) {
    return lean_scalar_to_int64(a) == lean_scalar_to_int64(b);
}
static inline LEAN_ALWAYS_INLINE uint8_t lean_int_dec_lt(b_lean_obj_arg a, b_lean_obj_arg b) {
    return lean_scalar_to_int64(a) < lean_scalar_to_int64(b);
}
static inline LEAN_ALWAYS_INLINE uint8_t lean_int_dec_le(b_lean_obj_arg a, b_lean_obj_arg b) {
    return lean_scalar_to_int64(a) <= lean_scalar_to_int64(b);
}

/* Fixed-width integer ops */
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_box_usize(size_t v) {
    lean_obj_res r = lean_alloc_ctor(0, 0, sizeof(size_t));
    lean_ctor_set_usize(r, 0, v);
    return r;
}
static inline LEAN_ALWAYS_INLINE size_t lean_unbox_usize(b_lean_obj_arg o) { return lean_ctor_get_usize(o, 0); }
static inline LEAN_ALWAYS_INLINE size_t lean_usize_add(size_t a, size_t b) { return a + b; }
static inline LEAN_ALWAYS_INLINE size_t lean_usize_sub(size_t a, size_t b) { return a - b; }
static inline LEAN_ALWAYS_INLINE size_t lean_usize_mul(size_t a, size_t b) { return a * b; }
static inline LEAN_ALWAYS_INLINE size_t lean_usize_div(size_t a, size_t b) { return b == 0u ? 0u : a / b; }
static inline LEAN_ALWAYS_INLINE size_t lean_usize_mod(size_t a, size_t b) { return b == 0u ? a : a % b; }
static inline LEAN_ALWAYS_INLINE size_t lean_usize_land(size_t a, size_t b) { return a & b; }
static inline LEAN_ALWAYS_INLINE size_t lean_usize_lor(size_t a, size_t b) { return a | b; }
static inline LEAN_ALWAYS_INLINE size_t lean_usize_xor(size_t a, size_t b) { return a ^ b; }
static inline LEAN_ALWAYS_INLINE size_t lean_usize_shift_left(size_t a, size_t b) { return a << (b & 63u); }
static inline LEAN_ALWAYS_INLINE size_t lean_usize_shift_right(size_t a, size_t b) { return a >> (b & 63u); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_usize_dec_lt(size_t a, size_t b) { return a < b; }
static inline LEAN_ALWAYS_INLINE uint8_t lean_usize_dec_le(size_t a, size_t b) { return a <= b; }
static inline LEAN_ALWAYS_INLINE uint8_t lean_usize_dec_eq(size_t a, size_t b) { return a == b; }
static inline LEAN_ALWAYS_INLINE uint64_t lean_usize_to_uint64(size_t a) { return (uint64_t)a; }
static inline LEAN_ALWAYS_INLINE uint32_t lean_usize_to_uint32(size_t a) { return (uint32_t)a; }
static inline LEAN_ALWAYS_INLINE size_t lean_uint64_to_usize(uint64_t a) { return (size_t)a; }
static inline LEAN_ALWAYS_INLINE size_t lean_uint32_to_usize(uint32_t a) { return (size_t)a; }

static inline LEAN_ALWAYS_INLINE uint8_t lean_uint8_of_nat(b_lean_obj_arg a) { return (uint8_t)lean_unbox(a); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint8_of_nat_mk(lean_obj_arg a) { return (uint8_t)lean_unbox(a); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_nat_to_uint8(b_lean_obj_arg a) { return (uint8_t)lean_unbox(a); }
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_uint8_to_nat(uint8_t a) { return lean_box((size_t)a); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint8_add(uint8_t a, uint8_t b) { return (uint8_t)(a + b); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint8_sub(uint8_t a, uint8_t b) { return (uint8_t)(a - b); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint8_mul(uint8_t a, uint8_t b) { return (uint8_t)(a * b); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint8_div(uint8_t a, uint8_t b) { return b == 0u ? 0u : (uint8_t)(a / b); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint8_mod(uint8_t a, uint8_t b) { return b == 0u ? a : (uint8_t)(a % b); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint8_land(uint8_t a, uint8_t b) { return (uint8_t)(a & b); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint8_lor(uint8_t a, uint8_t b) { return (uint8_t)(a | b); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint8_xor(uint8_t a, uint8_t b) { return (uint8_t)(a ^ b); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint8_complement(uint8_t a) { return (uint8_t)(~a); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint8_shift_left(uint8_t a, uint8_t b) { return (uint8_t)(a << (b & 7u)); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint8_shift_right(uint8_t a, uint8_t b) { return (uint8_t)(a >> (b & 7u)); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint8_dec_eq(uint8_t a, uint8_t b) { return a == b; }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint8_dec_lt(uint8_t a, uint8_t b) { return a < b; }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint8_dec_le(uint8_t a, uint8_t b) { return a <= b; }
static inline LEAN_ALWAYS_INLINE uint16_t lean_uint8_to_uint16(uint8_t a) { return (uint16_t)a; }
static inline LEAN_ALWAYS_INLINE uint32_t lean_uint8_to_uint32(uint8_t a) { return (uint32_t)a; }
static inline LEAN_ALWAYS_INLINE uint64_t lean_uint8_to_uint64(uint8_t a) { return (uint64_t)a; }

static inline LEAN_ALWAYS_INLINE uint16_t lean_uint16_of_nat(b_lean_obj_arg a) { return (uint16_t)lean_unbox(a); }
static inline LEAN_ALWAYS_INLINE uint16_t lean_uint16_of_nat_mk(lean_obj_arg a) { return (uint16_t)lean_unbox(a); }
static inline LEAN_ALWAYS_INLINE uint16_t lean_nat_to_uint16(b_lean_obj_arg a) { return (uint16_t)lean_unbox(a); }
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_uint16_to_nat(uint16_t a) { return lean_box((size_t)a); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint16_to_uint8(uint16_t a) { return (uint8_t)a; }
static inline LEAN_ALWAYS_INLINE uint32_t lean_uint16_to_uint32(uint16_t a) { return (uint32_t)a; }
static inline LEAN_ALWAYS_INLINE uint64_t lean_uint16_to_uint64(uint16_t a) { return (uint64_t)a; }
static inline LEAN_ALWAYS_INLINE uint16_t lean_uint16_add(uint16_t a, uint16_t b) { return (uint16_t)(a + b); }
static inline LEAN_ALWAYS_INLINE uint16_t lean_uint16_sub(uint16_t a, uint16_t b) { return (uint16_t)(a - b); }
static inline LEAN_ALWAYS_INLINE uint16_t lean_uint16_mul(uint16_t a, uint16_t b) { return (uint16_t)(a * b); }
static inline LEAN_ALWAYS_INLINE uint16_t lean_uint16_div(uint16_t a, uint16_t b) { return b == 0u ? 0u : (uint16_t)(a / b); }
static inline LEAN_ALWAYS_INLINE uint16_t lean_uint16_mod(uint16_t a, uint16_t b) { return b == 0u ? a : (uint16_t)(a % b); }
static inline LEAN_ALWAYS_INLINE uint16_t lean_uint16_land(uint16_t a, uint16_t b) { return (uint16_t)(a & b); }
static inline LEAN_ALWAYS_INLINE uint16_t lean_uint16_lor(uint16_t a, uint16_t b) { return (uint16_t)(a | b); }
static inline LEAN_ALWAYS_INLINE uint16_t lean_uint16_xor(uint16_t a, uint16_t b) { return (uint16_t)(a ^ b); }
static inline LEAN_ALWAYS_INLINE uint16_t lean_uint16_complement(uint16_t a) { return (uint16_t)(~a); }
static inline LEAN_ALWAYS_INLINE uint16_t lean_uint16_shift_left(uint16_t a, uint16_t b) { return (uint16_t)(a << (b & 15u)); }
static inline LEAN_ALWAYS_INLINE uint16_t lean_uint16_shift_right(uint16_t a, uint16_t b) { return (uint16_t)(a >> (b & 15u)); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint16_dec_eq(uint16_t a, uint16_t b) { return a == b; }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint16_dec_lt(uint16_t a, uint16_t b) { return a < b; }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint16_dec_le(uint16_t a, uint16_t b) { return a <= b; }

static inline LEAN_ALWAYS_INLINE lean_obj_res lean_box_uint32(uint32_t v) { return lean_box(v); }
static inline LEAN_ALWAYS_INLINE uint32_t lean_unbox_uint32(b_lean_obj_arg o) { return (uint32_t)lean_unbox(o); }
static inline LEAN_ALWAYS_INLINE uint32_t lean_uint32_of_nat(b_lean_obj_arg a) { return (uint32_t)lean_unbox(a); }
static inline LEAN_ALWAYS_INLINE uint32_t lean_uint32_of_nat_mk(lean_obj_arg a) { return (uint32_t)lean_unbox(a); }
static inline LEAN_ALWAYS_INLINE uint32_t lean_nat_to_uint32(b_lean_obj_arg a) { return (uint32_t)lean_unbox(a); }
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_uint32_to_nat(uint32_t a) { return lean_box(a); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint32_to_uint8(uint32_t a) { return (uint8_t)a; }
static inline LEAN_ALWAYS_INLINE uint16_t lean_uint32_to_uint16(uint32_t a) { return (uint16_t)a; }
static inline LEAN_ALWAYS_INLINE uint64_t lean_uint32_to_uint64(uint32_t a) { return (uint64_t)a; }
static inline LEAN_ALWAYS_INLINE uint32_t lean_uint32_add(uint32_t a, uint32_t b) { return a + b; }
static inline LEAN_ALWAYS_INLINE uint32_t lean_uint32_sub(uint32_t a, uint32_t b) { return a - b; }
static inline LEAN_ALWAYS_INLINE uint32_t lean_uint32_mul(uint32_t a, uint32_t b) { return a * b; }
static inline LEAN_ALWAYS_INLINE uint32_t lean_uint32_div(uint32_t a, uint32_t b) { return b == 0u ? 0u : a / b; }
static inline LEAN_ALWAYS_INLINE uint32_t lean_uint32_mod(uint32_t a, uint32_t b) { return b == 0u ? a : a % b; }
static inline LEAN_ALWAYS_INLINE uint32_t lean_uint32_land(uint32_t a, uint32_t b) { return a & b; }
static inline LEAN_ALWAYS_INLINE uint32_t lean_uint32_lor(uint32_t a, uint32_t b) { return a | b; }
static inline LEAN_ALWAYS_INLINE uint32_t lean_uint32_xor(uint32_t a, uint32_t b) { return a ^ b; }
static inline LEAN_ALWAYS_INLINE uint32_t lean_uint32_complement(uint32_t a) { return ~a; }
static inline LEAN_ALWAYS_INLINE uint32_t lean_uint32_shift_left(uint32_t a, uint32_t b) { return a << (b & 31u); }
static inline LEAN_ALWAYS_INLINE uint32_t lean_uint32_shift_right(uint32_t a, uint32_t b) { return a >> (b & 31u); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint32_dec_eq(uint32_t a, uint32_t b) { return a == b; }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint32_dec_lt(uint32_t a, uint32_t b) { return a < b; }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint32_dec_le(uint32_t a, uint32_t b) { return a <= b; }

static inline LEAN_ALWAYS_INLINE lean_obj_res lean_box_uint64(uint64_t v) {
    lean_obj_res r = lean_alloc_ctor(0, 0, sizeof(uint64_t));
    lean_ctor_set_uint64(r, 0, v);
    return r;
}
static inline LEAN_ALWAYS_INLINE uint64_t lean_unbox_uint64(b_lean_obj_arg o) {
    return lean_ctor_get_uint64(o, 0);
}
static inline LEAN_ALWAYS_INLINE uint64_t lean_uint64_of_nat(b_lean_obj_arg a) { return (uint64_t)lean_unbox(a); }
static inline LEAN_ALWAYS_INLINE uint64_t lean_uint64_of_nat_mk(lean_obj_arg a) { return (uint64_t)lean_unbox(a); }
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_uint64_to_nat(uint64_t a) { return lean_box((size_t)(a & LEAN_MAX_SMALL_NAT)); }
static inline LEAN_ALWAYS_INLINE uint32_t lean_uint64_to_uint32(uint64_t a) { return (uint32_t)a; }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint64_to_uint8(uint64_t a) { return (uint8_t)a; }
static inline LEAN_ALWAYS_INLINE uint16_t lean_uint64_to_uint16(uint64_t a) { return (uint16_t)a; }
static inline LEAN_ALWAYS_INLINE uint64_t lean_uint64_add(uint64_t a, uint64_t b) { return a + b; }
static inline LEAN_ALWAYS_INLINE uint64_t lean_uint64_sub(uint64_t a, uint64_t b) { return a - b; }
static inline LEAN_ALWAYS_INLINE uint64_t lean_uint64_mul(uint64_t a, uint64_t b) { return a * b; }
static inline LEAN_ALWAYS_INLINE uint64_t lean_uint64_div(uint64_t a, uint64_t b) { return b == 0u ? 0u : a / b; }
static inline LEAN_ALWAYS_INLINE uint64_t lean_uint64_mod(uint64_t a, uint64_t b) { return b == 0u ? a : a % b; }
static inline LEAN_ALWAYS_INLINE uint64_t lean_uint64_land(uint64_t a, uint64_t b) { return a & b; }
static inline LEAN_ALWAYS_INLINE uint64_t lean_uint64_lor(uint64_t a, uint64_t b) { return a | b; }
static inline LEAN_ALWAYS_INLINE uint64_t lean_uint64_xor(uint64_t a, uint64_t b) { return a ^ b; }
static inline LEAN_ALWAYS_INLINE uint64_t lean_uint64_complement(uint64_t a) { return ~a; }
static inline LEAN_ALWAYS_INLINE uint64_t lean_uint64_shift_left(uint64_t a, uint64_t b) { return a << (b & 63u); }
static inline LEAN_ALWAYS_INLINE uint64_t lean_uint64_shift_right(uint64_t a, uint64_t b) { return a >> (b & 63u); }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint64_dec_eq(uint64_t a, uint64_t b) { return a == b; }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint64_dec_lt(uint64_t a, uint64_t b) { return a < b; }
static inline LEAN_ALWAYS_INLINE uint8_t lean_uint64_dec_le(uint64_t a, uint64_t b) { return a <= b; }
static inline LEAN_ALWAYS_INLINE uint64_t lean_uint64_mix_hash(uint64_t a, uint64_t b) {
    uint64_t c = a ^ (b + 0x9e3779b97f4a7c15ULL + (a << 6) + (a >> 2));
    return c;
}

/* Float (64-bit IEEE-754) */
LEAN_FP_INLINE lean_obj_res lean_box_float(double v) {
    lean_obj_res r = lean_alloc_ctor(0, 0, sizeof(double));
    lean_ctor_set_float(r, 0, v);
    return r;
}
LEAN_FP_INLINE double lean_unbox_float(b_lean_obj_arg o) { return lean_ctor_get_float(o, 0); }
LEAN_FP_INLINE double lean_float_add(double a, double b) { return a + b; }
LEAN_FP_INLINE double lean_float_sub(double a, double b) { return a - b; }
LEAN_FP_INLINE double lean_float_mul(double a, double b) { return a * b; }
LEAN_FP_INLINE double lean_float_div(double a, double b) { return a / b; }
LEAN_FP_INLINE double lean_float_negate(double a) { return -a; }
LEAN_FP_INLINE uint8_t lean_float_beq(double a, double b) { return a == b; }
LEAN_FP_INLINE uint8_t lean_float_decLt(double a, double b) { return a < b; }
LEAN_FP_INLINE uint8_t lean_float_decLe(double a, double b) { return a <= b; }
LEAN_FP_INLINE double lean_uint64_to_float(uint64_t a) { return (double)a; }
LEAN_FP_INLINE uint64_t lean_float_to_uint64(double a) { return (a >= 0.0) ? (uint64_t)a : 0ULL; }
LEAN_FP_INLINE uint8_t lean_float_to_uint8(double a) { return (uint8_t)lean_float_to_uint64(a); }
LEAN_FP_INLINE uint16_t lean_float_to_uint16(double a) { return (uint16_t)lean_float_to_uint64(a); }
LEAN_FP_INLINE uint32_t lean_float_to_uint32(double a) { return (uint32_t)lean_float_to_uint64(a); }
LEAN_FP_INLINE double lean_float_of_nat(b_lean_obj_arg a) { return (double)lean_unbox(a); }
LEAN_FP_INLINE double lean_float_of_int(b_lean_obj_arg a) { return (double)lean_scalar_to_int64(a); }
LEAN_FP_INLINE uint8_t lean_float_isnan(double a) { return a != a; }
LEAN_FP_INLINE uint8_t lean_float_isfinite(double a) { return (a == a) && ((a - a) == 0.0); }
LEAN_FP_INLINE uint8_t lean_float_isinf(double a) { return (a == a) && ((a - a) != 0.0); }
LEAN_FP_INLINE double lean_float_abs(double a) { return a < 0.0 ? -a : a; }
lean_obj_res lean_float_to_string(double a);
double lean_float_scaleb(double a, b_lean_obj_arg b);

/* Once cells (single-threaded bare-metal EL1) */
lean_object * lean_obj_once_cold(lean_object ** loc, lean_once_cell_t * tok, lean_object * (*init)(void));
uint64_t      lean_uint64_once_cold(uint64_t * loc, lean_once_cell_t * tok, uint64_t (*init)(void));
size_t        lean_usize_once_cold(size_t * loc, lean_once_cell_t * tok, size_t (*init)(void));
double        lean_float_once_cold(double * loc, lean_once_cell_t * tok, double (*init)(void));

static inline LEAN_ALWAYS_INLINE lean_object * lean_obj_once(lean_object ** loc, lean_once_cell_t * tok, lean_object * (*init)(void)) {
    if (LEAN_LIKELY(tok->state == 1)) return *loc;
    return lean_obj_once_cold(loc, tok, init);
}
static inline LEAN_ALWAYS_INLINE uint64_t lean_uint64_once(uint64_t * loc, lean_once_cell_t * tok, uint64_t (*init)(void)) {
    if (LEAN_LIKELY(tok->state == 1)) return *loc;
    return lean_uint64_once_cold(loc, tok, init);
}
static inline LEAN_ALWAYS_INLINE size_t lean_usize_once(size_t * loc, lean_once_cell_t * tok, size_t (*init)(void)) {
    if (LEAN_LIKELY(tok->state == 1)) return *loc;
    return lean_usize_once_cold(loc, tok, init);
}
LEAN_FP_INLINE double lean_float_once(double * loc, lean_once_cell_t * tok, double (*init)(void)) {
    if (LEAN_LIKELY(tok->state == 1)) return *loc;
    return lean_float_once_cold(loc, tok, init);
}

/* IO / ST.Ref / Module init */
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_io_result_mk_ok(lean_obj_arg a) {
    lean_object * r = lean_alloc_ctor(0, 2, 0);
    lean_ctor_set(r, 0, a);
    lean_ctor_set(r, 1, lean_box(0));
    return r;
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_io_result_mk_error(lean_obj_arg e) {
    lean_object * r = lean_alloc_ctor(1, 2, 0);
    lean_ctor_set(r, 0, e);
    lean_ctor_set(r, 1, lean_box(0));
    return r;
}
static inline LEAN_ALWAYS_INLINE bool lean_io_result_is_error(b_lean_obj_arg r) {
    return lean_ptr_tag(r) == 1;
}
static inline LEAN_ALWAYS_INLINE bool lean_io_result_is_ok(b_lean_obj_arg r) {
    return lean_ptr_tag(r) == 0;
}
static inline LEAN_ALWAYS_INLINE b_lean_obj_res lean_io_result_get_value(b_lean_obj_arg r) {
    return lean_ctor_get(r, 0);
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_st_mk_ref(lean_obj_arg v) {
    lean_ref_object * r = (lean_ref_object *)ln_uk_alloc_bytes(sizeof(lean_ref_object));
    lean_set_st_header((lean_object *)r, LEAN_REF_TAG, 0);
    r->m_value = v;
    return (lean_object *)r;
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_st_ref_get(b_lean_obj_arg r) {
    lean_object * val = ((lean_ref_object *)r)->m_value;
    lean_inc(val);
    return val;
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_st_ref_take(b_lean_obj_arg r) {
    lean_ref_object * ref = (lean_ref_object *)r;
    lean_object * val = ref->m_value;
    ref->m_value = lean_box(0);
    return val;
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_st_ref_put(b_lean_obj_arg r, lean_obj_arg v) {
    lean_ref_object * ref = (lean_ref_object *)r;
    lean_dec(ref->m_value);
    ref->m_value = v;
    return lean_box(0);
}
static inline LEAN_ALWAYS_INLINE lean_obj_res lean_st_ref_swap(b_lean_obj_arg r, lean_obj_arg v) {
    lean_ref_object * ref = (lean_ref_object *)r;
    lean_object * old = ref->m_value;
    ref->m_value = v;
    return old;
}

#define LEAN_SCALAR_PTR_LITERAL(b1, b2, b3, b4, b5, b6, b7, b8) \
    ((lean_object*)((uint64_t)(b1) | ((uint64_t)(b2) << 8) | ((uint64_t)(b3) << 16) | ((uint64_t)(b4) << 24) | \
                    ((uint64_t)(b5) << 32) | ((uint64_t)(b6) << 40) | ((uint64_t)(b7) << 48) | ((uint64_t)(b8) << 56)))

LEAN_CT_INLINE uint64_t lean_ct_barrier_u64(uint64_t x) {
    __asm__ __volatile__("" : "+r"(x));
    return x;
}

LEAN_CT_INLINE void lean_memzero_explicit(void * ptr, size_t len) {
    if (len > 0u) {
        __builtin_memset(ptr, 0, len);
        __asm__ __volatile__("" : : "r"(ptr) : "memory");
    }
}

void ln_uk_free_bytes(void * p, size_t sz);

LEAN_CT_INLINE void lean_wipe_free_ctor(lean_object * o, unsigned num_objs, unsigned scalar_sz) {
    for (unsigned i = 0u; i < num_objs; i++) {
        lean_dec(lean_ctor_get(o, i));
    }
    size_t payload_sz = sizeof(void *) * (size_t)num_objs + (size_t)scalar_sz;
    lean_memzero_explicit((uint8_t *)o + sizeof(lean_ctor_object), payload_sz);
    lean_free_small_object(o);
}

LEAN_CT_INLINE void lean_wipe_release_ctor(lean_object * o, unsigned num_objs, unsigned scalar_sz) {
    if (!lean_is_scalar(o)) {
        if (lean_is_exclusive(o)) lean_wipe_free_ctor(o, num_objs, scalar_sz);
        else lean_dec_ref(o);
    }
}

LEAN_EXPORT void lean_scrub_stack(size_t bytes);

LEAN_EXPORT lean_obj_res lean_secret_buf_alloc(size_t cap);
LEAN_EXPORT size_t lean_secret_buf_size(b_lean_obj_arg b);
LEAN_EXPORT uint8_t lean_secret_buf_uget(b_lean_obj_arg b, size_t i);
LEAN_EXPORT lean_obj_res lean_secret_buf_uset(lean_obj_arg b, size_t i, uint8_t v);
LEAN_EXPORT uint64_t lean_secret_buf_ct_eq(b_lean_obj_arg a, b_lean_obj_arg b);
LEAN_EXPORT lean_obj_res lean_secret_buf_wipe(lean_obj_arg b);

static inline uint8_t lean_uint8_once(uint8_t * slot, lean_once_cell_t * cell, uint8_t (*init)(void)) {
    if (!cell->state) {
        *slot = init();
        cell->state = 1;
    }
    return *slot;
}
static inline uint16_t lean_uint16_once(uint16_t * slot, lean_once_cell_t * cell, uint16_t (*init)(void)) {
    if (!cell->state) {
        *slot = init();
        cell->state = 1;
    }
    return *slot;
}
static inline uint32_t lean_uint32_once(uint32_t * slot, lean_once_cell_t * cell, uint32_t (*init)(void)) {
    if (!cell->state) {
        *slot = init();
        cell->state = 1;
    }
    return *slot;
}

void lean_initialize_runtime_module(void);
void lean_initialize(void);

lean_obj_res lean_mk_thunk(lean_obj_arg c);
lean_obj_res lean_thunk_pure(lean_obj_arg v);
b_lean_obj_res lean_thunk_get(b_lean_obj_arg t);
lean_obj_res lean_thunk_get_own(b_lean_obj_arg t);

#ifdef __cplusplus
}
#endif

#endif /* LEAN_H */
