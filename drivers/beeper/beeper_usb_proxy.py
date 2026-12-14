#!/usr/bin/env python3
"""Silo EL2 <-> Beeper USB-C Host Proxy (macOS libusb-1.0 via ctypes, zero pip deps).

Bridges Google Pixel 9 Pro XL running Silo EL2 (USB-C High-Speed Bulk 18d1:5110,
EP1 OUT 0x01 / EP1 IN 0x81) to Beeper via:
  1. --demo             Interactive live USB-C test mode with 4 multi-network threads
                        (iMessage, WhatsApp, Signal, Slack) + live reply handling.
  2. --matrix-url URL   Live Matrix Client-Server v3 bridge (e.g. https://matrix.beeper.com
                        or a local E2EE Pantalaimon proxy http://127.0.0.1:8009).
  3. --beeper-local-url Live Beeper Desktop v4 Local API bridge (http://127.0.0.1:23373),
                        which handles Olm/Megolm E2EE decryption natively on the Mac.
  4. --self-test        Offline unit & wire-compatibility test suite (no hardware needed).

Wire protocol: SBP1 (Silo Beeper Protocol v1, matches drivers/beeper/SiloBeeper.lean bit-for-bit).
"""

from __future__ import annotations

import argparse
import ctypes
import dataclasses
import datetime
import json
import os
import queue
import select
import socket
import struct
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Callable, Dict, List, Optional, Tuple

# ---------------------------------------------------------------------------
# USB-C Gadget Identity (matches drivers/usb/SiloUsb.lean & silo_ctl.py)
# ---------------------------------------------------------------------------

VID = 0x18D1
PID = 0x5110
EP_OUT = 0x01  # Mac -> Silo EL2
EP_IN = 0x81   # Silo EL2 -> Mac

# ---------------------------------------------------------------------------
# SBP1 Wire Protocol Constants (matches drivers/beeper/SiloBeeper.lean)
# ---------------------------------------------------------------------------

SBP_MAGIC0 = 0xBE
SBP_MAGIC1 = 0x50
SBP_HEADER_LEN = 8
SBP_MAX_PAYLOAD = 56
SBP_MAX_FRAME = 64

MSG_INBOX_ITEM = 1     # Mac -> Silo (54 B payload)
MSG_SYNC_STATUS = 2    # Mac -> Silo (6 B payload)
MSG_QUICK_REPLY = 3    # Silo -> Mac (4 B payload)
MSG_COMPOSE_REPLY = 4  # Silo -> Mac (2..50 B payload)
MSG_READ_RECEIPT = 5   # Silo -> Mac (2 B payload)
MSG_ACK = 6            # Bidirectional (4 B payload)
MSG_PING = 7           # Bidirectional (0 or 4 B payload)
MSG_TEXT_REPLY = 8     # Silo -> Mac: QWERTY free-text reply ([slot, textLen(1..48), ascii...])

BEEPER_UDP_PORT = 5110
DEFAULT_BEEPER_LOCAL_URL = "http://127.0.0.1:23373"

ITEM_FLAG_ALERT_BEEP = 0x01
ITEM_FLAG_E2EE = 0x02
ITEM_FLAG_MUTED = 0x04
ITEM_FLAG_PINNED = 0x08

SYNC_FLAG_ONLINE = 0x01
SYNC_FLAG_E2EE = 0x02
SYNC_FLAG_DESKTOP_API = 0x04

NET_IMESSAGE = 0
NET_WHATSAPP = 1
NET_SIGNAL = 2
NET_SMS = 3
NET_SLACK = 4
NET_TELEGRAM = 5
NET_MATRIX = 6
NET_OTHER = 7

NET_NAMES: Dict[int, str] = {
    NET_IMESSAGE: "IMSG",
    NET_WHATSAPP: "WAPP",
    NET_SIGNAL: "SGNL",
    NET_SMS: "SMS",
    NET_SLACK: "SLCK",
    NET_TELEGRAM: "TGRM",
    NET_MATRIX: "MTRX",
    NET_OTHER: "OTHR",
}

NET_FROM_STR: Dict[str, int] = {
    "imessage": NET_IMESSAGE,
    "imsg": NET_IMESSAGE,
    "whatsapp": NET_WHATSAPP,
    "wapp": NET_WHATSAPP,
    "signal": NET_SIGNAL,
    "sgnl": NET_SIGNAL,
    "sms": NET_SMS,
    "rcs": NET_SMS,
    "gmessages": NET_SMS,
    "androidsms": NET_SMS,
    "slack": NET_SLACK,
    "slck": NET_SLACK,
    "telegram": NET_TELEGRAM,
    "tgrm": NET_TELEGRAM,
    "matrix": NET_MATRIX,
    "beeper": NET_MATRIX,
    "mtrx": NET_MATRIX,
}

QUICK_REPLIES: Tuple[str, ...] = (
    "OK",
    "ON MY WAY",
    "CALL ME",
    "YES",
    "NO",
)

ACK_OK = 0
ACK_ERR_CRC = 1
ACK_ERR_BOUNDS = 2
ACK_ERR_NOT_SENT = 3


# ---------------------------------------------------------------------------
# CRC-16/CCITT-FALSE & SBP1 Frame Codec (bit-exact with SiloBeeper.lean)
# ---------------------------------------------------------------------------

def crc16_ccitt(data: bytes, init: int = 0xFFFF) -> int:
    """CRC-16/CCITT-FALSE (poly 0x1021, init 0xFFFF), identical to SiloBeeper.crc16Byte."""
    crc = init & 0xFFFF
    for b in data:
        crc ^= (b & 0xFF) << 8
        for _ in range(8):
            if crc & 0x8000:
                crc = ((crc << 1) ^ 0x1021) & 0xFFFF
            else:
                crc = (crc << 1) & 0xFFFF
    return crc


def sanitize_ascii(text: str, max_len: int) -> bytes:
    """Sanitizes UTF-8 text into bounded printable ASCII (0x20..0x7E) zero-padded to max_len."""
    out = bytearray()
    for ch in text.replace("\n", " ").replace("\r", " ").replace("\t", " "):
        code = ord(ch)
        if 0x20 <= code <= 0x7E:
            out.append(code)
        else:
            out.append(ord("?"))
        if len(out) >= max_len:
            break
    if len(out) < max_len:
        out.extend(b"\x00" * (max_len - len(out)))
    return bytes(out[:max_len])


def valid_payload_len(msg_type: int, payload_len: int) -> bool:
    if payload_len > SBP_MAX_PAYLOAD:
        return False
    if msg_type == MSG_INBOX_ITEM:
        return payload_len == 54
    if msg_type == MSG_SYNC_STATUS:
        return payload_len == 6
    if msg_type == MSG_QUICK_REPLY:
        return payload_len == 4
    if msg_type == MSG_COMPOSE_REPLY:
        return 2 <= payload_len <= 50
    if msg_type == MSG_READ_RECEIPT:
        return payload_len == 2
    if msg_type == MSG_ACK:
        return payload_len == 4
    if msg_type == MSG_PING:
        return payload_len in (0, 4)
    if msg_type == MSG_TEXT_REPLY:
        return 3 <= payload_len <= 50
    return False


def encode_frame(msg_type: int, flags: int, seq: int, payload: bytes) -> bytes:
    """Encodes a verified SBP1 wire frame."""
    if not valid_payload_len(msg_type, len(payload)):
        raise ValueError(f"Invalid payload len {len(payload)} for msg_type {msg_type}")
    prefix = struct.pack(
        "<BBBBBB",
        SBP_MAGIC0,
        SBP_MAGIC1,
        msg_type & 0xFF,
        flags & 0xFF,
        seq & 0xFF,
        len(payload) & 0xFF,
    )
    crc = crc16_ccitt(prefix + payload)
    return prefix + struct.pack("<H", crc) + payload


@dataclasses.dataclass
class SbpFrame:
    msg_type: int
    flags: int
    seq: int
    payload: bytes
    crc: int


