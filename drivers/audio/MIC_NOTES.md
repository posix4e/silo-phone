# Silo EL2 Track OB-6 — Pixel 9 Pro XL (`komodo`) Onboard Microphones (`SiloMic.lean` + `mic_ctl.py`)

Pure-Lean 4 bare-metal microphone power, AoC bring-up/boot helper, and zero-allocation Audio DSP driver (`drivers/audio/SiloMic.lean`) + macOS USB-C controller (`drivers/audio/mic_ctl.py`) for **Google Pixel 9 Pro XL (`komodo` / Tensor G4 `zumapro`)**.

All **16** exports compile freestanding for AArch64 EL2 with:
- **0 new C externs** (reuses ONLY `el2_hw_read32`, `el2_hw_write32`, `el2_probe_read32`, `el2_probe_write32`, `el2_delay_ms`, `el2_net_rx_read8`, `el2_net_tx_write8`)
- **0 `include/lean/lean.h` changes**
- **0 `Nat`/`Int`/`String`/heap runtime symbols** (zero `lean_alloc_ctor`, `lean_mk_string`, `lean_nat_`, `lean_uint32_dec_le`, `lean_uint32_add`)
- **7 kernel-checked `decide` proof bundles**

---

## 1. Verbatim AOSP Hardware Map & Honest EL2 Feasibility Analysis (`android-gs-caimito-6.1-android16`)

Verified directly from `zuma-komodo-audio.dtsi`, `zuma-caimito-audio.dtsi`, `zuma-pmic.dtsi`, `zumapro-pmic.dtsi`, `zuma-aoc.dtsi`, `zumapro-pm-domains.dtsi`, `zumapro-rmem.dtsi`, `zumapro-pinctrl.dtsi`, `s2mpg14-register.h`, `s2mpg15-register.h`, `google-modules/aoc/{aoc.c,aoc.h,aoc_firmware.c}`, and `drivers/soc/google/gsa/gsa_core.c`:

### A. Directly Controllable from Non-Secure EL2 (100% Working Today!)
All **3 MEMS PDM Digital Microphone Power Rails** are directly readable & toggleable from EL2 via our live-verified ACPM SPEEDY IPC mailbox (`0x15110000` / `0x15705000`, `SiloCameraHw.lean` protocol):
- **`S2MPG14_LDO20`** (`ch=0`, `type=0x01`, `reg=0x3E`): **`L20M_DMIC1`** (`1.60–1.95 V`, `regulator-always-on`)
- **`S2MPG15_LDO19`** (`ch=1`, `type=0x01`, `reg=0x41`): **`L19S_DMIC3`** (`1.60–1.95 V`, `regulator-always-on`)
- **`S2MPG15_LDO20`** (`ch=1`, `type=0x01`, `reg=0x42`): **`L20S_DMIC2`** (`1.60–1.95 V`, `regulator-always-on`)

### B. Physical PDM Pads & Honest `BLK_AOC` / `GSA` / `Trusty` Security Boundary
- **No AP-side DMIC GPIOs exist on `komodo`:** `zumapro-pinctrl.dtsi` has zero AP DMIC/PDM pins. All 3 MEMS PDM microphones (`DMIC1/2/3`) wire directly into **`BLK_AOC` (`aoc@0x17000000`, 32 MiB internal AoC SRAM/PCU/GPIO/PDM)**, whose DRAM carveout is **`aoc_reserve@0x94000000` (48 MiB, `zumapro-rmem.dtsi:69-72`)** and board config is **`KM4` (`aoc-board-id = 0x40802`, `aoc-board-rev = 0x10000`, `zuma-komodo-audio.dtsi:8-11`)**.
- **`aoc.bin` Authentication & Start (`aoc.c:440-670`, `gsa_core.c:82-194`):**
  1. `aoc.bin` (`/vendor/firmware/aoc.bin`) starts with a 4,096 B `aoc_auth_header` (`magic = 0x00434F41 "AOC\0"` at `+0x400`) followed by `aoc_superbin_header` (`magic = 0xAABBCCDD` at `+0x1000`).
  2. `aoc_pass_fw_information` writes `AOC_PARAMETER_MAGIC (0x0A0CDA7A)` TLV entries (`kAOCBoardID=0x1001`, `kAOCBoardRevision=0x1002`, `kAOCCarveoutAddress=0x1005`, `kAOCCarveoutSize=0x1006`, `kAOCForceVNOM=0x1009`) into `aoc_reserve + ipc_offset`.
  3. On production fused `komodo` (`gsa-enabled = "true"` in `zuma-aoc.dtsi:71`), **`gsa_load_aoc_fw_image()`** authenticates the signed `aoc.bin` via the GSA mailbox, **AND** **`gsa_send_aoc_cmd(GSA_AOC_START)`** (`gsa_core.c:187-194`) calls **`gsa_tz_send_hwmgr_state_cmd()`** over **Trusty TEE TIPC (`hwmgr`)** to release the AoC Cortex-A32 / HiFi3z DSP cores from reset!
  4. **Honest summary for bare-metal EL2:** Without booting Trusty TEE to send `HWMGR_START` over `com.android.trusty.gsa.hwmgr.aoc`, AoC firmware stays stopped on fused `komodo` (note: live silicon reports `pd_aoc` STATUS `0x15462284 = 0x0001`, so `isPdAocOn` tests `bit 0 == 1`, NOT `0xF`!). Since commit `50889ae`, `silo_aoc_power_probe()` NEVER reads `0x1840F000` (`AOC_PCU_REVISION`) — it reads only always-on `0x15462284` + `0x154B0000` via `el2_probe_read32` to prevent downstream TZPC bus poison! `SiloMic.lean` provides live ACPM control of all 3 DMIC rails, validates & patches `aoc.bin` `KM4` TLV headers, reads live PCM frames from `aoc_reserve` whenever `isPdAocOn` is true, and provides the full Pure-Lean 4 3rd-order CIC PDM decimator + VU meter + G.711 µ-law encoder!

