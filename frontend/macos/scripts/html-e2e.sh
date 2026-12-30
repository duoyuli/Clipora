#!/bin/bash
source "$(dirname "${BASH_SOURCE[0]}")/vm/require-guest.sh" || exit 78
#
# scripts/html-e2e.sh — end-to-end verification of HTML rich-text support against the REAL
# packaged app process, isolated data directory and uniquely named test pasteboard.
#
# Coverage (T13):
#   A. synthetic HTML-only (styled) -> DB richText, public.rtf attachment, readable plain text,
#      style retained in the stored RTF (bold/italic/underline/colour/font sizes)
#   B. synthetic HTML + plain text (styled) -> richText, plain/title from HTML readable body,
#      style retained
#   C. HTML-only without style -> text; single URL + bare <a> HTML -> link;
#      legacy "Apple HTML pasteboard type" -> richText; HTML with ConcealedType -> ignored
#   D. styled RTF source regression (capture still richText with public.rtf)
#   E. dedupe: copying the same HTML again refreshes created_at, keeps 1 row and the same id
#   F. terminate + restart on the same data dir -> cards/attachments still readable, app reloads
#      the same item count
#   G. write-back after restart via CliporaCore's real SQLiteStore + PasteboardWriter on the
#      isolated named pasteboard: original -> public.rtf + public.utf8-plain-text (RTF decodes
#      with style); plain-text mode -> public.utf8-plain-text only (no public.rtf); own-write
#      marker prevents a duplicate capture by the running app
#   H. isolation: named pasteboard changeCount advanced, general.changeCount unchanged,
#      real data dirs absent/unchanged, legacy Paste untouched, no leftover processes
#
# Isolation: temp data dir + uniquely named NSPasteboard ("local.clipora.htmle2e.*") +
# synthetic samples only. Never writes/clears NSPasteboard.general (read-only changeCount check
# only), never authorizes anything, never enables login items, only terminates its own PID,
# removes its temp dir on exit.
#
# Prebuilt helpers (optional, for machines without a Swift toolchain):
#   CLIPORA_E2E_HELPER_BIN=/path/to/pbhelper
#     If set to an executable file, copies it to the temp pasteboard helper and skips the
#     `swiftc` compile of scripts/e2e-helper.swift.
#   CLIPORA_E2E_WBHELPER_BIN=/path/to/wbhelper
#     If set to an executable file, copies it to the temp write-back helper and skips the
#     `swiftc` compile of scripts/html-e2e-writeback.swift against Sources/CliporaCore.
#   Both are independent: either, both or neither may be set. They are used by scripts/vm/ entry
#   points that build the helpers on the host and hand them to a clean VM without CLT/Swift.
#   When unset (the default), the script compiles with swiftc exactly as before; all assertions
#   and the check count are identical in both modes.
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/Clipora.app"
EXE="$APP/Contents/MacOS/Clipora"
HELPER_SRC="$ROOT/scripts/e2e-helper.swift"
WRITEBACK_SRC="$ROOT/scripts/html-e2e-writeback.swift"
OWN_PATTERN="Clipora.app/Contents/MacOS/Clipora"
LEGACY_PATTERN="/Applications/Paste.app/Contents/MacOS/Paste"
LEGACY_PLIST_REAL="$HOME/Library/Preferences/com.wiheads.paste.plist"
LEGACY_CONTAINER="$HOME/Library/Containers/com.wiheads.paste"
LEGACY_DATA_REAL="$HOME/Library/Application Support/Paste"
REAL_APP_SUPPORT="$HOME/Library/Application Support/Clipora"
HOME_APP_SUPPORT="$HOME/Library/Application Support/Clipora"
PCORE="$ROOT/Sources/CliporaCore"

if [ ! -x "$EXE" ]; then
    echo "error: $APP not built; run scripts/build.sh first" >&2
    exit 1
fi
[ -f "$WRITEBACK_SRC" ] || { echo "error: missing $WRITEBACK_SRC" >&2; exit 1; }

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/clipora-htmle2e.XXXXXX")"
DATA="$TMP_ROOT/data"
DB="$DATA/paste.sqlite"
PB="local.clipora.htmle2e.$(date +%s).$$"
HELPER="$TMP_ROOT/pbhelper"
WBHELPER="$TMP_ROOT/wbhelper"
APP_PID=""
APP_LOG=""
LOG_INDEX=0
PASS_COUNT=0

