# Helpers for guest scripts run by vm_action (sourced as $IN/lib.sh, as root).
# shellcheck shell=bash

set -euo pipefail

# Reproducible timestamps for tools that honour it (mmdebstrap, mkinitramfs, mke2fs, tar).
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-0}"

_cleanups=()
_run_cleanups() {
  local i
  for ((i = ${#_cleanups[@]} - 1; i >= 0; i--)); do
    eval "${_cleanups[i]}" || true
  done
}
trap _run_cleanups EXIT

# on_exit <command>: run <command> when the script exits (in reverse order).
on_exit() { _cleanups+=("$1"); }

# mount_chroot <root>: mount /proc, /sys and /dev into <root>; unmounted on exit.
mount_chroot() {
  local root="$1"
  mkdir -p "$root"/{proc,sys,dev}
  mount -t proc proc "$root/proc"
  mount --rbind /sys "$root/sys"
  mount --make-rslave "$root/sys"
  mount --rbind /dev "$root/dev"
  mount --make-rslave "$root/dev"
  on_exit "umount -R '$root/proc' '$root/sys' '$root/dev'"
}

# in_chroot <root> <cmd...>: run <cmd> in <root> with a clean environment.
in_chroot() {
  local root="$1"
  shift
  chroot "$root" /usr/bin/env -i \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    HOME=/root LANG=C.UTF-8 DEBIAN_FRONTEND=noninteractive \
    SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH" "$@"
}

# extract_rootfs <tar> <root>: extract a rootfs tarball keeping owners/modes.
extract_rootfs() {
  mkdir -p "$2"
  tar --numeric-owner --xattrs --xattrs-include='*' -xpf "$1" -C "$2"
}

# setup_tools_chroot <tar> <root>: turn a rules_distroless `flatten` tarball
# into a usable chroot and mount it.
#
# rules_distroless only extracts each package's data.tar (no maintainer
# scripts), so this finishes what a real install would have done.
setup_tools_chroot() {
  local tar="$1" root="$2"
  echo "==> Setting up tools chroot from $(basename "$tar")"
  extract_rootfs "$tar" "$root"

  # 1. merged /usr: /bin, /sbin, /lib, /lib64 -> usr/*
  local d
  for d in bin sbin lib lib64; do
    if [ -d "$root/$d" ] && [ ! -L "$root/$d" ]; then
      mkdir -p "$root/usr/$d"
      cp -a "$root/$d/." "$root/usr/$d/"
      rm -rf "${root:?}/$d"
    fi
    if [ -e "$root/usr/$d" ] && [ ! -e "$root/$d" ]; then
      ln -s "usr/$d" "$root/$d"
    fi
  done

  # 2. links that maintainer scripts / update-alternatives would have created
  _link_first "$root" sh dash bash
  _link_first "$root" awk mawk gawk
  _link_first "$root" cc gcc
  _link_first "$root" c++ g++

  # 3. dpkg's database dirs (flatten only ships var/lib/dpkg/status)
  mkdir -p "$root"/var/lib/dpkg/{info,updates,triggers,alternatives} "$root/tmp" "$root/root"
  touch "$root/var/lib/dpkg/available"
  chmod 1777 "$root/tmp"

  # 4. DNS etc. aren't needed (no network use), but some tools read these.
  [ -e "$root/etc/passwd" ] || echo "root:x:0:0:root:/root:/bin/sh" >"$root/etc/passwd"
  [ -e "$root/etc/group" ] || echo "root:x:0:" >"$root/etc/group"

  mount_chroot "$root"
}

# _link_first <root> <name> <candidate>...: usr/bin/<name> -> first existing candidate
_link_first() {
  local root="$1" name="$2"
  shift 2
  [ -e "$root/usr/bin/$name" ] && return 0
  local c
  for c in "$@"; do
    if [ -e "$root/usr/bin/$c" ]; then
      ln -s "$c" "$root/usr/bin/$name"
      return 0
    fi
  done
}

# write_tar <dir> <out.tar>: deterministic tarball of <dir>'s contents.
write_tar() {
  tar --sort=name --format=posix --numeric-owner --xattrs --xattrs-include='*' \
    --pax-option=exthdr.name=%d/PaxHeaders/%f,delete=atime,delete=ctime \
    --mtime="@$SOURCE_DATE_EPOCH" --clamp-mtime \
    -C "$1" -cf "$2" .
  chmod 644 "$2"
}
