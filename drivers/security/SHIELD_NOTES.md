# SiloShield — Pure-Lean 4 Continuous Security Monitor & Auto-Isolate Notes

Target: **Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`, bare-metal EL2, zero Linux)**  
Files owned:
- `drivers/security/SiloShield.lean` (18 exports, **0 new C externs**, **0 heap allocations**, **0 `lean_*` runtime syms**, 6 kernel-checked theorems)
- `drivers/vault/SiloSecretStore.lean` (3 backward-compatible `SILOCFG3` security flag bits `[5:3]`, exact `silo_secret_cfg3_pack_meta` ABI preserved, + 6 pure helpers + `decide` proof)
- `drivers/security/SHIELD_NOTES.md`

---

## 1. Offline Verification Summary

- `lean4-stack-v4 -c` + freestanding AArch64 `clang -Os`:
  - `SiloShield.lean`: **0 errors**, all 6 kernel theorems verified (`tier_policy_always_keeps_ufs_alive`, `tripwire_mask_zero_unless_dev_trap_one`, `shield_blake3_and_canary_proofs`, `shield_hash_step_sensitivity_proofs`, `shield_isolation_plan_proofs`, `shield_modem_chan_default_deny_proofs`, `shield_two_tier_bt_and_fw_proofs` — including official BLAKE3 empty-input KAT `0xA6A1F9F5B94913AF`).
  - `SiloSecretStore.lean`: **0 errors**, all existing proofs + new `cfg3_sec_flags_roundtrip_and_compat_proofs` verified; replaced `~~~` with `^^^ 0xFFFFFFFFFFFFFFFF` so zero `lean_uint64_complement` runtime dependency is emitted.
- `build/ld.lld -pie -nostdlib --no-dynamic-linker --gc-sections` -> `/tmp/silo_shield/SiloShield.elf`:
  - Size: **`11,032 B` (~10.8 KiB)** with all 18 exports linked.
  - **`UNDEF_IN_ELF=0`**, **0 `lean_*` runtime symbols**, **0 `initialize_*` symbols**, **0 uninitialized globals** (`silo_shield_canary_zone_count` is a `T` function).
- Host C smoke test (`/tmp/silo_shield/host_smoke`): **5/5 PASS** (all 9 canary slots, `pd_ispfe` OFF/ON guard + `0xDEADFA17` SError sentinel + `FAULT_PA`, full vs chunked `.text` hash + 1-bit flip, auto-isolate planner + modem default-deny across `0..255` + BT hard-off + two-tier policy + fail-closed Tripwire `== 1`, `SILOCFG3` bits `[5:3]` `write_tx -> read_rx` round-trip & v1/v2 fallback).
- `python3 drivers/vault/vault_ctl.py --self-test`: **6/6 PASS**.

---

## 2. Exact C Prototypes (`pixel_main.c`)

### `SiloShield.lean` (reuses ONLY existing `el2_probe_read32` from `pixel_boot.S`)

```c
/* Canaries (8 logical regions = 9 64-bit guard slots: 0..8) */
extern uint32_t silo_shield_canary_zone_count(void); /* returns 9 */
extern uint64_t silo_shield_canary_expected(uint64_t bootSeed, uint32_t zoneId);
extern uint32_t silo_shield_canary_verify(uint64_t bootSeed, uint32_t zoneId, uint64_t observed);
extern uint32_t silo_shield_canary_check_addr(uint64_t bootSeed, uint32_t zoneId, uint64_t addr);

/* Continuous 5-firewall S2MPU v9 fault monitor (pd_ispfe guarded on 0x15462484 & 1) */
extern uint64_t silo_shield_fw_base(uint32_t fwId); /* 0..4 -> base, else 0 */
extern uint32_t silo_shield_first_set_vid(uint32_t fstat);
extern uint64_t silo_shield_poll_all_s2mpu(void);
extern uint64_t silo_shield_read_fault_pa(uint32_t fwId, uint32_t vid); /* bit 63 = valid */

