# SiloAudio — Pure Lean 4 Dual CS35L41 Smart Amps + DTMF/Ringtone Notes (`komodo` / Pixel 9 Pro XL)

Bare-metal, zero-allocation Cirrus Logic **CS35L41** dual stereo speaker amplifier driver (`spi_19@0x111C0000`, **Left `@0` + Right `@1` -> `MASK=3`**) plus zero-AoC acoustic **DTMF keypad & ringtone cadence engine** for Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`).

- **Source**: `drivers/audio/SiloAudio.lean`
- **Compiler**: `lean -c` (`lean4-secret-handles`) + freestanding AArch64 `clang --target=aarch64-unknown-none-elf -ffreestanding -nostdinc -I include -DNDEBUG -Werror=implicit-function-declaration` → **0 errors, 0 warnings, 0 `Nat`/`Int`/`String` symbols, 0 heap runtime required** (`ld64.lld -flavor gnu -pie -nostdlib --gc-sections` across all **9** exported symbols → **9.2 KiB** standalone ARM64 PIE ELF).
- **Kernel-Checked Proofs (`decide`)**: **7** theorem suites verifying CS35L41 10-byte SPI READ/WRITE framing (`read_flag_mask = 0x80` + 16-bit pad), `CS35L41`/`CS35L41R` chip IDs, `komodo` 3.5 A boost peak current code (`0x36`), `spi_19` & `CS35L41` 4-byte register alignment, ITU-T Q.23 DTMF dual-frequency uniqueness across all 12 dialer keys (`Fin 12`), and **stereo CS modes (`MANUAL` `0x00` vs `AUTO_CS_MODE_FORCE_QUIESCE` `0x23` vs quiesce `0x01`), `ASPRX1/2` routing, `stereoDiagPack`, and strict RMW preservation of `gph2-3` (`CS40L26A` haptics reset)** (`cs35_stereo_cs_modes_and_rmw_safe`).

---

## 1. Root Cause of Wave 1 `MASK=1` & Stereo `MASK=3` Fix (Verbatim AOSP)

In Wave 1, Left `CS35L41` (`cs35l41_1@0`) came online (`0x035A40B2`, Rev B2), while Right `CS35L41` (`cs35l41_2@1`) did not answer (`MASK=1`). Inspection of verbatim AOSP `android-gs-caimito-6.1-android16` (`zuma-caimito-audio.dtsi:133-236`, `zumapro-ripcurrentpro-audio.dtsi:175-330`, `spi-s3c64xx.c:79-82,657-676,756-773,1066-1078`, `spi-s3c64xx-gs.h:34-38`, `dt-bindings/pinctrl/zuma.h`) identified the exact hardware cause:

1. **`S3C64XX_SPI_SLAVE_SEL` (`spi_19 + 0x0C`) Quiesced SCLK on `ampIdx = 1`**:
   - In `zuma-caimito-audio.dtsi`:
     - `cs35l41_1@0` (Left): native HW CS0 (`cs-gpios[0] = <0>`), **`samsung,spi-chip-select-mode = <0>` (`MANUAL_CS_MODE`)** → `SLAVE_SEL = 0x00000000` active, `0x00000001` idle.
     - `cs35l41_2@1` (Right): GPIO CS1 (`cs-gpios[1] = <&gpn1 0 GPIO_ACTIVE_LOW>`), **`samsung,spi-chip-select-mode = <2>` (`AUTO_CS_MODE_FORCE_QUIESCE`)** → `spi-s3c64xx.c:664-670` asserts `gpn1-0` LOW **and** writes **`SLAVE_SEL = 0x00000023` (`S3C64XX_SPI_SLAVE_NSC_CNT_2 (0x20) | S3C64XX_SPI_SLAVE_AUTO (0x02) | S3C64XX_SPI_SLAVE_SIG_INACT (0x01)`)**, then on deassert (`spi-s3c64xx.c:764-772`) drives `gpn1-0` HIGH **and** forces `SLAVE_SEL = 0x00000001` (`SIG_INACT`, clearing `AUTO`).
   - Wave 1 left `SLAVE_SEL = 0x00000001` (`SIG_INACT=1, AUTO=0`) during `ampIdx = 1` transfers, which quiesces the Exynos S3C64xx/USI-SPI master signal generator (`/* Quiesce the signals */`).
   - With `SLAVE_SEL = 0x00000023` + 1-byte `spi19XferByte` transfers while `gpn1-0` is held continuously LOW for all 10 bytes (80 SCLK cycles):
     - Right `cs35l41_2@1` receives a complete valid 10-byte CS35L41 SPI frame.
     - Left `cs35l41_1@0` NEVER collides on MISO or accepts spurious writes: even if HW CS0 auto-pulses per 1-byte FIFO burst, CS0 returns HIGH after 8 clocks (far short of CS35L41's 48-clock MISO drive / 80-clock write commit threshold).
     - `spi19CsDeassert 1` forces `SLAVE_SEL = 0x00000001` (`FORCE_QUIESCE`) before returning so subsequent Left `@0` transfers start cleanly quiesced.
2. **Exact Pinctrl `PUD` & `DRV` + Glitch-Free CS1 Init + Channel Routing**:
   - `gpn1-0` (`0x15060020..2C`): pre-loads `DAT = 1` (HIGH) before `CON = OUTPUT (1)`, sets `PUD = 0` (`EXYNOS_PIN_PULL_NONE`), sets `DRV = 1` (`ZUMA_PIN_DRV_X2` per `dt-bindings/pinctrl/zuma.h`).
   - `gph2-1` (`0x12040040..48`): sets `PUD[7:4] = 0` (`PULL_NONE`) and `CON`/`DAT` via proven RMW helpers (`rmwGph2Pin1*`) that **strictly preserve `gph2-3` (`CS40L26A` haptics reset)**.
   - `gpp6-3` (`0x108400C0..C8`): sets `PUD[15:12] = 0` (`PULL_NONE`) via RMW.
   - `probeAmp`: 2 ms LOW → 5 ms HIGH reset settle + 25 ms `OTP_BOOT_DONE` poll.
   - `initOneAmp`: verifies zero `OTP_BOOT_ERR`, reads/writes `PWR_CTRL1 = 0` (`GLOBAL_EN = 0` safe standby), configures `komodo` boost (`1.0 uH / 4 uF / 3.5 A`), `PLLSRC_SELF = 3` (`0x0813`), and routes `DAC_PCM1_SRC` to `0x08` (`ASPRX1`, Left) vs `0x09` (`ASPRX2`, Right, per `cirrus,right-channel-amp`).

---

## 2. Verified AOSP `android-gs-caimito-6.1-android16` Hardware Map

| Property | Verified Value | AOSP Reference |
|---|---|---|
| Amps / Compatible | Dual Cirrus Logic **`cs35l41_1` (`@0`, Left)** & **`cs35l41_2` (`@1`, Right)** (`"cirrus,cs35l41"`) | `zuma-caimito-audio.dtsi:155-235` |
| SPI Bus | `spi_19: spi@111C0000` (`BLK_HSI0 USI1_HSI0`, 4 KiB window, 64 B FIFO, `pd_hsi0` always-on) | `zumapro-usi.dtsi:47, 1146-1163` |
| SYSREG USI1 Mux | `SYSREG_HSI0` (`0x11020000`) + `0x1018` = **`0x11021018`** (`USI_SPI_SW_CONF = 0x2`) | `zumapro-usi.dtsi:1159-1160` |
| Clocks (`CMU_HSI0`) | `0x11000000`: MUX `+0x1018` (`SELECT=1` -> 24.576 MHz `OSCCLK_HSI0`), DIV `+0x1818` (`/1` -> 6.144 MHz SCLK), Gates `+0x20B0/+0x20F4/+0x20F8/+0x211C`, QCH `+0x30C8` | `cmucal-sfr.c` |
| Left Amp (`@0`) CS / Reset | Native HW CS0 (`MANUAL_CS_MODE`: `SLAVE_SEL = 0x00` active / `0x01` idle), Reset = **`gpp6-3`** (`0x108400C0..C8`, `ACTIVE_HIGH`, `PULL_NONE`) | `zuma-caimito-audio.dtsi:113-119,152,169,191` |
| Right Amp (`@1`) CS / Reset | GPIO CS1 = **`gpn1-0`** (`0x15060020..2C`, `ACTIVE_LOW`, `PULL_NONE`, `ZUMA_PIN_DRV_X2=1`) + **`AUTO_CS_MODE_FORCE_QUIESCE`** (`SLAVE_SEL = 0x23` active / `0x01` idle), Reset = **`gph2-1`** (`0x12040040..48`, `ACTIVE_HIGH`, `PULL_NONE`, strictly RMW-preserving `gph2-3`!) | `zuma-caimito-audio.dtsi:124-140,153,210,233`; `pinctrl-gs.c:440,492`; `zuma.h:13` |
| Power Rails | `VA-supply = <&s_bucka_reg>` (`S2MPG15_BUCKA`, **`regulator-always-on`**, `SEC_OPMODE_ON`), `VP-supply = <&V_SYS_dummy>` (always-on) — shared identically by BOTH Left & Right amps! | `zuma-caimito-audio.dtsi:171-172,212-213`; `zuma-pmic.dtsi:860-865` |
| Expected IDs | `DEVID` (`0x00`) = **`0x00035A40`** (`CS35L41`) or **`0x00035B40`** (`CS35L41R`); `REVID` (`0x04`) = `0xB2` | `cs35l41.h` |

---

## 3. `mmio_window_allowed()` Entries in `pixel_main.c`

**Zero new `mmio_window_allowed()` entries required!** Every register touched by `SiloAudio.lean` is already inside existing allowed windows in `pixel_main.c`:
- `0x11000000..0x11003FFC` (`CMU_HSI0`)
- `0x11021000..0x11021FFC` (`SYSREG_HSI0`)
- `0x111C0000..0x111C0FFC` (`spi_19`)
- `0x10840000..0x10840FFC` (`GPIO_PERIC0`, `gpp6-3` `CON/DAT/PUD` @ `0xC0..C8`)
- `0x12040000..0x12040FFC` (`GPIO_HSI1`, `gph2-1` `CON/DAT/PUD` @ `0x40..48`)
- `0x15060000..0x15060FFC` (`GPIO_CUSTOM_ALIVE`, `gpn1-0` `CON/DAT/PUD/DRV` @ `0x20..2C`)
- `0x10C90000..0x10C90FFC` (`hsi2c_9`, `CS40L26A@0x43`)

---

## 4. Exported C Prototypes (`pixel_main.c`) — All 9 Exports

**Zero new C externs and zero `include/lean/lean.h` changes** (reuses only `el2_hw_read32`, `el2_hw_write32`, `el2_delay_ms`).

```c
/* Pure-Lean 4 Dual CS35L41 Audio & DTMF Driver (drivers/audio/SiloAudio.lean) */
extern uint64_t silo_audio_probe(void);
extern uint64_t silo_audio_probe_amp(uint64_t ampIdx);
extern uint64_t silo_audio_probe_stereo_diag(void); /* NEW: (leftId32 << 32) | rightId32 */
extern uint64_t silo_audio_init(void);
extern uint64_t silo_audio_reg_read(uint64_t ampIdx, uint64_t reg);
extern uint64_t silo_audio_reg_write(uint64_t ampIdx, uint64_t reg, uint64_t val);
extern uint64_t silo_audio_dtmf_freqs(uint64_t key);
extern uint64_t silo_audio_dtmf_tone(uint64_t key);
extern uint64_t silo_audio_ringtone(uint64_t pattern);
```

### Boot Diagnostic Print Snippet (`pixel_main.c`)
```c
uint64_t aud = g_hw.is_qemu_virt ? silo_audio_probe() : silo_audio_init();
uint64_t aud_lr = silo_audio_probe_stereo_diag();
con_puts("Audio CS35L41 L/R  : ");
if (aud >> 32) {
    con_puts_col(FB_GREEN, "ONLINE MASK=");
    con_putdec(aud >> 32);
    con_puts(" L="); con_puthex(aud_lr >> 32);
    con_puts(" R="); con_puthex(aud_lr & 0xFFFFFFFFULL);
    con_puts("\n");
} else {
    con_puts_col(FB_AMBER, "ERR L="); con_puthex(aud_lr >> 32);
    con_puts(" R="); con_puthex(aud_lr & 0xFFFFFFFFULL); con_puts("\n");
}
```
Expected live silicon output:
`Audio CS35L41 L/R  : ONLINE MASK=3 L=0x035a40b2 R=0x035a40b2`

---

## 5. Verification Log

- **Lean -> C**: `lean -c` (`lean4-secret-handles`) cleanly checked all **7** `decide` proof bundles (`cs35_spi_read_write_framing`, `cs35_devid_and_komodo_boost_exact`, `all_spi19_offsets_aligned`, `all_cs35l41_regs_aligned`, `dtmf_all_12_keys_valid_and_distinct`, `dtmf_standard_reference_pairs`, `cs35_stereo_cs_modes_and_rmw_safe`).
- **Freestanding AArch64 Compile & Link**: `clang --target=aarch64-unknown-none-elf -ffreestanding -nostdinc -O2 -fpie -mstrict-align -I ../../include -DNDEBUG -Werror=implicit-function-declaration` (0 warnings/errors, 0 `Nat`/`Int`/`String`) + `ld64.lld -flavor gnu -pie -nostdlib --gc-sections` across all 9 exports → **9.2 KiB** PIE ELF.
- **Host C Dual-CS35L41 Smoke Test (5/5 PASS)**:
  - Strictly modeled Exynos `SLAVE_SEL == 0x01` SCLK quiesce + non-overlapping CS0/CS1 + `gph2-3` haptics RMW assertions:
  - `silo_audio_probe()` = `0x00000003035a40b2` (`MASK=3`)
  - `silo_audio_probe_stereo_diag()` = `0x035a40b2035a40b2` (and `0x035a40b2035b40b0` with asymmetric Right ID)
  - `silo_audio_init()` = `0x00000003035a40b2`, verified `ASPRX1 (0x08)` Left, `ASPRX2 (0x09)` Right, `PLLSRC_SELF (0x0813)`, `PWR_CTRL1 = 0`, `komodo` boost registers, `gpn1-0` (`PUD=0, DRV=1, DAT=1`), `SLAVE_SEL = 0x01` at rest, and `gph2-3` 100% preserved.
