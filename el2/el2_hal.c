/* Minimal Freestanding ARM64 EL2 Hardware Abstraction Layer (~240 LOC)
 *
 * Bridges pixel_boot.S + hardware MMIO/caches/Stage-2/kexec to Pure Lean 4 EL2
 * (`SiloEl2Core` compiled with lean4-stack-v4). Zero drivers, zero network, zero UI.
 */
#include <stdint.h>
#include <stddef.h>
#include "lean/lean.h"

extern uint8_t _image_end[];

/* From pixel_boot.S */
extern uint64_t el2_enable_dit(void);
extern void     el2_enable_mmu_caches(uint64_t l1_phys, uint64_t tcr_el2);
extern void     el2_dcache_clean_range(uint64_t start, uint64_t size);
extern void     el2_dcache_civac_range(uint64_t start, uint64_t size);
extern void     el2_install_stage2(uint64_t l1_phys, uint64_t vtcr);
extern void     el2_enter_el1(uint64_t entry, uint64_t sp_el1, uint64_t a0,
                              uint64_t a1, uint64_t a2, uint64_t a3);
extern uint64_t el2_call_el1(void * ctx, uint64_t entry, uint64_t sp_el1,
                             uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3);
extern void     el2_return_from_el1(void * ctx, uint64_t ret_val) __attribute__((noreturn));
extern uint64_t el2_psci_call(uint64_t fid, uint64_t a1, uint64_t a2, uint64_t a3, uint64_t use_hvc);
extern uint64_t el2_smc4_raw(uint64_t fid, uint64_t a1, uint64_t a2, uint64_t a3);
extern uint32_t el2_probe_read32(uint64_t addr);
extern uint32_t el2_probe_write32(uint64_t addr, uint32_t val);
extern void     el2_smc8_raw(uint64_t * regs);
extern void     el2_psci_system_off(void) __attribute__((noreturn));
extern void     el2_kexec_trampoline(void);
extern void     el2_kexec_trampoline_end(void);
extern void     el2_idle_wait(uint64_t ticks);

/* Pure-Lean EL2 entrypoints (compiled from SiloEl2.Core via Lake) */
extern lean_object * initialize_silo_SiloEl2_Core(uint8_t builtin);
extern void          silo_el2_lean_main(uint64_t fdt_pa, uint64_t runtime_base);
extern void          silo_el2_lean_trap(uint64_t tf_pa, uint64_t esr, uint64_t far);

/* Static 4 KiB-aligned page tables and EL1 synchronous-call return context */
static uint64_t g_el2_mmu_l1[512]     __attribute__((aligned(4096)));
static uint64_t g_el2_mmu_l2_gb3[512] __attribute__((aligned(4096)));
static uint64_t g_s2_l1[512]          __attribute__((aligned(4096)));
static uint64_t g_s2_l2[512]          __attribute__((aligned(4096)));
static uint8_t  g_el2_heap[4194304]   __attribute__((aligned(16)));
static uint8_t  g_el2_scratch[32768]  __attribute__((aligned(4096)));
static uint8_t  g_usb_dma_arena[16384] __attribute__((aligned(4096)));

struct el2_el1_ret_ctx {
    uint64_t x19_to_x28[10];
    uint64_t fp;
    uint64_t lr;
    uint64_t sp;
    uint64_t active;
};

static struct el2_el1_ret_ctx g_el1_ret_ctx;

/* ----------------------------------------------------------------------------
 * Volatile MMIO / RAM Read-Write Primitives (ERASED BaseIO ABI)
 * ---------------------------------------------------------------------------- */

LEAN_EXPORT uint8_t el2_hal_rd8(uint64_t pa) {
    return *(volatile const uint8_t *)(uintptr_t)pa;
}
LEAN_EXPORT uint16_t el2_hal_rd16(uint64_t pa) {
    return *(volatile const uint16_t *)(uintptr_t)pa;
}
LEAN_EXPORT uint32_t el2_hal_rd32(uint64_t pa) {
    return *(volatile const uint32_t *)(uintptr_t)pa;
}
LEAN_EXPORT uint64_t el2_hal_rd64(uint64_t pa) {
    return *(volatile const uint64_t *)(uintptr_t)pa;
}

