import AppKit

extension HTMLRichText {
    // MARK: Builder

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