def decode_frame(raw: bytes) -> SbpFrame:
    """Decodes and CRC-validates a complete SBP1 frame."""
    if len(raw) < SBP_HEADER_LEN or len(raw) > SBP_MAX_FRAME:
        raise ValueError(f"Invalid frame length: {len(raw)}")
    b0, b1, msg_type, flags, seq, plen, crc_rx = struct.unpack_from("<BBBBBBH", raw, 0)
    if b0 != SBP_MAGIC0 or b1 != SBP_MAGIC1:
        raise ValueError(f"Bad magic: {b0:#x} {b1:#x}")
    if not valid_payload_len(msg_type, plen):
        raise ValueError(f"Invalid msg_type={msg_type} / payload_len={plen}")
    if len(raw) != SBP_HEADER_LEN + plen:
        raise ValueError(f"Frame length mismatch: got {len(raw)}, expected {SBP_HEADER_LEN + plen}")
    payload = raw[SBP_HEADER_LEN:]
    crc_calc = crc16_ccitt(raw[:6] + payload)
    if crc_calc != crc_rx:
        raise ValueError(f"CRC mismatch: rx={crc_rx:#06x} calc={crc_calc:#06x}")
    return SbpFrame(msg_type=msg_type, flags=flags, seq=seq, payload=payload, crc=crc_rx)


@dataclasses.dataclass
class InboxThread:
    slot: int
    room_id: str
    network: int
    sender: str
    preview: str
    unread: int
    hour: int
    minute: int
    e2ee: bool = True
    muted: bool = False
    pinned: bool = False
    last_event_id: str = ""


def encode_inbox_item(thread: InboxThread, seq: int, alert_beep: bool = False) -> bytes:
    slot = max(0, min(3, thread.slot))
    net = max(0, min(7, thread.network))
    unread = max(0, min(99, thread.unread))
    hour = max(0, min(23, thread.hour))
    minute = max(0, min(59, thread.minute))
    flags = 0
    if alert_beep and not thread.muted:
        flags |= ITEM_FLAG_ALERT_BEEP
    if thread.e2ee:
        flags |= ITEM_FLAG_E2EE
    if thread.muted:
        flags |= ITEM_FLAG_MUTED
    if thread.pinned:
        flags |= ITEM_FLAG_PINNED
    payload = (
        struct.pack("<BBBBBB", slot, net, unread, hour, minute, 0)
        + sanitize_ascii(thread.sender, 16)
        + sanitize_ascii(thread.preview, 32)
    )
    return encode_frame(MSG_INBOX_ITEM, flags, seq, payload)


def encode_sync_status(
    total_unread: int,
    active_net_mask: int,
    hour: int,
    minute: int,
    seq: int,
    online: bool = True,
    e2ee: bool = True,
    desktop_api: bool = False,
) -> bytes:
    flags = 0
    if online:
        flags |= SYNC_FLAG_ONLINE
    if e2ee:
        flags |= SYNC_FLAG_E2EE
    if desktop_api:
        flags |= SYNC_FLAG_DESKTOP_API
    payload = struct.pack(
        "<BBBBBB",
        max(0, min(99, total_unread)),
        active_net_mask & 0x7F,
        max(0, min(23, hour)),
        max(0, min(59, minute)),
        0,
        0,
    )
    return encode_frame(MSG_SYNC_STATUS, flags, seq, payload)


def encode_quick_reply(slot: int, reply_id: int, seq: int) -> bytes:
    payload = struct.pack("<BBBB", slot & 0x03, min(4, max(0, reply_id)), 0, 0)
    return encode_frame(MSG_QUICK_REPLY, 0, seq, payload)


def encode_read_receipt(slot: int, seq: int) -> bytes:
    payload = struct.pack("<BB", slot & 0x03, 0)
    return encode_frame(MSG_READ_RECEIPT, 0, seq, payload)


def encode_text_reply(slot: int, text: str, seq: int) -> bytes:
    """Encodes a QWERTY free-text MSG_TEXT_REPLY (0x08) frame (1..48 ASCII chars)."""
    raw_bytes = sanitize_ascii(text, 48).rstrip(b"\x00")
    if not raw_bytes:
        raise ValueError("MSG_TEXT_REPLY text must contain at least 1 ASCII character")
    payload = struct.pack("<BB", slot & 0x03, len(raw_bytes)) + raw_bytes
    return encode_frame(MSG_TEXT_REPLY, 0, seq, payload)


def encode_ack(ack_type: int, ack_seq: int, status: int, seq: int) -> bytes:
    payload = struct.pack("<BBBB", ack_type & 0xFF, ack_seq & 0xFF, status & 0xFF, 0)
    return encode_frame(MSG_ACK, 0, seq, payload)


def encode_ping(seq: int) -> bytes:
    return encode_frame(MSG_PING, 0, seq, b"")


class SbpStreamParser:
    """Demultiplexes SBP1 binary frames from a raw EP1 IN stream containing mixed console text."""

    def __init__(self) -> None:
        self._buf = bytearray()
        self.dropped_bytes = 0
        self.crc_errors = 0

    def feed(self, chunk: bytes) -> List[SbpFrame]:
        self._buf.extend(chunk)
        frames: List[SbpFrame] = []
        while len(self._buf) >= 2:
            idx = self._buf.find(bytes((SBP_MAGIC0, SBP_MAGIC1)))
            if idx < 0:
                # Keep trailing 0xBE in case the next chunk starts with 0x50
                if self._buf[-1] == SBP_MAGIC0:
                    self.dropped_bytes += len(self._buf) - 1
                    del self._buf[:-1]
                else:
                    self.dropped_bytes += len(self._buf)
                    self._buf.clear()
                break
            if idx > 0:
                self.dropped_bytes += idx
                del self._buf[:idx]
            if len(self._buf) < SBP_HEADER_LEN:
                break
            _, _, msg_type, _, _, plen, _ = struct.unpack_from("<BBBBBBH", self._buf, 0)
            if not valid_payload_len(msg_type, plen):
                # False positive sync sequence; skip first byte and keep scanning
                self.dropped_bytes += 1
                del self._buf[:1]
                continue
            total = SBP_HEADER_LEN + plen
            if len(self._buf) < total:
                break
            candidate = bytes(self._buf[:total])
            try:
                frame = decode_frame(candidate)
                frames.append(frame)
                del self._buf[:total]
            except ValueError:
                self.crc_errors += 1
                del self._buf[:1]
        return frames


# ---------------------------------------------------------------------------
# macOS libusb-1.0 Bulk Transport (ctypes, zero pip dependencies)
# ---------------------------------------------------------------------------

