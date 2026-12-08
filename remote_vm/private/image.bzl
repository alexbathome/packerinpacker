"""Rules that build a bootable disk image, step by step, each cached on its own.

    rootfs ──┬──► initramfs ──┐
             │                ├──► disk_image (raw, GPT) ──► boot test (packer_qemu_vm)
             └────────────────┤
    efi_bootloader (ESP) ─────┘

`rootfs`, `initramfs` and `disk_image` need root (chroot, dpkg maintainer
scripts, mkfs on real file systems) so they run in a throwaway VM via
vm_action. `efi_bootloader` only copies signed binaries out of .debs and
writes grub.cfg, so it runs on the host.

All rules transition to linux/<arch> themselves (rule-level cfg), so a target
built directly and the same target used by another rule are one build.
"""

load(":vm_action.bzl", "PACKER_TOOLCHAIN_TYPE", "VM_ATTRS", "guest_platform", "vm_action")

_TAR_TOOLCHAIN_TYPE = "@tar.bzl//tar/toolchain:type"

# Debian architecture names and EFI binary suffixes per guest arch.
_DEB_ARCH = {"aarch64": "arm64", "x86_64": "amd64"}
_EFI_SUFFIX = {"aarch64": "aa64", "x86_64": "x64"}
_GRUB_ARCH = {"aarch64": "arm64", "x86_64": "x86_64"}

_TARBALL = [".tar", ".tar.gz", ".tar.xz", ".tar.zst"]

InitramfsInfo = provider(
    doc = "An initramfs and the kernel it was built for.",
    fields = {
        "initrd": "File: the initramfs image.",
        "kernel_version": "string: e.g. 6.12.117+deb13-arm64.",
    },
)

EspInfo = provider(
    doc = "Contents of an EFI system partition.",
    fields = {
        "tar": "File: tarball of the ESP's contents (EFI/BOOT/..., EFI/debian/grub.cfg).",
        "kernel_version": "string: the kernel grub.cfg boots.",
    },
)

# ---- rootfs -----------------------------------------------------------------

def _rootfs_impl(ctx):
    if not ctx.file.base and not ctx.files.debs:
        fail("rootfs needs `debs`, a `base`, or both")
    out = ctx.actions.declare_file(ctx.label.name + ".tar")
    log = vm_action(
        ctx,
        script = ctx.file._guest_script,
        inputs = [("tools.tar", ctx.file.tools)] +
                 ([("base.tar", ctx.file.base)] if ctx.file.base else []) +
                 [("debs/" + f.basename, f) for f in ctx.files.debs] +
                 [("layers/{}-{}".format(("00" + str(i))[-3:], f.basename), f) for i, f in enumerate(ctx.files.layers)],
        outputs = {"rootfs.tar": out},
        env = {
            "DEB_ARCH": _DEB_ARCH[ctx.attr.arch],
            "SUITE": ctx.attr.suite,
            "HOSTNAME": ctx.attr.hostname,
        },
        mnemonic = "Rootfs",
        progress_message = "Installing packages into a rootfs in a VM for %{label}",
    )
    return [
        DefaultInfo(files = depset([out])),
        OutputGroupInfo(logs = depset([log])),
    ]

rootfs = rule(
    implementation = _rootfs_impl,
    cfg = guest_platform,
    doc = """Installs `debs` into a root file system, maintainer scripts and all.

Without `base`, starts from nothing. With `base` (another rootfs), starts from
that and installs `debs` on top, like an image layer: a child image keeps the
base's kernel, packages and DKMS modules.

rules_distroless' own rootfs (`flatten`) only extracts package contents, which
is fine for containers but not for a machine that boots: users, systemd units
and kernel hooks come from maintainer scripts. This runs `mmdebstrap` over the
debs (offline, from a local repo of exactly those debs), then extracts
`layers` on top (e.g. dkms_build outputs) and runs `depmod` for every kernel.

Host keys and the initramfs are removed: sshd keys must be unique per machine
(cloud-init regenerates them), and `initramfs` builds the initrd as its own
cached step. Outputs `<name>.tar`.
""",
    attrs = VM_ATTRS | {
        "base": attr.label(
            doc = "A rootfs to start from (a parent image's `rootfs` output).",
            allow_single_file = _TARBALL,
        ),
        "debs": attr.label_list(
            doc = "Every .deb to install, dependencies included (e.g. `@image//:debs`). " +
                  "Without `base`, include the distro's Essential: yes packages. " +
                  "With `base`, debs already installed at the same version are skipped.",
            allow_files = [".deb"],
        ),
        "layers": attr.label_list(
            doc = "Tarballs extracted over the installed system, in order (e.g. dkms_build outputs).",
            allow_files = _TARBALL,
        ),
        "tools": attr.label(
            doc = "Tools chroot (rules_distroless `flatten`) with mmdebstrap, apt and apt-utils.",
            allow_single_file = _TARBALL,
            mandatory = True,
        ),
        "suite": attr.string(doc = "Debian suite the debs come from (mmdebstrap uses it for merged-/usr setup).", default = "trixie"),
        "hostname": attr.string(default = "debian"),
        "_guest_script": attr.label(default = ":rootfs.sh", allow_single_file = True),
    },
    toolchains = [PACKER_TOOLCHAIN_TYPE],
)

