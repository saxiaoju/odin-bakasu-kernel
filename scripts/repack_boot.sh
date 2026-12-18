#!/usr/bin/env bash
# Generate AnyKernel3-style flashable zip: replace kernel region in-place, leave all other boot bytes untouched
# For MIX4 vendor non-standard 192MB boot (header_size=0, standard mkbootimg would break layout)
# Usage: ./repack_boot.sh <new kernel(Image.gz|Image.gz-dtb)> <output zip> [device codename]
set -euo pipefail

NEW_KERNEL="${1:-kernel/out/arch/arm64/boot/Image.gz}"
OUT_ZIP="${2:-AnyKernel3-BakaSU-odin.zip}"
DEVICE="${3:-odin}"

echo "[*] New kernel : $NEW_KERNEL"
echo "[*] Output zip : $OUT_ZIP"
echo "[*] Device     : $DEVICE"

[ -f "$NEW_KERNEL" ] || { echo "[!] kernel image not found: $NEW_KERNEL"; exit 1; }

AK="AnyKernel3"
rm -rf "$AK"
mkdir -p "$AK"

# ---- anykernel.sh ----
cat > "$AK/anykernel.sh" <<'AKSH'
#!/system/bin/sh
# AnyKernel3 - replace kernel in-place, keep rest of boot
DO_SKIP_INITRAMFS=0
split_boot=0
flash_boot=1
flash_dtbo=0
is_slot_device=auto
ramdisk_compression=auto
kernel_string="BakaSU"
include_string=0
block=/dev/block/bootdevice/by-name/boot
[ -e /dev/block/by-name/boot_${SLOT} ] && block=/dev/block/by-name/boot_${SLOT}
AKSH

# ---- copy new kernel ----
cp -f "$NEW_KERNEL" "$AK/Image"
ls -lh "$AK/Image"

cat > "$AK/README.txt" <<EOF
BakaSU kernel for Xiaomi MIX 4 (odin), base 5.4.302
Kernel image: $(basename "$NEW_KERNEL")

=== Flash method A: KernelFlasher / HorizonKernelFlasher (recommended) ===
Use the Image file as kernel, flash to current slot boot.

=== Flash method B: dd in-place under root (KernelSU/Magisk) ===
1. Confirm rollback works: tools/RESTORE_ACTIVE_SLOT.bat
2. adb push Image /data/local/tmp/Image
3. adb shell 'su -c "dd if=/data/local/tmp/Image of=/dev/block/by-name/boot_\$(getprop ro.boot.slot_suffix) bs=4096 conv=notrunc"'
   (adjust kernel offset/size per flash_kernel.sh below)

=== Flash method C: official magiskboot replace (safest) ===
  magiskboot unpack boot.img
  cp Image kernel
  magiskboot repack boot.img
  fastboot flash boot_a new-boot.img
EOF

# ---- precise in-place replace script (core artifact) ----
cat > "$AK/flash_kernel.sh" <<'SH'
#!/system/bin/sh
# Replace current slot boot kernel region in-place (dd), keep ramdisk/dtb/header untouched
# Based on local boot_a.img: kernel_size=40120832, kernel start page=4096
set -e
KERNEL_IMG="$(dirname "$0")/Image"
SLOT="$(getprop ro.boot.slot_suffix)"
BOOT="/dev/block/by-name/boot${SLOT}"
KSIZE=40120832
KOFFSET=4096   # header_size=0, kernel starts at byte 4096 (page)

echo "[*] slot=$SLOT boot=$BOOT"
echo "[*] kernel offset=$KOFFSET size=$KSIZE"

[ -f "$KERNEL_IMG" ] || { echo "[!] Image not found"; exit 1; }

# backup current kernel region (rollback)
dd if="$BOOT" of="/data/local/tmp/kernel_orig${SLOT}.bak" bs=$KOFFSET skip=1 count=$((KSIZE/KOFFSET)) 2>/dev/null
echo "[+] backup -> /data/local/tmp/kernel_orig${SLOT}.bak"

# write new kernel (skip old kernel region, keep ramdisk/dtb)
dd if="$KERNEL_IMG" of="$BOOT" bs=$KOFFSET seek=1 conv=notrunc 2>/dev/null
echo "[+] new kernel written"
echo "[*] REBOOT to apply. To rollback:"
echo "    dd if=/data/local/tmp/kernel_orig${SLOT}.bak of=$BOOT bs=$KOFFSET seek=1 conv=notrunc"
SH
chmod +x "$AK/flash_kernel.sh"

# ---- package zip ----
(cd "$AK" && zip -r "../$OUT_ZIP" .) || { echo "[!] zip failed, install zip"; exit 1; }
ls -lh "$OUT_ZIP"
echo "[OK] AnyKernel-style package -> $OUT_ZIP"
echo "[i] contains: Image(kernel) + flash_kernel.sh(dd replace+rollback) + README.txt"
