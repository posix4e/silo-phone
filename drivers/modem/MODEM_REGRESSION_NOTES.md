# Exynos 5400 `AUTO-NET` Stage 3/5 `cpAct=0` Regression Audit (`01ffd05`)

## Executive Summary

- **NOT a deterministic 667 KB / `end_pa=0x8019c000` / 50-driver regression.**
  On the exact same `01ffd05` binary (`boot.img = 667,648 B`, `end_pa = 0x8019c000`), @integrator-4's cold-boot standalone `silo_ctl.py cell-up --timeout 360` (pre-Vault unlock, pre-`'t'`) **PASSED 100%** (board `#331`):
  - `2/5 DSDS+CC slot=1 r0=0/0/0/0/0/0 r1=0/0/0/0/0/0/0/0/0/0 m4600=0 s0cc=1 seen4601=0 cpAct=1 time=RTC`
  - `3/5 NW ch=246 rc=1/1 seen4601=0` -> `3/5 pre-cyc reg=0 rat=14 seen4601=1` -> `3/5 cyc rc=1/0/0/0/0`
  - `3/5 reg=1 rat=14 rej=0 tac=0x794e nitz=1`
  - `4/5 PDP cid=17 act=1 pdp=1 ip=25.134.92.125 v6=0`
  - `DONE ... ping=OK(61ms,ttl=52) dns=OK(172.66.147.243,56ms) s2mpuHsi1Flt=0x0000000000000000`
  - `FAULTS total=0 guard=1 lastSubsys=MODEM lastOp=19 s2mpuHsi1Flt=0x0000000000000000`
- **No bug found** in `SiloModemControl.lean`, `modem_ctl.py`, `g_el2_mmu_l2_gb3`, `g_modem_udl_frame`, `g_trusty_shm`, `SiloShield`, `vault_hydrate_settings_from_slots()`, or the linker layout.
- **What actually happened in `#325` / `#328`**:
  Byte-exact `FMT_TXQ` accounting proves CP consumed every frame through `r2[1]` (`0x0704`, exact offset `0x488`), then dropped `CP_ACTIVE` (`cpAct=0`) and stopped consuming while `seen4601=0` on slot 1 (`ch 246`) — a **non-deterministic / call-path-sensitive `0x4600 -> 0x074F / 0x0704` Stage 3/5 `CP_ACTIVE` drop** (possibly correlated with running after `'t'` / Vault unlock, which remains to be verified live in Task 2), compounded by zero early-abort IPC diagnostics and zero retry in `AUTO-NET`.

---

## 1. Read-Only Code & Binary Audit

### 1.1 Linker & Section Layout (temporary ELF linked with `build/ld.lld -Map`, repo untouched)

| Symbol / Section | Offset | Runtime PA (`+0x80080000`) | Notes |
| --- | --- | --- | --- |
| `_rela_start` | `0x0a02c8` | `0x801202c8` | End of `.text` + `.rodata` (164,002 32-bit words from `+0x40`) |
| `_bss_start` | `0x0a2000` | `0x80122000` | Zeroed in `pixel_boot.S:66-74` before `pixel_main` |
| `g_el2_mmu_l1` | `0x107000` | `0x80187000` | `0x1000` B, 4 KiB-aligned |
| `g_el2_mmu_l2_gb3` | `0x108000` | `0x80188000` | `0x1000` B, 4 KiB-aligned |
| `_bss_end` | `0x10b1b0` | `0x8018b1b0` | End of `.bss` |
| EL2 stack | `0x10c000..0x11c000` | `0x8018c000..0x8019c000` | 64 KiB |
| `_el2_stack_top` / `_image_end` | `0x11c000` | `0x8019c000` | Matches `boot.img = 667,648 B` (`Image = 660,696 B`, `image_size = 0x11c000`) |

### 1.2 Arena Buffers & MMU Descriptors (`pixel_main.c`)

- **`g_trusty_shm`** (`pixel_main.c:790`): `g_arena_base + 0x04E00000ULL` (`0x84E00000..0x84E0FFFF`, 64 KiB).
- **`g_modem_udl_frame`** (`pixel_main.c:4788`): `g_arena_base + 0x04E10000ULL` (`0x84E10000..0x84E1C03F`, `0xC040` B).
- Both are zeroed and cache-cleaned at boot (`pixel_main.c:18419-18420`, `0x20000` B) and are strictly disjoint from each other, `WIFI_DMA_BASE` (`0x84000000..0x840FFFFF`), `MODEM_DMA_BASE` (`0x84200000..0x843FFFFF`), and `CAM_SNAP_BASE` (`0x84B00000..0x84DFFFFF`).
- **`g_el2_mmu_l2_gb3`** (`pixel_main.c:830-838`):
  - `MAIR_EL2` (`pixel_boot.S:118-120`): `Attr0=0x00` (Device-nGnRnE), `Attr1=0xFF` (WB-WA), `Attr2=0x44` (Normal NC).
  - `0xE8000000..0xEAFFFFFF` (`SHMEM_PKTPROC` + `SHMEM_IPC`) and `0xF6200000..0xF63FFFFF` (`SHMEM_MSI`) use `0x0040000000000609ULL` (`AttrIdx=2` Normal NC, `SH=OS`, `AF=1`, `XN=1`, L2 block).
  - All other GB 3 blocks (including OLED FB `0xFAC00000`) use `0x0000000000000705ULL` (`AttrIdx=1` WB-WA, `SH=IS`, `AF=1`, L2 block).

