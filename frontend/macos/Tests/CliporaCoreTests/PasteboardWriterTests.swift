import Testing
import Foundation
import AppKit
@testable import CliporaCore

@Suite("Pasteboard writer: named pasteboards only, never general")
struct PasteboardWriterTests {

    private func makeItem(from clip: CapturedClip, store: SQLiteStore? = nil) -> ClipItem {
        ClipItem(
            id: UUID().uuidString,
            kind: clip.kind,
            title: clip.title,
            plainText: clip.plainText,
            previewText: clip.previewText,
            sourceName: clip.sourceName,
            sourceBundleID: clip.sourceBundleID,
            createdAt: clip.createdAt,
            contentHash: clip.contentHash,
            byteSize: clip.byteSize,
            url: clip.url,
            files: clip.files,
            imageSize: clip.imageSize,
            characterCount: clip.characterCount,
            attachmentFile: nil,
            attachmentType: clip.payloadType,
            truncated: clip.truncated
        )
    }

    @Test("text writes string content + own marker and returns new changeCount (E-5)")
    func writeText() throws {
        let pb = NamedPasteboard("text")
        let before = pb.pasteboard.changeCount
        let clip = TestSupport.textCaptured("你好 Clipora\n第二行")
        let item = makeItem(from: clip)
        let result = PasteboardWriter.write(item: item, payloadData: nil, mode: .original, to: pb.pasteboard)
        #expect(result.didWrite)
        #expect(result.changeCount == pb.pasteboard.changeCount)
        #expect(result.changeCount > before)
        #expect(result.ownMarkerWritten)
        #expect(result.notices.isEmpty)
        #expect(result.kind == .text)
        #expect(result.mode == .original)

        let snapshot = ClipboardSnapshot.read(from: pb.pasteboard)
        #expect(snapshot.string(for: .string) == "你好 Clipora\n第二行")
        #expect(snapshot.hasType(PasteboardMarkers.ownWrite))
        #expect(snapshot.changeCount == result.changeCount)

        // Same result in plain-text mode for text
        let plain = PasteboardWriter.write(item: item, payloadData: nil, mode: .plainText, to: pb.pasteboard)
        #expect(plain.didWrite)
        #expect(plain.changeCount > result.changeCount)
        #expect(ClipboardSnapshot.read(from: pb.pasteboard).string(for: .string) == item.plainText)
    }

    @Test("link writes title + URL plain text representation")
    func writeLink() throws {
        let pb = NamedPasteboard("link")
        let clip = try #require(TestSupport.parse(TestSupport.textSnapshot("https://kyoto-autumn.jp/route/2026")))
        let item = makeItem(from: clip)
        let result = PasteboardWriter.write(item: item, payloadData: nil, mode: .original, to: pb.pasteboard)
        #expect(result.didWrite)
        let snapshot = ClipboardSnapshot.read(from: pb.pasteboard)
        #expect(snapshot.string(for: .string) == "kyoto-autumn.jp\nhttps://kyoto-autumn.jp/route/2026")
        #expect(snapshot.hasType(PasteboardMarkers.ownWrite))

        let plain = PasteboardWriter.write(item: item, payloadData: nil, mode: .plainText, to: pb.pasteboard)
        #expect(plain.didWrite)
        #expect(ClipboardSnapshot.read(from: pb.pasteboard).string(for: .string) == item.plainText)
    }

