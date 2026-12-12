# SiloExt4 — Read-Only Pure-Lean `ext4` Reader Notes (Pixel 9 Pro XL `vendor_a`)

**Files owned by Track W5 / WF-B / LP-1:**
- `drivers/io/SiloExt4.lean`
- `drivers/io/EXT4_NOTES.md`

**Safety guarantee:** **100% READ-ONLY.** `SiloExt4.lean` imports ONLY `el2_dma_read32` — it never writes to UFS or MMIO.

---

## 1. Root-Cause Diagnosis: Why `fw_bcmdhd.bin_4390_b1` Streamed `0x239000` / `0x2667ef` B (`#76`)

Inspecting `pixel_main.c:ext4_stream_file_to_tcm` (lines 1425–1479) revealed **three bugs** that explain the exact 186 KiB (`0x2d7ef` B ≈ 46 blocks) discrepancy on Pixel 9 Pro XL's `vendor_a`:

1. **Ignored `ee_block` logical offset on sparse `ext4` holes (PRIMARY BUG):**
   Android `e2fsdroid`/`make_ext4fs` builds `vendor_a` with sparse-block deduplication: all-zero 4 KiB pages (e.g. `.bss` / alignment padding inside `fw_bcmdhd.bin_4390_b1`) have **no extent entry**, so `ee_block` jumps forward across the hole.
   `ext4_stream_file_to_tcm` wrote blocks sequentially to `tcm_base_off + written` instead of **`tcm_base_off + (ee_block + b) * 4096`**:
   - Every extent after the first sparse hole was shifted backward to the **wrong TCM address** (corrupting the loaded firmware!).
   - All ~46 sparse zero blocks (186 KiB) were never zero-filled, so `written` stopped at `569 * 4096 = 0x239000` instead of `0x2667ef`!
2. **Unwritten extents (`raw ee_len > 0x8000`):**
   Per Linux `fs/ext4/ext4_extents.h`, `ee_len` values `32769..65535` mark preallocated **unwritten (zero-filled)** extents of length `ee_len - 0x8000`. `SiloExt4.lean` now preserves this in **bit 63** (`silo_ext4_extent_is_unwritten(ext)`), 100% backward-compatible with callers masking `(ext >> 48) & 0x7FFF`.
3. **No `eh_depth == 2` support:**
   `ext4_stream_file_to_tcm` only handled `depth == 0` and `depth == 1`. Adding a separate `g_ext4_idx[340]` table handles `depth == 0, 1, 2` without clobbering `g_ext4_leaves[340]`.

---

## 2. Exported C API (17 Exports, 0 New C Externs, 0 `lean.h` Changes, 0 Heap Allocs)

No `initialize_*()` call is required (all constants are `abbrev`-inlined). Pass `dmaOff = 0x1000ULL` (`SiloUfsRead.dmaDataOff`).

