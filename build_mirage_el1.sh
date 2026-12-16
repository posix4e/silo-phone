#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "Usage: $0 <path/to/App.lean> [--name <name>] [--qemu]" >&2
  exit 1
fi

APP_LEAN="$1"
shift || true

NAME=""
RUN_QEMU=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --name)
      NAME="${2:-}"
      shift 2
      ;;
    --qemu)
      RUN_QEMU=1
      shift
      ;;
    *)
      echo "Unknown flag: $1" >&2
      exit 1
      ;;
  esac
done

if [ ! -f "$APP_LEAN" ]; then
  echo "Missing Lean source: $APP_LEAN" >&2
  exit 1
fi

BASE_MOD="$(basename "$APP_LEAN" .lean)"
if [ -z "$NAME" ]; then
  NAME="$BASE_MOD"
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

TOOLCHAIN="${TOOLCHAIN:-$HOME/.elan/toolchains/leanprover--lean4---v4.35.0}"
LEAN="$TOOLCHAIN/bin/lean"
CC="$TOOLCHAIN/bin/clang"
LD="build/ld.lld"
ln -sf "$TOOLCHAIN/bin/ld64.lld" "$LD"

LN_DIR="${LN_DIR:-$HOME/code/leannative-journey-v2}"
LN_UK_DIR="${LN_UK_DIR:-$LN_DIR/framework/native/unikernel}"

mkdir -p build/mirage

# 1. Compile Mirage.lean (and MirageNet.lean if present) -> build/mirage/*.{olean,c}
echo "1. Compiling mirage/Mirage.lean -> build/mirage/Mirage.{olean,c}..."
"$LEAN" -R mirage -o build/mirage/Mirage.olean -c build/mirage/Mirage.c mirage/Mirage.lean

EXTRA_MIRAGE_OBJS=()
if [ -f mirage/MirageNet.lean ] && [ "$BASE_MOD" != "MirageNet" ]; then
  echo "1b. Compiling mirage/MirageNet.lean -> build/mirage/MirageNet.{olean,c}..."
  LEAN_PATH="build/mirage${LEAN_PATH:+:$LEAN_PATH}" "$LEAN" -R mirage -o build/mirage/MirageNet.olean -c build/mirage/MirageNet.c mirage/MirageNet.lean
  EXTRA_MIRAGE_OBJS+=(build/mirage/MirageNet.o)
fi

# 2. Compile <App.lean> -> build/mirage/<Mod>.c
APP_DIR="$(cd "$(dirname "$APP_LEAN")" && pwd)"
APP_REL="$(basename "$APP_LEAN")"
APP_OUT_C="build/mirage/${NAME}.c"
echo "2. Compiling $APP_LEAN -> $APP_OUT_C..."
LEAN_PATH="build/mirage${LEAN_PATH:+:$LEAN_PATH}" "$LEAN" -R "$APP_DIR" -c "$APP_OUT_C" "$APP_LEAN"

# Extract exact `initialize_<Mod>(uint8_t builtin);` symbol from generated C (falls back to initialize_<BASE_MOD>)
INIT_SYM="$(grep -oE 'LEAN_EXPORT lean_object\* initialize_[A-Za-z0-9_]+\(uint8_t builtin' "$APP_OUT_C" | head -n1 | sed -E 's/.* (initialize_[A-Za-z0-9_]+)\(.*/\1/' || true)"
if [ -z "$INIT_SYM" ]; then
  INIT_SYM="initialize_${BASE_MOD}"
fi

INIT_GLUE_C="build/mirage/${NAME}_init.c"
cat > "$INIT_GLUE_C" <<EOF
#include "lean/lean.h"
extern lean_object * ${INIT_SYM}(uint8_t builtin);
LEAN_EXPORT lean_object * mirage_lean_init(uint8_t builtin) {
    return ${INIT_SYM}(builtin);
}
EOF

# 3. Compile freestanding PIE C & ASM objects at -Oz
EL1_MIRAGE_CFLAGS=(
  --target=aarch64-unknown-none-elf
  -ffreestanding -nostdinc
  -isystem "$TOOLCHAIN/include/clang"
  -Oz -ffp-contract=off -std=c99
  -fpie -fvisibility=hidden -fno-stack-protector
  -mstrict-align -mgeneral-regs-only -fdata-sections -ffunction-sections
  -I "$LN_UK_DIR/include" -I "$LN_UK_DIR"
)

echo "3. Compiling MirageOS EL1 runtime + app IR with -Oz..."
"$CC" -c "${EL1_MIRAGE_CFLAGS[@]}" -o build/mirage/ln_mirage_entry.o "$LN_UK_DIR/ln_mirage_entry.S"
"$CC" -c "${EL1_MIRAGE_CFLAGS[@]}" -Wall -Wextra -Werror -o build/mirage/ln_unikernel_rt.o "$LN_UK_DIR/ln_unikernel_rt.c"
"$CC" -c "${EL1_MIRAGE_CFLAGS[@]}" -Wall -Wextra -Werror -o build/mirage/ln_mirage_shim.o "$LN_UK_DIR/ln_mirage_shim.c"
"$CC" -c "${EL1_MIRAGE_CFLAGS[@]}" -DNDEBUG -w -o build/mirage/Mirage.o build/mirage/Mirage.c
if [ -f build/mirage/MirageNet.c ] && [ "$BASE_MOD" != "MirageNet" ]; then
  "$CC" -c "${EL1_MIRAGE_CFLAGS[@]}" -DNDEBUG -w -o build/mirage/MirageNet.o build/mirage/MirageNet.c
