//
//  Tests/UIHarness/main.swift — offscreen UI acceptance harness for Clipora (T7).
//
//  Compiled against a COPY of Sources/Clipora (product code untouched) plus the real
//  CliporaCore. The copy's main.swift is replaced by this file; a minimal sed patch relaxes two
//  `private` declarations so the harness can drive keyboard handling and simulate the legacy
//  hotkey conflict branch deterministically (see scripts/ui-check.sh).
//
//  Data: 100% synthetic seed written through SQLiteStore (text / link / PNG / styled RTF /
//  multi-file, one custom pinboard "灵感" with three pinned cards). All data lives in the
//  isolated temp data dir supplied by scripts/ui-check.sh. The harness never writes or clears
//  NSPasteboard.general: paste checks run with CLIPORA_TEST_PASTEBOARD=<unique name>, so
//  LiveSystemServicesFactory routes the writer to that named pasteboard.
//
//  Modes (env HARNESS_MODE): "seeded" (default) or "empty" (fresh data dir -> empty state).
//  Evidence PNGs are written to $CLIPORA_EVIDENCE_DIR (.build/evidence/native/ by default).
//  Any failed assertion exits non-zero immediately.
//

import AppKit
import Carbon
import CliporaCore
import SQLite3
import Darwin
private var vmModel = [CChar](repeating: 0, count: 128)
private var vmModelSize = vmModel.count
guard sysctlbyname("hw.model", &vmModel, &vmModelSize, nil, 0) == 0,
      String(cString: vmModel).hasPrefix("VirtualMac"), NSUserName() == "admin",
      FileManager.default.fileExists(atPath: "/private/tmp/clipora-macvm-session")
else { fputs("Requires temporary macvm guest\n", stderr); exit(78) }


// MARK: - Assertions / evidence

var passCount = 0
var snapshotsWritten: [String] = []

func check(_ condition: Bool, _ message: String) {
    if condition {
        passCount += 1
        print("ok   \(message)")
    } else {
        print("FAIL \(message)")
        fflush(stdout)
        exit(1)
    }
}

func checkEq<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
    if actual == expected {
        passCount += 1
        print("ok   \(message)")
    } else {
        print("FAIL \(message) — got \(actual), expected \(expected)")
        fflush(stdout)
        exit(1)
    }
}

let env = ProcessInfo.processInfo.environment
let mode = env["HARNESS_MODE"] ?? "seeded"
let evidenceRoot: URL = {
    let path = env["CLIPORA_EVIDENCE_DIR"] ?? (FileManager.default.currentDirectoryPath + "/.build/evidence/native")
    let url = URL(fileURLWithPath: path, isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}()
let testPasteboardName = env["CLIPORA_TEST_PASTEBOARD"]

func snapshot(_ view: NSView, _ name: String) {
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    let bounds = view.bounds
    let width = max(1, Int(ceil(bounds.width)))
    let height = max(1, Int(ceil(bounds.height)))
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: width,
        pixelsHigh: height,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        check(false, "snapshot \(name): cannot allocate bitmap")
        return
    }
    rep.size = NSSize(width: width, height: height)
    view.cacheDisplay(in: bounds, to: rep)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        check(false, "snapshot \(name): PNG encode failed")
        return
    }
    let url = evidenceRoot.appendingPathComponent(name + ".png")
    do {
        try data.write(to: url)
    } catch {
        check(false, "snapshot \(name): write failed \(error)")
        return
    }
    snapshotsWritten.append(name + ".png")
    print("snapshot \(name).png: \(width)x\(height) (\(data.count) bytes)")
}

func spin(_ seconds: TimeInterval) {
    let until = Date().addingTimeInterval(seconds)
    if mode == "delivery" || mode == "focus" || mode == "windows" || mode == "permission" {
        while Date() < until, let event = NSApp.nextEvent(matching: .any, until: until, inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
            NSApp.updateWindows()
        }
    } else {
        RunLoop.main.run(until: until)
    }
}

@discardableResult
func waitUntil(_ timeout: TimeInterval = 1.5, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        spin(0.03)
    }
    return condition()
}

// MARK: - View tree helpers

func allStrings(in view: NSView) -> [String] {
    var result: [String] = []
    if let field = view as? NSTextField {
        if !field.stringValue.isEmpty { result.append(field.stringValue) }
    }
    if let button = view as? NSButton {
        if !button.title.isEmpty { result.append(button.title) }
        let attributed = button.attributedTitle.string
        if !attributed.isEmpty, attributed != button.title { result.append(attributed) }
    }
    for sub in view.subviews { result.append(contentsOf: allStrings(in: sub)) }
    return result
}

func findButton(_ root: NSView, _ title: String) -> PillButton? {
    if let button = root as? PillButton, button.title == title { return button }
    for sub in root.subviews {
        if let found = findButton(sub, title) { return found }
    }
    return nil
}

func findCheckbox(_ root: NSView, _ title: String) -> NSSwitch? {
    if let control = root as? NSSwitch, control.accessibilityLabel() == title { return control }
    for sub in root.subviews {
        if let found = findCheckbox(sub, title) { return found }
    }
    return nil
}

func findEditableField(_ root: NSView) -> NSTextField? {
    if let field = root as? NSTextField, field.isEditable { return field }
    for sub in root.subviews {
        if let found = findEditableField(sub) { return found }
    }
    return nil
}

func subviewsNamed(_ root: NSView, containing fragment: String) -> [NSView] {
    var result: [NSView] = []
    for sub in root.subviews {
        if String(describing: type(of: sub)).contains(fragment) { result.append(sub) }
        result.append(contentsOf: subviewsNamed(sub, containing: fragment))
    }
    return result
}

func invokeMenuAction(_ item: NSMenuItem?) -> Bool {
    guard let item, let action = item.action, let target = item.target as? NSObject else { return false }
    target.perform(action, with: item)
    return true
}

func hasForbiddenStrings(_ strings: [String]) -> String? {
    let forbidden = ["立即同步", "iCloud 同步", "重置演示数据", "恢复演示数据", "保存全部", "无限（保存全部）", "无限", "达到 500 条", "1–10000", "历史记录容量", "容量", "条数"]
    let joined = strings.joined(separator: "\n")
    for word in forbidden where joined.contains(word) { return word }
    return nil
}

func fireControlAction(_ control: NSControl) {
    guard let action = control.action else { return }
    if let target = control.target as? NSObject {
        _ = target.perform(action, with: control)
    } else {
        NSApp.sendAction(action, to: control.target, from: control)
    }
}

func selectSegment(_ picker: SegmentedPicker, index: Int) {
    picker.selectItem(at: index)
    fireControlAction(picker)
}

func findSlider(_ root: NSView) -> NSSlider? {
    if let slider = root as? NSSlider { return slider }
    for sub in root.subviews {
        if let found = findSlider(sub) { return found }
    }
    return nil
}

// MARK: - Raw SQLite fixtures (synthetic temp data dir only)

func openRawDB(_ paths: AppPaths) -> OpaquePointer? {
    var db: OpaquePointer?
    guard sqlite3_open(paths.databaseURL.path, &db) == SQLITE_OK else { return nil }
    sqlite3_busy_timeout(db, 5000)
    return db
}

func rawPrefsJSON(_ paths: AppPaths) -> String? {
    guard let db = openRawDB(paths) else { return nil }
    defer { sqlite3_close(db) }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, "SELECT value FROM prefs WHERE key='preferences'", -1, &stmt, nil) == SQLITE_OK else { return nil }
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) else { return nil }
    return String(cString: c)
}

func writeRawPrefsJSON(_ paths: AppPaths, _ json: String) {
    guard let db = openRawDB(paths) else { return }
    defer { sqlite3_close(db) }
    var stmt: OpaquePointer?
    let sql = "INSERT INTO prefs(key, value) VALUES('preferences', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value"
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
    defer { sqlite3_finalize(stmt) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    sqlite3_bind_text(stmt, 1, json, -1, transient)
    sqlite3_step(stmt)
}

func setItemCreatedAt(_ paths: AppPaths, id: String, epoch: TimeInterval) {
    guard let db = openRawDB(paths) else { return }
    defer { sqlite3_close(db) }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, "UPDATE items SET created_at = ? WHERE id = ?", -1, &stmt, nil) == SQLITE_OK else { return }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_double(stmt, 1, epoch)
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    sqlite3_bind_text(stmt, 2, id, -1, transient)
    sqlite3_step(stmt)
}

/// Fold WAL frames into the main database (fixtures only) so the preview plan reflects steady-state usage.
func checkpointRaw(_ paths: AppPaths) {
    guard let db = openRawDB(paths) else { return }
    defer { sqlite3_close(db) }
    sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil)
}

// MARK: - Synthetic retention fixtures

func retentionTextClip(_ text: String, createdAt: Date = Date()) -> CapturedClip {
    CapturedClip(kind: .text, title: String(text.prefix(16)), plainText: text, previewText: text,
                 sourceName: "备忘录", sourceBundleID: "com.apple.Notes", createdAt: createdAt,
                 contentHash: ContentHash.hash(kind: .text, payload: text), byteSize: text.utf8.count,
                 characterCount: text.count)
}

func retentionImageClip(_ label: String, payloadBytes: Int, index: Int, createdAt: Date = Date()) -> CapturedClip {
    var data = Data(repeating: UInt8((index * 37 + 11) % 251), count: payloadBytes)
    let marker = Data(label.utf8)
    if payloadBytes >= marker.count { data.replaceSubrange(0..<marker.count, with: marker) }
    return CapturedClip(kind: .image, title: label, plainText: "", previewText: "",
                        sourceName: "预览", sourceBundleID: "com.apple.Preview", createdAt: createdAt,
                        contentHash: ContentHash.hash(kind: .image, payload: data), byteSize: data.count,
                        imageSize: PixelSize(width: 100, height: 100), characterCount: 0,
                        payloadData: data, payloadType: "public.png")
}

func wipeAllItems(_ app: CliporaAppController) throws {
    for item in try app.store.allItems() {
        if let snapshot = try app.store.deleteItem(id: item.id) {
            try app.store.finalizeDelete(snapshot)
        }
    }
}

func attachmentPath(_ app: CliporaAppController, for item: ClipItem) -> String? {
    guard let name = item.attachmentFile, !name.isEmpty else { return nil }
    return app.store.paths.attachmentsDirectory.appendingPathComponent(name).path
}

func attachmentFiles(_ app: CliporaAppController) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: app.store.paths.attachmentsDirectory.path)) ?? []).sorted()
}

// MARK: - Synthetic samples (100% generated, never real user data)

