# SiloTrustyTipc — Trusty Virtio-over-SMC & TIPC Client Notes

**Files owned by `@trusty-fp`:**
- `drivers/security/SiloTrustyTipc.lean`
- `drivers/security/TRUSTY_TIPC_NOTES.md`

---

## 1. Critical Verbatim AOSP `smcall.h` Entity-ID Correction

In AOSP `include/linux/trusty/smcall.h`:
- `SMC_FASTCALL_NR(entity, fn) = 0x80000000 | ((entity & 0x3F) << 24) | (fn & 0xFFFF)`
- `SMC_STDCALL_NR(entity, fn)  = 0x00000000 | ((entity & 0x3F) << 24) | (fn & 0xFFFF)`
- **`SMC_ENTITY_TRUSTED_OS = 50 (0x32)`**
- **`SMC_ENTITY_SECURE_MONITOR = 60 (0x3C)`**

| Macro | Entity | Fn | Exact Hex ID | Note |
|---|---|---|---|---|
| `SMC_FC_GET_VERSION_STR` | `60 (0x3C)` | `10` | `0xBC00000A` | Live-verified in `pixel_main.c:10335` |
| `SMC_FC_API_VERSION` | `60 (0x3C)` | `11` | `0xBC00000B` | Live-verified in `pixel_main.c:10327` (requests API v4) |
| `SMC_SC_RESTART_LAST` | `60 (0x3C)` | `0` | `0x3C000000` | NOT `SMC_SC_NOP` — restarts interrupted stdcall |
| `SMC_SC_LOCKED_NOP` | `60 (0x3C)` | `1` | `0x3C000001` | Locked deferred-work NOP |
| `SMC_SC_RESTART_FIQ` | `60 (0x3C)` | `2` | `0x3C000002` | Restarts FIQ-interrupted stdcall |
| `SMC_SC_NOP` | `60 (0x3C)` | `3` | `0x3C000003` | Standard deferred-work NOP |
| `SMC_SC_VIRTIO_GET_DESCR` | **`50 (0x32)`** | `20` | **`0x32000014`** | Entity 50, **NOT** `0x3C000014` |
| `SMC_SC_VIRTIO_START` | **`50 (0x32)`** | `21` | **`0x32000015`** | Entity 50, **NOT** `0x3C000015` |
| `SMC_SC_VIRTIO_STOP` | **`50 (0x32)`** | `22` | **`0x32000016`** | Entity 50, **NOT** `0x3C000016` |
| `SMC_SC_VDEV_RESET` | **`50 (0x32)`** | `23` | **`0x32000017`** | Entity 50, **NOT** `0x3C000017` |
| `SMC_SC_VDEV_KICK_VQ` | **`50 (0x32)`** | `24` | **`0x32000018`** | Entity 50, **NOT** `0x3C000018` |
| `SMC_NC_VDEV_KICK_VQ` | **`50 (0x32)`** | `25` | **`0x32000019`** | API >= 3 NOP arg1 (reference constant) |

`isTrustySmcAllowed()` enforces a strict fail-closed allowlist permitting only the 11 SMCs above (`0xBC00000A`, `0xBC00000B`, `0x3C000000..03`, `0x32000014..18`). Mis-encoded entity-60 Virtio IDs (`0x3C000014..18`), PSCI reset (`0x84000009`), and unrelated SMCs return `SM_ERR_NOT_ALLOWED (0xFFFFFFF7)` without executing `smc`.

