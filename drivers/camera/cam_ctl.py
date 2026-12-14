#!/usr/bin/env python3
"""Silo EL2 Live Camera Inspector & RAW10 Frame Dumper (`SCM1` over USB-C 18d1:5110).

Zero pip dependencies — uses macOS libusb-1.0 via ctypes (`EP1 OUT 0x01`, `EP1 IN 0x81`).
Speaks the `SCM1` (`0x43 0x4D`, "CM") binary protocol implemented in `drivers/camera/SiloCameraSensor.lean`,
cleanly disjoint from `SBP1` (`0xBE 0x50`), `SNT1` (`0x53 0x4E`), `SWF1` (`0x57 0x46`), and `SMD1` (`0x4D 0x44`).

Usage:
  python3 cam_ctl.py --self-test
  python3 cam_ctl.py --probe
  python3 cam_ctl.py --stream rear [--colorbar] [--cphy] [--auto-phy] [--2lane] [--low-rate]
  python3 cam_ctl.py --stream front [--colorbar] [--cphy] [--auto-phy] [--2lane] [--low-rate] [--golden-cphy]
  python3 cam_ctl.py --stream uw [--colorbar] [--golden-cphy]
  python3 cam_ctl.py --rear-uw [--colorbar] [--save-png uw.png]
  python3 cam_ctl.py --scan-uw [--colorbar]
  python3 cam_ctl.py --reg-rd rear|front|uw 0x0000 2
  python3 cam_ctl.py --reg-wr front 0x0600 0x0002 2
  python3 cam_ctl.py --ispfe-rd 0x1c320000 64 [--nonzero-only]
  python3 cam_ctl.py --ispfe-wr 0x1c320400 0x00000001
  python3 cam_ctl.py --dump-frame out.raw [--save-png out.png] [--raw-fmt raw10|raw16] [--bayer bggr]
  python3 cam_ctl.py --capture-png live.png [--colorbar] [--raw-fmt raw10|raw16] [--bayer bggr]
  python3 cam_ctl.py --save-png out.png [--raw-in in.raw] [--raw-fmt raw10|raw16] [--bayer bggr]
  python3 cam_ctl.py --sweep-cphy [--settles 0x04,0x08,0x0c,0x10,0x18,0x20,0x30] [--cals 0,1,2,3]
"""
import argparse
import ctypes
import math
import os
import struct
import sys
import time
import zlib

# Silo EL2 High-Speed USB-C Bulk Gadget (SiloUsb.lean)
VID = 0x18D1
PID = 0x5110
EP_OUT = 0x01
EP_IN = 0x81

# SCM1 Framing Constants (must match drivers/camera/SiloCameraSensor.lean bit-for-bit)
SCM1_MAGIC = b"CM"          # 0x43, 0x4D
SCM1_HEADER_LEN = 8
SCM1_MAX_DUMP_CHUNK = 480
SCM1_MAX_PAYLOAD = 496
SCM1_MAX_FRAME = 512

CM_CMD_PROBE = 1
CM_CMD_STREAM = 2
CM_CMD_REG_RD = 3
CM_CMD_REG_WR = 4
CM_CMD_DUMP_FRAME = 5
CM_CMD_SWEEP_CPHY = 6
CM_CMD_CSIS_RD = 7
CM_CMD_CSIS_WR = 8

CM_ACK_PROBE = 0x81
CM_ACK_STREAM = 0x82
CM_ACK_REG_RD = 0x83
CM_ACK_REG_WR = 0x84
CM_ACK_DUMP_FRAME = 0x85
CM_ACK_SWEEP_CPHY = 0x86
CM_ACK_CSIS_RD = 0x87
CM_ACK_CSIS_WR = 0x88

DEFAULT_RAW10_BYTES = 640 * 5 // 4 * 480  # 384,000 B (640x480 packed RAW10, 800 B/row)
DEFAULT_RAW16_BYTES = 640 * 2 * 480       # 614,400 B (640x480 unpacked 16-bit RAW10, 1280 B/row)


# ============================================================================
# CRC-16-CCITT & SCM1 Codec (Bit-Identical to SiloCameraSensor.lean)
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


def encode_scm1(cmd_type: int, seq: int, payload: bytes = b"") -> bytes:
    if len(payload) > SCM1_MAX_PAYLOAD:
        raise ValueError(f"SCM1 payload {len(payload)} exceeds max {SCM1_MAX_PAYLOAD}")
    prefix = struct.pack("<2sBBH", SCM1_MAGIC, cmd_type & 0xFF, seq & 0xFF, len(payload))
    crc = crc16_ccitt(prefix + payload)
    return prefix + struct.pack("<H", crc) + payload


def decode_scm1(frame: bytes):
    if len(frame) < SCM1_HEADER_LEN or len(frame) > SCM1_MAX_FRAME:
        raise ValueError(f"Invalid SCM1 length {len(frame)}")
    magic, cmd, seq, plen, rx_crc = struct.unpack("<2sBBHH", frame[:SCM1_HEADER_LEN])
    if magic != SCM1_MAGIC:
        raise ValueError(f"Bad SCM1 magic {magic!r}")
    if SCM1_HEADER_LEN + plen != len(frame):
        raise ValueError(f"SCM1 len mismatch: hdr={plen} actual={len(frame) - SCM1_HEADER_LEN}")
    calc = crc16_ccitt(frame[:6] + frame[SCM1_HEADER_LEN:])
    if calc != rx_crc:
        raise ValueError(f"SCM1 CRC-16 mismatch: rx=0x{rx_crc:04x} calc=0x{calc:04x}")
    return cmd, seq, frame[SCM1_HEADER_LEN:]


def extract_scm1_from_stream(buf: bytearray):
    valid_cmds = {
        CM_CMD_PROBE, CM_CMD_STREAM, CM_CMD_REG_RD, CM_CMD_REG_WR, CM_CMD_DUMP_FRAME,
        CM_CMD_SWEEP_CPHY, CM_CMD_CSIS_RD, CM_CMD_CSIS_WR,
        CM_ACK_PROBE, CM_ACK_STREAM, CM_ACK_REG_RD, CM_ACK_REG_WR, CM_ACK_DUMP_FRAME,
        CM_ACK_SWEEP_CPHY, CM_ACK_CSIS_RD, CM_ACK_CSIS_WR,
    }
    while True:
        idx = buf.find(SCM1_MAGIC)
        if idx < 0:
            if len(buf) > 0 and buf[-1] == SCM1_MAGIC[0]:
                del buf[:-1]
            else:
                buf.clear()
            return None
        if idx > 0:
            del buf[:idx]
        if len(buf) < SCM1_HEADER_LEN:
            return None
        _, cmd, seq, plen, rx_crc = struct.unpack("<2sBBHH", buf[:SCM1_HEADER_LEN])
        if cmd not in valid_cmds or plen > SCM1_MAX_PAYLOAD:
            del buf[:1]
            continue
        need = SCM1_HEADER_LEN + plen
        if len(buf) < need:
            return None
        cand = bytes(buf[:need])
        if crc16_ccitt(cand[:6] + cand[SCM1_HEADER_LEN:]) != rx_crc:
            del buf[:1]
            continue
        del buf[:need]
        return cmd, seq, cand[SCM1_HEADER_LEN:]


# ============================================================================
# Decoders & Formatting Helpers
# ============================================================================

def sensor_sel_id(name: str) -> int:
    s = name.strip().lower()
    if s in ("rear", "0", "gnk", "s5kgnk"):
        return 0
    if s in ("front", "1", "imx858", "taotie"):
        return 1
    if s in ("uw", "rear-uw", "rear_uw", "ultrawide", "taotie-uw", "2"):
        return 2
    raise ValueError(f"Unknown sensor {name!r} (use 'rear', 'front', or 'uw')")


def decode_sensor_probe_word(w: int) -> dict:
    return {
        "ok": bool(w >> 63),
        "rev": (w >> 48) & 0xFF,
        "frame_count": (w >> 40) & 0xFF,
        "mode_select": (w >> 32) & 0xFF,
        "model_id": (w >> 16) & 0xFFFF,
        "x_out": w & 0xFFFF,
    }


def decode_stream_word(w: int) -> dict:
    streaming = bool(w >> 63)
    if not streaming and (w & 0xFFFF) == 0xBAD0:
        return {
            "streaming": False,
            "write_fail": True,
            "fail_step": (w >> 48) & 0xFF,
            "fail_reg": (w >> 16) & 0xFFFF,
            "raw": w,
        }
    return {
        "streaming": streaming,
        "write_fail": False,
        "fc_after": (w >> 48) & 0xFF,
        "fc_before": (w >> 40) & 0xFF,
        "mode_select": (w >> 32) & 0xFF,
        "out_w": (w >> 16) & 0xFFFF,
        "out_h": w & 0xFFFF,
        "raw": w,
    }


def decode_phy_status_bits(phy: int) -> str:
    """Pretty-print Exynos CSIS v8.1 PHY_STATUS[7:0]: bit0=CLK_STOP(LP11), bits[7:4]=DAT3..0_STOP(LP11)."""
    clk = "LP11" if (phy & 0x01) else "HS"
    lanes = "".join(str(i) for i in range(4) if ((phy >> (4 + i)) & 1) == 0)
    return f"0x{phy:02x}(CLK={clk},DAT_HS=[{lanes or 'none'}])"


