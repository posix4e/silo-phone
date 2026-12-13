# Tensor G4 `ISPFE` Camera DMA Analysis & Live Bring-Up Guide (`IMX858 -> CSIS6 -> LOCH6 -> 0x84600000`)

**Files owned by Track CAM-DMA:**
- `drivers/camera/crack_loch6_dma.py`
- `drivers/camera/CAMERA_DMA_NOTES.md`

---

## 1. End-to-End Pipeline Audit (`IMX858 -> CSIS6 -> CSIS_CORE -> LOCH6 -> SYSMMU -> S2MPU -> DRAM`)

| Stage | Physical Base | Current Live Silicon State | Root-Cause Finding / Action |
|---|---|---|---|
| **1. Front Sensor (`IMX858`)** | HSI2C `0x1A` | **WORKING:** 3-trio C-PHY `393 Msps`, `640×480` (`0x034C=0x0280`, `0x034E=0x01E0`), `RAW10` (`DT=0x2B`), `--colorbar` & live modes | Verified (`SiloCameraSensor.lean:180-191`) |
| **2. `CSIS6` Link (`CSIS v8.1`)** | `0x1C0A0000` | **WORKING:** 0 CRC/ECC/SOT errors (`INT0=0x0000`, `FSFE=0x0101`, `FCNT=4` in 80 ms) | Currently `ISP_CONFIG_CH0 (+0x40) = 0x000000AC` (`1-PPC`, `POTF_ONLY=0`) and `CSIS_CMN_CTRL (+0x04)` `INTERLEAVE_MODE [11:10] = 0`. **Stage 3A** sweeps `POTF_ONLY` (bit 1), `PIXEL_MODE [13:12] = 0/1/2/3`, `PARALLEL` (bit 11), and `INTERLEAVE_MODE = 3 (DT_AND_VC)`. |
| **3. `SYSREG_ISPFE`** | `0x1C020000` | Only `0x1C020500` (`SYSREG_CSIS_RESET`) touched so far | **Phase 1** dumps all non-zero registers in `0x1C020000..0x1C0207FC` to check for any CSIS-to-CSIS_CORE OTF/mux/QCH glue bits. |
| **4. `CSIS_CORE` Common & EBUF** | `0x1C320000` | **UNCONFIGURED (reset state):** only IRQ enables/masks (`+0x8C..94`, `+0x110..11C`) written | Live `#206`/`#208` dumps reveal exact **28-LOCH** architecture (`7 IMG + 7 PD + 14 VC`, `+ 2 RDMA = 30 bits = 0x3FFFFFFF` at `+0x90/+0x94`): **`+0x0128 = 0x0FFFFFFF`** (28-bit LOCH mask!), **`+0x013C..+0x0218`** = **56 uninit words (`28 × 2` words per LOCH)**, `+0x0100` right before EBUF sizes `+0x104/+0x108 = 0x800`. |
| **5. `LOCH6` (`IMG` Channel 6)** | `0x1C321C00` | **UNCONFIGURED (reset state):** `WDMA_CSR_CHECK` (`+0x150..+0x158`) clamped to `[0x84600000, 0x849FFFE0]` & 32-entry PA ring (`+0x1C0..+0x2BC`) filled with `0x84600000`, **but ZERO enable, `LINK_ID=6` mux, `VC`/`DT` filter, resolution, stride, or shadow-update bits written!** | **PRIMARY ROOT CAUSE of `NZ=0`!** `LOCH6 IMG_PROC (+0x24)` (`SOF`/`EOF`) fires *before* any DRAM transaction — so `LOCH6` is not yet enabled or bound to `CSIS6` (`LINK 6`). **Phase 2** fingerprints writable bitmasks across `+0x005C..+0x014C` & `+0x0180..+0x01BC` (with `CSI_EN=0` and cage clamped) to identify exact `LINK_ID` (`0xF`), `VC` (`0x1F`), `DT` (`0x3F`), `16B/32B` stride, `14b` dims, and `1b` enables! |
| **6. `SYSMMU_S0/S1/S2_ISPFE`** | `0x1C110000`, `0x1C150000`, `0x1C190000` | Verified from `zuma-sysmmu.dtsi:475-560` & `samsung-iommu-v9.h:24-47`: `REG_MMU_CTRL (+0x0000)` & `REG_MMU_CTRL_VM (+0x8000)` reset to `0` (**Stage-1 BYPASS**, passing PAs straight to `S2MPU_ISPFE`). | **Note:** `0x1C11/15/190000` are **not** currently in `pixel_main.c` `mmio_window_allowed()` (and `isSafeIspfeWriteAddr` refuses `0x1C104000..0x1C2FFFFC`). Once `LOCH6 SOF/EOF/DMA_DONE` fires, if `0x84600000` stays `0` AND `S2MPU` shows 0 faults, add read-only `0x1C110000/150000/190000` windows to verify `MMU_CTRL_VM == 0`. |
| **7. `S2MPU_S0/S1/S2_ISPFE`** | `0x1C140000`, `0x1C180000`, `0x1C1C0000` | **ARMED** by `SiloCameraCsis.lean` for `[0x84600000, 0x84A00000)` (4 MiB) | `Phase 1` & `Phase 3` continuously read `FAULT_STATUS (+0x2000)` on all 3 S2MPUs. |

