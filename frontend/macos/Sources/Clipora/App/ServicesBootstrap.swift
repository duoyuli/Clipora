//
//  ServicesBootstrap.swift
//  Clipora
//
//  Creates the system services, on a separate pasteboard when a test asks for one.
//

import AppKit
import CliporaCore

enum ServicesBootstrap {
    /// Test-only launch switch parsed here (never affects normal users):
    ///   `--test-pasteboard <name>` / `--test-pasteboard=<name>`
    ///   `CLIPORA_TEST_PASTEBOARD=<name>`
    /// When set, the app watches and writes that pasteboard instead of the user's clipboard.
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

    static func makeServices() -> SystemServices {
        guard let name = testPasteboardName() else { return LiveSystemServices() }
        NSLog("Clipora: using test pasteboard %@ instead of the clipboard", name)
        return LiveSystemServices(pasteboard: NSPasteboard(name: NSPasteboard.Name(name)))
    }
}