class UsbTransport:
    """Minimal libusb-1.0 bulk transport for Silo EL2 (18d1:5110)."""

    LIBUSB_PATHS = (
        "/opt/homebrew/lib/libusb-1.0.dylib",
        "/usr/local/lib/libusb-1.0.dylib",
        "libusb-1.0.so.0",
        "libusb-1.0.dylib",
    )

    def __init__(self, vid: int = VID, pid: int = PID) -> None:
        self.vid = vid
        self.pid = pid
        self.lib = self._load_libusb()
        self.ctx = ctypes.c_void_p()
        rc = self.lib.libusb_init(ctypes.byref(self.ctx))
        if rc != 0:
            raise RuntimeError(f"libusb_init failed: {rc}")
        self.handle: Optional[ctypes.c_void_p] = None

    @classmethod
    def _load_libusb(cls) -> ctypes.CDLL:
        last_err: Optional[Exception] = None
        for path in cls.LIBUSB_PATHS:
            try:
                lib = ctypes.CDLL(path)
                lib.libusb_init.argtypes = [ctypes.POINTER(ctypes.c_void_p)]
                lib.libusb_exit.argtypes = [ctypes.c_void_p]
                lib.libusb_open_device_with_vid_pid.restype = ctypes.c_void_p
                lib.libusb_open_device_with_vid_pid.argtypes = [
                    ctypes.c_void_p,
                    ctypes.c_uint16,
                    ctypes.c_uint16,
                ]
                lib.libusb_claim_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
                lib.libusb_release_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
                lib.libusb_close.argtypes = [ctypes.c_void_p]
                lib.libusb_bulk_transfer.argtypes = [
                    ctypes.c_void_p,
                    ctypes.c_ubyte,
                    ctypes.c_void_p,
                    ctypes.c_int,
                    ctypes.POINTER(ctypes.c_int),
                    ctypes.c_uint,
                ]
                return lib
            except OSError as exc:
                last_err = exc
        raise RuntimeError(
            f"Could not load libusb-1.0 (install via `brew install libusb`): {last_err}"
        )

    def connect(self, timeout_s: float = 20.0) -> float:
        t0 = time.monotonic()
        while time.monotonic() - t0 < timeout_s:
            h = self.lib.libusb_open_device_with_vid_pid(self.ctx, self.vid, self.pid)
            if h:
                if self.lib.libusb_claim_interface(h, 0) == 0:
                    self.handle = h
                    return time.monotonic() - t0
                self.lib.libusb_close(h)
            time.sleep(0.25)
        raise TimeoutError(f"Silo EL2 USB gadget ({self.vid:04x}:{self.pid:04x}) not found")

    def send(self, data: bytes, timeout_ms: int = 1000) -> int:
        if not self.handle:
            raise RuntimeError("USB device not connected")
        buf = (ctypes.c_ubyte * len(data))(*data)
        sent = ctypes.c_int(0)
        rc = self.lib.libusb_bulk_transfer(
            self.handle, EP_OUT, buf, len(data), ctypes.byref(sent), timeout_ms
        )
        if rc != 0:
            raise IOError(f"USB EP1 OUT transfer failed: rc={rc}")
        return sent.value

    def recv(self, max_bytes: int = 512, timeout_ms: int = 100) -> bytes:
        if not self.handle:
            raise RuntimeError("USB device not connected")
        buf = (ctypes.c_ubyte * max_bytes)()
        got = ctypes.c_int(0)
        rc = self.lib.libusb_bulk_transfer(
            self.handle, EP_IN, buf, max_bytes, ctypes.byref(got), timeout_ms
        )
        if rc == 0 and got.value > 0:
            return bytes(buf[: got.value])
        if rc == -7:  # LIBUSB_ERROR_TIMEOUT
            return b""
        raise IOError(f"USB EP1 IN transfer failed: rc={rc}")

    def close(self) -> None:
        if self.handle:
            self.lib.libusb_release_interface(self.handle, 0)
            self.lib.libusb_close(self.handle)
            self.handle = None
        if self.ctx:
            self.lib.libusb_exit(self.ctx)
            self.ctx = ctypes.c_void_p()


# ---------------------------------------------------------------------------
# Beeper / Matrix Backend Adapters (stdlib urllib, zero pip deps)
# ---------------------------------------------------------------------------

def infer_network_id(*hints: str) -> int:
    joined = " ".join(h for h in hints if h).lower()
    for token, net_id in NET_FROM_STR.items():
        if token in joined:
            return net_id
    return NET_MATRIX


class BeeperBackend:
    """Abstract interface for fetching top inbox threads and sending replies."""

    mode_name: str = "base"
    is_desktop_api: bool = False

    def poll_threads(self) -> Tuple[List[InboxThread], List[int]]:
        """Returns (current up to 4 threads, list of slot indices with new alerts)."""
        raise NotImplementedError

    def send_reply(self, thread: InboxThread, text: str) -> bool:
        raise NotImplementedError

    def mark_read(self, thread: InboxThread) -> bool:
        return True


class UdpWifiTransport:
    """Wireless Wi-Fi 7 UDP transport for untethered SBP1 messaging (zero USB cable!).

    Talks directly to Silo EL2's BCM4390 Wi-Fi 7 UDP port (default 5110) over standard
    IPv4/UDP sockets (stdlib only, zero pip deps).
    """

    def __init__(self, pixel_ip: str, wifi_port: int = BEEPER_UDP_PORT, bind_port: Optional[int] = None) -> None:
        self.pixel_ip = pixel_ip
        self.wifi_port = wifi_port
        self.bind_port = wifi_port if bind_port is None else bind_port
        self.sock: Optional[socket.socket] = None

    def connect(self, timeout_s: float = 5.0) -> float:
        del timeout_s
        t0 = time.monotonic()
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind(("0.0.0.0", self.bind_port))
        self.bind_port = s.getsockname()[1]
        self.sock = s
        return time.monotonic() - t0

    def send(self, data: bytes, timeout_ms: int = 1000) -> int:
        del timeout_ms
        assert self.sock is not None
        return self.sock.sendto(data, (self.pixel_ip, self.wifi_port))

    def recv(self, max_bytes: int = 512, timeout_ms: int = 100) -> bytes:
        assert self.sock is not None
        self.sock.settimeout(max(0.005, timeout_ms / 1000.0))
        try:
            data, peer = self.sock.recvfrom(max_bytes)
            if peer and peer[0] and peer[0] != self.pixel_ip:
                print(f"[WIFI] Learned Pixel IP -> {peer[0]}", flush=True)
                self.pixel_ip = peer[0]
            return data
        except socket.timeout:
            return b""

    def close(self) -> None:
        if self.sock is not None:
            try:
                self.sock.close()
            finally:
                self.sock = None


class DemoBackend(BeeperBackend):
    """Interactive demo backend with 4 realistic multi-network Beeper threads."""

    mode_name = "demo"

    def __init__(self) -> None:
        now = datetime.datetime.now()
        self.threads: List[InboxThread] = [
            InboxThread(
                slot=0,
                room_id="!demo_imsg:beeper.local",
                network=NET_IMESSAGE,
                sender="Mom",
                preview="Dinner at 7pm tonight?",
                unread=2,
                hour=now.hour,
                minute=now.minute,
                e2ee=True,
                last_event_id="$ev0",
            ),
            InboxThread(
                slot=1,
                room_id="!demo_wapp:beeper.local",
                network=NET_WHATSAPP,
                sender="Alex Rivera",
                preview="Pixel 9 EL2 booted! Sending pics",
                unread=1,
                hour=now.hour,
                minute=(now.minute - 3) % 60,
                e2ee=True,
                last_event_id="$ev1",
            ),
            InboxThread(
                slot=2,
                room_id="!demo_sgnl:beeper.local",
                network=NET_SIGNAL,
                sender="SecOps Group",
                preview="Vault key rotated cleanly",
                unread=0,
                hour=(now.hour - 1) % 24,
                minute=15,
                e2ee=True,
                last_event_id="$ev2",
            ),
            InboxThread(
                slot=3,
                room_id="!demo_slck:beeper.local",
                network=NET_SLACK,
                sender="#silo-bringup",
                preview="USB-C bulk 18d1:5110 green!",
                unread=4,
                hour=(now.hour - 1) % 24,
                minute=42,
                e2ee=False,
                last_event_id="$ev3",
            ),
        ]
        self._pending_alerts: List[int] = [0]
        self._lock = threading.Lock()
        self.sent_log: List[Tuple[str, str]] = []

    def inject_message(self, slot: int, net: int, sender: str, preview: str) -> None:
        now = datetime.datetime.now()
        with self._lock:
            slot = max(0, min(3, slot))
            t = self.threads[slot]
            t.network = net
            t.sender = sender
            t.preview = preview
            t.unread = min(99, t.unread + 1)
            t.hour = now.hour
            t.minute = now.minute
            if slot not in self._pending_alerts:
                self._pending_alerts.append(slot)

    def poll_threads(self) -> Tuple[List[InboxThread], List[int]]:
        with self._lock:
            alerts = list(self._pending_alerts)
            self._pending_alerts.clear()
            return [dataclasses.replace(t) for t in self.threads], alerts

    def send_reply(self, thread: InboxThread, text: str) -> bool:
        now = datetime.datetime.now()
        with self._lock:
            self.sent_log.append((thread.room_id, text))
            t = self.threads[thread.slot]
            t.preview = f"You: {text}"
            t.unread = 0
            t.hour = now.hour
            t.minute = now.minute
        return True

    def mark_read(self, thread: InboxThread) -> bool:
        with self._lock:
            self.threads[thread.slot].unread = 0
        return True


