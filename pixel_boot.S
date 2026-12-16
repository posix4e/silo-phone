.section .text.head, "ax"
.global _image_start
.global _start_el2
.global el2_enter_el1
.global el2_call_el1
.global el2_return_from_el1
.global el2_psci_system_off
.global el2_enable_dit
.global el2_enable_mmu_caches
.global el2_install_stage2
.global el2_dcache_clean_range
.global el2_dcache_civac_range
.global el2_smc4_raw
.global el2_smc8_raw
.global el2_probe_read32
.global el2_probe_write32
.global el2_guard_enter
.global el2_guard_leave
.global el2_guard_is_active
.global el2_debug_trigger_udf
.global el2_kexec_trampoline
.global el2_kexec_trampoline_end
.global el2_psci_call
.global el2_secondary_entry

/* ============================================================================
 * Standard 64-byte ARM64 Linux Image Header (required by Pixel ABL & QEMU -kernel)
 * ============================================================================ */
_image_start:
    b _start_el2                    /* 0x00: code0 */
    .word 0                         /* 0x04: code1 */
    .quad 0x00080000                /* 0x08: text_offset (512 KiB) */
    .quad _image_end - _image_start /* 0x10: image_size (includes .bss & stack) */
    .quad 0x000000000000000A        /* 0x18: flags = LE, 4K pages, load anywhere */
    .quad 0                         /* 0x20: res2 */
    .quad 0                         /* 0x28: res3 */
    .quad 0                         /* 0x30: res4 */
    .word 0x644d5241                /* 0x38: magic "ARM\x64" */
    .word 0                         /* 0x3c: res5 */

.section .text.boot, "ax"
_start_el2:
    /* Mask interrupts and tag Core 0 via tpidr_el2 */
    msr daifset, #0xf
    msr tpidr_el2, xzr

    /* Save x0 = FDT physical address from bootloader (ABL / QEMU) */
    mov x20, x0

    /* Compute actual runtime load address via PC-relative ADR */
    adr x19, _image_start

    /* Apply R_AARCH64_RELATIVE (type 1027) relocations in .rela.dyn */
    adrp x1, _rela_start
    add  x1, x1, :lo12:_rela_start
    adrp x2, _rela_end
    add  x2, x2, :lo12:_rela_end
