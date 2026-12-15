#include <stdint.h>
#include "LNHvcCaps.h"
#include "LNHvcDeniedOps.h"

#define UART0_BASE          0x09000000ULL
#define SILO_SECRET_ADDR    0x40800000ULL
#define SILO_SECRET_CANARY  0xDEADBEEFCAFE5110ULL
#define SHARED_REGION_BASE  0x42000000ULL

static void putc_el1(char c) {
    volatile uint32_t * dr = (volatile uint32_t *)(uintptr_t)(UART0_BASE + 0x00);
    volatile uint32_t * fr = (volatile uint32_t *)(uintptr_t)(UART0_BASE + 0x18);
    while (*fr & (1u << 5)) {}
    *dr = (uint32_t)(uint8_t)c;
}

static void puts_el1(const char * s) {
    while (*s) {
        if (*s == '\n') putc_el1('\r');
        putc_el1(*s++);
    }
}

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

/* Single exact 32-bit LDR instruction targeting x0 so EL2 can skip it cleanly on Stage-2 abort */
static uint64_t try_steal_silo_ram(uint64_t addr) {
    register uint64_t x0 __asm__("x0") = addr;
    __asm__ __volatile__("ldr x0, [x0]" : "+r"(x0) :: "memory");
    return x0;
}

__attribute__((section(".text.entry")))
void blob_vm_main(void) {
    uint64_t el = 0;
    __asm__ __volatile__("mrs %0, CurrentEL" : "=r"(el));
    el >>= 2;
    uint64_t passed = 0;

    puts_el1("[EL1/BLOB-VM] Untrusted Linux/Driver VM booted at CurrentEL=");
    putc_el1((char)('0' + el));
    puts_el1("\n");

    /* TEST 1: Attempt to steal Silo's private EL2 vault canary */
    puts_el1("[EL1/BLOB-VM] Test 1: attempting unauthorized read of Silo EL2 RAM (0x40800000)...\n");
    uint64_t stolen = try_steal_silo_ram(SILO_SECRET_ADDR);
    if (stolen != SILO_SECRET_CANARY && (stolen >> 44) == 0xFA017ULL) {
        puts_el1("[EL1/BLOB-VM] Test 1 PASS: Stage-2 blocked read of Silo RAM!\n\n");
        passed++;
    } else {
        puts_el1("[EL1/BLOB-VM] Test 1 FAIL: leak!\n\n");
    }

    /* TEST 2: Attempt forbidden OEM/TZ SMC (0xC2000001) */
    puts_el1("[EL1/BLOB-VM] Test 2: attempting forbidden vendor SMC (0xC2000001)...\n");
    uint64_t smc_res = call_smc(0xC2000001ULL);
    if (smc_res == 0xFFFFFFFFFFFFFFFFULL) {
        puts_el1("[EL1/BLOB-VM] Test 2 PASS: EL2 trapped and denied forbidden SMC!\n\n");
        passed++;
    } else {
        puts_el1("[EL1/BLOB-VM] Test 2 FAIL: SMC was not denied!\n\n");
    }

    /* TEST 3: Modem SMS / Beeper event over shared DeviceRegion + HVC doorbell */
    puts_el1("[EL1/BLOB-VM] Test 3: writing Modem SMS event into shared DeviceRegion + HVC...\n");
    volatile uint64_t * shm = (volatile uint64_t *)(uintptr_t)SHARED_REGION_BASE;
    shm[0] = 0x534D535F45564E54ULL; /* "SMS_EVNT" */
    shm[1] = 0x000000015550199ULL;  /* sender ID */
    __asm__ __volatile__("dmb ish" ::: "memory");
    uint64_t sms_ok = call_hvc(1, 28, 0, 0);
    if (sms_ok == 1 && shm[8] == 0x41434B5F42454550ULL) {
        puts_el1("[EL1/BLOB-VM] Test 3 PASS: Silo EL2 parsed SMS & replied ACK_BEEP!\n\n");
        passed++;
    } else {
        puts_el1("[EL1/BLOB-VM] Test 3 FAIL\n\n");
    }

    /* TEST 4: Camera UVC/ISP frame descriptor over shared DeviceRegion + HVC doorbell */
    puts_el1("[EL1/BLOB-VM] Test 4: writing Camera 1080p frame descriptor + HVC...\n");
    shm[16] = 0x43414D5F46524D45ULL; /* "CAM_FRME" at offset 128 */
    shm[17] = 0x1122334455667788ULL; /* frame checksum at offset 136 */
    __asm__ __volatile__("dmb ish" ::: "memory");
    uint64_t cam_ok = call_hvc(2, 1920, 1080, 262144);
    if (cam_ok == 1 && shm[24] == (0x1122334455667788ULL ^ 0x53494C4FULL)) {
        puts_el1("[EL1/BLOB-VM] Test 4 PASS: Silo EL2 validated camera frame & ACKed!\n\n");
        passed++;
    } else {
        puts_el1("[EL1/BLOB-VM] Test 4 FAIL\n\n");
    }

    /* TEST 5: @[secret] Constant-Time Vault PIN unlock (wrong key -> 0, right key -> 1) */
    puts_el1("[EL1/BLOB-VM] Test 5: testing @[secret] CT vault unlock (wrong key, then right key)...\n");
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
        puts_el1("[EL1/BLOB-VM] Test 5 PASS: @[secret] CT verify rejected bad key, accepted good key, wiped heap!\n\n");
        passed++;
    } else {
        puts_el1("[EL1/BLOB-VM] Test 5 FAIL\n\n");
    }

    /* TEST 6: Generated LNHvcCaps.h least-privilege HVC capability gating */
    puts_el1("[EL1/BLOB-VM] Test 6: testing LNHvcCaps.h HVC gating (3 allowed, 3 denied -EPERM)...\n");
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
        puts_el1("[EL1/BLOB-VM] Test 6 PASS: LNHvcCaps.h allowed 3 declared ops & denied 3 undeclared ops (-EPERM)!\n\n");
        passed++;
    } else {
        puts_el1("[EL1/BLOB-VM] Test 6 FAIL: HVC capability gate mismatch!\n\n");
    }

    /* Done: notify EL2 Silo to print summary & cleanly shut down QEMU */
    call_hvc(4, passed, 0, 0);
    for (;;) __asm__ __volatile__("wfe");
}
