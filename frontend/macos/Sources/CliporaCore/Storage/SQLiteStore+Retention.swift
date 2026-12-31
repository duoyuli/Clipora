import Foundation
import SQLite3

extension SQLiteStore {
    // MARK: Retention engine

    private struct RetentionRow {
        let id: String
        let createdAt: Date
        let attachmentFile: String?
        let isPinned: Bool
        let textBytes: Int64
        var rowBytes: Int64 { textBytes + SQLiteStore.rowOverheadBytes }
    }

    /// Cheap metadata query for retention decisions, ordered oldest first (`created_at`, `id`).
    private func retentionRowsUnlocked() throws -> [RetentionRow] {
        let handle = try ensureOpenUnlocked()
        let sql = """
        SELECT i.id, i.created_at, i.attachment_file,
               CASE WHEN EXISTS (SELECT 1 FROM pins p WHERE p.item_id = i.id) THEN 1 ELSE 0 END,
               COALESCE(length(CAST(i.title AS BLOB)),0) + COALESCE(length(CAST(i.plain_text AS BLOB)),0)
               + COALESCE(length(CAST(i.preview_text AS BLOB)),0) + COALESCE(length(CAST(i.source_name AS BLOB)),0)
               + COALESCE(length(CAST(i.source_bundle_id AS BLOB)),0) + COALESCE(length(CAST(i.url AS BLOB)),0)
               + COALESCE(length(CAST(i.files_json AS BLOB)),0)
        FROM items i ORDER BY i.created_at ASC, i.id ASC
        """
        let stmt = try SQLiteStatement(db: handle, sql: sql)
        var rows: [RetentionRow] = []
        while try stmt.step(db: handle) {
            rows.append(RetentionRow(id: stmt.columnText(0),
                                     createdAt: Date(timeIntervalSince1970: stmt.columnDouble(1)),
                                     attachmentFile: stmt.columnOptionalText(2),
                                     isPinned: stmt.columnInt(3) != 0,
                                     textBytes: stmt.columnInt64(4)))
        }
        return rows
    }

    private func orderedItemsOldestFirstUnlocked() throws -> [ClipItem] {
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT \(Self.itemColumns) FROM items ORDER BY created_at ASC, id ASC")
        let pins = try pinnedMapUnlocked()
        var items: [ClipItem] = []
        while try stmt.step(db: handle) {
            items.append(itemFromRow(stmt, pinsMap: pins))
        }
        return items
    }

    /// The required `retention check ...` log line; no content is logged.
    public static func retentionLogLine(for result: RetentionRunResult) -> String {
        let causeText = result.cause?.rawValue ?? "none"
        return "retention check trigger=\(result.trigger.rawValue) deletedExpired=\(result.deletedExpired.count) deletedSpace=\(result.deletedForSpace.count) usage=\(result.usageAfter) quota=\(result.quotaBytes) cause=\(causeText)"
    }

    private static func logRetentionCheck(_ result: RetentionRunResult) {
        NSLog("%@", retentionLogLine(for: result))
    }

    /// Run one retention check. Fixed order:
    /// 1. Time rule: delete all unpinned items with `age > retentionDays × 86400` (strictly
    ///    greater), oldest first; attachments removed; reclaim + re-measure.
    /// 2. Space rule: if measured usage > quota, protect pinned items, oversized single cards
    ///    (own estimate > quota) and (for `.save`) `keepItemID`; if `baseOverhead + protected`
    ///    already exceeds quota, delete nothing; otherwise delete oldest unpinned candidates
    ///    one by one (reclaim + re-measure each step) until `usage ≤ quota`.
    /// Logs one `retention check ...` line via NSLog.
    @discardableResult
    public func enforceRetention(now: Date = Date(), trigger: RetentionTrigger, keepItemID: String? = nil) throws -> RetentionRunResult {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try enforceRetentionUnlocked(now: now, trigger: trigger, keepItemID: keepItemID)
    }

    func enforceRetentionUnlocked(now: Date, trigger: RetentionTrigger, keepItemID: String?) throws -> RetentionRunResult {
        let prefs = try loadPreferencesUnlocked()
        let limits = prefs.limits
        let result = try performRetentionUnlocked(now: now, trigger: trigger, keepItemID: keepItemID, limits: limits)
        Self.logRetentionCheck(result)
        return result
    }