> **Trusty API v5 + ARM FF-A v1.0 (`MEM_OBJ`):** Live Pixel 9 Pro XL silicon returned **`API_VER=5`** (`Project: ripcurrentpro, Build: 15189916`) and rejected legacy v4 `0x32000014` (`err=-2`). `SiloTrustyTipc.lean` now negotiates API v5 via `el2_smc8_buf` (`el2_smc8_raw` in `pixel_boot.S`) and uses the verbatim ARM FF-A v1.0 SMCs (`0x84000063` `VERSION`, `0x84000064` `FEATURES`, `0xC4000066` `RXTX_MAP_64`, `0x84000067` `RXTX_UNMAP`, `0x84000069` `ID_GET`, `0x84000073` `MEM_SHARE`, `0x84000077` `MEM_RECLAIM`, `ffa_mtd` 80 B, `attr=0x2F`, `perm=0x02` `FFA_MEM_PERM_RW` per AOSP `trusty-mem.c`) with `+0xA000` (`ffa_tx`), `+0xB000` (`ffa_rx`), `+0xC000` (`smc8_regs`), and `+0xC100` (FF-A diagnostics/handles, `+0x48..0x53` parsed `vdevNotify`/`rxNotify`/`txNotify`). Legacy v4 fallback remains intact.
>
> **Live FF-A v1.0 Silicon Finding (`ripcurrentpro`):** `cmd=1` (`DESCR_PROBE`) passed live on silicon (`ffaVer=0x00010000`, `lid=0x0`, `dH=0xffffffc8`, `dsz=128`, `vr0N=32`, `vr1N=32`, `alLog=12 [4096]`, `rscOff=0x14`, `FAULTS total=0`). `cmd=2`/`cmd=3` subsequently hit `SM_ERR_NOT_ALLOWED (-9)` on `SMC_SC_VIRTIO_GET_DESCR` because Trusty S-EL1 `lib/trusty/trusty_virtio.c` calls `create_new_bus()` and returns `ERR_NOT_ALLOWED` on a second `GET_DESCR` until `SMC_SC_VIRTIO_STOP` calls `remove_client_bus()`. Fixed by: (1) calling `SMC_SC_VIRTIO_STOP(descrIdLo, descrIdHi, dsz)` before `ffaReclaim`/`ffaUnmap` in both `probeDescrInternal()` and `probePortV5()`, with a one-shot `VIRTIO_STOP(0,0,0)` retry if `GET_DESCR` returns `-9`; (2) sharing `descr` first and parsing exact `vdevNotify`/`rxNotify`/`txNotify` (`u32`) before sharing rings/buffers and calling `SMC_SC_VDEV_KICK_VQ(vdevNotify, vqNotify, 0)` / `SMC_SC_VDEV_RESET(vdevNotify, 0, 0)`; (3) kicking RX vq + draining/re-posting `GO_ONLINE` during `pollConnRspLoopV5` (24 iterations), and using separate `tx0`/`tx1` buffers for `DISC_REQ` vs `RELEASE`.

---

## 2. Shared DMA Buffer Layout (`shmPhys`, 4 KiB-aligned, `< 4 GiB`, min `0xA000` B)

Recommended buffer: `static uint8_t g_trusty_shm[0x10000] __attribute__((aligned(4096)));` (64 KiB, strictly inside `[0x80000000, 0x100000000)` so 32-bit `fw_rsc_vdev_vring.da` never truncates!).

| Offset | Size | Purpose |
|---|---|---|
| `+0x0000` | `0x1000` (4 KiB) | `descr`: `struct resource_table` + `fw_rsc_hdr(RSC_VDEV=3)` + `fw_rsc_vdev(VIRTIO_ID_TIPC=13)` + `vring0` + `vring1` + `tipc_dev_config` |
| `+0x1000` | `0x2000` (8 KiB) | `vring0` (RX, `vqs[0]`, Trusty -> EL2, `VRING_DESC_F_WRITE=2`, supports up to `num=16` @ `align=4096`) |
| `+0x3000` | `0x2000` (8 KiB) | `vring1` (TX, `vqs[1]`, EL2 -> Trusty, `flags=0`) |
| `+0x5000` | `0x2000` (8 KiB) | RX message buffer slots (`16 × 512 B`) |
| `+0x7000` | `0x2000` (8 KiB) | TX message buffer slots (`16 × 512 B`) |
| `+0x9000` | `0x0020` (32 B) | Scratch: `+0x00=status`, `+0x04=remote`, `+0x08=max_msg_size`, `+0x0C=max_msg_cnt`, `+0x10=apiVer`, `+0x14=descrSz`, `+0x18=rscOff` |
| `+0x9100` | `0x0020` (32 B) | FP candidate sweep per-port `status` words (`+4 * portId` for `portId = 1..7`) |
| `+0x9200` | `0x0E00` | Caller scratch (e.g., ASCII port name for `silo_trusty_tipc_probe_port_buf`) |

