//
//  HTMLRichTextTests.swift
//  CliporaCoreTests
//
//  HTML clipboard support (T13): public.html-only, HTML+plain, legacy Apple HTML, safe pure-Swift
//  parser (no script execution / no network), entities/blocks/styles, privacy/size/dedupe,
//  RTF persistence across restart, and both pasteboard write-back modes.
//
//  Isolation: temp directories under CLIPORA_TEST_ROOT, named NSPasteboards only, a loopback
//  127.0.0.1 listener on an ephemeral port (closed on exit), synthetic samples only.
//

import Testing
import Foundation
import AppKit
import Darwin
@testable import CliporaCore

// MARK: - Loopback listener (proves the HTML parser makes zero network requests)

final class LoopbackListener {
    private var fd: Int32 = -1
    let port: UInt16

    init?() {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return nil }
        var yes: Int32 = 1
        _ = setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(sock, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(sock, 16) == 0 else { close(sock); return nil }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        var name = sockaddr_in()
        let named = withUnsafeMutablePointer(to: &name) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(sock, sa, &length)
            }
        }
        guard named == 0, name.sin_port != 0 else { close(sock); return nil }
        let flags = fcntl(sock, F_GETFL, 0)
        _ = fcntl(sock, F_SETFL, flags | O_NONBLOCK)
        fd = sock
        port = UInt16(bigEndian: name.sin_port)
    }

    deinit {
        if fd >= 0 { close(fd) }
    }

    /// Counts and closes every pending connection on the listener socket.
    func drainConnections() -> Int {
        var count = 0
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 { break }
            close(client)
            count += 1
        }
        return count
    }

    /// Positive control: the listener really does observe a TCP connection.
    func connectOnce() -> Bool {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let rc = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(s, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        close(s)
        return rc == 0
    }
}

// MARK: - Helpers

enum HTMLTestSupport {
    static let styledHTML = """
    <div style="font-family: Helvetica; font-size: 20px; color: #d92b25"><b>HTML 富文本 标题</b></div>
    <p>第二行 <i style="color:#1a6bd9">蓝色斜体</i> 与 <u>下划线</u></p>
    """
    static let styledHTMLPlain = "HTML 富文本 标题\n第二行 蓝色斜体 与 下划线"

    static let htmlType = PasteboardMarkers.html
    static let legacyHTMLType = NSPasteboard.PasteboardType("Apple HTML pasteboard type")

    static func htmlSnapshot(_ html: String, extra: [(NSPasteboard.PasteboardType, Data)] = []) -> ClipboardSnapshot {
        var pairs: [(NSPasteboard.PasteboardType, Data)] = [(htmlType, Data(html.utf8))]
        pairs.append(contentsOf: extra)
        return TestSupport.snapshot(pairs)
    }

    static func decodeRTF(_ data: Data) -> NSAttributedString? {
        ClipParser.decodeRTF(data)
    }

    static func font(at substring: String, in attr: NSAttributedString) -> NSFont? {
        let range = (attr.string as NSString).range(of: substring)
        guard range.location != NSNotFound else { return nil }
        return attr.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
    }

    static func rtfSummary(_ attr: NSAttributedString) -> (bold: Bool, italic: Bool, underline: Bool, strike: Bool, colored: Bool, fontSizes: Set<CGFloat>) {
        var bold = false, italic = false, underline = false, strike = false, colored = false
        var sizes = Set<CGFloat>()
        attr.enumerateAttributes(in: NSRange(location: 0, length: attr.length), options: []) { attrs, _, _ in
            if let font = attrs[.font] as? NSFont {
                let traits = font.fontDescriptor.symbolicTraits
                if traits.contains(.bold) { bold = true }
                if traits.contains(.italic) { italic = true }
                sizes.insert(font.pointSize)
            }
            if let color = attrs[.foregroundColor] as? NSColor, let rgb = color.usingColorSpace(.deviceRGB) {
                if rgb.redComponent > 0.3 && rgb.greenComponent < 0.5 { colored = true }
            }
            if let bg = attrs[.backgroundColor] as? NSColor {
                if bg.alphaComponent > 0.05 { colored = true }
            }
            if let u = attrs[.underlineStyle] as? Int, u != 0 { underline = true }
            if let s = attrs[.strikethroughStyle] as? Int, s != 0 { strike = true }
        }
        return (bold, italic, underline, strike, colored, sizes)
    }
}

// MARK: - Tests

@Suite("HTML rich text: capture classification")
struct HTMLCaptureClassificationTests {

