"""Repository rules that download Packer + plugins and expose them as toolchains."""

load(":versions.bzl", "PLATFORMS")

def _sha256(rctx, path):
    for cmd in (["sha256sum", path], ["shasum", "-a", "256", path]):
        if rctx.which(cmd[0]):
            res = rctx.execute(cmd)
            if res.return_code == 0:
                return res.stdout.split(" ")[0].strip()
    fail("Need sha256sum or shasum on PATH to install Packer plugins")

def _install_plugin(rctx, plugin):
    """Downloads a plugin into plugins/<source>/ using Packer's installed layout.

    Packer >= 1.11 only loads plugins from PACKER_PLUGIN_PATH laid out as
    <source>/packer-plugin-<name>_v<version>_<api>_<os>_<arch>, next to a
    _SHA256SUM file holding the binary's hex digest. The protocol version
    (<api>, e.g. x5.0) is read off the binary's name in the release zip.
    """
    platform = rctx.attr.platform
    plugin_dir = "plugins/" + plugin["source"]
    rctx.download_and_extract(url = plugin["urls"], sha256 = plugin["sha256"], output = plugin_dir)

    prefix = "packer-plugin-{}_v{}_".format(plugin["name"], plugin["version"])
    suffix = "_" + platform
    binary = None
    for entry in rctx.path(plugin_dir).readdir():
        if entry.basename.startswith(prefix) and entry.basename.endswith(suffix):
            if binary:
                fail("Multiple plugin binaries for {} in {}".format(plugin["source"], plugin["urls"]))
            binary = entry
        else:
            rctx.delete(entry)  # LICENSE.txt, README, etc.
    if not binary:
        fail("Release {} has no file named {}<api>{}. Is the plugin source/version right?".format(
            plugin["urls"],
            prefix,
            suffix,
        ))

    rctx.file("{}/{}_SHA256SUM".format(plugin_dir, binary.basename), _sha256(rctx, str(binary)))

def _packer_platform_repo_impl(rctx):
    rctx.download_and_extract(url = rctx.attr.packer_urls, sha256 = rctx.attr.packer_sha256)

    plugins = json.decode(rctx.attr.plugins)
    for plugin in plugins:
        _install_plugin(rctx, plugin)

    rctx.file("BUILD.bazel", """\
load("{toolchain_bzl}", "packer_toolchain")

packer_toolchain(
    name = "packer_toolchain",
    packer = "packer",
    plugin_versions = {plugin_versions},
    plugins = glob(["plugins/**"]),
    visibility = ["//visibility:public"],
)
""".format(
        toolchain_bzl = str(Label(":toolchain.bzl")),
        plugin_versions = repr({p["source"]: p["version"] for p in plugins}),
    ))

packer_platform_repo = repository_rule(
    implementation = _packer_platform_repo_impl,
    doc = "Packer and its plugins for a single exec platform.",
    attrs = {
        "platform": attr.string(mandatory = True, values = PLATFORMS.keys()),
        "packer_urls": attr.string_list(mandatory = True),
        "packer_sha256": attr.string(mandatory = True),
        "plugins": attr.string(
            doc = "JSON list of {source, name, version, urls, sha256}, already resolved for this platform.",
            default = "[]",
        ),
    },
)

def _packer_toolchains_repo_impl(rctx):
    content = []
    for platform in rctx.attr.platforms:
        content.append("""\
toolchain(
    name = "{platform}",
    exec_compatible_with = {constraints},
    toolchain = "@{prefix}{platform}//:packer_toolchain",
    toolchain_type = "{toolchain_type}",
)
""".format(
            platform = platform,
            constraints = repr(PLATFORMS[platform]),
            prefix = rctx.attr.repo_prefix,
            toolchain_type = str(Label("//packer:toolchain_type")),
        ))
    rctx.file("BUILD.bazel", "\n".join(content))

packer_toolchains_repo = repository_rule(
    implementation = _packer_toolchains_repo_impl,
    doc = "Hub repo with one toolchain() per platform repo.",
    attrs = {
        "platforms": attr.string_list(mandatory = True),
        "repo_prefix": attr.string(mandatory = True),
    },
)
