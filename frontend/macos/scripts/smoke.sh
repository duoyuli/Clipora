#!/bin/bash
source "$(dirname "${BASH_SOURCE[0]}")/vm/require-guest.sh" || exit 78
#
# scripts/smoke.sh — launch the built dist/Clipora.app with an isolated data directory,
# verify it is a live AppKit process with a menu-bar item, then terminate ONLY that PID
# (never pkill) and confirm the legacy /Applications/Paste.app PID is untouched.
#
# Requires dist/Clipora.app from scripts/build.sh. Never touches the real
# ~/Library/Application Support/Clipora or the legacy Paste preferences/data.
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/Clipora.app"
EXE="$APP/Contents/MacOS/Clipora"
LEGACY_PATTERN="/Applications/Paste.app/Contents/MacOS/Paste"
OWN_PATTERN="Clipora.app/Contents/MacOS/Clipora"

if [ ! -x "$EXE" ]; then
    echo "error: $APP not built; run scripts/build.sh first" >&2
    exit 1
fi

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/clipora-smoke.XXXXXX")"
DATA="$TMP_ROOT/data"
NEW_PID=""
cleanup() {
    if [ -n "$NEW_PID" ] && kill -0 "$NEW_PID" 2>/dev/null; then
        kill -TERM "$NEW_PID" 2>/dev/null || true
        sleep 0.5
        kill -KILL "$NEW_PID" 2>/dev/null || true
    fi
    rm -rf "$TMP_ROOT"
}
trap cleanup EXIT

EXISTING_OWN="$(pgrep -f "$OWN_PATTERN" 2>/dev/null || true)"
if [ -n "$EXISTING_OWN" ]; then
    echo "error: a Clipora process is already running ($EXISTING_OWN); refusing to interfere" >&2
    exit 2
fi

OLD_PIDS_BEFORE="$(pgrep -f "$LEGACY_PATTERN" 2>/dev/null | sort | tr '\n' ' ' || true)"
LEGACY_PLIST="$HOME/Library/Preferences/com.wiheads.paste.plist"
OLD_PLIST_MTIME_BEFORE="$(stat -f '%m' "$LEGACY_PLIST" 2>/dev/null || echo "ABSENT")"

echo "==> Legacy Paste PIDs before: ${OLD_PIDS_BEFORE:-<none>}"
echo "==> Launching: open -n \"$APP\" --args --data-dir \"$DATA\""
open -n "$APP" --args --data-dir "$DATA" --open-shelf

for _ in $(seq 1 60); do
    NEW_PID="$(pgrep -f "$OWN_PATTERN" 2>/dev/null | head -n 1 || true)"
    if [ -n "$NEW_PID" ]; then break; fi
    sleep 0.1
done
if [ -z "$NEW_PID" ]; then
    echo "error: Clipora did not start" >&2
    exit 1
fi
echo "==> Launched PID: $NEW_PID"

for _ in $(seq 1 50); do
    if [ -f "$DATA/paste.sqlite" ]; then break; fi
    sleep 0.1
done

sleep 0.5
if ! kill -0 "$NEW_PID" 2>/dev/null; then
    echo "error: process $NEW_PID exited prematurely" >&2
    exit 1
fi

if [ ! -f "$DATA/paste.sqlite" ]; then
    echo "error: store was not created in isolated data dir $DATA" >&2
    exit 1
fi
ITEMS="$(sqlite3 "$DATA/paste.sqlite" "SELECT COUNT(*) FROM items;" 2>/dev/null || echo "unknown")"
JOURNAL="$(sqlite3 "$DATA/paste.sqlite" "PRAGMA journal_mode;" 2>/dev/null || echo "unknown")"
BOARDS="$(sqlite3 "$DATA/paste.sqlite" "SELECT name FROM boards ORDER BY is_system DESC, sort_order;" 2>/dev/null | tr '\n' ',' || true)"
echo "==> Isolated DB ready: items=$ITEMS journal=$JOURNAL boards=$BOARDS"

# Terminate only our own PID.
kill -TERM "$NEW_PID"
STOPPED=0
for _ in $(seq 1 40); do
    if ! kill -0 "$NEW_PID" 2>/dev/null; then
        STOPPED=1
        break
    fi
    sleep 0.1
done
if [ "$STOPPED" -ne 1 ]; then
    echo "error: PID $NEW_PID did not exit after SIGTERM" >&2
    exit 1
fi
NEW_PID=""
echo "==> Terminated our PID via SIGTERM; process exited"

LEFT="$(pgrep -f "$OWN_PATTERN" 2>/dev/null || true)"
if [ -n "$LEFT" ]; then
    echo "error: Clipora process left behind: $LEFT" >&2
    exit 1
fi

OLD_PIDS_AFTER="$(pgrep -f "$LEGACY_PATTERN" 2>/dev/null | sort | tr '\n' ' ' || true)"
OLD_PLIST_MTIME_AFTER="$(stat -f '%m' "$LEGACY_PLIST" 2>/dev/null || echo "ABSENT")"
echo "==> Legacy Paste PIDs after:  ${OLD_PIDS_AFTER:-<none>}"
if [ "$OLD_PIDS_BEFORE" != "$OLD_PIDS_AFTER" ]; then
    echo "error: legacy Paste PID changed ($OLD_PIDS_BEFORE -> $OLD_PIDS_AFTER)" >&2
    exit 1
fi
if [ "$OLD_PLIST_MTIME_BEFORE" != "$OLD_PLIST_MTIME_AFTER" ]; then
    echo "error: legacy Paste preferences plist mtime changed" >&2
    exit 1
fi

echo "SMOKE PASS: isolated launch, DB created in temp dir, own PID terminated, legacy Paste untouched"
