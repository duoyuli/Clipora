//
//  HTMLRichText.swift
//  CliporaCore
//
//  Pure Swift HTML tokenizer / sanitizer / style mapper for clipboard HTML (public.html and
//  legacy "Apple HTML pasteboard type"). Converts a safe text-only subset of HTML into an
//  NSAttributedString that can be saved as RTF (public.rtf) and shown/pasted with formatting.
//
//  Safety guarantees (by construction, no WebKit / no NSString HTML import / no third-party code):
//   - Never executes scripts: <script> bodies are skipped without being parsed as content.
//   - Never loads external resources: no network/file APIs are called; CSS url(...) values are
//     ignored, and src/href are only read by `singleImage`; <img>, <iframe>, <object>, <embed>, <link>, <meta>,
//     <style> (including @import) and similar non-body elements are dropped entirely.
//   - <head>, <title>, <noscript>, <template> and hidden elements are not included in body text.
//
//

import Foundation
import AppKit

public enum HTMLRichText {
    public struct ParseResult {
        /// Styled attributed string built from the HTML body text.
        public let attributedString: NSAttributedString
        /// Readable plain-text representation (paragraph line breaks preserved).
        public let plainText: String
        /// True when the HTML carried recognizable visual styling (bold/italic/underline/strike,
        /// colour, background, font family/size, headings, lists, alignment, preformatted code).
        public let isStyled: Bool
    }

    // MARK: - Public entry points

    /// Decode clipboard HTML bytes (UTF-8 preferred, BOM aware) and parse them.
    public static func parse(data: Data) -> ParseResult? {
        guard !data.isEmpty else { return nil }
        guard let html = decodeText(data) else { return nil }
        return parse(html)
    }

    public static func parse(_ html: String) -> ParseResult {
        let tokens = tokenize(Array(html.utf8))
        let builder = Builder()
        for token in tokens {
            builder.consume(token)
        }
        return builder.finish()
    }

    public struct SingleImage: Equatable {
        public let source: String
        /// Where the image links to, when it is inside a link.
        public let link: String?
        public let alt: String
    }

    /// The image when the HTML shows exactly one and no text, as when one image is selected on a web page.
    /// Only reads the addresses; nothing is loaded.
    public static func singleImage(in data: Data) -> SingleImage? {
        guard let html = decodeText(data) else { return nil }
        var link: String?
        var image: SingleImage?
        // GitHub and others put the image inside <picture>, next to versions for other screens.
        for token in tokenize(Array(html.utf8), dropping: rawSkipElements.subtracting(["picture"])) {
            switch token {
            case .text(let raw):
                guard decodeEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            case .start(let name, let attributes, _):
                func value(_ key: String) -> String? { attributes.first { $0.0 == key }?.1 }
                if name == "a" {
                    link = value("href")
                } else if name == "img" {
                    guard image == nil, let source = value("src") else { return nil }
                    image = SingleImage(source: source, link: link, alt: value("alt") ?? "")
                }
            case .end(let name):
                if name == "a" { link = nil }
            }
        }
        return image
    }

    /// Encode the attributed string as RTF bytes (AppKit's RTF writer — no HTML import).
    /// Serialized so concurrent captures never race inside AppKit's text system.
    private static let rtfLock = NSLock()

    public static func rtfData(from attributed: NSAttributedString) -> Data? {
        guard attributed.length > 0 else { return nil }
        rtfLock.lock()
        defer { rtfLock.unlock() }
        let full = NSRange(location: 0, length: attributed.length)
        do {
            let data = try attributed.data(from: full, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
            return data.isEmpty ? nil : data
        } catch {
            return nil
        }
    }

    public static func decodeText(_ data: Data) -> String? {
        var bytes = [UInt8](data)
        // Strip UTF-8 BOM if present.
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            bytes.removeFirst(3)
        }
        let trimmed = Data(bytes)
        if let s = String(data: trimmed, encoding: .utf8) { return s }
        if trimmed.count >= 2 {
            let b0 = bytes[0], b1 = bytes[1]
            if (b0 == 0xFF && b1 == 0xFE) || (b0 == 0xFE && b1 == 0xFF) {
                if let s = String(data: trimmed, encoding: .utf16) { return s }
            }
        }
        // Invalid byte sequences are treated as undecodable (no card is created for garbage HTML).
        // UTF-16 is only accepted when a BOM identifies it; arbitrary bytes never become text.
        return nil
    }

