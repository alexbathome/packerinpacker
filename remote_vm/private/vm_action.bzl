"""vm_action: run a script as root inside a throwaway QEMU VM, as one Bazel action.

The runner stages every input into one directory, Packer boots the VM,
uploads that directory to $IN, runs the guest script with `sudo`, and
downloads the files the script wrote to $OUT. Guest scripts can source
$IN/lib.sh (guest_lib.sh) for chroot helpers.
"""

load("//packer:qemu.bzl", _PACKER_TOOLCHAIN_TYPE = "PACKER_TOOLCHAIN_TYPE", "QemuInfo", "packer_template", "qemu_source")

# Re-exported so rules built on vm_action can declare the toolchain.
PACKER_TOOLCHAIN_TYPE = _PACKER_TOOLCHAIN_TYPE

# Where inputs land in the guest, and where guest scripts write outputs.
GUEST_IN = "/tmp/in"
GUEST_OUT = "/tmp/out"

def _guest_platform_impl(_settings, attr):
    # Build guest-side inputs (rules_distroless package sets, rootfs layers)
    # for linux/<arch>, not for the host running Bazel.
    return {"//command_line_option:platforms": str(Label("//remote_vm/platforms:linux_" + attr.arch))}

guest_platform = transition(
    implementation = _guest_platform_impl,
    inputs = [],
    outputs = ["//command_line_option:platforms"],
)

VM_ATTRS = {
    "arch": attr.string(
        doc = "Guest CPU architecture. Must match `vm_image` and the packages being built.",
        values = ["x86_64", "aarch64"],
        mandatory = True,
    ),
    "vm_image": attr.label(
        doc = "qcow2 cloud image to boot as the build VM (cloud-init + NoCloud).",
        allow_single_file = [".qcow2", ".img"],
        mandatory = True,
    ),
    "accelerator": attr.string(doc = "QEMU accelerator; empty picks the best for the host."),
    "cpus": attr.int(default = 4),
    "memory": attr.int(doc = "Guest memory in MiB.", default = 4096),
    "vm_disk_size": attr.string(doc = "Build VM disk size (room for inputs, work and outputs).", default = "20G"),
    "boot_timeout": attr.string(default = "10m"),
    "_qemu": attr.label(default = "@host_qemu//:qemu", providers = [QemuInfo]),
    "_vm_runner": attr.label(
        default = Label(":run_vm.sh"),
        executable = True,
        cfg = "exec",
        allow_single_file = True,
    ),
    "_guest_lib": attr.label(default = Label(":guest_lib.sh"), allow_single_file = True),
}

def vm_action(ctx, *, script, inputs, outputs, env = {}, mnemonic, progress_message):
    """Registers an action that runs `script` as root in a VM.

    Args:
      ctx: rule context; the rule must include VM_ATTRS and the Packer toolchain.
      script: File, the guest script. Runs with IN, OUT and `env` set.
      inputs: list of (path under $IN, File) pairs.
      outputs: dict of path under $OUT -> declared File to download it to.
      env: extra environment for the guest script.
      mnemonic: action mnemonic.
      progress_message: action progress message.

    Returns:
      The File holding Packer's output (includes the guest script's output).
    """
    packer = ctx.toolchains[PACKER_TOOLCHAIN_TYPE].packerinfo
    qemu = ctx.attr._qemu[QemuInfo]

    source = qemu_source(
        qemu = qemu,
        arch = ctx.attr.arch,
        accelerator = ctx.attr.accelerator,
        cpus = ctx.attr.cpus,
        memory = ctx.attr.memory,
        boot_timeout = ctx.attr.boot_timeout,
        instance_id = ctx.label.name,
        disk_size = ctx.attr.vm_disk_size,
    )
    provisioners = [
        {"shell": {"inline": ["mkdir -p {} {}".format(GUEST_IN, GUEST_OUT)]}},
        {"file": {"source": "${var.stage_dir}/", "destination": GUEST_IN + "/"}},
        {"shell": {
            "script": "${var.stage_dir}/script.sh",
            "execute_command": "chmod +x {{ .Path }}; sudo -E env {{ .Vars }} bash {{ .Path }}",
            "environment_vars": ["IN=" + GUEST_IN, "OUT=" + GUEST_OUT] + [
                "{}={}".format(k, v)
                for k, v in env.items()
            ],
        }},
    ] + [
        {"file": {
            "direction": "download",
            "source": GUEST_OUT + "/" + path,
            "destination": "${var.exec_root}/" + f.path,
        }}
        for path, f in outputs.items()
    ]
    template = ctx.actions.declare_file(ctx.label.name + ".pkr.json")
    ctx.actions.write(template, json.encode_indent(packer_template(
        packer = packer,
        source = source,
        provisioners = provisioners,
        variables = ["exec_root", "stage_dir"],
    )))

    staged = [("lib.sh", ctx.file._guest_lib), ("script.sh", script)] + inputs
    manifest = ctx.actions.declare_file(ctx.label.name + ".stage")
    ctx.actions.write(manifest, "".join(["{}\t{}\n".format(dest, f.path) for dest, f in staged]))

    log = ctx.actions.declare_file(ctx.label.name + ".vm.log")
    ctx.actions.run(
        executable = ctx.executable._vm_runner,
        inputs = depset(
            [template, manifest, ctx.file.vm_image, packer.packer] + [f for _, f in staged],
            transitive = [packer.plugin_files],
        ),
        outputs = list(outputs.values()) + [log],
        env = {
            "PACKER": packer.packer.path,
            "PACKER_PLUGIN_DIR": packer.plugin_path,
            "QEMU_BIN_DIR": qemu.bin_dir,
            "TEMPLATE": template.path,
            "VM_IMAGE": ctx.file.vm_image.path,
            "STAGE_MANIFEST": manifest.path,
            "LOG": log.path,
        },
        mnemonic = mnemonic,
        progress_message = progress_message,
    )
    return log
