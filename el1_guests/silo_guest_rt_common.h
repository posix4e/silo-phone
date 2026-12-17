/* Shared Freestanding EL1 Guest C Runtime & HAL Primitives
 *
 * Included by el1_guests/{wifi,modem,media}/shim.c so zero C runtime / HVC /
 * Stage-2 SPSC ring code is duplicated across Phase 3 guests.
 */
#ifndef SILO_GUEST_RT_COMMON_H
#define SILO_GUEST_RT_COMMON_H

#include <stddef.h>
#include <stdint.h>
#include "lean/lean.h"
#include "silo_guest_abi.h"

extern uint8_t _el1_bss_end[];
extern void ln_uk_heap_init(uintptr_t start, uintptr_t end);
extern void * ln_uk_alloc_bytes(size_t sz);

size_t lean_usize_once_cold(size_t * loc, lean_once_cell_t * tok, size_t (*init)(void)) {
    if (tok->state == 0) {
        *loc = init();
        tok->state = 1;
    }
    return *loc;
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

static uintptr_t g_guest_shared_base = 0u;
static uintptr_t g_guest_base        = 0u;
static uintptr_t g_guest_limit       = 0u;

/* Optional loopback backing store for freestanding EL1 self-tests when EL2
 * returns 0 for Phase 1-3 HVCs (e.g., standalone QEMU verification before Phase 1/2 merge). */
struct guest_blk_loopback {
    uint64_t start_lba;
    uint64_t num_blks;
    uintptr_t mem_base;
};

#define GUEST_MAX_BLK_MAPS 4u
static struct guest_blk_loopback g_blk_maps[GUEST_MAX_BLK_MAPS];
static uint32_t g_blk_map_cnt = 0u;

static inline void guest_register_blk_loopback(uint64_t start_lba, uint64_t num_blks, uintptr_t mem_base) {
    if (g_blk_map_cnt < GUEST_MAX_BLK_MAPS) {
        g_blk_maps[g_blk_map_cnt].start_lba = start_lba;
        g_blk_maps[g_blk_map_cnt].num_blks  = num_blks;
        g_blk_maps[g_blk_map_cnt].mem_base  = mem_base;
        g_blk_map_cnt++;
    }
}

static inline void guest_init_heap_from_sp(uint64_t shared_base, uint64_t guest_base, uint64_t guest_limit) {
    g_guest_shared_base = (uintptr_t)shared_base;
    g_guest_base        = (uintptr_t)guest_base;
    g_guest_limit       = (uintptr_t)guest_limit;

    uintptr_t cur_sp = 0u;
#if defined(__aarch64__)
    __asm__ __volatile__("mov %0, sp" : "=r"(cur_sp));
#endif
    uintptr_t heap_start = ((uintptr_t)_el1_bss_end + (uintptr_t)4095u) & ~(uintptr_t)4095u;
    uintptr_t heap_end = (cur_sp > heap_start + (uintptr_t)32768u)
        ? (cur_sp - (uintptr_t)16384u)
        : (uintptr_t)guest_limit;
    if (guest_base != 0ULL && heap_end > (uintptr_t)guest_base + (uintptr_t)0x001E0000u &&
        (uintptr_t)guest_base + (uintptr_t)0x001E0000u > heap_start) {
        heap_end = (uintptr_t)guest_base + (uintptr_t)0x001E0000u;
    }
    if (heap_end <= heap_start) {
        heap_end = heap_start + (uintptr_t)0x00180000u;
    }
    ln_uk_heap_init(heap_start, heap_end);
}

static inline uint8_t guest_rd8(uint64_t pa) {
    return *(volatile const uint8_t *)(uintptr_t)pa;
}
static inline uint16_t guest_rd16(uint64_t pa) {
    const volatile uint8_t * p = (const volatile uint8_t *)(uintptr_t)pa;
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}
static inline uint32_t guest_rd32(uint64_t pa) {
    const volatile uint8_t * p = (const volatile uint8_t *)(uintptr_t)pa;
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static inline uint64_t guest_rd64(uint64_t pa) {
    uint64_t lo = (uint64_t)guest_rd32(pa);
    uint64_t hi = (uint64_t)guest_rd32(pa + 4ULL);
    return lo | (hi << 32);
}

static inline lean_object * guest_wr8(uint64_t pa, uint8_t v) {
    *(volatile uint8_t *)(uintptr_t)pa = v;
    return lean_box(0);
}
static inline lean_object * guest_wr16(uint64_t pa, uint16_t v) {
    volatile uint8_t * p = (volatile uint8_t *)(uintptr_t)pa;
    p[0] = (uint8_t)(v & 0xFFu);
    p[1] = (uint8_t)(v >> 8);
    return lean_box(0);
}
static inline lean_object * guest_wr32(uint64_t pa, uint32_t v) {
    volatile uint8_t * p = (volatile uint8_t *)(uintptr_t)pa;
    p[0] = (uint8_t)(v & 0xFFu);
    p[1] = (uint8_t)((v >> 8) & 0xFFu);
    p[2] = (uint8_t)((v >> 16) & 0xFFu);
    p[3] = (uint8_t)((v >> 24) & 0xFFu);
    return lean_box(0);
}
static inline lean_object * guest_wr64(uint64_t pa, uint64_t v) {
    (void)guest_wr32(pa, (uint32_t)(v & 0xFFFFFFFFULL));
    (void)guest_wr32(pa + 4ULL, (uint32_t)(v >> 32));
    return lean_box(0);
}

static inline lean_object * guest_read_bytes(uint64_t pa, uint32_t len) {
    lean_obj_res arr = lean_alloc_sarray(1u, (size_t)len, (size_t)len);
    const volatile uint8_t * src = (const volatile uint8_t *)(uintptr_t)pa;
    uint8_t * dst = lean_sarray_cptr(arr);
    for (uint32_t i = 0u; i < len; i++) dst[i] = src[i];
    return arr;
}

static inline lean_object * guest_write_bytes(uint64_t pa, b_lean_obj_arg ba, uint32_t off, uint32_t len) {
    volatile uint8_t * dst = (volatile uint8_t *)(uintptr_t)pa;
    const uint8_t * src = lean_sarray_cptr((lean_object *)ba);
    size_t sz = lean_sarray_size(ba);
    if ((size_t)off <= sz && (size_t)len <= sz - (size_t)off) {
        for (uint32_t i = 0u; i < len; i++) dst[i] = src[(size_t)off + i];
    }
    return lean_box(0);
}

static inline lean_object * guest_memzero(uint64_t pa, uint64_t len) {
    silo_memzero_explicit((volatile void *)(uintptr_t)pa, (size_t)len);
    return lean_box(0);
}

static inline lean_object * guest_memmove(uint64_t dst, uint64_t src, uint64_t len) {
    uint8_t * d = (uint8_t *)(uintptr_t)dst;
    const uint8_t * s = (const uint8_t *)(uintptr_t)src;
    if (d == s || len == 0ULL) return lean_box(0);
    if (d < s || (size_t)(d - s) >= (size_t)len) {
        for (uint64_t i = 0ULL; i < len; i++) d[i] = s[i];
    } else {
        for (uint64_t i = len; i > 0ULL; i--) d[i - 1ULL] = s[i - 1ULL];
    }
    return lean_box(0);
}

static inline lean_object * guest_delay_ms(uint64_t ms) {
    uint64_t t0 = silo_hvc4(SILO_HVC_TIME_MS, 0ULL, 0ULL, 0ULL);
    while ((silo_hvc4(SILO_HVC_TIME_MS, 0ULL, 0ULL, 0ULL) - t0) < ms) {
        (void)silo_hvc4(SILO_HVC_YIELD, 0ULL, 0ULL, 0ULL);
    }
    return lean_box(0);
}

static inline lean_object * guest_console_puts(b_lean_obj_arg s) {
    size_t sz = lean_string_size(s);
    if (sz > 1u) silo_console_write(lean_string_cstr(s), sz - 1u);
    return lean_box(0);
}

static inline uint64_t guest_blk_read(uint64_t lba, uint64_t cnt, uint64_t dst_pa) {
    uint64_t rc = silo_hvc4(SILO_HVC_BLK_READ, lba, cnt, dst_pa);
    if (rc != 0ULL) return rc;
    for (uint32_t i = 0u; i < g_blk_map_cnt; i++) {
        uint64_t s = g_blk_maps[i].start_lba;
        uint64_t n = g_blk_maps[i].num_blks;
        if (lba >= s && cnt <= n && (lba - s) <= (n - cnt)) {
            uintptr_t src = g_blk_maps[i].mem_base + (uintptr_t)((lba - s) * 4096ULL);
            (void)guest_memmove(dst_pa, (uint64_t)src, cnt * 4096ULL);
            return cnt;
        }
    }
    return 0ULL;
}

static inline uint64_t guest_doorbell(uint64_t dev_id, uint64_t ring_idx, uint64_t widx) {
    return silo_hvc4(SILO_HVC_DOORBELL, dev_id, ring_idx, widx);
}

static inline uint64_t guest_ipc_notify(uint64_t target, uint64_t mask, uint64_t seq) {
    return silo_hvc4(SILO_HVC_IPC_NOTIFY, target, mask, seq);
}

static inline lean_object * guest_l2_rx_pop(uint64_t shared_base) {
    if (shared_base == 0ULL) return lean_alloc_sarray(1u, 0u, 0u);
    struct silo_l2_ring * r = (struct silo_l2_ring *)(uintptr_t)(shared_base + SILO_SHM_L2_TX_OFF);
    uint32_t nslots = SILO_L2_RING_SLOTS - 1u;
    uint32_t t = r->tail;
    silo_dmb_ish();
    uint32_t h = r->head;
    if (h == t) return lean_alloc_sarray(1u, 0u, 0u);
    struct silo_l2_slot * s = &r->slots[t % nslots];
    uint16_t len = s->len;
    if (len > SILO_L2_MAX_FRAME) len = SILO_L2_MAX_FRAME;
    lean_obj_res arr = lean_alloc_sarray(1u, (size_t)len, (size_t)len);
    uint8_t * dst = lean_sarray_cptr(arr);
    for (uint16_t i = 0u; i < len; i++) dst[i] = s->frame[i];
    silo_dmb_ish();
    r->tail = t + 1u;
    silo_dmb_ish();
    return arr;
}

static inline uint8_t guest_l2_tx_push(uint64_t shared_base, b_lean_obj_arg frame) {
    if (shared_base == 0ULL) return 0u;
    size_t sz = lean_sarray_size(frame);
    if (sz == 0u || sz > SILO_L2_MAX_FRAME) return 0u;
    struct silo_l2_ring * r = (struct silo_l2_ring *)(uintptr_t)(shared_base + SILO_SHM_L2_RX_OFF);
    uint32_t nslots = SILO_L2_RING_SLOTS - 1u;
    uint32_t h = r->head;
    silo_dmb_ish();
    uint32_t t = r->tail;
    if ((uint32_t)(h - t) >= nslots) {
        r->drops++;
        return 0u;
    }
    struct silo_l2_slot * s = &r->slots[h % nslots];
    s->len = (uint16_t)sz;
    s->flags = 0u;
    const uint8_t * src = lean_sarray_cptr((lean_object *)frame);
    for (size_t i = 0u; i < sz; i++) s->frame[i] = src[i];
    silo_dmb_ish();
    r->head = h + 1u;
    silo_dmb_ish();
    return 1u;
}

#endif /* SILO_GUEST_RT_COMMON_H */