```c
/* Superblock (block 0, +1024) & Group Descriptor Table (block 1+)
 * parse_super returns: (1ULL<<63) | (descSize<<48) | (inodeSize<<32) | inodesPerGroup, or 0 */
extern uint64_t silo_ext4_parse_super(uint64_t dmaOff);
extern uint64_t silo_ext4_gdt_inode_table(uint64_t dmaOff, uint32_t groupIdx, uint32_t descSize);

/* Inode summary & extent tree (eh_magic == 0xF30A, depths 0 / 1 / 2)
 * inode_info returns: (isDir<<63) | (ehDepth<<56) | (ehEntries<<48) | (sizeLo & 0xFFFFFFFF)
 *   (ehDepth == 0x7F if eh_magic != 0xF30A)
 * inode_extent / extent_block_entry returns:
 *   (isUnwritten<<63) | ((eeLen & 0x7FFF)<<48) | ((eeBlock & 0xFFFF)<<32) | eeStartLo
 *   (when ehDepth > 0: isUnwritten=0, eeLen=1, eeStartLo=ei_leaf_lo child extent block) */
extern uint64_t silo_ext4_inode_info(uint64_t dmaOff, uint32_t inoOffsetBytes);
extern uint64_t silo_ext4_inode_extent(uint64_t dmaOff, uint32_t inoOffsetBytes, uint32_t extIdx);
extern uint64_t silo_ext4_extent_block_header(uint64_t dmaOff);
extern uint64_t silo_ext4_extent_block_entry(uint64_t dmaOff, uint32_t extIdx);

/* Track WF-B Extent Unpackers & Firmware Header Classifier */
extern uint32_t silo_ext4_extent_unpack_len(uint64_t ext);           /* block count 0..32767 */
extern uint32_t silo_ext4_extent_unpack_lblock(uint64_t ext);        /* logical file block ee_block */
extern uint32_t silo_ext4_extent_unpack_pblock(uint64_t ext);        /* physical block / ei_leaf_lo */
extern uint32_t silo_ext4_extent_is_unwritten(uint64_t ext);         /* 1 iff unwritten -> zero-fill */
extern uint64_t silo_ext4_extent_byte_offset(uint64_t ext, uint32_t blockInExtent); /* (lblock+b)*4096 */
extern uint32_t silo_ext4_extent_block_is_leaf(uint64_t hdr);        /* 1 iff valid & eh_depth==0 */
extern uint32_t silo_ext4_check_fw_magic(uint32_t w0, uint32_t w1, uint32_t w2, uint32_t w3);
  /* 1=ARM_VEC (0xEAxxxxxx/0xE59FFxxx), 2=ELF, 3=BCM HDR0/TRX0, 4=LZ4/gzip, 5=SIGNED, 0=UNKNOWN */

/* Directory lookup, generic listing & 4-byte pattern scan (4 KiB DMA block)
 * dir_find_tag nameTags:
 *   1="firmware", 2="etc", 3="wifi", 4="bcmdhd.cal", 5="fw_bcmdhd.bin",
 *   6="bcmdhd_clm.blob", 7="nvram.txt", 8="clm_blob", 9="lib", 10="modules",
 *   11="fw_bcmdhd.bin_4390_b1", 12="bcmdhd_clm.blob_4390_b1", 13="bcmdhd.cal_4390_b1",
 *   14="fw_bcmdhd_mfg.bin_4390_b1",
 *   Track LP-1 camera path tags:
 *   15="camera", 16="lib64", 17="bin", 18="sensors", 19="tuning",
 *   20="boitata", 21="taotie", 22="gnk", 23="imx858", 24="hw"
 *
 * dir_entry_at returns (skipping deleted inode==0 entries):
 *   (1ULL<<63) | ((fileType & 0x7F)<<56) | ((nameLen & 0xFF)<<48) |
 *   ((nameByteOff & 0xFFFF)<<32) | inodeNum, or 0 if entryIdx out of range.
 *   Note: nameByteOff is relative to dmaOff (read name bytes at dmaOff + nameByteOff).
 *
 * find_bytes4 scans a 4 KiB block starting at byte offset startOff (0..4092) at ANY
 *   byte alignment (+0/+1/+2/+3) for 4-byte LE pattern pat4:
 *   returns (1ULL<<63) | matchByteOffset, or 0 if not found. */
extern uint64_t silo_ext4_dir_find_tag(uint64_t dmaOff, uint32_t nameTag);
extern uint64_t silo_ext4_dir_find_prefix(uint64_t dmaOff, uint32_t pfx4, uint32_t skipMatches);
extern uint64_t silo_ext4_dir_entry_at(uint64_t dmaOff, uint32_t entryIdx);
extern uint64_t silo_ext4_find_bytes4(uint64_t dmaOff, uint32_t pat4, uint32_t startOff);
```

---

## 3. Drop-In Byte-Exact `ext4_stream_file_to_tcm` Fix for `@integrator` (`pixel_main.c`)

Replaces `ext4_stream_file_to_tcm` in `pixel_main.c` to handle **`eh_depth == 0, 1, 2`**, **sparse holes**, **unwritten extents**, **trailing sparse zeros**, and **firmware header magic telemetry**:

