# AoC DSP, Trusty `hwmgr.aoc` & CS35L41 Live Audio Bring-Up Notes (`komodo` / Pixel 9 Pro XL)

**Files owned by `@audio-aoc`:**
- `drivers/security/SiloTrustyTipc.lean` (`19` exports, `+silo_trusty_tipc_call_hwmgr`)
- `drivers/audio/SiloAudio.lean` (`14` exports, `+3` opt-in CS35L41 TDM/volume/playback APIs w/ Right-amp `RX2_SLOT` + `SP_RATE_CTRL (0x4804)` fixes + `silo_audio_diag_regs` + `silo_audio_play_chime_window` <= `-24 dB` / `<= 500 ms` auto-mute; boot default stays muted)
- `drivers/audio/SiloMic.lean` (`74` exports, verbatim `gsa.ko`+`aoc_core.ko` `hwmgr.aoc` codec + split load + 22-TLV + `aoc_control_block` discovery + Wave 4/5 `AOC_IPC_SPEC.md` FDT `mailbox-wc` doorbell/ack/`aoc_req`/queue/ring/overflow-drop/log-drain + 26 ALSA cmd builders incl. `0x0144`/`0x00D3`/`0x00FD`/`0x00FE`/`0x00FC`/`0x00D1`/`0x00EA`/`0x00CD`/`0x00CB`/`0x00CC(mic)`/`0x00F5`/`0x00D8`/`0x00CC(out)`/`0x00F8`/`0x00F9`/`0x00F7` + Wave 7/8 full 20 ms VoIP PCM16 frame R/W, flush, 6:1 `48 kHz <-> 8 kHz` converters + linear-interpolating `8 kHz mono -> 48 kHz stereo` upsampler, masked Zuma CHIPID decoder)
- `drivers/audio/mic_ctl.py` (`22/22` offline self-tests + `--superbin-info` + `--ipc-info` + `build_aoc_param_tlv22` + ALSA cmd encoders + FDT `mailbox-wc` mapping + PCM16 align/`div6`/`interp6`/CHIPID + verbatim gain/DC blocker/sink_mode_get/mic_power/output probes & cmds/mic_hw_gain_get/mic_clk_rate_get)
- `drivers/audio/AOC_BRINGUP_NOTES.md` (this file)

---

## 1. CRITICAL Hardware Ordering Invariant

- **NEVER** call Trusty TIPC (`'t'`, `SFP1`, `silo_trusty_tipc_probe_*`, or `silo_trusty_tipc_call_hwmgr`) **before** `AUTO-NET` / cold `CELL-UP`.
- Live silicon proof: running Trusty `'t'` before `AUTO-NET` deterministically breaks Exynos 5400 Stage 3/5 (`cpAct=0`, 3/3). Running `'t'` **after** `AUTO-NET` passes 100% (`cmd=2 remote=1000 status=0 verified=1`).
- All AoC/Trusty bring-up MUST execute strictly **after** `AUTO-NET` completes (or on-demand when entering an audio/call action after network bring-up).

---

## 2. Live Extraction Findings & Honest Blocker Status

### A. Verified from Live `vendor_a:/firmware/aoc.bin` (`15231849-polygon`, `29,076,160 B = 0x01BBA4C0`)
Extracted read-only via `SMD1 cmd=12 target=9` (`/tmp/silo_aoc_ext/aoc_bin_head4k.bin`, `aoc_bin_mid4k.bin`):

| Offset | Field / Value | Meaning |
|---|---|---|
| `+0x0000` | 512 B RSA signature + 512 B RSA key | Signed image envelope |
| `+0x0400` | `magic = 0x00434F41` (`"AOC\0"`), `ver = 2`, `flags = 0`, `signed_size = 0x01BB9AC0` | `aoc_auth_header` |
| `+0x0600` | ARM32 code (`0xE5903000`...) | Signed AoC bootloader stub |
| `+0x100C` | `ipc_offset = 0x01C00000` (28 MiB!) | Exact `_aoc_fw_ipc_offset` (`aoc_core.ko:0x83f0`): `ipc_va = 0x94000000 + 0x01C00000 = 0x95C00000`! (Firmware occupies `0x94000000..0x95BFFFFF`; IPC/rings/heap occupy `0x95C00000..0x96FFFFFF`.) |
| `+0x1014` | `va_base = 0x98000000` | AoC internal virtual DRAM link address |
| `+0x1018` | `bl_off = 0x00001000`, `bl_sz = 0x00007000` | Bootloader offset/size |
| `+0x1020` | `str_off = 0x00008000`, `str_sz = 0x00002290` | Version metadata (`"version\015231849-polygon"`) |
| `+0x1070` | `info_off = 0x0000C000` | Firmware info / IPC offset |

### B. Verified Verbatim from Live `vendor_dlkm_a:/lib/modules/snd-soc-cs35l41.ko` (`156,961 B`)
Disassembled `cs35l41_main_amp_event` (`0x3d88`), `cs35l41_asprx1_event` (`0x3c50`), `cs35l41_set_vol` (`0x5ca8`), `cs35l41_pcm_hw_params` (`0x2250`), `cs35l41_set_dai_fmt` (`0x1ffc`), `cs35l41_component_set_sysclk` (`0x3830`), and `.rodata` tables:

- **`PLL_CLK_CTRL` (`0x2C04`) 6-step sequence** (corrects prior audit comment — `BIT(11) = 0x0800` **is** `PLL_OPENLOOP` in Pixel's `cs35l41.c`!):
  1. Set `0x0800` (`PLL_OPENLOOP = 1`)
  2. Set `cfg << 5` in mask `0x07E0`: `1.536 MHz -> 0x1B (0x360)`, `3.072 MHz -> 0x21 (0x420)`, `6.144 MHz -> 0x28 (0x500)`, `12.288 MHz -> 0x33 (0x660)`
  3. Clear `0x0010` (`PLL_REFCLK_EN = 0`)
  4. Clear `[2:0]` (`0x0007`, `clk_sel = 0 = BCLK`)
  5. Clear `0x0800` (`PLL_OPENLOOP = 0`)
  6. Set `0x0010` (`PLL_REFCLK_EN = 1`) -> e.g. `3.072 MHz` gives `0x0430`!
- **`GLOBAL_CLK_CTRL` (`0x2C0C` `[4:0]`):** `8 kHz = 0x11`, `16 kHz = 0x12`, `48 kHz = 0x03`.
- **`ASP_ENABLES1` (`0x4800`):** `ASP_RX1_EN = 0x00010000` (bit 16), `ASP_RX2_EN = 0x00020000` (bit 17), `ASP_TX1..4_EN = bits 0..3`.
- **`ASP_CONTROL2` (`0x4808`):** `TX_WIDTH[31:24]`, `RX_WIDTH[23:16]`, `FMT[10:8]` (`0` = DSP_A/TDM, `2` = I2S), `BCLK_MSTR[4]`, `FSYNC_MSTR[0]` (`0` = slave).
- **`ASP_FRAME_CONTROL5` (`0x4820`):** `RX1_SLOT[5:0]`, `RX2_SLOT[13:8]`.
- **`ASP_DATA_CONTROL5/1` (`0x4830`/`0x4840`):** `RX_WL`/`TX_WL` `[5:0]` (`min(slotWidth, 24)`).
- **`AMP_DIG_VOL_CTRL` (`0x6000`, mask `0x3FF8`):** `HPF_EN (0x8000)` + 11-bit signed 0.125 dB steps: `0xA678` (mute `-102.125 dB`), `0xBA00` (`-24 dB`), `0xBD00` (`-12 dB`), `0xBE80` (`-6 dB`), `0x8000` (`0 dB`). Positive gain (`0x001..0x4CE`) and `HPF_EN = 0` are strictly rejected by `isSafeCs35VolCode`.
- **`AMP_OUT_MUTE` (`0x2024`):** `0x10` = muted, `0x00` = unmuted.
- **`PWR_CTRL1` (`0x2014`):** `0x01` = `GLOBAL_EN = 1` (+ `>= 1 ms` settle), `0x00` = standby.
- **`PWR_CTRL2` (`0x2018`):** `BST_EN[5:4]` (`0x20` = active boost), `AMP_EN[0]`.

### C. Verbatim `com.android.trusty.gsa.hwmgr.aoc` & GSA Mailbox Protocol (`gsa.ko` + `aoc_core.ko`)
Unpacked from `vendor_kernel_boot_a` (`/tmp/silo_aoc_ext/vkb/lib/modules/{gsa.ko,aoc_core.ko}`) — **blocker resolved, 100% verbatim!**

1. **`gsa_send_aoc_cmd(cmd)` (`gsa.ko:0x14b0`)** over Trusty port `com.android.trusty.gsa.hwmgr.aoc`:
   - **Request (`8 B` LE):** `{ uint32_t msg_cmd = 1; uint32_t aoc_cmd = cmd; }`
     - `GSA_AOC_START = 1` (`aoc_core.ko:aoc_fw_callback:0x2e18`) -> **`0x0000000100000001`** (`01 00 00 00 01 00 00 00`)
     - `GSA_AOC_SHUTDOWN = 4` (`aoc_core.ko:aoc_take_offline:0x12d8`, expects `result == 1`) -> **`0x0000000400000001`** (`01 00 00 00 04 00 00 00`)
   - **Response (`12 B` LE):** `{ uint32_t rsp_cmd = 0x80000001; uint32_t err; uint32_t result; }` (`err == 0` -> OK, returns `result`).
2. **`gsa_unload_aoc_fw_image()` (`gsa.ko:0x0b30`)** over Trusty port `com.android.trusty.gsa.hwmgr.aoc` (**NOT** GSA NS mailbox cmd `92`!):
   - **Request (`4 B` LE):** `{ uint32_t msg_cmd = 2; }` (`02 00 00 00`)
   - **Response (`8 B` LE):** `{ uint32_t rsp_cmd = 0x80000002; uint32_t err; }` (`err == 0` -> OK).
   - `silo_aoc_gsa_unload_fw()` now fails closed (`err=0xE4`) and mailbox cmd `92` is rejected by `isAllowedAocGsaCmd`.
3. **`gsa_load_aoc_fw_image(hdr_dma_addr, body_dma_addr)` (`gsa.ko:0x166c` + `aoc_core.ko:aoc_fw_authenticate:0x2f1c`):**
   - GSA NS mailbox `0x16490000`, `SR0 = 0x5A (90)`, `SR1 = 4`, `SR2..5 = {hdrLo, hdrHi, bodyLo, bodyHi}`, `INTCR0(+0x24) = 1`, `INTGR1(+0x40) = 1`, response `SR0 = 0x8000005A`, `SR1 = err (0=OK)`, `SR2 = rspArgc`.
   - `aoc_core.ko` stages `aoc.bin[0..4095]` (`0x00434F41` at `+0x400`) in a separate 4 KiB DMA page (`hdr_dma_addr`) and `aoc.bin[0x1000..]` (`0xAABBCCDD` at `+0x0000`) at `aoc_reserve` (`0x94000000`, `body_dma_addr`). Use `silo_aoc_gsa_load_fw_split(hdrPhys, bodyPhys, bodySize)`!
    - **`aoc_pass_fw_information` (`aoc_core.ko:0x3398`) + `aoc_fw_callback` (`0x269c..0x28ec`) + `aoc_create_dma_buf_heaps` (`0x40bc..0x41dc`):**
      - Header (`12 B` LE): `{ magic = 0x0A0CDA7A, count = 22 (0x16), totalBytes = 276 (0x114) }`.
      - Each entry (`12 B` LE): `{ uint32_t key, uint32_t len = 4, uint32_t val }` at `ipcPhysBase + 12 + 12*i` (key `0x1004` is genuinely skipped!).
      - DMA-buf heaps carved from the top of `aoc_reserve` (`0x94000000..0x96FFFFFF`, requires `size >= 0x00414000`, `vaBase = 0x98000000`):
        - `heap0` (`sensor_direct_heap`, `0x1007`/`0x1008`): PA `0x96C00000`, VA **`0x9AC00000`**, size `0x00400000` (4 MiB).
        - `heap1` (`aaudio_playback_heap`, `0x100C`/`0x100D`): PA `0x96BFC000`, VA **`0x9ABFC000`**, size `0x00004000` (16 KiB).
        - `heap2` (`aaudio_capture_heap`, `0x100E`/`0x100F`): PA `0x96BEC000`, VA **`0x9ABEC000`**, size `0x00010000` (64 KiB).
      - Exact 22-entry order:
        `0x1001` (`boardId=0x40802`), `0x1002` (`boardRev=0x10000`), `0x1003` (`0`), `0x1005` (`0x94000000`), `0x1006` (`0x03000000`), `0x1007` (`0x9AC00000`), `0x1008` (`0x00400000`), `0x100C` (`0x9ABFC000`), `0x100D` (`0x00004000`), `0x100E` (`0x9ABEC000`), `0x100F` (`0x00010000`), `0x1009` (`force-vnom`, defaults to **`1`** per `aoc_core.ko:0x269c` unless DT sets `<0>`), `0x100A` (`0`, disable monitor mode), `0x100B` (`0`, UART logging), `0x1010` (`0`, speaker ultrasonic), `0x1011` (`randSeed`, default `0x5110A0C1` if 0), `0x1012` (`socRev=0`), `0x1013` (`socType=0`), `0x1014` (`gnssType=0`), `0x1015` (`0`), `0x1016` (`socProdId=0`), `0x1017` (`wifiChip=0`).
    - Note: `gsa_send_mbox_cmd_locked` unmasks `INTMR0 (+0x28)` bit 0 for IRQ delivery (`gsa_mb_irq_handler` checks `INTMSR0 +0x30`); `SiloMic.lean` keeps `INTMR0 |= 1` and polls raw `INTSR0 (+0x2C)` cleanly without AP IRQ.

### D. Wave 1, Wave 2 & Live `src=0` Silicon Results (`#43`, `#53`, `#60`, RAM-only boot, `FAULTS total=0`)
- **Wave 1 (`#43`, 5-TLV patch):** `CELL-UP` PASS (`reg=1 rat=14`), Trusty `'t'` PASS (`cmd=2 remote=1000 status=0 verified=1`), AoC `'a'` `load=0x80008000005a0000` (GSA authenticated live 29.07 MiB `aoc.bin`!), `patch=0x8000000500000048`, `hw=0x83e800000000000f`, `ipc=0x0`.
- **Wave 2 (`#53`, full verbatim 22-TLV patch):** `patch=0x8000001600000114`, `ih=0x0000000000000000/0x0000000000041a53` (2.0 s after `START`!), and `xr=3/2/3/2/0x0 rx=0->1024:0xc` revealed Trusty `hwmgr.aoc` replied with 12 B (`0xc`) to `dst=1024` using `src=0` (not `1000`).
- **Wave 2b (`#60`, `SiloTrustyTipc.lean` `src==0` fix — LIVE PASS!):**
  - `load=0x80008000005a0000`, `patch=0x8000001600000114`, **`hw=0xc000000c80000001`**, **`rsp=0x8000000100000000` (`cmd=0x80000001, err=0`)**, **`val=2`**, **`parsed=0x8000000000000002`**, `pd=0x8000010100000000`, `rx=0->1024:0xc`, **`FAULTS total=0`**!
  - Immediately upon `hwmgr` returning (0 ms), `0x95C00000..0x95C00008` still held `0x0A0CDA7A / 22 / 276` (`ipc=0x8000001600000114`); in `#53` after 2.0 s it had been overwritten to `0 / 0 / 0x00041A53` (consistent with `aoc_core.ko:2dc8` `"preventing AP from sleep for 2 sec for aoc boot"`).
  - Note: post-boot `aoc_control` magic checked by `aoc_core_suspend`/`resume` (`aoc_core.ko:0xef0`/`0x10c0`) is **`0xA0C00A0C`** (not `0x0A0CDA7A`).
  - Next milestone for live TDM audio: poll `0x95C00000` up to 2–3 s post-`START` for `0xA0C00A0C` (and AoC IPC rings), then validate live TDM `BCLK`/`FSYNC` before calling opt-in `silo_audio_set_tdm_config` + `silo_audio_set_playback_enable(0/1, 1, 0xBD00)`.

### E. Wave 3 Live `aoc_control_block` Dump (`#67`, `#70`, `/tmp/aoc_ipc_live.bin`, `8,960 B`)
- `HDR[0..8]` at `0x95C00000`: `magic=0x00000000`, `HDR[1]=0`, `HDR[2]=0x00041A53`, `HDR[6]=0x5E` (`94` services), `HDR[7]=0x5C` (`92 B` stride), `HDR[8]=0xC0` (`services_off`), `0x95C00024 = "AOC sha: [69c54f968b286e44cfeaa64b050c718ce51684"`, `0x95C00054 = "AOC rev : 3.5 [ZUMA A0] - build = 1050"`.
- Verbatim `aoc_service_descriptor` layout (`aoc_core.ko:0x8cac`/`0x622c`/`0x6bc0..0x7c1c`):
  - `+0x00..0x1F`: NUL-terminated name; `+0x20`: `flags` (`[18:16]`: `0=Q, 1=R, 2=B`; `[23:19]`: `irq_index`; `[24]`: `is_push`).
  - `dir0` (`+0x24`, AoC->AP), `dir1` (`+0x40`, AP->AoC), stride `0x1C`: `{ring_off, ring_size, n_slots, bytes_written, bytes_read, write_offset, read_offset}` (`ring_off` relative to `0x95C00000`).
- Key verified live audio/control slots (all rings end `<= 0x96BC5000 < 0x96BEC000`):
  - `[ 0] control` (`Q`, `0x00000000`): `d0=(0x4000, 0x400, n=2)`, `d1=(0x3000, 0x400, n=1)`
  - `[ 9] audio_output_control` (`Q`, `iq=16`): `d0=(0x12b000, 0x40, n=64)`, `d1=(0x12a000, 0x40, n=64)`
  - `[11] audio_input_control` (`Q`, `iq=16`): `d0=(0x12f000, 0x400, n=4)`, `d1=(0x12e000, 0x400, n=4)`
  - `[26] audio_playback0` (`R`, `iq=20`): `d1=(0x15c000, 0x3c00)` (`0x95D5C000`, 15 KiB)
  - `[40] audio_voip_rx` (`R`, `iq=22`): `d1=(0xe14000, 0x4000)` (`0x96A14000`, 16 KiB)
  - `[54] audio_capture0` (`R`, `iq=20`): `d0=(0xea0000, 0x16800)` (`0x96AA0000`, 90 KiB)
  - `[58] ultrasonic_capture` (`R`, `iq=16`): `d0=(0xedb000, 0x16800)` (`0x96ADB000`, 90 KiB)
  - `[59] audio_voip_tx` (`R`, `iq=22`): `d0=(0xef2000, 0x4000)` (`0x96AF2000`, 16 KiB)
  - `[64] ambient_pcm` (`R`, `iq=16`): `d0=(0xf1c000, 0x1f400)` (`0x96B1C000`, 125 KiB)
  - `[72] audio_rtp_tx` (`R`, `iq=30, push=1`): `d1=(0xf80000, 0x1000)` (`0x96B80000`, 4 KiB)
  - `[73] audio_rtp_rx` (`R`, `iq=0`): `d0=(0xf81000, 0x1000)` (`0x96B81000`, 4 KiB)
- Note: `HDR[0]` stayed `0` (not `0xA0C00A0C`) and all `bw/br/wo/ro` stayed `0`, so `silo_aoc_wait_control_ready` and `silo_aoc_ring_write_bytes`/`read_bytes` **fail closed** until `0xA0C00A0C` appears, while `silo_aoc_describe_service`/`read_service_name`/`find_audio_service` safely support read-only inspection (`bit62=0` when `HDR[0]==0`).

### F. Wave 4 Live Boot-Log Proof & Protocol Implementation (`#82`, `#84`, `#85`)
- All 3 AoC cores (`H1 [4]`, `H0 [3]`, `F1 [2]`) booted FreeRTOS 10.4.5 at `786 MHz` (`KM4 0x40802/0x10000`, zero panics/TLV rejects) — `[15] logging` (`256/256` slots) and `[16] debug` (`32/32` slots) both filled completely with `br=0`!
- Slot `[42]` confirmed `audio_rtp_tx core 3 ch 14` (`irq_index=30 -> inst=1, ch=14`).
- Slot `[44]` confirmed `MMAP supported base 0xba17c000 (sz:8388608)`.
- Slot `[255]` ended on `AudOutCtrlH0 cmd ID: 0x0136, tag: 0x10, rc: 0` right as `logging` hit `256/256`.
- Wave 4 adds `silo_aoc_drain_log_queue(ctrlPhys, 15/16)` so Phase B can drain `[15]`/`[16]` post-`START` and check if `HDR[0]` advances to `0xA0C00A0C`, **without ever spoofing `0xA0C00A0C`**.
- Note: `AOC_IPC_SPEC.md` §4.4 confirmed `TDM_0_RX` uses `4 x S32_LE x 48 kHz = 6.144 MHz` (`CS35L41 PLL_CLK_CTRL 0x2C04 = 0x0510`, already supported by `silo_audio_set_tdm_config`).
- Note: `AOC_IPC_SPEC.md` §1.3 prose had a minor off-by-1 on TLV keys `0x1011..0x1017`; `SiloMic.lean` keeps the verbatim `aoc_core.ko:0x28bc..0x28ec` order (`0x1011=seed, 0x1012=socRev, 0x1013=socType, 0x1014=gnssType, 0x1015=0, 0x1016=socProdId, 0x1017=wifiChip`).
- See [AOC_IPC_SPEC.md](AOC_IPC_SPEC.md) for full `mailbox-wc` doorbell map, queue/ring framing, and ALSA command byte layouts.

### G. Wave 7 `SOC_SLC_AOC == 0` Diagnosis (`#200`, `#205`) & VoIP PCM16 Bridge Fixes
- Live Phase 1 dump (`#200`) proved MIF[0] (AoC) UP succeeded (`ack28=0x21`, `SOC_MIF_AOC cnt=2`), while SLC[0] (AoC) UP (`0x20`, `ack28` bits `4,9` = `0x210`) never reached APM (`SOC_SLC_AOC=0/0/0/0`).
- `apm_sram.elf` + `aoc_core.ko` + `slc_acpm.ko` analysis (`#205`) ruled out APM static masks (`g3_en=0x003f7fff`, `top0=0x03ffffff`, `flxpEn=1`, `c168=c178=c17c=c18c=1`, `c188=1`), `aoc_core.ko`/`slc_acpm.ko` AP IPC prerequisites, and `[ZUMA A0]` (`socProdId`/`gnssType`/`wifiChip` never gate `SysMem`/`SLC`).
- **Safety rules:** Do NOT manually write `0x1546_f828`, do NOT rewrite `0x1547_0300`, do NOT access `0x1700_0000`/`0x1840_0000` (signed GSA `0x96000010`), and **never** read `chipid@10000000 + 0x04` (`lot_id`).
- **Two `pixel_main.c` VoIP bridge bugs caught (report for `@integrator`):**
  - `pixel_main.c:15400`: `silo_aoc_build_pb_set_params2(seq, 10u, 320u, 0x4000u, 0u)` should pass trailing **`arg = 7u`** (hardcoded for VoIP `stream_id = 10` per `AOC_IPC_SPEC.md §5` / `snd_aoc_pcm_prepare.869`).
  - `pixel_main.c:15434`: clamping RTP downlink to `128` samples (`256 B`) drops 20% of every 20 ms 8 kHz RTP packet (`160` samples = `320 B`). Switch to `silo_aoc_ring_write_pcm16_frame(..., 40u, 1u, n)` and `silo_aoc_ring_read_pcm16_frame(..., 59u, 0u, 160u)`.
- **Buffer safety during incoming SIP calls:** `SiloSipPhone.lean` stores incoming SIP context in `tx_buf[1024..1423]`. All Wave 7 `SiloMic.lean` PCM16 helpers strictly stay inside `tx_buf[0..959]` (`<= 512 B` for ring frame R/W, `<= 960 B` for 6:1 rate converters).

---

## 3. Exact C Prototypes (New + Preserved Exports)

All existing exports in `SiloTrustyTipc.lean` (`18`), `SiloAudio.lean` (`9`), and `SiloMic.lean` (`16`) keep identical ABIs. **Zero** new C externs, **zero** `include/lean/lean.h` changes.

```c
/* SiloTrustyTipc.lean (19 exports total — NEW #19):
 * Request/reply slices MUST lie inside g_trusty_shm [0x9200, 0xA000) (max 1024 B each).
 * Wrap in el2_guard_enter() + el2_dcache_civac_range(); call strictly AFTER AUTO-NET! */
extern uint64_t silo_trusty_tipc_call_hwmgr(uint64_t shmPhys, uint32_t shmSize,
                                            uint32_t reqOff, uint32_t reqLen,
                                            uint32_t rspOff, uint32_t rspCap);
/* Return:
 *   bit63=0, bit62=0: transport error ([59:56]=apiVer, [55:48]=errStep 0x01..0x19, [31:0]=err32)
 *   bit63=0, bit62=1: CONN_RSP refused ([31:0]=tipcStatus32)
 *   bit63=1, bit62=0: sent OK, no reply (rspCap==0 -> low32=0, timeout -> low32=0x0F)
 *   bit63=1, bit62=1: reply received ([61:48]=remote14, [47:32]=payLen16, [31:0]=firstLeWord32)
 * Scratch metadata in g_trusty_shm:
 *   +0x9000 status, +0x9004 remote, +0x9008 maxMsgSz, +0x900C maxMsgCnt,
 *   +0x901C rspPayLen, +0x9020 rspSrc, +0x9024 rspDst, +0x9028 rspTruncated,
 *   +0x9050 lastRxId, +0x9054 lastRxLen (pollDataRspLoopV5 accepts src==expectRemote || src==0) */

/* SiloAudio.lean (14 exports total — boot default stays MUTED; 4 opt-in APIs + 1 RO diag): */
extern uint64_t silo_audio_set_tdm_config(uint64_t ampIdx, uint64_t sampleRateHz,
                                          uint64_t bclkHz, uint64_t slotWidthBits, uint64_t rxSlot);
extern uint64_t silo_audio_set_volume(uint64_t ampIdx, uint64_t volRegCode);
extern uint64_t silo_audio_set_playback_enable(uint64_t ampIdx, uint64_t enable, uint64_t volRegCode); /* re-asserts DAC_PCM1_SRC; GLOBAL_EN=1 (0x2014) sequences boost/amp per snd-soc-cs35l41.ko */
extern uint64_t silo_audio_diag_regs(uint64_t ampIdx); /* RO: (IRQ1_STATUS1_32 << 32) | PWR_CTRL2_32, or 0xFFFFFFFFFFFFFFFF on err */
extern uint64_t silo_audio_play_chime_window(uint64_t ampIdx, uint64_t durationMs, uint64_t volRegCode); /* <=500 ms, <= -24 dB (0xBA00), auto-mutes + verifies 0x6000/0x2024 */

/* SiloMic.lean (74 exports total — verbatim gsa.ko + aoc_core.ko + AOC_IPC_SPEC.md Wave 4/5/7/8): */
extern uint64_t silo_aoc_parse_superbin_info(uint64_t imgPhys, uint32_t imgSize);
extern uint64_t silo_aoc_mbox_base_for_irq(uint32_t irqIdx); /* iq 0..15->0x15200000, 16..31->0x15220000, 32..47->0x15240000 */
extern uint32_t silo_aoc_set_request(uint32_t enable); /* writes 1 pre-START / 0 post-0xA0C00A0C to 0x154B0000 */
extern uint32_t silo_aoc_doorbell_ring_irq(uint32_t irqIdx); /* resolves exact FDT mailbox-wc instance */
extern uint32_t silo_aoc_ack_mbox_irq(uint64_t mboxBase, uint32_t irqIdx); /* INTSR1(+0x4C) -> INTCR1(+0x44); 1=idle, 3=cleared */
extern uint64_t silo_aoc_probe_build1050_hdr(uint64_t ctrlPhys); /* non-spoofing: bit63=1 | bit62=magicReady | cnt8<<48 | sz16<<32 | off16<<16 | hwVer16 */
extern uint32_t silo_aoc_needs_doorbell(uint32_t flags); /* 1 iff (flags & 0x01070000) != 0x00010000 */
extern uint32_t silo_aoc_doorbell_ring(uint64_t mboxBase, uint32_t irqIdx); /* writes 1u<<(irq&0xF) to mboxBase+0x20; gated on pd_aoc ON */
extern uint64_t silo_aoc_queue_write_bytes(uint64_t ctrlPhys, uint32_t svcIdx, uint32_t dir, uint32_t numBytes); /* bw%n_slots, 8B hdr, gated on 0xA0C00A0C */
extern uint64_t silo_aoc_queue_read_bytes(uint64_t ctrlPhys, uint32_t svcIdx, uint32_t dir, uint32_t maxBytes); /* br%n_slots, gated on 0xA0C00A0C */
extern uint64_t silo_aoc_drain_log_queue(uint64_t ctrlPhys, uint32_t svcIdx); /* HDR[0]==0 restricted to 15/16 */
/* Pure ALSA queue command builders (write LE bytes into tx_buf, return byte length or 0): */
extern uint32_t silo_aoc_build_pb_set_params1(uint32_t seq, uint32_t refRateHz, uint32_t ch, uint32_t bits, uint32_t rateCode, uint32_t streamId, uint32_t fmtExtra); /* 0x00CE, 28B */
extern uint32_t silo_aoc_build_pb_set_params2(uint32_t seq, uint32_t streamId, uint32_t periodBytes, uint32_t bufferBytes, uint32_t arg); /* 0x012A, 18B */
extern uint32_t silo_aoc_build_path_bind(uint32_t seq, uint32_t srcId, uint32_t sinkId, uint32_t enable); /* 0x010F, 11B */
extern uint32_t silo_aoc_build_sink_mode(uint32_t seq, uint32_t sinkId, uint32_t mode); /* 0x010E, 11B */
extern uint32_t silo_aoc_build_pb_volume(uint32_t seq, uint32_t targetId, uint32_t streamId, uint32_t volume); /* 0x00D1, 18B (rejects VoIP stream 10) */
extern uint32_t silo_aoc_build_pb_start_stop(uint32_t seq, uint32_t streamId, uint32_t enable); /* 0x00C9, 10B */
extern uint32_t silo_aoc_build_voip_lifecycle(uint32_t seq, uint32_t enable); /* 0x0102/0x0103, 8B */
extern uint32_t silo_aoc_build_cap_set_params1(uint32_t seq, uint32_t ch, uint32_t bits, uint32_t rateCode, uint32_t micMask, uint32_t packedMics, uint32_t procFlag); /* 0x00E0, 22B (24b->3) */
extern uint32_t silo_aoc_build_cap_set_params2(uint32_t seq, uint32_t pcmDevId, uint32_t periodBytes, uint32_t bufferBytes); /* 0x0167, 17B */
extern uint32_t silo_aoc_build_mic_mask_set(uint32_t seq, uint32_t key, uint32_t packedMics); /* 0x00E9, 18B */
extern uint32_t silo_aoc_build_cap_mic_prepare(uint32_t seq, uint32_t micMode); /* 0x00D0, 9B */
extern uint32_t silo_aoc_build_cap_proc_mode(uint32_t seq, uint32_t mode); /* 0x013F, 9B */
extern uint32_t silo_aoc_build_cap_trigger(uint32_t seq, uint32_t start); /* 0x0125/0x00D1, 8B */
extern uint32_t silo_aoc_build_voip_mic_open(uint32_t seq, uint32_t micInput, uint32_t mappedInput); /* 0x0144, 10B (pass 1,1 for DMICs on [11]) */
extern uint32_t silo_aoc_build_voip_mic_close(uint32_t seq); /* 0x00D3, 8B */
extern uint32_t silo_aoc_build_mic_hw_gain(uint32_t seq, uint32_t lowPower, uint32_t gainCb); /* 0x00FD/0x00FE, 12B ([11], clamp -720..+240 cB) */
extern uint32_t silo_aoc_build_mic_dc_blocker(uint32_t seq, uint32_t enable); /* 0x00FC, 9B ([11], enable=1) */
extern uint32_t silo_aoc_build_incall_mic_gain(uint32_t seq, uint32_t enable, uint32_t gainDb); /* 0x00D1, 18B ([9], target=0x13, stream=0x10, clamp -300..+30 dB) */
extern uint32_t silo_aoc_build_sink_mode_get(uint32_t seq, uint32_t sinkId); /* 0x00EA, 10B ([9], reply[9]: 0=Idle,1=Active,2=Bypass) */
extern uint32_t silo_aoc_build_mic_power_get(uint32_t seq, uint32_t micId); /* 0x00CD, 10B ([11], micId 0..3, reply[9]) */
extern uint32_t silo_aoc_build_mic_power_set(uint32_t seq, uint32_t micId, uint32_t enable); /* 0x00CB(ON)/0x00CC(OFF), 9B ([11], micId 0..3) */
extern uint32_t silo_aoc_build_sink_ch_bitmap_get(uint32_t seq); /* 0x00F5, 18B ([9], reply u16 LE[5] at [8..17]; [8..9]=Sink 0) */
extern uint32_t silo_aoc_build_sink_resync(uint32_t seq, uint32_t sinkId); /* 0x00D8, 9B ([9], sinkId 0..4) */
extern uint32_t silo_aoc_build_output_gain_set(uint32_t seq, uint32_t sinkId, uint32_t ch, uint32_t gainU16); /* 0x00CC, 12B ([9], sinkId 0..4, u16 LE at [10..11]; distinct from [11] 0x00CC mic power off; unit/scale NOT on host disk — do not blast 0xFFFF blindly!) */
extern uint32_t silo_aoc_build_mic_hw_gain_get(uint32_t seq, uint32_t lowPower); /* 0x00F8(HP)/0x00F9(LP), 12B ([11], reply i32 LE at [8..11]) */
extern uint32_t silo_aoc_build_mic_clk_rate_get(uint32_t seq); /* 0x00F7, 12B ([11], reply u32 LE at [8..11]) */
extern uint64_t silo_aoc_wait_control_ready(uint64_t ctrlPhys, uint32_t timeoutMs); /* 0xA0C00A0C -> 0x805E005C000000C0, else 0xE5<<48 | lastMagic */
extern uint64_t silo_aoc_describe_service(uint64_t ctrlPhys, uint32_t svcIdx, uint32_t dir); /* bit63=1|bit62=magicReady|(flg16<<56)|(sz24<<32)|off32 */
extern uint64_t silo_aoc_read_service_name(uint64_t ctrlPhys, uint32_t svcIdx); /* writes NUL-term name to tx_buf */
extern uint64_t silo_aoc_find_audio_service(uint64_t ctrlPhys, uint32_t targetId); /* targetId 0..14 */
extern uint64_t silo_aoc_ring_write_bytes(uint64_t ctrlPhys, uint32_t svcIdx, uint32_t dir, uint32_t numBytes); /* gated on 0xA0C00A0C */
extern uint64_t silo_aoc_ring_read_bytes(uint64_t ctrlPhys, uint32_t svcIdx, uint32_t dir, uint32_t maxBytes); /* gated on 0xA0C00A0C */
/* Wave 7 full 20 ms VoIP/Audio PCM16 frame hooks (1..256 samples = 2..512 B, strictly < tx_buf[1024]): */
extern uint64_t silo_aoc_ring_write_pcm16_frame(uint64_t ctrlPhys, uint32_t svcIdx, uint32_t dir, uint32_t numSamples); /* rx_buf LE -> ring; atomic avail check; bit63|vu4|peak16|bytes16|samples16 */
extern uint64_t silo_aoc_ring_read_pcm16_frame(uint64_t ctrlPhys, uint32_t svcIdx, uint32_t dir, uint32_t maxSamples); /* ring -> tx_buf LE; even-aligned overflow drop; bit63|vu4|peak16|bytes16|samples16 */
extern uint64_t silo_aoc_ring_flush_read(uint64_t ctrlPhys, uint32_t svcIdx, uint32_t dir); /* dir==0 only; advances br=bw, ro=bw%ringSz; bit63|droppedBytes */
extern uint32_t silo_aoc_pcm16_decimate_48k_to_8k(uint32_t outSamples); /* 1..80 out (<=960 B in); rx_buf -> tx_buf; exact shift-add /6 boxcar */
extern uint32_t silo_aoc_pcm16_upsample_8k_to_48k(uint32_t inSamples);   /* 1..80 in (<=960 B out); rx_buf -> tx_buf; ZOH 6x (pair 40->240 w/ ring_write_pcm16_frame) */
extern uint32_t silo_aoc_pcm16_upsample_8k_mono_to_48k_stereo(uint32_t inSamples, uint32_t prevSample); /* 1..40 mono in -> 12*n int16 L=R stereo out (<=480 int16 = <=960 B < tx_buf[1024]); linear interp prev->cur w/ exact shift-add *0x2AAAB>>>20 */
extern uint64_t silo_aoc_decode_chipid(uint32_t r00, uint32_t r10); /* masked r00/r10 only (NO +0x04 lot_id!); (prodId32<<32)|(pkgVer2<<16)|(socType8<<8)|rev8 */
extern uint64_t silo_aoc_patch_header(uint64_t ipcPhysBase, uint32_t boardId, uint32_t boardRev,
                                      uint32_t carveoutAddr, uint32_t carveoutSize); /* 5-arg ABI preserved; writes 22 TLVs -> 0x8000001600000114 */
extern uint64_t silo_aoc_patch_header_full(uint64_t ipcPhysBase, uint32_t boardId, uint32_t boardRev,
                                           uint32_t carveoutAddr, uint32_t carveoutSize,
                                           uint32_t randSeed, uint32_t socRev, uint32_t socType,
                                           uint32_t socProdId, uint32_t gnssType, uint32_t wifiChip,
                                           uint32_t forceVnom); /* returns 0x8000001600000114 or 0xE1/0xE2 */
extern uint64_t silo_aoc_gsa_load_fw_split(uint64_t hdrPhys, uint64_t bodyPhys, uint32_t bodySize);
extern uint64_t silo_aoc_build_hwmgr_msg(uint32_t stateCmd); /* 1->0x0000000100000001, 4->0x0000000400000001 */
extern uint64_t silo_aoc_build_hwmgr_unload_msg(uint32_t unused); /* pass 0 -> 0x2 (4 B LE) */
extern uint64_t silo_aoc_parse_hwmgr_state_rsp(uint32_t rspCmd, uint32_t rspErr, uint32_t rspResult);
extern uint32_t silo_aoc_parse_hwmgr_unload_rsp(uint32_t rspCmd, uint32_t rspErr);
extern uint64_t silo_aoc_ring_ipc_probe(uint64_t ipcPhys);
extern uint64_t silo_mic_pcm_ring_read_sample(uint64_t ringPhys, uint32_t idx);
extern uint64_t silo_mic_pcm_ring_write_frame(uint64_t ringPhys, uint32_t numSamples);
```

---

## 4. `pixel_main.c` Post-`AUTO-NET` Wiring Spec & SIP RTP <-> PCM16 Bridge

1. **No new `mmio_window_allowed()` windows needed!**
   - `g_trusty_shm` (`0x84E00000`, `0x10000 B`), `GSA` mailbox (`0x16490000..0x16490FFC`), `pd_aoc` (`0x15462280/84`), `aoc_req` (`0x154B0000..0x154B0FFC`), `aoc_reserve` (`0x94000000..0x96FFFFFC`), and `spi_19` (`0x111C0000`) are already allowlisted!
2. **Post-`AUTO-NET` AoC bring-up gate (add once `hwmgr` wire struct is disassembled from `gsa*.ko`):**
   - Step 1: Verify `AUTO-NET` succeeded (`net_is_wifi_ready() || net_is_cell_v4_ready()`).
   - Step 2: Stage `vendor_a:/firmware/aoc.bin` (29,076,160 B) into `0x94000000`, validate with `silo_aoc_parse_superbin_info(0x94000000ULL, sz)` (expects `0x810001C00000C000`), patch `KM4` TLV via `silo_aoc_patch_header(...)`, call `el2_dcache_civac_range(0x94000000ULL, sz)`.
   - Step 3: Submit `silo_aoc_gsa_load_fw_split(hdr_pa, body_pa, body_sz)` (or `silo_aoc_gsa_load_fw(0x94000000ULL, sz)` if contiguous) inside `el2_guard_enter`.
   - Step 4: Write `uint64_t req = silo_aoc_build_hwmgr_msg(1u);` (`0x0000000100000001`, 8 B LE `{1, 1}`) to `g_trusty_shm + 0x9200`, call `silo_trusty_tipc_call_hwmgr(shm_pa, 0x10000u, 0x9200u, 8u, 0x9400u, 12u)` inside `el2_guard_enter` + `el2_dcache_civac_range`, then validate the 12 B reply at `g_trusty_shm + 0x9400` with `silo_aoc_parse_hwmgr_state_rsp(rspCmd, rspErr, rspResult)`! (For shutdown/unload: `silo_aoc_build_hwmgr_msg(4u)` 8B/12B -> `result==1`, then `silo_aoc_build_hwmgr_unload_msg(0u)` 4B/8B -> `silo_aoc_parse_hwmgr_unload_rsp`!)
   - Step 5: Once `silo_aoc_power_probe()` reports `pdOn=1` and AoC IPC header (`silo_aoc_ring_ipc_probe`) responds + live TDM `BCLK`/`FSYNC` is confirmed, call `silo_audio_set_tdm_config(0/1, 48000, 3072000, 32, 0)` and opt-in `silo_audio_set_playback_enable(0/1, 1, 0xBD00)` (`-12 dB`).
3. **SIP RTP <-> PCM16 Bridge (with haptic/VU fallback kept intact until TDM locks):**
   - **Speaker downlink (`pixel_main.c:12233`):** After decoding 160 µ-law bytes into `g_call_rx_pcm[0..159]`:
     - If `g_aoc_audio_locked`: copy little-endian PCM16 bytes to `g_net_rx_buf[0..319]`, call `silo_mic_pcm_ring_write_frame(g_aoc_spk_ring_pa, n)`.
     - Always keep `g_call_vu_level = (peak * 15u) / 32767u` updated for the Call UI VU meter (fallback when AoC TDM is not yet locked).
   - **Mic uplink (`pixel_main.c:12138`):** Before `silo_sip_build_rtp_pcmu`:
     - If `g_aoc_audio_locked`: call `silo_mic_read_pcm_frame(g_aoc_mic_ring_pa, 160u)` (writes LE PCM16 to `g_net_tx_buf[0..319]`), encode each sample via `silo_mic_pcm16_to_ulaw(s16)` for live RTP PCMU uplink!
     - Otherwise keep the existing DTMF/haptic cue fallback (`tone = (g_call_flags & 1u) ? 3u : g_call_dtmf_tone`).
4. **Boot-default note:** Keep `pixel_main.c:15739` calling `silo_audio_init()` (safely muted standby). Never auto-unmute at boot!

---

## 5. Offline Verification Metrics

| Target | Exports | `.o` Size | Stripped PIE `.elf` Size | `UNDEF` | Bad RT Syms |
|---|---:|---:|---:|---:|---|
| `SiloTrustyTipc.lean` | 19 | 189,000 B | 22,600 B (`-s`, `37,176 B` unstripped) | `0` | `NONE` |
| `SiloAudio.lean` | 14 | 77,632 B | 7,864 B (`-s`, `11,968 B` unstripped) | `0` | `NONE` |
| `SiloMic.lean` | 74 | 208,120 B | 25,584 B (`-s`, `37,560 B` unstripped) | `0` | `NONE` |

- Lean 4 compiler (`lean4-stack-v4 -c`): **0 errors, 0 warnings**; all kernel-checked `decide` proof bundles PASS (including `pcm16_voip_frame_helpers_verified` for Wave 7 PCM16/CHIPID/`div6`, Wave 8 gain clamps `[-720, +240]` cB / `[-300, +30]` dB, `pcm16ToneSamplePure` for `freqStep=1024` = exact `750.0 Hz @ 48 kHz` 64-sample period `0 -> 0x7FFE -> 0 -> 0x8002 -> 0`, and Wave 8 Phase 8 `div6ExactS16Pure`/`interp6S16Pure` linear-interp `0 -> 600`, `-600 -> 600`, full-scale swings, `40 * 12 * 2 < 1024`, `aoc_ipc_spec_v4_verified` with FDT `mailbox-wc` mapping, `aoc_control_ring_verified`, `aoc_tlv22_heap_layout_verified`, `hwmgr` slice bounds/packing proofs, `cs35_tdm_pll_vol_safety_verified` with `isSafeChimeVolCode`, and `packAocSuperbinInfo`/`isValidPcmFrameRange` proofs).
- Host C smoke tests (`-Wall -Wextra -Werror`, trapping `initialize_Init`/`lean_alloc_ctor`/`lean_dec_ref`): `/tmp/silo_aoc_build/voip_pcm_smoke_w7` -> **`WAVE7_AOC_HOST_SMOKE_ALL_PASS`**; `/tmp/silo_aoc_build/audio_w8p7_smoke` -> **`AUDIO_W8_PHASE7_SMOKE_ALL_PASS`**; `/tmp/silo_aoc_build/audio_w8p8_smoke` -> **`AUDIO_W8_PHASE8_SMOKE_ALL_PASS`** (Wave 8 Phase 8 `upsample_8k_mono_to_48k_stereo` ramps, full-scale swings, `750 Hz`/`1000 Hz` sine + zero-crossing checks, `decimate_48k_to_8k(80u)` exact signed round-trip + mixed signs, `750 Hz` tone check, `tx_buf[1024..1599]` canary untouched).
- `python3 drivers/audio/mic_ctl.py --self-test`: **`22/22 PASS`**.
- Zero edits to `pixel_main.c`, `build_pixel.sh`, or git state; zero USB-C calls by `@audio-aoc`.
