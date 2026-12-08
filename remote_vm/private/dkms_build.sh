#!/usr/bin/env bash
# Runs as root inside the build VM (via vm_action). Env: IN, OUT, KERNEL_VERSIONS (space separated, optional).
#   $IN/chroot.tar  build environment rootfs (rules_distroless flatten output)
#   $IN/debs/*.deb  packages shipping DKMS sources (plus their dependencies)
# Writes $OUT/modules.tar.
source "$IN/lib.sh"

ROOT=/srv/chroot
mkdir -p "$OUT"
setup_tools_chroot "$IN/chroot.tar" "$ROOT"

echo "==> Unpacking $(ls "$IN/debs" | wc -l) debs"
mkdir -p "$ROOT/tmp/debs"
cp "$IN"/debs/*.deb "$ROOT/tmp/debs/"
# --unpack: no postinst, so the packages' own DKMS hooks don't try to build
# for the VM's running kernel. Same-version packages already in the rootfs
# are skipped.
in_chroot "$ROOT" sh -c 'dpkg --unpack --skip-same-version --force-depends /tmp/debs/*.deb'

kvers="${KERNEL_VERSIONS:-}"
if [ -z "$kvers" ]; then
  for b in "$ROOT"/usr/lib/modules/*/build; do
    [ -e "$b" ] && kvers="$kvers $(basename "$(dirname "$b")")"
  done
fi
[ -n "${kvers// /}" ] || { echo "No kernel headers found in the chroot (usr/lib/modules/*/build)"; exit 1; }
echo "==> Target kernels:$kvers (VM is running $(uname -r))"

srcs=()
for deb in "$ROOT"/tmp/debs/*.deb; do
  while IFS= read -r conf; do
    srcs+=("$(dirname "${conf#.}")")
  done < <(dpkg-deb -c "$deb" | awk '{print $NF}' | grep -E '^\./usr/src/[^/]+/dkms\.conf$' || true)
done
[ ${#srcs[@]} -gt 0 ] || { echo "None of the debs ship /usr/src/<module>-<version>/dkms.conf"; exit 1; }

mods=()
for src in "${srcs[@]}"; do
  echo "==> dkms add $src"
  in_chroot "$ROOT" dkms add "$src"
  # dkms.conf is a bash fragment; PACKAGE_NAME/PACKAGE_VERSION are plain assignments.
  mods+=("$(cd "$ROOT$src" && bash -c '. ./dkms.conf >/dev/null 2>&1; echo "$PACKAGE_NAME/$PACKAGE_VERSION"')")
done

show_make_logs() {
  find "$ROOT/var/lib/dkms" -name make.log -exec sh -c 'echo "---- $1"; tail -n 50 "$1"' _ {} \;
}

for kver in $kvers; do
  echo "==> dkms autoinstall -k $kver"
  # autoinstall orders modules by their BUILD_DEPENDS (e.g. DOCA's iser after mlnx-ofed-kernel).
  in_chroot "$ROOT" dkms autoinstall -k "$kver" || { show_make_logs; exit 1; }
  # autoinstall skips modules without AUTOINSTALL=yes; install those explicitly.
  for mv in "${mods[@]}"; do
    if ! in_chroot "$ROOT" dkms status -m "$mv" -k "$kver" | grep -q ': installed'; then
      echo "==> dkms install -m $mv -k $kver"
      in_chroot "$ROOT" dkms install -m "$mv" -k "$kver" || { show_make_logs; exit 1; }
    fi
  done
done
in_chroot "$ROOT" dkms status

echo "==> Packaging modules"
cd "$ROOT"
dirs=()
for kver in $kvers; do
  [ -d "usr/lib/modules/$kver/updates/dkms" ] && dirs+=("usr/lib/modules/$kver/updates/dkms")
done
[ ${#dirs[@]} -gt 0 ] || { echo "dkms installed no modules"; exit 1; }
find "${dirs[@]}" -type f | sort
tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner \
  -cf "$OUT/modules.tar" "${dirs[@]}"
chmod 644 "$OUT/modules.tar"
