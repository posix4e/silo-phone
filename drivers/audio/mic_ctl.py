#!/usr/bin/env python3
"""Silo EL2 Pixel 9 Pro XL Onboard Microphone Controller (`SMIC` over USB-C 18d1:5110).

Zero pip dependencies — uses macOS libusb-1.0 via ctypes (`EP1 OUT 0x01`, `EP1 IN 0x81`).
Speaks the `SMIC` (`0x4D 0x43`, "MC") binary protocol implemented in `drivers/audio/SiloMic.lean`,
cleanly disjoint from `SBP1` (0xBE50), `SNT1` (0x534E), `SWF1` (0x5746), `SMD1` (0x4D44),
`SCM1` (0x434D), and `SVL1` (0x564C).

Usage:
  python3 mic_ctl.py --self-test
  python3 mic_ctl.py --probe
  python3 mic_ctl.py --rails-on
  python3 mic_ctl.py --rails-off
  python3 mic_ctl.py --capture-wav out.wav [--seconds 2] [--rate 16000]
"""
import argparse
import ctypes
import os
import struct
import sys
import tempfile
import time
import wave

VID = 0x18D1
PID = 0x5110
EP_OUT = 0x01
EP_IN = 0x81

SMIC_MAGIC = b"MC"          # 0x4D, 0x43
SMIC_HEADER_LEN = 8
SMIC_MAX_PAYLOAD = 504

MC_CMD_PROBE = 1
MC_CMD_RAILS_ON = 2
MC_CMD_RAILS_OFF = 3
MC_CMD_CAPTURE_PCM = 4
MC_CMD_TEST_DSP = 5

MC_ACK_PROBE = 0x81
MC_ACK_RAILS_ON = 0x82
MC_ACK_RAILS_OFF = 0x83
MC_ACK_CAPTURE_PCM = 0x84
MC_ACK_TEST_DSP = 0x85

OTHER_MAGICS = (b"\xbe\x50", b"SN", b"WF", b"MD", b"CM", b"VL")


def crc16_ccitt(data: bytes) -> int:
    crc = 0xFFFF
    for b in data:
        crc ^= (b << 8)
        for _ in range(8):
            if crc & 0x8000:
                crc = ((crc << 1) ^ 0x1021) & 0xFFFF
            else:
                crc = (crc << 1) & 0xFFFF
    return crc


def smic_encode(cmd: int, seq: int, payload: bytes = b"") -> bytes:
    if len(payload) > SMIC_MAX_PAYLOAD:
        raise ValueError(f"SMIC payload too large: {len(payload)}")
    hdr6 = struct.pack("<2sBBH", SMIC_MAGIC, cmd & 0xFF, seq & 0xFF, len(payload))
    crc = crc16_ccitt(hdr6 + payload)
    return hdr6 + struct.pack("<H", crc) + payload


def smic_decode(frame: bytes):
    if len(frame) < SMIC_HEADER_LEN:
        return None
    magic, cmd, seq, plen, rx_crc = struct.unpack_from("<2sBBHH", frame, 0)
    if magic != SMIC_MAGIC or len(frame) != SMIC_HEADER_LEN + plen:
        return None
    payload = frame[SMIC_HEADER_LEN:]
    if crc16_ccitt(frame[:6] + payload) != rx_crc:
        return None
    return cmd, seq, payload


def cic_decimate_word(pdm_word32: int, prev_state: int = 0):
    """Bit-exact Python mirror of `SiloMic.cicDecimateWordPure` (3rd-order CIC PDM->PCM)."""
    ones = bin(pdm_word32 & 0xFFFFFFFF).count("1")
    d = (ones * 2) - 32
    p1 = prev_state & 0xFFFF
    if p1 & 0x8000:
        p1 -= 0x10000
    p2 = (prev_state >> 16) & 0xFFFF
    if p2 & 0x8000:
        p2 -= 0x10000
    acc = d + (p1 * 2) + p2
    scaled = acc * 252
    pcm = max(-32768, min(32767, scaled))
    new_state = (((p1 & 0xFFFF) << 16) | (d & 0xFFFF)) & 0xFFFFFFFF
    return pcm, new_state


def pcm_peak_to_vu(peak_abs: int) -> int:
    thresholds = (1, 128, 256, 512, 1024, 2048, 3072, 4608, 6144, 8192, 11264, 14336, 18432, 23552, 28672)
    vu = 0
    for t in thresholds:
        if peak_abs >= t:
            vu += 1
    return vu


