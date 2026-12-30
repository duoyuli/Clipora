import Testing
import Foundation
import SQLite3
@testable import CliporaCore

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Unit-level acceptance tests for RETENTION_SPEC §5/§6 (AC-R4–R18, R20–R27).
/// Every store uses an isolated temp data directory under CLIPORA_TEST_ROOT; all times are
/// controlled via explicit `now:` parameters (no wall-clock sleeps).
@Suite("Retention rules (AC-R: time, disk quota, reclaim, migration)")
struct RetentionTests {
    private static let day: TimeInterval = 86_400
    private let now = TestSupport.date(0)
    private let MB = Preferences.bytesPerMB

    // MARK: Helpers

    private func permissivePrefs() -> Preferences {
        var p = Preferences()
        p.retentionDays = 3650
        p.diskQuotaMB = 102400
        p.retentionSetup = .active
        return p
    }

    private func withStore(_ label: String, prefs: Preferences? = nil,
                           _ body: (SQLiteStore, AppPaths, URL) throws -> Void) throws {
        let tmp = TestSupport.makeTempPaths(label)
        defer { TestSupport.cleanup(tmp.dir) }
        let store = try SQLiteStore(paths: tmp.paths)
        defer { store.close() }
        if let prefs { try store.savePreferences(prefs) }
        try body(store, tmp.paths, tmp.dir)
    }

    private func setPrefs(_ store: SQLiteStore, days: Int, quotaMB: Int, setup: RetentionSetup = .active) throws {
        var p = try store.loadPreferences()
        p.retentionDays = days
        p.diskQuotaMB = quotaMB
        p.retentionSetup = setup
        p.isLegacyPayload = false
        try store.savePreferences(p)
    }

    private func textClip(_ text: String, at date: Date) -> CapturedClip {
        TestSupport.textCaptured(text, at: date)
    }

    @discardableResult
    private func saveText(_ store: SQLiteStore, _ text: String, at date: Date, sourceName: String = "TextEdit") throws -> ClipItem {
        let clip = TestSupport.textCaptured(text, sourceName: sourceName, bundle: "com.apple.TextEdit", at: date)
        return try store.save(clip, now: date).item
    }

    @discardableResult
    private func saveAttachment(_ store: SQLiteStore, hash: String, bytes: Int, at date: Date, fill: UInt8 = 0x41) throws -> ClipItem {
        let data = Data(repeating: fill, count: bytes)
        let clip = CapturedClip(kind: .image, title: "图片 \(hash)", plainText: "", previewText: "图片", sourceName: "预览",
                                sourceBundleID: "com.apple.Preview", createdAt: date, contentHash: hash,
                                byteSize: bytes, imageSize: PixelSize(width: 10, height: 10), characterCount: 0,
                                payloadData: data, payloadType: "public.png")
        return try store.save(clip, now: date).item
    }

    @discardableResult
    private func saveFileCard(_ store: SQLiteStore, hash: String, path: String, at date: Date) throws -> ClipItem {
        let name = (path as NSString).lastPathComponent
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
        let file = CapturedFile(path: path, name: name, isDirectory: false, sizeBytes: size, exists: true, typeDescription: "文件")
        let clip = CapturedClip(kind: .file, title: name, plainText: path, previewText: path, sourceName: "访达",
                                sourceBundleID: "com.apple.finder", createdAt: date, contentHash: hash,
                                byteSize: 0, files: [file], characterCount: 0)
        return try store.save(clip, now: date).item
    }

    private func attachmentURL(_ store: SQLiteStore, _ item: ClipItem) -> URL? {
        store.attachmentURL(for: item)
    }

