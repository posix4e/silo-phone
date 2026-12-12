#!/usr/bin/env python3
"""Silo EL2 Exynos 5400 5G Modem Inspector (`SMD1` over USB-C 18d1:5110).

Zero pip dependencies — uses macOS libusb-1.0 via ctypes (`EP1 OUT 0x01`, `EP1 IN 0x81`).
Speaks the `SMD1` (`0x4D 0x44`, "MD") binary protocol implemented in `drivers/modem/SiloModemIpc.lean`,
cleanly disjoint from `SBP1` (`0xBE 0x50`), `SNT1` (`0x53 0x4E`), and `SWF1` (`0x57 0x46`).

Usage:
  python3 modem_ctl.py --self-test
  python3 modem_ctl.py --info [--wake]
  python3 modem_ctl.py --toc
  python3 modem_ctl.py --bar0-read 0x10
  python3 modem_ctl.py --dump-bar0 17
  python3 modem_ctl.py --power-off
"""
import argparse
import ctypes
import os
import struct
import sys
import time

# Silo EL2 High-Speed USB-C Bulk Gadget (SiloUsb.lean)
VID = 0x18D1
PID = 0x5110
EP_OUT = 0x01
EP_IN = 0x81

# SMD1 Framing Constants (must match drivers/modem/SiloModemIpc.lean bit-for-bit)
SMD1_MAGIC = b"MD"          # 0x4D, 0x44
SMD1_HEADER_LEN = 8
SMD1_MAX_PAYLOAD = 496
SMD1_MAX_FRAME = 512

MD_CMD_INFO = 1
MD_CMD_BAR0_RD = 2
MD_CMD_TOC_INFO = 3
MD_CMD_POWER_OFF = 4

MD_ACK_INFO = 0x81
MD_ACK_BAR0_RD = 0x82
MD_ACK_TOC_INFO = 0x83
MD_ACK_POWER_OFF = 0x84

# Verbatim AOSP s5400 constants (modem_ctrl.h / sbd.h / exynos_ipc.h / sipc5.h)
MODEM_DMA_BASE = 0x84200000
MODEM_DMA_END = 0x84400000

SBD_REGION_OFFSETS = (
    0x000000,  # 0: CTRL_RGN
    0x000400,  # 1: CMD_RGN
    0x000800,  # 2: DESC_RGN / sbd_global_desc
    0x000F0C,  # 3: RPWP_ARRAY
    0x010000,  # 4: FMT0_UL_BUFF
    0x020000,  # 5: FMT0_DL_BUFF
    0x030000,  # 6: BOOT_UL_BUFF
    0x040000,  # 7: BOOT_DL_BUFF
    0x080000,  # 8: STAGE1_IMG_BUF
    0x100000,  # 9: MSI_SHADOW_BUF
)

BOOT_STAGE_CLASSES = {
    0: "ROM_IDLE",
    1: "ROM_START",
    2: "PCI_LINKUP",
    3: "CP_BOOT_WAIT_DB",
    4: "STAGE1_PBL_DL",
    5: "STAGE2_BL1_DONE",
    6: "BOOT_STAGE_DONE",
    7: "BOOT_FAIL",
}

MSI_REG_NAMES = {
    0x00: "msi_data",
    0x04: "msi_check",
    0x08: "err_report",
    0x0C: "reserved",
    0x10: "boot_stage",
    0x14: "img_addr_lo",
    0x18: "img_addr_hi",
    0x1C: "img_size",
    0x20: "otp_version",
    0x30: "flag_cafe",
    0x34: "sub_boot_stage",
    0x38: "db_loop_cnt",
    0x3C: "db_received",
    0x40: "boot_size",
}

TOC_TAG_NAMES = {
    0: "BOOT",
    1: "MAIN",
    2: "VSS",
    3: "NV",
    4: "OFFSET",
    5: "BOOT_2",
    6: "MAIN_2",
    7: "SIGN/HASH",
}

