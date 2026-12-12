# SiloModemIpc — Pure-Lean `Exynos 5400` PCIe Boot Stage, SBD SHMEM, SIPCv5/SIT IPC Codec & `SMD1` USB-C Modem Inspector

Pure Lean 4 (zero Linux, zero `Nat`/`Int`/`String` runtime symbols, zero heap allocations, zero changes to `include/lean/lean.h`, **zero new C externs**) Exynos 5400 (`144D:A5A5`) Boot ROM stage decoder, SBD (`Shared Buffer Descriptor`) 2 MiB SHMEM allocator, Exynos/SIT & SIPCv5 IPC codec, and `SMD1` (`0x4D 0x44`, `"MD"`) USB-C binary inspector + macOS `modem_ctl.py` CLI.

Verified verbatim (and compiler-`offsetof` checked) against AOSP `android-gs-caimito-6.1-android16` `google-modules/radio/samsung/s5400/` & `google-modules/soc/gs`:
- `modem_ctrl.h`: `struct msi_reg_type` (`0x44` B: `err_report=+0x08`, `boot_stage=+0x10`, `img_addr_lo=+0x14`, `img_addr_hi=+0x18`, `img_size=+0x1C`, `otp_version=+0x20`, `flag_cafe=+0x30`, `sub_boot_stage=+0x34`, `boot_size=+0x40`) and `enum boot_stage_bit_s5400` (`ROM_BIT=0` .. `PCI_WAIT_DOORBELL_BIT=6` .. `BL1_DOWNLOAD_DONE_BIT=13` (`0x3FFF`) .. `DONE_BIT=15` (`0xFFFF`)).
- `link_device_memory.h`: `CMD_INIT_START=0x0001`, `CMD_INIT_END=0x0002`, `CMD_PHONE_START=0x0008`, `CMD_PIF_INIT_DONE=0x000D`, `CMD_NORMAL_POWER_OFF=0x000F`.
- `include/sbd.h` & `link_device_memory_sbd.c`: `CTRL_RGN=0x0`, `CMD_RGN=0x400`, `DESC_RGN=0x800`, `BUFF_RGN=0x10000`, `sizeof(sbd_rb_desc)=0x14 (20 B)`, `sizeof(sbd_rb_channel)=0x08`, `sizeof(sbd_global_desc)=0x70C (1804 B)`.
- `include/exynos_ipc.h`, `include/sipc5.h`, `dt-bindings/soc/google/exynos-cpif.h`: `EXYNOS_START_MASK=0xABCD`, `EXYNOS_HEADER_SIZE=12`, `EXYNOS_CH_ID_FMT_0=245`, `EXYNOS_CH_ID_BOOT=241`, `SIPC5_START_MASK=0xF8`, `SIPC5_MIN_HEADER_SIZE=4`, `SIPC5_CH_ID_FMT_0=235`.

---

## 1. Verification Summary

- **Lean Compiler:** `lean -c` (`lean4-secret-handles`) → **0 errors, 0 warnings**.
- **AArch64 Cross-Compile & Freestanding Link (`ld64.lld -pie -nostdlib --gc-sections`):**
  - Linked all **16** exported `silo_modem_*` functions into a **10 KiB** standalone ARM64 ELF using **ONLY the 3 existing `SiloNet` 512 B buffer callbacks** (`el2_net_rx_read8`, `el2_net_tx_read8`, `el2_net_tx_write8`).
  - **0 `Nat`/`Int`/`String`/`Array`/`alloc_object` symbols** in `SiloModemIpc.o`; **0 `lean_*` runtime symbols** in linked ELF; **0 `lean.h` changes**; **0 new C externs**.
- **Kernel-Checked `decide` Proofs (5 suites in `SiloModemIpc.lean`):**
  1. `smd1_crc16_disjoint_and_roundtrip` — CRC-16-CCITT `"123456789" == 0x29B1`, `"MD" == 0x6EDF`, magic disjointness from `SBP1`/`SNT1`/`SWF1`, header round-trip & malformed rejection.
  2. `exynos5400_boot_stage_decode_verified` — Exact classification of `ROM_IDLE (0)`, `ROM_START (1)`, `PCI_LINKUP (0x1F)`, `CP_BOOT_WAIT_DB (0x7F)`, `STAGE1_PBL_DL (0x0FFF)`, `STAGE2_BL1_DONE (0x3FFF)`, `BOOT_STAGE_DONE (0xFFFF)`, and `BOOT_FAIL (0xFFFFFFFF)`.
  3. `sbd_shmem_2mib_cage_non_overlapping_and_contained` — All 10 SBD SHMEM regions strictly non-overlapping and contained inside `[0x84200000, 0x84400000)` (`end = 0x84301000`), disjoint from EL2 and Wi-Fi `0x84000000`.
  4. `msi_reg_and_boot_cmd_offsets_verified` — Exact AOSP `struct msi_reg_type` offsets (`0x44` B) & `CMD_*` values.
  5. `sipc5_and_sit_header_invariants_verified` — Exact `EXYNOS_START_MASK=0xABCD`, `SIPC5_START_MASK=0xF8`, channel IDs, and `SIT` tag resolution (`0..3` + raw `>= 0x10`).
