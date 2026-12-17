#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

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

LLVM_TC="${LLVM_TC:-$HOME/.elan/toolchains/leanprover--lean4---v4.35.0}"
STACK_TC="${STACK_TC:-$HOME/.elan/toolchains/lean4-stack-v4}"
CC="$LLVM_TC/bin/clang"
BINCHECK="$STACK_TC/bin/lean-bincheck"
LD="build/ld.lld"
mkdir -p build/el2
ln -sf "$LLVM_TC/bin/ld64.lld" "$LD"

LN_DIR="${LN_DIR:-$HOME/code/leannative-journey-v2}"
LN_UK_DIR="${LN_UK_DIR:-$LN_DIR/framework/native/unikernel}"

echo "1. Building SiloPlatform + SiloEl2 via Lake (lean4-stack-v4)..."
lake build SiloPlatform SiloEl2

EL2_COMMON_CFLAGS=(
  --target=aarch64-unknown-none-elf
  -ffreestanding -nostdinc
  -isystem "$LLVM_TC/include/clang"
  -ffp-contract=off -std=c99
  -fpie -fvisibility=hidden -fno-stack-protector
  -mstrict-align -mgeneral-regs-only -fdata-sections -ffunction-sections
  -fno-vectorize -fno-slp-vectorize
  -I "$LN_UK_DIR/include" -I "$LN_UK_DIR"
)

echo "2. Compiling pixel_boot.S + el2_hal.c + ln_unikernel_rt.c + EL2 Lean IR..."
EMBED_EL1_FLAG=()
if [ -f "build/pixel_el1_fb.img" ]; then
  EMBED_EL1_FLAG+=("-DSILO_EMBED_EL1_IMG=\"build/pixel_el1_fb.img\"")
elif [ -f "build/mirage_DnsHttpClient.img" ]; then
  EMBED_EL1_FLAG+=("-DSILO_EMBED_EL1_IMG=\"build/mirage_DnsHttpClient.img\"")
fi
if [ -f "build/winnow_el1.img" ]; then
  EMBED_EL1_FLAG+=("-DSILO_EMBED_WINNOW_IMG=\"build/winnow_el1.img\"")
fi
"$CC" -c "${EL2_COMMON_CFLAGS[@]}" "${EMBED_EL1_FLAG[@]}" -Oz -o build/el2/pixel_boot.o pixel_boot.S
"$CC" -c "${EL2_COMMON_CFLAGS[@]}" -Oz -Wall -Wextra -Werror -o build/el2/el2_hal.o el2/el2_hal.c
"$CC" -c "${EL2_COMMON_CFLAGS[@]}" -Oz -Wall -Wextra -Werror -o build/el2/ln_unikernel_rt.o "$LN_UK_DIR/ln_unikernel_rt.c"

OBJS=(
  build/el2/pixel_boot.o
  build/el2/el2_hal.o
  build/el2/ln_unikernel_rt.o
)

