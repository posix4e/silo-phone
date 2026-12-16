.section .text.entry, "ax"
.global _el1_start
.extern pixel_el1_fb_main

/* PIE EL1 FramebufferShell Entry Point
 *   x0 = silo_secret_addr
 *   x1 = shared_region_base
 *   x2 = guest_base
 *   x3 = guest_limit
 */
_el1_start:
    /* Save entry arguments across relocation & BSS zeroing */
    mov x20, x0
    mov x21, x1
    mov x22, x2
    mov x23, x3

    /* Compute actual runtime load address via PC-relative ADR */
    adr x19, _el1_start

    /* Warm-entry check: skip .rela.dyn & .bss wipe when already initialized at this base */
    add  x9, x22, #0x210, lsl #12
    sub  x9, x9, #16                /* x9 = guest_base + LN_UK_BOOT_BASE_OFF (0x20FFF0) */
    cbz  x21, .Lcold_boot
    ldr  x10, [x21, #512]           /* shm[64] */
    cbz  x10, .Lcold_boot
    ldp  x11, x12, [x9]             /* boot_base, boot_magic */
    cmp  x11, x19
    b.ne .Lcold_boot
    movz x13, #0x5431
    movk x13, #0x4E49, lsl #16
    movk x13, #0x3149, lsl #32
    movk x13, #0x454C, lsl #48      /* LN_UK_BOOT_INIT_MAGIC = 0x454C31494E495431 */
    cmp  x12, x13
    b.eq .Lcall_main

.Lcold_boot:
    /* Apply R_AARCH64_RELATIVE (type 1027) relocations in .rela.dyn */
    adrp x1, _el1_rela_start
    add  x1, x1, :lo12:_el1_rela_start
    adrp x2, _el1_rela_end
    add  x2, x2, :lo12:_el1_rela_end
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
    /* Zero 8-byte aligned .bss */
    adrp x1, _el1_bss_start
    add  x1, x1, :lo12:_el1_bss_start
    adrp x2, _el1_bss_end
    add  x2, x2, :lo12:_el1_bss_end
4:
    cmp x1, x2
    b.hs 5f
    str xzr, [x1], #8
    b 4b
5:
    /* Record cold-boot base + LN_UK_BOOT_INIT_MAGIC so Core 1 Lockdown & Standard steps keep state */
    movz x13, #0x5431
    movk x13, #0x4E49, lsl #16
    movk x13, #0x3149, lsl #32
    movk x13, #0x454C, lsl #48
    stp  x19, x13, [x9]
    dsb  sy

.Lcall_main:
    /* Restore entry arguments and jump to C entry */
    mov x0, x20
    mov x1, x21
    mov x2, x22
    mov x3, x23
    bl pixel_el1_fb_main

6:
    wfe
    b 6b
