import Foundation
import SQLite3

extension SQLiteStore {
    // MARK: Items — queries

    public func item(id: String) throws -> ClipItem? {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try itemUnlocked(id: id)
    }

    func itemUnlocked(id: String) throws -> ClipItem? {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT \(Self.itemColumns) FROM items WHERE id = ?")
        stmt.bindText(1, id)
        guard try stmt.step(db: handle) else { return nil }
        let pins = try pinnedBoardIDsUnlocked(itemID: id)
        return itemFromRow(stmt, pinsMap: [id: pins], imageTexts: try imageTextsUnlocked(id: id))
    }

    private func itemByHashUnlocked(_ hash: String) throws -> ClipItem? {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT \(Self.itemColumns) FROM items WHERE content_hash = ?")
        stmt.bindText(1, hash)
        guard try stmt.step(db: handle) else { return nil }
        let id = stmt.columnText(0)
        let pins = try pinnedBoardIDsUnlocked(itemID: id)
        return itemFromRow(stmt, pinsMap: [id: pins])
    }

    public func allItems() throws -> [ClipItem] {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try allItemsUnlocked()
    }

    private func allItemsUnlocked() throws -> [ClipItem] {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT \(Self.itemColumns) FROM items ORDER BY created_at DESC, rowid DESC")
        let pins = try pinnedMapUnlocked()
        let texts = try imageTextsUnlocked()
        var items: [ClipItem] = []
        while try stmt.step(db: handle) {
            items.append(itemFromRow(stmt, pinsMap: pins, imageTexts: texts))
        }
        return items
    }

    public func items(inBoard boardID: String) throws -> [ClipItem] {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try itemsInBoardUnlocked(boardID: boardID)
    }

    func itemsInBoardUnlocked(boardID: String) throws -> [ClipItem] {
        guard let board = try boardUnlocked(id: boardID) else {
            throw StoreError.boardNotFound(boardID)
        }
        if board.isSystem {
            return try allItemsUnlocked()
        }
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT \(Self.itemColumns.split(separator: ",").map { "i." + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")) FROM items i JOIN board_items bi ON bi.item_id = i.id WHERE bi.board_id = ? ORDER BY bi.position ASC, bi.rowid ASC")
        stmt.bindText(1, boardID)
        let pins = try pinnedMapUnlocked()
        let texts = try imageTextsUnlocked()
        var items: [ClipItem] = []
        while try stmt.step(db: handle) {
            items.append(itemFromRow(stmt, pinsMap: pins, imageTexts: texts))
        }
        return items
    }

    func itemCountUnlocked() throws -> Int {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT COUNT(*) FROM items")
        guard try stmt.step(db: handle) else { return 0 }
        return stmt.columnInt(0)
    }

    private func pinnedItemCountUnlocked() throws -> Int {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT COUNT(*) FROM items i WHERE EXISTS (SELECT 1 FROM pins p WHERE p.item_id = i.id)")
        guard try stmt.step(db: handle) else { return 0 }
        return stmt.columnInt(0)
    }

    public func itemCount() throws -> Int {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try itemCountUnlocked()
    }

    public func pinnedCount() throws -> Int {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try pinnedItemCountUnlocked()
    }

    public func pinnedBoardIDs(forItem itemID: String) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try pinnedBoardIDsUnlocked(itemID: itemID)
    }

    private func unpinnedOldestUnlocked(limit: Int) throws -> [ClipItem] {
        guard limit > 0 else { return [] }
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT \(Self.itemColumns) FROM items i WHERE NOT EXISTS (SELECT 1 FROM pins p WHERE p.item_id = i.id) ORDER BY created_at ASC, id ASC LIMIT ?")
        stmt.bindInt(1, limit)
        var items: [ClipItem] = []
        while try stmt.step(db: handle) {
            items.append(itemFromRow(stmt, pinsMap: [:]))
        }
        return items
    }

    // MARK: Items — save / dedupe

