#!/usr/bin/env python3
"""
Silo EL2 USB-C Host Console (macOS / Linux)
Connects to Google Pixel 9 Pro XL (komodo) running pure-Lean SiloUsb DWC3 Gadget:
  - VID: 0x18D1 (Google)
  - PID: 0x5110 (Silo EL2 Console)
  - Interface 0: Vendor Bulk (EP1 OUT = 0x01, EP1 IN = 0x81)

Works out-of-the-box with either:
  1. pyusb (`pip install pyusb`), OR
  2. Direct ctypes binding to Homebrew/system `libusb-1.0.dylib` (zero pip dependencies).
"""

import argparse
import ctypes
import ctypes.util
import os
import select
import sys
import threading
import time

VID = 0x18D1
PID = 0x5110
INTF = 0
EP_OUT = 0x01
EP_IN = 0x81

LIBUSB_SUCCESS = 0
LIBUSB_ERROR_TIMEOUT = -7
LIBUSB_ERROR_NO_DEVICE = -4
LIBUSB_ERROR_PIPE = -9


class CtypesLibUsbTransport:
    """Zero-dependency ctypes wrapper around libusb-1.0."""

    def __init__(self) -> None:
        candidates = [
            "/opt/homebrew/lib/libusb-1.0.dylib",
            "/usr/local/lib/libusb-1.0.dylib",
            ctypes.util.find_library("usb-1.0"),
        ]
        self.lib = None
        for path in candidates:
            if path and os.path.exists(path):
                self.lib = ctypes.CDLL(path)
                break
            if path and not path.startswith("/"):
                try:
                    self.lib = ctypes.CDLL(path)
                    break
                except OSError:
                    pass
        if self.lib is None:
            raise RuntimeError(
                "libusb-1.0 not found. Install via `brew install libusb` or `pip install pyusb`."
            )

        self.lib.libusb_init.argtypes = [ctypes.POINTER(ctypes.c_void_p)]
        self.lib.libusb_init.restype = ctypes.c_int
        self.lib.libusb_exit.argtypes = [ctypes.c_void_p]
        self.lib.libusb_open_device_with_vid_pid.argtypes = [
            ctypes.c_void_p,
            ctypes.c_uint16,
            ctypes.c_uint16,
        ]
        self.lib.libusb_open_device_with_vid_pid.restype = ctypes.c_void_p
        self.lib.libusb_close.argtypes = [ctypes.c_void_p]
        self.lib.libusb_claim_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
        self.lib.libusb_claim_interface.restype = ctypes.c_int
        self.lib.libusb_release_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
        self.lib.libusb_release_interface.restype = ctypes.c_int
        self.lib.libusb_get_device.argtypes = [ctypes.c_void_p]
        self.lib.libusb_get_device.restype = ctypes.c_void_p
        self.lib.libusb_get_device_speed.argtypes = [ctypes.c_void_p]
        self.lib.libusb_get_device_speed.restype = ctypes.c_int
        self.lib.libusb_get_string_descriptor_ascii.argtypes = [
            ctypes.c_void_p,
            ctypes.c_uint8,
            ctypes.c_char_p,
            ctypes.c_int,
        ]
        self.lib.libusb_get_string_descriptor_ascii.restype = ctypes.c_int
        self.lib.libusb_bulk_transfer.argtypes = [
            ctypes.c_void_p,
            ctypes.c_uint8,
            ctypes.c_char_p,
            ctypes.c_int,
            ctypes.POINTER(ctypes.c_int),
            ctypes.c_uint,
        ]
        self.lib.libusb_bulk_transfer.restype = ctypes.c_int

        self.ctx = ctypes.c_void_p()
        rc = self.lib.libusb_init(ctypes.byref(self.ctx))
        if rc != LIBUSB_SUCCESS:
            raise RuntimeError(f"libusb_init failed: {rc}")
        self.handle = None

    def open(self, vid: int, pid: int) -> bool:
        h = self.lib.libusb_open_device_with_vid_pid(self.ctx, vid, pid)
        if not h:
            return False
        rc = self.lib.libusb_claim_interface(h, INTF)
        if rc != LIBUSB_SUCCESS:
            self.lib.libusb_close(h)
            raise RuntimeError(f"libusb_claim_interface(0) failed: {rc}")
        self.handle = h
        return True

    def describe(self) -> str:
        speeds = {0: "Unknown", 1: "Low (1.5M)", 2: "Full (12M)", 3: "High (480M)", 4: "Super (5G)"}
        dev = self.lib.libusb_get_device(self.handle)
        spd = speeds.get(self.lib.libusb_get_device_speed(dev), "?")
        strs = []
        for idx, label in [(1, "Mfg"), (2, "Product"), (3, "Serial")]:
            buf = ctypes.create_string_buffer(128)
            n = self.lib.libusb_get_string_descriptor_ascii(self.handle, idx, buf, len(buf))
            if n > 0:
                strs.append(f"{label}={buf.raw[:n].decode('ascii', 'replace')!r}")
        return f"speed={spd} " + " ".join(strs)

    def read(self, size: int = 512, timeout_ms: int = 200) -> bytes:
        buf = ctypes.create_string_buffer(size)
        transferred = ctypes.c_int(0)
        rc = self.lib.libusb_bulk_transfer(
            self.handle, EP_IN, buf, size, ctypes.byref(transferred), timeout_ms
        )
        if rc == LIBUSB_SUCCESS:
            return buf.raw[: transferred.value]
        if rc == LIBUSB_ERROR_TIMEOUT:
            return b""
        raise OSError(f"libusb bulk IN error {rc}")

    def write(self, data: bytes, timeout_ms: int = 1000) -> int:
        buf = ctypes.create_string_buffer(data, len(data))
        transferred = ctypes.c_int(0)
        rc = self.lib.libusb_bulk_transfer(
            self.handle, EP_OUT, buf, len(data), ctypes.byref(transferred), timeout_ms
        )
        if rc != LIBUSB_SUCCESS:
            raise OSError(f"libusb bulk OUT error {rc}")
        return transferred.value

    def close(self) -> None:
        if self.handle:
            self.lib.libusb_release_interface(self.handle, INTF)
            self.lib.libusb_close(self.handle)
            self.handle = None
        if self.ctx:
            self.lib.libusb_exit(self.ctx)
            self.ctx = None