    @Test("HTML only + visual style -> richText stored as RTF with readable plain text")
    func htmlOnlyStyled() throws {
        let html = "<div style=\"color:#d92b25;font-size:20px\"><b>红色标题</b></div><p>第二行 <i style=\"color:#1a6bd9\">蓝色斜体</i></p>"
        let outcome = ClipParser.parseDetailed(snapshot: HTMLTestSupport.htmlSnapshot(html), source: TestSupport.source(), now: TestSupport.date(1))
        let clip = try #require(outcome.clip)
        #expect(clip.kind == .richText)
        #expect(clip.payloadType == "public.rtf")
        let payload = try #require(clip.payloadData)
        #expect(clip.byteSize == payload.count)
        #expect(clip.plainText == "红色标题\n第二行 蓝色斜体")
        #expect(clip.title == "红色标题")
        #expect(clip.previewText == clip.plainText)
        #expect(clip.characterCount == clip.plainText.count)
        #expect(clip.previewText.count <= CaptureLimits.default.previewMaxCharacters)
        #expect(clip.truncated == false)
        #expect(clip.contentHash.count == 64)
        #expect(!outcome.logs.isEmpty)

        let decoded = try #require(HTMLTestSupport.decodeRTF(payload))
        #expect(decoded.string == clip.plainText)
        let summary = HTMLTestSupport.rtfSummary(decoded)
        #expect(summary.bold)
        #expect(summary.italic)
        #expect(summary.colored)
        #expect(summary.fontSizes.contains(where: { abs($0 - 15) < 0.1 })) // 20px = 15pt
        let titleRange = (decoded.string as NSString).range(of: "红色标题")
        let titleColor = try #require(decoded.attribute(.foregroundColor, at: titleRange.location, effectiveRange: nil) as? NSColor)
            .usingColorSpace(.deviceRGB)
        #expect(abs((titleColor?.redComponent ?? 0) - 0.851) < 0.05)
    }

    @Test("HTML only without recognizable style -> plain text (never ignored), single URL -> link")
    func htmlOnlyUnstyled() throws {
        let html = "<div><p>Hello world</p><p>Second line</p></div>"
        let outcome = ClipParser.parseDetailed(snapshot: HTMLTestSupport.htmlSnapshot(html), source: TestSupport.source(), now: TestSupport.date(0))
        let clip = try #require(outcome.clip)
        #expect(clip.kind == .text)
        #expect(clip.plainText == "Hello world\nSecond line")
        #expect(clip.title == "Hello world")
        #expect(clip.payloadData == nil)
        #expect(clip.payloadType == nil)

        // Bare <a> wrapper around a single URL stays a link.
        let url = "https://example.com/clipora/html"
        let anchor = "<a href=\"\(url)\">\(url)</a>"
        let link = try #require(TestSupport.parse(HTMLTestSupport.htmlSnapshot(anchor)))
        #expect(link.kind == .link)
        #expect(link.url == url)

        // Bare paragraph URL wrapper also stays a link.
        let p = "<html><body><p>\(url)</p></body></html>"
        let link2 = try #require(TestSupport.parse(HTMLTestSupport.htmlSnapshot(p)))
        #expect(link2.kind == .link)
        #expect(link2.url == url)

        // Legacy Apple HTML pasteboard type is recognized too.
        let legacy = TestSupport.snapshot([(HTMLTestSupport.legacyHTMLType, Data("<div><p>Legacy html text</p></div>".utf8))])
        let legacyClip = try #require(TestSupport.parse(legacy))
        #expect(legacyClip.kind == .text)
        #expect(legacyClip.plainText == "Legacy html text")
    }

    @Test("HTML + plain text, styled -> richText using HTML readable body (not the plain snapshot)")
    func htmlWithPlainStyled() throws {
        let html = HTMLTestSupport.styledHTML
        let snapshot = HTMLTestSupport.htmlSnapshot(html, extra: [(.string, Data("snapshot plain fallback".utf8))])
        let clip = try #require(ClipParser.parse(snapshot: snapshot, source: TestSupport.source(), now: TestSupport.date(2)))
        #expect(clip.kind == .richText)
        #expect(clip.plainText == HTMLTestSupport.styledHTMLPlain)
        #expect(clip.title == "HTML 富文本 标题")
        #expect(clip.previewText == HTMLTestSupport.styledHTMLPlain)
        #expect(clip.characterCount == HTMLTestSupport.styledHTMLPlain.count)
        #expect(clip.payloadType == "public.rtf")
        #expect(clip.payloadData != nil)
    }

