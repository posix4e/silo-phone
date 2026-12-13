#!/usr/bin/env python3
"""Silo EL2 Direct Zero-Proxy Wi-Fi 7 Beeper Desktop Provisioning & Sync CLI.

Zero pip dependencies — uses Python stdlib + macOS libusb-1.0 via ctypes (`18d1:5110`).
Provisions the Pixel 9 Pro XL's `@[secret]` encrypted Vault (`SVL1`, SiloSecretStore.lean) with:
  - Slot 0 (`beeper_token`): Beeper Desktop Client API Bearer token (read from env var, never hardcoded!)
  - Slot 1 (`beeper_host`):  `<ipv4>:<port>` (e.g. `<lan-ip>:23373`)
Then triggers direct untethered Wi-Fi 7 HTTP sync (`'y'`) directly from Pixel -> Beeper Desktop
with ZERO Python proxy!

Usage:
  python3 beeper_direct_setup.py --self-test
  BEEPER_TOKEN=... python3 beeper_direct_setup.py --host <lan-ip> [--port 23373] [--pin 1337]
  python3 beeper_direct_setup.py --host <lan-ip> --allow-empty-token  # unauthenticated 401/health probe
  python3 beeper_direct_setup.py --sync-now
"""
import argparse
import ctypes
import os
import socket
import struct
import sys
import time

# Silo EL2 High-Speed USB-C Bulk Gadget (SiloUsb.lean)
VID = 0x18D1
PID = 0x5110
EP_OUT = 0x01
EP_IN = 0x81

# SVL1 Framing Constants (bit-identical to drivers/vault/SiloSecretStore.lean & vault_ctl.py)
SVL1_MAGIC = b"VL"
SVL1_HEADER_LEN = 8
SVL1_MAX_PAYLOAD = 496
SVL1_MAX_FRAME = 512

VL_CMD_STATUS = 1
VL_CMD_UNLOCK = 2
VL_CMD_PUT = 4

VL_ACK_STATUS = 0x81
VL_ACK_UNLOCK = 0x82
VL_ACK_PUT = 0x84

SLOT_BEEPER_TOKEN = 0
SLOT_BEEPER_HOST = 1
SLOT_LABEL_BYTES = 16
SLOT_MAX_PT_BYTES = 48

LABEL_BEEPER_TOKEN = b"beeper_token"
LABEL_BEEPER_HOST = b"beeper_host"


# ============================================================================
# SVL1 Framing, PIN BCD & Host:Port Encoding Helpers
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


def pack_svl1(cmd_type: int, seq: int, payload: bytes = b"") -> bytes:
    if len(payload) > SVL1_MAX_PAYLOAD:
        raise ValueError(f"SVL1 payload too large: {len(payload)}")
    hdr6 = struct.pack("<2sBBH", SVL1_MAGIC, cmd_type & 0xFF, seq & 0xFF, len(payload))
    crc = crc16_ccitt(hdr6 + payload)
    return hdr6 + struct.pack("<H", crc) + payload


def extract_svl1(buf: bytearray, expected_acks: set[int]):
    while True:
        idx = buf.find(SVL1_MAGIC)
        if idx < 0:
            if buf and buf[-1] == SVL1_MAGIC[0]:
                del buf[:-1]
            else:
                buf.clear()
            return None
        if idx > 0:
            del buf[:idx]
        if len(buf) < SVL1_HEADER_LEN:
            return None
        _, cmd, seq, plen, rx_crc = struct.unpack("<2sBBHH", buf[:SVL1_HEADER_LEN])
        if cmd not in expected_acks or plen > SVL1_MAX_PAYLOAD:
            del buf[:1]
            continue
        need = SVL1_HEADER_LEN + plen
        if len(buf) < need:
            return None
        cand = bytes(buf[:need])
        if crc16_ccitt(cand[:6] + cand[SVL1_HEADER_LEN:]) != rx_crc:
            del buf[:1]
            continue
        del buf[:need]
        return cmd, seq, cand[SVL1_HEADER_LEN:]


def pack_pin_bcd(pin_str: str) -> tuple[int, int]:
    if not pin_str.isdigit() or not (4 <= len(pin_str) <= 8):
        raise ValueError("PIN must be 4 to 8 decimal digits (0-9)")
    packed = 0
    for ch in pin_str:
        packed = (packed << 4) | (ord(ch) - ord("0"))
    return packed, len(pin_str)