def decode_csis_diag_port(w: int) -> dict:
    """Decode `silo_cam_csis_diag_port(csisIdx)` packed u64:
    `(intSrc0_lo16 << 48) | (intSrc1_lo16 << 32) | (fsFe_lo16 << 16) | (frmCnt8 << 8) | phyStatus8`.
    """
    int_src0 = (w >> 48) & 0xFFFF
    int_src1 = (w >> 32) & 0xFFFF
    fs_fe = (w >> 16) & 0xFFFF
    frm_cnt = (w >> 8) & 0xFF
    phy = w & 0xFF
    flags = []
    if fs_fe & 0x00FF:
        flags.append(f"FS=0x{fs_fe & 0xFF:02x}")
    if (fs_fe >> 8) & 0xFF:
        flags.append(f"FE=0x{(fs_fe >> 8) & 0xFF:02x}")
    if int_src0 & 0x0001:
        flags.append("ERR_ID")
    if int_src0 & 0x0002:
        flags.append("ERR_CRC")
    if int_src0 & 0x0004:
        flags.append("ERR_ECC")
    if int_src0 & 0x0008:
        flags.append("ERR_WRONG_CFG")
    if int_src0 & 0x0010:
        flags.append("ERR_OVER")
    if int_src0 & 0x0F00:
        flags.append(f"ERR_LOST_FE(0x{(int_src0 >> 8) & 0xF:x})")
    if int_src0 & 0xF000:
        flags.append(f"ERR_LOST_FS(0x{(int_src0 >> 12) & 0xF:x})")
    if int_src1 & 0x000F:
        flags.append(f"ERR_SOT_HS(0x{int_src1 & 0xF:x})")
    if int_src1 & 0x00F0:
        flags.append(f"ERR_SOT_SYNC(0x{(int_src1 >> 4) & 0xF:x})")
    if int_src1 & 0x0F00:
        flags.append(f"ERR_ESC(0x{(int_src1 >> 8) & 0xF:x})")
    if int_src1 & 0xF000:
        flags.append(f"ERR_CTRL(0x{(int_src1 >> 12) & 0xF:x})")
    return {
        "raw": w,
        "int_src0": int_src0,
        "int_src1": int_src1,
        "fs_fe": fs_fe,
        "frm_cnt": frm_cnt,
        "phy_status": phy,
        "clk_hs": (phy & 0x01) == 0,
        "dat_hs_mask": (~(phy >> 4)) & 0x0F,
        "flags": flags,
    }


def format_csis_diag_port(w: int) -> str:
    d = decode_csis_diag_port(w)
    fstr = ",".join(d["flags"]) if d["flags"] else "none"
    return (
        f"INT0=0x{d['int_src0']:04x} INT1=0x{d['int_src1']:04x} FSFE=0x{d['fs_fe']:04x} "
        f"FCNT={d['frm_cnt']} PHY={decode_phy_status_bits(d['phy_status'])} [{fstr}]"
    )


def decode_csis_activity(w: int) -> dict:
    ports = (0, 1, 2, 3, 5, 7)
    phy = {p: (w >> (i * 8)) & 0xFF for i, p in enumerate(ports)}
    return {
        "raw": w,
        "active_port": (w >> 56) & 0xFF,
        "active_mask": (w >> 48) & 0xFF,
        "phy_status": phy,
    }


def decode_ack_probe(payload: bytes) -> dict:
    if len(payload) != 48:
        raise ValueError(f"Expected 48-byte CM_ACK_PROBE payload, got {len(payload)}")
    rails, slg, pd_ispfe, rear_w, front_w, csis_act = struct.unpack("<6Q", payload)
    return {
        "rails": rails,
        "slg": slg,
        "pd_ispfe": pd_ispfe,
        "rear": decode_sensor_probe_word(rear_w),
        "front": decode_sensor_probe_word(front_w),
        "csis_act": decode_csis_activity(csis_act),
        "csis_diag": decode_csis_diag_port(csis_act),
    }


def decode_ack_stream(payload: bytes) -> dict:
    if len(payload) != 48:
        raise ValueError(f"Expected 48-byte CM_ACK_STREAM payload, got {len(payload)}")
    mclk, stream_w, csis_init, csis_poll, csis_act, wdma_bytes = struct.unpack("<6Q", payload)
    return {
        "mclk": mclk,
        "stream": decode_stream_word(stream_w),
        "csis_init": csis_init,
        "csis_poll": csis_poll,
        "csis_act": decode_csis_activity(csis_act),
        "csis_diag": decode_csis_diag_port(csis_act),
        "wdma_bytes": wdma_bytes,
    }


def print_probe(info: dict, rtt_ms: float) -> None:
    r, f, a = info["rear"], info["front"], info["csis_act"]
    phy_str = " ".join(f"p{k}=0x{v:02x}" for k, v in a["phy_status"].items())
    print(f"=== Silo Camera Live Hardware Probe (SCM1 RTT={rtt_ms:.2f} ms) ===")
    print(f"  S2MPG15 Rails     : 0x{info['rails']:016x}")
    print(f"  SLG51002 PMIC     : 0x{info['slg']:016x}")
    print(f"  pd_ispfe / CSIS0  : 0x{info['pd_ispfe']:016x}")
    print(f"  Rear S5KGNK       : ok={int(r['ok'])} model=0x{r['model_id']:04x} rev=0x{r['rev']:02x} "
          f"mode={r['mode_select']} fc=0x{r['frame_count']:02x} xOut={r['x_out']}")
    print(f"  Front IMX858      : ok={int(f['ok'])} model=0x{f['model_id']:04x} rev=0x{f['rev']:02x} "
          f"mode={f['mode_select']} fc=0x{f['frame_count']:02x} xOut={f['x_out']}")
    print(f"  CSIS 6-Port PHY   : active=0x{a['active_port']:02x} [{phy_str}]")
    if a["raw"] != 0 and (a["raw"] & 0xFFFF_FFFF_FFFF) != 0xF1F1_F1F1_F1F1:
        print(f"  CSIS6 Diag View   : {format_csis_diag_port(a['raw'])}")


def print_stream(info: dict, label: str, rtt_ms: float) -> None:
    st = info["stream"]
    a = info["csis_act"]
    poll = info["csis_poll"]
    poll_phy = (poll >> 12) & 0xFF
    poll_flags = (poll >> 56) & 0xFF
    phy_str = " ".join(f"p{k}=0x{v:02x}" for k, v in a["phy_status"].items())
    print(f"=== Silo Camera Live Stream [{label}] (SCM1 RTT={rtt_ms:.1f} ms) ===")
    print(f"  MCLK (CMU_TOP)    : 0x{info['mclk']:016x} (gat=0x{(info['mclk']>>32)&0xFFFFFFFF:08x} "
          f"func={(info['mclk']>>16)&0xF} qch=0x{info['mclk']&0xFFFF:04x})")
    if st["write_fail"]:
        print(f"  Sensor Stream     : WRITE NACK at step={st['fail_step']} reg=0x{st['fail_reg']:04x} (raw=0x{st['raw']:016x})")
    else:
        print(f"  Sensor Stream     : streaming={int(st['streaming'])} mode={st['mode_select']} "
              f"FC: 0x{st['fc_before']:02x} -> 0x{st['fc_after']:02x}  {st['out_w']}x{st['out_h']} RAW10")
    print(f"  CSIS Init / Poll  : init=0x{info['csis_init']:016x}  poll=0x{poll:016x} "
          f"(flags=0x{poll_flags:02x}, PHY={decode_phy_status_bits(poll_phy)})")
    print(f"  CSIS 6-Port PHY   : active=0x{a['active_port']:02x} [{phy_str}]")
    print(f"  CSIS6 Diag View   : {format_csis_diag_port(a['raw'])}")
    print(f"  WDMA Captured     : {info['wdma_bytes']} non-zero bytes @ 0x84600000")


# ============================================================================
# macOS libusb-1.0 Transport (Zero Pip Deps)
# ============================================================================

class SiloUsbCamLink:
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

    def recv_scm1(self, timeout_s: float = 5.0):
        buf = (ctypes.c_ubyte * 512)()
        deadline = time.monotonic() + timeout_s
        while time.monotonic() < deadline:
            res = extract_scm1_from_stream(self.rx_stream)
            if res is not None:
                return res
            rem_ms = max(20, int((deadline - time.monotonic()) * 1000))
            got = ctypes.c_int(0)
            rc = self.lib.libusb_bulk_transfer(self.handle, EP_IN, buf, 512, ctypes.byref(got), min(rem_ms, 200))
            if rc == 0 and got.value > 0:
                self.rx_stream.extend(bytes(buf[:got.value]))
            elif rc not in (0, -7):
                raise RuntimeError(f"USB Bulk IN failed: rc={rc}")
        raise TimeoutError(f"No valid SCM1 reply received within {timeout_s:.2f}s")

    def exchange_scm1(self, cmd_type: int, seq: int, payload: bytes = b"", timeout_s: float = 5.0):
        frame = encode_scm1(cmd_type, seq, payload)
        t0 = time.perf_counter()
        self.send_bytes(frame)
        rcmd, rseq, rpay = self.recv_scm1(timeout_s=timeout_s)
        return rcmd, rseq, rpay, (time.perf_counter() - t0) * 1000.0


# ============================================================================
# Pure-Python Zero-Dep MIPI RAW10 -> 24-bit RGB PNG Decoder & MIPI Reg Decode
# ============================================================================

STREAM_FLAG_CPHY = 0x10
STREAM_FLAG_AUTO_PHY = 0x20
STREAM_FLAG_2LANE = 0x40
STREAM_FLAG_LOW_RATE = 0x80

def is_imx858_sensor(name: str) -> bool:
    return sensor_sel_id(name) in (1, 2)


def pack_csis_diag_word(int0: int, int1: int, fs: int, fe: int, fcnt: int, phy_st: int) -> int:
    """Inverse of `decode_csis_diag_port` matching `SiloCameraCsis.lean:packCsisDiagPort`."""
    w0 = int0 & 0xFFFF
    sot8 = (int0 >> 16) & 0xFF
    pte = ((int0 >> 24) & 1) << 7
    w1 = (((int1 & 0x7F) | pte) << 8) | sot8
    fsfe = ((fe & 0xFF) << 8) | (fs & 0xFF)
    return (w0 << 48) | (w1 << 32) | (fsfe << 16) | ((fcnt & 0xFF) << 8) | (phy_st & 0xFF)


def csis_port_is_active(diag: dict) -> bool:
    """True if a CSIS link shows HS transition, FS/FE, frame counter, or CSI-2 errors."""
    return (
        diag["clk_hs"]
        or diag["dat_hs_mask"] != 0
        or diag["fs_fe"] != 0
        or diag["frm_cnt"] > 0
        or diag["int_src0"] != 0
        or diag["int_src1"] != 0
    )


def format_csis_scan_row(port: int, diag: dict) -> str:
    tag = "  <-- LOCK!" if is_csis_locked(diag) else ("  <-- ACTIVE" if csis_port_is_active(diag) else "")
    fstr = ",".join(diag["flags"]) if diag["flags"] else "none"
    return (
        f"  CSIS{port} (0x{CSIS_LINK_BASE0 + port * CSIS_LINK_STRIDE:08x}) | "
        f"0x{diag['int_src0']:04x} | 0x{diag['int_src1']:04x} | "
        f"0x{diag['fs_fe']:04x} | {diag['frm_cnt']:4d} | "
        f"{decode_phy_status_bits(diag['phy_status'])} | {fstr}{tag}"
    )


