"""packer_qemu_vm: boot a QEMU VM with Packer as a build action."""

load(":qemu_info.bzl", "QemuInfo")
load(":qemu_template.bzl", "packer_template", "qemu_source")

PACKER_TOOLCHAIN_TYPE = Label("//packer:toolchain_type")

def _packer_template(ctx, qemu, packer):
    source = qemu_source(
        qemu = qemu,
        arch = ctx.attr.arch,
        accelerator = ctx.attr.accelerator,
        cpus = ctx.attr.cpus,
        memory = ctx.attr.memory,
        boot_timeout = ctx.attr.boot_timeout,
        instance_id = ctx.label.name,
        uefi = ctx.attr.uefi,
    )
    provisioners = [{"shell": {"inline": ctx.attr.commands}}] if ctx.attr.commands else []
    return packer_template(packer = packer, source = source, provisioners = provisioners)

def _packer_qemu_vm_impl(ctx):
    packer = ctx.toolchains[PACKER_TOOLCHAIN_TYPE].packerinfo
    qemu = ctx.attr._qemu[QemuInfo]

    template = ctx.actions.declare_file(ctx.label.name + ".pkr.json")
    ctx.actions.write(template, json.encode_indent(_packer_template(ctx, qemu, packer)))

    log = ctx.actions.declare_file(ctx.label.name + ".log")
    ctx.actions.run(
        executable = ctx.executable._runner,
        inputs = depset([template, ctx.file.image, packer.packer], transitive = [packer.plugin_files]),
        outputs = [log],
        env = {
            "PACKER": packer.packer.path,
            "PACKER_PLUGIN_DIR": packer.plugin_path,
            "QEMU_BIN_DIR": qemu.bin_dir,
            "TEMPLATE": template.path,
            "IMAGE": ctx.file.image.path,
            "LOG": log.path,
        },
        mnemonic = "PackerQemu",
        progress_message = "Booting VM for %{label}",
    )

    return [DefaultInfo(files = depset([log]))]

packer_qemu_vm = rule(
    implementation = _packer_qemu_vm_impl,
    doc = """Boots a QEMU VM from a cloud disk image with Packer, runs `commands` over SSH, then shuts it down.

The output is `<name>.log`, Packer's build output (including the commands' output).
The image must run cloud-init with the NoCloud datasource enabled (most cloud images do).
""",
    attrs = {
        "image": attr.label(
            doc = "A qcow2 cloud image to boot. It is used as a read-only backing file.",
            allow_single_file = [".qcow2", ".img"],
            mandatory = True,
        ),
        "arch": attr.string(
            doc = "Guest CPU architecture. Must match `image`.",
            values = ["x86_64", "aarch64"],
            mandatory = True,
        ),
        "commands": attr.string_list(
            doc = "Shell commands to run in the guest over SSH once it has booted.",
            default = ["uname -a", "cat /etc/os-release"],
        ),
        "accelerator": attr.string(
            doc = "QEMU accelerator (hvf, kvm, tcg, ...). Empty picks the host's best one for a same-arch guest, else tcg.",
        ),
        "uefi": attr.bool(doc = "Boot x86_64 guests with UEFI firmware (aarch64 always uses UEFI).", default = False),
        "cpus": attr.int(default = 2),
        "memory": attr.int(doc = "Guest memory in MiB.", default = 2048),
        "boot_timeout": attr.string(
            doc = "How long to wait for SSH to come up (Packer duration, e.g. 10m).",
            default = "10m",
        ),
        "_qemu": attr.label(default = "@host_qemu//:qemu", providers = [QemuInfo]),
        "_runner": attr.label(
            default = ":run_packer.sh",
            executable = True,
            cfg = "exec",
            allow_single_file = True,
        ),
    },
    toolchains = [PACKER_TOOLCHAIN_TYPE],
)
