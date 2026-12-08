# 002: Building DKMS modules in a VM

## Problem

Some packages only ship kernel module *source* and expect DKMS to compile it on
the target machine: NVIDIA DOCA OFED (`mlnx-ofed-kernel-dkms`, `iser-dkms`,
`srp-dkms`, ...), v4l2loopback, ZFS, and so on. We want those modules as
build artifacts, compiled against the kernel our images ship, so the images
don't need a compiler, headers or DKMS at runtime.

DKMS can't run as a normal Bazel action. It wants a real Debian userland
(dpkg, `/usr/src`, `/var/lib/dkms`, `/lib/modules/<kver>/build`), root, and
`chroot`/mounts, and RBE workers don't give us any of that. A throwaway VM
does.

## What DKMS actually produces

Read from the `dkms` source (dkms-project/dkms, `dkms.in`):

| Step | Result |
|---|---|
| `dkms add <dir>` | `/var/lib/dkms/<module>/<version>/source` symlinks to `/usr/src/<module>-<version>` (from the `-dkms` deb). |
| `dkms build -k <kver>` | Builds against `$install_tree/<kver>/build` (default `install_tree=/lib/modules`). Outputs go to `/var/lib/dkms/<module>/<version>/<kver>/<arch>/module/*.ko[.xz\|.gz\|.zst]`. |
| `dkms install -k <kver>` | Copies to `/lib/modules/<kver>/<DEST_MODULE_LOCATION>`. That is `/updates/dkms` on Debian/Ubuntu (`override_dest_module_location`). It runs depmod only if `/lib/modules/<kver>/modules.dep` exists. |
| `dkms autoinstall -k <kver>` | Builds and installs every added module with `AUTOINSTALL=yes`, ordered by `BUILD_DEPENDS`. |
| `dkms mktarball [--binaries-only]` | dkms's own tarball format (`dkms_main_tree/<kver>/<arch>/module/...` plus `dkms_source_tree/` or `dkms_binaries_only/`), loadable with `dkms ldtarball`. |

The compression suffix (`.ko.xz`, etc.) is picked by looking at the modules
already in `/lib/modules/<kver>/`. So if the target kernel's `linux-image` is
present, the output matches its compression.

`mkdeb`, `mkbmdeb` and `mkrpm` (binary module packages) no longer exist in
dkms 3.x, so a "binary-module deb" would have to be built ourselves.

### Recommended output: a rootfs layer tarball

```
usr/lib/modules/<kver>/updates/dkms/<module>.ko[.xz]
```

This is exactly what `dkms install` leaves on a Debian target. It's a plain
tar, so it drops straight into rules_distroless `flatten`, rules_oci layers,
or tar.bzl. It is also architecture- and kernel-specific, as it has to be.
We deliberately don't ship `modules.dep` and friends: those belong to the
whole image and come from running `depmod -a <kver>` when the image is
assembled, or at boot. A `mktarball --binaries-only` output could be added
later for fleets that still run dkms on hosts.

### Kernel targeting

The modules must match the *image's* kernel, not the build VM's. DKMS never
looks at the running kernel when given `-k <kver>`. It only needs
`/lib/modules/<kver>/build`, and Debian's `linux-headers-<kver>` package ships
that as a symlink to `/usr/src/linux-headers-<kver>`. So:

* Put `linux-headers-<kver>` for every target kernel into the chroot package set.
* Call `dkms ... -k <kver>`. The VM can run any kernel. The prototype VM runs
  `6.12.118+deb13-cloud-arm64` and builds for `6.12.117+deb13-arm64`.
* `linux-headers-<kver>` depends on `linux-image-<kver>`, which rules_distroless
  resolves and includes (about 5k module files, most of the 750MB rootfs). That
  bloats the upload, but gives DKMS the real kernel's module compression and
  `Module.symvers`.
* The VM's CPU arch must equal the target arch, because builds are native. To
  build amd64 modules on Apple Silicon you need an x86_64 guest under TCG
  (slow), or cross-compiling (`CROSS_COMPILE`, which DKMS supports poorly).

## Architecture

```
rules_distroless (patched)            this repo
─────────────────────────             ─────────────────────────────────────────
apt.install(dependency_set="vm_chroot") ─► @vm_chroot//:flat (rootfs .tar) ─┐
apt.install(dependency_set="doca")      ─► @doca//:debs (.debs + deps)  ────┤
                                                                            ▼
                                       dkms_build(chroot=..., debs=..., image=...)
                                        │ (attr transition → linux/<arch>)
                                        ▼
                     packer build (host): boot QEMU VM from cloud image
                        file provisioner  ── stage/ (chroot.tar, debs/) ──► /tmp/in
                        shell provisioner (root) ── dkms_build.sh
                        file provisioner (download) ◄── /tmp/out/modules.tar, build.log
                                        ▼
                                <name>.tar   (+ logs output group)
```

