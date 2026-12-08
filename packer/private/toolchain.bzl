"""Packer toolchain: the packer binary plus plugins laid out for PACKER_PLUGIN_PATH."""

PackerInfo = provider(
    doc = "A Packer binary and its installed plugins.",
    fields = {
        "packer": "File: the packer executable.",
        "plugin_files": "depset[File]: plugin binaries and their _SHA256SUM files.",
        "plugin_path": "string: execroot-relative directory to use as PACKER_PLUGIN_PATH.",
        "plugin_versions": "dict[string, string]: plugin source (e.g. github.com/hashicorp/qemu) -> version.",
    },
)

def _packer_toolchain_impl(ctx):
    plugin_path = "/".join([p for p in (ctx.label.workspace_root, ctx.label.package, ctx.attr.plugin_dir) if p])
    for f in ctx.files.plugins:
        if not f.path.startswith(plugin_path + "/"):
            fail("Plugin file {} is not under plugin_dir {}".format(f.path, plugin_path))

    return [platform_common.ToolchainInfo(
        packerinfo = PackerInfo(
            packer = ctx.file.packer,
            plugin_files = depset(ctx.files.plugins),
            plugin_path = plugin_path,
            plugin_versions = ctx.attr.plugin_versions,
        ),
    )]

packer_toolchain = rule(
    implementation = _packer_toolchain_impl,
    attrs = {
        "packer": attr.label(allow_single_file = True, mandatory = True),
        "plugins": attr.label_list(
            doc = "Every file under plugin_dir (binaries + _SHA256SUM files).",
            allow_files = True,
        ),
        "plugin_dir": attr.string(
            doc = "Directory, relative to this package, used as PACKER_PLUGIN_PATH.",
            default = "plugins",
        ),
        "plugin_versions": attr.string_dict(
            doc = "Plugin source -> version, for templates' required_plugins blocks.",
        ),
    },
)
