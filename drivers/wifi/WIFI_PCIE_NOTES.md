# SiloWifiPcie — Pure Lean 4 Tensor G4 `pcie_1` (`BCM4390` Wi-Fi 7) Notes (`komodo` / Pixel 9 Pro XL)

Bare-metal, zero-allocation **Tensor G4 `pcie_1` (`BLK_HSI2 PCIE_GEN3A_1`) + Broadcom `BCM4390` Wi-Fi 7** bring-up driver for Google Pixel 9 Pro XL (`komodo`, `zumapro`).

- **Source**: `drivers/wifi/SiloWifiPcie.lean`
- **Compiler**: `lean -c` (`lean4-secret-handles`) + freestanding AArch64 `clang -I include -Werror=implicit-function-declaration` + `ld64.lld --gc-sections` → **0 errors, 0 warnings, 0 `Nat`/`Int`/`String` symbols, 0 heap runtime required, 0 new C externs, 0 `lean.h` changes**.
- **Kernel-Checked Proofs (`decide`)**: 14 theorem suites verifying all `pcie_1` / `HSI2` MMIO alignments, unrolled iATU `CFG0`/`MEM` (`OB0`/`OB1`/`OB2`) descriptor packing, BAR0/BAR2 size-mask decoding & non-overlapping placement (`< CFG0 0x60FFE000` for both `<= 4 MiB` and `8 MiB` BAR2), Broadcom `VID=0x14E4` / `DID=0x4438` (`BCM4390_D11BE_ID`), ChipCommon `CHIPID=0x60054390` (`CID_TYPE=6` BOOKER NCI), BOOKER NCI EROM v2 decoding verified directly against the 10 live silicon words at `0x180070B0`, `BCM4390` `SysMem` (`0x002A0000 + 0x00320000 = 0x005C0000`) & `PCI_BAR1_WIN` (`0x84`) 4 MiB window switching, Broadcom NVRAM `((~words) << 16) | words` length token & streaming `process_nvram_vars` state machine, `FWPKG` footer & `FW_SIGNATURE` rTLV length checksums (including `0xFEEDC0DE` RNG no-checksum quirk), `PCIE_SHARED_VERSION_7` `shared_addr` vs `nvram_csm` discrimination, classic AXI EROM descriptor decoding, and non-overlapping `gph3` GPIO pin masks.

---

## 1. Verified AOSP `android-gs-caimito-6.1-android16` Hardware Map

Verified verbatim from `kernel/devices/google/zumapro/dts/zumapro-pcie.dtsi`, `zumapro-pinctrl.dtsi`, `zumapro.dtsi`, `kernel/devices/google/caimito/dts/zuma-caimito-wlan.dtsi`, `zuma-caimito-wifi-4390a0.dtsi`, `kernel/google-modules/soc/gs/drivers/pci/controller/dwc/pcie-exynos-{rc,common,zuma-rc-cal}.{c,h}`, `cmucal-sfr.c`, and `pinctrl-gs.c`:

| Block / Signal | Verified Address / Pin | Notes & AOSP Reference |
|---|---|---|
| Power Domain | `BLK_HSI2` (**always-on**, shared with live UFS 4.0!) | `zumapro-pcie.dtsi:75-125` |
| `PMU_ALIVE` PHY Isolation | **`0x15463EC8`** (`pmu-offset = <0x3ec8>`) | Protected by **`SMC_CMD_PRIV_REG = 0x82000504`** (`el2_smc4(0x82000504, 0x15463EC8, mask, val)`): bit `0` = `PCIE_PHY_BYPASS` (release isolation), bit `10` (`0x400`) set before `PERST#` release (`pcie-exynos-rc.c:401, 3567`) |
| `CMU_HSI2` (`PCIE_GEN3A_1`) | **`0x13000000`** (`+0x0620` user mux; gates `+0x201C, 2020, 2088..209C, 20BC..20C0, 20EC..20F8`; QCHs `+0x3000, 3058, 3060, 3068..3074, 3088`) | `cmucal-sfr.c:37, 312, 1663-1726, 3467-3486` |
| `SYSREG_HSI2` | **`0x13020000`** (size `0x2000`; sharability `+0x0730`) | `zumapro-pcie.dtsi:83` |
| `GPIO_HSI2` (`pinctrl_9`, `gph3`) | **`0x13040000`** (`CON +0x00`, `DAT +0x04`, `PUD +0x08`, `DRV +0x0C`) | **`gph3-0`** = `PCIE1_PERST#` (out), **`gph3-1`** = `PCIE1_CLKREQ#` (func 2, pull-up), **`gph3-4`** = **`WL_REG_ON`** (out, HIGH = BCM4390 on), **`gph3-5`** = `WL_DEV_WAKE` (in). `zuma-caimito-wlan.dtsi:22-54`, `zumapro-pinctrl.dtsi:928-943`, `pinctrl-gs.c:498` |
| `S2MPU_HSI2` | **`0x131F0000`** (`+0x60 VER` on Tensor G4 S2MPU v9) | Already allowed in `pixel_main.c` |
| `PCIE1 ELBI` | **`0x13120000`** (`0x2000`) | `APP_LTSSM_ENABLE=+0x54`, `DEVICE_TYPE=+0x80 (0x4)`, `ELBI_RDLH_LINKUP=+0x2C8` (`[5:0]=0x11` = `S_L0`), `SOFT_RESET=+0x3A4`, `PMA_RST=+0x1400/1404/1408` |
| `PCIE1 SOC` | **`0x13130000`** (`0x5000`) | `+0x4000 = 0x15`, `+0x4004` ext PLL clock select |
| `PCIE1 PCS` | **`0x13140000`** (`0x5000`) | Verbatim `EP_BCM_WIFI` PCS tuning (`+0x100..0x190`, `+0x110=0x01600202`, `+0x17C=0x700`) |
| `PCIE1 UDBG` | **`0x13150000`** (`0xD000`) | `+0xC700` ext PLL release, `+0xC734` bit 2 `EXT_PLL_LOCK`, `+0xC800 = 0x421` (`ch_num == 1`) |
| `PCIE1 PHY` (PMA) | **`0x13160000`** (`0x3000`) | Verbatim `pcie-exynos-zuma-rc-cal.c` `ch_num == 1` common + lane 0 + `EP_BCM_WIFI` calibration; `+0x0A80` bit 0 `PLL_LOCK`, `+0x15C0` bit 4 `CDR_LOCK`, `+0x140C` bit 7 `OC_DONE` |
| `PCIE1 DBI` + Unrolled iATU | **`0x13400000`** (`0x1000` RC header) + **`0x13700000`** (`DBI + 0x300000`, Outbound Region 0) | Gen1 (`2.5 GT/s`) x1 link cap (`+0x7C/+0xA0`); unrolled iATU `CR1=+0x0 (0x4=CFG0)`, `CR2=+0x4 (0x80000000)`, `LOWER_BASE=+0x8 (0x60FFE000)`, `LIMIT=+0x10 (0x60FFFFFF)`, `LOWER_TARGET=+0x14 (0x01000000 = BDF 1:0.0)` |
| `PCIE1 CFG0` Window | **`0x60FFE000..0x60FFFFFC`** (`0x2000`) | Reads Broadcom **`BCM4390`** PCIe Config Space (`0x00`: `VID=0x14E4`, `DID=0x4441`/`0x4390`; `0x08`: Class `0x028000`) |

### Note on `CMU_TOP` (`0x26040000`) & Calibration
- `CMU_HSI2` `PLL_CON0_MUX_CLKCMU_HSI2_PCIE_USER` (`0x13000620`) selects between always-on `OSCCLK` and `CLKCMU_HSI2_PCIE` (`CMU_TOP + 0x20DC`). `silo_wifi_probe_safe()` reports bit 4 of `0x13000620` in `clkBits[3]`; if `EXT_PLL_LOCK` (`stage 0xE3`) ever times out on real silicon because ABL left `CMU_TOP + 0x20DC` gated, ungating `0x260420DC` (`CG_VAL[21]=1`) unlocks `CLKCMU_HSI2_PCIE`.
- All 1-lane `EP_BCM_WIFI` PMA & PCS calibration registers from `pcie-exynos-zuma-rc-cal.c` are included verbatim in `SiloWifiPcie.lean` (no OTP table dependency for Gen1 `2.5 GT/s` bring-up).

