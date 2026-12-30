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
//
//  Rules:
//  - WAL journal + foreign keys; every mutation runs in a transaction.
//  - Content hash is UNIQUE (E-6). Re-copying identical content updates created_at/source,
//    preserves pins and pinboard membership, and moves the card to the top of "剪贴板历史".
//  - Retention rules: items older than `retentionDays` days (strictly
//    greater, unpinned) expire; when the measured local history disk usage (sqlite + wal + shm +
//    attachments) exceeds `diskQuotaMB`, the oldest unpinned items are deleted until it fits.
//    Pinned items count toward usage but are never deleted. Feasibility is checked before any
//    space deletion so protected items / oversized single cards never cause useless clearing.
//  - Pinned items live in custom boards (`pins` + `board_items`); deleting a board cascades
//    pins/board_items but never deletes history items.
//  - Single-item deletion keeps the attachment file until `finalizeDelete(_:)` (undo window,
//    UD-7: in-memory only, committed on timeout/quit); eviction/clear/board delete behavior is
//    immediate. Orphan attachments are purged when the store opens.
//  - Corrupt / incompatible DB files are moved to `<dataDir>/backups/corrupt-<timestamp>/`
//    and a fresh empty DB is created (E-15).
//

import Foundation
import Darwin
import SQLite3

private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

// MARK: - Errors & snapshots

public enum StoreError: Error, Equatable, LocalizedError {
    case databaseClosed
    case database(String)
    case corruptDatabase(String)
    case unsupportedSchema(Int)
    case itemNotFound(String)
    case boardNotFound(String)
    case systemBoardReadOnly
    case invalidBoardName(BoardNameError)
    case invalidColorHex(String)
    case invalidRetentionDays(Int)
    case invalidDiskQuotaMB(Int)
    case invalidOrder(String)
    case attachmentWriteFailed(String)

    public var errorDescription: String? { message }

    public var message: String {
        switch self {
        case .databaseClosed:
            return L("数据库已关闭。", "Database closed.")
        case .database(let detail):
            return L("数据库错误：\(detail)", "Database error: \(detail)")
        case .corruptDatabase(let detail):
            return L("数据库文件损坏：\(detail)", "Database corrupted: \(detail)")
        case .unsupportedSchema(let version):
            return L("数据库版本 \(version) 高于当前支持的版本。", "Database version \(version) is newer than supported.")
        case .itemNotFound(let id):
            return L("找不到剪贴卡片（\(id)）。", "Card not found (\(id)).")
        case .boardNotFound(let id):
            return L("找不到记事板（\(id)）。", "Pinboard not found (\(id)).")
        case .systemBoardReadOnly:
            return L("系统「剪贴板历史」不能重命名、改色、删除或拖动排序。", "Clipboard History cannot be renamed, recolored, deleted or reordered.")
        case .invalidBoardName(let error):
            return error.message
        case .invalidColorHex(let hex):
            return L("颜色值「\(hex)」无效，请选择 6 色之一。", "Invalid color \(hex). Choose one of the six colors.")
        case .invalidRetentionDays:
            return Preferences.retentionDaysValidationMessage
        case .invalidDiskQuotaMB:
            return Preferences.diskQuotaValidationMessage
        case .invalidOrder(let detail):
            return L("排序无效：\(detail)", "Invalid order: \(detail)")
        case .attachmentWriteFailed(let detail):
            return L("保存附件失败：\(detail)", "Could not save attachment. \(detail)")
        }
    }
}

public struct CorruptRecoveryInfo: Equatable, Sendable {
    public let reason: String
    public let backupDirectory: URL
    public let movedFiles: [String]
}

public struct PinnedBoardPlacement: Equatable, Sendable {
    public let boardID: String
    public let position: Int
    public let pinnedAt: Date

    public init(boardID: String, position: Int, pinnedAt: Date) {
        self.boardID = boardID
        self.position = position
        self.pinnedAt = pinnedAt
    }
}

/// Snapshot returned by `deleteItem(id:)` used for the short-lived undo (F-12 / AC-35 / AC-57).
public struct DeletedItemSnapshot: Equatable, Sendable {
    public let item: ClipItem
    public let originalIndex: Int
    public let pinnedBoards: [PinnedBoardPlacement]
    public let wasSelected: Bool
    public let deletedAt: Date
}

public struct RemovedFromBoardSnapshot: Equatable, Sendable {
    public let itemID: String
    public let boardID: String
    public let position: Int
    public let wasSelected: Bool
    public let removedAt: Date
}

public struct SaveResult: Equatable, Sendable {
    public let item: ClipItem
    public let didDeduplicate: Bool
    /// Retention check that ran after this save (trigger `.save`, `keepItemID` = saved item).
    public let cleanup: RetentionRunResult
}

// MARK: - Retention value types

/// Measured local history disk usage. All sizes are actual logical file
/// sizes (`lstat.st_size`), never metadata `byte_size` or disk blocks.
/// `totalBytes` = database + wal + shm + attachments (the value compared against the quota).
/// `backupsBytes` is reported for diagnostics only and is never counted against the quota.
public struct DiskUsage: Equatable, Sendable {
    public let databaseBytes: Int64
    public let walBytes: Int64
    public let shmBytes: Int64
    public let attachmentBytes: Int64
    public let backupsBytes: Int64

    public init(databaseBytes: Int64 = 0, walBytes: Int64 = 0, shmBytes: Int64 = 0,
                attachmentBytes: Int64 = 0, backupsBytes: Int64 = 0) {
        self.databaseBytes = databaseBytes
        self.walBytes = walBytes
        self.shmBytes = shmBytes
        self.attachmentBytes = attachmentBytes
        self.backupsBytes = backupsBytes
    }

    /// Counted local history usage: `paste.sqlite + -wal + -shm + attachments/`.
    public var totalBytes: Int64 { databaseBytes + walBytes + shmBytes + attachmentBytes }
}

/// What triggered a retention check; also the `trigger=` value in the NSLog line.
public enum RetentionTrigger: String, Equatable, Sendable {
    case save
    case periodic
    case startup
    case uiOpen
    case migration
    case settings
}

/// Why a check ended over quota without being able to converge.
public enum RetentionCause: String, Equatable, Sendable {
    /// Protected set (pinned + oversized single cards + save's keepItemID) already exceeds quota.
    case protectedExceedsQuota
    /// A single card alone exceeds the quota (kept, never auto-deleted).
    case itemExceedsQuota
    /// Candidates were exhausted and measured usage is still over quota (estimation fallback).
    case unableToFit
}

/// Outcome of one retention check, handed to the app layer for Toasts / selection cleanup.
public struct RetentionRunResult: Equatable, Sendable {
    public let trigger: RetentionTrigger
    public let retentionDays: Int
    public let quotaBytes: Int64
    /// Expired unpinned items removed by the time rule, ordered oldest first (`created_at`, `id`).
    public let deletedExpired: [ClipItem]
    /// Unpinned items removed by the space rule, in deletion order (oldest first).
    public let deletedForSpace: [ClipItem]
    /// Attachment file names actually removed from `attachments/`.
    public let deletedAttachments: [String]
    public let usageBefore: Int64
    public let usageAfter: Int64
    public let cause: RetentionCause?
    /// Σ (attachment actual bytes + rowEstimate) over the protected set (for the generic detail).
    public let protectedBytes: Int64
    /// `baseOverhead + protectedBytes` (the feasibility lower bound).
    public let protectedFloorBytes: Int64
    /// Σ own estimate over pinned + oversized items only (excludes the one-shot save
    /// `keepItemID`); used for the stable over-limit fingerprint.
    public let stableProtectedBytes: Int64
    /// Unpinned single cards whose own estimate exceeds the quota (kept; single-card detail).
    public let oversizedItemIDs: [String]
    public let oversizedItemBytes: Int64
    /// True when no cleanup ran because the rules are not active (pending confirmation / deferred).
    public let wasSkipped: Bool

    public var didDelete: Bool { !deletedExpired.isEmpty || !deletedForSpace.isEmpty }
    public var deletedCount: Int { deletedExpired.count + deletedForSpace.count }
    /// Actual bytes released, measured before/after (`usageBefore - usageAfter`, clamped ≥ 0).
    public var freedBytes: Int64 { max(0, usageBefore - usageAfter) }
    public var isOverQuota: Bool { !wasSkipped && usageAfter > quotaBytes }

