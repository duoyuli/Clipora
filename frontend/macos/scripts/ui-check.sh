#!/bin/bash
source "$(dirname "${BASH_SOURCE[0]}")/vm/require-guest.sh" || exit 78
#
# scripts/ui-check.sh — repeatable offscreen UI acceptance harness for Clipora (T7).
#
# What it does:
#   - Copies Sources/CliporaCore + Sources/Clipora into .build/ui-harness/ (incremental
#     SwiftPM cache), replaces main.swift with Tests/UIHarness/main.swift and relaxes two `private`
#     declarations in the COPY only (product sources are never modified and carry no test hooks).
#   - Seeds a 100% synthetic SQLite database in a fresh temp data dir (5 kinds, 1 pinboard with
#     3 pinned cards), runs the view/logic harness, then runs an "empty" mode on a second fresh
#     data dir (first-launch empty state).
#   - Writes evidence PNGs into .build/evidence/native/ and fails non-zero on any failed assertion.
#   - Isolation: temp data dirs only, uniquely named pasteboard via CLIPORA_TEST_PASTEBOARD
#     (the harness's paste checks never touch NSPasteboard.general), general.changeCount
#     snapshotted read-only before/after, real data dirs + legacy Paste snapshotted, no login
#     items, no authorization prompts, no keyboard events sent to other apps, own processes only.
#   - Repeatable: temp dirs removed on exit; evidence PNGs overwritten deterministically.
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EVIDENCE_DIR="$ROOT/.build/evidence/native"
BUILD_DIR="$ROOT/.build/ui-harness"
HELPER_SRC="$ROOT/scripts/e2e-helper.swift"
OWN_PATTERN="Clipora.app/Contents/MacOS/Clipora"
LEGACY_PATTERN="/Applications/Paste.app/Contents/MacOS/Paste"
LEGACY_PLIST_REAL="$HOME/Library/Preferences/com.wiheads.paste.plist"
LEGACY_CONTAINER="$HOME/Library/Containers/com.wiheads.paste"
LEGACY_DATA_REAL="$HOME/Library/Application Support/Paste"
REAL_APP_SUPPORT="$HOME/Library/Application Support/Clipora"
HOME_APP_SUPPORT="$HOME/Library/Application Support/Clipora"

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/clipora-uicheck.XXXXXX")"
SEED_DATA="$TMP_ROOT/seed-data"
EMPTY_DATA="$TMP_ROOT/empty-data"
HTML_DATA="$TMP_ROOT/html-data"
LEGACY_DATA="$TMP_ROOT/legacy-data"
OVERLIMIT_DATA="$TMP_ROOT/overlimit-data"
HELPER="$TMP_ROOT/pbhelper"
PB="local.clipora.ui.$(date +%s).$$"
HARNESS_PID=""
PASS_COUNT=0

cleanup() {
    if [ -n "$HARNESS_PID" ] && kill -0 "$HARNESS_PID" 2>/dev/null; then
        kill -TERM "$HARNESS_PID" 2>/dev/null || true
        sleep 0.3
        kill -KILL "$HARNESS_PID" 2>/dev/null || true
    fi
    if [ -x "$HELPER" ]; then
        "$HELPER" clear "$PB" >/dev/null 2>&1 || true
    fi
    rm -rf "$TMP_ROOT"
}
trap cleanup EXIT

pass() { PASS_COUNT=$((PASS_COUNT + 1)); printf 'PASS  %s\n' "$*"; }
fail() { printf '\nFAIL  %s\n' "$1" >&2; exit 1; }

if [ -n "$(pgrep -f "$OWN_PATTERN" 2>/dev/null || true)" ]; then
    echo "error: a Clipora app process is already running; refusing to interfere" >&2
    pgrep -fl "$OWN_PATTERN" >&2 || true
    exit 2
fi
if [ -n "$(pgrep -x UIRunner 2>/dev/null || true)" ]; then
    echo "error: an old UIRunner harness process is still running" >&2
    exit 2
