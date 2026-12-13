#!/usr/bin/env python3
"""Silo EL2 Exynos 5400 5G Modem Inspector (`SMD1` over USB-C 18d1:5110).

Zero pip dependencies — uses macOS libusb-1.0 via ctypes (`EP1 OUT 0x01`, `EP1 IN 0x81`).
Speaks the `SMD1` (`0x4D 0x44`, "MD") binary protocol implemented in `drivers/modem/SiloModemIpc.lean`,
cleanly disjoint from `SBP1` (`0xBE 0x50`), `SNT1` (`0x53 0x4E`), and `SWF1` (`0x57 0x46`).

Usage:
  python3 modem_ctl.py --self-test
  python3 modem_ctl.py --info [--wake]
  python3 modem_ctl.py --toc
  python3 modem_ctl.py --bar0-read 0x10
  python3 modem_ctl.py --dump-bar0 17
  python3 modem_ctl.py --boot-stage1 [--boff HEX] [--bsize HEX]
  python3 modem_ctl.py --boot-stage2 [--db-mask] [--boff HEX] [--bsize HEX]
  python3 modem_ctl.py --dump-msi
  python3 modem_ctl.py --dump-ipc
  python3 modem_ctl.py --peek-meta
  python3 modem_ctl.py --peek TARGET OFF LEN [--out FILE]
  python3 modem_ctl.py --sim-status
  python3 modem_ctl.py --dial +17875551234
  python3 modem_ctl.py --answer
  python3 modem_ctl.py --hangup
  python3 modem_ctl.py --send-sms +17875551234 "hellohello"
  python3 modem_ctl.py --power-off
"""
import argparse
import ctypes
import os
import struct
import sys
import time

# Silo EL2 High-Speed USB-C Bulk Gadget (SiloUsb.lean)
VID = 0x18D1
PID = 0x5110
EP_OUT = 0x01
EP_IN = 0x81

# SMD1 Framing Constants (must match drivers/modem/SiloModemIpc.lean bit-for-bit)
SMD1_MAGIC = b"MD"          # 0x4D, 0x44
SMD1_HEADER_LEN = 8
SMD1_MAX_PAYLOAD = 496
SMD1_MAX_FRAME = 512

MD_CMD_INFO = 1
MD_CMD_BAR0_RD = 2
MD_CMD_TOC_INFO = 3
MD_CMD_POWER_OFF = 4
MD_CMD_BOOT_STAGE1 = 5
MD_CMD_SIM_STATUS = 6
MD_CMD_DIAL = 7
MD_CMD_CALL_CTRL = 8
MD_CMD_SEND_SMS = 9
MD_CMD_BOOT_STAGE2 = 10
MD_CMD_MSI_DUMP = 11
MD_CMD_MODEM_PEEK = 12
MD_CMD_IPC_DUMP = 13
MD_CMD_UDL_STAGE = 14

MD_ACK_INFO = 0x81
MD_ACK_BAR0_RD = 0x82
MD_ACK_TOC_INFO = 0x83
MD_ACK_POWER_OFF = 0x84
MD_ACK_BOOT_STAGE1 = 0x85
MD_ACK_SIM_STATUS = 0x86
MD_ACK_DIAL = 0x87
MD_ACK_CALL_CTRL = 0x88
MD_ACK_SEND_SMS = 0x89
MD_ACK_BOOT_STAGE2 = 0x8A
MD_ACK_MSI_DUMP = 0x8B
MD_ACK_MODEM_PEEK = 0x8C
MD_ACK_IPC_DUMP = 0x8D
MD_ACK_UDL_STAGE = 0x8E

UDL_FLAG_START = 0x01
UDL_FLAG_BIN = 0x02
UDL_FLAG_CRC = 0x04
UDL_FLAG_DONE = 0x08
UDL_FLAG_BOOT = 0x10
UDL_FLAG_32K = 0x20

UDL_STAGE_NAMES = {
    0: "BOOT", 1: "TOC", 2: "PSP", 3: "MAIN", 4: "APM", 5: "VSS",
    6: "DBGCORE", 7: "RF_CFG", 8: "NV_NORM", 9: "NV_PROT", 10: "REPLAY", 15: "END",
}
UDL_STAGE_DEFAULT_FLAGS = {
    0: UDL_FLAG_DONE | UDL_FLAG_BOOT,                                 # 0x18
    1: UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_DONE,                 # 0x0B
    2: UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_DONE,                 # 0x0B
    3: UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_CRC | UDL_FLAG_DONE,  # 0x0F
    4: UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_DONE,                 # 0x0B
    5: UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_DONE,                 # 0x0B
    6: UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_DONE,                 # 0x0B
    15: UDL_FLAG_START,                                               # 0x01
}
UDL_STATUS_NAMES = {
    0: "OK",
    1: "BAD_STATE_OR_ARG",
    2: "START_TMO",
    3: "START_BAD_RESP",
    4: "TXQ_FULL_TMO",
    5: "CHUNK_TMO",
    6: "CHUNK_BAD_RESP",
    7: "CRC_TMO",
    8: "CRC_BAD_RESP",
    9: "DONE_TMO",
    10: "DONE_BAD_RESP",
    11: "RX_BAD_FRAME",
    12: "UFS_READ_ERR",
}

PEEK_TARGETS = {"modem": 0, "staged": 1, "cbd": 2}

# Verbatim AOSP s5400 constants (modem_ctrl.h / sbd.h / exynos_ipc.h / sipc5.h)
MODEM_DMA_BASE = 0x84200000
MODEM_DMA_END = 0x84400000

SBD_REGION_OFFSETS = (
    0x000000,  # 0: CTRL_RGN
    0x000400,  # 1: CMD_RGN
    0x000800,  # 2: DESC_RGN / sbd_global_desc
    0x000F0C,  # 3: RPWP_ARRAY
    0x010000,  # 4: FMT0_UL_BUFF
    0x020000,  # 5: FMT0_DL_BUFF
    0x030000,  # 6: BOOT_UL_BUFF
    0x040000,  # 7: BOOT_DL_BUFF
    0x080000,  # 8: STAGE1_IMG_BUF
    0x100000,  # 9: MSI_SHADOW_BUF
)

BOOT_STAGE_CLASSES = {
    0: "ROM_IDLE",
    1: "ROM_START",
    2: "PCI_LINKUP",
    3: "CP_BOOT_WAIT_DB",
    4: "STAGE1_PBL_DL",
    5: "STAGE2_BL1_DONE",
    6: "BOOT_STAGE_DONE",
    7: "BOOT_FAIL",
}

MSI_REG_NAMES = {
    0x00: "msi_data",
    0x04: "msi_check",
    0x08: "err_report",
    0x0C: "reserved",
    0x10: "boot_stage",
    0x14: "img_addr_lo",
    0x18: "img_addr_hi",
    0x1C: "img_size",
    0x20: "otp_version",
    0x30: "flag_cafe",
    0x34: "sub_boot_stage",
    0x38: "db_loop_cnt",
    0x3C: "db_received",
    0x40: "boot_size",
}

TOC_TAG_NAMES = {
    0: "BOOT",
    1: "MAIN",
    2: "VSS",
    3: "NV",
    4: "OFFSET",
    5: "BOOT_2",
    6: "MAIN_2",
    7: "SIGN/HASH",
}

EXYNOS_START_MASK = 0xABCD
EXYNOS_SINGLE_CFG = 0xC000
EXYNOS_CH_ID_FMT_0 = 245
SIPC5_START_MASK = 0xF8
SIPC5_CH_ID_FMT_0 = 235

SIT_DIAL = 0x0001
SIT_HANGUP = 0x0002
SIT_ANSWER = 0x0003
SIT_GET_CURRENT_CALLS = 0x0004
SIT_IND_CALL_STATE = 0x0005
SIT_GET_BASEBAND_VERSION = 0x0013
SIT_GET_SIM_STATUS = 0x0020
SIT_GET_NET_REG_STATE = 0x0031
SIT_GET_SIGNAL_STRENGTH = 0x0032
SIT_SEND_SMS = 0x0040