def probe_beeper_local_api(base_url: str = DEFAULT_BEEPER_LOCAL_URL, token: str = "") -> Dict[str, object]:
    """Probes local Beeper Desktop API health, OpenAPI version, and token auth status."""
    base = base_url.rstrip("/")
    info: Dict[str, object] = {
        "url": base,
        "reachable": False,
        "api_title": "",
        "api_version": "",
        "chats_endpoint": "/v1/chats",
        "auth_ok": False,
        "http_status": 0,
    }
    try:
        with urllib.request.urlopen(f"{base}/v1/spec", timeout=2.0) as resp:
            info["reachable"] = resp.status == 200
            raw = resp.read().decode("utf-8", "replace")
            if raw.strip():
                spec = json.loads(raw)
                meta = spec.get("info", {})
                info["api_title"] = str(meta.get("title", ""))
                info["api_version"] = str(meta.get("version", ""))
                paths = spec.get("paths", {})
                if "/v1/chats" in paths:
                    info["chats_endpoint"] = "/v1/chats"
                elif "/v0/search-chats" in paths:
                    info["chats_endpoint"] = "/v0/search-chats"
    except Exception:
        # Fallback to /health probe
        try:
            with urllib.request.urlopen(f"{base}/health", timeout=2.0) as resp:
                info["reachable"] = resp.status == 200
        except Exception:
            return info

    if not info["reachable"]:
        return info

    req = urllib.request.Request(f"{base}{info['chats_endpoint']}?limit=1", method="GET")
    req.add_header("Accept", "application/json")
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    try:
        with urllib.request.urlopen(req, timeout=3.0) as resp:
            info["http_status"] = resp.status
            info["auth_ok"] = resp.status == 200
    except urllib.error.HTTPError as exc:
        info["http_status"] = exc.code
        info["auth_ok"] = False
    except Exception:
        info["http_status"] = 0
        info["auth_ok"] = False
    return info


class BeeperDesktopLocalBackend(BeeperBackend):
    """Connects to Beeper Desktop v4 Local API (default http://127.0.0.1:23373).

    Beeper Desktop terminates Olm/Megolm E2EE locally, so previews & replies work
    immediately across iMessage, WhatsApp, Signal, SMS, Slack, Telegram, and Matrix.
    """

    mode_name = "beeper-local-api"
    is_desktop_api = True

    def __init__(self, base_url: str, token: str) -> None:
        self.base_url = base_url.rstrip("/")
        self.token = token
        self._last_msg_ids: Dict[str, str] = {}

    def _request(self, method: str, path: str, body: Optional[dict] = None) -> dict:
        url = f"{self.base_url}{path}"
        data = json.dumps(body).encode("utf-8") if body is not None else None
        req = urllib.request.Request(url, data=data, method=method)
        req.add_header("Authorization", f"Bearer {self.token}")
        req.add_header("Accept", "application/json")
        if data is not None:
            req.add_header("Content-Type", "application/json")
        with urllib.request.urlopen(req, timeout=15) as resp:
            raw = resp.read().decode("utf-8", "replace")
            return json.loads(raw) if raw.strip() else {}

    @staticmethod
    def parse_chats_response(payload: dict) -> List[InboxThread]:
        items = payload.get("items") or payload.get("chats") or payload.get("data") or []
        threads: List[InboxThread] = []
        for idx, chat in enumerate(items[:4]):
            chat_id = str(chat.get("id") or chat.get("chatID") or f"chat_{idx}")
            network_hint = str(chat.get("network") or chat.get("accountID") or chat.get("service") or "")
            net_id = infer_network_id(network_hint, chat_id)
            title = str(chat.get("title") or chat.get("name") or "Unknown")
            preview_obj = chat.get("preview") or chat.get("lastMessage") or {}
            if isinstance(preview_obj, dict):
                preview_text = str(preview_obj.get("text") or preview_obj.get("body") or "")
                msg_id = str(preview_obj.get("id") or preview_obj.get("sortKey") or "")
                ts_raw = preview_obj.get("timestamp") or chat.get("lastActivity")
            else:
                preview_text = str(preview_obj)
                msg_id = str(chat.get("lastActivity") or "")
                ts_raw = chat.get("lastActivity")
            dt = _parse_timestamp(ts_raw)
            unread = int(chat.get("unreadCount") or 0)
            threads.append(
                InboxThread(
                    slot=idx,
                    room_id=chat_id,
                    network=net_id,
                    sender=title,
                    preview=preview_text or "(no preview)",
                    unread=min(99, max(0, unread)),
                    hour=dt.hour,
                    minute=dt.minute,
                    e2ee=bool(chat.get("isEncrypted", True)),
                    muted=bool(chat.get("isMuted", False)),
                    pinned=bool(chat.get("isPinned", False)),
                    last_event_id=msg_id,
                )
            )
        return threads

    def poll_threads(self) -> Tuple[List[InboxThread], List[int]]:
        data = self._request("GET", "/v1/chats?limit=4")
        threads = self.parse_chats_response(data)
        alerts: List[int] = []
        for t in threads:
            # Beeper Client API v5 /v1/chats omits inline preview on some chats; fetch latest message if empty
            if t.preview == "(no preview)":
                try:
                    chat_enc = urllib.parse.quote(t.room_id, safe="")
                    msgs = self._request("GET", f"/v1/chats/{chat_enc}/messages?limit=1")
                    mitems = msgs.get("items") or msgs.get("messages") or msgs.get("data") or []
                    if mitems and isinstance(mitems[0], dict):
                        m0 = mitems[0]
                        txt = str(m0.get("text") or m0.get("body") or "(media)")
                        t.preview = txt
                        mid = str(m0.get("id") or m0.get("sortKey") or "")
                        if mid:
                            t.last_event_id = mid
                except Exception:
                    pass
            prev_id = self._last_msg_ids.get(t.room_id)
            if prev_id is not None and t.last_event_id and t.last_event_id != prev_id and t.unread > 0:
                alerts.append(t.slot)
            if t.last_event_id:
                self._last_msg_ids[t.room_id] = t.last_event_id
        return threads, alerts

    def send_reply(self, thread: InboxThread, text: str) -> bool:
        chat_enc = urllib.parse.quote(thread.room_id, safe="")
        self._request("POST", f"/v1/chats/{chat_enc}/messages", {"text": text})
        return True

    def mark_read(self, thread: InboxThread) -> bool:
        try:
            chat_enc = urllib.parse.quote(thread.room_id, safe="")
            self._request("POST", f"/v1/chats/{chat_enc}/read", {})
            return True
        except urllib.error.HTTPError:
            return False


