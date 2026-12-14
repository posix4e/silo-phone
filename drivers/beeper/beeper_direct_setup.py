#!/usr/bin/env python3
"""Silo EL2 Direct Zero-Proxy Wi-Fi 7 Beeper Desktop Provisioning & Sync CLI.

Zero pip dependencies — uses Python stdlib + macOS libusb-1.0 via ctypes (`18d1:5110`).
Provisions the Pixel 9 Pro XL's `@[secret]` encrypted Vault (`SVL1`, SiloSecretStore.lean) with:
  - Slot 0  (`beeper_token`):  bytes 0..47 of Beeper Desktop Client API Bearer token
  - Slot 14 (`beeper_token2`): bytes 48..95 (deleted when token <= 48 B so stale tails never persist)
  - Slot 1  (`beeper_host`):   `<ipv4>:<port>` (e.g. `<lan-ip>:23373`)
Then triggers direct untethered Wi-Fi 7 HTTP sync (`'y'`) directly from Pixel -> Beeper Desktop
with ZERO Python proxy (only handing off in-memory to `beeper_usb_proxy.py` if an OAuth
JWT exceeds the 96-byte split-slot Vault limit).

Usage:
  python3 beeper_direct_setup.py --self-test
  python3 beeper_direct_setup.py --oauth --host <lan-ip> [--port 23373] [--pin 1337] [--pixel-ip <pixel-ip>] [--no-proxy]
  BEEPER_TOKEN=... python3 beeper_direct_setup.py --host <lan-ip> [--port 23373] [--pin 1337]
  python3 beeper_direct_setup.py --host <lan-ip> --token-stdin [--pin 1337]
  python3 beeper_direct_setup.py --host <lan-ip> --allow-empty-token  # update slot 1 / 401 probe
  python3 beeper_direct_setup.py --sync-now
"""
import argparse
import base64
import ctypes
import hashlib
import hmac
import http.server
import json
import os
import secrets
import socket
import struct
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser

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
VL_CMD_DELETE = 6

VL_ACK_STATUS = 0x81
VL_ACK_UNLOCK = 0x82
VL_ACK_PUT = 0x84
VL_ACK_DELETE = 0x86

SLOT_BEEPER_TOKEN = 0
SLOT_BEEPER_HOST = 1
SLOT_BEEPER_TOKEN2 = 14
SLOT_MAX_COUNT = 16
SLOT_LABEL_BYTES = 16
SLOT_MAX_PT_BYTES = 48
MAX_SPLIT_TOKEN_BYTES = SLOT_MAX_PT_BYTES * 2  # 96 B across slots 0 + 14

LABEL_BEEPER_TOKEN = b"beeper_token"
LABEL_BEEPER_TOKEN2 = b"beeper_token2"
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
    if not (0 <= slot < SLOT_MAX_COUNT):
        raise ValueError(f"Vault slot must be 0..{SLOT_MAX_COUNT - 1}, got {slot}")
    if len(secret) == 0 or len(secret) > SLOT_MAX_PT_BYTES:
        raise ValueError(f"Vault secret must be 1..{SLOT_MAX_PT_BYTES} bytes, got {len(secret)}")
    lbl16 = label[:SLOT_LABEL_BYTES].ljust(SLOT_LABEL_BYTES, b"\x00")
    return bytes([slot, len(secret)]) + lbl16 + secret


def build_svl1_delete_payload(slot: int) -> bytes:
    if not (0 <= slot < SLOT_MAX_COUNT):
        raise ValueError(f"Vault slot must be 0..{SLOT_MAX_COUNT - 1}, got {slot}")
    return bytes([slot])


def split_token_for_vault(token_bytes: bytes) -> tuple[bytes, bytes]:
    """Split a Bearer token (1..96 B) into (slot0_bytes[0:48], slot14_bytes[48:96])."""
    if len(token_bytes) == 0 or len(token_bytes) > MAX_SPLIT_TOKEN_BYTES:
        raise ValueError(
            f"Token must be 1..{MAX_SPLIT_TOKEN_BYTES} bytes for split-slot Vault storage, got {len(token_bytes)}"
        )
    return token_bytes[:SLOT_MAX_PT_BYTES], token_bytes[SLOT_MAX_PT_BYTES:]


def validate_bearer_token(token: str) -> bytes:
    """Validate Bearer token for ASCII header safety without ever echoing the token."""
    cleaned = token.strip()
    if not cleaned:
        raise ValueError("Bearer token is empty")
    if any(ch.isspace() or ord(ch) < 0x21 or ord(ch) > 0x7E for ch in cleaned):
        raise ValueError("Bearer token contains invalid whitespace or non-printable ASCII characters")
    return cleaned.encode("ascii")