- **Host CLI & Compiled Lean Parity:**
  - `python3 drivers/modem/modem_ctl.py --self-test` → **6/6 PASS**.
  - Compiled Lean 4 `SiloModemIpc.c` host `.dylib` vs `modem_ctl.py`: **100% bit-for-bit PASS** across `BOOT_STAGE`, SBD 2 MiB layout, 20 B `sbd_rb_desc`, 24 B Stage 1 boot header, Exynos/SIT req/resp, SIPCv5 header, and all `SMD1` frames (`INFO`, `BAR0_RD`, `TOC_INFO`, `POWER_OFF`).

---

## 2. 2 MiB `S2MPU_HSI1` SBD SHMEM Cage Map (`silo_modem_ipc_sbd_layout`)

Base: `MODEM_DMA_BASE = 0x84200000`, Size: `2 MiB` (`[0x84200000, 0x84400000)`):

| `regionId` | Region | Phys Addr | Size | Purpose |
|---:|---|---:|---:|---|
| `0` | `CTRL_RGN` | `0x84200000` | 1 KiB | AP/CP control & `SHM_BOOT_MAGIC`/`SHM_IPC_MAGIC` |
| `1` | `CMD_RGN` | `0x84200400` | 1 KiB | `CMD_INIT_START (0x1)` / `CMD_PIF_INIT_DONE (0xD)` |
| `2` | `DESC_RGN` | `0x84200800` | `0x70C` B | `struct sbd_global_desc` (`version`, `num_channels`, `rb_ch[32][2]`, `rb_desc[32][2]`) |
| `3` | `RPWP_ARRAY` | `0x84200F0C` | 256 B | `ul_rp/ul_wp/dl_rp/dl_wp` (`u16` arrays) |
| `4` | `FMT0_UL_BUFF` | `0x84210000` | 64 KiB | 32 × 2 KiB UL `EXYNOS_CH_ID_FMT_0 (245)` IPC buffers |
| `5` | `FMT0_DL_BUFF` | `0x84220000` | 64 KiB | 32 × 2 KiB DL `EXYNOS_CH_ID_FMT_0 (245)` IPC buffers |
| `6` | `BOOT_UL_BUFF` | `0x84230000` | 64 KiB | 16 × 4 KiB UL `EXYNOS_CH_ID_BOOT (241)` buffers |
| `7` | `BOOT_DL_BUFF` | `0x84240000` | 64 KiB | 16 × 4 KiB DL `EXYNOS_CH_ID_BOOT (241)` buffers |
| `8` | `STAGE1_IMG_BUF` | `0x84280000` | 512 KiB | Stage 1 PBL/BL1 image staging for `img_addr_lo/hi` |
| `9` | `MSI_SHADOW_BUF` | `0x84300000` | 4 KiB | `struct msi_reg_type` shadow (`end = 0x84301000 < 0x84400000`) |

---

## 3. `SMD1` (`0x4D 0x44`, `"MD"`) USB-C Framing & `'M'` vs `"MD..."` Disambiguation

8-byte little-endian header (max 512 B, identical structure to `SNT1`/`SWF1`):
`[0]=0x4D 'M' | [1]=0x44 'D' | [2]=cmdType | [3]=seq | [4..5]=payloadLen LE | [6..7]=crc16 LE`

| Req `cmdType` | Payload | Reply `cmdType` | Reply Payload |
|---|---|---|---|
| `1` `MD_CMD_INFO` | 0 B | `0x81` `MD_ACK_INFO` | 56 B (`spmiSim8\|pcie8\|bar0_8\|bar2_8\|bootErr8\|s2mpu8\|tocSummary8`) |
| `2` `MD_CMD_BAR0_RD` | 4 B (`regOff u32`) | `0x82` `MD_ACK_BAR0_RD` | 8 B (`regOff4\|val4`) |
| `3` `MD_CMD_TOC_INFO` | 0 B | `0x83` `MD_ACK_TOC_INFO` | `4 + N*24 B` (`tocCount u16\|valid u16\|{tag,bOff,mOff,size,crc,0}[]`) |
| `4` `MD_CMD_POWER_OFF` | 0 B | `0x84` `MD_ACK_POWER_OFF` | 8 B (`status4\|s2mpuLock4`) |