    @Test("HTML + plain text, unstyled -> existing text/link rules; single-URL HTML wrapper stays link")
    func htmlWithPlainUnstyled() throws {
        let html = "<div><p>Hello <span>wrapper</span></p></div>"
        let snapshot = HTMLTestSupport.htmlSnapshot(html, extra: [(.string, Data("保留的纯文本 77".utf8))])
        let text = try #require(TestSupport.parse(snapshot))
        #expect(text.kind == .text)
        #expect(text.plainText == "保留的纯文本 77")
        #expect(text.payloadData == nil)

        let url = "https://example.com/clipora/e2e-link"
        let urlSnapshot = HTMLTestSupport.htmlSnapshot(
            "<meta charset=\"utf-8\"><a href=\"\(url)\" style=\"color:#0066cc\">\(url)</a>",
            extra: [(.string, Data(url.utf8)), (.URL, Data(url.utf8))]
        )
        let link = try #require(TestSupport.parse(urlSnapshot))
        #expect(link.kind == .link)
        #expect(link.url == url)
        #expect(link.payloadData == nil)
        #expect(link.plainText == "https://example.com/clipora/e2e-link\n\(url)" || link.plainText.contains(url))

        // Single URL in plain text + bare anchor HTML (no style on the anchor)
        let bare = HTMLTestSupport.htmlSnapshot("<a href=\"\(url)\">\(url)</a>", extra: [(.string, Data(url.utf8))])
        let bareClip = try #require(TestSupport.parse(bare))
        #expect(bareClip.kind == .link)
        #expect(bareClip.url == url)

        // Plain text with a URL + other content stays text even with HTML around it.
        let multi = HTMLTestSupport.htmlSnapshot("<div>see https://a.example/one and https://b.example/two</div>",
                                                 extra: [(.string, Data("see https://a.example/one and https://b.example/two".utf8))])
        let multiClip = try #require(TestSupport.parse(multi))
        #expect(multiClip.kind == .text)
    }

    @Test("RTF precedence: styled RTF wins; unstyled RTF falls back to styled HTML")
    func rtfAndHTMLPrecedence() throws {
        // Styled RTF + styled HTML -> RTF payload preserved byte-for-byte.
        let rtfData = Data(TestSupport.styledRTF.utf8)
        let styledRTFSnap = TestSupport.snapshot([
            (.rtf, rtfData),
            (HTMLTestSupport.htmlType, Data("<div style=\"color:red\"><b>HTML version</b></div>".utf8))
        ])
        let rtfClip = try #require(TestSupport.parse(styledRTFSnap))
        #expect(rtfClip.kind == .richText)
        #expect(rtfClip.payloadData == rtfData)
        #expect(rtfClip.plainText.contains("Styled Red Headline"))

        // Unstyled RTF + styled HTML -> HTML styling is used.
        let plainRTF = Data(TestSupport.plainRTF.utf8)
        let unstyledRTFStyledHTML = TestSupport.snapshot([
            (.rtf, plainRTF),
            (.html, Data("<p style=\"color:#c0392b;font-size:20px\"><b>HTML bold red</b></p>".utf8))
        ])
        let htmlClip = try #require(TestSupport.parse(unstyledRTFStyledHTML))
        #expect(htmlClip.kind == .richText)
        #expect(htmlClip.plainText == "HTML bold red")
        #expect(htmlClip.payloadData != plainRTF)
        let decoded = try #require(HTMLTestSupport.decodeRTF(htmlClip.payloadData!))
        #expect(HTMLTestSupport.rtfSummary(decoded).bold)

        // Plain RTF alone still falls back to text (existing behavior).
        let plainOnly = try #require(TestSupport.parse(TestSupport.snapshot([(.rtf, plainRTF)])))
        #expect(plainOnly.kind == .text)
        #expect(plainOnly.plainText == "Hello plain world")
    }

    @Test("legacy RTF pasteboard type still supported")
    func legacyRTFType() throws {
        let snap = TestSupport.snapshot([(PasteboardMarkers.legacyRTF, Data(TestSupport.styledRTF.utf8))])
        let clip = try #require(TestSupport.parse(snap))
        #expect(clip.kind == .richText)
        #expect(clip.payloadType == "public.rtf")
    }
}

@Suite("HTML rich text: parsing subset")
struct HTMLParsingSubsetTests {