    // MARK: - Style model

    struct Style {
        var bold = false
        var italic = false
        var underline = false
        var strike = false
        var color: NSColor? = nil
        var backgroundColor: NSColor? = nil
        var fontSize: CGFloat? = nil
        var fontFamily: String? = nil
        var monospace = false
        var paragraphIndent: CGFloat = 0
        var alignment: NSTextAlignment? = nil
        var preserveWhitespace = false
        var headingLevel: Int? = nil
    }

    static let baseFontSize: CGFloat = 12

    // MARK: - Tokenizer

    enum Token {
        case text(String)
        case start(String, [(String, String)], Bool)
        case end(String)
    }

    /// Elements whose entire content is dropped without being interpreted as text.
    static let rawSkipElements: Set<String> = [
        "script", "style", "noscript", "template", "head", "title", "iframe", "object",
        "svg", "canvas", "video", "audio", "textarea", "noframes", "xmp", "picture", "math", "select"
    ]

    static let voidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta",
        "param", "source", "track", "wbr"
    ]

    static let blockTags: Set<String> = [
        "p", "div", "section", "article", "header", "footer", "main", "aside", "nav",
        "blockquote", "pre", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "li",
        "dl", "dt", "dd", "table", "thead", "tbody", "tfoot", "tr", "figure", "figcaption",
        "address", "center", "details", "summary", "form", "fieldset", "legend"
    ]

    static func isWS(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0C
    }

    static func isASCIILetter(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }

    static func isNameByte(_ b: UInt8) -> Bool {
        isASCIILetter(b) || (b >= 0x30 && b <= 0x39) || b == 0x2D || b == 0x5F || b == 0x3A || b == 0x2E
    }

    static func lowerASCII(_ bytes: ArraySlice<UInt8>) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        for b in bytes {
            if b >= 0x41 && b <= 0x5A { out.append(b + 32) } else { out.append(b) }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Advance past the closing tag of a raw-skip element (`</name ...>`); returns the index after `>`.
    static func skipRawElementEnd(_ bytes: [UInt8], from start: Int, name: String) -> Int {
        let n = bytes.count
        let target = Array(name.utf8)
        var j = start
        while j + 1 < n {
            if bytes[j] == 0x3C && bytes[j + 1] == 0x2F { // "</"
                let k = j + 2
                var matched = true
                if k + target.count <= n {
                    for t in 0..<target.count {
                        var b = bytes[k + t]
                        if b >= 0x41 && b <= 0x5A { b += 32 }
                        if b != target[t] { matched = false; break }
                    }
                } else {
                    matched = false
                }
                if matched {
                    let after = k + target.count
                    if after < n, isWS(bytes[after]) || bytes[after] == 0x3E {
                        var m = after
                        while m < n && bytes[m] != 0x3E { m += 1 }
                        return m < n ? m + 1 : n
                    }
                }
            }
            j += 1
        }
        return n
    }

    static func tokenize(_ bytes: [UInt8], dropping dropped: Set<String> = rawSkipElements) -> [Token] {
        var tokens: [Token] = []
        let n = bytes.count
        var cursor = 0
        var pos = 0

        func textToken(_ range: Range<Int>) -> Token {
            .text(String(decoding: bytes[range], as: UTF8.self))
        }

        while pos < n {
            if bytes[pos] != 0x3C { pos += 1; continue } // '<'
            // Comment <!-- ... -->
            if pos + 3 < n, bytes[pos + 1] == 0x21, bytes[pos + 2] == 0x2D, bytes[pos + 3] == 0x2D {
                if pos > cursor { tokens.append(textToken(cursor..<pos)) }
                var j = pos + 4
                while j + 2 < n && !(bytes[j] == 0x2D && bytes[j + 1] == 0x2D && bytes[j + 2] == 0x3E) { j += 1 }
                let end = j + 2 < n ? j + 3 : n
                cursor = end
                pos = end
                continue
            }
            // Declarations / processing instructions <! ... > <? ... >
            if pos + 1 < n, bytes[pos + 1] == 0x21 || bytes[pos + 1] == 0x3F {
                if pos > cursor { tokens.append(textToken(cursor..<pos)) }
                var j = pos + 2
                while j < n && bytes[j] != 0x3E { j += 1 }
                let end = j < n ? j + 1 : n
                cursor = end
                pos = end
                continue
            }
            // End tag </name ...>
            if pos + 1 < n, bytes[pos + 1] == 0x2F {
                var j = pos + 2
                guard j < n, isASCIILetter(bytes[j]) else { pos += 1; continue }
                let nameStart = j
                while j < n && isNameByte(bytes[j]) { j += 1 }
                let name = lowerASCII(bytes[nameStart..<j])
                while j < n && bytes[j] != 0x3E { j += 1 }
                let end = j < n ? j + 1 : n
                if pos > cursor { tokens.append(textToken(cursor..<pos)) }
                tokens.append(.end(name))
                cursor = end
                pos = end
                continue
            }
            // Start tag <name ...>
            if pos + 1 < n, isASCIILetter(bytes[pos + 1]) {
                var j = pos + 1
                let nameStart = j
                while j < n && isNameByte(bytes[j]) { j += 1 }
                let name = lowerASCII(bytes[nameStart..<j])
                var attrs: [(String, String)] = []
                var selfClosing = false
                while j < n {
                    while j < n && isWS(bytes[j]) { j += 1 }
                    if j >= n { break }
                    if bytes[j] == 0x3E { j += 1; break }
                    if bytes[j] == 0x2F {
                        if j + 1 < n && bytes[j + 1] == 0x3E { selfClosing = true; j += 2; break }
                        j += 1
                        continue
                    }
                    let aStart = j
                    while j < n && !isWS(bytes[j]) && bytes[j] != 0x3D && bytes[j] != 0x3E && bytes[j] != 0x2F { j += 1 }
                    if j == aStart { j += 1; continue }
                    let aName = lowerASCII(bytes[aStart..<j])
                    while j < n && isWS(bytes[j]) { j += 1 }
                    var aValue = ""
                    if j < n && bytes[j] == 0x3D {
                        j += 1
                        while j < n && isWS(bytes[j]) { j += 1 }
                        if j < n && (bytes[j] == 0x22 || bytes[j] == 0x27) {
                            let quote = bytes[j]
                            j += 1
                            let vStart = j
                            while j < n && bytes[j] != quote { j += 1 }
                            aValue = decodeEntities(String(decoding: bytes[vStart..<j], as: UTF8.self))
                            if j < n { j += 1 }
                        } else {
                            let vStart = j
                            while j < n && !isWS(bytes[j]) && bytes[j] != 0x3E { j += 1 }
                            aValue = decodeEntities(String(decoding: bytes[vStart..<j], as: UTF8.self))
                        }
                    }
                    attrs.append((aName, aValue))
                }
                if pos > cursor { tokens.append(textToken(cursor..<pos)) }
                if !selfClosing, dropped.contains(name) {
                    // Swallow the raw element body and its closing tag entirely.
                    j = skipRawElementEnd(bytes, from: j, name: name)
                    cursor = j
                    pos = j
                    continue
                }
                tokens.append(.start(name, attrs, selfClosing))
                cursor = j
                pos = j
                continue
            }
            // A '<' that does not begin markup is literal text; keep it in the current text run.
            pos += 1
        }
        if cursor < n { tokens.append(textToken(cursor..<n)) }
        return tokens
    }

    // MARK: - Entity decoding

    static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "nbsp": " ", "ensp": " ", "emsp": " ", "thinsp": " ",
        "mdash": "—", "ndash": "–", "hellip": "…", "copy": "©", "reg": "®", "trade": "™",
        "laquo": "«", "raquo": "»", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "bull": "•", "middot": "·", "times": "×", "divide": "÷", "plusmn": "±", "deg": "°",
        "yen": "¥", "euro": "€", "pound": "£", "cent": "¢"
    ]

    static func decodeEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var result = ""
        result.reserveCapacity(input.count)
        var i = input.startIndex
        while i < input.endIndex {
            if input[i] == "&" {
                let after = input.index(after: i)
                if let semi = input[after...].firstIndex(of: ";") {
                    let body = input[after..<semi]
                    if !body.isEmpty, body.count <= 12, let decoded = entity(body) {
                        result.append(decoded)
                        i = input.index(after: semi)
                        continue
                    }
                }
            }
            result.append(input[i])
            i = input.index(after: i)
        }
        return result
    }

    static func entity(_ body: Substring) -> String? {
        if body.hasPrefix("#") {
            var digits = body.dropFirst()
            var radix: UInt32 = 10
            if digits.first == "x" || digits.first == "X" {
                radix = 16
                digits = digits.dropFirst()
            }
            guard !digits.isEmpty, let value = UInt32(digits, radix: Int(radix)),
                  value > 0, value <= 0x10FFFF, !(value >= 0xD800 && value <= 0xDFFF),
                  let scalar = UnicodeScalar(value) else { return nil }
            return String(Character(scalar))
        }
        return namedEntities[body.lowercased()]
    }

    // MARK: - CSS style attribute handling

    static func applyStyleAttribute(_ raw: String, to style: inout Style) {
        var remaining = raw[...]
        while let semi = remaining.firstIndex(of: ";") {
            applyDeclaration(remaining[..<semi], to: &style)
            remaining = remaining[remaining.index(after: semi)...]
        }
        if !remaining.isEmpty { applyDeclaration(remaining, to: &style) }
    }

    static func applyDeclaration(_ decl: Substring, to style: inout Style) {
        guard let colon = decl.firstIndex(of: ":") else { return }
        let prop = decl[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var value = decl[decl.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip !important suffix.
        let lower = value.lowercased()
        if let range = lower.range(of: "!important") {
            value = String(value[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let v = value.lowercased()
        // Never interpret CSS url(...), @import or expression(...) — no external resources.
        if v.contains("url(") || v.contains("@import") || v.contains("expression(") { return }
        guard !v.isEmpty else { return }
        switch prop {
        case "color":
            if let color = parseColor(v) { style.color = color }
        case "background-color", "background":
            if let color = parseColor(v) { style.backgroundColor = color }
        case "font-weight":
            if v == "bold" || v == "bolder" {
                style.bold = true
            } else if v == "normal" || v == "lighter" {
                style.bold = false
            } else if let weight = Int(v) {
                style.bold = weight >= 600
            }
        case "font-style":
            if v == "italic" || v == "oblique" { style.italic = true }
            else if v == "normal" { style.italic = false }
        case "font-size":
            if let size = parseFontSize(v, parent: style) { style.fontSize = size }
        case "font-family":
            if let family = parseFontFamily(value) { style.fontFamily = family }
        case "text-decoration", "text-decoration-line":
            if v == "none" {
                style.underline = false
                style.strike = false
            } else {
                if v.contains("underline") { style.underline = true }
                if v.contains("line-through") { style.strike = true }
            }
        case "text-align":
            switch v {
            case "left": style.alignment = .left
            case "center": style.alignment = .center
            case "right": style.alignment = .right
            default: break
            }
        default:
            break
        }
    }

    static func parseFontFamily(_ raw: String) -> String? {
        let first = raw.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? raw
        var family = first.trimmingCharacters(in: .whitespacesAndNewlines)
        family = family.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        family = family.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !family.isEmpty else { return nil }
        switch family.lowercased() {
        case "sans-serif", "-apple-system", "system-ui", "blinkmacsystemfont", "ui-sans-serif":
            return "Helvetica"
        case "serif", "ui-serif":
            return "Times New Roman"
        case "monospace", "ui-monospace":
            return "Menlo"
        case "cursive", "fantasy":
            return nil
        default:
            return family
        }
    }

    static func parseFontSize(_ raw: String, parent: Style) -> CGFloat? {
        let current = parent.fontSize ?? baseFontSize
        let v = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let keywords: [String: CGFloat] = [
            "xx-small": 7, "x-small": 9, "small": 10.5, "medium": 12, "large": 14.4,
            "x-large": 18, "xx-large": 24, "xxx-large": 36
        ]
        if let k = keywords[v] { return k }
        if v == "larger" { return min(200, current * 1.2) }
        if v == "smaller" { return max(1, current / 1.2) }
        if v.hasSuffix("%"), let n = Double(v.dropLast()) {
            return clampSize(current * CGFloat(n) / 100)
        }
        if v.hasSuffix("em"), !v.hasSuffix("rem"), let n = Double(v.dropLast(2)) {
            return clampSize(current * CGFloat(n))
        }
        if v.hasSuffix("rem"), let n = Double(v.dropLast(3)) {
            return clampSize(baseFontSize * CGFloat(n))
        }
        if v.hasSuffix("px"), let n = Double(v.dropLast(2)) {
            return clampSize(CGFloat(n) * 0.75)
        }
        if v.hasSuffix("pt"), let n = Double(v.dropLast(2)) {
            return clampSize(CGFloat(n))
        }
        if let n = Double(v) { return clampSize(CGFloat(n)) }
        return nil
    }

    static func clampSize(_ value: CGFloat) -> CGFloat {
        min(200, max(1, value))
    }

    static func parseColor(_ raw: String) -> NSColor? {
        let v = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !v.isEmpty, !v.contains("url("), v != "transparent", v != "inherit", v != "initial", v != "currentcolor" else { return nil }
        if v.hasPrefix("#") {
            var hex = String(v.dropFirst())
            guard hex.allSatisfy({ $0.isHexDigit }) else { return nil }
            if hex.count == 3 || hex.count == 4 {
                hex = hex.map { "\($0)\($0)" }.joined()
            }
            guard hex.count == 6 || hex.count == 8, let value = UInt32(hex, radix: 16) else { return nil }
            let r, g, b, a: CGFloat
            if hex.count == 6 {
                r = CGFloat((value >> 16) & 0xFF) / 255
                g = CGFloat((value >> 8) & 0xFF) / 255
                b = CGFloat(value & 0xFF) / 255
                a = 1
            } else {
                r = CGFloat((value >> 24) & 0xFF) / 255
                g = CGFloat((value >> 16) & 0xFF) / 255
                b = CGFloat((value >> 8) & 0xFF) / 255
                a = CGFloat(value & 0xFF) / 255
            }
            return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
        }
        if v.hasPrefix("rgb(") || v.hasPrefix("rgba(") {
            guard let open = v.firstIndex(of: "("), let close = v.lastIndex(of: ")"), open < close else { return nil }
            let inner = v[v.index(after: open)..<close]
            let parts = inner.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" }).map(String.init)
            guard parts.count >= 3 else { return nil }
            func component(_ s: String) -> CGFloat? {
                if s.hasSuffix("%"), let n = Double(s.dropLast()) { return CGFloat(min(100, max(0, n)) / 100) }
                if let n = Double(s) { return CGFloat(min(255, max(0, n)) / 255) }
                return nil
            }
            guard let r = component(parts[0]), let g = component(parts[1]), let b = component(parts[2]) else { return nil }
            var a: CGFloat = 1
            if parts.count >= 4 {
                if parts[3].hasSuffix("%"), let n = Double(parts[3].dropLast()) { a = CGFloat(min(100, max(0, n)) / 100) }
                else if let n = Double(parts[3]) { a = CGFloat(min(1, max(0, n))) }
            }
            return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
        }
        if let named = namedColors[v] {
            return NSColor(srgbRed: named.0, green: named.1, blue: named.2, alpha: 1)
        }
        return nil
    }

    static let namedColors: [String: (CGFloat, CGFloat, CGFloat)] = [
        "black": (0, 0, 0), "white": (1, 1, 1), "red": (1, 0, 0), "green": (0, 0.502, 0),
        "blue": (0, 0, 1), "yellow": (1, 1, 0), "orange": (1, 0.647, 0), "purple": (0.502, 0, 0.502),
        "gray": (0.502, 0.502, 0.502), "grey": (0.502, 0.502, 0.502), "silver": (0.753, 0.753, 0.753),
        "maroon": (0.502, 0, 0), "navy": (0, 0, 0.502), "teal": (0, 0.502, 0.502),
        "olive": (0.502, 0.502, 0), "lime": (0, 1, 0), "aqua": (0, 1, 1), "cyan": (0, 1, 1),
        "fuchsia": (1, 0, 1), "magenta": (1, 0, 1), "pink": (1, 0.753, 0.796),
        "brown": (0.647, 0.165, 0.165), "gold": (1, 0.843, 0), "indigo": (0.294, 0, 0.51),
        "coral": (1, 0.498, 0.314), "crimson": (0.863, 0.078, 0.235), "darkblue": (0, 0, 0.545),
        "darkred": (0.545, 0, 0), "darkgreen": (0, 0.392, 0), "lightgray": (0.827, 0.827, 0.827),
        "lightgrey": (0.827, 0.827, 0.827), "darkgray": (0.663, 0.663, 0.663),
        "darkgrey": (0.663, 0.663, 0.663), "skyblue": (0.529, 0.808, 0.922),
        "steelblue": (0.275, 0.51, 0.706), "tomato": (1, 0.388, 0.278), "salmon": (0.98, 0.502, 0.447),
        "khaki": (0.941, 0.902, 0.549), "beige": (0.961, 0.961, 0.863), "ivory": (1, 1, 0.941),
        "lavender": (0.902, 0.902, 0.98), "turquoise": (0.25, 0.878, 0.816),
        "violet": (0.933, 0.51, 0.933), "wheat": (0.961, 0.871, 0.702), "tan": (0.824, 0.706, 0.549),
        "chocolate": (0.824, 0.412, 0.118), "firebrick": (0.698, 0.133, 0.133),
        "forestgreen": (0.133, 0.545, 0.133), "seagreen": (0.18, 0.545, 0.341),
        "slateblue": (0.416, 0.353, 0.804), "sienna": (0.627, 0.322, 0.176)
    ]

    // MARK: - Attributes

    static let headingSizes: [String: CGFloat] = [
        "h1": 24, "h2": 20, "h3": 17, "h4": 15, "h5": 13, "h6": 12
    ]

    static func makeFont(for style: Style) -> NSFont {
        let size = style.fontSize ?? baseFontSize
        var traits: NSFontDescriptor.SymbolicTraits = []
        if style.bold { traits.insert(.bold) }
        if style.italic { traits.insert(.italic) }
        let family = style.fontFamily ?? (style.monospace ? "Menlo" : nil)
        if let family, !family.isEmpty, let base = NSFont(name: family, size: size) {
            if traits.isEmpty { return base }
            let desc = base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(traits))
            return NSFont(descriptor: desc, size: size) ?? base
        }
        let weight: NSFont.Weight = style.bold ? .bold : .regular
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        if style.italic {
            let desc = base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(.italic))
            return NSFont(descriptor: desc, size: size) ?? base
        }
        return base
    }

    static func attributes(for style: Style) -> [NSAttributedString.Key: Any] {
        var attrs: [NSAttributedString.Key: Any] = [.font: makeFont(for: style)]
        if let color = style.color { attrs[.foregroundColor] = color }
        if let bg = style.backgroundColor { attrs[.backgroundColor] = bg }
        if style.underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if style.strike { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if style.paragraphIndent > 0 || style.alignment != nil {
            let paragraph = NSMutableParagraphStyle()
            if style.paragraphIndent > 0 {
                paragraph.headIndent = style.paragraphIndent
                paragraph.firstLineHeadIndent = 0
            }
            if let alignment = style.alignment { paragraph.alignment = alignment }
            attrs[.paragraphStyle] = paragraph
        }
        return attrs
    }

    // MARK: - Builder

    final class Builder {
        private let output = NSMutableAttributedString()
        private var current = Style()
        private var stack: [(name: String, saved: Style)] = []
        private var lists: [(ordered: Bool, counter: Int)] = []
        private var skipStack: [String] = []
        private var tailUnit: unichar? = nil
        private var justAppendedMarker = false
        private var preFirstNewlinePending = false

        private func attributeDict(_ style: Style) -> [NSAttributedString.Key: Any] {
            HTMLRichText.attributes(for: style)
        }

        private func append(_ string: String, style: Style) {
            guard !string.isEmpty else { return }
            output.append(NSAttributedString(string: string, attributes: attributeDict(style)))
            let ns = string as NSString
            tailUnit = ns.length > 0 ? ns.character(at: ns.length - 1) : tailUnit
        }

        private func ensureBreak(_ style: Style) {
            while output.length > 0, tailUnit == 0x20 {
                output.deleteCharacters(in: NSRange(location: output.length - 1, length: 1))
                tailUnit = output.length > 0 ? (output.string as NSString).character(at: output.length - 1) : nil
            }
            guard output.length > 0 else { return }
            if tailUnit != 0x0A {
                append("\n", style: style)
            }
        }

        private func appendForcedBreak(_ style: Style) {
            while output.length > 0, tailUnit == 0x20 {
                output.deleteCharacters(in: NSRange(location: output.length - 1, length: 1))
                tailUnit = output.length > 0 ? (output.string as NSString).character(at: output.length - 1) : nil
            }
            guard output.length > 0 else { return }
            append("\n", style: style)
        }

        private func appendText(_ raw: String, style: Style) {
            guard !raw.isEmpty else { return }
            // Drop NUL and other non-whitespace C0 control characters (garbage/binary payloads).
            let cleaned: String
            if raw.unicodeScalars.contains(where: { ($0.value < 0x20 && $0.value != 0x09 && $0.value != 0x0A && $0.value != 0x0D && $0.value != 0x0C) || $0.value == 0x7F }) {
                var scalars = String.UnicodeScalarView()
                for scalar in raw.unicodeScalars {
                    let v = scalar.value
                    if (v < 0x20 && v != 0x09 && v != 0x0A && v != 0x0D && v != 0x0C) || v == 0x7F { continue }
                    scalars.append(scalar)
                }
                cleaned = String(scalars)
            } else {
                cleaned = raw
            }
            let raw = cleaned
            guard !raw.isEmpty else { return }
            var text: String
            if style.preserveWhitespace {
                text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                if preFirstNewlinePending {
                    preFirstNewlinePending = false
                    if text.hasPrefix("\n") { text.removeFirst() }
                }
            } else {
                var collapsed = ""
                collapsed.reserveCapacity(raw.count)
                var lastWasSpace = false
                for scalar in raw.unicodeScalars {
                    let v = scalar.value
                    if v == 0x20 || v == 0x09 || v == 0x0A || v == 0x0D || v == 0x0C || v == 0x0B || v == 0xA0 {
                        if !lastWasSpace {
                            collapsed.append(" ")
                            lastWasSpace = true
                        }
                    } else {
                        collapsed.unicodeScalars.append(scalar)
                        lastWasSpace = false
                    }
                }
                if collapsed.hasPrefix(" "), tailUnit == nil || tailUnit == 0x0A || tailUnit == 0x20 {
                    collapsed.removeFirst()
                }
                text = collapsed
            }
            guard !text.isEmpty else { return }
            append(text, style: style)
            justAppendedMarker = false
        }

        private func appendEntityDecodedText(_ raw: String, style: Style) {
            appendText(HTMLRichText.decodeEntities(raw), style: style)
        }

        func consume(_ token: Token) {
            switch token {
            case .text(let raw):
                if !skipStack.isEmpty { return }
                appendEntityDecodedText(raw, style: current)

            case .start(let name, let attrs, let selfClosing):
                if !skipStack.isEmpty {
                    if !selfClosing && !HTMLRichText.voidTags.contains(name) {
                        skipStack.append(name)
                    }
                    return
                }
                if !selfClosing, attrs.contains(where: { $0.0 == "hidden" }) {
                    skipStack = [name]
                    return
                }
                handleStart(name: name, attrs: attrs, selfClosing: selfClosing)

            case .end(let name):
                if !skipStack.isEmpty {
                    if let idx = skipStack.lastIndex(of: name) {
                        skipStack.removeLast(skipStack.count - idx)
                    }
                    return
                }
                handleEnd(name: name)
            }
        }

        private func handleStart(name: String, attrs: [(String, String)], selfClosing: Bool) {
            if name == "br" {
                ensureBreak(current)
                return
            }
            if name == "hr" {
                ensureBreak(current)
                return
            }
            if HTMLRichText.voidTags.contains(name) || selfClosing {
                // img/link/meta/input/source/track/etc. and self-closing tags have no body content.
                return
            }
            let isBlock = HTMLRichText.blockTags.contains(name)
            if isBlock {
                if justAppendedMarker {
                    justAppendedMarker = false
                } else {
                    ensureBreak(current)
                }
            }
            let saved = current
            var next = current
            switch name {
            case "b", "strong":
                next.bold = true
            case "i", "em", "cite", "var", "dfn":
                next.italic = true
            case "u", "ins":
                next.underline = true
            case "s", "strike", "del":
                next.strike = true
            case "code", "kbd", "samp", "tt":
                next.monospace = true
            case "small":
                next.fontSize = HTMLRichText.clampSize((next.fontSize ?? HTMLRichText.baseFontSize) * 0.83)
            case "big":
                next.fontSize = HTMLRichText.clampSize((next.fontSize ?? HTMLRichText.baseFontSize) * 1.2)
            case "mark":
                next.backgroundColor = NSColor(srgbRed: 1, green: 0.96, blue: 0.2, alpha: 1)
            case "h1", "h2", "h3", "h4", "h5", "h6":
                next.bold = true
                if let size = HTMLRichText.headingSizes[name] { next.fontSize = size }
                next.headingLevel = Int(name.dropFirst())
            case "pre":
                next.preserveWhitespace = true
                next.monospace = true
            case "center":
                next.alignment = .center
            case "ul", "ol":
                lists.append((ordered: name == "ol", counter: 0))
            case "li":
                next.paragraphIndent = min(120, next.paragraphIndent + 18)
            case "font":
                for (key, value) in attrs {
                    switch key {
                    case "color":
                        if let c = HTMLRichText.parseColor(value) { next.color = c }
                    case "face":
                        if let family = HTMLRichText.parseFontFamily(value) { next.fontFamily = family }
                    case "size":
                        let map: [CGFloat] = [10, 12, 12, 14, 18, 24, 36]
                        if let level = Int(value.trimmingCharacters(in: .whitespaces)), level >= 1, level <= 7 {
                            next.fontSize = map[level - 1]
                        }
                    default: break
                    }
                }
            case "blockquote":
                next.paragraphIndent = min(120, next.paragraphIndent + 18)
            default:
                break
            }
            // style="" attribute overrides tag defaults.
            for (key, value) in attrs where key == "style" {
                HTMLRichText.applyStyleAttribute(value, to: &next)
            }
            stack.append((name: name, saved: saved))
            current = next
            if name == "pre" { preFirstNewlinePending = true }
            if name == "li" {
                var marker = "• "
                if let lastIndex = lists.indices.last, lists[lastIndex].ordered {
                    lists[lastIndex].counter += 1
                    marker = "\(lists[lastIndex].counter). "
                }
                append(marker, style: current)
                justAppendedMarker = true
            }
        }

        private func handleEnd(name: String) {
            guard let idx = stack.lastIndex(where: { $0.name == name }) else { return }
            let saved = stack[idx].saved
            stack.removeLast(stack.count - idx)
            current = saved
            if name == "ul" || name == "ol" {
                if !lists.isEmpty { lists.removeLast() }
            }
            if name == "td" || name == "th" {
                appendText(" ", style: current)
                return
            }
            if HTMLRichText.blockTags.contains(name) {
                ensureBreak(current)
            }
        }

        func finish() -> ParseResult {
            // Trim trailing line breaks / spaces.
            while output.length > 0, let tail = tailUnit, tail == 0x0A || tail == 0x20 {
                output.deleteCharacters(in: NSRange(location: output.length - 1, length: 1))
                tailUnit = output.length > 0 ? (output.string as NSString).character(at: output.length - 1) : nil
            }
            let plain = output.string
            let styled = ClipParser.isStyled(output)
            return ParseResult(attributedString: output, plainText: plain, isStyled: styled && !plain.isEmpty)
        }
    }
}
