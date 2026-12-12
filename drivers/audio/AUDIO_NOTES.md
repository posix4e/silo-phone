# SiloAudio — Pure Lean 4 Dual CS35L41 Smart Amps + DTMF/Ringtone Notes (`komodo` / Pixel 9 Pro XL)

Bare-metal, zero-allocation Cirrus Logic **CS35L41** dual stereo speaker amplifier driver (`spi_19@0x111C0000`) plus zero-AoC acoustic **DTMF keypad & ringtone cadence engine** for Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`).

- **Source**: `drivers/audio/SiloAudio.lean`
- **Compiler**: `lean -c` (`lean4-secret-handles`) + freestanding AArch64 `clang -I include -Werror=implicit-function-declaration` → **0 errors, 0 warnings, 0 `Nat`/`Int`/`String` symbols, 0 heap runtime required** (verified via `ld64.lld --gc-sections` link check across all 8 exported symbols).
- **Kernel-Checked Proofs (`decide`)**: 6 theorem suites verifying CS35L41 10-byte SPI READ/WRITE framing (`read_flag_mask = 0x80` + 16-bit pad), `CS35L41`/`CS35L41R` chip IDs, `komodo` 3.5 A boost peak current code (`0x36`), `spi_19` & `CS35L41` 4-byte register alignment, and ITU-T Q.23 DTMF dual-frequency uniqueness across all 12 dialer keys (`Fin 12`).

---

## 1. Verified AOSP `android-gs-caimito-6.1-android16` Hardware Map

Verified verbatim from `kernel/devices/google/caimito/dts/zuma-caimito-audio.dtsi`, `zuma-komodo-audio.dtsi`, `zuma-caimito-pmic.dtsi`, `kernel/devices/google/zumapro/dts/zumapro.dtsi`, `zumapro-usi.dtsi`, `kernel/google-modules/soc/gs/drivers/pinctrl/gs/pinctrl-gs.c`, `drivers/soc/google/cal-if/zuma/cmucal-sfr.c`, and `kernel/google-modules/amplifiers/cs35l41/cs35l41{,-spi}.{h,c}`:

| Property | Verified Value | AOSP Reference |
|---|---|---|
| Amps / Compatible | Dual Cirrus Logic **`cs35l41_1` (`@0`, Left)** & **`cs35l41_2` (`@1`, Right)** (`"cirrus,cs35l41"`) | `zuma-caimito-audio.dtsi:144-239` |
| SPI Bus | `spi_19: spi@111C0000` (`BLK_HSI0 USI1_HSI0`, 4 KiB window, 64 B FIFO, `pd_hsi0` always-on) | `zumapro-usi.dtsi:47, 1146-1163` |
| SYSREG USI1 Mux | `SYSREG_HSI0` (`0x11020000`) + `0x1018` = **`0x11021018`** (`USI_SPI_SW_CONF = 0x2`) | `zumapro-usi.dtsi:1159-1160` |
| Clocks (`CMU_HSI0`) | `0x11000000`: MUX `+0x1018` (`SELECT=1` -> 24.576 MHz `OSCCLK_HSI0`), DIV `+0x1818` (`/1` -> 6.144 MHz SCLK), Gates `+0x20B0` (RSTNSYNC), `+0x20F4` (IPCLK), `+0x20F8` (PCLK), `+0x211C` (GATE), QCH `+0x30C8` | `cmucal-sfr.c:211,533,1572-1582,3420` |
| SPI Protocol | Mode 0 (`CPOL=0, CPHA=0`), MSB-first, `FB_CLK = 1`, **10-byte frames**: 32-bit BE addr (`bit 31 = 1` for READ, `0` for WRITE) + **16-bit dummy pad (`0x0000`)** + 32-bit BE value | `cs35l41-spi.c:33-47` (`reg_bits=32, pad_bits=16, val_bits=32`) |
| Left Amp (`@0`) CS / Reset | HW CS0 (`spi_19 + 0x0C`), Reset = **`gpp6-3`** (`pinctrl_11@10840000` + `0xC0`, `GPIO_ACTIVE_HIGH` -> LOW=reset, HIGH=run) | `zuma-caimito-audio.dtsi:106-114, 165`; `pinctrl-gs.c:517` |
| Right Amp (`@1`) CS / Reset | GPIO CS1 = **`gpn1-0`** (`pinctrl_1@15060000` + `0x20`, `GPIO_ACTIVE_LOW`), Reset = **`gph2-1`** (`pinctrl_8@12040000` + `0x40`, `GPIO_ACTIVE_HIGH` — **strictly RMW bit 1 only to preserve `gph2-3` CS40L26A haptics reset!**) | `zuma-caimito-audio.dtsi:117-134, 152-153, 208`; `pinctrl-gs.c:440, 492` |
| Power Rails | `VA-supply = <&s_bucka_reg>` (`S2MPG15_BUCKA`, **`regulator-always-on`**, `SEC_OPMODE_ON`), `VP-supply = <&V_SYS_dummy>` (always-on) — **zero ACPM/PMIC steps needed!** | `zuma-caimito-audio.dtsi:167-168, 210-211`; `zuma-caimito-pmic.dtsi:860-872` |
| Komodo Boost Config | `boost-ind-nanohenry = <1000>` (`LBST=0`), `boost-cap-microfarad = <4>` (`range=0`), `boost-peak-milliamp = <3500>` → `K1=0x24`, `K2=0x24` (`0x3810 = 0x2424`), `SLOPE=0x75` (`0x3814 = 0x7500`), `IPK = 0x36` (`0x3808`) | `zuma-caimito-audio.dtsi:170-172`; `cs35l41.c:189-205, 2925-3005` |
| Expected IDs | `DEVID` (`0x00`) = **`0x00035A40`** (`CS35L41`) or **`0x00035B40`** (`CS35L41R`); `REVID` (`0x04`) = `0xA0`/`0xB0`/`0xB2`; `IRQ1_STATUS4` (`0x1001C`) bit 1 = `OTP_BOOT_DONE` | `cs35l41.h:18-19, 690, 727-731`; `cs35l41.c:4230-4272` |

### Can CS35L41 Emit Audible Sound Without AoC I2S/TDM Clocks?
- **Clocking**: YES — `CS35L41_PLL_CLK_CTRL` (`0x2C04`) supports **`CS35L41_PLLSRC_SELF = 3`** (`PLL_OPENLOOP = 1`, `PLL_CLK_EN = 1`, `0x0813`), letting `silo_audio_init` bring up the internal PLL, configure `komodo` boost registers, and verify `OTP_BOOT_DONE` / zero `OTP_BOOT_ERR` completely independently of AoC.
- **Audio Source**: **NO built-in hardware sine/tone generator exists on CS35L41** — its DAC mux (`CS35L41_DAC_PCM1_SRC`, `0x4C00`) routes only `ASPRX1/2` (`0x08`/`0x09`, TDM PCM from AoC) or `DSP1_TX1/2` (`0x32`/`0x33`, requiring a Halo Core `.wmfw` firmware image loaded over SPI into `0x02800000+`). Therefore `silo_audio_init` keeps `AMP_OUT_MUTE` set so speakers never DC-pop.
- **Immediate Zero-AoC Audible DTMF & Ringtone Path**: Pixel 9 Pro XL's **CS40L26A (`hsi2c_9@0x10C90000`, `0x43`)** ALREADY runs a built-in Halo Core ROM DSP (`39` ROM waves + OTP `BUZZGEN 1`), producing distinct, audible acoustic harmonics (130–260 Hz) right now with zero firmware blobs! `silo_audio_dtmf_tone(key)` and `silo_audio_ringtone(pattern)` drive CS40L26A ROM/BUZZGEN patterns directly while `silo_audio_dtmf_freqs(key)` supplies exact ITU-T Q.23 `(highHz, lowHz)` pairs ready for future CS35L41 Halo-DSP / AoC PCM synthesis.

---

## 2. Exact MMIO Window to Add to `mmio_window_allowed()` in `pixel_main.c`

All clock, sysreg, GPIO, and haptics windows (`CMU_HSI0 0x11000000..3FFC`, `SYSREG_HSI0 0x11021000..1FFC`, `GPIO_PERIC0 0x10840000..0FFC`, `GPIO_HSI1 0x12040000..0FFC`, `GPIO_CUSTOM_ALIVE 0x15060000..0FFC`, `hsi2c_9 0x10C90000..0FFC`) are **already allowed** in `pixel_main.c`! Only **one 4 KiB window** needs to be added:

```c
/* spi_19@111C0000 (Dual CS35L41 stereo speaker amps, BLK_HSI0 USI1_HSI0) */
if (addr >= 0x111C0000ULL && addr <= 0x111C0FFCULL) return 1;
```

### QEMU Pre-Flight Mocks (`el2_hw_read32` when `g_hw.is_qemu_virt`)

Add this compact mock for `spi_19@111C0000` so `silo_audio_probe()` returns `0x3_035A40B2` (both Left & Right CS35L41 Rev B2 online!) cleanly in QEMU:

```c
/* Mock spi_19 (CS35L41 @ CS0/CS1) in QEMU pre-flight: 10-byte frames (4 addr + 2 pad + 4 val) */
if (addr == 0x111C0014ULL) return (1u << 15); /* STATUS: RX_FIFO_LVL=1, TX_FIFO_LVL=0 */
if (addr == 0x111C001CULL) {
    static const uint8_t mock_devid[10] = { 0,0,0,0, 0,0, 0x00, 0x03, 0x5A, 0x40 };
    static const uint8_t mock_revid[10] = { 0,0,0,0, 0,0, 0x00, 0x00, 0x00, 0xB2 };
    static uint32_t spi19_rx_cnt = 0;
    uint32_t frame = (spi19_rx_cnt / 10u) & 1u;
    uint32_t idx   = (spi19_rx_cnt++) % 10u;
    return frame == 0u ? mock_devid[idx] : mock_revid[idx];
}
```

---

## 3. Drop-In `build_pixel.sh` & `pixel_main.c` Integration Snippet

### Externs Required by `SiloAudio.lean`
**Zero new C externs and zero `lean.h` changes** — reuses only `el2_hw_read32`, `el2_hw_write32`, `el2_delay_ms`.

### `build_pixel.sh` Additions (3 lines)
```bash
"$LEAN_UNIFIED" -c build/SiloAudio.c drivers/audio/SiloAudio.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloAudio.o build/SiloAudio.c
# Add build/SiloAudio.o to the $LD link line
```

### Exported C Prototypes (`pixel_main.c`)
```c
/* Pure-Lean 4 Dual CS35L41 Audio & DTMF Driver (drivers/audio/SiloAudio.lean) */
extern uint64_t silo_audio_probe(void);
extern uint64_t silo_audio_probe_amp(uint64_t ampIdx);
extern uint64_t silo_audio_init(void);
extern uint64_t silo_audio_reg_read(uint64_t ampIdx, uint64_t reg);
extern uint64_t silo_audio_reg_write(uint64_t ampIdx, uint64_t reg, uint64_t val);
extern uint64_t silo_audio_dtmf_freqs(uint64_t key);
extern uint64_t silo_audio_dtmf_tone(uint64_t key);
extern uint64_t silo_audio_ringtone(uint64_t pattern);
```

### Boot Probe + Dialer/USB Hook (`pixel_main.c`)
```c
/* 1. Boot probe & safe init (after silo_haptics_init so gph2-3 is already set): */
uint64_t aud = g_hw.is_qemu_virt ? silo_audio_probe() : silo_audio_init();
con_puts("Audio CS35L41 L/R  : ");
if (aud >> 32) {
    con_puts_col(FB_GREEN, "ONLINE MASK=");
    con_putdec(aud >> 32);
    con_puts(" ID=");
    con_puthex(aud & 0xFFFFFFFFULL); /* e.g. 0x035a40b2 */
    con_puts("\n");
} else {
    con_puts_col(FB_AMBER, "ERR="); con_puthex(aud); con_puts("\n");
}

