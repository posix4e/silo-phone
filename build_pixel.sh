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
  elif command -v lean >/dev/null 2>&1; then
    LEAN_BIN="$(command -v lean)"
  else
    echo "ERROR: set LEAN_BIN to your lean4-secret-handles compiler binary" >&2
    exit 1
  fi
fi
LEAN_UNIFIED="$LEAN_BIN"
TOOLCHAIN="$HOME/.elan/toolchains/leanprover--lean4---v4.35.0"
CC="$TOOLCHAIN/bin/clang"
ln -sf "$TOOLCHAIN/bin/ld64.lld" build/ld.lld
LD="build/ld.lld"

CFLAGS=(
  --target=aarch64-unknown-none-elf
  -ffreestanding -nostdinc
  -isystem "$TOOLCHAIN/include/clang"
  -Os -fno-stack-protector -fpie
  -DSILO_DEBUG_CRASH_GUARD=${SILO_DEBUG_CRASH_GUARD:-1}
  -mstrict-align -mgeneral-regs-only -fdata-sections -ffunction-sections
)

echo "0. Checking generated LeanNative HVC capability header..."
if [ "${SILO_REGEN_HVC:-0}" = "1" ] || [ ! -f build/LNHvcCaps.h ] || [ ! -f build/LNHvcDeniedOps.h ]; then
  echo "   Generating build/LNHvcCaps.h (+ LNHvcDeniedOps.h) from LeanNativeShell.HvcTable..."
  (cd tests/qemu_journey && lake exe gen-hvc ../../build/LNHvcCaps.h)
fi

echo "1. Compiling Pure-Lean 4 drivers with lean4-secret-handles (52 drivers: incremental, set FORCE_CLEAN=1 to rebuild all)..."
compile_lean() {
  local mod="$1" src="$2"
  if [ "${FORCE_CLEAN:-0}" = "1" ] || [ ! -f "build/${mod}.o" ] || [ "$src" -nt "build/${mod}.o" ] || [ "include/lean/lean.h" -nt "build/${mod}.o" ]; then
    echo "   [lean] ${mod}"
    env -u LEAN_PATH -u LEAN_SRC_PATH -u LEAN_SYSROOT "$LEAN_UNIFIED" -c "build/${mod}.c" "$src"
    "$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o "build/${mod}.o" "build/${mod}.c"
  fi
}

compile_lean SiloEl2 SiloEl2.lean
compile_lean SiloGpio drivers/gpio/SiloGpio.lean
compile_lean SiloUfs drivers/io/SiloUfs.lean
compile_lean SiloUfsRead drivers/io/SiloUfsRead.lean
compile_lean SiloUfsScan drivers/io/SiloUfsScan.lean
compile_lean SiloExt4 drivers/io/SiloExt4.lean
compile_lean SiloTouch drivers/touch/SiloTouch.lean
compile_lean SiloAcpm drivers/touch/SiloAcpm.lean
compile_lean SiloUsb drivers/usb/SiloUsb.lean
compile_lean SiloS2mpu drivers/security/SiloS2mpu.lean
compile_lean SiloSecElem drivers/security/SiloSecElem.lean
compile_lean SiloTrustyTipc drivers/security/SiloTrustyTipc.lean
compile_lean SiloQfs4008 drivers/security/SiloQfs4008.lean
compile_lean SiloShield drivers/security/SiloShield.lean
compile_lean SiloPhoneUi drivers/ui/SiloPhoneUi.lean
compile_lean SiloShell drivers/ui/SiloShell.lean
compile_lean SiloKeyboard drivers/ui/SiloKeyboard.lean
compile_lean SiloRadioUi drivers/ui/SiloRadioUi.lean
compile_lean SiloCallUi drivers/ui/SiloCallUi.lean
compile_lean SiloHwDash drivers/ui/SiloHwDash.lean
compile_lean SiloSettingsUi drivers/ui/SiloSettingsUi.lean
compile_lean SiloHaptics drivers/haptics/SiloHaptics.lean
compile_lean SiloAudio drivers/audio/SiloAudio.lean
compile_lean SiloMic drivers/audio/SiloMic.lean
compile_lean SiloBeeper drivers/beeper/SiloBeeper.lean
compile_lean SiloBeeperHttp drivers/beeper/SiloBeeperHttp.lean
compile_lean SiloXhci drivers/xhci/SiloXhci.lean
compile_lean SiloCamera drivers/camera/SiloCamera.lean
compile_lean SiloCameraHw drivers/camera/SiloCameraHw.lean
compile_lean SiloCameraCsis drivers/camera/SiloCameraCsis.lean
compile_lean SiloCameraSensor drivers/camera/SiloCameraSensor.lean
compile_lean SiloCameraDebayer drivers/camera/SiloCameraDebayer.lean
compile_lean SiloCameraOps drivers/camera/SiloCameraOps.lean
compile_lean SiloVault drivers/vault/SiloVault.lean
compile_lean SiloSecretStore drivers/vault/SiloSecretStore.lean
compile_lean SiloNet drivers/net/SiloNet.lean
compile_lean SiloTls13 drivers/net/SiloTls13.lean
compile_lean SiloSipPhone drivers/phone/SiloSipPhone.lean
compile_lean SiloBluetooth drivers/bt/SiloBluetooth.lean
compile_lean SiloNfcFp drivers/nfc/SiloNfcFp.lean
compile_lean SiloSensors drivers/sensors/SiloSensors.lean
compile_lean SiloWifiPcie drivers/wifi/SiloWifiPcie.lean
compile_lean SiloWifiS2mpu drivers/wifi/SiloWifiS2mpu.lean
compile_lean SiloWifiMsgBuf drivers/wifi/SiloWifiMsgBuf.lean
compile_lean SiloWifiFlow drivers/wifi/SiloWifiFlow.lean
compile_lean SiloWifiNet drivers/wifi/SiloWifiNet.lean
compile_lean SiloModemPcie drivers/modem/SiloModemPcie.lean
compile_lean SiloModemToc drivers/modem/SiloModemToc.lean
compile_lean SiloModemIpc drivers/modem/SiloModemIpc.lean
compile_lean SiloModemBoot drivers/modem/SiloModemBoot.lean
compile_lean SiloModemControl drivers/modem/SiloModemControl.lean
compile_lean SiloModemPktProc drivers/modem/SiloModemPktProc.lean

