#!/usr/bin/env python3
"""Hands-free Silo EL2 USB-C & Wi-Fi controller (macOS libusb / UDP SDV1, zero pip deps).
USB-C & Wi-Fi commands (`--wifi <ip>` / `--wifi-env <path>` / `SILO_WIFI_IP` + `SILO_WIFI_KEY`):
  log                Print full boot + probe log (`P` over USB, `LOG_READ` over Wi-Fi).
  send <str>         Send raw ASCII command char(s) over USB-C and print response.
  faults [--log F]   Dump Crash Guard fault registry (optional JSONL log).
  fault-test         Send '!' over USB-C and verify live recoverable EL2 Crash Guard trap.
  reboot-fb          Send 'F' over USB-C and wait until fastboot detects the device.
  dialer             Send 'U' over USB-C to toggle Console <-> Pure-Lean Phone Dialer UI.
  cell-up [--timeout S]  Send 'D' over USB-C and stream standalone LTE bring-up + ping/DNS.
  ping               Authenticated UDP/5111 health check (`--wifi`).
  load-el1-fb [path] Stream wrapped SILOEL1F app over USB-C ("GF") or Wi-Fi (`SDV1`) and run.
  kexec [Image] [el1_fb.img]  Upload ARM64 EL2 kernel (+ optional EL1 FB) over Wi-Fi and warm kexec!
  tap-el1 <x> <y>    Send live tap ("GT" over USB, `SDV1` over Wi-Fi) to interactive EL1 SiloPhone UI.
  scroll-el1 <dy>    Send live scroll ("GS" over USB, `SDV1` over Wi-Fi) to interactive EL1 SiloPhone UI.
  --self-test        Offline unit test for SILOEL1F, FNV-1a64, 512 B chunking, GT/GS, and SDV1 HMAC-MD5.
  deploy             If running Silo EL2, send 'F' -> wait for fastboot -> RAM-boot image -> wait for USB -> boot log.
"""
import ctypes, hashlib, hmac, json, os, socket, struct, subprocess, sys, time

EL1_FB_MAGIC = 0x46314C454F4C4953
EL1_FB_HDR_SIZE = 64
EL1_FB_MAX_LEN = 0x00200000
DEFAULT_EL1_FB_IMG = os.path.normpath(
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "build", "pixel_el1_fb.img")
)
DEFAULT_KERNEL_IMG = os.path.normpath(
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "build", "silo-pixel.Image")
)
EXPECTED_PARITY_STR = "fb=0xc3acec6511402486 owner=0xac49e30eed757a05 nodes=32 glyphs=343 issues=0"

SDV1_MAGIC = 0x31564453
SDV1_HDR20_FMT = "<IBBHIII"
SDV1_HDR28_FMT = "<IBBHIIIQ"
SDV1_DEFAULT_PORT = 5111
SDV1_CHUNK_BYTES = 1024
SILO_KEXEC_KERNEL_MAX = 0x00180000
ARM64_IMAGE_MAGIC = 0x644D5241
WDEV_CMD_PING = 0x01
WDEV_CMD_LOG_READ = 0x02
WDEV_CMD_FAULTS = 0x03
WDEV_CMD_TAP_EL1 = 0x04
WDEV_CMD_SCROLL_EL1 = 0x05
WDEV_CMD_STAGE_BEGIN = 0x10
WDEV_CMD_STAGE_CHUNK = 0x11
WDEV_CMD_COMMIT_EL1 = 0x12
WDEV_CMD_KEXEC = 0x13
QEMU_WDEV_AUTH_VECTOR = 0x0CA53BBF92F5BF30

VID = 0x18D1
PID = int(os.environ.get("SILO_USB_PID", "0x5110"), 0)
SERIAL = os.environ.get("ANDROID_SERIAL", "").strip()
DEFAULT_IMG = os.path.normpath(
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "build", "silo-pixel-boot.img")
)

lib = ctypes.CDLL("/opt/homebrew/lib/libusb-1.0.dylib")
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


