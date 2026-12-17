/* Freestanding EL1 C Shim & 1-Pass ARM64 NEON RAW10 Debayer Kernel for MediaGuest */
#include "silo_guest_rt_common.h"

extern lean_object * initialize_silo__guests__radiomedia_MediaGuest_Main(uint8_t builtin);
extern uint64_t      silo_guest_media_main(uint64_t shared_base, uint64_t guest_base, uint64_t guest_limit);

LEAN_EXPORT lean_object * media_guest_yield(void) {
#if defined(__aarch64__)
    register uint64_t x0 __asm__("x0") = SILO_HVC_YIELD;
    register uint64_t x1 __asm__("x1") = 0ULL;
    register uint64_t x2 __asm__("x2") = 0ULL;
    register uint64_t x3 __asm__("x3") = 0ULL;
    /* Clobber callee-saved NEON v8..v15 so clang spills them on MediaGuest's stack across yield */
    __asm__ __volatile__(
        "hvc #0"
        : "+r"(x0)
        : "r"(x1), "r"(x2), "r"(x3)
        : "memory", "v8", "v9", "v10", "v11", "v12", "v13", "v14", "v15"
    );
#endif
    return lean_box(0);
}

LEAN_EXPORT uint8_t  media_guest_rd8(uint64_t pa)  { return guest_rd8(pa); }
LEAN_EXPORT uint32_t media_guest_rd32(uint64_t pa) { return guest_rd32(pa); }
LEAN_EXPORT uint64_t media_guest_rd64(uint64_t pa) { return guest_rd64(pa); }

LEAN_EXPORT lean_object * media_guest_wr8(uint64_t pa, uint8_t v)   { return guest_wr8(pa, v); }
LEAN_EXPORT lean_object * media_guest_wr32(uint64_t pa, uint32_t v) { return guest_wr32(pa, v); }
LEAN_EXPORT lean_object * media_guest_wr64(uint64_t pa, uint64_t v) { return guest_wr64(pa, v); }

LEAN_EXPORT lean_object * media_guest_memzero(uint64_t pa, uint64_t len) {
    return guest_memzero(pa, len);
}
LEAN_EXPORT lean_object * media_guest_dcache_civac(uint64_t pa, uint64_t sz) {
    silo_dcache_civac((uintptr_t)pa, (size_t)sz);
    return lean_box(0);
}
LEAN_EXPORT lean_object * media_guest_delay_ms(uint64_t ms) {
    return guest_delay_ms(ms);
}
LEAN_EXPORT lean_object * media_guest_console_puts(b_lean_obj_arg s) {
    return guest_console_puts(s);
}

/* Allowlisted HVC_I2C_CAM = 0x0205 sensor I2C bridge (PMIC/MCLK/TZPC/S2MPU_ISPFE stay in EL2) */
static int cam_i2c_is_allowed(uint64_t bus_id, uint64_t addr7) {
    if (bus_id == SILO_CAM_BUS_HSI2C2) return addr7 == 0x1AULL;
    if (bus_id == SILO_CAM_BUS_HSI2C3) return addr7 == 0x1AULL;
    if (bus_id == SILO_CAM_BUS_HSI2C4) {
        return addr7 == 0x1AULL || addr7 == 0x3DULL || addr7 == 0x56ULL ||
               addr7 == 0x0CULL || addr7 == 0x50ULL;
    }
    if (bus_id == SILO_CAM_BUS_HSI2C5) return addr7 == 0x3DULL || addr7 == 0x56ULL;
    return 0;
}