```c
static uint64_t g_ext4_idx[340];
static uint64_t g_ext4_leaves[340];

typedef struct {
    uint32_t cursor;
    uint32_t data_bytes;
    uint32_t zero_bytes;
    uint32_t read_errs;
    uint32_t hdr[4];
} ext4_stream_info_t;

static void ext4_tcm_zero_range(uint32_t tcm_base_off, uint32_t from, uint32_t to) {
    uint32_t a_from = from & ~3u;
    uint32_t a_to   = (to + 3u) & ~3u;
    for (uint32_t off = a_from; off < a_to; off += 4u)
        (void)silo_wifi_bcm_tcm_write32(tcm_base_off + off, 0u);
}

static int ext4_stream_leaf_extent(const ext4_ctx_t *fs, uint64_t ufs_dma_phys,
                                   uint64_t ext, uint32_t fsz, uint32_t tcm_base_off,
                                   ext4_stream_info_t *st) {
    uint32_t elen = silo_ext4_extent_unpack_len(ext);
    uint32_t pblk = silo_ext4_extent_unpack_pblock(ext);
    uint32_t unwr = silo_ext4_extent_is_unwritten(ext);
    uint64_t start_off = silo_ext4_extent_byte_offset(ext, 0u);
    if (start_off >= fsz) return 1;

    /* Zero-fill any sparse hole preceding this extent */
    if ((uint32_t)start_off > st->cursor) {
        uint32_t hole_end = ((uint32_t)start_off < fsz) ? (uint32_t)start_off : fsz;
        ext4_tcm_zero_range(tcm_base_off, st->cursor, hole_end);
        st->zero_bytes += (hole_end - st->cursor);
        st->cursor = hole_end;
    }

    for (uint32_t b = 0u; b < elen; b++) {
        uint64_t boff64 = silo_ext4_extent_byte_offset(ext, b);
        if (boff64 >= fsz) break;
        uint32_t boff  = (uint32_t)boff64;
        uint32_t chunk = (fsz - boff < 4096u) ? (fsz - boff) : 4096u;
        uint32_t words = (chunk + 3u) >> 2;
        if (unwr != 0u) {
            ext4_tcm_zero_range(tcm_base_off, boff, boff + chunk);
            st->zero_bytes += chunk;
        } else {
            if (!ext4_read_blk(fs, ufs_dma_phys, (uint64_t)pblk + b)) {
                st->read_errs++;
                return 0;
            }
            for (uint32_t w = 0u; w < words; w++) {
                uint32_t v = el2_dma_read32(0x1000ULL + (uint64_t)w * 4ULL);
                if (boff == 0u && w < 4u) st->hdr[w] = v;
                (void)silo_wifi_bcm_tcm_write32(tcm_base_off + boff + w * 4u, v);
            }
            st->data_bytes += chunk;
        }
        if (boff + chunk > st->cursor) st->cursor = boff + chunk;
    }
    return 1;
}

static int ext4_stream_leaf_block(const ext4_ctx_t *fs, uint64_t ufs_dma_phys,
                                  uint32_t leaf_blk, uint32_t fsz, uint32_t tcm_base_off,
                                  ext4_stream_info_t *st) {
    if (!ext4_read_blk(fs, ufs_dma_phys, leaf_blk)) { st->read_errs++; return 0; }
    uint64_t eh = silo_ext4_extent_block_header(0x1000ULL);
    if (!silo_ext4_extent_block_is_leaf(eh)) return 0;
    uint32_t le_cnt = (uint32_t)(eh & 0xFFFFu);
    if (le_cnt > 340u) le_cnt = 340u;
    for (uint32_t j = 0u; j < le_cnt; j++)
        g_ext4_leaves[j] = silo_ext4_extent_block_entry(0x1000ULL, j);
    for (uint32_t j = 0u; j < le_cnt; j++) {
        if (!ext4_stream_leaf_extent(fs, ufs_dma_phys, g_ext4_leaves[j], fsz, tcm_base_off, st))
            return 0;
    }
    return 1;
}

static uint32_t ext4_stream_file_to_tcm(const ext4_ctx_t *fs, uint64_t ufs_dma_phys,
                                        uint32_t ino, uint32_t max_bytes, uint32_t tcm_base_off,
                                        ext4_stream_info_t *out_st) {
    ext4_stream_info_t st = {0};
    uint32_t ino_off = 0u;
    if (!fs->valid || !ext4_load_inode(fs, ufs_dma_phys, ino, &ino_off)) return 0u;
    uint64_t info  = silo_ext4_inode_info(0x1000ULL, ino_off);
    uint32_t depth = (uint32_t)((info >> 56) & 0x7Fu);
    uint32_t nent  = (uint32_t)((info >> 48) & 0xFFu);
    uint32_t fsz   = (uint32_t)(info & 0xFFFFFFFFULL);
    if (fsz > max_bytes) fsz = max_bytes;
    if (nent == 0u || fsz == 0u) return 0u;

    uint64_t top_exts[4];
    if (nent > 4u) nent = 4u;
    for (uint32_t i = 0u; i < nent; i++)
        top_exts[i] = silo_ext4_inode_extent(0x1000ULL, ino_off, i);

    if (depth == 0u) {
        for (uint32_t i = 0u; i < nent; i++) {
            if (!ext4_stream_leaf_extent(fs, ufs_dma_phys, top_exts[i], fsz, tcm_base_off, &st))
                break;
        }
    } else if (depth == 1u) {
        for (uint32_t i = 0u; i < nent; i++) {
            uint32_t leaf_blk = silo_ext4_extent_unpack_pblock(top_exts[i]);
            if (!ext4_stream_leaf_block(fs, ufs_dma_phys, leaf_blk, fsz, tcm_base_off, &st))
                break;
        }
    } else if (depth == 2u) {
        for (uint32_t i = 0u; i < nent; i++) {
            uint32_t idx_blk = silo_ext4_extent_unpack_pblock(top_exts[i]);
            if (!ext4_read_blk(fs, ufs_dma_phys, idx_blk)) { st.read_errs++; break; }
            uint64_t ih = silo_ext4_extent_block_header(0x1000ULL);
            if (!(ih >> 63) || ((ih >> 32) & 0xFFFFu) != 1u) break;
            uint32_t icnt = (uint32_t)(ih & 0xFFFFu);
            if (icnt > 340u) icnt = 340u;
            for (uint32_t k = 0u; k < icnt; k++)
                g_ext4_idx[k] = silo_ext4_extent_block_entry(0x1000ULL, k);
            for (uint32_t k = 0u; k < icnt; k++) {
                uint32_t leaf_blk = silo_ext4_extent_unpack_pblock(g_ext4_idx[k]);
                if (!ext4_stream_leaf_block(fs, ufs_dma_phys, leaf_blk, fsz, tcm_base_off, &st))
                    goto done;
            }
        }
    }
done:
    /* Zero-fill any trailing sparse hole up to exact fsz */
    if (st.read_errs == 0u && st.cursor < fsz) {
        ext4_tcm_zero_range(tcm_base_off, st.cursor, fsz);
        st.zero_bytes += (fsz - st.cursor);
        st.cursor = fsz;
    }
    if (out_st) *out_st = st;
    return st.cursor;
}
```

