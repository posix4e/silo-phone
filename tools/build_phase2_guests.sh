#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

LLVM_TC="${LLVM_TC:-$HOME/.elan/toolchains/leanprover--lean4---v4.35.0}"
CC="$LLVM_TC/bin/clang"
LD="$ROOT_DIR/build/ld.lld"
mkdir -p build/phase2/net_tls build/phase2/voice
ln -sf "$LLVM_TC/bin/ld64.lld" "$LD"

LN_DIR="${LN_DIR:-$HOME/code/leannative-journey-v2}"
LN_UK_DIR="${LN_UK_DIR:-$LN_DIR/framework/native/unikernel}"

if [ ! -x "$CC" ] || [ ! -d "$LN_UK_DIR/include" ]; then
  echo "Missing LLVM toolchain ($CC) or leannative-journey-v2 unikernel runtime ($LN_UK_DIR)" >&2
  exit 1
fi

echo "1. Building SiloGuests (Common, NetGuest, VoiceGuest) via Lake..."
(cd "$ROOT_DIR/SiloGuests" && lake build Common NetGuest VoiceGuest)

CFLAGS=(
  --target=aarch64-unknown-none-elf
  -ffreestanding -nostdinc
  -isystem "$LLVM_TC/include/clang"
  -Oz -ffp-contract=off -std=c99
  -fpie -fvisibility=hidden -fno-stack-protector
  -mstrict-align -mgeneral-regs-only -fdata-sections -ffunction-sections
  -fno-vectorize -fno-slp-vectorize
  -I "$LN_UK_DIR/include" -I "$LN_UK_DIR"
)

audit_elf_and_img() {
  local elf_p="$1"
  local bin_p="$2"
  local img_p="$3"
  local expected_app="$4"
  python3 - "$elf_p" "$bin_p" "$img_p" "$expected_app" <<'PY'
import struct, sys, os

elf_p, bin_p, img_p, expected_app = sys.argv[1:5]
data = open(elf_p, "rb").read()
e_shoff, = struct.unpack_from("<Q", data, 40)
e_shentsize, e_shnum, _ = struct.unpack_from("<HHH", data, 58)
secs = [struct.unpack_from("<IIQQQQIIQQ", data, e_shoff + i * e_shentsize) for i in range(e_shnum)]

syms = {}
undef_names = []
for s in secs:
    if s[1] == 2:  # SHT_SYMTAB
        strtab = secs[s[6]]
        strbytes = data[strtab[4]:strtab[4] + strtab[5]]
        for o in range(s[4], s[4] + s[5], s[9]):
            st_name, st_info, _, st_shndx, st_value, _ = struct.unpack_from("<IBBHQQ", data, o)
            end = strbytes.find(b"\x00", st_name)
            name = strbytes[st_name:end].decode("utf-8", "replace") if end >= 0 else ""
            if st_shndx == 0 and st_name != 0:
                undef_names.append(name)
            elif name:
                syms[name] = st_value

req_syms = [
    "_el1_rx_start", "_el1_rx_end",
    "_el1_ro_start", "_el1_ro_end",
    "_el1_rw_start", "_el1_rw_end",
    "_el1_bss_start", "_el1_bss_end",
]
for rs in req_syms:
    if rs not in syms:
        sys.exit(f"Missing linker symbol {rs} in {elf_p}")

rx_s, rx_e = syms["_el1_rx_start"], syms["_el1_rx_end"]
ro_s, ro_e = syms["_el1_ro_start"], syms["_el1_ro_end"]
rw_s, rw_e = syms["_el1_rw_start"], syms["_el1_rw_end"]
bss_s, bss_e = syms["_el1_bss_start"], syms["_el1_bss_end"]

for label, val in [("rx_start", rx_s), ("rx_end", rx_e), ("ro_start", ro_s), ("ro_end", ro_e),
                   ("rw_start", rw_s), ("rw_end", rw_e), ("bss_end", bss_e)]:
    if val % 4096 != 0:
        sys.exit(f"W^X alignment violation in {elf_p}: {label}=0x{val:x} not 4KiB aligned")

if not (rx_s <= rx_e <= ro_s <= ro_e <= rw_s <= bss_s <= bss_e <= rw_e):
    sys.exit(f"Section order violation in {elf_p}: RX=[{rx_s:x},{rx_e:x}) RO=[{ro_s:x},{ro_e:x}) RW=[{rw_s:x},{rw_e:x})")

rela_cnt = non_1027 = ro_rx_relocs = 0
for s in secs:
    if s[1] == 4:  # SHT_RELA
        for o in range(s[4], s[4] + s[5], 24):
            r_off, r_info, _ = struct.unpack_from("<QQq", data, o)
            rela_cnt += 1
            if (r_info & 0xffffffff) != 1027:
                non_1027 += 1
            if not (rw_s <= r_off < rw_e):
                ro_rx_relocs += 1

img = open(img_p, "rb").read()
magic, pay_len, crc_stored, tag_val, man_off, man_len = struct.unpack_from("<QQQQII", img, 0)
if magic != 0x46314C454F4C4953:
    sys.exit(f"Bad SILOEL1F magic in {img_p}: 0x{magic:016x}")
payload = img[64:64 + pay_len]
if len(payload) != pay_len:
    sys.exit(f"Truncated payload in {img_p}")
h = 0xCBF29CE484222325
for b in payload:
    h ^= b
    h = (h * 1099511628211) & 0xFFFFFFFFFFFFFFFF
if h != crc_stored:
    sys.exit(f"FNV1a mismatch in {img_p}")
tlv = payload[man_off:man_off + man_len]
if man_len < 16 or tlv[:8] != b"SLMN0001":
    sys.exit(f"Invalid SILO_MANIFEST magic in {img_p}")
if expected_app.encode("utf-8") not in tlv:
    sys.exit(f"Manifest missing appId {expected_app} in {img_p}")

bsz = os.path.getsize(bin_p)
isz = os.path.getsize(img_p)
print(
    f"Audit {img_p}: UNDEF={len(undef_names)} rela={rela_cnt} non_1027={non_1027} "
    f"wx_bad_reloc={ro_rx_relocs} RX=[0x{rx_s:x}..0x{rx_e:x}) RO=[0x{ro_s:x}..0x{ro_e:x}) "
    f"RW=[0x{rw_s:x}..0x{rw_e:x}) bin={bsz:,} B img={isz:,} B manifest={man_len} B"
)
if undef_names:
    sys.exit(f"Undefined symbols in {elf_p}: {undef_names[:10]}")
if non_1027 != 0 or ro_rx_relocs != 0:
    sys.exit(f"Relocation audit failed in {elf_p}")
PY
}

