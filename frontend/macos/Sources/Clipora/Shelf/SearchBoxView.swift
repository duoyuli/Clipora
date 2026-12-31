import AppKit
import CliporaCore

/// A small glass capsule that widens for typing. The text field keeps the keyboard focus either way,
/// so the first key typed is already part of the search.
final class SearchBoxView: NSView, NSTextFieldDelegate {
    static let height: CGFloat = 30
    private static let maxWidth: CGFloat = 260

    let textField = NSTextField(frame: .zero)
    private let iconView = NSImageView()
    private let clearButton = NSButton(frame: .zero)
    let filterButton = NSButton(frame: .zero)
    var onQueryChange: ((String) -> Void)?
    var onClear: (() -> Void)?
    var onFilter: (() -> Void)?
    /// `preferredWidth` changed.
    var onResize: (() -> Void)?
    /// The cursor is either here or on the cards, and Space, ⌫ and the arrow keys go to that side. The
    /// text field keeps the keyboard focus even on the cards, so that typing always leads back here.
    private(set) var hasCursor = false
    var isExpanded: Bool { hasCursor || !textField.stringValue.isEmpty }
    /// To tell typing from the text field loading its own text into the editor.
    private var lastText = ""
    private var isHovering = false { didSet { needsDisplay = true } }
    /// The kind the shelf is filtered by, named on the filter button.
    var kind: ClipKind? { didSet { if kind != oldValue { stateChanged() } } }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))

        iconView.image = symbolImage("magnifyingglass", pointSize: 13, weight: .semibold)
        iconView.contentTintColor = Palette.textPrimary
        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)

        textField.isEditable = true
        textField.isSelectable = true
        textField.isBezeled = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = Fonts.system(13)
        textField.textColor = Palette.textPrimary
        textField.setAccessibilityLabel(Self.openPrompt)
        textField.lineBreakMode = .byTruncatingTail
        textField.cell?.usesSingleLineMode = true
        textField.cell?.isScrollable = true
        textField.cell?.wraps = false
        textField.delegate = self
        textField.cell?.sendsActionOnEndEditing = false
        addSubview(textField)

        clearButton.isBordered = false
        clearButton.wantsLayer = true
        clearButton.layer?.cornerRadius = 8
        clearButton.layer?.backgroundColor = NSColor(calibratedWhite: 0.48, alpha: 0.85).cgColor
        clearButton.attributedTitle = NSAttributedString(string: "×", attributes: [
            .font: Fonts.system(12, .semibold),
            .foregroundColor: NSColor.white
        ])
        clearButton.target = self
        clearButton.action = #selector(clearTapped(_:))
        clearButton.refusesFirstResponder = true
        clearButton.isHidden = true
        addSubview(clearButton)

        filterButton.isBordered = false
        filterButton.wantsLayer = true
        filterButton.layer?.cornerRadius = 11
        filterButton.imagePosition = .imageLeading
        filterButton.imageHugsTitle = true
        filterButton.target = self
        filterButton.action = #selector(filterTapped(_:))
        filterButton.refusesFirstResponder = true
        filterButton.toolTip = L("按类型筛选", "Filter by type")
        filterButton.setAccessibilityLabel(L("按类型筛选", "Filter by type"))
        addSubview(filterButton)
        for view in [iconView, textField, clearButton, filterButton] { view.autoresizingMask = [] }
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Size

    private static var closedPrompt: String { L("搜索", "Search") }
    private static var openPrompt: String { L("搜索剪贴内容", "Search clipboard") }
    private static let textStart: CGFloat = 30

    private var filterWidth: CGFloat { kind == nil ? 26 : ceil(filterButton.intrinsicContentSize.width) + 16 }

    /// Open, it takes up to 260 pt of the room there is. Closed, it is as wide as its content.
    func preferredWidth(in room: CGFloat) -> CGFloat {
        if isExpanded { return min(Self.maxWidth, room) }
        let prompt = ceil((Self.closedPrompt as NSString).size(withAttributes: [.font: Fonts.system(13)]).width)
        return min(room, Self.textStart + prompt + (kind == nil ? 16 : 14 + filterWidth))
    }

    /// The cursor moves here, which opens the box.
    func takeCursor() {
        guard !hasCursor else { return }
        hasCursor = true
        stateChanged()
    }

    /// The cursor moves to the cards. The box closes unless there is still something to search for.
    func releaseCursor() {
        guard hasCursor else { return }
        hasCursor = false
        // Text left selected would be what ⌘C copies, not the card.
        if !hasMarkedText, let editor = textField.currentEditor(), editor.selectedRange.length > 0 {
            editor.selectedRange = NSRange(location: editor.string.utf16.count, length: 0)
        }
        stateChanged()
    }

    private func stateChanged() {
        updateAppearance()
        onResize?()
    }

    override func layout() {
        super.layout()
        iconView.frame = NSRect(x: 10, y: (bounds.height - 15) / 2, width: 15, height: 15)
        filterButton.frame = NSRect(x: bounds.width - 4 - filterWidth, y: (bounds.height - 22) / 2, width: filterWidth, height: 22)
        let filterStart = filterButton.isHidden ? bounds.width - 8 : filterButton.frame.minX - 5
        clearButton.frame = NSRect(x: filterStart - 16, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let textHeight = textField.intrinsicContentSize.height
        let textEnd = clearButton.isHidden ? filterStart : clearButton.frame.minX - 4
        textField.frame = NSRect(x: Self.textStart, y: (bounds.height - textHeight) / 2, width: max(0, textEnd - Self.textStart), height: textHeight)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        for button in [clearButton, filterButton] where !button.isHidden && button.frame.contains(local) { return button }
        return isExpanded ? textField : self
    }

    /// Whether a click there goes to the text and not to one of the buttons.
    func isText(at point: NSPoint) -> Bool {
        let target = hitTest(point)
        return target === textField || target === self
    }

    override func mouseDown(with event: NSEvent) {
        takeCursor()
        focus()
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    // MARK: Glass

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        func capsule(_ inset: CGFloat) -> NSBezierPath {
            let rect = bounds.insetBy(dx: inset, dy: inset)
            return NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        }
        let boost: CGFloat = hasCursor ? 0.05 : isHovering ? 0.03 : 0
        // The body: lighter at the top, and the blurred desktop shows through.
        let body = dark ? [0.15 + boost, 0.07 + boost] : [0.80 + 3 * boost, 0.55 + 5 * boost]
        NSGradient(starting: .white.withAlphaComponent(body[0]), ending: .white.withAlphaComponent(body[1]))?.draw(in: capsule(0.5), angle: 90)
        // A thin dark edge, then light caught along the top and bottom of the glass.
        func rim(from outer: CGFloat, to inner: CGFloat, _ colors: [NSColor]) {
            NSGraphicsContext.saveGraphicsState()
            let ring = capsule(outer)
            ring.append(capsule(inner))
            ring.windingRule = .evenOdd
            ring.addClip()
            NSGradient(colors: colors)?.draw(in: bounds, angle: 90)
            NSGraphicsContext.restoreGraphicsState()
        }
        let edge = NSColor.black.withAlphaComponent(dark ? 0.45 : 0.20)
        rim(from: 0, to: 0.5, [edge, edge])
        let light = dark ? [0.40, 0.14, 0.12, 0.26].map { $0 + 2 * boost } : [1, 0.6, 0.6, 0.9]
        rim(from: 0.5, to: 1.5, light.map { NSColor.white.withAlphaComponent($0) })
    }

    func setText(_ text: String) {
        textField.stringValue = text
        lastText = text
        stateChanged()
    }

    func focus() {
        window?.makeFirstResponder(textField)
        if let editor = textField.currentEditor() {
            let length = textField.stringValue.utf16.count
            editor.selectedRange = NSRange(location: length, length: 0)
        }
        watchText()
        updateCaret()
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
        clearButton.isHidden = textField.stringValue.isEmpty
        filterButton.isHidden = !isExpanded && kind == nil
        // Setting the prompt while an input method is composing makes it lose the letters typed so far.
        // It is only visible in an empty field anyway.
        let prompt = isExpanded ? Self.openPrompt : Self.closedPrompt
        if textField.stringValue.isEmpty, textField.placeholderAttributedString?.string != prompt {
            textField.placeholderAttributedString = NSAttributedString(string: prompt, attributes: [
                .font: Fonts.system(13),
                .foregroundColor: NSColor.dynamic(light: NSColor(hex: "#5F5F68"), dark: NSColor.white.withAlphaComponent(0.74))
            ])
        }
        let kindColor = NSColor.dynamic(light: NSColor(hex: "#0B4FA8"), dark: .white)
        filterButton.image = symbolImage(kind.map(CardView.symbolName) ?? "line.3.horizontal.decrease", pointSize: kind == nil ? 13 : 11, weight: .medium)
        filterButton.contentTintColor = kind == nil ? Palette.textPrimary : kindColor
        filterButton.attributedTitle = NSAttributedString(string: kind?.displayName ?? "", attributes: [
            .font: Fonts.system(11.5, .medium), .foregroundColor: kindColor
        ])
        filterButton.layer?.backgroundColor = kind == nil ? nil : NSColor.dynamic(light: Palette.blue.withAlphaComponent(0.18), dark: Palette.blue.withAlphaComponent(0.55)).cgColor
        filterButton.setAccessibilityValue(kind?.displayName ?? L("全部类型", "All Types"))
        updateCaret()
        needsDisplay = true
        needsLayout = true
    }

    /// The text field has the focus even while the cursor is on the cards; then it shows no caret.
    private func updateCaret() {
        (textField.currentEditor() as? NSTextView)?.insertionPointColor = hasCursor ? Palette.textPrimary : .clear
    }

    /// The text field reports nothing while an input method is composing, so follow the text itself:
    /// the box opens with the first letter, and stays open if the letters are deleted again.
    private weak var watchedText: NSTextStorage?

    private func watchText() {
        guard let text = (textField.currentEditor() as? NSTextView)?.textStorage, text !== watchedText else { return }
        if let watchedText { NotificationCenter.default.removeObserver(self, name: NSTextStorage.didProcessEditingNotification, object: watchedText) }
        watchedText = text
        NotificationCenter.default.addObserver(self, selector: #selector(textEdited), name: NSTextStorage.didProcessEditingNotification, object: text)
    }

    @objc private func textEdited(_ notification: Notification) {
        // Not in the middle of the edit.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.textTyped()
        }
    }

    private func textTyped() {
        guard textField.stringValue != lastText else { return }
        lastText = textField.stringValue
        hasCursor = true
        stateChanged()
    }

    func controlTextDidChange(_ obj: Notification) {
        textTyped()
        // While an input method is composing (marked text), don't filter by the raw pinyin;
        // wait for the committed text so the shelf keeps its cards and only filters on commit.
        if hasMarkedText { return }
        onQueryChange?(textField.stringValue)
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        watchText()
        updateAppearance()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        updateAppearance()
    }

    @objc private func clearTapped(_ sender: Any?) {
        takeCursor()
        onClear?()
    }

    @objc private func filterTapped(_ sender: Any?) {
        onFilter?()
    }
}