STAGE1_CODE_NAMES = {
    0x5401: "BL1_DOWNLOAD_DONE",
    0x5402: "BOOT_STAGE_5400_DONE",
    0x5403: "IN_PROGRESS",
    0x5404: "POLL_TIMEOUT",
    0x54EE: "CP_ERR_REPORT",
    0x54FA: "TRAPPED_BY_CRASH_GUARD",
}

STAGE2_CODE_NAMES = {
    0x5420: "STAGE2_PSP_RELINK_OK",
    0x5421: "STUCK_AT_BL1",
    0x5422: "WAIT_CP2AP_WAKE_TIMEOUT",
    0x5423: "RELINK_TIMEOUT",
    0x5424: "PSP_IN_PROGRESS_TIMEOUT",
    0x54EE: "CP_ERR_REPORT",
    0x54FA: "TRAPPED_BY_CRASH_GUARD",
}


# ============================================================================
# CRC-16-CCITT & SMD1 Codec (Bit-Identical to SiloModemIpc.lean)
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


def encode_smd1(cmd_type: int, seq: int, payload: bytes = b"") -> bytes:
    if len(payload) > SMD1_MAX_PAYLOAD:
        raise ValueError(f"SMD1 payload {len(payload)} exceeds max {SMD1_MAX_PAYLOAD}")
    prefix = struct.pack("<2sBBH", SMD1_MAGIC, cmd_type & 0xFF, seq & 0xFF, len(payload))
    crc = crc16_ccitt(prefix + payload)
    return prefix + struct.pack("<H", crc) + payload


def decode_smd1(frame: bytes):
    if len(frame) < SMD1_HEADER_LEN or len(frame) > SMD1_MAX_FRAME:
        raise ValueError(f"Invalid SMD1 length {len(frame)}")
    magic, cmd, seq, plen, rx_crc = struct.unpack("<2sBBHH", frame[:SMD1_HEADER_LEN])
    if magic != SMD1_MAGIC:
        raise ValueError(f"Bad SMD1 magic {magic!r}")
    if SMD1_HEADER_LEN + plen != len(frame):
        raise ValueError(f"SMD1 len mismatch: hdr={plen} actual={len(frame) - SMD1_HEADER_LEN}")
    calc = crc16_ccitt(frame[:6] + frame[SMD1_HEADER_LEN:])
    if calc != rx_crc:
        raise ValueError(f"SMD1 CRC-16 mismatch: rx=0x{rx_crc:04x} calc=0x{calc:04x}")
    return cmd, seq, frame[SMD1_HEADER_LEN:]


def extract_smd1_from_stream(buf: bytearray):
    valid_cmds = {
        MD_CMD_INFO, MD_CMD_BAR0_RD, MD_CMD_TOC_INFO, MD_CMD_POWER_OFF,
        MD_CMD_BOOT_STAGE1, MD_CMD_SIM_STATUS, MD_CMD_DIAL, MD_CMD_CALL_CTRL, MD_CMD_SEND_SMS,
        MD_CMD_BOOT_STAGE2, MD_CMD_MSI_DUMP, MD_CMD_MODEM_PEEK, MD_CMD_IPC_DUMP, MD_CMD_UDL_STAGE,
        MD_ACK_INFO, MD_ACK_BAR0_RD, MD_ACK_TOC_INFO, MD_ACK_POWER_OFF,
        MD_ACK_BOOT_STAGE1, MD_ACK_SIM_STATUS, MD_ACK_DIAL, MD_ACK_CALL_CTRL, MD_ACK_SEND_SMS,
        MD_ACK_BOOT_STAGE2, MD_ACK_MSI_DUMP, MD_ACK_MODEM_PEEK, MD_ACK_IPC_DUMP, MD_ACK_UDL_STAGE,
    }
    while True:
        idx = buf.find(SMD1_MAGIC)
        if idx < 0:
            if len(buf) > 0 and buf[-1] == SMD1_MAGIC[0]:
                del buf[:-1]
            else:
                buf.clear()
            return None
        if idx > 0:
            del buf[:idx]
        if len(buf) < SMD1_HEADER_LEN:
            return None
        _, cmd, seq, plen, rx_crc = struct.unpack("<2sBBHH", buf[:SMD1_HEADER_LEN])
        if cmd not in valid_cmds or plen > SMD1_MAX_PAYLOAD:
            del buf[:1]
            continue
        need = SMD1_HEADER_LEN + plen
        if len(buf) < need:
            return None
        cand = bytes(buf[:need])
        if crc16_ccitt(cand[:6] + cand[SMD1_HEADER_LEN:]) != rx_crc:
            del buf[:1]
            continue
        del buf[:need]
        return cmd, seq, cand[SMD1_HEADER_LEN:]


# ============================================================================
# Exynos 5400 Boot Stage, SBD, SIT/SIPCv5 & SMD1 Telemetry Decoders
# ============================================================================

def decode_boot_stage(raw: int) -> dict:
    raw32 = raw & 0xFFFFFFFF
    if (raw32 >> 16) != 0:
        return {"valid": False, "class_id": 7, "class_name": "BOOT_FAIL", "hi_bit": 0, "raw": raw32}
    hi = raw32.bit_length() - 1 if raw32 else 0
    if raw32 == 0:
        cls = 0
    elif raw32 == 0xFFFF or (raw32 & 0x8000):
        cls = 6
    elif raw32 == 0x3FFF or (raw32 & 0x2000):
        cls = 5
    elif hi >= 7:
        cls = 4
    elif raw32 & 0x0040:
        cls = 3
    elif hi >= 1:
        cls = 2
    else:
        cls = 1
    return {
        "valid": True,
        "class_id": cls,
        "class_name": BOOT_STAGE_CLASSES[cls],
        "hi_bit": hi,
        "raw": raw32,
    }


def sbd_layout_addr(shmem_base: int, region_id: int) -> int:
    if (shmem_base & 0xFFF) != 0 or not (0 <= region_id < len(SBD_REGION_OFFSETS)):
        return 0
    return shmem_base + SBD_REGION_OFFSETS[region_id]


def build_sbd_rb_desc_20b(ch_id: int, direction: int, link_id: int, slots: int, buff_size: int) -> bytes:
    """Exact 20-byte packed AOSP sbd.h struct sbd_rb_desc."""
    return struct.pack(
        "<HHHHIHHHH",
        ch_id & 0xFFFF, 0, direction & 0xFFFF, 1,
        (1 << link_id) & 0xFFFFFFFF,
        slots & 0xFFFF, link_id & 0xFFFF, buff_size & 0xFFFF, 0,
    )


def build_boot_stage1_hdr_24b(img_phys: int, img_size: int, boot_cmd: int = 0x0001) -> bytes:
    return struct.pack(
        "<IIIIII",
        img_phys & 0xFFFFFFFF, (img_phys >> 32) & 0xFFFFFFFF,
        img_size & 0xFFFFFFFF, boot_cmd & 0xFFFFFFFF,
        0xBDBD, 0xCAFE,
    )


def build_sit_req_20b(msg_id: int, token: int) -> bytes:
    tag_map = {
        0: SIT_GET_BASEBAND_VERSION,
        1: SIT_GET_SIM_STATUS,
        2: SIT_GET_NET_REG_STATE,
        3: SIT_GET_SIGNAL_STRENGTH,
    }
    mid = tag_map.get(msg_id, msg_id)
    tok = token & 0xFFFF
    return struct.pack(
        "<HHHHBBH HBBHH",
        EXYNOS_START_MASK, tok, EXYNOS_SINGLE_CFG, 20,
        EXYNOS_CH_ID_FMT_0, tok & 0xFF, 0,
        mid & 0xFFFF, 0, 0, tok, 0,
    )


