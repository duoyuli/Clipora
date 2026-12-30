#!/bin/bash
set -euo pipefail
cd "$HOME"
source ./require-guest.sh
out="$HOME/report"
mkdir -p "$out"
exec >"$out/upgrade.log" 2>&1
trap 'echo "rc=$?"' EXIT
app='/Applications/Clipora.app'
exe="$app/Contents/MacOS/Clipora"
db="$HOME/Library/Application Support/Clipora/paste.sqlite"
install_package(){
    cd "$HOME/$1"
    codesign --verify --strict --deep --verbose=2 "dist/Clipora.app"
    CLIPORA_NO_PAUSE=1 './Install Clipora.command' --replace
    codesign --verify --strict --deep --verbose=2 "$app"
    codesign -d -vvv -r- "$app"
    plutil -p "$app/Contents/Info.plist"
    cmp "$exe" "dist/Clipora.app/Contents/MacOS/Clipora"
    shasum -a 256 "$exe" 'Install Clipora.command'
}
start(){ "$exe" "$@" & pid=$!; sleep 3; kill -0 "$pid"; }
stop(){ kill -TERM "$pid"; wait "$pid" || true; }
dump(){ sqlite3 "$db" 'select id,title,plain_text,attachment_file from items order by id; select * from prefs; pragma integrity_check;'; }
test ! -e "$app" && test ! -e "$db" || exit 3
install_package old3
start
"$HOME/pn/bin/guest-helper" write-mixed '合成，中文！样例'
sleep 1
"$HOME/pn/bin/guest-helper" write-image
sleep 1
stop
python3 - "$db" <<'PY'
import sqlite3,json,sys
con=sqlite3.connect(sys.argv[1])
row=con.execute("select value from prefs where key='preferences'").fetchone()
p=json.loads(row[0]) if row else dict(retentionDays=30,diskQuotaMB=2048)
p.update(pinModifier="ctrl",plainModifier="alt",quickModifier="meta",directPaste=True,soundEffects=False)
con.execute("insert or replace into prefs(key,value) values ('preferences',?)",(json.dumps(p),))
con.commit()
PY
dump >"$out/prior.txt"
install_package pn
start --open-prefs
dump >"$out/upgraded.txt"
diff "$out/prior.txt" "$out/upgraded.txt"
echo "same records and prefs"
sleep 5
stop
start --open-shelf
sleep 4
stop
dump
test "$(sqlite3 "$db" 'select count(*) from items')" -eq 2
