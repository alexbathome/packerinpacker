# 004: Building a bootable disk image

Status: prototype, arm64 first. Example: `//remote_vm/examples/image`.

## Pipeline

```
@image//:debs ──► rootfs ──┬──► initramfs ──┐
dkms_build ───────┘ (layers) │                ├──► disk_image ──► boot_test
@efi_boot debs ──► efi_bootloader (ESP) ─────┘       ▲
                    fstab ───────────────────────────┤
                    layout.sfdisk ───────────────────┘
```

Every step is its own action, so each is cached on its own. Changing the
kernel command line re-runs only `efi_bootloader` + `disk_image`; adding a
package re-runs `rootfs` onward; DKMS builds only re-run when their inputs do.

| Step | Where | Why there |
|---|---|---|
| `rootfs` | VM | dpkg maintainer scripts need a chroot (root). |
| `initramfs` | VM | `mkinitramfs` runs chrooted into the rootfs, using the rootfs' own hooks/binaries. |
| `efi_bootloader` | host | Copies signed binaries out of .debs and writes grub.cfg; no root needed. |
| `disk_image` | VM | Uses Linux tools (sfdisk, mkfs.ext4, mtools) from a pinned tools chroot. Needs no loop devices or mounts, so it could later run directly on a Linux exec platform. |

All image rules transition to `linux/<arch>` at the rule level (`cfg =`), so a
target requested directly and the same target used by another rule are one
build. (Per-attribute transitions would build e.g. `rootfs` twice in
`bazel build //images:rootfs //images:disk`.)

## rootfs: why not rules_distroless' `flatten`?

`flatten` extracts each package's `data.tar` and nothing else. That's right for
containers, but a machine that boots needs what maintainer scripts do: system
users, systemd unit enablement, alternatives, kernel postinst, ca-certificates,
etc. `rootfs` runs `mmdebstrap --variant=custom` over **exactly the debs
rules_distroless resolved** (a local flat repo built with `apt-ftparchive`),
so versions stay locked by `MODULE.bazel.lock` and no network is used.

After install it extracts `layers` (e.g. `dkms_build` outputs) and runs
`depmod`, then removes things that must not be baked in:

- `/etc/ssh/ssh_host_*`: must be unique per machine (cloud-init regenerates).
- `/boot/initrd.img-*`: built by the `initramfs` step instead.
- `/etc/apt/sources.list`: pointed at the build's local repo.

The package set must list Debian's `Essential: yes` packages explicitly;
rules_distroless only follows `Depends`.

## Bootloader: UEFI + shim + GRUB

ESP layout (removable-media path, boots with no NVRAM entries):

```
EFI/BOOT/BOOTAA64.EFI   shim, Microsoft-signed (shim-signed)
EFI/BOOT/grubaa64.efi   GRUB, Debian-signed (grub-efi-arm64-signed); shim loads it from its own dir
EFI/BOOT/mmaa64.efi     MokManager (shim-helpers-arm64-signed), for enrolling our module-signing key later
EFI/debian/grub.cfg     generated
```

Debian's signed GRUB has `/EFI/debian` as its built-in prefix, so it reads
`EFI/debian/grub.cfg` from the ESP. That config finds the root file system the
way fstab names it (`search --label` / `--fs-uuid`) and boots
`/boot/vmlinuz-<kver>` + `/boot/initrd.img-<kver>` with `root=<same spec>`.
There's no `/boot/grub` and no `grub-install`; nothing in the boot path runs
in the image at build time.

Secure Boot chain: firmware db (Microsoft) → shim → GRUB (Debian key in shim)
→ kernel (Debian key) → modules. Our DKMS modules will be signed with our own
key enrolled as a MOK (see 003-module-signing.md).

## Partitioning: sfdisk script + fstab

Two user-authored files describe the disk:

- `layout.sfdisk`: GPT partition table in sfdisk's script format.
- `fstab`: installed as `/etc/fstab`, and also tells `disk_image` what goes
  where.

The link between them is a naming convention: an fstab line
`LABEL=<x> <mountpoint> <type>` is built on the partition named `"<x>"` in the
sfdisk script, and the file system gets label `<x>`. `disk_image`:

1. `truncate` + `sfdisk` the script onto a sparse file.
2. Extracts rootfs, adds initrd, fstab, and the ESP at `esp_mountpoint`.
3. Splits the tree along fstab's mount points, deepest first.
4. Builds each file system from its directory (`mkfs.ext4 -d`, `mkfs.vfat` +
   `mcopy`) and `dd`s it into place.

Labels (not UUIDs) keep the files hand-writable and the image reproducible.
Caveat: two disks made from the same image share labels/UUIDs; if machines
ever have two such disks attached, regenerate identifiers on first boot
(e.g. systemd-repart) or use per-machine images.