def wdev_auth64(key_u64: int, hdr20: bytes, payload: bytes) -> int:
    msg = hdr20 + struct.pack("<Q", _fnv1a64(payload))
    digest = hmac.new(struct.pack("<Q", key_u64 & 0xFFFFFFFFFFFFFFFF), msg, hashlib.md5).digest()
    return struct.unpack_from("<Q", digest, 0)[0]


def wdev_pack_pkt(key_u64: int, cmd: int, flags: int, seq: int, arg0: int, arg1: int, payload: bytes = b"") -> bytes:
    if len(payload) > SDV1_CHUNK_BYTES:
        raise ValueError(f"SDV1 payload too large: {len(payload)}")
    hdr20 = struct.pack(SDV1_HDR20_FMT, SDV1_MAGIC, cmd & 0xFF, flags & 0xFF, len(payload),
                        seq & 0xFFFFFFFF, arg0 & 0xFFFFFFFF, arg1 & 0xFFFFFFFF)
    auth64 = wdev_auth64(key_u64, hdr20, payload)
    return hdr20 + struct.pack("<Q", auth64) + payload


def wdev_unpack_pkt(key_u64: int, pkt: bytes):
    if len(pkt) < 28:
        raise ValueError(f"SDV1 packet too short: {len(pkt)}")
    magic, cmd, flags, pay_len, seq, arg0, arg1, got_auth = struct.unpack_from(SDV1_HDR28_FMT, pkt, 0)
    if magic != SDV1_MAGIC:
        raise ValueError(f"Bad SDV1 magic: 0x{magic:08x}")
    if pay_len > SDV1_CHUNK_BYTES or len(pkt) != 28 + pay_len:
        raise ValueError(f"Bad SDV1 length: pay_len={pay_len} total={len(pkt)}")
    payload = pkt[28:]
    exp_auth = wdev_auth64(key_u64, pkt[:20], payload)
    if not hmac.compare_digest(struct.pack("<Q", got_auth), struct.pack("<Q", exp_auth)):
        raise ValueError("SDV1 authentication failed")
    return cmd, flags, seq, arg0, arg1, payload


def parse_and_verify_kernel_image(img_bytes: bytes):
    if len(img_bytes) < 64 or len(img_bytes) > SILO_KEXEC_KERNEL_MAX:
        raise ValueError(f"ARM64 kernel Image size out of bounds: {len(img_bytes)} B")
    magic = struct.unpack_from("<I", img_bytes, 0x38)[0]
    if magic != ARM64_IMAGE_MAGIC:
        raise ValueError(f"Bad ARM64 Image magic at +0x38: 0x{magic:08x}")
    return len(img_bytes), _fnv1a64(img_bytes)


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


class SiloWifiClient:
    def __init__(self, ip: str, port: int, key_u64: int, iface: str = ""):
        self.ip = ip
        self.port = port
        self.key = key_u64
        self.seq = 1
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        if iface:
            if sys.platform == "darwin" and hasattr(socket, "if_nametoindex"):
                idx = socket.if_nametoindex(iface)
                self.sock.setsockopt(socket.IPPROTO_IP, 25, struct.pack("I", idx))  # IP_BOUND_IF
            elif hasattr(socket, "SO_BINDTODEVICE"):
                self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_BINDTODEVICE, iface.encode("utf-8"))

    def close(self):
        self.sock.close()

    def rpc(self, cmd: int, arg0: int = 0, arg1: int = 0, payload: bytes = b"",
            timeout_s: float = 0.35, retries: int = 8):
        s = self.seq
        self.seq = (self.seq + 1) & 0xFFFFFFFF
        if self.seq == 0:
            self.seq = 1
        pkt = wdev_pack_pkt(self.key, cmd, 0, s, arg0, arg1, payload)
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
                    rcmd, rflags, rseq, rarg0, rarg1, rpay = wdev_unpack_pkt(self.key, raw)
                except ValueError:
                    continue
                if rcmd == (cmd & 0xFF) and rseq == s:
                    return rflags, rarg0, rarg1, rpay
        raise TimeoutError(f"Wi-Fi SDV1 cmd=0x{cmd:02x} timed out ({self.ip}:{self.port})")

    def stage_blob(self, target: int, blob: bytes, label: str):
        total_len = len(blob)
        digest = _fnv1a64(blob)
        fl, a0, a1, rpay = self.rpc(
            WDEV_CMD_STAGE_BEGIN, target, total_len, struct.pack("<Q", digest), timeout_s=0.4, retries=8
        )
        if fl != 1:
            raise RuntimeError(f"{label} STAGE_BEGIN failed: {rpay.decode('utf-8', 'replace').strip()}")
        for off in range(0, total_len, SDV1_CHUNK_BYTES):
            chunk = blob[off:off + SDV1_CHUNK_BYTES]
            fl, _, _, rpay = self.rpc(WDEV_CMD_STAGE_CHUNK, target, off, chunk, timeout_s=0.35, retries=8)
            if fl != 1:
                raise RuntimeError(f"{label} chunk @{off} failed: {rpay.decode('utf-8', 'replace').strip()}")
        return total_len, digest


