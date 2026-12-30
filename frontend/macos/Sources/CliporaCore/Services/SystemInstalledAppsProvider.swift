//
//  SystemInstalledAppsProvider.swift
//  CliporaCore
//
//  scans installed .app bundles for the exclude-app picker (E-17). Reads only each bundle's
//  Contents/Info.plist (CFBundleDisplayName / CFBundleName / CFBundleIdentifier), filters out
//  Clipora itself (io.github.duoyuli.clipora), de-duplicates by path and bundle id and sorts by
//  localized name. `rootDirectories` is injectable so tests use synthetic temp-directory bundles.
//

import Foundation
import AppKit

public final class SystemInstalledAppsProvider: InstalledAppsProviding {
    public static var defaultRootDirectories: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true)
        ]
    }

    public let rootDirectories: [URL]
    private let ownBundleID: String

    public init() {
        self.rootDirectories = Self.defaultRootDirectories
        self.ownBundleID = AppIdentity.bundleID
    }

    /// Injectable initializer for tests (synthetic temp directories with Fake.app bundles).
    public init(rootDirectories: [URL], ownBundleID: String = AppIdentity.bundleID) {
        self.rootDirectories = rootDirectories
        self.ownBundleID = ownBundleID
    }

    public func installedApplications() -> [InstalledAppInfo] {
        let fm = FileManager.default
        var results: [InstalledAppInfo] = []
        var seenBundleIDs = Set<String>()
        var seenPaths = Set<String>()

        for root in rootDirectories {
            let standardizedRoot = root.standardizedFileURL.path
            guard let entries = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for entry in entries {
                guard entry.pathExtension.lowercased() == "app" else { continue }
                let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                guard isDir else { continue }
                let path = entry.standardizedFileURL.path
                guard path.hasPrefix(standardizedRoot) else { continue }
                guard seenPaths.insert(path).inserted else { continue }
                guard let info = Self.readAppInfo(at: entry) else { continue }
                let loweredBundle = info.bundleID.lowercased()
                guard loweredBundle != ownBundleID.lowercased() else { continue }
                guard seenBundleIDs.insert(loweredBundle).inserted else { continue }
                results.append(InstalledAppInfo(name: info.name, bundleID: info.bundleID, path: path))
            }
        }

        results.sort { lhs, rhs in
            let order = lhs.name.localizedStandardCompare(rhs.name)
            if order == .orderedSame {
                return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
            }
            return order == .orderedAscending
        }
        return results
    }

    // MARK: - Info.plist parsing

    struct AppInfo {
        let name: String
        let bundleID: String
    }

    static func readAppInfo(at appURL: URL) -> AppInfo? {
        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        let rawDisplay = (plist["CFBundleDisplayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawName = (plist["CFBundleName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawID = (plist["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let rawID, !rawID.isEmpty else { return nil }

        // Prefer the localized names from the bundle when available (e.g. Chinese system apps).
        var localizedDisplay: String?
        var localizedName: String?
        if let bundle = Bundle(url: appURL) {
            let localized = bundle.localizedInfoDictionary
            localizedDisplay = (localized?["CFBundleDisplayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            localizedName = (localized?["CFBundleName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let fallback = appURL.deletingPathExtension().lastPathComponent
        let name = [localizedDisplay, rawDisplay, localizedName, rawName]
            .compactMap { $0 }
            .first { !$0.isEmpty } ?? fallback
        return AppInfo(name: name, bundleID: rawID)
    }
}
