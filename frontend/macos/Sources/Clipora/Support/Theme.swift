import AppKit

extension NSColor {
    /// Parse "#RRGGBB" (or "#RRGGBBAA"); falls back to gray on malformed input.
    convenience init(hex: String, alpha: CGFloat = 1.0) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var value: UInt64 = 0
        Scanner(string: s).scanHexInt64(&value)
        let r, g, b, a: CGFloat
        if s.count == 8 {
            r = CGFloat((value >> 24) & 0xFF) / 255.0
            g = CGFloat((value >> 16) & 0xFF) / 255.0
            b = CGFloat((value >> 8) & 0xFF) / 255.0
            a = CGFloat(value & 0xFF) / 255.0
        } else if s.count == 6 || s.count == 3 {
            if s.count == 3 {
                let expanded = s.map { "\($0)\($0)" }.joined()
                Scanner(string: expanded).scanHexInt64(&value)
            } else {
                Scanner(string: s).scanHexInt64(&value)
            }
            r = CGFloat((value >> 16) & 0xFF) / 255.0
            g = CGFloat((value >> 8) & 0xFF) / 255.0
            b = CGFloat(value & 0xFF) / 255.0
            a = alpha
        } else {
            r = 0.6; g = 0.6; b = 0.64; a = alpha
        }
        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }

    /// Darker variant of a hex color (used for header gradient ends).
    static func darker(hex: String, factor: CGFloat = 0.82) -> NSColor {
        let base = NSColor(hex: hex)
        guard let rgb = base.usingColorSpace(.sRGB) else { return base }
        return NSColor(srgbRed: max(0, rgb.redComponent * factor),
                       green: max(0, rgb.greenComponent * factor * 0.96),
                       blue: min(1, rgb.blueComponent * 1.06 + 0.02),
                       alpha: 1)
    }

    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua ? dark : light
        }
    }
}

/// CALayer keeps resolved CGColors, so refresh them when macOS changes theme.
final class ThemedBox: NSView {
    var fill: NSColor? { didSet { needsDisplay = true } }
    var stroke: NSColor? { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = fill?.cgColor
        layer?.borderColor = stroke?.cgColor
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

enum Palette {
    static let blue = NSColor(hex: "#2F8CFF")
    static let accent = NSColor(hex: "#0A84FF")
    static let textPrimary = NSColor.dynamic(light: NSColor(hex: "#1F1F24"), dark: NSColor(hex: "#F2F2F5"))
    static let textSecondary = NSColor.dynamic(light: NSColor(hex: "#6E6E76"), dark: NSColor(hex: "#A9A9B2"))
    static let textTertiary = NSColor.dynamic(light: NSColor(hex: "#8C8C94"), dark: NSColor(hex: "#8A8A93"))
    static let cardBackground = NSColor.dynamic(light: NSColor.white, dark: NSColor(hex: "#242429"))
    static let cardFooterText = NSColor.dynamic(light: NSColor(hex: "#6C6C75"), dark: NSColor(hex: "#A0A0AA"))
    static let panelBackground = NSColor.dynamic(light: NSColor(hex: "#F5F5F7"), dark: NSColor(hex: "#1E1E22"))
    static let cardBoxBackground = NSColor.dynamic(light: NSColor.white, dark: NSColor(hex: "#2A2A30"))
    static let cardBoxBorder = NSColor.dynamic(light: NSColor.black.withAlphaComponent(0.07), dark: NSColor.white.withAlphaComponent(0.08))
    static let separator = NSColor.dynamic(light: NSColor.black.withAlphaComponent(0.08), dark: NSColor.white.withAlphaComponent(0.10))
    static let warnOrange = NSColor.dynamic(light: NSColor(hex: "#A54D00"), dark: NSColor(hex: "#FFB45E"))
    static let dangerRed = NSColor(hex: "#E5484D")
}

func clamp<T: Comparable>(_ value: T, _ lower: T, _ upper: T) -> T {
    min(max(value, lower), upper)
}