    @Test("rich text: original writes public.rtf + plain fallback; plain mode writes text only (AC-24)")
    func writeRichText() throws {
        let pb = NamedPasteboard("rtf")
        let rtfData = Data(TestSupport.styledRTF.utf8)
        let snapshot = TestSupport.snapshot([(.rtf, rtfData), (.string, Data("Styled Red Headline\nSecond line".utf8))])
        let clip = try #require(TestSupport.parse(snapshot))
        let item = makeItem(from: clip)

        let original = PasteboardWriter.write(item: item, payloadData: rtfData, mode: .original, to: pb.pasteboard)
        #expect(original.didWrite)
        #expect(!original.usedPlainTextFallbackForRichText)
        let readOriginal = ClipboardSnapshot.read(from: pb.pasteboard)
        #expect(readOriginal.data(for: .rtf) == rtfData)
        #expect(readOriginal.string(for: .string)?.contains("Styled Red Headline") == true)
        #expect(readOriginal.hasType(PasteboardMarkers.ownWrite))

        // Plain-text variant: no RTF type, only plain text
        let plain = PasteboardWriter.write(item: item, payloadData: rtfData, mode: .plainText, to: pb.pasteboard)
        #expect(plain.didWrite)
        let readPlain = ClipboardSnapshot.read(from: pb.pasteboard)
        #expect(!readPlain.hasType(.rtf))
        #expect(readPlain.string(for: .string)?.contains("Styled Red Headline") == true)
        #expect(readPlain.string(for: .string)?.contains("Second line") == true)
        #expect(readPlain.hasType(PasteboardMarkers.ownWrite))

        // Missing payload in original mode degrades to plain text with notice
        let fallback = PasteboardWriter.write(item: item, payloadData: nil, mode: .original, to: pb.pasteboard)
        #expect(fallback.didWrite)
        #expect(fallback.usedPlainTextFallbackForRichText)
        #expect(!fallback.notices.isEmpty)
        let readFallback = ClipboardSnapshot.read(from: pb.pasteboard)
        #expect(!readFallback.hasType(.rtf))
        #expect(readFallback.string(for: .string) == item.plainText)
    }

    @Test("image: original and plain mode both write the image; plain mode reports imageWithoutPlainTextForm (AC-25)")
    func writeImage() throws {
        let pb = NamedPasteboard("image")
        let png = TestSupport.makePNGData(width: 30, height: 18)
        let clip = try #require(TestSupport.parse(TestSupport.snapshot([(.png, png)])))
        let item = makeItem(from: clip)
        #expect(item.attachmentType == "public.png")

        let original = PasteboardWriter.write(item: item, payloadData: png, mode: .original, to: pb.pasteboard)
        #expect(original.didWrite)
        #expect(!original.imageWithoutPlainTextForm)
        #expect(original.notices.isEmpty)
        let readOriginal = ClipboardSnapshot.read(from: pb.pasteboard)
        #expect(readOriginal.data(for: .png) == png)
        #expect(!readOriginal.hasType(.string))
        #expect(readOriginal.hasType(PasteboardMarkers.ownWrite))
        // Round-trip through parser
        let reparsed = try #require(ClipParser.parse(snapshot: readOriginal, source: CaptureSource(appName: "Clipora")))
        #expect(reparsed.kind == .image)
        #expect(reparsed.imageSize == PixelSize(width: 30, height: 18))

        let plain = PasteboardWriter.write(item: item, payloadData: png, mode: .plainText, to: pb.pasteboard)
        #expect(plain.didWrite)
        #expect(plain.imageWithoutPlainTextForm)
        #expect(plain.notices == ["图片无纯文本形式，已复制原图"])
        let readPlain = ClipboardSnapshot.read(from: pb.pasteboard)
        #expect(readPlain.data(for: .png) == png)

        // Unavailable payload: no fake success
        let missing = PasteboardWriter.write(item: item, payloadData: nil, mode: .original, to: pb.pasteboard)
        #expect(!missing.didWrite)
        #expect(!missing.ownMarkerWritten)
        #expect(missing.notices.contains { $0.contains("图片数据不可用") })
        #expect(missing.changeCount == pb.pasteboard.changeCount)
    }

