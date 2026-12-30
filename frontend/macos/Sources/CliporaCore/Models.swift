//
//  Models.swift
//  CliporaCore
//
//  Core value types shared by the data layer, the clipboard capture logic and the UI.
//

import Foundation
import AppKit

/// Application identity constants. `legacyBundleID` is a read-only conflict-probe constant
/// and must never be used as a data directory, preference domain or write target.
public enum AppIdentity {
    public static let bundleID = "io.github.duoyuli.clipora"
    public static let displayName = "Clipora"
    public static let dataDirectoryName = "Clipora"
    public static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    /// Legacy Paste 2.4.4 bundle id: read-only conflict probe constant only.
    public static let legacyBundleID = "com.wiheads.paste"
}

// MARK: - ClipKind

/// The five clipboard content categories, in parser priority order (file > image > richText > link > text).
public enum ClipKind: String, Codable, CaseIterable, Sendable {
    case text
    case link
    case image
    case richText
    case file

    /// Chinese label shown in the UI ("文本", "链接", "图片", "富文本", "文件").
    public var displayName: String {
        switch self {
        case .text: return L("文本", "Text")
        case .link: return L("链接", "Link")
        case .image: return L("图片", "Image")
        case .richText: return L("富文本", "Rich Text")
        case .file: return L("文件", "File")
        }
    }

    /// Representative type colour.
    public var typeColorHex: String {
        switch self {
        case .text: return "#FF9F2E"     // 琥珀
        case .link: return "#2FB4FF"     // 蓝
        case .image: return "#C87AFB"    // 紫
        case .richText: return "#FF6259" // 珊瑚红
        case .file: return "#16BAAA"     // 青绿
        }
    }
}

// MARK: - Value types

public struct PixelSize: Codable, Equatable, Hashable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var displayText: String { L("\(width) × \(height) 像素", "\(width) × \(height) pixels") }
}

/// Metadata about one file referenced by a `file` clip. Files are not copied into the data
/// directory; only their paths and metadata are stored (E-12).
public struct CapturedFile: Codable, Equatable, Hashable, Sendable {
    public var path: String
    public var name: String
    public var isDirectory: Bool
    public var sizeBytes: Int64
    public var exists: Bool
    public var typeDescription: String

    public init(
        path: String,
        name: String,
        isDirectory: Bool = false,
        sizeBytes: Int64 = 0,
        exists: Bool = true,
        typeDescription: String = L("文件", "File")
    ) {
        self.path = path
        self.name = name
        self.isDirectory = isDirectory
        self.sizeBytes = sizeBytes
        self.exists = exists
        self.typeDescription = typeDescription
    }
}

public struct ClipItem: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var kind: ClipKind
    public var title: String
    public var plainText: String
    public var previewText: String
    public var sourceName: String
    public var sourceBundleID: String?
    /// Time of the most recent copy of this content (updated on dedupe, E-6). Also the
    /// ordering key of the system "剪贴板历史" board (newest first).
    public var createdAt: Date
    public var contentHash: String
    public var byteSize: Int
    public var url: String?
    public var files: [CapturedFile]
    public var imageSize: PixelSize?
    public var characterCount: Int
    /// Attachment file name relative to `AppPaths.attachmentsDirectory` (image/richText payload).
    public var attachmentFile: String?
    /// UTI string of the attachment payload, e.g. "public.png" or "public.rtf".
    public var attachmentType: String?
    /// True when text was truncated (preview or the 5 MB full-text cap) or metadata was clamped.
    public var truncated: Bool
    /// Derived from `pins`: true when pinned to at least one custom pinboard.
    public var isPinned: Bool
    /// Derived from `pins`: custom board ids this item is pinned to.
    public var pinnedBoardIDs: [String]

    public var filePaths: [String] { files.map(\.path) }
    public var fileNames: [String] { files.map(\.name) }

    public init(
        id: String = UUID().uuidString,
        kind: ClipKind,
        title: String,
        plainText: String,
        previewText: String,
        sourceName: String,
        sourceBundleID: String? = nil,
        createdAt: Date = Date(),
        contentHash: String,
        byteSize: Int = 0,
        url: String? = nil,
        files: [CapturedFile] = [],
        imageSize: PixelSize? = nil,
        characterCount: Int = 0,
        attachmentFile: String? = nil,
        attachmentType: String? = nil,
        truncated: Bool = false,
        isPinned: Bool = false,
        pinnedBoardIDs: [String] = []
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.plainText = plainText
        self.previewText = previewText
        self.sourceName = sourceName
        self.sourceBundleID = sourceBundleID
        self.createdAt = createdAt
        self.contentHash = contentHash
        self.byteSize = byteSize
        self.url = url
        self.files = files
        self.imageSize = imageSize
        self.characterCount = characterCount
        self.attachmentFile = attachmentFile
        self.attachmentType = attachmentType
        self.truncated = truncated
        self.isPinned = isPinned
        self.pinnedBoardIDs = pinnedBoardIDs
    }
}

