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
import operator
import os
import re
import secrets
import socket
import struct
import sys
import tempfile
import threading
import time
import wave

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


def _ulaw_decode_s16(ulaw: int) -> int:
    v = ulaw_decode(ulaw)
    return v - 0x10000 if (v & 0x8000) else v


ULAW_TO_PCM: tuple[int, ...] = tuple(_ulaw_decode_s16(i) for i in range(256))
PCM_TO_ULAW: bytes = bytes(ulaw_encode(i) for i in range(65536))


# ============================================================================
# Tier 2 Voice Quality: Stats, Pacer, Real-Time Stdlib DSP & Opt-In WAV Tap
# ============================================================================

class RtpStreamStats:
    """Tracks per-direction RFC 3550 jitter, loss, reordering, levels & AEC ERLE."""

    def __init__(self, label: str = "rtp"):
        self.label = label
        self.pkts = 0
        self.lost = 0
        self.reordered = 0
        self.dups = 0
        self.jitter_ms = 0.0
        self.max_gap_ms = 0.0
        self.peak = 0
        self.clipped = 0
        self.silence_frames = 0
        self._sum_sq = 0.0
        self._n_samples = 0
        self._last_seq: int | None = None
        self._last_ts: float | None = None
        self._pre_aec_e = 0.0
        self._post_aec_e = 0.0
        self._last_log_ts = 0.0

    def update(
        self,
        seq: int,
        payload: bytes,
        arrival_ts: float,
        pre_aec_energy: float = 0.0,
        post_aec_energy: float = 0.0,
    ) -> None:
        self.pkts += 1
        seq16 = seq & 0xFFFF
        if self._last_seq is None:
            self._last_seq = seq16
        else:
            d = ((seq16 - self._last_seq + 0x8000) & 0xFFFF) - 0x8000
            if d == 0:
                self.dups += 1
            elif d < 0:
                self.reordered += 1
            else:
                if d > 1:
                    self.lost += d - 1
                self._last_seq = seq16
        if self._last_ts is not None:
            gap_ms = max(0.0, (arrival_ts - self._last_ts) * 1000.0)
            if gap_ms > self.max_gap_ms:
                self.max_gap_ms = gap_ms
            transit_diff = abs(gap_ms - 20.0)
            self.jitter_ms += (transit_diff - self.jitter_ms) / 16.0
        self._last_ts = arrival_ts
        if payload:
            lut = ULAW_TO_PCM
            fsq = 0.0
            fpeak = self.peak
            fclip = 0
            for b in payload:
                s = lut[b]
                fsq += s * s
                a = -s if s < 0 else s
                if a > fpeak:
                    fpeak = a
                if a >= 31500:
                    fclip += 1
            self.peak = fpeak
            self.clipped += fclip
            self._sum_sq += fsq
            self._n_samples += len(payload)
            frms = math.sqrt(fsq / len(payload))
            if frms < 100.0:
                self.silence_frames += 1
        if pre_aec_energy > 0.0:
            self._pre_aec_e += pre_aec_energy
            self._post_aec_e += post_aec_energy

    @property
    def rms_dbfs(self) -> float:
        if self._n_samples <= 0 or self._sum_sq <= 0.0:
            return -96.0
        rms = math.sqrt(self._sum_sq / self._n_samples)
        return 20.0 * math.log10(max(rms / 32768.0, 1e-6))

    @property
    def erle_db(self) -> float:
        if self._pre_aec_e <= 0.0:
            return 0.0
        return 10.0 * math.log10(max(self._pre_aec_e, 1e-9) / max(self._post_aec_e, 1e-9))

    def should_log(self, now: float, interval_s: float = 5.0) -> bool:
        if self._last_log_ts == 0.0:
            self._last_log_ts = now
            return False
        if (now - self._last_log_ts) >= interval_s:
            self._last_log_ts = now
            return True
        return False

    def summary(self) -> str:
        return (
            f"{self.label}: pkts={self.pkts} lost={self.lost} reord={self.reordered} "
            f"dup={self.dups} jit={self.jitter_ms:.1f}ms maxGap={self.max_gap_ms:.1f}ms "
            f"rms={self.rms_dbfs:.1f}dBFS peak={self.peak} clip={self.clipped} "
            f"sil={self.silence_frames} erle={self.erle_db:.1f}dB"
        )


class VoiceDspPipeline:
    """Real-time 8 kHz G.711 PCMU uplink DSP (stdlib only):
    100 Hz HPF + delay-estimating 128-tap NLMS AEC + Geigel DTD + soft NLP +
    soft noise gate + smooth RMS AGC + soft-knee limiter.
    """

    def __init__(
        self,
        frame_size: int = 160,
        aec_taps: int = 128,
        ref_cap: int = 2400,
        mu: float = 0.25,
        eps: float = 1e6,
        enable_aec: bool = True,
        enable_gate: bool = True,
        enable_agc: bool = True,
    ):
        self.frame_size = frame_size
        self.aec_taps = aec_taps
        self.ref_cap = ref_cap
        self.mu = mu
        self.eps = eps
        self.enable_aec = enable_aec
        self.enable_gate = enable_gate
        self.enable_agc = enable_agc

        self.ref: list[float] = [0.0] * ref_cap
        self.w: list[float] = [0.0] * aec_taps
        self.delay = 0
        self._delay_cand = 0
        self._delay_hits = 0
        self._delay_locked = False
        self._frames = 0
        self._far_frames = 0

        self._hpf_x = 0.0
        self._hpf_y = 0.0
        self._nlp_gain = 1.0
        self._gate_gain = 1.0
        self._gate_hang = 0
        self._agc_gain = 1.0
        self.double_talk_frames = 0

    def feed_far_end(self, pcmu_payload: bytes) -> None:
        if not pcmu_payload:
            return
        lut = ULAW_TO_PCM
        samples = [float(lut[b]) for b in pcmu_payload]
        self.ref.extend(samples)
        if len(self.ref) > self.ref_cap:
            del self.ref[: len(self.ref) - self.ref_cap]
        self._far_frames += 1

    def _estimate_delay(self, near: list[float]) -> None:
        n = len(near)
        if n == 0:
            return
        ref = self.ref
        rlen = len(ref)
        ne = 0.0
        for i in range(0, n, 4):
            v = near[i]
            ne += v * v
        if ne < 1e6:
            return
        best_d = self.delay
        best_corr = 0.0
        cur_corr = 0.0
        for d in range(0, 1601, 40):
            base = rlen - n - d
            if base < 0:
                break
            dot = 0.0
            fe = 0.0
            for i in range(0, n, 4):
                xv = ref[base + i]
                dot += xv * near[i]
                fe += xv * xv
            if fe < 1e6:
                continue
            nc = abs(dot) / math.sqrt(fe * ne)
            if d == self.delay:
                cur_corr = nc
            if nc > best_corr:
                best_corr = nc
                best_d = d
        if best_corr > 0.25 and (not self._delay_locked or best_corr > cur_corr + 0.15):
            if best_d == self._delay_cand:
                self._delay_hits += 1
            else:
                self._delay_cand = best_d
                self._delay_hits = 1
            if self._delay_hits >= 1 and not self._delay_locked:
                self.delay = best_d
                self._delay_locked = True
                self.w = [0.0] * self.aec_taps
            elif self._delay_hits >= 3:
                self.delay = best_d
                self.w = [0.0] * self.aec_taps
                self._delay_hits = 0

    def process_near_end(self, pcmu_payload: bytes) -> tuple[bytes, float, float]:
        if not pcmu_payload:
            return b"", 0.0, 0.0
        lut = ULAW_TO_PCM
        enc = PCM_TO_ULAW
        n = len(pcmu_payload)
        self._frames += 1

        # Stage 1: DC + ~100 Hz 1st-order HPF
        hx = self._hpf_x
        hy = self._hpf_y
        near = [0.0] * n
        pre_e = 0.0
        for i, b in enumerate(pcmu_payload):
            x = float(lut[b])
            y = x - hx + 0.92 * hy
            hx = x
            hy = y
            near[i] = y
            pre_e += y * y
        self._hpf_x = hx
        self._hpf_y = hy
        pre_rms = math.sqrt(pre_e / n)

        # Stage 2: Delay-estimating 128-tap NLMS AEC + Geigel DTD + soft NLP
        out = near
        post_e = pre_e
        far_active = False
        is_dt = False
        if self.enable_aec and self._far_frames > 0:
            if not self._delay_locked or (self._frames % 5) == 0:
                self._estimate_delay(near)
            ref = self.ref
            rlen = len(ref)
            taps = self.aec_taps
            base = rlen - n - self.delay
            if base < 0:
                base = 0
            # Aligned far-end energy around the chosen delay
            fe = 0.0
            f_end = min(rlen, base + n)
            for idx in range(base, f_end):
                rv = ref[idx]
                fe += rv * rv
            far_rms = math.sqrt(fe / max(1, f_end - base))
            far_active = far_rms > 350.0
            if far_active:
                is_dt = pre_rms > 1.8 * max(far_rms, 100.0)
                if is_dt:
                    self.double_talk_frames += 1
                w = self.w
                mu = self.mu
                eps = self.eps
                mul = operator.mul
                err_buf = [0.0] * n
                post_e = 0.0
                # Center echo tap at index taps - 64 inside the 128-tap slice so coarse +-20 step stays centered
                pad_off = 64 - taps
                max_start = rlen - taps
                # Fast stride-4 NLMS update (effective mu=0.625 for stability margin + rapid convergence).
                adapt = not is_dt
                for i in range(n):
                    pos = base + i + pad_off
                    if pos < 0:
                        pos = 0
                    elif pos > max_start:
                        pos = max_start
                    xs = ref[pos : pos + taps]
                    y_hat = sum(map(mul, w, xs))
                    e = near[i] - y_hat
                    err_buf[i] = e
                    post_e += e * e
                    if adapt and (i & 3) == 0:
                        x_norm = sum(map(mul, xs, xs)) + eps
                        k = (mu * 2.5 * e) / x_norm
                        w = [wj + k * xj for wj, xj in zip(w, xs)]
                self.w = w
                out = err_buf
                post_rms = math.sqrt(post_e / n)
                if not is_dt and (post_rms < 0.75 * pre_rms or post_rms < 0.45 * far_rms):
                    target_nlp = 0.178  # -15 dB residual echo floor (never hard zero)
                else:
                    target_nlp = 1.0
            else:
                target_nlp = 1.0
            if is_dt:
                self._nlp_gain = 1.0
            else:
                alpha_nlp = 0.65 if target_nlp > self._nlp_gain else 0.35
                self._nlp_gain += (target_nlp - self._nlp_gain) * alpha_nlp
            if self._nlp_gain < 0.999:
                g = self._nlp_gain
                out = [v * g for v in out]
                post_e = sum(v * v for v in out)
        else:
            self._nlp_gain += (1.0 - self._nlp_gain) * 0.35

        # Stage 3: Soft Noise Gate (-50 dBFS threshold, -12 dB floor, 60 ms hangover)
        out_rms = math.sqrt(post_e / n)
        if self.enable_gate:
            if out_rms < 103.6:
                if self._gate_hang > 0:
                    self._gate_hang -= 1
                    tgt_gate = 1.0
                else:
                    tgt_gate = 0.25
            else:
                self._gate_hang = 3
                tgt_gate = 1.0
            alpha = 0.4 if tgt_gate > self._gate_gain else 0.15
            self._gate_gain += (tgt_gate - self._gate_gain) * alpha
            if self._gate_gain < 0.999:
                gg = self._gate_gain
                out = [v * gg for v in out]
                out_rms *= gg

        # Stage 4: Smooth RMS AGC (-18 dBFS target, [-6 dB, +12 dB] clamp) + Soft Limiter
        if self.enable_agc and out_rms > 350.0 and not (far_active and not is_dt and self._nlp_gain < 0.5):
            desired = max(0.5, min(4.0, 4125.0 / out_rms))
            coeff = 0.15 if desired < self._agc_gain else 0.05
            self._agc_gain += (desired - self._agc_gain) * coeff
        ag = self._agc_gain
        res = bytearray(n)
        for i, v in enumerate(out):
            s = v * ag
            if s > 28000.0:
                ex = s - 28000.0
                s = 28000.0 + ex / (1.0 + ex / 4000.0)
            elif s < -28000.0:
                ex = -s - 28000.0
                s = -(28000.0 + ex / (1.0 + ex / 4000.0))
            iv = int(round(s))
            if iv > 32767:
                iv = 32767
            elif iv < -32768:
                iv = -32768
            res[i] = enc[iv & 0xFFFF]
        return bytes(res), pre_e, post_e


class DownlinkRtpPacer:
    """Jitter-smoothing 20 ms monotonic RTP downlink pacer with attenuated PLC."""

    def __init__(self, target_depth: int = 2, max_depth: int = 8, frame_interval_s: float = 0.020):
        self.target_depth = max(1, int(target_depth))
        self.max_depth = max(self.target_depth + 1, int(max_depth))
        self.frame_interval_s = float(frame_interval_s)
        self._buf: dict[int, tuple[int, int, int, bytes]] = {}  # seq16 -> (ts, ssrc, pt, payload)
        self._init = False
        self._primed = False
        self._play_seq = 0
        self._first_ts = 0.0
        self._next_due = 0.0
        self._plc_streak = 0
        self._last_good_pcm: list[int] = [0] * 160
        self._last_ts = 0
        self._last_ssrc = 0
        self._last_pt = 0
        self.dropped = 0
        self.plc_frames = 0
        self.emitted = 0

    def push(self, rtp_pkt: bytes, now: float | None = None) -> None:
        try:
            rp = parse_rtp_packet(rtp_pkt)
        except ValueError:
            return
        t = time.monotonic() if now is None else now
        seq = rp["seq"] & 0xFFFF
        if not self._init:
            self._init = True
            self._play_seq = seq
            self._first_ts = t
            self._primed = False
        d = ((seq - self._play_seq + 0x8000) & 0xFFFF) - 0x8000
        if d < -8 or d > 64:
            self._buf.clear()
            self._play_seq = seq
            self._first_ts = t
            self._primed = False
            self._plc_streak = 0
            d = 0
        if d < 0:
            if not self._primed and d >= -8:
                self._play_seq = seq
                d = 0
            else:
                self.dropped += 1
                return
        if seq in self._buf:
            return
        self._buf[seq] = (rp["ts"], rp["ssrc"], rp["pt"], rp["payload"])
        if len(self._buf) > self.max_depth:
            while len(self._buf) > 3:
                if self._buf.pop(self._play_seq, None) is not None:
                    self.dropped += 1
                self._play_seq = (self._play_seq + 1) & 0xFFFF

    def pop_due(self, now: float | None = None) -> bytes | None:
        if not self._init:
            return None
        t = time.monotonic() if now is None else now
        if not self._primed:
            if len(self._buf) >= self.target_depth or (t - self._first_ts) >= self.frame_interval_s * 2.0:
                self._primed = True
                self._next_due = t
            else:
                return None
        if (t - self._next_due) > self.frame_interval_s * 8.0:
            self._next_due = t
        if t < self._next_due:
            return None
        self._next_due += self.frame_interval_s

        entry = self._buf.pop(self._play_seq, None)
        if entry is not None:
            ts, ssrc, pt, pay = entry
            self._last_ts = ts
            self._last_ssrc = ssrc
            self._last_pt = pt
            lut = ULAW_TO_PCM
            self._last_good_pcm = [lut[b] for b in pay] if pay else [0] * 160
            self._plc_streak = 0
            pkt = build_rtp_packet(self._play_seq, ts, ssrc, pay, pt=pt)
            self._play_seq = (self._play_seq + 1) & 0xFFFF
            self.emitted += 1
            return pkt

        if self._buf or self._plc_streak < 3:
            fades = (0.75, 0.50, 0.25)
            fade = fades[self._plc_streak] if self._plc_streak < 3 else 0.0
            enc = PCM_TO_ULAW
            pay = bytes(enc[int(round(s * fade)) & 0xFFFF] for s in self._last_good_pcm)
            ts = (self._last_ts + 160) & 0xFFFFFFFF
            self._last_ts = ts
            pkt = build_rtp_packet(self._play_seq, ts, self._last_ssrc, pay, pt=self._last_pt)
            self._plc_streak += 1
            self.plc_frames += 1
            self.emitted += 1
            if self._buf:
                self._play_seq = (self._play_seq + 1) & 0xFFFF
            elif self._plc_streak >= 3:
                self._primed = False
            return pkt
        self._primed = False
        return None