    @Test("files: multi-file original writes file URLs; missing files skipped with notices; plain writes paths")
    func writeFiles() throws {
        let dir = TestSupport.makeTempDirectory("write-files")
        defer { TestSupport.cleanup(dir) }
        let a = TestSupport.makeTempFile(in: dir, name: "a.txt", contents: "aaa")
        let b = TestSupport.makeTempFile(in: dir, name: "b.txt", contents: "bbb")
        let aURL = Data(URL(fileURLWithPath: a.path).absoluteString.utf8)
        let bURL = Data(URL(fileURLWithPath: b.path).absoluteString.utf8)
        let multiSnapshot = ClipboardSnapshot(entries: [
            ClipboardSnapshot.Entry(types: [.fileURL], data: [.fileURL: aURL]),
            ClipboardSnapshot.Entry(types: [.fileURL], data: [.fileURL: bURL])
        ])
        let clip = try #require(TestSupport.parse(multiSnapshot))
        let item = makeItem(from: clip)

        let pb = NamedPasteboard("files")
        let original = PasteboardWriter.write(item: item, payloadData: nil, mode: .original, to: pb.pasteboard)
        #expect(original.didWrite)
        #expect(original.skippedFiles.isEmpty)
        #expect(original.notices.isEmpty)
        let read = ClipboardSnapshot.read(from: pb.pasteboard)
        let fileEntries = read.allData(for: .fileURL)
        #expect(fileEntries.count == 2)
        #expect(read.hasType(PasteboardMarkers.ownWrite))
        // Round-trip parse sees both existing files
        let reparsed = try #require(ClipParser.parse(snapshot: read, source: CaptureSource(appName: "访达")))
        #expect(reparsed.kind == .file)
        #expect(reparsed.files.map(\.name) == ["a.txt", "b.txt"])

        // Plain-text mode writes newline-separated paths only (no file URLs)
        let plain = PasteboardWriter.write(item: item, payloadData: nil, mode: .plainText, to: pb.pasteboard)
        #expect(plain.didWrite)
        let readPlain = ClipboardSnapshot.read(from: pb.pasteboard)
        #expect(!readPlain.hasType(.fileURL))
        #expect(readPlain.string(for: .string) == "\(a.path)\n\(b.path)")
        #expect(readPlain.hasType(PasteboardMarkers.ownWrite))

        // Delete one file → skipped with notice; remaining file still written
        try FileManager.default.removeItem(at: b)
        let partial = PasteboardWriter.write(item: item, payloadData: nil, mode: .original, to: pb.pasteboard)
        #expect(partial.didWrite)
        #expect(partial.skippedFiles == ["b.txt"])
        #expect(partial.notices.contains { $0.contains("b.txt") })
        let readPartial = ClipboardSnapshot.read(from: pb.pasteboard)
        #expect(readPartial.allData(for: .fileURL).count == 1)

        // Delete all → no write, notice
        try FileManager.default.removeItem(at: a)
        let before = pb.pasteboard.changeCount
        let none = PasteboardWriter.write(item: item, payloadData: nil, mode: .original, to: pb.pasteboard)
        #expect(!none.didWrite)
        #expect(none.skippedFiles == ["a.txt", "b.txt"])
        #expect(none.notices.contains { $0.contains("文件已不可用") })
        #expect(none.changeCount == before)
    }

    @Test("repeat writes do not grow pasteboard items; own tracker marks writer change counts")
    func repeatWritesAndTracker() throws {
        let pb = NamedPasteboard("repeat")
        let item = makeItem(from: TestSupport.textCaptured("重复粘贴"))
        let tracker = OwnWriteTracker()
        var lastCount = pb.pasteboard.changeCount
        for _ in 0..<3 {
            let result = PasteboardWriter.write(item: item, payloadData: nil, mode: .original, to: pb.pasteboard)
            #expect(result.didWrite)
            #expect(result.changeCount > lastCount)
            lastCount = result.changeCount
            tracker.recordWrite(changeCount: result.changeCount)
            let snapshot = ClipboardSnapshot.read(from: pb.pasteboard)
            #expect(tracker.isOwnWrite(snapshot: snapshot))
            // Capture policy skips our own writes so no duplicate card is created (AC-30)
            let outcome = ClipboardCapture.evaluate(snapshot: snapshot, source: TestSupport.source("Clipora", bundle: AppIdentity.bundleID), config: ClipboardCaptureConfig(preferences: Preferences(), lastOwnWriteChangeCount: tracker.lastOwnChangeCount))
            #expect(outcome.rejection == .ownWrite)
        }
        #expect(pb.pasteboard.pasteboardItems?.count == 1)
    }
}