// MARK: - Boards

public struct Board: Codable, Equatable, Hashable, Sendable {
    /// Stable id of the built-in system board "剪贴板历史".
    public static let systemID = "history"
    public static var systemName: String { L("剪贴板历史", "Clipboard History") }
    public static let systemColorHex = "#A2A2AB"

    public var id: String
    public var name: String
    public var colorHex: String
    public var isSystem: Bool
    public var sortOrder: Int
    /// Ordered item ids in this board. System board: newest copy first; custom board: drag order.
    public var itemIds: [String]

    public var isCustom: Bool { !isSystem }

    public init(
        id: String,
        name: String,
        colorHex: String,
        isSystem: Bool = false,
        sortOrder: Int = 0,
        itemIds: [String] = []
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.isSystem = isSystem
        self.sortOrder = sortOrder
        self.itemIds = itemIds
    }

    public static func system(itemIds: [String] = []) -> Board {
        Board(id: systemID, name: systemName, colorHex: systemColorHex, isSystem: true, sortOrder: 0, itemIds: itemIds)
    }
}

public struct BoardColorInfo: Equatable, Hashable, Sendable {
    public let hex: String
    public let name: String

    public init(hex: String, name: String) {
        self.hex = hex
        self.name = name
    }
}

public enum BoardColors {
    /// The six pinboard colours offered in the creation / rename dialog.
    public static var palette: [BoardColorInfo] { [
        BoardColorInfo(hex: "#FF6259", name: L("珊瑚红", "Coral")),
        BoardColorInfo(hex: "#FF9F2E", name: L("琥珀橙", "Amber")),
        BoardColorInfo(hex: "#63D44F", name: L("嫩芽绿", "Green")),
        BoardColorInfo(hex: "#2FB4FF", name: L("天青蓝", "Sky Blue")),
        BoardColorInfo(hex: "#7C6CFF", name: L("靛紫", "Indigo")),
        BoardColorInfo(hex: "#F26CB2", name: L("莓果粉", "Berry"))
    ] }

    public static var paletteHexes: [String] { palette.map(\.hex) }

    public static let defaultCustomColorHex = "#2FB4FF"

    public static func isValidHex(_ hex: String) -> Bool {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 7, trimmed.hasPrefix("#") else { return false }
        let digits = trimmed.dropFirst()
        return digits.allSatisfy { $0.isHexDigit }
    }

    /// Canonical (uppercase) `#RRGGBB` or nil when invalid.
    public static func normalizedHex(_ hex: String) -> String? {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidHex(trimmed) else { return nil }
        return trimmed.uppercased()
    }

    public static func name(for hex: String) -> String? {
        let normalized = normalizedHex(hex)
        return palette.first { $0.hex == normalized }?.name
    }
}

public enum BoardNameError: Error, Equatable, LocalizedError, Sendable {
    case empty
    case tooLong(Int)
    case duplicate(String)

    public var errorDescription: String? { message }