    @Test("entities, paragraphs and inline formats map to readable text and attributes")
    func entitiesAndInlineStyles() throws {
        let html = """
        <p>Fish &amp; Chips &lt;3 &quot;ok&quot; &#39;it&#39;s&#39; &nbsp;end &#x4E2D;&#x6587;</p>
        <h2 style="color:#1a6bd9">大标题</h2>
        <p><b>粗体</b> <strong>加强</strong> <i>斜体</i> <em>强调</em> <u>下划线</u> <s>删除</s> <strike>敲除</strike></p>
        <p><span style="color: #e74c3c; background-color: yellow; font-size: 18px; font-family: Arial">样式</span></p>
        <p><font color="green" size="5">字体标签</font> <font face="Georgia">衬线</font></p>
        """
        let parsed = HTMLRichText.parse(html)
        let plain = parsed.plainText
        #expect(plain.contains("Fish & Chips <3 \"ok\" 'it's' end 中文"))
        #expect(plain.contains("大标题"))
        #expect(plain.contains("粗体 加强 斜体 强调 下划线 删除 敲除"))
        #expect(plain.contains("样式"))
        #expect(plain.contains("字体标签 衬线"))
        #expect(plain.split(separator: "\n").count >= 5)
        #expect(parsed.isStyled)

        let attr = parsed.attributedString
        let boldFont = try #require(HTMLTestSupport.font(at: "粗体", in: attr))
        #expect(boldFont.fontDescriptor.symbolicTraits.contains(.bold))
        let strongFont = try #require(HTMLTestSupport.font(at: "加强", in: attr))
        #expect(strongFont.fontDescriptor.symbolicTraits.contains(.bold))
        let italicFont = try #require(HTMLTestSupport.font(at: "斜体", in: attr))
        #expect(italicFont.fontDescriptor.symbolicTraits.contains(.italic))
        let emFont = try #require(HTMLTestSupport.font(at: "强调", in: attr))
        #expect(emFont.fontDescriptor.symbolicTraits.contains(.italic))

        let underlineRange = (attr.string as NSString).range(of: "下划线")
        let underline = attr.attribute(.underlineStyle, at: underlineRange.location, effectiveRange: nil) as? Int
        #expect((underline ?? 0) != 0)
        let strikeRange = (attr.string as NSString).range(of: "删除")
        let strike = attr.attribute(.strikethroughStyle, at: strikeRange.location, effectiveRange: nil) as? Int
        #expect((strike ?? 0) != 0)
        let strikeRange2 = (attr.string as NSString).range(of: "敲除")
        let strike2 = attr.attribute(.strikethroughStyle, at: strikeRange2.location, effectiveRange: nil) as? Int
        #expect((strike2 ?? 0) != 0)

        let styleRange = (attr.string as NSString).range(of: "样式")
        let styleColor = try #require(attr.attribute(.foregroundColor, at: styleRange.location, effectiveRange: nil) as? NSColor)
            .usingColorSpace(.deviceRGB)
        #expect(abs((styleColor?.redComponent ?? 0) - 0.906) < 0.05)
        #expect(attr.attribute(.backgroundColor, at: styleRange.location, effectiveRange: nil) as? NSColor != nil)
        let styleFont = try #require(attr.attribute(.font, at: styleRange.location, effectiveRange: nil) as? NSFont)
        #expect(abs(styleFont.pointSize - 13.5) < 0.05) // 18px = 13.5pt
        #expect(styleFont.fontName.contains("Arial"))

        let headingFont = try #require(HTMLTestSupport.font(at: "大标题", in: attr))
        #expect(abs(headingFont.pointSize - 20) < 0.05)
        #expect(headingFont.fontDescriptor.symbolicTraits.contains(.bold))

        let fontTagFont = try #require(HTMLTestSupport.font(at: "字体标签", in: attr))
        #expect(abs(fontTagFont.pointSize - 18) < 0.05)
        let fontTagColor = try #require(attr.attribute(.foregroundColor, at: (attr.string as NSString).range(of: "字体标签").location, effectiveRange: nil) as? NSColor).usingColorSpace(.deviceRGB)
        #expect((fontTagColor?.greenComponent ?? 0) > 0.4)
        let georgiaFont = try #require(HTMLTestSupport.font(at: "衬线", in: attr))
        #expect(georgiaFont.fontName.contains("Georgia"))

        // RTF round trip keeps the formatting.
        let rtf = try #require(HTMLRichText.rtfData(from: attr))
        let back = try #require(HTMLTestSupport.decodeRTF(rtf))
        let summary = HTMLTestSupport.rtfSummary(back)
        #expect(summary.bold && summary.italic && summary.underline && summary.strike && summary.colored)
    }

    @Test("block tags create paragraph breaks; lists produce bullets/numbers and indentation")
    func blocksAndLists() throws {
        let html = """
        <div>第一段</div><div>第二段<br>换行</div>
        <p>P1</p>
        <h1>标题一</h1>
        <ul><li>甲</li><li>乙</li></ul>
        <ol><li>一</li><li>二</li></ol>
        <pre>line 1
        line 2</pre>
        """
        let parsed = HTMLRichText.parse(html)
        let lines = parsed.plainText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines.contains("第一段"))
        #expect(lines.contains("第二段"))
        #expect(lines.contains("换行"))
        #expect(lines.contains("P1"))
        #expect(lines.contains("标题一"))
        #expect(lines.contains("• 甲"))
        #expect(lines.contains("• 乙"))
        #expect(lines.contains("1. 一"))
        #expect(lines.contains("2. 二"))
        #expect(parsed.plainText.contains("line 1"))
        #expect(parsed.plainText.contains("line 2"))
        #expect(parsed.isStyled)

        let attr = parsed.attributedString
        let h1 = try #require(HTMLTestSupport.font(at: "标题一", in: attr))
        #expect(abs(h1.pointSize - 24) < 0.05)
        let bulletRange = (attr.string as NSString).range(of: "• 甲")
        let paragraph = try #require(attr.attribute(.paragraphStyle, at: bulletRange.location, effectiveRange: nil) as? NSParagraphStyle)
        #expect(paragraph.headIndent >= 18)

