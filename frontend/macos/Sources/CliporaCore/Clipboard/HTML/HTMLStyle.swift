import AppKit

extension HTMLRichText {
    // MARK: Style model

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

    // MARK: CSS style attribute handling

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

    // MARK: Attributes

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
}