/* Incremental .text / read-only policy integrity hash (7-round BLAKE3 keyed fold) */
extern uint64_t silo_shield_hash_init(uint64_t bootSeed);
extern uint64_t silo_shield_hash_step(uint64_t state, uint64_t word, uint32_t idx);
extern uint64_t silo_shield_hash_chunk(uint64_t state, uint64_t baseAddr,
                                       uint32_t startWord, uint32_t wordCount);
extern uint32_t silo_shield_hash_verify(uint64_t computed, uint64_t expected);

/* Deterministic planner, Modem channel blocker, BT hard-off, two-tier & Tripwire */
extern uint32_t silo_shield_isolation_plan(uint32_t offenderMask, uint32_t lockdownOn, uint32_t devTrapOn);
extern uint32_t silo_shield_modem_chan_allowed(uint32_t chId, uint32_t bootMode, uint32_t dataAllowed);
extern uint32_t silo_shield_bt_allowed(uint32_t airplaneOn, uint32_t lockdownOn, uint32_t btUserEn);
extern uint32_t silo_shield_bt_hard_off(uint32_t airplaneOn, uint32_t lockdownOn);
extern uint32_t silo_shield_tier_policy(uint32_t airplaneOn, uint32_t lockdownOn,
                                        uint32_t wifiEn, uint32_t cellEn);
extern uint32_t silo_shield_tripwire_mask(uint32_t devTrapOn); /* 0x100 iff devTrapOn == 1, else 0 */
```

### `SiloSecretStore.lean` (`SILOCFG3` backward-compatible bits `[5:3]`)

`silo_secret_cfg3_pack_meta` keeps its exact 8-parameter ABI intact (legacy default byte 9 = `0x07`). `silo_secret_cfg3_write_tx` and `silo_secret_cfg3_read_rx` now preserve bits `[5:3]` (`0x38`) automatically; legacy v1/v2 blocks fall back to `0`.

```c
/* Bit 3 = 8  (cfg3FlagAirplane) : full electrical radio/BT/camera power-off
 * Bit 4 = 16 (cfg3FlagLockdown) : continuous Shield (S2MPU + canaries + .text + auto-isolate)
 * Bit 5 = 32 (cfg3FlagDevTrap)  : developer USB-C forensic trap-and-dump + tripwire gate */
extern uint32_t silo_secret_cfg3_get_airplane(uint64_t meta64);
extern uint32_t silo_secret_cfg3_get_lockdown(uint64_t meta64);
extern uint32_t silo_secret_cfg3_get_devtrap(uint64_t meta64);
extern uint32_t silo_secret_cfg3_get_sec_flags(uint64_t meta64);
extern uint64_t silo_secret_cfg3_set_sec_flags(uint64_t meta64, uint32_t airplane,
                                               uint32_t lockdown, uint32_t devTrap);