And log the exact firmware header right after streaming:
```c
uint32_t fw_mag = silo_ext4_check_fw_magic(fw_st.hdr[0], fw_st.hdr[1], fw_st.hdr[2], fw_st.hdr[3]);
/* Print fw_st.cursor, fw_st.data_bytes, fw_st.zero_bytes, fw_st.read_errs,
 *       fw_st.hdr[0..3], and fw_mag (1=ARM_VEC, 2=ELF, 3=BCM_TRX, 4=LZ4/GZ, 5=SIGNED, 0=UNK)! */
```

---

## 4. Track LP-1: `vendor_a` Camera Directory Browser & Sensor Table Scanner (`@integrator`)

To locate the factory Pixel 9 Pro XL Rear 50 MP Samsung `S5KGNK (0x08EF)` / `boitata` and Front 42 MP Sony `IMX858 (0x0858)` / `taotie` sensor register init tables in `vendor_a` (mounted read-only at LBA `0xe85e6`):

1. **Resolve candidate camera directories** from root inode `2` using `silo_ext4_dir_find_tag` (walking all extents/blocks of each directory):
   - `/etc/camera` (tags `2 -> 15`), `/etc/camera/sensors` (`2 -> 15 -> 18`), `/etc/camera/tuning` (`2 -> 15 -> 19`)
   - `/lib64/camera` (`16 -> 15`), `/lib64/hw` (`16 -> 24`), `/lib/camera` (`9 -> 15`), `/firmware` (`1`), `/bin` (`17`)
   - Subdirs matching `boitata` (`20`), `taotie` (`21`), `gnk` (`22`), `imx858` (`23`)
2. **Enumerate any directory block cleanly** with `silo_ext4_dir_entry_at(0x1000ULL, idx)` (skips deleted `inode == 0` entries; extract exact ASCII name directly from `0x1000ULL + nameByteOff`):
3. **Scan candidate `.so` / `.bin` / `.dat` / `.xml` file blocks** with `silo_ext4_find_bytes4(0x1000ULL, pat4, startOff)` for sensor signatures at any byte alignment:
   - Samsung S5KGNK indirect write pair `0x6028` / `0x6F12` -> LE `0x6F126028u` (or BE `0x126F2860u`)
   - Sony IMX858 mode/output-size reg `0x034C` -> LE `0x0000034Cu` / `0x0100034Cu`, or ASCII `"boit"` (`0x74696F62u`), `"taot"` (`0x746F6174u`), `"gnk"` / `"858"` (`0x38353878u`)

