#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid version $version" >&2; exit 1; }
bash scripts/build.sh

out="$PWD/dist"
mkdir -p "$out"
tmp=$(mktemp -d "$out/.package.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
name="Clipora-macOS-$version.dmg"
mkdir "$tmp/volume"
ditto --norsrc --noextattr dist/Clipora.app "$tmp/volume/Clipora.app"
codesign --verify --deep --strict "$tmp/volume/Clipora.app"
ln -s /Applications "$tmp/volume/Applications"
hdiutil create -volname Clipora -srcfolder "$tmp/volume" -format UDZO -fs HFS+ "$tmp/$name"
hdiutil verify "$tmp/$name"
(cd "$tmp" && shasum -a 256 "$name" > "$name.sha256")

# What installed apps update from (Updater.swift): the signed bundle and a manifest describing it.
update="Clipora-Update-macOS-$version.tar.gz"
COPYFILE_DISABLE=1 tar --no-mac-metadata -czf "$tmp/$update" -C "$tmp/volume" Clipora.app
mkdir "$tmp/check"
tar -xzf "$tmp/$update" -C "$tmp/check"
codesign --verify --deep --strict "$tmp/check/Clipora.app"
printf '{"version":"%s","minimumSystemVersion":"%s","file":"%s","size":%s,"sha256":"%s"}\n' "$version" \
    "$(plutil -extract LSMinimumSystemVersion raw Resources/Info.plist)" "$update" \
    "$(stat -f %z "$tmp/$update")" "$(shasum -a 256 "$tmp/$update" | cut -c1-64)" > "$tmp/Clipora-Update-manifest.json"

mv "$tmp/$name" "$tmp/$name.sha256" "$tmp/$update" "$tmp/Clipora-Update-manifest.json" "$out/"
(cd "$out" && shasum -a 256 -c "$name.sha256")
