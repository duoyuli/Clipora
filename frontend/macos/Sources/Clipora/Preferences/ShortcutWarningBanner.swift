import AppKit

/// Shown above the General page while the shortcut that opens Clipora does not work.
final class ShortcutWarningBanner: NSView {
    private let titleLabel = makeLabel("", font: Fonts.system(13, .semibold), color: Palette.warnOrange, lines: 0)
    private let messageLabel = makeLabel("", font: Fonts.system(12, .regular), color: Palette.warnOrange, lines: 0)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        let stack = NSStackView(views: [titleLabel, messageLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        messageLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            titleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            messageLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.dynamic(light: NSColor(hex: "#FFF3E0"), dark: NSColor(hex: "#3F2D16")).cgColor
        layer?.borderColor = NSColor(hex: "#FF9F2E").withAlphaComponent(0.55).cgColor
    }

    func configure(title: String, message: String) {
        titleLabel.stringValue = title
        messageLabel.stringValue = message
    }
}
