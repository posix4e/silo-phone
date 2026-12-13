# Silo EL2 — Exynos 5400 Stage-1 `BOOT` Handoff & Pixel `SIT` Modem Operator (`GOAL Track 2`)

This note documents the pure-Lean 4 Exynos 5400 Stage-1 PCIe BootROM handoff (`drivers/modem/SiloModemPcie.lean`) and the standalone zero-allocation Pixel `SIT` modem operator + 3GPP TS 23.040/23.038 SMS-SUBMIT & GSM-7 codec (`drivers/modem/SiloModemControl.lean`), together with the extended `drivers/modem/modem_ctl.py` USB-C CLI.

All **22** exports (`16` in `SiloModemPcie.lean` + `6` in `SiloModemControl.lean`) compile freestanding for AArch64 EL2 with:
- **0 new C externs** (`SiloModemControl.lean` reuses ONLY `el2_net_rx_read8`, `el2_net_tx_read8`, `el2_net_tx_write8`)
- **0 `include/lean/lean.h` changes**
- **0 `Nat`/`Int`/`String`/heap runtime symbols** (verified by `build/ld.lld -pie -nostdlib --no-dynamic-linker --gc-sections`)
- **All 15 prior `SiloModemPcie.lean` exports and universal proofs preserved verbatim**

---

## 1. Verbatim AOSP & 3GPP References

### Exynos 5400 Stage-1 `BOOT` PCIe BootROM Handoff
Verified directly from AOSP `android-gs-caimito-6.1-android16` (`google-modules/radio/samsung/s5400/`):
- **`modem_ctrl.h:13-71`**: `struct msi_reg_type` at `SHMEM_MSI` (`0x84200000`, inside the `S2MPU_HSI1`-enforced `[0x84200000, 0x84400000)` 2 MiB DMA cage):
  - `+0x08`: `err_report` (`0` = no error)
  - `+0x10`: `boot_stage` (`BOOT_STAGE_BL1_DOWNLOAD_DONE_MASK = 0x3FFF`, `BOOT_STAGE_5400_DONE_MASK = 0xFFFF`)
  - `+0x14`: `img_addr_lo` (low 32 bits of Stage-1 `BOOT` physical address)
  - `+0x18`: `img_addr_hi` (high 32 bits of Stage-1 `BOOT` physical address)
  - `+0x1C`: `img_size` (Stage-1 `BOOT` byte length; live `komodo` `modem_a` `TOC[1]` `BOOT` = `138,240 B` / `0x21C00`)
- **`modem_ctrl_s5100.c:1635-1713`** (`set_cp_rom_boot_img` & `check_boot_status`):
  1. Writes `err_report = 0`, `img_addr_lo`, `img_addr_hi`, `img_size` into `SHMEM_MSI` (`0x84200000`).
  2. Calls `s51xx_pcie_send_doorbell_int(pdev, INT_AP2CP_MSG = 1)` writing `1` to `BAR0 + 0x0000` (`0x40000000`, confirmed by `zumapro-board-cp-s5400-sit.dtsi:58` `pci_db_addr = <0x0>`).
  3. Polls `boot_stage` (`+0x10`) / `err_report` (`+0x08`) every `20 ms` (bounded `25 × 20 ms = 500 ms` in EL2).
- **`s51xx_pcie.c:54-144`** (`s51xx_pcie_send_doorbell_int`):
  - Ensures EP `PCI_COMMAND` (`0x12000004`) has `MEM_SPACE | BUS_MASTER` (`0x0006`) set before ringing `BAR0 + 0x0000` with retry if readback returns `0xFFFFFFFF`.
  - Reads `BAR0 + 0x9200` (`diag0`) after handoff poll.

### Pixel `SIT` (`exynos_ipc.h`) & 3GPP SMS Standards
- **Exynos/SIT 12-byte link header + 8-byte RCM header (`20 B` total)**:
  - `start_flag = 0xABCD` (LE: `0xCD 0xAB`), `ch_id = 245` (`EXYNOS_CH_ID_FMT_0`), `rcm_id` (`SIT_DIAL = 0x0001`, `SIT_HANGUP = 0x0002`, `SIT_ANSWER = 0x0003`, `SIT_GET_CURRENT_CALLS = 0x0004`, `SIT_IND_CALL_STATE = 0x0005`, `SIT_GET_BASEBAND_VERSION = 0x0013`, `SIT_GET_SIM_STATUS = 0x0020`, `SIT_GET_NET_REG_STATE = 0x0031`, `SIT_GET_SIGNAL_STRENGTH = 0x0032`, `SIT_SEND_SMS = 0x0040`).