    public var message: String {
        switch self {
        case .empty:
            return L("请先输入 Pinboard 名称。", "Enter a pinboard name.")
        case .tooLong:
            return L("名称最多 16 个字。", "Use up to 16 characters.")
        case .duplicate:
            return L("已存在同名 Pinboard，请换一个名字。", "That name is already in use.")
        }
    }
}

public enum BoardNameRules {
    public static let maxLength = 16

    /// Trim leading/trailing whitespace and collapse internal whitespace runs into one space.
    public static func normalize(_ raw: String) -> String {
        let parts = raw.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        return parts.joined(separator: " ")
    }

    /// Validation used by both the dialog and `SQLiteStore.createBoard/updateBoard`.
    /// `existingNames` should contain all other board names (system + custom, excluding self on rename).
    public static func validate(_ raw: String, existingNames: [String]) -> Result<String, BoardNameError> {
        let name = normalize(raw)
        if name.isEmpty { return .failure(.empty) }
        if name.count > maxLength { return .failure(.tooLong(maxLength)) }
        let lowered = name.lowercased()
        if existingNames.contains(where: { $0.lowercased() == lowered }) {
            return .failure(.duplicate(name))
        }
        return .success(name)
    }
}

// MARK: - Excluded apps & preferences

public struct ExcludedApp: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var bundleID: String?

    public init(name: String, bundleID: String? = nil) {
        self.name = name
        self.bundleID = bundleID
    }

    static let onePassword = ExcludedApp(name: "1Password", bundleID: "com.1password.1password")
    static let hasOnePassword = ["com.1password.1password", "com.1password.7", "com.agilebits.onepassword7",
        "com.agilebits.onepassword7.distribution", "com.agilebits.onepassword-osx",
        "com.agilebits.onepassword4"].contains { id in
            NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).contains {
                FileManager.default.fileExists(atPath: $0.path)
            }
        }

    static func defaults(onePasswordInstalled: Bool) -> [ExcludedApp] {
        let keychain = ExcludedApp(name: "钥匙串访问", bundleID: "com.apple.keychainaccess")
        return onePasswordInstalled ? [onePassword, keychain] : [keychain]
    }

    public static let defaultExcludedApps = defaults(onePasswordInstalled: hasOnePassword)

    public var displayName: String {
        bundleID == "com.apple.keychainaccess" ? L("钥匙串访问", "Keychain Access") : name
    }

    /// Case-insensitive match on bundle id or app name. "1Password" also matches its
    /// historical bundle-id prefixes so the default entry keeps working across versions.
    public func matches(bundleID sourceBundleID: String?, appName sourceName: String) -> Bool {
        let srcBundle = sourceBundleID?.lowercased() ?? ""
        let srcName = sourceName.lowercased()
        if !srcName.isEmpty, !name.isEmpty, name.lowercased() == srcName { return true }
        if let mine = self.bundleID?.lowercased(), !mine.isEmpty, mine == srcBundle { return true }
        if name.lowercased() == "1password", !srcBundle.isEmpty,
           srcBundle.hasPrefix("com.1password.") || srcBundle.hasPrefix("com.agilebits.onepassword") {
            return true
        }
        return false
    }
}

// MARK: - Retention rules

/// Persisted migration / activation state for the retention rules.
/// `pendingConfirmation` is only ever an in-memory state; the only persisted non-active state
/// is `deferred`.
public enum RetentionSetup: String, Codable, Equatable, Sendable {
    case active
    case pendingConfirmation
    case deferred
}

public typealias RetentionSetupState = RetentionSetup

/// Effective retention limits: keep days + disk quota in MB (and bytes for comparisons).
public struct RetentionLimits: Equatable, Hashable, Sendable {
    public var retentionDays: Int
    public var diskQuotaMB: Int

    public init(retentionDays: Int, diskQuotaMB: Int) {
        self.retentionDays = retentionDays
        self.diskQuotaMB = diskQuotaMB
    }

    public var diskQuotaBytes: Int64 {
        Int64(diskQuotaMB) * Preferences.bytesPerMB
    }