LEAN_EXPORT lean_object * el2_hal_wr8(uint64_t pa, uint8_t v) {
    *(volatile uint8_t *)(uintptr_t)pa = v;
    return lean_box(0);
}
LEAN_EXPORT lean_object * el2_hal_wr16(uint64_t pa, uint16_t v) {
    *(volatile uint16_t *)(uintptr_t)pa = v;
    return lean_box(0);
}
LEAN_EXPORT lean_object * el2_hal_wr32(uint64_t pa, uint32_t v) {
    *(volatile uint32_t *)(uintptr_t)pa = v;
    return lean_box(0);
}
LEAN_EXPORT lean_object * el2_hal_wr64(uint64_t pa, uint64_t v) {
    *(volatile uint64_t *)(uintptr_t)pa = v;
    return lean_box(0);
}

/* ----------------------------------------------------------------------------
 * Bulk ByteArray <-> Physical RAM Transfers & Zero/Move
 * ---------------------------------------------------------------------------- */

LEAN_EXPORT lean_object * el2_hal_read_bytes(uint64_t pa, uint32_t len) {
    lean_obj_res arr = lean_alloc_sarray(1u, (size_t)len, (size_t)len);
    const volatile uint8_t * src = (const volatile uint8_t *)(uintptr_t)pa;
    uint8_t * dst = lean_sarray_cptr(arr);
    for (uint32_t i = 0u; i < len; i++) {
        dst[i] = src[i];
    }
    return arr;
}

LEAN_EXPORT lean_object * el2_hal_write_bytes(uint64_t pa, b_lean_obj_arg ba, uint32_t off, uint32_t len) {
    volatile uint8_t * dst = (volatile uint8_t *)(uintptr_t)pa;
    const uint8_t * src = lean_sarray_cptr((lean_object *)ba);
    size_t sz = lean_sarray_size(ba);
    if ((size_t)off <= sz && (size_t)len <= sz - (size_t)off) {
        for (uint32_t i = 0u; i < len; i++) {
            dst[i] = src[(size_t)off + i];
        }
    }
    return lean_box(0);
}

LEAN_EXPORT lean_object * el2_hal_memzero(uint64_t pa, uint64_t len) {
    uint64_t i = 0ULL;
    if ((pa & 7ULL) == 0ULL)
        for (; i + 8ULL <= len; i += 8ULL) *(volatile uint64_t *)(uintptr_t)(pa + i) = 0ULL;
    for (; i < len; i++) *(volatile uint8_t *)(uintptr_t)(pa + i) = 0u;
    return lean_box(0);
}

LEAN_EXPORT lean_object * el2_hal_memmove(uint64_t dst, uint64_t src, uint64_t len) {
    uint64_t i = 0ULL;
    if (dst == src || len == 0ULL) return lean_box(0);
    if (dst < src || (dst - src >= len)) {
        if ((((dst | src) & 7ULL) == 0ULL) && (dst > src || src - dst >= 8ULL))
            for (; i + 8ULL <= len; i += 8ULL)
                *(uint64_t *)(uintptr_t)(dst + i) = *(const uint64_t *)(uintptr_t)(src + i);
        for (; i < len; i++) ((uint8_t *)(uintptr_t)dst)[i] = ((const uint8_t *)(uintptr_t)src)[i];
    } else {
        for (i = len; i > 0ULL; i--) ((uint8_t *)(uintptr_t)dst)[i - 1ULL] = ((const uint8_t *)(uintptr_t)src)[i - 1ULL];
    }
    return lean_box(0);
}

LEAN_EXPORT uint64_t el2_hal_fnv1a64(uint64_t pa, uint64_t len) {
    const uint8_t * p = (const uint8_t *)(uintptr_t)pa;
    uint64_t h = 14695981039346656037ULL;
    const uint64_t prime = 1099511628211ULL;
    while (len > 0ULL && (((uintptr_t)p & 7ULL) != 0ULL)) {
        h ^= (uint64_t)(*p++);
        h *= prime;
        len--;
    }
    while (len >= 8ULL) {
        uint64_t w = *(const uint64_t *)p;
        h ^= (w & 0xFFULL);         h *= prime;
        h ^= ((w >> 8)  & 0xFFULL); h *= prime;
        h ^= ((w >> 16) & 0xFFULL); h *= prime;
        h ^= ((w >> 24) & 0xFFULL); h *= prime;
        h ^= ((w >> 32) & 0xFFULL); h *= prime;
        h ^= ((w >> 40) & 0xFFULL); h *= prime;
        h ^= ((w >> 48) & 0xFFULL); h *= prime;
        h ^= (w >> 56);             h *= prime;
        p += 8ULL;
        len -= 8ULL;
    }
    while (len > 0ULL) {
        h ^= (uint64_t)(*p++);
        h *= prime;
        len--;
    }
    return h;
}

