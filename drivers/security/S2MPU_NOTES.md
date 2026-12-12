# Silo EL2 Track S2MPU — Pure Lean 4 Tensor G4 (`komodo` / `zumapro`) S2MPU v9 DMA Firewall

Pure Lean 4 (zero Linux, zero `Nat`/`Int`/`String` runtime symbols, zero heap allocations, zero changes to `include/lean/lean.h`) bare-metal **Samsung/Google S2MPU v9** Stage-2 DMA firewall driver for **Google Pixel 9 Pro XL (`komodo` / Tensor G4 / `zumapro`)**.

---

## 1. Non-Secure EL2 Direct Accessibility (Verified from AOSP `pkvm-s2mpu-v9`)

Verified verbatim from AOSP `kernel/google-modules/soc/gs` (identical on both `android-gs-caimito-6.1-android16` and `android-16.0.0_r0.9`):
- `drivers/soc/google/pkvm-s2mpu/pkvm-s2mpu-v9/Kbuild` (compiles with `-DS2MPU_V9`)
- `drivers/soc/google/pkvm-s2mpu/common/kvm_s2mpu.h`
- `drivers/soc/google/pkvm-s2mpu/common/hyp/s2mpu.c`
- `drivers/soc/google/pkvm-s2mpu/common/hyp/io-mpt-s2mpu.c`
- `drivers/soc/google/pkvm-s2mpu/pkvm-s2mpu-v9/pkvm-s2mpu-faults-v9.c`
- `drivers/soc/google/pkvm-s2mpu/common/pkvm_s2mpu.c`
- `kernel/devices/google/zuma/dts/zuma-s2mpu.dtsi`
- `kernel/devices/google/zumapro/dts/zumapro-pm-domains.dtsi`

**Key conclusion:**
- **YES — all S2MPU v9 registers (`REG_NS_*`) are directly readable and writable via 32-bit MMIO from Non-Secure EL2 with ZERO EL3 SMC calls.**
- Google's own `pkvm-s2mpu-v9` EL2 `nVHE` module (`common/hyp/s2mpu.c`) operates entirely via direct `readl_relaxed`/`writel_relaxed`/`writel` to each S2MPU's 64 KiB Non-Secure MMIO window.
- Under pKVM, EL1 is blocked from modifying S2MPU registers solely via CPU Stage-2 MMIO unmapping + `s2mpu_host_dabt_handler()`. In Silo EL2, our Stage-2 tables (`pixel_main.c:455`) already leave **all MMIO unmapped** from the EL1 Blob VM, giving Silo EL2 exclusive Non-Secure control over every S2MPU v9 block.

---

## 2. Verified Tensor G4 S2MPU v9 MMIO Windows & Boot Power-Domain Safety

Every S2MPU node in `zuma-s2mpu.dtsi` has `compatible = "google,s2mpu-v9"` and a **64 KiB (`0x10000`)** MMIO window (`S2MPU_MMIO_SIZE = SZ_64K` in `kvm_s2mpu.h:14`, required because `REG_NS_L1ENTRY_*` spans `0x4000..0x4FFC`).

| DT Node | Physical MMIO Range (`mmio_window_allowed`) | DMA Master(s) | DT Power Domain (`zuma-s2mpu.dtsi`) | Boot State & Probe Safety |
|---|---|---|---|---|
| `s2mpu_s0_hsi0` | `0x11070000 .. 0x1107FFFC` | USB-C DWC3 (`dwc3@11210000`) | *(none on S2MPU node; `pd_hsi0` ON from ABL fastboot)* | **SAFE to probe at boot.** Keep DWC3 DMA buffer (`g_usb_dma_arena`) RW if arming! |
| `s2mpu_s0_hsi1` | `0x12090000 .. 0x1209FFFC` | PCIe 0 — Exynos 5400 5G Modem | **`always-on;`** (`zuma-s2mpu.dtsi:89`) | **SAFE to probe & lock down (`deny_all`) at boot!** |
| `s2mpu_s0_hsi2` | `0x131F0000 .. 0x131FFFFC` | UFS (`ufs@13200000`) + PCIe 1 Wi-Fi | **`always-on;`** (`zuma-s2mpu.dtsi:96`) | **SAFE to probe at boot.** Note: `pixel_main.c` currently only allows `0x131F0000..0x131F0FFC` — expand to `0x131FFFFC` for `L1ENTRY` writes! |
| `s2mpu_s0_dpuf0` | `0x19870000 .. 0x1987FFFC` | Display DPU F0 (`DECON0` / `DPP0`) | `pd_dpuf0@15461D80` (`skip-idle-ip`, **ON** for ABL splash) | **SAFE to probe at boot.** **DO NOT `deny_all`!** Display actively DMAs from `g_hw.fb_base` (`0xFAC00000` in GB 3). |
| `s2mpu_s0_ispfe` | `0x1C140000 .. 0x1C14FFFC` | Camera ISP FE S0 | `pd_ispfe@15462480` (**OFF at boot!**) | **DO NOT probe while `pd_ispfe` is OFF** — touching a powered-down S2MPU triggers an **SError** (`hyp/s2mpu.c:467`)! |

