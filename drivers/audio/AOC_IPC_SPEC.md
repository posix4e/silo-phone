# AoC IPC & ALSA Protocol Specification (`komodo` / Tensor G4, build `1050`)

Byte-exact reverse-engineered protocol reference for bringing up live audible `CS35L41` speaker playback (`audio_playback0` via `audio_output_control`), live DMIC capture (`audio_capture0` via `audio_input_control`), and optional 8 kHz VoIP (`audio_voip_rx` / `audio_voip_tx`) on Pixel 9 Pro XL (`AOC rev : 3.5 [ZUMA A0] - build = 1050`).

Sources verified (read-only):
- Live device modules: `aoc_core.ko`, `mailbox-wc.ko`, `aoc_control_dev.ko`, `aoc_alsa_dev.ko`, `aoc_alsa_dev_util.ko`, `aoc_unit_test_dev.ko`, `snd-soc-cs35l41.ko`
- Live firmware & merged FDT: `aoc.bin` (`15231849-polygon`, `29,076,160 B`), sanitized merged FDT AoC/mailbox nodes (`aoc_fdt_sanitized.txt`)
- Live device configs: `mixer_paths.xml`, `audio_platform_configuration.xml`
- Live IPC dump (`0x95C00000`, `8,960 B`, captured post-`GSA_AOC_START`): see [AOC_BRINGUP_NOTES.md](AOC_BRINGUP_NOTES.md)
- Repo context: [SiloMic.lean](SiloMic.lean), [SiloAudio.lean](SiloAudio.lean), [mic_ctl.py](mic_ctl.py), [../../pixel_main.c](../../pixel_main.c), [../../pixel_boot.S](../../pixel_boot.S)

All multi-byte integer fields on the wire and in shared DRAM are **little-endian**.

---

## 1. Build-1050 Control Block & Ready Condition

### 1.1 `struct aoc_control_block` at `ctrlPhys = 0x95C00000`

Located at `aoc_reserve_base (0x94000000) + ipc_off (0x1C00000) = 0x95C00000`:

| Offset | Size | Field | Live `build = 1050` value | Notes |
|---:|---:|---|---|---|
| `+0x00` | 4 | `u32 magic` | `0x00000000` | `aoc_core.ko` expects **`0xA0C00A0C`** |
| `+0x04` | 4 | `u32 fw_version` | `0x00000000` | Populated by AoC |
| `+0x08` | 4 | `u32 hw_version` | `0x00041A53` | IPC / HW version word |
| `+0x0C` | 4 | `u32 status` | `0x00000000` | Control block status |
| `+0x10` | 8 | `u64 supported_features` | `0x0000000000000000` | Feature bitmask |
| `+0x18` | 4 | `u32 services` | `0x0000005E` (`94`) | Descriptor count |
| `+0x1C` | 4 | `u32 service_size` | `0x0000005C` (`92`) | Descriptor stride in bytes |
| `+0x20` | 4 | `u32 services_offset` | `0x000000C0` (`192`) | Relative to `0x95C00000` |
| `+0x24` | 48 | `char fw_version_name[48]` | `"AOC sha: [69c54f968b286e44cfeaa64b050c718ce51684"` | NUL-free full 48 B |
| `+0x54` | 48 | `char hw_version_name[48]` | `"AOC rev : 3.5 [ZUMA A0] - build = 1050\0..."` | Zero-padded |
| `+0x84` | 8 | `u64 system_clock_offset` | `0x0000000000000000` | Read by `clock_offset_show` (`aoc_core.ko:0x20c4`) |
| `+0x8C` | 52 | *(reserved / zero)* | all `0x00` | Pads header to `0xC0` |

### 1.2 Pre-Boot Handshake Written by `aoc_core.ko`

`aoc_fw_callback` (`aoc_core.ko:0x2654..0x2e1c`) writes the 22-entry TLV parameter block (`magic = 0x0A0CDA7A`, `count = 22`, `total_bytes = 276 = 0x114`, keys `0x1001..0x1017` skipping `0x1004`) via `aoc_pass_fw_information` (`0x3398`) directly to `dram_base + ipc_off` (`0x95C00000`, `0x2db0..0x2dc0`) **before** calling `gsa_send_aoc_cmd(dev, 1)` (`0x2e1c`) on fused silicon (or `aoc_release_from_reset` `0xabc4` on non-GSA silicon, which sets bit 0 of `sram + dt_pcu_db_set_or_reset_off`). `pixel_main.c` performs this TLV write via `silo_aoc_patch_header(0x95C00000, ...)` followed by Trusty `hwmgr.aoc` `START`.

Two additional `aoc_core.ko` details matter for the handshake:
- **Exact TLV keys `0x1010..0x1017` (`aoc_core.ko:0x270c..0x28ec`):** `0x1010 = dev+0x390` (speaker ultrasonic flag), `0x1011 = get_random_u32()` (seed; A32 scrubs it to `0` at `0x7801bbf6` after reading), `0x1012 = gs_chipid_get_revision()` (`socRev`), `0x1013 = gs_chipid_get_type()` (`socType`), `0x1014 = gnss-type`, `0x1015 = dev+0x394` (`flag3`), `0x1016 = gs_chipid_get_product_id()` (`socProdId`), `0x1017 = wifi-chip`. (`SiloMic.lean` matches this order verbatim.)
- **`aoc_req` (`0x154B0000`) assertion/clear:** `aoc_fw_callback:0x2a78` calls `request_aoc_on` (`0xa36c`) to write **`1` to `0x154B0000`** before `gsa_send_aoc_cmd(1)`. After AoC publishes `0xA0C00A0C` and rings the AP mailbox (`aoc_mbox_rx_callback:0x3644..0x3694`), `aoc_did_become_online:0x45e0` writes **`0` to `0x154B0000`**.
- **Superbin IOMMU tables:** `aoc.bin` headers at `0x1560` and `0x1580` are all zeros (`off = 0, sz = 0`), so `aoc_configure_iommu` maps 0 dynamic entries; AoC DMA-writes `0x95C00000`, `logging`, and `debug` directly.

### 1.3 Why `HDR[0] == 0` in the Live Dump — Exact Ready Semantics

1. **`aoc_core.ko` from this exact phone still requires `*(u32 *)0x95C00000 == 0xA0C00A0C`.** Every runtime gate checks it verbatim:
   - `aoc_fw_ready` (`0x6510`), `aoc_num_services` (`0xa164`), `aoc_mbox_rx_callback` (`0x3658`, `0x36b8`), `aoc_did_become_online` (`0x4598`), `aoc_core_suspend` (`0xef0`), `aoc_core_resume` (`0x10c0`), `aoc_service_read*` / `aoc_service_write*`.
   - Nothing in `aoc_core.ko` ever writes `0xA0C00A0C`. Only `aoc_take_offline` (`0x1380`) writes `0` to `+0x00`. Therefore **AoC firmware itself** sets `magic = 0xA0C00A0C` once IPC initialization completes.
2. **Live `aoc_ipc_live.bin` proves AoC booted and executed firmware code:**
   - `+0x08..+0x83` contains the full build-1050 header and all `94` service descriptors (`0xC0 + 94 * 0x5C = 0x2288`).
   - Service `[15] logging` (`Q, d0=0x13C000, sz=0x80, n=256`) has **`bw=256, br=0, wo=0`**.
   - Service `[16] debug` (`Q, d0=0x145000, sz=0x80, n=32`) has **`bw=32, br=0, wo=0x20`**.
   - All audio/control services (`[0]`, `[9]`, `[11]`, `[26]`, `[40]`, `[54]`, `[59]`) remain at `bw=br=wo=ro=0`.
