"""Module extensions for packerinpacker.

Usage in a consumer's MODULE.bazel:

    packer = use_extension("@packerinpacker//packer:extensions.bzl", "packer")

    # Optional: pick a Packer version (defaults to the latest known one).
    packer.toolchain(version = "1.16.3")

    # Optional: override a default plugin's version or add another plugin.
    packer.plugin(source = "github.com/hashicorp/qemu", version = "1.1.8")

Toolchains are registered by packerinpacker itself; no use_repo or
register_toolchains is needed. See //packer/private:extension.bzl for how
tags from different modules are resolved.
"""

load("//packer/private:extension.bzl", _packer = "packer")

packer = _packer