- **3GPP TS 23.040** (`SMS-SUBMIT` TPDU: `SCA_LEN=0x00`, `PDU_TYPE=0x01`, `TP-MR`, `TP-DA` digit count + `TOA` `0x91`/`0x81` + semi-octet BCD with `0xF` pad, `TP-PID=0x00`, `TP-DCS=0x00`, `TP-UDL`, `TP-UD`) + **3GPP TS 23.038** (GSM-7 7-bit septet packing/unpacking; canonical `"hellohello"` <-> `E8 32 9B FD 46 97 D9 EC 37`).

---

## 2. Exact C Prototypes for `@integrator`

### A. New 16th Export in `drivers/modem/SiloModemPcie.lean`
```c
/* Verbatim Exynos 5400 Stage-1 BOOT PCIe BootROM handoff.
 * Pre-checks (fail-closed, zero MMIO writes on failure):
 *   0xE1 : invalid stage1Phys/stage1Size (must be 4 KiB-aligned, 4..262144 B,
 *          strictly inside [0x84201000, 0x84400000) above SHMEM_MSI 4 KiB page)
 *   0xE3 : S2MPU_HSI1 PROT_EN != 0xFF (DMA firewall not armed!)
 *   0xE4 : PCIe0 not in L0 or BAR0 != 0x40000000
 * Return on handoff attempt:
 *   (stageCode << 48) | ((diag0 & 0xFFFF) << 32) | bootStage32
 *   stageCode: 0x5401=BL1_DONE (0x3FFF), 0x5402=BOOT_DONE (0xFFFF),
 *              0x5403=IN_PROGRESS, 0x5404=POLL_TIMEOUT, 0x54EE=CP_ERR_REPORT
 */
extern uint64_t silo_modem_pcie0_boot_stage1(uint64_t stage1Phys, uint32_t stage1Size);
```

### B. All 6 Exports in `drivers/modem/SiloModemControl.lean`
All 6 functions use the existing 512 B `rx_buf` / `tx_buf` byte-accessor staging buffers (`el2_net_rx_read8`, `el2_net_tx_read8`, `el2_net_tx_write8`):
```c
/* 1. Build Pixel SIT_DIAL (0x0001) in tx_buf[0 .. 23+numLen].
 *    Input: rx_buf[0 .. numLen-1] = ASCII dial digits ('0'-'9','+','*','#'), 1..32 B.
 *    Return: (1ULL << 63) | totalFrameLen, or 0 on invalid input. */
extern uint64_t silo_modem_sit_build_dial(uint32_t token, uint32_t numLen);

/* 2. Build Pixel SIT control frame in tx_buf[0 .. 19 or 21].
 *    cmdTag: 0=SIT_HANGUP(callId), 1=SIT_ANSWER, 2=SIT_GET_CURRENT_CALLS,
 *            3=SIT_GET_SIM_STATUS, 4=SIT_GET_NET_REG_STATE,
 *            5=SIT_GET_SIGNAL_STRENGTH, 6=SIT_GET_BASEBAND_VERSION.
 *    Return: (1ULL << 63) | totalFrameLen, or 0 if cmdTag > 6. */
extern uint64_t silo_modem_sit_build_call_ctrl(uint32_t cmdTag, uint32_t token, uint32_t callId);

/* 3. Build 3GPP TS 23.040 SMS-SUBMIT + TS 23.038 GSM-7 wrapped in SIT_SEND_SMS (0x0040).
 *    Input: rx_buf[0 .. dstLen-1]      = ASCII phone number (1..20 chars, optional '+')
 *           rx_buf[32 .. 32+msgLen-1]  = ASCII SMS body (0..160 septets)
 *    Return: (1ULL << 63) | (tpduLen << 16) | totalSitFrameLen, or 0 on error. */
extern uint64_t silo_modem_sit_build_sms_submit(uint32_t token, uint32_t dstLen, uint32_t msgLen);

/* 4. Unpack 3GPP TS 23.038 GSM-7 septets from rx_buf[rxOff..] into tx_buf[dstOff..].
 *    Return: septetCount (1..160) on OK, or 0 if out of 512 B bounds. */
extern uint32_t silo_modem_gsm7_unpack(uint32_t rxOff, uint32_t septetCount, uint32_t dstOff);

/* 5. Parse Pixel SIT response/indication in rx_buf[0 .. rxLen-1].
 *    Return: 0 if malformed, else:
 *      [63]=1 | [59:56]=kind (1=SIM,2=NET_REG,3=CALL,4=SIG,15=OTHER) | [55:48]=errCode |
 *      [47:32]=msgId | [31:24]=p3 | [23:16]=p2 | [15:8]=p1 | [7:0]=p0. */
extern uint64_t silo_modem_sit_parse_sim_and_reg(uint32_t rxLen);

/* 6. Validate extended SMD1 (0x4D 0x44, cmd 1..9) frame + CRC-16-CCITT in rx_buf[0..rxLen-1].
 *    Return: (1ULL << 63) | (cmd << 32) | (seq << 16) | plen, or 0 if invalid/CRC fail. */
extern uint64_t silo_modem_ctl_validate_smd1(uint32_t rxLen);
```

