# Silo EL2 Track W2 — `S2MPU_HSI2` Shared UFS 4.0 + Wi-Fi 7 `BCM4390` Hardware DMA Sandbox

Pure Lean 4 (zero Linux, zero `Nat`/`Int`/`String` runtime symbols, zero heap allocations, zero new C externs, zero changes to `include/lean/lean.h`) hardware Stage-2 DMA firewall driver for **`s2mpu_s0_hsi2@0x131F0000`** (`google,s2mpu-v9`, `always-on;`, `VER=0x90000000`, `CTX=8`) on **Google Pixel 9 Pro XL (`komodo` / Tensor G4 / `zumapro`)**.

Verified verbatim against AOSP `android-gs-caimito-6.1-android16`:
- `kernel/devices/google/zuma/dts/zuma-s2mpu.dtsi:92-97` (`s2mpu_s0_hsi2@131f0000`, `always-on;`, `reg = <0x0 0x131f0000 0x10000>`)
- `kernel/devices/google/zumapro/dts/zumapro-pcie.dtsi:126-137` (`sysmmu_hsi2@131C0000`, `pcie-vid-num = <1>`, `status = "disabled"`)
- `kernel/devices/google/zumapro/dts/zumapro-board-pcie.dtsi:32-44` (`pcie_1` BCM4390 Wi-Fi 7, `use-sysmmu = "false"`)
- `kernel/google-modules/soc/gs/drivers/soc/google/pkvm-s2mpu/common/{kvm_s2mpu.h,hyp/s2mpu.c,hyp/io-mpt-s2mpu.c}`

---

## 1. Verified AOSP `s2mpu_s0_hsi2@0x131F0000` VID / Context Architecture

| Property | Value on Tensor G4 (`zumapro` / `komodo`) | Implication for Silo EL2 |
|---|---|---|
| Physical Base & Size | `0x131F0000 .. 0x131FFFFC` (64 KiB) | **ALREADY in `mmio_window_allowed()`!** |
| Power Domain | `always-on;` (`zuma-s2mpu.dtsi:96`) | 100% SError-safe to probe at boot (`VER=0x90000000`, `CTX=8` already live-verified!) |
| Shared DMA Initiators | `ufs@13200000` (UFS 4.0) + `pcie_1@13120000` (`BCM4390` Wi-Fi 7) | Both share `BLK_HSI2` AXI port through `s2mpu_s0_hsi2`! |
| Stage-1 SysMMU (`sysmmu_hsi2@131C0000`) | `status = "disabled"`, `use-sysmmu = "false"` (`zumapro-board-pcie.dtsi:39`) | `BCM4390` issues direct physical DMA (Stage-2 S2MPU is our hardware firewall!) |
| VID / Context Slots | `NUM_CONTEXT = 8` (`VID 0..7`); `pcie-vid-num = <1>` in `sysmmu_hsi2`, default SSMT = `VID 0` | Without EL3/SSMT remapping, both UFS and PCIe1 share `VID 0` (reset default) at boot — locking all VIDs to Wi-Fi-only would fault UFS! |

### Two Supported Sandbox Modes (`enable` parameter)
- **`enable = 0` (Safe Bypass):** Writes `REG_NS_V9_CTRL_PROT_EN_PER_VID_CLR = 0xFF` (`0x131F0054`) to restore ABL bypass state (100% compatible with legacy `.bss` UFS DMA).
- **`enable = 1` (Default — Shared-VID Least-Privilege Union Cage):** Programs ALL 8 VIDs (`0..7`) with an 8 KiB 64 KiB-granularity SMPT allowlist granting `MPT_PROT_RW (3)` **ONLY** to:
  - `[wifiDmaBase, wifiDmaBase + wifiDmaSize)` (e.g. dedicated 2 MiB Wi-Fi 7 MsgBuf ring at **`0x90200000 .. 0x90400000`**), **UNION**
  - `[ufsDmaBase, ufsDmaBase + ufsDmaSize)` (optional 64 KiB-aligned UFS DMA buffer, e.g. **`0x90400000 .. 0x90410000`**, or `0, 0` after boot UFS reads finish!).
  - Every other page in all 64 GiB — including **EL2/Vault RAM `0x80000000..0x82000000`**, **OLED FB `0xFA000000..0xFC000000`**, and the **5G Modem Cage `0x90000000..0x90200000`** — is hardware-blocked (`MPT_PROT_NONE`, AXI `DECERR`)!
- **`enable = 2` (Per-VID Split Cage):** Restricts `VID 1` (`pcie-vid-num = <1>`) to Wi-Fi, `VID 0` to UFS, and `VID 2..7` to `DENY ALL` (for platforms where SSMT routes PCIe1 onto `VID 1`).

> **CRITICAL UFS `.bss` PLACEMENT NOTE FOR `@integrator`:**
> In `pixel_main.c`, `g_ufs_dma_buf` (`8 KiB`) currently resides in EL2 `.bss` around `0x800Axxxx` (inside the protected `[0x80000000, 0x82000000)` EL2/Vault guard!). Because our universal proof `wifi_cage_never_exposes_el2_or_fb` strictly forbids exposing ANY page inside `[0x80000000, 0x82000000)` to `s2mpu_s0_hsi2`:
> 1. **During boot:** Keep `s2mpu_s0_hsi2` in bypass (`enable = 0`) while boot-time UFS GPT/firmware reads run, then arm the Wi-Fi cage with `ufsDmaSize = 0` (`silo_wifi_s2mpu_cage_with_smpt(0x90200000, 0x200000, 0, 0, smptPa, 1)`) before starting `BCM4390` MsgBuf DMA!
> 2. **For concurrent UFS + Wi-Fi 7 DMA:** Point `g_ufs_dma_buf` (or a dedicated 64 KiB UFS DMA bounce buffer) at **`0x90400000`** (outside `[0x80000000, 0x82000000)` and right next to the `0x90200000` Wi-Fi ring in GB 2!) and pass `(0x90200000, 0x200000, 0x90400000, 0x10000)` so **both UFS and Wi-Fi 7 run concurrently while EL2/Vault/OLED remain 100% hardware-blocked!**