---

## 2. Decoded Reset Fingerprint Map (`CSIS_CORE` & `LOCH0/6` from `#206` / `#208`)

### `CSIS_CORE` (`0x1C320000..0x1C3203FC`)
- `+0x0000 = 0x00000000`: Candidate global enable / soft reset
- `+0x0004 = 0xFFFFFFFF`, `+0x0034 = 0xFFFFFFFF`, `+0x0038 = 0xFFFFFFFF`: 32-bit default masks / clock enables
- `+0x008C / +0x0090 / +0x0094`: Verified `CSIS_CORE_CMN_CTL` `INT_SRC` / `INT_EN (0x3FFFFFFF)` / `INT_MSK (0x3FFFFFFF)` (`LOCH0..27 + RDMA0..1`)
- `+0x0100 = 0x00000000`: Candidate `EBUF_CTL` enable (sits directly before `+0x0104 = 0x800`, `+0x0108 = 0x800`)
- `+0x0110 / +0x0114 / +0x0118 / +0x011C`: Verified `EBUF_CTL` `INT_SRC` / `OVF` / `EN (1)` / `MSK (1)`
- `+0x0124 = 0x00075800`, **`+0x0128 = 0x0FFFFFFF`** (exact **28 bits** = `LOCH0..27`!)
- **`+0x013C .. +0x0218`**: **56 uninitialized SRAM words = `28 × 2` words** (one 2-word entry per `LOCH0..27`!)

### `LOCH0` (`0x1C320400`) & `LOCH6` (`0x1C321C00`)
- `+0x0004..+0x0058`: Verified `IMG_ABORT`, `IMG_PROC` (`SOF/EOF/EOL/SDW/DMA_DONE/FRAME_DONE`), `IMG_ERR` (14 bits incl. `SENSOR_RESOL_MISMATCH` bit 2 & `WDMA_CSR_CHECK_FAIL` bit 12), `IMG_MUTE`
- **`+0x005C..+0x0070`**: 6 zero-reset control/routing/enable CSRs (candidate `ENABLE`, `LINK_ID`, `VC`, `DT`, `SHADOW`)
- `+0x0074 = 0x80008000`: Packed `16×16`-bit default max resolution / crop (`32768 × 32768`)
- **`+0x0078..+0x00C4`**: 20 zero-reset format/resolution/stride/crop CSRs
- `+0x00C8 = 0x101`, `+0x00CC = 0x10101`, `+0x00D0 = 0x10001`, `+0x00D4 = 1`, `+0x00D8 = 1`: 1:1 scaling/skip defaults
- **`+0x00DC..+0x014C`**: WDMA config, stride, ring depth (`+0x0100 = 1`), ring write pointer / shadow
- `+0x0150..+0x0158`: Verified `WDMA_CSR_CHECK` (`MIN_LO`, `MAX_LO = 0xFFFFFFE0`, `MAX_HI = 1`)
- `+0x0160..+0x017C`: AXI/FIFO watermarks (`0x40/0x20`)
- `+0x01C0..+0x02BC`: 32-entry 64-bit WDMA frame PA ring (`+0x1C0..+0x23C` LO, `+0x240..+0x2BC` HI)
- `+0x02C0..+0x02C8`: Secondary `SQ_WDMA_CSR_CHECK` (`MIN_LO`, `MAX_LO = 0xFFFFFFE0`, `MAX_HI = 1`)

