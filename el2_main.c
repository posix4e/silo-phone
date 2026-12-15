#include <stddef.h>
#include <stdint.h>
#include <lean/lean.h>
#include "LNHvcCaps.h"

/* ============================================================================
 * Memory map (QEMU virt, RAM at 0x4000_0000)
 * ============================================================================ */
#define UART0_BASE          0x09000000ULL
#define RAM_BASE            0x40000000ULL
#define SILO_SECRET_ADDR    0x40800000ULL  /* Inside Silo private EL2 RAM (block 4) */
#define SILO_SECRET_CANARY  0xDEADBEEFCAFE5110ULL
#define SHARED_REGION_BASE  0x42000000ULL  /* Block 16 (2 MiB, RW, XN) */
#define SHARED_REGION_SIZE  0x00200000ULL
#define BLOB_VM_BASE             0x43000000ULL  /* Blocks 24..47 (48 MiB, RWX) */
#define BLOB_VM_STACK_TOP        0x45FC0000ULL
#define SILO_TRUSTED_TOP_BAND_PX 170ULL
#define SILO_HVC_FB_SUBMIT       5ULL
#define SILO_HVC_VOICE_FRAME     6ULL
#define SILO_VOIP_PCM_MAGIC      0x564F49505F50434DULL
#define SILO_VOIP_MAX_SAMPLES    160ULL

/* Lean 4 exported functions from SiloEl2.lean (compiled with lean4-secret) */
extern uint64_t silo_stage2_policy(uint64_t blockIdx);
extern uint64_t silo_filter_smc(uint64_t fid);
extern uint64_t silo_handle_hvc(uint64_t op, uint64_t arg0, uint64_t arg1, uint64_t arg2);

/* Assembly helpers from el2_boot.S */
extern uint64_t el2_enable_dit(void);
extern void el2_install_stage2(uint64_t l1_phys, uint64_t vtcr);
extern void el2_enter_el1(uint64_t entry, uint64_t sp_el1);
extern void el2_psci_system_off(void);

/* Embedded EL1 Blob VM binary (linked into .rodata) */
extern const uint8_t _blob_vm_start[];
extern const uint8_t _blob_vm_end[];

/* ============================================================================
 * Minimal PL011 UART0 Console
 * ============================================================================ */
static void uart_putc(char c) {
    volatile uint32_t * dr = (volatile uint32_t *)(uintptr_t)(UART0_BASE + 0x00);
    volatile uint32_t * fr = (volatile uint32_t *)(uintptr_t)(UART0_BASE + 0x18);
    while (*fr & (1u << 5)) {} /* TXFF */
    *dr = (uint32_t)(uint8_t)c;
}

static void uart_puts(const char * s) {
    while (*s) {
        if (*s == '\n') uart_putc('\r');
        uart_putc(*s++);
    }
}

static void uart_puthex(uint64_t v) {
    static const char hex[] = "0123456789abcdef";
    uart_puts("0x");
    for (int i = 60; i >= 0; i -= 4) {
        uart_putc(hex[(v >> i) & 0xf]);
    }
}

static void uart_putdec(uint64_t v) {
    char buf[24];
    int i = 0;
    if (v == 0) { uart_putc('0'); return; }
    while (v > 0) {
        buf[i++] = (char)('0' + (v % 10));
        v /= 10;
    }
    while (i > 0) uart_putc(buf[--i]);
}

/* ============================================================================
 * Tiny freestanding Lean 4 bare-metal runtime (for @[secret] + @* objects)
 * ============================================================================ */
static uint8_t lean_heap[65536] __attribute__((aligned(16)));
static size_t lean_heap_pos = 0;
static size_t total_secret_bytes_wiped = 0;
static size_t total_secret_wipes = 0;

void * memcpy(void * dst, const void * src, size_t n) {
    uint8_t * d = (uint8_t *)dst;
    const uint8_t * s = (const uint8_t *)src;
    for (size_t i = 0; i < n; i++) d[i] = s[i];
    return dst;
}

void * memset(void * dst, int c, size_t n) {
    uint8_t * d = (uint8_t *)dst;
    for (size_t i = 0; i < n; i++) d[i] = (uint8_t)c;
    return dst;
}