### C. `GSA` AoC Firmware Mailbox Protocol (`0x16490000`) & Trusty `hwmgr` Words
- **Live-verified `GSA` NS Mailbox registers** (`SiloSecElem.lean` / `gsa_mbox.c`):
  - `MBOX_INTCR0 = 0x24`, `MBOX_INTMR0 = 0x28`, `MBOX_INTSR0 = 0x2C`, `MBOX_INTGR1 = 0x40`, `MBOX_SR(n) = 0x80 + 4*n`.
  - Request format: `SR(0) = cmd`, `SR(1) = argc`, `SR(2..) = args`; trigger `INTGR1 = 1`; poll `INTSR0 & 1` (checking `faultSentinel = 0xDEADFA17` first!).
  - Response format: `SR(0) = cmd | 0x80000000`, `SR(1) = rspErr` (`0` = OK).
- **`gsa_mbox.h` AoC command IDs** (strictly guarded against forbidden commands `60`, `61`, `70`):
  - `90` (`0x5A`): `GSA_MB_CMD_LOAD_AOC_FW_IMG` — `argc = 4` (`hdrPaLo, hdrPaHi, bodyPaLo, bodyPaHi`, where `hdrPa = imgPhys` and `bodyPa = imgPhys + 0x1000`). Validated against `aoc_reserve` (`0x94000000..0x96FFFFFF`), 4 KiB alignment, `imgSize >= 0x1020`, `0x00434F41` (`"AOC\0"`) at `+0x400`, and `0xAABBCCDD` at `+0x1000`.
  - `91` (`0x5B`): `GSA_MB_CMD_AOC_CMD` (documented reference; not sent by `silo_aoc_gsa_load_fw`/`silo_aoc_gsa_unload_fw`).
  - `92` (`0x5C`): `GSA_MB_CMD_UNLOAD_AOC_FW_IMG` — **PROVISIONAL — DO NOT CALL!** (`argc = 0`); `pixel_main.c` MUST keep `silo_aoc_gsa_unload_fw()` uncalled until confirmed verbatim against target `gsa_mbox.h`.
  - Forbidden commands: **`60`, `61`, `70`** are unconditionally rejected by `isAllowedAocGsaCmd`.
  - **Cache-coherency requirement:** `pixel_main.c` must call `el2_dcache_civac_range()` over the staged `aoc.bin` region in `0x94000000..0x96FFFFFF` before invoking `silo_aoc_gsa_load_fw(imgPhys, imgSize)` so GSA observes the flushed bytes (and never pass an unstaged buffer expecting success).
- **Structured return word** (`silo_aoc_gsa_load_fw` / `silo_aoc_gsa_unload_fw`):
  - `(ok << 63) | ((err & 0x7FFF) << 48) | ((rspCmd & 0xFFFFFFFF) << 16) | (reason & 0xFFFF)`
  - Reason codes: `0x0000` OK, `0x0001` bad range/align/size (`err=0xE1`), `0x0002` bad `AOC\0` auth magic (`err=0xE2`), `0x0003` bad `0xAABBCCDD` superbin magic (`err=0xE3`), `0x0004` disallowed GSA cmd (`err=0xE4`), `0x0005` mailbox timeout (`err=0xE5`), `0x0006` GSA `rspErr != 0` or unexpected `rspCmd`, `0x0007` MMIO fault (`err=0xE7`).
