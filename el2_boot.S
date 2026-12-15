.section .text.boot, "ax"
.global _start
.global el2_enter_el1
.global el2_psci_system_off
.global el2_enable_dit
.global el2_install_stage2

_start:
    /* Mask interrupts */
    msr daifset, #0xf

    /* Park secondary cores if SMP > 1 */
    mrs x0, mpidr_el1
    and x0, x0, #0xff
    cbnz x0, park_core

    /* Set up EL2 stack */
    ldr x0, =_el2_stack_top
    mov sp, x0

    /* Zero .bss */
    ldr x1, =_bss_start
    ldr x2, =_bss_end
1:
    cmp x1, x2
    b.hs 2f
    str xzr, [x1], #8
    b 1b
2:
    /* Install EL2 exception vectors */
    ldr x0, =el2_vectors
    msr vbar_el2, x0
    isb

    /* Jump to EL2 C + Lean entry */
    bl el2_main

park_core:
    wfe
    b park_core

/* Enable PSTATE.DIT if ID_AA64PFR0_EL1.DIT [51:48] != 0. Returns 1 if enabled, 0 otherwise. */
el2_enable_dit:
    mrs x0, id_aa64pfr0_el1
    ubfx x0, x0, #48, #4
    cbz x0, 1f
    /* msr DIT, #1  (opcode 0xd503415f) */
    .inst 0xd503415f
    isb
    mov x0, #1
    ret
1:
    mov x0, #0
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

/* void el2_enter_el1(uint64_t entry, uint64_t sp_el1) */
el2_enter_el1:
    /* Allow EL1 timer access */
    mov x2, #3
    msr cnthctl_el2, x2
    msr cntvoff_el2, xzr

    /* Do not trap FP/SIMD from EL1 */
    msr cptr_el2, xzr

    /* Enable EL1 FP/SIMD (CPACR_EL1.FPEN bits [21:20] = 0b11) */
    mov x2, #(3 << 20)
    msr cpacr_el1, x2

    /* Clean EL1 control register (MMU off in EL1 initially; Stage-2 enforces isolation!) */
    ldr x2, =0x30d00800
    msr sctlr_el1, x2

    /* Configure HCR_EL2: RW (bit 31) | TSC (bit 19, trap SMC) | SWIO (bit 1) | VM (bit 0, Stage-2 on) */
    ldr x2, =0x80080003
    msr hcr_el2, x2

    /* Set EL1 stack and entry */
    msr sp_el1, x1
    msr elr_el2, x0

    /* SPSR_EL2 = EL1h (0x5) with DAIF masked (0x3c0) = 0x3c5 */
    mov x2, #0x3c5
    msr spsr_el2, x2

    isb
    eret

/* Shut down QEMU cleanly via PSCI SYSTEM_OFF (0x84000008). On QEMU virt with virtualization=on,
 * HVC is EL2's own trap so QEMU handles PSCI at EL2 via SMC. */
el2_psci_system_off:
    ldr x0, =0x84000008
    smc #0
1:
    wfe
    b 1b

/* ============================================================================
 * EL2 Exception Vector Table (2 KiB aligned)
 * ============================================================================ */
.section .text.vectors, "ax"
.balign 0x800
el2_vectors:
    /* Current EL with SP0 */
    .balign 0x80
    b el2_unexpected
    .balign 0x80
    b el2_unexpected
    .balign 0x80
    b el2_unexpected
    .balign 0x80
    b el2_unexpected

    /* Current EL with SPx */
    .balign 0x80
    b el2_unexpected
    .balign 0x80
    b el2_unexpected
    .balign 0x80
    b el2_unexpected
    .balign 0x80
    b el2_unexpected

    /* Lower EL using AArch64 */
    .balign 0x80
    b el2_lower_sync_entry
    .balign 0x80
    b el2_unexpected
    .balign 0x80
    b el2_unexpected
    .balign 0x80
    b el2_unexpected

    /* Lower EL using AArch32 */
    .balign 0x80
    b el2_unexpected
    .balign 0x80
    b el2_unexpected
    .balign 0x80
    b el2_unexpected
    .balign 0x80
    b el2_unexpected

el2_unexpected:
    mrs x0, esr_el2
    mrs x1, elr_el2
    mrs x2, far_el2
    bl el2_panic
    b park_core

/* TrapFrame layout (272 bytes = 34 * 8 bytes):
 *   [0..240]  x0..x30  (31 regs * 8 = 248 bytes)
 *   [248]     elr_el2
 *   [256]     spsr_el2
 *   [264]     pad
 */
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
