import Testing
import Foundation
import AppKit
@testable import CliporaCore

@Suite("Clipboard parser: five kinds, multi-file and limits")
struct ClipParserTests {

    @Test("Standard string wins over mixed flavors, UTF-16 follows BOM or native order")
    func mixedText() throws {
        let text = "你好，星河！\n🧑🏽‍💻 🌙"
        let le = try #require(text.data(using: .utf16LittleEndian))
        let be = try #require(text.data(using: .utf16BigEndian))
        let type = PasteboardMarkers.utf16PlainText
        for data in [le, Data([0xff, 0xfe]) + le, Data([0xfe, 0xff]) + be] {
            let clip = try #require(TestSupport.parse(TestSupport.snapshot([(type, data)])))
            #expect(clip.plainText == text)
            #expect(clip.title == "你好，星河！")
            #expect(clip.characterCount == text.count)
        }
        let url = "https://example.org/test?q=123"
        let mixed = TestSupport.snapshot([(type, le), (.string, Data(url.utf8))])
        #expect(TestSupport.parse(mixed)?.url == url)
        #expect(TestSupport.parse(TestSupport.snapshot([(type, url.data(using: .utf16LittleEndian)!)]))?.url == url)
        let html = Data("<b>Styled</b>".utf8)
        let rich = TestSupport.snapshot([(.html, html), (type, le), (.string, Data(url.utf8))])
        #expect(TestSupport.parse(rich)?.kind == .link)
        let fallback = TestSupport.snapshot([(.html, Data("<p>fallback</p>".utf8)), (type, le)])
        #expect(TestSupport.parse(fallback)?.plainText == text)
    }

    @Test("Broken or empty representations fall through without partial UTF-16 decoding")
    func brokenText() {
        let type = PasteboardMarkers.utf16PlainText
        for utf8 in [Data(), Data([0xff])] {
            let snapshot = TestSupport.snapshot([(.string, utf8), (type, Data([65, 0]))])
            #expect(ClipParser.plainText(in: snapshot) == "A")
        }
        for bad in [Data([65, 0, 66]), Data([0, 0xd8]), Data([0xfe, 0xff]), Data([0xff, 0xfe, 0, 0xdc])] {
            #expect(ClipParser.plainText(in: TestSupport.snapshot([(type, bad)])) == nil)
            let legacy = TestSupport.snapshot([(type, bad), (.init("NSStringPboardType"), Data("保留".utf8))])
            #expect(ClipParser.plainText(in: legacy) == "保留")
        }
    }

    @Test("plain text clip fields")
    func textClip() throws {
        let raw = "第一行标题\n第二行内容"
        let clip = try #require(TestSupport.parse(TestSupport.textSnapshot(raw), now: TestSupport.date(1)))
        #expect(clip.kind == .text)
        #expect(clip.title == "第一行标题")
        #expect(clip.plainText == raw)
        #expect(clip.previewText == raw)
        #expect(clip.characterCount == raw.count)
        #expect(clip.byteSize == raw.utf8.count)
        #expect(clip.createdAt == TestSupport.date(1))
        #expect(clip.sourceName == "TextEdit")
        #expect(clip.sourceBundleID == "com.apple.TextEdit")
        #expect(clip.payloadData == nil)
        #expect(!clip.truncated)
        #expect(clip.contentHash.count == 64)
    }

    @Test("link detection: single URL becomes link with inferred title and display URL")
    func linkClip() throws {
        let url = "https://kyoto-autumn.jp/route/2026"
        let clip = try #require(TestSupport.parse(TestSupport.textSnapshot(url)))
        #expect(clip.kind == .link)
        #expect(clip.url == url)
        #expect(clip.title == "kyoto-autumn.jp")      // numeric path segment falls back to host
        #expect(clip.previewText == "kyoto-autumn.jp/route/2026")
        #expect(clip.plainText == "kyoto-autumn.jp\n\(url)")

        let review = try #require(TestSupport.parse(TestSupport.textSnapshot("https://www.figma.com/design/shelf-3-0/review\n")))
        #expect(review.kind == .link)
        #expect(review.title == "review")
        #expect(review.previewText == "www.figma.com/design/shelf-3-0/review")

        let dashed = try #require(TestSupport.parse(TestSupport.textSnapshot("http://example.com/hello-world")))
        #expect(dashed.kind == .link)
        #expect(dashed.title == "hello world")

        let multi = try #require(TestSupport.parse(TestSupport.textSnapshot("https://a.example/one https://b.example/two")))
        #expect(multi.kind == .text)

        let twoLines = try #require(TestSupport.parse(TestSupport.textSnapshot("https://a.example/one\nhttps://b.example/two")))
        #expect(twoLines.kind == .text)

        let ftp = try #require(TestSupport.parse(TestSupport.textSnapshot("ftp://example.com/file")))
        #expect(ftp.kind == .text)
    }

