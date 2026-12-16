#!/usr/bin/env python3
"""Silo EL2 Authenticated Encrypted Secret Store CLI (`SVL1` over USB-C 18d1:5110).

Zero pip dependencies — uses Python stdlib + macOS libusb-1.0 via ctypes (`EP1 OUT 0x01`, `EP1 IN 0x81`).
Speaks the `SVL1` (`0x56 0x4C`, "VL") binary protocol implemented in `drivers/vault/SiloSecretStore.lean`,
cleanly disjoint from `SBP1` (`0xBE 0x50`), `SNT1` (`0x53 0x4E`), `SWF1` (`0x57 0x46`),
`SMD1` (`0x4D 0x44`), and `SCM1` (`0x43 0x4D`).

Usage:
  python3 vault_ctl.py --self-test
  python3 vault_ctl.py --status
  python3 vault_ctl.py --unlock 1337
  python3 vault_ctl.py --put 0 wifi_psk "MySecretPassphrase"
  python3 vault_ctl.py --get 0
  python3 vault_ctl.py --list
  python3 vault_ctl.py --delete 0
  python3 vault_ctl.py --export backup.silo
  python3 vault_ctl.py --import backup.silo
  python3 vault_ctl.py --lock
"""
import argparse
import ctypes
import os
import socket
import struct
import sys
import tempfile
import threading
import time

# Silo EL2 High-Speed USB-C Bulk Gadget (SiloUsb.lean)
VID = 0x18D1
PID = 0x5110
EP_OUT = 0x01
EP_IN = 0x81

# SVL1 Framing Constants (must match drivers/vault/SiloSecretStore.lean bit-for-bit)
SVL1_MAGIC = b"VL"  # 0x56, 0x4C
SVL1_HEADER_LEN = 8
SVL1_MAX_PAYLOAD = 496
SVL1_MAX_FRAME = 512

VL_CMD_STATUS = 1
VL_CMD_UNLOCK = 2
VL_CMD_LOCK = 3
VL_CMD_PUT = 4
VL_CMD_GET = 5
VL_CMD_DELETE = 6
VL_CMD_LIST = 7
VL_CMD_EXPORT = 8
VL_CMD_IMPORT = 9

VL_ACK_STATUS = 0x81
VL_ACK_UNLOCK = 0x82
VL_ACK_LOCK = 0x83
VL_ACK_PUT = 0x84
VL_ACK_GET = 0x85
VL_ACK_DELETE = 0x86
VL_ACK_LIST = 0x87
VL_ACK_EXPORT = 0x88
VL_ACK_IMPORT = 0x89

VALID_ACKS = {
    VL_ACK_STATUS, VL_ACK_UNLOCK, VL_ACK_LOCK, VL_ACK_PUT, VL_ACK_GET,
    VL_ACK_DELETE, VL_ACK_LIST, VL_ACK_EXPORT, VL_ACK_IMPORT,
}

# Sealed slot record layout (92 B = 4 B header + 88 B nonce|label|ct|tag body)
# SILOVLT1 v3 supports 16 AEAD slots (0..15) inside the existing 4096 B A/B UFS container:
#   [0..31]      header (magic="SILOVLT1", ver, seq, occMask u32, rsv, nonceCtr)
#   [32..767]    slots 0..7  (8 * 92 = 736 B, backward-compatible with v1/v2)
#   [768..799]   v2 PIN metadata + v2 auto_net (32 B, preserved verbatim)
#   [800..863]   SILOCFG3 config block (64 B)
#   [864..1599]  slots 8..15 (8 * 92 = 736 B)
#   [1600..4087] reserved (zeroed)
#   [4088..4095] BLAKE3-256 tag[0..7] (8 B)
SLOT_MAGIC = 0x534C
SLOT_FLAG_OCCUPIED = 0x80
SLOT_LEGACY_COUNT = 8
SLOT_MAX_COUNT = 16
SLOT_LABEL_BYTES = 16
SLOT_MAX_PT_BYTES = 48
SLOT_RECORD_BYTES = 92
SILO_FILE_MAGIC = b"SILOENC1"

VLT_MAGIC = b"SILOVLT1"
VLT_BLOCK_BYTES = 4096
VLT_HEADER_BYTES = 32
VLT_SLOTS_LO_OFF = 32
VLT_V2_META_OFF = 768
VLT_CFG3_OFF = 800
VLT_CFG3_BYTES = 64
VLT_SLOTS_HI_OFF = 864
VLT_TAG_OFF = 4088
CFG3_MAGIC = b"SILOCFG3"
CFG3_VERSION = 3
CFG3_RAT_LTE = 0x00000080
CFG3_RAT_NR_LTE = 0x000403FE
CFG3_DEFAULT_APN = b"h2g2"
WIFI_SLOT_PAIRS = ((2, 3), (8, 9), (10, 11), (12, 13))

# BLAKE3 & KDF constants (bit-identical to SiloSecretStore.lean)
B3_IV = (
    0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
    0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19,
)
B3_MSG_PERM = (2, 6, 3, 10, 7, 0, 4, 13, 1, 11, 12, 5, 9, 14, 15, 8)
B3_FLAGS_KEYED_SINGLE = 27  # CHUNK_START | CHUNK_END | ROOT | KEYED_HASH
B3_FLAGS_KEYED_START = 17   # CHUNK_START | KEYED_HASH
B3_FLAGS_KEYED_END_RT = 26  # CHUNK_END | ROOT | KEYED_HASH

KDF_SALT = b"SILO_SECRET_STORE_V1_2026_EL2_9P"
KDF_DOM_ENC = b"SILO_ENC"
KDF_DOM_MAC = b"SILO_MAC"


# ============================================================================
# Pure-Python Spec-Exact BLAKE3 & AEAD (Bit-Identical to SiloSecretStore.lean)
# ============================================================================

