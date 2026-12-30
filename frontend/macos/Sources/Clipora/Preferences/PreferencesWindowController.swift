//
//  PreferencesWindowController.swift
//  Clipora
//
//  Native settings window with three pages: 通用 / 历史记录 / 隐私. The window grows and
//  shrinks with the page, so nothing is hidden behind a scroll bar.
//

import AppKit
import CliporaCore

enum PrefsTab: Int, CaseIterable {
    case general, history, privacy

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
        Palette.textPrimary.withAlphaComponent(0.07).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func mouseDown(with event: NSEvent) { onClick?() }
}

// MARK: - Retention panel

struct RetentionPanelModel {
    let retentionDays: Int
    let diskQuotaMB: Int
    let setup: RetentionSetup
    let usageBytes: Int64
    let totalCount: Int
    let pinnedCount: Int
    let deferredRequiresConfirmation: Bool
    let deferredDeleteCount: Int
}

/// History limits and usage. Uncommon values are entered through 自定义.
final class RetentionPanelView: NSStackView {
    static let dayPresets = [7, 30, 90, 365]
    static let quotaPresets = [1024, 2048, 5120, 10240]

    let daysPicker: SegmentedPicker
    let daysCustomRow: SettingsRow
    let daysCustomField = NSTextField(frame: .zero)
    let quotaPicker: SegmentedPicker
    let quotaCustomRow: SettingsRow
    let quotaCustomField = NSTextField(frame: .zero)
    private let usage: UsageSummary
    let clearButton = PillButton(title: L("清除历史…", "Clear History…"), style: .danger)
    let deferredRow: SettingsRow
    let deferredButton = PillButton(title: L("启用", "Enable"), style: .primary)
    private let deferredCard: SettingsCard

    var onDaysPresetSelected: ((Int?) -> Void)?
    var onDaysCustomApply: ((String) -> Void)?
    var onQuotaPresetSelected: ((Int?) -> Void)?
    var onQuotaCustomApply: ((String) -> Void)?
    var onEnableDeferred: (() -> Void)?
    var onLayoutChanged: (() -> Void)?

