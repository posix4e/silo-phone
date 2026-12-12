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
    uint64_t cur_reg_base = 0, cur_reg_size = 0;
    uint32_t cur_w = 0, cur_h = 0, cur_stride = 0;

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
            cur_is_simplefb = cur_is_splash = cur_is_decon = cur_is_dpp = cur_is_pl011 = 0;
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
            } else if (str_eq(pname, "reg")) {
                read_reg_pair(data, plen, pac, psc, &cur_reg_base, &cur_reg_size);
            } else if (str_eq(pname, "width") && plen == 4) {
                cur_w = be32(data);
            } else if (str_eq(pname, "height") && plen == 4) {
                cur_h = be32(data);
            } else if (str_eq(pname, "stride") && plen == 4) {
                cur_stride = be32(data);
            } else if (str_eq(pname, "bootargs") && plen > 0) {
                /* Some Pixel ABL versions pass cont_splash or framebuffer base in bootargs */
                const char * args = (const char *)data;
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