def build_sit_resp(msg_id: int, token: int, err_code: int = 0, payload: bytes = b"") -> bytes:
    flen = 20 + len(payload)
    return struct.pack(
        "<HHHHBBH HBBHH",
        EXYNOS_START_MASK, token & 0xFFFF, EXYNOS_SINGLE_CFG, flen,
        EXYNOS_CH_ID_FMT_0, token & 0xFF, 0,
        msg_id & 0xFFFF, 1, err_code & 0xFF, token & 0xFFFF, len(payload),
    ) + payload


def gsm7_pack(text: str) -> bytes:
    """3GPP TS 23.038 §6.1.2.1 GSM-7 septet packer (bit-identical to SiloModemControl.lean)."""
    septets = [ord(c) & 0x7F for c in text]
    out = bytearray()
    shift = 0
    for i, cur in enumerate(septets):
        if shift == 7:
            shift = 0
            continue
        nxt = septets[i + 1] if (i + 1) < len(septets) else 0
        oct_val = ((cur >> shift) | ((nxt << (7 - shift)) & 0xFF)) & 0xFF
        out.append(oct_val)
        shift += 1
    return bytes(out)


def gsm7_unpack(data: bytes, septet_count: int) -> str:
    """3GPP TS 23.038 GSM-7 septet unpacker (bit-identical to SiloModemControl.lean)."""
    chars = []
    for k in range(septet_count):
        bit_pos = k * 7
        byte_idx = bit_pos >> 3
        bit_off = bit_pos & 7
        b0 = data[byte_idx]
        b1 = data[byte_idx + 1] if (bit_off > 1 and byte_idx + 1 < len(data)) else 0
        ch = ((b0 >> bit_off) | ((b1 << (8 - bit_off)) if bit_off > 1 else 0)) & 0x7F
        chars.append(chr(ch))
    return "".join(chars)


def encode_bcd_phone(number: str):
    """3GPP TS 23.040 semi-octet swapped BCD phone number encoder."""
    is_intl = number.startswith("+")
    digits = number[1:] if is_intl else number
    toa = 0x91 if is_intl else 0x81
    nib_map = {"*": 0x0A, "#": 0x0B}
    nibs = []
    for ch in digits:
        if "0" <= ch <= "9":
            nibs.append(ord(ch) - 0x30)
        elif ch in nib_map:
            nibs.append(nib_map[ch])
        else:
            raise ValueError(f"Invalid dial char {ch!r}")
    out = bytearray()
    for i in range(0, len(nibs), 2):
        d0 = nibs[i]
        d1 = nibs[i + 1] if (i + 1) < len(nibs) else 0x0F
        out.append(((d1 & 0x0F) << 4) | (d0 & 0x0F))
    return len(nibs), toa, bytes(out)


def build_sit_dial(number: str, token: int = 1) -> bytes:
    nb = number.encode("ascii")
    pay = struct.pack("<BBBB", 0, 0, len(nb), 0) + nb
    flen = 20 + len(pay)
    return struct.pack(
        "<HHHHBBH HBBHH",
        EXYNOS_START_MASK, token & 0xFFFF, EXYNOS_SINGLE_CFG, flen,
        EXYNOS_CH_ID_FMT_0, token & 0xFF, 0,
        SIT_DIAL, 0, 0, token & 0xFFFF, len(pay),
    ) + pay


def build_sit_sms_submit(number: str, text: str, token: int = 1) -> bytes:
    num_dig, toa, bcd = encode_bcd_phone(number)
    ud = gsm7_pack(text)
    tpdu = struct.pack("<BBBBB", 0x00, 0x01, token & 0xFF, num_dig, toa) + bcd + struct.pack("<BBB", 0x00, 0x00, len(text)) + ud
    flen = 20 + len(tpdu)
    return struct.pack(
        "<HHHHBBH HBBHH",
        EXYNOS_START_MASK, token & 0xFFFF, EXYNOS_SINGLE_CFG, flen,
        EXYNOS_CH_ID_FMT_0, token & 0xFF, 0,
        SIT_SEND_SMS, 0, 0, token & 0xFFFF, len(tpdu),
    ) + tpdu


def decode_stage1_ack(w64: int) -> dict:
    code = (w64 >> 48) & 0xFFFF
    diag0 = (w64 >> 32) & 0xFFFF
    bs = w64 & 0xFFFFFFFF
    return {
        "raw": w64,
        "stage_code": code,
        "stage_name": STAGE1_CODE_NAMES.get(code, f"ERR_0x{w64 & 0xFF:02x}" if code == 0 else f"0x{code:04x}"),
        "diag0_lo16": diag0,
        "boot_stage": bs,
        "boot_decoded": decode_boot_stage(bs),
    }


def decode_stage2_ack(w64: int) -> dict:
    code = (w64 >> 48) & 0xFFFF
    mid = (w64 >> 32) & 0xFFFF
    lo32 = w64 & 0xFFFFFFFF
    return {
        "raw": w64,
        "stage_code": code,
        "stage_name": STAGE2_CODE_NAMES.get(code, f"ERR_0x{w64 & 0xFF:02x}" if code == 0 else f"0x{code:04x}"),
        "meta16": mid,
        "lo32": lo32,
    }


def decode_md_info_ack(payload: bytes) -> dict:
    if len(payload) != 56:
        raise ValueError(f"Expected 56-byte MD_ACK_INFO payload, got {len(payload)}")
    spmi_sim, pcie_w, bar0_w, bar2_w, boot_err, s2mpu_w, toc_w = struct.unpack("<7Q", payload)
    boot_stage = boot_err & 0xFFFFFFFF
    err_rep = (boot_err >> 32) & 0xFFFFFFFF
    return {
        "spmi_sim": spmi_sim,
        "sim_det": (spmi_sim >> 56) & 0xFF,
        "pcie_word": pcie_w,
        "stage": (pcie_w >> 56) & 0xFF,
        "ltssm": (pcie_w >> 48) & 0xFF,
        "vid": pcie_w & 0xFFFF,
        "did": (pcie_w >> 16) & 0xFFFF,
        "bar0_word": bar0_w,
        "bar2_word": bar2_w,
        "boot_stage": boot_stage,
        "boot_decoded": decode_boot_stage(boot_stage),
        "err_report": err_rep,
        "s2mpu_word": s2mpu_w,
        "toc_summary": toc_w,
    }


def decode_md_toc_ack(payload: bytes) -> dict:
    if len(payload) < 4:
        raise ValueError(f"Short MD_ACK_TOC_INFO payload ({len(payload)} B)")
    toc_count, valid_flags = struct.unpack_from("<HH", payload, 0)
    entries = []
    pos = 4
    while pos + 24 <= len(payload):
        tag, b_off, m_off, size, crc, _ = struct.unpack_from("<6I", payload, pos)
        entries.append({
            "tag": tag,
            "name": TOC_TAG_NAMES.get(tag, f"SEC_{tag}"),
            "b_offset": b_off,
            "m_offset": m_off,
            "size": size,
            "crc": crc,
        })
        pos += 24
    return {"toc_count": toc_count, "valid_flags": valid_flags, "entries": entries}


def print_md_info(info: dict, rtt_ms: float) -> None:
    ltssm_str = "S_L0 (LINK UP!)" if info["ltssm"] == 0x11 else f"0x{info['ltssm']:02x}"
    bd = info["boot_decoded"]
    print(f"=== Exynos 5400 5G Modem Telemetry (SMD1 RTT={rtt_ms:.2f} ms) ===")
    print(f"  s5910 SPMI / SIM  : 0x{info['spmi_sim']:016x}  SIM_DET={info['sim_det']}")
    print(f"  PCIe0 Link        : stage=0x{info['stage']:02x}  LTSSM={ltssm_str}  VID:DID={info['vid']:04x}:{info['did']:04x}")
    print(f"  BAR0 / BAR2       : BAR0=0x{info['bar0_word']:016x}  BAR2=0x{info['bar2_word']:016x}")
    print(f"  Boot ROM Stage    : 0x{info['boot_stage']:08x} ({bd['class_name']})  err_report=0x{info['err_report']:08x}")
    print(f"  S2MPU_HSI1 Cage   : 0x{info['s2mpu_word']:016x}")
    print(f"  modem_a TOC       : 0x{info['toc_summary']:016x}")