3. **Operational ready rule (fail-closed):**
   - **Read-only table inspection:** accept `magic == 0xA0C00A0C` OR (`magic == 0 && hw_version == 0x00041A53 && services in 1..128 && service_size == 0x5C && services_offset == 0xC0`) — matching `silo_aoc_describe_service` (`bit62 = (magic == 0xA0C00A0C)`).
   - **Live IPC / audio bring-up:** **do NOT spoof `0xA0C00A0C` from the AP.** Wait for AoC to publish `magic == 0xA0C00A0C` (after D-cache invalidate on `0x95C00000..0x95C02300`).
   - **Live boot-log verification (post-`GSA_AOC_START`, `logging` `[15]` & `debug` `[16]` drained read-only):**
     - **All 3 DSP cores (`H1 [4]`, `H0 [3]`, `F1 [2]`) booted FreeRTOS 10.4.5 cleanly** at `786 MHz`, reporting `board : KM4 (id = 0x00040802, revision = 0x00010000)` and `HW : AOC rev : 3.5 [ZUMA A0] - build = 1050` with zero panics, asserts, or TLV rejections (`0x1012..0x1017` being zero did **not** halt boot; `0x1011` is the random seed).
     - `A3` slot `[46]` logs `memory_exception.cc, 144: Turning MIF on due to memory fault: [0] 0x7800d1c4 mainTask` (lazy MIF power-on).
     - `F1` slot `[42]` logs `AT: AP ring push audio_rtp_tx core 3 ch 14` — confirming `irq_index = 30 -> (inst = 1, ch = 14)` (`ch = irq_index & 0xF`).
     - `F1` slot `[44]` logs `MMAP supported (unified ring/mmap heap) - base 0xba17c000 (sz:8388608)` (`0x94000000` maps to AoC VA `0xB8000000`, `0x95C00000` maps to AoC VA `0xB9C00000`).
     - `F1` slot `[195]` logs `audio_capture0 set threshold 960` (`480` mono S16LE frames = `10 ms` at `48 kHz`), and `H1`/`H0` completed `AudioInCtrlHF1` (`0x0005`, `0x012c`, `rc: 0`), `lvm`/`WAVES_PRO`/`AUXEL` loads, and `AudOutCtrlH0` (`0x0136 rc: 0`) right at slot `[255]` when the `256`-slot `logging` ring filled up (`bw=256, br=0`).
     - **Next diagnostic step:** Drain `logging` (`[15]`, advance `br` to `bw`, `ro = bw % 256`, `dc cvac` + `dsb sy`) to observe any post-`[255]` lines from `A3` (specifically `"On Zuma/ZumaPro silicon: disabling hardware monitor mode"` from `0x4001212c`, which proves `0x400120de` ran). Do **not** spoof `0xA0C00A0C` from the AP.

### 1.4 Verbatim `aoc.bin` (`15231849-polygon`) `0xA0C00A0C` Writer & Why `HDR[0]` Stayed `0`

Superbin metadata table (`0x1070 = 0xC000` -> file offset `0xD000`, 26 `0xBEEFBEEF` entries, stride `0x28`):
- **Entry `[0]`:** A32 DRAM code/data (`file 0xE000..0xB64A40`, `sz = 0xB56A40`, AP/superbin VA `0x9800D000`, **A32 VA `0x7800D000`** — `0x20000000` alias).
- **Entry `[1]`:** A32 SRAM (`file 0xB64A40..0x1664A40`, `sz = 0xB00000`, **A32 VA `0x40000000`**).
- **A32 TLV parser (`0x7801bb66..0x7801bc7e`):** reads `0xB9C00000` (`magic == 0x0A0CDA7A`), dispatches keys `0x1001..0x1017` via `tbb [pc, r0]`, and scrubs key `0x1011` (`seed`) to `0` at `0x7801bbf6`. No rejection or halt path exists for `0x1012..0x1017 == 0`.

**Only writer of `0xA0C00A0C` in A32:** `HostManagerReal::SetReady(this=r0, bool ready=r1)` at A32 VA **`0x4002a2f4`** (file `0xB8ED34`, `HostManagerReal` vtable `0x400b97a0` slot `+0x0C`; `this` stored at `[g_env + 0x6C]`):

```c
/* Disassembled verbatim from aoc.bin file 0xB8ED34..0xB8EDA0 (Thumb-2 VA 0x4002a2f4): */
uint8_t *ctrl = *(uint8_t **)0x4011f5ac;          /* 0xB9C00000 -> PA 0x95C00000 */
*(uint64_t *)(ctrl + 0x84) = *(uint64_t *)0x4011f4a0; /* system_clock_offset (init 0 at 0x400480e4) */
*(uint32_t *)(ctrl + 0x00) = ready ? 0xA0C00A0Cu : 0u;
static const uint32_t sig[4] = { 0x80808080u, 0x84848484u, 0x88888888u, 0x8C8C8C8Cu }; /* 0x400b97d0 */
mbox->vtable[0x0C / 4](mbox, sig, 4, 0);          /* rings INTGR1 (mbox + 0x40 = 1u << ch) */
```

(The only other two `0xA0C00A0C` literal-pool entries in the entire 29 MB superbin are in Xtensa `F1` at file `0xF2BA58` and `3z` at `0x1144460`; `HostManagerReal::dtor` at `0x7800da1e` does **not** clear `ctrl->magic`.)

**Only caller of `SetReady(true)` in A32:** `mainTask` (`0x40011f74..0x400120e6`, file `0xB769B4..0xB76B26`), with **no** AP-mailbox or `aoc_req` wait gate inside `mainTask`:
1. `0x40011fc6`: `SetCoreState(5, 1)`
2. `0x40011fd2`: `WaitForCoreStatus(0x1C, 2)` — blocks until **`F1 [2]`**, **`H0 [3]`**, and **`H1 [4]`** all report state `>= 2`.
3. `0x40011fd6..0x40012012`: resolves AP IPC services `0` (`control`), `0x11` (`factory_diag`), `0x13` (`uwb_service`), `0x06` (`com.google.umfw_stat`).
4. `0x40012016..0x40012042`: constructs `"CNTRL"` `CmdThread`.
5. `0x40012046..0x40012076`: calls `SysMem->vtable[0](2, 0, 0, 0)`, then synchronous `CmdThread::SendCmd(cmd=1, len=8, timeout=-1)` (`0x4002cdac` -> `0x4002cc34`) on `SysMem+4` (`0x40012070`) and `"CNTRL"` (`0x40012074`).
6. `0x4001207a..0x40012090`: verifies `apm_mailbox != NULL`, registers `AudioPowerChangeHandler` (`0x40012207`).
7. `0x40012094..0x400120a8`: `SetCoreState(3, 0)`, `SetCoreState(4, 0)`.
8. `0x400120ac..0x400120d8`: writes `*(u32 *)0x8140201c = 1`, posts event `6` (`0x40032178`), registers leak trap (`0x40012235`), calls `sleep(100)` (`0x40032936(100)`).
9. `0x400120de..0x400120e6`: calls **`HostManagerReal::SetReady(1)`** -> publishes **`0xA0C00A0C`** at `0x95C00000` and rings AP `INTGR1` (`+0x40`).
10. `0x400120e8..0x4001214a`: if monitor mode is not disabled (`*(*0x4012022c + 0x1179) == 0`), writes `*(u32 *)0x8140600c = 1` and logs `"On Zuma/ZumaPro silicon: disabling hardware monitor mode"`.

**Exact diagnosis of `HDR[0] == 0` on live `build = 1050`:**
- **Not a dirty cache line:** `HDR[2] = 0x00041A53` and `HDR[9..15]` (`"AOC sha: ..."`) share the **exact same 64-byte cache line** as `HDR[0]` (`0x95C00000..0x95C0003F`) and were visible in DRAM while `HDR[0]` remained `0`.
- **Not a post-ready overwrite:** nothing in `HostManagerReal` clears `ctrl->magic` after `SetReady(1)`, so `mainTask` **had not yet reached `0x400120de`** when `aoc_ipc_live.bin` was captured.
- **Actionable Wave 5 AP recipe (matching `aoc_core.ko` verbatim):**
  1. Write `1` to `aoc_req` (`0x154B0000`) **before** `gsa_send_aoc_cmd(1)` (matching `aoc_core.ko:0x2a78`, `request_aoc_on:0xa36c`).
  2. Poll `0x95C00000` (with `dc civac`) for `0xA0C00A0C` while **draining `[15] logging` and `[16] debug`** — do not assume `3.0 s` (`60 x 50 ms` in `pixel_main.c:13126..13131`) is sufficient if `F1`/`H0`/`H1` init takes longer, and inspect post-`[255]` log slots to distinguish a stall in `0x40011fd2` (`WaitForCoreStatus`), `0x40012070`/`0x40012074` (`SysMem`/`CNTRL` `cmd=1`), or `0x4001207a` (`apm_mailbox`), vs completion (`0x4001212c`).
  3. Once `HDR[0] == 0xA0C00A0C` appears (and optionally after observing/acking `INTSR1`/`INTCR1` on `mbox@15200000`), write **`0` to `0x154B0000`** (matching `aoc_did_become_online:0x45e0`).

