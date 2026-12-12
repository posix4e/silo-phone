# SiloUfsScan — Read-Only UFS 4.0 GPT & Android `super` LP Metadata Locator Notes

**Files owned by Track W4:**
- `drivers/io/SiloUfsScan.lean`
- `drivers/io/UFS_FW_NOTES.md`

**Safety guarantee:** **100% READ-ONLY.** `SiloUfsScan.lean` imports ONLY `el2_dma_read32` — it cannot issue any MMIO write or UFS write command.

---

## 1. Pixel 9 Pro XL (`komodo`) UFS 4.0 LUN 0..5 & Android `super` Layout

On Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`), UFS 4.0 exposes 4096-byte logical blocks (`LBA = 4096 B = 8 × 512 B sectors`):

- **LUN 0 (`sda`)**: Main GPT (34+ entries; already live-verified on silicon via `silo_ufs_read_gpt`: `persist`, `klog`, `misc`, `frp`, `efs`, `efs_backup`, `modem_userdata`, `trusty_persist`, `super`, `userdata`, ...).
  - GPT header lives at **LBA 1** (`"EFI PART"`, `numEntries` at `+0x50`).
  - GPT partition entries (128 bytes each, **32 entries per 4 KiB LBA**) start at **LBA 2** (`entries 0..31`), **LBA 3** (`entries 32..63`), etc.
  - Because `super` often sits past entry 31 (e.g. LBA 3 on LUN 0) or on another LUN (`LUN 0..5`), the drop-in probe below scans LUN 0..5 GPT entry LBAs `2` and `3` (`ceil(numEntries / 32)` blocks).
- **Factory Broadcom `BCM4390` Wi-Fi 7 assets on UFS:**
  - `super` -> logical partition **`vendor_a`** (or **`vendor_dlkm_a`**): `/vendor/firmware/fw_bcmdhd.bin` (or `/vendor/etc/wifi/`), `clm_blob`, `bcmdhd.cal` / NVRAM template.
  - **`persist`** / **`efs`**: factory per-device Wi-Fi calibration & MAC address.

### Verified AOSP `liblp` On-Disk Layout (`metadata_format.h`)

All offsets below are verified directly against AOSP `system/core/fs_mgr/liblp/include/liblp/metadata_format.h` on 4096-byte UFS blocks:

| Relative 4 KiB LBA | Byte Offset in `super` | Structure | Key Fields |
|---|---|---|---|
| `super + 0` | `0x0000` | `LP_PARTITION_RESERVED_BYTES` | 4096 B reserved zeroed header |
| `super + 1` | `0x1000` | **Primary `LpMetadataGeometry`** | `+0` magic=`0x616C4467` (`"gDla"`), `+4` `struct_size` (`52`), `+40` `metadata_max_size` (`65536`), `+44` `metadata_slot_count` (`2`), `+48` `logical_block_size` (`4096`) |
| `super + 2` | `0x2000` | Backup `LpMetadataGeometry` | Exact mirror of `super + 1` |
| `super + 3` | `0x3000` | **Slot 0 `LpMetadataHeader` + Tables** | `+0` magic=`0x414C5030` (`"0PLA"`), `+4` major=`10` \| minor=`0..2`, `+8` `header_size` (`128` v1.0 / `256` v1.2), `+80` partitions desc (`entry_size=52`), `+92` extents desc (`entry_size=24`) |
| `super + 3 + (metaMaxSize >> 12)` | `0x3000 + metaMaxSize` | Slot 1 `LpMetadataHeader` + Tables | For `metaMaxSize = 65536`: `super + 19` |

- **`LpMetadataPartition` (52 B)**: `+0..35` ASCII name, `+36` attributes, `+40` `first_extent_index`, `+44` `num_extents`, `+48` `group_index`.
- **`LpMetadataExtent` (24 B)**: `+0..7` `num_sectors` (512 B), `+8` `target_type` (`0 = LINEAR`), `+12..19` `target_data` (512 B sector offset inside `super`), `+20` `target_source`.
- **Absolute 4 KiB UFS LBA of logical partition start:** `super_first_lba + (target_data >> 3)`.

---

## 2. Exported C API (0 New C Externs, 0 `lean.h` Changes, 0 Heap Allocs)

No `initialize_*()` call is needed. All `dmaOff` arguments use `0x1000ULL` (`SiloUfsRead.dmaDataOff`).

```c
/* GPT entry scanner (128 B entries, up to 32 per 4 KiB LBA)
 * targetTag: 0="super", 1="vendor_a", 2="persist", 3="efs", 4="vendor_dlkm_a", 5="boot_a"
 * returns: (1ULL<<63) | (entryIdx<<56) | (firstLba & 0x00FFFFFFFFFFFFFFULL), or 0 */
extern uint64_t silo_ufs_gpt_find_part(uint64_t dmaOff, uint32_t numEntries, uint32_t targetTag);
extern uint64_t silo_ufs_gpt_entry_last_lba(uint64_t dmaOff, uint32_t entryIdx);

