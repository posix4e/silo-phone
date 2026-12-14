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
  -O2 -fno-stack-protector -fpie
  -DSILO_DEBUG_CRASH_GUARD=${SILO_DEBUG_CRASH_GUARD:-1}
  -mstrict-align -fdata-sections -ffunction-sections
)

echo "1. Compiling Pure-Lean 4 drivers with lean4-secret-handles (45 drivers: SiloEl2, SiloGpio, SiloUfs, SiloUfsRead, SiloUfsScan, SiloExt4, SiloTouch, SiloAcpm, SiloUsb, SiloS2mpu, SiloPhoneUi, SiloShell, SiloKeyboard, SiloRadioUi, SiloCallUi, SiloHwDash, SiloHaptics, SiloAudio, SiloMic, SiloBeeper, SiloBeeperHttp, SiloXhci, SiloCamera, SiloCameraHw, SiloCameraCsis, SiloCameraSensor, SiloCameraDebayer, SiloCameraOps, SiloVault, SiloSecretStore, SiloNet, SiloSipPhone, SiloBluetooth, SiloNfcFp, SiloSensors, SiloWifiPcie, SiloWifiS2mpu, SiloWifiMsgBuf, SiloWifiFlow, SiloWifiNet, SiloModemPcie, SiloModemToc, SiloModemIpc, SiloModemBoot, SiloModemControl)..."
"$LEAN_UNIFIED" -c build/SiloEl2.c SiloEl2.lean
"$LEAN_UNIFIED" -c build/SiloGpio.c drivers/gpio/SiloGpio.lean
"$LEAN_UNIFIED" -c build/SiloUfs.c drivers/io/SiloUfs.lean
"$LEAN_UNIFIED" -c build/SiloUfsRead.c drivers/io/SiloUfsRead.lean
"$LEAN_UNIFIED" -c build/SiloUfsScan.c drivers/io/SiloUfsScan.lean
"$LEAN_UNIFIED" -c build/SiloExt4.c drivers/io/SiloExt4.lean
"$LEAN_UNIFIED" -c build/SiloTouch.c drivers/touch/SiloTouch.lean
"$LEAN_UNIFIED" -c build/SiloAcpm.c drivers/touch/SiloAcpm.lean
"$LEAN_UNIFIED" -c build/SiloUsb.c drivers/usb/SiloUsb.lean
"$LEAN_UNIFIED" -c build/SiloS2mpu.c drivers/security/SiloS2mpu.lean
"$LEAN_UNIFIED" -c build/SiloPhoneUi.c drivers/ui/SiloPhoneUi.lean
"$LEAN_UNIFIED" -c build/SiloShell.c drivers/ui/SiloShell.lean
"$LEAN_UNIFIED" -c build/SiloKeyboard.c drivers/ui/SiloKeyboard.lean
"$LEAN_UNIFIED" -c build/SiloRadioUi.c drivers/ui/SiloRadioUi.lean
"$LEAN_UNIFIED" -c build/SiloCallUi.c drivers/ui/SiloCallUi.lean
"$LEAN_UNIFIED" -c build/SiloHwDash.c drivers/ui/SiloHwDash.lean
"$LEAN_UNIFIED" -c build/SiloHaptics.c drivers/haptics/SiloHaptics.lean
"$LEAN_UNIFIED" -c build/SiloAudio.c drivers/audio/SiloAudio.lean
"$LEAN_UNIFIED" -c build/SiloMic.c drivers/audio/SiloMic.lean
"$LEAN_UNIFIED" -c build/SiloBeeper.c drivers/beeper/SiloBeeper.lean
"$LEAN_UNIFIED" -c build/SiloBeeperHttp.c drivers/beeper/SiloBeeperHttp.lean
"$LEAN_UNIFIED" -c build/SiloXhci.c drivers/xhci/SiloXhci.lean
"$LEAN_UNIFIED" -c build/SiloCamera.c drivers/camera/SiloCamera.lean
"$LEAN_UNIFIED" -c build/SiloCameraHw.c drivers/camera/SiloCameraHw.lean
"$LEAN_UNIFIED" -c build/SiloCameraCsis.c drivers/camera/SiloCameraCsis.lean
"$LEAN_UNIFIED" -c build/SiloCameraSensor.c drivers/camera/SiloCameraSensor.lean
"$LEAN_UNIFIED" -c build/SiloCameraDebayer.c drivers/camera/SiloCameraDebayer.lean
"$LEAN_UNIFIED" -c build/SiloCameraOps.c drivers/camera/SiloCameraOps.lean
"$LEAN_UNIFIED" -c build/SiloVault.c drivers/vault/SiloVault.lean
"$LEAN_UNIFIED" -c build/SiloSecretStore.c drivers/vault/SiloSecretStore.lean
"$LEAN_UNIFIED" -c build/SiloNet.c drivers/net/SiloNet.lean
"$LEAN_UNIFIED" -c build/SiloSipPhone.c drivers/phone/SiloSipPhone.lean
"$LEAN_UNIFIED" -c build/SiloBluetooth.c drivers/bt/SiloBluetooth.lean
"$LEAN_UNIFIED" -c build/SiloNfcFp.c drivers/nfc/SiloNfcFp.lean
"$LEAN_UNIFIED" -c build/SiloSensors.c drivers/sensors/SiloSensors.lean
"$LEAN_UNIFIED" -c build/SiloWifiPcie.c drivers/wifi/SiloWifiPcie.lean
"$LEAN_UNIFIED" -c build/SiloWifiS2mpu.c drivers/wifi/SiloWifiS2mpu.lean
"$LEAN_UNIFIED" -c build/SiloWifiMsgBuf.c drivers/wifi/SiloWifiMsgBuf.lean
"$LEAN_UNIFIED" -c build/SiloWifiFlow.c drivers/wifi/SiloWifiFlow.lean
"$LEAN_UNIFIED" -c build/SiloWifiNet.c drivers/wifi/SiloWifiNet.lean
"$LEAN_UNIFIED" -c build/SiloModemPcie.c drivers/modem/SiloModemPcie.lean
"$LEAN_UNIFIED" -c build/SiloModemToc.c drivers/modem/SiloModemToc.lean
"$LEAN_UNIFIED" -c build/SiloModemIpc.c drivers/modem/SiloModemIpc.lean
"$LEAN_UNIFIED" -c build/SiloModemBoot.c drivers/modem/SiloModemBoot.lean
"$LEAN_UNIFIED" -c build/SiloModemControl.c drivers/modem/SiloModemControl.lean

