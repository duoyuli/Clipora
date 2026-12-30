//
//  AppPaths.swift
//  CliporaCore
//
//  Data directory resolution for Clipora. Never touches legacy Paste paths/domains.
//
//  Resolution precedence:
//    1. --data-dir <path> / --data-dir=<path> command-line argument
//    2. CLIPORA_DATA_DIR environment variable
//    3. ~/Library/Application Support/Clipora/
//

import Foundation

public struct AppPaths: Equatable, Sendable {
    public static let envDataDirKey = "CLIPORA_DATA_DIR"
    public static let dataDirArgument = "--data-dir"

    public let dataDir: URL

    public init(dataDir: URL) {
        self.dataDir = dataDir.standardizedFileURL
    }

    public static func defaultDataDir() -> URL {
        defaultDataDir(in: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true))
    }

    // Reuse an existing library in place. Never copy a live SQLite database or its WAL.
    static func defaultDataDir(in support: URL) -> URL {
        let current = support.appendingPathComponent(AppIdentity.dataDirectoryName, isDirectory: true)
        let previous = support.appendingPathComponent("PasteNative", isDirectory: true)
        if !FileManager.default.fileExists(atPath: current.path),
           FileManager.default.fileExists(atPath: AppPaths(dataDir: previous).databaseURL.path) {
            return previous
        }
        return current
    }

    /// SQLite database file: `<dataDir>/paste.sqlite` (plus its `-wal` / `-shm` companions).
    public var databaseURL: URL { dataDir.appendingPathComponent("paste.sqlite") }

    /// Attachment payload directory: `<dataDir>/attachments/`.
    public var attachmentsDirectory: URL { dataDir.appendingPathComponent("attachments", isDirectory: true) }

    /// Backups of corrupt / incompatible databases: `<dataDir>/backups/`.
    public var backupsDirectory: URL { dataDir.appendingPathComponent("backups", isDirectory: true) }

    /// In-app updates: a downloaded version, the one before (`previous/`) and `update.log`.
    public var updatesDirectory: URL { dataDir.appendingPathComponent("updates", isDirectory: true) }

    public func attachmentURL(named name: String) -> URL {
        attachmentsDirectory.appendingPathComponent(name)
    }

    /// Create the data directory and attachments directory if needed (idempotent).
    public func ensureDirectories() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: attachmentsDirectory, withIntermediateDirectories: true)
    }

    /// Resolve paths from launch arguments and environment (see file header for precedence).
    public static func resolve(arguments: [String] = CommandLine.arguments,
                               environment: [String: String] = ProcessInfo.processInfo.environment) -> AppPaths {
        if let url = parseDataDirArgument(arguments) {
            return AppPaths(dataDir: url)
        }
        if let raw = environment[envDataDirKey] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return AppPaths(dataDir: expandPath(trimmed))
            }
        }
        return AppPaths(dataDir: defaultDataDir())
    }

    /// Extract `--data-dir` from an argument list. Only tokens starting with `--data-dir`
    /// are inspected, so passing or omitting argv[0] yields the same result.
    public static func parseDataDirArgument(_ arguments: [String]) -> URL? {
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            if arg == dataDirArgument {
                if index + 1 < arguments.count {
                    let value = arguments[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty, !value.hasPrefix("--") {
                        return expandPath(value)
                    }
                }
            } else if arg.hasPrefix(dataDirArgument + "=") {
                let value = String(arg.dropFirst(dataDirArgument.count + 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty {
                    return expandPath(value)
                }
            }
            index += 1
        }
        return nil
    }

    static func expandPath(_ path: String) -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
    }
}
