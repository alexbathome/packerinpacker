"""Image matrix: one image per (Ubuntu release, arch), and child images built on them.

    base_image(name = "base")      ->  base_ubuntu_2204_amd64, base_ubuntu_2204_arm64, ...
    child_image(name = "child",    ->  child_ubuntu_2204_amd64, child_ubuntu_2204_arm64, ...
                base = "//...:base")   each built on the matching base variant

Every variant `<name>_<release>_<arch>` is a raw disk image. Its steps are
separate targets, so `bazel query` shows them and each is cached on its own:

    <variant>.dkms        (base only) DKMS modules for the release's kernel
    <variant>.rootfs      packages + layers, maintainer scripts run
    <variant>.esp         (base only) shim + GRUB + grub.cfg; children reuse the base's
    <variant>.initramfs   from this variant's rootfs
    <variant>             the disk image
    <variant>.boot_test   boots it in QEMU (manual: slow, and amd64 is emulated on Apple Silicon)

`<name>` itself is a filegroup of every variant's disk image.

To add a release: add it to DISTROS here and to _RELEASES in
ubuntu.MODULE.bazel (package sets are created there).
"""

load("//packer:defs.bzl", "packer_qemu_vm")
load("//remote_vm:defs.bzl", "disk_image", "dkms_build", "efi_bootloader", "initramfs", "rootfs")

# Releases the base image is built for, and the kernel each one ships.
DISTROS = {
    "ubuntu_2204": struct(suite = "jammy", kernel = "5.15.0-204-generic"),
    "ubuntu_2404": struct(suite = "noble", kernel = "6.8.0-151-generic"),
    "ubuntu_2604": struct(suite = "resolute", kernel = "7.0.0-44-generic"),
}

ARCHES = {
    "amd64": struct(
        qemu = "x86_64",
        vm_image = "@debian_13_genericcloud_amd64//file",
        console = "ttyS0",
        grub_package = "grub-efi-amd64-signed",
    ),
    "arm64": struct(
        qemu = "aarch64",
        vm_image = "@debian_13_genericcloud_arm64//file",
        console = "ttyAMA0",
        grub_package = "grub-efi-arm64-signed",
    ),
}

_TOOLS = "@ubuntu_tools//:flat"
_LAYOUT = Label(":layout.sfdisk")
_FSTAB = Label(":fstab")

_BOOT_TEST_COMMANDS = [
    "uname -a",
    "cat /etc/os-release",
    "findmnt -no SOURCE,TARGET,FSTYPE /",
        "findmnt -no SOURCE,TARGET,FSTYPE /boot/efi",
    "sudo modprobe v4l2loopback && lsmod | grep v4l2loopback",
    "systemctl is-system-running --wait || systemctl --failed --no-pager",
]

def _variants(name):
    """[(variant name, distro key, arch key)] for every cell of the matrix."""
    return [
        ("{}_{}_{}".format(name, d, a), d, a)
        for d in DISTROS
        for a in ARCHES
    ]

def _image(variant, distro, arch, *, rootfs_target, esp, image_size, boot_test_commands, visibility, tags):
    """initramfs + disk image + boot test for one variant."""
    vm = {"arch": ARCHES[arch].qemu, "vm_image": ARCHES[arch].vm_image}
    initramfs(
        name = variant + ".initramfs",
        kernel_version = DISTROS[distro].kernel,
        rootfs = rootfs_target,
        tags = tags,
        **vm
    )
    disk_image(
        name = variant,
        esp = esp,
        fstab = _FSTAB,
        initramfs = ":" + variant + ".initramfs",
        rootfs = rootfs_target,
        sfdisk = _LAYOUT,
        image_size = image_size,
        tools = _TOOLS,
        tags = tags,
        visibility = visibility,
        **vm
    )
    packer_qemu_vm(
        name = variant + ".boot_test",
        arch = ARCHES[arch].qemu,
        commands = boot_test_commands,
        image = ":" + variant,
        tags = tags + ["manual"],
        uefi = True,
    )

