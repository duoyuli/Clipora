import Foundation

extension HTMLRichText {
    // MARK: Tokenizer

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

    // MARK: Entity decoding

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
}