LEAN_EXPORT uint64_t media_guest_i2c_cam(uint64_t bus_id, uint64_t addr7, uint64_t is_read,
                                         uint64_t width_bytes, uint64_t reg16, uint64_t val) {
    if (!cam_i2c_is_allowed(bus_id, addr7)) return 0ULL;
    uint64_t meta = ((bus_id & 0xFFFFULL) << 32) | ((addr7 & 0x7FULL) << 16) |
                    ((is_read & 1ULL) << 8) | (width_bytes & 0xFFULL);
    uint64_t rc = silo_hvc4(SILO_HVC_I2C_CAM, meta, reg16 & 0xFFFFULL, val & 0xFFFFULL);
    if (rc != 0ULL) return rc;

    /* On live hardware CCMD (magic=="CCMD" && arg0==0), do NOT fake sensor IDs on real I2C NAK */
    if (g_guest_shared_base != 0u &&
        guest_rd32((uint64_t)g_guest_shared_base + 0x0011A000ULL) == 0x444D4343u &&
        guest_rd32((uint64_t)g_guest_shared_base + 0x0011A00CULL) == 0u) {
        return 0ULL;
    }

    /* Standalone EL1 self-test loopback response when EL2 returns 0 for unimplemented HVC 0x0205 */
    uint64_t ok_bit = (1ULL << 63);
    if (is_read) {
        if (bus_id == SILO_CAM_BUS_HSI2C3 && addr7 == 0x1AULL) {
            if (reg16 == 0x0016ULL) return ok_bit | 0x0858ULL; /* IMX858 */
            if (reg16 == 0x034CULL) return ok_bit | 640ULL;
            return ok_bit | 0x0001ULL;
        }
        if (bus_id == SILO_CAM_BUS_HSI2C5 && (addr7 == 0x3DULL || addr7 == 0x56ULL)) {
            if (reg16 == 0x0000ULL) return ok_bit | 0x08EFULL; /* S5KGNK */
            if (reg16 == 0x034CULL) return ok_bit | 640ULL;
            return ok_bit | 0x0001ULL;
        }
        return ok_bit;
    }
    return ok_bit;
}

LEAN_EXPORT uint64_t media_guest_fb_flip(uint64_t a0, uint64_t a1) {
    return silo_hvc4(SILO_HVC_FB_FLIP, a0, a1, 0ULL);
}

/* 1-Pass ARM64 NEON Kernel: 16 source RAW10 pixels (20 bytes/row x 2 rows) -> 8 ARGB8888 pixels */
static const uint8_t k_raw10_high_idx[16] __attribute__((aligned(16))) = {
    0u, 1u, 2u, 3u,  5u, 6u, 7u, 8u,  10u, 11u, 12u, 13u,  15u, 16u, 17u, 18u
};
static const uint8_t k_raw10_lsb_idx[16] __attribute__((aligned(16))) = {
    4u, 4u, 4u, 4u,  9u, 9u, 9u, 9u,  14u, 14u, 14u, 14u,  19u, 19u, 19u, 19u
};
static const int8_t k_raw10_lsb_sh[16] __attribute__((aligned(16))) = {
    0, -2, -4, -6,  0, -2, -4, -6,  0, -2, -4, -6,  0, -2, -4, -6
};
static const uint8_t k_raw10_mask3[16] __attribute__((aligned(16))) = {
    3u, 3u, 3u, 3u,  3u, 3u, 3u, 3u,  3u, 3u, 3u, 3u,  3u, 3u, 3u, 3u
};

