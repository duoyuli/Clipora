//
//  TestSupport.swift
//  CliporaCoreTests
//
//  Isolation helpers: every test uses a unique temp directory under CLIPORA_TEST_ROOT
//  (set by scripts/test.sh) and named NSPasteboards only — never NSPasteboard.general and
//  never ~/Library/Application Support/Clipora.
//

import Foundation
import AppKit
import CoreGraphics
import Testing
@testable import CliporaCore

enum TestSupport {
    static let root: URL = {
        if let env = ProcessInfo.processInfo.environment["CLIPORA_TEST_ROOT"], !env.isEmpty {
            let url = URL(fileURLWithPath: env, isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        return FileManager.default.temporaryDirectory
    }()

    static func makeTempDirectory(_ label: String = "case") -> URL {
        let dir = root.appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func makeTempPaths(_ label: String = "store") -> (paths: AppPaths, dir: URL) {
        let dir = makeTempDirectory(label)
        return (AppPaths(dataDir: dir), dir)
    }

    static func cleanup(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir)
    }

    static func date(_ t: TimeInterval) -> Date {
        Date(timeIntervalSince1970: 1_800_000_000 + t)
    }

    static func source(_ name: String = "TextEdit", bundle: String? = "com.apple.TextEdit", own: Bool = false) -> CaptureSource {
        CaptureSource(appName: name, bundleID: bundle, isOwnApp: own)
    }

    static func snapshot(_ pairs: [(NSPasteboard.PasteboardType, Data)], changeCount: Int? = nil) -> ClipboardSnapshot {
        var types: [NSPasteboard.PasteboardType] = []
        var data: [NSPasteboard.PasteboardType: Data] = [:]
        for (type, bytes) in pairs {
            types.append(type)
            data[type] = bytes
        }
        return ClipboardSnapshot(types: types, data: data, changeCount: changeCount)
    }

    static func textSnapshot(_ text: String, extra: [(NSPasteboard.PasteboardType, Data)] = [], changeCount: Int? = nil) -> ClipboardSnapshot {
        var pairs: [(NSPasteboard.PasteboardType, Data)] = [(.string, Data(text.utf8))]
        pairs.append(contentsOf: extra)
        return snapshot(pairs, changeCount: changeCount)
    }

    /// Parse via ClipParser with a source context; also evaluates policy defaults through ClipboardCapture
    /// only when explicitly requested. Tests that need pure parsing call this.
    static func parse(_ snapshot: ClipboardSnapshot,
                      sourceName: String = "TextEdit",
                      bundle: String? = "com.apple.TextEdit",
                      now: Date = date(0),
                      limits: CaptureLimits = .default) -> CapturedClip? {
        ClipParser.parse(snapshot: snapshot, source: source(sourceName, bundle: bundle), now: now, limits: limits).map {
            // Pure parser does not receive limits in this overload for simplicity of clip fixtures.
            $0
        }
    }

    static func textCaptured(_ text: String,
                             sourceName: String = "TextEdit",
                             bundle: String? = "com.apple.TextEdit",
                             at time: Date = date(0),
                             limits: CaptureLimits = .default) -> CapturedClip {
        let outcome = ClipParser.parseDetailed(snapshot: textSnapshot(text), source: source(sourceName, bundle: bundle), now: time, limits: limits)
        return outcome.clip!
    }

    static func textCaptured(_ text: String, createdAt: Date) -> CapturedClip {
        textCaptured(text, at: createdAt)
    }

    // MARK: Synthetic payloads

    static func makePNGData(width: Int = 32, height: Int = 24, color: (CGFloat, CGFloat, CGFloat) = (1.0, 0.5, 0.2)) -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: color.0, green: color.1, blue: color.2, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = context.makeImage()!
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .png, properties: [:])!
    }

    static func makeTIFFData(width: Int = 20, height: Int = 10) -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = context.makeImage()!
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .tiff, properties: [:])!
    }

    /// Plain RTF with default Helvetica 12pt and black text — must classify as text, not rich text.
    static let plainRTF = "{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Helvetica;}}\\f0\\fs24 Hello plain world}"
    /// Styled RTF: larger red text — must classify as richText.
    static let styledRTF = "{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Helvetica;}}{\\colortbl;\\red220\\green20\\blue20;}\\f0\\fs36\\cf1 Styled Red Headline\\par Second line}"

    static func makeTempFile(in dir: URL, name: String, contents: String = "sample") -> URL {
        let url = dir.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(contents.utf8).write(to: url)
        return url
    }
}

/// Named NSPasteboard wrapper for tests. Never touches NSPasteboard.general.
final class NamedPasteboard {
    let pasteboard: NSPasteboard
    let name: NSPasteboard.Name

    init(_ label: String = "case") {
        let unique = "local.clipora.test.\(label).\(UUID().uuidString)"
        name = NSPasteboard.Name(unique)
        pasteboard = NSPasteboard(name: name)
        pasteboard.clearContents()
    }

    deinit {
        pasteboard.releaseGlobally()
    }
}
