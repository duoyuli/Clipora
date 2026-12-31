import AppKit
import CliporaCore

/// What to press, then what it does. Keys are drawn as key caps, a mouse button as a mouse with that side filled.
struct HintSegment {
    enum MouseButton { case left, right }

    var keys: [String] = []
    var mouse: MouseButton?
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
    private let dragIconWidth: CGFloat = 15
    private let mouseSize = NSSize(width: 11, height: 15)

    private func keySize(_ key: String) -> NSSize {
        let w = ceil((key as NSString).size(withAttributes: [.font: keyFont]).width)
        return NSSize(width: w + 9, height: 18)
    }

    private func font(of segment: HintSegment) -> NSFont {
        segment.color == nil ? textFont : Fonts.system(10.8, .medium)
    }

    private func width(of segment: HintSegment) -> CGFloat {
        var w: CGFloat = 0
        for (i, key) in segment.keys.enumerated() {
            w += keySize(key).width
            if i < segment.keys.count - 1 { w += keyGap }
        }
        if segment.mouse != nil { w += (segment.keys.isEmpty ? 0 : textGap) + mouseSize.width }
        if !segment.keys.isEmpty || segment.mouse != nil { w += textGap }
        if segment.isDragIcon { w += dragIconWidth }
        return w + ceil((segment.text as NSString).size(withAttributes: [.font: font(of: segment)]).width)
    }

    private func drawMouse(_ button: HintSegment.MouseButton, at origin: NSPoint) {
        let rect = NSRect(origin: origin, size: mouseSize).insetBy(dx: 0.5, dy: 0.5)
        let body = NSBezierPath(roundedRect: rect, xRadius: rect.width / 2, yRadius: rect.width / 2)
        let split = rect.minY + 6
        Palette.textSecondary.set()
        NSGraphicsContext.saveGraphicsState()
        body.addClip()
        NSRect(x: button == .left ? rect.minX : rect.midX, y: rect.minY, width: rect.width / 2, height: split - rect.minY).fill()
        NSGraphicsContext.restoreGraphicsState()
        body.move(to: NSPoint(x: rect.minX, y: split))
        body.line(to: NSPoint(x: rect.maxX, y: split))
        body.move(to: NSPoint(x: rect.midX, y: rect.minY))
        body.line(to: NSPoint(x: rect.midX, y: split))
        body.lineWidth = 1
        body.stroke()
    }

    /// Whole hints only, placed from the right edge, so that a hint never moves because of one before it.
    /// The drag hint comes and goes with the pinboard, so it is the first to go when there is no room.
    private func placed() -> [(segment: HintSegment, x: CGFloat)] {
        var visible = segments
        while visible.reduce(-segmentGap, { $0 + width(of: $1) + segmentGap }) > bounds.width {
            visible.remove(at: visible.firstIndex { $0.isDragIcon } ?? visible.count - 1)
        }
        var right = bounds.width
        return visible.reversed().map { segment in
            let x = right - width(of: segment)
            right = x - segmentGap
            return (segment, x)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !segments.isEmpty else { return }
        let y: CGFloat = (bounds.height - 18) / 2

        for (segment, start) in placed() {
            var x = start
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
                x += dragIconWidth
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
            if let mouse = segment.mouse {
                if !segment.keys.isEmpty { x += textGap }
                drawMouse(mouse, at: NSPoint(x: x, y: y + (18 - mouseSize.height) / 2))
                x += mouseSize.width
            }
            if !segment.keys.isEmpty || segment.mouse != nil { x += textGap }
            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: font(of: segment),
                .foregroundColor: color
            ]
            (segment.text as NSString).draw(at: NSPoint(x: x, y: y + 2), withAttributes: labelAttrs)
        }
    }
}
