import Foundation

public enum StoreError: Error, Equatable, LocalizedError {
    case databaseClosed
    case database(String)
    case corruptDatabase(String)
    case unsupportedSchema(Int)
    case itemNotFound(String)
    case boardNotFound(String)
    case systemBoardReadOnly
    case invalidBoardName(BoardNameError)
    case invalidColorHex(String)
    case invalidRetentionDays(Int)
    case invalidDiskQuotaMB(Int)
    case invalidOrder(String)
    case attachmentWriteFailed(String)

    public var errorDescription: String? { message }

    public var message: String {
        switch self {
        case .databaseClosed:
            return L("数据库已关闭。", "Database closed.")
        case .database(let detail):
            return L("数据库错误：\(detail)", "Database error: \(detail)")
        case .corruptDatabase(let detail):
            return L("数据库文件损坏：\(detail)", "Database corrupted: \(detail)")
        case .unsupportedSchema(let version):
            return L("数据库版本 \(version) 高于当前支持的版本。", "Database version \(version) is newer than supported.")
        case .itemNotFound(let id):
            return L("找不到剪贴卡片（\(id)）。", "Card not found (\(id)).")
        case .boardNotFound(let id):
            return L("找不到记事板（\(id)）。", "Pinboard not found (\(id)).")
        case .systemBoardReadOnly:
            return L("系统「剪贴板历史」不能重命名、改色、删除或拖动排序。", "Clipboard History cannot be renamed, recolored, deleted or reordered.")
        case .invalidBoardName(let error):
            return error.message
        case .invalidColorHex(let hex):
            return L("颜色值「\(hex)」无效，请选择 6 色之一。", "Invalid color \(hex). Choose one of the six colors.")
        case .invalidRetentionDays:
            return Preferences.retentionDaysValidationMessage
        case .invalidDiskQuotaMB:
            return Preferences.diskQuotaValidationMessage
        case .invalidOrder(let detail):
            return L("排序无效：\(detail)", "Invalid order: \(detail)")
        case .attachmentWriteFailed(let detail):
            return L("保存附件失败：\(detail)", "Could not save attachment. \(detail)")
        }
    }
}

public struct CorruptRecoveryInfo: Equatable, Sendable {
    public let reason: String
    public let backupDirectory: URL
    public let movedFiles: [String]
}

public struct PinnedBoardPlacement: Equatable, Sendable {
    public let boardID: String
    public let position: Int
    public let pinnedAt: Date

    public init(boardID: String, position: Int, pinnedAt: Date) {
        self.boardID = boardID
        self.position = position
        self.pinnedAt = pinnedAt
    }
}

/// Snapshot returned by `deleteItem(id:)` used for the short-lived undo.
public struct DeletedItemSnapshot: Equatable, Sendable {
    public let item: ClipItem
    public let originalIndex: Int
    public let pinnedBoards: [PinnedBoardPlacement]
    public let wasSelected: Bool
    public let deletedAt: Date
}

public struct RemovedFromBoardSnapshot: Equatable, Sendable {
    public let itemID: String
    public let boardID: String
    public let position: Int
    public let wasSelected: Bool
    public let removedAt: Date
}

public struct SaveResult: Equatable, Sendable {
    public let item: ClipItem
    public let didDeduplicate: Bool
    /// Retention check that ran after this save (trigger `.save`, `keepItemID` = saved item).
    public let cleanup: RetentionRunResult
}

public struct BoardDeletionResult: Equatable, Sendable {
    public let board: Board
    public let pinCount: Int
    public let boardName: String
}