    private func performRetentionUnlocked(now: Date, trigger: RetentionTrigger, keepItemID: String?, limits: RetentionLimits) throws -> RetentionRunResult {
        let quota = limits.diskQuotaBytes
        let protectedKeepID: String? = (trigger == .save) ? keepItemID : nil
        let usageBefore = try measureDiskUsageUnlocked().totalBytes
        var rows = try retentionRowsUnlocked()
        var deletedAttachments: [String] = []

        // 1. Time rule (strictly greater than D × 86400 seconds).
        let threshold = limits.retentionSeconds
        let expiredRows = rows.filter { row in
            guard !row.isPinned else { return false }
            if let protectedKeepID, row.id == protectedKeepID { return false }
            return now.timeIntervalSince(row.createdAt) > threshold
        }
        var deletedExpired: [ClipItem] = []
        if !expiredRows.isEmpty {
            let expiredIDs = expiredRows.map(\.id)
            var fullItems: [ClipItem] = []
            for id in expiredIDs {
                if let item = try itemUnlocked(id: id) { fullItems.append(item) }
            }
            deletedExpired = fullItems
            let expiredSet = Set(expiredIDs)
            let names: [String] = try transactionUnlocked {
                let atts = try deleteRowsUnlocked(itemIDs: expiredIDs)
                try clearSelectionIfDeletedUnlocked(expiredSet)
                return atts
            }
            for name in names where removeAttachmentFileIfUnreferenced(named: name) {
                deletedAttachments.append(name)
            }
            reclaimSpaceUnlocked()
        }
        var usage = try measureDiskUsageUnlocked().totalBytes

        // 2. Space rule.
        var deletedForSpace: [ClipItem] = []
        var cause: RetentionCause?
        var protectedBytes: Int64 = 0
        var protectedFloorBytes: Int64 = 0
        var stableProtectedBytes: Int64 = 0
        var oversizedIDs: [String] = []
        var oversizedBytes: Int64 = 0

        if usage > quota {
            rows = try retentionRowsUnlocked()
            let base = baseOverheadUnlocked()
            var pinnedIDs = Set<String>()
            var oversizedSet = Set<String>()
            var protectedSet = Set<String>()
            var attByID: [String: Int64] = [:]
            for row in rows {
                let att = attachmentActualBytesUnlocked(named: row.attachmentFile)
                attByID[row.id] = att
                if row.isPinned {
                    pinnedIDs.insert(row.id)
                    protectedSet.insert(row.id)
                    continue
                }
                let own = att + row.rowBytes
                if own > quota {
                    oversizedSet.insert(row.id)
                    oversizedIDs.append(row.id)
                    oversizedBytes = max(oversizedBytes, own)
                    protectedSet.insert(row.id)
                }
            }
            if let protectedKeepID, rows.contains(where: { $0.id == protectedKeepID }) {
                protectedSet.insert(protectedKeepID)
            }
            var protectedSum: Int64 = 0
            var stableSum: Int64 = 0
            for row in rows where protectedSet.contains(row.id) {
                let own = (attByID[row.id] ?? 0) + row.rowBytes
                protectedSum += own
                if pinnedIDs.contains(row.id) || oversizedSet.contains(row.id) { stableSum += own }
            }
            protectedBytes = protectedSum
            protectedFloorBytes = base + protectedSum
            stableProtectedBytes = stableSum
            let candidates = rows.filter { !protectedSet.contains($0.id) }

            if protectedFloorBytes > quota {
                // Feasibility precheck: never wipe old records if the protected set alone
                // already exceeds the quota.
                if pinnedIDs.isEmpty && !oversizedSet.isEmpty {
                    cause = .itemExceedsQuota
                } else {
                    cause = .protectedExceedsQuota
                }
            } else {
                for cand in candidates {
                    if usage <= quota { break }
                    guard let full = try itemUnlocked(id: cand.id) else { continue }
                    let singleSet: Set<String> = [cand.id]
                    try transactionUnlocked {
                        _ = try deleteRowsUnlocked(itemIDs: [cand.id])
                        try clearSelectionIfDeletedUnlocked(singleSet)
                    }
                    if let att = cand.attachmentFile, !att.isEmpty,
                       removeAttachmentFileIfUnreferenced(named: att) {
                        deletedAttachments.append(att)
                    }
                    reclaimSpaceUnlocked()
                    usage = try measureDiskUsageUnlocked().totalBytes
                    deletedForSpace.append(full)
                }
                if usage > quota {
                    cause = .unableToFit
                }
            }
        }
        return RetentionRunResult(trigger: trigger, retentionDays: limits.retentionDays, quotaBytes: quota,
                                  deletedExpired: deletedExpired, deletedForSpace: deletedForSpace,
                                  deletedAttachments: deletedAttachments, usageBefore: usageBefore,
                                  usageAfter: usage, cause: cause, protectedBytes: protectedBytes,
                                  protectedFloorBytes: protectedFloorBytes, stableProtectedBytes: stableProtectedBytes,
                                  oversizedItemIDs: oversizedIDs, oversizedItemBytes: oversizedBytes)
    }