class MatrixClientBackend(BeeperBackend):
    """Connects to a Matrix Client-Server v3 homeserver (e.g. https://matrix.beeper.com
    or a local Pantalaimon E2EE daemon http://127.0.0.1:8009).
    """

    mode_name = "matrix-cs-v3"

    SYNC_FILTER = json.dumps(
        {
            "room": {
                "state": {"types": ["m.room.name", "m.room.canonical_alias", "m.room.encryption", "m.room.member"]},
                "timeline": {"limit": 5, "types": ["m.room.message", "m.room.encrypted"]},
            },
            "presence": {"types": []},
        },
        separators=(",", ":"),
    )

    def __init__(self, homeserver_url: str, access_token: str) -> None:
        self.base_url = homeserver_url.rstrip("/")
        self.token = access_token
        self.next_batch: Optional[str] = None
        self._rooms: Dict[str, Tuple[int, InboxThread]] = {}  # room_id -> (sort_ts_ms, thread)
        self._txn_counter = int(time.time() * 1000)

    def _request(self, method: str, path: str, body: Optional[dict] = None) -> dict:
        url = f"{self.base_url}{path}"
        data = json.dumps(body).encode("utf-8") if body is not None else None
        req = urllib.request.Request(url, data=data, method=method)
        req.add_header("Authorization", f"Bearer {self.token}")
        req.add_header("Accept", "application/json")
        if data is not None:
            req.add_header("Content-Type", "application/json")
        with urllib.request.urlopen(req, timeout=25) as resp:
            raw = resp.read().decode("utf-8", "replace")
            return json.loads(raw) if raw.strip() else {}

    def ingest_sync_response(self, sync_data: dict) -> Tuple[List[InboxThread], List[int]]:
        is_incremental = self.next_batch is not None
        if "next_batch" in sync_data:
            self.next_batch = sync_data["next_batch"]

        changed_rooms: set[str] = set()
        joined = sync_data.get("rooms", {}).get("join", {})
        for room_id, room_obj in joined.items():
            prev_ts, prev_thread = self._rooms.get(
                room_id,
                (
                    0,
                    InboxThread(
                        slot=0,
                        room_id=room_id,
                        network=infer_network_id(room_id),
                        sender=room_id[:16],
                        preview="",
                        unread=0,
                        hour=0,
                        minute=0,
                        e2ee=False,
                    ),
                ),
            )
            net_hints = [room_id]
            sender_name = prev_thread.sender
            e2ee = prev_thread.e2ee
            for ev in room_obj.get("state", {}).get("events", []):
                ev_type = ev.get("type", "")
                content = ev.get("content", {})
                if ev_type == "m.room.name" and content.get("name"):
                    sender_name = str(content["name"])
                elif ev_type == "m.room.canonical_alias" and content.get("alias"):
                    net_hints.append(str(content["alias"]))
                elif ev_type == "m.room.encryption":
                    e2ee = True
                elif ev_type == "m.room.member":
                    net_hints.append(str(ev.get("state_key", "")))

            unread = int(room_obj.get("unread_notifications", {}).get("notification_count", prev_thread.unread))
            preview = prev_thread.preview
            sort_ts = prev_ts
            last_ev_id = prev_thread.last_event_id

            for ev in room_obj.get("timeline", {}).get("events", []):
                ev_type = ev.get("type", "")
                content = ev.get("content", {})
                ev_sender = str(ev.get("sender", ""))
                net_hints.append(ev_sender)
                ts_ms = int(ev.get("origin_server_ts", sort_ts or int(time.time() * 1000)))
                if ev_type == "m.room.message":
                    preview = str(content.get("body", "(media)"))
                    sort_ts = max(sort_ts, ts_ms)
                    last_ev_id = str(ev.get("event_id", last_ev_id))
                    changed_rooms.add(room_id)
                elif ev_type == "m.room.encrypted":
                    e2ee = True
                    preview = "[E2EE: use Beeper Local API]"
                    sort_ts = max(sort_ts, ts_ms)
                    last_ev_id = str(ev.get("event_id", last_ev_id))
                    changed_rooms.add(room_id)

            dt = datetime.datetime.fromtimestamp(sort_ts / 1000.0) if sort_ts else datetime.datetime.now()
            self._rooms[room_id] = (
                sort_ts,
                InboxThread(
                    slot=0,
                    room_id=room_id,
                    network=infer_network_id(*net_hints),
                    sender=sender_name,
                    preview=preview or "(empty)",
                    unread=min(99, max(0, unread)),
                    hour=dt.hour,
                    minute=dt.minute,
                    e2ee=e2ee,
                    last_event_id=last_ev_id,
                ),
            )

        ranked = sorted(self._rooms.values(), key=lambda pair: pair[0], reverse=True)[:4]
        threads: List[InboxThread] = []
        alerts: List[int] = []
        for slot_idx, (_, thread) in enumerate(ranked):
            t = dataclasses.replace(thread, slot=slot_idx)
            threads.append(t)
            if is_incremental and t.room_id in changed_rooms and t.unread > 0:
                alerts.append(slot_idx)
        return threads, alerts

    def poll_threads(self) -> Tuple[List[InboxThread], List[int]]:
        params = {"timeout": "5000", "filter": self.SYNC_FILTER}
        if self.next_batch:
            params["since"] = self.next_batch
        qs = urllib.parse.urlencode(params)
        data = self._request("GET", f"/_matrix/client/v3/sync?{qs}")
        return self.ingest_sync_response(data)

    def send_reply(self, thread: InboxThread, text: str) -> bool:
        self._txn_counter += 1
        room_enc = urllib.parse.quote(thread.room_id, safe="")
        txn_id = f"silo_{self._txn_counter}"
        self._request(
            "PUT",
            f"/_matrix/client/v3/rooms/{room_enc}/send/m.room.message/{txn_id}",
            {"msgtype": "m.text", "body": text},
        )
        return True

    def mark_read(self, thread: InboxThread) -> bool:
        if not thread.last_event_id:
            return False
        room_enc = urllib.parse.quote(thread.room_id, safe="")
        ev_enc = urllib.parse.quote(thread.last_event_id, safe="")
        self._request(
            "POST",
            f"/_matrix/client/v3/rooms/{room_enc}/receipt/m.read/{ev_enc}",
            {},
        )
        return True


def _parse_timestamp(raw: object) -> datetime.datetime:
    if isinstance(raw, (int, float)):
        secs = raw / 1000.0 if raw > 1e12 else float(raw)
        return datetime.datetime.fromtimestamp(secs)
    if isinstance(raw, str) and raw:
        try:
            return datetime.datetime.fromisoformat(raw.replace("Z", "+00:00")).astimezone()
        except ValueError:
            pass
    return datetime.datetime.now()


# ---------------------------------------------------------------------------
# Proxy Engine (Transport-Agnostic so Unit Tests Can Drive It Directly)
# ---------------------------------------------------------------------------

