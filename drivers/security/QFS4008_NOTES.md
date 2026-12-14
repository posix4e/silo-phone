# SiloQfs4008 — Qualcomm `QFS4008` Ultrasonic FP Notes (Pixel 9 Pro XL / `komodo`)

**Files owned by `@fp-qfs`:**
- `drivers/security/SiloQfs4008.lean` (new, pure-Lean 4, read-only MMIO — **0 `el2_hw_write32` imports**)
- `drivers/security/QFS4008_NOTES.md`

---

## 1. Verified Hardware & Driver Map

### A. AP-Side GPIO / IRQ (`zuma-board-ultrasonic-udfps.dtsi` + live `vendor_dlkm_a:/lib/modules/qbt_handler.ko`)

Extracted read-only via Silo EL2 `SMD1 cmd=12 target=10` (`vendor_dlkm_a` ino `76`, `83,689 B`, unstripped symbols):

| Resource | Exact Detail | Verification Source |
|---|---|---|
| Sensor / Driver | Qualcomm 3D Sonic Gen 2 (`qfs4008`), `compatible = "qcom,qbt-handler"` | `SiloNfcFp.lean:28`, `qbt_handler.ko` |
| Secure SPI Bus | 40 MHz secure SPI owned exclusively by Trusty TEE (no AP SPI access) | `NFC_FP_NOTES.md:21`, `SEC_ELEM_NOTES.md:40` |
| Power Rail | `S2MPG15` `s_ldo22_reg` (`1.85 V`), `regulator-always-on` (no regulator calls in `qbt_handler.ko`) | `NFC_FP_NOTES.md:21`, `qbt_handler.ko` |
| AP IPC GPIO | `qcom,ipc-gpio` (`qcom,ipc`, `qcomfp_intr1`) = `gpa7-6` (`GPIO_ALIVE` `pinctrl_0@0x154D0000`, `GPA7CON=0x154D00C0`, `GPA7DAT=0x154D00C4` bit 6, `GPA7PUD=0x154D00C8`) | `SiloNfcFp.lean:59`, `qbt_handler.ko` |
| Shared-Bank Neighbor | `gpa7-5` (`0x154D00C4` bit 5) = `ST21NFC` `NFC_IRQ` (**strictly distinct**; `SiloQfs4008.lean` performs zero MMIO writes) | `SiloNfcFp.lean:59`, `qfs_gpio_bank_isolation_verified` |
| `setup_ipc_irq` (`0x1174`) | `devm_request_threaded_irq(..., flags = 0x2002)` = **`IRQF_TRIGGER_FALLING \| IRQF_ONESHOT`** | Disassembled verbatim from `qbt_handler.ko` |
| `setup_fd_gpio_irq` (`0x1060`) | `devm_request_any_context_irq(..., flags = 0x0003)` = **`IRQF_TRIGGER_RISING \| IRQF_TRIGGER_FALLING`** (`qcom,finger-detect` / optional `WUHB_INT`: `"Skipping as WUHB_INT is disconnected"`) | Disassembled verbatim from `qbt_handler.ko` |
| Other DT / Device Nodes | `qcom,intr2` (touch INT2 output), `/dev/qbt_ipc`, `/dev/qbt_fd`, `goog_lptw_notifier_register` | `qbt_handler.ko`, `qfp-daemon.rc:31-34` |
| `GPA7PUD` Width Note | `SiloNfcFp.lean:253` uses 2 bits/pin while `drivers/gpio/README.md:66` notes 4 bits/pin on `bank_type_7`; `SiloQfs4008.lean` returns raw `GPA7PUD` without guessing a shift | Repo audit |

> **UDFPS Rect Mismatch Found:** `drivers/vault/SiloVault.lean:1077` draws the lockscreen reticle at `x = 452..892, y = 2220..2660`, whereas `pixel_main.c:16165` checks `g_fp_pad_down` at `x = 520..824, y = 2080..2384`. `silo_qfs_udfps_rect_mask(tx, ty)` reports both (bit 0 = Vault, bit 1 = `pixel_main.c`) so `@integrator-3` can align them cleanly.

---

## 2. Live `vendor_a` HAL Extraction & Exact Trusty TIPC Protocol

Extracted read-only via Silo EL2 `SMD1 cmd=12 target=9` (`vendor_a`) by `@integrator-3` (`#306`, `#309`):
- `/bin/hw/qfp-daemon` (ino `167`, `69,104 B`)
- `/lib64/libqfp-service.so` (ino `4207`, `763,312 B`)
- `/lib64/libqfstrusty_intf.so` (ino `4209`, `52,016 B`)
- `/etc/init/qfp-daemon.rc` (ino `684`, `2,520 B`), `/etc/vintf/manifest/qfp-daemon.xml` (ino `935`, `461 B`)
- `/firmware/qfs.app` (ino `2407`, **`10,129,785 B`**, COSE-signed `"TrustyApp"`)
- `/bin/trusty_apploader` (ino `313`, `51,744 B`, connects to **`com.android.trusty.apploader`**)

