#!/usr/bin/env python3
"""Silo EL2 Pure-Lean Networking Bridge (macOS libusb-1.0 via ctypes, zero pip deps).

Speaks the compact `SNT1` (`0x53 0x4E`, "SN") network framing multiplexed over the live
Pixel 9 Pro XL High-Speed USB-C Bulk gadget (`VID=0x18D1, PID=0x5110`,
`EP1 OUT 0x01`, `EP1 IN 0x81`), cleanly disjoint from ASCII console commands
(`'F'/'P'/'U'/'B'/'H'`) and Beeper `SBP1` (`0xBE 0x50`).

Usage:
  python3 host_net_bridge.py --self-test
  python3 host_net_bridge.py --probe
  python3 host_net_bridge.py --ping [--count 4] [--size 32] [--payload "SILO-EL2"]
  python3 host_net_bridge.py --udp-echo [--dport 7] [--sport 5110] [--message "hello silo"]
  python3 host_net_bridge.py --tcp-probe [--dport 443] [--sport 54321]
  python3 host_net_bridge.py --gateway [--dns-upstream 1.1.1.1]
  python3 host_net_bridge.py --fetch-test [--dns-upstream 1.1.1.1]
"""
import argparse
import ctypes
import os
import socket
import struct
import sys
import time

# USB-C Silo EL2 Bulk Gadget constants (SiloUsb.lean)
VID = 0x18D1
PID = 0x5110
EP_OUT = 0x01
EP_IN = 0x81

# Default Silo USB-C IPv4 tunnel endpoints (10.51.10.0/24)
DEFAULT_HOST_IP = "10.51.10.1"
DEFAULT_DEV_IP = "10.51.10.2"

# SNT1 Framing Constants (must match drivers/net/SiloNet.lean bit-for-bit)
SNT1_MAGIC = b"SN"          # 0x53, 0x4E
SNT1_HEADER_LEN = 8
SNT1_MAX_PAYLOAD = 504      # 8 + 504 = 512 B (1 HS USB Bulk packet)
SNT1_MAX_FRAME = 512

SNT1_TYPE_IPV4 = 1
SNT1_TYPE_HELLO_REQ = 2
SNT1_TYPE_HELLO_ACK = 3
SNT1_TYPE_ERROR = 4

IP_PROTO_ICMP = 1
IP_PROTO_TCP = 6
IP_PROTO_UDP = 17

ICMP_TYPE_ECHO_REPLY = 0
ICMP_TYPE_ECHO_REQ = 8

TCP_FLAG_FIN = 0x01
TCP_FLAG_SYN = 0x02
TCP_FLAG_RST = 0x04
TCP_FLAG_PSH = 0x08
TCP_FLAG_ACK = 0x10

DNS_TYPE_A = 1
DNS_CLASS_IN = 1
NAT_TCP_MAX_CHUNK = 448  # 8 SNT1 + 20 IPv4 + 20 TCP + 448 payload = 496 <= 512 B HS USB Bulk


# ============================================================================
# Pure-Python CRC-16-CCITT & RFC 1071 Internet Checksum (Bit-Identical to Lean)
# ============================================================================

def crc16_ccitt(data: bytes, init: int = 0xFFFF) -> int:
    """CRC-16-CCITT (poly 0x1021, init 0xFFFF), bit-identical to SiloNet.crc16Byte."""
    crc = init & 0xFFFF
    for b in data:
        crc = (crc ^ ((b & 0xFF) << 8)) & 0xFFFF
        for _ in range(8):
            if crc & 0x8000:
                crc = ((crc << 1) ^ 0x1021) & 0xFFFF
            else:
                crc = (crc << 1) & 0xFFFF
    return crc


def rfc1071_sum(data: bytes, acc: int = 0) -> int:
    """Accumulate big-endian 16-bit words (odd trailing byte zero-padded on right)."""
    n = len(data)
    i = 0
    while i + 1 < n:
        acc += (data[i] << 8) | data[i + 1]
        i += 2
    if i < n:
        acc += data[i] << 8
    return acc


def rfc1071_finish(acc: int) -> int:
    """Fold 32-bit accumulator twice and return 16-bit one's complement."""
    s = (acc & 0xFFFF) + (acc >> 16)
    s = (s & 0xFFFF) + (s >> 16)
    return (~s) & 0xFFFF


def rfc1071_checksum(data: bytes, init_acc: int = 0) -> int:
    return rfc1071_finish(rfc1071_sum(data, init_acc))


def ipv4_pseudo_sum(src_ip: bytes, dst_ip: bytes, proto: int, l4_len: int) -> int:
    assert len(src_ip) == 4 and len(dst_ip) == 4
    s = rfc1071_sum(src_ip, 0)
    s = rfc1071_sum(dst_ip, s)
    return s + (proto & 0xFF) + (l4_len & 0xFFFF)


# ============================================================================
# SNT1 Framing Codec
# ============================================================================

def encode_snt1(frame_type: int, seq: int, payload: bytes = b"") -> bytes:
    if len(payload) > SNT1_MAX_PAYLOAD:
        raise ValueError(f"SNT1 payload {len(payload)} exceeds max {SNT1_MAX_PAYLOAD}")
    prefix = struct.pack("<2sBBH", SNT1_MAGIC, frame_type & 0xFF, seq & 0xFF, len(payload))
    crc = crc16_ccitt(prefix + payload)
    return prefix + struct.pack("<H", crc) + payload


def decode_snt1(frame: bytes):
    """Validate and unpack one SNT1 frame -> (frame_type, seq, payload)."""
    if len(frame) < SNT1_HEADER_LEN or len(frame) > SNT1_MAX_FRAME:
        raise ValueError(f"Invalid SNT1 frame length {len(frame)}")
    magic, ftype, seq, plen, rx_crc = struct.unpack("<2sBBHH", frame[:SNT1_HEADER_LEN])
    if magic != SNT1_MAGIC:
        raise ValueError(f"Bad SNT1 magic {magic!r}")
    if SNT1_HEADER_LEN + plen != len(frame):
        raise ValueError(f"SNT1 length mismatch: header={plen} actual={len(frame) - SNT1_HEADER_LEN}")
    calc_crc = crc16_ccitt(frame[:6] + frame[SNT1_HEADER_LEN:])
    if calc_crc != rx_crc:
        raise ValueError(f"SNT1 CRC-16 mismatch: rx=0x{rx_crc:04x} calc=0x{calc_crc:04x}")
    return ftype, seq, frame[SNT1_HEADER_LEN:]


def extract_snt1_from_stream(buf: bytearray):
    """Scan a USB Bulk IN byte stream (which may contain interleaved ASCII log text
    or SBP1 frames) for the next complete, CRC-valid SNT1 frame.
    Returns (frame_type, seq, payload) or None if incomplete."""
    while True:
        idx = buf.find(SNT1_MAGIC)
        if idx < 0:
            # Keep trailing 'S' in case magic splits across USB transfers
            if len(buf) > 0 and buf[-1] == SNT1_MAGIC[0]:
                del buf[:-1]
            else:
                buf.clear()
            return None
        if idx > 0:
            del buf[:idx]
        if len(buf) < SNT1_HEADER_LEN:
            return None
        _, ftype, seq, plen, rx_crc = struct.unpack("<2sBBHH", buf[:SNT1_HEADER_LEN])
        valid_type = ftype in (SNT1_TYPE_IPV4, SNT1_TYPE_HELLO_REQ, SNT1_TYPE_HELLO_ACK, SNT1_TYPE_ERROR)
        if not valid_type or plen > SNT1_MAX_PAYLOAD:
            # False 'SN' inside ASCII console output -> skip past 'S' and keep scanning
            del buf[:1]
            continue
        need = SNT1_HEADER_LEN + plen
        if len(buf) < need:
            return None
        cand = bytes(buf[:need])
        calc_crc = crc16_ccitt(cand[:6] + cand[SNT1_HEADER_LEN:])
        if calc_crc != rx_crc:
            # Stray 'SN' bytes -> advance by 1 byte and keep scanning
            del buf[:1]
            continue
        del buf[:need]
        return ftype, seq, cand[SNT1_HEADER_LEN:]


# ============================================================================
# IPv4 / ICMP / UDP / TCP Packet Builders & Verifiers
# ============================================================================