class BeeperProxyEngine:
    """Coordinates SBP1 frames between Silo EL2 (USB-C) and a BeeperBackend."""

    def __init__(
        self,
        send_fn: Callable[[bytes], int],
        backend: BeeperBackend,
        jsonl_log: Optional[str] = None,
    ) -> None:
        self.send_fn = send_fn
        self.backend = backend
        self.parser = SbpStreamParser()
        self.seq = 1
        self.slot_map: Dict[int, InboxThread] = {}
        self._last_sent_frames: Dict[int, bytes] = {}
        self.jsonl_log = jsonl_log

    def _next_seq(self) -> int:
        s = self.seq & 0xFF
        self.seq = (self.seq + 1) & 0xFF
        return s

    def _log_jsonl(self, event: dict) -> None:
        if not self.jsonl_log:
            return
        event["ts"] = time.time()
        with open(self.jsonl_log, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(event) + "\n")

    def push_sync(self, force_all: bool = False) -> int:
        """Polls backend and sends changed inbox slots + sync status to Silo EL2."""
        threads, alert_slots = self.backend.poll_threads()
        alert_set = set(alert_slots)
        sent_count = 0
        total_unread = 0
        net_mask = 0

        for t in threads:
            self.slot_map[t.slot] = t
            total_unread += t.unread
            if t.network < 7:
                net_mask |= 1 << t.network
            # Compare payload ignoring seq to avoid redundant OLED redraws
            sig = encode_inbox_item(t, seq=0, alert_beep=(t.slot in alert_set))
            if force_all or self._last_sent_frames.get(t.slot) != sig or t.slot in alert_set:
                frame = encode_inbox_item(t, seq=self._next_seq(), alert_beep=(t.slot in alert_set))
                self.send_fn(frame)
                self._last_sent_frames[t.slot] = sig
                sent_count += 1
                self._log_jsonl(
                    {
                        "dir": "tx",
                        "type": "inbox_item",
                        "slot": t.slot,
                        "net": NET_NAMES.get(t.network, "OTHR"),
                        "sender": t.sender,
                        "unread": t.unread,
                        "alert_beep": t.slot in alert_set,
                    }
                )

        now = datetime.datetime.now()
        status_frame = encode_sync_status(
            total_unread=min(99, total_unread),
            active_net_mask=net_mask,
            hour=now.hour,
            minute=now.minute,
            seq=self._next_seq(),
            online=True,
            e2ee=True,
            desktop_api=self.backend.is_desktop_api,
        )
        if force_all or sent_count > 0:
            self.send_fn(status_frame)
            sent_count += 1
        return sent_count

    def handle_rx_bytes(self, chunk: bytes) -> List[SbpFrame]:
        """Processes raw EP1 IN bytes from Silo EL2 and dispatches any SBP1 frames."""
        frames = self.parser.feed(chunk)
        for frame in frames:
            self._handle_frame(frame)
        return frames

    def _handle_frame(self, frame: SbpFrame) -> None:
        if frame.msg_type == MSG_QUICK_REPLY:
            slot, reply_id = frame.payload[0], frame.payload[1]
            if slot not in self.slot_map or reply_id >= len(QUICK_REPLIES):
                self.send_fn(encode_ack(MSG_QUICK_REPLY, frame.seq, ACK_ERR_BOUNDS, self._next_seq()))
                return
            thread = self.slot_map[slot]
            text = QUICK_REPLIES[reply_id]
            ok = self.backend.send_reply(thread, text)
            status = ACK_OK if ok else ACK_ERR_NOT_SENT
            self.send_fn(encode_ack(MSG_QUICK_REPLY, frame.seq, status, self._next_seq()))
            print(
                f"[SILO -> BEEPER] Quick reply to [{NET_NAMES.get(thread.network)}] "
                f"{thread.sender}: {text!r} -> {'OK' if ok else 'ERR'}",
                flush=True,
            )
            self._log_jsonl(
                {
                    "dir": "rx",
                    "type": "quick_reply",
                    "slot": slot,
                    "room_id": thread.room_id,
                    "text": text,
                    "ok": ok,
                }
            )
            if ok:
                self.push_sync(force_all=False)

        elif frame.msg_type in (MSG_COMPOSE_REPLY, MSG_TEXT_REPLY):
            slot, text_len = frame.payload[0], frame.payload[1]
            if slot not in self.slot_map or text_len == 0 or text_len > 48 or 2 + text_len > len(frame.payload):
                self.send_fn(encode_ack(frame.msg_type, frame.seq, ACK_ERR_BOUNDS, self._next_seq()))
                return
            thread = self.slot_map[slot]
            text = frame.payload[2 : 2 + text_len].decode("utf-8", "replace")
            ok = self.backend.send_reply(thread, text)
            status = ACK_OK if ok else ACK_ERR_NOT_SENT
            self.send_fn(encode_ack(frame.msg_type, frame.seq, status, self._next_seq()))
            label = "QWERTY text reply" if frame.msg_type == MSG_TEXT_REPLY else "Composed reply"
            print(
                f"[SILO -> BEEPER] {label} to [{NET_NAMES.get(thread.network)}] "
                f"{thread.sender}: {text!r} -> {'OK' if ok else 'ERR'}",
                flush=True,
            )
            self._log_jsonl(
                {
                    "dir": "rx",
                    "type": "text_reply" if frame.msg_type == MSG_TEXT_REPLY else "compose_reply",
                    "slot": slot,
                    "room_id": thread.room_id,
                    "text": text,
                    "ok": ok,
                }
            )
            if ok:
                self.push_sync(force_all=False)

        elif frame.msg_type == MSG_READ_RECEIPT:
            slot = frame.payload[0]
            if slot not in self.slot_map:
                self.send_fn(encode_ack(MSG_READ_RECEIPT, frame.seq, ACK_ERR_BOUNDS, self._next_seq()))
                return
            thread = self.slot_map[slot]
            ok = self.backend.mark_read(thread)
            self.send_fn(
                encode_ack(MSG_READ_RECEIPT, frame.seq, ACK_OK if ok else ACK_ERR_NOT_SENT, self._next_seq())
            )
            print(
                f"[SILO -> BEEPER] Read receipt slot={slot} ({thread.sender}) -> {'OK' if ok else 'ERR'}",
                flush=True,
            )
            self.push_sync(force_all=False)

        elif frame.msg_type == MSG_PING:
            self.send_fn(encode_ack(MSG_PING, frame.seq, ACK_OK, self._next_seq()))
            self.push_sync(force_all=True)


# ---------------------------------------------------------------------------
# Built-In Unit & Wire-Compatibility Self-Test Suite (--self-test)
# ---------------------------------------------------------------------------

