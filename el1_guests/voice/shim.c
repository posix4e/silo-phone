/* Freestanding ARM64 PIE EL1 C Shim for VoiceGuest */
#include <stdint.h>
#include <stddef.h>
#include "lean/lean.h"
#include "ln_unikernel_abi.h"
#include "../../SiloGuests/Common/ln_service_abi.h"

extern uint8_t _el1_bss_end[];

extern lean_object * initialize_silo__guests_VoiceGuest_Main(uint8_t builtin);
extern uint64_t      silo_voice_guest_main(void);

static uintptr_t g_shared_base = 0u;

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

static void put_str(char * dst, size_t cap, size_t * pos, const char * s) {
    while (*s != '\0' && *pos + 1u < cap) dst[(*pos)++] = *s++;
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

LEAN_EXPORT lean_object * vg_console_puts(b_lean_obj_arg s) {
    size_t sz = lean_string_size(s);
    if (sz > 1u) {
        ln_uk_console_write(lean_string_cstr(s), sz - 1u);
    }
    return lean_box(0);
}

LEAN_EXPORT uint64_t vg_time_ms(void) {
    return ln_uk_time_ms();
}

LEAN_EXPORT lean_object * vg_yield(void) {
    ln_uk_yield();
    return lean_box(0);
}

LEAN_EXPORT lean_object * vg_ipc_notify(uint64_t target, uint64_t reason) {
    (void)hvc3(LN_HVC_IPC_NOTIFY, target, reason, 0ULL);
    return lean_box(0);
}

#ifndef LN_SHM_TOTAL_BYTES
#define LN_SHM_TOTAL_BYTES (2ULL * 1024ULL * 1024ULL)
#endif
static inline int shm_in_range(uint64_t off, uint64_t len) {
    return g_shared_base != 0u && off <= LN_SHM_TOTAL_BYTES && len <= (LN_SHM_TOTAL_BYTES - off);
}

LEAN_EXPORT uint8_t vg_shm_rd8(uint64_t off) {
    if (!shm_in_range(off, 1ULL)) return 0u;
    return *(volatile const uint8_t *)(uintptr_t)(g_shared_base + off);
}

LEAN_EXPORT lean_object * vg_shm_wr8(uint64_t off, uint8_t v) {
    if (shm_in_range(off, 1ULL)) *(volatile uint8_t *)(uintptr_t)(g_shared_base + off) = v;
    return lean_box(0);
}

LEAN_EXPORT uint32_t vg_shm_rd32(uint64_t off) {
    if (!shm_in_range(off, 4ULL)) return 0u;
    const volatile uint8_t * p = (const volatile uint8_t *)(uintptr_t)(g_shared_base + off);
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

LEAN_EXPORT lean_object * vg_shm_wr32(uint64_t off, uint32_t v) {
    if (shm_in_range(off, 4ULL)) {
        volatile uint8_t * p = (volatile uint8_t *)(uintptr_t)(g_shared_base + off);
        p[0] = (uint8_t)(v & 0xFFu); p[1] = (uint8_t)((v >> 8) & 0xFFu);
        p[2] = (uint8_t)((v >> 16) & 0xFFu); p[3] = (uint8_t)((v >> 24) & 0xFFu);
    }
    return lean_box(0);
}

LEAN_EXPORT uint64_t vg_shm_rd64(uint64_t off) {
    if (!shm_in_range(off, 8ULL)) return 0ULL;
    const volatile uint8_t * p = (const volatile uint8_t *)(uintptr_t)(g_shared_base + off);
    uint64_t r = 0ULL;
    for (int i = 0; i < 8; i++) r |= ((uint64_t)p[i]) << (i * 8);
    return r;
}

LEAN_EXPORT lean_object * vg_shm_wr64(uint64_t off, uint64_t v) {
    if (shm_in_range(off, 8ULL)) {
        volatile uint8_t * p = (volatile uint8_t *)(uintptr_t)(g_shared_base + off);
        for (int i = 0; i < 8; i++) p[i] = (uint8_t)((v >> (i * 8)) & 0xFFULL);
    }
    return lean_box(0);
}

LEAN_EXPORT lean_object * vg_shm_read_bytes(uint64_t off, uint32_t len) {
    if (!shm_in_range(off, (uint64_t)len)) return lean_alloc_sarray(1u, 0u, 0u);
    lean_obj_res out = lean_alloc_sarray(1u, (size_t)len, (size_t)len);
    uint8_t * dst = lean_sarray_cptr(out);
    const volatile uint8_t * src = (const volatile uint8_t *)(uintptr_t)(g_shared_base + off);
    for (uint32_t i = 0u; i < len; i++) dst[i] = src[i];
    return out;
}

LEAN_EXPORT lean_object * vg_shm_write_bytes(uint64_t off, b_lean_obj_arg ba, uint32_t src_off, uint32_t len) {
    size_t sz = lean_sarray_size(ba);
    if (src_off <= sz && (size_t)len <= sz - (size_t)src_off && shm_in_range(off, (uint64_t)len)) {
        const uint8_t * src = lean_sarray_cptr(ba) + src_off;
        volatile uint8_t * dst = (volatile uint8_t *)(uintptr_t)(g_shared_base + off);
        for (uint32_t i = 0u; i < len; i++) dst[i] = src[i];
    }
    return lean_box(0);
}

LEAN_EXPORT lean_object * vg_shm_zero(uint64_t off, uint64_t len) {
    if (shm_in_range(off, len)) {
        volatile uint8_t * dst = (volatile uint8_t *)(uintptr_t)(g_shared_base + off);
        for (uint64_t i = 0ULL; i < len; i++) dst[i] = 0u;
    }
    return lean_box(0);
}

LEAN_EXPORT lean_object * vg_shm_move(uint64_t dst_off, uint64_t src_off, uint64_t len) {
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

LEAN_EXPORT lean_object * vg_shm_dmb(void) {
    __asm__ __volatile__("dmb sy" ::: "memory");
    return lean_box(0);
}

LEAN_EXPORT lean_object * vg_shm_civac(uint64_t off, uint64_t len) {
    if (shm_in_range(off, len) && len > 0ULL) {
        dcache_civac_range((uintptr_t)(g_shared_base + off), (size_t)len);
    }
    return lean_box(0);
}

void voice_el1_exc_panic(uint64_t esr, uint64_t elr, uint64_t far, uint64_t sp) {
    char msg[192];
    size_t pos = 0u;
    put_str(msg, sizeof(msg), &pos, "[VOICEGUEST] EL1 EXCEPTION esr=");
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

void voice_el1_boot(uint64_t secret_addr, uint64_t shared_base, uint64_t guest_base, uint64_t guest_limit) {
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

    lean_object * init_res = initialize_silo__guests_VoiceGuest_Main(1u);
    if (init_res) lean_dec(init_res);

    uint64_t rc = silo_voice_guest_main();
    ln_uk_exit(rc);
    for (;;) __asm__ __volatile__("wfe" ::: "memory");
}