def build_ipv4_packet(src_ip: str, dst_ip: str, proto: int, l4_payload: bytes,
                      ip_id: int = 0x5110, ttl: int = 64) -> bytes:
    src_b = socket.inet_aton(src_ip)
    dst_b = socket.inet_aton(dst_ip)
    total_len = 20 + len(l4_payload)
    hdr_no_csum = struct.pack("!BBHHHBBH4s4s",
                              0x45, 0, total_len, ip_id & 0xFFFF, 0x4000,
                              ttl & 0xFF, proto & 0xFF, 0, src_b, dst_b)
    csum = rfc1071_checksum(hdr_no_csum)
    hdr = struct.pack("!BBHHHBBH4s4s",
                      0x45, 0, total_len, ip_id & 0xFFFF, 0x4000,
                      ttl & 0xFF, proto & 0xFF, csum, src_b, dst_b)
    return hdr + l4_payload


def parse_and_verify_ipv4(pkt: bytes) -> dict:
    if len(pkt) < 20:
        raise ValueError(f"Short IPv4 packet: {len(pkt)} B")
    vihl, tos, tot_len, ip_id, flags_frag, ttl, proto, csum, src_b, dst_b = struct.unpack(
        "!BBHHHBBH4s4s", pkt[:20]
    )
    ver = (vihl >> 4) & 0xF
    ihl = (vihl & 0xF) * 4
    if ver != 4 or ihl < 20 or ihl > len(pkt):
        raise ValueError(f"Invalid IPv4 ver={ver} ihl={ihl}")
    if tot_len != len(pkt):
        raise ValueError(f"IPv4 total_len mismatch: hdr={tot_len} actual={len(pkt)}")
    if rfc1071_checksum(pkt[:ihl]) != 0:
        raise ValueError(f"IPv4 header checksum invalid (hdr csum=0x{csum:04x})")
    return {
        "ver": ver,
        "ihl": ihl,
        "tos": tos,
        "total_len": tot_len,
        "ip_id": ip_id,
        "flags_frag": flags_frag,
        "ttl": ttl,
        "proto": proto,
        "checksum": csum,
        "src_ip": socket.inet_ntoa(src_b),
        "dst_ip": socket.inet_ntoa(dst_b),
        "src_bytes": src_b,
        "dst_bytes": dst_b,
        "payload": pkt[ihl:],
    }


def build_icmp_echo_request(src_ip: str, dst_ip: str, icmp_id: int, icmp_seq: int,
                            payload: bytes, ip_id: int = 0x1234) -> bytes:
    icmp_no_csum = struct.pack("!BBHHH", ICMP_TYPE_ECHO_REQ, 0, 0, icmp_id & 0xFFFF, icmp_seq & 0xFFFF) + payload
    csum = rfc1071_checksum(icmp_no_csum)
    icmp = struct.pack("!BBHHH", ICMP_TYPE_ECHO_REQ, 0, csum, icmp_id & 0xFFFF, icmp_seq & 0xFFFF) + payload
    return build_ipv4_packet(src_ip, dst_ip, IP_PROTO_ICMP, icmp, ip_id=ip_id)


def verify_icmp_echo_reply(pkt: bytes, expect_src: str, expect_dst: str,
                           expect_id: int, expect_seq: int, expect_payload: bytes) -> dict:
    ip = parse_and_verify_ipv4(pkt)
    if ip["proto"] != IP_PROTO_ICMP:
        raise ValueError(f"Expected ICMP (1), got proto={ip['proto']}")
    if ip["src_ip"] != expect_src or ip["dst_ip"] != expect_dst:
        raise ValueError(f"IP mismatch: got {ip['src_ip']}->{ip['dst_ip']}, expected {expect_src}->{expect_dst}")
    icmp = ip["payload"]
    if len(icmp) < 8:
        raise ValueError(f"Short ICMP packet: {len(icmp)} B")
    if rfc1071_checksum(icmp) != 0:
        raise ValueError("ICMP Echo Reply RFC 1071 checksum invalid")
    itype, icode, icsum, iid, iseq = struct.unpack("!BBHHH", icmp[:8])
    ipay = icmp[8:]
    if itype != ICMP_TYPE_ECHO_REPLY or icode != 0:
        raise ValueError(f"Expected ICMP Echo Reply (0/0), got {itype}/{icode}")
    if iid != (expect_id & 0xFFFF) or iseq != (expect_seq & 0xFFFF):
        raise ValueError(f"ICMP id/seq mismatch: got {iid}/{iseq}, expected {expect_id}/{expect_seq}")
    if ipay != expect_payload:
        raise ValueError(f"ICMP payload mismatch: got {ipay!r}, expected {expect_payload!r}")
    return {
        "ip": ip,
        "icmp_type": itype,
        "icmp_code": icode,
        "icmp_checksum": icsum,
        "icmp_id": iid,
        "icmp_seq": iseq,
        "payload": ipay,
    }


def build_udp_packet(src_ip: str, dst_ip: str, src_port: int, dst_port: int,
                     payload: bytes, ip_id: int = 0x5110) -> bytes:
    src_b = socket.inet_aton(src_ip)
    dst_b = socket.inet_aton(dst_ip)
    udp_len = 8 + len(payload)
    udp_no_csum = struct.pack("!HHHH", src_port & 0xFFFF, dst_port & 0xFFFF, udp_len, 0) + payload
    pseudo = ipv4_pseudo_sum(src_b, dst_b, IP_PROTO_UDP, udp_len)
    csum = rfc1071_checksum(udp_no_csum, pseudo)
    if csum == 0:
        csum = 0xFFFF  # RFC 768 rule
    udp = struct.pack("!HHHH", src_port & 0xFFFF, dst_port & 0xFFFF, udp_len, csum) + payload
    return build_ipv4_packet(src_ip, dst_ip, IP_PROTO_UDP, udp, ip_id=ip_id)


def verify_udp_reply(pkt: bytes, expect_src: str, expect_dst: str,
                     expect_sport: int, expect_dport: int, expect_payload: bytes) -> dict:
    ip = parse_and_verify_ipv4(pkt)
    if ip["proto"] != IP_PROTO_UDP:
        raise ValueError(f"Expected UDP (17), got proto={ip['proto']}")
    if ip["src_ip"] != expect_src or ip["dst_ip"] != expect_dst:
        raise ValueError(f"IP mismatch: got {ip['src_ip']}->{ip['dst_ip']}")
    udp = ip["payload"]
    if len(udp) < 8:
        raise ValueError(f"Short UDP packet: {len(udp)} B")
    sport, dport, ulen, ucsum = struct.unpack("!HHHH", udp[:8])
    if ulen != len(udp):
        raise ValueError(f"UDP len mismatch: hdr={ulen} actual={len(udp)}")
    if ucsum == 0:
        raise ValueError("Expected non-zero RFC 768 UDP checksum from SiloNet")
    pseudo = ipv4_pseudo_sum(ip["src_bytes"], ip["dst_bytes"], IP_PROTO_UDP, ulen)
    if rfc1071_checksum(udp, pseudo) != 0:
        raise ValueError(f"UDP RFC 768 checksum invalid (csum=0x{ucsum:04x})")
    upay = udp[8:]
    if sport != (expect_sport & 0xFFFF) or dport != (expect_dport & 0xFFFF):
        raise ValueError(f"UDP port mismatch: got {sport}->{dport}, expected {expect_sport}->{expect_dport}")
    if upay != expect_payload:
        raise ValueError(f"UDP payload mismatch: got {upay!r}, expected {expect_payload!r}")
    return {
        "ip": ip,
        "src_port": sport,
        "dst_port": dport,
        "udp_len": ulen,
        "udp_checksum": ucsum,
        "payload": upay,
    }


def build_tcp_syn(src_ip: str, dst_ip: str, src_port: int, dst_port: int,
                  seq_num: int = 0x10203040, ip_id: int = 0x5110) -> bytes:
    src_b = socket.inet_aton(src_ip)
    dst_b = socket.inet_aton(dst_ip)
    tcp_no_csum = struct.pack("!HHIIBBHHH",
                              src_port & 0xFFFF, dst_port & 0xFFFF,
                              seq_num & 0xFFFFFFFF, 0,
                              0x50, TCP_FLAG_SYN, 4096, 0, 0)
    pseudo = ipv4_pseudo_sum(src_b, dst_b, IP_PROTO_TCP, len(tcp_no_csum))
    csum = rfc1071_checksum(tcp_no_csum, pseudo)
    tcp = struct.pack("!HHIIBBHHH",
                      src_port & 0xFFFF, dst_port & 0xFFFF,
                      seq_num & 0xFFFFFFFF, 0,
                      0x50, TCP_FLAG_SYN, 4096, csum, 0)
    return build_ipv4_packet(src_ip, dst_ip, IP_PROTO_TCP, tcp, ip_id=ip_id)


