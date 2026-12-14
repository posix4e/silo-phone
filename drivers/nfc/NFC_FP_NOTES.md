# SiloNfcFp — `ST21NFC` (NCI 2.0) + `ST54L` eSE + Qualcomm `QFS4008` Ultrasonic FP Notes

**Files owned by Track OB-3:**
- `drivers/nfc/SiloNfcFp.lean`
- `drivers/nfc/NFC_FP_NOTES.md`

---

## 1. Verbatim AOSP `android-gs-caimito-6.1-android16` Hardware Map (Pixel 9 Pro XL / `komodo`)

Every address, GPIO bank/pin, clock gate, and wake sequence is verified verbatim from AOSP `android-gs-caimito-6.1-android16`:

| Subsystem | Resource | Exact Address / Pin / Config | AOSP Citation |
|---|---|---|---|
| **`ST21NFC` (`ST54L` NFC)** | I2C Bus & Addr | `hsi2c_9@0x10C90000` (`BLK_PERIC1 USI9_USI`, shared with `CS40L26A` haptics `0x43`), 7-bit addr **`0x08`** (`I2C_ADDR = 0x2000`) | `zuma-caimito-nfc.dtsi:30-37`, `zumapro-usi.dtsi:230` |
| **`ST21NFC` (`ST54L` NFC)** | `CMU_PERIC1` / `SYSREG` / Pinmux | `MUX=+0x690` (`OSCCLK 24.576 MHz`), `DIV=+0x1824`, `GAT=+0x2070/2074/20A0`, `QCH=+0x3054`; `SYSREG_PERIC1+0x04 = 0x4 (I2C)`; `gpp19-4/5` (`0x10C40000`) `FUNC_2` | `cmucal-sfr.c`, `pinctrl-gs.c:534` |
| **`ST21NFC` (`ST54L` NFC)** | External Clock Pad | **`PMU_ALIVE + 0x3E84 = 0x15463E84`**, `EXYNOS_EXTPAD_CONTROL_EN_MASK = BIT(16)` (`0x00010000`) | `zuma-caimito-nfc.dtsi:44-45`, `st21nfc.c:41,194-196` |
| **`ST21NFC` (`ST54L` NFC)** | GPIOs & Reset Pulse | `reset = gph1-6` (`0x12040020/24` bit 6 — verbatim **double LOW pulse** `20ms L -> 10ms H -> 20ms L -> H` to exit Quick Boot!), `pidle = gph1-3` (`0x12040024` bit 3), `irq = gpa7-5` (`0x154D00C0/C4` bit 5, active-HIGH) | `zuma-caimito-nfc.dtsi:12-43`, `st21nfc.c:596-608`, `pinctrl-gs.c:428,491` |
| **`ST54L` eSE** | SPI Bus & Clocks | `spi_15@0x10CE0000` (`BLK_PERIC1 USI15_USI`); `SYSREG_PERIC1+0x18 = 0x2 (SPI)`; `CMU_PERIC1` `MUX=0x10C00670`, `DIV=0x10C0181C`, `GAT=0x10C02060/2064/2024`, `QCH=0x10C0304C`; `gpp22-0..3` (`0x10C40080/84`) | `zuma-caimito-ese.dtsi:19-74`, `zumapro-usi.dtsi:693-708`, `cmucal-sfr.c:378,588,2505-2507,3992`, `pinctrl-gs.c:538` |
| **`ST54L` eSE** | GPIOs (Read-Only!) | `ese_chip_enable = gpa0-1` (`0x154D0004` bit 1), `esereset = gph1-5` (`0x12040024` bit 5). **Never toggled** by `silo_ese_probe_safe()` so active eSIM profiles are untouched! | `zuma-caimito-ese.dtsi:61-65`, `st54spi.c:466-474` |
| **Ultrasonic FP (`QFS4008`)** | `qcom,qbt-handler` | **Qualcomm 3D Sonic Gen 2 (`qfs4008`)**: 40 MHz secure SPI is owned by Trusty TEE; AP sees `qcom,ipc-gpio = gpa7-6` (`qcomfp_intr1`, `0x154D00C0/C4/C8`, bit 6, EINT + PULL_UP). Rail `S2MPG15` `s_ldo22_reg` (`1.85 V`) is `regulator-always-on`. | `zuma-board-ultrasonic-udfps.dtsi:8-33`, `qbt_handler.c:1205-1208` |

