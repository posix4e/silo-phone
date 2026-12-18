/* Minimal Freestanding ARM64 EL2 Hardware Abstraction Layer
 *
 * Bridges pixel_boot.S + hardware MMIO/caches/Stage-2/GICv3/CNTHP/SMP/kexec to
 * Pure Lean 4 EL2 (`SiloEl2Core` compiled with lean4-stack-v4).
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
extern void     el2_install_stage2(uint64_t vttbr, uint64_t vtcr);
extern void     el2_tlbi_vmid(uint64_t vttbr);
extern void     el2_enter_el1(uint64_t entry, uint64_t sp_el1, uint64_t a0,
                              uint64_t a1, uint64_t a2, uint64_t a3);
extern uint64_t el2_call_el1(void * ctx, uint64_t entry, uint64_t sp_el1,
                             uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3);
extern uint64_t el2_call_vcpu(void * ctx, void * vcpu);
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
extern void     el2_wfi_wait(void);
extern void     el2_hyp_lock(void);
extern void     el2_hyp_unlock(void);
extern uint64_t el2_secondary_entry_pa(void);

/* Pure-Lean EL2 entrypoints (compiled from SiloEl2.Core via Lake) */
extern lean_object * initialize_silo_SiloEl2_Core(uint8_t builtin);
extern void          silo_el2_lean_main(uint64_t fdt_pa, uint64_t runtime_base);
extern void          silo_el2_lean_trap(uint64_t tf_pa, uint64_t esr, uint64_t far);

/* Weak hooks implemented by SiloEl2.Stage2 / SiloEl2.Scheduler when linked */
__attribute__((weak)) void    silo_el2_apply_guest_wx(uint64_t entry_pa) { (void)entry_pa; }
__attribute__((weak)) void    silo_el2_lean_irq(uint64_t tf_pa, uint64_t intid) { (void)tf_pa; (void)intid; }
__attribute__((weak)) void    silo_el2_secondary_init(uint64_t cpu_id) { (void)cpu_id; }
__attribute__((weak)) int64_t silo_el2_secondary_schedule(uint64_t cpu_id) { (void)cpu_id; return -2; }

/* Static 4 KiB-aligned page tables, Multi-VMID Stage-2 L1/L2/L3 pools, and vCPU contexts */
#define EL2_MAX_VMIDS   8u
#define EL2_S2_L2_POOL  16u
#define EL2_S2_L3_POOL  256u
#define EL2_MAX_VCPUS   8u

static uint64_t g_el2_mmu_l1[512]                __attribute__((aligned(4096)));
static uint64_t g_el2_mmu_l2_gb3[512]            __attribute__((aligned(4096)));
static uint64_t g_s2_l1_pool[EL2_MAX_VMIDS][512] __attribute__((aligned(4096)));
static uint64_t g_s2_l2_pool[EL2_S2_L2_POOL][512] __attribute__((aligned(4096)));
static uint64_t g_s2_l3_pool[EL2_S2_L3_POOL][512] __attribute__((aligned(4096)));
static uint8_t  g_el2_heap[1048576]              __attribute__((aligned(16)));
static uint8_t  g_el2_scratch[32768]             __attribute__((aligned(4096)));
static uint8_t  g_usb_dma_arena[16384]           __attribute__((aligned(4096)));

struct el2_el1_ret_ctx {
    uint64_t x19_to_x28[10];
    uint64_t fp;
    uint64_t lr;
    uint64_t sp;
    uint64_t active;
};