lean_object * lean_alloc_ctor(unsigned tag, unsigned num_objs, unsigned scalar_sz) {
    size_t sz = sizeof(lean_ctor_object) + sizeof(void *) * (size_t)num_objs + (size_t)scalar_sz;
    sz = (sz + 15u) & ~(size_t)15u;
    if (lean_heap_pos + sz > sizeof(lean_heap)) {
        uart_puts("[EL2/SILO] FATAL: Lean heap exhausted\n");
        el2_psci_system_off();
    }
    lean_object * o = (lean_object *)&lean_heap[lean_heap_pos];
    lean_heap_pos += sz;
    o->m_rc = 1;
    o->m_cs_sz = (uint16_t)sz;
    o->m_other = (uint8_t)num_objs;
    o->m_tag = (uint8_t)tag;
    return o;
}

void lean_free_small_object(lean_object * o) {
    (void)o; /* Bump arena in Phase 0; payload already zeroed by lean_wipe_free_ctor */
}

void lean_dec_ref(lean_object * o) {
    if (o && o->m_rc > 0) o->m_rc--;
}

void el2_record_secret_wipe(size_t bytes) {
    total_secret_bytes_wiped += bytes;
    total_secret_wipes += 1;
}

/* ============================================================================
 * Hardware Boundary called by SiloEl2.lean (bounds-checked DeviceRegion access)
 * ============================================================================ */
uint64_t el2_device_copy_word(uint64_t offset) {
    if ((offset & 7ULL) != 0 || offset + 8ULL > SHARED_REGION_SIZE) return 0;
    /* Single volatile copy-out from untrusted DeviceRegion (no double-fetch TOCTOU) */
    volatile uint64_t * p = (volatile uint64_t *)(uintptr_t)(SHARED_REGION_BASE + offset);
    uint64_t val = *p;
    __asm__ __volatile__("dmb ish" ::: "memory");
    return val;
}

lean_obj_res el2_device_write_word(uint64_t offset, uint64_t val) {
    if ((offset & 7ULL) != 0 || offset + 8ULL > SHARED_REGION_SIZE) return lean_box(0);
    volatile uint64_t * p = (volatile uint64_t *)(uintptr_t)(SHARED_REGION_BASE + offset);
    *p = val;
    __asm__ __volatile__("dmb ish" ::: "memory");
    return lean_box(0);
}

lean_obj_res el2_uart_puts_tag(uint64_t tag, uint64_t a, uint64_t b) {
    switch (tag) {
    case 1:
        uart_puts("[EL2/SILO] Lean HVC(MODEM_SMS): copied magic=");
        uart_puthex(a);
        uart_puts(" len=");
        uart_putdec(b);
        uart_puts("\n");
        break;
    case 11:
        uart_puts("[EL2/SILO] Lean HVC(MODEM_SMS): valid SMS -> sender=");
        uart_puthex(a);
        uart_puts(", replied ACK_BEEP to DeviceRegion\n");
        break;
    case 2:
        uart_puts("[EL2/SILO] Lean HVC(CAMERA_FRAME): copied magic=");
        uart_puthex(a);
        uart_puts(" bytes=");
        uart_putdec(b);
        uart_puts("\n");
        break;
    case 22:
        uart_puts("[EL2/SILO] Lean HVC(CAMERA_FRAME): accepted ");
        uart_putdec(a);
        uart_puts("x");
        uart_putdec(b);
        uart_puts(" frame descriptor, ACK written\n");
        break;
    case 3:
        uart_puts("[EL2/SILO] Lean HVC(VAULT_UNLOCK): @[secret] CT verify -> ");
        uart_puts(a ? "MATCH (1)" : "REJECT (0)");
        uart_puts(" [secret wipes so far: ");
        uart_putdec(total_secret_wipes);
        uart_puts(" objects, ");
        uart_putdec(total_secret_bytes_wiped);
        uart_puts(" bytes zeroed]\n");
        break;
    case 4:
        uart_puts("[EL2/SILO] Lean HVC(BLOB_VM_DONE): guest reported ");
        uart_putdec(a);
        uart_puts(" tests passed\n");
        break;
    default:
        uart_puts("[EL2/SILO] Lean HVC(UNKNOWN) op=");
        uart_putdec(a);
        uart_puts("\n");
        break;
    }
    return lean_box(0);
}