cleanup() {
    if [ -n "$APP_PID" ] && kill -0 "$APP_PID" 2>/dev/null; then
        kill -TERM "$APP_PID" 2>/dev/null || true
        sleep 0.4
        kill -KILL "$APP_PID" 2>/dev/null || true
    fi
    if [ -x "$HELPER" ]; then
        "$HELPER" clear "$PB" >/dev/null 2>&1 || true
    fi
    rm -rf "$TMP_ROOT"
}
trap cleanup EXIT

pass() { PASS_COUNT=$((PASS_COUNT + 1)); printf 'PASS  %s\n' "$*"; }
fail() {
    printf '\nFAIL  %s\n' "$1" >&2
    if [ -n "$APP_LOG" ] && [ -f "$APP_LOG" ]; then
        echo "--- app log (tail) ---" >&2
        tail -n 30 "$APP_LOG" >&2 || true
    fi
    exit 1
}
assert_eq() {
    local actual="$1" expected="$2" msg="$3"
    if [ "$actual" = "$expected" ]; then pass "$msg"; else fail "$msg (expected '$expected', got '$actual')"; fi
}
assert_contains() {
    local haystack="$1" needle="$2" msg="$3"
    if printf '%s' "$haystack" | grep -Fq -- "$needle"; then pass "$msg"; else fail "$msg (missing '$needle' in '$haystack')"; fi
}
assert_not_contains() {
    local haystack="$1" needle="$2" msg="$3"
    if printf '%s' "$haystack" | grep -Fq -- "$needle"; then fail "$msg (unexpected '$needle' in '$haystack')"; else pass "$msg"; fi
}
assert_log_contains() {
    local file="$1" pattern="$2" msg="$3"
    if grep -Fq -- "$pattern" "$file" 2>/dev/null; then pass "$msg"; else fail "$msg (log missing '$pattern')"; fi
}

q() { sqlite3 -cmd ".timeout 5000" -noheader -separator '|' "$DB" "$1"; }
hb() { "$HELPER" "$@"; }

pid_alive() {
    local pid="$1" st
    st="$(ps -p "$pid" -o stat= 2>/dev/null | tr -d ' ' || true)"
    [ -n "$st" ] && case "$st" in Z*) return 1 ;; *) return 0 ;; esac
    return 1
}

wait_sql_eq() {
    local expected="$1" sql="$2" desc="$3" tries="${4:-80}" i=0 v=""
    while [ "$i" -lt "$tries" ]; do
        if [ -n "$APP_PID" ] && ! pid_alive "$APP_PID"; then fail "app exited while waiting for $desc"; fi
        v="$(q "$sql" 2>/dev/null || true)"
        if [ "$v" = "$expected" ]; then return 0; fi
        sleep 0.15
        i=$((i + 1))
    done
    fail "timed out waiting for $desc: expected '$expected', last '$v'"
}

wait_number_gt() {
    local sql="$1" threshold="$2" desc="$3" tries="${4:-80}" i=0 v=""
    while [ "$i" -lt "$tries" ]; do
        if [ -n "$APP_PID" ] && ! pid_alive "$APP_PID"; then fail "app exited while waiting for $desc"; fi
        v="$(q "$sql" 2>/dev/null || true)"
        if [ -n "$v" ] && awk -v a="$v" -v b="$threshold" 'BEGIN { exit !(a + 0 > b + 0) }'; then return 0; fi
        sleep 0.15
        i=$((i + 1))
    done
    fail "timed out waiting for $desc (last value '$v')"
}

wait_log_contains() {
    local file="$1" pattern="$2" desc="$3" tries="${4:-60}" i=0
    while [ "$i" -lt "$tries" ]; do
        if [ -n "$APP_PID" ] && ! pid_alive "$APP_PID"; then fail "app exited while waiting for $desc"; fi
        if grep -Fq -- "$pattern" "$file" 2>/dev/null; then return 0; fi
        sleep 0.15
        i=$((i + 1))
    done
    fail "timed out waiting for $desc: log missing '$pattern'"
}