def write_secret_file_0600(path: str, secret: str) -> None:
    """Atomically create/overwrite a secret file with mode 0600 (no world-readable window)."""
    cache_dir = os.path.dirname(os.path.abspath(path))
    os.makedirs(cache_dir, mode=0o700, exist_ok=True)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.fchmod(fd, 0o600)
        os.write(fd, (secret + "\n").encode("utf-8"))
    finally:
        os.close(fd)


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
        "auth_ok": http_status == 200,
        "reauth_required": http_status in (401, 403),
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
# OAuth 2.0 Dynamic Client Registration + PKCE S256 (Beeper Desktop v5.0.0)
# ============================================================================

OAUTH_CLIENT_NAME = "Silo Phone (Pure-Lean EL2)"
OAUTH_SCOPE = "read write"
DEFAULT_WIFI_PROXY_PORT = 5110


def generate_pkce_pair() -> tuple[str, str]:
    """Generate RFC 7636 PKCE (code_verifier, S256 code_challenge)."""
    verifier = base64.urlsafe_b64encode(secrets.token_bytes(32)).rstrip(b"=").decode("ascii")
    digest = hashlib.sha256(verifier.encode("ascii")).digest()
    challenge = base64.urlsafe_b64encode(digest).rstrip(b"=").decode("ascii")
    return verifier, challenge


def _redact_error_detail(detail: str) -> str:
    if "access_token" in detail.lower():
        return "<redacted response containing access_token>"
    return detail[:300]


def verify_beeper_token(base_url: str, access_token: str, timeout_s: float = 5.0) -> int:
    """Read-only probe against GET /v1/chats?limit=1; returns HTTP status (0 on network error).

    Never prints, logs, or returns the Bearer token or response body.
    """
    url = f"{base_url.rstrip('/')}/v1/chats?limit=1"
    req = urllib.request.Request(
        url,
        headers={
            "Authorization": f"Bearer {access_token}",
            "Accept": "application/json",
            "Connection": "close",
        },
        method="GET",
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout_s) as resp:
            resp.read(64)
            return int(resp.status)
    except urllib.error.HTTPError as exc:
        try:
            exc.read(64)
        except Exception:
            pass
        return int(exc.code)
    except Exception:
        return 0


def _http_post_json(url: str, body: dict, timeout_s: float = 10.0) -> dict:
    raw = json.dumps(body).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=raw,
        headers={"Content-Type": "application/json", "Accept": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout_s) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        detail = _redact_error_detail(exc.read().decode("utf-8", errors="replace"))
        raise RuntimeError(f"POST {url} failed (HTTP {exc.code}): {detail}") from exc


def _http_post_form(url: str, fields: dict, timeout_s: float = 10.0) -> dict:
    raw = urllib.parse.urlencode(fields).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=raw,
        headers={
            "Content-Type": "application/x-www-form-urlencoded",
            "Accept": "application/json",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout_s) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        detail = _redact_error_detail(exc.read().decode("utf-8", errors="replace"))
        raise RuntimeError(f"POST {url} failed (HTTP {exc.code}): {detail}") from exc