struct el2_vcpu_ctx {
    uint64_t x[31];       /* 0x000 .. 0x0F0 */
    uint64_t elr_el2;     /* 0x0F8 */
    uint64_t spsr_el2;    /* 0x100 */
    uint64_t sp_el1;      /* 0x108 */
    uint64_t cptr_el2;    /* 0x110 */
    uint64_t vttbr_el2;   /* 0x118 */
    uint64_t vmid;        /* 0x120 */
    uint64_t cpacr_el1;   /* 0x128 */
    uint64_t sctlr_el1;   /* 0x130 */
    uint64_t hcr_el2;     /* 0x138 */
    uint64_t sp_el0;      /* 0x140 */
    uint64_t tpidr_el1;   /* 0x148 */
    uint64_t state;       /* 0x150 */
    uint64_t core_id;     /* 0x158 */
    uint64_t wake_tick;   /* 0x160 */
    uint64_t exit_code;   /* 0x168 */
    uint64_t ticks_run;   /* 0x170 */
    uint64_t enable_neon; /* 0x178 */
    uint64_t vbar_el1;    /* 0x180 */
    uint64_t elr_el1;     /* 0x188 */
    uint64_t spsr_el1;    /* 0x190 */
    uint64_t esr_el1;     /* 0x198 */
    uint64_t far_el1;     /* 0x1A0 */
    uint64_t tpidr_el0;   /* 0x1A8 */
    uint64_t ich_lr0;     /* 0x1B0 */
    uint64_t ich_vmcr;    /* 0x1B8 */
    uint64_t ttbr0_el1;   /* 0x1C0 */
    uint64_t tcr_el1;     /* 0x1C8 */
    uint64_t mair_el1;    /* 0x1D0 */
    uint64_t rsvd_ctx;    /* 0x1D8 */
};

_Static_assert(sizeof(struct el2_vcpu_ctx) == 0x1E0u, "el2_vcpu_ctx must match pixel_boot.S offsets");

static struct el2_el1_ret_ctx g_el1_ret_ctx[2];
static struct el2_vcpu_ctx    g_el2_vcpu_ctx[EL2_MAX_VCPUS] __attribute__((aligned(64)));

static volatile uint64_t g_smp_enabled        = 0ULL;
static volatile uint64_t g_cpu_online[2]      = { 1ULL, 0ULL };
static volatile uint64_t g_sec_mmu_l1_pa      = 0ULL;
static volatile uint64_t g_sec_tcr_el2        = 0ULL;
static volatile uint64_t g_sec_vtcr_el2       = 0ULL;
static volatile uint64_t g_timer_irq_count[2] = { 0ULL, 0ULL };
static volatile uint64_t g_curr_irq_fired[2]  = { 0ULL, 0ULL };

static inline uint64_t read_cpu_id(void) {
    uint64_t v = 0ULL;
    __asm__ __volatile__("mrs %0, tpidr_el2" : "=r"(v));
    return v;
}

void el2_hyp_unlock_if_smp(void) {
    if (__atomic_load_n(&g_smp_enabled, __ATOMIC_ACQUIRE) != 0ULL) {
        el2_hyp_unlock();
    }
}

void el2_hyp_lock_if_smp(void) {
    if (__atomic_load_n(&g_smp_enabled, __ATOMIC_ACQUIRE) != 0ULL) {
        el2_hyp_lock();
    }
}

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
 * Static Page-Table Base PAs, Multi-VMID Pools & vCPU Telemetry
 * ---------------------------------------------------------------------------- */

LEAN_EXPORT uint64_t el2_hal_mmu_l1_pa(void)       { return (uint64_t)(uintptr_t)g_el2_mmu_l1; }
LEAN_EXPORT uint64_t el2_hal_mmu_l2_gb3_pa(void)   { return (uint64_t)(uintptr_t)g_el2_mmu_l2_gb3; }
LEAN_EXPORT uint64_t el2_hal_s2_l1_pa(void)        { return (uint64_t)(uintptr_t)g_s2_l1_pool[0]; }
LEAN_EXPORT uint64_t el2_hal_s2_l2_pa(void)        { return (uint64_t)(uintptr_t)g_s2_l2_pool[0]; }
LEAN_EXPORT uint64_t el2_hal_s2_l1_base_pa(void)   { return (uint64_t)(uintptr_t)g_s2_l1_pool; }
LEAN_EXPORT uint64_t el2_hal_s2_l2_pool_pa(void)   { return (uint64_t)(uintptr_t)g_s2_l2_pool; }
LEAN_EXPORT uint64_t el2_hal_s2_l3_pool_pa(void)   { return (uint64_t)(uintptr_t)g_s2_l3_pool; }
LEAN_EXPORT uint64_t el2_hal_vcpu_ctx_pa(void)     { return (uint64_t)(uintptr_t)g_el2_vcpu_ctx; }
LEAN_EXPORT uint64_t el2_hal_vcpu_ctx_stride(void) { return (uint64_t)sizeof(struct el2_vcpu_ctx); }
LEAN_EXPORT uint64_t el2_hal_ret_ctx_active(void)  { return g_el1_ret_ctx[read_cpu_id() & 1ULL].active; }
LEAN_EXPORT uint64_t el2_hal_heap_live(void)       { return (uint64_t)ln_uk_heap_live_bytes(); }
LEAN_EXPORT uint64_t el2_hal_heap_peak(void)       { return (uint64_t)ln_uk_heap_peak_bytes(); }
LEAN_EXPORT uint64_t el2_hal_scratch_pa(void)      { return (uint64_t)(uintptr_t)g_el2_scratch; }
LEAN_EXPORT uint64_t el2_hal_usb_dma_pa(void)      { return (uint64_t)(uintptr_t)g_usb_dma_arena; }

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
 * System Registers, Cache/Memory Barriers, SMP Lock, GICv3 & CNTHP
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