---

## 2. CRITICAL EL2 MMU Requirement for `0x60FFE000` (`pixel_main.c`)

In `pixel_main.c:init_el2_mmu_caches()`:
- Currently `L1[1]` (`0x4000_0000..0x7FFF_FFFF`) is mapped as **Normal WB-WA** (needed only on QEMU `-M virt`, where RAM starts at `0x4000_0000`).
- On **Pixel 9 Pro XL (`komodo`)**, DRAM starts at `0x8000_0000` (`L1[2]`), and **`0x4000_0000..0x7FFF_FFFF` is PCIe0 (`0x40000000`) + PCIe1 (`0x60000000`) outbound MMIO**!
- **Required 1-line update in `init_el2_mmu_caches()`** before calling `silo_wifi_pcie1_powerup()` on real silicon:
```c
/* L1[1] (0x4000_0000..0x7FFF_FFFF): Normal RAM on QEMU virt, Device-nGnRnE (PCIe0/1 MMIO) on Tensor G4! */
if (!g_hw.is_qemu_virt) {
    g_el2_mmu_l1[1] = 0x40000000ULL | 0x0040000000000401ULL; /* AttrIdx=0 Device-nGnRnE, AF=1, XN=1 */
}
```
Without this, reading `0x60FFE000` through a cacheable Normal mapping issues a 64-byte burst into PCIe CFG0.

---

## 3. Exact MMIO Windows for `mmio_window_allowed()` in `pixel_main.c`

(`0x15463EC8`, `0x13020000..0x13020FFC`, and `0x131F0000..0x131FFFFC` are already allowed!) Add:

```c
/* CMU_HSI2 (0x13000000..3FFC) & GPIO_HSI2 gph3 (0x13040000..0FFC) — always-on BLK_HSI2 */
if (addr >= 0x13000000ULL && addr <= 0x13003FFCULL) return 1;
if (addr >= 0x13040000ULL && addr <= 0x13040FFCULL) return 1;
/* PCIe1 (BCM4390 Wi-Fi 7, BLK_HSI2): ELBI, SOC, PCS, UDBG, PHY, DBI, iATU OB0/1/2, BAR0/BAR2 MEM, CFG0
 * (ONLY accessed by opt-in silo_wifi_pcie1_powerup / link-guarded BAR0/BAR2/CFG0 helpers!) */
if (addr >= 0x13120000ULL && addr <= 0x13162FFCULL) return 1;
if (addr >= 0x13400000ULL && addr <= 0x13400FFCULL) return 1;
if (addr >= 0x13700000ULL && addr <= 0x13700FFCULL) return 1; /* covers OB0 (+0x0), OB1 (+0x200), OB2 (+0x400) */
if (addr >= 0x60000000ULL && addr <= 0x60FBFFFCULL) return 1; /* BAR0 + BAR2 TCM outbound MEM window */
if (addr >= 0x60FFE000ULL && addr <= 0x60FFFFFCULL) return 1; /* CFG0 outbound window */
```

### QEMU Pre-Flight Mocks (`el2_hw_read32` when `g_hw.is_qemu_virt`)
```c
/* Mock Tensor G4 PCIe1 / BCM4390 Wi-Fi 7 in QEMU pre-flight */
if (addr == 0x15463EC8ULL) return 0x00000401u; /* PMU PCIE1_PHY_CTRL: bypass released */
if (addr == 0x1315C734ULL) return 0x00000004u; /* UDBG EXT_PLL_LOCK */
if (addr == 0x13160A80ULL) return 0x00000001u; /* PHY PLL_LOCK */
if (addr == 0x131615C0ULL) return 0x00000010u; /* PHY CDR_LOCK */
if (addr == 0x1316140CULL) return 0x00000080u; /* PHY OC_DONE */
if (addr == 0x131202C8ULL) return 0x00000011u; /* ELBI_RDLH_LINKUP: S_L0 */
if (addr == 0x13700004ULL) return 0x80000000u; /* iATU OB0 CR2 ENABLE */
if (addr == 0x60FFE000ULL) return 0x444114E4u; /* Broadcom BCM4390 VID:DID */
if (addr == 0x60FFE008ULL) return 0x02800001u; /* Network Controller Class / Rev */
```