def verify_tcp_rst_ack(pkt: bytes, expect_src: str, expect_dst: str,
                       expect_sport: int, expect_dport: int, expect_ack: int) -> dict:
    ip = parse_and_verify_ipv4(pkt)
    if ip["proto"] != IP_PROTO_TCP:
        raise ValueError(f"Expected TCP (6), got proto={ip['proto']}")
    if ip["src_ip"] != expect_src or ip["dst_ip"] != expect_dst:
        raise ValueError(f"IP mismatch: got {ip['src_ip']}->{ip['dst_ip']}")
    tcp = ip["payload"]
    if len(tcp) < 20:
        raise ValueError(f"Short TCP packet: {len(tcp)} B")
    pseudo = ipv4_pseudo_sum(ip["src_bytes"], ip["dst_bytes"], IP_PROTO_TCP, len(tcp))
    if rfc1071_checksum(tcp, pseudo) != 0:
        raise ValueError("TCP RFC 9293 checksum invalid")
    sport, dport, seq, ack, doff, flags, win, csum, urg = struct.unpack("!HHIIBBHHH", tcp[:20])
    if sport != expect_sport or dport != expect_dport:
        raise ValueError(f"TCP port mismatch: {sport}->{dport}")
    if (flags & (TCP_FLAG_RST | TCP_FLAG_ACK)) != (TCP_FLAG_RST | TCP_FLAG_ACK):
        raise ValueError(f"Expected RST+ACK (0x14), got flags=0x{flags:02x}")
    if ack != (expect_ack & 0xFFFFFFFF):
        raise ValueError(f"Expected TCP ACK={expect_ack:#x}, got {ack:#x}")
    return {"ip": ip, "src_port": sport, "dst_port": dport, "seq": seq, "ack": ack, "flags": flags, "checksum": csum}


def build_tcp_segment(src_ip: str, dst_ip: str, src_port: int, dst_port: int,
                      seq_num: int, ack_num: int, flags: int, payload: bytes = b"",
                      window: int = 4096, ip_id: int = 0x5110) -> bytes:
    src_b = socket.inet_aton(src_ip)
    dst_b = socket.inet_aton(dst_ip)
    tcp_no_csum = struct.pack(
        "!HHIIBBHHH",
        src_port & 0xFFFF, dst_port & 0xFFFF,
        seq_num & 0xFFFFFFFF, ack_num & 0xFFFFFFFF,
        0x50, flags & 0xFF, window & 0xFFFF, 0, 0,
    ) + payload
    pseudo = ipv4_pseudo_sum(src_b, dst_b, IP_PROTO_TCP, len(tcp_no_csum))
    csum = rfc1071_checksum(tcp_no_csum, pseudo)
    tcp = struct.pack(
        "!HHIIBBHHH",
        src_port & 0xFFFF, dst_port & 0xFFFF,
        seq_num & 0xFFFFFFFF, ack_num & 0xFFFFFFFF,
        0x50, flags & 0xFF, window & 0xFFFF, csum, 0,
    ) + payload
    return build_ipv4_packet(src_ip, dst_ip, IP_PROTO_TCP, tcp, ip_id=ip_id)


def parse_tcp_segment(ip_info: dict) -> dict:
    tcp = ip_info["payload"]
    if len(tcp) < 20:
        raise ValueError(f"Short TCP segment: {len(tcp)} B")
    pseudo = ipv4_pseudo_sum(ip_info["src_bytes"], ip_info["dst_bytes"], IP_PROTO_TCP, len(tcp))
    if rfc1071_checksum(tcp, pseudo) != 0:
        raise ValueError("TCP RFC 9293 checksum invalid")
    sport, dport, seq, ack, doff_b, flags, win, csum, urg = struct.unpack("!HHIIBBHHH", tcp[:20])
    hdr_len = ((doff_b >> 4) & 0xF) * 4
    if hdr_len < 20 or hdr_len > len(tcp):
        raise ValueError(f"Invalid TCP header length {hdr_len}")
    return {
        "src_port": sport,
        "dst_port": dport,
        "seq": seq,
        "ack": ack,
        "hdr_len": hdr_len,
        "flags": flags,
        "window": win,
        "checksum": csum,
        "payload": tcp[hdr_len:],
    }


def parse_dns_question(dns: bytes) -> dict:
    """Parse RFC 1035 DNS header + first question -> {txid, flags, qname, qtype, qclass, q_end}."""
    if len(dns) < 12:
        raise ValueError(f"Short DNS packet: {len(dns)} B")
    txid, flags, qdcount, ancount, nscount, arcount = struct.unpack("!HHHHHH", dns[:12])
    pos = 12
    labels = []
    while pos < len(dns):
        ln = dns[pos]
        pos += 1
        if ln == 0:
            break
        if (ln & 0xC0) == 0xC0 or ln > 63 or pos + ln > len(dns):
            raise ValueError("Malformed DNS QNAME")
        labels.append(dns[pos:pos + ln].decode("ascii", "replace"))
        pos += ln
    if pos + 4 > len(dns):
        raise ValueError("Truncated DNS QTYPE/QCLASS")
    qtype, qclass = struct.unpack("!HH", dns[pos:pos + 4])
    return {
        "txid": txid,
        "flags": flags,
        "qdcount": qdcount,
        "ancount": ancount,
        "qname": ".".join(labels),
        "qtype": qtype,
        "qclass": qclass,
        "q_end": pos + 4,
    }


def build_dns_a_reply(query_dns: bytes, ipv4_str: str, ttl: int = 60) -> bytes:
    """Synthesize a compact RFC 1035 DNS A-record response with 0xC00C name compression."""
    q = parse_dns_question(query_dns)
    q_section = query_dns[12:q["q_end"]]
    hdr = struct.pack("!HHHHHH", q["txid"], 0x8180, 1, 1, 0, 0)
    ans = struct.pack("!HHHIH4s", 0xC00C, DNS_TYPE_A, DNS_CLASS_IN, ttl, 4, socket.inet_aton(ipv4_str))
    return hdr + q_section + ans


def extract_first_dns_a(dns: bytes):
    """Extract first TYPE=A IPv4 string from an RFC 1035 DNS reply (or None)."""
    if len(dns) < 12:
        return None
    _, flags, qdcount, ancount, _, _ = struct.unpack("!HHHHHH", dns[:12])
    if not (flags & 0x8000) or (flags & 0x000F) != 0 or ancount == 0:
        return None
    pos = 12
    for _ in range(qdcount):
        while pos < len(dns):
            ln = dns[pos]
            if ln == 0:
                pos += 1
                break
            if (ln & 0xC0) == 0xC0:
                pos += 2
                break
            pos += 1 + ln
        pos += 4
    for _ in range(ancount):
        while pos < len(dns):
            ln = dns[pos]
            if ln == 0:
                pos += 1
                break
            if (ln & 0xC0) == 0xC0:
                pos += 2
                break
            pos += 1 + ln
        if pos + 10 > len(dns):
            return None
        rtype, rclass, _ttl, rdlen = struct.unpack("!HHIH", dns[pos:pos + 10])
        pos += 10
        if pos + rdlen > len(dns):
            return None
        if rtype == DNS_TYPE_A and rclass == DNS_CLASS_IN and rdlen == 4:
            return socket.inet_ntoa(dns[pos:pos + 4])
        pos += rdlen
    return None


def resolve_dns_real(query_dns: bytes, upstream: str = "1.1.1.1"):
    """Resolve a real DNS A query via upstream UDP:53, falling back to macOS system resolver."""
    q = parse_dns_question(query_dns)
    max_dns_len = SNT1_MAX_PAYLOAD - 28  # 476 B
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.settimeout(1.5)
        try:
            s.sendto(query_dns, (upstream, 53))
            raw_reply, _ = s.recvfrom(1024)
            ip = extract_first_dns_a(raw_reply)
            if ip is not None:
                if len(raw_reply) <= max_dns_len:
                    return raw_reply, ip, f"udp://{upstream}:53"
                # Upstream reply exceeded 1 SNT1 frame -> re-pack compactly with same resolved IP
                return build_dns_a_reply(query_dns, ip), ip, f"udp://{upstream}:53 (compact)"
        finally:
            s.close()
    except OSError:
        pass
    # Fallback: macOS system resolver (works even when corporate/hotel firewalls block UDP:53)
    infos = socket.getaddrinfo(q["qname"], None, socket.AF_INET, socket.SOCK_STREAM)
    ip = infos[0][4][0]
    return build_dns_a_reply(query_dns, ip), ip, "macos-resolver"


