//
//  UpdaterTests.swift
//  ServicesTests
//
//  The updater from a check to the swap, against a stand-in for GitHub inside this process. What is
//  downloaded, unpacked and verified is real; the swap is only noted. No network, no real app.
//

import CryptoKit
import Foundation
import Security
import Testing
@testable import CliporaCore

/// Answers `https://github.test/...` by path; 404 for anything it does not hold.
private final class FakeGitHub: URLProtocol, @unchecked Sendable {
    static let api = URL(string: "https://github.test/repo")!
    private static let lock = NSLock()
    nonisolated(unsafe) private static var files: [String: Data] = [:]
    nonisolated(unsafe) private static var paths: [String] = []

    static func reset() {
        lock.withLock { files = [:]; paths = [] }
        URLProtocol.registerClass(FakeGitHub.self)
    }
    static func put(_ data: Data?, at path: String) { lock.withLock { files["/repo/" + path] = data } }
    static var asked: [String] { lock.withLock { paths } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == api.host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let body = Self.lock.withLock { Self.paths.append(url.lastPathComponent); return Self.files[url.path] }
        let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: nil,
                                       headerFields: ["Content-Length": "\(body?.count ?? 0)"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func run(_ command: String, _ arguments: [String], path: String? = nil) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: command)
    process.arguments = arguments
    process.standardError = FileHandle.nullDevice
    if let path { process.environment = ["PATH": path] }
    try process.run()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
}

/// A minimal bundle, signed ad hoc.
private func signedApp(in dir: URL, version: String) throws -> URL {
    let app = dir.appendingPathComponent("Clipora.app")
    let macOS = app.appendingPathComponent("Contents/MacOS")
    try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: macOS.appendingPathComponent("Clipora"))
    let info: NSDictionary = ["CFBundleIdentifier": "local.clipora.test", "CFBundleExecutable": "Clipora",
                              "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version]
    try info.write(to: app.appendingPathComponent("Contents/Info.plist"))
    try run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
    return app
}

@MainActor
private final class Rig {
    let dir = ServicesTestSupport.makeTempDirectory("updater")
    var updates: URL { dir.appendingPathComponent("updates") }
    private(set) var swapped: [(app: URL, arguments: [String])] = []
    var busy = false
    private(set) var updater: Updater!

    init(running version: String = "2026.12.31", automatic: Bool = false) throws {
        FakeGitHub.reset()
        let app = UpdatingApp(version: version, bundle: try signedApp(in: dir.appendingPathComponent("installed"), version: version),
                              releases: FakeGitHub.api)
        updater = Updater(app: app, directory: updates, arguments: ["--data-dir", "x"], automatic: automatic,
                          idlePoll: .milliseconds(20)) { [weak self] in self?.swapped.append(($0, $1)) }
        updater.isBusy = { [weak self] in self?.busy ?? true }
    }

    deinit { try? FileManager.default.removeItem(at: dir) }

    /// Publish `tag`. `packed` is the version inside the archive, `system` the oldest macOS it runs on.
    func publish(_ tag: String, packed: String? = nil, system: String = "14.0", manifest: Bool = true) throws {
        let at = dir.appendingPathComponent(UUID().uuidString)
        _ = try signedApp(in: at, version: packed ?? tag)
        let file = "Clipora-Update-macOS-\(tag).tar.gz", archive = at.appendingPathComponent("archive")
        try run("/usr/bin/tar", ["-czf", archive.path, "-C", at.path, "Clipora.app"])
        let data = try Data(contentsOf: archive)
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        FakeGitHub.put(data, at: "files/archive")
        FakeGitHub.put(try JSONSerialization.data(withJSONObject: [
            "version": tag, "minimumSystemVersion": system, "file": file, "size": data.count, "sha256": sha
        ]), at: "files/manifest")
        let assets = [(file, "archive")] + (manifest ? [(Updater.manifestName, "manifest")] : [])
        FakeGitHub.put(try JSONSerialization.data(withJSONObject: [
            "tag_name": "v" + tag, "html_url": "https://github.test/page",
            "assets": assets.map { ["name": $0.0, "browser_download_url": "https://github.test/repo/files/\($0.1)"] }
        ]), at: "releases/latest")
    }