    // Raw SQLite helpers (same style as SQLiteStoreTests; isolated temp DB only).
    private func sqliteScalarText(_ path: String, _ sql: String) -> String? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return nil }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) { return String(cString: c) }
        return nil
    }

    private func sqliteScalarInt(_ path: String, _ sql: String) -> Int {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return -1 }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return -1 }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW { return Int(sqlite3_column_int64(stmt, 0)) }
        return -1
    }

    private func sqliteExec(_ path: String, _ sql: String) {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else { return }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 5000)
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private func writeRawPreferences(dbPath: String, json: String) {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else { return }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 5000)
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "INSERT INTO prefs(key, value) VALUES('preferences', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", -1, &stmt, nil)
        sqlite3_bind_text(stmt, 1, json, -1, SQLITE_TRANSIENT)
        sqlite3_step(stmt)
        sqlite3_finalize(stmt)
    }

    private func updateRawColumn(dbPath: String, sql: String, itemID: String, value: String) {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else { return }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 5000)
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        sqlite3_bind_text(stmt, 1, value, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, itemID, -1, SQLITE_TRANSIENT)
        sqlite3_step(stmt)
        sqlite3_finalize(stmt)
    }

    private func legacyPrefsJSON(capacityValue: Any, overrides: [String: Any] = [:]) -> String {
        var dict: [String: Any] = [
            "alwaysPlainText": true,
            "directPaste": false,
            "launchAtStartup": false,
            "showMenuBarIcon": false,
            "soundEffects": false,
            "capacity": capacityValue,
            "ignorePasswords": false,
            "ignoreAutoGenerated": true,
            "excludeApps": [
                ["name": "TextEdit", "bundleID": "com.apple.TextEdit"],
                ["name": "草图", "bundleID": "com.bohemiancoding.sketch"]
            ],
            "activation": ["keyCode": 11, "meta": true, "shift": true, "alt": true, "ctrl": false],
            "quickModifier": "ctrl",
            "plainModifier": "alt",
            "pinModifier": "meta",
            "lastBoardID": "custom-board-1"
        ]
        for (k, v) in overrides { dict[k] = v }
        let data = try! JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private func jsonObject(_ raw: String) -> [String: Any] {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    private func rawPrefs(_ dbPath: String) -> String {
        sqliteScalarText(dbPath, "SELECT value FROM prefs WHERE key='preferences'") ?? ""
    }

    // MARK: AC-R4: more than 500 small texts are all kept (no item-count limit)

    @Test("AC-R4: 600 small texts are never auto-deleted under default 30 days / 2048 MB; 601st kept")
    func r4_moreThan500SmallTextsRetained() throws {
        try withStore("r4-600") { store, _, _ in
            let defaults = try store.loadPreferences()
            #expect(defaults.retentionDays == 30)
            #expect(defaults.diskQuotaMB == 2048)
            #expect(defaults.retentionSetup == .active)

            let board = try store.createBoard(name: "灵感", colorHex: "#FF6259")
            var pinnedID: String?
            var totalDeleted = 0
            for i in 1...600 {
                let date = now.addingTimeInterval(Double(i))
                let result = try store.save(TestSupport.textCaptured("小文本-\(i)", at: date), now: date)
                totalDeleted += result.cleanup.deletedCount
                if i == 1 {
                    pinnedID = result.item.id
                    _ = try store.pin(itemID: result.item.id, toBoard: board.id)
                }
                if i % 100 == 0 {
                    #expect(try store.itemCount() == i)
                }
            }
            #expect(totalDeleted == 0)
            #expect(try store.itemCount() == 600)
            #expect(try store.pinnedCount() == 1)
            #expect(try store.items(inBoard: board.id).count == 1)
            #expect(try store.item(id: pinnedID ?? "") != nil)
            let usage = try store.diskUsage()
            #expect(usage.totalBytes < Int64(defaults.diskQuotaMB) * MB)

            // 601st
            let lastDate = now.addingTimeInterval(601)
            let last = try store.save(TestSupport.textCaptured("小文本-601", at: lastDate), now: lastDate)
            #expect(last.cleanup.deletedCount == 0)
            #expect(try store.itemCount() == 601)
            #expect(try store.pinnedCount() == 1)
            #expect(try store.integrityCheck())
        }
    }

    // MARK: AC-R5: time rule alone

    @Test("AC-R5: only expired unpinned items are deleted (oldest first); pinned expired kept; attachments cleaned")
    func r5_timeRuleIndependent() throws {
        try withStore("r5-time", prefs: permissivePrefs()) { store, _, _ in
            let old1 = try saveAttachment(store, hash: "old-att-1", bytes: 2048, at: now.addingTimeInterval(-31 * Self.day - 3))
            let old2 = try saveText(store, "过期2", at: now.addingTimeInterval(-31 * Self.day - 2))
            let oldPinned = try saveAttachment(store, hash: "old-pinned", bytes: 2048, at: now.addingTimeInterval(-31 * Self.day - 1))
            let board = try store.createBoard(name: "保留", colorHex: "#63D44F")
            _ = try store.pin(itemID: oldPinned.id, toBoard: board.id)
            let fresh1 = try saveAttachment(store, hash: "fresh-att", bytes: 2048, at: now.addingTimeInterval(-1 * Self.day - 3))
            let fresh2 = try saveText(store, "新鲜2", at: now.addingTimeInterval(-1 * Self.day - 2))
            let fresh3 = try saveText(store, "新鲜3", at: now.addingTimeInterval(-1 * Self.day - 1))

            let oldAttURL = try #require(attachmentURL(store, old1))
            let pinnedAttURL = try #require(attachmentURL(store, oldPinned))
            let freshAttURL = try #require(attachmentURL(store, fresh1))
            #expect(FileManager.default.fileExists(atPath: oldAttURL.path))
            #expect(FileManager.default.fileExists(atPath: freshAttURL.path))

            try setPrefs(store, days: 30, quotaMB: 2048)
            let result = try store.enforceRetention(now: now, trigger: .startup)
            #expect(result.deletedExpired.map(\.id) == [old1.id, old2.id]) // created_at ascending
            #expect(result.deletedForSpace.isEmpty)
            #expect(result.deletedAttachments.contains(old1.attachmentFile ?? ""))
            #expect(result.cause == nil)
            #expect(result.didDelete)
            #expect(result.trigger == .startup)
            #expect(result.usageBefore > result.usageAfter)
            #expect(try store.item(id: old1.id) == nil)
            #expect(try store.item(id: old2.id) == nil)
            #expect(try store.item(id: oldPinned.id) != nil)
            #expect(try store.pinnedBoardIDs(forItem: oldPinned.id) == [board.id])
            #expect(try store.item(id: fresh1.id) != nil)
            #expect(try store.item(id: fresh2.id) != nil)
            #expect(try store.item(id: fresh3.id) != nil)
            #expect(try store.itemCount() == 4)
            #expect(!FileManager.default.fileExists(atPath: oldAttURL.path))
            #expect(FileManager.default.fileExists(atPath: pinnedAttURL.path))
            #expect(FileManager.default.fileExists(atPath: freshAttURL.path))
            let logLine = SQLiteStore.retentionLogLine(for: result)
            #expect(logLine.contains("trigger=startup"))
            #expect(logLine.contains("deletedExpired=2"))
            #expect(logLine.contains("deletedSpace=0"))
            #expect(logLine.hasPrefix("retention check "))
            #expect(logLine.contains("cause=none"))
        }
    }

    // MARK: AC-R6: boundary (strictly greater)

    @Test("AC-R6: exactly D days is kept; D days + 1 second is deleted; boundaries at D=1, D=30, D=3650; pinned kept")
    func r6_boundaryExactlyAtThreshold() throws {
        for days in [1, 30, 3650] {
            try withStore("r6-days-\(days)", prefs: permissivePrefs()) { store, _, _ in
                let threshold = Double(days) * Self.day
                let exact = try saveText(store, "exact-\(days)", at: now.addingTimeInterval(-threshold))
                let over = try saveText(store, "over-\(days)", at: now.addingTimeInterval(-threshold - 1))
                let pinnedOver = try saveText(store, "pinned-over-\(days)", at: now.addingTimeInterval(-threshold - 10))
                let board = try store.createBoard(name: "钉", colorHex: "#FF6259")
                _ = try store.pin(itemID: pinnedOver.id, toBoard: board.id)
                try setPrefs(store, days: days, quotaMB: 204800 / 2)
                let result = try store.enforceRetention(now: now, trigger: .periodic)
                #expect(result.deletedExpired.map(\.id) == [over.id])
                #expect(try store.item(id: exact.id) != nil)
                #expect(try store.item(id: over.id) == nil)
                #expect(try store.item(id: pinnedOver.id) != nil)
                #expect(try store.itemCount() == 2)
            }
        }
    }

    // MARK: AC-R7: dedupe refreshes created_at and protects the refreshed card

    @Test("AC-R7: re-copying identical content refreshes created_at, keeps id/pins/boards, protects it; stale B still deleted")
    func r7_dedupeRefreshesTime() throws {
        try withStore("r7-dedupe", prefs: permissivePrefs()) { store, _, _ in
            let board = try store.createBoard(name: "板", colorHex: "#2FB4FF")
            let oldDate = now.addingTimeInterval(-30 * Self.day - 3600)
            let clipA = TestSupport.textCaptured("重复复制的内容", sourceName: "TextEdit", bundle: "com.apple.TextEdit", at: oldDate)
            let a = try store.save(clipA, now: oldDate).item
            _ = try store.pin(itemID: a.id, toBoard: board.id)
            let b = try saveText(store, "马上过期的B", at: now.addingTimeInterval(-31 * Self.day))
            try setPrefs(store, days: 30, quotaMB: 2048)

            // Re-copy identical content at `now` from another app.
            let again = TestSupport.textCaptured("重复复制的内容", sourceName: "备忘录", bundle: "com.apple.Notes", at: now)
            let saved = try store.save(again, now: now)
            #expect(saved.didDeduplicate)
            #expect(saved.item.id == a.id)
            #expect(saved.item.createdAt == now)
            #expect(saved.item.sourceName == "备忘录")
            #expect(saved.item.sourceBundleID == "com.apple.Notes")
            #expect(saved.item.isPinned)
            #expect(saved.item.pinnedBoardIDs == [board.id])
            // B expired in this same save check; A (keepItemID) is protected by its refreshed time.
            #expect(saved.cleanup.deletedExpired.map(\.id) == [b.id])
            #expect(saved.cleanup.deletedForSpace.isEmpty)
            #expect(try store.item(id: b.id) == nil)
            #expect(try store.item(id: a.id) != nil)

            // Still alive shortly after, including exactly at the 30-day mark.
            let later = try store.enforceRetention(now: now.addingTimeInterval(900), trigger: .periodic)
            #expect(later.deletedExpired.isEmpty)
            let atMark = try store.enforceRetention(now: now.addingTimeInterval(30 * Self.day), trigger: .periodic)
            #expect(atMark.deletedExpired.isEmpty)
            #expect(try store.item(id: a.id) != nil)

            // At now + 30d + 1s it expires (unpinned semantics aside: it is still pinned, so unpin first).
            _ = try store.unpinAll(itemID: a.id)
            let expireCheck = try store.enforceRetention(now: now.addingTimeInterval(30 * Self.day + 1), trigger: .periodic)
            #expect(expireCheck.deletedExpired.map(\.id) == [a.id])
            #expect(try store.item(id: a.id) == nil)
        }
    }

    // MARK: AC-R8: space rule alone, oldest unpinned first

    @Test("AC-R8: space rule deletes oldest unpinned items until measured usage <= 1 MB; pinned & newest kept")
    func r8_spaceRuleIndependent() throws {
        try withStore("r8-space", prefs: permissivePrefs()) { store, paths, _ in
            let board = try store.createBoard(name: "钉", colorHex: "#FF6259")
            let kb = 1024
            var items: [ClipItem] = []
            for i in 0..<5 {
                let date = now.addingTimeInterval(-1 * Self.day + Double(i) * 10)
                let item = try saveAttachment(store, hash: "r8-\(i)", bytes: 290 * kb, at: date)
                items.append(item)
            }
            _ = try store.pin(itemID: items[2].id, toBoard: board.id)
            try setPrefs(store, days: 30, quotaMB: 1)
            let quota = Preferences.bytesPerMB
            let usageBefore = try store.diskUsage()
            #expect(usageBefore.totalBytes > quota)

            let result = try store.enforceRetention(now: now, trigger: .periodic)
            #expect(result.deletedExpired.isEmpty) // all cards are fresh: no time deletion
            #expect(result.deletedForSpace.map(\.id) == [items[0].id, items[1].id]) // created_at ascending
            #expect(result.cause == nil)
            #expect(result.usageAfter <= quota)
            #expect(result.usageAfter == (try store.diskUsage().totalBytes))
            #expect(result.deletedAttachments.count == 2)
            #expect(try store.item(id: items[0].id) == nil)
            #expect(try store.item(id: items[1].id) == nil)
            #expect(try store.item(id: items[2].id) != nil)
            #expect(try store.item(id: items[3].id) != nil)
            #expect(try store.item(id: items[4].id) != nil)
            #expect(try store.pinnedCount() == 1)
            // Attachments of deleted items are gone; kept ones remain.
            let gone0 = try #require(attachmentURL(store, items[0]))
            let gone1 = try #require(attachmentURL(store, items[1]))
            let kept2 = try #require(attachmentURL(store, items[2]))
            let kept4 = try #require(attachmentURL(store, items[4]))
            #expect(!FileManager.default.fileExists(atPath: gone0.path))
            #expect(!FileManager.default.fileExists(atPath: gone1.path))
            #expect(FileManager.default.fileExists(atPath: kept2.path))
            #expect(FileManager.default.fileExists(atPath: kept4.path))
            #expect(try store.integrityCheck())
            #expect(sqliteScalarInt(paths.databaseURL.path, "PRAGMA auto_vacuum") == 2)
            // No pinned/kept item was deleted.
            #expect(result.deletedForSpace.allSatisfy { !$0.isPinned })
        }
    }

    // MARK: AC-R9: disk usage accounting & exclusions

    @Test("AC-R9: diskUsage counts sqlite + wal + shm + attachments only; backups/unknown excluded and untouched")
    func r9_diskUsageAccounting() throws {
        try withStore("r9-usage", prefs: permissivePrefs()) { store, paths, dir in
            let att = try saveAttachment(store, hash: "r9-att", bytes: 120 * 1024, at: now.addingTimeInterval(-1 * Self.day))
            let fresh = try saveText(store, "新鲜", at: now.addingTimeInterval(-1 * Self.day + 1))
            let old = try saveAttachment(store, hash: "r9-old", bytes: 50 * 1024, at: now.addingTimeInterval(-31 * Self.day - 2))
            // Synthetic backups/ (3 MB) and unknown file (2 MB) in the data directory.
            let backupsDir = paths.backupsDirectory.appendingPathComponent("corrupt-test", isDirectory: true)
            try FileManager.default.createDirectory(at: backupsDir, withIntermediateDirectories: true)
            let backupFile = backupsDir.appendingPathComponent("paste.sqlite")
            try Data(repeating: 0x42, count: 3 * 1024 * 1024).write(to: backupFile)
            let unknownFile = dir.appendingPathComponent("unknown-foreign.bin")
            try Data(repeating: 0x43, count: 2 * 1024 * 1024).write(to: unknownFile)
            // Nested attachment directory file counts (recursive) — but purge would delete nested
            // orphan; only measure before any cleanup here.
            try setPrefs(store, days: 30, quotaMB: 2048)

            let usage = try store.diskUsage()
            func sizeOf(_ path: String) -> Int64 {
                guard FileManager.default.fileExists(atPath: path),
                      let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                      let number = attrs[.size] as? NSNumber else { return 0 }
                return number.int64Value
            }
            let dbSize = sizeOf(paths.databaseURL.path)
            let walURL = URL(fileURLWithPath: paths.databaseURL.path + "-wal")
            let shmURL = URL(fileURLWithPath: paths.databaseURL.path + "-shm")
            let walSize = sizeOf(walURL.path)
            let shmSize = sizeOf(shmURL.path)
            let attFiles = try FileManager.default.contentsOfDirectory(atPath: paths.attachmentsDirectory.path)
            let attSize = attFiles.reduce(Int64(0)) { sum, name in
                sum + sizeOf(paths.attachmentsDirectory.appendingPathComponent(name).path)
            }
            #expect(usage.databaseBytes == dbSize)
            #expect(usage.walBytes == walSize)
            #expect(usage.shmBytes == shmSize)
            #expect(usage.attachmentBytes == attSize)
            #expect(usage.totalBytes == dbSize + walSize + shmSize + attSize)
            #expect(usage.totalBytes < 3 * 1024 * 1024) // excludes backups (3MB) + unknown (2MB)
            #expect(usage.backupsBytes == 3 * 1024 * 1024)
            #expect(usage.attachmentBytes == 120 * 1024 + 50 * 1024)

            let backupsBefore = try FileManager.default.attributesOfItem(atPath: backupFile.path)
            let unknownBefore = try FileManager.default.attributesOfItem(atPath: unknownFile.path)

            let result = try store.enforceRetention(now: now, trigger: .periodic)
            #expect(result.deletedExpired.map(\.id) == [old.id])
            #expect(result.usageAfter < usage.totalBytes)
            #expect(try store.item(id: att.id) != nil)
            #expect(try store.item(id: fresh.id) != nil)
            let after = try store.diskUsage()
            #expect(after.attachmentBytes == usage.attachmentBytes - 50 * 1024)
            #expect(after.totalBytes == result.usageAfter)
            #expect(after.backupsBytes == 3 * 1024 * 1024)
            let backupsAfter = try FileManager.default.attributesOfItem(atPath: backupFile.path)
            let unknownAfter = try FileManager.default.attributesOfItem(atPath: unknownFile.path)
            #expect((backupsAfter[.size] as? NSNumber) == (backupsBefore[.size] as? NSNumber))
            #expect((backupsAfter[.modificationDate] as? Date) == (backupsBefore[.modificationDate] as? Date))
            #expect((unknownAfter[.size] as? NSNumber) == (unknownBefore[.size] as? NSNumber))
            #expect((unknownAfter[.modificationDate] as? Date) == (unknownBefore[.modificationDate] as? Date))
            #expect(FileManager.default.fileExists(atPath: backupFile.path))
            #expect(FileManager.default.fileExists(atPath: unknownFile.path))
        }
    }

    // MARK: AC-R10: reclaim space after deletions

    @Test("AC-R10: incremental_vacuum + wal_checkpoint(TRUNCATE) shrink DB below quota; integrity ok; auto_vacuum=2")
    func r10_reclaimAfterDelete() throws {
        try withStore("r10-reclaim", prefs: permissivePrefs()) { store, paths, _ in
            let textBody = String(repeating: "保留规则测试文本", count: 1200) // ~28 KB UTF-8 per text column
            var textItems: [ClipItem] = []
            for i in 0..<24 {
                let date = now.addingTimeInterval(-1 * Self.day + Double(i))
                textItems.append(try saveText(store, "T\(i)-\(textBody)", at: date))
            }
            var attachmentItems: [ClipItem] = []
            for i in 0..<3 {
                let date = now.addingTimeInterval(-1 * Self.day + 100 + Double(i))
                attachmentItems.append(try saveAttachment(store, hash: "r10-att-\(i)", bytes: 100 * 1024, at: date))
            }
            try setPrefs(store, days: 30, quotaMB: 1)
            let quota = Preferences.bytesPerMB
            let before = try store.diskUsage()
            #expect(before.totalBytes > quota)
            #expect(sqliteScalarInt(paths.databaseURL.path, "PRAGMA auto_vacuum") == 2)

            let result = try store.enforceRetention(now: now, trigger: .periodic)
            #expect(result.deletedExpired.isEmpty)
            #expect(!result.deletedForSpace.isEmpty)
            #expect(result.cause == nil)
            #expect(result.usageAfter <= quota)
            #expect(result.usageAfter == (try store.diskUsage().totalBytes))
            let after = try store.diskUsage()
            let dbBytesBefore = before.databaseBytes + before.walBytes
            let dbBytesAfter = after.databaseBytes + after.walBytes
            #expect(dbBytesAfter < dbBytesBefore) // actual SQLite file bytes shrank
            #expect(after.totalBytes < before.totalBytes)
            #expect(try store.integrityCheck())
            #expect(sqliteScalarInt(paths.databaseURL.path, "PRAGMA auto_vacuum") == 2)
            #expect(sqliteScalarInt(paths.databaseURL.path, "PRAGMA freelist_count") == 0)
            // Deleted items gone from SQLite rows; newest items/attachments retained.
            let remaining = try store.allItems()
            #expect(remaining.count == 27 - result.deletedForSpace.count)
            for item in attachmentItems {
                #expect(try store.item(id: item.id) != nil)
                let url = try #require(attachmentURL(store, item))
                #expect(FileManager.default.fileExists(atPath: url.path))
            }
            #expect(try store.diskUsage().attachmentBytes == 300 * 1024)
            _ = textItems
        }
    }

    @Test("AC-R10: pre-existing non-incremental database is upgraded once (auto_vacuum=2) without data loss")
    func r10_autoVacuumUpgrade() throws {
        let tmp = TestSupport.makeTempPaths("r10-upgrade")
        defer { TestSupport.cleanup(tmp.dir) }
        do {
            let store = try SQLiteStore(paths: tmp.paths)
            _ = try saveText(store, "升级保留", at: TestSupport.date(1))
            store.close()
        }
        // Downgrade the schema DB to auto_vacuum=0 (simulates a pre-1.1 database).
        sqliteExec(tmp.paths.databaseURL.path, "PRAGMA auto_vacuum = NONE; VACUUM;")
        #expect(sqliteScalarInt(tmp.paths.databaseURL.path, "PRAGMA auto_vacuum") == 0)
        let reopened = try SQLiteStore(paths: tmp.paths)
        defer { reopened.close() }
        #expect(sqliteScalarInt(tmp.paths.databaseURL.path, "PRAGMA auto_vacuum") == 2)
        #expect(try reopened.integrityCheck())
        #expect(try reopened.itemCount() == 1)
        #expect(try reopened.allItems().first?.plainText == "升级保留")
    }

    // MARK: AC-R11: combination and order

    @Test("AC-R11: expired set deleted first; space deletion only if still over quota; no duplicates; pinned kept")
    func r11_combinationOrder() throws {
        // Case 1: expired release is not enough → oldest fresh unpinned also deleted.
        try withStore("r11-combo-a", prefs: permissivePrefs()) { store, _, _ in
            let kb = 1024
            let board = try store.createBoard(name: "钉", colorHex: "#FF6259")
            let e1 = try saveAttachment(store, hash: "e1", bytes: 200 * kb, at: now.addingTimeInterval(-31 * Self.day - 5))
            let e2 = try saveAttachment(store, hash: "e2", bytes: 200 * kb, at: now.addingTimeInterval(-31 * Self.day - 4))
            let p = try saveAttachment(store, hash: "p", bytes: 200 * kb, at: now.addingTimeInterval(-31 * Self.day - 3))
            _ = try store.pin(itemID: p.id, toBoard: board.id)
            let n1 = try saveAttachment(store, hash: "n1", bytes: 550 * kb, at: now.addingTimeInterval(-1 * Self.day + 1))
            let n2 = try saveAttachment(store, hash: "n2", bytes: 550 * kb, at: now.addingTimeInterval(-1 * Self.day + 2))
            let p2 = try saveAttachment(store, hash: "p2", bytes: 100 * kb, at: now.addingTimeInterval(-1 * Self.day + 3))
            _ = try store.pin(itemID: p2.id, toBoard: board.id)
            try setPrefs(store, days: 30, quotaMB: 1)
            let quota = Preferences.bytesPerMB
            #expect(try store.diskUsage().totalBytes > quota)

            let result = try store.enforceRetention(now: now, trigger: .uiOpen)
            #expect(result.deletedExpired.map(\.id) == [e1.id, e2.id])
            #expect(result.deletedForSpace.map(\.id) == [n1.id])
            let allDeleted = result.deletedExpired + result.deletedForSpace
            #expect(Set(allDeleted.map(\.id)).count == allDeleted.count) // no duplicates
            #expect(result.usageAfter <= quota)
            #expect(result.cause == nil)
            #expect(try store.item(id: p.id) != nil)
            #expect(try store.item(id: p2.id) != nil)
            #expect(try store.item(id: n2.id) != nil)
            #expect(try store.item(id: n1.id) == nil)
            #expect(try store.itemCount() == 3)
            #expect(try store.items(inBoard: board.id).map(\.id) == [p.id, p2.id])
            for item in [e1, e2, n1] {
                let url = try #require(attachmentURL(store, item))
                #expect(!FileManager.default.fileExists(atPath: url.path))
            }
        }

        // Case 2: expired release alone brings usage under quota → no fresh item deleted.
        try withStore("r11-combo-b", prefs: permissivePrefs()) { store, _, _ in
            let kb = 1024
            let board = try store.createBoard(name: "钉", colorHex: "#2FB4FF")
            let e1 = try saveAttachment(store, hash: "be1", bytes: 400 * kb, at: now.addingTimeInterval(-31 * Self.day - 5))
            let e2 = try saveAttachment(store, hash: "be2", bytes: 400 * kb, at: now.addingTimeInterval(-31 * Self.day - 4))
            let pinned = try saveAttachment(store, hash: "bp", bytes: 50 * kb, at: now.addingTimeInterval(-1 * Self.day))
            _ = try store.pin(itemID: pinned.id, toBoard: board.id)
            let fresh = try saveAttachment(store, hash: "bn", bytes: 200 * kb, at: now.addingTimeInterval(-1 * Self.day + 1))
            try setPrefs(store, days: 30, quotaMB: 1)
            let quota = Preferences.bytesPerMB
            let before = try store.diskUsage().totalBytes
            #expect(before > quota) // 400+400+50+200 = 1050 KB + overhead
            let result = try store.enforceRetention(now: now, trigger: .uiOpen)
            #expect(result.deletedExpired.map(\.id) == [e1.id, e2.id])
            #expect(result.deletedForSpace.isEmpty) // expired release was enough
            #expect(result.cause == nil)
            #expect(result.usageAfter <= quota)
            #expect(try store.item(id: fresh.id) != nil)
            #expect(try store.item(id: pinned.id) != nil)
            #expect(try store.itemCount() == 2)
        }
    }

    // MARK: AC-R12: pinned counts toward usage and is never auto-deleted

    @Test("AC-R12: pinned large/old items are counted in diskUsage but never deleted; unpinned trimmed")
    func r12_pinnedCountedNeverDeleted() throws {
        try withStore("r12-pinned", prefs: permissivePrefs()) { store, _, _ in
            let kb = 1024
            let board = try store.createBoard(name: "钉", colorHex: "#63D44F")
            let oldPinned = try saveAttachment(store, hash: "r12-old-pinned", bytes: 600 * kb, at: now.addingTimeInterval(-40 * Self.day))
            let pinned2 = try saveAttachment(store, hash: "r12-pinned2", bytes: 200 * kb, at: now.addingTimeInterval(-1 * Self.day))
            _ = try store.pin(itemID: oldPinned.id, toBoard: board.id)
            _ = try store.pin(itemID: pinned2.id, toBoard: board.id)
            let unpinned = try saveAttachment(store, hash: "r12-unpinned", bytes: 400 * kb, at: now.addingTimeInterval(-1 * Self.day + 1))
            try setPrefs(store, days: 30, quotaMB: 1)
            let quota = Preferences.bytesPerMB
            let usageBefore = try store.diskUsage()
            #expect(usageBefore.attachmentBytes == (600 + 200 + 400) * Int64(kb))
            #expect(usageBefore.totalBytes > quota)

            let result = try store.enforceRetention(now: now, trigger: .periodic)
            #expect(result.deletedExpired.isEmpty) // old pinned never expires
            #expect(result.deletedForSpace.map(\.id) == [unpinned.id])
            #expect(result.cause == nil)
            #expect(result.usageAfter <= quota)
            #expect(try store.item(id: oldPinned.id) != nil)
            #expect(try store.item(id: pinned2.id) != nil)
            #expect(try store.pinnedCount() == 2)
            #expect(try store.pinnedBoardIDs(forItem: oldPinned.id) == [board.id])
            #expect(try store.items(inBoard: board.id).map(\.id) == [oldPinned.id, pinned2.id])
            let attOld = try #require(attachmentURL(store, oldPinned))
            let attP2 = try #require(attachmentURL(store, pinned2))
            let attU = try #require(attachmentURL(store, unpinned))
            #expect(FileManager.default.fileExists(atPath: attOld.path))
            #expect(FileManager.default.fileExists(atPath: attP2.path))
            #expect(!FileManager.default.fileExists(atPath: attU.path))
            #expect(try store.diskUsage().attachmentBytes == (600 + 200) * Int64(kb))
            #expect(try store.diskUsage().attachmentBytes >= 800 * Int64(kb)) // pinned included in usage
        }
    }

    // MARK: AC-R13: pinned itself over quota → no useless clearing

    @Test("AC-R13: pinned over quota keeps everything, old unpinned untouched, cause=protectedExceedsQuota; raising clears")
    func r13_pinnedExceedsQuotaNoUselessDeletion() throws {
        try withStore("r13-pinned-over", prefs: permissivePrefs()) { store, _, _ in
            let kb = 1024
            let board = try store.createBoard(name: "钉", colorHex: "#FF6259")
            let p1 = try saveAttachment(store, hash: "r13-p1", bytes: 650 * kb, at: now.addingTimeInterval(-2 * Self.day))
            let p2 = try saveAttachment(store, hash: "r13-p2", bytes: 650 * kb, at: now.addingTimeInterval(-2 * Self.day + 1))
            _ = try store.pin(itemID: p1.id, toBoard: board.id)
            _ = try store.pin(itemID: p2.id, toBoard: board.id)
            var oldUnpinned: [ClipItem] = []
            for i in 0..<5 {
                let date = now.addingTimeInterval(-1 * Self.day + Double(i))
                let item = try saveAttachment(store, hash: "r13-old-\(i)", bytes: 2 * kb, at: date)
                oldUnpinned.append(item)
                _ = try store.save(TestSupport.textCaptured("小文本补 \(i)", at: date.addingTimeInterval(0.1)), now: date.addingTimeInterval(0.1))
            }
            try setPrefs(store, days: 30, quotaMB: 1)
            let quota = Preferences.bytesPerMB
            #expect(try store.diskUsage().totalBytes > quota)

            // New 10 KB small card is saved (trigger .save, keepItemID = new card).
            let newDate = now.addingTimeInterval(5)
            let newClip = TestSupport.textCaptured("新捕获的小文本-10KB-\(String(repeating: "x", count: 10_000))", at: newDate)
            let saved = try store.save(newClip, now: newDate)
            #expect(saved.cleanup.deletedExpired.isEmpty)
            #expect(saved.cleanup.deletedForSpace.isEmpty)
            #expect(saved.cleanup.cause == .protectedExceedsQuota)
            #expect(saved.cleanup.wasSkipped == false)
            #expect(saved.cleanup.isOverQuota)
            #expect(saved.cleanup.usageAfter > quota)
            #expect(saved.cleanup.overLimitKey != nil)
            #expect(SQLiteStore.retentionLogLine(for: saved.cleanup).contains("cause=protectedExceedsQuota"))
            // ① pinned 100% retained ② 5 old unpinned untouched ③ new card saved ④ still > Q
            #expect(try store.pinnedCount() == 2)
            #expect(try store.items(inBoard: board.id).map(\.id) == [p1.id, p2.id])
            for item in oldUnpinned {
                #expect(try store.item(id: item.id) != nil)
                let url = try #require(attachmentURL(store, item))
                #expect(FileManager.default.fileExists(atPath: url.path))
            }
            #expect(try store.item(id: saved.item.id) != nil)
            #expect(try store.itemCount() == 13)
            let usageAfterSave = try store.diskUsage().totalBytes
            #expect(usageAfterSave > quota)

            // ⑥ three more periodic checks: no deletion, same over-limit state fingerprint.
            for _ in 0..<3 {
                let check = try store.enforceRetention(now: newDate, trigger: .periodic)
                #expect(check.deletedExpired.isEmpty)
                #expect(check.deletedForSpace.isEmpty)
                #expect(check.cause == .protectedExceedsQuota)
                #expect(check.overLimitKey == saved.cleanup.overLimitKey)
                #expect(try store.itemCount() == 13)
            }
            let usageBeforeRaise = try store.diskUsage().totalBytes
            #expect(usageBeforeRaise <= usageAfterSave + 4096)

            // ⑦ Raise quota to 2 MB: no deletion, state clears.
            let raised = try store.applyRetentionChange(to: RetentionLimits(retentionDays: 30, diskQuotaMB: 2), confirmed: false, now: newDate)
            guard case .applied(let raiseResult) = raised else {
                Issue.record("raising quota requires no confirmation")
                return
            }
            #expect(raiseResult.deletedCount == 0)
            #expect(raiseResult.cause == nil)
            #expect(try store.loadPreferences().diskQuotaMB == 2)
            #expect(try store.loadPreferences().retentionSetup == .active)
            let usageAfterRaise = try store.diskUsage().totalBytes
            #expect(usageAfterRaise <= 2 * MB)
            #expect(try store.itemCount() == 13)
            #expect(try store.pinnedCount() == 2)
        }
    }

    // MARK: AC-R14: single oversized card kept

    @Test("AC-R14: a single 1.5 MB card under 1 MB quota is kept with cause=itemExceedsQuota; timers never loop")
    func r14_singleOversizedCardKept() throws {
        try withStore("r14-oversized") { store, _, _ in
            try setPrefs(store, days: 30, quotaMB: 1) // empty history, default setup active
            let quota = Preferences.bytesPerMB
            let d1 = now.addingTimeInterval(-1 * Self.day)
            let bigClip = CapturedClip(kind: .image, title: "大图", plainText: "", previewText: "图片", sourceName: "预览",
                                       sourceBundleID: "com.apple.Preview", createdAt: d1, contentHash: "r14-big",
                                       byteSize: 1536 * 1024, imageSize: PixelSize(width: 100, height: 100), characterCount: 0,
                                       payloadData: Data(repeating: 0x5A, count: 1536 * 1024), payloadType: "public.png")
            let saved = try store.save(bigClip, now: d1)
            #expect(saved.cleanup.deletedExpired.isEmpty)
            #expect(saved.cleanup.deletedForSpace.isEmpty)
            #expect(saved.cleanup.cause == .itemExceedsQuota)
            #expect(saved.cleanup.oversizedItemIDs == [saved.item.id])
            #expect(saved.cleanup.oversizedItemBytes > quota)
            #expect(saved.cleanup.usageAfter > quota)
            #expect(try store.itemCount() == 1)
            #expect(try store.item(id: saved.item.id) != nil)
            let bigURL = try #require(attachmentURL(store, saved.item))
            #expect(FileManager.default.fileExists(atPath: bigURL.path))

            // periodic / startup / uiOpen multiple times: card kept, no deletion, same fingerprint.
            for trigger in [RetentionTrigger.periodic, .startup, .uiOpen, .periodic] {
                let check = try store.enforceRetention(now: now, trigger: trigger)
                #expect(check.deletedExpired.isEmpty)
                #expect(check.deletedForSpace.isEmpty)
                #expect(check.cause == .itemExceedsQuota)
                #expect(check.oversizedItemIDs == [saved.item.id])
                #expect(check.overLimitKey == saved.cleanup.overLimitKey)
                #expect(try store.itemCount() == 1)
                #expect(try store.item(id: saved.item.id) != nil)
            }

            // Saving another 10 KB small card: both kept, nothing deleted.
            let small = try store.save(TestSupport.textCaptured("小卡-\(String(repeating: "y", count: 10_000))", at: now), now: now)
            #expect(small.cleanup.deletedExpired.isEmpty)
            #expect(small.cleanup.deletedForSpace.isEmpty)
            #expect(small.cleanup.cause == .itemExceedsQuota)
            #expect(try store.itemCount() == 2)
            #expect(try store.item(id: saved.item.id) != nil)
            #expect(try store.item(id: small.item.id) != nil)

            // User manually deletes the oversized card → next check converges, warning clears.
            let snapshot = try #require(try store.deleteItem(id: saved.item.id, now: now))
            try store.finalizeDelete(snapshot)
            #expect(!FileManager.default.fileExists(atPath: bigURL.path))
            let after = try store.enforceRetention(now: now, trigger: .periodic)
            #expect(after.cause == nil)
            #expect(after.deletedForSpace.isEmpty)
            #expect(after.deletedExpired.isEmpty)
            #expect(after.usageAfter <= quota)
            #expect(try store.itemCount() == 1)
            #expect(try store.item(id: small.item.id) != nil)
        }
    }

    // MARK: AC-R15: pinned + new over limit; variant where protected fits

    @Test("AC-R15: pinned + new card over quota deletes none of the old unpinned (protectedExceedsQuota); variant deletes 2 oldest")
    func r15_pinnedPlusNewOverLimit() throws {
        // Case 1: protected set (pinned 900 KB + new 300 KB) > 1 MB → old unpinned untouched.
        try withStore("r15-over", prefs: permissivePrefs()) { store, _, _ in
            let kb = 1024
            let board = try store.createBoard(name: "钉", colorHex: "#FF6259")
            let pinned = try saveAttachment(store, hash: "r15-pinned", bytes: 900 * kb, at: now.addingTimeInterval(-2 * Self.day))
            _ = try store.pin(itemID: pinned.id, toBoard: board.id)
            var oldItems: [ClipItem] = []
            for i in 0..<3 {
                let date = now.addingTimeInterval(-1 * Self.day + Double(i))
                oldItems.append(try saveAttachment(store, hash: "r15-old-\(i)", bytes: 50 * kb, at: date))
            }
            try setPrefs(store, days: 30, quotaMB: 1)

            let newDate = now.addingTimeInterval(10)
            let newClip = CapturedClip(kind: .image, title: "新图", plainText: "", previewText: "图片", sourceName: "预览",
                                       sourceBundleID: "com.apple.Preview", createdAt: newDate, contentHash: "r15-new",
                                       byteSize: 300 * kb, imageSize: PixelSize(width: 10, height: 10), characterCount: 0,
                                       payloadData: Data(repeating: 0x66, count: 300 * kb), payloadType: "public.png")
            let saved = try store.save(newClip, now: newDate)
            #expect(saved.cleanup.deletedExpired.isEmpty)
            #expect(saved.cleanup.deletedForSpace.isEmpty)
            #expect(saved.cleanup.cause == .protectedExceedsQuota)
            #expect(saved.cleanup.protectedBytes > Preferences.bytesPerMB - 400 * Int64(kb))
            #expect(saved.cleanup.overLimitKey?.hasPrefix("protectedExceedsQuota|") == true)
            #expect(SQLiteStore.retentionLogLine(for: saved.cleanup).contains("cause=protectedExceedsQuota"))
            // All 3 old unpinned untouched, new kept, pinned kept.
            for item in oldItems {
                #expect(try store.item(id: item.id) != nil)
                let url = try #require(attachmentURL(store, item))
                #expect(FileManager.default.fileExists(atPath: url.path))
            }
            #expect(try store.item(id: pinned.id) != nil)
            #expect(try store.item(id: saved.item.id) != nil)
            #expect(try store.itemCount() == 5)
            #expect(try store.pinnedCount() == 1)
            // Once the one-shot keepItemID is no longer protected, a later periodic check
            // converges in a single bounded pass (never loops, never deletes pinned items).
            let again = try store.enforceRetention(now: newDate, trigger: .periodic)
            #expect(again.deletedExpired.isEmpty)
            #expect(again.deletedForSpace.allSatisfy { !$0.isPinned })
            #expect(again.cause == nil)
            #expect(again.usageAfter <= Preferences.bytesPerMB)
            #expect(try store.item(id: pinned.id) != nil)
            let third = try store.enforceRetention(now: newDate, trigger: .periodic)
            #expect(third.deletedCount == 0)
            #expect(third.cause == nil)
            #expect(try store.itemCount() == 1) // only the pinned item remains
        }

        // Case 2: pinned 400 KB + new 100 KB + 3 old 300 KB each → protected fits, delete oldest 2.
        try withStore("r15-fits", prefs: permissivePrefs()) { store, _, _ in
            let kb = 1024
            let board = try store.createBoard(name: "钉", colorHex: "#2FB4FF")
            let pinned = try saveAttachment(store, hash: "r15v-pinned", bytes: 400 * kb, at: now.addingTimeInterval(-2 * Self.day))
            _ = try store.pin(itemID: pinned.id, toBoard: board.id)
            var oldItems: [ClipItem] = []
            for i in 0..<3 {
                let date = now.addingTimeInterval(-1 * Self.day + Double(i))
                oldItems.append(try saveAttachment(store, hash: "r15v-old-\(i)", bytes: 300 * kb, at: date))
            }
            try setPrefs(store, days: 30, quotaMB: 1)
            let quota = Preferences.bytesPerMB

            let newDate = now.addingTimeInterval(10)
            let newClip = CapturedClip(kind: .image, title: "新图", plainText: "", previewText: "图片", sourceName: "预览",
                                       sourceBundleID: "com.apple.Preview", createdAt: newDate, contentHash: "r15v-new",
                                       byteSize: 100 * kb, imageSize: PixelSize(width: 10, height: 10), characterCount: 0,
                                       payloadData: Data(repeating: 0x77, count: 100 * kb), payloadType: "public.png")
            let saved = try store.save(newClip, now: newDate)
            #expect(saved.cleanup.deletedExpired.isEmpty)
            #expect(saved.cleanup.deletedForSpace.map(\.id) == [oldItems[0].id, oldItems[1].id])
            #expect(saved.cleanup.cause == nil)
            #expect(saved.cleanup.usageAfter <= quota)
            #expect(try store.item(id: pinned.id) != nil)
            #expect(try store.item(id: saved.item.id) != nil) // new card retained
            #expect(try store.item(id: oldItems[0].id) == nil)
            #expect(try store.item(id: oldItems[1].id) == nil)
            #expect(try store.item(id: oldItems[2].id) != nil)
            #expect(try store.itemCount() == 3)
            #expect(try store.pinnedCount() == 1)
        }
    }

    // MARK: AC-R16: attachments, source files and path validation

    @Test("AC-R16: deleted attachments vanish; source files untouched; dirty attachment paths/symlinks rejected")
    func r16_attachmentsAndSourceFiles() throws {
        let sourceDir = TestSupport.makeTempDirectory("r16-sources")
        defer { TestSupport.cleanup(sourceDir) }
        let sourceFile = sourceDir.appendingPathComponent("用户原始文档.txt")
        let sourceBytes = Data("用户源文件内容-绝不删除".utf8)
        try sourceBytes.write(to: sourceFile)
        let sourceAttrs = try FileManager.default.attributesOfItem(atPath: sourceFile.path)
        let sourceMtime = sourceAttrs[.modificationDate] as? Date

        try withStore("r16-safety", prefs: permissivePrefs()) { store, paths, dir in
            // ④ file card creates no attachment and counts 0 attachment bytes.
            let fileCard = try saveFileCard(store, hash: "r16-file", path: sourceFile.path, at: now.addingTimeInterval(-31 * Self.day))
            #expect(fileCard.attachmentFile == nil)
            let attDirEntries = try FileManager.default.contentsOfDirectory(atPath: paths.attachmentsDirectory.path)
            #expect(attDirEntries.isEmpty)
            #expect(try store.diskUsage().attachmentBytes == 0)

            // ① / ② expiry deletes file card + old attachment; attachment file disappears, source stays.
            let oldImage = try saveAttachment(store, hash: "r16-old-image", bytes: 4096, at: now.addingTimeInterval(-31 * Self.day + 5))
            let oldImageURL = try #require(attachmentURL(store, oldImage))
            #expect(FileManager.default.fileExists(atPath: oldImageURL.path))
            try setPrefs(store, days: 30, quotaMB: 2048)
            let expired = try store.enforceRetention(now: now, trigger: .periodic)
            #expect(Set(expired.deletedExpired.map(\.id)) == Set([fileCard.id, oldImage.id]))
            #expect(!FileManager.default.fileExists(atPath: oldImageURL.path))
            #expect(try store.item(id: fileCard.id) == nil)
            #expect(try store.item(id: oldImage.id) == nil)
            #expect(try store.diskUsage().attachmentBytes == 0)
            #expect((try Data(contentsOf: sourceFile)) == sourceBytes)
            let afterAttrs = try FileManager.default.attributesOfItem(atPath: sourceFile.path)
            #expect(afterAttrs[.size] as? NSNumber == sourceAttrs[.size] as? NSNumber)
            #expect((afterAttrs[.modificationDate] as? Date) == sourceMtime)

            // ③ path validation via raw malicious attachment_file values.
            let victim = dir.appendingPathComponent("victim.txt")
            let victimBytes = Data("victim-outside-attachments".utf8)
            try victimBytes.write(to: victim)

            // (a) relative path escape "../victim.txt"
            let bItem = try saveAttachment(store, hash: "r16-b", bytes: 1024, at: now.addingTimeInterval(-1 * Self.day))
            updateRawColumn(dbPath: paths.databaseURL.path,
                            sql: "UPDATE items SET attachment_file = ? WHERE id = ?",
                            itemID: bItem.id, value: "../victim.txt")
            // (b) absolute path to a source file (external target)
            let externalTarget = sourceDir.appendingPathComponent("external-target.txt")
            let externalBytes = Data("external-target-content".utf8)
            try externalBytes.write(to: externalTarget)
            let dItem = try saveAttachment(store, hash: "r16-d", bytes: 1024, at: now.addingTimeInterval(-1 * Self.day + 1))
            let dOriginalURL = try #require(attachmentURL(store, dItem))
            updateRawColumn(dbPath: paths.databaseURL.path,
                            sql: "UPDATE items SET attachment_file = ? WHERE id = ?",
                            itemID: dItem.id, value: externalTarget.path)
            // (c) symlink inside attachments/ pointing outside
            let cItem = try saveAttachment(store, hash: "r16-c", bytes: 1024, at: now.addingTimeInterval(-1 * Self.day + 2))
            let cURL = try #require(attachmentURL(store, cItem))
            try FileManager.default.removeItem(at: cURL)
            try FileManager.default.createSymbolicLink(at: cURL, withDestinationURL: externalTarget)
            var isLink: ObjCBool = false
            #expect(FileManager.default.fileExists(atPath: cURL.path, isDirectory: &isLink))
            #expect(isLink.boolValue == false)
            let cIsSymlink = (try? FileManager.default.attributesOfItem(atPath: cURL.path)[.type] as? FileAttributeType) == .typeSymbolicLink
            #expect(cIsSymlink)

            // Expire b, c, d with D=1 at now + 1 second (they were created at now - 1 day).
            try setPrefs(store, days: 1, quotaMB: 2048)
            let dirty = try store.enforceRetention(now: now.addingTimeInterval(10), trigger: .periodic)
            #expect(Set(dirty.deletedExpired.map(\.id)) == Set([bItem.id, cItem.id, dItem.id]))
            // Victim, external target and symlink target are all still intact.
            #expect(try Data(contentsOf: victim) == victimBytes)
            #expect(try Data(contentsOf: externalTarget) == externalBytes)
            #expect(FileManager.default.fileExists(atPath: cURL.path))
            #expect(try Data(contentsOf: cURL) == externalBytes)
            // Original attachment of d became an orphan and was purged; symlink is left untouched.
            #expect(!FileManager.default.fileExists(atPath: dOriginalURL.path))
            // attachmentURL(for:) rejects unsafe names.
            var crafted = bItem
            for bad in ["../victim.txt", "sub/x.png", "/etc/passwd", "..", "", "a\\b"] {
                crafted.attachmentFile = bad
                #expect(store.attachmentURL(for: crafted) == nil)
            }
            crafted.attachmentFile = "safe.png"
            #expect(store.attachmentURL(for: crafted)?.lastPathComponent == "safe.png")

            // No orphan regular attachment files remain (only the malicious symlink is skipped).
            let entries = try FileManager.default.contentsOfDirectory(atPath: paths.attachmentsDirectory.path)
            let regularFiles = entries.filter { name in
                let type = (try? FileManager.default.attributesOfItem(atPath: paths.attachmentsDirectory.appendingPathComponent(name).path)[.type] as? FileAttributeType) ?? nil
                return type == .typeRegular
            }
            #expect(regularFiles.isEmpty)
            _ = try store.purgeOrphanAttachments()
            #expect(FileManager.default.fileExists(atPath: externalTarget.path))
            #expect(try Data(contentsOf: externalTarget) == externalBytes)
            // Source file still byte-identical after all cleanup.
            #expect(try Data(contentsOf: sourceFile) == sourceBytes)
        }
    }

    // MARK: AC-R17: controlled clock / periodic trigger semantics (unit layer)

    @Test("AC-R17: enforceRetention(now:) honors thresholds for periodic triggers; log line has trigger=periodic")
    func r17_controlledClockPeriodic() throws {
        try withStore("r17-clock", prefs: permissivePrefs()) { store, _, _ in
            let board = try store.createBoard(name: "钉", colorHex: "#FF6259")
            let candidate = try saveAttachment(store, hash: "r17-candidate", bytes: 2048, at: now.addingTimeInterval(-29 * Self.day))
            let pinnedOld = try saveText(store, "钉起很久", at: now.addingTimeInterval(-40 * Self.day))
            _ = try store.pin(itemID: pinnedOld.id, toBoard: board.id)
            try setPrefs(store, days: 30, quotaMB: 2048)

            let keep1 = try store.enforceRetention(now: now, trigger: .periodic)
            #expect(keep1.trigger == .periodic)
            #expect(keep1.deletedExpired.isEmpty)
            #expect(keep1.cause == nil)
            #expect(try store.item(id: candidate.id) != nil)

            // age == 30 days exactly → kept.
            let keep2 = try store.enforceRetention(now: now.addingTimeInterval(1 * Self.day), trigger: .periodic)
            #expect(keep2.deletedExpired.isEmpty)
            #expect(try store.item(id: candidate.id) != nil)

            // 30 days + 1 second → deleted, log line matches §5.5 format.
            let deleted = try store.enforceRetention(now: now.addingTimeInterval(1 * Self.day + 1), trigger: .periodic)
            #expect(deleted.deletedExpired.map(\.id) == [candidate.id])
            #expect(deleted.trigger == .periodic)
            #expect(try store.item(id: candidate.id) == nil)
            #expect(try store.item(id: pinnedOld.id) != nil) // pinned never expires
            let line = SQLiteStore.retentionLogLine(for: deleted)
            #expect(line.hasPrefix("retention check trigger=periodic deletedExpired=1 deletedSpace=0 usage="))
            #expect(line.hasSuffix(" quota=\(2048 * MB) cause=none"))
            #expect(try store.diskUsage().attachmentBytes == 0)
        }
    }

    // MARK: AC-R18: startup & restart persistence (store layer)

    @Test("AC-R18: limits persist across reopen; startup check cleans expired + over-quota; second restart no-op")
    func r18_restartPersistenceAndStartup() throws {
        let tmp = TestSupport.makeTempPaths("r18-restart")
        defer { TestSupport.cleanup(tmp.dir) }
        let kb = 1024
        var oldURL: URL?
        var f1URL: URL?
        var pinnedURL: URL?
        do {
            let store = try SQLiteStore(paths: tmp.paths)
            try store.savePreferences(permissivePrefs())
            let old = try saveAttachment(store, hash: "r18-old", bytes: 200 * kb, at: now.addingTimeInterval(-8 * Self.day))
            let f1 = try saveAttachment(store, hash: "r18-f1", bytes: 400 * kb, at: now.addingTimeInterval(-1 * Self.day + 1))
            let f2 = try saveAttachment(store, hash: "r18-f2", bytes: 400 * kb, at: now.addingTimeInterval(-1 * Self.day + 2))
            let pinned = try saveAttachment(store, hash: "r18-pinned", bytes: 300 * kb, at: now.addingTimeInterval(-1 * Self.day + 3))
            let board = try store.createBoard(name: "钉", colorHex: "#FF6259")
            _ = try store.pin(itemID: pinned.id, toBoard: board.id)
            oldURL = attachmentURL(store, old)
            f1URL = attachmentURL(store, f1)
            pinnedURL = attachmentURL(store, pinned)
            _ = f2
            try setPrefs(store, days: 7, quotaMB: 1)
            store.close()
        }
        // First restart: startup trigger cleans and limits persist (not defaults).
        do {
            let store = try SQLiteStore(paths: tmp.paths)
            let prefs = try store.loadPreferences()
            #expect(prefs.retentionDays == 7)
            #expect(prefs.diskQuotaMB == 1)
            #expect(prefs.retentionSetup == .active)
            let raw = rawPrefs(tmp.paths.databaseURL.path)
            #expect(raw.contains("\"retentionDays\":7"))
            #expect(!raw.contains("capacity"))
            let quota = Preferences.bytesPerMB
            #expect(try store.diskUsage().totalBytes > quota)
            let startup = try store.enforceRetention(now: now, trigger: .startup)
            #expect(startup.deletedExpired.count == 1)
            #expect(startup.deletedForSpace.count == 1)
            #expect(startup.cause == nil)
            #expect(startup.usageAfter <= quota)
            #expect(SQLiteStore.retentionLogLine(for: startup).contains("trigger=startup"))
            #expect(SQLiteStore.retentionLogLine(for: startup).contains("deletedExpired=1 deletedSpace=1"))
            #expect(!FileManager.default.fileExists(atPath: oldURL?.path ?? ""))
            #expect(!FileManager.default.fileExists(atPath: f1URL?.path ?? ""))
            #expect(FileManager.default.fileExists(atPath: pinnedURL?.path ?? ""))
            #expect(try store.pinnedCount() == 1)
            #expect(try store.integrityCheck())
            store.close()
        }
        // Second restart: still 7 days / 1 MB active; startup deletes nothing new; no fallback to defaults.
        do {
            let store = try SQLiteStore(paths: tmp.paths)
            let prefs = try store.loadPreferences()
            #expect(prefs.retentionDays == 7)
            #expect(prefs.diskQuotaMB == 1)
            #expect(prefs.retentionSetup == .active)
            let countBefore = try store.itemCount()
            let second = try store.enforceRetention(now: now, trigger: .startup)
            #expect(second.deletedCount == 0)
            #expect(second.cause == nil)
            #expect(try store.itemCount() == countBefore)
            #expect(try store.diskUsage().totalBytes <= Preferences.bytesPerMB)
            #expect(try store.integrityCheck())
            store.close()
        }
    }

    // MARK: AC-R20: lowering retention days — preview, cancel, confirm

    @Test("AC-R20: lowering days previews 2 expired unpinned; cancel changes nothing; confirm deletes exactly those")
    func r20_lowerDaysPreviewConfirmCancel() throws {
        try withStore("r20-days", prefs: permissivePrefs()) { store, _, _ in
            let board = try store.createBoard(name: "钉", colorHex: "#FF6259")
            let pinOld1 = try saveText(store, "钉起旧1", at: now.addingTimeInterval(-10 * Self.day))
            let pinOld2 = try saveText(store, "钉起旧2", at: now.addingTimeInterval(-9 * Self.day))
            let pinFresh = try saveText(store, "钉起新", at: now.addingTimeInterval(-1 * Self.day))
            for id in [pinOld1.id, pinOld2.id, pinFresh.id] { _ = try store.pin(itemID: id, toBoard: board.id) }
            let uOld1 = try saveAttachment(store, hash: "r20-u1", bytes: 4096, at: now.addingTimeInterval(-8 * Self.day))
            let uOld2 = try saveText(store, "未钉起旧2", at: now.addingTimeInterval(-7 * Self.day - 3600))
            let f1 = try saveText(store, "新1", at: now.addingTimeInterval(-1 * Self.day + 1))
            let f2 = try saveText(store, "新2", at: now.addingTimeInterval(-1 * Self.day + 2))
            let f3 = try saveText(store, "新3", at: now.addingTimeInterval(-1 * Self.day + 3))
            try setPrefs(store, days: 30, quotaMB: 2048)
            try store.updatePreferences { $0.selectedItemID = uOld1.id }

            let uOld1URL = try #require(attachmentURL(store, uOld1))
            let usageBefore = try store.diskUsage().totalBytes
            let newLimits = RetentionLimits(retentionDays: 7, diskQuotaMB: 2048)
            let plan = try store.planRetentionChange(to: newLimits, now: now)
            #expect(plan.oldLimits == RetentionLimits(retentionDays: 30, diskQuotaMB: 2048))
            #expect(plan.newLimits == newLimits)
            #expect(plan.totalCount == 8)
            #expect(plan.pinnedCount == 3)
            #expect(plan.protectedCount == 3)
            #expect(plan.expiredItems.map(\.id) == [uOld1.id, uOld2.id])
            #expect(plan.overQuotaItems.isEmpty)
            #expect(plan.itemsToDelete.map(\.id) == [uOld1.id, uOld2.id])
            #expect(plan.keptCount == 6)
            #expect(plan.requiresConfirmation)
            #expect(!plan.protectedExceedsQuota)
            #expect(plan.estimatedFreedBytes >= 4096)
            #expect(plan.estimatedUsageAfter <= plan.usageNow)
            #expect(plan.estimatedUsageAfter < plan.usageNow)
            // Plan does not mutate anything.
            #expect(try store.itemCount() == 8)
            #expect(try store.loadPreferences().retentionDays == 30)

            // Cancel: confirmationRequired, nothing changed.
            let cancelled = try store.applyRetentionChange(to: newLimits, confirmed: false, now: now)
            guard case .confirmationRequired(let shown) = cancelled else {
                Issue.record("expected confirmationRequired")
                return
            }
            #expect(shown.itemsToDelete.map(\.id) == [uOld1.id, uOld2.id])
            let prefsAfterCancel = try store.loadPreferences()
            #expect(prefsAfterCancel.retentionDays == 30)
            #expect(prefsAfterCancel.diskQuotaMB == 2048)
            #expect(prefsAfterCancel.selectedItemID == uOld1.id)
            #expect(try store.itemCount() == 8)
            #expect(FileManager.default.fileExists(atPath: uOld1URL.path))
            #expect(try store.diskUsage().totalBytes == usageBefore)

            // Confirm: exactly 2 expired unpinned deleted; pinned + fresh kept; attachment removed; selection cleared.
            let applied = try store.applyRetentionChange(to: newLimits, confirmed: true, now: now)
            guard case .applied(let result) = applied else {
                Issue.record("expected applied")
                return
            }
            #expect(result.trigger == .settings)
            #expect(result.deletedExpired.map(\.id) == [uOld1.id, uOld2.id])
            #expect(result.deletedForSpace.isEmpty)
            #expect(result.deletedCount == 2)
            #expect(result.freedBytes > 0)
            #expect(result.usageAfter < usageBefore)
            #expect(!FileManager.default.fileExists(atPath: uOld1URL.path))
            let prefsAfter = try store.loadPreferences()
            #expect(prefsAfter.retentionDays == 7)
            #expect(prefsAfter.diskQuotaMB == 2048)
            #expect(prefsAfter.retentionSetup == .active)
            #expect(prefsAfter.selectedItemID == nil)
            #expect(try store.itemCount() == 6)
            #expect(try store.pinnedCount() == 3)
            #expect(try store.items(inBoard: board.id).count == 3)
            for kept in [pinOld1, pinOld2, pinFresh, f1, f2, f3] {
                #expect(try store.item(id: kept.id) != nil)
            }
            #expect(try store.item(id: uOld1.id) == nil)
            #expect(try store.item(id: uOld2.id) == nil)
        }
    }

    // MARK: AC-R21: lowering quota — preview/cancel/confirm; raising immediately

    @Test("AC-R21: lowering quota to 1 MB confirms; cancel keeps 2048 & 4 cards; confirm trims oldest to <= 1 MB; raise no-confirm")
    func r21_lowerQuotaPreviewConfirmRaise() throws {
        try withStore("r21-quota", prefs: permissivePrefs()) { store, _, _ in
            let kb = 1024
            let board = try store.createBoard(name: "钉", colorHex: "#FF6259")
            let u1 = try saveAttachment(store, hash: "r21-u1", bytes: 400 * kb, at: now.addingTimeInterval(-1 * Self.day + 1))
            let u2 = try saveAttachment(store, hash: "r21-u2", bytes: 400 * kb, at: now.addingTimeInterval(-1 * Self.day + 2))
            let u3 = try saveAttachment(store, hash: "r21-u3", bytes: 400 * kb, at: now.addingTimeInterval(-1 * Self.day + 3))
            let pinned = try saveAttachment(store, hash: "r21-pinned", bytes: 100 * kb, at: now.addingTimeInterval(-1 * Self.day + 4))
            _ = try store.pin(itemID: pinned.id, toBoard: board.id)
            try setPrefs(store, days: 30, quotaMB: 2048)
            let quota = Preferences.bytesPerMB
            let usageBefore = try store.diskUsage().totalBytes

            let newLimits = RetentionLimits(retentionDays: 30, diskQuotaMB: 1)
            let plan = try store.planRetentionChange(to: newLimits, now: now)
            #expect(plan.oldLimits.diskQuotaMB == 2048)
            #expect(plan.newLimits.diskQuotaMB == 1)
            #expect(plan.expiredItems.isEmpty)
            #expect(plan.requiresConfirmation)
            #expect(!plan.itemsToDelete.isEmpty)
            #expect(plan.itemsToDelete.first?.id == u1.id) // oldest unpinned
            #expect(plan.itemsToDelete.allSatisfy { !$0.isPinned })
            #expect(plan.pinnedCount == 1)
            #expect(plan.estimatedFreedBytes >= 400 * Int64(kb))
            #expect(plan.estimatedUsageAfter < plan.usageNow)

            // Cancel: prefs stay 2048, 4 cards + attachments intact, usage unchanged.
            let cancel = try store.applyRetentionChange(to: newLimits, confirmed: false, now: now)
            guard case .confirmationRequired(let shown) = cancel else {
                Issue.record("expected confirmation")
                return
            }
            #expect(shown.itemsToDelete.first?.id == u1.id)
            #expect(try store.loadPreferences().diskQuotaMB == 2048)
            #expect(try store.itemCount() == 4)
            #expect(try store.diskUsage().totalBytes == usageBefore)
            for item in [u1, u2, u3, pinned] {
                let url = try #require(attachmentURL(store, item))
                #expect(FileManager.default.fileExists(atPath: url.path))
            }

            // Confirm: actual deletion converges to <= 1 MB, pinned + newer items kept.
            let confirm = try store.applyRetentionChange(to: newLimits, confirmed: true, now: now)
            guard case .applied(let result) = confirm else {
                Issue.record("expected applied")
                return
            }
            #expect(!result.deletedForSpace.isEmpty)
            #expect(result.deletedExpired.isEmpty)
            #expect(result.cause == nil)
            #expect(result.usageAfter <= quota)
            #expect(result.usageAfter == (try store.diskUsage().totalBytes))
            let deletedIDs = result.deletedForSpace.map(\.id)
            let ordering = [u1.id, u2.id, u3.id]
            #expect(deletedIDs == Array(ordering.prefix(deletedIDs.count))) // oldest-first prefix
            #expect(deletedIDs.contains(u1.id))
            #expect(try store.loadPreferences().diskQuotaMB == 1)
            #expect(try store.loadPreferences().retentionDays == 30)
            #expect(try store.loadPreferences().retentionSetup == .active)
            #expect(try store.item(id: pinned.id) != nil)
            #expect(try store.items(inBoard: board.id).map(\.id) == [pinned.id])
            let remainingIDs = [u1.id, u2.id, u3.id].filter { !deletedIDs.contains($0) }
            for id in remainingIDs { #expect(try store.item(id: id) != nil) }
            #expect(try store.itemCount() == 1 + remainingIDs.count)
            for item in [u1, u2, u3] where deletedIDs.contains(item.id) {
                let url = try #require(attachmentURL(store, item))
                #expect(!FileManager.default.fileExists(atPath: url.path))
            }

            // Raise to 2 GB: plan empty, applied immediately with no deletion and no confirmation.
            let countBeforeRaise = try store.itemCount()
            let raiseLimits = RetentionLimits(retentionDays: 30, diskQuotaMB: 2048)
            let raisePlan = try store.planRetentionChange(to: raiseLimits, now: now)
            #expect(!raisePlan.requiresConfirmation)
            #expect(raisePlan.itemsToDelete.isEmpty)
            let raised = try store.applyRetentionChange(to: raiseLimits, confirmed: false, now: now)
            guard case .applied(let raiseResult) = raised else {
                Issue.record("expected applied for raise")
                return
            }
            #expect(raiseResult.deletedCount == 0)
            #expect(raiseResult.cause == nil)
            #expect(try store.loadPreferences().diskQuotaMB == 2048)
            #expect(try store.itemCount() == countBeforeRaise)
            #expect(try store.diskUsage().totalBytes <= 2048 * MB)
        }
    }

    // MARK: AC-R22: no-confirm changes & invalid inputs

    @Test("AC-R22: raising days/quota with zero planned deletions applies immediately; invalid input throws and changes nothing")
    func r22_noConfirmChanges() throws {
        try withStore("r22-noconfirm") { store, _, _ in
            let a = try saveText(store, "一", at: now.addingTimeInterval(-1 * Self.day))
            let b = try saveAttachment(store, hash: "r22-b", bytes: 2048, at: now.addingTimeInterval(-1 * Self.day + 1))
            let usageBefore = try store.diskUsage()

            // 30 → 60 days: nothing expires, no confirmation, applied immediately.
            let days60 = RetentionLimits(retentionDays: 60, diskQuotaMB: 2048)
            let planDays = try store.planRetentionChange(to: days60, now: now)
            #expect(!planDays.requiresConfirmation)
            #expect(planDays.itemsToDelete.isEmpty)
            let appliedDays = try store.applyRetentionChange(to: days60, confirmed: false, now: now)
            guard case .applied(let dayResult) = appliedDays else {
                Issue.record("expected applied for days raise")
                return
            }
            #expect(dayResult.deletedCount == 0)
            #expect(dayResult.cause == nil)
            #expect(try store.loadPreferences().retentionDays == 60)
            #expect(try store.loadPreferences().diskQuotaMB == 2048)
            #expect(try store.loadPreferences().retentionSetup == .active)
            #expect(try store.item(id: a.id) != nil)
            #expect(try store.item(id: b.id) != nil)

            // quota 2 GB → 1 GB: still no deletion.
            let quota1GB = RetentionLimits(retentionDays: 60, diskQuotaMB: 1024)
            let planQuota = try store.planRetentionChange(to: quota1GB, now: now)
            #expect(!planQuota.requiresConfirmation)
            let appliedQuota = try store.applyRetentionChange(to: quota1GB, confirmed: false, now: now)
            guard case .applied(let quotaResult) = appliedQuota else {
                Issue.record("expected applied for quota change")
                return
            }
            #expect(quotaResult.deletedCount == 0)
            #expect(try store.loadPreferences().diskQuotaMB == 1024)
            let usageAfterQuota = try store.diskUsage()
            #expect(usageAfterQuota.attachmentBytes == usageBefore.attachmentBytes)
            #expect(usageAfterQuota.totalBytes <= usageBefore.totalBytes + 16_384) // only prefs JSON write

            // Boundary values 1 and 3650 days, 1 and 102400 MB are accepted.
            let minLimits = RetentionLimits(retentionDays: 1, diskQuotaMB: 1)
            let minApplied = try store.applyRetentionChange(to: minLimits, confirmed: false, now: now)
            guard case .applied = minApplied else {
                Issue.record("expected applied for min limits")
                return
            }
            #expect(try store.loadPreferences().retentionDays == 1)
            #expect(try store.loadPreferences().diskQuotaMB == 1)
            let maxLimits = RetentionLimits(retentionDays: 3650, diskQuotaMB: 102400)
            let maxApplied = try store.applyRetentionChange(to: maxLimits, confirmed: false, now: now)
            guard case .applied = maxApplied else {
                Issue.record("expected applied for max limits")
                return
            }
            #expect(try store.loadPreferences().retentionDays == 3650)
            #expect(try store.loadPreferences().diskQuotaMB == 102400)

            // Invalid inputs throw and change nothing.
            for badDays in [0, 3651, -5] {
                #expect(throws: StoreError.invalidRetentionDays(badDays)) {
                    _ = try store.planRetentionChange(to: RetentionLimits(retentionDays: badDays, diskQuotaMB: 2048), now: now)
                }
                #expect(throws: StoreError.invalidRetentionDays(badDays)) {
                    _ = try store.applyRetentionChange(to: RetentionLimits(retentionDays: badDays, diskQuotaMB: 2048), confirmed: true, now: now)
                }
            }
            for badQuota in [0, 102401, -1] {
                #expect(throws: StoreError.invalidDiskQuotaMB(badQuota)) {
                    _ = try store.planRetentionChange(to: RetentionLimits(retentionDays: 30, diskQuotaMB: badQuota), now: now)
                }
                #expect(throws: StoreError.invalidDiskQuotaMB(badQuota)) {
                    _ = try store.applyRetentionChange(to: RetentionLimits(retentionDays: 30, diskQuotaMB: badQuota), confirmed: true, now: now)
                }
            }
            #expect(try store.loadPreferences().retentionDays == 3650)
            #expect(try store.loadPreferences().diskQuotaMB == 102400)
            #expect(try store.itemCount() == 2)
            #expect(StoreError.invalidRetentionDays(0).message == Preferences.retentionDaysValidationMessage)
            #expect(StoreError.invalidDiskQuotaMB(0).message == Preferences.diskQuotaValidationMessage)
        }
    }

    // MARK: AC-R23: apply/clear reclaim, selection cleanup, source-file safety

    @Test("AC-R23: confirmed apply and clearHistory reclaim space, clear selection, keep source files")
    func r23_reclaimAndSelection() throws {
        let sourceDir = TestSupport.makeTempDirectory("r23-sources")
        defer { TestSupport.cleanup(sourceDir) }
        let sourceFile = sourceDir.appendingPathComponent("原始.bin")
        let sourceBytes = Data((0..<10000).map { UInt8($0 % 251) })
        try sourceBytes.write(to: sourceFile)
        let sourceMtime = (try FileManager.default.attributesOfItem(atPath: sourceFile.path)[.modificationDate]) as? Date

        try withStore("r23-reclaim", prefs: permissivePrefs()) { store, paths, _ in
            let kb = 1024
            let board = try store.createBoard(name: "钉", colorHex: "#FF6259")
            let u1 = try saveAttachment(store, hash: "r23-u1", bytes: 500 * kb, at: now.addingTimeInterval(-1 * Self.day + 1))
            let u2 = try saveAttachment(store, hash: "r23-u2", bytes: 500 * kb, at: now.addingTimeInterval(-1 * Self.day + 2))
            let u3 = try saveText(store, "文本", at: now.addingTimeInterval(-1 * Self.day + 3))
            let fileCard = try saveFileCard(store, hash: "r23-file", path: sourceFile.path, at: now.addingTimeInterval(-1 * Self.day + 4))
            let pinned = try saveAttachment(store, hash: "r23-pinned", bytes: 50 * kb, at: now.addingTimeInterval(-1 * Self.day + 5))
            _ = try store.pin(itemID: pinned.id, toBoard: board.id)
            try setPrefs(store, days: 30, quotaMB: 2048)
            try store.updatePreferences { $0.selectedItemID = u1.id }

            let before = try store.diskUsage()
            let newLimits = RetentionLimits(retentionDays: 30, diskQuotaMB: 1)
            let plan = try store.planRetentionChange(to: newLimits, now: now)
            #expect(plan.itemsToDelete.contains { $0.id == u1.id })
            let applied = try store.applyRetentionChange(to: newLimits, confirmed: true, now: now)
            guard case .applied(let applyResult) = applied else {
                Issue.record("expected applied")
                return
            }
            #expect(applyResult.usageAfter <= Preferences.bytesPerMB)
            #expect(applyResult.usageAfter < before.totalBytes)
            let after = try store.diskUsage()
            #expect(after.totalBytes == applyResult.usageAfter)
            #expect(after.databaseBytes + after.walBytes <= before.databaseBytes + before.walBytes)
            #expect(try store.integrityCheck())
            #expect(sqliteScalarInt(paths.databaseURL.path, "PRAGMA auto_vacuum") == 2)
            // selectedItemID pointed at u1 (deleted) → cleared.
            #expect(try store.item(id: u1.id) == nil)
            #expect(try store.loadPreferences().selectedItemID == nil)
            let u1URL = try #require(attachmentURL(store, u1))
            #expect(!FileManager.default.fileExists(atPath: u1URL.path))
            // Pinned kept; source file untouched (even if its card is deleted).
            #expect(try store.item(id: pinned.id) != nil)
            #expect((try Data(contentsOf: sourceFile)) == sourceBytes)
            #expect(((try FileManager.default.attributesOfItem(atPath: sourceFile.path)[.modificationDate]) as? Date) == sourceMtime)

            // clearHistory also reclaims and keeps source files; selection cleared if deleted.
            try store.updatePreferences { $0.selectedItemID = fileCard.id }
            let preClear = try store.diskUsage()
            let clearPlan = try store.planClearHistory()
            #expect(clearPlan.itemsToDelete.contains { $0.id == fileCard.id })
            let cleared = try store.clearHistory()
            #expect(cleared.deletedCount == clearPlan.itemsToDelete.count)
            #expect(cleared.usageAfter != nil)
            let postClear = try store.diskUsage()
            #expect(cleared.usageAfter == postClear.totalBytes)
            #expect(postClear.totalBytes <= preClear.totalBytes)
            #expect(try store.item(id: fileCard.id) == nil)
            #expect(try store.item(id: u2.id) == nil)
            #expect(try store.item(id: u3.id) == nil)
            #expect(try store.item(id: pinned.id) != nil)
            #expect(try store.loadPreferences().selectedItemID == nil)
            #expect((try Data(contentsOf: sourceFile)) == sourceBytes)
            #expect(((try FileManager.default.attributesOfItem(atPath: sourceFile.path)[.modificationDate]) as? Date) == sourceMtime)
            #expect(try store.integrityCheck())
            #expect(sqliteScalarInt(paths.databaseURL.path, "PRAGMA auto_vacuum") == 2)
        }
    }

    // MARK: AC-R24: legacy config migration with no deletion

    @Test("AC-R24: legacy prefs ignore capacity, preserve other prefs, migrate directly with no deletion; expired old fixture later cleaned")
    func r24_legacyMigrationNoDeletion() throws {
        let capacities: [Any] = [500, 1, 99999, "ignored-type"]
        for (index, capacityValue) in capacities.enumerated() {
            let tmp = TestSupport.makeTempPaths("r24-\(index)")
            defer { TestSupport.cleanup(tmp.dir) }
            var selectedID = ""
            var keptPinnedID = ""
            do {
                let store = try SQLiteStore(paths: tmp.paths)
                let board = try store.createBoard(name: "板", colorHex: "#FF6259")
                let fresh1 = try saveText(store, "新鲜1", at: now.addingTimeInterval(-1 * Self.day))
                _ = try saveText(store, "新鲜2", at: now.addingTimeInterval(-1 * Self.day + 1))
                let pinned = try saveText(store, "钉起", at: now.addingTimeInterval(-1 * Self.day + 2))
                _ = try store.pin(itemID: pinned.id, toBoard: board.id)
                selectedID = fresh1.id
                keptPinnedID = pinned.id
                store.close()
            }
            let rawLegacy = legacyPrefsJSON(capacityValue: capacityValue, overrides: [
                "selectedItemID": selectedID,
                "lastBoardID": "custom-board-1"
            ])
            writeRawPreferences(dbPath: tmp.paths.databaseURL.path, json: rawLegacy)

            let store = try SQLiteStore(paths: tmp.paths)
            defer { store.close() }
            // Legacy row: defaults 30/2048 in memory, pending marker; other prefs preserved.
            let before = try store.loadPreferences()
            #expect(before.isLegacyPayload)
            #expect(before.retentionSetup == .pendingConfirmation)
            #expect(before.retentionDays == 30)
            #expect(before.diskQuotaMB == 2048)
            #expect(before.directPaste == false)
            #expect(before.alwaysPlainText == true)
            // Before migration nothing is deleted, even by auto checks.
            let skipped = try store.enforceRetention(now: now, trigger: .startup)
            #expect(skipped.wasSkipped)
            #expect(try store.itemCount() == 3)
            #expect(rawPrefs(tmp.paths.databaseURL.path).contains("capacity"))

            // Migration: default rules delete nothing → direct write-back.
            let outcome = try store.migrateLegacyPreferencesIfNeeded(now: now)
            guard case .migratedDirectly(let plan) = outcome else {
                Issue.record("expected migratedDirectly, got \(outcome)")
                return
            }
            #expect(plan.isLegacyMigration)
            #expect(plan.itemsToDelete.isEmpty)
            #expect(plan.totalCount == 3)
            #expect(plan.pinnedCount == 1)
            #expect(try store.itemCount() == 3)

            // Raw prefs: new format, no capacity, 30/2048, active.
            let raw = rawPrefs(tmp.paths.databaseURL.path)
            let obj = jsonObject(raw)
            #expect(obj["capacity"] == nil)
            #expect(!raw.contains("capacity"))
            #expect(obj["retentionDays"] as? Int == 30)
            #expect(obj["diskQuotaMB"] as? Int == 2048)
            #expect(obj["retentionSetup"] as? String == "active")

            // Every other old preference preserved.
            let prefs = try store.loadPreferences()
            #expect(!prefs.isLegacyPayload)
            #expect(prefs.alwaysPlainText == true)
            #expect(prefs.directPaste == false)
            #expect(prefs.launchAtStartup == false)
            #expect(prefs.showMenuBarIcon == false)
            #expect(prefs.ignorePasswords == false)
            #expect(prefs.ignoreAutoGenerated == true)
            #expect(prefs.excludeApps.map(\.name) == ["TextEdit", "草图"])
            #expect(prefs.excludeApps.map(\.bundleID) == ["com.apple.TextEdit", "com.bohemiancoding.sketch"])
            #expect(prefs.activation == KeyCombo(keyCode: 11, meta: true, shift: true, alt: true, ctrl: false))
            #expect(prefs.lastBoardID == "custom-board-1")
            #expect(prefs.selectedItemID == selectedID)
            #expect(prefs.retentionSetup == .active)
            #expect(try store.item(id: keptPinnedID) != nil)

            // Old capacity does not affect later captures: save 5 more, all kept.
            for i in 0..<5 {
                let d = now.addingTimeInterval(Double(i + 1))
                _ = try store.save(TestSupport.textCaptured("迁移后 \(i)", at: d), now: d)
            }
            #expect(try store.itemCount() == 8)

            // New rules take effect for cleanup afterwards: a fixture card 31 days old is cleaned.
            // Make selectedID's card 31 days old via raw SQL, then trigger check.
            let oldEpoch = now.addingTimeInterval(-31 * Self.day).timeIntervalSince1970
            var db: OpaquePointer?
            if sqlite3_open_v2(tmp.paths.databaseURL.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db {
                sqlite3_busy_timeout(db, 5000)
                var stmt: OpaquePointer?
                sqlite3_prepare_v2(db, "UPDATE items SET created_at = ? WHERE id = ?", -1, &stmt, nil)
                sqlite3_bind_double(stmt, 1, oldEpoch)
                sqlite3_bind_text(stmt, 2, selectedID, -1, SQLITE_TRANSIENT)
                sqlite3_step(stmt)
                sqlite3_finalize(stmt)
                sqlite3_close(db)
            }
            let cleaned = try store.enforceRetention(now: now, trigger: .periodic)
            #expect(cleaned.deletedExpired.map(\.id) == [selectedID])
            #expect(try store.item(id: selectedID) == nil)
            #expect(try store.itemCount() == 7)
            #expect(try store.item(id: keptPinnedID) != nil)
            #expect(!rawPrefs(tmp.paths.databaseURL.path).contains("capacity"))
        }
    }

    // MARK: AC-R25 helpers

    private struct LegacyPendingFixture {
        let tmp: (paths: AppPaths, dir: URL)
        let expiredIDs: [String]
        let freshIDs: [String]
        let pinnedID: String
        let attachmentURLs: [URL]
        let rawLegacy: String
    }

    private func makeLegacyPendingFixture(_ label: String) throws -> LegacyPendingFixture {
        let tmp = TestSupport.makeTempPaths(label)
        var expired: [ClipItem] = []
        var fresh: [ClipItem] = []
        var urls: [URL] = []
        var pinned: ClipItem!
        do {
            let store = try SQLiteStore(paths: tmp.paths)
            try store.savePreferences(permissivePrefs())
            let board = try store.createBoard(name: "钉", colorHex: "#FF6259")
            let expiredDates: [TimeInterval] = [-31 * Self.day - 20, -31 * Self.day - 10, -31 * Self.day]
            for (i, offset) in expiredDates.enumerated() {
                let item = try saveAttachment(store, hash: "\(label)-exp-\(i)", bytes: 2048, at: now.addingTimeInterval(offset))
                expired.append(item)
                urls.append(try #require(attachmentURL(store, item)))
            }
            for i in 0..<3 {
                fresh.append(try saveText(store, "新鲜\(i)", at: now.addingTimeInterval(-1 * Self.day + Double(i) * 10)))
            }
            pinned = try saveAttachment(store, hash: "\(label)-pinned", bytes: 1024, at: now.addingTimeInterval(-40 * Self.day))
            _ = try store.pin(itemID: pinned.id, toBoard: board.id)
            urls.append(try #require(attachmentURL(store, pinned)))
            store.close()
        }
        let raw = legacyPrefsJSON(capacityValue: 2000, overrides: ["selectedItemID": fresh[0].id])
        writeRawPreferences(dbPath: tmp.paths.databaseURL.path, json: raw)
        let sortedExpired = expired.sorted { $0.createdAt < $1.createdAt }.map(\.id)
        return LegacyPendingFixture(tmp: tmp, expiredIDs: sortedExpired, freshIDs: fresh.map(\.id),
                                    pinnedID: pinned.id, attachmentURLs: urls, rawLegacy: raw)
    }

    private func verifyPreservedLegacyPrefs(_ prefs: Preferences) {
        #expect(prefs.alwaysPlainText == true)
        #expect(prefs.directPaste == false)
        #expect(prefs.launchAtStartup == false)
        #expect(prefs.showMenuBarIcon == false)
        #expect(prefs.ignorePasswords == false)
        #expect(prefs.ignoreAutoGenerated == true)
        #expect(prefs.excludeApps.map(\.name) == ["TextEdit", "草图"])
        #expect(prefs.activation == KeyCombo(keyCode: 11, meta: true, shift: true, alt: true, ctrl: false))
        #expect(prefs.lastBoardID == "custom-board-1")
    }

    // MARK: AC-R25: legacy first switch that would delete — pending / deferred / confirm

    @Test("AC-R25: legacy with deletions stays pending (no write/delete), cancel writes deferred, restart never auto-deletes, deferred enables on confirm")
    func r25_legacyPendingAndDeferredFlow() throws {
        let fixture = try makeLegacyPendingFixture("r25-defer")
        defer { TestSupport.cleanup(fixture.tmp.dir) }
        let dbPath = fixture.tmp.paths.databaseURL.path

        // 1. First open: legacy pending in memory; raw legacy JSON unchanged; nothing deleted.
        do {
            let store = try SQLiteStore(paths: fixture.tmp.paths)
            let prefs = try store.loadPreferences()
            #expect(prefs.isLegacyPayload)
            #expect(prefs.retentionSetup == .pendingConfirmation)
            #expect(prefs.retentionDays == 30)
            #expect(prefs.diskQuotaMB == 2048)
            verifyPreservedLegacyPrefs(prefs)
            #expect(try store.itemCount() == 7)
            #expect(rawPrefs(dbPath) == fixture.rawLegacy)

            // No auto cleanup while pending: startup / periodic / uiOpen / save all skip deletion.
            for trigger in [RetentionTrigger.startup, .periodic, .uiOpen] {
                let r = try store.enforceRetention(now: now, trigger: trigger)
                #expect(r.wasSkipped)
                #expect(r.deletedCount == 0)
                #expect(try store.itemCount() == 7)
            }
            let saved = try store.save(TestSupport.textCaptured("pending 期间新捕获", at: now), now: now)
            #expect(saved.cleanup.wasSkipped)
            #expect(try store.itemCount() == 8) // new captures still recorded
            #expect(rawPrefs(dbPath) == fixture.rawLegacy)

            // 2. Startup decision: would delete 3 → pendingConfirmation; no write.
            let outcome = try store.migrateLegacyPreferencesIfNeeded(now: now)
            guard case .pendingConfirmation(let plan) = outcome else {
                Issue.record("expected pendingConfirmation, got \(outcome)")
                return
            }
            #expect(plan.isLegacyMigration)
            #expect(plan.totalCount == 8)
            #expect(plan.pinnedCount == 1)
            #expect(Set(plan.itemsToDelete.map(\.id)) == Set(fixture.expiredIDs))
            #expect(plan.itemsToDelete.map(\.id) == fixture.expiredIDs) // oldest first
            #expect(plan.keptCount == 5)
            #expect(rawPrefs(dbPath) == fixture.rawLegacy)
            #expect(store.pendingRetentionPlan?.itemsToDelete.count == 3)
            #expect(try store.itemCount() == 8)
            for url in fixture.attachmentURLs {
                #expect(FileManager.default.fileExists(atPath: url.path))
            }
            // Exiting during the dialog keeps pending: next open still pending (no write).
            store.close()
        }
        do {
            let store = try SQLiteStore(paths: fixture.tmp.paths)
            let again = try store.migrateLegacyPreferencesIfNeeded(now: now)
            guard case .pendingConfirmation(let plan) = again else {
                Issue.record("expected pendingConfirmation after restart")
                return
            }
            #expect(Set(plan.itemsToDelete.map(\.id)) == Set(fixture.expiredIDs))
            #expect(rawPrefs(dbPath) == fixture.rawLegacy)
            #expect(try store.itemCount() == 8)

            // Cancel ("暂不清理"): nothing deleted; writes deferred prefs.
            let cancelled = try store.resolvePendingRetention(confirm: false, now: now)
            #expect(cancelled.wasSkipped)
            #expect(cancelled.deletedCount == 0)
            #expect(try store.itemCount() == 8)
            for url in fixture.attachmentURLs {
                #expect(FileManager.default.fileExists(atPath: url.path))
            }
            let raw = rawPrefs(dbPath)
            let obj = jsonObject(raw)
            #expect(obj["capacity"] == nil)
            #expect(!raw.contains("capacity"))
            #expect(obj["retentionSetup"] as? String == "deferred")
            #expect(obj["retentionDays"] as? Int == 30)
            #expect(obj["diskQuotaMB"] as? Int == 2048)
            let prefs = try store.loadPreferences()
            #expect(prefs.retentionSetup == .deferred)
            #expect(!prefs.isLegacyPayload)
            #expect(prefs.selectedItemID == fixture.freshIDs[0])
            verifyPreservedLegacyPrefs(prefs)
            #expect(store.pendingRetentionPlan == nil)
            store.close()
        }
        // 3. Restart in deferred: no auto dialog/cleanup; deferred persists.
        do {
            let store = try SQLiteStore(paths: fixture.tmp.paths)
            let outcome = try store.migrateLegacyPreferencesIfNeeded(now: now)
            #expect(outcome == .notLegacy)
            let prefs = try store.loadPreferences()
            #expect(prefs.retentionSetup == .deferred)
            #expect(prefs.retentionDays == 30)
            #expect(prefs.diskQuotaMB == 2048)
            let before = try store.diskUsage().totalBytes
            let skipped = try store.enforceRetention(now: now, trigger: .startup)
            #expect(skipped.wasSkipped)
            #expect(try store.itemCount() == 8)
            #expect(try store.diskUsage().totalBytes == before)

            // User clicks "预览并启用…" → preview based on 30/2048 (3 expired unpinned).
            let plan = try store.planRetentionChange(to: RetentionLimits.default, now: now)
            #expect(plan.itemsToDelete.count == 3)
            #expect(Set(plan.itemsToDelete.map(\.id)) == Set(fixture.expiredIDs))
            // Cancel again: stays deferred, nothing changes.
            let cancelAgain = try store.applyRetentionChange(to: RetentionLimits.default, confirmed: false, now: now)
            guard case .confirmationRequired = cancelAgain else {
                Issue.record("expected confirmationRequired")
                return
            }
            #expect(try store.loadPreferences().retentionSetup == .deferred)
            #expect(try store.itemCount() == 8)

            // Confirm: deletes exactly the 3 expired unpinned, reclaims, writes active.
            let usageBefore = try store.diskUsage().totalBytes
            let confirm = try store.resolvePendingRetention(confirm: true, now: now)
            #expect(confirm.trigger == .migration)
            #expect(confirm.deletedExpired.map(\.id) == fixture.expiredIDs)
            #expect(confirm.deletedForSpace.isEmpty)
            #expect(confirm.cause == nil)
            #expect(confirm.usageAfter < usageBefore)
            #expect(confirm.usageAfter <= 2048 * MB)
            #expect(try store.itemCount() == 5) // 4 original kept + 1 captured during pending
            #expect(try store.pinnedCount() == 1)
            for id in fixture.freshIDs { #expect(try store.item(id: id) != nil) }
            #expect(try store.item(id: fixture.pinnedID) != nil)
            for id in fixture.expiredIDs { #expect(try store.item(id: id) == nil) }
            // Attachment files of deleted expired items are gone; others remain.
            for (i, url) in fixture.attachmentURLs.enumerated() {
                let exists = FileManager.default.fileExists(atPath: url.path)
                if i < 3 { #expect(!exists) } else { #expect(exists) }
            }
            let prefsAfter = try store.loadPreferences()
            #expect(prefsAfter.retentionSetup == .active)
            #expect(prefsAfter.retentionDays == 30)
            #expect(prefsAfter.diskQuotaMB == 2048)
            #expect(prefsAfter.selectedItemID == fixture.freshIDs[0])
            verifyPreservedLegacyPrefs(prefsAfter)
            let rawAfter = rawPrefs(dbPath)
            #expect(!rawAfter.contains("capacity"))
            #expect(jsonObject(rawAfter)["retentionSetup"] as? String == "active")
            store.close()
        }
        // 4. Restart after active: no dialog; rules active; no additional deletion.
        do {
            let store = try SQLiteStore(paths: fixture.tmp.paths)
            #expect(try store.migrateLegacyPreferencesIfNeeded(now: now) == .notLegacy)
            let prefs = try store.loadPreferences()
            #expect(prefs.retentionSetup == .active)
            let check = try store.enforceRetention(now: now, trigger: .startup)
            #expect(check.deletedCount == 0)
            #expect(check.cause == nil)
            #expect(try store.itemCount() == 5)
            store.close()
        }
    }

    @Test("AC-R25: confirming directly from pending reaches active; changing settings while pending follows preview/confirm and cancel keeps legacy pending")
    func r25_legacyDirectConfirmAndPendingSettings() throws {
        // Direct confirm from pending.
        do {
            let fixture = try makeLegacyPendingFixture("r25-direct")
            defer { TestSupport.cleanup(fixture.tmp.dir) }
            let store = try SQLiteStore(paths: fixture.tmp.paths)
            defer { store.close() }
            let outcome = try store.migrateLegacyPreferencesIfNeeded(now: now)
            guard case .pendingConfirmation(let plan) = outcome else {
                Issue.record("expected pendingConfirmation")
                return
            }
            #expect(plan.itemsToDelete.count == 3)
            let result = try store.resolvePendingRetention(confirm: true, now: now)
            #expect(result.trigger == .migration)
            #expect(result.deletedExpired.map(\.id) == fixture.expiredIDs)
            #expect(try store.itemCount() == 4)
            #expect(try store.pinnedCount() == 1)
            let prefs = try store.loadPreferences()
            #expect(prefs.retentionSetup == .active)
            #expect(prefs.retentionDays == 30)
            #expect(prefs.diskQuotaMB == 2048)
            #expect(prefs.selectedItemID == fixture.freshIDs[0])
            verifyPreservedLegacyPrefs(prefs)
            let raw = rawPrefs(fixture.tmp.paths.databaseURL.path)
            #expect(!raw.contains("capacity"))
            #expect(jsonObject(raw)["retentionSetup"] as? String == "active")
        }

        // Changing settings while pending: preview → confirm required; cancel keeps pending & legacy JSON.
        do {
            let fixture = try makeLegacyPendingFixture("r25-settings")
            defer { TestSupport.cleanup(fixture.tmp.dir) }
            let store = try SQLiteStore(paths: fixture.tmp.paths)
            defer { store.close() }
            let outcome = try store.migrateLegacyPreferencesIfNeeded(now: now)
            guard case .pendingConfirmation = outcome else {
                Issue.record("expected pendingConfirmation")
                return
            }
            let newLimits = RetentionLimits(retentionDays: 7, diskQuotaMB: 1024)
            let plan = try store.planRetentionChange(to: newLimits, now: now)
            #expect(plan.oldLimits == RetentionLimits(retentionDays: 30, diskQuotaMB: 2048))
            #expect(plan.expiredItems.count == 3)
            #expect(plan.requiresConfirmation)
            let cancelled = try store.applyRetentionChange(to: newLimits, confirmed: false, now: now)
            guard case .confirmationRequired = cancelled else {
                Issue.record("expected confirmationRequired")
                return
            }
            #expect(rawPrefs(fixture.tmp.paths.databaseURL.path) == fixture.rawLegacy) // untouched
            #expect(try store.loadPreferences().retentionSetup == .pendingConfirmation)
            #expect(try store.itemCount() == 7)
            // Confirm: deletes the 7-day-expired items and activates new limits without capacity.
            let applied = try store.applyRetentionChange(to: newLimits, confirmed: true, now: now)
            guard case .applied(let result) = applied else {
                Issue.record("expected applied")
                return
            }
            #expect(result.deletedExpired.count == 3)
            let prefs = try store.loadPreferences()
            #expect(prefs.retentionSetup == .active)
            #expect(prefs.retentionDays == 7)
            #expect(prefs.diskQuotaMB == 1024)
            verifyPreservedLegacyPrefs(prefs)
            #expect(try store.itemCount() == 4)
            let raw = rawPrefs(fixture.tmp.paths.databaseURL.path)
            #expect(!raw.contains("capacity"))
            #expect(jsonObject(raw)["retentionSetup"] as? String == "active")
        }
    }

    // MARK: AC-R26: legacy migration needing no cleanup

    @Test("AC-R26: legacy + empty library or fresh history migrates directly to active; old key ignored for later saves")
    func r26_legacyDirectEmptyAndSmallHistory() throws {
        // Empty library.
        do {
            let tmp = TestSupport.makeTempPaths("r26-empty")
            defer { TestSupport.cleanup(tmp.dir) }
            do {
                let store = try SQLiteStore(paths: tmp.paths)
                store.close()
            }
            writeRawPreferences(dbPath: tmp.paths.databaseURL.path, json: legacyPrefsJSON(capacityValue: 250))
            let store = try SQLiteStore(paths: tmp.paths)
            defer { store.close() }
            let outcome = try store.migrateLegacyPreferencesIfNeeded(now: now)
            guard case .migratedDirectly(let plan) = outcome else {
                Issue.record("expected migratedDirectly for empty library")
                return
            }
            #expect(plan.totalCount == 0)
            #expect(plan.itemsToDelete.isEmpty)
            let prefs = try store.loadPreferences()
            #expect(prefs.retentionSetup == .active)
            #expect(prefs.retentionDays == 30)
            #expect(prefs.diskQuotaMB == 2048)
            verifyPreservedLegacyPrefs(prefs)
            let raw = rawPrefs(tmp.paths.databaseURL.path)
            #expect(!raw.contains("capacity"))
            #expect(jsonObject(raw)["retentionSetup"] as? String == "active")
            // Old capacity 250 does not cap new captures: write 5 fresh cards, all kept.
            for i in 0..<5 {
                let d = now.addingTimeInterval(Double(i))
                let saved = try store.save(TestSupport.textCaptured("空库后写入 \(i)", at: d), now: d)
                #expect(saved.cleanup.deletedCount == 0)
            }
            #expect(try store.itemCount() == 5)
            #expect(try store.pinnedCount() == 0)
            #expect(try store.loadPreferences().retentionSetup == .active)
        }

        // Small fresh history: default rules delete nothing.
        do {
            let tmp = TestSupport.makeTempPaths("r26-small")
            defer { TestSupport.cleanup(tmp.dir) }
            var selectedID = ""
            do {
                let store = try SQLiteStore(paths: tmp.paths)
                let board = try store.createBoard(name: "板", colorHex: "#FF6259")
                for i in 0..<3 {
                    let item = try saveText(store, "新鲜\(i)", at: now.addingTimeInterval(-1 * Self.day + Double(i)))
                    if i == 0 { selectedID = item.id }
                }
                let pinned = try saveText(store, "钉起", at: now.addingTimeInterval(-1 * Self.day + 10))
                _ = try store.pin(itemID: pinned.id, toBoard: board.id)
                store.close()
            }
            writeRawPreferences(dbPath: tmp.paths.databaseURL.path, json: legacyPrefsJSON(capacityValue: 250, overrides: ["selectedItemID": selectedID]))
            let store = try SQLiteStore(paths: tmp.paths)
            defer { store.close() }
            let before = try store.diskUsage()
            let outcome = try store.migrateLegacyPreferencesIfNeeded(now: now)
            guard case .migratedDirectly(let plan) = outcome else {
                Issue.record("expected migratedDirectly for fresh history")
                return
            }
            #expect(plan.totalCount == 4)
            #expect(plan.itemsToDelete.isEmpty)
            #expect(try store.itemCount() == 4)
            #expect(try store.pinnedCount() == 1)
            let after = try store.diskUsage()
            #expect(after.attachmentBytes == before.attachmentBytes)
            #expect(after.totalBytes <= before.totalBytes + 16_384) // only prefs JSON rewrite
            let prefs = try store.loadPreferences()
            #expect(prefs.retentionSetup == .active)
            #expect(prefs.retentionDays == 30)
            #expect(prefs.diskQuotaMB == 2048)
            #expect(prefs.selectedItemID == selectedID)
            verifyPreservedLegacyPrefs(prefs)
            #expect(!rawPrefs(tmp.paths.databaseURL.path).contains("capacity"))
        }
    }

    // MARK: AC-R27: clear history (keeps pinned, reclaims, source files safe)

    @Test("AC-R27: clearHistory keeps pinned & boards, deletes unpinned + attachments, reclaims, clears selection, source untouched")
    func r27_clearHistoryReclaimAndSourceSafety() throws {
        let sourceDir = TestSupport.makeTempDirectory("r27-sources")
        defer { TestSupport.cleanup(sourceDir) }
        let sourceFile = sourceDir.appendingPathComponent("源文件.pdf")
        let sourceBytes = Data("PDF-synthetic-source-content".utf8)
        try sourceBytes.write(to: sourceFile)
        let sourceMtime = (try FileManager.default.attributesOfItem(atPath: sourceFile.path)[.modificationDate]) as? Date

        try withStore("r27-clear", prefs: permissivePrefs()) { store, paths, _ in
            let kb = 1024
            let board = try store.createBoard(name: "钉板", colorHex: "#FF6259")
            var pinnedItems: [ClipItem] = []
            for i in 0..<3 {
                let item = try saveAttachment(store, hash: "r27-pin-\(i)", bytes: 350 * kb, at: now.addingTimeInterval(-1 * Self.day + Double(i) * 10))
                _ = try store.pin(itemID: item.id, toBoard: board.id)
                pinnedItems.append(item)
            }
            var unpinnedAttachments: [ClipItem] = []
            for i in 0..<3 {
                unpinnedAttachments.append(try saveAttachment(store, hash: "r27-unpin-\(i)", bytes: 150 * kb, at: now.addingTimeInterval(-1 * Self.day + 100 + Double(i))))
            }
            let unpinnedText = try saveText(store, "未钉起文本", at: now.addingTimeInterval(-1 * Self.day + 110))
            let unpinnedFile = try saveFileCard(store, hash: "r27-file", path: sourceFile.path, at: now.addingTimeInterval(-1 * Self.day + 120))
            let unpinned = unpinnedAttachments + [unpinnedText, unpinnedFile]
            try setPrefs(store, days: 30, quotaMB: 1)
            try store.updatePreferences { $0.selectedItemID = unpinnedAttachments[0].id }

            let usageBefore = try store.diskUsage().totalBytes
            let plan = try store.planClearHistory()
            #expect(plan.totalCount == 8)
            #expect(plan.itemsToDelete.count == 5)
            #expect(Set(plan.itemsToDelete.map(\.id)) == Set(unpinned.map(\.id)))
            #expect(plan.keptPinnedCount == 3)
            #expect(plan.confirmationMessage == "将删除 5 条未钉起的剪贴历史记录，已钉起的 3 条会保留。")
            #expect(!plan.confirmationMessage.contains("容量"))
            #expect(!plan.confirmationMessage.contains("条数"))
            #expect(!plan.confirmationMessage.contains("500"))
            #expect(!plan.confirmationMessage.contains("10000"))
            #expect(try store.itemCount() == 8) // plan does not mutate

            let cleared = try store.clearHistory()
            #expect(cleared.deletedCount == 5)
            #expect(cleared.keptPinnedCount == 3)
            #expect(cleared.message == "已清除 5 条历史记录，Pinboard 中的内容已保留")
            #expect(cleared.usageAfter != nil)
            #expect(try store.itemCount() == 3)
            #expect(try store.pinnedCount() == 3)
            #expect(try store.items(inBoard: board.id).map(\.id) == pinnedItems.map(\.id))
            for id in unpinned.map(\.id) { #expect(try store.item(id: id) == nil) }
            for item in pinnedItems {
                #expect(try store.item(id: item.id) != nil)
                let url = try #require(attachmentURL(store, item))
                #expect(FileManager.default.fileExists(atPath: url.path))
            }
            for item in unpinnedAttachments {
                let url = try #require(attachmentURL(store, item))
                #expect(!FileManager.default.fileExists(atPath: url.path))
            }
            #expect(try store.loadPreferences().selectedItemID == nil)

            // Space reclaimed and measurable; pinned over quota remains (warning state, no auto-delete).
            let after = try store.diskUsage()
            #expect(cleared.usageAfter == after.totalBytes)
            #expect(after.totalBytes < usageBefore)
            #expect(after.totalBytes > Preferences.bytesPerMB) // 3 * 350 KB pinned > 1 MB
            #expect(try store.integrityCheck())
            #expect(sqliteScalarInt(paths.databaseURL.path, "PRAGMA auto_vacuum") == 2)

            let over = try store.enforceRetention(now: now, trigger: .periodic)
            #expect(over.deletedExpired.isEmpty)
            #expect(over.deletedForSpace.isEmpty)
            #expect(over.cause == .protectedExceedsQuota)
            #expect(over.usageAfter > Preferences.bytesPerMB)
            #expect(try store.pinnedCount() == 3)
            #expect(try store.itemCount() == 3)

            // Source file untouched throughout (file card was among deleted unpinned).
            #expect((try Data(contentsOf: sourceFile)) == sourceBytes)
            #expect(((try FileManager.default.attributesOfItem(atPath: sourceFile.path)[.modificationDate]) as? Date) == sourceMtime)

            // Second clear: nothing unpinned → friendly no-op, no data change.
            let second = try store.clearHistory()
            #expect(second.deletedCount == 0)
            #expect(second.keptPinnedCount == 3)
            #expect(second.message.contains("没有未钉起的历史记录可清除"))
            #expect(second.usageAfter != nil)
            #expect(try store.itemCount() == 3)
            #expect(try store.pinnedCount() == 3)
        }
    }
}
