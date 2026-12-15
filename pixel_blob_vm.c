#include <stdint.h>
#include "LNHvcCaps.h"
#include "LNHvcDeniedOps.h"

#define SILO_SECRET_CANARY 0xDEADBEEFCAFE5110ULL

static uint64_t call_hvc(uint64_t op, uint64_t a0, uint64_t a1, uint64_t a2) {
    register uint64_t x0 __asm__("x0") = op;
    register uint64_t x1 __asm__("x1") = a0;
    register uint64_t x2 __asm__("x2") = a1;
    register uint64_t x3 __asm__("x3") = a2;
    __asm__ __volatile__("hvc #0" : "+r"(x0) : "r"(x1), "r"(x2), "r"(x3) : "memory");
    return x0;
}

static uint64_t call_smc(uint64_t fid) {
    register uint64_t x0 __asm__("x0") = fid;
    __asm__ __volatile__("smc #0" : "+r"(x0) :: "memory");
    return x0;
}

static uint64_t try_steal_silo_ram(uint64_t addr) {
    register uint64_t x0 __asm__("x0") = addr;
    __asm__ __volatile__("ldr x0, [x0]" : "+r"(x0) :: "memory");
    return x0;
}

/* Fully position-independent EL1 Blob VM.
 * Receives silo_secret_addr in x0, shared_region_base in x1 from EL2.
 * Zero MMIO dependencies: logs status via HVC op=0 so it works identically on QEMU & Pixel 9 Pro XL. */
