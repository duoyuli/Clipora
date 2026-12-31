import AppKit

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