fi
"$CC" -c "${EL1_MIRAGE_CFLAGS[@]}" -DNDEBUG -w -o "build/mirage/${NAME}.o" "$APP_OUT_C"
"$CC" -c "${EL1_MIRAGE_CFLAGS[@]}" -Wall -Wextra -Werror -o "build/mirage/${NAME}_init.o" "$INIT_GLUE_C"

ELF_OUT="build/mirage_${NAME}.elf"
BIN_OUT="build/mirage_${NAME}.bin"
IMG_OUT="build/mirage_${NAME}.img"

"$LD" -pie -nostdlib --no-dynamic-linker --gc-sections --icf=all \
  -T "$LN_UK_DIR/ln_mirage.ld" \
  -o "$ELF_OUT" \
  build/mirage/ln_mirage_entry.o \
  build/mirage/ln_mirage_shim.o \
  build/mirage/ln_unikernel_rt.o \
  build/mirage/Mirage.o \
  ${EXTRA_MIRAGE_OBJS[@]+"${EXTRA_MIRAGE_OBJS[@]}"} \
  "build/mirage/${NAME}.o" \
  "build/mirage/${NAME}_init.o"

"$LD" -pie -nostdlib --no-dynamic-linker --gc-sections --icf=all --oformat binary \
  -T "$LN_UK_DIR/ln_mirage.ld" \
  -o "$BIN_OUT" \
  build/mirage/ln_mirage_entry.o \
  build/mirage/ln_mirage_shim.o \
  build/mirage/ln_unikernel_rt.o \
  build/mirage/Mirage.o \
  ${EXTRA_MIRAGE_OBJS[@]+"${EXTRA_MIRAGE_OBJS[@]}"} \
  "build/mirage/${NAME}.o" \
  "build/mirage/${NAME}_init.o"

# 4. Strict PIE relocation + section size audit
python3 - <<PY
import struct, sys, os

data = open("$ELF_OUT", "rb").read()
e_shoff, = struct.unpack_from("<Q", data, 40)
e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", data, 58)
secs = [struct.unpack_from("<IIQQQQIIQQ", data, e_shoff + i * e_shentsize) for i in range(e_shnum)]
shstr = secs[e_shstrndx][4]
def sname(idx):
    end = data.index(b"\x00", shstr + idx)
    return data[shstr + idx:end].decode("utf-8", "replace")

undef = 0
for s in secs:
    if s[1] == 2:
        strtab = secs[s[6]][4]
        for o in range(s[4], s[4] + s[5], s[9]):
            st_name, st_info, st_other, st_shndx, st_val, st_sz = struct.unpack_from("<IBBHQQ", data, o)
            if st_shndx == 0 and st_name != 0:
                undef += 1

rela_cnt = 0
non_1027 = 0
for s in secs:
    if s[1] == 4:
        for o in range(s[4], s[4] + s[5], 24):
            r_off, r_info, r_add = struct.unpack_from("<QQq", data, o)
            rela_cnt += 1
            if (r_info & 0xffffffff) != 1027:
                non_1027 += 1

bin_sz = os.path.getsize("$BIN_OUT")
print(f"AUDIT: UNDEF={undef} rela_count={rela_cnt} non_1027={non_1027} bin={bin_sz} B ({bin_sz/1024:.2f} KiB)")
for s in secs:
    if s[2] & 2:
        n = sname(s[0])
        kind = "NOBITS" if s[1] == 8 else "PROGBITS"
        print(f"  {n:12s} {s[5]:8d} B ({s[5]/1024:6.2f} KiB) [{kind}]")
if undef != 0 or non_1027 != 0:
    sys.exit("PIE audit failed!")
PY

python3 mkbootv4.py --wrap-el1-fb "$BIN_OUT" "$IMG_OUT"

if [ "$RUN_QEMU" -eq 1 ]; then
  if [ ! -f build/silo-pixel.Image ]; then
    echo "build/silo-pixel.Image missing; run ./build_pixel.sh first." >&2
    exit 1
  fi
  echo "5. Booting build/silo-pixel.Image + initrd $IMG_OUT in QEMU..."
  QEMU_LOG="$(mktemp)"
  python3 - "$IMG_OUT" "$QEMU_LOG" <<'PY'
import select, subprocess, sys, time

img, log_path = sys.argv[1], sys.argv[2]
cmd = [
    "qemu-system-aarch64",
    "-M", "virt,virtualization=on",
    "-cpu", "cortex-a57",
    "-smp", "2",
    "-m", "512M",
    "-nographic",
    "-kernel", "build/silo-pixel.Image",
    "-initrd", img,
]
p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
buf = bytearray()
t0 = time.time()
try:
    while time.time() - t0 < 20.0:
        if select.select([p.stdout], [], [], 0.25)[0]:
            chunk = p.stdout.read1(4096) if hasattr(p.stdout, "read1") else p.stdout.read(4096)
            if not chunk:
                break
            buf.extend(chunk)
            txt = buf.decode("utf-8", "replace")
            if "STATUS: ALL CHECKS PASSED!" in txt or "UNEXPECTED TRAP" in txt or "FATAL" in txt:
                time.sleep(0.2)
                break
finally:
    p.terminate()
    try:
        rem, _ = p.communicate(timeout=2)
        if rem:
            buf.extend(rem)
    except Exception:
        p.kill()

txt = buf.decode("utf-8", "replace")
open(log_path, "w").write(txt)
print(txt)
if "STATUS: ALL CHECKS PASSED!" not in txt:
    sys.exit("QEMU boot did not reach STATUS: ALL CHECKS PASSED!")
PY
  rm -f "$QEMU_LOG"
fi
