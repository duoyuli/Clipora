//
//  PreferencesWindowController.swift
//  Clipora
//
//  Native settings window with three pages: 通用 / 隐私 / 历史记录. The window grows and
//  shrinks with the page, so nothing is hidden behind a scroll bar.
//

import AppKit
import CliporaCore

enum PrefsTab: Int, CaseIterable {
    case general, privacy, history

    var title: String {
        switch self {
        case .general: return L("通用", "General")
        case .history: return L("历史记录", "History")
        case .privacy: return L("隐私", "Privacy")
        }
    }

    var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .history: return "clock.arrow.circlepath"
        case .privacy: return "hand.raised"
        }
    }

    fileprivate var itemIdentifier: NSToolbarItem.Identifier { .init("settings.\(rawValue)") }
}

private final class ClickableRowView: NSView {
    var onClick: (() -> Void)?
    private var trackingArea: NSTrackingArea?
    private var hovered = false { didSet { needsDisplay = true } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        guard hovered, onClick != nil else { return }
        Palette.settingsText.withAlphaComponent(0.07).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func mouseDown(with event: NSEvent) { onClick?() }
}

final class PreferencesWindowController: NSObject, NSWindowDelegate, NSSearchFieldDelegate, NSToolbarDelegate {
    weak var app: CliporaAppController?

    let window: SilentPanel
    private static let width: CGFloat = 600
    private let rootView = FlippedView(frame: .zero)
    private let pageStack = NSStackView()
    private var isBuilt = false
    private(set) var currentTab: PrefsTab = .general

    private var keyMonitor: Any?
    private var permissionTimer: Timer?

    // General
    private var directPasteSwitch: ToggleSwitch?
    private var alwaysPlainSwitch: ToggleSwitch?
    private var launchSwitch: ToggleSwitch?
    private var menuBarSwitch: ToggleSwitch?
    private var permissionRow: SettingsRow?
    private var permissionButton: PillButton?
    private var launchRow: SettingsRow?
    private var generalHeader: SettingsHeader?
    private var updateButton: PillButton?
    private var installButton: PillButton?
    private var releaseButton: PillButton?
    private var autoUpdateSwitch: ToggleSwitch?

    // Shortcut
    private var shortcutWarning: ShortcutWarningBanner?
    var recorderRow: SettingsRow?
    var recorderButton: KeycapButton?
    var isRecording = false

    // History
    private(set) var retentionPanel: RetentionPanelView?

    // Privacy
    private var ignorePasswordsSwitch: ToggleSwitch?
    private var ignoreAutoGenSwitch: ToggleSwitch?
    private var privacyHeader: SettingsHeader?
    private var excludeRow: SettingsRow?
    private var excludeList: NSScrollView?
    private var excludeListHeight: NSLayoutConstraint?
    var appPicker: NSPopover?
    var pickerSearchField: NSTextField?
    var pickerList: NSScrollView?
    var installedAppsCache: [InstalledAppInfo] = []

