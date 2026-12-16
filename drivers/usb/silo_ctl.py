#!/usr/bin/env python3
"""Hands-free Silo EL2 USB-C & Wi-Fi SDV2 controller (macOS libusb / UDP SDV2 AEAD, zero pip deps).

Wi-Fi SDV2 mode (`--wifi auto|<ip>` with `--key <64hex>` / `--wifi-env` / `SILO_WIFI_KEY` / `~/.silo_sdv2.env`):
  pair-save --key <64hex> [--ip <ip>] [--out ~/.silo_sdv2.env]  Save 256-bit SDV2 key (0600).
  discover                Broadcast UDP/5111 `0x00 DISCOVER` over LAN & show authenticated nodes.
  ping                    Authenticated UDP/5111 health check (board/slot/kexec/paired/fb hash).
  log                     Stream full EL2 boot/console log (`0x02 LOG_READ`).
  faults [--log F]        Dump Crash Guard fault registry (`0x03 FAULTS`).
  tap-el1 <x> <y>         Inject touch tap (`0x04 TAP_EL1`).
  scroll-el1 <dy>         Inject vertical scroll (`0x05 SCROLL_EL1`).
  type-el1 <text> [--enter]  Inject UTF-8/ASCII text (`0x06 TYPE_EL1`).
  send <chars>            Execute EL2 console char(s) over Wi-Fi (`0x07 EXEC_CMD`, 4 KiB readback).
  reboot | reboot-fb | poweroff   Verified PSCI/fastboot power actions (`0x07`).
  screenshot [out.png] [--scale 1|2|4]  Capture live OLED framebuffer to lossless PNG (`0x08 FB_CAPTURE`).
  load-el1-fb [path]      SHA-256 verified EL1 FB hot-reload (`0x10..0x12`).
  kexec [Image] [el1_fb.img]  SHA-256 verified RAM kexec keeping Wi-Fi/SDV2 live (`0x13`).
  ota-info                Query A/B slot (`_a`/`_b`), BCB tries/prio/ok, and GPT bounds (`0x14`).
  ota-flash-boot-b [ota-boot.img] [--activate] [--reboot]  SHA-256 verified write to `boot_b` ONLY (`0x15`).
  ota-set-slot <a|b|ok> [--reboot]  Update AOSP BCB slot via `SiloOta.lean` (`0x16`).
  boot-graphene           Switch active BCB slot back to GrapheneOS `_a` and reboot (`0x16`).
  --self-test             RFC 8439 ChaCha20-Poly1305 KAT, replay window, PNG, mock SDV2 E2E, SILOEL1F.

USB-C mode (without `--wifi`):
  log, send, gpt, faults, fault-test, dialer, cell-up, reboot-fb, load-el1-fb, tap-el1, scroll-el1, deploy.
"""
import ctypes, hashlib, hmac, ipaddress, json, os, socket, struct, subprocess, sys, threading, time, zlib

EL1_FB_MAGIC = 0x46314C454F4C4953
EL1_FB_HDR_SIZE = 64
EL1_FB_MAX_LEN = 0x00200000
ROOT_DIR = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
DEFAULT_EL1_FB_IMG = os.path.join(ROOT_DIR, "build", "pixel_el1_fb.img")
DEFAULT_KERNEL_IMG = os.path.join(ROOT_DIR, "build", "silo-pixel.Image")
DEFAULT_OTA_IMG = os.path.join(ROOT_DIR, "build", "silo-pixel-ota-boot.img")
DEFAULT_SDV2_ENV = os.path.expanduser("~/.silo_sdv2.env")
DEFAULT_SDV2_SEQ = os.path.expanduser("~/.silo_sdv2.seq")
EXPECTED_PARITY_STR = "fb=0xc3acec6511402486 owner=0xac49e30eed757a05 nodes=32 glyphs=343 issues=0"

SDV2_MAGIC = 0x32564453  # "SDV2" LE
SDV2_AAD_FMT = "<IBBHQII"  # 24 B AAD
SDV2_TAG_LEN = 16
SDV2_OVERHEAD = 40  # 24 B AAD + 16 B Poly1305 tag
SDV2_DEFAULT_PORT = 5111
SDV2_CHUNK_BYTES = 1024
SILO_KEXEC_KERNEL_MAX = 0x00180000
SILO_OTA_STAGE_MAX = 0x00380000
ARM64_IMAGE_MAGIC = 0x644D5241
ANDROID_BOOT_MAGIC = b"ANDROID!"
WDEV_CMD_DISCOVER = 0x00
WDEV_CMD_PING = 0x01
WDEV_CMD_LOG_READ = 0x02
WDEV_CMD_FAULTS = 0x03
WDEV_CMD_TAP_EL1 = 0x04
WDEV_CMD_SCROLL_EL1 = 0x05
WDEV_CMD_TYPE_EL1 = 0x06
WDEV_CMD_EXEC_CMD = 0x07
WDEV_CMD_FB_CAPTURE = 0x08
WDEV_CMD_VAULT_SVL1 = 0x09
WDEV_CMD_STAGE_BEGIN = 0x10
WDEV_CMD_STAGE_CHUNK = 0x11
WDEV_CMD_COMMIT_EL1 = 0x12
WDEV_CMD_KEXEC = 0x13
WDEV_CMD_OTA_INFO = 0x14
WDEV_CMD_OTA_FLASH_BOOT_B = 0x15
WDEV_CMD_OTA_SET_SLOT = 0x16

VID = 0x18D1
PID = int(os.environ.get("SILO_USB_PID", "0x5110"), 0)
SERIAL = os.environ.get("ANDROID_SERIAL", "").strip()
DEFAULT_IMG = os.path.join(ROOT_DIR, "build", "silo-pixel-boot.img")

_LIBUSB_SINGLETON = None


def _get_libusb():
    global _LIBUSB_SINGLETON
    if _LIBUSB_SINGLETON is not None:
        return _LIBUSB_SINGLETON
    for path in ("/opt/homebrew/lib/libusb-1.0.dylib", "/usr/local/lib/libusb-1.0.dylib",
                 "libusb-1.0.dylib", "libusb-1.0.so.0"):
        if os.path.sep in path and not os.path.exists(path):
            continue
        try:
            l = ctypes.CDLL(path)
            l.libusb_init.argtypes = [ctypes.POINTER(ctypes.c_void_p)]
            l.libusb_exit.argtypes = [ctypes.c_void_p]
            l.libusb_open_device_with_vid_pid.restype = ctypes.c_void_p
            l.libusb_open_device_with_vid_pid.argtypes = [ctypes.c_void_p, ctypes.c_uint16, ctypes.c_uint16]
            l.libusb_claim_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
            l.libusb_release_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
            l.libusb_close.argtypes = [ctypes.c_void_p]
            l.libusb_bulk_transfer.argtypes = [
                ctypes.c_void_p, ctypes.c_ubyte, ctypes.c_void_p, ctypes.c_int,
                ctypes.POINTER(ctypes.c_int), ctypes.c_uint,
            ]
            _LIBUSB_SINGLETON = l
            return l
        except OSError:
            continue
    raise RuntimeError("Could not load libusb-1.0 (install via `brew install libusb`)")


class _LazyLibusb:
    def __getattr__(self, name):
        return getattr(_get_libusb(), name)


lib = _LazyLibusb()


def open_silo(ctx, timeout_s=30.0):
    t0 = time.time()
    while time.time() - t0 < timeout_s:
        h = lib.libusb_open_device_with_vid_pid(ctx, VID, PID)
        if h:
            if lib.libusb_claim_interface(h, 0) == 0:
                return h, time.time() - t0
            lib.libusb_close(h)
        time.sleep(0.25)
    return None, time.time() - t0


def send_cmd(h, ch):
    tx = (ctypes.c_ubyte * 1)(ord(ch))
    sent = ctypes.c_int(0)
    return lib.libusb_bulk_transfer(h, 0x01, tx, 1, ctypes.byref(sent), 1000)


def read_boot_log(h):
    buf = (ctypes.c_ubyte * 512)()
    # Drain stale telemetry
    for _ in range(40):
        got = ctypes.c_int(0)
        if lib.libusb_bulk_transfer(h, 0x81, buf, 512, ctypes.byref(got), 40) != 0:
            break
    if send_cmd(h, "P") != 0:
        raise RuntimeError("Failed to send 'P'")
    chunks = []
    text = ""
    t0 = time.time()
    while time.time() - t0 < 8.0:
        got = ctypes.c_int(0)
        r = lib.libusb_bulk_transfer(h, 0x81, buf, 512, ctypes.byref(got), 200)
        if r == 0 and got.value > 0:
            chunks.append(bytes(buf[:got.value]))
            text = b"".join(chunks).decode("utf-8", "replace")
            if "<EOF>" in text:
                break
        elif chunks and r == -7:
            break
    return text.split("<EOF>")[0]