Reproducibility: fix `label-id:` and partition `uuid=` in the sfdisk script;
file system UUIDs and ext4 hash seeds are derived from labels;
`SOURCE_DATE_EPOCH=0` is set for mmdebstrap, mkinitramfs and mke2fs
(`E2FSPROGS_FAKE_TIME`), and `mkfs.vfat --invariant` is used. Bit-for-bit
reproducibility isn't verified yet.

## Base and child images

`rootfs(base = ...)` starts from another rootfs instead of from nothing, then
installs `debs` (with `dpkg -i --skip-same-version`, maintainer scripts run,
services blocked by `policy-rc.d`) and extracts `layers`. That's the
inheritance model, the same idea as container image layers:

```
base.rootfs  = mmdebstrap(base debs) + DKMS layer + depmod
child.rootfs = base.rootfs + child debs + child layers (e.g. /etc/motd) + depmod
```

The child keeps the base's kernel, packages and DKMS modules without
rebuilding any of them. It gets its own initramfs (its layers may change
what goes in) and reuses the base's ESP (same kernel, fstab and cmdline).
Changing the child only rebuilds child steps; changing the base rebuilds
both, which is what you want.

## Image matrix: releases x arches

`//remote_vm/examples/matrix` builds every image for Ubuntu 22.04, 24.04 and
26.04 on amd64 and arm64, using two legacy macros in `matrix.bzl`:

```starlark
base_image(name = "base")                 # base_ubuntu_2204_amd64, ..., base_ubuntu_2604_arm64

child_image(
    name = "child",
    base = "//remote_vm/examples/matrix/base",
    layers = [":files"],                    # tar() with etc/motd
)                                           # child_ubuntu_2204_amd64, ...
```

- The matrix lives in one place: `DISTROS` (release -> suite, kernel) and
  `ARCHES` in `matrix.bzl`, plus the package sets in `ubuntu.MODULE.bazel`
  (included from the root MODULE.bazel). Adding a release means one entry
  in each.
- Each variant's steps are separate targets (`<variant>.rootfs`, `.dkms`,
  `.esp`, `.initramfs`, `.boot_test`), so `bazel query` shows them and each
  is cached on its own. `<name>` is a filegroup of every variant's disk.
- `child_image` finds the base's per-variant targets by naming convention
  (`<base>_<release>_<arch>.rootfs` / `.esp`), so child authors only name
  the base.
- Per-release package sets: `@<release>_base` (image), `@<release>_build`
  (DKMS chroot: the release's own gcc + `linux-headers-<kver>`, so modules
  are built with the compiler the kernel was), `@<release>_dkms`,
  `@<release>_efi`, plus one `@ubuntu_tools` (mmdebstrap, sfdisk, mkfs).
  One set covers both arches; the guest transition picks the arch.

Ubuntu vs Debian differences handled by `efi_bootloader` parameters: shim is
`shim<efi>.efi.signed.latest`, MokManager is `mm<efi>.efi` inside
`shim-signed`, and signed GRUB reads `/EFI/ubuntu/grub.cfg`.

Costs to know about:

- rules_distroless evaluates every `apt` tag in one extension run and downloads
  each source's Packages *and* Contents index, so adding releases slows down
  (one-time, then cached) resolution for every build. Sources are kept to
  `<release>` + `<release>-updates`.
- The build VM's arch must match the image's, since chroots run natively.
  amd64 variants on Apple Silicon run under TCG emulation (slow); build them
  on x86 Linux/EC2. (Alternative: qemu-user binfmt inside an arm64 VM.)
- 6 variants x ~5 VM steps each is a lot of VM boots on a cold cache. That is
  the main argument for the remote cache and for the EC2 layer running steps
  in parallel.

## Boot test

`packer_qemu_vm(image = ":disk")` boots the image under QEMU with UEFI
(edk2): firmware → shim → GRUB → kernel + initramfs → systemd → cloud-init
creates the test user → Packer SSHes in, loads the DKMS module, checks
`systemctl is-system-running`.

## Open questions / next steps

- Image packages should include `zstd` (mkinitramfs falls back to gzip
  without it).

- Output size: the raw image is downloaded from the VM in full (not sparse).
  Compress in the guest and decompress with bazel_lib's zstd toolchain?
- x86_64: same rules; needs the amd64 package sets and a Linux/EC2 run (TCG on
  a Mac is slow).
- The EC2 outer layer: `vm_action`'s runner is where "launch an EC2 instance
  and run the nested Packer there" plugs in.
- Cache keys still contain host-specific absolute paths (host QEMU), see 001.