/* Android super LP metadata parser (read-only)
 * geometry returns: (1ULL<<63) | (slotCount<<48) | (metaMaxSize<<16) | structSize, or 0
 * find_vendor targetTag: 0="vendor_a", 1="vendor_dlkm_a", 2="vendor_b", 3="system_a"
 * find_vendor returns: (1ULL<<63) | ((numSectors512 & 0x7FFFFFFF)<<32) | startSector512, or 0 */
extern uint64_t silo_ufs_lp_parse_geometry(uint64_t dmaOff);
extern uint64_t silo_ufs_lp_find_vendor(uint64_t dmaOff, uint32_t targetTag);
extern uint64_t silo_ufs_lp_sector_to_lba(uint64_t superFirstLba, uint64_t sector512);
extern uint64_t silo_ufs_lp_slot_lba(uint64_t superFirstLba, uint32_t metaMaxSize, uint32_t slotIdx);

/* Filesystem superblock magic probe at start of logical partition
 * returns: 1=EROFS (0xE0F5E1E2@+1024), 2=ext4 (0xEF53@+1080), 3=F2FS (0xF2F52010@+1024),
 *          4=AVB0 (0x30425641@+0), 0=unknown */
extern uint32_t silo_ufs_probe_fs_magic(uint64_t dmaOff);
```

---

## 3. Drop-In Integration Guide for `@integrator`

### A. `build_pixel.sh`
```bash
"$LEAN_UNIFIED" -c build/SiloUfsScan.c drivers/io/SiloUfsScan.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloUfsScan.o build/SiloUfsScan.c
# Append build/SiloUfsScan.o to the "$LD" link command.
```

### B. Read-Only Live Pixel 9 Pro XL Probe (`pixel_main.c`)

Safe to call right after `silo_ufs_read_gpt(ufs_dma_phys)` succeeds (or on demand over USB-C):

```c
static const char *fs_magic_name(uint32_t m) {
    switch (m) {
        case 1: return "EROFS";
        case 2: return "ext4";
        case 3: return "F2FS";
        case 4: return "AVB0";
        default: return "UNKNOWN";
    }
}

