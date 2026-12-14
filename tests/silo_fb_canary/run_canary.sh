#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
OUT="$DIR/build"
mkdir -p "$OUT"

LEAN_BIN="${LEAN_BIN:-$HOME/.elan/toolchains/lean4-stack-v4/bin/lean}"
CC="${HOST_CC:-/usr/bin/clang}"

if [ ! -x "$LEAN_BIN" ]; then
  echo "ERROR: lean4-stack-v4 not found at $LEAN_BIN (override with LEAN_BIN)" >&2
  exit 1
fi

MODULES=(
  "SiloShell:drivers/ui/SiloShell.lean"
  "SiloPhoneUi:drivers/ui/SiloPhoneUi.lean"
  "SiloCallUi:drivers/ui/SiloCallUi.lean"
  "SiloKeyboard:drivers/ui/SiloKeyboard.lean"
  "SiloRadioUi:drivers/ui/SiloRadioUi.lean"
  "SiloHwDash:drivers/ui/SiloHwDash.lean"
  "SiloSettingsUi:drivers/ui/SiloSettingsUi.lean"
  "SiloBeeper:drivers/beeper/SiloBeeper.lean"
  "SiloVault:drivers/vault/SiloVault.lean"
)

OBJS=()
for entry in "${MODULES[@]}"; do
  mod="${entry%%:*}"
  src="$REPO/${entry#*:}"
  cfile="$OUT/${mod}.c"
  ofile="$OUT/${mod}.o"
  if [ "${FORCE_CLEAN:-0}" = "1" ] || [ ! -f "$ofile" ] || [ "$src" -nt "$ofile" ] || [ "$REPO/include/lean/lean.h" -nt "$ofile" ]; then
    echo "[lean] $mod"
    "$LEAN_BIN" -c "$cfile" "$src"
    "$CC" -O2 -c -I "$REPO/include" -DNDEBUG -w -o "$ofile" "$cfile"
  fi
  OBJS+=("$ofile")
done

if [ "${FORCE_CLEAN:-0}" = "1" ] || [ ! -f "$OUT/silo_fb_canary.o" ] || [ "$DIR/silo_fb_canary.c" -nt "$OUT/silo_fb_canary.o" ] || [ "$REPO/font8x8.h" -nt "$OUT/silo_fb_canary.o" ]; then
  echo "[cc] silo_fb_canary"
  "$CC" -O2 -Wall -Wextra -Werror -c -I "$REPO/include" -I "$REPO" -o "$OUT/silo_fb_canary.o" "$DIR/silo_fb_canary.c"
fi

echo "[link] silo_fb_canary"
"$CC" -O2 -lm -o "$OUT/silo_fb_canary" "$OUT/silo_fb_canary.o" "${OBJS[@]}"

echo "[run] silo_fb_canary"
"$OUT/silo_fb_canary"
