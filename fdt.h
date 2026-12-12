#pragma once
#include <stdint.h>
#include <stddef.h>

struct hw_info {
    uint64_t fdt_base;
    uint64_t fb_base;
    uint64_t fb_size;
    uint32_t fb_width;
    uint32_t fb_height;
    uint32_t fb_stride;
    uint64_t decon_base;
    uint64_t dpp0_base;
    uint64_t uart_pl011_base;
    int      is_qemu_virt;
    char     model[64];
};

void fdt_discover(uint64_t fdt_pa, struct hw_info * out);
