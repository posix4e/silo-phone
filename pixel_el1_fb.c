#include <stddef.h>
#include <stdint.h>
#include "LNHvcCaps.h"
#include "LNHvcDeniedOps.h"
#include "ln_fb_core.h"
#include "SiloPhoneWire.h"

#define SILO_SECRET_CANARY 0xDEADBEEFCAFE5110ULL
#define FB_STR_ARENA_CAP   65536u
#define FB_ARENA_OFFSET    0x00300000ULL

/* Fast aligned 64-bit freestanding memory primitives (-mstrict-align safe) */
void * memcpy(void * dst, const void * src, size_t n) {
    uint8_t * d = (uint8_t *)dst;
    const uint8_t * s = (const uint8_t *)src;
    if ((((uintptr_t)d | (uintptr_t)s) & 7u) == 0u) {
        uint64_t * d64 = (uint64_t *)d;
        const uint64_t * s64 = (const uint64_t *)s;
        size_t q = n >> 3;
        for (size_t i = 0; i < q; i++) d64[i] = s64[i];
        d += q << 3;
        s += q << 3;
        n &= 7u;
    }
    for (size_t i = 0; i < n; i++) d[i] = s[i];
    return dst;
}

void * memset(void * dst, int c, size_t n) {
    uint8_t * d = (uint8_t *)dst;
    uint8_t b = (uint8_t)c;
    while (n > 0u && (((uintptr_t)d & 7u) != 0u)) {
        *d++ = b;
        n--;
    }
    if (n >= 8u) {
        uint64_t w = (uint64_t)b * 0x0101010101010101ULL;
        uint64_t * d64 = (uint64_t *)d;
        size_t q = n >> 3;
        for (size_t i = 0; i < q; i++) d64[i] = w;
        d += q << 3;
        n &= 7u;
    }
    for (size_t i = 0; i < n; i++) d[i] = b;
    return dst;
}

void * memmove(void * dst, const void * src, size_t n) {
    uint8_t * d = (uint8_t *)dst;
    const uint8_t * s = (const uint8_t *)src;
    if (d == s || n == 0u) return dst;
    if (d < s) {
        return memcpy(dst, src, n);
    }
    d += n;
    s += n;
    if ((((uintptr_t)d | (uintptr_t)s) & 7u) == 0u) {
        size_t q = n >> 3;
        for (size_t i = 0; i < q; i++) {
            d -= 8u;
            s -= 8u;
            *(uint64_t *)d = *(const uint64_t *)s;
        }
        n &= 7u;
    }
    for (size_t i = 0; i < n; i++) {
        *--d = *--s;
    }
    return dst;
}

/* Fast 8-byte-aligned little-endian FNV-1a 64-bit hash (bit-for-bit identical to byte-wise) */
static uint64_t fnv1a64(const void * data, size_t len) {
    const uint8_t * p = (const uint8_t *)data;
    uint64_t h = 14695981039346656037ULL;
    while (len > 0u && (((uintptr_t)p & 7u) != 0u)) {
        h ^= (uint64_t)(*p++);
        h *= 1099511628211ULL;
        len--;
    }
    while (len >= 8u) {
        uint64_t w = *(const uint64_t *)p;
        h ^= (w & 0xFFu);         h *= 1099511628211ULL;
        h ^= ((w >> 8)  & 0xFFu); h *= 1099511628211ULL;
        h ^= ((w >> 16) & 0xFFu); h *= 1099511628211ULL;
        h ^= ((w >> 24) & 0xFFu); h *= 1099511628211ULL;
        h ^= ((w >> 32) & 0xFFu); h *= 1099511628211ULL;
        h ^= ((w >> 40) & 0xFFu); h *= 1099511628211ULL;
        h ^= ((w >> 48) & 0xFFu); h *= 1099511628211ULL;
        h ^= (w >> 56);           h *= 1099511628211ULL;
        p += 8u;
        len -= 8u;
    }
    while (len > 0u) {
        h ^= (uint64_t)(*p++);
        h *= 1099511628211ULL;
        len--;
    }
    return h;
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

/* Single exact 32-bit LDR instruction targeting x0 so EL2 can skip cleanly on Stage-2 abort */
static uint64_t try_steal_silo_ram(uint64_t addr) {
    register uint64_t x0 __asm__("x0") = addr;
    __asm__ __volatile__("ldr x0, [x0]" : "+r"(x0) :: "memory");
    return x0;
}

/* PIE EL1 FramebufferShell payload.
 * Zero UART MMIO dependencies: reports test status via HVC op=0 identically to pixel_blob_vm.c. */
void pixel_el1_fb_main(uint64_t silo_secret_addr, uint64_t shared_region_base,
                       uint64_t guest_base, uint64_t guest_limit) {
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

    /* TEST 7: Real FramebufferShell + OFL fonts in 30 MiB Pixel cage */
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

        uintptr_t limit = (uintptr_t)guest_limit;
        uintptr_t cur = align16((uintptr_t)(guest_base + FB_ARENA_OFFSET));
        uint32_t * fb = (uint32_t *)cur; cur = align16(cur + fb_bytes);
        uint16_t * owner = (uint16_t *)cur; cur = align16(cur + owner_bytes);
        ln_fb_glyph_t * glyphs = (ln_fb_glyph_t *)cur; cur = align16(cur + glyphs_bytes);
        ln_fb_node_t * nodes = (ln_fb_node_t *)cur; cur = align16(cur + nodes_bytes);
        ln_fb_json_node_t * json_nodes = (ln_fb_json_node_t *)cur; cur = align16(cur + jnodes_bytes);
        char * str_arena = (char *)cur; cur = align16(cur + str_bytes);
        ln_ttf_scratch_t * ttf_scratch = (ln_ttf_scratch_t *)cur; cur = align16(cur + scratch_bytes);
        ln_fb_issue_t * issues = (ln_fb_issue_t *)cur; cur = align16(cur + issues_bytes);

        int arena_ok = (cur >= (uintptr_t)guest_base && cur <= limit);
        if (!arena_ok) {
            call_hvc(0, 8, 0, (uint64_t)cur);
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
                                     str_arena, (int)FB_STR_ARENA_CAP,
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

                /* Positive check: submit valid frame + guest FB pointer/size for EL2 presentation */
                shm[40] = owner_hash;
                shm[41] = (uint64_t)(issue_cnt >= 0 ? issue_cnt : 999);
                shm[42] = (uint64_t)ctx.node_count;
                shm[43] = (uint64_t)ctx.glyph_count;
                shm[44] = (uint64_t)(uintptr_t)fb;
                shm[45] = (uint64_t)fb_bytes;
                __asm__ __volatile__("dmb ish" ::: "memory");
                good_fb = call_hvc(5, fb_hash, (uint64_t)min_y, vp);
            }

            if (init_rc == 0 && render_rc == 0 && issue_cnt == 0
                && min_y >= LN_SIM_FB_SAFE_TOP_PX
                && target_idx >= 0 && hit_idx == target_idx && cy >= LN_SIM_FB_SAFE_TOP_PX
                && bad_fb == 0xFFFFFFFFFFFFFFFFULL && good_fb == 1ULL) {
                call_hvc(0, 8, 1, good_fb);
                passed++;
            } else {
                call_hvc(0, 8, 0, good_fb);
            }
        }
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