def pcm16_to_ulaw(sample_s16: int) -> int:
    """Bit-exact ITU-T G.711 u-law encoder matching `SiloMic.pcm16ToUlawPure`."""
    r = sample_s16 & 0xFFFF
    neg = (r & 0x8000) != 0
    sign = 0x80 if neg else 0x00
    mag = ((0x10000 - r) & 0xFFFF) if neg else r
    if mag > 32635:
        mag = 32635
    biased = mag + 132
    exp = 0
    for e, th in ((7, 16384), (6, 8192), (5, 4096), (4, 2048), (3, 1024), (2, 512), (1, 256)):
        if biased >= th:
            exp = e
            break
    mant = (biased >> (exp + 3)) & 0x0F
    return (sign | (exp << 4) | mant) ^ 0xFF


def decode_probe_ack(payload: bytes) -> dict:
    if len(payload) < 16:
        raise ValueError(f"short probe ACK ({len(payload)} B)")
    rails_w, aoc_w = struct.unpack_from("<QQ", payload, 0)
    return {
        "rails_ok": (rails_w >> 63) & 1,
        "en_mask": (rails_w >> 56) & 0x7,
        "s2mpg15_id": (rails_w >> 48) & 0xFF,
        "l20m_dmic1": rails_w & 0xFF,
        "l19s_dmic3": (rails_w >> 8) & 0xFF,
        "l20s_dmic2": (rails_w >> 16) & 0xFF,
        "pd_aoc_on": (aoc_w >> 63) & 1,
        "pcu_ok": (aoc_w >> 62) & 1,
        "aoc_req": (aoc_w >> 40) & 0xFFFF,
        "pd_aoc_status": (aoc_w >> 32) & 0xFF,
        "pcu_rev": aoc_w & 0xFFFFFFFF,
    }


