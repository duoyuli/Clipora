import AppKit
import CliporaCore

extension PreferencesWindowController {
    // MARK: Retention actions

    func applyRetentionDays(_ days: Int) {
        guard let app else { return }
        let limits = RetentionLimits(retentionDays: days, diskQuotaMB: app.preferences.diskQuotaMB)
        applyRetentionLimits(limits)
    }

    func applyDiskQuotaMB(_ mb: Int) {
        guard let app else { return }
        let limits = RetentionLimits(retentionDays: app.preferences.retentionDays, diskQuotaMB: mb)
        applyRetentionLimits(limits)
    }

    func applyCustomRetentionDays(_ raw: String) {
        guard app != nil else { return }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(trimmed), Preferences.isValidRetentionDays(value) else {
            retentionPanel?.setDaysError(Preferences.retentionDaysValidationMessage)
            finalizePageLayout()
            return
        }
        retentionPanel?.setDaysError("")
        retentionPanel?.endEditing()
        applyRetentionDays(value)
    }

    func applyCustomDiskQuotaMB(_ raw: String) {
        guard app != nil else { return }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(trimmed), Preferences.isValidDiskQuotaMB(value) else {
            retentionPanel?.setQuotaError(Preferences.diskQuotaValidationMessage)
            finalizePageLayout()
            return
        }
        retentionPanel?.setQuotaError("")
        retentionPanel?.endEditing()
        applyDiskQuotaMB(value)
    }

    func applyRetentionLimits(_ newLimits: RetentionLimits) {
        guard let app else { return }
        let oldLimits = app.preferences.limits
        guard newLimits != oldLimits else {
            refreshAll()
            finalizePageLayout()
            return
        }
        do {
            let plan = try app.store.planRetentionChange(to: newLimits, now: Date())
            if plan.requiresConfirmation {
                presentRetentionChangeConfirmation(app: app, newLimits: newLimits, plan: plan)
            } else {
                let outcome = try app.store.applyRetentionChange(to: newLimits, confirmed: true, now: Date())
                switch outcome {
                case .applied(let result):
                    handleAppliedRetention(app: app, result: result, limits: newLimits)
                case .confirmationRequired(let freshPlan):
                    presentRetentionChangeConfirmation(app: app, newLimits: newLimits, plan: freshPlan)
                }
            }
        } catch let error as StoreError {
            retentionPanel?.setDaysError(error.message)
            retentionPanel?.setQuotaError(error.message)
            finalizePageLayout()
        } catch {
            app.showRetentionFailureToast(error)
            refreshAll()
            finalizePageLayout()
        }
    }

    private func presentRetentionChangeConfirmation(app: CliporaAppController, newLimits: RetentionLimits, plan: RetentionPlan) {
        let old = plan.oldLimits
        var lines: [String] = []
        lines.append(L("按新设置将删除 \(plan.itemsToDelete.count) 条未钉起的旧记录，保留 \(plan.keptCount) 条（其中 \(plan.pinnedCount) 条钉起），预计释放 \(Preferences.formatBytes(plan.estimatedFreedBytes))。", "Delete \(plan.itemsToDelete.count) unpinned items and keep \(plan.keptCount) (\(plan.pinnedCount) pinned), freeing about \(Preferences.formatBytes(plan.estimatedFreedBytes))."))
        lines.append(L("当前占用 \(Preferences.formatBytes(plan.usageNow))，共 \(plan.totalCount) 条。", "Currently using \(Preferences.formatBytes(plan.usageNow)) for \(plan.totalCount) items."))
        if old.retentionDays != newLimits.retentionDays {
            lines.append(L("保留天数：\(old.retentionDays) 天 → \(newLimits.retentionDays) 天", "Days to keep: \(old.retentionDays) → \(newLimits.retentionDays)"))
        }
        if old.diskQuotaMB != newLimits.diskQuotaMB {
            lines.append(L("磁盘上限：\(Preferences.formatQuota(old.diskQuotaMB)) → \(Preferences.formatQuota(newLimits.diskQuotaMB))", "Storage limit: \(Preferences.formatQuota(old.diskQuotaMB)) → \(Preferences.formatQuota(newLimits.diskQuotaMB))"))
        }
        app.dialogController.presentConfirm(
            title: L("应用新的保留规则？", "Apply new history limits?"),
            message: lines.joined(separator: "\n"),
            confirmLabel: L("清理并应用", "Clean Up and Apply"),
            cancelLabel: L("取消", "Cancel"),
            danger: true,
            onConfirm: { [weak self, weak app] in
                guard let self, let app else { return }
                do {
                    let outcome = try app.store.applyRetentionChange(to: newLimits, confirmed: true, now: Date())
                    switch outcome {
                    case .applied(let result):
                        self.handleAppliedRetention(app: app, result: result, limits: newLimits)
                    case .confirmationRequired(let freshPlan):
                        self.presentRetentionChangeConfirmation(app: app, newLimits: newLimits, plan: freshPlan)
                    }
                } catch {
                    app.showRetentionFailureToast(error)
                    self.refreshAll()
                    self.finalizePageLayout()
                }
            },
            onCancel: { [weak self] in
                self?.refreshAll()
                self?.finalizePageLayout()
            }
        )
    }

    private func handleAppliedRetention(app: CliporaAppController, result: RetentionRunResult, limits: RetentionLimits) {
        app.reloadPreferencesFromStore()
        app.resetOverLimitNotification()
        app.refreshShelfData()
        refreshAll()
        finalizePageLayout()
        if result.deletedCount > 0 {
            app.showSettingsAppliedToast(result, limits: limits)
        } else {
            app.showSettingsUpdatedToast(result, limits: limits)
        }
    }

    @objc func clearHistoryTapped(_ sender: Any?) {
        guard let app else { return }
        do {
            let plan = try app.store.planClearHistory()
            if !plan.hasAnythingToClear {
                app.toast.show(plan.confirmationMessage, duration: 3.2)
                refreshAll()
                return
            }
            app.dialogController.presentConfirm(
                title: L("清除剪切历史？", "Clear clipboard history?"),
                message: plan.confirmationMessage,
                confirmLabel: L("清除", "Clear"),
                danger: true,
                onConfirm: { [weak app] in
                    guard let app else { return }
                    do {
                        let result = try app.store.clearHistory()
                        app.reloadPreferencesFromStore()
                        app.refreshShelfData()
                        self.refreshAll()
                        app.toast.show(result.message, duration: 4.2)
                    } catch {
                        app.showRetentionFailureToast(error)
                    }
                },
                onCancel: nil
            )
        } catch {
            app.showRetentionFailureToast(error)
        }
    }
}