        // Plain paragraphs without any styling stay unstyled.
        let plain = HTMLRichText.parse("<div><p>Hello</p><p>World</p><br>line</div>")
        #expect(plain.plainText == "Hello\nWorld\nline")
        #expect(!plain.isStyled)
    }

    @Test("head/style/script/noscript/template and external resources are dropped with zero requests")
    func scriptAndExternalResourcesAreInert() throws {
        guard let listener = LoopbackListener() else {
            Issue.record("could not start loopback listener")
            return
        }
        let port = listener.port
        #expect(port > 0)

        // Positive control: the listener counts a real TCP connection.
        #expect(listener.connectOnce())
        var controlCount = 0
        var waited = 0
        while controlCount == 0 && waited < 50 {
            usleep(20_000)
            controlCount += listener.drainConnections()
            waited += 1
        }
        #expect(controlCount >= 1)
        #expect(listener.drainConnections() == 0) // reset: zero pending connections now

        let html = """
        <!DOCTYPE html>
        <html><head><title>HEAD_TITLE_SENTINEL</title>
        <meta charset="utf-8">
        <link rel="stylesheet" href="http://127.0.0.1:\(port)/style.css">
        <style>@import url("http://127.0.0.1:\(port)/import.css"); body { background-image: url("http://127.0.0.1:\(port)/bg.png"); }</style>
        </head>
        <body>
        <script>fetch("http://127.0.0.1:\(port)/script-fetch").then(function(r){ return r.text(); }); document.write("SCRIPT_SENTINEL");</script>
        <img src="http://127.0.0.1:\(port)/img.png" alt="IMG_ALT_SENTINEL">
        <iframe src="http://127.0.0.1:\(port)/frame"></iframe>
        <object data="http://127.0.0.1:\(port)/object"></object>
        <embed src="http://127.0.0.1:\(port)/embed">
        <noscript>NOSCRIPT_SENTINEL</noscript>
        <template><p>TEMPLATE_SENTINEL</p></template>
        <p style="color:#b03a2e; background-image: url(http://127.0.0.1:\(port)/inline-bg.png); font-size: 18px">安全正文 <b>SafeBody</b></p>
        <script>var x = "SCRIPT_SENTINEL_2"; await fetch("http://127.0.0.1:\(port)/second");</script>
        </body></html>
        """

        let outcome = ClipParser.parseDetailed(snapshot: HTMLTestSupport.htmlSnapshot(html), source: TestSupport.source(), now: TestSupport.date(0))
        let clip = try #require(outcome.clip)
        #expect(clip.kind == .richText)

        // Give sockets plenty of time to arrive if any request had been made.
        usleep(250_000)
        #expect(listener.drainConnections() == 0)

        let attrString = HTMLRichText.parse(html).attributedString.string
        let rtfDecoded = try #require(HTMLTestSupport.decodeRTF(clip.payloadData!))
        let rtfText = String(decoding: clip.payloadData!, as: UTF8.self)
        for forbidden in ["SCRIPT_SENTINEL", "SCRIPT_SENTINEL_2", "HEAD_TITLE_SENTINEL", "NOSCRIPT_SENTINEL", "TEMPLATE_SENTINEL", "IMG_ALT_SENTINEL", "fetch(", "document.write", "127.0.0.1", "/script-fetch"] {
            #expect(!clip.plainText.contains(forbidden), "plain text leaked \(forbidden)")
            #expect(!attrString.contains(forbidden), "attributed text leaked \(forbidden)")
            #expect(!rtfDecoded.string.contains(forbidden), "RTF text leaked \(forbidden)")
            #expect(!rtfText.contains(forbidden), "RTF bytes leaked \(forbidden)")
        }
        #expect(clip.plainText == "安全正文 SafeBody")
        #expect(clip.plainText.contains("安全正文"))
        let decoded = try #require(HTMLTestSupport.decodeRTF(clip.payloadData!))
        let bold = try #require(HTMLTestSupport.font(at: "SafeBody", in: decoded))
        #expect(bold.fontDescriptor.symbolicTraits.contains(.bold))
    }
}

@Suite("HTML rich text: privacy, size limits, robustness")
struct HTMLPrivacyAndLimitsTests {