def format_toc_table(toc: dict) -> str:
    lines = [
        f"modem_a TOC (count={toc['toc_count']}, validFlags=0x{toc['valid_flags']:04x}):",
        f"  {'NAME':<10}  {'B_OFFSET':>10}  {'M_OFFSET':>10}  {'SIZE':>10}  {'CRC32':>10}",
        f"  {'-'*10}  {'-'*10}  {'-'*10}  {'-'*10}  {'-'*10}",
    ]
    for e in toc["entries"]:
        lines.append(
            f"  {e['name']:<10}  0x{e['b_offset']:08x}  0x{e['m_offset']:08x}  0x{e['size']:08x}  0x{e['crc']:08x}"
        )
    if not toc["entries"]:
        lines.append("  (no TOC entries reported)")
    return "\n".join(lines)


# ============================================================================
# macOS libusb-1.0 Transport (Zero Pip Deps)
# ============================================================================

class SiloUsbModemLink:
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

    def recv_smd1(self, timeout_s: float = 3.0):
        buf = (ctypes.c_ubyte * 512)()
        deadline = time.monotonic() + timeout_s
        while time.monotonic() < deadline:
            res = extract_smd1_from_stream(self.rx_stream)
            if res is not None:
                return res
            rem_ms = max(20, int((deadline - time.monotonic()) * 1000))
            got = ctypes.c_int(0)
            rc = self.lib.libusb_bulk_transfer(self.handle, EP_IN, buf, 512, ctypes.byref(got), min(rem_ms, 200))
            if rc == 0 and got.value > 0:
                self.rx_stream.extend(bytes(buf[:got.value]))
            elif rc not in (0, -7):
                raise RuntimeError(f"USB Bulk IN failed: rc={rc}")
        raise TimeoutError(f"No valid SMD1 reply received within {timeout_s:.2f}s")

    def exchange_smd1(self, cmd_type: int, seq: int, payload: bytes = b"", timeout_s: float = 3.0):
        frame = encode_smd1(cmd_type, seq, payload)
        t0 = time.perf_counter()
        self.send_bytes(frame)
        rcmd, rseq, rpay = self.recv_smd1(timeout_s=timeout_s)
        return rcmd, rseq, rpay, (time.perf_counter() - t0) * 1000.0


# ============================================================================
# CLI Operations (`--self-test`, `--info`, `--toc`, `--bar0-read`, `--dump-bar0`, `--power-off`)
# ============================================================================

def run_self_test() -> int:
    tests = []

    # 1. CRC-16-CCITT & SMD1 magic disjointness
    assert crc16_ccitt(b"123456789") == 0x29B1
    assert crc16_ccitt(SMD1_MAGIC) == 0x6EDF
    assert SMD1_MAGIC not in (b"SN", b"WF", b"\xbe\x50")
    tests.append("SMD1 CRC-16-CCITT ('123456789'==0x29B1, 'MD'==0x6EDF) & disjointness")

    # 2. SMD1 encode/decode + noisy stream resync + CRC corruption rejection
    req = encode_smd1(MD_CMD_BAR0_RD, 11, struct.pack("<I", 0x10))
    assert decode_smd1(req) == (MD_CMD_BAR0_RD, 11, struct.pack("<I", 0x10))
    noisy = bytearray(b"MODEM PCIE0 MD_NOISE \x57\x46\x01\x00" + req + b"TAIL")
    assert extract_smd1_from_stream(noisy) == (MD_CMD_BAR0_RD, 11, struct.pack("<I", 0x10))
    assert bytes(noisy) == b"TAIL"
    bad = bytearray(req)
    bad[-1] ^= 0x33
    try:
        decode_smd1(bytes(bad))
        raise AssertionError("Should reject bad CRC")
    except ValueError:
        pass
    tests.append("SMD1 framing encode/decode, stream resync & CRC rejection")

    # 3. Exynos 5400 BOOT_STAGE_5400 decoder
    assert decode_boot_stage(0x0000)["class_name"] == "ROM_IDLE"
    assert decode_boot_stage(0x0001)["class_name"] == "ROM_START"
    assert decode_boot_stage(0x001F)["class_name"] == "PCI_LINKUP"
    assert decode_boot_stage(0x007F)["class_name"] == "CP_BOOT_WAIT_DB"
    assert decode_boot_stage(0x0FFF)["class_name"] == "STAGE1_PBL_DL"
    assert decode_boot_stage(0x3FFF)["class_name"] == "STAGE2_BL1_DONE"
    assert decode_boot_stage(0xFFFF)["class_name"] == "BOOT_STAGE_DONE"
    assert not decode_boot_stage(0xFFFFFFFF)["valid"]
    tests.append("Exynos 5400 BOOT_STAGE_5400 classification (ROM..DONE + BOOT_FAIL)")

    # 4. SBD 2 MiB SHMEM cage layout + 20B sbd_rb_desc + 24B Stage 1 boot header
    for rid in range(len(SBD_REGION_OFFSETS)):
        addr = sbd_layout_addr(MODEM_DMA_BASE, rid)
        assert MODEM_DMA_BASE <= addr < MODEM_DMA_END
    assert sbd_layout_addr(MODEM_DMA_BASE, 3) == 0x84200F0C
    assert sbd_layout_addr(MODEM_DMA_BASE, 8) == 0x84280000
    assert sbd_layout_addr(MODEM_DMA_BASE, 10) == 0
    rb = build_sbd_rb_desc_20b(EXYNOS_CH_ID_FMT_0, 0, 1, 32, 2048)
    assert len(rb) == 20 and struct.unpack("<HHHHIHHHH", rb) == (245, 0, 0, 1, 2, 32, 1, 2048, 0)
    b1 = build_boot_stage1_hdr_24b(0x84280000, 0x18000, 0x0001)
    assert len(b1) == 24 and struct.unpack("<6I", b1) == (0x84280000, 0, 0x18000, 1, 0xBDBD, 0xCAFE)
    tests.append("SBD 2 MiB SHMEM layout (0x84200000), 20B sbd_rb_desc & 24B Stage 1 hdr")

    # 5. Exynos/SIT request/response framing
    sit_req = build_sit_req_20b(0, 0x0042)
    assert len(sit_req) == 20 and struct.unpack_from("<HHHHBB", sit_req, 0) == (0xABCD, 0x42, 0xC000, 20, 245, 0x42)
    assert struct.unpack_from("<HBBHH", sit_req, 12) == (SIT_GET_BASEBAND_VERSION, 0, 0, 0x42, 0)
    sit_rep = build_sit_resp(SIT_GET_BASEBAND_VERSION, 0x42, 0, b"S5400-EL2")
    assert len(sit_rep) == 29 and sit_rep[20:] == b"S5400-EL2"
    tests.append("Exynos/SIT 12B link + 8B RCM request/response framing")

    # 6. MD_ACK_INFO (56 B) & MD_ACK_TOC_INFO decode + table formatting
    info_pay = struct.pack(
        "<7Q",
        0x0100000000000059,
        0x06111000A5A5144D,
        0x0001000040000000,
        0x0000000000000000,
        0x000000000000007F,
        0x0000000200000002,
        0x8004000000000200,
    )
    info = decode_md_info_ack(info_pay)
    assert info["vid"] == 0x144D and info["did"] == 0xA5A5 and info["ltssm"] == 0x11
    assert info["boot_decoded"]["class_name"] == "CP_BOOT_WAIT_DB"
    toc_pay = struct.pack("<HH", 4, 1) + struct.pack("<6I", 0, 0x200, 0x0, 0x18000, 0x12345678, 0) \
            + struct.pack("<6I", 1, 0x20000, 0x40000000, 0x3800000, 0x9ABCDEF0, 0)
    toc = decode_md_toc_ack(toc_pay)
    assert toc["toc_count"] == 4 and len(toc["entries"]) == 2 and toc["entries"][0]["name"] == "BOOT"
    assert "MAIN" in format_toc_table(toc)
    tests.append("SMD1 MD_ACK_INFO (56B) & MD_ACK_TOC_INFO decode + table format")

    # 7. 3GPP TS 23.038 GSM-7 canonical "hellohello", semi-octet BCD, SIT_DIAL, SIT_SEND_SMS & Stage-1 handoff
    packed = gsm7_pack("hellohello")
    assert packed == bytes.fromhex("E8329BFD4697D9EC37")
    assert gsm7_unpack(packed, 10) == "hellohello"
    ndig, toa, bcd = encode_bcd_phone("+17875551234")
    assert (ndig, toa, bcd) == (11, 0x91, bytes.fromhex("7178551532F4"))
    dial_f = build_sit_dial("+17875551234", token=0x42)
    assert len(dial_f) == 36 and dial_f[24:] == b"+17875551234"
    sms_f = build_sit_sms_submit("+17875551234", "hellohello", token=9)
    assert len(sms_f) == 43 and sms_f[34:] == bytes.fromhex("E8329BFD4697D9EC37")
    st1 = decode_stage1_ack(0x5401A5A500003FFF)
    assert st1["stage_name"] == "BL1_DOWNLOAD_DONE" and st1["diag0_lo16"] == 0xA5A5
    st2_ok = decode_stage2_ack(0x54200711A5A5144D)
    assert st2_ok["stage_name"] == "STAGE2_PSP_RELINK_OK" and st2_ok["lo32"] == 0xA5A5144D
    assert decode_stage2_ack(0x5421000000003FFF)["stage_name"] == "STUCK_AT_BL1"
    assert decode_stage2_ack(0x542200010000FFFF)["stage_name"] == "WAIT_CP2AP_WAKE_TIMEOUT"
    assert decode_stage2_ack(0x542304010000FFFF)["stage_name"] == "RELINK_TIMEOUT"
    assert decode_stage2_ack(0x54FA000000000001)["stage_name"] == "TRAPPED_BY_CRASH_GUARD"
    assert decode_smd1(encode_smd1(MD_CMD_BOOT_STAGE2, 25, b"")) == (MD_CMD_BOOT_STAGE2, 25, b"")
    st2_pay = struct.pack("<III", 0xB810, 0x16800, 1)
    assert decode_smd1(encode_smd1(MD_CMD_BOOT_STAGE2, 26, st2_pay)) == (MD_CMD_BOOT_STAGE2, 26, st2_pay)
    st1_pay = struct.pack("<II", 0x410, 0xB400)
    assert decode_smd1(encode_smd1(MD_CMD_BOOT_STAGE1, 29, st1_pay)) == (MD_CMD_BOOT_STAGE1, 29, st1_pay)
    assert decode_smd1(encode_smd1(MD_CMD_MSI_DUMP, 27, b"")) == (MD_CMD_MSI_DUMP, 27, b"")
    peek_pay = struct.pack("<II", (2 << 28) | 0x400, 256)
    assert decode_smd1(encode_smd1(MD_CMD_MODEM_PEEK, 28, peek_pay)) == (MD_CMD_MODEM_PEEK, 28, peek_pay)
    assert decode_smd1(encode_smd1(MD_CMD_IPC_DUMP, 30, b"")) == (MD_CMD_IPC_DUMP, 30, b"")
    smd_dial = encode_smd1(MD_CMD_DIAL, 21, b"+17875551234")
    assert decode_smd1(smd_dial) == (MD_CMD_DIAL, 21, b"+17875551234")
    tests.append("3GPP GSM-7 ('hellohello'==E8329BFD4697D9EC37), BCD, SIT_DIAL/SMS & Stage-1/2 handoff")

    udl_req = struct.pack("<IIII", 3, UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_CRC | UDL_FLAG_DONE, 0, 10000)
    assert decode_smd1(encode_smd1(MD_CMD_UDL_STAGE, 31, udl_req)) == (MD_CMD_UDL_STAGE, 31, udl_req)
    udl_ack = struct.pack("<12I", 0, 3, 1756, 0x524E694, 0xA13D, 0xC13D, 0xC13D, 4200, 0x5000, 0x5000, 0x700, 0x700)
    assert decode_smd1(encode_smd1(MD_ACK_UDL_STAGE, 31, udl_ack)) == (MD_ACK_UDL_STAGE, 31, udl_ack)
    assert UDL_STATUS_NAMES[0] == "OK"
    assert UDL_STAGE_DEFAULT_FLAGS[0] == (UDL_FLAG_DONE | UDL_FLAG_BOOT)
    assert UDL_STAGE_DEFAULT_FLAGS[1] == (UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_DONE)
    tests.append("STD_UDL (MD_CMD_UDL_STAGE / 0x8E) framing, stage flags & status codec")

    for i, name in enumerate(tests, 1):
        print(f"  [PASS {i}/{len(tests)}] {name}")
    print(f"ALL {len(tests)}/{len(tests)} Silo Modem modem_ctl.py self-tests PASSED!")
    return 0