    /// Classify over-limit state without deleting anything (used for no-confirm setting changes).
    private func noDeleteOverLimitResultUnlocked(trigger: RetentionTrigger, limits: RetentionLimits) throws -> RetentionRunResult {
        let quota = limits.diskQuotaBytes
        let usage = try measureDiskUsageUnlocked().totalBytes
        var cause: RetentionCause?
        var protectedBytes: Int64 = 0
        var protectedFloorBytes: Int64 = 0
        var stableProtectedBytes: Int64 = 0
        var oversizedIDs: [String] = []
        var oversizedBytes: Int64 = 0
        if usage > quota {
            let rows = try retentionRowsUnlocked()
            let base = baseOverheadUnlocked()
            var pinned = Set<String>()
            var oversized = Set<String>()
            var protected = Set<String>()
            var attByID: [String: Int64] = [:]
            for row in rows {
                let att = attachmentActualBytesUnlocked(named: row.attachmentFile)
                attByID[row.id] = att
                if row.isPinned {
                    pinned.insert(row.id)
                    protected.insert(row.id)
                    continue
                }
                let own = att + row.rowBytes
                if own > quota {
                    oversized.insert(row.id)
                    oversizedIDs.append(row.id)
                    oversizedBytes = max(oversizedBytes, own)
                    protected.insert(row.id)
                }
            }
            var sum: Int64 = 0
            for row in rows where protected.contains(row.id) {
                sum += (attByID[row.id] ?? 0) + row.rowBytes
            }
            protectedBytes = sum
            protectedFloorBytes = base + sum
            stableProtectedBytes = sum
            if protectedFloorBytes > quota {
                cause = (pinned.isEmpty && !oversized.isEmpty) ? .itemExceedsQuota : .protectedExceedsQuota
            } else {
                cause = .unableToFit
            }
        }
        return RetentionRunResult(trigger: trigger, retentionDays: limits.retentionDays, quotaBytes: quota,
                                  deletedExpired: [], deletedForSpace: [], deletedAttachments: [],
                                  usageBefore: usage, usageAfter: usage, cause: cause,
                                  protectedBytes: protectedBytes, protectedFloorBytes: protectedFloorBytes,
                                  stableProtectedBytes: stableProtectedBytes,
                                  oversizedItemIDs: oversizedIDs, oversizedItemBytes: oversizedBytes)
    }

    // MARK: Preview / change application

    /// Preview what changing to `newLimits` would delete, without deleting or modifying anything.
    public func planRetentionChange(to newLimits: RetentionLimits, now: Date = Date()) throws -> RetentionPlan {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        try validateLimits(newLimits)
        let prefs = try loadPreferencesUnlocked()
        return try buildRetentionPlanUnlocked(oldLimits: prefs.limits, newLimits: newLimits, now: now)
    }

    private func validateLimits(_ limits: RetentionLimits) throws {
        guard Preferences.isValidRetentionDays(limits.retentionDays) else {
            throw StoreError.invalidRetentionDays(limits.retentionDays)
        }
        guard Preferences.isValidDiskQuotaMB(limits.diskQuotaMB) else {
            throw StoreError.invalidDiskQuotaMB(limits.diskQuotaMB)
        }
    }

    private func buildRetentionPlanUnlocked(oldLimits: RetentionLimits, newLimits: RetentionLimits,
                                            now: Date) throws -> RetentionPlan {
        let quota = newLimits.diskQuotaBytes
        let usageNow = try measureDiskUsageUnlocked().totalBytes
        let items = try orderedItemsOldestFirstUnlocked()
        let totalCount = items.count
        let pinnedCount = items.filter(\.isPinned).count
        let base = baseOverheadUnlocked()
        var attCache: [String: Int64] = [:]
        func att(_ item: ClipItem) -> Int64 {
            guard let name = item.attachmentFile, !name.isEmpty else { return 0 }
            if let cached = attCache[name] { return cached }
            let value = attachmentActualBytesUnlocked(named: name)
            attCache[name] = value
            return value
        }
        func own(_ item: ClipItem) -> Int64 { att(item) + Self.estimatedRowBytes(for: item) }

        let threshold = newLimits.retentionSeconds
        let expired = items.filter { !$0.isPinned && now.timeIntervalSince($0.createdAt) > threshold }
        let expiredIDs = Set(expired.map(\.id))
        let remaining = items.filter { !expiredIDs.contains($0.id) }

        var protectedIDs = Set<String>()
        var oversizedIDs = Set<String>()
        var pinnedSet = Set<String>()
        for item in remaining {
            if item.isPinned {
                pinnedSet.insert(item.id)
                protectedIDs.insert(item.id)
            } else if own(item) > quota {
                oversizedIDs.insert(item.id)
                protectedIDs.insert(item.id)
            }
        }
        var protectedSum: Int64 = 0
        for item in remaining where protectedIDs.contains(item.id) {
            protectedSum += own(item)
        }

        var freed: Int64 = expired.reduce(0) { $0 + own($1) }
        var estimated = max(base, usageNow - freed)
        var overQuota: [ClipItem] = []
        var protectedExceedsQuota = false
        if estimated > quota {
            if base + protectedSum > quota {
                protectedExceedsQuota = true
            } else {
                let candidates = remaining.filter { !protectedIDs.contains($0.id) }
                for cand in candidates {
                    if estimated <= quota { break }
                    overQuota.append(cand)
                    freed += own(cand)
                    estimated = max(base, usageNow - freed)
                }
            }
        }
        let toDelete = expired + overQuota
        let estimatedAfter = max(base, usageNow - freed)
        return RetentionPlan(oldLimits: oldLimits, newLimits: newLimits, usageNow: usageNow,
                             totalCount: totalCount, pinnedCount: pinnedCount, protectedCount: protectedIDs.count,
                             expiredItems: expired, overQuotaItems: overQuota, itemsToDelete: toDelete,
                             estimatedFreedBytes: freed, estimatedUsageAfter: estimatedAfter,
                             protectedExceedsQuota: protectedExceedsQuota)
    }

