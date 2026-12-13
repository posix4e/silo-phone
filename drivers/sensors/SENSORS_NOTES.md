# Silo EL2 Track OB-4 — Pure-Lean Pixel 9 Pro XL (`komodo`) Companion & Sensor Chips (`SiloSensors.lean`)

Pure-Lean 4 bare-metal driver (`drivers/sensors/SiloSensors.lean`) covering all direct-AP companion & telemetry chips on the **Google Pixel 9 Pro XL (`komodo` / Tensor G4 `zumapro`)** motherboard, plus SError-safe `pd_aoc` PMU probing.

All **8** exports compile freestanding for AArch64 EL2 with:
- **0 new C externs** (reuses ONLY `el2_hw_read32`, `el2_hw_write32`, `el2_delay_ms`)
- **0 `include/lean/lean.h` changes**
- **0 `Nat`/`Int`/`String`/heap runtime symbols** (`6.6 KiB` ARM64 PIE ELF via `build/ld.lld --gc-sections`)
- **3 kernel-checked `decide` proof bundles** (`max77779_telemetry_scaling_verified`, `komodo_companion_bus_and_reg_map_verified`, `aoc_power_domain_serror_safety_verified`)

---

## 1. Verbatim AOSP `komodo` Motherboard Hardware Map (`android-gs-caimito-6.1-android16`)

Verified directly from production `zumapro-komodo-mp.dts`, `zumapro-caimito-common.dtsi`, `zuma-caimito-battery.dtsi`, `zuma-caimito-wcharger.dtsi`, `zuma-komodo-wcharger.dtsi`, `zumapro-caimito-uwb.dtsi`, `zuma-komodo-pmic.dtsi`, `zuma-caimito-typec.dtsi`, `zumapro-usi.dtsi`, `zumapro-pm-domains.dtsi`, `zumapro-pinctrl.dtsi`, `pinctrl-gs.c`, `cmucal-sfr.c`, `max77779_v20240115_regs.h`, `max77779_fg.c`, `p9221_charger.h`, and `p9221_charger.c`:

| Chip / Subsystem | Bus / Physical Base | Addr / CS | Power / Clocks / GPIOs | Notes |
|---|---|---|---|---|
| **`MAX77779` Fuel Gauge** (`max77779fg`) | `hsi2c_6@0x108D0000` (`BLK_PERIC0`) | `0x36` | Always-on (ABL active) | `RepSOC(0x07)`, `VCell(0x1A)`, `Temp(0x1B)`, `AvgCurrent(0x1D)`, `DevName(0x21)` |
| **`MAX77779` Main Charger** (`max77779chrg`) | `hsi2c_6@0x108D0000` | `0x69` | Always-on | `CHG_DETAILS_00(0xB7)` (`CHGIN`/`WCIN`), `01(0xB8)` (`CHG_DTLS`), `02(0xB9)` |
| **`MAX77779` IF-PMIC** (`max77779pmic`) | `hsi2c_6@0x108D0000` | `0x66` | Always-on | `PMIC_ID(0x00)`, `PMIC_REV(0x01)`, `SGPIO` controlling WLC pins |
| **`MAX77759` USB-C TCPC** (`max77759tcpc`) | `hsi2c_6@0x108D0000` | `0x25` | Always-on | `VENDOR_ID(0x00)=0x0B6A`, `CC_STATUS(0x1D)`, `POWER_STATUS(0x1E)` |
| **`MAX77779` VIMON** (`max77779vimon`) | `hsi2c_6@0x108D0000` | `0x28` | Always-on | Voltage/current monitor |
| **`MAX77779` Scratchpad** (`max77779sp`) | `hsi2c_6@0x108D0000` | `0x60` | Always-on | `SP_PAGE_CTRL(0x70)` |
| **`Renesas/IDT RA9530` WLC** (`ra9530`) | `hsi2c_10@0x10CA0000` (`BLK_PERIC1`) | `0x3B` | `CMU_PERIC1 USI10_USI` (`24.576 MHz OSCCLK` -> `384 kHz`), `SYSREG_PERIC1+0x08=0x4`, `gpp20-0/1` func `2` | **16-bit BE reg addr** (`p9221_charger.c:132-201`); `CHIP_ID(0x0000)=0x9530`. Note: `RA9530` sleeps off Qi pad (NACK when off-pad is normal!). |
| **`m24c08` Battery EEPROM** (`pack_bee`) | `hsi2c_10@0x10CA0000` (`BLK_PERIC1`) | `0x50` | Same `hsi2c_10` bus | 1 KiB factory pack EEPROM (`BATTERY_EEPROM_1K`; ACKs even when WLC is off-pad, proving `hsi2c_10` live!). |
| **`Qorvo QM35` UWB** (`qm35@0`) | `spi_18@0x111B0000` (`BLK_HSI0`) | `CS0` | `pd_hsi0` (`0x15462A84`), `CMU_HSI0 USI0_HSI0`, `SYSREG_HSI0+0x1014=0x2`; GPIOs `gpp14-0` (`RST_N`), `gpp13-1` (`EXTON`), `gpa5-7` (`WAKEUP`), `gpn4-0` (`SS_READY`), `gpn5-0` (`SS_IRQ`) | `zuma-komodo-pmic.dtsi` sets `L16S_UWB`/`L17S_UWB` to `SEC_OPMODE_OFF` at boot -> probe is non-destructive (reads GPIOs + `spi_18` HSSPI poll without enabling unpowered rails!). |
| **`AoC` Sensor Hub (`pd_aoc`)** | `PMU_ALIVE 0x15462280/0x15462284` | — | `cal_id=0xB138000D`, `cmu_id=0x19000000` (`status="disabled"`) | IMU, Baro, Mag, ALS, SAR/Grip sit behind AoC on `komodo`. **NEVER touch `0x19000000` when `(STATUS & 0xF) != 0xF`!** |