def oauth_acquire_token(
    oauth_base_url: str,
    timeout_s: float = 120.0,
    open_browser_fn=None,
    quiet: bool = False,
) -> str:
    """Run RFC 7591 DCR + OAuth 2.0 Authorization Code + PKCE S256 against Beeper Desktop.

    Never prints or logs the resulting access_token.
    """
    base = oauth_base_url.rstrip("/")
    result: dict = {"code": None, "state": None, "error": None}
    done_evt = threading.Event()

    class _CallbackHandler(http.server.BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            return  # Keep stdout/stderr clean and never log query params/codes

        def do_GET(self):
            parsed = urllib.parse.urlparse(self.path)
            if parsed.path != "/callback":
                self.send_response(404)
                self.end_headers()
                return
            if done_evt.is_set():
                self.send_response(409)
                self.end_headers()
                return
            qs = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
            err = (qs.get("error") or [""])[0]
            code = (qs.get("code") or [""])[0]
            st = (qs.get("state") or [""])[0]
            if err:
                desc = (qs.get("error_description") or [""])[0]
                result["error"] = f"{err}: {desc}".strip(": ")
                body = (
                    "<html><body><h2>Silo Phone Authorization Declined</h2>"
                    "<p>You can close this tab and return to your terminal.</p></body></html>"
                ).encode("utf-8")
                self.send_response(400)
            elif code:
                result["code"] = code
                result["state"] = st
                body = (
                    "<html><body><h2>Silo Phone Authorized!</h2>"
                    "<p>Token exchange complete. You can close this tab and return to your terminal.</p></body></html>"
                ).encode("utf-8")
                self.send_response(200)
            else:
                result["error"] = "Missing authorization code in callback"
                body = b"<html><body><h2>Missing authorization code</h2></body></html>"
                self.send_response(400)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            done_evt.set()

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _CallbackHandler)
    cb_port = server.server_address[1]
    redirect_uri = f"http://127.0.0.1:{cb_port}/callback"
    srv_thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.1}, daemon=True)
    srv_thread.start()

    try:
        reg = _http_post_json(
            f"{base}/oauth/register",
            {
                "client_name": OAUTH_CLIENT_NAME,
                "redirect_uris": [redirect_uri],
                "grant_types": ["authorization_code"],
                "response_types": ["code"],
                "token_endpoint_auth_method": "none",
                "scope": OAUTH_SCOPE,
            },
        )
        client_id = str(reg.get("client_id") or "").strip()
        if not client_id:
            raise RuntimeError("OAuth DCR /oauth/register response missing client_id")
        auth_endpoint = str(reg.get("authorization_endpoint") or f"{base}/oauth/authorize")
        token_endpoint = str(reg.get("token_endpoint") or f"{base}/oauth/token")

        code_verifier, code_challenge = generate_pkce_pair()
        state = secrets.token_urlsafe(24)

        query = urllib.parse.urlencode(
            {
                "client_id": client_id,
                "redirect_uri": redirect_uri,
                "response_type": "code",
                "scope": OAUTH_SCOPE,
                "code_challenge": code_challenge,
                "code_challenge_method": "S256",
                "state": state,
            }
        )
        auth_url = f"{auth_endpoint}?{query}"

        if not quiet:
            print("[OAUTH] Registered dynamic OAuth 2.0 PKCE client with Beeper Desktop.")
            print(f"[OAUTH] Approve access in your browser (callback http://127.0.0.1:{cb_port}/callback, waiting up to {int(timeout_s)}s):")
            print(f"        {auth_url}", flush=True)

        opener = open_browser_fn if open_browser_fn is not None else webbrowser.open
        opened = False
        try:
            opened = bool(opener(auth_url))
        except Exception:
            opened = False
        if not quiet and not opened:
            print("[OAUTH] Could not auto-open browser; open the URL above manually to approve access.", flush=True)

        deadline = time.monotonic() + timeout_s
        while not done_evt.is_set():
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError(f"Timed out after {int(timeout_s)}s waiting for Beeper OAuth approval callback")
            done_evt.wait(timeout=min(0.25, remaining))

        if result["error"]:
            raise RuntimeError(f"Beeper OAuth authorization failed: {result['error']}")
        if not result["code"]:
            raise RuntimeError("Beeper OAuth callback returned no authorization code")
        if not hmac.compare_digest(str(result["state"] or ""), state):
            raise RuntimeError("Beeper OAuth state mismatch (CSRF protection triggered)")

        tok_resp = _http_post_form(
            token_endpoint,
            {
                "grant_type": "authorization_code",
                "code": result["code"],
                "code_verifier": code_verifier,
                "client_id": client_id,
            },
        )
        access_token = str(tok_resp.get("access_token") or "").strip()
        if not access_token:
            raise RuntimeError("Beeper OAuth /oauth/token response missing access_token")
        return access_token
    finally:
        server.shutdown()
        server.server_close()


def build_proxy_handoff_argv(
    host: str,
    port: int,
    pixel_ip: str = "",
    wifi_port: int = DEFAULT_WIFI_PROXY_PORT,
) -> list[str]:
    """Build argv for in-memory handoff to beeper_usb_proxy.py (token is NEVER placed in argv)."""
    proxy_script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "beeper_usb_proxy.py")
    argv = [sys.executable, proxy_script, "--beeper-local-url", f"http://{host}:{port}"]
    if pixel_ip:
        argv.extend(["--pixel-ip", pixel_ip, "--wifi-port", str(wifi_port)])
    return argv


def decide_token_delivery(
    access_token: str,
    host: str,
    port: int,
    pixel_ip: str = "",
    wifi_port: int = DEFAULT_WIFI_PROXY_PORT,
) -> dict:
    """Choose direct Pixel split-slot Vault sealing (<= 96 B: slots 0 + 14) vs proxy handoff (> 96 B)."""
    token_bytes = access_token.encode("utf-8")
    if len(token_bytes) <= MAX_SPLIT_TOKEN_BYTES:
        part0, part1 = split_token_for_vault(token_bytes)
        return {
            "mode": "vault",
            "token_len": len(token_bytes),
            "slot_count": 2 if part1 else 1,
            "slots": [SLOT_BEEPER_TOKEN, SLOT_BEEPER_TOKEN2] if part1 else [SLOT_BEEPER_TOKEN],
            "part0_len": len(part0),
            "part1_len": len(part1),
            "host_port": encode_host_port(host, port),
        }
    return {
        "mode": "proxy",
        "token_len": len(token_bytes),
        "argv": build_proxy_handoff_argv(host, port, pixel_ip=pixel_ip, wifi_port=wifi_port),
    }


