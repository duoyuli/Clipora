//
//  ServicesBootstrap.swift
//  Clipora
//
//  Single composition point for the system services graph (LiveSystemServicesFactory).
//  Keeping creation here makes it trivial to swap in test doubles if ever needed.
//

import Foundation
import CliporaCore

enum ServicesBootstrap {
    /// Test-only launch switch parsed here (never affects normal users):
    ///   `--test-pasteboard <name>` / `--test-pasteboard=<name>`
    ///   `CLIPORA_TEST_PASTEBOARD=<name>`
    /// When set, `LiveSystemServicesFactory` routes the clipboard monitor and pasteboard writer
    /// to `NSPasteboard(name:)` so an out-of-process verifier can drive the real app without
    /// touching `NSPasteboard.general`.
    static func testPasteboardName(arguments: [String] = CommandLine.arguments,
                                   environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            if arg == "--test-pasteboard" {
                if index + 1 < arguments.count {
                    let value = arguments[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty, !value.hasPrefix("--") { return value }
                }
            } else if arg.hasPrefix("--test-pasteboard=") {
                let value = String(arg.dropFirst("--test-pasteboard=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return value }
            }
            index += 1
        }
        if let raw = environment["CLIPORA_TEST_PASTEBOARD"] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    /// Create the real macOS system services. `legacyRunningProvider` is the read-only legacy Paste probe.
    static func makeServices() -> SystemServices {
        let testPasteboard = testPasteboardName()
        if let testPasteboard {
            NSLog("Clipora: TEST pasteboard mode active (%@). Isolated verification only; production uses NSPasteboard.general.",
                  testPasteboard)
        }
        let factory = LiveSystemServicesFactory(
            pasteboardName: testPasteboard,
            legacyRunningProvider: { LegacyPaste.isRunning() }
        )
        return factory.makeSystemServices()
    }
}
