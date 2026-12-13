#!/usr/bin/env python3
"""Silo EL2 Broadcom BCM4390 Wi-Fi 7 Inspector, UFS Boot Monitor, 802.11 Scanner & WPA2 Join CLI
(`SWF1` over USB-C 18d1:5110).

Zero pip dependencies — uses macOS libusb-1.0 via ctypes (`EP1 OUT 0x01`, `EP1 IN 0x81`).
Speaks the `SWF1` (`0x57 0x46`, "WF") binary protocol implemented in `drivers/wifi/SiloWifiMsgBuf.lean`,
cleanly disjoint from `SBP1` (`0xBE 0x50`) and `SNT1` (`0x53 0x4E`).
Zero hardcoded SSIDs or passphrases: `--join` / `--psk` pass credentials dynamically at runtime.

Usage:
  python3 wifi_ctl.py --self-test
  python3 wifi_ctl.py --info [--powerup]
  python3 wifi_ctl.py --bar0-read 0x18000000 0x00
  python3 wifi_ctl.py --boot-ufs
  python3 wifi_ctl.py --scan
  python3 wifi_ctl.py --join <SSID> --psk <PASSPHRASE>
  python3 wifi_ctl.py --upload-fw fw_bcmdhd.bin [--nvram bcmdhd.cal] [--tcm-size 0x240000] [--boot]
"""
import argparse
import ctypes
import getpass
import os
import re
import struct
import sys
import time

# Silo EL2 High-Speed USB-C Bulk Gadget (SiloUsb.lean)
VID = 0x18D1
PID = 0x5110
EP_OUT = 0x01
EP_IN = 0x81

# SWF1 Framing Constants (must match drivers/wifi/SiloWifiMsgBuf.lean bit-for-bit)
SWF1_MAGIC = b"WF"          # 0x57, 0x46
SWF1_HEADER_LEN = 8
SWF1_MAX_TCM_CHUNK = 480    # 8 hdr + 8 tcm_hdr + 480 data = 496 <= 512 B HS USB Bulk
SWF1_MAX_PAYLOAD = 496
SWF1_MAX_FRAME = 512

WF_CMD_INFO_REQ = 1
WF_CMD_BAR0_RD = 2
WF_CMD_TCM_WRITE = 3
WF_CMD_ARM_BOOT = 4
WF_CMD_SCAN_REQ = 5
WF_CMD_JOIN_REQ = 6

WF_ACK_INFO = 0x81
WF_ACK_BAR0_RD = 0x82
WF_ACK_TCM_WRITE = 0x83
WF_ACK_ARM_BOOT = 0x84
WF_ACK_SCAN = 0x85
WF_ACK_JOIN = 0x86

# Broadcom MsgBuf & WLC constants (AOSP bcm4390 bcmmsgbuf.h / bcmpcie.h / wlioctl.h / wlioctl_defs.h)
MSG_TYPE_IOCTLPTR_REQ = 0x09
MSG_TYPE_IOCTLPTR_REQ_ACK = 0x0A
MSG_TYPE_IOCTLRESP_BUF_POST = 0x0B
MSG_TYPE_IOCTL_CMPLT = 0x0C
MSG_TYPE_EVENT_BUF_POST = 0x0D
MSG_TYPE_WL_EVENT = 0x0E

WLC_UP = 2
WLC_SET_INFRA = 20
WLC_SET_AUTH = 22
WLC_SET_SSID = 26
WLC_SCAN = 50
WLC_SET_WSEC = 134
WLC_SET_WPA_AUTH = 165
WLC_GET_VAR = 262
WLC_SET_VAR = 263
WLC_SET_WSEC_PMK = 268

AES_ENABLED = 0x04
WPA2_AUTH_PSK = 0x80
WSEC_PASSPHRASE = 1
WSEC_PMK_PAYLOAD_LEN = 264  # sizeof(wsec_pmk_t)=262 padded to 4B alignment
WLC_SSID_PAYLOAD_LEN = 36

WL_BSS_INFO_VER_109 = 109
WL_BSS_MIN_LEN = 0x7C

WIFI_DMA_CAGE_BASE = 0x90200000
WIFI_DMA_CAGE_END = 0x90400000

DMA_REGION_OFFSETS = (
    0x00000,  # 0: H2D_CTRL_SUBMIT   (4 KiB)
    0x01000,  # 1: H2D_RXPOST        (4 KiB)
    0x02000,  # 2: D2H_CTRL_COMPLETE (4 KiB)
    0x03000,  # 3: D2H_TX_COMPLETE   (4 KiB)
    0x04000,  # 4: D2H_RX_COMPLETE   (4 KiB)
    0x05000,  # 5: h2d_w_idx_hostaddr (1 KiB)
    0x05400,  # 6: h2d_r_idx_hostaddr (1 KiB)
    0x05800,  # 7: d2h_w_idx_hostaddr (1 KiB)
    0x05C00,  # 8: d2h_r_idx_hostaddr (1 KiB)
    0x06000,  # 9: host_dma_scratch_buffer (4 KiB)
    0x07000,  # 10: IOCTL_REQ_BUF  (4 KiB)
    0x08000,  # 11: IOCTL_RESP_BUF (8 KiB)
    0x0A000,  # 12: EVENT_BUF_POOL (32 KiB)
    0x12000,  # 13: RX_DATA_POOL   (128 KiB)
)


# ============================================================================
# CRC-16-CCITT & SWF1 Codec (Bit-Identical to SiloWifiMsgBuf.lean)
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


def encode_swf1(cmd_type: int, seq: int, payload: bytes = b"") -> bytes:
    if len(payload) > SWF1_MAX_PAYLOAD:
        raise ValueError(f"SWF1 payload {len(payload)} exceeds max {SWF1_MAX_PAYLOAD}")
    prefix = struct.pack("<2sBBH", SWF1_MAGIC, cmd_type & 0xFF, seq & 0xFF, len(payload))
    crc = crc16_ccitt(prefix + payload)
    return prefix + struct.pack("<H", crc) + payload


def decode_swf1(frame: bytes):
    if len(frame) < SWF1_HEADER_LEN or len(frame) > SWF1_MAX_FRAME:
        raise ValueError(f"Invalid SWF1 length {len(frame)}")
    magic, cmd, seq, plen, rx_crc = struct.unpack("<2sBBHH", frame[:SWF1_HEADER_LEN])
    if magic != SWF1_MAGIC:
        raise ValueError(f"Bad SWF1 magic {magic!r}")
    if SWF1_HEADER_LEN + plen != len(frame):
        raise ValueError(f"SWF1 len mismatch: hdr={plen} actual={len(frame) - SWF1_HEADER_LEN}")
    calc = crc16_ccitt(frame[:6] + frame[SWF1_HEADER_LEN:])
    if calc != rx_crc:
        raise ValueError(f"SWF1 CRC-16 mismatch: rx=0x{rx_crc:04x} calc=0x{calc:04x}")
    return cmd, seq, frame[SWF1_HEADER_LEN:]