static void probe_ufs_super_wifi_fw(uint64_t ufs_dma_phys) {
    uint64_t super_lun = 0, super_lba = 0, super_last = 0;
    uint64_t persist_lba = 0, efs_lba = 0;

    /* 1. Read-only scan of LUN 0..5 GPTs (LBA 1 header + LBA 2..4 entry blocks) */
    for (uint32_t lun = 0; lun < 6; lun++) {
        uint64_t r = silo_ufs_read_block(ufs_dma_phys, lun, 1ULL);
        if ((r >> 32) != 1ULL) continue;
        if (el2_dma_read32(0x1000ULL) != 0x20494645U ||
            el2_dma_read32(0x1004ULL) != 0x54524150U) continue; /* "EFI PART" */
        uint32_t num_ent = el2_dma_read32(0x1050ULL);
        uint32_t blk_cnt = (num_ent + 31u) / 32u;
        if (blk_cnt > 4u) blk_cnt = 4u;

        for (uint32_t b = 0; b < blk_cnt; b++) {
            if ((silo_ufs_read_block(ufs_dma_phys, lun, 2ULL + b) >> 32) != 1ULL) break;
            uint32_t rem = (num_ent > b * 32u) ? (num_ent - b * 32u) : 0u;
            if (!super_lba) {
                uint64_t f = silo_ufs_gpt_find_part(0x1000ULL, rem, 0u); /* "super" */
                if (f >> 63) {
                    super_lun  = lun;
                    super_lba  = f & 0x00FFFFFFFFFFFFFFULL;
                    super_last = silo_ufs_gpt_entry_last_lba(0x1000ULL, (uint32_t)((f >> 56) & 0x7Fu));
                }
            }
            if (!persist_lba) {
                uint64_t f = silo_ufs_gpt_find_part(0x1000ULL, rem, 2u); /* "persist" */
                if (f >> 63) persist_lba = f & 0x00FFFFFFFFFFFFFFULL;
            }
            if (!efs_lba) {
                uint64_t f = silo_ufs_gpt_find_part(0x1000ULL, rem, 3u); /* "efs" */
                if (f >> 63) efs_lba = f & 0x00FFFFFFFFFFFFFFULL;
            }
        }
    }

    con_puts("UFS GPT Scan       : super=LUN"); con_putdec(super_lun);
    con_puts("@0x"); con_puthex64(super_lba);
    con_puts("..0x"); con_puthex64(super_last);
    con_puts(" persist=0x"); con_puthex64(persist_lba);
    con_puts(" efs=0x"); con_puthex64(efs_lba);
    con_puts("\n");
    if (!super_lba) return;

    /* 2. Parse Android super LP Geometry at super_first_lba + 1 */
    if ((silo_ufs_read_block(ufs_dma_phys, (uint32_t)super_lun, super_lba + 1ULL) >> 32) != 1ULL) return;
    uint64_t geo = silo_ufs_lp_parse_geometry(0x1000ULL);
    if (!(geo >> 63)) {
        con_puts("UFS super LP Geo   : INVALID\n");
        return;
    }
    uint32_t slots  = (uint32_t)((geo >> 48) & 0x7FFFu);
    uint32_t max_sz = (uint32_t)((geo >> 16) & 0xFFFFFFFFu);
    uint64_t hdr_lba = silo_ufs_lp_slot_lba(super_lba, max_sz, 0u);
    con_puts("UFS super LP Geo   : OK slots="); con_putdec(slots);
    con_puts(" maxSz="); con_putdec(max_sz);
    con_puts(" slot0=0x"); con_puthex64(hdr_lba);
    con_puts("\n");

    /* 3. Parse Slot 0 LP Header & locate vendor_a / vendor_dlkm_a */
    if ((silo_ufs_read_block(ufs_dma_phys, (uint32_t)super_lun, hdr_lba) >> 32) != 1ULL) return;
    uint64_t va = silo_ufs_lp_find_vendor(0x1000ULL, 0u); /* vendor_a */
    uint64_t vd = silo_ufs_lp_find_vendor(0x1000ULL, 1u); /* vendor_dlkm_a */
    if (va >> 63) {
        uint64_t va_sec = va & 0xFFFFFFFFULL;
        uint64_t va_cnt = (va >> 32) & 0x7FFFFFFFULL;
        uint64_t va_lba = silo_ufs_lp_sector_to_lba(super_lba, va_sec);
        uint32_t fs = 0;
        if ((silo_ufs_read_block(ufs_dma_phys, (uint32_t)super_lun, va_lba) >> 32) == 1ULL)
            fs = silo_ufs_probe_fs_magic(0x1000ULL);
        con_puts("UFS LP vendor_a    : LBA=0x"); con_puthex64(va_lba);
        con_puts(" sec512="); con_putdec(va_cnt);
        con_puts(" FS="); con_puts(fs_magic_name(fs));
        con_puts("\n");
    }
    if (vd >> 63) {
        uint64_t vd_sec = vd & 0xFFFFFFFFULL;
        uint64_t vd_lba = silo_ufs_lp_sector_to_lba(super_lba, vd_sec);
        uint32_t fs = 0;
        if ((silo_ufs_read_block(ufs_dma_phys, (uint32_t)super_lun, vd_lba) >> 32) == 1ULL)
            fs = silo_ufs_probe_fs_magic(0x1000ULL);
        con_puts("UFS LP vendor_dlkm : LBA=0x"); con_puthex64(vd_lba);
        con_puts(" FS="); con_puts(fs_magic_name(fs));
        con_puts("\n");
    }
}
```

### C. Next Step: Reading `/vendor/firmware/fw_bcmdhd.bin` Directly from UFS
Once the live probe reports `FS=EROFS` (standard on Android 15/16 Pixel 9 `vendor_a`) or `FS=ext4`:
- **EROFS (`0xE0F5E1E2` at `+1024`)**: Read `root_nid` (`u16` at `+1024+14`) and `meta_blkaddr` (`u32` at `+1024+40`) -> walk fixed-size 12-byte `erofs_dirent` entries (`vendor` -> `firmware`/`etc/wifi` -> `fw_bcmdhd.bin`, `bcmdhd.cal`, `clm_blob`) -> stream flat/LZ4 blocks straight into `BCM4390` BAR2 TCM with zero Linux!
- **ext4 (`0xEF53` at `+1080`)**: Walk root inode `#2` -> `etc/wifi` or `firmware` -> extent tree `0xF30A` -> read contiguous 4 KiB blocks directly!

---

## 4. Verification Summary

- **Compiler:** `lean -c` (`lean4-secret-handles`) -> **0 warnings, 0 errors**, all 5 kernel-checked `decide` proof bundles verified:
  - `gpt_utf16le_name_matching`
  - `lp_geometry_parse_and_reject`
  - `lp_header_tables_and_names`
  - `lp_extent_sector_to_ufs_lba`
  - `fs_magic_classification`
- **Freestanding AArch64 compile & zero-alloc link test:**
  - `clang --target=aarch64-unknown-none-elf -I include -DNDEBUG -Werror=implicit-function-declaration`: **0 warnings, 0 errors**.
  - `ld64.lld -pie -nostdlib --gc-sections` linked with **ONLY `el2_dma_read32`** (deliberately omitting `lean_alloc_ctor` / `lean_dec_ref` / `lean_free_small_object`): **`ZERO_ALLOC_LLD_LINK_OK (5.0K)`** — proves **0 `Nat`/`Int`/`String` symbols and 0 runtime heap allocations**.
- **Live host C smoke test (asserts enabled, no `initialize_*`):**
  - `GPT scan OK: super@LBA 0x10000..0x20ffff, persist@0x100, efs@0x300 (skipped efs_backup)`
  - `LP Geometry OK: slots=2 maxSz=65536 structSz=52 slot0_lba=0x10003`
  - `LP Metadata v1.2 OK: vendor_a sec=1000000 (LBA 0x2e848, 750000 sectors), vendor_dlkm_a sec=1800000`
  - `FS magic probe OK: EROFS=1, ext4=2, F2FS=3, AVB0=4, empty=0`
