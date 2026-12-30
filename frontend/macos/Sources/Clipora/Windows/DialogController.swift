//
//  DialogController.swift
//  Clipora
//
//  Centered overlay dialogs: confirmation (delete board / change retention rules / migrate
//  legacy settings / clear history), pinboard create/rename (name validation + 6-color palette)
//  and about.
//

import AppKit
import CliporaCore

final class DialogPanel: SilentPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class DialogRootView: NSView {
    var dimmed = true
    var cardView: NSView?
    var onOutsideClick: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        if dimmed {
            NSColor.black.withAlphaComponent(0.22).setFill()
            bounds.fill()
        }
    }

    override func layout() {
        super.layout()
        if let cardView {
            let size = cardView.frame.size
            cardView.frame = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                                    width: size.width, height: size.height)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let cardView {
            let inCard = cardView.convert(point, from: self)
            if cardView.bounds.contains(inCard) { return }
        }
        onOutsideClick?()
    }
}

private final class DialogCardView: NSView {
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.25
        layer?.shadowRadius = 28
        layer?.shadowOffset = CGSize(width: 0, height: -10)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        layer?.backgroundColor = Palette.cardBackground.cgColor
        layer?.cornerRadius = 14
    }

    // Dialog content is placed by frame. makeLabel and PillButton opt into Auto Layout, which would
    // shrink them to their intrinsic size and ignore the assigned width and alignment.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        subview.translatesAutoresizingMaskIntoConstraints = true
    }
}

private final class RoundedFieldContainer: NSView {
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.borderColor = NSColor.dynamic(light: NSColor.black.withAlphaComponent(0.16), dark: NSColor.white.withAlphaComponent(0.2)).cgColor
        layer?.backgroundColor = NSColor.dynamic(light: NSColor.white, dark: NSColor(hex: "#1C1C20")).cgColor
    }

    let textField = NSTextField(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        textField.isEditable = true
        textField.isSelectable = true
        textField.isBezeled = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = Fonts.system(13.5)
        textField.textColor = Palette.textPrimary
        textField.lineBreakMode = .byTruncatingTail
        textField.cell?.usesSingleLineMode = true
        textField.cell?.isScrollable = true
        addSubview(textField)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        textField.frame = NSRect(x: 10, y: (bounds.height - 22) / 2, width: bounds.width - 20, height: 22)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        return textField
    }
}

private final class SwatchView: NSView {
    let hex: String
    let colorName: String
    var isChosen = false { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?

    init(frame frameRect: NSRect, hex: String, colorName: String) {
        self.hex = hex
        self.colorName = colorName
        super.init(frame: frameRect)
        toolTip = colorName
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func mouseDown(with event: NSEvent) { onClick?() }

    override func draw(_ dirtyRect: NSRect) {
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4))
        NSColor(hex: hex).setFill()
        circle.fill()
        NSColor.black.withAlphaComponent(0.12).setStroke()
        let inner = NSBezierPath(ovalIn: bounds.insetBy(dx: 4.25, dy: 4.25))
        inner.lineWidth = 0.6
        inner.stroke()
        if isChosen {
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.75, dy: 0.75))
            Palette.blue.setStroke()
            ring.lineWidth = 2.2
            ring.stroke()
        }
    }
}

final class DialogController {
    weak var app: CliporaAppController?
    let panel: DialogPanel
    private let rootView = DialogRootView(frame: .zero)
    private(set) var isOpen = false

    private enum Kind { case confirm, pinboard, about }
    private var kind: Kind = .confirm
    var isAbout: Bool { kind == .about }

    // confirm state
    private var confirmDanger = false
    private var onConfirm: (() -> Void)?
    private var onCancel: (() -> Void)?

    // pinboard state
    private var nameFieldContainer: RoundedFieldContainer?
    private var errorLabel: NSTextField?
    private var swatchViews: [SwatchView] = []
    private var selectedColorHex: String = BoardColors.defaultCustomColorHex
    private var colorNameLabel: NSTextField?
    private var submitHandler: ((String, String) -> String?)?
    private var pinboardTitle: String = ""
    private var pinboardModeIsRename = false

    private var keyMonitor: Any?