def extract_swf1_from_stream(buf: bytearray):
    valid_cmds = {
        WF_CMD_INFO_REQ, WF_CMD_BAR0_RD, WF_CMD_TCM_WRITE, WF_CMD_ARM_BOOT,
        WF_CMD_SCAN_REQ, WF_CMD_JOIN_REQ,
        WF_ACK_INFO, WF_ACK_BAR0_RD, WF_ACK_TCM_WRITE, WF_ACK_ARM_BOOT,
        WF_ACK_SCAN, WF_ACK_JOIN,
    }
    while True:
        idx = buf.find(SWF1_MAGIC)
        if idx < 0:
            if len(buf) > 0 and buf[-1] == SWF1_MAGIC[0]:
                del buf[:-1]
            else:
                buf.clear()
            return None
        if idx > 0:
            del buf[:idx]
        if len(buf) < SWF1_HEADER_LEN:
            return None
        _, cmd, seq, plen, rx_crc = struct.unpack("<2sBBHH", buf[:SWF1_HEADER_LEN])
        if cmd not in valid_cmds or plen > SWF1_MAX_PAYLOAD:
            del buf[:1]
            continue
        need = SWF1_HEADER_LEN + plen
        if len(buf) < need:
            return None
        cand = bytes(buf[:need])
        if crc16_ccitt(cand[:6] + cand[SWF1_HEADER_LEN:]) != rx_crc:
            del buf[:1]
            continue
        del buf[:need]
        return cmd, seq, cand[SWF1_HEADER_LEN:]


# ============================================================================
# Broadcom MsgBuf, Host DMA Rings, 802.11 EScan, WPA2-PSK & NVRAM Helpers
# ============================================================================

def msgbuf_ring_base(dma_base: int, ring_id: int) -> int:
    if (dma_base & 0xFFF) != 0 or not (0 <= ring_id < len(DMA_REGION_OFFSETS)):
        return 0
    return dma_base + DMA_REGION_OFFSETS[ring_id]


def build_ring_mem_16b(dma_base: int, ring_id: int, rev7: bool = True) -> bytes:
    """Exact 16-byte AOSP bcmpcie.h ring_mem_t descriptor."""
    ring_types = (0x01, 0x03, 0x01, 0x02, 0x03)
    item_lens = (40, 32, 24, 24, 40) if rev7 else (32, 32, 24, 16, 32)
    base = msgbuf_ring_base(dma_base, ring_id)
    return struct.pack(
        "<HBBHHII",
        ring_id, ring_types[ring_id], 0, 64, item_lens[ring_id],
        base & 0xFFFFFFFF, (base >> 32) & 0xFFFFFFFF,
    )


def build_ioctl_req_32b(cmd: int, req_id: int, trans_id: int, buf_len: int,
                        dma_lo: int, dma_hi: int = 0) -> bytes:
    """Exact 32-byte AOSP bcmmsgbuf.h ioctl_req_msg_t core descriptor."""
    return struct.pack(
        "<BBBBI I HHH 6x II",
        MSG_TYPE_IOCTLPTR_REQ, 0, 0, 0, req_id & 0xFFFFFFFF,
        cmd & 0xFFFFFFFF,
        trans_id & 0xFFFF, buf_len & 0xFFFF, buf_len & 0xFFFF,
        dma_lo & 0xFFFFFFFF, dma_hi & 0xFFFFFFFF,
    )


def build_ioctl_req_40b(cmd: int, req_id: int, trans_id: int, in_len: int,
                        out_len: int, dma_phys: int) -> bytes:
    """Exact 40-byte AOSP bcmmsgbuf.h ioctl_req_msg_t (H2DRING_CTRL_SUB_ITEMSIZE=40)."""
    return struct.pack(
        "<BBBBI I HHH 6x II II",
        MSG_TYPE_IOCTLPTR_REQ, 0, 0, 0, req_id & 0xFFFFFFFF,
        cmd & 0xFFFFFFFF,
        trans_id & 0xFFFF, in_len & 0xFFFF, out_len & 0xFFFF,
        dma_phys & 0xFFFFFFFF, (dma_phys >> 32) & 0xFFFFFFFF,
        0, 0,
    )


def build_ioctl_comp_resp_24b(msg_type: int, status: int, ring_id: int,
                              resp_len: int, trans_id: int, cmd: int,
                              req_id: int = 1) -> bytes:
    """Exact 24-byte AOSP bcmmsgbuf.h ioctl_comp_resp_msg_t (D2HRING_CTRL_CMPLT_ITEMSIZE=24)."""
    return struct.pack(
        "<BBBB I hH HH II",
        msg_type & 0xFF, 0, 0, 0, req_id & 0xFFFFFFFF,
        status, ring_id & 0xFFFF,
        resp_len & 0xFFFF, trans_id & 0xFFFF,
        cmd & 0xFFFFFFFF, 0,
    )


def build_escan_payload(sync_id: int = 1) -> bytes:
    """Exact WLC_SET_VAR 'escan\\0' + 72-byte wl_escan_params_v1_t (78 B)."""
    hdr = b"escan\x00" + struct.pack("<IHH", 1, 1, sync_id & 0xFFFF)
    ssid = struct.pack("<I32s", 0, b"")
    scan_tail = struct.pack("<6sBBiiiii", b"\xFF" * 6, 2, 0, -1, -1, -1, -1, 0)
    return hdr + ssid + scan_tail


def build_wsec_pmk_payload(passphrase: str) -> bytes:
    """Exact 264-byte 4B-aligned AOSP wlioctl.h wsec_pmk_t (key_len + WSEC_PASSPHRASE + key[256])."""
    psk_b = passphrase.encode("utf-8")
    if not (8 <= len(psk_b) <= 64):
        raise ValueError(f"WPA2-PSK passphrase must be 8..64 bytes, got {len(psk_b)}")
    buf = bytearray(WSEC_PMK_PAYLOAD_LEN)
    struct.pack_into("<HH", buf, 0, len(psk_b), WSEC_PASSPHRASE)
    buf[4:4 + len(psk_b)] = psk_b
    return bytes(buf)


def build_wlc_ssid_payload(ssid: str) -> bytes:
    """Exact 36-byte AOSP wlioctl.h wlc_ssid_t."""
    ssid_b = ssid.encode("utf-8")
    if not (1 <= len(ssid_b) <= 32):
        raise ValueError(f"SSID must be 1..32 bytes, got {len(ssid_b)}")
    buf = bytearray(WLC_SSID_PAYLOAD_LEN)
    struct.pack_into("<I", buf, 0, len(ssid_b))
    buf[4:4 + len(ssid_b)] = ssid_b
    return bytes(buf)


