#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

LLVM_TC="${LLVM_TC:-$HOME/.elan/toolchains/leanprover--lean4---v4.35.0}"
CC="$LLVM_TC/bin/clang"
OBJDUMP="${OBJDUMP:-$(command -v llvm-objdump || command -v objdump)}"
mkdir -p build/phase3/wifi build/phase3/modem build/phase3/media
ln -sf "$LLVM_TC/bin/ld64.lld" build/ld.lld
LD="$PWD/build/ld.lld"

LN_DIR="${LN_DIR:-$HOME/code/leannative-journey-v2}"
LN_UK_DIR="${LN_UK_DIR:-$LN_DIR/framework/native/unikernel}"

if [ ! -x "$CC" ]; then
  echo "ERROR: Missing clang at $CC" >&2
  exit 1
fi
if [ ! -d "$LN_UK_DIR" ]; then
  echo "ERROR: Missing unikernel runtime dir at $LN_UK_DIR" >&2
  exit 1
fi

echo "1. Building SiloPlatform (root) + SiloGuestsRadioMedia (RadioGuest, MediaGuest)..."
lake build SiloPlatform
(cd SiloGuestsRadioMedia && lake build RadioGuest MediaGuest)

echo "2. Running Host Lean Unit Tests / KATs..."
(cd SiloGuestsRadioMedia && lake env lean --stdin <<'EOF'
import RadioGuest.Main
import MediaGuest.Main
#eval do
  let radioOk := RadioGuest.runHostKats
  let mediaOk :=
    MediaGuest.CameraSensorGuest.isAllowedCamI2cOp 3 0x1A &&
    !(MediaGuest.CameraSensorGuest.isAllowedCamI2cOp 3 0x75) &&
    (MediaGuest.CameraDebayerGuest.bayer2x2ToArgb 1023 0 0 0 0 0 == 0xFFFF0000) &&
    (MediaGuest.CameraDebayerGuest.aeStepPure 50 100 200 == 400)
  IO.println s!"HOST_TESTS: radio={radioOk} media={mediaOk}"
  if !radioOk || !mediaOk then
    throw (IO.userError "Host KATs failed")
EOF
)

COMMON_CFLAGS=(
  --target=aarch64-unknown-none-elf
  -ffreestanding -nostdinc
  -isystem "$LLVM_TC/include/clang"
  -ffp-contract=off -std=c99
  -fpie -fvisibility=hidden -fno-stack-protector
  -mstrict-align -fdata-sections -ffunction-sections
  -I "$ROOT_DIR/el1_winnow/include" -I "$LN_UK_DIR/include" -I "$LN_UK_DIR"
  -I "$ROOT_DIR/el1_guests"
)

RADIO_CFLAGS=(
  "${COMMON_CFLAGS[@]}"
  -Oz -mgeneral-regs-only -fno-vectorize -fno-slp-vectorize
)

MEDIA_CFLAGS=(
  "${COMMON_CFLAGS[@]}"
  -O2 -march=armv8-a+simd
)