    @Test("privacy filters apply to HTML sources before capture")
    func privacyFilters() throws {
        let html = Data("<div style=\"color:red\"><b>保密 HTML</b></div>".utf8)

        // Concealed marker
        let concealed = TestSupport.snapshot([(.html, html), (PasteboardMarkers.concealed, Data("1".utf8))])
        let c = ClipboardCapture.evaluate(snapshot: concealed, source: TestSupport.source(), config: ClipboardCaptureConfig())
        #expect(c.clip == nil)
        #expect(c.rejection == .concealedContent)

        // Password-like pasteboard type
        let pwd = TestSupport.snapshot([(.html, html), (PasteboardMarkers.password, Data("1".utf8))])
        let p = ClipboardCapture.evaluate(snapshot: pwd, source: TestSupport.source(), config: ClipboardCaptureConfig())
        #expect(p.clip == nil)
        #expect(p.rejection == .passwordType(PasteboardMarkers.password.rawValue))

        // Password-manager source (Bitwarden is not in the default excludedApps list, so it
        // exercises the passwordManagerSource branch).
        let bw = ClipboardCapture.evaluate(snapshot: HTMLTestSupport.htmlSnapshot(String(decoding: html, as: UTF8.self)),
                                           source: CaptureSource(appName: "Bitwarden", bundleID: "com.bitwarden.desktop"),
                                           config: ClipboardCaptureConfig())
        #expect(bw.clip == nil)
        #expect(bw.rejection == .passwordManagerSource("Bitwarden"))

        // AutoGenerated marker: captured by default, ignored when ignoreAutoGenerated is on.
        let auto = TestSupport.snapshot([(.html, html), (PasteboardMarkers.autoGenerated, Data("1".utf8))])
        let off = ClipboardCapture.evaluate(snapshot: auto, source: TestSupport.source(), config: ClipboardCaptureConfig())
        #expect(off.clip?.kind == .richText)
        var prefs = Preferences()
        prefs.ignoreAutoGenerated = true
        let on = ClipboardCapture.evaluate(snapshot: auto, source: TestSupport.source(), config: ClipboardCaptureConfig(preferences: prefs))
        #expect(on.clip == nil)
        #expect(on.rejection == .autoGeneratedMarker(PasteboardMarkers.autoGenerated.rawValue))

        // Excluded source app
        var excludedPrefs = Preferences()
        excludedPrefs.excludeApps.append(ExcludedApp(name: "合成排除应用", bundleID: "com.example.excluded"))
        let excluded = ClipboardCapture.evaluate(
            snapshot: HTMLTestSupport.htmlSnapshot(String(decoding: html, as: UTF8.self)),
            source: CaptureSource(appName: "合成排除应用", bundleID: "com.example.excluded"),
            config: ClipboardCaptureConfig(preferences: excludedPrefs)
        )
        #expect(excluded.clip == nil)
        #expect(excluded.rejection == .excludedApp("合成排除应用"))

        // Own-write marker
        let own = TestSupport.snapshot([(.html, html), (PasteboardMarkers.ownWrite, Data("1".utf8))])
        let o = ClipboardCapture.evaluate(snapshot: own, source: TestSupport.source(), config: ClipboardCaptureConfig())
        #expect(o.clip == nil)
        #expect(o.rejection == .ownWrite)

        // Normal HTML from a normal app is still captured as richText through the full pipeline.
        let normal = ClipboardCapture.evaluate(snapshot: HTMLTestSupport.htmlSnapshot(String(decoding: html, as: UTF8.self)),
                                               source: TestSupport.source(), config: ClipboardCaptureConfig())
        #expect(normal.clip?.kind == .richText)
        #expect(normal.clip?.plainText == "保密 HTML")
    }