1:
    cmp x1, x2
    b.hs 2f
    ldp x3, x4, [x1]        /* x3 = r_offset, x4 = r_info */
    ldr x5, [x1, #16]       /* x5 = r_addend */
    and x4, x4, #0xffffffff
    cmp x4, #1027           /* R_AARCH64_RELATIVE */
    b.ne 3f
    add x6, x19, x5
    str x6, [x19, x3]
3:
    add x1, x1, #24
    b 1b
2:
    /* Zero .bss */
    adrp x1, _bss_start
    add  x1, x1, :lo12:_bss_start
    adrp x2, _bss_end
    add  x2, x2, :lo12:_bss_end
4:
    cmp x1, x2
    b.hs 5f
    str xzr, [x1], #8
    b 4b
5:
    /* Set up stack (PC-relative) */
    adrp x0, _el2_stack_top
    add  x0, x0, :lo12:_el2_stack_top
    mov sp, x0

    /* Only install VBAR_EL2 if we actually booted at EL2 */
    mrs x0, CurrentEL
    lsr x0, x0, #2
    cmp x0, #2
    b.ne 6f
    adrp x0, el2_vectors
    add  x0, x0, :lo12:el2_vectors
    msr vbar_el2, x0
    isb
6:
    /* Call pixel_main(fdt_pa, runtime_base) */
    mov x0, x20
    mov x1, x19
    bl pixel_main

park_core:
    wfe
    b park_core

/* Enable PSTATE.DIT if ID_AA64PFR0_EL1.DIT [51:48] != 0 */
el2_enable_dit:
    mrs x0, id_aa64pfr0_el1
    ubfx x0, x0, #48, #4
    cbz x0, 1f
    .inst 0xd503415f        /* msr DIT, #1 */
    isb
    mov x0, #1
    ret
1:
    mov x0, #0
    ret

/* void el2_enable_mmu_caches(uint64_t l1_phys, uint64_t tcr_el2)
 * Enables EL2 Stage-1 identity MMU + L1/L2 Data & Instruction Caches.
 * Attr0 = Device-nGnRnE (0x00), Attr1 = Normal WB-WA (0xFF), Attr2 = Normal NC (0x44). */
el2_enable_mmu_caches:
    dsb sy
    movz x2, #0xFF00
    movk x2, #0x0044, lsl #16       /* Attr0=0x00 Device-nGnRnE, Attr1=0xFF WB-WA, Attr2=0x44 Normal NC */
    msr mair_el2, x2
    msr tcr_el2, x1
    msr ttbr0_el2, x0
    isb
    tlbi alle2
    ic iallu
    dsb sy
    isb
    mrs x2, sctlr_el2
    mov x3, #0x1005                 /* I (bit 12) | C (bit 2) | M (bit 0) */
    orr x2, x2, x3
    bic x2, x2, #(1 << 19)          /* clear WXN */
    bic x2, x2, #(1 << 1)           /* clear A (allow unaligned normal accesses) */
    msr sctlr_el2, x2
    isb
    ret

/* void el2_dcache_clean_range(uint64_t start, uint64_t size) */
el2_dcache_clean_range:
    add x1, x0, x1
    and x0, x0, #~63
1:
    cmp x0, x1
    b.hs 2f
    dc cvac, x0
    add x0, x0, #64
    b 1b
2:
    dsb sy
    ret

/* void el2_dcache_civac_range(uint64_t start, uint64_t size) */
el2_dcache_civac_range:
    add x1, x0, x1
    and x0, x0, #~63
1:
    cmp x0, x1
    b.hs 2f
    dc civac, x0
    add x0, x0, #64
    b 1b
2:
    dsb sy
    ret

/* void el2_install_stage2(uint64_t l1_phys, uint64_t vtcr) */
el2_install_stage2:
    msr vttbr_el2, x0
    msr vtcr_el2, x1
    dsb sy
    isb
    tlbi vmalls12e1
    dsb sy
    isb
    ret

/* void el2_enter_el1(uint64_t entry, uint64_t sp_el1, uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3) */
el2_enter_el1:
    mov x6, #3
    msr cnthctl_el2, x6
    msr cntvoff_el2, xzr
    msr cptr_el2, xzr

    /* Enable EL1 FP/SIMD (CPACR_EL1.FPEN bits [21:20] = 0b11) */
    mov x6, #(3 << 20)
    msr cpacr_el1, x6

    /* I=1, C=1, Stage-1 M=0 (cacheable WB-WA via HCR_EL2.DC=1) */
    ldr x6, =0x30d01804
    msr sctlr_el1, x6

    /* HCR_EL2: RW (31) | TSC (19, trap SMC) | DC (12, default cacheable) | SWIO (1) | VM (0, Stage-2 on) */
    ldr x6, =0x80081003
    msr hcr_el2, x6

    msr sp_el1, x1
    msr elr_el2, x0

    mov x6, #0x3c5          /* EL1h, DAIF masked */
    msr spsr_el2, x6

    /* Pass runtime arguments to position-independent EL1 guest in x0..x3 */
    mov x0, x2
    mov x1, x3
    mov x2, x4
    mov x3, x5
    isb
    eret

/* uint64_t el2_call_el1(struct el2_el1_ret_ctx *ctx, uint64_t entry, uint64_t sp_el1,
 *                       uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3) */
el2_call_el1:
    stp x19, x20, [x0, #0]
    stp x21, x22, [x0, #16]
    stp x23, x24, [x0, #32]
    stp x25, x26, [x0, #48]
    stp x27, x28, [x0, #64]
    stp x29, x30, [x0, #80]
    mov x7, sp
    str x7, [x0, #96]
    mov x7, #1
    str x7, [x0, #104]
    dsb sy

    mov x7, #3
    msr cnthctl_el2, x7
    msr cntvoff_el2, xzr
    msr cptr_el2, xzr

    mov x7, #(3 << 20)
    msr cpacr_el1, x7

    ldr x7, =0x30d01804
    msr sctlr_el1, x7

    ldr x7, =0x80081003
    msr hcr_el2, x7

    msr sp_el1, x2
    msr elr_el2, x1

    mov x7, #0x3c5          /* EL1h, DAIF masked */
    msr spsr_el2, x7

    mov x0, x3
    mov x1, x4
    mov x2, x5
    mov x3, x6
    isb
    eret

/* void el2_return_from_el1(struct el2_el1_ret_ctx *ctx, uint64_t ret_val) */
el2_return_from_el1:
    str xzr, [x0, #104]
    dsb sy
    ldp x19, x20, [x0, #0]
    ldp x21, x22, [x0, #16]
    ldp x23, x24, [x0, #32]
    ldp x25, x26, [x0, #48]
    ldp x27, x28, [x0, #64]
    ldp x29, x30, [x0, #80]
    ldr x7, [x0, #96]
    mov sp, x7
    mov x0, x1
    ret

el2_psci_system_off:
    ldr x0, =0x84000008
    smc #0
1:
    wfe
    b 1b

/* uint64_t el2_psci_call(uint64_t fid, uint64_t a1, uint64_t a2, uint64_t a3, uint64_t use_hvc) */
el2_psci_call:
    cbnz x4, 1f
    smc #0
    ret
1:
    hvc #0
    ret

/* Secondary CPU (Core 1) EL2 entry target passed to PSCI_CPU_ON_64 for Lockdown Mode */
el2_secondary_entry:
    msr  daifset, #0xf
    mov  x0, #1
    msr  tpidr_el2, x0
    adrp x0, _el2_cpu1_stack_top
    add  x0, x0, :lo12:_el2_cpu1_stack_top
    mov  sp, x0
    adrp x0, el2_vectors
    add  x0, x0, :lo12:el2_vectors
    msr  vbar_el2, x0
    isb
    bl   el2_secondary_main
    b    park_core

/* uint64_t el2_smc4_raw(uint64_t fid, uint64_t arg1, uint64_t arg2, uint64_t arg3) */
el2_smc4_raw:
    mov x4, xzr
    mov x5, xzr
    mov x6, xzr
    mov x7, xzr
    smc #0
    ret

/* void el2_smc8_raw(uint64_t *regs8) — SMCCC 8-register SMC (x0..x7 in/out) */
el2_smc8_raw:
    stp x19, x30, [sp, #-16]!
    mov x19, x0
    ldp x0, x1, [x19, #0]
    ldp x2, x3, [x19, #16]
    ldp x4, x5, [x19, #32]
    ldp x6, x7, [x19, #48]
    smc #0
    stp x0, x1, [x19, #0]
    stp x2, x3, [x19, #16]
    stp x4, x5, [x19, #32]
    stp x6, x7, [x19, #48]
    ldp x19, x30, [sp], #16
    ret

/* Fault-tolerant MMIO read/write for live hardware exploration (returns 0xDEADFA17 on Sync/SError abort!)
 * uint32_t el2_probe_read32(uint64_t addr) */
el2_probe_read32:
    adrp x2, el2_probe_resume_pc
    add  x2, x2, :lo12:el2_probe_resume_pc
    adr  x3, 1f
    str  x3, [x2]
    dsb  sy
    msr  daifclr, #4            /* unmask SError (A bit) during guarded probe */
    isb
    ldr  w0, [x0]
    dsb  sy
    isb
    msr  daifset, #4
    isb
    str  xzr, [x2]
    ret
1:
    msr  daifset, #4
    isb
    adrp x2, el2_probe_resume_pc
    add  x2, x2, :lo12:el2_probe_resume_pc
    str  xzr, [x2]
    ldr  w0, =0xDEADFA17
    ret

/* uint32_t el2_probe_write32(uint64_t addr, uint32_t val) -> 0=OK, 1=FAULT */
el2_probe_write32:
    adrp x2, el2_probe_resume_pc
    add  x2, x2, :lo12:el2_probe_resume_pc
    adr  x3, 2f
    str  x3, [x2]
    dsb  sy
    msr  daifclr, #4
    isb
    str  w1, [x0]
    dsb  sy
    isb
    msr  daifset, #4
    isb
    str  xzr, [x2]
    mov  w0, #0
    ret
2:
    msr  daifset, #4
    isb
    adrp x2, el2_probe_resume_pc
    add  x2, x2, :lo12:el2_probe_resume_pc
    str  xzr, [x2]
    mov  w0, #1
    ret

.section .bss
.balign 16
_el2_cpu1_stack_bottom:
    .space 65536
_el2_cpu1_stack_top:
.balign 8
el2_probe_resume_pc:
    .quad 0
el2_active_guard_ptr:
    .quad 0
.section .text.boot, "ax"

/* int el2_guard_enter(struct el2_guard_ctx *ctx) -> returns 0 on arm, 1 on trapped return! */
el2_guard_enter:
    stp x19, x20, [x0, #0]
    stp x21, x22, [x0, #16]
    stp x23, x24, [x0, #32]
    stp x25, x26, [x0, #48]
    stp x27, x28, [x0, #64]
    stp x29, x30, [x0, #80]
    mov x9, sp
    str x9, [x0, #96]
    mrs x9, daif
    str x9, [x0, #104]
    str xzr, [x0, #112]
    adrp x9, el2_active_guard_ptr
    add  x9, x9, :lo12:el2_active_guard_ptr
    str  x0, [x9]
    dsb  sy
    msr  daifclr, #4            /* unmask SError so async aborts trap inside guarded window */
    isb
    mov  x0, #0
    ret

/* void el2_guard_leave(struct el2_guard_ctx *ctx) */
el2_guard_leave:
    dsb  sy                     /* drain pending async bus aborts while guard is still armed */
    isb
    msr  daifset, #4
    isb
    adrp x9, el2_active_guard_ptr
    add  x9, x9, :lo12:el2_active_guard_ptr
    str  xzr, [x9]
    dsb  sy
    ldr  x9, [x0, #104]
    msr  daif, x9
    isb
    ret

/* uint64_t el2_guard_is_active(void) */
el2_guard_is_active:
    adrp x9, el2_active_guard_ptr
    add  x9, x9, :lo12:el2_active_guard_ptr
    ldr  x0, [x9]
    cmp  x0, #0
    cset x0, ne
    ret

/* void el2_debug_trigger_udf(void) -> deterministic EL2 Sync trap self-test */
el2_debug_trigger_udf:
    .inst 0x00000000
    ret

/* void el2_kexec_trampoline(uint64_t src_pa, uint64_t dst_pa, uint64_t img_len,
 *                           uint64_t fdt_pa, uint64_t clean_dst_len)
 * Position-independent, stack-free, literal-free EL2 kexec trampoline (copied to 0x87410000). */
el2_kexec_trampoline:
    msr  daifset, #0xf
    mov  x5, x1
    add  x6, x1, x4
    and  x5, x5, #~63
1:
    cmp  x5, x6
    b.hs 2f
    dc   civac, x5
    add  x5, x5, #64
    b    1b
2:
    dsb  sy
    mrs  x5, sctlr_el2
    bic  x5, x5, #1
    bic  x5, x5, #4
    bic  x5, x5, #(1 << 12)
    msr  sctlr_el2, x5
    dsb  sy
    isb
    tlbi alle2
    dsb  sy
    isb

    mov  x5, #(1 << 31)
    msr  hcr_el2, x5
    isb

    mov  x7, x1
    mov  x5, xzr
3:
    cmp  x5, x2
    b.hs 4f
    ldr  x6, [x0, x5]
    str  x6, [x1, x5]
    add  x5, x5, #8
    b    3b
4:
    dsb  sy
    ic   iallu
    dsb  sy
    isb

    mov  x0, x3
    mov  x1, xzr
    mov  x2, xzr
    mov  x3, xzr
    br   x7
el2_kexec_trampoline_end:

/* ============================================================================
 * EL2 Exception Vector Table (2 KiB aligned)
 * ============================================================================ */
.section .text.vectors, "ax"
.balign 0x800
el2_vectors:
    .balign 0x80
    b el2_curr_sync
    .balign 0x80
    b el2_unexpected_irq
    .balign 0x80
    b el2_unexpected_fiq
    .balign 0x80
    b el2_curr_serror

    .balign 0x80
    b el2_curr_sync
    .balign 0x80
    b el2_unexpected_irq
    .balign 0x80
    b el2_unexpected_fiq
    .balign 0x80
    b el2_curr_serror

    .balign 0x80
    b el2_lower_sync_entry
    .balign 0x80
    b el2_unexpected
    .balign 0x80
    b el2_unexpected
    .balign 0x80
    b el2_unexpected

    .balign 0x80
    b el2_curr_sync
    .balign 0x80
    b el2_unexpected_irq
    .balign 0x80
    b el2_unexpected_fiq
    .balign 0x80
    b el2_curr_serror

el2_curr_sync:
    mov x11, #1
    b el2_curr_fault_common

el2_curr_serror:
    mov x11, #2

el2_curr_fault_common:
    /* Preserve el2_probe_resume_pc fast-path for intentional probe read/write! */
    adrp x9, el2_probe_resume_pc
    add  x9, x9, :lo12:el2_probe_resume_pc
    ldr  x10, [x9]
    cbz  x10, 1f
    str  xzr, [x9]
    msr  elr_el2, x10
    isb
    eret
1:
    /* Recoverable debug Crash Guard: unwind cleanly back to el2_guard_enter() caller! */
    adrp x9, el2_active_guard_ptr
    add  x9, x9, :lo12:el2_active_guard_ptr
    ldr  x10, [x9]
    cbz  x10, el2_unexpected_vec
    str  xzr, [x9]
    dsb  sy

    mov  x12, #1
    str  x12, [x10, #112]           /* trapped = 1 */
    str  x11, [x10, #120]           /* vec_kind (1=SYNC, 2=SERROR) */
    mrs  x12, esr_el2
    str  x12, [x10, #128]
    mrs  x12, elr_el2
    str  x12, [x10, #136]
    mrs  x12, far_el2
    str  x12, [x10, #144]
    mrs  x13, spsr_el2
    str  x13, [x10, #152]
    str  x30, [x10, #160]
    mov  x12, sp
    str  x12, [x10, #168]

    ldr  x12, [x10, #104]           /* saved DAIF */
    and  x12, x12, #0x3c0
    bic  x13, x13, #0x3c0
    orr  x13, x13, x12
    msr  spsr_el2, x13
    ldr  x12, [x10, #88]            /* saved x30 */
    msr  elr_el2, x12

    ldr  x12, [x10, #96]            /* saved sp */
    tst  x13, #1
    b.eq 2f
    mov  sp, x12
    b    3f
2:
    msr  sp_el0, x12
3:
    ldp  x19, x20, [x10, #0]
    ldp  x21, x22, [x10, #16]
    ldp  x23, x24, [x10, #32]
    ldp  x25, x26, [x10, #48]
    ldp  x27, x28, [x10, #64]
    ldp  x29, x30, [x10, #80]
    mov  x0, #1
    isb
    eret

el2_unexpected_irq:
    mov x11, #5
    b el2_unexpected_vec

el2_unexpected_fiq:
    mov x11, #6
    b el2_unexpected_vec

el2_unexpected:
    mov x11, #0
el2_unexpected_vec:
    mrs x0, esr_el2
    mrs x1, elr_el2
    mrs x2, far_el2
    mov x3, x30
    mov x4, sp
    mov x5, x11
    bl el2_panic_ext
    b park_core

el2_lower_sync_entry:
    sub sp, sp, #272
    stp x0,  x1,  [sp, #0]
    stp x2,  x3,  [sp, #16]
    stp x4,  x5,  [sp, #32]
    stp x6,  x7,  [sp, #48]
    stp x8,  x9,  [sp, #64]
    stp x10, x11, [sp, #80]
    stp x12, x13, [sp, #96]
    stp x14, x15, [sp, #112]
    stp x16, x17, [sp, #128]
    stp x18, x19, [sp, #144]
    stp x20, x21, [sp, #160]
    stp x22, x23, [sp, #176]
    stp x24, x25, [sp, #192]
    stp x26, x27, [sp, #208]
    stp x28, x29, [sp, #224]
    str x30,      [sp, #240]

    mrs x0, elr_el2
    mrs x1, spsr_el2
    stp x0, x1, [sp, #248]

    mov x0, sp
    bl el2_handle_lower_sync

    ldp x0, x1, [sp, #248]
    msr elr_el2, x0
    msr spsr_el2, x1

    ldp x0,  x1,  [sp, #0]
    ldp x2,  x3,  [sp, #16]
    ldp x4,  x5,  [sp, #32]
    ldp x6,  x7,  [sp, #48]
    ldp x8,  x9,  [sp, #64]
    ldp x10, x11, [sp, #80]
    ldp x12, x13, [sp, #96]
    ldp x14, x15, [sp, #112]
    ldp x16, x17, [sp, #128]
    ldp x18, x19, [sp, #144]
    ldp x20, x21, [sp, #160]
    ldp x22, x23, [sp, #176]
    ldp x24, x25, [sp, #192]
    ldp x26, x27, [sp, #208]
    ldp x28, x29, [sp, #224]
    ldr x30,      [sp, #240]
    add sp, sp, #272
    eret

.section .text.el2_embed, "ax"
.globl el2_hal_embed_el1_start
el2_hal_embed_el1_start:
    adrp x0, silo_embedded_el1_start
    add  x0, x0, :lo12:silo_embedded_el1_start
    ret

.globl el2_hal_embed_el1_end
el2_hal_embed_el1_end:
    adrp x0, silo_embedded_el1_end
    add  x0, x0, :lo12:silo_embedded_el1_end
    ret

.globl el2_hal_embed_winnow_start
el2_hal_embed_winnow_start:
    adrp x0, silo_embedded_winnow_start
    add  x0, x0, :lo12:silo_embedded_winnow_start
    ret

.globl el2_hal_embed_winnow_end
el2_hal_embed_winnow_end:
    adrp x0, silo_embedded_winnow_end
    add  x0, x0, :lo12:silo_embedded_winnow_end
    ret

.section .rodata, "a"
.balign 64
.globl silo_embedded_el1_start
.globl silo_embedded_el1_end
silo_embedded_el1_start:
#ifdef SILO_EMBED_EL1_IMG
    .incbin SILO_EMBED_EL1_IMG
#endif
silo_embedded_el1_end:

.balign 64
.globl silo_embedded_winnow_start
.globl silo_embedded_winnow_end
silo_embedded_winnow_start:
#ifdef SILO_EMBED_WINNOW_IMG
    .incbin SILO_EMBED_WINNOW_IMG
#endif
silo_embedded_winnow_end:
