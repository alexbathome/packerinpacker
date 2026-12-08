#!/usr/bin/env bash
# Prints a Starlark sha256 dict for a HashiCorp release, for packer/private/versions.bzl
# or a consumer's packer.toolchain / packer.plugin(sha256 = ...).
#
#   tools/release_sha256s.sh packer 1.16.3
#   tools/release_sha256s.sh packer-plugin-qemu 1.1.8
set -euo pipefail

product="${1:?usage: $0 <packer|packer-plugin-NAME> <version>}"
version="${2:?usage: $0 <packer|packer-plugin-NAME> <version>}"
version="${version#v}"

sums="$(curl -fsSL "https://releases.hashicorp.com/${product}/${version}/${product}_${version}_SHA256SUMS")"

echo "\"${version}\": {"
for platform in darwin_amd64 darwin_arm64 linux_amd64 linux_arm64; do
  sha="$(awk -v f="${product}_${version}_${platform}.zip" '$2 == f { print $1 }' <<<"$sums")"
  if [[ -n "$sha" ]]; then
    echo "    \"${platform}\": \"${sha}\","
  fi
done
echo "},"
