#!/usr/bin/env python3
"""Silo EL2 RFC 3261 SIP + SDP + RFC 3550 RTP (G.711 u-law PCMU) VoIP Gateway.

Zero pip dependencies — uses Python stdlib UDP sockets & hashlib only.
Pairs directly with `drivers/phone/SiloSipPhone.lean` running over untethered Wi-Fi 7 on
Google Pixel 9 Pro XL (`komodo`).

Modes:
  python3 sip_gateway.py --self-test
  python3 sip_gateway.py --echo-server [--bind 0.0.0.0] [--port 5060] [--rtp-port 5062]
  python3 sip_gateway.py --echo-server --require-auth --user alice --password secret [--auth-code 401|407]
  SIP_PASSWORD=... python3 sip_gateway.py --trunk-host sip.example.net --trunk-user myuser
"""
import argparse
import hashlib
import hmac
import math
import os
import re
import secrets
import socket
import struct
import sys
import threading
import time

# ============================================================================
# ITU-T G.711 u-law Reference Helpers (Bit-Exact Parity With SiloSipPhone.lean)
# ============================================================================

ULAW_BIAS = 0x84
ULAW_CLIP = 32635


def ulaw_encode(pcm16: int) -> int:
    s16 = pcm16 & 0xFFFF
    is_neg = bool(s16 & 0x8000)
    sign_bit = 0x80 if is_neg else 0x00
    mag = ((0x10000 - s16) & 0xFFFF) if is_neg else s16
    if mag > ULAW_CLIP:
        mag = ULAW_CLIP
    biased = mag + ULAW_BIAS
    exp = 7
    while exp > 0 and not (biased & (0x80 << exp)):
        exp -= 1
    mant = (biased >> (exp + 3)) & 0x0F
    return ((sign_bit | (exp << 4) | mant) ^ 0xFF) & 0xFF


def ulaw_decode(ulaw: int) -> int:
    u = (ulaw ^ 0xFF) & 0xFF
    is_neg = bool(u & 0x80)
    exp = (u >> 4) & 0x07
    mant = u & 0x0F
    mag = (((mant << 3) + ULAW_BIAS) << exp) - ULAW_BIAS
    return ((0x10000 - mag) & 0xFFFF) if is_neg else (mag & 0xFFFF)


def pcm16_abs(pcm16: int) -> int:
    s16 = pcm16 & 0xFFFF
    a = ((0x10000 - s16) & 0xFFFF) if (s16 & 0x8000) else s16
    return min(32767, a)


def rtp_peak_amplitude(payload: bytes) -> int:
    if not payload:
        return 0
    return max(pcm16_abs(ulaw_decode(b)) for b in payload)


def build_rtp_packet(seq: int, ts: int, ssrc: int, payload: bytes, pt: int = 0) -> bytes:
    return struct.pack(">BBHII", 0x80, pt & 0x7F, seq & 0xFFFF, ts & 0xFFFFFFFF, ssrc & 0xFFFFFFFF) + payload


def parse_rtp_packet(data: bytes) -> dict:
    if len(data) < 12:
        raise ValueError(f"Short RTP packet ({len(data)} B)")
    b0, b1, seq, ts, ssrc = struct.unpack_from(">BBHII", data, 0)
    ver = b0 >> 6
    if ver != 2:
        raise ValueError(f"Unsupported RTP version {ver}")
    cc = b0 & 0x0F
    pay_off = 12 + cc * 4
    if pay_off > len(data):
        raise ValueError("Truncated RTP CSRC list")
    return {
        "version": ver,
        "pt": b1 & 0x7F,
        "seq": seq,
        "ts": ts,
        "ssrc": ssrc,
        "payload": data[pay_off:],
    }


# ============================================================================
# RFC 3261 SIP + SDP Message Parsing & Building
# ============================================================================

def parse_sip_message(raw: bytes) -> dict:
    text = raw.decode("latin-1")
    if "\r\n\r\n" in text:
        head, body = text.split("\r\n\r\n", 1)
    elif "\n\n" in text:
        head, body = text.split("\n\n", 1)
    else:
        head, body = text, ""
    lines = [ln.rstrip("\r") for ln in head.split("\n") if ln.strip()]
    if not lines:
        raise ValueError("Empty SIP message")
    start = lines[0]
    headers = {}
    for ln in lines[1:]:
        if ":" in ln:
            k, v = ln.split(":", 1)
            headers[k.strip().lower()] = v.strip()
    is_resp = start.startswith("SIP/2.0 ")
    method = ""
    uri = ""
    status = 0
    if is_resp:
        parts = start.split(" ", 2)
        status = int(parts[1]) if len(parts) > 1 and parts[1].isdigit() else 0
    else:
        parts = start.split(" ")
        method = parts[0] if parts else ""
        uri = parts[1] if len(parts) > 1 else ""
    sdp_audio_port = 0
    sdp_ip = ""
    for sl in body.splitlines():
        sl = sl.strip()
        if sl.startswith("m=audio "):
            toks = sl.split()
            if len(toks) >= 2 and toks[1].isdigit():
                sdp_audio_port = int(toks[1])
        elif sl.startswith("c=IN IP4 "):
            sdp_ip = sl[9:].strip()
    return {
        "start": start,
        "is_response": is_resp,
        "method": method,
        "uri": uri,
        "status": status,
        "headers": headers,
        "body": body,
        "sdp_audio_port": sdp_audio_port,
        "sdp_ip": sdp_ip,
    }


def make_sdp_body(local_ip: str, rtp_port: int) -> bytes:
    sdp = (
        "v=0\r\n"
        f"o=- 0 0 IN IP4 {local_ip}\r\n"
        "s=-\r\n"
        f"c=IN IP4 {local_ip}\r\n"
        "t=0 0\r\n"
        f"m=audio {rtp_port} RTP/AVP 0\r\n"
        "a=rtpmap:0 PCMU/8000\r\n"
    )
    return sdp.encode("ascii")


def make_pcmu_sine_frame(freq_hz: float, sample_offset: int, samples: int = 160, amp: float = 12000.0) -> bytes:
    return bytes(
        ulaw_encode(int(amp * math.sin(2.0 * math.pi * freq_hz * (sample_offset + i) / 8000.0)))
        for i in range(samples)
    )


def make_sip_response(
    req: dict,
    status_code: int,
    reason: str,
    local_ip: str,
    sip_port: int,
    to_tag: str = "silo99",
    sdp_body: bytes = b"",
    extra_headers: list[str] | None = None,
    cseq_override: str | None = None,
) -> bytes:
    h = req["headers"]
    via = h.get("via", f"SIP/2.0/UDP {local_ip}:{sip_port}")
    frm = h.get("from", f"<sip:s@{local_ip}>")
    to = h.get("to", f"<sip:s@{local_ip}>")
    if ";tag=" not in to.lower() and status_code > 100:
        to = f"{to};tag={to_tag}"
    cid = h.get("call-id", "00000000")
    cseq = cseq_override or h.get("cseq", "1 INVITE")
    lines = [
        f"SIP/2.0 {status_code} {reason}",
        f"Via: {via}",
        f"From: {frm}",
        f"To: {to}",
        f"Call-ID: {cid}",
        f"CSeq: {cseq}",
    ]
    if status_code >= 200 and not cseq.upper().endswith("BYE") and not cseq.upper().endswith("CANCEL"):
        lines.append(f"Contact: <sip:s@{local_ip}:{sip_port}>")
    if extra_headers:
        lines.extend(extra_headers)
    if sdp_body:
        lines.append("Content-Type: application/sdp")
    lines.append(f"Content-Length: {len(sdp_body)}")
    return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii") + sdp_body


def compute_digest_auth(
    user: str,
    password: str,
    realm: str,
    nonce: str,
    method: str,
    uri: str,
    qop: str = "",
    nc: str = "00000001",
    cnonce: str = "",
    opaque: str = "",
) -> str:
    """RFC 2617 MD5 SIP Digest Authorization header value (supports RFC 2069 and qop=auth)."""
    ha1 = hashlib.md5(f"{user}:{realm}:{password}".encode("utf-8")).hexdigest()
    ha2 = hashlib.md5(f"{method.upper()}:{uri}".encode("utf-8")).hexdigest()
    qop_tokens = [t.strip().lower() for t in qop.split(",") if t.strip()]
    if "auth" in qop_tokens:
        cn = cnonce or secrets.token_hex(8)
        resp = hashlib.md5(f"{ha1}:{nonce}:{nc}:{cn}:auth:{ha2}".encode("utf-8")).hexdigest()
        hdr = (
            f'Digest username="{user}", realm="{realm}", nonce="{nonce}", '
            f'uri="{uri}", response="{resp}", algorithm=MD5, qop=auth, nc={nc}, cnonce="{cn}"'
        )
    else:
        resp = hashlib.md5(f"{ha1}:{nonce}:{ha2}".encode("utf-8")).hexdigest()
        hdr = (
            f'Digest username="{user}", realm="{realm}", nonce="{nonce}", '
            f'uri="{uri}", response="{resp}", algorithm=MD5'
        )
    if opaque:
        hdr += f', opaque="{opaque}"'
    return hdr


def parse_www_authenticate(header_val: str) -> dict:
    out = {}
    for k, v in re.findall(r'(\w+)="([^"]*)"', header_val):
        out[k.lower()] = v
    for k, v in re.findall(r'(\w+)=([^",\s]+)', header_val):
        out.setdefault(k.lower(), v)
    return out


def parse_via_nat_params(via_hdr: str) -> tuple[str, int]:
    """Extract RFC 3581 received=<ip> and rport=<port> from a Via header."""
    m_ip = re.search(r"(?:^|;)\s*received=([0-9.]+)", via_hdr, re.IGNORECASE)
    m_pt = re.search(r"(?:^|;)\s*rport=(\d+)", via_hdr, re.IGNORECASE)
    rec_ip = m_ip.group(1) if m_ip else ""
    rec_port = int(m_pt.group(1)) if m_pt else 0
    return rec_ip, rec_port


def extract_to_tag(to_hdr: str) -> str:
    """Extract ;tag=<val> from a SIP To/From header."""
    m = re.search(r";\s*tag=([^;\s>]+)", to_hdr, re.IGNORECASE)
    return m.group(1) if m else ""


def extract_contact_uri(contact_hdr: str) -> str:
    """Extract sip:/sips: URI from a SIP Contact header."""
    if not contact_hdr:
        return ""
    m = re.search(r"<([^>]+)>", contact_hdr)
    if m:
        return m.group(1).strip()
    m2 = re.search(r"(sips?:[^\s;>,]+)", contact_hdr, re.IGNORECASE)
    return m2.group(1).strip() if m2 else ""


def verify_digest_auth(
    header_val: str,
    expected_user: str,
    expected_password: str,
    expected_realm: str,
    valid_nonces: set[str],
    method: str,
    expected_opaque: str = "",
) -> tuple[bool, str]:
    """Verify RFC 2617 MD5 Digest Authorization/Proxy-Authorization header (constant-time)."""
    if not header_val or not header_val.strip().lower().startswith("digest "):
        return False, "missing_digest"
    params = parse_www_authenticate(header_val)
    user = params.get("username", "")
    realm = params.get("realm", "")
    nonce = params.get("nonce", "")
    uri = params.get("uri", "")
    got_resp = params.get("response", "").lower()
    if not (user and realm and nonce and uri and len(got_resp) == 32):
        return False, "missing_fields"
    if user != expected_user:
        return False, "bad_user"
    if realm != expected_realm:
        return False, "bad_realm"
    if nonce not in valid_nonces:
        return False, "bad_nonce"
    if expected_opaque and params.get("opaque", "") != expected_opaque:
        return False, "bad_opaque"
    alg = params.get("algorithm", "MD5").upper()
    if alg != "MD5":
        return False, "bad_alg"
    ha1 = hashlib.md5(f"{user}:{realm}:{expected_password}".encode("utf-8")).hexdigest()
    ha2 = hashlib.md5(f"{method.upper()}:{uri}".encode("utf-8")).hexdigest()
    qop = params.get("qop", "").strip().lower()
    if qop:
        if qop != "auth":
            return False, "bad_qop"
        nc = params.get("nc", "").strip()
        cnonce = params.get("cnonce", "").strip()
        if not nc or not cnonce:
            return False, "missing_qop_params"
        expected_resp = hashlib.md5(f"{ha1}:{nonce}:{nc}:{cnonce}:auth:{ha2}".encode("utf-8")).hexdigest()
    else:
        expected_resp = hashlib.md5(f"{ha1}:{nonce}:{ha2}".encode("utf-8")).hexdigest()
    if not hmac.compare_digest(got_resp, expected_resp):
        return False, "bad_response"
    return True, "ok"


# ============================================================================
# Live LAN/Wi-Fi 7 SIP + RTP Echo Server (Answers Pixel 9 Pro XL Calls!)
# ============================================================================