class UserspaceNatGateway:
    """Zero-sudo userspace IPv4/DNS/TCP NAT Gateway for Silo EL2 over SNT1 USB-C."""

    def __init__(self, dns_upstream: str = "1.1.1.1", verbose: bool = True,
                 mock_dns=None, mock_http=None):
        self.dns_upstream = dns_upstream
        self.verbose = verbose
        self.mock_dns = mock_dns
        self.mock_http = mock_http
        self.tcp_conns = {}
        self._next_iss = 0x51100000
        self._seq = 1
        self.last_dns = None
        self.last_http_req = b""
        self.last_http_resp = b""
        self.completed = False

    def _next_snt1_seq(self) -> int:
        s = self._seq & 0xFF
        self._seq = (self._seq + 1) & 0xFF
        return s

    def close_all(self) -> None:
        for conn in list(self.tcp_conns.values()):
            sock = conn.get("sock")
            if sock is not None:
                try:
                    sock.close()
                except OSError:
                    pass
        self.tcp_conns.clear()

    def handle_device_frame(self, frame_type: int, seq: int, payload: bytes) -> list:
        """Process one Pixel-initiated SNT1 frame -> list of reply SNT1 frames to send back."""
        if frame_type != SNT1_TYPE_IPV4:
            return []
        ip = parse_and_verify_ipv4(payload)

        # 1. ICMP Echo Request from Pixel -> reply immediately
        if ip["proto"] == IP_PROTO_ICMP:
            icmp = ip["payload"]
            if len(icmp) >= 8 and icmp[0] == ICMP_TYPE_ECHO_REQ and rfc1071_checksum(icmp) == 0:
                _, _, _, iid, iseq = struct.unpack("!BBHHH", icmp[:8])
                ipay = icmp[8:]
                rep_no = struct.pack("!BBHHH", ICMP_TYPE_ECHO_REPLY, 0, 0, iid, iseq) + ipay
                rcsum = rfc1071_checksum(rep_no)
                rep_icmp = struct.pack("!BBHHH", ICMP_TYPE_ECHO_REPLY, 0, rcsum, iid, iseq) + ipay
                rep_ip = build_ipv4_packet(ip["dst_ip"], ip["src_ip"], IP_PROTO_ICMP, rep_icmp, ip_id=ip["ip_id"])
                return [encode_snt1(SNT1_TYPE_IPV4, seq, rep_ip)]
            return []

        # 2. UDP:53 Real DNS Proxy
        if ip["proto"] == IP_PROTO_UDP:
            udp = ip["payload"]
            if len(udp) < 8:
                return []
            sport, dport, ulen, ucsum = struct.unpack("!HHHH", udp[:8])
            if ucsum != 0:
                pseudo = ipv4_pseudo_sum(ip["src_bytes"], ip["dst_bytes"], IP_PROTO_UDP, ulen)
                if rfc1071_checksum(udp[:ulen], pseudo) != 0:
                    return []
            if dport == 53:
                dns_q = udp[8:ulen]
                q = parse_dns_question(dns_q)
                if self.mock_dns is not None:
                    resolved_ip = self.mock_dns(q["qname"])
                    dns_rep = build_dns_a_reply(dns_q, resolved_ip)
                    via = "mock-dns"
                else:
                    dns_rep, resolved_ip, via = resolve_dns_real(dns_q, upstream=self.dns_upstream)
                self.last_dns = (q["qname"], resolved_ip, via)
                if self.verbose:
                    print(f"[NAT/DNS] {ip['src_ip']}:{sport} -> {ip['dst_ip']}:53  "
                          f"Q={q['qname']} (txid=0x{q['txid']:04x}) => A={resolved_ip} via {via}", flush=True)
                rep_ip = build_udp_packet(ip["dst_ip"], ip["src_ip"], 53, sport, dns_rep, ip_id=ip["ip_id"])
                return [encode_snt1(SNT1_TYPE_IPV4, self._next_snt1_seq(), rep_ip)]
            return []

        # 3. Real TCP Userspace Proxy (SYN -> SYN+ACK -> HTTP GET -> Real Internet HTTP Response -> FIN+ACK)
        if ip["proto"] == IP_PROTO_TCP:
            tcp = parse_tcp_segment(ip)
            key = (ip["src_ip"], tcp["src_port"], ip["dst_ip"], tcp["dst_port"])
            flags = tcp["flags"]

            # SYN: open real macOS TCP socket to dst_ip:dst_port
            if (flags & TCP_FLAG_SYN) and not (flags & TCP_FLAG_ACK):
                srv_iss = self._next_iss
                self._next_iss = (self._next_iss + 0x10000) & 0xFFFFFFFF
                sock = None
                if self.mock_http is None:
                    try:
                        sock = socket.create_connection((ip["dst_ip"], tcp["dst_port"]), timeout=5.0)
                        sock.settimeout(4.0)
                    except OSError as exc:
                        if self.verbose:
                            print(f"[NAT/TCP] connect {ip['dst_ip']}:{tcp['dst_port']} failed: {exc}", flush=True)
                        rst_ip = build_tcp_segment(
                            ip["dst_ip"], ip["src_ip"], tcp["dst_port"], tcp["src_port"],
                            0, tcp["seq"] + 1, TCP_FLAG_RST | TCP_FLAG_ACK,
                        )
                        return [encode_snt1(SNT1_TYPE_IPV4, self._next_snt1_seq(), rst_ip)]
                self.tcp_conns[key] = {
                    "sock": sock,
                    "srv_seq": (srv_iss + 1) & 0xFFFFFFFF,
                    "cli_seq": (tcp["seq"] + 1) & 0xFFFFFFFF,
                }
                if self.verbose:
                    print(f"[NAT/TCP] SYN {ip['src_ip']}:{tcp['src_port']} -> {ip['dst_ip']}:{tcp['dst_port']} "
                          f"=> CONNECTED, sending SYN+ACK (srv_iss=0x{srv_iss:08x})", flush=True)
                synack_ip = build_tcp_segment(
                    ip["dst_ip"], ip["src_ip"], tcp["dst_port"], tcp["src_port"],
                    srv_iss, tcp["seq"] + 1, TCP_FLAG_SYN | TCP_FLAG_ACK,
                )
                return [encode_snt1(SNT1_TYPE_IPV4, self._next_snt1_seq(), synack_ip)]

            conn = self.tcp_conns.get(key)
            if conn is None:
                return []

            if flags & TCP_FLAG_RST:
                if conn["sock"] is not None:
                    conn["sock"].close()
                self.tcp_conns.pop(key, None)
                return []

            # Data segment (e.g. Pixel's pure-Lean HTTP/1.0 GET request)
            if tcp["payload"]:
                self.last_http_req = tcp["payload"]
                conn["cli_seq"] = (tcp["seq"] + len(tcp["payload"])) & 0xFFFFFFFF
                if self.verbose:
                    first_line = tcp["payload"].split(b"\r\n", 1)[0].decode("ascii", "replace")
                    print(f"[NAT/TCP] TX {len(tcp['payload'])} B -> {ip['dst_ip']}:{tcp['dst_port']} ({first_line!r})",
                          flush=True)
                if self.mock_http is not None:
                    resp = self.mock_http(ip["dst_ip"], tcp["dst_port"], tcp["payload"])
                else:
                    sock = conn["sock"]
                    sock.sendall(tcp["payload"])
                    chunks = []
                    total = 0
                    while total < NAT_TCP_MAX_CHUNK:
                        try:
                            part = sock.recv(NAT_TCP_MAX_CHUNK - total)
                        except socket.timeout:
                            break
                        if not part:
                            break
                        chunks.append(part)
                        total += len(part)
                        if b"\r\n\r\n" in b"".join(chunks) and total >= 128:
                            break
                    resp = b"".join(chunks)[:NAT_TCP_MAX_CHUNK]
                self.last_http_resp = resp
                if self.verbose:
                    status_line = resp.split(b"\r\n", 1)[0].decode("ascii", "replace")
                    print(f"[NAT/TCP] RX {len(resp)} B <- {ip['dst_ip']}:{tcp['dst_port']} ({status_line!r})",
                          flush=True)
                data_ip = build_tcp_segment(
                    ip["dst_ip"], ip["src_ip"], tcp["dst_port"], tcp["src_port"],
                    conn["srv_seq"], conn["cli_seq"], TCP_FLAG_PSH | TCP_FLAG_ACK, resp,
                )
                conn["srv_seq"] = (conn["srv_seq"] + len(resp)) & 0xFFFFFFFF
                return [encode_snt1(SNT1_TYPE_IPV4, self._next_snt1_seq(), data_ip)]

            # FIN from Pixel -> acknowledge and tear down cleanly
            if flags & TCP_FLAG_FIN:
                conn["cli_seq"] = (tcp["seq"] + 1) & 0xFFFFFFFF
                finack_ip = build_tcp_segment(
                    ip["dst_ip"], ip["src_ip"], tcp["dst_port"], tcp["src_port"],
                    conn["srv_seq"], conn["cli_seq"], TCP_FLAG_FIN | TCP_FLAG_ACK,
                )
                conn["srv_seq"] = (conn["srv_seq"] + 1) & 0xFFFFFFFF
                if conn["sock"] is not None:
                    try:
                        conn["sock"].close()
                    except OSError:
                        pass
                self.tcp_conns.pop(key, None)
                self.completed = True
                if self.verbose:
                    print(f"[NAT/TCP] FIN {ip['src_ip']}:{tcp['src_port']} -> {ip['dst_ip']}:{tcp['dst_port']} "
                          f"=> CLOSED cleanly!", flush=True)
                return [encode_snt1(SNT1_TYPE_IPV4, self._next_snt1_seq(), finack_ip)]

        return []