### 1. Raw `.deb` targets (rules_distroless patch)

rules_distroless 0.9.4's `deb_import` used `download_and_extract`, so it kept
`control.tar.*` / `data.tar.*` and threw away the `.deb`. `:data` (a
postfixed `content.tar.gz`) and `:control` already exist. The patch
(`patches/rules_distroless-deb-targets-and-flat-repos.patch`) adds:

* `@<pkg repo>//:deb`: the original file, named as in the pool (e.g.
  `mlnx-ofed-kernel-dkms_2610.0.60-1_all.deb`), so many can share a directory.
* `@<set>//<pkg>/<arch>:deb` and `:debs` (the package plus its same-arch
  transitive dependencies), and arch-`select`ed `@<set>//<pkg>:deb|debs`.
* `@<set>//:debs`: every package in the dependency set plus its dependencies.
  This is the "`:doca_debs`" target.

### 2. Flat apt repositories (same patch)

NVIDIA's DOCA repo is a *flat* repo:
`https://linux.mellanox.com/public/repo/doca/<ver>/<distro>/<arch-dir>/Packages`
with `Filename: pool/...` relative to that directory, and no `dists/` tree.
rules_distroless always built `dists/<suite>/<comp>/binary-<arch>/` URLs.
With the patch, a suite ending in `/` marks a flat repo (apt's own syntax):

```starlark
apt.sources_list(
    uris = ["https://linux.mellanox.com/public/repo/doca/3.6.0/debian13"],
    suites = ["arm64-sbsa/"],   # or "x86_64/"; keyed internally as "arm64-sbsa"
    architectures = ["arm64"],
    types = ["deb"],
)
```

Contents indices are skipped for flat repos, since they have none. Note that
rules_distroless doesn't check `Release`/`InRelease` signatures for any repo;
integrity comes from the `SHA256` fields in `Packages`, and the lock.

### DOCA repo facts (3.6.0, checked Dec 2026)

* Versions: `.../repo/doca/<version>/` (e.g. `3.6.0`, `3.6.1`), plus moving
  `latest/`, `latest-3.6-LTS/`, ... aliases. Pin a version.
* Distros: `debian12`, `debian13`, `ubuntu22.04`, `ubuntu24.04`, `ubuntu26.04`, ...
  Each has `x86_64/`, `arm64-sbsa/` (servers) and `arm64-dpu/` (BlueField).
* DKMS packages (debian13/x86_64): `mlnx-ofed-kernel-dkms` (2.9MB, the core:
  mlx5, ib_core, ...), `iser-dkms`, `isert-dkms`, `srp-dkms`,
  `mlnx-nfsrdma-dkms`, `mlnx-nvme-dkms`, `virtiofs-dkms`, `xpmem-dkms`,
  `kernel-mft-dkms`. DOCA also ships its own `dkms` 3.4.3, and
  `mlnx-ofed-kernel-dkms` requires `dkms (>= 3.4.3)`, so the DOCA dependency
  set pulls that in over Debian's 3.2.2.
* `mlnx-ofed-kernel-dkms`'s `dkms.conf` runs `./configure` in `PRE_BUILD`, and
  its `POST_BUILD` installs headers and `Module.symvers` into
  `/usr/src/ofa_kernel-dkms/$arch/$kernelver`. The other DOCA dkms packages
  build against that, so they must be built in the same VM run, after it.
  `dkms autoinstall` handles the ordering via `BUILD_DEPENDS`.

### 3. `dkms_build` rule (`//remote_vm:defs.bzl`)

```starlark
dkms_build(
    name = "mlnx_ofed_kernel",
    arch = "aarch64",                       # VM + target arch
    image = "@debian_13_genericcloud_arm64//file",
    chroot = "@vm_chroot//:flat",           # build env rootfs
    debs = ["@doca//:debs"],                # DKMS sources (+ deps)
    kernel_versions = ["6.12.117+deb13-arm64"],
)
```

* `chroot` and `debs` go through an attribute transition to
  `//remote_vm/platforms:linux_<arch>`, because the rules_distroless hub repos
  `select()` on `@platforms//os:linux` + cpu.
* The rule writes a Packer HCL-JSON template. The runner stages
  `chroot.tar` + `debs/` into one directory, then runs `packer build`.

In-VM steps (`remote_vm/private/dkms_build.sh`, as root):

1. Extract the rootfs to `/srv/chroot`. Fix up what rules_distroless skips
   (it extracts `data.tar` only and runs no maintainer scripts):
   merged-/usr symlinks if missing; `usr/bin/{sh,awk,cc,c++}`, which postinst
   or update-alternatives normally creates; and dpkg's `info/`, `updates/`,
   ... dirs. dpkg also insists on `ldconfig`, so `libc-bin` must be in the
   chroot set even though nothing depends on it.
2. Mount `proc`, and rbind `/sys` and `/dev`.
3. `dpkg --unpack --skip-same-version --force-depends /tmp/debs/*.deb` in the
   chroot. `--unpack` means no postinst, so the packages' DKMS hooks don't try
   to build for the VM's running kernel.
4. `dkms add /usr/src/<m>-<v>` for every top-level `dkms.conf` the debs ship.
5. For each kernel, run `dkms autoinstall -k <kver>`, then
   `dkms install -m <m>/<v> -k <kver>` for anything autoinstall skipped.
   On failure, print the tails of the `make.log` files.
6. Tar `usr/lib/modules/<kver>/updates/dkms` deterministically
   (`--sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner`) into
   `/tmp/out/modules.tar`, which Packer downloads into the Bazel output.

### Data in / data out

| Option | Notes |
|---|---|
| **Packer `file` provisioner (chosen)** | Works with any communicator and on RBE. Upload is SSH/SFTP over QEMU user networking. That's fine for hundreds of MB; for GBs it's the bottleneck. |
| Packer HTTP server (`http_directory`) | Guest pulls with curl. Similar speed, and it needs curl/wget in the guest. |
| Extra virtio disk (`-drive file=chroot.img`) | Fastest, with no copy through SSH. But the host needs a raw/ext4 image of the rootfs, which means `mke2fs -d` on the host, which isn't hermetic on macOS. Worth it later. |
| virtio-9p / virtiofs share | Zero-copy. Needs `-virtfs` support in host QEMU (macOS works for 9p) and the guest kernel module. Debian's `cloud` kernel flavor may lack 9p. |

Outputs always come back with `file` provisioners (`direction = "download"`).

## Prototype status (Dec 2026, Apple Silicon host, hvf)

`bazel build //remote_vm/examples/dkms:v4l2loopback` (package sets and VM
image are dev-only declarations in the root MODULE.bazel):

* resolves Debian trixie and DOCA 3.6.0 (flat repo) with the patched
  rules_distroless; `@doca//:debs` gives 116 debs, `@dkms_example//:debs` 51
* builds the 752MB `@vm_chroot//:flat` rootfs
* boots Debian 13 arm64 (kernel `6.12.118+deb13-cloud-arm64`), uploads,
  unpacks, `dkms autoinstall -k 6.12.117+deb13-arm64`, and downloads
  `usr/lib/modules/6.12.117+deb13-arm64/updates/dkms/v4l2loopback.ko.xz`
* the action takes ~50s, and two runs produced **bit-identical** tarballs
  (and `.ko`s)

`bazel build //remote_vm/examples/dkms:mlnx_ofed_kernel` (DOCA 3.6.0,
`mlnx-ofed-kernel-dkms` 2610.0.60-1, 8 vCPUs) also succeeds in ~130s. It
produces 20 modules (`mlx5_core`, `mlx5_ib`, `ib_core`, `ib_uverbs`, `rdma_cm`,
`rdma_rxe`, `fwctl`, `mlx_compat`, `nvme-rdma`, `rpcrdma`, ...) under
`updates/dkms`, which takes precedence over the in-tree copies that dkms
reports as "Original modules exist". The other DOCA dkms packages (iser, srp,
...) are untested; they need to be in the same `debs` so they build after
mlnx-ofed-kernel in one VM run.

Observed quirks:
* rules_distroless' `dpkg_status` only lists the *top-level* packages of a
  set, not their dependencies. So `dpkg --unpack --skip-same-version` re-unpacks
  deps that are already present (same files, just slower), and warns about
  unconfigured pre-dependencies.
* dkms tries to sign modules (the kernel's `scripts/sign-file` exists). With
  no `openssl` and no MOK it skips signing, so the modules are unsigned.

## Risks and open questions

* **Upload size.** The chroot is ~750MB because `linux-headers` pulls in
  `linux-image`. Options: a patch letting `apt.install` exclude packages, or
  satisfying `linux-image-*` with a dummy, or the virtio-disk route.
* **Determinism.** The tar is normalized. `.ko` contents depend on the
  compiler and headers (pinned by the lock) and on build paths. Kbuild is
  mostly reproducible, but a source can embed `__DATE__` and the like. To be
  verified per package by building twice and diffing.
* **Kernel pinning.** `kernel_versions` must match a `linux-headers-<kver>`
  in the chroot set. Ideally both come from one place (e.g. a macro that takes
  `kver` and emits the `apt.install` package plus the rule attr).
* **Running as root.** Fine, because it's a throwaway VM. `sudo` is only used
  over Packer's SSH session.
* **Secure Boot signing.** dkms signs modules if `/var/lib/dkms/mok.key`
  exists. Bring-your-own key would be an extra input, kept out of the cache.
* **Remote execution.** QEMU and the firmware are still host paths (see the
  `host_qemu` notes), and the action needs hardware virtualization (KVM) on the
  executor. Without it, TCG builds of OFED will be very slow.
* **Which kernels.** The empty `kernel_versions` default builds for every
  kernel with headers in the chroot.