func makeSyntheticPNG(width: Int, height: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    )!
    rep.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGradient(colors: [
        NSColor(calibratedRed: 0.68, green: 0.36, blue: 0.95, alpha: 1),
        NSColor(calibratedRed: 0.25, green: 0.55, blue: 0.98, alpha: 1)
    ])?.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: 35)
    NSColor.white.withAlphaComponent(0.92).setFill()
    NSBezierPath(ovalIn: NSRect(x: CGFloat(width) * 0.5, y: CGFloat(height) * 0.34, width: CGFloat(height) * 0.32, height: CGFloat(height) * 0.32)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

func makeSyntheticRTF() -> (rtf: Data, plain: String) {
    let plain = "合成富文本 红色标题\n第二行蓝色小字"
    let attr = NSMutableAttributedString(string: plain)
    let full = NSRange(location: 0, length: attr.length)
    attr.addAttribute(.font, value: NSFont.systemFont(ofSize: 18, weight: .semibold), range: full)
    attr.addAttribute(.foregroundColor, value: NSColor(calibratedRed: 0.86, green: 0.16, blue: 0.14, alpha: 1), range: full)
    let second = (plain as NSString).range(of: "第二行蓝色小字")
    if second.location != NSNotFound {
        attr.addAttribute(.font, value: NSFont.systemFont(ofSize: 14, weight: .regular), range: second)
        attr.addAttribute(.foregroundColor, value: NSColor(calibratedRed: 0.10, green: 0.42, blue: 0.85, alpha: 1), range: second)
    }
    let data = try! attr.data(from: full, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    return (data, plain)
}

// MARK: - Seed

func seedDatabase(paths: AppPaths, sampleDir: URL) throws {
    try paths.ensureDirectories()
    let store = try SQLiteStore(paths: paths)
    let fm = FileManager.default
    try fm.createDirectory(at: sampleDir, withIntermediateDirectories: true)
    let fileA = sampleDir.appendingPathComponent("合成文件A.txt")
    let fileB = sampleDir.appendingPathComponent("合成文件B.pdf")
    try Data("synthetic file A\n".utf8).write(to: fileA)
    try Data("synthetic file B\n".utf8).write(to: fileB)

    let now = Date()
    let textPlain = "Hello 中文 测试\n第二行代码 let x = 1"
    let linkURL = "https://example.com/docs/clipora?from=e2e"
    let rtfSample = makeSyntheticRTF()
    let png = makeSyntheticPNG(width: 320, height: 200)

    let textClip = CapturedClip(
        kind: .text, title: "Hello 中文 测试", plainText: textPlain, previewText: textPlain,
        sourceName: "备忘录", sourceBundleID: "com.apple.Notes", createdAt: now.addingTimeInterval(-300),
        contentHash: ContentHash.hash(kind: .text, payload: textPlain), byteSize: textPlain.utf8.count,
        characterCount: textPlain.count
    )
    let linkClip = CapturedClip(
        kind: .link, title: "Example Domain", plainText: linkURL, previewText: linkURL,
        sourceName: "Safari", sourceBundleID: "com.apple.Safari", createdAt: now.addingTimeInterval(-240),
        contentHash: ContentHash.hash(kind: .link, payload: linkURL), byteSize: linkURL.utf8.count,
        url: linkURL, characterCount: linkURL.count
    )
    let imageClip = CapturedClip(
        kind: .image, title: "合成图片 320×200", plainText: "", previewText: "",
        sourceName: "预览", sourceBundleID: "com.apple.Preview", createdAt: now.addingTimeInterval(-180),
        contentHash: ContentHash.hash(kind: .image, payload: png), byteSize: png.count,
        imageSize: PixelSize(width: 320, height: 200), characterCount: 0,
        payloadData: png, payloadType: "public.png"
    )
    let rtfClip = CapturedClip(
        kind: .richText, title: "合成富文本 红色标题", plainText: rtfSample.plain, previewText: rtfSample.plain,
        sourceName: "备忘录", sourceBundleID: "com.apple.Notes", createdAt: now.addingTimeInterval(-120),
        contentHash: ContentHash.hash(kind: .richText, payload: rtfSample.rtf), byteSize: rtfSample.rtf.count,
        characterCount: rtfSample.plain.count, payloadData: rtfSample.rtf, payloadType: "public.rtf"
    )
    let filePathsText = [fileA.path, fileB.path].joined(separator: "\n")
    let files = [
        CapturedFile(path: fileA.path, name: "合成文件A.txt", isDirectory: false, sizeBytes: 19, exists: true, typeDescription: "纯文本"),
        CapturedFile(path: fileB.path, name: "合成文件B.pdf", isDirectory: false, sizeBytes: 19, exists: true, typeDescription: "PDF 文稿")
    ]
    let fileClip = CapturedClip(
        kind: .file, title: "合成文件A.txt 等 2 项", plainText: filePathsText, previewText: "合成文件A.txt 等 2 项",
        sourceName: "访达", sourceBundleID: "com.apple.finder", createdAt: now.addingTimeInterval(-60),
        contentHash: ContentHash.hash(kind: .file, payload: filePathsText), byteSize: 38,
        files: files, characterCount: filePathsText.count
    )

    let rText = try store.save(textClip)
    let rLink = try store.save(linkClip)
    let rImage = try store.save(imageClip)
    let rRtf = try store.save(rtfClip)
    let rFile = try store.save(fileClip)

    let board = try store.createBoard(name: "灵感", colorHex: BoardColors.palette[3].hex)
    try store.pin(itemID: rText.item.id, toBoard: board.id)
    try store.pin(itemID: rLink.item.id, toBoard: board.id)
    try store.pin(itemID: rImage.item.id, toBoard: board.id)

    try store.updatePreferences {
        $0.directPaste = true
        $0.alwaysPlainText = false
        $0.showMenuBarIcon = true
        $0.retentionDays = Preferences.defaultRetentionDays
        $0.diskQuotaMB = Preferences.defaultDiskQuotaMB
        $0.retentionSetup = .active
        $0.ignorePasswords = true
        $0.ignoreAutoGenerated = false
        $0.lastBoardID = Board.systemID
        $0.selectedItemID = nil
    }
    store.close()
    _ = rRtf.item.id
    _ = rFile.item.id
}

// MARK: - Legacy prefs + old-history seed (RETENTION_SPEC §6, AC-R25)

struct LegacySeed {
    let expiredUnpinnedIDs: [String]
    let expiredPinnedID: String
    let freshIDs: [String]
    let attachmentPath: String
    let attachmentFile: String
}

func seedLegacyDatabase(paths: AppPaths, now: Date = Date()) throws -> LegacySeed {
    try paths.ensureDirectories()
    let store = try SQLiteStore(paths: paths)
    let board = try store.createBoard(name: "旧 Pinboard", colorHex: BoardColors.palette[2].hex)
    let oldUnpinned1 = try store.save(retentionImageClip("旧附件卡", payloadBytes: 4096, index: 1, createdAt: now.addingTimeInterval(-60)), now: now)
    let oldUnpinned2 = try store.save(retentionTextClip("旧未钉起文本二", createdAt: now.addingTimeInterval(-60)), now: now)
    let oldUnpinned3 = try store.save(retentionTextClip("旧未钉起文本三", createdAt: now.addingTimeInterval(-60)), now: now)
    let expiredPinned = try store.save(retentionTextClip("过期钉起文本", createdAt: now.addingTimeInterval(-60)), now: now)
    try store.pin(itemID: expiredPinned.item.id, toBoard: board.id)
    let fresh1 = try store.save(retentionTextClip("新鲜未钉起文本一", createdAt: now.addingTimeInterval(-60)), now: now)
    let fresh2 = try store.save(retentionTextClip("新鲜未钉起文本二", createdAt: now.addingTimeInterval(-60)), now: now)
    let expiredIDs = [oldUnpinned1.item.id, oldUnpinned2.item.id, oldUnpinned3.item.id]
    let freshIDs = [fresh1.item.id, fresh2.item.id]
    let attachmentFile = oldUnpinned1.item.attachmentFile ?? ""
    let attachmentPath = paths.attachmentsDirectory.appendingPathComponent(attachmentFile).path

    // Legacy JSON: contains the old count-limit key, lacks the new retention keys, keeps other old prefs.
    let encoded = try JSONEncoder().encode(Preferences())
    var dict = (try JSONSerialization.jsonObject(with: encoded)) as? [String: Any] ?? [:]
    dict.removeValue(forKey: "retentionDays")
    dict.removeValue(forKey: "diskQuotaMB")
    dict.removeValue(forKey: "retentionSetup")
    dict.removeValue(forKey: "selectedItemID")
    dict["capacity"] = 2000
    dict["directPaste"] = false
    dict["alwaysPlainText"] = true
    dict["ignorePasswords"] = false
    dict["ignoreAutoGenerated"] = true
    dict["excludeApps"] = [["name": "旧排除应用", "bundleID": "com.example.legacy"]]
    dict["lastBoardID"] = Board.systemID
    let legacyData = try JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
    let legacyJSON = String(decoding: legacyData, as: UTF8.self)
    store.close()

    writeRawPrefsJSON(paths, legacyJSON)
    let nowEpoch = now.timeIntervalSince1970
    for id in expiredIDs { setItemCreatedAt(paths, id: id, epoch: nowEpoch - 31 * 86400) }
    setItemCreatedAt(paths, id: expiredPinned.item.id, epoch: nowEpoch - 40 * 86400)
    setItemCreatedAt(paths, id: freshIDs[0], epoch: nowEpoch - 3600)
    setItemCreatedAt(paths, id: freshIDs[1], epoch: nowEpoch - 1800)
    return LegacySeed(expiredUnpinnedIDs: expiredIDs, expiredPinnedID: expiredPinned.item.id,
                      freshIDs: freshIDs, attachmentPath: attachmentPath, attachmentFile: attachmentFile)
}

var legacySeed: LegacySeed?


// MARK: - HTML rich text seed (T13)

let htmlSample = """
<div style="font-family: Helvetica; font-size: 20px; color: #d92b25"><b>HTML 富文本 标题</b></div>
<p>第二行 <i style="color:#1a6bd9">蓝色斜体</i> 与 <u>下划线</u></p>
<ul><li>列表项一</li><li>列表项二</li></ul>
"""
let htmlSamplePlain = "HTML 富文本 标题\n第二行 蓝色斜体 与 下划线\n• 列表项一\n• 列表项二"

func seedHTMLDatabase(paths: AppPaths) throws {
    try paths.ensureDirectories()
    let store = try SQLiteStore(paths: paths)
    let snapshot = ClipboardSnapshot(
        types: [NSPasteboard.PasteboardType("public.html")],
        data: [NSPasteboard.PasteboardType("public.html"): Data(htmlSample.utf8)]
    )
    let outcome = ClipParser.parseDetailed(snapshot: snapshot,
                                           source: CaptureSource(appName: "合成浏览器", bundleID: "com.example.browser"),
                                           now: Date())
    guard let clip = outcome.clip, clip.kind == .richText else {
        fatalError("html seed: ClipParser did not produce a richText clip")
    }
    _ = try store.save(clip)
    store.close()
}

// MARK: - Shared setup

let launchOptions = LaunchOptions.parse()
if mode == "seeded" || mode == "focus" {
    try seedDatabase(paths: launchOptions.paths, sampleDir: launchOptions.dataDir.appendingPathComponent("samples", isDirectory: true))
} else if mode == "html" {
    try seedHTMLDatabase(paths: launchOptions.paths)
} else if mode == "legacy" {
    legacySeed = try seedLegacyDatabase(paths: launchOptions.paths)
}

let nsapp = NSApplication.shared
nsapp.setActivationPolicy(.accessory)
if mode == "windows" { nsapp.appearance = NSAppearance(named: env["THEME"] == "dark" ? .darkAqua : .aqua) }

var app = CliporaAppController()
if mode == "windows" || mode == "permission" {
    nsapp.setActivationPolicy(.regular)
    nsapp.finishLaunching()
    NSApp.activate(ignoringOtherApps: true)
    spin(0.2)
}
if mode == "delivery" {
    nsapp.finishLaunching()
    let sc = app.shelfController
    let sv = sc.shelfView
    let pb = NSPasteboard(name: .init(testPasteboardName!))
    var posted = [pid_t]()
    var cg = true
    let live = app.services
    let auto = SystemPasteAutomation(ownPID: getpid(), ownBundleID: AppIdentity.bundleID,
        frontmostProvider: SystemPasteAutomation.liveFrontmostProvider, axTrustedProvider: { true },
        permissionPrompter: {}, settingsOpener: { _ in false }, activateHandler: SystemPasteAutomation.liveActivate,
        keyEventPoster: { event, pid in
            print("recorder only", event.type.rawValue, pid, event.flags.rawValue, event.getIntegerValueField(.keyboardEventKeycode))
            posted.append(pid)
        }, postAccess: { cg })
    app.services = LiveSystemServices(clipboard: live.clipboard, hotkeys: live.hotkeys, automation: auto,
        pasteboard: live.pasteboard, launchAtLogin: live.launchAtLogin, installedApps: live.installedApps, screens: live.screens)
    let editor = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first!
    let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first!
    for scenario in ["normal", "clipboard", "denied", "switched", "reopen", "disabled", "quit"] {
        posted.removeAll()
        _ = editor.activate(options: [])
        check(waitUntil(2) { editor.isActive }, "TextEdit active")
        sc.show()
        spin(0.35)
        let item = sv.visibleItems.first { $0.kind == .text }!
        cg = scenario != "denied"
        app.updatePreferences { $0.directPaste = scenario != "disabled" }
        if scenario == "quit" { _ = editor.terminate(); check(waitUntil(4) { editor.isTerminated }, "target exited") }
        app.paste(item: item, plain: false)
        if scenario == "switched" { _ = finder.activate(options: []) }
        if scenario == "clipboard" { pb.clearContents(); pb.setString("replacement", forType: .string) }
        if scenario == "reopen" { sc.show() }
        spin(1.4)
        print(scenario, app.toast.lastMessage ?? "-", app.toast.lastDetail ?? "-")
        check(posted == (scenario == "normal" ? [editor.processIdentifier, editor.processIdentifier] : []), "event pair count: \(scenario)")
        if scenario == "clipboard" { check(pb.string(forType: .string) == "replacement", "external write retained") }
        sc.hide(reactivate: false)
    }
    exit(0)
}
if mode == "focus" {
    nsapp.finishLaunching()
    let automation = app.services.automation
    let sc = app.shelfController
    let pb = NSPasteboard(name: .init(testPasteboardName!))
    func front() -> pid_t { NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1 }
    func select(_ id: String) -> pid_t {
        let target = NSRunningApplication.runningApplications(withBundleIdentifier: id).first!
        _ = target.activate(options: [])
        check(waitUntil(3) { front() == target.processIdentifier }, "active \(id) pid=\(front())")
        spin(0.35)
        return front()
    }
    let initial = select("com.apple.finder")
    automation.startTracking()
    app.updatePreferences { $0.directPaste = true }
    print("version", AppIdentity.version, "AX", AXIsProcessTrusted(), "CG", CGPreflightPostEventAccess())
    check(!AXIsProcessTrusted(), "only exercise real denied branch")
    for step in 0...2 {
        let target = select(step == 1 ? "com.apple.finder" : "com.apple.TextEdit")
        if step == 1 { _ = app.perform(NSSelectorFromString("statusToggleShelf:"), with: nil) }
        else { app.handleHotkeyToggle() }
        spin(0.55)
        print("step", step, "seed", initial, "expected", target, "tracked", automation.lastExternalApp?.pid ?? -1, "panelFront", front())
        check(sc.isShown && front() == getpid(), "shelf frontmost")
        let item = sc.shelfView.selectedItem!
        if step == 1 {
            let card = subviewsNamed(sc.shelfView, containing: "CardView").compactMap { $0 as? CardView }.first { $0.item?.id == item.id }!
            for click in 1...2 {
                sc.shelfView.cardMouseDown(card, event: NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sc.panel.windowNumber, context: nil, eventNumber: click, clickCount: click, pressure: 1)!)
            }
        } else {
            check(sc.handleShelfKey(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sc.panel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!), "return")
        }
        spin(0.8)
        print("restored", front(), "toast", app.toast.lastMessage ?? "-", app.toast.lastDetail ?? "-")
        check(!sc.isShown && pb.changeCount > 0, "dismissed and copied")
        if AppIdentity.version != "1.1.1" { check(front() == target && automation.lastExternalApp?.pid == target, "correct process restored") }
        fflush(stdout)
    }
    spin(2)
    exit(0)
}
if mode == "windows" {
    let prefs = app.preferencesController
    let window = prefs.window
    for tab in PrefsTab.allCases {
        prefs.show(tab: tab)
        spin(0.5)
        let root = window.contentView!
        check(window.isVisible && window.titleVisibility == .visible && !window.styleMask.contains(.fullSizeContentView), "native title bar")
        check(!allStrings(in: root).contains(window.title) && findButton(root, "完成") == nil, "no duplicate title or close button")
        print("ready", tab.title, window.frame, window.isKeyWindow)
        fflush(stdout)
        let marker = evidenceRoot.appendingPathComponent("ready-\(tab.rawValue)")
        try Data().write(to: marker)
        check(waitUntil(30) { !FileManager.default.fileExists(atPath: marker.path) }, "desktop shot taken")
        if tab == .general {
            let original = app.preferences.activation
            let button = findButton(root, original.displayLabel)!
            button.performClick(nil)
            check(button.title == "请按下快捷键…", "recording started")
            NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
            check(window.isVisible && button.title == original.displayLabel && app.preferences.activation == original, "Escape cancels recording")
            button.performClick(nil)
        }
        window.standardWindowButton(.closeButton)!.performClick(nil)
        spin(0.3)
        check(!window.isVisible, "native close")
    }
    prefs.show(tab: .general)
    spin(0.3)
    check(window.isVisible && findButton(window.contentView!, app.preferences.activation.displayLabel) != nil, "reopened with original shortcut")
    prefs.close()
    exit(0)
}
if mode == "permission" || mode == "restart" || mode == "before" {
    let sc = app.shelfController
    let sv = sc.shelfView
    let prefs = app.preferencesController
    let old = mode == "before"
    func click(_ button: NSControl) {
        let root = button.window!.contentView!
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: root.superview)
        let hit = root.hitTest(point)
        print("button=\(button.accessibilityLabel() ?? "") hit=\(String(describing: hit)) level=\(button.window!.level.rawValue)")
        check(hit?.isDescendant(of: button) == true, "button center receives click")
        button.performClick(nil)
        spin(0.35)
    }
    func report(_ name: String) {
        spin(2)
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-"
        print("\(name) front=\(front) level=\(prefs.window.level.rawValue) toast=\(app.toast.isVisible ? app.toast.lastMessage ?? "-" : "hidden") AX=\(app.services.automation.accessibilityStatus)")
        if !old {
            check(front == "com.apple.systempreferences", "System Settings is frontmost")
            check(!app.toast.isVisible && (!prefs.isVisible || prefs.window.level == .normal), "no overlay above Settings")
        }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in windows.prefix(8) {
            print("window", info[kCGWindowOwnerName as String] ?? "-", info[kCGWindowLayer as String] ?? "-")
        }
        fflush(stdout)
    }
    check(app.services.automation.accessibilityStatus == .denied, "guest untrusted")
    sc.show()
    spin(0.5)
    if mode == "restart" {
        check(sv.visibleItems.count >= 4, "history includes old and new samples")
        sv.searchBox.textField.stringValue = "星河"
        sv.searchBox.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: sv.searchBox.textField))
        spin(0.4)
        snapshot(sv, "search")
        check(Set(sv.visibleItems.map(\.plainText)) == ["星河，晚安！测试", "星河，晚安！测试-LE"], "search filters out both legacy rows")
        let item = sv.visibleItems.first { $0.plainText == "星河，晚安！测试" }!
        check(item.plainText == "星河，晚安！测试", "card text intact")
        app.paste(item: item, plain: false)
        spin(0.3)
        check(NSPasteboard(name: .init(testPasteboardName!)).string(forType: .string) == item.plainText, "denied copy roundtrip")
        exit(0)
    }
    snapshot(sv, mode + "-shelf")
    if !old {
        guard let button = findButton(sv, "直接粘贴需要授权 ›") else { check(false, "missing action"); exit(1) }
        click(button)
        report("shelf")
        check(!sc.isShown, "shelf yields")
    }
    sc.hide(reactivate: false)
    prefs.show(tab: .general)
    spin(0.5)
    let root = prefs.window.contentView!
    snapshot(root, mode + "-general")
    let toggle = findCheckbox(root, "直接粘贴")!
    if toggle.state == .on { click(toggle) }
    click(toggle)
    report("enable")
    prefs.focusWindow()
    spin(0.5)
    click(findButton(root, "打开系统设置")!)
    report("request")
    prefs.focusWindow()
    spin(1.2)
    snapshot(root, mode + "-return")
    check(findButton(root, "打开系统设置")?.isHiddenOrHasHiddenAncestor == false, "still denied after return")
    if !old {
        click(findButton(root, "打开系统设置")!)
        report("settings")
    }
    exit(0)
}

// ============================================================================================
// LEGACY MODE — legacy prefs + old history migration state machine (AC-R24/R25)
// ============================================================================================

