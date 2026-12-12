# Silo EL2 Track A — Tensor G4 (`komodo` / `zumapro`) UFS `READ(10)` & GPT Bring-Up Notes

Companion technical reference for [`SiloUfsRead.lean`](SiloUfsRead.lean).

---

## 1. Verified AOSP Sources (`android-gs-caimito-6.1-android16` & `android14-6.1`)

Every register offset, bitfield, quirk, and descriptor layout in `SiloUfsRead.lean` was verified directly against Google's AOSP kernel trees:

| Source File | Key Verified Facts |
| :--- | :--- |
| `kernel/devices/google/zuma/dts/zuma-ufs.dtsi` | `ufs@13200000` (`reg[0]` HCI `0x200`, `reg[1]` `VS_HCI` `0x13201100` `0x2000`, `reg[2]` UniPro `0x13280000`, `reg[3]` UFSP `0x132A0000`, `reg[4]` PHY `0x13204000`, `reg[5]` CPORT `0x13208000`); **`fixed-prdt-req_list-ocs`**; **`dma-coherent`**; `sysreg_ufs@13020000` (`ufs-iocc` `+0x710`, `mask=0x3`, `val=0x3`). |
| `kernel/devices/google/zuma/dts/zuma-s2mpu.dtsi` | `s2mpu_s0_hsi2@131f0000` (`google,s2mpu-v9`, size `0x10000`, `always-on`), covers HSI2 (UFS + PCIe1). |
| `kernel/google-modules/soc/gs/drivers/soc/google/s2mpu/s2mpu-regs.h` | `S2MPU_CTRL0` at `+0x00`: `ENABLE = BIT(0)`, `INTERRUPT_ENABLE = BIT(1)`, `FAULT_RESP_TYPE = BIT(2)`. `FAULT_STATUS` at `+0x2000`. |
| `kernel/google-modules/soc/gs/drivers/ufs/ufs-vs-regs.h` | `VS_HCI` (`0x13201100`): `+0x00` `HCI_TXPRDT_ENTRY_SIZE` (`PRDT_PREFECT_EN = BIT(31)`, `PRDT_SET_SIZE(x) = x & 0x1F`), `+0x04` `HCI_RXPRDT_ENTRY_SIZE`, `+0x40` `HCI_UTRL_NEXUS_TYPE`, `+0x50` `HCI_SW_RST` (**do not touch**), `+0x118` `HCI_SMU_RD_ABORT_MATCH_INFO`, `+0x50C` `HCI_AH8_STATE` (`IDLE=BIT(0)`, `HIBERNATION=BIT(8)`, `ERROR=BIT(16)`). `UFSP` (`0x132A0000`): `+0x10` `UFSPRSECURITY` (`DESCTYPE(t) = (t & 3) << 19`), `+0x1C` `UFSPVERSION`. |
| `kernel/google-modules/soc/gs/drivers/ufs/ufs-exynos.c` | `fixed-prdt-req_list-ocs` **clears** `UFSHCD_QUIRK_PRDT_BYTE_GRAN`, `UFSHCI_QUIRK_BROKEN_REQ_LIST_CLR`, `UFSHCD_QUIRK_BROKEN_OCS_FATAL_ERROR`, and `UFSHCI_QUIRK_SKIP_RESET_INTR_AGGR`. `exynos_ufs_set_nexus_t_xfer_req()` sets bit `tag` of `HCI_UTRL_NEXUS_TYPE` (`0x13201140`) to **`1`** for SCSI commands (`READ(10)`) and **`0`** for non-SCSI commands (`NOP OUT` / `QUERY`). |
| `kernel/google-modules/soc/gs/drivers/ufs/ufs-exynos-crypto.c` | Defines `HSI2_KDN_CONTROL_MONITOR` at `sysreg_ufs + 0x400` (`0x13020400`: `MKE=BIT(0)`, `DT=BIT(1)`, `RDY=BIT(2)`). Defines 128-byte `struct pixel_ufs_prdt_entry` (`des0..des3` identical to standard 16-byte `ufshcd_sg_entry`, with `CRYPTO_ENABLE = BIT(31)` of `des3`, followed by `iv[2]`, `nonce[4]`, `reserved[20]`). `DESCTYPE=3` (`FMPSECURITY0`) is configured exclusively via EL3 SMC `SMC_CMD_FMP_SECURITY` (`0xC2001810`, `SMU_EMBEDDED=0`, `CFG_DESCTYPE_3=3`) + `SMC_CMD_SMU` (`0xC2001850`, `SMU_INIT=0`). |
| `kernel/google-modules/soc/gs/drivers/ufs/ufs-pixel-fips.c` | Confirms exact Tensor G4 raw UTRD + PRDT + Command UPIU submission: `UTRD.DW0 = (1 << 28) \| (1 << 26)` (crypto off), `DW6 = (rsp_off >> 2) << 16 \| (ALIGNED_UPIU_SIZE >> 2)`, `DW7 = (prdt_off >> 2) << 16 \| 1`, `PRDT.des3 = buffer_len - 1` (`4095 = 0x0FFF`, `CRYPTO_ENABLE=0`), and `READ_10` with Unit Attention (`status=0x02, key=0x06, asc=0x29`) handling. |
| `kernel/common/include/ufs/{ufshci.h,ufs.h}` & `ufshcd.c` | Confirms `ALIGNED_UPIU_SIZE = 512`, `UPIU_CMD_FLAGS_READ = 0x40`, `UPIU_HEADER_DWORD` big-endian byte order, `UTP_CMD_TYPE_UFS_STORAGE = 1` for UFSHCI v2.0+/v3.0 (`VER=0x0300`), and active-low `UTRLCLR` (`~mask = 0xFFFFFFFE` for slot 0). |