LEAN_EXPORT uint64_t el2_hal_pfr0(void) {
    uint64_t v = 0ULL;
    __asm__ __volatile__("mrs %0, id_aa64pfr0_el1" : "=r"(v));
    return v;
}

LEAN_EXPORT uint64_t el2_hal_mpidr(void) {
    uint64_t v = 0ULL;
    __asm__ __volatile__("mrs %0, mpidr_el1" : "=r"(v));
    return v;
}

LEAN_EXPORT uint64_t el2_hal_current_el(void) {
    uint64_t v = 0ULL;
    __asm__ __volatile__("mrs %0, CurrentEL" : "=r"(v));
    return (v >> 2) & 3ULL;
}

LEAN_EXPORT uint64_t el2_hal_cpu_id(void) {
    return read_cpu_id();
}

LEAN_EXPORT lean_object * el2_hal_idle_wait(uint64_t t) {
    uint64_t smp = __atomic_load_n(&g_smp_enabled, __ATOMIC_ACQUIRE);
    if (smp) el2_hyp_unlock();
    el2_idle_wait(t);
    if (smp) el2_hyp_lock();
    return lean_box(0);
}

LEAN_EXPORT lean_object * el2_hal_wfi_wait(void) {
    uint64_t smp = __atomic_load_n(&g_smp_enabled, __ATOMIC_ACQUIRE);
    if (smp) el2_hyp_unlock();
    el2_wfi_wait();
    if (smp) el2_hyp_lock();
    return lean_box(0);
}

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

LEAN_EXPORT lean_object * el2_hal_enable_mmu(uint64_t l1_pa, uint64_t tcr) {
    g_sec_mmu_l1_pa = l1_pa;
    g_sec_tcr_el2 = tcr;
    el2_dcache_clean_range((uint64_t)(uintptr_t)&g_sec_mmu_l1_pa, 64ULL);
    el2_dcache_clean_range((uint64_t)(uintptr_t)&g_sec_tcr_el2, 64ULL);
    el2_enable_mmu_caches(l1_pa, tcr);
    return lean_box(0);
}

LEAN_EXPORT lean_object * el2_hal_install_stage2(uint64_t vttbr, uint64_t vtcr) {
    g_sec_vtcr_el2 = vtcr;
    el2_dcache_clean_range((uint64_t)(uintptr_t)&g_sec_vtcr_el2, 64ULL);
    el2_install_stage2(vttbr, vtcr);
    return lean_box(0);
}

LEAN_EXPORT lean_object * el2_hal_tlbi_vmid(uint64_t vttbr) {
    el2_tlbi_vmid(vttbr);
    return lean_box(0);
}

LEAN_EXPORT lean_object * el2_hal_hyp_lock(void)   { el2_hyp_lock();   return lean_box(0); }
LEAN_EXPORT lean_object * el2_hal_hyp_unlock(void) { el2_hyp_unlock(); return lean_box(0); }

LEAN_EXPORT lean_object * el2_hal_smp_set_enabled(uint64_t en) {
    uint64_t prev = __atomic_load_n(&g_smp_enabled, __ATOMIC_ACQUIRE);
    if (en != 0ULL && prev == 0ULL) {
        el2_hyp_lock();
        __atomic_store_n(&g_smp_enabled, 1ULL, __ATOMIC_RELEASE);
        el2_dcache_clean_range((uint64_t)(uintptr_t)&g_smp_enabled, 64ULL);
    } else if (en == 0ULL && prev != 0ULL) {
        __atomic_store_n(&g_smp_enabled, 0ULL, __ATOMIC_RELEASE);
        el2_hyp_unlock();
    }
    return lean_box(0);
}

