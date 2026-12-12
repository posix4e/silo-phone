# SiloModemToc — Pure-Lean Read-Only UFS `modem_a` & Samsung TOC Scanner Notes

**Files owned by Track M3-B:**
- `drivers/modem/SiloModemToc.lean`
- `drivers/modem/MODEM_TOC_NOTES.md`

**Safety guarantee:** **100% READ-ONLY.** `SiloModemToc.lean` imports ONLY `el2_dma_read32` — it cannot issue any MMIO write or UFS write command.

---

## 1. Samsung Exynos 5400 `modem.img` (`modem_a`) TOC Format

Samsung Shannon/Exynos baseband partitions (`modem_a` / `modem_b` on Google Pixel 9 Pro XL / `komodo` UFS 4.0) begin at LBA 0 (byte offset 0) with a 512-byte Table of Contents containing up to `MAX_TOC_INDEX = 16` packed 32-byte `toc_element` entries (all little-endian, 4-byte aligned):

| Offset | Size | Field | Description |
|---|---|---|---|
| `+0` | 12 B | `char name[12]` | NUL-padded ASCII (`"TOC"`, `"BOOT"`, `"MAIN"`, `"VSS"`, `"NV"`, `"OFFSET"`, `"BOOT_2"`, `"MAIN_2"`, `"SIGN"`, `"HASH"`, ...) |
| `+12` | 4 B | `uint32_t b_offset` | Byte offset of section inside `modem_a` partition (`LBA = modem_a_first_lba + (b_offset >> 12)`) |
| `+16` | 4 B | `uint32_t m_offset` | Target CP RAM / SHMEM load offset |
| `+20` | 4 B | `uint32_t size` | Section size in bytes |
| `+24` | 4 B | `uint32_t crc` | Section CRC-32 / checksum |
| `+28` | 4 B | `uint32_t toc_count` | Entry 0: total TOC entry count (`2..16`); entries `1..N-1`: entry index / flags |

---

## 2. Exported C API (9 Exports, 0 New C Externs, 0 `lean.h` Changes, 0 Heap Allocs)

No `initialize_*()` call is required (all constants are `abbrev`-inlined). Pass `dmaOff = 0x1000ULL` (`SiloUfsRead.dmaDataOff`).

```c
/* UEFI GPT scanner for baseband/boot partitions
 * targetTag: 0="modem_a", 1="modem_b", 2="modem_userdata", 3="efs", 4="efs_backup", 5="abl_a"
 * returns: (1ULL<<63) | (entryIdx<<56) | (firstLba & 0x00FFFFFFFFFFFFFFULL), or 0 */
extern uint64_t silo_modem_gpt_find_modem(uint64_t dmaOff, uint32_t numEntries, uint32_t targetTag);
extern uint64_t silo_modem_gpt_entry_last_lba(uint64_t dmaOff, uint32_t entryIdx);

/* Samsung modem.img TOC validator & section locator (LBA 0 of modem_a)
 * validate returns: (1ULL<<63) | (tocCount<<48) | (toc0Size & 0xFFFFFFFFULL), or 0
 * find_section secTag: 0="BOOT", 1="MAIN", 2="VSS", 3="NV", 4="OFFSET",
 *                      5="BOOT_2", 6="MAIN_2", 7="SIGN"/"HASH"
 * find_section returns: (1ULL<<63) | (entryIdx<<56) | ((size>>12)<<32) | (bOffset>>12), or 0 */
extern uint64_t silo_modem_toc_validate(uint64_t dmaOff);
extern uint64_t silo_modem_toc_find_section(uint64_t dmaOff, uint32_t secTag);

/* Exact byte-level & name accessors for any TOC entryIdx (0..15) */
extern uint64_t silo_modem_toc_entry_boff(uint64_t dmaOff, uint32_t entryIdx);
extern uint64_t silo_modem_toc_entry_m_offset(uint64_t dmaOff, uint32_t entryIdx);
extern uint64_t silo_modem_toc_entry_size(uint64_t dmaOff, uint32_t entryIdx);
extern uint32_t silo_modem_toc_entry_crc(uint64_t dmaOff, uint32_t entryIdx);
extern uint32_t silo_modem_toc_entry_name_word(uint64_t dmaOff, uint32_t entryIdx, uint32_t wordIdx);
```

---

## 3. Drop-In Integration Guide for `@integrator`

### A. `build_pixel.sh`
```bash
"$LEAN_UNIFIED" -c build/SiloModemToc.c drivers/modem/SiloModemToc.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloModemToc.o build/SiloModemToc.c
# Append build/SiloModemToc.o to the "$LD" link command.
```

### B. Read-Only Live Pixel 9 Pro XL `modem_a` TOC Probe (`pixel_main.c`)

Safe to call right after UFS link-up (100% read-only; also feeds `SMD1 MD_CMD_TOC_INFO` for `modem_ctl.py --toc`!):

