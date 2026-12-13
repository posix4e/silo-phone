#!/usr/bin/env python3
"""Safe, Fault-Immune Tensor G4 ISPFE `CSIS6 -> CSIS_CORE -> LOCH6 -> 0x84600000` DMA Prober.

Reuses `cam_ctl.py`'s `SiloUsbCamLink` (`SCM1` over USB-C 18d1:5110) and `el2_probe_read32`/
`el2_probe_write32` (returns 0xDEADFA17 cleanly on any unmapped bus access — zero crash risk).

Safety invariants:
  - ONLY writes inside verified `isSafeIspfeWriteAddr` ranges:
      `SYSREG_ISPFE` (`0x1C020000..0x1C02FFFC`), `CSIS0..11/DCPHY` (`0x1C040000..0x1C103FFC`),
      `ISPFE/CSIS_CORE/LOCH/FC/LMP/PDMA` (`0x1C300000..0x1C395FFC`).
  - NEVER writes `CMU_ISPFE`/`D_TZPC` (`0x1C000000..0x1C01FFFC`) or `S2MPU_ISPFE` (`0x1C14..0x1C1F`).
  - ALWAYS clamps `LOCH0`/`LOCH6` `WDMA_CSR_CHECK` (`+0x150..+0x158`, `+0x2C0..+0x2C8`) to
    `[0x84600000, 0x849FFFE0]` and fills all 32 ring entries (`+0x1C0..+0x2BC`) with `0x84600000`
    before any write to `CSIS_CORE` or `LOCH`!

Usage:
  python3 drivers/camera/crack_loch6_dma.py --self-test
  python3 drivers/camera/crack_loch6_dma.py --phase dump
  python3 drivers/camera/crack_loch6_dma.py --phase bitmask
  python3 drivers/camera/crack_loch6_dma.py --phase probe-dma [--live] [--save-png /tmp/loch6.png]
  python3 drivers/camera/crack_loch6_dma.py --phase rear-probe
  python3 drivers/camera/crack_loch6_dma.py --phase all [--save-png /tmp/loch6.png]
  python3 drivers/camera/crack_loch6_dma.py --phase crack-v2 [--live] [--save-png /tmp/loch6.png]
"""
import argparse
import os
import struct
import sys
import time

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if SCRIPT_DIR not in sys.path:
    sys.path.insert(0, SCRIPT_DIR)

import cam_ctl as cc

# Verified Tensor G4 (`zumapro` / `komodo`) BLK_ISPFE physical addresses
SYSREG_ISPFE_BASE = 0x1C020000
CSIS0_BASE = 0x1C040000
CSIS6_BASE = 0x1C0A0000

SYSMMU_ISPFE_BASES = (0x1C110000, 0x1C150000, 0x1C190000)
S2MPU_ISPFE_BASES = (0x1C140000, 0x1C180000, 0x1C1C0000)

ISPFE_TOP_BASE = 0x1C300000
CSIS_CORE_BASE = 0x1C320000
LOCH0_BASE = 0x1C320400
LOCH6_BASE = 0x1C321C00
PDMA_BASE = 0x1C390000
ISPFE_REG_END = 0x1C395FFC

# CSIS_LINK register offsets (`is-hw-csi-v8_0.h`)
CSIS_REG_VERSION = 0x0000
CSIS_REG_CMN_CTRL = 0x0004
CSIS_REG_CLK_CTRL = 0x0008
CSIS_REG_UPD_SDW = 0x000C
CSIS_REG_INT_MSK0 = 0x0010
CSIS_REG_INT_SRC0 = 0x0014
CSIS_REG_INT_MSK1 = 0x0018
CSIS_REG_INT_SRC1 = 0x001C
CSIS_REG_FS_INT_SRC = 0x0024
CSIS_REG_FE_INT_SRC = 0x002C
CSIS_REG_ISP_CFG_CH0 = 0x0040
CSIS_REG_ISP_RESOL_CH0 = 0x0044
CSIS_REG_ISP_SYNC_CH0 = 0x0048
CSIS_REG_FRM_CNT_CH0 = 0x0500
CSIS_REG_PHY_STATUS = 0x0700
CSIS_REG_PHY_CMN_CTRL = 0x0704

# CSIS_CORE & LOCH verified offsets (`zuma-isp-event-info.dtsi` + #206/#208 live dumps)
CORE_CMN_INT_SRC = 0x008C
CORE_CMN_INT_EN = 0x0090
CORE_CMN_INT_MSK = 0x0094
CORE_EBUF_INT_SRC = 0x0110
CORE_EBUF_INT_OVF = 0x0114
CORE_EBUF_INT_EN = 0x0118
CORE_EBUF_INT_MSK = 0x011C

LOCH_ABORT_SRC = 0x0004
LOCH_PROC_SRC = 0x0024
LOCH_PROC_EN = 0x002C
LOCH_PROC_MSK = 0x0030
LOCH_ERR_SRC = 0x0038
LOCH_ERR_EN = 0x0040
LOCH_ERR_MSK = 0x0044
LOCH_MUTE_SRC = 0x004C
LOCH_WDMA_CSR_MIN_LO = 0x0150
LOCH_WDMA_CSR_MAX_LO = 0x0154
LOCH_WDMA_CSR_MAX_HI = 0x0158
LOCH_WDMA_RING_LO = 0x01C0
LOCH_WDMA_RING_HI = 0x0240
LOCH_SQ_CSR_MIN_LO = 0x02C0
LOCH_SQ_CSR_MAX_LO = 0x02C4
LOCH_SQ_CSR_MAX_HI = 0x02C8

# Dedicated Camera 4 MiB DMA cage (disjoint from EL2, Wi-Fi, 5G Modem, OLED FB)
CAM_DMA_BASE = 0x84600000
CAM_DMA_SIZE = 0x00400000
CAM_DMA_MAX_LO = (CAM_DMA_BASE + CAM_DMA_SIZE - 32) & 0xFFFFFFE0  # 0x849FFFE0

EL2_FAULT_MAGIC = 0xDEADFA17

LOCH_PROC_BITS = (
    (0, "SOF"),
    (1, "EOF"),
    (2, "EOL"),
    (3, "SDW_UPD"),
    (4, "DMA_DONE"),
    (5, "FRAME_DONE"),
)

LOCH_ERR_BITS = (
    (0, "LOST_VSYNC"),
    (1, "SHORT_VB"),
    (2, "RESOL_MISMATCH"),
    (3, "EBUF_OVF"),
    (4, "LATE_CFG"),
    (5, "WDMA_ERR"),
    (6, "SQ_WDMA_ERR"),
    (7, "SBWC_ERR"),
    (8, "SBWC_ALC"),
    (9, "SBWC_ZP"),
    (10, "STREAM_ERR"),
    (11, "CTX_CTL_EN"),
    (12, "WDMA_CSR_CHK_FAIL"),
    (13, "SHORT_VB_FATAL"),
)


# ============================================================================
# Safety Guards & Register Bitmask Classification
# ============================================================================

def is_safe_ispfe_write_addr(addr: int) -> bool:
    """Mirrors `SiloCameraCsis.lean:isSafeIspfeWriteAddr` verbatim."""
    if (addr & 3) != 0:
        return False
    in_sysreg = 0x1C020000 <= addr <= 0x1C02FFFC
    in_csis = 0x1C040000 <= addr <= 0x1C103FFC
    in_ispfe = 0x1C300000 <= addr <= ISPFE_REG_END
    return in_sysreg or in_csis or in_ispfe


