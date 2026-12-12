#!/usr/bin/env python3
"""Pack a raw ARM64 Linux Image into an Android Boot Image Header v4 (4096-byte page size)."""
import struct
import sys
from pathlib import Path

PAGE_SIZE = 4096
HEADER_SIZE_V4 = 1584  # boot_img_hdr_v4

def align_page(data: bytes) -> bytes:
    rem = len(data) % PAGE_SIZE
    return data if rem == 0 else data + b"\x00" * (PAGE_SIZE - rem)

def main() -> None:
    if len(sys.argv) != 3:
        sys.exit("usage: mkbootv4.py <kernel.Image> <out-boot.img>")
    kernel = Path(sys.argv[1]).read_bytes()
    if len(kernel) < 64 or kernel[0x38:0x3C] != b"ARMd":
        sys.exit("error: input is missing ARM64 Image magic 'ARMd' at offset 0x38")

    # struct boot_img_hdr_v4 (1584 bytes packed):
    #   8s magic, I kernel_size, I ramdisk_size, I os_version, I header_size,
    #   4I reserved, I header_version, 1536s cmdline, I signature_size
    hdr = struct.pack(
        "<8sIIII4II1536sI",
        b"ANDROID!",
        len(kernel),
        0,                  # ramdisk_size
        0,                  # os_version (0 for GKI v4)
        HEADER_SIZE_V4,     # header_size = 1584
        0, 0, 0, 0,         # reserved[4]
        4,                  # header_version = 4
        b"",                # cmdline
        0,                  # signature_size
    )
    assert len(hdr) == HEADER_SIZE_V4

    boot_img = align_page(hdr) + align_page(kernel)
    Path(sys.argv[2]).write_bytes(boot_img)
    print(f"Wrote {sys.argv[2]} ({len(boot_img)} bytes; kernel={len(kernel)} bytes, header v4)")

if __name__ == "__main__":
    main()