def send_payload_read_text(h, payload, timeout_s=5.0, idle_stop_s=0.45, initial_wait_s=1.2):
    buf = (ctypes.c_ubyte * 512)()
    for _ in range(32):
        got = ctypes.c_int(0)
        if lib.libusb_bulk_transfer(h, 0x81, buf, 512, ctypes.byref(got), 25) != 0 or got.value == 0:
            break
    tx = (ctypes.c_ubyte * len(payload)).from_buffer_copy(payload)
    sent = ctypes.c_int(0)
    rc = lib.libusb_bulk_transfer(h, 0x01, tx, len(payload), ctypes.byref(sent), 1000)
    if rc != 0 or sent.value != len(payload):
        raise RuntimeError(f"USB send failed rc={rc} sent={sent.value}/{len(payload)}")
    out = bytearray()
    t0 = time.monotonic()
    t_last = None
    while time.monotonic() - t0 < timeout_s:
        got = ctypes.c_int(0)
        r = lib.libusb_bulk_transfer(h, 0x81, buf, 512, ctypes.byref(got), 150)
        if r == 0 and got.value > 0:
            out.extend(bytes(buf[:got.value]))
            t_last = time.monotonic()
        elif t_last is not None and (time.monotonic() - t_last) >= idle_stop_s:
            break
        elif t_last is None and (time.monotonic() - t0) >= initial_wait_s:
            break
    return out.decode("utf-8", "replace")


def parse_trap_lines(text):
    records = []
    for line in text.splitlines():
        if not (line.startswith("[TRAP] ") or line.startswith("[FATAL_TRAP] ")):
            continue
        rec = {"fatal": line.startswith("[FATAL_TRAP] "), "ts": time.time()}
        for tok in line.split()[1:]:
            if "=" in tok:
                k, v = tok.split("=", 1)
                rec[k] = v
        records.append(rec)
    return records


def has_fastboot_device(out):
    if SERIAL:
        return SERIAL in out
    return any("fastboot" in line for line in out.splitlines())


def wait_fastboot(timeout_s=28.0):
    t0 = time.time()
    while time.time() - t0 < timeout_s:
        out = subprocess.check_output(["fastboot", "devices"], text=True).strip()
        if has_fastboot_device(out):
            return time.time() - t0
        time.sleep(0.3)
    return None


def _fnv1a64(data: bytes) -> int:
    h = 14695981039346656037
    mask = 0xFFFFFFFFFFFFFFFF
    for b in data:
        h ^= b
        h = (h * 1099511628211) & mask
    return h


def parse_and_verify_el1_fb(img_bytes: bytes):
    if len(img_bytes) <= EL1_FB_HDR_SIZE:
        raise ValueError(f"SILOEL1F image too short ({len(img_bytes)} B)")
    magic, plen, ehash, _ = struct.unpack_from("<QQQ40s", img_bytes, 0)
    if magic != EL1_FB_MAGIC:
        raise ValueError(f"Bad SILOEL1F magic: 0x{magic:016x}")
    if plen == 0 or plen > EL1_FB_MAX_LEN or (EL1_FB_HDR_SIZE + plen) != len(img_bytes):
        raise ValueError(f"Invalid SILOEL1F payload len={plen} (file={len(img_bytes)})")
    payload = img_bytes[EL1_FB_HDR_SIZE:]
    got = _fnv1a64(payload)
    if got != ehash:
        raise ValueError(f"SILOEL1F fnv1a64 mismatch: got=0x{got:016x} exp=0x{ehash:016x}")
    return plen, ehash


def chunk_el1_fb_stream(img_bytes: bytes, chunk_size: int = 512):
    stream = b"GF" + img_bytes
    return [stream[i:i + chunk_size] for i in range(0, len(stream), chunk_size)]


def pack_tap_el1(x: int, y: int) -> bytes:
    if not (0 <= x <= 65535 and 0 <= y <= 65535):
        raise ValueError(f"tap-el1 coordinates out of range: ({x}, {y})")
    return b"GT" + struct.pack("<HH", x, y)


def pack_scroll_el1(dy: int) -> bytes:
    if not (-32768 <= dy <= 32767):
        raise ValueError(f"scroll-el1 dy out of range: {dy}")
    return b"GS" + struct.pack("<h", dy)


def _rotl32(x: int, n: int) -> int:
    return ((x << n) | (x >> (32 - n))) & 0xFFFFFFFF


def chacha20_block(key: bytes, counter: int, nonce: bytes) -> bytes:
    if len(key) != 32 or len(nonce) != 12:
        raise ValueError("ChaCha20 requires 32-byte key and 12-byte nonce")
    state = [
        0x61707865, 0x3320646E, 0x79622D32, 0x6B206574,
        *struct.unpack("<8I", key),
        counter & 0xFFFFFFFF,
        *struct.unpack("<3I", nonce),
    ]
    w = list(state)

    def qr(a, b, c, d):
        w[a] = (w[a] + w[b]) & 0xFFFFFFFF; w[d] = _rotl32(w[d] ^ w[a], 16)
        w[c] = (w[c] + w[d]) & 0xFFFFFFFF; w[b] = _rotl32(w[b] ^ w[c], 12)
        w[a] = (w[a] + w[b]) & 0xFFFFFFFF; w[d] = _rotl32(w[d] ^ w[a], 8)
        w[c] = (w[c] + w[d]) & 0xFFFFFFFF; w[b] = _rotl32(w[b] ^ w[c], 7)

    for _ in range(10):
        qr(0, 4, 8, 12); qr(1, 5, 9, 13); qr(2, 6, 10, 14); qr(3, 7, 11, 15)
        qr(0, 5, 10, 15); qr(1, 6, 11, 12); qr(2, 7, 8, 13); qr(3, 4, 9, 14)
    return struct.pack("<16I", *(((w[i] + state[i]) & 0xFFFFFFFF) for i in range(16)))


def chacha20_xor(key: bytes, counter: int, nonce: bytes, data: bytes) -> bytes:
    out = bytearray()
    blk_idx = counter
    for off in range(0, len(data), 64):
        ks = chacha20_block(key, blk_idx, nonce)
        chunk = data[off:off + 64]
        out.extend(b ^ k for b, k in zip(chunk, ks))
        blk_idx = (blk_idx + 1) & 0xFFFFFFFF
    return bytes(out)


def poly1305_mac(otk: bytes, msg: bytes) -> bytes:
    if len(otk) != 32:
        raise ValueError("Poly1305 requires 32-byte one-time key")
    r = int.from_bytes(otk[:16], "little") & 0x0FFFFFFC0FFFFFFC0FFFFFFC0FFFFFFF
    s = int.from_bytes(otk[16:32], "little")
    p = (1 << 130) - 5
    acc = 0
    for off in range(0, len(msg), 16):
        blk = msg[off:off + 16]
        n = int.from_bytes(blk + b"\x01", "little")
        acc = ((acc + n) * r) % p
    return ((acc + s) & ((1 << 128) - 1)).to_bytes(16, "little")


def _pad16(data: bytes) -> bytes:
    rem = len(data) % 16
    return b"" if rem == 0 else b"\x00" * (16 - rem)


def aead_chacha20_poly1305_seal(key: bytes, nonce: bytes, aad: bytes, pt: bytes):
    otk = chacha20_block(key, 0, nonce)[:32]
    ct = chacha20_xor(key, 1, nonce, pt)
    mac_in = aad + _pad16(aad) + ct + _pad16(ct) + struct.pack("<QQ", len(aad), len(pt))
    tag = poly1305_mac(otk, mac_in)
    return ct, tag


def aead_chacha20_poly1305_open(key: bytes, nonce: bytes, aad: bytes, ct: bytes, tag: bytes) -> bytes:
    if len(tag) != 16:
        raise ValueError("Bad Poly1305 tag length")
    otk = chacha20_block(key, 0, nonce)[:32]
    mac_in = aad + _pad16(aad) + ct + _pad16(ct) + struct.pack("<QQ", len(aad), len(ct))
    exp = poly1305_mac(otk, mac_in)
    if not hmac.compare_digest(exp, tag):
        raise ValueError("ChaCha20-Poly1305 authentication failed")
    return chacha20_xor(key, 1, nonce, ct)


def parse_sdv2_key(key_s: str) -> bytes:
    s = key_s.strip()
    if s.lower().startswith("0x"):
        s = s[2:]
    if len(s) != 64:
        raise ValueError(f"SDV2 requires 64 hex chars (256-bit key), got len={len(s)}")
    return bytes.fromhex(s)


def sdv2_nonce(direction: bytes, seq: int) -> bytes:
    if len(direction) != 4:
        raise ValueError("Direction tag must be 4 bytes")
    return direction + struct.pack("<Q", seq & 0xFFFFFFFFFFFFFFFF)