EXYNOS_START_MASK = 0xABCD
EXYNOS_SINGLE_CFG = 0xC000
EXYNOS_CH_ID_FMT_0 = 245
SIPC5_START_MASK = 0xF8
SIPC5_CH_ID_FMT_0 = 235

SIT_GET_BASEBAND_VERSION = 0x0013
SIT_GET_SIM_STATUS = 0x0020
SIT_GET_NET_REG_STATE = 0x0031
SIT_GET_SIGNAL_STRENGTH = 0x0032


# ============================================================================
# CRC-16-CCITT & SMD1 Codec (Bit-Identical to SiloModemIpc.lean)
# ============================================================================

def crc16_ccitt(data: bytes, init: int = 0xFFFF) -> int:
    crc = init & 0xFFFF
    for b in data:
        crc = (crc ^ ((b & 0xFF) << 8)) & 0xFFFF
        for _ in range(8):
            if crc & 0x8000:
                crc = ((crc << 1) ^ 0x1021) & 0xFFFF
            else:
                crc = (crc << 1) & 0xFFFF
    return crc


def encode_smd1(cmd_type: int, seq: int, payload: bytes = b"") -> bytes:
    if len(payload) > SMD1_MAX_PAYLOAD:
        raise ValueError(f"SMD1 payload {len(payload)} exceeds max {SMD1_MAX_PAYLOAD}")
    prefix = struct.pack("<2sBBH", SMD1_MAGIC, cmd_type & 0xFF, seq & 0xFF, len(payload))
    crc = crc16_ccitt(prefix + payload)
    return prefix + struct.pack("<H", crc) + payload


def decode_smd1(frame: bytes):
    if len(frame) < SMD1_HEADER_LEN or len(frame) > SMD1_MAX_FRAME:
        raise ValueError(f"Invalid SMD1 length {len(frame)}")
    magic, cmd, seq, plen, rx_crc = struct.unpack("<2sBBHH", frame[:SMD1_HEADER_LEN])
    if magic != SMD1_MAGIC:
        raise ValueError(f"Bad SMD1 magic {magic!r}")
    if SMD1_HEADER_LEN + plen != len(frame):
        raise ValueError(f"SMD1 len mismatch: hdr={plen} actual={len(frame) - SMD1_HEADER_LEN}")
    calc = crc16_ccitt(frame[:6] + frame[SMD1_HEADER_LEN:])
    if calc != rx_crc:
        raise ValueError(f"SMD1 CRC-16 mismatch: rx=0x{rx_crc:04x} calc=0x{calc:04x}")
    return cmd, seq, frame[SMD1_HEADER_LEN:]


def extract_smd1_from_stream(buf: bytearray):
    valid_cmds = {
        MD_CMD_INFO, MD_CMD_BAR0_RD, MD_CMD_TOC_INFO, MD_CMD_POWER_OFF,
        MD_ACK_INFO, MD_ACK_BAR0_RD, MD_ACK_TOC_INFO, MD_ACK_POWER_OFF,
    }
    while True:
        idx = buf.find(SMD1_MAGIC)
        if idx < 0:
            if len(buf) > 0 and buf[-1] == SMD1_MAGIC[0]:
                del buf[:-1]
            else:
                buf.clear()
            return None
        if idx > 0:
            del buf[:idx]
        if len(buf) < SMD1_HEADER_LEN:
            return None
        _, cmd, seq, plen, rx_crc = struct.unpack("<2sBBHH", buf[:SMD1_HEADER_LEN])
        if cmd not in valid_cmds or plen > SMD1_MAX_PAYLOAD:
            del buf[:1]
            continue
        need = SMD1_HEADER_LEN + plen
        if len(buf) < need:
            return None
        cand = bytes(buf[:need])
        if crc16_ccitt(cand[:6] + cand[SMD1_HEADER_LEN:]) != rx_crc:
            del buf[:1]
            continue
        del buf[:need]
        return cmd, seq, cand[SMD1_HEADER_LEN:]


