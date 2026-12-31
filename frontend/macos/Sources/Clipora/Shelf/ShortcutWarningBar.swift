import AppKit
import CliporaCore

/// Says above the cards that the shortcut that opens Clipora does not work.
final class ShortcutWarningBar: NSView {
    private let messageLabel = makeLabel("", font: Fonts.system(11.8, .medium), color: Palette.warnOrange, lines: 1)
    private let closeButton = NSButton(frame: .zero)
    var onDismiss: (() -> Void)?
    var message = "" { didSet { messageLabel.stringValue = message } }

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

    @objc private func closeTapped(_ sender: Any?) {
        onDismiss?()
    }

    override func layout() {
        super.layout()
        let closeX = bounds.width - 32
        closeButton.frame = NSRect(x: closeX, y: (bounds.height - 20) / 2, width: 20, height: 20)
        messageLabel.frame = NSRect(x: 12, y: (bounds.height - 17) / 2, width: max(60, closeX - 20), height: 17)
    }
}
