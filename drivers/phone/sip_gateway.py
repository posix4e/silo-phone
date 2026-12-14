#!/usr/bin/env python3
"""Silo EL2 RFC 3261 SIP + SDP + RFC 3550 RTP (G.711 u-law PCMU) VoIP Gateway.

Zero pip dependencies — uses Python stdlib UDP sockets & hashlib only.
Pairs directly with `drivers/phone/SiloSipPhone.lean` running over untethered Wi-Fi 7 on
Google Pixel 9 Pro XL (`komodo`).

Modes:
  python3 sip_gateway.py --self-test
  python3 sip_gateway.py --echo-server [--bind 0.0.0.0] [--port 5060] [--rtp-port 5062]
  SIP_PASSWORD=... python3 sip_gateway.py --trunk-host sip.example.net --trunk-user myuser
"""
import argparse
import hashlib
import math
import os
import re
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
) -> str:
    """RFC 2617 MD5 SIP Digest Authorization header value."""
    ha1 = hashlib.md5(f"{user}:{realm}:{password}".encode("utf-8")).hexdigest()
    ha2 = hashlib.md5(f"{method}:{uri}".encode("utf-8")).hexdigest()
    resp = hashlib.md5(f"{ha1}:{nonce}:{ha2}".encode("utf-8")).hexdigest()
    return (
        f'Digest username="{user}", realm="{realm}", nonce="{nonce}", '
        f'uri="{uri}", response="{resp}", algorithm=MD5'
    )


def parse_www_authenticate(header_val: str) -> dict:
    out = {}
    for k, v in re.findall(r'(\w+)="([^"]*)"', header_val):
        out[k.lower()] = v
    return out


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
        quiet: bool = False,
    ):
        self.bind_ip = bind_ip
        self.sip_port = sip_port
        self.rtp_port = rtp_port
        self.ring_ms = max(0, ring_ms)
        self.mode = mode
        self.tone_hz = tone_hz
        self.greeting_ms = max(0, greeting_ms)
        self.bridge_peer = bridge_peer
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
        self.rtp_rx_count = 0
        self.rtp_tx_count = 0
        self.last_rtp_ts = 0.0
        self.jitter_ms = 0.0
        self._tx_seq = 1
        self._tx_ts = 160
        self._threads: list[threading.Thread] = []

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
                        extra_headers=["Allow: INVITE, ACK, CANCEL, BYE, OPTIONS"],
                    ),
                    addr,
                )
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
                target_call = None
                for c in self.active_calls.values():
                    if c["peer_rtp"][0] == addr[0] or addr == c["peer_rtp"]:
                        target_call = c
                        break
                if target_call is not None:
                    target_call["rtp_rx"] += 1
                    target_call["peer_rtp"] = addr  # Symmetric RTP (RFC 4961)
                    if peak > target_call["peak_max"]:
                        target_call["peak_max"] = peak
                bridge_target = None
                if self.mode == "bridge" and self.bridge_peer is not None:
                    if addr == self.bridge_peer:
                        if target_call is None and self.active_calls:
                            bridge_target = next(iter(self.active_calls.values()))["peer_rtp"]
                        elif target_call is not None:
                            bridge_target = target_call["peer_rtp"]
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
# Optional PSTN SIP Trunk Proxy (Twilio / VoIP.ms / Telnyx — Env Password Only)
# ============================================================================

def run_trunk_proxy(bind_ip: str, local_port: int, trunk_host: str, trunk_port: int, trunk_user: str) -> int:
    password = os.environ.get("SIP_PASSWORD", "")
    if not password:
        print("ERROR: Set SIP_PASSWORD in environment (never hardcode credentials!).", file=sys.stderr)
        return 1
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind((bind_ip, local_port))
    trunk_ip = socket.gethostbyname(trunk_host)
    print(f"[TRUNK] Silo SIP proxy listening on {bind_ip}:{local_port} -> {trunk_host} ({trunk_ip}:{trunk_port}) user={trunk_user}", flush=True)
    pixel_addr = None
    last_invite_num = "100"
    last_req_raw = b""
    try:
        while True:
            data, addr = sock.recvfrom(4096)
            msg = parse_sip_message(data)
            if addr[0] != trunk_ip:
                pixel_addr = addr
                if msg["method"] == "INVITE":
                    m = re.match(r"sip:([^@]+)@", msg["uri"])
                    last_invite_num = m.group(1) if m else "100"
                    rewritten = data.decode("latin-1").replace(msg["uri"], f"sip:{last_invite_num}@{trunk_host}")
                    last_req_raw = rewritten.encode("latin-1")
                    sock.sendto(last_req_raw, (trunk_ip, trunk_port))
                    print(f"[TRUNK] Pixel -> {trunk_host}: INVITE {last_invite_num}", flush=True)
                else:
                    sock.sendto(data, (trunk_ip, trunk_port))
            else:
                if msg["status"] in (401, 407) and last_req_raw:
                    ch_hdr = msg["headers"].get("proxy-authenticate") or msg["headers"].get("www-authenticate", "")
                    ch = parse_www_authenticate(ch_hdr)
                    if "realm" in ch and "nonce" in ch:
                        uri = f"sip:{last_invite_num}@{trunk_host}"
                        auth_val = compute_digest_auth(trunk_user, password, ch["realm"], ch["nonce"], "INVITE", uri)
                        hdr_name = "Proxy-Authorization" if msg["status"] == 407 else "Authorization"
                        authed = last_req_raw.decode("latin-1").replace("\r\n\r\n", f"\r\n{hdr_name}: {auth_val}\r\n\r\n", 1)
                        sock.sendto(authed.encode("latin-1"), (trunk_ip, trunk_port))
                        print(f"[TRUNK] Responded to {msg['status']} Digest challenge for {last_invite_num}", flush=True)
                        continue
                if pixel_addr is not None:
                    sock.sendto(data, pixel_addr)
                    print(f"[TRUNK] {trunk_host} -> Pixel: {msg['start']}", flush=True)
    except KeyboardInterrupt:
        print("\n[TRUNK] Stopped.")
    finally:
        sock.close()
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

    # 2. RFC 2617 Digest auth helper
    auth = compute_digest_auth("alice", "secret", "sip.test", "abcdef12", "INVITE", "sip:+17875551234@sip.test")
    assert 'username="alice"' in auth and 'realm="sip.test"' in auth and 'response="' in auth
    tests.append("RFC 2617 SIP MD5 Digest authentication header generation")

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
    ap.add_argument("--pixel-ip", help="Optional Pixel Wi-Fi 7 IP: send SIP OPTIONS every 10s so Pixel auto-learns gateway IP/MAC")
    ap.add_argument("--trunk-host", help="Optional PSTN SIP trunk hostname (reads SIP_PASSWORD from env)")
    ap.add_argument("--trunk-port", type=int, default=5060, help="PSTN SIP trunk UDP port (default: 5060)")
    ap.add_argument("--trunk-user", help="PSTN SIP trunk username")
    args = ap.parse_args()

    if args.self_test:
        return run_self_test()
    if args.trunk_host:
        if not args.trunk_user:
            ap.error("--trunk-host requires --trunk-user")
        return run_trunk_proxy(args.bind, args.port, args.trunk_host, args.trunk_port, args.trunk_user)
    if args.echo_server:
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
        )
        srv.start()
        print(
            f"[SILO SIP] Server live on SIP UDP {args.bind}:{srv.actual_sip_port}, "
            f"RTP UDP {args.bind}:{srv.actual_rtp_port} mode={args.mode} greeting={args.greeting_ms}ms (Ctrl-C to stop)",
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