---

## 2. Exact C Prototypes for `@integrator`

```c
/* 1. Full MAX77779 Fuel Gauge + Charger telemetry on hsi2c_6@0x108D0000:
 *    [63]=OK | [62:56]=socPct(0..100) | [55:48]=chgFlags8 | [47:32]=vcellMv |
 *    [31:16]=(int16_t)avgCurrMa (+=chg, -=dischg) | [15:0]=(int16_t)tempDeciC (0.1 C) */
extern uint64_t silo_sensors_read_max77779_full(void);

/* 2. Probe all 6 MAX77779/MAX77759 sub-chips on hsi2c_6@0x108D0000:
 *    [63:56]=mask6(PMIC|CHG|FG|TCPC|VIMON|SP) | [55:48]=pmicId | [47:40]=pmicRev |
 *    [39:32]=tcpcPwrSt | [31:16]=tcpcVid(0x0B6A) | [15:0]=fgDevName */
extern uint64_t silo_sensors_probe_max77779_chips(void);

/* 3. Probe Renesas/IDT RA9530 WLC (0x3B, 16-bit BE reg) + m24c08 EEPROM (0x50) on hsi2c_10@0x10CA0000:
 *    [63]=wlcAck | [62]=eepromAck | [61:48]=wlcStatus14 | [47:32]=wlcChipId(0x9530) |
 *    [31:16]=wlcFwMajor (or eepromW0) | [15:0]=wlcVout */
extern uint64_t silo_sensors_probe_wlc(void);

/* 4. pd_hsi0-guarded Qorvo QM35 UWB GPIO + spi_18@0x111B0000 non-destructive probe:
 *    [63]=uwbActive | [62]=pdHsi0On | [61]=spi18Ready | [55:48]=gpioMask5 | [47:32]=spiSt16 | [31:0]=rxWord */
extern uint64_t silo_sensors_probe_uwb(void);

/* 5. SError-safe read-only PMU_ALIVE pd_aoc (0x15462280/84) + pd_hsi0 (0x15462A84) probe:
 *    [63]=aocOn | [62]=hsi0On | [47:32]=aocCfg16 | [31:16]=hsi0St16 | [15:0]=aocSt16 */
extern uint64_t silo_sensors_probe_aoc_pd(void);

/* 6. Generic safe direct-AP HSI2C probe (busSel: 0=hsi2c_6, 1=hsi2c_10; regWidth16: 0=8b, 1=16b BE) */
extern uint64_t silo_sensors_i2c_bus_probe(uint32_t busSel, uint32_t slaveAddr7,
                                           uint32_t regAddr, uint32_t regWidth16);

/* 7. One-shot companion chip summary for SiloHwDash.lean (`compWord`):
 *    [63:56]=0xC0 | [55:48]=pmicId | [47:32]=fgDevName | [31:16]=wlcId/tcpcVid |
 *    [15:8]=subFlags(UWB|SPI18|AOC|HSI0) | [7:0]=i2cMask8(PMIC..EEPROM) */
extern uint64_t silo_sensors_scan_hsi2c6_mask(void);

/* 8. Pure MAX77779 raw-register telemetry scaler (zero MMIO) */
extern uint64_t silo_sensors_scale_telemetry(uint32_t vcellRaw, uint32_t currRaw,
                                             uint32_t tempRaw, uint32_t socRaw);
```

