#!/usr/bin/env bash
# Integrate BakaSU into a 5.4 kernel tree (Manual Hook, GKI 1.0).
# BakaSU Kbuild requires the repo to be a real git clone at drivers/kernelsu
# (it checks $(KSU_SRC)/../.git), so we clone the whole repo there and source
# drivers/kernelsu/kernel/{Kconfig,Kbuild}.
set -euo pipefail

KERNEL_DIR="${1:-kernel}"
BAKASU_DIR="${2:-BakaSU}"
HOOK_MODE="${HOOK_MODE:-manual}"
BAKASU_REPO="https://github.com/Baka-SU/BakaSU.git"
BAKASU_REF="${BAKASU_REF:-main}"

echo "[*] Kernel tree : $KERNEL_DIR"
echo "[*] Hook mode   : $HOOK_MODE"
echo "[*] BakaSU ref  : $BAKASU_REF"

[ -d "$KERNEL_DIR" ] || { echo "[!] Kernel dir not found: $KERNEL_DIR"; exit 1; }

cd "$KERNEL_DIR"

# ---- 1) BakaSU as a real git clone at drivers/kernelsu (keeps .git) ----
rm -rf drivers/kernelsu
git clone --depth=1 -b "$BAKASU_REF" "$BAKASU_REPO" drivers/kernelsu
[ -d drivers/kernelsu/kernel ] || { echo "[!] BakaSU kernel/ dir missing"; exit 1; }
[ -e drivers/kernelsu/.git ] || { echo "[!] BakaSU .git missing (Kbuild check will fail)"; exit 1; }
echo "[+] BakaSU cloned -> drivers/kernelsu (with .git)"

# ---- 2) wire drivers/Kconfig and drivers/Makefile to kernel/ subdir ----
if ! grep -q 'kernelsu/kernel/Kconfig' drivers/Kconfig; then
  sed -i '/^endmenu/i source "drivers/kernelsu/kernel/Kconfig"' drivers/Kconfig
  echo "[+] drivers/Kconfig updated"
fi
if ! grep -q 'kernelsu/kernel' drivers/Makefile; then
  echo 'obj-y += kernelsu/kernel/' >> drivers/Makefile
  echo "[+] drivers/Makefile updated"
fi

# ---- 3) inject Manual Hook call sites into kernel source ----
command -v python3 >/dev/null || { echo "[!] python3 missing"; exit 1; }
python3 "$OLDPWD/scripts/apply_hooks.py" .

# ---- 4) defconfig selection ----
CFG="arch/arm64/configs/gki_defconfig"
if [ -f "arch/arm64/configs/odin_defconfig" ]; then
  CFG="arch/arm64/configs/odin_defconfig"
elif [ -f "$OLDPWD/odin_defconfig" ]; then
  cp -f "$OLDPWD/odin_defconfig" arch/arm64/configs/odin_defconfig
  CFG="arch/arm64/configs/odin_defconfig"
elif [ ! -f "$CFG" ]; then
  CFG="$(find arch/arm64/configs -name '*defconfig' | head -1)"
fi
echo "[*] defconfig: $CFG"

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
set_cfg CONFIG_KALLSYMS_ALL y "$CFG"
unset_cfg CONFIG_KSU_TRACEPOINT_HOOK "$CFG"
set_cfg CONFIG_KSU_MANUAL_HOOK y "$CFG"
set_cfg CONFIG_KSU_MANUAL_HOOK_AUTO_SETUID_HOOK y "$CFG"
set_cfg CONFIG_KSU_MANUAL_HOOK_AUTO_INITRC_HOOK y "$CFG"
set_cfg CONFIG_KSU_MANUAL_HOOK_AUTO_INPUT_HOOK y "$CFG"
set_cfg CONFIG_MODULE_FORCE_LOAD y "$CFG"

if [ -n "${LOCALVERSION:-}" ]; then
  if grep -q '^CONFIG_LOCALVERSION=' "$CFG"; then
    sed -i "s|^CONFIG_LOCALVERSION=.*|CONFIG_LOCALVERSION=\"${LOCALVERSION}\"|" "$CFG"
  else
    echo "CONFIG_LOCALVERSION=\"${LOCALVERSION}\"" >> "$CFG"
  fi
  echo "[+] localversion set: ${LOCALVERSION}"
fi

echo "--- KSU config ---"
grep -E '^CONFIG_KSU|^# CONFIG_KSU|^CONFIG_LOCALVERSION|KALLSYMS_ALL' "$CFG" || true
echo "[OK] BakaSU merge finished (hook=$HOOK_MODE)"
