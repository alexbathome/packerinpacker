"""Public API for building artifacts that need a real (virtual) machine."""

load("//remote_vm/private:dkms_build.bzl", _dkms_build = "dkms_build")
load(
    "//remote_vm/private:image.bzl",
    _EspInfo = "EspInfo",
    _InitramfsInfo = "InitramfsInfo",
    _disk_image = "disk_image",
    _efi_bootloader = "efi_bootloader",
    _initramfs = "initramfs",
    _rootfs = "rootfs",
)

dkms_build = _dkms_build
rootfs = _rootfs
initramfs = _initramfs
efi_bootloader = _efi_bootloader
disk_image = _disk_image

EspInfo = _EspInfo
InitramfsInfo = _InitramfsInfo