> **Power-domain guard for `ispfe` (`0x1C140000`):** In `zumapro-pm-domains.dtsi:189-197`, `pd_ispfe` lives at PMU `0x15462480` (`STATUS` at `+0x04` = `0x15462484`, bits `[3:0]` == `0xF` when powered ON, `0x0` when OFF). Only probe `s2mpu_s0_ispfe@1C140000` after `pd_ispfe` is brought online. All 4 other S2MPUs (`hsi0`, `hsi1`, `hsi2`, `dpuf0`) are powered ON at ABL→EL2 handoff.

---

## 3. Verified S2MPU v9 Register Map (`kvm_s2mpu.h`, `-DS2MPU_V9`)

S2MPU v9 differs significantly from legacy S2MPU v1/v2 (`gs101`/`gs201`):

| Offset | Register Macro | S2MPU v9 Details |
|---:|---|---|
| `+0x0000` | `REG_NS_CTRL0` | V9 check flags (`V9_CTRL0_MASK = 0x7B`). **NOT global enable on v9!** Written `0` by `__set_control_regs_v9()`. |
| `+0x0004` | `REG_NS_CTRL1` | Legacy v1/v2 (unused in v9). |
| `+0x0010` | `REG_NS_V9_CFG_MPTW_ATTRIBUTE` | MPTW cache/QoS/shareability attributes. Written `0` on init. |
| `+0x0020` | `REG_NS_INTERRUPT_ENABLE_PER_VID_SET` | Fault IRQ enable bitmap `[7:0]` (1 bit per VID `0..7`; `0xFF` = all VIDs). |
| `+0x002C` | `REG_NS_INTERRUPT_CLEAR` | Write `1 << vid` (`[7:0]`) to clear latched fault IRQ. |
| `+0x0050` | `REG_NS_V9_CTRL_PROT_EN_PER_VID_SET` | **V9 Protection Enable (SET):** write `0xFF` to enforce Stage-2 checks across VID `0..7`. |
| `+0x0054` | `REG_NS_V9_CTRL_PROT_EN_PER_VID_CLR` | **V9 Protection Bypass (CLR):** write `0xFF` to bypass checks (used in fastboot without pKVM). |
| `+0x0060` | `REG_NS_VERSION` | `[31:28]` Major (`0x9`), `[27:24]` Minor, `[23:16]` Rev, `[7:0]` RTL. Check `(ver & 0xFFFF0000) == 0x90000000`. |
| `+0x0064` | `REG_NS_INFO` | `[15:0]` `INFO_NUM_SET_MASK`. |
| `+0x0068` | `REG_NS_STATUS` | `[0]` `STATUS_BUSY`, `[1]` `STATUS_ON_INVALIDATING`. Poll `(status & 0x3) == 0` after invalidation! |
| `+0x0070` | `REG_NS_V9_CTRL_ERR_RESP_T_PER_VID_SET` | **V9 Fault Response (SET):** write `0xFF` to return AXI `DECERR` to DMA masters on fault. |
| `+0x0100` | `REG_NS_NUM_CONTEXT` | `[3:0]` Number of hardware context slots (`0..8`). |
| `+0x0104` | `REG_NS_CONTEXT_CFG_VALID_VID` | 8 × 4-bit nibbles (`ctx 0..7`): `[3]=VALID`, `[2:0]=VID` (`0xFEDCBA98` when `num_ctx=8`). **MUST be written BEFORE any `L1ENTRY_*` register**, or `L1ENTRY` writes are silently ignored (`hyp/s2mpu.c:156-160`). |
| `+0x1000` | `REG_NS_ALL_INVALIDATION` | Write `1` (`BIT(0)`) to invalidate all MPTC/STLB/PTLB entries. |
| `+0x1020` | `REG_NS_RANGE_INVALIDATION` | Write `1` to invalidate `[START_PPN..END_PPN]` (`+0x1024`, `+0x1028`, `pa >> 12`). |
| `+0x102C` / `+0x1030` | `REG_NS_V9_INVALIDATION_BARRIER_{CMD,COMP}` | Built-in sync barrier (when DT has `built-in-sync`). |
| `+0x2000` | `REG_NS_FAULT_STATUS` | `[7:0]` Pending fault VID bitmap. |
| `+0x2004 + vid*0x20` | `REG_NS_FAULT_PA_LOW(vid)` / `HIGH(+0x08)` | 64-bit faulting DMA physical address. |
| `+0x2010 + vid*0x20` | `REG_NS_FAULT_INFO(vid)` | `[26:24]` VID, `[23:21]` type (`1`=MPTW, `2`=AP, `4`=ctx), `[20]` W/R, `[19:16]` len, `[15:0]` ID. |
| `+0x2014` / `+0x2018 + vid*0x20` | `REG_NS_FAULT_INFO1/2(vid)` | AXI ID (`INFO1`), `[31:24]` PMMU ID + `[23:0]` Stream ID (`INFO2`). |
| `+0x4000 + vid*0x200 + gb*0x8` | `REG_NS_L1ENTRY_L2TABLE_ADDR(vid, gb)` | SMPT physical base `smpt_pa >> 4` (`vid ∈ 0..7`, `gb ∈ 0..63`). |
| `+0x4004 + vid*0x200 + gb*0x8` | `REG_NS_L1ENTRY_ATTR(vid, gb)` | 1G flat (`bit 0 = 0`): `[2:1] = prot` (`0x0` NONE, `0x6` RW). L2 SMPT (`bit 0 = 1`): **`bit 3` (`L1ENTRY_ATTR_GRAN_MASK = BIT(3)` on v9)** = `0` for 4K (`0x1`), `1` for 64K (`0x9`). |

