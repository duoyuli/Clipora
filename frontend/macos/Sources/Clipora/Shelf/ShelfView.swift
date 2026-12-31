//
//  ShelfView.swift
//  Clipora
//
//  Content view of the bottom shelf: pinboard tabs (+ add), search box, conflict banner,
//  horizontally scrolling card rail, empty states and the dynamic hints bar.
//

import AppKit
import CliporaCore

// MARK: - Pinboard tab

final class BoardTabView: NSView {
    let board: Board
    var isSelectedTab = false { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?
    var onRightClick: ((NSEvent) -> Void)?
    private var isHovering = false
    private var trackingArea: NSTrackingArea?

    static func width(for board: Board) -> CGFloat {
        let textWidth = min(150, ceil(labelWidth(board.name)))
        return 10 + 7 + textWidth + 22
    }

    private static func labelWidth(_ text: String) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: Fonts.system(13, .medium)]
        return (text as NSString).size(withAttributes: attrs).width
    }

    init(board: Board, selected: Bool) {
        self.board = board
        self.isSelectedTab = selected
        super.init(frame: .zero)
        toolTip = board.isSystem ? L("剪贴板历史", "Clipboard History") : L("右键可重命名或删除", "Right-click to rename or delete")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?(event)
    }

    override func draw(_ dirtyRect: NSRect) {
        let pillRect = bounds.insetBy(dx: 0.5, dy: 1)
        if isSelectedTab {
            let bg = NSColor.dynamic(light: NSColor(hex: "#66666E").withAlphaComponent(0.78),
                                     dark: NSColor.white.withAlphaComponent(0.20))
            bg.setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: 8, yRadius: 8).fill()
        } else if isHovering {
            NSColor.dynamic(light: NSColor.black.withAlphaComponent(0.055), dark: NSColor.white.withAlphaComponent(0.08)).setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: 8, yRadius: 8).fill()
        }
        // Color dot
        let dotColor = NSColor(hex: board.colorHex)
        let dotRect = NSRect(x: 10, y: (bounds.height - 10) / 2, width: 10, height: 10)
        dotColor.setFill()
        NSBezierPath(ovalIn: dotRect).fill()
        NSColor.black.withAlphaComponent(0.14).setStroke()
        let dotStroke = NSBezierPath(ovalIn: dotRect.insetBy(dx: 0.25, dy: 0.25))
        dotStroke.lineWidth = 0.6
        dotStroke.stroke()
        // Label
        let color = isSelectedTab ? NSColor.white : Palette.textPrimary
        let attrs: [NSAttributedString.Key: Any] = [
            .font: Fonts.system(13, .medium),
            .foregroundColor: color
        ]
        let maxTextWidth = bounds.width - 10 - 7 - 22
        let textRect = NSRect(x: 27, y: (bounds.height - 17) / 2, width: maxTextWidth, height: 17)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        var titleAttrs = attrs
        titleAttrs[.paragraphStyle] = paragraph
        (board.name as NSString).draw(in: textRect, withAttributes: titleAttrs)
    }
}

// MARK: - Search box

final class SearchBoxView: NSView, NSTextFieldDelegate {
    let textField = NSTextField(frame: .zero)
    private let iconView = NSImageView()
    private let clearButton = NSButton(frame: .zero)
    let filterButton = NSButton(frame: .zero)
    var onQueryChange: ((String) -> Void)?
    var onClear: (() -> Void)?
    var onFilter: (() -> Void)?
    /// The kind the shelf is filtered by, named on the filter button.
    var kind: ClipKind? { didSet { if kind != oldValue { updateAppearance() } } }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.black.withAlphaComponent(0.13).cgColor
        layer?.backgroundColor = NSColor.dynamic(light: NSColor.white.withAlphaComponent(0.62), dark: NSColor(calibratedWhite: 0.2, alpha: 0.55)).cgColor