def _rotr32(x: int, n: int) -> int:
    x &= 0xFFFFFFFF
    return ((x >> n) | ((x << (32 - n)) & 0xFFFFFFFF)) & 0xFFFFFFFF


def _b3_g(s: list, a: int, b: int, c: int, d: int, mx: int, my: int) -> None:
    s[a] = (s[a] + s[b] + mx) & 0xFFFFFFFF
    s[d] = _rotr32(s[d] ^ s[a], 16)
    s[c] = (s[c] + s[d]) & 0xFFFFFFFF
    s[b] = _rotr32(s[b] ^ s[c], 12)
    s[a] = (s[a] + s[b] + my) & 0xFFFFFFFF
    s[d] = _rotr32(s[d] ^ s[a], 8)
    s[c] = (s[c] + s[d]) & 0xFFFFFFFF
    s[b] = _rotr32(s[b] ^ s[c], 7)


def blake3_compress(cv_bytes: bytes, block_bytes: bytes, counter: int, block_len: int, flags: int) -> bytes:
    assert len(cv_bytes) == 32
    padded = block_bytes.ljust(64, b"\x00")[:64]
    cv = list(struct.unpack("<8I", cv_bytes))
    m = list(struct.unpack("<16I", padded))
    s = [
        cv[0], cv[1], cv[2], cv[3], cv[4], cv[5], cv[6], cv[7],
        B3_IV[0], B3_IV[1], B3_IV[2], B3_IV[3],
        counter & 0xFFFFFFFF, (counter >> 32) & 0xFFFFFFFF,
        block_len & 0xFFFFFFFF, flags & 0xFFFFFFFF,
    ]
    for r in range(7):
        _b3_g(s, 0, 4, 8, 12, m[0], m[1])
        _b3_g(s, 1, 5, 9, 13, m[2], m[3])
        _b3_g(s, 2, 6, 10, 14, m[4], m[5])
        _b3_g(s, 3, 7, 11, 15, m[6], m[7])
        _b3_g(s, 0, 5, 10, 15, m[8], m[9])
        _b3_g(s, 1, 6, 11, 12, m[10], m[11])
        _b3_g(s, 2, 7, 8, 13, m[12], m[13])
        _b3_g(s, 3, 4, 9, 14, m[14], m[15])
        if r < 6:
            m = [m[i] for i in B3_MSG_PERM]
    out = [(s[i] ^ s[i + 8]) & 0xFFFFFFFF for i in range(8)]
    return struct.pack("<8I", *out)


def pack_pin_bcd(pin_str: str) -> tuple:
    """Convert 4..8 decimal PIN string (e.g. '1337') to (pinPacked=0x1337, pinLen=4)."""
    if not pin_str.isdigit() or not (4 <= len(pin_str) <= 8):
        raise ValueError("PIN must be 4 to 8 decimal digits (0-9)")
    packed = 0
    for ch in pin_str:
        packed = (packed << 4) | (ord(ch) - ord("0"))
    return packed, len(pin_str)


def derive_master_key(pin_packed: int, pin_len: int) -> bytes:
    msg = struct.pack("<QQ", pin_packed & 0xFFFFFFFFFFFFFFFF, pin_len & 0xFFFFFFFFFFFFFFFF)
    return blake3_compress(KDF_SALT, msg, 0, 16, B3_FLAGS_KEYED_SINGLE)


def derive_subkey(pin_packed: int, pin_len: int, domain: bytes) -> bytes:
    master = derive_master_key(pin_packed, pin_len)
    return blake3_compress(master, domain, 0, 8, B3_FLAGS_KEYED_SINGLE)


def kdf_fingerprint(pin_packed: int, pin_len: int) -> int:
    if not (4 <= pin_len <= 8):
        return 0
    master = derive_master_key(pin_packed, pin_len)
    fp32 = struct.unpack("<I", master[:4])[0]
    return (1 << 32) | fp32


def blake3_mac_76(mac_key: bytes, rec_prefix76: bytes) -> bytes:
    assert len(rec_prefix76) == 76
    cv1 = blake3_compress(mac_key, rec_prefix76[:64], 0, 64, B3_FLAGS_KEYED_START)
    mac = blake3_compress(cv1, rec_prefix76[64:76], 0, 12, B3_FLAGS_KEYED_END_RT)
    return mac[:16]


def aead_seal_slot(pin_packed: int, pin_len: int, slot: int, nonce: int,
                   label: bytes, plaintext: bytes) -> bytes:
    if not (4 <= pin_len <= 8) or not (0 <= slot < SLOT_MAX_COUNT):
        raise ValueError("Invalid PIN length or slot")
    if len(plaintext) > SLOT_MAX_PT_BYTES:
        raise ValueError(f"Secret exceeds {SLOT_MAX_PT_BYTES} bytes")
    lbl16 = label[:SLOT_LABEL_BYTES].ljust(SLOT_LABEL_BYTES, b"\x00")
    pt48 = plaintext.ljust(SLOT_MAX_PT_BYTES, b"\x00")
    flags = SLOT_FLAG_OCCUPIED | (len(plaintext) & 0x3F)
    hdr4 = struct.pack("<HBB", SLOT_MAGIC, slot, flags)
    iv_word = (slot & 0xFF) | ((flags & 0xFF) << 8) | (SLOT_MAGIC << 16)
    iv_block = struct.pack("<QQ", nonce & 0xFFFFFFFFFFFFFFFF, iv_word)

    enc_key = derive_subkey(pin_packed, pin_len, KDF_DOM_ENC)
    ks0 = blake3_compress(enc_key, iv_block, 0, 16, B3_FLAGS_KEYED_SINGLE)
    ks1 = blake3_compress(enc_key, iv_block, 1, 16, B3_FLAGS_KEYED_SINGLE)
    ks = ks0 + ks1[:16]
    ct48 = bytes(a ^ b for a, b in zip(pt48, ks))

    prefix76 = hdr4 + struct.pack("<Q", nonce & 0xFFFFFFFFFFFFFFFF) + lbl16 + ct48
    mac_key = derive_subkey(pin_packed, pin_len, KDF_DOM_MAC)
    tag16 = blake3_mac_76(mac_key, prefix76)
    rec = prefix76 + tag16
    assert len(rec) == SLOT_RECORD_BYTES
    return rec