class PyUsbTransport:
    """pyusb backend when `usb.core` is installed."""

    def __init__(self) -> None:
        import usb.core
        import usb.util

        self._core = usb.core
        self._util = usb.util
        self.dev = None

    def open(self, vid: int, pid: int) -> bool:
        dev = self._core.find(idVendor=vid, idProduct=pid)
        if dev is None:
            return False
        try:
            dev.set_configuration()
        except Exception:
            pass
        self._util.claim_interface(dev, INTF)
        self.dev = dev
        return True

    def describe(self) -> str:
        parts = []
        for idx, label in [(1, "Mfg"), (2, "Product"), (3, "Serial")]:
            try:
                s = self._util.get_string(self.dev, idx)
                if s:
                    parts.append(f"{label}={s!r}")
            except Exception:
                pass
        return " ".join(parts) or "(pyusb connected)"

    def read(self, size: int = 512, timeout_ms: int = 200) -> bytes:
        try:
            return bytes(self.dev.read(EP_IN, size, timeout=timeout_ms))
        except self._core.USBTimeoutError:
            return b""

    def write(self, data: bytes, timeout_ms: int = 1000) -> int:
        return int(self.dev.write(EP_OUT, data, timeout=timeout_ms))

    def close(self) -> None:
        if self.dev is not None:
            try:
                self._util.release_interface(self.dev, INTF)
            except Exception:
                pass
            self._util.dispose_resources(self.dev)
            self.dev = None


def make_transport():
    try:
        import usb.core  # noqa: F401
        return PyUsbTransport()
    except ImportError:
        return CtypesLibUsbTransport()


def format_rx(data: bytes, hex_mode: bool) -> str:
    if hex_mode:
        return " ".join(f"{b:02x}" for b in data) + "\n"
    return data.decode("utf-8", errors="replace")


def main() -> int:
    ap = argparse.ArgumentParser(description="Silo EL2 USB-C Bulk Console (VID 0x18D1 PID 0x5110)")
    ap.add_argument("--vid", type=lambda s: int(s, 0), default=VID, help="USB Vendor ID (default 0x18D1)")
    ap.add_argument("--pid", type=lambda s: int(s, 0), default=PID, help="USB Product ID (default 0x5110)")
    ap.add_argument("--hex", action="store_true", help="Display received bytes as hex dump")
    ap.add_argument("--probe", action="store_true", help="Connect, print descriptors, and exit")
    ap.add_argument("--send", type=str, default=None, help="Send one message over EP1 OUT, read reply, and exit")
    ap.add_argument("--wait", type=float, default=0.0, help="Seconds to wait for device (0 = forever)")
    args = ap.parse_args()

    tr = make_transport()
    deadline = time.monotonic() + args.wait if args.wait > 0 else None

    print(
        f"[silo-usb] Waiting for VID=0x{args.vid:04X} PID=0x{args.pid:04X} "
        f"('Silo EL2 Console')...",
        file=sys.stderr,
    )
    while not tr.open(args.vid, args.pid):
        if deadline is not None and time.monotonic() >= deadline:
            print("[silo-usb] Timed out waiting for device.", file=sys.stderr)
            tr.close()
            return 1
        time.sleep(0.25)

    try:
        print(f"[silo-usb] Connected! {tr.describe()}", file=sys.stderr)
        if args.probe:
            return 0

        if args.send is not None:
            payload = args.send.encode("utf-8")
            n = tr.write(payload)
            print(f"[silo-usb] TX {n} bytes -> EP1 OUT", file=sys.stderr)
            t_end = time.monotonic() + 1.0
            while time.monotonic() < t_end:
                chunk = tr.read(512, timeout_ms=200)
                if chunk:
                    sys.stdout.write(format_rx(chunk, args.hex))
                    sys.stdout.flush()
            return 0

        stop = threading.Event()

        def rx_worker() -> None:
            while not stop.is_set():
                try:
                    chunk = tr.read(512, timeout_ms=200)
                    if chunk:
                        sys.stdout.write(format_rx(chunk, args.hex))
                        sys.stdout.flush()
                except OSError as exc:
                    print(f"\n[silo-usb] Disconnected: {exc}", file=sys.stderr)
                    stop.set()
                    break

        t = threading.Thread(target=rx_worker, daemon=True)
        t.start()
        print("[silo-usb] Interactive console active (Ctrl-C to exit).", file=sys.stderr)

        while not stop.is_set():
            rlist, _, _ = select.select([sys.stdin], [], [], 0.2)
            if rlist:
                line = sys.stdin.readline()
                if not line:
                    break
                tr.write(line.encode("utf-8"))
        return 0
    except KeyboardInterrupt:
        print("\n[silo-usb] Exiting.", file=sys.stderr)
        return 0
    finally:
        tr.close()


if __name__ == "__main__":
    sys.exit(main())