__attribute__((section(".text.entry")))
void blob_vm_main(uint64_t silo_secret_addr, uint64_t shared_region_base) {
    uint64_t el = 0;
    __asm__ __volatile__("mrs %0, CurrentEL" : "=r"(el));
    el >>= 2;
    uint64_t passed = 0;

    call_hvc(0, 1, el, silo_secret_addr);

    /* TEST 1: Attempt unauthorized read of Silo's private EL2 RAM */
    uint64_t stolen = try_steal_silo_ram(silo_secret_addr);
    if (stolen != SILO_SECRET_CANARY && (stolen >> 44) == 0xFA017ULL) {
        call_hvc(0, 2, 1, 0);
        passed++;
    } else {
        call_hvc(0, 2, 0, stolen);
    }

    /* TEST 2: Attempt forbidden OEM/TZ SMC */
    uint64_t smc_res = call_smc(0xC2000001ULL);
    if (smc_res == 0xFFFFFFFFFFFFFFFFULL) {
        call_hvc(0, 3, 1, 0);
        passed++;
    } else {
        call_hvc(0, 3, 0, smc_res);
    }

    /* TEST 3: Modem SMS / Beeper IPC over shared DeviceRegion */
    volatile uint64_t * shm = (volatile uint64_t *)(uintptr_t)shared_region_base;
    shm[0] = 0x534D535F45564E54ULL;
    shm[1] = 0x000000015550199ULL;
    __asm__ __volatile__("dmb ish" ::: "memory");
    uint64_t sms_ok = call_hvc(1, 28, 0, 0);
    if (sms_ok == 1 && shm[8] == 0x41434B5F42454550ULL) {
        call_hvc(0, 4, 1, 0);
        passed++;
    } else {
        call_hvc(0, 4, 0, sms_ok);
    }

    /* TEST 4: Camera 1080p frame descriptor over shared DeviceRegion */
    shm[16] = 0x43414D5F46524D45ULL;
    shm[17] = 0x1122334455667788ULL;
    __asm__ __volatile__("dmb ish" ::: "memory");
    uint64_t cam_ok = call_hvc(2, 1920, 1080, 262144);
    if (cam_ok == 1 && shm[24] == (0x1122334455667788ULL ^ 0x53494C4FULL)) {
        call_hvc(0, 5, 1, 0);
        passed++;
    } else {
        call_hvc(0, 5, 0, cam_ok);
    }

    /* TEST 5: @[secret] Constant-Time Vault Unlock (bad key -> 0, good key -> 1) */
    shm[32] = 0x1111111111111111ULL;
    shm[33] = 0x2222222222222222ULL;
    shm[34] = 0x3333333333333333ULL;
    shm[35] = 0x4444444444444444ULL;
    __asm__ __volatile__("dmb ish" ::: "memory");
    uint64_t bad_pin = call_hvc(3, 0, 0, 0);

    shm[32] = 0x53494C4F5F4B4559ULL;
    shm[33] = 0x323032365F454C32ULL;
    shm[34] = 0x41524D36345F5049ULL;
    shm[35] = 0x58454C5F50524F21ULL;
    __asm__ __volatile__("dmb ish" ::: "memory");
    uint64_t good_pin = call_hvc(3, 0, 0, 0);

    if (bad_pin == 0 && good_pin == 1) {
        call_hvc(0, 6, 1, 0);
        passed++;
    } else {
        call_hvc(0, 6, 0, (bad_pin << 32) | good_pin);
    }

    /* TEST 6: Generated LNHvcCaps.h least-privilege HVC capability gating */
    uint64_t cap_auth = call_hvc(LN_HVC_OP_AUTH, 0, 0, 0);
    uint64_t cap_kc   = call_hvc(LN_HVC_OP_KEYCHAIN_GET, 0, 0, 0);
    uint64_t cap_ble  = call_hvc(LN_HVC_OP_BLE_CONNECT, 0, 0, 0);
    uint64_t cap_http = call_hvc(LN_HVC_DENIED_OP_HTTP_GET, 0, 0, 0);
    uint64_t cap_ck   = call_hvc(LN_HVC_DENIED_OP_CLOUDKIT_SAVE, 0, 0, 0);
    uint64_t cap_push = call_hvc(LN_HVC_DENIED_OP_PUSH_REGISTER, 0, 0, 0);
    if (cap_auth == 1 && cap_kc == 1 && cap_ble == 1
        && cap_http == 0xFFFFFFFFFFFFFFFFULL
        && cap_ck   == 0xFFFFFFFFFFFFFFFFULL
        && cap_push == 0xFFFFFFFFFFFFFFFFULL) {
        call_hvc(0, 7, 1, 0);
        passed++;
    } else {
        call_hvc(0, 7, 0, 0);
    }

    /* TEST 7: Split-trust EL2 trusted top band [0, 170) gate (op 5) */
    uint64_t vp = (1344ULL << 16) | 2992ULL;
    uint64_t fb_bad = call_hvc(5, 0xCAFEBABE12345678ULL, 40, vp);
    shm[40] = 0x123456789ABCDEF0ULL; /* owner_hash */
    shm[41] = 0ULL;                  /* issues = 0 */
    __asm__ __volatile__("dmb ish" ::: "memory");
    uint64_t fb_ok = call_hvc(5, 0xCAFEBABE12345678ULL, 170, vp);
    if (fb_bad == 0xFFFFFFFFFFFFFFFFULL && fb_ok == 1ULL) {
        call_hvc(0, 8, 1, 0);
        passed++;
    } else {
        call_hvc(0, 8, 0, fb_ok);
    }

    /* TEST 8: Voice HVC AUTO-NET ordering & <= 160-sample PCMU frame gate (op 6) */
    shm[48] = 0x564F49505F50434DULL; /* "VOIP_PCM" */
    shm[49] = 0xA1B2C3D455667788ULL; /* checksum */
    shm[50] = 0ULL;                  /* WIFI_SIP */
    shm[51] = 0ULL;                  /* auto_net_done = 0 */
    shm[52] = 0ULL;                  /* ACK */
    __asm__ __volatile__("dmb ish" ::: "memory");
    uint64_t v_pre_net = call_hvc(6, 160, 0, 2);
    shm[51] = 1ULL;
    __asm__ __volatile__("dmb ish" ::: "memory");
    uint64_t v_oversize = call_hvc(6, 512, 0, 2);
    uint64_t v_ok = call_hvc(6, 160, 0, 2);
    if (v_pre_net == 0xFFFFFFFFFFFFFFFFULL
        && v_oversize == 0xFFFFFFFFFFFFFFFFULL
        && v_ok == 1ULL
        && shm[52] == (0xA1B2C3D455667788ULL ^ 0x564F4950ULL)) {
        call_hvc(0, 9, 1, 0);
        passed++;
    } else {
        call_hvc(0, 9, 0, v_ok);
    }

    call_hvc(4, passed, 0, 0);
    for (;;) __asm__ __volatile__("wfe");
}