if mode == "legacy" {
    guard let seed = legacySeed else { check(false, "legacy mode: seed missing"); exit(1) }
    let rootPaths = app.store.paths
    let legacyRawBefore = rawPrefsJSON(rootPaths) ?? ""

    // Startup: no deletion, no dialog, prefs JSON untouched (still legacy).
    app.startRetentionLifecycle()
    check(app.preferences.retentionSetup == .pendingConfirmation, "legacy: startup surfaces pendingConfirmation in memory")
    check(app.preferences.retentionDays == 30 && app.preferences.diskQuotaMB == 2048, "legacy: pending memory defaults are 30 days / 2048 MB")
    check(try app.store.itemCount() == 6, "legacy: startup deletes nothing before confirmation")
    check(!app.dialogController.isOpen, "legacy: startup does not auto-show the migration dialog")
    check(rawPrefsJSON(rootPaths) == legacyRawBefore && legacyRawBefore.contains("\"capacity\""), "legacy: startup leaves legacy prefs JSON untouched (still contains old key)")
    check(FileManager.default.fileExists(atPath: seed.attachmentPath), "legacy: attachment preserved while pending")

    // uiOpen while pending: still no cleanup.
    app.handleUIOpenRetention()
    check(try app.store.itemCount() == 6, "legacy: uiOpen retention skips cleanup while pending")

    // Preferences general page renders in-memory defaults without deferred banner.
    app.preferencesController.show(tab: .history)
    spin(0.35)
    let legacyRoot = app.preferencesController.window.contentView!
    var legacyTexts = allStrings(in: legacyRoot)
    check(legacyTexts.contains("保留时间") && legacyTexts.contains("存储上限"), "legacy: history page shows both limits")
    check(legacyTexts.contains(where: { $0.contains("共 6 条，钉起 1 条") }), "legacy: general page status line shows 6 items / 1 pinned")
    check(!legacyTexts.contains(where: { $0.contains("新的保留规则尚未启用") }), "legacy: pending state shows no deferred banner")

    // Pending + settings change: preview confirmation, cancel keeps pending & legacy JSON untouched.
    check(app.preferencesController.retentionPanel != nil, "legacy: retention panel available")
    app.preferencesController.applyRetentionDays(7)
    check(waitUntil { app.dialogController.isOpen }, "legacy: lowering days while pending opens the settings confirmation dialog")
    spin(0.05)
    let pendingSettingsRoot = app.dialogController.panel.contentView!
    let pendingSettingsTexts = allStrings(in: pendingSettingsRoot)
    check(pendingSettingsTexts.contains(where: { $0.contains("应用新的保留规则？") }), "legacy: pending settings dialog title 应用新的保留规则？")
    check(pendingSettingsTexts.contains(where: { $0.contains("将删除 3 条未钉起的旧记录") && $0.contains("保留 3 条（其中 1 条钉起）") }), "legacy: pending settings preview counts")
    check(pendingSettingsTexts.contains(where: { $0.contains("保留天数：30 天 → 7 天") }), "legacy: pending settings preview lists 保留天数 change")
    check(!pendingSettingsTexts.contains(where: { $0.contains("磁盘上限：") }), "legacy: pending settings preview omits unchanged 磁盘上限")
    findButton(pendingSettingsRoot, "取消")?.performClick(nil)
    spin(0.15)
    check(!app.dialogController.isOpen, "legacy: cancel closes pending settings dialog")
    check(app.preferences.retentionDays == 30 && app.preferences.diskQuotaMB == 2048, "legacy: cancel keeps in-memory defaults 30 / 2048")
    check(app.preferences.retentionSetup == .pendingConfirmation, "legacy: cancel keeps pendingConfirmation")
    check(rawPrefsJSON(rootPaths) == legacyRawBefore, "legacy: cancel does not rewrite the legacy prefs JSON")
    check(try app.store.itemCount() == 6, "legacy: cancel deletes nothing")
    legacyTexts = allStrings(in: legacyRoot)
    check(legacyTexts.contains(where: { $0.contains("保留时间") }), "legacy: preferences page still rendered after cancel")

    // First open while pending → §7.3 migration confirmation dialog.
    app.handleUIOpenRetention()
    app.presentPendingMigrationIfNeeded()
    check(waitUntil { app.dialogController.isOpen }, "legacy: first open presents the migration confirmation dialog")
    spin(0.05)
    let migrationRoot = app.dialogController.panel.contentView!
    let migrationTexts = allStrings(in: migrationRoot)
    check(migrationTexts.contains(where: { $0.contains("启用新的保留规则并清理旧历史？") }), "legacy: migration dialog title 启用新的保留规则并清理旧历史？")
    check(migrationTexts.contains(where: { $0.contains("旧版的条数上限已取消，新的默认规则是保留 30 天、磁盘上限 2 GB。") }), "legacy: migration dialog explains legacy count limit removed (verbatim §7.3)")
    check(migrationTexts.contains(where: { $0.contains("按新规则将删除 3 条未钉起的旧记录，保留 3 条（其中 1 条钉起），预计释放 ") }), "legacy: migration dialog previews N=3 deleted / M=3 kept / K=1 pinned")
    check(migrationTexts.contains(where: { $0.contains("取消不会删除任何记录，新规则暂不启用；之后可在 偏好设置 › 历史记录 中预览并启用。") }), "legacy: migration dialog explains cancel defers")
    check(findButton(migrationRoot, "清理并启用") != nil, "legacy: migration primary button 清理并启用")
    check(findButton(migrationRoot, "暂不清理") != nil, "legacy: migration secondary button 暂不清理")
    snapshot(app.dialogController.panel.contentView!, "dialog-retention-migration")
    findButton(migrationRoot, "暂不清理")?.performClick(nil)
    spin(0.2)
    check(!app.dialogController.isOpen, "legacy: 暂不清理 closes the migration dialog")
    check(try app.store.itemCount() == 6, "legacy: choosing 暂不清理 deletes nothing")
    check(FileManager.default.fileExists(atPath: seed.attachmentPath), "legacy: choosing 暂不清理 keeps attachments")

    // Persisted deferred state: new keys 30/2048/deferred, old key gone, other old prefs preserved.
    let deferredPrefs = try app.store.loadPreferences()
    check(deferredPrefs.retentionSetup == .deferred, "legacy: cancel persists retentionSetup=deferred")
    check(deferredPrefs.retentionDays == 30 && deferredPrefs.diskQuotaMB == 2048, "legacy: deferred prefs keep defaults 30 / 2048")
    check(deferredPrefs.isLegacyPayload == false, "legacy: deferred prefs are new-format")
    check(deferredPrefs.directPaste == false && deferredPrefs.alwaysPlainText == true, "legacy: deferred migration preserves directPaste / alwaysPlainText")
    check(deferredPrefs.ignorePasswords == false && deferredPrefs.ignoreAutoGenerated == true, "legacy: deferred migration preserves ignore flags")
    check(deferredPrefs.excludeApps.contains(where: { $0.name == "旧排除应用" && $0.bundleID == "com.example.legacy" }), "legacy: deferred migration preserves excludeApps")
    let deferredRaw = rawPrefsJSON(rootPaths) ?? ""
    check(!deferredRaw.contains("capacity"), "legacy: deferred JSON no longer contains the old capacity key")
    check(deferredRaw.contains("\"retentionSetup\":\"deferred\"") && deferredRaw.contains("\"retentionDays\":30") && deferredRaw.contains("\"diskQuotaMB\":2048"), "legacy: deferred JSON stores 30/2048/deferred")

    // Prefs window refreshes to the deferred banner.
    app.reloadPreferencesFromStore()
    app.preferencesController.refreshAll()
    spin(0.1)
    legacyTexts = allStrings(in: legacyRoot)
    check(legacyTexts.contains(where: { $0.contains("启用后会清理 3 条旧记录") }), "legacy: deferred banner shows preview count 3")
    let previewButton = findButton(legacyRoot, "预览并启用…")
    check(previewButton != nil, "legacy: deferred banner offers 预览并启用…")
    snapshot(legacyRoot, "prefs-retention-deferred")

    // Deferred never auto-prompts and never auto-cleans.
    app.presentPendingMigrationIfNeeded()
    spin(0.1)
    check(!app.dialogController.isOpen, "legacy: deferred state does not auto-show the migration dialog again")
    app.handleUIOpenRetention()
    spin(0.05)
    check(try app.store.itemCount() == 6, "legacy: deferred uiOpen cleanup does nothing")

    // Restart persistence: still deferred, no auto dialog, no auto cleanup.
    app.shutdown()
    app = CliporaAppController()
    app.startRetentionLifecycle()
    check(try app.store.retentionSetupState() == .deferred, "legacy: deferred persists across restart")
    check(try app.store.itemCount() == 6, "legacy: restart in deferred deletes nothing")
    app.presentPendingMigrationIfNeeded()
    spin(0.1)
    check(!app.dialogController.isOpen, "legacy: restart in deferred does not auto-show the dialog")
    check(rawPrefsJSON(rootPaths) == deferredRaw, "legacy: restart in deferred does not rewrite prefs")
    app.preferencesController.show(tab: .history)
    spin(0.35)
    let restartedRoot = app.preferencesController.window.contentView!
    var restartedTexts = allStrings(in: restartedRoot)
    check(restartedTexts.contains(where: { $0.contains("启用后会清理 3 条旧记录") }), "legacy: restarted deferred prefs still show the deferred banner")
    let restartedPreview = findButton(restartedRoot, "预览并启用…")
    check(restartedPreview != nil, "legacy: restarted deferred banner still offers 预览并启用…")

    // Deferred preview dialog → cancel keeps deferred.
    restartedPreview!.performClick(nil)
    check(waitUntil { app.dialogController.isOpen }, "legacy: 预览并启用… opens the migration dialog")
    spin(0.05)
    let deferredDialogRoot = app.dialogController.panel.contentView!
    let deferredDialogTexts = allStrings(in: deferredDialogRoot)
    check(deferredDialogTexts.contains(where: { $0.contains("启用新的保留规则并清理旧历史？") }), "legacy: deferred preview dialog title")
    check(deferredDialogTexts.contains(where: { $0.contains("按新规则将删除 3 条未钉起的旧记录，保留 3 条（其中 1 条钉起），预计释放 ") }), "legacy: deferred preview recomputes N=3 / M=3 / K=1")
    snapshot(app.dialogController.panel.contentView!, "dialog-retention-migration-deferred")
    findButton(deferredDialogRoot, "暂不清理")?.performClick(nil)
    spin(0.15)
    check(!app.dialogController.isOpen, "legacy: deferred preview cancel closes dialog")
    check(try app.store.retentionSetupState() == .deferred, "legacy: deferred preview cancel stays deferred")
    check(try app.store.itemCount() == 6, "legacy: deferred preview cancel deletes nothing")
    restartedTexts = allStrings(in: restartedRoot)
    check(restartedTexts.contains(where: { $0.contains("启用后会清理 3 条旧记录") }), "legacy: cancel keeps the deferred banner visible")

    // Deferred preview → confirm deletes exactly 3 expired unpinned, keeps pinned + fresh, activates.
    let previewAgain = findButton(restartedRoot, "预览并启用…")
    check(previewAgain != nil, "legacy: deferred banner button still present after cancel")
    previewAgain!.performClick(nil)
    check(waitUntil { app.dialogController.isOpen }, "legacy: deferred preview dialog opens again")
    spin(0.05)
    findButton(app.dialogController.panel.contentView!, "清理并启用")?.performClick(nil)
    spin(0.25)
    check(!app.dialogController.isOpen, "legacy: 清理并启用 closes the dialog")
    check(try app.store.itemCount() == 3, "legacy: confirm deletes exactly the 3 expired unpinned records")
    check(try app.store.pinnedCount() == 1, "legacy: expired pinned record survived migration cleanup")
    check((try? app.store.item(id: seed.expiredPinnedID)) != nil, "legacy: expired pinned card kept by id")
    check(seed.expiredUnpinnedIDs.allSatisfy { (try? app.store.item(id: $0)) == nil }, "legacy: all 3 expired unpinned cards deleted")
    check(seed.freshIDs.allSatisfy { (try? app.store.item(id: $0)) != nil }, "legacy: 2 fresh unpinned cards kept")
    check(!FileManager.default.fileExists(atPath: seed.attachmentPath), "legacy: expired unpinned attachment removed on confirm")
    let activePrefs = try app.store.loadPreferences()
    check(activePrefs.retentionSetup == .active && activePrefs.retentionDays == 30 && activePrefs.diskQuotaMB == 2048, "legacy: confirm writes 30/2048/active")
    let activeRaw = rawPrefsJSON(rootPaths) ?? ""
    check(!activeRaw.contains("capacity") && activeRaw.contains("\"retentionSetup\":\"active\""), "legacy: active JSON drops old key and stores active")
    check(app.toast.lastMessage?.hasPrefix("已启用新的保留规则：删除了 3 条未钉起记录，释放 ") == true, "legacy: confirm shows migration success toast")
    snapshot(app.toast.panelWindow!.contentView!, "toast-retention-migration")
    app.toast.hide()
    restartedTexts = allStrings(in: restartedRoot)
    check(!restartedTexts.contains(where: { $0.contains("新的保留规则尚未启用") }), "legacy: deferred banner disappears after activation")

    // Restart again: active rules run at startup, no dialog, no deletions.
    app.shutdown()
    app = CliporaAppController()
    app.startRetentionLifecycle()
    check(try app.store.itemCount() == 3, "legacy: active restart startup check keeps the 3 remaining items")
    app.presentPendingMigrationIfNeeded()
    spin(0.1)
    check(!app.dialogController.isOpen, "legacy: active restart never shows the migration dialog")
    app.shutdown()

    print("")
    print("UI HARNESS (legacy) PASS: \(passCount) checks, \(snapshotsWritten.count) PNGs -> \(evidenceRoot.path)")
    exit(0)
}

// ============================================================================================
// OVERLIMIT MODE — over-limit Toasts (3 kinds), throttling, uiOpen/periodic cleanup (AC-R13/14/15/17/19)
// ============================================================================================

