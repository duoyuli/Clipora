import Foundation
import SQLite3

extension SQLiteStore {
    // MARK: Disk usage & space reclaim

    /// Measured local history disk usage: `clipora.sqlite` + `-wal` + `-shm` + regular files under
    /// `attachments/` (recursive, symlinks not followed). `backupsBytes` is reported for
    /// diagnostics only and never counted in `totalBytes`; unknown files are ignored.
    public func diskUsage() throws -> DiskUsage {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try measureDiskUsageUnlocked()
    }

    func measureDiskUsageUnlocked() throws -> DiskUsage {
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

    func attachmentActualBytesUnlocked(named name: String?) -> Int64 {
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
    func baseOverheadUnlocked() -> Int64 {
        if let cached = baseOverheadCache { return cached }
        let pageSize = pageSizeUnlocked()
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

    private func pageSizeUnlocked() -> Int64 {
        guard let handle = db, let stmt = try? SQLiteStatement(db: handle, sql: "PRAGMA page_size;"),
              (try? stmt.step(db: handle)) == true else { return 4096 }
        return Int64(stmt.columnInt(0))
    }

    private func schemaMaxRootPageUnlocked() -> Int {
        guard let handle = db,
              let stmt = try? SQLiteStatement(db: handle, sql: "SELECT COALESCE(MAX(rootpage), 0) FROM sqlite_master WHERE rootpage > 0") else { return 12 }
        if (try? stmt.step(db: handle)) == true { return max(1, stmt.columnInt(0)) }
        return 12
    }

    /// `PRAGMA wal_checkpoint(TRUNCATE)` with retries; falls back to PASSIVE so the WAL is at
    /// least checkpointed when TRUNCATE is busy. Returns true when TRUNCATE completed.
    @discardableResult
    func checkpointTruncateUnlocked() -> Bool {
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
    func reclaimSpaceUnlocked() {
        incrementalVacuumUnlocked()
        _ = checkpointTruncateUnlocked()
        _ = try? purgeOrphanAttachmentsUnlocked()
    }
}
