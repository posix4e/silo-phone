#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

QEMU_INITRD=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --qemu)
      QEMU_INITRD="${2:-}"
      if [ -z "$QEMU_INITRD" ]; then
        echo "Usage: $0 [--qemu <el1.img>]" >&2
        exit 1
      fi
      shift 2
      ;;
    *)
      echo "Unknown flag: $1" >&2
      exit 1
      ;;
  esac
done

LEAN_TC="${LEAN_TC:-$HOME/.elan/toolchains/lean4-stack-v4}"
LLVM_TC="${LLVM_TC:-$HOME/.elan/toolchains/leanprover--lean4---v4.35.0}"
LEAN="$LEAN_TC/bin/lean"
CC="$LLVM_TC/bin/clang"
LD="build/ld.lld"
mkdir -p build/el2
ln -sf "$LLVM_TC/bin/ld64.lld" "$LD"

LN_DIR="${LN_DIR:-$HOME/code/leannative-journey-v2}"
LN_UK_DIR="${LN_UK_DIR:-$LN_DIR/framework/native/unikernel}"

echo "1. Compiling Pure-Lean EL2 Core with lean4-stack-v4..."
MODS=(SiloHal SiloFdt SiloConsole SiloStage2 SiloWifiKexec SiloEl2Core)
for mod in "${MODS[@]}"; do
  LEAN_PATH="build/el2${LEAN_PATH:+:$LEAN_PATH}" "$LEAN" -R el2 \
    -o "build/el2/${mod}.olean" -c "build/el2/${mod}.c" "el2/${mod}.lean"
done

EL2_CFLAGS=(
  --target=aarch64-unknown-none-elf
  -ffreestanding -nostdinc
  -isystem "$LLVM_TC/include/clang"
  -Oz -ffp-contract=off -std=c99
  -fpie -fvisibility=hidden -fno-stack-protector
  -mstrict-align -mgeneral-regs-only -fdata-sections -ffunction-sections
  -I "$LN_UK_DIR/include" -I "$LN_UK_DIR" -I include
)

echo "2. Compiling pixel_boot.S + el2_hal.c + ln_unikernel_rt.c + EL2 Lean IR..."
"$CC" -c "${EL2_CFLAGS[@]}" -o build/el2/pixel_boot.o pixel_boot.S
"$CC" -c "${EL2_CFLAGS[@]}" -Wall -Wextra -Werror -o build/el2/el2_hal.o el2/el2_hal.c
"$CC" -c "${EL2_CFLAGS[@]}" -Wall -Wextra -Werror -o build/el2/ln_unikernel_rt.o "$LN_UK_DIR/ln_unikernel_rt.c"

OBJS=(
  build/el2/pixel_boot.o
  build/el2/el2_hal.o
  build/el2/ln_unikernel_rt.o
)
for mod in "${MODS[@]}"; do
  "$CC" -c "${EL2_CFLAGS[@]}" -DNDEBUG -w -o "build/el2/${mod}.o" "build/el2/${mod}.c"
  OBJS+=("build/el2/${mod}.o")
done

"$LD" -pie -nostdlib --no-dynamic-linker --gc-sections --icf=all \
  -T pixel.ld -o build/silo-lean-el2.elf "${OBJS[@]}"
"$LD" -pie -nostdlib --no-dynamic-linker --gc-sections --icf=all \
  --oformat binary -T pixel.ld -o build/silo-lean-el2.Image "${OBJS[@]}"

python3 - <<'PY'
import struct, sys, os

data = open("build/silo-lean-el2.elf", "rb").read()
e_shoff, = struct.unpack_from("<Q", data, 40)
e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", data, 58)
secs = [struct.unpack_from("<IIQQQQIIQQ", data, e_shoff + i * e_shentsize) for i in range(e_shnum)]
shstr = secs[e_shstrndx][4]
def sname(idx): return data[shstr + idx:data.index(b"\x00", shstr + idx)].decode()

undef = 0
for s in secs:
    if s[1] == 2:
        for o in range(s[4], s[4] + s[5], s[9]):
            st_name, st_info, st_other, st_shndx, st_val, st_sz = struct.unpack_from("<IBBHQQ", data, o)
            if st_shndx == 0 and st_name != 0:
                undef += 1

rela_cnt = 0
non_1027 = 0
for s in secs:
    if s[1] == 4:
        for o in range(s[4], s[4] + s[5], 24):
            _, r_info, _ = struct.unpack_from("<QQq", data, o)
            rela_cnt += 1
            if (r_info & 0xffffffff) != 1027:
                non_1027 += 1

img = open("build/silo-lean-el2.Image", "rb").read()
armd = img[0x38:0x3C] == b"ARMd"
hal_loc = sum(1 for _ in open("el2/el2_hal.c", "rb"))
lean_loc = sum(sum(1 for _ in open(f"el2/{m}.lean", "rb")) for m in ["SiloHal","SiloFdt","SiloConsole","SiloStage2","SiloWifiKexec","SiloEl2Core"])
print(f"3. Audit: ARMd={armd} UNDEF={undef} rela={rela_cnt} non_1027={non_1027} size={len(img):,} B ({len(img)/1024:.2f} KiB)")
print(f"   LOC  : el2_hal.c={hal_loc} C, el2/*.lean={lean_loc} Lean 4")
for s in secs:
    if s[2] & 2:
        n = sname(s[0])
        kind = "NOBITS" if s[1] == 8 else "PROGBITS"
        print(f"     {n:12s} {s[5]:8d} B [{kind}]")
if not armd or undef != 0 or non_1027 != 0:
    sys.exit("EL2 audit failed!")
PY

if [ -n "$QEMU_INITRD" ]; then
  echo "4. Booting build/silo-lean-el2.Image + initrd $QEMU_INITRD in QEMU..."
  python3 - "$QEMU_INITRD" <<'PY'
import select, subprocess, sys, time

img = sys.argv[1]
cmd = [
    "qemu-system-aarch64",
    "-M", "virt,virtualization=on",
    "-cpu", "cortex-a57",
    "-smp", "2",
    "-m", "512M",
    "-nographic",
    "-kernel", "build/silo-lean-el2.Image",
    "-initrd", img,
]
p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
buf = bytearray()
t0 = time.time()
try:
    while time.time() - t0 < 20.0:
        if select.select([p.stdout], [], [], 0.25)[0]:
            chunk = p.stdout.read1(4096)
            if not chunk:
                break
            buf.extend(chunk)
            txt = buf.decode("utf-8", "replace")
            if "STATUS: ALL CHECKS PASSED!" in txt or "UNEXPECTED TRAP" in txt:
                time.sleep(0.2)
                break
finally:
    p.kill()
    p.wait()
txt = buf.decode("utf-8", "replace")
print(txt)
if "STATUS: ALL CHECKS PASSED!" not in txt:
    sys.exit("QEMU boot did not reach STATUS: ALL CHECKS PASSED!")
PY
fi