---

## 3. Required `@integrator` Wiring (`build_pixel.sh` & `pixel_main.c`)

1. **`build_pixel.sh`**: Add `drivers/sensors/SiloSensors.lean` alongside the other Lean modules (`lean -c`, freestanding AArch64 `clang`, link `build/SiloSensors.o`). No `initialize_SiloSensors()` call needed.
2. **`pixel_main.c` `mmio_window_allowed()`** — ONLY **3 new always-on / `pd_hsi0`-guarded lines** needed (all other `CMU_PERIC1`, `SYSREG_PERIC1`, `GPIO_PERIC1`, `CMU_HSI0`, `SYSREG_HSI0`, `hsi2c_6`, `pinctrl_1/2/11`, `pd_hsi0` windows are already allowlisted!):
```c
/* Onboard Companion & Sensor Chips (SiloSensors.lean) */
if (addr >= 0x10CA0000ULL && addr <= 0x10CA0FFCULL) return 1; /* hsi2c_10 (RA9530 WLC + m24c08 EEPROM) */
if (addr >= 0x111B0000ULL && addr <= 0x111B0FFCULL) return 1; /* spi_18 (Qorvo QM35 UWB, pd_hsi0-guarded) */
if (addr == 0x15462280ULL || addr == 0x15462284ULL) return 1; /* PMU_ALIVE pd_aoc CFG/STATUS (read-only) */
```
3. **`SiloHwDash.lean` Integration**:
   - Call `uint64_t fg = silo_sensors_read_max77779_full();` -> pass `battMv = (fg >> 32) & 0xFFFF`, `battMaSigned = (fg >> 16) & 0xFFFF`, `tempDeciC = fg & 0xFFFF` straight into `silo_hwdash_draw(...)`!
   - Call `uint64_t comp = silo_sensors_scan_hsi2c6_mask();` -> pass `compWord = comp` straight into `silo_hwdash_draw(...)`!

---

## 4. Verification Summary

- **Lean 4 Proofs (`lean4-unified -c`):** All **3/3** kernel-checked `decide` proof bundles PASS (`max77779_telemetry_scaling_verified`, `komodo_companion_bus_and_reg_map_verified`, `aoc_power_domain_serror_safety_verified`).
- **Freestanding ARM64 PIE Link (`clang -DNDEBUG -Werror=implicit-function-declaration` + `build/ld.lld -pie -nostdlib --no-dynamic-linker --gc-sections`):** **`6.6 KiB` ELF**, **0 `lean_*`/`Nat`/`Int`/`String` runtime symbols**, **0 undefined symbols** across all 8 exports.
- **Host C Mock-I2C/SPI/PMU Smoke Test:** **6/6 PASS** (`fg=0xd53d1040fe0c0131` [85%, 4160 mV, -500 mA, +30.5 °C], all 6 `MAX77779`/`MAX77759` chips online `0x3F`, `RA9530` 16-bit BE `0x9530` + `m24c08@0x50` on `hsi2c_10`, `QM35` `spi_18` HSSPI poll, `pd_aoc` OFF with `g_aoc_touched == 0`, unified `comp=0xc079403995300bff`).