---

## 4. Drop-In Integration Guide for `@integrator`

### A. `build_pixel.sh` (3 lines)
```bash
"$LEAN_UNIFIED" -c build/SiloModemIpc.c drivers/modem/SiloModemIpc.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloModemIpc.o build/SiloModemIpc.c
# Add build/SiloModemIpc.o to the $LD link command!
```

### B. `pixel_main.c` — Extern Prototypes (All 16 Exports, 0 New C Externs!)
```c
extern uint64_t silo_modem_ipc_decode_boot_stage(uint32_t raw);
extern uint64_t silo_modem_ipc_sbd_layout(uint64_t shmemBase, uint32_t regionId);
extern uint64_t silo_modem_ipc_build_sbd_rb_desc(uint32_t chId, uint32_t dir, uint32_t linkId,
                                                 uint32_t slots, uint32_t buffSize);
extern uint64_t silo_modem_ipc_build_boot_stage1_hdr(uint64_t imgPhys, uint32_t imgSize, uint32_t bootCmd);
extern uint64_t silo_modem_ipc_build_sit_req(uint32_t msgId, uint32_t token);
extern uint64_t silo_modem_ipc_build_sipc5_hdr(uint32_t chId, uint32_t frameLen);
extern uint64_t silo_modem_ipc_parse_sit_resp(uint32_t rxLen);
extern uint64_t silo_modem_smd1_build_hdr(uint32_t cmdType, uint32_t seq, uint32_t payloadLen, uint32_t crc16);
extern uint64_t silo_modem_smd1_parse_hdr(uint64_t hdrWord);
extern uint64_t silo_modem_smd1_validate_rx(uint32_t frameLen);
extern uint32_t silo_modem_smd1_rx_arg0(uint32_t frameLen);
extern uint64_t silo_modem_smd1_build_info_ack(uint32_t seq, uint64_t spmiSim, uint64_t pcieWord,
                                               uint64_t bar0Word, uint64_t bar2Word,
                                               uint64_t bootErrWord, uint64_t s2mpuWord,
                                               uint64_t tocSummary);
extern uint64_t silo_modem_smd1_build_ack8(uint32_t ackType, uint32_t seq, uint32_t w0, uint32_t w1);
extern uint64_t silo_modem_smd1_toc_ack_begin(uint32_t tocCount, uint32_t validFlags);
extern uint64_t silo_modem_smd1_toc_ack_push(uint32_t slotIdx, uint32_t tag, uint32_t bOff,
                                             uint32_t mOff, uint32_t size, uint32_t crc);
extern uint64_t silo_modem_smd1_toc_ack_finish(uint32_t seq, uint32_t numEntries);
```

### C. Zero-Latency `'M'` vs `"MD..."` USB Dispatch Pattern (Matches `'W'` vs `"WF..."`!)
```c
    } else if (b == 'M') {
        uint64_t next_rx = silo_usb_rx_byte();
        if ((next_rx & 0x100ULL) && ((next_rx & 0xFFULL) == 0x44ULL)) { /* 'D' -> SMD1! */
            g_net_rx_buf[0] = 0x4Du;
            g_net_rx_buf[1] = 0x44u;
            g_smd_rx_pos  = 2u;
            g_smd_rx_need = 8u;
        } else {
            modem_wake_and_probe(); /* 1-byte 'M' -> existing Exynos 5400 wake! */
        }
    }
```

---

## 5. Mac CLI Usage (`drivers/modem/modem_ctl.py`)

```bash
# Offline unit tests (6/6, no Pixel attached):
python3 drivers/modem/modem_ctl.py --self-test

# Wake Exynos 5400 PCIe0 + inspect SPMI/SIM/PCIe0/BAR/boot_stage/S2MPU/TOC live over USB-C:
python3 drivers/modem/modem_ctl.py --info --wake

# Dump parsed modem_a Samsung TOC sections (BOOT, MAIN, VSS, NV, ...):
python3 drivers/modem/modem_ctl.py --toc

# Peek live Exynos 5400 BAR0 boot_stage (+0x10) or dump first 17 msi_reg_type registers:
python3 drivers/modem/modem_ctl.py --bar0-read 0x10
python3 drivers/modem/modem_ctl.py --dump-bar0 17

# Cleanly power off Exynos 5400 & lock S2MPU_HSI1 DENY ALL:
python3 drivers/modem/modem_ctl.py --power-off
```