        iconView.image = symbolImage("magnifyingglass", pointSize: 13, weight: .medium)
        iconView.contentTintColor = Palette.textSecondary
        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)

        textField.isEditable = true
        textField.isSelectable = true
        textField.isBezeled = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = Fonts.system(13)
        textField.textColor = Palette.textPrimary
        textField.placeholderString = L("搜索剪贴内容", "Search clipboard")
        textField.placeholderAttributedString = NSAttributedString(string: L("搜索剪贴内容", "Search clipboard"), attributes: [
            .font: Fonts.system(13),
            .foregroundColor: NSColor.dynamic(light: NSColor(hex: "#7B7B84"), dark: NSColor(hex: "#9A9AA3"))
        ])
        textField.lineBreakMode = .byTruncatingTail
        textField.cell?.usesSingleLineMode = true
        textField.cell?.isScrollable = true
        textField.cell?.wraps = false
        textField.delegate = self
        textField.cell?.sendsActionOnEndEditing = false
        addSubview(textField)

        clearButton.isBordered = false
        clearButton.wantsLayer = true
        clearButton.layer?.cornerRadius = 9
        clearButton.layer?.backgroundColor = NSColor(calibratedWhite: 0.48, alpha: 0.85).cgColor
        clearButton.attributedTitle = NSAttributedString(string: "×", attributes: [
            .font: Fonts.system(13, .semibold),
            .foregroundColor: NSColor.white
        ])
        clearButton.target = self
        clearButton.action = #selector(clearTapped(_:))
        clearButton.refusesFirstResponder = true
        clearButton.isHidden = true
        addSubview(clearButton)

        filterButton.isBordered = false
        filterButton.wantsLayer = true
        filterButton.layer?.cornerRadius = 6
        filterButton.imagePosition = .imageLeading
        filterButton.imageHugsTitle = true
        filterButton.target = self
        filterButton.action = #selector(filterTapped(_:))
        filterButton.refusesFirstResponder = true
        filterButton.toolTip = L("按类型筛选", "Filter by type")
        filterButton.setAccessibilityLabel(L("按类型筛选", "Filter by type"))
        addSubview(filterButton)
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        iconView.frame = NSRect(x: 9, y: (bounds.height - 15) / 2, width: 15, height: 15)
        let filterWidth = kind == nil ? 26 : ceil(filterButton.intrinsicContentSize.width) + 12
        filterButton.frame = NSRect(x: bounds.width - 5 - filterWidth, y: (bounds.height - 22) / 2, width: filterWidth, height: 22)
        clearButton.frame = NSRect(x: filterButton.frame.minX - 4 - 18, y: (bounds.height - 18) / 2, width: 18, height: 18)
        let textHeight = textField.intrinsicContentSize.height
        let textEnd = (textField.stringValue.isEmpty ? filterButton : clearButton).frame.minX - 4
        textField.frame = NSRect(x: 30, y: (bounds.height - textHeight) / 2, width: max(0, textEnd - 30), height: textHeight)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        for button in [clearButton, filterButton] where !button.isHidden && button.frame.contains(local) { return button }
        return textField
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(textField)
    }

    func setText(_ text: String) {
        textField.stringValue = text
        updateAppearance()
    }

    func focus() {
        window?.makeFirstResponder(textField)
        if let editor = textField.currentEditor() {
            let length = textField.stringValue.utf16.count
            editor.selectedRange = NSRange(location: length, length: 0)
        }
    }

    var hasMarkedText: Bool {
        if let editor = textField.currentEditor() as? NSTextView { return editor.hasMarkedText() }
        if let editor = window?.fieldEditor(false, for: textField) as? NSTextView { return editor.hasMarkedText() }
        return false
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance { applyAppearance() }
    }

    private func applyAppearance() {
        let hasQuery = !textField.stringValue.isEmpty
        clearButton.isHidden = !hasQuery
        iconView.contentTintColor = hasQuery ? Palette.blue : Palette.textSecondary
        filterButton.image = symbolImage(kind.map(CardView.symbolName) ?? "line.3.horizontal.decrease", pointSize: kind == nil ? 13 : 11, weight: .medium)
        filterButton.contentTintColor = kind == nil ? Palette.textSecondary : Palette.blue
        filterButton.attributedTitle = NSAttributedString(string: kind?.displayName ?? "", attributes: [
            .font: Fonts.system(11.5, .medium), .foregroundColor: Palette.blue
        ])
        filterButton.layer?.backgroundColor = kind == nil ? nil : Palette.blue.withAlphaComponent(0.16).cgColor
        filterButton.setAccessibilityValue(kind?.displayName ?? L("全部类型", "All Types"))
        if hasQuery {
            layer?.borderWidth = 2
            layer?.borderColor = Palette.blue.cgColor
            layer?.backgroundColor = NSColor.dynamic(light: NSColor.white.withAlphaComponent(0.97), dark: NSColor(calibratedWhite: 0.16, alpha: 0.85)).cgColor
        } else {
            let editing = window?.firstResponder === textField.currentEditor()
            layer?.borderWidth = editing ? 1.6 : 1
            layer?.borderColor = (editing ? Palette.blue.withAlphaComponent(0.65) : NSColor.black.withAlphaComponent(0.13)).cgColor
            layer?.backgroundColor = NSColor.dynamic(light: NSColor.white.withAlphaComponent(0.62), dark: NSColor(calibratedWhite: 0.2, alpha: 0.55)).cgColor
        }
        needsLayout = true
    }

    func controlTextDidChange(_ obj: Notification) {
        updateAppearance()
        // While an input method is composing (marked text), don't filter by the raw pinyin;
        // wait for the committed text so the shelf keeps its cards and only filters on commit.
        if hasMarkedText { return }
        onQueryChange?(textField.stringValue)
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        updateAppearance()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        updateAppearance()
    }

    @objc private func clearTapped(_ sender: Any?) {
        onClear?()
    }

    @objc private func filterTapped(_ sender: Any?) {
        onFilter?()
    }
}

// MARK: - Hints bar

struct HintSegment {
    var keys: [String] = []
    var text: String
    var color: NSColor?
    var isDragIcon: Bool = false
}

final class HintsView: NSView {
    override var isFlipped: Bool { true }
    var segments: [HintSegment] = [] { didSet { needsDisplay = true } }

    private let keyFont = Fonts.mono(10.5, .semibold)
    private let textFont = Fonts.system(10.8, .regular)
    private let keyGap: CGFloat = 3
    private let textGap: CGFloat = 4
    private let segmentGap: CGFloat = 14
    private let sidePadding: CGFloat = 18

    private func keySize(_ key: String) -> NSSize {
        let w = ceil((key as NSString).size(withAttributes: [.font: keyFont]).width)
        return NSSize(width: w + 9, height: 18)
    }

    private func textWidth(_ segment: HintSegment) -> CGFloat {
        ceil((segment.text as NSString).size(withAttributes: [.font: textFont]).width) + (segment.isDragIcon ? 15 : 0)
    }