    @Test("image detection: PNG/TIFF decoded with dimensions and payload")
    func imageClip() throws {
        let png = TestSupport.makePNGData(width: 40, height: 26)
        let clip = try #require(TestSupport.parse(TestSupport.snapshot([(.png, png)])))
        #expect(clip.kind == .image)
        #expect(clip.imageSize == PixelSize(width: 40, height: 26))
        #expect(clip.title == "图片 40 × 26")
        #expect(clip.previewText.contains("40 × 26"))
        #expect(clip.plainText.isEmpty)
        #expect(clip.characterCount == 0)
        #expect(clip.byteSize == png.count)
        #expect(clip.payloadData == png)
        #expect(clip.payloadType == "public.png")
        #expect(clip.contentHash.count == 64)

        let tiff = TestSupport.makeTIFFData(width: 20, height: 10)
        let tiffClip = try #require(TestSupport.parse(TestSupport.snapshot([(.tiff, tiff)])))
        #expect(tiffClip.kind == .image)
        #expect(tiffClip.imageSize == PixelSize(width: 20, height: 10))
        #expect(tiffClip.payloadType == "public.png")
    }

    @Test("image takes precedence over text and files take precedence over image")
    func detectionPrecedence() throws {
        let png = TestSupport.makePNGData(width: 12, height: 8)
        let withText = TestSupport.snapshot([(.string, Data("caption".utf8)), (.png, png)])
        #expect(TestSupport.parse(withText)?.kind == .image)

        let dir = TestSupport.makeTempDirectory("precedence")
        defer { TestSupport.cleanup(dir) }
        let file = TestSupport.makeTempFile(in: dir, name: "a.txt", contents: "hello")
        let fileURL = Data(URL(fileURLWithPath: file.path).absoluteString.utf8)
        let withFileAndImage = TestSupport.snapshot([(.fileURL, fileURL), (.png, png), (.string, Data("a.txt".utf8))])
        let clip = try #require(TestSupport.parse(withFileAndImage))
        #expect(clip.kind == .file)
        #expect(clip.files.map(\.path) == [file.path])
    }

    @Test("an image a chat app copies as a file in its own storage is saved as an image")
    func privateImageFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("chat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { TestSupport.cleanup(dir) }
        let board = NSPasteboard(name: NSPasteboard.Name("local.clipora.test.chat.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        func copy(_ urls: [URL]) throws -> CapturedClip {
            board.clearContents()
            board.writeObjects(urls.map { $0 as NSURL })
            return try #require(TestSupport.parse(ClipboardSnapshot.read(from: board)))
        }
        let png = TestSupport.makePNGData(width: 12, height: 8)
        let image = dir.appendingPathComponent("a.png")
        try png.write(to: image)
        let clip = try copy([image])
        #expect(clip.kind == .image)
        #expect(clip.payloadData == png)
        #expect(clip.payloadType == "public.png")
        #expect(clip.imageSize == PixelSize(width: 12, height: 8))

        // Everything else stays a file: several images, animations, broken or missing images, documents.
        let second = dir.appendingPathComponent("b.png")
        try png.write(to: second)
        #expect(try copy([image, second]).kind == .file)
        for (name, data) in [("a.gif", png), ("broken.png", Data("no".utf8)), ("a.txt", Data("text".utf8))] {
            let url = dir.appendingPathComponent(name)
            try data.write(to: url)
            #expect(try copy([url]).kind == .file, "\(name)")
        }
        #expect(try copy([dir.appendingPathComponent("gone.png")]).kind == .file)
    }

    @Test("only app storage and temporary folders count as private")
    func privateImageLocations() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        func type(_ path: String) -> NSPasteboard.PasteboardType? { ClipParser.privateImageType(of: home.appendingPathComponent(path)) }
        #expect(type("Library/Containers/com.example.chat/Data/a.png") == .png)
        #expect(type("Library/Caches/Chat/a.jpg")?.rawValue == "public.jpeg")
        #expect(type("Library/Group Containers/chat/a.heic")?.rawValue == "public.heic")
        #expect(type("Desktop/a.png") == nil)
        #expect(type("Downloads/a.jpg") == nil)
        #expect(type("Library/Mobile Documents/a.png") == nil)
        #expect(type("Library/Containers/com.example.chat/Data/a.gif") == nil)
        #expect(type("Library/Containers/com.example.chat/Data/a.pdf") == nil)
    }

