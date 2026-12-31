import Foundation
import SQLite3

extension SQLiteStore {
    // MARK: Boards

    public func boards() throws -> [Board] {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try boardsUnlocked()
    }

    private func boardsUnlocked() throws -> [Board] {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT id, name, color_hex, is_system, sort_order FROM boards ORDER BY is_system DESC, sort_order ASC, rowid ASC")
        var raw: [(Board, Bool)] = []
        while try stmt.step(db: handle) {
            let board = boardFromRow(stmt, itemIds: [])
            raw.append((board, board.isSystem))
        }
        var result: [Board] = []
        for (board, _) in raw {
            var copy = board
            copy.itemIds = try boardItemIDsUnlocked(boardID: board.id, isSystem: board.isSystem)
            result.append(copy)
        }
        return result
    }

    private func boardItemIDsUnlocked(boardID: String, isSystem: Bool) throws -> [String] {
        let handle = try ensureOpenUnlocked()
        if isSystem {
            let stmt = try SQLiteStatement(db: handle, sql: "SELECT id FROM items ORDER BY created_at DESC, rowid DESC")
            var ids: [String] = []
            while try stmt.step(db: handle) { ids.append(stmt.columnText(0)) }
            return ids
        }
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT bi.item_id FROM board_items bi JOIN items i ON i.id = bi.item_id WHERE bi.board_id = ? ORDER BY bi.position ASC, bi.rowid ASC")
        stmt.bindText(1, boardID)
        var ids: [String] = []
        while try stmt.step(db: handle) { ids.append(stmt.columnText(0)) }
        return ids
    }

    public func board(id: String) throws -> Board? {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try boardUnlocked(id: id)
    }

    func boardUnlocked(id: String) throws -> Board? {
        guard try boardRowExistsUnlocked(id) else { return nil }
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT id, name, color_hex, is_system, sort_order FROM boards WHERE id = ?")
        stmt.bindText(1, id)
        guard try stmt.step(db: handle) else { return nil }
        let board = boardFromRow(stmt, itemIds: [])
        var copy = board
        copy.itemIds = try boardItemIDsUnlocked(boardID: id, isSystem: board.isSystem)
        return copy
    }

    private func boardRowExistsUnlocked(_ id: String) throws -> Bool {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT 1 FROM boards WHERE id = ? LIMIT 1")
        stmt.bindText(1, id)
        return try stmt.step(db: handle)
    }

    private func boardNamesUnlocked(excludingID: String? = nil) throws -> [String] {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT name FROM boards")
        var names: [String] = []
        while try stmt.step(db: handle) { names.append(stmt.columnText(0)) }
        if let excludingID, let board = try boardUnlocked(id: excludingID) {
            if let index = names.firstIndex(of: board.name) { names.remove(at: index) }
        }
        return names
    }

    private func nextBoardSortOrderUnlocked() throws -> Int {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT COALESCE(MAX(sort_order), 0) FROM boards WHERE is_system = 0")
        guard try stmt.step(db: handle) else { return 1 }
        return stmt.columnInt(0) + 1
    }

    /// Create a custom pinboard with validation: name normalized/1–16 chars/unique (case-insensitive).
    public func createBoard(name: String, colorHex: String = BoardColors.defaultCustomColorHex) throws -> Board {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try transactionUnlocked {
            let existing = try boardNamesUnlocked()
            let normalizedName: String
            switch BoardNameRules.validate(name, existingNames: existing) {
            case .success(let value): normalizedName = value
            case .failure(let error): throw StoreError.invalidBoardName(error)
            }
            guard let hex = BoardColors.normalizedHex(colorHex) else {
                throw StoreError.invalidColorHex(colorHex)
            }
            let id = UUID().uuidString
            let sortOrder = try nextBoardSortOrderUnlocked()
            let handle = try ensureOpenUnlocked()
            let stmt = try SQLiteStatement(db: handle, sql: "INSERT INTO boards(id, name, color_hex, is_system, sort_order) VALUES(?, ?, ?, 0, ?)")
            stmt.bindText(1, id)
            stmt.bindText(2, normalizedName)
            stmt.bindText(3, hex)
            stmt.bindInt(4, sortOrder)
            _ = try stmt.step(db: handle)
            return Board(id: id, name: normalizedName, colorHex: hex, isSystem: false, sortOrder: sortOrder, itemIds: [])
        }
    }