# ---- initramfs --------------------------------------------------------------

def _initramfs_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".img")
    log = vm_action(
        ctx,
        script = ctx.file._guest_script,
        inputs = [("rootfs.tar", ctx.file.rootfs)],
        outputs = {"initrd.img": out},
        env = {"KERNEL_VERSION": ctx.attr.kernel_version},
        mnemonic = "Initramfs",
        progress_message = "Building initramfs in a VM for %{label}",
    )
    return [
        DefaultInfo(files = depset([out])),
        OutputGroupInfo(logs = depset([log])),
        InitramfsInfo(initrd = out, kernel_version = ctx.attr.kernel_version),
    ]

initramfs = rule(
    implementation = _initramfs_impl,
    cfg = guest_platform,
    doc = "Runs the rootfs' own `mkinitramfs` for `kernel_version`, chrooted into the rootfs. Outputs `<name>.img`.",
    attrs = VM_ATTRS | {
        "rootfs": attr.label(
            doc = "A `rootfs` with initramfs-tools and the kernel's modules installed.",
            allow_single_file = _TARBALL,
            mandatory = True,
        ),
        "kernel_version": attr.string(doc = "e.g. 6.12.117+deb13-arm64", mandatory = True),
        "_guest_script": attr.label(default = ":initramfs.sh", allow_single_file = True),
    },
    toolchains = [PACKER_TOOLCHAIN_TYPE],
)

# ---- efi_bootloader ---------------------------------------------------------

def _efi_bootloader_impl(ctx):
    tar = ctx.toolchains[_TAR_TOOLCHAIN_TYPE]
    out = ctx.actions.declare_file(ctx.label.name + ".tar")

    # {efi} / {grub_arch} placeholders let one default serve every arch.
    fmt = {"efi": _EFI_SUFFIX[ctx.attr.arch], "grub_arch": _GRUB_ARCH[ctx.attr.arch]}
    inputs = [ctx.file.shim, ctx.file.grub, ctx.file.fstab]
    env = {
        "BSDTAR": tar.tarinfo.binary.path,
        "EFI_SUFFIX": fmt["efi"],
        "EFI_VENDOR": ctx.attr.efi_vendor,
        "SHIM_DEB": ctx.file.shim.path,
        "SHIM_FILE": ctx.attr.shim_file.format(**fmt),
        "GRUB_DEB": ctx.file.grub.path,
        "GRUB_FILE": ctx.attr.grub_file.format(**fmt),
        "FSTAB": ctx.file.fstab.path,
        "KERNEL_VERSION": ctx.attr.kernel_version,
        "CMDLINE": ctx.attr.cmdline,
        "OUT": out.path,
    }
    if ctx.file.mok_manager:
        inputs.append(ctx.file.mok_manager)
        env["MM_DEB"] = ctx.file.mok_manager.path
        env["MM_FILE"] = ctx.attr.mok_manager_file.format(**fmt)

    ctx.actions.run(
        executable = ctx.executable._script,
        inputs = depset(inputs, transitive = [tar.default.files]),
        outputs = [out],
        env = env,
        mnemonic = "EfiBootloader",
        progress_message = "Assembling ESP for %{label}",
    )
    return [
        DefaultInfo(files = depset([out])),
        EspInfo(tar = out, kernel_version = ctx.attr.kernel_version),
    ]