**TIPC Framing (`drivers/trusty/trusty-ipc.c` / `ql-tipc`):**
- `TIPC_CTRL_ADDR = 53`, `TIPC_MIN_LOCAL_ADDR = 1024`, `TIPC_MAX_SRV_NAME_LEN = 256`
- `struct tipc_msg_hdr` (16 B LE): `src:u32, dst:u32, reserved:u32, len:u16, flags:u16`
- `struct tipc_ctrl_msg` (8 B LE): `type:u32, body_len:u32` (`GO_ONLINE=1`, `GO_OFFLINE=2`, `CONN_REQ=3`, `CONN_RSP=4`, `DISC_REQ=5`, `RELEASE=6`)
- `CONN_REQ` sends zero-padded `char name[256]` (`body_len = 256`, `totalLen = 280`, verbatim `tipc_virtio_dev.c:562` `sizeof(struct tipc_conn_req_body)`).
- `CONN_RSP` matches `src = 53, dst = 53` (`TIPC_CTRL_ADDR`, verbatim `tipc_virtio_dev.c:380` `send_conn_rsp`) and `body.target = expectLocal`, parsing `status, remote, max_msg_size, max_msg_cnt` (20 B) while re-posting/skipping prior `GO_ONLINE` packets.
- Non-destructive teardown sends `DISC_REQ` (`body_len = 4`, if connected), then `SMC_SC_VDEV_RESET` + `SMC_SC_VIRTIO_STOP` + `ffaReclaimAll` (verbatim `tipc_virtio_dev.c:handle_ctrl_msg` has no `RELEASE` handler; `struct tipc_release_body` is `u64 id`).

---

## 3. Port Names — Verified vs Candidate Status

| `portId` | Status | Port String | Length | Source / Notes |
|---|---|---|---|---|
| `0` | **VERIFIED** | `com.android.trusty.gsa.hwmgr.aoc` | `32` | Public Tensor GSA driver (`gsa_tz_send_hwmgr_state_cmd`, `drivers/audio/MIC_NOTES.md`). Probe does `CONN_REQ -> CONN_RSP -> DISC_REQ` only; **zero** `START`/`STOP`/`SET_STATE` payload sent! |
| `1` | **CANDIDATE** | `com.android.trusty.fingerprint` | `30` | Generic AOSP Trusty naming (unverified on `komodo` vendor image) |
| `2` | **CANDIDATE** | `com.android.trusty.biometrics.fingerprint` | `41` | Generic AOSP biometrics naming (unverified on `komodo` vendor image) |
| `3` | **CANDIDATE** | `com.google.android.trusty.fingerprint` | `37` | Google vendor namespace candidate (unverified on `komodo` vendor image) |
| `4` | **CANDIDATE** | `com.qualcomm.qti.biometrics.fingerprint` | `39` | QTI biometrics candidate for `QFS4008` (unverified on `komodo` vendor image) |
| `5` | **CANDIDATE** | `com.qualcomm.qti.qbt` | `20` | QBT handler candidate (unverified on `komodo` vendor image) |
| `6` | **CANDIDATE** | `com.android.trusty.qbt` | `22` | Trusty QBT candidate (unverified on `komodo` vendor image) |
| `7` | **CANDIDATE** | `com.android.trusty.fp` | `21` | Short Trusty FP candidate (unverified on `komodo` vendor image) |

> **Honesty note:** No proprietary Pixel 9 Pro XL (`komodo`) `QFS4008` Trusty TA port name appears in public AOSP `zuma-board-ultrasonic-udfps.dtsi` / `qbt_handler.c` or in this repo (only AP `qcom,ipc-gpio = gpa7-6` / `qcomfp_intr1` is public). `silo_trusty_tipc_probe_port_buf()` lets `@integrator-2` probe an exact vendor-confirmed port name later via `SFP1` with zero recompile.

---

## 4. Safety Boundary (ABSOLUTE)

- **NEVER** writes `/persist`, `efs`, KeyMint RPMB, or GrapheneOS biometric templates.
- **NEVER** spoofs fingerprint authentication / matching or sends biometric payloads.
- **NEVER** sends AoC `hwmgr` `START`/`STOP`/`SET_STATE` payloads during probing (coordinates read-only with `@audio-mic-auditor` / `SiloMic.lean`).
- `silo_trusty_port_name_safe()` enforces strict ASCII `[A-Za-z0-9._-]` (`1..64` B) and case-insensitively rejects substrings: `storage`, `rpmb`, `keymint`, `keymaster`, `gatekeeper`, `persist`, `efs`, `weaver`, `authsecret`, `keystore`.
- Note on C externs: **0 new C externs**, **0 `lean.h` changes**. Reuses only existing `el2_smc4`, `el2_probe_read32`, `el2_probe_write32`, and `el2_delay_ms`. Because `el2_guard_enter` is C-only (`returns_twice`) and `el2_dcache_civac_range` returns `void`, `@integrator-2` wraps live calls in C:
  ```c
  el2_dcache_civac_range(shm_phys, shm_size);
  if (el2_guard_enter(&tctx) == 0) {
      res = silo_trusty_tipc_probe_port(shm_phys, shm_size, port_id);
      el2_guard_leave(&tctx);
  }
  el2_dcache_civac_range(shm_phys, shm_size);
  ```