def decode_pcie_probe_word(word: int) -> dict:
    tag = (word >> 48) & 0xFFFF
    return {
        "valid_tag": tag == 0x534E,
        "tag": f"0x{tag:04x}",
        "hsi0_pd_on": bool(word & 0x01),
        "hsi1_pd_on": bool(word & 0x02),
        "hsi2_always_on": bool(word & 0x04),
        "pcie0_modem_phy_bypass": bool(word & 0x08),
        "pcie1_wifi_phy_bypass": bool(word & 0x10),
        "s2mpu_hsi1_v9": bool(word & 0x20),
        "s2mpu_hsi2_v9": bool(word & 0x40),
        "modem_dma_locked": bool(word & 0x80),
        "s2mpu_hsi1_prot_en": (word >> 8) & 0xFF,
        "s2mpu_hsi2_prot_en": (word >> 16) & 0xFF,
        "pcie0_phy_raw": (word >> 24) & 0xF,
        "pcie1_phy_raw": (word >> 28) & 0xF,
        "hsi1_status_raw": (word >> 32) & 0xFF,
        "hsi0_status_raw": (word >> 40) & 0xFF,
    }


def decode_hello_ack(payload: bytes) -> dict:
    if len(payload) != 16:
        raise ValueError(f"Expected 16-byte HELLO_ACK payload, got {len(payload)}")
    dev_ip_b, host_ip_b, pcie_word = struct.unpack("<4s4sQ", payload)
    return {
        "device_ip": socket.inet_ntoa(dev_ip_b),
        "host_ip": socket.inet_ntoa(host_ip_b),
        "pcie_probe_raw": pcie_word,
        "pcie": decode_pcie_probe_word(pcie_word),
    }


# ============================================================================
# macOS libusb-1.0 Transport (Zero Pip Deps)
# ============================================================================

class SiloUsbLink:
    def __init__(self, vid: int = VID, pid: int = PID):
        self.vid = vid
        self.pid = pid
        self.lib = self._load_libusb()
        self.ctx = ctypes.c_void_p()
        self.handle = None
        self.rx_stream = bytearray()

    @staticmethod
    def _load_libusb():
        candidates = [
            "/opt/homebrew/lib/libusb-1.0.dylib",
            "/usr/local/lib/libusb-1.0.dylib",
            "libusb-1.0.dylib",
            "libusb-1.0.so.0",
        ]
        last_err = None
        for path in candidates:
            if os.path.sep in path and not os.path.exists(path):
                continue
            try:
                lib = ctypes.CDLL(path)
                lib.libusb_init.argtypes = [ctypes.POINTER(ctypes.c_void_p)]
                lib.libusb_exit.argtypes = [ctypes.c_void_p]
                lib.libusb_open_device_with_vid_pid.restype = ctypes.c_void_p
                lib.libusb_open_device_with_vid_pid.argtypes = [
                    ctypes.c_void_p, ctypes.c_uint16, ctypes.c_uint16
                ]
                lib.libusb_claim_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
                lib.libusb_release_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
                lib.libusb_close.argtypes = [ctypes.c_void_p]
                lib.libusb_bulk_transfer.argtypes = [
                    ctypes.c_void_p, ctypes.c_ubyte, ctypes.c_void_p, ctypes.c_int,
                    ctypes.POINTER(ctypes.c_int), ctypes.c_uint,
                ]
                return lib
            except OSError as exc:
                last_err = exc
        raise RuntimeError(f"Could not load libusb-1.0 (install via `brew install libusb`): {last_err}")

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
        raise RuntimeError(f"Silo EL2 USB gadget {self.vid:04x}:{self.pid:04x} not found within {timeout_s:.1f}s")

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

    def send_frame(self, frame: bytes, timeout_ms: int = 1000) -> None:
        tx = (ctypes.c_ubyte * len(frame)).from_buffer_copy(frame)
        sent = ctypes.c_int(0)
        rc = self.lib.libusb_bulk_transfer(self.handle, EP_OUT, tx, len(frame), ctypes.byref(sent), timeout_ms)
        if rc != 0 or sent.value != len(frame):
            raise RuntimeError(f"USB Bulk OUT failed: rc={rc}, sent={sent.value}/{len(frame)}")

    def recv_snt1(self, timeout_s: float = 2.0):
        buf = (ctypes.c_ubyte * 512)()
        deadline = time.monotonic() + timeout_s
        while time.monotonic() < deadline:
            res = extract_snt1_from_stream(self.rx_stream)
            if res is not None:
                return res
            rem_ms = max(20, int((deadline - time.monotonic()) * 1000))
            got = ctypes.c_int(0)
            rc = self.lib.libusb_bulk_transfer(self.handle, EP_IN, buf, 512, ctypes.byref(got), min(rem_ms, 200))
            if rc == 0 and got.value > 0:
                self.rx_stream.extend(bytes(buf[:got.value]))
            elif rc not in (0, -7):  # -7 == LIBUSB_ERROR_TIMEOUT
                raise RuntimeError(f"USB Bulk IN failed: rc={rc}")
        raise TimeoutError(f"No valid SNT1 reply received within {timeout_s:.2f}s")

    def exchange_snt1(self, frame_type: int, seq: int, payload: bytes, timeout_s: float = 2.0):
        frame = encode_snt1(frame_type, seq, payload)
        t0 = time.perf_counter()
        self.send_frame(frame)
        ftype, rseq, rpay = self.recv_snt1(timeout_s=timeout_s)
        rtt_ms = (time.perf_counter() - t0) * 1000.0
        return ftype, rseq, rpay, rtt_ms


# ============================================================================
# Offline Self-Test (Zero Hardware Needed + Optional Native SiloNet.c Loopback)
# ============================================================================