---

## 2. Critical Tensor G4 Hardware Findings

1. **ABL Leaves UFS Link Live (`VER=0x0300`, `CAP=0x1383ff1f`, `HCE=0x1`, `HCS=0x10f`):**
   - `DP=1`, `UTRLRDY=1`, `UTMRLRDY=1`, `UCRDY=1`, 64-bit DMA capable (`CAP[24]=1`), 32 UTRL slots (`CAP[4:0]=0x1F`).
   - **Never write `HCE=0` or `HCI_SW_RST` (`0x13201150`)**: doing so tears down M-PHY calibration and forces a full `ufs-cal-snr-zuma` re-init.
   - Instead, `SiloUfsRead.lean` saves ABL's `UTRLBA`/`UTRLBAU`/`UTRLRSR`/`HCI_UTRL_NEXUS_TYPE`, stops `UTRLRSR` (`0`), points `UTRLBA`/`UTRLBAU` to our 8 KiB DMA buffer, starts `UTRLRSR` (`1`), executes slot 0, and cleanly restores ABL's UTRL registers when done.
2. **16-Byte Standard PRDT vs 128-Byte FMP PRDT (`DESCTYPE=0` vs `DESCTYPE=3`):**
   - `UFSPRSECURITY` (`0x132A0010`) is TrustZone-protected (programmed via EL3 `SMC_CMD_FMP_SECURITY`); `silo_ufs_probe_fmp_state` intentionally **does not** read `0x132A0010` directly from NS-EL2 to eliminate any risk of TZPC SError. Instead, it reads NS-verified `VS_HCI` + `sysreg_ufs` (`HSI2_KDN_CONTROL_MONITOR`, `ufs-iocc`) + `s2mpu_s0_hsi2` (`CTRL0`).
   - For a **1-segment unencrypted read (`prd_table_length = 1`)**, the first 16 bytes (`des0..des3`) of `struct pixel_ufs_prdt_entry` (128 B) are **bit-for-bit identical** to standard JEDEC `struct ufshcd_sg_entry` (16 B). By zeroing the entire 128 bytes at `UCD + 0x400` and keeping `CRYPTO_ENABLE` (bit 31 of `des3`) = `0`, **a single-block 4096-byte `READ(10)` works identically regardless of whether ABL left `DESCTYPE=0` or `DESCTYPE=3`!**
   - Because `zuma-ufs.dtsi` enables `fixed-prdt-req_list-ocs`, `UFSHCD_QUIRK_PRDT_BYTE_GRAN` is **off**: `DW6` (`response_upiu_offset`/`length`) and `DW7` (`prd_table_offset`) are in **DWORDs** (`>> 2`), and `DW7[15:0]` (`prd_table_length`) is the **entry count (`1`)**, NOT bytes!