def classify_bitmask(mask: int, orig: int = 0) -> str:
    """Classify a register's writable bitmask into candidate hardware semantics."""
    m = mask & 0xFFFFFFFF
    if m == 0:
        return "RO_OR_WO_STROBE"
    if m == 0x00000001:
        return "1b_EN"
    if m in (0x00000003, 0x00000007):
        return f"{m.bit_length()}b_MODE"
    if m == 0x0000000F:
        return "4b_LINK_ID"
    if m == 0x0000001F:
        return "5b_VC_OR_RING"
    if m == 0x0000003F:
        return "6b_MIPI_DT"
    if m in (0x0000007F, 0x000000FF):
        return f"{m.bit_length()}b_BYTE"
    if m in (0x00001FFF, 0x00003FFF, 0x00007FFF, 0x0000FFFF):
        return f"{m.bit_length()}b_DIM_OR_CNT"
    if m in (0x1FFF1FFF, 0x3FFF3FFF, 0x7FFF7FFF, 0xFFFFFFFF) and (orig == 0x80008000 or m != 0xFFFFFFFF):
        return "16b_WH_PAIR"
    if (m & 0x1F) == 0 and m != 0:
        return "32B_ALIGNED_STRIDE_OR_PA"
    if (m & 0x0F) == 0 and m != 0:
        return "16B_ALIGNED_STRIDE"
    if m == 0x0FFFFFFF:
        return "28b_LOCH_MASK"
    if m == 0x3FFFFFFF:
        return "30b_CORE_MASK"
    if m == 0xFFFFFFFF:
        return "32b_RW"
    return f"MASK_0x{m:08x}"


def decode_bits(val: int, table: tuple) -> str:
    hits = [name for bit, name in table if (val >> bit) & 1]
    return "|".join(hits) if hits else "NONE"


# ============================================================================
# Safe SCM1 Register & DMA Client Wrapper
# ============================================================================

class IspfeProber:
    def __init__(self, link):
        self.link = link
        self.seq = 0x20

    def _next_seq(self) -> int:
        s = self.seq
        self.seq = (self.seq + 1) & 0xFF
        return s

    def rd(self, addr: int) -> int:
        rcmd, _, rpay, _ = self.link.exchange_scm1(
            cc.CM_CMD_CSIS_RD, self._next_seq(), struct.pack("<I", addr & 0xFFFFFFFF), timeout_s=3.0
        )
        if rcmd != cc.CM_ACK_CSIS_RD or len(rpay) != 8:
            raise RuntimeError(f"Bad CM_ACK_CSIS_RD at 0x{addr:08x}: cmd=0x{rcmd:02x}")
        _, val = struct.unpack("<II", rpay)
        return val

    def wr(self, addr: int, val: int) -> tuple:
        if not is_safe_ispfe_write_addr(addr):
            raise ValueError(f"REFUSED unsafe write address 0x{addr:08x}")
        rcmd, _, rpay, _ = self.link.exchange_scm1(
            cc.CM_CMD_CSIS_WR,
            self._next_seq(),
            struct.pack("<II", addr & 0xFFFFFFFF, val & 0xFFFFFFFF),
            timeout_s=3.0,
        )
        if rcmd != cc.CM_ACK_CSIS_WR or len(rpay) != 8:
            raise RuntimeError(f"Bad CM_ACK_CSIS_WR at 0x{addr:08x}: cmd=0x{rcmd:02x}")
        ok, rb = struct.unpack("<II", rpay)
        return ok, rb

    def peek_dma_nonzero(self, sample_bytes: int = 480) -> tuple:
        clen = min(cc.SCM1_MAX_DUMP_CHUNK, sample_bytes)
        rcmd, _, rpay, _ = self.link.exchange_scm1(
            cc.CM_CMD_DUMP_FRAME, self._next_seq(), struct.pack("<IHH", 0, clen, 0), timeout_s=3.0
        )
        if rcmd != cc.CM_ACK_DUMP_FRAME or len(rpay) < 8:
            return 0, b""
        _, rlen, _ = struct.unpack_from("<IHH", rpay, 0)
        raw = rpay[8:8 + rlen]
        nz = sum(1 for b in raw if b != 0)
        return nz, raw[:16]

    def clamp_loch_cage(self, loch_base: int) -> None:
        """Clamp primary + secondary WDMA CSR check bounds to [0x84600000, 0x849FFFE0]
        and sanitize all 32 ring PA entries to 0x84600000."""
        self.wr(loch_base + LOCH_WDMA_CSR_MIN_LO, CAM_DMA_BASE)
        self.wr(loch_base + LOCH_WDMA_CSR_MAX_LO, CAM_DMA_MAX_LO)
        self.wr(loch_base + LOCH_WDMA_CSR_MAX_HI, 0)
        self.wr(loch_base + LOCH_SQ_CSR_MIN_LO, CAM_DMA_BASE)
        self.wr(loch_base + LOCH_SQ_CSR_MAX_LO, CAM_DMA_MAX_LO)
        self.wr(loch_base + LOCH_SQ_CSR_MAX_HI, 0)
        for i in range(32):
            self.wr(loch_base + LOCH_WDMA_RING_LO + i * 4, CAM_DMA_BASE)
            self.wr(loch_base + LOCH_WDMA_RING_HI + i * 4, 0)
        # Clear and unmask LOCH IRQs so any SOF/EOF/ERR event latches cleanly
        for src, en, msk, bits in (
            (LOCH_ABORT_SRC, 0x0C, 0x10, 0x7),
            (LOCH_PROC_SRC, LOCH_PROC_EN, LOCH_PROC_MSK, 0x3F),
            (LOCH_ERR_SRC, LOCH_ERR_EN, LOCH_ERR_MSK, 0x3FFF),
            (LOCH_MUTE_SRC, 0x54, 0x58, 0x3),
        ):
            self.wr(loch_base + src, 0xFFFFFFFF)
            self.wr(loch_base + en, bits)
            self.wr(loch_base + msk, bits)

    def clear_core_irqs(self) -> None:
        self.wr(CSIS_CORE_BASE + CORE_CMN_INT_SRC, 0xFFFFFFFF)
        self.wr(CSIS_CORE_BASE + CORE_CMN_INT_EN, 0x3FFFFFFF)
        self.wr(CSIS_CORE_BASE + CORE_CMN_INT_MSK, 0x3FFFFFFF)
        self.wr(CSIS_CORE_BASE + CORE_EBUF_INT_SRC, 0xFFFFFFFF)
        self.wr(CSIS_CORE_BASE + CORE_EBUF_INT_EN, 0x1)
        self.wr(CSIS_CORE_BASE + CORE_EBUF_INT_MSK, 0x1)

    def snapshot_status(self) -> dict:
        csis_fcnt = self.rd(CSIS6_BASE + CSIS_REG_FRM_CNT_CH0)
        csis_fs = self.rd(CSIS6_BASE + CSIS_REG_FS_INT_SRC)
        csis_fe = self.rd(CSIS6_BASE + CSIS_REG_FE_INT_SRC)
        csis_int0 = self.rd(CSIS6_BASE + CSIS_REG_INT_SRC0)
        core_cmn = self.rd(CSIS_CORE_BASE + CORE_CMN_INT_SRC)
        core_ebuf = self.rd(CSIS_CORE_BASE + CORE_EBUF_INT_SRC)
        l0_abort = self.rd(LOCH0_BASE + LOCH_ABORT_SRC)
        l0_proc = self.rd(LOCH0_BASE + LOCH_PROC_SRC)
        l0_err = self.rd(LOCH0_BASE + LOCH_ERR_SRC)
        l0_mute = self.rd(LOCH0_BASE + LOCH_MUTE_SRC)
        l6_abort = self.rd(LOCH6_BASE + LOCH_ABORT_SRC)
        l6_proc = self.rd(LOCH6_BASE + LOCH_PROC_SRC)
        l6_err = self.rd(LOCH6_BASE + LOCH_ERR_SRC)
        l6_mute = self.rd(LOCH6_BASE + LOCH_MUTE_SRC)
        core_idle = self.rd(CSIS_CORE_BASE + 0x00A4)
        s2_flts = [self.rd(b + 0x2000) for b in S2MPU_ISPFE_BASES]
        nz, head = self.peek_dma_nonzero(480)
        return {
            "csis_fcnt": csis_fcnt,
            "csis_fs": csis_fs,
            "csis_fe": csis_fe,
            "csis_int0": csis_int0,
            "core_cmn": core_cmn,
            "core_ebuf": core_ebuf,
            "core_idle": core_idle,
            "l0_abort": l0_abort,
            "l0_proc": l0_proc,
            "l0_err": l0_err,
            "l0_mute": l0_mute,
            "l6_abort": l6_abort,
            "l6_proc": l6_proc,
            "l6_err": l6_err,
            "l6_mute": l6_mute,
            "s2_flts": s2_flts,
            "dma_nz": nz,
            "dma_head": head,
        }

    def has_dma_event(self, st: dict) -> bool:
        return (
            st["dma_nz"] > 0
            or st["l6_proc"] != 0
            or st["l6_err"] != 0
            or st["l6_abort"] != 0
            or st["l6_mute"] != 0
            or st["l0_proc"] != 0
            or st["l0_err"] != 0
            or st["l0_abort"] != 0
            or st["l0_mute"] != 0
            or st["core_cmn"] != 0
            or st["core_ebuf"] != 0
            or ((st["core_idle"] >> 6) & 1) == 0
            or any(f not in (0, EL2_FAULT_MAGIC) for f in st["s2_flts"])
        )

    def format_status(self, st: dict) -> str:
        s2 = "/".join(f"0x{f:x}" for f in st["s2_flts"])
        return (
            f"CSIS6(fcnt={st['csis_fcnt']} fs=0x{st['csis_fs']:x} fe=0x{st['csis_fe']:x} i0=0x{st['csis_int0']:x}) "
            f"CORE(cmn=0x{st['core_cmn']:x} ebuf=0x{st['core_ebuf']:x} idle=0x{st['core_idle']:07x}) "
            f"LOCH6(ab=0x{st['l6_abort']:x} proc=0x{st['l6_proc']:x}[{decode_bits(st['l6_proc'], LOCH_PROC_BITS)}] "
            f"err=0x{st['l6_err']:x}[{decode_bits(st['l6_err'], LOCH_ERR_BITS)}] mute=0x{st['l6_mute']:x}) "
            f"LOCH0(ab=0x{st['l0_abort']:x} proc=0x{st['l0_proc']:x} err=0x{st['l0_err']:x} mute=0x{st['l0_mute']:x}) "
            f"S2FLT={s2} DMA_NZ={st['dma_nz']}"
        )