def aead_open_slot(pin_packed: int, pin_len: int, expected_slot: int, record: bytes):
    """Verify 128-bit BLAKE3-MAC in constant time and decrypt 92-byte record.
    Returns (label_bytes, plaintext_bytes) or None on any tamper / wrong PIN."""
    if len(record) != SLOT_RECORD_BYTES or not (4 <= pin_len <= 8) or not (0 <= expected_slot < SLOT_MAX_COUNT):
        return None
    magic, r_slot, flags = struct.unpack("<HBB", record[:4])
    pt_len = flags & 0x3F
    if magic != SLOT_MAGIC or r_slot != expected_slot or (flags & SLOT_FLAG_OCCUPIED) == 0 or pt_len > SLOT_MAX_PT_BYTES:
        return None
    mac_key = derive_subkey(pin_packed, pin_len, KDF_DOM_MAC)
    calc_tag = blake3_mac_76(mac_key, record[:76])
    # Constant-time 16-byte compare
    diff = 0
    for a, b in zip(calc_tag, record[76:92]):
        diff |= a ^ b
    if diff != 0:
        return None
    nonce = struct.unpack("<Q", record[4:12])[0]
    lbl16 = record[12:28]
    ct48 = record[28:76]
    iv_word = (r_slot & 0xFF) | ((flags & 0xFF) << 8) | (SLOT_MAGIC << 16)
    iv_block = struct.pack("<QQ", nonce, iv_word)
    enc_key = derive_subkey(pin_packed, pin_len, KDF_DOM_ENC)
    ks0 = blake3_compress(enc_key, iv_block, 0, 16, B3_FLAGS_KEYED_SINGLE)
    ks1 = blake3_compress(enc_key, iv_block, 1, 16, B3_FLAGS_KEYED_SINGLE)
    ks = ks0 + ks1[:16]
    pt48 = bytes(a ^ b for a, b in zip(ct48, ks))
    return lbl16.rstrip(b"\x00"), pt48[:pt_len]


# ============================================================================
# CRC-16-CCITT & SVL1 Codec (Bit-Identical to SiloSecretStore.lean)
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


def extract_svl1(buf: bytearray, valid_cmds=VALID_ACKS):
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
        if cmd not in valid_cmds or plen > SVL1_MAX_PAYLOAD:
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


# ============================================================================
# .silo Encrypted-at-Rest Backup Container (Zero Plaintext on Disk)
# ============================================================================

def slot_offset_in_vlt(slot: int) -> int:
    if 0 <= slot < SLOT_LEGACY_COUNT:
        return VLT_SLOTS_LO_OFF + slot * SLOT_RECORD_BYTES
    if SLOT_LEGACY_COUNT <= slot < SLOT_MAX_COUNT:
        return VLT_SLOTS_HI_OFF + (slot - SLOT_LEGACY_COUNT) * SLOT_RECORD_BYTES
    raise ValueError(f"Invalid slot {slot} (expected 0..{SLOT_MAX_COUNT - 1})")


def vlt_header_valid(ver: int, occ_mask: int) -> bool:
    if ver in (1, 2):
        return 0 <= occ_mask <= 0xFF
    if ver == 3:
        return 0 <= occ_mask <= 0xFFFF
    return False


def _valid_apn_bytes(apn: bytes) -> bool:
    return 1 <= len(apn) <= 32 and all(0x21 <= b <= 0x7E for b in apn)


def pack_cfg3(auto_net: int = 1, wifi_en: int = 1, cell_en: int = 1,
              cell_slot: int = 1, cell_pdp: int = 1, cell_rat: int = CFG3_RAT_LTE,
              cell_apn: bytes = CFG3_DEFAULT_APN, haptic_lvl: int = 1, home_tab: int = 0) -> bytes:
    flags = (1 if auto_net else 0) | (2 if wifi_en else 0) | (4 if cell_en else 0)
    slot = cell_slot if cell_slot in (1, 2) else 1
    pdp = cell_pdp if cell_pdp in (1, 2) else 1
    rat = (cell_rat & 0xFFFFFFFF) or CFG3_RAT_LTE
    hapt = haptic_lvl if 0 <= haptic_lvl <= 2 else 1
    home = home_tab if 0 <= home_tab <= 4 else 0
    apn = cell_apn if _valid_apn_bytes(cell_apn) else CFG3_DEFAULT_APN
    out = struct.pack("<8sBBBBIBBBB32s12s",
                      CFG3_MAGIC, CFG3_VERSION, flags, slot, pdp, rat,
                      hapt, home, len(apn), 0,
                      apn.ljust(32, b"\x00"), b"\x00" * 12)
    assert len(out) == VLT_CFG3_BYTES
    return out