3. **`HCI_UTRL_NEXUS_TYPE` (`0x13201140`):**
   - Exynos UFSHCI requires bit `0` of `0x13201140` to be **`1`** for SCSI commands (`READ(10)`) and **`0`** for device-management commands (`NOP OUT`). `SiloUfsRead.lean` sets this automatically before ringing `UTRLDBR`.
4. **S2MPU (`0x131F0000`) & IOCC (`0x13020710`) + ARM64 Cache Coherency:**
   - `s2mpu_s0_hsi2` `CTRL0` (`0x131F0000`, bit 0 = `ENABLE`): ABL leaves NS S2MPU bypassed (`0`) unless pKVM enabled it. `silo_ufs_probe_fmp_state()` reports `CTRL0[7:0]` in bits `[7:0]` so you can confirm `0x00` before/during DMA.
   - `sysreg_ufs` `ufs-iocc` (`0x13020710`, bits `[1:0] = 0x3`): enables ACE-Lite I/O coherency for UFS DMA.
   - Cache sync strategy (`el2_dma_sync`):
     - `toDevice = 1` (before `UTRLDBR = 1`): **`dc civac`** (clean & invalidate to PoC) + `dsb sy` across the entire 8 KiB DMA buffer. Guarantees both that non-coherent DMA sees fresh descriptors AND that zero dirty CPU cache lines remain in the DMA buffer during the transfer.
     - `toDevice = 0` (after `UTRLDBR` clears): **`dc ivac`** (invalidate from PoC) + `dsb sy` across the 8 KiB DMA buffer. Drops any speculatively prefetched clean L1/L2 lines and works safely with both non-coherent DRAM writes and ACE-Lite coherent PoC/SLC writes!

---

## 3. Exact MMIO Windows Required in `pixel_main.c`

Add these 3 windows to `mmio_window_allowed(uint64_t addr)` in `pixel_main.c` (standard HCI `0x13200000..0x13200FFC` is already present):

```c
    /* ufs@13200000 standard UFSHCI (0x13200000..0x132001FC) + VS_HCI (0x13201100..0x132030FC) */
    if (addr >= 0x13200000ULL && addr <= 0x132030FCULL) return 1;
    /* sysreg_ufs@13020000 (KDN monitor +0x400, ufs-iocc +0x710) */
    if (addr >= 0x13020000ULL && addr <= 0x13020FFCULL) return 1;
    /* s2mpu_s0_hsi2@131f0000 (CTRL0 +0x00) */
    if (addr >= 0x131F0000ULL && addr <= 0x131F0FFCULL) return 1;
```

---

## 4. Exact DMA Buffer Layout & C Glue (`pixel_main.c` + `pixel_boot.S`)

### DMA Layout (`8 KiB` total, 4 KiB-aligned)

| Offset from `dmaPhysBase` | Size | Contents |
| :--- | :--- | :--- |
| `+0x0000` | `32 B` | Slot 0 UTRD (`struct utp_transfer_req_desc`, 1 KiB-aligned; programmed into `UTRLBA`/`UTRLBAU`) |
| `+0x0400` | `512 B` | UCD Command UPIU (`UCD + 0x000`, 128 B-aligned) |
| `+0x0600` | `512 B` | UCD Response UPIU (`UCD + 0x200`; `DW6 = 0x00800080`) |
| `+0x0800` | `128 B` | UCD PRDT Entry 0 (`UCD + 0x400`; `DW7 = 0x01000001`, zero-padded for both 16 B & 128 B FMP) |
| `+0x1000` | `4096 B` | Data Buffer (`4 KiB`-aligned; receives 1 logical block = GPT header at LUN 0 LBA 1) |

### Narrow C DMA Glue for `pixel_main.c`