    @Test("a TIFF is saved as a smaller PNG with the same pixels and resolution; several pages stay a TIFF")
    func tiffBecomesPNG() throws {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
                                                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for x in 0..<64 { for y in 0..<32 { rep.setColor(NSColor(deviceRed: CGFloat(x) / 63, green: CGFloat(y) / 31, blue: 0.5, alpha: 1), atX: x, y: y) } }
        rep.size = NSSize(width: 32, height: 16) // Retina: 144 dpi.
        let tiff = try #require(rep.tiffRepresentation)
        let clip = try #require(TestSupport.parse(TestSupport.snapshot([(.tiff, tiff)])))
        #expect(clip.payloadType == "public.png")
        #expect(clip.byteSize < tiff.count)
        let saved = try #require(clip.payloadData.flatMap(NSBitmapImageRep.init(data:)))
        #expect(saved.pixelsWide == 64 && saved.pixelsHigh == 32)
        #expect(abs(saved.size.width - 32) < 0.1)
        let original = try #require(NSBitmapImageRep(data: tiff))
        var before = [Int](repeating: 0, count: 4), after = before
        for (x, y) in [(0, 0), (63, 31), (20, 9), (41, 27)] {
            original.getPixel(&before, atX: x, y: y)
            saved.getPixel(&after, atX: x, y: y)
            #expect(before == after)
        }

        let pages = try #require(NSBitmapImageRep.representationOfImageReps(in: [rep, rep], using: .tiff, properties: [:]))
        #expect(TestSupport.parse(TestSupport.snapshot([(.tiff, pages)]))?.payloadData == pages)
    }

    @Test("an uncompressed TIFF over the limit is saved as PNG")
    func oversizedTIFF() throws {
        let tiff = TestSupport.makeTIFFData(width: 200, height: 200)
        let limits = CaptureLimits(maxAttachmentBytes: tiff.count - 1)
        let clip = try #require(TestSupport.parse(TestSupport.snapshot([(.tiff, tiff)]), limits: limits))
        #expect(clip.kind == .image)
        #expect(clip.payloadType == "public.png")
        #expect(clip.imageSize == PixelSize(width: 200, height: 200))
        #expect(clip.byteSize < tiff.count)
    }

    @Test("one image selected on a web page becomes its link and remembers the image address")
    func selectedWebImage() throws {
        let page = "https://github.com/duoyuli/Clipora/blob/main/.github/assets/icon.png"
        let source = "https://github.com/duoyuli/Clipora/raw/main/.github/assets/icon.png?a=1&b=2"
        let image = #"<img src="\#(source.replacingOccurrences(of: "&", with: "&amp;"))" alt="Clipora app icon" style="max-width: 100%;">"#
        func copy(_ html: String, _ text: String?, _ more: [(NSPasteboard.PasteboardType, Data)] = []) -> CapturedClip? {
            TestSupport.parse(TestSupport.snapshot([(PasteboardMarkers.html, Data(html.utf8))] + (text.map { [(.string, Data($0.utf8))] } ?? []) + more))
        }
        let linked = #"<meta charset='utf-8'><a href="\#(page)" style="color: red">\#(image)</a>"#
        for text in ["Clipora app icon", " Clipora app\nicon", "", nil] {
            let clip = try #require(copy(linked, text))
            #expect(clip.kind == .link && clip.url == page)
            #expect(clip.imageURL?.absoluteString == source)
        }
        // Without a link, or with one that isn't a web page, the image address is the link.
        for html in [image, #"<a href="javascript:void(0)">\#(image)</a>"#, #"<a href="\#(page)"></a>\#(image)"#, "<picture><source srcset='x'>\(image)</picture>"] {
            #expect(copy(html, "Clipora app icon")?.url == source, "\(html)")
        }

        // Anything more than one image keeps what it was before.
        let withText = try #require(copy(linked + "<p>Some words</p>", "Some words"))
        #expect(withText.kind == .text && withText.imageURL == nil)
        #expect(copy(linked, "Other text")?.kind == .text)
        #expect(copy(image + image, "Clipora app icon")?.kind == .text)
        #expect(copy(#"<img src="data:image/png;base64,AAAA" alt="x">"#, "x")?.kind == .text)
        let png = TestSupport.makePNGData()
        let copied = try #require(copy(linked, nil, [(.png, png)]))
        #expect(copied.kind == .image && copied.imageURL == nil)
    }

