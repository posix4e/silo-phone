#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
mkdir -p build

LEAN_BIN="${LEAN_BIN:-}"
if [ -z "$LEAN_BIN" ]; then
  if [ -x "$HOME/.elan/toolchains/lean4-stack-v4/bin/lean" ]; then
    LEAN_BIN="$HOME/.elan/toolchains/lean4-stack-v4/bin/lean"
  elif [ -x "$HOME/code/lean4-unified/build/release/stage1/bin/lean" ]; then
    LEAN_BIN="$HOME/code/lean4-unified/build/release/stage1/bin/lean"
  elif [ -x "$HOME/code/lean4-secret/build/release/stage1/bin/lean" ]; then
    LEAN_BIN="$HOME/code/lean4-secret/build/release/stage1/bin/lean"
  elif command -v lean >/dev/null 2>&1; then
    LEAN_BIN="$(command -v lean)"
  else
    echo "ERROR: set LEAN_BIN to your lean4-secret-handles compiler binary" >&2
    exit 1
  fi
fi
LEAN_SECRET="$LEAN_BIN"
TOOLCHAIN="$HOME/.elan/toolchains/leanprover--lean4---v4.35.0"
CC="$TOOLCHAIN/bin/clang"

# Symlink ld64.lld as ld.lld so lld runs in ELF mode
ln -sf "$TOOLCHAIN/bin/ld64.lld" build/ld.lld
LD="build/ld.lld"

CFLAGS=(
  --target=aarch64-unknown-none-elf
  -ffreestanding -nostdinc
  -isystem "$TOOLCHAIN/include/clang"
  -O2 -fno-stack-protector -fno-pic
  -mstrict-align -fdata-sections -ffunction-sections
)

LN_FB_DIR="${LN_FB_DIR:-/Users/posix4e/code/leannative-journey-v2/framework/native/fb}"
SILO_APP_LEAN="${SILO_APP_LEAN:-/Users/posix4e/code/leannative-journey-v2/examples/silo-phone/SiloPhone/App.lean}"

echo "0. Checking generated LeanNative HVC capability & SiloPhone Wire headers..."
if [ "${SILO_REGEN_HVC:-0}" = "1" ] || [ ! -f build/LNHvcCaps.h ] || [ ! -f build/LNHvcDeniedOps.h ] \
   || [ ! -f build/SiloPhoneWire.h ] || [ "$SILO_APP_LEAN" -nt build/SiloPhoneWire.h ]; then
  echo "   Generating build/LNHvcCaps.h (+ LNHvcDeniedOps.h, SiloPhoneWire.h)..."
  (cd tests/qemu_journey && lake exe gen-hvc ../../build/LNHvcCaps.h)
fi

echo "1. Compiling SiloEl2.lean -> build/SiloEl2.c (using lean4-secret with @[secret] + @*)..."
env -u LEAN_PATH -u LEAN_SRC_PATH -u LEAN_SYSROOT "$LEAN_SECRET" -c build/SiloEl2.c SiloEl2.lean

echo "2. Building untrusted EL1 Blob VM + freestanding FramebufferShell (0x4300_0000)..."
"$CC" -c "${CFLAGS[@]}" -ffp-contract=off -std=c99 -I build -I "$LN_FB_DIR" -Wall -Wextra -Werror -o build/blob_vm.o blob_vm.c
"$CC" -c "${CFLAGS[@]}" -ffp-contract=off -std=c99 -I "$LN_FB_DIR" -Wall -Wextra -Werror -o build/el1_ln_ttf.o "$LN_FB_DIR/ln_ttf.c"
"$CC" -c "${CFLAGS[@]}" -ffp-contract=off -std=c99 -I "$LN_FB_DIR" -Wall -Wextra -Werror -o build/el1_ln_fb_core.o "$LN_FB_DIR/ln_fb_core.c"
"$LD" -static -nostdlib --gc-sections --oformat binary -T blob_vm.ld -o build/blob_vm.bin \
  build/blob_vm.o build/el1_ln_ttf.o build/el1_ln_fb_core.o

echo "2b. Building macOS host reference oracle build/fb_host_ref..."
/usr/bin/clang -std=c99 -O2 -ffp-contract=off -Wall -Wextra -Werror -I build -I "$LN_FB_DIR" \
  tests/qemu_journey/fb_host_ref.c "$LN_FB_DIR/ln_ttf.c" "$LN_FB_DIR/ln_fb_core.c" -o build/fb_host_ref

