#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

LLVM_TC="${LLVM_TC:-$HOME/.elan/toolchains/leanprover--lean4---v4.35.0}"
LN_UK_DIR="${LN_UK_DIR:-$HOME/code/leannative-journey-v2/framework/native/unikernel}"
LN_FB_DIR="${LN_FB_DIR:-$HOME/code/leannative-journey-v2/framework/native/fb}"
MAILVAULT_DIR="${MAILVAULT_DIR:-/Users/posix4e/code/mailvault-v3}"
WINNOW_LEAN_DIR="${WINNOW_LEAN_DIR:-/Users/posix4e/code/winnow-lean}"

if [ ! -x "$LLVM_TC/bin/clang" ]; then
  echo "ERROR: Missing Lean 4 v4.35.0 clang at $LLVM_TC/bin/clang" >&2
  exit 1
fi
if [ ! -d "$LN_UK_DIR" ] || [ ! -d "$LN_FB_DIR" ]; then
  echo "ERROR: Missing leannative-journey-v2 framework directories ($LN_UK_DIR / $LN_FB_DIR)" >&2
  exit 1
fi
if [ ! -d "$MAILVAULT_DIR/lean/Vault" ] || [ ! -d "$MAILVAULT_DIR/app/App" ]; then
  echo "ERROR: Missing mailvault-v3 repository at $MAILVAULT_DIR" >&2
  exit 1
fi
if [ ! -d "$WINNOW_LEAN_DIR/Lean" ]; then
  echo "ERROR: Missing winnow-lean repository at $WINNOW_LEAN_DIR" >&2
  exit 1
fi

CC="$LLVM_TC/bin/clang"
mkdir -p build build/mailvault_el1_objs
ln -sf "$LLVM_TC/bin/ld64.lld" build/ld.lld
LD="$PWD/build/ld.lld"

echo "1. Building MailVaultEl1 Lean IR with leanprover/lean4:v4.35.0 (mailvault-v3 & winnow-lean read-only)..."
(cd el1_mailvault && lake build MailVaultEl1)

CFLAGS_BASE=(
  --target=aarch64-unknown-none-elf
  -ffreestanding -nostdinc
  -isystem "$LLVM_TC/include/clang"
  -ffp-contract=off -std=c99
  -fpie -fno-stack-protector -mstrict-align
  -fdata-sections -ffunction-sections
  -I "$PWD/el1_mailvault/include"
  -I "$PWD/el1_mailvault"
  -I "$PWD/el1_fb"
  -I "$LN_UK_DIR/include"
  -I "$LN_UK_DIR"
  -I "$LN_FB_DIR"
)
CFLAGS=("${CFLAGS_BASE[@]}" -O2)
CFLAGS_IR=("${CFLAGS_BASE[@]}" -Oz)

echo "2. Compiling MailVault EL1 runtime, Wire v3 serializer, framebuffer renderer, and Lean IR C objects..."
"$CC" -c "${CFLAGS[@]}" -o build/mailvault_el1_objs/mailvault_el1_entry.o el1_mailvault/mailvault_el1_entry.S
"$CC" -c "${CFLAGS[@]}" -Wall -Wextra -Wno-unused-parameter -DNDEBUG \
  -o build/mailvault_el1_objs/ln_unikernel_rt.o "$LN_UK_DIR/ln_unikernel_rt.c"
"$CC" -c "${CFLAGS[@]}" -Wall -Wextra -Wno-unused-parameter -DNDEBUG \
  -o build/mailvault_el1_objs/mv_wire.o el1_mailvault/mv_wire.c
"$CC" -c "${CFLAGS[@]}" -Wall -Wextra -Wno-unused-parameter -DNDEBUG \
  -o build/mailvault_el1_objs/mailvault_rt_extra.o el1_mailvault/mailvault_rt_extra.c
"$CC" -c "${CFLAGS[@]}" -Wall -Wextra -Wno-unused-parameter -DNDEBUG \
  -o build/mailvault_el1_objs/ln_ttf.o "$LN_FB_DIR/ln_ttf.c"
"$CC" -c "${CFLAGS[@]}" -Wall -Wextra -Wno-unused-parameter -DNDEBUG \
  -o build/mailvault_el1_objs/ln_fb_core.o "$LN_FB_DIR/ln_fb_core.c"
"$CC" -c "${CFLAGS[@]}" -Wall -Wextra -Wno-unused-parameter -DNDEBUG \
  -o build/mailvault_el1_objs/mailvault_el1_main.o el1_mailvault/mailvault_el1_main.c

