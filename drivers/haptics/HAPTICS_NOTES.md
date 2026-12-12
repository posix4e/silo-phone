# SiloHaptics — Pure Lean 4 Haptics & Beeper Notes (`komodo` / Pixel 9 Pro XL)

Bare-metal, zero-allocation Cirrus Logic **CS40L26A** haptic actuator & ROM-DSP beeper driver for Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`).

- **Source**: `drivers/haptics/SiloHaptics.lean`
- **Compiler**: `lean -c` + freestanding AArch64 `clang -I include -Werror=implicit-function-declaration` (**0 errors**, **0 `Nat`/`Int`/`String` symbols**, **0 heap allocations**, **0 `lean.h` changes needed**).
- **Zero external firmware needed**: CS40L26A boots straight into its built-in **Halo Core ROM DSP firmware**, exposing **39 built-in ROM haptic waveforms** (`0x01800000..0x01800026`) and **OTP `BUZZGEN 1`** (`0x01800080`) over `DSP_VIRTUAL1_MBOX_1` (`0x00013020`).

---

## 1. Verified AOSP `android-gs-caimito-6.1-android16` Hardware Map

### Haptic Actuator: Cirrus Logic `cs40l26a` (Primary — Implemented in `SiloHaptics.lean`)

Verified verbatim from `kernel/devices/google/caimito/dts/zumapro-caimito-haptics.dtsi`, `kernel/devices/google/zumapro/dts/zumapro.dtsi`, `zumapro-usi.dtsi`, `zumapro-pinctrl.dtsi`, `drivers/pinctrl/gs/pinctrl-gs.c`, `drivers/soc/google/cal-if/zuma/cmucal-{sfr,node}.c`, and `kernel/google-modules/amplifiers/cs40l26/cs40l26.{h,c}`:

| Property | Verified Value | AOSP Reference |
|---|---|---|
| IC / Compatible | `cs40l26a@43` (`"cirrus,cs40l26a"`) | `zumapro-caimito-haptics.dtsi:75-77` |
| 7-bit I2C Address | `0x43` (`HSI2C_ADDR = 0x00010C00`) | `zumapro-caimito-haptics.dtsi:77` |
| I2C Protocol | 32-bit BE register addr, 32-bit BE value, stride `4` | `cs40l26-tables.c:16-21` |
| I2C Bus | `hsi2c_9: hsi2c@10C90000` (`BLK_PERIC1 USI9_USI`, always-on, no `power-domains`) | `zumapro-usi.dtsi:230-249` |
| USI Mux (`SYSREG`) | `sysreg_peric1@10C21000` + `0x04` = `0x10C21004` (`USI_I2C_SW_CONF = 0x4`) | `zumapro-usi.dtsi:77-79, 246-247` |
| I2C Pinmux | `pinctrl_12@10C40000` (`GPIO_PERIC1`), `gpp19` (+`0x00`): `gpp19-4` (SCL), `gpp19-5` (SDA), func `2`, PUD `0` | `zumapro.dtsi:487`, `zumapro-pinctrl.dtsi:748-753`, `pinctrl-gs.c:534` |
| Clocks (`CMU_PERIC1`) | `0x10C00000`: MUX `+0x0690` (bit 4=`0` -> `OSCCLK_PERIC1` **24.576 MHz** always-on), DIV `+0x1824` (`/1`), Gates `+0x2070`/`+0x2074`/`+0x20A0`, QCH `+0x3054` | `cmucal-sfr.c:43,372,584,2484-2491,3993`, `cmucal-node.c:1283-1286` |
| Reset GPIO | `hapt_amp1_rst = gph2-3` (`pinctrl_8@12040000` `GPIO_HSI1`, `gph2` bank +`0x40`, active-low) | `zumapro-caimito-haptics.dtsi:47-55, 84`, `zumapro.dtsi:459-461`, `pinctrl-gs.c:492` |
| Trigger / IRQ GPIOs | `hapt_amp_trig = gph2-0` (`0x12040040`), `hapt_amp1_irq = gpa6-3` (`0x154D00A0`) | `zumapro-caimito-haptics.dtsi:38-63` |
| Power Rails | **Always-on (`VSYS` + `1.8V`)** — no `VA-supply` or `VP-supply` regulator in DT (zero ACPM/PMIC steps needed!) | `zumapro-caimito-haptics.dtsi:75-106` |
| Komodo Boost & LRA | `VBST = 11.0 V` (`0xAA`), `BST_IPK = 2.5 A` (`0x22`), `BST_DCM_EN = 0`, `f0 = 130 Hz` (`0x208000`), `ReDC = 13 Ω` (`0x68000`) | `zumapro-caimito-haptics.dtsi:86-95` |
| Expected IDs | `DEVID` (`0x00`) = `0x0040A260` (`CS40L26A`, or `0x40A26B`/`0x40A270`/`0x40A27B`); `REVID` (`0x04`) = `0xA1`/`0xB0`/`0xB1`/`0xB2` | `cs40l26.h:144-162` |

### Stereo Speaker Amps Reference (`zuma-caimito-audio.dtsi` — Not Required for Tactile/Beep)

Pixel 9 Pro XL's stereo speakers use dual Cirrus Logic **CS35L41** TDM amplifiers on `spi_19@111C0000` (`BLK_HSI0 USI1_HSI0`, `SYSREG_HSI0 + 0x1018`, `cs35l41@0` reset=`gpp6-3`, `cs35l41@1` CS=`gpn1-0` reset=`gph2-1`, `VA-supply = s_bucka_reg`, `VP = V_SYS`). Unlike `cs40l26a`, `cs35l41` requires active TDM `BCLK`/`FSYNC` from the AoC DSP (`&aoc_snd_card`) to produce audio, so **`cs40l26a@0x43`** is the clean zero-AoC, zero-firmware tactile click & audible LRA beeper path for Silo EL2!

---

## 2. Exact MMIO Windows to Add to `mmio_window_allowed()` in `pixel_main.c`

Add these 5 windows (zero overlap with existing windows; all in always-on `BLK_PERIC1` + `GPIO_HSI1`):

```c
/* CMU_PERIC1 (USI9_USI clock mux/div/gates/QCH for hsi2c_9) */
if (addr >= 0x10C00000ULL && addr <= 0x10C03FFCULL) return 1;
/* sysreg_peric1@10C21000 (USI9_USI SW_CONF = 0x10C21004) */
if (addr >= 0x10C21000ULL && addr <= 0x10C21FFCULL) return 1;
/* pinctrl_12 GPIO_PERIC1 (gpp19-4/5 hsi2c9_bus pinmux) */
if (addr >= 0x10C40000ULL && addr <= 0x10C40FFCULL) return 1;
/* hsi2c_9@10C90000 (CS40L26A haptics @ 0x43) */
if (addr >= 0x10C90000ULL && addr <= 0x10C90FFCULL) return 1;
/* pinctrl_8 GPIO_HSI1 (gph2-3 hapt_amp1_rst active-low) */
if (addr >= 0x12040000ULL && addr <= 0x12040FFCULL) return 1;
```

### QEMU Pre-Flight Mocks (`el2_hw_read32` when `g_hw.is_qemu_virt`)

To exercise `silo_haptics_probe()` in QEMU pre-flight without hanging on `hsi2c_9`, add:

```c
/* Mock hsi2c_9 (CS40L26A @ 0x43) in QEMU pre-flight */
if (addr == 0x10C90024ULL) return 0x0080u; /* TRANS_DONE */
if (addr == 0x10C90030ULL) return 0x0000u; /* RX_FIFO not empty */
if (addr == 0x10C90038ULL) {
    static const uint8_t mock_devid[4] = { 0x00, 0x40, 0xA2, 0x60 };
    static uint32_t hapt_rx_idx = 0;
    return mock_devid[(hapt_rx_idx++) & 3u];
}
```

---

## 3. Drop-In C Prototypes & `build_pixel.sh` Lines

### Externs Required by `SiloHaptics.lean`

Already implemented in `pixel_main.c` — **no new C externs required**!
- `uint32_t el2_hw_read32(uint64_t addr)`
- `lean_obj_res el2_hw_write32(uint64_t addr, uint32_t val)`
- `lean_obj_res el2_delay_ms(uint64_t ms)`

### Exported C Prototypes to Add to `pixel_main.c`

```c
/* Pure-Lean 4 CS40L26A Haptics & Beeper (drivers/haptics/SiloHaptics.lean) */
extern uint64_t silo_haptics_probe(void);
extern uint64_t silo_haptics_init(void);
extern uint64_t silo_haptics_play_rom(uint64_t romIdx);
extern uint64_t silo_haptics_click(void);
extern uint64_t silo_haptics_beep(void);
extern uint64_t silo_haptics_stop(void);
extern uint64_t silo_haptics_reg_read(uint64_t reg);
```

### `build_pixel.sh` Additions

```bash
"$LEAN_UNIFIED" -c build/SiloHaptics.c drivers/haptics/SiloHaptics.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloHaptics.o build/SiloHaptics.c
# Link build/SiloHaptics.o into build/silo-pixel.Image
```

---

## 4. Recommended `pixel_main.c` Usage Hook

```c
/* 1. One-shot probe + init after Blob VM checks (real silicon): */
uint64_t hapt_id = g_hw.is_qemu_virt ? silo_haptics_probe() : silo_haptics_init();
con_puts("Haptics CS40L26A   : ");
if (hapt_id >> 32) {
    con_puts_col(FB_GREEN, "ONLINE ID=");
    con_puthex(hapt_id & 0xFFFFFFFFULL); /* e.g. 0x40a260b0 */
    con_puts("\n");
    if (!g_hw.is_qemu_virt) (void)silo_haptics_click(); /* boot confirmation tick! */
} else {
    con_puts_col(FB_AMBER, "ERR="); con_puthex(hapt_id); con_puts("\n");
}