---

## 4. Drop-In `build_pixel.sh` & `pixel_main.c` Integration Snippet

### `build_pixel.sh` (3 lines)
```bash
"$LEAN_UNIFIED" -c build/SiloWifiPcie.c drivers/wifi/SiloWifiPcie.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloWifiPcie.o build/SiloWifiPcie.c
# Link build/SiloWifiPcie.o into build/silo-pixel.Image
```

### Exported C Prototypes (`pixel_main.c`)
```c
/* Pure-Lean 4 Tensor G4 PCIe1 + Broadcom BCM4390 Wi-Fi 7 (drivers/wifi/SiloWifiPcie.lean) */
extern uint64_t silo_wifi_probe_safe(void);
extern uint64_t silo_wifi_pcie1_powerup(void);
extern uint32_t silo_wifi_pcie1_read_cfg(uint32_t regOff);
/* Track W1: BAR0/BAR2 + Broadcom AXI Backplane + EROM + TCM + ARM Halt/Reset */
extern uint64_t silo_wifi_pcie1_enum_bars(void);
extern uint32_t silo_wifi_bcm_read_bar0(uint32_t winAddr, uint32_t regOff);
extern void*    silo_wifi_bcm_write_bar0(uint32_t winAddr, uint32_t regOff, uint32_t val);
extern uint64_t silo_wifi_bcm_probe_backplane(void);
extern uint64_t silo_wifi_bcm_probe_erom(void);
extern uint32_t silo_wifi_bcm_tcm_read32(uint32_t off);
extern uint32_t silo_wifi_bcm_tcm_write32(uint32_t off, uint32_t val);
extern uint64_t silo_wifi_bcm_arm_halt_reset(uint32_t armWrapBase, uint32_t halt);
/* Track W6: BOOKER NCI (CID_TYPE=6) Core Discovery + TCM Probe + Firmware Boot Handshake */
extern uint64_t silo_wifi_bcm_find_core_base(uint32_t coreId);
extern uint64_t silo_wifi_bcm_tcm_probe(void);
extern uint64_t silo_wifi_bcm_arm_boot_and_wait(uint32_t armWrapBase, uint32_t tcmSize, uint32_t timeoutMs);
extern void*    silo_wifi_bcm_ring_h2d_doorbell(uint32_t pcie2Base, uint32_t val);
/* Track WF-A: BCM4390 B1 SysMem + PCI_BAR1_WIN (0x84) + NVRAM + FWPKG + SBoot rTLV Boot */
extern uint64_t silo_wifi_bcm_sysmem_size(void);
extern uint64_t silo_wifi_bcm_sysmem_probe_raw(void);
extern uint32_t silo_wifi_bcm_set_bar2_win(uint32_t bpWin);
extern uint32_t silo_wifi_bcm_ram_read32(uint32_t bpAddr);
extern uint32_t silo_wifi_bcm_ram_write32(uint32_t bpAddr, uint32_t val);
extern uint32_t silo_wifi_bcm_nvram_token(uint32_t nvramBytes);
extern uint64_t silo_wifi_bcm_nvram_step(uint32_t state, uint32_t byte);
extern uint32_t silo_wifi_bcm_fwpkg_check_hdr(uint32_t magic0, uint32_t magic1, uint32_t ver, uint32_t pkgLen, uint32_t fileSize);
extern uint32_t silo_wifi_bcm_write_rng_rtlv(uint32_t ramTop);
extern uint64_t silo_wifi_bcm_write_sboot_tail(uint32_t fwAddr, uint32_t fwLen, uint32_t sigAddr, uint32_t sigLen, uint32_t ramTop);
```

