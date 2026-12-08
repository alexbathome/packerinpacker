"""Known Packer / plugin releases and their checksums.

Consumers can pick any version listed here with just `version = ...`. For a
version that isn't listed, they pass `sha256 = {...}` on the extension tag.
Use tools/release_sha256s.sh to generate new entries.
"""

# Exec platform constraints for each Packer release platform.
PLATFORMS = {
    "darwin_amd64": ["@platforms//os:macos", "@platforms//cpu:x86_64"],
    "darwin_arm64": ["@platforms//os:macos", "@platforms//cpu:aarch64"],
    "linux_amd64": ["@platforms//os:linux", "@platforms//cpu:x86_64"],
    "linux_arm64": ["@platforms//os:linux", "@platforms//cpu:aarch64"],
}

DEFAULT_PACKER_VERSION = "1.16.3"

DEFAULT_PACKER_URL = "https://releases.hashicorp.com/packer/{version}/packer_{version}_{platform}.zip"

# version -> platform -> sha256 of the release zip.
PACKER_VERSIONS = {
    "1.16.3": {
        "darwin_amd64": "b524e8aba9083ecc1945a9c1de28846e141caad36dca8ee6700b24d3bac580b3",
        "darwin_arm64": "ff6184d8c9c633c177d6b6e96965cf735fdfb797d9401d14ab0d7644850a2e08",
        "linux_amd64": "9d625866a239583652e6ea210234abfd6416a27459cd482e5a03a845b9726d6c",
        "linux_arm64": "47f27ba2f2b313fc259e549d6bf9512b8f2a10fda9fdf4abd6aff8f267e7a032",
    },
}

# Official HashiCorp plugins are mirrored on releases.hashicorp.com.
# Other plugins need an explicit `urls` on the plugin tag.
HASHICORP_PLUGIN_URL = "https://releases.hashicorp.com/packer-plugin-{name}/{version}/packer-plugin-{name}_{version}_{platform}.zip"

# Plugins every toolchain gets unless a module overrides their version.
# source -> version
DEFAULT_PLUGINS = {
    "github.com/hashicorp/qemu": "1.1.8",
}

# source -> version -> platform -> sha256 of the release zip.
PLUGIN_VERSIONS = {
    "github.com/hashicorp/qemu": {
        "1.1.8": {
            "darwin_amd64": "689117385508fb283863ef037df7fe6a684c6a3f323a8c751f87358a0dc0b35e",
            "darwin_arm64": "31750b51a44602d5d0cd9edb2bbb6fcda3472769a68de4c541eecbb980ddeae5",
            "linux_amd64": "dbdec022f362c9c0c351c860deb1a52a135fdfa71e126048ba45030e12714904",
            "linux_arm64": "4177468c555d0998a49019a16cb2236d6840182acfc2edcfe94141d999b5510c",
        },
    },
}