    init() {
        let custom = L("自定义", "Custom")
        let daysTitle = L("保留时间", "Keep history")
        let quotaTitle = L("存储上限", "Storage limit")
        daysPicker = SegmentedPicker(titles: Self.dayPresets.map { $0 == 365 ? L("1 年", "1 year") : L("\($0) 天", "\($0) days") } + [custom],
                                     label: daysTitle, target: nil, action: nil)
        quotaPicker = SegmentedPicker(titles: Self.quotaPresets.map(Preferences.formatQuota) + [custom],
                                      label: quotaTitle, target: nil, action: nil)
        let daysApply = PillButton(title: L("应用", "Apply"))
        let quotaApply = PillButton(title: L("应用", "Apply"))
        daysCustomRow = SettingsRow(title: L("自定义天数", "Custom days"),
                                    control: Self.customInput(daysCustomField, placeholder: "1–3650", unit: L("天", "days"), button: daysApply))
        quotaCustomRow = SettingsRow(title: L("自定义上限", "Custom limit"),
                                     control: Self.customInput(quotaCustomField, placeholder: "1–102400", unit: "MB", button: quotaApply))
        usage = UsageSummary(title: L("已用空间", "Storage used"), control: clearButton)
        deferredRow = SettingsRow(title: L("新的保留规则尚未启用", "New limits are not active yet"), control: deferredButton)
        deferredCard = SettingsCard([deferredRow])
        super.init(frame: .zero)

        orientation = .vertical
        alignment = .leading
        spacing = 14
        detachesHiddenViews = true
        translatesAutoresizingMaskIntoConstraints = false

        SegmentedPicker.alignColumns([daysPicker, quotaPicker])
        let limits = SettingsCard([
            SettingsRow(title: daysTitle, control: daysPicker), daysCustomRow,
            SettingsRow(title: quotaTitle, control: quotaPicker), quotaCustomRow
        ])
        let footnote = SettingsPage.footnote(L("超出后从最旧的内容开始清理，钉起的内容始终保留。", "The oldest items are removed first. Pinned items are always kept."))
        for view in [deferredCard, SettingsCard([usage]), limits, footnote] {
            addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        setCustomSpacing(8, after: limits)

        for (control, selector) in [(daysPicker, #selector(daysChanged)), (quotaPicker, #selector(quotaChanged)),
                                    (daysCustomField, #selector(daysApplyTapped)), (daysApply, #selector(daysApplyTapped)),
                                    (quotaCustomField, #selector(quotaApplyTapped)), (quotaApply, #selector(quotaApplyTapped)),
                                    (deferredButton, #selector(deferredTapped))] as [(NSControl, Selector)] {
            control.target = self
            control.action = selector
        }
        daysCustomRow.isHidden = true
        quotaCustomRow.isHidden = true
        deferredCard.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func customInput(_ field: NSTextField, placeholder: String, unit: String, button: PillButton) -> NSView {
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.font = Fonts.system(12.5)
        field.alignment = .right
        field.placeholderString = placeholder
        // Return applies; merely leaving the field must not change (or delete) anything.
        field.cell?.sendsActionOnEndEditing = false
        field.widthAnchor.constraint(equalToConstant: 84).isActive = true
        let row = NSStackView(views: [field, makeLabel(unit, font: Fonts.system(12.5), color: Palette.textSecondary), button])
        row.spacing = 8
        return row
    }

    func configure(_ model: RetentionPanelModel) {
        sync(daysPicker, daysCustomRow, daysCustomField, value: model.retentionDays, presets: Self.dayPresets)
        sync(quotaPicker, quotaCustomRow, quotaCustomField, value: model.diskQuotaMB, presets: Self.quotaPresets)
        daysCustomRow.setNote("")
        quotaCustomRow.setNote("")

        let quotaBytes = Int64(model.diskQuotaMB) * Preferences.bytesPerMB
        let over = model.usageBytes > quotaBytes
        usage.configure(
            used: Preferences.formatBytes(model.usageBytes),
            limit: Preferences.formatQuota(model.diskQuotaMB),
            fraction: quotaBytes > 0 ? Double(model.usageBytes) / Double(quotaBytes) : 0,
            detail: over
                ? L("已超出上限，请调高上限或手动删除内容", "Over limit. Raise it or delete some items.")
                : L("共 \(model.totalCount) 条，钉起 \(model.pinnedCount) 条", "\(model.totalCount) items, \(model.pinnedCount) pinned"),
            over: over)

        deferredCard.isHidden = model.setup != .deferred
        if model.deferredRequiresConfirmation {
            deferredRow.setNote(L("启用后会清理 \(model.deferredDeleteCount) 条旧记录", "Enabling removes \(model.deferredDeleteCount) old items"), color: Palette.warnOrange)
            deferredButton.title = L("预览并启用…", "Review…")
        } else {
            deferredRow.setNote("")
            deferredButton.title = L("启用", "Enable")
        }

    }

    private func sync(_ picker: SegmentedPicker, _ row: SettingsRow, _ field: NSTextField, value: Int, presets: [Int]) {
        let index = presets.firstIndex(of: value)
        // A periodic refresh must not close a custom field the user is typing in.
        if index != nil, field.currentEditor() != nil { return }
        picker.selectItem(at: index ?? presets.count)
        row.isHidden = index != nil
        if index == nil, field.currentEditor() == nil { field.stringValue = "\(value)" }
    }

    /// Ends custom editing so the next `configure` shows the saved values again.
    func endEditing() {
        for field in [daysCustomField, quotaCustomField] where field.currentEditor() != nil {
            field.abortEditing()
            window?.makeFirstResponder(nil)
        }
    }

    private func beginCustom(_ row: SettingsRow, _ field: NSTextField) {
        row.setNote("")
        row.isHidden = false
        onLayoutChanged?()
        window?.makeFirstResponder(field)
    }

    func setDaysError(_ message: String) { showError(message, in: daysCustomRow) }
    func setQuotaError(_ message: String) { showError(message, in: quotaCustomRow) }

    private func showError(_ message: String, in row: SettingsRow) {
        row.setNote(message, color: Palette.dangerRed)
        if !message.isEmpty { row.isHidden = false }
        onLayoutChanged?()
    }

    @objc private func daysChanged() {
        let index = daysPicker.indexOfSelectedItem
        if index == Self.dayPresets.count { return beginCustom(daysCustomRow, daysCustomField) }
        endEditing()
        onDaysPresetSelected?(Self.dayPresets[index])
    }

    @objc private func quotaChanged() {
        let index = quotaPicker.indexOfSelectedItem
        if index == Self.quotaPresets.count { return beginCustom(quotaCustomRow, quotaCustomField) }
        endEditing()
        onQuotaPresetSelected?(Self.quotaPresets[index])
    }

    @objc private func daysApplyTapped() {
        let text = daysCustomField.stringValue
        onDaysCustomApply?(text)
    }

    @objc private func quotaApplyTapped() {
        let text = quotaCustomField.stringValue
        onQuotaCustomApply?(text)
    }

    @objc private func deferredTapped() { onEnableDeferred?() }
}

// MARK: - Shortcut conflict banner

private final class PrefsConflictBanner: NSView {
    private let titleLabel = makeLabel("", font: Fonts.system(13, .semibold), color: Palette.warnOrange, lines: 0)
    private let messageLabel = makeLabel("", font: Fonts.system(12, .regular), color: Palette.warnOrange, lines: 0)
    private let buttonsStack = NSStackView()
    private var onApply: ((KeyCombo) -> Void)?
    private var alternatives: [KeyCombo] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        buttonsStack.orientation = .horizontal
        buttonsStack.spacing = 8
        buttonsStack.alignment = .centerY
        let stack = NSStackView(views: [titleLabel, messageLabel, buttonsStack])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        // Both wrapped labels take the full banner width; buttons are capped so they can never
        // spill past the banner edge when the window is narrow.
        titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        messageLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            titleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            messageLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttonsStack.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.dynamic(light: NSColor(hex: "#FFF3E0"), dark: NSColor(hex: "#3F2D16")).cgColor
        layer?.borderColor = NSColor(hex: "#FF9F2E").withAlphaComponent(0.55).cgColor
    }

    func configure(title: String, message: String, alternatives: [KeyCombo], onApply: @escaping (KeyCombo) -> Void) {
        self.onApply = onApply
        titleLabel.stringValue = title
        messageLabel.stringValue = message
        buttonsStack.arrangedSubviews.forEach { buttonsStack.removeArrangedSubview($0); $0.removeFromSuperview() }
        self.alternatives = alternatives
        for (index, combo) in alternatives.enumerated() {
            let title = index == 0 ? L("改用 \(combo.displayLabel)（推荐）", "Use \(combo.displayLabel) (suggested)") : L("改用 \(combo.displayLabel)", "Use \(combo.displayLabel)")
            let button = PillButton(title: title, style: index == 0 ? .primary : .secondary, target: self, action: #selector(altTapped(_:)))
            button.tag = index
            buttonsStack.addArrangedSubview(button)
        }
        buttonsStack.isHidden = alternatives.isEmpty
    }

    @objc private func altTapped(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < alternatives.count else { return }
        onApply?(alternatives[sender.tag])
    }
}

// MARK: - Preferences window controller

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
    private var directPasteSwitch: NSSwitch?
    private var alwaysPlainSwitch: NSSwitch?
    private var launchSwitch: NSSwitch?
    private var menuBarSwitch: NSSwitch?
    private var permissionRow: SettingsRow?
    private var permissionButton: PillButton?
    private var launchRow: SettingsRow?
    private var updateRow: SettingsRow?
    private var updateButton: PillButton?
    private var releaseButton: PillButton?
    private var autoUpdateSwitch: NSSwitch?

    // Shortcut
    private var conflictBanner: PrefsConflictBanner?
    private var recorderRow: SettingsRow?
    private var recorderButton: PillButton?
    private(set) var isRecording = false

    // History
    private(set) var retentionPanel: RetentionPanelView?

    // Privacy
    private var ignorePasswordsSwitch: NSSwitch?
    private var ignoreAutoGenSwitch: NSSwitch?
    private var addExcludeButton: PillButton?
    private var excludeList: NSScrollView?
    private var excludeListHeight: NSLayoutConstraint?
    private(set) var appPicker: NSPopover?
    private var pickerSearchField: NSTextField?
    private var pickerList: NSScrollView?
    private var installedAppsCache: [InstalledAppInfo] = []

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
                pageStack.topAnchor.constraint(equalTo: rootView.topAnchor, constant: 20),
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
    private func finalizePageLayout() {
        guard isBuilt else { return }
        rootView.layoutSubtreeIfNeeded()
        let content = NSSize(width: Self.width, height: ceil(pageStack.fittingSize.height) + 40)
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

    private func toggle(_ title: String, _ action: Selector) -> NSSwitch {
        let control = NSSwitch()
        control.controlSize = .small
        control.target = self
        control.action = action
        control.setAccessibilityLabel(title)
        control.setContentHuggingPriority(.required, for: .horizontal)
        return control
    }

    private func toggleRow(_ title: String, note: String = "", _ action: Selector) -> (SettingsRow, NSSwitch) {
        let control = toggle(title, action)
        return (SettingsRow(title: title, note: note, control: control), control)
    }

    // MARK: General page

    private func buildGeneralPage() {
        let banner = PrefsConflictBanner(frame: .zero)
        conflictBanner = banner
        addToPage(banner)

        let prefs = app?.preferences ?? Preferences()
        let system = L("跟随系统", "System")
        let languageTitle = L("语言", "Language"), appearanceTitle = L("外观", "Appearance")
        let language = SegmentedPicker(titles: [system, "简体中文", "English"], label: languageTitle,
                                       target: self, action: #selector(changeLanguage(_:)))
        language.selectItem(at: InterfaceLanguage.allCases.firstIndex(of: prefs.language) ?? 0)
        let appearance = SegmentedPicker(titles: [system, L("浅色", "Light"), L("深色", "Dark")], label: appearanceTitle,
                                         target: self, action: #selector(changeAppearance(_:)))
        appearance.selectItem(at: InterfaceAppearance.allCases.firstIndex(of: prefs.appearance) ?? 0)
        addToPage(SettingsCard([
            SettingsRow(title: languageTitle, control: language),
            SettingsRow(title: appearanceTitle, control: appearance)
        ]))

        let showTitle = L("显示 Clipora", "Show Clipora")
        let recorder = PillButton(title: "", style: .secondary, target: self, action: #selector(recorderTapped(_:)))
        recorder.widthAnchor.constraint(equalToConstant: 130).isActive = true
        recorder.setAccessibilityLabel(showTitle)
        let show = SettingsRow(title: showTitle, note: Self.recorderNote, control: recorder)
        recorderRow = show
        recorderButton = recorder

        let direct = toggleRow(L("直接粘贴", "Direct Paste"),
                               note: L("双击卡片或按回车，粘贴到刚才的应用", "Double-click or press Return to paste into the previous app"),
                               #selector(directPasteToggled(_:)))
        let permissionAction = PillButton(title: "", style: .secondary, target: self, action: #selector(requestAccessibility(_:)))
        permissionButton = permissionAction
        let permission = SettingsRow(title: L("直接粘贴需要授权", "Direct Paste needs permission"), note: " ",
                                     control: permissionAction)
        let plain = toggleRow(L("始终粘贴为纯文本", "Always paste as plain text"), #selector(alwaysPlainToggled(_:)))
        addToPage(SettingsCard([show, direct.0, permission, plain.0]))

        let launch = toggleRow(L("登录时启动", "Open at login"), #selector(launchAtLoginToggled(_:)))
        let menuBar = toggleRow(L("显示菜单栏图标", "Show menu bar icon"),
                                note: L("隐藏后，重新打开 Clipora 可进入设置", "When hidden, reopen Clipora to get here"),
                                #selector(menuBarToggled(_:)))
        addToPage(SettingsCard([launch.0, menuBar.0]))

        let release = PillButton(title: L("更新内容", "What’s New"), style: .blueText, target: self, action: #selector(openReleasePage(_:)))
        let update = PillButton(title: "", style: .secondary, target: self, action: #selector(updateTapped(_:)))
        let version = SettingsRow(title: "Clipora \(AppIdentity.version)", note: " ", control: NSStackView(views: [release, update]))
        let automatic = toggleRow(L("自动更新", "Update automatically"),
                                  note: L("在后台下载，空闲时重新启动 Clipora 完成安装", "Download in the background, then restart Clipora when idle"),
                                  #selector(autoUpdateToggled(_:)))
        addToPage(SettingsCard([version, automatic.0]))
        (updateRow, updateButton, releaseButton, autoUpdateSwitch) = (version, update, release, automatic.1)

        directPasteSwitch = direct.1
        permissionRow = permission
        alwaysPlainSwitch = plain.1
        (launchRow, launchSwitch) = launch
        menuBarSwitch = menuBar.1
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
        panel.onEnableDeferred = { [weak self] in self?.enableDeferredRetention() }
        panel.onLayoutChanged = { [weak self] in self?.finalizePageLayout() }
        panel.clearButton.target = self
        panel.clearButton.action = #selector(clearHistoryTapped(_:))
        retentionPanel = panel
        addToPage(panel)
    }

    // MARK: Privacy page

    private func buildPrivacyPage() {
        let passwords = toggleRow(L("忽略密码和敏感内容", "Ignore passwords and sensitive content"),
                                  note: L("自动识别，可能有遗漏", "Detected automatically; some may be missed"),
                                  #selector(ignorePasswordsToggled(_:)))
        let generated = toggleRow(L("忽略自动生成的内容", "Ignore automatically generated content"),
                                  note: L("跳过应用在后台写入的内容", "Skip content written by apps in the background"),
                                  #selector(ignoreAutoGenToggled(_:)))
        ignorePasswordsSwitch = passwords.1
        ignoreAutoGenSwitch = generated.1
        addToPage(SettingsCard([passwords.0, generated.0]))

        let add = PillButton(title: L("添加应用…", "Add App…"), style: .secondary, target: self, action: #selector(toggleExcludePicker(_:)))
        addExcludeButton = add
        let list = Self.listScrollView()
        excludeList = list
        excludeListHeight = list.heightAnchor.constraint(equalToConstant: 44)
        excludeListHeight?.isActive = true
        addToPage(SettingsCard([
            SettingsRow(title: L("不记录这些应用", "Ignored apps"), control: add),
            list
        ]))
        addToPage(SettingsPage.footnote(L("所有内容只保存在这台 Mac 上。", "Everything stays on this Mac.")))
    }

    private static func listScrollView() -> NSScrollView {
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
        guard let updater = app?.updater, currentTab == .general, let updateRow, let updateButton else { return }
        let (text, action) = updater.status
        var failed = false
        if case .failed = updater.state { failed = true }
        updateRow.setNote(text, color: failed ? Palette.warnOrange : Palette.textSecondary)
        updateButton.isHidden = action == nil
        switch action {
        case .check: updateButton.title = L("检查更新", "Check Now")
        case .download: updateButton.title = L("下载更新", "Download")
        case .restart: updateButton.title = L("重启并更新", "Restart to Update")
        case .retry: updateButton.title = L("重试", "Try Again")
        case nil: break
        }
        releaseButton?.isHidden = updater.latest?.page == nil
        autoUpdateSwitch?.state = app?.preferences.autoUpdate == true ? .on : .off
        autoUpdateSwitch?.isEnabled = updater.enabled
        finalizePageLayout()
    }

    private func refreshHistory() {
        guard let app, let panel = retentionPanel else { return }
        let prefs = app.preferences
        var deferredPlan: RetentionPlan?
        if prefs.retentionSetup == .deferred {
            deferredPlan = try? app.store.planRetentionChange(to: prefs.limits, now: Date())
        }
        panel.configure(RetentionPanelModel(
            retentionDays: prefs.retentionDays,
            diskQuotaMB: prefs.diskQuotaMB,
            setup: prefs.retentionSetup,
            usageBytes: (try? app.store.diskUsage().totalBytes) ?? 0,
            totalCount: (try? app.store.itemCount()) ?? 0,
            pinnedCount: (try? app.store.pinnedCount()) ?? 0,
            deferredRequiresConfirmation: deferredPlan?.requiresConfirmation ?? false,
            deferredDeleteCount: deferredPlan?.itemsToDelete.count ?? 0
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
            : L("在「隐私与安全性 › \(SystemPasteAutomation.permissionPaneName)」中打开 Clipora，没有就点「+」添加。\n更新后失效的话，先移除再重新添加。授权前可按 ⌘V 粘贴。",
                "Turn on Clipora in Privacy & Security › \(SystemPasteAutomation.permissionPaneName), or click + to add it.\nIf it stops working after an update, remove it and add it again. Until then, paste with ⌘V."), color: Palette.warnOrange)
        finalizePageLayout()
    }

    func refreshLaunchUI() {
        guard let app, currentTab == .general else { return }
        let status = app.services.launchAtLogin.status
        launchSwitch?.state = status == .enabled ? .on : .off
        switch status {
        case .requiresApproval:
            launchRow?.setNote(L("请在「系统设置 › 通用 › 登录项与扩展」中允许", "Allow it in System Settings → General → Login Items"), color: Palette.warnOrange)
        case .notFound:
            launchRow?.setNote(L("请先把 Clipora 移到「应用程序」文件夹", "Move Clipora to Applications first"), color: Palette.warnOrange)
        case .enabled, .notRegistered:
            launchRow?.setNote("")
        }
        finalizePageLayout()
    }

    private func refreshShortcut() {
        guard let app else { return }
        refreshConflictBanner()
        if !isRecording { recorderButton?.title = app.preferences.activation.displayLabel }
    }

    func refreshConflictBanner() {
        guard let app, let banner = conflictBanner else { return }
        if let info = app.activeHotkeyConflict {
            banner.isHidden = false
            banner.configure(
                title: L("旧版 Paste 正在运行并占用 \(info.combo.displayLabel)，本应用没有抢占", "Paste is already using \(info.combo.displayLabel)"),
                message: L("换一个快捷键，或在下方自行录制。", "Pick another shortcut, or record your own below."),
                alternatives: info.alternatives
            ) { [weak self] combo in
                self?.app?.applyAlternativeShortcut(combo)
                self?.endRecording()
                self?.refreshAll()
            }
        } else if let failure = app.hotkeyFailureMessage {
            banner.isHidden = false
            banner.configure(title: L("呼出快捷键 \(app.preferences.activation.displayLabel) 未生效", "Shortcut \(app.preferences.activation.displayLabel) is inactive"), message: failure, alternatives: []) { _ in }
        } else {
            banner.isHidden = true
        }
        finalizePageLayout()
    }

    private func refreshPrivacy() {
        guard let app else { return }
        ignorePasswordsSwitch?.state = app.preferences.ignorePasswords ? .on : .off
        ignoreAutoGenSwitch?.state = app.preferences.ignoreAutoGenerated ? .on : .off
        rebuildExcludeRows()
        if appPicker?.isShown == true { rebuildPickerRows() }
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
            let remove = PillButton(title: L("移除", "Remove"), style: .blueText, target: self, action: #selector(removeExcluded(_:)))
            remove.tag = index
            return SettingsRow(title: excluded.displayName, icon: appIcon(bundleID: excluded.bundleID), control: remove)
        }
        Self.fill(list, with: rows)
        // Only an unusually long list scrolls, and only inside its own card.
        excludeListHeight?.constant = CGFloat(min(rows.count, 6)) * 44
        list.isHidden = rows.isEmpty
    }

    private func rebuildPickerRows() {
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
            let name = makeLabel(info.name, font: Fonts.system(13), color: added ? Palette.textTertiary : Palette.textPrimary)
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

    @objc private func directPasteToggled(_ sender: NSSwitch) {
        guard let app else { return }
        let enabled = sender.state == .on
        app.updatePreferences { $0.directPaste = enabled }
        if enabled && app.services.automation.accessibilityStatus == .denied {
            app.showAccessibilitySettings(request: true)
        } else {
            app.toast.show(enabled ? L("Direct Paste 已开启：双击或按回车直接粘贴", "Direct Paste on. Double-click or press Return to paste.") : L("Direct Paste 已关闭：双击或按回车复制", "Direct Paste off. Double-click or press Return to copy."))
        }
        refreshPermissionUI()
        app.refreshShelfState()
    }

    @objc private func alwaysPlainToggled(_ sender: NSSwitch) {
        let enabled = sender.state == .on
        app?.updatePreferences { $0.alwaysPlainText = enabled }
        app?.refreshShelfState()
    }

    @objc private func launchAtLoginToggled(_ sender: NSSwitch) {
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

    @objc private func menuBarToggled(_ sender: NSSwitch) {
        let enabled = sender.state == .on
        app?.updatePreferences { $0.showMenuBarIcon = enabled }
        app?.applyMenuBarVisibility()
    }

    @MainActor @objc private func autoUpdateToggled(_ sender: NSSwitch) {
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

    /// Deferred banner action (§6.3): re-preview against the current history; confirm deletes and
    /// activates, cancel stays deferred, no deletion activates directly.
    func enableDeferredRetention() {
        guard let app else { return }
        let limits = app.preferences.limits
        do {
            let plan = try app.store.planRetentionChange(to: limits, now: Date())
            if plan.requiresConfirmation {
                app.dialogController.presentConfirm(
                    title: L("启用新的保留规则并清理旧历史？", "Enable new limits and clean up history?"),
                    message: CliporaAppController.migrationConfirmationMessage(for: plan),
                    confirmLabel: L("清理并启用", "Clean Up and Enable"),
                    cancelLabel: L("暂不清理", "Later"),
                    danger: true,
                    onConfirm: { [weak self, weak app] in
                        guard let self, let app else { return }
                        do {
                            let result = try app.store.resolvePendingRetention(confirm: true, now: Date())
                            app.reloadPreferencesFromStore()
                            app.resetOverLimitNotification()
                            app.refreshShelfData()
                            self.refreshAll()
                            self.finalizePageLayout()
                            app.showMigrationEnabledToast(result)
                        } catch {
                            app.showRetentionFailureToast(error)
                            self.refreshAll()
                            self.finalizePageLayout()
                        }
                    },
                    onCancel: { [weak self, weak app] in
                        guard let self, let app else { return }
                        _ = try? app.store.resolvePendingRetention(confirm: false, now: Date())
                        app.reloadPreferencesFromStore()
                        app.refreshShelfData()
                        self.refreshAll()
                        self.finalizePageLayout()
                    }
                )
            } else {
                let result = try app.store.resolvePendingRetention(confirm: true, now: Date())
                app.reloadPreferencesFromStore()
                app.resetOverLimitNotification()
                app.refreshShelfData()
                refreshAll()
                finalizePageLayout()
                app.showDeferredEnabledToast(result)
            }
        } catch {
            app.showRetentionFailureToast(error)
            refreshAll()
            finalizePageLayout()
        }
    }

    @objc private func clearHistoryTapped(_ sender: Any?) {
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

    // MARK: Shortcut recording

    private static var recorderNote: String { L("点击右侧，按下新的快捷键", "Click to record a new shortcut") }
    private static var recordingPrompt: String { L("请按下快捷键…", "Press shortcut…") }

    @objc private func recorderTapped(_ sender: NSButton) {
        guard !isRecording else { return cancelRecording() }
        isRecording = true
        recorderButton?.title = Self.recordingPrompt
        setRecorderNote(L("按下新的组合键，Esc 取消", "Press a new shortcut, or Esc to cancel"))
    }

    /// Shows ⌃⌥… while the keys are held, so combinations are visible before the last key.
    private func showHeldModifiers(_ event: NSEvent) {
        guard isRecording else { return }
        let symbols = KeyCombo(event: event).modifierSymbols
        recorderButton?.title = symbols.isEmpty ? Self.recordingPrompt : symbols + "…"
    }

    private func setRecorderNote(_ text: String, error: Bool = false) {
        recorderRow?.setNote(text, color: error ? Palette.dangerRed : Palette.textSecondary)
        finalizePageLayout()
    }

    private func endRecording() {
        guard isRecording else { return }
        isRecording = false
        setRecorderNote(Self.recorderNote)
    }

    func cancelRecording() {
        guard isRecording else { return }
        endRecording()
        refreshShortcut()
    }

    private func finishRecording(_ event: NSEvent) {
        guard let app, isRecording else { return }
        let combo = KeyCombo(event: event)
        if let error = app.preferences.validateActivation(combo) {
            // Keep recording so the user can try another combination; the saved key is unchanged.
            recorderButton?.title = Self.recordingPrompt
            setRecorderNote(error.message, error: true)
            return
        }
        endRecording()
        let result = app.applyActivationShortcut(combo)
        refreshShortcut()
        if result.status == .failed {
            setRecorderNote(result.message ?? L("快捷键注册失败，请换一个组合。", "Shortcut unavailable. Try another combination."), error: true)
        } else {
            app.toast.show(L("激活快捷键已改为 \(combo.displayLabel)", "Shortcut set to \(combo.displayLabel)"))
        }
    }

    // MARK: Rules actions

    @objc private func toggleExcludePicker(_ sender: NSView) {
        if let appPicker, appPicker.isShown { return appPicker.close() }
        installedAppsCache = app?.services.installedApps.installedApplications() ?? []

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 340))
        let search = NSSearchField()
        search.placeholderString = L("搜索应用", "Search apps")
        search.delegate = self
        search.translatesAutoresizingMaskIntoConstraints = false
        let list = Self.listScrollView()
        content.addSubview(search)
        content.addSubview(list)
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: 300), content.heightAnchor.constraint(equalToConstant: 340),
            search.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            search.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            search.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            list.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            list.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            list.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            list.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8)
        ])
        pickerSearchField = search
        pickerList = list
        rebuildPickerRows()

        let controller = NSViewController()
        controller.view = content
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        appPicker = popover
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        content.window?.makeFirstResponder(search)
    }

    @objc private func removeExcluded(_ sender: NSButton) {
        guard let app else { return }
        let index = sender.tag
        guard index >= 0, index < app.preferences.excludeApps.count else { return }
        let removed = app.preferences.excludeApps[index]
        app.updatePreferences { $0.excludeApps.remove(at: index) }
        app.toast.show(L("已从排除列表移除「\(removed.name)」，将恢复保存它的历史", "Clipora will record copies from “\(removed.displayName)” again"))
        refreshPrivacy()
        finalizePageLayout()
    }

    private func addExcludedApp(_ info: InstalledAppInfo) {
        guard let app else { return }
        if app.preferences.excludeApps.contains(where: { $0.matches(bundleID: info.bundleID, appName: info.name) }) {
            return
        }
        app.updatePreferences {
            $0.excludeApps.append(ExcludedApp(name: info.name, bundleID: info.bundleID))
        }
        app.toast.show(L("已将「\(info.name)」加入排除列表", "Added “\(info.name)” to excluded apps"))
        refreshPrivacy()
        finalizePageLayout()
    }

    @objc private func ignorePasswordsToggled(_ sender: NSSwitch) {
        let enabled = sender.state == .on
        app?.updatePreferences { $0.ignorePasswords = enabled }
    }

    @objc private func ignoreAutoGenToggled(_ sender: NSSwitch) {
        let enabled = sender.state == .on
        app?.updatePreferences { $0.ignoreAutoGenerated = enabled }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === pickerSearchField else { return }
        rebuildPickerRows()
    }
}