/* ============================================================================
 * Stage-2 Translation Tables (4 KiB granule, 39-bit IPA, SL0=1)
 * ============================================================================ */
static uint64_t s2_l1[512] __attribute__((aligned(4096)));
static uint64_t s2_l2_ram[512] __attribute__((aligned(4096)));

#define S2_DESC_BLOCK   0x1ULL
#define S2_DESC_TABLE   0x3ULL
#define S2_MEMATTR_DEV  (0x0ULL << 2)  /* Device-nGnRnE */
#define S2_MEMATTR_NORM (0xFULL << 2)  /* Normal Inner/Outer WB RW */
#define S2_AP_RW        (0x3ULL << 6)
#define S2_SH_NONE      (0x0ULL << 8)
#define S2_SH_INNER     (0x3ULL << 8)
#define S2_AF           (1ULL << 10)
#define S2_XN           (1ULL << 54)

static void build_stage2_from_lean_policy(void) {
    memset(s2_l1, 0, sizeof(s2_l1));
    memset(s2_l2_ram, 0, sizeof(s2_l2_ram));

    /* L1[0]: 0x0000_0000 .. 0x3FFF_FFFF (MMIO space: PL011 UART, etc.) -> Device RW, XN */
    s2_l1[0] = 0x00000000ULL | S2_DESC_BLOCK | S2_MEMATTR_DEV | S2_AP_RW | S2_SH_NONE | S2_AF | S2_XN;

    /* L1[1]: 0x4000_0000 .. 0x7FFF_FFFF (RAM) -> L2 table of 2 MiB blocks decided by Lean! */
    s2_l1[1] = ((uint64_t)(uintptr_t)s2_l2_ram) | S2_DESC_TABLE;

    uint64_t unmapped_cnt = 0, shared_cnt = 0, guest_cnt = 0;
    for (uint64_t i = 0; i < 512; i++) {
        uint64_t pa = RAM_BASE + (i << 21);
        uint64_t perm = silo_stage2_policy(i);
        if (perm == 0) {
            s2_l2_ram[i] = 0;
            unmapped_cnt++;
        } else if (perm == 1) {
            /* Shared DeviceRegion: Normal WB, RW, XN */
            s2_l2_ram[i] = pa | S2_DESC_BLOCK | S2_MEMATTR_NORM | S2_AP_RW | S2_SH_INNER | S2_AF | S2_XN;
            shared_cnt++;
        } else if (perm == 2) {
            /* Untrusted EL1 Blob VM RAM: Normal WB, RWX */
            s2_l2_ram[i] = pa | S2_DESC_BLOCK | S2_MEMATTR_NORM | S2_AP_RW | S2_SH_INNER | S2_AF;
            guest_cnt++;
        }
    }

    /* Read physical address range from ID_AA64MMFR0_EL1[3:0] */
    uint64_t mmfr0 = 0;
    __asm__ __volatile__("mrs %0, id_aa64mmfr0_el1" : "=r"(mmfr0));
    uint64_t pa_range = mmfr0 & 0x7ULL;
    if (pa_range > 5) pa_range = 5;

    /* VTCR_EL2: RES1(31) | PS(18:16) | TG0=4K(15:14=0) | SH0=IS(13:12=3) |
     *           ORGN0=WB(11:10=1) | IRGN0=WB(9:8=1) | SL0=L1(7:6=1) | T0SZ=25(39-bit IPA) */
    uint64_t vtcr = (1ULL << 31) | (pa_range << 16) | (3ULL << 12) | (1ULL << 10) | (1ULL << 8) | (1ULL << 6) | 25ULL;
    el2_install_stage2((uint64_t)(uintptr_t)s2_l1, vtcr);

    uart_puts("[EL2/SILO] Stage-2 installed from Lean policy: ");
    uart_putdec(shared_cnt);
    uart_puts(" shared 2MiB block (RW/NX), ");
    uart_putdec(guest_cnt);
    uart_puts(" guest 2MiB blocks (RWX), ");
    uart_putdec(unmapped_cnt);
    uart_puts(" blocks UNMAPPED (incl. Silo EL2 RAM)\n");
}