- **Trusty `hwmgr` command word encoder (`silo_aoc_build_hwmgr_msg`):**
  - Pure Silo message-header encoding (zero MMIO) for preparing `com.android.trusty.gsa.hwmgr.aoc` state commands (`GSA_AOC_STOP = 0 -> 0x484D010100040000`, `GSA_AOC_START = 1 -> 0x484D010100040001`, invalid -> `0`): `[63:48]="HM"`, `[47:40]=0x01 (AoC)`, `[39:32]=0x01 (SET_STATE)`, `[31:16]=0x0004 (len)`, `[15:0]=stateCmd`. Note: the Trusty port name `"com.android.trusty.gsa.hwmgr.aoc"` is confirmed for Google Tensor GSA (alongside `.tpu`/`.dsp`), while the proprietary wire struct inside Google's Trusty `hwmgr` TA is NOT in public AOSP. Coordinate with `@trusty-fp` (`SiloTrustyTipc.lean`) for read-only/non-destructive port discovery first.
- **Deterministic PCM16 tone & ring helpers:**
  - `silo_audio_pcm16_tone_sample(phaseIdx, freqStep)`: branch-clean symmetric triangle wave (`[-32766, +32766]`, zero-extended in `[15:0]`), using unrolled 16-bit shift-add multiply `(phaseIdx * freqStep) mod 65536` (zero division, zero `Nat`, zero `lean_uint64_mul`).
  - `silo_mic_pcm_ring_write(ringPhys, idx, sample)`: strictly bounded to `aoc_reserve` (`0x94000000..0x96FFFFFC`) with wrap check; 16-bit halfword write inside 4-byte RMW via `el2_probe_read32`/`el2_probe_write32` (`1` = OK, `0` = rejected/fault).

---

## 2. Exact C Prototypes for `pixel_main.c` (16 Exports)

```c
/* DMIC PMIC Rails (live ACPM SPEEDY IPC over 0x15110000/0x15705000) */
extern uint64_t silo_mic_probe_rails(void);
/* [63]=OK | [58:56]=enMask(DMIC1|DMIC3|DMIC2) | [55:48]=S2MPG15_ID | [23:16]=L20S | [15:8]=L19S | [7:0]=L20M */
extern uint64_t silo_mic_enable_rails(uint32_t enable);

/* SError-safe AoC Power Probe, Firmware TLV Patcher & Capture Ring Reader */
extern uint64_t silo_aoc_power_probe(void);
/* [63]=aocOn (bit 0 of 0x15462284) | [55:40]=aocReq16 | [39:32]=pdStatus8 (0x1840F000 NOT read since 50889ae) */
extern uint64_t silo_aoc_patch_header(uint64_t ipcPhysBase, uint32_t boardId, uint32_t boardRev,
                                      uint32_t carveoutAddr, uint32_t carveoutSize);
extern uint64_t silo_aoc_boot_from_dram(uint64_t dramBase, uint32_t ipcOff);
extern uint64_t silo_mic_read_pcm_frame(uint64_t ringPhys, uint32_t numSamples);
extern uint64_t silo_mic_capture_vu(uint64_t ringPhys, uint32_t numSamples);

/* Pure-Lean 4 Zero-Alloc Audio DSP & SMIC USB-C Validator */
extern uint64_t silo_mic_cic_decimate_word(uint32_t pdmWord32, uint64_t prevState);
extern uint32_t silo_mic_pcm_vu_level(uint32_t peakAbs);
extern uint32_t silo_mic_pcm16_to_ulaw(uint32_t pcm16);
extern uint64_t silo_mic_validate_smc1(uint32_t rxLen);

/* GSA AoC Firmware Mailbox, Trusty hwmgr Encoder & PCM Tone/Ring Helpers (NEW) */
extern uint64_t silo_aoc_gsa_load_fw(uint64_t imgPhys, uint32_t imgSize);
extern uint64_t silo_aoc_gsa_unload_fw(void);
extern uint64_t silo_aoc_build_hwmgr_msg(uint32_t stateCmd);
extern uint32_t silo_audio_pcm16_tone_sample(uint32_t phaseIdx, uint32_t freqStep);
extern uint32_t silo_mic_pcm_ring_write(uint64_t ringPhys, uint32_t idx, uint32_t sample);
```

---

## 3. Required `@integrator` Wiring (`build_pixel.sh` & `pixel_main.c`)

