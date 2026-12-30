#!/usr/bin/env python3
"""Isolated DB fixture helper for scripts/e2e.sh.

Operates only on the temporary data directory's paste.sqlite created by the e2e run.
Never touches legacy Paste or the real ~/Library/Application Support/Clipora.
"""
import json
import sqlite3
import sys
import time


def open_db(path):
    conn = sqlite3.connect(path)
    conn.execute("PRAGMA busy_timeout = 5000")
    return conn


def load_prefs(cur):
    row = cur.execute("SELECT value FROM prefs WHERE key = 'preferences'").fetchone()
    return json.loads(row[0]) if row and row[0] else {}


def save_prefs(cur, prefs):
    cur.execute(
        "INSERT INTO prefs(key, value) VALUES('preferences', ?) "
        "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
        (json.dumps(prefs, ensure_ascii=False),),
    )


def main():
    if len(sys.argv) < 4:
        print("usage: e2e-db.py <db> <command> ...", file=sys.stderr)
        sys.exit(2)
    db, cmd, args = sys.argv[1], sys.argv[2], sys.argv[3:]
    conn = open_db(db)
    cur = conn.cursor()

    if cmd == "set-pref-bool":
        key, raw = args[0], args[1].lower()
        prefs = load_prefs(cur)
        prefs[key] = raw == "true"
        save_prefs(cur, prefs)
    elif cmd == "age-fixture":
        prefs = load_prefs(cur)
        prefs.update(retentionDays=int(args[0]), diskQuotaMB=2048, retentionSetup="active")
        cur.execute("UPDATE items SET created_at = created_at - 3*86400")
        save_prefs(cur, prefs)
    elif cmd == "exclude-add":
        name, bundle = args[0], args[1]
        prefs = load_prefs(cur)
        entries = list(prefs.get("excludeApps") or [])
        entry = {"name": name}
        if bundle:
            entry["bundleID"] = bundle
        if not any(e.get("name") == name for e in entries):
            entries.append(entry)
        prefs["excludeApps"] = entries
        save_prefs(cur, prefs)
    elif cmd == "exclude-remove":
        name = args[0]
        prefs = load_prefs(cur)
        entries = [e for e in (prefs.get("excludeApps") or []) if e.get("name") != name]
        prefs["excludeApps"] = entries
        save_prefs(cur, prefs)
    elif cmd == "exclude-clear":
        prefs = load_prefs(cur)
        prefs["excludeApps"] = []
        save_prefs(cur, prefs)
    elif cmd == "pin":
        item_id, board_id, board_name, color_hex = args[0], args[1], args[2], args[3]
        row = cur.execute("SELECT id FROM items WHERE id = ?", (item_id,)).fetchone()
        if row is None:
            raise SystemExit("pin: item not found: %s" % item_id)
        existing = cur.execute("SELECT id FROM boards WHERE id = ?", (board_id,)).fetchone()
        if existing is None:
            next_order = (cur.execute(
                "SELECT COALESCE(MAX(sort_order), 0) FROM boards"
            ).fetchone()[0] or 0) + 1
            cur.execute(
                "INSERT INTO boards(id, name, color_hex, is_system, sort_order) VALUES (?, ?, ?, 0, ?)",
                (board_id, board_name, color_hex, next_order),
            )
        now = time.time()
        cur.execute(
            "INSERT OR IGNORE INTO pins(item_id, board_id, pinned_at) VALUES (?, ?, ?)",
            (item_id, board_id, now),
        )
        pos_row = cur.execute(
            "SELECT COALESCE(MAX(position), -1) FROM board_items WHERE board_id = ?", (board_id,)
        ).fetchone()
        position = (pos_row[0] if pos_row else -1) + 1
        cur.execute(
            "INSERT OR IGNORE INTO board_items(board_id, item_id, position) VALUES (?, ?, ?)",
            (board_id, item_id, position),
        )
    elif cmd == "prefs-field":
        prefs = load_prefs(cur)
        key = args[0]
        value = prefs.get(key)
        print(json.dumps(value, ensure_ascii=False))
    else:
        raise SystemExit("unknown command: %s" % cmd)

    conn.commit()
    conn.close()


if __name__ == "__main__":
    main()
