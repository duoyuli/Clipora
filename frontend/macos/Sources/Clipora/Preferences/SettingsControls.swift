//
//  SettingsControls.swift
//  Clipora
//
//  Building blocks of the settings window: switch, segmented picker, key caps,
//  page header, cards, rows and the usage bar. Full blue is left to the one button that matters most,
//  and corners are concentric: 10 for cards, 7 for controls, 4 for what sits inside them.
//

import AppKit
import CliporaCore

/// One option of a `SegmentedPicker`. A radio button underneath, so keyboard focus and VoiceOver work.
private final class SegmentButton: NSButton {
    override var intrinsicContentSize: NSSize {
        NSSize(width: max(34, ceil(label(.labelColor).size().width) + 16), height: 22)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func label(_ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: title, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: color])
    }

    override func draw(_ dirtyRect: NSRect) {
        let selected = state == .on
        if selected {
            Palette.trackPill.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        }
        let text = label(selected ? Palette.settingsText : Palette.textSecondary)
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

/// A row of mutually exclusive options, all visible at once.
final class SegmentedPicker: NSControl {
    private let buttons: [SegmentButton]
    private(set) var indexOfSelectedItem = 0

    var itemTitles: [String] { buttons.map(\.title) }

    /// Makes stacked pickers with equally many options line up column by column, each column as wide as it needs.
    static func alignColumns(_ pickers: [SegmentedPicker]) {
        guard let count = pickers.map(\.buttons.count).min() else { return }
        let widths = (0..<count).map { column in pickers.map { $0.buttons[column].intrinsicContentSize.width }.max() ?? 0 }
        for picker in pickers {
            picker.columnWidths = widths
            picker.invalidateIntrinsicContentSize()
            picker.needsLayout = true
        }
    }

    private var columnWidths: [CGFloat] = []
    private func width(of button: SegmentButton) -> CGFloat {
        columnWidths.indices.contains(button.tag) ? columnWidths[button.tag] : button.intrinsicContentSize.width
    }

    init(titles: [String], label: String, target: AnyObject?, action: Selector?) {
        buttons = titles.map { title in
            let button = SegmentButton(frame: .zero)
            button.setButtonType(.radio)
            button.title = title
            return button
        }
        super.init(frame: .zero)
        self.target = target
        self.action = action
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel(label)
        for (index, button) in buttons.enumerated() {
            button.tag = index
            button.target = self
            button.action = #selector(segmentClicked(_:))
            addSubview(button)
        }
        selectItem(at: 0)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    func selectItem(at index: Int) {
        indexOfSelectedItem = index
        for button in buttons {
            button.state = button.tag == index ? .on : .off
            button.needsDisplay = true
        }
    }

    @objc private func segmentClicked(_ sender: NSButton) {
        selectItem(at: sender.tag)
        sendAction(action, to: target)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: buttons.reduce(6) { $0 + width(of: $1) }, height: 28)
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 3
        for button in buttons {
            let width = width(of: button)
            button.frame = NSRect(x: x, y: 3, width: width, height: 22)
            x += width
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.track.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
    }
}

/// An on/off switch in a muted blue. A check box underneath, so clicks, keyboard focus and
/// VoiceOver work as usual.
final class ToggleSwitch: NSButton {
    private let track = CALayer()
    private let knob = CALayer()

    init(label: String, target: AnyObject?, action: Selector?) {
        super.init(frame: NSRect(x: 0, y: 0, width: 38, height: 22))
        setButtonType(.toggle)
        title = ""
        isBordered = false
        self.target = target
        self.action = action
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityLabel(label)
        setAccessibilitySubrole(.switch)
        setContentHuggingPriority(.required, for: .horizontal)
        track.cornerRadius = 11
        knob.cornerRadius = 9
        for part in [track, knob] { layer?.addSublayer(part) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: 38, height: 22) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11).fill() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var state: NSControl.StateValue { didSet { needsDisplay = true } }
    override var isEnabled: Bool { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let on = state == .on
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.18)
        // Only a change while it is on screen slides; opening a page does not.
        CATransaction.setDisableActions(window?.isVisible != true || knob.frame.isEmpty || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        track.frame = bounds
        track.backgroundColor = (on ? Palette.switchOn : Palette.switchOff).cgColor
        knob.frame = NSRect(x: on ? 18 : 2, y: 2, width: 18, height: 18)
        knob.backgroundColor = Palette.switchKnob.cgColor
        layer?.opacity = isEnabled ? 1 : 0.4
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// Shows a shortcut as key caps, or a short prompt while a new one is recorded.
final class KeycapButton: NSButton {
    private var keys: [String] = []
    private let capFont = Fonts.system(12.5, .medium)

    init(label: String, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        isBordered = false
        self.target = target
        self.action = action
        setAccessibilityLabel(label)
        setContentHuggingPriority(.required, for: .horizontal)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(keys: [String]) {
        self.keys = keys
        update(keys.joined())
    }

    func show(prompt: String) {
        keys = []
        update(prompt)
    }

    private func update(_ text: String) {
        title = text
        setAccessibilityValue(text)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    private func label(_ text: String, _ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: capFont, .foregroundColor: color])
    }

    private func capWidth(_ key: String) -> CGFloat { max(27, ceil(label(key, .labelColor).size().width) + 14) }

    override var intrinsicContentSize: NSSize {
        let width = keys.isEmpty ? ceil(label(title, .labelColor).size().width) + 24 : keys.reduce(3) { $0 + capWidth($1) + 3 }
        return NSSize(width: width, height: 30)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Palette.track.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        func center(_ text: NSAttributedString, in rect: NSRect) {
            let size = text.size()
            text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
        }
        guard !keys.isEmpty else { return center(label(title, Palette.textSecondary), in: bounds) }
        var x: CGFloat = 3
        for key in keys {
            let cap = NSRect(x: x, y: 3, width: capWidth(key), height: bounds.height - 6)
            Palette.trackPill.setFill()
            NSBezierPath(roundedRect: cap, xRadius: 4, yRadius: 4).fill()
            center(label(key, Palette.settingsText), in: cap)
            x = cap.maxX + 3
        }
    }
}

/// One line of state: a small coloured dot, then neutral text.
final class StatusLine: NSStackView {
    private final class Dot: NSView {
        var color: NSColor? { didSet { needsDisplay = true } }
        override var isFlipped: Bool { true }
        override var intrinsicContentSize: NSSize { NSSize(width: 7, height: 15) }
        override func draw(_ dirtyRect: NSRect) {
            color?.setFill()
            NSBezierPath(ovalIn: NSRect(x: 0, y: 4.5, width: 7, height: 7)).fill()
        }
    }

    private let dot = Dot()
    let label: NSTextField

    init(_ text: String = "", size: CGFloat = 12) {
        label = makeLabel(text, font: .monospacedDigitSystemFont(ofSize: size, weight: .regular), color: Palette.textSecondary, lines: 0)
        super.init(frame: .zero)
        for view in [dot, label] { addArrangedSubview(view) }
        alignment = .top
        spacing = 7
        detachesHiddenViews = true
        dot.isHidden = true
        dot.setContentHuggingPriority(.required, for: .horizontal)
        dot.setContentCompressionResistancePriority(.required, for: .horizontal)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ text: String, color: NSColor = Palette.textSecondary, dot dotColor: NSColor? = nil) {
        label.stringValue = text
        label.textColor = color
        dot.color = dotColor
        dot.isHidden = dotColor == nil
    }
}

/// The top of a page, on the window itself: what this is about, how it is doing, and what to do about it.
final class SettingsHeader: NSView {
    private let status = StatusLine(size: 12.5)

    init(icon: NSImage? = nil, title: String, detail: String = "", controls: [NSView] = []) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let name = makeLabel(font: Fonts.system(21, .semibold), color: Palette.settingsText)
        name.attributedStringValue = NSAttributedString(string: title, attributes: [
            .font: Fonts.system(21, .semibold), .foregroundColor: Palette.settingsText, .kern: -0.35
        ])
        name.setContentHuggingPriority(.required, for: .horizontal)
        let note = makeLabel(detail, font: .monospacedDigitSystemFont(ofSize: 12.5, weight: .regular), color: Palette.textSecondary)
        let heading = NSStackView(views: [name, note])
        heading.alignment = .firstBaseline
        heading.spacing = 8
        let text = NSStackView(views: [heading, status])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 4
        let buttons = NSStackView(views: controls)
        buttons.spacing = 8
        buttons.detachesHiddenViews = true
        buttons.setHuggingPriority(.required, for: .horizontal)
        for view in [text, buttons] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        var leading = leadingAnchor.constraint(equalTo: text.leadingAnchor, constant: -14)
        if let icon {
            let view = NSImageView(image: icon)
            view.imageScaling = .scaleProportionallyUpOrDown
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            // The artwork has a transparent margin; this lines its edge up with the text below.
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9), view.centerYAnchor.constraint(equalTo: centerYAnchor),
                view.widthAnchor.constraint(equalToConstant: 52), view.heightAnchor.constraint(equalToConstant: 52)
            ])
            leading = view.trailingAnchor.constraint(equalTo: text.leadingAnchor, constant: -14)
        }
        NSLayoutConstraint.activate([
            leading,
            heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
            text.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: buttons.leadingAnchor, constant: -14),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func setStatus(_ text: String, dot: NSColor) { status.set(text, dot: dot) }
}

/// Title and optional note on the left, a control on the right.
final class SettingsRow: NSView {
    private let note: StatusLine
    var noteLabel: NSTextField { note.label }

    init(title: String, note: String = "", icon: NSImage? = nil, control: NSView?) {
        self.note = StatusLine(note)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        self.note.isHidden = note.isEmpty

        let titleLabel = makeLabel(title, font: Fonts.system(13, .medium), color: Palette.settingsText)
        let labels = NSStackView(views: [titleLabel, self.note])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        labels.translatesAutoresizingMaskIntoConstraints = false
        addSubview(labels)

        var leading = leadingAnchor
        if let icon {
            let view = NSImageView(image: icon)
            view.imageScaling = .scaleProportionallyUpOrDown
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
                view.centerYAnchor.constraint(equalTo: centerYAnchor),
                view.widthAnchor.constraint(equalToConstant: 24),
                view.heightAnchor.constraint(equalToConstant: 24)
            ])
            leading = view.trailingAnchor
        }
        var trailing = trailingAnchor
        if let control {
            control.translatesAutoresizingMaskIntoConstraints = false
            // Keep composite controls at their natural width so they stay right-aligned.
            (control as? NSStackView)?.setHuggingPriority(.required, for: .horizontal)
            addSubview(control)
            NSLayoutConstraint.activate([
                control.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
                control.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
            trailing = control.leadingAnchor
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: icon == nil ? 44 : 40),
            labels.leadingAnchor.constraint(equalTo: leading, constant: icon == nil ? 14 : 10),
            labels.trailingAnchor.constraint(equalTo: trailing, constant: -14),
            labels.centerYAnchor.constraint(equalTo: centerYAnchor),
            labels.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 9)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A dot in front marks something that needs attention; the text itself stays neutral.
    func setNote(_ text: String, color: NSColor = Palette.textSecondary, dot: NSColor? = nil) {
        note.set(text, color: color, dot: dot)
        note.isHidden = text.isEmpty
    }
}

/// Rounded group of rows, kept apart by space alone. Hidden rows collapse.
final class SettingsCard: NSView {
    private let box = ThemedBox()
    private let stack = NSStackView()

    init(_ rows: [NSView]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        box.wantsLayer = true
        box.layer?.cornerRadius = 10
        box.layer?.borderWidth = 0.5
        box.fill = Palette.cardBoxBackground
        box.stroke = Palette.cardBoxBorder
        box.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)
        addSubview(stack)
        for view in [box, stack] {
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: topAnchor), view.bottomAnchor.constraint(equalTo: bottomAnchor),
                view.leadingAnchor.constraint(equalTo: leadingAnchor), view.trailingAnchor.constraint(equalTo: trailingAnchor)
            ])
        }
        for row in rows {
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Storage at a glance: a large figure against the limit, a bar, and one line of detail.
final class UsageSummary: NSView {
    private let amount = makeLabel(font: .monospacedDigitSystemFont(ofSize: 28, weight: .semibold), color: Palette.settingsText)
    private let limit = makeLabel(font: .monospacedDigitSystemFont(ofSize: 13, weight: .regular), color: Palette.textSecondary)
    private let detail = StatusLine()
    private let bar = UsageBar()

    init(title: String, control: NSView) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let caption = makeLabel(title, font: Fonts.system(12.5), color: Palette.textSecondary)
        for view in [caption, amount, limit, bar, detail, control] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            caption.topAnchor.constraint(equalTo: topAnchor),
            caption.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            amount.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 2),
            amount.leadingAnchor.constraint(equalTo: caption.leadingAnchor),
            limit.leadingAnchor.constraint(equalTo: amount.trailingAnchor, constant: 7),
            limit.firstBaselineAnchor.constraint(equalTo: amount.firstBaselineAnchor),
            limit.trailingAnchor.constraint(lessThanOrEqualTo: control.leadingAnchor, constant: -14),
            control.topAnchor.constraint(equalTo: topAnchor, constant: 11),
            control.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            bar.topAnchor.constraint(equalTo: amount.bottomAnchor, constant: 8),
            bar.leadingAnchor.constraint(equalTo: caption.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: control.trailingAnchor),
            detail.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8),
            detail.leadingAnchor.constraint(equalTo: caption.leadingAnchor),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: control.trailingAnchor),
            detail.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(used: String, limit: String, fraction: Double, detail: String, over: Bool) {
        amount.attributedStringValue = NSAttributedString(string: used, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 28, weight: .semibold), .foregroundColor: Palette.settingsText, .kern: -0.6
        ])
        self.limit.stringValue = "/ \(limit)"
        self.detail.set(detail, dot: over ? Palette.attention : Palette.good)
        bar.fraction = fraction
    }
}

final class UsageBar: NSView {
    var fraction: Double = 0 { didSet { needsDisplay = true } }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 6) }

    override func draw(_ dirtyRect: NSRect) {
        Palette.separator.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
        guard fraction > 0 else { return }
        (fraction > 1 ? Palette.attention : Palette.settingsText).setFill()
        let width = max(6, bounds.width * min(1, fraction))
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: width, height: bounds.height), xRadius: 3, yRadius: 3).fill()
    }
}

enum SettingsPage {
    static func footnote(_ text: String) -> NSView {
        let label = makeLabel(text, font: Fonts.system(12), color: Palette.textSecondary, lines: 0)
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: row.topAnchor), label.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14)
        ])
        return row
    }
}
