//
//  ClipParser.swift
//  CliporaCore
//
//  Pure clipboard content parser: ClipboardSnapshot -> CapturedClip.
//  Detection order: file URLs > image > rich text (styled RTF) > link > plain text.
//  Also handles large-content limits and missing file metadata.
//

import Foundation
import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

public enum ClipParser {
    public static let imageTypePriority: [(type: NSPasteboard.PasteboardType, uti: String)] = [
        (NSPasteboard.PasteboardType("public.png"), "public.png"),
        (NSPasteboard.PasteboardType("public.tiff"), "public.tiff"),
        (NSPasteboard.PasteboardType("public.jpeg"), "public.jpeg"),
        (NSPasteboard.PasteboardType("public.heic"), "public.heic"),
        (NSPasteboard.PasteboardType("com.compuserve.gif"), "com.compuserve.gif"),
        (NSPasteboard.PasteboardType("com.microsoft.bmp"), "com.microsoft.bmp"),
        (NSPasteboard.PasteboardType("org.webmproject.webp"), "org.webmproject.webp")
    ]

    public static func parse(snapshot: ClipboardSnapshot,
                             source: CaptureSource,
                             now: Date = Date(),
                             limits: CaptureLimits = .default) -> CapturedClip? {
        parseDetailed(snapshot: snapshot, source: source, now: now, limits: limits).clip
    }