def run_self_test() -> int:
    import unittest

    class TestSiloBeeperProxy(unittest.TestCase):
        def test_crc16_ccitt_standard_vector(self) -> None:
            # Must match SiloBeeper.lean `crc16_ccitt_standard_vector` == 0x29B1
            self.assertEqual(crc16_ccitt(b"123456789"), 0x29B1)

        def test_quick_reply_all_slots_and_ids_wire_exact(self) -> None:
            for slot in range(4):
                for reply_id in range(5):
                    raw = encode_quick_reply(slot, reply_id, seq=0x42)
                    self.assertEqual(len(raw), 12)
                    self.assertEqual(raw[0], 0xBE)
                    self.assertEqual(raw[1], 0x50)
                    self.assertEqual(raw[2], MSG_QUICK_REPLY)
                    self.assertEqual(raw[4], 0x42)
                    self.assertEqual(raw[5], 4)
                    frame = decode_frame(raw)
                    self.assertEqual(frame.payload, bytes([slot, reply_id, 0, 0]))

        def test_inbox_item_frame_bounds_and_roundtrip(self) -> None:
            t = InboxThread(
                slot=2,
                room_id="!r:beeper.com",
                network=NET_SIGNAL,
                sender="Alice (Signal)",
                preview="Meet at gate B12?",
                unread=3,
                hour=14,
                minute=5,
                e2ee=True,
            )
            raw = encode_inbox_item(t, seq=7, alert_beep=True)
            self.assertEqual(len(raw), 62)  # 8 B header + 54 B payload <= 64 B
            f = decode_frame(raw)
            self.assertEqual(f.msg_type, MSG_INBOX_ITEM)
            self.assertEqual(f.flags, ITEM_FLAG_ALERT_BEEP | ITEM_FLAG_E2EE)
            self.assertEqual(f.payload[0:6], bytes([2, NET_SIGNAL, 3, 14, 5, 0]))
            self.assertTrue(f.payload[6:22].startswith(b"Alice (Signal)"))
            self.assertTrue(f.payload[22:54].startswith(b"Meet at gate B12?"))

        def test_stream_parser_demux_interleaved_console_and_corrupt_crc(self) -> None:
            parser = SbpStreamParser()
            f1 = encode_quick_reply(1, 1, seq=10)
            f2 = encode_read_receipt(3, seq=11)
            corrupt = bytearray(encode_ping(12))
            corrupt[7] ^= 0xFF  # flip CRC MSB
            stream = b"SILO EL2 console log...\r\n" + f1[:5] + f1[5:] + bytes(corrupt) + b"ok\xbe" + f2
            out: List[SbpFrame] = []
            # Feed in tiny awkward chunks to exercise partial-frame reassembly
            for i in range(0, len(stream), 3):
                out.extend(parser.feed(stream[i : i + 3]))
            self.assertEqual(len(out), 2)
            self.assertEqual(out[0].msg_type, MSG_QUICK_REPLY)
            self.assertEqual(out[0].payload[0:2], bytes([1, 1]))
            self.assertEqual(out[1].msg_type, MSG_READ_RECEIPT)
            self.assertEqual(out[1].payload[0], 3)
            self.assertGreaterEqual(parser.crc_errors, 1)

        def test_end_to_end_demo_engine_roundtrip(self) -> None:
            sent_to_pixel: List[bytes] = []
            backend = DemoBackend()
            engine = BeeperProxyEngine(
                send_fn=lambda b: (sent_to_pixel.append(b) or len(b)),
                backend=backend,
            )
            n = engine.push_sync(force_all=True)
            self.assertEqual(n, 5)  # 4 inbox threads + 1 sync status
            # First frame should carry ALERT_BEEP on slot 0
            f0 = decode_frame(sent_to_pixel[0])
            self.assertEqual(f0.msg_type, MSG_INBOX_ITEM)
            self.assertTrue(bool(f0.flags & ITEM_FLAG_ALERT_BEEP))

            # Simulate Pixel user tapping "ON MY WAY" (replyId=1) on slot 1
            sent_to_pixel.clear()
            pixel_reply = encode_quick_reply(slot=1, reply_id=1, seq=99)
            engine.handle_rx_bytes(b"[USB-DBG] tap\n" + pixel_reply)
            self.assertEqual(backend.sent_log, [("!demo_wapp:beeper.local", "ON MY WAY")])
            # Proxy should emit MSG_ACK + updated slot 1 + sync status
            decoded_types = [decode_frame(b).msg_type for b in sent_to_pixel]
            self.assertIn(MSG_ACK, decoded_types)
            self.assertIn(MSG_INBOX_ITEM, decoded_types)
            ack = decode_frame(sent_to_pixel[0])
            self.assertEqual(ack.payload[:3], bytes([MSG_QUICK_REPLY, 99, ACK_OK]))

        def test_matrix_sync_parser_and_network_inference(self) -> None:
            mx = MatrixClientBackend("https://matrix.beeper.com", "dummy_token")
            sample_sync = {
                "next_batch": "s123_456",
                "rooms": {
                    "join": {
                        "!roomA:beeper.com": {
                            "state": {
                                "events": [
                                    {"type": "m.room.name", "content": {"name": "Taylor"}},
                                    {"type": "m.room.encryption", "content": {"algorithm": "m.megolm.v1.aes-sha2"}},
                                    {"type": "m.room.member", "state_key": "@imessage_15551234:beeper.com"},
                                ]
                            },
                            "unread_notifications": {"notification_count": 2},
                            "timeline": {
                                "events": [
                                    {
                                        "type": "m.room.message",
                                        "event_id": "$evA",
                                        "sender": "@imessage_15551234:beeper.com",
                                        "origin_server_ts": 1734000000000,
                                        "content": {"msgtype": "m.text", "body": "On the train now"},
                                    }
                                ]
                            },
                        }
                    }
                },
            }
            threads, alerts = mx.ingest_sync_response(sample_sync)
            self.assertEqual(len(threads), 1)
            self.assertEqual(alerts, [])  # Initial sync does not spam alert beeps
            self.assertEqual(threads[0].network, NET_IMESSAGE)
            self.assertEqual(threads[0].sender, "Taylor")
            self.assertEqual(threads[0].preview, "On the train now")
            self.assertTrue(threads[0].e2ee)

            # Second incremental sync triggers alert beep on slot 0
            sample_sync["next_batch"] = "s123_457"
            sample_sync["rooms"]["join"]["!roomA:beeper.com"]["timeline"]["events"][0]["event_id"] = "$evA2"
            threads2, alerts2 = mx.ingest_sync_response(sample_sync)
            self.assertEqual(alerts2, [0])
            self.assertEqual(threads2[0].last_event_id, "$evA2")

        def test_beeper_desktop_local_parser(self) -> None:
            sample = {
                "items": [
                    {
                        "id": "!wa_chat:beeper.local",
                        "network": "whatsapp",
                        "title": "Dev Team",
                        "unreadCount": 5,
                        "isEncrypted": True,
                        "preview": {
                            "id": "m42",
                            "text": "Deploy looks green",
                            "timestamp": "2026-12-12T10:30:00Z",
                        },
                    }
                ]
            }
            threads = BeeperDesktopLocalBackend.parse_chats_response(sample)
            self.assertEqual(len(threads), 1)
            self.assertEqual(threads[0].network, NET_WHATSAPP)
            self.assertEqual(threads[0].sender, "Dev Team")
            self.assertEqual(threads[0].unread, 5)
            self.assertEqual(threads[0].preview, "Deploy looks green")

        def test_msg_text_reply_qwerty_roundtrip_and_dispatch(self) -> None:
            raw = encode_text_reply(slot=2, text="See you at 8pm!", seq=0x33)
            self.assertEqual(len(raw), 10 + 15)  # 8 B hdr + 2 B meta + 15 B ASCII
            self.assertEqual(raw[2], MSG_TEXT_REPLY)
            f = decode_frame(raw)
            self.assertEqual(f.msg_type, MSG_TEXT_REPLY)
            self.assertEqual(f.payload[0], 2)
            self.assertEqual(f.payload[1], 15)
            self.assertEqual(f.payload[2:], b"See you at 8pm!")

            sent_to_pixel: List[bytes] = []
            backend = DemoBackend()
            engine = BeeperProxyEngine(
                send_fn=lambda b: (sent_to_pixel.append(b) or len(b)),
                backend=backend,
            )
            engine.push_sync(force_all=True)
            sent_to_pixel.clear()
            engine.handle_rx_bytes(raw)
            self.assertEqual(backend.sent_log, [("!demo_sgnl:beeper.local", "See you at 8pm!")])
            ack = decode_frame(sent_to_pixel[0])
            self.assertEqual(ack.msg_type, MSG_ACK)
            self.assertEqual(ack.payload[:3], bytes([MSG_TEXT_REPLY, 0x33, ACK_OK]))

        def test_udp_wifi7_sbp1_loopback(self) -> None:
            # Simulates Pixel 9 Pro XL (Wi-Fi 7 UDP) <-> Mac BeeperProxyEngine over localhost UDP
            pixel_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            pixel_sock.bind(("127.0.0.1", 0))
            pixel_port = pixel_sock.getsockname()[1]
            transport = UdpWifiTransport(pixel_ip="127.0.0.1", wifi_port=pixel_port, bind_port=0)
            transport.connect()
            try:
                backend = DemoBackend()
                engine = BeeperProxyEngine(send_fn=transport.send, backend=backend)
                pushed = engine.push_sync(force_all=True)
                self.assertEqual(pushed, 5)

                # Pixel receives all 5 SBP1 datagrams wirelessly over UDP
                pixel_sock.settimeout(1.0)
                rx_frames = [decode_frame(pixel_sock.recvfrom(512)[0]) for _ in range(5)]
                self.assertEqual([f.msg_type for f in rx_frames[:4]], [MSG_INBOX_ITEM] * 4)
                self.assertEqual(rx_frames[4].msg_type, MSG_SYNC_STATUS)

                # Pixel sends QWERTY MSG_TEXT_REPLY wirelessly back to proxy over UDP
                reply_pkt = encode_text_reply(slot=0, text="Wireless Wi-Fi 7!", seq=0x5A)
                pixel_sock.sendto(reply_pkt, ("127.0.0.1", transport.bind_port))
                rx = transport.recv(512, timeout_ms=500)
                self.assertEqual(rx, reply_pkt)
                engine.handle_rx_bytes(rx)
                self.assertEqual(backend.sent_log, [("!demo_imsg:beeper.local", "Wireless Wi-Fi 7!")])
                ack = decode_frame(pixel_sock.recvfrom(512)[0])
                self.assertEqual(ack.msg_type, MSG_ACK)
                self.assertEqual(ack.payload[:3], bytes([MSG_TEXT_REPLY, 0x5A, ACK_OK]))
            finally:
                transport.close()
                pixel_sock.close()

        def test_probe_beeper_local_api_unreachable_graceful(self) -> None:
            res = probe_beeper_local_api("http://127.0.0.1:1", "")
            self.assertFalse(res["reachable"])
            self.assertFalse(res["auth_ok"])

    suite = unittest.defaultTestLoader.loadTestsFromTestCase(TestSiloBeeperProxy)
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    return 0 if result.wasSuccessful() else 1