---

## 3. Live Runbook for `@integrator` (Zero Firmware Rebuild Required!)

`drivers/camera/crack_loch6_dma.py` uses existing `SCM1` `CM_CMD_CSIS_RD`/`CM_CMD_CSIS_WR`/`CM_CMD_DUMP_FRAME` (backed by `el2_probe_read32`/`el2_probe_write32` — 100% fault-immune) and enforces `WDMA_CSR_CHECK = [0x84600000, 0x849FFFE0]` before every write:

```bash
# 1. Offline verification (no Pixel attached):
python3 drivers/camera/crack_loch6_dma.py --self-test

# 2. Run ALL 4 phases live on Pixel 9 Pro XL (dump + bitmask map + guided DMA probe + rear S5KGNK scan):
python3 drivers/camera/crack_loch6_dma.py --phase all --save-png /tmp/loch6_capture.png

# Or run individual phases cleanly:
python3 drivers/camera/crack_loch6_dma.py --phase dump
python3 drivers/camera/crack_loch6_dma.py --phase bitmask
python3 drivers/camera/crack_loch6_dma.py --phase probe-dma --save-png /tmp/loch6_capture.png
python3 drivers/camera/crack_loch6_dma.py --phase probe-dma --live --save-png /tmp/loch6_live.png
python3 drivers/camera/crack_loch6_dma.py --phase rear-probe
```

**What to look for in the live output:**
1. **Phase 2 (`bitmask`)** prints the exact writable bitmask of every register in `CSIS_CORE` (`+0x0004..+0x0138`) and `LOCH6` (`+0x005C..+0x014C`, `+0x0180..+0x01BC`). Even if Phase 3 doesn't unlock pixels immediately on the first try, the Phase 2 bitmask table immediately reveals the exact offsets of `LINK_ID` (`0xF`), `VC` (`0x1F`), `DT` (`0x3F`), `WIDTH`/`HEIGHT`, `STRIDE`, and `ENABLE` so we can encode them verbatim into `SiloCameraCsis.lean`!
2. **Phase 3 (`probe-dma`)** watches `LOCH6 IMG_PROC (+0x24)` (`SOF`/`EOF`/`DMA_DONE`/`FRAME_DONE`), `LOCH6 IMG_ERR (+0x38)` (`RESOL_MISMATCH` / `WDMA_CSR_CHK_FAIL` also prove pixels reached `LOCH6`!), `S2MPU FAULT_STATUS`, and `0x84600000` non-zero bytes after every single step.

---

## 4. Plan B — UFS `vendor_a` Forensics Option (`SiloExt4.lean`)

If live Phase 2 bitmask probing leaves any `CSIS_CORE`/`LOCH6` register encoding ambiguous (e.g., packed bitfields inside a single 32-bit RW register), Pixel 9 Pro XL's uncompressed `ext4` `vendor_a` partition (LBA `0xe85e6`, already readable 100% read-only via `drivers/io/SiloExt4.lean` tags `15="camera"`, `16="lib64"`, `24="hw"` + `silo_ext4_dir_entry_at` + `silo_ext4_find_bytes4`) stores Google's Lyric / ISPFE camera HAL libraries:
- `/vendor/lib64/liblyric*.so` / `/vendor/lib64/camera/*.so` / `/vendor/lib64/hw/camera.*.so`
- `/vendor/apex/com.google.pixel.camera*` (contains `liblyric_hwl.so` / ISPFE register sequence tables referencing `0x20400` / `0x21C00`!)

