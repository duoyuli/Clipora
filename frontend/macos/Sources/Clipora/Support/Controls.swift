import AppKit

enum Fonts {
    static func system(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: weight)
    }

    static func mono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    }
}

func symbolImage(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular) -> NSImage? {
    let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
}

func makeIconView(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, tint: NSColor?) -> NSImageView {
    let view = NSImageView()
    view.image = symbolImage(name, pointSize: pointSize, weight: weight)
    view.imageScaling = .scaleProportionallyDown
    view.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
    if let tint { view.contentTintColor = tint }
    view.translatesAutoresizingMaskIntoConstraints = false
    return view
}

func makeLabel(_ text: String = "",
               font: NSFont,
               color: NSColor,
               lines: Int = 1,
               alignment: NSTextAlignment = .left,
               lineBreak: NSLineBreakMode? = nil) -> NSTextField {
    let label = NSTextField(labelWithString: text)
    label.font = font
    label.textColor = color
    label.alignment = alignment
    label.isEditable = false
    label.isSelectable = false
    label.isBezeled = false
    label.drawsBackground = false
    label.maximumNumberOfLines = lines
    let mode = lineBreak ?? (lines == 1 ? .byTruncatingTail : .byWordWrapping)
    label.lineBreakMode = mode
    label.cell?.wraps = lines != 1
    label.cell?.isScrollable = false
    label.cell?.truncatesLastVisibleLine = lines != 1
    label.cell?.usesSingleLineMode = lines == 1
    label.translatesAutoresizingMaskIntoConstraints = false
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    label.setContentHuggingPriority(.defaultLow, for: .horizontal)
    return label
}

/// A vertical-flipped container so document views lay out from the top.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Lightweight button factory: rounded filled pill drawn with a layer; works outside key windows.
final class PillButton: NSButton {
    enum Style {
        case primary
        case secondary
        case danger
        /// Deletes something: solid red to confirm, plain with red text to begin.
        case confirmDelete
        case destructive
        case ghost
        case warningLink
        case quiet
        case toast
    }

    private let style: Style
    private var isHovering = false
    private var trackingArea: NSTrackingArea?

    init(title: String, style: Style = .secondary, target: AnyObject? = nil, action: Selector? = nil) {
        self.style = style
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        self.isBordered = false
        self.wantsLayer = true
        self.setButtonType(.momentaryChange)
        self.focusRingType = .none
        self.translatesAutoresizingMaskIntoConstraints = false
        applyStyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var title: String { didSet { applyStyle() } }
    override var isEnabled: Bool { didSet { applyStyle() } }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyStyle()
    }

    override var intrinsicContentSize: NSSize {
        let size = attributedTitle.size()
        return NSSize(width: ceil(size.width) + (style == .quiet ? 16 : 24), height: style == .ghost ? 22 : style == .quiet ? 24 : (style == .toast ? 26 : 30))
    }

    override var acceptsFirstResponder: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        applyStyle()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        applyStyle()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyle()
    }

    private func applyStyle() {
        let titleColor: NSColor
        let bg: NSColor
        switch style {
        case .primary:
            titleColor = .white
            bg = isHovering ? Palette.action.blended(withFraction: 0.12, of: .black) ?? Palette.action : Palette.action
        case .secondary:
            titleColor = Palette.textPrimary
            bg = Palette.buttonFill
        case .danger:
            titleColor = Palette.dangerRed
            bg = NSColor.dynamic(light: NSColor(hex: "#FCECEC"), dark: NSColor(hex: "#4A2A2C"))
        case .confirmDelete:
            titleColor = .white
            bg = NSColor(hex: isHovering ? "#B02A29" : "#C9302F")
        case .destructive:
            titleColor = Palette.destructiveText
            bg = Palette.buttonFill
        case .ghost:
            titleColor = Palette.textSecondary
            bg = .clear
        case .warningLink:
            titleColor = Palette.warnOrange
            bg = isHovering ? Palette.warnOrange.withAlphaComponent(0.12) : .clear
        case .quiet:
            titleColor = isHovering ? Palette.textPrimary : Palette.textSecondary
            bg = isHovering ? Palette.textPrimary.withAlphaComponent(0.08) : .clear
        case .toast:
            titleColor = Palette.textPrimary
            bg = Palette.textPrimary.withAlphaComponent(isHovering ? 0.20 : 0.10)
        }
        // cgColor resolves against the current drawing appearance, which is not ours outside draw().
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = (isEnabled ? bg : Palette.disabledFill).cgColor }
        layer?.cornerRadius = style == .quiet ? 4 : 7
        let weight: NSFont.Weight = style == .primary || style == .confirmDelete ? .semibold : .medium
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: Fonts.system(style == .quiet ? 12 : 13, weight),
            .foregroundColor: isEnabled ? titleColor : Palette.disabledText
        ])
        invalidateIntrinsicContentSize()
    }
}