# ============================================================================
# Exynos 5400 Boot Stage, SBD, SIT/SIPCv5 & SMD1 Telemetry Decoders
# ============================================================================

def decode_boot_stage(raw: int) -> dict:
    raw32 = raw & 0xFFFFFFFF
    if (raw32 >> 16) != 0:
        return {"valid": False, "class_id": 7, "class_name": "BOOT_FAIL", "hi_bit": 0, "raw": raw32}
    hi = raw32.bit_length() - 1 if raw32 else 0
    if raw32 == 0:
        cls = 0
    elif raw32 == 0xFFFF or (raw32 & 0x8000):
        cls = 6
    elif raw32 == 0x3FFF or (raw32 & 0x2000):
        cls = 5
    elif hi >= 7:
        cls = 4
    elif raw32 & 0x0040:
        cls = 3
    elif hi >= 1:
        cls = 2
    else:
        cls = 1
    return {
        "valid": True,
        "class_id": cls,
        "class_name": BOOT_STAGE_CLASSES[cls],
        "hi_bit": hi,
        "raw": raw32,
    }


def sbd_layout_addr(shmem_base: int, region_id: int) -> int:
    if (shmem_base & 0xFFF) != 0 or not (0 <= region_id < len(SBD_REGION_OFFSETS)):
        return 0
    return shmem_base + SBD_REGION_OFFSETS[region_id]


def build_sbd_rb_desc_20b(ch_id: int, direction: int, link_id: int, slots: int, buff_size: int) -> bytes:
    """Exact 20-byte packed AOSP sbd.h struct sbd_rb_desc."""
    return struct.pack(
        "<HHHHIHHHH",
        ch_id & 0xFFFF, 0, direction & 0xFFFF, 1,
        (1 << link_id) & 0xFFFFFFFF,
        slots & 0xFFFF, link_id & 0xFFFF, buff_size & 0xFFFF, 0,
    )


def build_boot_stage1_hdr_24b(img_phys: int, img_size: int, boot_cmd: int = 0x0001) -> bytes:
    return struct.pack(
        "<IIIIII",
        img_phys & 0xFFFFFFFF, (img_phys >> 32) & 0xFFFFFFFF,
        img_size & 0xFFFFFFFF, boot_cmd & 0xFFFFFFFF,
        0xBDBD, 0xCAFE,
    )


def build_sit_req_20b(msg_id: int, token: int) -> bytes:
    tag_map = {
        0: SIT_GET_BASEBAND_VERSION,
        1: SIT_GET_SIM_STATUS,
        2: SIT_GET_NET_REG_STATE,
        3: SIT_GET_SIGNAL_STRENGTH,
    }
    mid = tag_map.get(msg_id, msg_id)
    tok = token & 0xFFFF
    return struct.pack(
        "<HHHHBBH HBBHH",
        EXYNOS_START_MASK, tok, EXYNOS_SINGLE_CFG, 20,
        EXYNOS_CH_ID_FMT_0, tok & 0xFF, 0,
        mid & 0xFFFF, 0, 0, tok, 0,
    )


def build_sit_resp(msg_id: int, token: int, err_code: int = 0, payload: bytes = b"") -> bytes:
    flen = 20 + len(payload)
    return struct.pack(
        "<HHHHBBH HBBHH",
        EXYNOS_START_MASK, token & 0xFFFF, EXYNOS_SINGLE_CFG, flen,
        EXYNOS_CH_ID_FMT_0, token & 0xFF, 0,
        msg_id & 0xFFFF, 1, err_code & 0xFF, token & 0xFFFF, len(payload),
    ) + payload


