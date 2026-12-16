#include "fdt.h"

#define FDT_MAGIC      0xD00DFEEDu
#define FDT_BEGIN_NODE 1u
#define FDT_END_NODE   2u
#define FDT_PROP       3u
#define FDT_NOP        4u
#define FDT_END        9u

static uint32_t be32(const uint8_t * p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8)  |  (uint32_t)p[3];
}

static uint64_t be64(const uint8_t * p) {
    return ((uint64_t)be32(p) << 32) | (uint64_t)be32(p + 4);
}

static int str_eq(const char * a, const char * b) {
    while (*a && *b && *a == *b) { a++; b++; }
    return *a == 0 && *b == 0;
}

static int str_contains(const char * hay, const char * needle) {
    if (!*needle) return 1;
    for (const char * h = hay; *h; h++) {
        const char * p = h;
        const char * q = needle;
        while (*p && *q && *p == *q) { p++; q++; }
        if (!*q) return 1;
    }
    return 0;
}

static int prop_list_contains(const uint8_t * data, uint32_t len, const char * needle) {
    uint32_t i = 0;
    while (i < len) {
        const char * s = (const char *)(data + i);
        if (str_contains(s, needle)) return 1;
        while (i < len && data[i] != 0) i++;
        i++;
    }
    return 0;
}

static uint64_t parse_hex_after(const char * s, const char * key) {
    for (const char * h = s; *h; h++) {
        const char * p = h;
        const char * q = key;
        while (*p && *q && *p == *q) { p++; q++; }
        if (*q == 0) {
            if (p[0] == '0' && (p[1] == 'x' || p[1] == 'X')) p += 2;
            uint64_t v = 0;
            int any = 0;
            while (*p) {
                char c = *p;
                uint64_t d;
                if (c >= '0' && c <= '9') d = (uint64_t)(c - '0');
                else if (c >= 'a' && c <= 'f') d = (uint64_t)(c - 'a' + 10);
                else if (c >= 'A' && c <= 'F') d = (uint64_t)(c - 'A' + 10);
                else break;
                v = (v << 4) | d;
                any = 1;
                p++;
            }
            if (any) return v;
        }
    }
    return 0;
}

static int hex_digit(char c) {
    if (c >= '0' && c <= '9') return (int)(c - '0');
    if (c >= 'a' && c <= 'f') return (int)(c - 'a' + 10);
    if (c >= 'A' && c <= 'F') return (int)(c - 'A' + 10);
    return -1;
}

static uint32_t parse_hex_n(const char * s, const char * limit, int n, uint32_t * ok) {
    if (!*ok || s + n > limit) {
        *ok = 0u;
        return 0u;
    }
    uint32_t v = 0u;
    for (int i = 0; i < n; i++) {
        int d = hex_digit(s[i]);
        if (d < 0) {
            *ok = 0u;
            return 0u;
        }
        v = (v << 4) | (uint32_t)d;
    }
    return v;
}

static void append_prop_name(char * buf, size_t cap, const char * name) {
    if (cap == 0u || !name || !name[0]) return;
    size_t len = 0u;
    while (len < cap && buf[len] != '\0') len++;
    if (len + 1u >= cap) return;
    if (len > 0u) {
        buf[len++] = ',';
    }
    while (len + 1u < cap && *name) {
        buf[len++] = *name++;
    }
    buf[len] = '\0';
}

