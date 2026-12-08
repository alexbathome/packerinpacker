"""Implementation of the `packer` module extension.

Every module in the graph may declare `packer.toolchain` / `packer.plugin`
tags. Since one extension instance sees all of them, it picks one winner:

  * mctx.modules is ordered root module first, then breadth-first, so the
    first module to declare something wins. In practice: the root module
    wins, otherwise the dependency closest to the root, otherwise the
    defaults in versions.bzl.
  * Tags that lose are ignored with a warning.

A toolchain is generated for every platform that has a checksum for Packer
*and* every plugin; leaving a platform out of `sha256` drops it.
"""

load(":repositories.bzl", "packer_platform_repo", "packer_toolchains_repo")
load(
    ":versions.bzl",
    "DEFAULT_PACKER_URL",
    "DEFAULT_PACKER_VERSION",
    "DEFAULT_PLUGINS",
    "HASHICORP_PLUGIN_URL",
    "PACKER_VERSIONS",
    "PLATFORMS",
    "PLUGIN_VERSIONS",
)

_REPO_PREFIX = "packer_"

_URL_DOC = """\
URL templates for the release zip, tried in order. Placeholders: {version}, {platform}
(e.g. darwin_arm64), {os}, {arch}, and for plugins {name} (e.g. qemu)."""

_SHA256_DOC = """\
Platform (e.g. linux_amd64) -> sha256 of the release zip. Optional for versions
packerinpacker already knows. Platforms left out get no toolchain."""

_toolchain_tag = tag_class(
    doc = "Selects the Packer release to use. Only one per module.",
    attrs = {
        "version": attr.string(doc = "Packer version, e.g. 1.16.3. Defaults to " + DEFAULT_PACKER_VERSION + "."),
        "sha256": attr.string_dict(doc = _SHA256_DOC),
        "urls": attr.string_list(doc = _URL_DOC),
    },
)

_plugin_tag = tag_class(
    doc = "Adds a Packer plugin to the toolchain, or overrides a default plugin's version.",
    attrs = {
        "source": attr.string(
            doc = "Plugin source address, as in a required_plugins block, e.g. github.com/hashicorp/qemu.",
            mandatory = True,
        ),
        "version": attr.string(doc = "Plugin version, e.g. 1.1.8.", mandatory = True),
        "sha256": attr.string_dict(doc = _SHA256_DOC),
        "urls": attr.string_list(doc = _URL_DOC + " Required for non-HashiCorp plugins."),
    },
)

def _normalize_version(version):
    return version.removeprefix("v")

def _expand_urls(templates, version, platform, name = ""):
    os, arch = platform.split("_")
    return [
        t.format(version = version, platform = platform, os = os, arch = arch, name = name)
        for t in templates
    ]

def _pick_toolchain(mctx):
    winner = None
    for mod in mctx.modules:
        if len(mod.tags.toolchain) > 1:
            fail("Module {} declares packer.toolchain more than once".format(mod.name))
        for tag in mod.tags.toolchain:
            if not winner:
                winner = struct(module = mod.name, tag = tag)
            elif _normalize_version(tag.version) != _normalize_version(winner.tag.version):
                # buildifier: disable=print
                print("WARNING: ignoring packer.toolchain(version = {}) from {}; using {} from {}".format(
                    repr(tag.version),
                    mod.name,
                    repr(winner.tag.version),
                    winner.module,
                ))

    tag = winner.tag if winner else None
    version = _normalize_version(tag.version) if tag and tag.version else DEFAULT_PACKER_VERSION
    sha256 = (tag.sha256 if tag else None) or PACKER_VERSIONS.get(version)
    if not sha256:
        fail("packerinpacker doesn't know the checksums for Packer {}. Pass sha256 = {{...}} on packer.toolchain (known versions: {}).".format(
            version,
            ", ".join(PACKER_VERSIONS.keys()),
        ))

    return struct(
        version = version,
        sha256 = sha256,
        urls = (tag.urls if tag else None) or [DEFAULT_PACKER_URL],
    )

def _pick_plugins(mctx):
    winners = {}  # source -> struct(module, tag)
    for mod in mctx.modules:
        for tag in mod.tags.plugin:
            source = tag.source
            if source not in winners:
                winners[source] = struct(module = mod.name, tag = tag)
            elif mod.name == winners[source].module:
                fail("Module {} declares packer.plugin(source = {}) more than once".format(mod.name, repr(source)))
            elif _normalize_version(tag.version) != _normalize_version(winners[source].tag.version):
                # buildifier: disable=print
                print("WARNING: ignoring packer.plugin({} {}) from {}; using {} from {}".format(
                    source,
                    tag.version,
                    mod.name,
                    winners[source].tag.version,
                    winners[source].module,
                ))

    plugins = []
    sources = list(winners.keys()) + [s for s in DEFAULT_PLUGINS if s not in winners]
    for source in sources:
        tag = winners[source].tag if source in winners else None
        version = _normalize_version(tag.version) if tag else DEFAULT_PLUGINS[source]
        name = source.split("/")[-1]

        sha256 = (tag.sha256 if tag else None) or PLUGIN_VERSIONS.get(source, {}).get(version)
        if not sha256:
            fail("packerinpacker doesn't know the checksums for plugin {} {}. Pass sha256 = {{...}} on packer.plugin.".format(source, version))

        urls = tag.urls if tag else None
        if not urls:
            if not source.startswith("github.com/hashicorp/"):
                fail("Plugin {} isn't a HashiCorp plugin; pass urls = [...] on packer.plugin.".format(source))
            urls = [HASHICORP_PLUGIN_URL]

        plugins.append(struct(source = source, name = name, version = version, sha256 = sha256, urls = urls))
    return plugins

def _packer_impl(mctx):
    packer = _pick_toolchain(mctx)
    plugins = _pick_plugins(mctx)

    platforms = [
        p
        for p in PLATFORMS
        if p in packer.sha256 and all([p in plugin.sha256 for plugin in plugins])
    ]
    if not platforms:
        fail("No platform has checksums for Packer {} and all plugins ({})".format(
            packer.version,
            ", ".join([p.source for p in plugins]),
        ))

    for platform in platforms:
        packer_platform_repo(
            name = _REPO_PREFIX + platform,
            platform = platform,
            packer_urls = _expand_urls(packer.urls, packer.version, platform),
            packer_sha256 = packer.sha256[platform],
            plugins = json.encode([
                {
                    "source": p.source,
                    "name": p.name,
                    "version": p.version,
                    "urls": _expand_urls(p.urls, p.version, platform, p.name),
                    "sha256": p.sha256[platform],
                }
                for p in plugins
            ]),
        )

    packer_toolchains_repo(
        name = "packer_toolchains",
        platforms = platforms,
        repo_prefix = _REPO_PREFIX,
    )

    # Output depends only on tags, so the lockfile doesn't need to record it.
    return mctx.extension_metadata(reproducible = True)

packer = module_extension(
    implementation = _packer_impl,
    doc = "Downloads Packer + plugins and registers them as toolchains (`@packer_toolchains`).",
    tag_classes = {
        "toolchain": _toolchain_tag,
        "plugin": _plugin_tag,
    },
)
