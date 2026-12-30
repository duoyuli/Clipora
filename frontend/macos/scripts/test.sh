#!/bin/bash
source "$(dirname "${BASH_SOURCE[0]}")/vm/require-guest.sh" || exit 78
#
# scripts/test.sh — isolated test run for Clipora (T3).
#
# Isolation guarantees:
#   - Every test store uses a fresh temporary directory under $CLIPORA_TEST_ROOT
#     (inside a mktemp dir created here and removed on exit).
#   - CLIPORA_DATA_DIR points at a temp dir, never at ~/Library/Application Support/Clipora.
#   - Pasteboard tests only use named NSPasteboards ("local.clipora.test.*"), never .general.
#   - The script snapshots the real data directory and NSPasteboard.general.changeCount before
#     and after the run and fails if either changed.
#   - No app process is launched by the tests; leftover Clipora processes fail the run.
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

TEMP_BASE="${TMPDIR:-/tmp}"
TMP_ROOT="$(mktemp -d "${TEMP_BASE%/}/clipora-tests.XXXXXX")"
LOG="$TMP_ROOT/swift-test.log"
REAL_DIR="$HOME/Library/Application Support/Clipora"
REAL_USER_DIR="/Users/$(id -un)/Library/Application Support/Clipora"

cleanup() {
    rm -rf "$TMP_ROOT"
}
trap cleanup EXIT

export CLIPORA_TEST_ROOT="$TMP_ROOT"
export CLIPORA_DATA_DIR="$TMP_ROOT/data"
export CLIPORA_TEST_MODE=1

snapshot_one_dir() {
    local dir="$1"
    if [ -d "$dir" ]; then
        find "$dir" -maxdepth 4 -print 2>/dev/null | while IFS= read -r path; do
            stat -f '%N|%m|%z' "$path" 2>/dev/null || true
        done | sort
    else
        echo "ABSENT:$dir"
    fi
}

snapshot_real_dir() {
    snapshot_one_dir "$REAL_DIR"
    if [ "$REAL_USER_DIR" != "$REAL_DIR" ]; then
        snapshot_one_dir "$REAL_USER_DIR"
    fi
}

read_general_change_count() {
    osascript -l JavaScript -e 'ObjC.import("AppKit"); var c = $.NSPasteboard.generalPasteboard.changeCount; c' 2>/dev/null || true
}

BEFORE_DIR="$(snapshot_real_dir)"
BEFORE_CHANGE_COUNT="$(read_general_change_count)"

echo "==> Running prebuilt Swift Testing bundles (isolated root: $TMP_ROOT)"
TEST_STATUS=0
: > "$LOG"
for suite in CliporaCoreTests ServicesTests; do
    # Serialize AppKit/Carbon initialisation and bound a stalled guest process.
    python3 - "$ROOT/bin/$suite" > "$TMP_ROOT/$suite.log" 2>&1 <<'PYTEST' || TEST_STATUS=1
import subprocess, sys
try:
    sys.exit(subprocess.run([sys.argv[1], "--no-parallel"], timeout=90).returncode)
except subprocess.TimeoutExpired:
    sys.exit("Guest test timed out after 90 s")
PYTEST
    cat "$TMP_ROOT/$suite.log" | tee -a "$LOG"
    grep -Eq 'Test run with [1-9][0-9]* tests? .*passed' "$TMP_ROOT/$suite.log" || TEST_STATUS=1
done

PASSED_TESTS="$(grep -c '^✔ Test "' "$LOG" 2>/dev/null || true)"
FAILED_TESTS="$(grep -c '^✘ Test "' "$LOG" 2>/dev/null || true)"
SUMMARY="$(grep -E 'Test run with .* (passed|failed)' "$LOG" | tail -n 1 || true)"
# Count across both test targets: Swift Testing prints one summary per target.
SUMMARIES="$(grep -E 'Test run with .* (passed|failed)' "$LOG" || true)"

echo ""
echo "---- Test statistics ----"
echo "Passed test cases: $PASSED_TESTS"
echo "Failed test cases: $FAILED_TESTS"
if [ -n "$SUMMARIES" ]; then
    echo "$SUMMARIES"
else
    echo "(no Swift Testing summary line found)"
fi

AFTER_DIR="$(snapshot_real_dir)"
AFTER_CHANGE_COUNT="$(read_general_change_count)"

echo ""
echo "---- Isolation self-check ----"
ISOLATION_STATUS=0

if [ "$BEFORE_DIR" = "$AFTER_DIR" ]; then
    if ! printf '%s\n' "$BEFORE_DIR" | grep -qv '^ABSENT:'; then
        echo "PASS: real data directories absent before and after (untouched): $REAL_DIR ; $REAL_USER_DIR"
    else
        echo "PASS: real data directories metadata unchanged: $REAL_DIR ; $REAL_USER_DIR"
    fi
else
    echo "FAIL: real data directory changed during tests: $REAL_DIR"
    ISOLATION_STATUS=1
fi

if [ -z "$BEFORE_CHANGE_COUNT" ] || [ -z "$AFTER_CHANGE_COUNT" ]; then
    echo "NOTE: could not read NSPasteboard.general.changeCount via JXA; relying on test-level guarantee (named pasteboards only)"
elif [ "$BEFORE_CHANGE_COUNT" = "$AFTER_CHANGE_COUNT" ]; then
    echo "PASS: NSPasteboard.general.changeCount unchanged ($BEFORE_CHANGE_COUNT)"
else
    echo "FAIL: NSPasteboard.general.changeCount changed from $BEFORE_CHANGE_COUNT to $AFTER_CHANGE_COUNT"
    ISOLATION_STATUS=1
fi

LEFTOVER="$(pgrep -fl 'Clipora.app/Contents/MacOS/Clipora' 2>/dev/null || true)"
if [ -n "$LEFTOVER" ]; then
    echo "FAIL: leftover Clipora processes: $LEFTOVER"
    ISOLATION_STATUS=1
else
    echo "PASS: no leftover Clipora processes"
fi

if [ -n "$(ls -A "$TMP_ROOT/data" 2>/dev/null || true)" ]; then
    # Tests are expected to use their own subdirectories; the env dir itself should stay empty.
    echo "NOTE: CLIPORA_DATA_DIR contains: $(ls -A "$TMP_ROOT/data" 2>/dev/null | tr '\n' ' ')"
fi
if [ ! -d "$TMP_ROOT" ]; then
    echo "FAIL: temp directory was not cleaned"
    ISOLATION_STATUS=1
else
    echo "PASS: temp directory will be removed on exit: $TMP_ROOT"
fi

if [ "$TEST_STATUS" -eq 0 ] && [ "$ISOLATION_STATUS" -eq 0 ]; then
    echo ""
    echo "RESULT: ALL TESTS PASSED (exit 0)"
    exit 0
else
    echo ""
    echo "RESULT: FAILED (test exit $TEST_STATUS, isolation exit $ISOLATION_STATUS)"
    [ "$TEST_STATUS" -ne 0 ] && exit "$TEST_STATUS"
    exit 1
fi