def _parse_kexec_count(ping_text: str):
    for tok in ping_text.split():
        if tok.startswith("kexec="):
            return int(tok.split("=", 1)[1])
    return None


def run_wifi_cli(client: SiloWifiClient, cmd: str, args: list[str]) -> int:
    if cmd == "ping":
        fl, a0, _, rpay = client.rpc(WDEV_CMD_PING)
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
        total = None
        while True:
            fl, tot, nread, rpay = client.rpc(WDEV_CMD_LOG_READ, off, SDV1_CHUNK_BYTES)
            if fl != 1:
                return 1
            if total is None:
                total = tot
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
    elif cmd == "load-el1-fb":
        img_path = args[0] if args else DEFAULT_EL1_FB_IMG
        with open(img_path, "rb") as fh:
            img_bytes = fh.read()
        parse_and_verify_el1_fb(img_bytes)
        t0 = time.monotonic()
        nbytes, _ = client.stage_blob(0, img_bytes, "EL1_FB")
        fl, _, _, rpay = client.rpc(WDEV_CMD_COMMIT_EL1, 0, 0, timeout_s=5.0, retries=3)
        dt = time.monotonic() - t0
        txt = rpay.decode("utf-8", "replace")
        sys.stdout.write(txt if txt.endswith("\n") else txt + "\n")
        ok_fb = (fl == 1 and "EL1 FB LOAD: OK" in txt and "passed=8/8" in txt and "el2_verify=MATCH" in txt)
        ok_mirage = (fl == 1 and "EL1 MIRAGE: OK" in txt)
        ok = ok_fb or ok_mirage
        if ok:
            kind = "MirageOS EL1" if ok_mirage else "EL1 FB"
            print(f"Wi-Fi {kind} ran ({nbytes} B) in {dt:.2f}s")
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
        fl, a0, _, rpay = client.rpc(WDEV_CMD_PING)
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
    else:
        print(f"Unsupported command in --wifi mode: {cmd}", file=sys.stderr)
        return 1


