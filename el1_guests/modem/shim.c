/* Freestanding EL1 C Shim for ModemDriverGuest */
#include "silo_guest_rt_common.h"

extern lean_object * initialize_silo__guests__radiomedia_RadioGuest_ModemCtrlGuest(uint8_t builtin);
extern uint64_t      silo_guest_modem_main(uint64_t shared_base, uint64_t guest_base, uint64_t guest_limit);

LEAN_EXPORT lean_object * modem_guest_yield(void) {
    (void)silo_hvc4(SILO_HVC_YIELD, 0ULL, 0ULL, 0ULL);
    return lean_box(0);
}

LEAN_EXPORT uint8_t  modem_guest_rd8(uint64_t pa)  { return guest_rd8(pa); }
LEAN_EXPORT uint16_t modem_guest_rd16(uint64_t pa) { return guest_rd16(pa); }
LEAN_EXPORT uint32_t modem_guest_rd32(uint64_t pa) { return guest_rd32(pa); }
LEAN_EXPORT uint64_t modem_guest_rd64(uint64_t pa) { return guest_rd64(pa); }

LEAN_EXPORT lean_object * modem_guest_wr8(uint64_t pa, uint8_t v)   { return guest_wr8(pa, v); }
LEAN_EXPORT lean_object * modem_guest_wr16(uint64_t pa, uint16_t v) { return guest_wr16(pa, v); }
LEAN_EXPORT lean_object * modem_guest_wr32(uint64_t pa, uint32_t v) { return guest_wr32(pa, v); }
LEAN_EXPORT lean_object * modem_guest_wr64(uint64_t pa, uint64_t v) { return guest_wr64(pa, v); }

LEAN_EXPORT lean_object * modem_guest_read_bytes(uint64_t pa, uint32_t len) {
    return guest_read_bytes(pa, len);
}
LEAN_EXPORT lean_object * modem_guest_write_bytes(uint64_t pa, b_lean_obj_arg ba, uint32_t off, uint32_t len) {
    return guest_write_bytes(pa, ba, off, len);
}
LEAN_EXPORT lean_object * modem_guest_memzero(uint64_t pa, uint64_t len) {
    return guest_memzero(pa, len);
}
LEAN_EXPORT lean_object * modem_guest_memmove(uint64_t dst, uint64_t src, uint64_t len) {
    return guest_memmove(dst, src, len);
}
LEAN_EXPORT lean_object * modem_guest_dmb(void) {
    silo_dmb_ish();
    return lean_box(0);
}
LEAN_EXPORT lean_object * modem_guest_dcache_clean(uint64_t pa, uint64_t sz) {
    silo_dcache_civac((uintptr_t)pa, (size_t)sz);
    return lean_box(0);
}
LEAN_EXPORT lean_object * modem_guest_dcache_civac(uint64_t pa, uint64_t sz) {
    silo_dcache_civac((uintptr_t)pa, (size_t)sz);
    return lean_box(0);
}
LEAN_EXPORT lean_object * modem_guest_delay_ms(uint64_t ms) {
    return guest_delay_ms(ms);
}
LEAN_EXPORT uint64_t modem_guest_time_ms(void) {
    return silo_hvc4(SILO_HVC_TIME_MS, 0ULL, 0ULL, 0ULL);
}
LEAN_EXPORT lean_object * modem_guest_console_puts(b_lean_obj_arg s) {
    return guest_console_puts(s);
}

LEAN_EXPORT uint64_t modem_guest_blk_read(uint64_t lba, uint64_t cnt, uint64_t dst_pa) {
    return guest_blk_read(lba, cnt, dst_pa);
}

LEAN_EXPORT uint64_t modem_guest_doorbell(uint64_t dev_id, uint64_t ring_idx, uint64_t widx) {
    return guest_doorbell(dev_id, ring_idx, widx);
}

LEAN_EXPORT uint64_t modem_guest_ipc_notify(uint64_t target, uint64_t mask, uint64_t seq) {
    return guest_ipc_notify(target, mask, seq);
}

LEAN_EXPORT lean_object * modem_guest_l2_rx_pop(uint64_t shared_base) {
    return guest_l2_rx_pop(shared_base);
}

LEAN_EXPORT uint8_t modem_guest_l2_tx_push(uint64_t shared_base, b_lean_obj_arg frame) {
    return guest_l2_tx_push(shared_base, frame);
}

void modem_guest_boot(uint64_t secret_addr, uint64_t shared_base, uint64_t guest_base, uint64_t guest_limit) {
    (void)secret_addr;
    guest_init_heap_from_sp(shared_base, guest_base, guest_limit);

    /* Register synthetic F2FS (LBA 1000..1015) and modem_a TOC (LBA 2000) loopback
     * regions inside the guest test arena for standalone EL1 verification if EL2 HVC_BLK_READ returns 0. */
    uint64_t guest_span = (guest_limit > guest_base) ? (guest_limit - guest_base) : 0ULL;
    uintptr_t arena_base = (guest_base != 0ULL && guest_span >= 0x00600000ULL)
        ? (uintptr_t)(guest_base + 0x00200000ULL)
        : (uintptr_t)SILO_MODEM_DMA_BASE;
    guest_register_blk_loopback(1000ULL, 16ULL, arena_base + (uintptr_t)0x0E0000u);
    guest_register_blk_loopback(2000ULL, 1ULL,  arena_base + (uintptr_t)0x0F0000u);

    lean_object * init_res = initialize_silo__guests__radiomedia_RadioGuest_ModemCtrlGuest(1u);
    if (init_res) lean_dec(init_res);
    uint64_t rc = silo_guest_modem_main(shared_base, guest_base, guest_limit);
    (void)silo_hvc4(SILO_HVC_EXIT, rc, 0ULL, 0ULL);
    for (;;) {
        __asm__ __volatile__("wfe" ::: "memory");
    }
}