```c
#define UFS_DMA_BUF_SIZE 0x2000ULL
static uint8_t g_ufs_dma_buf[UFS_DMA_BUF_SIZE] __attribute__((aligned(4096)));

uint32_t el2_dma_read32(uint64_t offset) {
    if ((offset & 3ULL) != 0 || offset + 4ULL > UFS_DMA_BUF_SIZE) return 0;
    uint32_t v = *(volatile uint32_t *)(uintptr_t)((uint64_t)(uintptr_t)g_ufs_dma_buf + offset);
    __asm__ __volatile__("dmb ish" ::: "memory");
    return v;
}

lean_obj_res el2_dma_write32(uint64_t offset, uint32_t val) {
    if ((offset & 3ULL) != 0 || offset + 4ULL > UFS_DMA_BUF_SIZE) return lean_box(0);
    *(volatile uint32_t *)(uintptr_t)((uint64_t)(uintptr_t)g_ufs_dma_buf + offset) = val;
    __asm__ __volatile__("dmb ish" ::: "memory");
    return lean_box(0);
}

lean_obj_res el2_dma_sync(uint64_t toDevice) {
    uint64_t start = (uint64_t)(uintptr_t)g_ufs_dma_buf;
    uint64_t end   = start + UFS_DMA_BUF_SIZE;
    __asm__ __volatile__("dsb sy" ::: "memory");
    if (toDevice) {
        for (uint64_t p = start & ~63ULL; p < end; p += 64ULL) {
            __asm__ __volatile__("dc civac, %0" :: "r"(p) : "memory");
        }
    } else {
        for (uint64_t p = start & ~63ULL; p < end; p += 64ULL) {
            __asm__ __volatile__("dc ivac, %0" :: "r"(p) : "memory");
        }
    }
    __asm__ __volatile__("dsb sy" ::: "memory");
    return lean_box(0);
}
```

### Calling from `pixel_main.c` (Real Pixel Hardware Only — Guard with `!g_hw.is_qemu_virt`)

```c
extern uint64_t silo_ufs_probe_fmp_state(void);
extern uint64_t silo_ufs_nop_ping(uint64_t dmaPhysBase);
extern uint64_t silo_ufs_read_block(uint64_t dmaPhysBase, uint64_t lun, uint64_t lba);
extern uint64_t silo_ufs_read_gpt(uint64_t dmaPhysBase);

if (!g_hw.is_qemu_virt) {
    uint64_t fmp = silo_ufs_probe_fmp_state();
    uint64_t dma_pa = (uint64_t)(uintptr_t)g_ufs_dma_buf;
    uint64_t gpt = silo_ufs_read_gpt(dma_pa);
    con_puts("UFS FMP/S2MPU/IOCC : "); con_puthex(fmp); con_puts("\n");
    if ((gpt >> 32) == 1ULL) {
        con_puts_col(FB_GREEN, "UFS GPT LUN0 LBA1  : EFI PART OK! entries=");
        con_putdec(gpt & 0xFFFFFFFFULL); con_puts("\n");
    } else {
        con_puts_col(FB_AMBER, "UFS GPT READ ERR   : ");
        con_puthex(gpt); con_puts("\n");
    }
}
```

### `build_pixel.sh` Integration

```bash
"$LEAN_SECRET" -c build/SiloUfsRead.c drivers/io/SiloUfsRead.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloUfsRead.o build/SiloUfsRead.c
# Add build/SiloUfsRead.o to the final "$LD" link line
```

---

## 5. Return Value & Diagnostic Decoding Reference

### `silo_ufs_probe_fmp_state()` Byte Map