    /// Stable fingerprint of the over-limit state (cause + quota + protected set) so the app
    /// layer can suppress repeated Toasts while the state is unchanged.
    public var overLimitKey: String? {
        guard let cause else { return nil }
        return "\(cause.rawValue)|\(quotaBytes)|\(stableProtectedBytes)|\(oversizedItemIDs.sorted().joined(separator: ","))"
    }
}

/// Preview of what changing the retention limits (or enabling legacy defaults) would delete.
/// Calculated without deleting anything.
public struct RetentionPlan: Equatable, Sendable {
    public let oldLimits: RetentionLimits
    public let newLimits: RetentionLimits
    public let usageNow: Int64
    public let totalCount: Int
    public let pinnedCount: Int
    /// Pinned items + oversized single cards (never auto-deleted).
    public let protectedCount: Int
    public let expiredItems: [ClipItem]
    public let overQuotaItems: [ClipItem]
    /// Ordered (oldest first): `expiredItems + overQuotaItems`, no duplicates.
    public let itemsToDelete: [ClipItem]
    /// Σ attachment actual bytes + Σ rowEstimate over `itemsToDelete` (an estimate; "预计释放").
    public let estimatedFreedBytes: Int64
    public let estimatedUsageAfter: Int64
    public let protectedExceedsQuota: Bool
    public let isLegacyMigration: Bool

    /// Any planned deletion requires explicit user confirmation.
    public var requiresConfirmation: Bool { !itemsToDelete.isEmpty }
    public var keptCount: Int { totalCount - itemsToDelete.count }
}

public enum RetentionChangeResult: Equatable, Sendable {
    case confirmationRequired(RetentionPlan)
    case applied(RetentionRunResult)
}

public typealias RetentionChangeOutcome = RetentionChangeResult

public enum LegacyRetentionOutcome: Equatable, Sendable {
    case notLegacy
    case migratedDirectly(RetentionPlan)
    case pendingConfirmation(RetentionPlan)
    case deferred(RetentionPlan)
}

public struct ClearHistoryPlan: Equatable, Sendable {
    public let itemsToDelete: [ClipItem]
    public let keptPinnedCount: Int
    public let totalCount: Int

    public var hasAnythingToClear: Bool { !itemsToDelete.isEmpty }

    public var confirmationMessage: String {
        if itemsToDelete.isEmpty {
            return keptPinnedCount > 0 ? L("没有未钉起的历史记录可清除，Pinboard 中的内容已保留。", "No unpinned items to clear. Pinned cards were kept.") : L("历史记录已经是空的。", "History is already empty.")
        }
        return L("将删除 \(itemsToDelete.count) 条未钉起的剪贴历史记录，已钉起的 \(keptPinnedCount) 条会保留。", "Delete \(itemsToDelete.count) unpinned items and keep \(keptPinnedCount) pinned items?")
    }
}

public struct ClearHistoryResult: Equatable, Sendable {
    public let deletedCount: Int
    public let deletedIDs: [String]
    public let keptPinnedCount: Int
    /// Measured local history usage after the batch deleted rows and reclaimed space (§5.7).
    public let usageAfter: Int64?

    public var message: String {
        if deletedCount == 0 {
            return keptPinnedCount > 0 ? L("没有未钉起的历史记录可清除，Pinboard 中的内容已保留。", "No unpinned items to clear. Pinned cards were kept.") : L("历史记录已经是空的。", "History is already empty.")
        }
        return L("已清除 \(deletedCount) 条历史记录", "Cleared \(deletedCount) items") + (keptPinnedCount > 0 ? L("，Pinboard 中的内容已保留", ". Pinned cards were kept.") : "")
    }
}

public struct BoardDeletionResult: Equatable, Sendable {
    public let board: Board
    public let pinCount: Int
    public let boardName: String
}

/// Attachment file naming helper (UTI -> extension).
public enum AttachmentFiles {
    public static func fileExtension(forUTI uti: String?) -> String {
        switch (uti ?? "").lowercased() {
        case "public.png": return "png"
        case "public.tiff": return "tiff"
        case "public.jpeg", "public.jpg": return "jpg"
        case "public.heic": return "heic"
        case "com.compuserve.gif": return "gif"
        case "com.microsoft.bmp": return "bmp"
        case "org.webmproject.webp": return "webp"
        case "public.rtf": return "rtf"
        case "public.html": return "html"
        default: return "bin"
        }
    }
}

// MARK: - Low-level SQLite helpers

private final class SQLiteStatement {
    private var stmt: OpaquePointer?

    init(db: OpaquePointer, sql: String) throws {
        var prepared: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &prepared, nil)
        guard rc == SQLITE_OK, prepared != nil else {
            let message = String(cString: sqlite3_errmsg(db))
            if let prepared { sqlite3_finalize(prepared) }
            throw StoreError.database(L("准备 SQL 失败(\(rc)): \(message)", "SQL preparation failed (\(rc)): \(message)"))
        }
        stmt = prepared
    }

    deinit {
        if let stmt { sqlite3_finalize(stmt) }
    }

    func bindText(_ index: Int32, _ value: String?) {
        guard let stmt else { return }
        if let value {
            _ = value.withCString { sqlite3_bind_text(stmt, index, $0, -1, SQLITE_TRANSIENT_DESTRUCTOR) }
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    func bindInt(_ index: Int32, _ value: Int) {
        guard let stmt else { return }
        sqlite3_bind_int64(stmt, index, Int64(value))
    }

    func bindInt64(_ index: Int32, _ value: Int64) {
        guard let stmt else { return }
        sqlite3_bind_int64(stmt, index, value)
    }

    func bindOptionalInt(_ index: Int32, _ value: Int?) {
        guard let stmt else { return }
        if let value { sqlite3_bind_int64(stmt, index, Int64(value)) } else { sqlite3_bind_null(stmt, index) }
    }

    func bindDouble(_ index: Int32, _ value: Double) {
        guard let stmt else { return }
        sqlite3_bind_double(stmt, index, value)
    }

    /// Returns true when a row is available, false when done.
    func step(db: OpaquePointer) throws -> Bool {
        guard let stmt else { return false }
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW { return true }
        if rc == SQLITE_DONE { return false }
        throw StoreError.database(L("SQLite 错误 \(rc): \(String(cString: sqlite3_errmsg(db)))", "SQLite error \(rc): \(String(cString: sqlite3_errmsg(db)))"))
    }

    func columnText(_ index: Int32) -> String {
        guard let stmt, let cString = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cString)
    }

    func columnOptionalText(_ index: Int32) -> String? {
        guard let stmt else { return nil }
        if sqlite3_column_type(stmt, index) == SQLITE_NULL { return nil }
        return columnText(index)
    }

    func columnInt(_ index: Int32) -> Int {
        guard let stmt else { return 0 }
        return Int(sqlite3_column_int64(stmt, index))
    }

    func columnInt64(_ index: Int32) -> Int64 {
        guard let stmt else { return 0 }
        return sqlite3_column_int64(stmt, index)
    }

    func columnDouble(_ index: Int32) -> Double {
        guard let stmt else { return 0 }
        return sqlite3_column_double(stmt, index)
    }

    func columnIsNull(_ index: Int32) -> Bool {
        guard let stmt else { return true }
        return sqlite3_column_type(stmt, index) == SQLITE_NULL
    }
}

// MARK: - Store

public final class SQLiteStore {
    public static let currentSchemaVersion = 1

    public static let itemColumns = "id, kind, title, plain_text, preview_text, source_name, source_bundle_id, created_at, content_hash, byte_size, url, files_json, image_width, image_height, character_count, attachment_file, attachment_type, truncated"

    public let paths: AppPaths
    /// Non-nil when the store recovered from a corrupt / incompatible database on open (E-15).
    public private(set) var recovery: CorruptRecoveryInfo?
    /// Attachment files removed by the orphan purge that runs when the store opens.
    public private(set) var orphanCleanup: [String] = []

    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    /// Cached lower bound of an empty-schema database + minimal WAL/SHM bytes.
    private var baseOverheadCache: Int64?
    /// Pending legacy-migration preview (in-memory only; never persisted as pending).
    public private(set) var pendingRetentionPlan: RetentionPlan?