def build_wl_bss_info(ssid: str, channel: int, rssi_dbm: int,
                      wpa2: bool = True, wpa3_sae: bool = False,
                      bssid: bytes = b"\x00\x11\x22\x33\x44\x55") -> bytes:
    """Build a spec-exact wl_bss_info_t (v109) record for testing & verification."""
    ssid_b = ssid.encode("utf-8")[:32]
    ies = bytearray()
    ies.extend(bytes([0x00, len(ssid_b)]) + ssid_b)
    ies.extend(bytes([0x03, 0x01, channel & 0xFF]))
    if wpa2 or wpa3_sae:
        akm_type = 0x08 if wpa3_sae else 0x02
        rsn_body = struct.pack("<H4sH4sH4sH",
                               1, b"\x00\x0F\xAC\x04",
                               1, b"\x00\x0F\xAC\x04",
                               1, bytes([0x00, 0x0F, 0xAC, akm_type]), 0)
        ies.extend(bytes([0x30, len(rsn_body)]) + rsn_body)

    hdr = bytearray(WL_BSS_MIN_LEN)
    total_len = WL_BSS_MIN_LEN + len(ies)
    struct.pack_into("<II", hdr, 0x00, WL_BSS_INFO_VER_109, total_len)
    hdr[0x08:0x0E] = bssid[:6]
    struct.pack_into("<HH", hdr, 0x0E, 100, 0x0411)
    hdr[0x12] = len(ssid_b)
    hdr[0x13:0x13 + len(ssid_b)] = ssid_b
    struct.pack_into("<H", hdr, 0x48, 0x1000 | (channel & 0xFF))
    struct.pack_into("<h", hdr, 0x4E, rssi_dbm)
    hdr[0x58] = channel & 0xFF
    struct.pack_into("<H", hdr, 0x74, WL_BSS_MIN_LEN)
    struct.pack_into("<I", hdr, 0x78, len(ies))
    return bytes(hdr) + bytes(ies)


def parse_wl_bss_info(buf: bytes) -> dict:
    if len(buf) < WL_BSS_MIN_LEN:
        raise ValueError("Short wl_bss_info_t")
    ver, rec_len = struct.unpack_from("<II", buf, 0)
    if ver not in (109, 110) or rec_len < WL_BSS_MIN_LEN or rec_len > len(buf):
        raise ValueError(f"Invalid wl_bss_info_t ver={ver} len={rec_len}")
    bssid = ":".join(f"{b:02x}" for b in buf[0x08:0x0E])
    ssid_len = min(buf[0x12], 32)
    ssid = buf[0x13:0x13 + ssid_len].decode("utf-8", "replace")
    chanspec = struct.unpack_from("<H", buf, 0x48)[0]
    rssi = struct.unpack_from("<h", buf, 0x4E)[0]
    ctl_ch = buf[0x58] or (chanspec & 0xFF)
    ie_off = struct.unpack_from("<H", buf, 0x74)[0]
    ie_len = struct.unpack_from("<I", buf, 0x78)[0]
    rsn_flag = 0
    pos = ie_off
    end = min(rec_len, ie_off + ie_len)
    while pos + 2 <= end:
        tag, ln = buf[pos], buf[pos + 1]
        data = buf[pos + 2:pos + 2 + ln]
        if pos + 2 + ln > end:
            break
        if tag == 0x30:
            rsn_flag |= 1
            if b"\x00\x0F\xAC\x08" in data:
                rsn_flag |= 2
        pos += 2 + ln
    return {
        "version": ver, "ssid": ssid, "bssid": bssid,
        "channel": ctl_ch, "rssi_dbm": rssi, "rsn_flag": rsn_flag,
    }


def security_label(rsn_flag: int) -> str:
    if (rsn_flag & 3) == 3:
        return "WPA2/WPA3-SAE"
    if rsn_flag & 2:
        return "WPA3-SAE"
    if rsn_flag & 1:
        return "WPA2-PSK"
    return "OPEN"


def encode_wf_scan_ack_payload(aps: list, status: int = 0, flags: int = 0) -> bytes:
    """Pack compact WF_ACK_SCAN (0x85) payload: status(u8)|count(u8)|flags(u16)|records."""
    body = bytearray()
    count = 0
    for ap in aps:
        ssid_b = ap["ssid"].encode("utf-8")[:32]
        bssid_b = bytes(int(x, 16) for x in ap["bssid"].split(":")) if isinstance(ap["bssid"], str) else ap["bssid"][:6]
        rec = struct.pack("<BBbB6s", len(ssid_b), ap["channel"] & 0xFF,
                          max(-128, min(127, int(ap["rssi_dbm"]))),
                          ap.get("rsn_flag", 0) & 0xFF, bssid_b) + ssid_b
        if 4 + len(body) + len(rec) > SWF1_MAX_PAYLOAD:
            break
        body.extend(rec)
        count += 1
    return struct.pack("<BBH", status & 0xFF, count & 0xFF, flags & 0xFFFF) + bytes(body)


def decode_wf_scan_ack(payload: bytes) -> dict:
    if len(payload) < 4:
        raise ValueError(f"Short WF_ACK_SCAN payload ({len(payload)} B)")
    status, count, flags = struct.unpack_from("<BBH", payload, 0)
    aps = []
    pos = 4
    for _ in range(count):
        if pos + 10 > len(payload):
            break
        ssid_len, ch, rssi, rsn = struct.unpack_from("<BBbB", payload, pos)
        bssid_b = payload[pos + 4:pos + 10]
        pos += 10
        if pos + ssid_len > len(payload):
            break
        ssid = payload[pos:pos + ssid_len].decode("utf-8", "replace")
        pos += ssid_len
        aps.append({
            "ssid": ssid,
            "bssid": ":".join(f"{b:02x}" for b in bssid_b),
            "channel": ch,
            "rssi_dbm": rssi,
            "rsn_flag": rsn,
            "security": security_label(rsn),
        })
    return {"status": status, "count": count, "flags": flags, "aps": aps}


def format_scan_table(aps: list) -> str:
    lines = [
        f"{'#':>2}  {'SSID':<32}  {'BSSID':<17}  {'CH':>3}  {'RSSI':>7}  {'SECURITY'}",
        f"{'--':>2}  {'-'*32}  {'-'*17}  {'---':>3}  {'-------':>7}  {'-'*14}",
    ]
    ordered = sorted(aps, key=lambda a: a.get("rssi_dbm", -100), reverse=True)
    for i, ap in enumerate(ordered, 1):
        ssid = ap["ssid"] if ap["ssid"] else "<hidden>"
        sec = ap.get("security") or security_label(ap.get("rsn_flag", 0))
        lines.append(
            f"{i:>2}  {ssid:<32}  {ap['bssid']:<17}  {ap['channel']:>3}  {ap['rssi_dbm']:>4} dBm  {sec}"
        )
    if not ordered:
        lines.append("    (no 802.11 access points reported)")
    return "\n".join(lines)


def encode_wf_join_req_payload(ssid: str, passphrase: str = "") -> bytes:
    """Dynamic runtime SWF1 WF_CMD_JOIN_REQ (6) payload: ssidLen|pskLen|ssid|psk."""
    ssid_b = ssid.encode("utf-8")
    psk_b = passphrase.encode("utf-8")
    if not (1 <= len(ssid_b) <= 32):
        raise ValueError(f"SSID length must be 1..32 bytes, got {len(ssid_b)}")
    if len(psk_b) != 0 and not (8 <= len(psk_b) <= 64):
        raise ValueError(f"WPA2-PSK passphrase must be 8..64 bytes (or empty for open), got {len(psk_b)}")
    return struct.pack("<BB", len(ssid_b), len(psk_b)) + ssid_b + psk_b