    public var retentionSeconds: TimeInterval {
        Double(retentionDays) * Preferences.secondsPerDay
    }

    public static func from(_ preferences: Preferences) -> RetentionLimits {
        RetentionLimits(retentionDays: preferences.retentionDays, diskQuotaMB: preferences.diskQuotaMB)
    }

    public static let `default` = RetentionLimits(
        retentionDays: Preferences.defaultRetentionDays,
        diskQuotaMB: Preferences.defaultDiskQuotaMB
    )
}

/// All user preferences with defaults,
/// with the retention rules replacing the historical item-count limit.
public struct Preferences: Codable, Equatable, Sendable {
    // General
    public var language: InterfaceLanguage = .system
    public var appearance: InterfaceAppearance = .system
    public var alwaysPlainText: Bool = false
    public var directPaste: Bool = true
    public var launchAtStartup: Bool = false
    public var showMenuBarIcon: Bool = true
    public var autoUpdate: Bool = true
    // Retention rules
    public var retentionDays: Int = Preferences.defaultRetentionDays
    public var diskQuotaMB: Int = Preferences.defaultDiskQuotaMB
    public var retentionSetup: RetentionSetup = .active
    // Rules
    public var ignorePasswords: Bool = true
    public var ignoreAutoGenerated: Bool = false
    public var excludeApps: [ExcludedApp] = ExcludedApp.defaultExcludedApps
    // Shortcut
    public var activation: KeyCombo = .defaultActivation
    // Persisted UI state
    public var lastBoardID: String = Board.systemID
    public var selectedItemID: String? = nil
    /// True when decoded from a pre-1.1 prefs JSON (contained the removed count-limit key or
    /// lacked the new retention keys). In-memory marker only: never encoded, not part of `==`.
    public internal(set) var isLegacyPayload: Bool = false

    public static let retentionDayPresets: [Int] = [7, 14, 30, 60, 90, 180, 365]
    public static let retentionDaysRange: ClosedRange<Int> = 1...3650
    public static let defaultRetentionDays = 30
    public static let diskQuotaPresetsMB: [Int] = [500, 1024, 2048, 5120, 10240]
    public static let diskQuotaRangeMB: ClosedRange<Int> = 1...102400
    public static let defaultDiskQuotaMB = 2048
    public static let bytesPerMB: Int64 = 1_048_576
    public static let bytesPerGB: Int64 = 1_073_741_824
    public static let secondsPerDay: TimeInterval = 86_400
    /// Inline validation error shown under the custom retention-days input (§4.2).
    public static var retentionDaysValidationMessage: String { L("请输入 1–3650 之间的整数。", "Enter a whole number from 1 to 3650.") }
    /// Inline validation error shown under the custom disk-quota input (§4.2).
    public static var diskQuotaValidationMessage: String { L("请输入 1–102400 之间的整数（MB）。", "Enter a whole number from 1 to 102400 MB.") }

