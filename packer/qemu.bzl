"""Building blocks for rules that boot QEMU VMs with Packer (e.g. //remote_vm)."""

load("//packer/private:qemu_info.bzl", _QemuInfo = "QemuInfo")
load(
    "//packer/private:qemu_template.bzl",
    _packer_template = "packer_template",
    _qemu_source = "qemu_source",
)
load("//packer/private:toolchain.bzl", _PackerInfo = "PackerInfo")

PACKER_TOOLCHAIN_TYPE = Label("//packer:toolchain_type")

PackerInfo = _PackerInfo
QemuInfo = _QemuInfo
packer_template = _packer_template
qemu_source = _qemu_source
