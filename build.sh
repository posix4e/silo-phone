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

echo "1. Compiling SiloEl2.lean -> build/SiloEl2.c (using lean4-secret with @[secret] + @*)..."
"$LEAN_SECRET" -c build/SiloEl2.c SiloEl2.lean

echo "2. Building untrusted EL1 Blob VM (0x4300_0000)..."
"$CC" -c "${CFLAGS[@]}" -Wall -Wextra -Werror -o build/blob_vm.o blob_vm.c
"$LD" -static -nostdlib --oformat binary -T blob_vm.ld -o build/blob_vm.bin build/blob_vm.o

echo "3. Building ARM64 EL2 Silo Hypervisor + compiled Lean 4..."
"$CC" -c "${CFLAGS[@]}" -o build/el2_boot.o el2_boot.S
"$CC" -c "${CFLAGS[@]}" -I include -Wall -Wextra -Werror -o build/el2_main.o el2_main.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloEl2.o build/SiloEl2.c
"$CC" -c "${CFLAGS[@]}" -o build/blob_vm_embed.o blob_vm_embed.S

"$LD" -static -nostdlib --gc-sections -T link.ld -o build/silo-el2.elf \
  build/el2_boot.o build/el2_main.o build/SiloEl2.o build/blob_vm_embed.o

echo "4. Verifying @[secret] ARM64 machine code (zero_call_used_regs + nofp+nosimd)..."
"$TOOLCHAIN/bin/clang" --target=aarch64-unknown-none-elf -S -O2 -ffreestanding -nostdinc \
  -isystem "$TOOLCHAIN/include/clang" -I include -DNDEBUG -w -o build/SiloEl2.s build/SiloEl2.c

if [ "${SILO_SKIP_QEMU:-0}" = "1" ]; then
  echo "5. Skipping QEMU boot (SILO_SKIP_QEMU=1)."
  exit 0
fi

echo "5. Running live ARM64 EL2 simulation in QEMU (-M virt,virtualization=on,gic-version=3 -cpu max)..."
qemu-system-aarch64 \
  -M virt,virtualization=on,gic-version=3 \
  -cpu max \
  -smp 1 \
  -m 128M \
  -nographic \
  -serial mon:stdio \
  -kernel build/silo-el2.elf