efi_bootloader = rule(
    implementation = _efi_bootloader_impl,
    cfg = guest_platform,
    doc = """EFI system partition contents for UEFI + Secure Boot via shim.

Layout (removable-media path, so it boots without NVRAM boot entries):

    EFI/BOOT/BOOT<EFI>.EFI     shim (Microsoft-signed)
    EFI/BOOT/grub<efi>.efi     GRUB (distro-signed), loaded by shim
    EFI/BOOT/mm<efi>.efi       MokManager, for enrolling your own keys later
    EFI/<vendor>/grub.cfg      generated: boots kernel_version from the root fs

The distro-signed GRUB has /EFI/<efi_vendor> as its built-in prefix, which
is why grub.cfg goes there. grub.cfg finds the root file system the same way
fstab names it (`LABEL=` or `UUID=` on the `/` line), and passes the same
`root=` to the kernel. `*_file` attrs are paths inside the debs' data.tar;
`{efi}` (aa64, x64) and `{grub_arch}` (arm64, x86_64) are substituted.
Defaults match Debian; see //remote_vm/examples/matrix for Ubuntu's.
Outputs `<name>.tar`.
""",
    attrs = {
        "arch": attr.string(values = ["x86_64", "aarch64"], mandatory = True),
        "efi_vendor": attr.string(doc = "Directory under EFI/ the signed GRUB reads grub.cfg from.", default = "debian"),
        "shim": attr.label(doc = "shim-signed .deb.", allow_single_file = [".deb"], mandatory = True),
        "shim_file": attr.string(default = "./usr/lib/shim/shim{efi}.efi.signed"),
        "mok_manager": attr.label(doc = "Deb holding the signed MokManager (Debian: shim-helpers-<arch>-signed; Ubuntu: shim-signed).", allow_single_file = [".deb"]),
        "mok_manager_file": attr.string(default = "./usr/lib/shim/mm{efi}.efi.signed"),
        "grub": attr.label(doc = "grub-efi-<arch>-signed .deb.", allow_single_file = [".deb"], mandatory = True),
        "grub_file": attr.string(default = "./usr/lib/grub/{grub_arch}-efi-signed/grub{efi}.efi.signed"),
        "fstab": attr.label(doc = "The image's fstab; its `/` line decides how GRUB and the kernel find root.", allow_single_file = True, mandatory = True),
        "kernel_version": attr.string(mandatory = True),
        "cmdline": attr.string(doc = "Extra kernel command line (root= is added).", default = "ro"),
        "_script": attr.label(
            default = ":make_esp.sh",
            executable = True,
            cfg = "exec",
            allow_single_file = True,
        ),
    },
    toolchains = [_TAR_TOOLCHAIN_TYPE],
)

# ---- disk_image -------------------------------------------------------------

def _disk_image_impl(ctx):
    initrd = ctx.attr.initramfs[InitramfsInfo]
    esp = ctx.attr.esp[EspInfo]
    if initrd.kernel_version != esp.kernel_version:
        fail("initramfs is for {} but the bootloader boots {}".format(initrd.kernel_version, esp.kernel_version))

    out = ctx.actions.declare_file(ctx.label.name + ".img")
    log = vm_action(
        ctx,
        script = ctx.file._guest_script,
        inputs = [
            ("tools.tar", ctx.file.tools),
            ("rootfs.tar", ctx.file.rootfs),
            ("initrd.img", initrd.initrd),
            ("esp.tar", esp.tar),
            ("layout.sfdisk", ctx.file.sfdisk),
            ("fstab", ctx.file.fstab),
        ],
        outputs = {"disk.img": out},
        env = {
            "KERNEL_VERSION": initrd.kernel_version,
            "DISK_SIZE": ctx.attr.image_size,
            "ESP_MOUNTPOINT": ctx.attr.esp_mountpoint,
        },
        mnemonic = "DiskImage",
        progress_message = "Assembling disk image in a VM for %{label}",
    )
    return [
        DefaultInfo(files = depset([out])),
        OutputGroupInfo(logs = depset([log])),
    ]

disk_image = rule(
    implementation = _disk_image_impl,
    cfg = guest_platform,
    doc = """Assembles a raw, partitioned, bootable disk image.

`sfdisk` (an sfdisk script) lays out the partition table; `fstab` says what
goes on each partition. Every fstab line must name its file system by
`LABEL=<x>`, and the partition holding it must be `name="<x>"` in the sfdisk
script. The label is set on the new file system (ext4, vfat).

The rootfs is split along fstab's mount points (deepest first), the ESP
contents go to `esp_mountpoint`, the initramfs to /boot/initrd.img-<kver>,
and fstab to /etc/fstab. File systems are built from directories (mkfs.ext4
-d, mtools), so no loop devices or mounts are needed. Outputs `<name>.img`.

For reproducible images, fix `label-id:` and each partition's `uuid=` in the
sfdisk script; file system UUIDs are derived from the labels.
""",
    attrs = VM_ATTRS | {
        "rootfs": attr.label(allow_single_file = _TARBALL, mandatory = True),
        "initramfs": attr.label(providers = [InitramfsInfo], mandatory = True),
        "esp": attr.label(providers = [EspInfo], mandatory = True),
        "sfdisk": attr.label(doc = "sfdisk script (GPT layout).", allow_single_file = True, mandatory = True),
        "fstab": attr.label(allow_single_file = True, mandatory = True),
        "image_size": attr.string(doc = "Disk size, e.g. 4G (truncate(1) syntax).", mandatory = True),
        "esp_mountpoint": attr.string(default = "/boot/efi"),
        "tools": attr.label(
            doc = "Tools chroot (rules_distroless `flatten`) with fdisk, e2fsprogs, dosfstools and mtools.",
            allow_single_file = _TARBALL,
            mandatory = True,
        ),
        "_guest_script": attr.label(default = ":disk_image.sh", allow_single_file = True),
    },
    toolchains = [PACKER_TOOLCHAIN_TYPE],
)