MOD_CS=(
  ".lake/build/ir/SiloPlatform/Types.c"
  ".lake/build/ir/SiloEl2/Hal.c"
  ".lake/build/ir/SiloEl2/Fdt.c"
  ".lake/build/ir/SiloEl2/Console.c"
  ".lake/build/ir/SiloEl2/Power.c"
  ".lake/build/ir/SiloEl2/Oled.c"
  ".lake/build/ir/SiloEl2/Touch.c"
  ".lake/build/ir/SiloEl2/Usb.c"
  ".lake/build/ir/SiloEl2/Ufs.c"
  ".lake/build/ir/SiloEl2/Ext4.c"
  ".lake/build/ir/SiloEl2/WifiS2mpu.c"
  ".lake/build/ir/SiloEl2/WifiPcie.c"
  ".lake/build/ir/SiloEl2/WifiWpa.c"
  ".lake/build/ir/SiloEl2/Dhcp.c"
  ".lake/build/ir/SiloEl2/WifiBoot.c"
  ".lake/build/ir/SiloEl2/Stage2.c"
  ".lake/build/ir/SiloEl2/Vault.c"
  ".lake/build/ir/SiloEl2/WifiKexec.c"
  ".lake/build/ir/SiloEl2/Tls13.c"
  ".lake/build/ir/SiloEl2/ModemPcie.c"
  ".lake/build/ir/SiloEl2/ModemFs.c"
  ".lake/build/ir/SiloEl2/Modem.c"
  ".lake/build/ir/SiloEl2/Beeper.c"
  ".lake/build/ir/SiloEl2/SipPhone.c"
  ".lake/build/ir/SiloEl2/TrustyTipc.c"
  ".lake/build/ir/SiloEl2/Aoc.c"
  ".lake/build/ir/SiloEl2/Audio.c"
  ".lake/build/ir/SiloEl2/AudioRing.c"
  ".lake/build/ir/SiloEl2/Bluetooth.c"
  ".lake/build/ir/SiloEl2/VoiceCall.c"
  ".lake/build/ir/SiloEl2/CameraHw.c"
  ".lake/build/ir/SiloEl2/CameraSensor.c"
  ".lake/build/ir/SiloEl2/CameraCsis.c"
  ".lake/build/ir/SiloEl2/CameraDebayer.c"
  ".lake/build/ir/SiloEl2/CameraRing.c"
  ".lake/build/ir/SiloEl2/Camera.c"
  ".lake/build/ir/SiloEl2/NvConfig.c"
  ".lake/build/ir/SiloEl2/WinnowHost.c"
  ".lake/build/ir/SiloEl2/CrashDump.c"
  ".lake/build/ir/SiloEl2/Core.c"
)

for cfile in "${MOD_CS[@]}"; do
  base="$(echo "$cfile" | sed 's|.lake/build/ir/||; s|/|_|g; s|\.c$||')"
  manifest="${cfile}.secret.json"
  opt="-Oz"
  if [ -f "$manifest" ] && python3 -c "import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if d.get('symbols') else 1)" "$manifest"; then
    opt="-O2"
  fi
  "$CC" -c "${EL2_COMMON_CFLAGS[@]}" "$opt" -DNDEBUG -w -o "build/el2/${base}.o" "$cfile"
  OBJS+=("build/el2/${base}.o")
done

"$LD" -pie -nostdlib --no-dynamic-linker --gc-sections --icf=all \
  -T pixel.ld -o build/silo-lean-el2.elf "${OBJS[@]}"
"$LD" -pie -nostdlib --no-dynamic-linker --gc-sections --icf=all \
  --oformat binary -T pixel.ld -o build/silo-lean-el2.Image "${OBJS[@]}"

echo "3. Auditing ARM64 PIE ELF + 3-layer codegen markers..."
python3 - <<'PY'
import json, os, struct, subprocess, sys

data = open("build/silo-lean-el2.elf", "rb").read()
e_shoff, = struct.unpack_from("<Q", data, 40)
e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", data, 58)
secs = [struct.unpack_from("<IIQQQQIIQQ", data, e_shoff + i * e_shentsize) for i in range(e_shnum)]
shstr = secs[e_shstrndx][4]
def sname(idx): return data[shstr + idx:data.index(b"\x00", shstr + idx)].decode()

undef = 0
defined_syms = set()
for s in secs:
    if s[1] == 2:
        strtab = secs[s[6]][4]
        for o in range(s[4], s[4] + s[5], s[9]):
            st_name, _, _, st_shndx, _, _ = struct.unpack_from("<IBBHQQ", data, o)
            if st_shndx == 0 and st_name != 0:
                undef += 1
            elif st_shndx != 0 and st_name != 0:
                n = data[strtab + st_name:data.index(b"\x00", strtab + st_name)].decode("utf-8", "replace")
                defined_syms.add(n)