echo "2. Building position-independent EL1 Blob VM..."
"$CC" -c "${CFLAGS[@]}" -Wall -Wextra -Werror -o build/pixel_blob_vm.o pixel_blob_vm.c
"$LD" -static -nostdlib --gc-sections --oformat binary -T pixel_blob_vm.ld -o build/blob_vm.bin build/pixel_blob_vm.o

echo "3. Building position-independent ARM64 EL2 Silo Image..."
"$CC" -c "${CFLAGS[@]}" -o build/pixel_boot.o pixel_boot.S
"$CC" -c "${CFLAGS[@]}" -Wall -Wextra -Werror -o build/fdt.o fdt.c
"$CC" -c "${CFLAGS[@]}" -I include -Wall -Wextra -Werror -o build/pixel_main.o pixel_main.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloEl2.o build/SiloEl2.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloGpio.o build/SiloGpio.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloUfs.o build/SiloUfs.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloUfsRead.o build/SiloUfsRead.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloUfsScan.o build/SiloUfsScan.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloExt4.o build/SiloExt4.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloTouch.o build/SiloTouch.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloAcpm.o build/SiloAcpm.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloUsb.o build/SiloUsb.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloS2mpu.o build/SiloS2mpu.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloPhoneUi.o build/SiloPhoneUi.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloShell.o build/SiloShell.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloKeyboard.o build/SiloKeyboard.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloRadioUi.o build/SiloRadioUi.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloCallUi.o build/SiloCallUi.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloHwDash.o build/SiloHwDash.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloHaptics.o build/SiloHaptics.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloAudio.o build/SiloAudio.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloMic.o build/SiloMic.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloBeeper.o build/SiloBeeper.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloBeeperHttp.o build/SiloBeeperHttp.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloXhci.o build/SiloXhci.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloCamera.o build/SiloCamera.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloCameraHw.o build/SiloCameraHw.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloCameraCsis.o build/SiloCameraCsis.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloCameraSensor.o build/SiloCameraSensor.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloCameraDebayer.o build/SiloCameraDebayer.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloCameraOps.o build/SiloCameraOps.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloVault.o build/SiloVault.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloSecretStore.o build/SiloSecretStore.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloNet.o build/SiloNet.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloSipPhone.o build/SiloSipPhone.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloBluetooth.o build/SiloBluetooth.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloNfcFp.o build/SiloNfcFp.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloSensors.o build/SiloSensors.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloWifiPcie.o build/SiloWifiPcie.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloWifiS2mpu.o build/SiloWifiS2mpu.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloWifiMsgBuf.o build/SiloWifiMsgBuf.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloWifiFlow.o build/SiloWifiFlow.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloWifiNet.o build/SiloWifiNet.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloModemPcie.o build/SiloModemPcie.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloModemToc.o build/SiloModemToc.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloModemIpc.o build/SiloModemIpc.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloModemBoot.o build/SiloModemBoot.c
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloModemControl.o build/SiloModemControl.c
"$CC" -c "${CFLAGS[@]}" -o build/blob_vm_embed.o blob_vm_embed.S