    /// Rename and/or recolour a custom pinboard. System board is read-only.
    @discardableResult
    public func updateBoard(id: String, name: String? = nil, colorHex: String? = nil) throws -> Board {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try transactionUnlocked {
            guard let board = try boardUnlocked(id: id) else { throw StoreError.boardNotFound(id) }
            guard board.isCustom else { throw StoreError.systemBoardReadOnly }
            var newName = board.name
            if let name {
                let existing = try boardNamesUnlocked(excludingID: id)
                switch BoardNameRules.validate(name, existingNames: existing) {
                case .success(let value): newName = value
                case .failure(let error): throw StoreError.invalidBoardName(error)
                }
            }
            var newColor = board.colorHex
            if let colorHex {
                guard let hex = BoardColors.normalizedHex(colorHex) else { throw StoreError.invalidColorHex(colorHex) }
                newColor = hex
            }
            let handle = try ensureOpenUnlocked()
            let stmt = try SQLiteStatement(db: handle, sql: "UPDATE boards SET name = ?, color_hex = ? WHERE id = ?")
            stmt.bindText(1, newName)
            stmt.bindText(2, newColor)
            stmt.bindText(3, id)
            _ = try stmt.step(db: handle)
            return try boardUnlocked(id: id) ?? board
        }
    }

    /// Delete a custom pinboard; history items are kept, pins/board membership for that board are removed.
    @discardableResult
    public func deleteBoard(id: String) throws -> BoardDeletionResult {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try transactionUnlocked {
            guard let board = try boardUnlocked(id: id) else { throw StoreError.boardNotFound(id) }
            guard board.isCustom else { throw StoreError.systemBoardReadOnly }
            let handle = try ensureOpenUnlocked()
            let countStmt = try SQLiteStatement(db: handle, sql: "SELECT COUNT(*) FROM pins WHERE board_id = ?")
            countStmt.bindText(1, id)
            let pinCount = try countStmt.step(db: handle) ? countStmt.columnInt(0) : 0
            let stmt = try SQLiteStatement(db: handle, sql: "DELETE FROM boards WHERE id = ?")
            stmt.bindText(1, id)
            _ = try stmt.step(db: handle)
            var prefs = try loadPreferencesUnlocked()
            if prefs.lastBoardID == id {
                prefs.lastBoardID = Board.systemID
                try savePreferencesUnlocked(prefs)
            }
            return BoardDeletionResult(board: board, pinCount: pinCount, boardName: board.name)
        }
    }

    // MARK: Pins & custom board items

    /// Pin an item to a custom pinboard. Idempotent; rejects the system board.
    @discardableResult
    public func pin(itemID: String, toBoard boardID: String) throws -> ClipItem {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try transactionUnlocked {
            guard let item = try itemUnlocked(id: itemID) else { throw StoreError.itemNotFound(itemID) }
            guard let board = try boardUnlocked(id: boardID) else { throw StoreError.boardNotFound(boardID) }
            guard board.isCustom else { throw StoreError.systemBoardReadOnly }
            let handle = try ensureOpenUnlocked()
            let existsStmt = try SQLiteStatement(db: handle, sql: "SELECT 1 FROM board_items WHERE board_id = ? AND item_id = ? LIMIT 1")
            existsStmt.bindText(1, boardID)
            existsStmt.bindText(2, itemID)
            let alreadyMember = try existsStmt.step(db: handle)
            if !alreadyMember {
                let posStmt = try SQLiteStatement(db: handle, sql: "SELECT COALESCE(MAX(position), -1) + 1 FROM board_items WHERE board_id = ?")
                posStmt.bindText(1, boardID)
                let nextPosition = try posStmt.step(db: handle) ? posStmt.columnInt(0) : 0
                let member = try SQLiteStatement(db: handle, sql: "INSERT INTO board_items(board_id, item_id, position) VALUES(?, ?, ?)")
                member.bindText(1, boardID)
                member.bindText(2, itemID)
                member.bindInt(3, nextPosition)
                _ = try member.step(db: handle)
            }
            let pinStmt = try SQLiteStatement(db: handle, sql: "INSERT OR IGNORE INTO pins(item_id, board_id, pinned_at) VALUES(?, ?, ?)")
            pinStmt.bindText(1, itemID)
            pinStmt.bindText(2, boardID)
            pinStmt.bindDouble(3, Date().timeIntervalSince1970)
            _ = try pinStmt.step(db: handle)
            return try itemUnlocked(id: itemID) ?? item
        }
    }

