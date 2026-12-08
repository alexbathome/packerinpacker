#!/usr/bin/env bash
# Runs `packer build` for packer_qemu_vm. Inputs come from the environment:
#   PACKER, PACKER_PLUGIN_DIR, QEMU_BIN_DIR, TEMPLATE, IMAGE, LOG
set -euo pipefail

work="$(mktemp -d "${TMPDIR:-/tmp}/packerinpacker.XXXXXX")"
trap 'rm -rf "$work"' EXIT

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
image="$(as_qcow2 "$PWD/$IMAGE")"

if ! "$PACKER" build \
    -color=false \
    -var "image=$image" \
    -var "output_dir=$work/output" \
    "$TEMPLATE" >"$LOG" 2>&1; then
  cat "$LOG" >&2
  echo "---- last 100 lines of packer debug log ----" >&2
  tail -n 100 "$PACKER_LOG_PATH" >&2 || true
  exit 1
fi
