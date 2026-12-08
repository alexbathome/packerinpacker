"""Public API for packerinpacker."""

load("//packer/private:qemu_vm.bzl", _packer_qemu_vm = "packer_qemu_vm")

packer_qemu_vm = _packer_qemu_vm
