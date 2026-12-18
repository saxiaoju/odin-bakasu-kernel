#!/usr/bin/env bash
# Generate AnyKernel3-style flashable zip: replace kernel region in-place, leave all other boot bytes untouched
# For MIX4 vendor non-standard 192MB boot (header_size=0, standard mkbootimg would break layout)
# Usage: ./repack_boot.sh [new kernel] [output zip] [device codename]
# CRITICAL: the odin boot kernel region holds an UNCOMPRESSED raw ARM64 Image
#            (factory @4096 = ARM64 instructions, +0x38 = ARMd magic).
#            If Image.gz is passed in, it is auto-decompressed to raw first.
set -euo pipefail

NEW_KERNEL="${1:-kernel/out/arch/arm64/boot/Image}"
OUT_ZIP="${2:-AnyKernel3-BakaSU-odin.zip}"
DEVICE="${3:-odin}"

echo "[*] New kernel : $NEW_KERNEL"
echo "[*] Output zip : $OUT_ZIP"
echo "[*] Device     : $DEVICE"

[ -f "$NEW_KERNEL" ] || { echo "[!] kernel image not found: $NEW_KERNEL"; exit 1; }

# If a gzip-compressed kernel was passed in, decompress it to raw first.
# Writing gzip bytes into the kernel region would make the bootloader
# execute compressed data as ARM64 code -> device would not boot.
if [ "$(head -c 2 "$NEW_KERNEL" | od -An -tx1 | tr -d ' \n')" = "1f8b" ]; then
  echo "[i] input is gzip, decompressing to raw Image"
  KTMP="$(mktemp)"
  gzip -dc "$NEW_KERNEL" > "$KTMP"
  NEW_KERNEL="$KTMP"
fi

# Verify raw arm64 kernel magic @0x38 == "ARMd"
KMAGIC="$(dd if="$NEW_KERNEL" bs=1 skip=56 count=4 2>/dev/null)"
[ "$KMAGIC" = "ARMd" ] || { echo "[!] not a raw arm64 Image (magic=$KMAGIC)"; exit 1; }
echo "[+] raw kernel verified: magic=$KMAGIC size=$(stat -c%s "$NEW_KERNEL")"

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

# Locate the boot partition. NOTE: this device has NO /dev/block/boot,
# only boot_a / boot_b. Use the slot suffix when available.
block=/dev/block/by-name/boot
[ -e "/dev/block/by-name/boot_${SLOT}" ] && block="/dev/block/by-name/boot_${SLOT}"

AKSH
# ---- copy new kernel ----
cp -f "$NEW_KERNEL" "$AK/Image"
ls -lh "$AK/Image"

# ---- README ----
cat > "$AK/README.txt" <<EOF
BakaSU kernel for Xiaomi MIX 4 (odin), base 5.4.302
Kernel image: Image (raw/uncompressed ARM64 kernel)

=== Method A: KernelFlasher / HorizonKernelFlasher (recommended) ===
Use the Image file as the kernel and flash it to the current slot's boot.

=== Method B: dd in-place from Magisk/KernelSU root ===
This device has a non-standard 192MB boot layout (header_size=0).
Kernel region: offset 4096, size 40120832 bytes.
1. Make sure rollback is available: tools/RESTORE_ACTIVE_SLOT.bat
2. adb push Image /data/local/tmp/Image
3. adb shell 'su -c "dd if=/data/local/tmp/Image of=/dev/block/by-name/boot_\$(getprop ro.boot.slot_suffix) bs=4096 seek=1 conv=notrunc"'
   (offset/size must match the values above - see flash_kernel.sh)

=== Method C: magiskboot replace, then fastboot ===
  magiskboot unpack boot.img
  cp Image kernel
  magiskboot repack boot.img
  fastboot flash boot_a new-boot.img
EOF

# ---- precise replacement script (core artifact) ----
cat > "$AK/flash_kernel.sh" <<'SH'
#!/system/bin/sh
# Replace the kernel region of the current slot's boot partition in-place.
# Keeps ramdisk / dtb / header untouched.
# Measured from the factory boot_a.img: kernel_size=40120832, kernel starts at 4096.
set -e
KERNEL_IMG="$(dirname "$0")/Image"
SLOT="$(getprop ro.boot.slot_suffix)"
BOOT="/dev/block/by-name/boot${SLOT}"
KSIZE=40120832
KOFFSET=4096   # header_size=0, kernel starts at byte 4096 (one page)

echo "[*] slot=$SLOT boot=$BOOT"
echo "[*] kernel offset=$KOFFSET size=$KSIZE"

[ -f "$KERNEL_IMG" ] || { echo "[!] Image not found"; exit 1; }

# Back up the current kernel region (for rollback)
dd if="$BOOT" of="/data/local/tmp/kernel_orig${SLOT}.bak" bs=$KOFFSET skip=1 count=$((KSIZE/KOFFSET)) 2>/dev/null
echo "[+] backup -> /data/local/tmp/kernel_orig${SLOT}.bak"

# Write the new kernel, keeping the rest of boot intact
dd if="$KERNEL_IMG" of="$BOOT" bs=$KOFFSET seek=1 conv=notrunc 2>/dev/null
echo "[+] new kernel written"
echo "[*] REBOOT to apply. To rollback:"
echo "    dd if=/data/local/tmp/kernel_orig${SLOT}.bak of=$BOOT bs=$KOFFSET seek=1 conv=notrunc"
SH
chmod +x "$AK/flash_kernel.sh"

# ---- pre-flash verification ----
cat > "$AK/verify_image.sh" <<'SH'
#!/system/bin/sh
# Verify Image is a raw ARM64 kernel before flashing
MAGIC="$(dd if="$(dirname "$0")/Image" bs=1 skip=56 count=4 2>/dev/null)"
echo "kernel magic @0x38: $MAGIC (expect ARMd)"
[ "$MAGIC" = "ARMd" ] && echo "[OK] raw kernel image" || echo "[!] NOT raw - do not flash"
SH
chmod +x "$AK/verify_image.sh"

# ---- package ----
(cd "$AK" && zip -r "../$OUT_ZIP" .) || { echo "[!] zip failed"; exit 1; }
ls -lh "$OUT_ZIP"
echo "[OK] AnyKernel-style package -> $OUT_ZIP"
echo "[i] contains: Image(kernel) + flash_kernel.sh(dd replace + rollback) + verify_image.sh + README.txt"