    private func width(of segment: HintSegment) -> CGFloat {
        var w: CGFloat = 0
        for (i, key) in segment.keys.enumerated() {
            w += keySize(key).width
            if i < segment.keys.count - 1 { w += keyGap }
        }
        if !segment.keys.isEmpty { w += textGap }
        w += textWidth(segment)
        return w
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !segments.isEmpty else { return }
        var visible = segments
        func totalWidth(_ list: [HintSegment]) -> CGFloat {
            let sum = list.reduce(CGFloat(0)) { $0 + width(of: $1) }
            return sum + CGFloat(max(0, list.count - 1)) * segmentGap
        }
        let maxWidth = bounds.width - sidePadding * 2
        // Flags (orange) and the drag hint stay; hide trailing standard hints on narrow screens.
        while visible.count > 2 && totalWidth(visible) > maxWidth {
            visible.removeLast()
        }
        let total = totalWidth(visible)
        var x = max(sidePadding, (bounds.width - total) / 2)
        let y: CGFloat = (bounds.height - 18) / 2

        for (idx, segment) in visible.enumerated() {
            let color = segment.color ?? NSColor.dynamic(light: NSColor(hex: "#45454C").withAlphaComponent(0.72),
                                                         dark: NSColor.white.withAlphaComponent(0.65))
            if segment.isDragIcon {
                NSColor(hex: "#2F6FDC").setStroke()
                let icon = NSBezierPath()
                icon.move(to: NSPoint(x: x + 2, y: y + 9))
                icon.line(to: NSPoint(x: x + 10, y: y + 9))
                icon.move(to: NSPoint(x: x + 2, y: y + 9))
                icon.line(to: NSPoint(x: x + 4.5, y: y + 6.5))
                icon.move(to: NSPoint(x: x + 2, y: y + 9))
                icon.line(to: NSPoint(x: x + 4.5, y: y + 11.5))
                icon.move(to: NSPoint(x: x + 10, y: y + 9))
                icon.line(to: NSPoint(x: x + 7.5, y: y + 6.5))
                icon.move(to: NSPoint(x: x + 10, y: y + 9))
                icon.line(to: NSPoint(x: x + 7.5, y: y + 11.5))
                icon.lineWidth = 1.2
                icon.lineCapStyle = .round
                icon.stroke()
                x += 15
            }
            for (i, key) in segment.keys.enumerated() {
                let size = keySize(key)
                let rect = NSRect(x: x, y: y, width: size.width, height: size.height)
                let keyBg = NSColor.dynamic(light: NSColor.white.withAlphaComponent(0.72), dark: NSColor.white.withAlphaComponent(0.10))
                keyBg.setFill()
                let path = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
                path.fill()
                NSColor.dynamic(light: NSColor.black.withAlphaComponent(0.16), dark: NSColor.white.withAlphaComponent(0.18)).setStroke()
                path.lineWidth = 0.8
                path.stroke()
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = .center
                let keyAttrs: [NSAttributedString.Key: Any] = [
                    .font: keyFont,
                    .foregroundColor: segment.color ?? Palette.textSecondary,
                    .paragraphStyle: paragraph
                ]
                (key as NSString).draw(in: NSRect(x: x, y: y + 3, width: size.width, height: 13), withAttributes: keyAttrs)
                x += size.width
                if i < segment.keys.count - 1 { x += keyGap }
            }
            if !segment.keys.isEmpty { x += textGap }
            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: segment.color == nil ? textFont : Fonts.system(10.8, .medium),
                .foregroundColor: color
            ]
            (segment.text as NSString).draw(at: NSPoint(x: x, y: y + 2), withAttributes: labelAttrs)
            x += textWidth(segment)
            if idx < visible.count - 1 { x += segmentGap }
        }
    }
}

// MARK: - Empty state

final class EmptyStateView: NSView {
    enum Action {
        case clearSearch
        case openPreferences
        case backToHistory
        case none
    }

    private let iconView = NSImageView()
    private let titleLabel: NSTextField
    private let subLabel: NSTextField
    private let actionButton: PillButton
    private let stack = NSStackView()
    private var action: Action = .none
    var onAction: ((Action) -> Void)?

    override init(frame frameRect: NSRect) {
        titleLabel = makeLabel("", font: Fonts.system(19, .semibold), color: Palette.textPrimary, lines: 1, alignment: .center)
        subLabel = makeLabel("", font: Fonts.system(12.5), color: Palette.textSecondary, lines: 0, alignment: .center)
        actionButton = PillButton(title: L("清除搜索", "Clear search"), style: .secondary, target: nil, action: nil)
        super.init(frame: frameRect)
        iconView.image = symbolImage("tray", pointSize: 44, weight: .regular)
        iconView.contentTintColor = Palette.textTertiary
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(iconView)
        stack.setCustomSpacing(8, after: iconView)
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(subLabel)
        stack.setCustomSpacing(12, after: subLabel)
        stack.addArrangedSubview(actionButton)
        addSubview(stack)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 50),
            iconView.heightAnchor.constraint(equalToConstant: 50),
            subLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8)
        ])
        actionButton.target = self
        actionButton.action = #selector(buttonTapped(_:))
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, message: String, buttonTitle: String?, action: Action) {
        titleLabel.stringValue = title
        subLabel.stringValue = message
        self.action = action
        if let buttonTitle {
            actionButton.title = buttonTitle
            actionButton.isHidden = false
        } else {
            actionButton.isHidden = true
        }
    }

    @objc private func buttonTapped(_ sender: Any?) {
        onAction?(action)
    }
}

// MARK: - Conflict bar