class CallWavTap:
    """Opt-in 8 kHz mono 16-bit PCM WAV recorder for call diagnostics (`--wav-tap`)."""

    def __init__(self, out_dir: str, call_id: str):
        os.makedirs(out_dir, exist_ok=True)
        safe = re.sub(r"[^A-Za-z0-9._-]+", "_", call_id or "call")[:64]
        self._files: dict[str, wave.Wave_write] = {}
        self.paths: dict[str, str] = {}
        for kind in ("downlink", "uplink_raw", "uplink_clean"):
            path = os.path.join(out_dir, f"{safe}_{kind}.wav")
            wf = wave.open(path, "wb")
            wf.setnchannels(1)
            wf.setsampwidth(2)
            wf.setframerate(8000)
            self._files[kind] = wf
            self.paths[kind] = path
        self._closed = False

    def write_pcmu(self, kind: str, pcmu_payload: bytes) -> None:
        if self._closed or not pcmu_payload:
            return
        wf = self._files.get(kind)
        if wf is None:
            return
        lut = ULAW_TO_PCM
        pcm = struct.pack(f"<{len(pcmu_payload)}h", *(lut[b] for b in pcmu_payload))
        wf.writeframesraw(pcm)

    def close(self) -> None:
        if self._closed:
            return
        self._closed = True
        for wf in self._files.values():
            try:
                wf.close()
            except Exception:
                pass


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
    multi_headers: dict[str, list[str]] = {}
    for ln in lines[1:]:
        if ":" in ln:
            k, v = ln.split(":", 1)
            kl = k.strip().lower()
            vs = v.strip()
            multi_headers.setdefault(kl, []).append(vs)
            if kl == "via":
                # Keep top-most Via in headers["via"] for RFC 3261 NAT inspection
                headers.setdefault(kl, vs)
            else:
                headers[kl] = vs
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
        "multi_headers": multi_headers,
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
    contact_user: str = "s",
) -> bytes:
    h = req["headers"]
    mh = req.get("multi_headers") or {}
    vias = mh.get("via") or [h.get("via", f"SIP/2.0/UDP {local_ip}:{sip_port}")]
    frm = h.get("from", f"<sip:s@{local_ip}>")
    to = h.get("to", f"<sip:s@{local_ip}>")
    if ";tag=" not in to.lower() and status_code > 100:
        to = f"{to};tag={to_tag}"
    cid = h.get("call-id", "00000000")
    cseq = cseq_override or h.get("cseq", "1 INVITE")
    lines = [f"SIP/2.0 {status_code} {reason}"]
    lines.extend(f"Via: {v}" for v in vias)
    if status_code in (180, 183, 200) and cseq.upper().endswith("INVITE"):
        for rr in mh.get("record-route", ()):
            lines.append(f"Record-Route: {rr}")
    lines.extend([
        f"From: {frm}",
        f"To: {to}",
        f"Call-ID: {cid}",
        f"CSeq: {cseq}",
    ])
    if status_code >= 200 and not cseq.upper().endswith("BYE") and not cseq.upper().endswith("CANCEL"):
        c_user = contact_user or "s"
        lines.append(f"Contact: <sip:{c_user}@{local_ip}:{sip_port}>")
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


def _sanitize_sip_token(raw: str, fallback: str = "unknown", max_len: int = 20) -> str:
    safe = "".join(ch for ch in (raw or "") if ch.isalnum() or ch in "+._-!*#")
    return safe[:max_len] if safe else fallback


def _extract_sip_user_safe(hdr_or_uri: str, fallback: str = "unknown", max_len: int = 20) -> str:
    """Extract sanitized SIP user part ([+0-9A-Za-z._*-]) from a From/To header or URI."""
    if not hdr_or_uri:
        return fallback
    m = re.search(r"sips?:([^@;>\s]+)", hdr_or_uri, re.IGNORECASE)
    if not m:
        return fallback
    return _sanitize_sip_token(m.group(1), fallback=fallback, max_len=max_len)


def _mask_caller_for_log(caller: str) -> str:
    """Mask caller ID/phone numbers for privacy-safe logs."""
    if not caller:
        return "unknown"
    digits = "".join(ch for ch in caller if ch.isdigit())
    if len(digits) >= 4:
        return f"***{digits[-4:]}"
    return f"len={len(caller)}"


def _extract_expires_value(msg: dict, default_exp: int = 120) -> int:
    """Extract Expires seconds from Expires header or Contact ;expires= parameter."""
    exp_s = msg["headers"].get("expires", "").strip()
    if exp_s.isdigit():
        return int(exp_s)
    cm = re.search(r";\s*expires=(\d+)", msg["headers"].get("contact", ""), re.IGNORECASE)
    if cm:
        return int(cm.group(1))
    return default_exp


def _split_sip_header_list(values: list[str]) -> list[str]:
    """Split comma-separated SIP header values without splitting commas inside <...> or quotes."""
    out: list[str] = []
    for raw in values:
        if not raw:
            continue
        cur: list[str] = []
        in_angle = False
        in_quote = False
        for ch in raw:
            if ch == '"' and not in_angle:
                in_quote = not in_quote
                cur.append(ch)
            elif ch == "<" and not in_quote:
                in_angle = True
                cur.append(ch)
            elif ch == ">" and not in_quote:
                in_angle = False
                cur.append(ch)
            elif ch == "," and not in_angle and not in_quote:
                item = "".join(cur).strip()
                if item:
                    out.append(item)
                cur = []
            else:
                cur.append(ch)
        item = "".join(cur).strip()
        if item:
            out.append(item)
    return out


def _extract_record_route_list(msg: dict) -> list[str]:
    """Extract ordered Record-Route entries from a parsed SIP message."""
    rr_raw = msg.get("multi_headers", {}).get("record-route", [])
    if not rr_raw and msg.get("headers", {}).get("record-route"):
        rr_raw = [msg["headers"]["record-route"]]
    return _split_sip_header_list(rr_raw)


def _xml_escape(val: str) -> str:
    return (
        val.replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace('"', "&quot;")
        .replace("'", "&apos;")
    )


def format_twiml_bin_xml(sip_user: str, sip_domain: str) -> str:
    """Return exact 4-line Twilio TwiML Bin XML routing inbound PSTN calls to a SIP Domain URI."""
    user = "".join(ch for ch in sip_user.strip() if ch.isalnum() or ch in "._-+")
    domain = "".join(ch for ch in sip_domain.strip() if ch.isalnum() or ch in ".-:")
    if not user or not domain:
        raise ValueError("sip_user and sip_domain must be non-empty safe SIP URI tokens")
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        "<Response>\n"
        f"  <Dial><Sip>sip:{_xml_escape(user)}@{_xml_escape(domain)}</Sip></Dial>\n"
        "</Response>"
    )


# ============================================================================
# Pluggable CallBridge Router (Future Signal / WhatsApp / Custom Voice Bridges)
# ============================================================================

class CallBridgeProvider:
    """Base interface for non-SIP voice bridge providers (e.g. Signal, WhatsApp)."""

    name: str = "bridge"
    prefixes: tuple[str, ...] = ()

    def can_handle_outbound(self, dial_target: str, from_user: str = "") -> bool:
        _ = from_user
        return any(dial_target.startswith(pfx) for pfx in self.prefixes)

    def place_outbound_call(self, call_ctx: dict) -> bool:
        _ = call_ctx
        return False

    def handle_pixel_event(self, call_id: str, event: str, payload: dict | None = None) -> None:
        _ = (call_id, event, payload)

    def stop(self) -> None:
        pass


