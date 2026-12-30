//
//  Updater.swift
//  CliporaCore
//
//  In-app updates from GitHub releases, the way Janus does them.
//
//  A release carries `Clipora-Update-manifest.json` and the archive it describes. A newer version is
//  downloaded, checked against its SHA-256, unpacked under `<dataDir>/updates/<version>/` and checked
//  as signed code from the same signer as the running app. It then waits (`State.ready`) until
//  Clipora is idle, or until the user restarts. A small script swaps the bundles after the app
//  quits, opens the new one, and puts the old one back if that fails.
//
//  URLSession sets no quarantine flag, so Gatekeeper does not stop the new version the way it stops
//  a DMG downloaded in a browser.
//

import AppKit
import CryptoKit
import Foundation
import Security

/// The app that updates itself.
public struct UpdatingApp {
    public let version: String
    public let bundle: URL
    /// GitHub's API of the repository with the releases; nil for a build that does not update itself.
    public let releases: URL?

    public init(version: String, bundle: URL, releases: URL?) {
        self.version = version
        self.bundle = bundle
        self.releases = releases
    }

    /// Only a published build has `CliporaUpdateURL` in its Info.plist (release-mac.sh). Local builds
    /// never replace themselves with the latest release.
    public static var running: UpdatingApp {
        let bundle = Bundle.main.bundleURL
        let source = Bundle.main.object(forInfoDictionaryKey: "CliporaUpdateURL") as? String
        return UpdatingApp(version: AppIdentity.version, bundle: bundle,
                           releases: bundle.pathExtension == "app" ? source.flatMap(URL.init(string:)) : nil)
    }
}

@MainActor
public final class Updater {
    public enum State: Equatable {
        case idle, checking, upToDate, available
        /// How much is here, from 0 to 1.
        case downloading(Double)
        case verifying
        /// Downloaded and checked: installed once Clipora is idle, or by hand.
        case ready
        case relaunching
        case failed(Step, String)
    }

    /// What can fail, and is tried again as such.
    public enum Step { case check, install }

    /// The one thing the user can do now.
    public enum Action { case check, download, restart, retry }

    public struct Release: Equatable, Sendable {
        public let version: String
        /// The release on GitHub: what changed, and the DMG to install by hand.
        public let page: URL?
        let archive: URL
        let sha256: String
        let size: Int
        let minimumSystemVersion: String
    }

    public private(set) var state: State = .idle { didSet { if state != oldValue { onChange?() } } }
    public private(set) var latest: Release?
    public private(set) var checkedAt: Date?
    public var onChange: (() -> Void)?
    /// Whether restarting now would get in the user's way. Busy until the app says otherwise.
    public var isBusy: () -> Bool = { true }
    /// Download a new version as soon as it is found and install it once Clipora is idle.
    public var automatic: Bool {
        didSet {
            guard automatic != oldValue else { return }
            waiting?.cancel()
            if automatic, state == .ready { installWhenIdle() }
            if automatic, state == .available { Task { await download() } }
        }
    }

    public var enabled: Bool { app.releases != nil }
    public var current: String { app.version }

    private let app: UpdatingApp
    private let directory: URL
    /// Arguments the new version is opened with, so an isolated data directory stays in use.
    private let arguments: [String]
    /// Stands in for the swap in tests.
    private let replace: ((URL, [String]) throws -> Void)?
    private let idlePoll: Duration
    private var staged: URL?
    private var timer: Task<Void, Never>?
    private var waiting: Task<Void, Never>?
    /// The check or download under way; there is one at a time.
    private var flow: Task<Void, Never>?

    /// GitHub allows 60 unauthenticated requests an hour from one address, shared with other apps.
    nonisolated static let checkEvery: Duration = .seconds(60 * 60)
    nonisolated static let manifestName = "Clipora-Update-manifest.json"

    public init(app: UpdatingApp = .running, directory: URL, arguments: [String] = [], automatic: Bool = true,
                idlePoll: Duration = .seconds(15), replace: ((URL, [String]) throws -> Void)? = nil) {
        self.app = app
        self.directory = directory
        self.arguments = arguments
        self.automatic = automatic
        self.idlePoll = idlePoll
        self.replace = replace
    }

    // MARK: Checking