def run_self_test() -> int:
    sample = bytes((i * 37 + 13) & 0xFF for i in range(1200))
    digest = _fnv1a64(sample)
    wrapped = struct.pack("<QQQ40s", EL1_FB_MAGIC, len(sample), digest, b"\x00" * 40) + sample
    plen, ehash = parse_and_verify_el1_fb(wrapped)
    assert plen == len(sample) and ehash == digest
    chunks = chunk_el1_fb_stream(wrapped, 512)
    assert chunks[0].startswith(b"GF") and len(chunks[0]) == 512
    assert all(len(c) <= 512 for c in chunks)
    assert b"".join(chunks) == b"GF" + wrapped
    bad = bytearray(wrapped)
    bad[-1] ^= 0xFF
    failed = False
    try:
        parse_and_verify_el1_fb(bytes(bad))
    except ValueError:
        failed = True
    assert failed, "Corrupted SILOEL1F image must fail verification"
    tp = pack_tap_el1(168, 2890)
    assert len(tp) == 6 and tp[:2] == b"GT" and struct.unpack_from("<HH", tp, 2) == (168, 2890)
    sp = pack_scroll_el1(-300)
    assert len(sp) == 4 and sp[:2] == b"GS" and struct.unpack_from("<h", sp, 2)[0] == -300
    hdr20 = struct.pack(SDV1_HDR20_FMT, SDV1_MAGIC, 1, 0, 4, 1, 0, 0)
    assert wdev_auth64(0x0123456789ABCDEF, hdr20, b"PING") == QEMU_WDEV_AUTH_VECTOR
    pkt = wdev_pack_pkt(0x0123456789ABCDEF, 1, 0, 1, 10, 20, b"PING")
    ucmd, ufl, useq, ua0, ua1, upay = wdev_unpack_pkt(0x0123456789ABCDEF, pkt)
    assert (ucmd, ufl, useq, ua0, ua1, upay) == (1, 0, 1, 10, 20, b"PING")
    bad_pkt = bytearray(pkt)
    bad_pkt[-1] ^= 0x01
    tamper_rejected = False
    try:
        wdev_unpack_pkt(0x0123456789ABCDEF, bytes(bad_pkt))
    except ValueError:
        tamper_rejected = True
    assert tamper_rejected, "Tampered SDV1 packet must fail auth"
    fake_kern = bytearray(128)
    struct.pack_into("<I", fake_kern, 0x38, ARM64_IMAGE_MAGIC)
    kl, _ = parse_and_verify_kernel_image(bytes(fake_kern))
    assert kl == 128
    print("ALL silo_ctl.py --self-test checks PASSED! (SILOEL1F, FNV-1a64, 512B, GT/GS, SDV1 HMAC-MD5, kexec hdr)")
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


def main():
    argv = sys.argv[1:]
    wifi_ip = os.environ.get("SILO_WIFI_IP", "").strip()
    wifi_port = int(os.environ.get("SILO_WIFI_PORT", str(SDV1_DEFAULT_PORT)), 0)
    wifi_key_s = os.environ.get("SILO_WIFI_KEY", "").strip()
    wifi_iface = os.environ.get("SILO_WIFI_IFACE", "").strip()
    wifi_env_path = os.environ.get("SILO_WIFI_ENV", "").strip()

    cli_wifi_ip = None
    cli_wifi_port = None
    cli_wifi_key = None
    cli_wifi_iface = None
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
        elif tok == "--iface" and i + 1 < len(argv):
            cli_wifi_iface = argv[i + 1]
            i += 2
        elif tok == "--wifi-env" and i + 1 < len(argv):
            wifi_env_path = argv[i + 1]
            i += 2
        elif tok.startswith("--"):
            print(f"Unknown option: {tok}", file=sys.stderr)
            return 1
        else:
            break

    if wifi_env_path:
        ev = parse_wifi_env_file(wifi_env_path)
        wifi_ip = ev.get("SILO_WIFI_IP", wifi_ip)
        if "SILO_WIFI_PORT" in ev:
            wifi_port = int(ev["SILO_WIFI_PORT"], 0)
        wifi_key_s = ev.get("SILO_WIFI_KEY", wifi_key_s)
        wifi_iface = ev.get("SILO_WIFI_IFACE", wifi_iface)

    if cli_wifi_ip is not None:
        wifi_ip = cli_wifi_ip
    if cli_wifi_port is not None:
        wifi_port = cli_wifi_port
    if cli_wifi_key is not None:
        wifi_key_s = cli_wifi_key
    if cli_wifi_iface is not None:
        wifi_iface = cli_wifi_iface

    pos = argv[i:]
    cmd = pos[0] if pos else "log"
    args = pos[1:]
    if cmd == "--self-test":
        return run_self_test()

    if wifi_ip:
        if not wifi_key_s:
            print("ERROR: --wifi requires --key 0x<hex>, SILO_WIFI_KEY, or --wifi-env", file=sys.stderr)
            return 1
        key_u64 = int(wifi_key_s, 16) if not wifi_key_s.lower().startswith("0x") else int(wifi_key_s, 0)
        client = SiloWifiClient(wifi_ip, wifi_port, key_u64, iface=wifi_iface)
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