def write_pcm16_wav(path: str, pcm_bytes: bytes, sample_rate: int = 16000) -> None:
    with wave.open(path, "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sample_rate)
        wf.writeframes(pcm_bytes)


class SiloUsbMicLink:
    """Zero-pip-dependency macOS libusb-1.0 bulk link to Silo EL2 (18d1:5110)."""

    def __init__(self):
        self.lib = self._load_libusb()
        self.ctx = ctypes.c_void_p()
        rc = self.lib.libusb_init(ctypes.byref(self.ctx))
        if rc != 0:
            raise RuntimeError(f"libusb_init failed: {rc}")
        self.lib.libusb_open_device_with_vid_pid.restype = ctypes.c_void_p
        self.handle = self.lib.libusb_open_device_with_vid_pid(self.ctx, VID, PID)
        if not self.handle:
            self.lib.libusb_exit(self.ctx)
            raise RuntimeError(f"Silo EL2 USB device {VID:04x}:{PID:04x} not found")
        rc = self.lib.libusb_claim_interface(ctypes.c_void_p(self.handle), 0)
        if rc != 0:
            self.close()
            raise RuntimeError(f"libusb_claim_interface failed: {rc}")
        self.seq = 1

    @staticmethod
    def _load_libusb():
        for cand in (
            "/opt/homebrew/lib/libusb-1.0.dylib",
            "/usr/local/lib/libusb-1.0.dylib",
            "libusb-1.0.dylib",
            "libusb-1.0.so.0",
        ):
            if os.path.exists(cand) or "/" not in cand:
                try:
                    return ctypes.CDLL(cand)
                except OSError:
                    pass
        raise RuntimeError("libusb-1.0 not found (install via `brew install libusb`)")

    def close(self):
        if getattr(self, "handle", None):
            self.lib.libusb_release_interface(ctypes.c_void_p(self.handle), 0)
            self.lib.libusb_close(ctypes.c_void_p(self.handle))
            self.handle = None
        if getattr(self, "ctx", None):
            self.lib.libusb_exit(self.ctx)
            self.ctx = None

    def xfer(self, cmd: int, payload: bytes = b"", timeout_ms: int = 1500):
        seq = self.seq & 0xFF
        self.seq = (self.seq + 1) & 0xFF
        pkt = smic_encode(cmd, seq, payload)
        out_buf = (ctypes.c_ubyte * len(pkt)).from_buffer_copy(pkt)
        xferred = ctypes.c_int(0)
        rc = self.lib.libusb_bulk_transfer(
            ctypes.c_void_p(self.handle), EP_OUT, out_buf, len(pkt), ctypes.byref(xferred), timeout_ms
        )
        if rc != 0:
            raise RuntimeError(f"USB bulk OUT error {rc}")
        in_buf = (ctypes.c_ubyte * 512)()
        deadline = time.monotonic() + (timeout_ms / 1000.0)
        acc = bytearray()
        while time.monotonic() < deadline:
            rx_n = ctypes.c_int(0)
            rc = self.lib.libusb_bulk_transfer(
                ctypes.c_void_p(self.handle), EP_IN, in_buf, 512, ctypes.byref(rx_n), 250
            )
            if rc == 0 and rx_n.value > 0:
                acc.extend(bytes(in_buf[: rx_n.value]))
                idx = acc.find(SMIC_MAGIC)
                if idx >= 0 and len(acc) >= idx + SMIC_HEADER_LEN:
                    _, rcmd, rseq, rplen, _ = struct.unpack_from("<2sBBHH", acc, idx)
                    if len(acc) >= idx + SMIC_HEADER_LEN + rplen:
                        dec = smic_decode(bytes(acc[idx : idx + SMIC_HEADER_LEN + rplen]))
                        if dec and dec[1] == seq:
                            return dec
        raise TimeoutError(f"Timed out waiting for SMIC ACK (cmd={cmd}, seq={seq})")


def run_self_test() -> int:
    # 1. CRC-16-CCITT canonical vector & protocol magic disjointness
    assert crc16_ccitt(b"123456789") == 0x29B1
    assert SMIC_MAGIC not in OTHER_MAGICS
    print("  [PASS 1/6] SMIC CRC-16-CCITT ('123456789'==0x29B1) & magic 'MC' disjointness")

    # 2. SMIC framing round-trip & 1-bit CRC rejection
    pkt = smic_encode(MC_CMD_CAPTURE_PCM, 42, struct.pack("<I", 160))
    dec = smic_decode(pkt)
    assert dec == (MC_CMD_CAPTURE_PCM, 42, struct.pack("<I", 160))
    bad = bytearray(pkt)
    bad[-1] ^= 1
    assert smic_decode(bytes(bad)) is None
    print("  [PASS 2/6] SMIC framing encode/decode & 1-bit CRC corruption rejection")

    # 3. 3rd-order CIC PDM-to-PCM decimator parity with SiloMic.lean
    pcm_sil, _ = cic_decimate_word(0xAAAAAAAA, 0)
    assert pcm_sil == 0
    st = 0
    for _ in range(3):
        pcm_pos, st = cic_decimate_word(0xFFFFFFFF, st)
    assert pcm_pos == 32256
    st = 0
    for _ in range(3):
        pcm_neg, st = cic_decimate_word(0x00000000, st)
    assert pcm_neg == -32256
    print("  [PASS 3/6] 3rd-order CIC PDM decimator parity (silence=0, +FS=32256, -FS=-32256)")

    # 4. VU meter & ITU-T G.711 u-law parity with SiloMic.lean
    assert pcm_peak_to_vu(0) == 0 and pcm_peak_to_vu(4000) == 7 and pcm_peak_to_vu(32767) == 15
    assert pcm16_to_ulaw(0) == 0xFF and pcm16_to_ulaw(32767) == 0x80 and pcm16_to_ulaw(-32768) == 0x00
    print("  [PASS 4/6] Audio VU bar (0..15) & ITU-T G.711 u-law bit-exact parity")

    # 5. Probe ACK decoder (DMIC1/2/3 PMIC rails + pd_aoc status)
    rails_w = (1 << 63) | (7 << 56) | (0x15 << 48) | (0xEE << 16) | (0xEE << 8) | 0xEE
    aoc_w = (0 << 63) | (0x0001 << 40) | (0x00 << 32)
    info = decode_probe_ack(struct.pack("<QQ", rails_w, aoc_w))
    assert info["rails_ok"] == 1 and info["en_mask"] == 7 and info["pd_aoc_on"] == 0
    print("  [PASS 5/6] DMIC1/2/3 rail + pd_aoc probe ACK decoding")

    # 6. 16-bit mono PCM WAV writer round-trip
    with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as tf:
        wav_path = tf.name
    try:
        samples = struct.pack("<4h", 0, 16384, -16384, 0)
        write_pcm16_wav(wav_path, samples, 16000)
        with wave.open(wav_path, "rb") as wf:
            assert wf.getnchannels() == 1 and wf.getsampwidth() == 2 and wf.getframerate() == 16000
            assert wf.readframes(4) == samples
    finally:
        if os.path.exists(wav_path):
            os.remove(wav_path)
    print("  [PASS 6/6] 16-bit mono 16 kHz PCM WAV export round-trip")
    print("ALL 6/6 Silo Mic mic_ctl.py self-tests PASSED!")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Silo EL2 Pixel 9 Pro XL Microphone Controller (SMIC)")
    ap.add_argument("--self-test", action="store_true", help="Run offline SMIC/CIC/u-law/WAV self-tests")
    ap.add_argument("--probe", action="store_true", help="Probe DMIC1/2/3 PMIC rails & pd_aoc status")
    ap.add_argument("--rails-on", action="store_true", help="Enable L20M_DMIC1, L19S_DMIC3, L20S_DMIC2")
    ap.add_argument("--rails-off", action="store_true", help="Disable L20M_DMIC1, L19S_DMIC3, L20S_DMIC2")
    ap.add_argument("--capture-wav", metavar="OUT.WAV", help="Capture mono 16-bit PCM WAV from Silo Mic")
    ap.add_argument("--seconds", type=float, default=2.0, help="Capture duration in seconds (default: 2.0)")
    ap.add_argument("--rate", type=int, default=16000, help="PCM sample rate Hz (default: 16000)")
    args = ap.parse_args()

    if args.self_test:
        return run_self_test()
    if not (args.probe or args.rails_on or args.rails_off or args.capture_wav):
        ap.print_help()
        return 0

    link = SiloUsbMicLink()
    try:
        if args.rails_on:
            _, _, pay = link.xfer(MC_CMD_RAILS_ON)
            info = decode_probe_ack(pay)
            print(f"DMIC RAILS ON: mask=0x{info['en_mask']:x} L20M=0x{info['l20m_dmic1']:02x} "
                  f"L19S=0x{info['l19s_dmic3']:02x} L20S=0x{info['l20s_dmic2']:02x}")
        if args.rails_off:
            _, _, pay = link.xfer(MC_CMD_RAILS_OFF)
            info = decode_probe_ack(pay)
            print(f"DMIC RAILS OFF: mask=0x{info['en_mask']:x} L20M=0x{info['l20m_dmic1']:02x} "
                  f"L19S=0x{info['l19s_dmic3']:02x} L20S=0x{info['l20s_dmic2']:02x}")
        if args.probe:
            _, _, pay = link.xfer(MC_CMD_PROBE)
            info = decode_probe_ack(pay)
            print(
                f"DMIC Rails: ok={info['rails_ok']} enMask=0x{info['en_mask']:x} "
                f"S2MPG15=0x{info['s2mpg15_id']:02x} L20M_DMIC1=0x{info['l20m_dmic1']:02x} "
                f"L19S_DMIC3=0x{info['l19s_dmic3']:02x} L20S_DMIC2=0x{info['l20s_dmic2']:02x}"
            )
            print(
                f"AoC PD:     on={info['pd_aoc_on']} pcuOk={info['pcu_ok']} "
                f"status=0x{info['pd_aoc_status']:02x} aoc_req=0x{info['aoc_req']:04x} "
                f"pcuRev=0x{info['pcu_rev']:08x}"
            )
            if not info["pd_aoc_on"]:
                print("Note: pd_aoc is OFF (fused komodo AoC requires Trusty/GSA HWMGR_START to run PDM DSP).")
        if args.capture_wav:
            total_samples = max(1, int(args.seconds * args.rate))
            pcm_out = bytearray()
            chunk_samples = 240  # 480 B <= 504 B SMIC payload
            while len(pcm_out) // 2 < total_samples:
                want = min(chunk_samples, total_samples - (len(pcm_out) // 2))
                _, _, pay = link.xfer(MC_CMD_CAPTURE_PCM, struct.pack("<I", want))
                if len(pay) < 2:
                    print("AoC capture ring offline (0 PCM bytes returned); stopping capture.")
                    break
                pcm_out.extend(pay)
            write_pcm16_wav(args.capture_wav, bytes(pcm_out), args.rate)
            print(f"Wrote {len(pcm_out) // 2} samples ({len(pcm_out)} B) to {args.capture_wav}")
    finally:
        link.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