/* ----------------------------------------------------------------------------
 * Static Page-Table Base PAs & Return-Context Telemetry
 * ---------------------------------------------------------------------------- */

LEAN_EXPORT uint64_t el2_hal_mmu_l1_pa(void)     { return (uint64_t)(uintptr_t)g_el2_mmu_l1; }
LEAN_EXPORT uint64_t el2_hal_mmu_l2_gb3_pa(void) { return (uint64_t)(uintptr_t)g_el2_mmu_l2_gb3; }
LEAN_EXPORT uint64_t el2_hal_s2_l1_pa(void)      { return (uint64_t)(uintptr_t)g_s2_l1; }
LEAN_EXPORT uint64_t el2_hal_s2_l2_pa(void)      { return (uint64_t)(uintptr_t)g_s2_l2; }
LEAN_EXPORT uint64_t el2_hal_ret_ctx_active(void) { return g_el1_ret_ctx.active; }
LEAN_EXPORT uint64_t el2_hal_heap_live(void)      { return (uint64_t)ln_uk_heap_live_bytes(); }
LEAN_EXPORT uint64_t el2_hal_heap_peak(void)      { return (uint64_t)ln_uk_heap_peak_bytes(); }
LEAN_EXPORT uint64_t el2_hal_scratch_pa(void)     { return (uint64_t)(uintptr_t)g_el2_scratch; }
LEAN_EXPORT uint64_t el2_hal_usb_dma_pa(void)     { return (uint64_t)(uintptr_t)g_usb_dma_arena; }
LEAN_EXPORT uint64_t el2_hal_smc4(uint64_t fid, uint64_t a1, uint64_t a2, uint64_t a3) {
    return el2_smc4_raw(fid, a1, a2, a3);
}
LEAN_EXPORT uint32_t el2_hal_probe_rd32(uint64_t pa) { return el2_probe_read32(pa); }
LEAN_EXPORT uint32_t el2_hal_probe_wr32(uint64_t pa, uint32_t v) { return el2_probe_write32(pa, v); }
LEAN_EXPORT uint64_t el2_hal_smc8(uint64_t pa) { el2_smc8_raw((uint64_t *)(uintptr_t)pa); return *(volatile uint64_t *)(uintptr_t)pa; }
LEAN_EXPORT uint64_t el2_hal_psci_call(uint64_t fid, uint64_t a1, uint64_t a2, uint64_t a3, uint64_t use_hvc) {
    return el2_psci_call(fid, a1, a2, a3, use_hvc);
}

/* ----------------------------------------------------------------------------
 * System Registers, Cache/Memory Barriers & EL1/Kexec Transitions
 * ---------------------------------------------------------------------------- */

LEAN_EXPORT uint64_t el2_hal_cntpct(void) {
    uint64_t v = 0ULL;
    __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(v));
    return v;
}

LEAN_EXPORT uint64_t el2_hal_cntfrq(void) {
    uint64_t v = 0ULL;
    __asm__ __volatile__("mrs %0, cntfrq_el0" : "=r"(v));
    return v ? v : 24576000ULL;
}

LEAN_EXPORT uint64_t el2_hal_mmfr0(void) {
    uint64_t v = 0ULL;
    __asm__ __volatile__("mrs %0, id_aa64mmfr0_el1" : "=r"(v));
    return v;
}

LEAN_EXPORT uint64_t el2_hal_current_el(void) {
    uint64_t v = 0ULL;
    __asm__ __volatile__("mrs %0, CurrentEL" : "=r"(v));
    return (v >> 2) & 3ULL;
}

LEAN_EXPORT uint64_t el2_hal_cpu_id(void) {
    uint64_t v = 0ULL;
    __asm__ __volatile__("mrs %0, tpidr_el2" : "=r"(v));
    return v;
}
LEAN_EXPORT lean_object * el2_hal_idle_wait(uint64_t t) { el2_idle_wait(t); return lean_box(0); }

LEAN_EXPORT lean_object * el2_hal_dmb(void) {
    __asm__ __volatile__("dmb ish" ::: "memory");
    return lean_box(0);
}

LEAN_EXPORT lean_object * el2_hal_ic_iallu(void) {
    __asm__ __volatile__("dsb sy\n ic iallu\n dsb sy\n isb" ::: "memory");
    return lean_box(0);
}

