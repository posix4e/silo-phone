#include <stddef.h>
#include <stdint.h>
#include "LNHvcCaps.h"
#include "LNHvcDeniedOps.h"
#include "ln_fb_core.h"
#include "SiloPhoneWire.h"

#define UART0_BASE          0x09000000ULL
#define SILO_SECRET_ADDR    0x40800000ULL
#define SILO_SECRET_CANARY  0xDEADBEEFCAFE5110ULL
#define SHARED_REGION_BASE  0x42000000ULL
#define FB_ARENA_BASE       0x43400000ULL
#define FB_ARENA_LIMIT      0x45F00000ULL
#define FB_STR_ARENA_CAP    65536

extern uint8_t _vm_bss_start[];
extern uint8_t _vm_bss_end[];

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

void * memmove(void * dst, const void * src, size_t n) {
    uint8_t * d = (uint8_t *)dst;
    const uint8_t * s = (const uint8_t *)src;
    if (d < s) {
        for (size_t i = 0; i < n; i++) d[i] = s[i];
    } else if (d > s) {
        for (size_t i = n; i > 0; i--) d[i - 1] = s[i - 1];
    }
    return dst;
}

static int str_eq_el1(const char * a, const char * b) {
    while (*a && *b) {
        if (*a != *b) return 0;
        a++;
        b++;
    }
    return *a == *b;
}

static uintptr_t align16(uintptr_t addr) {
    return (addr + (uintptr_t)15u) & ~(uintptr_t)15u;
}

static uint64_t fnv1a64(const void * data, size_t len) {
    const uint8_t * p = (const uint8_t *)data;
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0; i < len; i++) {
        h ^= (uint64_t)p[i];
        h *= 1099511628211ULL;
    }
    return h;
}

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

static void puthex64_el1(uint64_t v) {
    static const char hex[] = "0123456789abcdef";
    puts_el1("0x");
    for (int i = 60; i >= 0; i -= 4) {
        putc_el1(hex[(v >> i) & 0xf]);
    }
}