static void parse_cdt_hwid_str(const char * p, const char * limit, struct hw_info * out) {
    while (p < limit && (*p == ' ' || *p == '\t')) p++;
    if (p + 2 <= limit && p[0] == '0' && (p[1] == 'x' || p[1] == 'X')) p += 2;
    if (out->cdt_raw[0] == '\0') {
        uint32_t c = 0u;
        while (p + c < limit && c < 39u) {
            uint8_t ch = (uint8_t)p[c];
            if (ch == 0u || ch == (uint8_t)' ' || ch == (uint8_t)'\t' ||
                ch == (uint8_t)'\r' || ch == (uint8_t)'\n' ||
                ch < 0x20u || ch >= 0x7Fu) {
                break;
            }
            out->cdt_raw[c] = (char)ch;
            c++;
        }
        out->cdt_raw[c] = '\0';
    }
    uint32_t nhex = 0u;
    while (p + nhex < limit && hex_digit(p[nhex]) >= 0) nhex++;
    if (nhex < 18u) return;

    uint32_t ok = 1u;
    uint32_t plat  = parse_hex_n(p + 0,  limit, 4, &ok);
    uint32_t prod  = parse_hex_n(p + 4,  limit, 2, &ok);
    uint32_t stg   = parse_hex_n(p + 6,  limit, 2, &ok);
    uint32_t maj   = parse_hex_n(p + 8,  limit, 4, &ok);
    uint32_t minr  = parse_hex_n(p + 12, limit, 2, &ok);
    uint32_t var   = parse_hex_n(p + 14, limit, 2, &ok);
    uint32_t sku   = parse_hex_n(p + 16, limit, 2, &ok);
    uint32_t mhw   = (nhex >= 20u) ? parse_hex_n(p + 18, limit, 2, &ok) : 0u;
    uint32_t rfsub = (nhex >= 24u) ? parse_hex_n(p + 20, limit, 4, &ok) : 0u;
    if (ok) {
        out->cdt_valid    = 1u;
        out->cdt_platform = plat;
        out->cdt_product  = prod;
        out->cdt_stage    = stg;
        out->cdt_major    = maj;
        out->cdt_minor    = minr;
        out->cdt_variant  = var;
        out->cdt_rf_sku   = sku;
        out->cdt_modem_hw = mhw;
        out->cdt_rf_sub   = rfsub;
    }
}

static const char * find_arg_key(const char * args, const char * limit, const char * key) {
    for (const char * h = args; h < limit && *h != '\0'; h++) {
        const char * p = h;
        const char * q = key;
        while (p < limit && *q != '\0' && *p == *q) { p++; q++; }
        if (*q == '\0') return p;
    }
    return NULL;
}

static void parse_cdt_hwid(const char * args, uint32_t plen, struct hw_info * out) {
    const char * limit = args + plen;
    const char * val = find_arg_key(args, limit, "androidboot.cdt_hwid=");
    if (!val) val = find_arg_key(args, limit, "cdt_hwid=");
    if (val) {
        parse_cdt_hwid_str(val, limit, out);
    }
}

