import AppKit

func highlightedAttributed(_ text: String,
                           tokens: [String],
                           font: NSFont,
                           color: NSColor,
                           paragraphStyle: NSParagraphStyle? = nil) -> NSAttributedString {
    var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    if let paragraphStyle { attrs[.paragraphStyle] = paragraphStyle }
    let result = NSMutableAttributedString(string: text, attributes: attrs)
    guard !tokens.isEmpty, !text.isEmpty else { return result }
    let ns = text as NSString
    let highlight = NSColor.systemYellow.withAlphaComponent(0.42)
    for token in tokens where !token.isEmpty {
        var searchRange = NSRange(location: 0, length: ns.length)
        while searchRange.length > 0 {
            let found = ns.range(of: token, options: [.caseInsensitive], range: searchRange)
            if found.location == NSNotFound { break }
            result.addAttribute(.backgroundColor, value: highlight, range: found)
            let next = found.location + max(found.length, 1)
            searchRange = NSRange(location: next, length: ns.length - next)
        }
    }
    return result
}

/// Lighten dark RTF foreground colors when drawn on a dark card/panel so real rich-text
/// styling stays legible; hue and font/size attributes are preserved.
func adaptiveRichText(_ attributed: NSAttributedString, forDark: Bool) -> NSAttributedString {
    guard forDark, attributed.length > 0 else { return attributed }
    let mutable = NSMutableAttributedString(attributedString: attributed)
    mutable.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: mutable.length)) { value, range, _ in
        guard let color = value as? NSColor, let rgb = color.usingColorSpace(.sRGB) else { return }
        let r = rgb.redComponent, g = rgb.greenComponent, b = rgb.blueComponent
        let brightness = 0.299 * r + 0.587 * g + 0.114 * b
        if brightness < 0.5 {
            let lightened = NSColor(srgbRed: min(1, r * 0.72 + 0.56),
                                    green: min(1, g * 0.72 + 0.56),
                                    blue: min(1, b * 0.72 + 0.56),
                                    alpha: rgb.alphaComponent)
            mutable.addAttribute(.foregroundColor, value: lightened, range: range)
        }
    }
    return mutable
}