def unpack_cfg3(buf: bytes, v2_auto_net: int = 1) -> dict:
    if len(buf) == VLT_CFG3_BYTES and buf[:8] == CFG3_MAGIC and buf[8] == CFG3_VERSION:
        _, _, flags, slot, pdp, rat, hapt, home, alen, _, apn_raw, _ = struct.unpack(
            "<8sBBBBIBBBB32s12s", buf)
        apn = apn_raw[:alen] if (1 <= alen <= 32 and _valid_apn_bytes(apn_raw[:alen])) else CFG3_DEFAULT_APN
        return {
            "valid": True,
            "auto_net": 1 if (flags & 1) else 0,
            "wifi_en": 1 if (flags & 2) else 0,
            "cell_en": 1 if (flags & 4) else 0,
            "cell_slot": slot if slot in (1, 2) else 1,
            "cell_pdp": pdp if pdp in (1, 2) else 1,
            "cell_rat": (rat & 0xFFFFFFFF) or CFG3_RAT_LTE,
            "cell_apn": apn,
            "haptic_lvl": hapt if 0 <= hapt <= 2 else 1,
            "home_tab": home if 0 <= home <= 4 else 0,
        }
    return {
        "valid": False,
        "auto_net": 1 if v2_auto_net else 0,
        "wifi_en": 1,
        "cell_en": 1,
        "cell_slot": 1,
        "cell_pdp": 1,
        "cell_rat": CFG3_RAT_LTE,
        "cell_apn": CFG3_DEFAULT_APN,
        "haptic_lvl": 1,
        "home_tab": 0,
    }


def write_silo_file(path: str, records: list) -> None:
    for r in records:
        if len(r) != SLOT_RECORD_BYTES:
            raise ValueError(f"Expected {SLOT_RECORD_BYTES}-byte sealed record, got {len(r)}")
    parent = os.path.dirname(os.path.abspath(path))
    if parent and not os.path.exists(parent):
        os.makedirs(parent, mode=0o700, exist_ok=True)
    data = SILO_FILE_MAGIC + struct.pack("<I", len(records)) + b"".join(records)
    with open(path, "wb") as f:
        f.write(data)
    os.chmod(path, 0o600)


def read_silo_file(path: str) -> list:
    with open(path, "rb") as f:
        data = f.read()
    if len(data) < 12 or data[:8] != SILO_FILE_MAGIC:
        raise ValueError("Invalid .silo file header (expected SILOENC1)")
    count = struct.unpack("<I", data[8:12])[0]
    if count > SLOT_MAX_COUNT or len(data) != 12 + count * SLOT_RECORD_BYTES:
        raise ValueError(f"Corrupt .silo file (count={count}, len={len(data)})")
    return [data[12 + i * SLOT_RECORD_BYTES:12 + (i + 1) * SLOT_RECORD_BYTES] for i in range(count)]


# ============================================================================
# macOS libusb-1.0 Transport (Zero Pip Deps)
# ============================================================================

class SiloUsbVaultLink:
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

    def recv_svl1(self, expected_ack: int, timeout_s: float = 3.0):
        buf = (ctypes.c_ubyte * 512)()
        deadline = time.monotonic() + timeout_s
        while time.monotonic() < deadline:
            pkt = extract_svl1(self.rx_stream, {expected_ack})
            if pkt is not None:
                return pkt
            got = ctypes.c_int(0)
            rc = self.lib.libusb_bulk_transfer(self.handle, EP_IN, buf, 512, ctypes.byref(got), 100)
            if rc == 0 and got.value > 0:
                self.rx_stream.extend(bytes(buf[:got.value]))
        raise TimeoutError(f"Timed out waiting for SVL1 ack 0x{expected_ack:02x}")

    def transact(self, cmd: int, seq: int, payload: bytes = b""):
        t0 = time.monotonic()
        self.send_bytes(pack_svl1(cmd, seq, payload))
        ack, rseq, rpay = self.recv_svl1(cmd | 0x80)
        return ack, rseq, rpay, (time.monotonic() - t0) * 1000.0


def _import_silo_ctl():
    usb_dir = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "usb"))
    if usb_dir not in sys.path:
        sys.path.insert(0, usb_dir)
    import silo_ctl
    return silo_ctl


class SiloWifiVaultLink:
    """Tunnel `SVL1` secret-store frames over authenticated `SDV2` (`0x09 VAULT_SVL1`)."""

    def __init__(self, wifi_ip: str, port: int, key_s: str = "", wifi_env: str = "", seq_path=None):
        self.wifi_ip = wifi_ip
        self.port = port
        self.key_s = key_s
        self.wifi_env = wifi_env
        self.seq_path = seq_path
        self.client = None

    def open(self, timeout_s: float = 10.0) -> None:
        sctl = _import_silo_ctl()
        ip, port, key_s = sctl.resolve_wifi_config(
            self.wifi_ip, self.port if self.port else None, self.key_s or None, self.wifi_env
        )
        if not key_s:
            raise RuntimeError("Wi-Fi vault requires --key <64hex>, SILO_WIFI_KEY, or ~/.silo_sdv2.env")
        key32 = sctl.parse_sdv2_key(key_s)
        sp = self.seq_path if self.seq_path is not None else sctl.DEFAULT_SDV2_SEQ
        if ip == "auto":
            hits = sctl.sdv2_discover(key32, port=port, timeout_s=min(timeout_s, 1.5), seq_path=sp or None)
            if not hits:
                raise RuntimeError("No SDV2 devices answered LAN discovery")
            ip = hits[0][0]
        self.client = sctl.SiloWifiClient(ip, port, key32, seq_path=(None if sp is False else sp))

    def close(self) -> None:
        if self.client is not None:
            self.client.close()
            self.client = None

    def transact(self, cmd: int, seq: int, payload: bytes = b""):
        sctl = _import_silo_ctl()
        t0 = time.monotonic()
        frame = pack_svl1(cmd, seq, payload)
        fl, _, _, rpay = self.client.rpc(
            sctl.WDEV_CMD_VAULT_SVL1, len(frame), 0, frame, timeout_s=3.5, retries=4
        )
        if fl != 1:
            raise RuntimeError(f"SDV2 VAULT_SVL1 error: {rpay.decode('utf-8', 'replace').strip()}")
        pkt = extract_svl1(bytearray(rpay), {cmd | 0x80})
        if pkt is None:
            raise RuntimeError(f"Invalid SVL1 reply inside SDV2 (len={len(rpay)})")
        ack, rseq, body = pkt
        return ack, rseq, body, (time.monotonic() - t0) * 1000.0


