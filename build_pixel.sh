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

LN_DIR="${LN_DIR:-$HOME/code/leannative-journey-v2}"
LN_FB_DIR="${LN_FB_DIR:-$LN_DIR/framework/native/fb}"
LN_UK_DIR="${LN_UK_DIR:-$LN_DIR/framework/native/unikernel}"
SILO_APP_LEAN="${SILO_APP_LEAN:-$LN_DIR/examples/silo-phone/SiloPhone/App.lean}"

echo "0. Checking generated LeanNative HVC capability & SiloPhone Wire headers..."
if [ "${SILO_REGEN_HVC:-0}" = "1" ] || [ ! -f build/LNHvcCaps.h ] || [ ! -f build/LNHvcDeniedOps.h ] \
   || [ ! -f build/SiloPhoneWire.h ] || [ "$SILO_APP_LEAN" -nt build/SiloPhoneWire.h ]; then
  echo "   Generating build/LNHvcCaps.h (+ LNHvcDeniedOps.h, SiloPhoneWire.h)..."
  (cd tests/qemu_journey && lake exe gen-hvc ../../build/LNHvcCaps.h)
fi

echo "1. Compiling Pure-Lean 4 drivers with lean4-secret-handles (53 drivers: incremental, set FORCE_CLEAN=1 to rebuild all)..."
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
compile_lean SiloTouchFocal drivers/touch/SiloTouchFocal.lean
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

echo "2. Building position-independent EL1 Blob VM (embedded fallback)..."
"$CC" -c "${CFLAGS[@]}" -I build -Wall -Wextra -Werror -o build/pixel_blob_vm.o pixel_blob_vm.c
"$LD" -static -nostdlib --gc-sections --oformat binary -T pixel_blob_vm.ld -o build/blob_vm.bin build/pixel_blob_vm.o

echo "2b. Building PIE EL1 FramebufferShell + Compiled LeanNative SiloPhone + MirageOS NetStack (build/pixel_el1_fb.img)..."
EL1_FB_CFLAGS=(
  --target=aarch64-unknown-none-elf
  -ffreestanding -nostdinc
  -isystem "$TOOLCHAIN/include/clang"
  -O2 -ffp-contract=off -std=c99 -fpie -fvisibility=hidden -fno-stack-protector
  -mstrict-align -fdata-sections -ffunction-sections
)
EL1_LEAN_CFLAGS=(
  --target=aarch64-unknown-none-elf
  -ffreestanding -nostdinc
  -isystem "$TOOLCHAIN/include/clang"
  -Os -std=c99 -fpie -fvisibility=hidden -fno-stack-protector
  -mstrict-align -mgeneral-regs-only -fdata-sections -ffunction-sections
  -I "$LN_UK_DIR/include" -I "$LN_UK_DIR" -I build -DNDEBUG -w
)
"$CC" -c "${EL1_FB_CFLAGS[@]}" -o build/pixel_el1_fb_entry.o pixel_el1_fb_entry.S
"$CC" -c "${EL1_FB_CFLAGS[@]}" -I build -I "$LN_FB_DIR" -I "$LN_UK_DIR/include" -I "$LN_UK_DIR" -Wall -Wextra -Werror -o build/pixel_el1_fb.o pixel_el1_fb.c
"$CC" -c "${EL1_FB_CFLAGS[@]}" -I "$LN_FB_DIR" -Wall -Wextra -Werror -o build/pixel_el1_ln_ttf.o "$LN_FB_DIR/ln_ttf.c"
"$CC" -c "${EL1_FB_CFLAGS[@]}" -I "$LN_FB_DIR" -Wall -Wextra -Werror -o build/pixel_el1_ln_fb_core.o "$LN_FB_DIR/ln_fb_core.c"
"$CC" -c "${EL1_FB_CFLAGS[@]}" -I "$LN_UK_DIR/include" -I "$LN_UK_DIR" -Wall -Wextra -Werror -o build/ln_unikernel_rt.o "$LN_UK_DIR/ln_unikernel_rt.c"
"$CC" -c "${EL1_FB_CFLAGS[@]}" -I "$LN_UK_DIR/include" -I "$LN_UK_DIR" -I "$LN_FB_DIR" -Wall -Wextra -Werror -o build/ln_unikernel_wire.o "$LN_UK_DIR/ln_unikernel_wire.c"
"$CC" -c "${EL1_FB_CFLAGS[@]}" -I "$LN_UK_DIR/include" -I "$LN_UK_DIR" -Wall -Wextra -Werror -o build/el1_net_stack.o el1_net_stack.c

