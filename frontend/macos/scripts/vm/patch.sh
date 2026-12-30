#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
source scripts/vm/require-guest.sh
case "${1:-}" in before|after|restart|permission|dark|light) ;; *) exit 64 ;; esac
out="$HOME/report"
mkdir -p "$out"
exec >"$out/$1.log" 2>&1
trap 'echo "rc=$?"' EXIT
app='/Applications/Clipora.app'
db="$HOME/Library/Application Support/Clipora/paste.sqlite"
dump(){ sqlite3 "$db" 'select id,title,plain_text,hex(plain_text) from items order by id;select * from prefs;pragma integrity_check;'; }
probe(){
  HARNESS_MODE="$1" CLIPORA_DATA_DIR="$2" CLIPORA_TEST_PASTEBOARD=patch.check CLIPORA_EVIDENCE_DIR="$out" bin/UIRunner
}
if [[ "$1" == dark || "$1" == light ]]; then THEME="$1" probe windows "$(mktemp -d)"; exit; fi
if [[ "$1" == restart ]]; then probe restart "${db%/*}"; exit; fi
if [[ "$1" == permission ]]; then probe permission "$(mktemp -d)"; exit; fi
sample='合成，中文！样例'
if [[ "$1" == after ]]; then
  dump >"$out/prior.txt"
  sample='星河，晚安！测试'
fi
CLIPORA_NO_PAUSE=1 './Install Clipora.command' --replace
codesign --verify --strict --deep --verbose=2 "$app"
plutil -p "$app/Contents/Info.plist"
exe="$app/Contents/MacOS/Clipora"
cmp "$exe" "dist/Clipora.app/Contents/MacOS/Clipora"
shasum -a 256 "$exe" 'Install Clipora.command'
if [[ "$1" == after ]]; then
  dump >"$out/upgraded.txt"
  diff "$out/prior.txt" "$out/upgraded.txt"
fi
"$exe" >"$out/$1-app.log" 2>&1 & pid=$!
sleep 3
bin/guest-helper frontmost
bin/guest-helper write-mixed "$sample"
sleep 1
bin/guest-helper write-le "$sample-LE"
sleep 1
kill -TERM "$pid"; wait "$pid" || true
echo "input=$sample"
dump
if [[ "$1" == before ]]; then probe before "${db%/*}"; else
  probe restart "${db%/*}"
fi