---

## 2. Formal Proofs Verified by Lean 4 Kernel (`SiloWifiS2mpu.lean`)

1. **`wifi_cage_never_exposes_el2_or_fb` (universal theorem):** For EVERY `(wifiBase, wifiSize, ufsBase, ufsSize)` and EVERY `pa ∈ [0x80000000, 0x82000000) ∪ [0xFA000000, 0xFC000000)`, `hsi2UnionPageProt = 0` (`NO_ACCESS`).
2. **`hsi2_s2mpu_offsets_valid` (`by decide`):** Verifies `s2mpu_s0_hsi2` base, register alignment, `L1ENTRY` offsets for `VID 0` (`0x4010/0x4014`) & `VID 1` (`0x4210/0x4214`), max offset `0x4FFC`, and `buildContextCfg 8 = 0xFEDCBA98`.
3. **`wifi_ufs_cage_isolation_and_preservation_exact` (`by decide`):** Two-level hardware walk proves Wi-Fi `[0x90200000, 0x90400000)` = `RW`, UFS `[0x90400000, 0x90410000)` = `RW`, while EL2 (`0x80080000`, `0x81FFF000`), Modem cage (`0x90000000`), OLED FB (`0xFAC00000`), and adjacent page (`0x90410000`) = `NO_ACCESS (0)`, plus rejects any `.bss` UFS address (`0x800A0000`)!

---

## 3. Drop-In Integration Guide for `@integrator`

### Exported C Prototypes (Zero New C Externs & Zero New MMIO Windows Needed!)
`0x131F0000..0x131FFFFC` is **ALREADY in `mmio_window_allowed()`**, and `SiloWifiS2mpu.lean` uses ONLY `el2_hw_read32` & `el2_hw_write32` (0 `Nat`/`Int`/`String` symbols, 0 heap runtime, 0 `lean.h` changes):

```c
/* Exported from drivers/wifi/SiloWifiS2mpu.lean */
extern uint64_t silo_wifi_s2mpu_probe(void);
extern uint64_t silo_wifi_s2mpu_build_smpt_word(uint64_t gb, uint64_t wordIdx,
                                                uint64_t wifiBase, uint64_t wifiSize,
                                                uint64_t ufsBase, uint64_t ufsSize);
extern uint64_t silo_wifi_s2mpu_cage_with_smpt(uint64_t wifiDmaBase, uint64_t wifiDmaSize,
                                               uint64_t ufsDmaBase, uint64_t ufsDmaSize,
                                               uint64_t smptPa, uint32_t enable);
extern uint64_t silo_wifi_s2mpu_cage(uint64_t wifiDmaBase, uint64_t wifiDmaSize,
                                     uint64_t ufsDmaBase, uint64_t ufsDmaSize,
                                     uint32_t enable);
```

### `build_pixel.sh`
```bash
"$LEAN_SECRET" -c build/SiloWifiS2mpu.c drivers/wifi/SiloWifiS2mpu.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloWifiS2mpu.o build/SiloWifiS2mpu.c
```
and add `build/SiloWifiS2mpu.o` to `$LD`.

### QEMU Pre-Flight Mocks
Existing `s2mpu_s0_hsi2` (`0x131F0000`) mocks in `el2_hw_read32` (`VER=0x90000001`, `NUM_CTX=8`, `PROT_EN=0xFF`) ALREADY satisfy `silo_wifi_s2mpu_probe()` and `silo_wifi_s2mpu_cage_with_smpt()` with zero changes needed!

### Drop-In `pixel_main.c` Hook
```c
static uint32_t g_wifi_smpt_64k[2048] __attribute__((aligned(8192)));

/* Safe read-only boot probe */
uint64_t w_s2 = silo_wifi_s2mpu_probe();
con_puts("Wi-Fi S2MPU HSI2   : VER=0x"); con_puthex(w_s2 >> 48);
con_puts(" PROT="); con_puthex((w_s2 >> 40) & 0xFFULL);
con_puts(" FLT="); con_puthex((w_s2 >> 32) & 0xFFULL);
con_puts(" CTX="); con_putdec((w_s2 >> 24) & 0xFULL); con_puts("\n");

/* Arm Wi-Fi 7 2 MiB DMA cage (0x90200000) after UFS boot reads finish (or with 0x90400000 UFS bounce) */
static uint64_t arm_wifi_s2mpu_cage(uint64_t ufs_base, uint64_t ufs_size) {
    uint64_t wifi_base = 0x90200000ULL, wifi_size = 0x00200000ULL;
    for (uint64_t w = 0; w < 2048; w++) {
        g_wifi_smpt_64k[w] = (uint32_t)silo_wifi_s2mpu_build_smpt_word(
            2, w, wifi_base, wifi_size, ufs_base, ufs_size);
    }
    el2_dcache_clean_range((uint64_t)(uintptr_t)g_wifi_smpt_64k, sizeof(g_wifi_smpt_64k));
    return silo_wifi_s2mpu_cage_with_smpt(
        wifi_base, wifi_size, ufs_base, ufs_size, (uint64_t)(uintptr_t)g_wifi_smpt_64k, 1);
}
```
