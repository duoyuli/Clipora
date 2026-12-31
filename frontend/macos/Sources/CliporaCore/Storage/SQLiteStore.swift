//
//  SQLiteStore.swift
//  CliporaCore
//
//  SQLite persistence for Clipora (system libsqlite3, no third-party dependencies).
//
//  Schema (schema_version = 1):
//    schema_version(version)
//    items(id PK, kind, title, plain_text, preview_text, source_name, source_bundle_id,
//          created_at REAL, content_hash UNIQUE, byte_size, url, files_json,
//          image_width, image_height, character_count, attachment_file, attachment_type, truncated)
//    boards(id PK, name, color_hex, is_system, sort_order)          -- system board id "history"
//    board_items(board_id FK, item_id FK, position, PK(board_id,item_id))
//    pins(item_id FK, board_id FK, pinned_at, PK(item_id,board_id))
//    prefs(key PK, value)                                           -- "preferences" -> Preferences JSON
//    image_text(item_id PK FK, text)                                -- see SQLiteStore+ImageText
//
//  Rules:
//  - WAL journal + foreign keys; every mutation runs in a transaction.
//  - Content hash is UNIQUE. Re-copying identical content updates created_at/source,
//    preserves pins and pinboard membership, and moves the card to the top of "剪贴板历史".
//  - Retention rules: items older than `retentionDays` days (strictly
//    greater, unpinned) expire; when the measured local history disk usage (sqlite + wal + shm +
//    attachments) exceeds `diskQuotaMB`, the oldest unpinned items are deleted until it fits.
//    Pinned items count toward usage but are never deleted. Feasibility is checked before any
//    space deletion so protected items / oversized single cards never cause useless clearing.
//  - Pinned items live in custom boards (`pins` + `board_items`); deleting a board cascades
//    pins/board_items but never deletes history items.
//  - Single-item deletion keeps the attachment file until `finalizeDelete(_:)` (undo window,
//    in-memory only, committed on timeout/quit); eviction/clear/board delete behavior is
//    immediate. Orphan attachments are purged when the store opens.
//  - Corrupt / incompatible DB files are moved to `<dataDir>/backups/corrupt-<timestamp>/`
//    and a fresh empty DB is created.
//

import Foundation
import Darwin
import SQLite3

public final class SQLiteStore {
    public static let currentSchemaVersion = 1

    public static let itemColumns = "id, kind, title, plain_text, preview_text, source_name, source_bundle_id, created_at, content_hash, byte_size, url, files_json, image_width, image_height, character_count, attachment_file, attachment_type, truncated"

    public let paths: AppPaths
    /// Non-nil when the store recovered from a corrupt / incompatible database on open.
    public private(set) var recovery: CorruptRecoveryInfo?
    /// Attachment files removed by the orphan purge that runs when the store opens.
    public private(set) var orphanCleanup: [String] = []

    var db: OpaquePointer?
    let lock = NSRecursiveLock()
    /// Cached lower bound of an empty-schema database + minimal WAL/SHM bytes.
    var baseOverheadCache: Int64?

    // MARK: Lifecycle

    public init(paths: AppPaths) throws {
        self.paths = paths
        try paths.ensureDirectories()
        try Self.renameOldDatabase(paths)
        do {
            try openAndPrepareUnlocked()
        } catch let firstError {
            let info = try backupCorruptDatabaseUnlocked(reason: "\(firstError)")
            self.recovery = info
            do {
                try openAndPrepareUnlocked()
            } catch {
                closeUnlocked()
                throw error
            }
        }
        self.orphanCleanup = (try? purgeOrphanAttachments()) ?? []
    }

    /// Versions up to 2026.12.31.8 named the database `paste.sqlite`. Rename it once so the history stays.
    /// The main file goes last: an interrupted rename is finished at the next launch. A failure is thrown,
    /// because opening a new, empty database would hide the history for good.
    private static func renameOldDatabase(_ paths: AppPaths) throws {
        let files = FileManager.default
        let old = paths.dataDir.appendingPathComponent("paste.sqlite").path
        let new = paths.databaseURL.path
        guard files.fileExists(atPath: old), !files.fileExists(atPath: new) else { return }
        for suffix in ["-wal", "-shm", ""] where files.fileExists(atPath: old + suffix) {
            try files.moveItem(atPath: old + suffix, toPath: new + suffix)
        }
    }

    deinit {
        closeUnlocked()
    }

    /// Close the SQLite connection. Idempotent; further operations throw `StoreError.databaseClosed`.
    public func close() {
        lock.lock()
        defer { lock.unlock() }
        closeUnlocked()
    }

    private func closeUnlocked() {
        if let db {
            sqlite3_close_v2(db)
            self.db = nil
        }
    }

    func ensureOpenUnlocked() throws -> OpaquePointer {
        guard let db else { throw StoreError.databaseClosed }
        return db
    }