    // MARK: Lifecycle

    public init(paths: AppPaths) throws {
        self.paths = paths
        try paths.ensureDirectories()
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

    private func ensureOpenUnlocked() throws -> OpaquePointer {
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
            try execUnlocked("PRAGMA journal_mode = WAL;")
            try execUnlocked("PRAGMA synchronous = NORMAL;")
            // Must be set before the first table is created on a fresh database (§5.2).
            try execUnlocked("PRAGMA auto_vacuum = INCREMENTAL;")
            try verifyQuickCheckUnlocked()
            try prepareSchemaUnlocked()
            try ensureIncrementalAutoVacuumUnlocked()
        } catch {
            closeUnlocked()
            throw error
        }
    }

    /// Old (pre-1.1) databases were created without auto_vacuum. Convert them once so
    /// `PRAGMA incremental_vacuum` can release pages after retention deletions (§5.2).
    private func ensureIncrementalAutoVacuumUnlocked() throws {
        let mode = try pragmaIntUnlocked("auto_vacuum")
        guard mode != 2 else { return }
        try execUnlocked("PRAGMA auto_vacuum = INCREMENTAL;")
        try execUnlocked("VACUUM;")
        _ = checkpointTruncateUnlocked()
    }

    private func pragmaIntUnlocked(_ name: String) throws -> Int {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "PRAGMA \(name);")
        if try stmt.step(db: handle) { return stmt.columnInt(0) }
        return 0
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

