# Silo EL2 Track 5 + Track M2 + Track M3-A — Pure-Lean Exynos 5400 5G Modem Power-On, PCIe0 BAR0/BAR2, Boot ROM SHMEM/MSI, `SIM/eSIM` & S2MPU v9 DMA Cage (`komodo` / Tensor G4)

Pure Lean 4 (zero Linux, zero `Nat`/`Int`/`String` runtime symbols, zero heap allocations, zero new C externs, zero changes to `include/lean/lean.h`) bare-metal **Tensor G4 `pcie_0` (`BLK_HSI1`)** + **Samsung Exynos 5400 (`144D:A5A5`) 5G Modem** + **`s5910` DCXO Clock Buffer (MIPI SPMI Bit-Bang)** + **BAR0/BAR2 Mapping + Boot ROM SHMEM/MSI Handshake + S2MPU v9 Least-Privilege Hardware DMA Cage** driver for **Google Pixel 9 Pro XL (`komodo` / `zumapro`)**.

Verified verbatim against AOSP `android-gs-caimito-6.1-android16`:
- `kernel/devices/google/zumapro/dts/zumapro-pcie.dtsi` (`pcie_0@12100000`, `pmu-offset = <0x3ec4>`)
- `kernel/devices/google/zumapro/dts/zumapro-board-cp-s5400-sit.dtsi` (`s5910_bb`, `s5910@5` `on_seq`/`seq`, `cpif` S5400 GPIOs)
- `kernel/devices/google/zumapro/dts/zumapro-board-pcie.dtsi` (`perst-delay-us = <18000>`)
- `kernel/devices/google/zumapro/dts/zumapro-board-pcie-cp-s5400-a1.dtsi` (`num-lanes = <2>`, `use-sysmmu = "true"`)
- `kernel/devices/google/zumapro/dts/zumapro-pm-domains.dtsi` (`pd_hsi1@15462B00`, disabled -> `BLK_HSI1` always-on)
- `kernel/devices/google/zuma/dts/zuma-s2mpu.dtsi` (`s2mpu_s0_hsi1@12090000`, `always-on;`)
- `kernel/devices/google/caimito/dts/zuma-caimito-pmic.dtsi` (confirms `VSYS_PWR_MODEM` is battery-direct `VSYS` into Exynos 5400's internal PMIC — **no `S2MPG14`/`S2MPG15` ACPM regulators needed for S5400 power-on!**)
- `kernel/google-modules/radio/samsung/s5400/modem_ctrl_s5100.c` (`power_on_cp`, `gpio_power_off_cp_with_s5910_on`, `gpio_power_offon_cp`, `gpio_power_off_cp`, `power_shutdown_cp`, `register_pcie`, `s5100_poweron_pcie`)
- `kernel/google-modules/soc/gs/drivers/misc/s5910/s5910.c` (`s5910_turn_on_sequence`, `s5910_shutdown_sequence`, `s5910_check_lpm_mode`)
- `kernel/google-modules/soc/gs/drivers/spmi/spmi_bit_bang.c` (MIPI SPMI bit-bang arbitration, SSC, odd parity, `EXT_WRITEL = 0x30`, `EXT_READL = 0x38`)
- `kernel/google-modules/soc/gs/drivers/pci/controller/dwc/{pcie-exynos-rc.h,pcie-exynos-rc.c,pcie-exynos-zuma-rc-cal.c}`
- `kernel/google-modules/soc/gs/drivers/pinctrl/gs/pinctrl-gs.c` (`zumapro_pin_alive`, `zumapro_pin_far`, `zumapro_pin_hsi1`, `zumapro_pin_peric0`, `zumapro_pin_peric1`)
- `kernel/google-modules/soc/gs/drivers/soc/google/cal-if/zuma/cmucal-sfr.c` (`CMU_HSI1 = 0x12000000`)

---

## 1. Verified Tensor G4 `BLK_HSI1` / `PCIE0` Physical Memory Map

| Region | Physical Base | Size | Role / Source |
|---|---:|---:|---|
| **`PMU_ALIVE` `HSI1_STATUS`** | `0x15462B04` | 4 B | `pd_hsi1@15462B00 + 0x04` (always-on status read) |
| **`PMU_ALIVE` `PCIE0_PHY_CTRL`** | `0x15463EC4` | 4 B | `pmu-offset = 0x3ec4`; bit 0 = `1` releases PCIe0 PHY isolation (written via EL3 `SMC_CMD_PRIV_REG = 0x82000504` per `pcie-exynos-rc.c:401`) |
| **`CMU_HSI1`** | `0x12000000` | `0x8000` | PCIe0 clock gates: `0x2050` (AS_APB_PHY), `0x2068` (DBI_ACLK), `0x206C` (MSTR_ACLK), `0x2070` (SLV_ACLK), `0x2074` (DRV_APB), `0x208C` (PHY_REFCLK), `0x2090` (UDBG_PCLK), `0x2094` (PHY_APB), `0x2098` (PHY_WRAP) |
| **`SYSREG_HSI1`** | `0x12020000` | `0x2000` | PCIe0 sharability (`+0x704`) & sub-ctrl (`zumapro-pcie.dtsi`) |
| **`s2mpu_s0_hsi1`** | `0x12090000` | `0x10000` | S2MPU v9 DMA Firewall (`always-on;`, `VER=0x90000000`, `CTX=8` live-verified on silicon!) |
| **`PCIE0 ELBI`** | `0x12100000` | `0x2000` | `APP_LTSSM_ENABLE (+0x54)`, `DEVICE_TYPE (+0x80)`, `RDLH_LINKUP (+0x2C8, [5:0]=0x11 L0)`, `SOFT_RESET (+0x3A4)`, `QCH_SEL (+0x3A8)`, `APP_REQ_EXIT_L1_MODE (+0x3BC)`, `DBI_L1_EXIT_DIS (+0x1078)`, `PMA_RST (+0x1400..08)` |
| **`PCIE0 SOC`** | `0x12110000` | `0x5000` | External PLL / TCXO PHY input clock select (`+0x4004`) |
| **`PCIE0 PCS`** | `0x12120000` | `0x5000` | PCS PHY settings (`+0x100`, `+0x104`, `+0x154`, `+0x174..7C`, `+0x190`) |
| **`PCIE0 UDBG`** | `0x12130000` | `0xD000` | External PLL control (`+0xC700`, `+0xC710`), `EXT_PLL_LOCK` (`+0xC704` bit 3), ch0 clear (`+0xC800[6:5]=0`) |
| **`PCIE0 PHY`** | `0x12140000` | `0x3000` | Gen3 2-lane PMA common/lane calibration + `PLL_LOCK` (`+0x0A80` bit 0) + clock ungate (`+0x032C`) |
| **`PCIE0 DBI` + iATU** | `0x12400000` | `0x381000` | RC DBI (`+0x004` CMD, `+0x018` BusNum, `+0x020` MEM Base/Lim `0x40F04000`, `+0x024` Prefetch disabled `0x0000FFF0`, `+0x0A0` TLS=Gen1, `+0x710` 1-lane, `+0x80C` 1-lane, **`+0x820..+0x830` MSI Controller**, `+0x890` EQ off `0x12000`, `+0x8BC` `DBI_RO_WR_EN`), Unrolled iATU at **`DBI + 0x300000`**: **OB0 (`0x12700000`, CFG0)**, **IB0 (`0x12700100`, SHMEM)**, **OB1 (`0x12700200`, BAR0 MEM)**, **OB2 (`0x12700400`, BAR2/BAR4 MEM)** |
| **`PCIE0 DBI2`** | `0x12500000` | `0x1000` | RC BAR0/BAR1/ROM mask registers (`+0x10`, `+0x14`, `+0x30`) — cleared to `0` so inbound DMA from Exynos 5400 is never blocked by RC BARs! |
| **`PCIE0 BAR0/BAR2` MEM** | `0x40000000` | `0x00FE0000` | Outbound MEM window strictly below `CFG0` (already mapped Device-nGnRnE in `g_el2_mmu_l1[1]`): **`BAR0 = 0x40000000`** (`64 KiB`, live-verified on silicon! `+0x0000` AP2CP Doorbell, `+0x9200` `print_doorbell_region` diag), **`BAR2 = 0x40400000`** (optional secondary slot) |
| **`PCIE0 CFG0` Outbound** | `0x40FFE000` | `0x2000` | Mapped to BDF `1:0.0` (Exynos 5400 EP `144D:A5A5`): `+0x00` `VID:DID`, `+0x04` `CMD`, `+0x08` Class/Rev, `+0x10..+0x24` BAR0..BAR5, **`+0x50..+0x5C` EP MSI Capability** |

---

## 2. Verified Exynos 5400 & `s5910` SPMI GPIO Map (`zumapro-board-cp-s5400-sit.dtsi` + `pinctrl-gs.c`)

**ZERO new `mmio_window_allowed()` entries are needed in `pixel_main.c`!** All 5 GPIO controllers (`pinctrl_0`, `pinctrl_2`, `pinctrl_8`, `pinctrl_11`, `pinctrl_12`) are ALREADY allowlisted in `pixel_main.c`!

| Signal | Pin | Controller & Base (`mmio_window_allowed`) | Bank Offset | `CON` / `DAT` Addr | Direction / Role |
|---|---|---|---:|---:|---|
| `S5910_SPMI_CLK` | `gpa3-2` | `pinctrl_0` (`GPIO_ALIVE` `0x154D0000`, line 1034) | `+0x60` | `0x154D0060` / `0x154D0064` (bit 2) | Out/In (bit-banged SPMI CLK) |
| `S5910_SPMI_DAT` | `gpa3-3` | `pinctrl_0` (`GPIO_ALIVE` `0x154D0000`, line 1034) | `+0x60` | `0x154D0060` / `0x154D0064` (bit 3) | Bidir (bit-banged SPMI DAT) |
| `CP2AP_CP_WRST_N` | `gpa7-3` | `pinctrl_0` (`GPIO_ALIVE` `0x154D0000`, line 1034) | `+0xC0` | `0x154D00C0` / `0x154D00C4` (bit 3) | Input (CP warm-reset status) |
| `CP2AP_CP_PS_HOLD` | `gpa5-0` | `pinctrl_2` (`GPIO_FAR_ALIVE` `0x154E0000`, line 1091) | `+0x00` | `0x154E0000` / `0x154E0004` (bit 0) | Input (CP PMIC power held) |
| `CP2AP_WAKEUP` | `gpa5-1` | `pinctrl_2` (`GPIO_FAR_ALIVE` `0x154E0000`, line 1091) | `+0x00` | `0x154E0000` / `0x154E0004` (bit 1) | Input (Modem -> AP wake) |
| `CP2AP_PHONE_ACTIVE` | `gpa5-2` | `pinctrl_2` (`GPIO_FAR_ALIVE` `0x154E0000`, line 1091) | `+0x00` | `0x154E0000` / `0x154E0004` (bit 2) | Input (Exynos 5400 CP active) |
| `PCIE0_PERST#` | `gph0-0` | `pinctrl_8` (`GPIO_HSI1` `0x12040000`, line 1067) | `+0x00` | `0x12040000` / `0x12040004` (bit 0) | Output (`0`=reset, `1`=released) |
| `AP2CP_PM_WRST_N` | `gpp8-3` | `pinctrl_11` (`GPIO_PERIC0` `0x10840000`, line 1055) | `+0x100` | `0x10840100` / `0x10840104` (bit 3) | Output (`1`=CP PMIC released) |
| `AP2CP_CP_PWR_ON` | `gpp12-2` | `pinctrl_11` (`GPIO_PERIC0` `0x10840000`, line 1055) | `+0x180` | `0x10840180` / `0x10840184` (bit 2) | Output (**LATCHED HIGH = 1** while CP is on!) |
| `AP2CP_NRESET_N` | `gpp12-3` | `pinctrl_11` (`GPIO_PERIC0` `0x10840000`, line 1055) | `+0x180` | `0x10840180` / `0x10840184` (bit 3) | Output (`1` = out of reset) |
| `AP2CP_WAKEUP` | `gpp16-0` | `pinctrl_11` (`GPIO_PERIC0` `0x10840000`, line 1055) | `+0x220` | `0x10840220` / `0x10840224` (bit 0) | Output (AP -> Modem wake) |
| `AP2CP_DUMP_NOTI` | `gpp16-1` | `pinctrl_11` (`GPIO_PERIC0` `0x10840000`, line 1055) | `+0x220` | `0x10840220` / `0x10840224` (bit 1) | Output (`0` = normal boot, `1` = dump) |
| `AP2CP_PDA_ACTIVE` | `gpp16-2` | `pinctrl_11` (`GPIO_PERIC0` `0x10840000`, line 1055) | `+0x220` | `0x10840220` / `0x10840224` (bit 2) | Output (`1` = AP awake) |
| `AP2CP_CP_WRST_N` | `gpp16-3` | `pinctrl_11` (`GPIO_PERIC0` `0x10840000`, line 1055) | `+0x220` | `0x10840220` / `0x10840224` (bit 3) | Output (`1` = warm reset released) |
| `AP2CP_PARTIAL_RST_N` | `gpp21-6` | `pinctrl_12` (`GPIO_PERIC1` `0x10C40000`, line 1065) | `+0x40` | `0x10C40040` / `0x10C40044` (bit 6) | Output (`1` = normal run) |

---

## 3. Track M2: Exact AOSP `s5910` Clock Buffer + `Exynos 5400` Power-On / Power-Off Sequence

### Why Track 5's Initial Pulse Timed Out at Stage `0x05` (`LTSSM=0x00`)
In AOSP `s5400/modem_ctrl_s5100.c` (`CONFIG_CP_WRESET_WA=n`, verified in `s5400/Kconfig`):
1. **`AP2CP_CP_PWR_ON` (`gpp12-2`) MUST STAY LATCHED HIGH (`1`)** — pulsing it back to `0` immediately turned off the Exynos 5400's internal PMIC!
2. **`AP2CP_PM_WRST_N` (`gpp8-3`), `AP2CP_CP_WRST_N` (`gpp16-3`), and `AP2CP_PARTIAL_RST_N` (`gpp21-6`)** MUST all be driven HIGH (`1`) in the exact `gpio_power_offon_cp` sequence (`AP2CP_DUMP_NOTI = 0` for normal boot).
3. **The `s5910@5` external DCXO clock buffer** on the bit-banged MIPI SPMI bus (`gpa3-2` CLK, `gpa3-3` DAT) must be taken out of Low-Power Mode (`0x211=0x47`, `0x236=0x0E`, `0x215=0x7F`, `0x20E=0x00`) so the Exynos 5400 baseband receives its reference clock!
4. **PCIe0 Gen1 x1 Boot ROM mode** (`s5100_poweron_pcie(..., LINK_MODE_MIN_SPEED_BOOTING)` + `pcie-exynos-rc.c:3570-3666`) requires `udbg+0xC800[6:5]=0`, EQ off (`dbi+0x890=0x12000`), `perst-delay-us = 18000` (`delayMs 20`), `APP_REQ_EXIT_L1_MODE |= 0x11`, and 1-lane DWC RC configuration (`PORT_LINK_CONTROL[21:16]=1`, `LINK_WIDTH_SPEED_CONTROL[12:8]=1`) after `>= 200 ms` CP wake settle.

### Implemented Sequence in `silo_modem_power_on_s5400()`
1. Set `gpa7-3` (`CP2AP_CP_WRST_N`) = input, `PCIE0_PERST#` (`gph0-0`) = `0`, `AP2CP_PDA_ACTIVE` = `1`, `AP2CP_DUMP_NOTI` = `0`, `AP2CP_PARTIAL_RST_N` = `1`.
2. `gpio_power_off_cp_with_s5910_on`: `AP2CP_WAKEUP` = `1` (`10 ms`) -> `0`, `AP2CP_NRESET_N` = `0`.
3. **Pure-Lean MIPI SPMI Bit-Bang `s5910` `on_seq` (`SID = 5`, `EXT_WRITEL = 0x30` + `EXT_READL = 0x38` verify, 3 retries per reg, ~10–20 µs APB read-paced half-period):**
   - `0x0211 <- 0x47`, `0x0236 <- 0x0E`, `0x0215 <- 0x7F`, `0x020E <- 0x00` (LPM off), followed by `0x020E` LPM check readback.
4. `AP2CP_CP_WRST_N` = `0`, `AP2CP_CP_PWR_ON` = `0` (`30 ms`), `AP2CP_PM_WRST_N` = `0` (`50 ms`).
5. `gpio_power_offon_cp`: `AP2CP_PM_WRST_N` = `1` (`10 ms`) -> `AP2CP_CP_PWR_ON` = `1` (`10 ms`, **LATCHED HIGH**) -> `AP2CP_NRESET_N` = `1` (`10 ms`) -> `AP2CP_CP_WRST_N` = `1`.
6. Bounded poll (`>= 200 ms`, up to `250 ms`) on `gpa5[2:0]` (`CP_PS_HOLD`, `CP2AP_WAKEUP`, `CP2AP_PHONE_ACTIVE`).
7. Returns `(gpioAfter <<< 32) | statusFlags`:
   - `[63:32]` = 13-bit GPIO snapshot (`[32]=PS_HOLD`, `[33]=CP2AP_WAKE`, `[34]=CP_ACTIVE`, `[35]=CP2AP_WRST_N`, `[36]=PERST#`, `[37]=PM_WRST_N`, `[38]=CP_PWR_ON`, `[39]=NRESET_N`, `[40]=AP2CP_WAKE`, `[41]=DUMP_NOTI`, `[42]=PDA_ACTIVE`, `[43]=CP_WRST_N`, `[44]=PARTIAL_RST_N`)
   - `[31:24]` = `0x54` marker, `[23:17]` = poll iters, `[16]` = `s5910` LPM parity OK, `[15:8]` = `s5910` reg `0x20E` byte (`0x00` = LPM off), `[7:4]` = `s5910` 4-step ACK/verify mask (`0xF` = all 4 OK), `[3:1]` = `gpa5[2:0]`, `[0]` = `1`.

### Implemented Sequence in `silo_modem_power_off_s5400()`
1. Safely disables `APP_LTSSM_ENABLE = 0` (only if `PCIE0_PHY_CTRL[0] == 1`) and asserts `PCIE0_PERST# = 0`.
2. Drives `AP2CP_NRESET_N = 0` (`50 ms`), runs `s5910` `off_seq` (`0x215 <- 0x0F`, `200 ms`, `0x20E <- 0x04` LPM on, `0x240 <- 0x10`).
3. Runs `gpio_power_off_cp` (all `AP2CP_*` outputs cleanly de-asserted to `0`).
4. Snaps `s2mpu_s0_hsi1@0x12090000` immediately back to strict `DENY ALL`!

---

## 4. Hardware S2MPU v9 Least-Privilege DMA Cage & Machine-Checked Proofs

Recommended Track M3 Modem DMA / SHMEM physical cage base: **`MODEM_DMA_BASE = 0x84200000`** (`2 MiB`, `[0x84200000, 0x84400000)`) — Non-Secure DRAM reachable by Tensor G4 PCIe DMA, strictly disjoint from EL2 kernel/Vault RAM (`[0x80000000, 0x82000000)`), Wi-Fi 7 BCM4390 DMA (`[0x84000000, 0x84200000)`), and OLED FB (`[0xFA000000, 0xFC000000)`).

All **9 kernel-checked theorems** (2 universal + 7 `decide`) in `SiloModemPcie.lean` are proved with zero `sorry`:
1. **`modem_cage_never_exposes_el2_ram`** (universal proof): for ANY `(dmaBase, dmaSize)` and ANY `pa ∈ [0x80000000, 0x82000000)`, `modemCagePageProt = 0`.
2. **`modem_cage_never_exposes_wifi_dma`** (universal proof): for ANY `(dmaBase, dmaSize)` and ANY `pa ∈ [0x84000000, 0x84200000)`, `modemCagePageProt = 0`.
3. **`modem_cage_bounds_and_isolation_exact`** (`by decide`): end-to-end 2-level S2MPU v9 walk for `[0x90000000, 0x90200000)`.
4. **`modem_dma_84200000_cage_and_wifi_isolation_exact`** (`by decide`): end-to-end 2-level S2MPU v9 walk proving `[0x84200000, 0x84400000)` gets `RW (3)` (GB 2, 64K SMPT words `132..135 = 0xDDDDDDDD`), while EL2 RAM, Wi-Fi DMA `[0x84000000, 0x84200000)`, OLED FB, and adjacent pages ALL resolve to `NO_ACCESS (0)`!
5. **`s5400_bar_window_and_boot_stage_exact`** (`by decide`): proves `BAR0 (0x40000000, 64 KiB)` and `BAR2 (0x40400000, 4 MiB)` lie strictly inside `[0x40000000, 0x40FE0000]` (below `CFG0 = 0x40FFE000`), verifies `DBI2` / `iATU IB0/OB1/OB2` / `MSI` / `gpa0` / `gph1` / `msi_reg_type` offsets, and verifies `decodeBootStage5400` (`0x0041`, `0x3FFF`, `0xFFFF`).
6. **`pcie0_and_s2mpu_offsets_valid`** (`by decide`).
7. **`samsung_exynos5400_vid_decode_exact`** (`by decide`).
8. **`s5910_spmi_framing_and_parity_exact`** (`by decide`): proves MIPI SPMI odd parity, `s5910@5` 13-bit `EXT_WRITEL (0x0A61)` & `EXT_READL (0x0A70)` command frames, and all 4 `on_seq` + 3 `off_seq` 9-bit data frames.
9. **`s5400_gpio_bank_addresses_and_bar0_exact`** (`by decide`): proves all `zumapro` S5400 / `s5910` GPIO bank addresses (`gpa3`, `gpa7`, `gpp8`, `gpp12`, `gpp16`, `gpp21`) and PCIe `BAR0` size + `log2` decoding.

---

## 5. Track M3-A: Exynos 5400 Boot ROM (`struct msi_reg_type`), Doorbell & `SIM_DET` Hardware Topology

### Exynos 5400 Boot ROM Handshake (`modem_ctrl.h:13-71`, `s51xx_pcie.c:442-498`, `pcie-exynos-rc.c:3419-3463`)
- **`BAR0` (`0x40000000`, `64 KiB` live-verified on `144D:A5A5`)**:
  - `+0x0000`: AP2CP PCIe Doorbell (`pci_db_addr = <0x0>`; `INT_AP2CP_MSG = 0x0001`, `INT_AP2CP_PCIE_LINK_ACK = 0x4000`)
  - `+0x9200..+0x927C`: `print_doorbell_region` Boot ROM diagnostic registers (`modem_ctrl_s5100.c:146-152`)
- **Inbound SHMEM / MSI (`struct msi_reg_type` at `shmemPhys = 0x84200000`)**:
  - Once `silo_modem_setup_inbound_shmem(0x84200000, 0x84200000, 0x200000)` arms RC MSI (`DBI + 0x820/0x824 = 0x84200000`, `DBI + 0x828 = 0xF1`, `DBI + 0x82C = 0xFFFFFF0E`) and EP MSI Capability (`CFG0 + 0x50..0x5C`), the Exynos 5400 Boot ROM writes `struct msi_reg_type` directly into our S2MPU-caged DRAM at `0x84200000`:
    - `+0x00` `msi_data`, `+0x04` `msi_check`, `+0x08` `err_report`
    - `+0x10` **`boot_stage`** (`bit 0 = ROM`, `bit 6 = PCI_WAIT_DOORBELL`, `bit 11 = PBL_DONE`, `0x3FFF = BL1_DOWNLOAD_DONE`, `0xFFFF = DONE`)
    - `+0x14` `img_addr_lo`, `+0x18` `img_addr_hi`, `+0x1C` `img_size`, `+0x20` `otp_version`
    - `+0x30` `flag_cafe`, `+0x34` `sub_boot_stage`, `+0x38` `db_loop_cnt`, `+0x3C` `db_received`, `+0x40` `boot_size`

### `SIM_DET` vs `eSE/eSIM` on Pixel 9 Pro XL (`komodo` / `s5400`)
- Verified against `zumapro-board-cp-s5400-sit.dtsi` & `modem_ctrl_s5100.c:717`: there is **NO AP-side `gpio_sim_det` pin** on `komodo` (`ds_detect` is a software module parameter). Physical nano-SIM tray detect is wired directly to the Exynos 5400 baseband (queried via baseband `SIT_GET_SIM_STATUS` once CP IPC is online).
- AP-side **eSE/eSIM (`ST54L`)** GPIOs (`zuma-caimito-ese.dtsi:64-68`) ARE on always-on AP banks and are live-read by `silo_modem_probe_sim_det()`:
  - `gpa0-1` (`0x154D0004` bit 1): `ese_chip_enable-gpio` (`pinctrl_0`, already allowlisted!)
  - `gph1-5` (`0x12040024` bit 5): `esereset-gpio` (`pinctrl_8`, already allowlisted!)

---

## 6. Integration Guide for `@integrator` (`build_pixel.sh` & `pixel_main.c`)

### All 15 Exported C Prototypes (Zero New C Externs & Zero `lean.h` Changes!)
Verified with `lean -c`, freestanding AArch64 `clang -Werror=implicit-function-declaration`, `ld.lld -pie -nostdlib --no-dynamic-linker --gc-sections` (**21 KiB ELF, 0 errors, 0 `Nat`/`Int`/`String` symbols, 0 heap allocations**), and host C end-to-end smoke test across all 15 exports:

```c
/* Exported from drivers/modem/SiloModemPcie.lean (9 prior + 6 Track M3-A exports) */
extern uint64_t     silo_modem_probe_safe(void);
extern uint64_t     silo_modem_build_cage_smpt_word(uint64_t gb, uint64_t wordIdx,
                                                    uint64_t dmaBasePhys, uint64_t dmaSizeBytes);
extern uint64_t     silo_modem_s2mpu_cage_with_smpt(uint64_t dmaBasePhys, uint64_t dmaSizeBytes,
                                                    uint64_t smptPa, uint32_t allow);
extern uint64_t     silo_modem_s2mpu_cage(uint64_t dmaBasePhys, uint64_t dmaSizeBytes, uint32_t allow);
extern uint64_t     silo_modem_power_on_s5400(void);
extern lean_obj_res silo_modem_power_off_s5400(void);
extern uint64_t     silo_modem_pcie0_bringup(uint32_t pulseCpOn);
extern uint64_t     silo_modem_pcie0_probe_ep(void);
extern uint32_t     silo_modem_pcie0_read_cfg(uint32_t regOff);
/* Track M3-A: BAR0/BAR2, Boot ROM Doorbell/MSI Probe, SIM/eSIM Probe & Inbound SHMEM */
extern uint64_t     silo_modem_pcie0_enum_bars(void);
extern uint32_t     silo_modem_read_bar0(uint32_t off);
extern lean_obj_res silo_modem_write_bar0(uint32_t off, uint32_t val);
extern uint64_t     silo_modem_probe_bootrom(void);
extern uint64_t     silo_modem_probe_sim_det(void);
extern uint64_t     silo_modem_setup_inbound_shmem(uint64_t shmemPhys, uint64_t pciBase, uint64_t sizeBytes);
```

### Required `mmio_window_allowed()` Updates in `pixel_main.c`
Add/expand these 3 lines alongside existing `PCIE0` windows (`pixel_main.c:2649-2651`):
```c
    if (addr >= 0x12400000ULL && addr <= 0x12400FFCULL) return 1; /* PCIE0 DBI + MSI (existing) */
    if (addr >= 0x12500000ULL && addr <= 0x12500FFCULL) return 1; /* NEW: PCIE0 DBI2 BAR masks */
    if (addr >= 0x12700000ULL && addr <= 0x127005FCULL) return 1; /* EXPAND (was 0x127001FC): iATU OB0/IB0/OB1/OB2 */
    if (addr >= 0x40000000ULL && addr <= 0x40FBFFFCULL) return 1; /* NEW: PCIE0 BAR0/BAR2 outbound MEM (already Device in L1[1]) */
    if (addr >= 0x40FFE000ULL && addr <= 0x40FFEFFCULL) return 1; /* PCIE0 CFG0 (existing) */
```

### Drop-in `'M'` / `'L'` / `SMD1` Integration (`pixel_main.c`)
- **Default boot:** Keep 100% read-only (`silo_modem_probe_safe()`, `silo_modem_probe_sim_det()`, and `silo_modem_s2mpu_cage(0x84200000ULL, 0x00200000ULL, 0u)`).
- **USB `'M'` / `SMD1` Modem Bring-Up (`MODEM_DMA_BASE = 0x84200000ULL`, `2 MiB`):**
  ```c
  /* 1. Build 8 KiB 64K SMPT for [0x84200000, 0x84400000), D-cache clean, arm S2MPU_HSI1 */
  for (uint64_t w = 0; w < 2048ULL; w++)
      g_modem_smpt_64k[w] = (uint32_t)silo_modem_build_cage_smpt_word(2ULL, w, 0x84200000ULL, 0x00200000ULL);
  dcache_clean_range(g_modem_smpt_64k, sizeof(g_modem_smpt_64k));
  uint64_t mcage = silo_modem_s2mpu_cage_with_smpt(0x84200000ULL, 0x00200000ULL, (uint64_t)(uintptr_t)g_modem_smpt_64k, 1u);

  /* 2. Power on Exynos 5400 + train PCIe0 Gen1 x1 S_L0 */
  uint64_t modem_word = silo_modem_pcie0_bringup(1u);
  if (((modem_word >> 56) & 0xFFu) == 0x06u) {
      /* 3. Enumerate BAR0/BAR2, clear DBI2 masks, enable MEM|BM, program iATU OB1/OB2 */
      uint64_t bar_word = silo_modem_pcie0_enum_bars();
      /* 4. Zero SHMEM + arm RC/EP MSI + 1:1 inbound DMA into S2MPU-caged 0x84200000 */
      uint64_t shmem_word = silo_modem_setup_inbound_shmem(0x84200000ULL, 0x84200000ULL, 0x00200000ULL);
      /* 5. Probe live Boot ROM doorbell/diag/MSI & SIM/eSIM GPIOs */
      uint64_t br_word  = silo_modem_probe_bootrom();
      uint64_t sim_word = silo_modem_probe_sim_det();
      /* Read Exynos 5400 Boot ROM struct msi_reg_type at 0x84200000 after D-cache invalidate! */
  }
  ```
- **USB `'L'` / Radio UI `LOCK MODEM`:**
  ```c
  (void)silo_modem_power_off_s5400(); /* cleanly powers off S5400 + s5910 LPM + snaps S2MPU_HSI1 to DENY ALL! */
  ```
- **Optional QEMU Pre-Flight Mocks (`el2_hw_read32` when `g_hw.is_qemu_virt`):**
  Add iATU enable-bit readbacks so `enum_bars` and `setup_inbound_shmem` pass cleanly in QEMU:
  ```c
  if (addr == 0x12700004ULL || addr == 0x12700104ULL ||
      addr == 0x12700204ULL || addr == 0x12700404ULL) return 0x80000000u; /* PCIE0 iATU CR2 ENABLE */
  if (addr == 0x40FFE050ULL) return 0x00800005u; /* EP 64-bit MSI Cap ID 0x05 */
  if (addr == 0x40000000ULL) return 0x00000000u; /* Exynos 5400 BAR0 Doorbell */
  if (addr == 0x40009200ULL) return 0x54000001u; /* Exynos 5400 BAR0 Boot ROM diag0 */
  ```
