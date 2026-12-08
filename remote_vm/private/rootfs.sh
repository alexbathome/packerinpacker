#!/usr/bin/env bash
# Runs as root inside the build VM (via vm_action). Env: IN, OUT, DEB_ARCH, SUITE, HOSTNAME.
#   $IN/tools.tar       tools chroot (mmdebstrap, apt, apt-utils)
#   $IN/base.tar        optional: rootfs to start from
#   $IN/debs/*.deb      packages to install, dependencies included
#   $IN/layers/*.tar*   extracted over the result, in name order
# Writes $OUT/rootfs.tar.
source "$IN/lib.sh"
shopt -s nullglob

TOOLS=/srv/tools
ROOT="$TOOLS/target"
setup_tools_chroot "$IN/tools.tar" "$TOOLS"
debs=("$IN"/debs/*.deb)

if [ -f "$IN/base.tar" ]; then
  echo "==> Extracting base rootfs"
  extract_rootfs "$IN/base.tar" "$ROOT"
  if [ ${#debs[@]} -gt 0 ]; then
    echo "==> Installing ${#debs[@]} debs over the base"
    mount_chroot "$ROOT"
    mkdir -p "$ROOT/tmp/debs"
    cp "${debs[@]}" "$ROOT/tmp/debs/"
    # Don't start services while installing (same as mmdebstrap/debootstrap).
    printf '#!/bin/sh\nexit 101\n' >"$ROOT/usr/sbin/policy-rc.d"
    chmod 755 "$ROOT/usr/sbin/policy-rc.d"
    in_chroot "$ROOT" sh -c 'dpkg --install --skip-same-version /tmp/debs/*.deb'
    rm -rf "$ROOT/tmp/debs" "$ROOT/usr/sbin/policy-rc.d" "$ROOT"/etc/ssh/ssh_host_*
    _run_cleanups # unmount before packing
    _cleanups=()
  fi
else
  [ ${#debs[@]} -gt 0 ] || { echo "No debs to install"; exit 1; }
  # A flat apt repo holding exactly the resolved debs: apt resolves offline to
  # the same versions rules_distroless locked.
  echo "==> Indexing ${#debs[@]} debs"
  mkdir -p "$TOOLS/repo"
  cp "${debs[@]}" "$TOOLS/repo/"
  in_chroot "$TOOLS" sh -c 'cd /repo && apt-ftparchive packages . >Packages'
  pkgs="$(in_chroot "$TOOLS" sh -c 'for d in /repo/*.deb; do dpkg-deb -f "$d" Package; done' | sort -u | paste -sd, -)"

  echo "==> mmdebstrap ($SUITE/$DEB_ARCH)"
  # --variant=custom: install exactly --include, nothing implied.
  # Hooks run outside the chroot with $1 = the new root.
  in_chroot "$TOOLS" mmdebstrap \
    --mode=root \
    --variant=custom \
    --architectures="$DEB_ARCH" \
    --include="$pkgs" \
    --aptopt='Acquire::Languages "none"' \
    --customize-hook="echo '$HOSTNAME' >\"\$1/etc/hostname\"" \
    --customize-hook="printf '127.0.0.1\tlocalhost\n127.0.1.1\t%s\n::1\tlocalhost ip6-localhost ip6-loopback\n' '$HOSTNAME' >\"\$1/etc/hosts\"" \
    --customize-hook='rm -f "$1"/etc/ssh/ssh_host_*' \
    --customize-hook='rm -f "$1"/boot/initrd.img-*' \
    --customize-hook='rm -f "$1/etc/apt/sources.list"' \
    "$SUITE" /target "deb [trusted=yes] copy:///repo ./"
fi

for layer in "$IN"/layers/*; do
  echo "==> Layer $(basename "$layer")"
  tar --numeric-owner --xattrs --xattrs-include='*' -xpf "$layer" -C "$ROOT"
done

for moddir in "$ROOT"/usr/lib/modules/*/; do
  kver="$(basename "$moddir")"
  echo "==> depmod $kver"
  in_chroot "$ROOT" depmod -a "$kver"
done
rm -f "$ROOT"/boot/initrd.img-* # built by the initramfs step

echo "==> Writing rootfs.tar ($(du -sh "$ROOT" | cut -f1))"
write_tar "$ROOT" "$OUT/rootfs.tar"