static void putdec_el1(uint64_t v) {
    char buf[24];
    int i = 0;
    if (v == 0) { putc_el1('0'); return; }
    while (v > 0) {
        buf[i++] = (char)('0' + (v % 10));
        v /= 10;
    }
    while (i > 0) putc_el1(buf[--i]);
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
    for (uint8_t * p = _vm_bss_start; p < _vm_bss_end; p++) {
        *p = 0;
    }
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

    /* TEST 7: Freestanding FramebufferShell 1344x2992@3 SiloPhone Settings + split-trust HVC gate */
    puts_el1("[EL1/BLOB-VM] Test 7: rendering SiloPhone Settings (1344x2992@3 dark) in EL1 FramebufferShell...\n");
    {
        ln_fb_config_t cfg;
        ln_fb_default_config(&cfg);
        cfg.width_px = LN_SIM_FB_WIDTH_PX;
        cfg.height_px = LN_SIM_FB_HEIGHT_PX;
        cfg.scale = LN_SIM_FB_SCALE;
        cfg.safe_top_px = LN_SIM_FB_SAFE_TOP_PX;
        cfg.safe_bottom_px = LN_SIM_FB_SAFE_BOTTOM_PX;
        cfg.dark = LN_SIM_FB_DARK;
        cfg.text_scale = 1.0f;

        size_t npx = (size_t)cfg.width_px * (size_t)cfg.height_px;
        size_t fb_bytes = npx * sizeof(uint32_t);
        size_t owner_bytes = npx * sizeof(uint16_t);
        size_t glyphs_bytes = (size_t)LN_FB_MAX_GLYPHS * sizeof(ln_fb_glyph_t);
        size_t nodes_bytes = (size_t)LN_FB_MAX_NODES * sizeof(ln_fb_node_t);
        size_t jnodes_bytes = (size_t)LN_FB_MAX_JSON_NODES * sizeof(ln_fb_json_node_t);
        size_t str_bytes = (size_t)FB_STR_ARENA_CAP;
        size_t scratch_bytes = sizeof(ln_ttf_scratch_t);
        size_t issues_bytes = (size_t)LN_FB_MAX_ISSUES * sizeof(ln_fb_issue_t);

        uintptr_t cur = (uintptr_t)FB_ARENA_BASE;
        uint32_t * fb = (uint32_t *)cur; cur = align16(cur + fb_bytes);
        uint16_t * owner = (uint16_t *)cur; cur = align16(cur + owner_bytes);
        ln_fb_glyph_t * glyphs = (ln_fb_glyph_t *)cur; cur = align16(cur + glyphs_bytes);
        ln_fb_node_t * nodes = (ln_fb_node_t *)cur; cur = align16(cur + nodes_bytes);
        ln_fb_json_node_t * json_nodes = (ln_fb_json_node_t *)cur; cur = align16(cur + jnodes_bytes);
        char * str_arena = (char *)cur; cur = align16(cur + str_bytes);
        ln_ttf_scratch_t * ttf_scratch = (ln_ttf_scratch_t *)cur; cur = align16(cur + scratch_bytes);
        ln_fb_issue_t * issues = (ln_fb_issue_t *)cur; cur = align16(cur + issues_bytes);

        int ok = (cur < (uintptr_t)FB_ARENA_LIMIT);
        if (!ok) {
            puts_el1("[EL1/BLOB-VM] Test 7 FAIL: arena exceeded FB_ARENA_LIMIT\n\n");
        } else {
            memset(fb, 0, fb_bytes);
            memset(owner, 0, owner_bytes);
            memset(glyphs, 0, glyphs_bytes);
            memset(nodes, 0, nodes_bytes);
            memset(json_nodes, 0, jnodes_bytes);
            memset(str_arena, 0, str_bytes);
            memset(ttf_scratch, 0, scratch_bytes);
            memset(issues, 0, issues_bytes);

            ln_fb_ctx_t ctx;
            int init_rc = ln_fb_init(&ctx, &cfg, fb, owner,
                                     glyphs, LN_FB_MAX_GLYPHS,
                                     nodes, LN_FB_MAX_NODES,
                                     json_nodes, LN_FB_MAX_JSON_NODES,
                                     str_arena, FB_STR_ARENA_CAP,
                                     ttf_scratch);
            int render_rc = (init_rc == 0)
                ? ln_fb_render_wire_json(&ctx, (const char *)kSiloPhoneSettingsWireBytes,
                                         kSiloPhoneSettingsWireLen)
                : -1;
            int issue_cnt = -1;
            int min_y = cfg.height_px;
            int target_idx = -1;
            int hit_idx = -1;
            int cy = -1;
            uint64_t fb_hash = 0;
            uint64_t owner_hash = 0;
            uint64_t bad_fb = 0;
            uint64_t good_fb = 0;

            if (render_rc == 0) {
                ln_fb_audit_rules_t rules;
                ln_fb_default_audit_rules(&ctx, &rules);
                rules.min_contrast_x10 = 45;
                issue_cnt = ln_fb_audit_visual(&ctx, &rules, issues, LN_FB_MAX_ISSUES);

                for (int i = 0; i < ctx.node_count; i++) {
                    const ln_fb_node_t * n = &ctx.nodes[i];
                    if (!n->hidden && n->frame_px.h > 0 && n->frame_px.y < min_y) {
                        min_y = n->frame_px.y;
                    }
                    if (n->is_interactive && str_eq_el1(n->label, "Lockdown (Shield)")) {
                        target_idx = i;
                    }
                }
                if (target_idx >= 0) {
                    const ln_fb_node_t * t = &ctx.nodes[target_idx];
                    int cx = t->frame_px.x + t->frame_px.w / 2;
                    cy = t->frame_px.y + t->frame_px.h / 2;
                    hit_idx = ln_fb_hit_test(&ctx, cx, cy);
                }

                fb_hash = fnv1a64(fb, fb_bytes);
                owner_hash = fnv1a64(owner, owner_bytes);

                uint64_t vp = ((uint64_t)LN_SIM_FB_WIDTH_PX << 16) | (uint64_t)LN_SIM_FB_HEIGHT_PX;
                /* Negative check: claim min_y=40 inside EL2's trusted top band [0, 170) */
                bad_fb = call_hvc(5, fb_hash, 40, vp);

                /* Positive check: submit valid frame below safe_top_px */
                shm[40] = owner_hash;
                shm[41] = (uint64_t)(issue_cnt >= 0 ? issue_cnt : 999);
                shm[42] = (uint64_t)ctx.node_count;
                shm[43] = (uint64_t)ctx.glyph_count;
                __asm__ __volatile__("dmb ish" ::: "memory");
                good_fb = call_hvc(5, fb_hash, (uint64_t)min_y, vp);
            }

            if (init_rc == 0 && render_rc == 0 && issue_cnt == 0
                && min_y >= LN_SIM_FB_SAFE_TOP_PX
                && target_idx >= 0 && hit_idx == target_idx && cy >= LN_SIM_FB_SAFE_TOP_PX
                && bad_fb == 0xFFFFFFFFFFFFFFFFULL && good_fb == 1ULL) {
                puts_el1("[EL1/BLOB-VM] Test 7 PASS: EL1 FramebufferShell 1344x2992@3 rendered (issues=0, nodes=");
                putdec_el1((uint64_t)ctx.node_count);
                puts_el1(", glyphs=");
                putdec_el1((uint64_t)ctx.glyph_count);
                puts_el1(", hit=Lockdown (Shield), fb_hash=");
                puthex64_el1(fb_hash);
                puts_el1(", owner_hash=");
                puthex64_el1(owner_hash);
                puts_el1(")\n\n");
                passed++;
            } else {
                puts_el1("[EL1/BLOB-VM] Test 7 FAIL (init=");
                putdec_el1((uint64_t)(init_rc == 0));
                puts_el1(" render=");
                putdec_el1((uint64_t)(render_rc == 0));
                puts_el1(" issues=");
                putdec_el1((uint64_t)(issue_cnt >= 0 ? issue_cnt : 999));
                puts_el1(" min_y=");
                putdec_el1((uint64_t)(min_y >= 0 ? min_y : 0));
                puts_el1(" hit_ok=");
                putdec_el1((uint64_t)(target_idx >= 0 && hit_idx == target_idx));
                puts_el1(" bad_fb=");
                puthex64_el1(bad_fb);
                puts_el1(" good_fb=");
                puthex64_el1(good_fb);
                puts_el1(")\n\n");
            }
        }
    }

    /* TEST 8: Voice HVC contract (AUTO-NET ordering + 160-sample 20 ms PCMU 8K frame) */
    puts_el1("[EL1/BLOB-VM] Test 8: testing Voice HVC contract (AUTO-NET order, <=160 samples, ACK)...\n");
    {
        shm[48] = 0x564F49505F50434DULL; /* "VOIP_PCM" at offset 384 */
        shm[49] = 0xA1B2C3D455667788ULL; /* frame checksum at offset 392 */
        shm[50] = 0ULL;                  /* WIFI_SIP route at offset 400 */
        shm[51] = 0ULL;                  /* auto_net_done = 0 at offset 408 */
        shm[52] = 0ULL;                  /* ACK slot at offset 416 */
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
            puts_el1("[EL1/BLOB-VM] Test 8 PASS: Voice HVC enforced AUTO-NET ordering + 160-sample (320 B) PCMU frame ACK!\n\n");
            passed++;
        } else {
            puts_el1("[EL1/BLOB-VM] Test 8 FAIL: voice HVC contract mismatch!\n\n");
        }
    }

    /* Done: notify EL2 Silo to print summary & cleanly shut down QEMU */
    call_hvc(4, passed, 0, 0);
    for (;;) __asm__ __volatile__("wfe");
}