def encode_host_port(host_ip: str, port: int) -> bytes:
    """Validate IPv4 + TCP port and return canonical ASCII `a.b.c.d:port` (<= 21 B)."""
    try:
        raw_ip = socket.inet_aton(host_ip.strip())
    except OSError as exc:
        raise ValueError(f"Invalid IPv4 host address {host_ip!r}") from exc
    if not (1 <= port <= 65535):
        raise ValueError(f"Port must be 1..65535, got {port}")
    canon = socket.inet_ntoa(raw_ip)
    encoded = f"{canon}:{port}".encode("ascii")
    if len(encoded) > SLOT_MAX_PT_BYTES:
        raise ValueError("Encoded host:port exceeds 48 bytes")
    return encoded


def build_svl1_unlock_payload(pin_str: str) -> bytes:
    pin_p, pin_l = pack_pin_bcd(pin_str)
    return struct.pack("<QI", pin_p, pin_l)


def build_svl1_put_payload(slot: int, label: bytes, secret: bytes) -> bytes:
    if not (0 <= slot < 8):
        raise ValueError(f"Vault slot must be 0..7, got {slot}")
    if len(secret) == 0 or len(secret) > SLOT_MAX_PT_BYTES:
        raise ValueError(f"Vault secret must be 1..{SLOT_MAX_PT_BYTES} bytes, got {len(secret)}")
    lbl16 = label[:SLOT_LABEL_BYTES].ljust(SLOT_LABEL_BYTES, b"\x00")
    return bytes([slot, len(secret)]) + lbl16 + secret


def parse_direct_sync_log(text: str) -> dict:
    """Summarize live Pixel direct-Beeper Wi-Fi sync log output."""
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    http_status = 0
    chats = 0
    for ln in lines:
        up = ln.upper()
        if "STATUS=" in up:
            tok = up.split("STATUS=", 1)[1].split()[0].strip(",;.")
            if tok.isdigit():
                http_status = int(tok)
        elif "HTTP " in up:
            parts = up.split("HTTP ", 1)[1].split()
            if parts and parts[0].isdigit():
                http_status = int(parts[0])
        if "CHATS=" in up:
            tok = up.split("CHATS=", 1)[1].split()[0].strip(",;.")
            if tok.isdigit():
                chats = int(tok)
    return {
        "http_status": http_status,
        "chats": chats,
        "lines": lines,
        "ok": http_status in (200, 401),
    }


# ============================================================================
# macOS libusb-1.0 Transport (Zero Pip Deps)
# ============================================================================

class SiloUsbDirectLink:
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
                lib.libusb_open_device_with_vid_pid.argtypes = [ctypes.c_void_p, ctypes.c_uint16, ctypes.c_uint16]
                lib.libusb_open_device_with_vid_pid.restype = ctypes.c_void_p
                lib.libusb_claim_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
                lib.libusb_release_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
                lib.libusb_close.argtypes = [ctypes.c_void_p]
                lib.libusb_bulk_transfer.argtypes = [
                    ctypes.c_void_p, ctypes.c_ubyte, ctypes.POINTER(ctypes.c_ubyte),
                    ctypes.c_int, ctypes.POINTER(ctypes.c_int), ctypes.c_uint,
                ]
                return lib
            except OSError:
                continue
        raise RuntimeError("libusb-1.0 not found (install via `brew install libusb`)")

    def open(self, timeout_s: float = 10.0) -> None:
        if self.lib.libusb_init(ctypes.byref(self.ctx)) != 0:
            raise RuntimeError("libusb_init failed")
        deadline = time.monotonic() + timeout_s
        while time.monotonic() < deadline:
            h = self.lib.libusb_open_device_with_vid_pid(self.ctx, self.vid, self.pid)
            if h:
                if self.lib.libusb_claim_interface(h, 0) == 0:
                    self.handle = h
                    self.drain_rx()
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

    def drain_rx(self) -> None:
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

    def svl1_transact(self, cmd: int, seq: int, payload: bytes = b"", timeout_s: float = 3.0):
        t0 = time.monotonic()
        self.send_bytes(pack_svl1(cmd, seq, payload))
        expected = cmd | 0x80
        buf = (ctypes.c_ubyte * 512)()
        deadline = time.monotonic() + timeout_s
        while time.monotonic() < deadline:
            pkt = extract_svl1(self.rx_stream, {expected})
            if pkt is not None:
                return pkt[0], pkt[1], pkt[2], (time.monotonic() - t0) * 1000.0
            got = ctypes.c_int(0)
            rc = self.lib.libusb_bulk_transfer(self.handle, EP_IN, buf, 512, ctypes.byref(got), 100)
            if rc == 0 and got.value > 0:
                self.rx_stream.extend(bytes(buf[:got.value]))
        raise TimeoutError(f"Timed out waiting for SVL1 ack 0x{expected:02x}")

    def trigger_sync(self, trigger_char: str = "y", timeout_s: float = 8.0) -> str:
        self.drain_rx()
        self.send_bytes(trigger_char.encode("ascii"))
        buf = (ctypes.c_ubyte * 512)()
        chunks = bytearray()
        deadline = time.monotonic() + timeout_s
        last_rx = time.monotonic()
        while time.monotonic() < deadline:
            got = ctypes.c_int(0)
            rc = self.lib.libusb_bulk_transfer(self.handle, EP_IN, buf, 512, ctypes.byref(got), 150)
            if rc == 0 and got.value > 0:
                chunks.extend(bytes(buf[:got.value]))
                last_rx = time.monotonic()
                text = chunks.decode("utf-8", errors="replace")
                if "BEEPER DIRECT" in text.upper() and ("STATUS=" in text.upper() or "ERR" in text.upper()):
                    time.sleep(0.2)
                    break
            elif chunks and (time.monotonic() - last_rx) >= 1.5:
                break
        return chunks.decode("utf-8", errors="replace")