def decode_wf_join_ack(payload: bytes) -> dict:
    if len(payload) != 8:
        raise ValueError(f"Expected 8-byte WF_ACK_JOIN payload, got {len(payload)}")
    w0, w1 = struct.unpack("<II", payload)
    step_mask = w0 & 0xFFFF
    status = (w0 >> 16) & 0xFFFF
    link_state = w1 & 0xFFFF
    fw_err = (w1 >> 16) & 0xFFFF
    if fw_err >= 0x8000:
        fw_err -= 0x10000
    step_names = [
        (0x01, "sup_wpa"), (0x02, "infra"), (0x04, "auth"),
        (0x08, "wsec_aes"), (0x10, "wpa2_psk"), (0x20, "wsec_pmk"),
        (0x40, "pmk_zeroized"), (0x80, "set_ssid"),
    ]
    steps = [name for bit, name in step_names if step_mask & bit]
    return {
        "step_mask": step_mask, "steps": steps, "status": status,
        "link_state": link_state, "fw_err": fw_err,
    }


def parse_boot_ufs_log(text: str) -> dict:
    """Extract structured telemetry from live Pixel 'f' UFS->TCM boot stream."""
    out = {}
    for key in ("fwIno", "fwSize", "fwBytes", "calBytes", "armWrap",
                "halt", "boot", "tcm", "shared", "ringInfo"):
        m = re.search(rf"\b{key}=(0x[0-9a-fA-F]+|[0-9a-fA-F]+)", text)
        if m:
            raw = m.group(1)
            out[key] = int(raw, 16)
    m_mac = re.search(r"\bMAC=([0-9a-fA-F:]{17})", text)
    if m_mac:
        out["mac"] = m_mac.group(1)
    m_ver = re.search(r"\bVER=([^\r\n]+)", text)
    if m_ver:
        out["ver"] = m_ver.group(1).strip()
    return out


def parse_dhcp_log(text: str) -> dict:
    """Extract live Wi-Fi 7 DHCP/ARP/Ping/DNS/HTTP telemetry from Pixel 'd' output."""
    out = {}
    for key, pat in (
        ("ip", r"\bIP=(\d+\.\d+\.\d+\.\d+)"),
        ("mask", r"\bMASK=(\d+\.\d+\.\d+\.\d+)"),
        ("gw", r"\bGW=(\d+\.\d+\.\d+\.\d+)"),
        ("dns", r"\bDNS=(\d+\.\d+\.\d+\.\d+)"),
        ("mac", r"\bMAC=([0-9a-fA-F:]{17})"),
        ("bssid", r"\bBSSID=([0-9a-fA-F:]{17})"),
        ("http_status", r"WIFI HTTP\([^)]*\):\s*OK\s+STATUS=(\d+)"),
    ):
        m = re.search(pat, text)
        if m:
            out[key] = m.group(1)
    m_dns_ip = re.search(r"WIFI DNS\([^)]*\):\s*OK\s+IP=(\d+\.\d+\.\d+\.\d+)", text)
    if m_dns_ip:
        out["dns_resolved_ip"] = m_dns_ip.group(1)
    return out


def format_bcm_nvram(nvram_text: bytes) -> bytes:
    """Format Broadcom NVRAM file for BAR2 TCM tail (NUL-separated vars + 4B pad + token footer)."""
    out = bytearray()
    for raw_line in nvram_text.splitlines():
        line = raw_line.split(b"#", 1)[0].strip()
        if not line or b"=" not in line:
            continue
        out.extend(line + b"\x00")
    out.append(0x00)
    while len(out) % 4 != 0:
        out.append(0x00)
    words = len(out) // 4
    token = (words & 0xFFFF) | (((~words) & 0xFFFF) << 16)
    out.extend(struct.pack("<I", token))
    return bytes(out)


def decode_wf_info_ack(payload: bytes) -> dict:
    if len(payload) != 40:
        raise ValueError(f"Expected 40-byte WF_INFO_ACK payload, got {len(payload)}")
    pcie_word, bar_word, chip_id, caps, erom_word, s2mpu_word = struct.unpack("<QQIIQQ", payload)
    stage = (pcie_word >> 56) & 0xFF
    ltssm = (pcie_word >> 48) & 0xFF
    did = (pcie_word >> 16) & 0xFFFF
    vid = pcie_word & 0xFFFF
    bar0_log2 = (bar_word >> 56) & 0xFF
    bar2_log2 = (bar_word >> 48) & 0xFF
    pci_cmd = (bar_word >> 32) & 0xFFFF
    bar0_lo = bar_word & 0xFFFFFFFF
    return {
        "pcie_word": pcie_word,
        "stage": stage,
        "ltssm": ltssm,
        "vid": vid,
        "did": did,
        "bar_word": bar_word,
        "bar0_size": (1 << bar0_log2) if bar0_log2 else 0,
        "bar2_size": (1 << bar2_log2) if bar2_log2 else 0,
        "pci_cmd": pci_cmd,
        "bar0_lo": bar0_lo,
        "chip_id_reg": chip_id,
        "chip_num": chip_id & 0xFFFF,
        "chip_rev": (chip_id >> 16) & 0xF,
        "chip_pkg": (chip_id >> 20) & 0xF,
        "num_cores": (chip_id >> 24) & 0xF,
        "caps_reg": caps,
        "erom_word": erom_word,
        "s2mpu_word": s2mpu_word,
    }


def print_wf_info(info: dict, rtt_ms: float) -> None:
    ltssm_str = "S_L0 (LINK UP!)" if info["ltssm"] == 0x11 else f"0x{info['ltssm']:02x}"
    print(f"=== BCM4390 Wi-Fi 7 Hardware Telemetry (SWF1 RTT={rtt_ms:.2f} ms) ===")
    print(f"  PCIe1 Link        : stage=0x{info['stage']:02x}  LTSSM={ltssm_str}  VID:DID={info['vid']:04x}:{info['did']:04x}")
    print(f"  BAR0 / BAR2       : BAR0=0x{info['bar0_lo']:08x} ({info['bar0_size'] // 1024} KiB)  "
          f"BAR2=({info['bar2_size'] // 1024} KiB)  PCI_CMD=0x{info['pci_cmd']:04x}")
    print(f"  ChipCommon CHIPID : 0x{info['chip_id_reg']:08x} (chip=0x{info['chip_num']:04x} "
          f"rev={info['chip_rev']} pkg={info['chip_pkg']} cores={info['num_cores']})  CAPS=0x{info['caps_reg']:08x}")
    print(f"  EROM Summary      : 0x{info['erom_word']:016x}")
    print(f"  S2MPU_HSI2 Status : 0x{info['s2mpu_word']:016x}")


# ============================================================================
# macOS libusb-1.0 Transport (Zero Pip Deps)
# ============================================================================