# Front 42 MP selfie (Taotie) & Rear 48 MP Ultra-Wide (Taotie-UW) hardware constants
TAOTIE_HSI2C3_BASE = 0x108A0000
TAOTIE_UW_HSI2C2_BASE = 0x10890000
TAOTIE_I2C_ADDR = 0x1A
SENSOR_SEL_REAR_UW = 2
CSIS_LINK_BASE0 = 0x1C040000
CSIS_LINK_STRIDE = 0x10000
TAOTIE_REG_SONY_MODEL_ID = 0x0016
TAOTIE_REG_S5K_MODEL_ID = 0x0000
TAOTIE_REG_MODE_SELECT = 0x0100
TAOTIE_CHIP_ID_IMX858 = 0x0858

# AWB Q8 / AE / Snapshot Metadata constants (must match SiloCameraDebayer.lean & SiloCameraOps.lean)
AWB_GAIN_MIN_Q8 = 192
AWB_GAIN_UNITY_Q8 = 256
AWB_GAIN_MAX_Q8 = 512
AE_EXP_MIN = 16
AE_EXP_MAX = 4096
AE_SCALE_MIN_Q8 = 128
AE_SCALE_MAX_Q8 = 512
SNAP_META_MAGIC = 0x53
SNAP_META_VERSION = 1
SNAP_META_DIM_MAX = 0x3FFF
SNAP_FLAG_AWB_PRESENT = 0x1
SNAP_FLAG_DIM_CLAMPED = 0x2
SNAP_FLAG_RAW10 = 0x4


def is_forbidden_camera_reg(addr: int) -> bool:
    return (
        (0x1C000000 <= addr <= 0x1C01FFFF)
        or (0x1C140000 <= addr <= 0x1C1FFFFF)
        or (0x1C320000 <= addr <= 0x1C32FFFF)
    )


def pack_front_probe(ok: int, is_sony: int, reg_addr: int, chip_id: int) -> int:
    return (
        ((1 if ok else 0) << 63)
        | ((1 if is_sony else 0) << 62)
        | ((reg_addr & 0xFFFF) << 16)
        | (chip_id & 0xFFFF)
    )


def decode_front_probe(word: int) -> dict:
    return {
        "ok": bool((word >> 63) & 1),
        "is_sony": bool((word >> 62) & 1),
        "reg_addr": (word >> 16) & 0xFFFF,
        "chip_id": word & 0xFFFF,
    }


def awb_compute_gains_q8(avg_r: int, avg_g: int, avg_b: int) -> int:
    def ch_gain(avg_c: int) -> int:
        if avg_c == 0 or avg_g == 0:
            return AWB_GAIN_UNITY_Q8
        q = (avg_g << 8) // avg_c
        return max(AWB_GAIN_MIN_Q8, min(AWB_GAIN_MAX_Q8, q))

    gain_r = ch_gain(avg_r & 0xFFFFFFFF)
    gain_b = ch_gain(avg_b & 0xFFFFFFFF)
    return (gain_r << 32) | (AWB_GAIN_UNITY_Q8 << 16) | gain_b


