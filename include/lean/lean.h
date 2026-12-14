#pragma once

#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

#define LEAN_EXPORT
#define LEAN_LIKELY(x) __builtin_expect(!!(x), 1)
#define LEAN_UNLIKELY(x) __builtin_expect(!!(x), 0)

/* Matches lean4-secret's LEAN_SECRET_FN_ATTR on AArch64:
 * disables FP/NEON auto-vectorization and clears caller-saved GPRs on return. */
#if defined(__clang__) || defined(__GNUC__)
#  if defined(__aarch64__)
#    define LEAN_SECRET_FN_ATTR __attribute__((zero_call_used_regs("used"), target("+nofp+nosimd")))
#    define LEAN_CT_INLINE static inline __attribute__((always_inline, target("+nofp+nosimd")))
#  else
#    define LEAN_SECRET_FN_ATTR __attribute__((zero_call_used_regs("used")))
#    define LEAN_CT_INLINE static inline __attribute__((always_inline))
#  endif
#else
#  define LEAN_SECRET_FN_ATTR
#  define LEAN_CT_INLINE static inline
#endif

typedef struct lean_object {
    int32_t  m_rc;
    unsigned m_cs_sz:16;
    unsigned m_other:8;
    unsigned m_tag:8;
} lean_object;

typedef struct lean_ctor_object {
    lean_object m_header;
    lean_object * m_objs[];
} lean_ctor_object;

typedef uint64_t lean_stack_word_t;

#define LEAN_STACK_CTOR_WORDS(num_ptr_words, scalar_sz) \
    (((sizeof(void*) * (size_t)(num_ptr_words) + (size_t)(scalar_sz)) + 7u) / 8u)

#define LEAN_STACK_CTOR(name, num_ptr_words, scalar_sz) \
    struct { lean_object m_header; lean_stack_word_t m_data[LEAN_STACK_CTOR_WORDS(num_ptr_words, scalar_sz)]; } name

LEAN_CT_INLINE lean_object * lean_init_stack_ctor(lean_object * o, size_t total_sz, unsigned tag, unsigned num_objs) {
    o->m_rc = 0;
    o->m_cs_sz = (unsigned)total_sz;
    o->m_other = num_objs;
    o->m_tag = tag;
    return o;
}

typedef lean_object * lean_obj_arg;
typedef lean_object * b_lean_obj_arg;
typedef lean_object * u_lean_obj_arg;
typedef lean_object * lean_obj_res;

typedef struct lean_once_cell {
    uint64_t state;
    uint64_t val;
} lean_once_cell_t;
#define LEAN_ONCE_CELL_INITIALIZER {0, 0}

/* Implemented by rt_bare (el2_main.c) */
lean_object * lean_alloc_ctor(unsigned tag, unsigned num_objs, unsigned scalar_sz);
void lean_free_small_object(lean_object * o);
void lean_dec_ref(lean_object * o);
void el2_record_secret_wipe(size_t bytes);

static inline int lean_is_scalar(lean_object * o) {
    return ((uintptr_t)o & 1u) == 1u;
}

static inline lean_object * lean_box(size_t n) {
    return (lean_object *)(((uintptr_t)n << 1) | 1u);
}

static inline size_t lean_unbox(lean_object * o) {
    return (uintptr_t)o >> 1;
}

static inline void lean_dec(lean_object * o) {
    if (!lean_is_scalar(o)) lean_dec_ref(o);
}

static inline lean_object * lean_ctor_get(lean_object * o, unsigned i) {
    return ((lean_ctor_object *)o)->m_objs[i];
}

LEAN_CT_INLINE uint8_t * lean_ctor_scalar_cptr(lean_object * o) {
    return (uint8_t *)((lean_ctor_object *)o)->m_objs;
}

LEAN_CT_INLINE uint64_t lean_ctor_get_uint64(lean_object * o, unsigned offset) {
    uint64_t r;
    __builtin_memcpy(&r, lean_ctor_scalar_cptr(o) + offset, sizeof(uint64_t));
    return r;
}

LEAN_CT_INLINE void lean_ctor_set_uint64(lean_object * o, unsigned offset, uint64_t v) {
    __builtin_memcpy(lean_ctor_scalar_cptr(o) + offset, &v, sizeof(uint64_t));
}

static inline lean_object * lean_box_uint32(uint32_t v) {
    return lean_box((size_t)v);
}

static inline uint32_t lean_unbox_uint32(lean_object * o) {
    return (uint32_t)lean_unbox(o);
}