def base_image(name, *, image_size = "4G", visibility = ["//visibility:public"], tags = []):
    """The base image, for every release and arch in the matrix.

    Each variant: the release's `<release>_base` packages (kernel, systemd,
    cloud-init, sshd, vim, curl, jq, ...), plus the release's DKMS modules
    built against its kernel, booted via shim + GRUB.

    Args:
      name: prefix for the variants (`<name>_<release>_<arch>`).
      image_size: disk image size.
      visibility: for the variants' rootfs and ESP, so child images elsewhere can use them.
      tags: added to every target.
    """
    for variant, d, a in _variants(name):
        distro = DISTROS[d]
        arch = ARCHES[a]
        vm = {"arch": arch.qemu, "vm_image": arch.vm_image}

        dkms_build(
            name = variant + ".dkms",
            chroot = "@{}_build//:flat".format(d),
            debs = ["@{}_dkms//:debs".format(d)],
            kernel_versions = [distro.kernel],
            tags = tags,
            **vm
        )
        rootfs(
            name = variant + ".rootfs",
            debs = ["@{}_base//:debs".format(d)],
            layers = [":" + variant + ".dkms"],
            suite = distro.suite,
            tools = _TOOLS,
            tags = tags,
            visibility = visibility,
            **vm
        )
        efi_bootloader(
            name = variant + ".esp",
            arch = arch.qemu,
            cmdline = "ro console=tty0 console=" + arch.console,
            # Ubuntu's signed GRUB reads /EFI/ubuntu/grub.cfg; shim-signed ships
            # shim as *.signed.latest and the signed MokManager as mm<efi>.efi.
            efi_vendor = "ubuntu",
            fstab = _FSTAB,
            grub = "@{}_efi//{}:deb".format(d, arch.grub_package),
            kernel_version = distro.kernel,
            mok_manager = "@{}_efi//shim-signed:deb".format(d),
            mok_manager_file = "./usr/lib/shim/mm{efi}.efi",
            shim = "@{}_efi//shim-signed:deb".format(d),
            shim_file = "./usr/lib/shim/shim{efi}.efi.signed.latest",
            tags = tags,
            visibility = visibility,
        )
        _image(
            variant,
            d,
            a,
            rootfs_target = ":" + variant + ".rootfs",
            esp = ":" + variant + ".esp",
            image_size = image_size,
            boot_test_commands = _BOOT_TEST_COMMANDS,
            visibility = visibility,
            tags = tags,
        )

    native.filegroup(
        name = name,
        srcs = [":" + v for v, _, _ in _variants(name)],
        tags = tags,
        visibility = visibility,
    )

def child_image(name, base, *, layers = [], debs = {}, image_size = "4G", boot_test_commands = [], visibility = None, tags = []):
    """An image built on every variant of a `base_image`.

    Each child variant starts from the matching base variant's rootfs, so it
    gets the same kernel, packages and DKMS modules, then adds `debs` and
    `layers`. It gets its own initramfs (layers may change what goes in it)
    and reuses the base's ESP (same kernel, fstab and command line).

    Args:
      name: prefix for the variants (`<name>_<release>_<arch>`).
      base: label of the `base_image` (its `name`), e.g. "//images/base:base".
      layers: tarballs to add on top of the base, e.g. a tar() of config files.
      debs: release key (e.g. "ubuntu_2404") -> label list of extra .debs for that
        release, dependencies included (e.g. {"ubuntu_2404": ["@my_2404//:debs"]}).
      image_size: disk image size.
      boot_test_commands: extra commands for the boot tests.
      visibility: for the disk images and the `name` filegroup.
      tags: added to every target.
    """
    base = native.package_relative_label(base)
    for variant, d, a in _variants(name):
        base_variant = "{}_{}_{}".format(base.name, d, a)
        rootfs(
            name = variant + ".rootfs",
            base = base.same_package_label(base_variant + ".rootfs"),
            debs = debs.get(d, []),
            layers = layers,
            suite = DISTROS[d].suite,
            tools = _TOOLS,
            tags = tags,
            arch = ARCHES[a].qemu,
            vm_image = ARCHES[a].vm_image,
        )
        _image(
            variant,
            d,
            a,
            rootfs_target = ":" + variant + ".rootfs",
            esp = base.same_package_label(base_variant + ".esp"),
            image_size = image_size,
            boot_test_commands = _BOOT_TEST_COMMANDS + boot_test_commands,
            visibility = visibility,
            tags = tags,
        )

    native.filegroup(
        name = name,
        srcs = [":" + v for v, _, _ in _variants(name)],
        tags = tags,
        visibility = visibility,
    )