---

## 3. Required `@integrator` Wiring (`build_pixel.sh` & `pixel_main.c`)

### 1. `build_pixel.sh` (add `SiloModemControl.lean` alongside `SiloModemPcie.lean`)
Compile and link `drivers/modem/SiloModemControl.lean` with the exact same freestanding flags (`lean -c`, `clang -target aarch64-none-elf -I include -DNDEBUG -Werror=implicit-function-declaration`). It needs **no** `initialize_SiloModemControl()` call (zero module-init globals).

### 2. `pixel_main.c` — CRITICAL 1-Line `mmio_window_allowed()` Addition!
`0x40000000..0x40FBFFFC` (`BAR0`) is already allowlisted in `pixel_main.c`, **but** `SHMEM_MSI` (`struct msi_reg_type` at `0x84200000..0x84200FFC`) is NOT yet allowlisted! Without this 1-line entry, `el2_hw_write32`/`el2_hw_read32` inside `silo_modem_pcie0_boot_stage1` will silently drop the `img_addr_lo/hi/size` writes and `boot_stage` reads:
```c
/* Inside mmio_window_allowed(uint64_t addr) in pixel_main.c: */
if (addr >= 0x84200000ULL && addr <= 0x84200FFCULL) return 1; /* Modem SHMEM msi_reg_type */
```

### 3. `pixel_main.c` — Extended `SMD1` Sub-Commands `5..9` Drop-In Dispatch
All existing `SMD1` commands (`1=PROBE_INFO`, `2=POWER_ON`, `3=POWER_OFF`, `4=STAGE_TOC`) stay untouched. Wire commands `5..9` in the USB-C `SMD1` handler (using `silo_modem_ctl_validate_smd1` to verify magic, length, and CRC-16-CCITT first):

| `cmd` | Name | Request Payload (`rx_buf[8..]`) | Action in `pixel_main.c` | ACK `cmd` & Payload |
|---|---|---|---|---|
| `5` | `MD_CMD_BOOT_STAGE1` | `stage1_phys:u64_le`, `stage1_size:u32_le` (`12 B`; `0,0` -> default `0x84280000`, `0x21C00`) | Call `silo_modem_pcie0_boot_stage1(phys, size)` | `0x85`: `status:u64_le` (`8 B`) |
| `6` | `MD_CMD_SIM_STATUS` | `token:u32_le` (`4 B`, or `0 B` default token `1`) | Call `silo_modem_sit_build_call_ctrl(3, tok, 0)` + `silo_modem_probe_sim_det()` | `0x86`: `sim_det:u64_le` + `sit_frame` (`28 B`) |
| `7` | `MD_CMD_DIAL` | `token:u32_le`, `num_len:u8`, `number[num_len]` (`6..37 B`) | Copy `number` to `rx_buf[0..]`, call `silo_modem_sit_build_dial(tok, num_len)` | `0x87`: `sit_rc:u64_le` + `sit_frame` |
| `8` | `MD_CMD_CALL_CTRL` | `token:u32_le`, `cmd_tag:u8`, `call_id:u8` (`6 B`) | Call `silo_modem_sit_build_call_ctrl(cmd_tag, tok, call_id)` | `0x88`: `sit_rc:u64_le` + `sit_frame` |
| `9` | `MD_CMD_SEND_SMS` | `token:u32_le`, `dst_len:u8`, `msg_len:u8`, `dst[dst_len]`, `msg[msg_len]` | Stage `dst` at `rx_buf[0..]`, `msg` at `rx_buf[32..]`, call `silo_modem_sit_build_sms_submit(tok, dst_len, msg_len)` | `0x89`: `sit_rc:u64_le` + `sit_frame` |

