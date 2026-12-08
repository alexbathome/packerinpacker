#!/usr/bin/env bash
# Host side of efi_bootloader. Env:
#   BSDTAR, EFI_SUFFIX (aa64|x64), EFI_VENDOR, SHIM_DEB, SHIM_FILE, GRUB_DEB, GRUB_FILE,
#   MM_DEB + MM_FILE (optional), FSTAB, KERNEL_VERSION, CMDLINE, OUT
set -euo pipefail

work="$(mktemp -d "${TMPDIR:-/tmp}/esp.XXXXXX")"
trap 'rm -rf "$work" "$work.mtree"' EXIT

# deb_extract <deb> <member> <dest>: copy one file out of a .deb's data.tar.
deb_extract() {
  "$BSDTAR" -xOf "$1" 'data.tar*' | "$BSDTAR" -xOf - "$2" >"$3"
  [ -s "$3" ] || { echo "$2 not found in $1" >&2; exit 1; }
}

upper="$(echo "$EFI_SUFFIX" | tr '[:lower:]' '[:upper:]')"
mkdir -p "$work/EFI/BOOT" "$work/EFI/$EFI_VENDOR"
deb_extract "$SHIM_DEB" "$SHIM_FILE" "$work/EFI/BOOT/BOOT${upper}.EFI"
# shim loads grub<efi>.efi (and mm<efi>.efi) from its own directory.
deb_extract "$GRUB_DEB" "$GRUB_FILE" "$work/EFI/BOOT/grub${EFI_SUFFIX}.efi"
if [ -n "${MM_DEB:-}" ]; then
  deb_extract "$MM_DEB" "$MM_FILE" "$work/EFI/BOOT/mm${EFI_SUFFIX}.efi"
fi

# How fstab names the root file system decides how GRUB finds it.
root_spec="$(awk '!/^[[:space:]]*(#|$)/ && $2 == "/" { print $1; exit }' "$FSTAB")"
case "$root_spec" in
  LABEL=*) search="--label ${root_spec#LABEL=}" ;;
  UUID=*) search="--fs-uuid ${root_spec#UUID=}" ;;
  *)
    echo "fstab's / entry must use LABEL= or UUID= (got '${root_spec}')" >&2
    exit 1
    ;;
esac

# The distro-signed GRUB has /EFI/<vendor> as its built-in prefix and reads
# $prefix/grub.cfg from the partition it was loaded from.
cat >"$work/EFI/$EFI_VENDOR/grub.cfg" <<CFG
set timeout=0
search --no-floppy --set=root $search
linux /boot/vmlinuz-$KERNEL_VERSION root=$root_spec $CMDLINE
initrd /boot/initrd.img-$KERNEL_VERSION
boot
CFG

# Deterministic tarball: fixed owners, modes and times via an mtree spec.
{
  echo "#mtree"
  (cd "$work" && find . -mindepth 1 | LC_ALL=C sort) | while IFS= read -r p; do
    if [ -d "$work/$p" ]; then
      echo "$p type=dir uid=0 gid=0 mode=0755 time=0"
    else
      echo "$p type=file uid=0 gid=0 mode=0644 time=0 contents=$work/$p"
    fi
  done
} >"$work.mtree"
"$BSDTAR" --format=gnutar -cf "$OUT" "@$work.mtree"