LEAN_EXPORT uint64_t el2_hal_smp_is_enabled(void) {
    return __atomic_load_n(&g_smp_enabled, __ATOMIC_ACQUIRE);
}

LEAN_EXPORT uint64_t el2_hal_cpu_online(uint64_t cpu) {
    return __atomic_load_n(&g_cpu_online[cpu & 1ULL], __ATOMIC_ACQUIRE);
}

LEAN_EXPORT uint64_t el2_hal_secondary_entry_pa(void) {
    return el2_secondary_entry_pa();
}

/* GICv3 & CNTHP System Register Accessors */
#define DEFINE_SYSREG_RD(fn_name, reg_str) \
LEAN_EXPORT uint64_t fn_name(void) { \
    uint64_t v = 0ULL; \
    __asm__ __volatile__("mrs %0, " reg_str : "=r"(v)); \
    return v; \
}

#define DEFINE_SYSREG_WR(fn_name, reg_str) \
LEAN_EXPORT lean_object * fn_name(uint64_t v) { \
    __asm__ __volatile__("msr " reg_str ", %0\n isb" :: "r"(v) : "memory"); \
    return lean_box(0); \
}

DEFINE_SYSREG_RD(el2_hal_rd_vttbr,   "vttbr_el2")
DEFINE_SYSREG_WR(el2_hal_wr_vttbr,   "vttbr_el2")
DEFINE_SYSREG_RD(el2_hal_rd_cptr,    "cptr_el2")
DEFINE_SYSREG_WR(el2_hal_wr_cptr,    "cptr_el2")
DEFINE_SYSREG_RD(el2_hal_rd_cpacr,   "cpacr_el1")
DEFINE_SYSREG_WR(el2_hal_wr_cpacr,   "cpacr_el1")
DEFINE_SYSREG_RD(el2_hal_rd_sctlr1,  "sctlr_el1")
DEFINE_SYSREG_WR(el2_hal_wr_sctlr1,  "sctlr_el1")
DEFINE_SYSREG_RD(el2_hal_rd_hcr,     "hcr_el2")
DEFINE_SYSREG_WR(el2_hal_wr_hcr,     "hcr_el2")
DEFINE_SYSREG_RD(el2_hal_rd_sp_el0,  "sp_el0")
DEFINE_SYSREG_WR(el2_hal_wr_sp_el0,  "sp_el0")
DEFINE_SYSREG_RD(el2_hal_rd_tpidr1,  "tpidr_el1")
DEFINE_SYSREG_WR(el2_hal_wr_tpidr1,  "tpidr_el1")
DEFINE_SYSREG_RD(el2_hal_rd_vbar1,   "vbar_el1")
DEFINE_SYSREG_WR(el2_hal_wr_vbar1,   "vbar_el1")
DEFINE_SYSREG_RD(el2_hal_rd_elr1,    "elr_el1")
DEFINE_SYSREG_WR(el2_hal_wr_elr1,    "elr_el1")
DEFINE_SYSREG_RD(el2_hal_rd_spsr1,   "spsr_el1")
DEFINE_SYSREG_WR(el2_hal_wr_spsr1,   "spsr_el1")
DEFINE_SYSREG_RD(el2_hal_rd_tpidr0,  "tpidr_el0")
DEFINE_SYSREG_WR(el2_hal_wr_tpidr0,  "tpidr_el0")

DEFINE_SYSREG_RD(el2_hal_rd_icc_sre2,    "S3_4_C12_C9_5")
DEFINE_SYSREG_WR(el2_hal_wr_icc_sre2,    "S3_4_C12_C9_5")
DEFINE_SYSREG_WR(el2_hal_wr_icc_sre1,    "S3_0_C12_C12_5")
DEFINE_SYSREG_WR(el2_hal_wr_icc_pmr1,    "S3_0_C4_C6_0")
DEFINE_SYSREG_WR(el2_hal_wr_icc_bpr1,    "S3_0_C12_C12_3")
DEFINE_SYSREG_WR(el2_hal_wr_icc_ctlr1,   "S3_0_C12_C12_4")
DEFINE_SYSREG_WR(el2_hal_wr_icc_igrpen1, "S3_0_C12_C12_7")
DEFINE_SYSREG_RD(el2_hal_rd_icc_iar1,    "S3_0_C12_C12_0")
DEFINE_SYSREG_WR(el2_hal_wr_icc_eoir1,   "S3_0_C12_C12_1")
DEFINE_SYSREG_WR(el2_hal_wr_icc_sgi1r,   "S3_0_C12_C11_5")

