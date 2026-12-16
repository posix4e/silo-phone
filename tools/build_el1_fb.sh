#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p build

TOOLCHAIN="$HOME/.elan/toolchains/leanprover--lean4---v4.35.0"
CC="$TOOLCHAIN/bin/clang"
ln -sf "$TOOLCHAIN/bin/ld64.lld" build/ld.lld
LD="build/ld.lld"
LN_FB_DIR="${LN_FB_DIR:-$HOME/code/leannative-journey-v2/framework/native/fb}"

EL1_FB_CFLAGS=(
  --target=aarch64-unknown-none-elf
  -ffreestanding -nostdinc
  -isystem "$TOOLCHAIN/include/clang"
  -O2 -ffp-contract=off -std=c99 -fpie -fno-stack-protector
  -mstrict-align -fdata-sections -ffunction-sections
)

echo "Building PIE EL1 FramebufferShell + OFL fonts (build/pixel_el1_fb.img)..."
"$CC" -c "${EL1_FB_CFLAGS[@]}" -o build/pixel_el1_fb_entry.o el1_fb/pixel_el1_fb_entry.S
"$CC" -c "${EL1_FB_CFLAGS[@]}" -I build -I "$LN_FB_DIR" -Wall -Wextra -Werror -o build/pixel_el1_fb.o el1_fb/pixel_el1_fb.c
"$CC" -c "${EL1_FB_CFLAGS[@]}" -I "$LN_FB_DIR" -Wall -Wextra -Werror -o build/pixel_el1_ln_ttf.o "$LN_FB_DIR/ln_ttf.c"
"$CC" -c "${EL1_FB_CFLAGS[@]}" -I "$LN_FB_DIR" -Wall -Wextra -Werror -o build/pixel_el1_ln_fb_core.o "$LN_FB_DIR/ln_fb_core.c"

"$LD" -pie -nostdlib --no-dynamic-linker --gc-sections -T el1_fb/pixel_el1_fb.ld \
  -o build/pixel_el1_fb.elf \
  build/pixel_el1_fb_entry.o build/pixel_el1_fb.o build/pixel_el1_ln_ttf.o build/pixel_el1_ln_fb_core.o

python3 - <<'PY'
import struct, sys
data = open("build/pixel_el1_fb.elf", "rb").read()
assert data[:4] == b"\x7fELF" and data[4] == 2 and data[5] == 1, "bad ELF64 LE"
e_shoff, = struct.unpack_from("<Q", data, 40)
e_shentsize, e_shnum = struct.unpack_from("<HH", data, 58)
undef = []
rela_cnt = 0
bad_rel = []
syms = []
strtab = b""
for i in range(e_shnum):
    off = e_shoff + i * e_shentsize
    sh_name, sh_type, _, _, sh_off, sh_sz, sh_link, _, _, sh_entsize = struct.unpack_from("<IIQQQQIIQQ", data, off)
    if sh_type == 2:  # SHT_SYMTAB
        sym_off, sym_sz, str_idx = sh_off, sh_sz, sh_link
        stro = e_shoff + str_idx * e_shentsize
        str_off, str_sz = struct.unpack_from("<QQ", data, stro + 24)
        strtab = data[str_off:str_off + str_sz]
        for j in range(0, sym_sz, 24):
            st_name, st_info, _, st_shndx, st_val, _ = struct.unpack_from("<IBBHQQ", data, sym_off + j)
            if j > 0 and st_shndx == 0 and (st_info & 0xF) != 0:
                end = strtab.find(b"\x00", st_name)
                undef.append(strtab[st_name:end].decode("utf-8", "replace"))
    elif sh_type == 4:  # SHT_RELA
        for j in range(0, sh_sz, 24):
            _, r_info, _ = struct.unpack_from("<QQq", data, sh_off + j)
            rtype = r_info & 0xFFFFFFFF
            rela_cnt += 1
            if rtype != 1027:
                bad_rel.append(rtype)
print(f"EL1 FB ELF check: UNDEF={len(undef)} rela_count={rela_cnt} non_1027={len(bad_rel)}")
if undef or bad_rel:
    sys.stderr.write(f"ERROR: EL1 FB ELF failed check: undef={undef} bad_rel={bad_rel}\n")
    sys.exit(1)
PY

"$LD" -pie -nostdlib --no-dynamic-linker --gc-sections --oformat binary -T el1_fb/pixel_el1_fb.ld \
  -o build/pixel_el1_fb.bin \
  build/pixel_el1_fb_entry.o build/pixel_el1_fb.o build/pixel_el1_ln_ttf.o build/pixel_el1_ln_fb_core.o

python3 - <<'PY'
import struct
payload = open("build/pixel_el1_fb.bin", "rb").read()
h = 14695981039346656037
mask = 0xFFFFFFFFFFFFFFFF
for b in payload:
    h ^= b
    h = (h * 1099511628211) & mask
hdr = struct.pack("<QQQ40s", 0x46314C454F4C4953, len(payload), h, b"\x00" * 40)
out = hdr + payload
open("build/pixel_el1_fb.img", "wb").write(out)
print(f"Wrote build/pixel_el1_fb.img ({len(out)} bytes; el1_fb={len(payload)} bytes, fnv1a64=0x{h:016x})")
PY