    public static func parseDetailed(snapshot: ClipboardSnapshot,
                                     source: CaptureSource,
                                     now: Date = Date(),
                                     limits: CaptureLimits = .default) -> ClipParseOutcome {
        var logs: [String] = []
        let sourceName = source.appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? L("未知来源", "Unknown source") : source.appName

        // 1. Files (single or multiple file URLs)
        let urls = fileURLs(from: snapshot)
        let images = imageTypePriority.compactMap { candidate in
            snapshot.data(for: candidate.type).flatMap { $0.isEmpty ? nil : (data: $0, uti: candidate.uti) }
        }
        let isPrivateImage = urls.count == 1 && privateImageType(of: urls[0]) != nil
            && images.contains { $0.data.count <= limits.maxAttachmentBytes && imagePixelSize($0.data) != nil }
        if !urls.isEmpty, !isPrivateImage {
            return .captured(makeFileClip(urls: urls, sourceName: sourceName, sourceBundleID: source.bundleID, now: now), logs: logs)
        }

        // 2. Image
        var imageCandidate = images.first { $0.data.count <= limits.maxAttachmentBytes } ?? images.first
        if let image = imageCandidate, ["public.tiff", "com.microsoft.bmp"].contains(image.uti),
           let png = pngData(from: image.data), png.count < image.data.count {
            // Usually uncompressed: a full-screen image takes 20 MB or more, and 4K passes the limit.
            imageCandidate = (png, "public.png")
        }
        if let image = imageCandidate {
            if image.data.count > limits.maxAttachmentBytes {
                logs.append(L("跳过超过 25 MB 上限的图片附件（\(image.data.count) 字节 > \(limits.maxAttachmentBytes) 字节）", "Image exceeds limit (\(image.data.count) > \(limits.maxAttachmentBytes) bytes)"))
                return .ignored(.attachmentTooLarge(byteCount: image.data.count, limit: limits.maxAttachmentBytes), logs: logs)
            }
            if let size = imagePixelSize(image.data) {
                return .captured(makeImageClip(data: image.data, uti: image.uti, size: size,
                                               sourceName: sourceName, sourceBundleID: source.bundleID, now: now), logs: logs)
            }
            logs.append(L("剪贴板图片数据无法解码，尝试按其它类型解析", "Could not decode image. Trying another format."))
        }

        // One image selected on a web page: browsers copy its address and alt text, not the image.
        if images.isEmpty, let html = htmlData(in: snapshot), html.count <= limits.maxAttachmentBytes,
           let image = HTMLRichText.singleImage(in: html), let address = LinkParser.singleURL(from: image.source) {
            let words = { (text: String) in text.split(whereSeparator: \.isWhitespace) }
            let plain = words(plainText(in: snapshot) ?? "")
            if plain.isEmpty || plain == words(image.alt) {
                return .captured(makeLinkClip(urlString: image.link.flatMap(LinkParser.singleURL) ?? address,
                                              sourceName: sourceName, sourceBundleID: source.bundleID, now: now), logs: logs)
            }
        }

        // 3. Rich text (RTF, then HTML). Only styled RTF/HTML counts as rich text; plain RTF or
        //    unstyled HTML falls back to link/text. RTF styling takes precedence over HTML.
        let rtfData = snapshot.data(for: .rtf)
            ?? snapshot.data(for: PasteboardMarkers.legacyRTF)
        var rtfDecoded: NSAttributedString?
        if let rtfData, !rtfData.isEmpty {
            let decoded = decodeRTF(rtfData)
            rtfDecoded = decoded
            if rtfData.count > limits.maxAttachmentBytes {
                logs.append(L("富文本附件超过 25 MB 上限，已改按纯文本形态保存", "Rich text exceeds 25 MB. Saved plain text."))
            } else if let attr = decoded, attr.length > 0, isStyled(attr) {
                let clip = makeRichTextClip(attr: attr, rtfData: rtfData, limits: limits, logs: &logs,
                                            sourceName: sourceName, sourceBundleID: source.bundleID, now: now)
                return .captured(clip, logs: logs)
            } else if decoded == nil {
                logs.append(L("RTF 数据无法解析，尝试按其它类型解析", "Invalid RTF. Trying another format."))
            }
        }

        // 3b. HTML (public.html or legacy Apple HTML type) — pure-Swift safe parser, never
        //     executes scripts or loads external resources.
        var htmlParsed: HTMLRichText.ParseResult?
        var oversizedHTMLBytes: Int?
        if let htmlData = htmlData(in: snapshot) {
            if htmlData.count > limits.maxAttachmentBytes {
                logs.append(L("HTML 附件超过 25 MB 上限，已改按纯文本形态保存", "HTML exceeds 25 MB. Saved plain text."))
                oversizedHTMLBytes = htmlData.count
            } else if let parsed = HTMLRichText.parse(data: htmlData) {
                htmlParsed = parsed
                if parsed.isStyled, !parsed.plainText.isEmpty {
                    // Single-URL copy wrapped in HTML (e.g. a browser link copy with an anchor
                    // style) must stay a link rather than becoming rich text.
                    if let snapshotPlain = plainText(in: snapshot),
                       let urlString = LinkParser.singleURL(from: snapshotPlain) {
                        return .captured(makeLinkClip(urlString: urlString, sourceName: sourceName,
                                                      sourceBundleID: source.bundleID, now: now), logs: logs)
                    }
                    if let converted = HTMLRichText.rtfData(from: parsed.attributedString) {
                        if converted.count > limits.maxAttachmentBytes {
                            logs.append(L("HTML 转 RTF 后超过 25 MB 上限，已改按纯文本形态保存", "Converted RTF exceeds 25 MB. Saved plain text."))
                            // Fall through to plain-text path using the readable HTML text.
                            let rawText = htmlPlainOrFallback(html: parsed, snapshot: snapshot, rtfDecoded: rtfDecoded)
                            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                            if trimmed.isEmpty { return .ignored(.emptyContent, logs: logs) }
                            if let urlString = LinkParser.singleURL(from: rawText) {
                                return .captured(makeLinkClip(urlString: urlString, sourceName: sourceName,
                                                              sourceBundleID: source.bundleID, now: now), logs: logs)
                            }
                            let clip = makeTextClip(rawText: rawText, limits: limits, logs: &logs,
                                                    sourceName: sourceName, sourceBundleID: source.bundleID, now: now)
                            return .captured(clip, logs: logs)
                        }
                        let clip = makeRichTextClip(attr: parsed.attributedString, rtfData: converted,
                                                    hashPayload: htmlData, limits: limits, logs: &logs,
                                                    sourceName: sourceName, sourceBundleID: source.bundleID, now: now)
                        logs.append(L("HTML 富文本已解析为 \(parsed.plainText.count) 字符纯文本并转换为 RTF 保存", "Saved HTML as RTF (\(parsed.plainText.count) characters)"))
                        return .captured(clip, logs: logs)
                    }
                    logs.append(L("HTML 富文本无法编码为 RTF，已改按纯文本形态保存", "Could not convert HTML to RTF. Saved plain text."))
                }
            } else {
                logs.append(L("HTML 数据无法解析，尝试按其它类型解析", "Could not parse HTML. Trying another format."))
            }
        }

        // 4/5. Plain text -> link or text (HTML readable body used when no plain text exists)
        var plain = plainText(in: snapshot)
        if plain == nil, let attr = rtfDecoded {
            plain = attr.string
        }
        if plain == nil, let html = htmlParsed {
            plain = html.plainText
        }
        guard let rawText = plain else {
            if let oversized = oversizedHTMLBytes {
                return .ignored(.attachmentTooLarge(byteCount: oversized, limit: limits.maxAttachmentBytes), logs: logs)
            }
            if htmlParsed != nil || snapshot.data(for: .string)?.isEmpty == true || snapshot.data(for: PasteboardMarkers.plainText)?.isEmpty == true {
                return .ignored(.emptyContent, logs: logs)
            }
            return .ignored(.unrecognizedContent, logs: logs)
        }
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .ignored(.emptyContent, logs: logs)
        }