def decode_md_info_ack(payload: bytes) -> dict:
    if len(payload) != 56:
        raise ValueError(f"Expected 56-byte MD_ACK_INFO payload, got {len(payload)}")
    spmi_sim, pcie_w, bar0_w, bar2_w, boot_err, s2mpu_w, toc_w = struct.unpack("<7Q", payload)
    boot_stage = boot_err & 0xFFFFFFFF
    err_rep = (boot_err >> 32) & 0xFFFFFFFF
    return {
        "spmi_sim": spmi_sim,
        "sim_det": (spmi_sim >> 56) & 0xFF,
        "pcie_word": pcie_w,
        "stage": (pcie_w >> 56) & 0xFF,
        "ltssm": (pcie_w >> 48) & 0xFF,
        "vid": pcie_w & 0xFFFF,
        "did": (pcie_w >> 16) & 0xFFFF,
        "bar0_word": bar0_w,
        "bar2_word": bar2_w,
        "boot_stage": boot_stage,
        "boot_decoded": decode_boot_stage(boot_stage),
        "err_report": err_rep,
        "s2mpu_word": s2mpu_w,
        "toc_summary": toc_w,
    }


def decode_md_toc_ack(payload: bytes) -> dict:
    if len(payload) < 4:
        raise ValueError(f"Short MD_ACK_TOC_INFO payload ({len(payload)} B)")
    toc_count, valid_flags = struct.unpack_from("<HH", payload, 0)
    entries = []
    pos = 4
    while pos + 24 <= len(payload):
        tag, b_off, m_off, size, crc, _ = struct.unpack_from("<6I", payload, pos)
        entries.append({
            "tag": tag,
            "name": TOC_TAG_NAMES.get(tag, f"SEC_{tag}"),
            "b_offset": b_off,
            "m_offset": m_off,
            "size": size,
            "crc": crc,
        })
        pos += 24
    return {"toc_count": toc_count, "valid_flags": valid_flags, "entries": entries}


def print_md_info(info: dict, rtt_ms: float) -> None:
    ltssm_str = "S_L0 (LINK UP!)" if info["ltssm"] == 0x11 else f"0x{info['ltssm']:02x}"
    bd = info["boot_decoded"]
    print(f"=== Exynos 5400 5G Modem Telemetry (SMD1 RTT={rtt_ms:.2f} ms) ===")
    print(f"  s5910 SPMI / SIM  : 0x{info['spmi_sim']:016x}  SIM_DET={info['sim_det']}")
    print(f"  PCIe0 Link        : stage=0x{info['stage']:02x}  LTSSM={ltssm_str}  VID:DID={info['vid']:04x}:{info['did']:04x}")
    print(f"  BAR0 / BAR2       : BAR0=0x{info['bar0_word']:016x}  BAR2=0x{info['bar2_word']:016x}")
    print(f"  Boot ROM Stage    : 0x{info['boot_stage']:08x} ({bd['class_name']})  err_report=0x{info['err_report']:08x}")
    print(f"  S2MPU_HSI1 Cage   : 0x{info['s2mpu_word']:016x}")
    print(f"  modem_a TOC       : 0x{info['toc_summary']:016x}")


def format_toc_table(toc: dict) -> str:
    lines = [
        f"modem_a TOC (count={toc['toc_count']}, validFlags=0x{toc['valid_flags']:04x}):",
        f"  {'NAME':<10}  {'B_OFFSET':>10}  {'M_OFFSET':>10}  {'SIZE':>10}  {'CRC32':>10}",
        f"  {'-'*10}  {'-'*10}  {'-'*10}  {'-'*10}  {'-'*10}",
    ]
    for e in toc["entries"]:
        lines.append(
            f"  {e['name']:<10}  0x{e['b_offset']:08x}  0x{e['m_offset']:08x}  0x{e['size']:08x}  0x{e['crc']:08x}"
        )
    if not toc["entries"]:
        lines.append("  (no TOC entries reported)")
    return "\n".join(lines)


# ============================================================================
# macOS libusb-1.0 Transport (Zero Pip Deps)
# ============================================================================