# ============================================================================
# Phase 1: Complete Non-Destructive Pipeline Dump
# ============================================================================

def phase_dump(prober: IspfeProber, live_sensor: bool = False) -> None:
    print("\n================ PHASE 1: FULL PIPELINE DUMP ================")
    cc.cmd_stream(prober.link, "front", colorbar=(not live_sensor), cphy=True, auto_phy=True, low_rate=True)

    print("\n--- CSIS6 (0x1C0A0000) key link registers ---")
    for name, off in (
        ("VERSION", CSIS_REG_VERSION),
        ("CMN_CTRL", CSIS_REG_CMN_CTRL),
        ("CLK_CTRL", CSIS_REG_CLK_CTRL),
        ("INT_MSK0", CSIS_REG_INT_MSK0),
        ("INT_SRC0", CSIS_REG_INT_SRC0),
        ("INT_SRC1", CSIS_REG_INT_SRC1),
        ("FS_INT_SRC", CSIS_REG_FS_INT_SRC),
        ("FE_INT_SRC", CSIS_REG_FE_INT_SRC),
        ("ISP_CFG_CH0", CSIS_REG_ISP_CFG_CH0),
        ("ISP_RESOL_CH0", CSIS_REG_ISP_RESOL_CH0),
        ("ISP_SYNC_CH0", CSIS_REG_ISP_SYNC_CH0),
        ("FRM_CNT_CH0", CSIS_REG_FRM_CNT_CH0),
        ("PHY_STATUS", CSIS_REG_PHY_STATUS),
        ("PHY_CMN_CTRL", CSIS_REG_PHY_CMN_CTRL),
    ):
        v = prober.rd(CSIS6_BASE + off)
        print(f"  CSIS6+0x{off:04x} ({name:<14}): 0x{v:08x}")

    print("\n--- SYSREG_ISPFE (0x1C020000..0x1C0207FC, nonzero non-fault) ---")
    nz_cnt, flt_cnt = 0, 0
    for off in range(0, 0x800, 4):
        v = prober.rd(SYSREG_ISPFE_BASE + off)
        if v == EL2_FAULT_MAGIC:
            flt_cnt += 1
        elif v != 0:
            print(f"  0x{SYSREG_ISPFE_BASE + off:08x} (+0x{off:04x}): 0x{v:08x}")
            nz_cnt += 1
    print(f"  SYSREG_ISPFE summary: {nz_cnt} nonzero, {flt_cnt} faults")

    print("\n--- S2MPU_S0/S1/S2_ISPFE (read-only ctrl/ctx/fault) ---")
    for idx, base in enumerate(S2MPU_ISPFE_BASES):
        vals = {o: prober.rd(base + o) for o in (0x0000, 0x0050, 0x0060, 0x0068, 0x0104, 0x2000)}
        print(
            f"  S2MPU_S{idx}@0x{base:08x}: CTRL0=0x{vals[0x0000]:08x} VER=0x{vals[0x0060]:08x} "
            f"ST=0x{vals[0x0068]:08x} CTX_VID=0x{vals[0x0104]:08x} FLT=0x{vals[0x2000]:08x}"
        )

    print("\n--- SYSMMU_S0/S1/S2_ISPFE (read-only MMU_CTRL check; 0xDEADFA17 = not yet in mmio_window_allowed) ---")
    for idx, base in enumerate(SYSMMU_ISPFE_BASES):
        c0 = prober.rd(base + 0x0000)
        cvm = prober.rd(base + 0x8000)
        tag = " [NEEDS mmio_window_allowed]" if c0 == EL2_FAULT_MAGIC else ""
        print(f"  SYSMMU_S{idx}@0x{base:08x}: CTRL=0x{c0:08x} CTRL_VM=0x{cvm:08x}{tag}")

    print("\n--- Live Snapshot ---")
    print(" ", prober.format_status(prober.snapshot_status()))


