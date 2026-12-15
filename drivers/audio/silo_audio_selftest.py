#!/usr/bin/env python3
"""Silo EL2 Automated Acoustic & SIP/RTP Audio Self-Test Harness (stdlib only).

Zero pip dependencies, zero TCC microphone permissions (never records from Mac mic;
uses `/usr/bin/afplay` for speaker playback and receives Pixel uplink over isolated
ephemeral UDP SIP/RTP sockets without touching ports 5060/5062 or any live daemon).

Modes:
  PYTHONDONTWRITEBYTECODE=1 python3 drivers/audio/silo_audio_selftest.py --self-test
  PYTHONDONTWRITEBYTECODE=1 python3 drivers/audio/silo_audio_selftest.py --test dmic-acoustic --pixel-ip <IP>
  PYTHONDONTWRITEBYTECODE=1 python3 drivers/audio/silo_audio_selftest.py --test spk-voip-loopback --pixel-ip <IP>
  PYTHONDONTWRITEBYTECODE=1 python3 drivers/audio/silo_audio_selftest.py --test ondevice-chime
"""
import argparse
import math
import os
import random
import re
import secrets
import socket
import struct
import subprocess
import sys
import tempfile
import time
import wave

# ============================================================================
# ITU-T G.711 u-law Helpers (Bit-Exact Parity With SiloSipPhone.lean)
# ============================================================================

ULAW_BIAS = 0x84
ULAW_CLIP = 32635
RTP_PT_PCMU = 0
RTP_SAMPLE_RATE = 8000
RTP_FRAME_SAMPLES = 160  # 20 ms @ 8 kHz


def _to_s16(val: int) -> int:
    v = val & 0xFFFF
    return v - 0x10000 if (v & 0x8000) else v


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
    return -mag if is_neg else mag


def decode_pcmu_bytes(payload: bytes) -> list[int]:
    return [ulaw_decode(b) for b in payload]


def encode_pcmu_sine(freq_hz: float, sample_offset: int, samples: int = RTP_FRAME_SAMPLES, dbfs: float = -3.0) -> bytes:
    amp = 32767.0 * (10.0 ** (dbfs / 20.0))
    return bytes(
        ulaw_encode(int(round(amp * math.sin(2.0 * math.pi * freq_hz * (sample_offset + i) / RTP_SAMPLE_RATE))))
        for i in range(samples)
    )


# ============================================================================
# Pure-Python DSP Helpers (Goertzel, RMS/Peak, Tone SNR, Dominant Freq, WAV)
# ============================================================================

def goertzel_power(samples: list[int] | list[float], fs: float, target_hz: float) -> float:
    """Normalized Goertzel power at target_hz (pure sine of amp A yields ~A^2)."""
    n = len(samples)
    if n == 0 or fs <= 0.0 or target_hz <= 0.0 or target_hz >= fs * 0.5:
        return 0.0
    omega = 2.0 * math.pi * target_hz / fs
    coeff = 2.0 * math.cos(omega)
    s_prev = 0.0
    s_prev2 = 0.0
    for x in samples:
        s = x + coeff * s_prev - s_prev2
        s_prev2 = s_prev
        s_prev = s
    mag2 = s_prev2 * s_prev2 + s_prev * s_prev - coeff * s_prev * s_prev2
    return max(0.0, mag2 / (n * n * 0.25))


def rms_and_peak(samples: list[int] | list[float]) -> tuple[float, int]:
    if not samples:
        return 0.0, 0
    sum_sq = 0.0
    peak = 0
    for x in samples:
        sum_sq += float(x) * float(x)
        ax = int(abs(x))
        if ax > peak:
            peak = ax
    return math.sqrt(sum_sq / len(samples)), peak


def _hann_centered(samples: list[int] | list[float]) -> list[float]:
    n = len(samples)
    if n == 0:
        return []
    mean_v = sum(samples) / n
    if n == 1:
        return [samples[0] - mean_v]
    denom = float(n - 1)
    # Scale by 2.0 to preserve sine amplitude (mean of Hann window is 0.5)
    return [
        (samples[i] - mean_v) * (1.0 - math.cos(2.0 * math.pi * i / denom))
        for i in range(n)
    ]


def tone_snr_db(
    samples: list[int] | list[float],
    fs: float,
    target_hz: float,
    f_min: float = 100.0,
    f_max: float = 3500.0,
    step_hz: float = 20.0,
    guard_hz: float = 60.0,
) -> float:
    """Estimate narrowband tone SNR (dB) over mean out-of-band Goertzel noise floor."""
    if not samples or fs <= 0.0:
        return 0.0
    windowed = _hann_centered(samples)
    sig = goertzel_power(windowed, fs, target_hz)
    if sig <= 1e-6:
        return 0.0
    nyq = fs * 0.5 - step_hz
    hi = min(f_max, nyq)
    noise_bins: list[float] = []
    freq = f_min
    while freq <= hi + 1e-9:
        if abs(freq - target_hz) > guard_hz:
            noise_bins.append(goertzel_power(windowed, fs, freq))
        freq += step_hz
    if not noise_bins:
        return 0.0
    floor = max(1e-9, sum(noise_bins) / len(noise_bins))
    if sig <= floor:
        return 0.0
    return 10.0 * math.log10(sig / floor)