if mode == "overlimit" {
    app.startRetentionLifecycle()
    let overPaths = app.store.paths

    // --- Scenario 1: pinned set alone exceeds quota → pinned-version Toast, old records untouched ---
    try app.store.updatePreferences { $0.retentionDays = 30; $0.diskQuotaMB = 2048; $0.retentionSetup = .active }
    let board1 = try app.store.createBoard(name: "超限板", colorHex: BoardColors.palette[0].hex)
    let pinnedA = try app.store.save(retentionImageClip("钉起大卡A", payloadBytes: 600 * 1024, index: 1))
    let pinnedB = try app.store.save(retentionImageClip("钉起大卡B", payloadBytes: 600 * 1024, index: 2))
    try app.store.pin(itemID: pinnedA.item.id, toBoard: board1.id)
    try app.store.pin(itemID: pinnedB.item.id, toBoard: board1.id)
    let oldSmall = try app.store.save(retentionTextClip("旧未钉起小卡", createdAt: Date().addingTimeInterval(-600)))
    // Set the 1 MB quota directly (no settings Toast) so the next save triggers the over-limit path.
    try app.store.updatePreferences { $0.diskQuotaMB = 1 }
    app.reloadPreferencesFromStore()
    app.resetOverLimitNotification()
    app.toast.hide()
    let tokenBeforePinned = app.toast.currentToken
    let newSmall = try app.store.save(retentionTextClip("新捕获小卡", createdAt: Date()))
    check(newSmall.cleanup.cause == .protectedExceedsQuota, "overlimit: pinned over-limit classified protectedExceedsQuota")
    check(newSmall.cleanup.deletedCount == 0, "overlimit: pinned over-limit deletes no old record")
    check((try? app.store.item(id: oldSmall.item.id)) != nil, "overlimit: old unpinned record survives pinned over-limit save")
    check((try? app.store.item(id: pinnedA.item.id)) != nil && (try? app.store.item(id: pinnedB.item.id)) != nil, "overlimit: pinned cards kept")
    app.handleRetentionResult(newSmall.cleanup)
    check(app.toast.currentToken > tokenBeforePinned && app.toast.lastMessage == "已超出磁盘上限", "overlimit: pinned over-limit shows 已超出磁盘上限 Toast")
    let expectedPinnedDetail = "钉起的内容占用 \(Preferences.formatBytes(newSmall.cleanup.stableProtectedBytes))，超过上限 1 MB。没有删除旧记录；请调高上限或取消钉起部分卡片。"
    checkEq(app.toast.lastDetail, expectedPinnedDetail, "overlimit: pinned Toast detail matches §7.1 pinned copy")
    spin(0.05)
    snapshot(app.toast.panelWindow!.contentView!, "toast-retention-overlimit-pinned")
    let tokenAfterPinned = app.toast.currentToken
    app.runPeriodicRetention()
    check(app.toast.currentToken == tokenAfterPinned, "overlimit: repeated periodic check does not repeat the pinned over-limit Toast")
    check(try app.store.itemCount() == 4, "overlimit: periodic does not delete old records in pinned over-limit state")
    app.preferencesController.show(tab: .history)
    spin(0.35)
    let warningRoot = app.preferencesController.window.contentView!
    let usagePinned = try app.store.diskUsage().totalBytes
    let expectedWarning = "\(Preferences.formatBytes(usagePinned)) / 1 MB · 已超出上限，请调高上限或手动删除内容"
    check(allStrings(in: warningRoot).contains(expectedWarning), "overlimit: preferences shows the red over-limit warning line")
    snapshot(warningRoot, "prefs-retention-warning")
    app.preferencesController.closeSilently()

    // --- Scenario 2: single oversized card without pinned → oversized-card Toast, kept, no looping ---
    try wipeAllItems(app)
    try app.store.updatePreferences { $0.retentionDays = 30; $0.diskQuotaMB = 1; $0.retentionSetup = .active }
    app.reloadPreferencesFromStore()
    app.resetOverLimitNotification()
    app.toast.hide()
    let tokenBeforeOversized = app.toast.currentToken
    let big = try app.store.save(retentionImageClip("超大单卡", payloadBytes: 1500 * 1024, index: 3))
    check(big.cleanup.cause == .itemExceedsQuota, "overlimit: single oversized card classified itemExceedsQuota")
    check(big.cleanup.oversizedItemIDs == [big.item.id], "overlimit: oversizedItemIDs contains the single card")
    check(big.cleanup.deletedCount == 0, "overlimit: oversized card save deletes nothing")
    app.handleRetentionResult(big.cleanup)
    check(app.toast.currentToken > tokenBeforeOversized && app.toast.lastMessage == "已超出磁盘上限", "overlimit: single oversized card shows 已超出磁盘上限 Toast")
    let expectedOversizedDetail = "这张卡片占用 \(Preferences.formatBytes(big.cleanup.oversizedItemBytes))，超过上限 1 MB，已保留；其他记录没有删除。请调高上限或手动删除这张卡片。"
    checkEq(app.toast.lastDetail, expectedOversizedDetail, "overlimit: oversized Toast detail matches §7.1 single-card copy")
    spin(0.05)
    snapshot(app.toast.panelWindow!.contentView!, "toast-retention-overlimit-oversized")
    let tokenAfterOversized = app.toast.currentToken
    app.runPeriodicRetention()
    app.runPeriodicRetention()
    check(app.toast.currentToken == tokenAfterOversized, "overlimit: repeated periodic checks do not repeat the oversized Toast")
    check(try app.store.itemCount() == 1, "overlimit: oversized card is not auto-deleted by periodic checks")
    let smallWithBig = try app.store.save(retentionTextClip("加一张小卡", createdAt: Date()))
    check(try app.store.itemCount() == 2, "overlimit: adding a small card keeps both oversized and small cards")
    check(smallWithBig.cleanup.cause == .itemExceedsQuota, "overlimit: small card save still reports itemExceedsQuota")
    app.handleRetentionResult(smallWithBig.cleanup)
    check(app.toast.currentToken == tokenAfterOversized, "overlimit: same over-limit state does not repeat the Toast on a later save")
    // Delete the oversized card → warning clears, next periodic is over-limit-free and re-arms.
    if let snap = try app.store.deleteItem(id: big.item.id) { try app.store.finalizeDelete(snap) }
    app.runPeriodicRetention()
    check(app.toast.currentToken == tokenAfterOversized, "overlimit: after removing the oversized card, periodic shows no Toast")

    // --- Scenario 3: pinned + new card over quota → generic Toast, old records untouched ---
    try wipeAllItems(app)
    try app.store.updatePreferences { $0.retentionDays = 30; $0.diskQuotaMB = 2048; $0.retentionSetup = .active }
    let board2 = try app.store.createBoard(name: "通用板", colorHex: BoardColors.palette[1].hex)
    let pinnedCard = try app.store.save(retentionImageClip("钉起八百K", payloadBytes: 800 * 1024, index: 4))
    try app.store.pin(itemID: pinnedCard.item.id, toBoard: board2.id)
    let old1 = try app.store.save(retentionTextClip("旧卡一", createdAt: Date().addingTimeInterval(-300)))
    let old2 = try app.store.save(retentionTextClip("旧卡二", createdAt: Date().addingTimeInterval(-200)))
    let old3 = try app.store.save(retentionTextClip("旧卡三", createdAt: Date().addingTimeInterval(-100)))
    // Lower the quota directly (no settings Toast) so the next save exercises the protected-set path.
    try app.store.updatePreferences { $0.diskQuotaMB = 1 }
    app.reloadPreferencesFromStore()
    app.resetOverLimitNotification()
    app.toast.hide()
    let tokenBeforeGeneric = app.toast.currentToken
    let newMid = try app.store.save(retentionImageClip("新大卡三百K", payloadBytes: 300 * 1024, index: 5))
    check(newMid.cleanup.cause == .protectedExceedsQuota, "overlimit: pinned + new card classified protectedExceedsQuota")
    check(newMid.cleanup.oversizedItemIDs.isEmpty, "overlimit: pinned + new card has no oversized card")
    check(newMid.cleanup.deletedCount == 0, "overlimit: pinned + new card deletes no old record")
    check([old1, old2, old3].allSatisfy { (try? app.store.item(id: $0.item.id)) != nil }, "overlimit: all 3 old unpinned records kept")
    app.handleRetentionResult(newMid.cleanup)
    check(app.toast.currentToken > tokenBeforeGeneric && app.toast.lastMessage == "已超出磁盘上限", "overlimit: generic over-limit shows 已超出磁盘上限 Toast")
    let expectedGenericDetail = "即使删除所有未钉起的旧记录，占用仍会超过上限 1 MB（钉起和超大卡片占 \(Preferences.formatBytes(newMid.cleanup.protectedBytes))）。没有删除旧记录。"
    checkEq(app.toast.lastDetail, expectedGenericDetail, "overlimit: generic Toast detail matches §7.1 generic copy")
    spin(0.05)
    snapshot(app.toast.panelWindow!.contentView!, "toast-retention-overlimit-generic")
    check(try app.store.itemCount() == 5, "overlimit: pinned, new card and 3 old cards all present")

    // --- Scenario 4: normal automatic space cleanup converges silently (no Toast) ---
    try wipeAllItems(app)
    try app.store.updatePreferences { $0.retentionDays = 30; $0.diskQuotaMB = 1; $0.retentionSetup = .active }
    checkpointRaw(overPaths)
    app.reloadPreferencesFromStore()
    app.resetOverLimitNotification()
    app.toast.hide()
    let tokenBeforeAuto = app.toast.currentToken
    let cardA = try app.store.save(retentionImageClip("自动清理A", payloadBytes: 400 * 1024, index: 6))
    let cardB = try app.store.save(retentionImageClip("自动清理B", payloadBytes: 400 * 1024, index: 7))
    let cardC = try app.store.save(retentionImageClip("自动清理C", payloadBytes: 400 * 1024, index: 8))
    for cleanup in [cardA.cleanup, cardB.cleanup, cardC.cleanup] { app.handleRetentionResult(cleanup) }
    check(cardC.cleanup.didDelete && cardC.cleanup.deletedForSpace.contains(where: { $0.id == cardA.item.id }), "overlimit: automatic space cleanup deletes the oldest unpinned card")
    check(cardC.cleanup.cause == nil && !cardC.cleanup.isOverQuota, "overlimit: automatic space cleanup converges without over-limit cause")
    check(cardC.cleanup.usageAfter <= cardC.cleanup.quotaBytes, "overlimit: space cleanup measured usage <= quota")
    check(try app.store.itemCount() == 2, "overlimit: newest two cards remain after automatic cleanup")
    check((try? app.store.item(id: cardA.item.id)) == nil, "overlimit: oldest card row deleted")
    if let att = cardA.item.attachmentFile {
        check(!FileManager.default.fileExists(atPath: overPaths.attachmentsDirectory.appendingPathComponent(att).path), "overlimit: deleted card's attachment file removed")
    } else { check(false, "overlimit: automatic cleanup fixture lacked attachment") }
    check(app.toast.currentToken == tokenBeforeAuto, "overlimit: normal automatic cleanup shows no Toast")
    check(cardC.cleanup.deletedExpired.isEmpty, "overlimit: space cleanup deletes nothing by time rule")

    // --- Scenario 5: uiOpen + periodic cleanup of a just-expired card ---
    try wipeAllItems(app)
    try app.store.updatePreferences { $0.retentionDays = 30; $0.diskQuotaMB = 2048; $0.retentionSetup = .active }
    app.reloadPreferencesFromStore()
    app.resetOverLimitNotification()
    app.toast.hide()
    let tokenBeforeExpired = app.toast.currentToken
    let exp = try app.store.save(retentionImageClip("刚过期附件卡", payloadBytes: 2048, index: 9))
    guard let expAtt = exp.item.attachmentFile else { check(false, "overlimit: expired fixture lacked attachment"); exit(1) }
    let expAttURL = overPaths.attachmentsDirectory.appendingPathComponent(expAtt)
    setItemCreatedAt(overPaths, id: exp.item.id, epoch: Date().timeIntervalSince1970 - 30 * 86400 - 2)
    check((try? app.store.item(id: exp.item.id)) != nil, "overlimit: expired fixture exists before uiOpen")
    app.handleUIOpenRetention()
    check((try? app.store.item(id: exp.item.id)) == nil, "overlimit: uiOpen cleanup deletes the just-expired card")
    check(!FileManager.default.fileExists(atPath: expAttURL.path), "overlimit: uiOpen cleanup removes the expired card's attachment")
    check(try app.store.itemCount() == 0, "overlimit: uiOpen cleanup leaves the history empty")
    check(app.toast.currentToken == tokenBeforeExpired, "overlimit: uiOpen cleanup shows no Toast")
    let overShelfController = app.shelfController
    overShelfController.panel.setFrame(NSRect(x: 0, y: 0, width: 1440, height: 320), display: false)
    overShelfController.shelfView.frame = NSRect(x: 0, y: 0, width: 1440, height: 320)
    overShelfController.shelfView.prepareForShow()
    check(overShelfController.shelfView.visibleItems.isEmpty, "overlimit: shelf renders the cleaned empty list after uiOpen")
    app.preferencesController.show(tab: .history)
    spin(0.35)
    check(allStrings(in: app.preferencesController.window.contentView!).contains(where: { $0.contains("共 0 条，钉起 0 条") }), "overlimit: preferences status line reflects uiOpen cleanup")
    app.preferencesController.closeSilently()

    // Periodic tick likewise removes a just-expired card silently.
    let exp2 = try app.store.save(retentionImageClip("周期过期附件卡", payloadBytes: 2048, index: 10))
    setItemCreatedAt(overPaths, id: exp2.item.id, epoch: Date().timeIntervalSince1970 - 30 * 86400 - 2)
    app.runPeriodicRetention()
    check((try? app.store.item(id: exp2.item.id)) == nil, "overlimit: periodic cleanup deletes the just-expired card")
    check(app.toast.currentToken == tokenBeforeExpired, "overlimit: periodic cleanup shows no Toast")
    if let snap = try? app.store.save(retentionTextClip("保留小卡", createdAt: Date())) {
        _ = snap
        check(try app.store.itemCount() == 1, "overlimit: remaining fresh card kept after periodic expiry cleanup")
    }

    // --- Scenario 6: deferred with nothing to delete activates directly (横幅「启用」) ---
    try wipeAllItems(app)
    try app.store.updatePreferences { $0.retentionDays = 30; $0.diskQuotaMB = 2048; $0.retentionSetup = .deferred }
    app.reloadPreferencesFromStore()
    app.preferencesController.show(tab: .history)
    spin(0.35)
    let defRoot = app.preferencesController.window.contentView!
    var defTexts = allStrings(in: defRoot)
    check(defTexts.contains(where: { $0 == "新的保留规则尚未启用" }), "overlimit: deferred banner with nothing to delete shows plain message")
    let enableButton = findButton(defRoot, "启用")
    check(enableButton != nil, "overlimit: deferred banner offers 启用 when nothing would be deleted")
    check(findButton(defRoot, "预览并启用…") == nil, "overlimit: deferred banner does not offer 预览并启用… when nothing would be deleted")
    snapshot(defRoot, "prefs-retention-deferred-empty")
    app.toast.hide()
    let tokenBeforeEnable = app.toast.currentToken
    enableButton!.performClick(nil)
    spin(0.15)
    check(!app.dialogController.isOpen, "overlimit: enabling deferred with nothing to delete requires no confirmation dialog")
    check(try app.store.retentionSetupState() == .active, "overlimit: direct deferred enable persists active")
    check(app.toast.currentToken > tokenBeforeEnable && app.toast.lastMessage == "已启用新的保留规则", "overlimit: direct deferred enable shows 已启用新的保留规则 Toast")
    defTexts = allStrings(in: defRoot)
    check(!defTexts.contains(where: { $0.contains("新的保留规则尚未启用") }), "overlimit: deferred banner hidden after activation")
    app.preferencesController.closeSilently()
    app.shutdown()

    print("")
    print("UI HARNESS (overlimit) PASS: \(passCount) checks, \(snapshotsWritten.count) PNGs -> \(evidenceRoot.path)")
    exit(0)
}

app.updatePreferences {
    $0.directPaste = true
    $0.alwaysPlainText = false
    $0.showMenuBarIcon = true
    $0.lastBoardID = Board.systemID
    $0.selectedItemID = nil
}
app.startRetentionLifecycle()
_ = app.shelfController
_ = app.quickLook
_ = app.dialogController
_ = app.preferencesController

func fresh(_ item: ClipItem) -> ClipItem {
    (try? app.store.item(id: item.id)) ?? item
}

let sc = app.shelfController
let sv = sc.shelfView
let shelfWidth: CGFloat = 1440
let shelfHeight: CGFloat = 320

func layoutShelf() {
    sc.panel.setFrame(NSRect(x: 0, y: 0, width: shelfWidth, height: shelfHeight), display: false)
    sv.frame = NSRect(x: 0, y: 0, width: shelfWidth, height: shelfHeight)
}

func shelfViewport() -> NSView {
    sc.panel.contentView ?? sv
}

func keyEvent(_ code: UInt16, flags: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sc.panel.windowNumber,
        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code
    )!
}

func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent {
    NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sc.panel.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
    )!
}

func windowPoint(of view: NSView) -> NSPoint {
    view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
}


func setQueryHTML(_ text: String) {
    sv.searchBox.textField.stringValue = text
    sv.searchBox.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: sv.searchBox.textField))
}

// ============================================================================================
// EMPTY MODE — first launch must be empty (PRD F-3 / AC-11)
// ============================================================================================

if mode == "empty" {
    layoutShelf()
    sv.prepareForShow()
    check(try app.store.itemCount() == 0, "empty mode: fresh store has 0 items")
    check(sv.visibleItems.isEmpty, "empty mode: shelf shows no cards")
    check(!sv.emptyState.isHidden, "empty mode: empty state view is visible")
    let emptyTexts = allStrings(in: sv.emptyState)
    check(emptyTexts.contains(where: { $0.contains("历史记录为空") }), "empty mode: title 历史记录为空")
    check(emptyTexts.contains(where: { $0.contains("在任意应用里复制内容后会出现在这里") }), "empty mode: guidance copy present")
    check(findButton(sv.emptyState, "打开偏好设置") != nil, "empty mode: button 打开偏好设置 present (no 恢复演示数据)")
    check(findButton(sv.emptyState, "恢复演示数据") == nil, "empty mode: no 恢复演示数据 button")
    check(allStrings(in: sv).allSatisfy { !$0.contains("演示") }, "empty mode: no demo-data copy anywhere in shelf")
    check(sv.tabViews.count == 1 && sv.tabViews.first?.board.isSystem == true, "empty mode: only the system 剪贴板历史 tab")
    check(sv.railView.cardView(for: "anything") == nil, "empty mode: no card views created")
    snapshot(shelfViewport(), "shelf-empty")

    // Preferences page renders fine from an empty database too.
    app.preferencesController.show(tab: .history)
    spin(0.35)
    check(app.preferencesController.isVisible, "empty mode: preferences history page opens")
    let prefsTexts = allStrings(in: app.preferencesController.window.contentView!)
    check(prefsTexts.contains("保留时间") && prefsTexts.contains("存储上限"), "empty mode: retention limits present")
    check(prefsTexts.contains("已用空间") && prefsTexts.contains(where: { $0.contains("共 0 条，钉起 0 条") }), "empty mode: retention status line shows current usage / 0 items / 0 pinned")
    check(!prefsTexts.contains(where: { $0.contains("已超出上限") }), "empty mode: no over-limit warning on a fresh empty store")
    check(hasForbiddenStrings(prefsTexts) == nil, "empty mode: preferences has no legacy capacity/条数/无限 copy")
    if let panel = app.preferencesController.retentionPanel {
        checkEq(panel.daysPicker.itemTitles, ["7 天", "30 天", "90 天", "1 年", "自定义"], "empty mode: retention day presets")
        checkEq(panel.quotaPicker.itemTitles, ["1 GB", "2 GB", "5 GB", "10 GB", "自定义"], "empty mode: disk quota presets")
        check(panel.daysCustomRow.isHidden && panel.quotaCustomRow.isHidden, "empty mode: custom inputs hidden for preset defaults")
    } else {
        check(false, "empty mode: retention panel missing")
    }
    check(findSlider(app.preferencesController.window.contentView!) == nil, "empty mode: no slider control anywhere in preferences")
    app.preferencesController.closeSilently()
    app.shutdown()

    print("UI HARNESS (empty) PASS: \(passCount) checks, \(snapshotsWritten.count) PNGs -> \(evidenceRoot.path)")
    exit(0)
}


// ============================================================================================
// HTML MODE — HTML-captured rich text card + Quick Look + both paste modes (T13)
// ============================================================================================