    /// Remove a pin from one custom board; the item stays in history and other boards.
    @discardableResult
    public func unpin(itemID: String, fromBoard boardID: String) throws -> ClipItem {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try transactionUnlocked {
            guard let item = try itemUnlocked(id: itemID) else { throw StoreError.itemNotFound(itemID) }
            guard let board = try boardUnlocked(id: boardID) else { throw StoreError.boardNotFound(boardID) }
            guard board.isCustom else { throw StoreError.systemBoardReadOnly }
            let handle = try ensureOpenUnlocked()
            for sql in ["DELETE FROM pins WHERE item_id = ? AND board_id = ?", "DELETE FROM board_items WHERE item_id = ? AND board_id = ?"] {
                let stmt = try SQLiteStatement(db: handle, sql: sql)
                stmt.bindText(1, itemID)
                stmt.bindText(2, boardID)
                _ = try stmt.step(db: handle)
            }
            return try itemUnlocked(id: itemID) ?? item
        }
    }

    /// 取消钉起: remove the item from all pinboards.
    @discardableResult
    public func unpinAll(itemID: String) throws -> ClipItem {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try transactionUnlocked {
            guard let item = try itemUnlocked(id: itemID) else { throw StoreError.itemNotFound(itemID) }
            let handle = try ensureOpenUnlocked()
            for sql in ["DELETE FROM pins WHERE item_id = ?", "DELETE FROM board_items WHERE item_id = ?"] {
                let stmt = try SQLiteStatement(db: handle, sql: sql)
                stmt.bindText(1, itemID)
                _ = try stmt.step(db: handle)
            }
            return try itemUnlocked(id: itemID) ?? item
        }
    }

    /// Delete inside a custom board = remove from that board only; history item and pins
    /// on other boards remain. Returns an undo snapshot, or nil when not a member of the board.
    public func removeItemFromBoard(itemID: String, boardID: String, now: Date = Date()) throws -> RemovedFromBoardSnapshot? {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try transactionUnlocked {
            guard try itemExistsUnlocked(id: itemID) else { throw StoreError.itemNotFound(itemID) }
            guard let board = try boardUnlocked(id: boardID) else { throw StoreError.boardNotFound(boardID) }
            guard board.isCustom else { throw StoreError.systemBoardReadOnly }
            let handle = try ensureOpenUnlocked()
            let member = try SQLiteStatement(db: handle, sql: "SELECT position FROM board_items WHERE board_id = ? AND item_id = ? LIMIT 1")
            member.bindText(1, boardID)
            member.bindText(2, itemID)
            guard try member.step(db: handle) else { return nil }
            let position = member.columnInt(0)
            let prefs = try loadPreferencesUnlocked()
            let wasSelected = prefs.selectedItemID == itemID
            for sql in ["DELETE FROM pins WHERE item_id = ? AND board_id = ?", "DELETE FROM board_items WHERE item_id = ? AND board_id = ?"] {
                let stmt = try SQLiteStatement(db: handle, sql: sql)
                stmt.bindText(1, itemID)
                stmt.bindText(2, boardID)
                _ = try stmt.step(db: handle)
            }
            return RemovedFromBoardSnapshot(itemID: itemID, boardID: boardID, position: position, wasSelected: wasSelected, removedAt: now)
        }
    }