| Bits | Register | Meaning |
| :--- | :--- | :--- |
| `[7:0]` | `s2mpu_s0_hsi2` `CTRL0` (`0x131F0000`) | `bit 0 = ENABLE` (`0` = bypass/open, `1` = S2MPU active) |
| `[15:8]` | `sysreg_ufs` `ufs-iocc` (`0x13020710`) | `0x03` = hardware IO coherency enabled |
| `[23:16]` | `sysreg_ufs` `HSI2_KDN_CONTROL_MONITOR` (`0x13020400`) | `bit 0 = MKE`, `bit 1 = DT` (`0`=PRDT, `1`=UTRD), `bit 2 = RDY` |
| `[31:24]` | `VS_HCI` `HCI_TXPRDT_ENTRY_SIZE` (`0x13201100`) | `[4:0]` = TX PRDT size log2 (`0x0C` = 4 KiB), `[7]` = `PREFECT_EN` |
| `[39:32]` | `VS_HCI` `HCI_RXPRDT_ENTRY_SIZE` (`0x13201104`) | `[4:0]` = RX PRDT size log2 (`0x0C` = 4 KiB) |
| `[47:40]` | `VS_HCI` `HCI_AH8_STATE` (`0x1320160C`) | `bit 0 = IDLE`, `bit 1 = HIBERN8`, `bit 2 = ERROR` |
| `[55:48]` | `VS_HCI` `HCI_UTRL_NEXUS_TYPE` (`0x13201140`) | Low byte (slot 0..7 SCSI vs devmgmt bitmask) |
| `[63:56]` | `VS_HCI` `HCI_SMU_RD_ABORT_MATCH_INFO` (`0x13201218`) | Non-zero if SMU aborted a read DMA |

### `silo_ufs_read_gpt(dmaPhysBase)` Return Codes

| Top Byte (`[63:56]`) / `[63:32]` | Meaning | Lower Payload Bits |
| :--- | :--- | :--- |
| `ret >> 32 == 1` | **SUCCESS** (`"EFI PART"` verified at LBA 1!) | `[31:0]` = `NumberOfPartitionEntries` (GPT offset `+0x50`) |
| `0xE1` | Misaligned or null `dmaPhysBase` | `[31:0]` = `dmaPhysBase[31:0]` |
| `0xE2` | Controller not ready (`HCE[0]==0` or `DP==0` or `UTRLRDY==0`) | `[47:32]` = `HCE`, `[31:0]` = `HCS` |
| `0xE3` | `UTRLDBR` busy or `UTRLRSR` stop/start timeout | `[47:32]` = `DBR` (or `1`=stop fail, `2`=start fail), `[31:16]` = `IS`, `[15:0]` = `HCS` |
| `0xE4` | `DME_HIBERNATE_EXIT` failed | `[47:32]` = `AH8_STATE`, `[31:16]` = `IS`, `[15:0]` = `HCS` |
| `0xE5` | Timeout waiting for `UTRLDBR[0]` to clear (slot 0 auto-cleared via `UTRLCLR=0xFFFFFFFE`) | `[55:48]` = `SMU_RD_ABORT`, `[47:24]` = `IS[23:0]`, `[23:8]` = `HCS[15:0]`, `[7:0]` = `OCS` |
| `0xE6` | Non-zero UTRD `OCS` on completion | `[55:48]` = `SMU_RD_ABORT`, `[47:24]` = `IS[23:0]`, `[23:8]` = `HCS[15:0]`, `[7:0]` = `OCS` |
| `0xE7` | Response UPIU / SCSI error (after automatic 1x Unit Attention retry) | `[55:48]` = `ASC`, `[47:40]` = `SenseKey`, `[39:32]` = `rspTxn`, `[31:24]` = `rspCode`, `[23:16]` = `scsiStatus`, `[15:8]` = `HCS[7:0]`, `[7:0]` = `OCS` |
| `0xE8` | DMA succeeded, but LBA 1 bytes `[0..7] != "EFI PART"` | `[55:32]` = `sigHi[23:0]`, `[31:0]` = `sigLo` |

---

## 6. Verification Log

- Compiled [`SiloUfsRead.lean`](SiloUfsRead.lean) with `lean -c`: **0 errors** (all 4 `decide` proofs for DMA layout, wire encoding, GPT magic, and MMIO manifest bounds verified at compile time).
- Compiled generated C with freestanding AArch64 `clang --target=aarch64-unknown-none-elf -I include -Wall -Wextra -Werror`: **0 errors, 0 warnings**.
- Symbol audit (`llvm-nm`): **0 `Nat`/`Int` symbols**, **0 heap allocations** in `silo_ufs_probe_fmp_state`, `silo_ufs_nop_ping`, `silo_ufs_read_block`, and `silo_ufs_read_gpt`; only undefined hardware symbols are `el2_hw_read32`, `el2_hw_write32`, `el2_dma_read32`, `el2_dma_write32`, `el2_dma_sync`.