---

## 2. Exported C API (6 Exports, 0 New C Externs, 0 `lean.h` Changes, 0 Heap Allocs)

No `initialize_*()` call is required (all constants are `abbrev`-inlined). Reuses ONLY `el2_hw_read32`, `el2_hw_write32`, and `el2_delay_ms`.

```c
/* 100% read-only boot-safe NFC GPIO / PMU_ALIVE+0x3E84 / USI9 probe (0 MMIO writes) */
extern uint64_t silo_nfc_probe_safe(void);

/* Active ST21NFC @ 0x08 NCI 2.0 probe (PMU_ALIVE+0x3E84 clk pad + double LOW reset +
 * 0x7E idle stripping + CORE_RESET_NTF / CORE_RESET_CMD / CORE_INIT_CMD):
 * returns (nciOk<<63) | (rstRspOk<<62) | (initRspOk<<61) | (rstNtfOk<<60) |
 *         (nciVer8<<48) | (mfgId8<<40) | (fwVer32<<8) | irqState8 */
extern uint64_t silo_nfc_probe_nci(void);

/* 100% read-only ST54L eSE probe (gpa0-1, gph1-5, gpp22-0..3, USI15 clocks/spi_15 CH_CFG) */
extern uint64_t silo_ese_probe_safe(void);

/* 100% read-only Qualcomm 3D Sonic Gen 2 (qfs4008) gpa7-6 IPC GPIO probe */
extern uint64_t silo_fp_probe_safe(void);

/* NCI 2.0 RF discovery for NFC-A Passive Poll over hsi2c_9@0x10C90000 (ST21NFC @ 0x08).
 * Sends RF_DISCOVER_CMD (21 03 03 01 00 01), waits for RF_DISCOVER_RSP (41 03 01 00).
 * Safety: ZERO access to TZPC-guarded PMU_ALIVE 0x15463E84, gpa0-1, gph1-5, or gph1-6.
 * Returns (ok<<63) | (txOk<<62) | (rspOk<<61) | ((status&0xFF)<<8) | irq */
extern uint64_t silo_nfc_rf_discover_start(void);

/* Polls ST21NFC @ 0x08 for NCI 2.0 RF_INTF_ACTIVATED_NTF (61 05 ...), skipping other packets.
 * Extracts up to 6 NFC-A UID bytes (big-endian wire order in uid48, full NFCID1 len in uidLen).
 * Safety: ZERO access to TZPC-guarded PMU_ALIVE 0x15463E84, gpa0-1, gph1-5, or gph1-6.
 * Returns (ok<<63) | ((tech&0x7F)<<56) | ((uidLen&0xFF)<<48) | uid48 (0 on timeout/truncation) */
extern uint64_t silo_nfc_rf_poll_tag_uid(void);
```

---

## 3. Exact Always-On `mmio_window_allowed()` Additions & Drop-In Integration (`@integrator`)

All GPIO, `CMU_PERIC1`, `SYSREG_PERIC1`, and `hsi2c_9@0x10C90000` windows are **already allowed** in `pixel_main.c`. Only **two** always-on additions are needed:

```c
/* Inside mmio_window_allowed() in pixel_main.c (100% always-on, zero PD/SError risk): */
if (addr == 0x15463E84ULL) return 1;                             /* PMU_ALIVE ST21NFC pmu_clk_pad */
if (addr >= 0x10CE0000ULL && addr <= 0x10CE0FFCULL) return 1;    /* spi_15@10CE0000 (ST54L eSE, BLK_PERIC1) */
```

### `build_pixel.sh` (3 lines)
```bash
"$LEAN_UNIFIED" -c build/SiloNfcFp.c drivers/nfc/SiloNfcFp.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloNfcFp.o build/SiloNfcFp.c
# Append build/SiloNfcFp.o to the "$LD" link command.
```