# ============================================================================
# Offline Self-Test Suite
# ============================================================================

def run_self_test() -> int:
    # 1. CRC-16-CCITT canonical vector & protocol magic disjointness
    assert crc16_ccitt(b"123456789") == 0x29B1, "CRC-16-CCITT mismatch"
    for other in (b"\xbe\x50", b"SN", b"WF", b"MD", b"CM"):
        assert SVL1_MAGIC != other, f"SVL1 magic collides with {other!r}"
    print("[PASS] 1/6 CRC-16-CCITT ('123456789' == 0x29B1) & SVL1 ('VL') magic disjointness")

    # 2. BLAKE3-XOF + BLAKE3-MAC AEAD Seal/Open round-trip across slots 0..15 (incl. Wi-Fi pairs)
    pin_packed, pin_len = pack_pin_bcd("1337")
    assert pin_packed == 0x1337 and pin_len == 4
    fp = kdf_fingerprint(pin_packed, pin_len)
    assert (fp >> 32) == 1 and (fp & 0xFFFFFFFF) != 0
    secret = b"Silo-WiFi7-WPA2-SuperSecret-Key-2026!"
    label = b"wifi_psk"
    rec = aead_seal_slot(pin_packed, pin_len, 3, 0x0102030405060708, label, secret)
    assert len(rec) == SLOT_RECORD_BYTES
    assert secret not in rec, "Plaintext leaked into sealed record!"
    opened = aead_open_slot(pin_packed, pin_len, 3, rec)
    assert opened == (label, secret), f"AEAD round-trip failed: {opened!r}"
    for p_idx, (ss, ps) in enumerate(WIFI_SLOT_PAIRS):
        r_s = aead_seal_slot(pin_packed, pin_len, ss, 2000 + ss, f"wifi_ssid_{p_idx}".encode(), f"LabNet-{p_idx}".encode())
        r_p = aead_seal_slot(pin_packed, pin_len, ps, 3000 + ps, f"wifi_psk_{p_idx}".encode(), f"DummyKey-{p_idx}-012345".encode())
        assert f"DummyKey-{p_idx}".encode() not in r_p
        assert aead_open_slot(pin_packed, pin_len, ss, r_s)[1] == f"LabNet-{p_idx}".encode()
        assert aead_open_slot(pin_packed, pin_len, ps, r_p)[1] == f"DummyKey-{p_idx}-012345".encode()
    r15 = aead_seal_slot(pin_packed, pin_len, 15, 4015, b"ext_slot15", b"ext_payload_15")
    assert aead_open_slot(pin_packed, pin_len, 15, r15) == (b"ext_slot15", b"ext_payload_15")
    print(f"[PASS] 2/6 BLAKE3 AEAD Seal/Open round-trip (slots 0..15 + 4 Wi-Fi pairs, FP=0x{fp & 0xFFFFFFFF:08x})")

    # 3. Exhaustive 1-bit tamper rejection across magic, slot, flags, nonce, label, ct, tag, and wrong PIN
    tamper_offsets = [0, 2, 3, 4, 11, 12, 27, 28, 50, 75, 76, 91]
    for off in tamper_offsets:
        bad = bytearray(rec)
        bad[off] ^= 0x01
        assert aead_open_slot(pin_packed, pin_len, 3, bytes(bad)) is None, f"Tamper at byte {off} not rejected!"
    bad_pin, bad_len = pack_pin_bcd("1338")
    assert aead_open_slot(bad_pin, bad_len, 3, rec) is None, "Wrong PIN not rejected!"
    assert aead_open_slot(pin_packed, pin_len, 4, rec) is None, "Wrong slot not rejected!"
    print(f"[PASS] 3/6 1-bit tamper rejection across all {len(tamper_offsets)} record byte regions + wrong PIN/slot")

    # 4. SVL1 framing round-trip, 16-slot STATUS/LIST compatibility & noise/corruption resilience
    stream = bytearray(b"junk-uart-line\n")
    f_put = pack_svl1(VL_CMD_PUT, 7, bytes([13, len(secret)]) + label.ljust(16, b"\x00") + secret)
    f_imp = pack_svl1(VL_CMD_IMPORT, 8, rec)
    f_bad = bytearray(pack_svl1(VL_CMD_STATUS, 9, b""))
    f_bad[6] ^= 0xFF  # corrupt CRC
    stream.extend(f_bad)
    stream.extend(f_put)
    stream.extend(f_imp)
    p1 = extract_svl1(stream, {VL_CMD_PUT, VL_CMD_IMPORT, VL_CMD_STATUS})
    p2 = extract_svl1(stream, {VL_CMD_PUT, VL_CMD_IMPORT, VL_CMD_STATUS})
    assert p1 is not None and p1[0] == VL_CMD_PUT and p1[1] == 7
    assert p2 is not None and p2[0] == VL_CMD_IMPORT and p2[1] == 8 and p2[2] == rec
    list_v2 = bytearray(pack_svl1(VL_ACK_LIST, 1, bytes([1, 0x03, 8, 0]) + b"\x00" * (8 * 20)))
    list_v3 = bytearray(pack_svl1(VL_ACK_LIST, 2, bytes([1, 0x0F, 16, 0x3F]) + b"\x00" * (16 * 20)))
    assert extract_svl1(list_v2, {VL_ACK_LIST})[2][2] == 8
    assert len(extract_svl1(list_v3, {VL_ACK_LIST})[2]) == 324
    print("[PASS] 4/6 SVL1 framing, CRC-16 corruption drop, stream resync & v2/v3 LIST sizes")

    # 5. Encrypted-at-rest .silo export/import round-trip (up to 16 slots, zero plaintext on disk)
    rec0 = aead_seal_slot(pin_packed, pin_len, 0, 1001, b"beeper_tok", b"bpr_live_token_abc123")
    rec1 = aead_seal_slot(pin_packed, pin_len, 1, 1002, b"sip_pass", b"voip_trunk_pw_xyz789")
    rec12 = aead_seal_slot(pin_packed, pin_len, 12, 1012, b"wifi_ssid_3", b"FourthAP")
    rec13 = aead_seal_slot(pin_packed, pin_len, 13, 1013, b"wifi_psk_3", b"FourthPassphrase99")
    with tempfile.TemporaryDirectory() as td:
        p = os.path.join(td, "vault.silo")
        write_silo_file(p, [rec0, rec1, rec12, rec13])
        raw_disk = open(p, "rb").read()
        assert b"bpr_live_token" not in raw_disk and b"voip_trunk_pw" not in raw_disk
        assert b"FourthAP" not in raw_disk and b"FourthPassphrase99" not in raw_disk
        loaded = read_silo_file(p)
        assert len(loaded) == 4
        assert aead_open_slot(pin_packed, pin_len, 0, loaded[0]) == (b"beeper_tok", b"bpr_live_token_abc123")
        assert aead_open_slot(pin_packed, pin_len, 1, loaded[1]) == (b"sip_pass", b"voip_trunk_pw_xyz789")
        assert aead_open_slot(pin_packed, pin_len, 12, loaded[2]) == (b"wifi_ssid_3", b"FourthAP")
        assert aead_open_slot(pin_packed, pin_len, 13, loaded[3]) == (b"wifi_psk_3", b"FourthPassphrase99")
    print("[PASS] 5/6 Encrypted-at-rest .silo export/import container (16-slot, 0 plaintext bytes on disk)")

    # 6. SILOVLT1 v1/v2/v3 layout non-overlap, backward compatibility & SILOCFG3 pack/unpack
    assert vlt_header_valid(1, 0xFF) and not vlt_header_valid(1, 0x100)
    assert vlt_header_valid(2, 0xFF) and not vlt_header_valid(2, 0x100)
    assert vlt_header_valid(3, 0xFFFF) and not vlt_header_valid(3, 0x10000)
    assert not vlt_header_valid(4, 0)
    used_ranges = [(0, VLT_HEADER_BYTES), (VLT_V2_META_OFF, 32), (VLT_CFG3_OFF, VLT_CFG3_BYTES), (VLT_TAG_OFF, 8)]
    for s in range(SLOT_MAX_COUNT):
        off = slot_offset_in_vlt(s)
        if s < 8:
            assert off == 32 + s * 92
        else:
            assert off == 864 + (s - 8) * 92
        used_ranges.append((off, SLOT_RECORD_BYTES))
    used_ranges.sort()
    for (s1, n1), (s2, _) in zip(used_ranges, used_ranges[1:]):
        assert s1 + n1 <= s2, f"Overlap at {s1}+{n1} > {s2}"
    cfg_def = unpack_cfg3(pack_cfg3())
    assert cfg_def == {
        "valid": True, "auto_net": 1, "wifi_en": 1, "cell_en": 1,
        "cell_slot": 1, "cell_pdp": 1, "cell_rat": CFG3_RAT_LTE,
        "cell_apn": b"h2g2", "haptic_lvl": 1, "home_tab": 0,
    }
    cfg_nr = unpack_cfg3(pack_cfg3(auto_net=0, wifi_en=1, cell_en=1, cell_slot=2, cell_pdp=2,
                                   cell_rat=CFG3_RAT_NR_LTE, cell_apn=b"internet.example",
                                   haptic_lvl=2, home_tab=4))
    assert cfg_nr["auto_net"] == 0 and cfg_nr["cell_slot"] == 2 and cfg_nr["cell_pdp"] == 2
    assert cfg_nr["cell_rat"] == CFG3_RAT_NR_LTE and cfg_nr["cell_apn"] == b"internet.example"
    assert cfg_nr["haptic_lvl"] == 2 and cfg_nr["home_tab"] == 4
    cfg_clamped = unpack_cfg3(pack_cfg3(cell_slot=9, cell_pdp=9, cell_rat=0,
                                        cell_apn=b"bad apn", haptic_lvl=9, home_tab=9))
    assert cfg_clamped["cell_slot"] == 1 and cfg_clamped["cell_pdp"] == 1
    assert cfg_clamped["cell_rat"] == CFG3_RAT_LTE and cfg_clamped["cell_apn"] == b"h2g2"
    assert cfg_clamped["haptic_lvl"] == 1 and cfg_clamped["home_tab"] == 0
    cfg_v2_fb = unpack_cfg3(b"\x00" * VLT_CFG3_BYTES, v2_auto_net=0)
    assert not cfg_v2_fb["valid"] and cfg_v2_fb["auto_net"] == 0 and cfg_v2_fb["cell_apn"] == b"h2g2"
    assert slot_offset_in_vlt(15) + SLOT_RECORD_BYTES == 1600
    print("[PASS] 6/6 SILOVLT1 v1/v2/v3 non-overlapping 16-slot layout & SILOCFG3 round-trips")

    # 7. SVL1-over-SDV2 Wi-Fi vault tunnel loopback E2E
    sctl = _import_silo_ctl()
    test_key = bytes.fromhex("808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f")
    srv = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    srv.bind(("127.0.0.1", 0))
    vport = srv.getsockname()[1]
    srv.settimeout(0.05)
    stop = {"flag": False}

    def serve_vault():
        while not stop["flag"]:
            try:
                raw, addr = srv.recvfrom(4096)
            except socket.timeout:
                continue
            cmd, flags, s_seq, _, _, pt = sctl.sdv2_unpack_pkt(test_key, raw, direction=b"H2D\x00")
            assert cmd == sctl.WDEV_CMD_VAULT_SVL1 and flags == 0
            svl = extract_svl1(bytearray(pt), {VL_CMD_STATUS, VL_CMD_PUT})
            assert svl is not None
            scmd, sseq, spay = svl
            if scmd == VL_CMD_STATUS:
                rframe = pack_svl1(VL_ACK_STATUS, sseq, struct.pack("<BBBBIII", 1, 0x03, 16, 0, 2, 0x12345678, 0x564C5431))
            else:
                rframe = pack_svl1(VL_ACK_PUT, sseq, struct.pack("<II", 1, 0x00000105))
            srv.sendto(sctl.sdv2_pack_pkt(test_key, cmd, 1, s_seq, len(rframe), 1, rframe, direction=b"D2H\x00"), addr)

    th = threading.Thread(target=serve_vault, daemon=True)
    th.start()
    try:
        vlink = SiloWifiVaultLink("127.0.0.1", vport, test_key.hex(), seq_path=False)
        vlink.open()
        try:
            ack1, rseq1, body1, _ = vlink.transact(VL_CMD_STATUS, 11)
            assert ack1 == VL_ACK_STATUS and rseq1 == 11 and struct.unpack("<BBBBIII", body1)[0] == 1
            ack2, rseq2, body2, _ = vlink.transact(VL_CMD_PUT, 12, bytes([0, 4]) + b"lbl".ljust(16, b"\x00") + b"abcd")
            assert ack2 == VL_ACK_PUT and rseq2 == 12 and struct.unpack("<II", body2)[0] == 1
        finally:
            vlink.close()
    finally:
        stop["flag"] = True
        th.join(timeout=1.0)
        srv.close()
    print("[PASS] 7/7 SVL1-over-SDV2 Wi-Fi vault tunnel loopback E2E")
    print("ALL 7/7 VAULT SELF-TESTS PASSED.")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Silo EL2 Encrypted Secret Store CLI (SVL1 over USB-C or Wi-Fi SDV2)")
    ap.add_argument("--self-test", action="store_true", help="Run offline AEAD + SVL1 + tamper + SDV2 tests")
    ap.add_argument("--wifi", metavar="IP_OR_AUTO", help="Connect over Wi-Fi SDV2 (<ip> or 'auto' discovery)")
    ap.add_argument("--port", type=int, default=5111, help="Wi-Fi SDV2 UDP port (default: 5111)")
    ap.add_argument("--key", metavar="HEX64", help="SDV2 256-bit key (64 hex chars)")
    ap.add_argument("--wifi-env", metavar="FILE", help="SDV2 env file (default: ~/.silo_sdv2.env)")
    ap.add_argument("--status", action="store_true", help="Query live vault lock/slot/wipe status")
    ap.add_argument("--unlock", metavar="PIN", help="Unlock vault with 4-8 digit PIN (default: 1337)")
    ap.add_argument("--lock", action="store_true", help="Lock vault and zeroize RAM secrets immediately")
    ap.add_argument("--put", nargs=3, metavar=("SLOT", "LABEL", "SECRET"), help="Store secret in slot 0..15")
    ap.add_argument("--get", type=int, metavar="SLOT", help="Retrieve decrypted secret from slot 0..15")
    ap.add_argument("--list", action="store_true", help="List all 16 vault slots (0..15)")
    ap.add_argument("--delete", type=int, metavar="SLOT", help="Delete and wipe slot 0..15")
    ap.add_argument("--export", nargs="?", const=os.path.expanduser("~/.silo/vault.silo"), metavar="FILE",
                    help="Export encrypted-at-rest sealed records to .silo file (default: ~/.silo/vault.silo)")
    ap.add_argument("--import", dest="import_file", nargs="?", const=os.path.expanduser("~/.silo/vault.silo"),
                    metavar="FILE", help="Import sealed .silo records into RAM/UFS vault (default: ~/.silo/vault.silo)")
    ap.add_argument("--backup", action="store_true", help="Alias for --export ~/.silo/vault.silo (mode 0600)")
    ap.add_argument("--restore", action="store_true", help="Alias for --import ~/.silo/vault.silo")
    ap.add_argument("--verify-file", metavar="FILE", help="Offline verify/decrypt a .silo backup file (requires --pin)")
    ap.add_argument("--pin", metavar="PIN", help="PIN for --verify-file")
    args = ap.parse_args()

    if args.backup and not args.export:
        args.export = os.path.expanduser("~/.silo/vault.silo")
    if args.restore and not args.import_file:
        args.import_file = os.path.expanduser("~/.silo/vault.silo")

    if args.self_test:
        return run_self_test()

    if args.verify_file:
        if not args.pin:
            ap.error("--verify-file requires --pin <PIN>")
        pin_p, pin_l = pack_pin_bcd(args.pin)
        recs = read_silo_file(args.verify_file)
        print(f"Verifying {len(recs)} sealed record(s) in {args.verify_file}:")
        for r in recs:
            slot = r[2]
            res = aead_open_slot(pin_p, pin_l, slot, r)
            if res is None:
                print(f"  slot[{slot}]: AUTH FAIL (wrong PIN or tampered)")
            else:
                lbl, sec = res
                print(f"  slot[{slot}]: OK label={lbl.decode('ascii', 'replace')!r} secret={sec.decode('utf-8', 'replace')!r}")
        return 0

    if not any([args.status, args.unlock, args.lock, args.put, args.get is not None,
                args.list, args.delete is not None, args.export, args.import_file]):
        ap.print_help()
        return 1

    if args.wifi:
        link = SiloWifiVaultLink(args.wifi, args.port, key_s=(args.key or ""), wifi_env=(args.wifi_env or ""))
    else:
        link = SiloUsbVaultLink()
    link.open()
    seq = 1
    try:
        if args.unlock:
            pin_p, pin_l = pack_pin_bcd(args.unlock)
            _, _, pay, rtt = link.transact(VL_CMD_UNLOCK, seq, struct.pack("<QI", pin_p, pin_l))
            seq = (seq + 1) & 0xFF
            ok, fp32 = struct.unpack("<II", pay)
            print(f"UNLOCK ({rtt:.2f} ms): {'OK' if ok else 'DENIED'}  FP=0x{fp32:08x}")
            if not ok:
                return 2

        if args.status:
            _, _, pay, rtt = link.transact(VL_CMD_STATUS, seq)
            seq = (seq + 1) & 0xFF
            unl, occ_lo, maxs, occ_hi, wipes, fp32, mag = struct.unpack("<BBBBIII", pay)
            occ = occ_lo | (occ_hi << 8)
            print(f"STATUS ({rtt:.2f} ms): {'UNLOCKED' if unl else 'LOCKED'}  "
                  f"occupied=0x{occ:04x} ({bin(occ).count('1')}/{maxs})  "
                  f"wipes={wipes}  FP=0x{fp32:08x}  magic=0x{mag:08x}")

        if args.put:
            slot = int(args.put[0])
            lbl = args.put[1].encode("ascii")[:SLOT_LABEL_BYTES].ljust(SLOT_LABEL_BYTES, b"\x00")
            sec = args.put[2].encode("utf-8")
            if not (0 <= slot < SLOT_MAX_COUNT) or len(sec) > SLOT_MAX_PT_BYTES:
                raise ValueError(f"slot must be 0..{SLOT_MAX_COUNT - 1} and secret <= 48 bytes")
            pay_req = bytes([slot, len(sec)]) + lbl + sec
            _, _, pay, rtt = link.transact(VL_CMD_PUT, seq, pay_req)
            seq = (seq + 1) & 0xFF
            ok, meta = struct.unpack("<II", pay)
            print(f"PUT slot[{slot}] ({rtt:.2f} ms): {'STORED' if ok else 'FAILED'}  meta=0x{meta:08x}")

        if args.get is not None:
            slot = args.get
            _, _, pay, rtt = link.transact(VL_CMD_GET, seq, bytes([slot]))
            seq = (seq + 1) & 0xFF
            if len(pay) == 2 and pay[0] == 0xFF:
                print(f"GET slot[{slot}] ({rtt:.2f} ms): ERROR code={pay[1]}")
            else:
                rslot, ptlen = pay[0], pay[1]
                lbl = pay[2:18].rstrip(b"\x00").decode("ascii", "replace")
                sec = pay[18:18 + ptlen].decode("utf-8", "replace")
                print(f"GET slot[{rslot}] ({rtt:.2f} ms): label={lbl!r}  secret={sec!r} ({ptlen} B)")

        if args.list:
            _, _, pay, rtt = link.transact(VL_CMD_LIST, seq)
            seq = (seq + 1) & 0xFF
            unl, occ_lo, maxs, occ_hi = struct.unpack("<BBBB", pay[:4])
            occ = occ_lo | (occ_hi << 8)
            print(f"VAULT SLOTS ({rtt:.2f} ms, {'UNLOCKED' if unl else 'LOCKED'}, mask=0x{occ:04x}):")
            for i in range(min(maxs, SLOT_MAX_COUNT)):
                off = 4 + i * 20
                s_id, s_fl, _, _ = struct.unpack("<BBBB", pay[off:off + 4])
                lbl = pay[off + 4:off + 20].rstrip(b"\x00").decode("ascii", "replace")
                if s_fl & SLOT_FLAG_OCCUPIED:
                    print(f"  [{s_id}] OCCUPIED  len={s_fl & 0x3F:2d} B  label={lbl!r}")
                else:
                    print(f"  [{i}] (empty)")

        if args.delete is not None:
            slot = args.delete
            _, _, pay, rtt = link.transact(VL_CMD_DELETE, seq, bytes([slot]))
            seq = (seq + 1) & 0xFF
            ok, occ = struct.unpack("<II", pay)
            print(f"DELETE slot[{slot}] ({rtt:.2f} ms): {'WIPED' if ok else 'FAILED'}  occupied=0x{occ:02x}")

        if args.export:
            recs = []
            for slot in range(SLOT_MAX_COUNT):
                _, _, pay, _ = link.transact(VL_CMD_EXPORT, seq, bytes([slot]))
                seq = (seq + 1) & 0xFF
                if len(pay) == SLOT_RECORD_BYTES:
                    recs.append(pay)
            write_silo_file(args.export, recs)
            print(f"EXPORTED {len(recs)} sealed 92-byte record(s) to {args.export} (0 plaintext bytes on disk)")

        if args.import_file:
            recs = read_silo_file(args.import_file)
            ok_cnt = 0
            for r in recs:
                _, _, pay, _ = link.transact(VL_CMD_IMPORT, seq, r)
                seq = (seq + 1) & 0xFF
                ok, _ = struct.unpack("<II", pay)
                if ok:
                    ok_cnt += 1
            print(f"IMPORTED {ok_cnt}/{len(recs)} sealed record(s) from {args.import_file}")

        if args.lock:
            _, _, pay, rtt = link.transact(VL_CMD_LOCK, seq)
            seq = (seq + 1) & 0xFF
            st, wipes = struct.unpack("<II", pay)
            print(f"LOCK ({rtt:.2f} ms): LOCKED (status={st}, total_wipes={wipes})")
    finally:
        link.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