Using `silo_ext4_find_bytes4(0x1000ULL, 0x00020400u, 0u)` or `0x00021C00u` on those read-only `vendor_a` binaries can directly locate the exact register offset table if ever needed.

---

## 6. `crack-v2` Live Silicon Oracle Results (`#259` & `#263`) & Exact DMA Boundary

Both live runs (`--phase all` and `--phase crack-v2` on Pixel 9 Pro XL `18d1:5110`, zero faults/reboots, post-run USB `'h'` alive) recorded the exact Tensor G4 `BLK_ISPFE` hardware state:

### 6.1 Live Silicon Oracle Readings
- **Front Sensor -> `CSIS6` (`0x1C0A0000`, `VERSION=0x08010000`)**:
  - `IMX858` 3-trio C-PHY (`393 Msps`, `640×480 RAW10 DT=0x2B`) locks cleanly with **zero CRC/ECC/SOT errors**: `CMN_CTRL=0x00202201`, `INT_SRC0=0x0000`, `FSFE=0x0101`, `FRM_CNT_CH0` counting steadily (`fcnt=96..140, i0=0x0`).
  - **All 7 `CSIS6` virtual channels** (`+0x0040..+0x00A4`): `CH0 (+0x40=0x000000ac, +0x44=0x01e00280)`, `CH1..CH6 (+0x50..+0xA0 = 0x000100fc .. 0x000600fc, +0x54..+0xA4 = 0x80008000)`.
  - **Important**: Do NOT OR `0xC00` into `CSIS6 CMN_CTRL` (introduces `INT0=0x8`); keep clean `0x00202201` (`INT0=0x0000`).
- **`SYSMMU_S0/S1/S2_ISPFE` (`0x1C110000`, `0x1C150000`, `0x1C190000`)**:
  - ALL THREE read `CTRL = 0x00000000`, `CTRL_VM = 0x00000024` -> **Stage-1 BYPASS confirmed on live silicon!**
- **`S2MPU_S0/S1/S2_ISPFE` (`0x1C140000`, `0x1C180000`, `0x1C1C0000`)**:
  - ALL THREE read `VER = 0x90000000`, `CTX_VID = 0xfedcba98`, `FLT = 0x00000000` (zero Stage-2 faults).
- **`SYSREG_ISPFE` (`0x1C020000..0x1C0207FC`)**:
  - Exactly **7 non-zero words** (492 unmapped faults safely caught by `el2_probe_read32`): `+0x0004=0xffffffff`, `+0x0260=0xffffffff`, `+0x0264=0x0000ffff`, `+0x0314=0x00004444`, `+0x0318=0x00000011`, `+0x031c=0x00000030`, `+0x0500=0x000001ff`.
- **`ISPFE_TOP` (`0x1C300000..0x1C3001FC`)**: **0 writable registers**.

