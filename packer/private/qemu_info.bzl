"""Describes the QEMU installation available on the host."""

QemuInfo = provider(
    doc = "Absolute paths to a host QEMU installation.",
    fields = {
        "bin_dir": "string: directory holding qemu-img (prepended to PATH for packer).",
        "system_binaries": "dict[arch, string]: qemu-system-<arch> per guest arch.",
        "efi_code": "dict[arch, string]: UEFI firmware code image per guest arch.",
        "efi_vars": "dict[arch, string]: UEFI variable store template per guest arch.",
        "host_arch": "string: host CPU arch (x86_64 or aarch64).",
        "accelerator": "string: best accelerator for a guest matching host_arch.",
    },
)

def _host_qemu_info_impl(ctx):
    return [QemuInfo(
        bin_dir = ctx.attr.bin_dir,
        system_binaries = ctx.attr.system_binaries,
        efi_code = ctx.attr.efi_code,
        efi_vars = ctx.attr.efi_vars,
        host_arch = ctx.attr.host_arch,
        accelerator = ctx.attr.accelerator,
    )]

host_qemu_info = rule(
    implementation = _host_qemu_info_impl,
    attrs = {
        "accelerator": attr.string(mandatory = True),
        "bin_dir": attr.string(mandatory = True),
        "efi_code": attr.string_dict(),
        "efi_vars": attr.string_dict(),
        "host_arch": attr.string(mandatory = True),
        "system_binaries": attr.string_dict(),
    },
)