    /// Clear what installing this version left behind, then check shortly after launch and every hour.
    public func start() {
        guard enabled, timer == nil else { return }
        let (directory, running) = (directory, current)
        Task.detached(priority: .utility) { Self.clear(directory, installed: running) }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: Self.checkEvery)
            }
        }
    }

    public func stop() {
        for task in [timer, waiting, flow] { task?.cancel() }
        timer = nil
    }

    /// Look for a newer release. With automatic updates on it is downloaded at once.
    public func check() async {
        switch state {
        case .verifying, .ready, .relaunching, .downloading: return
        default: await run { await $0.look() }
        }
    }

    public func download() async {
        guard state != .ready, state != .relaunching else { return }
        await run { await $0.bring() }
    }

    public func retry() async {
        guard case .failed(let step, _) = state else { return }
        if step == .check { await check() } else { await download() }
    }

    /// Do `step`, or wait for the one under way.
    private func run(_ step: @escaping @MainActor (Updater) async -> Void) async {
        guard enabled else { return }
        if let flow { return await flow.value }
        let task = Task { await step(self) }
        flow = task
        await task.value
        flow = nil
    }

    private func look() async {
        guard let api = app.releases else { return }
        state = .checking
        do {
            latest = try await Self.newerRelease(than: current, from: api)
            checkedAt = Date()
            state = latest == nil ? .upToDate : .available
            if latest != nil, automatic { await bring() }
        } catch {
            state = .failed(.check, error.localizedDescription)
        }
    }

    /// The latest release, if it is newer than `current` and runs on this macOS. GitHub's latest
    /// release is never a draft or a prerelease.
    nonisolated static func newerRelease(than current: String, from api: URL) async throws -> Release? {
        struct Page: Decodable {
            struct Asset: Decodable { let name: String; let browser_download_url: URL }
            let tag_name: String
            let html_url: URL?
            let assets: [Asset]
        }
        struct Manifest: Decodable {
            let version: String
            let minimumSystemVersion: String
            let file: String
            let size: Int
            let sha256: String
        }
        let page = try JSONDecoder().decode(Page.self, from: try await get(api.appending(path: "releases/latest")))
        let tag = page.tag_name.hasPrefix("v") ? String(page.tag_name.dropFirst()) : page.tag_name
        // Releases from before in-app updates have no manifest.
        guard isNewer(tag, than: current), let list = page.assets.first(where: { $0.name == manifestName }) else { return nil }
        let manifest = try JSONDecoder().decode(Manifest.self, from: try await get(list.browser_download_url))
        // The version also names a folder, so only digits and dots are taken.
        guard manifest.version == tag, tag.wholeMatch(of: #/[0-9]+(\.[0-9]+)*/#) != nil,
              manifest.sha256.wholeMatch(of: #/[0-9a-f]{64}/#) != nil,
              let archive = page.assets.first(where: { $0.name == manifest.file }) else {
            throw UpdateError(L("发布里的更新清单不完整", "The release's update manifest is incomplete"))
        }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        guard !isNewer(manifest.minimumSystemVersion, than: "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)") else { return nil }
        return Release(version: tag, page: page.html_url, archive: archive.browser_download_url, sha256: manifest.sha256,
                       size: manifest.size, minimumSystemVersion: manifest.minimumSystemVersion)
    }

    private nonisolated static func get(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 30))
        try requireOK(response)
        return data
    }

    private nonisolated static func requireOK(_ response: URLResponse) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw UpdateError(L("GitHub 返回 \(status)", "GitHub returned \(status)")) }
    }

    /// Compared number by number, missing ones as 0: 2026.12.31.2 is newer than 2026.12.31.
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let (a, b) = (a.split(separator: ".").map { Int($0) ?? 0 }, b.split(separator: ".").map { Int($0) ?? 0 })
        for i in 0..<max(a.count, b.count) {
            let (x, y) = (i < a.count ? a[i] : 0, i < b.count ? b[i] : 0)
            if x != y { return x > y }
        }
        return false
    }

    // MARK: Downloading

    private func bring() async {
        guard let release = latest else { return }
        let bundle = app.bundle
        do {
            if bundle.path.contains("/AppTranslocation/") {
                throw UpdateError(L("请先把 Clipora 移到「应用程序」文件夹再打开", "Move Clipora to Applications and open it from there"))
            }
            let parent = bundle.deletingLastPathComponent().path
            guard FileManager.default.isWritableFile(atPath: parent) else {
                throw UpdateError(L("没有写入 \(parent) 的权限，请从发布页下载安装", "No permission to write to \(parent). Install from the release page."))
            }
            Self.clear(directory)
            let stage = directory.appendingPathComponent(release.version, isDirectory: true)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
            let archive = try await fetch(release, into: stage)
            state = .verifying
            let new = try await Task.detached { try Self.unpack(archive, sha256: release.sha256, in: stage) }.value
            try await Self.verify(new, requirement: Self.stableRequirement(bundle), version: release.version)
            try Task.checkCancellation()
            staged = new
            state = .ready
            if automatic { installWhenIdle() }
        } catch {
            state = .failed(.install, error.localizedDescription)
        }
    }

    private func fetch(_ release: Release, into stage: URL) async throws -> URL {
        state = .downloading(0)
        let watch = DownloadWatch(size: release.size) { [weak self] fraction in
            Task { @MainActor in
                if let self, case .downloading(let before) = self.state, fraction > before { self.state = .downloading(fraction) }
            }
        }
        let request = URLRequest(url: release.archive, timeoutInterval: 120)
        let (temporary, response) = try await URLSession.shared.download(for: request, delegate: watch)
        try Self.requireOK(response)
        let archive = stage.appendingPathComponent("update.tar.gz")
        try FileManager.default.moveItem(at: temporary, to: archive)
        return archive
    }

    nonisolated static func unpack(_ archive: URL, sha256: String, in stage: URL) throws -> URL {
        let digest = SHA256.hash(data: try Data(contentsOf: archive, options: .mappedIfSafe))
        guard digest.map({ String(format: "%02x", $0) }).joined() == sha256 else {
            throw UpdateError(L("下载的文件不完整，或与发布的不一致", "The download is incomplete or does not match the release"))
        }
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xzf", archive.path, "-C", stage.path]
        tar.standardError = FileHandle.nullDevice
        try tar.run()
        tar.waitUntilExit()
        guard tar.terminationStatus == 0 else { throw UpdateError(L("更新包解压失败", "Could not unpack the update")) }
        try? FileManager.default.removeItem(at: archive)
        return stage.appendingPathComponent("Clipora.app", isDirectory: true)
    }

    /// Valid signed code of the expected version that meets `requirement`.
    nonisolated static func verify(_ app: URL, requirement: SecRequirement?, version: String) async throws {
        try await Task.detached {
            var code: SecStaticCode?
            guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
                throw UpdateError(L("读不到新版本的签名", "Could not read the new version's signature"))
            }
            let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
            switch SecStaticCodeCheckValidity(code, flags, requirement) {
            case errSecSuccess: break
            case errSecCSReqFailed: throw UpdateError(L("新版本的签名者与当前的 Clipora 不同，已拒绝安装", "The new version has a different signer and was refused"))
            case let status: throw UpdateError(L("新版本的签名无效（\(status)）", "The new version's signature is invalid (\(status))"))
            }
            let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
            guard info?["CFBundleShortVersionString"] as? String == version else {
                throw UpdateError(L("新版本的版本号与发布不符", "The new version's number does not match the release"))
            }
        }.value
    }

    /// The running app's designated requirement: its identifier and certificate. An ad-hoc signature
    /// only names its own hash, which no update can meet, so there is nothing to require.
    nonisolated static func stableRequirement(_ app: URL) -> SecRequirement? {
        var code: SecStaticCode?, requirement: SecRequirement?, text: CFString?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text = text as String? else { return nil }
        return text.contains("cdhash") ? nil : requirement
    }

    /// Remove earlier downloads. `previous`, the version before, stays for going back by hand. After
    /// launch (`installed`) a version newer than the running one stays too.
    nonisolated static func clear(_ directory: URL, installed: String? = nil) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where name != "previous" && name != "update.log" {
            if let installed, isNewer(name, than: installed) { continue }
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    // MARK: Installing

    /// The user asked to restart now. Settings open again afterwards, to show the new version.
    public func installNow() async {
        guard state == .ready else { return }
        waiting?.cancel()
        await install(arguments: arguments + ["--open-prefs"])
    }

    private func installWhenIdle() {
        waiting?.cancel()
        waiting = Task { [weak self, idlePoll] in
            while !Task.isCancelled {
                guard let self, self.state == .ready else { return }
                if !self.isBusy() { return await self.install(arguments: self.arguments) }
                try? await Task.sleep(for: idlePoll)
            }
        }
    }

    private func install(arguments: [String]) async {
        guard let staged, let release = latest else { return }
        state = .relaunching
        do {
            // It may have waited for hours: check that it is still there and unchanged.
            try await Self.verify(staged, requirement: Self.stableRequirement(app.bundle), version: release.version)
            try (replace ?? relaunch)(staged, arguments)
        } catch {
            self.staged = nil
            state = .failed(.install, error.localizedDescription)
        }
    }

    private func relaunch(into new: URL, arguments: [String]) throws {
        let script = directory.appendingPathComponent("install.sh")
        try Self.installScript.write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path, String(getpid()), app.bundle.path, new.path,
                             directory.appendingPathComponent("previous/Clipora.app").path,
                             directory.appendingPathComponent("update.log").path] + arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        NSApp.terminate(nil)
    }

    nonisolated static let installScript = """
    #!/bin/sh
    # Clipora in-app update: wait for the app to quit, swap the bundles, open the new one.
    pid="$1"; cur="$2"; new="$3"; prev="$4"; log="$5"
    shift 5
    exec >>"$log" 2>&1
    echo "$(date '+%F %T') update: $new -> $cur"
    i=0
    while kill -0 "$pid" 2>/dev/null; do
      sleep 0.2; i=$((i + 1))
      [ "$i" -gt 150 ] && { echo "Clipora did not quit; update not installed"; exit 1; }
    done
    rm -rf "$prev"; mkdir -p "$(dirname "$prev")"
    if mv "$cur" "$prev"; then
      if mv "$new" "$cur"; then
        echo "installed"
      else
        # A move across volumes copies. A failed one can leave part of the new bundle behind.
        echo "could not move the new version in; restoring"
        rm -rf "$cur"
        if mv "$prev" "$cur"; then echo "restored"; else echo "could not restore; the previous version is at $prev"; fi
      fi
    else
      echo "could not move $cur aside"
    fi
    [ -d "$cur" ] || cur="$prev"
    [ $# -gt 0 ] && set -- --args "$@"
    open "$cur" "$@" || { sleep 1; open "$cur" "$@"; }
    """

    // MARK: Wording

    /// What Settings says about the update, and what its button does.
    public var status: (text: String, action: Action?) {
        guard enabled else { return (L("自行构建的版本不会自动更新", "Local builds do not update themselves"), nil) }
        let new = latest?.version ?? ""
        switch state {
        case .idle: return (L("尚未检查更新", "Not checked yet"), .check)
        case .checking: return (L("正在检查更新…", "Checking for updates…"), nil)
        case .upToDate:
            let time = checkedAt.map { $0.formatted(date: .omitted, time: .shortened) } ?? ""
            return (L("已是最新版本，\(time) 检查过", "Up to date. Checked at \(time)."), .check)
        case .available: return (L("有新版本 \(new)", "Version \(new) is available"), .download)
        case .downloading(let fraction): return (L("正在下载 \(new)，\(Int(fraction * 100))%", "Downloading \(new), \(Int(fraction * 100))%"), nil)
        case .verifying: return (L("正在校验 \(new)…", "Verifying \(new)…"), nil)
        case .ready:
            return (automatic ? L("\(new) 已下载，空闲时自动安装", "\(new) is ready and installs when Clipora is idle")
                              : L("\(new) 已下载，重启后生效", "\(new) is ready. Restart to install."), .restart)
        case .relaunching: return (L("正在重新启动…", "Restarting…"), nil)
        case .failed(.check, let reason): return (L("检查更新失败：\(reason)", "Could not check for updates: \(reason)"), .retry)
        case .failed(.install, let reason): return (L("更新到 \(new) 失败：\(reason)", "Could not update to \(new): \(reason)"), .retry)
        }
    }

    public func perform(_ action: Action) async {
        switch action {
        case .check: await check()
        case .download: await download()
        case .restart: await installNow()
        case .retry: await retry()
        }
    }
}

struct UpdateError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Reports a download in whole percents. `URLSession.download(for:delegate:)` never calls the
/// delegate's `didWriteData`, so the task's own count is followed.
private final class DownloadWatch: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let size: Int
    private let report: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?

    init(size: Int, report: @escaping @Sendable (Double) -> Void) {
        self.size = max(size, 1)
        self.report = report
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        var percent = 0
        observation = task.observe(\.countOfBytesReceived) { [size, report] task, _ in
            let now = min(100, Int(task.countOfBytesReceived) * 100 / size)
            if now > percent { percent = now; report(Double(now) / 100) }
        }
    }
}