    /// Undo of "remove from custom board": restore pin + original position and selection.
    @discardableResult
    public func undoRemoveFromBoard(_ snapshot: RemovedFromBoardSnapshot) throws -> ClipItem {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try transactionUnlocked {
            guard let item = try itemUnlocked(id: snapshot.itemID) else { throw StoreError.itemNotFound(snapshot.itemID) }
            guard let board = try boardUnlocked(id: snapshot.boardID) else { throw StoreError.boardNotFound(snapshot.boardID) }
            guard board.isCustom else { throw StoreError.systemBoardReadOnly }
            let handle = try ensureOpenUnlocked()
            let existsStmt = try SQLiteStatement(db: handle, sql: "SELECT position FROM board_items WHERE board_id = ? AND item_id = ? LIMIT 1")
            existsStmt.bindText(1, snapshot.boardID)
            existsStmt.bindText(2, snapshot.itemID)
            if try existsStmt.step(db: handle) {
                if snapshot.wasSelected { try setSelectedItemUnlocked(snapshot.itemID) }
                return try itemUnlocked(id: snapshot.itemID) ?? item
            }
            let countStmt = try SQLiteStatement(db: handle, sql: "SELECT COUNT(*) FROM board_items WHERE board_id = ?")
            countStmt.bindText(1, snapshot.boardID)
            let count = try countStmt.step(db: handle) ? countStmt.columnInt(0) : 0
            let position = min(max(0, snapshot.position), count)
            let shift = try SQLiteStatement(db: handle, sql: "UPDATE board_items SET position = position + 1 WHERE board_id = ? AND position >= ?")
            shift.bindText(1, snapshot.boardID)
            shift.bindInt(2, position)
            _ = try shift.step(db: handle)
            let pinStmt = try SQLiteStatement(db: handle, sql: "INSERT OR IGNORE INTO pins(item_id, board_id, pinned_at) VALUES(?, ?, ?)")
            pinStmt.bindText(1, snapshot.itemID)
            pinStmt.bindText(2, snapshot.boardID)
            pinStmt.bindDouble(3, snapshot.removedAt.timeIntervalSince1970)
            _ = try pinStmt.step(db: handle)
            let member = try SQLiteStatement(db: handle, sql: "INSERT OR REPLACE INTO board_items(board_id, item_id, position) VALUES(?, ?, ?)")
            member.bindText(1, snapshot.boardID)
            member.bindText(2, snapshot.itemID)
            member.bindInt(3, position)
            _ = try member.step(db: handle)
            if snapshot.wasSelected { try setSelectedItemUnlocked(snapshot.itemID) }
            return try itemUnlocked(id: snapshot.itemID) ?? item
        }
    }

    /// Persist drag ordering inside a custom pinboard. The system board cannot be reordered.
    @discardableResult
    public func reorderItems(inBoard boardID: String, orderedItemIDs: [String]) throws -> [ClipItem] {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try transactionUnlocked {
            guard let board = try boardUnlocked(id: boardID) else { throw StoreError.boardNotFound(boardID) }
            guard board.isCustom else { throw StoreError.systemBoardReadOnly }
            let handle = try ensureOpenUnlocked()
            let fetch = try SQLiteStatement(db: handle, sql: "SELECT item_id FROM board_items WHERE board_id = ?")
            fetch.bindText(1, boardID)
            var current: [String] = []
            while try fetch.step(db: handle) { current.append(fetch.columnText(0)) }
            guard orderedItemIDs.count == current.count, Set(orderedItemIDs) == Set(current) else {
                throw StoreError.invalidOrder(L("卡片列表与该 Pinboard 当前内容不一致", "Card list differs from the current pinboard"))
            }
            for (index, itemID) in orderedItemIDs.enumerated() {
                let stmt = try SQLiteStatement(db: handle, sql: "UPDATE board_items SET position = ? WHERE board_id = ? AND item_id = ?")
                stmt.bindInt(1, index)
                stmt.bindText(2, boardID)
                stmt.bindText(3, itemID)
                _ = try stmt.step(db: handle)
            }
            return try itemsInBoardUnlocked(boardID: boardID)
        }
    }
}