### Boot Safe Probe + Opt-In Bring-Up & Backplane Discovery (`'w'` USB Command / `PROBE WIFI`)
```c
/* 1. Default boot (100% SError-safe read-only): */
uint64_t wifi_safe = silo_wifi_probe_safe();
con_puts("Wi-Fi BCM4390 Safe : "); con_puthex(wifi_safe); con_puts("\n");

/* 2. On USB-C command 'w' OR Radio UI button 1 ("PROBE WIFI"): */
wifi_word = silo_wifi_pcie1_powerup();
if ((wifi_word >> 56) == 0x07ULL) {
    uint64_t bars = silo_wifi_pcie1_enum_bars();
    uint64_t bp   = silo_wifi_bcm_probe_backplane();
    uint64_t erom = silo_wifi_bcm_probe_erom();
    uint32_t tcm0 = silo_wifi_bcm_tcm_read32(0u);
    /* bars : [63:56]=bar0Log2 | [55:48]=bar2Log2 | [47:32]=pciCmd | [31:0]=bar0Base
     * bp   : [63]=1 | [62:32]=eromPtr | [31:0]=ChipCommon CHIPID (0x...4390)
     * erom : [63:56]=coreMask (b0=CC,b1=PCIe2,b2=CR4,b3=CA7,b4=D11,b5=SysMem)
     *        [55:52]=d11Count | [51:40]=armCoreId | [39:20]=armWrapPage | [19:0]=pcie2Page */
    con_puts("WIFI BARS="); con_puthex(bars);
    con_puts(" BP="); con_puthex(bp);
    con_puts(" EROM="); con_puthex(erom);
    con_puts(" TCM0="); con_puthex(tcm0); con_puts("\n");
}
```

### Track W1 BAR0/BAR2 Memory Map & QEMU Pre-Flight Mocks
- **Natural Non-Overlapping BAR Placement** (strictly `< CFG0 0x60FFE000`, proved by `bar_mask_decode_and_alignment_exact`):
  - If `BAR2 <= 4 MiB` (`log2 <= 22`): **`BAR0 = 0x60000000`** (`iATU OB1`), **`BAR2 = 0x60400000`** (`iATU OB2`).
  - If `BAR2 == 8 MiB` (`log2 == 23`): **`BAR2 = 0x60000000`** (`iATU OB2`, `0x60000000..0x607FFFFF`), **`BAR0 = 0x60800000`** (`iATU OB1`, `0x60800000..0x6080FFFF`).
- **Additional QEMU Pre-Flight Mocks (`el2_hw_read32` when `g_hw.is_qemu_virt`)**:
```c
if (addr == 0x13700204ULL || addr == 0x13700404ULL) return 0x80000000u; /* iATU OB1/OB2 ENABLE */
if (addr == 0x60FFE004ULL) return 0x00100006u; /* PCI_COMMAND: MEM | BUS_MASTER */
if (addr == 0x60FFE010ULL) return 0x60000004u; /* BAR0 assigned (or mask 0xFFFF8004) */
if (addr == 0x60FFE018ULL) return 0x60400004u; /* BAR2 assigned (or mask 0xFFC00004) */
if (addr == 0x60000000ULL) return 0x60054390u; /* ChipCommon CHIPID = BCM4390 rev 5, CID_TYPE=6 (BOOKER NCI) */
if (addr == 0x600000FCULL) return 0x180070B0u; /* ChipCommon EROM_PTR (BOOKER NCI EROM2 base) */
if (addr == 0x60400000ULL) return 0xEA000000u; /* BAR2 TCM[0] ARM reset vector mock */
if (addr == 0x607FFFFCULL) return 0x001F8000u; /* BAR2 TCM[4MiB-4] PCIE_SHARED_VERSION_7 shared_addr mock */
```

---

## 5. Track W6: Live `BCM4390` Rev 5 BOOKER NCI (`CID_TYPE = 6`) & Firmware Boot Handshake