---

## 5. Exact Exported C Prototypes (18 Exports)

```c
/* Pure protocol / validation (zero MMIO, zero SMC) */
extern uint64_t silo_trusty_smc_id(uint32_t kind);
extern uint32_t silo_trusty_smc_allowed(uint64_t fid);
extern uint64_t silo_trusty_vring_layout(uint32_t num, uint32_t align);
extern uint64_t silo_trusty_tipc_ctrl_word(uint32_t msgType, uint32_t bodyLen);
extern uint32_t silo_trusty_port_is_verified(uint32_t portId);
extern uint32_t silo_trusty_port_len(uint32_t portId);

/* Pure DMA buffer codec / safety validator (zero SMC; host-testable) */
extern uint32_t silo_trusty_port_name_safe(uint64_t shmPhys, uint32_t shmSize, uint32_t nameOff, uint32_t nameLen);
extern uint64_t silo_trusty_virtio_parse_descr(uint64_t shmPhys, uint32_t shmSize, uint32_t descrSz);
extern uint64_t silo_trusty_tipc_init_rings(uint64_t shmPhys, uint32_t shmSize, uint32_t vr0Num, uint32_t vr1Num, uint32_t vrAlign);
extern uint64_t silo_trusty_tipc_encode_conn_req(uint64_t shmPhys, uint32_t shmSize, uint32_t vr1Num, uint32_t localAddr, uint32_t portId, uint32_t txSlotIdx);
extern uint64_t silo_trusty_tipc_encode_disc_req(uint64_t shmPhys, uint32_t shmSize, uint32_t vr1Num, uint32_t localAddr, uint32_t remoteAddr, uint32_t txSlotIdx);
extern uint64_t silo_trusty_tipc_encode_release(uint64_t shmPhys, uint32_t shmSize, uint32_t vr1Num, uint32_t localAddr, uint32_t txSlotIdx);
extern uint64_t silo_trusty_tipc_parse_conn_rsp(uint64_t shmPhys, uint32_t shmSize, uint32_t rxSlotIdx, uint32_t rxLen, uint32_t expectLocal);

/* Guarded live Virtio-over-SMC non-destructive probes (wrap in el2_guard_enter + dcache civac!) */
extern uint64_t silo_trusty_virtio_probe_descr(uint64_t shmPhys, uint32_t shmSize);
extern uint64_t silo_trusty_virtio_stop_reset(uint32_t vdevId);
extern uint64_t silo_trusty_tipc_probe_port(uint64_t shmPhys, uint32_t shmSize, uint32_t portId);
extern uint64_t silo_trusty_tipc_probe_port_buf(uint64_t shmPhys, uint32_t shmSize, uint32_t nameOff, uint32_t nameLen);
extern uint64_t silo_trusty_tipc_probe_fp_candidates(uint64_t shmPhys, uint32_t shmSize);
```

### Return Word Packing
- `silo_trusty_virtio_probe_descr`:
  - Success (`bit63=1, bit62=1`): `[59:56]=apiVer | [51:40]=descrSzLo12 (exact 32-bit descrSz stored at scratch+0x14) | [39:32]=vr0Num | [31:24]=vr1Num | [23:16]=alLog | [15:0]=rscOff` (zero bitfield overlap; `rxNotify`/`txNotify` live in `descr` at `rscOff+40`/`+60`).
  - Failure (`bit63=0`): `[59:56]=apiVer | [55:48]=errStep (0x01..0x11) | [31:0]=err32 (SM_ERR_* or dsz)`.
- `silo_trusty_tipc_probe_port` / `_probe_port_buf`:
  - Connected (`bit63=1, bit62=1`): `[61:48]=remote14 | [47:40]=maxMsgCnt8 | [31:0]=0`. Scratch `+0x9000..0x900F` stores `(status, remote, max_msg_size, max_msg_cnt)`.
  - Refused (`bit63=0, bit62=1`): `[31:0]=tipcStatus32` (channel responded cleanly, e.g., `-2 ENOENT` / `-13 EACCES`).
  - Transport failure (`bit63=0, bit62=0`): `[59:56]=apiVer | [55:48]=errStep | [31:0]=err32`.