start_app() {
    LOG_INDEX=$((LOG_INDEX + 1))
    APP_LOG="$TMP_ROOT/app-$LOG_INDEX.log"
    "$EXE" --data-dir "$DATA" --test-pasteboard "$PB" --open-shelf >"$APP_LOG" 2>&1 &
    APP_PID=$!
    local i=0
    while [ "$i" -lt 100 ]; do
        if ! pid_alive "$APP_PID"; then
            cat "$APP_LOG" >&2 || true
            fail "app exited during startup (pid $APP_PID)"
        fi
        if [ -f "$DB" ] && grep -Fq "Clipora launched." "$APP_LOG"; then break; fi
        sleep 0.1
        i=$((i + 1))
    done
    if ! grep -Fq "Clipora launched." "$APP_LOG"; then
        cat "$APP_LOG" >&2 || true
        fail "app did not log launch (instance $LOG_INDEX)"
    fi
    pid_alive "$APP_PID" || fail "app not alive after launch (instance $LOG_INDEX)"
    assert_log_contains "$APP_LOG" "TEST pasteboard mode active" "instance $LOG_INDEX: isolated test pasteboard mode active (never general)"
    sleep 0.45
}

stop_app() {
    if [ -z "$APP_PID" ]; then return 0; fi
    local pid="$APP_PID"
    APP_PID=""
    kill -TERM "$pid" 2>/dev/null || true
    local i=0
    while [ "$i" -lt 60 ] && pid_alive "$pid"; do
        sleep 0.1
        i=$((i + 1))
    done
    if pid_alive "$pid"; then
        kill -KILL "$pid" 2>/dev/null || true
        sleep 0.2
    fi
    wait "$pid" 2>/dev/null || true
    pass "app pid $pid terminated via SIGTERM (own PID only)"
}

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

# --- Preconditions -------------------------------------------------------------------------
if [ -n "$(pgrep -f "$OWN_PATTERN" 2>/dev/null || true)" ]; then
    echo "error: a Clipora process is already running; refusing to interfere" >&2
    pgrep -fl "$OWN_PATTERN" >&2 || true
    exit 2
fi

echo "==> Compiling isolated pasteboard helper (swiftc)"
if [ -n "${CLIPORA_E2E_HELPER_BIN:-}" ]; then
    if [ ! -f "$CLIPORA_E2E_HELPER_BIN" ] || [ ! -x "$CLIPORA_E2E_HELPER_BIN" ]; then
        echo "error: CLIPORA_E2E_HELPER_BIN is not an executable file: $CLIPORA_E2E_HELPER_BIN" >&2
        exit 1
    fi
    echo "==> using prebuilt isolated pasteboard helper (skipping swiftc): $CLIPORA_E2E_HELPER_BIN"
    cp "$CLIPORA_E2E_HELPER_BIN" "$HELPER"
    chmod +x "$HELPER"
elif ! swiftc -O -o "$HELPER" "$HELPER_SRC" >"$TMP_ROOT/helper-build.log" 2>&1; then
    cat "$TMP_ROOT/helper-build.log" >&2
    fail "failed to compile $HELPER_SRC"
fi

echo "==> Compiling isolated write-back helper against CliporaCore sources (swiftc)"
if [ -n "${CLIPORA_E2E_WBHELPER_BIN:-}" ]; then
    if [ ! -f "$CLIPORA_E2E_WBHELPER_BIN" ] || [ ! -x "$CLIPORA_E2E_WBHELPER_BIN" ]; then
        echo "error: CLIPORA_E2E_WBHELPER_BIN is not an executable file: $CLIPORA_E2E_WBHELPER_BIN" >&2
        exit 1
    fi
    echo "==> using prebuilt isolated write-back helper (skipping swiftc): $CLIPORA_E2E_WBHELPER_BIN"
    cp "$CLIPORA_E2E_WBHELPER_BIN" "$WBHELPER"
    chmod +x "$WBHELPER"
else
    mkdir -p "$TMP_ROOT/wb"
    cp "$WRITEBACK_SRC" "$TMP_ROOT/wb/main.swift"
    if ! swiftc -O -o "$WBHELPER" \
        "$PCORE/Presentation.swift" "$PCORE/AppContract.swift" "$PCORE/Storage/AppPaths.swift" "$PCORE/Clipboard/ClipDisplay.swift" \
        "$PCORE/Clipboard/ClipParser.swift" "$PCORE/Clipboard/HTMLRichText.swift" "$PCORE/Clipboard/ClipboardCapture.swift" \
        "$PCORE/Clipboard/ClipboardSnapshot.swift" "$PCORE/Hotkeys.swift" "$PCORE/Models.swift" \
        "$PCORE/Clipboard/PasteboardWriter.swift" "$PCORE/Storage/SQLiteStore.swift" \
        "$TMP_ROOT/wb/main.swift" >"$TMP_ROOT/wb-build.log" 2>&1; then
        tail -n 40 "$TMP_ROOT/wb-build.log" >&2
        fail "failed to compile $WRITEBACK_SRC against CliporaCore"
    fi