static uint32_t parse_dt_uint_prop(const uint8_t * data, uint32_t plen, uint32_t * ok) {
    *ok = 0u;
    if (plen == 0u) return 0u;
    uint32_t i = 0u;
    while (i < plen && (data[i] == ' ' || data[i] == '\t' || data[i] == '<')) i++;
    if (i + 1u < plen && data[i] == '0' && (data[i + 1u] == 'x' || data[i + 1u] == 'X')) {
        i += 2u;
        uint32_t v = 0u, any = 0u;
        while (i < plen) {
            int d = hex_digit((char)data[i]);
            if (d < 0) break;
            v = (v << 4) | (uint32_t)d;
            any = 1u;
            i++;
        }
        if (any && (i == plen || data[i] == '\0' || data[i] == '>' || data[i] == '\n' ||
                    data[i] == '\r' || data[i] == ' ')) {
            *ok = 1u;
            return v;
        }
    } else if (i < plen && hex_digit((char)data[i]) >= 0) {
        uint32_t start = i, has_alpha = 0u;
        while (i < plen) {
            char c = (char)data[i];
            int d = hex_digit(c);
            if (d < 0) break;
            if ((c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) has_alpha = 1u;
            i++;
        }
        if (i > start && (i == plen || data[i] == '\0' || data[i] == '>' || data[i] == '\n' ||
                          data[i] == '\r' || data[i] == ' ')) {
            uint32_t v = 0u;
            for (uint32_t j = start; j < i; j++) {
                int d = hex_digit((char)data[j]);
                v = has_alpha ? ((v << 4) | (uint32_t)d) : (v * 10u + (uint32_t)d);
            }
            *ok = 1u;
            return v;
        }
    }
    if (plen == 4u) { *ok = 1u; return be32(data); }
    if (plen == 2u) { *ok = 1u; return ((uint32_t)data[0] << 8) | (uint32_t)data[1]; }
    if (plen == 1u) { *ok = 1u; return (uint32_t)data[0]; }
    if (plen == 8u) { *ok = 1u; return (uint32_t)be64(data); }
    return 0u;
}

static void copy_dt_cstr15(const uint8_t * data, uint32_t plen, char * dst, uint32_t * out_len) {
    uint32_t n = 0u;
    while (n < plen && n < 15u) {
        uint8_t c = data[n];
        if (c == 0u || c == (uint8_t)'\r' || c == (uint8_t)'\n') break;
        if (c < 0x20u || c >= 0x7Fu) break;
        dst[n] = (char)c;
        n++;
    }
    dst[n] = '\0';
    *out_len = n;
}

static void read_reg_pair(const uint8_t * data, uint32_t len, uint32_t addr_cells, uint32_t size_cells,
                          uint64_t * base, uint64_t * size) {
    *base = 0;
    *size = 0;
    uint32_t off = 0;
    if (addr_cells == 2 && len >= 8) { *base = be64(data); off = 8; }
    else if (addr_cells == 1 && len >= 4) { *base = be32(data); off = 4; }
    else return;
    if (size_cells == 2 && len >= off + 8) { *size = be64(data + off); }
    else if (size_cells == 1 && len >= off + 4) { *size = be32(data + off); }
}

static void copy_first_compat(const uint8_t * data, uint32_t len, char * dst, size_t dst_cap) {
    if (dst[0] != '\0' || dst_cap == 0) return;
    uint32_t n = 0;
    while (n < len && data[n] != 0 && n + 1 < dst_cap) {
        dst[n] = (char)data[n];
        n++;
    }
    dst[n] = '\0';
}

static void add_tas_addr(struct hw_info * out, uint32_t addr) {
    uint32_t a = addr & 0xFFu;
    if (a == 0u) return;
    uint32_t a0 = out->tas_addr_mask & 0xFFu;
    uint32_t a1 = (out->tas_addr_mask >> 8) & 0xFFu;
    if (a0 == 0u) { out->tas_addr_mask = a; return; }
    if (a0 == a) return;
    if (a1 == 0u) { out->tas_addr_mask |= (a << 8); }
}

void fdt_discover(uint64_t fdt_pa, struct hw_info * out) {
    out->fdt_base = fdt_pa;
    out->fb_base = 0;
    out->fb_size = 0;
    out->fb_width = 0;
    out->fb_height = 0;
    out->fb_stride = 0;
    out->decon_base = 0;
    out->dpp0_base = 0;
    out->uart_pl011_base = 0;
    out->is_qemu_virt = 0;
    out->model[0] = 0;
    out->cdt_valid = 0u;
    out->cdt_platform = 0u;
    out->cdt_product = 0u;
    out->cdt_stage = 0u;
    out->cdt_major = 0u;
    out->cdt_minor = 0u;
    out->cdt_variant = 0u;
    out->cdt_rf_sku = 0u;
    out->cdt_modem_hw = 0u;
    out->cdt_rf_sub = 0u;
    out->modem_flag_valid = 0u;
    out->modem_flag = 0u;
    out->plat_rfid_valid = 0u;
    out->plat_rfid = 0u;
    out->modem_imei1_len = 0u;
    out->modem_imei2_len = 0u;
    for (size_t i = 0; i < sizeof(out->modem_imei1); i++) out->modem_imei1[i] = '\0';
    for (size_t i = 0; i < sizeof(out->modem_imei2); i++) out->modem_imei2[i] = '\0';
    out->bootargs_len = 0u;
    for (size_t i = 0; i < sizeof(out->cdt_raw); i++) out->cdt_raw[i] = '\0';
    for (size_t i = 0; i < sizeof(out->chosen_plat_props); i++) out->chosen_plat_props[i] = '\0';
    for (size_t i = 0; i < sizeof(out->chosen_cfg_props); i++) out->chosen_cfg_props[i] = '\0';
    out->initrd_start = 0ULL;
    out->initrd_end = 0ULL;
    out->aoc_board_id = 0u;
    out->aoc_board_rev = 0u;
    out->tas_addr_mask = 0u;
    out->touch_compat[0] = '\0';
    out->amp_compat[0] = '\0';
    out->wifi_compat[0] = '\0';
    for (size_t i = 0; i < 8; i++) out->cpu_mpidrs[i] = 0ULL;
    out->cpu_count = 0u;
    out->psci_use_hvc = 0u;

    if (fdt_pa == 0 || (fdt_pa & 3ULL) != 0) return;

    const uint8_t * fdt = (const uint8_t *)(uintptr_t)fdt_pa;
    if (be32(fdt) != FDT_MAGIC) return;

    uint32_t totalsize = be32(fdt + 4);
    uint32_t off_struct = be32(fdt + 8);
    uint32_t off_strings = be32(fdt + 12);
    uint32_t size_struct = be32(fdt + 36);
    if (off_struct >= totalsize || off_strings >= totalsize) return;

    const uint8_t * p = fdt + off_struct;
    const uint8_t * end = p + size_struct;
    const char * strings = (const char *)(fdt + off_strings);

    /* Stack of parent cell sizes & node classification */
    uint32_t acells[16];
    uint32_t scells[16];
    const char * names[16];
    int depth = 0;

    /* Current node scratch */
    int cur_is_simplefb = 0;
    int cur_is_splash = 0;
    int cur_is_decon = 0;
    int cur_is_dpp = 0;
    int cur_is_pl011 = 0;
    int cur_is_aoc = 0;
    int cur_is_tas = 0;
    int cur_is_cpu = 0;
    int cur_is_psci = 0;
    uint64_t cur_reg_base = 0, cur_reg_size = 0;
    uint32_t cur_w = 0, cur_h = 0, cur_stride = 0;
    uint32_t plat_seen = 0u;

    while (p + 4 <= end) {
        uint32_t tok = be32(p);
        p += 4;
        if (tok == FDT_NOP) continue;
        if (tok == FDT_END) break;

        if (tok == FDT_BEGIN_NODE) {
            const char * name = (const char *)p;
            while (p < end && *p != 0) p++;
            p++; /* NUL */
            while (((uintptr_t)p & 3u) != 0 && p < end) p++;

            if (depth < 16) {
                acells[depth] = (depth > 0) ? acells[depth - 1] : 2;
                scells[depth] = (depth > 0) ? scells[depth - 1] : 2;
                names[depth] = name;
            }
            depth++;

            cur_is_simplefb = str_contains(name, "framebuffer");
            cur_is_splash = str_contains(name, "cont_splash") || str_contains(name, "splash") ||
                            str_contains(name, "fb_");
            cur_is_decon = str_contains(name, "drmdecon@") || str_contains(name, "decon0") ||
                           str_contains(name, "decon@");
            cur_is_dpp = str_contains(name, "drmdpp@");
            cur_is_pl011 = str_contains(name, "pl011");
            cur_is_aoc = str_contains(name, "aoc");
            cur_is_tas = str_contains(name, "tas25");
            cur_is_cpu = (depth >= 2 && str_eq(names[1], "cpus") &&
                          (str_contains(name, "cpu@") || str_eq(name, "cpu")));
            cur_is_psci = (str_eq(name, "psci") || str_contains(name, "psci"));
            cur_reg_base = 0;
            cur_reg_size = 0;
            cur_w = 0; cur_h = 0; cur_stride = 0;
        } else if (tok == FDT_END_NODE) {
            /* Commit discovered node */
            if ((cur_is_simplefb || cur_is_splash) && cur_reg_base != 0) {
                /* Prefer explicit simple-framebuffer over generic splash if both exist */
                if (out->fb_base == 0 || cur_is_simplefb) {
                    out->fb_base = cur_reg_base;
                    out->fb_size = cur_reg_size;
                    if (cur_w) out->fb_width = cur_w;
                    if (cur_h) out->fb_height = cur_h;
                    if (cur_stride) out->fb_stride = cur_stride;
                }
            }
            if (cur_is_decon && cur_reg_base != 0 && out->decon_base == 0) {
                out->decon_base = cur_reg_base;
            }
            if (cur_is_dpp && cur_reg_base != 0 && out->dpp0_base == 0) {
                out->dpp0_base = cur_reg_base;
            }
            if (cur_is_pl011 && cur_reg_base != 0 && out->uart_pl011_base == 0) {
                out->uart_pl011_base = cur_reg_base;
            }
            if (depth > 0) depth--;
            cur_is_simplefb = cur_is_splash = cur_is_decon = cur_is_dpp = cur_is_pl011 = cur_is_aoc = cur_is_tas = cur_is_cpu = cur_is_psci = 0;
        } else if (tok == FDT_PROP) {
            if (p + 8 > end) break;
            uint32_t plen = be32(p);
            uint32_t nameoff = be32(p + 4);
            p += 8;
            const uint8_t * data = p;
            p += (plen + 3u) & ~3u;
            if (p > end) break;

            const char * pname = strings + nameoff;
            uint32_t pac = (depth >= 2 && depth - 2 < 16) ? acells[depth - 2] : 2;
            uint32_t psc = (depth >= 2 && depth - 2 < 16) ? scells[depth - 2] : 2;

            if (str_eq(pname, "#address-cells") && plen == 4 && depth > 0 && depth - 1 < 16) {
                acells[depth - 1] = be32(data);
            } else if (str_eq(pname, "#size-cells") && plen == 4 && depth > 0 && depth - 1 < 16) {
                scells[depth - 1] = be32(data);
            } else if (depth == 1 && str_eq(pname, "model") && plen > 0) {
                size_t n = plen < 63 ? plen : 63;
                for (size_t i = 0; i < n; i++) out->model[i] = (char)data[i];
                out->model[n] = 0;
                if (str_contains(out->model, "linux,dummy-virt") || str_contains(out->model, "QEMU")) {
                    out->is_qemu_virt = 1;
                }
            } else if (depth == 1 && str_eq(pname, "compatible")) {
                if (prop_list_contains(data, plen, "linux,dummy-virt")) {
                    out->is_qemu_virt = 1;
                }
            } else if (str_eq(pname, "compatible")) {
                if (prop_list_contains(data, plen, "simple-framebuffer")) cur_is_simplefb = 1;
                if (prop_list_contains(data, plen, "decon")) cur_is_decon = 1;
                if (prop_list_contains(data, plen, "arm,pl011")) cur_is_pl011 = 1;
                if (prop_list_contains(data, plen, "tas25")) {
                    cur_is_tas = 1;
                    copy_first_compat(data, plen, out->amp_compat, sizeof(out->amp_compat));
                } else if (prop_list_contains(data, plen, "cs35l41")) {
                    copy_first_compat(data, plen, out->amp_compat, sizeof(out->amp_compat));
                }
                if (prop_list_contains(data, plen, "focal") || prop_list_contains(data, plen, "ftm") ||
                    prop_list_contains(data, plen, "syna") || prop_list_contains(data, plen, "goodix")) {
                    copy_first_compat(data, plen, out->touch_compat, sizeof(out->touch_compat));
                }
                if (prop_list_contains(data, plen, "bcmdhd") || prop_list_contains(data, plen, "bcm43")) {
                    copy_first_compat(data, plen, out->wifi_compat, sizeof(out->wifi_compat));
                }
            } else if (cur_is_aoc && str_eq(pname, "aoc-board-id") && plen == 4u) {
                out->aoc_board_id = be32(data);
            } else if (cur_is_aoc && str_eq(pname, "aoc-board-rev") && plen == 4u) {
                out->aoc_board_rev = be32(data);
            } else if (cur_is_psci && str_eq(pname, "method")) {
                if (prop_list_contains(data, plen, "hvc")) out->psci_use_hvc = 1u;
                else if (prop_list_contains(data, plen, "smc")) out->psci_use_hvc = 0u;
            } else if (str_eq(pname, "reg")) {
                if (cur_is_cpu && out->cpu_count < 8u) {
                    uint64_t mpidr = 0ULL;
                    if (pac == 2 && plen >= 8u) mpidr = be64(data);
                    else if (plen >= 4u) mpidr = (uint64_t)be32(data);
                    out->cpu_mpidrs[out->cpu_count++] = mpidr;
                }
                if (cur_is_tas && plen == 4u) add_tas_addr(out, be32(data));
                read_reg_pair(data, plen, pac, psc, &cur_reg_base, &cur_reg_size);
            } else if (str_eq(pname, "width") && plen == 4) {
                cur_w = be32(data);
            } else if (str_eq(pname, "height") && plen == 4) {
                cur_h = be32(data);
            } else if (str_eq(pname, "stride") && plen == 4) {
                cur_stride = be32(data);
            } else if (depth == 2 && str_eq(names[1], "chosen") && str_eq(pname, "linux,initrd-start")) {
                if (plen == 8u) out->initrd_start = be64(data);
                else if (plen == 4u) out->initrd_start = (uint64_t)be32(data);
            } else if (depth == 2 && str_eq(names[1], "chosen") && str_eq(pname, "linux,initrd-end")) {
                if (plen == 8u) out->initrd_end = be64(data);
                else if (plen == 4u) out->initrd_end = (uint64_t)be32(data);
            } else if (depth == 3 && str_eq(names[1], "chosen") && str_eq(names[2], "config") && plen > 0) {
                append_prop_name(out->chosen_cfg_props, sizeof(out->chosen_cfg_props), pname);
                if (str_eq(pname, "imei1")) {
                    copy_dt_cstr15(data, plen, out->modem_imei1, &out->modem_imei1_len);
                } else if (str_eq(pname, "imei2")) {
                    copy_dt_cstr15(data, plen, out->modem_imei2, &out->modem_imei2_len);
                } else if (str_eq(pname, "modem_flag")) {
                    uint32_t ok = 0u;
                    uint32_t val = parse_dt_uint_prop(data, plen, &ok);
                    if (ok) {
                        out->modem_flag = val;
                        out->modem_flag_valid = 1u;
                    }
                } else if (str_eq(pname, "cdt_hwid")) {
                    parse_cdt_hwid_str((const char *)data, (const char *)(data + plen), out);
                }
            } else if (depth == 3 && str_eq(names[1], "chosen") && str_eq(names[2], "plat") && plen > 0) {
                append_prop_name(out->chosen_plat_props, sizeof(out->chosen_plat_props), pname);
                static const char * const plat_names[10] = {
                    "platform", "product", "stage", "major",
                    "minor", "variant", "modem_sku", "modem_hw",
                    "rf_sub", "rfid"
                };
                uint32_t * plat_ptrs[10] = {
                    &out->cdt_platform, &out->cdt_product, &out->cdt_stage, &out->cdt_major,
                    &out->cdt_minor,    &out->cdt_variant, &out->cdt_rf_sku, &out->cdt_modem_hw,
                    &out->cdt_rf_sub,   &out->plat_rfid
                };
                if (str_eq(pname, "cdt_hwid")) {
                    parse_cdt_hwid_str((const char *)data, (const char *)(data + plen), out);
                } else {
                    for (uint32_t k = 0u; k < 10u; k++) {
                        if (str_eq(pname, plat_names[k])) {
                            uint32_t ok = 0u;
                            uint32_t val = parse_dt_uint_prop(data, plen, &ok);
                            if (ok) {
                                *plat_ptrs[k] = val;
                                plat_seen |= (1u << k);
                                if (k == 9u) out->plat_rfid_valid = 1u;
                                if ((plat_seen & 3u) == 3u) out->cdt_valid = 1u;
                            }
                            break;
                        }
                    }
                }
            } else if (str_eq(pname, "bootargs") && plen > 0) {
                /* Some Pixel ABL versions pass cont_splash or framebuffer base in bootargs */
                const char * args = (const char *)data;
                out->bootargs_len = plen;
                parse_cdt_hwid(args, plen, out);
                if (out->fb_base == 0) {
                    uint64_t fb = parse_hex_after(args, "cont_splash=");
                    if (!fb) fb = parse_hex_after(args, "fb_base=");
                    if (fb) out->fb_base = fb;
                }
            }
        }
    }

    /* Pixel 9 Pro XL (komodo) fallback geometry when cont_splash has reg but no explicit width/height */
    if (out->fb_base != 0) {
        if (out->fb_width == 0) out->fb_width = 1344;
        if (out->fb_height == 0) out->fb_height = 2992;
        if (out->fb_stride == 0) out->fb_stride = out->fb_width * 4;
    }
}