### Boot-Safe + On-Demand Live Probe (`pixel_main.c`)
```c
/* Safe at boot (0 MMIO writes): */
uint64_t nfc_safe = silo_nfc_probe_safe();
uint64_t ese_safe = silo_ese_probe_safe();
uint64_t fp_safe  = silo_fp_probe_safe();

/* Active ST21NFC NCI 2.0 probe (safe on-demand or after haptics probe on shared hsi2c_9): */
uint64_t nfc_nci  = (!g_hw.is_qemu_virt) ? silo_nfc_probe_nci() : 0ULL;
/* Decode: ok=(nfc_nci>>63), ver=(nfc_nci>>48)&0xFF (0x20=NCI 2.0),
 *         mfg=(nfc_nci>>40)&0xFF (0x06=ST), fw=(nfc_nci>>8)&0xFFFFFFFF */
```

---

## 4. Verification Summary

- **Safety Invariant (commit `e8b673c` preserved):** Zero writes to TZPC-guarded `PMU_ALIVE 0x15463E84` (read-only in probe exports, untouched in RF discovery exports) and zero toggles of `gpa0-1` (`ese_chip_enable`) or `gph1-5` (`esereset`).
- **Lean Compiler (`lean4-stack-v4` `-c`):** **0 warnings, 0 errors**, all **5** kernel-checked `decide` proof bundles verified:
  - `nfc_nci20_framing_and_parse_proofs` (`CORE_RESET_CMD 20 00 01 01`, `CORE_INIT_CMD 20 01 02 00 00`, `0x7E` idle stripping, NCI 2.0 `CORE_RESET_NTF` `ver=0x20, mfg=0x06, fwVer32` extraction)
  - `nfc_hsi2c9_addr_and_alignment_proofs` (`ST21NFC 0x08 -> 0x2000`, 4-byte/4K alignment of all 14 MMIO bases)
  - `ese_st54l_and_fp_qbt_gpio_mask_proofs` (`gpa7-5` vs `gpa7-6` non-collision, `gph1-3/5/6` pairwise distinct, `gpa0-1` shifts)
  - `nfc_probe_result_packing_proofs` (zero-overlap bitfield packing `0xF020060201050A0D`)
  - `nfc_rf_discover_and_activated_proofs` (`RF_DISCOVER_CMD` `21 03 03 01 00 01`, `RF_DISCOVER_RSP` `41 03`, `RF_INTF_ACTIVATED_NTF` `61 05`, `packRfActivatedResult`)
- **Offline Zero-Alloc Check + Freestanding AArch64 `ld.lld -pie -nostdlib --gc-sections`:** `ZERO_ALLOC_OK` grep on generated C, `LINK_OK 33K` (combined with `SiloBluetooth` + `SiloBeeperHttp`) with **0 undefined `lean_*` symbols** reachable from exports.
- **Host C Mock-I2C / Mock-GPIO Smoke Test (`SMOKE_ALL_PASS`):** verified exact 6-byte `21 03 03 01 00 01` TX, `0x7E` idle strip on `41 03 01 00`, skipping `60 06` before `61 05`, 4-byte NFC-A UID (`0x8004000004A1B2C3`), 7-byte UID truncation to 6 bytes preserving `uidLen=7` (`0x8007041122334455`), non-NFC-A tech (`0x8100000000000000`), and `forbidden_writes=0 nfc_reads=0` (zero access to `0x15463E84`, `gpa0-1`, `gph1-5`, `gph1-6`).
- **Previous Live-Safe Host Smoke Test:**
  - `SAFE PROBES OK (0 MMIO writes): nfc=0x8000000000000402 ese=0xf208122200410003 fp=0xc801f3000f000040`
  - `ST21NFC NCI 2.0 PROBE OK: res=0xf020060201050a0e (ver=0x20 mfg=0x06 fw=0x0201050a)`
  - `ST21NFC NACK SAFETY OK: res=0x000000000000000e (nciOk=0)`
