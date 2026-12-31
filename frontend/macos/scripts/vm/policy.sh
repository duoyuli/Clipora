#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
source scripts/vm/require-guest.sh
exec >"$HOME/report/policy.log" 2>&1
data=$(mktemp -d)
db="$data/paste.sqlite"
exe='/Applications/Clipora.app/Contents/MacOS/Clipora'
cycle(){
  "$exe" --data-dir "$data" --test-pasteboard pn.policy &
  pid=$!
  sleep 3
  kill -TERM "$pid"
  wait "$pid" || true
  sqlite3 "$db" 'pragma integrity_check; select title,attachment_file from items; select value from prefs;'
}
cycle
mkdir -p "$data/attachments"
for name in expired oldest recent; do
  bin/guest-helper png "$data/attachments/$name.png" 320 200
  dd if=/dev/zero bs=1024 count=500 >> "$data/attachments/$name.png" 2>/dev/null
done
sqlite3 "$db" <<'SQL'
INSERT INTO prefs(key,value) VALUES('preferences','{"retentionDays":30,"diskQuotaMB":1}');
WITH fixture(name,age) AS (VALUES ('expired',3000000), ('oldest',1000), ('recent',300))
INSERT INTO items(id,kind,title,plain_text,preview_text,source_name,created_at,content_hash,attachment_file,byte_size)
SELECT name,'image',name,'','','Test',strftime('%s','now')-age,name,name||'.png',571918 FROM fixture;
SQL
# One expired image and two fresh ones over the quota.
cycle
test "$(sqlite3 "$db" 'select id from items')" = recent
test ! -e "$data/attachments/expired.png"
test ! -e "$data/attachments/oldest.png"
test -s "$data/attachments/recent.png"
bytes=$(stat -f %z "$data"/paste.sqlite* "$data"/attachments/* | awk '{s+=$1}END{print s}')
echo "usage=$bytes"
test "$bytes" -le 1048576
echo 'PASS expiration + quota, newest preserved and stale attachments removed'
