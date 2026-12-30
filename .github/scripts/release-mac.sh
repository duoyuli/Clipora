#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
fail() { echo "$*" >&2; exit 1; }
# SHA-1 of the signing certificate. Installed apps refuse an update from any other signer.
signer=8d33f46fc46cc39df847279a275a475666365a93

head=$(git rev-parse --verify HEAD) || fail "Commit and push main before releasing."
[[ $(git branch --show-current) == main ]] || fail "Release from main."
version=$(plutil -extract CFBundleShortVersionString raw frontend/macos/Resources/Info.plist)
tag="v$version"
repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
check_source() {
    [[ -z $(git status --porcelain) ]] || fail "Commit outstanding changes before releasing."
    [[ $(git rev-parse HEAD) == "$head" ]] || fail "HEAD changed during packaging."
    [[ $(gh api "repos/$repo/commits/main" --jq .sha) == "$head" ]] || fail "HEAD must match GitHub main."
    tags=$(gh api "repos/$repo/git/matching-refs/tags/$tag" --jq '.[].ref')
    if grep -Fxq "refs/tags/$tag" <<< "$tags"; then fail "Tag $tag already exists."; fi
}
check_source
(cd frontend/macos && swift test --no-parallel)
CLIPORA_UPDATE_URL="https://api.github.com/repos/$repo" bash frontend/macos/scripts/package.sh
codesign --verify -R="identifier \"io.github.duoyuli.clipora\" and certificate leaf = H\"$signer\"" frontend/macos/dist/Clipora.app ||
    fail "Not signed with the release certificate: installed apps would refuse this update."
check_source
dist=frontend/macos/dist
asset="$dist/Clipora-macOS-$version.dmg"
gh release create "$tag" "$asset" "$asset.sha256" "$dist/Clipora-Update-macOS-$version.tar.gz" \
    "$dist/Clipora-Update-manifest.json" --repo "$repo" --target "$head" \
    --title "Clipora $version" --generate-notes