build_guest() {
  local name="$1"
  local guest_dir="$2"
  local app_id="$3"
  local uses="$4"
  shift 4
  local mod_cs=("$@")

  local obj_dir="build/phase2/${name}"
  echo "2. Compiling ${name} EL1 entry, runtime, shim, and Lean C IR..."
  "$CC" -c "${CFLAGS[@]}" -o "${obj_dir}/entry.o" "${guest_dir}/entry.S"
  "$CC" -c "${CFLAGS[@]}" -Wall -Wextra -Werror -o "${obj_dir}/ln_unikernel_rt.o" "$LN_UK_DIR/ln_unikernel_rt.c"
  "$CC" -c "${CFLAGS[@]}" -Wall -Wextra -Werror -o "${obj_dir}/shim.o" "${guest_dir}/shim.c"

  local objs=(
    "${obj_dir}/entry.o"
    "${obj_dir}/shim.o"
    "${obj_dir}/ln_unikernel_rt.o"
  )
  for cfile in "${mod_cs[@]}"; do
    local base
    base="$(echo "$cfile" | sed 's|.*build/ir/||; s|/|_|g; s|\.c$||')"
    "$CC" -c "${CFLAGS[@]}" -DNDEBUG -w -o "${obj_dir}/${base}.o" "$cfile"
    objs+=("${obj_dir}/${base}.o")
  done

  local elf_out="build/guest_${name}.elf"
  local bin_out="build/guest_${name}.bin"
  local img_out="build/guest_${name}.img"

  "$LD" -pie -nostdlib --no-dynamic-linker --gc-sections --icf=all \
    -T "${guest_dir}/guest.ld" -o "$elf_out" "${objs[@]}"
  "$LD" -pie -nostdlib --no-dynamic-linker --gc-sections --icf=all \
    --oformat binary -T "${guest_dir}/guest.ld" -o "$bin_out" "${objs[@]}"

  python3 "$ROOT_DIR/tools/pack_silo_el1.py" \
    --bin "$bin_out" \
    --elf "$elf_out" \
    --out "$img_out" \
    --app-id "$app_id" \
    --uses "$uses"

  audit_elf_and_img "$elf_out" "$bin_out" "$img_out" "$app_id"
}

NET_MODS=(
  ".lake/build/ir/SiloPlatform/Types.c"
  "SiloGuests/.lake/build/ir/Common/ServiceAbi.c"
  "SiloGuests/.lake/build/ir/NetGuest/NetStack.c"
  "SiloGuests/.lake/build/ir/NetGuest/DhcpClient.c"
  "SiloGuests/.lake/build/ir/NetGuest/Tls13Client.c"
  "SiloGuests/.lake/build/ir/NetGuest/TlsProxy.c"
  "SiloGuests/.lake/build/ir/NetGuest/BeeperClient.c"
  "SiloGuests/.lake/build/ir/NetGuest/Main.c"
)

VOICE_MODS=(
  ".lake/build/ir/SiloPlatform/Types.c"
  "SiloGuests/.lake/build/ir/Common/ServiceAbi.c"
  "SiloGuests/.lake/build/ir/VoiceGuest/SipClient.c"
  "SiloGuests/.lake/build/ir/VoiceGuest/VoicePump.c"
  "SiloGuests/.lake/build/ir/VoiceGuest/Main.c"
)

build_guest "net_tls" "el1_guests/net_tls" "dev.silo.netguest" "random.bytes,clock.*,key.*,keychain.*" "${NET_MODS[@]}"
build_guest "voice" "el1_guests/voice" "dev.silo.voiceguest" "random.bytes,clock.*,audio.*" "${VOICE_MODS[@]}"
echo "PHASE 2 EL1 GUEST BUILD & W^X AUDIT COMPLETE!"