DEFINE_SYSREG_WR(el2_hal_wr_ich_hcr,     "S3_4_C12_C11_0")
DEFINE_SYSREG_RD(el2_hal_rd_ich_vtr,     "S3_4_C12_C11_1")
DEFINE_SYSREG_RD(el2_hal_rd_ich_vmcr,    "S3_4_C12_C11_7")
DEFINE_SYSREG_WR(el2_hal_wr_ich_vmcr,    "S3_4_C12_C11_7")
DEFINE_SYSREG_RD(el2_hal_rd_ich_lr0,     "S3_4_C12_C12_0")
DEFINE_SYSREG_WR(el2_hal_wr_ich_lr0,     "S3_4_C12_C12_0")
DEFINE_SYSREG_RD(el2_hal_rd_ich_lr1,     "S3_4_C12_C12_1")
DEFINE_SYSREG_WR(el2_hal_wr_ich_lr1,     "S3_4_C12_C12_1")
DEFINE_SYSREG_RD(el2_hal_rd_ich_lr2,     "S3_4_C12_C12_2")
DEFINE_SYSREG_WR(el2_hal_wr_ich_lr2,     "S3_4_C12_C12_2")
DEFINE_SYSREG_RD(el2_hal_rd_ich_lr3,     "S3_4_C12_C12_3")
DEFINE_SYSREG_WR(el2_hal_wr_ich_lr3,     "S3_4_C12_C12_3")

DEFINE_SYSREG_RD(el2_hal_rd_cnthp_tval,  "S3_4_C14_C2_0")
DEFINE_SYSREG_WR(el2_hal_wr_cnthp_tval,  "S3_4_C14_C2_0")
DEFINE_SYSREG_RD(el2_hal_rd_cnthp_ctl,   "S3_4_C14_C2_1")
DEFINE_SYSREG_WR(el2_hal_wr_cnthp_ctl,   "S3_4_C14_C2_1")

LEAN_EXPORT uint64_t el2_hal_timer_irq_count(uint64_t cpu) {
    return __atomic_load_n(&g_timer_irq_count[cpu & 1ULL], __ATOMIC_ACQUIRE);
}

LEAN_EXPORT lean_object * el2_hal_reset_timer_irq_count(uint64_t cpu) {
    __atomic_store_n(&g_timer_irq_count[cpu & 1ULL], 0ULL, __ATOMIC_RELEASE);
    __atomic_store_n(&g_curr_irq_fired[cpu & 1ULL], 0ULL, __ATOMIC_RELEASE);
    return lean_box(0);
}

LEAN_EXPORT uint64_t el2_hal_curr_irq_fired(uint64_t cpu) {
    return __atomic_load_n(&g_curr_irq_fired[cpu & 1ULL], __ATOMIC_ACQUIRE);
}

/* EL1 / vCPU Entry & Kexec Transitions */
LEAN_EXPORT lean_object * el2_hal_enter_el1(uint64_t entry, uint64_t sp,
                                            uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3) {
    silo_el2_apply_guest_wx(entry);
    el2_enter_el1(entry, sp, a0, a1, a2, a3);
    return lean_box(0);
}

LEAN_EXPORT uint64_t el2_hal_call_el1(uint64_t entry, uint64_t sp,
                                      uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3) {
    silo_el2_apply_guest_wx(entry);
    uint64_t cpu = read_cpu_id() & 1ULL;
    return el2_call_el1(&g_el1_ret_ctx[cpu], entry, sp, a0, a1, a2, a3);
}

LEAN_EXPORT lean_object * el2_hal_return_el1(uint64_t ret_val) {
    uint64_t cpu = read_cpu_id() & 1ULL;
    if (g_el1_ret_ctx[cpu].active != 0ULL) {
        el2_return_from_el1(&g_el1_ret_ctx[cpu], ret_val);
    }
    return lean_box(0);
}