class SiloSipEchoServer:
    def __init__(
        self,
        bind_ip: str = "0.0.0.0",
        sip_port: int = 5060,
        rtp_port: int = 5062,
        ring_ms: int = 300,
        mode: str = "echo",
        tone_hz: float = 440.0,
        greeting_ms: int = 0,
        bridge_peer: tuple[str, int] | None = None,
        require_auth: bool = False,
        auth_user: str = "",
        auth_password: str = "",
        auth_realm: str = "silo.local",
        auth_code: int = 401,
        quiet: bool = False,
    ):
        if auth_code not in (401, 407):
            raise ValueError(f"auth_code must be 401 or 407, got {auth_code}")
        self.bind_ip = bind_ip
        self.sip_port = sip_port
        self.rtp_port = rtp_port
        self.ring_ms = max(0, ring_ms)
        self.mode = mode
        self.tone_hz = tone_hz
        self.greeting_ms = max(0, greeting_ms)
        self.bridge_peer = bridge_peer
        self.require_auth = bool(require_auth)
        self.auth_user = auth_user
        self.auth_password = auth_password
        self.auth_realm = auth_realm
        self.auth_code = auth_code
        self.quiet = quiet
        self._stop = threading.Event()
        self._lock = threading.Lock()
        self.sip_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sip_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sip_sock.bind((bind_ip, sip_port))
        self.sip_sock.settimeout(0.2)
        self.rtp_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.rtp_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.rtp_sock.bind((bind_ip, rtp_port))
        self.rtp_sock.settimeout(0.2)
        self.actual_sip_port = self.sip_sock.getsockname()[1]
        self.actual_rtp_port = self.rtp_sock.getsockname()[1]
        self.active_calls: dict[str, dict] = {}
        self.registrations: dict[str, dict] = {}
        self._nonces: set[str] = set()
        self._nonce_order: list[str] = []
        self.rtp_rx_count = 0
        self.rtp_tx_count = 0
        self.last_rtp_ts = 0.0
        self.jitter_ms = 0.0
        self._tx_seq = 1
        self._tx_ts = 160
        self._threads: list[threading.Thread] = []

    def _issue_nonce(self) -> str:
        nonce = secrets.token_hex(12)
        with self._lock:
            self._nonces.add(nonce)
            self._nonce_order.append(nonce)
            if len(self._nonce_order) > 128:
                old = self._nonce_order.pop(0)
                self._nonces.discard(old)
        return nonce

    def _check_or_challenge(self, msg: dict, addr: tuple[str, int], local_ip: str, method: str) -> bool:
        if not self.require_auth:
            return True
        auth_hdr_name = "proxy-authorization" if self.auth_code == 407 else "authorization"
        hdr_val = msg["headers"].get(auth_hdr_name, "")
        if not hdr_val:
            alt_name = "authorization" if self.auth_code == 407 else "proxy-authorization"
            hdr_val = msg["headers"].get(alt_name, "")
        with self._lock:
            nonces_snap = set(self._nonces)
        ok, reason = verify_digest_auth(
            hdr_val, self.auth_user, self.auth_password, self.auth_realm, nonces_snap, method
        )
        if ok:
            return True
        nonce = self._issue_nonce()
        ch_hdr = (
            f'Proxy-Authenticate: Digest realm="{self.auth_realm}", nonce="{nonce}", algorithm=MD5'
            if self.auth_code == 407
            else f'WWW-Authenticate: Digest realm="{self.auth_realm}", nonce="{nonce}", algorithm=MD5'
        )
        phrase = "Proxy Authentication Required" if self.auth_code == 407 else "Unauthorized"
        resp = make_sip_response(
            msg, self.auth_code, phrase, local_ip, self.actual_sip_port, extra_headers=[ch_hdr]
        )
        self._send_sip(resp, addr)
        self._log(f"[SIP] {self.auth_code} Digest challenge for {method} ({reason}) -> {addr[0]}:{addr[1]}")
        return False

    def _log(self, msg: str) -> None:
        if not self.quiet:
            print(msg, flush=True)

    def _local_ip_for(self, peer_ip: str) -> str:
        if self.bind_ip not in ("0.0.0.0", ""):
            return self.bind_ip
        try:
            s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            s.connect((peer_ip, 5060))
            ip = s.getsockname()[0]
            s.close()
            return ip
        except OSError:
            return "127.0.0.1"

    def _send_sip(self, pkt: bytes, addr: tuple[str, int]) -> None:
        try:
            self.sip_sock.sendto(pkt, addr)
        except OSError:
            pass

    def _send_rtp(self, pkt: bytes, addr: tuple[str, int]) -> bool:
        try:
            self.rtp_sock.sendto(pkt, addr)
            with self._lock:
                self.rtp_tx_count += 1
            return True
        except OSError:
            return False

    def _answer_call(self, cid: str) -> None:
        with self._lock:
            call = self.active_calls.get(cid)
            if call is None or call["state"] != "ringing" or self._stop.is_set():
                return
            call["state"] = "answered"
            call["timer"] = None
            inv_msg = call["invite_msg"]
            addr = call["peer_sip"]
            peer_rtp = call["peer_rtp"]
            local_ip = call["local_ip"]
        sdp = make_sdp_body(local_ip, self.actual_rtp_port)
        resp_200 = make_sip_response(inv_msg, 200, "OK", local_ip, self.actual_sip_port, sdp_body=sdp)
        self._send_sip(resp_200, addr)
        if not peer_rtp[0].startswith("127."):
            # Open host firewall stateful UDP pinhole for inbound peer RTP frames
            self._send_rtp(build_rtp_packet(0, 0, 0x5110EC40, bytes([0xFF]) * 160, pt=0), peer_rtp)
        self._log(f"[SIP] 200 OK sent ({len(resp_200)}B SIP, localRTP={local_ip}:{self.actual_rtp_port})")

    def _run_outbound_media(self, cid: str, send_greeting_only: bool) -> None:
        with self._lock:
            call = self.active_calls.get(cid)
            if call is None:
                return
            peer_rtp = call["peer_rtp"]
        start_t = time.monotonic()
        frame_idx = 0
        greet_frames = (self.greeting_ms + 19) // 20 if self.greeting_ms > 0 else 0
        while not self._stop.is_set():
            with self._lock:
                call = self.active_calls.get(cid)
                if call is None or call["state"] != "answered":
                    return
                peer_rtp = call["peer_rtp"]
                seq = self._tx_seq
                ts = self._tx_ts
                self._tx_seq = (seq + 1) & 0xFFFF
                self._tx_ts = (ts + 160) & 0xFFFFFFFF
            if send_greeting_only:
                if frame_idx >= greet_frames:
                    return
                freq = 440.0 if frame_idx < (greet_frames // 2) else 660.0
            else:
                freq = self.tone_hz
            pay = make_pcmu_sine_frame(freq, frame_idx * 160, 160, 12000.0)
            self._send_rtp(build_rtp_packet(seq, ts, 0x5110EC40, pay, pt=0), peer_rtp)
            with self._lock:
                call = self.active_calls.get(cid)
                if call is not None:
                    call["rtp_tx"] += 1
            frame_idx += 1
            target = start_t + frame_idx * 0.020
            rem = target - time.monotonic()
            if rem > 0 and self._stop.wait(rem):
                return

    def start(self) -> None:
        t1 = threading.Thread(target=self._sip_loop, daemon=True)
        t2 = threading.Thread(target=self._rtp_loop, daemon=True)
        t1.start()
        t2.start()
        self._threads = [t1, t2]

    def stop(self) -> None:
        self._stop.set()
        with self._lock:
            timers = [c["timer"] for c in self.active_calls.values() if c.get("timer") is not None]
            self.active_calls.clear()
        for tm in timers:
            tm.cancel()
        for t in self._threads:
            t.join(timeout=1.0)
        self.sip_sock.close()
        self.rtp_sock.close()

    def _sip_loop(self) -> None:
        while not self._stop.is_set():
            try:
                data, addr = self.sip_sock.recvfrom(4096)
            except socket.timeout:
                continue
            except OSError:
                break
            try:
                msg = parse_sip_message(data)
            except ValueError:
                continue
            if msg["is_response"]:
                continue
            method = msg["method"].upper()
            cid = msg["headers"].get("call-id", "unknown")
            local_ip = self._local_ip_for(addr[0])
            if method == "OPTIONS":
                self._send_sip(
                    make_sip_response(
                        msg, 200, "OK", local_ip, self.actual_sip_port,
                        extra_headers=["Allow: INVITE, ACK, CANCEL, BYE, OPTIONS, REGISTER"],
                    ),
                    addr,
                )
            elif method == "REGISTER":
                if not self._check_or_challenge(msg, addr, local_ip, "REGISTER"):
                    continue
                exp_s = msg["headers"].get("expires", "300").strip()
                expires = int(exp_s) if exp_s.isdigit() else 300
                contact = msg["headers"].get("contact", f"<sip:s@{addr[0]}:{addr[1]}>")
                aor = msg["headers"].get("to", f"<sip:s@{local_ip}>").split(";", 1)[0]
                with self._lock:
                    if expires == 0:
                        self.registrations.pop(aor, None)
                    else:
                        self.registrations[aor] = {
                            "contact": contact,
                            "addr": addr,
                            "expires": expires,
                            "updated": time.monotonic(),
                        }
                extra = [f"Expires: {expires}"]
                self._send_sip(
                    make_sip_response(msg, 200, "OK", local_ip, self.actual_sip_port, extra_headers=extra),
                    addr,
                )
                self._log(f"[SIP] REGISTER 200 OK aor={aor} expires={expires} from {addr[0]}:{addr[1]}")
            elif method == "INVITE":
                with self._lock:
                    existing = self.active_calls.get(cid)
                if existing is not None:
                    # Idempotent INVITE retransmission handling
                    if existing["state"] == "ringing":
                        self._send_sip(make_sip_response(msg, 180, "Ringing", local_ip, self.actual_sip_port), addr)
                    elif existing["state"] == "answered":
                        sdp = make_sdp_body(existing["local_ip"], self.actual_rtp_port)
                        self._send_sip(make_sip_response(existing["invite_msg"], 200, "OK", existing["local_ip"], self.actual_sip_port, sdp_body=sdp), addr)
                    continue
                if not self._check_or_challenge(msg, addr, local_ip, "INVITE"):
                    continue
                sdp_ip = msg["sdp_ip"]
                if not sdp_ip or sdp_ip == "0.0.0.0":
                    sdp_ip = addr[0]
                peer_rtp = (sdp_ip, msg["sdp_audio_port"] or 5062)
                with self._lock:
                    self.active_calls[cid] = {
                        "peer_sip": addr,
                        "peer_rtp": peer_rtp,
                        "local_ip": local_ip,
                        "invite_msg": msg,
                        "started": time.monotonic(),
                        "uri": msg["uri"],
                        "state": "ringing",
                        "acked": False,
                        "rtp_rx": 0,
                        "rtp_tx": 0,
                        "peak_max": 0,
                        "timer": None,
                        "media_started": False,
                    }
                self._log(f"[SIP] INVITE {msg['uri']} from {addr[0]}:{addr[1]} (Call-ID={cid}, peerRTP={peer_rtp[0]}:{peer_rtp[1]})")
                self._send_sip(make_sip_response(msg, 100, "Trying", local_ip, self.actual_sip_port), addr)
                self._send_sip(make_sip_response(msg, 180, "Ringing", local_ip, self.actual_sip_port), addr)
                if self.ring_ms <= 0:
                    self._answer_call(cid)
                else:
                    tm = threading.Timer(self.ring_ms / 1000.0, self._answer_call, args=(cid,))
                    tm.daemon = True
                    with self._lock:
                        if cid in self.active_calls:
                            self.active_calls[cid]["timer"] = tm
                    tm.start()
            elif method == "ACK":
                start_media = False
                send_greeting = False
                with self._lock:
                    call = self.active_calls.get(cid)
                    if call is not None and not call["acked"]:
                        call["acked"] = True
                        if not call["media_started"]:
                            call["media_started"] = True
                            if self.mode == "tone":
                                start_media = True
                            elif self.mode == "echo" and self.greeting_ms > 0:
                                start_media = True
                                send_greeting = True
                if start_media:
                    mt = threading.Thread(target=self._run_outbound_media, args=(cid, send_greeting), daemon=True)
                    mt.start()
                self._log(f"[SIP] ACK received (Call-ID={cid}) — RTP PCMU mode={self.mode} active!")
            elif method == "CANCEL":
                tm = None
                inv_msg = None
                with self._lock:
                    call = self.active_calls.get(cid)
                    if call is not None and call["state"] == "ringing":
                        tm = call.pop("timer", None)
                        inv_msg = call["invite_msg"]
                        self.active_calls.pop(cid, None)
                if tm is not None:
                    tm.cancel()
                self._send_sip(make_sip_response(msg, 200, "OK", local_ip, self.actual_sip_port), addr)
                if inv_msg is not None:
                    self._send_sip(make_sip_response(inv_msg, 487, "Request Terminated", local_ip, self.actual_sip_port), addr)
                self._log(f"[SIP] CANCEL -> 200 OK / 487 (Call-ID={cid})")
            elif method == "BYE":
                tm = None
                with self._lock:
                    call = self.active_calls.pop(cid, None)
                    if call is not None:
                        tm = call.get("timer")
                if tm is not None:
                    tm.cancel()
                dur = (time.monotonic() - call["started"]) if call else 0.0
                crx = call["rtp_rx"] if call else 0
                ctx = call["rtp_tx"] if call else 0
                cpeak = call["peak_max"] if call else 0
                self._send_sip(make_sip_response(msg, 200, "OK", local_ip, self.actual_sip_port), addr)
                self._log(
                    f"[SIP] BYE -> 200 OK (Call-ID={cid}, duration={dur:.2f}s, "
                    f"rtp_rx={crx}/{self.rtp_rx_count}, rtp_tx={ctx}/{self.rtp_tx_count}, peak={cpeak}, jitter={self.jitter_ms:.2f}ms)"
                )

    def _rtp_loop(self) -> None:
        while not self._stop.is_set():
            try:
                data, addr = self.rtp_sock.recvfrom(2048)
            except socket.timeout:
                continue
            except OSError:
                break
            try:
                pkt = parse_rtp_packet(data)
            except ValueError:
                continue
            now = time.monotonic()
            peak = rtp_peak_amplitude(pkt["payload"])
            with self._lock:
                if self.last_rtp_ts > 0:
                    delta_ms = abs(((now - self.last_rtp_ts) * 1000.0) - 20.0)
                    self.jitter_ms += (delta_ms - self.jitter_ms) / 16.0
                self.last_rtp_ts = now
                self.rtp_rx_count += 1
                rx_n = self.rtp_rx_count
                jit = self.jitter_ms
                is_from_bridge = (self.mode == "bridge" and self.bridge_peer is not None and addr == self.bridge_peer)
                target_call = None
                if not is_from_bridge:
                    for c in self.active_calls.values():
                        if addr == c["peer_rtp"] or c["peer_rtp"][0] == addr[0]:
                            target_call = c
                            break
                    if target_call is not None:
                        target_call["rtp_rx"] += 1
                        target_call["peer_rtp"] = addr  # Symmetric RTP (RFC 4961)
                        if peak > target_call["peak_max"]:
                            target_call["peak_max"] = peak
                bridge_target = None
                if self.mode == "bridge" and self.bridge_peer is not None:
                    if is_from_bridge:
                        if self.active_calls:
                            bridge_target = next(iter(self.active_calls.values()))["peer_rtp"]
                    else:
                        bridge_target = self.bridge_peer
            if self.mode == "echo":
                # Echo back with our gateway SSRC (keeps seq & ts aligned for Pixel VU meter + audio loopback!)
                echo_pkt = build_rtp_packet(pkt["seq"], pkt["ts"], 0x5110EC40, pkt["payload"], pt=pkt["pt"])
                if self._send_rtp(echo_pkt, addr) and target_call is not None:
                    with self._lock:
                        target_call["rtp_tx"] += 1
            elif self.mode == "bridge" and bridge_target is not None:
                if self._send_rtp(data, bridge_target) and target_call is not None:
                    with self._lock:
                        target_call["rtp_tx"] += 1
            if rx_n == 1 or (rx_n % 25) == 0:
                self._log(
                    f"[RTP] #{rx_n} from {addr[0]}:{addr[1]} seq={pkt['seq']} "
                    f"len={len(pkt['payload'])}B peak={peak} jitter={jit:.2f}ms"
                )


# ============================================================================
# Two-Leg RFC 3261/2617 PSTN SIP + RTP Trunk B2BUA Proxy
# (VoIP.ms / Telnyx / Callcentric / Twilio — Password From Env Only)
# ============================================================================

def _sip_host_port(host: str, port: int) -> str:
    return host if port == 5060 else f"{host}:{port}"


def _normalize_dial_number(raw_num: str, e164_prefix: str) -> str:
    cleaned = raw_num.strip()
    if not e164_prefix or not cleaned.isascii():
        return cleaned
    if len(cleaned) == 10 and cleaned.isdigit():
        return f"{e164_prefix}{cleaned}"
    if (
        e164_prefix.startswith("+")
        and len(cleaned) == 10 + len(e164_prefix) - 1
        and cleaned.isdigit()
        and cleaned.startswith(e164_prefix[1:])
    ):
        return f"+{cleaned}"
    return cleaned


class SiloSipTrunkB2BUA:
    """Two-leg SIP+RTP B2BUA bridging Pixel 9 Pro XL to an external PSTN SIP trunk."""

    def __init__(
        self,
        bind_ip: str = "0.0.0.0",
        local_sip_port: int = 5060,
        local_rtp_port: int = 5062,
        trunk_host: str = "",
        trunk_port: int = 5060,
        trunk_user: str = "",
        trunk_password: str = "",
        trunk_domain: str = "",
        caller_id: str = "",
        e164_prefix: str = "",
        register: bool = True,
        register_expires: int = 120,
        public_ip: str = "",
        quiet: bool = False,
    ):
        self.bind_ip = bind_ip
        self.local_sip_port = local_sip_port
        self.local_rtp_port = local_rtp_port
        self.trunk_host = trunk_host
        self.trunk_port = trunk_port
        self.trunk_user = trunk_user
        self.trunk_password = trunk_password
        self.trunk_domain = trunk_domain or trunk_host
        self.caller_id = caller_id or trunk_user
        self.e164_prefix = e164_prefix
        self.register = bool(register)
        self.register_expires = max(30, int(register_expires))
        self.public_ip = public_ip.strip()
        self.quiet = quiet

        self.trunk_ip = socket.gethostbyname(trunk_host)
        self.trunk_sig_addr = (self.trunk_ip, self.trunk_port)

        self.pixel_sip_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.pixel_sip_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.pixel_sip_sock.bind((bind_ip, local_sip_port))
        self.pixel_sip_sock.settimeout(0.2)

        self.pixel_rtp_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.pixel_rtp_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.pixel_rtp_sock.bind((bind_ip, local_rtp_port))
        self.pixel_rtp_sock.settimeout(0.2)

        self.trunk_sip_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.trunk_sip_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.trunk_sip_sock.bind(("0.0.0.0", 0))
        self.trunk_sip_sock.settimeout(0.2)

        self.trunk_rtp_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.trunk_rtp_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.trunk_rtp_sock.bind(("0.0.0.0", 0))
        self.trunk_rtp_sock.settimeout(0.2)

        self.actual_pixel_sip_port = self.pixel_sip_sock.getsockname()[1]
        self.actual_pixel_rtp_port = self.pixel_rtp_sock.getsockname()[1]
        self.actual_trunk_sip_port = self.trunk_sip_sock.getsockname()[1]
        self.actual_trunk_rtp_port = self.trunk_rtp_sock.getsockname()[1]

        self.ext_ip = self.public_ip or self._detect_outbound_ip(self.trunk_ip, self.trunk_port)
        self.ext_sip_port = self.actual_trunk_sip_port

        self._stop = threading.Event()
        self._reg_wake = threading.Event()
        self._lock = threading.Lock()
        self._threads: list[threading.Thread] = []

        self.calls: dict[str, dict] = {}           # trunk_call_id -> call dict
        self.pixel_to_trunk: dict[str, str] = {}   # pixel_call_id -> trunk_call_id
        self.rtp_p2t_total = 0
        self.rtp_t2p_total = 0

        self.registered = False
        self._reg_call_id = f"reg-{secrets.token_hex(6)}@{self.ext_ip}"
        self._reg_from_tag = secrets.token_hex(4)
        self._reg_cseq = 0
        self._reg_auth_retried = False
        self._reg_next_due = 0.0

    def _log(self, msg: str) -> None:
        if not self.quiet:
            print(msg, flush=True)

    @staticmethod
    def _detect_outbound_ip(peer_ip: str, peer_port: int) -> str:
        if peer_ip.startswith("127."):
            return "127.0.0.1"
        try:
            s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            s.connect((peer_ip, peer_port))
            ip = s.getsockname()[0]
            s.close()
            return ip
        except OSError:
            return "127.0.0.1"

    def _pixel_local_ip_for(self, peer_ip: str) -> str:
        if self.bind_ip not in ("0.0.0.0", ""):
            return self.bind_ip
        return self._detect_outbound_ip(peer_ip, 5060)

    def _send_pixel_sip(self, pkt: bytes, addr: tuple[str, int]) -> None:
        try:
            self.pixel_sip_sock.sendto(pkt, addr)
        except OSError:
            pass

    def _send_trunk_sip(self, pkt: bytes, addr: tuple[str, int] | None = None) -> None:
        try:
            self.trunk_sip_sock.sendto(pkt, addr or self.trunk_sig_addr)
        except OSError:
            pass

    def _send_pixel_rtp(self, pkt: bytes, addr: tuple[str, int]) -> None:
        try:
            self.pixel_rtp_sock.sendto(pkt, addr)
        except OSError:
            pass

    def _send_trunk_rtp(self, pkt: bytes, addr: tuple[str, int]) -> None:
        try:
            self.trunk_rtp_sock.sendto(pkt, addr)
        except OSError:
            pass

    def _send_rtp_pinhole(self, sock: socket.socket, addr: tuple[str, int]) -> None:
        if addr[0].startswith("127."):
            return
        try:
            sock.sendto(build_rtp_packet(0, 0, 0x5110B2B0, bytes([0xFF]) * 160, pt=0), addr)
        except OSError:
            pass

    def _build_register_msg(self, auth_hdr_line: str = "") -> bytes:
        with self._lock:
            self._reg_cseq += 1
            cseq = self._reg_cseq
            cid = self._reg_call_id
            ftag = self._reg_from_tag
            ext_ip = self.ext_ip
            ext_port = self.ext_sip_port
        branch = f"z9hG4bKreg{secrets.token_hex(6)}"
        dom_hp = _sip_host_port(self.trunk_domain, self.trunk_port)
        lines = [
            f"REGISTER sip:{dom_hp} SIP/2.0",
            f"Via: SIP/2.0/UDP {ext_ip}:{ext_port};branch={branch};rport",
            f"From: <sip:{self.trunk_user}@{dom_hp}>;tag={ftag}",
            f"To: <sip:{self.trunk_user}@{dom_hp}>",
            f"Call-ID: {cid}",
            f"CSeq: {cseq} REGISTER",
            f"Contact: <sip:{self.trunk_user}@{ext_ip}:{ext_port}>",
            f"Expires: {self.register_expires}",
            "Max-Forwards: 70",
        ]
        if auth_hdr_line:
            lines.append(auth_hdr_line)
        lines.append("Content-Length: 0")
        return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii")

    def _build_trunk_invite(self, call: dict, auth_hdr_line: str = "") -> bytes:
        dom_hp = _sip_host_port(self.trunk_domain, self.trunk_port)
        uri = call["trunk_uri"]
        ext_ip = self.ext_ip
        ext_port = self.ext_sip_port
        call["trunk_via_ip"] = ext_ip
        call["trunk_via_port"] = ext_port
        sdp = make_sdp_body(ext_ip, self.actual_trunk_rtp_port)
        lines = [
            f"INVITE {uri} SIP/2.0",
            f"Via: SIP/2.0/UDP {ext_ip}:{ext_port};branch={call['trunk_branch']};rport",
            f"From: <sip:{self.caller_id}@{dom_hp}>;tag={call['trunk_from_tag']}",
            f"To: <sip:{call['trunk_num']}@{dom_hp}>",
            f"Call-ID: {call['trunk_call_id']}",
            f"CSeq: {call['trunk_cseq']} INVITE",
            f"Contact: <sip:{self.trunk_user}@{ext_ip}:{ext_port}>",
            "Max-Forwards: 70",
        ]
        if auth_hdr_line:
            lines.append(auth_hdr_line)
        lines.append("Content-Type: application/sdp")
        lines.append(f"Content-Length: {len(sdp)}")
        return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii") + sdp

    def _build_trunk_ack(
        self,
        call: dict,
        branch: str,
        req_uri: str,
        to_tag: str,
        cseq: int | None = None,
        via_ip: str = "",
        via_port: int = 0,
    ) -> bytes:
        dom_hp = _sip_host_port(self.trunk_domain, self.trunk_port)
        to_hdr = f"<sip:{call['trunk_num']}@{dom_hp}>"
        if to_tag:
            to_hdr += f";tag={to_tag}"
        use_cseq = call["trunk_cseq"] if cseq is None else cseq
        use_ip = via_ip or self.ext_ip
        use_port = via_port or self.ext_sip_port
        lines = [
            f"ACK {req_uri} SIP/2.0",
            f"Via: SIP/2.0/UDP {use_ip}:{use_port};branch={branch};rport",
            f"From: <sip:{self.caller_id}@{dom_hp}>;tag={call['trunk_from_tag']}",
            f"To: {to_hdr}",
            f"Call-ID: {call['trunk_call_id']}",
            f"CSeq: {use_cseq} ACK",
            "Max-Forwards: 70",
            "Content-Length: 0",
        ]
        return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii")

    def _build_trunk_cancel(self, call: dict) -> bytes:
        dom_hp = _sip_host_port(self.trunk_domain, self.trunk_port)
        use_ip = call.get("trunk_via_ip") or self.ext_ip
        use_port = call.get("trunk_via_port") or self.ext_sip_port
        lines = [
            f"CANCEL {call['trunk_uri']} SIP/2.0",
            f"Via: SIP/2.0/UDP {use_ip}:{use_port};branch={call['trunk_branch']};rport",
            f"From: <sip:{self.caller_id}@{dom_hp}>;tag={call['trunk_from_tag']}",
            f"To: <sip:{call['trunk_num']}@{dom_hp}>",
            f"Call-ID: {call['trunk_call_id']}",
            f"CSeq: {call['trunk_cseq']} CANCEL",
            "Max-Forwards: 70",
            "Content-Length: 0",
        ]
        return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii")

    def _build_trunk_bye(self, call: dict) -> bytes:
        dom_hp = _sip_host_port(self.trunk_domain, self.trunk_port)
        req_uri = call["trunk_remote_contact"] or call["trunk_uri"]
        to_hdr = f"<sip:{call['trunk_num']}@{dom_hp}>"
        if call["trunk_to_tag"]:
            to_hdr += f";tag={call['trunk_to_tag']}"
        cseq = call["trunk_cseq"] + 1
        call["trunk_cseq"] = cseq
        branch = f"z9hG4bKbye{secrets.token_hex(6)}"
        lines = [
            f"BYE {req_uri} SIP/2.0",
            f"Via: SIP/2.0/UDP {self.ext_ip}:{self.ext_sip_port};branch={branch};rport",
            f"From: <sip:{self.caller_id}@{dom_hp}>;tag={call['trunk_from_tag']}",
            f"To: {to_hdr}",
            f"Call-ID: {call['trunk_call_id']}",
            f"CSeq: {cseq} BYE",
            "Max-Forwards: 70",
            "Content-Length: 0",
        ]
        return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii")

    def _build_pixel_bye(self, call: dict) -> bytes:
        local_ip = call["pixel_local_ip"]
        to_hdr = call["pixel_to_hdr"]
        if ";tag=" not in to_hdr.lower():
            to_hdr = f"{to_hdr};tag={call['pixel_to_tag']}"
        branch = f"z9hG4bKpby{secrets.token_hex(4)}"
        lines = [
            f"BYE {call['pixel_uri']} SIP/2.0",
            f"Via: SIP/2.0/UDP {local_ip}:{self.actual_pixel_sip_port};branch={branch}",
            f"From: {to_hdr}",
            f"To: {call['pixel_from_hdr']}",
            f"Call-ID: {call['pixel_call_id']}",
            f"CSeq: {call['pixel_bye_cseq']} BYE",
            "Content-Length: 0",
        ]
        return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii")

    def _learn_nat_from_via(self, via_hdr: str) -> None:
        if self.public_ip:
            return
        rec_ip, rec_port = parse_via_nat_params(via_hdr)
        with self._lock:
            if rec_ip:
                self.ext_ip = rec_ip
            if rec_port > 0:
                self.ext_sip_port = rec_port

    def _register_loop(self) -> None:
        while not self._stop.is_set():
            now = time.monotonic()
            with self._lock:
                due = self._reg_next_due
            if now >= due:
                with self._lock:
                    self._reg_auth_retried = False
                    self._reg_next_due = now + 15.0
                self._send_trunk_sip(self._build_register_msg())
            self._reg_wake.wait(timeout=0.5)
            self._reg_wake.clear()

    def _pixel_sip_loop(self) -> None:
        while not self._stop.is_set():
            try:
                data, addr = self.pixel_sip_sock.recvfrom(4096)
            except socket.timeout:
                continue
            except OSError:
                break
            try:
                msg = parse_sip_message(data)
            except ValueError:
                continue
            if msg["is_response"]:
                continue
            method = msg["method"].upper()
            pixel_cid = msg["headers"].get("call-id", "unknown")
            local_ip = self._pixel_local_ip_for(addr[0])
            if method == "OPTIONS":
                self._send_pixel_sip(
                    make_sip_response(
                        msg, 200, "OK", local_ip, self.actual_pixel_sip_port,
                        extra_headers=["Allow: INVITE, ACK, CANCEL, BYE, OPTIONS"],
                    ),
                    addr,
                )
            elif method == "INVITE":
                with self._lock:
                    tcid = self.pixel_to_trunk.get(pixel_cid)
                    existing = self.calls.get(tcid) if tcid else None
                if existing is not None:
                    st = existing["trunk_state"]
                    if st == "ringing":
                        self._send_pixel_sip(
                            make_sip_response(msg, 180, "Ringing", local_ip, self.actual_pixel_sip_port, to_tag=existing["pixel_to_tag"]),
                            addr,
                        )
                    elif st == "answered":
                        psdp = make_sdp_body(existing["pixel_local_ip"], self.actual_pixel_rtp_port)
                        self._send_pixel_sip(
                            make_sip_response(existing["pixel_invite_msg"], 200, "OK", existing["pixel_local_ip"], self.actual_pixel_sip_port, to_tag=existing["pixel_to_tag"], sdp_body=psdp),
                            addr,
                        )
                    else:
                        self._send_pixel_sip(
                            make_sip_response(msg, 100, "Trying", local_ip, self.actual_pixel_sip_port, to_tag=existing["pixel_to_tag"]),
                            addr,
                        )
                    continue
                m_num = re.match(r"sips?:([^@;]+)@", msg["uri"], re.IGNORECASE)
                raw_num = m_num.group(1) if m_num else "100"
                dial_num = _normalize_dial_number(raw_num, self.e164_prefix)
                dom_hp = _sip_host_port(self.trunk_domain, self.trunk_port)
                trunk_uri = f"sip:{dial_num}@{dom_hp}"
                trunk_cid = f"silo-{secrets.token_hex(8)}@{self.ext_ip}"
                sdp_ip = msg["sdp_ip"]
                if not sdp_ip or sdp_ip == "0.0.0.0":
                    sdp_ip = addr[0]
                pixel_rtp_addr = (sdp_ip, msg["sdp_audio_port"] or 5062)
                cseq_m = re.match(r"(\d+)", msg["headers"].get("cseq", "1"))
                p_cseq = int(cseq_m.group(1)) if cseq_m else 1
                call = {
                    "pixel_sip_addr": addr,
                    "pixel_rtp_addr": pixel_rtp_addr,
                    "pixel_local_ip": local_ip,
                    "pixel_invite_msg": msg,
                    "pixel_call_id": pixel_cid,
                    "pixel_to_tag": f"b2b{secrets.token_hex(2)}",
                    "pixel_acked": False,
                    "pixel_from_hdr": msg["headers"].get("from", f"<sip:s@{addr[0]}>"),
                    "pixel_to_hdr": msg["headers"].get("to", f"<sip:{raw_num}@{local_ip}>"),
                    "pixel_uri": msg["uri"],
                    "pixel_bye_cseq": p_cseq + 1,
                    "trunk_call_id": trunk_cid,
                    "trunk_uri": trunk_uri,
                    "trunk_num": dial_num,
                    "trunk_from_tag": secrets.token_hex(4),
                    "trunk_to_tag": "",
                    "trunk_remote_contact": "",
                    "trunk_cseq": 1,
                    "trunk_branch": f"z9hG4bKinv{secrets.token_hex(6)}",
                    "trunk_auth_retried": False,
                    "trunk_rtp_addr": None,
                    "trunk_state": "dialing",
                    "rtp_p2t": 0,
                    "rtp_t2p": 0,
                    "started": time.monotonic(),
                }
                with self._lock:
                    self.calls[trunk_cid] = call
                    self.pixel_to_trunk[pixel_cid] = trunk_cid
                self._send_pixel_sip(
                    make_sip_response(msg, 100, "Trying", local_ip, self.actual_pixel_sip_port, to_tag=call["pixel_to_tag"]),
                    addr,
                )
                inv = self._build_trunk_invite(call)
                self._send_trunk_sip(inv)
                self._log(f"[TRUNK] Pixel -> {dom_hp}: INVITE {dial_num} (tcid={trunk_cid})")
            elif method == "ACK":
                with self._lock:
                    tcid = self.pixel_to_trunk.get(pixel_cid)
                    call = self.calls.get(tcid) if tcid else None
                    if call is not None:
                        call["pixel_acked"] = True
            elif method in ("BYE", "CANCEL"):
                with self._lock:
                    tcid = self.pixel_to_trunk.pop(pixel_cid, None)
                    call = self.calls.pop(tcid, None) if tcid else None
                self._send_pixel_sip(
                    make_sip_response(msg, 200, "OK", local_ip, self.actual_pixel_sip_port, to_tag=call["pixel_to_tag"] if call else "b2b0"),
                    addr,
                )
                if call is not None:
                    sig_dst = call.get("trunk_sig_addr") or self.trunk_sig_addr
                    if call["trunk_state"] in ("dialing", "ringing"):
                        self._send_trunk_sip(self._build_trunk_cancel(call), sig_dst)
                        self._log(f"[TRUNK] Pixel {method} while {call['trunk_state']} -> sent CANCEL (tcid={call['trunk_call_id']})")
                    else:
                        self._send_trunk_sip(self._build_trunk_bye(call), sig_dst)
                        dur = time.monotonic() - call["started"]
                        self._log(
                            f"[TRUNK] Pixel {method} -> sent BYE (tcid={call['trunk_call_id']}, "
                            f"dur={dur:.2f}s, p2t={call['rtp_p2t']}, t2p={call['rtp_t2p']})"
                        )

    def _trunk_sip_loop(self) -> None:
        while not self._stop.is_set():
            try:
                data, addr = self.trunk_sip_sock.recvfrom(4096)
            except socket.timeout:
                continue
            except OSError:
                break
            try:
                msg = parse_sip_message(data)
            except ValueError:
                continue
            cid = msg["headers"].get("call-id", "")
            if not msg["is_response"]:
                method = msg["method"].upper()
                if method == "OPTIONS":
                    self._send_trunk_sip(
                        make_sip_response(
                            msg, 200, "OK", self.ext_ip, self.ext_sip_port,
                            extra_headers=["Allow: INVITE, ACK, CANCEL, BYE, OPTIONS"],
                        ),
                        addr,
                    )
                elif method == "BYE":
                    with self._lock:
                        call = self.calls.pop(cid, None)
                        if call is not None:
                            self.pixel_to_trunk.pop(call["pixel_call_id"], None)
                    self._send_trunk_sip(
                        make_sip_response(msg, 200, "OK", self.ext_ip, self.ext_sip_port),
                        addr,
                    )
                    if call is not None:
                        self._send_pixel_sip(self._build_pixel_bye(call), call["pixel_sip_addr"])
                        dur = time.monotonic() - call["started"]
                        self._log(
                            f"[TRUNK] Remote BYE -> Pixel BYE (tcid={cid}, dur={dur:.2f}s, "
                            f"p2t={call['rtp_p2t']}, t2p={call['rtp_t2p']})"
                        )
                continue

            status = msg["status"]
            via_hdr = msg["headers"].get("via", "")
            if via_hdr:
                self._learn_nat_from_via(via_hdr)

            # Handle REGISTER responses
            if cid == self._reg_call_id:
                if status == 200:
                    exp_s = msg["headers"].get("expires", "").strip()
                    if not exp_s.isdigit():
                        cm = re.search(r"expires=(\d+)", msg["headers"].get("contact", ""), re.IGNORECASE)
                        exp_s = cm.group(1) if cm else str(self.register_expires)
                    exp = max(30, int(exp_s))
                    with self._lock:
                        self.registered = True
                        self._reg_auth_retried = False
                        self._reg_next_due = time.monotonic() + max(30, exp // 2)
                    self._log(f"[TRUNK] REGISTER 200 OK (expires={exp}s, ext={self.ext_ip}:{self.ext_sip_port})")
                elif status in (401, 407):
                    with self._lock:
                        retried = self._reg_auth_retried
                        self._reg_auth_retried = True
                    if not retried:
                        ch_hdr = msg["headers"].get("proxy-authenticate" if status == 407 else "www-authenticate", "")
                        if not ch_hdr:
                            ch_hdr = msg["headers"].get("www-authenticate" if status == 407 else "proxy-authenticate", "")
                        ch = parse_www_authenticate(ch_hdr)
                        if "realm" in ch and "nonce" in ch:
                            dom_hp = _sip_host_port(self.trunk_domain, self.trunk_port)
                            auth_val = compute_digest_auth(
                                self.trunk_user,
                                self.trunk_password,
                                ch["realm"],
                                ch["nonce"],
                                "REGISTER",
                                f"sip:{dom_hp}",
                                qop=ch.get("qop", ""),
                                nc="00000001",
                                opaque=ch.get("opaque", ""),
                            )
                            hdr_name = "Proxy-Authorization" if status == 407 else "Authorization"
                            self._send_trunk_sip(self._build_register_msg(f"{hdr_name}: {auth_val}"))
                            self._log(f"[TRUNK] REGISTER {status} Digest challenge answered")
                        else:
                            with self._lock:
                                self.registered = False
                                self._reg_next_due = time.monotonic() + 15.0
                    else:
                        with self._lock:
                            self.registered = False
                            self._reg_next_due = time.monotonic() + 15.0
                        self._log(f"[TRUNK] REGISTER rejected after auth retry (status={status})")
                elif status >= 400:
                    with self._lock:
                        self.registered = False
                        self._reg_next_due = time.monotonic() + 15.0
                    self._log(f"[TRUNK] REGISTER failed status={status}")
                continue

            # Handle INVITE/dialog responses
            with self._lock:
                call = self.calls.get(cid)
            if call is None:
                continue
            call["trunk_sig_addr"] = addr
            cseq_hdr = msg["headers"].get("cseq", "")
            cseq_m = re.match(r"(\d+)", cseq_hdr)
            resp_cseq = int(cseq_m.group(1)) if cseq_m else 0
            to_tag = extract_to_tag(msg["headers"].get("to", ""))
            contact_uri = extract_contact_uri(msg["headers"].get("contact", ""))

            # Ignore/re-ACK stale retransmissions from an earlier INVITE transaction (RFC 3261 §17.1.1.3)
            if resp_cseq > 0 and resp_cseq < call["trunk_cseq"]:
                if status >= 300:
                    prev_branch = call.get("prev_inv_branch", call["trunk_branch"])
                    prev_via_ip = call.get("prev_inv_via_ip", "")
                    prev_via_port = call.get("prev_inv_via_port", 0)
                    ack_stale = self._build_trunk_ack(
                        call, prev_branch, call["trunk_uri"], to_tag,
                        cseq=resp_cseq, via_ip=prev_via_ip, via_port=prev_via_port,
                    )
                    self._send_trunk_sip(ack_stale, addr)
                    self._log(
                        f"[TRUNK] Stale {status} retransmit for CSeq {resp_cseq} "
                        f"(active CSeq {call['trunk_cseq']}) -> re-ACKed"
                    )
                continue

            if status in (401, 407):
                # RFC 3261 §17.1.1.3: copy exact INVITE Via sent-by, branch, and CSeq on non-2xx ACK
                ack_4xx = self._build_trunk_ack(
                    call,
                    call["trunk_branch"],
                    call["trunk_uri"],
                    to_tag,
                    cseq=resp_cseq or call["trunk_cseq"],
                    via_ip=call.get("trunk_via_ip", ""),
                    via_port=call.get("trunk_via_port", 0),
                )
                self._send_trunk_sip(ack_4xx, addr)
                ch_hdr = msg["headers"].get("proxy-authenticate" if status == 407 else "www-authenticate", "")
                if not ch_hdr:
                    ch_hdr = msg["headers"].get("www-authenticate" if status == 407 else "proxy-authenticate", "")
                ch = parse_www_authenticate(ch_hdr)
                ch_meta = f"cseq={resp_cseq} realm={ch.get('realm', '')} qop={ch.get('qop', '')} alg={ch.get('algorithm', 'MD5')}"
                with self._lock:
                    retried = call["trunk_auth_retried"]
                    if not retried:
                        call["trunk_auth_retried"] = True
                if not retried:
                    if "realm" in ch and "nonce" in ch:
                        auth_val = compute_digest_auth(
                            self.trunk_user,
                            self.trunk_password,
                            ch["realm"],
                            ch["nonce"],
                            "INVITE",
                            call["trunk_uri"],
                            qop=ch.get("qop", ""),
                            nc="00000001",
                            opaque=ch.get("opaque", ""),
                        )
                        hdr_name = "Proxy-Authorization" if status == 407 else "Authorization"
                        with self._lock:
                            call["prev_inv_cseq"] = call["trunk_cseq"]
                            call["prev_inv_branch"] = call["trunk_branch"]
                            call["prev_inv_via_ip"] = call.get("trunk_via_ip", "")
                            call["prev_inv_via_port"] = call.get("trunk_via_port", 0)
                            call["trunk_cseq"] += 1
                            call["trunk_branch"] = f"z9hG4bKinv{secrets.token_hex(6)}"
                        self._send_trunk_sip(self._build_trunk_invite(call, f"{hdr_name}: {auth_val}"), addr)
                        self._log(f"[TRUNK] INVITE {status} Digest challenge answered for {call['trunk_num']} ({ch_meta})")
                        continue
                # Auth failed after retry: propagate reject to Pixel and drop call
                with self._lock:
                    self.calls.pop(cid, None)
                    self.pixel_to_trunk.pop(call["pixel_call_id"], None)
                self._send_pixel_sip(
                    make_sip_response(
                        call["pixel_invite_msg"], status, "Auth Failed",
                        call["pixel_local_ip"], self.actual_pixel_sip_port, to_tag=call["pixel_to_tag"],
                    ),
                    call["pixel_sip_addr"],
                )
                self._log(f"[TRUNK] INVITE auth failed status={status} ({ch_meta}, tcid={cid})")
            elif status in (180, 183):
                with self._lock:
                    call["trunk_state"] = "ringing"
                    if to_tag:
                        call["trunk_to_tag"] = to_tag
                    if msg["sdp_audio_port"] > 0:
                        mip = msg["sdp_ip"] or self.trunk_ip
                        call["trunk_rtp_addr"] = (mip, msg["sdp_audio_port"])
                        em_addr = call["trunk_rtp_addr"]
                    else:
                        em_addr = None
                if em_addr is not None:
                    self._send_rtp_pinhole(self.trunk_rtp_sock, em_addr)
                self._send_pixel_sip(
                    make_sip_response(
                        call["pixel_invite_msg"], 180, "Ringing",
                        call["pixel_local_ip"], self.actual_pixel_sip_port, to_tag=call["pixel_to_tag"],
                    ),
                    call["pixel_sip_addr"],
                )
                self._log(f"[TRUNK] {status} -> Pixel 180 Ringing (tcid={cid})")
            elif status == 200:
                if "BYE" in msg["headers"].get("cseq", "").upper() or "CANCEL" in msg["headers"].get("cseq", "").upper():
                    continue
                with self._lock:
                    was_answered = call["trunk_state"] == "answered"
                    call["trunk_state"] = "answered"
                    if to_tag:
                        call["trunk_to_tag"] = to_tag
                    if contact_uri:
                        call["trunk_remote_contact"] = contact_uri
                    if msg["sdp_audio_port"] > 0:
                        mip = msg["sdp_ip"] or self.trunk_ip
                        call["trunk_rtp_addr"] = (mip, msg["sdp_audio_port"])
                    trtp = call["trunk_rtp_addr"]
                    prtp = call["pixel_rtp_addr"]
                    ack_uri = call["trunk_remote_contact"] or call["trunk_uri"]
                    ack_to_tag = call["trunk_to_tag"]
                ack_branch = f"z9hG4bKack{secrets.token_hex(6)}"
                self._send_trunk_sip(
                    self._build_trunk_ack(call, ack_branch, ack_uri, ack_to_tag, cseq=resp_cseq or call["trunk_cseq"]),
                    addr,
                )
                if not was_answered:
                    if trtp is not None:
                        self._send_rtp_pinhole(self.trunk_rtp_sock, trtp)
                    if prtp is not None:
                        self._send_rtp_pinhole(self.pixel_rtp_sock, prtp)
                psdp = make_sdp_body(call["pixel_local_ip"], self.actual_pixel_rtp_port)
                self._send_pixel_sip(
                    make_sip_response(
                        call["pixel_invite_msg"], 200, "OK",
                        call["pixel_local_ip"], self.actual_pixel_sip_port,
                        to_tag=call["pixel_to_tag"], sdp_body=psdp,
                    ),
                    call["pixel_sip_addr"],
                )
                if not was_answered:
                    self._log(f"[TRUNK] 200 OK -> ACK sent, Pixel 200 OK (trunkRTP={trtp}, tcid={cid})")
            elif status >= 400:
                ack_4xx = self._build_trunk_ack(
                    call,
                    call["trunk_branch"],
                    call["trunk_uri"],
                    to_tag,
                    cseq=resp_cseq or call["trunk_cseq"],
                    via_ip=call.get("trunk_via_ip", ""),
                    via_port=call.get("trunk_via_port", 0),
                )
                self._send_trunk_sip(ack_4xx, addr)
                with self._lock:
                    self.calls.pop(cid, None)
                    self.pixel_to_trunk.pop(call["pixel_call_id"], None)
                self._send_pixel_sip(
                    make_sip_response(
                        call["pixel_invite_msg"], status, "Rejected",
                        call["pixel_local_ip"], self.actual_pixel_sip_port, to_tag=call["pixel_to_tag"],
                    ),
                    call["pixel_sip_addr"],
                )
                self._log(f"[TRUNK] Reject {status} -> ACK trunk & forward to Pixel (tcid={cid})")

    def _pixel_rtp_loop(self) -> None:
        while not self._stop.is_set():
            try:
                data, addr = self.pixel_rtp_sock.recvfrom(2048)
            except socket.timeout:
                continue
            except OSError:
                break
            dst = None
            with self._lock:
                for call in self.calls.values():
                    if call["trunk_state"] in ("ringing", "answered"):
                        call["pixel_rtp_addr"] = addr
                        if call["trunk_rtp_addr"] is not None:
                            dst = call["trunk_rtp_addr"]
                            call["rtp_p2t"] += 1
                            self.rtp_p2t_total += 1
                        break
            if dst is not None:
                self._send_trunk_rtp(data, dst)

    def _trunk_rtp_loop(self) -> None:
        while not self._stop.is_set():
            try:
                data, addr = self.trunk_rtp_sock.recvfrom(2048)
            except socket.timeout:
                continue
            except OSError:
                break
            dst = None
            with self._lock:
                for call in self.calls.values():
                    if call["trunk_state"] in ("ringing", "answered"):
                        call["trunk_rtp_addr"] = addr
                        if call["pixel_rtp_addr"] is not None:
                            dst = call["pixel_rtp_addr"]
                            call["rtp_t2p"] += 1
                            self.rtp_t2p_total += 1
                        break
            if dst is not None:
                self._send_pixel_rtp(data, dst)

    def start(self) -> None:
        targets = [
            self._pixel_sip_loop,
            self._trunk_sip_loop,
            self._pixel_rtp_loop,
            self._trunk_rtp_loop,
        ]
        if self.register:
            targets.append(self._register_loop)
        self._threads = [threading.Thread(target=fn, daemon=True) for fn in targets]
        for t in self._threads:
            t.start()

    def stop(self) -> None:
        self._stop.set()
        self._reg_wake.set()
        for t in self._threads:
            t.join(timeout=1.0)
        for sock in (self.pixel_sip_sock, self.pixel_rtp_sock, self.trunk_sip_sock, self.trunk_rtp_sock):
            try:
                sock.close()
            except OSError:
                pass


def run_trunk_proxy(
    bind_ip: str,
    local_port: int,
    trunk_host: str,
    trunk_port: int,
    trunk_user: str,
    local_rtp_port: int = 5062,
    trunk_domain: str = "",
    caller_id: str = "",
    e164_prefix: str = "",
    register: bool = True,
    register_expires: int = 120,
    public_ip: str = "",
) -> int:
    password = os.environ.get("SIP_PASSWORD", "")
    if not password:
        print("ERROR: Set SIP_PASSWORD in environment (never hardcode credentials!).", file=sys.stderr)
        return 1
    b2b = SiloSipTrunkB2BUA(
        bind_ip=bind_ip,
        local_sip_port=local_port,
        local_rtp_port=local_rtp_port,
        trunk_host=trunk_host,
        trunk_port=trunk_port,
        trunk_user=trunk_user,
        trunk_password=password,
        trunk_domain=trunk_domain,
        caller_id=caller_id,
        e164_prefix=e164_prefix,
        register=register,
        register_expires=register_expires,
        public_ip=public_ip,
    )
    b2b.start()
    print(
        f"[TRUNK] Silo B2BUA live on SIP {bind_ip}:{b2b.actual_pixel_sip_port}, "
        f"RTP {bind_ip}:{b2b.actual_pixel_rtp_port} -> {trunk_host}:{trunk_port} "
        f"(domain={b2b.trunk_domain}, user={trunk_user}, register={'on' if register else 'off'}) (Ctrl-C to stop)",
        flush=True,
    )
    try:
        while True:
            time.sleep(0.5)
    except KeyboardInterrupt:
        print("\n[TRUNK] Shutting down.")
    finally:
        b2b.stop()
    return 0


# ============================================================================
# Self-Test (Full Loopback INVITE -> 100/180/200 -> ACK -> 10 RTP -> BYE -> 200)
# ============================================================================

def run_self_test() -> int:
    tests = []

    # 1. G.711 u-law codec accuracy & symmetry
    assert ulaw_encode(0) == 0xFF and ulaw_decode(0xFF) == 0
    for amp in (256, 1024, 4096, 8192, 16384):
        up = ulaw_encode(amp)
        un = ulaw_encode((-amp) & 0xFFFF)
        assert (up ^ un) == 0x80
        dp = ulaw_decode(up)
        dn = ulaw_decode(un)
        assert pcm16_abs(dp) == pcm16_abs(dn)
        assert abs(dp - amp) <= max(32, amp // 16)
    tests.append("ITU-T G.711 u-law encode/decode symmetry & accuracy")

    # 2. RFC 1321 MD5 + RFC 2617 Section 3.5 Digest vector + verify_digest_auth negative tests
    assert hashlib.md5(b"").hexdigest() == "d41d8cd98f00b204e9800998ecf8427e"
    assert hashlib.md5(b"abc").hexdigest() == "900150983cd24fb0d6963f7d28e17f72"
    r_ha1 = hashlib.md5(b"Mufasa:testrealm@host.com:Circle Of Life").hexdigest()
    r_ha2 = hashlib.md5(b"GET:/dir/index.html").hexdigest()
    assert r_ha1 == "939e7578ed9e3c518a452acee763bce9"
    assert r_ha2 == "39aff3a2bab6126f332b942af96d3366"
    assert hashlib.md5(f"{r_ha1}:dcd98b7102dd2f0e8b11d0f600bfb0c093:{r_ha2}".encode()).hexdigest() == "670fd8c2df070c60b045671b8b24ff02"
    auth = compute_digest_auth("alice", "secret", "sip.test", "abcdef12", "INVITE", "sip:+17875551234@sip.test")
    assert 'username="alice"' in auth and 'realm="sip.test"' in auth and 'response="' in auth
    ok_d, why_d = verify_digest_auth(auth, "alice", "secret", "sip.test", {"abcdef12"}, "INVITE")
    assert ok_d and why_d == "ok"
    assert not verify_digest_auth(auth, "alice", "wrong", "sip.test", {"abcdef12"}, "INVITE")[0]
    assert not verify_digest_auth(auth, "alice", "secret", "sip.test", {"other"}, "INVITE")[0]
    assert not verify_digest_auth(auth, "alice", "secret", "sip.test", {"abcdef12"}, "REGISTER")[0]
    tests.append("RFC 1321 MD5 + RFC 2617 Digest KAT & constant-time verify_digest_auth rejection")

    # 3. Full live loopback SIP + RTP call (INVITE -> 100 -> 180 -> 200 -> ACK -> 10 RTP PCMU -> BYE -> 200)
    srv = SiloSipEchoServer(bind_ip="127.0.0.1", sip_port=0, rtp_port=0, ring_ms=20, quiet=True)
    srv.start()
    cli_sip = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    cli_sip.bind(("127.0.0.1", 0))
    cli_sip.settimeout(2.0)
    cli_rtp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    cli_rtp.bind(("127.0.0.1", 0))
    cli_rtp.settimeout(2.0)
    try:
        c_sip_port = cli_sip.getsockname()[1]
        c_rtp_port = cli_rtp.getsockname()[1]
        sdp = make_sdp_body("127.0.0.1", c_rtp_port)
        invite = (
            f"INVITE sip:+17875551234@127.0.0.1 SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{c_sip_port};branch=z9hG4bK5110\r\n"
            f"From: <sip:s@127.0.0.1>;tag=5110\r\n"
            f"To: <sip:+17875551234@127.0.0.1>\r\n"
            f"Call-ID: 5110cafe@127.0.0.1\r\n"
            f"CSeq: 1 INVITE\r\n"
            f"Contact: <sip:s@127.0.0.1:{c_sip_port}>\r\n"
            f"Max-Forwards: 70\r\n"
            f"Content-Type: application/sdp\r\n"
            f"Content-Length: {len(sdp)}\r\n\r\n"
        ).encode("ascii") + sdp
        cli_sip.sendto(invite, ("127.0.0.1", srv.actual_sip_port))

        statuses = []
        remote_rtp_port = 0
        for _ in range(3):
            raw, _ = cli_sip.recvfrom(4096)
            assert len(raw) + 42 <= 512, f"SIP response exceeds 512B Eth frame ({len(raw) + 42}B)"
            m = parse_sip_message(raw)
            statuses.append(m["status"])
            if m["status"] == 200:
                remote_rtp_port = m["sdp_audio_port"]
        assert statuses == [100, 180, 200], f"Unexpected SIP sequence: {statuses}"
        assert remote_rtp_port == srv.actual_rtp_port

        ack = (
            f"ACK sip:+17875551234@127.0.0.1 SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{c_sip_port};branch=z9hG4bKace0\r\n"
            f"From: <sip:s@127.0.0.1>;tag=5110\r\n"
            f"To: <sip:+17875551234@127.0.0.1>;tag=silo99\r\n"
            f"Call-ID: 5110cafe@127.0.0.1\r\n"
            f"CSeq: 1 ACK\r\n"
            f"Content-Length: 0\r\n\r\n"
        ).encode("ascii")
        cli_sip.sendto(ack, ("127.0.0.1", srv.actual_sip_port))
        tests.append("SIP INVITE -> 100 Trying -> 180 Ringing -> 200 OK (SDP, <=512B Eth) -> ACK handshake")

        # 10 bidirectional RTP PCMU packets (160 B / 20 ms each, 440 Hz tone)
        tone = make_pcmu_sine_frame(440.0, 0, 160, 12000.0)
        for seq in range(1, 11):
            pkt = build_rtp_packet(seq, seq * 160, 0x12345678, tone, pt=0)
            cli_rtp.sendto(pkt, ("127.0.0.1", remote_rtp_port))
            echo_raw, _ = cli_rtp.recvfrom(2048)
            ep = parse_rtp_packet(echo_raw)
            assert ep["seq"] == seq and ep["pt"] == 0 and ep["payload"] == tone
            assert rtp_peak_amplitude(ep["payload"]) > 10000
        assert srv.rtp_rx_count == 10 and srv.rtp_tx_count == 10
        tests.append("Bidirectional RFC 3550 RTP G.711 u-law PCMU echo (10 x 160B packets, peak>10000)")

        bye = (
            f"BYE sip:+17875551234@127.0.0.1 SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{c_sip_port};branch=z9hG4bKbeef\r\n"
            f"From: <sip:s@127.0.0.1>;tag=5110\r\n"
            f"To: <sip:+17875551234@127.0.0.1>;tag=silo99\r\n"
            f"Call-ID: 5110cafe@127.0.0.1\r\n"
            f"CSeq: 2 BYE\r\n"
            f"Content-Length: 0\r\n\r\n"
        ).encode("ascii")
        cli_sip.sendto(bye, ("127.0.0.1", srv.actual_sip_port))
        bye_resp_raw, _ = cli_sip.recvfrom(4096)
        assert parse_sip_message(bye_resp_raw)["status"] == 200
        # Idempotent BYE retransmit
        cli_sip.sendto(bye, ("127.0.0.1", srv.actual_sip_port))
        bye_resp_raw2, _ = cli_sip.recvfrom(4096)
        assert parse_sip_message(bye_resp_raw2)["status"] == 200
        tests.append("SIP BYE -> 200 OK clean & idempotent call teardown")
    finally:
        cli_sip.close()
        cli_rtp.close()
        srv.stop()

    # 4. OPTIONS + INVITE retransmit + CANCEL -> 200 OK + 487 Request Terminated
    srv2 = SiloSipEchoServer(bind_ip="127.0.0.1", sip_port=0, rtp_port=0, ring_ms=500, quiet=True)
    srv2.start()
    c2 = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    c2.bind(("127.0.0.1", 0))
    c2.settimeout(2.0)
    try:
        cp = c2.getsockname()[1]
        opt = (
            f"OPTIONS sip:127.0.0.1 SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{cp};branch=z9hG4bKopt1\r\n"
            f"From: <sip:s@127.0.0.1>;tag=o1\r\n"
            f"To: <sip:127.0.0.1>\r\n"
            f"Call-ID: opt1@127.0.0.1\r\n"
            f"CSeq: 1 OPTIONS\r\n"
            f"Content-Length: 0\r\n\r\n"
        ).encode("ascii")
        c2.sendto(opt, ("127.0.0.1", srv2.actual_sip_port))
        assert parse_sip_message(c2.recvfrom(4096)[0])["status"] == 200

        inv2 = (
            f"INVITE sip:100@127.0.0.1 SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{cp};branch=z9hG4bKcnc1\r\n"
            f"From: <sip:s@127.0.0.1>;tag=c1\r\n"
            f"To: <sip:100@127.0.0.1>\r\n"
            f"Call-ID: cnc1@127.0.0.1\r\n"
            f"CSeq: 1 INVITE\r\n"
            f"Content-Length: 0\r\n\r\n"
        ).encode("ascii")
        c2.sendto(inv2, ("127.0.0.1", srv2.actual_sip_port))
        assert parse_sip_message(c2.recvfrom(4096)[0])["status"] == 100
        assert parse_sip_message(c2.recvfrom(4096)[0])["status"] == 180
        # Retransmit INVITE while ringing -> expects single 180 (not blocking or duplicating 200)
        c2.sendto(inv2, ("127.0.0.1", srv2.actual_sip_port))
        assert parse_sip_message(c2.recvfrom(4096)[0])["status"] == 180

        cancel = (
            f"CANCEL sip:100@127.0.0.1 SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{cp};branch=z9hG4bKcnc1\r\n"
            f"From: <sip:s@127.0.0.1>;tag=c1\r\n"
            f"To: <sip:100@127.0.0.1>\r\n"
            f"Call-ID: cnc1@127.0.0.1\r\n"
            f"CSeq: 1 CANCEL\r\n"
            f"Content-Length: 0\r\n\r\n"
        ).encode("ascii")
        c2.sendto(cancel, ("127.0.0.1", srv2.actual_sip_port))
        got = sorted(parse_sip_message(c2.recvfrom(4096)[0])["status"] for _ in range(2))
        assert got == [200, 487], f"Expected [200, 487] for CANCEL, got {got}"
        tests.append("SIP OPTIONS -> 200 OK, INVITE retransmit -> 180, CANCEL -> 200 + 487")
    finally:
        c2.close()
        srv2.stop()

    # 5. Paced outbound tone mode (5+ RTP PCMU frames @ 20 ms, peak > 10000)
    srv3 = SiloSipEchoServer(bind_ip="127.0.0.1", sip_port=0, rtp_port=0, ring_ms=0, mode="tone", tone_hz=440.0, quiet=True)
    srv3.start()
    c3s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    c3s.bind(("127.0.0.1", 0))
    c3s.settimeout(2.0)
    c3r = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    c3r.bind(("127.0.0.1", 0))
    c3r.settimeout(2.0)
    try:
        sp3 = c3s.getsockname()[1]
        rp3 = c3r.getsockname()[1]
        sdp3 = make_sdp_body("127.0.0.1", rp3)
        inv3 = (
            f"INVITE sip:440@127.0.0.1 SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{sp3};branch=z9hG4bKtn01\r\n"
            f"From: <sip:s@127.0.0.1>;tag=t1\r\n"
            f"To: <sip:440@127.0.0.1>\r\n"
            f"Call-ID: tone1@127.0.0.1\r\n"
            f"CSeq: 1 INVITE\r\n"
            f"Content-Type: application/sdp\r\n"
            f"Content-Length: {len(sdp3)}\r\n\r\n"
        ).encode("ascii") + sdp3
        c3s.sendto(inv3, ("127.0.0.1", srv3.actual_sip_port))
        st3 = [parse_sip_message(c3s.recvfrom(4096)[0])["status"] for _ in range(3)]
        assert st3 == [100, 180, 200]
        ack3 = (
            f"ACK sip:440@127.0.0.1 SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{sp3};branch=z9hG4bKtn02\r\n"
            f"From: <sip:s@127.0.0.1>;tag=t1\r\n"
            f"To: <sip:440@127.0.0.1>;tag=silo99\r\n"
            f"Call-ID: tone1@127.0.0.1\r\n"
            f"CSeq: 1 ACK\r\n"
            f"Content-Length: 0\r\n\r\n"
        ).encode("ascii")
        c3s.sendto(ack3, ("127.0.0.1", srv3.actual_sip_port))
        for i in range(5):
            ep3 = parse_rtp_packet(c3r.recvfrom(2048)[0])
            assert ep3["pt"] == 0 and len(ep3["payload"]) == 160
            assert rtp_peak_amplitude(ep3["payload"]) > 10000
        bye3 = (
            f"BYE sip:440@127.0.0.1 SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{sp3};branch=z9hG4bKtn03\r\n"
            f"From: <sip:s@127.0.0.1>;tag=t1\r\n"
            f"To: <sip:440@127.0.0.1>;tag=silo99\r\n"
            f"Call-ID: tone1@127.0.0.1\r\n"
            f"CSeq: 2 BYE\r\n"
            f"Content-Length: 0\r\n\r\n"
        ).encode("ascii")
        c3s.sendto(bye3, ("127.0.0.1", srv3.actual_sip_port))
        assert parse_sip_message(c3s.recvfrom(4096)[0])["status"] == 200
        tests.append("Outbound paced RTP PCMU tone mode (5 x 160B frames, peak>10000, BYE stop)")
    finally:
        c3s.close()
        c3r.close()
        srv3.stop()

    # 6. REGISTER -> 401 -> authed REGISTER -> 200 OK (+ bad password rejection) + INVITE -> 401 -> 180 -> 200 -> RTP -> BYE
    for auth_code, ch_hdr_name, rsp_hdr_name in (
        (401, "www-authenticate", "Authorization"),
        (407, "proxy-authenticate", "Proxy-Authorization"),
    ):
        srv_a = SiloSipEchoServer(
            bind_ip="127.0.0.1", sip_port=0, rtp_port=0, ring_ms=10, mode="echo",
            require_auth=True, auth_user="alice", auth_password="test-only-password",
            auth_realm="silo.test", auth_code=auth_code, quiet=True,
        )
        srv_a.start()
        cs = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        cs.bind(("127.0.0.1", 0))
        cs.settimeout(2.0)
        cr = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        cr.bind(("127.0.0.1", 0))
        cr.settimeout(2.0)
        try:
            sp = cs.getsockname()[1]
            rp = cr.getsockname()[1]
            if auth_code == 401:
                reg1 = (
                    f"REGISTER sip:silo.test SIP/2.0\r\n"
                    f"Via: SIP/2.0/UDP 127.0.0.1:{sp};branch=z9hG4bKreg1\r\n"
                    f"From: <sip:alice@silo.test>;tag=r1\r\n"
                    f"To: <sip:alice@silo.test>\r\n"
                    f"Call-ID: regcall1@127.0.0.1\r\n"
                    f"CSeq: 1 REGISTER\r\n"
                    f"Contact: <sip:alice@127.0.0.1:{sp}>\r\n"
                    f"Expires: 300\r\n"
                    f"Content-Length: 0\r\n\r\n"
                ).encode("ascii")
                cs.sendto(reg1, ("127.0.0.1", srv_a.actual_sip_port))
                m_ch = parse_sip_message(cs.recvfrom(4096)[0])
                assert m_ch["status"] == 401
                ch = parse_www_authenticate(m_ch["headers"][ch_hdr_name])
                assert ch["realm"] == "silo.test" and ch["nonce"]

                bad_val = compute_digest_auth("alice", "wrong-pw", ch["realm"], ch["nonce"], "REGISTER", "sip:silo.test")
                reg_bad = (
                    f"REGISTER sip:silo.test SIP/2.0\r\n"
                    f"Via: SIP/2.0/UDP 127.0.0.1:{sp};branch=z9hG4bKregb\r\n"
                    f"From: <sip:alice@silo.test>;tag=r1\r\n"
                    f"To: <sip:alice@silo.test>\r\n"
                    f"Call-ID: regcall1@127.0.0.1\r\n"
                    f"CSeq: 2 REGISTER\r\n"
                    f"Contact: <sip:alice@127.0.0.1:{sp}>\r\n"
                    f"Expires: 300\r\n"
                    f"{rsp_hdr_name}: {bad_val}\r\n"
                    f"Content-Length: 0\r\n\r\n"
                ).encode("ascii")
                cs.sendto(reg_bad, ("127.0.0.1", srv_a.actual_sip_port))
                assert parse_sip_message(cs.recvfrom(4096)[0])["status"] == 401

                ok_val = compute_digest_auth("alice", "test-only-password", ch["realm"], ch["nonce"], "REGISTER", "sip:silo.test")
                reg2 = (
                    f"REGISTER sip:silo.test SIP/2.0\r\n"
                    f"Via: SIP/2.0/UDP 127.0.0.1:{sp};branch=z9hG4bKreg2\r\n"
                    f"From: <sip:alice@silo.test>;tag=r1\r\n"
                    f"To: <sip:alice@silo.test>\r\n"
                    f"Call-ID: regcall1@127.0.0.1\r\n"
                    f"CSeq: 3 REGISTER\r\n"
                    f"Contact: <sip:alice@127.0.0.1:{sp}>\r\n"
                    f"Expires: 300\r\n"
                    f"{rsp_hdr_name}: {ok_val}\r\n"
                    f"Content-Length: 0\r\n\r\n"
                ).encode("ascii")
                cs.sendto(reg2, ("127.0.0.1", srv_a.actual_sip_port))
                m_reg_ok = parse_sip_message(cs.recvfrom(4096)[0])
                assert m_reg_ok["status"] == 200 and m_reg_ok["headers"].get("expires") == "300"
                assert "<sip:alice@silo.test>" in srv_a.registrations
                tests.append("SIP REGISTER -> 401 -> wrong-pass 401 -> authed REGISTER -> 200 OK")

            sdp_a = make_sdp_body("127.0.0.1", rp)
            uri_a = "sip:+17875550100@silo.test"
            inv_unauth = (
                f"INVITE {uri_a} SIP/2.0\r\n"
                f"Via: SIP/2.0/UDP 127.0.0.1:{sp};branch=z9hG4bKinv1\r\n"
                f"From: <sip:alice@silo.test>;tag=i1\r\n"
                f"To: <{uri_a}>\r\n"
                f"Call-ID: authinv{auth_code}@127.0.0.1\r\n"
                f"CSeq: 1 INVITE\r\n"
                f"Contact: <sip:alice@127.0.0.1:{sp}>\r\n"
                f"Content-Type: application/sdp\r\n"
                f"Content-Length: {len(sdp_a)}\r\n\r\n"
            ).encode("ascii") + sdp_a
            cs.sendto(inv_unauth, ("127.0.0.1", srv_a.actual_sip_port))
            m_ic = parse_sip_message(cs.recvfrom(4096)[0])
            assert m_ic["status"] == auth_code
            ch_i = parse_www_authenticate(m_ic["headers"][ch_hdr_name])
            dval = compute_digest_auth("alice", "test-only-password", ch_i["realm"], ch_i["nonce"], "INVITE", uri_a)
            inv_auth = (
                f"INVITE {uri_a} SIP/2.0\r\n"
                f"Via: SIP/2.0/UDP 127.0.0.1:{sp};branch=z9hG4bKinv2\r\n"
                f"From: <sip:alice@silo.test>;tag=i1\r\n"
                f"To: <{uri_a}>\r\n"
                f"Call-ID: authinv{auth_code}@127.0.0.1\r\n"
                f"CSeq: 2 INVITE\r\n"
                f"Contact: <sip:alice@127.0.0.1:{sp}>\r\n"
                f"{rsp_hdr_name}: {dval}\r\n"
                f"Content-Type: application/sdp\r\n"
                f"Content-Length: {len(sdp_a)}\r\n\r\n"
            ).encode("ascii") + sdp_a
            cs.sendto(inv_auth, ("127.0.0.1", srv_a.actual_sip_port))
            st_a = []
            rtp_p_a = 0
            for _ in range(3):
                ma = parse_sip_message(cs.recvfrom(4096)[0])
                st_a.append(ma["status"])
                if ma["status"] == 200:
                    rtp_p_a = ma["sdp_audio_port"]
            assert st_a == [100, 180, 200] and rtp_p_a == srv_a.actual_rtp_port
            ack_a = (
                f"ACK {uri_a} SIP/2.0\r\n"
                f"Via: SIP/2.0/UDP 127.0.0.1:{sp};branch=z9hG4bKack1\r\n"
                f"From: <sip:alice@silo.test>;tag=i1\r\n"
                f"To: <{uri_a}>;tag=silo99\r\n"
                f"Call-ID: authinv{auth_code}@127.0.0.1\r\n"
                f"CSeq: 2 ACK\r\n"
                f"Content-Length: 0\r\n\r\n"
            ).encode("ascii")
            cs.sendto(ack_a, ("127.0.0.1", srv_a.actual_sip_port))
            tone_a = make_pcmu_sine_frame(440.0, 0, 160, 12000.0)
            cr.sendto(build_rtp_packet(1, 160, 0xCAFEBABE, tone_a, pt=0), ("127.0.0.1", rtp_p_a))
            ep_a = parse_rtp_packet(cr.recvfrom(2048)[0])
            assert ep_a["payload"] == tone_a
            bye_a = (
                f"BYE {uri_a} SIP/2.0\r\n"
                f"Via: SIP/2.0/UDP 127.0.0.1:{sp};branch=z9hG4bKbye1\r\n"
                f"From: <sip:alice@silo.test>;tag=i1\r\n"
                f"To: <{uri_a}>;tag=silo99\r\n"
                f"Call-ID: authinv{auth_code}@127.0.0.1\r\n"
                f"CSeq: 3 BYE\r\n"
                f"Content-Length: 0\r\n\r\n"
            ).encode("ascii")
            cs.sendto(bye_a, ("127.0.0.1", srv_a.actual_sip_port))
            assert parse_sip_message(cs.recvfrom(4096)[0])["status"] == 200
            tests.append(f"SIP INVITE -> {auth_code} Digest ({rsp_hdr_name}) -> 100/180/200 -> ACK -> RTP echo -> BYE")
        finally:
            cs.close()
            cr.close()
            srv_a.stop()

    # 8. Greeting confirmation burst in echo mode (440/660 Hz burst on ACK)
    srv_g = SiloSipEchoServer(bind_ip="127.0.0.1", sip_port=0, rtp_port=0, ring_ms=0, mode="echo", greeting_ms=100, quiet=True)
    srv_g.start()
    cgs = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); cgs.bind(("127.0.0.1", 0)); cgs.settimeout(2.0)
    cgr = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); cgr.bind(("127.0.0.1", 0)); cgr.settimeout(2.0)
    try:
        gsp, grp = cgs.getsockname()[1], cgr.getsockname()[1]
        gsdp = make_sdp_body("127.0.0.1", grp)
        ginv = (
            f"INVITE sip:100@127.0.0.1 SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:{gsp};branch=z9hG4bKg1\r\n"
            f"From: <sip:s@127.0.0.1>;tag=g1\r\nTo: <sip:100@127.0.0.1>\r\nCall-ID: greet1@127.0.0.1\r\n"
            f"CSeq: 1 INVITE\r\nContent-Type: application/sdp\r\nContent-Length: {len(gsdp)}\r\n\r\n"
        ).encode("ascii") + gsdp
        cgs.sendto(ginv, ("127.0.0.1", srv_g.actual_sip_port))
        assert [parse_sip_message(cgs.recvfrom(4096)[0])["status"] for _ in range(3)] == [100, 180, 200]
        gack = (
            f"ACK sip:100@127.0.0.1 SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:{gsp};branch=z9hG4bKg2\r\n"
            f"From: <sip:s@127.0.0.1>;tag=g1\r\nTo: <sip:100@127.0.0.1>;tag=silo99\r\nCall-ID: greet1@127.0.0.1\r\n"
            f"CSeq: 1 ACK\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        cgs.sendto(gack, ("127.0.0.1", srv_g.actual_sip_port))
        for _ in range(5):
            eg = parse_rtp_packet(cgr.recvfrom(2048)[0])
            assert eg["pt"] == 0 and len(eg["payload"]) == 160 and rtp_peak_amplitude(eg["payload"]) > 10000
        tests.append("Echo mode --greeting-ms confirmation burst (5 x 160B PCMU frames on ACK)")
    finally:
        cgs.close(); cgr.close(); srv_g.stop()

    # 9. Bidirectional RTP bridge mode (client A <-> SiloSipEchoServer bridge <-> peer B)
    peer_b = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    peer_b.bind(("127.0.0.1", 0))
    peer_b.settimeout(2.0)
    srv_b = SiloSipEchoServer(
        bind_ip="127.0.0.1", sip_port=0, rtp_port=0, ring_ms=0, mode="bridge",
        bridge_peer=("127.0.0.1", peer_b.getsockname()[1]), quiet=True,
    )
    srv_b.start()
    cbs = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); cbs.bind(("127.0.0.1", 0)); cbs.settimeout(2.0)
    cbr = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); cbr.bind(("127.0.0.1", 0)); cbr.settimeout(2.0)
    try:
        bsp, brp = cbs.getsockname()[1], cbr.getsockname()[1]
        bsdp = make_sdp_body("127.0.0.1", brp)
        binv = (
            f"INVITE sip:100@127.0.0.1 SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:{bsp};branch=z9hG4bKb1\r\n"
            f"From: <sip:s@127.0.0.1>;tag=b1\r\nTo: <sip:100@127.0.0.1>\r\nCall-ID: bridge1@127.0.0.1\r\n"
            f"CSeq: 1 INVITE\r\nContent-Type: application/sdp\r\nContent-Length: {len(bsdp)}\r\n\r\n"
        ).encode("ascii") + bsdp
        cbs.sendto(binv, ("127.0.0.1", srv_b.actual_sip_port))
        assert [parse_sip_message(cbs.recvfrom(4096)[0])["status"] for _ in range(3)] == [100, 180, 200]
        back = (
            f"ACK sip:100@127.0.0.1 SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:{bsp};branch=z9hG4bKb2\r\n"
            f"From: <sip:s@127.0.0.1>;tag=b1\r\nTo: <sip:100@127.0.0.1>;tag=silo99\r\nCall-ID: bridge1@127.0.0.1\r\n"
            f"CSeq: 1 ACK\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        cbs.sendto(back, ("127.0.0.1", srv_b.actual_sip_port))
        p_ab = build_rtp_packet(10, 1600, 0x11111111, make_pcmu_sine_frame(440.0, 0, 160, 12000.0), pt=0)
        p_ba = build_rtp_packet(20, 3200, 0x22222222, make_pcmu_sine_frame(880.0, 0, 160, 12000.0), pt=0)
        cbr.sendto(p_ab, ("127.0.0.1", srv_b.actual_rtp_port))
        got_b, _ = peer_b.recvfrom(2048)
        assert got_b == p_ab
        peer_b.sendto(p_ba, ("127.0.0.1", srv_b.actual_rtp_port))
        got_a, _ = cbr.recvfrom(2048)
        assert got_a == p_ba
        tests.append("Bidirectional RTP --mode bridge raw UDP PCMU relay (A <-> bridge <-> B)")
    finally:
        peer_b.close(); cbs.close(); cbr.close(); srv_b.stop()

    # 13. RFC 2617 qop="auth" + opaque Digest KAT & verify_digest_auth parity + E.164 normalization
    assert _normalize_dial_number("5075551234", "+1") == "+15075551234"
    assert _normalize_dial_number("15075551234", "+1") == "+15075551234"
    assert _normalize_dial_number("+15075551234", "+1") == "+15075551234"
    q_realm, q_nonce, q_op, q_nc, q_cn = "sip.carrier.test", "n1234567890", "silo-op", "00000001", "deadbeef01"
    q_uri = "sip:+17875551234@sip.carrier.test"
    q_hdr = compute_digest_auth("acct1", "p@ss!", q_realm, q_nonce, "INVITE", q_uri, qop="auth,auth-int", nc=q_nc, cnonce=q_cn, opaque=q_op)
    assert "qop=auth" in q_hdr and f'nc={q_nc}' in q_hdr and f'cnonce="{q_cn}"' in q_hdr and f'opaque="{q_op}"' in q_hdr
    ok_q, why_q = verify_digest_auth(q_hdr, "acct1", "p@ss!", q_realm, {q_nonce}, "INVITE", expected_opaque=q_op)
    assert ok_q and why_q == "ok"
    assert not verify_digest_auth(q_hdr, "acct1", "p@ss!", q_realm, {q_nonce}, "INVITE", expected_opaque="wrong-op")[0]
    assert not verify_digest_auth(q_hdr, "acct1", "bad", q_realm, {q_nonce}, "INVITE", expected_opaque=q_op)[0]
    q_ha1 = hashlib.md5(f"acct1:{q_realm}:p@ss!".encode()).hexdigest()
    q_ha2 = hashlib.md5(f"INVITE:{q_uri}".encode()).hexdigest()
    q_exp = hashlib.md5(f"{q_ha1}:{q_nonce}:{q_nc}:{q_cn}:auth:{q_ha2}".encode()).hexdigest()
    assert f'response="{q_exp}"' in q_hdr
    tests.append("RFC 2617 qop=\"auth\" + opaque Digest KAT & verify_digest_auth negative checks")

    # Helper in-process strict mock PSTN carrier for Tests 14 & 15
    def _start_strict_mock_carrier(scenario: str = "answer"):
        sig = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sig.bind(("127.0.0.1", 0))
        sig.settimeout(0.2)
        media = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        media.bind(("127.0.0.1", 0))
        media.settimeout(0.2)
        state = {
            "stop": threading.Event(),
            "reg_ok": False,
            "inv_407_acked": False,
            "saw_183_path": False,
            "rtp_rx": 0,
            "rtp_tx": 0,
            "bye_to_tag": "",
            "saw_cancel_match": False,
            "saw_486_ack": False,
            "remote_bye_ok": False,
            "sig_port": sig.getsockname()[1],
            "media_port": media.getsockname()[1],
            "active_inv_branch": "",
            "active_inv_cseq": "",
            "active_inv_msg": None,
            "active_b2b_addr": None,
            "active_b2b_rtp": None,
            "to_tag": "carrtag77",
            "nonce_r": "rn001",
            "nonce_i": "in002",
            "opaque": "op99",
        }
        def _sig_loop():
            while not state["stop"].is_set():
                try:
                    data, addr = sig.recvfrom(4096)
                except socket.timeout:
                    continue
                except OSError:
                    break
                m = parse_sip_message(data)
                if m["is_response"]:
                    if m["status"] == 200 and "BYE" in m["headers"].get("cseq", "").upper():
                        state["remote_bye_ok"] = True
                    continue
                meth = m["method"].upper()
                if meth == "REGISTER":
                    ah = m["headers"].get("authorization", "")
                    if ah and verify_digest_auth(ah, "u1", "pw1", "mock.pstn", {state["nonce_r"]}, "REGISTER", expected_opaque=state["opaque"])[0]:
                        state["reg_ok"] = True
                        sig.sendto(make_sip_response(m, 200, "OK", "127.0.0.1", state["sig_port"], to_tag="regtag1", extra_headers=["Expires: 120"]), addr)
                    else:
                        ch = f'WWW-Authenticate: Digest realm="mock.pstn", nonce="{state["nonce_r"]}", qop="auth", opaque="{state["opaque"]}", algorithm=MD5'
                        sig.sendto(make_sip_response(m, 401, "Unauthorized", "127.0.0.1", state["sig_port"], extra_headers=[ch]), addr)
                elif meth == "INVITE":
                    ah = m["headers"].get("proxy-authorization", "")
                    if not (ah and verify_digest_auth(ah, "u1", "pw1", "mock.pstn", {state["nonce_i"]}, "INVITE", expected_opaque=state["opaque"])[0]):
                        vm = re.search(r"branch=([^;\s]+)", m["headers"].get("via", ""))
                        state["active_inv_branch"] = vm.group(1) if vm else ""
                        state["active_inv_cseq"] = m["headers"].get("cseq", "").split()[0]
                        ch = f'Proxy-Authenticate: Digest realm="mock.pstn", nonce="{state["nonce_i"]}", qop="auth", opaque="{state["opaque"]}", algorithm=MD5'
                        sig.sendto(make_sip_response(m, 407, "Proxy Authentication Required", "127.0.0.1", state["sig_port"], to_tag="chtag1", extra_headers=[ch]), addr)
                    else:
                        vm = re.search(r"branch=([^;\s]+)", m["headers"].get("via", ""))
                        state["active_inv_branch"] = vm.group(1) if vm else ""
                        state["active_inv_cseq"] = m["headers"].get("cseq", "").split()[0]
                        state["active_inv_msg"] = m
                        state["active_b2b_addr"] = addr
                        state["active_b2b_rtp"] = (m["sdp_ip"] or "127.0.0.1", m["sdp_audio_port"])
                        if scenario == "busy":
                            sig.sendto(make_sip_response(m, 486, "Busy Here", "127.0.0.1", state["sig_port"], to_tag=state["to_tag"]), addr)
                        else:
                            msdp = make_sdp_body("127.0.0.1", state["media_port"])
                            sig.sendto(make_sip_response(m, 183, "Session Progress", "127.0.0.1", state["sig_port"], to_tag=state["to_tag"], sdp_body=msdp), addr)
                            state["saw_183_path"] = True
                            if scenario == "answer":
                                time.sleep(0.05)
                                sig.sendto(make_sip_response(m, 200, "OK", "127.0.0.1", state["sig_port"], to_tag=state["to_tag"], sdp_body=msdp), addr)
                            elif scenario == "remote_bye":
                                time.sleep(0.05)
                                sig.sendto(make_sip_response(m, 200, "OK", "127.0.0.1", state["sig_port"], to_tag=state["to_tag"], sdp_body=msdp), addr)
                elif meth == "ACK":
                    tt = extract_to_tag(m["headers"].get("to", ""))
                    if tt == "chtag1":
                        state["inv_407_acked"] = True
                    elif scenario == "busy" and tt == state["to_tag"]:
                        state["saw_486_ack"] = True
                elif meth == "CANCEL":
                    vm = re.search(r"branch=([^;\s]+)", m["headers"].get("via", ""))
                    cb = vm.group(1) if vm else ""
                    cc = m["headers"].get("cseq", "").split()[0]
                    if cb == state["active_inv_branch"] and cc == state["active_inv_cseq"]:
                        state["saw_cancel_match"] = True
                    sig.sendto(make_sip_response(m, 200, "OK", "127.0.0.1", state["sig_port"], to_tag=state["to_tag"]), addr)
                    if state["active_inv_msg"] is not None:
                        sig.sendto(make_sip_response(state["active_inv_msg"], 487, "Request Terminated", "127.0.0.1", state["sig_port"], to_tag=state["to_tag"]), addr)
                elif meth == "BYE":
                    state["bye_to_tag"] = extract_to_tag(m["headers"].get("to", ""))
                    sig.sendto(make_sip_response(m, 200, "OK", "127.0.0.1", state["sig_port"], to_tag=state["to_tag"]), addr)
        def _media_loop():
            while not state["stop"].is_set():
                try:
                    pkt, addr = media.recvfrom(2048)
                except socket.timeout:
                    continue
                except OSError:
                    break
                state["rtp_rx"] += 1
                media.sendto(pkt, addr)
                state["rtp_tx"] += 1
        t1 = threading.Thread(target=_sig_loop, daemon=True)
        t2 = threading.Thread(target=_media_loop, daemon=True)
        t1.start(); t2.start()
        def _close():
            state["stop"].set()
            t1.join(timeout=1.0); t2.join(timeout=1.0)
            sig.close(); media.close()
        return state, sig, _close

    # 14. Full two-leg SiloSipTrunkB2BUA E2E (REGISTER 401 qop=auth + INVITE 407 qop=auth + 183 + separate RTP + BYE)
    mc, _mc_sig, mc_close = _start_strict_mock_carrier("answer")
    b2b = SiloSipTrunkB2BUA(
        bind_ip="127.0.0.1", local_sip_port=0, local_rtp_port=0,
        trunk_host="127.0.0.1", trunk_port=mc["sig_port"], trunk_user="u1", trunk_password="pw1",
        trunk_domain="mock.pstn", e164_prefix="1", register=True, quiet=True,
    )
    b2b.start()
    pxs = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); pxs.bind(("127.0.0.1", 0)); pxs.settimeout(2.0)
    pxr = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); pxr.bind(("127.0.0.1", 0)); pxr.settimeout(2.0)
    try:
        deadline = time.monotonic() + 2.0
        while not b2b.registered and time.monotonic() < deadline:
            time.sleep(0.02)
        assert b2b.registered and mc["reg_ok"], "B2BUA failed REGISTER 401 qop=auth"
        psp, prp = pxs.getsockname()[1], pxr.getsockname()[1]
        psdp = make_sdp_body("127.0.0.1", prp)
        pinv = (
            f"INVITE sip:7875551234@127.0.0.1 SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:{psp};branch=z9hG4bKt14\r\n"
            f"From: <sip:s@127.0.0.1>;tag=t14\r\nTo: <sip:7875551234@127.0.0.1>\r\nCall-ID: t14call@127.0.0.1\r\n"
            f"CSeq: 1 INVITE\r\nContent-Type: application/sdp\r\nContent-Length: {len(psdp)}\r\n\r\n"
        ).encode("ascii") + psdp
        pxs.sendto(pinv, ("127.0.0.1", b2b.actual_pixel_sip_port))
        got_st = []
        b2b_rtp = 0
        to_tag_p = ""
        for _ in range(3):
            raw_r, _ = pxs.recvfrom(4096)
            assert len(raw_r) + 42 <= 512, f"B2BUA response exceeded 512B Eth ({len(raw_r)+42}B)"
            mr = parse_sip_message(raw_r)
            got_st.append(mr["status"])
            if mr["status"] == 200:
                b2b_rtp = mr["sdp_audio_port"]
                to_tag_p = extract_to_tag(mr["headers"].get("to", ""))
        assert got_st == [100, 180, 200], f"Unexpected B2BUA statuses: {got_st}"
        assert mc["inv_407_acked"] and mc["saw_183_path"] and b2b_rtp == b2b.actual_pixel_rtp_port
        assert mc["active_inv_msg"]["uri"].startswith("sip:17875551234@"), f"E164 prefix missing: {mc['active_inv_msg']['uri']}"
        pack = (
            f"ACK sip:7875551234@127.0.0.1 SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:{psp};branch=z9hG4bKt14a\r\n"
            f"From: <sip:s@127.0.0.1>;tag=t14\r\nTo: <sip:7875551234@127.0.0.1>;tag={to_tag_p}\r\n"
            f"Call-ID: t14call@127.0.0.1\r\nCSeq: 1 ACK\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        pxs.sendto(pack, ("127.0.0.1", b2b.actual_pixel_sip_port))
        tone14 = make_pcmu_sine_frame(440.0, 0, 160, 12000.0)
        for seq in range(1, 11):
            pkt = build_rtp_packet(seq, seq * 160, 0xCAFEBABE, tone14, pt=0)
            pxr.sendto(pkt, ("127.0.0.1", b2b_rtp))
            echoed, _ = pxr.recvfrom(2048)
            assert parse_rtp_packet(echoed)["seq"] == seq
        assert b2b.rtp_p2t_total == 10 and b2b.rtp_t2p_total >= 10 and mc["rtp_rx"] == 10
        pbye = (
            f"BYE sip:7875551234@127.0.0.1 SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:{psp};branch=z9hG4bKt14b\r\n"
            f"From: <sip:s@127.0.0.1>;tag=t14\r\nTo: <sip:7875551234@127.0.0.1>;tag={to_tag_p}\r\n"
            f"Call-ID: t14call@127.0.0.1\r\nCSeq: 2 BYE\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        pxs.sendto(pbye, ("127.0.0.1", b2b.actual_pixel_sip_port))
        assert parse_sip_message(pxs.recvfrom(4096)[0])["status"] == 200
        deadline = time.monotonic() + 1.0
        while not mc["bye_to_tag"] and time.monotonic() < deadline:
            time.sleep(0.02)
        assert mc["bye_to_tag"] == mc["to_tag"], f"Trunk BYE missing To tag: {mc['bye_to_tag']}"
        tests.append("SiloSipTrunkB2BUA E2E (REGISTER 401 qop=auth, INVITE 407+ACK, 183->180, E.164, 10x RTP relay, BYE w/ To tag)")
    finally:
        pxs.close(); pxr.close(); b2b.stop(); mc_close()

    # 15. SiloSipTrunkB2BUA CANCEL while ringing, 486 reject + ACK, and remote Trunk BYE -> Pixel BYE
    # 15a: early hangup -> CANCEL
    mc_r, _, mc_r_close = _start_strict_mock_carrier("ring_only")
    b2b_r = SiloSipTrunkB2BUA(
        bind_ip="127.0.0.1", local_sip_port=0, local_rtp_port=0,
        trunk_host="127.0.0.1", trunk_port=mc_r["sig_port"], trunk_user="u1", trunk_password="pw1",
        trunk_domain="mock.pstn", register=False, quiet=True,
    )
    b2b_r.start()
    s15 = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s15.bind(("127.0.0.1", 0)); s15.settimeout(2.0)
    try:
        p15 = s15.getsockname()[1]
        inv15 = (
            f"INVITE sip:100@127.0.0.1 SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:{p15};branch=z9hG4bKc15\r\n"
            f"From: <sip:s@127.0.0.1>;tag=c15\r\nTo: <sip:100@127.0.0.1>\r\nCall-ID: c15@127.0.0.1\r\n"
            f"CSeq: 1 INVITE\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        s15.sendto(inv15, ("127.0.0.1", b2b_r.actual_pixel_sip_port))
        assert [parse_sip_message(s15.recvfrom(4096)[0])["status"] for _ in range(2)] == [100, 180]
        bye15 = (
            f"BYE sip:100@127.0.0.1 SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:{p15};branch=z9hG4bKb15\r\n"
            f"From: <sip:s@127.0.0.1>;tag=c15\r\nTo: <sip:100@127.0.0.1>\r\nCall-ID: c15@127.0.0.1\r\n"
            f"CSeq: 2 BYE\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        s15.sendto(bye15, ("127.0.0.1", b2b_r.actual_pixel_sip_port))
        assert parse_sip_message(s15.recvfrom(4096)[0])["status"] == 200
        deadline = time.monotonic() + 1.0
        while not mc_r["saw_cancel_match"] and time.monotonic() < deadline:
            time.sleep(0.02)
        assert mc_r["saw_cancel_match"], "Early hangup did not send matching CANCEL to trunk"
    finally:
        s15.close(); b2b_r.stop(); mc_r_close()

    # 15b: carrier 486 reject -> Trunk ACK + Pixel 486
    mc_b, _, mc_b_close = _start_strict_mock_carrier("busy")
    b2b_b = SiloSipTrunkB2BUA(
        bind_ip="127.0.0.1", local_sip_port=0, local_rtp_port=0,
        trunk_host="127.0.0.1", trunk_port=mc_b["sig_port"], trunk_user="u1", trunk_password="pw1",
        trunk_domain="mock.pstn", register=False, quiet=True,
    )
    b2b_b.start()
    s15b = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s15b.bind(("127.0.0.1", 0)); s15b.settimeout(2.0)
    try:
        p15b = s15b.getsockname()[1]
        inv15b = (
            f"INVITE sip:100@127.0.0.1 SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:{p15b};branch=z9hG4bKb15b\r\n"
            f"From: <sip:s@127.0.0.1>;tag=b15b\r\nTo: <sip:100@127.0.0.1>\r\nCall-ID: b15b@127.0.0.1\r\n"
            f"CSeq: 1 INVITE\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        s15b.sendto(inv15b, ("127.0.0.1", b2b_b.actual_pixel_sip_port))
        assert [parse_sip_message(s15b.recvfrom(4096)[0])["status"] for _ in range(2)] == [100, 486]
        deadline = time.monotonic() + 1.0
        while not mc_b["saw_486_ack"] and time.monotonic() < deadline:
            time.sleep(0.02)
        assert mc_b["saw_486_ack"], "Trunk 486 was not ACKed"
    finally:
        s15b.close(); b2b_b.stop(); mc_b_close()

    # 15c: remote trunk BYE -> Trunk 200 OK + Pixel BYE
    mc_e, mc_e_sig, mc_e_close = _start_strict_mock_carrier("remote_bye")
    b2b_e = SiloSipTrunkB2BUA(
        bind_ip="127.0.0.1", local_sip_port=0, local_rtp_port=0,
        trunk_host="127.0.0.1", trunk_port=mc_e["sig_port"], trunk_user="u1", trunk_password="pw1",
        trunk_domain="mock.pstn", register=False, quiet=True,
    )
    b2b_e.start()
    s15e = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s15e.bind(("127.0.0.1", 0)); s15e.settimeout(2.0)
    try:
        p15e = s15e.getsockname()[1]
        inv15e = (
            f"INVITE sip:100@127.0.0.1 SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:{p15e};branch=z9hG4bKe15\r\n"
            f"From: <sip:s@127.0.0.1>;tag=e15\r\nTo: <sip:100@127.0.0.1>\r\nCall-ID: e15@127.0.0.1\r\n"
            f"CSeq: 1 INVITE\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        s15e.sendto(inv15e, ("127.0.0.1", b2b_e.actual_pixel_sip_port))
        assert [parse_sip_message(s15e.recvfrom(4096)[0])["status"] for _ in range(3)] == [100, 180, 200]
        rbye = (
            f"BYE sip:u1@127.0.0.1:{b2b_e.actual_trunk_sip_port} SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{mc_e['sig_port']};branch=z9hG4bKrb15\r\n"
            f"From: <sip:100@mock.pstn>;tag={mc_e['to_tag']}\r\n"
            f"To: {mc_e['active_inv_msg']['headers']['from']}\r\n"
            f"Call-ID: {mc_e['active_inv_msg']['headers']['call-id']}\r\n"
            f"CSeq: 5 BYE\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        mc_e_sig.sendto(rbye, mc_e["active_b2b_addr"])
        p_got = parse_sip_message(s15e.recvfrom(4096)[0])
        assert p_got["method"] == "BYE" and p_got["headers"].get("call-id") == "e15@127.0.0.1"
        deadline = time.monotonic() + 1.0
        while not mc_e["remote_bye_ok"] and time.monotonic() < deadline:
            time.sleep(0.02)
        assert mc_e["remote_bye_ok"], "Remote trunk BYE did not receive 200 OK"
    finally:
        s15e.close(); b2b_e.stop(); mc_e_close()
    tests.append("SiloSipTrunkB2BUA early hangup CANCEL, carrier 486+ACK, and remote BYE -> Pixel BYE")

    # 16. Retransmitted 407 (CSeq: 1) + NAT Via update must preserve Via sent-by & keep CSeq: 2 alive
    sig16 = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); sig16.bind(("127.0.0.1", 0)); sig16.settimeout(0.2)
    med16 = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); med16.bind(("127.0.0.1", 0)); med16.settimeout(0.2)
    s16_state = {
        "stop": threading.Event(),
        "sig_port": sig16.getsockname()[1],
        "med_port": med16.getsockname()[1],
        "orig_via_line": "",
        "orig_branch": "",
        "acks_cseq1": [],
        "saw_inv2": False,
        "stale_407_sent": False,
        "bye_to_tag": "",
        "rtp_rx": 0,
    }
    def _s16_sig():
        while not s16_state["stop"].is_set():
            try:
                data, addr = sig16.recvfrom(4096)
            except socket.timeout:
                continue
            except OSError:
                break
            m = parse_sip_message(data)
            if m["is_response"]:
                continue
            meth = m["method"].upper()
            if meth == "INVITE":
                ah = m["headers"].get("proxy-authorization", "")
                if not ah:
                    via_in = m["headers"].get("via", "")
                    s16_state["orig_via_line"] = via_in
                    bm = re.search(r"branch=([^;\s]+)", via_in)
                    s16_state["orig_branch"] = bm.group(1) if bm else ""
                    # Rewrite Via with received/rport to trigger _learn_nat_from_via!
                    m_nat = dict(m)
                    m_nat["headers"] = dict(m["headers"])
                    m_nat["headers"]["via"] = f"{via_in};received=203.0.113.5;rport=45000"
                    ch = 'Proxy-Authenticate: Digest realm="sip.twilio.com", nonce="n16", qop="auth", algorithm=MD5'
                    r407 = make_sip_response(m_nat, 407, "Proxy Authentication Required", "127.0.0.1", s16_state["sig_port"], to_tag="twtag1", extra_headers=[ch])
                    s16_state["r407_pkt"] = r407
                    s16_state["b2b_addr"] = addr
                    sig16.sendto(r407, addr)
                else:
                    s16_state["saw_inv2"] = True
                    if not s16_state["stale_407_sent"]:
                        s16_state["stale_407_sent"] = True
                        # Inject stale retransmitted 407 for CSeq: 1 AFTER CSeq: 2 arrived!
                        sig16.sendto(s16_state["r407_pkt"], addr)
                    msdp16 = make_sdp_body("127.0.0.1", s16_state["med_port"])
                    sig16.sendto(make_sip_response(m, 183, "Session Progress", "127.0.0.1", s16_state["sig_port"], to_tag="twtag2", sdp_body=msdp16), addr)
                    def _ans16(im=m, a=addr, sb=msdp16):
                        if not s16_state["stop"].is_set():
                            sig16.sendto(make_sip_response(im, 200, "OK", "127.0.0.1", s16_state["sig_port"], to_tag="twtag2", sdp_body=sb), a)
                    tm = threading.Timer(0.08, _ans16); tm.daemon = True; tm.start()
            elif meth == "ACK":
                if m["headers"].get("cseq", "").startswith("1 "):
                    s16_state["acks_cseq1"].append(m["headers"].get("via", ""))
            elif meth == "BYE":
                s16_state["bye_to_tag"] = extract_to_tag(m["headers"].get("to", ""))
                sig16.sendto(make_sip_response(m, 200, "OK", "127.0.0.1", s16_state["sig_port"], to_tag="twtag2"), addr)
    def _s16_med():
        while not s16_state["stop"].is_set():
            try:
                pkt, addr = med16.recvfrom(2048)
            except socket.timeout:
                continue
            except OSError:
                break
            s16_state["rtp_rx"] += 1
            med16.sendto(pkt, addr)
    t16a = threading.Thread(target=_s16_sig, daemon=True)
    t16b = threading.Thread(target=_s16_med, daemon=True)
    t16a.start(); t16b.start()
    b2b16 = SiloSipTrunkB2BUA(
        bind_ip="127.0.0.1", local_sip_port=0, local_rtp_port=0,
        trunk_host="127.0.0.1", trunk_port=s16_state["sig_port"], trunk_user="u1", trunk_password="pw1",
        trunk_domain="mock.twilio.test", register=False, quiet=True,
    )
    b2b16.start()
    p16s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); p16s.bind(("127.0.0.1", 0)); p16s.settimeout(2.0)
    p16r = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); p16r.bind(("127.0.0.1", 0)); p16r.settimeout(2.0)
    try:
        sp16, rp16 = p16s.getsockname()[1], p16r.getsockname()[1]
        sdp16 = make_sdp_body("127.0.0.1", rp16)
        inv16 = (
            f"INVITE sip:+15075551234@127.0.0.1 SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:{sp16};branch=z9hG4bKr16\r\n"
            f"From: <sip:s@127.0.0.1>;tag=r16\r\nTo: <sip:+15075551234@127.0.0.1>\r\nCall-ID: r16@127.0.0.1\r\n"
            f"CSeq: 1 INVITE\r\nContent-Type: application/sdp\r\nContent-Length: {len(sdp16)}\r\n\r\n"
        ).encode("ascii") + sdp16
        p16s.sendto(inv16, ("127.0.0.1", b2b16.actual_pixel_sip_port))
        st16 = []
        tt16 = ""
        for _ in range(3):
            mr = parse_sip_message(p16s.recvfrom(4096)[0])
            st16.append(mr["status"])
            if mr["status"] == 200:
                tt16 = extract_to_tag(mr["headers"].get("to", ""))
        assert st16 == [100, 180, 200], f"Stale 407 killed active call: {st16}"
        assert s16_state["saw_inv2"] and s16_state["stale_407_sent"]
        assert len(s16_state["acks_cseq1"]) >= 2, f"Expected >=2 ACKs for CSeq 1, got {len(s16_state['acks_cseq1'])}"
        orig_sentby = s16_state["orig_via_line"].split(";")[0]
        for av in s16_state["acks_cseq1"]:
            assert av.startswith(orig_sentby) and f"branch={s16_state['orig_branch']}" in av, f"ACK Via mismatch: {av} vs {orig_sentby}"
        pkt16 = build_rtp_packet(1, 160, 0x16161616, make_pcmu_sine_frame(440.0, 0, 160, 12000.0), pt=0)
        p16r.sendto(pkt16, ("127.0.0.1", b2b16.actual_pixel_rtp_port))
        assert parse_rtp_packet(p16r.recvfrom(2048)[0])["seq"] == 1
        assert s16_state["rtp_rx"] >= 1
        bye16 = (
            f"BYE sip:+15075551234@127.0.0.1 SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.1:{sp16};branch=z9hG4bKb16\r\n"
            f"From: <sip:s@127.0.0.1>;tag=r16\r\nTo: <sip:+15075551234@127.0.0.1>;tag={tt16}\r\n"
            f"Call-ID: r16@127.0.0.1\r\nCSeq: 2 BYE\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        p16s.sendto(bye16, ("127.0.0.1", b2b16.actual_pixel_sip_port))
        assert parse_sip_message(p16s.recvfrom(4096)[0])["status"] == 200
        dl16 = time.monotonic() + 1.0
        while not s16_state["bye_to_tag"] and time.monotonic() < dl16:
            time.sleep(0.02)
        assert s16_state["bye_to_tag"] == "twtag2"
    finally:
        p16s.close(); p16r.close(); b2b16.stop()
        s16_state["stop"].set(); t16a.join(timeout=1.0); t16b.join(timeout=1.0)
        sig16.close(); med16.close()
    tests.append("RFC 3261 stale 407 (CSeq: 1) retransmit + NAT Via sent-by preserved on ACK")

    for i, name in enumerate(tests, 1):
        print(f"  [PASS {i}/{len(tests)}] {name}")
    print(f"ALL {len(tests)}/{len(tests)} Silo SIP/RTP sip_gateway.py self-tests PASSED!")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Silo EL2 SIP + RTP (G.711 u-law PCMU) VoIP Echo Server & PSTN Gateway")
    ap.add_argument("--self-test", action="store_true", help="Run full offline loopback SIP+RTP call test")
    ap.add_argument("--echo-server", action="store_true", help="Run live LAN/Wi-Fi 7 SIP+RTP voice echo server")
    ap.add_argument("--bind", default="0.0.0.0", help="Bind IP (default: 0.0.0.0; e.g. 192.168.2.114)")
    ap.add_argument("--port", type=int, default=5060, help="SIP UDP port (default: 5060)")
    ap.add_argument("--rtp-port", type=int, default=5062, help="RTP UDP port (default: 5062)")
    ap.add_argument("--ring-ms", type=int, default=300, help="Simulated ring duration ms before 200 OK (default: 300)")
    ap.add_argument("--mode", choices=("echo", "tone", "bridge"), default="echo", help="RTP media mode (default: echo)")
    ap.add_argument("--tone-hz", type=float, default=440.0, help="Tone frequency Hz for --mode tone (default: 440)")
    ap.add_argument("--greeting-ms", type=int, default=0, help="Optional 440/660 Hz confirmation burst ms on ACK in echo mode (e.g. 600)")
    ap.add_argument("--bridge-peer", help="Optional IP:PORT peer for --mode bridge raw UDP PCMU relay")
    ap.add_argument("--require-auth", action="store_true", help="Require RFC 2617 MD5 Digest Auth on REGISTER and INVITE")
    ap.add_argument("--user", default="", help="Expected SIP auth username for --require-auth")
    ap.add_argument("--password", default="", help="Expected SIP auth password for --require-auth (or set SIP_PASSWORD env)")
    ap.add_argument("--realm", default="silo.local", help="SIP Digest realm for --require-auth (default: silo.local)")
    ap.add_argument("--auth-code", type=int, choices=(401, 407), default=401, help="SIP Digest challenge code: 401 or 407 (default: 401)")
    ap.add_argument("--pixel-ip", help="Optional Pixel Wi-Fi 7 IP: send SIP OPTIONS every 10s so Pixel auto-learns gateway IP/MAC")
    ap.add_argument("--trunk-host", help="Optional PSTN SIP trunk hostname (reads SIP_PASSWORD from env)")
    ap.add_argument("--trunk-port", type=int, default=5060, help="PSTN SIP trunk UDP port (default: 5060)")
    ap.add_argument("--trunk-user", help="PSTN SIP trunk username")
    ap.add_argument("--trunk-domain", default="", help="Optional SIP domain/realm host (defaults to --trunk-host)")
    ap.add_argument("--trunk-caller-id", default="", help="Optional outbound From user / caller ID (defaults to --trunk-user)")
    ap.add_argument("--e164-prefix", default="", help="Optional prefix for 10-digit numbers (e.g. '1' or '+1')")
    ap.add_argument("--no-register", action="store_true", help="Disable SIP REGISTER keepalive (for IP-auth trunks like Twilio)")
    ap.add_argument("--register-expires", type=int, default=120, help="SIP REGISTER Expires seconds (default: 120)")
    ap.add_argument("--public-ip", default="", help="Optional explicit public IP for Via/Contact/SDP (otherwise learned via rport/received)")
    args = ap.parse_args()

    if args.self_test:
        return run_self_test()
    if args.trunk_host:
        if not args.trunk_user:
            ap.error("--trunk-host requires --trunk-user")
        return run_trunk_proxy(
            args.bind,
            args.port,
            args.trunk_host,
            args.trunk_port,
            args.trunk_user,
            local_rtp_port=args.rtp_port,
            trunk_domain=args.trunk_domain,
            caller_id=args.trunk_caller_id,
            e164_prefix=args.e164_prefix,
            register=not args.no_register,
            register_expires=args.register_expires,
            public_ip=args.public_ip,
        )
    if args.echo_server:
        auth_password = args.password or os.environ.get("SIP_PASSWORD", "")
        if args.require_auth and (not args.user or not auth_password):
            ap.error("--require-auth requires --user and --password (or SIP_PASSWORD env)")
        bridge_peer = None
        if args.mode == "bridge":
            if not args.bridge_peer or ":" not in args.bridge_peer:
                ap.error("--mode bridge requires --bridge-peer IP:PORT")
            bhost, bport_s = args.bridge_peer.rsplit(":", 1)
            bridge_peer = (bhost, int(bport_s))
        srv = SiloSipEchoServer(
            bind_ip=args.bind,
            sip_port=args.port,
            rtp_port=args.rtp_port,
            ring_ms=args.ring_ms,
            mode=args.mode,
            tone_hz=args.tone_hz,
            greeting_ms=args.greeting_ms,
            bridge_peer=bridge_peer,
            require_auth=args.require_auth,
            auth_user=args.user,
            auth_password=auth_password,
            auth_realm=args.realm,
            auth_code=args.auth_code,
        )
        srv.start()
        auth_desc = f"auth={args.auth_code} realm={args.realm}" if args.require_auth else "auth=off"
        print(
            f"[SILO SIP] Server live on SIP UDP {args.bind}:{srv.actual_sip_port}, "
            f"RTP UDP {args.bind}:{srv.actual_rtp_port} mode={args.mode} greeting={args.greeting_ms}ms {auth_desc} (Ctrl-C to stop)",
            flush=True,
        )
        last_opt = 0.0
        opt_cseq = 1
        try:
            while True:
                if args.pixel_ip and (time.monotonic() - last_opt) >= 10.0:
                    local_ip = srv._local_ip_for(args.pixel_ip)
                    opt_pkt = (
                        f"OPTIONS sip:s@{args.pixel_ip} SIP/2.0\r\n"
                        f"Via: SIP/2.0/UDP {local_ip}:{srv.actual_sip_port};branch=z9hG4bKopt{opt_cseq}\r\n"
                        f"From: <sip:gw@{local_ip}>;tag=gw5110\r\n"
                        f"To: <sip:s@{args.pixel_ip}>\r\n"
                        f"Call-ID: opt-{opt_cseq}@silo\r\n"
                        f"CSeq: {opt_cseq} OPTIONS\r\n"
                        f"Content-Length: 0\r\n\r\n"
                    ).encode("ascii")
                    srv._send_sip(opt_pkt, (args.pixel_ip, 5060))
                    if opt_cseq == 1:
                        print(f"[SILO SIP] Sent OPTIONS announce to Pixel {args.pixel_ip}:5060 from {local_ip} (every 10s)", flush=True)
                    opt_cseq += 1
                    last_opt = time.monotonic()
                time.sleep(0.5)
        except KeyboardInterrupt:
            print("\n[SILO SIP] Shutting down.")
        finally:
            srv.stop()
        return 0
    ap.print_help()
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