LEAN_EXPORT uint64_t el2_hal_enable_dit(void) { return el2_enable_dit(); }
LEAN_EXPORT lean_object * el2_hal_dcache_clean(uint64_t pa, uint64_t sz) { el2_dcache_clean_range(pa, sz); return lean_box(0); }
LEAN_EXPORT lean_object * el2_hal_dcache_civac(uint64_t pa, uint64_t sz) { el2_dcache_civac_range(pa, sz); return lean_box(0); }
LEAN_EXPORT lean_object * el2_hal_enable_mmu(uint64_t l1_pa, uint64_t tcr) { el2_enable_mmu_caches(l1_pa, tcr); return lean_box(0); }
LEAN_EXPORT lean_object * el2_hal_install_stage2(uint64_t l1_pa, uint64_t vtcr) { el2_install_stage2(l1_pa, vtcr); return lean_box(0); }

LEAN_EXPORT lean_object * el2_hal_enter_el1(uint64_t entry, uint64_t sp,
                                            uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3) {
    el2_enter_el1(entry, sp, a0, a1, a2, a3);
    return lean_box(0);
}

LEAN_EXPORT uint64_t el2_hal_call_el1(uint64_t entry, uint64_t sp,
                                      uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3) {
    return el2_call_el1(&g_el1_ret_ctx, entry, sp, a0, a1, a2, a3);
}

LEAN_EXPORT lean_object * el2_hal_return_el1(uint64_t ret_val) {
    if (g_el1_ret_ctx.active != 0ULL) {
        el2_return_from_el1(&g_el1_ret_ctx, ret_val);
    }
    return lean_box(0);
}

LEAN_EXPORT lean_object * el2_hal_psci_off(void) {
    el2_psci_system_off();
}

LEAN_EXPORT lean_object * el2_hal_kexec_jump(uint64_t src_pa, uint64_t dst_pa,
                                             uint64_t img_len, uint64_t fdt_pa, uint64_t clean_len) {
    const uint8_t * tsrc = (const uint8_t *)(uintptr_t)el2_kexec_trampoline;
    size_t tsz = (size_t)((const uint8_t *)(uintptr_t)el2_kexec_trampoline_end - tsrc);
    uint8_t * tdst = (uint8_t *)(uintptr_t)0x87410000ULL;
    for (size_t i = 0u; i < tsz; i++) tdst[i] = tsrc[i];
    el2_dcache_civac_range(src_pa, (img_len + 63ULL) & ~63ULL);
    el2_dcache_civac_range(0x87400000ULL, 4096ULL);
    el2_dcache_civac_range(0x87410000ULL, 4096ULL);
    __asm__ __volatile__("dsb sy\n ic iallu\n dsb sy\n isb" ::: "memory");
    typedef void __attribute__((noreturn)) (*tramp_t)(uint64_t, uint64_t, uint64_t, uint64_t, uint64_t);
    ((tramp_t)(uintptr_t)0x87410000ULL)(src_pa, dst_pa, (img_len + 7ULL) & ~7ULL, fdt_pa, clean_len);
}

/* ----------------------------------------------------------------------------
 * Entrypoints Referenced by pixel_boot.S
 * ---------------------------------------------------------------------------- */

void pixel_main(uint64_t fdt_pa, uint64_t runtime_base) {
    ln_uk_heap_init((uintptr_t)g_el2_heap, (uintptr_t)(g_el2_heap + sizeof(g_el2_heap)));
    lean_object * r = initialize_silo_SiloEl2_Core(1u);
    if (r) lean_dec(r);
    silo_el2_lean_main(fdt_pa, runtime_base);
    for (;;) __asm__ __volatile__("wfe" ::: "memory");
}

void el2_handle_lower_sync(uint64_t * tf) {
    uint64_t esr = 0ULL, far = 0ULL;
    __asm__ __volatile__("mrs %0, esr_el2" : "=r"(esr));
    __asm__ __volatile__("mrs %0, far_el2" : "=r"(far));
    silo_el2_lean_trap((uint64_t)(uintptr_t)tf, esr, far);
}

void el2_panic_ext(uint64_t esr, uint64_t elr, uint64_t far,
                   uint64_t lr, uint64_t sp, uint64_t vec_kind) {
    (void)esr; (void)far; (void)lr; (void)sp; (void)vec_kind;
    if (elr >= 0x80000000ULL) {
        volatile uint32_t * p = (volatile uint32_t *)0xFAC00000ULL;
        for (uint32_t i = 0u; i < 1080u * 16u; i++) p[i] = 0xFFFF0000u;
        el2_dcache_clean_range(0xFAC00000ULL, 1080ULL * 16ULL * 4ULL);
    }
    for (;;) __asm__ __volatile__("wfe" ::: "memory");
}

void el2_secondary_main(void) {
    for (;;) __asm__ __volatile__("wfe" ::: "memory");
}