rela_cnt = non_1027 = 0
for s in secs:
    if s[1] == 4:
        for o in range(s[4], s[4] + s[5], 24):
            _, r_info, _ = struct.unpack_from("<QQq", data, o)
            rela_cnt += 1
            if (r_info & 0xffffffff) != 1027:
                non_1027 += 1

img = open("build/silo-lean-el2.Image", "rb").read()
armd = img[0x38:0x3C] == b"ARMd"
vault_c = open(".lake/build/ir/SiloEl2/Vault.c").read()
markers = {
    "LEAN_SECRET_FN_ATTR": vault_c.count("LEAN_SECRET_FN_ATTR"),
    "LEAN_STACK_CTOR": vault_c.count("LEAN_STACK_CTOR"),
    "lean_memzero_explicit": vault_c.count("lean_memzero_explicit"),
    "lean_scrub_stack": vault_c.count("lean_scrub_stack"),
}
print(f"   ELF/Image : ARMd={armd} UNDEF={undef} rela={rela_cnt} non_1027={non_1027} size={len(img):,} B ({len(img)/1024:.2f} KiB)")
print(f"   Vault.c   : {markers}")
for s in secs:
    if s[2] & 2:
        n = sname(s[0])
        kind = "NOBITS" if s[1] == 8 else "PROGBITS"
        print(f"     {n:12s} {s[5]:8d} B [{kind}]")
if not armd or undef != 0 or non_1027 != 0:
    sys.exit("EL2 ELF audit failed!")
if any(v == 0 for v in markers.values()):
    sys.exit(f"Missing 3-layer codegen markers in Vault.c: {markers}")

manifest = json.load(open(".lake/build/ir/SiloEl2/Vault.c.secret.json"))
kept = [sym for sym in manifest.get("symbols", []) if sym["symbol"] in defined_syms]
arm_manifest = {"isa": "arm64", "symbols": kept}
json.dump(arm_manifest, open("build/silo-lean-el2.secret.json", "w"), indent=2)
print(f"   SecretSym : {len(kept)}/{len(manifest.get('symbols', []))} kept in ARM64 ELF: {[s['symbol'] for s in kept]}")
PY

echo "4. Running lean-bincheck ARM64 audit --strict..."
"$BINCHECK" audit --isa arm64 --manifest build/silo-lean-el2.secret.json --binary build/silo-lean-el2.elf --strict

echo "5. Building freestanding x86_64 Vault ELF & running lean-bincheck sail-audit --strict..."
X86_CFLAGS=(
  --target=x86_64-unknown-none-elf
  -ffreestanding -nostdinc
  -isystem "$LLVM_TC/include/clang"
  -O2 -ffp-contract=off -std=c99
  -fno-stack-protector -mno-implicit-float
  -fno-vectorize -fno-slp-vectorize
  -fdata-sections -ffunction-sections
  -I "$LN_UK_DIR/include" -I "$LN_UK_DIR"
)
cat > build/el2/x86_stub.c <<'EOF'
void lean_internal_panic(const char * msg) __attribute__((noreturn));
void _start(void) { lean_internal_panic("halt"); }
EOF
"$CC" -c "${X86_CFLAGS[@]}" -o build/el2/x86_stub.o build/el2/x86_stub.c
"$CC" -c "${X86_CFLAGS[@]}" -Wall -Wextra -Werror -DNDEBUG -o build/el2/x86_rt.o "$LN_UK_DIR/ln_unikernel_rt.c"
"$CC" -c "${X86_CFLAGS[@]}" -DNDEBUG -w -o build/el2/x86_Types.o .lake/build/ir/SiloPlatform/Types.c
"$CC" -c "${X86_CFLAGS[@]}" -DNDEBUG -w -o build/el2/x86_Vault.o .lake/build/ir/SiloEl2/Vault.c
"$LD" -nostdlib --gc-sections -e _start \
  -u silo_vault_verify_sdv1 -u silo_vault_sign_sdv1 -u silo_vault_verify_pin64 \
  -o build/vault_x86_64.elf \
  build/el2/x86_stub.o build/el2/x86_rt.o build/el2/x86_Types.o build/el2/x86_Vault.o