build_one_guest() {
  local name="$1"
  local dir="$2"
  local app_id="$3"
  local uses="$4"
  local neon_mode="$5"
  shift 5
  local ir_files=("$@")

  local obj_dir="build/phase3/$name"
  local -a cflags
  if [ "$neon_mode" = "neon" ]; then
    cflags=("${MEDIA_CFLAGS[@]}")
  else
    cflags=("${RADIO_CFLAGS[@]}")
  fi

  echo "3[$name]. Compiling entry.S, shim.c, ln_unikernel_rt.c + Lean C IR..."
  "$CC" -c "${cflags[@]}" -o "$obj_dir/entry.o" "$dir/entry.S"
  "$CC" -c "${cflags[@]}" -Wall -Wextra -Werror -Wno-unused-parameter -o "$obj_dir/shim.o" "$dir/shim.c"
  "$CC" -c "${cflags[@]}" -Wall -Wextra -Werror -Wno-unused-parameter -DNDEBUG -o "$obj_dir/ln_unikernel_rt.o" "$LN_UK_DIR/ln_unikernel_rt.c"

  local objs=(
    "$obj_dir/entry.o"
    "$obj_dir/shim.o"
    "$obj_dir/ln_unikernel_rt.o"
  )

  for cfile in "${ir_files[@]}"; do
    local base
    base="$(echo "$cfile" | sed 's|.*/\.lake/build/ir/||; s|/|_|g; s|\.c$||')"
    "$CC" -c "${cflags[@]}" -DNDEBUG -w -o "$obj_dir/${base}.o" "$cfile"
    objs+=("$obj_dir/${base}.o")
  done

  local elf_out="build/guest_${name}.elf"
  local bin_out="build/guest_${name}.bin"
  local img_out="build/guest_${name}.img"

  "$LD" -pie -nostdlib --no-dynamic-linker --gc-sections \
    -T "$dir/guest.ld" -o "$elf_out" "${objs[@]}"
  "$LD" -pie -nostdlib --no-dynamic-linker --gc-sections \
    --oformat binary -T "$dir/guest.ld" -o "$bin_out" "${objs[@]}"

  python3 - "$elf_out" "$bin_out" "$name" "$neon_mode" <<'PY'
import struct, sys, os

elf_p, bin_p, name, neon_mode = sys.argv[1:5]
data = open(elf_p, "rb").read()
assert data[:4] == b"\x7fELF" and data[4] == 2 and data[5] == 1, f"{elf_p}: not ELF64 LE"

e_phoff, e_shoff = struct.unpack_from("<QQ", data, 32)
e_phentsize, e_phnum, e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHHHH", data, 54)

# 1. Audit W^X and 4 KiB alignment on all PT_LOAD segments
PT_LOAD = 1
PF_X, PF_W, PF_R = 1, 2, 4
load_segs = []
for i in range(e_phnum):
    p_type, p_flags, p_offset, p_vaddr, p_paddr, p_filesz, p_memsz, p_align = struct.unpack_from(
        "<IIQQQQQQ", data, e_phoff + i * e_phentsize
    )
    if p_type == PT_LOAD:
        if (p_flags & PF_W) and (p_flags & PF_X):
            sys.exit(f"{elf_p}: W^X violation on PT_LOAD[{i}] flags={p_flags:#x}")
        if (p_vaddr % 4096) != 0 or (p_offset % 4096) != 0:
            sys.exit(f"{elf_p}: PT_LOAD[{i}] not 4KiB aligned (vaddr={p_vaddr:#x}, off={p_offset:#x})")
        if p_align < 4096:
            sys.exit(f"{elf_p}: PT_LOAD[{i}] p_align={p_align} < 4096")
        load_segs.append((i, p_flags, p_vaddr, p_filesz, p_memsz))

if len(load_segs) < 2:
    sys.exit(f"{elf_p}: expected >=2 W^X PT_LOAD segments, got {len(load_segs)}")

# 2. Audit UNDEF == 0 and non_1027 == 0
secs = [struct.unpack_from("<IIQQQQIIQQ", data, e_shoff + i * e_shentsize) for i in range(e_shnum)]
undef = []
for s in secs:
    if s[1] == 2:  # SHT_SYMTAB
        stro = secs[s[6]][4]
        strsz = secs[s[6]][5]
        strtab = data[stro:stro + strsz]
        for o in range(s[4], s[4] + s[5], s[9]):
            st_name, st_info, _, st_shndx, _, _ = struct.unpack_from("<IBBHQQ", data, o)
            if o > s[4] and st_shndx == 0 and st_name != 0 and (st_info & 0xF) != 0:
                end = strtab.find(b"\x00", st_name)
                nm = strtab[st_name:end].decode("utf-8", "replace")
                if nm != "_GLOBAL_OFFSET_TABLE_":
                    undef.append(nm)

rela_cnt = non_1027 = 0
for s in secs:
    if s[1] == 4:  # SHT_RELA
        for o in range(s[4], s[4] + s[5], 24):
            _, r_info, _ = struct.unpack_from("<QQq", data, o)
            rela_cnt += 1
            if (r_info & 0xFFFFFFFF) != 1027:
                non_1027 += 1

bsz = os.path.getsize(bin_p)
seg_desc = ", ".join(
    f"seg{i}(flags={'R' if f&4 else ''}{'W' if f&2 else ''}{'X' if f&1 else ''},va=0x{v:x},fsz=0x{fs:x},msz=0x{ms:x})"
    for i, f, v, fs, ms in load_segs
)
print(f"   Audit[{name}]: UNDEF={len(undef)} rela={rela_cnt} non_1027={non_1027} bin={bsz:,} B | {seg_desc}")
if undef:
    sys.exit(f"{elf_p}: UNDEF symbols: {undef}")
if non_1027 != 0:
    sys.exit(f"{elf_p}: non_1027 relocations = {non_1027}")
PY

  if [ "$neon_mode" = "neon" ]; then
    "$OBJDUMP" -d "$elf_out" | grep -E "\b(tbl|st4|uaddlv|umull)\b" | head -n 5 || {
      echo "ERROR: $elf_out missing expected NEON instructions!" >&2
      exit 1
    }
  fi

  python3 tools/pack_silo_el1.py \
    --bin "$bin_out" \
    --elf "$elf_out" \
    --out "$img_out" \
    --app-id "$app_id" \
    --uses "$uses" \
    --max-bytes 2097152

  python3 - "$img_out" "$app_id" <<'PY'
import struct, sys

img_p, exp_app = sys.argv[1:3]
blob = open(img_p, "rb").read()
magic, plen, fhash, tag, man_off, man_len = struct.unpack_from("<QQQQII", blob, 0)
assert magic == 0x46314C454F4C4953, f"bad SILOEL1F magic: {magic:#x}"
payload = blob[64:]
assert len(payload) == plen
# Verify FNV-1a64
h = 14695981039346656037
for b in payload:
    h = ((h ^ b) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
assert h == fhash, f"FNV1a mismatch: {h:#x} != {fhash:#x}"
assert man_len >= 32 and man_off + man_len == plen
man = payload[man_off:man_off + man_len]
assert man[:8] == b"SLMN0001", "bad SLMN0001 magic"
ver, tot, cap_mask64, flags, app_len, tlv_cnt = struct.unpack_from("<IIQIHH", man, 8)
assert ver == 1 and tot == man_len
pos = 32
app_seen = None
uses_seen = []
for _ in range(tlv_cnt):
    ty, tlen = struct.unpack_from("<HH", man, pos)
    val = man[pos + 4:pos + 4 + tlen].decode("utf-8")
    pos += 4 + tlen
    if ty == 1:
        app_seen = val
    elif ty == 2:
        uses_seen.append(val)
assert pos == tot and app_seen == exp_app, f"app mismatch {app_seen} != {exp_app}"
print(f"   Manifest[{img_p}]: app={app_seen} capMask64=0x{cap_mask64:x} uses={uses_seen} fnv1a=OK")
PY
}

build_one_guest \
  wifi \
  "$ROOT_DIR/el1_guests/wifi" \
  "dev.silo.driver.wifi" \
  "key,random.bytes,clock.now" \
  "no-neon" \
  "$ROOT_DIR/.lake/build/ir/SiloPlatform/Types.c" \
  "$ROOT_DIR/SiloGuestsRadioMedia/.lake/build/ir/RadioGuest/WifiWpaGuest.c" \
  "$ROOT_DIR/SiloGuestsRadioMedia/.lake/build/ir/RadioGuest/WifiCtrlGuest.c"

build_one_guest \
  modem \
  "$ROOT_DIR/el1_guests/modem" \
  "dev.silo.driver.modem" \
  "random.bytes,clock.now" \
  "no-neon" \
  "$ROOT_DIR/.lake/build/ir/SiloPlatform/Types.c" \
  "$ROOT_DIR/SiloGuestsRadioMedia/.lake/build/ir/RadioGuest/ModemFsGuest.c" \
  "$ROOT_DIR/SiloGuestsRadioMedia/.lake/build/ir/RadioGuest/ModemCtrlGuest.c"

build_one_guest \
  media \
  "$ROOT_DIR/el1_guests/media" \
  "dev.silo.media" \
  "camera.*,fb.flip,clock.now" \
  "neon" \
  "$ROOT_DIR/.lake/build/ir/SiloPlatform/Types.c" \
  "$ROOT_DIR/SiloGuestsRadioMedia/.lake/build/ir/MediaGuest/CameraSensorGuest.c" \
  "$ROOT_DIR/SiloGuestsRadioMedia/.lake/build/ir/MediaGuest/CameraDebayerGuest.c" \
  "$ROOT_DIR/SiloGuestsRadioMedia/.lake/build/ir/MediaGuest/Main.c"

echo "ALL PHASE 3 GUEST IMAGES BUILT & AUDITED!"