### 1.3 `modem_standalone_cell_bringup` Call Sites & `SiloShield`

- All 3 call sites invoke the exact same arguments `modem_standalone_cell_bringup(1, &s2mpu_mode, &modem_word)`:
  - USB `'D'` (`silo_ctl.py cell-up`): `pixel_main.c:16454`
  - Radio UI button `5`: `pixel_main.c:17818`
  - Post-unlock `AUTO-NET`: `pixel_main.c:17953`
- **`SiloShield` is inert when `g_cfg_lockdown == 0`** (`#325` confirmed `lck=0`):
  - `shield_poll_tick()` (`pixel_main.c:14425`) returns immediately on `g_cfg_lockdown == 0u`.
  - `silo_shield_modem_chan_allowed()` (`pixel_main.c:8084`) is only called in `silo_modem_udl_xchg()` when `g_cfg_lockdown != 0u`; `modem_fmt_send_and_wait()` does not invoke it.
  - `shield_init_boot()` (`pixel_main.c:14404-14422`) only hashes `.text`/`.rodata` (`0x40..0xa02c8`) via tail-recursive `hashChunkLoop` (`SiloShield.c:3857-3874`) and initializes `g_shield_canaries[0..8]`.
- **`vault_hydrate_settings_from_slots()`** (`pixel_main.c:13888-13954`) and **`silo_cfg3_apply_meta64()`** (`pixel_main.c:9775-9792`) do not touch modem, PCIe0, `S2MPU_HSI1`, MMU, or `g_modem_udl_frame` (`#325` confirmed `slot=1 pdp=1 rat=0x80`, identical to boot defaults).
- **Latent note (not the cause of `#328`)**: `el2_probe_read32` / `el2_probe_write32` (`pixel_boot.S:251-255, 274-278`) omit clearing `el2_probe_resume_pc` in their local fault labels (safe today because `el2_curr_fault_common` at `pixel_boot.S:426` clears it before jumping), and `shield_init_boot()` unmasks SError 164,002 times at boot even when `g_cfg_lockdown == 0u`.

---

## 2. Exact Reconstruction of the `#325` / `#328` Failure vs `#331` PASS

Summing every 8-byte-padded frame queued onto `FMT_TXQ` from `tx_h = 0`:

| Step | Msg ID | Channel | Frame Bytes | Padded (`pad8`) | Cumulative `tx_h` |
| --- | --- | --- | ---: | ---: | ---: |
| `r0[0]` | `0x0949` | `245` | 30 | `0x20` | `0x020` |
| `r1[0]` | `0x0949` | `246` | 30 | `0x20` | `0x040` |
| `r0[1]` | `0x0922` | `245` | 67 | `0x48` | `0x088` |
| `r1[1]` | `0x0922` | `246` | 67 | `0x48` | `0x0d0` |
| `r0[2]` | `0x093F` | `245` | 25 | `0x20` | `0x0f0` |
| `r0[3]` | `0x0928` | `245` | 28 | `0x20` | `0x110` |
| `r1[2]` | `0x0928` | `246` | 28 | `0x20` | `0x130` |
| `r0[4]` | `0x0902` | `245` | 28 | `0x20` | `0x150` |
| `r1[3]` | `0x0902` | `246` | 28 | `0x20` | `0x170` |
| `r0[5]` | `0x0740` | `245` | 25 | `0x20` | `0x190` |
| `r1[4]` | `0x0249` | `246` | 25 | `0x20` | `0x1b0` |
| `r1[5]` | `0x0710` | `246` | 25 | `0x20` | `0x1d0` |
| `r1[6]` | `0x0625` | `246` | 26 | `0x20` | `0x1f0` |
| `r1[7]` | `0x0800` | `246` | 30 | `0x20` | `0x210` |
| `r1[8]` | `0x4605` | `246` | 26 | `0x20` | `0x230` |
| `r1[9]` | `0x4600` | `246` | 544 | `0x220` | `0x450` |
| `r2[0]` | `0x074F` | `246` | 28 | `0x20` | `0x470` |
| `r2[1]` | `0x0704` | `246` | 24 | `0x18` | **`0x488`** |

