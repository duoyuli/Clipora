//
//  SettingsControls.swift
//  Clipora
//
//  Building blocks of the settings window: segmented picker, cards, rows and the usage bar.
//

import AppKit
import CliporaCore

/// One option of a `SegmentedPicker`. A radio button underneath, so keyboard focus and VoiceOver work.
private final class SegmentButton: NSButton {
    override var intrinsicContentSize: NSSize {
        NSSize(width: max(34, ceil(label(.labelColor).size().width) + 22), height: 24)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func label(_ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: title, attributes: [.font: Fonts.system(12.5, .medium), .foregroundColor: color])
    }

    override func draw(_ dirtyRect: NSRect) {
        let selected = state == .on
        if selected {
            let pill = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            NSColor.dynamic(light: .white, dark: NSColor(hex: "#4B4B53")).setFill()
            pill.fill()
            NSColor.dynamic(light: NSColor.black.withAlphaComponent(0.14), dark: NSColor.white.withAlphaComponent(0.16)).setStroke()
            pill.stroke()
        }
        let text = label(selected ? Palette.textPrimary : Palette.textSecondary)
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

/// A row of mutually exclusive options, all visible at once.
final class SegmentedPicker: NSControl {
    private let buttons: [SegmentButton]
    private(set) var indexOfSelectedItem = 0

    var itemTitles: [String] { buttons.map(\.title) }

    /// Gives every segment of these pickers the same width, so stacked rows line up column by column.
    static func alignColumns(_ pickers: [SegmentedPicker]) {
        let width = pickers.flatMap(\.buttons).map(\.intrinsicContentSize.width).max()
        for picker in pickers {
            picker.columnWidth = width
            picker.invalidateIntrinsicContentSize()
            picker.needsLayout = true
        }
    }

    private var columnWidth: CGFloat?
    private func width(of button: SegmentButton) -> CGFloat { columnWidth ?? button.intrinsicContentSize.width }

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
        NSSize(width: buttons.reduce(6) { $0 + width(of: $1) }, height: 30)
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 3
        for button in buttons {
            let width = width(of: button)
            button.frame = NSRect(x: x, y: 3, width: width, height: 24)
            x += width
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let track = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8.5, yRadius: 8.5)
        NSColor.dynamic(light: NSColor.black.withAlphaComponent(0.05), dark: NSColor.black.withAlphaComponent(0.22)).setFill()
        track.fill()
        NSColor.dynamic(light: NSColor.black.withAlphaComponent(0.08), dark: NSColor.white.withAlphaComponent(0.12)).setStroke()
        track.stroke()
    }
}

/// Title and optional one-line note on the left, a control on the right.
final class SettingsRow: NSView {
    fileprivate let separator = ThemedBox()
    let noteLabel: NSTextField

    init(title: String, note: String = "", icon: NSImage? = nil, control: NSView?) {
        noteLabel = makeLabel(note, font: Fonts.system(11.5), color: Palette.textSecondary, lines: 0)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        noteLabel.isHidden = note.isEmpty

        let titleLabel = makeLabel(title, font: Fonts.system(13, .medium), color: Palette.textPrimary)
        let labels = NSStackView(views: [titleLabel, noteLabel])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        labels.translatesAutoresizingMaskIntoConstraints = false
        addSubview(labels)

        separator.wantsLayer = true
        separator.fill = Palette.separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)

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
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            labels.leadingAnchor.constraint(equalTo: leading, constant: icon == nil ? 14 : 10),
            labels.trailingAnchor.constraint(equalTo: trailing, constant: -14),
            labels.centerYAnchor.constraint(equalTo: centerYAnchor),
            labels.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.topAnchor.constraint(equalTo: topAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func setNote(_ text: String, color: NSColor = Palette.textSecondary) {
        noteLabel.stringValue = text
        noteLabel.textColor = color
        noteLabel.isHidden = text.isEmpty
    }
}

/// Rounded group of rows. Hidden rows collapse together with their separators.
final class SettingsCard: NSView {
    private let box = ThemedBox()
    private let stack = NSStackView()

    init(_ rows: [NSView]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        box.wantsLayer = true
        box.layer?.cornerRadius = 10
        box.layer?.borderWidth = 1
        box.fill = Palette.cardBoxBackground
        box.stroke = Palette.cardBoxBorder
        box.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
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
        for (index, row) in rows.enumerated() {
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            (row as? SettingsRow)?.separator.isHidden = index == 0
        }
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Storage at a glance: a large figure against the limit, a bar, and one line of detail.
final class UsageSummary: NSView {
    private let amount = makeLabel("", font: .monospacedDigitSystemFont(ofSize: 24, weight: .semibold), color: Palette.textPrimary)
    private let limit = makeLabel("", font: Fonts.system(13), color: Palette.textSecondary)
    private let detail = makeLabel("", font: Fonts.system(11.5), color: Palette.textSecondary, lines: 0)
    private let bar = UsageBar()

    init(title: String, control: NSView) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let caption = makeLabel(title, font: Fonts.system(13, .medium), color: Palette.textPrimary)
        for view in [caption, amount, limit, bar, detail, control] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            caption.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            caption.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            amount.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 4),
            amount.leadingAnchor.constraint(equalTo: caption.leadingAnchor),
            limit.leadingAnchor.constraint(equalTo: amount.trailingAnchor, constant: 6),
            limit.firstBaselineAnchor.constraint(equalTo: amount.firstBaselineAnchor),
            limit.trailingAnchor.constraint(lessThanOrEqualTo: control.leadingAnchor, constant: -14),
            control.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            control.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            bar.topAnchor.constraint(equalTo: amount.bottomAnchor, constant: 10),
            bar.leadingAnchor.constraint(equalTo: caption.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: control.trailingAnchor),
            detail.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8),
            detail.leadingAnchor.constraint(equalTo: caption.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: control.trailingAnchor),
            detail.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(used: String, limit: String, fraction: Double, detail: String, over: Bool) {
        amount.stringValue = used
        self.limit.stringValue = "/ \(limit)"
        self.detail.stringValue = detail
        amount.textColor = over ? Palette.dangerRed : Palette.textPrimary
        self.detail.textColor = over ? Palette.dangerRed : Palette.textSecondary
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
        (fraction > 1 ? Palette.dangerRed : Palette.accent).setFill()
        let width = max(6, bounds.width * min(1, fraction))
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: width, height: bounds.height), xRadius: 3, yRadius: 3).fill()
    }
}

enum SettingsPage {
    static func footnote(_ text: String) -> NSView {
        let label = makeLabel(text, font: Fonts.system(11.5), color: Palette.textSecondary, lines: 0)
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
