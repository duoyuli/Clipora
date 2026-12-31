import Testing
import Foundation
import AppKit
import SQLite3
@testable import CliporaCore

@Suite("Text in images: reading, storing, searching")
struct ImageTextTests {
    private func withStore(_ body: (SQLiteStore, AppPaths) throws -> Void) throws {
        let tmp = TestSupport.makeTempPaths("image-text")
        defer { TestSupport.cleanup(tmp.dir) }
        let store = try SQLiteStore(paths: tmp.paths)
        defer { store.close() }
        try body(store, tmp.paths)
    }

    private func save(_ store: SQLiteStore, _ data: Data, at t: Double) throws -> ClipItem {
        let clip = try #require(TestSupport.parse(TestSupport.snapshot([(.png, data)]), now: TestSupport.date(t)))
        return try store.save(clip, now: TestSupport.date(t)).item
    }

    private func image(_ store: SQLiteStore, _ n: Int) throws -> ClipItem {
        try save(store, TestSupport.makePNGData(width: 20 + n, height: 20), at: Double(n))
    }

    private func png(_ lines: [String], width: Int, height: Int, fontSize: CGFloat) throws -> Data {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        for (n, line) in lines.enumerated() {
            (line as NSString).draw(at: NSPoint(x: 60, y: CGFloat(height) - CGFloat(n + 1) * fontSize * 2),
                withAttributes: [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.black])
        }
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    @Test("Chinese and English are read, also in a 5K screenshot; other files give nothing")
    func reading() throws {
        let dir = TestSupport.makeTempDirectory("read")
        defer { TestSupport.cleanup(dir) }
        func read(_ data: Data) throws -> String {
            let url = dir.appendingPathComponent("\(UUID()).png")
            try data.write(to: url)
            return ImageText.read(url)
        }
        for (width, height) in [(900, 300), (5120, 2880)] {
            let text = try read(png(["项目进度会议纪要", "Quarterly budget review"], width: width, height: height, fontSize: 28))
            #expect(text.contains("项目进度会议纪要") && text.contains("Quarterly budget review"), "\(width): \(text)")
        }
        #expect(try read(Data("not an image".utf8)) == "")
        #expect(ImageText.read(dir.appendingPathComponent("missing.png")) == "")
    }

    @Test("only the helper argument starts helper mode")
    func helperMode() {
        #expect(!ImageText.runAsHelper(arguments: ["Clipora"]))
        #expect(!ImageText.runAsHelper(arguments: ["Clipora", "--data-dir", ImageText.argument]))
        #expect(ImageText.runAsHelper(arguments: ["Clipora", ImageText.argument]))
        #expect(ImageText.parse(Data("\"a\\nb\"\n\"\"\n".utf8)) == ["a\nb", ""])
    }

    @Test("stored text is found by searching, whatever spaces were recognized")
    func searching() throws {
        try withStore { store, _ in
            let item = try image(store, 1)
            _ = try image(store, 2)
            try store.setImageText("发布于 2 分钟前\nInvoice Total", forItem: item.id)
            let all = try store.allItems()
            for query in ["2分钟前", "发布于 2", "invoice", "分钟前 total"] {
                #expect(ClipSearch.filter(all, query: query).map(\.id) == [item.id], "\(query)")
            }
            #expect(ClipSearch.filter(all, query: "receipt").isEmpty)
        }
    }

    @Test("text goes with its image and comes back with undo")
    func deleting() throws {
        try withStore { store, _ in
            let item = try image(store, 1)
            try store.setImageText("hello", forItem: item.id)
            let board = try store.createBoard(name: "Often")
            _ = try store.pin(itemID: item.id, toBoard: board.id)
            #expect(try store.items(inBoard: board.id).map(\.imageText) == ["hello"])
            let snapshot = try #require(try store.deleteItem(id: item.id))
            #expect(try store.imageTextsUnlocked().isEmpty)
            // Too late: the image was deleted while it was being read.
            try store.setImageText("late", forItem: item.id)
            #expect(try store.imageTextsUnlocked().isEmpty)
            _ = try store.undoDelete(snapshot)
            #expect(try store.item(id: item.id)?.imageText == "hello")
        }
    }

    @Test("a database from before this feature opens and its images are caught up")
    func olderDatabase() throws {
        let tmp = TestSupport.makeTempPaths("older")
        defer { TestSupport.cleanup(tmp.dir) }
        let first = try SQLiteStore(paths: tmp.paths)
        let item = try image(first, 1)
        first.close()
        var db: OpaquePointer?
        #expect(sqlite3_open(tmp.paths.databaseURL.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "DROP TABLE image_text", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let store = try SQLiteStore(paths: tmp.paths)
        defer { store.close() }
        #expect(try store.imagesWithoutText(limit: 10).map(\.id) == [item.id])
    }

    @Test("a batch reads the newest images once and leaves the rest for the next")
    func batches() throws {
        try withStore { store, _ in
            for n in 0..<(ImageTextIndexer.batchSize + 3) { _ = try image(store, n) }
            _ = try store.save(TestSupport.textCaptured("text"), now: TestSupport.date(999))
            var sizes: [Int] = []
            let indexer = ImageTextIndexer(store: store) { urls in
                #expect(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
                sizes.append(urls.count)
                return urls.map { _ in "" }
            }
            // The rest of a backlog follows soon, then it is every ten minutes again.
            #expect(indexer.readBatch())
            for _ in 0..<3 { #expect(!indexer.readBatch()) }
            #expect(sizes == [ImageTextIndexer.batchSize, 3])
        }
    }

    @Test("an image that ends the reader is skipped; a reader that can't start changes nothing")
    func failures() throws {
        try withStore { store, _ in
            let items = try (0..<4).map { try image(store, $0) }
            ImageTextIndexer(store: store) { _ in nil }.readBatch()
            #expect(!ImageTextIndexer(store: store) { _ in nil }.readBatch())
            #expect(try store.imagesWithoutText(limit: 10).count == 4)
            // Newest first: 3 is read, 2 crashes.
            ImageTextIndexer(store: store) { _ in ["three"] }.readBatch()
            #expect(try store.imagesWithoutText(limit: 10).map(\.id) == [items[1].id, items[0].id])
            #expect(try store.item(id: items[3].id)?.imageText == "three")

            let stopped = ImageTextIndexer(store: store) { $0.map { _ in "late" } }
            stopped.stop()
            stopped.readBatch()
            #expect(try store.imagesWithoutText(limit: 10).count == 2)
        }
    }
}