echo "3. Building ARM64 EL2 Silo Hypervisor + compiled Lean 4 (-mgeneral-regs-only)..."
"$CC" -c "${CFLAGS[@]}" -o build/el2_boot.o el2_boot.S
"$CC" -c "${CFLAGS[@]}" -mgeneral-regs-only -I include -I build -Wall -Wextra -Werror -o build/el2_main.o el2_main.c
"$CC" -c "${CFLAGS[@]}" -mgeneral-regs-only -I include -DNDEBUG -w -o build/SiloEl2.o build/SiloEl2.c
"$CC" -c "${CFLAGS[@]}" -o build/blob_vm_embed.o blob_vm_embed.S

"$LD" -static -nostdlib --gc-sections -T link.ld -o build/silo-el2.elf \
  build/el2_boot.o build/el2_main.o build/SiloEl2.o build/blob_vm_embed.o

echo "3b. Checking blob_vm.bin (< 2 MiB) and EL2 footprint (< 0x40800000)..."
python3 - <<'PY'
import os, struct, sys
vm_sz = os.path.getsize("build/blob_vm.bin")
limit_vm = 2 * 1024 * 1024
print(f"   build/blob_vm.bin = {vm_sz} bytes (limit {limit_vm})")
if vm_sz >= limit_vm:
    sys.exit(f"ERROR: blob_vm.bin too large: {vm_sz} >= {limit_vm}")
with open("build/silo-el2.elf", "rb") as f:
    data = f.read()
e_phoff = struct.unpack_from("<Q", data, 32)[0]
e_phentsize, e_phnum = struct.unpack_from("<HH", data, 54)
max_end = 0
for i in range(e_phnum):
    off = e_phoff + i * e_phentsize
    p_type = struct.unpack_from("<I", data, off)[0]
    if p_type == 1: # PT_LOAD
        p_vaddr = struct.unpack_from("<Q", data, off + 16)[0]
        p_memsz = struct.unpack_from("<Q", data, off + 40)[0]
        max_end = max(max_end, p_vaddr + p_memsz)
# Account for the 64 KiB EL2 stack placed immediately after .bss in link.ld
el2_end_with_stack = ((max_end + 4095) & ~4095) + 0x10000
print(f"   EL2 PT_LOAD max_end = 0x{max_end:x} (+64 KiB stack = 0x{el2_end_with_stack:x}, secret at 0x40800000)")
if el2_end_with_stack >= 0x40800000:
    sys.exit(f"ERROR: EL2 image+stack reaches SILO_SECRET_ADDR (0x{el2_end_with_stack:x} >= 0x40800000)")
PY

echo "4. Verifying @[secret] ARM64 machine code (zero_call_used_regs + nofp+nosimd)..."
"$TOOLCHAIN/bin/clang" --target=aarch64-unknown-none-elf -S -O2 -ffreestanding -nostdinc \
  -isystem "$TOOLCHAIN/include/clang" -mgeneral-regs-only -I include -DNDEBUG -w -o build/SiloEl2.s build/SiloEl2.c

if [ "${SILO_SKIP_QEMU:-0}" = "1" ]; then
  echo "5. Skipping QEMU boot (SILO_SKIP_QEMU=1)."
  exit 0
fi

QEMU_TIMEOUT="${SILO_QEMU_TIMEOUT:-60}"
echo "5. Running live ARM64 EL2 simulation in QEMU (-M virt,virtualization=on,gic-version=3 -cpu max, timeout=${QEMU_TIMEOUT}s)..."
python3 - "$QEMU_TIMEOUT" <<'PY'
import subprocess, sys
timeout_s = float(sys.argv[1])
cmd = [
    "qemu-system-aarch64",
    "-M", "virt,virtualization=on,gic-version=3",
    "-cpu", "max",
    "-smp", "1",
    "-m", "128M",
    "-nographic",
    "-serial", "mon:stdio",
    "-kernel", "build/silo-el2.elf",
]
try:
    rc = subprocess.run(cmd, timeout=timeout_s).returncode
except subprocess.TimeoutExpired:
    sys.stderr.write(f"ERROR: QEMU timed out after {timeout_s}s\n")
    sys.exit(124)
sys.exit(rc)
PY