def _python_reference_silo_handler(rx_frame: bytes) -> bytes:
    """Pure-Python reference mirror of SiloNet.handleSnt1Frame for offline self-testing."""
    ftype, seq, payload = decode_snt1(rx_frame)
    if ftype == SNT1_TYPE_HELLO_REQ:
        assert len(payload) == 0
        # Simulated Pixel 9 Pro XL boot state: HSI0 ON, HSI1 ON, HSI2 ON, PCIe0/1 PHY isolated, Modem S2MPU locked
        pcie_word = (
            (0x534E << 48) | (0x01 << 40) | (0x01 << 32) | (0x00 << 24) |
            (0x00 << 16) | (0xFF << 8) | 0xE7
        )
        ack_pay = socket.inet_aton(DEFAULT_DEV_IP) + socket.inet_aton(DEFAULT_HOST_IP) + struct.pack("<Q", pcie_word)
        return encode_snt1(SNT1_TYPE_HELLO_ACK, seq, ack_pay)
    if ftype == SNT1_TYPE_IPV4:
        ip = parse_and_verify_ipv4(payload)
        if ip["proto"] == IP_PROTO_ICMP:
            icmp = ip["payload"]
            assert rfc1071_checksum(icmp) == 0
            itype, icode, _, iid, iseq = struct.unpack("!BBHHH", icmp[:8])
            assert itype == ICMP_TYPE_ECHO_REQ and icode == 0
            ipay = icmp[8:]
            rep_no_csum = struct.pack("!BBHHH", ICMP_TYPE_ECHO_REPLY, 0, 0, iid, iseq) + ipay
            rcsum = rfc1071_checksum(rep_no_csum)
            rep_icmp = struct.pack("!BBHHH", ICMP_TYPE_ECHO_REPLY, 0, rcsum, iid, iseq) + ipay
            rep_ip = build_ipv4_packet(ip["dst_ip"], ip["src_ip"], IP_PROTO_ICMP, rep_icmp, ip_id=ip["ip_id"])
            return encode_snt1(SNT1_TYPE_IPV4, seq, rep_ip)
        if ip["proto"] == IP_PROTO_UDP:
            udp = ip["payload"]
            sport, dport, ulen, ucsum = struct.unpack("!HHHH", udp[:8])
            if ucsum != 0:
                pseudo = ipv4_pseudo_sum(ip["src_bytes"], ip["dst_bytes"], IP_PROTO_UDP, ulen)
                assert rfc1071_checksum(udp, pseudo) == 0
            rep_ip = build_udp_packet(ip["dst_ip"], ip["src_ip"], dport, sport, udp[8:], ip_id=ip["ip_id"])
            return encode_snt1(SNT1_TYPE_IPV4, seq, rep_ip)
        if ip["proto"] == IP_PROTO_TCP:
            tcp = ip["payload"]
            pseudo = ipv4_pseudo_sum(ip["src_bytes"], ip["dst_bytes"], IP_PROTO_TCP, len(tcp))
            assert rfc1071_checksum(tcp, pseudo) == 0
            sport, dport, rseq, _, _, flags, _, _, _ = struct.unpack("!HHIIBBHHH", tcp[:20])
            ack_num = (rseq + 1) & 0xFFFFFFFF if (flags & (TCP_FLAG_SYN | TCP_FLAG_FIN)) else rseq
            rst_no_csum = struct.pack("!HHIIBBHHH", dport, sport, 0, ack_num, 0x50, TCP_FLAG_RST | TCP_FLAG_ACK, 0, 0, 0)
            rep_pseudo = ipv4_pseudo_sum(ip["dst_bytes"], ip["src_bytes"], IP_PROTO_TCP, 20)
            rcsum = rfc1071_checksum(rst_no_csum, rep_pseudo)
            rst_tcp = struct.pack("!HHIIBBHHH", dport, sport, 0, ack_num, 0x50, TCP_FLAG_RST | TCP_FLAG_ACK, 0, rcsum, 0)
            rep_ip = build_ipv4_packet(ip["dst_ip"], ip["src_ip"], IP_PROTO_TCP, rst_tcp, ip_id=ip["ip_id"])
            return encode_snt1(SNT1_TYPE_IPV4, seq, rep_ip)
    raise ValueError(f"Unhandled frame type {ftype}")


def run_self_test() -> int:
    tests = []

    # 1. CRC-16-CCITT canonical vector ("123456789" -> 0x29B1) & SNT1 magic precompute (0xEFE9)
    assert crc16_ccitt(b"123456789") == 0x29B1
    assert crc16_ccitt(SNT1_MAGIC) == 0xEFE9
    tests.append("CRC-16-CCITT ('123456789'==0x29B1, 'SN'==0xEFE9)")

    # 2. RFC 1071 canonical IPv4 header checksum test vector (0xB861)
    rfc_hdr = bytes.fromhex("450000730000400040110000c0a80001c0a800c7")
    assert rfc1071_checksum(rfc_hdr) == 0xB861
    rfc_hdr_ok = bytes.fromhex("45000073000040004011b861c0a80001c0a800c7")
    assert rfc1071_checksum(rfc_hdr_ok) == 0x0000
    tests.append("RFC 1071 IPv4 canonical vector (0xB861 -> 0x0000)")

    # 3. SNT1 disjointness from console commands ('F','P','U','B','H') and Beeper SBP1 (0xBE 0x50)
    assert SNT1_MAGIC[0] not in (ord("F"), ord("P"), ord("U"), ord("B"), ord("H"), 0xBE)
    # Stream extraction through interleaved ASCII noise + SBP1 bytes + false "SN" bytes
    real_frame = encode_snt1(SNT1_TYPE_HELLO_REQ, 7, b"")
    noisy = bytearray(b"BOOT LOG SN_FAKE \xbe\x50\x07\x01\x00\x00\x00\x00" + real_frame + b"TRAIL")
    extracted = extract_snt1_from_stream(noisy)
    assert extracted == (SNT1_TYPE_HELLO_REQ, 7, b"")
    assert bytes(noisy) == b"TRAIL"
    tests.append("SNT1 disjointness & noisy USB stream resync")

    # 4. Bad CRC & bad magic rejected
    bad = bytearray(real_frame)
    bad[-1] ^= 0xFF
    try:
        decode_snt1(bytes(bad))
        raise AssertionError("Should have rejected corrupted CRC")
    except ValueError:
        pass
    tests.append("SNT1 CRC corruption rejection")

    # 5. ICMP Echo Request -> Reply round-trip (both even and odd payload lengths!)
    for seq, pay in [(1, b"SILO-EL2-PING-01"), (2, b"ODD-LEN-PAYLOAD!1"), (3, b"")]:
        req_ip = build_icmp_echo_request(DEFAULT_HOST_IP, DEFAULT_DEV_IP, 0x5110, seq, pay)
        rep_frame = _python_reference_silo_handler(encode_snt1(SNT1_TYPE_IPV4, seq, req_ip))
        ft, rseq, rep_ip = decode_snt1(rep_frame)
        assert ft == SNT1_TYPE_IPV4 and rseq == seq
        v = verify_icmp_echo_reply(rep_ip, DEFAULT_DEV_IP, DEFAULT_HOST_IP, 0x5110, seq, pay)
        assert v["payload"] == pay
    tests.append("IPv4 + ICMP Echo Request->Reply (even/odd/empty payloads)")

    # 6. UDP Echo round-trip (even & odd payloads + RFC 768 checksum)
    for seq, msg in [(10, b"hello silo udp"), (11, b"odd1234")]:
        req_ip = build_udp_packet(DEFAULT_HOST_IP, DEFAULT_DEV_IP, 5110, 7, msg)
        rep_frame = _python_reference_silo_handler(encode_snt1(SNT1_TYPE_IPV4, seq, req_ip))
        ft, rseq, rep_ip = decode_snt1(rep_frame)
        assert ft == SNT1_TYPE_IPV4 and rseq == seq
        v = verify_udp_reply(rep_ip, DEFAULT_DEV_IP, DEFAULT_HOST_IP, 7, 5110, msg)
        assert v["payload"] == msg
    tests.append("IPv4 + UDP Echo round-trip + RFC 768 checksum")

    # 7. TCP SYN -> RST+ACK probe round-trip
    syn_ip = build_tcp_syn(DEFAULT_HOST_IP, DEFAULT_DEV_IP, 54321, 443, seq_num=0x01020304)
    rep_frame = _python_reference_silo_handler(encode_snt1(SNT1_TYPE_IPV4, 20, syn_ip))
    ft, rseq, rep_ip = decode_snt1(rep_frame)
    assert ft == SNT1_TYPE_IPV4 and rseq == 20
    verify_tcp_rst_ack(rep_ip, DEFAULT_DEV_IP, DEFAULT_HOST_IP, 443, 54321, 0x01020305)
    tests.append("IPv4 + TCP SYN -> RST+ACK + RFC 9293 checksum")

    # 8. HELLO_REQ -> HELLO_ACK PCIe Wi-Fi / 5G Modem PD telemetry decoding
    ack_frame = _python_reference_silo_handler(encode_snt1(SNT1_TYPE_HELLO_REQ, 99, b""))
    ft, rseq, ack_pay = decode_snt1(ack_frame)
    assert ft == SNT1_TYPE_HELLO_ACK and rseq == 99
    info = decode_hello_ack(ack_pay)
    assert info["device_ip"] == DEFAULT_DEV_IP and info["host_ip"] == DEFAULT_HOST_IP
    assert info["pcie"]["valid_tag"] and info["pcie"]["hsi0_pd_on"] and info["pcie"]["modem_dma_locked"]
    assert not info["pcie"]["pcie0_modem_phy_bypass"] and not info["pcie"]["pcie1_wifi_phy_bypass"]
    tests.append("SNT1 HELLO_ACK + Tensor G4 PCIe PD/S2MPU telemetry decode")

    # 9. Track 2A: RFC 1035 DNS A-record query -> compressed 0xC00C reply via UserspaceNatGateway
    gw = UserspaceNatGateway(
        verbose=False,
        mock_dns=lambda qn: "93.184.216.34" if qn == "example.com" else "1.1.1.1",
        mock_http=lambda dip, dport, req: b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<h1>Example Domain</h1>",
    )
    dns_q_raw = struct.pack("!HHHHHH", 0x5110, 0x0100, 1, 0, 0, 0) + b"\x07example\x03com\x00" + struct.pack("!HH", 1, 1)
    dns_q_ip = build_udp_packet(DEFAULT_DEV_IP, "1.1.1.1", 53051, 53, dns_q_raw)
    dns_replies = gw.handle_device_frame(SNT1_TYPE_IPV4, 1, dns_q_ip)
    assert len(dns_replies) == 1
    ft, _, dns_rep_ip = decode_snt1(dns_replies[0])
    assert ft == SNT1_TYPE_IPV4
    ip_rep = parse_and_verify_ipv4(dns_rep_ip)
    assert ip_rep["src_ip"] == "1.1.1.1" and ip_rep["dst_ip"] == DEFAULT_DEV_IP
    resolved = extract_first_dns_a(ip_rep["payload"][8:])
    assert resolved == "93.184.216.34"
    tests.append("Track 2A: RFC 1035 DNS A-record proxy (example.com -> 93.184.216.34)")

    # 10. Track 2A: Active TCP 3-way handshake + HTTP/1.0 GET -> HTTP 200 OK -> FIN+ACK
    iss = 0x10203040
    syn_pkt = build_tcp_segment(DEFAULT_DEV_IP, resolved, 51100, 80, iss, 0, TCP_FLAG_SYN)
    synack_frames = gw.handle_device_frame(SNT1_TYPE_IPV4, 2, syn_pkt)
    assert len(synack_frames) == 1
    _, _, synack_ip = decode_snt1(synack_frames[0])
    sa = parse_tcp_segment(parse_and_verify_ipv4(synack_ip))
    assert (sa["flags"] & (TCP_FLAG_SYN | TCP_FLAG_ACK)) == (TCP_FLAG_SYN | TCP_FLAG_ACK)
    assert sa["ack"] == iss + 1
    http_req = b"GET / HTTP/1.0\r\nHost: example.com\r\nConnection: close\r\n\r\n"
    get_pkt = build_tcp_segment(DEFAULT_DEV_IP, resolved, 51100, 80, iss + 1, sa["seq"] + 1,
                                TCP_FLAG_PSH | TCP_FLAG_ACK, http_req)
    http_frames = gw.handle_device_frame(SNT1_TYPE_IPV4, 3, get_pkt)
    assert len(http_frames) == 1
    _, _, http_ip = decode_snt1(http_frames[0])
    ht = parse_tcp_segment(parse_and_verify_ipv4(http_ip))
    assert ht["payload"].startswith(b"HTTP/1.1 200 OK")
    fin_pkt = build_tcp_segment(DEFAULT_DEV_IP, resolved, 51100, 80, iss + 1 + len(http_req),
                                ht["seq"] + len(ht["payload"]), TCP_FLAG_FIN | TCP_FLAG_ACK)
    fin_frames = gw.handle_device_frame(SNT1_TYPE_IPV4, 4, fin_pkt)
    assert len(fin_frames) == 1 and gw.completed
    tests.append("Track 2A: Userspace NAT TCP SYN->SYN+ACK->HTTP GET->200 OK->FIN+ACK")

    for i, name in enumerate(tests, 1):
        print(f"  [PASS {i}/{len(tests)}] {name}")
    print(f"ALL {len(tests)}/{len(tests)} SiloNet host bridge self-tests PASSED!")
    return 0


