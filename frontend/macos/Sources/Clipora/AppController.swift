//
//  AppController.swift
//  Clipora
//
//  Composition root.
//  Owns the store, real system services (via ServicesBootstrap), preferences, status bar
//  item, hotkey registration and conflict handling, clipboard capture wiring, paste/copy
//  flow, delete-with-undo, native context menus and window controllers.
//

import AppKit
import Carbon
import CliporaCore

/// Small strong holder for an NSMenu delegate (NSMenu.delegate is weak).
private final class MenuTracker: NSObject, NSMenuDelegate {
    var onClose: (() -> Void)?
    func menuDidClose(_ menu: NSMenu) {
        onClose?()
    }
}

@objc(CliporaAppController)
final class CliporaAppController: NSObject, NSApplicationDelegate, CliporaRuntime, NSMenuDelegate {
    // MARK: CliporaRuntime

    let launchOptions: LaunchOptions
    let paths: AppPaths
    let store: SQLiteStore
    /// Real macOS system services from LiveSystemServicesFactory, created at one place
    /// (ServicesBootstrap). No stubs or overrides are ever installed in the shipping app.
    lazy var services: SystemServices = ServicesBootstrap.makeServices()

    private var _preferences: Preferences

    var preferences: Preferences {
        get { _preferences }
        set {
            let old = _preferences
            _preferences = newValue
            try? store.savePreferences(newValue)
            notifyPreferencesChanged(old: old)
        }
    }

    /// In-app updates. Idle in local builds, which have no update source.
    @MainActor lazy var updater: Updater = {
        // The new version must open the same library.
        let isolated = paths.dataDir != AppPaths(dataDir: AppPaths.defaultDataDir()).dataDir
        let updater = Updater(directory: paths.updatesDirectory,
                              arguments: isolated ? [AppPaths.dataDirArgument, paths.dataDir.path] : [],
                              automatic: _preferences.autoUpdate)
        updater.isBusy = { [weak self] in self?.isBusyForUpdate ?? true }
        updater.onChange = { [weak self] in
            guard let self, self.isPrefsVisible else { return }
            self.preferencesController.refreshUpdateUI()
        }
        return updater
    }()

    // MARK: UI controllers

    let toast = ToastController()
    lazy var shelfController: ShelfWindowController = ShelfWindowController(app: self)
    lazy var quickLook: QuickLookController = QuickLookController(app: self)
    lazy var dialogController: DialogController = DialogController(app: self)
    lazy var preferencesController: PreferencesWindowController = {
        let controller = PreferencesWindowController()
        controller.app = self
        return controller
    }()

    private(set) var statusItem: NSStatusItem?
    private(set) var statusMenu: NSMenu?
    private var activeMenuTracker: MenuTracker?
    private var isLaunched = false

    // Hotkey state
    private(set) var hotkeyResult: HotkeyRegistrationResult?
    private var trustedAtLaunch = false
    var isMenuTracking = false

    // Undo state (in-memory only; not persisted — UD-7)
    private enum UndoAction {
        case deleted(DeletedItemSnapshot)
        case removed(RemovedFromBoardSnapshot)
    }
    private var undoAction: UndoAction?
    private var undoTimer: Timer?
    var canUndo: Bool { undoAction != nil }

    // Retention lifecycle state
    private var retentionTimer: Timer?
    private var retentionActivity: NSObjectProtocol?
    private var lastNotifiedOverLimitKey: String?

    // MARK: Init