fi
pass "isolated helpers built"

LEGACY_RUNNING_BEFORE="$(pgrep -f "$LEGACY_PATTERN" 2>/dev/null | tr '\n' ' ' || true)"
echo "==> Legacy Paste PIDs before: ${LEGACY_RUNNING_BEFORE:-<none>}"
BEFORE_LEGACY="$(legacy_snapshot)"
BEFORE_REAL="$(snapshot_real_dirs)"
BEFORE_GENERAL="$(hb general-changecount)"
BEFORE_NAMED="$(hb changecount "$PB")"
echo "==> Isolation baseline: general.changeCount=$BEFORE_GENERAL named[$PB].changeCount=$BEFORE_NAMED"

# --- Synthetic HTML samples (inside the temp dir only) -------------------------------------
SAMPLE_DIR="$TMP_ROOT/samples"
mkdir -p "$SAMPLE_DIR"

cat >"$SAMPLE_DIR/html-only-styled.html" <<'HTML'
<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>HTML_ONLY_HEAD_SENTINEL</title>
<style>@import url("http://127.0.0.1:9/import.css"); body { color: red; }</style>
<script>fetch("http://127.0.0.1:9/script-should-not-run"); document.write("HTML_SCRIPT_SENTINEL");</script>
</head>
<body>
<img src="http://127.0.0.1:9/external.png" alt="HTML_IMG_SENTINEL">
<div style="color:#d92b25;font-size:22px;font-family:Helvetica"><b>HTML 标题一行</b></div>
<p>第二段 <i style="color:#1a6bd9">蓝色斜体</i> 与 <u>下划线</u></p>
<p style="background-color:#fff3b0;font-size:18px"><span style="color:#7d3c98">背景高亮文字</span></p>
<ul><li>列表甲</li><li>列表乙</li></ul>
</body></html>
HTML
printf '第二段 蓝色斜体 与 下划线\n' >"$SAMPLE_DIR/html-only-styled.plain"

cat >"$SAMPLE_DIR/html-plus-plain.html" <<'HTML'
<html><body><p style="color:#c0392b;font-size:20px"><b>带纯文本的 HTML</b> <i>斜体部分</i></p></body></html>
HTML
printf '不应采用的纯文本快照 fallback\n' >"$SAMPLE_DIR/html-plus-plain.plain"

cat >"$SAMPLE_DIR/html-unstyled.html" <<'HTML'
<div><p>无样式 HTML 正文</p><p>第二行</p></div>
HTML

URL="https://example.com/clipora/html-e2e-link"
cat >"$SAMPLE_DIR/link-anchor.html" <<HTML
<meta charset="utf-8"><a href="$URL">$URL</a>
HTML
printf '%s' "$URL" >"$SAMPLE_DIR/link-anchor.plain"

cat >"$SAMPLE_DIR/html-legacy.html" <<'HTML'
<p style="color:#117a65;font-size:18px"><b>Legacy Apple HTML 富文本</b></p>
HTML

# --- Phase A: capture HTML-only styled + HTML+plain styled + other HTML sources ------------
echo ""
echo "==> Phase A: real app + HTML capture on isolated pasteboard $PB"
start_app

hb write-html "$PB" "$SAMPLE_DIR/html-only-styled.html" >/dev/null
wait_sql_eq "1" "SELECT COUNT(*) FROM items WHERE kind='richText';" "HTML-only styled captured as richText"

HTML_TITLE="$(q "SELECT title FROM items WHERE kind='richText';")"
HTML_PLAIN="$(q "SELECT plain_text FROM items WHERE kind='richText';")"
HTML_PREVIEW="$(q "SELECT preview_text FROM items WHERE kind='richText';")"
HTML_CHARS="$(q "SELECT character_count FROM items WHERE kind='richText';")"
HTML_BYTES="$(q "SELECT byte_size FROM items WHERE kind='richText';")"
HTML_ATT="$(q "SELECT COALESCE(attachment_file,'') FROM items WHERE kind='richText';")"
HTML_ATT_TYPE="$(q "SELECT COALESCE(attachment_type,'') FROM items WHERE kind='richText';")"
HTML_ID="$(q "SELECT id FROM items WHERE kind='richText';")"
assert_eq "$HTML_TITLE" "HTML 标题一行" "HTML-only card title is the first readable line"
assert_eq "$HTML_PLAIN" "$(printf 'HTML 标题一行\n第二段 蓝色斜体 与 下划线\n背景高亮文字\n• 列表甲\n• 列表乙')" "HTML-only card plain text keeps paragraphs, entities-free text and list markers"
assert_eq "$HTML_PREVIEW" "$HTML_PLAIN" "HTML-only preview uses readable HTML body"
assert_eq "$HTML_ATT_TYPE" "public.rtf" "HTML-only richText attachment type stored as public.rtf"
if [ -n "$HTML_ATT" ] && [[ "$HTML_ATT" == *.rtf ]] && [ -f "$DATA/attachments/$HTML_ATT" ]; then
    pass "HTML-only attachment file exists with .rtf extension ($HTML_ATT)"