    func until(_ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(done(), "still \(updater.state)")
    }

    var installFailed: Bool { if case .failed(.install, _) = updater.state { return true } else { return false } }
}

@MainActor
@Suite("Updater", .serialized)
struct UpdaterTests {
    @Test func versionsCompareNumberByNumber() {
        #expect(Updater.isNewer("2027.1.1", than: "2026.12.31"))
        #expect(Updater.isNewer("2026.12.31.10", than: "2026.12.31.9"))
        #expect(Updater.isNewer("2026.12.31.1", than: "2026.12.31"))
        #expect(!Updater.isNewer("2026.12.31", than: "2026.12.31.0"))
        #expect(!Updater.isNewer("1.3.0", than: "2026.12.31"))
    }

    @Test func downloadsAndRestartsOnlyWhenAsked() async throws {
        let rig = try Rig()
        try rig.publish("2027.1.1")
        await rig.updater.check()
        #expect(rig.updater.state == .available && rig.updater.status.action == .download)
        #expect(!FakeGitHub.asked.contains("archive"))
        await rig.updater.download()
        #expect(rig.updater.state == .ready && rig.updater.status.action == .restart)
        try await Task.sleep(for: .milliseconds(80))
        #expect(rig.swapped.isEmpty)
        await rig.updater.installNow()
        #expect(rig.swapped.first?.app == rig.updates.appendingPathComponent("2027.1.1/Clipora.app", isDirectory: true))
        #expect(rig.swapped.first?.arguments == ["--data-dir", "x", "--open-prefs"])
    }

    @Test func automaticUpdatesWaitUntilIdle() async throws {
        let rig = try Rig(automatic: true)
        rig.busy = true
        try rig.publish("2027.1.1")
        await rig.updater.check()
        #expect(rig.updater.state == .ready)
        try await Task.sleep(for: .milliseconds(80))
        #expect(rig.swapped.isEmpty)
        // Turned off, it stays downloaded; turned on again, it goes on waiting.
        rig.updater.automatic = false
        rig.busy = false
        try await Task.sleep(for: .milliseconds(80))
        #expect(rig.swapped.isEmpty && rig.updater.state == .ready)
        rig.updater.automatic = true
        try await rig.until { !rig.swapped.isEmpty }
        #expect(rig.swapped.first?.arguments == ["--data-dir", "x"], "settings stay closed")
    }

    @Test func onlyANewerUsableReleaseIsOffered() async throws {
        let rig = try Rig()
        for (tag, system, manifest) in [("2026.12.31", "14.0", true), ("2026.12.30", "14.0", true), ("2027.1.1", "99.0", true), ("2027.1.1", "14.0", false)] {
            try rig.publish(tag, system: system, manifest: manifest)
            await rig.updater.check()
            #expect(rig.updater.state == .upToDate, "\(tag) \(system) \(manifest)")
        }
        FakeGitHub.put(nil, at: "releases/latest")
        await rig.updater.check()
        #expect(rig.updater.status.action == .retry)
        try rig.publish("2027.1.1")
        await rig.updater.retry()
        #expect(rig.updater.state == .available)
        // The version names a folder.
        try rig.publish("2027.1.1/../../x")
        await rig.updater.check()
        if case .failed(.check, _) = rig.updater.state {} else { Issue.record("accepted: \(rig.updater.state)") }
    }

    @Test func refusesWhatIsNotTheRelease() async throws {
        let rig = try Rig()
        try rig.publish("2027.1.1")
        FakeGitHub.put(Data("something else".utf8), at: "files/archive")
        await rig.updater.check()
        await rig.updater.download()
        #expect(rig.installFailed, "wrong checksum")
        try rig.publish("2027.1.2", packed: "2026.1.1")
        await rig.updater.check()
        await rig.updater.download()
        #expect(rig.installFailed, "another version inside")
        // Changed on disk while it waited.
        try rig.publish("2027.1.3")
        await rig.updater.check()
        await rig.updater.download()
        #expect(rig.updater.state == .ready)
        try Data("x".utf8).write(to: rig.updates.appendingPathComponent("2027.1.3/Clipora.app/Contents/MacOS/Clipora"))
        await rig.updater.installNow()
        #expect(rig.installFailed && rig.swapped.isEmpty)
        await rig.updater.retry()
        #expect(rig.updater.state == .ready, "downloaded again")
    }

