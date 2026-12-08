"""Shared pieces of Packer QEMU templates (HCL in JSON form, *.pkr.json).

Used by packer_qemu_vm and by the //remote_vm rules, so every VM boots the
same way: a disk image as a read-only backing file, cloud-init NoCloud
user-data over Packer's HTTP server, and SSH as a throwaway user.
"""

QEMU_PLUGIN = "github.com/hashicorp/qemu"

SSH_USER = "packer"
SSH_PASSWORD = "packer"

# Served to the guest over Packer's HTTP server and picked up by cloud-init's
# NoCloud datasource (see the -smbios arg below). Creates a throwaway user so
# Packer can SSH in. Only reachable via QEMU user networking on localhost.
_USER_DATA = """\
#cloud-config
users:
  - name: {user}
    plain_text_passwd: {password}
    lock_passwd: false
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
ssh_pwauth: true
""".format(user = SSH_USER, password = SSH_PASSWORD)

def qemu_source(*, qemu, arch, accelerator, cpus, memory, boot_timeout, instance_id, disk_size = None, uefi = False):
    """Returns a `source "qemu"` block that boots `${var.image}`.

    Args:
      qemu: QemuInfo of the host QEMU.
      arch: guest arch, x86_64 or aarch64.
      accelerator: QEMU accelerator; empty picks the host's best for a same-arch guest, else tcg.
      cpus: guest vCPUs.
      memory: guest memory in MiB.
      boot_timeout: how long to wait for SSH (Packer duration).
      instance_id: cloud-init instance id.
      disk_size: grow the guest disk to this size (e.g. "20G"); None keeps the image's size.
      uefi: boot x86_64 guests with UEFI firmware (aarch64 always uses UEFI).
    """
    if arch not in qemu.system_binaries:
        fail("No qemu-system-{} found on the host (have: {})".format(arch, qemu.system_binaries.keys()))

    if not accelerator:
        # Hardware acceleration only works when the guest arch matches the host.
        accelerator = qemu.accelerator if arch == qemu.host_arch else "tcg"

    source = {
        # Boot an existing disk image instead of an installer ISO.
        "iso_url": "${var.image}",
        "iso_checksum": "none",  # Bazel already verified the image.
        "disk_image": True,
        # Write guest changes to a qcow2 overlay; the input image stays untouched.
        "use_backing_file": True,
        "skip_compaction": True,
        "format": "qcow2",
        "output_directory": "${var.output_dir}",
        "vm_name": "disk.qcow2",
        "qemu_binary": qemu.system_binaries[arch],
        "accelerator": accelerator,
        "cpu_model": "host" if accelerator in ("hvf", "kvm") else "max",
        "cpus": cpus,
        "memory": memory,
        "headless": True,
        "http_content": {
            "/user-data": _USER_DATA,
            "/meta-data": "instance-id: {}\n".format(instance_id),
        },
        "qemuargs": [
            ["-smbios", "type=1,serial=ds=nocloud;s=http://{{ .HTTPIP }}:{{ .HTTPPort }}/"],
        ],
        # No installer to drive; just keep retrying SSH until the guest is up.
        "boot_wait": "0s",
        "communicator": "ssh",
        "ssh_username": SSH_USER,
        "ssh_password": SSH_PASSWORD,
        "ssh_timeout": boot_timeout,
        "shutdown_command": "sudo shutdown -P now",
    }
    if disk_size:
        # Grows the overlay; cloud-init's growpart expands the root fs on boot.
        source["disk_size"] = disk_size
    else:
        source["skip_resize_disk"] = True

    if arch == "aarch64":
        source["machine_type"] = "virt"
        uefi = True
    if uefi:
        if arch not in qemu.efi_code:
            fail("No UEFI firmware for {} found next to the host QEMU".format(arch))
        source.update({
            "efi_boot": True,
            "efi_firmware_code": qemu.efi_code[arch],
            "efi_firmware_vars": qemu.efi_vars[arch],
        })
    return source

def packer_template(*, packer, source, provisioners, variables = []):
    """Returns a complete template building `source` with `provisioners`.

    Args:
      packer: PackerInfo from the toolchain.
      source: a qemu_source() block.
      provisioners: list of provisioner blocks, e.g. [{"shell": {"inline": [...]}}].
      variables: extra variable names besides image and output_dir.
    """
    if QEMU_PLUGIN not in packer.plugin_versions:
        fail("The resolved Packer toolchain has no {} plugin".format(QEMU_PLUGIN))

    build = {"sources": ["source.qemu.vm"]}
    if provisioners:
        build["provisioner"] = provisioners

    return {
        # Pin to exactly what the toolchain installed, so a mismatch fails loudly.
        "packer": {"required_plugins": {"qemu": {
            "source": QEMU_PLUGIN,
            "version": "= " + packer.plugin_versions[QEMU_PLUGIN],
        }}},
        "variable": {v: {} for v in ["image", "output_dir"] + variables},
        "source": {"qemu": {"vm": source}},
        "build": build,
    }