/* ============================================================================
 * EL2 Synchronous Trap Handler for Lower EL (EL1 Blob VM)
 * ============================================================================ */
struct trap_frame {
    uint64_t x[31];
    uint64_t elr;
    uint64_t spsr;
    uint64_t pad;
};

static uint64_t traps_stage2_blocked = 0;
static uint64_t traps_smc_blocked = 0;
static uint64_t traps_hvc_handled = 0;
static uint64_t traps_hvc_cap_allowed = 0;
static uint64_t traps_hvc_cap_denied = 0;
static uint64_t traps_fb_submits_accepted = 0;
static uint64_t traps_fb_band_denied = 0;
static uint64_t traps_voice_accepted = 0;
static uint64_t traps_voice_denied = 0;

void el2_panic(uint64_t esr, uint64_t elr, uint64_t far) {
    uart_puts("[EL2/SILO] UNEXPECTED EXCEPTION! ESR=");
    uart_puthex(esr);
    uart_puts(" ELR=");
    uart_puthex(elr);
    uart_puts(" FAR=");
    uart_puthex(far);
    uart_puts("\n");
    el2_psci_system_off();
}

void el2_handle_lower_sync(struct trap_frame * tf) {
    uint64_t esr = 0, far = 0, hpfar = 0;
    __asm__ __volatile__("mrs %0, esr_el2" : "=r"(esr));
    __asm__ __volatile__("mrs %0, far_el2" : "=r"(far));
    __asm__ __volatile__("mrs %0, hpfar_el2" : "=r"(hpfar));

    uint64_t ec = (esr >> 26) & 0x3FULL;

    if (ec == 0x24) {
        /* Stage-2 Data Abort from EL1! */
        uint64_t ipa = ((hpfar & 0x000000FFFFFFF0ULL) << 8) | (far & 0xFFFULL);
        traps_stage2_blocked++;
        uart_puts("[EL2/SILO] HARDWARE STAGE-2 FAULT BLOCKED! EL1 attempted access to IPA=");
        uart_puthex(ipa);
        uart_puts(" (ESR=");
        uart_puthex(esr);
        uart_puts(") -> denied!\n");
        /* Return fault sentinel in x0 and skip the 4-byte faulting ldr/str so test guest continues */
        tf->x[0] = 0xFA01700000000000ULL;
        tf->elr += 4;
        return;
    }

    if (ec == 0x17) {
        /* SMC trapped from EL1 via HCR_EL2.TSC */
        uint64_t fid = tf->x[0];
        uint64_t allowed = silo_filter_smc(fid);
        if (!allowed) {
            traps_smc_blocked++;
            uart_puts("[EL2/SILO] TRAPPED SMC BLOCKED by Lean filter! fid=");
            uart_puthex(fid);
            uart_puts(" -> returning NOT_SUPPORTED (-1)\n");
            tf->x[0] = 0xFFFFFFFFFFFFFFFFULL;
            tf->elr += 4; /* SMC prefers returning to SMC instr itself */
            return;
        }
        if (fid == 0x84000000ULL) {
            /* Emulate PSCI_VERSION 1.1 */
            tf->x[0] = 0x00010001ULL;
            tf->elr += 4;
            return;
        }
        el2_psci_system_off();
    }

    if (ec == 0x16) {
        /* LeanNative capability HVC opcodes (0x0100..0x01FF) gated by generated LNHvcCaps.h */
        uint64_t op = tf->x[0];
        if (op >= 0x0100ULL && op <= 0x01FFULL) {
            if (ln_hvc_allowed((uint16_t)op)) {
                traps_hvc_cap_allowed++;
                uart_puts("[EL2/SILO] HVC CAP ALLOWED op=");
                uart_puthex(op);
                uart_puts("\n");
                tf->x[0] = 1ULL;
            } else {
                traps_hvc_cap_denied++;
                uart_puts("[EL2/SILO] HVC CAP DENIED (EPERM) op=");
                uart_puthex(op);
                uart_puts("\n");
                tf->x[0] = 0xFFFFFFFFFFFFFFFFULL;
            }
            /* HVC ELR_EL2 already points to next instruction */
            return;
        }
        /* Split-trust EL1 framebuffer submission gate (op 5) */
        if (op == SILO_HVC_FB_SUBMIT) {
            uint64_t fb_hash = tf->x[1];
            uint64_t min_y_px = tf->x[2];
            if (min_y_px < SILO_TRUSTED_TOP_BAND_PX) {
                traps_fb_band_denied++;
                uart_puts("[EL2/SILO] SPLIT-TRUST FB DENIED (EPERM): EL1 min_y=");
                uart_putdec(min_y_px);
                uart_puts(" intrudes into EL2 trusted band [0, 170)\n");
                tf->x[0] = 0xFFFFFFFFFFFFFFFFULL;
                return;
            }
            uint64_t owner_hash = el2_device_copy_word(320);
            uint64_t issues = el2_device_copy_word(328);
            uint64_t node_cnt = el2_device_copy_word(336);
            uint64_t glyph_cnt = el2_device_copy_word(344);
            if (fb_hash == 0 || owner_hash == 0 || issues != 0) {
                tf->x[0] = 0xFFFFFFFFFFFFFFFFULL;
                return;
            }
            traps_fb_submits_accepted++;
            uart_puts("[EL2/SILO] SPLIT-TRUST FB ACCEPTED: min_y=");
            uart_putdec(min_y_px);
            uart_puts(" fb_hash=");
            uart_puthex(fb_hash);
            uart_puts(" owner_hash=");
            uart_puthex(owner_hash);
            uart_puts(" issues=0 nodes=");
            uart_putdec(node_cnt);
            uart_puts(" glyphs=");
            uart_putdec(glyph_cnt);
            uart_puts("\n");
            tf->x[0] = 1ULL;
            return;
        }
        /* Voice HVC frame gate (op 6): enforces AUTO-NET ordering & <= 160-sample PCMU frame */
        if (op == SILO_HVC_VOICE_FRAME) {
            uint64_t sample_count = tf->x[1];
            uint64_t route_mode = tf->x[2];
            uint64_t magic = el2_device_copy_word(384);
            uint64_t checksum = el2_device_copy_word(392);
            uint64_t route_shm = el2_device_copy_word(400);
            uint64_t auto_net_done = el2_device_copy_word(408);
            if (auto_net_done != 1ULL || magic != SILO_VOIP_PCM_MAGIC ||
                sample_count < 1ULL || sample_count > SILO_VOIP_MAX_SAMPLES ||
                route_mode > 1ULL || route_mode != route_shm) {
                traps_voice_denied++;
                uart_puts("[EL2/SILO] VOICE HVC DENIED (EPERM): auto_net=");
                uart_putdec(auto_net_done);
                uart_puts(" samples=");
                uart_putdec(sample_count);
                uart_puts(" route=");
                uart_putdec(route_mode);
                uart_puts("\n");
                tf->x[0] = 0xFFFFFFFFFFFFFFFFULL;
                return;
            }
            el2_device_write_word(416, checksum ^ 0x564F4950ULL);
            traps_voice_accepted++;
            uart_puts("[EL2/SILO] VOICE HVC ACCEPTED: route=");
            uart_puts(route_mode == 0ULL ? "WIFI_SIP" : "MODEM_SIT");
            uart_puts(" samples=");
            uart_putdec(sample_count);
            uart_puts(" (");
            uart_putdec(sample_count * 2ULL);
            uart_puts(" B) codec=PCMU_8K\n");
            tf->x[0] = 1ULL;
            return;
        }
        /* Legacy HVC doorbell from EL1 (ops 0..4) -> dispatch directly into compiled Lean 4! */
        traps_hvc_handled++;
        uint64_t res = silo_handle_hvc(tf->x[0], tf->x[1], tf->x[2], tf->x[3]);
        if (res == 0x51100000ULL) {
            uart_puts("\n=== SILO EL2 SIMULATION SUMMARY ===\n");
            uart_puts("  Stage-2 attacks blocked : "); uart_putdec(traps_stage2_blocked); uart_puts("\n");
            uart_puts("  Forbidden SMCs blocked  : "); uart_putdec(traps_smc_blocked); uart_puts("\n");
            uart_puts("  Lean HVC IPCs handled   : "); uart_putdec(traps_hvc_handled); uart_puts("\n");
            uart_puts("  LeanNative HVC caps allowed: "); uart_putdec(traps_hvc_cap_allowed); uart_puts("\n");
            uart_puts("  LeanNative HVC caps denied : "); uart_putdec(traps_hvc_cap_denied); uart_puts("\n");
            uart_puts("  Split-trust FB accepted : "); uart_putdec(traps_fb_submits_accepted); uart_puts("\n");
            uart_puts("  Split-trust band denied : "); uart_putdec(traps_fb_band_denied); uart_puts("\n");
            uart_puts("  Voice HVC accepted      : "); uart_putdec(traps_voice_accepted); uart_puts("\n");
            uart_puts("  Voice HVC denied        : "); uart_putdec(traps_voice_denied); uart_puts("\n");
            uart_puts("  @[secret] wipes executed: "); uart_putdec(total_secret_wipes);
            uart_puts(" ("); uart_putdec(total_secret_bytes_wiped); uart_puts(" bytes zeroed)\n");
            uart_puts("  Status                  : ALL CHECKS PASSED -> PSCI SYSTEM_OFF\n");
            uart_puts("===================================\n");
            el2_psci_system_off();
        }
        tf->x[0] = res;
        /* HVC ELR_EL2 already points to next instruction */
        return;
    }

    el2_panic(esr, tf->elr, far);
}