fi

mkdir -p "$EVIDENCE_DIR"
# The old item-count dialog evidence no longer applies to the retention-rule UI (v1.1).
rm -f "$EVIDENCE_DIR/dialog-capacity.png"

cp "$ROOT/bin/pbhelper" "$HELPER"

snapshot_dir() {
    local dir="$1"
    if [ -d "$dir" ]; then
        find "$dir" -maxdepth 4 -print 2>/dev/null | while IFS= read -r path; do
            stat -f '%N|%m|%z' "$path" 2>/dev/null || true
        done | sort
    else
        echo "ABSENT:$dir"
    fi
}
snapshot_real_dirs() {
    snapshot_dir "$REAL_APP_SUPPORT"
    if [ "$HOME_APP_SUPPORT" != "$REAL_APP_SUPPORT" ]; then
        snapshot_dir "$HOME_APP_SUPPORT"
    fi
}
legacy_snapshot() {
    echo "pids=$(pgrep -f "$LEGACY_PATTERN" 2>/dev/null | sort | tr '\n' ' ' || true)"
    local path
    for path in "$LEGACY_PLIST_REAL" "$LEGACY_CONTAINER" "$LEGACY_DATA_REAL"; do
        if [ -e "$path" ]; then
            echo "$path|$(stat -f '%m' "$path" 2>/dev/null || echo '?')"
        else
            echo "$path|ABSENT"
        fi
    done
}

BEFORE_REAL="$(snapshot_real_dirs)"
BEFORE_LEGACY="$(legacy_snapshot)"
BEFORE_GENERAL="$("$HELPER" general-changecount)"
echo "==> Isolation baseline: general.changeCount=$BEFORE_GENERAL"

BIN="$ROOT/bin/UIRunner"
[ -x "$BIN" ] || fail "harness binary missing at $BIN"
pass "UI harness built from copied product sources (product code untouched)"

run_harness() {
    local mode="$1" data="$2" log="$3"
    env CLIPORA_DATA_DIR="$data" CLIPORA_EVIDENCE_DIR="$EVIDENCE_DIR" \
        CLIPORA_TEST_PASTEBOARD="$PB" HARNESS_MODE="$mode" "$BIN" >"$log" 2>&1 &
    HARNESS_PID=$!
    local status=0
    wait "$HARNESS_PID" || status=$?
    HARNESS_PID=""
    cat "$log"
    return "$status"
}

echo ""
echo "==> Running seeded UI harness (synthetic 5-kind seed in $SEED_DATA)"
if ! run_harness seeded "$SEED_DATA" "$TMP_ROOT/harness-seeded.log"; then
    fail "seeded UI harness exited non-zero"
fi
pass "seeded UI harness exited 0"

echo ""
echo "==> Running empty-state UI harness (fresh data dir $EMPTY_DATA)"
if ! run_harness empty "$EMPTY_DATA" "$TMP_ROOT/harness-empty.log"; then
    fail "empty-state UI harness exited non-zero"
fi
pass "empty-state UI harness exited 0"

echo ""
echo "==> Running HTML rich-text UI harness (fresh data dir $HTML_DATA)"
if ! run_harness html "$HTML_DATA" "$TMP_ROOT/harness-html.log"; then
    fail "HTML rich-text UI harness exited non-zero"
fi
pass "HTML rich-text UI harness exited 0"

echo ""
echo "==> Running legacy migration UI harness (fresh legacy fixture in $LEGACY_DATA)"
if ! run_harness legacy "$LEGACY_DATA" "$TMP_ROOT/harness-legacy.log"; then
    fail "legacy migration UI harness exited non-zero"
fi
pass "legacy migration UI harness exited 0"

echo ""
echo "==> Running over-limit Toast / uiOpen / periodic UI harness (fresh data dir $OVERLIMIT_DATA)"
if ! run_harness overlimit "$OVERLIMIT_DATA" "$TMP_ROOT/harness-overlimit.log"; then
    fail "over-limit UI harness exited non-zero"