# ---------------------------------------------------------------------------
# Main CLI Loop
# ---------------------------------------------------------------------------

def _demo_stdin_loop(backend: DemoBackend, stop_evt: threading.Event, wake_q: queue.Queue) -> None:
    print(
        "\n[DEMO] Interactive commands:\n"
        "  alert                       -> push a fresh iMessage alert (triggers SiloHaptics beep!)\n"
        "  send <slot> <net> <who>|<msg>  (e.g. `send 0 whatsapp Dana|Coffee in 10?`)\n"
        "  quit                        -> exit proxy\n",
        flush=True,
    )
    counter = 1
    while not stop_evt.is_set():
        rlist, _, _ = select.select([sys.stdin], [], [], 0.25)
        if not rlist:
            continue
        line = sys.stdin.readline()
        if not line:
            break
        line = line.strip()
        if not line:
            continue
        if line in ("quit", "exit", "q"):
            stop_evt.set()
            break
        if line == "alert":
            backend.inject_message(0, NET_IMESSAGE, "Mom", f"Ping #{counter}: did you get this?")
            counter += 1
            wake_q.put("sync")
        elif line.startswith("send "):
            try:
                _, rest = line.split(" ", 1)
                slot_s, net_s, msg_part = rest.split(" ", 2)
                sender, body = msg_part.split("|", 1)
                backend.inject_message(int(slot_s), infer_network_id(net_s), sender.strip(), body.strip())
                wake_q.put("sync")
            except ValueError:
                print("[DEMO] Usage: send <0..3> <imsg|wapp|sgnl|sms|slck> <Sender>|<Message>", flush=True)


def main() -> int:
    ap = argparse.ArgumentParser(description="Silo EL2 <-> Beeper USB-C / Wi-Fi 7 Host Proxy")
    mode = ap.add_mutually_exclusive_group(required=True)
    mode.add_argument("--self-test", action="store_true", help="Run offline protocol & proxy self-tests")
    mode.add_argument("--demo", action="store_true", help="Run live interactive demo inbox")
    mode.add_argument(
        "--auto-beeper",
        action="store_true",
        help="Auto-detect live Beeper Desktop Local API (127.0.0.1:23373) with BEEPER_TOKEN",
    )
    mode.add_argument(
        "--beeper-local-url",
        help="Beeper Desktop v4 Local API URL (e.g. http://127.0.0.1:23373)",
    )
    mode.add_argument(
        "--matrix-url",
        help="Matrix homeserver or local E2EE proxy URL (e.g. https://matrix.beeper.com)",
    )
    ap.add_argument(
        "--beeper-token",
        default=os.environ.get("BEEPER_TOKEN") or os.environ.get("MATRIX_ACCESS_TOKEN", ""),
        help="Bearer access token (or set BEEPER_TOKEN / MATRIX_ACCESS_TOKEN env var)",
    )
    ap.add_argument(
        "--pixel-ip",
        default="",
        help="Use wireless Wi-Fi 7 UDP transport to Pixel IP (e.g. 192.168.2.94) instead of USB-C",
    )
    ap.add_argument(
        "--wifi-port",
        type=int,
        default=BEEPER_UDP_PORT,
        help=f"UDP port for wireless Wi-Fi 7 SBP1 transport (default: {BEEPER_UDP_PORT})",
    )
    ap.add_argument("--poll-sec", type=float, default=2.5, help="Backend poll interval in seconds")
    ap.add_argument("--no-switch", action="store_true", help="Do not send 'B' to open Beeper UI on connect")
    ap.add_argument("--jsonl", help="Optional path to write JSONL protocol audit log")
    args = ap.parse_args()

    if args.self_test:
        return run_self_test()

    if args.demo:
        backend: BeeperBackend = DemoBackend()
    elif args.auto_beeper:
        probe = probe_beeper_local_api(DEFAULT_BEEPER_LOCAL_URL, args.beeper_token)
        if not probe["reachable"]:
            print(
                f"ERROR: Beeper Desktop Local API not reachable at {DEFAULT_BEEPER_LOCAL_URL}. "
                "Open Beeper Desktop -> Settings -> Developers -> Enable Local API (port 23373).",
                file=sys.stderr,
            )
            return 2
        api_desc = f"{probe['api_title']} {probe['api_version']}".strip() or "Beeper Local API"
        print(
            f"[AUTO-BEEPER] Detected {api_desc} at {DEFAULT_BEEPER_LOCAL_URL} "
            f"(endpoint={probe['chats_endpoint']}, HTTP {probe['http_status']})",
            flush=True,
        )
        if not args.beeper_token or not probe["auth_ok"]:
            print(
                "[AUTO-BEEPER] Auth token required: open Beeper Desktop -> Settings -> Developers -> "
                "Create Token, then run: BEEPER_TOKEN=<token> python3 drivers/beeper/beeper_usb_proxy.py --auto-beeper",
                file=sys.stderr,
            )
            return 2
        backend = BeeperDesktopLocalBackend(DEFAULT_BEEPER_LOCAL_URL, args.beeper_token)
    elif args.beeper_local_url:
        if not args.beeper_token:
            print("ERROR: --beeper-token (or BEEPER_TOKEN env var) required", file=sys.stderr)
            return 2
        backend = BeeperDesktopLocalBackend(args.beeper_local_url, args.beeper_token)
    else:
        if not args.beeper_token:
            print("ERROR: --beeper-token (or MATRIX_ACCESS_TOKEN env var) required", file=sys.stderr)
            return 2
        backend = MatrixClientBackend(args.matrix_url, args.beeper_token)

    use_wifi = bool(args.pixel_ip)
    transport: object = (
        UdpWifiTransport(pixel_ip=args.pixel_ip, wifi_port=args.wifi_port)
        if use_wifi
        else UsbTransport()
    )
    try:
        dt = transport.connect(timeout_s=20.0)  # type: ignore[attr-defined]
        link_desc = (
            f"Wi-Fi 7 UDP {args.pixel_ip}:{args.wifi_port}"
            if use_wifi
            else "USB-C 18d1:5110"
        )
        print(f"=== Connected to Silo EL2 ({link_desc}) in {dt:.2f}s [{backend.mode_name}] ===", flush=True)
        if not use_wifi and not args.no_switch:
            transport.send(b"B")  # type: ignore[attr-defined]
            time.sleep(0.05)

        engine = BeeperProxyEngine(
            send_fn=transport.send,  # type: ignore[attr-defined]
            backend=backend,
            jsonl_log=args.jsonl,
        )
        pushed = engine.push_sync(force_all=True)
        print(f"[PROXY] Initial sync pushed {pushed} SBP1 frames to Pixel 9 Pro XL OLED.", flush=True)

        stop_evt = threading.Event()
        wake_q: queue.Queue[str] = queue.Queue()
        if isinstance(backend, DemoBackend) and sys.stdin.isatty():
            threading.Thread(
                target=_demo_stdin_loop, args=(backend, stop_evt, wake_q), daemon=True
            ).start()

        last_poll = time.monotonic()
        while not stop_evt.is_set():
            rx = transport.recv(512, timeout_ms=80)  # type: ignore[attr-defined]
            if rx:
                engine.handle_rx_bytes(rx)

            do_poll = False
            try:
                wake_q.get_nowait()
                do_poll = True
            except queue.Empty:
                pass
            if do_poll or (time.monotonic() - last_poll >= args.poll_sec):
                last_poll = time.monotonic()
                try:
                    engine.push_sync(force_all=False)
                except Exception as exc:
                    print(f"[PROXY] Backend poll warning: {exc}", file=sys.stderr, flush=True)
    except KeyboardInterrupt:
        print("\n[PROXY] Disconnecting cleanly...", flush=True)
    finally:
        transport.close()  # type: ignore[attr-defined]
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