# ============================================================================
# Phase 2: Non-Destructive Writable-Bitmask Fingerprinting
# ============================================================================

def probe_block_bitmasks(prober: IspfeProber, label: str, base: int, offsets: list) -> dict:
    """Write 0xFFFFFFFF -> readback -> immediately restore original value while CSI_EN=0."""
    print(f"\n--- {label} (0x{base:08x}) Writable Bitmask Fingerprint ({len(offsets)} regs) ---")
    discovered = {}
    for off in offsets:
        addr = base + off
        orig = prober.rd(addr)
        if orig == EL2_FAULT_MAGIC:
            continue
        ok, rb = prober.wr(addr, 0xFFFFFFFF)
        # Always restore exact original value immediately
        prober.wr(addr, orig)
        if not ok or rb == EL2_FAULT_MAGIC:
            continue
        mask = rb
        cls = classify_bitmask(mask, orig)
        discovered[off] = {"addr": addr, "orig": orig, "mask": mask, "cls": cls}
        if mask != 0 or orig != 0:
            print(f"  +0x{off:04x} (0x{addr:08x}): orig=0x{orig:08x}  rw_mask=0x{mask:08x}  [{cls}]")
    return discovered


def phase_bitmask(prober: IspfeProber, live_sensor: bool = False) -> dict:
    print("\n================ PHASE 2: CSIS_CORE & LOCH6 BITMASK MAP ================")
    cc.cmd_stream(prober.link, "front", colorbar=(not live_sensor), cphy=True, auto_phy=True, low_rate=True)

    # Pause CSIS6 link (CSI_EN=0) and lock WDMA_CSR_CHECK before fingerprinting
    cmn_saved = prober.rd(CSIS6_BASE + CSIS_REG_CMN_CTRL)
    prober.wr(CSIS6_BASE + CSIS_REG_CMN_CTRL, cmn_saved & ~1)
    prober.clamp_loch_cage(LOCH6_BASE)
    prober.clamp_loch_cage(LOCH0_BASE)

    # CSIS_CORE: +0x0004..+0x0240 (includes the 56-word 28x2 LOCH table +0x013C..+0x0218!)
    core_skip = {0x0000, 0x008C, 0x0090, 0x0094, 0x0110, 0x0114, 0x0118, 0x011C}
    core_offs = [o for o in range(0x0004, 0x0244, 4) if o not in core_skip]
    core_map = probe_block_bitmasks(prober, "CSIS_CORE", CSIS_CORE_BASE, core_offs)

    # LOCH6: +0x005C..+0x014C and +0x0180..+0x01BC (strictly skip WDMA_CSR_CHECK +0x150..+0x158!)
    loch_offs = list(range(0x005C, 0x0150, 4)) + list(range(0x0180, 0x01C0, 4))
    loch_map = probe_block_bitmasks(prober, "LOCH6", LOCH6_BASE, loch_offs)

    # Restore CSIS6 link & re-clamp cage
    prober.clamp_loch_cage(LOCH6_BASE)
    prober.wr(CSIS6_BASE + CSIS_REG_CMN_CTRL, cmn_saved)
    prober.wr(CSIS6_BASE + CSIS_REG_UPD_SDW, 0xFFFFFFFF)
    return {"core": core_map, "loch6": loch_map}


# ============================================================================
# Phase 3: Systematic Safe Live DMA Probing (`CSIS6 -> CSIS_CORE -> LOCH6`)
# ============================================================================