### 1.5 Live Wave 5b / `#111` Stall Root Cause (`platform_bt_init` -> `RequestSysmem`)

Live Wave 5b (`pd=1 req=1 st=1`, `5 ms` pre-drain, `INTCR1` `0x15200044 = 0x401` acked) is 100% deterministic: `m0=0x0 m1=0x0 d15=312 h0=0x0` from `t=1000..10000 ms`, halting right after `abs=312` (`BtChreTaskWorker(0x40132550) wdog token 10`). Note `d16` (debug) read `235` in `#111` vs `124` in Wave 5b (unexamined delta — possibly drain count/timing or extra debug lines).

- **Exact blocking call chain in `aoc.bin`:**
  1. `mainTask` (`0x40011f74`) step 4 (`0x40012042`) calls `CNTRL::ctor` (`0x40014400 -> 0x7802547e`) -> `0x78025750` -> `0x78025cc8 -> 0x400746de` (`USF init`) -> `0x40074750` -> `platform_bt_init` (`0x400933b6`) -> `0x40093408` (logs `BtChreTaskWorker`). Step 5 (`0x40012046`) and `SetReady(1)` (`0x400120de`) are therefore never reached.
  2. `0x40093514` (`0x400935e4 -> 0x4008b314`) looks up `get_service(22)` (`chre_bt_offload_ctl`), `get_service2(66)` (`chre_bt_offload_data_rx`, global `[90]`), and `get_service2(65)` (`chre_bt_offload_data_tx`, global `[89]`; `get_service2` indexes the ring table starting at global `[24] audio_bulk_tx`). All three have `core_id == 1` (`A32`) with no waits or HW accesses.
  3. **`0x40093518` (`0x400823fc -> 0x40074958(0x40102bb8, 1) -> 0x40074c4e -> 0x40074cd8` `dram_vote_client.cc`)** calls `dvfs_vote(0xd "CHRE", 0x189)` (`0x4003c02c`), then `SysMem->vtable[0](SysMem, 2, 1, 3, 0)` (`0x40047742`, blocking `r2=1`, `request_type=2` increments `cfg+0xefc` SLC vote). On A32 (`[SysMem+0x154]==0`), `0x40047a8c` calls `SysMem->vtable[14]` (`0x40046c18`) directly to wake `RequestSysmem` (`0x40047108`), and `mainTask` blocks indefinitely (`timeout=-1`) on `[SysMem+0x144]` (`0x400479c4`).
  4. `RequestSysmem` (`0x40047108`) writes `*(u32 *)0x81409000 = 3` (`MIF_UP|SLC_UP`, at `0x4004722c` when `cfg+0xf34==0` [also sets `CoreMonitor` bit `8` via `0x400378f6([0x4011ec14], 8)`] or `0x4004717c` when `cfg+0xf34==1`; `MIF_UP` alone is `1` at `0x400471de`), then blocks indefinitely on `mif_wait_queue_` (`[SysMem+0x1378]`, IRQ `5`) and/or `slc_wait_queue_` (`[SysMem+0x137c]`, IRQ `6`). Only `0x400469fc` (AoC internal IRQ `5/6`, reading `[0x4011ed10]+0xa028/0xa000`) gives those semaphores.
  5. `0x4009351c/22/28/da -> 0x40093586` (`0x40093f90`) and `0x40074754` (`return 1`) -> `0x4007477e` (`ChreUsfWorker`, never printed) contain no blocking HW waits.
- **No AP-side `aoc_core.ko` trigger for IRQ `5/6`:**
  - `disable_power_mode(0, 1)` / `enable_power_mode(0, 1)` (`exynos-cpupm.ko`) only suppress AP `SICD`/`CPD` entry for `2 s` during `aoc_fw_callback`; bare-metal EL2 never enters `SICD`/`CPD`.
  - `acpm_ipc_request_channel` (`platform_specific_probe:0xa458`) only registers `acpm_aoc_reset_callback` (`0xa4cc`); `aoc_fw_callback` sends zero `acpm_ipc` messages.
  - `slc_acpm.ko` (not `aoc_core.ko`) speaks to `ACPM` for SLC partitioning (`acpm_ipc_send_data`), and `aoc_core.ko` has no handler for `MIF_UP`/`SLC_UP`. Thus IRQ `5/6` is driven by **Exynos `APM`/`ACPM` hardware (or `ACPM`-configured SLC state)**, not by `aoc_core.ko` or the AP-to-AoC mailbox.
- **Live NS-EL2 observation:** reading `0x18409000` (with `pd_aoc=1`) raised a Synchronous External Abort (`esr=0x96000010`, `DFSC=0x10`, caught safely by Crash Guard), confirming `0x81409000` is not directly readable from NS-EL2 at `0x18409000`. Note: whether `RequestSysmem` is stalled specifically waiting on `IRQ 5/6` (vs `dvfs_vote` `0x4003c02c`) could not be read back from NS-EL2 for that reason.

---

## 2. AP -> AoC Doorbell MMIO & EL2 Allowlist Status

### 2.1 When a Doorbell Is Required (`aoc_core.ko:0x8f78..0x8fa4`)

From `aoc_service_write_timeout`:

```c
uint32_t flags = desc->flags;
/* type      = (flags >> 16) & 0x7   (0=Q, 1=R, 2=B)
 * irq_index = (flags >> 19) & 0x1F  (0..31)
 * is_push   = (flags >> 24) & 0x1
 */
if ((flags & 0x01070000u) != 0x00010000u) {
    /* True for ALL Queues (type==0) and ALL push Rings (type==1 && is_push==1).
     * False (doorbell SKIPPED) for non-push Rings (type==1 && is_push==0). */
    mbox_send_message(mboxes[irq_index].chan, NULL);
}
```

Service-by-service doorbell requirement from live `aoc_ipc_live.bin`:

| Idx | Service | Type | `flags` | `irq_index` | `is_push` | AP->AoC Doorbell? |
|---:|---|---|---|---:|---:|---|
| `0` | `control` | `Q` | `0x00000000` | `0` | `0` | **YES** (instance 0, ch `0`, bit `1 << 0`) |
| `9` | `audio_output_control` | `Q` | `0x00800000` | `16` | `0` | **YES** (instance 1, ch `0`, bit `1 << 0`) |
| `11` | `audio_input_control` | `Q` | `0x00800000` | `16` | `0` | **YES** (instance 1, ch `0`, bit `1 << 0`) |
| `26` | `audio_playback0` | `R` | `0x00A10000` | `20` | `0` | **NO** (non-push ring; AoC polls/DMA-consumes) |
| `40` | `audio_voip_rx` | `R` | `0x00B10000` | `22` | `0` | **NO** (non-push ring) |
| `54` | `audio_capture0` | `R` | `0x00A10000` | `20` | `0` | **NO** (AoC->AP only) |
| `59` | `audio_voip_tx` | `R` | `0x00B10000` | `22` | `0` | **NO** (AoC->AP only) |
| `72` | `audio_rtp_tx` | `R` | `0x01F10000` | `30` | `1` | **YES** (instance 1, ch `14`, bit `1 << 14`) |
| `73` | `audio_rtp_rx` | `R` | `0x00010000` | `0` | `0` | **NO** (AoC->AP only) |

### 2.2 Verbatim `mailbox-wc.ko` Register Map (`google,mailbox-whitechapel`)

Disassembled from `mailbox-wc.ko` (`wc_mbox_probe:0x04`, `wc_int_handler:0x4f4`, `wc_mbox_startup:0x6f8`, `wc_mbox_send_data:0x8a4`, `wc_mbox_peek_data:0xab8`, `wc_mbox_shutdown:0xc4c`, `wc_mbox_last_tx_done:0xdec`). Each controller exposes **16 channels (`0..15`)** and **8 message registers**; `irq_index >= 16` therefore indexes a second controller instance (`inst = irq_index / 16`, `ch = irq_index % 16`).