        if let urlString = LinkParser.singleURL(from: rawText) {
            return .captured(makeLinkClip(urlString: urlString, sourceName: sourceName,
                                          sourceBundleID: source.bundleID, now: now), logs: logs)
        }

        let clip = makeTextClip(rawText: rawText, limits: limits, logs: &logs,
                                sourceName: sourceName, sourceBundleID: source.bundleID, now: now)
        return .captured(clip, logs: logs)
    }

    /// HTML pasteboard payload: `public.html` preferred, else legacy Apple HTML.
    public static func htmlData(in snapshot: ClipboardSnapshot) -> Data? {
        for type in [PasteboardMarkers.html, PasteboardMarkers.legacyHTML] {
            if let data = snapshot.data(for: type), !data.isEmpty { return data }
        }
        return nil
    }

    private static func htmlPlainOrFallback(html: HTMLRichText.ParseResult,
                                            snapshot: ClipboardSnapshot,
                                            rtfDecoded: NSAttributedString?) -> String {
        if let plain = plainText(in: snapshot) { return plain }
        if let attr = rtfDecoded { return attr.string }
        return html.plainText
    }

    // MARK: Plain text

    public static func plainText(in snapshot: ClipboardSnapshot) -> String? {
        // Prefer AppKit's standard string. A byte-swapped UTF-16 string can still
        // decode successfully, so choose the byte order before decoding.
        for type in [NSPasteboard.PasteboardType.string, PasteboardMarkers.plainText] {
            if let data = snapshot.data(for: type), !data.isEmpty,
               let text = String(data: data, encoding: .utf8) { return text }
        }
        if let data = snapshot.data(for: PasteboardMarkers.utf16PlainText),
           !data.isEmpty, data.count.isMultiple(of: 2) {
            let hasBOM = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
            // public.utf16-plain-text without a BOM uses native order (arm64 LE).
            if let text = String(data: data, encoding: hasBOM ? .utf16 : .utf16LittleEndian),
               !text.isEmpty { return text }
        }
        // Legacy NSStringPboardType
        if let data = snapshot.data(for: NSPasteboard.PasteboardType("NSStringPboardType")),
           let s = String(data: data, encoding: .utf8) {
            return s
        }
        return nil
    }

    // MARK: Files

    public static func fileURLs(from snapshot: ClipboardSnapshot) -> [URL] {
        var result: [URL] = []
        var seen = Set<String>()
        func add(_ url: URL) {
            guard url.isFileURL else { return }
            let path = url.standardizedFileURL.path
            guard !path.isEmpty, !seen.contains(path) else { return }
            seen.insert(path)
            result.append(URL(fileURLWithPath: path))
        }
        for data in snapshot.allData(for: .fileURL) {
            if let s = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if let url = URL(string: trimmed), url.isFileURL {
                    add(url)
                } else if trimmed.hasPrefix("/") {
                    add(URL(fileURLWithPath: trimmed))
                }
            }
        }
        if let data = snapshot.data(for: PasteboardMarkers.legacyFilenames),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) {
            if let paths = plist as? [String] {
                for path in paths where !path.isEmpty { add(URL(fileURLWithPath: path)) }
            } else if let list = plist as? [Any] {
                for case let path as String in list where !path.isEmpty { add(URL(fileURLWithPath: path)) }
            }
        }
        for data in snapshot.allData(for: .URL) {
            if let s = String(data: data, encoding: .utf8),
               let url = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)), url.isFileURL {
                add(url)
            }
        }
        return result
    }

    public static func captureFile(at url: URL) -> CapturedFile {
        let fm = FileManager.default
        let path = url.path
        var isDirectory: ObjCBool = false
        let exists = fm.fileExists(atPath: path, isDirectory: &isDirectory)
        let directory = exists && isDirectory.boolValue
        var size: Int64 = 0
        if exists, let attrs = try? fm.attributesOfItem(atPath: path),
           let number = attrs[.size] as? NSNumber {
            size = number.int64Value
        }
        let name = url.lastPathComponent.isEmpty ? (path as NSString).lastPathComponent : url.lastPathComponent
        return CapturedFile(
            path: path,
            name: name,
            isDirectory: directory,
            sizeBytes: size,
            exists: exists,
            typeDescription: fileTypeDescription(for: url, isDirectory: directory)
        )
    }

    public static func fileTypeDescription(for url: URL, isDirectory: Bool) -> String {
        if isDirectory { return L("文件夹", "Folder") }
        let ext = url.pathExtension
        if !ext.isEmpty, let type = UTType(filenameExtension: ext), let desc = type.localizedDescription {
            return desc
        }
        return ext.isEmpty ? L("文件", "File") : L("\(ext.uppercased()) 文件", "\(ext.uppercased()) file")
    }

    private static func makeFileClip(urls: [URL], sourceName: String, sourceBundleID: String?, now: Date) -> CapturedClip {
        let files = urls.map { captureFile(at: $0) }
        let plain = files.map(\.path).joined(separator: "\n")
        let totalSize = files.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let title: String
        if files.count == 1 {
            title = files[0].name
        } else {
            title = L("\(files[0].name) 等 \(files.count) 项", "\(files[0].name) and others (\(files.count) items)")
        }
        let hashPayload = files.map(\.path).joined(separator: "\u{0}")
        return CapturedClip(
            kind: .file,
            title: title,
            plainText: plain,
            previewText: plain,
            sourceName: sourceName,
            sourceBundleID: sourceBundleID,
            createdAt: now,
            contentHash: ContentHash.hash(kind: .file, payload: hashPayload),
            byteSize: Int(min(totalSize, Int64(Int.max))),
            url: nil,
            files: files,
            imageSize: nil,
            characterCount: plain.count,
            payloadData: nil,
            payloadType: nil,
            truncated: false
        )
    }

    // MARK: Image

    /// Pasteboard type of an image file that sits in an app's own storage or a temporary folder, where the
    /// person never put it. GIFs stay files so they keep their animation when pasted.
    static func privateImageType(of url: URL) -> NSPasteboard.PasteboardType? {
        let path = url.resolvingSymlinksInPath().path
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").resolvingSymlinksInPath().path
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        let folders = ["Containers", "Group Containers", "Caches"].map { "\(library)/\($0)/" } + [temporary + "/"]
        guard folders.contains(where: path.hasPrefix),
              let type = UTType(filenameExtension: url.pathExtension), type != .gif else { return nil }
        return imageTypePriority.first { $0.uti == type.identifier }?.type
    }

    /// Lossless copy with the same resolution, or nil when PNG cannot hold it (several pages).
    private static func pngData(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) == 1 else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImageFromSource(destination, source, 0, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    public static func imagePixelSize(_ data: Data) -> PixelSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else {
            return nil
        }
        return PixelSize(width: width, height: height)
    }

    private static func makeImageClip(data: Data, uti: String, size: PixelSize,
                                      sourceName: String, sourceBundleID: String?, now: Date) -> CapturedClip {
        let title = L("图片 \(size.width) × \(size.height)", "Image \(size.width) × \(size.height)")
        let preview = L("图片 \(size.width) × \(size.height) 像素", "Image \(size.width) × \(size.height) pixels")
        return CapturedClip(
            kind: .image,
            title: title,
            plainText: "",
            previewText: preview,
            sourceName: sourceName,
            sourceBundleID: sourceBundleID,
            createdAt: now,
            contentHash: ContentHash.hash(kind: .image, payload: data),
            byteSize: data.count,
            url: nil,
            files: [],
            imageSize: size,
            characterCount: 0,
            payloadData: data,
            payloadType: uti,
            truncated: false
        )
    }

    // MARK: Rich text

    static func decodeRTF(_ data: Data) -> NSAttributedString? {
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.rtf
        ]
        if let attr = try? NSAttributedString(data: data, options: options, documentAttributes: nil) {
            return attr
        }
        return nil
    }

    /// True when the RTF carries styling beyond default plain body text (font, size, colour, traits, decorations, paragraph style, attachment or link).
    public static func isStyled(_ attr: NSAttributedString) -> Bool {
        guard attr.length > 0 else { return false }
        let defaultFontNames: Set<String> = ["Helvetica", "HelveticaNeue", "Helvetica Neue", "Times-Roman", "TimesNewRomanPSMT"]
        var styled = false
        attr.enumerateAttributes(in: NSRange(location: 0, length: attr.length), options: []) { attrs, _, stop in
            if let font = attrs[.font] as? NSFont {
                if abs(font.pointSize - 12.0) > 0.01 { styled = true }
                let name = font.fontName
                if !defaultFontNames.contains(name), !name.hasPrefix(".SFNS"), !name.hasPrefix(".AppleSystem"), !name.hasPrefix(".SF") {
                    styled = true
                }
                let traits = font.fontDescriptor.symbolicTraits
                if traits.contains(.bold) || traits.contains(.italic) { styled = true }
            }
            if let color = attrs[.foregroundColor] as? NSColor, let rgb = color.usingColorSpace(.deviceRGB) {
                if rgb.redComponent > 0.05 || rgb.greenComponent > 0.05 || rgb.blueComponent > 0.05 { styled = true }
                if rgb.alphaComponent < 0.99 { styled = true }
            }
            if attrs[.backgroundColor] != nil { styled = true }
            if let underline = attrs[.underlineStyle] as? Int, underline != 0 { styled = true }
            if let strike = attrs[.strikethroughStyle] as? Int, strike != 0 { styled = true }
            if let paragraph = attrs[.paragraphStyle] as? NSParagraphStyle {
                let base = NSParagraphStyle.default
                if paragraph.alignment != base.alignment
                    || paragraph.firstLineHeadIndent != base.firstLineHeadIndent
                    || paragraph.headIndent != base.headIndent
                    || paragraph.paragraphSpacing != base.paragraphSpacing
                    || paragraph.lineSpacing != base.lineSpacing
                    || paragraph.tailIndent != base.tailIndent {
                    styled = true
                }
            }
            if attrs[.attachment] != nil { styled = true }
            if attrs[.link] != nil { styled = true }
            if styled { stop.pointee = true }
        }
        return styled
    }

    private static func makeRichTextClip(attr: NSAttributedString, rtfData: Data, hashPayload: Data? = nil,
                                         limits: CaptureLimits, logs: inout [String],
                                         sourceName: String, sourceBundleID: String?, now: Date) -> CapturedClip {
        var plain = attr.string
        var truncated = false
        let rawBytes = plain.utf8.count
        if rawBytes > limits.maxTextBytes {
            plain = utf8Prefix(plain, maxBytes: limits.maxTextBytes)
            truncated = true
            logs.append(L("富文本纯文本表示超过 5 MB 上限，已截断保存", "Rich text exceeded 5 MB and was truncated"))
        }
        let title = textTitle(plain, maxCharacters: limits.maxTitleCharacters, fallback: L("富文本", "Rich Text"))
        let preview = String(plain.prefix(limits.previewMaxCharacters))
        return CapturedClip(
            kind: .richText,
            title: title,
            plainText: plain,
            previewText: preview,
            sourceName: sourceName,
            sourceBundleID: sourceBundleID,
            createdAt: now,
            contentHash: ContentHash.hash(kind: .richText, payload: hashPayload ?? rtfData),
            byteSize: rtfData.count,
            url: nil,
            files: [],
            imageSize: nil,
            characterCount: plain.count,
            payloadData: rtfData,
            payloadType: "public.rtf",
            truncated: truncated
        )
    }

    // MARK: Link

    private static func makeLinkClip(urlString: String, sourceName: String, sourceBundleID: String?, now: Date) -> CapturedClip {
        let title = LinkParser.inferTitle(from: urlString)
        let plain = "\(title)\n\(urlString)"
        let display = LinkParser.displayURL(urlString)
        return CapturedClip(
            kind: .link,
            title: title,
            plainText: plain,
            previewText: display,
            sourceName: sourceName,
            sourceBundleID: sourceBundleID,
            createdAt: now,
            contentHash: ContentHash.hash(kind: .link, payload: plain),
            byteSize: plain.utf8.count,
            url: urlString,
            files: [],
            imageSize: nil,
            characterCount: plain.count,
            payloadData: nil,
            payloadType: nil,
            truncated: false
        )
    }

    // MARK: Text

    private static func makeTextClip(rawText: String, limits: CaptureLimits, logs: inout [String],
                                     sourceName: String, sourceBundleID: String?, now: Date) -> CapturedClip {
        var stored = rawText
        var truncated = false
        let rawBytes = rawText.utf8.count
        if rawBytes > limits.maxTextBytes {
            stored = utf8Prefix(rawText, maxBytes: limits.maxTextBytes)
            truncated = true
            logs.append(L("文本超过 5 MB 上限，已截断保存（原文 \(rawBytes) 字节）", "Text truncated at 5 MB (originally \(rawBytes) bytes)"))
        } else if rawBytes > limits.previewTruncationThresholdBytes {
            truncated = true
            logs.append(L("文本超过 1 MB，预览已截断保存（全文 \(rawBytes) 字节）", "Preview truncated at 1 MB (\(rawBytes) bytes total)"))
        }
        let title = textTitle(stored, maxCharacters: limits.maxTitleCharacters, fallback: L("文本", "Text"))
        let preview = String(stored.prefix(limits.previewMaxCharacters))
        return CapturedClip(
            kind: .text,
            title: title,
            plainText: stored,
            previewText: preview,
            sourceName: sourceName,
            sourceBundleID: sourceBundleID,
            createdAt: now,
            contentHash: ContentHash.hash(kind: .text, payload: rawText),
            byteSize: rawBytes,
            url: nil,
            files: [],
            imageSize: nil,
            characterCount: stored.count,
            payloadData: nil,
            payloadType: nil,
            truncated: truncated
        )
    }

    // MARK: Helpers

    static func textTitle(_ text: String, maxCharacters: Int, fallback: String) -> String {
        let firstLine = text.split(whereSeparator: { $0.isNewline }).first.map(String.init) ?? text
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        var base = trimmed.isEmpty ? text.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
        if base.isEmpty { base = fallback }
        return String(base.prefix(maxCharacters))
    }

    /// UTF-8 byte-bounded prefix that never splits a Unicode scalar.
    static func utf8Prefix(_ string: String, maxBytes: Int) -> String {
        let data = Data(string.utf8)
        guard data.count > maxBytes, maxBytes > 0 else { return string }
        let bytes = [UInt8](data.prefix(maxBytes + 4))
        var cut = maxBytes
        var probe = cut - 1
        var steps = 0
        while probe >= 0, steps < 4, (bytes[probe] & 0xC0) == 0x80 {
            probe -= 1
            steps += 1
        }
        guard probe >= 0 else { return "" }
        let lead = bytes[probe]
        let seqLen: Int
        if lead & 0x80 == 0 { seqLen = 1 }
        else if lead & 0xE0 == 0xC0 { seqLen = 2 }
        else if lead & 0xF0 == 0xE0 { seqLen = 3 }
        else if lead & 0xF8 == 0xF0 { seqLen = 4 }
        else { seqLen = 1 }
        if probe + seqLen <= cut {
            cut = probe + seqLen
        } else {
            cut = probe
        }
        return String(decoding: bytes[0..<cut], as: UTF8.self)
    }
}