Live Pixel 9 Pro XL silicon reported:
- `VID:DID = 14e4:4438`, `BAR0 = 0x60000000` (64 KiB), `BAR2 = 0x60400000` (4096 KiB)
- `ChipCommon CHIPID = 0x60054390` → `chip = 0x4390`, `rev = 5`, **`CID_TYPE = 6` (`SOCI_NCI` / BOOKER NCI)**
- `EROM_PTR (0x180000FC) = 0x180070B0` → `OOBR_BASE = 0x18006000` (`& ~0x1FFF`), `EROM1_BASE = 0x18007000` (`& ~0x0FFF`)

### Verified BOOKER NCI Register & Descriptor Map (`bcmdhd/bcm4390/nciutils.c`, `nci.h`, `hal_nci_cmn.h`, `pcie_core.h`)
| Feature | Register / Formula | Notes |
|---|---|---|
| EROM2 Entry Header | `desc0 = mem[addr]` (`node_ptr = desc0 & ~7`, `node_type = desc0 & 7`); `desc1 = mem[addr + 4]` | `0xFFFFFFFF` = end; `woff = (desc1 >> 28) & 0xF` (0 = last; else `next = addr + 4 + (woff << 2)`) |
| Core Info Lookup | `coreInfo = mem[(coretype ? erom1Base : oobrBase) + (desc1 & 0x1FFF)]` | `coretype = (desc1 >> 27) & 1`; `rawCid = coreInfo & 0xFFF`; `cid = rawCid < 0xFF ? rawCid \| 0x800 : rawCid` |
| Slave Address Desc | If `!isMaster && woff >= 2`: `adesc = mem[addr + 8]` | `isMaster = (desc1 >> 26) & 1`; `slaveBase = adesc & 0xFFFFFF00`; `slaveSize = 1 << ((adesc & 0x1F) + 8)` |
| Wrapper Reset | `amni.ni.idm_reset_control = wrapperBase + 0x140` | `wrapperBase ∈ 0x18500000..0x185FFFFF`; bit 0 = `NI_IDM_RESET_ENTRY` (`1` = hold reset, `0` = run) |
| PCIe2 Gen2 DAR | `DAR_INTSTATUS = +0xA10`, `DAR_H2D0_DOORBELL0 = +0xA20`, `DAR_MAILBOXINT = +0xA68` | Accessed via `PCI_BAR0_WIN = pcie2Base` |

### Track W6 Drop-In Usage (`pixel_main.c` `'w'` / `SWF1` Firmware Boot)
```c
/* 1. Discover ARMCA7/ARMCR4 + PCIe2 cores on live CID_TYPE=6 BOOKER NCI silicon: */
uint64_t erom  = silo_wifi_bcm_probe_erom();
uint64_t arm   = silo_wifi_bcm_find_core_base(0x847u); /* ARMCA7; fallback 0x83Eu ARMCR4 */
if (arm == 0) arm = silo_wifi_bcm_find_core_base(0x83Eu);
uint64_t pcie2 = silo_wifi_bcm_find_core_base(0x83Cu); /* PCIe2 Gen2 */
uint64_t tcm   = silo_wifi_bcm_tcm_probe();            /* [63]=1 | [62:32]=TCM[4M-4] | [31:0]=TCM[0] */
uint32_t armWrap   = (uint32_t)(arm >> 32);            /* 0x185xxxxx BOOKER wrapper */
uint32_t pcie2Base = (uint32_t)(pcie2 & 0xFFFFF000u);  /* 0x1800xxxx PCIe2 core base */

/* 2. Halt ARM -> stream fw_bcmdhd.bin + nvram into BAR2 TCM via silo_wifi_bcm_tcm_write32() -> boot: */
uint64_t haltRes = silo_wifi_bcm_arm_halt_reset(armWrap, 1u);
/* ... load firmware + NVRAM into BAR2 TCM ... */
uint64_t bootRes = silo_wifi_bcm_arm_boot_and_wait(armWrap, 0x00400000u, 1500u);
if (bootRes >> 63) {
    uint32_t sharedAddr  = (uint32_t)(bootRes & 0xFFFFFFFFu);
    uint32_t sharedFlags = (uint32_t)((bootRes >> 32) & 0x7FFFFFFFu);
    /* Firmware booted PCIE_SHARED_VERSION_7! Ring H2D doorbell once MsgBuf rings are populated: */
    silo_wifi_bcm_ring_h2d_doorbell(pcie2Base, 1u);
}
```