extern uint64_t silo_secret_cfg3_set_flag(uint64_t meta64, uint32_t flagBit, uint32_t on);
```

---

## 3. Packed Bit Layouts

### `silo_shield_poll_all_s2mpu()` Return (`UInt64`)

| Bits | Field | Description |
|---:|---|---|
| `[4:0]` | `faultFwMask` | `bit 0`=HSI1 (`0x12090000` Modem), `1`=HSI2 (`0x131F0000` UFS/Wi-Fi), `2`=ISPFE (`0x1C140000` Cam), `3`=HSI0 (`0x11070000` USB-C), `4`=DPUF0 (`0x19870000` Disp) |
| `[10:8]` | `firstFwId` | `0..4` of lowest-index faulting firewall, or `7` if clean |
| `[11]` | `hasFault` | `1` iff `faultFwMask != 0` |
| `[14:12]` | `firstVid` | `0..7` of lowest pending VID on `firstFwId` |
| `[15]` | `ispfeOn` | `1` iff `pd_ispfe` (`0x15462484 & 1`) was ON during this poll |
| `[23:16]` | `firstVidBitmap` | `REG_NS_FAULT_STATUS & 0xFF` of `firstFwId` |
| `[28:24]` | `probeErrMask` | `el2_probe_read32` returned `0xDEADFA17` (treated as probe error, NOT a bogus fault) |
| `[63:32]` | `firstFaultInfo` | `REG_NS_FAULT_INFO(firstVid)` of `firstFwId` (0 if clean) |

### Offender Mask -> `silo_shield_isolation_plan(offenderMask, lockdownOn, devTrapOn)`

- **Offender bits:** `0x001`=HSI1(Modem), `0x002`=HSI2(Wi-Fi), `0x004`=ISPFE(Cam), `0x008`=HSI0(USB), `0x010`=DPUF0(Disp), `0x020`=Canary, `0x040`=`.text` hash, `0x080`=Modem DM/DBGCORE/DUMP channel attempt, `0x100`=Tripwire (stripped unless `devTrapOn == 1`).
- **Action bits:** `0x00001`=DENY HSI1, `0x00002`=DENY HSI2 (breach only), `0x00004`=DENY ISPFE, `0x00008`=DENY HSI0 (skipped if `devTrapOn == 1` so forensic dump can flush), `0x00010`=DENY DPUF0, `0x00100`=Modem rail off, `0x00200`=Wi-Fi rail off, `0x00400`=BT rail off, `0x00800`=Camera rail off, `0x10000`=`vault_hard_lock_zeroize()`, `0x20000`=red `SHIELD: TRIPPED!` banner, `0x40000`=USB-C forensic trap-and-dump (**strictly iff `devTrapOn == 1`**), `0x80000`=EL2 halt/quarantine (canary/`.text` breach only when `devTrapOn != 1`).
- **Mode semantics:** `lockdownOn != 0` is **fail-secure** (enables auto-isolation); `devTrapOn == 1` is **fail-closed** (only exact `1` enables Tripwire & USB-C dump). When `lockdownOn == 0`, only alert banner (plus forensic dump iff `devTrapOn == 1`) is returned.

### `silo_shield_tier_policy(airplaneOn, lockdownOn, wifiEn, cellEn)`

| Bit | Name | Rule |
|---:|---|---|
| `0` | `tierWifiRfOn` | `airplaneOn == 0 && wifiEn != 0` |
| `1` | `tierCellRfOn` | `airplaneOn == 0 && cellEn != 0` |
| `2` | `tierWifiS2mpuDeny` | `airplaneOn != 0 \|\| wifiEn == 0` |
| `3` | `tierCellS2mpuDeny` | `airplaneOn != 0 \|\| cellEn == 0` |
| `4` | `tierModemRailOff` | `airplaneOn != 0` |
| `5` | `tierWifiRailOff` | `airplaneOn != 0` |
| `6` | `tierBtRailOff` | `airplaneOn != 0 \|\| lockdownOn != 0` |
| `7` | `tierCamRailOff` | `airplaneOn != 0` |
| `8` | `tierUfsKeepAlive` | **Always `1`** (kernel-proven!) |
| `9` | `tierShieldActive` | `lockdownOn != 0` |

---

## 4. Two-Tier Hardware Cutoff & `HSI2` Shared-UFS Safety Rule

Airplane Mode (`cfg3FlagAirplane`) and Lockdown (`cfg3FlagLockdown`) are **independent**:

- **Tier 1 — Normal Wi-Fi / Cell OFF (`airplaneOn == 0`):**
  - Wi-Fi OFF: disable BCM4390 RF (`WL` down) + cage Wi-Fi DMA `[0x84000000, 0x84100000)` to `MPT_PROT_NONE` via `silo_wifi_s2mpu_cage_with_smpt(..., allow=0)` — **do NOT `deny_all` `s2mpu_s0_hsi2` (`0x131F0000`) because UFS shares `hsi2`!**
  - Cell OFF: disable RF (`SIT_SET_RADIO_POWER(0)`) + call `silo_s2mpu_lockdown_deny_all(0x12090000)` (`hsi1` is dedicated to Exynos 5400).
- **Tier 2 — Airplane Mode ON (`airplaneOn != 0`):**
  - Full **electrical power-off** keeping **UFS alive**:
    1. Modem: `silo_modem_power_off_s5400()` + `silo_s2mpu_lockdown_deny_all(0x12090000)`.
    2. Wi-Fi: pull `WL_REG_ON` (`gph3-4`) LOW + `PCIE1_PERST#` (`gph3-0`) LOW (`GPIO_HSI2 = 0x13040000`, RMW only pins 0 and 4!). Keep `hsi2` serving UFS DMA only (Wi-Fi DMA slot set `NO_ACCESS`).
    3. BT: `silo_bt_power_off()` (`BT_REG_ON gpn8-0` LOW + `gpp24-3` latch).
    4. Camera: `silo_cam_hw_power_off()` + `silo_cam_csis_power_off()` + `silo_s2mpu_lockdown_deny_all(0x1C140000)` **only if `(el2_probe_read32(0x15462484) & 1) != 0`**.
  - On critical **Lockdown breach** (`offBitCanary`, `offBitTextHash`, or active `hsi2` fault), `actDenyHsi2Wifi` authorizes immediate `silo_s2mpu_lockdown_deny_all(0x131F0000)` to stop active malicious DMA (after flushing any forensic dump if `devTrapOn == 1`).