final class ConflictBarView: NSView {
    private let messageLabel = makeLabel("", font: Fonts.system(11.8, .medium), color: Palette.warnOrange, lines: 1)
    private let closeButton = NSButton(frame: .zero)
    private var altButtons: [PillButton] = []
    var onApplyAlternative: ((KeyCombo) -> Void)?
    var onDismiss: (() -> Void)?
    private var alternatives: [KeyCombo] = []

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.dynamic(light: NSColor(hex: "#FFF1DC").withAlphaComponent(0.92),
                                                 dark: NSColor(hex: "#4A3214").withAlphaComponent(0.9)).cgColor
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 0.8
        layer?.borderColor = NSColor(hex: "#FF9F2E").withAlphaComponent(0.5).cgColor
        addSubview(messageLabel)
        closeButton.isBordered = false
        closeButton.attributedTitle = NSAttributedString(string: "×", attributes: [
            .font: Fonts.system(14, .medium),
            .foregroundColor: Palette.warnOrange
        ])
        closeButton.target = self
        closeButton.action = #selector(closeTapped(_:))
        closeButton.refusesFirstResponder = true
        addSubview(closeButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(message: String, alternatives: [KeyCombo]) {
        messageLabel.stringValue = message
        if alternatives != self.alternatives {
            altButtons.forEach { $0.removeFromSuperview() }
            altButtons = []
            self.alternatives = alternatives
            for (index, combo) in alternatives.enumerated() {
                let title = index == 0 ? L("改用 \(combo.displayLabel)", "Use \(combo.displayLabel)") : combo.displayLabel
                let button = PillButton(title: title, style: index == 0 ? .primary : .secondary, target: self, action: #selector(altTapped(_:)))
                button.tag = index
                addSubview(button)
                altButtons.append(button)
            }
        } else {
            for (index, button) in altButtons.enumerated() {
                let combo = alternatives[index]
                button.title = index == 0 ? L("改用 \(combo.displayLabel)", "Use \(combo.displayLabel)") : combo.displayLabel
            }
        }
        needsLayout = true
    }

    @objc private func altTapped(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < alternatives.count else { return }
        onApplyAlternative?(alternatives[sender.tag])
    }

    @objc private func closeTapped(_ sender: Any?) {
        onDismiss?()
    }

    override func layout() {
        super.layout()
        var x = bounds.width - 12 - 20
        closeButton.frame = NSRect(x: x, y: (bounds.height - 20) / 2, width: 20, height: 20)
        x -= 8
        for button in altButtons.reversed() {
            let size = button.intrinsicContentSize
            x -= size.width
            button.frame = NSRect(x: x, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            x -= 7
        }
        let labelX: CGFloat = 12
        let labelWidth = max(60, x - labelX)
        messageLabel.frame = NSRect(x: labelX, y: (bounds.height - 17) / 2, width: labelWidth, height: 17)
    }
}

// MARK: - ShelfView

final class ShelfView: NSView, NSTextFieldDelegate {
    weak var app: CliporaAppController?
    weak var windowController: ShelfWindowController?

    private(set) var boards: [Board] = []
    private(set) var visibleItems: [ClipItem] = []
    private(set) var rawBoardItems: [ClipItem] = []
    private(set) var selectedID: String?
    private(set) var query: String = ""
    /// Only cards of this kind are shown; nil shows all.
    private(set) var kindFilter: ClipKind? { didSet { searchBox.kind = kindFilter } }
    private var isFiltering: Bool { kindFilter != nil || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    let topBar = NSView()
    private let tabsContainer = NSView()
    var tabViews: [BoardTabView] = []
    private let addBoardButton = NSButton(frame: .zero)
    let searchBox = SearchBoxView(frame: .zero)
    let conflictBar = ConflictBarView(frame: .zero)
    let railScroll = RailScrollView(frame: .zero)
    let railView = RailView(frame: .zero)
    let emptyState = EmptyStateView(frame: .zero)
    private lazy var permissionButton = PillButton(title: L("直接粘贴需要授权 ›", "Allow Direct Paste ›"), style: .warningLink,
                                                   target: self, action: #selector(requestPermission))
    @objc private func requestPermission() {
        app?.showAccessibilitySettings(request: true)
    }

    let hintsView = HintsView(frame: .zero)

    private var conflictDismissed = false
    private var baseHeight: CGFloat = 324

    // Drag state
    private struct DragState {
        var itemID: String
        var originalIndex: Int
        var startPoint: NSPoint
        var grabOffsetX: CGFloat
        var active: Bool
        var targetIndex: Int
        weak var card: CardView?
    }
    private var lastClickedID: String?
    private var dragState: DragState?
    private var suppressClicksUntil: TimeInterval = 0

    var currentBoard: Board {
        let id = app?.preferences.lastBoardID ?? Board.systemID
        return boards.first(where: { $0.id == id }) ?? boards.first ?? Board.system()
    }

    var selectedItem: ClipItem? {
        guard let selectedID else { return nil }
        return visibleItems.first(where: { $0.id == selectedID })
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupSubviews()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupSubviews() {
        // Top bar
        topBar.translatesAutoresizingMaskIntoConstraints = true
        addSubview(topBar)
        tabsContainer.addSubview(addBoardButton)
        topBar.addSubview(tabsContainer)
        addBoardButton.isBordered = false
        addBoardButton.title = "+"
        addBoardButton.font = Fonts.system(20, .regular)
        addBoardButton.contentTintColor = Palette.textPrimary
        addBoardButton.target = self
        addBoardButton.action = #selector(addBoardTapped(_:))
        addBoardButton.refusesFirstResponder = true
        addBoardButton.toolTip = L("创建 Pinboard", "New Pinboard")
        addBoardButton.translatesAutoresizingMaskIntoConstraints = true

        searchBox.onQueryChange = { [weak self] text in
            self?.handleQueryChanged(text)
        }
        searchBox.onClear = { [weak self] in
            self?.clearQueryAndFocus(keepKind: true)
        }
        searchBox.onFilter = { [weak self] in self?.showKindMenu() }
        topBar.addSubview(searchBox)

        // Conflict bar
        addSubview(conflictBar)
        conflictBar.isHidden = true
        conflictBar.onApplyAlternative = { [weak self] combo in
            self?.app?.applyAlternativeShortcut(combo)
        }
        conflictBar.onDismiss = { [weak self] in
            self?.conflictDismissed = true
            self?.refreshConflictBar()
            self?.needsLayout = true
            self?.layoutSubtreeIfNeeded()
        }

        // Rail scroll view
        railScroll.drawsBackground = false
        railScroll.backgroundColor = .clear
        railScroll.hasHorizontalScroller = false
        railScroll.hasVerticalScroller = false
        railScroll.autohidesScrollers = true
        railScroll.borderType = .noBorder
        railScroll.horizontalScrollElasticity = .allowed
        railScroll.verticalScrollElasticity = .none
        railScroll.contentView.postsBoundsChangedNotifications = true
        railScroll.documentView = railView
        addSubview(railScroll)
        NotificationCenter.default.addObserver(self, selector: #selector(railBoundsChanged(_:)),
                                               name: NSView.boundsDidChangeNotification, object: railScroll.contentView)

        // Empty state overlays the rail area
        addSubview(emptyState)
        emptyState.isHidden = true
        emptyState.onAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .clearSearch:
                self.clearQueryAndFocus()
            case .openPreferences:
                self.app?.openPreferences(tab: .general)
            case .backToHistory:
                self.applyBoard(Board.systemID)
            case .none:
                break
            }
        }

        // Hints
        addSubview(hintsView)
        permissionButton.isHidden = true
        addSubview(permissionButton)
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        topBar.frame = NSRect(x: 0, y: 0, width: w, height: 56)

        let searchWidth: CGFloat = 252
        let searchHeight: CGFloat = 32
        searchBox.frame = NSRect(x: w - 24 - searchWidth, y: (56 - searchHeight) / 2, width: searchWidth, height: searchHeight)
        let tabsAvailable = max(120, w - 24 - searchWidth - 20 - 24)
        layoutTabs(availableWidth: tabsAvailable)

        let conflictHeight: CGFloat = conflictBar.isHidden ? 0 : 34
        if !conflictBar.isHidden {
            conflictBar.frame = NSRect(x: 20, y: 52, width: w - 40, height: 30)
        } else {
            conflictBar.frame = NSRect(x: 20, y: 52, width: w - 40, height: 0)
        }

        let hintsHeight: CGFloat = 30
        let railTop = 56 + (conflictHeight > 0 ? conflictHeight : 2)
        let railBottom = h - hintsHeight
        let railHeight = max(60, railBottom - railTop)
        railScroll.frame = NSRect(x: 0, y: railTop, width: w, height: railHeight)
        emptyState.frame = NSRect(x: 0, y: railTop, width: w, height: railHeight)
        let inset = permissionButton.isHidden ? 0 : permissionButton.intrinsicContentSize.width + 12
        permissionButton.frame = NSRect(x: 12, y: h - hintsHeight, width: max(0, inset - 12), height: hintsHeight)
        // Reserve the same space on both sides so the hints stay centered next to the permission button.
        hintsView.frame = NSRect(x: inset, y: h - hintsHeight, width: max(0, w - inset * 2), height: hintsHeight)

        railView.areaHeight = railHeight
        railView.cardTop = 4
        railView.cardHeight = max(110, railHeight - 10)
        if railView.frame.size.height != railHeight {
            let width = max(railView.contentWidth, railScroll.contentSize.width)
            railView.frame = NSRect(x: 0, y: 0, width: width, height: railHeight)
            railView.updateVisibleCards()
        }
    }

    private func layoutTabs(availableWidth: CGFloat) {
        for view in tabViews { view.removeFromSuperview() }
        tabViews = []
        let orderedBoards = sortedBoards()
        let tabW: CGFloat = 30
        let boardWidths = orderedBoards.map { BoardTabView.width(for: $0) }
        let plusWidth: CGFloat = 28
        let totalTabs = boardWidths.reduce(0, +) + CGFloat(max(0, orderedBoards.count - 1)) * 2
        let total = totalTabs + 2 + plusWidth
        // Center on the whole shelf, shifting left only when the group would reach the search box.
        let inset: CGFloat = 24
        let startX = max(0, min((bounds.width - total) / 2 - inset, availableWidth - total))
        var x = startX
        for (idx, board) in orderedBoards.enumerated() {
            let w = boardWidths[idx]
            if x + w > availableWidth - 4 { break }
            let tab = BoardTabView(board: board, selected: board.id == currentBoard.id)
            tab.frame = NSRect(x: x, y: 0, width: w, height: tabW)
            tab.onClick = { [weak self] in
                self?.applyBoard(board.id)
            }
            tab.onRightClick = { [weak self] event in
                guard let self, let window = self.window else { return }
                let screenPoint = window.convertPoint(toScreen: event.locationInWindow)
                self.app?.showBoardTabContextMenu(board: board, at: screenPoint)
            }
            tabsContainer.addSubview(tab)
            tabViews.append(tab)
            x += w + 2
        }
        addBoardButton.frame = NSRect(x: min(x, availableWidth - plusWidth), y: (56 - 28) / 2, width: plusWidth, height: 28)
        tabsContainer.frame = NSRect(x: inset, y: 0, width: availableWidth, height: 56)
        tabsContainer.layer?.masksToBounds = true
        tabsContainer.wantsLayer = true
        for tab in tabViews {
            tab.frame.origin.y = (56 - tabW) / 2
        }
    }

    private func sortedBoards() -> [Board] {
        // Store returns system board first, then custom boards by sort order.
        boards
    }

    // MARK: Data loading

    func prepareForShow() {
        lastClickedID = nil
        query = ""
        kindFilter = nil
        searchBox.setText("")
        conflictDismissed = false
        // Always open on the newest card, not where the shelf was left last time.
        reloadData(persist: true, resetScroll: true, forceFirstSelection: true)
        focusSearch()
    }

    func reloadData(preferredSelection: String? = nil, persist: Bool = false, resetScroll: Bool = false, forceFirstSelection: Bool = false) {
        guard let app else { return }
        boards = (try? app.store.boards()) ?? [Board.system()]
        var prefs = app.preferences
        if !boards.contains(where: { $0.id == prefs.lastBoardID }), let first = boards.first {
            app.updatePreferences { $0.lastBoardID = first.id }
            prefs = app.preferences
        }
        let board = currentBoard
        rawBoardItems = (try? app.store.items(inBoard: board.id)) ?? []
        visibleItems = filterItems(rawBoardItems)

        let candidate = forceFirstSelection ? nil : (preferredSelection ?? selectedID ?? prefs.selectedItemID)
        if let candidate, visibleItems.contains(where: { $0.id == candidate }) {
            selectedID = candidate
        } else {
            selectedID = visibleItems.first?.id
        }
        if persist { persistSelectionIfNeeded() }

        let tokens = ClipSearch.tokens(of: query)
        if visibleItems.isEmpty {
            railScroll.isHidden = true
            emptyState.isHidden = false
            configureEmptyState()
            railView.setItems([], selectedID: nil, tokens: tokens, boards: boards, app: app, shelf: self)
        } else {
            emptyState.isHidden = true
            railScroll.isHidden = false
            railView.setItems(visibleItems, selectedID: selectedID, tokens: tokens, boards: boards, app: app, shelf: self)
            if resetScroll {
                scrollToStart()
                layoutSubtreeIfNeeded()
                railView.updateVisibleCards()
            }
            scrollSelectedIntoView(animated: false)
        }
        refreshTabs()
        refreshHints()
        refreshConflictBar()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func filterItems(_ all: [ClipItem]) -> [ClipItem] {
        let items = kindFilter.map { kind in all.filter { $0.kind == kind } } ?? all
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return items }
        var pinnedNames: [String: [String]] = [:]
        for board in boards where board.isCustom {
            for id in board.itemIds {
                pinnedNames[id, default: []].append(board.name)
            }
        }
        return ClipSearch.filter(items, query: query, pinnedBoardNames: pinnedNames)
    }

    private func configureEmptyState() {
        let board = currentBoard
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let kind = kindFilter {
            let name = kind.displayName
            emptyState.configure(
                title: trimmed.isEmpty ? L("没有\(name)内容", "No \(name.lowercased()) items") : L("未找到", "No results"),
                message: trimmed.isEmpty
                    ? L("「\(board.name)」里没有这种类型的内容。", "There is nothing of this type in \(board.name).")
                    : L("没有与“\(trimmed)”匹配的\(name)内容。", "No \(name.lowercased()) items match “\(trimmed)”."),
                buttonTitle: L("清除筛选", "Clear filter"),
                action: .clearSearch
            )
        } else if !trimmed.isEmpty {
            emptyState.configure(
                title: L("未找到", "No results"),
                message: L("没有与“\(trimmed)”匹配的剪贴内容。换个更短的关键词，或清除搜索。", "No matches for “\(trimmed)”. Try a shorter search or clear it."),
                buttonTitle: L("清除搜索", "Clear search"),
                action: .clearSearch
            )
        } else if board.isSystem {
            emptyState.configure(
                title: L("历史记录为空", "No history yet"),
                message: L("在任意应用里复制内容后会出现在这里。", "Copy something in any app to see it here."),
                buttonTitle: L("打开偏好设置", "Open Settings"),
                action: .openPreferences
            )
        } else {
            emptyState.configure(
                title: L("记事板是空的", "Empty pinboard"),
                message: L("回到「\(Board.systemName)」，右键任意卡片并选择「钉起来」→「\(board.name)」，就能把它固定到这里。", "In \(Board.systemName), right-click a card and choose Pin to → \(board.name)."),
                buttonTitle: L("返回\(Board.systemName)", "Back to \(Board.systemName)"),
                action: .backToHistory
            )
        }
    }

    func refreshTabs() {
        needsLayout = true
        layoutSubtreeIfNeeded()
        for tab in tabViews {
            tab.isSelectedTab = tab.board.id == currentBoard.id
        }
        // Rebuild tabs only when board list changed.
        let built = tabViews.map(\.board)
        if built != boards || tabViews.count != boards.count {
            layoutTabs(availableWidth: max(120, bounds.width - 24 - 252 - 20 - 24))
        }
        for tab in tabViews {
            tab.isSelectedTab = tab.board.id == currentBoard.id
        }
    }

    func refreshHints() {
        guard let app else { return }
        let prefs = app.preferences
        var segments: [HintSegment] = []
        var flags: [HintSegment] = []
        if currentBoard.isCustom && !isFiltering && visibleItems.count > 1 {
            flags.append(HintSegment(keys: [], text: L("拖动卡片调整顺序", "Drag to reorder"), color: NSColor(hex: "#2F6FDC"), isDragIcon: true))
        }
        if !prefs.directPaste {
            flags.append(HintSegment(keys: ["⌘V"], text: L("直接粘贴已关闭 · 回车复制，再按 ⌘V 粘贴", "Return to copy · ⌘V to paste"), color: Palette.warnOrange))
        }
        permissionButton.isHidden = !prefs.directPaste || app.services.automation.accessibilityStatus == .granted
        needsLayout = true
        if prefs.alwaysPlainText {
            flags.append(HintSegment(keys: [], text: L("始终以纯文本粘贴", "Always paste as plain text"), color: Palette.warnOrange))
        }
        segments.append(contentsOf: flags)
        segments.append(HintSegment(keys: ["←", "→"], text: L("选择", "Select")))
        segments.append(HintSegment(keys: ["↩"], text: L("粘贴", "Paste")))
        segments.append(HintSegment(keys: [L("空格", "Space")], text: L("快速查看", "Quick Look")))
        segments.append(HintSegment(keys: [L("右键", "Right-click")], text: L("钉起来 · 删除", "Pin · Delete")))
        hintsView.segments = segments
    }

    func refreshConflictBar() {
        guard let app else { return }
        if let info = app.activeHotkeyConflict, !conflictDismissed {
            conflictBar.isHidden = false
            conflictBar.configure(message: L("旧版 Paste 正在运行并占用 \(info.combo.displayLabel)，本应用未抢占。可改用：", "Paste uses \(info.combo.displayLabel). Try:"), alternatives: info.alternatives)
        } else if let failure = app.hotkeyFailureMessage, !conflictDismissed {
            conflictBar.isHidden = false
            conflictBar.configure(message: L("呼出快捷键未生效：\(failure)", "Shortcut unavailable: \(failure)"), alternatives: [])
        } else {
            conflictBar.isHidden = true
        }
    }

    func markConflictDismissed(_ dismissed: Bool) {
        conflictDismissed = dismissed
        refreshConflictBar()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    // MARK: Selection / scrolling

    func persistSelectionIfNeeded() {
        guard let app else { return }
        if app.preferences.selectedItemID != selectedID {
            app.updatePreferences { $0.selectedItemID = self.selectedID }
        }
    }

    func selectItem(_ id: String, scroll: Bool = true, persist: Bool = true) {
        guard visibleItems.contains(where: { $0.id == id }) else { return }
        if selectedID != id {
            selectedID = id
            railView.updateSelection(id)
            if persist { persistSelectionIfNeeded() }
        }
        if scroll { scrollSelectedIntoView(animated: false) }
    }

    func moveSelection(by delta: Int, persist: Bool = true) {
        guard !visibleItems.isEmpty else { return }
        let currentIndex = visibleItems.firstIndex(where: { $0.id == selectedID }) ?? (delta > 0 ? -1 : 0)
        let newIndex = clamp(currentIndex + delta, 0, visibleItems.count - 1)
        let id = visibleItems[newIndex].id
        selectItem(id, scroll: true, persist: persist)
    }

    func selectFirst(persist: Bool = true) {
        guard let first = visibleItems.first else { return }
        selectItem(first.id, scroll: true, persist: persist)
    }

    func selectLast(persist: Bool = true) {
        guard let last = visibleItems.last else { return }
        selectItem(last.id, scroll: true, persist: persist)
    }

    func scrollSelectedIntoView(animated: Bool) {
        guard let selectedID, let index = visibleItems.firstIndex(where: { $0.id == selectedID }) else { return }
        let cardLeft = RailView.padding + CGFloat(index) * railView.slot
        let cardRight = cardLeft + CardView.cardWidth
        let clip = railScroll.contentView
        let visible = clip.bounds
        let edge: CGFloat = 34
        var targetX = visible.origin.x
        if cardLeft < visible.minX + edge {
            targetX = max(0, cardLeft - edge - 14)
        } else if cardRight > visible.maxX - edge {
            targetX = cardRight - visible.width + edge + 14
        }
        let maxX = max(0, railView.frame.width - visible.width)
        targetX = clamp(targetX, 0, maxX)
        if abs(targetX - visible.origin.x) > 0.5 {
            if animated {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.16
                    clip.animator().setBoundsOrigin(NSPoint(x: targetX, y: 0))
                } completionHandler: { [weak self] in
                    clip.scroll(to: NSPoint(x: targetX, y: 0))
                    self?.railScroll.reflectScrolledClipView(clip)
                    self?.railView.updateVisibleCards()
                }
            } else {
                clip.scroll(to: NSPoint(x: targetX, y: 0))
                railScroll.reflectScrolledClipView(clip)
                railView.updateVisibleCards()
            }
        }
    }

    func scrollToStart() {
        let clip = railScroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: 0))
        railScroll.reflectScrolledClipView(clip)
    }

    @objc private func railBoundsChanged(_ notification: Notification) {
        railView.updateVisibleCards()
    }

    func focusSearch() {
        guard let window, window.isVisible else { return }
        searchBox.focus()
    }

    // MARK: Query handling

    private func handleQueryChanged(_ text: String) {
        lastClickedID = nil
        guard text != query else { return }
        query = text
        selectedID = nil
        reloadData(preferredSelection: nil, persist: true, resetScroll: true, forceFirstSelection: true)
    }

    func clearQueryAndFocus(keepKind: Bool = false) {
        searchBox.setText("")
        query = ""
        if !keepKind { kindFilter = nil }
        selectedID = nil
        reloadData(preferredSelection: nil, persist: true, resetScroll: true, forceFirstSelection: true)
        focusSearch()
    }

    func filter(by kind: ClipKind?) {
        lastClickedID = nil
        if kind != kindFilter {
            kindFilter = kind
            selectedID = nil
            reloadData(persist: true, resetScroll: true, forceFirstSelection: true)
        }
        focusSearch()
    }

    func makeKindMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ kind: ClipKind?, _ title: String, _ symbol: String) {
            let item = NSMenuItem(title: title, action: #selector(kindChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = kind?.rawValue
            item.image = symbolImage(symbol, pointSize: 13)
            item.state = kind == kindFilter ? .on : .off
            menu.addItem(item)
        }
        add(nil, L("全部类型", "All Types"), "square.grid.2x2")
        menu.addItem(.separator())
        for kind in ClipKind.allCases { add(kind, kind.displayName, CardView.symbolName(for: kind)) }
        return menu
    }

    private func showKindMenu() {
        guard let window else { return }
        let button = searchBox.filterButton
        let corner = button.convert(NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY + 6 : -6), to: nil)
        app?.runMenu(makeKindMenu(), at: window.convertPoint(toScreen: corner), restoreFocus: true)
    }

