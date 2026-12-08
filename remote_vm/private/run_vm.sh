#!/usr/bin/env bash
# Host side of vm_action: stage inputs, then `packer build`. Inputs (env):
#   PACKER, PACKER_PLUGIN_DIR, QEMU_BIN_DIR, TEMPLATE, VM_IMAGE, STAGE_MANIFEST, LOG
# STAGE_MANIFEST lines are "<path under the stage dir>\t<execroot-relative file>".
set -euo pipefail

work="$(mktemp -d "${TMPDIR:-/tmp}/packerinpacker.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# Everything the guest needs goes into one directory, uploaded in one go.
stage="$work/stage"
while IFS=$'\t' read -r dest src; do
  [ -n "$dest" ] || continue
  mkdir -p "$(dirname "$stage/$dest")"
  ln -s "$PWD/$src" "$stage/$dest"
done <"$STAGE_MANIFEST"

# Packer shells out to qemu-img, so the host QEMU must be on PATH.
export PATH="${QEMU_BIN_DIR}:${PATH}"

# Keep Packer away from the user's ~/.config/packer, ~/.cache, and checkpoint calls.
export HOME="$work/home"
export PACKER_CONFIG_DIR="$work/config"
export PACKER_CACHE_DIR="$work/cache"
export PACKER_PLUGIN_PATH="$PWD/$PACKER_PLUGIN_DIR"
export CHECKPOINT_DISABLE=1
export PACKER_LOG=1
export PACKER_LOG_PATH="$work/packer-debug.log"
mkdir -p "$HOME"

# Packer's QEMU plugin always passes `-F qcow2` for the backing file. For raw
# images (e.g. disk_image output), put a thin qcow2 overlay in between.
as_qcow2() {
  local img="$1"
  if qemu-img info --output=json "$img" | grep -q '"format": "raw"'; then
    qemu-img create -q -f qcow2 -b "$img" -F raw "$work/base.qcow2"
    echo "$work/base.qcow2"
  else
    echo "$img"
  fi
}
image="$(as_qcow2 "$PWD/$VM_IMAGE")"

if ! "$PACKER" build \
    -color=false \
    -var "image=$image" \
    -var "output_dir=$work/output" \
    -var "exec_root=$PWD" \
    -var "stage_dir=$stage" \
    "$TEMPLATE" >"$LOG" 2>&1; then
  cat "$LOG" >&2
  echo "---- last 100 lines of packer debug log ----" >&2
  tail -n 100 "$PACKER_LOG_PATH" >&2 || true
  exit 1
fi
