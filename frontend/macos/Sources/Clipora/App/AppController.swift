//
//  AppController.swift
//  Clipora
//
//  Composition root.
//  Owns the store, real system services (via ServicesBootstrap), preferences, status bar
//  item, hotkey registration, clipboard capture wiring, paste/copy
//  flow, delete-with-undo, native context menus and window controllers.
//

import AppKit
import Carbon
import CliporaCore

@objc(CliporaAppController)
final class CliporaAppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let launchOptions: LaunchOptions
    let paths: AppPaths
    let store: SQLiteStore
    lazy var services: SystemServices = ServicesBootstrap.makeServices()

    var _preferences: Preferences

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

    /// This app's executable, which reads the text in images. Only set in the real app: a test
    /// program would start itself over and over.
    var imageTextHelper: URL?
    private lazy var imageText: ImageTextIndexer? = imageTextHelper.map { helper in
        ImageTextIndexer(store: store, helper: helper, onUpdate: { [weak self] in
            guard let self, self.shelfController.isShown, self.shelfController.shelfView.isFiltering else { return }
            self.shelfController.shelfView.reloadData(preferredSelection: self.shelfController.shelfView.selectedID)
        })
    }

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

    var statusItem: NSStatusItem?
    var statusMenu: NSMenu?
    var activeMenuTracker: MenuTracker?
    var isLaunched = false

    // Hotkey state
    var hotkeyResult: HotkeyRegistrationResult?
    var trustedAtLaunch = false
    var isMenuTracking = false

    // Undo state (in memory only)
    enum UndoAction {
        case deleted([DeletedItemSnapshot])
        case removed([RemovedFromBoardSnapshot])
    }
    var undoAction: UndoAction?
    var undoTimer: Timer?
    var canUndo: Bool { undoAction != nil }

    /// The paste waiting for its app to come back to the front.
    var pendingPaste: PasteTarget?

    // Retention lifecycle state
    var retentionTimer: Timer?
    var retentionActivity: NSObjectProtocol?
    var lastNotifiedOverLimitKey: String?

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
        NSApp.mainMenu = .editShortcuts()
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

        // Startup retention check + 60 s periodic timer.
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
        imageText?.start()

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
        // menu-bar icon is hidden, so the icon can be restored.
        if isLaunched {
            DispatchQueue.main.async { [weak self] in
                self?.forceOpenPreferences(tab: .general)
            }
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: Start / shutdown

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
        imageText?.stop()
        services.clipboard.stop()
        cancelPendingPaste()
        services.automation.stopTracking()
        services.hotkeys.unregister()
        undoTimer?.invalidate()
        undoTimer = nil
        if case .deleted(let snapshots)? = undoAction {
            for snapshot in snapshots { try? store.finalizeDelete(snapshot) }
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

    /// Called by preferences handlers after toggles/modifiers change the hints or shortcut state.
    func refreshShelfState() {
        guard isLaunched else { return }
        shelfController.shelfView.refreshHints()
        shelfController.shelfView.refreshShortcutWarning()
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

    // MARK: - Clipboard capture

    private func handleClipboardEvent(_ event: ClipboardEvent) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.handleClipboardEvent(event) }
            return
        }
        let outcome = ClipboardCapture.evaluate(event: event, preferences: _preferences)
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
}