### Exact Port Name & Live Probe Result
- **Device:** `/dev/trusty-ipc-dev0` (`persist.vendor.qfp.tz_dev_name`)
- **Real Trusty Port:** **`com.android.trusty.qfs`** (`22` B, `persist.vendor.qfp.tz_srv_name`, verified in `libqfp-service.so:0x2538f`)
- **Live `SFP1 cmd=5` Probe Result (Pixel 9 Pro XL silicon, `#306`):**
  `TRUSTY_TIPC: cmd=5 res=0x40000000ffffffd7 api=0 step=0x0 err=0xffffffd7 status=-41 remote=0 maxSz=0 maxCnt=0 verified=0 mask=0x0`
  - Why `-41` (`ERR_NOT_FOUND`): `qfs.app` is **not** baked into Trusty at boot! `qfp-daemon.rc:64-66` loads it dynamically:
    ```rc
    on property:ro.vendor.trusty.storage.fs_ready=1
        exec_background - system shell -- /vendor/bin/trusty_apploader /vendor/firmware/qfs.app
    ```
  - **NOT loaded/exec'd** in Silo EL2 (10.1 MiB loadable TA gated on `ro.vendor.trusty.storage.fs_ready=1`).

### Outer TIPC Wire Format (Disassembled from `libqfstrusty_intf.so:Trusty_send_cmd` @ `0x4440`)
- Allocates two page-aligned DMA-bufs (`req`, `rsp`), each capped at `<= 0x400000` (4 MiB).
- Sends a **32-byte TIPC message** via `tipc_send(fd, iov, 1, shm_fds, 2)` carrying two `trusty_shm` descriptors:
  ```c
  struct qfs_tipc_shm_desc {
      uint32_t magic;    /* 0x5146534D ("MSFQ" LE) */
      uint32_t size;     /* page-aligned buffer size */
      uint64_t reserved; /* 0 */
  };
  struct qfs_tipc_msg {
      struct qfs_tipc_shm_desc req; /* +0x00 */
      struct qfs_tipc_shm_desc rsp; /* +0x10 */
  };
  ```
- Reads back a **4-byte `int32_t` return status**, then copies `rsp_len` bytes from `rsp` buffer.

### Inner `QfpCommand` Wire Format (Disassembled from `libqfp-service.so`)
- Header word: `cmd_id | (cmd_ver << 16)`.
- `QfpCommand::detectFinger` (`0x6cba0`): `req = { uint32_t cmd = 0x7F (127); uint32_t mode; }` (`8 B`), `rsp = { int32_t status; uint32_t detected; }` (`8 B`).
- `QfpCommand::retrieveIPC` (`0x60060`): `req = { uint32_t hdr = 0x84 (132) | (ver << 16); }` (`4 B`), `rsp = 1288 B`.
- `QfpCommand::setEncapsulatedKeyVer` (`0x6c810`): `cmd = 0x156 (342) | (ver << 16)` (**forbidden** — key provisioning).
- Full named `QFP_CMD_*` set in `libqfstrusty_intf.so` / `libqfp-service.so`: `GET_VERSION`, `ENUM_DEVICES`, `OPEN_DEVICE`, `CLOSE_DEVICE`, `OPEN_FRAMEWORK`, `RETRIEVE_FRAMEWORK_STATE`, `GET_ASIC_CONFIG`, `SET_ASIC_CONFIG`, `FULL_CALIBRATION`, `REALTIME_CALIBRATION`, `DETECT_FINGER`, `SCAN`, `ENROLL_BEGIN/CAPTURE/COMMIT/CANCEL`, `VERIFY_CAPTURE`, `IDENTIFY_CAPTURE`, `ENUM_ENROLLMENTS`, `GET_ENROLLMENT`, `RETRIEVE_ENROLLMENT`, `SAVE_ENROLLMENT`, `DELETE_ENROLLMENT`, `DELETE_ALL_ENROLLMENTS`, `GET_FINGERPRINT`, `SAVE_FINGERPRINT`, `DELETE_FINGER`.

---

## 3. Storage Architecture Verdict: Hybrid (**Path A Data / Path B Gate -> Treat as Path B Today**)