class SiloUsbModemLink:
    def __init__(self, vid: int = VID, pid: int = PID):
        self.vid = vid
        self.pid = pid
        self.lib = self._load_libusb()
        self.ctx = ctypes.c_void_p()
        self.handle = None
        self.rx_stream = bytearray()

    @staticmethod
    def _load_libusb():
        for path in ("/opt/homebrew/lib/libusb-1.0.dylib", "/usr/local/lib/libusb-1.0.dylib",
                     "libusb-1.0.dylib", "libusb-1.0.so.0"):
            if os.path.sep in path and not os.path.exists(path):
                continue
            try:
                lib = ctypes.CDLL(path)
                lib.libusb_init.argtypes = [ctypes.POINTER(ctypes.c_void_p)]
                lib.libusb_exit.argtypes = [ctypes.c_void_p]
                lib.libusb_open_device_with_vid_pid.restype = ctypes.c_void_p
                lib.libusb_open_device_with_vid_pid.argtypes = [ctypes.c_void_p, ctypes.c_uint16, ctypes.c_uint16]
                lib.libusb_claim_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
                lib.libusb_release_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
                lib.libusb_close.argtypes = [ctypes.c_void_p]
                lib.libusb_bulk_transfer.argtypes = [
                    ctypes.c_void_p, ctypes.c_ubyte, ctypes.c_void_p, ctypes.c_int,
                    ctypes.POINTER(ctypes.c_int), ctypes.c_uint,
                ]
                return lib
            except OSError:
                continue
        raise RuntimeError("Could not load libusb-1.0 (install via `brew install libusb`)")

    def open(self, timeout_s: float = 10.0) -> None:
        if self.lib.libusb_init(ctypes.byref(self.ctx)) != 0:
            raise RuntimeError("libusb_init failed")
        t0 = time.monotonic()
        while time.monotonic() - t0 < timeout_s:
            h = self.lib.libusb_open_device_with_vid_pid(self.ctx, self.vid, self.pid)
            if h:
                if self.lib.libusb_claim_interface(h, 0) == 0:
                    self.handle = h
                    self._drain_rx()
                    return
                self.lib.libusb_close(h)
            time.sleep(0.2)
        self.lib.libusb_exit(self.ctx)
        self.ctx = ctypes.c_void_p()
        raise RuntimeError(f"Silo EL2 USB gadget {self.vid:04x}:{self.pid:04x} not found")

    def close(self) -> None:
        if self.handle:
            self.lib.libusb_release_interface(self.handle, 0)
            self.lib.libusb_close(self.handle)
            self.handle = None
        if self.ctx:
            self.lib.libusb_exit(self.ctx)
            self.ctx = ctypes.c_void_p()

    def _drain_rx(self) -> None:
        buf = (ctypes.c_ubyte * 512)()
        for _ in range(32):
            got = ctypes.c_int(0)
            rc = self.lib.libusb_bulk_transfer(self.handle, EP_IN, buf, 512, ctypes.byref(got), 20)
            if rc != 0 or got.value == 0:
                break
        self.rx_stream.clear()

    def send_bytes(self, data: bytes, timeout_ms: int = 1000) -> None:
        tx = (ctypes.c_ubyte * len(data)).from_buffer_copy(data)
        sent = ctypes.c_int(0)
        rc = self.lib.libusb_bulk_transfer(self.handle, EP_OUT, tx, len(data), ctypes.byref(sent), timeout_ms)
        if rc != 0 or sent.value != len(data):
            raise RuntimeError(f"USB Bulk OUT failed: rc={rc}, sent={sent.value}/{len(data)}")

    def recv_smd1(self, timeout_s: float = 3.0):
        buf = (ctypes.c_ubyte * 512)()
        deadline = time.monotonic() + timeout_s
        while time.monotonic() < deadline:
            res = extract_smd1_from_stream(self.rx_stream)
            if res is not None:
                return res
            rem_ms = max(20, int((deadline - time.monotonic()) * 1000))
            got = ctypes.c_int(0)
            rc = self.lib.libusb_bulk_transfer(self.handle, EP_IN, buf, 512, ctypes.byref(got), min(rem_ms, 200))
            if rc == 0 and got.value > 0:
                self.rx_stream.extend(bytes(buf[:got.value]))
            elif rc not in (0, -7):
                raise RuntimeError(f"USB Bulk IN failed: rc={rc}")
        raise TimeoutError(f"No valid SMD1 reply received within {timeout_s:.2f}s")

    def exchange_smd1(self, cmd_type: int, seq: int, payload: bytes = b"", timeout_s: float = 3.0):
        frame = encode_smd1(cmd_type, seq, payload)
        t0 = time.perf_counter()
        self.send_bytes(frame)
        rcmd, rseq, rpay = self.recv_smd1(timeout_s=timeout_s)
        return rcmd, rseq, rpay, (time.perf_counter() - t0) * 1000.0