LEAN_IR_DIR="$PWD/el1_mailvault/.lake/build/ir"
LEAN_OBJS=()
while IFS= read -r -d '' cfile; do
  rel="${cfile#$LEAN_IR_DIR/}"
  if [ "$rel" = "App/Perform.c" ] || [ "$rel" = "App/Project.c" ] || [ "$rel" = "App/Main.c" ] || \
     [[ "$rel" == Journeys* ]] || [ "$rel" = "LeanNative/Cli.c" ] || [ "$rel" = "LeanNative/CmdCli.c" ] || \
     [ "$rel" = "LeanNative/Selftest.c" ]; then
    continue
  fi
  obj="build/mailvault_el1_objs/ir_${rel//\//_}.o"
  if [ ! -f "$obj" ] || [ "$cfile" -nt "$obj" ] || [ "tools/build_mailvault_el1.sh" -nt "$obj" ]; then
    "$CC" -c "${CFLAGS_IR[@]}" -DNDEBUG -w -o "$obj" "$cfile"
  fi
  LEAN_OBJS+=("$obj")
done < <(find "$LEAN_IR_DIR" -name '*.c' -print0 | sort -z)

echo "3. Linking build/mailvault_el1.elf (PIE ARM64, --gc-sections, ${#LEAN_OBJS[@]} Lean IR objs)..."
"$LD" -pie -nostdlib --gc-sections -z notext -z noexecstack \
  -T el1_mailvault/mailvault_el1.ld \
  -o build/mailvault_el1.elf \
  build/mailvault_el1_objs/mailvault_el1_entry.o \
  build/mailvault_el1_objs/ln_unikernel_rt.o \
  build/mailvault_el1_objs/mv_wire.o \
  build/mailvault_el1_objs/mailvault_rt_extra.o \
  build/mailvault_el1_objs/ln_ttf.o \
  build/mailvault_el1_objs/ln_fb_core.o \
  build/mailvault_el1_objs/mailvault_el1_main.o \
  "${LEAN_OBJS[@]}"

python3 - <<'PY'
import struct, sys

data = open("build/mailvault_el1.elf", "rb").read()
e_shoff, = struct.unpack_from("<Q", data, 40)
e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", data, 58)
secs = [struct.unpack_from("<IIQQQQIIQQ", data, e_shoff + i * e_shentsize) for i in range(e_shnum)]

undef = 0
undef_names = []
rela_cnt = 0
non_1027 = 0
for s in secs:
    if s[1] in (2, 11):
        strtab = secs[s[6]][4]
        for o in range(s[4], s[4] + s[5], s[9]):
            st_name, st_info, _, st_shndx, _, _ = struct.unpack_from("<IBBHQQ", data, o)
            if st_shndx == 0 and st_name != 0:
                end = data.index(b"\x00", strtab + st_name)
                nm = data[strtab + st_name:end].decode("utf-8", "replace")
                if nm != "_GLOBAL_OFFSET_TABLE_":
                    undef += 1
                    undef_names.append(nm)
    if s[1] == 4:
        for o in range(s[4], s[4] + s[5], s[9]):
            _, r_info, _ = struct.unpack_from("<QQq", data, o)
            rela_cnt += 1
            if (r_info & 0xFFFFFFFF) != 1027:
                non_1027 += 1

print(f"MAILVAULT EL1 ELF check: UNDEF={undef} rela_count={rela_cnt} non_1027={non_1027}")
if undef:
    print("UNDEF symbols:", undef_names[:40])
if undef != 0 or non_1027 != 0:
    sys.exit("MAILVAULT EL1 ELF audit failed!")
PY

echo "4. Extracting build/mailvault_el1.bin & packing SILOEL1F + SILO_MANIFEST into build/mailvault_el1.img..."
"$LD" -pie -nostdlib --no-dynamic-linker --gc-sections --oformat binary \
  -T el1_mailvault/mailvault_el1.ld \
  -o build/mailvault_el1.bin \
  build/mailvault_el1_objs/mailvault_el1_entry.o \
  build/mailvault_el1_objs/ln_unikernel_rt.o \
  build/mailvault_el1_objs/mv_wire.o \
  build/mailvault_el1_objs/mailvault_rt_extra.o \
  build/mailvault_el1_objs/ln_ttf.o \
  build/mailvault_el1_objs/ln_fb_core.o \
  build/mailvault_el1_objs/mailvault_el1_main.o \
  "${LEAN_OBJS[@]}"

python3 tools/pack_silo_el1.py \
  --bin build/mailvault_el1.bin \
  --out build/mailvault_el1.img \
  --app-id nu.wuli.mailvault \
  --uses "key.*,keychain.*,http.*,random.bytes,clock.*,timezone" \
  --tag MVAULT01 \
  --max-bytes 12582912
