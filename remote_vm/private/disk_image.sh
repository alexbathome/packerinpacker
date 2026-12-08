#!/usr/bin/env bash
# Runs as root inside the build VM (via vm_action).
# Env: IN, OUT, KERNEL_VERSION, DISK_SIZE, ESP_MOUNTPOINT.
#   $IN/tools.tar      tools chroot (fdisk, e2fsprogs, dosfstools, mtools)
#   $IN/rootfs.tar     the image's root file system
#   $IN/initrd.img     initramfs for KERNEL_VERSION
#   $IN/esp.tar        EFI system partition contents
#   $IN/layout.sfdisk  partition table (sfdisk script)
#   $IN/fstab          /etc/fstab; maps LABEL=<x> file systems to partitions named <x>
# Writes $OUT/disk.img.
source "$IN/lib.sh"

TOOLS=/srv/tools
setup_tools_chroot "$IN/tools.tar" "$TOOLS"
W="$TOOLS/work" # /work inside the tools chroot
mkdir -p "$W/root" "$W/parts"
t() { in_chroot "$TOOLS" "$@"; }

# uuid_for <label>: stable UUID derived from a label.
uuid_for() {
  printf '%s' "$1" | sha256sum | sed -E 's/^(.{8})(.{4})(.{4})(.{4})(.{12}).*/\1-\2-\3-\4-\5/'
}

echo "==> Assembling the root tree"
extract_rootfs "$IN/rootfs.tar" "$W/root"
install -D -m 0644 "$IN/initrd.img" "$W/root/boot/initrd.img-$KERNEL_VERSION"
install -D -m 0644 "$IN/fstab" "$W/root/etc/fstab"
mkdir -p "$W/root$ESP_MOUNTPOINT"
tar --numeric-owner -xpf "$IN/esp.tar" -C "$W/root$ESP_MOUNTPOINT"

echo "==> Partitioning ($DISK_SIZE)"
truncate -s "$DISK_SIZE" "$W/disk.img"
t sfdisk --no-reread --no-tell-kernel /work/disk.img <"$IN/layout.sfdisk"
t sfdisk --dump /work/disk.img | tee "$W/layout.dump"

# part_field <name> <field>: a field (start, size, ...) of the partition named <name>.
part_field() {
  awk -v name="\"$1\"" -v field="$2" '
    $0 ~ "name=" name {
      n = split($0, kv, ",")
      for (i = 1; i <= n; i++) {
        split(kv[i], p, "=")
        gsub(/^.*: */, "", p[1]); gsub(/ /, "", p[1]); gsub(/ /, "", p[2])
        if (p[1] == field) { print p[2]; exit }
      }
    }' "$W/layout.dump"
}

# fstab entries (spec mountpoint type), deepest mount point first, so each
# partition takes its subtree out of the root tree before its parent is built.
mapfile -t entries < <(
  awk '!/^[[:space:]]*(#|$)/ && $2 ~ /^\// { print length($2) "\t" $1 "\t" $2 "\t" $3 }' "$IN/fstab" |
    sort -t$'\t' -k1,1nr | cut -f2-
)
[ ${#entries[@]} -gt 0 ] || { echo "fstab has no mounts"; exit 1; }

for entry in "${entries[@]}"; do
  IFS=$'\t' read -r spec mnt fstype <<<"$entry"
  case "$spec" in
    LABEL=*) label="${spec#LABEL=}" ;;
    *) echo "fstab entry '$spec $mnt' must use LABEL=<partition name>"; exit 1 ;;
  esac
  start="$(part_field "$label" start)"
  size="$(part_field "$label" size)"
  [ -n "$start" ] && [ -n "$size" ] || { echo "No partition named \"$label\" in the sfdisk script (for $mnt)"; exit 1; }

  src="$W/parts/$label"
  if [ "$mnt" = / ]; then
    mv "$W/root" "$src"
  else
    mkdir -p "$W/root$mnt"
    mv "$W/root$mnt" "$src"
    mkdir -m 0755 "$W/root$mnt" # empty mount point
  fi

  img="/work/$label.fs"
  kib=$((size * 512 / 1024))
  uuid="$(uuid_for "$label")"
  echo "==> $mnt: $fstype, LABEL=$label, $((kib / 1024)) MiB at sector $start"
  case "$fstype" in
    ext4)
      t env E2FSPROGS_FAKE_TIME="$SOURCE_DATE_EPOCH" mkfs.ext4 -q -F \
        -L "$label" -U "$uuid" -E "root_owner=0:0,hash_seed=$uuid" \
        -d "/work/parts/$label" "$img" "${kib}K"
      ;;
    vfat)
      t mkfs.vfat --invariant -n "$label" -i "${uuid:0:8}" -C "$img" "$kib" >/dev/null
      if [ -n "$(ls -A "$src")" ]; then
        t env MTOOLS_SKIP_CHECK=1 sh -c "cd /work/parts/$label && mcopy -s -p -i $img ./* ::/"
      fi
      ;;
    *) echo "Unsupported file system type $fstype for $mnt"; exit 1 ;;
  esac
  dd if="$TOOLS$img" of="$W/disk.img" bs=512 seek="$start" conv=notrunc,sparse status=none
  rm -f "$TOOLS$img"
done

mv "$W/disk.img" "$OUT/disk.img"
chmod 644 "$OUT/disk.img"
echo "==> disk.img: $(du -h --apparent-size "$OUT/disk.img" | cut -f1) ($(du -h "$OUT/disk.img" | cut -f1) allocated)"