```c
/* Read a single byte from the 4 KiB UFS DMA block at dmaOff + rel */
static inline uint8_t ext4_dma_byte(uint64_t dmaOff, uint32_t rel) {
    uint32_t w = el2_dma_read32(dmaOff + (uint64_t)(rel & ~3u));
    return (uint8_t)((w >> ((rel & 3u) * 8u)) & 0xFFu);
}

/* List up to max_entries entries in a loaded 4 KiB directory block at 0x1000ULL */
static uint32_t ext4_list_dir_block(uint32_t max_entries) {
    uint32_t shown = 0u;
    for (uint32_t idx = 0u; idx < max_entries; idx++) {
        uint64_t e = silo_ext4_dir_entry_at(0x1000ULL, idx);
        if ((e >> 63) == 0ULL) break;
        uint32_t ino  = (uint32_t)(e & 0xFFFFFFFFULL);
        uint32_t noff = (uint32_t)((e >> 32) & 0xFFFFu);
        uint32_t nlen = (uint32_t)((e >> 48) & 0xFFu);
        uint32_t ft   = (uint32_t)((e >> 56) & 0x7Fu);
        char name[65];
        uint32_t k = (nlen < 64u) ? nlen : 64u;
        for (uint32_t i = 0u; i < k; i++) name[i] = (char)ext4_dma_byte(0x1000ULL, noff + i);
        name[k] = '\0';
        /* Log: [ft=2=dir,1=reg] ino, name (plus inode size if ft==1) */
        (void)ino; (void)ft; (void)name;
        shown++;
    }
    return shown;
}

/* Scan a loaded 4 KiB file block for all occurrences of a 4-byte LE signature */
static uint32_t ext4_scan_block_pat4(uint32_t pat4, uint32_t *out_offs, uint32_t max_hits) {
    uint32_t hits = 0u, pos = 0u;
    while (hits < max_hits && pos <= 4092u) {
        uint64_t r = silo_ext4_find_bytes4(0x1000ULL, pat4, pos);
        if ((r >> 63) == 0ULL) break;
        uint32_t m = (uint32_t)(r & 0xFFFFu);
        out_offs[hits++] = m;
        pos = m + 1u;
    }
    return hits;
}
```

---

## 5. Verification Summary

- **Compiler:** `lean -c` (`lean4-secret-handles`) -> **0 warnings, 0 errors**, all **6** kernel-checked `decide` proof bundles verified:
  - `ext4_superblock_parse_proofs`
  - `ext4_gdt_offset_proofs`
  - `ext4_inode_and_extent_proofs` (including depth 0/1/2 + unwritten bit 63!)
  - `ext4_sparse_and_fw_magic_proofs` (unpackers, `extentByteOffset`, `extentBlockIsLeaf`, `checkFwMagic`)
  - `ext4_dir_entry_and_prefix_proofs`
  - `ext4_camera_tags_dir_at_and_find_bytes4_proofs` (tags `15..24`, `packDirEntryAt`, `matchWindow4` at `+0/+1/+2/+3` + boundary `4092`)
- **Freestanding AArch64 compile & zero-alloc link test:**
  - `clang --target=aarch64-unknown-none-elf -I include -DNDEBUG -Werror=implicit-function-declaration`: **0 warnings, 0 errors** (all 17 `silo_ext4_*` symbols exported).
  - `ld64.lld -pie -nostdlib --gc-sections` linked with **ONLY `el2_dma_read32`** (deliberately omitting `lean_alloc_ctor` / `lean_dec_ref`): **`ZERO_ALLOC_LLD_LINK_OK (7.7K)`** — proves **0 `Nat`/`Int`/`String` symbols and 0 runtime heap allocations**.
- **Live host C smoke tests (asserts enabled, `-Wl,-dead_strip`, no `initialize_*`):**
  - **WF-B synthetic `2,516,975 B` (`0x2667ef`) firmware image:**
    - `DEPTH-1 MULTI-INDEX + SPARSE OK: 2516975/2516975 B (data=0x2387ef zero=0x2e000 hdr0=0xea000018 magic=1)`
    - `DEPTH-2 + SPARSE + UNWRITTEN OK: 2516975/2516975 B (100% byte-exact match!)`
    - `FW MAGIC CLASSIFIER OK`
  - **LP-1 camera browser & 4-byte pattern scanner:**
    - `CAMERA TAGS 15..24 & dir_entry_at OK: all 10 entries matched (deleted entry skipped)`
    - `find_bytes4 OK: Samsung 0x6F126028 @ 0x040/0x121/0x242/0x363, Sony 0x034C0100 @ 4092`