# ============================================================================
# CLI Operations (`--self-test`, `--info`, `--toc`, `--bar0-read`, `--dump-bar0`, `--power-off`)
# ============================================================================

def run_self_test() -> int:
    tests = []

    # 1. CRC-16-CCITT & SMD1 magic disjointness
    assert crc16_ccitt(b"123456789") == 0x29B1
    assert crc16_ccitt(SMD1_MAGIC) == 0x6EDF
    assert SMD1_MAGIC not in (b"SN", b"WF", b"\xbe\x50")
    tests.append("SMD1 CRC-16-CCITT ('123456789'==0x29B1, 'MD'==0x6EDF) & disjointness")

    # 2. SMD1 encode/decode + noisy stream resync + CRC corruption rejection
    req = encode_smd1(MD_CMD_BAR0_RD, 11, struct.pack("<I", 0x10))
    assert decode_smd1(req) == (MD_CMD_BAR0_RD, 11, struct.pack("<I", 0x10))
    noisy = bytearray(b"MODEM PCIE0 MD_NOISE \x57\x46\x01\x00" + req + b"TAIL")
    assert extract_smd1_from_stream(noisy) == (MD_CMD_BAR0_RD, 11, struct.pack("<I", 0x10))
    assert bytes(noisy) == b"TAIL"
    bad = bytearray(req)
    bad[-1] ^= 0x33
    try:
        decode_smd1(bytes(bad))
        raise AssertionError("Should reject bad CRC")
    except ValueError:
        pass
    tests.append("SMD1 framing encode/decode, stream resync & CRC rejection")

    # 3. Exynos 5400 BOOT_STAGE_5400 decoder
    assert decode_boot_stage(0x0000)["class_name"] == "ROM_IDLE"
    assert decode_boot_stage(0x0001)["class_name"] == "ROM_START"
    assert decode_boot_stage(0x001F)["class_name"] == "PCI_LINKUP"
    assert decode_boot_stage(0x007F)["class_name"] == "CP_BOOT_WAIT_DB"
    assert decode_boot_stage(0x0FFF)["class_name"] == "STAGE1_PBL_DL"
    assert decode_boot_stage(0x3FFF)["class_name"] == "STAGE2_BL1_DONE"
    assert decode_boot_stage(0xFFFF)["class_name"] == "BOOT_STAGE_DONE"
    assert not decode_boot_stage(0xFFFFFFFF)["valid"]
    tests.append("Exynos 5400 BOOT_STAGE_5400 classification (ROM..DONE + BOOT_FAIL)")

    # 4. SBD 2 MiB SHMEM cage layout + 20B sbd_rb_desc + 24B Stage 1 boot header
    for rid in range(len(SBD_REGION_OFFSETS)):
        addr = sbd_layout_addr(MODEM_DMA_BASE, rid)
        assert MODEM_DMA_BASE <= addr < MODEM_DMA_END
    assert sbd_layout_addr(MODEM_DMA_BASE, 3) == 0x84200F0C
    assert sbd_layout_addr(MODEM_DMA_BASE, 8) == 0x84280000
    assert sbd_layout_addr(MODEM_DMA_BASE, 10) == 0
    rb = build_sbd_rb_desc_20b(EXYNOS_CH_ID_FMT_0, 0, 1, 32, 2048)
    assert len(rb) == 20 and struct.unpack("<HHHHIHHHH", rb) == (245, 0, 0, 1, 2, 32, 1, 2048, 0)
    b1 = build_boot_stage1_hdr_24b(0x84280000, 0x18000, 0x0001)
    assert len(b1) == 24 and struct.unpack("<6I", b1) == (0x84280000, 0, 0x18000, 1, 0xBDBD, 0xCAFE)
    tests.append("SBD 2 MiB SHMEM layout (0x84200000), 20B sbd_rb_desc & 24B Stage 1 hdr")

    # 5. Exynos/SIT request/response framing
    sit_req = build_sit_req_20b(0, 0x0042)
    assert len(sit_req) == 20 and struct.unpack_from("<HHHHBB", sit_req, 0) == (0xABCD, 0x42, 0xC000, 20, 245, 0x42)
    assert struct.unpack_from("<HBBHH", sit_req, 12) == (SIT_GET_BASEBAND_VERSION, 0, 0, 0x42, 0)
    sit_rep = build_sit_resp(SIT_GET_BASEBAND_VERSION, 0x42, 0, b"S5400-EL2")
    assert len(sit_rep) == 29 and sit_rep[20:] == b"S5400-EL2"
    tests.append("Exynos/SIT 12B link + 8B RCM request/response framing")

    # 6. MD_ACK_INFO (56 B) & MD_ACK_TOC_INFO decode + table formatting
    info_pay = struct.pack(
        "<7Q",
        0x0100000000000059,
        0x06111000A5A5144D,
        0x0001000040000000,
        0x0000000000000000,
        0x000000000000007F,
        0x0000000200000002,
        0x8004000000000200,
    )
    info = decode_md_info_ack(info_pay)
    assert info["vid"] == 0x144D and info["did"] == 0xA5A5 and info["ltssm"] == 0x11
    assert info["boot_decoded"]["class_name"] == "CP_BOOT_WAIT_DB"
    toc_pay = struct.pack("<HH", 4, 1) + struct.pack("<6I", 0, 0x200, 0x0, 0x18000, 0x12345678, 0) \
            + struct.pack("<6I", 1, 0x20000, 0x40000000, 0x3800000, 0x9ABCDEF0, 0)
    toc = decode_md_toc_ack(toc_pay)
    assert toc["toc_count"] == 4 and len(toc["entries"]) == 2 and toc["entries"][0]["name"] == "BOOT"
    assert "MAIN" in format_toc_table(toc)
    tests.append("SMD1 MD_ACK_INFO (56B) & MD_ACK_TOC_INFO decode + table format")

    for i, name in enumerate(tests, 1):
        print(f"  [PASS {i}/{len(tests)}] {name}")
    print(f"ALL {len(tests)}/{len(tests)} Silo Modem modem_ctl.py self-tests PASSED!")
    return 0