LEAN_EXPORT uint64_t el2_hal_call_vcpu(uint64_t slot) {
    uint64_t cpu = read_cpu_id() & 1ULL;
    return el2_call_vcpu(&g_el1_ret_ctx[cpu], &g_el2_vcpu_ctx[slot & 7ULL]);
}

LEAN_EXPORT lean_object * el2_hal_return_vcpu(uint64_t ret_val) {
    uint64_t cpu = read_cpu_id() & 1ULL;
    if (g_el1_ret_ctx[cpu].active != 0ULL) {
        el2_return_from_el1(&g_el1_ret_ctx[cpu], ret_val);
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
    uint64_t smp = __atomic_load_n(&g_smp_enabled, __ATOMIC_ACQUIRE);
    if (smp) el2_hyp_lock();
    silo_el2_lean_trap((uint64_t)(uintptr_t)tf, esr, far);
    if (smp) el2_hyp_unlock();
}

void el2_handle_lower_irq(uint64_t * tf) {
    uint64_t iar = 0ULL;
    __asm__ __volatile__("mrs %0, S3_0_C12_C12_0" : "=r"(iar));
    uint32_t intid = (uint32_t)(iar & 0xFFFFFFULL);
    uint64_t cpu = read_cpu_id() & 1ULL;
    if (intid == 26u) {
        uint64_t ctl = 2ULL;
        __asm__ __volatile__("msr S3_4_C14_C2_1, %0\n isb" :: "r"(ctl) : "memory");
        __atomic_add_fetch(&g_timer_irq_count[cpu], 1ULL, __ATOMIC_RELAXED);
    }
    if (intid < 1020u) {
        __asm__ __volatile__("msr S3_0_C12_C12_1, %0\n isb" :: "r"(iar) : "memory");
        uint64_t smp = __atomic_load_n(&g_smp_enabled, __ATOMIC_ACQUIRE);
        if (smp) el2_hyp_lock();
        silo_el2_lean_irq((uint64_t)(uintptr_t)tf, (uint64_t)intid);
        if (smp) el2_hyp_unlock();
    }
}

void el2_handle_curr_irq(void) {
    uint64_t iar = 0ULL;
    __asm__ __volatile__("mrs %0, S3_0_C12_C12_0" : "=r"(iar));
    uint32_t intid = (uint32_t)(iar & 0xFFFFFFULL);
    uint64_t cpu = read_cpu_id() & 1ULL;
    if (intid == 26u) {
        uint64_t ctl = 2ULL;
        __asm__ __volatile__("msr S3_4_C14_C2_1, %0\n isb" :: "r"(ctl) : "memory");
        __atomic_add_fetch(&g_timer_irq_count[cpu], 1ULL, __ATOMIC_RELAXED);
        __atomic_store_n(&g_curr_irq_fired[cpu], 1ULL, __ATOMIC_RELEASE);
    }
    if (intid < 1020u) {
        __asm__ __volatile__("msr S3_0_C12_C12_1, %0\n isb" :: "r"(iar) : "memory");
    }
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

void el2_secondary_main(uint64_t cpu_id) {
    (void)el2_enable_dit();
    if (g_sec_mmu_l1_pa != 0ULL && g_sec_tcr_el2 != 0ULL) {
        el2_enable_mmu_caches(g_sec_mmu_l1_pa, g_sec_tcr_el2);
    }
    if (g_sec_vtcr_el2 != 0ULL) {
        el2_install_stage2(0ULL, g_sec_vtcr_el2);
    }

    el2_hyp_lock();
    silo_el2_secondary_init(cpu_id);
    __atomic_store_n(&g_cpu_online[cpu_id & 1ULL], 1ULL, __ATOMIC_RELEASE);
    __asm__ __volatile__("dsb ish\n sev" ::: "memory");

    for (;;) {
        int64_t vcpu_idx = silo_el2_secondary_schedule(cpu_id);
        if (vcpu_idx >= 0 && vcpu_idx < (int64_t)EL2_MAX_VCPUS) {
            el2_call_vcpu(&g_el1_ret_ctx[cpu_id & 1ULL], &g_el2_vcpu_ctx[vcpu_idx]);
        } else if (vcpu_idx == -2) {
            el2_hyp_unlock();
            break;
        } else {
            el2_hyp_unlock();
            el2_wfi_wait();
            el2_hyp_lock();
        }
    }
    for (;;) __asm__ __volatile__("wfe" ::: "memory");
}