| Offset | Width | Access | Meaning in `mailbox-wc.ko` |
|---:|---|---|---|
| `base + 0x20` | 32 | W | **`INTGR0` — AP -> AoC doorbell set.** Write `1u << ch` (`dmb oshst; str`). |
| `base + 0x2C` | 32 | R | **`INTSR0` — TX pending/status.** Checked only when `data != NULL`; `last_tx_done` tests `val == 0`. |
| `base + 0x44` | 32 | W | **`INTCR1` — AoC -> AP IRQ clear.** Write `1u << ch` to ack. |
| `base + 0x48` | 32 | RW | **`INTMR1` — AoC -> AP IRQ mask.** Probe writes `0xFFFF` (mask all); `startup` clears `1u << ch`; `shutdown` sets `1u << ch`. |
| `base + 0x4C` | 32 | R | **`INTSR1` — AoC -> AP IRQ status.** Bit `ch` set when AoC rang channel `ch`. |
| `base + 0x80..0x9C` | 8x32 | RW | **`ISSR0..7` — message payload regs.** Skipped when `data == NULL` (always `NULL` from `aoc_core.ko:0x8f98`). |

Exact AP -> AoC doorbell sequence (`aoc_core.ko` passes `data = NULL`, so busy-check on `+0x2C` and writes to `+0x80` are skipped):

```c
/* After writing message + slot header + counters + dsb/cache clean: */
__asm__ volatile("dmb oshst" ::: "memory");
mmio_write32(mbox_base[irq_index >> 4] + 0x20u, 1u << (irq_index & 0xFu));
```

Note on `aoc_core.ko` DT properties: `aoc_platform_probe` (`0x0014..0x0550`) also reads `pcu-base`, `gpio-base`, `pcu-db-set-offset`, `pcu-db-clr-offset`, `mbox-channels`, and `blk_aoc` resource. On `komodo` (`aoc_req` at `0x154B0000` is power-request only: `request_aoc_on:0xa338` writes `val & 1` to `0x154B0000`, `wait_for_aoc_status:0xa1a4` polls `0x154B0040`).

### 2.3 Physical Base Addresses (Verified from Merged FDT) & EL2 Allowlist Status

Confirmed verbatim from the live merged FDT (`aoc_fdt_sanitized.txt`, `aoc@17000000` `ph=0x0346`, `mboxes` length `384 B` = `48` `(phandle, ch)` pairs, `mbox-names = "aoc2ap"`):

| Instance | `irq_index` range | FDT Node & `phandle` | Physical Base | Size | Live `build = 1050` Services |
|---:|---|---|---|---:|---|
| `0` | `0..15` | `mbox@15200000` (`ph=0x0201`) | **`0x15200000`** | `0x1000` | `44/94` (`control` `iq=0`, `debug` `iq=0`, `logging` `iq=10`, `audio_incall_*` `iq=5`, `audio_ap_offload_tx` `iq=12`) |
| `1` | `16..31` | `mbox@15220000` (`ph=0x0202`) | **`0x15220000`** | `0x1000` | `50/94` (**all** audio: `audio_output_control`/`audio_input_control` `iq=16`/`ch=0`, `audio_playback0..5`/`audio_capture0..2` `iq=20`/`ch=4`, `audio_voip_rx`/`tx` `iq=22`/`ch=6`, `audio_playback6` `iq=27`/`ch=11`, `audio_rtp_tx` `iq=30`/`ch=14`) |
| `2` | `32..47` | `mbox@15240000` (`ph=0x0203`) | **`0x15240000`** | `0x1000` | `0/94` (unused by 5-bit `irq_index` in `aoc_service_desc`) |

Additional `aoc@17000000` FDT resources:
- `reg = [0x17000000 / 0x02000000 (blk_aoc), 0x154B0000 / 0x1000 (aoc_req), 0x190C0000 / 0x10000 (s2mpu_s0_aoc)]`
- `memory-region = [0x1FF]` (`aoc@94000000 / 0x03000000`), `iommus = [0x1FE]`, `pd-aoc@15462280` (`ph=0x7D`).
- `aoc_unit_test_dev.ko` was also checked: it is a trivial `"PASS"`/`"FAIL"` unit test module with no mailbox or bring-up protocol logic.

- **Exact audio doorbell writes (`BLK_ALIVE`, NOT inside `BLK_AOC`):**
  - `audio_output_control` (`[9]`, `iq=16`) & `audio_input_control` (`[11]`, `iq=16`): `mmio_write32(0x15220020, 1u << 0)`
  - `control` (`[0]`, `iq=0`): `mmio_write32(0x15200020, 1u << 0)`
  - `audio_rtp_tx` (`[72]`, `iq=30`, `is_push=1`): `mmio_write32(0x15220020, 1u << 14)`
  - `audio_playback0` (`[26]`), `audio_voip_rx` (`[40]`), `audio_capture0` (`[54]`), `audio_voip_tx` (`[59]`): **no doorbell** (`is_push=0`).
- **Existing EL2 MMIO allowlist in [../../pixel_main.c](../../pixel_main.c) (`mmio_window_allowed`, lines `3819..3926`) and [../../pixel_boot.S](../../pixel_boot.S):**
  - `0x15462280`, `0x15462284`: `PMU_ALIVE` `pd_aoc` CFG/STATUS — **allowed**.
  - `0x154B0000..0x154B0FFC`: `BLK_ALIVE` `aoc_req` (`+0x00` req, `+0x40` status) — **allowed** (**NOT** a `mailbox-wc` base; `SiloMic.lean:2005` `isValidAocMboxBase` should be updated to accept `0x15200000` / `0x15220000` / `0x15240000` instead of `0x154B0000`).
  - `0x94000000..0x96FFFFFC`: `aoc_reserve` 48 MiB DRAM carveout — **allowed**.
  - `0x17000000..0x19FFFFFF`: `BLK_AOC` — **NOT allowed** (intentionally; never access when `pd_aoc` is OFF).
  - `pixel_boot.S`: contains no AoC MMIO allowlist or mailbox references.
  - **`0x15200000..0x15200FFC` (`mbox@15200000`) and `0x15220000..0x15220FFC` (`mbox@15220000`): NOT currently in `mmio_window_allowed()`.** Add only those two 4 KiB windows (strictly gated behind `pd_aoc` ON + `el2_guard_enter`).

---

## 3. `aoc_service_desc` Layout, Queue/Ring Semantics & Cache Discipline

### 3.1 Descriptor Table Layout (`aoc_core.ko:0x654c..0x7b88`, `0x8cac`)

Base = `ctrlPhys + services_offset` (`0x95C000C0`), count = `94`, stride = **`0x5C` (92 B)**, little-endian:

```c
struct aoc_dir_desc {         /* 0x1C (28) bytes */
    uint32_t ring_off;        /* +0x00: byte offset relative to ctrlPhys (0x95C00000) */
    uint32_t ring_size;       /* +0x04: R = ring byte size; Q = slot size in bytes */
    uint32_t n_slots;         /* +0x08: R = 1; Q = number of slots */
    uint32_t bytes_written;   /* +0x0C: R = monotonic byte count; Q = monotonic msg count */
    uint32_t bytes_read;      /* +0x10: R = monotonic byte count; Q = monotonic msg count */
    uint32_t write_offset;    /* +0x14: R = byte offset [0, ring_size); Q = slot index [0, n_slots) */
    uint32_t read_offset;     /* +0x18: R = byte offset [0, ring_size); Q = slot index [0, n_slots) */
} __attribute__((packed));

struct aoc_service_desc {     /* 0x5C (92) bytes */
    char     name[32];        /* +0x00..0x1F: NUL-terminated ASCII name */
    uint32_t flags;           /* +0x20: [18:16] type (0=Q,1=R,2=B), [23:19] irq_idx, [24] is_push */
    struct aoc_dir_desc dir0; /* +0x24..0x3F: AoC -> AP (RX from AP perspective) */
    struct aoc_dir_desc dir1; /* +0x40..0x5B: AP -> AoC (TX from AP perspective) */
} __attribute__((packed));
```