else
    fail "HTML-only .rtf attachment missing ($HTML_ATT)"
fi
ATT_SIZE="$(stat -f '%z' "$DATA/attachments/$HTML_ATT" 2>/dev/null || echo 0)"
assert_eq "$ATT_SIZE" "$HTML_BYTES" "attachment byte size matches stored byte_size"
HTML_CHARS_EXPECTED="$(PYTHONUTF8=1 python3 -c 'import sys; print(len(sys.argv[1]))' "$HTML_PLAIN")"
assert_eq "$HTML_CHARS" "$HTML_CHARS_EXPECTED" "character_count equals readable plain-text length"
SUMMARY_HTML="$(hb rtf-summary-file "$DATA/attachments/$HTML_ATT")"
assert_contains "$SUMMARY_HTML" "bold=1" "stored RTF decodes with bold text"
assert_contains "$SUMMARY_HTML" "italic=1" "stored RTF decodes with italic text"
assert_contains "$SUMMARY_HTML" "underline=1" "stored RTF decodes with underline"
assert_contains "$SUMMARY_HTML" "color=1" "stored RTF decodes with colour/background"
assert_contains "$SUMMARY_HTML" "16.5" "stored RTF keeps 22px headline size"
assert_contains "$SUMMARY_HTML" "13.5" "stored RTF keeps 18px secondary size"
assert_not_contains "$SUMMARY_HTML" "HTML_SCRIPT_SENTINEL" "script text never enters stored RTF"
assert_not_contains "$SUMMARY_HTML" "HTML_ONLY_HEAD_SENTINEL" "head/title text never enters stored RTF"
assert_not_contains "$SUMMARY_HTML" "HTML_IMG_SENTINEL" "img alt/src never enters stored RTF"
assert_log_contains "$APP_LOG" "capture: kind=richText" "app log records richText capture"

# Environment-aware hotkey check: legacy Paste running -> conflict reported and ⇧⌘V not stolen;
# clean environment (fresh VM without /Applications/Paste.app) -> no conflict/failure log.
# The app logs only hotkey conflict/failure (never success), so absence of both is the evidence.
if [ -n "$LEGACY_RUNNING_BEFORE" ]; then
    wait_log_contains "$APP_LOG" "hotkey ⇧⌘V not registered — legacy Paste conflict" "hotkey conflict with running legacy Paste reported (not stolen)"
else
    sleep 0.6
    if grep -Fq -- "legacy Paste conflict" "$APP_LOG" || grep -Fq -- "hotkey ⇧⌘V failed" "$APP_LOG"; then
        fail "clean environment without legacy Paste: unexpected hotkey conflict/failure in app log"
    fi
    pass "no legacy Paste running: ⇧⌘V registered without conflict or failure (no conflict/failure log)"
fi

# HTML + plain text (styled): plain/title come from HTML readable body, style retained.
hb write-html "$PB" "$SAMPLE_DIR/html-plus-plain.html" --plain "$SAMPLE_DIR/html-plus-plain.plain" >/dev/null
wait_sql_eq "1" "SELECT COUNT(*) FROM items WHERE title='带纯文本的 HTML 斜体部分';" "HTML+plain styled captured as richText"
assert_eq "$(q "SELECT kind FROM items WHERE title='带纯文本的 HTML 斜体部分';")" "richText" "HTML+plain styled kind is richText"
assert_eq "$(q "SELECT plain_text FROM items WHERE title='带纯文本的 HTML 斜体部分';")" "带纯文本的 HTML 斜体部分" "HTML+plain readable plain text comes from HTML body"
assert_eq "$(q "SELECT attachment_type FROM items WHERE title='带纯文本的 HTML 斜体部分';")" "public.rtf" "HTML+plain attachment is public.rtf"
HP_ATT="$(q "SELECT COALESCE(attachment_file,'') FROM items WHERE title='带纯文本的 HTML 斜体部分';")"
if [ -f "$DATA/attachments/$HP_ATT" ]; then pass "HTML+plain attachment file exists ($HP_ATT)"; else fail "HTML+plain attachment missing ($HP_ATT)"; fi
SUMMARY_HP="$(hb rtf-summary-file "$DATA/attachments/$HP_ATT")"
assert_contains "$SUMMARY_HP" "bold=1" "HTML+plain RTF keeps bold"
assert_contains "$SUMMARY_HP" "italic=1" "HTML+plain RTF keeps italic"
assert_contains "$SUMMARY_HP" "color=1" "HTML+plain RTF keeps colour"
assert_not_contains "$SUMMARY_HP" "不应采用" "snapshot plain-text fallback is not stored for styled HTML"