"$LD" -pie -nostdlib --no-dynamic-linker --gc-sections --oformat binary -T pixel.ld \
  -o build/silo-pixel.Image \
  build/pixel_boot.o build/fdt.o build/pixel_main.o \
  build/SiloEl2.o build/SiloGpio.o build/SiloUfs.o build/SiloUfsRead.o build/SiloUfsScan.o build/SiloExt4.o build/SiloTouch.o \
  build/SiloAcpm.o build/SiloUsb.o build/SiloS2mpu.o build/SiloPhoneUi.o \
  build/SiloShell.o build/SiloKeyboard.o build/SiloRadioUi.o build/SiloCallUi.o build/SiloHwDash.o build/SiloHaptics.o build/SiloAudio.o build/SiloMic.o \
  build/SiloBeeper.o build/SiloBeeperHttp.o build/SiloXhci.o build/SiloCamera.o build/SiloCameraHw.o build/SiloCameraCsis.o build/SiloCameraSensor.o build/SiloCameraDebayer.o build/SiloCameraOps.o build/SiloVault.o build/SiloSecretStore.o build/SiloNet.o build/SiloSipPhone.o build/SiloBluetooth.o build/SiloNfcFp.o build/SiloSensors.o \
  build/SiloWifiPcie.o build/SiloWifiS2mpu.o build/SiloWifiMsgBuf.o build/SiloWifiFlow.o build/SiloWifiNet.o build/SiloModemPcie.o build/SiloModemToc.o build/SiloModemIpc.o build/SiloModemBoot.o build/SiloModemControl.o build/blob_vm_embed.o

echo "4. Packing Android Header v4 boot.img..."
python3 mkbootv4.py build/silo-pixel.Image build/silo-pixel-boot.img

if [ "${SILO_SKIP_QEMU:-0}" = "1" ]; then
  echo "5. Skipping QEMU boot (SILO_SKIP_QEMU=1)."
  exit 0
fi

echo "5. Pre-flight test: booting build/silo-pixel.Image in QEMU (with real FDT in x0)..."
qemu-system-aarch64 \
  -M virt,virtualization=on,gic-version=3 \
  -cpu max \
  -smp 1 \
  -m 256M \
  -nographic \
  -serial mon:stdio \
  -kernel build/silo-pixel.Image