class SiloUsbWifiLink:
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
                lib.libusb_open_device_with_vid_pid.restype = ctypes.c_void_p
                lib.libusb_open_device_with_vid_pid.argtypes = [ctypes.c_void_p, ctypes.c_uint16, ctypes.c_uint16]
                lib.libusb_claim_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
                lib.libusb_release_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
                lib.libusb_close.argtypes = [ctypes.c_void_p]
                lib.libusb_bulk_transfer.argtypes = [
                    ctypes.c_void_p, ctypes.c_ubyte, ctypes.c_void_p, ctypes.c_int,
                    ctypes.POINTER(ctypes.c_int), ctypes.c_uint,
                ]
                return lib
            except OSError:
                continue
        raise RuntimeError("Could not load libusb-1.0 (install via `brew install libusb`)")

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
        raise RuntimeError(f"Silo EL2 USB gadget {self.vid:04x}:{self.pid:04x} not found")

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

    def send_bytes(self, data: bytes, timeout_ms: int = 1000) -> None:
        tx = (ctypes.c_ubyte * len(data)).from_buffer_copy(data)
        sent = ctypes.c_int(0)
        rc = self.lib.libusb_bulk_transfer(self.handle, EP_OUT, tx, len(data), ctypes.byref(sent), timeout_ms)
        if rc != 0 or sent.value != len(data):
            raise RuntimeError(f"USB Bulk OUT failed: rc={rc}, sent={sent.value}/{len(data)}")

    def recv_text_stream(
        self,
        max_wait_s: float = 20.0,
        idle_done_s: float = 2.0,
        wait_for_markers: tuple = (),
        stop_markers: tuple = (),
    ) -> str:
        """Stream live UTF-8 log output from Pixel over EP1 IN.

        If `wait_for_markers` is non-empty, do not exit on an idle gap until at least
        one marker appears in the received text (prevents exiting during multi-second
        silent UFS firmware streaming or DHCP handshakes).
        """
        buf = (ctypes.c_ubyte * 512)()
        out = bytearray()
        t_start = time.monotonic()
        t_last = None
        seen_required = not bool(wait_for_markers)
        seen_stop = False
        while time.monotonic() - t_start < max_wait_s:
            got = ctypes.c_int(0)
            rc = self.lib.libusb_bulk_transfer(self.handle, EP_IN, buf, 512, ctypes.byref(got), 150)
            if rc == 0 and got.value > 0:
                chunk = bytes(buf[:got.value])
                out.extend(chunk)
                t_last = time.monotonic()
                sys.stdout.write(chunk.decode("utf-8", "replace"))
                sys.stdout.flush()
                if not seen_required or (stop_markers and not seen_stop):
                    text_so_far = out.decode("utf-8", "replace")
                    if not seen_required and any(m in text_so_far for m in wait_for_markers):
                        seen_required = True
                    if stop_markers and any(m in text_so_far for m in stop_markers):
                        seen_stop = True
            elif rc not in (0, -7):
                raise RuntimeError(f"USB Bulk IN failed: rc={rc}")
            if seen_required and t_last is not None:
                idle_lim = 0.6 if seen_stop else idle_done_s
                if (time.monotonic() - t_last) >= idle_lim:
                    break
        return out.decode("utf-8", "replace")

    def recv_swf1(self, timeout_s: float = 2.5):
        buf = (ctypes.c_ubyte * 512)()
        deadline = time.monotonic() + timeout_s
        while time.monotonic() < deadline:
            res = extract_swf1_from_stream(self.rx_stream)
            if res is not None:
                return res
            rem_ms = max(20, int((deadline - time.monotonic()) * 1000))
            got = ctypes.c_int(0)
            rc = self.lib.libusb_bulk_transfer(self.handle, EP_IN, buf, 512, ctypes.byref(got), min(rem_ms, 200))
            if rc == 0 and got.value > 0:
                self.rx_stream.extend(bytes(buf[:got.value]))
            elif rc not in (0, -7):
                raise RuntimeError(f"USB Bulk IN failed: rc={rc}")
        raise TimeoutError(f"No valid SWF1 reply received within {timeout_s:.2f}s")

    def exchange_swf1(self, cmd_type: int, seq: int, payload: bytes = b"", timeout_s: float = 2.5):
        frame = encode_swf1(cmd_type, seq, payload)
        t0 = time.perf_counter()
        self.send_bytes(frame)
        rcmd, rseq, rpay = self.recv_swf1(timeout_s=timeout_s)
        return rcmd, rseq, rpay, (time.perf_counter() - t0) * 1000.0


# ============================================================================
# CLI Operations (`--self-test`, `--info`, `--bar0-read`, `--boot-ufs`, `--scan`, `--join`, `--upload-fw`)
# ============================================================================