def ae_step_clamped(luma_avg: int, target_luma: int, cur_exp: int) -> int:
    if target_luma == 0:
        return AE_EXP_MIN
    exp_c = max(AE_EXP_MIN, min(AE_EXP_MAX, cur_exp & 0xFFFFFFFF))
    if luma_avg == 0:
        scale_q8 = AE_SCALE_MAX_Q8
    else:
        scale_q8 = max(AE_SCALE_MIN_Q8, min(AE_SCALE_MAX_Q8, (target_luma << 8) // luma_avg))
    return max(AE_EXP_MIN, min(AE_EXP_MAX, (exp_c * scale_q8) >> 8))


def snap_pack_meta(width: int, height: int, sensor_id: int, awb_gains_lo: int) -> int:
    clamped = width > SNAP_META_DIM_MAX or height > SNAP_META_DIM_MAX
    w = min(width, SNAP_META_DIM_MAX)
    h = min(height, SNAP_META_DIM_MAX)
    flags = (
        SNAP_FLAG_RAW10
        | (SNAP_FLAG_AWB_PRESENT if (awb_gains_lo & 0xFFFFFFFF) != 0 else 0)
        | (SNAP_FLAG_DIM_CLAMPED if clamped else 0)
    )
    return (
        (SNAP_META_MAGIC << 56)
        | (SNAP_META_VERSION << 52)
        | ((flags & 0xF) << 48)
        | ((sensor_id & 0xF) << 44)
        | ((w & SNAP_META_DIM_MAX) << 30)
        | ((h & SNAP_META_DIM_MAX) << 16)
        | (awb_gains_lo & 0xFFFF)
    )


def snap_unpack_meta(meta: int) -> dict:
    return {
        "magic": (meta >> 56) & 0xFF,
        "version": (meta >> 52) & 0xF,
        "flags": (meta >> 48) & 0xF,
        "sensor_id": (meta >> 44) & 0xF,
        "width": (meta >> 30) & SNAP_META_DIM_MAX,
        "height": (meta >> 16) & SNAP_META_DIM_MAX,
        "awb_lo16": meta & 0xFFFF,
    }


def decode_mipi_regs_dump(word: int) -> dict:
    """Decode `silo_cam_sensor_dump_mipi_regs(sensorSel)` packed u64."""
    return {
        "ok": bool(word & (1 << 63)),
        "ok_mask": (word >> 56) & 0x3F,
        "fc": (word >> 48) & 0xFF,
        "link_rate_mbps": (word >> 32) & 0xFFFF,
        "phy_ctrl": (word >> 24) & 0xFF,
        "lane_mode": (word >> 16) & 0xFF,
        "sig_mode": (word >> 8) & 0xFF,
        "mode_sel": word & 0xFF,
    }


def unpack_raw10_to_u8_plane(raw: bytes, width: int = 640, height: int = 480) -> bytes:
    """Unpack MIPI CSI-2 packed RAW10 (5 bytes -> 4 pixels) into an 8-bit plane (width * height)."""
    if width % 4 != 0:
        raise ValueError(f"RAW10 width must be a multiple of 4, got {width}")
    row_bytes = (width * 5) // 4
    expected = row_bytes * height
    if len(raw) < expected:
        raw = raw + bytes(expected - len(raw))
    out = bytearray(width * height)
    dst = 0
    for y in range(height):
        src = y * row_bytes
        for _ in range(0, width, 4):
            # MIPI RAW10: bytes 0..3 are MSBs [9:2] of pixels 0..3; byte 4 holds LSBs [1:0]
            out[dst] = raw[src]
            out[dst + 1] = raw[src + 1]
            out[dst + 2] = raw[src + 2]
            out[dst + 3] = raw[src + 3]
            src += 5
            dst += 4
    return bytes(out)


def debayer_plane_to_rgb24(plane: bytes, width: int = 640, height: int = 480, bayer: str = "bggr") -> bytes:
    """Fast pure-Python 2x2-neighborhood Bayer -> RGB24 demosaic (supports bggr/rggb/grbg/gbrg)."""
    pat = bayer.lower()
    if pat not in ("bggr", "rggb", "grbg", "gbrg"):
        raise ValueError(f"Unsupported Bayer pattern: {bayer}")
    rgb = bytearray(width * height * 3)
    for y in range(0, height - 1, 2):
        row0 = y * width
        row1 = (y + 1) * width
        out0 = row0 * 3
        out1 = row1 * 3
        for x in range(0, width - 1, 2):
            p00 = plane[row0 + x]
            p01 = plane[row0 + x + 1]
            p10 = plane[row1 + x]
            p11 = plane[row1 + x + 1]
            if pat == "bggr":
                b, g, r = p00, (p01 + p10) >> 1, p11
            elif pat == "rggb":
                r, g, b = p00, (p01 + p10) >> 1, p11
            elif pat == "grbg":
                g, r, b = (p00 + p11) >> 1, p01, p10
            else:  # gbrg
                g, b, r = (p00 + p11) >> 1, p01, p10
            o0 = out0 + x * 3
            o1 = out1 + x * 3
            rgb[o0] = r; rgb[o0 + 1] = g; rgb[o0 + 2] = b
            rgb[o0 + 3] = r; rgb[o0 + 4] = g; rgb[o0 + 5] = b
            rgb[o1] = r; rgb[o1 + 1] = g; rgb[o1 + 2] = b
            rgb[o1 + 3] = r; rgb[o1 + 4] = g; rgb[o1 + 5] = b
    return bytes(rgb)


def _png_chunk(tag: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(tag + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)


def encode_rgb24_png(rgb: bytes, width: int, height: int) -> bytes:
    """Encode packed 24-bit RGB bytes into a valid PNG using only Python stdlib (zlib + struct)."""
    stride = width * 3
    if len(rgb) != stride * height:
        raise ValueError(f"Expected {stride * height} RGB bytes, got {len(rgb)}")
    scanlines = bytearray()
    for y in range(height):
        scanlines.append(0)  # filter type 0 (None)
        scanlines.extend(rgb[y * stride:(y + 1) * stride])
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)  # 8-bit truecolor RGB
    idat = zlib.compress(bytes(scanlines), level=6)
    return b"\x89PNG\r\n\x1a\n" + _png_chunk(b"IHDR", ihdr) + _png_chunk(b"IDAT", idat) + _png_chunk(b"IEND", b"")


def unpack_raw16_to_u8_plane(raw: bytes, width: int = 640, height: int = 480) -> bytes:
    """Unpack 16-bit LE RAW10/RAW16 (`width*2` B/row) to 8-bit plane (auto-scales LSB-10b `>>2` vs MSB-16b `>>8`)."""
    expected = width * 2 * height
    if len(raw) < expected:
        raw = raw + bytes(expected - len(raw))
    samples = struct.unpack_from(f"<{width * height}H", raw, 0)
    peak = max(samples) if samples else 0
    shift = 8 if peak > 1023 else 2
    return bytes((v >> shift) & 0xFF for v in samples)


def compute_plane_stats(plane: bytes) -> dict:
    """Compute min/max/mean/stddev/nonzero statistics over an 8-bit sensor plane."""
    n = len(plane)
    if n == 0:
        return {"min": 0, "max": 0, "mean": 0.0, "stddev": 0.0, "nonzero": 0}
    lo = min(plane)
    hi = max(plane)
    s = sum(plane)
    mean = s / n
    nz = sum(1 for b in plane if b != 0)
    var = sum((b - mean) ** 2 for b in plane) / n
    return {"min": lo, "max": hi, "mean": mean, "stddev": math.sqrt(var), "nonzero": nz}


def unpack_raw10_to_u10(raw: bytes, width: int = 1920, height: int = 1080):
    """Unpack MIPI CSI-2 packed RAW10 (5 bytes -> 4 10-bit pixels) preserving LSBs [1:0]."""
    from array import array
    if width % 4 != 0:
        raise ValueError(f"RAW10 width must be a multiple of 4, got {width}")
    row_bytes = (width * 5) // 4
    expected = row_bytes * height
    if len(raw) < expected:
        raw = raw + bytes(expected - len(raw))
    out = array("H", [0]) * (width * height)
    dst = 0
    for y in range(height):
        src = y * row_bytes
        for _ in range(0, width, 4):
            b0, b1, b2, b3, b4 = raw[src], raw[src + 1], raw[src + 2], raw[src + 3], raw[src + 4]
            out[dst] = (b0 << 2) | (b4 & 3)
            out[dst + 1] = (b1 << 2) | ((b4 >> 2) & 3)
            out[dst + 2] = (b2 << 2) | ((b4 >> 4) & 3)
            out[dst + 3] = (b3 << 2) | ((b4 >> 6) & 3)
            src += 5
            dst += 4
    return out


def repair_saturated_odd_seam_rows(samples, width: int, height: int) -> int:
    """Repair fixed IMX858 saturated odd-row seams (e.g. y=621,623 clamped ~848 while even neighbor is normal)."""
    bad_odd = []
    step = max(1, width // 64)
    for y in range(1, height, 2):
        odd_base = y * width
        ev_base = (y - 1) * width
        odd_avg = sum(samples[odd_base + x] for x in range(0, width, step)) / ((width + step - 1) // step)
        ev_avg = sum(samples[ev_base + x] for x in range(0, width, step)) / ((width + step - 1) // step)
        if odd_avg > 600.0 and ev_avg < 400.0:
            bad_odd.append(y)
    if not bad_odd:
        return 0
    bad_set = set(bad_odd)
    for y in bad_odd:
        prev_y = y - 2
        while prev_y >= 1 and prev_y in bad_set:
            prev_y -= 2
        next_y = y + 2
        while next_y < height and next_y in bad_set:
            next_y += 2
        dst = y * width
        if prev_y >= 1 and next_y < height:
            p0, p1 = prev_y * width, next_y * width
            for x in range(width):
                samples[dst + x] = (samples[p0 + x] + samples[p1 + x]) >> 1
        elif prev_y >= 1:
            p0 = prev_y * width
            samples[dst:dst + width] = samples[p0:p0 + width]
        elif next_y < height:
            p1 = next_y * width
            samples[dst:dst + width] = samples[p1:p1 + width]
    return len(bad_odd)


def debayer_u10_stretch_rgb24(samples, width: int, height: int, bayer: str = "rggb") -> tuple[bytes, dict]:
    """10-bit Bayer -> RGB24 with seam-row repair, black-pedestal subtraction, daylight WB & p1..p99 stretch."""
    pat = bayer.lower()
    if pat not in ("bggr", "rggb", "grbg", "gbrg"):
        raise ValueError(f"Unsupported Bayer pattern: {bayer}")
    repaired = repair_saturated_odd_seam_rows(samples, width, height)
    sub = sorted(v for v in samples[::64] if v != 0) or [0]
    p1 = sub[max(0, len(sub) // 100)]
    p50 = sub[len(sub) // 2]
    p99 = sub[min(len(sub) - 1, (len(sub) * 99) // 100)]
    ped = min(64, p1)
    pspan = max(1, p99 - ped)
    rgb = bytearray(width * height * 3)
    for y in range(0, height - 1, 2):
        row0 = y * width
        row1 = (y + 1) * width
        out0 = row0 * 3
        out1 = row1 * 3
        for x in range(0, width - 1, 2):
            p00 = samples[row0 + x]
            p01 = samples[row0 + x + 1]
            p10 = samples[row1 + x]
            p11 = samples[row1 + x + 1]
            if pat == "bggr":
                b, g, r = p00, (p01 + p10) >> 1, p11
            elif pat == "rggb":
                r, g, b = p00, (p01 + p10) >> 1, p11
            elif pat == "grbg":
                g, r, b = (p00 + p11) >> 1, p01, p10
            else:  # gbrg
                g, b, r = (p00 + p11) >> 1, p01, p10
            rr = (r - ped) * 2 if r > ped else 0
            gg = (g - ped) if g > ped else 0
            bb = ((b - ped) * 3) >> 1 if b > ped else 0
            rs = rr * 255 // pspan
            gs = gg * 255 // pspan
            bs = bb * 255 // pspan
            if rs > 255: rs = 255
            if gs > 255: gs = 255
            if bs > 255: bs = 255
            o0 = out0 + x * 3
            o1 = out1 + x * 3
            rgb[o0] = rs; rgb[o0 + 1] = gs; rgb[o0 + 2] = bs
            rgb[o0 + 3] = rs; rgb[o0 + 4] = gs; rgb[o0 + 5] = bs
            rgb[o1] = rs; rgb[o1 + 1] = gs; rgb[o1 + 2] = bs
            rgb[o1 + 3] = rs; rgb[o1 + 4] = gs; rgb[o1 + 5] = bs
    return bytes(rgb), {"p1": p1, "p50": p50, "p99": p99, "ped": ped, "repaired_rows": repaired}


def save_raw10_as_png(
    raw: bytes,
    out_png: str,
    width: int = 640,
    height: int = 480,
    bayer: str = "bggr",
    raw_fmt: str = "raw10",
    stretch: bool = False,
) -> tuple[int, dict]:
    """Decode MIPI RAW10 (`raw10`, 5B/4px) or unpacked 16-bit (`raw16`, 2B/px) into a 24-bit RGB PNG."""
    if raw_fmt == "raw16":
        plane = unpack_raw16_to_u8_plane(raw, width=width, height=height)
        stats = compute_plane_stats(plane)
        rgb = debayer_plane_to_rgb24(plane, width=width, height=height, bayer=bayer)
    elif stretch:
        u10 = unpack_raw10_to_u10(raw, width=width, height=height)
        n = len(u10)
        lo = min(u10) if n else 0
        hi = max(u10) if n else 0
        mean = (sum(u10) / n) if n else 0.0
        nz = sum(1 for v in u10 if v != 0)
        var = (sum((v - mean) ** 2 for v in u10[::16]) / max(1, (n + 15) // 16)) if n else 0.0
        rgb, pct = debayer_u10_stretch_rgb24(u10, width=width, height=height, bayer=bayer)
        stats = {"min": lo, "max": hi, "mean": mean, "stddev": math.sqrt(var), "nonzero": nz, **pct}
    else:
        plane = unpack_raw10_to_u8_plane(raw, width=width, height=height)
        stats = compute_plane_stats(plane)
        rgb = debayer_plane_to_rgb24(plane, width=width, height=height, bayer=bayer)
    png = encode_rgb24_png(rgb, width=width, height=height)
    with open(out_png, "wb") as f:
        f.write(png)
    return len(png), stats


# ============================================================================
# CLI Operations & Self-Test
# ============================================================================

def run_self_test() -> int:
    tests = []

    # 1. CRC-16-CCITT & SCM1 magic disjointness
    assert crc16_ccitt(b"123456789") == 0x29B1
    assert crc16_ccitt(SCM1_MAGIC) == 0xDCF9
    assert SCM1_MAGIC not in (b"SN", b"WF", b"MD", b"\xbe\x50")
    tests.append("SCM1 CRC-16-CCITT ('123456789'==0x29B1, 'CM'==0xDCF9) & disjointness")

    # 2. SCM1 encode/decode + noisy stream resync + CRC rejection
    req = encode_scm1(CM_CMD_REG_WR, 12, struct.pack("<BBHHH", 1, 2, 0x0600, 0x0002, 0))
    assert decode_scm1(req) == (CM_CMD_REG_WR, 12, struct.pack("<BBHHH", 1, 2, 0x0600, 0x0002, 0))
    noisy = bytearray(b"CAM LOG CM_NOISE \x4d\x44\x01\x00" + req + b"OK")
    assert extract_scm1_from_stream(noisy) == (CM_CMD_REG_WR, 12, struct.pack("<BBHHH", 1, 2, 0x0600, 0x0002, 0))
    assert bytes(noisy) == b"OK"
    bad = bytearray(req); bad[-1] ^= 0xFF
    try:
        decode_scm1(bytes(bad))
        raise AssertionError("Should reject bad CRC")
    except ValueError:
        pass
    tests.append("SCM1 framing encode/decode, stream resync & CRC rejection")

    # 3. CM_ACK_PROBE & CM_ACK_STREAM decode (incl. write-fail & MIPI regs dump)
    probe_pay = struct.pack(
        "<6Q",
        0x80100000AE00001F, 0x80B1310300000319, 0xCA00000108010000,
        0x80A1000008EF3FE0, 0x8010FF0008582000, 0x0000F1F1F1F1F1F1,
    )
    pi = decode_ack_probe(probe_pay)
    assert pi["rear"]["model_id"] == 0x08EF and pi["front"]["model_id"] == 0x0858
    stream_ok = decode_ack_stream(struct.pack(
        "<6Q", 0x8030000000020006, 0x80030001028001E0, 0x5C01032000F10801,
        0x01000000000F1100, 0x0102F1F1F1F100F1, 384000,
    ))
    assert stream_ok["stream"]["streaming"] and stream_ok["stream"]["fc_after"] == 3 and stream_ok["wdma_bytes"] == 384000
    stream_fail = decode_stream_word((8 << 48) | (0x0305 << 16) | 0xBAD0)
    assert stream_fail["write_fail"] and stream_fail["fail_step"] == 8 and stream_fail["fail_reg"] == 0x0305
    md = decode_mipi_regs_dump((1 << 63) | (0x3F << 56) | (0x12 << 48) | (0x0B84 << 32) | (0x02 << 24) | (0x03 << 16) | (0x02 << 8) | 0x01)
    assert md["ok"] and md["link_rate_mbps"] == 2948 and md["phy_ctrl"] == 2 and md["sig_mode"] == 2 and md["lane_mode"] == 3
    tests.append("CM_ACK_PROBE / CM_ACK_STREAM telemetry, write-fail & MIPI regs dump decode")

    # 4. CM_ACK_DUMP_FRAME 480-byte chunk framing
    chunk = bytes(range(256)) + bytes(range(224))
    df = encode_scm1(CM_ACK_DUMP_FRAME, 3, struct.pack("<IHH", 0x1000, len(chunk), 0) + chunk)
    dcmd, dseq, dpay = decode_scm1(df)
    assert dcmd == CM_ACK_DUMP_FRAME and dpay[8:] == chunk
    tests.append("CM_ACK_DUMP_FRAME 480-byte RAW10 chunk round-trip")

    # 5. Pure-Python RAW10 -> 24-bit RGB PNG encoder (640x480 Bayer synthetic color-bar)
    w, h = 640, 480
    synth_raw = bytearray((w * 5 // 4) * h)
    for y in range(h):
        row_off = y * (w * 5 // 4)
        for gx in range(w // 4):
            x = gx * 4
            # Vertical bars across 640px
            val = ((x // 80) * 32 + 16) & 0xFF
            o = row_off + gx * 5
            synth_raw[o] = val
            synth_raw[o + 1] = (val ^ 0x40) & 0xFF
            synth_raw[o + 2] = val
            synth_raw[o + 3] = (val ^ 0x80) & 0xFF
            synth_raw[o + 4] = 0xAA
    for bayer in ("bggr", "rggb", "grbg", "gbrg"):
        plane = unpack_raw10_to_u8_plane(bytes(synth_raw), w, h)
        rgb = debayer_plane_to_rgb24(plane, w, h, bayer=bayer)
        png = encode_rgb24_png(rgb, w, h)
        assert png[:8] == b"\x89PNG\r\n\x1a\n"
        ihdr_len, ihdr_tag = struct.unpack(">I4s", png[8:16])
        assert ihdr_len == 13 and ihdr_tag == b"IHDR"
        pw, ph, bd, ct = struct.unpack(">IIBB", png[16:26])
        assert (pw, ph, bd, ct) == (w, h, 8, 2)
        assert png[-12:] == _png_chunk(b"IEND", b"")
        # Verify IDAT decompresses to exact height * (1 + width * 3) scanlines
        idat_len, idat_tag = struct.unpack(">I4s", png[33:41])
        assert idat_tag == b"IDAT"
        raw_scan = zlib.decompress(png[41:41 + idat_len])
        assert len(raw_scan) == h * (1 + w * 3)
    tests.append("Pure-Python RAW10 -> 640x480 RGB24 PNG decode (bggr/rggb/grbg/gbrg)")

    # 6. CSIS6 diag_port (INT_SRC0/INT_SRC1/FS/FE/FRM_CNT/PHY_STATUS) & --2lane/--low-rate flags
    diag_w = (0x0006 << 48) | (0x0003 << 32) | (0x0101 << 16) | (0x0A << 8) | 0x72
    dd = decode_csis_diag_port(diag_w)
    assert dd["int_src0"] == 0x0006 and dd["int_src1"] == 0x0003 and dd["fs_fe"] == 0x0101
    assert dd["frm_cnt"] == 10 and dd["phy_status"] == 0x72 and dd["clk_hs"] and dd["dat_hs_mask"] == 0x8
    s_diag = format_csis_diag_port(diag_w)
    for tok in ("FS=0x01", "FE=0x01", "ERR_CRC", "ERR_ECC", "ERR_SOT_HS(0x3)", "CLK=HS", "DAT_HS=[3]"):
        assert tok in s_diag, f"Missing {tok} in {s_diag}"
    assert (2 | STREAM_FLAG_2LANE | STREAM_FLAG_LOW_RATE) == 0xC2
    tests.append("CSIS6 diag_port (INT0/INT1/FS/FE/ERR_SOT_HS/ERR_ECC/ERR_CRC/PHY) & --2lane/--low-rate flags")

    # 7. CM_CMD_SWEEP_CPHY (6) / CM_ACK_SWEEP_CPHY (0x86) framing & lock detection
    sw_req = encode_scm1(CM_CMD_SWEEP_CPHY, 7, struct.pack("<BBBB", 0x10, 1, 1, 0x1C))
    assert decode_scm1(sw_req) == (CM_CMD_SWEEP_CPHY, 7, struct.pack("<BBBB", 0x10, 1, 1, 0x1C))
    lock_diag = (0x0000 << 48) | (0x0000 << 32) | (0x0101 << 16) | (0x04 << 8) | 0x11
    sw_ack = encode_scm1(CM_ACK_SWEEP_CPHY, 7, struct.pack("<II", lock_diag & 0xFFFFFFFF, (lock_diag >> 32) & 0xFFFFFFFF))
    scmd, sseq, spay = decode_scm1(sw_ack)
    assert scmd == CM_ACK_SWEEP_CPHY and sseq == 7 and len(spay) == 8
    dlo, dhi = struct.unpack("<II", spay)
    dw = dlo | (dhi << 32)
    assert dw == lock_diag and is_csis_locked(decode_csis_diag_port(dw))
    assert not is_csis_locked(decode_csis_diag_port((0x0070 << 32) | 0xF1))
    tests.append("CM_CMD_SWEEP_CPHY / CM_ACK_SWEEP_CPHY framing & FS/FE/FCNT lock detection")

    # 8. CM_CMD_CSIS_RD (7) / CM_CMD_CSIS_WR (8), --golden-cphy & raw16 (1280 B/row) PNG + stats
    rd_req = encode_scm1(CM_CMD_CSIS_RD, 14, struct.pack("<I", 0x1C320000))
    assert decode_scm1(rd_req) == (CM_CMD_CSIS_RD, 14, struct.pack("<I", 0x1C320000))
    wr_req = encode_scm1(CM_CMD_CSIS_WR, 15, struct.pack("<II", 0x1C320400, 0x00000001))
    assert decode_scm1(wr_req) == (CM_CMD_CSIS_WR, 15, struct.pack("<II", 0x1C320400, 0x00000001))
    wr_ack = encode_scm1(CM_ACK_CSIS_WR, 15, struct.pack("<II", 1, 0x00000001))
    assert decode_scm1(wr_ack) == (CM_ACK_CSIS_WR, 15, struct.pack("<II", 1, 0x00000001))
    assert (STREAM_FLAG_CPHY | STREAM_FLAG_AUTO_PHY | STREAM_FLAG_LOW_RATE) == 0xB0
    raw16_lsb = struct.pack(f"<{w * h}H", *[(i * 7) & 0x3FF for i in range(w * h)])
    p16 = unpack_raw16_to_u8_plane(raw16_lsb, w, h)
    st16 = compute_plane_stats(p16)
    assert st16["min"] == 0 and st16["max"] == 255 and st16["stddev"] > 50.0
    png16 = encode_rgb24_png(debayer_plane_to_rgb24(p16, w, h, "bggr"), w, h)
    assert png16[:8] == b"\x89PNG\r\n\x1a\n"
    tests.append("CM_CMD_CSIS_RD/WR (7/8), --golden-cphy (0xB0) & raw16 1280B/row PNG + pixel stats")

    # 9. Taotie front selfie constants, forbidden-reg safety & probe packing
    assert TAOTIE_HSI2C3_BASE == 0x108A0000 and (TAOTIE_HSI2C3_BASE & 0xFFF) == 0
    assert TAOTIE_I2C_ADDR == 0x1A and sensor_sel_id("taotie") == 1
    assert TAOTIE_REG_SONY_MODEL_ID == 0x0016 and TAOTIE_REG_S5K_MODEL_ID == 0x0000
    assert TAOTIE_REG_MODE_SELECT == 0x0100
    assert not is_forbidden_camera_reg(TAOTIE_HSI2C3_BASE)
    assert not is_forbidden_camera_reg(TAOTIE_HSI2C3_BASE + 0x70)
    assert is_forbidden_camera_reg(0x1C000000) and is_forbidden_camera_reg(0x1C010204)
    assert is_forbidden_camera_reg(0x1C140000) and is_forbidden_camera_reg(0x1C321C00)
    fp_sony = decode_front_probe(pack_front_probe(1, 1, TAOTIE_REG_SONY_MODEL_ID, TAOTIE_CHIP_ID_IMX858))
    assert fp_sony == {"ok": True, "is_sony": True, "reg_addr": 0x0016, "chip_id": 0x0858}
    fp_s5k = decode_front_probe(pack_front_probe(1, 0, TAOTIE_REG_S5K_MODEL_ID, 0x08EF))
    assert fp_s5k == {"ok": True, "is_sony": False, "reg_addr": 0x0000, "chip_id": 0x08EF}
    tests.append("Taotie front selfie constants, forbidden-reg guards & probe word layout")

    # 10. Gray-World AWB Q8 bounds & zero-safety
    for ar, ag, ab in ((0, 0, 0), (0, 128, 64), (100, 0, 200), (64, 128, 0), (1, 255, 255), (255, 1, 128), (128, 128, 128)):
        gw = awb_compute_gains_q8(ar, ag, ab)
        gr, gg, gb = (gw >> 32) & 0xFFFF, (gw >> 16) & 0xFFFF, gw & 0xFFFF
        assert AWB_GAIN_MIN_Q8 <= gr <= AWB_GAIN_MAX_Q8
        assert gg == AWB_GAIN_UNITY_Q8
        assert AWB_GAIN_MIN_Q8 <= gb <= AWB_GAIN_MAX_Q8
    assert awb_compute_gains_q8(0, 0, 0) == ((256 << 32) | (256 << 16) | 256)
    assert awb_compute_gains_q8(1, 200, 400) == ((512 << 32) | (256 << 16) | 192)
    assert awb_compute_gains_q8(128, 100, 80) == ((200 << 32) | (256 << 16) | 320)
    tests.append("Gray-World AWB Q8 fixed-point bounds [192, 512] & zero-safety")

    # 11. AE step clamping & monotonicity
    assert ae_step_clamped(128, 128, 0) == 16 and ae_step_clamped(128, 128, 10000) == 4096
    assert ae_step_clamped(255, 0, 500) == 16 and ae_step_clamped(0, 0, 500) == 16
    assert ae_step_clamped(0, 128, 100) == 200
    assert ae_step_clamped(100, 100, 500) == 500
    assert ae_step_clamped(50, 100, 200) == 400 and ae_step_clamped(200, 100, 400) == 200
    targets = [0, 32, 64, 100, 128, 192, 255]
    t_out = [ae_step_clamped(100, t, 500) for t in targets]
    assert all(AE_EXP_MIN <= v <= AE_EXP_MAX for v in t_out) and t_out == sorted(t_out)
    lumas = [0, 32, 64, 128, 180, 255]
    l_out = [ae_step_clamped(lv, 128, 500) for lv in lumas]
    assert all(AE_EXP_MIN <= v <= AE_EXP_MAX for v in l_out) and l_out == sorted(l_out, reverse=True)
    exps = [0, 16, 64, 200, 1000, 4096, 9999]
    e_out = [ae_step_clamped(128, 160, e) for e in exps]
    assert all(AE_EXP_MIN <= v <= AE_EXP_MAX for v in e_out) and e_out == sorted(e_out)
    tests.append("AE step clamping [16, 4096] & target/luma/exposure monotonicity")

    # 12. Snapshot metadata header packing round-trip
    m_front = snap_unpack_meta(snap_pack_meta(1920, 1080, 1, 0x01000120))
    assert m_front == {"magic": 0x53, "version": 1, "flags": 0x5, "sensor_id": 1, "width": 1920, "height": 1080, "awb_lo16": 0x0120}
    m_noawb = snap_unpack_meta(snap_pack_meta(640, 480, 0, 0))
    assert m_noawb == {"magic": 0x53, "version": 1, "flags": 0x4, "sensor_id": 0, "width": 640, "height": 480, "awb_lo16": 0}
    m_50mp = snap_unpack_meta(snap_pack_meta(8160, 6144, 1, 0x0200))
    assert m_50mp == {"magic": 0x53, "version": 1, "flags": 0x5, "sensor_id": 1, "width": 8160, "height": 6144, "awb_lo16": 0x0200}
    m_clamp = snap_unpack_meta(snap_pack_meta(20000, 16384, 2, 0x00C0))
    assert m_clamp == {"magic": 0x53, "version": 1, "flags": 0x7, "sensor_id": 2, "width": 16383, "height": 16383, "awb_lo16": 0x00C0}
    tests.append("Snapshot metadata 64-bit header pack/unpack round-trip & dim clamping")

    # 13. Rear Ultra-Wide (sensor-taotie-uw / IMX858 @ hsi2c_2 0x1A, sel=2) & 9-port CSIS scan helpers
    for alias in ("uw", "rear-uw", "rear_uw", "ultrawide", "taotie-uw", "2"):
        assert sensor_sel_id(alias) == SENSOR_SEL_REAR_UW
        assert is_imx858_sensor(alias)
    assert not is_imx858_sensor("rear") and is_imx858_sensor("front")
    assert TAOTIE_UW_HSI2C2_BASE == 0x10890000 and (TAOTIE_UW_HSI2C2_BASE & 0xFFF) == 0
    assert not is_forbidden_camera_reg(TAOTIE_UW_HSI2C2_BASE)
    assert not is_forbidden_camera_reg(TAOTIE_UW_HSI2C2_BASE + 0x70)
    uw_stream_req = encode_scm1(CM_CMD_STREAM, 21, struct.pack("<BBH", SENSOR_SEL_REAR_UW, 0xB0, 0))
    assert decode_scm1(uw_stream_req) == (CM_CMD_STREAM, 21, struct.pack("<BBH", 2, 0xB0, 0))
    idle_d = decode_csis_diag_port(pack_csis_diag_word(0, 0, 0, 0, 0, 0xF1))
    act_d = decode_csis_diag_port(pack_csis_diag_word(0x00000000, 0x00000006, 1, 1, 5, 0x70))
    assert not csis_port_is_active(idle_d) and not is_csis_locked(idle_d)
    assert csis_port_is_active(act_d) and is_csis_locked(act_d)
    row = format_csis_scan_row(2, act_d)
    assert "CSIS2 (0x1c060000)" in row and "LOCK!" in row and "FCNT" not in row
    tests.append("Rear UW IMX858 (sel=2, hsi2c_2 0x1A) aliases, golden C-PHY & 9-port scan helpers")

    for i, name in enumerate(tests, 1):
        print(f"  [PASS {i}/{len(tests)}] {name}")
    print(f"ALL {len(tests)}/{len(tests)} Silo Camera cam_ctl.py self-tests PASSED!")
    return 0


def cmd_probe(link: SiloUsbCamLink) -> int:
    rcmd, _, rpay, rtt = link.exchange_scm1(CM_CMD_PROBE, 1, b"", timeout_s=6.0)
    if rcmd != CM_ACK_PROBE:
        print(f"ERROR: Expected CM_ACK_PROBE (0x81), got 0x{rcmd:02x}", file=sys.stderr)
        return 1
    print_probe(decode_ack_probe(rpay), rtt)
    return 0


def cmd_stream(
    link: SiloUsbCamLink,
    sensor_name: str,
    colorbar: bool,
    cphy: bool = False,
    auto_phy: bool = False,
    two_lane: bool = False,
    low_rate: bool = False,
) -> int:
    sel = sensor_sel_id(sensor_name)
    pat = (
        (2 if colorbar else 0)
        | (STREAM_FLAG_CPHY if cphy else 0)
        | (STREAM_FLAG_AUTO_PHY if auto_phy else 0)
        | (STREAM_FLAG_2LANE if two_lane else 0)
        | (STREAM_FLAG_LOW_RATE if low_rate else 0)
    )
    pay = struct.pack("<BBH", sel, pat, 0)
    rcmd, _, rpay, rtt = link.exchange_scm1(CM_CMD_STREAM, 2, pay, timeout_s=8.0)
    if rcmd != CM_ACK_STREAM:
        print(f"ERROR: Expected CM_ACK_STREAM (0x82), got 0x{rcmd:02x}", file=sys.stderr)
        return 1
    info = decode_ack_stream(rpay)
    phy_lbl = "C-PHY-3T" if cphy else ("D-PHY-2L" if two_lane else "D-PHY-4L")
    rate_lbl = "393M" if low_rate else "737M"
    ctl_lbl = "AUTO" if auto_phy else "MAN"
    print_stream(info, f"{sensor_name}/{'COLORBAR' if colorbar else 'LIVE'}/{phy_lbl}/{rate_lbl}/{ctl_lbl}", rtt)
    return 0


def cmd_reg_rd(link: SiloUsbCamLink, sensor_name: str, reg16: int, width: int) -> int:
    sel = sensor_sel_id(sensor_name)
    pay = struct.pack("<BBH", sel, width & 0xFF, reg16 & 0xFFFF)
    rcmd, _, rpay, rtt = link.exchange_scm1(CM_CMD_REG_RD, 3, pay, timeout_s=3.0)
    if rcmd != CM_ACK_REG_RD or len(rpay) != 8:
        print(f"ERROR: Expected CM_ACK_REG_RD (0x83, 8B), got 0x{rcmd:02x}", file=sys.stderr)
        return 1
    meta, val = struct.unpack("<II", rpay)
    ok = (val >> 31) & 1
    data = val & 0xFFFF
    print(f"{sensor_name}[0x{reg16:04x}] ({width}B) = 0x{data:04x}  ok={ok}  ({rtt:.2f} ms)")
    return 0 if ok else 1


def cmd_reg_wr(link: SiloUsbCamLink, sensor_name: str, reg16: int, val16: int, width: int) -> int:
    sel = sensor_sel_id(sensor_name)
    pay = struct.pack("<BBHHH", sel, width & 0xFF, reg16 & 0xFFFF, val16 & 0xFFFF, 0)
    rcmd, _, rpay, rtt = link.exchange_scm1(CM_CMD_REG_WR, 4, pay, timeout_s=3.0)
    if rcmd != CM_ACK_REG_WR or len(rpay) != 8:
        print(f"ERROR: Expected CM_ACK_REG_WR (0x84, 8B), got 0x{rcmd:02x}", file=sys.stderr)
        return 1
    _, res = struct.unpack("<II", rpay)
    ok = res & 0xFFFF
    rb = (res >> 16) & 0xFFFF
    print(f"{sensor_name}[0x{reg16:04x}] <- 0x{val16:04x} ({width}B)  ok={ok}  readback=0x{rb:04x}  ({rtt:.2f} ms)")
    return 0 if ok else 1


def cmd_ispfe_rd(link: SiloUsbCamLink, addr: int, count: int, nonzero_only: bool = False, skip_faults: bool = False) -> int:
    seq = 0x50
    t0 = time.perf_counter()
    shown = 0
    faults = 0
    for i in range(count):
        a = (addr + i * 4) & 0xFFFFFFFF
        rcmd, _, rpay, _ = link.exchange_scm1(CM_CMD_CSIS_RD, seq, struct.pack("<I", a), timeout_s=3.0)
        seq = (seq + 1) & 0xFF
        if rcmd != CM_ACK_CSIS_RD or len(rpay) != 8:
            print(f"ERROR: Expected CM_ACK_CSIS_RD (0x87, 8B) at 0x{a:08x}, got 0x{rcmd:02x}", file=sys.stderr)
            return 1
        ra, val = struct.unpack("<II", rpay)
        if val == 0xDEADFA17:
            faults += 1
            if skip_faults:
                continue
        if (not nonzero_only) or (val != 0):
            tag = "  [EL2 FAULT]" if val == 0xDEADFA17 else ""
            print(f"  0x{ra:08x} (+0x{i * 4:04x}) : 0x{val:08x}{tag}")
            shown += 1
    dt_ms = (time.perf_counter() - t0) * 1000.0
    print(f"ISPFE RD 0x{addr:08x}..0x{addr + max(0, count - 1) * 4:08x}: {count} words ({shown} shown, {faults} faults) in {dt_ms:.1f} ms")
    return 0


def cmd_discover_wdma(link: SiloUsbCamLink) -> int:
    print("=== Silo ISPFE Safe WDMA Block Discovery (Golden C-PHY + Fault-Tolerant Scan) ===")
    rc = cmd_stream(link, "front", colorbar=True, cphy=True, auto_phy=True, low_rate=True)
    for label, base, words in (
        ("ISPFE Top",  0x1C300000, 128),
        ("CSIS_CORE",  0x1C320000, 128),
        ("LOCH0",      0x1C320400, 128),
        ("LOCH6",      0x1C321C00, 128),
        ("PDMA",       0x1C390000, 128),
    ):
        print(f"\n--- {label} (0x{base:08x}, {words} words, nonzero & non-fault) ---")
        rc |= cmd_ispfe_rd(link, base, words, nonzero_only=True, skip_faults=True)
    return rc


def cmd_ispfe_wr(link: SiloUsbCamLink, addr: int, val: int) -> int:
    pay = struct.pack("<II", addr & 0xFFFFFFFF, val & 0xFFFFFFFF)
    rcmd, _, rpay, rtt = link.exchange_scm1(CM_CMD_CSIS_WR, 0x55, pay, timeout_s=3.0)
    if rcmd != CM_ACK_CSIS_WR or len(rpay) != 8:
        print(f"ERROR: Expected CM_ACK_CSIS_WR (0x88, 8B), got 0x{rcmd:02x}", file=sys.stderr)
        return 1
    ok, rb = struct.unpack("<II", rpay)
    print(f"ISPFE WR 0x{addr:08x} <- 0x{val:08x}  ok={ok}  readback=0x{rb:08x}  ({rtt:.2f} ms)")
    return 0 if ok else 1


def cmd_dump_frame(
    link: SiloUsbCamLink,
    out_path: str | None,
    total_bytes: int,
    save_png: str | None = None,
    width: int = 640,
    height: int = 480,
    bayer: str = "bggr",
    raw_fmt: str = "raw10",
    stretch: bool = False,
    from_snap: bool = False,
) -> int:
    out = bytearray()
    seq = 0x10
    t0 = time.perf_counter()
    off = 0
    while off < total_bytes:
        clen = min(SCM1_MAX_DUMP_CHUNK, total_bytes - off)
        pay = struct.pack("<II", off, clen | (0x80000000 if from_snap else 0))
        rcmd, _, rpay, _ = link.exchange_scm1(CM_CMD_DUMP_FRAME, seq, pay, timeout_s=3.0)
        if rcmd != CM_ACK_DUMP_FRAME or len(rpay) < 8:
            print(f"\nERROR: Bad CM_ACK_DUMP_FRAME at off=0x{off:x}: cmd=0x{rcmd:02x}", file=sys.stderr)
            return 1
        roff, rlen, _ = struct.unpack_from("<IHH", rpay, 0)
        raw = rpay[8:8 + rlen]
        if roff != off or len(raw) == 0:
            print(f"\nERROR: Dump mismatch at off=0x{off:x}: roff=0x{roff:x} rlen={rlen}", file=sys.stderr)
            return 1
        out.extend(raw)
        off += len(raw)
        seq = (seq + 1) & 0xFF
        pct = 100.0 * off / max(1, total_bytes)
        print(f"\r  [{raw_fmt.upper()}] {off}/{total_bytes} B ({pct:5.1f}%)", end="", flush=True)
    dt = time.perf_counter() - t0
    print(f"  done in {dt:.2f}s")
    nz = sum(1 for b in out if b != 0)
    if out_path:
        with open(out_path, "wb") as f:
            f.write(out)
        print(f"Saved {len(out)} B -> {out_path}  (non-zero={nz} B, head={out[:16].hex()})")
    if save_png:
        plen, st = save_raw10_as_png(
            bytes(out), save_png, width=width, height=height, bayer=bayer, raw_fmt=raw_fmt, stretch=stretch
        )
        pct_info = f" p1={st['p1']} p50={st['p50']} p99={st['p99']} ped={st['ped']}" if "p99" in st else ""
        scale_lbl = "10b-wb-stretch" if stretch and raw_fmt == "raw10" else "linear"
        print(
            f"Saved {width}x{height} RGB24 PNG ({plen} B, fmt={raw_fmt}, bayer={bayer}, {scale_lbl}) -> {save_png}\n"
            f"  Pixel stats: min={st['min']} max={st['max']} mean={st['mean']:.2f} "
            f"stddev={st['stddev']:.2f} nonzero={st['nonzero']}/{width * height}{pct_info}"
        )
    return 0


def is_csis_locked(diag: dict) -> bool:
    """True when CSIS6 latched live CSI-2 frames (`FS > 0 || FE > 0 || FCNT > 0`)."""
    return (diag["fs_fe"] != 0) or (diag["frm_cnt"] > 0)


def _csis_rd32(link: SiloUsbCamLink, seq: int, addr: int) -> int:
    rcmd, _, rpay, _ = link.exchange_scm1(CM_CMD_CSIS_RD, seq & 0xFF, struct.pack("<I", addr & 0xFFFFFFFF), timeout_s=3.0)
    if rcmd != CM_ACK_CSIS_RD or len(rpay) != 8:
        raise RuntimeError(f"Expected CM_ACK_CSIS_RD (0x87, 8B) at 0x{addr:08x}, got 0x{rcmd:02x}")
    _, val = struct.unpack("<II", rpay)
    return val


def cmd_scan_uw(link: SiloUsbCamLink, colorbar: bool = False) -> int:
    """Stop Front IMX858 (sel=1), stream Rear UW IMX858 (sel=2, golden C-PHY), and read all 9 CSIS0..8 ports."""
    print("=== Silo Rear Ultra-Wide IMX858 (hsi2c_2 0x1A, sel=2) 9-Port CSIS Scan ===")
    stop_pay = struct.pack("<BBH", 1, 0, 1)  # arg0 = sel=1 | stop=1 (bit 16)
    try:
        link.exchange_scm1(CM_CMD_STREAM, 0x40, stop_pay, timeout_s=4.0)
    except Exception as exc:
        print(f"  [warn] stop front sel=1 failed: {exc}")
    rc = cmd_stream(link, "uw", colorbar=colorbar, cphy=True, auto_phy=True, low_rate=True)
    print("  PORT                |  INT0  |  INT1  |  FSFE  | FCNT | PHY STATUS                        | FLAGS")
    print("  --------------------+--------+--------+--------+------+-----------------------------------+---------------------")
    active_ports = []
    locked_ports = []
    seq = 0x60
    for p in range(9):
        base = CSIS_LINK_BASE0 + p * CSIS_LINK_STRIDE
        int0 = _csis_rd32(link, seq + 0, base + 0x0014)
        int1 = _csis_rd32(link, seq + 1, base + 0x001C)
        fs = _csis_rd32(link, seq + 2, base + 0x0024)
        fe = _csis_rd32(link, seq + 3, base + 0x002C)
        fcnt = _csis_rd32(link, seq + 4, base + 0x0500)
        phy = _csis_rd32(link, seq + 5, base + 0x0700)
        seq = (seq + 6) & 0xFF
        d = decode_csis_diag_port(pack_csis_diag_word(int0, int1, fs, fe, fcnt, phy))
        print(format_csis_scan_row(p, d))
        if csis_port_is_active(d):
            active_ports.append(p)
        if is_csis_locked(d):
            locked_ports.append(p)
    print(f"\nScan summary: active={active_ports} locked={locked_ports}")
    return rc


def cmd_sweep_cphy(
    link: SiloUsbCamLink,
    settles: list[int],
    cals: list[int],
    stop_on_lock: bool = True,
) -> int:
    print("=== Silo CSIS6 x IMX858 3-Trio C-PHY Live Hardware Sweep (CM_CMD_SWEEP_CPHY) ===")
    print("  MODE | CAL | SETTLE |  INT0  |  INT1  |  FSFE  | FCNT | PHY  | FLAGS")
    print("  -----+-----+--------+--------+--------+--------+------+------+-------------------------------")
    seq = 0x20
    first_lock = None
    # Sweep both IMX858 C-PHY AUTO (0x0808=0, untouched timings) and MANUAL (0x0808=2, t3_prebegin=0x1C)
    for auto_mode, mode_lbl, preb in ((1, "AUTO", 0x00), (0, "MAN ", 0x1C)):
        for cal in cals:
            for settle in settles:
                pay = struct.pack("<BBBB", settle & 0xFF, cal & 0xFF, auto_mode & 0xFF, preb & 0xFF)
                rcmd, _, rpay, _ = link.exchange_scm1(CM_CMD_SWEEP_CPHY, seq, pay, timeout_s=4.0)
                seq = (seq + 1) & 0xFF
                if rcmd != CM_ACK_SWEEP_CPHY or len(rpay) != 8:
                    print(f"  ERROR: Expected CM_ACK_SWEEP_CPHY (0x86, 8B), got 0x{rcmd:02x}", file=sys.stderr)
                    return 1
                dlo, dhi = struct.unpack("<II", rpay)
                dw = dlo | (dhi << 32)
                d = decode_csis_diag_port(dw)
                fstr = ",".join(d["flags"]) if d["flags"] else "none"
                locked = is_csis_locked(d)
                mark = "  <-- LOCK!" if locked else ""
                print(
                    f"  {mode_lbl} |  {cal:1d}  |  0x{settle:02x}  | 0x{d['int_src0']:04x} | 0x{d['int_src1']:04x} | "
                    f"0x{d['fs_fe']:04x} | {d['frm_cnt']:4d} | 0x{d['phy_status']:02x} | {fstr}{mark}"
                )
                if locked and first_lock is None:
                    first_lock = (mode_lbl.strip(), cal, settle, d)
                    if stop_on_lock:
                        print(f"\n>>> FIRST CSIS6 C-PHY LOCK: mode={mode_lbl.strip()} cal={cal} hsSettle=0x{settle:02x} "
                              f"FSFE=0x{d['fs_fe']:04x} FCNT={d['frm_cnt']} <<<")
                        return 0
    if first_lock:
        m, c, s, d = first_lock
        print(f"\n>>> FIRST CSIS6 C-PHY LOCK: mode={m} cal={c} hsSettle=0x{s:02x} FSFE=0x{d['fs_fe']:04x} FCNT={d['frm_cnt']} <<<")
    else:
        print("\nSweep finished: no FS/FE/FCNT lock yet (inspect ERR_SOT_SYNC / ERR_ECC / ERR_CRC transition points above).")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Silo EL2 Live Camera Inspector & RAW10 Dumper (SCM1 over USB-C)")
    ap.add_argument("--self-test", action="store_true", help="Run offline SCM1 / telemetry / PNG unit tests")
    ap.add_argument("--probe", action="store_true", help="Probe rails, SLG51002, pd_ispfe, S5KGNK, IMX858 & CSIS")
    ap.add_argument("--stream", metavar="rear|front|uw", help="Power on + CSIS + stream Rear S5KGNK, Front IMX858, or Rear UW IMX858")
    ap.add_argument("--rear-uw", dest="rear_uw", action="store_true", help="Shortcut for Rear Ultra-Wide IMX858 (sel=2, golden 1080p 3T C-PHY)")
    ap.add_argument("--scan-uw", dest="scan_uw", action="store_true", help="Stop front, stream Rear UW IMX858 (sel=2), and read all 9 CSIS0..8 ports")
    ap.add_argument("--colorbar", action="store_true", help="Enable hardware 100%% color-bar test pattern with --stream")
    ap.add_argument("--cphy", action="store_true", help="Select 3-trio MIPI C-PHY (0x0111=0x03, 0x0114=0x02) with --stream")
    ap.add_argument("--auto-phy", action="store_true", help="Use CCS AUTO PHY_CTRL (0x0808=0x00) instead of MANUAL (0x02)")
    ap.add_argument("--2lane", dest="two_lane", action="store_true", help="Select 2-lane D-PHY (0x0114=0x01, patFlags|=0x40)")
    ap.add_argument("--low-rate", dest="low_rate", action="store_true", help="Conservative ~393 Mbps/lane OP PLL (MPY=64, patFlags|=0x80)")
    ap.add_argument("--golden-cphy", action="store_true", help="Golden zero-CRC CSIS6 C-PHY tuple (--cphy --auto-phy --low-rate)")
    ap.add_argument("--reg-rd", nargs="+", metavar="ARG", help="Read sensor reg: <rear|front|uw> <regHex> [1|2]")
    ap.add_argument("--reg-wr", nargs="+", metavar="ARG", help="Write sensor reg: <rear|front|uw> <regHex> <valHex> [1|2]")
    ap.add_argument("--ispfe-rd", nargs="+", metavar="ARG", help="Read ISPFE/CSIS_CORE regs: <addrHex> [countWords]")
    ap.add_argument("--nonzero-only", action="store_true", help="Only print non-zero words in --ispfe-rd")
    ap.add_argument("--ispfe-wr", nargs=2, metavar=("ADDR", "VAL"), help="Write guarded ISPFE reg: <addrHex> <valHex>")
    ap.add_argument("--dump-frame", metavar="OUT_RAW", help="Dump captured frame from 0x84600000 (or 0x84B00000 with --snap) to file")
    ap.add_argument("--snap", action="store_true", help="Dump on-phone SHUTTER snapshot buffer (CAM_SNAP_BASE 0x84B00000)")
    ap.add_argument("--save-png", metavar="OUT_PNG", help="Decode RAW10/RAW16 (live dump or --raw-in) into 24-bit RGB PNG")
    ap.add_argument("--capture-png", metavar="OUT_PNG", help="One-command golden-C-PHY front stream + live capture -> RGB24 PNG")
    ap.add_argument("--raw-in", metavar="IN_RAW", help="Offline RAW10/RAW16 input file to convert with --save-png (no USB needed)")
    ap.add_argument("--raw-fmt", choices=["raw10", "raw16"], default="raw10", help="Pixel packing: raw10 (800B/row) or raw16 (1280B/row)")
    ap.add_argument("--bayer", choices=["bggr", "rggb", "grbg", "gbrg"], default=None, help="Bayer CFA order (default: rggb for front C-PHY, bggr otherwise)")
    ap.add_argument("--width", type=int, default=None, help="Frame width (default: 1920 for front C-PHY, 640 otherwise)")
    ap.add_argument("--height", type=int, default=None, help="Frame height (default: 1080 for front C-PHY, 480 otherwise)")
    ap.add_argument("--stretch", action="store_true", help="Enable 10-bit 64-pedestal subtraction + daylight WB + p1..p99 stretch")
    ap.add_argument("--no-stretch", action="store_true", help="Disable auto pedestal+WB stretch on live front C-PHY capture")
    ap.add_argument("--size", type=lambda s: int(s, 0), default=None, help="Bytes for --dump-frame (auto from --raw-fmt if omitted)")
    ap.add_argument("--sweep-cphy", action="store_true", help="Sweep CSIS6 hsSettle x calMode x IMX858 C-PHY AUTO/MAN")
    ap.add_argument("--discover-wdma", action="store_true", help="Start golden C-PHY then fault-safely scan ISPFE/CSIS_CORE/LOCH0/LOCH6/PDMA")
    ap.add_argument("--settles", default="0x02,0x04,0x08,0x0c,0x10,0x14,0x18,0x20,0x28,0x30,0x38,0x44",
                    help="Comma-separated hsSettle values for --sweep-cphy")
    ap.add_argument("--cals", default="0,1,2,3", help="Comma-separated calMode values (0..3) for --sweep-cphy")
    ap.add_argument("--no-stop-on-lock", action="store_true", help="Keep sweeping after first FS/FE/FCNT lock")
    ap.add_argument("--timeout", type=float, default=10.0, help="USB open timeout seconds")
    args = ap.parse_args()

    if args.self_test:
        return run_self_test()

    if args.raw_in:
        out_png = args.save_png or args.capture_png
        if not out_png:
            ap.error("--raw-in requires --save-png <out.png>")
        w = args.width if args.width is not None else 640
        h = args.height if args.height is not None else 480
        bayer = args.bayer if args.bayer is not None else "bggr"
        stretch = args.stretch and not args.no_stretch
        with open(args.raw_in, "rb") as f:
            raw = f.read()
        plen, st = save_raw10_as_png(raw, out_png, width=w, height=h, bayer=bayer, raw_fmt=args.raw_fmt, stretch=stretch)
        pct_info = f" p1={st['p1']} p50={st['p50']} p99={st['p99']} ped={st['ped']}" if "p99" in st else ""
        print(
            f"Converted {args.raw_in} ({len(raw)} B) -> {out_png} ({plen} B, {w}x{h} {args.raw_fmt} {bayer})\n"
            f"  Pixel stats: min={st['min']} max={st['max']} mean={st['mean']:.2f} "
            f"stddev={st['stddev']:.2f} nonzero={st['nonzero']}/{w * h}{pct_info}"
        )
        return 0

    if not (args.probe or args.stream or args.rear_uw or args.scan_uw or args.reg_rd or args.reg_wr or args.ispfe_rd or args.ispfe_wr
            or args.dump_frame or args.save_png or args.capture_png or args.sweep_cphy or args.discover_wdma):
        ap.print_help()
        return 1

    stream_target = args.stream or ("uw" if args.rear_uw else None)
    cphy = args.cphy or args.golden_cphy or args.rear_uw
    auto_phy = args.auto_phy or args.golden_cphy or args.rear_uw
    low_rate = args.low_rate or args.golden_cphy or args.rear_uw
    is_imx_cphy = bool(args.capture_png or args.rear_uw or args.scan_uw or (stream_target and is_imx858_sensor(stream_target) and cphy))
    width = args.width if args.width is not None else (1920 if is_imx_cphy else 640)
    height = args.height if args.height is not None else (1080 if is_imx_cphy else 480)
    bayer = args.bayer if args.bayer is not None else ("rggb" if is_imx_cphy else "bggr")
    stretch = (args.stretch or (is_imx_cphy and not args.colorbar)) and not args.no_stretch

    dump_size = args.size if args.size is not None else (
        width * 2 * height if args.raw_fmt == "raw16" else (width * 5 // 4) * height
    )

    link = SiloUsbCamLink()
    link.open(timeout_s=args.timeout)
    try:
        rc = 0
        if args.probe:
            rc |= cmd_probe(link)
        if args.scan_uw:
            rc |= cmd_scan_uw(link, colorbar=args.colorbar)
        elif stream_target:
            rc |= cmd_stream(
                link, stream_target, colorbar=args.colorbar, cphy=cphy,
                auto_phy=auto_phy, two_lane=args.two_lane, low_rate=low_rate,
            )
        elif args.capture_png:
            rc |= cmd_stream(
                link, "front", colorbar=args.colorbar, cphy=True, auto_phy=True, low_rate=True,
            )
        if args.sweep_cphy:
            settles = [int(x.strip(), 0) for x in args.settles.split(",") if x.strip()]
            cals = [int(x.strip(), 0) for x in args.cals.split(",") if x.strip()]
            rc |= cmd_sweep_cphy(link, settles, cals, stop_on_lock=not args.no_stop_on_lock)
        if args.reg_rd:
            if len(args.reg_rd) not in (2, 3):
                ap.error("--reg-rd expects <rear|front> <regHex> [1|2]")
            w = int(args.reg_rd[2], 0) if len(args.reg_rd) == 3 else 2
            rc |= cmd_reg_rd(link, args.reg_rd[0], int(args.reg_rd[1], 0), w)
        if args.reg_wr:
            if len(args.reg_wr) not in (3, 4):
                ap.error("--reg-wr expects <rear|front> <regHex> <valHex> [1|2]")
            w = int(args.reg_wr[3], 0) if len(args.reg_wr) == 4 else 2
            rc |= cmd_reg_wr(link, args.reg_wr[0], int(args.reg_wr[1], 0), int(args.reg_wr[2], 0), w)
        if args.ispfe_rd:
            if len(args.ispfe_rd) not in (1, 2):
                ap.error("--ispfe-rd expects <addrHex> [countWords]")
            cnt = int(args.ispfe_rd[1], 0) if len(args.ispfe_rd) == 2 else 1
            rc |= cmd_ispfe_rd(link, int(args.ispfe_rd[0], 0), cnt, nonzero_only=args.nonzero_only)
        if args.ispfe_wr:
            rc |= cmd_ispfe_wr(link, int(args.ispfe_wr[0], 0), int(args.ispfe_wr[1], 0))
        if args.discover_wdma:
            rc |= cmd_discover_wdma(link)
        png_out = args.save_png or args.capture_png
        if args.dump_frame or png_out:
            rc |= cmd_dump_frame(
                link, args.dump_frame, dump_size,
                save_png=png_out, width=width, height=height,
                bayer=bayer, raw_fmt=args.raw_fmt, stretch=stretch,
                from_snap=args.snap,
            )
        return rc
    finally:
        link.close()


if __name__ == "__main__":
    raise SystemExit(main())