/* ============================================================================
 * EL2 Main
 * ============================================================================ */
void el2_main(void) {
    uint64_t cur_el = 0;
    __asm__ __volatile__("mrs %0, CurrentEL" : "=r"(cur_el));
    cur_el >>= 2;

    uart_puts("\n============================================================\n");
    uart_puts("[EL2/SILO] Lean 4 Silo Hypervisor booting at CurrentEL=");
    uart_putdec(cur_el);
    uart_puts("\n");

    uint64_t dit = el2_enable_dit();
    uart_puts("[EL2/SILO] Hardware PSTATE.DIT: ");
    uart_puts(dit ? "ENABLED (FEAT_DIT active)\n" : "not advertised by CPU\n");

    /* Plant secret canary in Silo's private EL2 RAM (block 4 = 0x4080_0000) */
    volatile uint64_t * vault_canary = (volatile uint64_t *)(uintptr_t)SILO_SECRET_ADDR;
    *vault_canary = SILO_SECRET_CANARY;
    uart_puts("[EL2/SILO] Planted private EL2 secret canary at ");
    uart_puthex(SILO_SECRET_ADDR);
    uart_puts(" (UNMAPPED in Stage-2)\n");

    /* Zero shared DeviceRegion */
    memset((void *)(uintptr_t)SHARED_REGION_BASE, 0, 4096);

    /* Copy embedded untrusted EL1 Blob VM into guest RAM at 0x4300_0000 */
    size_t vm_len = (size_t)(_blob_vm_end - _blob_vm_start);
    memcpy((void *)(uintptr_t)BLOB_VM_BASE, _blob_vm_start, vm_len);
    __asm__ __volatile__("dsb sy\n ic iallu\n dsb sy\n isb" ::: "memory");
    uart_puts("[EL2/SILO] Loaded untrusted EL1 Blob VM (");
    uart_putdec(vm_len);
    uart_puts(" bytes) at ");
    uart_puthex(BLOB_VM_BASE);
    uart_puts("\n");

    /* Build & install Stage-2 page tables from Lean's proved stage2Policy */
    build_stage2_from_lean_policy();

    uart_puts("[EL2/SILO] Dropping into caged EL1 Blob VM via ERET...\n");
    uart_puts("============================================================\n\n");
    el2_enter_el1(BLOB_VM_BASE, BLOB_VM_STACK_TOP);
}