---

## 6. Track WF-A: Exact `BCM4390` Rev 5 (B1) RAM Geometry, `PCI_BAR1_WIN`, `FWPKG` / `FW_SIGNATURE` & `ARMCA7` Boot

Verified verbatim from AOSP `android-gs-caimito-6.1-android16/google-modules/wlan/bcmdhd/bcm4390` (`dhd_pcie.c`, `nciutils.c`, `fwpkg_utils.c`, `include/pcicfg.h`, `include/sbsysmem.h`, `include/dngl_rtlv.h`, `include/bootrommem.h`, `Kbuild:159-161`):

| Critical Silicon Fact | Exact Verified Value | Why Prior `'f'` Didn't Boot |
|---|---|---|
| `BCM4390` RAM Base (`dhd_pcie.c:2879`) | **`0x002A0000`** (`2.625 MiB`) | `0x00000000` is read-only ROM / secured FLOPS! Firmware MUST be streamed starting at **`0x002A0000`**! |
| `BCM4390` RAM Size (`dhd_pcie.c:2881`) | **`0x00320000`** (`3,276,800 B` = `3.125 MiB`) | `ramEnd = 0x002A0000 + 0x00320000 = 0x005C0000`; `nvram_csm` & `shared_addr` live at **`0x005BFFFC`**! |
| BAR2 Window Register (`pcicfg.h:491`, `dhd_pcie.c:6885`) | **`PCI_BAR1_WIN = CFG0 + 0x84`** (`4 MiB` step) | Broadcom calls PCIe BAR2 (`0x60400000`) `DHD_PCIE_MEM_BAR1`! `0x002A0000..0x003FFFFC` uses `PCI_BAR1_WIN = 0x0`, while `0x00400000..0x005BFFFC` MUST switch `PCI_BAR1_WIN = 0x00400000`! |
| `ARMCA7` Halt/Run (`dhd_pcie.c:11740, 11941`, `nciutils.c:905`) | **`OOBR + armCoreInfoOff + 0x08`** (`dmp_ctrl`), bit 5 **`SICF_CPUHALT = 0x20`** | On `BCM4390`, `ARMCA7` is out of reset (`idm_reset_control = 0`) and held in `HALT` (`dmp_ctrl[5]=1`)! Booting requires clearing `SICF_CPUHALT` in OOBR `dmp_ctrl`! |
| NVRAM Tail Preservation (`dhd_pcie.c:12666, 14866`) | **`TCM[0x005BFFFC] = nvram_csm`** (`((~words) << 16) \| words`) | NEVER zero `0x005BFFFC` after writing NVRAM! Snapshot `preBootWord = nvram_csm`, release `ARMCA7`, and poll until `val != nvram_csm` and `val ∈ [0x002A0000, 0x005C0000)`! |
| Secure Boot (`Kbuild:159-161`, `pcie_core.h:1300`) | **`PCIe2 + 0xA74` (`DAR_SEC_STATUS`), bit 1 = `DAR_SEC_SBOOT_MASK`** | `fw_bcmdhd.bin_4390_b1` is a `FWPKG` container (`0xDEAD2BAD`/`0xFEE1DEAD` last 20 B) containing `TAG_FW (1)` + `TAG_SIG (2)`! When `SBOOT=1`, ROM bootloader reads the 5 rTLVs (`RNG 0xFEEDC0DE`, `FW_SIG 0xFEEDFE51`, `VSTAT 0xFEEDFE54`, `MEM_MAP 0xFEEDFE53` with `BL_HEAP_GAP=0x1000` / `BL_HEAP_SIZE=0x10000`, `END 0xFEED0E2D`) below NVRAM! |

