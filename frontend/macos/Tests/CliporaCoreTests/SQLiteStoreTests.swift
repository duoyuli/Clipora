import Testing
import Foundation
import AppKit
import SQLite3
@testable import CliporaCore

@Suite("SQLiteStore: persistence, dedupe, retention, pinboards, undo, recovery")
struct SQLiteStoreTests {

    private func withStore(_ label: String, _ body: (SQLiteStore, AppPaths, URL) throws -> Void) throws {
        let tmp = TestSupport.makeTempPaths(label)
        defer { TestSupport.cleanup(tmp.dir) }
        let store = try SQLiteStore(paths: tmp.paths)
        defer { store.close() }
        try body(store, tmp.paths, tmp.dir)
    }

    private func capturedText(_ text: String, at time: Date, source: String = "TextEdit", bundle: String? = "com.apple.TextEdit") -> CapturedClip {
        TestSupport.textCaptured(text, sourceName: source, bundle: bundle, at: time)
    }

    private func simpleItem(_ store: SQLiteStore, _ text: String, at t: Double, sourceName: String = "TextEdit") throws -> ClipItem {
        let clip = capturedText(text, at: TestSupport.date(t), source: sourceName)
        return try store.save(clip, now: TestSupport.date(t)).item
    }

    // MARK: Database renamed after 2026.12.31.8

    @Test("a database under the old name is renamed once, unsaved WAL pages and preferences included")
    func oldDatabaseName() throws {
        let tmp = TestSupport.makeTempPaths("rename")
        defer { TestSupport.cleanup(tmp.dir) }
        let files = FileManager.default
        let new = tmp.paths.databaseURL.path, old = tmp.dir.appendingPathComponent("paste.sqlite").path
        do {
            let store = try SQLiteStore(paths: tmp.paths)
            _ = try simpleItem(store, "旧记录", at: 1)
            try store.updatePreferences { $0.alwaysPlainText = true }
            // Copied while open, as after a crash: the rows are still only in the -wal file.
            for suffix in ["", "-wal", "-shm"] { try files.copyItem(atPath: new + suffix, toPath: old + suffix) }
            store.close()
        }
        #expect(try #require(files.attributesOfItem(atPath: old + "-wal")[.size] as? Int) > 0)
        for suffix in ["", "-wal", "-shm"] { try? files.removeItem(atPath: new + suffix) }
        // An earlier attempt that stopped half way: -wal is already renamed.
        try files.moveItem(atPath: old + "-wal", toPath: new + "-wal")

        let store = try SQLiteStore(paths: tmp.paths)
        #expect(store.recovery == nil)
        #expect(try store.allItems().map(\.plainText) == ["旧记录"])
        #expect(try store.loadPreferences().alwaysPlainText)
        store.close()
        #expect(["", "-wal", "-shm"].allSatisfy { !files.fileExists(atPath: old + $0) })

        // The new database is never replaced by a file that turns up under the old name later.
        try Data("x".utf8).write(to: URL(fileURLWithPath: old))
        let again = try SQLiteStore(paths: tmp.paths)
        defer { again.close() }
        #expect(try again.itemCount() == 1 && files.fileExists(atPath: old))
    }

    // MARK: Fresh store / schema / prefs

    @Test("fresh store: schema version, empty history, only system board, default prefs, WAL file layout")
    func freshStore() throws {
        let tmp = TestSupport.makeTempPaths("fresh")
        defer { TestSupport.cleanup(tmp.dir) }
        let store = try SQLiteStore(paths: tmp.paths)
        defer { store.close() }

        #expect(store.recovery == nil)
        #expect(store.schemaVersion == 1)
        #expect(try store.integrityCheck() == true)
        #expect(try store.itemCount() == 0)
        #expect(try store.allItems().isEmpty)

        let boards = try store.boards()
        #expect(boards.count == 1)
        #expect(boards[0].id == Board.systemID)
        #expect(boards[0].name == "剪贴板历史")
        #expect(boards[0].isSystem)
        #expect(boards[0].itemIds.isEmpty)

        #expect(try store.loadPreferences() == Preferences())

        // Files live inside the isolated data dir
        #expect(FileManager.default.fileExists(atPath: tmp.paths.databaseURL.path))
        #expect(FileManager.default.fileExists(atPath: tmp.paths.attachmentsDirectory.path))
        // sqlite3 can see the expected tables and schema_version row
        let tables = try sqliteTableNames(tmp.paths.databaseURL.path)
        #expect(tables.contains("items"))
        #expect(tables.contains("boards"))
        #expect(tables.contains("board_items"))
        #expect(tables.contains("pins"))
        #expect(tables.contains("prefs"))
        #expect(tables.contains("schema_version"))
        let version = try sqliteScalarInt(tmp.paths.databaseURL.path, "SELECT version FROM schema_version")
        #expect(version == 1)
        let journal = try sqliteScalarText(tmp.paths.databaseURL.path, "PRAGMA journal_mode")
        #expect(journal.lowercased() == "wal")
    }