1. **`build_pixel.sh`**: Add `drivers/audio/SiloMic.lean` alongside the other Lean modules (`lean -c`, freestanding AArch64 `clang`, link `build/SiloMic.o`). No `initialize_SiloMic()` call needed.
2. **`pixel_main.c` `mmio_window_allowed()`**:
   - ACPM (`0x15110000..0x15110FFC`, `0x15705000..0x15757FFC`) is **already allowlisted**!
   - Add these strictly always-on / carveout entries:
```c
/* Microphone / AoC Safe Probe (SiloMic.lean) */
if (addr == 0x15462280ULL || addr == 0x15462284ULL) return 1; /* PMU_ALIVE pd_aoc CFG/STATUS */
if (addr >= 0x154B0000ULL && addr <= 0x154B0FFCULL) return 1; /* BLK_ALIVE aoc_req */
/* Optional when staging aoc.bin into aoc_reserve (48 MiB DRAM carveout): */
if (addr >= 0x94000000ULL && addr <= 0x96FFFFFCULL) return 1; /* aoc_reserve DRAM */
```
   - **DO NOT** allow `0x17000000..0x19FFFFFF` — and **`@integrator-2` should remove stale `0x1840F000ULL` (`pixel_main.c:3629`)** from `mmio_window_allowed()`, because `silo_aoc_power_probe()` no longer reads `AOC_PCU_REVISION` since commit `50889ae` (preventing TZPC bus poison). Also `hw_probe_mic_live` (`pixel_main.c:10529,10532`) prints stale `pcuOk=`/`pcuRev=` fields that are always `0`.
   - **Never write `0x15463E84`**, never toggle `gpa0-1` or `gph1-5`, never invoke provisional GSA cmd `92` (`silo_aoc_gsa_unload_fw`).
3. **`SMIC` (`0x4D 0x43`, `"MC"`) USB-C Handler**:
   - Dispatch `g_net_rx_buf[0] == 'M' && g_net_rx_buf[1] == 'C'` (disjoint from `'M','D'` `SMD1`!) via `silo_mic_validate_smc1(flen)`:
     - `cmd=1 (PROBE)`: returns `16 B` `<QQ` = `(silo_mic_probe_rails(), silo_aoc_power_probe())`
     - `cmd=2 (RAILS_ON)` / `cmd=3 (RAILS_OFF)`: calls `silo_mic_enable_rails(1/0)` and returns `<QQ`
     - `cmd=4 (CAPTURE_PCM)`: reads `wantSamples` from `<I` at `rx[8..11]` (and optional 32-bit `ring_pa` when `plen == 8` at `rx[12..15]`, default `0x94000000`), calls `silo_mic_read_pcm_frame(...)` if `pd_aoc` ON, else returns empty ACK.
     - Note for `@integrator-2`: `pixel_main.c:14761-14776` calls `silo_usb_rx_byte()` once to disambiguate `'M'` vs `"MD"` vs `"MC"`; if a USB transfer ever splits between byte 0 and byte 1, it would falsely trigger `modem_wake_and_probe`. Wait briefly (or re-buffer) only when expecting binary framing, or keep USB OUT packets atomic.

---

## 4. Verification Summary

- **Lean 4 Proofs (`lean4-stack-v4 -c`):** All **7/7** kernel-checked `decide` proof bundles PASS (`mic_cic_pdm_decimation_verified`, `mic_vu_and_g711_ulaw_verified`, `mic_dmic_rails_and_aoc_bounds_verified`, `mic_smic_protocol_and_crc_verified`, `aoc_gsa_fw_bounds_and_cmd_safety_verified`, `aoc_hwmgr_msg_verified`, `audio_tone_and_ring_write_verified`).
- **Freestanding AArch64 Compile Check (`/tmp/silo_aoc/SiloMic.o`):** `ZERO_ALLOC_OK` (zero `lean_alloc_ctor`/`lean_mk_string`/`lean_nat_`/`lean_uint32_dec_le`/`lean_uint32_add` in any `silo_*` export); passes `-Werror=implicit-function-declaration`. `nm -u` shows only the 7 existing `el2_*` externs plus `initialize_Init`/`lean_alloc_ctor`/`lean_dec_ref` from unused `___boxed` / `initialize_SiloMic` sections (stripped by `--gc-sections`).
- **`python3 drivers/audio/mic_ctl.py --self-test`:** **10/10 PASS** (offline SMIC/CIC/u-law/WAV + `aoc_reserve` bounds + GSA cmd allowlist + `hwmgr` word encoding + PCM tone/ring helpers).