---

## 4. S2MPU v9 FMPT / SMPT Binary Format & Formal Proofs

### Binary Layout (`-DS2MPU_V9`)
- **Physical address space:** `64 × 1 GiB` slots (`gb = 0..63`, 36-bit PA).
- **Hardware RO hole:** `gb ∈ 4..33` (`RO_GIGABYTES_FIRST = 4 .. RO_GIGABYTES_LAST = 33`) are hardware read-only with reset value `MPT_PROT_NONE`; writable slots are `0..3` (low DRAM at `0x80000000..0xFFFFFFFF` is GB `2..3`) and `34..63` (high DRAM starting at `0x8_8000_0000`).
- **4-bit SMPT nibble per page (`MPT_PROT_BITS = 4`, `MPT_ACCESS_SHIFT = 2`):**
  - Bits `[3:2]`: `prot` (`0` = `NO_ACCESS`, `1` = `R`, `2` = `W`, `3` = `RW`)
  - Bits `[1:0]`: `gran` (`0` = 4 KiB, `1` = 64 KiB, `2` = 2 MiB)
  - 8 nibbles pack into each 32-bit `UInt32` SMPT word:
    - **4 KiB granularity** (`gran = 0`): `32,768` words = **`128 KiB`** per 1 GiB slot (128 KiB aligned). `NO_ACCESS` word = `0x00000000`, `RW` word = `0xCCCCCCCC`.
    - **64 KiB granularity** (`gran = 1`): `2,048` words = **`8 KiB`** per 1 GiB slot (8 KiB aligned — fits trivially in static BSS!). `NO_ACCESS` word = `0x11111111`, `RW` word = `0xDDDDDDDD`.

