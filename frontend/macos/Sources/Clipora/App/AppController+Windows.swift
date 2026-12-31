import AppKit
import CliporaCore

extension CliporaAppController {
    // MARK: Quick Look / Preferences

    func openQuickLook(for itemID: String) {
        guard isLaunched, !isPrefsVisible, !dialogController.isOpen else { return }
        guard shelfController.shelfView.visibleItems.contains(where: { $0.id == itemID }) else { return }
        shelfController.shelfView.selectItem(itemID, scroll: true, persist: false)
        quickLook.open(for: itemID)
    }

    /// macOS keeps the keystroke check from launch, so permission granted while running needs a restart.
    /// If access was already there at launch, restarting will not help.
    var needsRestartForPaste: Bool {
        services.automation.axTrusted && !services.automation.canPostEvents && !trustedAtLaunch
    }

    /// Reopen this exact bundle once the current process has exited.
    func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open \"$2\"",
                          "sh", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        do {
            try task.run()
            NSApp.terminate(nil)
        } catch {
            toast.show(L("请手动退出并重新打开 Clipora", "Quit and reopen Clipora"), detail: error.localizedDescription, duration: 5)
        }
    }

    /// An update restarts Clipora only while nothing of it is in use and the Mac has been left alone
    /// for a minute: anything copied during the restart would be missing from the history.
    var isBusyForUpdate: Bool {
        guard let anyInput = CGEventType(rawValue: ~0) else { return true }
        return shelfController.isShown || isPrefsVisible || dialogController.isOpen || quickLook.isOpen
            || isMenuTracking || pendingPaste != nil || canUndo || NSApp.modalWindow != nil
            || CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput) < 60
    }

    func showAccessibilitySettings(request: Bool) {
        let automation = services.automation
        if request && needsRestartForPaste { return relaunch() }
        if request && automation.accessibilityStatus == .granted {
            preferencesController.refreshPermissionUI()
            refreshShelfState()
            return
        }
        // Neither the status-level shelf nor a floating panel should cover Settings.
        toast.hide()
        if shelfController.isShown { shelfController.hide(reactivate: false) }
        if preferencesController.isVisible { preferencesController.window.level = .normal }
        if request { automation.requestAccessibilityPermission(prompt: true) }
        // AX prompts are asynchronous and macOS may suppress repeated requests.
        if !automation.openAccessibilitySettings() {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = L("未能打开系统设置", "Could not open System Settings")
            alert.informativeText = L("请前往「系统设置」→「隐私与安全性」→「\(SystemPasteAutomation.permissionPaneName)」，打开 Clipora。若列表中没有它，点「+」添加正在使用的 Clipora.app。未授权时可手动按 ⌘V 粘贴。", "Enable Clipora in System Settings → Privacy & Security → \(SystemPasteAutomation.permissionPaneName). If missing, click + to add Clipora.app. You can also paste manually with ⌘V.")
            alert.runModal()
        }
    }

    func openPreferences(tab: PrefsTab) {
        guard isLaunched else { return }
        if quickLook.isOpen || dialogController.isOpen { return }
        handleUIOpenRetention()
        if shelfController.isShown { shelfController.hide(reactivate: false) }
        preferencesController.show(tab: tab)
    }

    func forceOpenPreferences(tab: PrefsTab) {
        guard isLaunched else { return }
        if quickLook.isOpen { quickLook.dismissForPaste() }
        if dialogController.isOpen { dialogController.dismissSilently() }
        handleUIOpenRetention()
        if shelfController.isShown { shelfController.hide(reactivate: false) }
        preferencesController.show(tab: tab)
    }
}