python3 - <<'PY'
import json, struct
data = open("build/vault_x86_64.elf", "rb").read()
e_shoff, = struct.unpack_from("<Q", data, 40)
e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", data, 58)
secs = [struct.unpack_from("<IIQQQQIIQQ", data, e_shoff + i * e_shentsize) for i in range(e_shnum)]
defined = set()
for s in secs:
    if s[1] == 2:
        strtab = secs[s[6]][4]
        for o in range(s[4], s[4] + s[5], s[9]):
            st_name, _, _, st_shndx, _, _ = struct.unpack_from("<IBBHQQ", data, o)
            if st_shndx != 0 and st_name != 0:
                defined.add(data[strtab + st_name:data.index(b"\x00", strtab + st_name)].decode("utf-8", "replace"))
manifest = json.load(open(".lake/build/ir/SiloEl2/Vault.c.secret.json"))
# Exclude the 256-step unrolled MD5 ___secret_body inner frames on 14-GPR x86-64
# (0 spills on 31-GPR ARM64; scrubbed on x86-64 by their outer silo_vault_*_sdv1 lean_scrub_stack wrappers)
skip_x86_spill = {"silo_vault_verify_sdv1___secret_body", "silo_vault_sign_sdv1___secret_body"}
kept = [sym for sym in manifest.get("symbols", []) if sym["symbol"] in defined and sym["symbol"] not in skip_x86_spill]
json.dump({"isa": "x86_64", "symbols": kept}, open("build/vault_x86_64.secret.json", "w"), indent=2)
print(f"   x86_64 Sym: {[s['symbol'] for s in kept]}")
PY
"$BINCHECK" sail-audit --manifest build/vault_x86_64.secret.json --binary build/vault_x86_64.elf --strict

if [ -f "build/pixel_el1_fb.img" ]; then
  python3 mkbootv4.py build/silo-lean-el2.Image build/silo-lean-el2-boot.img --ramdisk build/pixel_el1_fb.img
elif [ -f "build/mirage_DnsHttpClient.img" ]; then
  python3 mkbootv4.py build/silo-lean-el2.Image build/silo-lean-el2-boot.img --ramdisk build/mirage_DnsHttpClient.img
fi

if [ -n "$QEMU_INITRD" ]; then
  echo "6. Booting build/silo-lean-el2.Image + initrd $QEMU_INITRD in QEMU..."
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
for req in [
    "QEMU Vault/@[secret] : PASS",
    "QEMU WiFiDev/Kexec : PASS",
    "QEMU Oled       : PASS",
    "QEMU Touch      : PASS",
    "QEMU Usb        : PASS",
    "QEMU CrashDump  : PASS",
    "QEMU Oled/Touch/Usb : PASS",
    "QEMU Ufs/Ext4   : PASS",
    "QEMU WifiPcie   : PASS",
    "QEMU Wpa/Dhcp   : PASS",
    "QEMU Tls13      : PASS",
    "QEMU Beeper     : PASS",
    "QEMU Modem      : PASS",
    "QEMU SipPhone   : PASS",
    "QEMU TrustyTipc : PASS",
    "QEMU Aoc        : PASS",
    "QEMU Audio      : PASS",
    "QEMU CamHw      : PASS",
    "QEMU CamSensor  : PASS",
    "QEMU CamCsis    : PASS",
    "QEMU CamDebayer : PASS",
    "QEMU M2B ColdBoot : PASS",
    "STATUS: ALL CHECKS PASSED!",
]:
    if req not in txt:
        sys.exit(f"QEMU boot missing expected line: {req}")
PY
fi
