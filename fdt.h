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
    uint32_t cdt_valid;
    uint32_t cdt_platform;
    uint32_t cdt_product;
    uint32_t cdt_stage;
    uint32_t cdt_major;
    uint32_t cdt_minor;
    uint32_t cdt_variant;
    uint32_t cdt_rf_sku;
    uint32_t cdt_modem_hw;
    uint32_t cdt_rf_sub;
    uint32_t modem_flag_valid;
    uint32_t modem_flag;
    uint32_t plat_rfid_valid;
    uint32_t plat_rfid;
    uint32_t modem_imei1_len;
    uint32_t modem_imei2_len;
    char     modem_imei1[16];
    char     modem_imei2[16];
    uint32_t bootargs_len;
    char     cdt_raw[40];
    char     chosen_plat_props[96];
    char     chosen_cfg_props[96];
    uint64_t initrd_start;
    uint64_t initrd_end;
    uint32_t aoc_board_id;
    uint32_t aoc_board_rev;
    uint32_t tas_addr_mask;
    char     touch_compat[48];
    char     amp_compat[48];
    char     wifi_compat[48];
    uint64_t cpu_mpidrs[8];
    uint32_t cpu_count;
    uint32_t psci_use_hvc;
};

void fdt_discover(uint64_t fdt_pa, struct hw_info * out);