echo "2. Building position-independent EL1 Blob VM..."
"$CC" -c "${CFLAGS[@]}" -I build -Wall -Wextra -Werror -o build/pixel_blob_vm.o pixel_blob_vm.c
"$LD" -static -nostdlib --gc-sections --oformat binary -T pixel_blob_vm.ld -o build/blob_vm.bin build/pixel_blob_vm.o

echo "3. Building position-independent ARM64 EL2 Silo Image..."
"$CC" -c "${CFLAGS[@]}" -o build/pixel_boot.o pixel_boot.S
"$CC" -c "${CFLAGS[@]}" -Wall -Wextra -Werror -o build/fdt.o fdt.c
"$CC" -c "${CFLAGS[@]}" -I include -I build -Wall -Wextra -Werror -o build/pixel_main.o pixel_main.c
"$CC" -c "${CFLAGS[@]}" -o build/blob_vm_embed.o blob_vm_embed.S

"$LD" -pie -nostdlib --no-dynamic-linker --gc-sections --oformat binary -T pixel.ld \
  -o build/silo-pixel.Image \
  build/pixel_boot.o build/fdt.o build/pixel_main.o \
  build/SiloEl2.o build/SiloGpio.o build/SiloUfs.o build/SiloUfsRead.o build/SiloUfsScan.o build/SiloExt4.o build/SiloTouch.o \
  build/SiloAcpm.o build/SiloUsb.o build/SiloS2mpu.o build/SiloSecElem.o build/SiloTrustyTipc.o build/SiloQfs4008.o build/SiloShield.o build/SiloPhoneUi.o \
  build/SiloShell.o build/SiloKeyboard.o build/SiloRadioUi.o build/SiloCallUi.o build/SiloHwDash.o build/SiloSettingsUi.o build/SiloHaptics.o build/SiloAudio.o build/SiloMic.o \
  build/SiloBeeper.o build/SiloBeeperHttp.o build/SiloXhci.o build/SiloCamera.o build/SiloCameraHw.o build/SiloCameraCsis.o build/SiloCameraSensor.o build/SiloCameraDebayer.o build/SiloCameraOps.o build/SiloVault.o build/SiloSecretStore.o build/SiloNet.o build/SiloTls13.o build/SiloSipPhone.o build/SiloBluetooth.o build/SiloNfcFp.o build/SiloSensors.o \
  build/SiloWifiPcie.o build/SiloWifiS2mpu.o build/SiloWifiMsgBuf.o build/SiloWifiFlow.o build/SiloWifiNet.o build/SiloModemPcie.o build/SiloModemToc.o build/SiloModemIpc.o build/SiloModemBoot.o build/SiloModemControl.o build/SiloModemPktProc.o build/blob_vm_embed.o

echo "4. Packing Android Header v4 boot.img..."
python3 mkbootv4.py build/silo-pixel.Image build/silo-pixel-boot.img
python3 -c 'import os, struct, sys; b=open("build/silo-pixel.Image","rb").read(64); _,isz=struct.unpack_from("<QQ",b,8); bsz=os.path.getsize("build/silo-pixel-boot.img"); end_pa=0x80080000+isz; print(f"  Image footprint: boot.img={bsz} B (max 1048576 B), end_pa={hex(end_pa)}"); sys.exit(1 if bsz >= 1048576 else 0)'

if [ "${SILO_SKIP_QEMU:-0}" = "1" ]; then
  echo "5. Skipping QEMU boot (SILO_SKIP_QEMU=1)."
  exit 0
fi

PIXEL_QEMU_TIMEOUT="${SILO_QEMU_TIMEOUT:-60}"
echo "5. Pre-flight test: booting build/silo-pixel.Image in QEMU (with real FDT in x0, timeout=${PIXEL_QEMU_TIMEOUT}s)..."
python3 - "$PIXEL_QEMU_TIMEOUT" <<'PY'
import subprocess, sys
timeout_s = float(sys.argv[1])
cmd = [
    "qemu-system-aarch64",
    "-M", "virt,virtualization=on,gic-version=3",
    "-cpu", "max",
    "-smp", "1",
    "-m", "256M",
    "-nographic",
    "-serial", "mon:stdio",
    "-kernel", "build/silo-pixel.Image",
]
try:
    rc = subprocess.run(cmd, timeout=timeout_s).returncode
except subprocess.TimeoutExpired:
    sys.stderr.write(f"ERROR: Pixel QEMU pre-flight timed out after {timeout_s}s\n")
    sys.exit(124)
sys.exit(rc)
PY