    @Test func refusesAnotherSigner() async throws {
        let dir = ServicesTestSupport.makeTempDirectory("signer")
        defer { ServicesTestSupport.cleanup(dir) }
        let app = try signedApp(in: dir, version: "2")
        #expect(Updater.stableRequirement(app) == nil, "ad hoc names no signer")
        func requirement(_ text: String) throws -> SecRequirement {
            var requirement: SecRequirement?
            #expect(SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess)
            return try #require(requirement)
        }
        try await Updater.verify(app, requirement: requirement("identifier \"local.clipora.test\""), version: "2")
        await #expect(throws: UpdateError.self) {
            try await Updater.verify(app, requirement: requirement("identifier \"local.clipora.test\" and certificate leaf = H\"8d33f46fc46cc39df847279a275a475666365a93\""), version: "2")
        }
    }

    @Test func localBuildsDoNotUpdate() async {
        FakeGitHub.reset()
        let updater = Updater(app: UpdatingApp(version: "1", bundle: URL(fileURLWithPath: "/x/Clipora.app"), releases: nil),
                              directory: URL(fileURLWithPath: "/x"))
        await updater.check()
        #expect(updater.state == .idle && updater.status.action == nil && FakeGitHub.asked.isEmpty)
    }

    @Test func clearingKeepsThePreviousVersion() throws {
        let dir = ServicesTestSupport.makeTempDirectory("clear")
        defer { ServicesTestSupport.cleanup(dir) }
        func fill() throws {
            for name in ["2026.12.30", "2026.12.31", "2027.1.1", "previous"] {
                try FileManager.default.createDirectory(at: dir.appendingPathComponent(name), withIntermediateDirectories: true)
            }
            for name in ["install.sh", "update.log"] { try Data().write(to: dir.appendingPathComponent(name)) }
        }
        func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() }
        try fill()
        Updater.clear(dir, installed: "2026.12.31")
        #expect(try names() == ["2027.1.1", "previous", "update.log"])
        try fill()
        Updater.clear(dir)
        #expect(try names() == ["previous", "update.log"])
    }

    /// The script with `mv` and `open` stood in. A failed move of the new bundle leaves part of it behind.
    @Test(arguments: [true, false]) func theOldAppComesBackWhenTheSwapFails(arrives: Bool) throws {
        let dir = ServicesTestSupport.makeTempDirectory("install")
        defer { ServicesTestSupport.cleanup(dir) }
        let bin = dir.appendingPathComponent("bin"), old = dir.appendingPathComponent("Apps/Clipora.app")
        let new = dir.appendingPathComponent("new/Clipora.app"), opened = dir.appendingPathComponent("opened")
        for url in [bin, old, new] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        try Data("old".utf8).write(to: old.appendingPathComponent("version"))
        try Data("new".utf8).write(to: new.appendingPathComponent("version"))
        let fail = arrives ? "" : "if [ \"$1\" = '\(new.path)' ]; then mkdir -p \"$2/partial\"; exit 1; fi\n"
        for (name, body) in [("mv", fail + "exec /bin/mv \"$@\""), ("open", "printf '%s\\n' \"$@\" > '\(opened.path)'")] {
            let file = bin.appendingPathComponent(name)
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let script = dir.appendingPathComponent("install.sh"), previous = dir.appendingPathComponent("previous/Clipora.app")
        try Updater.installScript.write(to: script, atomically: true, encoding: .utf8)
        // No process has this pid, so the script does not wait.
        try run("/bin/sh", [script.path, "99999999", old.path, new.path, previous.path, dir.appendingPathComponent("log").path,
                            "--data-dir", "a b"], path: bin.path + ":/bin:/usr/bin")
        #expect(try String(contentsOf: old.appendingPathComponent("version"), encoding: .utf8) == (arrives ? "new" : "old"))
        #expect(!FileManager.default.fileExists(atPath: old.appendingPathComponent("partial").path))
        #expect(FileManager.default.fileExists(atPath: previous.path) == arrives)
        #expect(try String(contentsOf: opened, encoding: .utf8) == "\(old.path)\n--args\n--data-dir\na b\n")
    }
}