    @Test("preferences persist across close/reopen and validate retention limits")
    func preferencesPersistence() throws {
        let tmp = TestSupport.makeTempPaths("prefs")
        defer { TestSupport.cleanup(tmp.dir) }
        do {
            let store = try SQLiteStore(paths: tmp.paths)
            var p = Preferences()
            p.alwaysPlainText = true
            p.directPaste = false
            p.launchAtStartup = true
            p.showMenuBarIcon = false
            p.retentionDays = 90
            p.diskQuotaMB = 5120
            p.ignorePasswords = false
            p.ignoreAutoGenerated = true
            p.excludeApps.append(ExcludedApp(name: "TextEdit", bundleID: "com.apple.TextEdit"))
            p.activation = try #require(KeyCombo(key: "P", shift: true, alt: true))
            p.lastBoardID = Board.systemID
            p.selectedItemID = "some-item"
            try store.savePreferences(p)

            #expect(try store.loadPreferences() == p)
            let raw = try sqliteScalarText(tmp.paths.databaseURL.path, "SELECT value FROM prefs WHERE key='preferences'")
            #expect(raw.contains("alwaysPlainText"))
            #expect(raw.contains("retentionDays"))

            var invalidDays = p
            invalidDays.retentionDays = 0
            #expect(throws: StoreError.invalidRetentionDays(0)) {
                try store.savePreferences(invalidDays)
            }
            invalidDays.retentionDays = 3651
            #expect(throws: StoreError.invalidRetentionDays(3651)) {
                try store.savePreferences(invalidDays)
            }
            var invalidQuota = p
            invalidQuota.diskQuotaMB = 0
            #expect(throws: StoreError.invalidDiskQuotaMB(0)) {
                try store.savePreferences(invalidQuota)
            }
            invalidQuota.diskQuotaMB = 102401
            #expect(throws: StoreError.invalidDiskQuotaMB(102401)) {
                try store.savePreferences(invalidQuota)
            }
            #expect(try store.loadPreferences().retentionDays == 90)
            #expect(try store.loadPreferences().diskQuotaMB == 5120)

            let updated = try store.updatePreferences { $0.retentionDays = 14; $0.diskQuotaMB = 500; $0.selectedItemID = nil }
            #expect(updated.retentionDays == 14)
            #expect(updated.diskQuotaMB == 500)
            #expect(updated.selectedItemID == nil)
            store.close()
        }
        // Reopen: prefs still there
        let reopened = try SQLiteStore(paths: tmp.paths)
        defer { reopened.close() }
        let loaded = try reopened.loadPreferences()
        #expect(loaded.retentionDays == 14)
        #expect(loaded.diskQuotaMB == 500)
        #expect(loaded.alwaysPlainText)
        #expect(loaded.ignoreAutoGenerated)
        #expect(loaded.excludeApps.contains { $0.name == "TextEdit" })
        #expect(loaded.activation.displayLabel == "⌥⇧P")
        #expect(loaded.selectedItemID == nil)
    }

    // MARK: Save / order / reopen

    @Test("saved items persist across reopen in newest-first order with all fields")
    func saveAndReopen() throws {
        let tmp = TestSupport.makeTempPaths("persist")
        defer { TestSupport.cleanup(tmp.dir) }
        let aID: String
        let bID: String
        do {
            let store = try SQLiteStore(paths: tmp.paths)
            let a = try simpleItem(store, "第一段文本\n里面有换行", at: 1, sourceName: "备忘录")
            let b = try store.save(capturedText("https://example.com/doc", at: TestSupport.date(2), source: "Safari", bundle: "com.apple.Safari"), now: TestSupport.date(2)).item
            let c = try simpleItem(store, "第三段文本", at: 3)
            aID = a.id
            bID = b.id

            let history = try store.allItems()
            #expect(history.map(\.id) == [c.id, b.id, a.id])
            #expect(history.map(\.plainText) == ["第三段文本", "doc\nhttps://example.com/doc", "第一段文本\n里面有换行"])
            let aReloaded = try #require(try store.item(id: aID))
            #expect(aReloaded.sourceName == "备忘录")
            #expect(aReloaded.sourceBundleID == "com.apple.TextEdit")
            #expect(aReloaded.kind == .text)
            #expect(aReloaded.createdAt == TestSupport.date(1))
            #expect(aReloaded.characterCount == "第一段文本\n里面有换行".count)
            #expect(aReloaded.title == "第一段文本")

            let link = try #require(try store.item(id: bID))
            #expect(link.kind == .link)
            #expect(link.url == "https://example.com/doc")
            #expect(link.title == "doc")
            #expect(link.previewText == "example.com/doc")
            #expect(link.plainText == "doc\nhttps://example.com/doc")
            #expect(link.sourceName == "Safari")

            let board = try #require(try store.board(id: Board.systemID))
            #expect(board.itemIds == [c.id, b.id, a.id])
            #expect(try store.boards().first?.itemIds == [c.id, b.id, a.id])
            store.close()
        }
        let reopened = try SQLiteStore(paths: tmp.paths)
        defer { reopened.close() }
        let items = try reopened.allItems()
        #expect(items.count == 3)
        #expect(items[2].id == aID)
        #expect(items[1].id == bID)
        #expect(items[2].sourceName == "备忘录")
        #expect(try reopened.itemCount() == 3)
    }

    @Test("dedupe by content hash updates time/source, moves to front, keeps pins and board order")
    func dedupe() throws {
        try withStore("dedupe") { store, _, _ in
            let board = try store.createBoard(name: "灵感", colorHex: "#FF6259")
            let other = try simpleItem(store, "其他内容", at: 10)

            let first = try simpleItem(store, "同一段文本", at: 1, sourceName: "TextEdit")
            let pinned = try store.pin(itemID: first.id, toBoard: board.id)
            #expect(pinned.isPinned)
            // Pin another card to the same board to verify board order is preserved on dedupe
            let pinnedOther = try store.pin(itemID: other.id, toBoard: board.id)
            #expect(pinnedOther.pinnedBoardIDs == [board.id])
            let orderBefore = try store.items(inBoard: board.id).map(\.id)
            #expect(orderBefore == [first.id, other.id])

            // Re-copy identical content from 备忘录; now = t2
            let againClip = capturedText("同一段文本", at: TestSupport.date(2), source: "备忘录", bundle: "com.apple.Notes")
            let result = try store.save(againClip, now: TestSupport.date(20))
            #expect(result.didDeduplicate)
            #expect(result.item.id == first.id)
            #expect(result.item.createdAt == TestSupport.date(20))
            #expect(result.item.sourceName == "备忘录")
            #expect(result.item.sourceBundleID == "com.apple.Notes")
            #expect(result.item.isPinned)
            #expect(result.item.pinnedBoardIDs == [board.id])
            #expect(try store.itemCount() == 2)

            // History now has the deduped card first
            let history = try store.allItems()
            #expect(history.map(\.id) == [first.id, other.id])
            // Board order is untouched
            #expect(try store.items(inBoard: board.id).map(\.id) == [first.id, other.id])

            // Third copy from TextEdit, now later
            let third = try store.save(capturedText("同一段文本", at: TestSupport.date(3)), now: TestSupport.date(30))
            #expect(third.didDeduplicate)
            #expect(third.item.id == first.id)
            #expect(third.item.sourceName == "TextEdit")
            #expect(third.item.createdAt == TestSupport.date(30))
            #expect(third.item.pinnedBoardIDs == [board.id])
            #expect(try store.itemCount() == 2)
            // No duplicate rows in SQLite
            let rows = try sqliteScalarInt(tryUnwrapPathsDB(store), "SELECT COUNT(*) FROM items WHERE plain_text = '同一段文本'")
            #expect(rows == 1)
            let hashCount = try sqliteScalarInt(tryUnwrapPathsDB(store), "SELECT COUNT(*) FROM items WHERE content_hash = '\(first.contentHash)'")
            #expect(hashCount == 1)
        }
    }

    private func tryUnwrapPathsDB(_ store: SQLiteStore) -> String {
        store.paths.databaseURL.path
    }

    // MARK: Boards

    @Test("board create validation, rename/recolor, ordering and delete keep history")
    func boardCRUD() throws {
        try withStore("boards") { store, paths, _ in
            // Validation errors match PRD copy
            #expect(throws: StoreError.invalidBoardName(.empty)) {
                _ = try store.createBoard(name: "   ", colorHex: "#FF6259")
            }
            #expect(throws: StoreError.invalidBoardName(.tooLong(16))) {
                _ = try store.createBoard(name: String(repeating: "字", count: 17), colorHex: "#FF6259")
            }
            #expect(throws: StoreError.invalidColorHex("purple")) {
                _ = try store.createBoard(name: "颜色错", colorHex: "purple")
            }
            #expect(throws: StoreError.invalidBoardName(.duplicate("剪贴板历史"))) {
                _ = try store.createBoard(name: "剪贴板历史", colorHex: "#FF6259")
            }

            let ideas = try store.createBoard(name: "  灵感  ", colorHex: "#ff6259")
            #expect(ideas.name == "灵感")
            #expect(ideas.colorHex == "#FF6259")
            #expect(!ideas.isSystem)
            #expect(ideas.sortOrder == 1)
            #expect(ideas.itemIds.isEmpty)

            // duplicate existing board (error carries the normalized attempted name)
            #expect(throws: StoreError.invalidBoardName(.duplicate("灵感"))) {
                _ = try store.createBoard(name: "  灵感 ", colorHex: "#FF9F2E")
            }
            let idea2 = try store.createBoard(name: "工作 区", colorHex: "#2FB4FF")
            let upper = try store.createBoard(name: "IDEA", colorHex: "#63D44F")
            #expect(throws: StoreError.invalidBoardName(.duplicate("idea"))) {
                _ = try store.createBoard(name: "  idea ", colorHex: "#FF9F2E")
            }
            #expect(try store.boards().map(\.name) == ["剪贴板历史", "灵感", "工作 区", "IDEA"])
            #expect(try store.boards().map(\.sortOrder) == [0, 1, 2, 3])

            // Rename + recolour; duplicate name rejected and original kept
            let renamed = try store.updateBoard(id: ideas.id, name: " 新灵感 ", colorHex: "#7C6CFF")
            #expect(renamed.name == "新灵感")
            #expect(renamed.colorHex == "#7C6CFF")
            #expect(throws: StoreError.invalidBoardName(.duplicate("idea"))) {
                _ = try store.updateBoard(id: ideas.id, name: "idea")
            }
            #expect(throws: StoreError.invalidColorHex("nope")) {
                _ = try store.updateBoard(id: ideas.id, colorHex: "nope")
            }
            #expect(try store.board(id: ideas.id)?.name == "新灵感")
            // Same name unchanged is allowed
            let same = try store.updateBoard(id: ideas.id, name: "新灵感")
            #expect(same.name == "新灵感")
            // System board cannot be renamed/deleted/recolored
            #expect(throws: StoreError.systemBoardReadOnly) {
                _ = try store.updateBoard(id: Board.systemID, name: "改名")
            }
            #expect(throws: StoreError.systemBoardReadOnly) {
                _ = try store.deleteBoard(id: Board.systemID)
            }
            // Missing board
            #expect(throws: StoreError.boardNotFound("missing")) {
                _ = try store.updateBoard(id: "missing", name: "x")
            }

            // Pin an item, then delete its board: history card survives, pin removed, lastBoardID resets
            let item = try simpleItem(store, "保留的历史卡", at: 1)
            _ = try store.pin(itemID: item.id, toBoard: ideas.id)
            var boardPrefs = Preferences()
            boardPrefs.lastBoardID = ideas.id
            try store.savePreferences(boardPrefs)
            let deletion = try store.deleteBoard(id: ideas.id)
            #expect(deletion.boardName == "新灵感")
            #expect(deletion.pinCount == 1)
            #expect(try store.item(id: item.id) != nil)
            #expect(try store.item(id: item.id)?.isPinned == false)
            #expect(try store.itemCount() == 1)
            #expect(try store.board(id: ideas.id) == nil)
            #expect(try store.loadPreferences().lastBoardID == Board.systemID)
            #expect(try store.boards().map(\.id) == [Board.systemID, idea2.id, upper.id])

            // Reopen: board names/colors/order persist
            store.close()
            let reopened = try SQLiteStore(paths: paths)
            defer { reopened.close() }
            #expect(try reopened.boards().map(\.name) == ["剪贴板历史", "工作 区", "IDEA"])
            #expect(try reopened.board(id: idea2.id)?.colorHex == "#2FB4FF")
        }
    }

    // MARK: Pins & multi-board & drag order

    @Test("pinning to multiple boards, unpin one/all, system board read-only, drag order persists")
    func pinsAndReordering() throws {
        let tmp = TestSupport.makeTempPaths("pins")
        defer { TestSupport.cleanup(tmp.dir) }
        let ideasID: String
        let workID: String
        let i3: String
        do {
            let store = try SQLiteStore(paths: tmp.paths)
            ideasID = try store.createBoard(name: "灵感", colorHex: "#FF6259").id
            workID = try store.createBoard(name: "工作区", colorHex: "#63D44F").id

            let a = try simpleItem(store, "卡片A", at: 1)
            let b = try simpleItem(store, "卡片B", at: 2)
            let c = try simpleItem(store, "卡片C", at: 3)
            i3 = c.id

            // System board cannot be pinned to / reordered
            #expect(throws: StoreError.systemBoardReadOnly) {
                _ = try store.pin(itemID: a.id, toBoard: Board.systemID)
            }
            #expect(throws: StoreError.systemBoardReadOnly) {
                _ = try store.reorderItems(inBoard: Board.systemID, orderedItemIDs: [a.id, b.id, c.id])
            }
            #expect(throws: StoreError.itemNotFound("missing")) {
                _ = try store.pin(itemID: "missing", toBoard: ideasID)
            }
            #expect(throws: StoreError.boardNotFound("missing")) {
                _ = try store.pin(itemID: a.id, toBoard: "missing")
            }

            // Pin A, B, C to 灵感 in order
            _ = try store.pin(itemID: a.id, toBoard: ideasID)
            _ = try store.pin(itemID: b.id, toBoard: ideasID)
            _ = try store.pin(itemID: c.id, toBoard: ideasID)
            // Pinning again is idempotent (no duplicate membership / reorder)
            _ = try store.pin(itemID: a.id, toBoard: ideasID)
            #expect(try store.items(inBoard: ideasID).map(\.title) == ["卡片A", "卡片B", "卡片C"])
            #expect(try store.board(id: ideasID)?.itemIds == [a.id, b.id, c.id])
            #expect(try store.pinnedCount() == 3)

            // Same card pinned to two boards; removing from one keeps the other
            _ = try store.pin(itemID: b.id, toBoard: workID)
            #expect(try store.pinnedBoardIDs(forItem: b.id).count == 2)
            #expect(Set(try store.pinnedBoardIDs(forItem: b.id)) == Set([ideasID, workID]))
            let unpinnedOne = try store.unpin(itemID: b.id, fromBoard: ideasID)
            #expect(unpinnedOne.isPinned)
            #expect(unpinnedOne.pinnedBoardIDs == [workID])
            #expect(try store.items(inBoard: ideasID).map(\.id) == [a.id, c.id])
            #expect(try store.items(inBoard: workID).map(\.id) == [b.id])
            #expect(try store.itemCount() == 3) // history untouched

            // Drag reorder: b was unpinned from 灵感 above, so 灵感 holds [A, C]; move C before A.
            let reordered = try store.reorderItems(inBoard: ideasID, orderedItemIDs: [c.id, a.id])
            #expect(reordered.map(\.title) == ["卡片C", "卡片A"])
            #expect(throws: StoreError.invalidOrder("卡片列表与该 Pinboard 当前内容不一致")) {
                _ = try store.reorderItems(inBoard: ideasID, orderedItemIDs: [a.id, c.id, b.id])
            }
            // System history order stays newest-first regardless of custom order
            #expect(try store.items(inBoard: Board.systemID).map(\.id) == [c.id, b.id, a.id])

            // unpinAll removes from all boards (取消钉起)
            let cleared = try store.unpinAll(itemID: b.id)
            #expect(!cleared.isPinned)
            #expect(cleared.pinnedBoardIDs.isEmpty)
            #expect(try store.items(inBoard: workID).isEmpty)
            // Pin A to 工作区 too, then 取消钉起 removes it from every board
            _ = try store.pin(itemID: a.id, toBoard: workID)
            #expect(try store.items(inBoard: workID).map(\.id) == [a.id])
            let clearedA = try store.unpinAll(itemID: a.id)
            #expect(!clearedA.isPinned)
            #expect(try store.items(inBoard: workID).isEmpty)
            #expect(try store.items(inBoard: ideasID).map(\.id) == [c.id])
            #expect(try store.items(inBoard: Board.systemID).map(\.id) == [c.id, b.id, a.id])
            store.close()
        }
        // Reopen: [c, a, b] check invalid because unpinAll removed a; recompute below in separate scenario
        let reopened = try SQLiteStore(paths: tmp.paths)
        defer { reopened.close() }
        // After unpinAll(a): 灵感 should be [c]; history still 3 items
        #expect(try reopened.items(inBoard: ideasID).map(\.id) == [i3])
        #expect(try reopened.itemCount() == 3)
    }

    @Test("custom pinboard drag order persists across restart")
    func dragOrderPersistence() throws {
        let tmp = TestSupport.makeTempPaths("drag")
        defer { TestSupport.cleanup(tmp.dir) }
        var boardID = ""
        var ids: [String] = []
        do {
            let store = try SQLiteStore(paths: tmp.paths)
            boardID = try store.createBoard(name: "工作签名", colorHex: "#63D44F").id
            for (idx, text) in ["第一条", "第二条", "第三条", "第四条"].enumerated() {
                let item = try simpleItem(store, text, at: Double(idx))
                ids.append(item.id)
                _ = try store.pin(itemID: item.id, toBoard: boardID)
            }
            #expect(try store.items(inBoard: boardID).map(\.id) == ids)
            // Move 3rd to 1st: [3,1,2,4]
            let newOrder = [ids[2], ids[0], ids[1], ids[3]]
            let after = try store.reorderItems(inBoard: boardID, orderedItemIDs: newOrder)
            #expect(after.map(\.id) == newOrder)
            store.close()
        }
        let reopened = try SQLiteStore(paths: tmp.paths)
        defer { reopened.close() }
        #expect(try reopened.items(inBoard: boardID).map(\.id) == [ids[2], ids[0], ids[1], ids[3]])
        #expect(try reopened.board(id: boardID)?.itemIds == [ids[2], ids[0], ids[1], ids[3]])
        // System board still sorted by most recent copy time
        #expect(try reopened.items(inBoard: Board.systemID).map(\.id) == ids.reversed())
    }

    // MARK: Delete & undo

    @Test("delete + finalize removes row and attachment; undo restores position, pins and selection")
    func deleteAndUndo() throws {
        let tmp = TestSupport.makeTempPaths("undo")
        defer { TestSupport.cleanup(tmp.dir) }
        let store = try SQLiteStore(paths: tmp.paths)
        defer { store.close() }

        let boardA = try store.createBoard(name: "灵感", colorHex: "#FF6259")
        let boardB = try store.createBoard(name: "链接库", colorHex: "#2FB4FF")

        let one = try simpleItem(store, "第一条", at: 1)
        let two = try simpleItem(store, "第二条", at: 2)
        let threeClip = ClipParser.parse(snapshot: TestSupport.snapshot([(.png, TestSupport.makePNGData(width: 16, height: 12))]), source: TestSupport.source("预览", bundle: "com.apple.Preview"), now: TestSupport.date(3))!
        let three = try store.save(threeClip, now: TestSupport.date(3)).item
        #expect(three.attachmentFile != nil)
        let attachmentURL = try #require(store.attachmentURL(for: three))
        #expect(FileManager.default.fileExists(atPath: attachmentURL.path))
        let pngData = try #require(store.attachmentData(for: three))

        _ = try store.pin(itemID: three.id, toBoard: boardA.id)
        _ = try store.pin(itemID: three.id, toBoard: boardB.id)
        _ = try store.pin(itemID: one.id, toBoard: boardA.id)
        #expect(try store.items(inBoard: boardA.id).map(\.id) == [three.id, one.id])
        // Select the image card before deleting
        try store.updatePreferences { $0.selectedItemID = three.id; $0.lastBoardID = boardA.id }

        let historyBefore = try store.allItems().map(\.id)
        #expect(historyBefore == [three.id, two.id, one.id])
        let snapshot = try #require(try store.deleteItem(id: three.id, now: TestSupport.date(50)))
        #expect(snapshot.item.id == three.id)
        #expect(snapshot.originalIndex == 0)
        #expect(snapshot.pinnedBoards.map(\.boardID).sorted() == [boardA.id, boardB.id].sorted())
        #expect(snapshot.wasSelected)
        // Immediately after delete: row gone, pins gone, selection cleared, attachment deferred (kept for undo)
        #expect(try store.item(id: three.id) == nil)
        #expect(try store.itemCount() == 2)
        #expect(try store.items(inBoard: boardA.id).map(\.id) == [one.id])
        #expect(try store.items(inBoard: boardB.id).isEmpty)
        #expect(try store.loadPreferences().selectedItemID == nil)
        #expect(FileManager.default.fileExists(atPath: attachmentURL.path))

        // Undo restores row at original position, pins, board positions and selection; attachment still works
        let restored = try store.undoDelete(snapshot)
        #expect(restored.id == three.id)
        #expect(restored.isPinned)
        #expect(Set(restored.pinnedBoardIDs) == Set([boardA.id, boardB.id]))
        #expect(try store.allItems().map(\.id) == historyBefore)
        #expect(try store.items(inBoard: boardA.id).map(\.id) == [three.id, one.id])
        #expect(try store.items(inBoard: boardB.id).map(\.id) == [three.id])
        #expect(try store.loadPreferences().selectedItemID == three.id)
        #expect(store.attachmentData(for: restored) == pngData)
        // Finalizing a restored snapshot must not delete the live attachment
        try store.finalizeDelete(snapshot)
        #expect(FileManager.default.fileExists(atPath: attachmentURL.path))
        // Undo again is idempotent
        let again = try store.undoDelete(snapshot)
        #expect(again.id == three.id)
        #expect(try store.itemCount() == 3)

        // Delete again and finalize: row gone, pins gone, attachment file actually removed
        let snapshot2 = try #require(try store.deleteItem(id: three.id, now: TestSupport.date(60)))
        #expect(snapshot2.wasSelected)
        try store.finalizeDelete(snapshot2)
        #expect(!FileManager.default.fileExists(atPath: attachmentURL.path))
        #expect(try store.item(id: three.id) == nil)
        #expect(try store.itemCount() == 2)
        #expect(try store.items(inBoard: boardA.id).map(\.id) == [one.id])
        #expect(try store.loadPreferences().selectedItemID == nil)
        // finalize is idempotent
        try store.finalizeDelete(snapshot2)

        // Deleting a non-existent item returns nil
        #expect(try store.deleteItem(id: "nope") == nil)
    }

    @Test("undo restores middle position and pinned order after deleting a middle card")
    func undoMiddlePosition() throws {
        try withStore("undo-middle") { store, _, _ in
            let board = try store.createBoard(name: "板", colorHex: "#7C6CFF")
            let a = try simpleItem(store, "A", at: 1)
            let b = try simpleItem(store, "B", at: 2)
            let c = try simpleItem(store, "C", at: 3)
            _ = try store.pin(itemID: a.id, toBoard: board.id)
            _ = try store.pin(itemID: b.id, toBoard: board.id)
            _ = try store.pin(itemID: c.id, toBoard: board.id)
            // Move b to front: [B, A, C]
            _ = try store.reorderItems(inBoard: board.id, orderedItemIDs: [b.id, a.id, c.id])
            try store.updatePreferences { $0.selectedItemID = b.id }

            let snap = try #require(try store.deleteItem(id: b.id))
            #expect(snap.originalIndex == 1)
            #expect(try store.allItems().map(\.id) == [c.id, a.id])
            #expect(try store.items(inBoard: board.id).map(\.id) == [a.id, c.id])
            let p = snap.pinnedBoards.first
            #expect(p?.boardID == board.id)
            #expect(p?.position == 0)

            _ = try store.undoDelete(snap)
            // History newest-first restored: C(3), B(2), A(1)
            #expect(try store.allItems().map(\.id) == [c.id, b.id, a.id])
            // Board order restored: B back at position 0 before A and C
            #expect(try store.items(inBoard: board.id).map(\.id) == [b.id, a.id, c.id])
            #expect(try store.loadPreferences().selectedItemID == b.id)
        }
    }

    @Test("undo when identical content was re-copied after delete merges pins instead of duplicating (unique hash)")
    func undoWithRecopiedContent() throws {
        try withStore("undo-hash") { store, _, _ in
            let board = try store.createBoard(name: "板", colorHex: "#63D44F")
            let item = try simpleItem(store, "重复内容", at: 1)
            _ = try store.pin(itemID: item.id, toBoard: board.id)
            let snap = try #require(try store.deleteItem(id: item.id))
            let recopied = try store.save(capturedText("重复内容", at: TestSupport.date(5)), now: TestSupport.date(5))
            #expect(!recopied.didDeduplicate)
            #expect(recopied.item.id != item.id)
            let merged = try store.undoDelete(snap)
            #expect(merged.id == recopied.item.id) // merged into the newer card
            #expect(try store.itemCount() == 1)
            #expect(merged.isPinned)
            #expect(merged.pinnedBoardIDs == [board.id])
        }
    }

    // MARK: Remove from board

    @Test("remove item from custom board keeps history; undo restores position and pin")
    func removeFromBoardUndo() throws {
        try withStore("remove-board") { store, _, _ in
            let a = try store.createBoard(name: "板A", colorHex: "#FF6259")
            let b = try store.createBoard(name: "板B", colorHex: "#63D44F")
            let x = try simpleItem(store, "X卡", at: 1)
            let y = try simpleItem(store, "Y卡", at: 2)
            let z = try simpleItem(store, "Z卡", at: 3)
            _ = try store.pin(itemID: x.id, toBoard: a.id)
            _ = try store.pin(itemID: y.id, toBoard: a.id)
            _ = try store.pin(itemID: z.id, toBoard: a.id)
            _ = try store.pin(itemID: y.id, toBoard: b.id)
            // Reorder board A to [Y, Z, X]
            _ = try store.reorderItems(inBoard: a.id, orderedItemIDs: [y.id, z.id, x.id])
            try store.updatePreferences { $0.selectedItemID = y.id }

            let removal = try #require(try store.removeItemFromBoard(itemID: y.id, boardID: a.id))
            #expect(removal.position == 0)
            #expect(removal.wasSelected)
            // Removed from A only; history and board B keep it with its pin
            #expect(try store.items(inBoard: a.id).map(\.id) == [z.id, x.id])
            #expect(try store.item(id: y.id)?.pinnedBoardIDs == [b.id])
            #expect(try store.itemCount() == 3)
            #expect(try store.items(inBoard: Board.systemID).contains { $0.id == y.id })
            // Not a member anymore → nil
            #expect(try store.removeItemFromBoard(itemID: y.id, boardID: a.id) == nil)
            // System board cannot use removeItemFromBoard
            #expect(throws: StoreError.systemBoardReadOnly) {
                _ = try store.removeItemFromBoard(itemID: y.id, boardID: Board.systemID)
            }

            // Undo restores Y at original index 0 in board A and keeps board B pin
            let restored = try store.undoRemoveFromBoard(removal)
            #expect(restored.id == y.id)
            #expect(Set(restored.pinnedBoardIDs) == Set([a.id, b.id]))
            #expect(try store.items(inBoard: a.id).map(\.id) == [y.id, z.id, x.id])
            #expect(try store.items(inBoard: b.id).map(\.id) == [y.id])
            #expect(try store.loadPreferences().selectedItemID == y.id)

            // Undo when the board was deleted in the meantime throws boardNotFound
            let removal2 = try #require(try store.removeItemFromBoard(itemID: z.id, boardID: a.id))
            _ = try store.deleteBoard(id: a.id)
            #expect(throws: StoreError.boardNotFound(a.id)) {
                _ = try store.undoRemoveFromBoard(removal2)
            }
            #expect(try store.item(id: z.id) != nil)
        }
    }

    @Test("deleting several items at once: one undo restores content, pins and board order")
    func batchDeleteAndUndo() throws {
        try withStore("batch-delete") { store, _, _ in
            let board = try store.createBoard(name: "板", colorHex: "#FF6259")
            let ids = try (0..<6).map { try simpleItem(store, "卡\($0)", at: Double($0)).id }
            for id in ids { _ = try store.pin(itemID: id, toBoard: board.id) }
            try store.updatePreferences { $0.selectedItemID = ids[3] }
            func boardOrder() throws -> [String] { try store.items(inBoard: board.id).map(\.id) }
            let history = try store.items(inBoard: Board.systemID).map(\.id)

            // Scattered cards, not in board order.
            let batch = [ids[4], ids[0], ids[3], ids[1]]
            let deleted = try store.deleteItems(ids: batch + ["missing"])
            #expect(deleted.map(\.item.id) == batch)
            #expect(try boardOrder() == [ids[2], ids[5]])
            #expect(try store.loadPreferences().selectedItemID == nil)
            #expect(try store.undoDelete(deleted).count == 4)
            #expect(try boardOrder() == ids)
            #expect(try store.items(inBoard: Board.systemID).map(\.id) == history)
            #expect(try store.loadPreferences().selectedItemID == ids[3])

            let removed = try store.removeItemsFromBoard(itemIDs: batch, boardID: board.id)
            #expect(removed.count == 4)
            #expect(try store.itemCount() == 6)
            #expect(try boardOrder() == [ids[2], ids[5]])
            try store.undoRemoveFromBoard(removed)
            #expect(try boardOrder() == ids)

            // A single undo also keeps its place when an earlier removal left a gap.
            _ = try store.removeItemFromBoard(itemID: ids[0], boardID: board.id)
            _ = try store.removeItemFromBoard(itemID: ids[1], boardID: board.id)
            let last = try #require(try store.removeItemFromBoard(itemID: ids[4], boardID: board.id))
            _ = try store.undoRemoveFromBoard(last)
            #expect(try boardOrder() == [ids[2], ids[3], ids[4], ids[5]])
        }
    }

    // MARK: Clear history

    @Test("clear history deletes unpinned rows + attachments and keeps pinned items")
    func clearHistory() throws {
        let tmp = TestSupport.makeTempPaths("clear")
        defer { TestSupport.cleanup(tmp.dir) }
        let store = try SQLiteStore(paths: tmp.paths)
        defer { store.close() }
        let board = try store.createBoard(name: "灵感", colorHex: "#FF6259")

        let plain1 = try simpleItem(store, "未钉起1", at: 1)
        let plain2 = try simpleItem(store, "未钉起2", at: 2)
        let plainImageClip = ClipParser.parse(snapshot: TestSupport.snapshot([(.png, TestSupport.makePNGData(width: 10, height: 10))]), source: TestSupport.source("预览", bundle: "com.apple.Preview"), now: TestSupport.date(2.5))!
        let plainImage = try store.save(plainImageClip, now: TestSupport.date(2.5)).item
        let imageURL = try #require(store.attachmentURL(for: plainImage))
        let pinnedA = try simpleItem(store, "钉起A", at: 3)
        let pinnedB = try simpleItem(store, "钉起B", at: 4)
        _ = try store.pin(itemID: pinnedA.id, toBoard: board.id)
        _ = try store.pin(itemID: pinnedB.id, toBoard: board.id)
        try store.updatePreferences { $0.selectedItemID = plain2.id; $0.lastBoardID = board.id }
        #expect(try store.itemCount() == 5)

        let plan = try store.planClearHistory()
        #expect(plan.itemsToDelete.count == 3)
        #expect(Set(plan.itemsToDelete.map(\.id)) == Set([plain1.id, plain2.id, plainImage.id]))
        #expect(plan.keptPinnedCount == 2)
        #expect(plan.confirmationMessage.contains("3 条未钉起"))
        #expect(plan.confirmationMessage.contains("已钉起的 2 条会保留"))
        // plan does not mutate
        #expect(try store.itemCount() == 5)

        let result = try store.clearHistory()
        #expect(result.deletedCount == 3)
        #expect(result.keptPinnedCount == 2)
        #expect(result.message == "已清除 3 条历史记录，Pinboard 中的内容已保留")
        #expect(try store.itemCount() == 2)
        #expect(try store.item(id: plain1.id) == nil)
        #expect(try store.item(id: plain1.id) == nil)
        #expect(try store.item(id: plainImage.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: imageURL.path))
        #expect(try store.item(id: pinnedA.id) != nil)
        #expect(try store.item(id: pinnedB.id) != nil)
        #expect(try store.items(inBoard: Board.systemID).map(\.id) == [pinnedB.id, pinnedA.id])
        #expect(try store.items(inBoard: board.id).map(\.id) == [pinnedA.id, pinnedB.id])
        #expect(try store.loadPreferences().selectedItemID == nil)
        #expect(try store.loadPreferences().lastBoardID == board.id)
        // Rows are actually gone in SQLite
        let rows = try sqliteScalarInt(tmp.paths.databaseURL.path, "SELECT COUNT(*) FROM items")
        #expect(rows == 2)

        // Second clear: nothing unpinned → friendly no-op
        let second = try store.clearHistory()
        #expect(second.deletedCount == 0)
        #expect(second.keptPinnedCount == 2)
        #expect(second.message.contains("没有未钉起的历史记录可清除"))
        #expect(try store.itemCount() == 2)

        // Clear when completely empty
        _ = try store.unpinAll(itemID: pinnedA.id)
        _ = try store.unpinAll(itemID: pinnedB.id)
        let third = try store.clearHistory()
        #expect(third.deletedCount == 2)
        #expect(third.keptPinnedCount == 0)
        #expect(third.message == "已清除 2 条历史记录")
        let fourth = try store.clearHistory()
        #expect(fourth.deletedCount == 0)
        #expect(fourth.message == "历史记录已经是空的。")
        let emptyPlan = try store.planClearHistory()
        #expect(!emptyPlan.hasAnythingToClear)
        #expect(emptyPlan.confirmationMessage == "历史记录已经是空的。")
    }

    // MARK: Attachments, rich text/image persistence, orphan purge

    @Test("image and rich text payloads persist as attachment files and survive reopen")
    func attachmentPersistence() throws {
        let tmp = TestSupport.makeTempPaths("attachments")
        defer { TestSupport.cleanup(tmp.dir) }
        let png = TestSupport.makePNGData(width: 44, height: 28)
        let imageClip = try #require(ClipParser.parse(snapshot: TestSupport.snapshot([(.png, png)]), source: TestSupport.source("预览", bundle: "com.apple.Preview"), now: TestSupport.date(1)))
        let rtfData = Data(TestSupport.styledRTF.utf8)
        let richClip = try #require(ClipParser.parse(snapshot: TestSupport.snapshot([(.rtf, rtfData)]), source: TestSupport.source("备忘录", bundle: "com.apple.Notes"), now: TestSupport.date(2)))
        let imageID: String
        let richID: String
        do {
            let store = try SQLiteStore(paths: tmp.paths)
            let image = try store.save(imageClip, now: TestSupport.date(1)).item
            let rich = try store.save(richClip, now: TestSupport.date(2)).item
            imageID = image.id
            richID = rich.id
            #expect(image.kind == .image)
            #expect(image.imageSize == PixelSize(width: 44, height: 28))
            #expect(image.attachmentFile?.hasPrefix(image.id) == true)
            #expect(image.attachmentFile?.hasSuffix(".png") == true)
            #expect(image.attachmentType == "public.png")
            #expect(store.attachmentData(for: image) == png)
            let imageFileURL = try #require(store.attachmentURL(for: image))
            #expect(imageFileURL.path.hasPrefix(tmp.paths.attachmentsDirectory.path))

            #expect(rich.kind == .richText)
            #expect(rich.attachmentType == "public.rtf")
            #expect(rich.attachmentFile?.hasSuffix(".rtf") == true)
            #expect(store.attachmentData(for: rich) == rtfData)
            store.close()
        }
        let reopened = try SQLiteStore(paths: tmp.paths)
        defer { reopened.close() }
        let image = try #require(try reopened.item(id: imageID))
        let rich = try #require(try reopened.item(id: richID))
        #expect(reopened.attachmentData(for: image) == png)
        #expect(reopened.attachmentData(for: rich) == rtfData)
        #expect(image.imageSize == PixelSize(width: 44, height: 28))
        #expect(rich.characterCount == rich.plainText.count)
        #expect(rich.files.isEmpty)
    }

    @Test("orphan attachments are purged on open; referenced files are kept; deleted attachments not resurrected")
    func orphanCleanup() throws {
        let tmp = TestSupport.makeTempPaths("orphan")
        defer { TestSupport.cleanup(tmp.dir) }
        var keptName = ""
        do {
            let store = try SQLiteStore(paths: tmp.paths)
            let clip = try #require(ClipParser.parse(snapshot: TestSupport.snapshot([(.png, TestSupport.makePNGData(width: 8, height: 8))]), source: TestSupport.source("预览", bundle: "com.apple.Preview"), now: TestSupport.date(0)))
            keptName = try #require(try store.save(clip).item.attachmentFile)
            store.close()
        }
        // Plant an orphan file and a subdirectory
        let orphan = tmp.paths.attachmentsDirectory.appendingPathComponent("orphan-123.png")
        try Data("orphan".utf8).write(to: orphan)
        let orphan2 = tmp.paths.attachmentsDirectory.appendingPathComponent("stale.bin")
        try Data("stale".utf8).write(to: orphan2)
        let subdir = tmp.paths.attachmentsDirectory.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: subdir, withIntermediateDirectories: true)

        let reopened = try SQLiteStore(paths: tmp.paths)
        defer { reopened.close() }
        #expect(reopened.orphanCleanup.sorted() == ["orphan-123.png", "stale.bin"])
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        #expect(!FileManager.default.fileExists(atPath: orphan2.path))
        #expect(FileManager.default.fileExists(atPath: tmp.paths.attachmentsDirectory.appendingPathComponent(keptName).path))
        #expect(FileManager.default.fileExists(atPath: subdir.path))
    }

    // MARK: Corrupt DB recovery

    @Test("corrupt database file is backed up and a fresh empty DB is created")
    func corruptRecovery() throws {
        let tmp = TestSupport.makeTempPaths("corrupt")
        defer { TestSupport.cleanup(tmp.dir) }
        try FileManager.default.createDirectory(at: tmp.dir, withIntermediateDirectories: true)
        let garbage = Data("this is not a sqlite database at all".utf8) + Data(repeating: 0xFF, count: 256)
        try garbage.write(to: tmp.paths.databaseURL)

        let store = try SQLiteStore(paths: tmp.paths)
        defer { store.close() }
        let recovery = try #require(store.recovery)
        #expect(recovery.movedFiles.contains("clipora.sqlite"))
        let backupFile = recovery.backupDirectory.appendingPathComponent("clipora.sqlite")
        #expect(FileManager.default.fileExists(atPath: backupFile.path))
        #expect(try Data(contentsOf: backupFile) == garbage)
        #expect(try store.itemCount() == 0)
        #expect(try store.loadPreferences() == Preferences())
        #expect(try store.integrityCheck() == true)
        #expect(try store.boards().map(\.name) == ["剪贴板历史"])

        // New DB is usable
        let item = try simpleItem(store, "恢复后可用", at: 1)
        #expect(try store.item(id: item.id)?.plainText == "恢复后可用")
        store.close()

        // Reopen normally: no further recovery
        let reopened = try SQLiteStore(paths: tmp.paths)
        defer { reopened.close() }
        #expect(reopened.recovery == nil)
        #expect(try reopened.itemCount() == 1)
    }

    @Test("unsupported schema version is backed up and recreated (migration safety)")
    func unsupportedSchemaRecovery() throws {
        let tmp = TestSupport.makeTempPaths("schema-newer")
        defer { TestSupport.cleanup(tmp.dir) }
        try FileManager.default.createDirectory(at: tmp.dir, withIntermediateDirectories: true)
        // Create a valid SQLite file that claims schema version 99
        try sqliteExec(tmp.paths.databaseURL.path, "CREATE TABLE schema_version(version INTEGER NOT NULL); INSERT INTO schema_version(version) VALUES(99);")
        let store = try SQLiteStore(paths: tmp.paths)
        defer { store.close() }
        let recovery = try #require(store.recovery)
        #expect(recovery.reason.contains("数据库版本") || recovery.reason.contains("99"))
        #expect(recovery.movedFiles.contains("clipora.sqlite"))
        #expect(store.schemaVersion == 1)
        #expect(try store.itemCount() == 0)
        #expect(try store.integrityCheck() == true)
    }

    @Test("missing schema_version table in a foreign DB is treated as corrupt and recovered")
    func foreignDatabaseRecovery() throws {
        let tmp = TestSupport.makeTempPaths("foreign-db")
        defer { TestSupport.cleanup(tmp.dir) }
        try FileManager.default.createDirectory(at: tmp.dir, withIntermediateDirectories: true)
        try sqliteExec(tmp.paths.databaseURL.path, "CREATE TABLE something_else(x INTEGER); INSERT INTO something_else(x) VALUES(1);")
        let store = try SQLiteStore(paths: tmp.paths)
        defer { store.close() }
        #expect(store.recovery != nil)
        #expect(store.schemaVersion == 1)
        #expect(try store.itemCount() == 0)
    }

    @Test("delete is committed to SQLite: reopen after delete shows no ghost card")
    func deleteCommitsAcrossReopen() throws {
        let tmp = TestSupport.makeTempPaths("delete-reopen")
        defer { TestSupport.cleanup(tmp.dir) }
        var deletedID = ""
        do {
            let store = try SQLiteStore(paths: tmp.paths)
            _ = try simpleItem(store, "保留", at: 1)
            let b = try simpleItem(store, "删除", at: 2)
            deletedID = b.id
            let snap = try #require(try store.deleteItem(id: b.id))
            _ = snap
            store.close()
        }
        let reopened = try SQLiteStore(paths: tmp.paths)
        defer { reopened.close() }
        #expect(try reopened.item(id: deletedID) == nil)
        #expect(try reopened.allItems().map(\.plainText) == ["保留"])
        #expect(try reopened.itemCount() == 1)
        #expect(try reopened.integrityCheck() == true)
    }

    @Test("closed store throws databaseClosed")
    func closedStore() throws {
        let tmp = TestSupport.makeTempPaths("closed")
        defer { TestSupport.cleanup(tmp.dir) }
        let store = try SQLiteStore(paths: tmp.paths)
        store.close()
        #expect(throws: StoreError.databaseClosed) { _ = try store.itemCount() }
        #expect(throws: StoreError.databaseClosed) { _ = try store.loadPreferences() }
        #expect(throws: StoreError.databaseClosed) { _ = try store.allItems() }
    }
}