# ============================================================================
# Offline Self-Test Suite
# ============================================================================

def run_self_test() -> int:
    tests = []

    # 1. Host:port validation & encoding
    assert encode_host_port("192.0.2.10", 23373) == b"192.0.2.10:23373"
    assert encode_host_port("10.0.0.1", 8080) == b"10.0.0.1:8080"
    for bad_ip, bad_port in (("999.1.2.3", 23373), ("not-an-ip", 23373), ("192.0.2.1", 0), ("192.0.2.1", 70000)):
        try:
            encode_host_port(bad_ip, bad_port)
            raise AssertionError(f"Should reject ({bad_ip}, {bad_port})")
        except ValueError:
            pass
    tests.append("IPv4 host:port validation & canonical ASCII encoding")

    # 2. SVL1 unlock + Slot 0 (beeper_token) & Slot 1 (beeper_host) packing + CRC-16 + noise resync
    assert crc16_ccitt(b"123456789") == 0x29B1
    u_pay = build_svl1_unlock_payload("1337")
    assert u_pay == struct.pack("<QI", 0x1337, 4)
    p0 = build_svl1_put_payload(SLOT_BEEPER_TOKEN, LABEL_BEEPER_TOKEN, b"test-bearer-token-value")
    p1 = build_svl1_put_payload(SLOT_BEEPER_HOST, LABEL_BEEPER_HOST, encode_host_port("192.0.2.10", 23373))
    assert p0[0] == 0 and p0[1] == len(b"test-bearer-token-value") and p0[2:18] == LABEL_BEEPER_TOKEN.ljust(16, b"\x00")
    assert p1[0] == 1 and p1[1] == len(b"192.0.2.10:23373") and p1[18:] == b"192.0.2.10:23373"
    f0 = pack_svl1(VL_CMD_PUT, 2, p0)
    f1 = pack_svl1(VL_CMD_PUT, 3, p1)
    bad = bytearray(f0); bad[6] ^= 0xFF
    stream = bytearray(b"NOISE_LOG\n" + bytes(bad) + f0 + f1)
    r0 = extract_svl1(stream, {VL_CMD_PUT})
    r1 = extract_svl1(stream, {VL_CMD_PUT})
    assert r0 == (VL_CMD_PUT, 2, p0) and r1 == (VL_CMD_PUT, 3, p1)
    tests.append("SVL1 unlock + Slot 0 (beeper_token) / Slot 1 (beeper_host) framing & CRC rejection")

    # 3. Direct-sync response log summary parser
    ok_log = "BEEPER DIRECT SYNC: host=192.0.2.10:23373 STATUS=200 CHATS=4 rtt=18ms\n"
    s_ok = parse_direct_sync_log(ok_log)
    assert s_ok["ok"] and s_ok["http_status"] == 200 and s_ok["chats"] == 4
    unauth_log = "BEEPER DIRECT SYNC: STATUS=401 CHATS=0\n"
    s_401 = parse_direct_sync_log(unauth_log)
    assert s_401["ok"] and s_401["http_status"] == 401
    tests.append("Direct zero-proxy Wi-Fi 7 Beeper sync log parser (HTTP 200 & 401 probe)")

    for i, name in enumerate(tests, 1):
        print(f"  [PASS {i}/{len(tests)}] {name}")
    print(f"ALL {len(tests)}/{len(tests)} Silo beeper_direct_setup.py self-tests PASSED!")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Silo EL2 Direct Zero-Proxy Wi-Fi 7 Beeper Provisioning & Sync CLI")
    ap.add_argument("--self-test", action="store_true", help="Run offline SVL1/host:port/sync-parser self-tests")
    ap.add_argument("--host", help="LAN IPv4 address of Beeper Desktop host (e.g. 192.168.x.y)")
    ap.add_argument("--port", type=int, default=23373, help="Beeper Desktop Client API port (default: 23373)")
    ap.add_argument("--pin", default="1337", help="Silo Vault PIN to unlock before provisioning (default: 1337)")
    ap.add_argument("--token-env", default="BEEPER_TOKEN", help="Env var holding Beeper Bearer token (default: BEEPER_TOKEN)")
    ap.add_argument("--allow-empty-token", action="store_true", help="Provision host only (for unauthenticated 401/health probe)")
    ap.add_argument("--no-sync", action="store_true", help="Provision Vault slots without triggering immediate Wi-Fi sync")
    ap.add_argument("--sync-now", action="store_true", help="Trigger direct Wi-Fi 7 Beeper sync on Pixel without re-provisioning")
    ap.add_argument("--trigger", default="y", help="USB ASCII trigger character for direct Beeper sync (default: 'y')")
    ap.add_argument("--timeout", type=float, default=10.0, help="USB open timeout seconds")
    args = ap.parse_args()

    if args.self_test:
        return run_self_test()

    if not args.host and not args.sync_now:
        ap.print_help()
        return 1

    token_bytes = b""
    host_bytes = b""
    if args.host:
        host_bytes = encode_host_port(args.host, args.port)
        raw_tok = os.environ.get(args.token_env, "").strip()
        if raw_tok:
            token_bytes = raw_tok.encode("utf-8")
            if len(token_bytes) > SLOT_MAX_PT_BYTES:
                print(f"ERROR: Token in ${args.token_env} is {len(token_bytes)} B (Vault slot max is {SLOT_MAX_PT_BYTES} B).", file=sys.stderr)
                return 1
        elif not args.allow_empty_token:
            print(f"ERROR: Set ${args.token_env} in environment (or pass --allow-empty-token for a 401 health probe).", file=sys.stderr)
            return 1

    link = SiloUsbDirectLink()
    link.open(timeout_s=args.timeout)
    seq = 1
    try:
        if args.host:
            _, _, upay, urtt = link.svl1_transact(VL_CMD_UNLOCK, seq, build_svl1_unlock_payload(args.pin))
            seq = (seq + 1) & 0xFF
            uok, fp32 = struct.unpack("<II", upay)
            print(f"[VAULT] UNLOCK ({urtt:.2f} ms): {'OK' if uok else 'DENIED'}  FP=0x{fp32:08x}")
            if not uok:
                return 2

            if token_bytes:
                p0 = build_svl1_put_payload(SLOT_BEEPER_TOKEN, LABEL_BEEPER_TOKEN, token_bytes)
                _, _, r0, t0 = link.svl1_transact(VL_CMD_PUT, seq, p0)
                seq = (seq + 1) & 0xFF
                ok0, _ = struct.unpack("<II", r0)
                print(f"[VAULT] PUT slot[0] beeper_token ({len(token_bytes)} B, redacted, {t0:.2f} ms): {'STORED' if ok0 else 'FAILED'}")
                if not ok0:
                    return 3

            p1 = build_svl1_put_payload(SLOT_BEEPER_HOST, LABEL_BEEPER_HOST, host_bytes)
            _, _, r1, t1 = link.svl1_transact(VL_CMD_PUT, seq, p1)
            seq = (seq + 1) & 0xFF
            ok1, _ = struct.unpack("<II", r1)
            print(f"[VAULT] PUT slot[1] beeper_host ({host_bytes.decode('ascii')}, {t1:.2f} ms): {'STORED' if ok1 else 'FAILED'}")
            if not ok1:
                return 3

        if args.sync_now or (args.host and not args.no_sync):
            print(f"[BEEPER] Triggering direct untethered Wi-Fi 7 sync ('{args.trigger}')...")
            log = link.trigger_sync(trigger_char=args.trigger)
            if log.strip():
                print(log.rstrip())
            summary = parse_direct_sync_log(log)
            if summary["http_status"]:
                print(f"[BEEPER] Direct sync summary: HTTP {summary['http_status']}  chats={summary['chats']}")
            else:
                print("[BEEPER] Sync trigger sent (check Pixel OLED Beeper tab / `silo_ctl.py log`).")
        return 0
    finally:
        link.close()


if __name__ == "__main__":
    raise SystemExit(main())