static void neon_debayer_16px_quads(
    const uint8_t * row0, const uint8_t * row1, uint32_t * dst,
    uint32_t bayer_order, int32_t ae_shift_signed,
    uint32_t gain_r_q8, uint32_t gain_g_q8, uint32_t gain_b_q8,
    uint64_t * sum_r, uint64_t * sum_g, uint64_t * sum_b
) {
#if defined(__aarch64__)
    uint64_t sr = 0ULL, sg = 0ULL, sb = 0ULL;
    uint32_t t0 = 0u, t1 = 0u, t2 = 0u, t3 = 0u, t4 = 0u;
    __asm__ __volatile__(
        "ldr q24, [%[hi_idx]]\n\t"
        "ldr q25, [%[lsb_idx]]\n\t"
        "ldr q26, [%[lsb_sh]]\n\t"
        "ldr q27, [%[mask3]]\n\t"

        /* Unpack 16 RAW10 pixels from row0 -> v4.8h (0..7), v5.8h (8..15)
         * Use 32-bit loads so 20-byte (0x14) RAW10 chunk steps never alignment-fault when MMU is off. */
        "ldr %w[t0], [%[r0]]\n\t"
        "ldr %w[t1], [%[r0], #4]\n\t"
        "ldr %w[t2], [%[r0], #8]\n\t"
        "ldr %w[t3], [%[r0], #12]\n\t"
        "ldr %w[t4], [%[r0], #16]\n\t"
        "ins v0.s[0], %w[t0]\n\t"
        "ins v0.s[1], %w[t1]\n\t"
        "ins v0.s[2], %w[t2]\n\t"
        "ins v0.s[3], %w[t3]\n\t"
        "fmov s1, %w[t4]\n\t"
        "tbl v2.16b, {v0.16b, v1.16b}, v24.16b\n\t"
        "tbl v3.16b, {v0.16b, v1.16b}, v25.16b\n\t"
        "ushl v3.16b, v3.16b, v26.16b\n\t"
        "and v3.16b, v3.16b, v27.16b\n\t"
        "uxtl v4.8h, v2.8b\n\t"
        "shl  v4.8h, v4.8h, #2\n\t"
        "uxtl v8.8h, v3.8b\n\t"
        "orr  v4.16b, v4.16b, v8.16b\n\t"                /* row0[0..7] */
        "uxtl2 v5.8h, v2.16b\n\t"
        "shl  v5.8h, v5.8h, #2\n\t"
        "uxtl2 v9.8h, v3.16b\n\t"
        "orr  v5.16b, v5.16b, v9.16b\n\t"                /* row0[8..15] */

        /* Unpack 16 RAW10 pixels from row1 -> v6.8h (0..7), v7.8h (8..15) */
        "ldr %w[t0], [%[r1]]\n\t"
        "ldr %w[t1], [%[r1], #4]\n\t"
        "ldr %w[t2], [%[r1], #8]\n\t"
        "ldr %w[t3], [%[r1], #12]\n\t"
        "ldr %w[t4], [%[r1], #16]\n\t"
        "ins v0.s[0], %w[t0]\n\t"
        "ins v0.s[1], %w[t1]\n\t"
        "ins v0.s[2], %w[t2]\n\t"
        "ins v0.s[3], %w[t3]\n\t"
        "fmov s1, %w[t4]\n\t"
        "tbl v2.16b, {v0.16b, v1.16b}, v24.16b\n\t"
        "tbl v3.16b, {v0.16b, v1.16b}, v25.16b\n\t"
        "ushl v3.16b, v3.16b, v26.16b\n\t"
        "and v3.16b, v3.16b, v27.16b\n\t"
        "uxtl v6.8h, v2.8b\n\t"
        "shl  v6.8h, v6.8h, #2\n\t"
        "uxtl v8.8h, v3.8b\n\t"
        "orr  v6.16b, v6.16b, v8.16b\n\t"                /* row1[0..7] */
        "uxtl2 v7.8h, v2.16b\n\t"
        "shl  v7.8h, v7.8h, #2\n\t"
        "uxtl2 v9.8h, v3.16b\n\t"
        "orr  v7.16b, v7.16b, v9.16b\n\t"                /* row1[8..15] */

        /* De-interleave 8 2x2 Bayer quads: v16=p00, v17=p01, v18=p10, v19=p11 */
        "uzp1 v16.8h, v4.8h, v5.8h\n\t"
        "uzp2 v17.8h, v4.8h, v5.8h\n\t"
        "uzp1 v18.8h, v6.8h, v7.8h\n\t"
        "uzp2 v19.8h, v6.8h, v7.8h\n\t"

        /* Select CFA channels -> v0=R, v1=G0, v2=G1, v3=B */
        "cmp %w[ord], #0\n\t"
        "b.ne 1f\n\t"
        "mov v0.16b, v16.16b\n\t"
        "mov v1.16b, v17.16b\n\t"
        "mov v2.16b, v18.16b\n\t"
        "mov v3.16b, v19.16b\n\t"
        "b 4f\n\t"
        "1:\n\t"
        "cmp %w[ord], #1\n\t"
        "b.ne 2f\n\t"
        "mov v0.16b, v17.16b\n\t"
        "mov v1.16b, v16.16b\n\t"
        "mov v2.16b, v19.16b\n\t"
        "mov v3.16b, v18.16b\n\t"
        "b 4f\n\t"
        "2:\n\t"
        "cmp %w[ord], #2\n\t"
        "b.ne 3f\n\t"
        "mov v0.16b, v18.16b\n\t"
        "mov v1.16b, v16.16b\n\t"
        "mov v2.16b, v19.16b\n\t"
        "mov v3.16b, v17.16b\n\t"
        "b 4f\n\t"
        "3:\n\t" /* BGGR */
        "mov v0.16b, v19.16b\n\t"
        "mov v1.16b, v17.16b\n\t"
        "mov v2.16b, v18.16b\n\t"
        "mov v3.16b, v16.16b\n\t"
        "4:\n\t"

        /* G = (G0 + G1) >> 1 */
        "add  v1.8h, v1.8h, v2.8h\n\t"
        "ushr v1.8h, v1.8h, #1\n\t"

        /* Apply Q8 AWB gains: (chan * gain_q8) >> 8 */
        "dup v20.8h, %w[gr]\n\t"
        "dup v21.8h, %w[gg]\n\t"
        "dup v22.8h, %w[gb]\n\t"
        "dup v23.8h, %w[sh]\n\t"

        "umull  v4.4s, v0.4h, v20.4h\n\t"
        "umull2 v5.4s, v0.8h, v20.8h\n\t"
        "ushr   v4.4s, v4.4s, #8\n\t"
        "ushr   v5.4s, v5.4s, #8\n\t"
        "uqxtn  v0.4h, v4.4s\n\t"
        "uqxtn2 v0.8h, v5.4s\n\t"

        "umull  v4.4s, v1.4h, v21.4h\n\t"
        "umull2 v5.4s, v1.8h, v21.8h\n\t"
        "ushr   v4.4s, v4.4s, #8\n\t"
        "ushr   v5.4s, v5.4s, #8\n\t"
        "uqxtn  v1.4h, v4.4s\n\t"
        "uqxtn2 v1.8h, v5.4s\n\t"

        "umull  v4.4s, v3.4h, v22.4h\n\t"
        "umull2 v5.4s, v3.8h, v22.8h\n\t"
        "ushr   v4.4s, v4.4s, #8\n\t"
        "ushr   v5.4s, v5.4s, #8\n\t"
        "uqxtn  v3.4h, v4.4s\n\t"
        "uqxtn2 v3.8h, v5.4s\n\t"

        /* Apply AE shift (-2, -1, 0, +1) and saturating narrow to 8-bit */
        "ushl   v0.8h, v0.8h, v23.8h\n\t"
        "ushl   v1.8h, v1.8h, v23.8h\n\t"
        "ushl   v3.8h, v3.8h, v23.8h\n\t"

        "uqxtn  v10.8b, v3.8h\n\t" /* B */
        "uqxtn  v11.8b, v1.8h\n\t" /* G */
        "uqxtn  v12.8b, v0.8h\n\t" /* R */
        "movi   v13.8b, #0xff\n\t" /* A */
        "st4    {v10.8b, v11.8b, v12.8b, v13.8b}, [%[dst]]\n\t"

        /* Single-pass AE/AWB channel accumulation */
        "uaddlv h14, v12.8b\n\t"
        "uaddlv h15, v11.8b\n\t"
        "uaddlv h16, v10.8b\n\t"
        "umov   %w[sr], v14.h[0]\n\t"
        "umov   %w[sg], v15.h[0]\n\t"
        "umov   %w[sb], v16.h[0]\n\t"
        : [sr] "=&r"(sr), [sg] "=&r"(sg), [sb] "=&r"(sb),
          [t0] "=&r"(t0), [t1] "=&r"(t1), [t2] "=&r"(t2), [t3] "=&r"(t3), [t4] "=&r"(t4)
        : [r0] "r"(row0), [r1] "r"(row1), [dst] "r"(dst),
          [ord] "r"(bayer_order & 3u),
          [gr] "r"(gain_r_q8), [gg] "r"(gain_g_q8), [gb] "r"(gain_b_q8),
          [sh] "r"(ae_shift_signed),
          [hi_idx] "r"(k_raw10_high_idx), [lsb_idx] "r"(k_raw10_lsb_idx),
          [lsb_sh] "r"(k_raw10_lsb_sh), [mask3] "r"(k_raw10_mask3)
        : "memory", "cc",
          "v0", "v1", "v2", "v3", "v4", "v5", "v6", "v7", "v8", "v9",
          "v10", "v11", "v12", "v13", "v14", "v15", "v16", "v17", "v18", "v19",
          "v20", "v21", "v22", "v23", "v24", "v25", "v26", "v27"
    );
    *sum_r += sr;
    *sum_g += sg;
    *sum_b += sb;
#else
    (void)row0; (void)row1; (void)dst; (void)bayer_order; (void)ae_shift_signed;
    (void)gain_r_q8; (void)gain_g_q8; (void)gain_b_q8;
    (void)sum_r; (void)sum_g; (void)sum_b;
#endif
}