When the Exynos 5400 CP reaches `BOOT_DONE (0xFFFF)` and its SBD IPC ring (`CH 245`) is active, write `tx_buf[0..sitLen-1]` straight into the `FMT` SBD TX ring buffer and pass CP responses into `silo_modem_sit_parse_sim_and_reg(rxLen)` + `silo_modem_gsm7_unpack(...)` for live OLED display in `SiloCallUi` / `PHONE` tab!

---

## 4. `modem_ctl.py` Operator CLI Examples

```bash
# 7/7 offline self-test (SMD1, CRC-16, BOOT_STAGE, SBD, SIT, GSM-7, BCD, Stage-1)
python3 drivers/modem/modem_ctl.py --self-test

# Live Pixel 9 Pro XL over USB-C CDC-ACM (/dev/cu.usbmodem*):
python3 drivers/modem/modem_ctl.py --boot-stage1                  # Stage-1 BOOT handoff (0x84280000, 138240 B)
python3 drivers/modem/modem_ctl.py --sim-status                   # Hardware SIM_DET + SIT_GET_SIM_STATUS
python3 drivers/modem/modem_ctl.py --dial +15551234567            # SIT_DIAL voice call
python3 drivers/modem/modem_ctl.py --answer                       # SIT_ANSWER incoming call
python3 drivers/modem/modem_ctl.py --hangup --call-id 1           # SIT_HANGUP active call
python3 drivers/modem/modem_ctl.py --send-sms +15551234567 "hellohello"  # 3GPP SMS-SUBMIT (GSM-7)
```

---

## 5. Verification Summary

1. **Lean 4 Kernel-Checked `decide` Proofs (All PASS):**
   - `SiloModemPcie.lean`: all existing universal S2MPU/cage/SPMI/PCIe/SHMEM proofs **+** `modem_stage1_handoff_bounds_verified` (verifies `0x84280000/0x21C00` accepted; rejects MSI page overlap `0x84200000`, EL2 RAM `0x80080000`, Wi-Fi DMA `0x84000000`, cage overflow, `>256 KiB`, unaligned; verifies all 5 `classifyStage1Outcome` codes).
   - `SiloModemControl.lean`: 4 `decide` proof bundles:
     - `gsm7_hellohello_canonical_3gpp_roundtrip`: proves 3GPP TS 23.038 `"hellohello"` <-> `E8 32 9B FD 46 97 D9 EC 37` pack **and** inverse unpack!
     - `sms_bcd_semi_octet_encoding_verified`: proves `+15551234567` / odd-digit `0xF` pad BCD encoding.
     - `sit_call_ctrl_and_classifiers_verified`: proves all 7 `SIT` control command IDs and all 5 response classifiers.
     - `smd1_extended_operator_cmds_verified`: proves all `SMD1` commands `1..9` length validation + CRC-16-CCITT (`"123456789" == 0x29B1`, `"MD" == 0x6EDF`).
2. **Freestanding AArch64 Compilation & PIE Link (`build/ld.lld`):**
   - Compiled BOTH `SiloModemPcie.lean` & `SiloModemControl.lean` with `lean4-secret-handles` `lean -c` + freestanding AArch64 `clang -I include -DNDEBUG -Werror=implicit-function-declaration`: **0 errors, 0 warnings**.
   - Linked all **22** exports (`16` + `6`) with `build/ld.lld -pie -nostdlib --no-dynamic-linker --gc-sections`: **`27 KiB` ARM64 PIE ELF, 0 `lean_*`/`Nat`/`Int`/`String` runtime symbols, 0 undefined symbols**.
3. **Host C Smoke Tests (compiled without `-DNDEBUG`):**
   - **6/6 PASS**: Stage-1 fail-closed checks (`0xE1`/`0xE3`/`0xE4`), live mocked Stage-1 handoff (`st1=0x5401a5a500003fff`, `img_addr_lo/hi/size`, AP2CP doorbell `BAR0+0=1`), `SIT_DIAL`, `SIT_HANGUP`/`ANSWER`/`SIM_STATUS`, 3GPP `SMS-SUBMIT` (`43 B`, exact `"hellohello"` `E8 32 9B FD 46 97 D9 EC 37` payload + `silo_modem_gsm7_unpack` round-trip), `SIT` SIM/NET_REG parser, and `SMD1` cmd `5..9` validator (rejecting bad CRC).
4. **`modem_ctl.py --self-test`:** **7/7 PASS**.