# ============================================================================
# Live USB-C Operations (`--probe`, `--ping`, `--udp-echo`, `--tcp-probe`)
# ============================================================================

def cmd_probe(link: SiloUsbLink) -> int:
    ftype, seq, payload, rtt_ms = link.exchange_snt1(SNT1_TYPE_HELLO_REQ, 1, b"")
    if ftype != SNT1_TYPE_HELLO_ACK:
        print(f"ERROR: Expected SNT1_TYPE_HELLO_ACK (3), got type={ftype}", file=sys.stderr)
        return 1
    info = decode_hello_ack(payload)
    p = info["pcie"]
    print(f"SNT1 HELLO_ACK in {rtt_ms:.2f} ms (seq={seq}):")
    print(f"  Silo EL2 IP       : {info['device_ip']}  <->  Mac Host IP: {info['host_ip']}")
    print(f"  PCIe Probe Word   : 0x{info['pcie_probe_raw']:016x} (tag={p['tag']})")
    print(f"  PMU HSI0 (USB-C)  : {'ON' if p['hsi0_pd_on'] else 'OFF'} (raw=0x{p['hsi0_status_raw']:02x})")
    print(f"  PMU HSI1 (Modem)  : {'ON' if p['hsi1_pd_on'] else 'OFF'} (raw=0x{p['hsi1_status_raw']:02x}) | "
          f"PCIe0 PHY={'BYPASS' if p['pcie0_modem_phy_bypass'] else 'ISOLATED'} | "
          f"S2MPU_HSI1={'v9' if p['s2mpu_hsi1_v9'] else '??'} PROT=0x{p['s2mpu_hsi1_prot_en']:02x} "
          f"({'DENY_ALL' if p['modem_dma_locked'] else 'OPEN'})")
    print(f"  HSI2 (UFS+Wi-Fi)  : {'ALWAYS-ON' if p['hsi2_always_on'] else '??'} | "
          f"PCIe1 BCM4390 PHY={'BYPASS' if p['pcie1_wifi_phy_bypass'] else 'ISOLATED'} | "
          f"S2MPU_HSI2={'v9' if p['s2mpu_hsi2_v9'] else '??'} PROT=0x{p['s2mpu_hsi2_prot_en']:02x}")
    return 0


def cmd_ping(link: SiloUsbLink, args) -> int:
    icmp_id = 0x5110
    if args.payload is not None:
        base_pay = args.payload.encode("utf-8")
    else:
        base_pay = bytes((i & 0xFF) for i in range(args.size))
    if 28 + len(base_pay) > SNT1_MAX_PAYLOAD:
        print(f"ERROR: ICMP payload too large (max {SNT1_MAX_PAYLOAD - 28} B)", file=sys.stderr)
        return 1

    print(f"PING {args.dst_ip} from {args.src_ip} over USB-C SNT1 ({len(base_pay)} data bytes):")
    rtts = []
    ok_cnt = 0
    for seq in range(1, args.count + 1):
        req_ip = build_icmp_echo_request(args.src_ip, args.dst_ip, icmp_id, seq, base_pay, ip_id=0x5100 + seq)
        try:
            ftype, rseq, rep_ip, rtt_ms = link.exchange_snt1(SNT1_TYPE_IPV4, seq & 0xFF, req_ip)
            if ftype != SNT1_TYPE_IPV4:
                raise ValueError(f"Expected SNT1_TYPE_IPV4, got {ftype}")
            v = verify_icmp_echo_reply(rep_ip, args.dst_ip, args.src_ip, icmp_id, seq, base_pay)
            ok_cnt += 1
            rtts.append(rtt_ms)
            print(f"  {len(rep_ip)} bytes from {v['ip']['src_ip']}: icmp_seq={seq} ttl={v['ip']['ttl']} "
                  f"ip_csum=0x{v['ip']['checksum']:04x} icmp_csum=0x{v['icmp_checksum']:04x} "
                  f"time={rtt_ms:.2f} ms [OK]")
        except Exception as exc:
            print(f"  seq={seq}: FAILED ({exc})", file=sys.stderr)
        if seq < args.count:
            time.sleep(0.25)

    loss = 100.0 * (args.count - ok_cnt) / max(1, args.count)
    print(f"--- {args.dst_ip} ping statistics ---")
    if rtts:
        print(f"{args.count} packets transmitted, {ok_cnt} received, {loss:.0f}% loss, "
              f"rtt min/avg/max = {min(rtts):.2f}/{sum(rtts)/len(rtts):.2f}/{max(rtts):.2f} ms")
    else:
        print(f"{args.count} packets transmitted, 0 received, 100% loss")
    return 0 if ok_cnt == args.count else 1