def sdv2_pack_pkt(key32: bytes, cmd: int, flags: int, seq: int, arg0: int, arg1: int,
                  payload: bytes = b"", direction: bytes = b"H2D\x00") -> bytes:
    if len(payload) > SDV2_CHUNK_BYTES:
        raise ValueError(f"SDV2 payload too large: {len(payload)}")
    if seq == 0:
        raise ValueError("SDV2 seq must be non-zero")
    aad = struct.pack(SDV2_AAD_FMT, SDV2_MAGIC, cmd & 0xFF, flags & 0xFF, len(payload),
                      seq & 0xFFFFFFFFFFFFFFFF, arg0 & 0xFFFFFFFF, arg1 & 0xFFFFFFFF)
    ct, tag = aead_chacha20_poly1305_seal(key32, sdv2_nonce(direction, seq), aad, payload)
    return aad + tag + ct


def sdv2_unpack_pkt(key32: bytes, pkt: bytes, direction: bytes = b"D2H\x00"):
    if len(pkt) < SDV2_OVERHEAD:
        raise ValueError(f"SDV2 packet too short: {len(pkt)}")
    magic, cmd, flags, pay_len, seq, arg0, arg1 = struct.unpack_from(SDV2_AAD_FMT, pkt, 0)
    if magic != SDV2_MAGIC:
        raise ValueError(f"Bad SDV2 magic: 0x{magic:08x}")
    if pay_len > SDV2_CHUNK_BYTES or len(pkt) != SDV2_OVERHEAD + pay_len:
        raise ValueError(f"Bad SDV2 length: pay_len={pay_len} total={len(pkt)}")
    tag = pkt[24:40]
    ct = pkt[40:]
    pt = aead_chacha20_poly1305_open(key32, sdv2_nonce(direction, seq), pkt[:24], ct, tag)
    return cmd, flags, seq, arg0, arg1, pt


class ReplayWindow64:
    """64-packet sliding anti-replay window mirroring sdv2_check_replay in pixel_main.c."""

    def __init__(self):
        self.high_seq = 0
        self.window = 0

    def check(self, seq: int) -> bool:
        if seq <= 0:
            return False
        if seq > self.high_seq:
            shift = seq - self.high_seq
            self.window = 1 if shift >= 64 else (((self.window << shift) | 1) & 0xFFFFFFFFFFFFFFFF)
            self.high_seq = seq
            return True
        diff = self.high_seq - seq
        if diff >= 64:
            return False
        bit = 1 << diff
        if self.window & bit:
            return False
        self.window |= bit
        return True


def parse_and_verify_kernel_image(img_bytes: bytes):
    if len(img_bytes) < 64 or len(img_bytes) > SILO_KEXEC_KERNEL_MAX:
        raise ValueError(f"ARM64 kernel Image size out of bounds: {len(img_bytes)} B")
    magic = struct.unpack_from("<I", img_bytes, 0x38)[0]
    if magic != ARM64_IMAGE_MAGIC:
        raise ValueError(f"Bad ARM64 Image magic at +0x38: 0x{magic:08x}")
    return len(img_bytes), hashlib.sha256(img_bytes).digest()