def dominant_freq_hz(
    samples: list[int] | list[float],
    fs: float,
    f_min: float = 100.0,
    f_max: float = 3500.0,
    step_hz: float = 20.0,
) -> tuple[float, float]:
    """Return (dominant_hz, normalized_power) across [f_min, f_max] in step_hz increments."""
    if not samples or fs <= 0.0:
        return 0.0, 0.0
    windowed = _hann_centered(samples)
    nyq = fs * 0.5 - step_hz
    hi = min(f_max, nyq)
    best_hz = 0.0
    best_pwr = 0.0
    freq = f_min
    while freq <= hi + 1e-9:
        p = goertzel_power(windowed, fs, freq)
        if p > best_pwr:
            best_pwr = p
            best_hz = freq
        freq += step_hz
    return best_hz, best_pwr


def write_sine_wav(path: str, freq_hz: float, duration_sec: float, fs: int = 48000, dbfs: float = -3.0) -> int:
    """Write a mono 16-bit PCM WAV sine wave for `/usr/bin/afplay`. Returns sample count."""
    n = max(1, int(round(fs * duration_sec)))
    amp = 32767.0 * (10.0 ** (dbfs / 20.0))
    fade = min(n // 20, max(1, fs // 100))  # 10 ms soft edge prevents speaker click
    buf = bytearray(n * 2)
    for i in range(n):
        env = 1.0
        if i < fade:
            env = i / float(fade)
        elif i >= n - fade:
            env = (n - 1 - i) / float(fade)
        s = int(round(amp * env * math.sin(2.0 * math.pi * freq_hz * i / fs)))
        s = max(-32768, min(32767, s))
        struct.pack_into("<h", buf, i * 2, s)
    with wave.open(path, "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(fs)
        wf.writeframes(bytes(buf))
    return n


# ============================================================================
# Standalone RFC 3261 SIP + RFC 3550 RTP Helpers (Ephemeral Socket Safe)
# ============================================================================

def build_rtp_packet(seq: int, ts: int, ssrc: int, payload: bytes, pt: int = RTP_PT_PCMU) -> bytes:
    return struct.pack(">BBHII", 0x80, pt & 0x7F, seq & 0xFFFF, ts & 0xFFFFFFFF, ssrc & 0xFFFFFFFF) + payload


def parse_rtp_packet(data: bytes) -> dict:
    if len(data) < 12:
        raise ValueError(f"Short RTP packet ({len(data)} B)")
    b0, b1, seq, ts, ssrc = struct.unpack_from(">BBHII", data, 0)
    if (b0 >> 6) != 2:
        raise ValueError(f"Unsupported RTP version {b0 >> 6}")
    pay_off = 12 + (b0 & 0x0F) * 4
    if b0 & 0x10:
        if pay_off + 4 > len(data):
            raise ValueError("Truncated RTP extension header")
        ext_words = struct.unpack_from(">H", data, pay_off + 2)[0]
        pay_off += 4 + ext_words * 4
    if pay_off > len(data):
        raise ValueError("Truncated RTP payload")
    return {"pt": b1 & 0x7F, "seq": seq, "ts": ts, "ssrc": ssrc, "payload": data[pay_off:]}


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
    headers: dict[str, str] = {}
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
        method = parts[0].upper() if parts else ""
        uri = parts[1] if len(parts) > 1 else ""
    sdp_audio_port = 0
    for sl in body.splitlines():
        sl = sl.strip()
        if sl.startswith("m=audio "):
            toks = sl.split()
            if len(toks) >= 2 and toks[1].isdigit():
                sdp_audio_port = int(toks[1])
    return {
        "start": start,
        "is_response": is_resp,
        "method": method,
        "uri": uri,
        "status": status,
        "headers": headers,
        "body": body,
        "sdp_audio_port": sdp_audio_port,
    }


def extract_tag(hdr: str) -> str:
    m = re.search(r";\s*tag=([^;\s>]+)", hdr or "", re.IGNORECASE)
    return m.group(1) if m else ""


def _fmt_host_port(host: str, port: int) -> str:
    return host if port == 5060 else f"{host}:{port}"


def make_sdp_body(local_ip: str, rtp_port: int) -> bytes:
    return (
        "v=0\r\n"
        f"o=- 0 0 IN IP4 {local_ip}\r\n"
        "s=-\r\n"
        f"c=IN IP4 {local_ip}\r\n"
        "t=0 0\r\n"
        f"m=audio {rtp_port} RTP/AVP 0\r\n"
        "a=rtpmap:0 PCMU/8000\r\n"
    ).encode("ascii")


def build_compact_invite(
    local_ip: str,
    local_sip_port: int,
    local_rtp_port: int,
    peer_ip: str,
    peer_sip_port: int,
    call_id: str,
    from_tag: str,
    branch: str,
    caller_user: str = "selftest",
    to_user: str = "pixel",
) -> bytes:
    sdp = make_sdp_body(local_ip, local_rtp_port)
    l_hp = _fmt_host_port(local_ip, local_sip_port)
    p_hp = _fmt_host_port(peer_ip, peer_sip_port)
    lines = [
        f"INVITE sip:{to_user}@{p_hp} SIP/2.0",
        f"Via: SIP/2.0/UDP {l_hp};branch={branch}",
        f"From: <sip:{caller_user}@{local_ip}>;tag={from_tag}",
        f"To: <sip:{to_user}@{peer_ip}>",
        f"Call-ID: {call_id}",
        "CSeq: 1 INVITE",
        f"Contact: <sip:gw@{l_hp}>",
        "Content-Type: application/sdp",
        f"Content-Length: {len(sdp)}",
    ]
    return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii") + sdp


def build_ack(
    local_ip: str,
    local_sip_port: int,
    peer_ip: str,
    peer_sip_port: int,
    call_id: str,
    from_tag: str,
    to_tag: str,
    caller_user: str = "selftest",
    to_user: str = "pixel",
) -> bytes:
    l_hp = _fmt_host_port(local_ip, local_sip_port)
    p_hp = _fmt_host_port(peer_ip, peer_sip_port)
    to_hdr = f"<sip:{to_user}@{peer_ip}>" + (f";tag={to_tag}" if to_tag else "")
    lines = [
        f"ACK sip:{to_user}@{p_hp} SIP/2.0",
        f"Via: SIP/2.0/UDP {l_hp};branch=z9hG4bKa{secrets.token_hex(3)}",
        f"From: <sip:{caller_user}@{local_ip}>;tag={from_tag}",
        f"To: {to_hdr}",
        f"Call-ID: {call_id}",
        "CSeq: 1 ACK",
        "Content-Length: 0",
    ]
    return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii")


def build_bye(
    local_ip: str,
    local_sip_port: int,
    peer_ip: str,
    peer_sip_port: int,
    call_id: str,
    from_tag: str,
    to_tag: str,
    caller_user: str = "selftest",
    to_user: str = "pixel",
    cseq: int = 2,
) -> bytes:
    l_hp = _fmt_host_port(local_ip, local_sip_port)
    p_hp = _fmt_host_port(peer_ip, peer_sip_port)
    to_hdr = f"<sip:{to_user}@{peer_ip}>" + (f";tag={to_tag}" if to_tag else "")
    lines = [
        f"BYE sip:{to_user}@{p_hp} SIP/2.0",
        f"Via: SIP/2.0/UDP {l_hp};branch=z9hG4bKb{secrets.token_hex(3)}",
        f"From: <sip:{caller_user}@{local_ip}>;tag={from_tag}",
        f"To: {to_hdr}",
        f"Call-ID: {call_id}",
        f"CSeq: {cseq} BYE",
        "Content-Length: 0",
    ]
    return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii")


def build_ok_for_request(req: dict, local_ip: str, local_sip_port: int, to_tag: str = "st1") -> bytes:
    h = req["headers"]
    to_hdr = h.get("to", f"<sip:gw@{local_ip}>")
    if ";tag=" not in to_hdr.lower():
        to_hdr = f"{to_hdr};tag={to_tag}"
    lines = [
        "SIP/2.0 200 OK",
        f"Via: {h.get('via', f'SIP/2.0/UDP {local_ip}:{local_sip_port}')}",
        f"From: {h.get('from', f'<sip:pixel@{local_ip}>')}",
        f"To: {to_hdr}",
        f"Call-ID: {h.get('call-id', 'unknown')}",
        f"CSeq: {h.get('cseq', '2 BYE')}",
        "Content-Length: 0",
    ]
    return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii")


def verify_pixel_bye(msg: dict, inv_call_id: str, inv_from_tag: str, px_to_tag: str) -> tuple[bool, str]:
    """Validate RFC 3261 dialog swap on Pixel-initiated BYE."""
    if msg.get("is_response") or msg.get("method") != "BYE":
        return False, "not_bye_request"
    h = msg.get("headers", {})
    if h.get("call-id", "") != inv_call_id:
        return False, "call_id_mismatch"
    if h.get("cseq", "").strip().upper() != "2 BYE":
        return False, f"unexpected_cseq:{h.get('cseq', '')}"
    bye_from_tag = extract_tag(h.get("from", ""))
    bye_to_tag = extract_tag(h.get("to", ""))
    if px_to_tag and bye_from_tag != px_to_tag:
        return False, "from_tag_mismatch"
    if inv_from_tag and bye_to_tag != inv_from_tag:
        return False, "to_tag_mismatch"
    return True, "ok"


def parse_ondevice_chime_output(text: str) -> dict:
    """Parse `ACOUSTIC LOOPBACK: ...` output from USB-C command `'A'`."""
    m = re.search(
        r"ACOUSTIC LOOPBACK:\s*basePeak=(\d+)\s+base750=(\d+)\s+"
        r"actPeak=(\d+)\s+act750=(\d+)\s+ratioX10=(\d+)\s+"
        r"muteL=(0x[0-9a-fA-F]+/0x[0-9a-fA-F]+)\s+muteR=(0x[0-9a-fA-F]+/0x[0-9a-fA-F]+)",
        text,
    )
    if not m:
        return {"found": False, "passed": False, "reason": "missing_acoustic_loopback_line"}
    base_peak = int(m.group(1))
    base_750 = int(m.group(2))
    act_peak = int(m.group(3))
    act_750 = int(m.group(4))
    ratio_x10 = int(m.group(5))
    mute_l = m.group(6).lower()
    mute_r = m.group(7).lower()
    remuted = (mute_l == "0xa678/0x10" and mute_r == "0xa678/0x10")
    passed = remuted and ratio_x10 >= 40 and act_peak >= 250
    return {
        "found": True,
        "basePeak": base_peak,
        "base750": base_750,
        "actPeak": act_peak,
        "act750": act_750,
        "ratioX10": ratio_x10,
        "muteL": mute_l,
        "muteR": mute_r,
        "remuted": remuted,
        "passed": passed,
    }


def _detect_local_ip_for(peer_ip: str) -> str:
    if peer_ip.startswith("127."):
        return "127.0.0.1"
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect((peer_ip, 5060))
        return s.getsockname()[0]
    except OSError:
        return "127.0.0.1"
    finally:
        s.close()


def _default_silo_ctl_path() -> str:
    here = os.path.dirname(os.path.abspath(__file__))
    return os.path.normpath(os.path.join(here, "..", "usb", "silo_ctl.py"))


def _silo_ctl_send(chars: str, silo_ctl: str, timeout_sec: float = 15.0) -> tuple[int, str]:
    proc = subprocess.run(
        [sys.executable, silo_ctl, "send", chars],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        timeout=timeout_sec,
        check=False,
    )
    return proc.returncode, proc.stdout or ""


# ============================================================================
# Live Automated Ephemeral SIP/RTP Acoustic Tests
# ============================================================================

def _stream_and_record(
    rtp_sock: socket.socket,
    dst_rtp: tuple[str, int],
    duration_sec: float,
    tx_tone_hz: float,
    tx_dbfs: float,
    sample_offset_start: int,
    seq_start: int,
    ssrc: int,
) -> tuple[list[int], int, int, int, int]:
    """Stream 20 ms PCMU frames (silence when tx_tone_hz <= 0) and capture Pixel uplink PCM16."""
    rx_samples: list[int] = []
    rx_pkts = 0
    tx_pkts = 0
    seq = seq_start
    sample_off = sample_offset_start
    silence_pay = bytes([0xFF]) * RTP_FRAME_SAMPLES
    t0 = time.monotonic()
    next_tx = t0
    deadline = t0 + duration_sec
    rtp_sock.settimeout(0.015)

    while True:
        now = time.monotonic()
        if now >= deadline:
            break
        while now >= next_tx and next_tx < deadline:
            pay = (
                encode_pcmu_sine(tx_tone_hz, sample_off, RTP_FRAME_SAMPLES, dbfs=tx_dbfs)
                if tx_tone_hz > 0.0
                else silence_pay
            )
            pkt = build_rtp_packet(seq, sample_off, ssrc, pay, pt=RTP_PT_PCMU)
            try:
                rtp_sock.sendto(pkt, dst_rtp)
                tx_pkts += 1
            except OSError:
                pass
            seq = (seq + 1) & 0xFFFF
            sample_off = (sample_off + RTP_FRAME_SAMPLES) & 0xFFFFFFFF
            next_tx += 0.020
            now = time.monotonic()
        try:
            data, _ = rtp_sock.recvfrom(2048)
        except socket.timeout:
            continue
        except OSError:
            break
        try:
            rp = parse_rtp_packet(data)
        except ValueError:
            continue
        if rp["pt"] == RTP_PT_PCMU and rp["payload"]:
            rx_pkts += 1
            rx_samples.extend(decode_pcmu_bytes(rp["payload"]))

    return rx_samples, rx_pkts, tx_pkts, seq, sample_off


def _run_ephemeral_acoustic_call(
    mode: str,
    pixel_ip: str,
    pixel_sip_port: int,
    tone_hz: float,
    baseline_sec: float,
    tone_sec: float,
    silo_ctl: str,
    dbfs: float = -3.0,
) -> int:
    local_ip = _detect_local_ip_for(pixel_ip)
    sip_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sip_sock.bind(("0.0.0.0", 0))
    sip_sock.settimeout(3.0)
    rtp_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    rtp_sock.bind(("0.0.0.0", 0))
    rtp_sock.settimeout(0.05)

    local_sip_port = sip_sock.getsockname()[1]
    local_rtp_port = rtp_sock.getsockname()[1]
    call_id = f"{secrets.token_hex(4)}@{local_ip}"
    from_tag = secrets.token_hex(2)
    branch = f"z9hG4bK{secrets.token_hex(4)}"
    ssrc = int.from_bytes(secrets.token_bytes(4), "big")
    wav_path = ""
    afplay_proc: subprocess.Popen | None = None
    answered = False
    px_to_tag = ""

    try:
        inv = build_compact_invite(
            local_ip, local_sip_port, local_rtp_port,
            pixel_ip, pixel_sip_port, call_id, from_tag, branch,
        )
        sip_sock.sendto(inv, (pixel_ip, pixel_sip_port))
        print(f"[ACOUSTIC] mode={mode} INVITE sent ({len(inv) + 42}B Eth, ephem SIP={local_sip_port} RTP={local_rtp_port})", flush=True)

        # Wait for 180 Ringing (ignore 100 Trying)
        dl = time.monotonic() + 4.0
        saw_180 = False
        while time.monotonic() < dl:
            try:
                raw, _ = sip_sock.recvfrom(4096)
            except socket.timeout:
                continue
            try:
                m = parse_sip_message(raw)
            except ValueError:
                continue
            if m["is_response"] and m["headers"].get("call-id") == call_id:
                if m["status"] == 180:
                    saw_180 = True
                    px_to_tag = extract_tag(m["headers"].get("to", ""))
                    break
                if m["status"] >= 400:
                    print(f"[ACOUSTIC] FAIL: INVITE rejected status={m['status']}", flush=True)
                    return 1
        if not saw_180:
            print("[ACOUSTIC] FAIL: timed out waiting for 180 Ringing", flush=True)
            return 1

        rc_ans, _ = _silo_ctl_send("J", silo_ctl)
        if rc_ans != 0:
            print(f"[ACOUSTIC] FAIL: silo_ctl send J exited rc={rc_ans}", flush=True)
            return 1

        # Wait for 200 OK
        dl = time.monotonic() + 4.0
        pixel_rtp_port = 0
        while time.monotonic() < dl:
            try:
                raw, _ = sip_sock.recvfrom(4096)
            except socket.timeout:
                continue
            try:
                m = parse_sip_message(raw)
            except ValueError:
                continue
            if m["is_response"] and m["headers"].get("call-id") == call_id and m["status"] == 200:
                px_to_tag = extract_tag(m["headers"].get("to", "")) or px_to_tag
                pixel_rtp_port = m["sdp_audio_port"] or 5062
                answered = True
                break
        if not answered:
            print("[ACOUSTIC] FAIL: timed out waiting for 200 OK after 'J'", flush=True)
            return 1

        ack = build_ack(
            local_ip, local_sip_port, pixel_ip, pixel_sip_port,
            call_id, from_tag, px_to_tag,
        )
        sip_sock.sendto(ack, (pixel_ip, pixel_sip_port))
        dst_rtp = (pixel_ip, pixel_rtp_port)

        # Phase A: quiet baseline
        base_samples, base_rx, base_tx, seq, sample_off = _stream_and_record(
            rtp_sock, dst_rtp, baseline_sec, tx_tone_hz=0.0, tx_dbfs=dbfs,
            sample_offset_start=0, seq_start=1, ssrc=ssrc,
        )
        base_rms, base_peak = rms_and_peak(base_samples)
        base_snr = tone_snr_db(base_samples, RTP_SAMPLE_RATE, tone_hz)

        # Phase B: acoustic stimulus (Mac afplay OR VoIP downlink tone)
        if mode == "dmic-acoustic":
            fd, wav_path = tempfile.mkstemp(prefix="silo_tone_", suffix=".wav")
            os.close(fd)
            write_sine_wav(wav_path, tone_hz, tone_sec + 0.3, fs=48000, dbfs=dbfs)
            afplay_proc = subprocess.Popen(
                ["/usr/bin/afplay", wav_path],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            dl_tone_hz = 0.0
        else:
            dl_tone_hz = tone_hz

        tone_samples, tone_rx, tone_tx, seq, sample_off = _stream_and_record(
            rtp_sock, dst_rtp, tone_sec, tx_tone_hz=dl_tone_hz, tx_dbfs=dbfs,
            sample_offset_start=sample_off, seq_start=seq, ssrc=ssrc,
        )
        if afplay_proc is not None:
            try:
                afplay_proc.terminate()
                afplay_proc.wait(timeout=2.0)
            except (OSError, subprocess.TimeoutExpired):
                pass
            afplay_proc = None

        tone_rms, tone_peak = rms_and_peak(tone_samples)
        tone_snr = tone_snr_db(tone_samples, RTP_SAMPLE_RATE, tone_hz)
        dom_hz, _ = dominant_freq_hz(tone_samples, RTP_SAMPLE_RATE)

        # Phase C: hangup via USB-C 'j' and verify Pixel-initiated BYE
        _silo_ctl_send("j", silo_ctl)
        answered = False
        bye_ok = False
        bye_reason = "timeout"
        dl = time.monotonic() + 3.0
        sip_sock.settimeout(0.25)
        while time.monotonic() < dl:
            try:
                raw, addr = sip_sock.recvfrom(4096)
            except socket.timeout:
                continue
            try:
                m = parse_sip_message(raw)
            except ValueError:
                continue
            if not m["is_response"] and m["method"] == "BYE":
                bye_ok, bye_reason = verify_pixel_bye(m, call_id, from_tag, px_to_tag)
                sip_sock.sendto(build_ok_for_request(m, local_ip, local_sip_port, to_tag=from_tag), addr)
                break
        if not bye_ok:
            # Clean fallback teardown so Pixel does not linger in IN_CALL
            sip_sock.sendto(
                build_bye(local_ip, local_sip_port, pixel_ip, pixel_sip_port, call_id, from_tag, px_to_tag),
                (pixel_ip, pixel_sip_port),
            )

        passed = (tone_snr >= 12.0) and (tone_peak >= 250) and bye_ok
        verdict = "PASS" if passed else "FAIL"
        print(
            f"[ACOUSTIC] {verdict} mode={mode} target_hz={tone_hz:.0f} "
            f"base_rms={base_rms:.1f} base_peak={base_peak} base_snr_db={base_snr:.1f} "
            f"tone_rms={tone_rms:.1f} tone_peak={tone_peak} tone_snr_db={tone_snr:.1f} "
            f"dom_hz={dom_hz:.0f} rx_pkts={base_rx + tone_rx} tx_pkts={base_tx + tone_tx} "
            f"bye_ok={bye_ok} ({bye_reason})",
            flush=True,
        )
        return 0 if passed else 1
    finally:
        if afplay_proc is not None:
            try:
                afplay_proc.terminate()
                afplay_proc.wait(timeout=1.0)
            except (OSError, subprocess.TimeoutExpired):
                pass
        if wav_path and os.path.exists(wav_path):
            try:
                os.unlink(wav_path)
            except OSError:
                pass
        if answered:
            try:
                sip_sock.sendto(
                    build_bye(local_ip, local_sip_port, pixel_ip, pixel_sip_port, call_id, from_tag, px_to_tag),
                    (pixel_ip, pixel_sip_port),
                )
            except OSError:
                pass
        sip_sock.close()
        rtp_sock.close()


def _run_ondevice_chime_test(silo_ctl: str) -> int:
    rc, out = _silo_ctl_send("A", silo_ctl, timeout_sec=25.0)
    parsed = parse_ondevice_chime_output(out)
    if rc != 0 or not parsed["found"]:
        print(f"[ONDEVICE] FAIL rc={rc} reason={parsed.get('reason', 'usb_err')}", flush=True)
        return 1
    verdict = "PASS" if parsed["passed"] else "FAIL"
    print(
        f"[ONDEVICE] {verdict} basePeak={parsed['basePeak']} base750={parsed['base750']} "
        f"actPeak={parsed['actPeak']} act750={parsed['act750']} ratioX10={parsed['ratioX10']} "
        f"muteL={parsed['muteL']} muteR={parsed['muteR']} remuted={parsed['remuted']}",
        flush=True,
    )
    return 0 if parsed["passed"] else 1


# ============================================================================
# Offline Self-Test (>= 8/8 PASS, Zero Hardware, Zero Audio Playback)
# ============================================================================

def run_self_test() -> int:
    passed: list[str] = []

    # 1. G.711 u-law encode/decode symmetry & accuracy
    assert ulaw_encode(0) == 0xFF and ulaw_decode(0xFF) == 0
    for amp in (256, 1024, 4096, 8192, 16384):
        up = ulaw_encode(amp)
        un = ulaw_encode((-amp) & 0xFFFF)
        assert (up ^ un) == 0x80
        dp = ulaw_decode(up)
        dn = ulaw_decode(un)
        assert dp == -dn and abs(dp - amp) <= max(32, amp // 16)
    passed.append("G.711 u-law encode/decode symmetry & accuracy")

    # 2. Goertzel frequency discrimination at 880 Hz and 750 Hz
    fs = RTP_SAMPLE_RATE
    sine_880 = [int(round(12000.0 * math.sin(2.0 * math.pi * 880.0 * i / fs))) for i in range(fs)]
    p880 = goertzel_power(sine_880, fs, 880.0)
    assert p880 > 1.3e8
    for off_hz in (440.0, 750.0, 1200.0, 2000.0):
        assert goertzel_power(sine_880, fs, off_hz) < p880 * 1e-4
    passed.append("Goertzel narrowband peak discrimination (880 Hz vs off-band)")

    # 3. Pure sine SNR >= +25 dB and exact dominant frequency sweep
    snr_880 = tone_snr_db(sine_880, fs, 880.0)
    dom_880, _ = dominant_freq_hz(sine_880, fs)
    assert snr_880 >= 25.0 and dom_880 == 880.0, f"snr={snr_880:.2f} dom={dom_880}"
    sine_750_u = decode_pcmu_bytes(encode_pcmu_sine(750.0, 0, fs, dbfs=-3.0))
    snr_750 = tone_snr_db(sine_750_u, fs, 750.0)
    dom_750, _ = dominant_freq_hz(sine_750_u, fs)
    assert snr_750 >= 25.0 and abs(dom_750 - 750.0) <= 10.0, f"snr750={snr_750:.2f} dom={dom_750}"
    passed.append("Pure sine SNR >= +25 dB & dominant freq (880 Hz & u-law 750 Hz)")

    # 4. Noisy sine SNR remains strong (>= +12 dB)
    rng = random.Random(5110)
    noisy_880 = [
        max(-32767, min(32767, int(round(3000.0 * math.sin(2.0 * math.pi * 880.0 * i / fs) + rng.gauss(0.0, 1200.0)))))
        for i in range(fs)
    ]
    snr_noisy = tone_snr_db(noisy_880, fs, 880.0)
    dom_noisy, _ = dominant_freq_hz(noisy_880, fs)
    assert snr_noisy >= 12.0 and dom_noisy == 880.0, f"noisy snr={snr_noisy:.2f} dom={dom_noisy}"
    passed.append("Noisy sine SNR >= +12 dB & dominant freq recovery")

    # 5. Flat silence & DC bias yield < 3 dB; pure white noise yields < 12 dB
    silence = [0] * fs
    dc_bias = [32] * fs
    assert rms_and_peak(silence) == (0.0, 0)
    assert tone_snr_db(silence, fs, 880.0) < 3.0
    assert tone_snr_db(dc_bias, fs, 880.0) < 3.0
    white = [int(round(rng.gauss(0.0, 800.0))) for _ in range(fs)]
    assert tone_snr_db(white, fs, 880.0) < 12.0
    passed.append("Silence/DC bias < 3 dB SNR & white noise < 12 dB SNR")

    # 6. WAV generator produces valid mono 16-bit 48 kHz RIFF/WAVE at -3 dBFS
    fd, tmp_wav = tempfile.mkstemp(prefix="silo_selftest_", suffix=".wav")
    os.close(fd)
    try:
        cnt = write_sine_wav(tmp_wav, 880.0, 0.1, fs=48000, dbfs=-3.0)
        assert cnt == 4800
        with wave.open(tmp_wav, "rb") as wf:
            assert wf.getnchannels() == 1 and wf.getsampwidth() == 2 and wf.getframerate() == 48000
            raw = wf.readframes(wf.getnframes())
        samples = [struct.unpack_from("<h", raw, i * 2)[0] for i in range(cnt)]
        _, pk = rms_and_peak(samples)
        assert 22500 <= pk <= 23300, f"unexpected -3 dBFS peak={pk}"
    finally:
        if os.path.exists(tmp_wav):
            os.unlink(tmp_wav)
    passed.append("WAV generator valid RIFF/WAVE 48 kHz mono 16-bit at -3 dBFS")

    # 7. RTP packet framing round-trip + malformed packet rejection
    pay = encode_pcmu_sine(880.0, 0, RTP_FRAME_SAMPLES, dbfs=-3.0)
    pkt = build_rtp_packet(42, 6720, 0xCAFEBABE, pay, pt=RTP_PT_PCMU)
    rp = parse_rtp_packet(pkt)
    assert rp["pt"] == 0 and rp["seq"] == 42 and rp["ts"] == 6720 and rp["ssrc"] == 0xCAFEBABE
    assert rp["payload"] == pay
    for bad in (b"\x80\x00", b"\x40\x00" + b"\x00" * 16):
        try:
            parse_rtp_packet(bad)
            raise AssertionError("Expected ValueError on malformed RTP")
        except ValueError:
            pass
    passed.append("RTP PCMU framing round-trip & malformed packet rejection")

    # 8. Compact SIP INVITE (<= 512 B Eth), ACK, 200 OK, and verify_pixel_bye checks
    inv = build_compact_invite("192.0.2.10", 54321, 54322, "192.0.2.20", 5060, "deadbeef@192.0.2.10", "aa11", "z9hG4bK1234")
    assert len(inv) + 42 <= 512, f"Compact INVITE too large: {len(inv) + 42} B Eth"
    mi = parse_sip_message(inv)
    assert mi["method"] == "INVITE" and mi["sdp_audio_port"] == 54322
    bye_good = parse_sip_message(
        (
            "BYE sip:gw@192.0.2.10:54321 SIP/2.0\r\n"
            "Via: SIP/2.0/UDP 192.0.2.20:5060;branch=z9hG4bKib01\r\n"
            "From: <sip:pixel@192.0.2.20>;tag=bb22\r\n"
            "To: <sip:selftest@192.0.2.10>;tag=aa11\r\n"
            "Call-ID: deadbeef@192.0.2.10\r\nCSeq: 2 BYE\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
    )
    ok_b, why_b = verify_pixel_bye(bye_good, "deadbeef@192.0.2.10", "aa11", "bb22")
    assert ok_b and why_b == "ok"
    assert not verify_pixel_bye(bye_good, "other@192.0.2.10", "aa11", "bb22")[0]
    assert not verify_pixel_bye(bye_good, "deadbeef@192.0.2.10", "wrong", "bb22")[0]
    ok_pkt = parse_sip_message(build_ok_for_request(bye_good, "192.0.2.10", 54321, to_tag="aa11"))
    assert ok_pkt["status"] == 200 and ok_pkt["headers"]["cseq"] == "2 BYE"
    passed.append("SIP compact INVITE (<=512B Eth), BYE verification & 200 OK builder")

    # 9. On-device 'A' chime output parser (PASS / quiet FAIL / unmuted FAIL)
    p_ok = parse_ondevice_chime_output(
        "ACOUSTIC LOOPBACK: basePeak=18 base750=3 actPeak=640 act750=410 ratioX10=1367 muteL=0xa678/0x10 muteR=0xa678/0x10"
    )
    assert p_ok["found"] and p_ok["passed"] and p_ok["ratioX10"] == 1367 and p_ok["remuted"]
    p_quiet = parse_ondevice_chime_output(
        "ACOUSTIC LOOPBACK: basePeak=18 base750=3 actPeak=20 act750=4 ratioX10=13 muteL=0xa678/0x10 muteR=0xa678/0x10"
    )
    assert p_quiet["found"] and not p_quiet["passed"]
    p_unmuted = parse_ondevice_chime_output(
        "ACOUSTIC LOOPBACK: basePeak=18 base750=3 actPeak=640 act750=410 ratioX10=1367 muteL=0xba00/0x00 muteR=0xa678/0x10"
    )
    assert p_unmuted["found"] and not p_unmuted["passed"] and not p_unmuted["remuted"]
    assert not parse_ondevice_chime_output("unrelated log")["found"]
    passed.append("On-device 'A' ACOUSTIC LOOPBACK parser (PASS/quiet/unmuted cases)")

    for i, name in enumerate(passed, 1):
        print(f"  [PASS {i}/{len(passed)}] {name}")
    print(f"ALL {len(passed)}/{len(passed)} Silo acoustic self-tests PASSED!")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Silo EL2 Automated Acoustic & SIP/RTP Audio Self-Test Harness")
    ap.add_argument("--self-test", action="store_true", help="Run offline DSP/codec/SIP/RTP self-tests")
    ap.add_argument(
        "--test",
        choices=("dmic-acoustic", "spk-voip-loopback", "ondevice-chime"),
        help="Run automated live acoustic verification test",
    )
    ap.add_argument("--pixel-ip", default="", help="Pixel Wi-Fi 7 IPv4 address (required for SIP/RTP tests)")
    ap.add_argument("--pixel-sip-port", type=int, default=5060, help="Pixel SIP UDP port (default: 5060)")
    ap.add_argument("--tone-hz", type=float, default=0.0, help="Override stimulus tone Hz (default: 880 dmic, 750 spk)")
    ap.add_argument("--baseline-sec", type=float, default=0.0, help="Override baseline seconds (default: 1.5 dmic, 1.0 spk)")
    ap.add_argument("--tone-sec", type=float, default=0.0, help="Override stimulus seconds (default: 2.2 dmic, 2.0 spk)")
    ap.add_argument("--silo-ctl", default="", help="Path to drivers/usb/silo_ctl.py")
    args = ap.parse_args()

    if args.self_test:
        return run_self_test()
    if not args.test:
        ap.print_help()
        return 1
    silo_ctl = args.silo_ctl or _default_silo_ctl_path()
    if args.test == "ondevice-chime":
        return _run_ondevice_chime_test(silo_ctl)
    if not args.pixel_ip:
        ap.error(f"--test {args.test} requires --pixel-ip")
    if args.test == "dmic-acoustic":
        return _run_ephemeral_acoustic_call(
            mode="dmic-acoustic",
            pixel_ip=args.pixel_ip,
            pixel_sip_port=args.pixel_sip_port,
            tone_hz=args.tone_hz or 880.0,
            baseline_sec=args.baseline_sec or 1.5,
            tone_sec=args.tone_sec or 2.2,
            silo_ctl=silo_ctl,
        )
    return _run_ephemeral_acoustic_call(
        mode="spk-voip-loopback",
        pixel_ip=args.pixel_ip,
        pixel_sip_port=args.pixel_sip_port,
        tone_hz=args.tone_hz or 750.0,
        baseline_sec=args.baseline_sec or 1.0,
        tone_sec=args.tone_sec or 2.0,
        silo_ctl=silo_ctl,
    )


if __name__ == "__main__":
    raise SystemExit(main())