# HTML-only unstyled -> text
hb write-html "$PB" "$SAMPLE_DIR/html-unstyled.html" >/dev/null
wait_sql_eq "1" "SELECT COUNT(*) FROM items WHERE kind='text';" "HTML-only unstyled captured as text"
assert_eq "$(q "SELECT plain_text FROM items WHERE kind='text';")" "$(printf '无样式 HTML 正文\n第二行')" "unstyled HTML plain text keeps paragraph breaks"

# Single URL + bare <a> HTML + plain -> link
hb write-html "$PB" "$SAMPLE_DIR/link-anchor.html" --plain "$SAMPLE_DIR/link-anchor.plain" >/dev/null
wait_sql_eq "1" "SELECT COUNT(*) FROM items WHERE kind='link';" "single URL with bare <a> HTML stays link"
assert_eq "$(q "SELECT url FROM items WHERE kind='link';")" "$URL" "link card keeps the single URL"

# Concealed HTML is ignored by default
hb write-html "$PB" "$SAMPLE_DIR/html-legacy.html" --concealed >/dev/null
sleep 0.9
assert_eq "$(q "SELECT COUNT(*) FROM items;")" "4" "ConcealedType HTML is not captured with default privacy setting"
wait_log_contains "$APP_LOG" "ConcealedType" "app log records concealed HTML skip reason"

# Legacy Apple HTML pasteboard type -> richText
hb write-html "$PB" "$SAMPLE_DIR/html-legacy.html" --legacy >/dev/null
wait_sql_eq "3" "SELECT COUNT(*) FROM items WHERE kind='richText';" "legacy Apple HTML type captured as richText"
assert_eq "$(q "SELECT plain_text FROM items WHERE title='Legacy Apple HTML 富文本';")" "Legacy Apple HTML 富文本" "legacy HTML readable text stored"
LEGACY_ATT="$(q "SELECT COALESCE(attachment_file,'') FROM items WHERE title='Legacy Apple HTML 富文本';")"
SUMMARY_LEGACY="$(hb rtf-summary-file "$DATA/attachments/$LEGACY_ATT")"
assert_contains "$SUMMARY_LEGACY" "bold=1" "legacy Apple HTML RTF keeps bold"

# Styled RTF source regression (existing public.rtf flow)
hb write-rtf "$PB" >/dev/null
wait_sql_eq "4" "SELECT COUNT(*) FROM items WHERE kind='richText';" "styled RTF source still captured as richText"
assert_eq "$(q "SELECT attachment_type FROM items WHERE title LIKE '合成富文本样本%';")" "public.rtf" "RTF source attachment type is public.rtf"
RTF_ATT="$(q "SELECT COALESCE(attachment_file,'') FROM items WHERE title LIKE '合成富文本样本%';")"
SUMMARY_RTF="$(hb rtf-summary-file "$DATA/attachments/$RTF_ATT")"
assert_contains "$SUMMARY_RTF" "bold=1" "RTF regression sample still decodes bold"
assert_contains "$SUMMARY_RTF" "color=1" "RTF regression sample still decodes colour"

assert_eq "$(q "SELECT COUNT(*) FROM items;")" "6" "html-e2e produced exactly 6 cards (4 richText, text, link)"
assert_eq "$(q "SELECT COUNT(*) FROM items WHERE kind='richText';")" "4" "4 richText cards: HTML-only, HTML+plain, legacy HTML, RTF"
assert_eq "$(hb general-changecount)" "$BEFORE_GENERAL" "NSPasteboard.general.changeCount unchanged during capture"