def parse_and_verify_ota_boot_image(img_bytes: bytes):
    if len(img_bytes) < 8192 or len(img_bytes) > SILO_OTA_STAGE_MAX:
        raise ValueError(f"OTA boot_b Image size out of bounds: {len(img_bytes)} B")
    if img_bytes[:8] != ANDROID_BOOT_MAGIC:
        raise ValueError("OTA image missing ANDROID! magic")
    ksz, rsz, _osv, hsz = struct.unpack_from("<4I", img_bytes, 8)
    hver = struct.unpack_from("<I", img_bytes, 40)[0]
    if hsz != 1584 or hver != 4 or ksz < 64 or ksz >= 0x100000 or rsz > EL1_FB_MAX_LEN:
        raise ValueError(f"Bad v4 header: hsz={hsz} hver={hver} ksz={ksz} rsz={rsz}")
    kpad = ((ksz + 4095) // 4096) * 4096
    rpad = ((rsz + 4095) // 4096) * 4096 if rsz else 0
    if 4096 + kpad + rpad > len(img_bytes):
        raise ValueError(f"Truncated OTA v4 image: need {4096 + kpad + rpad}, have {len(img_bytes)}")
    if struct.unpack_from("<I", img_bytes, 4096 + 0x38)[0] != ARM64_IMAGE_MAGIC:
        raise ValueError("OTA kernel missing ARM64 Image magic 'ARMd'")
    if rsz > 0:
        parse_and_verify_el1_fb(img_bytes[4096 + kpad:4096 + kpad + rsz])
    return len(img_bytes), ksz, rsz, hashlib.sha256(img_bytes).digest()


def rgb24_to_png(w: int, h: int, rgb: bytes) -> bytes:
    if w <= 0 or h <= 0 or len(rgb) != w * h * 3:
        raise ValueError(f"Expected {w * h * 3} RGB24 bytes for {w}x{h}, got {len(rgb)}")
    stride = w * 3
    raw = bytearray()
    for y in range(h):
        raw.append(0)
        raw.extend(rgb[y * stride:(y + 1) * stride])

    def chunk(ctype: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(ctype + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + ctype + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)
    idat = zlib.compress(bytes(raw), 6)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b"")


def parse_wifi_env_file(path: str):
    vals = {}
    with open(path, "r", encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            vals[k.strip()] = v.strip().strip('"').strip("'")
    return vals


def save_wifi_env_file(path: str, key32: bytes, ip: str = "", port: int = SDV2_DEFAULT_PORT) -> None:
    parent = os.path.dirname(os.path.abspath(path))
    if parent and not os.path.exists(parent):
        os.makedirs(parent, mode=0o700, exist_ok=True)
    lines = [
        f"SILO_WIFI_KEY={key32.hex()}",
        f"SILO_WIFI_PORT={int(port)}",
    ]
    if ip:
        lines.append(f"SILO_WIFI_IP={ip}")
    with open(path, "w", encoding="utf-8") as fh:
        fh.write("\n".join(lines) + "\n")
    os.chmod(path, 0o600)


def _alloc_monotonic_seq(seq_path=DEFAULT_SDV2_SEQ) -> int:
    last = 0
    if seq_path and os.path.exists(seq_path):
        try:
            with open(seq_path, "r", encoding="utf-8") as fh:
                last = int((fh.read().strip() or "0"), 0)
        except OSError:
            last = 0
    now_ms = int(time.time() * 1000)
    seq = max(now_ms, last + 1, 1)
    if seq_path:
        parent = os.path.dirname(os.path.abspath(seq_path))
        if parent and not os.path.exists(parent):
            os.makedirs(parent, mode=0o700, exist_ok=True)
        with open(seq_path, "w", encoding="utf-8") as fh:
            fh.write(f"{seq}\n")
        os.chmod(seq_path, 0o600)
    return seq


def _lan_broadcast_targets() -> list[str]:
    targets = ["255.255.255.255"]
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.connect(("192.0.2.1", 80))
            local_ip = s.getsockname()[0]
        finally:
            s.close()
        net = ipaddress.IPv4Network(f"{local_ip}/24", strict=False)
        bcast = str(net.broadcast_address)
        if bcast not in targets:
            targets.append(bcast)
    except OSError:
        pass
    return targets


def sdv2_discover(key32: bytes, port: int = SDV2_DEFAULT_PORT, timeout_s: float = 1.2,
                  targets=None, seq_path=DEFAULT_SDV2_SEQ):
    seq = _alloc_monotonic_seq(seq_path)
    chal = os.urandom(8)
    chal_hex = f"chal={chal.hex()}"
    pkt = sdv2_pack_pkt(key32, WDEV_CMD_DISCOVER, 0, seq, 0, 0, chal, direction=b"H2D\x00")
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    found = {}
    try:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        for dst in (targets if targets is not None else _lan_broadcast_targets()):
            try:
                sock.sendto(pkt, (dst, port))
            except OSError:
                pass
        deadline = time.monotonic() + timeout_s
        while time.monotonic() < deadline:
            sock.settimeout(max(0.02, deadline - time.monotonic()))
            try:
                raw, (src_ip, _) = sock.recvfrom(2048)
            except socket.timeout:
                break
            try:
                rcmd, rfl, rseq, ra0, ra1, rpt = sdv2_unpack_pkt(key32, raw, direction=b"D2H\x00")
            except ValueError:
                continue
            txt = rpt.decode("utf-8", "replace")
            if rcmd == WDEV_CMD_DISCOVER and rfl == 1 and rseq == seq and chal_hex in txt:
                found[src_ip] = (src_ip, ra0, ra1, txt)
    finally:
        sock.close()
    return [found[k] for k in sorted(found.keys())]


class SiloWifiClient:
    def __init__(self, ip: str, port: int, key, seq_path=DEFAULT_SDV2_SEQ):
        self.ip = ip
        self.port = port
        self.key = parse_sdv2_key(key) if isinstance(key, str) else bytes(key)
        if len(self.key) != 32:
            raise ValueError("SDV2 key must be 32 bytes")
        self.seq_path = seq_path
        self.seq = _alloc_monotonic_seq(seq_path)
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)

    def close(self):
        self.sock.close()

    def _next_seq(self) -> int:
        self.seq += 1
        if self.seq_path:
            try:
                with open(self.seq_path, "w", encoding="utf-8") as fh:
                    fh.write(f"{self.seq}\n")
                os.chmod(self.seq_path, 0o600)
            except OSError:
                pass
        return self.seq

    def rpc(self, cmd: int, arg0: int = 0, arg1: int = 0, payload: bytes = b"",
            timeout_s: float = 0.45, retries: int = 8):
        s = self._next_seq()
        pkt = sdv2_pack_pkt(self.key, cmd, 0, s, arg0, arg1, payload, direction=b"H2D\x00")
        for _ in range(retries):
            self.sock.settimeout(timeout_s)
            self.sock.sendto(pkt, (self.ip, self.port))
            deadline = time.monotonic() + timeout_s
            while time.monotonic() < deadline:
                rem = max(0.02, deadline - time.monotonic())
                self.sock.settimeout(rem)
                try:
                    raw, _ = self.sock.recvfrom(2048)
                except socket.timeout:
                    break
                try:
                    rcmd, rflags, rseq, rarg0, rarg1, rpay = sdv2_unpack_pkt(self.key, raw, direction=b"D2H\x00")
                except ValueError:
                    continue
                if rcmd == (cmd & 0xFF) and rseq == s:
                    return rflags, rarg0, rarg1, rpay
        raise TimeoutError(f"Wi-Fi SDV2 cmd=0x{cmd:02x} timed out ({self.ip}:{self.port})")

    def stage_blob(self, target: int, blob: bytes, label: str):
        total_len = len(blob)
        sha = hashlib.sha256(blob).digest()
        fl, _, _, rpay = self.rpc(
            WDEV_CMD_STAGE_BEGIN, target, total_len, sha, timeout_s=0.6, retries=8
        )
        if fl != 1:
            raise RuntimeError(f"{label} STAGE_BEGIN failed: {rpay.decode('utf-8', 'replace').strip()}")
        for off in range(0, total_len, SDV2_CHUNK_BYTES):
            chunk = blob[off:off + SDV2_CHUNK_BYTES]
            fl, _, _, rpay = self.rpc(WDEV_CMD_STAGE_CHUNK, target, off, chunk, timeout_s=0.45, retries=8)
            if fl != 1:
                raise RuntimeError(f"{label} chunk @{off} failed: {rpay.decode('utf-8', 'replace').strip()}")
        return total_len, sha


def _parse_kexec_count(ping_text: str):
    for tok in ping_text.split():
        if tok.startswith("kexec="):
            return int(tok.split("=", 1)[1])
    return None


def _wifi_exec_send(client: SiloWifiClient, raw_bytes: bytes) -> str:
    fl, tot, nread, rpay = client.rpc(WDEV_CMD_EXEC_CMD, 0, 0, raw_bytes, timeout_s=4.0, retries=2)
    if fl != 1:
        raise RuntimeError(f"EXEC_CMD failed: {rpay.decode('utf-8', 'replace').strip()}")
    buf = bytearray(rpay)
    off = len(rpay)
    while off < tot:
        fl2, _, n2, p2 = client.rpc(WDEV_CMD_EXEC_CMD, 0xFE, off, b"", timeout_s=1.0, retries=4)
        if fl2 != 1 or n2 == 0 or not p2:
            break
        buf.extend(p2)
        off += len(p2)
    return buf.decode("utf-8", "replace")


def _wifi_capture_screenshot(client: SiloWifiClient, out_path: str, scale: int = 4) -> tuple[int, int, int]:
    fl, wh, tot_chunks, r0 = client.rpc(WDEV_CMD_FB_CAPTURE, scale, 0, timeout_s=1.0, retries=6)
    if fl != 1 or tot_chunks == 0:
        raise RuntimeError(f"FB_CAPTURE failed: {r0.decode('utf-8', 'replace').strip()}")
    w = (wh >> 16) & 0xFFFF
    h = wh & 0xFFFF
    rgb = bytearray(r0)
    for idx in range(1, tot_chunks):
        fl_i, _, _, ri = client.rpc(WDEV_CMD_FB_CAPTURE, scale, idx, timeout_s=0.6, retries=6)
        if fl_i != 1:
            raise RuntimeError(f"FB_CAPTURE chunk {idx}/{tot_chunks} failed")
        rgb.extend(ri)
    png = rgb24_to_png(w, h, bytes(rgb))
    with open(out_path, "wb") as fh:
        fh.write(png)
    return w, h, len(png)


def run_wifi_cli(client: SiloWifiClient, cmd: str, args: list[str]) -> int:
    if cmd == "ping":
        fl, _, _, rpay = client.rpc(WDEV_CMD_PING)
        txt = rpay.decode("utf-8", "replace")
        sys.stdout.write(txt if txt.endswith("\n") else txt + "\n")
        return 0 if fl == 1 else 1
    elif cmd == "faults":
        log_path = None
        if len(args) >= 2 and args[0] == "--log":
            log_path = args[1]
        fl, _, _, rpay = client.rpc(WDEV_CMD_FAULTS)
        txt = rpay.decode("utf-8", "replace")
        sys.stdout.write(txt if txt.endswith("\n") else txt + "\n")
        if log_path:
            recs = parse_trap_lines(txt)
            with open(log_path, "a", encoding="utf-8") as fh:
                for rec in recs:
                    fh.write(json.dumps(rec) + "\n")
        return 0 if (fl == 1 and "FAULTS " in txt) else 1
    elif cmd == "log":
        out = bytearray()
        off = 0
        while True:
            fl, tot, _, rpay = client.rpc(WDEV_CMD_LOG_READ, off, SDV2_CHUNK_BYTES)
            if fl != 1:
                return 1
            out.extend(rpay)
            off += len(rpay)
            if len(rpay) == 0 or off >= tot:
                break
        sys.stdout.write(out.decode("utf-8", "replace"))
        if out and not out.endswith(b"\n"):
            sys.stdout.write("\n")
        return 0
    elif cmd == "tap-el1":
        if len(args) < 2:
            print("Usage: silo_ctl.py --wifi ... tap-el1 <x> <y>", file=sys.stderr)
            return 1
        x, y = int(args[0]), int(args[1])
        pack_tap_el1(x, y)
        fl, _, _, rpay = client.rpc(WDEV_CMD_TAP_EL1, x, y, timeout_s=4.0, retries=2)
        txt = rpay.decode("utf-8", "replace")
        sys.stdout.write(txt if txt.endswith("\n") else txt + "\n")
        return 0 if (fl == 1 and "EL1 FB TAP: x=" in txt) else 1
    elif cmd == "scroll-el1":
        if len(args) < 1:
            print("Usage: silo_ctl.py --wifi ... scroll-el1 <dy>", file=sys.stderr)
            return 1
        dy = int(args[0])
        pack_scroll_el1(dy)
        fl, _, _, rpay = client.rpc(WDEV_CMD_SCROLL_EL1, dy & 0xFFFFFFFF, 0, timeout_s=1.0, retries=4)
        txt = rpay.decode("utf-8", "replace")
        sys.stdout.write(txt if txt.endswith("\n") else txt + "\n")
        return 0 if (fl == 1 and "EL1 FB SCROLL:" in txt) else 1
    elif cmd == "type-el1":
        enter = "--enter" in args
        parts = [a for a in args if a != "--enter"]
        if not parts and not enter:
            print("Usage: silo_ctl.py --wifi ... type-el1 <text> [--enter]", file=sys.stderr)
            return 1
        raw = " ".join(parts).encode("utf-8") + (b"\n" if enter else b"")
        for off in range(0, len(raw), 124):
            chunk = raw[off:off + 124]
            fl, _, _, rpay = client.rpc(WDEV_CMD_TYPE_EL1, len(chunk), 0, chunk, timeout_s=4.0, retries=2)
            txt = rpay.decode("utf-8", "replace")
            sys.stdout.write(txt if txt.endswith("\n") else txt + "\n")
            if fl != 1:
                return 1
        return 0
    elif cmd == "send":
        if not args or not args[0]:
            print("Usage: silo_ctl.py --wifi ... send <chars>", file=sys.stderr)
            return 1
        txt = _wifi_exec_send(client, args[0].encode("latin-1"))
        if txt:
            sys.stdout.write(txt if txt.endswith("\n") else txt + "\n")
        return 0
    elif cmd in ("reboot", "reboot-fb", "poweroff"):
        arg0 = {"reboot": 1, "reboot-fb": 2, "poweroff": 3}[cmd]
        fl, _, _, rpay = client.rpc(WDEV_CMD_EXEC_CMD, arg0, 0, timeout_s=1.5, retries=3)
        txt = rpay.decode("utf-8", "replace")
        sys.stdout.write(txt if txt.endswith("\n") else txt + "\n")
        return 0 if fl == 1 else 1
    elif cmd == "screenshot":
        scale = 4
        out_path = "silo_screen.png"
        idx = 0
        while idx < len(args):
            if args[idx] == "--scale" and idx + 1 < len(args):
                scale = int(args[idx + 1], 0); idx += 2
            elif args[idx] == "--out" and idx + 1 < len(args):
                out_path = args[idx + 1]; idx += 2
            else:
                out_path = args[idx]; idx += 1
        w, h, n = _wifi_capture_screenshot(client, out_path, scale=scale)
        print(f"Saved {w}x{h} screenshot -> {out_path} ({n} B PNG, scale=1/{scale})")
        return 0
    elif cmd == "load-el1-fb":
        img_path = args[0] if args else DEFAULT_EL1_FB_IMG
        with open(img_path, "rb") as fh:
            img_bytes = fh.read()
        parse_and_verify_el1_fb(img_bytes)
        t0 = time.monotonic()
        nbytes, _ = client.stage_blob(0, img_bytes, "EL1_FB")
        fl, _, _, rpay = client.rpc(WDEV_CMD_COMMIT_EL1, 0, 0, timeout_s=3.5, retries=3)
        dt = time.monotonic() - t0
        txt = rpay.decode("utf-8", "replace")
        sys.stdout.write(txt if txt.endswith("\n") else txt + "\n")
        ok = (fl == 1 and "EL1 FB LOAD: OK" in txt and "passed=8/8" in txt and "el2_verify=MATCH" in txt)
        if ok:
            print(f"Wi-Fi EL1 FB loaded ({nbytes} B) in {dt:.2f}s")
        return 0 if ok else 1
    elif cmd == "kexec":
        kpath = args[0] if len(args) >= 1 else DEFAULT_KERNEL_IMG
        epath = args[1] if len(args) >= 2 else None
        with open(kpath, "rb") as fh:
            kbytes = fh.read()
        klen, _ = parse_and_verify_kernel_image(kbytes)
        ebytes = None
        if epath:
            with open(epath, "rb") as fh:
                ebytes = fh.read()
            parse_and_verify_el1_fb(ebytes)
        fl, _, _, rpay = client.rpc(WDEV_CMD_PING)
        ptxt = rpay.decode("utf-8", "replace")
        prev_kexec = _parse_kexec_count(ptxt)
        if fl != 1 or prev_kexec is None:
            print("ERROR: initial Wi-Fi PING failed before kexec", file=sys.stderr)
            return 1
        t0 = time.monotonic()
        client.stage_blob(1, kbytes, "EL2_KERNEL")
        if ebytes is not None:
            client.stage_blob(0, ebytes, "EL1_FB")
        fl, _, _, kpay = client.rpc(
            WDEV_CMD_KEXEC, 1 if ebytes is not None else 0, 0, timeout_s=1.0, retries=3
        )
        ktxt = kpay.decode("utf-8", "replace")
        sys.stdout.write(ktxt if ktxt.endswith("\n") else ktxt + "\n")
        if fl != 1 or "OK KEXEC" not in ktxt:
            return 1
        target_kexec = prev_kexec + 1
        deadline = time.monotonic() + 10.0
        while time.monotonic() < deadline:
            try:
                rfl, _, _, rrpay = client.rpc(WDEV_CMD_PING, timeout_s=0.25, retries=1)
                rtxt = rrpay.decode("utf-8", "replace")
                kc = _parse_kexec_count(rtxt)
                if rfl == 1 and kc is not None and kc >= target_kexec:
                    dt = time.monotonic() - t0
                    sys.stdout.write(rtxt if rtxt.endswith("\n") else rtxt + "\n")
                    print(f"Wi-Fi warm kexec verified ({klen} B) in {dt:.2f}s!")
                    return 0
            except TimeoutError:
                pass
            time.sleep(0.15)
        print(f"ERROR: kexec did not answer PING with kexec={target_kexec} within 10s", file=sys.stderr)
        return 1
    elif cmd == "ota-info":
        fl, _, _, rpay = client.rpc(WDEV_CMD_OTA_INFO, timeout_s=3.0, retries=3)
        txt = rpay.decode("utf-8", "replace")
        sys.stdout.write(txt if txt.endswith("\n") else txt + "\n")
        return 0 if fl == 1 else 1
    elif cmd == "ota-flash-boot-b":
        activate = "--activate" in args
        reboot = "--reboot" in args
        paths = [a for a in args if a not in ("--activate", "--reboot")]
        ipath = paths[0] if paths else DEFAULT_OTA_IMG
        with open(ipath, "rb") as fh:
            obytes = fh.read()
        olen, _, _, _ = parse_and_verify_ota_boot_image(obytes)
        t0 = time.monotonic()
        client.stage_blob(2, obytes, "OTA_BOOT_B")
        fl, _, _, rpay = client.rpc(WDEV_CMD_OTA_FLASH_BOOT_B, 0, 0, timeout_s=15.0, retries=1)
        txt = rpay.decode("utf-8", "replace")
        sys.stdout.write(txt if txt.endswith("\n") else txt + "\n")
        if fl != 1 or "OK OTA_FLASH_BOOT_B" not in txt:
            return 1
        print(f"Verified boot_b UFS OTA write ({olen} B) in {time.monotonic() - t0:.2f}s!")
        if activate:
            fl2, _, _, rpay2 = client.rpc(WDEV_CMD_OTA_SET_SLOT, 1, 1 if reboot else 0, timeout_s=4.0, retries=2)
            t2 = rpay2.decode("utf-8", "replace")
            sys.stdout.write(t2 if t2.endswith("\n") else t2 + "\n")
            return 0 if fl2 == 1 else 1
        return 0
    elif cmd == "ota-set-slot":
        reboot = "--reboot" in args
        pos_args = [a for a in args if a != "--reboot"]
        if not pos_args or pos_args[0] not in ("a", "_a", "b", "_b", "ok"):
            print("Usage: silo_ctl.py --wifi ... ota-set-slot <a|b|ok> [--reboot]", file=sys.stderr)
            return 1
        op = {"a": 0, "_a": 0, "b": 1, "_b": 1, "ok": 2}[pos_args[0]]
        fl, _, _, rpay = client.rpc(WDEV_CMD_OTA_SET_SLOT, op, 1 if reboot else 0, timeout_s=4.0, retries=2)
        txt = rpay.decode("utf-8", "replace")
        sys.stdout.write(txt if txt.endswith("\n") else txt + "\n")
        return 0 if fl == 1 else 1
    elif cmd == "boot-graphene":
        fl, _, _, rpay = client.rpc(WDEV_CMD_OTA_SET_SLOT, 0, 1, timeout_s=4.0, retries=2)
        txt = rpay.decode("utf-8", "replace")
        sys.stdout.write(txt if txt.endswith("\n") else txt + "\n")
        return 0 if fl == 1 else 1
    else:
        print(f"Unsupported command in --wifi mode: {cmd}", file=sys.stderr)
        return 1


def _run_mock_sdv2_e2e(key32: bytes) -> None:
    """Loopback UDP mock responder testing all SDV2 commands end-to-end."""
    srv = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    srv.bind(("127.0.0.1", 0))
    port = srv.getsockname()[1]
    replay = ReplayWindow64()
    state = {"kexec": 0, "slot": "a", "staged": {}, "ota_bytes": 0, "stopped": False}
    srv.settimeout(0.05)

    def serve():
        while not state["stopped"]:
            try:
                raw, addr = srv.recvfrom(4096)
            except socket.timeout:
                continue
            cmd, flags, seq, a0, a1, pt = sdv2_unpack_pkt(key32, raw, direction=b"H2D\x00")
            assert flags == 0 and replay.check(seq)
            rfl, ra0, ra1, rpt = 1, 0, 0, b""
            if cmd == WDEV_CMD_DISCOVER:
                ra0 = 0xC0A80132
                rpt = f"OK board=stallion sdv2=2 ip=192.168.1.50 kexec={state['kexec']} slot={state['slot']} chal={pt[:8].hex()}\n".encode()
            elif cmd == WDEV_CMD_PING:
                ra0 = state["kexec"]
                rpt = f"OK board=stallion sdv2=2 ip=192.168.1.50 kexec={state['kexec']} slot={state['slot']} paired=1\n".encode()
            elif cmd == WDEV_CMD_LOG_READ:
                blog = b"BOOT LOG LINE 1\n" * 80
                sub = blog[a0:a0 + min(a1, SDV2_CHUNK_BYTES)]
                ra0, ra1, rpt = len(blog), len(sub), sub
            elif cmd == WDEV_CMD_FAULTS:
                rpt = b"FAULTS total=0 guard=1\n"
            elif cmd == WDEV_CMD_TAP_EL1:
                rpt = f"EL1 FB TAP: x={a0} y={a1} tab=3 act=16/0\n".encode()
            elif cmd == WDEV_CMD_SCROLL_EL1:
                rpt = f"EL1 FB SCROLL: dy={struct.unpack('<i', struct.pack('<I', a0))[0]} scroll=120\n".encode()
            elif cmd == WDEV_CMD_TYPE_EL1:
                rpt = f"EL1 FB TYPE: n={len(pt)} tab=3 act=0\n".encode()
            elif cmd == WDEV_CMD_EXEC_CMD:
                full_out = b"SiloConsole> " + (b"X" * 1500) + b"\n"
                if a0 == 0:
                    ra0, ra1, rpt = len(full_out), 1024, full_out[:1024]
                elif a0 == 0xFE:
                    chunk = full_out[a1:a1 + 1024]
                    ra0, ra1, rpt = len(full_out), len(chunk), chunk
                elif a0 in (1, 2, 3):
                    rpt = f"OK POWER op={a0}\n".encode()
            elif cmd == WDEV_CMD_FB_CAPTURE:
                # Synthetic 20x18 RGB24 checkerboard = 360 px -> 2 UDP chunks (340 + 20)
                w, h = 20, 18
                all_rgb = b"".join(bytes([(px * 7) & 0xFF, (px * 13) & 0xFF, (px * 29) & 0xFF]) for px in range(w * h))
                ra0 = (w << 16) | h
                ra1 = 2
                s0 = a1 * 340 * 3
                rpt = all_rgb[s0:s0 + 340 * 3]
            elif cmd == WDEV_CMD_STAGE_BEGIN:
                state["staged"][a0] = {"len": a1, "sha": pt, "buf": bytearray(a1)}
                rpt = b"OK STAGE_BEGIN\n"
            elif cmd == WDEV_CMD_STAGE_CHUNK:
                st = state["staged"][a0]
                st["buf"][a1:a1 + len(pt)] = pt
                rpt = b"OK"
            elif cmd == WDEV_CMD_COMMIT_EL1:
                rpt = b"EL1 FB LOAD: OK passed=8/8 el2_verify=MATCH\n"
            elif cmd == WDEV_CMD_KEXEC:
                assert hashlib.sha256(state["staged"][1]["buf"]).digest() == state["staged"][1]["sha"]
                state["kexec"] += 1
                rpt = f"OK KEXEC next={state['kexec']}\n".encode()
            elif cmd == WDEV_CMD_OTA_INFO:
                rpt = f"OTA slot=_{state['slot']} kexec={state['kexec']}\n".encode()
            elif cmd == WDEV_CMD_OTA_FLASH_BOOT_B:
                ob = bytes(state["staged"][2]["buf"])
                assert hashlib.sha256(ob).digest() == state["staged"][2]["sha"]
                state["ota_bytes"] = len(ob)
                rpt = f"OK OTA_FLASH_BOOT_B blks={(len(ob)+4095)//4096} bytes={len(ob)}\n".encode()
            elif cmd == WDEV_CMD_OTA_SET_SLOT:
                if a0 in (0, 1):
                    state["slot"] = "a" if a0 == 0 else "b"
                rpt = f"OK SLOT=_{state['slot']}\n".encode()
            srv.sendto(sdv2_pack_pkt(key32, cmd, rfl, seq, ra0, ra1, rpt, direction=b"D2H\x00"), addr)

    th = threading.Thread(target=serve, daemon=True)
    th.start()
    try:
        hits = sdv2_discover(key32, port=port, timeout_s=0.5, targets=["127.0.0.1"], seq_path=None)
        assert len(hits) == 1 and hits[0][0] == "127.0.0.1"
        cl = SiloWifiClient("127.0.0.1", port, key32, seq_path=None)
        try:
            assert run_wifi_cli(cl, "ping", []) == 0
            assert run_wifi_cli(cl, "log", []) == 0
            assert run_wifi_cli(cl, "faults", []) == 0
            assert run_wifi_cli(cl, "tap-el1", ["100", "200"]) == 0
            assert run_wifi_cli(cl, "scroll-el1", ["-120"]) == 0
            assert run_wifi_cli(cl, "type-el1", ["MyPass", "--enter"]) == 0
            assert len(_wifi_exec_send(cl, b"s")) == len("SiloConsole> ") + 1501
            assert run_wifi_cli(cl, "reboot", []) == 0
            assert run_wifi_cli(cl, "ota-info", []) == 0
            import tempfile
            with tempfile.TemporaryDirectory() as td:
                p_png = os.path.join(td, "shot.png")
                w, h, n = _wifi_capture_screenshot(cl, p_png, scale=4)
                png_raw = open(p_png, "rb").read()
                assert (w, h) == (20, 18) and n == len(png_raw) and png_raw.startswith(b"\x89PNG\r\n\x1a\n")
                # Build synthetic valid v4 OTA boot image with ARM64 kernel + SILOEL1F ramdisk
                kern = bytearray(4096)
                struct.pack_into("<I", kern, 0x38, ARM64_IMAGE_MAGIC)
                pay = b"SILO_EL1_TEST_PAYLOAD"
                rd = struct.pack("<QQQ40s", EL1_FB_MAGIC, len(pay), _fnv1a64(pay), b"\x00" * 40) + pay
                p_el1 = os.path.join(td, "el1.img"); open(p_el1, "wb").write(rd)
                p_kern = os.path.join(td, "Image"); open(p_kern, "wb").write(kern)
                assert run_wifi_cli(cl, "load-el1-fb", [p_el1]) == 0
                assert run_wifi_cli(cl, "kexec", [p_kern, p_el1]) == 0 and state["kexec"] == 1
                hdr = struct.pack("<8sIIII4II1536sI", ANDROID_BOOT_MAGIC, len(kern), len(rd), 0, 1584,
                                  0, 0, 0, 0, 4, b"", 0)
                ota_img = hdr.ljust(4096, b"\x00") + kern + rd.ljust(4096, b"\x00")
                p_ota = os.path.join(td, "ota.img"); open(p_ota, "wb").write(ota_img)
                assert run_wifi_cli(cl, "ota-flash-boot-b", [p_ota, "--activate"]) == 0
                assert state["slot"] == "b" and state["ota_bytes"] == len(ota_img)
                assert run_wifi_cli(cl, "boot-graphene", []) == 0 and state["slot"] == "a"
        finally:
            cl.close()
    finally:
        state["stopped"] = True
        th.join(timeout=1.0)
        srv.close()


def run_self_test() -> int:
    # 1. RFC 8439 §2.8.2 ChaCha20-Poly1305 KAT & tamper rejection
    kat_key = bytes.fromhex("808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f")
    kat_nonce = bytes.fromhex("070000004041424344454647")
    kat_aad = bytes.fromhex("50515253c0c1c2c3c4c5c6c7")
    kat_pt = b"Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it."
    kat_tag_exp = bytes.fromhex("1ae10b594f09e26a7e902ecbd0600691")
    ct, tag = aead_chacha20_poly1305_seal(kat_key, kat_nonce, kat_aad, kat_pt)
    assert tag == kat_tag_exp and ct[:4] == bytes.fromhex("d31a8d34")
    assert aead_chacha20_poly1305_open(kat_key, kat_nonce, kat_aad, ct, tag) == kat_pt
    bad_tag = bytearray(tag); bad_tag[0] ^= 1
    try:
        aead_chacha20_poly1305_open(kat_key, kat_nonce, kat_aad, ct, bytes(bad_tag))
        raise AssertionError("Tampered Poly1305 tag accepted")
    except ValueError:
        pass

    # 2. SDV2 packet + 64-pkt replay window
    pkt = sdv2_pack_pkt(kat_key, WDEV_CMD_PING, 0, 100, 10, 20, b"PING", direction=b"H2D\x00")
    assert sdv2_unpack_pkt(kat_key, pkt, direction=b"H2D\x00") == (WDEV_CMD_PING, 0, 100, 10, 20, b"PING")
    rw = ReplayWindow64()
    assert not rw.check(0) and rw.check(10) and not rw.check(10)
    assert rw.check(5) and not rw.check(5) and rw.check(100) and not rw.check(10)

    # 3. PNG encoding + SILOEL1F + chunking + GT/GS
    png = rgb24_to_png(4, 3, bytes(range(36)))
    assert png.startswith(b"\x89PNG\r\n\x1a\n") and b"IHDR" in png and b"IEND" in png
    sample = bytes((i * 37 + 13) & 0xFF for i in range(1200))
    digest = _fnv1a64(sample)
    wrapped = struct.pack("<QQQ40s", EL1_FB_MAGIC, len(sample), digest, b"\x00" * 40) + sample
    plen, ehash = parse_and_verify_el1_fb(wrapped)
    assert plen == len(sample) and ehash == digest
    chunks = chunk_el1_fb_stream(wrapped, 512)
    assert b"".join(chunks) == b"GF" + wrapped
    tp = pack_tap_el1(168, 2890)
    assert len(tp) == 6 and tp[:2] == b"GT" and struct.unpack_from("<HH", tp, 2) == (168, 2890)
    sp = pack_scroll_el1(-300)
    assert len(sp) == 4 and sp[:2] == b"GS" and struct.unpack_from("<h", sp, 2)[0] == -300

    # 4. Loopback UDP mock SDV2 full-command E2E
    _run_mock_sdv2_e2e(kat_key)
    print("ALL silo_ctl.py --self-test checks PASSED! (RFC8439 ChaCha20-Poly1305, SDV2 replay, PNG, mock E2E, SILOEL1F)")
    return 0


def load_el1_fb(h, img_path: str) -> int:
    with open(img_path, "rb") as fh:
        img_bytes = fh.read()
    plen, ehash = parse_and_verify_el1_fb(img_bytes)
    chunks = chunk_el1_fb_stream(img_bytes, 512)
    buf = (ctypes.c_ubyte * 512)()
    for _ in range(32):
        got = ctypes.c_int(0)
        if lib.libusb_bulk_transfer(h, 0x81, buf, 512, ctypes.byref(got), 25) != 0 or got.value == 0:
            break
    for idx, ch in enumerate(chunks):
        tx = (ctypes.c_ubyte * len(ch)).from_buffer_copy(ch)
        sent = ctypes.c_int(0)
        rc = lib.libusb_bulk_transfer(h, 0x01, tx, len(ch), ctypes.byref(sent), 5000)
        if rc != 0 or sent.value != len(ch):
            print(f"ERROR: USB chunk {idx}/{len(chunks)} failed rc={rc} sent={sent.value}/{len(ch)}", file=sys.stderr)
            return 1
    out = bytearray()
    t0 = time.monotonic()
    t_done = None
    while time.monotonic() - t0 < 25.0:
        got = ctypes.c_int(0)
        r = lib.libusb_bulk_transfer(h, 0x81, buf, 512, ctypes.byref(got), 250)
        if r == 0 and got.value > 0:
            out.extend(bytes(buf[:got.value]))
            txt = out.decode("utf-8", "replace")
            if ("EL1 FB LOAD: ERR" in txt or "EL1 FB LOAD: TRAP" in txt or
                    ("EL1 FB LOAD: OK" in txt and "EL1 FB VIEW:" in txt)):
                if t_done is None:
                    t_done = time.monotonic() + 0.35
        elif t_done is not None and time.monotonic() >= t_done:
            break
    txt = out.decode("utf-8", "replace")
    sys.stdout.write(txt if (not txt or txt.endswith("\n")) else txt + "\n")
    ok = (
        "EL1 FB LOAD: OK" in txt
        and "passed=8/8" in txt
        and EXPECTED_PARITY_STR in txt
        and "el2_verify=MATCH" in txt
        and "EL1 FB VIEW:" in txt
    )
    if not ok:
        print(f"ERROR: load-el1-fb verification failed (plen={plen}, hash=0x{ehash:016x})", file=sys.stderr)
        return 1
    return 0


def resolve_wifi_config(wifi_arg=None, port_arg=None, key_arg=None, env_path=""):
    wifi_ip = os.environ.get("SILO_WIFI_IP", "").strip()
    wifi_port = int(os.environ.get("SILO_WIFI_PORT", str(SDV2_DEFAULT_PORT)), 0)
    wifi_key_s = os.environ.get("SILO_WIFI_KEY", "").strip()

    chosen_env = env_path.strip() or os.environ.get("SILO_WIFI_ENV", "").strip()
    if not chosen_env and os.path.exists(DEFAULT_SDV2_ENV):
        chosen_env = DEFAULT_SDV2_ENV
    if chosen_env and os.path.exists(chosen_env):
        ev = parse_wifi_env_file(chosen_env)
        wifi_ip = ev.get("SILO_WIFI_IP", wifi_ip)
        if "SILO_WIFI_PORT" in ev:
            wifi_port = int(ev["SILO_WIFI_PORT"], 0)
        wifi_key_s = ev.get("SILO_WIFI_KEY", wifi_key_s)

    if wifi_arg is not None:
        wifi_ip = wifi_arg
    if port_arg is not None:
        wifi_port = port_arg
    if key_arg is not None:
        wifi_key_s = key_arg
    return wifi_ip, wifi_port, wifi_key_s


def main():
    argv = sys.argv[1:]
    wifi_env_path = os.environ.get("SILO_WIFI_ENV", "").strip()
    cli_wifi_ip = None
    cli_wifi_port = None
    cli_wifi_key = None
    i = 0
    while i < len(argv):
        tok = argv[i]
        if tok == "--self-test":
            return run_self_test()
        elif tok == "--wifi" and i + 1 < len(argv):
            cli_wifi_ip = argv[i + 1]
            i += 2
        elif tok == "--port" and i + 1 < len(argv):
            cli_wifi_port = int(argv[i + 1], 0)
            i += 2
        elif tok == "--key" and i + 1 < len(argv):
            cli_wifi_key = argv[i + 1]
            i += 2
        elif tok == "--wifi-env" and i + 1 < len(argv):
            wifi_env_path = argv[i + 1]
            i += 2
        elif tok.startswith("--"):
            print(f"Unknown option: {tok}", file=sys.stderr)
            return 1
        else:
            break

    pos = argv[i:]
    cmd = pos[0] if pos else "log"
    args = pos[1:]
    if cmd == "--self-test":
        return run_self_test()

    wifi_ip, wifi_port, wifi_key_s = resolve_wifi_config(
        cli_wifi_ip, cli_wifi_port, cli_wifi_key, wifi_env_path
    )

    if cmd == "pair-save":
        key_val = cli_wifi_key or wifi_key_s
        out_env = DEFAULT_SDV2_ENV
        ip_val = cli_wifi_ip if (cli_wifi_ip and cli_wifi_ip != "auto") else ""
        j = 0
        while j < len(args):
            if args[j] == "--key" and j + 1 < len(args):
                key_val = args[j + 1]; j += 2
            elif args[j] == "--ip" and j + 1 < len(args):
                ip_val = args[j + 1]; j += 2
            elif args[j] == "--out" and j + 1 < len(args):
                out_env = args[j + 1]; j += 2
            else:
                j += 1
        if not key_val:
            print("Usage: silo_ctl.py pair-save --key <64hex> [--ip <ip>] [--out ~/.silo_sdv2.env]", file=sys.stderr)
            return 1
        key32 = parse_sdv2_key(key_val)
        save_wifi_env_file(out_env, key32, ip=ip_val, port=wifi_port)
        print(f"Saved SDV2 credentials -> {out_env} (fp={key32[:4].hex()}, chmod 0600)")
        return 0

    if wifi_ip or cmd == "discover":
        if not wifi_key_s:
            print("ERROR: --wifi/discover requires --key <64hex>, SILO_WIFI_KEY, or ~/.silo_sdv2.env", file=sys.stderr)
            return 1
        key32 = parse_sdv2_key(wifi_key_s)
        if wifi_ip == "auto" or (cmd == "discover" and not wifi_ip):
            hits = sdv2_discover(key32, port=wifi_port)
            if not hits:
                print("ERROR: no SDV2 devices answered LAN broadcast discovery", file=sys.stderr)
                return 1
            if cmd == "discover":
                for ip_h, _, _, txt in hits:
                    print(f"[{ip_h}:{wifi_port}] {txt.strip()}")
                return 0
            wifi_ip = hits[0][0]
            print(f"[SDV2] Discovered {wifi_ip}:{wifi_port}", file=sys.stderr)
        elif cmd == "discover":
            hits = sdv2_discover(key32, port=wifi_port, targets=[wifi_ip])
            for ip_h, _, _, txt in hits:
                print(f"[{ip_h}:{wifi_port}] {txt.strip()}")
            return 0 if hits else 1
        client = SiloWifiClient(wifi_ip, wifi_port, key32)
        try:
            return run_wifi_cli(client, cmd, args)
        finally:
            client.close()

    sys.argv = [sys.argv[0], cmd] + args
    ctx = ctypes.c_void_p()
    assert lib.libusb_init(ctypes.byref(ctx)) == 0
    try:
        if cmd == "log":
            h, dt = open_silo(ctx, 10.0)
            if not h:
                print(f"ERROR: 18d1:{PID:04x} not found", file=sys.stderr)
                return 1
            print(read_boot_log(h))
            lib.libusb_release_interface(h, 0)
            lib.libusb_close(h)
            return 0
        elif cmd == "send":
            if len(sys.argv) < 3 or not sys.argv[2]:
                print("Usage: silo_ctl.py send <chars>", file=sys.stderr)
                return 1
            payload = sys.argv[2].encode("latin-1")
            h, _ = open_silo(ctx, 5.0)
            if not h:
                print(f"ERROR: 18d1:{PID:04x} not found", file=sys.stderr)
                return 1
            try:
                txt = send_payload_read_text(h, payload)
            except RuntimeError as exc:
                print(f"ERROR: {exc}", file=sys.stderr)
                lib.libusb_release_interface(h, 0)
                lib.libusb_close(h)
                return 1
            if txt:
                sys.stdout.write(txt if txt.endswith("\n") else txt + "\n")
            lib.libusb_release_interface(h, 0)
            lib.libusb_close(h)
            return 0
        elif cmd == "gpt":
            h, _ = open_silo(ctx, 5.0)
            if not h:
                print(f"ERROR: 18d1:{PID:04x} not found", file=sys.stderr)
                return 1
            txt = send_payload_read_text(h, b"g", timeout_s=15.0, idle_stop_s=0.8, initial_wait_s=1.5)
            lib.libusb_release_interface(h, 0)
            lib.libusb_close(h)
            sys.stdout.write(txt if txt.endswith("\n") or not txt else txt + "\n")
            return 0 if "LUN0 GPT AUDIT" in txt else 1
        elif cmd == "faults":
            log_path = None
            if len(sys.argv) >= 4 and sys.argv[2] == "--log":
                log_path = sys.argv[3]
            h, _ = open_silo(ctx, 5.0)
            if not h:
                print(f"ERROR: 18d1:{PID:04x} not found", file=sys.stderr)
                return 1
            txt = send_payload_read_text(h, b"E", timeout_s=3.0, idle_stop_s=0.35, initial_wait_s=1.0)
            lib.libusb_release_interface(h, 0)
            lib.libusb_close(h)
            sys.stdout.write(txt if txt.endswith("\n") or not txt else txt + "\n")
            if log_path:
                recs = parse_trap_lines(txt)
                with open(log_path, "a", encoding="utf-8") as fh:
                    for rec in recs:
                        fh.write(json.dumps(rec) + "\n")
                print(f"Appended {len(recs)} fault record(s) to {log_path}")
            return 0 if "FAULTS " in txt else 1
        elif cmd == "fault-test":
            h, _ = open_silo(ctx, 5.0)
            if not h:
                print(f"ERROR: 18d1:{PID:04x} not found", file=sys.stderr)
                return 1
            txt = send_payload_read_text(h, b"!", timeout_s=3.0, idle_stop_s=0.35, initial_wait_s=1.0)
            lib.libusb_release_interface(h, 0)
            lib.libusb_close(h)
            sys.stdout.write(txt if txt.endswith("\n") or not txt else txt + "\n")
            ok = ("CRASH_GUARD_TEST: OK" in txt) and ("[TRAP] " in txt)
            return 0 if ok else 1
        elif cmd == "dialer":
            h, _ = open_silo(ctx, 5.0)
            if not h:
                print(f"ERROR: 18d1:{PID:04x} not found", file=sys.stderr)
                return 1
            send_cmd(h, "U")
            print("Toggled Dialer UI over USB-C!")
            lib.libusb_release_interface(h, 0)
            lib.libusb_close(h)
            return 0
        elif cmd == "cell-up":
            timeout_s = 300.0
            if len(sys.argv) >= 4 and sys.argv[2] == "--timeout":
                timeout_s = float(sys.argv[3])
            h, _ = open_silo(ctx, 5.0)
            if not h:
                print(f"ERROR: 18d1:{PID:04x} not found", file=sys.stderr)
                return 1
            buf = (ctypes.c_ubyte * 512)()
            for _ in range(32):
                got = ctypes.c_int(0)
                if lib.libusb_bulk_transfer(h, 0x81, buf, 512, ctypes.byref(got), 25) != 0 or got.value == 0:
                    break
            rc = send_cmd(h, "D")
            if rc != 0:
                print(f"ERROR: Failed to send 'D' rc={rc}", file=sys.stderr)
                lib.libusb_release_interface(h, 0)
                lib.libusb_close(h)
                return 1
            out = bytearray()
            t0 = time.monotonic()
            done_at = None
            while time.monotonic() - t0 < timeout_s:
                got = ctypes.c_int(0)
                r = lib.libusb_bulk_transfer(h, 0x81, buf, 512, ctypes.byref(got), 250)
                if r == 0 and got.value > 0:
                    chunk = bytes(buf[:got.value])
                    out.extend(chunk)
                    sys.stdout.write(chunk.decode("utf-8", "replace"))
                    sys.stdout.flush()
                    txt_now = out.decode("utf-8", "replace")
                    if done_at is None and (
                        "[CELL-UP] DONE " in txt_now or "[CELL-UP] FAIL " in txt_now
                    ):
                        done_at = time.monotonic()
                elif done_at is not None and (time.monotonic() - done_at) >= 0.35:
                    break
            lib.libusb_release_interface(h, 0)
            lib.libusb_close(h)
            txt = out.decode("utf-8", "replace")
            if txt and not txt.endswith("\n"):
                sys.stdout.write("\n")
                sys.stdout.flush()
            return 0 if ("[CELL-UP] DONE " in txt and "ping=OK(" in txt) else 1
        elif cmd == "reboot-fb":
            h, _ = open_silo(ctx, 3.0)
            if h:
                send_cmd(h, "F")
                lib.libusb_release_interface(h, 0)
                lib.libusb_close(h)
                print("Sent 'F' over USB-C -> waiting for Fastboot...")
            dt = wait_fastboot(28.0)
            if dt is None:
                print("ERROR: Fastboot did not appear", file=sys.stderr)
                return 1
            print(f"Fastboot ready in {dt:.1f}s!")
            return 0
        elif cmd == "load-el1-fb":
            img_path = sys.argv[2] if len(sys.argv) > 2 else DEFAULT_EL1_FB_IMG
            h, _ = open_silo(ctx, 5.0)
            if not h:
                print(f"ERROR: 18d1:{PID:04x} not found", file=sys.stderr)
                return 1
            try:
                return load_el1_fb(h, img_path)
            finally:
                lib.libusb_release_interface(h, 0)
                lib.libusb_close(h)
        elif cmd == "tap-el1":
            if len(sys.argv) < 4:
                print("Usage: silo_ctl.py tap-el1 <x> <y>", file=sys.stderr)
                return 1
            payload = pack_tap_el1(int(sys.argv[2]), int(sys.argv[3]))
            h, _ = open_silo(ctx, 5.0)
            if not h:
                print(f"ERROR: 18d1:{PID:04x} not found", file=sys.stderr)
                return 1
            try:
                txt = send_payload_read_text(h, payload, timeout_s=4.0, idle_stop_s=0.35, initial_wait_s=2.0)
            finally:
                lib.libusb_release_interface(h, 0)
                lib.libusb_close(h)
            sys.stdout.write(txt if (not txt or txt.endswith("\n")) else txt + "\n")
            return 0 if "EL1 FB TAP: x=" in txt else 1
        elif cmd == "scroll-el1":
            if len(sys.argv) < 3:
                print("Usage: silo_ctl.py scroll-el1 <dy>", file=sys.stderr)
                return 1
            payload = pack_scroll_el1(int(sys.argv[2]))
            h, _ = open_silo(ctx, 5.0)
            if not h:
                print(f"ERROR: 18d1:{PID:04x} not found", file=sys.stderr)
                return 1
            try:
                txt = send_payload_read_text(h, payload, timeout_s=4.0, idle_stop_s=0.35, initial_wait_s=2.0)
            finally:
                lib.libusb_release_interface(h, 0)
                lib.libusb_close(h)
            sys.stdout.write(txt if (not txt or txt.endswith("\n")) else txt + "\n")
            return 0 if "EL1 FB SCROLL: dy=" in txt else 1
        elif cmd == "deploy":
            img = sys.argv[2] if len(sys.argv) > 2 else DEFAULT_IMG
            out = subprocess.check_output(["fastboot", "devices"], text=True).strip()
            if not has_fastboot_device(out):
                h, _ = open_silo(ctx, 3.0)
                if h:
                    send_cmd(h, "F")
                    lib.libusb_release_interface(h, 0)
                    lib.libusb_close(h)
                    print("Sent 'F' over USB-C -> waiting for Fastboot...", flush=True)
                dt = wait_fastboot(28.0)
                if dt is None:
                    print("ERROR: Fastboot did not appear", file=sys.stderr)
                    return 1
                print(f"Fastboot ready in {dt:.1f}s!", flush=True)
            fb_cmd = ["fastboot"] + (["-s", SERIAL] if SERIAL else []) + ["boot", img]
            subprocess.check_call(fb_cmd)
            h, dt = open_silo(ctx, 30.0)
            if not h:
                print(f"ERROR: 18d1:{PID:04x} did not enumerate within 30s", file=sys.stderr)
                return 1
            print(f"=== CONNECTED TO 18d1:{PID:04x} OVER USB-C IN {dt:.1f}s ===", flush=True)
            print(read_boot_log(h), flush=True)
            lib.libusb_release_interface(h, 0)
            lib.libusb_close(h)
            return 0
        else:
            print(__doc__)
            return 1
    finally:
        lib.libusb_exit(ctx)


if __name__ == "__main__":
    raise SystemExit(main())