- **Data path (Path A-like):** `libqfp-service.so` stores encrypted template/calibration/BGE blobs in **normal-world VFS files** (`1 512 /data/vendor/misc/qti_fp /mnt/vendor/persist/qti_fp`, `vfs_tmplt.dat`, `vfs_calib.dat`, `vfs_bge.dat`) via `updateTovfs`/`updateFromvfs`, `store_template_data`/`read_template_data`, and `setEncapsulatedKey`.
- **Boot / key dependency (Path B gate):** `qfp-daemon.rc:64` explicitly waits for `ro.vendor.trusty.storage.fs_ready=1` before calling `/vendor/bin/trusty_apploader /vendor/firmware/qfs.app`.
- **Silo EL2 Decision:** Treat `QFS4008` strictly as **Path B (read-only liveness/finger-down/IPC GPIO monitoring only)** today:
  - Do **not** start `storageproxyd`, load `qfs.app`, or touch `/persist`, `efs`, RPMB, or GrapheneOS templates.
  - Do **not** spoof fingerprint authentication.
  - Future optional research (separate audited task): inspect `qfs.app` manifest UUID/permissions read-only before ever considering `com.android.trusty.apploader` volatile-RAM loading.

---

## 4. `SiloQfs4008.lean` Exported C ABI (10 Exports, 0 New C Externs, 0 `el2_hw_write32`)

```c
extern uint64_t silo_qfs_probe_gpio(void);
extern uint32_t silo_qfs_read_gpa7_con_raw(void);
extern uint32_t silo_qfs_read_gpa7_pud_raw(void);
extern uint64_t silo_qfs_ipc_edge_step(uint64_t prevState, uint32_t ipcLvl);
extern uint64_t silo_qfs_wait_ipc_change(uint32_t startLvl, uint32_t timeoutMs);
extern uint32_t silo_qfs_udfps_rect_mask(uint32_t tx, uint32_t ty);
extern uint32_t silo_qfs_op_allowed(uint32_t pathMode, uint32_t opId);
extern uint32_t silo_qfs_port_name_safe(uint64_t shmPhys, uint32_t shmSize, uint32_t nameOff, uint32_t nameLen);
extern uint32_t silo_qfs_tipc_encode_hdr(uint64_t shmPhys, uint32_t shmSize, uint32_t msgOff,
                                         uint32_t localAddr, uint32_t remoteAddr,
                                         uint32_t payLen, uint32_t flags,
                                         uint32_t pathMode, uint32_t opId);
extern uint64_t silo_qfs_tipc_decode_hdr(uint64_t shmPhys, uint32_t shmSize, uint32_t msgOff, uint32_t expectDst);
```

- External imports: ONLY `el2_hw_read32`, `el2_delay_ms`, `el2_probe_read32`, `el2_probe_write32` (**no `el2_hw_write32`** — statically zero MMIO writes!).
- Reuses `SiloTrustyTipc.lean` for FF-A v1.0 / Trusty API v5 transport (not duplicated here; `SiloTrustyTipc.lean` left untouched to preserve its verified ABI).
- Note: `SiloQfs4008.lean` is ready to link into `build_pixel.sh` when desired; no `pixel_main.c` or `build_pixel.sh` edits were made by `@fp-qfs`.

---

## 5. Offline Verification Summary (`/tmp/silo_qfs/`)

- `lean4-stack-v4 -c`: **0 errors, 0 warnings**; **4/4** kernel-checked `decide` proof bundles PASS:
  - `qfs_gpio_bank_isolation_verified`
  - `qfs_ipc_edge_machine_verified`
  - `qfs_policy_geometry_and_tipc_verified`
  - `qfs_verified_vendor_protocol`
- Zero-alloc + zero-MMIO-write grep (`lean_alloc_ctor|lean_mk_string|lean_nat_|lean_uint32_dec_le|lean_uint32_add|lean_uint64_mul|lean_uint64_div|el2_hw_write32`): **`ZERO_ALLOC_AND_ZERO_MMIO_WRITE_OK`**.
- Freestanding AArch64 `clang -Os -ffreestanding -nostdinc -I include -DNDEBUG -Werror=implicit-function-declaration` + `build/ld.lld -pie -nostdlib --no-dynamic-linker --gc-sections`: **6.3 KiB PIE ELF**, **0 undefined symbols**, **`ZERO_LEAN_RUNTIME_SYMS`**.
- Host C smoke test (asserts enabled, `-Wall -Wextra -Werror`, `abort()` on `lean_*`/`initialize_Init`, forbidden MMIO read abort): **`QFS4008_HOST_SMOKE_ALL_10_EXPORTS_PASS`**.

### Safety Checklist
- Zero writes to `/persist`, `efs`, RPMB, or GrapheneOS biometric templates.
- Zero fingerprint auth/match spoofing.
- Zero access to `0x15463E84`, `gpa0-1`, `gph1-5`, `gph1-6`, or `gpa7-5`.
- No `git commit` / `git push`; no edits to `pixel_main.c`, `build_pixel.sh`, or `SiloTrustyTipc.lean`; USB-C (`18d1:5110`) untouched.