if mode == "html" {
    layoutShelf()
    sv.prepareForShow()
    app.updatePreferences { $0.directPaste = false; $0.alwaysPlainText = false }

    let htmlItems = try app.store.allItems()
    check(htmlItems.count == 1, "html mode: parser captured exactly 1 HTML rich text card")
    let item = htmlItems[0]
    check(item.kind == .richText, "html mode: HTML-only styled source is classified richText")
    check(item.plainText == htmlSamplePlain, "html mode: readable plain body keeps paragraphs and list markers")
    check(item.title == "HTML 富文本 标题", "html mode: title is first readable line")
    check(item.previewText == htmlSamplePlain, "html mode: preview is readable HTML body")
    check(item.attachmentType == "public.rtf", "html mode: attachment stored as public.rtf")
    check(item.attachmentFile?.hasSuffix(".rtf") == true, "html mode: attachment file uses .rtf extension")
    if let url = app.store.attachmentURL(for: item) {
        check(FileManager.default.fileExists(atPath: url.path), "html mode: .rtf attachment exists on disk")
    } else {
        check(false, "html mode: attachment URL missing")
    }
    let rtfData = app.store.attachmentData(for: item)
    check(rtfData != nil && !(rtfData?.isEmpty ?? true), "html mode: attachment RTF data readable from store")
    if let rtfData, let attr = try? NSAttributedString(data: rtfData, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
        var bold = false, italic = false, underline = false, colored = false
        attr.enumerateAttributes(in: NSRange(location: 0, length: attr.length), options: []) { attrs, _, _ in
            if let font = attrs[.font] as? NSFont {
                let t = font.fontDescriptor.symbolicTraits
                if t.contains(.bold) { bold = true }
                if t.contains(.italic) { italic = true }
            }
            if attrs[.foregroundColor] != nil { colored = true }
            if let u = attrs[.underlineStyle] as? Int, u != 0 { underline = true }
        }
        check(bold, "html mode: stored RTF decodes with bold")
        check(italic, "html mode: stored RTF decodes with italic")
        check(underline, "html mode: stored RTF decodes with underline")
        check(colored, "html mode: stored RTF decodes with colour")
        check(attr.string == htmlSamplePlain, "html mode: RTF plain string matches readable body")
    } else {
        check(false, "html mode: stored RTF decodes")
    }
    check(ClipSearch.matches(item, query: "蓝色斜体"), "html mode: search matches readable HTML body")
    check(ClipSearch.matches(item, query: "html 标题"), "html mode: multi-keyword search matches title + body")
    check(!ClipSearch.matches(item, query: "不存在的词"), "html mode: unrelated query does not match")

    check(sv.visibleItems.map(\.id) == [item.id], "html mode: shelf shows the HTML rich text card")
    check(sv.railView.cardView(for: item.id) != nil, "html mode: card view rendered for HTML richText")
    let htmlCardTexts = [sv.railView.cardView(for: item.id)?.accessibilityLabel() ?? ""]
    check(htmlCardTexts.contains(where: { $0.contains("HTML 富文本 标题") }) || htmlCardTexts.contains(where: { $0.contains("富文本") }),
          "html mode: HTML rich text card shows readable title/type label")
    snapshot(shelfViewport(), "shelf-html-richtext")

    app.quickLook.open(for: item.id)
    check(app.quickLook.isOpen, "html mode: Quick Look opens for HTML richText card")
    check(app.quickLook.currentItem?.id == item.id, "html mode: Quick Look shows the HTML richText card")
    spin(0.12)
    snapshot(app.quickLook.panel.contentView!, "quicklook-html-richtext")
    app.quickLook.dismissForPaste()
    check(!app.quickLook.isOpen, "html mode: Quick Look dismissed")

    setQueryHTML("蓝色斜体")
    check(sv.visibleItems.map(\.id) == [item.id], "html mode: shelf search filters by readable HTML body")
    setQueryHTML("完全不存在的内容")
    check(sv.visibleItems.isEmpty && !sv.emptyState.isHidden, "html mode: no-result search shows empty state")
    findButton(sv.emptyState, "清除搜索")?.performClick(nil)
    spin(0.05)
    check(sv.visibleItems.count == 1, "html mode: clearing search restores the HTML rich text card")

    if let testPasteboardName {
        let testPB = NSPasteboard(name: NSPasteboard.Name(testPasteboardName))
        testPB.clearContents()
        let countBefore = try app.store.itemCount()
        app.updatePreferences { $0.directPaste = false; $0.alwaysPlainText = false }
        app.paste(item: item, plain: false)
        spin(0.1)
        let typesOriginal = testPB.types ?? []
        check(typesOriginal.contains(NSPasteboard.PasteboardType("public.rtf")), "html mode: original paste writes public.rtf")
        check(typesOriginal.contains(.string), "html mode: original paste writes public.utf8-plain-text fallback")
        check(typesOriginal.contains(PasteboardMarkers.ownWrite), "html mode: original paste marks own write")
        check(testPB.string(forType: .string) == item.plainText, "html mode: original paste plain fallback is readable body")
        if let pbRTF = testPB.data(forType: .rtf),
           let pbAttr = try? NSAttributedString(data: pbRTF, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
            let bold = pbAttr.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            check(bold?.fontDescriptor.symbolicTraits.contains(.bold) == true, "html mode: pasted RTF keeps bold formatting")
            check(pbAttr.string == item.plainText, "html mode: pasted RTF carries the readable body")
        } else {
            check(false, "html mode: pasted public.rtf decodes")
        }
        check(app.toast.lastMessage?.hasPrefix("已复制到剪贴板") == true, "html mode: original paste shows copy toast")

        app.paste(item: item, plain: true)
        spin(0.1)
        let typesPlain = testPB.types ?? []
        check(typesPlain.contains(.string), "html mode: plain paste writes public.utf8-plain-text")
        check(!typesPlain.contains(NSPasteboard.PasteboardType("public.rtf")), "html mode: plain paste omits public.rtf")
        check(testPB.data(forType: .rtf) == nil, "html mode: plain paste has no RTF data")
        check(testPB.string(forType: .string) == item.plainText, "html mode: plain paste carries the readable plain text")
        check(try app.store.itemCount() == countBefore, "html mode: paste does not create duplicate cards")
        app.toast.hide()
        testPB.clearContents()
        testPB.releaseGlobally()
    } else {
        check(false, "html mode: CLIPORA_TEST_PASTEBOARD not set")
    }

    // HTML rich text RTF attachments are counted toward local history usage and removed with the
    // card when retention/clear deletes it (AC-R28; RETENTION_SPEC §9 D-9 note).
    if let attURL = app.store.attachmentURL(for: item) {
        let attSize = (try? FileManager.default.attributesOfItem(atPath: attURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let usageBefore = try app.store.diskUsage()
        check(attSize > 0 && usageBefore.attachmentBytes >= attSize, "html mode: HTML rich text RTF attachment bytes are counted in disk usage")
        let clearResult = try app.store.clearHistory()
        check(clearResult.deletedCount == 1 && clearResult.deletedIDs == [item.id], "html mode: clear history deletes the unpinned HTML rich text card")
        check(!FileManager.default.fileExists(atPath: attURL.path), "html mode: HTML rich text RTF attachment file removed with the card")
        let usageAfterClear = try app.store.diskUsage()
        check(usageAfterClear.attachmentBytes == 0, "html mode: attachment usage drops to 0 after deleting the HTML RTF card")
        check(clearResult.usageAfter == usageAfterClear.totalBytes, "html mode: clearHistory usageAfter matches measured disk usage")
    } else {
        check(false, "html mode: HTML text attachment URL missing")
    }

    app.shutdown()
    print("")
    print("UI HARNESS (html) PASS: \(passCount) checks, \(snapshotsWritten.count) PNGs -> \(evidenceRoot.path)")
    exit(0)
}

// ============================================================================================
// SEEDED MODE
// ============================================================================================

layoutShelf()
sv.prepareForShow()

let initialHistory = try app.store.items(inBoard: Board.systemID)
check(initialHistory.count == 5, "seeded: system board starts with 5 synthetic cards")
var byKind: [ClipKind: ClipItem] = [:]
for item in initialHistory { byKind[item.kind] = item }
for kind in ClipKind.allCases {
    check(byKind[kind] != nil, "seeded: card of kind \(kind.rawValue) present")
}
let textItem = byKind[.text]!
let linkItem = byKind[.link]!
let imageItem = byKind[.image]!
let rtfItem = byKind[.richText]!
let fileItem = byKind[.file]!
check(initialHistory.map(\.kind) == [.file, .richText, .image, .link, .text], "seeded: history sorted newest first (file, richText, image, link, text)")

let seedBoards = try app.store.boards()
check(seedBoards.count == 2, "seeded: system board + 1 custom board 灵感")
let inspiration = seedBoards.first(where: { !$0.isSystem && $0.name == "灵感" })!
check(try app.store.pinnedBoardIDs(forItem: textItem.id) == [inspiration.id], "seeded: text card pinned to 灵感")
check(try app.store.pinnedBoardIDs(forItem: linkItem.id) == [inspiration.id], "seeded: link card pinned to 灵感")
check(try app.store.pinnedBoardIDs(forItem: imageItem.id) == [inspiration.id], "seeded: image card pinned to 灵感")
check(try app.store.items(inBoard: inspiration.id).map(\.id) == [textItem.id, linkItem.id, imageItem.id], "seeded: 灵感 board order is [text, link, image]")

// --------------------------------------------------------------------------------------------
// 1. Five-kind shelf rendering
// --------------------------------------------------------------------------------------------
print("--- shelf: five kinds ---")
check(sv.visibleItems.count == 5, "system board shows all 5 seeded cards")
check(sv.selectedID == sv.visibleItems.first?.id, "first card selected by default")
check(sv.tabViews.count == 2, "two board tabs (system + 灵感)")
check(sv.tabViews.first?.board.isSystem == true, "system tab first")
check(sv.railView.cardView(for: fileItem.id) != nil, "card view rendered for file kind")
check(sv.railView.cardView(for: rtfItem.id) != nil, "card view rendered for richText kind")
check(sv.railView.cardView(for: imageItem.id) != nil, "card view rendered for image kind")
check(sv.railView.cardView(for: linkItem.id) != nil, "card view rendered for link kind")
check(sv.railView.cardView(for: textItem.id) != nil, "card view rendered for text kind")
check(!sv.railScroll.isHidden && sv.emptyState.isHidden, "rail visible and empty state hidden")
snapshot(shelfViewport(), "shelf-five-kinds")

// --------------------------------------------------------------------------------------------
// 2. Search (Chinese content / source / type / AND / no-result / clear)
// --------------------------------------------------------------------------------------------
print("--- shelf: search ---")
func setQuery(_ text: String) {
    sv.searchBox.textField.stringValue = text
    sv.searchBox.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: sv.searchBox.textField))
}
setQuery("中文")
check(sv.visibleItems.map(\.id) == [textItem.id], "search 中文 filters to the text card")
check(sv.selectedID == textItem.id, "search selects the first visible card")
snapshot(shelfViewport(), "shelf-search")
setQuery("Safari")
check(sv.visibleItems.map(\.id) == [linkItem.id], "search Safari filters by source app name to the link card")
setQuery("图片")
check(sv.visibleItems.map(\.id) == [imageItem.id], "search 图片 filters by kind display name to the image card")
setQuery("备忘录 中文")
check(sv.visibleItems.map(\.id) == [textItem.id], "multi-keyword search is AND across source + text")
setQuery("完全不存在的内容")
check(sv.visibleItems.isEmpty, "no-result search yields 0 cards")
check(!sv.emptyState.isHidden, "no-result shows empty state")
let noResultTexts = allStrings(in: sv.emptyState)
check(noResultTexts.contains(where: { $0.contains("未找到") }), "no-result title 未找到")
check(findButton(sv.emptyState, "清除搜索") != nil, "no-result offers 清除搜索 button")
snapshot(shelfViewport(), "shelf-no-result")
findButton(sv.emptyState, "清除搜索")?.performClick(nil)
spin(0.05)
check(sv.query.isEmpty, "清除搜索 resets the query")
check(sv.visibleItems.count == 5, "clearing search restores all 5 cards")

// Keyboard selection + Esc-clears-query (real handleShelfKey wiring)
sv.selectFirst(persist: false)
check(sc.handleShelfKey(keyEvent(124)), "→ handled by shelf key handler")
check(sv.visibleItems.firstIndex(where: { $0.id == sv.selectedID }) == 1, "→ moves selection to index 1")
check(sc.handleShelfKey(keyEvent(123)) && sv.selectedID == sv.visibleItems.first?.id, "← moves back to index 0")
check(sc.handleShelfKey(keyEvent(123)) && sv.selectedID == sv.visibleItems.first?.id, "← clamps at first card (no wrap)")
for _ in 0..<8 { _ = sc.handleShelfKey(keyEvent(124)) }
check(sv.selectedID == sv.visibleItems.last?.id, "→ clamps at last card (no wrap)")
_ = sc.handleShelfKey(keyEvent(125, flags: [.command]))
check(sv.selectedID == sv.visibleItems.last?.id, "⌘↓ selects last card")
_ = sc.handleShelfKey(keyEvent(126, flags: [.command]))
check(sv.selectedID == sv.visibleItems.first?.id, "⌘↑ selects first card")
setQuery("B")
check(sv.query == "B" && sv.visibleItems.count >= 1, "query B yields matching cards")
check(sc.handleShelfKey(keyEvent(53)), "Esc handled while searching")
check(sv.query.isEmpty && sv.visibleItems.count == 5, "Esc with a query clears the query first (shelf stays)")
sv.selectFirst(persist: false)

// --------------------------------------------------------------------------------------------
// 3. Board switching + selection preservation + cycle clamping
// --------------------------------------------------------------------------------------------
print("--- boards: switching & selection ---")
sv.selectItem(linkItem.id, scroll: false, persist: false)
sv.applyBoard(inspiration.id)
check(sv.currentBoard.id == inspiration.id, "applyBoard switches to 灵感")
check(sv.visibleItems.map(\.id) == [textItem.id, linkItem.id, imageItem.id], "灵感 shows its 3 pinned cards in drag order")
check(sv.selectedID == linkItem.id, "selection preserved across board switch when card is still visible")
check(sv.tabViews.first(where: { $0.board.id == inspiration.id })?.isSelectedTab == true, "灵感 tab marked selected")
snapshot(shelfViewport(), "shelf-board")
sv.applyBoard(Board.systemID)
check(sv.selectedID == linkItem.id, "selection preserved switching back to system board")
check(sv.visibleItems.count == 5, "system board restored to 5 cards")

sv.selectFirst(persist: false)

// --------------------------------------------------------------------------------------------
// 4. Drag reorder on custom board + reorderItems persistence
// --------------------------------------------------------------------------------------------
print("--- board: drag reorder persistence ---")
sv.applyBoard(inspiration.id)
check(sv.canDragNow(), "drag allowed on custom board with empty query")
sv.layoutSubtreeIfNeeded()
let cardImage = sv.railView.cardView(for: imageItem.id)!
let cardText = sv.railView.cardView(for: textItem.id)!
let startPoint = windowPoint(of: cardImage)
let dropPoint = windowPoint(of: cardText)
sv.cardMouseDown(cardImage, event: mouseEvent(.leftMouseDown, at: startPoint))
sv.cardMouseDragged(cardImage, event: mouseEvent(.leftMouseDragged, at: dropPoint))
check(sv.railView.insertionX != nil, "dragging shows insertion indicator on the rail")
sv.cardMouseUp(cardImage, event: mouseEvent(.leftMouseUp, at: dropPoint))
let orderAfterDrag = [imageItem.id, textItem.id, linkItem.id]
check(sv.visibleItems.map(\.id) == orderAfterDrag, "dropping the 3rd card on the 1st reorders to [image, text, link]")
check(sv.selectedID == imageItem.id, "dragged card becomes selected after drop")
check(app.toast.lastMessage == "已调整「灵感」中的顺序", "drag reorder shows confirmation toast")
app.toast.hide()
let diskStore = try SQLiteStore(paths: launchOptions.paths)
let diskOrder = try diskStore.items(inBoard: inspiration.id).map(\.id)
diskStore.close()
check(diskOrder == orderAfterDrag, "reorder persisted to SQLite (fresh store connection reads [image, text, link])")
sv.applyBoard(Board.systemID)
sv.applyBoard(inspiration.id)
check(sv.visibleItems.map(\.id) == orderAfterDrag, "reordered sequence survives board switch")
setQuery("合成")
check(!sv.canDragNow(), "drag disabled while a search query is active")
sv.clearQueryAndFocus()
check(sv.canDragNow(), "drag allowed again after clearing query")
sv.applyBoard(Board.systemID)
check(!sv.canDragNow(), "system history board is not draggable")

// --------------------------------------------------------------------------------------------
// 5. Quick Look for all five kinds (+ arrow switching)
// --------------------------------------------------------------------------------------------
print("--- quick look: five kinds ---")
let quickLookNames: [(ClipKind, String)] = [
    (.text, "quicklook-text"), (.link, "quicklook-link"), (.image, "quicklook-image"),
    (.richText, "quicklook-richText"), (.file, "quicklook-file")
]
for (kind, name) in quickLookNames {
    let item = byKind[kind]!
    app.quickLook.open(for: item.id)
    check(app.quickLook.isOpen, "quick look opens for \(kind.rawValue)")
    check(app.quickLook.currentItem?.id == item.id, "quick look shows \(kind.rawValue) card")
    spin(0.08)
    check(app.quickLook.panel.frame.width > 400 && app.quickLook.panel.frame.height > 300, "quick look panel sized for \(kind.rawValue)")
    snapshot(app.quickLook.panel.contentView!, name)
    app.quickLook.dismissForPaste()
    check(!app.quickLook.isOpen, "quick look dismissed after \(kind.rawValue)")
}
app.quickLook.open(for: imageItem.id)
check(app.quickLook.handleKeyDown(keyEvent(124)), "quick look → handled (no paste)")
check(app.quickLook.currentItem?.id == linkItem.id, "quick look → advances to the next card")
check(app.quickLook.handleKeyDown(keyEvent(123)), "quick look ← handled")
check(app.quickLook.currentItem?.id == imageItem.id, "quick look ← returns to the previous card")
app.quickLook.dismissForPaste()

// --------------------------------------------------------------------------------------------
// 6. Context menus (card + board tab)
// --------------------------------------------------------------------------------------------
print("--- menus ---")
let menuPinned = app.makeCardMenu(for: linkItem)
let menuPinnedTitles = menuPinned.items.map(\.title)
check(menuPinnedTitles.first?.hasPrefix("粘贴到 ") == true, "card menu starts with 粘贴到 <app>")
check(menuPinnedTitles.contains("粘贴为纯文本"), "card menu has 粘贴为纯文本")
check(menuPinnedTitles.contains("复制"), "card menu has 复制")
check(menuPinnedTitles.contains("钉起来"), "card menu has 钉起来")
check(menuPinnedTitles.contains("取消钉起"), "pinned card menu includes 取消钉起")
check(menuPinnedTitles.contains("快速查看"), "card menu has 快速查看")
check(menuPinnedTitles.contains("删除"), "card menu has 删除")
let pasteTo = menuPinned.items[0]
check(pasteTo.keyEquivalent == "\r" && pasteTo.keyEquivalentModifierMask.isEmpty, "粘贴到 has bare ↩ key equivalent")
let plainMenu = menuPinned.items.first(where: { $0.title == "粘贴为纯文本" })!
check(plainMenu.keyEquivalent == "\r" && plainMenu.keyEquivalentModifierMask == [.shift], "粘贴为纯文本 uses plain modifier (⇧↩ default)")
let copyMenu = menuPinned.items.first(where: { $0.title == "复制" })!
check(copyMenu.keyEquivalent == "c" && copyMenu.keyEquivalentModifierMask == [.command], "复制 uses ⌘C")
let qlMenu = menuPinned.items.first(where: { $0.title == "快速查看" })!
check(qlMenu.keyEquivalent == " ", "快速查看 uses Space key equivalent")
let delMenu = menuPinned.items.first(where: { $0.title == "删除" })!
check(delMenu.keyEquivalent == "\u{8}", "删除 uses Backspace key equivalent")
let pinSubmenu = menuPinned.items.first(where: { $0.title == "钉起来" })?.submenu
check(pinSubmenu?.items.first(where: { $0.title == "灵感" })?.state == .on, "pin submenu shows checkmark for 灵感")
check(pinSubmenu?.items.last?.title == "创建 Pinboard…", "pin submenu ends with 创建 Pinboard…")
let menuUnpinned = app.makeCardMenu(for: fileItem)
check(!menuUnpinned.items.contains(where: { $0.title == "取消钉起" }), "unpinned card menu omits 取消钉起")
let filePinSub = menuUnpinned.items.first(where: { $0.title == "钉起来" })?.submenu
check(filePinSub?.items.first(where: { $0.title == "灵感" })?.state == .off, "pin submenu unchecked for an unpinned card")

let tabMenu = app.makeBoardTabMenu(for: inspiration)
checkEq(tabMenu.items.map(\.title), ["重命名「灵感」…", "", "删除 Pinboard"], "custom tab menu items are 重命名… / 删除 Pinboard")
let systemBoard = seedBoards.first(where: { $0.isSystem })!
check(!systemBoard.isCustom, "system board is not custom (tab context menu only for custom boards)")

// --------------------------------------------------------------------------------------------
// 7. Pinboard dialog: validation errors stay in dialog, valid create, empty board state
// --------------------------------------------------------------------------------------------
print("--- dialog: create pinboard + validation ---")
let boardsBeforeDialog = try app.store.boards().count
app.openCreatePinboardDialog(pinItemID: nil, shelfAfterCreate: false)
check(app.dialogController.isOpen, "create-Pinboard dialog opens")
spin(0.05)
snapshot(app.dialogController.panel.contentView!, "dialog-pinboard")
let dialogRoot = app.dialogController.panel.contentView!
let nameField = findEditableField(dialogRoot)
check(nameField != nil, "pinboard dialog exposes an editable name field")
let createButton = findButton(dialogRoot, "创建")
check(createButton != nil, "pinboard dialog has 创建 button")

