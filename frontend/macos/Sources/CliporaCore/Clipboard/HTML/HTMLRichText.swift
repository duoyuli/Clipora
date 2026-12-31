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
}