    /// Apply new retention limits.
    /// - If the plan would delete items and `confirmed == false`: returns `.confirmationRequired`
    ///   and changes nothing (preferences, items, attachments all untouched).
    /// - If the plan would delete items and `confirmed == true`: runs the real cleanup with
    ///   the new limits, persists the new limits, returns `.applied`.
    /// - If the plan deletes nothing (raise, or lowering with nothing deletable): persists the
    ///   new limits immediately without deleting any data, returns `.applied` (may carry a
    ///   `cause` for the over-limit warning).
    public func applyRetentionChange(to newLimits: RetentionLimits, confirmed: Bool, now: Date = Date()) throws -> RetentionChangeResult {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        try validateLimits(newLimits)
        let prefsBefore = try loadPreferencesUnlocked()
        let plan = try buildRetentionPlanUnlocked(oldLimits: prefsBefore.limits, newLimits: newLimits, now: now)
        if plan.requiresConfirmation && !confirmed {
            return .confirmationRequired(plan)
        }
        var prefs = try loadPreferencesUnlocked()
        prefs.retentionDays = newLimits.retentionDays
        prefs.diskQuotaMB = newLimits.diskQuotaMB
        if !plan.requiresConfirmation {
            try writePreferencesJSONUnlocked(prefs)
            let result = try noDeleteOverLimitResultUnlocked(trigger: .settings, limits: newLimits)
            Self.logRetentionCheck(result)
            return .applied(result)
        }
        let result = try performRetentionUnlocked(now: now, trigger: .settings, keepItemID: nil, limits: newLimits)
        // Re-load so selection cleared by the cleanup is persisted with the new preferences.
        var finalPrefs = try loadPreferencesUnlocked()
        finalPrefs.retentionDays = newLimits.retentionDays
        finalPrefs.diskQuotaMB = newLimits.diskQuotaMB
        try writePreferencesJSONUnlocked(finalPrefs)
        // The preferences write above lands in WAL; fold it and re-measure so the reported
        // usage matches the real post-change disk usage.
        _ = checkpointTruncateUnlocked()
        let finalUsage = (try? measureDiskUsageUnlocked().totalBytes) ?? result.usageAfter
        let finalResult = replacingUsageAfter(result, usageAfter: finalUsage)
        Self.logRetentionCheck(finalResult)
        return .applied(finalResult)
    }

    private func replacingUsageAfter(_ result: RetentionRunResult, usageAfter: Int64) -> RetentionRunResult {
        RetentionRunResult(trigger: result.trigger, retentionDays: result.retentionDays, quotaBytes: result.quotaBytes,
                           deletedExpired: result.deletedExpired, deletedForSpace: result.deletedForSpace,
                           deletedAttachments: result.deletedAttachments, usageBefore: result.usageBefore,
                           usageAfter: usageAfter, cause: result.cause, protectedBytes: result.protectedBytes,
                           protectedFloorBytes: result.protectedFloorBytes,
                           stableProtectedBytes: result.stableProtectedBytes,
                           oversizedItemIDs: result.oversizedItemIDs, oversizedItemBytes: result.oversizedItemBytes)
    }

    /// Convenience overload using the limits captured in a previously computed plan.
    public func applyRetentionChange(plan: RetentionPlan, confirmed: Bool, now: Date = Date()) throws -> RetentionChangeResult {
        try applyRetentionChange(to: plan.newLimits, confirmed: confirmed, now: now)
    }
}