    @objc private func kindChosen(_ sender: NSMenuItem) {
        filter(by: (sender.representedObject as? String).flatMap(ClipKind.init(rawValue:)))
    }

    /// Clear search without forcing first selection (used when hiding/showing).
    func setQueryProgrammatically(_ text: String) {
        searchBox.setText(text)
        query = text
    }

    // MARK: Board switching

    func applyBoard(_ boardID: String) {
        lastClickedID = nil
        guard boards.contains(where: { $0.id == boardID }) else { return }
        app?.updatePreferences { $0.lastBoardID = boardID }
        setQueryProgrammatically("")
        query = ""
        kindFilter = nil
        selectedID = nil
        // Don't carry the selection over: a pinned card can be very old in the history.
        reloadData(persist: true, resetScroll: true, forceFirstSelection: true)
        focusSearch()
    }

    @objc private func addBoardTapped(_ sender: Any?) {
        app?.openCreatePinboardDialog(pinItemID: nil, shelfAfterCreate: true)
    }

    // MARK: Card mouse handling

    func canDragNow() -> Bool {
        guard let app else { return false }
        let board = currentBoard
        return board.isCustom && !isFiltering
            && visibleItems.count > 1 && !app.quickLook.isOpen && !app.dialogController.isOpen
            && !app.isPrefsVisible
    }

