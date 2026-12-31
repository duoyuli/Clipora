import Foundation

/// Measured local history disk usage. All sizes are actual logical file
/// sizes (`lstat.st_size`), never metadata `byte_size` or disk blocks.
/// `totalBytes` = database + wal + shm + attachments (the value compared against the quota).
/// `backupsBytes` is reported for diagnostics only and is never counted against the quota.
public struct DiskUsage: Equatable, Sendable {
    public let databaseBytes: Int64
    public let walBytes: Int64
    public let shmBytes: Int64
    public let attachmentBytes: Int64
    public let backupsBytes: Int64

    public init(databaseBytes: Int64 = 0, walBytes: Int64 = 0, shmBytes: Int64 = 0,
                attachmentBytes: Int64 = 0, backupsBytes: Int64 = 0) {
        self.databaseBytes = databaseBytes
        self.walBytes = walBytes
        self.shmBytes = shmBytes
        self.attachmentBytes = attachmentBytes
        self.backupsBytes = backupsBytes
    }

    /// Counted local history usage: `clipora.sqlite + -wal + -shm + attachments/`.
    public var totalBytes: Int64 { databaseBytes + walBytes + shmBytes + attachmentBytes }
}

/// What triggered a retention check; also the `trigger=` value in the NSLog line.
public enum RetentionTrigger: String, Equatable, Sendable {
    case save
    case periodic
    case startup
    case uiOpen
    case settings
}

/// Why a check ended over quota without being able to converge.
public enum RetentionCause: String, Equatable, Sendable {
    /// Protected set (pinned + oversized single cards + save's keepItemID) already exceeds quota.
    case protectedExceedsQuota
    /// A single card alone exceeds the quota (kept, never auto-deleted).
    case itemExceedsQuota
    /// Candidates were exhausted and measured usage is still over quota (estimation fallback).
    case unableToFit
}

/// Outcome of one retention check, handed to the app layer for Toasts / selection cleanup.
public struct RetentionRunResult: Equatable, Sendable {
    public let trigger: RetentionTrigger
    public let retentionDays: Int
    public let quotaBytes: Int64
    /// Expired unpinned items removed by the time rule, ordered oldest first (`created_at`, `id`).
    public let deletedExpired: [ClipItem]
    /// Unpinned items removed by the space rule, in deletion order (oldest first).
    public let deletedForSpace: [ClipItem]
    /// Attachment file names actually removed from `attachments/`.
    public let deletedAttachments: [String]
    public let usageBefore: Int64
    public let usageAfter: Int64
    public let cause: RetentionCause?
    /// Σ (attachment actual bytes + rowEstimate) over the protected set (for the generic detail).
    public let protectedBytes: Int64
    /// `baseOverhead + protectedBytes` (the feasibility lower bound).
    public let protectedFloorBytes: Int64
    /// Σ own estimate over pinned + oversized items only (excludes the one-shot save
    /// `keepItemID`); used for the stable over-limit fingerprint.
    public let stableProtectedBytes: Int64
    /// Unpinned single cards whose own estimate exceeds the quota (kept; single-card detail).
    public let oversizedItemIDs: [String]
    public let oversizedItemBytes: Int64

    public var didDelete: Bool { !deletedExpired.isEmpty || !deletedForSpace.isEmpty }
    public var deletedCount: Int { deletedExpired.count + deletedForSpace.count }
    /// Actual bytes released, measured before/after (`usageBefore - usageAfter`, clamped ≥ 0).
    public var freedBytes: Int64 { max(0, usageBefore - usageAfter) }
    public var isOverQuota: Bool { usageAfter > quotaBytes }

    /// Stable fingerprint of the over-limit state (cause + quota + protected set) so the app
    /// layer can suppress repeated Toasts while the state is unchanged.
    public var overLimitKey: String? {
        guard let cause else { return nil }
        return "\(cause.rawValue)|\(quotaBytes)|\(stableProtectedBytes)|\(oversizedItemIDs.sorted().joined(separator: ","))"
    }
}

/// Preview of what changing the retention limits would delete.
/// Calculated without deleting anything.
public struct RetentionPlan: Equatable, Sendable {
    public let oldLimits: RetentionLimits
    public let newLimits: RetentionLimits
    public let usageNow: Int64
    public let totalCount: Int
    public let pinnedCount: Int
    /// Pinned items + oversized single cards (never auto-deleted).
    public let protectedCount: Int
    public let expiredItems: [ClipItem]
    public let overQuotaItems: [ClipItem]
    /// Ordered (oldest first): `expiredItems + overQuotaItems`, no duplicates.
    public let itemsToDelete: [ClipItem]
    /// Σ attachment actual bytes + Σ rowEstimate over `itemsToDelete` (an estimate; "预计释放").
    public let estimatedFreedBytes: Int64
    public let estimatedUsageAfter: Int64
    public let protectedExceedsQuota: Bool

    /// Any planned deletion requires explicit user confirmation.
    public var requiresConfirmation: Bool { !itemsToDelete.isEmpty }
    public var keptCount: Int { totalCount - itemsToDelete.count }
}

public enum RetentionChangeResult: Equatable, Sendable {
    case confirmationRequired(RetentionPlan)
    case applied(RetentionRunResult)
}

public struct ClearHistoryPlan: Equatable, Sendable {
    public let itemsToDelete: [ClipItem]
    public let keptPinnedCount: Int
    public let totalCount: Int

    public var hasAnythingToClear: Bool { !itemsToDelete.isEmpty }

    public var confirmationMessage: String {
        if itemsToDelete.isEmpty {
            return keptPinnedCount > 0 ? L("没有未钉起的历史记录可清除，Pinboard 中的内容已保留。", "No unpinned items to clear. Pinned cards were kept.") : L("历史记录已经是空的。", "History is already empty.")
        }
        return L("将删除 \(itemsToDelete.count) 条未钉起的剪贴历史记录，已钉起的 \(keptPinnedCount) 条会保留。", "Delete \(itemsToDelete.count) unpinned items and keep \(keptPinnedCount) pinned items?")
    }
}

public struct ClearHistoryResult: Equatable, Sendable {
    public let deletedCount: Int
    public let deletedIDs: [String]
    public let keptPinnedCount: Int
    /// Measured local history usage after the batch deleted rows and reclaimed space.
    public let usageAfter: Int64?

    public var message: String {
        if deletedCount == 0 {
            return keptPinnedCount > 0 ? L("没有未钉起的历史记录可清除，Pinboard 中的内容已保留。", "No unpinned items to clear. Pinned cards were kept.") : L("历史记录已经是空的。", "History is already empty.")
        }
        return L("已清除 \(deletedCount) 条历史记录", "Cleared \(deletedCount) items") + (keptPinnedCount > 0 ? L("，Pinboard 中的内容已保留", ". Pinned cards were kept.") : "")
    }
}