---

## 5. Exact `build_pixel.sh` & `pixel_main.c` Wiring (`@integrator-3`)

1. **`build_pixel.sh`**: add `compile_lean SiloShield drivers/security/SiloShield.lean` and append `build/SiloShield.o` to `$LD`.
2. **State & `SILOCFG3` persistence** (`pixel_main.c`):
   - Add `static uint32_t g_cfg_airplane = 0u, g_cfg_lockdown = 0u, g_cfg_dev_trap = 0u;`
   - In `silo_cfg3_current_meta64()`: wrap return in `silo_secret_cfg3_set_sec_flags(base, g_cfg_airplane, g_cfg_lockdown, g_cfg_dev_trap)`.
   - In `silo_cfg3_apply_meta64(meta)`: unpack `g_cfg_airplane = silo_secret_cfg3_get_airplane(meta);`, `g_cfg_lockdown = silo_secret_cfg3_get_lockdown(meta);`, `g_cfg_dev_trap = silo_secret_cfg3_get_devtrap(meta);`.
   - Call `silo_shield_bt_hard_off(g_cfg_airplane, g_cfg_lockdown)` before any BT enable; enforce `silo_shield_modem_chan_allowed(ch_id, boot_mode, data_ok)` in `modem_ipc_ring_xchg()` (`pixel_main.c:7992`), latching `offBitModemChan (0x80)` if denied.
3. **9 Canary Guard Slots (8 logical zones)**:
   - Seed `g_shield_seed` once at boot: `cntpct_el0 ^ ((uint64_t)g_vault_hw_salt) ^ ...` (mix in GSA/ST54L TRNG bytes when available).
   - Place aligned 8-byte sentinel words via `silo_shield_canary_expected(g_shield_seed, z)`:
     - `0` / `1`: Vault lo/hi (adjacent to `g_secret_slots[16][92]` in static BSS).
     - `2`: EL2 stack bottom (`_el2_stack_top - 0x10000`, right above `_bss_end` in `pixel.ld:43` — verify 64 KiB stack alignment).
     - `3` / `4`: Wi-Fi DMA lo/hi (sentinel page at `WIFI_DMA_BASE` guard or shadow words adjacent to `WIFI_DMA_BASE=0x84000000` / `+0x100000` — **do not place inside active BCM4390 MsgBuf ring bytes!**).
     - `5` / `6`: Modem DMA lo/hi (guard words outside active `MODEM_DMA_BASE=0x84200000..0x84400000` SBD/MSI regions).
     - `7` / `8`: Trusty SHM lo/hi (guard words immediately before/after `g_trusty_shm = g_arena_base + 0x04E00000`, size `0x10000`).
4. **Incremental `.text` Integrity Check (zero UI lag)**:
   - Define linker bounds or check `_image_start + 0x40` .. `_rodata_end` (or `&_image_start` .. `&_rela_start` covering `.text` + `.rodata` before any writable section).
   - At boot (once self-relocation finishes!): run `silo_shield_hash_chunk()` over the full range to capture `g_shield_text_golden`.
   - In the main UI loop (each tick): hash `64` words (`256 B`) via `silo_shield_hash_chunk()`; on wrap, compare with `silo_shield_hash_verify(acc, g_shield_text_golden)` and increment `g_shield_text_checks++` (latch `0x40` on mismatch!).