def handoff_to_proxy(
    access_token: str,
    host: str,
    port: int,
    pixel_ip: str = "",
    wifi_port: int = DEFAULT_WIFI_PROXY_PORT,
) -> int:
    """Launch beeper_usb_proxy.py with the OAuth token passed strictly in-memory via env."""
    argv = build_proxy_handoff_argv(host, port, pixel_ip=pixel_ip, wifi_port=wifi_port)
    transport_desc = f"Wi-Fi 7 UDP ({pixel_ip}:{wifi_port})" if pixel_ip else "USB-C (18d1:5110)"
    print(
        f"[OAUTH] Access token is {len(access_token.encode('utf-8'))} B (> {MAX_SPLIT_TOKEN_BYTES} B split-slot Vault limit — redacted).",
        flush=True,
    )
    print(
        f"[OAUTH] Handing off in-memory to beeper_usb_proxy.py over {transport_desc} -> http://{host}:{port}",
        flush=True,
    )
    child_env = os.environ.copy()
    child_env["BEEPER_TOKEN"] = access_token
    proc = subprocess.run(argv, env=child_env, check=False)
    return int(proc.returncode)


# ============================================================================
# Offline Self-Test Suite
# ============================================================================

def _run_mock_oauth_loopback_test(
    issued_token: str,
    tamper_state: bool = False,
) -> tuple[str, dict]:
    """Spin up an in-process mock Beeper OAuth2 DCR + PKCE S256 server and exercise oauth_acquire_token()."""
    state_bag: dict = {"registered": None, "auth_query": None, "token_form": None}

    class _MockBeeperOAuthHandler(http.server.BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            return

        def do_POST(self):
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length).decode("utf-8")
            if self.path == "/oauth/register":
                req = json.loads(raw)
                assert req["client_name"] == OAUTH_CLIENT_NAME
                assert req["token_endpoint_auth_method"] == "none"
                assert req["grant_types"] == ["authorization_code"]
                assert req["response_types"] == ["code"]
                assert req["scope"] == OAUTH_SCOPE
                assert len(req["redirect_uris"]) == 1
                state_bag["registered"] = req
                port = self.server.server_address[1]
                resp = {
                    "client_id": "mock-silo-client-1",
                    "client_name": req["client_name"],
                    "grant_types": req["grant_types"],
                    "response_types": req["response_types"],
                    "redirect_uris": req["redirect_uris"],
                    "scope": req["scope"],
                    "token_endpoint_auth_method": "none",
                    "client_id_issued_at": 1700000000,
                    "authorization_endpoint": f"http://127.0.0.1:{port}/oauth/authorize",
                    "token_endpoint": f"http://127.0.0.1:{port}/oauth/token",
                }
                payload = json.dumps(resp).encode("utf-8")
                self.send_response(201)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
                return

            if self.path == "/oauth/token":
                form = {k: v[0] for k, v in urllib.parse.parse_qs(raw).items()}
                state_bag["token_form"] = form
                assert form.get("grant_type") == "authorization_code"
                assert form.get("code") == "mock-auth-code-42"
                assert form.get("client_id") == "mock-silo-client-1"
                verifier = form.get("code_verifier", "")
                expected_ch = (
                    base64.urlsafe_b64encode(hashlib.sha256(verifier.encode("ascii")).digest())
                    .rstrip(b"=")
                    .decode("ascii")
                )
                assert expected_ch == state_bag["auth_query"]["code_challenge"], "PKCE S256 mismatch!"
                resp = {
                    "access_token": issued_token,
                    "token_type": "Bearer",
                    "expires_in": 3600,
                    "scope": OAUTH_SCOPE,
                }
                payload = json.dumps(resp).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
                return

            self.send_response(404)
            self.end_headers()

        def do_GET(self):
            parsed = urllib.parse.urlparse(self.path)
            if parsed.path == "/oauth/authorize":
                qs = {k: v[0] for k, v in urllib.parse.parse_qs(parsed.query).items()}
                assert qs.get("client_id") == "mock-silo-client-1"
                assert qs.get("response_type") == "code"
                assert qs.get("code_challenge_method") == "S256"
                assert qs.get("scope") == OAUTH_SCOPE
                state_bag["auth_query"] = qs
                cb_state = "tampered-state" if tamper_state else qs["state"]
                cb_url = f"{qs['redirect_uri']}?{urllib.parse.urlencode({'code': 'mock-auth-code-42', 'state': cb_state})}"
                self.send_response(302)
                self.send_header("Location", cb_url)
                self.end_headers()
                return
            self.send_response(404)
            self.end_headers()

    mock_srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _MockBeeperOAuthHandler)
    mock_port = mock_srv.server_address[1]
    t = threading.Thread(target=mock_srv.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
    t.start()

    def _sim_browser(url: str) -> None:
        # Simulate the user approving the consent page and following the 302 redirect to /callback
        def _hit():
            with urllib.request.urlopen(url, timeout=5) as r:
                r.read()
        threading.Thread(target=_hit, daemon=True).start()

    try:
        tok = oauth_acquire_token(
            f"http://127.0.0.1:{mock_port}",
            timeout_s=5.0,
            open_browser_fn=_sim_browser,
            quiet=True,
        )
        return tok, state_bag
    finally:
        mock_srv.shutdown()
        mock_srv.server_close()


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
    assert s_ok["ok"] and s_ok["auth_ok"] and not s_ok["reauth_required"] and s_ok["http_status"] == 200 and s_ok["chats"] == 4
    unauth_log = "BEEPER DIRECT SYNC: STATUS=401 CHATS=0\n"
    s_401 = parse_direct_sync_log(unauth_log)
    assert s_401["ok"] and not s_401["auth_ok"] and s_401["reauth_required"] and s_401["http_status"] == 401
    tests.append("Direct zero-proxy Wi-Fi 7 Beeper sync log parser (HTTP 200 & 401 probe)")

    # 4. Full loopback OAuth 2.0 DCR + PKCE S256 -> short token (<= 48 B) single-slot Vault seal + delete slot 14 + CSRF rejection
    short_tok = "bpr_short_oauth_token_32bytes_ok"
    got_short, meta_short = _run_mock_oauth_loopback_test(short_tok, tamper_state=False)
    assert got_short == short_tok
    assert meta_short["registered"] is not None and meta_short["token_form"] is not None
    plan_vault = decide_token_delivery(got_short, "192.0.2.10", 23373)
    assert plan_vault["mode"] == "vault" and plan_vault["slot_count"] == 1 and plan_vault["token_len"] == len(short_tok)
    sp0, sp1 = split_token_for_vault(got_short.encode("utf-8"))
    assert sp0 == got_short.encode("utf-8") and sp1 == b""
    vp0 = build_svl1_put_payload(SLOT_BEEPER_TOKEN, LABEL_BEEPER_TOKEN, sp0)
    vp1 = build_svl1_put_payload(SLOT_BEEPER_HOST, LABEL_BEEPER_HOST, plan_vault["host_port"])
    vd14 = build_svl1_delete_payload(SLOT_BEEPER_TOKEN2)
    assert vp0[1] == len(short_tok) and vp1[18:] == b"192.0.2.10:23373" and vd14 == bytes([14])
    fd14 = pack_svl1(VL_CMD_DELETE, 4, vd14)
    assert extract_svl1(bytearray(fd14), {VL_CMD_DELETE}) == (VL_CMD_DELETE, 4, bytes([14]))
    # Verify OAuth state mismatch is rejected
    try:
        _run_mock_oauth_loopback_test(short_tok, tamper_state=True)
        raise AssertionError("Tampered OAuth state must be rejected")
    except RuntimeError as exc:
        assert "state mismatch" in str(exc).lower()
    tests.append("OAuth2 DCR + PKCE S256 loopback (<=48B Vault seal + slot 14 clear + CSRF state rejection)")

    # 5. Full loopback OAuth 2.0 DCR + PKCE S256 -> 49 B split-slot (slots 0 + 14) round-trip + 96 B boundary
    tok_49 = "bpr_" + ("x" * 45)
    assert len(tok_49) == 49
    got_49, _ = _run_mock_oauth_loopback_test(tok_49, tamper_state=False)
    assert got_49 == tok_49
    plan_49 = decide_token_delivery(got_49, "192.0.2.10", 23373)
    assert plan_49["mode"] == "vault" and plan_49["slot_count"] == 2 and plan_49["slots"] == [0, 14]
    p49_0, p49_1 = split_token_for_vault(got_49.encode("ascii"))
    assert len(p49_0) == 48 and len(p49_1) == 1
    svl_put0 = pack_svl1(VL_CMD_PUT, 10, build_svl1_put_payload(SLOT_BEEPER_TOKEN, LABEL_BEEPER_TOKEN, p49_0))
    svl_put14 = pack_svl1(VL_CMD_PUT, 11, build_svl1_put_payload(SLOT_BEEPER_TOKEN2, LABEL_BEEPER_TOKEN2, p49_1))
    rx_stream = bytearray(svl_put0 + svl_put14)
    out0 = extract_svl1(rx_stream, {VL_CMD_PUT})
    out14 = extract_svl1(rx_stream, {VL_CMD_PUT})
    assert out0 is not None and out14 is not None
    assert out0[2][0] == 0 and out0[2][1] == 48 and out0[2][2:18] == LABEL_BEEPER_TOKEN.ljust(16, b"\x00")
    assert out14[2][0] == 14 and out14[2][1] == 1 and out14[2][2:18] == LABEL_BEEPER_TOKEN2.ljust(16, b"\x00")
    reassembled_49 = out0[2][18:] + out14[2][18:]
    assert reassembled_49 == got_49.encode("ascii")
    tok_96 = "b" * 96
    plan_96 = decide_token_delivery(tok_96, "192.0.2.10", 23373)
    assert plan_96["mode"] == "vault" and plan_96["slot_count"] == 2 and plan_96["part0_len"] == 48 and plan_96["part1_len"] == 48
    tests.append("49 B split-slot Vault round-trip (slot 0 + slot 14) & 96 B exact max boundary")

    # 6. Full loopback OAuth 2.0 DCR + PKCE S256 -> long JWT (> 96 B) in-memory proxy handoff (USB-C & Wi-Fi 7)
    long_jwt = "eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9." + ("a" * 64) + ".sig_mock_jwt"
    assert len(long_jwt) > MAX_SPLIT_TOKEN_BYTES
    got_long, _ = _run_mock_oauth_loopback_test(long_jwt, tamper_state=False)
    assert got_long == long_jwt and len(got_long) > MAX_SPLIT_TOKEN_BYTES
    plan_usb = decide_token_delivery(got_long, "192.0.2.10", 23373)
    assert plan_usb["mode"] == "proxy" and plan_usb["token_len"] == len(long_jwt)
    assert "--beeper-local-url" in plan_usb["argv"] and "http://192.0.2.10:23373" in plan_usb["argv"]
    assert "--pixel-ip" not in plan_usb["argv"]
    assert all(long_jwt not in arg for arg in plan_usb["argv"]), "Token must never appear in proxy argv!"
    plan_wifi = decide_token_delivery(got_long, "192.0.2.10", 23373, pixel_ip="192.0.2.94", wifi_port=5110)
    assert plan_wifi["mode"] == "proxy"
    assert "--pixel-ip" in plan_wifi["argv"] and "192.0.2.94" in plan_wifi["argv"]
    assert "--wifi-port" in plan_wifi["argv"] and "5110" in plan_wifi["argv"]
    assert all(long_jwt not in arg for arg in plan_wifi["argv"]), "Token must never appear in proxy argv!"
    tests.append("OAuth2 DCR + PKCE S256 loopback (>96B JWT in-memory proxy handoff USB-C & Wi-Fi 7)")

    # 6. Bearer token validation (rejects whitespace/CR/LF/empty/non-ASCII without echoing token)
    assert validate_bearer_token("  bpr_valid_tok-123  ") == b"bpr_valid_tok-123"
    for bad_tok in ("", "   ", "bad\ntoken", "bad token", "bad\rtoken", "bad\x00token", "caf\u00e9"):
        try:
            validate_bearer_token(bad_tok)
            raise AssertionError("Should reject invalid Bearer token")
        except ValueError as exc:
            assert bad_tok.strip() == "" or bad_tok.strip() not in str(exc), "Token leaked in error!"
    tests.append("Bearer token ASCII/control-byte validation (no secret echo)")

    # 7. Token verification probe + atomic 0600 cache write (never leaks token)
    import tempfile
    with tempfile.TemporaryDirectory() as td:
        tpath = os.path.join(td, "beeper_token")
        write_secret_file_0600(tpath, "mock_tok_for_perm_test")
        assert (os.stat(tpath).st_mode & 0o777) == 0o600
        with open(tpath, "r", encoding="utf-8") as fh:
            assert fh.read().strip() == "mock_tok_for_perm_test"

    class _VerifyHandler(http.server.BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            return

        def do_GET(self):
            auth = self.headers.get("Authorization", "")
            code = 200 if auth == "Bearer mock_good_tok" else 401
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(b'{"items":[]}' if code == 200 else b'{"code":"unauthorized"}')

    vsrv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _VerifyHandler)
    vt = threading.Thread(target=vsrv.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
    vt.start()
    try:
        vurl = f"http://127.0.0.1:{vsrv.server_address[1]}"
        assert verify_beeper_token(vurl, "mock_good_tok") == 200
        assert verify_beeper_token(vurl, "mock_stale_tok") == 401
    finally:
        vsrv.shutdown()
        vsrv.server_close()
    assert _redact_error_detail('{"access_token":"secret"}') != '{"access_token":"secret"}'
    tests.append("Atomic 0600 cache write + read-only token probe (200/401) + error redaction")

    for i, name in enumerate(tests, 1):
        print(f"  [PASS {i}/{len(tests)}] {name}")
    print(f"ALL {len(tests)}/{len(tests)} Silo beeper_direct_setup.py self-tests PASSED!")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Silo EL2 Direct Zero-Proxy Wi-Fi 7 Beeper Provisioning & Sync CLI")
    ap.add_argument("--self-test", action="store_true", help="Run offline SVL1/OAuth2-PKCE/host:port/sync-parser self-tests")
    ap.add_argument("--oauth", action="store_true", help="Acquire Beeper Desktop token via OAuth 2.0 DCR + PKCE S256 (caches 0600 in ~/.silo/beeper_token)")
    ap.add_argument("--reauth", action="store_true", help="Force fresh browser OAuth flow instead of reusing ~/.silo/beeper_token")
    ap.add_argument("--no-proxy", action="store_true", help="Do not launch blocking beeper_usb_proxy.py when an OAuth token exceeds the 96 B split-slot Vault cap")
    ap.add_argument("--skip-verify", action="store_true", help="Skip read-only GET /v1/chats?limit=1 token check before Vault provisioning")
    ap.add_argument("--token-file", default="", help="Read Beeper Bearer token from a file (stripped; never echoed)")
    ap.add_argument("--token-stdin", action="store_true", help="Read Beeper Bearer token from stdin (avoids shell history/argv)")
    ap.add_argument("--host", help="LAN IPv4 address of Beeper Desktop host (e.g. 192.168.x.y)")
    ap.add_argument("--port", type=int, default=23373, help="Beeper Desktop Client API port (default: 23373)")
    ap.add_argument("--pin", default="1337", help="Silo Vault PIN to unlock before provisioning (default: 1337)")
    ap.add_argument("--token-env", default="BEEPER_TOKEN", help="Env var holding Beeper Bearer token (default: BEEPER_TOKEN)")
    ap.add_argument("--pixel-ip", default="", help="Optional Pixel IPv4 for wireless Wi-Fi 7 UDP proxy fallback if OAuth token > 96 B")
    ap.add_argument("--wifi-port", type=int, default=DEFAULT_WIFI_PROXY_PORT, help=f"Wi-Fi 7 proxy UDP port (default: {DEFAULT_WIFI_PROXY_PORT})")
    ap.add_argument("--oauth-timeout", type=float, default=120.0, help="Seconds to wait for OAuth browser approval (default: 120)")
    ap.add_argument("--allow-empty-token", action="store_true", help="Provision host only (for unauthenticated 401/health probe)")
    ap.add_argument("--no-sync", action="store_true", help="Provision Vault slots without triggering immediate Wi-Fi sync")
    ap.add_argument("--sync-now", action="store_true", help="Trigger direct Wi-Fi 7 Beeper sync on Pixel without re-provisioning")
    ap.add_argument("--trigger", default="y", help="USB ASCII trigger character for direct Beeper sync (default: 'y')")
    ap.add_argument("--timeout", type=float, default=10.0, help="USB open timeout seconds")
    args = ap.parse_args()

    if args.self_test:
        return run_self_test()

    if not args.host and not args.sync_now and not args.oauth:
        ap.print_help()
        return 1

    token_bytes = b""
    host_bytes = b""
    if args.host:
        host_bytes = encode_host_port(args.host, args.port)

    if args.oauth:
        oauth_host = args.host or "127.0.0.1"
        base_url = f"http://{oauth_host}:{args.port}"
        tok_cache_path = os.path.expanduser("~/.silo/beeper_token")
        access_token = ""
        if not args.reauth and os.path.isfile(tok_cache_path):
            try:
                with open(tok_cache_path, "r", encoding="utf-8") as fh:
                    access_token = fh.read().strip()
                if access_token:
                    validate_bearer_token(access_token)
                    if not args.skip_verify:
                        st = verify_beeper_token(base_url, access_token)
                        if st in (401, 403):
                            print(f"[OAUTH] Cached token rejected by {base_url} (HTTP {st}); starting fresh OAuth PKCE flow.")
                            access_token = ""
                        elif st == 200:
                            print(f"[OAUTH] Reusing verified cached token from {tok_cache_path} (HTTP 200, redacted).")
                        else:
                            print(f"[OAUTH] Reusing cached token from {tok_cache_path} (probe HTTP {st}, redacted).")
                    else:
                        print(f"[OAUTH] Reusing cached token from {tok_cache_path} (redacted).")
            except (OSError, ValueError):
                access_token = ""
        if not access_token:
            access_token = oauth_acquire_token(
                base_url,
                timeout_s=args.oauth_timeout,
            )
            validate_bearer_token(access_token)
            try:
                write_secret_file_0600(tok_cache_path, access_token)
                print(f"[OAUTH] Cached token in {tok_cache_path} (mode 0600, redacted).")
            except OSError as exc:
                print(f"[OAUTH] WARN: could not cache token: {exc}", file=sys.stderr)
        token_bytes = validate_bearer_token(access_token)
        tok_len = len(token_bytes)
        if tok_len > MAX_SPLIT_TOKEN_BYTES:
            if args.no_proxy or args.no_sync:
                print(
                    f"[OAUTH] Access token is {tok_len} B (> {MAX_SPLIT_TOKEN_BYTES} B split-slot Vault limit — redacted). "
                    "Skipping blocking proxy handoff."
                )
                print(
                    f"[OAUTH] To run proxy: python3 drivers/beeper/beeper_usb_proxy.py --beeper-local-url {base_url} "
                    "(token cached in ~/.silo/beeper_token)"
                )
                if args.host:
                    print(
                        f"[OAUTH] To update Vault slot 1 host only: "
                        f"python3 drivers/beeper/beeper_direct_setup.py --host {args.host} --port {args.port} --allow-empty-token"
                    )
                return 0
            return handoff_to_proxy(
                access_token,
                oauth_host,
                args.port,
                pixel_ip=args.pixel_ip,
                wifi_port=args.wifi_port,
            )
        slot_desc = "slots 0+14" if tok_len > SLOT_MAX_PT_BYTES else "slot 0"
        print(f"[OAUTH] Received access token ({tok_len} B <= {MAX_SPLIT_TOKEN_BYTES} B split-slot Vault limit -> {slot_desc}, redacted).")
        if not args.host:
            print("ERROR: Pass --host <lan-ip> with --oauth so the Pixel Vault Slot 1 can store your Mac's LAN IP.", file=sys.stderr)
            return 1
    elif args.host:
        if args.token_stdin:
            raw_tok = sys.stdin.read()
        elif args.token_file:
            with open(os.path.expanduser(args.token_file), "r", encoding="utf-8") as fh:
                raw_tok = fh.read()
        else:
            raw_tok = os.environ.get(args.token_env, "")
        raw_tok = raw_tok.strip()
        if raw_tok:
            token_bytes = validate_bearer_token(raw_tok)
            if not args.skip_verify:
                st = verify_beeper_token(f"http://{args.host}:{args.port}", token_bytes.decode("ascii"))
                if st in (401, 403):
                    print(
                        f"ERROR: Beeper Desktop rejected token with HTTP {st} (token redacted). "
                        "Refusing to seal a bad token into Vault slot 0 (pass --skip-verify to override).",
                        file=sys.stderr,
                    )
                    return 4
                print(f"[BEEPER] Token check against http://{args.host}:{args.port}/v1/chats?limit=1 -> HTTP {st} ({len(token_bytes)} B, redacted)")
            if len(token_bytes) > MAX_SPLIT_TOKEN_BYTES:
                print(
                    f"ERROR: Token is {len(token_bytes)} B (split-slot Vault max is {MAX_SPLIT_TOKEN_BYTES} B across slots 0+14). "
                    "Use beeper_usb_proxy.py or --oauth for proxy handoff.",
                    file=sys.stderr,
                )
                return 1
        elif not args.allow_empty_token:
            print(
                f"ERROR: Set ${args.token_env}, pass --token-stdin/--token-file, pass --oauth for Beeper Desktop PKCE login, "
                "or pass --allow-empty-token to update slot 1 / run a 401 probe.",
                file=sys.stderr,
            )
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
                part0, part1 = split_token_for_vault(token_bytes)
                p0 = build_svl1_put_payload(SLOT_BEEPER_TOKEN, LABEL_BEEPER_TOKEN, part0)
                _, _, r0, t0 = link.svl1_transact(VL_CMD_PUT, seq, p0)
                seq = (seq + 1) & 0xFF
                ok0, _ = struct.unpack("<II", r0)
                print(f"[VAULT] PUT slot[0] beeper_token ({len(part0)} B, redacted, {t0:.2f} ms): {'STORED' if ok0 else 'FAILED'}")
                if not ok0:
                    return 3
                if part1:
                    p14 = build_svl1_put_payload(SLOT_BEEPER_TOKEN2, LABEL_BEEPER_TOKEN2, part1)
                    _, _, r14, t14 = link.svl1_transact(VL_CMD_PUT, seq, p14)
                    seq = (seq + 1) & 0xFF
                    ok14, _ = struct.unpack("<II", r14)
                    print(f"[VAULT] PUT slot[14] beeper_token2 ({len(part1)} B, redacted, {t14:.2f} ms): {'STORED' if ok14 else 'FAILED'}")
                    if not ok14:
                        return 3
                else:
                    d14 = build_svl1_delete_payload(SLOT_BEEPER_TOKEN2)
                    _, _, rd14, td14 = link.svl1_transact(VL_CMD_DELETE, seq, d14)
                    seq = (seq + 1) & 0xFF
                    okd14, _ = struct.unpack("<II", rd14)
                    print(f"[VAULT] DEL slot[14] beeper_token2 ({td14:.2f} ms): {'CLEARED' if okd14 else 'FAILED'}")
                    if not okd14:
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
                if summary["reauth_required"]:
                    print(
                        "[BEEPER] Auth required: create an in-app token in Beeper Desktop (Settings -> Integrations) "
                        "or run with --oauth --reauth (tokens > 96 B require beeper_usb_proxy.py)."
                    )
            else:
                print("[BEEPER] Sync trigger sent (check Pixel OLED Beeper tab / `silo_ctl.py log`).")
        return 0
    finally:
        link.close()


if __name__ == "__main__":
    raise SystemExit(main())