class CallBridgeRouter:
    """Directory + prefix router decoupling future voice bridges from SIP/RTP core."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self.providers: dict[str, CallBridgeProvider] = {}
        self.directory: dict[str, tuple[str, str]] = {}  # alias -> (provider_name, target)
        self._b2bua: SiloSipTrunkB2BUA | None = None

    def register_provider(self, provider: CallBridgeProvider) -> None:
        with self._lock:
            self.providers[provider.name] = provider

    def register_directory(self, alias: str, provider_name: str, target: str = "") -> None:
        clean_alias = alias.strip()
        if not clean_alias:
            raise ValueError("alias must be non-empty")
        with self._lock:
            self.directory[clean_alias] = (provider_name, target or clean_alias)

    def attach_b2bua(self, b2bua: "SiloSipTrunkB2BUA") -> None:
        with self._lock:
            self._b2bua = b2bua

    def resolve_outbound(self, raw_target: str, from_user: str = "") -> tuple[CallBridgeProvider | None, str]:
        target = raw_target.strip()
        with self._lock:
            dir_hit = self.directory.get(target)
            if dir_hit is not None:
                pname, mapped = dir_hit
                prov = self.providers.get(pname)
                if prov is not None:
                    return prov, mapped
            best_prov: CallBridgeProvider | None = None
            best_len = -1
            for prov in self.providers.values():
                if not prov.can_handle_outbound(target, from_user):
                    continue
                match_len = max((len(p) for p in prov.prefixes if target.startswith(p)), default=0)
                if match_len > best_len:
                    best_len = match_len
                    best_prov = prov
        if best_prov is not None:
            return best_prov, target
        return None, target

    def inject_inbound_call(
        self,
        caller_id: str,
        to_user: str = "s",
        provider_name: str = "bridge",
        rtp_callback=None,
        event_callback=None,
        remote_rtp_addr: tuple[str, int] | None = None,
    ) -> dict:
        with self._lock:
            b2bua = self._b2bua
            prov = self.providers.get(provider_name)
        if b2bua is None:
            return {"ok": False, "call_id": "", "status": 503, "reason": "no_b2bua_attached"}
        ev_cb = event_callback
        if ev_cb is None and prov is not None:
            ev_cb = prov.handle_pixel_event
        return b2bua.inject_inbound_call(
            caller_id=caller_id,
            to_user=to_user,
            provider_name=provider_name,
            rtp_callback=rtp_callback,
            event_callback=ev_cb,
            remote_rtp_addr=remote_rtp_addr,
        )

    def cancel_injected_call(self, call_id: str) -> bool:
        with self._lock:
            b2bua = self._b2bua
        return b2bua.cancel_inbound_call(call_id) if b2bua is not None else False

    def hangup_injected_call(self, call_id: str) -> bool:
        with self._lock:
            b2bua = self._b2bua
        return b2bua.hangup_inbound_call(call_id) if b2bua is not None else False

    def send_rtp_to_pixel(self, call_id: str, rtp_pkt: bytes) -> bool:
        with self._lock:
            b2bua = self._b2bua
        return b2bua.send_rtp_to_pixel(call_id, rtp_pkt) if b2bua is not None else False


class SiloSipTrunkB2BUA:
    """Two-leg SIP+RTP B2BUA bridging Pixel 9 Pro XL to outbound PSTN trunk & inbound SIP domain."""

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
        inbound_sip_host: str = "",
        inbound_sip_port: int = 5060,
        inbound_sip_user: str = "",
        inbound_sip_password: str = "",
        inbound_sip_domain: str = "",
        inbound_register: bool = True,
        nat_keepalive_sec: float = 25.0,
        bridge_router: CallBridgeRouter | None = None,
        default_pixel_addr: tuple[str, int] | None = None,
        enable_dsp: bool = False,
        enable_pacer: bool = False,
        audio_stats: bool = False,
        wav_tap_dir: str = "",
    ):
        self.bind_ip = bind_ip
        self.local_sip_port = local_sip_port
        self.local_rtp_port = local_rtp_port
        self.trunk_host = trunk_host.strip()
        self.trunk_port = trunk_port
        self.trunk_user = trunk_user
        self.trunk_password = trunk_password
        self.trunk_domain = trunk_domain or self.trunk_host
        self.caller_id = caller_id or trunk_user or inbound_sip_user or "s"
        self.e164_prefix = e164_prefix
        self.register = bool(register) and bool(self.trunk_host)
        self.register_expires = max(30, int(register_expires))
        self.public_ip = public_ip.strip()
        self.quiet = quiet
        self.trunk_enabled = bool(self.trunk_host)

        self.inbound_sip_host = inbound_sip_host.strip()
        self.inbound_sip_port = inbound_sip_port
        self.inbound_sip_user = inbound_sip_user
        self.inbound_sip_password = inbound_sip_password
        self.inbound_sip_domain = inbound_sip_domain or self.inbound_sip_host
        self.inbound_register = bool(inbound_register) and bool(self.inbound_sip_host)
        self.nat_keepalive_sec = max(0.0, float(nat_keepalive_sec))
        self.inbound_enabled = bool(self.inbound_sip_host)

        self.trunk_ip = socket.gethostbyname(self.trunk_host) if self.trunk_enabled else ""
        self.trunk_sig_addr = (self.trunk_ip, self.trunk_port) if self.trunk_enabled else ("127.0.0.1", 0)
        self.inbound_ip = socket.gethostbyname(self.inbound_sip_host) if self.inbound_enabled else ""
        self.inbound_sig_addr = (self.inbound_ip, self.inbound_sip_port) if self.inbound_enabled else ("127.0.0.1", 0)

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

        self.inbound_sip_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.inbound_sip_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.inbound_sip_sock.bind(("0.0.0.0", 0))
        self.inbound_sip_sock.settimeout(0.2)

        self.inbound_rtp_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.inbound_rtp_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.inbound_rtp_sock.bind(("0.0.0.0", 0))
        self.inbound_rtp_sock.settimeout(0.2)

        self.actual_pixel_sip_port = self.pixel_sip_sock.getsockname()[1]
        self.actual_pixel_rtp_port = self.pixel_rtp_sock.getsockname()[1]
        self.actual_trunk_sip_port = self.trunk_sip_sock.getsockname()[1]
        self.actual_trunk_rtp_port = self.trunk_rtp_sock.getsockname()[1]
        self.actual_inbound_sip_port = self.inbound_sip_sock.getsockname()[1]
        self.actual_inbound_rtp_port = self.inbound_rtp_sock.getsockname()[1]

        self.ext_ip = self.public_ip or (
            self._detect_outbound_ip(self.trunk_ip, self.trunk_port)
            if self.trunk_enabled
            else (self._detect_outbound_ip(self.inbound_ip, self.inbound_sip_port) if self.inbound_enabled else "127.0.0.1")
        )
        self.ext_sip_port = self.actual_trunk_sip_port

        self.inbound_ext_ip = self.public_ip or (
            self._detect_outbound_ip(self.inbound_ip, self.inbound_sip_port)
            if self.inbound_enabled
            else self.ext_ip
        )
        self.inbound_ext_sip_port = self.actual_inbound_sip_port

        self._stop = threading.Event()
        self._reg_wake = threading.Event()
        self._in_reg_wake = threading.Event()
        self._lock = threading.Lock()
        self._threads: list[threading.Thread] = []

        self.calls: dict[str, dict] = {}           # remote_call_id -> call dict
        self.pixel_to_trunk: dict[str, str] = {}   # pixel_call_id -> remote_call_id
        self.pixel_registrations: dict[str, dict] = {}  # user -> reg info
        self.default_pixel_addr = default_pixel_addr
        self.bridge_router = bridge_router
        if self.bridge_router is not None:
            self.bridge_router.attach_b2bua(self)

        self.rtp_p2t_total = 0
        self.rtp_t2p_total = 0
        self.rtp_p2i_total = 0
        self.rtp_i2p_total = 0

        self.enable_dsp = bool(enable_dsp)
        self.enable_pacer = bool(enable_pacer)
        self.audio_stats = bool(audio_stats)
        self.wav_tap_dir = (wav_tap_dir or "").strip()
        self.last_call_stats: list[str] = []

        self.registered = False
        self._reg_call_id = f"reg-{secrets.token_hex(6)}@{self.ext_ip}"
        self._reg_from_tag = secrets.token_hex(4)
        self._reg_cseq = 0
        self._reg_auth_retried = False
        self._reg_next_due = 0.0

        self.inbound_registered = False
        self._in_reg_call_id = f"ireg-{secrets.token_hex(6)}@{self.inbound_ext_ip}"
        self._in_reg_from_tag = secrets.token_hex(4)
        self._in_reg_cseq = 0
        self._in_reg_auth_retried = False
        self._in_reg_423_retried = False
        self._in_reg_next_due = 0.0
        self._in_ka_next_due = 0.0
        self._in_opt_cseq = 0
        self.inbound_crlf_sent = 0
        self.inbound_options_sent = 0
        self.inbound_keepalives_sent = 0

    def _log(self, msg: str) -> None:
        if not self.quiet:
            print(msg, flush=True)

    def _ensure_call_audio(self, call: dict) -> None:
        with self._lock:
            if "rx_stats" not in call:
                cid = call.get("trunk_call_id") or call.get("pixel_call_id") or "call"
                call["rx_stats"] = RtpStreamStats(f"UL({cid[:12]})")
                call["tx_stats"] = RtpStreamStats(f"DL({cid[:12]})")
                call["dsp"] = VoiceDspPipeline() if self.enable_dsp else None
                call["pacer"] = DownlinkRtpPacer() if self.enable_pacer else None
                call["wav_tap"] = CallWavTap(self.wav_tap_dir, cid) if self.wav_tap_dir else None

    def _finalize_call_audio(self, call: dict | None) -> None:
        if not call:
            return
        wt = call.pop("wav_tap", None)
        if wt is not None:
            wt.close()
        rx_st = call.pop("rx_stats", None)
        tx_st = call.pop("tx_stats", None)
        if rx_st is not None and tx_st is not None and (rx_st.pkts > 0 or tx_st.pkts > 0):
            line = f"[AUDIO] {rx_st.summary()} | {tx_st.summary()}"
            self.last_call_stats.append(line)
            if self.enable_dsp or self.audio_stats:
                self._log(line)

    def _process_uplink_rtp(self, call: dict, data: bytes) -> bytes:
        now = time.monotonic()
        self._ensure_call_audio(call)
        try:
            rp = parse_rtp_packet(data)
        except ValueError:
            return data
        pay = rp["payload"]
        wt = call.get("wav_tap")
        if wt is not None:
            wt.write_pcmu("uplink_raw", pay)
        dsp = call.get("dsp")
        pre_e = 0.0
        post_e = 0.0
        out_data = data
        if dsp is not None and rp["pt"] == 0 and pay:
            clean_pay, pre_e, post_e = dsp.process_near_end(pay)
            if wt is not None:
                wt.write_pcmu("uplink_clean", clean_pay)
            out_data = build_rtp_packet(rp["seq"], rp["ts"], rp["ssrc"], clean_pay, pt=rp["pt"])
        st = call.get("rx_stats")
        if st is not None:
            st.update(rp["seq"], pay, now, pre_e, post_e)
            if self.audio_stats and st.should_log(now):
                self._log(f"[AUDIO] {st.summary()}")
        return out_data

    def _handle_downlink_rtp(self, call: dict, data: bytes, dst: tuple[str, int]) -> None:
        now = time.monotonic()
        self._ensure_call_audio(call)
        pacer = call.get("pacer")
        if pacer is not None:
            pacer.push(data, now)
            return
        self._emit_downlink_rtp(call, data, dst, now)

    def _emit_downlink_rtp(self, call: dict, data: bytes, dst: tuple[str, int], now: float) -> None:
        try:
            rp = parse_rtp_packet(data)
            pay = rp["payload"]
            dsp = call.get("dsp")
            if dsp is not None and rp["pt"] == 0 and pay:
                dsp.feed_far_end(pay)
            wt = call.get("wav_tap")
            if wt is not None:
                wt.write_pcmu("downlink", pay)
            st = call.get("tx_stats")
            if st is not None:
                st.update(rp["seq"], pay, now)
                if self.audio_stats and st.should_log(now):
                    self._log(f"[AUDIO] {st.summary()}")
        except ValueError:
            pass
        self._send_pixel_rtp(data, dst)

    def _downlink_pacer_loop(self) -> None:
        while not self._stop.is_set():
            now = time.monotonic()
            to_send: list[tuple[dict, bytes, tuple[str, int]]] = []
            with self._lock:
                for call in self.calls.values():
                    if call["trunk_state"] in ("ringing", "answered") and call["pixel_rtp_addr"] is not None:
                        pacer = call.get("pacer")
                        if pacer is not None:
                            pkt = pacer.pop_due(now)
                            if pkt is not None:
                                to_send.append((call, pkt, call["pixel_rtp_addr"]))
            for call, pkt, dst in to_send:
                self._emit_downlink_rtp(call, pkt, dst, now)
            time.sleep(0.005)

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

    def _send_inbound_sip(self, pkt: bytes, addr: tuple[str, int] | None = None) -> None:
        try:
            self.inbound_sip_sock.sendto(pkt, addr or self.inbound_sig_addr)
        except OSError:
            pass

    def _send_inbound_rtp(self, pkt: bytes, addr: tuple[str, int]) -> None:
        try:
            self.inbound_rtp_sock.sendto(pkt, addr)
        except OSError:
            pass

    def _send_rtp_pinhole(self, sock: socket.socket, addr: tuple[str, int]) -> None:
        if addr[0].startswith("127."):
            return
        try:
            sock.sendto(build_rtp_packet(0, 0, 0x5110B2B0, bytes([0xFF]) * 160, pt=0), addr)
        except OSError:
            pass

    def get_pixel_target(self, user: str = "") -> tuple[str, int] | None:
        """Return active registered Pixel LAN (ip, sip_port), pruning expired entries."""
        now = time.monotonic()
        with self._lock:
            expired = [k for k, v in self.pixel_registrations.items() if now >= v["expires_at"]]
            for k in expired:
                self.pixel_registrations.pop(k, None)
            if user and user in self.pixel_registrations:
                return self.pixel_registrations[user]["addr"]
            if self.pixel_registrations:
                newest = max(self.pixel_registrations.values(), key=lambda v: v["updated"])
                return newest["addr"]
            return self.default_pixel_addr

    def _learn_inbound_nat_from_via(self, via_hdr: str) -> None:
        if self.public_ip:
            return
        rec_ip, rec_port = parse_via_nat_params(via_hdr)
        with self._lock:
            if rec_ip:
                self.inbound_ext_ip = rec_ip
            if rec_port > 0:
                self.inbound_ext_sip_port = rec_port

    def _build_inbound_register_msg(self, auth_hdr_line: str = "") -> bytes:
        with self._lock:
            self._in_reg_cseq += 1
            cseq = self._in_reg_cseq
            cid = self._in_reg_call_id
            ftag = self._in_reg_from_tag
            ext_ip = self.inbound_ext_ip
            ext_port = self.inbound_ext_sip_port
        branch = f"z9hG4bKirg{secrets.token_hex(6)}"
        dom_hp = _sip_host_port(self.inbound_sip_domain, self.inbound_sip_port)
        lines = [
            f"REGISTER sip:{dom_hp} SIP/2.0",
            f"Via: SIP/2.0/UDP {ext_ip}:{ext_port};branch={branch};rport",
            f"From: <sip:{self.inbound_sip_user}@{dom_hp}>;tag={ftag}",
            f"To: <sip:{self.inbound_sip_user}@{dom_hp}>",
            f"Call-ID: {cid}",
            f"CSeq: {cseq} REGISTER",
            f"Contact: <sip:{self.inbound_sip_user}@{ext_ip}:{ext_port}>",
            f"Expires: {self.register_expires}",
            "Max-Forwards: 70",
        ]
        if auth_hdr_line:
            lines.append(auth_hdr_line)
        lines.append("Content-Length: 0")
        return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii")

    def _build_inbound_options_msg(self) -> bytes:
        with self._lock:
            self._in_opt_cseq += 1
            cseq = self._in_opt_cseq
            ext_ip = self.inbound_ext_ip
            ext_port = self.inbound_ext_sip_port
        dom_hp = _sip_host_port(self.inbound_sip_domain, self.inbound_sip_port)
        branch = f"z9hG4bKika{secrets.token_hex(5)}"
        lines = [
            f"OPTIONS sip:{dom_hp} SIP/2.0",
            f"Via: SIP/2.0/UDP {ext_ip}:{ext_port};branch={branch};rport",
            f"From: <sip:{self.inbound_sip_user or 's'}@{dom_hp}>;tag=ka{cseq}",
            f"To: <sip:{dom_hp}>",
            f"Call-ID: ika-{cseq}-{secrets.token_hex(3)}@{ext_ip}",
            f"CSeq: {cseq} OPTIONS",
            "Max-Forwards: 70",
            "Content-Length: 0",
        ]
        return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii")

    def _build_pixel_invite(self, call: dict) -> bytes:
        """Build a compact <= 512 B Ethernet-frame SIP INVITE for Pixel 9 Pro XL."""
        local_ip = call["pixel_local_ip"]
        pip, pport = call["pixel_sip_addr"]
        p_hp = _sip_host_port(pip, pport)
        l_hp = _sip_host_port(local_ip, self.actual_pixel_sip_port)
        to_user = _sanitize_sip_token(call.get("pixel_to_user", "s"), fallback="s", max_len=12)
        caller = _sanitize_sip_token(call.get("caller_id", "unknown"), fallback="unknown", max_len=18)
        sdp = make_sdp_body(local_ip, self.actual_pixel_rtp_port)
        def _compose(c_str: str) -> bytes:
            lines = [
                f"INVITE sip:{to_user}@{p_hp} SIP/2.0",
                f"Via: SIP/2.0/UDP {l_hp};branch={call['pixel_inv_branch']}",
                f"From: <sip:{c_str}@{local_ip}>;tag={call['pixel_from_tag']}",
                f"To: <sip:{to_user}@{pip}>",
                f"Call-ID: {call['pixel_call_id']}",
                f"CSeq: {call['pixel_inv_cseq']} INVITE",
                f"Contact: <sip:gw@{l_hp}>",
                "Content-Type: application/sdp",
                f"Content-Length: {len(sdp)}",
            ]
            return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii") + sdp
        pkt = _compose(caller)
        if len(pkt) + 42 > 512 and len(caller) > 4:
            # Trim caller token only if needed to strictly hold <= 512 B Ethernet frame budget
            avail = max(1, len(caller) - (len(pkt) + 42 - 512))
            pkt = _compose(caller[:avail])
        return pkt

    def _build_pixel_ack(self, call: dict, branch: str = "", cseq: int | None = None) -> bytes:
        local_ip = call["pixel_local_ip"]
        l_hp = _sip_host_port(local_ip, self.actual_pixel_sip_port)
        to_hdr = call["pixel_to_hdr"]
        if call.get("pixel_to_tag") and ";tag=" not in to_hdr.lower():
            to_hdr = f"{to_hdr};tag={call['pixel_to_tag']}"
        use_branch = branch or f"z9hG4bKpa{secrets.token_hex(4)}"
        use_cseq = call["pixel_inv_cseq"] if cseq is None else cseq
        lines = [
            f"ACK {call['pixel_uri']} SIP/2.0",
            f"Via: SIP/2.0/UDP {l_hp};branch={use_branch}",
            f"From: {call['pixel_from_hdr']}",
            f"To: {to_hdr}",
            f"Call-ID: {call['pixel_call_id']}",
            f"CSeq: {use_cseq} ACK",
            "Content-Length: 0",
        ]
        return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii")

    def _build_pixel_cancel(self, call: dict) -> bytes:
        local_ip = call["pixel_local_ip"]
        l_hp = _sip_host_port(local_ip, self.actual_pixel_sip_port)
        lines = [
            f"CANCEL {call['pixel_uri']} SIP/2.0",
            f"Via: SIP/2.0/UDP {l_hp};branch={call['pixel_inv_branch']}",
            f"From: {call['pixel_from_hdr']}",
            f"To: {call['pixel_to_hdr']}",
            f"Call-ID: {call['pixel_call_id']}",
            f"CSeq: {call['pixel_inv_cseq']} CANCEL",
            "Content-Length: 0",
        ]
        return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii")

    def _build_remote_inbound_bye(self, call: dict) -> bytes:
        inv_msg = call["remote_invite_msg"]
        req_uri = call.get("trunk_remote_contact") or extract_contact_uri(inv_msg["headers"].get("contact", ""))
        if not req_uri:
            m = re.search(r"<([^>]+)>", inv_msg["headers"].get("from", ""))
            req_uri = m.group(1) if m else inv_msg["uri"]
        from_hdr = inv_msg["headers"].get("to", f"<sip:{self.inbound_sip_user or 's'}@{self.inbound_sip_domain}>")
        if ";tag=" not in from_hdr.lower():
            from_hdr = f"{from_hdr};tag={call['remote_to_tag']}"
        to_hdr = inv_msg["headers"].get("from", f"<sip:caller@{self.inbound_sip_domain}>")
        cseq = call["trunk_cseq"] + 1
        call["trunk_cseq"] = cseq
        branch = f"z9hG4bKiby{secrets.token_hex(6)}"
        rr_entries = _extract_record_route_list(inv_msg)
        lines = [
            f"BYE {req_uri} SIP/2.0",
            f"Via: SIP/2.0/UDP {self.inbound_ext_ip}:{self.inbound_ext_sip_port};branch={branch};rport",
            f"From: {from_hdr}",
            f"To: {to_hdr}",
            f"Call-ID: {call['trunk_call_id']}",
            f"CSeq: {cseq} BYE",
            *[f"Route: {rr}" for rr in rr_entries],
            "Max-Forwards: 70",
            "Content-Length: 0",
        ]
        return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii")

    def inject_inbound_call(
        self,
        caller_id: str,
        to_user: str = "s",
        provider_name: str = "bridge",
        rtp_callback=None,
        event_callback=None,
        remote_rtp_addr: tuple[str, int] | None = None,
    ) -> dict:
        """Inject an inbound call from a CallBridgeProvider directly to the registered Pixel."""
        pixel_addr = self.get_pixel_target(to_user)
        if pixel_addr is None:
            return {"ok": False, "call_id": "", "status": 480, "reason": "pixel_not_registered"}
        local_ip = self._pixel_local_ip_for(pixel_addr[0])
        remote_cid = f"{provider_name}-{secrets.token_hex(6)}@{local_ip}"
        pixel_cid = f"{secrets.token_hex(4)}@{local_ip}"
        caller = _extract_sip_user_safe(caller_id if ":" in caller_id else f"sip:{caller_id}@bridge", fallback="bridge", max_len=18)
        tuser = _extract_sip_user_safe(f"sip:{to_user}@pixel", fallback="s", max_len=12)
        p_hp = _sip_host_port(pixel_addr[0], pixel_addr[1])
        ftag = secrets.token_hex(2)
        call = {
            "direction": "inbound",
            "leg": "bridge",
            "bridge_provider": provider_name,
            "bridge_rtp_cb": rtp_callback,
            "bridge_event_cb": event_callback,
            "caller_id": caller,
            "pixel_to_user": tuser,
            "pixel_sip_addr": pixel_addr,
            "pixel_rtp_addr": None,
            "pixel_local_ip": local_ip,
            "pixel_invite_msg": None,
            "pixel_call_id": pixel_cid,
            "pixel_inv_branch": f"z9hG4bK{secrets.token_hex(4)}",
            "pixel_inv_cseq": 1,
            "pixel_from_tag": ftag,
            "pixel_to_tag": "",
            "pixel_acked": False,
            "pixel_from_hdr": f"<sip:{caller}@{local_ip}>;tag={ftag}",
            "pixel_to_hdr": f"<sip:{tuser}@{pixel_addr[0]}>",
            "pixel_uri": f"sip:{tuser}@{p_hp}",
            "pixel_bye_cseq": 2,
            "trunk_call_id": remote_cid,
            "trunk_uri": "",
            "trunk_num": caller,
            "trunk_from_tag": "",
            "trunk_to_tag": "",
            "trunk_remote_contact": "",
            "trunk_cseq": 1,
            "trunk_branch": "",
            "trunk_auth_retried": False,
            "trunk_rtp_addr": remote_rtp_addr,
            "trunk_sig_addr": None,
            "remote_invite_msg": None,
            "remote_to_tag": "",
            "remote_rtp_sock": None,
            "trunk_state": "dialing",
            "rtp_p2t": 0,
            "rtp_t2p": 0,
            "started": time.monotonic(),
        }
        with self._lock:
            self.calls[remote_cid] = call
            self.pixel_to_trunk[pixel_cid] = remote_cid
        inv = self._build_pixel_invite(call)
        self._send_pixel_sip(inv, pixel_addr)
        self._log(
            f"[BRIDGE:{provider_name}] Injected inbound INVITE ({len(inv) + 42}B Eth, "
            f"caller={_mask_caller_for_log(caller)}) -> Pixel {pixel_addr[0]}:{pixel_addr[1]}"
        )
        return {"ok": True, "call_id": remote_cid, "pixel_call_id": pixel_cid, "status": 100}

    def cancel_inbound_call(self, call_id: str) -> bool:
        with self._lock:
            call = self.calls.pop(call_id, None)
            if call is not None:
                self.pixel_to_trunk.pop(call["pixel_call_id"], None)
        if call is None:
            return False
        self._finalize_call_audio(call)
        if call["trunk_state"] in ("dialing", "ringing"):
            self._send_pixel_sip(self._build_pixel_cancel(call), call["pixel_sip_addr"])
        else:
            self._send_pixel_sip(self._build_pixel_bye(call), call["pixel_sip_addr"])
        return True

    def hangup_inbound_call(self, call_id: str) -> bool:
        return self.cancel_inbound_call(call_id)

    def send_rtp_to_pixel(self, call_id: str, rtp_pkt: bytes) -> bool:
        with self._lock:
            call = self.calls.get(call_id)
            if call is None or call["pixel_rtp_addr"] is None:
                return False
            prtp = call["pixel_rtp_addr"]
            call["rtp_t2p"] += 1
            self.rtp_t2p_total += 1
            self.rtp_i2p_total += 1
        self._send_pixel_rtp(rtp_pkt, prtp)
        return True

    def _inbound_register_loop(self) -> None:
        while not self._stop.is_set():
            now = time.monotonic()
            if self.inbound_register:
                with self._lock:
                    due = self._in_reg_next_due
                if now >= due:
                    with self._lock:
                        self._in_reg_auth_retried = False
                        self._in_reg_423_retried = False
                        self._in_reg_next_due = now + 15.0
                    self._send_inbound_sip(self._build_inbound_register_msg())
            if self.nat_keepalive_sec > 0.0:
                with self._lock:
                    ka_due = self._in_ka_next_due
                if now >= ka_due:
                    with self._lock:
                        self._in_ka_next_due = now + self.nat_keepalive_sec
                        self.inbound_crlf_sent += 1
                        self.inbound_options_sent += 1
                        self.inbound_keepalives_sent += 1
                    self._send_inbound_sip(b"\r\n\r\n")
                    self._send_inbound_sip(self._build_inbound_options_msg())
            wait_s = min(0.5, max(0.05, self.nat_keepalive_sec / 4.0)) if self.nat_keepalive_sec > 0.0 else 0.5
            self._in_reg_wake.wait(timeout=wait_s)
            self._in_reg_wake.clear()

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
        route_set = call.get("trunk_route_set", [])
        lines = [
            f"BYE {req_uri} SIP/2.0",
            f"Via: SIP/2.0/UDP {self.ext_ip}:{self.ext_sip_port};branch={branch};rport",
            f"From: <sip:{self.caller_id}@{dom_hp}>;tag={call['trunk_from_tag']}",
            f"To: {to_hdr}",
            f"Call-ID: {call['trunk_call_id']}",
            f"CSeq: {cseq} BYE",
            *[f"Route: {rt}" for rt in route_set],
            "Max-Forwards: 70",
            "Content-Length: 0",
        ]
        return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii")

    def _build_pixel_bye(self, call: dict) -> bytes:
        local_ip = call["pixel_local_ip"]
        if call.get("direction") == "inbound":
            to_hdr = call["pixel_to_hdr"]
            if call.get("pixel_to_tag") and ";tag=" not in to_hdr.lower():
                to_hdr = f"{to_hdr};tag={call['pixel_to_tag']}"
            from_hdr = call["pixel_from_hdr"]
            cseq = call["pixel_inv_cseq"] + 1
            call["pixel_inv_cseq"] = cseq
            branch = f"z9hG4bKpby{secrets.token_hex(4)}"
            lines = [
                f"BYE {call['pixel_uri']} SIP/2.0",
                f"Via: SIP/2.0/UDP {local_ip}:{self.actual_pixel_sip_port};branch={branch}",
                f"From: {from_hdr}",
                f"To: {to_hdr}",
                f"Call-ID: {call['pixel_call_id']}",
                f"CSeq: {cseq} BYE",
                "Content-Length: 0",
            ]
            return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii")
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
                self._handle_pixel_response(msg, addr)
                continue
            method = msg["method"].upper()
            pixel_cid = msg["headers"].get("call-id", "unknown")
            local_ip = self._pixel_local_ip_for(addr[0])
            if method == "OPTIONS":
                self._send_pixel_sip(
                    make_sip_response(
                        msg, 200, "OK", local_ip, self.actual_pixel_sip_port,
                        extra_headers=["Allow: INVITE, ACK, CANCEL, BYE, OPTIONS, REGISTER"],
                    ),
                    addr,
                )
            elif method == "REGISTER":
                expires = _extract_expires_value(msg, default_exp=120)
                aor = msg["headers"].get("to", f"<sip:s@{local_ip}>").split(";", 1)[0]
                user = _extract_sip_user_safe(aor, fallback="s", max_len=24)
                contact = msg["headers"].get("contact", f"<sip:{user}@{addr[0]}:{addr[1]}>")
                with self._lock:
                    if expires == 0:
                        self.pixel_registrations.pop(user, None)
                        if self.default_pixel_addr == addr:
                            self.default_pixel_addr = None
                    else:
                        self.pixel_registrations[user] = {
                            "user": user,
                            "aor": aor,
                            "addr": addr,
                            "contact": contact,
                            "expires": expires,
                            "expires_at": time.monotonic() + max(1, expires),
                            "updated": time.monotonic(),
                        }
                        self.default_pixel_addr = addr
                self._send_pixel_sip(
                    make_sip_response(
                        msg, 200, "OK", local_ip, self.actual_pixel_sip_port,
                        extra_headers=[f"Expires: {expires}"],
                    ),
                    addr,
                )
                self._log(f"[PIXEL] REGISTER 200 OK user={user} expires={expires}s from {addr[0]}:{addr[1]}")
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
                sdp_ip = msg["sdp_ip"]
                if not sdp_ip or sdp_ip == "0.0.0.0":
                    sdp_ip = addr[0]
                pixel_rtp_addr = (sdp_ip, msg["sdp_audio_port"] or 5062)
                cseq_m = re.match(r"(\d+)", msg["headers"].get("cseq", "1"))
                p_cseq = int(cseq_m.group(1)) if cseq_m else 1
                from_user = _extract_sip_user_safe(msg["headers"].get("from", ""), fallback="s", max_len=24)

                # Consult CallBridgeRouter before default Elastic SIP Trunk
                if self.bridge_router is not None:
                    b_prov, b_target = self.bridge_router.resolve_outbound(raw_num, from_user=from_user)
                    if b_prov is not None:
                        bcid = f"{b_prov.name}-out-{secrets.token_hex(6)}@{local_ip}"
                        call = {
                            "direction": "outbound",
                            "leg": "bridge",
                            "bridge_provider": b_prov.name,
                            "bridge_event_cb": b_prov.handle_pixel_event,
                            "bridge_rtp_cb": None,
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
                            "trunk_call_id": bcid,
                            "trunk_uri": b_target,
                            "trunk_num": b_target,
                            "trunk_from_tag": "",
                            "trunk_to_tag": "",
                            "trunk_remote_contact": "",
                            "trunk_cseq": 1,
                            "trunk_branch": "",
                            "trunk_auth_retried": False,
                            "trunk_rtp_addr": None,
                            "remote_rtp_sock": None,
                            "trunk_state": "dialing",
                            "rtp_p2t": 0,
                            "rtp_t2p": 0,
                            "started": time.monotonic(),
                        }
                        with self._lock:
                            self.calls[bcid] = call
                            self.pixel_to_trunk[pixel_cid] = bcid
                        self._send_pixel_sip(
                            make_sip_response(msg, 100, "Trying", local_ip, self.actual_pixel_sip_port, to_tag=call["pixel_to_tag"]),
                            addr,
                        )
                        ok = b_prov.place_outbound_call(
                            {"call_id": bcid, "target": b_target, "raw_target": raw_num, "from_user": from_user, "pixel_rtp_addr": pixel_rtp_addr}
                        )
                        if not ok:
                            with self._lock:
                                self.calls.pop(bcid, None)
                                self.pixel_to_trunk.pop(pixel_cid, None)
                            self._send_pixel_sip(
                                make_sip_response(msg, 503, "Bridge Unavailable", local_ip, self.actual_pixel_sip_port, to_tag=call["pixel_to_tag"]),
                                addr,
                            )
                        continue

                if not self.trunk_enabled:
                    self._send_pixel_sip(
                        make_sip_response(msg, 503, "Trunk Disabled", local_ip, self.actual_pixel_sip_port),
                        addr,
                    )
                    continue
                dial_num = _normalize_dial_number(raw_num, self.e164_prefix)
                dom_hp = _sip_host_port(self.trunk_domain, self.trunk_port)
                trunk_uri = f"sip:{dial_num}@{dom_hp}"
                trunk_cid = f"silo-{secrets.token_hex(8)}@{self.ext_ip}"
                call = {
                    "direction": "outbound",
                    "leg": "trunk",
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
                    "remote_rtp_sock": self.trunk_rtp_sock,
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
                self._log(f"[TRUNK] Pixel -> {dom_hp}: INVITE {_mask_caller_for_log(dial_num)} (tcid={trunk_cid})")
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
                if call is None:
                    self._log(f"[PIXEL] Unmatched {method} (unknown dialog)")
                if call is not None:
                    self._finalize_call_audio(call)
                    leg = call.get("leg", "trunk")
                    if leg == "bridge":
                        cb = call.get("bridge_event_cb")
                        if cb is not None:
                            cb(call["trunk_call_id"], "hangup", {"method": method})
                    elif call.get("direction") == "inbound":
                        rsig = call.get("trunk_sig_addr") or self.inbound_sig_addr
                        if call["trunk_state"] in ("dialing", "ringing"):
                            self._send_inbound_sip(
                                make_sip_response(
                                    call["remote_invite_msg"], 603, "Decline",
                                    self.inbound_ext_ip, self.inbound_ext_sip_port,
                                    to_tag=call["remote_to_tag"],
                                ),
                                rsig,
                            )
                            self._log(f"[INBOUND] Pixel {method} while {call['trunk_state']} -> sent 603 Decline (cid={call['trunk_call_id']})")
                        else:
                            self._send_inbound_sip(self._build_remote_inbound_bye(call), rsig)
                            dur = time.monotonic() - call["started"]
                            self._log(
                                f"[INBOUND] Pixel {method} -> sent BYE to remote (cid={call['trunk_call_id']}, "
                                f"dur={dur:.2f}s, p2r={call['rtp_p2t']}, r2p={call['rtp_t2p']})"
                            )
                    else:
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

    def _handle_pixel_response(self, msg: dict, addr: tuple[str, int]) -> None:
        cid = msg["headers"].get("call-id", "")
        status = msg["status"]
        cseq_hdr = msg["headers"].get("cseq", "").upper()
        if "INVITE" not in cseq_hdr:
            return
        with self._lock:
            tcid = self.pixel_to_trunk.get(cid)
            call = self.calls.get(tcid) if tcid else None
        if call is None or call.get("direction") != "inbound":
            return
        to_tag = extract_to_tag(msg["headers"].get("to", ""))
        leg = call.get("leg", "inbound")
        if status in (180, 183):
            with self._lock:
                if to_tag:
                    call["pixel_to_tag"] = to_tag
                if call["trunk_state"] == "dialing":
                    call["trunk_state"] = "ringing"
            if leg == "inbound":
                self._send_inbound_sip(
                    make_sip_response(
                        call["remote_invite_msg"], 180, "Ringing",
                        self.inbound_ext_ip, self.inbound_ext_sip_port,
                        to_tag=call["remote_to_tag"],
                        contact_user=self.inbound_sip_user or "s",
                    ),
                    call["trunk_sig_addr"],
                )
                self._log(f"[INBOUND] Pixel {status} -> remote 180 Ringing (cid={call['trunk_call_id']})")
            elif call.get("bridge_event_cb") is not None:
                call["bridge_event_cb"](call["trunk_call_id"], "ringing", {"status": status})
        elif status == 200:
            sdp_ip = msg["sdp_ip"]
            if not sdp_ip or sdp_ip == "0.0.0.0":
                sdp_ip = addr[0]
            with self._lock:
                was_answered = call["trunk_state"] == "answered"
                call["trunk_state"] = "answered"
                if to_tag:
                    call["pixel_to_tag"] = to_tag
                if msg["sdp_audio_port"] > 0:
                    call["pixel_rtp_addr"] = (sdp_ip, msg["sdp_audio_port"])
                prtp = call["pixel_rtp_addr"]
                rrtp = call["trunk_rtp_addr"]
            if leg == "inbound":
                rsdp = make_sdp_body(self.inbound_ext_ip, self.actual_inbound_rtp_port)
                self._send_inbound_sip(
                    make_sip_response(
                        call["remote_invite_msg"], 200, "OK",
                        self.inbound_ext_ip, self.inbound_ext_sip_port,
                        to_tag=call["remote_to_tag"], sdp_body=rsdp,
                        contact_user=self.inbound_sip_user or "s",
                    ),
                    call["trunk_sig_addr"],
                )
                if not was_answered:
                    if prtp is not None:
                        self._send_rtp_pinhole(self.pixel_rtp_sock, prtp)
                    if rrtp is not None:
                        self._send_rtp_pinhole(self.inbound_rtp_sock, rrtp)
                    self._log(f"[INBOUND] Pixel 200 OK -> remote 200 OK (pixelRTP={prtp}, cid={call['trunk_call_id']})")
            else:
                self._send_pixel_sip(self._build_pixel_ack(call), call["pixel_sip_addr"])
                if not was_answered:
                    if prtp is not None:
                        self._send_rtp_pinhole(self.pixel_rtp_sock, prtp)
                    if call.get("bridge_event_cb") is not None:
                        call["bridge_event_cb"](call["trunk_call_id"], "answered", {"pixel_rtp_addr": prtp})
        elif status >= 400:
            self._send_pixel_sip(
                self._build_pixel_ack(call, branch=call["pixel_inv_branch"], cseq=call["pixel_inv_cseq"]),
                call["pixel_sip_addr"],
            )
            with self._lock:
                self.calls.pop(tcid, None)
                self.pixel_to_trunk.pop(cid, None)
            self._finalize_call_audio(call)
            if leg == "inbound":
                parts = msg["start"].split(" ", 2)
                reason = parts[2].strip() if len(parts) >= 3 and parts[2].strip() else (
                    "Busy Here" if status == 486 else ("Decline" if status == 603 else "Rejected")
                )
                self._send_inbound_sip(
                    make_sip_response(
                        call["remote_invite_msg"], status, reason,
                        self.inbound_ext_ip, self.inbound_ext_sip_port,
                        to_tag=call["remote_to_tag"],
                    ),
                    call["trunk_sig_addr"],
                )
                self._log(f"[INBOUND] Pixel {status} {reason} -> relayed to remote (cid={call['trunk_call_id']})")
            elif call.get("bridge_event_cb") is not None:
                call["bridge_event_cb"](call["trunk_call_id"], "declined", {"status": status})

    def _inbound_sip_loop(self) -> None:
        while not self._stop.is_set():
            try:
                data, addr = self.inbound_sip_sock.recvfrom(4096)
            except socket.timeout:
                continue
            except OSError:
                break
            if not data or not data.strip():
                continue
            try:
                msg = parse_sip_message(data)
            except ValueError:
                continue
            cid = msg["headers"].get("call-id", "")
            if msg["is_response"]:
                via_hdr = msg["headers"].get("via", "")
                if via_hdr:
                    self._learn_inbound_nat_from_via(via_hdr)
                status = msg["status"]
                if cid == self._in_reg_call_id:
                    if status == 200:
                        exp = max(30, _extract_expires_value(msg, default_exp=self.register_expires))
                        with self._lock:
                            self.inbound_registered = True
                            self._in_reg_auth_retried = False
                            self._in_reg_423_retried = False
                            self._in_reg_next_due = time.monotonic() + max(30, exp // 2)
                        self._log(f"[INBOUND] REGISTER 200 OK (expires={exp}s, ext={self.inbound_ext_ip}:{self.inbound_ext_sip_port})")
                    elif status == 423:
                        raw_min = msg["headers"].get("min-expires", "").strip()
                        min_exp = int(raw_min) if raw_min.isdigit() else 0
                        with self._lock:
                            retried_423 = self._in_reg_423_retried
                            self._in_reg_423_retried = True
                            new_exp = max(600, self.register_expires, min_exp)
                            self.register_expires = new_exp
                            self._in_reg_auth_retried = False
                            self._in_reg_next_due = time.monotonic() + 15.0
                        if not retried_423:
                            self._send_inbound_sip(self._build_inbound_register_msg(), addr)
                            self._log(f"[INBOUND] REGISTER 423 -> retrying with Expires={new_exp}s")
                        else:
                            with self._lock:
                                self.inbound_registered = False
                            self._log(f"[INBOUND] REGISTER failed status=423 after retry (Expires={new_exp}s)")
                    elif status in (401, 407):
                        with self._lock:
                            retried = self._in_reg_auth_retried
                            self._in_reg_auth_retried = True
                        if not retried:
                            ch_hdr = msg["headers"].get("proxy-authenticate" if status == 407 else "www-authenticate", "")
                            if not ch_hdr:
                                ch_hdr = msg["headers"].get("www-authenticate" if status == 407 else "proxy-authenticate", "")
                            ch = parse_www_authenticate(ch_hdr)
                            if "realm" in ch and "nonce" in ch:
                                dom_hp = _sip_host_port(self.inbound_sip_domain, self.inbound_sip_port)
                                auth_val = compute_digest_auth(
                                    self.inbound_sip_user,
                                    self.inbound_sip_password,
                                    ch["realm"],
                                    ch["nonce"],
                                    "REGISTER",
                                    f"sip:{dom_hp}",
                                    qop=ch.get("qop", ""),
                                    nc="00000001",
                                    opaque=ch.get("opaque", ""),
                                )
                                hdr_name = "Proxy-Authorization" if status == 407 else "Authorization"
                                self._send_inbound_sip(self._build_inbound_register_msg(f"{hdr_name}: {auth_val}"), addr)
                                self._log(f"[INBOUND] REGISTER {status} Digest challenge answered")
                            else:
                                with self._lock:
                                    self.inbound_registered = False
                                    self._in_reg_next_due = time.monotonic() + 15.0
                        else:
                            with self._lock:
                                self.inbound_registered = False
                                self._in_reg_next_due = time.monotonic() + 15.0
                            self._log(f"[INBOUND] REGISTER rejected after auth retry (status={status})")
                    elif status >= 400:
                        with self._lock:
                            self.inbound_registered = False
                            self._in_reg_next_due = time.monotonic() + 15.0
                        self._log(f"[INBOUND] REGISTER failed status={status}")
                continue

            method = msg["method"].upper()
            if method == "OPTIONS":
                self._send_inbound_sip(
                    make_sip_response(
                        msg, 200, "OK", self.inbound_ext_ip, self.inbound_ext_sip_port,
                        extra_headers=["Allow: INVITE, ACK, CANCEL, BYE, OPTIONS"],
                    ),
                    addr,
                )
            elif method == "INVITE":
                with self._lock:
                    existing = self.calls.get(cid)
                if existing is not None:
                    st = existing["trunk_state"]
                    if st == "ringing":
                        self._send_inbound_sip(
                            make_sip_response(
                                msg, 180, "Ringing", self.inbound_ext_ip, self.inbound_ext_sip_port,
                                to_tag=existing["remote_to_tag"], contact_user=self.inbound_sip_user or "s",
                            ),
                            addr,
                        )
                    elif st == "answered":
                        rsdp = make_sdp_body(self.inbound_ext_ip, self.actual_inbound_rtp_port)
                        self._send_inbound_sip(
                            make_sip_response(
                                existing["remote_invite_msg"], 200, "OK", self.inbound_ext_ip, self.inbound_ext_sip_port,
                                to_tag=existing["remote_to_tag"], sdp_body=rsdp, contact_user=self.inbound_sip_user or "s",
                            ),
                            addr,
                        )
                    else:
                        self._send_inbound_sip(
                            make_sip_response(
                                msg, 100, "Trying", self.inbound_ext_ip, self.inbound_ext_sip_port,
                                to_tag=existing["remote_to_tag"], contact_user=self.inbound_sip_user or "s",
                            ),
                            addr,
                        )
                    continue
                to_user = _extract_sip_user_safe(msg["headers"].get("to", msg["uri"]), fallback="s", max_len=16)
                pixel_addr = self.get_pixel_target(to_user)
                if pixel_addr is None:
                    self._send_inbound_sip(
                        make_sip_response(msg, 480, "Temporarily Unavailable", self.inbound_ext_ip, self.inbound_ext_sip_port),
                        addr,
                    )
                    self._log(f"[INBOUND] INVITE rejected 480 (no Pixel registered)")
                    continue
                local_ip = self._pixel_local_ip_for(pixel_addr[0])
                caller = _extract_sip_user_safe(msg["headers"].get("from", ""), fallback="unknown", max_len=18)
                tuser = _extract_sip_user_safe(msg["uri"] if "@" in msg["uri"] else msg["headers"].get("to", ""), fallback="s", max_len=12)
                p_hp = _sip_host_port(pixel_addr[0], pixel_addr[1])
                pixel_cid = f"{secrets.token_hex(4)}@{local_ip}"
                ftag = secrets.token_hex(2)
                sdp_ip = msg["sdp_ip"]
                if not sdp_ip or sdp_ip == "0.0.0.0":
                    sdp_ip = addr[0]
                remote_rtp = (sdp_ip, msg["sdp_audio_port"]) if msg["sdp_audio_port"] > 0 else None
                cseq_m = re.match(r"(\d+)", msg["headers"].get("cseq", "1"))
                r_cseq = int(cseq_m.group(1)) if cseq_m else 1
                call = {
                    "direction": "inbound",
                    "leg": "inbound",
                    "caller_id": caller,
                    "pixel_to_user": tuser,
                    "pixel_sip_addr": pixel_addr,
                    "pixel_rtp_addr": None,
                    "pixel_local_ip": local_ip,
                    "pixel_invite_msg": None,
                    "pixel_call_id": pixel_cid,
                    "pixel_inv_branch": f"z9hG4bK{secrets.token_hex(4)}",
                    "pixel_inv_cseq": 1,
                    "pixel_from_tag": ftag,
                    "pixel_to_tag": "",
                    "pixel_acked": False,
                    "pixel_from_hdr": f"<sip:{caller}@{local_ip}>;tag={ftag}",
                    "pixel_to_hdr": f"<sip:{tuser}@{pixel_addr[0]}>",
                    "pixel_uri": f"sip:{tuser}@{p_hp}",
                    "pixel_bye_cseq": 2,
                    "trunk_call_id": cid,
                    "trunk_uri": msg["uri"],
                    "trunk_num": caller,
                    "trunk_from_tag": extract_to_tag(msg["headers"].get("from", "")),
                    "trunk_to_tag": f"in{secrets.token_hex(2)}",
                    "trunk_remote_contact": extract_contact_uri(msg["headers"].get("contact", "")),
                    "trunk_cseq": r_cseq,
                    "trunk_branch": "",
                    "trunk_auth_retried": False,
                    "trunk_rtp_addr": remote_rtp,
                    "trunk_sig_addr": addr,
                    "remote_invite_msg": msg,
                    "remote_to_tag": f"in{secrets.token_hex(2)}",
                    "remote_rtp_sock": self.inbound_rtp_sock,
                    "trunk_state": "dialing",
                    "rtp_p2t": 0,
                    "rtp_t2p": 0,
                    "started": time.monotonic(),
                }
                with self._lock:
                    self.calls[cid] = call
                    self.pixel_to_trunk[pixel_cid] = cid
                self._send_inbound_sip(
                    make_sip_response(msg, 100, "Trying", self.inbound_ext_ip, self.inbound_ext_sip_port, to_tag=call["remote_to_tag"]),
                    addr,
                )
                pinv = self._build_pixel_invite(call)
                self._send_pixel_sip(pinv, pixel_addr)
                self._log(
                    f"[INBOUND] INVITE ({len(pinv) + 42}B Eth, caller={_mask_caller_for_log(caller)}) "
                    f"-> Pixel {pixel_addr[0]}:{pixel_addr[1]} (cid={cid})"
                )
            elif method == "ACK":
                with self._lock:
                    call = self.calls.get(cid)
                    if call is not None:
                        call["pixel_acked"] = True
                if call is not None and call.get("direction") == "inbound":
                    self._send_pixel_sip(self._build_pixel_ack(call), call["pixel_sip_addr"])
                    self._log(f"[INBOUND] ACK received -> Pixel ACK (cid={cid})")
            elif method == "CANCEL":
                with self._lock:
                    call = self.calls.get(cid)
                    ringing = call is not None and call["trunk_state"] in ("dialing", "ringing")
                    if ringing:
                        self.calls.pop(cid, None)
                        self.pixel_to_trunk.pop(call["pixel_call_id"], None)
                self._send_inbound_sip(
                    make_sip_response(
                        msg, 200, "OK", self.inbound_ext_ip, self.inbound_ext_sip_port,
                        to_tag=call["remote_to_tag"] if call else "in0",
                    ),
                    addr,
                )
                if ringing and call is not None:
                    self._finalize_call_audio(call)
                    self._send_inbound_sip(
                        make_sip_response(
                            call["remote_invite_msg"], 487, "Request Terminated",
                            self.inbound_ext_ip, self.inbound_ext_sip_port,
                            to_tag=call["remote_to_tag"],
                        ),
                        addr,
                    )
                    self._send_pixel_sip(self._build_pixel_cancel(call), call["pixel_sip_addr"])
                    self._log(f"[INBOUND] CANCEL -> 200/487 + Pixel CANCEL (cid={cid})")
            elif method == "BYE":
                with self._lock:
                    call = self.calls.pop(cid, None)
                    if call is not None:
                        self.pixel_to_trunk.pop(call["pixel_call_id"], None)
                self._send_inbound_sip(
                    make_sip_response(msg, 200, "OK", self.inbound_ext_ip, self.inbound_ext_sip_port),
                    addr,
                )
                if call is not None:
                    self._finalize_call_audio(call)
                    self._send_pixel_sip(self._build_pixel_bye(call), call["pixel_sip_addr"])
                    dur = time.monotonic() - call["started"]
                    self._log(
                        f"[INBOUND] Remote BYE -> Pixel BYE (cid={cid}, dur={dur:.2f}s, "
                        f"p2r={call['rtp_p2t']}, r2p={call['rtp_t2p']})"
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
                        self._finalize_call_audio(call)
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
                        self._log(f"[TRUNK] INVITE {status} Digest challenge answered for {_mask_caller_for_log(call['trunk_num'])} ({ch_meta})")
                        continue
                # Auth failed after retry: propagate reject to Pixel and drop call
                with self._lock:
                    self.calls.pop(cid, None)
                    self.pixel_to_trunk.pop(call["pixel_call_id"], None)
                self._finalize_call_audio(call)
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
                    rr_out = _extract_record_route_list(msg)
                    if rr_out:
                        # RFC 3261 §12.1.2 UAC route set: reverse Record-Route order
                        call["trunk_route_set"] = list(reversed(rr_out))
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
                self._finalize_call_audio(call)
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
            rsock = None
            bridge_cb = None
            bridge_cid = ""
            first_p2r_cid = ""
            with self._lock:
                cand = None
                for call in self.calls.values():
                    if call["trunk_state"] in ("ringing", "answered"):
                        if call["pixel_rtp_addr"] == addr:
                            cand = call
                            break
                        if cand is None:
                            cand = call
                if cand is not None:
                    cand["pixel_rtp_addr"] = addr
                    if cand.get("leg") == "bridge" and cand.get("bridge_rtp_cb") is not None:
                        bridge_cb = cand["bridge_rtp_cb"]
                        bridge_cid = cand["trunk_call_id"]
                        cand["rtp_p2t"] += 1
                        self.rtp_p2t_total += 1
                        self.rtp_p2i_total += 1
                    elif cand["trunk_rtp_addr"] is not None:
                        dst = cand["trunk_rtp_addr"]
                        rsock = cand.get("remote_rtp_sock") or self.trunk_rtp_sock
                        cand["rtp_p2t"] += 1
                        self.rtp_p2t_total += 1
                        if cand.get("leg") == "inbound":
                            self.rtp_p2i_total += 1
                            if cand["rtp_p2t"] == 1:
                                first_p2r_cid = cand["trunk_call_id"]
            if first_p2r_cid and dst is not None:
                self._log(f"[INBOUND] First Pixel->remote RTP packet (cid={first_p2r_cid}, dst={dst[0]}:{dst[1]})")
            out_data = self._process_uplink_rtp(cand, data) if cand is not None else data
            if bridge_cb is not None:
                bridge_cb(bridge_cid, out_data)
            elif dst is not None and rsock is not None:
                try:
                    rsock.sendto(out_data, dst)
                except OSError:
                    pass

    def _trunk_rtp_loop(self) -> None:
        while not self._stop.is_set():
            try:
                data, addr = self.trunk_rtp_sock.recvfrom(2048)
            except socket.timeout:
                continue
            except OSError:
                break
            dst = None
            cand = None
            with self._lock:
                for call in self.calls.values():
                    if call.get("leg", "trunk") == "trunk" and call["trunk_state"] in ("ringing", "answered"):
                        call["trunk_rtp_addr"] = addr
                        if call["pixel_rtp_addr"] is not None:
                            cand = call
                            dst = call["pixel_rtp_addr"]
                            call["rtp_t2p"] += 1
                            self.rtp_t2p_total += 1
                        break
            if dst is not None and cand is not None:
                self._handle_downlink_rtp(cand, data, dst)

    def _inbound_rtp_loop(self) -> None:
        while not self._stop.is_set():
            try:
                data, addr = self.inbound_rtp_sock.recvfrom(2048)
            except socket.timeout:
                continue
            except OSError:
                break
            dst = None
            cand = None
            first_r2p_cid = ""
            with self._lock:
                for call in self.calls.values():
                    if call.get("leg") == "inbound" and call["trunk_state"] in ("ringing", "answered"):
                        call["trunk_rtp_addr"] = addr
                        if call["pixel_rtp_addr"] is not None:
                            cand = call
                            dst = call["pixel_rtp_addr"]
                            call["rtp_t2p"] += 1
                            self.rtp_t2p_total += 1
                            self.rtp_i2p_total += 1
                            if call["rtp_t2p"] == 1:
                                first_r2p_cid = call["trunk_call_id"]
                        break
            if first_r2p_cid and dst is not None:
                self._log(f"[INBOUND] First remote->Pixel RTP packet (cid={first_r2p_cid}, dst={dst[0]}:{dst[1]})")
            if dst is not None and cand is not None:
                self._handle_downlink_rtp(cand, data, dst)

    def start(self) -> None:
        targets = [
            self._pixel_sip_loop,
            self._pixel_rtp_loop,
        ]
        if self.enable_pacer:
            targets.append(self._downlink_pacer_loop)
        if self.trunk_enabled:
            targets.extend([self._trunk_sip_loop, self._trunk_rtp_loop])
        if self.register:
            targets.append(self._register_loop)
        if self.inbound_enabled:
            targets.extend([self._inbound_sip_loop, self._inbound_rtp_loop])
            if self.inbound_register or self.nat_keepalive_sec > 0.0:
                targets.append(self._inbound_register_loop)
        self._threads = [threading.Thread(target=fn, daemon=True) for fn in targets]
        for t in self._threads:
            t.start()

    def stop(self) -> None:
        self._stop.set()
        self._reg_wake.set()
        self._in_reg_wake.set()
        for t in self._threads:
            t.join(timeout=1.0)
        with self._lock:
            leftover = list(self.calls.values())
            self.calls.clear()
            self.pixel_to_trunk.clear()
        for call in leftover:
            self._finalize_call_audio(call)
        for sock in (
            self.pixel_sip_sock,
            self.pixel_rtp_sock,
            self.trunk_sip_sock,
            self.trunk_rtp_sock,
            self.inbound_sip_sock,
            self.inbound_rtp_sock,
        ):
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
    inbound_sip_host: str = "",
    inbound_sip_port: int = 5060,
    inbound_sip_user: str = "",
    inbound_sip_domain: str = "",
    nat_keepalive_sec: float = 25.0,
    enable_dsp: bool = True,
    enable_pacer: bool = True,
    audio_stats: bool = False,
    wav_tap_dir: str = "",
) -> int:
    password = os.environ.get("SIP_PASSWORD", "")
    if trunk_host and not password:
        print("ERROR: Set SIP_PASSWORD in environment (never hardcode credentials!).", file=sys.stderr)
        return 1
    inbound_password = os.environ.get("TWILIO_SIP_DOMAIN_PASSWORD", "") or password
    if inbound_sip_host and not inbound_password:
        print(
            "ERROR: Set TWILIO_SIP_DOMAIN_PASSWORD or SIP_PASSWORD in environment (never hardcode credentials!).",
            file=sys.stderr,
        )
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
        inbound_sip_host=inbound_sip_host,
        inbound_sip_port=inbound_sip_port,
        inbound_sip_user=inbound_sip_user,
        inbound_sip_password=inbound_password,
        inbound_sip_domain=inbound_sip_domain,
        inbound_register=bool(inbound_sip_host),
        nat_keepalive_sec=nat_keepalive_sec,
        bridge_router=CallBridgeRouter(),
        enable_dsp=enable_dsp,
        enable_pacer=enable_pacer,
        audio_stats=audio_stats,
        wav_tap_dir=wav_tap_dir,
    )
    b2b.start()
    legs = []
    if trunk_host:
        legs.append(f"outbound={trunk_host}:{trunk_port} (user={trunk_user}, register={'on' if register else 'off'})")
    if inbound_sip_host:
        legs.append(f"inbound={inbound_sip_host}:{inbound_sip_port} (user={inbound_sip_user}, ka={nat_keepalive_sec:g}s)")
    print(
        f"[TRUNK] Silo unified B2BUA live on SIP {bind_ip}:{b2b.actual_pixel_sip_port}, "
        f"RTP {bind_ip}:{b2b.actual_pixel_rtp_port} [{'; '.join(legs)}] (Ctrl-C to stop)",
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

    # 17. --print-twiml-bin exact 4-line XML generator
    twiml = format_twiml_bin_xml("pixel_user", "demo.sip.twilio.com")
    twiml_lines = twiml.splitlines()
    assert len(twiml_lines) == 4, f"Expected 4 lines, got {len(twiml_lines)}: {twiml_lines}"
    assert twiml_lines[0] == '<?xml version="1.0" encoding="UTF-8"?>'
    assert twiml_lines[1] == "<Response>"
    assert twiml_lines[2] == "  <Dial><Sip>sip:pixel_user@demo.sip.twilio.com</Sip></Dial>"
    assert twiml_lines[3] == "</Response>"
    tests.append("TwiML Bin XML generator (--print-twiml-bin exact 4 lines)")

    # Helper mock Twilio Voice SIP Domain (REGISTER 401/407 + CRLF/OPTIONS keepalive + inbound <Dial><Sip> INVITE)
    def _start_mock_twilio_domain(auth_code: int = 401, drain_media: bool = True):
        sig = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sig.bind(("127.0.0.1", 0))
        sig.settimeout(0.2)
        med = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        med.bind(("127.0.0.1", 0))
        med.settimeout(0.2)
        st = {
            "stop": threading.Event(),
            "sig_port": sig.getsockname()[1],
            "med_port": med.getsockname()[1],
            "reg_ok": False,
            "reg_auth_seen": False,
            "crlf_count": 0,
            "options_count": 0,
            "nonce": "twdnonce1",
            "opaque": "twdop1",
            "b2b_addr": None,
            "responses": [],
            "bye_received": False,
            "rtp_rx": 0,
            "last_rtp": None,
        }
        def _loop():
            while not st["stop"].is_set():
                try:
                    data, addr = sig.recvfrom(4096)
                except socket.timeout:
                    continue
                except OSError:
                    break
                st["b2b_addr"] = addr
                if data == b"\r\n\r\n":
                    st["crlf_count"] += 1
                    continue
                try:
                    m = parse_sip_message(data)
                except ValueError:
                    continue
                if m["is_response"]:
                    st["responses"].append(m)
                    continue
                meth = m["method"].upper()
                if meth == "OPTIONS":
                    st["options_count"] += 1
                    sig.sendto(make_sip_response(m, 200, "OK", "127.0.0.1", st["sig_port"], to_tag="opt1"), addr)
                elif meth == "REGISTER":
                    hdr_k = "proxy-authorization" if auth_code == 407 else "authorization"
                    ah = m["headers"].get(hdr_k, "")
                    if ah and verify_digest_auth(ah, "domuser", "dom-test-pw", "mock.sip.twilio.test", {st["nonce"]}, "REGISTER", expected_opaque=st["opaque"])[0]:
                        st["reg_auth_seen"] = True
                        st["reg_ok"] = True
                        sig.sendto(make_sip_response(m, 200, "OK", "127.0.0.1", st["sig_port"], to_tag="twr1", extra_headers=["Expires: 120"]), addr)
                    else:
                        ch_hdr = "Proxy-Authenticate" if auth_code == 407 else "WWW-Authenticate"
                        phrase = "Proxy Authentication Required" if auth_code == 407 else "Unauthorized"
                        ch = f'{ch_hdr}: Digest realm="mock.sip.twilio.test", nonce="{st["nonce"]}", qop="auth", opaque="{st["opaque"]}", algorithm=MD5'
                        sig.sendto(make_sip_response(m, auth_code, phrase, "127.0.0.1", st["sig_port"], extra_headers=[ch]), addr)
                elif meth == "BYE":
                    st["bye_received"] = True
                    sig.sendto(make_sip_response(m, 200, "OK", "127.0.0.1", st["sig_port"], to_tag="twb1"), addr)
        def _med_loop():
            while not st["stop"].is_set():
                try:
                    pkt, addr = med.recvfrom(2048)
                except socket.timeout:
                    continue
                except OSError:
                    break
                st["rtp_rx"] += 1
                st["last_rtp"] = (pkt, addr)
        t1 = threading.Thread(target=_loop, daemon=True)
        t2 = threading.Thread(target=_med_loop, daemon=True) if drain_media else None
        t1.start()
        if t2 is not None:
            t2.start()
        def _close():
            st["stop"].set()
            t1.join(timeout=1.0)
            if t2 is not None:
                t2.join(timeout=1.0)
            sig.close(); med.close()
        return st, sig, med, _close

    def _pixel_register(sock, gw_port: int, user: str = "pixel", expires: int = 120):
        lp = sock.getsockname()[1]
        reg = (
            f"REGISTER sip:127.0.0.1:{gw_port} SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{lp};branch=z9hG4bKpr{secrets.token_hex(3)}\r\n"
            f"From: <sip:{user}@127.0.0.1>;tag=pr1\r\n"
            f"To: <sip:{user}@127.0.0.1>\r\n"
            f"Call-ID: preg-{user}@127.0.0.1\r\n"
            f"CSeq: 1 REGISTER\r\n"
            f"Contact: <sip:{user}@127.0.0.1:{lp}>\r\n"
            f"Expires: {expires}\r\n"
            f"Content-Length: 0\r\n\r\n"
        ).encode("ascii")
        sock.sendto(reg, ("127.0.0.1", gw_port))
        raw, _ = sock.recvfrom(4096)
        assert len(raw) + 42 <= 512, f"Pixel REGISTER 200 OK > 512B Eth ({len(raw)+42}B)"
        m = parse_sip_message(raw)
        assert m["status"] == 200 and m["headers"].get("expires") == str(expires)
        return m

    # 18. Unified outbound trunk + inbound Twilio SIP Domain (401 & 407 REGISTER + CRLF/OPTIONS keepalive)
    #     + Pixel REGISTER table + inbound INVITE -> 480 when unregistered -> 180 -> 200 -> bidirectional RTP -> BYE
    mc_u, _, mc_u_close = _start_strict_mock_carrier("answer")
    tw_d, tw_sig, tw_med, tw_close = _start_mock_twilio_domain(auth_code=401, drain_media=False)
    tw_med.settimeout(2.0)
    ub2b = SiloSipTrunkB2BUA(
        bind_ip="127.0.0.1", local_sip_port=0, local_rtp_port=0,
        trunk_host="127.0.0.1", trunk_port=mc_u["sig_port"], trunk_user="u1", trunk_password="pw1",
        trunk_domain="mock.pstn", register=True, quiet=True,
        inbound_sip_host="127.0.0.1", inbound_sip_port=tw_d["sig_port"],
        inbound_sip_user="domuser", inbound_sip_password="dom-test-pw",
        inbound_sip_domain="mock.sip.twilio.test", inbound_register=True,
        nat_keepalive_sec=0.12,
    )
    ub2b.start()
    px_s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); px_s.bind(("127.0.0.1", 0)); px_s.settimeout(2.0)
    px_r = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); px_r.bind(("127.0.0.1", 0)); px_r.settimeout(2.0)
    try:
        dl = time.monotonic() + 2.0
        while (not ub2b.registered or not ub2b.inbound_registered or tw_d["crlf_count"] < 1 or tw_d["options_count"] < 1) and time.monotonic() < dl:
            time.sleep(0.02)
        assert ub2b.registered and mc_u["reg_ok"], "Unified B2BUA outbound REGISTER failed"
        assert ub2b.inbound_registered and tw_d["reg_auth_seen"], "Unified B2BUA inbound 401 REGISTER failed"
        assert tw_d["crlf_count"] >= 1 and tw_d["options_count"] >= 1, "NAT CRLF/OPTIONS keepalive missing"
        tests.append("Unified outbound trunk + inbound SIP Domain 401 REGISTER + CRLF/OPTIONS NAT keepalive")

        # Unregistered inbound INVITE -> 480 Temporarily Unavailable
        tw_sdp = make_sdp_body("127.0.0.1", tw_d["med_port"])
        tw_inv0 = (
            f"INVITE sip:pixel@127.0.0.1:{ub2b.actual_inbound_sip_port} SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{tw_d['sig_port']};branch=z9hG4bK480\r\n"
            f"From: <sip:+15075550199@mock.sip.twilio.test>;tag=tw0\r\n"
            f"To: <sip:pixel@mock.sip.twilio.test>\r\n"
            f"Call-ID: in480@mock.twilio\r\nCSeq: 1 INVITE\r\n"
            f"Contact: <sip:twilio@127.0.0.1:{tw_d['sig_port']}>\r\n"
            f"Content-Type: application/sdp\r\nContent-Length: {len(tw_sdp)}\r\n\r\n"
        ).encode("ascii") + tw_sdp
        tw_d["responses"].clear()
        tw_sig.sendto(tw_inv0, ("127.0.0.1", ub2b.actual_inbound_sip_port))
        dl = time.monotonic() + 1.0
        while not tw_d["responses"] and time.monotonic() < dl:
            time.sleep(0.02)
        assert tw_d["responses"] and tw_d["responses"][0]["status"] == 480

        # Pixel REGISTER + deregister + re-register
        _pixel_register(px_s, ub2b.actual_pixel_sip_port, user="pixel", expires=120)
        assert ub2b.get_pixel_target("pixel") == ("127.0.0.1", px_s.getsockname()[1])
        _pixel_register(px_s, ub2b.actual_pixel_sip_port, user="pixel", expires=0)
        assert ub2b.get_pixel_target("pixel") is None
        _pixel_register(px_s, ub2b.actual_pixel_sip_port, user="pixel", expires=120)
        tests.append("Pixel SIP REGISTER 200 OK (<=512B Eth), Expires:0 deregister, and unregistered 480")

        # Full inbound call: Twilio INVITE -> Pixel compact <=512B INVITE -> 180 -> 200 -> ACK -> RTP <-> -> BYE
        tw_d["responses"].clear()
        tw_inv1 = (
            f"INVITE sip:pixel@127.0.0.1:{ub2b.actual_inbound_sip_port} SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{tw_d['sig_port']};branch=z9hG4bKin1\r\n"
            f"From: <sip:+15075551234@mock.sip.twilio.test>;tag=tw1\r\n"
            f"To: <sip:pixel@mock.sip.twilio.test>\r\n"
            f"Call-ID: inok1@mock.twilio\r\nCSeq: 1 INVITE\r\n"
            f"Contact: <sip:twilio@127.0.0.1:{tw_d['sig_port']}>\r\n"
            f"Content-Type: application/sdp\r\nContent-Length: {len(tw_sdp)}\r\n\r\n"
        ).encode("ascii") + tw_sdp
        tw_sig.sendto(tw_inv1, ("127.0.0.1", ub2b.actual_inbound_sip_port))
        pinv_raw, _ = px_s.recvfrom(4096)
        assert len(pinv_raw) + 42 <= 512, f"Inbound Pixel INVITE exceeded 512B Eth ({len(pinv_raw)+42}B)"
        pinv_m = parse_sip_message(pinv_raw)
        assert pinv_m["method"] == "INVITE" and "+15075551234" in pinv_m["headers"]["from"]
        assert pinv_m["sdp_audio_port"] == ub2b.actual_pixel_rtp_port

        # Pixel sends 180 Ringing -> Twilio receives 100 + 180
        px_s.sendto(make_sip_response(pinv_m, 180, "Ringing", "127.0.0.1", px_s.getsockname()[1], to_tag="px1"), ("127.0.0.1", ub2b.actual_pixel_sip_port))
        dl = time.monotonic() + 1.0
        while len(tw_d["responses"]) < 2 and time.monotonic() < dl:
            time.sleep(0.02)
        assert [r["status"] for r in tw_d["responses"][:2]] == [100, 180]

        # Pixel sends 200 OK with SDP -> Twilio receives 200 OK -> Twilio sends ACK -> Pixel receives ACK
        px_sdp = make_sdp_body("127.0.0.1", px_r.getsockname()[1])
        px_s.sendto(make_sip_response(pinv_m, 200, "OK", "127.0.0.1", px_s.getsockname()[1], to_tag="px1", sdp_body=px_sdp), ("127.0.0.1", ub2b.actual_pixel_sip_port))
        dl = time.monotonic() + 1.0
        while len(tw_d["responses"]) < 3 and time.monotonic() < dl:
            time.sleep(0.02)
        m200 = tw_d["responses"][2]
        assert m200["status"] == 200 and m200["sdp_audio_port"] == ub2b.actual_inbound_rtp_port
        tw_to_tag = extract_to_tag(m200["headers"].get("to", ""))
        tw_ack = (
            f"ACK sip:pixel@127.0.0.1:{ub2b.actual_inbound_sip_port} SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{tw_d['sig_port']};branch=z9hG4bKin1a\r\n"
            f"From: <sip:+15075551234@mock.sip.twilio.test>;tag=tw1\r\n"
            f"To: <sip:pixel@mock.sip.twilio.test>;tag={tw_to_tag}\r\n"
            f"Call-ID: inok1@mock.twilio\r\nCSeq: 1 ACK\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        tw_sig.sendto(tw_ack, ("127.0.0.1", ub2b.actual_inbound_sip_port))
        pack_m = parse_sip_message(px_s.recvfrom(4096)[0])
        assert pack_m["method"] == "ACK" and pack_m["headers"]["call-id"] == pinv_m["headers"]["call-id"]

        # Bidirectional PCMU RTP relay (5x each direction)
        pay_in = make_pcmu_sine_frame(440.0, 0, 160, 12000.0)
        pay_out = make_pcmu_sine_frame(660.0, 0, 160, 12000.0)
        for seq in range(1, 6):
            tw_med.sendto(build_rtp_packet(seq, seq * 160, 0xAAAA0001, pay_in, pt=0), ("127.0.0.1", ub2b.actual_inbound_rtp_port))
            got_p = parse_rtp_packet(px_r.recvfrom(2048)[0])
            assert got_p["seq"] == seq and got_p["payload"] == pay_in
            px_r.sendto(build_rtp_packet(seq + 10, seq * 160, 0xBBBB0002, pay_out, pt=0), ("127.0.0.1", ub2b.actual_pixel_rtp_port))
            got_t = parse_rtp_packet(tw_med.recvfrom(2048)[0])
            assert got_t["seq"] == seq + 10 and got_t["payload"] == pay_out
        assert ub2b.rtp_i2p_total == 5 and ub2b.rtp_p2i_total == 5

        # Pixel BYE -> Pixel 200 OK + Twilio BYE
        pbye_in = (
            f"BYE {pinv_m['headers'].get('contact', '<sip:gw@127.0.0.1>').strip('<>')} SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{px_s.getsockname()[1]};branch=z9hG4bKpbi1\r\n"
            f"From: {pinv_m['headers']['to']};tag=px1\r\n"
            f"To: {pinv_m['headers']['from']}\r\n"
            f"Call-ID: {pinv_m['headers']['call-id']}\r\nCSeq: 2 BYE\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        px_s.sendto(pbye_in, ("127.0.0.1", ub2b.actual_pixel_sip_port))
        assert parse_sip_message(px_s.recvfrom(4096)[0])["status"] == 200
        dl = time.monotonic() + 1.0
        while not tw_d["bye_received"] and time.monotonic() < dl:
            time.sleep(0.02)
        assert tw_d["bye_received"], "Pixel BYE on inbound call did not send BYE to Twilio"
        tests.append("Inbound Twilio INVITE -> Pixel <=512B INVITE -> 180 -> 200 -> ACK -> bidir RTP -> BYE")
    finally:
        px_s.close(); px_r.close(); ub2b.stop(); mc_u_close(); tw_close()

    # 19. Inbound SIP Domain 407 REGISTER + Pixel 486/603 Decline + Twilio CANCEL -> 200/487 + Pixel CANCEL
    tw_d2, tw_sig2, _, tw_close2 = _start_mock_twilio_domain(auth_code=407)
    ib2 = SiloSipTrunkB2BUA(
        bind_ip="127.0.0.1", local_sip_port=0, local_rtp_port=0,
        inbound_sip_host="127.0.0.1", inbound_sip_port=tw_d2["sig_port"],
        inbound_sip_user="domuser", inbound_sip_password="dom-test-pw",
        inbound_sip_domain="mock.sip.twilio.test", inbound_register=True,
        nat_keepalive_sec=0.0, quiet=True,
    )
    ib2.start()
    px2 = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); px2.bind(("127.0.0.1", 0)); px2.settimeout(2.0)
    try:
        dl = time.monotonic() + 2.0
        while not ib2.inbound_registered and time.monotonic() < dl:
            time.sleep(0.02)
        assert ib2.inbound_registered and tw_d2["reg_auth_seen"], "Inbound 407 REGISTER failed"
        _pixel_register(px2, ib2.actual_pixel_sip_port, user="pixel", expires=120)

        for code, reason in ((486, "Busy Here"), (603, "Decline")):
            tw_d2["responses"].clear()
            inv_d = (
                f"INVITE sip:pixel@127.0.0.1:{ib2.actual_inbound_sip_port} SIP/2.0\r\n"
                f"Via: SIP/2.0/UDP 127.0.0.1:{tw_d2['sig_port']};branch=z9hG4bKd{code}\r\n"
                f"From: <sip:+15075550111@mock.sip.twilio.test>;tag=d{code}\r\n"
                f"To: <sip:pixel@mock.sip.twilio.test>\r\n"
                f"Call-ID: dec{code}@mock.twilio\r\nCSeq: 1 INVITE\r\nContent-Length: 0\r\n\r\n"
            ).encode("ascii")
            tw_sig2.sendto(inv_d, ("127.0.0.1", ib2.actual_inbound_sip_port))
            pm = parse_sip_message(px2.recvfrom(4096)[0])
            px2.sendto(make_sip_response(pm, code, reason, "127.0.0.1", px2.getsockname()[1], to_tag=f"pd{code}"), ("127.0.0.1", ib2.actual_pixel_sip_port))
            assert parse_sip_message(px2.recvfrom(4096)[0])["method"] == "ACK"
            dl = time.monotonic() + 1.0
            while len(tw_d2["responses"]) < 2 and time.monotonic() < dl:
                time.sleep(0.02)
            assert [r["status"] for r in tw_d2["responses"][:2]] == [100, code]

        # Twilio CANCEL while Pixel ringing -> Twilio 200+487 & Pixel CANCEL
        tw_d2["responses"].clear()
        inv_c = (
            f"INVITE sip:pixel@127.0.0.1:{ib2.actual_inbound_sip_port} SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{tw_d2['sig_port']};branch=z9hG4bKcan1\r\n"
            f"From: <sip:+15075550122@mock.sip.twilio.test>;tag=c1\r\n"
            f"To: <sip:pixel@mock.sip.twilio.test>\r\n"
            f"Call-ID: incan1@mock.twilio\r\nCSeq: 1 INVITE\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        tw_sig2.sendto(inv_c, ("127.0.0.1", ib2.actual_inbound_sip_port))
        pmc = parse_sip_message(px2.recvfrom(4096)[0])
        px2.sendto(make_sip_response(pmc, 180, "Ringing", "127.0.0.1", px2.getsockname()[1], to_tag="pc1"), ("127.0.0.1", ib2.actual_pixel_sip_port))
        dl = time.monotonic() + 1.0
        while len(tw_d2["responses"]) < 2 and time.monotonic() < dl:
            time.sleep(0.02)
        tw_cancel = (
            f"CANCEL sip:pixel@127.0.0.1:{ib2.actual_inbound_sip_port} SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{tw_d2['sig_port']};branch=z9hG4bKcan1\r\n"
            f"From: <sip:+15075550122@mock.sip.twilio.test>;tag=c1\r\n"
            f"To: <sip:pixel@mock.sip.twilio.test>\r\n"
            f"Call-ID: incan1@mock.twilio\r\nCSeq: 1 CANCEL\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        tw_sig2.sendto(tw_cancel, ("127.0.0.1", ib2.actual_inbound_sip_port))
        px_got_cancel = parse_sip_message(px2.recvfrom(4096)[0])
        assert px_got_cancel["method"] == "CANCEL" and px_got_cancel["headers"]["call-id"] == pmc["headers"]["call-id"]
        dl = time.monotonic() + 1.0
        while len(tw_d2["responses"]) < 4 and time.monotonic() < dl:
            time.sleep(0.02)
        assert sorted(r["status"] for r in tw_d2["responses"][2:4]) == [200, 487]
        tests.append("Inbound SIP Domain 407 REGISTER, Pixel 486/603 Decline + ACK, Twilio CANCEL -> 200/487")
    finally:
        px2.close(); ib2.stop(); tw_close2()

    # 20. CallBridgeRouter directory + prefix outbound routing + inbound injection
    class _MockBridgeProvider(CallBridgeProvider):
        def __init__(self, name: str, prefixes: tuple[str, ...]):
            self.name = name
            self.prefixes = prefixes
            self.out_calls: list[dict] = []
            self.events: list[tuple[str, str]] = []
            self.rx_rtp: list[bytes] = []
        def place_outbound_call(self, call_ctx: dict) -> bool:
            self.out_calls.append(call_ctx)
            return True
        def handle_pixel_event(self, call_id: str, event: str, payload: dict | None = None) -> None:
            self.events.append((call_id, event))

    router = CallBridgeRouter()
    sig_prov = _MockBridgeProvider("signal", ("sig:", "*9"))
    wa_prov = _MockBridgeProvider("whatsapp", ("wa:",))
    router.register_provider(sig_prov)
    router.register_provider(wa_prov)
    router.register_directory("101", "signal", "sig:alice")
    assert router.resolve_outbound("101") == (sig_prov, "sig:alice")
    assert router.resolve_outbound("wa:bob") == (wa_prov, "wa:bob")
    assert router.resolve_outbound("+15075551234") == (None, "+15075551234")

    br_b2b = SiloSipTrunkB2BUA(
        bind_ip="127.0.0.1", local_sip_port=0, local_rtp_port=0,
        bridge_router=router, quiet=True,
    )
    br_b2b.start()
    bpx = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); bpx.bind(("127.0.0.1", 0)); bpx.settimeout(2.0)
    bpr = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); bpr.bind(("127.0.0.1", 0)); bpr.settimeout(2.0)
    try:
        _pixel_register(bpx, br_b2b.actual_pixel_sip_port, user="pixel", expires=120)
        # Outbound directory alias routes to Signal provider
        out_inv = (
            f"INVITE sip:101@127.0.0.1 SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{bpx.getsockname()[1]};branch=z9hG4bKbr1\r\n"
            f"From: <sip:pixel@127.0.0.1>;tag=br1\r\nTo: <sip:101@127.0.0.1>\r\n"
            f"Call-ID: brout1@127.0.0.1\r\nCSeq: 1 INVITE\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        bpx.sendto(out_inv, ("127.0.0.1", br_b2b.actual_pixel_sip_port))
        assert parse_sip_message(bpx.recvfrom(4096)[0])["status"] == 100
        assert len(sig_prov.out_calls) == 1 and sig_prov.out_calls[0]["target"] == "sig:alice"

        # Inbound injection from WhatsApp provider -> Pixel INVITE -> 180 -> 200 -> ACK -> RTP -> BYE
        inj = router.inject_inbound_call(
            caller_id="15075550177", to_user="pixel", provider_name="whatsapp",
            rtp_callback=lambda _cid, pkt: wa_prov.rx_rtp.append(pkt),
        )
        assert inj["ok"] and inj["call_id"]
        inj_inv_raw, _ = bpx.recvfrom(4096)
        assert len(inj_inv_raw) + 42 <= 512
        inj_m = parse_sip_message(inj_inv_raw)
        bpx.sendto(make_sip_response(inj_m, 180, "Ringing", "127.0.0.1", bpx.getsockname()[1], to_tag="w1"), ("127.0.0.1", br_b2b.actual_pixel_sip_port))
        bsdp = make_sdp_body("127.0.0.1", bpr.getsockname()[1])
        bpx.sendto(make_sip_response(inj_m, 200, "OK", "127.0.0.1", bpx.getsockname()[1], to_tag="w1", sdp_body=bsdp), ("127.0.0.1", br_b2b.actual_pixel_sip_port))
        assert parse_sip_message(bpx.recvfrom(4096)[0])["method"] == "ACK"
        rtp_b = build_rtp_packet(7, 1120, 0x77777777, make_pcmu_sine_frame(440.0, 0, 160, 12000.0), pt=0)
        assert router.send_rtp_to_pixel(inj["call_id"], rtp_b)
        assert parse_rtp_packet(bpr.recvfrom(2048)[0])["seq"] == 7
        bpr.sendto(rtp_b, ("127.0.0.1", br_b2b.actual_pixel_rtp_port))
        dl = time.monotonic() + 1.0
        while not wa_prov.rx_rtp and time.monotonic() < dl:
            time.sleep(0.02)
        assert len(wa_prov.rx_rtp) == 1
        assert router.hangup_injected_call(inj["call_id"])
        assert parse_sip_message(bpx.recvfrom(4096)[0])["method"] == "BYE"
        assert [ev for _, ev in wa_prov.events] == ["ringing", "answered"]
        tests.append("CallBridgeRouter directory/prefix routing + inject_inbound_call + bidir RTP + hangup")
    finally:
        bpx.close(); bpr.close(); br_b2b.stop()

    # 23. Multi-Via + multi-Record-Route preservation & contact_user in make_sip_response
    multi_raw = (
        "INVITE sip:silo_pixel@127.0.0.1:5060 SIP/2.0\r\n"
        "Via: SIP/2.0/UDP 198.51.100.1:5060;branch=z9hG4bKtop;rport=5060\r\n"
        "Via: SIP/2.0/UDP 198.51.100.2:5060;branch=z9hG4bKbot\r\n"
        "Record-Route: <sip:198.51.100.1:5060;lr;ftag=m1>\r\n"
        "Record-Route: <sip:198.51.100.2:5060;lr>\r\n"
        "From: <sip:+15550100@example.test>;tag=m1\r\n"
        "To: <sip:silo_pixel@example.test>\r\n"
        "Call-ID: multi-rr-1@example.test\r\n"
        "CSeq: 1 INVITE\r\n"
        "Content-Length: 0\r\n\r\n"
    ).encode("ascii")
    multi_msg = parse_sip_message(multi_raw)
    assert multi_msg["headers"]["via"].startswith("SIP/2.0/UDP 198.51.100.1:5060")
    assert len(multi_msg["multi_headers"]["via"]) == 2
    assert len(multi_msg["multi_headers"]["record-route"]) == 2
    r180_lines = make_sip_response(
        multi_msg, 180, "Ringing", "127.0.0.1", 5060, to_tag="tt1", contact_user="silo_pixel"
    ).decode("ascii").split("\r\n")
    r200_lines = make_sip_response(
        multi_msg, 200, "OK", "127.0.0.1", 5060, to_tag="tt1",
        sdp_body=make_sdp_body("127.0.0.1", 5062), contact_user="silo_pixel",
    ).decode("ascii").split("\r\n")
    exp_vias = [
        "Via: SIP/2.0/UDP 198.51.100.1:5060;branch=z9hG4bKtop;rport=5060",
        "Via: SIP/2.0/UDP 198.51.100.2:5060;branch=z9hG4bKbot",
    ]
    exp_rrs = [
        "Record-Route: <sip:198.51.100.1:5060;lr;ftag=m1>",
        "Record-Route: <sip:198.51.100.2:5060;lr>",
    ]
    assert [ln for ln in r180_lines if ln.startswith("Via: ")] == exp_vias
    assert [ln for ln in r180_lines if ln.startswith("Record-Route: ")] == exp_rrs
    assert [ln for ln in r200_lines if ln.startswith("Via: ")] == exp_vias
    assert [ln for ln in r200_lines if ln.startswith("Record-Route: ")] == exp_rrs
    assert "Contact: <sip:silo_pixel@127.0.0.1:5060>" in r200_lines
    tests.append("Multi-Via + multi-Record-Route preservation & contact_user in 180/200 OK")

    # 24. Inbound REGISTER -> 423 (Min-Expires: 600) auto-retry -> 200 OK
    m423_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    m423_sock.bind(("127.0.0.1", 0))
    m423_sock.settimeout(2.0)
    m423_port = m423_sock.getsockname()[1]
    reg_seen_exp: list[str] = []
    m423_stop = threading.Event()
    def _mock_423_srv() -> None:
        while not m423_stop.is_set():
            try:
                pkt, saddr = m423_sock.recvfrom(4096)
            except socket.timeout:
                continue
            except OSError:
                break
            if not pkt.strip():
                continue
            rm = parse_sip_message(pkt)
            if rm["method"] == "REGISTER":
                exp_v = rm["headers"].get("expires", "0")
                reg_seen_exp.append(exp_v)
                if len(reg_seen_exp) == 1:
                    m423_sock.sendto(
                        make_sip_response(
                            rm, 423, "Interval Too Brief", "127.0.0.1", m423_port,
                            extra_headers=["Min-Expires: 600"],
                        ),
                        saddr,
                    )
                else:
                    m423_sock.sendto(
                        make_sip_response(
                            rm, 200, "OK", "127.0.0.1", m423_port,
                            extra_headers=[f"Expires: {exp_v}"],
                        ),
                        saddr,
                    )
    m423_t = threading.Thread(target=_mock_423_srv, daemon=True)
    m423_t.start()
    b423 = SiloSipTrunkB2BUA(
        bind_ip="127.0.0.1", local_sip_port=0, local_rtp_port=0,
        register=False, register_expires=120, quiet=True,
        inbound_sip_host="127.0.0.1", inbound_sip_port=m423_port,
        inbound_sip_user="silo_pixel", inbound_sip_password="pw",
        inbound_register=True, nat_keepalive_sec=0.0,
    )
    b423.start()
    try:
        dl = time.monotonic() + 2.0
        while not b423.inbound_registered and time.monotonic() < dl:
            time.sleep(0.02)
        assert b423.inbound_registered and reg_seen_exp == ["120", "600"]
        assert b423.register_expires == 600
        tests.append("Inbound REGISTER 423 (Min-Expires: 600) auto-retry -> 200 OK")
    finally:
        m423_stop.set(); b423.stop(); m423_sock.close(); m423_t.join(timeout=1.0)

    # 25. Inbound INVITE w/ 2 Via + 2 Record-Route -> 180/200 echo -> ACK -> bidir RTP -> BYE
    mr_sip = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    mr_sip.bind(("127.0.0.1", 0)); mr_sip.settimeout(2.0)
    mr_rtp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    mr_rtp.bind(("127.0.0.1", 0)); mr_rtp.settimeout(2.0)
    mp_sip = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    mp_sip.bind(("127.0.0.1", 0)); mp_sip.settimeout(2.0)
    mp_rtp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    mp_rtp.bind(("127.0.0.1", 0)); mp_rtp.settimeout(2.0)
    mb2b = SiloSipTrunkB2BUA(
        bind_ip="127.0.0.1", local_sip_port=0, local_rtp_port=0,
        register=False, quiet=True,
        inbound_sip_host="127.0.0.1", inbound_sip_port=mr_sip.getsockname()[1],
        inbound_sip_user="silo_pixel", inbound_sip_password="pw",
        inbound_register=False, nat_keepalive_sec=0.0,
    )
    mb2b.start()
    try:
        _pixel_register(mp_sip, mb2b.actual_pixel_sip_port, user="silo_pixel", expires=120)
        rsdp_in = make_sdp_body("127.0.0.1", mr_rtp.getsockname()[1])
        inv_mr = (
            "INVITE sip:silo_pixel@127.0.0.1 SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{mr_sip.getsockname()[1]};branch=z9hG4bKmrr1;rport\r\n"
            "Via: SIP/2.0/UDP 198.51.100.9:5060;branch=z9hG4bKmrr2\r\n"
            "Record-Route: <sip:198.51.100.8:5060;lr;ftag=mrrf>\r\n"
            "Record-Route: <sip:198.51.100.9:5060;lr>\r\n"
            "From: <sip:+15075550199@127.0.0.1>;tag=mrrf\r\n"
            "To: <sip:silo_pixel@127.0.0.1>\r\n"
            "Call-ID: mrr-e2e-1@127.0.0.1\r\n"
            "CSeq: 1 INVITE\r\n"
            "Content-Type: application/sdp\r\n"
            f"Content-Length: {len(rsdp_in)}\r\n\r\n"
        ).encode("ascii") + rsdp_in
        mr_sip.sendto(inv_mr, ("127.0.0.1", mb2b.actual_inbound_sip_port))
        assert parse_sip_message(mr_sip.recvfrom(4096)[0])["status"] == 100
        pinv_m = parse_sip_message(mp_sip.recvfrom(4096)[0])
        mp_sip.sendto(make_sip_response(pinv_m, 180, "Ringing", "127.0.0.1", mp_sip.getsockname()[1], to_tag="mp1"), ("127.0.0.1", mb2b.actual_pixel_sip_port))
        mr180 = parse_sip_message(mr_sip.recvfrom(4096)[0])
        assert mr180["status"] == 180
        assert len(mr180["multi_headers"]["via"]) == 2
        assert len(mr180["multi_headers"]["record-route"]) == 2
        psdp_in = make_sdp_body("127.0.0.1", mp_rtp.getsockname()[1])
        mp_sip.sendto(make_sip_response(pinv_m, 200, "OK", "127.0.0.1", mp_sip.getsockname()[1], to_tag="mp1", sdp_body=psdp_in), ("127.0.0.1", mb2b.actual_pixel_sip_port))
        mr200 = parse_sip_message(mr_sip.recvfrom(4096)[0])
        assert mr200["status"] == 200
        assert len(mr200["multi_headers"]["via"]) == 2
        assert len(mr200["multi_headers"]["record-route"]) == 2
        assert mr200["headers"]["contact"].startswith("<sip:silo_pixel@")
        ack_mr = (
            f"ACK sip:silo_pixel@127.0.0.1:{mb2b.actual_inbound_sip_port} SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{mr_sip.getsockname()[1]};branch=z9hG4bKmrrack\r\n"
            "From: <sip:+15075550199@127.0.0.1>;tag=mrrf\r\n"
            f"To: {mr200['headers']['to']}\r\n"
            "Call-ID: mrr-e2e-1@127.0.0.1\r\nCSeq: 1 ACK\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        mr_sip.sendto(ack_mr, ("127.0.0.1", mb2b.actual_inbound_sip_port))
        assert parse_sip_message(mp_sip.recvfrom(4096)[0])["method"] == "ACK"
        rtp_up = build_rtp_packet(1, 160, 0x11223344, make_pcmu_sine_frame(440.0, 0, 160, 10000.0), pt=0)
        mp_rtp.sendto(rtp_up, ("127.0.0.1", mb2b.actual_pixel_rtp_port))
        assert parse_rtp_packet(mr_rtp.recvfrom(2048)[0])["seq"] == 1
        rtp_dn = build_rtp_packet(2, 320, 0x55667788, make_pcmu_sine_frame(660.0, 0, 160, 10000.0), pt=0)
        mr_rtp.sendto(rtp_dn, ("127.0.0.1", mb2b.actual_inbound_rtp_port))
        assert parse_rtp_packet(mp_rtp.recvfrom(2048)[0])["seq"] == 2
        bye_mr = (
            f"BYE sip:silo_pixel@127.0.0.1:{mb2b.actual_inbound_sip_port} SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{mr_sip.getsockname()[1]};branch=z9hG4bKmrrbye\r\n"
            "From: <sip:+15075550199@127.0.0.1>;tag=mrrf\r\n"
            f"To: {mr200['headers']['to']}\r\n"
            "Call-ID: mrr-e2e-1@127.0.0.1\r\nCSeq: 2 BYE\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        mr_sip.sendto(bye_mr, ("127.0.0.1", mb2b.actual_inbound_sip_port))
        assert parse_sip_message(mr_sip.recvfrom(4096)[0])["status"] == 200
        assert parse_sip_message(mp_sip.recvfrom(4096)[0])["method"] == "BYE"
        tests.append("Inbound INVITE w/ 2 Via + 2 Record-Route -> 180/200 -> ACK -> bidir RTP -> BYE")
    finally:
        mr_sip.close(); mr_rtp.close(); mp_sip.close(); mp_rtp.close(); mb2b.stop()

    # 26. Inbound Pixel-initiated BYE preserves UAS Record-Route order as Route headers & cleans up dialog
    rr26_sig = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); rr26_sig.bind(("127.0.0.1", 0)); rr26_sig.settimeout(2.0)
    rr26_b2b = SiloSipTrunkB2BUA(
        bind_ip="127.0.0.1", local_sip_port=0, local_rtp_port=0,
        inbound_sip_host="127.0.0.1", inbound_sip_port=rr26_sig.getsockname()[1],
        inbound_sip_user="silo_pixel", inbound_sip_password="pw",
        inbound_register=False, nat_keepalive_sec=0.0, quiet=True,
    )
    rr26_b2b.start()
    rr26_px = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); rr26_px.bind(("127.0.0.1", 0)); rr26_px.settimeout(2.0)
    try:
        _pixel_register(rr26_px, rr26_b2b.actual_pixel_sip_port, user="silo_pixel", expires=120)
        rr_inv = (
            f"INVITE sip:silo_pixel@127.0.0.1:{rr26_b2b.actual_inbound_sip_port} SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{rr26_sig.getsockname()[1]};branch=z9hG4bKrr26\r\n"
            "Record-Route: <sip:edge1.twilio.example;lr>\r\n"
            "Record-Route: <sip:core2.twilio.example;lr>\r\n"
            "From: <sip:+15075550199@127.0.0.1>;tag=rr26f\r\n"
            "To: <sip:silo_pixel@127.0.0.1>\r\n"
            "Call-ID: rr26-e2e@127.0.0.1\r\nCSeq: 1 INVITE\r\n"
            f"Contact: <sip:twilio@127.0.0.1:{rr26_sig.getsockname()[1]}>\r\n"
            "Content-Length: 0\r\n\r\n"
        ).encode("ascii")
        rr26_sig.sendto(rr_inv, ("127.0.0.1", rr26_b2b.actual_inbound_sip_port))
        assert parse_sip_message(rr26_sig.recvfrom(4096)[0])["status"] == 100
        pinv26 = parse_sip_message(rr26_px.recvfrom(4096)[0])
        rr26_px.sendto(make_sip_response(pinv26, 200, "OK", "127.0.0.1", rr26_px.getsockname()[1], to_tag="px26"), ("127.0.0.1", rr26_b2b.actual_pixel_sip_port))
        r200_26 = parse_sip_message(rr26_sig.recvfrom(4096)[0])
        assert r200_26["status"] == 200
        ack26 = (
            f"ACK sip:silo_pixel@127.0.0.1:{rr26_b2b.actual_inbound_sip_port} SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{rr26_sig.getsockname()[1]};branch=z9hG4bKrr26a\r\n"
            "From: <sip:+15075550199@127.0.0.1>;tag=rr26f\r\n"
            f"To: {r200_26['headers']['to']}\r\n"
            "Call-ID: rr26-e2e@127.0.0.1\r\nCSeq: 1 ACK\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        rr26_sig.sendto(ack26, ("127.0.0.1", rr26_b2b.actual_inbound_sip_port))
        assert parse_sip_message(rr26_px.recvfrom(4096)[0])["method"] == "ACK"
        pbye26 = (
            f"BYE sip:gw@127.0.0.1:{rr26_b2b.actual_pixel_sip_port} SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{rr26_px.getsockname()[1]};branch=z9hG4bKib26\r\n"
            f"From: {pinv26['headers']['to']};tag=px26\r\n"
            f"To: {pinv26['headers']['from']}\r\n"
            f"Call-ID: {pinv26['headers']['call-id']}\r\n"
            "CSeq: 2 BYE\r\nMax-Forwards: 70\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        rr26_px.sendto(pbye26, ("127.0.0.1", rr26_b2b.actual_pixel_sip_port))
        assert parse_sip_message(rr26_px.recvfrom(4096)[0])["status"] == 200
        rbye26 = parse_sip_message(rr26_sig.recvfrom(4096)[0])
        assert rbye26["method"] == "BYE"
        assert rbye26["headers"]["call-id"] == "rr26-e2e@127.0.0.1"
        assert rbye26["multi_headers"].get("route") == [
            "<sip:edge1.twilio.example;lr>",
            "<sip:core2.twilio.example;lr>",
        ], f"Bad UAS Route order: {rbye26['multi_headers'].get('route')}"
        assert "tag=" in rbye26["headers"]["from"] and "tag=rr26f" in rbye26["headers"]["to"]
        assert rbye26["headers"]["from"].startswith("<sip:silo_pixel@")
        assert not rr26_b2b.calls and not rr26_b2b.pixel_to_trunk
        tests.append("Inbound Pixel BYE -> 200 OK + remote BYE w/ UAS Route order & dialog cleanup")
    finally:
        rr26_px.close(); rr26_sig.close(); rr26_b2b.stop()

    # 27. RtpStreamStats loss, reorder, dup, RFC 3550 jitter, RMS/peak checks
    st27 = RtpStreamStats("test")
    tone27 = make_pcmu_sine_frame(1000.0, 0, 160, amp=16000.0)
    st27.update(10, tone27, 1.000)
    st27.update(11, tone27, 1.020)
    st27.update(11, tone27, 1.021)  # dup
    st27.update(13, tone27, 1.060)  # lost seq 12
    st27.update(12, tone27, 1.065)  # reordered
    assert st27.pkts == 5 and st27.dups == 1 and st27.lost == 1 and st27.reordered == 1
    assert st27.jitter_ms > 0.0 and st27.peak > 15000 and -12.0 < st27.rms_dbfs < -6.0
    assert "lost=1" in st27.summary() and "reord=1" in st27.summary()
    tests.append("RtpStreamStats loss/reorder/dup/jitter/RMS/peak telemetry")

    # 28. DownlinkRtpPacer out-of-order reassembly, 20 ms pacing & PLC fade on drop
    pac28 = DownlinkRtpPacer(target_depth=2, max_depth=8, frame_interval_s=0.020)
    p0 = build_rtp_packet(100, 1600, 0x1234, make_pcmu_sine_frame(440.0, 0, 160, amp=12000.0))
    p1 = build_rtp_packet(101, 1760, 0x1234, make_pcmu_sine_frame(440.0, 160, 160, amp=12000.0))
    p3 = build_rtp_packet(103, 2080, 0x1234, make_pcmu_sine_frame(440.0, 480, 160, amp=12000.0))
    pac28.push(p1, now=10.000)
    assert pac28.pop_due(now=10.005) is None  # waiting for target_depth=2
    pac28.push(p0, now=10.010)
    pac28.push(p3, now=10.015)  # seq 102 missing
    out0 = parse_rtp_packet(pac28.pop_due(now=10.020))
    assert out0["seq"] == 100
    assert pac28.pop_due(now=10.030) is None  # too early (<20 ms)
    out1 = parse_rtp_packet(pac28.pop_due(now=10.041))
    assert out1["seq"] == 101
    out2 = parse_rtp_packet(pac28.pop_due(now=10.062))
    assert out2["seq"] == 102 and pac28.plc_frames == 1
    # Attenuated PLC peak strictly smaller than p1 peak
    assert 0 < rtp_peak_amplitude(out2["payload"]) < rtp_peak_amplitude(out1["payload"])
    out3 = parse_rtp_packet(pac28.pop_due(now=10.083))
    assert out3["seq"] == 103
    tests.append("DownlinkRtpPacer OOO reassembly, 20 ms pacing & PLC fade")

    # 29. VoiceDspPipeline: 100 ms delayed echo cancellation (>=12 dB ERLE), double-talk, HPF DC, AGC & speed
    dsp29 = VoiceDspPipeline()
    far_hist: list[bytes] = []
    pre_sum = 0.0
    post_sum = 0.0
    t_start = time.perf_counter()
    for fi in range(80):  # 1.6 s of non-100ms-periodic far-end multi-tone
        far_pay = bytes(
            PCM_TO_ULAW[
                int(round(
                    6000.0 * math.sin(2.0 * math.pi * 431.0 * (fi * 160 + i) / 8000.0)
                    + 5000.0 * math.sin(2.0 * math.pi * 719.0 * (fi * 160 + i) / 8000.0)
                    + 3000.0 * math.sin(2.0 * math.pi * 1129.0 * (fi * 160 + i) / 8000.0)
                )) & 0xFFFF
            ]
            for i in range(160)
        )
        dsp29.feed_far_end(far_pay)
        far_hist.append(far_pay)
        # 100 ms delayed echo (5 frames) at 0.65x attenuation + tiny DC offset (+500)
        if fi >= 5:
            src_pay = far_hist[fi - 5]
            near_pay = bytes(
                PCM_TO_ULAW[max(-32768, min(32767, int(ULAW_TO_PCM[b] * 0.65) + 500)) & 0xFFFF]
                for b in src_pay
            )
        else:
            near_pay = bytes(PCM_TO_ULAW[500] for _ in range(160))
        _, pe, po = dsp29.process_near_end(near_pay)
        if fi >= 35:
            pre_sum += pe
            post_sum += po
    ms_per_frame = ((time.perf_counter() - t_start) * 1000.0) / 80.0
    erle29 = 10.0 * math.log10(max(pre_sum, 1e-9) / max(post_sum, 1e-9))
    assert dsp29.delay == 800, f"Expected delay=800, got {dsp29.delay}"
    assert erle29 >= 12.0, f"AEC ERLE too low: {erle29:.1f} dB (delay={dsp29.delay})"
    assert ms_per_frame < 5.0, f"DSP too slow: {ms_per_frame:.2f} ms/frame"
    # Double-talk preservation: loud near-end 1 kHz sine survives over far-end
    dt_near = make_pcmu_sine_frame(1000.0, 0, 160, amp=18000.0)
    dt_out, _, _ = dsp29.process_near_end(dt_near)
    assert rtp_peak_amplitude(dt_out) > 8000, f"Double-talk crushed: peak={rtp_peak_amplitude(dt_out)}"
    # HPF DC removal & AGC boost on quiet signal
    dsp_dc = VoiceDspPipeline(enable_aec=False, enable_gate=False, enable_agc=False)
    dc_pay = bytes(PCM_TO_ULAW[4000] for _ in range(160))
    for _ in range(15):
        dc_out, _, _ = dsp_dc.process_near_end(dc_pay)
    assert rtp_peak_amplitude(dc_out) < 500, f"DC not rejected: peak={rtp_peak_amplitude(dc_out)}"
    dsp_agc = VoiceDspPipeline(enable_aec=False, enable_gate=False, enable_agc=True)
    quiet = make_pcmu_sine_frame(600.0, 0, 160, amp=1200.0)
    for _ in range(25):
        q_out, _, _ = dsp_agc.process_near_end(quiet)
    assert rtp_peak_amplitude(q_out) > rtp_peak_amplitude(quiet) * 1.5
    tests.append(f"VoiceDspPipeline AEC ({erle29:.1f}dB ERLE, {ms_per_frame:.2f}ms/f), DTD, HPF & AGC")

    # 30. CallWavTap valid 8 kHz mono WAV creation & cleanup in temp dir
    with tempfile.TemporaryDirectory() as td30:
        wt30 = CallWavTap(td30, "call/30@test:5060")
        f30 = make_pcmu_sine_frame(440.0, 0, 160, amp=8000.0)
        for kind in ("downlink", "uplink_raw", "uplink_clean"):
            wt30.write_pcmu(kind, f30)
        wt30.close()
        for kind, path in wt30.paths.items():
            assert os.path.isfile(path)
            with wave.open(path, "rb") as wf:
                assert (wf.getnchannels(), wf.getsampwidth(), wf.getframerate(), wf.getnframes()) == (1, 2, 8000, 160)
    tests.append("CallWavTap writes valid 8 kHz mono 16-bit WAV streams")

    # 31. End-to-end SiloSipTrunkB2BUA with enable_dsp=True, enable_pacer=True & stats verification
    e31_trunk = SiloSipEchoServer(bind_ip="127.0.0.1", sip_port=0, rtp_port=0, ring_ms=30, mode="echo")
    e31_trunk.start()
    e31_b2b = SiloSipTrunkB2BUA(
        bind_ip="127.0.0.1",
        local_sip_port=0,
        local_rtp_port=0,
        trunk_host="127.0.0.1",
        trunk_port=e31_trunk.actual_sip_port,
        trunk_user="dsp31",
        trunk_password="pw",
        register=False,
        quiet=True,
        enable_dsp=True,
        enable_pacer=True,
        audio_stats=False,
    )
    e31_b2b.start()
    p31_sip = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); p31_sip.bind(("127.0.0.1", 0)); p31_sip.settimeout(2.0)
    p31_rtp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); p31_rtp.bind(("127.0.0.1", 0)); p31_rtp.settimeout(2.0)
    try:
        ps31 = p31_sip.getsockname()[1]
        pr31 = p31_rtp.getsockname()[1]
        sdp31 = make_sdp_body("127.0.0.1", pr31)
        inv31 = (
            f"INVITE sip:100@127.0.0.1:{e31_b2b.actual_pixel_sip_port} SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{ps31};branch=z9hG4bK31i\r\n"
            "From: <sip:px@127.0.0.1>;tag=px31\r\n"
            f"To: <sip:100@127.0.0.1>\r\n"
            "Call-ID: dsp31-call@127.0.0.1\r\nCSeq: 1 INVITE\r\n"
            f"Contact: <sip:px@127.0.0.1:{ps31}>\r\n"
            f"Content-Type: application/sdp\r\nContent-Length: {len(sdp31)}\r\n\r\n"
        ).encode("ascii") + sdp31
        p31_sip.sendto(inv31, ("127.0.0.1", e31_b2b.actual_pixel_sip_port))
        got_200 = False
        r200_31 = None
        for _ in range(5):
            r = parse_sip_message(p31_sip.recvfrom(4096)[0])
            if r["status"] == 200:
                got_200 = True
                r200_31 = r
                break
        assert got_200 and r200_31 is not None
        ack31 = (
            f"ACK sip:100@127.0.0.1:{e31_b2b.actual_pixel_sip_port} SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{ps31};branch=z9hG4bK31a\r\n"
            "From: <sip:px@127.0.0.1>;tag=px31\r\n"
            f"To: {r200_31['headers']['to']}\r\n"
            "Call-ID: dsp31-call@127.0.0.1\r\nCSeq: 1 ACK\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        p31_sip.sendto(ack31, ("127.0.0.1", e31_b2b.actual_pixel_sip_port))
        for si in range(6):
            pay = make_pcmu_sine_frame(660.0, si * 160, 160, amp=12000.0)
            p31_rtp.sendto(build_rtp_packet(si + 1, (si + 1) * 160, 0x3131, pay), ("127.0.0.1", e31_b2b.actual_pixel_rtp_port))
            time.sleep(0.015)
        rx31 = 0
        deadline = time.monotonic() + 1.0
        while rx31 < 3 and time.monotonic() < deadline:
            try:
                pkt31, _ = p31_rtp.recvfrom(2048)
                rp31 = parse_rtp_packet(pkt31)
                if rp31["pt"] == 0 and len(rp31["payload"]) == 160:
                    rx31 += 1
            except socket.timeout:
                break
        assert rx31 >= 3, f"Expected >=3 paced echoed RTP packets, got {rx31}"
        bye31 = (
            f"BYE sip:100@127.0.0.1:{e31_b2b.actual_pixel_sip_port} SIP/2.0\r\n"
            f"Via: SIP/2.0/UDP 127.0.0.1:{ps31};branch=z9hG4bK31b\r\n"
            "From: <sip:px@127.0.0.1>;tag=px31\r\n"
            f"To: {r200_31['headers']['to']}\r\n"
            "Call-ID: dsp31-call@127.0.0.1\r\nCSeq: 2 BYE\r\nContent-Length: 0\r\n\r\n"
        ).encode("ascii")
        p31_sip.sendto(bye31, ("127.0.0.1", e31_b2b.actual_pixel_sip_port))
        assert parse_sip_message(p31_sip.recvfrom(4096)[0])["status"] == 200
        e31_b2b.stop()
        assert e31_b2b.rtp_p2t_total >= 6 and e31_b2b.rtp_t2p_total >= 3
        tests.append(f"E2E B2BUA enable_dsp=True enable_pacer=True echo ({rx31} paced pkts)")
    finally:
        p31_sip.close(); p31_rtp.close(); e31_b2b.stop(); e31_trunk.stop()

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
    ap.add_argument("--inbound-sip-host", default="", help="Optional Twilio Voice SIP Domain host for inbound REGISTER + calls (reads TWILIO_SIP_DOMAIN_PASSWORD or SIP_PASSWORD)")
    ap.add_argument("--inbound-sip-port", type=int, default=5060, help="Inbound SIP Domain UDP port (default: 5060)")
    ap.add_argument("--inbound-sip-user", default="", help="Inbound SIP Domain credential username")
    ap.add_argument("--inbound-sip-domain", default="", help="Optional inbound SIP Domain realm/host (defaults to --inbound-sip-host)")
    ap.add_argument("--nat-keepalive-sec", type=float, default=25.0, help="Inbound NAT keepalive interval in seconds (CRLF + OPTIONS; default: 25)")
    ap.add_argument("--no-dsp", action="store_true", help="Disable Mac-side uplink DSP (HPF/AEC/gate/AGC)")
    ap.add_argument("--no-pacer", action="store_true", help="Disable Mac-side 20 ms downlink RTP pacer & PLC")
    ap.add_argument("--audio-stats", action="store_true", help="Log periodic 5s and end-of-call RTP quality stats")
    ap.add_argument("--wav-tap", default="", metavar="DIR", help="Opt-in directory to write 8 kHz mono diagnostic WAV files")
    ap.add_argument("--print-twiml-bin", nargs=2, metavar=("SIP_USER", "SIP_DOMAIN"), help="Print exact 4-line Twilio TwiML Bin XML and exit")
    args = ap.parse_args()

    if args.print_twiml_bin:
        print(format_twiml_bin_xml(args.print_twiml_bin[0], args.print_twiml_bin[1]))
        return 0
    if args.self_test:
        return run_self_test()
    if args.trunk_host or args.inbound_sip_host:
        if args.trunk_host and not args.trunk_user:
            ap.error("--trunk-host requires --trunk-user")
        if args.inbound_sip_host and not args.inbound_sip_user:
            ap.error("--inbound-sip-host requires --inbound-sip-user")
        return run_trunk_proxy(
            args.bind,
            args.port,
            args.trunk_host or "",
            args.trunk_port,
            args.trunk_user or "",
            local_rtp_port=args.rtp_port,
            trunk_domain=args.trunk_domain,
            caller_id=args.trunk_caller_id,
            e164_prefix=args.e164_prefix,
            register=not args.no_register,
            register_expires=args.register_expires,
            public_ip=args.public_ip,
            inbound_sip_host=args.inbound_sip_host,
            inbound_sip_port=args.inbound_sip_port,
            inbound_sip_user=args.inbound_sip_user,
            inbound_sip_domain=args.inbound_sip_domain,
            nat_keepalive_sec=args.nat_keepalive_sec,
            enable_dsp=not args.no_dsp,
            enable_pacer=not args.no_pacer,
            audio_stats=args.audio_stats,
            wav_tap_dir=args.wav_tap,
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