- `silo_trusty_tipc_probe_fp_candidates`:
  - `[63]=anyConnected | [59:56]=firstPortId | [55:48]=probedMask (bits 1..7) | [47:0]=lastResultLow48` (fails fast on first transport error).

---

## 6. USB-C Diagnostic Command Spec (`'T'` / `SFP1`) for `@integrator-2`

Note: `'T'` is **already bound** at `pixel_main.c:14803` (`active_app = 4u`). Follow the exact `'M'`/`"MD"`/`"MC"` and `'V'`/`"VL"` disambiguation pattern already in `pixel_main.c:14760-14805`:
- 1-byte `'T'` -> keep existing `active_app = 4u` behavior unchanged.
- Framed **`"TF"` (`0x54 0x46`, `SFP1`)** (8-byte header + optional payload + CRC-16-CCITT, matching `SMD1`/`SMIC`):
  - `bytes[0..1] = "TF"` (`0x54, 0x46`)
  - `bytes[2] = version (1)`
  - `bytes[3] = cmd`:
    - `1` = `DESCR_PROBE` -> `silo_trusty_virtio_probe_descr(shm, sz)`
    - `2` = `HWMGR_PROBE` -> `silo_trusty_tipc_probe_port(shm, sz, 0)` (`com.android.trusty.gsa.hwmgr.aoc`, VERIFIED)
    - `3` = `FP_SWEEP` -> `silo_trusty_tipc_probe_fp_candidates(shm, sz)` (candidates `1..7`)
    - `4` = `PORT_PROBE_ID` (`payload[0] = portId` in `0..7`)
    - `5` = `PORT_PROBE_NAME` (`payload = ASCII port name`, `1..64` B, copied to `shm+0x9200`, strictly validated by `silo_trusty_port_name_safe`!)
    - `6` = `STOP_RESET` -> `silo_trusty_virtio_stop_reset(0)`
  - `bytes[4..5] = payloadLen (LE16, 0..64)`
  - `bytes[6..7] = crc16_ccitt (LE16)`
- Text response (matching `'Z'` / `'G'` log format):
  - `TRUSTY_TIPC: cmd=<n> res=0x<64hex> api=<v> step=0x<ss> err=0x<eeeeeeee> status=<s32> remote=<r> maxSz=<m> maxCnt=<c> verified=<0|1> mask=0x<mm>`
- **Bonus:** Also wire a quick single-char alias? (e.g. `'t'` is unused in `pixel_main.c:14730-14965` and can run `DESCR_PROBE` + `HWMGR_PROBE` + `FP_SWEEP` read-only!).

---

## 7. Verification Summary (Offline, Strictly No USB-C / Git)

- `lean4-stack-v4 -c` + AArch64 `clang --target=aarch64-unknown-none-elf -ffreestanding -nostdinc -I include -DNDEBUG -Werror=implicit-function-declaration`: **0 warnings, 0 errors**.
- **4/4 kernel-checked `decide` proof bundles PASS:**
  - `trusty_smc_ids_and_allowlist_verified` (entity `50` vs `60` exact IDs + allowlist rejections)
  - `trusty_vring_offsets_and_dma_layout_verified` (`vring_desc`/`avail`/`used` offsets, non-overlap, SHM bounds)
  - `trusty_tipc_ctrl_framing_verified` (`TIPC_CTRL_ADDR=53`, `CONN_REQ`/`CONN_RSP`/`DISC_REQ`/`RELEASE`, `SM_ERR_*`)
  - `trusty_port_encoders_verified` (verified `hwmgr` port `0` LE32 words + candidates `1..7` + ASCII safety)
- Zero-alloc grep (`lean_alloc_ctor|lean_mk_string|lean_nat_|lean_uint32_dec_le|lean_uint32_add|lean_uint64_mul|lean_uint64_div`): **`ZERO_ALLOC_OK`**.
- `ld.lld -pie -nostdlib --no-dynamic-linker --gc-sections` (retaining all 18 exports): **83 KiB ELF, 0 undefined symbols, `ZERO_LEAN_RUNTIME_SYMS`**.
- Host C mock-SMC + mock-DMA smoke test (`-Wall -Wextra -Werror`, `abort()` on unused `lean_*`/`initialize_Init`): **`TRUSTY_TIPC_HOST_SMOKE_ALL_8_PASS`**.