def run_self_test() -> int:
    tests = []

    # 1. CRC-16-CCITT & SWF1 magic precompute
    assert crc16_ccitt(b"123456789") == 0x29B1
    assert crc16_ccitt(SWF1_MAGIC) == 0xA225
    assert SWF1_MAGIC != b"SN" and SWF1_MAGIC != b"\xbe\x50"
    tests.append("SWF1 CRC-16-CCITT ('123456789'==0x29B1, 'WF'==0xA225) & disjointness")

    # 2. SWF1 encode/decode + noisy stream resync + CRC corruption rejection
    req = encode_swf1(WF_CMD_BAR0_RD, 17, struct.pack("<II", 0x18000000, 0x00))
    assert decode_swf1(req) == (WF_CMD_BAR0_RD, 17, struct.pack("<II", 0x18000000, 0x00))
    noisy = bytearray(b"WIFI PCIE1 LOG WF_NOISE \x53\x4e\x01\x00" + req + b"END")
    assert extract_swf1_from_stream(noisy) == (WF_CMD_BAR0_RD, 17, struct.pack("<II", 0x18000000, 0x00))
    assert bytes(noisy) == b"END"
    bad = bytearray(req)
    bad[-1] ^= 0x55
    try:
        decode_swf1(bytes(bad))
        raise AssertionError("Should reject bad CRC")
    except ValueError:
        pass
    tests.append("SWF1 framing encode/decode, stream resync & CRC rejection")

    # 3. Broadcom MSG_TYPE_IOCTLPTR_REQ 32B/40B + Host DMA Ring Layout inside 2 MiB cage
    d = build_ioctl_req_32b(WLC_GET_VAR, 0x1234, 0x42, 256, 0x90204000, 0)
    assert len(d) == 32 and d[0] == MSG_TYPE_IOCTLPTR_REQ
    assert struct.unpack_from("<I", d, 4)[0] == 0x1234
    assert struct.unpack_from("<I", d, 8)[0] == WLC_GET_VAR
    assert struct.unpack_from("<HHH", d, 12) == (0x42, 256, 256)
    assert struct.unpack_from("<II", d, 24) == (0x90204000, 0)
    for rid in range(5):
        rm = build_ring_mem_16b(WIFI_DMA_CAGE_BASE, rid, rev7=True)
        assert len(rm) == 16
        idx, rtype, _, max_item, item_len, lo, hi = struct.unpack("<HBBHHII", rm)
        assert idx == rid and max_item == 64 and hi == 0
        assert WIFI_DMA_CAGE_BASE <= lo < WIFI_DMA_CAGE_END
    assert msgbuf_ring_base(WIFI_DMA_CAGE_BASE, 10) == 0x90207000
    assert msgbuf_ring_base(WIFI_DMA_CAGE_BASE, 11) == 0x90208000
    assert msgbuf_ring_base(WIFI_DMA_CAGE_BASE, 14) == 0
    tests.append("Broadcom Host DMA 5 common rings, ring_mem_t & 32B/40B IOCTLPTR_REQ")

    # 4. IEEE 802.11 wl_bss_info_t + WPA2/WPA3 RSN IE parsing
    bss_wpa2 = build_wl_bss_info("SiloPixel9", 36, -55, wpa2=True, wpa3_sae=False)
    p2 = parse_wl_bss_info(bss_wpa2)
    assert p2["ssid"] == "SiloPixel9" and p2["channel"] == 36 and p2["rssi_dbm"] == -55 and p2["rsn_flag"] == 1
    bss_wpa3 = build_wl_bss_info("ZeroLinux7GHz", 149, -42, wpa2=True, wpa3_sae=True)
    p3 = parse_wl_bss_info(bss_wpa3)
    assert p3["ssid"] == "ZeroLinux7GHz" and p3["channel"] == 149 and p3["rssi_dbm"] == -42 and p3["rsn_flag"] == 3
    tests.append("802.11 wl_bss_info_t SSID/channel/RSSI/WPA2+WPA3 RSN IE parsing")

    # 5. WF_INFO_ACK 40-byte telemetry decoding
    info_pay = struct.pack(
        "<QQIIQQ",
        0x07110000443814E4,
        (15 << 56) | (22 << 48) | (0x0006 << 32) | 0x60000000,
        0x19014390,
        0x20841201,
        0x0000001F18000000,
        0x9000000000000800,
    )
    info = decode_wf_info_ack(info_pay)
    assert info["vid"] == 0x14E4 and info["did"] == 0x4438 and info["ltssm"] == 0x11
    assert info["bar0_size"] == 32768 and info["bar2_size"] == 4 * 1024 * 1024
    assert info["chip_num"] == 0x4390
    tests.append("SWF1 WF_INFO_ACK BCM4390 PCIe/BAR/ChipCommon/EROM/S2MPU decode")

    # 6. Broadcom NVRAM tail formatting & 4-byte token footer
    nv = format_bcm_nvram(b"# Pixel 9 Pro XL cal\nmacaddr=00:11:22:33:44:55\nccode=US\n\n")
    assert len(nv) % 4 == 0
    tok = struct.unpack("<I", nv[-4:])[0]
    wcnt = (len(nv) - 4) // 4
    assert (tok & 0xFFFF) == wcnt and ((tok >> 16) & 0xFFFF) == ((~wcnt) & 0xFFFF)
    tests.append("Broadcom NVRAM BAR2 TCM tail formatter & token footer")

    # 7. Broadcom escan + WPA2-PSK wsec_pmk_t + wlc_ssid_t + ioctl_comp_resp_msg_t
    escan_p = build_escan_payload(sync_id=7)
    assert len(escan_p) == 78 and escan_p[:6] == b"escan\x00"
    assert struct.unpack_from("<IHH", escan_p, 6) == (1, 1, 7)
    assert escan_p[6 + 8 + 0x24:6 + 8 + 0x2A] == b"\xFF" * 6
    pmk_p = build_wsec_pmk_payload("test-passphrase-1234")
    assert len(pmk_p) == 264 and struct.unpack_from("<HH", pmk_p, 0) == (20, WSEC_PASSPHRASE)
    ssid_p = build_wlc_ssid_payload("TestNet")
    assert len(ssid_p) == 36 and struct.unpack_from("<I", ssid_p, 0)[0] == 7
    cmplt = build_ioctl_comp_resp_24b(MSG_TYPE_IOCTL_CMPLT, 0, 2, 128, 7, WLC_GET_VAR)
    assert len(cmplt) == 24 and cmplt[0] == MSG_TYPE_IOCTL_CMPLT
    tests.append("Broadcom escan (78B), wsec_pmk_t (264B), wlc_ssid_t (36B) & ioctl_comp_resp (24B)")

    # 8. SWF1 WF_CMD_SCAN_REQ / WF_ACK_SCAN + table formatting & WF_CMD_JOIN_REQ / WF_ACK_JOIN
    scan_pay = encode_wf_scan_ack_payload([p2, p3])
    scan_frame = encode_swf1(WF_ACK_SCAN, 9, scan_pay)
    scmd, sseq, spay = decode_swf1(scan_frame)
    assert scmd == WF_ACK_SCAN and sseq == 9
    decoded_scan = decode_wf_scan_ack(spay)
    assert decoded_scan["count"] == 2 and decoded_scan["aps"][0]["ssid"] == "SiloPixel9"
    tbl = format_scan_table(decoded_scan["aps"])
    assert "ZeroLinux7GHz" in tbl and "WPA2/WPA3-SAE" in tbl
    join_pay = encode_wf_join_req_payload("TestNet", "test-passphrase-1234")
    join_frame = encode_swf1(WF_CMD_JOIN_REQ, 10, join_pay)
    jcmd, jseq, jpay = decode_swf1(join_frame)
    assert jcmd == WF_CMD_JOIN_REQ and jpay[0] == 7 and jpay[1] == 20
    jack = decode_wf_join_ack(struct.pack("<II", 0x000000FF, 0x00000001))
    assert jack["status"] == 0 and "pmk_zeroized" in jack["steps"] and "set_ssid" in jack["steps"]
    tests.append("SWF1 WF_CMD_SCAN_REQ/WF_ACK_SCAN & WF_CMD_JOIN_REQ/WF_ACK_JOIN round-trip")

    # 9. --boot-ufs & --dhcp live log telemetry parsers
    sample_log = (
        "WIFI FW BOOT: fwIno=0x90b fwSize=0x2667ef fwBytes=0x2667ef calBytes=0x573f "
        "armWrap=0x18504000 halt=0x100000003 boot=0x800000000023f000 "
        "shared=0x0023f000 ringInfo=0x0023f800 MAC=aa:bb:cc:dd:ee:ff VER=wl0: BCM4390\n"
    )
    parsed = parse_boot_ufs_log(sample_log)
    assert parsed["fwBytes"] == 0x2667EF and parsed["fwBytes"] == parsed["fwSize"]
    assert parsed["shared"] == 0x0023F000 and parsed["mac"] == "aa:bb:cc:dd:ee:ff"
    assert "BCM4390" in parsed["ver"]
    dhcp_sample = (
        "WIFI DHCP: stage=2 IP=10.0.0.42 MASK=255.255.255.0 GW=10.0.0.1 DNS=10.0.0.1\n"
        "WIFI DNS(example.com): OK IP=93.184.216.34 rtt=5ms\n"
        "WIFI HTTP(example.com): OK STATUS=200 state=3 rtt=12ms\n"
    )
    dp = parse_dhcp_log(dhcp_sample)
    assert dp["ip"] == "10.0.0.42" and dp["gw"] == "10.0.0.1"
    assert dp["dns_resolved_ip"] == "93.184.216.34" and dp["http_status"] == "200"
    tests.append("UFS->TCM --boot-ufs & --dhcp live log telemetry parsers")

    for i, name in enumerate(tests, 1):
        print(f"  [PASS {i}/{len(tests)}] {name}")
    print(f"ALL {len(tests)}/{len(tests)} Silo Wi-Fi wifi_ctl.py self-tests PASSED!")
    return 0


def cmd_info(link: SiloUsbWifiLink, powerup: bool) -> int:
    if powerup:
        print("Sending 'w' over USB-C -> triggering BCM4390 PCIe1 power-up & BAR enumeration...", flush=True)
        link.send_bytes(b"w")
        time.sleep(0.5)
        link._drain_rx()
    rcmd, rseq, rpay, rtt_ms = link.exchange_swf1(WF_CMD_INFO_REQ, 1, b"")
    if rcmd != WF_ACK_INFO:
        print(f"ERROR: Expected WF_ACK_INFO (0x81), got 0x{rcmd:02x}", file=sys.stderr)
        return 1
    info = decode_wf_info_ack(rpay)
    print_wf_info(info, rtt_ms)
    return 0