def send_wake(link: SiloUsbModemLink) -> None:
    print("Sending 'M' over USB-C -> waking s5910 + S2MPU_HSI1 + Exynos 5400 PCIe0...", flush=True)
    link.send_bytes(b"M")
    time.sleep(0.7)
    link._drain_rx()


def cmd_info(link: SiloUsbModemLink, wake: bool) -> int:
    if wake:
        send_wake(link)
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_INFO, 1, b"")
    if rcmd != MD_ACK_INFO:
        print(f"ERROR: Expected MD_ACK_INFO (0x81), got 0x{rcmd:02x}", file=sys.stderr)
        return 1
    print_md_info(decode_md_info_ack(rpay), rtt_ms)
    return 0


def cmd_toc(link: SiloUsbModemLink) -> int:
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_TOC_INFO, 2, b"")
    if rcmd != MD_ACK_TOC_INFO:
        print(f"ERROR: Expected MD_ACK_TOC_INFO (0x83), got 0x{rcmd:02x}", file=sys.stderr)
        return 1
    print(f"=== modem_a TOC Table (SMD1 RTT={rtt_ms:.2f} ms) ===")
    print(format_toc_table(decode_md_toc_ack(rpay)))
    return 0


def cmd_bar0_read(link: SiloUsbModemLink, reg_off: int, seq: int = 3) -> int:
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_BAR0_RD, seq, struct.pack("<I", reg_off & 0xFFFFFFFF))
    if rcmd != MD_ACK_BAR0_RD or len(rpay) != 8:
        print(f"ERROR: Expected MD_ACK_BAR0_RD (0x82, 8B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    roff, rval = struct.unpack("<II", rpay)
    note = f"  ({MSI_REG_NAMES[roff]})" if roff in MSI_REG_NAMES else ""
    if roff == 0x10:
        note += f" [{decode_boot_stage(rval)['class_name']}]"
    print(f"BAR0[+0x{roff:04x}] = 0x{rval:08x}  ({rtt_ms:.2f} ms){note}")
    return 0


def cmd_dump_bar0(link: SiloUsbModemLink, count: int) -> int:
    print(f"=== Exynos 5400 BAR0 Live Dump ({count} x u32) ===")
    for i in range(count):
        rc = cmd_bar0_read(link, i * 4, seq=(0x10 + i) & 0xFF)
        if rc != 0:
            return rc
    return 0


def cmd_power_off(link: SiloUsbModemLink) -> int:
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_POWER_OFF, 0xFE, b"")
    if rcmd != MD_ACK_POWER_OFF or len(rpay) != 8:
        print(f"ERROR: Expected MD_ACK_POWER_OFF (0x84, 8B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    status, s2mpu_lock = struct.unpack("<II", rpay)
    print(f"MODEM POWER OFF ACK ({rtt_ms:.2f} ms): status=0x{status:08x}  s2mpuLock=0x{s2mpu_lock:08x}")
    return 0 if status == 0 else 1


def cmd_boot_stage1(link: SiloUsbModemLink, boff=None, bsize=None) -> int:
    pay = b""
    if boff is not None or bsize is not None:
        use_boff = 0x410 if boff is None else boff
        use_bsize = 0xB400 if bsize is None else bsize
        pay = struct.pack("<II", use_boff & 0xFFFFFFFF, use_bsize & 0xFFFFFFFF)
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_BOOT_STAGE1, 0x20, pay, timeout_s=5.0)
    if rcmd != MD_ACK_BOOT_STAGE1 or len(rpay) != 8:
        print(f"ERROR: Expected MD_ACK_BOOT_STAGE1 (0x85, 8B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    (w64,) = struct.unpack("<Q", rpay)
    d = decode_stage1_ack(w64)
    print(
        f"STAGE-1 BOOT HANDOFF ({rtt_ms:.2f} ms): {d['stage_name']} "
        f"(raw=0x{w64:016x} diag0=0x{d['diag0_lo16']:04x} boot_stage=0x{d['boot_stage']:08x} [{d['boot_decoded']['class_name']}])"
    )
    return 0 if d["stage_code"] in (0x5401, 0x5402, 0x5403) else 1


def cmd_boot_stage2(link: SiloUsbModemLink, boff=None, bsize=None, db_mask=False) -> int:
    pay = b""
    if boff is not None or bsize is not None or db_mask:
        use_boff = 0xB810 if boff is None else boff
        use_bsize = 0x16800 if bsize is None else bsize
        flags = 1 if db_mask else 0
        pay = struct.pack("<III", use_boff & 0xFFFFFFFF, use_bsize & 0xFFFFFFFF, flags)
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_BOOT_STAGE2, 0x25, pay, timeout_s=10.0)
    if rcmd != MD_ACK_BOOT_STAGE2 or len(rpay) != 8:
        print(f"ERROR: Expected MD_ACK_BOOT_STAGE2 (0x8A, 8B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    (w64,) = struct.unpack("<Q", rpay)
    d = decode_stage2_ack(w64)
    extra = ""
    if d["stage_code"] == 0x5420:
        gpa5 = (d["meta16"] >> 8) & 0xFF
        ltssm = d["meta16"] & 0xFF
        vid = d["lo32"] & 0xFFFF
        did = (d["lo32"] >> 16) & 0xFFFF
        extra = f" gpa5=0x{gpa5:02x} ltssm=0x{ltssm:02x} id={vid:04x}:{did:04x}"
    elif d["stage_code"] in (0x5421, 0x5424, 0x54EE):
        extra = f" sub_boot_stage=0x{d['meta16']:04x} boot_stage=0x{d['lo32']:08x}"
    elif d["stage_code"] == 0x5422:
        extra = f" gpa5=0x{d['meta16']:04x} (waiting CP2AP_WAKEUP==1)"
    elif d["stage_code"] == 0x5423:
        ltssm = (d["meta16"] >> 8) & 0xFF
        gpa5 = d["meta16"] & 0xFF
        extra = f" ltssm=0x{ltssm:02x} gpa5=0x{gpa5:02x}"
    elif d["stage_code"] == 0x54FA:
        extra = f" fault_seq={d['lo32']}"
    print(f"STAGE-2a PSP HANDOFF ({rtt_ms:.2f} ms): {d['stage_name']} (raw=0x{w64:016x}{extra})")
    return 0 if d["stage_code"] == 0x5420 else 1


def cmd_dump_msi(link: SiloUsbModemLink) -> int:
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_MSI_DUMP, 0x26, b"", timeout_s=3.0)
    if rcmd != MD_ACK_MSI_DUMP or len(rpay) != 128:
        print(f"ERROR: Expected MD_ACK_MSI_DUMP (0x8B, 128B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    words = struct.unpack("<32I", rpay)
    print(f"=== Exynos 5400 MSI SHMEM & Staging Dump (SMD1 RTT={rtt_ms:.2f} ms) ===")
    for i in range(20):
        off = i * 4
        name = MSI_REG_NAMES.get(off, f"off_0x{off:02x}")
        note = f" [{decode_boot_stage(words[i])['class_name']}]" if off == 0x10 else ""
        print(f"  SHMEM[+0x{off:02x}] {name:<14s} = 0x{words[i]:08x}{note}")
    stg = " ".join(f"0x{words[20 + k]:08x}" for k in range(8))
    print(f"  STAGED[0x84280000..+1C] = {stg}")
    gpa5, gpp16, b9200, b9204 = words[28], words[29], words[30], words[31]
    print(
        f"  GPIOs: gpa5=0x{gpa5:04x} (PS_HOLD={gpa5 & 1} CP2AP_WAKE={(gpa5 >> 1) & 1} CP_ACTIVE={(gpa5 >> 2) & 1}) "
        f"gpp16=0x{gpp16:04x} (AP2CP_WAKE={gpp16 & 1} DUMP={(gpp16 >> 1) & 1} PDA_ACT={(gpp16 >> 2) & 1} CP_WRST={(gpp16 >> 3) & 1})"
    )
    print(f"  BAR0[0x9200]=0x{b9200:08x}  BAR0[0x9204]=0x{b9204:08x}")
    return 0


def cmd_dump_ipc(link: SiloUsbModemLink) -> int:
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_IPC_DUMP, 0x31, b"", timeout_s=3.0)
    if rcmd != MD_ACK_IPC_DUMP or len(rpay) != 192:
        print(f"ERROR: Expected MD_ACK_IPC_DUMP (0x8D, 192B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    words = struct.unpack("<48I", rpay)
    hdr_names = {
        0x00: "magic", 0x04: "mem_access",
        0x08: "fmt_tx_h", 0x0C: "fmt_tx_t", 0x10: "fmt_rx_h", 0x14: "fmt_rx_t",
        0x18: "raw_tx_h", 0x1C: "raw_tx_t", 0x20: "raw_rx_h", 0x24: "raw_rx_t",
        0x64: "srinfo_off", 0x70: "cap_off",
    }
    cmsg_names = {
        0x800: "ap2cp_msg", 0x804: "cp2ap_msg",
        0x808: "ap2cp_united_status", 0x80C: "cp2ap_united_status",
        0x824: "ap2cp_kerneltime", 0x82C: "ap2cp_handover_blk", 0x830: "cp_fault_830",
    }
    print(f"=== Exynos 5400 SHMEM_IPC (0xEA400000) Dump (SMD1 RTT={rtt_ms:.2f} ms) ===")
    for i in range(32):
        off = i * 4
        if off in hdr_names or words[i] != 0:
            nm = hdr_names.get(off, f"hdr_0x{off:02x}")
            print(f"  IPC[+0x{off:03x}] {nm:<20s} = 0x{words[i]:08x}")
    for i in range(16):
        off = 0x800 + i * 4
        val = words[32 + i]
        if off in cmsg_names or val != 0:
            nm = cmsg_names.get(off, f"cmsg_0x{off:03x}")
            print(f"  IPC[+0x{off:03x}] {nm:<20s} = 0x{val:08x}")
    return 0


def cmd_udl_stage(
    link: SiloUsbModemLink,
    stage_id: int,
    flags: int,
    src_kind: int = 0,
    timeout_ms: int = 3000,
) -> int:
    usb_tmo = max(120.0 if stage_id == 3 else 20.0, (timeout_ms / 1000.0) + 15.0)
    pay = struct.pack("<IIII", stage_id & 0xFFFFFFFF, flags & 0xFFFFFFFF, src_kind & 0xFFFFFFFF, timeout_ms & 0xFFFFFFFF)
    sname = UDL_STAGE_NAMES.get(stage_id, f"STAGE_{stage_id}")
    print(f"Sending STD_UDL stage={stage_id} ({sname}) flags=0x{flags:02x} src={src_kind} tmo={timeout_ms}ms...", flush=True)
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_UDL_STAGE, (0x40 + stage_id) & 0xFF, pay, timeout_s=usb_tmo)
    if rcmd != MD_ACK_UDL_STAGE or len(rpay) != 48:
        print(f"ERROR: Expected MD_ACK_UDL_STAGE (0x8E, 48B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    (status, st_id, chunks, nbytes, last_req, last_exp, last_rx, elapsed_ms,
     tx_h, tx_t, rx_h, rx_t) = struct.unpack("<12I", rpay)
    st_name = UDL_STATUS_NAMES.get(status, f"ERR_{status}")
    mbps = (nbytes / (1024.0 * 1024.0)) / (max(elapsed_ms, 1) / 1000.0) if nbytes > 0 else 0.0
    print(
        f"STD_UDL Stage {st_id} ({sname}): status={status} [{st_name}] "
        f"chunks={chunks} bytes={nbytes} (0x{nbytes:x}) elapsed={elapsed_ms} ms "
        f"({mbps:.2f} MiB/s, USB RTT={rtt_ms:.2f} ms)"
    )
    print(
        f"  last_req=0x{last_req:04x} exp=0x{last_exp:04x} rx=0x{last_rx:08x} "
        f"RAW_TXQ(h=0x{tx_h:x},t=0x{tx_t:x}) RAW_RXQ(h=0x{rx_h:x},t=0x{rx_t:x})"
    )
    return 0 if status == 0 else 1