    func cardMouseDown(_ card: CardView, event: NSEvent) {
        guard let app, let item = card.item else { return }
        if ProcessInfo.processInfo.systemUptime < suppressClicksUntil { return }
        searchBox.focus()
        // AppKit counts clicks across adjacent cards. Only a pair on the same
        // card during this invocation commits a paste. A single click only selects.
        let activate = event.clickCount == 2 && lastClickedID == item.id
        lastClickedID = activate ? nil : item.id
        selectItem(item.id, scroll: false)
        if activate {
            dragState = nil
            app.paste(item: item, plain: false)
            return
        }
        if canDragNow(), let index = visibleItems.firstIndex(where: { $0.id == item.id }) {
            let p = railView.convert(event.locationInWindow, from: nil)
            dragState = DragState(itemID: item.id,
                                  originalIndex: index,
                                  startPoint: p,
                                  grabOffsetX: p.x - card.frame.minX,
                                  active: false,
                                  targetIndex: index,
                                  card: card)
        } else {
            dragState = nil
        }
    }

    func cardMouseDragged(_ card: CardView, event: NSEvent) {
        guard var state = dragState, state.itemID == card.item?.id else { return }
        let p = railView.convert(event.locationInWindow, from: nil)
        if !state.active {
            if hypot(p.x - state.startPoint.x, p.y - state.startPoint.y) < 7 { return }
            guard canDragNow() else { dragState = nil; return }
            lastClickedID = nil
            state.active = true
            dragState = state
            card.layer?.zPosition = 20
            card.layer?.shadowOpacity = 0.34
            card.layer?.shadowRadius = 18
            NSCursor.closedHand.set()
        }
        let count = visibleItems.count
        let target = clamp(Int(round((p.x - RailView.padding - CardView.cardWidth / 2) / railView.slot)), 0, max(0, count - 1))
        state.targetIndex = target
        dragState = state
        let width = card.frame.width
        let height = card.frame.height
        let minX: CGFloat = 6
        let maxX = max(minX, railView.frame.width - width - 6)
        let x = clamp(p.x - state.grabOffsetX, minX, maxX)
        card.frame = NSRect(x: x, y: max(0, railView.cardTop - 3), width: width, height: height)
        railView.insertionX = RailView.padding + CGFloat(target) * railView.slot - RailView.gap / 2 + (target == 0 ? 0 : 0)
    }