    private func openAndPrepareUnlocked() throws {
        closeUnlocked()
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(paths.databaseURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? L("未知错误", "Unknown error")
            if let handle { sqlite3_close_v2(handle) }
            throw StoreError.database(L("打开数据库失败(\(rc)): \(message)", "Could not open database (\(rc)): \(message)"))
        }
        db = opened
        sqlite3_busy_timeout(opened, 5000)
        do {
            try execUnlocked("PRAGMA foreign_keys = ON;")
            // Only a new, still empty database takes this, so it comes before WAL writes the first page.
            try execUnlocked("PRAGMA auto_vacuum = INCREMENTAL;")
            try execUnlocked("PRAGMA journal_mode = WAL;")
            try execUnlocked("PRAGMA synchronous = NORMAL;")
            try verifyQuickCheckUnlocked()
            try prepareSchemaUnlocked()
        } catch {
            closeUnlocked()
            throw error
        }
    }

    private func backupCorruptDatabaseUnlocked(reason: String) throws -> CorruptRecoveryInfo {
        closeUnlocked()
        let fm = FileManager.default
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        var dir = paths.backupsDirectory.appendingPathComponent("corrupt-\(formatter.string(from: Date()))", isDirectory: true)
        if fm.fileExists(atPath: dir.path) {
            dir = dir.appendingPathComponent("retry-\(UUID().uuidString.prefix(6))", isDirectory: true)
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var moved: [String] = []
        for suffix in ["", "-wal", "-shm"] {
            let source = URL(fileURLWithPath: paths.databaseURL.path + suffix)
            if fm.fileExists(atPath: source.path) {
                let destination = dir.appendingPathComponent(source.lastPathComponent)
                try fm.moveItem(at: source, to: destination)
                moved.append(source.lastPathComponent)
            }
        }
        return CorruptRecoveryInfo(reason: reason, backupDirectory: dir, movedFiles: moved)
    }

    // MARK: SQL helpers

    func execUnlocked(_ sql: String) throws {
        let handle = try ensureOpenUnlocked()
        var errorPointer: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errorPointer)
        if rc != SQLITE_OK {
            let message = errorPointer.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
            if let errorPointer { sqlite3_free(errorPointer) }
            throw StoreError.database(L("SQL 执行失败(\(rc)): \(message)", "SQL failed (\(rc)): \(message)"))
        }
    }

    func transactionUnlocked<T>(_ body: () throws -> T) throws -> T {
        try execUnlocked("BEGIN IMMEDIATE TRANSACTION;")
        do {
            let result = try body()
            try execUnlocked("COMMIT;")
            return result
        } catch {
            try? execUnlocked("ROLLBACK;")
            throw error
        }
    }