    init(app: CliporaAppController) {
        self.app = app
        panel = DialogPanel(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
                            styleMask: [.borderless],
                            backing: .buffered,
                            defer: false)
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 8)
        panel.collectionBehavior = .overlay
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        rootView.onOutsideClick = { [weak self] in self?.cancel() }
        panel.contentView = rootView
    }

    // MARK: Present entry points

    func presentConfirm(title: String,
                        message: String,
                        confirmLabel: String,
                        cancelLabel: String = L("取消", "Cancel"),
                        danger: Bool = false,
                        onConfirm: @escaping () -> Void,
                        onCancel: (() -> Void)? = nil) {
        dismissSilently()
        kind = .confirm
        confirmDanger = danger
        self.onConfirm = onConfirm
        self.onCancel = onCancel

        let width: CGFloat = 410
        let padding: CGFloat = 22
        let titleFont = Fonts.system(16, .semibold)
        let messageFont = Fonts.system(12.5, .regular)
        let messageWidth = width - padding * 2
        let messageHeight = ceil((message as NSString).boundingRect(with: NSSize(width: messageWidth, height: 400),
                                                                     options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                                     attributes: [.font: messageFont]).height)
        let cardHeight = padding + 22 + 10 + messageHeight + 18 + 30 + padding

        let card = DialogCardView(frame: NSRect(x: 0, y: 0, width: width, height: cardHeight))
        let titleLabel = makeLabel(title, font: titleFont, color: Palette.textPrimary, lines: 1)
        titleLabel.frame = NSRect(x: padding, y: padding, width: width - padding * 2, height: 22)
        card.addSubview(titleLabel)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.lineBreakMode = .byWordWrapping
        let messageLabel = makeLabel("", font: messageFont, color: Palette.textSecondary, lines: 0)
        messageLabel.attributedStringValue = NSAttributedString(string: message, attributes: [
            .font: messageFont,
            .foregroundColor: Palette.textSecondary,
            .paragraphStyle: paragraph
        ])
        messageLabel.frame = NSRect(x: padding, y: padding + 22 + 10, width: messageWidth, height: messageHeight)
        card.addSubview(messageLabel)

        let buttonY = cardHeight - padding - 30
        let confirmWidth = max(72, ceil((confirmLabel as NSString).size(withAttributes: [.font: Fonts.system(13, .medium)]).width) + 28)
        let cancelWidth = max(64, ceil((cancelLabel as NSString).size(withAttributes: [.font: Fonts.system(13, .medium)]).width) + 28)
        let confirmButton = PillButton(title: confirmLabel, style: danger ? .danger : .primary, target: self, action: #selector(confirmTapped(_:)))
        confirmButton.frame = NSRect(x: width - padding - confirmWidth, y: buttonY, width: confirmWidth, height: 30)
        card.addSubview(confirmButton)
        let cancelButton = PillButton(title: cancelLabel, style: .secondary, target: self, action: #selector(cancelTapped(_:)))
        cancelButton.frame = NSRect(x: width - padding - confirmWidth - 10 - cancelWidth, y: buttonY, width: cancelWidth, height: 30)
        card.addSubview(cancelButton)

        present(card: card, dimmed: true)
    }

    func presentPinboard(isRename: Bool,
                         title: String,
                         subtitle: String,
                         initialName: String,
                         initialColorHex: String,
                         confirmLabel: String,
                         submitHandler: @escaping (String, String) -> String?) {
        dismissSilently()
        kind = .pinboard
        pinboardModeIsRename = isRename
        self.submitHandler = submitHandler
        self.selectedColorHex = BoardColors.normalizedHex(initialColorHex) ?? BoardColors.defaultCustomColorHex
        self.pinboardTitle = title

        let width: CGFloat = 392
        let padding: CGFloat = 20
        let subWidth = width - padding * 2
        let subFont = Fonts.system(12, .regular)
        let subHeight = ceil((subtitle as NSString).boundingRect(with: NSSize(width: subWidth, height: 100),
                                                                  options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                                  attributes: [.font: subFont]).height)
        let cardHeight: CGFloat = padding + 22 + 6 + subHeight + 14 + 34 + 14 + 30 + 6 + 18 + 14 + 30 + padding

        let card = DialogCardView(frame: NSRect(x: 0, y: 0, width: width, height: cardHeight))
        var y = padding

        let titleLabel = makeLabel(title, font: Fonts.system(16, .semibold), color: Palette.textPrimary, lines: 1)
        titleLabel.frame = NSRect(x: padding, y: y, width: subWidth, height: 22)
        card.addSubview(titleLabel)
        y += 22 + 6

        let subParagraph = NSMutableParagraphStyle()
        subParagraph.lineBreakMode = .byWordWrapping
        subParagraph.lineSpacing = 2
        let subLabel = makeLabel("", font: subFont, color: Palette.textSecondary, lines: 0)
        subLabel.attributedStringValue = NSAttributedString(string: subtitle, attributes: [
            .font: subFont,
            .foregroundColor: Palette.textSecondary,
            .paragraphStyle: subParagraph
        ])
        subLabel.frame = NSRect(x: padding, y: y, width: subWidth, height: subHeight)
        card.addSubview(subLabel)
        y += subHeight + 14

        let field = RoundedFieldContainer(frame: NSRect(x: padding, y: y, width: subWidth, height: 34))
        field.textField.stringValue = initialName
        field.textField.placeholderString = L("例如：灵感收集", "e.g. Ideas")
        card.addSubview(field)
        nameFieldContainer = field
        y += 34 + 14

        let swatchLabel = makeLabel(L("颜色", "Color"), font: Fonts.system(12, .medium), color: Palette.textSecondary)
        swatchLabel.frame = NSRect(x: padding, y: y + 7, width: 32, height: 16)
        card.addSubview(swatchLabel)
        var sx = padding + 36
        swatchViews = []
        for info in BoardColors.palette {
            let swatch = SwatchView(frame: NSRect(x: sx, y: y, width: 30, height: 30), hex: info.hex, colorName: info.name)
            swatch.isChosen = (info.hex == selectedColorHex)
            swatch.onClick = { [weak self, weak swatch] in
                guard let self, let swatch else { return }
                self.selectedColorHex = swatch.hex
                for view in self.swatchViews { view.isChosen = (view === swatch) }
                self.colorNameLabel?.stringValue = swatch.colorName
            }
            card.addSubview(swatch)
            swatchViews.append(swatch)
            sx += 36
        }
        let nameLabel = makeLabel(BoardColors.name(for: selectedColorHex) ?? "", font: Fonts.system(11.5), color: Palette.textTertiary, lines: 1, alignment: .right)
        nameLabel.frame = NSRect(x: width - padding - 90, y: y + 7, width: 90, height: 16)
        card.addSubview(nameLabel)
        colorNameLabel = nameLabel
        y += 30 + 6

        let error = makeLabel("", font: Fonts.system(12, .medium), color: Palette.dangerRed, lines: 2)
        error.frame = NSRect(x: padding, y: y, width: subWidth, height: 18)
        card.addSubview(error)
        errorLabel = error
        y += 18 + 14

        let confirmWidth = max(72, ceil((confirmLabel as NSString).size(withAttributes: [.font: Fonts.system(13, .medium)]).width) + 28)
        let cancelWidth: CGFloat = 64
        let confirmButton = PillButton(title: confirmLabel, style: .primary, target: self, action: #selector(pinboardSubmitTapped(_:)))
        confirmButton.frame = NSRect(x: width - padding - confirmWidth, y: y, width: confirmWidth, height: 30)
        card.addSubview(confirmButton)
        let cancelButton = PillButton(title: L("取消", "Cancel"), style: .secondary, target: self, action: #selector(cancelTapped(_:)))
        cancelButton.frame = NSRect(x: width - padding - confirmWidth - 10 - cancelWidth, y: y, width: cancelWidth, height: 30)
        card.addSubview(cancelButton)

        present(card: card, dimmed: true)
        panel.makeFirstResponder(field.textField)
        if let editor = field.textField.currentEditor() {
            editor.selectedRange = NSRange(location: initialName.utf16.count, length: 0)
            if isRename {
                editor.selectedRange = NSRange(location: 0, length: initialName.utf16.count)
            }
        }
    }

    func presentAbout() {
        dismissSilently()
        kind = .about
        let width: CGFloat = 280
        let card = DialogCardView(frame: NSRect(x: 0, y: 0, width: width, height: 252))
        let iconView = NSImageView(frame: NSRect(x: (width - 72) / 2, y: 28, width: 72, height: 72))
        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        card.addSubview(iconView)
        let lines: [(String, NSFont, NSColor, CGFloat, CGFloat)] = [
            ("Clipora", Fonts.system(20, .bold), Palette.textPrimary, 112, 26),
            (L("版本 \(AppIdentity.version)", "Version \(AppIdentity.version)"), Fonts.system(11.5), Palette.textSecondary, 140, 16),
            (L("剪贴板历史，只保存在这台 Mac 上。", "Clipboard history that stays on this Mac."), Fonts.system(12.5), Palette.textSecondary, 166, 18)
        ]
        for (text, font, color, y, height) in lines {
            let label = makeLabel(text, font: font, color: color, lines: 1, alignment: .center)
            label.frame = NSRect(x: 12, y: y, width: width - 24, height: height)
            card.addSubview(label)
        }
        let closeButton = PillButton(title: L("关闭", "Close"), style: .secondary, target: self, action: #selector(cancelTapped(_:)))
        closeButton.frame = NSRect(x: (width - 88) / 2, y: 200, width: 88, height: 30)
        card.addSubview(closeButton)
        present(card: card, dimmed: true)
    }

    private func present(card: NSView, dimmed: Bool) {
        guard let app else { return }
        let screen = ScreenFinder.currentScreen(services: app.services)
        let frame = screen?.frame ?? NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        panel.setFrame(frame, display: true)
        rootView.frame = NSRect(origin: .zero, size: frame.size)
        rootView.dimmed = dimmed
        rootView.subviews.forEach { $0.removeFromSuperview() }
        rootView.cardView = card
        rootView.addSubview(card)
        rootView.needsLayout = true
        rootView.layoutSubtreeIfNeeded()
        rootView.needsDisplay = true
        isOpen = true
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        installKeyMonitor()
    }

    func focusWindow() {
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Dismiss / focus restore

    func dismissSilently() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        let wasOpen = isOpen
        isOpen = false
        panel.orderOut(nil)
        rootView.cardView?.removeFromSuperview()
        rootView.cardView = nil
        if wasOpen {
            restoreFocus()
        }
    }

    private func cancel() {
        guard isOpen else { return }
        switch kind {
        case .confirm:
            let handler = onCancel
            dismissSilently()
            handler?()
        case .pinboard, .about:
            dismissSilently()
        }
    }

    private func restoreFocus() {
        guard let app else { return }
        DispatchQueue.main.async { [weak app] in
            guard let app else { return }
            if app.isPrefsVisible {
                app.preferencesController.focusWindow()
            } else if app.shelfController.isShown {
                NSApp.activate(ignoringOtherApps: true)
                app.shelfController.panel.makeKeyAndOrderFront(nil)
                app.shelfController.shelfView.focusSearch()
            }
        }
    }

    private func installKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            return self.handleKey(event)
        }
    }

    private func hasMarkedText() -> Bool {
        if let editor = panel.firstResponder as? NSTextView { return editor.hasMarkedText() }
        if let field = nameFieldContainer?.textField, let editor = panel.fieldEditor(false, for: field) as? NSTextView {
            return editor.hasMarkedText()
        }
        return false
    }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        guard isOpen else { return event }
        if hasMarkedText() { return event }
        let flags = modifierSet(from: event.modifierFlags)
        let code = event.keyCode
        if code == 53, flags.isEmpty {
            cancel()
            return nil
        }
        if code == 36 || code == 76 {
            switch kind {
            case .pinboard:
                if flags.isEmpty {
                    submitPinboard()
                    return nil
                }
            case .about:
                if flags.isEmpty {
                    dismissSilently()
                    return nil
                }
            case .confirm:
                if flags.isEmpty && !confirmDanger {
                    confirm()
                    return nil
                }
            }
        }
        return event
    }

    // MARK: Actions

    @objc private func confirmTapped(_ sender: Any?) { confirm() }
    @objc private func cancelTapped(_ sender: Any?) { cancel() }

    @objc private func pinboardSubmitTapped(_ sender: Any?) { submitPinboard() }

    private func confirm() {
        guard isOpen, kind == .confirm else { return }
        let handler = onConfirm
        dismissSilently()
        handler?()
    }

    private func submitPinboard() {
        guard isOpen, kind == .pinboard, let handler = submitHandler else { return }
        let raw = nameFieldContainer?.textField.stringValue ?? ""
        if let error = handler(raw, selectedColorHex) {
            errorLabel?.stringValue = error
            if let field = nameFieldContainer?.textField {
                panel.makeFirstResponder(field)
                field.currentEditor()?.selectedRange = NSRange(location: 0, length: field.stringValue.utf16.count)
            }
        } else {
            dismissSilently()
        }
    }

    /// Called by AppController after a successful create/rename to close the dialog and restore focus.
    func dismissAfterSuccess() {
        dismissSilently()
    }

    func setError(_ message: String) {
        errorLabel?.stringValue = message
    }

    var isPinboardRename: Bool { pinboardModeIsRename }
}