    /// Save a captured clip. Identical content hash updates time/source and keeps pins;
    /// after the transaction commits a retention check runs with trigger `.save` and
    /// `keepItemID` = the saved item.
    @discardableResult
    public func save(_ captured: CapturedClip, now: Date = Date()) throws -> SaveResult {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        let saved: (item: ClipItem, didDeduplicate: Bool) = try transactionUnlocked {
            if let existing = try itemByHashUnlocked(captured.contentHash) {
                let newSourceName = captured.sourceName.isEmpty ? existing.sourceName : captured.sourceName
                let newBundleID = captured.sourceBundleID ?? existing.sourceBundleID
                let handle = try ensureOpenUnlocked()
                let update = try SQLiteStatement(db: handle, sql: "UPDATE items SET created_at = ?, source_name = ?, source_bundle_id = ? WHERE id = ?")
                update.bindDouble(1, now.timeIntervalSince1970)
                update.bindText(2, newSourceName)
                update.bindText(3, newBundleID)
                update.bindText(4, existing.id)
                _ = try update.step(db: handle)

                if let refreshed = try itemUnlocked(id: existing.id) {
                    return (refreshed, true)
                }
                var fallback = existing
                fallback.createdAt = now
                fallback.sourceName = newSourceName
                fallback.sourceBundleID = newBundleID
                return (fallback, true)
            }

            let id = UUID().uuidString
            var attachmentFile: String?
            var attachmentType: String?
            if let payload = captured.payloadData, !payload.isEmpty {
                let uti = captured.payloadType ?? "public.data"
                let name = "\(id).\(AttachmentFiles.fileExtension(forUTI: uti))"
                let url = paths.attachmentURL(named: name)
                do {
                    try FileManager.default.createDirectory(at: paths.attachmentsDirectory, withIntermediateDirectories: true)
                    try payload.write(to: url, options: .atomic)
                } catch {
                    throw StoreError.attachmentWriteFailed(error.localizedDescription)
                }
                attachmentFile = name
                attachmentType = uti
            }

            let item = ClipItem(
                id: id,
                kind: captured.kind,
                title: captured.title,
                plainText: captured.plainText,
                previewText: captured.previewText,
                sourceName: captured.sourceName,
                sourceBundleID: captured.sourceBundleID,
                createdAt: captured.createdAt,
                contentHash: captured.contentHash,
                byteSize: captured.byteSize,
                url: captured.url,
                files: captured.files,
                imageSize: captured.imageSize,
                characterCount: captured.characterCount,
                attachmentFile: attachmentFile,
                attachmentType: attachmentType,
                truncated: captured.truncated,
                isPinned: false,
                pinnedBoardIDs: []
            )
            try insertItemRowUnlocked(item)

            if let stored = try itemUnlocked(id: id) {
                return (stored, false)
            }
            return (item, false)
        }
        let cleanup = try enforceRetentionUnlocked(now: now, trigger: .save, keepItemID: saved.item.id)
        return SaveResult(item: saved.item, didDeduplicate: saved.didDeduplicate, cleanup: cleanup)
    }

    private func insertItemRowUnlocked(_ item: ClipItem) throws {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: """
        INSERT INTO items (id, kind, title, plain_text, preview_text, source_name, source_bundle_id, created_at, content_hash, byte_size, url, files_json, image_width, image_height, character_count, attachment_file, attachment_type, truncated)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """)
        stmt.bindText(1, item.id)
        stmt.bindText(2, item.kind.rawValue)
        stmt.bindText(3, item.title)
        stmt.bindText(4, item.plainText)
        stmt.bindText(5, item.previewText)
        stmt.bindText(6, item.sourceName)
        stmt.bindText(7, item.sourceBundleID)
        stmt.bindDouble(8, item.createdAt.timeIntervalSince1970)
        stmt.bindText(9, item.contentHash)
        stmt.bindInt(10, item.byteSize)
        stmt.bindText(11, item.url)
        if item.files.isEmpty {
            stmt.bindText(12, nil)
        } else if let data = try? JSONEncoder().encode(item.files), let json = String(data: data, encoding: .utf8) {
            stmt.bindText(12, json)
        } else {
            stmt.bindText(12, nil)
        }
        stmt.bindOptionalInt(13, item.imageSize?.width)
        stmt.bindOptionalInt(14, item.imageSize?.height)
        stmt.bindInt(15, item.characterCount)
        stmt.bindText(16, item.attachmentFile)
        stmt.bindText(17, item.attachmentType)
        stmt.bindInt(18, item.truncated ? 1 : 0)
        _ = try stmt.step(db: handle)
    }

    // MARK: Items — delete / undo

    /// Delete one item from history. The DB row, pins and board memberships are removed
    /// immediately; the attachment file is kept until `finalizeDelete(_:)` so `undoDelete(_:)`
    /// can restore the card. Returns nil when the item does not exist.
    public func deleteItem(id: String, now: Date = Date()) throws -> DeletedItemSnapshot? {
        try deleteItems(ids: [id], now: now).first
    }

    /// Delete several items in one transaction. Ids that no longer exist are skipped.
    public func deleteItems(ids: [String], now: Date = Date()) throws -> [DeletedItemSnapshot] {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try transactionUnlocked {
            let ordered = try boardUnlocked(id: Board.systemID)?.itemIds ?? []
            let indices = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($0.element, $0.offset) })
            let selected = try loadPreferencesUnlocked().selectedItemID
            let snapshots: [DeletedItemSnapshot] = try ids.compactMap { id in
                guard let item = try itemUnlocked(id: id) else { return nil }
                let snapshot = DeletedItemSnapshot(item: item, originalIndex: indices[id] ?? 0,
                                                   pinnedBoards: try pinnedPlacementsUnlocked(itemID: id),
                                                   wasSelected: selected == id, deletedAt: now)
                try deleteItemRowUnlocked(id: id, removeAttachment: false)
                return snapshot
            }
            try clearSelectionIfDeletedUnlocked(Set(snapshots.map(\.item.id)))
            return snapshots
        }
    }

    private func pinnedPlacementsUnlocked(itemID: String) throws -> [PinnedBoardPlacement] {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT p.board_id, COALESCE(bi.position, 0), p.pinned_at FROM pins p LEFT JOIN board_items bi ON bi.board_id = p.board_id AND bi.item_id = p.item_id WHERE p.item_id = ? ORDER BY p.pinned_at ASC")
        stmt.bindText(1, itemID)
        var placements: [PinnedBoardPlacement] = []
        while try stmt.step(db: handle) {
            placements.append(PinnedBoardPlacement(boardID: stmt.columnText(0),
                                                   position: stmt.columnInt(1),
                                                   pinnedAt: Date(timeIntervalSince1970: stmt.columnDouble(2))))
        }
        return placements
    }

    func itemExistsUnlocked(id: String) throws -> Bool {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT 1 FROM items WHERE id = ? LIMIT 1")
        stmt.bindText(1, id)
        return try stmt.step(db: handle)
    }

    /// Remove the items row and pin rows; returns the attachment file name that was referenced.
    @discardableResult
    private func deleteItemRowUnlocked(id: String, removeAttachment: Bool) throws -> String? {
        let handle = try ensureOpenUnlocked()
        let lookup = try SQLiteStatement(db: handle, sql: "SELECT attachment_file FROM items WHERE id = ?")
        lookup.bindText(1, id)
        let hasRow = try lookup.step(db: handle)
        let attachment: String? = hasRow ? lookup.columnOptionalText(0) : nil
        for sql in ["DELETE FROM pins WHERE item_id = ?", "DELETE FROM board_items WHERE item_id = ?", "DELETE FROM items WHERE id = ?"] {
            let stmt = try SQLiteStatement(db: handle, sql: sql)
            stmt.bindText(1, id)
            _ = try stmt.step(db: handle)
        }
        if removeAttachment, let attachment, !attachment.isEmpty {
            _ = removeAttachmentFileIfUnreferenced(named: attachment)
        }
        return attachment
    }

    /// Delete pins/board_items/items rows for `itemIDs` inside an existing transaction and
    /// return the attachment file names they referenced.
    func deleteRowsUnlocked(itemIDs: [String]) throws -> [String] {
        let handle = try ensureOpenUnlocked()
        var attachments: [String] = []
        for id in itemIDs {
            let lookup = try SQLiteStatement(db: handle, sql: "SELECT attachment_file FROM items WHERE id = ?")
            lookup.bindText(1, id)
            if try lookup.step(db: handle), let attachment = lookup.columnOptionalText(0), !attachment.isEmpty {
                attachments.append(attachment)
            }
            for sql in ["DELETE FROM pins WHERE item_id = ?", "DELETE FROM board_items WHERE item_id = ?", "DELETE FROM items WHERE id = ?"] {
                let stmt = try SQLiteStatement(db: handle, sql: sql)
                stmt.bindText(1, id)
                _ = try stmt.step(db: handle)
            }
        }
        return attachments
    }

    private func isAttachmentReferencedUnlocked(_ name: String) -> Bool {
        guard let handle = db else { return false }
        guard let stmt = try? SQLiteStatement(db: handle, sql: "SELECT 1 FROM items WHERE attachment_file = ? LIMIT 1") else { return false }
        stmt.bindText(1, name)
        return (try? stmt.step(db: handle)) == true
    }

    /// Remove an attachment file if no item references it. Path-validated: only a plain file
    /// name inside `attachments/`, existing and not a symlink, is ever removed. User source
    /// files referenced by `files_json` are never touched.
    @discardableResult
    func removeAttachmentFileIfUnreferenced(named name: String) -> Bool {
        if isAttachmentReferencedUnlocked(name) { return false }
        guard let url = attachmentURLIfSafeName(name) else {
            NSLog("attachment delete rejected reason=invalid-name name=%@", name)
            return false
        }
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            NSLog("attachment delete rejected reason=not-regular-file name=%@", name)
            return false
        }
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            return false
        }
    }

    /// Resolve a plain attachment file name inside `attachments/`; nil for anything that could
    /// escape the directory (path separators, `..`, absolute paths).
    func attachmentURLIfSafeName(_ name: String) -> URL? {
        guard !name.isEmpty, name != ".", name != "..",
              !name.contains("/"), !name.contains("\\"), !name.contains("\0"), !name.contains("..") else { return nil }
        guard name == (name as NSString).lastPathComponent else { return nil }
        let dir = paths.attachmentsDirectory.standardizedFileURL
        let url = dir.appendingPathComponent(name).standardizedFileURL
        let prefix = dir.path.hasSuffix("/") ? dir.path : dir.path + "/"
        guard url.path.hasPrefix(prefix) else { return nil }
        return url
    }

    /// Commit a deletion after the undo window closes: removes the deferred attachment file.
    public func finalizeDelete(_ snapshot: DeletedItemSnapshot) throws {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        if let name = snapshot.item.attachmentFile, !name.isEmpty {
            _ = removeAttachmentFileIfUnreferenced(named: name)
        }
    }

    /// Restore a deleted item during the undo window, including its original position, pins and
    /// selection. Idempotent when the item already exists.
    @discardableResult
    public func undoDelete(_ snapshot: DeletedItemSnapshot) throws -> ClipItem {
        try undoDelete([snapshot]).first ?? snapshot.item
    }

    /// Restore items deleted together, in one transaction.
    @discardableResult
    public func undoDelete(_ snapshots: [DeletedItemSnapshot]) throws -> [ClipItem] {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try transactionUnlocked {
            var ids: [String] = []
            var pins: [(itemID: String, placement: PinnedBoardPlacement)] = []
            for snapshot in snapshots {
                var id = snapshot.item.id
                if try !itemExistsUnlocked(id: id) {
                    // If identical content was re-copied after deletion, merge pins into that newer card
                    // instead of violating the content_hash UNIQUE constraint.
                    if let newer = try itemByHashUnlocked(snapshot.item.contentHash) {
                        id = newer.id
                    } else {
                        try insertItemRowUnlocked(snapshot.item)
                        if !snapshot.item.imageText.isEmpty { try setImageTextUnlocked(snapshot.item.imageText, forItem: id) }
                    }
                    pins += snapshot.pinnedBoards.map { (id, $0) }
                }
                if snapshot.wasSelected { try setSelectedItemUnlocked(id) }
                ids.append(id)
            }
            // Last position first: making room for a card then never moves the ones that belong before it.
            for pin in pins.sorted(by: { $0.placement.position > $1.placement.position }) {
                try restorePinPlacementUnlocked(itemID: pin.itemID, placement: pin.placement)
            }
            return try ids.compactMap { try itemUnlocked(id: $0) }
        }
    }

    func restorePinPlacementUnlocked(itemID: String, placement: PinnedBoardPlacement) throws {
        guard let board = try boardUnlocked(id: placement.boardID), board.isCustom else { return }
        let handle = try ensureOpenUnlocked()
        let existsStmt = try SQLiteStatement(db: handle, sql: "SELECT 1 FROM board_items WHERE board_id = ? AND item_id = ? LIMIT 1")
        existsStmt.bindText(1, placement.boardID)
        existsStmt.bindText(2, itemID)
        if try existsStmt.step(db: handle) { return }
        let shift = try SQLiteStatement(db: handle, sql: "UPDATE board_items SET position = position + 1 WHERE board_id = ? AND position >= ?")
        shift.bindText(1, placement.boardID)
        shift.bindInt(2, placement.position)
        _ = try shift.step(db: handle)
        let pin = try SQLiteStatement(db: handle, sql: "INSERT OR IGNORE INTO pins(item_id, board_id, pinned_at) VALUES(?, ?, ?)")
        pin.bindText(1, itemID)
        pin.bindText(2, placement.boardID)
        pin.bindDouble(3, placement.pinnedAt.timeIntervalSince1970)
        _ = try pin.step(db: handle)
        let member = try SQLiteStatement(db: handle, sql: "INSERT OR REPLACE INTO board_items(board_id, item_id, position) VALUES(?, ?, ?)")
        member.bindText(1, placement.boardID)
        member.bindText(2, itemID)
        member.bindInt(3, placement.position)
        _ = try member.step(db: handle)
    }

    /// Delete all unpinned items, preserving pinned items and pinboards.
    /// Removes their attachment files, clears `selectedItemID` if it pointed at a deleted item,
    /// then reclaims SQLite space (incremental_vacuum + WAL truncate + orphan purge) and
    /// reports the measured usage after.
    public func clearHistory() throws -> ClearHistoryResult {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        let pinned = try pinnedItemCountUnlocked()
        let victims = try unpinnedOldestUnlocked(limit: Int.max)
        guard !victims.isEmpty else {
            let usage = try? measureDiskUsageUnlocked().totalBytes
            return ClearHistoryResult(deletedCount: 0, deletedIDs: [], keptPinnedCount: pinned, usageAfter: usage)
        }
        let deletedIDs = victims.map(\.id)
        let attachments: [String] = try transactionUnlocked {
            let names = try deleteRowsUnlocked(itemIDs: deletedIDs)
            try clearSelectionIfDeletedUnlocked(Set(deletedIDs))
            return names
        }
        for name in attachments {
            _ = removeAttachmentFileIfUnreferenced(named: name)
        }
        reclaimSpaceUnlocked()
        let usageAfter = try? measureDiskUsageUnlocked().totalBytes
        return ClearHistoryResult(deletedCount: deletedIDs.count, deletedIDs: deletedIDs, keptPinnedCount: pinned, usageAfter: usageAfter)
    }

    func clearSelectionIfDeletedUnlocked(_ deletedIDs: Set<String>) throws {
        var prefs = try loadPreferencesUnlocked()
        if let selected = prefs.selectedItemID, deletedIDs.contains(selected) {
            prefs.selectedItemID = nil
            try savePreferencesUnlocked(prefs)
        }
    }

    /// Compute what `clearHistory()` would delete, for the confirmation dialog.
    public func planClearHistory() throws -> ClearHistoryPlan {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        let total = try itemCountUnlocked()
        let pinned = try pinnedItemCountUnlocked()
        let victims = try unpinnedOldestUnlocked(limit: Int.max).sorted { $0.createdAt > $1.createdAt }
        return ClearHistoryPlan(itemsToDelete: victims, keptPinnedCount: pinned, totalCount: total)
    }
}