    @Test("size limits: oversized HTML degrades/skips with log; extracted plain text truncates; preview 280")
    func sizeLimits() throws {
        let html = "<p style=\"color:#c0392b;font-size:20px\"><b>Big styled HTML content</b> padding padding padding</p>"
        let htmlData = Data(html.utf8)
        let small = CaptureLimits(maxTextBytes: 1_000_000, previewTruncationThresholdBytes: 500_000, previewMaxCharacters: 280,
                                  maxTitleCharacters: 40, maxAttachmentBytes: 40, rapidWriteThreshold: 0.5)
        #expect(htmlData.count > 40)

        // Oversized HTML + plain text fallback -> degrades to text with a log.
        let withPlain = TestSupport.snapshot([(.html, htmlData), (.string, Data("纯文本兜底 fallback".utf8))])
        let degraded = ClipParser.parseDetailed(snapshot: withPlain, source: TestSupport.source(), now: TestSupport.date(0), limits: small)
        let textClip = try #require(degraded.clip)
        #expect(textClip.kind == .text)
        #expect(textClip.plainText == "纯文本兜底 fallback")
        #expect(textClip.payloadData == nil)
        #expect(degraded.logs.contains { $0.contains("HTML 附件超过") })

        // Oversized HTML alone -> skipped with attachmentTooLarge and a log, no crash.
        let alone = ClipParser.parseDetailed(snapshot: HTMLTestSupport.htmlSnapshot(html), source: TestSupport.source(), now: TestSupport.date(0), limits: small)
        #expect(alone.clip == nil)
        #expect(alone.rejection == .attachmentTooLarge(byteCount: htmlData.count, limit: 40))
        #expect(!alone.logs.isEmpty)

        // Default 25 MB cap: 25 MB + 1 bytes of HTML is skipped without parsing/crashing.
        let huge = Data(repeating: UInt8(ascii: "a"), count: 25 * 1024 * 1024 + 1)
        let hugeOutcome = ClipParser.parseDetailed(snapshot: TestSupport.snapshot([(.html, huge)]), source: TestSupport.source(), now: TestSupport.date(0))
        #expect(hugeOutcome.clip == nil)
        #expect(hugeOutcome.rejection == .attachmentTooLarge(byteCount: huge.count, limit: CaptureLimits.default.maxAttachmentBytes))
        #expect(hugeOutcome.logs.contains { $0.contains("25 MB") })

        // Extracted plain text is truncated to maxTextBytes with truncated=true and a log.
        let tinyText = CaptureLimits(maxTextBytes: 12, previewTruncationThresholdBytes: 1_000, previewMaxCharacters: 3,
                                     maxTitleCharacters: 4, maxAttachmentBytes: 10_000, rapidWriteThreshold: 0.5)
        let longHTML = "<p style=\"color:red\"><b>你好世界</b>abcdefghijklmnop</p>"
        let truncatedOutcome = ClipParser.parseDetailed(snapshot: HTMLTestSupport.htmlSnapshot(longHTML),
                                                        source: TestSupport.source(), now: TestSupport.date(0), limits: tinyText)
        let cut = try #require(truncatedOutcome.clip)
        #expect(cut.kind == .richText)
        #expect(cut.truncated)
        #expect(cut.plainText == "你好世界") // 4 chars = 12 UTF-8 bytes (adding "a" would exceed 12)
        #expect(cut.characterCount == cut.plainText.count)
        #expect(cut.previewText == "你好世") // previewMaxCharacters = 3
        #expect(cut.title == "你好世界") // maxTitleCharacters = 4
        #expect(truncatedOutcome.logs.contains { $0.contains("5 MB") })

        // Default preview is bounded to 280 characters.
        let longPlain = String(repeating: "字", count: 600)
        let bigStyled = "<p style=\"color:#b03a2e\"><b>\(longPlain)</b></p>"
        let clip = try #require(TestSupport.parse(HTMLTestSupport.htmlSnapshot(bigStyled)))
        #expect(clip.kind == .richText)
        #expect(clip.previewText.count == 280)
        #expect(clip.characterCount == 600)
    }

    @Test("empty, script-only, malformed and undecodable HTML never crash and create no card")
    func malformedAndEmpty() throws {
        let cases: [(String, Data?)] = [
            ("empty html data", Data()),
            ("whitespace html", Data("   \n\t  ".utf8)),
            ("empty markup", Data("<html><body></body></html>".utf8)),
            ("script only", Data("<script>fetch('http://x')</script>".utf8)),
            ("unclosed script", Data("<script>var a = 1;".utf8)),
            ("unclosed tag", Data("<div><p style=\"color:red".utf8)),
            ("closing only", Data("</div></p></span>".utf8)),
            ("undecodable bytes", Data([0xFF, 0x00, 0x81, 0x82, 0xFF])),
            ("invalid utf8 without bom", Data([0xC3, 0x28, 0xA0, 0xA1])),
            ("nul heavy", Data(repeating: 0x00, count: 64))
        ]
        for (name, data) in cases {
            let outcome = ClipParser.parseDetailed(snapshot: TestSupport.snapshot([(.html, data ?? Data())]),
                                                   source: TestSupport.source(), now: TestSupport.date(0))
            #expect(outcome.clip == nil, "expected no card for \(name)")
        }

        // Angle-soup / broken markup without meaningful content must not crash (text is allowed).
        for raw in ["<<<<<>>>>>", "<div <span <b", "><><><", "<p></p><div><"] {
            _ = ClipParser.parseDetailed(snapshot: TestSupport.snapshot([(.html, Data(raw.utf8))]),
                                         source: TestSupport.source(), now: TestSupport.date(0))
        }

        // Malformed but has readable body text: recovers text and doesn't crash.
        let partial = TestSupport.parse(HTMLTestSupport.htmlSnapshot("<div><b style=\"color:red\">Unclosed bold text"))
        let recovered = try #require(partial)
        #expect(recovered.kind == .richText)
        #expect(recovered.plainText == "Unclosed bold text")

        // Weird nested / unknown / attribute-heavy input.
        let noise = String(repeating: "<div data-x=\"&quot;><span></span><unknown attr=1>", count: 200) + "tail text"
        let noiseClip = try #require(TestSupport.parse(HTMLTestSupport.htmlSnapshot(noise)))
        #expect(noiseClip.kind == .text)
        #expect(noiseClip.plainText.hasSuffix("tail text"))
    }