### 6.2 Live-Decoded `CSIS_CORE` (`0x1C320000`) & `LOCH6` (`0x1C321C00`) Registers
- **`CSIS_CORE` (`0x1C320000`)**:
  - **`+0x0098` (`rw_mask=0x3fffffff`) = `CMN_INT_FORCE`**: writing `0x40` reads back `0x40` and immediately raises `CSIS_CORE_CMN_INT_SRC = 0x40` (bit 6 = `LOCH6`).
  - **`+0x009C` / `+0x00A0` / `+0x00A4` / `+0x00A8` / `+0x00B0` (`28-bit LOCH0..27 = 0x0fffffff`)**: LOCH control / W1S / IDLE status cluster — live oracle showed `+0x00A4` tracks `LOCH` status (`0x00000041` for `LOCH0+LOCH6`; writing `+0x009C <- 0x40` flipped `+0x00A4` from `0x41 -> 0x40`, `+0x00A0 <- 0x40` read back sticky `0x41`, `+0x00B0 <- 0x40` read back `0x0fffffff`).
  - `+0x0100` (`0x1`, EBUF enable), `+0x0104/+0x0108` (`0x0007f800`, 2 KiB-aligned EBUF SRAM offsets inside `+0x0124=0x00075800` = 470 KiB SRAM), **`+0x010C`** (`0x0f`, 4-bit link ID), **`+0x0120`** (`0x1`, **fired `EBUF_INT_SRC = 0x1` live!**), **`+0x0128`** (`0x0fffffff`, 28-bit LOCH mask).
  - **`+0x013C..+0x0218`**: **56-word (`28 × 2`) uninitialized SRAM table (`L00_W0..L27_W1`, all `rw_mask=0xffffffff`)**; `+0x021C..+0x023C` are `RO/WO 0`.
- **`LOCH6` (`0x1C321C00`)**:
  - **`+0x005C` (`rw_mask=0x3`) = `IMG_MUTE_CTRL` (live-verified!)**: writing `1` (`MUTE`) fires `LOCH6 IMG_MUTE = 0x1` and `CORE_CMN_INT_SRC = 0x40` (bit 6 = `LOCH6`); writing `2` (`UNMUTE`) fires `LOCH6 IMG_MUTE = 0x2` and `CORE_CMN_INT_SRC = 0x40`!
  - `+0x0060..+0x0070` (`0xffff`), `+0x0074` (`0xffffffff`, reset `0x80008000`), `+0x0080/+0x0088` (`0x0f`, 4-bit link ID candidates), `+0x008C` (`0x0f11ff10`, packed routing/DT), `+0x00D4/+0x00D8/+0x0100/+0x0144/+0x0180` (`0x1`), `+0x0110` (`0xffffffe0`) + `+0x0114` (`0x0f`) (36-bit 32B-aligned PA), `+0x0140` (`0xffff`), `+0x0148` (`0xfffffffe`).

### 6.3 Exact DMA Boundary
- **Proven live on silicon**: `IMX858 -> CSIS6` 3-trio C-PHY locks cleanly with zero CRC errors (`fcnt=96..140, i0=0x0, FSFE=0x0101`), `SYSMMU_ISPFE` is in Stage-1 bypass (`CTRL=0, CTRL_VM=0x24`), `S2MPU_ISPFE` is armed with zero faults (`FLT=0`), and both `CSIS_CORE` (`EBUF_INT_SRC=0x1`, `CMN_INT_SRC=0x40`) and `LOCH6` (`IMG_MUTE=0x1/0x2`) IRQs fire live.
- **Exact DMA boundary**: Even with `CSIS_CORE` EBUF, `LOCH6` PA/stride/enables, and `1PPC_OTF`/`4PPC_POTF` stacked, `LOCH6` remained at `proc=0, err=0, DMA_NZ=0` at `0x84600000`. Unlocking `LOCH6` pixel DMA into `0x84600000` requires Google's unpublished `ISPFE`/`liblyric` channel-routing and pixel-DMA sequence.

### 6.4 Runbook & Verification Summary
```bash
# Offline unit + mock-silicon check:
python3 drivers/camera/crack_loch6_dma.py --self-test

# Zero-reboot live silicon run:
python3 drivers/camera/crack_loch6_dma.py --phase crack-v2 --save-png live_pixel9_camera.png
```
- `python3 drivers/camera/crack_loch6_dma.py --self-test`: **4/4 PASS** (safety guards matching `SiloCameraCsis.lean:isSafeIspfeWriteAddr`, bitmask classifier, mock Phase 2+3 DMA unlock, and mock Phase 5 `--phase crack-v2` oracle + stacked sweep).