def cmd_udp_echo(link: SiloUsbLink, args) -> int:
    msg = args.message.encode("utf-8")
    if 28 + len(msg) > SNT1_MAX_PAYLOAD:
        print(f"ERROR: UDP payload too large (max {SNT1_MAX_PAYLOAD - 28} B)", file=sys.stderr)
        return 1
    req_ip = build_udp_packet(args.src_ip, args.dst_ip, args.sport, args.dport, msg)
    ftype, rseq, rep_ip, rtt_ms = link.exchange_snt1(SNT1_TYPE_IPV4, 1, req_ip)
    if ftype != SNT1_TYPE_IPV4:
        print(f"ERROR: Expected SNT1_TYPE_IPV4, got {ftype}", file=sys.stderr)
        return 1
    v = verify_udp_reply(rep_ip, args.dst_ip, args.src_ip, args.dport, args.sport, msg)
    print(f"UDP ECHO OK from {v['ip']['src_ip']}:{v['src_port']} -> {v['ip']['dst_ip']}:{v['dst_port']} "
          f"({len(v['payload'])} B, udp_csum=0x{v['udp_checksum']:04x}, rtt={rtt_ms:.2f} ms):")
    print(f"  payload = {v['payload'].decode('utf-8', 'replace')!r}")
    return 0


def cmd_tcp_probe(link: SiloUsbLink, args) -> int:
    seq0 = 0x10203040
    req_ip = build_tcp_syn(args.src_ip, args.dst_ip, args.sport, args.dport, seq_num=seq0)
    ftype, rseq, rep_ip, rtt_ms = link.exchange_snt1(SNT1_TYPE_IPV4, 1, req_ip)
    if ftype != SNT1_TYPE_IPV4:
        print(f"ERROR: Expected SNT1_TYPE_IPV4, got {ftype}", file=sys.stderr)
        return 1
    v = verify_tcp_rst_ack(rep_ip, args.dst_ip, args.src_ip, args.dport, args.sport, seq0 + 1)
    print(f"TCP PROBE OK from {v['ip']['src_ip']}:{v['src_port']} -> {v['ip']['dst_ip']}:{v['dst_port']} "
          f"flags=0x{v['flags']:02x}(RST+ACK) ack=0x{v['ack']:08x} csum=0x{v['checksum']:04x} "
          f"rtt={rtt_ms:.2f} ms")
    return 0


def cmd_gateway(link: SiloUsbLink, args, stop_on_complete: bool = False) -> int:
    gw = UserspaceNatGateway(dns_upstream=args.dns_upstream, verbose=True)
    if not stop_on_complete:
        print(f"=== Silo EL2 Zero-sudo Userspace NAT Gateway LIVE on {VID:04x}:{PID:04x} "
              f"(DNS upstream={args.dns_upstream}, Ctrl-C to stop) ===", flush=True)
    deadline = (time.monotonic() + args.timeout) if stop_on_complete else None
    buf = (ctypes.c_ubyte * 512)()
    try:
        while True:
            if deadline is not None and time.monotonic() >= deadline:
                break
            got = ctypes.c_int(0)
            rc = link.lib.libusb_bulk_transfer(link.handle, EP_IN, buf, 512, ctypes.byref(got), 100)
            if rc == 0 and got.value > 0:
                link.rx_stream.extend(bytes(buf[:got.value]))
            elif rc not in (0, -7):
                raise RuntimeError(f"USB Bulk IN failed: rc={rc}")
            while True:
                res = extract_snt1_from_stream(link.rx_stream)
                if res is None:
                    break
                ft, seq, pay = res
                for reply_frame in gw.handle_device_frame(ft, seq, pay):
                    link.send_frame(reply_frame)
                if stop_on_complete and gw.completed:
                    # Brief settle to capture any final device ACK / log line
                    time.sleep(0.15)
                    return _print_fetch_summary(gw)
    except KeyboardInterrupt:
        print("\nGateway stopped.", flush=True)
        return 0
    finally:
        gw.close_all()
    if stop_on_complete:
        return _print_fetch_summary(gw)
    return 0


def _print_fetch_summary(gw: UserspaceNatGateway) -> int:
    print("=== SILO EL2 REAL INTERNET FETCH SUMMARY ===", flush=True)
    if gw.last_dns:
        qname, ip, via = gw.last_dns
        print(f"  DNS Resolved : {qname} -> {ip} ({via})", flush=True)
    else:
        print("  DNS Resolved : (none)", flush=True)
    if gw.last_http_resp:
        text = gw.last_http_resp.decode("utf-8", "replace")
        status_line = text.split("\r\n", 1)[0]
        body = text.split("\r\n\r\n", 1)[1] if "\r\n\r\n" in text else ""
        print(f"  HTTP Status  : {status_line}", flush=True)
        print(f"  HTTP Bytes   : {len(gw.last_http_resp)} B delivered to Pure-Lean EL2", flush=True)
        if body:
            preview = body.strip().replace("\r", " ").replace("\n", " ")[:120]
            print(f"  Body Preview : {preview!r}", flush=True)
    else:
        print("  HTTP Status  : (no HTTP response received)", flush=True)
    return 0 if (gw.last_dns and gw.last_http_resp) else 1


def cmd_fetch_test(link: SiloUsbLink, args) -> int:
    print(f"Sending 'W' over USB-C {VID:04x}:{PID:04x} -> triggering live Pure-Lean DNS + TCP + HTTP GET...", flush=True)
    link.send_frame(b"W")
    return cmd_gateway(link, args, stop_on_complete=True)


def main() -> int:
    ap = argparse.ArgumentParser(description="Silo EL2 USB-C SNT1 IPv4/ICMP/UDP/TCP Host Bridge & NAT Gateway")
    ap.add_argument("--self-test", action="store_true", help="Run offline protocol, DNS & NAT gateway unit tests")
    ap.add_argument("--probe", action="store_true", help="Send SNT1 HELLO_REQ and decode Pixel 9 Pro XL PCIe/S2MPU telemetry")
    ap.add_argument("--ping", action="store_true", help="Send real IPv4 ICMP Echo Request(s) over USB-C SNT1")
    ap.add_argument("--udp-echo", action="store_true", help="Send real IPv4 UDP Echo datagram over USB-C SNT1")
    ap.add_argument("--tcp-probe", action="store_true", help="Send real IPv4 TCP SYN probe over USB-C SNT1")
    ap.add_argument("--gateway", action="store_true", help="Run zero-sudo userspace DNS + TCP NAT gateway over USB-C SNT1")
    ap.add_argument("--fetch-test", action="store_true", help="Send 'W' to trigger Pixel DNS + TCP + HTTP GET and proxy real internet")
    ap.add_argument("--dns-upstream", type=str, default="1.1.1.1", help="Upstream DNS resolver for NAT gateway (default: 1.1.1.1)")
    ap.add_argument("--count", type=int, default=4, help="Ping count (default: 4)")
    ap.add_argument("--size", type=int, default=32, help="Ping data payload size in bytes (default: 32)")
    ap.add_argument("--payload", type=str, default=None, help="Explicit UTF-8 ICMP ping payload")
    ap.add_argument("--sport", type=int, default=5110, help="Host UDP/TCP source port (default: 5110)")
    ap.add_argument("--dport", type=int, default=7, help="Device UDP/TCP destination port (default: 7)")
    ap.add_argument("--message", type=str, default="Hello Pure-Lean Silo EL2!", help="UDP echo message")
    ap.add_argument("--src-ip", type=str, default=DEFAULT_HOST_IP, help=f"Host tunnel IPv4 (default: {DEFAULT_HOST_IP})")
    ap.add_argument("--dst-ip", type=str, default=DEFAULT_DEV_IP, help=f"Device tunnel IPv4 (default: {DEFAULT_DEV_IP})")
    ap.add_argument("--timeout", type=float, default=12.0, help="USB open / fetch timeout seconds (default: 12.0)")
    args = ap.parse_args()

    if args.self_test:
        return run_self_test()

    if not (args.probe or args.ping or args.udp_echo or args.tcp_probe or args.gateway or args.fetch_test):
        ap.print_help()
        return 1

    link = SiloUsbLink()
    link.open(timeout_s=args.timeout)
    try:
        rc = 0
        if args.probe:
            rc |= cmd_probe(link)
        if args.ping:
            rc |= cmd_ping(link, args)
        if args.udp_echo:
            rc |= cmd_udp_echo(link, args)
        if args.tcp_probe:
            rc |= cmd_tcp_probe(link, args)
        if args.fetch_test:
            rc |= cmd_fetch_test(link, args)
        if args.gateway:
            rc |= cmd_gateway(link, args, stop_on_complete=False)
        return rc
    finally:
        link.close()


if __name__ == "__main__":
    raise SystemExit(main())