    func cardMouseUp(_ card: CardView, event: NSEvent) {
        guard let state = dragState else {
            focusSearch()
            return
        }
        dragState = nil
        railView.insertionX = nil
        card.layer?.zPosition = 0
        card.applyShadow()
        NSCursor.arrow.set()

        guard state.active, let app else {
            railView.resetCardFrames()
            focusSearch()
            return
        }
        suppressClicksUntil = ProcessInfo.processInfo.systemUptime + 0.25
        let order = visibleItems.map(\.id)
        guard let fromIndex = order.firstIndex(of: state.itemID) else {
            railView.resetCardFrames()
            focusSearch()
            return
        }
        var newOrder = order
        newOrder.remove(at: fromIndex)
        let target = clamp(state.targetIndex, 0, newOrder.count)
        newOrder.insert(state.itemID, at: target)
        let board = currentBoard
        if newOrder != order && board.isCustom {
            do {
                _ = try app.store.reorderItems(inBoard: board.id, orderedItemIDs: newOrder)
                reloadData(preferredSelection: state.itemID, persist: true, resetScroll: false)
                app.toast.show(L("已调整「\(board.name)」中的顺序", "Reordered “\(board.name)”"))
            } catch {
                app.toast.show(error.localizedDescription)
                reloadData(preferredSelection: state.itemID, persist: false, resetScroll: false)
            }
        } else {
            railView.resetCardFrames()
            railView.updateVisibleCards()
        }
        focusSearch()
    }

    func cardRightMouseDown(_ card: CardView, event: NSEvent) {
        guard let app, let item = card.item, let window = self.window else { return }
        selectItem(item.id, scroll: false)
        let screenPoint = window.convertPoint(toScreen: event.locationInWindow)
        app.showCardContextMenu(for: item, at: screenPoint)
    }

    // MARK: Keyboard helpers used by ShelfWindowController

    func hasMarkedText() -> Bool {
        searchBox.hasMarkedText
    }

    var queryIsEmpty: Bool {
        query.isEmpty
    }
}