def phase_probe_dma(
    prober: IspfeProber,
    bitmask_maps: dict | None = None,
    live_sensor: bool = False,
    save_png: str | None = None,
) -> bool:
    print("\n================ PHASE 3: SYSTEMATIC LIVE DMA PROBE ================")
    cc.cmd_stream(prober.link, "front", colorbar=(not live_sensor), cphy=True, auto_phy=True, low_rate=True)
    prober.clamp_loch_cage(LOCH6_BASE)
    prober.clamp_loch_cage(LOCH0_BASE)
    prober.clear_core_irqs()

    # Stage 3A: Sweep CSIS6 ISP_CONFIG_CH0 (+0x40) POTF/PIXEL_MODE/PARALLEL + CMN_CTRL INTERLEAVE_MODE
    print("\n--- Stage 3A: CSIS6 Link-to-Core Output Mode Sweep ---")
    orig_cfg0 = prober.rd(CSIS6_BASE + CSIS_REG_ISP_CFG_CH0)
    orig_cmn = prober.rd(CSIS6_BASE + CSIS_REG_CMN_CTRL)
    orig_res0 = prober.rd(CSIS6_BASE + CSIS_REG_ISP_RESOL_CH0)
    print(f"  Baseline CSIS6: CMN=0x{orig_cmn:08x} CFG0=0x{orig_cfg0:08x} RESOL0=0x{orig_res0:08x}")

    # RAW10 DT=0x2B -> (0x2B << 2) = 0xAC; test POTF_ONLY(bit1), PIX_MODE([13:12]=0..3), PARALLEL(bit11)
    link_variants = [
        ("1PPC_OTF_RAW10",      orig_cmn,               0x000000AC),
        ("1PPC_POTF_RAW10",     orig_cmn,               0x000000AE),
        ("4PPC_OTF_RAW10",      orig_cmn,               0x000020AC),
        ("4PPC_POTF_RAW10",     orig_cmn,               0x000020AE),
        ("8PPC_POTF_RAW10",     orig_cmn,               0x000030AE),
        ("PAR_4PPC_POTF_RAW10", orig_cmn,               0x000028AE),
        ("DT_VC_4PPC_POTF",     orig_cmn | 0x00000C00,  0x000020AE),
        ("DT_VC_1PPC_OTF",      orig_cmn | 0x00000C00,  0x000000AC),
    ]
    for name, cmn_val, cfg0_val in link_variants:
        prober.clear_core_irqs()
        prober.wr(LOCH6_BASE + LOCH_PROC_SRC, 0xFFFFFFFF)
        prober.wr(LOCH6_BASE + LOCH_ERR_SRC, 0xFFFFFFFF)
        prober.wr(CSIS6_BASE + CSIS_REG_CMN_CTRL, cmn_val)
        prober.wr(CSIS6_BASE + CSIS_REG_ISP_CFG_CH0, cfg0_val)
        prober.wr(CSIS6_BASE + CSIS_REG_ISP_RESOL_CH0, (480 << 16) | 640)
        prober.wr(CSIS6_BASE + CSIS_REG_UPD_SDW, 0xFFFFFFFF)
        time.sleep(0.08)
        st = prober.snapshot_status()
        mark = "  <=== EVENT!" if prober.has_dma_event(st) else ""
        print(f"  [{name:<20}] {prober.format_status(st)}{mark}")
        if st["dma_nz"] > 0:
            print(f"  !!! LIVE PIXELS AT 0x84600000 ({st['dma_nz']}/480 B, head={st['dma_head'].hex()}) !!!")
            if save_png:
                cc.cmd_dump_frame(prober.link, None, 640 * 480 * 5 // 4, save_png=save_png)
            return True

    # Keep clean CSIS6 CMN_CTRL=0x00202201 (no | 0xC00, which caused INT0=0x8!)
    prober.wr(CSIS6_BASE + CSIS_REG_CMN_CTRL, orig_cmn)
    prober.wr(CSIS6_BASE + CSIS_REG_ISP_CFG_CH0, 0x000020AE)
    prober.wr(CSIS6_BASE + CSIS_REG_UPD_SDW, 0xFFFFFFFF)

    # Stage 3B: Auto-guided CSIS_CORE & LOCH6 enable/routing probe using Phase 2 bitmask map
    print("\n--- Stage 3B: CSIS_CORE & LOCH6 Routing/Enable/Shadow Guided Probe ---")
    if bitmask_maps is None:
        bitmask_maps = phase_bitmask(prober, live_sensor=live_sensor)
        prober.clamp_loch_cage(LOCH6_BASE)
        prober.clear_core_irqs()

    loch_map = bitmask_maps.get("loch6", {})
    core_map = bitmask_maps.get("core", {})

    # 1. Program classified LOCH6 parameter candidates (LINK_ID=6, VC=0, DT=0x2B, 640x480, stride=800)
    for off, info in sorted(loch_map.items()):
        cls = info["cls"]
        addr = info["addr"]
        if cls == "4b_LINK_ID":
            prober.wr(addr, 6)
            print(f"  Set LOCH6+0x{off:04x} ({cls}) <- 6 (CSIS6)")
        elif cls == "6b_MIPI_DT":
            prober.wr(addr, 0x2B)
            print(f"  Set LOCH6+0x{off:04x} ({cls}) <- 0x2B (RAW10)")
        elif cls == "16B_ALIGNED_STRIDE" or cls == "32B_ALIGNED_STRIDE_OR_PA":
            prober.wr(addr, 800)
            print(f"  Set LOCH6+0x{off:04x} ({cls}) <- 800 (RAW10 stride for W=640)")

    # 2. Sweep candidate 1-bit enables in CSIS_CORE (+0x0000, +0x0100 EBUF, and any 1b_EN) & LOCH6
    enable_candidates = []
    enable_candidates.append(("CORE+0x0100_EBUF_EN", CSIS_CORE_BASE + 0x0100, 1))
    enable_candidates.append(("CORE+0x0000_GLOBAL_EN", CSIS_CORE_BASE + 0x0000, 1))
    for off, info in sorted(core_map.items()):
        if info["cls"] in ("1b_EN", "28b_LOCH_MASK"):
            val = (1 << 6) | 1 if info["cls"] == "28b_LOCH_MASK" else 1
            enable_candidates.append((f"CORE+0x{off:04x}_{info['cls']}", info["addr"], val))
    for off, info in sorted(loch_map.items()):
        if info["cls"] in ("1b_EN", "2b_MODE", "3b_MODE"):
            enable_candidates.append((f"LOCH6+0x{off:04x}_{info['cls']}", info["addr"], 1))

    # Also test WO shadow-update strobes after enabling
    wo_strobes = [info["addr"] for _, info in sorted(loch_map.items()) if info["cls"] == "RO_OR_WO_STROBE"][:8]

    for tag, addr, val in enable_candidates:
        orig = prober.rd(addr)
        prober.wr(addr, val)
        for st_addr in wo_strobes:
            prober.wr(st_addr, 1)
        time.sleep(0.08)
        st = prober.snapshot_status()
        if prober.has_dma_event(st):
            print(f"  *** HIT on {tag} (0x{addr:08x} <- 0x{val:x}): {prober.format_status(st)} ***")
            if st["dma_nz"] > 0:
                print(f"  !!! LIVE PIXELS LANDED AT 0x84600000 ({st['dma_nz']}/480 B, head={st['dma_head'].hex()}) !!!")
                if save_png:
                    cc.cmd_dump_frame(prober.link, None, 640 * 480 * 5 // 4, save_png=save_png)
                return True
        else:
            prober.wr(addr, orig)

    print("  No live DMA pixels yet in Stage 3B — inspect Phase 2 bitmask table to pinpoint exact LINK/STRIDE/EN offsets!")
    return False


# ============================================================================
# Phase 5: Surgical Live Follow-Up Driven by #259 Silicon Bitmask Map (`crack-v2`)
# ============================================================================

def phase_crack_v2(prober: IspfeProber, live_sensor: bool = False, save_png: str | None = None) -> bool:
    """Surgical follow-up based directly on live Pixel 9 Pro XL bitmask findings (#259):
      1. Inspect CSIS6 error/resolution/OTF registers (+0x30..+0xAC) to see why INT_SRC1=0x78.
      2. Fingerprint CSIS_CORE +0x013C..+0x0174 (56-word 28x2 EBUF/LOCH SRAM table) & +0x0000.
      3. Identify exact semantics of the 5 28-bit LOCH registers (+0x98/+0x9C/+0xA0/+0xA8/+0xB0)
         and LOCH6 +0x005C using the RO IDLE oracle (CSIS_CORE +0x00A4) + ABORT/PROC/ERR/MUTE IRQs!
      4. Program LOCH6 with exact verified PA (+0x110=0x84600000, +0x114=0, ring=0x84600000),
         EBUF SRAM slice, 640x480 / RAW10 stride=800, and sweep routing/enable/shadow combinations!
    """
    print("\n================ PHASE 5: SURGICAL CRACK-V2 (ZERO-REBOOT) ================")
    cc.cmd_stream(prober.link, "front", colorbar=(not live_sensor), cphy=True, auto_phy=True, low_rate=True)
    prober.clamp_loch_cage(LOCH6_BASE)
    prober.clamp_loch_cage(LOCH0_BASE)
    prober.clear_core_irqs()

    # 1. Inspect CSIS6 +0x0030..+0x00AC (check RESOL mismatch details & link-to-core regs)
    print("\n--- 5.1 CSIS6 Extended Status (+0x0030..+0x00AC, nonzero non-fault) ---")
    for off in range(0x0030, 0x00B0, 4):
        v = prober.rd(CSIS6_BASE + off)
        if v not in (0, EL2_FAULT_MAGIC, 0xDEADCAFE):
            print(f"  CSIS6+0x{off:04x}: 0x{v:08x}")

    # 2. Fingerprint CSIS_CORE +0x013C..+0x0240 (56-word 28x2 LOCH table) + ISPFE_TOP (0x1C300000..0x1C3001FC)
    print("\n--- 5.2 CSIS_CORE 56-word Table (+0x013C..+0x0240) & ISPFE_TOP Bitmasks ---")
    for off in range(0x013C, 0x0244, 4):
        addr = CSIS_CORE_BASE + off
        orig = prober.rd(addr)
        if orig == EL2_FAULT_MAGIC:
            continue
        _, rb = prober.wr(addr, 0xFFFFFFFF)
        prober.wr(addr, orig)
        loch_i = (off - 0x013C) // 8
        w_i = ((off - 0x013C) // 4) & 1
        # Print first 4 words, LOCH6 pair, and any unique mask changes
        if off in (0x013C, 0x0140, 0x0144, 0x0148, 0x016C, 0x0170, 0x0218, 0x021C, 0x0220, 0x023C) or (rb != 0xFFFFFFFF and rb != 0):
            print(f"  CORE+0x{off:04x} (L{loch_i:02d}_W{w_i}): orig=0x{orig:08x}  rw_mask=0x{rb:08x}  [{classify_bitmask(rb, orig)}]")

    top_rw = 0
    for off in range(0, 0x0200, 4):
        addr = ISPFE_TOP_BASE + off
        orig = prober.rd(addr)
        if orig == EL2_FAULT_MAGIC:
            continue
        ok, rb = prober.wr(addr, 0xFFFFFFFF)
        prober.wr(addr, orig)
        if ok and rb not in (0, EL2_FAULT_MAGIC):
            print(f"  ISPFE_TOP+0x{off:04x}: orig=0x{orig:08x}  rw_mask=0x{rb:08x}")
            top_rw += 1
    print(f"  ISPFE_TOP writable summary: {top_rw} regs")

    # 3. Oracle test for CSIS_CORE 28/30-bit control regs (+0x98, +0x9C, +0xA0, +0xA8, +0xB0) & LOCH6 1b/2b enables
    print("\n--- 5.3 Oracle Probe: CSIS_CORE +0x98/+0x9C/+0xA0/+0xA8/+0xB0 & LOCH6 Enables vs IDLE (+0xA4) ---")
    for tag, addr, val in (
        ("LOCH6+0x005c <- 0x1", LOCH6_BASE + 0x005C, 0x1),
        ("LOCH6+0x005c <- 0x2", LOCH6_BASE + 0x005C, 0x2),
        ("LOCH6+0x005c <- 0x3", LOCH6_BASE + 0x005C, 0x3),
        ("LOCH6+0x00d4 <- 0x1", LOCH6_BASE + 0x00D4, 0x1),
        ("LOCH6+0x00d8 <- 0x1", LOCH6_BASE + 0x00D8, 0x1),
        ("LOCH6+0x0100 <- 0x1", LOCH6_BASE + 0x0100, 0x1),
        ("LOCH6+0x0144 <- 0x1", LOCH6_BASE + 0x0144, 0x1),
        ("LOCH6+0x0180 <- 0x1", LOCH6_BASE + 0x0180, 0x1),
        ("CORE+0x0098 <- 0x40 (bit6)", CSIS_CORE_BASE + 0x0098, 0x40),
        ("CORE+0x009c <- 0x40 (bit6)", CSIS_CORE_BASE + 0x009C, 0x40),
        ("CORE+0x00a0 <- 0x40 (bit6)", CSIS_CORE_BASE + 0x00A0, 0x40),
        ("CORE+0x00a8 <- 0x40 (bit6)", CSIS_CORE_BASE + 0x00A8, 0x40),
        ("CORE+0x00b0 <- 0x40 (bit6)", CSIS_CORE_BASE + 0x00B0, 0x40),
        ("CORE+0x0100 <- 0x1 (EBUF)",  CSIS_CORE_BASE + 0x0100, 0x1),
        ("CORE+0x010c <- 0x6 (LINK6)", CSIS_CORE_BASE + 0x010C, 0x6),
        ("CORE+0x0120 <- 0x1",         CSIS_CORE_BASE + 0x0120, 0x1),
    ):
        prober.clear_core_irqs()
        prober.wr(LOCH6_BASE + LOCH_ABORT_SRC, 0xFFFFFFFF)
        prober.wr(LOCH6_BASE + LOCH_PROC_SRC, 0xFFFFFFFF)
        prober.wr(LOCH6_BASE + LOCH_ERR_SRC, 0xFFFFFFFF)
        prober.wr(LOCH6_BASE + LOCH_MUTE_SRC, 0xFFFFFFFF)
        orig = prober.rd(addr)
        _, rb = prober.wr(addr, val)
        time.sleep(0.06)
        st = prober.snapshot_status()
        print(f"  [{tag:<26}] rb=0x{rb:08x}  {prober.format_status(st)}")
        prober.wr(addr, orig)

    # 4. Full Cumulative Stacked LOCH6 + CSIS_CORE Activation Sweep!
    #    - Keep CSIS6 CMN_CTRL = 0x00202201 (zero CRC/INT0 errors!)
    #    - Keep WDMA_CSR_CHECK clamped to [0x84600000, 0x849FFFE0] and ring = 0x84600000
    #    - Keep LOCH6 +0x110=0x84600000, +0x114=0 (36-bit 32B-aligned PA — NEVER 800!)
    #    - Stack CORE+0x104/0x108 (EBUF SRAM slice), CORE+0x120=1, CORE+0x100=1, CORE+0x10C=6,
    #      CORE+0x128=0x0FFFFFFF, and LOCH6 dims/routing/enables (+0x100/+0x144/+0x180/+0xD4/+0xD8)
    print("\n--- 5.4 Cumulatively Stacked LOCH6 + CSIS_CORE Activation Sweep ---")
    prober.clamp_loch_cage(LOCH6_BASE)
    prober.clear_core_irqs()
    prober.wr(CSIS6_BASE + CSIS_REG_CMN_CTRL, 0x00202201)

    # Configure LOCH6 PA (+0x110/+0x114), stride (+0x140=800, +0x148=800), dims (+0x60..+0x70), routing (+0x80/+0x88/+0x8C)
    prober.wr(LOCH6_BASE + 0x0110, CAM_DMA_BASE)
    prober.wr(LOCH6_BASE + 0x0114, 0)
    prober.wr(LOCH6_BASE + 0x0140, 800)        # 16b stride/width candidate
    prober.wr(LOCH6_BASE + 0x0148, 800)        # even-aligned stride candidate
    prober.wr(LOCH6_BASE + 0x0060, 640)        # width=640
    prober.wr(LOCH6_BASE + 0x0064, 480)        # height=480
    prober.wr(LOCH6_BASE + 0x0068, 640)
    prober.wr(LOCH6_BASE + 0x006C, 480)
    prober.wr(LOCH6_BASE + 0x0070, 800)
    prober.wr(LOCH6_BASE + 0x0080, 6)          # LINK_ID=6 (CSIS6)
    prober.wr(LOCH6_BASE + 0x0088, 6)          # LINK_ID=6
    prober.wr(LOCH6_BASE + 0x008C, (6 << 24) | (1 << 20) | (1 << 16) | (0x2B << 8) | (1 << 4))
    prober.wr(LOCH6_BASE + 0x0100, 1)          # LOCH6 1b enable adjacent to PA (+0x110)
    prober.wr(LOCH6_BASE + 0x0144, 1)          # WDMA_EN
    prober.wr(LOCH6_BASE + 0x0180, 1)          # RING_EN

    # Stack CSIS_CORE EBUF (allocate 64 KiB slice inside 0x75800 EBUF SRAM) + unmask all 28 LOCHs
    prober.wr(CSIS_CORE_BASE + 0x0128, 0x0FFFFFFF)
    prober.wr(CSIS_CORE_BASE + 0x0104, 0x00000000)  # EBUF start offset (2 KiB aligned)
    prober.wr(CSIS_CORE_BASE + 0x0108, 0x00010000)  # EBUF 64 KiB slice (< 0x75800)
    prober.wr(CSIS_CORE_BASE + 0x010C, 6)           # EBUF link=6
    prober.wr(CSIS_CORE_BASE + 0x0100, 1)           # EBUF_EN=1
    prober.wr(CSIS_CORE_BASE + 0x0120, 1)           # EBUF_START=1
    prober.wr(CSIS_CORE_BASE + 0x016C, 0x00000000)  # LOCH6 entry in 28x2 table W0
    prober.wr(CSIS_CORE_BASE + 0x0170, 0x00010000)  # LOCH6 entry in 28x2 table W1

    # Stacked combinations across BOTH 1PPC_OTF (0xAC) and 4PPC_POTF (0x20AE), testing +0x5C, +0xD4/+0xD8, & CORE +0x9C/A0/A8/B0
    combos = [
        ("1PPC_OTF  + 9C/A0",            0x000000AC, 0x0, 0x0, 0x40, 0x40, 0x00, 0x00),
        ("4PPC_POTF + 9C/A0",            0x000020AE, 0x0, 0x0, 0x40, 0x40, 0x00, 0x00),
        ("1PPC_OTF  + 5C=1 + 9C/A0",     0x000000AC, 0x1, 0x0, 0x40, 0x40, 0x00, 0x00),
        ("4PPC_POTF + 5C=1 + 9C/A0",     0x000020AE, 0x1, 0x0, 0x40, 0x40, 0x00, 0x00),
        ("4PPC_POTF + 5C=2 + 9C/A0",     0x000020AE, 0x2, 0x0, 0x40, 0x40, 0x00, 0x00),
        ("4PPC_POTF + 5C=3 + 9C/A0",     0x000020AE, 0x3, 0x0, 0x40, 0x40, 0x00, 0x00),
        ("4PPC_POTF + D4/D8 + 9C/A0",    0x000020AE, 0x1, 0x1, 0x40, 0x40, 0x00, 0x00),
        ("4PPC_POTF + 9C/A0/A8/B0",      0x000020AE, 0x1, 0x1, 0x40, 0x40, 0x40, 0x40),
        ("1PPC_OTF  + 9C/A0/A8/B0",      0x000000AC, 0x1, 0x1, 0x40, 0x40, 0x40, 0x40),
    ]
    for label, cfg0, v5c, vd48, v9c, va0, va8, vb0 in combos:
        prober.clear_core_irqs()
        prober.wr(LOCH6_BASE + LOCH_ABORT_SRC, 0xFFFFFFFF)
        prober.wr(LOCH6_BASE + LOCH_PROC_SRC, 0xFFFFFFFF)
        prober.wr(LOCH6_BASE + LOCH_ERR_SRC, 0xFFFFFFFF)
        prober.wr(LOCH6_BASE + LOCH_MUTE_SRC, 0xFFFFFFFF)
        prober.wr(CSIS6_BASE + CSIS_REG_ISP_CFG_CH0, cfg0)
        prober.wr(CSIS6_BASE + CSIS_REG_UPD_SDW, 0xFFFFFFFF)
        prober.wr(LOCH6_BASE + 0x00D4, vd48)
        prober.wr(LOCH6_BASE + 0x00D8, vd48)
        prober.wr(LOCH6_BASE + 0x005C, v5c)
        prober.wr(CSIS_CORE_BASE + 0x009C, v9c)
        prober.wr(CSIS_CORE_BASE + 0x00A0, va0)
        prober.wr(CSIS_CORE_BASE + 0x00A8, va8)
        prober.wr(CSIS_CORE_BASE + 0x00B0, vb0)
        time.sleep(0.08)
        st = prober.snapshot_status()
        mark = "  <=== DMA/IRQ HIT!" if (st["dma_nz"] > 0 or st["l6_proc"] or st["l6_err"] or ((st["core_idle"] >> 6) & 1) == 0) else ""
        print(f"  [{label:<26}] {prober.format_status(st)}{mark}")
        if st["dma_nz"] > 0:
            print(f"  !!! LIVE PIXELS AT 0x84600000 ({st['dma_nz']}/480 B, head={st['dma_head'].hex()}) !!!")
            if save_png:
                cc.cmd_dump_frame(prober.link, None, 640 * 480 * 5 // 4, save_png=save_png)
            return True

    print("  Crack-v2 complete — check 5.1/5.2/5.3 oracle output above for exact LOCH6/EBUF register semantics!")
    return False


# ============================================================================
# Phase 4: Secondary Target — Rear S5KGNK (0x08EF) CSIS0..8 Port Scan
# ============================================================================

def phase_rear_probe(prober: IspfeProber) -> None:
    print("\n================ PHASE 4: REAR S5KGNK (0x08EF) CSIS0..8 SCAN ================")
    cc.cmd_stream(prober.link, "rear", colorbar=True, cphy=False, auto_phy=False, low_rate=False)
    time.sleep(0.1)
    for port in range(9):
        b = CSIS0_BASE + (port << 16)
        ver = prober.rd(b + CSIS_REG_VERSION)
        phy = prober.rd(b + CSIS_REG_PHY_STATUS)
        i0 = prober.rd(b + CSIS_REG_INT_SRC0)
        i1 = prober.rd(b + CSIS_REG_INT_SRC1)
        fs = prober.rd(b + CSIS_REG_FS_INT_SRC)
        fe = prober.rd(b + CSIS_REG_FE_INT_SRC)
        fc = prober.rd(b + CSIS_REG_FRM_CNT_CH0)
        active = " <-- ACTIVE!" if (fs or fe or fc or i0 or (phy & 0xFF) != 0xF1) else ""
        print(
            f"  CSIS{port}@0x{b:08x}: ver=0x{ver:08x} phy=0x{phy:08x} "
            f"i0=0x{i0:08x} i1=0x{i1:08x} fs=0x{fs:x} fe=0x{fe:x} fcnt={fc}{active}"
        )


# ============================================================================
# Offline Self-Test (Mock SCM1 Link — Zero Hardware Required)
# ============================================================================

class MockCamLink:
    def __init__(self):
        self.regs = {
            CSIS6_BASE + CSIS_REG_VERSION: 0x08010000,
            CSIS6_BASE + CSIS_REG_CMN_CTRL: 0x00202201,
            CSIS6_BASE + CSIS_REG_ISP_CFG_CH0: 0x000000AC,
            CSIS6_BASE + CSIS_REG_ISP_RESOL_CH0: (480 << 16) | 640,
            CSIS6_BASE + CSIS_REG_FRM_CNT_CH0: 4,
            CSIS6_BASE + CSIS_REG_FS_INT_SRC: 1,
            CSIS6_BASE + CSIS_REG_FE_INT_SRC: 1,
            CSIS_CORE_BASE + 0x00A4: 0x0FFFFFFF,  # all 28 LOCHs idle at reset
            LOCH6_BASE + 0x0060: 0,  # mock 4b LINK_ID
            LOCH6_BASE + 0x0064: 0,  # mock 6b DT
            LOCH6_BASE + 0x0080: 0,  # mock 16B stride
            LOCH6_BASE + 0x005C: 0,  # mock 1b EN
        }
        self.masks = {
            LOCH6_BASE + 0x0060: 0x0000000F,
            LOCH6_BASE + 0x0064: 0x0000003F,
            LOCH6_BASE + 0x0080: 0x0001FFF0,
            LOCH6_BASE + 0x005C: 0x00000001,
            CSIS_CORE_BASE + 0x0100: 0x00000001,
            CSIS_CORE_BASE + 0x0128: 0x0FFFFFFF,
        }
        self.dma = bytearray(480)

    def exchange_scm1(self, cmd_type: int, seq: int, payload: bytes = b"", timeout_s: float = 5.0):
        if cmd_type == cc.CM_CMD_STREAM:
            return cc.CM_ACK_STREAM, seq, b"\x00" * 48, 1.0
        if cmd_type == cc.CM_CMD_CSIS_RD:
            (addr,) = struct.unpack("<I", payload)
            if addr in (0x1C110000, 0x1C150000, 0x1C190000, 0x1C118000, 0x1C158000, 0x1C198000):
                val = EL2_FAULT_MAGIC
            else:
                val = self.regs.get(addr, 0)
            return cc.CM_ACK_CSIS_RD, seq, struct.pack("<II", addr, val), 0.1
        if cmd_type == cc.CM_CMD_CSIS_WR:
            addr, val = struct.unpack("<II", payload)
            m = self.masks.get(addr, 0xFFFFFFFF if (addr >= LOCH6_BASE + 0x150 or addr < CSIS_CORE_BASE) else 0)
            if m != 0:
                rb = val & m
                self.regs[addr] = rb
            else:
                rb = self.regs.get(addr, 0)
            # Trigger simulated DMA pixel delivery once LOCH6 LINK=6, DT=0x2B, STRIDE=800, EN=1
            if (
                self.regs.get(LOCH6_BASE + 0x0060) == 6
                and self.regs.get(LOCH6_BASE + 0x0064) == 0x2B
                and self.regs.get(LOCH6_BASE + 0x0080) == 800
                and self.regs.get(LOCH6_BASE + 0x005C) == 1
                and self.regs.get(LOCH6_BASE + LOCH_WDMA_CSR_MIN_LO) == CAM_DMA_BASE
                and self.regs.get(LOCH6_BASE + LOCH_WDMA_CSR_MAX_LO) == CAM_DMA_MAX_LO
            ):
                self.regs[LOCH6_BASE + LOCH_PROC_SRC] = 0x33  # SOF|EOF|DMA_DONE|FRAME_DONE
                self.dma[:16] = bytes(range(1, 17))
            return cc.CM_ACK_CSIS_WR, seq, struct.pack("<II", 1, rb), 0.1
        if cmd_type == cc.CM_CMD_DUMP_FRAME:
            off, clen, _ = struct.unpack("<IHH", payload)
            chunk = bytes(self.dma[off:off + clen])
            return cc.CM_ACK_DUMP_FRAME, seq, struct.pack("<IHH", off, len(chunk), 0) + chunk, 0.1
        raise RuntimeError(f"Unhandled mock cmd 0x{cmd_type:02x}")


def run_self_test() -> int:
    # 1. Safety guard checks
    assert is_safe_ispfe_write_addr(0x1C321C5C)
    assert is_safe_ispfe_write_addr(0x1C0A0040)
    assert is_safe_ispfe_write_addr(0x1C020500)
    assert not is_safe_ispfe_write_addr(0x1C140000)  # S2MPU forbidden
    assert not is_safe_ispfe_write_addr(0x1C000000)  # CMU forbidden
    assert not is_safe_ispfe_write_addr(0x1C321C5D)  # unaligned forbidden
    print("[PASS] 1/4 Safety write guards verified (matches SiloCameraCsis.lean:isSafeIspfeWriteAddr)")

    # 2. Bitmask classifier checks
    assert classify_bitmask(0x00000001) == "1b_EN"
    assert classify_bitmask(0x0000000F) == "4b_LINK_ID"
    assert classify_bitmask(0x0000001F) == "5b_VC_OR_RING"
    assert classify_bitmask(0x0000003F) == "6b_MIPI_DT"
    assert classify_bitmask(0x0001FFF0) == "16B_ALIGNED_STRIDE"
    assert classify_bitmask(0x0FFFFFFF) == "28b_LOCH_MASK"
    assert classify_bitmask(0x00000000) == "RO_OR_WO_STROBE"
    print("[PASS] 2/4 Hardware bitmask classifier verified")

    # 3. End-to-end mock Phase 2 + Phase 3 auto-discovery & DMA unlock
    mock = MockCamLink()
    prober = IspfeProber(mock)
    maps = phase_bitmask(prober)
    assert maps["loch6"][0x0060]["cls"] == "4b_LINK_ID"
    assert maps["loch6"][0x0064]["cls"] == "6b_MIPI_DT"
    assert maps["loch6"][0x0080]["cls"] == "16B_ALIGNED_STRIDE"
    assert maps["loch6"][0x005C]["cls"] == "1b_EN"
    hit = phase_probe_dma(prober, bitmask_maps=maps)
    assert hit, "Mock DMA probe did not unlock simulated LOCH6 DMA!"
    assert mock.regs[LOCH6_BASE + LOCH_WDMA_CSR_MIN_LO] == CAM_DMA_BASE
    assert mock.regs[LOCH6_BASE + LOCH_WDMA_CSR_MAX_LO] == CAM_DMA_MAX_LO
    print("[PASS] 3/4 End-to-end mock Phase 2 bitmask + Phase 3 guided LOCH6 DMA unlock PASSED!")

    # 4. Exercise Phase 5 (`--phase crack-v2`) end-to-end on mock hardware
    mock2 = MockCamLink()
    prober2 = IspfeProber(mock2)
    phase_crack_v2(prober2)
    assert mock2.regs[CSIS6_BASE + CSIS_REG_CMN_CTRL] == 0x00202201, "CSIS6 CMN_CTRL must stay clean 0x00202201!"
    assert mock2.regs[LOCH6_BASE + LOCH_WDMA_CSR_MIN_LO] == CAM_DMA_BASE
    assert mock2.regs[LOCH6_BASE + LOCH_WDMA_CSR_MAX_LO] == CAM_DMA_MAX_LO
    print("[PASS] 4/4 Phase 5 (`--phase crack-v2`) oracle + stacked sweep smoke PASSED!")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Tensor G4 ISPFE CSIS6 -> LOCH6 -> 0x84600000 Live DMA Prober")
    ap.add_argument("--self-test", action="store_true", help="Run offline unit & mock-hardware tests")
    ap.add_argument("--phase", choices=("dump", "bitmask", "probe-dma", "rear-probe", "crack-v2", "all"), default="all")
    ap.add_argument("--live", action="store_true", help="Use live IMX858 sensor image instead of colorbar")
    ap.add_argument("--save-png", metavar="PATH", help="Save captured 640x480 RAW10 frame as RGB24 PNG on hit")
    args = ap.parse_args()

    if args.self_test:
        return run_self_test()

    link = cc.SiloUsbCamLink()
    link.open()
    try:
        prober = IspfeProber(link)
        if args.phase == "dump":
            phase_dump(prober, live_sensor=args.live)
        elif args.phase == "bitmask":
            phase_bitmask(prober, live_sensor=args.live)
        elif args.phase == "probe-dma":
            phase_probe_dma(prober, live_sensor=args.live, save_png=args.save_png)
        elif args.phase == "rear-probe":
            phase_rear_probe(prober)
        elif args.phase == "crack-v2":
            phase_crack_v2(prober, live_sensor=args.live, save_png=args.save_png)
        else:
            phase_dump(prober, live_sensor=args.live)
            maps = phase_bitmask(prober, live_sensor=args.live)
            phase_probe_dma(prober, bitmask_maps=maps, live_sensor=args.live, save_png=args.save_png)
            phase_rear_probe(prober)
    finally:
        link.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