EL1_OBJS=(
  build/pixel_el1_fb_entry.o
  build/pixel_el1_fb.o
  build/pixel_el1_ln_ttf.o
  build/pixel_el1_ln_fb_core.o
  build/ln_unikernel_rt.o
  build/ln_unikernel_wire.o
  build/el1_net_stack.o
)

for ir_pair in \
  "el1_SiloPhone_App:$LN_DIR/examples/silo-phone/.lake/build/ir/SiloPhone/App.c" \
  "el1_SiloPhone_Manifest:$LN_DIR/examples/silo-phone/.lake/build/ir/SiloPhone/Manifest.c" \
  "el1_SiloPhone_Unikernel:$LN_DIR/examples/silo-phone/.lake/build/ir/SiloPhone/Unikernel.c" \
  "el1_LN_Html:$LN_DIR/framework/lean/.lake/build/ir/LeanNative/Html.c" \
  "el1_LN_Wire:$LN_DIR/framework/lean/.lake/build/ir/LeanNative/Wire.c" \
  "el1_LN_Erase:$LN_DIR/framework/lean/.lake/build/ir/LeanNative/Erase.c" \
  "el1_LN_Event:$LN_DIR/framework/lean/.lake/build/ir/LeanNative/Event.c" \
  "el1_SiloWifiNet:build/SiloWifiNet.c" \
  "el1_SiloTls13:build/SiloTls13.c" \
  "el1_SiloBeeperHttp:build/SiloBeeperHttp.c" \
  "el1_SiloBeeper:build/SiloBeeper.c" \
  "el1_SiloSipPhone:build/SiloSipPhone.c"
do
  oname="${ir_pair%%:*}"
  csrc="${ir_pair#*:}"
  if [ "${FORCE_CLEAN:-0}" = "1" ] || [ ! -f "build/${oname}.o" ] || [ "$csrc" -nt "build/${oname}.o" ] || [ "$LN_UK_DIR/include/lean/lean.h" -nt "build/${oname}.o" ]; then
    "$CC" -c "${EL1_LEAN_CFLAGS[@]}" -o "build/${oname}.o" "$csrc"
  fi
  EL1_OBJS+=("build/${oname}.o")
done

"$LD" -pie -nostdlib --no-dynamic-linker --gc-sections -T pixel_el1_fb.ld \
  -o build/pixel_el1_fb.elf "${EL1_OBJS[@]}"