    /// The removed v1.0 count-limit key. Only referenced for legacy migration detection.
    static let legacyCountLimitKey = "capacity"

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case language, appearance
        case alwaysPlainText, directPaste, launchAtStartup, showMenuBarIcon, autoUpdate
        case retentionDays, diskQuotaMB, retentionSetup
        case ignorePasswords, ignoreAutoGenerated, excludeApps
        case activation
        case lastBoardID, selectedItemID
        case legacyCountLimitKey = "capacity"
    }

    /// Value equality over persisted fields (the in-memory legacy marker is excluded).
    public static func == (lhs: Preferences, rhs: Preferences) -> Bool {
        lhs.language == rhs.language && lhs.appearance == rhs.appearance
            && lhs.alwaysPlainText == rhs.alwaysPlainText
            && lhs.directPaste == rhs.directPaste
            && lhs.launchAtStartup == rhs.launchAtStartup
            && lhs.showMenuBarIcon == rhs.showMenuBarIcon
            && lhs.autoUpdate == rhs.autoUpdate
            && lhs.retentionDays == rhs.retentionDays
            && lhs.diskQuotaMB == rhs.diskQuotaMB
            && lhs.retentionSetup == rhs.retentionSetup
            && lhs.ignorePasswords == rhs.ignorePasswords
            && lhs.ignoreAutoGenerated == rhs.ignoreAutoGenerated
            && lhs.excludeApps == rhs.excludeApps
            && lhs.activation == rhs.activation
            && lhs.lastBoardID == rhs.lastBoardID
            && lhs.selectedItemID == rhs.selectedItemID
    }

    /// Tolerant decoding: missing or malformed keys fall back to the approved defaults.
    /// Legacy payloads (containing the removed count-limit key, or lacking either new retention
    /// key) keep every other setting, ignore the old count limit, and use the new defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Preferences()
        func decode<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            if let value = try? c.decode(T.self, forKey: key) { return value }
            return fallback
        }
        language = decode(.language, d.language)
        appearance = decode(.appearance, d.appearance)
        alwaysPlainText = decode(.alwaysPlainText, d.alwaysPlainText)
        directPaste = decode(.directPaste, d.directPaste)
        launchAtStartup = decode(.launchAtStartup, d.launchAtStartup)
        showMenuBarIcon = decode(.showMenuBarIcon, d.showMenuBarIcon)
        autoUpdate = decode(.autoUpdate, d.autoUpdate)

        let hasLegacyKey = c.contains(.legacyCountLimitKey)
        let hasRetentionDays = c.contains(.retentionDays)
        let hasDiskQuota = c.contains(.diskQuotaMB)
        let decodedDays = decode(.retentionDays, d.retentionDays)
        retentionDays = Preferences.isValidRetentionDays(decodedDays) ? decodedDays : d.retentionDays
        let decodedQuota = decode(.diskQuotaMB, d.diskQuotaMB)
        diskQuotaMB = Preferences.isValidDiskQuotaMB(decodedQuota) ? decodedQuota : d.diskQuotaMB
        let decodedSetup = decode(.retentionSetup, d.retentionSetup.rawValue)
        retentionSetup = RetentionSetup(rawValue: decodedSetup) ?? .active
        isLegacyPayload = hasLegacyKey || !hasRetentionDays || !hasDiskQuota

        ignorePasswords = decode(.ignorePasswords, d.ignorePasswords)
        ignoreAutoGenerated = decode(.ignoreAutoGenerated, d.ignoreAutoGenerated)
        excludeApps = decode(.excludeApps, d.excludeApps)
        // Earlier versions seeded this entry on every Mac.
        if !ExcludedApp.hasOnePassword { excludeApps.removeAll { $0 == ExcludedApp.onePassword } }
        activation = decode(.activation, d.activation)
        if let id = try? c.decode(String.self, forKey: .lastBoardID), !id.isEmpty {
            lastBoardID = id
        }
        if c.contains(.selectedItemID) {
            selectedItemID = try? c.decode(String.self, forKey: .selectedItemID)
        }
    }

    /// Explicit encoding: the removed count-limit key is never written, and the in-memory
    /// legacy marker is never serialized.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(language, forKey: .language)
        try c.encode(appearance, forKey: .appearance)
        try c.encode(alwaysPlainText, forKey: .alwaysPlainText)
        try c.encode(directPaste, forKey: .directPaste)
        try c.encode(launchAtStartup, forKey: .launchAtStartup)
        try c.encode(showMenuBarIcon, forKey: .showMenuBarIcon)
        try c.encode(autoUpdate, forKey: .autoUpdate)
        try c.encode(retentionDays, forKey: .retentionDays)
        try c.encode(diskQuotaMB, forKey: .diskQuotaMB)
        try c.encode(retentionSetup, forKey: .retentionSetup)
        try c.encode(ignorePasswords, forKey: .ignorePasswords)
        try c.encode(ignoreAutoGenerated, forKey: .ignoreAutoGenerated)
        try c.encode(excludeApps, forKey: .excludeApps)
        try c.encode(activation, forKey: .activation)
        try c.encode(lastBoardID, forKey: .lastBoardID)
        if let selectedItemID {
            try c.encode(selectedItemID, forKey: .selectedItemID)
        } else {
            try c.encodeNil(forKey: .selectedItemID)
        }
    }

    // MARK: Retention helpers

    public var limits: RetentionLimits {
        get { RetentionLimits(retentionDays: retentionDays, diskQuotaMB: diskQuotaMB) }
        set {
            retentionDays = newValue.retentionDays
            diskQuotaMB = newValue.diskQuotaMB
        }
    }

    public static func isValidRetentionDays(_ value: Int) -> Bool {
        retentionDaysRange.contains(value)
    }

    public static func isValidDiskQuotaMB(_ value: Int) -> Bool {
        diskQuotaRangeMB.contains(value)
    }

    /// `超过 D 天没有再次复制的内容会自动删除；钉起的内容保留。`
    public static func daysHelpText(for days: Int) -> String {
        L("超过 \(days) 天没有再次复制的内容会自动删除；钉起的内容保留。", "Unpinned items expire after \(days) days without another copy.")
    }

    public var daysHelpText: String { Preferences.daysHelpText(for: retentionDays) }

    /// `历史记录占用超过 Q 时，从最旧的未钉起内容开始删除；钉起的内容保留，也计入占用。`
    public static func quotaHelpText(forMB mb: Int) -> String {
        L("历史记录占用超过 \(formatQuota(mb)) 时，从最旧的未钉起内容开始删除；钉起的内容保留，也计入占用。", "Above \(formatQuota(mb)), the oldest unpinned items are removed first. Pinned items count toward the limit.")
    }

    public var quotaHelpText: String { Preferences.quotaHelpText(forMB: diskQuotaMB) }

    /// `MB % 1024 == 0` → `N GB`; `MB >= 1024` → one decimal `X.X GB`; else `N MB`.
    public static func formatQuota(_ mb: Int) -> String {
        if mb >= 1024 && mb % 1024 == 0 {
            return "\(mb / 1024) GB"
        }
        if mb >= 1024 {
            return String(format: "%.1f GB", Double(mb) / 1024.0)
        }
        return "\(mb) MB"
    }

    /// Unified byte formatter (§4.2): `<1 MB` → KB, `≥1 MB` → MB with one decimal,
    /// `≥1 GB` → GB with up to two decimals (trailing zeros trimmed). Zero shows `0 B`.
    public static func formatBytes(_ bytes: Int64) -> String {
        let value = max(0, bytes)
        if value == 0 { return "0 B" }
        if value < 1024 { return "\(value) B" }
        let kb = Double(value) / 1024.0
        if value < bytesPerMB {
            return trimmed(kb, decimals: 1) + " KB"
        }
        let mb = Double(value) / Double(bytesPerMB)
        if value < bytesPerGB {
            return trimmed(mb, decimals: 1) + " MB"
        }
        let gb = Double(value) / Double(bytesPerGB)
        return trimmed(gb, decimals: 2) + " GB"
    }

    private static func trimmed(_ value: Double, decimals: Int) -> String {
        var text = String(format: "%.\(decimals)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }

    /// Recording validation (E-3): at least one ⌘/⌥/⌃, no reserved keys, no pin/plain/quick conflicts.
    public func validateActivation(_ combo: KeyCombo) -> KeyComboValidationError? {
        KeyComboValidator.validate(combo)
    }

    public mutating func setActivation(_ combo: KeyCombo) throws {
        if let error = validateActivation(combo) { throw error }
        activation = combo
    }

    /// Conflict alternatives offered when the default shortcut is taken (E-2), first choice first.
    public var activationAlternatives: [KeyCombo] { KeyCombo.conflictAlternatives }

    /// True when the source app is on the exclude list (by name or bundle id).
    public func isExcluded(bundleID: String?, appName: String) -> Bool {
        excludeApps.contains { $0.matches(bundleID: bundleID, appName: appName) }
    }
}
