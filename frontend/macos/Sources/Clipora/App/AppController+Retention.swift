import AppKit
import CliporaCore

extension CliporaAppController {
    // MARK: Retention lifecycle

    /// Startup: run the startup retention check and register the
    /// 60 s periodic timer. Called from `applicationDidFinishLaunching` (and the offscreen harness).
    func startRetentionLifecycle() {
        do {
            let result = try store.enforceRetention(now: Date(), trigger: .startup)
            handleRetentionResult(result)
        } catch {
            NSLog("Clipora: startup retention failed: %@", "\(error)")
            if isLaunched { showRetentionFailureToast(error) }
        }
        startRetentionTimer()
    }

    private func startRetentionTimer() {
        stopRetentionTimer()
        let timer = Timer(timeInterval: 60.0, repeats: true) { [weak self] _ in
            self?.runPeriodicRetention()
        }
        timer.tolerance = 0
        RunLoop.main.add(timer, forMode: .common)
        retentionTimer = timer
        // Keep App Nap from throttling the periodic check while the app stays in the background.
        retentionActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated],
                                                                  reason: "Clipora retention periodic timer")
    }

    func stopRetentionTimer() {
        retentionTimer?.invalidate()
        retentionTimer = nil
        if let retentionActivity {
            ProcessInfo.processInfo.endActivity(retentionActivity)
            self.retentionActivity = nil
        }
    }

    /// One periodic retention tick (every 60 s; also driven directly by the offscreen harness).
    func runPeriodicRetention() {
        do {
            let result = try store.enforceRetention(now: Date(), trigger: .periodic)
            if result.didDelete {
                reloadPreferencesFromStore()
                refreshAfterRetentionChange()
            }
            handleRetentionResult(result)
        } catch {
            NSLog("Clipora: periodic retention failed: %@", "\(error)")
            if isLaunched { showRetentionFailureToast(error) }
        }
    }

    /// Clean up before showing the shelf / preferences.
    func handleUIOpenRetention() {
        do {
            let result = try store.enforceRetention(now: Date(), trigger: .uiOpen)
            if result.didDelete {
                reloadPreferencesFromStore()
                refreshAfterRetentionChange()
            }
            handleRetentionResult(result)
        } catch {
            NSLog("Clipora: uiOpen retention failed: %@", "\(error)")
            showRetentionFailureToast(error)
        }
    }

    /// Re-arm over-limit Toast suppression (after a settings change).
    func resetOverLimitNotification() {
        lastNotifiedOverLimitKey = nil
    }

    private func refreshAfterRetentionChange() {
        if isLaunched {
            shelfController.shelfView.reloadData(preferredSelection: shelfController.shelfView.selectedID, persist: false, resetScroll: false)
            updateStatusMenu()
        }
        if preferencesController.isVisible { preferencesController.refreshAll() }
    }

    /// Applies immediate Toast handling for an automatic/background retention result:
    /// only a newly-entered over-limit state notifies (once); normal cleanup is silent.
    func handleRetentionResult(_ result: RetentionRunResult) {
        if result.isOverQuota, let key = result.overLimitKey {
            guard lastNotifiedOverLimitKey != key else { return }
            lastNotifiedOverLimitKey = key
            toast.show(L("已超出磁盘上限", "Storage limit exceeded"), detail: overLimitDetail(for: result), duration: 6.0)
        } else {
            lastNotifiedOverLimitKey = nil
        }
    }

    func overLimitDetail(for result: RetentionRunResult) -> String {
        let quotaText = Preferences.formatBytes(result.quotaBytes)
        switch result.cause {
        case .itemExceedsQuota?:
            return L("这张卡片占用 \(Preferences.formatBytes(result.oversizedItemBytes))，超过上限 \(quotaText)，已保留；其他记录没有删除。请调高上限或手动删除这张卡片。", "This card uses \(Preferences.formatBytes(result.oversizedItemBytes)), above the \(quotaText) limit. All cards were kept. Increase the limit or delete this card.")
        case .protectedExceedsQuota?:
            let base = max(0, result.protectedFloorBytes - result.protectedBytes)
            let stableFloor = base + result.stableProtectedBytes
            if result.oversizedItemIDs.isEmpty && result.stableProtectedBytes > 0 && stableFloor > result.quotaBytes {
                return L("钉起的内容占用 \(Preferences.formatBytes(result.stableProtectedBytes))，超过上限 \(quotaText)。没有删除旧记录；请调高上限或取消钉起部分卡片。", "Pinned cards use \(Preferences.formatBytes(result.stableProtectedBytes)), above the \(quotaText) limit. Nothing was deleted. Raise the limit or unpin some cards.")
            }
            return L("即使删除所有未钉起的旧记录，占用仍会超过上限 \(quotaText)（钉起和超大卡片占 \(Preferences.formatBytes(result.protectedBytes))）。没有删除旧记录。", "Pinned and oversized cards use \(Preferences.formatBytes(result.protectedBytes)). Deleting other cards would still leave you over \(quotaText). Nothing was deleted.")
        case .unableToFit?, .none:
            return L("即使删除所有未钉起的旧记录，占用仍会超过上限 \(quotaText)（钉起和超大卡片占 \(Preferences.formatBytes(result.protectedBytes))）。没有删除旧记录。", "Pinned and oversized cards use \(Preferences.formatBytes(result.protectedBytes)). Deleting other cards would still leave you over \(quotaText). Nothing was deleted.")
        }
    }

    func showRetentionFailureToast(_ error: Error) {
        NSLog("Clipora: retention cleanup failed: %@", "\(error)")
        toast.show(L("清理历史记录失败", "Could not clean up history"), detail: error.localizedDescription, duration: 5.0)
    }

    /// Returns the Toast pieces for a successful settings action, appending the
    /// over-limit warning (and marking the over-limit state notified) when usage is still > quota.
    private func successToast(_ main: String, detail: String?, result: RetentionRunResult, duration: TimeInterval) -> (String, String?, TimeInterval) {
        guard result.isOverQuota, let key = result.overLimitKey else {
            return (main, detail, duration)
        }
        lastNotifiedOverLimitKey = key
        let warning = overLimitDetail(for: result)
        let combined: String
        if let detail, !detail.isEmpty { combined = detail + "\n" + warning } else { combined = warning }
        return (main, combined, 6.0)
    }

    func showSettingsAppliedToast(_ result: RetentionRunResult, limits: RetentionLimits) {
        let main = L("已应用保留规则：删除了 \(result.deletedCount) 条未钉起记录，释放 \(Preferences.formatBytes(result.freedBytes))", "Removed \(result.deletedCount) unpinned items and freed \(Preferences.formatBytes(result.freedBytes))")
        let detail = L("保留 \(limits.retentionDays) 天，磁盘上限 \(Preferences.formatQuota(limits.diskQuotaMB))", "Keep for \(limits.retentionDays) days, up to \(Preferences.formatQuota(limits.diskQuotaMB))")
        let pieces = successToast(main, detail: detail, result: result, duration: 3.8)
        toast.show(pieces.0, detail: pieces.1, duration: pieces.2)
    }

    func showSettingsUpdatedToast(_ result: RetentionRunResult, limits: RetentionLimits) {
        let main = L("已更新保留规则：保留 \(limits.retentionDays) 天，磁盘上限 \(Preferences.formatQuota(limits.diskQuotaMB))", "History settings updated to \(limits.retentionDays) days and \(Preferences.formatQuota(limits.diskQuotaMB))")
        let pieces = successToast(main, detail: nil, result: result, duration: 3.2)
        toast.show(pieces.0, detail: pieces.1, duration: pieces.2)
    }
}
