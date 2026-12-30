//
//  InstalledAppsTests.swift
//  ServicesTests
//
//  Synthetic .app bundles live in a temp directory under CLIPORA_TEST_ROOT. One optional
//  read-only pass over the real system directories checks non-empty output; nothing is written.
//

import Foundation
import AppKit
import Testing
@testable import CliporaCore

@Suite("Installed apps scanner")
struct InstalledAppsTests {
    private func makeApp(in root: URL,
                         filename: String,
                         bundleID: String?,
                         displayName: String? = nil,
                         bundleName: String? = nil) {
        let appURL = root.appendingPathComponent(filename, isDirectory: true)
        let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
        try? FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var plist: [String: Any] = [:]
        if let bundleID { plist["CFBundleIdentifier"] = bundleID }
        if let displayName { plist["CFBundleDisplayName"] = displayName }
        if let bundleName { plist["CFBundleName"] = bundleName }
        let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try? data?.write(to: contents.appendingPathComponent("Info.plist"))
    }

    @Test("parses Info.plist names, filters self, dedupes bundle ids and sorts by localized name")
    func parseFilterDedupeSort() {
        let root = ServicesTestSupport.makeTempDirectory("apps-a")
        let secondRoot = ServicesTestSupport.makeTempDirectory("apps-b")
        defer {
            ServicesTestSupport.cleanup(root)
            ServicesTestSupport.cleanup(secondRoot)
        }

        makeApp(in: root, filename: "Alpha.app", bundleID: "com.example.alpha", bundleName: "Alpha")
        makeApp(in: root, filename: "ChineseBundle.app", bundleID: "com.example.zhongwen", displayName: "中文应用", bundleName: "ChineseApp")
        makeApp(in: root, filename: "Baidu.app", bundleID: "com.example.baidu", bundleName: "百度应用")
        // Own app must be filtered by bundle id even if its display name differs.
        makeApp(in: root, filename: "OwnCopy.app", bundleID: AppIdentity.bundleID, bundleName: "Clipora 副本")
        // Duplicate bundle id of Alpha (different path/name) must be skipped.
        makeApp(in: root, filename: "AlphaDuplicate.app", bundleID: "com.example.alpha", bundleName: "Alpha 2")
        // Missing bundle id → skipped.
        makeApp(in: root, filename: "NoID.app", bundleID: nil, bundleName: "NoID")
        // Broken bundle without Info.plist → skipped.
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("Broken.app/Contents", isDirectory: true), withIntermediateDirectories: true)
        // Plain file with .app extension → skipped.
        try? Data("not an app".utf8).write(to: root.appendingPathComponent("File.app"))

        // Second root: distinct bundle id kept, duplicate Alpha bundle id skipped, duplicate path avoided.
        makeApp(in: secondRoot, filename: "Gamma.app", bundleID: "com.example.gamma", bundleName: "Gamma")
        makeApp(in: secondRoot, filename: "AlphaCopy.app", bundleID: "com.example.alpha", bundleName: "Alpha Copy")

        let provider = SystemInstalledAppsProvider(rootDirectories: [
            root,
            secondRoot,
            root.appendingPathComponent("does-not-exist", isDirectory: true)
        ])
        let apps = provider.installedApplications()

        let ids = apps.map(\.bundleID)
        #expect(!ids.contains(AppIdentity.bundleID))
        #expect(!apps.contains { $0.name.contains("Clipora") })
        #expect(ids.contains("com.example.alpha"))
        #expect(ids.contains("com.example.zhongwen"))
        #expect(ids.contains("com.example.baidu"))
        #expect(ids.contains("com.example.gamma"))
        #expect(!ids.contains(""))
        #expect(Set(ids).count == ids.count) // deduped by bundle id
        #expect(apps.count == 4)

        let names = apps.map(\.name)
        #expect(names.contains("Alpha"))
        #expect(names.contains("中文应用"))
        #expect(names.contains("百度应用"))
        #expect(names.contains("Gamma"))
        #expect(!names.contains("Alpha 2"))
        #expect(!names.contains("Alpha Copy"))
        #expect(!names.contains("NoID"))

        // CFBundleDisplayName wins over CFBundleName; CFBundleName is the fallback.
        #expect(apps.first { $0.bundleID == "com.example.zhongwen" }?.name == "中文应用")
        #expect(apps.first { $0.bundleID == "com.example.baidu" }?.name == "百度应用")

        // Paths are standardized absolute paths inside the injected roots.
        for app in apps {
            #expect(app.path.hasPrefix(root.standardizedFileURL.path) || app.path.hasPrefix(secondRoot.standardizedFileURL.path))
            #expect(app.url.path == app.path)
            #expect(!app.name.isEmpty)
        }

        // Localized sort order: pairwise non-descending by localizedStandardCompare.
        for (lhs, rhs) in zip(apps, apps.dropFirst()) {
            #expect(lhs.name.localizedStandardCompare(rhs.name) != .orderedDescending)
        }
        // Deterministic: same input yields identical output.
        #expect(provider.installedApplications() == apps)
    }

    @Test("name falls back to the .app file name when Info.plist has no names")
    func fallbackToFileName() {
        let root = ServicesTestSupport.makeTempDirectory("apps-fallback")
        defer { ServicesTestSupport.cleanup(root) }
        makeApp(in: root, filename: "FallbackName.app", bundleID: "com.example.fallback", displayName: nil, bundleName: nil)
        let provider = SystemInstalledAppsProvider(rootDirectories: [root])
        let apps = provider.installedApplications()
        #expect(apps.count == 1)
        #expect(apps.first?.name == "FallbackName")
        #expect(apps.first?.bundleID == "com.example.fallback")
        #expect(apps.first?.excludedApp == ExcludedApp(name: "FallbackName", bundleID: "com.example.fallback"))
    }

    @Test("real system directories scan read-only returns sorted Chinese/system apps without self")
    func realSystemScan() {
        let provider = SystemInstalledAppsProvider()
        let apps = provider.installedApplications()
        #expect(!apps.isEmpty)
        #expect(!apps.contains { $0.bundleID == AppIdentity.bundleID })
        #expect(Set(apps.map(\.bundleID)).count == apps.count)
        #expect(apps.allSatisfy { !$0.name.isEmpty && $0.bundleID.contains(".") })
        for (lhs, rhs) in zip(apps, apps.dropFirst()) {
            #expect(lhs.name.localizedStandardCompare(rhs.name) != .orderedDescending)
        }
    }
}
