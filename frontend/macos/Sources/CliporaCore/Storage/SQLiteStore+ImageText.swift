import Foundation
import SQLite3

extension SQLiteStore {
    // MARK: Text found in images

    /// Kept apart from `items`, so that older versions can still open the database. No row means the
    /// image has not been read yet; an empty text means there was nothing to read.
    static let imageTextSQL = """
    CREATE TABLE IF NOT EXISTS image_text (
        item_id TEXT PRIMARY KEY NOT NULL REFERENCES items(id) ON DELETE CASCADE,
        text TEXT NOT NULL
    ) WITHOUT ROWID;
    """

    /// Images not read yet, newest first.
    func imagesWithoutText(limit: Int) throws -> [(id: String, url: URL)] {
        lock.lock(); defer { lock.unlock() }
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: """
        SELECT id, attachment_file FROM items
        WHERE kind = 'image' AND attachment_file IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM image_text t WHERE t.item_id = items.id)
        ORDER BY created_at DESC LIMIT ?
        """)
        stmt.bindInt(1, limit)
        var images: [(id: String, url: URL)] = []
        while try stmt.step(db: handle) {
            images.append((stmt.columnText(0), paths.attachmentsDirectory.appendingPathComponent(stmt.columnText(1))))
        }
        return images
    }

    /// Does nothing when the item was deleted meanwhile.
    func setImageText(_ text: String, forItem id: String) throws {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        try setImageTextUnlocked(text, forItem: id)
    }

    func setImageTextUnlocked(_ text: String, forItem id: String) throws {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "INSERT OR REPLACE INTO image_text(item_id, text) SELECT id, ? FROM items WHERE id = ?")
        stmt.bindText(1, text)
        stmt.bindText(2, id)
        _ = try stmt.step(db: handle)
    }

    /// All texts by item, or only the one of `id`.
    func imageTextsUnlocked(id: String? = nil) throws -> [String: String] {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT item_id, text FROM image_text WHERE text <> ''" + (id == nil ? "" : " AND item_id = ?"))
        if let id { stmt.bindText(1, id) }
        var texts: [String: String] = [:]
        while try stmt.step(db: handle) { texts[stmt.columnText(0)] = stmt.columnText(1) }
        return texts
    }
}
