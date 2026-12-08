#!/usr/bin/env bash
# Runs as root inside the build VM (via vm_action). Env: IN, OUT, KERNEL_VERSION.
#   $IN/rootfs.tar  the image's rootfs (with initramfs-tools and the kernel's modules)
# Writes $OUT/initrd.img.
source "$IN/lib.sh"

ROOT=/srv/target
echo "==> Extracting rootfs"
extract_rootfs "$IN/rootfs.tar" "$ROOT"
mount_chroot "$ROOT"

[ -d "$ROOT/usr/lib/modules/$KERNEL_VERSION" ] || {
  echo "Kernel $KERNEL_VERSION isn't installed in the rootfs (have: $(ls "$ROOT/usr/lib/modules"))"
  exit 1
}

echo "==> mkinitramfs $KERNEL_VERSION"
in_chroot "$ROOT" mkinitramfs -o /tmp/initrd.img "$KERNEL_VERSION"
install -m 0644 "$ROOT/tmp/initrd.img" "$OUT/initrd.img"
ls -l "$OUT/initrd.img"
