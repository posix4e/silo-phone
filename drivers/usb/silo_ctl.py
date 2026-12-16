#!/usr/bin/env python3
"""Hands-free Silo EL2 USB-C controller (macOS libusb via ctypes, zero pip deps).
Commands:
  log                Connect to 18d1:5110, send 'P', print full boot + probe log.
  send <str>         Send raw ASCII command char(s) over 18d1:5110 and print response.
  faults [--log F]   Send 'E' over USB-C, dump Crash Guard fault registry (optional JSONL log).
  fault-test         Send '!' over USB-C and verify live recoverable EL2 Crash Guard trap.
  reboot-fb          Send 'F' over USB-C and wait until fastboot detects the device.
  dialer             Send 'U' over USB-C to toggle Console <-> Pure-Lean Phone Dialer UI.
  cell-up [--timeout S]  Send 'D' over USB-C and stream standalone LTE bring-up + ping/DNS.
  load-el1-fb [path] Stream wrapped SILOEL1F app over USB-C ("GF") into disjoint 32 MiB EL1 cage and run.
  tap-el1 <x> <y>    Send live tap ("GT" + u16 LE x, y) to interactive EL1 SiloPhone UI.
  scroll-el1 <dy>    Send live scroll ("GS" + i16 LE dy) to interactive EL1 SiloPhone UI.
  --self-test        Offline unit test for SILOEL1F header parsing, FNV-1a64, 512 B chunking, GT/GS packing.
  deploy             If running Silo EL2, send 'F' -> wait for fastboot -> RAM-boot image -> wait for 18d1:5110 -> print full boot log!
"""
import ctypes, json, os, struct, subprocess, sys, time

EL1_FB_MAGIC = 0x46314C454F4C4953
EL1_FB_HDR_SIZE = 64
EL1_FB_MAX_LEN = 0x00200000
DEFAULT_EL1_FB_IMG = os.path.normpath(
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "build", "pixel_el1_fb.img")
)
EXPECTED_PARITY_STR = "fb=0xc3acec6511402486 owner=0xac49e30eed757a05 nodes=32 glyphs=343 issues=0"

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
    print("ALL silo_ctl.py --self-test checks PASSED! (SILOEL1F parse, FNV-1a64, 512B chunking, GT/GS)")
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
    cmd = sys.argv[1] if len(sys.argv) > 1 else "log"
    if cmd == "--self-test":
        return run_self_test()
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
