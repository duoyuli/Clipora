import AppKit
import CliporaCore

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