- **`modem_ctl.py --sim-status`** sends a 24-byte (`0x18`) `SIT_GET_SIM_STATUS (0x0200)` frame and observed `tx=(0x4a0, 0x488) rx=(0x8a0, 0x8a0) cp2ap=0x83`.
- Because `0x4a0 - 0x488 = 0x18`, **CP consumed every single frame through `r2[1]` (`0x0704`)**, stopped consuming afterward, and dropped `CP_ACTIVE` (`gpa5` bit 2 = 0) while `seen4601=0` on slot 1 (`ch 246`).
- **Crucial comparison with `#331` (PASS)**: even on the passing run, `3x 400ms` post-`0x4600` drain (`pixel_main.c:8873-8875`) returned with `seen4601=0`, and **both `r2[0]` (`0x074F`, 6s) and `r2[1]` (`0x0704`, 10s) timed out (`rc=1/1`)**. `seen4601` only flipped to `1` during `3/5 pre-cyc` (`0x0701` poll).
- Thus **Stage 3/5 NW (`0x4600 -> 0x074F -> 0x0704`) has a narrow live race while slot 1 is still applying carrier config**, and `pixel_main.c` currently lacks both failure-path IPC diagnostics and a single clean power-cycle retry.
- **Open empirical check for Task 2**: because `#325` ran `'s' -> 't' -> Vault unlock -> AUTO-NET` while `#331` ran cold-boot `'D'` directly, `@integrator-4` should run `'s' -> 't' -> Vault unlock -> AUTO-NET` on the integrated build to verify whether `'t'`/unlock correlates with a reproducible `cpAct=0` drop or whether `#325` was purely a transient race.

---

## 3. Minimal Fix Spec for `@integrator-4` (`pixel_main.c` only)

Do **not** replace the `3x 400ms` post-`0x4600` drain with a long `0x4601` wait loop (per `pixel_main.c:8869-8871`, `0x074F` + `0x0704` must remain queued before `0x070e` starts RF search — confirmed passing in `#331`). Instead apply 2 surgical edits:

1. **Add IPC/S2MPU diagnostics on Stage 1/2/3 early-abort paths** (`pixel_main.c:8807-8999`):
   When `cpAct == 0` or `rc == 3u || rc == 6u` jumps to `cell_done`, log one compact USB line:
   - `magic=ipc[0x00/4]`, `tx=(ipc[0x08/4], ipc[0x0C/4])`, `rx=(ipc[0x10/4], ipc[0x14/4])`, `cp2ap=ipc[0x804/4]`, `cpSt=ipc[0x80C/4]`, `gpa5=(silo_modem_probe_sim_det()>>8)&7`, `s2mpuHsi1Flt=el2_hw_read32(0x12092000ULL)`.
   This instantly distinguishes `0xDEADDEAD` CP crash vs `CP_ACTIVE` drop vs S2MPU fault.
2. **Add a single clean power-cycle retry in `AUTO-NET`** (`pixel_main.c:17951-17954`):
   If the first `modem_standalone_cell_bringup(1, &s2mpu_mode, &modem_word)` finishes with `g_cell_data_up == 0u` (and `!g_cfg_airplane && g_cfg_cell_en`), log `[AUTO-NET] CELL retry 1/1 after Stage fail\n`, call `(void)silo_modem_power_off_s5400()`, wait `2000ms` + `(void)silo_wdt_tame()`, and call `modem_standalone_cell_bringup(1, &s2mpu_mode, &modem_word)` once more (forcing `already_online == 0` so CP restarts cleanly).
   - Keep `modem_fmt_send_and_wait` (`pixel_main.c:8630`) failing fast on `CP_ACTIVE == 0` (do **not** mask a genuinely hung CP like `tx_t=0x488`).
3. **Live verification in Task 2**:
   Test `'s' -> 't' -> unlock -> AUTO-NET` on the integrated build and record whether attempt 1 passes or triggers retry 1/1 (plus the diagnostic line if attempt 1 fails). If attempt 1 *and* retry 1/1 fail after `'t'` while cold-boot `'D'` without `'t'` passes, run a cold-boot `unlock -> AUTO-NET` **without** `'t'` to isolate Trusty TIPC (`'t'`).

---

## 4. Confirmed Live Task 2 Isolation Result (`'t'` Trusty TIPC Before `CELL-UP`)

Live testing on the integrated `684,032 B` (`end_pa = 0x8019e000`, `-Os`, 50-driver) build isolated the exact trigger:
- **`'s' -> 't' -> Vault unlock -> AUTO-NET`**: failed **3/3 bit-for-bit** at `FAIL Stage3_NW idx=1 rc=6 magic=0xaa tx=(0x488,0x488) rx=(0x8a0,0x8a0) cp2ap=0x83 cpSt=0 gpa5=1 s2mpuHsi1Flt=0`.
- **`Vault unlock -> AUTO-NET` (without pre-`'t'`)**: **PASSED on Attempt 1** (`reg=1 rat=14 cid=17`, ICMP ping `101 ms ttl=52`, DNS `61 ms`, `s2mpuHsi1Flt=0x0000000000000000`, plus Wi-Fi 7 HTTP `200` `18 ms`).
- **Running `'t'` *after* `AUTO-NET`**: succeeded cleanly (`cmd=2 status=0 verified=1`, `FAULTS total=0`).
- **Invariant**: Keep Trusty TIPC / AoC bring-up (`'t'` / `hwmgr.aoc`) strictly *after* `AUTO-NET` / cold `CELL-UP`.