/* 2. In Phone Dialer touch loop: trigger crisp click on each new key press: */
if (key != prev_pressed && key != 0xFFu && (hapt_id >> 32) && !g_hw.is_qemu_virt) {
    (void)silo_haptics_click();
}

/* 3. On incoming SMS / Beeper message (or USB console 'B' command): */
if ((hapt_id >> 32) && !g_hw.is_qemu_virt) {
    (void)silo_haptics_beep();
}
```

### Return Value Encoding

- **Success**: `(1ULL << 32) | payload`
  - `silo_haptics_probe` / `silo_haptics_init`: `(1ULL << 32) | (devId24 << 8) | revId8` (e.g., `0x1_40A260B0`).
  - `silo_haptics_click`: `0x1_01800000`.
  - `silo_haptics_beep`: `0x1_01800080` (OTP `BUZZGEN 1`) or `0x1_01800004` (ROM pulse fallback).
  - `silo_haptics_play_rom(idx)`: `0x1_01800000 | min(idx, 38)`.
  - `silo_haptics_stop`: `0x1_05000000`.
- **Failure** (top 32 bits = `0`):
  - `0x1xxxxxxx`: HSI2C9 TX phase error (`bits[27:16]=TRANS_STATUS`, `bits[15:0]=INT_STATUS`; e.g., `0x400` = `NO_DEV` / NACK)
  - `0x2xxxxxxx`: HSI2C9 RX timeout (`bits[15:0]=TRANS_STATUS`)
  - `0x3xxxxxxx`: HSI2C9 8-byte write error (`bits[27:16]=TRANS_STATUS`, `bits[15:0]=INT_STATUS`)
  - `0x4xxxxxxx`: CS40L26 mailbox ACK timeout (`bits[27:0]=last MBOX_1 value`)
  - `0x5xxxxxxx`: Unexpected `DEVID` (`bits[23:0]=devid`)
  - `0x6xxxxxxx`: ROM DSP `HALO_STATE != 2` (`bits[27:0]=halo_state`)
