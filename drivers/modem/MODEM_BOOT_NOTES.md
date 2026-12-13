# SiloModemBoot — Pure-Lean 5G Modem `Exynos 5400` Stage-1 `BOOT` CRC-32 Verifier & Staging Prep

**Files owned by Track M4:**
- `drivers/modem/SiloModemBoot.lean`
- `drivers/modem/MODEM_BOOT_NOTES.md`

**Safety guarantee:** **100% READ-ONLY.** `SiloModemBoot.lean` imports ONLY `el2_dma_read32` — it cannot issue any MMIO write or UFS write command, allocates zero heap memory, and requires zero `initialize_*()` calls (all constants are `abbrev`-inlined).

---

## 1. Exported C API (6 Exports, 0 New C Externs, 0 `lean.h` Changes, 0 Heap Allocs)

```c
/* 1. Bit-exact IEEE 802.3 reflected CRC-32 (poly 0xEDB88320) over 1..4 LE bytes
 *    Operates on raw running state crcIn (no implicit pre/post XOR):
 *      - Standard IEEE 802.3: init 0xFFFFFFFFu, stream chunks, final (crc ^ 0xFFFFFFFFu)
 *      - Linux crc32_le(0):   init 0x00000000u, stream chunks, no final XOR */
extern uint32_t silo_modem_boot_crc32_word(uint32_t crcIn, uint32_t wordLE, uint32_t nBytes);

/* 2. Stream CRC-32 across byteLen bytes (clamped <= 4096) in g_ufs_dma_buf[dmaOff ..]
 *    via el2_dma_read32. Handles both 4-byte-aligned (0x1000, 0x1410 for TOC[1] BOOT
 *    boff=0x410) and arbitrary unaligned byte offsets while issuing strictly 4-byte-
 *    aligned el2_dma_read32 reads. */
extern uint32_t silo_modem_boot_crc32_dma(uint32_t crcIn, uint64_t dmaOff, uint32_t byteLen);

/* 3. Compare raw running states (seed=0xFFFFFFFF and seed=0x00000000) vs TOC[1].crc:
 *    returns 1=IEEE 802.3 (~seedFF), 2=raw seedFF, 3=raw seed0 (crc32_le(0)),
 *            4=inverted seed0 (~seed0), 0=no match */
extern uint32_t silo_modem_boot_crc32_match(uint32_t rawSeedFF, uint32_t rawSeed0,
                                            uint32_t expectedCrc);

/* 4. Exynos 5400 Stage-1 BOOT S2MPU_HSI1 cage containment verifier:
 *    returns 1 iff 4 <= bootSize <= 256 KiB (0x40000), 4 KiB page-aligned stage1Phys &
 *    cageBase, no 64-bit wrap, and [stage1Phys, stage1Phys+bootSize) <= [cageBase,
 *    cageBase+cageSize) <= [0x84200000, 0x84400000) (disjoint from EL2, Wi-Fi 0x84000000,
 *    Camera 0x84600000, and OLED >= 0x90000000); 0 otherwise. */
extern uint32_t silo_modem_boot_stage1_check(uint32_t bootSize, uint64_t stage1Phys,
                                             uint64_t cageBase, uint64_t cageSize);

/* 5. Validated Exynos 5400 Stage-1 CMD_INIT_START / msi_reg_type transfer descriptor:
 *    enforces stage1_check + stage1Phys >= 0x84250000 (disjoint from SBD SHMEM rings) +
 *    valid bootCmd (0x0001 CMD_INIT_START, 0x0002, 0x0008, 0x000D, 0x000F).
 *    returns (1ULL<<63) | ((bootCmd & 0x7FFF)<<48) | (((stage1Phys-0x84200000)>>12)<<32)
 *            | bootSize, or 0 if unsafe. */
extern uint64_t silo_modem_boot_stage1_desc(uint32_t bootSize, uint64_t stage1Phys,
                                            uint32_t bootCmd);

/* 6. First-16-byte TOC[1] BOOT header classifier:
 *    1=ARM32_VEC, 2=ARM64_VEC, 3=ELF, 4=SAMSUNG_SIGNED/DER, 5=EXYNOS_PBL,
 *    6=ALL_ZERO, 7=ERASED_FF, 0=UNKNOWN */
extern uint32_t silo_modem_boot_classify_boot_hdr(uint32_t w0, uint32_t w1,
                                                  uint32_t w2, uint32_t w3);
```

---

## 2. Drop-In Integration Guide for `@integrator`

### A. `build_pixel.sh` (3 lines)
```bash
"$LEAN_UNIFIED" -c build/SiloModemBoot.c drivers/modem/SiloModemBoot.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloModemBoot.o build/SiloModemBoot.c
# Append build/SiloModemBoot.o to the "$LD" link command.
```

### B. Live Pixel 9 Pro XL `TOC[1] BOOT` (`boff=0x410`, `size=0x21C00`, `crc=0xa4e13c35`) Verifier & Stage-1 Prep (`pixel_main.c`)

On Pixel 9 Pro XL, `modem_a/images/.../modem.bin` (`ino=48`) stores `TOC[1] BOOT` starting at byte offset **`0x410`** (`1040` B inside logical block 0) with exact length **`0x21C00`** (`138,240` B, spanning 35 4 KiB blocks) and TOC CRC **`0xa4e13c35`**. Because `SiloModemBoot` runs both `seed=0xFFFFFFFF` and `seed=0x00000000` in one pass, a single 35-block read verifies both the image integrity AND which CRC-32 convention Samsung `TOC` uses:

```c
/* Verify TOC[1] BOOT CRC-32 + header class + Stage-1 0x84280000 cage descriptor */
static void verify_modem_toc1_boot(const ext4_ctx_t *modem_fs, uint64_t ufs_dma_phys,
                                   uint32_t modem_bin_ino, uint32_t boot_boff,
                                   uint32_t boot_size, uint32_t expected_crc) {
    /* 1. Validate 2 MiB S2MPU_HSI1 staging at 0x84280000 (SBD regionId=8) */
    uint32_t safe = silo_modem_boot_stage1_check(boot_size, 0x84280000ULL,
                                                 0x84200000ULL, 0x200000ULL);
    uint64_t desc = silo_modem_boot_stage1_desc(boot_size, 0x84280000ULL, 0x0001u); /* CMD_INIT_START */

    /* 2. Stream all 35 4 KiB blocks of TOC[1] BOOT through CRC-32 (seed ~0 and seed 0) */
    uint32_t raw_ff = 0xFFFFFFFFu, raw_00 = 0x00000000u;
    uint32_t hdr[4] = {0, 0, 0, 0};
    uint32_t pos = boot_boff, rem = boot_size, first = 1u;
    while (rem > 0u) {
        uint32_t lblk  = pos >> 12;
        uint32_t inblk = pos & 0xFFFu;
        uint32_t chunk = 4096u - inblk;
        if (chunk > rem) chunk = rem;
        /* Read logical block `lblk` of `modem.bin` (via ext4 extent lookup) into g_ufs_dma_buf[0x1000] */
        if (!ext4_read_file_lblock(modem_fs, ufs_dma_phys, modem_bin_ino, lblk)) break;
        if (first) {
            for (uint32_t i = 0u; i < 4u; i++)
                hdr[i] = el2_dma_read32(0x1000ULL + (uint64_t)inblk + (uint64_t)i * 4ULL);
            first = 0u;
        }
        raw_ff = silo_modem_boot_crc32_dma(raw_ff, 0x1000ULL + (uint64_t)inblk, chunk);
        raw_00 = silo_modem_boot_crc32_dma(raw_00, 0x1000ULL + (uint64_t)inblk, chunk);
        pos += chunk;
        rem -= chunk;
    }

    uint32_t crc_kind = silo_modem_boot_crc32_match(raw_ff, raw_00, expected_crc);
    uint32_t hdr_cls  = silo_modem_boot_classify_boot_hdr(hdr[0], hdr[1], hdr[2], hdr[3]);
    /* Log: safe, desc, hdr[0..3], hdr_cls, (raw_ff ^ 0xFFFFFFFFu), raw_00, expected_crc, crc_kind */
    (void)safe; (void)desc; (void)crc_kind; (void)hdr_cls;
}
```

---

## 3. Verification Summary

- **Lean Compiler:** `lean -c` (`lean4-secret-handles`) -> **0 warnings, 0 errors**, all **4** kernel-checked `decide` proof bundles verified:
  - `modem_boot_crc32_ieee_canonical_proofs` (canonical `"123456789" == 0xCBF43926` across 4+4+1 and 2+3+4 splits, 0-byte identity, clamp, all 4 CRC convention matches)
  - `modem_boot_stage1_cage_containment_proofs` (`0x21C00 @ 0x84280000`, `0x40000 @ 0x843C0000`, overflow, unaligned, EL2/Wi-Fi/Camera/OLED/64-bit-wrap rejections)
  - `modem_boot_stage1_desc_proofs` (`CMD_INIT_START` packing `0x8001008000021C00`, SBD ring `[0x84200000, 0x84250000)` rejection, bad `bootCmd` rejection)
  - `modem_boot_hdr_classifier_proofs` (all 8 header classes `0..7`)
- **Freestanding AArch64 compile & zero-alloc link test:**
  - `clang --target=aarch64-unknown-none-elf -ffreestanding -nostdinc -I include -DNDEBUG -Werror=implicit-function-declaration`: **0 warnings, 0 errors** (all 6 `silo_modem_boot_*` symbols exported).
  - `ld64.lld -pie -nostdlib --no-dynamic-linker --gc-sections` linked with **ONLY `el2_dma_read32`** (deliberately omitting `lean_alloc_ctor` / `lean_dec_ref`): **`ZERO_ALLOC_LLD_LINK_OK (4.6K)`** — proves **0 `Nat`/`Int`/`String` symbols and 0 runtime heap allocations**.
- **Live host C smoke test (asserts enabled, `-Wl,-dead_strip`, no `initialize_*`):**
  - `CRC32 CANONICAL OK: "123456789" = 0xcbf43926 (aligned & +1/+2/+3 unaligned, 0 unaligned DMA reads)`
  - `TOC[1] BOOT STREAM CRC32 OK: 0x21c00 B across 35 4K blocks (ieee=0x03e08ae6 seed0=0x452da219)`
  - `STAGE1 CAGE & DESC OK: desc=0x8001008000021c00 (pageOff=0x0080 size=0x21c00)`
  - `BOOT HDR CLASSIFIER OK: all 8 classes verified`