Note on live `[16] debug` anomaly: `wo` read `0x20` while `n=32, bw=32`, so **always** index Queue slots using **`counter % n_slots`** (exact match with `aoc_core.ko:0x7a28` / `0x76bc`) rather than trusting `write_offset`/`read_offset`.

### 3.2 Key Audio & Control Service Geometry (Live `0x95C00000`)

| Idx | Name | Type | `dir0` (AoC -> AP) `PA`, `sz`, `n` | `dir1` (AP -> AoC) `PA`, `sz`, `n` | Max Q payload |
|---:|---|---|---|---|---:|
| `0` | `control` | `Q` | `0x95C04000`, `0x400`, `2` | `0x95C03000`, `0x400`, `1` | `1016 B` |
| `9` | `audio_output_control` | `Q` | `0x95D2B000`, `0x40`, `64` | `0x95D2A000`, `0x40`, `64` | **`56 B`** |
| `11` | `audio_input_control` | `Q` | `0x95D2F000`, `0x400`, `4` | `0x95D2E000`, `0x400`, `4` | **`1016 B`** |
| `26` | `audio_playback0` | `R` | *(unused)* | `0x95D5C000`, `0x3C00` (`15 KiB`), `1` | — |
| `40` | `audio_voip_rx` | `R` | *(unused)* | `0x96A14000`, `0x4000` (`16 KiB`), `1` | — |
| `54` | `audio_capture0` | `R` | `0x96AA0000`, `0x16800` (`90 KiB`), `1` | *(unused)* | — |
| `59` | `audio_voip_tx` | `R` | `0x96AF2000`, `0x4000` (`16 KiB`), `1` | *(unused)* | — |

### 3.3 Queue (`type == 0`) Framing & Exact R/W Sequence

Each slot begins with an **8-byte AoC queue slot header** (`aoc_service_write_message:0x7a04..0x7a70`, `aoc_service_read_message:0x76a8..0x7714`):

```c
struct aoc_queue_slot_hdr {   /* 8 bytes at slot + 0x00 */
    uint16_t payload_len;     /* +0x00: exact payload bytes following this header */
    uint16_t reserved[3];     /* +0x02..0x07: zero */
} __attribute__((packed));    /* payload bytes follow at slot + 0x08 */
```

Max payload = `(slot_size >= 9) ? (slot_size - 8) : 0`.

**AP -> AoC Queue write (`dir1`):**
1. Cache-invalidate descriptor `dir1` (64-byte line covering `svcPa + 0x40..0x5B`, `dc ivac` / `civac` + `dsb sy`).
2. Read `bw = dir1.bytes_written`, `br = dir1.bytes_read`. Fail if `((uint32_t)(bw - br)) >= n_slots` or `len > slot_size - 8`.
3. `slot_pa = ctrlPhys + dir1.ring_off + (bw % dir1.n_slots) * dir1.ring_size`.
4. Write 8-byte header `{ (uint16_t)len, 0, 0, 0 }` at `slot_pa`, then copy `len` payload bytes to `slot_pa + 8`.
5. Clean cache lines covering `[slot_pa, slot_pa + 8 + len)` (`dc cvac`), execute **`dsb st`**.
6. Update `dir1.bytes_written = bw + 1`, `dir1.write_offset = (dir1.write_offset + 1) % dir1.n_slots` (`dmb oshst` between payload and counter write).
7. Clean cache line covering `svcPa + 0x40..0x5B` (`dc cvac`), execute **`dsb sy`**.
8. Ring doorbell: write `1u << (irq_index & 0xF)` to `mbox_base[irq_index >> 4] + 0x20`.

**AoC -> AP Queue read (`dir0`):**
1. Cache-invalidate descriptor `dir0` (`svcPa + 0x24..0x3F`, `dc civac` + `dsb sy`).
2. `avail = min((uint32_t)(dir0.bytes_written - dir0.bytes_read), dir0.n_slots)`. Return `0` if `avail == 0`.
3. `slot_pa = ctrlPhys + dir0.ring_off + (dir0.bytes_read % dir0.n_slots) * dir0.ring_size`.
4. Cache-invalidate `[slot_pa, slot_pa + dir0.ring_size)` (`dc civac` + `dsb sy`).
5. Read `uint16_t len = *(uint16_t *)slot_pa`. Fail if `len > out_cap` or `len > dir0.ring_size - 8`.
6. Copy `len` bytes from `slot_pa + 8` into `out_buf`.
7. Update `dir0.bytes_read = br + 1`, `dir0.read_offset = (dir0.read_offset + 1) % dir0.n_slots`.
8. Clean cache line covering `svcPa + 0x24..0x3F` (`dc cvac`), execute **`dsb sy`**.

### 3.4 Ring (`type == 1`) Framing & Exact R/W Sequence

Raw contiguous byte ring (`ring_base = ctrlPhys + ring_off`), **no 8-byte slot header**.

**AP -> AoC Ring write (`dir1`, e.g. `audio_playback0`, `audio_voip_rx`):**
1. Invalidate `dir1` descriptor (`dc civac` + `dsb sy`).
2. `used = (uint32_t)(dir1.bytes_written - dir1.bytes_read)`. `avail = (used >= ring_size) ? 0 : (ring_size - used)`. Check `len <= avail` (note: `aoc_service_write_message:0x792c` only checks `len <= ring_size`, relying on the caller to enforce `avail`; EL2 must enforce `len <= avail` to prevent overwrite).
3. Copy `len` bytes starting at `ring_base + dir1.write_offset`, wrapping at `ring_size` (`first = min(len, ring_size - wo)`, `rem = len - first`).
4. Clean written cache line(s) (`dc cvac`), execute **`dsb st`**.
5. Update `dir1.bytes_written += len`, `dir1.write_offset = (wo + len) % ring_size`.
6. Clean `dir1` descriptor line (`dc cvac`), execute **`dsb sy`**.
7. Do **NOT** ring mailbox doorbell when `is_push == 0` (`audio_playback0`, `audio_voip_rx`).

**AoC -> AP Ring read (`dir0`, e.g. `audio_capture0`, `audio_voip_tx`):**
1. Invalidate `dir0` descriptor (`dc civac` + `dsb sy`).
2. Check overflow (`aoc_service_read_message:0x75c8..0x7654`): if `(uint32_t)(bw - br) > ring_size`, drop oldest `drop = (bw - br) - ring_size` bytes by advancing `br += drop` and `ro = (ro + drop) % ring_size`.
3. `avail = min((uint32_t)(bw - br), ring_size)`. Copy `take = min(avail, out_cap)` bytes from `ring_base + ro` (wrapping at `ring_size`) **after** invalidating `[ring_base, ring_base + ring_size)` (or the touched wrapped sub-ranges) via `dc civac` + `dsb sy`.
4. Update `dir0.bytes_read += take`, `dir0.read_offset = (ro + take) % ring_size`.
5. Clean `dir0` descriptor line (`dc cvac`), execute **`dsb sy`**.

### 3.5 Note on `aoc_audio_control` Transport (`aoc_alsa_dev_util.ko:0xcccc..0xcff4`)

Every command in Section 4 is sent through `aoc_audio_control(queue_name, msg, len, reply_opt, dev)`:
1. Drain any stale reply waiting in `queue_name`'s `dir0` (read up to `1024 B`).
2. Write `msg` (`len` bytes) into `queue_name`'s `dir1` + ring doorbell (`irq_index = 16`).
3. Poll `queue_name`'s `dir0` up to `125` jiffies (`175` jiffies if `cmd_id == 0x0115`).
4. If reply length is `4` bytes, treat it as a little-endian `int32_t` status/ack (`0` = OK); otherwise copy reply payload if requested.

---

## 4. Verbatim ALSA Control Messages & Bring-Up Ordering

Disassembled from `aoc_alsa_dev_util.ko`, `aoc_alsa_dev.ko`, and `mixer_paths.xml`.

### 4.1 Common 8-Byte Control Command Header (inside Queue payload at `+0x00`)