    private func execUnlocked(_ sql: String) throws {
        let handle = try ensureOpenUnlocked()
        var errorPointer: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errorPointer)
        if rc != SQLITE_OK {
            let message = errorPointer.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
            if let errorPointer { sqlite3_free(errorPointer) }
            throw StoreError.database(L("SQL 执行失败(\(rc)): \(message)", "SQL failed (\(rc)): \(message)"))
        }
    }

    private func transactionUnlocked<T>(_ body: () throws -> T) throws -> T {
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
        let handle = try ensureOpenUnlocked()
        let tables = try tableNamesUnlocked()
        if tables.isEmpty {
            try transactionUnlocked {
                try execUnlocked(Self.schemaSQL)
                try execUnlocked("INSERT INTO schema_version(version) VALUES(\(Self.currentSchemaVersion));")
            }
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
        // Future migrations: version 1 -> current. (None yet.)
        try ensureSystemBoardUnlocked()
        _ = handle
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

    private func itemFromRow(_ stmt: SQLiteStatement, pinsMap: [String: [String]]) -> ClipItem {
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
            characterCount: stmt.columnInt(14),
            attachmentFile: stmt.columnOptionalText(15),
            attachmentType: stmt.columnOptionalText(16),
            truncated: stmt.columnInt(17) != 0,
            isPinned: !pinnedBoards.isEmpty,
            pinnedBoardIDs: pinnedBoards
        )
    }

    private func boardFromRow(_ stmt: SQLiteStatement, itemIds: [String]) -> Board {
        Board(
            id: stmt.columnText(0),
            name: stmt.columnInt(3) != 0 ? Board.systemName : stmt.columnText(1),
            colorHex: stmt.columnText(2),
            isSystem: stmt.columnInt(3) != 0,
            sortOrder: stmt.columnInt(4),
            itemIds: itemIds
        )
    }

    private func pinnedMapUnlocked() throws -> [String: [String]] {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT p.item_id, p.board_id FROM pins p JOIN boards b ON b.id = p.board_id ORDER BY b.sort_order ASC, p.pinned_at ASC, b.id ASC")
        var map: [String: [String]] = [:]
        while try stmt.step(db: handle) {
            map[stmt.columnText(0), default: []].append(stmt.columnText(1))
        }
        return map
    }

    private func pinnedBoardIDsUnlocked(itemID: String) throws -> [String] {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT p.board_id FROM pins p JOIN boards b ON b.id = p.board_id WHERE p.item_id = ? ORDER BY b.sort_order ASC, p.pinned_at ASC, b.id ASC")
        stmt.bindText(1, itemID)
        var ids: [String] = []
        while try stmt.step(db: handle) { ids.append(stmt.columnText(0)) }
        return ids
    }

    // MARK: Items — queries

    public func item(id: String) throws -> ClipItem? {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try itemUnlocked(id: id)
    }

    private func itemUnlocked(id: String) throws -> ClipItem? {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT \(Self.itemColumns) FROM items WHERE id = ?")
        stmt.bindText(1, id)
        guard try stmt.step(db: handle) else { return nil }
        let pins = try pinnedBoardIDsUnlocked(itemID: id)
        return itemFromRow(stmt, pinsMap: [id: pins])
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
        var items: [ClipItem] = []
        while try stmt.step(db: handle) {
            items.append(itemFromRow(stmt, pinsMap: pins))
        }
        return items
    }

    public func items(inBoard boardID: String) throws -> [ClipItem] {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try itemsInBoardUnlocked(boardID: boardID)
    }

    private func itemsInBoardUnlocked(boardID: String) throws -> [ClipItem] {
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
        var items: [ClipItem] = []
        while try stmt.step(db: handle) {
            items.append(itemFromRow(stmt, pinsMap: pins))
        }
        return items
    }

    private func itemCountUnlocked() throws -> Int {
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

    public func unpinnedCount() throws -> Int {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try itemCountUnlocked() - pinnedItemCountUnlocked()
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

    /// Save a captured clip. Identical content hash updates time/source and keeps pins (E-6);
    /// after the transaction commits a retention check runs with trigger `.save` and
    /// `keepItemID` = the saved item. The check is skipped (no deletion)
    /// while the retention rules are pending confirmation or deferred.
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
    /// can restore the card (AC-35). Returns nil when the item does not exist.
    public func deleteItem(id: String, now: Date = Date()) throws -> DeletedItemSnapshot? {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try transactionUnlocked {
            guard let item = try itemUnlocked(id: id) else { return nil }
            let ordered = try allItemsUnlocked()
            let originalIndex = ordered.firstIndex(where: { $0.id == id }) ?? 0
            let placements = try pinnedPlacementsUnlocked(itemID: id)
            var prefs = try loadPreferencesUnlocked()
            let wasSelected = prefs.selectedItemID == id
            if wasSelected {
                prefs.selectedItemID = nil
                try savePreferencesUnlocked(prefs)
            }
            try deleteItemRowUnlocked(id: id, removeAttachment: false)
            return DeletedItemSnapshot(item: item, originalIndex: originalIndex, pinnedBoards: placements,
                                       wasSelected: wasSelected, deletedAt: now)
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

    private func itemExistsUnlocked(id: String) throws -> Bool {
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
    private func deleteRowsUnlocked(itemIDs: [String]) throws -> [String] {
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
    private func removeAttachmentFileIfUnreferenced(named name: String) -> Bool {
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

    /// Commit a deletion after the undo window closes: removes the deferred attachment file (AC-35).
    public func finalizeDelete(_ snapshot: DeletedItemSnapshot) throws {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        if let name = snapshot.item.attachmentFile, !name.isEmpty {
            _ = removeAttachmentFileIfUnreferenced(named: name)
        }
    }

    /// Restore a deleted item during the undo window, including its original position, pins and
    /// selection (AC-35). Idempotent when the item already exists.
    @discardableResult
    public func undoDelete(_ snapshot: DeletedItemSnapshot) throws -> ClipItem {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try transactionUnlocked {
            if let existing = try itemUnlocked(id: snapshot.item.id) {
                if snapshot.wasSelected { try setSelectedItemUnlocked(snapshot.item.id) }
                return existing
            }
            // If identical content was re-copied after deletion, merge pins into that newer card
            // instead of violating the content_hash UNIQUE constraint.
            if let newer = try itemByHashUnlocked(snapshot.item.contentHash), newer.id != snapshot.item.id {
                for placement in snapshot.pinnedBoards {
                    try restorePinPlacementUnlocked(itemID: newer.id, placement: placement)
                }
                if snapshot.wasSelected { try setSelectedItemUnlocked(newer.id) }
                if let refreshed = try itemUnlocked(id: newer.id) { return refreshed }
                return newer
            }
            let item = snapshot.item
            try insertItemRowUnlocked(item)
            for placement in snapshot.pinnedBoards.sorted(by: { $0.position < $1.position }) {
                try restorePinPlacementUnlocked(itemID: item.id, placement: placement)
            }
            if snapshot.wasSelected {
                try setSelectedItemUnlocked(item.id)
            }
            return try itemUnlocked(id: item.id) ?? item
        }
    }

    private func restorePinPlacementUnlocked(itemID: String, placement: PinnedBoardPlacement) throws {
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

    /// Delete all unpinned items (F-18 / AC-52), preserving pinned items and pinboards.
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

    private func clearSelectionIfDeletedUnlocked(_ deletedIDs: Set<String>) throws {
        var prefs = try loadPreferencesUnlocked()
        if let selected = prefs.selectedItemID, deletedIDs.contains(selected) {
            prefs.selectedItemID = nil
            try savePreferencesUnlocked(prefs)
        }
    }

    /// Compute what `clearHistory()` would delete, for the confirmation dialog (AC-52).
    public func planClearHistory() throws -> ClearHistoryPlan {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        let total = try itemCountUnlocked()
        let pinned = try pinnedItemCountUnlocked()
        let victims = try unpinnedOldestUnlocked(limit: Int.max).sorted { $0.createdAt > $1.createdAt }
        return ClearHistoryPlan(itemsToDelete: victims, keptPinnedCount: pinned, totalCount: total)
    }

    // MARK: - Disk usage & space reclaim

    /// Measured local history disk usage: `paste.sqlite` + `-wal` + `-shm` + regular files under
    /// `attachments/` (recursive, symlinks not followed). `backupsBytes` is reported for
    /// diagnostics only and never counted in `totalBytes`; unknown files are ignored.
    public func diskUsage() throws -> DiskUsage {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try measureDiskUsageUnlocked()
    }

    private func measureDiskUsageUnlocked() throws -> DiskUsage {
        let dbPath = paths.databaseURL.path
        let database = Self.logicalRegularFileSize(atPath: dbPath)
        let wal = Self.logicalRegularFileSize(atPath: dbPath + "-wal")
        let shm = Self.logicalRegularFileSize(atPath: dbPath + "-shm")
        let attachments = Self.directoryRegularFileBytes(atPath: paths.attachmentsDirectory.path)
        let backups = Self.directoryRegularFileBytes(atPath: paths.backupsDirectory.path)
        return DiskUsage(databaseBytes: database, walBytes: wal, shmBytes: shm,
                         attachmentBytes: attachments, backupsBytes: backups)
    }

    static func logicalRegularFileSize(atPath path: String) -> Int64 {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return 0 }
        return Int64(st.st_size)
    }

    /// Sum of regular file sizes under `path` (recursive). Directories are traversed; symlinks,
    /// sockets and other special entries are ignored (never followed).
    static func directoryRegularFileBytes(atPath path: String) -> Int64 {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        let type = st.st_mode & S_IFMT
        if type == S_IFREG { return Int64(st.st_size) }
        guard type == S_IFDIR else { return 0 }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return 0 }
        var total: Int64 = 0
        for name in names {
            total += directoryRegularFileBytes(atPath: (path as NSString).appendingPathComponent(name))
        }
        return total
    }

    private func attachmentActualBytesUnlocked(named name: String?) -> Int64 {
        guard let name, !name.isEmpty, let url = attachmentURLIfSafeName(name) else { return 0 }
        return Self.logicalRegularFileSize(atPath: url.path)
    }

    /// Fixed per-row overhead added to text bytes for row estimates.
    public static let rowOverheadBytes: Int64 = 512

    /// Row estimate used only for previews and the protected-floor feasibility precheck
    ///: sum of UTF-8 byte lengths of the text columns
    /// (title, plain_text, preview_text, source_name, source_bundle_id, url, files_json) + 512.
    /// Decisions always use the measured disk usage, never this estimate.
    public static func estimatedRowBytes(for item: ClipItem) -> Int64 {
        var total: Int64 = 0
        total += Int64(item.title.utf8.count)
        total += Int64(item.plainText.utf8.count)
        total += Int64(item.previewText.utf8.count)
        total += Int64(item.sourceName.utf8.count)
        total += Int64((item.sourceBundleID ?? "").utf8.count)
        total += Int64((item.url ?? "").utf8.count)
        if !item.files.isEmpty {
            if let data = try? JSONEncoder().encode(item.files) {
                total += Int64(data.count)
            }
        }
        return total + rowOverheadBytes
    }

    /// Conservative lower bound of an empty-schema database plus minimal WAL/SHM bytes
    ///: `page_size × schema pages + 32 KB shm + 8 KB margin`,
    /// or the measured empty store + margin when the store currently has no items.
    private func baseOverheadUnlocked() -> Int64 {
        if let cached = baseOverheadCache { return cached }
        let pageSize = Int64((try? pragmaIntUnlocked("page_size")) ?? 4096)
        let maxRoot = schemaMaxRootPageUnlocked()
        let schemaBytes = pageSize * Int64(maxRoot + 1)
        let minShmBytes: Int64 = 32_768
        let margin: Int64 = 8192
        let estimate = schemaBytes + minShmBytes + margin
        var measuredEmpty: Int64 = 0
        if (try? itemCountUnlocked()) == 0, let usage = try? measureDiskUsageUnlocked() {
            measuredEmpty = usage.totalBytes
        }
        let base = max(estimate, measuredEmpty + margin)
        baseOverheadCache = base
        return base
    }

    private func schemaMaxRootPageUnlocked() -> Int {
        guard let handle = db,
              let stmt = try? SQLiteStatement(db: handle, sql: "SELECT COALESCE(MAX(rootpage), 0) FROM sqlite_master WHERE rootpage > 0") else { return 12 }
        if (try? stmt.step(db: handle)) == true { return max(1, stmt.columnInt(0)) }
        return 12
    }

    /// `PRAGMA wal_checkpoint(TRUNCATE)` with retries; falls back to PASSIVE so the WAL is at
    /// least checkpointed when TRUNCATE is busy. Returns true when TRUNCATE completed (§5.2).
    @discardableResult
    private func checkpointTruncateUnlocked() -> Bool {
        for _ in 0..<3 {
            guard let handle = try? ensureOpenUnlocked() else { return false }
            if let stmt = try? SQLiteStatement(db: handle, sql: "PRAGMA wal_checkpoint(TRUNCATE);"),
               (try? stmt.step(db: handle)) == true, stmt.columnInt(0) == 0 {
                return true
            }
            usleep(20_000)
        }
        _ = try? execUnlocked("PRAGMA wal_checkpoint(PASSIVE);")
        return false
    }

    private func incrementalVacuumUnlocked() {
        for _ in 0..<3 {
            do {
                try execUnlocked("PRAGMA incremental_vacuum;")
                return
            } catch {
                usleep(20_000)
            }
        }
    }

    /// Release free SQLite pages, fold/truncate the WAL and purge orphan attachments. Must be
    /// called outside a transaction with the lock held; the caller re-measures afterwards.
    private func reclaimSpaceUnlocked() {
        incrementalVacuumUnlocked()
        _ = checkpointTruncateUnlocked()
        _ = try? purgeOrphanAttachmentsUnlocked()
    }

    // MARK: - Retention engine

    private struct RetentionRow {
        let id: String
        let createdAt: Date
        let attachmentFile: String?
        let isPinned: Bool
        let textBytes: Int64
        var rowBytes: Int64 { textBytes + SQLiteStore.rowOverheadBytes }
    }

    /// Cheap metadata query for retention decisions, ordered oldest first (`created_at`, `id`).
    private func retentionRowsUnlocked() throws -> [RetentionRow] {
        let handle = try ensureOpenUnlocked()
        let sql = """
        SELECT i.id, i.created_at, i.attachment_file,
               CASE WHEN EXISTS (SELECT 1 FROM pins p WHERE p.item_id = i.id) THEN 1 ELSE 0 END,
               COALESCE(length(CAST(i.title AS BLOB)),0) + COALESCE(length(CAST(i.plain_text AS BLOB)),0)
               + COALESCE(length(CAST(i.preview_text AS BLOB)),0) + COALESCE(length(CAST(i.source_name AS BLOB)),0)
               + COALESCE(length(CAST(i.source_bundle_id AS BLOB)),0) + COALESCE(length(CAST(i.url AS BLOB)),0)
               + COALESCE(length(CAST(i.files_json AS BLOB)),0)
        FROM items i ORDER BY i.created_at ASC, i.id ASC
        """
        let stmt = try SQLiteStatement(db: handle, sql: sql)
        var rows: [RetentionRow] = []
        while try stmt.step(db: handle) {
            rows.append(RetentionRow(id: stmt.columnText(0),
                                     createdAt: Date(timeIntervalSince1970: stmt.columnDouble(1)),
                                     attachmentFile: stmt.columnOptionalText(2),
                                     isPinned: stmt.columnInt(3) != 0,
                                     textBytes: stmt.columnInt64(4)))
        }
        return rows
    }

    private func orderedItemsOldestFirstUnlocked() throws -> [ClipItem] {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT \(Self.itemColumns) FROM items ORDER BY created_at ASC, id ASC")
        let pins = try pinnedMapUnlocked()
        var items: [ClipItem] = []
        while try stmt.step(db: handle) {
            items.append(itemFromRow(stmt, pinsMap: pins))
        }
        return items
    }

    /// The required `retention check ...` log line; no content is logged.
    public static func retentionLogLine(for result: RetentionRunResult) -> String {
        let causeText: String
        if result.wasSkipped {
            causeText = "skipped"
        } else {
            causeText = result.cause?.rawValue ?? "none"
        }
        return "retention check trigger=\(result.trigger.rawValue) deletedExpired=\(result.deletedExpired.count) deletedSpace=\(result.deletedForSpace.count) usage=\(result.usageAfter) quota=\(result.quotaBytes) cause=\(causeText)"
    }

    private static func logRetentionCheck(_ result: RetentionRunResult) {
        NSLog("%@", retentionLogLine(for: result))
    }

    /// Run one retention check. Fixed order:
    /// 1. Time rule: delete all unpinned items with `age > retentionDays × 86400` (strictly
    ///    greater), oldest first; attachments removed; reclaim + re-measure.
    /// 2. Space rule: if measured usage > quota, protect pinned items, oversized single cards
    ///    (own estimate > quota) and (for `.save`) `keepItemID`; if `baseOverhead + protected`
    ///    already exceeds quota, delete nothing; otherwise delete oldest unpinned candidates
    ///    one by one (reclaim + re-measure each step) until `usage ≤ quota`.
    /// Does nothing while the state is pending confirmation / deferred (legacy undecided
    /// included). Logs one `retention check ...` line via NSLog.
    @discardableResult
    public func enforceRetention(now: Date = Date(), trigger: RetentionTrigger, keepItemID: String? = nil) throws -> RetentionRunResult {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try enforceRetentionUnlocked(now: now, trigger: trigger, keepItemID: keepItemID)
    }

    private func enforceRetentionUnlocked(now: Date, trigger: RetentionTrigger, keepItemID: String?) throws -> RetentionRunResult {
        let prefs = try loadPreferencesUnlocked()
        let limits = prefs.limits
        let quota = limits.diskQuotaBytes
        if prefs.isLegacyPayload || prefs.retentionSetup == .pendingConfirmation || prefs.retentionSetup == .deferred {
            let usage = (try? measureDiskUsageUnlocked().totalBytes) ?? 0
            let result = RetentionRunResult(trigger: trigger, retentionDays: limits.retentionDays, quotaBytes: quota,
                                            deletedExpired: [], deletedForSpace: [], deletedAttachments: [],
                                            usageBefore: usage, usageAfter: usage, cause: nil,
                                            protectedBytes: 0, protectedFloorBytes: 0, stableProtectedBytes: 0,
                                            oversizedItemIDs: [], oversizedItemBytes: 0, wasSkipped: true)
            Self.logRetentionCheck(result)
            return result
        }
        let result = try performRetentionUnlocked(now: now, trigger: trigger, keepItemID: keepItemID, limits: limits)
        Self.logRetentionCheck(result)
        return result
    }

    private func performRetentionUnlocked(now: Date, trigger: RetentionTrigger, keepItemID: String?, limits: RetentionLimits) throws -> RetentionRunResult {
        let quota = limits.diskQuotaBytes
        let protectedKeepID: String? = (trigger == .save) ? keepItemID : nil
        let usageBefore = try measureDiskUsageUnlocked().totalBytes
        var rows = try retentionRowsUnlocked()
        var deletedAttachments: [String] = []

        // 1. Time rule (strictly greater than D × 86400 seconds).
        let threshold = limits.retentionSeconds
        let expiredRows = rows.filter { row in
            guard !row.isPinned else { return false }
            if let protectedKeepID, row.id == protectedKeepID { return false }
            return now.timeIntervalSince(row.createdAt) > threshold
        }
        var deletedExpired: [ClipItem] = []
        if !expiredRows.isEmpty {
            let expiredIDs = expiredRows.map(\.id)
            var fullItems: [ClipItem] = []
            for id in expiredIDs {
                if let item = try itemUnlocked(id: id) { fullItems.append(item) }
            }
            deletedExpired = fullItems
            let expiredSet = Set(expiredIDs)
            let names: [String] = try transactionUnlocked {
                let atts = try deleteRowsUnlocked(itemIDs: expiredIDs)
                try clearSelectionIfDeletedUnlocked(expiredSet)
                return atts
            }
            for name in names where removeAttachmentFileIfUnreferenced(named: name) {
                deletedAttachments.append(name)
            }
            reclaimSpaceUnlocked()
        }
        var usage = try measureDiskUsageUnlocked().totalBytes

        // 2. Space rule.
        var deletedForSpace: [ClipItem] = []
        var cause: RetentionCause?
        var protectedBytes: Int64 = 0
        var protectedFloorBytes: Int64 = 0
        var stableProtectedBytes: Int64 = 0
        var oversizedIDs: [String] = []
        var oversizedBytes: Int64 = 0

        if usage > quota {
            rows = try retentionRowsUnlocked()
            let base = baseOverheadUnlocked()
            var pinnedIDs = Set<String>()
            var oversizedSet = Set<String>()
            var protectedSet = Set<String>()
            var attByID: [String: Int64] = [:]
            for row in rows {
                let att = attachmentActualBytesUnlocked(named: row.attachmentFile)
                attByID[row.id] = att
                if row.isPinned {
                    pinnedIDs.insert(row.id)
                    protectedSet.insert(row.id)
                    continue
                }
                let own = att + row.rowBytes
                if own > quota {
                    oversizedSet.insert(row.id)
                    oversizedIDs.append(row.id)
                    oversizedBytes = max(oversizedBytes, own)
                    protectedSet.insert(row.id)
                }
            }
            if let protectedKeepID, rows.contains(where: { $0.id == protectedKeepID }) {
                protectedSet.insert(protectedKeepID)
            }
            var protectedSum: Int64 = 0
            var stableSum: Int64 = 0
            for row in rows where protectedSet.contains(row.id) {
                let own = (attByID[row.id] ?? 0) + row.rowBytes
                protectedSum += own
                if pinnedIDs.contains(row.id) || oversizedSet.contains(row.id) { stableSum += own }
            }
            protectedBytes = protectedSum
            protectedFloorBytes = base + protectedSum
            stableProtectedBytes = stableSum
            let candidates = rows.filter { !protectedSet.contains($0.id) }

            if protectedFloorBytes > quota {
                // Feasibility precheck: never wipe old records if the protected set alone
                // already exceeds the quota.
                if pinnedIDs.isEmpty && !oversizedSet.isEmpty {
                    cause = .itemExceedsQuota
                } else {
                    cause = .protectedExceedsQuota
                }
            } else {
                for cand in candidates {
                    if usage <= quota { break }
                    guard let full = try itemUnlocked(id: cand.id) else { continue }
                    let singleSet: Set<String> = [cand.id]
                    try transactionUnlocked {
                        _ = try deleteRowsUnlocked(itemIDs: [cand.id])
                        try clearSelectionIfDeletedUnlocked(singleSet)
                    }
                    if let att = cand.attachmentFile, !att.isEmpty,
                       removeAttachmentFileIfUnreferenced(named: att) {
                        deletedAttachments.append(att)
                    }
                    reclaimSpaceUnlocked()
                    usage = try measureDiskUsageUnlocked().totalBytes
                    deletedForSpace.append(full)
                }
                if usage > quota {
                    cause = .unableToFit
                }
            }
        }
        return RetentionRunResult(trigger: trigger, retentionDays: limits.retentionDays, quotaBytes: quota,
                                  deletedExpired: deletedExpired, deletedForSpace: deletedForSpace,
                                  deletedAttachments: deletedAttachments, usageBefore: usageBefore,
                                  usageAfter: usage, cause: cause, protectedBytes: protectedBytes,
                                  protectedFloorBytes: protectedFloorBytes, stableProtectedBytes: stableProtectedBytes,
                                  oversizedItemIDs: oversizedIDs, oversizedItemBytes: oversizedBytes, wasSkipped: false)
    }

    /// Classify over-limit state without deleting anything (used for no-confirm setting changes).
    private func noDeleteOverLimitResultUnlocked(trigger: RetentionTrigger, limits: RetentionLimits) throws -> RetentionRunResult {
        let quota = limits.diskQuotaBytes
        let usage = try measureDiskUsageUnlocked().totalBytes
        var cause: RetentionCause?
        var protectedBytes: Int64 = 0
        var protectedFloorBytes: Int64 = 0
        var stableProtectedBytes: Int64 = 0
        var oversizedIDs: [String] = []
        var oversizedBytes: Int64 = 0
        if usage > quota {
            let rows = try retentionRowsUnlocked()
            let base = baseOverheadUnlocked()
            var pinned = Set<String>()
            var oversized = Set<String>()
            var protected = Set<String>()
            var attByID: [String: Int64] = [:]
            for row in rows {
                let att = attachmentActualBytesUnlocked(named: row.attachmentFile)
                attByID[row.id] = att
                if row.isPinned {
                    pinned.insert(row.id)
                    protected.insert(row.id)
                    continue
                }
                let own = att + row.rowBytes
                if own > quota {
                    oversized.insert(row.id)
                    oversizedIDs.append(row.id)
                    oversizedBytes = max(oversizedBytes, own)
                    protected.insert(row.id)
                }
            }
            var sum: Int64 = 0
            for row in rows where protected.contains(row.id) {
                sum += (attByID[row.id] ?? 0) + row.rowBytes
            }
            protectedBytes = sum
            protectedFloorBytes = base + sum
            stableProtectedBytes = sum
            if protectedFloorBytes > quota {
                cause = (pinned.isEmpty && !oversized.isEmpty) ? .itemExceedsQuota : .protectedExceedsQuota
            } else {
                cause = .unableToFit
            }
        }
        return RetentionRunResult(trigger: trigger, retentionDays: limits.retentionDays, quotaBytes: quota,
                                  deletedExpired: [], deletedForSpace: [], deletedAttachments: [],
                                  usageBefore: usage, usageAfter: usage, cause: cause,
                                  protectedBytes: protectedBytes, protectedFloorBytes: protectedFloorBytes,
                                  stableProtectedBytes: stableProtectedBytes,
                                  oversizedItemIDs: oversizedIDs, oversizedItemBytes: oversizedBytes,
                                  wasSkipped: false)
    }

    // MARK: - Preview / change application

    /// Preview what changing to `newLimits` would delete, without deleting or modifying anything.
    public func planRetentionChange(to newLimits: RetentionLimits, now: Date = Date()) throws -> RetentionPlan {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        try validateLimits(newLimits)
        let prefs = try loadPreferencesUnlocked()
        return try buildRetentionPlanUnlocked(oldLimits: prefs.limits, newLimits: newLimits, now: now, isLegacyMigration: false)
    }

    private func validateLimits(_ limits: RetentionLimits) throws {
        guard Preferences.isValidRetentionDays(limits.retentionDays) else {
            throw StoreError.invalidRetentionDays(limits.retentionDays)
        }
        guard Preferences.isValidDiskQuotaMB(limits.diskQuotaMB) else {
            throw StoreError.invalidDiskQuotaMB(limits.diskQuotaMB)
        }
    }

    private func buildRetentionPlanUnlocked(oldLimits: RetentionLimits, newLimits: RetentionLimits,
                                            now: Date, isLegacyMigration: Bool) throws -> RetentionPlan {
        let quota = newLimits.diskQuotaBytes
        let usageNow = try measureDiskUsageUnlocked().totalBytes
        let items = try orderedItemsOldestFirstUnlocked()
        let totalCount = items.count
        let pinnedCount = items.filter(\.isPinned).count
        let base = baseOverheadUnlocked()
        var attCache: [String: Int64] = [:]
        func att(_ item: ClipItem) -> Int64 {
            guard let name = item.attachmentFile, !name.isEmpty else { return 0 }
            if let cached = attCache[name] { return cached }
            let value = attachmentActualBytesUnlocked(named: name)
            attCache[name] = value
            return value
        }
        func own(_ item: ClipItem) -> Int64 { att(item) + Self.estimatedRowBytes(for: item) }

        let threshold = newLimits.retentionSeconds
        let expired = items.filter { !$0.isPinned && now.timeIntervalSince($0.createdAt) > threshold }
        let expiredIDs = Set(expired.map(\.id))
        let remaining = items.filter { !expiredIDs.contains($0.id) }

        var protectedIDs = Set<String>()
        var oversizedIDs = Set<String>()
        var pinnedSet = Set<String>()
        for item in remaining {
            if item.isPinned {
                pinnedSet.insert(item.id)
                protectedIDs.insert(item.id)
            } else if own(item) > quota {
                oversizedIDs.insert(item.id)
                protectedIDs.insert(item.id)
            }
        }
        var protectedSum: Int64 = 0
        for item in remaining where protectedIDs.contains(item.id) {
            protectedSum += own(item)
        }

        var freed: Int64 = expired.reduce(0) { $0 + own($1) }
        var estimated = max(base, usageNow - freed)
        var overQuota: [ClipItem] = []
        var protectedExceedsQuota = false
        if estimated > quota {
            if base + protectedSum > quota {
                protectedExceedsQuota = true
            } else {
                let candidates = remaining.filter { !protectedIDs.contains($0.id) }
                for cand in candidates {
                    if estimated <= quota { break }
                    overQuota.append(cand)
                    freed += own(cand)
                    estimated = max(base, usageNow - freed)
                }
            }
        }
        let toDelete = expired + overQuota
        let estimatedAfter = max(base, usageNow - freed)
        return RetentionPlan(oldLimits: oldLimits, newLimits: newLimits, usageNow: usageNow,
                             totalCount: totalCount, pinnedCount: pinnedCount, protectedCount: protectedIDs.count,
                             expiredItems: expired, overQuotaItems: overQuota, itemsToDelete: toDelete,
                             estimatedFreedBytes: freed, estimatedUsageAfter: estimatedAfter,
                             protectedExceedsQuota: protectedExceedsQuota, isLegacyMigration: isLegacyMigration)
    }

    /// Apply new retention limits.
    /// - If the plan would delete items and `confirmed == false`: returns `.confirmationRequired`
    ///   and changes nothing (preferences, items, attachments all untouched).
    /// - If the plan would delete items and `confirmed == true`: runs the real §5.3 cleanup with
    ///   the new limits, persists the new limits with `retentionSetup = active`, returns `.applied`.
    /// - If the plan deletes nothing (raise, or lowering with nothing deletable): persists the
    ///   new limits immediately without deleting any data, returns `.applied` (may carry a
    ///   `cause` for the over-limit warning).
    public func applyRetentionChange(to newLimits: RetentionLimits, confirmed: Bool, now: Date = Date()) throws -> RetentionChangeResult {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        try validateLimits(newLimits)
        let prefsBefore = try loadPreferencesUnlocked()
        let plan = try buildRetentionPlanUnlocked(oldLimits: prefsBefore.limits, newLimits: newLimits, now: now, isLegacyMigration: false)
        if plan.requiresConfirmation && !confirmed {
            return .confirmationRequired(plan)
        }
        var prefs = try loadPreferencesUnlocked()
        prefs.retentionDays = newLimits.retentionDays
        prefs.diskQuotaMB = newLimits.diskQuotaMB
        prefs.retentionSetup = .active
        prefs.isLegacyPayload = false
        if !plan.requiresConfirmation {
            try writePreferencesJSONUnlocked(prefs)
            pendingRetentionPlan = nil
            let result = try noDeleteOverLimitResultUnlocked(trigger: .settings, limits: newLimits)
            Self.logRetentionCheck(result)
            return .applied(result)
        }
        let result = try performRetentionUnlocked(now: now, trigger: .settings, keepItemID: nil, limits: newLimits)
        // Re-load so selection cleared by the cleanup is persisted with the new preferences.
        var finalPrefs = try loadPreferencesUnlocked()
        finalPrefs.retentionDays = newLimits.retentionDays
        finalPrefs.diskQuotaMB = newLimits.diskQuotaMB
        finalPrefs.retentionSetup = .active
        finalPrefs.isLegacyPayload = false
        try writePreferencesJSONUnlocked(finalPrefs)
        pendingRetentionPlan = nil
        // The preferences write above lands in WAL; fold it and re-measure so the reported
        // usage matches the real post-change disk usage.
        _ = checkpointTruncateUnlocked()
        let finalUsage = (try? measureDiskUsageUnlocked().totalBytes) ?? result.usageAfter
        let finalResult = replacingUsageAfter(result, usageAfter: finalUsage)
        Self.logRetentionCheck(finalResult)
        return .applied(finalResult)
    }

    private func replacingUsageAfter(_ result: RetentionRunResult, usageAfter: Int64) -> RetentionRunResult {
        RetentionRunResult(trigger: result.trigger, retentionDays: result.retentionDays, quotaBytes: result.quotaBytes,
                           deletedExpired: result.deletedExpired, deletedForSpace: result.deletedForSpace,
                           deletedAttachments: result.deletedAttachments, usageBefore: result.usageBefore,
                           usageAfter: usageAfter, cause: result.cause, protectedBytes: result.protectedBytes,
                           protectedFloorBytes: result.protectedFloorBytes,
                           stableProtectedBytes: result.stableProtectedBytes,
                           oversizedItemIDs: result.oversizedItemIDs, oversizedItemBytes: result.oversizedItemBytes,
                           wasSkipped: result.wasSkipped)
    }

    /// Convenience overload using the limits captured in a previously computed plan.
    public func applyRetentionChange(plan: RetentionPlan, confirmed: Bool, now: Date = Date()) throws -> RetentionChangeResult {
        try applyRetentionChange(to: plan.newLimits, confirmed: confirmed, now: now)
    }

    // MARK: - Legacy migration state machine

    /// Decide what to do with a legacy prefs row at startup. Never deletes anything before the
    /// user confirms and never writes prefs while pending (the legacy JSON stays as-is).
    /// - notLegacy: fresh library / already new format (no legacy marker).
    /// - migratedDirectly(plan): empty library or nothing to delete under 30 days / 2048 MB;
    ///   prefs rewritten as active 30/2048 without the old key, other prefs preserved.
    /// - pendingConfirmation(plan): defaults would delete ≥ 1 item; nothing written or deleted.
    public func migrateLegacyPreferencesIfNeeded(now: Date = Date()) throws -> LegacyRetentionOutcome {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        guard let raw = try rawPreferencesJSONUnlocked() else {
            pendingRetentionPlan = nil
            return .notLegacy
        }
        let decoded = Self.decodePreferencesStored(raw)
        guard decoded.isLegacyPayload else {
            pendingRetentionPlan = nil
            return .notLegacy
        }
        let defaults = RetentionLimits.default
        let plan = try buildRetentionPlanUnlocked(oldLimits: defaults, newLimits: defaults, now: now, isLegacyMigration: true)
        var migratedPrefs = decoded
        migratedPrefs.retentionDays = defaults.retentionDays
        migratedPrefs.diskQuotaMB = defaults.diskQuotaMB
        migratedPrefs.retentionSetup = .active
        migratedPrefs.isLegacyPayload = false

        if plan.totalCount == 0 || !plan.requiresConfirmation {
            try writePreferencesJSONUnlocked(migratedPrefs)
            pendingRetentionPlan = nil
            return .migratedDirectly(plan)
        }
        pendingRetentionPlan = plan
        return .pendingConfirmation(plan)
    }

    /// Resolve the pending legacy confirmation or enable a deferred setup.
    /// - `confirm == true`: runs the §5.3 cleanup with the current/default limits, reclaims space,
    ///   writes prefs as `active` (without the old key), returns the cleanup result.
    /// - `confirm == false`: deletes nothing. If still legacy-undecided, rewrites prefs as
    ///   `retentionSetup = deferred` (30/2048, old key removed, other prefs preserved). If already
    ///   deferred, leaves everything unchanged. Returns a skipped result.
    public func resolvePendingRetention(confirm: Bool, now: Date = Date()) throws -> RetentionRunResult {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        let raw = try rawPreferencesJSONUnlocked()
        let stored = raw.map { Self.decodePreferencesStored($0) } ?? Preferences()
        let isLegacyUndecided = stored.isLegacyPayload
        let isDeferred = !isLegacyUndecided && stored.retentionSetup == .deferred
        guard isLegacyUndecided || isDeferred else {
            let usage = (try? measureDiskUsageUnlocked().totalBytes) ?? 0
            let limits = stored.limits
            let result = RetentionRunResult(trigger: .migration, retentionDays: limits.retentionDays,
                                            quotaBytes: limits.diskQuotaBytes, deletedExpired: [], deletedForSpace: [],
                                            deletedAttachments: [], usageBefore: usage, usageAfter: usage, cause: nil,
                                            protectedBytes: 0, protectedFloorBytes: 0, stableProtectedBytes: 0,
                                            oversizedItemIDs: [], oversizedItemBytes: 0, wasSkipped: true)
            Self.logRetentionCheck(result)
            return result
        }
        let limits = isLegacyUndecided ? RetentionLimits.default : stored.limits
        if !confirm {
            if isLegacyUndecided {
                var deferredPrefs = stored
                deferredPrefs.retentionDays = Preferences.defaultRetentionDays
                deferredPrefs.diskQuotaMB = Preferences.defaultDiskQuotaMB
                deferredPrefs.retentionSetup = .deferred
                deferredPrefs.isLegacyPayload = false
                try writePreferencesJSONUnlocked(deferredPrefs)
                pendingRetentionPlan = nil
            }
            let usage = (try? measureDiskUsageUnlocked().totalBytes) ?? 0
            let result = RetentionRunResult(trigger: .migration, retentionDays: limits.retentionDays,
                                            quotaBytes: limits.diskQuotaBytes, deletedExpired: [], deletedForSpace: [],
                                            deletedAttachments: [], usageBefore: usage, usageAfter: usage, cause: nil,
                                            protectedBytes: 0, protectedFloorBytes: 0, stableProtectedBytes: 0,
                                            oversizedItemIDs: [], oversizedItemBytes: 0, wasSkipped: true)
            Self.logRetentionCheck(result)
            return result
        }
        let result = try performRetentionUnlocked(now: now, trigger: .migration, keepItemID: nil, limits: limits)
        var prefs = try loadPreferencesUnlocked()
        prefs.retentionDays = limits.retentionDays
        prefs.diskQuotaMB = limits.diskQuotaMB
        prefs.retentionSetup = .active
        prefs.isLegacyPayload = false
        try writePreferencesJSONUnlocked(prefs)
        pendingRetentionPlan = nil
        _ = checkpointTruncateUnlocked()
        let finalUsage = (try? measureDiskUsageUnlocked().totalBytes) ?? result.usageAfter
        let finalResult = replacingUsageAfter(result, usageAfter: finalUsage)
        Self.logRetentionCheck(finalResult)
        return finalResult
    }

    /// Current effective setup state as seen by the app: legacy-undecided rows surface as
    /// `.pendingConfirmation` in memory (never persisted); new-format rows return their stored value.
    public func retentionSetupState() throws -> RetentionSetup {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try loadPreferencesUnlocked().retentionSetup
    }

    // MARK: Preferences

    public func loadPreferences() throws -> Preferences {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try loadPreferencesUnlocked()
    }

    private func rawPreferencesJSONUnlocked() throws -> String? {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT value FROM prefs WHERE key = 'preferences'")
        if try stmt.step(db: handle) { return stmt.columnText(0) }
        return nil
    }

    private static func decodePreferencesStored(_ json: String) -> Preferences {
        guard let data = json.data(using: .utf8),
              var decoded = try? JSONDecoder().decode(Preferences.self, from: data) else {
            return Preferences()
        }
        // `pendingConfirmation` is an in-memory state only; never leave a
        // persisted value stuck in pending.
        if !decoded.isLegacyPayload && decoded.retentionSetup == .pendingConfirmation {
            decoded.retentionSetup = .active
        }
        return decoded
    }

    private func loadPreferencesUnlocked() throws -> Preferences {
        guard let raw = try rawPreferencesJSONUnlocked() else { return Preferences() }
        let decoded = Self.decodePreferencesStored(raw)
        if decoded.isLegacyPayload {
            // Undecided legacy row: in-memory defaults 30/2048 + pending marker, never persisted.
            var prefs = decoded
            prefs.retentionSetup = .pendingConfirmation
            return prefs
        }
        return decoded
    }

    public func savePreferences(_ prefs: Preferences) throws {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        try savePreferencesUnlocked(prefs)
    }

    private func savePreferencesUnlocked(_ prefs: Preferences) throws {
        guard Preferences.isValidRetentionDays(prefs.retentionDays) else {
            throw StoreError.invalidRetentionDays(prefs.retentionDays)
        }
        guard Preferences.isValidDiskQuotaMB(prefs.diskQuotaMB) else {
            throw StoreError.invalidDiskQuotaMB(prefs.diskQuotaMB)
        }
        // While a legacy row is undecided, internal preference updates (e.g. clearing
        // selectedItemID) must not turn it into a migrated row or drop the old key.
        if prefs.isLegacyPayload, let raw = try rawPreferencesJSONUnlocked(),
           let patched = Self.patchLegacyJSON(raw, with: prefs) {
            try writeRawPreferencesJSONUnlocked(patched)
            return
        }
        try writePreferencesJSONUnlocked(prefs)
    }

    private func writeRawPreferencesJSONUnlocked(_ json: String) throws {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "INSERT INTO prefs(key, value) VALUES('preferences', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value")
        stmt.bindText(1, json)
        _ = try stmt.step(db: handle)
    }

    /// Encode and persist preferences in the new format: the removed old key is never written.
    private func writePreferencesJSONUnlocked(_ prefs: Preferences) throws {
        var out = prefs
        out.isLegacyPayload = false
        if out.retentionSetup == .pendingConfirmation { out.retentionSetup = .active }
        let data = try JSONEncoder().encode(out)
        try writeRawPreferencesJSONUnlocked(String(decoding: data, as: UTF8.self))
    }

    /// Patch a legacy JSON object in place, preserving the removed key and never adding the new
    /// retention keys, so the row stays recognizably legacy until migration is resolved.
    private static func patchLegacyJSON(_ raw: String, with prefs: Preferences) -> String? {
        guard let rawData = raw.data(using: .utf8),
              var obj = (try? JSONSerialization.jsonObject(with: rawData)) as? [String: Any] else { return nil }
        var copy = prefs
        copy.isLegacyPayload = false
        guard let encoded = try? JSONEncoder().encode(copy),
              let newObj = (try? JSONSerialization.jsonObject(with: encoded)) as? [String: Any] else { return nil }
        let retentionKeys: Set<String> = ["retentionDays", "diskQuotaMB", "retentionSetup"]
        for (key, value) in newObj where !retentionKeys.contains(key) && key != Preferences.legacyCountLimitKey {
            obj[key] = value
        }
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    public func updatePreferences(_ mutate: (inout Preferences) -> Void) throws -> Preferences {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        var prefs = try loadPreferencesUnlocked()
        mutate(&prefs)
        try savePreferencesUnlocked(prefs)
        return prefs
    }

    private func setSelectedItemUnlocked(_ itemID: String) throws {
        var prefs = try loadPreferencesUnlocked()
        prefs.selectedItemID = itemID
        try savePreferencesUnlocked(prefs)
    }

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

    private func boardUnlocked(id: String) throws -> Board? {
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

    /// Create a custom pinboard with validation (AC-32): name normalized/1–16 chars/unique (case-insensitive).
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

    /// Rename and/or recolour a custom pinboard (AC-33). System board is read-only.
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

    /// Delete a custom pinboard; history items are kept, pins/board membership for that board are removed (AC-33).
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

    /// Persist custom pinboard ordering (tab order). Must contain exactly all custom board ids.
    @discardableResult
    public func reorderBoards(customBoardIDs: [String]) throws -> [Board] {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try transactionUnlocked {
            let handle = try ensureOpenUnlocked()
            let fetch = try SQLiteStatement(db: handle, sql: "SELECT id FROM boards WHERE is_system = 0")
            var current: [String] = []
            while try fetch.step(db: handle) { current.append(fetch.columnText(0)) }
            guard customBoardIDs.count == current.count, Set(customBoardIDs) == Set(current) else {
                throw StoreError.invalidOrder(L("Pinboard 列表与现有自定义板不一致", "Pinboard list differs from the current boards"))
            }
            for (index, boardID) in customBoardIDs.enumerated() {
                let stmt = try SQLiteStatement(db: handle, sql: "UPDATE boards SET sort_order = ? WHERE id = ? AND is_system = 0")
                stmt.bindInt(1, index + 1)
                stmt.bindText(2, boardID)
                _ = try stmt.step(db: handle)
            }
            return try boardsUnlocked()
        }
    }

    // MARK: Pins & custom board items

    /// Pin an item to a custom pinboard (F-11). Idempotent; rejects the system board.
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

    /// Remove a pin from one custom board; the item stays in history and other boards (AC-34).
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

    /// 取消钉起: remove the item from all pinboards (AC-34).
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

    /// Delete inside a custom board = remove from that board only (AC-36); history item and pins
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

    /// Undo of "remove from custom board": restore pin + original position and selection (AC-36).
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

    /// Persist drag ordering inside a custom pinboard (AC-34). The system board cannot be reordered.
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

    // MARK: Attachments & maintenance

    public func attachmentURL(for item: ClipItem) -> URL? {
        guard let file = item.attachmentFile, !file.isEmpty else { return nil }
        return attachmentURLIfSafeName(file)
    }

    public func attachmentData(for item: ClipItem) -> Data? {
        guard let url = attachmentURL(for: item) else { return nil }
        return try? Data(contentsOf: url)
    }

    /// Remove regular files in `attachments/` that no item references (recursive; symlinks and
    /// special entries are never followed or removed). Runs automatically on open and on reclaim.
    @discardableResult
    public func purgeOrphanAttachments() throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try purgeOrphanAttachmentsUnlocked()
    }

    private func purgeOrphanAttachmentsUnlocked() throws -> [String] {
        let handle = try ensureOpenUnlocked()
        let fm = FileManager.default
        try? fm.createDirectory(at: paths.attachmentsDirectory, withIntermediateDirectories: true)
        let referenced = try referencedAttachmentNamesUnlocked(handle: handle)
        let root = paths.attachmentsDirectory.path
        var removed: [String] = []
        func walk(_ dirPath: String, relative: String) {
            guard let names = try? fm.contentsOfDirectory(atPath: dirPath) else { return }
            for name in names.sorted() {
                let full = (dirPath as NSString).appendingPathComponent(name)
                let rel = relative.isEmpty ? name : relative + "/" + name
                var st = stat()
                guard lstat(full, &st) == 0 else { continue }
                let type = st.st_mode & S_IFMT
                if type == S_IFDIR {
                    walk(full, relative: rel)
                } else if type == S_IFREG {
                    if relative.isEmpty && referenced.contains(name) { continue }
                    if (try? fm.removeItem(atPath: full)) != nil { removed.append(rel) }
                }
            }
        }
        walk(root, relative: "")
        return removed
    }

    private func referencedAttachmentNamesUnlocked(handle: OpaquePointer) throws -> Set<String> {
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT attachment_file FROM items WHERE attachment_file IS NOT NULL")
        var names = Set<String>()
        while try stmt.step(db: handle) {
            if let name = stmt.columnOptionalText(0), !name.isEmpty { names.insert(name) }
        }
        return names
    }

    public func integrityCheck() throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "PRAGMA integrity_check;")
        guard try stmt.step(db: handle) else { return false }
        return stmt.columnText(0).lowercased() == "ok"
    }
}

extension SQLiteStore: PreferencesPersisting {}