def cmd_boot_udl(link: SiloUsbModemLink, timeout_ms: int = 3000) -> int:
    seq_stages = [
        (1, UDL_STAGE_DEFAULT_FLAGS[1], 0, timeout_ms),
        (2, UDL_STAGE_DEFAULT_FLAGS[2], 0, timeout_ms),
        (3, UDL_STAGE_DEFAULT_FLAGS[3], 0, max(timeout_ms, 10000)),
        (4, UDL_STAGE_DEFAULT_FLAGS[4], 0, timeout_ms),
        (5, UDL_STAGE_DEFAULT_FLAGS[5], 0, timeout_ms),
        (6, UDL_STAGE_DEFAULT_FLAGS[6], 0, timeout_ms),
    ]
    for st_id, fl, sk, tmo in seq_stages:
        rc = cmd_udl_stage(link, st_id, fl, src_kind=sk, timeout_ms=tmo)
        if rc != 0:
            return rc
    return 0


def cmd_peek_meta(link: SiloUsbModemLink) -> int:
    pay = struct.pack("<II", 3 << 28, 0)
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_MODEM_PEEK, 0x30, pay, timeout_s=3.0)
    if rcmd != MD_ACK_MODEM_PEEK or len(rpay) != 32:
        print(f"ERROR: Expected MD_ACK_MODEM_PEEK (0x8C, 32B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    m_ino, m_sz, m_dn, c_ino, c_sz, c_dn, v_valid, m_valid = struct.unpack("<8I", rpay)
    print(f"=== Modem & Vendor ext4 Metadata (SMD1 RTT={rtt_ms:.2f} ms) ===")
    print(
        f"  modem_a/modem.bin  : valid={m_valid} ino={m_ino} size={m_sz} (0x{m_sz:08x}) "
        f"depth={m_dn >> 16} nent={m_dn & 0xFFFF}"
    )
    print(
        f"  vendor_a/bin/cbd   : valid={v_valid} ino={c_ino} size={c_sz} (0x{c_sz:08x}) "
        f"depth={c_dn >> 16} nent={c_dn & 0xFFFF}"
    )
    return 0


def _print_hex_dump(data: bytes, base_off: int) -> None:
    for pos in range(0, len(data), 16):
        chunk = data[pos : pos + 16]
        hexs = " ".join(f"{b:02x}" for b in chunk)
        asci = "".join(chr(b) if 32 <= b < 127 else "." for b in chunk)
        print(f"  0x{base_off + pos:08x}: {hexs:<47s}  |{asci}|")


def cmd_peek(link: SiloUsbModemLink, target_name: str, off: int, req_len: int, out_path=None) -> int:
    if target_name not in PEEK_TARGETS:
        print(f"ERROR: Unknown peek target '{target_name}' (use modem, staged, cbd)", file=sys.stderr)
        return 1
    target_id = PEEK_TARGETS[target_name]
    data = bytearray()
    cur_off = off
    remaining = req_len
    seq = 0x40
    t0 = time.perf_counter()
    next_prog = 65536
    while remaining > 0:
        chunk_req = min(256, remaining)
        raw0 = ((target_id & 0xF) << 28) | (cur_off & 0x0FFFFFFF)
        pay = struct.pack("<II", raw0, chunk_req)
        rcmd, _, rpay, _ = link.exchange_smd1(MD_CMD_MODEM_PEEK, seq & 0xFF, pay, timeout_s=5.0)
        seq = (seq + 1) & 0xFF
        if rcmd != MD_ACK_MODEM_PEEK:
            print(f"ERROR: Expected MD_ACK_MODEM_PEEK (0x8C), got 0x{rcmd:02x}", file=sys.stderr)
            return 1
        if not rpay:
            break
        data.extend(rpay)
        cur_off += len(rpay)
        remaining -= len(rpay)
        if req_len >= 65536 and len(data) >= next_prog:
            print(f"  ... read {len(data)}/{req_len} B ({time.perf_counter() - t0:.2f}s)", flush=True)
            next_prog += 65536
        if len(rpay) < chunk_req:
            break
    elapsed = time.perf_counter() - t0
    if out_path is not None:
        with open(out_path, "wb") as f:
            f.write(data)
        print(f"PEEK {target_name}@0x{off:x} -> {len(data)} bytes written to {out_path} ({elapsed:.2f}s)")
    else:
        print(f"=== PEEK {target_name}@0x{off:08x} ({len(data)} B, {elapsed:.2f}s) ===")
        _print_hex_dump(bytes(data), off)
    return 0


def cmd_sim_status(link: SiloUsbModemLink) -> int:
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_SIM_STATUS, 0x21, b"")
    if rcmd != MD_ACK_SIM_STATUS or len(rpay) < 8:
        print(f"ERROR: Expected MD_ACK_SIM_STATUS (0x86), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    sim_det = struct.unpack_from("<Q", rpay, 0)[0]
    sit_w = struct.unpack_from("<Q", rpay, 8)[0] if len(rpay) >= 16 else 0
    ese_en = sim_det & 1
    ese_rst = (sim_det >> 1) & 1
    print(f"SIM / eSIM STATUS ({rtt_ms:.2f} ms): sim_probe=0x{sim_det:016x} (eSE_EN={ese_en} eSE_RST={ese_rst}) sit=0x{sit_w:016x}")
    return 0


def cmd_dial(link: SiloUsbModemLink, number: str) -> int:
    nb = number.encode("ascii")
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_DIAL, 0x22, nb)
    if rcmd != MD_ACK_DIAL or len(rpay) != 8:
        print(f"ERROR: Expected MD_ACK_DIAL (0x87, 8B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    sit_len, status = struct.unpack("<II", rpay)
    print(f"SIT_DIAL '{number}' ({rtt_ms:.2f} ms): sit_frame={sit_len} B status=0x{status:08x}")
    return 0 if status == 0 else 1


def cmd_call_ctrl(link: SiloUsbModemLink, cmd_tag: int, call_id: int = 1, label: str = "CALL_CTRL") -> int:
    pay = struct.pack("<II", cmd_tag & 0xFFFFFFFF, call_id & 0xFFFFFFFF)
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_CALL_CTRL, 0x23, pay)
    if rcmd != MD_ACK_CALL_CTRL or len(rpay) != 8:
        print(f"ERROR: Expected MD_ACK_CALL_CTRL (0x88, 8B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    sit_len, status = struct.unpack("<II", rpay)
    print(f"{label} ({rtt_ms:.2f} ms): sit_frame={sit_len} B status=0x{status:08x}")
    return 0 if status == 0 else 1


def cmd_send_sms(link: SiloUsbModemLink, number: str, text: str) -> int:
    nb = number.encode("ascii")
    tb = text.encode("ascii")
    pay = struct.pack("<BB", len(nb), len(tb)) + nb + tb
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_SEND_SMS, 0x24, pay)
    if rcmd != MD_ACK_SEND_SMS or len(rpay) != 8:
        print(f"ERROR: Expected MD_ACK_SEND_SMS (0x89, 8B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    tpdu_sit, status = struct.unpack("<II", rpay)
    print(
        f"SIT_SEND_SMS '{number}' ({len(tb)} chars, {rtt_ms:.2f} ms): "
        f"tpdu={tpdu_sit & 0xFFFF} B sit_frame={(tpdu_sit >> 16) & 0xFFFF} B status=0x{status:08x}"
    )
    return 0 if status == 0 else 1


def main() -> int:
    ap = argparse.ArgumentParser(description="Silo EL2 Exynos 5400 5G Modem Operator (SMD1 over USB-C)")
    ap.add_argument("--self-test", action="store_true", help="Run offline SMD1 / Boot Stage / SBD / SIT / 3GPP SMS unit tests")
    ap.add_argument("--info", action="store_true", help="Query Exynos 5400 SPMI/SIM/PCIe0/BAR/boot_stage/S2MPU/TOC info")
    ap.add_argument("--wake", action="store_true", help="Send 'M' to wake Exynos 5400 PCIe0 before commands")
    ap.add_argument("--toc", action="store_true", help="Fetch parsed modem_a Samsung TOC entries")
    ap.add_argument("--bar0-read", metavar="OFF_HEX", help="Peek single 32-bit Exynos 5400 BAR0 register")
    ap.add_argument("--dump-bar0", type=int, metavar="COUNT", help="Dump COUNT consecutive 32-bit BAR0 registers")
    ap.add_argument("--boot-stage1", action="store_true", help="Trigger Exynos 5400 Stage-1 BL1 handoff (TOC[1] 0x410/0xB400)")
    ap.add_argument("--boot-stage2", action="store_true", help="Trigger Exynos 5400 Stage-2a Bootloader (TOC[1]+0xB400) handoff + PCIe recycle")
    ap.add_argument("--boff", metavar="HEX", help="Override modem.bin file offset for --boot-stage1 / --boot-stage2")
    ap.add_argument("--bsize", metavar="HEX", help="Override image byte size for --boot-stage1 / --boot-stage2")
    ap.add_argument("--db-mask", action="store_true", help="Use DOORBELL_INT_MASK(0) = 0x00010000 for --boot-stage2")
    ap.add_argument("--dump-msi", action="store_true", help="Dump SHMEM msi_reg_type, staged[0..7], GPIOs & BAR0 diag")
    ap.add_argument("--dump-ipc", action="store_true", help="Dump SHMEM_IPC (0xEA400000) header & control messages")
    ap.add_argument("--udl-stage", type=lambda s: int(s, 0), metavar="STAGE", help="Stream STD_UDL stage via SHMEM_IPC RAW_TXQ/RXQ")
    ap.add_argument("--udl-flags", type=lambda s: int(s, 0), default=None, metavar="HEX", help="STD_UDL bitmask (1=START,2=BIN,4=CRC,8=DONE,16=BOOT,32=32K)")
    ap.add_argument("--udl-src", type=int, default=0, metavar="KIND", help="STD_UDL payload source (0=modem.bin TOC, 1=zero-filled)")
    ap.add_argument("--udl-timeout", type=lambda s: int(s, 0), default=3000, metavar="MS", help="STD_UDL per-step timeout ms (default 3000)")
    ap.add_argument("--boot-udl", action="store_true", help="Run Stage-2b STD_UDL stages 0..6 (TOC, BOOT, PSP, MAIN, APM, VSS, DBGCORE)")
    ap.add_argument("--peek-meta", action="store_true", help="Read modem.bin and vendor_a/bin/cbd inode metadata")
    ap.add_argument("--peek", nargs=3, metavar=("TARGET", "OFF", "LEN"), help="Read bytes from modem|staged|cbd")
    ap.add_argument("--out", metavar="FILE", help="Write --peek raw bytes to FILE instead of hex dump")
    ap.add_argument("--sim-status", action="store_true", help="Query SIM/eSIM & baseband registration status")
    ap.add_argument("--dial", metavar="NUMBER", help="Build & send SIT_DIAL outgoing cellular voice call")
    ap.add_argument("--hangup", action="store_true", help="Send SIT_HANGUP call release")
    ap.add_argument("--answer", action="store_true", help="Send SIT_ANSWER call accept")
    ap.add_argument("--send-sms", nargs=2, metavar=("NUMBER", "TEXT"), help="Build & send 3GPP TS 23.040 SMS-SUBMIT (GSM-7)")
    ap.add_argument("--power-off", action="store_true", help="Cleanly power off Exynos 5400 & lock S2MPU_HSI1 DENY ALL")
    ap.add_argument("--timeout", type=float, default=10.0, help="USB open timeout seconds")
    args = ap.parse_args()

    if args.self_test:
        return run_self_test()

    any_op = any([
        args.info, args.toc, args.bar0_read is not None, args.dump_bar0 is not None,
        args.boot_stage1, args.boot_stage2, args.dump_msi, args.dump_ipc,
        args.udl_stage is not None, args.boot_udl,
        args.peek_meta, args.peek is not None, args.sim_status,
        args.dial is not None, args.hangup, args.answer,
        args.send_sms is not None, args.power_off,
    ])
    if not any_op:
        ap.print_help()
        return 1

    link = SiloUsbModemLink()
    link.open(timeout_s=args.timeout)
    try:
        rc = 0
        if args.wake:
            send_wake(link)
        if args.info:
            rc |= cmd_info(link, wake=False)
        if args.toc:
            rc |= cmd_toc(link)
        if args.bar0_read is not None:
            rc |= cmd_bar0_read(link, int(args.bar0_read, 0))
        if args.dump_bar0 is not None:
            rc |= cmd_dump_bar0(link, args.dump_bar0)
        boff_v = int(args.boff, 0) if args.boff is not None else None
        bsize_v = int(args.bsize, 0) if args.bsize is not None else None
        if args.boot_stage1:
            rc |= cmd_boot_stage1(link, boff=boff_v, bsize=bsize_v)
        if args.boot_stage2:
            rc |= cmd_boot_stage2(link, boff=boff_v, bsize=bsize_v, db_mask=args.db_mask)
        if args.dump_msi:
            rc |= cmd_dump_msi(link)
        if args.dump_ipc:
            rc |= cmd_dump_ipc(link)
        if args.udl_stage is not None:
            ufl = args.udl_flags
            if ufl is None:
                ufl = UDL_STAGE_DEFAULT_FLAGS.get(args.udl_stage, UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_DONE)
            rc |= cmd_udl_stage(link, args.udl_stage, ufl, src_kind=args.udl_src, timeout_ms=args.udl_timeout)
        if args.boot_udl:
            rc |= cmd_boot_udl(link, timeout_ms=args.udl_timeout)
        if args.peek_meta:
            rc |= cmd_peek_meta(link)
        if args.peek is not None:
            p_tgt, p_off, p_len = args.peek
            rc |= cmd_peek(link, p_tgt, int(p_off, 0), int(p_len, 0), out_path=args.out)
        if args.sim_status:
            rc |= cmd_sim_status(link)
        if args.dial is not None:
            rc |= cmd_dial(link, args.dial)
        if args.answer:
            rc |= cmd_call_ctrl(link, 1, 0, "SIT_ANSWER")
        if args.hangup:
            rc |= cmd_call_ctrl(link, 0, 1, "SIT_HANGUP")
        if args.send_sms is not None:
            rc |= cmd_send_sms(link, args.send_sms[0], args.send_sms[1])
        if args.power_off:
            rc |= cmd_power_off(link)
        return rc
    finally:
        link.close()


if __name__ == "__main__":
    raise SystemExit(main())