    private func verifyQuickCheckUnlocked() throws {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "PRAGMA quick_check;")
        if try stmt.step(db: handle) {
            let result = stmt.columnText(0)
            if result.lowercased() != "ok" {
                throw StoreError.corruptDatabase("quick_check: \(result)")
            }
        }
    }

    private func tableNamesUnlocked() throws -> [String] {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
        var names: [String] = []
        while try stmt.step(db: handle) { names.append(stmt.columnText(0)) }
        return names
    }

    private func prepareSchemaUnlocked() throws {
        let tables = try tableNamesUnlocked()
        if tables.isEmpty {
            try transactionUnlocked {
                try execUnlocked(Self.schemaSQL)
                try execUnlocked("INSERT INTO schema_version(version) VALUES(\(Self.currentSchemaVersion));")
            }
            try execUnlocked(Self.imageTextSQL)
            try ensureSystemBoardUnlocked()
            return
        }
        guard tables.contains("schema_version") else {
            throw StoreError.corruptDatabase(L("缺少 schema_version 表", "Missing schema_version table"))
        }
        let version = try schemaVersionUnlocked()
        if version > Self.currentSchemaVersion {
            throw StoreError.unsupportedSchema(version)
        }
        if version < 1 {
            throw StoreError.corruptDatabase(L("schema_version 无效（\(version)）", "Invalid schema version (\(version))"))
        }
        try execUnlocked(Self.imageTextSQL)
        try ensureSystemBoardUnlocked()
    }

    private func ensureSystemBoardUnlocked() throws {
        try execUnlocked("INSERT OR IGNORE INTO boards(id, name, color_hex, is_system, sort_order) VALUES('\(Board.systemID)', '\(Board.systemName)', '\(Board.systemColorHex)', 1, 0);")
    }

    private func schemaVersionUnlocked() throws -> Int {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT version FROM schema_version ORDER BY rowid DESC LIMIT 1")
        if try stmt.step(db: handle) { return stmt.columnInt(0) }
        return 0
    }

    private static let schemaSQL = """
    CREATE TABLE schema_version (
        version INTEGER NOT NULL
    );
    CREATE TABLE items (
        id TEXT PRIMARY KEY NOT NULL,
        kind TEXT NOT NULL,
        title TEXT NOT NULL,
        plain_text TEXT NOT NULL,
        preview_text TEXT NOT NULL,
        source_name TEXT NOT NULL,
        source_bundle_id TEXT,
        created_at REAL NOT NULL,
        content_hash TEXT NOT NULL UNIQUE,
        byte_size INTEGER NOT NULL DEFAULT 0,
        url TEXT,
        files_json TEXT,
        image_width INTEGER,
        image_height INTEGER,
        character_count INTEGER NOT NULL DEFAULT 0,
        attachment_file TEXT,
        attachment_type TEXT,
        truncated INTEGER NOT NULL DEFAULT 0
    );
    CREATE INDEX idx_items_created_at ON items(created_at DESC);
    CREATE TABLE boards (
        id TEXT PRIMARY KEY NOT NULL,
        name TEXT NOT NULL,
        color_hex TEXT NOT NULL,
        is_system INTEGER NOT NULL DEFAULT 0,
        sort_order INTEGER NOT NULL DEFAULT 0
    );
    CREATE TABLE board_items (
        board_id TEXT NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
        item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        PRIMARY KEY (board_id, item_id)
    );
    CREATE INDEX idx_board_items_board_pos ON board_items(board_id, position);
    CREATE TABLE pins (
        item_id TEXT NOT NULL REFERENCES items(id) ON DELETE CASCADE,
        board_id TEXT NOT NULL REFERENCES boards(id) ON DELETE CASCADE,
        pinned_at REAL NOT NULL,
        PRIMARY KEY (item_id, board_id)
    );
    CREATE INDEX idx_pins_item ON pins(item_id);
    CREATE INDEX idx_pins_board ON pins(board_id);
    CREATE TABLE prefs (
        key TEXT PRIMARY KEY NOT NULL,
        value TEXT NOT NULL
    );
    """

    public var schemaVersion: Int {
        lock.lock()
        defer { lock.unlock() }
        guard db != nil else { return 0 }
        return (try? schemaVersionUnlocked()) ?? 0
    }

    // MARK: Row mapping

    func itemFromRow(_ stmt: SQLiteStatement, pinsMap: [String: [String]], imageTexts: [String: String] = [:]) -> ClipItem {
        let id = stmt.columnText(0)
        let kind = ClipKind(rawValue: stmt.columnText(1)) ?? .text
        let files: [CapturedFile]
        if let json = stmt.columnOptionalText(11), let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([CapturedFile].self, from: data) {
            files = decoded
        } else {
            files = []
        }
        var imageSize: PixelSize?
        if !stmt.columnIsNull(12), !stmt.columnIsNull(13) {
            imageSize = PixelSize(width: stmt.columnInt(12), height: stmt.columnInt(13))
        }
        let pinnedBoards = pinsMap[id] ?? []
        return ClipItem(
            id: id,
            kind: kind,
            title: stmt.columnText(2),
            plainText: stmt.columnText(3),
            previewText: stmt.columnText(4),
            sourceName: stmt.columnText(5),
            sourceBundleID: stmt.columnOptionalText(6),
            createdAt: Date(timeIntervalSince1970: stmt.columnDouble(7)),
            contentHash: stmt.columnText(8),
            byteSize: stmt.columnInt(9),
            url: stmt.columnOptionalText(10),
            files: files,
            imageSize: imageSize,
            imageText: imageTexts[id] ?? "",
            characterCount: stmt.columnInt(14),
            attachmentFile: stmt.columnOptionalText(15),
            attachmentType: stmt.columnOptionalText(16),
            truncated: stmt.columnInt(17) != 0,
            isPinned: !pinnedBoards.isEmpty,
            pinnedBoardIDs: pinnedBoards
        )
    }

    func boardFromRow(_ stmt: SQLiteStatement, itemIds: [String]) -> Board {
        Board(
            id: stmt.columnText(0),
            name: stmt.columnInt(3) != 0 ? Board.systemName : stmt.columnText(1),
            colorHex: stmt.columnText(2),
            isSystem: stmt.columnInt(3) != 0,
            sortOrder: stmt.columnInt(4),
            itemIds: itemIds
        )
    }

    func pinnedMapUnlocked() throws -> [String: [String]] {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT p.item_id, p.board_id FROM pins p JOIN boards b ON b.id = p.board_id ORDER BY b.sort_order ASC, p.pinned_at ASC, b.id ASC")
        var map: [String: [String]] = [:]
        while try stmt.step(db: handle) {
            map[stmt.columnText(0), default: []].append(stmt.columnText(1))
        }
        return map
    }

    func pinnedBoardIDsUnlocked(itemID: String) throws -> [String] {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT p.board_id FROM pins p JOIN boards b ON b.id = p.board_id WHERE p.item_id = ? ORDER BY b.sort_order ASC, p.pinned_at ASC, b.id ASC")
        stmt.bindText(1, itemID)
        var ids: [String] = []
        while try stmt.step(db: handle) { ids.append(stmt.columnText(0)) }
        return ids
    }
}