# --- Phase B: dedupe same HTML -------------------------------------------------------------
echo ""
echo "==> Phase B: dedupe identical HTML copy"
CREATED_BEFORE="$(q "SELECT printf('%.6f', created_at) FROM items WHERE id='$HTML_ID';")"
sleep 0.7
hb write-html "$PB" "$SAMPLE_DIR/html-only-styled.html" >/dev/null
wait_number_gt "SELECT printf('%.6f', created_at) FROM items WHERE id='$HTML_ID';" "$CREATED_BEFORE" "dedupe refreshes created_at for same HTML"
assert_eq "$(q "SELECT COUNT(*) FROM items;")" "6" "dedupe does not add a row for repeated HTML"
assert_eq "$(q "SELECT COUNT(*) FROM items WHERE kind='richText';")" "4" "richText count stable after HTML dedupe"
assert_eq "$(q "SELECT plain_text FROM items WHERE id='$HTML_ID';")" "$HTML_PLAIN" "deduped HTML item keeps the same readable body"

# --- Phase C: restart persistence ----------------------------------------------------------
echo ""
echo "==> Phase C: terminate + restart on same data dir"
STATE_BEFORE="$(q "SELECT id||'|'||kind||'|'||printf('%.6f',created_at)||'|'||title FROM items ORDER BY id;")"
ATT_BEFORE="$(ls -A "$DATA/attachments" | sort | tr '\n' ' ')"
stop_app
start_app
sleep 0.3
STATE_AFTER="$(q "SELECT id||'|'||kind||'|'||printf('%.6f',created_at)||'|'||title FROM items ORDER BY id;")"
if [ "$STATE_BEFORE" = "$STATE_AFTER" ]; then pass "items identical after restart"; else fail "items changed across restart"; fi
ATT_AFTER="$(ls -A "$DATA/attachments" | sort | tr '\n' ' ')"
assert_eq "$ATT_AFTER" "$ATT_BEFORE" "attachment files still present after restart"
assert_log_contains "$APP_LOG" "items=6 openShelf=1" "restarted app loads all 6 stored cards from the same data dir"
assert_eq "$(q "PRAGMA integrity_check;")" "ok" "SQLite PRAGMA integrity_check = ok"
if [ -f "$DATA/attachments/$HTML_ATT" ]; then pass "HTML .rtf attachment readable on disk after restart"; else fail "HTML attachment missing after restart"; fi
SUMMARY_AFTER_RESTART="$(hb rtf-summary-file "$DATA/attachments/$HTML_ATT")"
assert_contains "$SUMMARY_AFTER_RESTART" "bold=1" "stored HTML RTF decodes after restart"

# --- Phase D: write-back (original + plain) via persisted store ----------------------------
echo ""
echo "==> Phase D: write-back after restart on isolated named pasteboard"
HB_OUT="$("$WBHELPER" "$DATA" "$PB" original "HTML 标题一行")"
echo "writeback original: $HB_OUT"
assert_contains "$HB_OUT" "didWrite=1" "write-back helper wrote the persisted HTML richText item (original mode)"
assert_contains "$HB_OUT" "mode=original" "write-back mode is original"
sleep 0.7
assert_eq "$(q "SELECT COUNT(*) FROM items;")" "6" "own-write marker prevents the running app from recapturing write-back"

TYPES_ORIG="$(hb types "$PB")"
echo "types after original write-back: $TYPES_ORIG"
assert_contains "$TYPES_ORIG" "public.rtf" "original write-back includes public.rtf"
assert_contains "$TYPES_ORIG" "public.utf8-plain-text" "original write-back includes plain text fallback"
PB_STRING="$(hb string "$PB")"
assert_eq "$PB_STRING" "$HTML_PLAIN" "original write-back plain text equals the card's readable body"
PB_SUMMARY="$(hb rtf-summary "$PB")"
echo "rtf summary after original write-back: $PB_SUMMARY"
assert_contains "$PB_SUMMARY" "bold=1" "written-back RTF keeps bold"
assert_contains "$PB_SUMMARY" "italic=1" "written-back RTF keeps italic"
assert_contains "$PB_SUMMARY" "underline=1" "written-back RTF keeps underline"
assert_contains "$PB_SUMMARY" "color=1" "written-back RTF keeps colour/background"
assert_contains "$PB_SUMMARY" "16.5" "written-back RTF keeps the headline font size"
assert_not_contains "$PB_SUMMARY" "HTML_SCRIPT_SENTINEL" "written-back RTF never contains script text"