    init(options: LaunchOptions = .parse()) {
        self.launchOptions = options
        self.paths = options.paths
        do {
            self.store = try SQLiteStore(paths: options.paths)
        } catch {
            NSLog("Clipora: failed to open store at %@: %@", options.paths.dataDir.path, "\(error)")
            let fallbackDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("Clipora-fallback-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
            let fallbackPaths = AppPaths(dataDir: fallbackDir)
            if let fallback = try? SQLiteStore(paths: fallbackPaths) {
                self.store = fallback
            } else {
                fatalError(L("无法打开或创建 Clipora 数据目录：\(fallbackPaths.dataDir.path)", "Could not open or create the Clipora folder at \(fallbackPaths.dataDir.path)"))
            }
        }
        self._preferences = (try? self.store.loadPreferences()) ?? Preferences()
        super.init()
        toast.app = self
    }

    // MARK: NSApplicationDelegate

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        applyPresentation()
        // Force lazily created controllers now that self is fully initialized.
        _ = shelfController
        _ = quickLook
        _ = dialogController
        _ = preferencesController
        _ = services
        isLaunched = true

        if let recovery = store.recovery {
            NSLog("Clipora: recovered corrupted database: %@ (backup %@)", recovery.reason, recovery.backupDirectory.path)
        }

        // Legacy migration decision + startup retention check + 60 s periodic timer.
        // Startup never shows a migration dialog; pending/deferred states are not auto-cleaned.
        startRetentionLifecycle()

        // Reconcile launch-at-login preference with the real system status (read-only here).
        let systemEnabled = services.launchAtLogin.status == .enabled
        if _preferences.launchAtStartup != systemEnabled {
            _preferences.launchAtStartup = systemEnabled
            try? store.savePreferences(_preferences)
        }

        applyMenuBarVisibility()
        _ = registerHotkey()

        services.automation.startTracking()
        trustedAtLaunch = services.automation.axTrusted
        NSLog("Clipora direct=%d AX=%d CGPost=%d", _preferences.directPaste ? 1 : 0,
              services.automation.axTrusted ? 1 : 0, services.automation.canPostEvents ? 1 : 0)
        services.clipboard.start { [weak self] event in
            self?.handleClipboardEvent(event)
        }

        updater.start()

        let itemCount = (try? store.itemCount()) ?? 0
        NSLog("Clipora launched. dataDir=%@ items=%d openShelf=%d openPrefs=%d",
              paths.dataDir.path, itemCount, launchOptions.openShelf ? 1 : 0, launchOptions.openPrefs ? 1 : 0)

        if launchOptions.openShelf {
            DispatchQueue.main.async { [weak self] in
                self?.shelfController.show()
            }
        }
        if launchOptions.openPrefs {
            DispatchQueue.main.async { [weak self] in
                self?.forceOpenPreferences(tab: .general)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        shutdown()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Re-launching the app (Finder double click / `open`) reveals preferences even if the
        // menu-bar icon is hidden, so the icon can be restored (E-20 / AC-49).
        if isLaunched {
            DispatchQueue.main.async { [weak self] in
                self?.forceOpenPreferences(tab: .general)
            }
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: CliporaRuntime start/shutdown

    func start() {
        if !isLaunched { applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification)) }
    }

    func shutdown() {
        stopRetentionTimer()
        guard isLaunched || statusItem != nil || hotkeyResult != nil else {
            store.close()
            return
        }
        MainActor.assumeIsolated { updater.stop() }
        services.clipboard.stop()
        cancelPendingPaste()
        services.automation.stopTracking()
        services.hotkeys.unregister()
        undoTimer?.invalidate()
        undoTimer = nil
        if case .deleted(let snapshot)? = undoAction {
            try? store.finalizeDelete(snapshot)
        }
        undoAction = nil
        toast.hide()
        quickLook.dismissForPaste()
        dialogController.dismissSilently()
        if preferencesController.isVisible { preferencesController.closeSilently() }
        if shelfController.isShown { shelfController.forceCloseSilently() }
        removeStatusItem()
        store.close()
    }

    // MARK: Preferences helpers

    func updatePreferences(_ mutate: (inout Preferences) -> Void) {
        let old = _preferences
        var updated = _preferences
        mutate(&updated)
        _preferences = updated
        do {
            try store.savePreferences(updated)
        } catch {
            NSLog("Clipora: failed to save preferences: %@", "\(error)")
        }
        notifyPreferencesChanged(old: old)
    }

    private func applyPresentation() {
        InterfaceLanguage.current = preferences.language
        switch preferences.appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    private func refreshPresentation() {
        applyPresentation()
        // The settings panel is opened exclusively. Recreate hidden views whose static
        // labels and layer colors were captured at initialization.
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            if !shelfController.isShown { shelfController = ShelfWindowController(app: self) }
            if !quickLook.isOpen { quickLook = QuickLookController(app: self) }
            if !dialogController.isOpen { dialogController = DialogController(app: self) }
            preferencesController.refreshPresentation()
            updateStatusMenu()
        }
    }

    private func notifyPreferencesChanged(old: Preferences) {
        let new = _preferences
        if old.language != new.language || old.appearance != new.appearance {
            refreshPresentation()
        }
        if old.directPaste != new.directPaste { cancelPendingPaste() }
        if old.autoUpdate != new.autoUpdate { MainActor.assumeIsolated { updater.automatic = new.autoUpdate } }
        if isLaunched {
            if old.activation != new.activation || old.showMenuBarIcon != new.showMenuBarIcon {
                updateStatusMenu()
            }
            if old.alwaysPlainText != new.alwaysPlainText || old.directPaste != new.directPaste {
                shelfController.shelfView.refreshHints()
            }
        }
    }

    func reloadPreferencesFromStore() {
        let old = _preferences
        _preferences = (try? store.loadPreferences()) ?? _preferences
        notifyPreferencesChanged(old: old)
    }

    /// Called by preferences handlers after toggles/modifiers change the hints/conflict state.
    func refreshShelfState() {
        guard isLaunched else { return }
        shelfController.shelfView.refreshHints()
        shelfController.shelfView.refreshConflictBar()
        updateStatusMenu()
    }

    /// Called after store mutations (retention cleanup, clear, undo, pin, etc.) to refresh shelf & prefs counts.
    func refreshShelfData() {
        guard isLaunched else { return }
        shelfController.shelfView.reloadData(preferredSelection: shelfController.shelfView.selectedID, persist: false, resetScroll: false)
        if preferencesController.isVisible { preferencesController.refreshAll() }
        updateStatusMenu()
    }

    func onShelfVisibilityChanged() {
        updateStatusMenu()
    }

    func onPreferencesClosed() {
        // Return focus to the app the user came from.
        if !shelfController.isShown, let target = services.automation.lastExternalApp {
            services.automation.activate(target)
        }
    }

    var isPrefsVisible: Bool {
        isLaunched && preferencesController.isVisible
    }

    var toastWindowForEventHandling: NSWindow? { toast.panelWindow }

    // MARK: - Status bar

    func applyMenuBarVisibility() {
        if _preferences.showMenuBarIcon {
            if statusItem == nil { createStatusItem() }
        } else {
            removeStatusItem()
        }
        updateStatusMenu()
    }

    private func createStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = Self.makeStatusIcon()
            button.image?.isTemplate = true
            button.toolTip = AppIdentity.displayName
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        statusMenu = menu
        statusItem = item
        rebuildStatusMenu(menu)
    }

    private func removeStatusItem() {
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil
        statusMenu = nil
    }

    private func updateStatusMenu() {
        if let statusMenu { rebuildStatusMenu(statusMenu) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildStatusMenu(menu)
    }

    func rebuildStatusMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let activationLabel = effectiveHotkeyLabel()

        let toggleTitle: String
        if shelfController.isShown {
            toggleTitle = L("隐藏 Clipora", "Hide Clipora")
        } else {
            toggleTitle = L("显示 Clipora", "Show Clipora")
        }
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(statusToggleShelf(_:)), keyEquivalent: "")
        toggleItem.target = self
        toggleItem.attributedTitle = Self.menuTitleWithRightLabel(toggleTitle, right: activationLabel)
        menu.addItem(toggleItem)
        menu.addItem(.separator())

        let prefsItem = NSMenuItem(title: L("偏好设置…", "Settings…"), action: #selector(statusOpenPrefs(_:)), keyEquivalent: ",")
        prefsItem.keyEquivalentModifierMask = [.command]
        prefsItem.target = self
        menu.addItem(prefsItem)

        if let title = MainActor.assumeIsolated({ updateMenuTitle }) {
            let updateItem = NSMenuItem(title: title, action: #selector(statusUpdate(_:)), keyEquivalent: "")
            updateItem.target = self
            menu.addItem(updateItem)
        }

        menu.addItem(.separator())

        let aboutItem = NSMenuItem(title: L("关于 Clipora", "About Clipora"), action: #selector(statusShowAbout(_:)), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: L("退出 Clipora", "Quit Clipora"), action: #selector(statusQuit(_:)), keyEquivalent: "q")
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func effectiveHotkeyLabel() -> String {
        let combo = _preferences.activation
        if let result = hotkeyResult {
            switch result.status {
            case .registered:
                return combo.displayLabel
            case .conflict:
                return L("\(combo.displayLabel)（冲突未生效）", "\(combo.displayLabel) (conflict)")
            case .invalid, .failed:
                return L("\(combo.displayLabel)（未生效）", "\(combo.displayLabel) (inactive)")
            }
        }
        return combo.displayLabel
    }

    private static func menuTitleWithRightLabel(_ title: String, right: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: 236, options: [:])]
        paragraph.defaultTabInterval = 236
        let font = Fonts.system(13, .regular)
        let result = NSMutableAttributedString()
        result.append(NSAttributedString(string: title, attributes: [.font: font, .paragraphStyle: paragraph]))
        result.append(NSAttributedString(string: "\t" + right, attributes: [
            .font: Fonts.system(12, .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph
        ]))
        return result
    }

    /// Original template icon: a tray with a card peeking out (matches the app icon motif).
    private static func makeStatusIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            let card = NSBezierPath(roundedRect: NSRect(x: 5.5, y: 7.5, width: 7, height: 7.5), xRadius: 1.4, yRadius: 1.4)
            card.lineWidth = 1.4
            card.stroke()
            let tray = NSBezierPath()
            tray.move(to: NSPoint(x: 2.5, y: 8.5))
            tray.line(to: NSPoint(x: 3.6, y: 3.2))
            tray.curve(to: NSPoint(x: 5.2, y: 2.2), controlPoint1: NSPoint(x: 3.8, y: 2.5), controlPoint2: NSPoint(x: 4.4, y: 2.2))
            tray.line(to: NSPoint(x: 12.8, y: 2.2))
            tray.curve(to: NSPoint(x: 14.4, y: 3.2), controlPoint1: NSPoint(x: 13.6, y: 2.2), controlPoint2: NSPoint(x: 14.2, y: 2.5))
            tray.line(to: NSPoint(x: 15.5, y: 8.5))
            tray.lineWidth = 1.6
            tray.lineCapStyle = .round
            tray.lineJoinStyle = .round
            tray.stroke()
            let bar = NSBezierPath(roundedRect: NSRect(x: 5.2, y: 4.1, width: 7.6, height: 1.5), xRadius: 0.75, yRadius: 0.75)
            bar.fill()
            return true
        }
        return image
    }

    @objc private func statusToggleShelf(_ sender: Any?) {
        if makeWayForShelf() { shelfController.toggle() }
    }

    @objc private func statusOpenPrefs(_ sender: Any?) {
        openPreferences(tab: .general)
    }

    /// nil in local builds, which do not update themselves.
    @MainActor private var updateMenuTitle: String? {
        guard updater.enabled else { return nil }
        let new = updater.latest?.version ?? ""
        switch updater.state {
        case .ready: return L("重启并更新到 \(new)", "Restart to Update to \(new)")
        case .available: return L("有新版本 \(new)…", "Version \(new) Available…")
        default: return L("检查更新…", "Check for Updates…")
        }
    }

    @MainActor @objc private func statusUpdate(_ sender: Any?) {
        if updater.state == .ready {
            Task { await updater.installNow() }
        } else {
            openPreferences(tab: .general)
            if updater.state != .available { Task { await updater.check() } }
        }
    }

    @objc private func statusShowAbout(_ sender: Any?) {
        dialogController.presentAbout()
    }

    @objc private func statusQuit(_ sender: Any?) {
        NSApp.terminate(nil)
    }

    // MARK: - Global hotkey

    var activeHotkeyConflict: HotkeyConflictInfo? {
        guard let result = hotkeyResult, result.status == .conflict else { return nil }
        return result.conflict ?? services.hotkeys.probeConflict(for: _preferences.activation)
    }

    var hotkeyFailureMessage: String? {
        guard let result = hotkeyResult else { return nil }
        if result.status == .failed || result.status == .invalid {
            return result.message ?? L("快捷键注册失败，请换一个组合。", "Shortcut unavailable. Try another combination.")
        }
        return nil
    }

    var isHotkeyRegistered: Bool { hotkeyResult?.status == .registered }

    @discardableResult
    func registerHotkey() -> HotkeyRegistrationResult {
        // Always clear the previous registration first so a conflicting new choice never leaves
        // the old shortcut active behind the user's back.
        services.hotkeys.unregister()
        let combo = _preferences.activation
        let result = services.hotkeys.register(combo) { [weak self] in
            self?.handleHotkeyToggle()
        }
        hotkeyResult = result
        if result.status == .conflict {
            let info = result.conflict
            NSLog("Clipora: hotkey %@ not registered — legacy Paste conflict (%@)", combo.displayLabel, info?.message ?? "")
        } else if result.status == .failed || result.status == .invalid {
            NSLog("Clipora: hotkey %@ failed: %@", combo.displayLabel, result.message ?? "")
        }
        updateStatusMenu()
        if isLaunched {
            shelfController.shelfView.refreshConflictBar()
            shelfController.shelfView.needsLayout = true
            shelfController.shelfView.layoutSubtreeIfNeeded()
        }
        return result
    }

    private func handleHotkeyToggle() {
        if quickLook.isOpen {
            quickLook.close()
            return
        }
        guard makeWayForShelf() else { return }
        shelfController.toggle()
    }

    /// Settings and About never block the shelf: they close. Only a dialog waiting for an answer does.
    private func makeWayForShelf() -> Bool {
        if dialogController.isOpen {
            guard dialogController.isAbout else {
                dialogController.focusWindow()
                return false
            }
            dialogController.dismissSilently()
        }
        if isPrefsVisible {
            // Pressing the current shortcut while recording keeps it.
            if preferencesController.isRecording {
                preferencesController.cancelRecording()
                return false
            }
            preferencesController.closeSilently()
        }
        return true
    }

    func applyActivationShortcut(_ combo: KeyCombo) -> HotkeyRegistrationResult {
        updatePreferences { $0.activation = combo }
        let result = registerHotkey()
        if isPrefsVisible { preferencesController.refreshAll() }
        return result
    }

    func applyAlternativeShortcut(_ combo: KeyCombo) {
        if let error = _preferences.validateActivation(combo) {
            toast.show(error.message)
            return
        }
        let result = applyActivationShortcut(combo)
        if result.status == .registered {
            toast.show(L("激活快捷键已改为 \(combo.displayLabel)", "Shortcut set to \(combo.displayLabel)"))
        } else if result.status == .conflict {
            toast.show(L("该组合仍与旧版 Paste 冲突", "This shortcut still conflicts with Paste"), detail: result.conflict?.message, duration: 4.5)
        } else {
            toast.show(result.message ?? L("快捷键注册失败，请换一个组合。", "Shortcut unavailable. Try another combination."), duration: 4.5)
        }
    }

    // MARK: - Clipboard capture

    private func handleClipboardEvent(_ event: ClipboardEvent) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.handleClipboardEvent(event) }
            return
        }
        let facade = ClipParserFacade()
        let outcome = facade.evaluate(event, preferences: _preferences, lastOwnWriteChangeCount: nil)
        if let clip = outcome.clip {
            NSLog("Clipora capture: kind=%@ bytes=%d source=%@", clip.kind.rawValue, clip.byteSize, clip.sourceName)
            do {
                let result = try store.save(clip)
                let cleanup = result.cleanup
                if let selected = _preferences.selectedItemID,
                   cleanup.deletedExpired.contains(where: { $0.id == selected }) || cleanup.deletedForSpace.contains(where: { $0.id == selected }) {
                    reloadPreferencesFromStore()
                }
                if shelfController.isShown {
                    shelfController.shelfView.reloadData(preferredSelection: shelfController.shelfView.selectedID, persist: false, resetScroll: false)
                }
                if preferencesController.isVisible { preferencesController.refreshAll() }
                // Over-limit Toasts are throttled per stable over-limit state; normal cleanup is silent.
                handleRetentionResult(cleanup)
            } catch {
                NSLog("Clipora capture save failed: %@", "\(error)")
            }
        } else if let rejection = outcome.rejection {
            // Never log clipboard content — only the reason summary.
            NSLog("Clipora capture skipped: %@", rejection.summary)
        }
    }

    // MARK: - Quick Look / Preferences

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
    private var isBusyForUpdate: Bool {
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
        presentPendingMigrationIfNeeded()
    }

    func forceOpenPreferences(tab: PrefsTab) {
        guard isLaunched else { return }
        if quickLook.isOpen { quickLook.dismissForPaste() }
        if dialogController.isOpen { dialogController.dismissSilently() }
        handleUIOpenRetention()
        if shelfController.isShown { shelfController.hide(reactivate: false) }
        preferencesController.show(tab: tab)
        presentPendingMigrationIfNeeded()
    }

    // MARK: - Retention lifecycle

    /// Startup: decide legacy migration, run the startup retention check and register the
    /// 60 s periodic timer. Called from `applicationDidFinishLaunching` (and the offscreen harness).
    func startRetentionLifecycle() {
        let now = Date()
        do {
            let outcome = try store.migrateLegacyPreferencesIfNeeded(now: now)
            reloadPreferencesFromStore()
            switch outcome {
            case .notLegacy:
                break
            case .migratedDirectly(let plan):
                NSLog("Clipora: legacy preferences migrated directly (total=%d wouldDelete=%d)",
                      plan.totalCount, plan.itemsToDelete.count)
            case .pendingConfirmation(let plan):
                NSLog("Clipora: legacy preferences pending confirmation (total=%d wouldDelete=%d)",
                      plan.totalCount, plan.itemsToDelete.count)
            case .deferred(let plan):
                NSLog("Clipora: legacy preferences deferred (total=%d wouldDelete=%d)",
                      plan.totalCount, plan.itemsToDelete.count)
            }
        } catch {
            NSLog("Clipora: legacy preference migration failed: %@", "\(error)")
            reloadPreferencesFromStore()
        }
        // Active rules clean up on startup; pending/deferred are skipped inside the store.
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

    private func stopRetentionTimer() {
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
            guard !result.wasSkipped else { return }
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
    /// Pending/deferred states are skipped by the store; active rules run before the UI renders.
    func handleUIOpenRetention() {
        do {
            let result = try store.enforceRetention(now: Date(), trigger: .uiOpen)
            guard !result.wasSkipped else { return }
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

    /// Re-arm over-limit Toast suppression (after a settings change or migration resolution).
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
        guard !result.wasSkipped else { return }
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

    /// Returns the Toast pieces for a successful settings/migration action, appending the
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

    func showMigrationEnabledToast(_ result: RetentionRunResult) {
        let main = L("已启用新的保留规则：删除了 \(result.deletedCount) 条未钉起记录，释放 \(Preferences.formatBytes(result.freedBytes))", "New limits applied. Removed \(result.deletedCount) unpinned items and freed \(Preferences.formatBytes(result.freedBytes))")
        let pieces = successToast(main, detail: nil, result: result, duration: 3.8)
        toast.show(pieces.0, detail: pieces.1, duration: pieces.2)
    }

    func showDeferredEnabledToast(_ result: RetentionRunResult) {
        let main = L("已启用新的保留规则", "New history limits enabled")
        let pieces = successToast(main, detail: nil, result: result, duration: 3.2)
        toast.show(pieces.0, detail: pieces.1, duration: pieces.2)
    }

    static func migrationConfirmationMessage(for plan: RetentionPlan) -> String {
        L("旧版的条数上限已取消，新的默认规则是保留 30 天、磁盘上限 2 GB。\n按新规则将删除 \(plan.itemsToDelete.count) 条未钉起的旧记录，保留 \(plan.keptCount) 条（其中 \(plan.pinnedCount) 条钉起），预计释放 \(Preferences.formatBytes(plan.estimatedFreedBytes))。\n取消不会删除任何记录，新规则暂不启用；之后可在 偏好设置 › 历史记录 中预览并启用。", "The item limit has been replaced by defaults of 30 days and 2 GB.\nThis will delete \(plan.itemsToDelete.count) unpinned items and keep \(plan.keptCount) (including \(plan.pinnedCount) pinned), freeing about \(Preferences.formatBytes(plan.estimatedFreedBytes)).\nChoose Later to keep all items and leave cleanup disabled. Review these limits in Settings → History.")
    }

    /// First time the shelf or preferences opens in the pending legacy state, show the §7.3
    /// migration confirmation dialog. Never auto-shown at startup; deferred never re-prompts.
    func presentPendingMigrationIfNeeded() {
        guard !dialogController.isOpen else { return }
        let state = (try? store.retentionSetupState()) ?? _preferences.retentionSetup
        guard state == .pendingConfirmation else { return }
        do {
            switch try store.migrateLegacyPreferencesIfNeeded(now: Date()) {
            case .pendingConfirmation(let plan):
                reloadPreferencesFromStore()
                presentMigrationConfirmation(plan: plan)
            case .migratedDirectly:
                // History changed while pending so the defaults would delete nothing: finish directly.
                reloadPreferencesFromStore()
                refreshAfterRetentionChange()
            case .deferred:
                reloadPreferencesFromStore()
                refreshAfterRetentionChange()
            case .notLegacy:
                reloadPreferencesFromStore()
            }
        } catch {
            showRetentionFailureToast(error)
        }
    }

    private func presentMigrationConfirmation(plan: RetentionPlan) {
        dialogController.presentConfirm(
            title: L("启用新的保留规则并清理旧历史？", "Enable new limits and clean up history?"),
            message: Self.migrationConfirmationMessage(for: plan),
            confirmLabel: L("清理并启用", "Clean Up and Enable"),
            cancelLabel: L("暂不清理", "Later"),
            danger: true,
            onConfirm: { [weak self] in self?.confirmPendingMigration() },
            onCancel: { [weak self] in self?.declinePendingMigration() }
        )
    }

    private func confirmPendingMigration() {
        do {
            let result = try store.resolvePendingRetention(confirm: true, now: Date())
            reloadPreferencesFromStore()
            resetOverLimitNotification()
            refreshAfterRetentionChange()
            showMigrationEnabledToast(result)
        } catch {
            showRetentionFailureToast(error)
            reloadPreferencesFromStore()
            refreshAfterRetentionChange()
        }
    }

    private func declinePendingMigration() {
        do {
            _ = try store.resolvePendingRetention(confirm: false, now: Date())
            reloadPreferencesFromStore()
            refreshAfterRetentionChange()
        } catch {
            showRetentionFailureToast(error)
        }
    }

    // MARK: - Paste / copy

    func paste(item: ClipItem, plain: Bool) {
        guard pendingPaste == nil || shelfController.isShown else { return }
        let prefs = _preferences
        let plainRequested = plain || prefs.alwaysPlainText
        let mode: PasteMode = (plainRequested && item.kind != .image) ? .plainText : .original
        let payload = store.attachmentData(for: item)
        cancelPendingPaste()
        let origin = shelfController.pasteTarget

        // Close quick look + shelf immediately (before activating the target app).
        quickLook.dismissForPaste()
        if shelfController.isShown { shelfController.hide(reactivate: false) }

        let write = services.pasteboard.write(item: item, payloadData: payload, mode: mode)
        var notices = write.notices
        if item.kind == .image && plainRequested {
            let notice = L("图片无纯文本形式，已复制原图", "Images have no plain text. Original copied.")
            if !notices.contains(notice) { notices.append(notice) }
        }

        guard write.didWrite else {
            let text = notices.isEmpty ? L("无法复制该内容", "Could not copy this item") : notices.joined(separator: "\n")
            toast.show(text, duration: 4.6)
            return
        }

        updatePreferences { $0.selectedItemID = item.id }

        let restored = origin?.restore(using: services.automation) == true
        if let issue = pastePermissionIssue {
            showCopyFallback(issue, notices: notices, settings: prefs.directPaste)
        } else if restored, let origin {
            pendingPaste = origin
            awaitFocus(origin, count: write.changeCount, notices: notices, deadline: .now() + 1.2)
        } else {
            showCopyFallback(L("原应用已退出或无法切回", "Could not return to the previous app"), notices: notices)
        }
    }

    private var pendingPaste: PasteTarget?
    func cancelPendingPaste() { pendingPaste = nil }

    private var pastePermissionIssue: String? {
        guard _preferences.directPaste else { return L("Direct Paste 已关闭", "Direct Paste is off") }
        if !services.automation.axTrusted { return L("直接粘贴需要「\(SystemPasteAutomation.permissionPaneName)」权限", "Direct Paste needs \(SystemPasteAutomation.permissionPaneName) permission") }
        if !services.automation.canPostEvents { return needsRestartForPaste
            ? L("已授权，重启 Clipora 后即可直接粘贴", "Permission granted. Restart Clipora to paste directly.")
            : L("系统未允许发送按键，请移除 Clipora 后重新授权", "Keystrokes are blocked. Remove Clipora from the list and add it again.") }
        return nil
    }

    private func awaitFocus(_ target: PasteTarget, count: Int, notices: [String], deadline: DispatchTime,
                            wasFocused: Bool = false) {
        guard pendingPaste === target else { return }
        guard services.pasteboard.stillOwnsWrite(count) else {
            cancelPendingPaste()
            toast.show(L("剪贴板已更新，已取消自动粘贴", "Clipboard changed. Automatic paste canceled."), detail: L("请重新选择卡片", "Select the card again"))
            return
        }
        if let issue = pastePermissionIssue {
            cancelPendingPaste()
            showCopyFallback(issue, notices: notices, settings: _preferences.directPaste)
            return
        }
        let focused = target.focused
        guard target.valid, DispatchTime.now() < deadline, !wasFocused || focused else {
            cancelPendingPaste()
            showCopyFallback(L("原应用未获得焦点或已切换", "The previous app lost focus"), notices: notices)
            return
        }
        // Require two consecutive foreground samples. Never retry a posted pair.
        if !focused || !wasFocused {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) { [weak self] in
                self?.awaitFocus(target, count: count, notices: notices, deadline: deadline, wasFocused: focused)
            }
            return
        }
        let posted = services.automation.simulatePasteKeystroke(to: target.info.pid) {
            self.pendingPaste === target && target.focused && self._preferences.directPaste &&
                self.services.pasteboard.stillOwnsWrite(count)
        }
        cancelPendingPaste()
        if posted {
            toast.show(L("已向 \(target.info.name) 发送 ⌘V", "Sent ⌘V to \(target.info.name)"), detail: notices.isEmpty ? nil : notices.joined(separator: "\n"), duration: 2)
        } else if !services.pasteboard.stillOwnsWrite(count) {
            toast.show(L("剪贴板已更新，请重新选择卡片", "Clipboard changed. Select the card again."))
        } else {
            showCopyFallback(pastePermissionIssue ?? L("焦点已变或无法发送按键", "Focus changed or the keystroke failed"), notices: notices, settings: pastePermissionIssue != nil)
        }
    }

    private func showCopyFallback(_ reason: String, notices: [String], settings: Bool = false) {
        toast.show(L("已复制到剪贴板 · 请在原应用按 ⌘V", "Copied. Press ⌘V in the previous app."), detail: ([reason] + notices).joined(separator: "\n"),
                   duration: settings ? 5 : 3.8, settingsLabel: settings ? L("打开系统设置", "Open System Settings") : nil,
                   onSettings: { [weak self] in self?.showAccessibilitySettings(request: false) })
    }

    func copy(item: ClipItem) {
        let prefs = _preferences
        let plainRequested = prefs.alwaysPlainText
        let mode: PasteMode = (plainRequested && item.kind != .image) ? .plainText : .original
        let payload = store.attachmentData(for: item)
        cancelPendingPaste()
        let origin = shelfController.pasteTarget
        let targetNow = origin?.info

        quickLook.dismissForPaste()
        if shelfController.isShown { shelfController.hide(reactivate: false) }

        let write = services.pasteboard.write(item: item, payloadData: payload, mode: mode)
        var notices = write.notices
        if item.kind == .image && plainRequested {
            let notice = L("图片无纯文本形式，已复制原图", "Images have no plain text. Original copied.")
            if !notices.contains(notice) { notices.append(notice) }
        }
        if write.didWrite {
            updatePreferences { $0.selectedItemID = item.id }
            _ = origin?.restore(using: services.automation)
            let main = targetNow.map { L("已复制到剪贴板 · 在 \($0.name) 中按 ⌘V 粘贴", "Copied. Press ⌘V in \($0.name).") } ?? L("已复制到剪贴板", "Copied to clipboard")
            toast.show(main, detail: notices.isEmpty ? nil : notices.joined(separator: "\n"), duration: 3.8)
        } else {
            let text = notices.isEmpty ? L("无法复制该内容", "Could not copy this item") : notices.joined(separator: "\n")
            toast.show(text, duration: 4.2)
        }
    }

    // MARK: - Delete & undo

    func deleteItem(_ item: ClipItem) {
        let board = shelfController.shelfView.currentBoard
        let visible = shelfController.shelfView.visibleItems
        guard let idx = visible.firstIndex(where: { $0.id == item.id }) else { return }
        let neighbor: String? = (idx + 1 < visible.count) ? visible[idx + 1].id : (idx > 0 ? visible[idx - 1].id : nil)

        // Only one undo window at a time: finalize any previous pending delete immediately.
        finalizePendingUndo()

        do {
            if board.isCustom {
                guard let snapshot = try store.removeItemFromBoard(itemID: item.id, boardID: board.id) else { return }
                updatePreferences { $0.selectedItemID = neighbor }
                shelfController.shelfView.reloadData(preferredSelection: neighbor, persist: false, resetScroll: false)
                if quickLook.isOpen && quickLook.currentItem?.id == item.id { quickLook.dismissForPaste() }
                setUndo(.removed(snapshot))
                toast.show(L("已从「\(board.name)」移除「\(item.displayTitle)」", "Removed “\(item.displayTitle)” from “\(board.name)”"), duration: 7.0, actionLabel: L("撤销", "Undo"), onAction: { [weak self] in
                    self?.performUndo()
                })
            } else {
                guard let snapshot = try store.deleteItem(id: item.id) else { return }
                updatePreferences { $0.selectedItemID = neighbor }
                shelfController.shelfView.reloadData(preferredSelection: neighbor, persist: false, resetScroll: false)
                if quickLook.isOpen && quickLook.currentItem?.id == item.id { quickLook.dismissForPaste() }
                setUndo(.deleted(snapshot))
                toast.show(L("已删除「\(item.displayTitle)」", "Deleted “\(item.displayTitle)”"), duration: 7.0, actionLabel: L("撤销", "Undo"), onAction: { [weak self] in
                    self?.performUndo()
                })
            }
            if preferencesController.isVisible { preferencesController.refreshAll() }
        } catch {
            toast.show(L("删除失败：\(error.localizedDescription)", "Could not delete item. \(error.localizedDescription)"))
            shelfController.shelfView.reloadData(preferredSelection: shelfController.shelfView.selectedID, persist: false, resetScroll: false)
        }
    }

    private func setUndo(_ action: UndoAction) {
        undoTimer?.invalidate()
        undoAction = action
        let timer = Timer(timeInterval: 7.0, repeats: false) { [weak self] _ in
            self?.finalizePendingUndo()
        }
        RunLoop.main.add(timer, forMode: .common)
        undoTimer = timer
    }

    /// Commit a pending delete after the undo window closed (or when a new delete supersedes it).
    private func finalizePendingUndo() {
        undoTimer?.invalidate()
        undoTimer = nil
        guard let action = undoAction else { return }
        undoAction = nil
        if case .deleted(let snapshot) = action {
            try? store.finalizeDelete(snapshot)
        }
    }

    func performUndo() {
        guard let action = undoAction else { return }
        undoTimer?.invalidate()
        undoTimer = nil
        undoAction = nil
        do {
            switch action {
            case .deleted(let snapshot):
                let restored = try store.undoDelete(snapshot)
                reloadPreferencesFromStore()
                let preferred = _preferences.selectedItemID ?? restored.id
                shelfController.shelfView.reloadData(preferredSelection: preferred, persist: true, resetScroll: false)
                toast.show(L("已撤销", "Undone"))
            case .removed(let snapshot):
                let restored = try store.undoRemoveFromBoard(snapshot)
                reloadPreferencesFromStore()
                let preferred = snapshot.wasSelected ? snapshot.itemID : (shelfController.shelfView.selectedID ?? restored.id)
                shelfController.shelfView.reloadData(preferredSelection: preferred, persist: true, resetScroll: false)
                toast.show(L("已撤销", "Undone"))
            }
            if preferencesController.isVisible { preferencesController.refreshAll() }
        } catch {
            toast.show(L("撤销失败：\(error.localizedDescription)", "Could not undo. \(error.localizedDescription)"))
            shelfController.shelfView.reloadData(preferredSelection: shelfController.shelfView.selectedID, persist: false, resetScroll: false)
        }
    }

    // MARK: - Pinboard dialogs

    func openCreatePinboardDialog(pinItemID: String?, shelfAfterCreate: Bool) {
        let customCount = ((try? store.boards()) ?? []).filter { !$0.isSystem }.count
        let defaultColor = BoardColors.palette[customCount % BoardColors.palette.count].hex
        dialogController.presentPinboard(
            isRename: false,
            title: L("创建 Pinboard", "New Pinboard"),
            subtitle: L("给记事板起个名字，再选一个颜色。创建后右键卡片就能「钉起来」。", "Choose a name and color. Right-click a card to pin it here."),
            initialName: "",
            initialColorHex: defaultColor,
            confirmLabel: L("创建", "Create")
        ) { [weak self] rawName, colorHex in
            guard let self else { return nil }
            do {
                let board = try self.store.createBoard(name: rawName, colorHex: colorHex)
                if let pinItemID {
                    _ = try self.store.pin(itemID: pinItemID, toBoard: board.id)
                }
                self.updatePreferences {
                    $0.lastBoardID = board.id
                    if let pinItemID { $0.selectedItemID = pinItemID }
                }
                // Refresh the shelf's cached board list before switching, otherwise a newly
                // created board is not in `shelfView.boards` yet and `applyBoard` would ignore it
                // (tab bar / visible cards would stay on the previous board until a later reload).
                self.shelfController.shelfView.reloadData(preferredSelection: pinItemID, persist: false, resetScroll: true)
                self.shelfController.shelfView.applyBoard(board.id)
                self.toast.show(pinItemID != nil ? L("已创建并钉到「\(board.name)」", "Created “\(board.name)” and pinned the card") : L("已创建 Pinboard「\(board.name)」", "Created “\(board.name)”"))
                if self.preferencesController.isVisible { self.preferencesController.refreshAll() }
                return nil
            } catch let error as StoreError {
                return error.message
            } catch {
                return error.localizedDescription
            }
        }
    }

    private func openRenamePinboardDialog(board: Board) {
        let customCount = ((try? store.boards()) ?? []).filter { !$0.isSystem }.count
        let initialColor = BoardColors.isValidHex(board.colorHex) ? board.colorHex : BoardColors.palette[customCount % BoardColors.palette.count].hex
        dialogController.presentPinboard(
            isRename: true,
            title: L("重命名 Pinboard", "Rename Pinboard"),
            subtitle: L("新的名字会立即显示在标签栏，也可以同时换一个颜色。", "Change the name or color shown in the tab bar."),
            initialName: board.name,
            initialColorHex: initialColor,
            confirmLabel: L("保存", "Save")
        ) { [weak self] rawName, colorHex in
            guard let self else { return nil }
            do {
                let updated = try self.store.updateBoard(id: board.id, name: rawName, colorHex: colorHex)
                self.shelfController.shelfView.reloadData(preferredSelection: self.shelfController.shelfView.selectedID, persist: false, resetScroll: false)
                self.toast.show(L("已重命名为「\(updated.name)」", "Renamed to “\(updated.name)”"))
                if self.preferencesController.isVisible { self.preferencesController.refreshAll() }
                return nil
            } catch let error as StoreError {
                return error.message
            } catch {
                return error.localizedDescription
            }
        }
    }

    private func confirmDeleteBoard(board: Board) {
        dialogController.presentConfirm(
            title: L("删除 Pinboard「\(board.name)」？", "Delete “\(board.name)”?"),
            message: L("删除后，这个记事板里的卡片会取消钉起并回到「\(Board.systemName)」，历史卡片本身不会被删除。", "Cards will be unpinned from this board and kept in \(Board.systemName)."),
            confirmLabel: L("删除 Pinboard", "Delete Pinboard"),
            danger: true,
            onConfirm: { [weak self] in
                guard let self else { return }
                do {
                    let result = try self.store.deleteBoard(id: board.id)
                    self.reloadPreferencesFromStore()
                    self.shelfController.shelfView.reloadData(preferredSelection: self.shelfController.shelfView.selectedID, persist: true, resetScroll: true)
                    self.toast.show(L("已删除 Pinboard「\(result.boardName)」", "Deleted “\(result.boardName)”"))
                    if self.preferencesController.isVisible { self.preferencesController.refreshAll() }
                } catch {
                    self.toast.show(L("删除 Pinboard 失败：\(error.localizedDescription)", "Could not delete pinboard. \(error.localizedDescription)"))
                }
            },
            onCancel: nil
        )
    }

    // MARK: - Context menus

    private func runMenu(_ menu: NSMenu, at screenPoint: NSPoint, restoreFocus: Bool) {
        let tracker = MenuTracker()
        tracker.onClose = { [weak self] in
            guard let self else { return }
            self.isMenuTracking = false
            if restoreFocus, self.shelfController.isShown, !self.quickLook.isOpen, !self.dialogController.isOpen {
                NSApp.activate(ignoringOtherApps: true)
                self.shelfController.panel.makeKeyAndOrderFront(nil)
                self.shelfController.shelfView.focusSearch()
            }
            self.activeMenuTracker = nil
        }
        activeMenuTracker = tracker
        menu.delegate = tracker
        isMenuTracking = true
        menu.minimumWidth = 216
        menu.popUp(positioning: nil, at: screenPoint, in: nil)
        // If popUp returned without menuDidClose (rare), clear the flag defensively.
        if isMenuTracking {
            isMenuTracking = false
            activeMenuTracker = nil
            if restoreFocus, shelfController.isShown, !quickLook.isOpen, !dialogController.isOpen {
                shelfController.shelfView.focusSearch()
            }
        }
    }

    func makeCardMenu(for item: ClipItem) -> NSMenu {
        let target = shelfController.pasteTarget?.info
        let targetName = target?.name ?? L("原应用", "Previous App")
        let menu = NSMenu()
        menu.autoenablesItems = false

        let pasteItem = NSMenuItem(title: L("粘贴到 \(targetName)", "Paste into \(targetName)"), action: #selector(menuPaste(_:)), keyEquivalent: "\r")
        pasteItem.keyEquivalentModifierMask = []
        pasteItem.target = self
        pasteItem.representedObject = item.id
        menu.addItem(pasteItem)

        let plainItem = NSMenuItem(title: L("粘贴为纯文本", "Paste as Plain Text"), action: #selector(menuPastePlain(_:)), keyEquivalent: "")
        plainItem.target = self
        plainItem.representedObject = item.id
        menu.addItem(plainItem)
        menu.addItem(.separator())

        let copyItem = NSMenuItem(title: L("复制", "Copy"), action: #selector(menuCopy(_:)), keyEquivalent: "c")
        copyItem.keyEquivalentModifierMask = [.command]
        copyItem.target = self
        copyItem.representedObject = item.id
        menu.addItem(copyItem)

        // Pin submenu: custom boards with checkmarks + create
        let pinMenu = NSMenu()
        pinMenu.autoenablesItems = false
        let boards = (try? store.boards()) ?? []
        let customBoards = boards.filter { $0.isCustom }
        let pinned = Set(item.pinnedBoardIDs)
        for board in customBoards {
            let boardItem = NSMenuItem(title: board.name, action: #selector(menuTogglePin(_:)), keyEquivalent: "")
            boardItem.target = self
            boardItem.representedObject = "\(item.id)|\(board.id)"
            boardItem.state = pinned.contains(board.id) ? .on : .off
            pinMenu.addItem(boardItem)
        }
        if !customBoards.isEmpty { pinMenu.addItem(.separator()) }
        let createPin = NSMenuItem(title: L("创建 Pinboard…", "New Pinboard…"), action: #selector(menuCreatePinboard(_:)), keyEquivalent: "")
        createPin.target = self
        createPin.representedObject = item.id
        pinMenu.addItem(createPin)

        let pinParent = NSMenuItem(title: L("钉起来", "Pin to"), action: nil, keyEquivalent: "")
        pinParent.submenu = pinMenu
        menu.addItem(pinParent)

        if !pinned.isEmpty {
            let unpinAll = NSMenuItem(title: L("取消钉起", "Unpin"), action: #selector(menuUnpinAll(_:)), keyEquivalent: "")
            unpinAll.target = self
            unpinAll.representedObject = item.id
            menu.addItem(unpinAll)
        }
        menu.addItem(.separator())

        let quickLookItem = NSMenuItem(title: L("快速查看", "Quick Look"), action: #selector(menuQuickLook(_:)), keyEquivalent: " ")
        quickLookItem.keyEquivalentModifierMask = []
        quickLookItem.target = self
        quickLookItem.representedObject = item.id
        menu.addItem(quickLookItem)

        let delete = NSMenuItem(title: L("删除", "Delete"), action: #selector(menuDelete(_:)), keyEquivalent: "\u{8}")
        delete.keyEquivalentModifierMask = []
        delete.target = self
        delete.representedObject = item.id
        menu.addItem(delete)

        return menu
    }

    func showCardContextMenu(for item: ClipItem, at screenPoint: NSPoint) {
        let menu = makeCardMenu(for: item)
        runMenu(menu, at: screenPoint, restoreFocus: true)
    }

    func makeBoardTabMenu(for board: Board) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let rename = NSMenuItem(title: L("重命名「\(board.name)」…", "Rename “\(board.name)”…"), action: #selector(menuRenameBoard(_:)), keyEquivalent: "")
        rename.target = self
        rename.representedObject = board.id
        menu.addItem(rename)
        menu.addItem(.separator())
        let delete = NSMenuItem(title: L("删除 Pinboard", "Delete Pinboard"), action: #selector(menuDeleteBoard(_:)), keyEquivalent: "")
        delete.target = self
        delete.representedObject = board.id
        menu.addItem(delete)
        return menu
    }

    func showBoardTabContextMenu(board: Board, at screenPoint: NSPoint) {
        guard board.isCustom else { return }
        let menu = makeBoardTabMenu(for: board)
        runMenu(menu, at: screenPoint, restoreFocus: true)
    }

    private func menuItem(id: String) -> ClipItem? {
        if let item = shelfController.shelfView.visibleItems.first(where: { $0.id == id }) { return item }
        return try? store.item(id: id)
    }

    @objc private func menuPaste(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let item = menuItem(id: id) else { return }
        paste(item: item, plain: false)
    }

    @objc private func menuPastePlain(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let item = menuItem(id: id) else { return }
        paste(item: item, plain: true)
    }

    @objc private func menuCopy(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let item = menuItem(id: id) else { return }
        copy(item: item)
    }

    @objc private func menuTogglePin(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? String else { return }
        let parts = payload.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        let itemID = parts[0]
        let boardID = parts[1]
        guard let board = try? store.board(id: boardID), board.isCustom else { return }
        do {
            let isPinned = ((try? store.pinnedBoardIDs(forItem: itemID)) ?? []).contains(boardID)
            if isPinned {
                _ = try store.unpin(itemID: itemID, fromBoard: boardID)
                toast.show(L("已从「\(board.name)」取消钉起", "Unpinned from “\(board.name)”"))
            } else {
                _ = try store.pin(itemID: itemID, toBoard: boardID)
                toast.show(L("已钉到「\(board.name)」", "Pinned to “\(board.name)”"))
            }
            shelfController.shelfView.reloadData(preferredSelection: shelfController.shelfView.selectedID, persist: false, resetScroll: false)
            if preferencesController.isVisible { preferencesController.refreshAll() }
        } catch {
            toast.show(L("操作失败：\(error.localizedDescription)", "Operation failed. \(error.localizedDescription)"))
        }
    }

    @objc private func menuUnpinAll(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let item = menuItem(id: id) else { return }
        do {
            _ = try store.unpinAll(itemID: id)
            toast.show(L("已取消「\(item.displayTitle)」的全部钉起", "Unpinned “\(item.displayTitle)” from all boards"))
            shelfController.shelfView.reloadData(preferredSelection: shelfController.shelfView.selectedID, persist: false, resetScroll: false)
            if preferencesController.isVisible { preferencesController.refreshAll() }
        } catch {
            toast.show(L("操作失败：\(error.localizedDescription)", "Operation failed. \(error.localizedDescription)"))
        }
    }

    @objc private func menuCreatePinboard(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        DispatchQueue.main.async { [weak self] in
            self?.openCreatePinboardDialog(pinItemID: id, shelfAfterCreate: true)
        }
    }

    @objc private func menuQuickLook(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        openQuickLook(for: id)
    }

    @objc private func menuDelete(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let item = menuItem(id: id) else { return }
        deleteItem(item)
    }

    @objc private func menuRenameBoard(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let board = try? store.board(id: id), board.isCustom else { return }
        DispatchQueue.main.async { [weak self] in
            self?.openRenamePinboardDialog(board: board)
        }
    }

    @objc private func menuDeleteBoard(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let board = try? store.board(id: id), board.isCustom else { return }
        DispatchQueue.main.async { [weak self] in
            self?.confirmDeleteBoard(board: board)
        }
    }

    // MARK: - Source app icons


}