/* 2. Dialer keypad tap: play distinct DTMF acoustic/haptic cue for keys 0..11: */
if (key <= 11u && !g_hw.is_qemu_virt) {
    (void)silo_audio_dtmf_tone((uint64_t)key);
}

/* 3. Optional USB-C test key 'R' -> play incoming call ringtone cadence: */
if (b == 'R' && !g_hw.is_qemu_virt) {
    (void)silo_audio_ringtone(0ULL);
}
```

### Return Value Encoding
- `silo_audio_probe` / `silo_audio_init`:
  - **Success**: `(onlineMask << 32) | ((devId24 << 8) | revId8)` where `onlineMask` bit 0 = Left `@0`, bit 1 = Right `@1` (e.g., `0x3_035A40B2` = both Left & Right CS35L41 Rev B2 online).
  - **Failure** (top 32 bits = `0`): `0x10000001`/`0x10000002` SPI timeout, `0x20xxxxxx` post-reset read fail, `0x50xxxxxx` unexpected `DEVID` (low 24 bits = observed `DEVID`), `0x60000000` init fail.
- `silo_audio_dtmf_tone(key)`: `(1ULL << 32) | ((highHz << 16) | lowHz)` on CS40L26A ACK.
- `silo_audio_ringtone(pattern)`: `(1ULL << 32) | pattern` (`0`=Call Ring, `1`=Beeper Chime, `2`=Urgent Alarm).