nameField!.stringValue = ""
createButton!.performClick(nil)
spin(0.05)
check(app.dialogController.isOpen, "empty name keeps dialog open")
check(try app.store.boards().count == boardsBeforeDialog, "empty name creates no board")
check(allStrings(in: dialogRoot).contains(where: { $0.contains("请先输入 Pinboard 名称。") }), "empty name error shown inside dialog")
check(nameField!.stringValue.isEmpty || nameField!.stringValue == "", "field keeps input after empty-name error")

nameField!.stringValue = "12345678901234567"
createButton!.performClick(nil)
spin(0.05)
check(app.dialogController.isOpen, "17-char name keeps dialog open")
check(allStrings(in: dialogRoot).contains(where: { $0.contains("名称最多 16 个字。") }), "too-long name error shown inside dialog")
check(nameField!.stringValue == "12345678901234567", "field keeps input after too-long error")

nameField!.stringValue = "灵感"
createButton!.performClick(nil)
spin(0.05)
check(app.dialogController.isOpen, "duplicate name keeps dialog open")
check(allStrings(in: dialogRoot).contains(where: { $0.contains("已存在同名 Pinboard，请换一个名字。") }), "duplicate name error shown inside dialog")
check(try app.store.boards().count == boardsBeforeDialog, "duplicate name creates no board")

nameField!.stringValue = "  工作区  "
createButton!.performClick(nil)
spin(0.08)
check(!app.dialogController.isOpen, "valid name closes dialog")
let workspace = try app.store.boards().first(where: { !$0.isSystem && $0.name == "工作区" })
check(workspace != nil, "board 工作区 created with trimmed name")
check(app.preferences.lastBoardID == workspace!.id, "new board becomes the current board")
check(app.toast.lastMessage?.contains("已创建 Pinboard「工作区」") == true, "create toast shown")
app.toast.hide()
check(sv.currentBoard.id == workspace!.id, "shelf switched to the new empty board")
check(sv.visibleItems.isEmpty && !sv.emptyState.isHidden, "empty board shows empty state")
check(allStrings(in: sv.emptyState).contains(where: { $0.contains("记事板是空的") }), "empty board title 记事板是空的")
let backButton = findButton(sv.emptyState, "返回剪贴板历史")
check(backButton != nil, "empty board offers 返回剪贴板历史 button")
snapshot(shelfViewport(), "shelf-empty-board")
backButton?.performClick(nil)
spin(0.05)
check(sv.currentBoard.id == Board.systemID && sv.visibleItems.count == 5, "返回剪贴板历史 returns to the system board")

// --------------------------------------------------------------------------------------------
// 8. Rename board + colour via tab menu action; create-with-pin (AC-31); delete board confirm (AC-33)
// --------------------------------------------------------------------------------------------
print("--- board: rename/recolour via menu + create-with-pin + delete confirm ---")
let workspaceMenu = app.makeBoardTabMenu(for: workspace!)
check(invokeMenuAction(workspaceMenu.items.first), "重命名 tab menu action dispatched")
check(waitUntil { app.dialogController.isOpen }, "rename dialog opens from tab menu")
spin(0.05)
snapshot(app.dialogController.panel.contentView!, "dialog-rename")
let renameRoot = app.dialogController.panel.contentView!
check(allStrings(in: renameRoot).contains(where: { $0.contains("重命名 Pinboard") }), "rename dialog title shown")
let renameField = findEditableField(renameRoot)
check(renameField?.stringValue == "工作区", "rename dialog prefills current name")
let swatches = subviewsNamed(renameRoot, containing: "SwatchView")
check(swatches.count == 6, "rename dialog renders 6 colour swatches (got \(swatches.count))")
let newColorHex = BoardColors.palette[4].hex
swatches[4].mouseDown(with: mouseEvent(.leftMouseDown, at: .zero))
spin(0.03)
renameField!.stringValue = "项目 A"
findButton(renameRoot, "保存")?.performClick(nil)
spin(0.08)
check(!app.dialogController.isOpen, "rename dialog closes on 保存")
let renamed = try app.store.board(id: workspace!.id)
check(renamed?.name == "项目 A", "board renamed to 项目 A")
check(renamed?.colorHex == newColorHex, "board colour changed to palette[4] (\(newColorHex))")
check(try app.store.boards().contains(where: { $0.id == workspace!.id }), "renamed board still exists")

// Right-click menu「创建 Pinboard…」on the file card → creates board AND pins the card (AC-31)
sv.applyBoard(Board.systemID)
let fileMenu = app.makeCardMenu(for: fileItem)
let filePinMenu = fileMenu.items.first(where: { $0.title == "钉起来" })?.submenu
let createFromCard = filePinMenu?.items.first(where: { $0.title == "创建 Pinboard…" })
check(invokeMenuAction(createFromCard), "创建 Pinboard… card menu action dispatched")
check(waitUntil { app.dialogController.isOpen }, "create-with-pin dialog opens")
spin(0.05)
let pinDialogRoot = app.dialogController.panel.contentView!
findEditableField(pinDialogRoot)!.stringValue = "临时板"
findButton(pinDialogRoot, "创建")?.performClick(nil)
spin(0.10)
check(!app.dialogController.isOpen, "create-with-pin dialog closes")
let tempBoard = try app.store.boards().first(where: { !$0.isSystem && $0.name == "临时板" })
check(tempBoard != nil, "board 临时板 created from card menu")
check(try app.store.pinnedBoardIDs(forItem: fileItem.id).contains(tempBoard!.id), "card pinned to the newly created board")
check(app.toast.lastMessage == "已创建并钉到「临时板」", "create-and-pin toast text matches AC-31")
app.toast.hide()
check(sv.currentBoard.id == tempBoard!.id, "shelf switched into 临时板")
check(sv.visibleItems.map(\.id) == [fileItem.id], "临时板 shows the pinned file card")

// Pin submenu toggles checkmarks + 取消钉起 clears all pins for that card
let tempCardMenu = app.makeCardMenu(for: fresh(fileItem))
check(tempCardMenu.items.contains(where: { $0.title == "取消钉起" }), "newly pinned card menu shows 取消钉起")
let tempPinSub = tempCardMenu.items.first(where: { $0.title == "钉起来" })?.submenu
let pinToInspiration = tempPinSub?.items.first(where: { $0.title == "灵感" })
check(pinToInspiration?.state == .off, "灵感 checkmark off before toggling")
check(invokeMenuAction(pinToInspiration), "pin submenu 灵感 action dispatched")
spin(0.05)
check(try app.store.pinnedBoardIDs(forItem: fileItem.id).contains(inspiration.id), "toggling 灵感 checkmark pins the card to 灵感 as well")
check(try app.store.pinnedBoardIDs(forItem: fileItem.id).contains(tempBoard!.id), "card remains pinned to 临时板 (multi-board pin)")
let afterPinMenu = app.makeCardMenu(for: fresh(fileItem))
check(afterPinMenu.items.first(where: { $0.title == "钉起来" })?.submenu?.items.first(where: { $0.title == "灵感" })?.state == .on, "灵感 checkmark now on")
check(invokeMenuAction(afterPinMenu.items.first(where: { $0.title == "钉起来" })?.submenu?.items.first(where: { $0.title == "灵感" })), "toggling 灵感 again dispatches")
spin(0.05)
check(!(try app.store.pinnedBoardIDs(forItem: fileItem.id).contains(inspiration.id)), "second toggle unpins only from 灵感")
check(try app.store.pinnedBoardIDs(forItem: fileItem.id) == [tempBoard!.id], "pin to 临时板 kept after unpinning 灵感")
let beforeUnpinAll = app.makeCardMenu(for: fresh(fileItem))
check(invokeMenuAction(beforeUnpinAll.items.first(where: { $0.title == "取消钉起" })), "取消钉起 action dispatched")
spin(0.05)
check(try app.store.pinnedBoardIDs(forItem: fileItem.id).isEmpty, "取消钉起 removes all pins for the card")
// Re-pin to 临时板 so deleting that board tests unpin-on-delete while the history card remains.
let repinMenu = app.makeCardMenu(for: fresh(fileItem))
check(invokeMenuAction(repinMenu.items.first(where: { $0.title == "钉起来" })?.submenu?.items.first(where: { $0.title == "临时板" })), "re-pin file card to 临时板")
spin(0.05)
check(try app.store.pinnedBoardIDs(forItem: fileItem.id) == [tempBoard!.id], "file card pinned only to 临时板 before board deletion")

// Delete 临时板 from its tab menu: cancel first, then confirm
let itemCountBeforeBoardDelete = try app.store.itemCount()
let tempTabMenu = app.makeBoardTabMenu(for: tempBoard!)
check(invokeMenuAction(tempTabMenu.items.last), "删除 Pinboard tab menu action dispatched")
check(waitUntil { app.dialogController.isOpen }, "delete-board confirmation dialog opens")
spin(0.05)
let confirmBoardRoot = app.dialogController.panel.contentView!
let confirmBoardTexts = allStrings(in: confirmBoardRoot)
check(confirmBoardTexts.contains(where: { $0.contains("删除 Pinboard「临时板」？") }), "confirm dialog title names 临时板")
check(confirmBoardTexts.contains(where: { $0.contains("历史卡片本身不会被删除") }), "confirm dialog explains history cards are kept")
snapshot(app.dialogController.panel.contentView!, "dialog-confirm-delete-board")
findButton(confirmBoardRoot, "取消")?.performClick(nil)
spin(0.08)
check(!app.dialogController.isOpen, "cancel closes the delete-board dialog")
check(try app.store.boards().contains(where: { $0.id == tempBoard!.id }), "cancel keeps 临时板")
check(try app.store.pinnedBoardIDs(forItem: fileItem.id).contains(tempBoard!.id), "cancel keeps the pin")

check(invokeMenuAction(app.makeBoardTabMenu(for: tempBoard!).items.last), "删除 Pinboard dispatched again")
check(waitUntil { app.dialogController.isOpen }, "delete-board confirmation dialog reopens")
spin(0.05)
findButton(app.dialogController.panel.contentView!, "删除 Pinboard")?.performClick(nil)
spin(0.10)
check(!app.dialogController.isOpen, "confirm closes delete-board dialog")
check(!(try app.store.boards().contains(where: { $0.id == tempBoard!.id })), "临时板 deleted after confirm")
check(try app.store.itemCount() == itemCountBeforeBoardDelete, "deleting a board does not delete history cards")
check((try? app.store.item(id: fileItem.id)) != nil, "file history card still exists after board deletion")
check(try app.store.pinnedBoardIDs(forItem: fileItem.id).isEmpty, "card pinned only to the deleted board becomes unpinned")
check(try app.store.pinnedBoardIDs(forItem: linkItem.id) == [inspiration.id], "other boards' pins unaffected by board deletion")
check(app.preferences.lastBoardID == Board.systemID && sv.currentBoard.id == Board.systemID, "deleting the current board falls back to system history")
check(sv.visibleItems.count == 5, "system history still shows 5 cards after board deletion")

// --------------------------------------------------------------------------------------------
// 9. Delete + undo via card menu action, toast undo button; custom-board removal + undo
// --------------------------------------------------------------------------------------------
print("--- delete & undo ---")
sv.applyBoard(Board.systemID)
sv.selectItem(linkItem.id, scroll: false, persist: true)
let deleteMenu = app.makeCardMenu(for: linkItem)
check(invokeMenuAction(deleteMenu.items.first(where: { $0.title == "删除" })), "card menu 删除 action dispatched")
check((try? app.store.item(id: linkItem.id)) == nil, "delete removes the SQLite row immediately")
check(try app.store.itemCount() == 4, "item count drops to 4 after delete")
check(app.preferences.selectedItemID == textItem.id, "selection moves to the neighbour card after delete")
check(app.canUndo, "undo window is open")
check(app.toast.lastMessage?.hasPrefix("已删除「") == true, "delete toast text starts 已删除")
check(app.toast.lastActionLabel == "撤销", "delete toast exposes 撤销 action")
check(app.toast.isVisible, "delete toast is visible")
spin(0.05)
let toastRoot = app.toast.panelWindow?.contentView
check(toastRoot != nil && findButton(toastRoot!, "撤销") != nil, "toast renders a 撤销 button")
snapshot(toastRoot!, "toast-undo")
findButton(toastRoot!, "撤销")?.performClick(nil)
spin(0.08)
check(!app.canUndo, "undo consumed the pending action")
check((try? app.store.item(id: linkItem.id)) != nil, "undo restores the deleted card")
check(try app.store.pinnedBoardIDs(forItem: linkItem.id) == [inspiration.id], "undo restores the pin to 灵感")
check(try app.store.items(inBoard: inspiration.id).map(\.id) == orderAfterDrag, "undo restores the original position inside 灵感")
check(sv.selectedID == linkItem.id, "undo restores selection to the restored card")
check(app.toast.lastMessage == "已撤销", "undo shows 已撤销 toast")
check(try app.store.itemCount() == 5, "item count back to 5 after undo")
app.toast.hide()

// Custom-board delete = remove from board only; undo restores pin and position
sv.applyBoard(inspiration.id)
check(sv.visibleItems.map(\.id) == orderAfterDrag, "灵感 board order after undo is [image, text, link]")
sv.selectItem(textItem.id, scroll: false, persist: true)
let boardDeleteMenu = app.makeCardMenu(for: textItem)
check(invokeMenuAction(boardDeleteMenu.items.first(where: { $0.title == "删除" })), "card menu 删除 dispatched inside 灵感")
check(try app.store.itemCount() == 5, "deleting from a custom board keeps the history card")
check((try? app.store.item(id: textItem.id)) != nil, "history row still exists after board removal")
check(!(try app.store.pinnedBoardIDs(forItem: textItem.id)).contains(inspiration.id), "card unpinned from 灵感")
check(try app.store.pinnedBoardIDs(forItem: textItem.id).isEmpty, "no other pins remain (取消钉起 semantics for single-board card)")
check(app.toast.lastMessage?.contains("已从「灵感」移除") == true, "board removal toast names the board")
check(app.toast.lastActionLabel == "撤销", "board removal toast exposes 撤销")
check(sv.visibleItems.map(\.id) == [imageItem.id, linkItem.id], "board view drops the removed card immediately")
app.performUndo()
spin(0.05)
check(try app.store.pinnedBoardIDs(forItem: textItem.id) == [inspiration.id], "undo restores pin to 灵感")
check(try app.store.items(inBoard: inspiration.id).map(\.id) == orderAfterDrag, "undo restores original board position")
check(sv.visibleItems.map(\.id) == orderAfterDrag && sv.selectedID == textItem.id, "board view and selection restored after undo")
app.toast.hide()
sv.applyBoard(Board.systemID)

// Keyboard delete (Backspace) + ⌘Z undo (real key handler wiring)
sv.selectFirst(persist: false)
let keyboardDeleteID = sv.selectedID!
let countBeforeKeyDelete = try app.store.itemCount()
check(sc.handleShelfKey(keyEvent(51)), "Backspace handled when query is empty")
check(try app.store.itemCount() == countBeforeKeyDelete - 1 && app.canUndo, "Backspace deletes selected card and arms undo")
app.toast.hide()
check(sc.handleShelfKey(keyEvent(6, flags: [.command])), "⌘Z handled while undo is armed")
check(try app.store.itemCount() == countBeforeKeyDelete, "⌘Z restores the deleted card")
check((try? app.store.item(id: keyboardDeleteID)) != nil && sv.visibleItems.contains(where: { $0.id == keyboardDeleteID }), "restored card visible on the shelf")
app.toast.hide()

// --------------------------------------------------------------------------------------------
// 10. Paste / copy fallback paths via isolated named pasteboard (never .general)
// --------------------------------------------------------------------------------------------
print("--- paste/copy fallback on isolated test pasteboard ---")
if let testPasteboardName {
    let testPB = NSPasteboard(name: NSPasteboard.Name(testPasteboardName))
    testPB.clearContents()
    let countBeforePaste = try app.store.itemCount()
    let copyPrefix = "已复制到剪贴板"
    if app.services.automation.accessibilityStatus == .denied {
        app.updatePreferences { $0.directPaste = true; $0.alwaysPlainText = false }
        app.paste(item: textItem, plain: false)
        spin(0.08)
        check(app.toast.lastMessage?.hasPrefix(copyPrefix) == true, "Direct Paste on + no Accessibility degrades to copy toast")
        check(app.toast.lastDetail?.contains("直接粘贴需要「") == true, "degraded toast explains missing Accessibility permission")
        check(app.toast.lastSettingsLabel == "打开系统设置", "degraded toast offers 打开系统设置 action")
        let copiedString = testPB.string(forType: .string)
        check(copiedString == textItem.plainText, "degraded paste wrote the card text to the isolated pasteboard")
        check(testPB.types?.contains(PasteboardMarkers.ownWrite) == true, "own-write marker present on the isolated pasteboard (loop prevention)")
        let fallbackRoot = app.toast.panelWindow?.contentView
        check(fallbackRoot != nil && findButton(fallbackRoot!, "打开系统设置") != nil, "toast renders 打开系统设置 button")
        snapshot(fallbackRoot!, "toast-copy-fallback")
        app.toast.hide()
    } else {
        print("note: Accessibility already granted in this environment; skipping the denied-degrade paste assertion")
    }
    check(try app.store.itemCount() == countBeforePaste, "paste/copy does not create duplicate history cards")

    // Direct Paste off → copy only, no settings button
    app.updatePreferences { $0.directPaste = false; $0.alwaysPlainText = false }
    testPB.clearContents()
    app.paste(item: linkItem, plain: false)
    spin(0.08)
    check(app.toast.lastMessage?.hasPrefix(copyPrefix) == true, "Direct Paste off shows copy-to-clipboard toast")
    check(app.toast.lastSettingsLabel == nil, "Direct Paste off toast has no 打开系统设置 button")
    check(testPB.string(forType: .string) == linkItem.plainText, "Direct Paste off copies the link card text to the isolated pasteboard")
    app.toast.hide()

    // Plain-text paste variant (⇧↩ / plain:true) on rich text writes only plain text
    testPB.clearContents()
    app.paste(item: rtfItem, plain: true)
    spin(0.08)
    check(testPB.string(forType: .string) == rtfItem.plainText, "plain-text paste writes the rich text's plain representation")
    check(testPB.types?.contains(.rtf) != true, "plain-text paste does not write public.rtf")
    check(testPB.types?.contains(PasteboardMarkers.ownWrite) == true, "plain-text paste still marks own write")
    app.toast.hide()

    // alwaysPlainText + image keeps image bytes and shows the honest notice (UD-4 / AC-25)
    app.updatePreferences { $0.directPaste = false; $0.alwaysPlainText = true }
    testPB.clearContents()
    app.paste(item: imageItem, plain: false)
    spin(0.08)
    let pngType = NSPasteboard.PasteboardType("public.png")
    check(testPB.data(forType: pngType) == app.store.attachmentData(for: imageItem), "alwaysPlainText + image pastes the original PNG bytes")
    check(app.toast.lastDetail?.contains("图片无纯文本形式，已复制原图") == true, "alwaysPlainText + image toast explains image is pasted as-is")
    app.toast.hide()
    app.updatePreferences { $0.directPaste = true; $0.alwaysPlainText = false }

    testPB.clearContents()
    testPB.releaseGlobally()
} else {
    print("note: CLIPORA_TEST_PASTEBOARD not set; paste/copy checks skipped (scripts/ui-check.sh always sets it)")
}

