//
//  TestSupport.swift
//  ServicesTests
//
//  Isolation helpers for the services tests:
//  - Temporary directories under CLIPORA_TEST_ROOT (set by scripts/test.sh).
//  - Uniquely named NSPasteboards under "local.clipora.test.*" only — never .general.
//  - Injectable fakes for permissions / events / login items so no real user state is touched.
//

import Foundation
import AppKit
import Testing
@testable import CliporaCore

enum ServicesTestSupport {
    static let root: URL = {
        if let env = ProcessInfo.processInfo.environment["CLIPORA_TEST_ROOT"], !env.isEmpty {
            let url = URL(fileURLWithPath: env, isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        return FileManager.default.temporaryDirectory
    }()

    static func makeTempDirectory(_ label: String = "case") -> URL {
        let dir = root.appendingPathComponent("services-\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func cleanup(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir)
    }

    static func textItem(_ text: String = "合成文本") -> ClipItem {
        ClipItem(
            kind: .text,
            title: String(text.prefix(40)),
            plainText: text,
            previewText: text,
            sourceName: "TextEdit",
            sourceBundleID: "com.apple.TextEdit",
            contentHash: "hash-\(text.hashValue)",
            byteSize: text.utf8.count,
            characterCount: text.count
        )
    }

    static let textEdit = ExternalAppInfo(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 4242, bundleURL: nil)
}

/// Uniquely named test pasteboard. Never wraps or touches NSPasteboard.general.
final class TestNamedPasteboard {
    let name: NSPasteboard.Name
    let pasteboard: NSPasteboard

    init(_ label: String = "case") {
        let unique = "local.clipora.test.\(label).\(UUID().uuidString)"
        name = NSPasteboard.Name(unique)
        pasteboard = NSPasteboard(name: name)
        pasteboard.clearContents()
    }

    /// Simulate an external app copying a plain string (no own-write marker).
    @discardableResult
    func writeExternalString(_ string: String) -> Int {
        let item = NSPasteboardItem()
        item.setData(Data(string.utf8), forType: .string)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        return pasteboard.changeCount
    }

    deinit {
        pasteboard.clearContents()
        pasteboard.releaseGlobally()
    }
}

/// Mutable clock for deterministic previousChangeAt assertions.
final class MutableClock {
    var now: Date
    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        self.now = start
    }
    func advance(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
    }
}

final class RecordingKeyEventPoster {
    private(set) var events: [CGEvent] = []
    private(set) var pids: [pid_t] = []

    func post(_ event: CGEvent, _ tap: pid_t) {
        events.append(event)
        pids.append(tap)
    }
}