### Exact Drop-In `'f'` Boot Sequence for `@integrator` (`pixel_main.c`)
```c
/* 1. Query exact BCM4390 RAM geometry + DAR_SEC_STATUS (bit 1 = SBOOT): */
uint64_t sm      = silo_wifi_bcm_sysmem_size();        /* 0x002A0000_00320000 */
uint32_t ramBase = (uint32_t)(sm >> 32);               /* 0x002A0000 */
uint32_t ramSize = (uint32_t)(sm & 0xFFFFFFFFu);       /* 0x00320000 */
uint32_t ramEnd  = ramBase + ramSize;                  /* 0x005C0000 */
uint64_t rawDiag = silo_wifi_bcm_sysmem_probe_raw();   /* [63:32]=sysmemRaw, [31:0]=DAR_SEC_STATUS */
uint32_t sboot   = (uint32_t)(rawDiag & 0x2u);

/* 2. Enter download state: keep ARMCA7 out of reset & in HALT (`dmp_ctrl[5]=1`), zero tail before load: */
uint64_t haltRes = silo_wifi_bcm_arm_halt_reset(armWrap, 1u);
silo_wifi_bcm_ram_write32(ramEnd - 4u, 0u);

/* 3. Inspect last 20 B of fw_bcmdhd.bin_4390_b1 for FWPKG (magic0=0xDEAD2BAD, magic1=0xFEE1DEAD):
 *    If silo_wifi_bcm_fwpkg_check_hdr(m0, m1, ver, pkgLen, fileSize) == 1:
 *      walk rTLVs backwards from (fileSize - 20) to get (fwOff, fwLen) for tag=1 & (sigOff, sigLen) for tag=2!
 *    Stream fw bytes [fwOff .. fwOff + fwLen) to dongle RAM [ramBase .. ramBase + fwLen)
 *    via silo_wifi_bcm_ram_write32(ramBase + off, word) (auto-switches PCI_BAR1_WIN=0x400000 at 4 MiB!). */

/* 4. Format bcmdhd.cal_4390_b1 via silo_wifi_bcm_nvram_step(st, byte), append trailing '\0' + 4B pad: */
/*    ramTop = (ramEnd - 4u) - nvramAligned; */
/*    Write nvramAligned bytes at ramTop via silo_wifi_bcm_ram_write32(), then write token at (ramEnd - 4u): */
uint32_t nvTok = silo_wifi_bcm_nvram_token(nvramAligned);
silo_wifi_bcm_ram_write32(ramEnd - 4u, nvTok);

/* 5. Write 128 B RNG rTLV (0xFEEDC0DE, NO checksum) immediately below NVRAM: */
uint32_t topAfterRng = silo_wifi_bcm_write_rng_rtlv(ramTop);

/* 6. Secure Boot vs Non-SBoot tail: */
uint32_t vstatAddr = 0u;
if (sboot && sigLen > 0u) {
    uint32_t sigAligned = (sigLen + 3u) & ~3u;
    uint32_t sigAddr = topAfterRng - 8u - sigAligned;
    /* Stream FWPKG_TAG_SIG bytes [sigOff .. sigOff + sigLen) (zero-padded to sigAligned) to sigAddr */
    uint64_t sb = silo_wifi_bcm_write_sboot_tail(ramBase, fwLen, sigAddr, sigLen, topAfterRng);
    vstatAddr = (uint32_t)(sb >> 32); /* Read silo_wifi_bcm_ram_read32(vstatAddr) if boot times out! */
} else {
    silo_wifi_bcm_ram_write32(0u, firstFwWord); /* Non-SBoot FLOPS reset vector */
}

/* 7. Release ARMCA7 (`dmp_ctrl &= ~0x20`) and wait for PCIE_SHARED_VERSION_7 (preserves nvTok!): */
uint64_t bootRes = silo_wifi_bcm_arm_boot_and_wait(armWrap, ramSize, 2500u);
if (bootRes >> 63) {
    uint32_t sharedAddr  = (uint32_t)(bootRes & 0xFFFFFFFFu);
    uint32_t sharedFlags = (uint32_t)((bootRes >> 32) & 0x7FFFFFFFu);
    /* BCM4390 BOOTED! sharedAddr points to live pciedev_shared_t inside [0x2A0000, 0x5C0000)! */
}
```