// --------------------------------------------------------------------------------------------
// 11. Preferences: three pages, retention rules panel, preview/confirm, clear keeps pinned
// --------------------------------------------------------------------------------------------
print("--- preferences: three pages ---")
checkEq(PrefsTab.allCases.map(\.title), ["通用", "历史记录", "隐私"], "exactly three preference tabs — no sync page")
check(!PrefsTab.allCases.contains(where: { $0.title.contains("同步") }), "no sync tab exists")

app.preferencesController.show(tab: .general)
spin(0.35)
check(app.preferencesController.isVisible, "general page visible")
let generalRoot = app.preferencesController.window.contentView!
var generalTexts = allStrings(in: generalRoot)
check(generalTexts.contains(where: { $0.contains("直接粘贴") }), "general page has 直接粘贴")
check(generalTexts.contains(where: { $0.contains("始终粘贴为纯文本") }), "general page has 始终粘贴为纯文本")
check(generalTexts.contains(where: { $0.contains("登录时启动") }), "general page has launch-at-login checkbox")
check(generalTexts.contains(where: { $0.contains("显示菜单栏图标") }), "general page has menu-bar icon checkbox")
check(!generalTexts.contains(where: { $0.contains("音效") }), "general page has no sound setting")
check(generalTexts.contains(where: { $0.contains("显示 Clipora") }), "general page has the shortcut recorder")
check(hasForbiddenStrings(generalTexts) == nil, "general page has no legacy copy")
snapshot(generalRoot, "prefs-general")

if let plainCheck = findCheckbox(generalRoot, "始终粘贴为纯文本") {
    plainCheck.performClick(nil)
    spin(0.08)
    check(app.preferences.alwaysPlainText == true, "始终粘贴为纯文本 toggles on")
    check((try? app.store.loadPreferences().alwaysPlainText) == true, "alwaysPlainText persisted to SQLite")
    plainCheck.performClick(nil)
    spin(0.08)
    check(app.preferences.alwaysPlainText == false, "始终粘贴为纯文本 toggles off")
} else { check(false, "始终粘贴为纯文本 checkbox missing") }
if let directCheck = findCheckbox(generalRoot, "直接粘贴") {
    directCheck.performClick(nil)
    spin(0.08)
    check(app.preferences.directPaste == false, "Direct Paste checkbox toggles off")
    check((try? app.store.loadPreferences().directPaste) == false, "directPaste persisted to SQLite")
    directCheck.performClick(nil)
    spin(0.08)
    check(app.preferences.directPaste == true, "Direct Paste checkbox toggles back on")
} else { check(false, "Direct Paste checkbox missing") }
if let barCheck = findCheckbox(generalRoot, "显示菜单栏图标") {
    barCheck.performClick(nil)
    spin(0.08)
    check(app.preferences.showMenuBarIcon == false && app.statusItem == nil, "menu-bar checkbox off hides status item immediately")
    barCheck.performClick(nil)
    spin(0.08)
    check(app.preferences.showMenuBarIcon == true && app.statusItem != nil, "menu-bar checkbox on restores status item immediately")
} else { check(false, "menu bar checkbox missing") }

// Retention rules panel (RETENTION_SPEC §4.2 / §7.4)
app.preferencesController.show(tab: .history)
spin(0.35)
let historyRoot = app.preferencesController.window.contentView!
var historyTexts = allStrings(in: historyRoot)
check(historyTexts.contains("保留时间") && historyTexts.contains("存储上限"), "history page shows both limits")
check(historyTexts.contains("清除历史…"), "history page has clear-history button")
check(historyTexts.contains(where: { $0.contains("钉起的内容始终保留") }), "history page says pinned items are kept")
let usageAtStart = try app.store.diskUsage().totalBytes
check(historyTexts.contains("\(Preferences.formatBytes(usageAtStart)) / 2 GB · 共 5 条，钉起 3 条"), "history page status line shows live usage, total 5, pinned 3")
check(!historyTexts.contains(where: { $0.contains("已超出上限") }), "no red over-limit warning while well under quota")
check(!historyTexts.contains(where: { $0.contains("新的保留规则尚未启用") }), "no deferred banner in active state")
guard let retentionPanel = app.preferencesController.retentionPanel else {
    check(false, "retention panel missing on history page")
    exit(1)
}
checkEq(retentionPanel.daysPicker.itemTitles, ["7 天", "30 天", "90 天", "1 年", "自定义"], "retention day presets")
checkEq(retentionPanel.quotaPicker.itemTitles, ["1 GB", "2 GB", "5 GB", "10 GB", "自定义"], "disk quota presets")
check(retentionPanel.daysPicker.indexOfSelectedItem == 1, "days popup selects 30 天 by default")
check(retentionPanel.quotaPicker.indexOfSelectedItem == 1, "quota popup selects 2 GB by default")
check(retentionPanel.daysCustomRow.isHidden && retentionPanel.quotaCustomRow.isHidden, "custom input rows hidden for preset defaults")
check(retentionPanel.daysCustomField.placeholderString == "1–3650", "custom days placeholder 1–3650")
check(retentionPanel.quotaCustomField.placeholderString == "1–102400", "custom quota placeholder 1–102400")
check(findSlider(historyRoot) == nil, "history page has no slider control (legacy slider removed)")
check(hasForbiddenStrings(historyTexts) == nil, "history page has no 容量/条数/无限/保存全部 legacy copy")
snapshot(retentionPanel, "prefs-retention")

// Custom input validation (AC-R3): inline red error, no pref change, no dialog, no Toast.
app.toast.hide()
let tokenBeforeValidation = app.toast.currentToken
for bad in ["abc", "0", "3651", "1.5"] {
    app.preferencesController.applyCustomRetentionDays(bad)
    check(app.preferences.retentionDays == 30, "invalid custom days '\(bad)' keeps retentionDays 30")
    check(!app.dialogController.isOpen, "invalid custom days '\(bad)' shows no confirmation dialog")
}
check(allStrings(in: historyRoot).contains(where: { $0.contains("请输入 1–3650 之间的整数。") }), "invalid custom days shows inline error 请输入 1–3650 之间的整数。")
for bad in ["abc", "0", "102401"] {
    app.preferencesController.applyCustomDiskQuotaMB(bad)
    check(app.preferences.diskQuotaMB == 2048, "invalid custom quota '\(bad)' keeps diskQuotaMB 2048")
    check(!app.dialogController.isOpen, "invalid custom quota '\(bad)' shows no confirmation dialog")
}
check(allStrings(in: historyRoot).contains(where: { $0.contains("请输入 1–102400 之间的整数（MB）。") }), "invalid custom quota shows inline error 请输入 1–102400 之间的整数（MB）。")
check(app.toast.currentToken == tokenBeforeValidation, "invalid custom input shows no Toast")
check(try app.store.itemCount() == 5, "invalid custom input deletes nothing")

// Clear inline validation errors first (choosing the saved preset is a no-op refresh).
selectSegment(retentionPanel.daysPicker, index: 1)
spin(0.08)
check(!allStrings(in: historyRoot).contains(where: { $0.contains("请输入 1–3650 之间的整数。") || $0.contains("请输入 1–102400 之间的整数（MB）。") }), "inline validation errors clear after a valid/no-op refresh")
// 自定义… reveals the custom input row; the window grows with no overlap/crop (D-10).
check(historyRoot.subviews.allSatisfy { !($0 is NSScrollView) }, "history page does not scroll")
let pageHeightPreset = historyRoot.frame.height
selectSegment(retentionPanel.daysPicker, index: RetentionPanelView.dayPresets.count)
spin(0.08)
check(!retentionPanel.daysCustomRow.isHidden, "selecting 自定义… reveals the custom days input")
check(findButton(retentionPanel, "应用") != nil, "custom days row offers 应用 button")
let pageHeightDaysCustom = historyRoot.frame.height
check(pageHeightDaysCustom > pageHeightPreset + 10, "revealing the custom days row grows the page height (\(Int(pageHeightPreset)) -> \(Int(pageHeightDaysCustom)))")
snapshot(retentionPanel, "prefs-retention-custom")
selectSegment(retentionPanel.daysPicker, index: 1)
spin(0.1)
check(retentionPanel.daysCustomRow.isHidden, "choosing a preset hides the custom days row again")
check(!app.dialogController.isOpen, "choosing the already-saved preset 30 天 is a no-op (no dialog)")
let pageHeightBack = historyRoot.frame.height
check(abs(pageHeightBack - pageHeightPreset) < 2, "page height returns after hiding the custom days row (\(Int(pageHeightBack)) vs \(Int(pageHeightPreset)))")

selectSegment(retentionPanel.quotaPicker, index: RetentionPanelView.quotaPresets.count)
spin(0.08)
check(!retentionPanel.quotaCustomRow.isHidden, "selecting 自定义… reveals the custom quota input")
let pageHeightQuotaCustom = historyRoot.frame.height
check(pageHeightQuotaCustom > pageHeightBack + 10, "revealing the custom quota row grows the page height (\(Int(pageHeightBack)) -> \(Int(pageHeightQuotaCustom)))")
selectSegment(retentionPanel.quotaPicker, index: 1)
spin(0.1)
check(retentionPanel.quotaCustomRow.isHidden, "choosing a preset hides the custom quota row again")
check(abs((historyRoot.frame.height) - pageHeightPreset) < 2, "page height returns after hiding the custom quota row")

// Custom valid inputs → immediate apply (no deletions), dynamic help + Toast (AC-R22).
app.preferencesController.applyCustomRetentionDays("45")
spin(0.06)
check(!app.dialogController.isOpen, "custom 45 days with nothing to delete applies without confirmation")
check(app.preferences.retentionDays == 45 && (try? app.store.loadPreferences().retentionDays) == 45, "custom 45 days persisted to SQLite")
check(retentionPanel.daysPicker.indexOfSelectedItem == RetentionPanelView.dayPresets.count && !retentionPanel.daysCustomRow.isHidden, "custom saved value shows 自定义… with input row")
check(retentionPanel.daysCustomField.stringValue == "45", "custom days field shows saved value 45")
check(app.toast.lastMessage == "已更新保留规则：保留 45 天，磁盘上限 2 GB", "custom 45 days shows 已更新保留规则 Toast")
app.toast.hide()
selectSegment(retentionPanel.daysPicker, index: 1)
spin(0.1)
check(app.preferences.retentionDays == 30 && (try? app.store.loadPreferences().retentionDays) == 30, "preset 30 天 restored and persisted")
check(!app.dialogController.isOpen && retentionPanel.daysCustomRow.isHidden, "preset 30 天 applies directly and hides custom row")
check(app.toast.lastMessage == "已更新保留规则：保留 30 天，磁盘上限 2 GB", "preset 30 天 shows updated rules Toast")
app.toast.hide()

for (mb, formatted) in [("1536", "1.5 GB"), ("500", "500 MB"), ("1024", "1 GB"), ("102400", "100 GB")] {
    app.preferencesController.applyCustomDiskQuotaMB(mb)
    spin(0.05)
    check(!app.dialogController.isOpen, "custom quota \(mb) MB applies without confirmation")
    check(app.preferences.diskQuotaMB == Int(mb)!, "custom quota \(mb) MB persisted in memory")
    check(allStrings(in: historyRoot).contains(where: { $0.contains(" / \(formatted) · ") }), "usage line shows \(formatted)")
    check(app.toast.lastMessage == "已更新保留规则：保留 30 天，磁盘上限 \(formatted)", "quota \(mb) MB Toast reports \(formatted)")
    app.toast.hide()
}
selectSegment(retentionPanel.quotaPicker, index: 1)
spin(0.1)
check(app.preferences.diskQuotaMB == 2048 && !app.dialogController.isOpen, "preset 2 GB restored without confirmation")
check(app.toast.lastMessage == "已更新保留规则：保留 30 天，磁盘上限 2 GB", "restoring 2 GB shows updated rules Toast")
app.toast.hide()

// --- Lowering the disk quota → preview confirmation → cancel / confirm (AC-R21) ---
let retentionPaths = app.store.paths
let epochNow = Date().timeIntervalSince1970
let quotaCardA = try app.store.save(retentionImageClip("下调上限大卡一", payloadBytes: 600 * 1024, index: 21))
let quotaCardB = try app.store.save(retentionImageClip("下调上限大卡二", payloadBytes: 600 * 1024, index: 22))
setItemCreatedAt(retentionPaths, id: quotaCardA.item.id, epoch: epochNow - 600)
setItemCreatedAt(retentionPaths, id: quotaCardB.item.id, epoch: epochNow - 590)
checkpointRaw(retentionPaths)
check(try app.store.itemCount() == 7, "quota test: 2 large unpinned cards saved (5 -> 7)")
app.preferencesController.refreshAll()
spin(0.05)
let attachmentsBeforeQuota = attachmentFiles(app).count
check(attachmentsBeforeQuota == 4, "quota test: 4 attachment files before lowering (2 seeded + 2 large)")
app.toast.hide()
let tokenBeforeQuotaDialog = app.toast.currentToken
app.preferencesController.applyDiskQuotaMB(1)
check(waitUntil { app.dialogController.isOpen }, "lowering quota to 1 MB opens the confirmation dialog")
spin(0.05)
let quotaRoot = app.dialogController.panel.contentView!
let quotaTexts = allStrings(in: quotaRoot)
check(quotaTexts.contains(where: { $0.contains("应用新的保留规则？") }), "quota dialog title 应用新的保留规则？")
check(quotaTexts.contains(where: { $0.contains("按新设置将删除 1 条未钉起的旧记录，保留 6 条（其中 3 条钉起），预计释放 ") }), "quota dialog previews N=1 deleted / M=6 kept / K=3 pinned")
check(quotaTexts.contains(where: { $0.contains("当前占用 ") }) && quotaTexts.contains(where: { $0.contains("共 7 条。") }), "quota dialog shows current usage and total 7")
check(quotaTexts.contains(where: { $0.contains("磁盘上限：2 GB → 1 MB") }), "quota dialog lists only the changed 磁盘上限: 2 GB → 1 MB")
check(!quotaTexts.contains(where: { $0.contains("保留天数：") }), "quota dialog omits unchanged 保留天数")
check(findButton(quotaRoot, "清理并应用") != nil, "quota dialog primary button 清理并应用 (danger)")
check(findButton(quotaRoot, "取消") != nil, "quota dialog secondary button 取消")
snapshot(app.dialogController.panel.contentView!, "dialog-retention-lower-quota")
findButton(quotaRoot, "取消")?.performClick(nil)
spin(0.15)
check(!app.dialogController.isOpen, "cancel closes the quota confirmation dialog")
check(app.preferences.diskQuotaMB == 2048 && (try? app.store.loadPreferences().diskQuotaMB) == 2048, "cancel keeps diskQuotaMB at 2048 in memory and SQLite")
check(try app.store.itemCount() == 7, "cancel keeps all 7 cards")
check(attachmentFiles(app).count == attachmentsBeforeQuota, "cancel keeps all attachment files")
check(app.toast.currentToken == tokenBeforeQuotaDialog, "cancel shows no Toast")
check(retentionPanel.quotaPicker.indexOfSelectedItem == 1, "cancel resets quota popup to the saved value 2 GB")

