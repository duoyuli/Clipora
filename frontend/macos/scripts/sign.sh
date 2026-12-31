#!/bin/bash
# Signs an app bundle: scripts/sign.sh <path to .app>
#
# With a self-signed certificate every build is the same app to macOS, so the permission to paste
# into other apps survives updates. It is shared with Janus and read from CLIPORA_SIGNING_DIR (janus-signing.p12
# and janus-signing.password). It lives in a temporary keychain only while signing; the login keychain
# is not changed. Without a certificate the app is signed ad hoc and each update needs permission again.
set -euo pipefail
app="$1"
dir="${CLIPORA_SIGNING_DIR:-$HOME/.config/janus/signing}"

if [ ! -f "$dir/janus-signing.p12" ]; then
    echo "==> No certificate in $dir: signing ad hoc"
    codesign --force --sign - --timestamp=none "$app"
    exit 0
fi

umask 077
tmp="$(mktemp -d)"
keychain="$tmp/signing.keychain-db"

# Put the user's search list back without our keychain, keeping anything added meanwhile.
others=()
read_others() {
    others=()
    while IFS= read -r one; do
        case "$one" in "" | */"${tmp##*/}"/*) ;; *) others+=("$one") ;; esac
    done < <(security list-keychains -d user | sed -e 's/^ *"//' -e 's/"$//')
}
clean() {
    read_others
    security list-keychains -d user -s "${others[@]+"${others[@]}"}" || true
    security delete-keychain "$keychain" 2>/dev/null || true
    rm -rf "$tmp"
}
trap clean EXIT
trap 'exit 130' INT TERM HUP

secret="$(openssl rand -hex 16)"
security create-keychain -p "$secret" "$keychain"
security set-keychain-settings -lut 600 "$keychain"
security unlock-keychain -p "$secret" "$keychain"
security import "$dir/janus-signing.p12" -k "$keychain" -P "$(cat "$dir/janus-signing.password")" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$secret" "$keychain" >/dev/null
# codesign finds the private key only in a keychain on the search list, even with --keychain.
read_others
security list-keychains -d user -s "$keychain" "${others[@]+"${others[@]}"}"
# Without -v: a self-signed certificate is not "valid" to the system, and codesign accepts it all the same.
identity="$(security find-identity -p codesigning "$keychain" | awk '$1 ~ /^[0-9]+\)$/ { print $2; exit }')"
[ -n "$identity" ] || { echo "error: no signing identity in $dir" >&2; exit 1; }
echo "==> Signing with certificate $identity"
codesign --force --sign "$identity" --keychain "$keychain" --timestamp=none "$app"