LEAN_EXPORT uint64_t media_guest_neon_debayer(
    uint64_t src_raw_pa, uint64_t fb_back_pa,
    uint64_t src_w, uint64_t src_h, uint64_t src_stride,
    uint64_t fb_w, uint64_t fb_h, uint64_t fb_stride_px,
    uint64_t trusted_top_y, uint64_t dst_x, uint64_t dst_y,
    uint64_t bayer_order, uint64_t gain_shift, uint64_t awb_gains_q8
) {
    uint64_t out_w = src_w >> 1;
    uint64_t out_h = src_h >> 1;
    if (src_raw_pa == 0ULL || fb_back_pa == 0ULL || out_w == 0ULL || out_h == 0ULL) return 0ULL;
    if (dst_y < trusted_top_y || dst_y + out_h > fb_h || dst_x + out_w > fb_w) return 0ULL;

    uint32_t gain_r_q8 = (uint32_t)((awb_gains_q8 >> 32) & 0xFFFFULL);
    uint32_t gain_g_q8 = (uint32_t)((awb_gains_q8 >> 16) & 0xFFFFULL);
    uint32_t gain_b_q8 = (uint32_t)(awb_gains_q8 & 0xFFFFULL);
    if (gain_r_q8 == 0u) gain_r_q8 = 256u;
    if (gain_g_q8 == 0u) gain_g_q8 = 256u;
    if (gain_b_q8 == 0u) gain_b_q8 = 256u;

    int32_t ae_shift = (int32_t)(gain_shift & 3ULL) - 2; /* -2, -1, 0, +1 */
    uint64_t sum_r = 0ULL, sum_g = 0ULL, sum_b = 0ULL;
    uint64_t px_cnt = 0ULL;

    for (uint64_t oy = 0ULL; oy < out_h; oy++) {
        const uint8_t * row0 = (const uint8_t *)(uintptr_t)(src_raw_pa + (oy * 2ULL) * src_stride);
        const uint8_t * row1 = row0 + src_stride;
        uint32_t * fb_row = (uint32_t *)(uintptr_t)(fb_back_pa + ((dst_y + oy) * fb_stride_px + dst_x) * 4ULL);

        uint64_t ox = 0ULL;
        for (; ox + 8ULL <= out_w; ox += 8ULL) {
            uint64_t byte_off = (ox >> 1) * 5ULL; /* 8 output quads = 16 src pixels = 4*5 = 20 bytes */
            neon_debayer_16px_quads(
                row0 + byte_off, row1 + byte_off, fb_row + ox,
                (uint32_t)bayer_order, ae_shift,
                gain_r_q8, gain_g_q8, gain_b_q8,
                &sum_r, &sum_g, &sum_b
            );
            px_cnt += 8ULL;
        }
        /* Handle any <8 quad row tail cleanly in-pass */
        for (; ox + 1ULL < out_w; ox += 2ULL) {
            uint64_t byte_off = (ox >> 1) * 5ULL;
            uint8_t lsb0 = row0[byte_off + 4u];
            uint8_t lsb1 = row1[byte_off + 4u];
            for (uint64_t q = 0ULL; q < 2ULL; q++) {
                uint32_t p00 = ((uint32_t)row0[byte_off + q * 2u] << 2) | ((lsb0 >> (q * 4u)) & 3u);
                uint32_t p01 = ((uint32_t)row0[byte_off + q * 2u + 1u] << 2) | ((lsb0 >> (q * 4u + 2u)) & 3u);
                uint32_t p10 = ((uint32_t)row1[byte_off + q * 2u] << 2) | ((lsb1 >> (q * 4u)) & 3u);
                uint32_t p11 = ((uint32_t)row1[byte_off + q * 2u + 1u] << 2) | ((lsb1 >> (q * 4u + 2u)) & 3u);
                uint32_t ord = (uint32_t)(bayer_order & 3ULL);
                uint32_t r10 = (ord == 0u) ? p00 : (ord == 1u) ? p01 : (ord == 2u) ? p10 : p11;
                uint32_t g10 = (ord == 0u || ord == 3u) ? ((p01 + p10) >> 1) : ((p00 + p11) >> 1);
                uint32_t b10 = (ord == 0u) ? p11 : (ord == 1u) ? p10 : (ord == 2u) ? p01 : p00;
                uint32_t rw = (r10 * gain_r_q8) >> 8;
                uint32_t gw = (g10 * gain_g_q8) >> 8;
                uint32_t bw = (b10 * gain_b_q8) >> 8;
                uint32_t rs = (ae_shift < 0) ? (rw >> (uint32_t)(-ae_shift)) : (rw << (uint32_t)ae_shift);
                uint32_t gs = (ae_shift < 0) ? (gw >> (uint32_t)(-ae_shift)) : (gw << (uint32_t)ae_shift);
                uint32_t bs = (ae_shift < 0) ? (bw >> (uint32_t)(-ae_shift)) : (bw << (uint32_t)ae_shift);
                uint32_t r8 = (rs > 255u) ? 255u : rs;
                uint32_t g8 = (gs > 255u) ? 255u : gs;
                uint32_t b8 = (bs > 255u) ? 255u : bs;
                fb_row[ox + q] = 0xFF000000u | (r8 << 16) | (g8 << 8) | b8;
                sum_r += r8; sum_g += g8; sum_b += b8;
                px_cnt++;
            }
        }
    }

    uint64_t avg_r = (px_cnt != 0ULL) ? ((sum_r / px_cnt) & 0xFFULL) : 0ULL;
    uint64_t avg_g = (px_cnt != 0ULL) ? ((sum_g / px_cnt) & 0xFFULL) : 0ULL;
    uint64_t avg_b = (px_cnt != 0ULL) ? ((sum_b / px_cnt) & 0xFFULL) : 0ULL;
    return (1ULL << 63) | (avg_r << 32) | (avg_g << 16) | avg_b;
}

void media_guest_boot(uint64_t secret_addr, uint64_t shared_base, uint64_t guest_base, uint64_t guest_limit) {
    (void)secret_addr;
    guest_init_heap_from_sp(shared_base, guest_base, guest_limit);
    lean_object * init_res = initialize_silo__guests__radiomedia_MediaGuest_Main(1u);
    if (init_res) lean_dec(init_res);
    uint64_t rc = silo_guest_media_main(shared_base, guest_base, guest_limit);
    (void)silo_hvc4(SILO_HVC_EXIT, rc, 0ULL, 0ULL);
    for (;;) {
        __asm__ __volatile__("wfe" ::: "memory");
    }
}