```c
struct aoc_cmd_hdr {          /* 8 bytes, immediately after aoc_queue_slot_hdr */
    uint8_t  msg_type;        /* +0x00: 0x00 */
    uint8_t  seq_id;          /* +0x01: wrapping monotonic counter (++cmd_cntr_) */
    uint16_t total_size;      /* +0x02: total payload bytes INCLUDING this 8 B header */
    uint32_t cmd_id;          /* +0x04: command ID (lower u16 meaningful, upper u16 = 0) */
} __attribute__((packed));
```

### 4.2 Playback Control Commands (`audio_output_control`, service `[9]`, `Q`, `iq=16`, max `56 B`)

| `cmd_id` | Size | Function (`aoc_alsa_dev_util.ko`) | Purpose |
|---|---:|---|---|
| `0x00CE` (`206`) | `28 B` | `aoc_audio_set_params` (`0x15210..0x1532c`) | Playback stream format (part 1) |
| `0x012A` (`298`) | `18 B` | `aoc_audio_set_params` (`0x15334..0x1539c`) | Playback period/buffer geometry (part 2) |
| `0x010F` (`271`) | `11 B` | `aoc_audio_path_bind` (`0x10b24`) | Bind/unbind playback EP -> BE sink |
| `0x010E` (`270`) | `11 B` | `aoc_set_sink_mode` (`0xf3b0`) | Set BE sink processing mode |
| `0x00D1` (`209`) | `18 B` | `aoc_audio_volume_set` (`0xcbbc`) | Per-stream volume (skipped if `stream_id == 10`) |
| `0x00C9` (`201`) | `10 B` | `aoc_audio_start` (`0x1386c`) / `stop` (`0x13bd4`) | Start (`enable=1`) or stop (`enable=0`) playback stream |
| `0x0102` (`258`) | `8 B` | `prepare_voipcall` (`0x15d68`) | Prepare VoIP call graph (header only; once per call) |
| `0x0103` (`259`) | `8 B` | `teardown_voipcall` (`0x15ec0`) | Tear down VoIP call graph (header only) |

```c
/* 0x00CE (28 B) — Playback format (part 1) */
struct aoc_pb_set_params1 {
    struct aoc_cmd_hdr hdr;   /* +0x00: {0, seq, 28, 0x00CE} */
    uint32_t reserved0;       /* +0x08: 0 */
    uint32_t ref_rate_hz;     /* +0x0C: hardcoded 48000 (0x0000BB80) */
    uint32_t reserved1;       /* +0x10: 0 */
    uint8_t  channels;        /* +0x14: e.g. 2 (stereo) */
    uint8_t  bit_depth_code;  /* +0x15: 8b=0, 16b=1, 24b=2, 32b=3  (min((bits-8)>>3, 3)) */
    uint8_t  rate_code;       /* +0x16: 8k=0, 16k=1, 44.1k=4, 48k/default=5 */
    uint8_t  not_float;       /* +0x17: 1 = integer PCM, 0 = float */
    uint8_t  reserved2;       /* +0x18: 0 */
    uint8_t  stream_id;       /* +0x19: pcm_dev_id (EP1=0, EP2=1, ..., 7->10 for VoIP) */
    uint8_t  enable_flag;     /* +0x1A: 1 */
    uint8_t  format_extra;    /* +0x1B: 0 (normal PCM), 3 (VoIP/stream 10), 4 (compress/aux) */
} __attribute__((packed));

/* 0x012A (18 B) — Playback/VoIP period & buffer geometry (part 2) */
struct aoc_pb_set_params2 {
    struct aoc_cmd_hdr hdr;   /* +0x00: {0, seq, 18, 0x012A} */
    uint8_t  stream_id;       /* +0x08: same stream_id as 0x00CE */
    uint32_t period_bytes;    /* +0x09: unaligned LE, (period_frames * frame_bits) / 8 */
    uint32_t buffer_bytes;    /* +0x0D: unaligned LE, (buffer_frames * frame_bits) / 8 */
    uint8_t  arg;             /* +0x11: format_extra for playback (0/3/4); hardcoded 7 for VoIP */
} __attribute__((packed));

/* 0x010F (11 B) — Bind/unbind playback source to backend sink */
struct aoc_path_bind {
    struct aoc_cmd_hdr hdr;   /* +0x00: {0, seq, 11, 0x010F} */
    uint8_t  src_id;          /* +0x08: EP1=0, EP2=1, EP3=2, EP4=3, EP5=4, EP6=5, EP7=6, EP8=7, RAW=9, VOIP=10 */
    uint8_t  sink_id;         /* +0x09: mapped via table below; TDM_0_RX (be[6]) = 0 */
    uint8_t  enable;          /* +0x0A: 1 = bind, 0 = unbind */
} __attribute__((packed));

/* 0x010E (11 B) — Set BE sink mode (aoc_set_sink_mode:0xf3d0..0xf43c) */
struct aoc_sink_mode {
    struct aoc_cmd_hdr hdr;   /* +0x00: {0, seq, 11, 0x010E} */
    uint8_t  sink_id;         /* +0x08: 0..4 (e.g. TDM_0_RX = 0) */
    uint8_t  mode;            /* +0x09: sink processing mode */
    uint8_t  reserved;        /* +0x0A: 0 (zeroed by stur wzr, [sp, #0xf]) */
} __attribute__((packed));
/* 0x00D1 (18 B) — Playback volume */
struct aoc_pb_volume_set {
    struct aoc_cmd_hdr hdr;   /* +0x00: {0, seq, 18, 0x00D1} */
    uint8_t  target_id;       /* +0x08: sink_idx + 0x10 */
    uint8_t  reserved;        /* +0x09: 0 */
    uint32_t stream_id;       /* +0x0A: unaligned LE */
    uint32_t volume;          /* +0x0E: unaligned LE */
} __attribute__((packed));

/* 0x00C9 (10 B) — Start / stop playback stream */
struct aoc_pb_start_stop {
    struct aoc_cmd_hdr hdr;   /* +0x00: {0, seq, 10, 0x00C9} */
    uint8_t  stream_id;       /* +0x08: same stream_id as 0x00CE */
    uint8_t  enable;          /* +0x09: 1 = start, 0 = stop */
} __attribute__((packed));
```

**Backend sink ID table (`.rodata+0x15fcc`, 21 entries, `ALSA BE idx -> AoC sink_id`):**
`be[0]=1`, `be[2]=2`, `be[4]=3`, **`be[6]=0` (`TDM_0_RX`, confirmed by `tdm_0_rx_put:0x1bf0`)**, `be[8]=4` (`TDM_1_RX`, confirmed by `tdm_1_rx_put:0x1b0c`), `be[11]=2`, `be[13]=3`, `be[17]=0`, `be[18]=0`, `be[20]=3` (all others `-1`).

**`mixer_paths.xml` note:** `primary-playback-0 -> speaker` enables `TDM_0_RX Mixer EP2 = 1` (`src_id = 1`, `sink_id = 0`). `EP1` is `src_id = 0`. Confirm on live bring-up whether `audio_playback0` (`[26]`) uses `stream_id = 0` + `src_id = 0` (`EP1`) or `stream_id = 1` + `src_id = 1` (`EP2`); both route to `TDM_0_RX` (`sink_id = 0`).

### 4.3 Capture Control Commands (`audio_input_control`, service `[11]`, `Q`, `iq=16`, max `1016 B`)

Capture does **NOT** send `0x010F` (`aoc_audio_path_open:0x10734` dispatches `0x40000000`-flagged TX mixer puts to `aoc_audio_capture_path_bind:0x10a24`, which only invokes runtime start/stop). Mic routing is encoded directly inside `0x00E0`, `0x00E9`, and `0x00D0`:

| `cmd_id` | Size | Function (`aoc_alsa_dev_util.ko`) | Purpose |
|---|---:|---|---|
| `0x00E0` (`224`) | `22 B` | `aoc_audio_set_params` (`0x153e4..0x15678`) | Capture format + mic mask/IDs (`0x0148` for `pcm 12`) |
| `0x0167` (`359`) | `17 B` | `aoc_audio_set_params` (`0x156a0..0x156ec`) | Capture period/buffer geometry (`0x0168` for `pcm 12`) |
| `0x00E9` (`233`) | `18 B` | `aoc_audio_mic_mask_set` (`0xd210`) | Set packed 4-mic ID array (`param_id = 0x008B`) |
| `0x00D0` (`208`) | `9 B` | `aoc_audio_capture_mic_prepare` (`0xd080`) | Prepare mic input source |
| `0x013F` (`319`) | `9 B` | `aoc_audio_capture_runtime_control` (`0x10038`) | Set built-in mic process mode |
| `0x0125` (`293`) | `8 B` | `aoc_audio_capture_trigger` (`0x13994`) | Start capture (`0x0149` for `pcm 12`) |
| `0x00D1` (`209`) | `8 B` | `aoc_audio_capture_mic_close` (`0xd350`) | Stop/close capture mic (`0x0147` for `pcm 12`) |
| `0x00CB` / `0x00CC` | `9 B` | `aoc_set_builtin_mic_power_state` (`0xd494`) | Built-in mic power state (`arg==1 ? 0xCB : 0xCC`) |

```c
/* 0x00E0 (22 B; 0x0148 for pcm_dev_id == 12) — Capture format & mic routing */
struct aoc_cap_set_params1 {
    struct aoc_cmd_hdr hdr;   /* +0x00: {0, seq, 22, 0x00E0} */
    uint8_t  channels;        /* +0x08: MUST be 1..4 (0 or >=5 rejected at 0x15408) */
    uint8_t  bit_depth_code;  /* +0x09: NOTE DIFFERS FROM PLAYBACK! 8b=0, 16b=1, 24b=3, 32b=3 */
    uint8_t  rate_code;       /* +0x0A: 8k=0, 16k=1, 44.1k=4, 48k/default=5, 96k=6 */
    uint8_t  not_float;       /* +0x0B: 1 = integer PCM, 0 = float */
    uint8_t  reserved0;       /* +0x0C: 0 */
    uint8_t  mic_mask;        /* +0x0D: OR of (1u << mic_idx[k]) for each mic_idx[k] != 0xFF */
    uint16_t magic_cfg;       /* +0x0E: hardcoded 0x040A (LE: 0x0A, 0x04) */
    uint8_t  mic_idx[4];      /* +0x10..0x13: mic IDs, 0xFF if unused; komodo default {0,1,2,0xFF} */
    uint8_t  rate_code2;      /* +0x14: same as rate_code */
    uint8_t  proc_flag;       /* +0x15: 0 (unless proc_mode!=0 and stream_type not in {1,2}) */
} __attribute__((packed));

/* 0x0167 (17 B; 0x0168 for pcm_dev_id == 12) — Capture period & buffer geometry */
struct aoc_cap_set_params2 {
    struct aoc_cmd_hdr hdr;   /* +0x00: {0, seq, 17, 0x0167} */
    uint8_t  pcm_dev_id;      /* +0x08: capture device index */
    uint32_t period_bytes;    /* +0x09: unaligned LE */
    uint32_t buffer_bytes;    /* +0x0D: unaligned LE */
} __attribute__((packed));

/* 0x00E9 (18 B) — Mic mask parameter set (sent before 0x00D0 when src==1) */
struct aoc_mic_mask_set {
    struct aoc_cmd_hdr hdr;   /* +0x00: {0, seq, 18, 0x00E9} */
    uint16_t param_id;        /* +0x08: hardcoded 0x008B (139) */
    uint32_t key;             /* +0x0A: unaligned LE (0 for mic_prepare src=1) */
    uint32_t packed_mics;     /* +0x0E: unaligned LE: mic0 | (mic1<<8) | (mic2<<16) | (mic3<<24) */
} __attribute__((packed));    /* komodo {0,1,2,-1} -> 0xFF020100 */

/* 0x00D0 (9 B) — Prepare capture mic input source */
struct aoc_cap_mic_prepare {
    struct aoc_cmd_hdr hdr;   /* +0x00: {0, seq, 9, 0x00D0} */
    uint8_t  mic_mode;        /* +0x08: src 1->1 (built-in), 2->3, 3->2, 5->4 */
} __attribute__((packed));

/* 0x013F (9 B) — Runtime capture process mode (optional; before 0x0125) */
struct aoc_cap_proc_mode {
    struct aoc_cmd_hdr hdr;   /* +0x00: {0, seq, 9, 0x013F} */
    uint8_t  mode;            /* +0x08: 0 = default, 1 = alt processing */
} __attribute__((packed));

/* 0x0125 (8 B; 0x0149 for pcm 12) = start capture; 0x00D1 (8 B; 0x0147 for pcm 12) = stop/close */
/* 0x00CB / 0x00CC (9 B) = { hdr(8), u8 state } */
```

Note on `komodo` built-in mic config from `mixer_paths.xml`: `BUILDIN MIC ID CAPTURE LIST = {0, 1, 2, -1}` (`mic_mask = 0x07`, `packed_mics = 0xFF020100`), `MIC DC Blocker = 1`. In `audio_platform_configuration.xml`, `builtin_mic_1` is bottom (`MAINBODY`) and `builtin_mic_2` is back (`IN_MICROPHONE_BACK`).

### 4.4 `CS35L41` TDM `BCLK`/`FSYNC` & Exact Bring-Up Ordering (Boot Default Muted `0xA678`)

**Critical `mixer_paths.xml` + `aoc_alsa_dev.ko:tdm_hw_params` finding:**
- `TDM_0_RX` and `TDM_0_TX` default to **`Chan = Four`, `Format = S32_LE`, `Sample Rate = SR_48K`**.
- `tdm_hw_params` (`0x23ec..0x23f4`) computes `BCLK = slots * slot_width * rate = 4 * 32 * 48000 =` **`6,144,000 Hz` (`6.144 MHz`)** (NOT `3.072 MHz`).
- Verified `CS35L41` `PLL_CLK_CTRL` (`0x2C04`) values from `snd-soc-cs35l41.ko` (`cs35l41_component_set_sysclk:0x3908`, `lsl #5`, plus `PLL_REFCLK_EN = 0x0010`):
  - `3.072 MHz` (`2 x 32 x 48 kHz`): table entry `0x21` -> **`0x0430`** (`(0x21 << 5) | 0x10`)
  - **`6.144 MHz` (`4 x 32 x 48 kHz`)**: table entry `0x28` -> **`0x0510`** (`(0x28 << 5) | 0x10`)
  - `12.288 MHz`: table entry `0x33` -> `0x0670` (`(0x33 << 5) | 0x10`)
- Verified `CS35L41` slot positions from `mixer_paths.xml`:
  - Left amp (`0`): `ASPRX1 Slot = 0`, `ASPRX2 Slot = 1`, `ASPTX1 Slot = 0` (`VMON`), `ASPTX2 Slot = 2` (`IMON`).
  - Right amp (`1`): `R ASPRX1 Slot = 1`, `R ASPRX2 Slot = 0`, `R ASPTX1 Slot = 1` (`VMON`), `R ASPTX2 Slot = 3` (`IMON`).
- `mixer_paths.xml` sets `PCM Source = DSP` for `speaker` (assumes Halo DSP speaker-protection firmware loaded) and `PCM Source = ASP` for `speaker-earpiece` / `speaker (DSP_PLAYBACK)`. Because bare-metal EL2 does not load CS35L41 Halo DSP firmware, confirm `PCM Source` is routed from `ASP` (bypassing uninitialized DSP) before unmuting; keep **boot default muted (`AMP_DIG_VOL_CTRL 0x6000 = 0xA678`, `AMP_OUT_MUTE 0x2024 = 0x10`)**.