    @Test("only links that end like an image are downloaded")
    func imageLinks() {
        func address(_ text: String) -> String? { TestSupport.parse(TestSupport.textSnapshot(text))?.imageURL?.absoluteString }
        for url in ["https://example.com/a.png", "https://example.com/b/c.JPG?w=100", "https://example.com/a.webp#x"] { #expect(address(url) == url) }
        for url in ["https://example.com", "https://example.com/reset?token=a.png", "https://example.com/a.svg", "https://example.com/a.png/", "see https://example.com/a.png"] where !url.hasSuffix("/") {
            #expect(address(url) == nil, "\(url)")
        }
    }

    @Test("a downloaded image sits just above its link; uncommon formats become PNG, other data is refused")
    func downloadedImages() throws {
        let link = try #require(TestSupport.parse(TestSupport.textSnapshot("https://example.com/a.png"), sourceName: "Safari", bundle: "com.apple.Safari"))
        let png = TestSupport.makePNGData(width: 12, height: 8)
        let image = try #require(ClipParser.downloadedImage(png, for: link))
        #expect(image.kind == .image && image.payloadData == png && image.imageSize == PixelSize(width: 12, height: 8))
        #expect(image.sourceName == "Safari" && image.sourceBundleID == "com.apple.Safari")
        #expect(image.createdAt > link.createdAt && image.createdAt < link.createdAt.addingTimeInterval(0.01))
        #expect(ClipParser.downloadedImage(TestSupport.makeTIFFData(), for: link)?.payloadType == "public.png")
        #expect(ClipParser.downloadedImage(Data("<html>".utf8), for: link) == nil)
    }

    @Test("styled RTF becomes rich text; plain RTF falls back to text")
    func richTextClassification() throws {
        let styled = TestSupport.snapshot([
            (.rtf, Data(TestSupport.styledRTF.utf8)),
            (.string, Data("Styled Red Headline\nSecond line".utf8))
        ])
        let rich = try #require(TestSupport.parse(styled))
        #expect(rich.kind == .richText)
        #expect(rich.title == "Styled Red Headline")
        #expect(rich.plainText.contains("Styled Red Headline"))
        #expect(rich.plainText.contains("Second line"))
        #expect(rich.characterCount == rich.plainText.count)
        #expect(rich.payloadData == Data(TestSupport.styledRTF.utf8))
        #expect(rich.payloadType == "public.rtf")
        #expect(rich.byteSize == Data(TestSupport.styledRTF.utf8).count)
        #expect(rich.previewText.contains("Styled Red Headline"))

        // Plain RTF (Helvetica 12, black) is not styled → text
        let plain = TestSupport.snapshot([(.rtf, Data(TestSupport.plainRTF.utf8))])
        let text = try #require(TestSupport.parse(plain))
        #expect(text.kind == .text)
        #expect(text.plainText == "Hello plain world")
        #expect(text.payloadData == nil)

        // Styled RTF but plain-text representation present: still rich text
        let richWithPlain = TestSupport.snapshot([
            (.rtf, Data(TestSupport.styledRTF.utf8)),
            (.string, Data("fallback plain".utf8))
        ])
        let rich2 = try #require(TestSupport.parse(richWithPlain))
        #expect(rich2.kind == .richText)
        #expect(rich2.plainText.contains("Styled Red Headline"))
    }

    @Test("single file and multi-file clips")
    func fileClips() throws {
        let dir = TestSupport.makeTempDirectory("files")
        defer { TestSupport.cleanup(dir) }
        let a = TestSupport.makeTempFile(in: dir, name: "alpha.txt", contents: "12345")
        let b = TestSupport.makeTempFile(in: dir, name: "beta.pdf", contents: String(repeating: "x", count: 2048))
        let aURL = Data(URL(fileURLWithPath: a.path).absoluteString.utf8)
        let bURL = Data(URL(fileURLWithPath: b.path).absoluteString.utf8)

        // Multiple pasteboard entries, one file URL each (Finder multi-select shape)
        let multiSnapshot = ClipboardSnapshot(entries: [
            ClipboardSnapshot.Entry(types: [.fileURL], data: [.fileURL: aURL]),
            ClipboardSnapshot.Entry(types: [.fileURL], data: [.fileURL: bURL])
        ])
        let multi = try #require(TestSupport.parse(multiSnapshot, sourceName: "访达", bundle: "com.apple.finder"))
        #expect(multi.kind == .file)
        #expect(multi.files.count == 2)
        #expect(multi.files.map(\.name) == ["alpha.txt", "beta.pdf"])
        #expect(multi.files[0].sizeBytes == 5)
        #expect(multi.files[1].sizeBytes == 2048)
        #expect(multi.files.allSatisfy { $0.exists && !$0.isDirectory })
        #expect(multi.title == "alpha.txt 等 2 项")
        #expect(multi.plainText == "\(a.path)\n\(b.path)")
        #expect(multi.filePaths == [a.path, b.path])
        #expect(multi.fileNames == ["alpha.txt", "beta.pdf"])
        #expect(multi.byteSize == 2053)
        #expect(multi.characterCount == multi.plainText.count)
        #expect(multi.payloadData == nil)
        #expect(multi.contentHash.count == 64)

        // Legacy NSFilenamesPboardType plist array
        let plistData = try PropertyListSerialization.data(fromPropertyList: [a.path, b.path], format: .binary, options: 0)
        let legacySnapshot = TestSupport.snapshot([(PasteboardMarkers.legacyFilenames, plistData)])
        let legacy = try #require(TestSupport.parse(legacySnapshot))
        #expect(legacy.kind == .file)
        #expect(legacy.files.count == 2)

        // Single file with deleted path keeps metadata (E-12)
        let missingPath = dir.appendingPathComponent("gone.txt").path
        let missingSnapshot = TestSupport.snapshot([(.fileURL, Data(URL(fileURLWithPath: missingPath).absoluteString.utf8))])
        let missing = try #require(TestSupport.parse(missingSnapshot))
        #expect(missing.kind == .file)
        #expect(missing.title == "gone.txt")
        #expect(missing.files[0].exists == false)
        #expect(missing.files[0].sizeBytes == 0)
        #expect(missing.plainText == missingPath)
    }

    @Test("empty string, unknown types and invalid image data are ignored")
    func ignoredContent() throws {
        let empty = ClipboardSnapshot(types: [.string], data: [.string: Data()])
        let emptyOutcome = ClipParser.parseDetailed(snapshot: empty, source: TestSupport.source(), now: TestSupport.date(0))
        #expect(emptyOutcome.clip == nil)
        #expect(emptyOutcome.rejection == .emptyContent)

        let whitespace = ClipParser.parseDetailed(snapshot: TestSupport.textSnapshot("   \n\t "), source: TestSupport.source(), now: TestSupport.date(0))
        #expect(whitespace.clip == nil)
        #expect(whitespace.rejection == .emptyContent)

        let unknown = TestSupport.snapshot([(NSPasteboard.PasteboardType("com.example.custom"), Data("xyz".utf8))])
        let unknownOutcome = ClipParser.parseDetailed(snapshot: unknown, source: TestSupport.source(), now: TestSupport.date(0))
        #expect(unknownOutcome.clip == nil)
        #expect(unknownOutcome.rejection == .unrecognizedContent)

        let emptySnapshot = ClipboardSnapshot(entries: [])
        #expect(ClipParser.parseDetailed(snapshot: emptySnapshot, source: TestSupport.source(), now: TestSupport.date(0)).clip == nil)

        // Undecodable image bytes fall back to text when plain text is present, otherwise ignored.
        let badPNGWithText = TestSupport.snapshot([(.png, Data("not-a-png".utf8)), (.string, Data("fallback text".utf8))])
        let recovered = try #require(TestSupport.parse(badPNGWithText))
        #expect(recovered.kind == .text)
        #expect(recovered.plainText == "fallback text")
        #expect(TestSupport.parse(TestSupport.snapshot([(.png, Data("not-a-png".utf8))])) == nil)
    }

    @Test("large text: >1 MB marks truncated preview, >5 MB truncates full text (E-9)")
    func largeTextLimits() throws {
        let big = String(repeating: "a", count: 1_100_000)
        let clip = try #require(ClipParser.parse(snapshot: TestSupport.textSnapshot(big), source: TestSupport.source(), now: TestSupport.date(0)))
        #expect(clip.kind == .text)
        #expect(clip.truncated)
        #expect(clip.plainText.count == big.count)
        #expect(clip.previewText.count == CaptureLimits.default.previewMaxCharacters)
        #expect(clip.byteSize == 1_100_000)

        // Full-text cap with custom small limits (fast) and UTF-8 boundary safety
        let limits = CaptureLimits(maxTextBytes: 7, previewTruncationThresholdBytes: 1_000_000, previewMaxCharacters: 3, maxTitleCharacters: 4, maxAttachmentBytes: 1000, rapidWriteThreshold: 0.5)
        let outcome = ClipParser.parseDetailed(snapshot: TestSupport.textSnapshot("你好世界"), source: TestSupport.source(), now: TestSupport.date(0), limits: limits)
        let cut = try #require(outcome.clip)
        #expect(cut.plainText == "你好") // 6 bytes, 3rd char (9 bytes) would exceed 7
        #expect(cut.truncated)
        #expect(cut.characterCount == 2)
        #expect(cut.byteSize == 12)
        #expect(cut.previewText == "你好")
        #expect(!outcome.logs.isEmpty)

        let asciiLimits = CaptureLimits(maxTextBytes: 5, previewTruncationThresholdBytes: 1_000_000, previewMaxCharacters: 3, maxTitleCharacters: 4, maxAttachmentBytes: 1000, rapidWriteThreshold: 0.5)
        let ascii = try #require(ClipParser.parse(snapshot: TestSupport.textSnapshot("abcdefghij"), source: TestSupport.source(), now: TestSupport.date(0), limits: asciiLimits))
        #expect(ascii.plainText == "abcde")
        #expect(ascii.previewText == "abc")
        #expect(ascii.truncated)
    }

    @Test("oversized image attachment is skipped with a log; oversized RTF degrades to plain text (E-9)")
    func oversizedAttachments() throws {
        let png = TestSupport.makePNGData(width: 64, height: 64)
        let smallLimits = CaptureLimits(maxTextBytes: 1_000_000, previewTruncationThresholdBytes: 500_000, previewMaxCharacters: 280, maxTitleCharacters: 40, maxAttachmentBytes: 16, rapidWriteThreshold: 0.5)
        let imageOutcome = ClipParser.parseDetailed(snapshot: TestSupport.snapshot([(.png, png)]), source: TestSupport.source(), now: TestSupport.date(0), limits: smallLimits)
        #expect(imageOutcome.clip == nil)
        #expect(imageOutcome.rejection == .attachmentTooLarge(byteCount: png.count, limit: 16))
        #expect(imageOutcome.logs.contains { $0.contains("25 MB") || $0.contains("上限") })
        #expect(!imageOutcome.logs.isEmpty)

        let rtfData = Data(TestSupport.styledRTF.utf8)
        let rtfOutcome = ClipParser.parseDetailed(snapshot: TestSupport.snapshot([(.rtf, rtfData)]), source: TestSupport.source(), now: TestSupport.date(0), limits: smallLimits)
        let degraded = try #require(rtfOutcome.clip)
        #expect(degraded.kind == .text)
        #expect(degraded.plainText.contains("Styled Red Headline"))
        #expect(degraded.payloadData == nil)
        #expect(rtfOutcome.logs.contains { $0.contains("富文本附件超过") })
    }

    @Test("hash differs by kind and is stable for same kind/content")
    func contentHashing() {
        let a = ContentHash.hash(kind: .text, payload: "hello")
        let b = ContentHash.hash(kind: .text, payload: "hello")
        let c = ContentHash.hash(kind: .link, payload: "hello")
        let d = ContentHash.hash(kind: .text, payload: "hello!")
        #expect(a == b)
        #expect(a != c)
        #expect(a != d)
        #expect(a.count == 64)
    }

    @Test("UTF-8 prefix helper never splits multi-byte characters")
    func utf8PrefixSafety() {
        let s = "A😀汉字"
        // "A" 1, "😀" 4, "汉" 3, "字" 3
        #expect(ClipParser.utf8Prefix(s, maxBytes: 0) == s)
        #expect(ClipParser.utf8Prefix(s, maxBytes: 4) == "A")
        #expect(ClipParser.utf8Prefix(s, maxBytes: 5) == "A😀")
        #expect(ClipParser.utf8Prefix(s, maxBytes: 6) == "A😀")
        #expect(ClipParser.utf8Prefix(s, maxBytes: 7) == "A😀")
        #expect(ClipParser.utf8Prefix(s, maxBytes: 8) == "A😀汉")
        #expect(ClipParser.utf8Prefix("abcd", maxBytes: 8) == "abcd")
    }
}