python3 - <<'PY'
import struct, sys
data = open("build/pixel_el1_fb.elf", "rb").read()
assert data[:4] == b"\x7fELF" and data[4] == 2 and data[5] == 1, "bad ELF64 LE"
e_shoff, = struct.unpack_from("<Q", data, 40)
e_shentsize, e_shnum = struct.unpack_from("<HH", data, 58)
undef = []
rela_cnt = 0
bad_rel = []
for i in range(e_shnum):
    off = e_shoff + i * e_shentsize
    sh_name, sh_type, sh_flags, sh_addr, sh_offset, sh_size, sh_link, sh_info, sh_addralign, sh_entsize = struct.unpack_from("<IIQQQQIIQQ", data, off)
    if sh_type == 4:  # SHT_RELA
        es = sh_entsize or 24
        for pos in range(sh_offset, sh_offset + sh_size, es):
            r_off, r_info, r_addend = struct.unpack_from("<QQq", data, pos)
            rtype = r_info & 0xFFFFFFFF
            rela_cnt += 1
            if rtype != 1027:
                bad_rel.append((hex(r_off), rtype))
    elif sh_type == 2:  # SHT_SYMTAB
        str_off = struct.unpack_from("<Q", data, e_shoff + sh_link * e_shentsize + 24)[0]
        es = sh_entsize or 24
        for pos in range(sh_offset, sh_offset + sh_size, es):
            st_name, st_info, st_other, st_shndx, st_value, st_size = struct.unpack_from("<IBBHQQ", data, pos)
            if pos == sh_offset:
                continue
            if st_shndx == 0:
                end = data.index(b"\x00", str_off + st_name)
                name = data[str_off + st_name:end].decode("utf-8", "replace")
                undef.append(name)
print(f"  EL1 FB ELF check: UNDEF={len(undef)} rela_count={rela_cnt} non_1027={len(bad_rel)}")
if undef or bad_rel:
    sys.stderr.write(f"ERROR: EL1 FB ELF failed check: undef={undef} bad_rel={bad_rel}\n")
    sys.exit(1)
PY
"$LD" -pie -nostdlib --no-dynamic-linker --gc-sections --oformat binary -T pixel_el1_fb.ld \
  -o build/pixel_el1_fb.bin "${EL1_OBJS[@]}"
python3 mkbootv4.py --wrap-el1-fb build/pixel_el1_fb.bin build/pixel_el1_fb.img

echo "3. Building position-independent ARM64 EL2 Silo Image..."
"$CC" -c "${CFLAGS[@]}" -o build/pixel_boot.o pixel_boot.S
"$CC" -c "${CFLAGS[@]}" -Wall -Wextra -Werror -o build/fdt.o fdt.c
"$CC" -c "${CFLAGS[@]}" -I include -I build -I "$LN_UK_DIR" -Wall -Wextra -Werror -o build/pixel_main.o pixel_main.c
"$CC" -c "${CFLAGS[@]}" -o build/blob_vm_embed.o blob_vm_embed.S

"$LD" -pie -nostdlib --no-dynamic-linker --gc-sections --oformat binary -T pixel.ld \
  -o build/silo-pixel.Image \
  build/pixel_boot.o build/fdt.o build/pixel_main.o \
  build/SiloEl2.o build/SiloGpio.o build/SiloUfs.o build/SiloUfsRead.o build/SiloUfsScan.o build/SiloExt4.o build/SiloTouch.o build/SiloTouchFocal.o \
  build/SiloAcpm.o build/SiloUsb.o build/SiloS2mpu.o build/SiloSecElem.o build/SiloTrustyTipc.o build/SiloQfs4008.o build/SiloShield.o build/SiloPhoneUi.o \
  build/SiloShell.o build/SiloKeyboard.o build/SiloRadioUi.o build/SiloCallUi.o build/SiloHwDash.o build/SiloSettingsUi.o build/SiloHaptics.o build/SiloAudio.o build/SiloMic.o \
  build/SiloBeeper.o build/SiloBeeperHttp.o build/SiloXhci.o build/SiloCamera.o build/SiloCameraHw.o build/SiloCameraCsis.o build/SiloCameraSensor.o build/SiloCameraDebayer.o build/SiloCameraOps.o build/SiloVault.o build/SiloSecretStore.o build/SiloNet.o build/SiloTls13.o build/SiloSipPhone.o build/SiloBluetooth.o build/SiloNfcFp.o build/SiloSensors.o \
  build/SiloWifiPcie.o build/SiloWifiS2mpu.o build/SiloWifiMsgBuf.o build/SiloWifiFlow.o build/SiloWifiNet.o build/SiloModemPcie.o build/SiloModemToc.o build/SiloModemIpc.o build/SiloModemBoot.o build/SiloModemControl.o build/SiloModemPktProc.o build/blob_vm_embed.o

