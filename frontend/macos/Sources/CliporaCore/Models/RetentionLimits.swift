import Foundation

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