    @Test("HTML dedupe hash is stable; repeated copy dedupes in the store; persistent across restart")
    func hashDedupeAndRestart() throws {
        let html = HTMLTestSupport.styledHTML
        let clip1 = try #require(ClipParser.parse(snapshot: HTMLTestSupport.htmlSnapshot(html), source: TestSupport.source(), now: TestSupport.date(0)))
        let clip2 = try #require(ClipParser.parse(snapshot: HTMLTestSupport.htmlSnapshot(html), source: TestSupport.source(), now: TestSupport.date(30)))
        #expect(clip1.kind == .richText)
        #expect(clip1.contentHash == clip2.contentHash)
        #expect(clip1.payloadData == clip2.payloadData)

        let (paths, dir) = TestSupport.makeTempPaths("html-store")
        defer { TestSupport.cleanup(dir) }
        var savedID = ""
        var payload: Data?
        do {
            let store = try SQLiteStore(paths: paths)
            let first = try store.save(clip1)
            #expect(!first.didDeduplicate)
            savedID = first.item.id
            let second = try store.save(clip2, now: TestSupport.date(60))
            #expect(second.didDeduplicate)
            #expect(second.item.id == savedID)
            #expect(try store.itemCount() == 1)
            let item = try #require(try store.item(id: savedID))
            #expect(item.kind == .richText)
            #expect(item.attachmentType == "public.rtf")
            #expect(item.attachmentFile?.hasSuffix(".rtf") == true)
            #expect(item.plainText == HTMLTestSupport.styledHTMLPlain)
            #expect(item.previewText == HTMLTestSupport.styledHTMLPlain)
            let url = try #require(store.attachmentURL(for: item))
            #expect(FileManager.default.fileExists(atPath: url.path))
            payload = store.attachmentData(for: item)
            #expect(payload == clip1.payloadData)
            // Search works on the readable body.
            #expect(ClipSearch.matches(item, query: "蓝色斜体"))
            #expect(ClipSearch.matches(item, query: "html 下划线"))
            #expect(!ClipSearch.matches(item, query: "不存在的词"))
            store.close()
        }

        // "Restart": open a fresh store instance on the same data dir and read/write back.
        let store = try SQLiteStore(paths: paths)
        defer { store.close() }
        let item = try #require(try store.item(id: savedID))
        let rtfData = try #require(store.attachmentData(for: item))
        #expect(rtfData == payload)
        let decoded = try #require(HTMLTestSupport.decodeRTF(rtfData))
        let summary = HTMLTestSupport.rtfSummary(decoded)
        #expect(summary.bold && summary.italic && summary.colored)
        #expect(decoded.string == HTMLTestSupport.styledHTMLPlain)

        // Named-pasteboard write-back: original writes public.rtf + plain text.
        let pb = NamedPasteboard("html-writeback")
        let original = PasteboardWriter.write(item: item, payloadData: rtfData, mode: .original, to: pb.pasteboard)
        #expect(original.didWrite)
        #expect(original.usedPlainTextFallbackForRichText == false)
        #expect(original.ownMarkerWritten)
        let types = pb.pasteboard.types ?? []
        #expect(types.contains(PasteboardMarkers.ownWrite))
        #expect(types.contains(NSPasteboard.PasteboardType("public.rtf")))
        #expect(types.contains(.string))
        let written = try #require(pb.pasteboard.data(forType: NSPasteboard.PasteboardType("public.rtf")))
        #expect(written == rtfData)
        let writtenDecoded = try #require(HTMLTestSupport.decodeRTF(written))
        #expect(HTMLTestSupport.rtfSummary(writtenDecoded).bold)
        #expect(pb.pasteboard.string(forType: .string) == item.plainText)

        // Plain-text mode: only public.utf8-plain-text (+ own marker), no RTF.
        let plain = PasteboardWriter.write(item: item, payloadData: rtfData, mode: .plainText, to: pb.pasteboard)
        #expect(plain.didWrite)
        #expect(plain.changeCount > original.changeCount)
        let plainTypes = pb.pasteboard.types ?? []
        #expect(plainTypes.contains(.string))
        #expect(plainTypes.contains(PasteboardMarkers.ownWrite))
        #expect(!plainTypes.contains(NSPasteboard.PasteboardType("public.rtf")))
        let legacyString = NSPasteboard.PasteboardType("NSStringPboardType")
        let contentTypes = plainTypes.filter { $0 != PasteboardMarkers.ownWrite && $0 != legacyString }
        #expect(contentTypes == [.string], "types: \(plainTypes.map(\.rawValue))")
        #expect(pb.pasteboard.data(forType: NSPasteboard.PasteboardType("public.rtf")) == nil)
        #expect(pb.pasteboard.string(forType: .string) == item.plainText)
    }
}