echo "4. Packing Android Header v4 boot.img (< 1 MiB, EL1 FB delivered over USB-C 'GF' on Pixel)..."
python3 mkbootv4.py build/silo-pixel.Image build/silo-pixel-boot.img
python3 - <<'PY'
import os, struct, sys
b = open("build/silo-pixel.Image", "rb").read(64)
_, isz = struct.unpack_from("<QQ", b, 8)
ksz = os.path.getsize("build/silo-pixel.Image")
rsz = os.path.getsize("build/pixel_el1_fb.img")
bsz = os.path.getsize("build/silo-pixel-boot.img")
end_pa = 0x80080000 + isz
print(f"  Image footprint: kernel={ksz} B (max 1048576 B), boot.img={bsz} B (max 1048576 B), el1_fb.img={rsz} B (max 2097152 B), end_pa={hex(end_pa)} (max 0x80200000)")
errs = []
if ksz >= 1048576: errs.append(f"kernel {ksz} >= 1048576")
if bsz >= 1048576: errs.append(f"boot.img {bsz} >= 1048576")
if end_pa >= 0x80200000: errs.append(f"end_pa {hex(end_pa)} >= 0x80200000")
if rsz >= 2097152: errs.append(f"el1_fb.img {rsz} >= 2097152")
if errs:
    sys.stderr.write("ERROR: footprint guardrail failed: " + ", ".join(errs) + "\n")
    sys.exit(1)
PY

if [ "${SILO_SKIP_QEMU:-0}" = "1" ]; then
  echo "5. Skipping QEMU boot (SILO_SKIP_QEMU=1)."
  exit 0
fi

PIXEL_QEMU_TIMEOUT="${SILO_QEMU_TIMEOUT:-60}"
echo "5. Pre-flight test: booting build/silo-pixel.Image + initrd build/pixel_el1_fb.img in QEMU (timeout=${PIXEL_QEMU_TIMEOUT}s)..."
python3 - "$PIXEL_QEMU_TIMEOUT" <<'PY'
import subprocess, sys
timeout_s = float(sys.argv[1])
cmd = [
    "qemu-system-aarch64",
    "-M", "virt,virtualization=on,gic-version=3",
    "-cpu", "max",
    "-smp", "2",
    "-m", "256M",
    "-nographic",
    "-serial", "mon:stdio",
    "-kernel", "build/silo-pixel.Image",
    "-initrd", "build/pixel_el1_fb.img",
]
try:
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    out, _ = proc.communicate(timeout=timeout_s)
except subprocess.TimeoutExpired:
    proc.kill()
    out, _ = proc.communicate()
    sys.stdout.write(out)
    sys.stderr.write(f"ERROR: Pixel QEMU pre-flight timed out after {timeout_s}s\n")
    sys.exit(124)
sys.stdout.write(out)
if proc.returncode != 0:
    sys.exit(proc.returncode)
need = [
    "Stage-2 L1[1]: 1 shared, 16 guest, 495 UNMAPPED",
    "EL1 FB PARITY: fb=0xc3acec6511402486 owner=0xac49e30eed757a05 nodes=32 glyphs=343 issues=0",
    "EL1 COMPILED LEANNATIVE PARITY: MATCH",
    "EL1 RC LEAK CHECK: PASS",
    "EL1 L2 LOOPBACK: PASS",
    "PSCI CORE1 LOCKDOWN: PASS",
    "Blob VM finished: 8/8 passed",
    "STATUS: ALL CHECKS PASSED!",
    "QEMU CellBG/Slab   : PASS",
]
missing = [s for s in need if s not in out]
if missing:
    sys.stderr.write("ERROR: QEMU pre-flight missing expected lines:\n")
    for s in missing:
        sys.stderr.write("  MISSING: " + s + "\n")
    sys.exit(1)
PY
