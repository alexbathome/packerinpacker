"""Repository rule that locates the host's QEMU install.

QEMU is not hermetic yet: this finds qemu-system-* and qemu-img on PATH and
exposes their absolute paths through `@host_qemu//:qemu` (a QemuInfo target).
"""

_ARCHES = ["x86_64", "aarch64"]

# UEFI firmware candidates, relative to the QEMU prefix (Homebrew / upstream
# installs) or absolute (Debian/Ubuntu packages).
_EFI_CODE = {
    "aarch64": ["share/qemu/edk2-aarch64-code.fd", "/usr/share/AAVMF/AAVMF_CODE.fd"],
    "x86_64": ["share/qemu/edk2-x86_64-code.fd", "/usr/share/OVMF/OVMF_CODE_4M.fd", "/usr/share/OVMF/OVMF_CODE.fd"],
}
_EFI_VARS = {
    "aarch64": ["share/qemu/edk2-arm-vars.fd", "/usr/share/AAVMF/AAVMF_VARS.fd"],
    "x86_64": ["share/qemu/edk2-i386-vars.fd", "/usr/share/OVMF/OVMF_VARS_4M.fd", "/usr/share/OVMF/OVMF_VARS.fd"],
}

def _first_existing(rctx, prefix, candidates):
    for c in candidates:
        p = rctx.path(c if c.startswith("/") else "{}/{}".format(prefix, c))
        if p.exists:
            return str(p)
    return None

def _host_arch(rctx):
    arch = rctx.os.arch
    if arch in ("aarch64", "arm64"):
        return "aarch64"
    if arch in ("amd64", "x86_64"):
        return "x86_64"
    fail("Unsupported host arch: " + arch)

def _host_qemu_impl(rctx):
    # Re-run when PATH changes, so a newly installed QEMU gets picked up.
    rctx.getenv("PATH")

    qemu_img = rctx.which("qemu-img")
    if not qemu_img:
        fail("qemu-img not found on PATH. Install QEMU (e.g. `brew install qemu` or `apt install qemu-system qemu-utils`).")

    system_binaries = {}
    efi_code = {}
    efi_vars = {}
    for arch in _ARCHES:
        binary = rctx.which("qemu-system-" + arch)
        if not binary:
            continue
        system_binaries[arch] = str(binary)
        prefix = str(binary.dirname.dirname)
        code = _first_existing(rctx, prefix, _EFI_CODE[arch])
        vars = _first_existing(rctx, prefix, _EFI_VARS[arch])
        if code and vars:
            efi_code[arch] = code
            efi_vars[arch] = vars

    if not system_binaries:
        fail("No qemu-system-{{{}}} found on PATH.".format(",".join(_ARCHES)))

    if rctx.os.name.startswith("mac"):
        accelerator = "hvf"
    elif rctx.path("/dev/kvm").exists:
        accelerator = "kvm"
    else:
        accelerator = "tcg"

    rctx.file("BUILD.bazel", """\
load("{qemu_info_bzl}", "host_qemu_info")

host_qemu_info(
    name = "qemu",
    accelerator = {accelerator},
    bin_dir = {bin_dir},
    efi_code = {efi_code},
    efi_vars = {efi_vars},
    host_arch = {host_arch},
    system_binaries = {system_binaries},
    visibility = ["//visibility:public"],
)
""".format(
        qemu_info_bzl = str(Label(":qemu_info.bzl")),
        accelerator = repr(accelerator),
        bin_dir = repr(str(qemu_img.dirname)),
        efi_code = repr(efi_code),
        efi_vars = repr(efi_vars),
        host_arch = repr(_host_arch(rctx)),
        system_binaries = repr(system_binaries),
    ))

host_qemu = repository_rule(
    implementation = _host_qemu_impl,
    configure = True,
    local = True,
)