    override init() {
        window = SilentPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 420),
                         styleMask: [.titled, .closable],
                         backing: .buffered,
                         defer: false)
        super.init()
        window.title = L("Clipora 偏好设置", "Clipora Settings")
        window.isFloatingPanel = true
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.appearance = nil
        window.backgroundColor = Palette.panelBackground
        window.toolbarStyle = .preference
        window.contentView = rootView
        installToolbar()
    }

    var isVisible: Bool { window.isVisible }

    func show(tab: PrefsTab) {
        let wasVisible = window.isVisible
        switchTab(tab)
        if !wasVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if keyMonitor == nil { installKeyMonitor() }
        startPermissionTimer()
    }

    func refreshPresentation() {
        window.title = L("Clipora 偏好设置", "Clipora Settings")
        window.toolbar?.items.forEach { item in
            if let tab = PrefsTab.allCases.first(where: { $0.itemIdentifier == item.itemIdentifier }) { item.label = tab.title }
        }
        if isBuilt { switchTab(currentTab) }
    }

    func focusWindow() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        stopPermissionTimer()
        appPicker?.close()
        cancelRecording()
        window.orderOut(nil)
        removeKeyMonitor()
        app?.onPreferencesClosed()
    }

    /// Closes without returning focus to the previous app: the shelf is about to open, or Clipora is quitting.
    func closeSilently() {
        stopPermissionTimer()
        appPicker?.close()
        isRecording = false
        window.orderOut(nil)
        removeKeyMonitor()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        window.level = .floating
        refreshPermissionUI()
        app?.refreshShelfState()
    }

    func windowWillClose(_ notification: Notification) {
        stopPermissionTimer()
        appPicker?.close()
        cancelRecording()
        removeKeyMonitor()
        app?.onPreferencesClosed()
    }

    // MARK: Toolbar

    private func installToolbar() {
        let toolbar = NSToolbar(identifier: "settings")
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.displayMode = .iconAndLabel
        window.toolbar = toolbar
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { PrefsTab.allCases.map(\.itemIdentifier) }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { PrefsTab.allCases.map(\.itemIdentifier) }
    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { PrefsTab.allCases.map(\.itemIdentifier) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let tab = PrefsTab.allCases.first(where: { $0.itemIdentifier == identifier }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = tab.title
        item.image = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: tab.title)
        item.tag = tab.rawValue
        item.target = self
        item.action = #selector(toolbarItemSelected(_:))
        return item
    }

    @objc private func toolbarItemSelected(_ sender: NSToolbarItem) {
        if let tab = PrefsTab(rawValue: sender.tag) { switchTab(tab) }
    }

    // MARK: Pages

    func switchTab(_ tab: PrefsTab) {
        if !isBuilt {
            isBuilt = true
            pageStack.orientation = .vertical
            pageStack.alignment = .leading
            pageStack.spacing = 14
            pageStack.detachesHiddenViews = true
            pageStack.translatesAutoresizingMaskIntoConstraints = false
            rootView.addSubview(pageStack)
            NSLayoutConstraint.activate([
                pageStack.topAnchor.constraint(equalTo: rootView.topAnchor, constant: 18),
                pageStack.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 20),
                pageStack.widthAnchor.constraint(equalToConstant: Self.width - 40)
            ])
        }
        cancelRecording()
        appPicker?.close()
        currentTab = tab
        window.toolbar?.selectedItemIdentifier = tab.itemIdentifier
        window.makeFirstResponder(nil)
        pageStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        switch tab {
        case .general: buildGeneralPage()
        case .history: buildHistoryPage()
        case .privacy: buildPrivacyPage()
        }
        refreshAll()
    }

    /// Fit the window to the page, keeping its title bar in place.
    func finalizePageLayout() {
        guard isBuilt else { return }
        rootView.layoutSubtreeIfNeeded()
        let content = NSSize(width: Self.width, height: ceil(pageStack.fittingSize.height) + 38)
        guard content != rootView.frame.size else { return }
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: content))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        window.setFrame(frame, display: true)
        rootView.layoutSubtreeIfNeeded()
    }

    private func addToPage(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        pageStack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
    }

    private func toggle(_ title: String, _ action: Selector) -> ToggleSwitch {
        ToggleSwitch(label: title, target: self, action: action)
    }

    /// Buttons at the right edge share a minimum width, so they line up from page to page.
    private func wide(_ button: PillButton) -> PillButton {
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 92).isActive = true
        return button
    }

    private func toggleRow(_ title: String, note: String = "", _ action: Selector) -> (SettingsRow, ToggleSwitch) {
        let control = toggle(title, action)
        return (SettingsRow(title: title, note: note, control: control), control)
    }

    // MARK: General page

    private func buildGeneralPage() {
        let release = PillButton(title: L("更新内容", "What’s New"), style: .quiet, target: self, action: #selector(openReleasePage(_:)))
        // Same place, two looks: blue only while there is an update to download or install.
        let update = wide(PillButton(title: "", style: .secondary, target: self, action: #selector(updateTapped(_:))))
        let install = wide(PillButton(title: "", style: .primary, target: self, action: #selector(updateTapped(_:))))
        let header = SettingsHeader(icon: NSApp.applicationIconImage, title: AppIdentity.displayName, detail: AppIdentity.version,
                                    controls: [release, update, install])
        addToPage(header)
        (generalHeader, updateButton, installButton, releaseButton) = (header, update, install, release)

        let banner = ShortcutWarningBanner(frame: .zero)
        shortcutWarning = banner
        addToPage(banner)

        let showTitle = L("显示 Clipora", "Show Clipora")
        let recorder = KeycapButton(label: showTitle, target: self, action: #selector(recorderTapped(_:)))
        let show = SettingsRow(title: showTitle, note: Self.recorderNote, control: recorder)
        recorderRow = show
        recorderButton = recorder

        let direct = toggleRow(L("直接粘贴", "Direct Paste"),
                               note: L("双击卡片或按回车，粘贴到刚才的应用", "Double-click or press Return to paste into the previous app"),
                               #selector(directPasteToggled(_:)))
        let permissionAction = wide(PillButton(title: "", style: .primary, target: self, action: #selector(requestAccessibility(_:))))
        permissionButton = permissionAction
        let permission = SettingsRow(title: L("直接粘贴需要授权", "Direct Paste needs permission"), note: " ",
                                     control: permissionAction)
        let plain = toggleRow(L("始终粘贴为纯文本", "Always paste as plain text"), #selector(alwaysPlainToggled(_:)))
        addToPage(SettingsCard([show, direct.0, permission, plain.0]))

        let prefs = app?.preferences ?? Preferences()
        let system = L("跟随系统", "System")
        let languageTitle = L("语言", "Language"), appearanceTitle = L("外观", "Appearance")
        let language = SegmentedPicker(titles: [system, "简体中文", "English"], label: languageTitle,
                                       target: self, action: #selector(changeLanguage(_:)))
        language.selectItem(at: InterfaceLanguage.allCases.firstIndex(of: prefs.language) ?? 0)
        let appearance = SegmentedPicker(titles: [system, L("浅色", "Light"), L("深色", "Dark")], label: appearanceTitle,
                                         target: self, action: #selector(changeAppearance(_:)))
        appearance.selectItem(at: InterfaceAppearance.allCases.firstIndex(of: prefs.appearance) ?? 0)
        SegmentedPicker.alignColumns([language, appearance])
        addToPage(SettingsCard([
            SettingsRow(title: languageTitle, control: language),
            SettingsRow(title: appearanceTitle, control: appearance)
        ]))

        let launch = toggleRow(L("登录时启动", "Open at login"), #selector(launchAtLoginToggled(_:)))
        let menuBar = toggleRow(L("显示菜单栏图标", "Show menu bar icon"),
                                note: L("隐藏后，重新打开 Clipora 可进入设置", "When hidden, reopen Clipora to get here"),
                                #selector(menuBarToggled(_:)))
        let automatic = toggleRow(L("自动更新", "Auto-update"), #selector(autoUpdateToggled(_:)))
        automatic.0.toolTip = L("在后台下载，空闲时重新启动 Clipora 完成安装", "Download in the background, then restart Clipora when idle")
        addToPage(SettingsCard([launch.0, menuBar.0, automatic.0]))

        directPasteSwitch = direct.1
        permissionRow = permission
        alwaysPlainSwitch = plain.1
        (launchRow, launchSwitch) = launch
        menuBarSwitch = menuBar.1
        autoUpdateSwitch = automatic.1
    }

    @objc private func changeLanguage(_ sender: SegmentedPicker) {
        let choice = InterfaceLanguage.allCases[sender.indexOfSelectedItem]
        app?.updatePreferences { $0.language = choice }
    }

    @objc private func changeAppearance(_ sender: SegmentedPicker) {
        let choice = InterfaceAppearance.allCases[sender.indexOfSelectedItem]
        app?.updatePreferences { $0.appearance = choice }
    }

    // MARK: History page

    private func buildHistoryPage() {
        let panel = RetentionPanelView()
        panel.onDaysPresetSelected = { [weak self] in if let days = $0 { self?.applyRetentionDays(days) } }
        panel.onQuotaPresetSelected = { [weak self] in if let mb = $0 { self?.applyDiskQuotaMB(mb) } }
        panel.onDaysCustomApply = { [weak self] in self?.applyCustomRetentionDays($0) }
        panel.onQuotaCustomApply = { [weak self] in self?.applyCustomDiskQuotaMB($0) }
        panel.onLayoutChanged = { [weak self] in self?.finalizePageLayout() }
        panel.clearButton.target = self
        panel.clearButton.action = #selector(clearHistoryTapped(_:))
        retentionPanel = panel
        addToPage(panel)
    }

    // MARK: Privacy page

    private func buildPrivacyPage() {
        let header = SettingsHeader(title: L("内容只保存在这台 Mac 上", "Everything stays on this Mac"))
        privacyHeader = header
        addToPage(header)

        let passwords = toggleRow(L("忽略密码和敏感内容", "Ignore passwords and sensitive content"),
                                  note: L("自动识别，可能有遗漏", "Detected automatically; some may be missed"),
                                  #selector(ignorePasswordsToggled(_:)))
        let generated = toggleRow(L("忽略自动生成的内容", "Ignore automatically generated content"),
                                  note: L("跳过应用在后台写入的内容", "Skip content written by apps in the background"),
                                  #selector(ignoreAutoGenToggled(_:)))
        ignorePasswordsSwitch = passwords.1
        ignoreAutoGenSwitch = generated.1
        addToPage(SettingsCard([passwords.0, generated.0]))

        let add = wide(PillButton(title: L("添加应用…", "Add App…"), style: .secondary, target: self, action: #selector(toggleExcludePicker(_:))))
        let excluded = SettingsRow(title: L("不记录这些应用", "Ignored apps"), control: add)
        excludeRow = excluded
        let list = Self.listScrollView()
        excludeList = list
        excludeListHeight = list.heightAnchor.constraint(equalToConstant: Self.appRowHeight)
        excludeListHeight?.isActive = true
        addToPage(SettingsCard([excluded, list]))
    }

    private static let appRowHeight: CGFloat = 40

    static func listScrollView() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])
        return scroll
    }

    private static func fill(_ scroll: NSScrollView, with rows: [NSView]) {
        guard let document = scroll.documentView else { return }
        document.subviews.forEach { $0.removeFromSuperview() }
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: document.topAnchor), stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor), stack.trailingAnchor.constraint(equalTo: document.trailingAnchor)
        ] + rows.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })
    }

    // MARK: Refresh

    func refreshAll() {
        guard app != nil, isBuilt else { return }
        switch currentTab {
        case .general: refreshGeneral()
        case .history: refreshHistory()
        case .privacy: refreshPrivacy()
        }
        finalizePageLayout()
    }

    private func refreshGeneral() {
        guard let app else { return }
        let prefs = app.preferences
        directPasteSwitch?.state = prefs.directPaste ? .on : .off
        alwaysPlainSwitch?.state = prefs.alwaysPlainText ? .on : .off
        menuBarSwitch?.state = prefs.showMenuBarIcon ? .on : .off
        refreshShortcut()
        refreshPermissionUI()
        refreshLaunchUI()
        MainActor.assumeIsolated { refreshUpdateUI() }
    }

    @MainActor func refreshUpdateUI() {
        guard let updater = app?.updater, currentTab == .general, let generalHeader, let updateButton, let installButton else { return }
        let (text, action) = updater.status
        let dot: NSColor, busy: String?
        switch updater.state {
        case .upToDate: (dot, busy) = (Palette.good, nil)
        case .available, .ready: (dot, busy) = (Palette.blue, nil)
        case .failed: (dot, busy) = (Palette.attention, nil)
        case .idle: (dot, busy) = (Palette.inactive, nil)
        case .checking: (dot, busy) = (Palette.inactive, L("检查中…", "Checking…"))
        case .downloading: (dot, busy) = (Palette.blue, L("下载中…", "Downloading…"))
        case .verifying: (dot, busy) = (Palette.blue, L("校验中…", "Verifying…"))
        case .relaunching: (dot, busy) = (Palette.blue, L("重启中…", "Restarting…"))
        }
        generalHeader.setStatus(text, dot: dot)
        let installs = action == .download || action == .restart
        installButton.isHidden = !installs
        // While it works the button stays in place, grey. Local builds have nothing to check.
        updateButton.isHidden = installs || !updater.enabled
        updateButton.isEnabled = action != nil
        switch action {
        case .check: updateButton.title = L("检查更新", "Check Now")
        case .download: installButton.title = L("下载更新", "Download")
        case .restart: installButton.title = L("重启并更新", "Restart")
        case .retry: updateButton.title = L("重试", "Try Again")
        case nil: updateButton.title = busy ?? ""
        }
        releaseButton?.isHidden = updater.latest?.page == nil
        autoUpdateSwitch?.state = app?.preferences.autoUpdate == true ? .on : .off
        autoUpdateSwitch?.isEnabled = updater.enabled
        finalizePageLayout()
    }

    private func refreshHistory() {
        guard let app, let panel = retentionPanel else { return }
        let prefs = app.preferences
        panel.configure(RetentionPanelModel(
            retentionDays: prefs.retentionDays,
            diskQuotaMB: prefs.diskQuotaMB,
            usageBytes: (try? app.store.diskUsage().totalBytes) ?? 0,
            totalCount: (try? app.store.itemCount()) ?? 0,
            pinnedCount: (try? app.store.pinnedCount()) ?? 0
        ))
    }

    /// The permission row only appears while Direct Paste is on and cannot work yet.
    func refreshPermissionUI() {
        guard let app, currentTab == .general, let row = permissionRow else { return }
        row.isHidden = !app.preferences.directPaste || app.services.automation.accessibilityStatus == .granted
        let restart = app.needsRestartForPaste
        permissionButton?.title = restart ? L("重新启动", "Restart") : L("打开系统设置", "Open System Settings")
        row.setNote(restart
            ? L("已授权，重新启动 Clipora 后生效", "Permission granted. Restart Clipora to finish.")
            : L("在「隐私与安全性 › \(SystemPasteAutomation.permissionPaneName)」中打开 Clipora。\n没有就点「+」添加；更新后失效的话，先移除再重新添加。\n授权前可按 ⌘V 粘贴。",
                "Turn on Clipora in Privacy & Security › \(SystemPasteAutomation.permissionPaneName), or click + to add it.\nIf it stops working after an update, remove it and add it again. Until then, paste with ⌘V."), dot: Palette.attention)
        finalizePageLayout()
    }

    func refreshLaunchUI() {
        guard let app, currentTab == .general else { return }
        let status = app.services.launchAtLogin.status
        launchSwitch?.state = status == .enabled ? .on : .off
        switch status {
        case .requiresApproval:
            launchRow?.setNote(L("请在「系统设置 › 通用 › 登录项与扩展」中允许", "Allow it in System Settings → General → Login Items"), dot: Palette.attention)
        case .notFound:
            launchRow?.setNote(L("请先把 Clipora 移到「应用程序」文件夹", "Move Clipora to Applications first"), dot: Palette.attention)
        case .enabled, .notRegistered:
            launchRow?.setNote("")
        }
        finalizePageLayout()
    }

    func refreshShortcut() {
        guard let app else { return }
        refreshShortcutWarning()
        if !isRecording {
            let combo = app.preferences.activation
            recorderButton?.show(keys: combo.modifierSymbols.map(String.init) + [combo.keyLabel])
         }
    }

    private func refreshShortcutWarning() {
        guard let app, let banner = shortcutWarning else { return }
        let failure = app.hotkeyFailureMessage
        banner.isHidden = failure == nil
        if let failure {
            let label = app.preferences.activation.displayLabel
            banner.configure(title: L("呼出快捷键 \(label) 未生效", "Shortcut \(label) is inactive"), message: failure)
        }
        finalizePageLayout()
    }

    func refreshPrivacy() {
        guard let app else { return }
        ignorePasswordsSwitch?.state = app.preferences.ignorePasswords ? .on : .off
        ignoreAutoGenSwitch?.state = app.preferences.ignoreAutoGenerated ? .on : .off
        rebuildExcludeRows()
        refreshPrivacySummary(app.preferences)
        if appPicker?.isShown == true { rebuildPickerRows() }
    }

    /// What is left out right now, in one sentence.
    func refreshPrivacySummary(_ prefs: Preferences) {
        let apps = prefs.excludeApps.count
        let named = apps == 1 ? "1 app" : "\(apps) apps"
        let text: String
        switch (prefs.ignorePasswords, apps > 0) {
        case (true, true): text = L("密码和 \(apps) 个应用的内容不会被记录", "Passwords and \(named) are not recorded")
        case (true, false): text = L("识别到的密码不会被记录", "Detected passwords are not recorded")
        case (false, true): text = L("\(apps) 个应用的内容不会被记录", "\(named) \(apps == 1 ? "is" : "are") not recorded")
        case (false, false): text = L("所有复制的内容都会记录", "Everything you copy is recorded")
        }
        privacyHeader?.setStatus(text, dot: prefs.ignorePasswords || apps > 0 ? Palette.good : Palette.inactive)
    }

    private func appIcon(bundleID: String?) -> NSImage {
        if let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .application)
    }

    private func rebuildExcludeRows() {
        guard let app, let list = excludeList else { return }
        let rows = app.preferences.excludeApps.enumerated().map { index, excluded -> NSView in
            let remove = PillButton(title: L("移除", "Remove"), style: .quiet, target: self, action: #selector(removeExcluded(_:)))
            remove.tag = index
            return SettingsRow(title: excluded.displayName, icon: appIcon(bundleID: excluded.bundleID), control: remove)
        }
        Self.fill(list, with: rows)
        // Only an unusually long list scrolls, and only inside its own card.
        excludeListHeight?.constant = CGFloat(min(rows.count, 6)) * Self.appRowHeight
        list.isHidden = rows.isEmpty
        excludeRow?.setNote(rows.isEmpty ? L("还没有添加，所有应用的内容都会记录", "None yet. Copies from every app are recorded.") : "")
    }

    func rebuildPickerRows() {
        guard let app, let list = pickerList else { return }
        let query = (pickerSearchField?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rows = installedAppsCache.filter {
            query.isEmpty || $0.name.lowercased().contains(query) || $0.bundleID.lowercased().contains(query)
        }.map { info -> NSView in
            let added = app.preferences.excludeApps.contains { $0.matches(bundleID: info.bundleID, appName: info.name) }
            let row = ClickableRowView()
            row.translatesAutoresizingMaskIntoConstraints = false
            let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: info.path))
            icon.translatesAutoresizingMaskIntoConstraints = false
            let name = makeLabel(info.name, font: Fonts.system(13), color: added ? Palette.textTertiary : Palette.settingsText)
            let state = makeLabel(added ? L("已添加", "Added") : "", font: Fonts.system(11.5), color: Palette.textTertiary)
            state.setContentHuggingPriority(.required, for: .horizontal)
            [icon, name, state].forEach(row.addSubview)
            NSLayoutConstraint.activate([
                row.heightAnchor.constraint(equalToConstant: 32),
                icon.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 8),
                icon.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 22), icon.heightAnchor.constraint(equalToConstant: 22),
                name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
                name.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                name.trailingAnchor.constraint(lessThanOrEqualTo: state.leadingAnchor, constant: -8),
                state.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -8),
                state.centerYAnchor.constraint(equalTo: row.centerYAnchor)
            ])
            if !added { row.onClick = { [weak self] in self?.addExcludedApp(info) } }
            return row
        }
        Self.fill(list, with: rows.isEmpty
            ? [makeLabel(L("没有找到匹配的应用", "No matching apps"), font: Fonts.system(12), color: Palette.textSecondary, alignment: .center)]
            : rows)
    }

    // MARK: Monitor

    private func installKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.window.isKeyWindow else { return event }
            return self.handlePrefsKey(event)
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    func handlePrefsKey(_ event: NSEvent) -> NSEvent? {
        guard let app else { return event }
        if app.dialogController.isOpen { return event }
        if event.type == .flagsChanged {
            showHeldModifiers(event)
            return event
        }
        if isRecording {
            if let editor = window.firstResponder as? NSTextView, editor.hasMarkedText() { return event }
            let flags = modifierSet(from: event.modifierFlags)
            if event.keyCode == 53 && flags.isEmpty {
                cancelRecording()
                return nil
            }
            if KeyCaps.modifierKeyCodes.contains(UInt32(event.keyCode)) {
                return nil
            }
            finishRecording(event)
            return nil
        }
        let flags = modifierSet(from: event.modifierFlags)
        // Don't intercept while typing in an editable text field except for Esc/⌘W/navigation.
        if event.keyCode == 53, flags.isEmpty {
            if let editor = window.firstResponder as? NSTextView, editor.hasMarkedText() { return event }
            if let appPicker, appPicker.isShown {
                appPicker.close()
                return nil
            }
            close()
            return nil
        }
        if flags == [.meta], event.keyCode == 43 || event.keyCode == 13 {
            close()
            return nil
        }
        return event
    }

    // MARK: Timer (permission status live refresh)

    private func startPermissionTimer() {
        stopPermissionTimer()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self, self.window.isVisible else { return }
            self.refreshPermissionUI()
            self.refreshLaunchUI()
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
    }

    private func stopPermissionTimer() {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }

    // MARK: General actions

    @objc private func directPasteToggled(_ sender: ToggleSwitch) {
        guard let app else { return }
        let enabled = sender.state == .on
        app.updatePreferences { $0.directPaste = enabled }
        if enabled && app.services.automation.accessibilityStatus == .denied {
            app.showAccessibilitySettings(request: true)
        } else {
            app.toast.show(enabled ? L("直接粘贴已开启：双击或按回车直接粘贴", "Direct Paste on. Double-click or press Return to paste.") : L("直接粘贴已关闭：双击或按回车复制", "Direct Paste off. Double-click or press Return to copy."))
        }
        refreshPermissionUI()
        app.refreshShelfState()
    }

    @objc private func alwaysPlainToggled(_ sender: ToggleSwitch) {
        let enabled = sender.state == .on
        app?.updatePreferences { $0.alwaysPlainText = enabled }
        app?.refreshShelfState()
    }

    @objc private func launchAtLoginToggled(_ sender: ToggleSwitch) {
        guard let app else { return }
        let want = sender.state == .on
        do {
            let status = try app.services.launchAtLogin.setEnabled(want)
            app.updatePreferences { $0.launchAtStartup = (status == .enabled) }
            if status == .requiresApproval {
                app.toast.show(L("已登记开机启动，请到 系统设置 › 通用 › 登录项与扩展 中允许", "Allow Clipora in System Settings → General → Login Items & Extensions"))
            } else if want && status == .enabled {
                app.toast.show(L("已开启开机启动", "Open at login enabled"))
            } else if !want {
                app.toast.show(L("已关闭开机启动", "Open at login disabled"))
            } else if status == .notFound {
                app.toast.show(L("系统无法登记登录项，请把应用移到「应用程序」文件夹后再试", "Move Clipora to Applications and try again"))
            }
        } catch {
            let message = (error as? LaunchAtLoginError)?.message ?? error.localizedDescription
            app.toast.show(L("操作失败", "Operation failed"), detail: message, duration: 5)
        }
        refreshLaunchUI()
    }

    @objc private func menuBarToggled(_ sender: ToggleSwitch) {
        let enabled = sender.state == .on
        app?.updatePreferences { $0.showMenuBarIcon = enabled }
        app?.applyMenuBarVisibility()
    }

    @MainActor @objc private func autoUpdateToggled(_ sender: ToggleSwitch) {
        let enabled = sender.state == .on
        app?.updatePreferences { $0.autoUpdate = enabled }
        refreshUpdateUI()
    }

    @MainActor @objc private func updateTapped(_ sender: Any?) {
        guard let updater = app?.updater, let action = updater.status.action else { return }
        Task { await updater.perform(action) }
    }

    @MainActor @objc private func openReleasePage(_ sender: Any?) {
        if let page = app?.updater.latest?.page, page.scheme == "https" { NSWorkspace.shared.open(page) }
    }

    @objc private func requestAccessibility(_ sender: Any?) {
        app?.showAccessibilitySettings(request: true)
    }
}
