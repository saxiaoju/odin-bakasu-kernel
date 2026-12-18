#!/usr/bin/env bash
# Merge BakaSU's kernel/ dir into kernel source tree (standard KernelSU integration)
# 5.4 kernel: force Manual Hook (Tracepoint Hook only supports 5.10+)
set -euo pipefail

KERNEL_DIR="${1:-kernel}"
BAKASU_DIR="${2:-BakaSU}"
HOOK_MODE="${HOOK_MODE:-manual}"

echo "[*] Kernel tree : $KERNEL_DIR"
echo "[*] BakaSU tree : $BAKASU_DIR"
echo "[*] Hook mode   : $HOOK_MODE"

if [ ! -d "$KERNEL_DIR" ]; then
  echo "[!] Kernel dir not found: $KERNEL_DIR"; exit 1
fi
if [ ! -d "$BAKASU_DIR/kernel" ]; then
  echo "[!] BakaSU kernel dir not found"; exit 1
fi

# 1) copy kernelsu driver into drivers/
rm -rf "$KERNEL_DIR/drivers/kernelsu"
cp -a "$BAKASU_DIR/kernel" "$KERNEL_DIR/drivers/kernelsu"
echo "[+] Copied kernelsu -> drivers/kernelsu"

# 2) patch drivers/Kconfig / drivers/Makefile (idempotent)
cd "$KERNEL_DIR"

if ! grep -q 'kernelsu/Kconfig' drivers/Kconfig; then
  sed -i '/^endmenu/i source "drivers/kernelsu/Kconfig"' drivers/Kconfig
  echo "[+] drivers/Kconfig updated"
fi

if ! grep -q 'kernelsu' drivers/Makefile; then
  echo 'obj-y += kernelsu/' >> drivers/Makefile
  echo "[+] drivers/Makefile updated"
fi

# 3) defconfig: prefer source-tree odin_defconfig (verified same-origin)
#    its LOCALVERSION=-inkypen-v2 matches vendor module vermagic, do NOT override
CFG="arch/arm64/configs/gki_defconfig"
if [ -f "arch/arm64/configs/odin_defconfig" ]; then
  CFG="arch/arm64/configs/odin_defconfig"
  echo "[*] Using source-tree defconfig (verified same-origin): $CFG"
elif [ -f "$OLDPWD/odin_defconfig" ]; then
  cp -f "$OLDPWD/odin_defconfig" arch/arm64/configs/odin_defconfig
  CFG="arch/arm64/configs/odin_defconfig"
  echo "[+] Fallback to device-extracted defconfig: $CFG"
elif [ ! -f "$CFG" ]; then
  CFG="$(find arch/arm64/configs -name '*defconfig' | head -1)"
  echo "[*] Fallback defconfig: $CFG"
fi

# 4) write KSU config (5.4 = Manual Hook)
set_cfg() {
  local key="$1" val="$2" file="$3"
  if grep -q "^${key}=" "$file"; then
    sed -i "s|^${key}=.*|${key}=${val}|" "$file"
  elif grep -q "^# ${key} is not set" "$file"; then
    sed -i "s|^# ${key} is not set|${key}=${val}|" "$file"
  else
    echo "${key}=${val}" >> "$file"
  fi
}
unset_cfg() {
  local key="$1" file="$2"
  if grep -q "^${key}=" "$file"; then
    sed -i "s|^${key}=.*|# ${key} is not set|" "$file"
  fi
}

set_cfg CONFIG_KSU y "$CFG"
set_cfg CONFIG_KALLSYMS y "$CFG"
# key: disable Tracepoint, enable Manual Hook
unset_cfg CONFIG_KSU_TRACEPOINT_HOOK "$CFG"
set_cfg CONFIG_KSU_MANUAL_HOOK y "$CFG"
# 5.4 < 6.8: three AUTO hooks on, no manual kernel source edit needed
set_cfg CONFIG_KSU_MANUAL_HOOK_AUTO_SETUID_HOOK y "$CFG"
set_cfg CONFIG_KSU_MANUAL_HOOK_AUTO_INITRC_HOOK y "$CFG"
# keep vendor module loading (current kernel force-loads 5.4 drivers)
set_cfg CONFIG_MODULE_FORCE_LOAD y "$CFG"
echo "[+] KSU Manual Hook configs written to $CFG"

# 5) localversion (idempotent)
if [ -n "${LOCALVERSION:-}" ]; then
  if grep -q '^CONFIG_LOCALVERSION=' "$CFG"; then
    sed -i "s|^CONFIG_LOCALVERSION=.*|CONFIG_LOCALVERSION=\"${LOCALVERSION}\"|" "$CFG"
  else
    echo "CONFIG_LOCALVERSION=\"${LOCALVERSION}\"" >> "$CFG"
  fi
  echo "[+] localversion set: ${LOCALVERSION}"
fi

echo "--- KSU config summary ---"
grep -E '^CONFIG_KSU|^# CONFIG_KSU|^CONFIG_LOCALVERSION' "$CFG" || true
echo "[OK] BakaSU merge finished (hook=$HOOK_MODE)"