def cmd_bar0_read(link: SiloUsbWifiLink, win_addr: int, reg_off: int) -> int:
    pay = struct.pack("<II", win_addr & 0xFFFFFFFF, reg_off & 0xFFFFFFFF)
    rcmd, rseq, rpay, rtt_ms = link.exchange_swf1(WF_CMD_BAR0_RD, 2, pay)
    if rcmd != WF_ACK_BAR0_RD or len(rpay) != 12:
        print(f"ERROR: Expected WF_ACK_BAR0_RD (0x82, 12B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    rwin, roff, rval = struct.unpack("<III", rpay)
    print(f"BAR0[win=0x{rwin:08x} + 0x{roff:04x}] = 0x{rval:08x}  ({rtt_ms:.2f} ms)")
    return 0


def cmd_boot_ufs(link: SiloUsbWifiLink, wait_s: float = 25.0) -> int:
    link._drain_rx()
    print("Sending 'f' over USB-C -> streaming UFS ext4 BCM4390 firmware -> BAR2 TCM & booting ARMCA7...", flush=True)
    t0 = time.perf_counter()
    link.send_bytes(b"f")
    log = link.recv_text_stream(
        max_wait_s=wait_s,
        idle_done_s=2.0,
        wait_for_markers=("WLC_UP", "WIFI FW BOOT", "WIFI UFS BOOT"),
        stop_markers=("FW_CONS:",),
    )
    dt = time.perf_counter() - t0
    if log and not log.endswith("\n"):
        print()
    parsed = parse_boot_ufs_log(log)
    print(f"=== BCM4390 UFS Boot Summary ({dt:.2f}s) ===")
    if "fwBytes" in parsed and "fwSize" in parsed:
        pct = 100.0 * parsed["fwBytes"] / max(1, parsed["fwSize"])
        print(f"  Firmware Stream   : {parsed['fwBytes']:,} / {parsed['fwSize']:,} B ({pct:.1f}%)")
    if "calBytes" in parsed:
        print(f"  NVRAM Cal Stream  : {parsed['calBytes']:,} B")
    if "boot" in parsed:
        ok = (parsed["boot"] >> 63) & 1
        shared_lo = parsed["boot"] & 0xFFFFFFFF
        print(f"  ARMCA7 Boot       : ok={ok}  boot=0x{parsed['boot']:016x}  shared_addr=0x{shared_lo:08x}")
    if "ringInfo" in parsed:
        print(f"  ring_info_ptr     : 0x{parsed['ringInfo']:08x}")
    if "mac" in parsed:
        print(f"  WLC cur_etheraddr : {parsed['mac']}")
    if "ver" in parsed:
        print(f"  WLC ver           : {parsed['ver']}")
    return 0 if ("WLC_UP=OK" in log or "fwBytes" in parsed or log.strip()) else 1


def cmd_dhcp(link: SiloUsbWifiLink, wait_s: float = 15.0) -> int:
    link._drain_rx()
    print("Sending 'd' over USB-C -> running untethered Wi-Fi 7 DHCP / ARP / Ping / DNS / HTTP...", flush=True)
    t0 = time.perf_counter()
    link.send_bytes(b"d")
    log = link.recv_text_stream(
        max_wait_s=wait_s,
        idle_done_s=2.0,
        wait_for_markers=("WIFI DHCP:", "WIFI DATA:"),
        stop_markers=("WIFI HTTP(",),
    )
    dt = time.perf_counter() - t0
    if log and not log.endswith("\n"):
        print()
    parsed = parse_dhcp_log(log)
    print(f"=== Live Wi-Fi 7 Network Summary ({dt:.2f}s) ===")
    if "ip" in parsed:
        print(f"  Pixel Wi-Fi IP    : {parsed['ip']}")
    if "mask" in parsed or "gw" in parsed:
        print(f"  Mask / Gateway    : {parsed.get('mask', '?')}  gw={parsed.get('gw', '?')}  dns={parsed.get('dns', '?')}")
    if "dns_resolved_ip" in parsed or "http_status" in parsed:
        print(f"  DNS / HTTP        : resolved={parsed.get('dns_resolved_ip', '?')}  HTTP={parsed.get('http_status', '?')}")
    return 0 if "ip" in parsed else 1


def cmd_scan(link: SiloUsbWifiLink, wait_s: float = 8.0) -> int:
    print("Sending SWF1 WF_CMD_SCAN_REQ (5) -> triggering live BCM4390 802.11 escan...", flush=True)
    t0 = time.perf_counter()
    all_aps = []
    seq = 0x20
    rcmd, _, rpay, rtt_ms = link.exchange_swf1(WF_CMD_SCAN_REQ, seq, b"", timeout_s=wait_s)
    if rcmd != WF_ACK_SCAN:
        print(f"ERROR: Expected WF_ACK_SCAN (0x85), got 0x{rcmd:02x}", file=sys.stderr)
        return 1
    res = decode_wf_scan_ack(rpay)
    all_aps.extend(res["aps"])
    # Optional continuation frames if flags bit 0 = more
    while (res["flags"] & 1) != 0 and len(all_aps) < 64:
        try:
            rcmd, _, rpay = link.recv_swf1(timeout_s=2.0)
            if rcmd != WF_ACK_SCAN:
                break
            res = decode_wf_scan_ack(rpay)
            all_aps.extend(res["aps"])
        except TimeoutError:
            break
    dt_ms = (time.perf_counter() - t0) * 1000.0
    print(f"=== Live BCM4390 802.11 Scan Results ({len(all_aps)} APs, status={res['status']}, {dt_ms:.1f} ms) ===")
    print(format_scan_table(all_aps))
    return 0 if res["status"] == 0 else 1


def cmd_join(link: SiloUsbWifiLink, ssid: str, passphrase: str, wait_s: float = 12.0) -> int:
    pay = encode_wf_join_req_payload(ssid, passphrase)
    mode = "WPA2-PSK (on-chip supplicant)" if passphrase else "OPEN"
    print(f"Sending SWF1 WF_CMD_JOIN_REQ (6) for SSID={ssid!r} [{mode}] (credentials never logged)...", flush=True)
    rcmd, _, rpay, rtt_ms = link.exchange_swf1(WF_CMD_JOIN_REQ, 0x30, pay, timeout_s=wait_s)
    if rcmd != WF_ACK_JOIN or len(rpay) != 8:
        print(f"ERROR: Expected WF_ACK_JOIN (0x86, 8B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    info = decode_wf_join_ack(rpay)
    steps_str = ", ".join(info["steps"]) if info["steps"] else "none"
    print(f"=== BCM4390 Wi-Fi Join ACK ({rtt_ms:.1f} ms) ===")
    print(f"  Completed Steps   : 0x{info['step_mask']:04x} [{steps_str}]")
    print(f"  Status / Link     : status={info['status']}  linkState={info['link_state']}  fwErr={info['fw_err']}")
    return 0 if info["status"] == 0 else 1


def _stream_tcm_blob(link: SiloUsbWifiLink, base_off: int, data: bytes, label: str) -> None:
    total = len(data)
    t0 = time.perf_counter()
    seq = 1
    off = 0
    while off < total:
        chunk = data[off:off + SWF1_MAX_TCM_CHUNK]
        tcm_off = base_off + off
        pay = struct.pack("<IHH", tcm_off, len(chunk), 0) + chunk
        rcmd, rseq, rpay, _ = link.exchange_swf1(WF_CMD_TCM_WRITE, seq, pay, timeout_s=3.0)
        if rcmd != WF_ACK_TCM_WRITE or len(rpay) != 8:
            raise RuntimeError(f"TCM write ACK error at 0x{tcm_off:08x}: cmd=0x{rcmd:02x}")
        ack_off, st_written = struct.unpack("<II", rpay)
        if ack_off != tcm_off or (st_written & 0xFFFF) != len(chunk):
            raise RuntimeError(f"TCM write mismatch at 0x{tcm_off:08x}: ack=0x{ack_off:08x} st=0x{st_written:08x}")
        off += len(chunk)
        seq = (seq + 1) & 0xFF
        pct = 100.0 * off / max(1, total)
        dt = max(1e-4, time.perf_counter() - t0)
        kbps = (off / 1024.0) / dt
        print(f"\r  [{label}] {off}/{total} B ({pct:5.1f}%) @ {kbps:6.1f} KiB/s", end="", flush=True)
    print()


def cmd_upload_fw(link: SiloUsbWifiLink, fw_path: str, nvram_path, tcm_size: int, do_boot: bool) -> int:
    with open(fw_path, "rb") as f:
        fw_bytes = f.read()
    if len(fw_bytes) < 4 or len(fw_bytes) > tcm_size:
        print(f"ERROR: Invalid firmware size {len(fw_bytes)} B (tcm_size=0x{tcm_size:x})", file=sys.stderr)
        return 1
    print(f"Uploading {fw_path} ({len(fw_bytes)} B) into BCM4390 BAR2 TCM @ 0x00000000...", flush=True)
    _stream_tcm_blob(link, 0, fw_bytes, "FW")

    nvram_off = 0
    if nvram_path:
        with open(nvram_path, "rb") as f:
            nv_blob = format_bcm_nvram(f.read())
        nvram_off = tcm_size - len(nv_blob)
        if nvram_off < len(fw_bytes):
            print("ERROR: NVRAM overlaps firmware in TCM!", file=sys.stderr)
            return 1
        print(f"Uploading formatted NVRAM {nvram_path} ({len(nv_blob)} B) @ 0x{nvram_off:08x}...", flush=True)
        _stream_tcm_blob(link, nvram_off, nv_blob, "NVRAM")

    if do_boot:
        reset_vec = struct.unpack("<I", fw_bytes[:4])[0]
        print(f"Sending SWF1 WF_ARM_BOOT (resetVec=0x{reset_vec:08x}, nvramOff=0x{nvram_off:08x})...", flush=True)
        rcmd, _, rpay, rtt_ms = link.exchange_swf1(
            WF_CMD_ARM_BOOT, 0xFE, struct.pack("<II", reset_vec, nvram_off), timeout_s=5.0
        )
        if rcmd != WF_ACK_ARM_BOOT or len(rpay) != 8:
            print(f"ERROR: Unexpected WF_ARM_BOOT_ACK 0x{rcmd:02x}", file=sys.stderr)
            return 1
        status, shared_ptr = struct.unpack("<II", rpay)
        print(f"ARM BOOT ACK ({rtt_ms:.2f} ms): status=0x{status:08x}  sharedPtr=0x{shared_ptr:08x}")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Silo EL2 BCM4390 Wi-Fi 7 Inspector, Scanner & WPA2 Join CLI (SWF1)")
    ap.add_argument("--self-test", action="store_true", help="Run offline SWF1 / MsgBuf / 802.11 / WPA2 unit tests")
    ap.add_argument("--info", action="store_true", help="Query BCM4390 PCIe/BAR/ChipCommon/EROM/S2MPU info via SWF1")
    ap.add_argument("--powerup", action="store_true", help="Send 'w' to power up PCIe1 before --info")
    ap.add_argument("--bar0-read", nargs=2, metavar=("WIN_HEX", "OFF_HEX"), help="Read live BCM4390 backplane reg")
    ap.add_argument("--boot-ufs", action="store_true", help="Send 'f' to stream UFS ext4 FW -> BAR2 TCM & boot ARMCA7")
    ap.add_argument("--scan", action="store_true", help="Trigger live 802.11 escan on Pixel & print AP table")
    ap.add_argument("--join", metavar="SSID", help="Join a live Wi-Fi network dynamically over SWF1 (never hardcoded)")
    ap.add_argument("--dhcp", action="store_true", help="Send 'd' for live Wi-Fi 7 DHCP/ARP/Ping/DNS/HTTP and print Pixel IP")
    ap.add_argument("--connect", metavar="SSID", help="1-command full bring-up: --boot-ufs -> --join <SSID> -> --dhcp")
    ap.add_argument("--psk", metavar="PASSPHRASE", default=None, help="WPA2-PSK passphrase for --join/--connect (or prompted)")
    ap.add_argument("--open", action="store_true", help="Join an open (no-PSK) network with --join/--connect")
    ap.add_argument("--upload-fw", metavar="FW_BIN", help="Stream BCM4390 firmware binary into BAR2 TCM via SWF1")
    ap.add_argument("--nvram", metavar="NVRAM_TXT", help="Optional Broadcom NVRAM/cal file for --upload-fw")
    ap.add_argument("--tcm-size", type=lambda s: int(s, 0), default=0x240000, help="BAR2 TCM size (default: 0x240000)")
    ap.add_argument("--boot", action="store_true", help="Issue SWF1 WF_ARM_BOOT after --upload-fw")
    ap.add_argument("--timeout", type=float, default=10.0, help="USB open timeout seconds")
    args = ap.parse_args()

    if args.self_test:
        return run_self_test()

    if not (args.info or args.bar0_read or args.boot_ufs or args.scan or args.join or args.dhcp or args.connect or args.upload_fw):
        ap.print_help()
        return 1

    target_ssid = args.connect or args.join
    join_psk = ""
    if target_ssid:
        if args.open:
            join_psk = ""
        elif args.psk is not None:
            join_psk = args.psk
        else:
            join_psk = getpass.getpass(f"WPA2-PSK passphrase for {target_ssid!r}: ")

    link = SiloUsbWifiLink()
    link.open(timeout_s=args.timeout)
    try:
        rc = 0
        if args.info:
            rc |= cmd_info(link, powerup=args.powerup)
        if args.bar0_read:
            win_addr = int(args.bar0_read[0], 0)
            reg_off = int(args.bar0_read[1], 0)
            rc |= cmd_bar0_read(link, win_addr, reg_off)
        if args.connect:
            rc |= cmd_boot_ufs(link)
            if rc == 0:
                link._drain_rx()
                rc |= cmd_join(link, args.connect, join_psk)
            if rc == 0:
                rc |= cmd_dhcp(link)
        else:
            if args.boot_ufs:
                rc |= cmd_boot_ufs(link)
            if args.scan:
                rc |= cmd_scan(link)
            if args.join:
                rc |= cmd_join(link, args.join, join_psk)
            if args.dhcp:
                rc |= cmd_dhcp(link)
        if args.upload_fw:
            rc |= cmd_upload_fw(link, args.upload_fw, args.nvram, args.tcm_size, args.boot)
        return rc
    finally:
        link.close()


if __name__ == "__main__":
    raise SystemExit(main())
