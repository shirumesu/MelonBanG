#!/usr/bin/env bash
# Fills in the package manager files of packaging/ for a published release:
#
#   scripts/channels.sh <tag> <output directory>
#
# homebrew-tap and scoop-bucket become the contents of those repositories,
# winget the manifests for microsoft/winget-pkgs. The checksums are the ones
# GitHub computed for the release files.
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo 'Usage: scripts/channels.sh <tag> <output directory>' >&2
  exit 2
fi
tag=$1
output=$2
version=${tag#v}
templates=$(cd "$(dirname "$0")/../packaging" && pwd)
release=$(gh api "repos/shirumesu/MelonBanG/releases/tags/$tag")

sha256() {
  jq -er --arg name "MelonBanG-$version-$1" \
    '.assets[] | select(.name == $name) | .digest | ltrimstr("sha256:")' \
    <<<"$release" || {
    echo "Release $tag has no checksum for MelonBanG-$version-$1." >&2
    return 1
  }
}
macos_dmg=$(sha256 macos-arm64.dmg)
windows_setup=$(sha256 windows-x64-setup.exe)
windows_zip=$(sha256 windows-x64.zip)
release_date=$(jq -r '.published_at[:10]' <<<"$release")

(cd "$templates" && find . -type f ! -name .DS_Store) | while IFS= read -r file; do
  mkdir -p "$output/$(dirname "$file")"
  sed -e "s/@VERSION@/$version/g" \
    -e "s/@MACOS_DMG_SHA256@/$macos_dmg/" \
    -e "s/@WINDOWS_SETUP_SHA256@/$windows_setup/" \
    -e "s/@WINDOWS_ZIP_SHA256@/$windows_zip/" \
    -e "s/@RELEASE_DATE@/$release_date/" \
    "$templates/$file" > "$output/$file"
done