**Step-by-step live playback bring-up (`audio_playback0` -> `TDM_0_RX` -> `CS35L41`):**
1. Confirm `AUTO-NET` completed, `pd_aoc` ON (`0x15462284 & 1 == 1`), and `*(u32 *)0x95C00000 == 0xA0C00A0C` (after `dc civac`).
2. Keep both `CS35L41` amps muted (`0x6000 = 0xA678`, `0x2024 = 0x10`).
3. Bind playback path on `audio_output_control` (`[9]`, `iq=16`): send `0x010F {src_id=0 (EP1) or 1 (EP2), sink_id=0 (TDM_0_RX), enable=1}`.
4. Prepare stream on `audio_output_control`:
   - Reset `audio_playback0` (`[26]`) write pointer if needed (`aoc_ring_reset_write_pointer`).
   - Send `0x00CE` (`48000 Hz`, `2 ch`, `16-bit -> code 1` or `32-bit -> code 3`, `rate_code=5`, `not_float=1`, `stream_id=0`, `enable_flag=1`, `format_extra=0`).
   - Send `0x012A` (`stream_id=0`, `period_bytes` e.g. `1920` for 10 ms stereo S16LE, `buffer_bytes <= 0x3C00` e.g. `0x3C00 = 15360`, `arg=0`).
5. Pre-fill `audio_playback0` (`[26]`, `0x95D5C000`, `0x3C00 B`, `is_push=0` -> **no doorbell**) with silence or the 440 Hz chime PCM frames.
6. Send `0x00C9` (`stream_id=0`, `enable=1`) on `audio_output_control` (`iq=16` doorbell) — AoC starts `TDM_0_RX` `BCLK`/`FSYNC`.
7. Program `CS35L41` (`SiloAudio.lean`):
   - `PLL_CLK_CTRL` (`0x2C04`) 6-step sequence (`0x0510` for `6.144 MHz` `4x32x48k`, or `0x0430` if AoC emits `3.072 MHz`).
   - `GLOBAL_CLK_CTRL` (`0x2C0C [4:0] = 0x03` for `48 kHz`).
   - `ASP_CONTROL2` (`0x4808`: `FMT=0` DSP_A/TDM, slave), `ASP_FRAME_CONTROL5` (`0x4820`), `ASP_DATA_CONTROL5/1` (`0x4830/0x4840`), `ASP_ENABLES1` (`0x4800`).
   - `PWR_CTRL1` (`0x2014 = 0x01`, wait `>= 1 ms`), `PWR_CTRL2` (`0x2018`: `BST_EN=0x20 | AMP_EN=0x01`).
   - Only for an explicit opt-in chime test: set `AMP_DIG_VOL_CTRL` (`0x6000`) to **`0xBA00` (`-24 dB`)** and `AMP_OUT_MUTE` (`0x2024`) to `0x00` for `500 ms`, then **immediately auto-mute back to `0xA678` / `0x10`** and send `0x00C9 {stream_id=0, enable=0}`.

**Step-by-step live DMIC capture bring-up (`audio_capture0`):**
1. Confirm `DMIC` rails ON (via ACPM SPEEDY in [SiloMic.lean](SiloMic.lean)) and `0x95C00000 == 0xA0C00A0C`.
2. On `audio_input_control` (`[11]`, `iq=16`), send in order:
   - `0x00E0` (`channels=1` or `2`, `bit_depth_code=1` for S16LE, `rate_code=5` for `48 kHz` [or `1` for `16 kHz`, `0` for `8 kHz`], `not_float=1`, `mic_mask=0x07`, `magic_cfg=0x040A`, `mic_idx={0,1,2,0xFF}`, `rate_code2=rate_code`, `proc_flag=0`).
   - `0x0167` (`pcm_dev_id=0`, `period_bytes`, `buffer_bytes <= 0x16800`).
   - `0x00E9` (`param_id=0x008B`, `key=0`, `packed_mics=0xFF020100`).
   - `0x00D0` (`mic_mode=1` for built-in DMICs).
   - Flush `audio_capture0` (`[54]`, `0x96AA0000`, `0x16800 B`) read pointer (`dir0.bytes_read = dir0.bytes_written`, `dir0.read_offset = dir0.write_offset`).
   - `0x013F` (`mode=0`) then `0x0125` (header only, `8 B`) to start capture.
3. Poll `audio_capture0` (`[54]`, `dir0`, `0x96AA0000`, `0x16800 B`) with `dc civac` before reading PCM samples (no doorbell needed).
4. Stop cleanly with `0x00D1` (header only, `8 B`) on `audio_input_control`.

---

## 5. `audio_voip_rx` / `audio_voip_tx` Comparison (8 kHz VoIP / SIP)

For narrowband 8 kHz VoIP/SIP, `audio_voip_rx` (`[40]`, `d1 = 0x96A14000`, `16 KiB`, `is_push=0`) and `audio_voip_tx` (`[59]`, `d0 = 0x96AF2000`, `16 KiB`) are cleaner than `audio_playback0`/`audio_capture0` because AoC runs the voice/AEC graph natively (`fortemedia` tuner in `audio_platform_configuration.xml` uses `VoIP_Rate = 32000` internally and applies wideband tuning for narrowband voice).

Key protocol differences verified from `aoc_voip_set_params` (`0x119d4`), `snd_aoc_pcm_prepare.869` (`0x195dc`), `prepare_voipcall` (`0x15d68`), `teardown_voipcall` (`0x15ec0`), and `voip_tx_put` (`0x102c`):

- **Call lifecycle commands:** Send `0x0102` (`8 B`, `audio_output_control`) once when preparing the first of RX/TX; send `0x0103` (`8 B`) on teardown.
- **No `0x00CE` format command on `audio_voip_rx`:** `snd_aoc_pcm_prepare.869` sends **only `0x012A` (`18 B`, `audio_output_control`)** with `stream_id = 10` (`0x0A`) and trailing **`arg = 7`** hardcoded (vs `0/3/4` for playback).
- **Path binding (`0x010F`):** `VOIP` is `src_id = 10` (`0x0A`) -> `TDM_0_RX` (`sink_id = 0`). `mixer_paths.xml` uses `TDM_0_RX Mixer VOIP = 1` and `VOIP TX Mixer INTERNAL_MIC_TX = 1` (`voip_tx_put` uses `ep = 10`, `INTERNAL_MIC_TX = 10`).
- **Stream volume (`0x00D1`):** explicitly skipped when `stream_id == 10` (`aoc_audio_volume_set:0xcbe4`).
- **No mailbox doorbell** on either `audio_voip_rx` (`0x00B10000`, `iq=22, is_push=0`) or `audio_voip_tx` (`0x00B10000`).
- **PCM rate caveat:** Because `TDM_0_RX` stays `48 kHz` (`SR_48K`) in `mixer_paths.xml`, AoC handles resampling between the VoIP ring buffer and `TDM_0_RX`; verify ring frame rate (8 kHz vs 16 kHz vs 32 kHz) empirically via live `bw` advancement once `HDR[0] == 0xA0C00A0C`.

---

## 6. Hardware, Safety & Repository Guardrails

- **Power & ordering invariant:** Run AoC IPC and Trusty `hwmgr.aoc` strictly **after `AUTO-NET`** completes. Never access `BLK_AOC` (`0x17000000..0x19FFFFFF`) unless `pd_aoc` (`0x15462284 & 1 == 1`) is verified ON and wrapped in `el2_guard_enter`.
- **Safe acoustic defaults:** Boot default for both `CS35L41` amps **must** remain muted (`0x6000 = 0xA678`, `0x2024 = 0x10`). Opt-in playback verification uses `-24 dB` (`0xBA00`), `500 ms` max duration, with automatic re-mute.
- **Fail-closed IPC:** Never force-write `0xA0C00A0C` into `0x95C00000`. Wait for AoC firmware to publish it, and invalidate D-cache (`dc civac`) before polling/reading shared DRAM and clean (`dc cvac`) + `dsb st`/`dsb sy` before advancing pointers or ringing doorbells.
- **Allowlist discipline:** Do not widen `mmio_window_allowed()` blindly for `mailbox-wc`; add only the DT-confirmed `4 KiB` windows `0x15200000..0x15200FFC` (`inst=0`) and `0x15220000..0x15220FFC` (`inst=1`), gated behind `pd_aoc` ON and `el2_guard_enter`. Do not use `0x154B0000` (`aoc_req`) as a mailbox base.
- **Privacy & repo hygiene:** Use relative repository links only. Never commit host paths, file-URI links, literal LAN IP addresses, tokens, SIM or device identifiers, Wi-Fi PSKs, or assistant names.