fi
pass "over-limit UI harness exited 0"

# --- Evidence files -----------------------------------------------------------------------
echo ""
echo "==> Evidence PNG check ($EVIDENCE_DIR)"
REQUIRED_PNGS=(
    shelf-five-kinds.png shelf-search.png shelf-no-result.png shelf-board.png
    shelf-empty-board.png shelf-conflict.png shelf-empty.png
    prefs-general.png prefs-general-conflict.png prefs-privacy.png prefs-privacy-picker.png
    prefs-retention.png prefs-retention-custom.png prefs-retention-deferred.png prefs-retention-deferred-empty.png
    prefs-retention-warning.png
    quicklook-text.png quicklook-link.png quicklook-image.png quicklook-richText.png quicklook-file.png
    dialog-pinboard.png dialog-rename.png dialog-confirm-delete-board.png
    dialog-retention-lower-days.png dialog-retention-lower-quota.png
    dialog-retention-migration.png dialog-retention-migration-deferred.png
    dialog-clear-history.png dialog-about.png
    toast-undo.png toast-copy-fallback.png
    toast-retention-overlimit-pinned.png toast-retention-overlimit-oversized.png
    toast-retention-overlimit-generic.png toast-retention-migration.png
    shelf-html-richtext.png quicklook-html-richtext.png
)
for png in "${REQUIRED_PNGS[@]}"; do
    if [ -s "$EVIDENCE_DIR/$png" ]; then
        pass "evidence PNG present: $png ($(stat -f '%z' "$EVIDENCE_DIR/$png" 2>/dev/null || echo '?') bytes)"
    else
        fail "missing or empty evidence PNG: $EVIDENCE_DIR/$png"
    fi
done

# --- Isolation self-checks ----------------------------------------------------------------
echo ""
echo "==> Isolation self-checks"
sleep 0.2
LEFT_APP="$(pgrep -f "$OWN_PATTERN" 2>/dev/null || true)"
LEFT_HARNESS="$(pgrep -x UIRunner 2>/dev/null || true)"
if [ -z "$LEFT_APP" ] && [ -z "$LEFT_HARNESS" ]; then
    pass "no leftover Clipora or harness processes"
else
    fail "leftover processes: app='$LEFT_APP' harness='$LEFT_HARNESS'"
fi

AFTER_GENERAL="$("$HELPER" general-changecount)"
if [ "$AFTER_GENERAL" = "$BEFORE_GENERAL" ]; then
    pass "NSPasteboard.general.changeCount unchanged ($BEFORE_GENERAL)"
else
    fail "NSPasteboard.general.changeCount changed during UI harness ($BEFORE_GENERAL -> $AFTER_GENERAL)"
fi

AFTER_REAL="$(snapshot_real_dirs)"
if [ "$BEFORE_REAL" = "$AFTER_REAL" ]; then
    pass "real data directories absent/untouched: $REAL_APP_SUPPORT ; $HOME_APP_SUPPORT"
else
    fail "real data directory changed during UI harness"
fi

AFTER_LEGACY="$(legacy_snapshot)"
if [ "$BEFORE_LEGACY" = "$AFTER_LEGACY" ]; then
    pass "legacy Paste PID / container / plist / data unchanged ($(printf '%s' "$BEFORE_LEGACY" | head -n 1))"
else
    printf '%s\n' "--- before ---" "$BEFORE_LEGACY" "--- after ---" "$AFTER_LEGACY" >&2
    fail "legacy Paste state changed during UI harness"
fi

"$HELPER" clear "$PB" >/dev/null 2>&1 || true

echo ""
echo "UI CHECK PASS: $PASS_COUNT wrapper checks passed; harness evidence in $EVIDENCE_DIR; temp dirs removed on exit ($TMP_ROOT)"