app.preferencesController.applyDiskQuotaMB(1)
check(waitUntil { app.dialogController.isOpen }, "quota confirmation dialog opens again")
spin(0.05)
let tokenBeforeQuotaApply = app.toast.currentToken
findButton(app.dialogController.panel.contentView!, "清理并应用")?.performClick(nil)
spin(0.2)
check(!app.dialogController.isOpen, "清理并应用 closes the quota confirmation dialog")
check(app.preferences.diskQuotaMB == 1 && (try? app.store.loadPreferences().diskQuotaMB) == 1, "confirm persists diskQuotaMB=1 in memory and SQLite")
check(try app.store.itemCount() == 6, "confirm deletes the oldest unpinned large card (7 -> 6)")
check((try? app.store.item(id: quotaCardA.item.id)) == nil, "oldest unpinned large card deleted by quota lowering")
check((try? app.store.item(id: quotaCardB.item.id)) != nil, "newer large card kept")
check(try app.store.pinnedCount() == 3 && (try? app.store.item(id: textItem.id)) != nil && (try? app.store.item(id: linkItem.id)) != nil && (try? app.store.item(id: imageItem.id)) != nil, "all 3 pinned cards survive quota lowering")
let usageAfterQuota = try app.store.diskUsage().totalBytes
check(usageAfterQuota <= Int64(1) * Preferences.bytesPerMB, "measured usage converges to <= 1 MB after quota lowering")
check(attachmentFiles(app).count == 3, "deleted large card attachment removed; 3 attachments remain")
if let deletedAtt = quotaCardA.item.attachmentFile {
    check(!FileManager.default.fileExists(atPath: retentionPaths.attachmentsDirectory.appendingPathComponent(deletedAtt).path), "deleted large card attachment file gone from disk")
}
check(app.toast.currentToken > tokenBeforeQuotaApply, "confirm shows applied retention Toast")
check(app.toast.lastMessage?.hasPrefix("已应用保留规则：删除了 1 条未钉起记录，释放 ") == true, "applied Toast reports deleted count and freed bytes")
check(app.toast.lastDetail == "保留 30 天，磁盘上限 1 MB", "applied Toast detail keeps limits 保留 30 天，磁盘上限 1 MB")
app.toast.hide()
historyTexts = allStrings(in: historyRoot)
check(historyTexts.contains(where: { $0.contains("\(Preferences.formatBytes(usageAfterQuota)) / 1 MB · 共 6 条，钉起 3 条") }), "status line refreshes after quota cleanup")

// Raising quota back to 2 GB applies immediately with no confirmation.
selectSegment(retentionPanel.quotaPicker, index: 1)
spin(0.1)
check(!app.dialogController.isOpen, "raising quota back to 2 GB requires no confirmation")
check(app.preferences.diskQuotaMB == 2048 && (try? app.store.loadPreferences().diskQuotaMB) == 2048, "quota raised to 2048 and persisted")
check(try app.store.itemCount() == 6, "raising quota deletes nothing")
check(app.toast.lastMessage == "已更新保留规则：保留 30 天，磁盘上限 2 GB", "raising quota shows 已更新保留规则 Toast")
app.toast.hide()

// --- Lowering retention days → preview confirmation → cancel / confirm (AC-R20) ---
setItemCreatedAt(retentionPaths, id: rtfItem.id, epoch: epochNow - 10 * 86400)
setItemCreatedAt(retentionPaths, id: quotaCardB.item.id, epoch: epochNow - 10 * 86400 - 10)
setItemCreatedAt(retentionPaths, id: textItem.id, epoch: epochNow - 11 * 86400)
setItemCreatedAt(retentionPaths, id: linkItem.id, epoch: epochNow - 12 * 86400)
checkpointRaw(retentionPaths)
app.preferencesController.refreshAll()
spin(0.05)
app.toast.hide()
let tokenBeforeDaysDialog = app.toast.currentToken
app.preferencesController.applyRetentionDays(7)
check(waitUntil { app.dialogController.isOpen }, "lowering days to 7 opens the confirmation dialog")
spin(0.05)
let daysRoot = app.dialogController.panel.contentView!
let daysTexts = allStrings(in: daysRoot)
check(daysTexts.contains(where: { $0.contains("应用新的保留规则？") }), "days dialog title 应用新的保留规则？")
check(daysTexts.contains(where: { $0.contains("按新设置将删除 2 条未钉起的旧记录，保留 4 条（其中 3 条钉起），预计释放 ") }), "days dialog previews N=2 deleted / M=4 kept / K=3 pinned")
check(daysTexts.contains(where: { $0.contains("保留天数：30 天 → 7 天") }), "days dialog lists 保留天数: 30 天 → 7 天")
check(!daysTexts.contains(where: { $0.contains("磁盘上限：") }), "days dialog omits unchanged 磁盘上限")
check(findButton(daysRoot, "清理并应用") != nil && findButton(daysRoot, "取消") != nil, "days dialog buttons 清理并应用 / 取消")
snapshot(app.dialogController.panel.contentView!, "dialog-retention-lower-days")
findButton(daysRoot, "取消")?.performClick(nil)
spin(0.15)
check(!app.dialogController.isOpen, "cancel closes the days confirmation dialog")
check(app.preferences.retentionDays == 30 && (try? app.store.loadPreferences().retentionDays) == 30, "cancel keeps retentionDays 30 in memory and SQLite")
check(try app.store.itemCount() == 6, "cancel keeps all 6 cards")
check(attachmentFiles(app).count == 3, "cancel keeps all attachments for days lowering")
check(app.toast.currentToken == tokenBeforeDaysDialog, "days cancel shows no Toast")
check(retentionPanel.daysPicker.indexOfSelectedItem == 1, "days cancel resets popup to saved value 30 天")

app.preferencesController.applyRetentionDays(7)
check(waitUntil { app.dialogController.isOpen }, "days confirmation dialog opens again")
spin(0.05)
let tokenBeforeDaysApply = app.toast.currentToken
findButton(app.dialogController.panel.contentView!, "清理并应用")?.performClick(nil)
spin(0.2)
check(!app.dialogController.isOpen, "清理并应用 closes the days confirmation dialog")
check(app.preferences.retentionDays == 7 && (try? app.store.loadPreferences().retentionDays) == 7, "confirm persists retentionDays=7 in memory and SQLite")
check(app.preferences.retentionSetup == .active, "confirm keeps retentionSetup active")
check(try app.store.itemCount() == 4, "confirm deletes the 2 expired unpinned cards (6 -> 4)")
check((try? app.store.item(id: rtfItem.id)) == nil && (try? app.store.item(id: quotaCardB.item.id)) == nil, "expired unpinned richText and large card deleted")
check(try app.store.pinnedCount() == 3, "all 3 pinned cards kept, including aged pinned text/link")
check((try? app.store.item(id: textItem.id)) != nil && (try? app.store.item(id: linkItem.id)) != nil && (try? app.store.item(id: imageItem.id)) != nil, "aged pinned cards survive day expiry")
check((try? app.store.item(id: fileItem.id)) != nil, "fresh unpinned file card survives day expiry")
check(attachmentFiles(app).count == 1, "expired richText/large attachments removed; only pinned image attachment remains")
check(app.toast.currentToken > tokenBeforeDaysApply, "days apply shows applied retention Toast")
check(app.toast.lastMessage?.hasPrefix("已应用保留规则：删除了 2 条未钉起记录，释放 ") == true, "days Toast reports deleted 2 and freed bytes")
check(app.toast.lastDetail == "保留 7 天，磁盘上限 2 GB", "days Toast detail keeps 保留 7 天，磁盘上限 2 GB")
app.toast.hide()
let usageAfterDays = try app.store.diskUsage().totalBytes
check(allStrings(in: historyRoot).contains(where: { $0.contains("\(Preferences.formatBytes(usageAfterDays)) / 2 GB · 共 4 条，钉起 3 条") }), "status line refreshes after day expiry cleanup")

// Raise days back to 30 via preset: nothing to delete, immediate apply + toast.
selectSegment(retentionPanel.daysPicker, index: 1)
spin(0.1)
check(!app.dialogController.isOpen, "raising days back to 30 requires no confirmation")
check(app.preferences.retentionDays == 30 && (try? app.store.loadPreferences().retentionDays) == 30, "days raised to 30 and persisted")
check(app.toast.lastMessage == "已更新保留规则：保留 30 天，磁盘上限 2 GB", "raising days shows 已更新保留规则 Toast")
app.toast.hide()
check(try app.store.itemCount() == 4, "raising days deletes nothing")

// Clear history: confirmation copy (no legacy wording), keeps pinned, reclaims space (AC-R27)
let clearButton = findButton(app.preferencesController.window.contentView!, "清除历史…")
check(clearButton != nil, "clear-history button present on history page")
let usageBeforeClear = try app.store.diskUsage().totalBytes
app.toast.hide()
clearButton!.performClick(nil)
check(waitUntil { app.dialogController.isOpen }, "clear-history confirmation dialog opens")
spin(0.05)
let clearRoot = app.dialogController.panel.contentView!
let clearTexts = allStrings(in: clearRoot)
check(clearTexts.contains(where: { $0.contains("清除剪切历史？") }), "clear dialog title 清除剪切历史？")
check(clearTexts.contains(where: { $0.contains("将删除 1 条未钉起的剪贴历史记录，已钉起的 3 条会保留。") }), "clear dialog states 1 unpinned deleted, 3 pinned kept (verbatim §5.7)")
check(findButton(clearRoot, "清除") != nil && findButton(clearRoot, "取消") != nil, "clear dialog buttons 清除 / 取消")
check(!clearTexts.contains(where: { $0.contains("容量") || $0.contains("条数") || $0.contains("500") || $0.contains("10000") }), "clear dialog copy contains no legacy capacity/条数 wording")
snapshot(app.dialogController.panel.contentView!, "dialog-clear-history")
findButton(clearRoot, "清除")?.performClick(nil)
spin(0.2)
check(!app.dialogController.isOpen, "confirm closes clear-history dialog")
check(try app.store.itemCount() == 3, "clear keeps only the 3 pinned cards")
check((try? app.store.item(id: fileItem.id)) == nil, "unpinned file card row deleted by clear")
check(try app.store.pinnedBoardIDs(forItem: imageItem.id) == [inspiration.id], "pinned board membership survives clear")
check(try app.store.items(inBoard: inspiration.id).map(\.id) == orderAfterDrag, "灵感 board still holds its 3 cards after clear")
check(app.toast.lastMessage == "已清除 1 条历史记录，Pinboard 中的内容已保留", "clear toast reports 已清除 1 条历史记录，Pinboard 中的内容已保留")
app.toast.hide()
let usageAfterClear = try app.store.diskUsage().totalBytes
check(usageAfterClear <= usageBeforeClear, "clear history reclaims space (usage \(usageBeforeClear) -> \(usageAfterClear))")
check(attachmentFiles(app).count == 1, "pinned image attachment remains after clear")
sv.reloadData(preferredSelection: nil, persist: false, resetScroll: true)
check(sv.visibleItems.count == 3 && sv.visibleItems.allSatisfy(\.isPinned), "reloading the shelf after clear shows only the 3 pinned cards")
historyTexts = allStrings(in: app.preferencesController.window.contentView!)
check(historyTexts.contains("\(Preferences.formatBytes(usageAfterClear)) / 2 GB · 共 3 条，钉起 3 条"), "history status line refreshes after clear history")
clearButton!.performClick(nil)
spin(0.15)
check(!app.dialogController.isOpen, "clear with nothing left shows no confirmation dialog")
check(app.toast.lastMessage?.contains("没有未钉起的历史记录可清除") == true, "second clear shows nothing-to-clear hint toast")
app.toast.hide()

// General page with a simulated conflict banner and alternatives
app.preferencesController.show(tab: .general)
spin(0.35)
let conflictInfo = HotkeyConflictInfo.probe(combo: .defaultActivation, legacyPasteRunning: true)
check(conflictInfo.hasConflict && conflictInfo.alternatives.map(\.displayLabel) == ["⌥⇧P", "⌥⇧V", "⌃⌥V"], "conflict alternatives are ⌥⇧P (first), ⌥⇧V, ⌃⌥V")
check(conflictInfo.message?.contains("检测到旧版 Paste 正在运行并占用 ⇧⌘V，本应用不会抢占") == true, "conflict message explains legacy occupancy without stealing")
app.hotkeyResult = HotkeyRegistrationResult.conflict(conflictInfo)
app.preferencesController.refreshAll()
spin(0.1)
generalTexts = allStrings(in: generalRoot)
check(generalTexts.contains(where: { $0.contains("旧版 Paste 正在运行并占用 ⇧⌘V，本应用没有抢占") }), "general page shows legacy conflict banner")
check(findButton(generalRoot, "改用 ⌥⇧P（推荐）") != nil, "conflict banner offers 改用 ⌥⇧P（推荐）")
check(findButton(generalRoot, "改用 ⌥⇧V") != nil, "conflict banner offers 改用 ⌥⇧V")
check(findButton(generalRoot, "改用 ⌃⌥V") != nil, "conflict banner offers 改用 ⌃⌥V")
snapshot(generalRoot, "prefs-general-conflict")
// Validation errors (no registration is attempted here; pure validation API used)
let noModifier = KeyCombo(keyCode: UInt32(kVK_ANSI_V), meta: false, shift: false)
check(app.preferences.validateActivation(noModifier) != nil, "recording validation rejects a combo without ⌘/⌥/⌃")
let reservedSpace = KeyCombo(keyCode: UInt32(kVK_Space), meta: true, shift: false)
check(app.preferences.validateActivation(reservedSpace) != nil, "recording validation rejects reserved Space")

// Privacy page + picker + toggles
app.preferencesController.show(tab: .privacy)
spin(0.35)
check(app.preferencesController.isVisible, "privacy page visible")
let privacyRoot = app.preferencesController.window.contentView!
var privacyTexts = allStrings(in: privacyRoot)
check(privacyTexts.contains(where: { $0.contains("1Password") }) == ExcludedApp.defaultExcludedApps.contains { $0.name == "1Password" }, "1Password is seeded only if installed")
check(privacyTexts.contains(where: { $0.contains("钥匙串访问") }), "privacy page lists default excluded app 钥匙串访问")
check(privacyTexts.contains(where: { $0.contains("忽略密码和敏感内容") }), "privacy page has ignore-passwords checkbox")
check(privacyTexts.contains(where: { $0.contains("可能有遗漏") }), "privacy copy honestly says it cannot guarantee catching every password")
check(privacyTexts.contains(where: { $0.contains("忽略自动生成的内容") }), "privacy page has ignore-auto-generated checkbox")
snapshot(privacyRoot, "prefs-privacy")

let privacyHeight = privacyRoot.frame.height
let addAppButton = findButton(privacyRoot, "添加应用…")
check(addAppButton != nil, "privacy page has 添加应用… button")
addAppButton?.performClick(nil)
spin(0.45)
let appPicker = app.preferencesController.appPicker
check(appPicker?.isShown == true, "添加应用… opens the installed-app popover")
let pickerRoot = appPicker!.contentViewController!.view
check(findEditableField(pickerRoot) is NSSearchField && allStrings(in: pickerRoot).count > 3, "popover has a search field and real installed apps")
snapshot(pickerRoot, "prefs-privacy-picker")
addAppButton?.performClick(nil)
spin(0.3)
check(appPicker?.isShown == false && privacyRoot.frame.height == privacyHeight, "clicking again closes the popover; page height unchanged")

if let pwCheck = findCheckbox(privacyRoot, "忽略密码和敏感内容") {
    pwCheck.performClick(nil)
    spin(0.08)
    check(app.preferences.ignorePasswords == false, "ignorePasswords toggles off")
    check((try? app.store.loadPreferences().ignorePasswords) == false, "ignorePasswords=false persisted")
    pwCheck.performClick(nil)
    spin(0.08)
    check(app.preferences.ignorePasswords == true, "ignorePasswords toggles back on")
} else { check(false, "ignorePasswords checkbox missing") }
if let agCheck = findCheckbox(privacyRoot, "忽略自动生成的内容") {
    agCheck.performClick(nil)
    spin(0.08)
    check(app.preferences.ignoreAutoGenerated == true, "ignoreAutoGenerated toggles on")
    check((try? app.store.loadPreferences().ignoreAutoGenerated) == true, "ignoreAutoGenerated=true persisted")
    agCheck.performClick(nil)
    spin(0.08)
    check(app.preferences.ignoreAutoGenerated == false, "ignoreAutoGenerated toggles back off")
} else { check(false, "ignoreAutoGenerated checkbox missing") }

privacyTexts = allStrings(in: privacyRoot)
check(hasForbiddenStrings(privacyTexts) == nil, "privacy page has no sync/demo-data/无限 strings")
check(hasForbiddenStrings(generalTexts) == nil, "general page has no sync/demo-data/无限 strings")
let allPrefsStrings = allStrings(in: app.preferencesController.window.contentView!)
check(hasForbiddenStrings(allPrefsStrings) == nil, "preferences window has no sync/demo-data/无限 strings")
app.preferencesController.closeSilently()

// --------------------------------------------------------------------------------------------
// 12. Shelf conflict banner with alternatives (E-2 / AC-55 UI branch)
// --------------------------------------------------------------------------------------------
print("--- shelf: conflict banner ---")
sv.applyBoard(Board.systemID)
sv.clearQueryAndFocus()
sv.refreshConflictBar()
check(!sv.conflictBar.isHidden, "conflict bar visible when legacy Paste occupies ⇧⌘V")
let barTexts = allStrings(in: sv.conflictBar)
check(barTexts.contains(where: { $0.contains("旧版 Paste 正在运行并占用 ⇧⌘V，本应用未抢占") }), "conflict bar explains legacy occupancy")
check(findButton(sv.conflictBar, "改用 ⌥⇧P") != nil, "shelf conflict bar offers one-click 改用 ⌥⇧P")
check(findButton(sv.conflictBar, "⌥⇧V") != nil, "shelf conflict bar lists ⌥⇧V alternative")
check(findButton(sv.conflictBar, "⌃⌥V") != nil, "shelf conflict bar lists ⌃⌥V alternative")
check(sv.hintsView.segments.contains(where: { $0.text == "粘贴" }), "hints bar refreshed with paste hint")
snapshot(shelfViewport(), "shelf-conflict")

// --------------------------------------------------------------------------------------------
// 13. About dialog
// --------------------------------------------------------------------------------------------
print("--- dialog: about ---")
app.dialogController.presentAbout()
check(app.dialogController.isOpen, "about dialog opens")
spin(0.05)
snapshot(app.dialogController.panel.contentView!, "dialog-about")
app.dialogController.dismissSilently()

// --------------------------------------------------------------------------------------------
// Wrap up
// --------------------------------------------------------------------------------------------
app.shutdown()
print("")
print("UI HARNESS PASS: \(passCount) checks, \(snapshotsWritten.count) PNGs -> \(evidenceRoot.path)")
exit(0)