### Machine-Checked Lean 4 Proofs in `SiloS2mpu.lean`
All theorems are checked by the Lean 4 kernel during compilation of `SiloS2mpu.lean`:
1. `silo_private_ram_always_no_access` (universal proof): for **every** 64-bit `arenaBase`, **every** `pa ∈ [arenaBase, arenaBase + 16 MiB)`, and **every** `defaultProt`, `dmaPageProt arenaBase pa defaultProt = mptProtNone`.
2. `s2mpu_v9_offsets_valid` (`by decide`): every register offset (including `regL1EntryAttr 7 63 = 0x4FFC`) is 4-byte aligned and `< 0x10000`.
3. `s2mpu_v9_encodings_match_aosp` (`by decide`): SMPT uniform words (`0x00000000`, `0x44444444`, `0x88888888`, `0xCCCCCCCC`, `0x11111111`, `0xDDDDDDDD`), L1 attributes (`0x1` / `0x9` / `0x6`), `buildContextCfg 8 = 0xFEDCBA98`, and RO GB hole `4..33` match AOSP `kvm_s2mpu.h` bit-for-bit.
4. `arena_all_64k_smpt_words_blocked` (`by decide`): **exhaustively checks all 32 SMPT words (all 256 × 64 KiB pages = full 16 MiB)** across `0x80000000`, `0x90000000`, `0xC0000000`, and high DRAM `0x880000000` (GB 34) equal `0x11111111` (`NO_ACCESS`).
5. `arena_all_4k_smpt_words_blocked` (`by decide`): **exhaustively checks all 512 SMPT words (all 4,096 × 4 KiB pages = full 16 MiB)** equal `0x00000000` (`NO_ACCESS`).
6. `silo_arena_dma_blocked_end_to_end` (`by decide`): end-to-end two-level hardware walk (`evalS2mpuProtV9`) proves Silo's 16 MiB private RAM is `NO_ACCESS` (`0`) while adjacent pages, block 16 shared DeviceRegion (`+32 MiB`), block 24 guest RAM (`+48 MiB`), and the OLED splash framebuffer (`0xFAC00000`) remain `RW` (`3`).

---

## 5. Exported C ABI & Integration Guide for `@integrator`

### Exported Symbols (`drivers/security/SiloS2mpu.lean`)

Zero runtime dependencies beyond existing `el2_hw_read32` and `el2_hw_write32` (verified via `ld.lld --gc-sections` link test — zero `Nat`/`Int`/`String`/heap symbols, zero `include/lean/lean.h` changes needed!):

```c
/* Non-destructive probes (safe on powered-ON blocks: hsi0, hsi1, hsi2, dpuf0) */
extern uint64_t silo_s2mpu_probe(uint64_t base);
/* Returns: (VERSION << 32) | ((CTRL0 & 0xFFFF) << 16) | (INFO & 0xFFFF) */

extern uint64_t silo_s2mpu_probe_status(uint64_t base);
/* Returns: (STATUS << 32) | ((FAULT_STATUS & 0xFF) << 16) | ((NUM_CTX & 0xF) << 8) | (PROT_EN & 0xFF) */

/* Pure FMPT/SMPT v9 table builders (zero MMIO, zero heap) */
extern uint64_t silo_s2mpu_build_smpt_word(uint64_t gb, uint64_t wordIdx, uint64_t gran,
                                           uint64_t arenaBase, uint64_t defaultProt);
extern uint64_t silo_s2mpu_build_fmpt_attr(uint64_t gb, uint64_t arenaBase,
                                           uint64_t gran, uint64_t defaultProt);
extern uint64_t silo_s2mpu_is_known_base(uint64_t base);

/* Live S2MPU v9 firewall enforcement (returns 0=OK, 1=non-v9, 2=num_ctx=0, 3=timeout, 4=misaligned) */
extern uint64_t silo_s2mpu_lockdown_deny_all(uint64_t base);
extern uint64_t silo_s2mpu_apply_carveout(uint64_t base, uint64_t arenaBase, uint64_t smptPa,
                                          uint64_t gran, uint64_t defaultProt);

/* DMA fault inspection & clear */
extern uint64_t silo_s2mpu_read_fault_pa(uint64_t base, uint64_t vid);   /* bit 63 = valid */
extern uint64_t silo_s2mpu_read_fault_info(uint64_t base, uint64_t vid); /* (INFO2 << 32) | INFO */
extern void *   silo_s2mpu_clear_fault(uint64_t base, uint64_t vidMask);
```

### Step 1 — `build_pixel.sh`
Add `drivers/security/SiloS2mpu.lean` alongside the other Lean drivers:
```bash
"$LEAN_SECRET" -c build/SiloS2mpu.c drivers/security/SiloS2mpu.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloS2mpu.o build/SiloS2mpu.c
```
and include `build/SiloS2mpu.o` in the final `$LD` command.

