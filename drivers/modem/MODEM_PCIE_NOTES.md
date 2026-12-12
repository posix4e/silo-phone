# Silo EL2 Track 5 + Track M2 — Pure-Lean Exynos 5400 5G Modem Power-On (`s5910` SPMI + `s5100` GPIOs), PCIe0 & Hardware S2MPU v9 DMA Cage (`komodo` / Tensor G4)

Pure Lean 4 (zero Linux, zero `Nat`/`Int`/`String` runtime symbols, zero heap allocations, zero new C externs, zero changes to `include/lean/lean.h`) bare-metal **Tensor G4 `pcie_0` (`BLK_HSI1`)** + **Samsung Exynos 5400 5G Modem** + **`s5910` DCXO Clock Buffer (MIPI SPMI Bit-Bang)** + **S2MPU v9 Least-Privilege Hardware DMA Cage** driver for **Google Pixel 9 Pro XL (`komodo` / `zumapro`)**.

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
| **`PCIE0 DBI` + iATU** | `0x12400000` | `0x381000` | RC DBI (`+0x004` CMD, `+0x018` BusNum, `+0x0A0` TLS=Gen1, `+0x710` 1-lane, `+0x80C` 1-lane, `+0x890` EQ off `0x12000`, `+0x8BC` `DBI_RO_WR_EN`), Outbound iATU Region 0 at **`DBI + 0x300000` = `0x12700000..0x12700018`** |
| **`PCIE0 CFG0` Outbound** | `0x40FFE000` | `0x2000` | Mapped to BDF `1:0.0` (Exynos 5400 EP): `+0x00` `VID:DID` (`0x144D:...`), `+0x08` Class/Rev, `+0x10` BAR0 |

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

All 6 kernel-checked theorems in `SiloModemPcie.lean` are proved with zero `sorry`:
1. **`modem_cage_never_exposes_el2_ram`** (universal proof): for ANY `(dmaBase, dmaSize)` and ANY `pa ∈ [0x80000000, 0x82000000)`, `modemCagePageProt = 0`.
2. **`modem_cage_bounds_and_isolation_exact`** (`by decide`): end-to-end 2-level S2MPU v9 walk proving EL2 kernel, Vault, OLED FB (`0xFAC00000`), and adjacent pages resolve to `0` (`NO_ACCESS`), while `[0x90000000, 0x90200000)` resolves to `3` (`RW`).
3. **`pcie0_and_s2mpu_offsets_valid`** (`by decide`).
4. **`samsung_exynos5400_vid_decode_exact`** (`by decide`).
5. **`s5910_spmi_framing_and_parity_exact`** (`by decide`): proves MIPI SPMI odd parity, `s5910@5` 13-bit `EXT_WRITEL (0x0A61)` & `EXT_READL (0x0A70)` command frames, and all 4 `on_seq` + 3 `off_seq` 9-bit data frames.
6. **`s5400_gpio_bank_addresses_and_bar0_exact`** (`by decide`): proves all `zumapro` S5400 / `s5910` GPIO bank addresses (`gpa3`, `gpa7`, `gpp8`, `gpp12`, `gpp16`, `gpp21`) and PCIe `BAR0` size + `log2` decoding.

---

## 5. Integration Guide for `@integrator` (`build_pixel.sh` & `pixel_main.c`)

### All 9 Exported C Prototypes (Zero New C Externs & Zero `lean.h` Changes!)
Verified with `lean -c`, freestanding AArch64 `clang -Werror=implicit-function-declaration`, `ld64.lld -pie -nostdlib --gc-sections` (**16 KiB ELF, 0 errors, 0 `Nat`/`Int`/`String` symbols, 0 heap runtime required**), and host end-to-end SPMI + S5400 + PCIe0 smoke test:

```c
/* Exported from drivers/modem/SiloModemPcie.lean (all 6 prior + 3 Track M2 exports) */
extern uint64_t silo_modem_probe_safe(void);
extern uint64_t silo_modem_build_cage_smpt_word(uint64_t gb, uint64_t wordIdx,
                                                uint64_t dmaBasePhys, uint64_t dmaSizeBytes);
extern uint64_t silo_modem_s2mpu_cage_with_smpt(uint64_t dmaBasePhys, uint64_t dmaSizeBytes,
                                                uint64_t smptPa, uint32_t allow);
extern uint64_t silo_modem_s2mpu_cage(uint64_t dmaBasePhys, uint64_t dmaSizeBytes, uint32_t allow);
extern uint64_t silo_modem_power_on_s5400(void);
extern void*    silo_modem_power_off_s5400(void);
extern uint64_t silo_modem_pcie0_bringup(uint32_t pulseCpOn);
extern uint64_t silo_modem_pcie0_probe_ep(void);
extern uint32_t silo_modem_pcie0_read_cfg(uint32_t regOff);
```

### Drop-in `'M'` / `'L'` / Radio UI Integration (`pixel_main.c`)
- **Default boot:** Keep 100% read-only (`silo_modem_probe_safe()` + `silo_modem_s2mpu_cage(0x90000000ULL, 0x00200000ULL, 0u)`).
- **USB `'M'` / Radio UI `WAKE MODEM` (`pulseCpOn = 1`):**
  ```c
  /* Existing S2MPU 2 MiB cage arming stays identical! */
  modem_word = silo_modem_pcie0_bringup(1u); /* runs silo_modem_power_on_s5400() -> PERST# -> Gen1 x1 LTSSM! */
  uint64_t ep_info = silo_modem_pcie0_probe_ep(); /* (classRev32 << 32) | bar0Size32 (0 if not L0) */
  /* Decode on L0 (stage == 0x06):
   *   ltssm     = (modem_word >> 48) & 0xFF;  // 0x11 = S_L0
   *   bar0_log2 = (modem_word >> 40) & 0xFF;  // e.g. 20 = 1 MiB
   *   base_cls  = (modem_word >> 32) & 0xFF;
   *   did       = (modem_word >> 16) & 0xFFFF;
   *   vid       =  modem_word        & 0xFFFF; // 0x144D = Samsung
   * Decode on timeout (stage == 0x05):
   *   s5910_lpm = (modem_word >> 40) & 0xFF;   // reg 0x20E readback
   *   s5910_par = (modem_word >> 36) & 0x1;    // readback parity OK
   *   s5910_ack = (modem_word >> 32) & 0xF;    // 4-step on_seq ACK mask (0xF = all 4 OK!)
   *   gpa5_now  =  modem_word        & 0x7;    // [0]=PS_HOLD, [1]=CP2AP_WAKE, [2]=CP_ACTIVE
   */
  ```
- **USB `'L'` / Radio UI `LOCK MODEM`:**
  ```c
  (void)silo_modem_power_off_s5400(); /* cleanly powers off S5400 + s5910 LPM + snaps S2MPU_HSI1 to DENY ALL! */
  s2mpu_mode = 0u;
  ```
- **Optional QEMU Pre-Flight Mocks (`el2_hw_read32` when `g_hw.is_qemu_virt`):**
  Existing mocks in `pixel_main.c:1666-1673` already keep `silo_modem_pcie0_bringup(0)` and `silo_modem_power_on_s5400()` fast (`el2_delay_ms` is a 0-cycle no-op in QEMU). Add **`if (addr == 0x12700004ULL) return 0x80000000u;`** (`PCIE0 iATU OB0 ENABLE`, identical to `0x13700004ULL` for Wi-Fi PCIe1) so `silo_modem_pcie0_bringup(0)` passes the `IATU_CR2[31]` enable poll in QEMU!
