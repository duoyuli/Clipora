import AppKit
import CliporaCore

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
