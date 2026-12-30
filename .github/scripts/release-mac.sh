#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
fail() { echo "$*" >&2; exit 1; }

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
bash frontend/macos/scripts/package.sh
check_source
asset="frontend/macos/dist/Clipora-macOS-$version.dmg"
gh release create "$tag" "$asset" "$asset.sha256" --repo "$repo" --target "$head" \
    --title "Clipora $version" --generate-notes