def cmd_info(link: SiloUsbModemLink, wake: bool) -> int:
    if wake:
        print("Sending 'M' over USB-C -> waking s5910 + S2MPU_HSI1 + Exynos 5400 PCIe0...", flush=True)
        link.send_bytes(b"M")
        time.sleep(0.7)
        link._drain_rx()
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_INFO, 1, b"")
    if rcmd != MD_ACK_INFO:
        print(f"ERROR: Expected MD_ACK_INFO (0x81), got 0x{rcmd:02x}", file=sys.stderr)
        return 1
    print_md_info(decode_md_info_ack(rpay), rtt_ms)
    return 0


def cmd_toc(link: SiloUsbModemLink) -> int:
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_TOC_INFO, 2, b"")
    if rcmd != MD_ACK_TOC_INFO:
        print(f"ERROR: Expected MD_ACK_TOC_INFO (0x83), got 0x{rcmd:02x}", file=sys.stderr)
        return 1
    print(f"=== modem_a TOC Table (SMD1 RTT={rtt_ms:.2f} ms) ===")
    print(format_toc_table(decode_md_toc_ack(rpay)))
    return 0


def cmd_bar0_read(link: SiloUsbModemLink, reg_off: int, seq: int = 3) -> int:
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_BAR0_RD, seq, struct.pack("<I", reg_off & 0xFFFFFFFF))
    if rcmd != MD_ACK_BAR0_RD or len(rpay) != 8:
        print(f"ERROR: Expected MD_ACK_BAR0_RD (0x82, 8B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    roff, rval = struct.unpack("<II", rpay)
    note = f"  ({MSI_REG_NAMES[roff]})" if roff in MSI_REG_NAMES else ""
    if roff == 0x10:
        note += f" [{decode_boot_stage(rval)['class_name']}]"
    print(f"BAR0[+0x{roff:04x}] = 0x{rval:08x}  ({rtt_ms:.2f} ms){note}")
    return 0


def cmd_dump_bar0(link: SiloUsbModemLink, count: int) -> int:
    print(f"=== Exynos 5400 BAR0 Live Dump ({count} x u32) ===")
    for i in range(count):
        rc = cmd_bar0_read(link, i * 4, seq=(0x10 + i) & 0xFF)
        if rc != 0:
            return rc
    return 0


def cmd_power_off(link: SiloUsbModemLink) -> int:
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_POWER_OFF, 0xFE, b"")
    if rcmd != MD_ACK_POWER_OFF or len(rpay) != 8:
        print(f"ERROR: Expected MD_ACK_POWER_OFF (0x84, 8B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    status, s2mpu_lock = struct.unpack("<II", rpay)
    print(f"MODEM POWER OFF ACK ({rtt_ms:.2f} ms): status=0x{status:08x}  s2mpuLock=0x{s2mpu_lock:08x}")
    return 0 if status == 0 else 1


def main() -> int:
    ap = argparse.ArgumentParser(description="Silo EL2 Exynos 5400 5G Modem Inspector (SMD1 over USB-C)")
    ap.add_argument("--self-test", action="store_true", help="Run offline SMD1 / Boot Stage / SBD / SIT unit tests")
    ap.add_argument("--info", action="store_true", help="Query Exynos 5400 SPMI/SIM/PCIe0/BAR/boot_stage/S2MPU/TOC info")
    ap.add_argument("--wake", action="store_true", help="Send 'M' to wake Exynos 5400 PCIe0 before --info")
    ap.add_argument("--toc", action="store_true", help="Fetch parsed modem_a Samsung TOC entries")
    ap.add_argument("--bar0-read", metavar="OFF_HEX", help="Peek single 32-bit Exynos 5400 BAR0 register")
    ap.add_argument("--dump-bar0", type=int, metavar="COUNT", help="Dump COUNT consecutive 32-bit BAR0 registers")
    ap.add_argument("--power-off", action="store_true", help="Cleanly power off Exynos 5400 & lock S2MPU_HSI1 DENY ALL")
    ap.add_argument("--timeout", type=float, default=10.0, help="USB open timeout seconds")
    args = ap.parse_args()

    if args.self_test:
        return run_self_test()

    if not (args.info or args.toc or args.bar0_read is not None or args.dump_bar0 is not None or args.power_off):
        ap.print_help()
        return 1

    link = SiloUsbModemLink()
    link.open(timeout_s=args.timeout)
    try:
        rc = 0
        if args.info:
            rc |= cmd_info(link, wake=args.wake)
        if args.toc:
            rc |= cmd_toc(link)
        if args.bar0_read is not None:
            rc |= cmd_bar0_read(link, int(args.bar0_read, 0))
        if args.dump_bar0 is not None:
            rc |= cmd_dump_bar0(link, args.dump_bar0)
        if args.power_off:
            rc |= cmd_power_off(link)
        return rc
    finally:
        link.close()


if __name__ == "__main__":
    raise SystemExit(main())