5. **Continuous Poll + Auto-Isolate Executor**:
   - Every UI tick (always if `g_cfg_lockdown != 0`, or on Tripwire click):
     - Call `poll = silo_shield_poll_all_s2mpu()`. Extract `offMask = (uint32_t)(poll & 0x1Fu)` (plus `0x20` canary fail, `0x40` `.text` fail, `0x80` modem DM/DUMP block, or `silo_shield_tripwire_mask(g_cfg_dev_trap)` on Settings button press).
     - Call `act = silo_shield_isolation_plan(offMask, g_cfg_lockdown, g_cfg_dev_trap)`.
     - Execute set bits in order:
       1. If `act & 0x40000`: emit USB-C forensic trap-and-dump (`18d1:5110`, format below) **before** halting or denying `hsi0`.
       2. If `act & 0x10000`: call `vault_hard_lock_zeroize()`.
       3. Rail cutoffs (`0x00100` modem, `0x00200` Wi-Fi, `0x00400` BT, `0x00800` camera) + S2MPU `DENY-ALL` (`0x00001..0x00010`, skipping `ispfe` if `pd_ispfe` off).
       4. If `act & 0x20000`: latch red `SHIELD: TRIPPED!` banner for `SiloSettingsUi`.
       5. If `act & 0x80000`: flush OLED banner & enter `for (;;) __asm__("wfe")`.

---

## 6. USB-C Forensic Trap-and-Dump Snapshot Format (`18d1:5110`, `devTrapOn == 1` ONLY)

Emitted as a fixed **128-byte** little-endian binary record (zero Vault plaintext, zero PIN, zero decrypted buffers ever included!):

| Offset | Size | Field | Description |
|---:|---:|---|---|
| `0` | `4` | `magic` | `0x31304653` (`"SF01"` LE — disjoint from `SVL1`, `SBP1`, `SMD1`, `SWF1`, `SCM1`, `SNT1`) |
| `4` | `2` | `version` | `1` |
| `6` | `2` | `flags` | `[0]=lockdownOn`, `[1]=airplaneOn`, `[2]=devTrapOn`, `[3]=isTripwire`, `[4]=ispfeOn` |
| `8` | `4` | `offenderMask` | Input offender bitmap (`0x000..0x1FF`) |
| `12` | `4` | `actionMask` | Returned `silo_shield_isolation_plan()` bitmap |
| `16` | `8` | `cntpct` | ARM64 `CNTPCT_EL0` timestamp |
| `24` | `8` | `s2mpuPoll` | Raw `silo_shield_poll_all_s2mpu()` word |
| `32` | `8` | `faultPa` | `silo_shield_read_fault_pa(firstFw, firstVid)` |
| `40` | `4` | `faultInfo` | `REG_NS_FAULT_INFO(firstVid)` |
| `44` | `4` | `canaryBadMask` | 9-bit bitmap of failed canary slots (`0..8`) |
| `48` | `8` | `textHashCur` | Last completed `.text` hash |
| `56` | `8` | `textHashGolden` | Boot-captured golden `.text` hash |
| `64` | `4` | `canaryChecks` | Completed canary sweep count |
| `68` | `4` | `textChecks` | Completed `.text` sweep count |
| `72` | `4` | `blockedChId` | Offending Modem IPC channel ID (`0` if none) |
| `76` | `4` | `reserved0` | `0` |
| `80` | `40` | `reserved1` | Zero-filled (or per-firewall `FAULT_STATUS` snapshots `5 × 8 B`: `fstat` + `finfo` for `fw 0..4`) |
| `120` | `8` | `checksum` | `silo_shield_hash_chunk()` over bytes `[0..119]` (30 `uint32_t` words) |

> **Security invariant:** Never emit a `"SF01"` record when `g_cfg_dev_trap != 1`. When `g_cfg_dev_trap == 0` (normal/Lockdown user mode), `silo_shield_isolation_plan` guarantees bit 18 (`0x40000`) is **0** and `silo_shield_tripwire_mask` returns **0**.