### Step 2 — `mmio_window_allowed()` in `pixel_main.c`
Add the 5 verified 64 KiB S2MPU v9 MMIO windows (replacing/expanding the existing 4 KiB `0x131F0000..0x131F0FFC` window to 64 KiB):
```c
    /* Tensor G4 S2MPU v9 blocks (64 KiB each, zuma-s2mpu.dtsi) */
    if (addr >= 0x11070000ULL && addr <= 0x1107FFFCULL) return 1; /* s2mpu_s0_hsi0 (USB-C) */
    if (addr >= 0x12090000ULL && addr <= 0x1209FFFCULL) return 1; /* s2mpu_s0_hsi1 (5G Modem) */
    if (addr >= 0x131F0000ULL && addr <= 0x131FFFFCULL) return 1; /* s2mpu_s0_hsi2 (UFS/Wi-Fi) */
    if (addr >= 0x19870000ULL && addr <= 0x1987FFFCULL) return 1; /* s2mpu_s0_dpuf0 (Display) */
    if (addr >= 0x1C140000ULL && addr <= 0x1C14FFFCULL) return 1; /* s2mpu_s0_ispfe (Camera) */
```

### Step 3 — QEMU Pre-Flight Mock (`el2_hw_read32` when `g_hw.is_qemu_virt`)
Add lightweight S2MPU v9 mock reads in `el2_hw_read32`:
```c
        uint64_t s2_off = addr & 0xFFFFULL;
        uint64_t s2_base = addr & ~0xFFFFULL;
        if (s2_base == 0x11070000ULL || s2_base == 0x12090000ULL ||
            s2_base == 0x131F0000ULL || s2_base == 0x19870000ULL) {
            if (s2_off == 0x0060ULL) return 0x90000001u; /* S2MPU v9 */
            if (s2_off == 0x0064ULL) return 0x00000040u; /* INFO: 64 sets */
            if (s2_off == 0x0100ULL) return 0x00000008u; /* NUM_CONTEXT = 8 */
            if (s2_off == 0x0050ULL) return 0x000000FFu; /* PROT_EN all VIDs */
            return 0;
        }
```

### Step 4 — Non-Destructive Boot Probe & Optional Live Firewall Arming
In `pixel_main.c`, probe the 4 powered-ON S2MPUs non-destructively (skip `ispfe@1C140000` unless `pd_ispfe` is on):
```c
static const struct { const char *name; uint64_t base; } s2mpus[] = {
    { "HSI0(USB)  ", 0x11070000ULL },
    { "HSI1(Modem)", 0x12090000ULL },
    { "HSI2(UFS)  ", 0x131F0000ULL },
    { "DPUF0(OLED)", 0x19870000ULL },
};
for (int i = 0; i < 4; i++) {
    uint64_t p  = silo_s2mpu_probe(s2mpus[i].base);
    uint64_t st = silo_s2mpu_probe_status(s2mpus[i].base);
    con_puts("S2MPU "); con_puts(s2mpus[i].name);
    con_puts(": VER="); con_puthex(p >> 32);
    con_puts(" CTRL0="); con_puthex((p >> 16) & 0xFFFFULL);
    con_puts(" INFO="); con_puthex(p & 0xFFFFULL);
    con_puts(" PROT="); con_puthex(st & 0xFFULL); con_puts("\n");
}
```
And to arm the live 16 MiB EL2 private RAM carveout (using a compact **8 KiB**, 8 KiB-aligned static 64 KiB-granularity SMPT table — only 2,048 `uint32_t` words!):
```c
static uint32_t g_s2mpu_smpt_64k[2048] __attribute__((aligned(8192)));

static void arm_s2mpu_carveout(uint64_t base) {
    uint64_t gb = g_arena_base >> 30;
    for (uint64_t w = 0; w < 2048; w++) {
        g_s2mpu_smpt_64k[w] = (uint32_t)silo_s2mpu_build_smpt_word(gb, w, 1 /*64K*/, g_arena_base, 3 /*RW*/);
    }
    el2_dcache_clean_range((uint64_t)(uintptr_t)g_s2mpu_smpt_64k, sizeof(g_s2mpu_smpt_64k));
    (void)silo_s2mpu_apply_carveout(base, g_arena_base, (uint64_t)(uintptr_t)g_s2mpu_smpt_64k, 1, 3);
}
```
> **Important placement note:** If `g_s2mpu_smpt_64k` itself resides inside `g_arena_base .. g_arena_base + 16 MiB`, that is **100% safe and intended!** The S2MPU hardware MPTW (Memory Protection Table Walker) fetches SMPT words directly from physical DRAM and is **not** subject to its own Stage-2 SMPT permissions — while untrusted DMA masters cannot read or overwrite the SMPT table because it sits inside the `NO_ACCESS` 16 MiB EL2 arena! (Just make sure DWC3 `g_usb_dma_arena` and UFS `g_ufs_dma_buf` live **outside** `[g_arena_base, g_arena_base + 16 MiB)` — e.g., in `g_shared_base` — before arming `hsi0` or `hsi2`!)