static inline lean_object * lean_box_uint64(uint64_t v) {
    lean_object * r = lean_alloc_ctor(0, 0, sizeof(uint64_t));
    lean_ctor_set_uint64(r, 0, v);
    return r;
}

static inline uint64_t lean_unbox_uint64(lean_object * o) {
    return lean_ctor_get_uint64(o, 0);
}

LEAN_CT_INLINE uint64_t lean_ct_barrier_u64(uint64_t x) {
    __asm__ __volatile__("" : "+r"(x));
    return x;
}

LEAN_CT_INLINE void lean_memzero_explicit(void * ptr, size_t len) {
    if (len > 0) {
        volatile uint8_t * p = (volatile uint8_t *)ptr;
        for (size_t i = 0; i < len; i++) p[i] = 0;
        __asm__ __volatile__("" : : "r"(ptr) : "memory");
        el2_record_secret_wipe(len);
    }
}

LEAN_CT_INLINE void lean_wipe_free_ctor(lean_object * o, unsigned num_objs, unsigned scalar_sz) {
    for (unsigned i = 0; i < num_objs; i++) {
        lean_dec(lean_ctor_get(o, i));
    }
    size_t payload_sz = sizeof(void *) * (size_t)num_objs + (size_t)scalar_sz;
    lean_memzero_explicit((uint8_t *)o + sizeof(lean_ctor_object), payload_sz);
    lean_free_small_object(o);
}

LEAN_CT_INLINE void lean_wipe_release_ctor(lean_object * o, unsigned num_objs, unsigned scalar_sz) {
    if (!lean_is_scalar(o)) {
        if (o->m_rc == 1) {
            lean_wipe_free_ctor(o, num_objs, scalar_sz);
        } else {
            lean_dec_ref(o);
        }
    }
}

LEAN_CT_INLINE uint8_t lean_uint32_dec_eq(uint32_t a, uint32_t b) { return a == b; }
LEAN_CT_INLINE uint32_t lean_uint32_land(uint32_t a, uint32_t b) { return a & b; }
LEAN_CT_INLINE uint32_t lean_uint32_lor(uint32_t a, uint32_t b) { return a | b; }
LEAN_CT_INLINE uint32_t lean_uint32_sub(uint32_t a, uint32_t b) { return a - b; }
LEAN_CT_INLINE uint64_t lean_uint32_to_uint64(uint32_t a) { return (uint64_t)a; }
LEAN_CT_INLINE uint32_t lean_uint64_to_uint32(uint64_t a) { return (uint32_t)a; }
LEAN_CT_INLINE uint8_t lean_uint64_dec_eq(uint64_t a, uint64_t b) { return a == b; }
LEAN_CT_INLINE uint8_t lean_uint64_dec_lt(uint64_t a, uint64_t b) { return a < b; }
LEAN_CT_INLINE uint8_t lean_uint64_dec_le(uint64_t a, uint64_t b) { return a <= b; }
LEAN_CT_INLINE uint64_t lean_uint64_xor(uint64_t a, uint64_t b) { return a ^ b; }
LEAN_CT_INLINE uint64_t lean_uint64_land(uint64_t a, uint64_t b) { return a & b; }
LEAN_CT_INLINE uint64_t lean_uint64_lor(uint64_t a, uint64_t b) { return a | b; }
LEAN_CT_INLINE uint64_t lean_uint64_add(uint64_t a, uint64_t b) { return a + b; }
LEAN_CT_INLINE uint64_t lean_uint64_sub(uint64_t a, uint64_t b) { return a - b; }
LEAN_CT_INLINE uint64_t lean_uint64_shift_left(uint64_t a, uint64_t b) { return a << (b & 63u); }
LEAN_CT_INLINE uint64_t lean_uint64_shift_right(uint64_t a, uint64_t b) { return a >> (b & 63u); }

static inline uint64_t lean_uint64_once(uint64_t * slot, lean_once_cell_t * cell, uint64_t (*init)(void)) {
    if (!cell->state) {
        *slot = init();
        cell->state = 1;
    }
    return *slot;
}

static inline uint8_t lean_uint8_once(uint8_t * slot, lean_once_cell_t * cell, uint8_t (*init)(void)) {
    if (!cell->state) {
        *slot = init();
        cell->state = 1;
    }
    return *slot;
}

static inline lean_obj_res lean_io_result_mk_ok(lean_obj_arg a) { return a; }
static inline bool lean_io_result_is_error(b_lean_obj_arg r) { (void)r; return false; }
static inline void lean_initialize_runtime_module(void) {}