HB_PLAIN="$("$WBHELPER" "$DATA" "$PB" plain "HTML 标题一行")"
echo "writeback plain: $HB_PLAIN"
assert_contains "$HB_PLAIN" "didWrite=1" "write-back helper wrote the persisted HTML richText item (plain mode)"
assert_contains "$HB_PLAIN" "mode=plainText" "write-back mode is plainText"
sleep 0.7
assert_eq "$(q "SELECT COUNT(*) FROM items;")" "6" "plain write-back does not create a new card"
TYPES_PLAIN="$(hb types "$PB")"
echo "types after plain write-back: $TYPES_PLAIN"
assert_contains "$TYPES_PLAIN" "public.utf8-plain-text" "plain write-back includes public.utf8-plain-text"
assert_not_contains "$TYPES_PLAIN" "public.rtf" "plain write-back omits public.rtf"
assert_eq "$(hb has-type "$PB" "public.rtf")" "0" "plain write-back has no public.rtf data"
assert_eq "$(hb string "$PB")" "$HTML_PLAIN" "plain write-back carries the readable plain text"

# HTML+plain item also writes back with style.
HB_HP="$("$WBHELPER" "$DATA" "$PB" original "带纯文本的 HTML")"
assert_contains "$HB_HP" "didWrite=1" "HTML+plain item writes back in original mode"
PB_SUMMARY_HP="$(hb rtf-summary "$PB")"
assert_contains "$PB_SUMMARY_HP" "bold=1" "HTML+plain write-back RTF keeps bold"
assert_contains "$PB_SUMMARY_HP" "italic=1" "HTML+plain write-back RTF keeps italic"
assert_eq "$(hb string "$PB")" "带纯文本的 HTML 斜体部分" "HTML+plain write-back carries readable plain text"

# RTF source regression write-back still works and is not regressed by HTML support.
HB_RTF="$("$WBHELPER" "$DATA" "$PB" original "合成富文本样本")"
assert_contains "$HB_RTF" "didWrite=1" "RTF source item still writes back in original mode"
PB_SUMMARY_RTF="$(hb rtf-summary "$PB")"
assert_contains "$PB_SUMMARY_RTF" "bold=1" "RTF write-back keeps bold"
assert_contains "$PB_SUMMARY_RTF" "color=1" "RTF write-back keeps colour"
sleep 0.6
assert_eq "$(q "SELECT COUNT(*) FROM items;")" "6" "RTF write-back does not create a duplicate card"
wait_log_contains "$APP_LOG" "自身写入" "app log records own-write skip for write-back traffic"

# --- Phase E: isolation self-checks --------------------------------------------------------
echo ""
echo "==> Phase E: isolation self-checks"
stop_app
sleep 0.2

LEFT="$(pgrep -f "$OWN_PATTERN" 2>/dev/null || true)"
if [ -z "$LEFT" ]; then pass "no leftover Clipora processes"; else fail "leftover Clipora processes: $LEFT"; fi

NAMED_FINAL="$(hb changecount "$PB")"
if [ "$NAMED_FINAL" -gt "$BEFORE_NAMED" ]; then
    pass "named pasteboard changeCount advanced across run ($BEFORE_NAMED -> $NAMED_FINAL)"
else
    fail "named pasteboard changeCount did not advance"
fi
assert_eq "$(hb general-changecount)" "$BEFORE_GENERAL" "NSPasteboard.general.changeCount unchanged for entire html-e2e run"

AFTER_REAL="$(snapshot_real_dirs)"
if [ "$BEFORE_REAL" = "$AFTER_REAL" ]; then
    pass "real data directories absent/untouched: $REAL_APP_SUPPORT ; $HOME_APP_SUPPORT"
else
    fail "real data directory changed during html-e2e"
fi

AFTER_LEGACY="$(legacy_snapshot)"
if [ "$BEFORE_LEGACY" = "$AFTER_LEGACY" ]; then
    pass "legacy Paste PID / container / plist / data unchanged ($(printf '%s' "$BEFORE_LEGACY" | head -n 1))"
else
    printf '%s\n' "--- before ---" "$BEFORE_LEGACY" "--- after ---" "$AFTER_LEGACY" >&2
    fail "legacy Paste state changed during html-e2e"
fi

hb clear "$PB"

echo ""
echo "HTML E2E PASS: $PASS_COUNT checks passed; real app launched $LOG_INDEX times; isolated named pasteboard ($PB) cleared; temp dir removed on exit ($TMP_ROOT)"
