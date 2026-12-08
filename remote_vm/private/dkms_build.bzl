"""dkms_build: build DKMS kernel modules inside a throwaway QEMU VM.

Inside the VM: extract the `chroot` rootfs, unpack `debs` into it, run
`dkms add` + `dkms autoinstall -k <kver>` for every DKMS source the debs ship,
and download lib/modules/<kver>/updates/dkms/ back out as a tarball.
"""

load(":vm_action.bzl", "PACKER_TOOLCHAIN_TYPE", "VM_ATTRS", "guest_platform", "vm_action")

def _dkms_build_impl(ctx):
    modules_tar = ctx.actions.declare_file(ctx.label.name + ".tar")
    log = vm_action(
        ctx,
        script = ctx.file._guest_script,
        inputs = [("chroot.tar", ctx.file.chroot)] + [("debs/" + f.basename, f) for f in ctx.files.debs],
        outputs = {"modules.tar": modules_tar},
        env = {"KERNEL_VERSIONS": " ".join(ctx.attr.kernel_versions)},
        mnemonic = "DkmsBuild",
        progress_message = "Building DKMS modules in a VM for %{label}",
    )
    return [
        DefaultInfo(files = depset([modules_tar])),
        OutputGroupInfo(logs = depset([log])),
    ]

dkms_build = rule(
    implementation = _dkms_build_impl,
    # Build for linux/<arch>, whether requested directly or as a rootfs layer.
    cfg = guest_platform,
    doc = """Builds the DKMS modules shipped by `debs` for the kernels whose headers are in `chroot`.

Outputs `<name>.tar`: a rootfs layer holding `usr/lib/modules/<kver>/updates/dkms/*.ko*`,
ready to add to an image with `rootfs(layers = ...)` (no depmod output; `rootfs` runs depmod).
`--output_groups=logs` gives the VM log.
""",
    attrs = VM_ATTRS | {
        "chroot": attr.label(
            doc = "Build environment rootfs tarball, e.g. `@vm_chroot//:flat` from rules_distroless. " +
                  "Must contain dkms, a compiler, make, and linux-headers-<kver> for each target kernel.",
            allow_single_file = [".tar", ".tar.gz", ".tar.xz", ".tar.zst"],
            mandatory = True,
        ),
        "debs": attr.label_list(
            doc = "Debs to unpack into the chroot, e.g. `@doca//:debs`. Every top-level " +
                  "/usr/src/<name>-<version>/dkms.conf they ship gets built.",
            allow_files = [".deb"],
            mandatory = True,
        ),
        "kernel_versions": attr.string_list(
            doc = "Kernels to build for (e.g. 6.12.117+deb13-arm64). Empty: every kernel with headers in the chroot.",
        ),
        "_guest_script": attr.label(default = ":dkms_build.sh", allow_single_file = True),
    },
    toolchains = [PACKER_TOOLCHAIN_TYPE],
)