// MARK: - Raw sqlite helpers for assertions

private func sqliteTableNames(_ path: String) throws -> [String] {
    var db: OpaquePointer?
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return [] }
    defer { sqlite3_close(db) }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type='table'", -1, &stmt, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_finalize(stmt) }
    var names: [String] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
        if let c = sqlite3_column_text(stmt, 0) { names.append(String(cString: c)) }
    }
    return names
}

private func sqliteScalarInt(_ path: String, _ sql: String) throws -> Int {
    var db: OpaquePointer?
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return -1 }
    defer { sqlite3_close(db) }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return -1 }
    defer { sqlite3_finalize(stmt) }
    if sqlite3_step(stmt) == SQLITE_ROW { return Int(sqlite3_column_int64(stmt, 0)) }
    return -1
}

private func sqliteScalarText(_ path: String, _ sql: String) throws -> String {
    var db: OpaquePointer?
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return "" }
    defer { sqlite3_close(db) }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return "" }
    defer { sqlite3_finalize(stmt) }
    if sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) { return String(cString: c) }
    return ""
}

private func sqliteExec(_ path: String, _ sql: String) throws {
    var db: OpaquePointer?
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK, let db else { return }
    defer { sqlite3_close(db) }
    sqlite3_exec(db, sql, nil, nil, nil)
}