```c
static void probe_ufs_modem_toc(uint64_t ufs_dma_phys) {
    uint32_t modem_lun = 0u;
    uint64_t modem_a_lba = 0ULL, modem_a_last = 0ULL, modem_b_lba = 0ULL;

    /* 1. Read-only scan of LUN 0..5 GPTs (LBA 1 header + up to 4 entry blocks) */
    for (uint32_t lun = 0u; lun < 6u; lun++) {
        if ((silo_ufs_read_block(ufs_dma_phys, lun, 1ULL) >> 32) != 1ULL) continue;
        if (el2_dma_read32(0x1000ULL) != 0x20494645u ||
            el2_dma_read32(0x1004ULL) != 0x54524150u) continue; /* "EFI PART" */
        uint32_t num_ent = el2_dma_read32(0x1050ULL);
        uint32_t blk_cnt = (num_ent + 31u) / 32u;
        if (blk_cnt > 4u) blk_cnt = 4u;
        for (uint32_t b = 0u; b < blk_cnt; b++) {
            if ((silo_ufs_read_block(ufs_dma_phys, lun, 2ULL + b) >> 32) != 1ULL) break;
            uint32_t rem = (num_ent > b * 32u) ? (num_ent - b * 32u) : 0u;
            if (!modem_a_lba) {
                uint64_t f = silo_modem_gpt_find_modem(0x1000ULL, rem, 0u); /* "modem_a" */
                if (f >> 63) {
                    modem_lun    = lun;
                    modem_a_lba  = f & 0x00FFFFFFFFFFFFFFULL;
                    modem_a_last = silo_modem_gpt_entry_last_lba(0x1000ULL, (uint32_t)((f >> 56) & 0x7Fu));
                }
            }
            if (!modem_b_lba) {
                uint64_t f = silo_modem_gpt_find_modem(0x1000ULL, rem, 1u); /* "modem_b" */
                if (f >> 63) modem_b_lba = f & 0x00FFFFFFFFFFFFFFULL;
            }
        }
    }

    con_puts("UFS Modem GPT      : modem_a=LUN"); con_putdec(modem_lun);
    con_puts("@0x"); con_puthex64(modem_a_lba);
    con_puts("..0x"); con_puthex64(modem_a_last);
    con_puts(" modem_b=0x"); con_puthex64(modem_b_lba);
    con_puts("\n");
    if (!modem_a_lba) return;

    /* 2. Read LBA 0 of modem_a and parse Samsung 32-byte TOC entries */
    if ((silo_ufs_read_block(ufs_dma_phys, modem_lun, modem_a_lba) >> 32) != 1ULL) return;
    uint64_t tv = silo_modem_toc_validate(0x1000ULL);
    if (!(tv >> 63)) {
        con_puts("UFS modem_a TOC    : NOT FOUND (w0=0x");
        con_puthex(el2_dma_read32(0x1000ULL)); con_puts(")\n");
        return;
    }
    uint32_t cnt = (uint32_t)((tv >> 48) & 0x7FFFu);
    if (cnt > 16u) cnt = 16u;
    con_puts("UFS modem_a TOC    : VALID entries="); con_putdec(cnt);
    con_puts(" toc0Size=0x"); con_puthex((uint32_t)(tv & 0xFFFFFFFFULL));
    con_puts("\n");

    for (uint32_t i = 0u; i < cnt; i++) {
        uint32_t nw[3] = {
            silo_modem_toc_entry_name_word(0x1000ULL, i, 0u),
            silo_modem_toc_entry_name_word(0x1000ULL, i, 1u),
            silo_modem_toc_entry_name_word(0x1000ULL, i, 2u),
        };
        const char *nm = (const char *)nw;
        con_puts("  TOC["); con_putdec(i); con_puts("] ");
        for (uint32_t c = 0u; c < 12u && nm[c] >= 32 && nm[c] <= 126; c++) con_putc(nm[c]);
        con_puts(" boff=0x"); con_puthex((uint32_t)silo_modem_toc_entry_boff(0x1000ULL, i));
        con_puts(" moff=0x"); con_puthex((uint32_t)silo_modem_toc_entry_m_offset(0x1000ULL, i));
        con_puts(" sz=0x");   con_puthex((uint32_t)silo_modem_toc_entry_size(0x1000ULL, i));
        con_puts(" crc=0x");  con_puthex(silo_modem_toc_entry_crc(0x1000ULL, i));
        con_puts("\n");
    }
}
```

---

## 4. Verification Summary

- **Compiler:** `lean -c` (`lean4-secret-handles`) -> **0 warnings, 0 errors**, all 3 kernel-checked `decide` proof bundles verified:
  - `modem_gpt_utf16le_proofs`
  - `modem_toc_layout_and_validate_proofs`
  - `modem_toc_section_matching_proofs`
- **Freestanding AArch64 compile & zero-alloc link test:**
  - `clang --target=aarch64-unknown-none-elf -I include -DNDEBUG -Werror=implicit-function-declaration`: **0 warnings, 0 errors**.
  - `ld64.lld -pie -nostdlib --gc-sections` linked with **ONLY `el2_dma_read32`** (deliberately omitting `lean_alloc_ctor` / `lean_dec_ref`): **`ZERO_ALLOC_LLD_LINK_OK (5.1K)`** — proves **0 `Nat`/`Int`/`String` symbols and 0 runtime heap allocations**.
- **Live host C smoke test (asserts enabled, no `initialize_*`):**
  - `MODEM GPT OK: modem_a=0x20000..0x29fff modem_b=0x2a000 efs=0x9186 efs_backup=0xa186`
  - `SAMSUNG MODEM TOC OK: entries=9 BOOT(idx=1 boff=0x1000 sz=0x20000) MAIN(idx=3 moff=0x40000000 sz=0x4800000) VSS/NV/BOOT_2/MAIN_2/SIGN OK`
