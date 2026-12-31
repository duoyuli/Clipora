//
//  Utilities.swift
//  Clipora
//
//  Shared AppKit helpers for the native UI: colors, fonts, labels, buttons, SF Symbols,
//  search highlighting and decoded-payload caches.
//

import AppKit
import IOSurface
import CliporaCore
import Carbon
import UniformTypeIdentifiers

// MARK: - Colors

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
    static let brandOrange = NSColor(hex: "#FF9F2E")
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

// MARK: - Fonts / labels / images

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
        case ghost
        case warningLink
        case blueText
        case toast
    }

    private let style: Style
    private var normalBackground: NSColor?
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyStyle()
    }

    override var intrinsicContentSize: NSSize {
        let size = attributedTitle.size()
        return NSSize(width: ceil(size.width) + 24, height: style == .ghost || style == .blueText ? 22 : (style == .toast ? 26 : 30))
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
            bg = isHovering ? Palette.accent.blended(withFraction: 0.12, of: .black) ?? Palette.accent : Palette.accent
        case .secondary:
            titleColor = Palette.textPrimary
            bg = NSColor.dynamic(light: NSColor(hex: "#F1F1F4"), dark: NSColor(hex: "#3A3A42"))
        case .danger:
            titleColor = Palette.dangerRed
            bg = NSColor.dynamic(light: NSColor(hex: "#FCECEC"), dark: NSColor(hex: "#4A2A2C"))
        case .ghost:
            titleColor = Palette.textSecondary
            bg = .clear
        case .warningLink:
            titleColor = Palette.warnOrange
            bg = isHovering ? Palette.warnOrange.withAlphaComponent(0.12) : .clear
        case .blueText:
            titleColor = Palette.blue
            bg = .clear
        case .toast:
            titleColor = Palette.textPrimary
            bg = Palette.textPrimary.withAlphaComponent(isHovering ? 0.20 : 0.10)
        }
        // cgColor resolves against the current drawing appearance, which is not ours outside draw().
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = bg.cgColor }
        layer?.cornerRadius = 7
        let weight: NSFont.Weight = style == .primary ? .semibold : .medium
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: Fonts.system(13, weight),
            .foregroundColor: titleColor
        ])
        invalidateIntrinsicContentSize()
    }
}

// MARK: - Search highlighting

func highlightedAttributed(_ text: String,
                           tokens: [String],
                           font: NSFont,
                           color: NSColor,
                           paragraphStyle: NSParagraphStyle? = nil) -> NSAttributedString {
    var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    if let paragraphStyle { attrs[.paragraphStyle] = paragraphStyle }
    let result = NSMutableAttributedString(string: text, attributes: attrs)
    guard !tokens.isEmpty, !text.isEmpty else { return result }
    let ns = text as NSString
    let highlight = NSColor.systemYellow.withAlphaComponent(0.42)
    for token in tokens where !token.isEmpty {
        var searchRange = NSRange(location: 0, length: ns.length)
        while searchRange.length > 0 {
            let found = ns.range(of: token, options: [.caseInsensitive], range: searchRange)
            if found.location == NSNotFound { break }
            result.addAttribute(.backgroundColor, value: highlight, range: found)
            let next = found.location + max(found.length, 1)
            searchRange = NSRange(location: next, length: ns.length - next)
        }
    }
    return result
}

/// Lighten dark RTF foreground colors when drawn on a dark card/panel so real rich-text
/// styling stays legible; hue and font/size attributes are preserved.
func adaptiveRichText(_ attributed: NSAttributedString, forDark: Bool) -> NSAttributedString {
    guard forDark, attributed.length > 0 else { return attributed }
    let mutable = NSMutableAttributedString(attributedString: attributed)
    mutable.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: mutable.length)) { value, range, _ in
        guard let color = value as? NSColor, let rgb = color.usingColorSpace(.sRGB) else { return }
        let r = rgb.redComponent, g = rgb.greenComponent, b = rgb.blueComponent
        let brightness = 0.299 * r + 0.587 * g + 0.114 * b
        if brightness < 0.5 {
            let lightened = NSColor(srgbRed: min(1, r * 0.72 + 0.56),
                                    green: min(1, g * 0.72 + 0.56),
                                    blue: min(1, b * 0.72 + 0.56),
                                    alpha: rgb.alphaComponent)
            mutable.addAttribute(.foregroundColor, value: lightened, range: range)
        }
    }
    return mutable
}

// MARK: - Media cache (real attachment decode)

/// Caches decoded images / rich-text attributed strings so card reuse stays smooth.
final class MediaCache {
    static let shared = MediaCache()
    private let images = NSCache<NSString, NSImage>()
    private let richTexts = NSCache<NSString, NSAttributedString>()
    private let fileIcons = NSCache<NSString, NSImage>()
    private let cardIcons = NSCache<NSString, CGImage>()
    private let thumbnails = NSCache<NSString, IOSurface>()

    private init() {
        images.countLimit = 60
        images.totalCostLimit = 48 * 1024 * 1024
        richTexts.countLimit = 80
        fileIcons.countLimit = 120
        cardIcons.countLimit = 120
        thumbnails.totalCostLimit = 64 * 1024 * 1024
    }

    private let workers: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .userInitiated
        return q
    }()

    /// `cancel()` leaves an operation that has finished as it was, while its result may still wait
    /// for the main thread. Dropping it here keeps a reused card from showing the previous item.
    private final class LoadJob: BlockOperation, @unchecked Sendable {
        /// Main thread only.
        private(set) var isDropped = false
        override func cancel() {
            isDropped = true
            super.cancel()
        }
    }

    // Cancellation is checked both before disk I/O and at delivery, including A → B → A reuse.
    private func load<T>(on queue: OperationQueue, _ work: @escaping () -> T, deliver: @escaping (T) -> Void) -> Operation {
        let job = LoadJob()
        job.addExecutionBlock { [weak job] in
            guard let job, !job.isCancelled else { return }
            autoreleasepool {
                let result = work()
                guard !job.isCancelled else { return }
                DispatchQueue.main.async {
                    if !job.isDropped { deliver(result) }
                }
            }
        }
        queue.addOperation(job)
        return job
    }

    private static func sourceAppIconPath(for item: ClipItem) -> String {
        if let bundleID = item.sourceBundleID, !bundleID.isEmpty {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                return url.path
            }
            if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID }), let url = app.bundleURL {
                return url.path
            }
        }
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == item.sourceName }), let url = app.bundleURL {
            return url.path
        }
        let name = item.sourceName.isEmpty ? "Unknown" : item.sourceName
        return "/Applications/\(name).app"
    }

    // Card faces have their own queue so slow image decodes never delay them.
    private let faceWorkers: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .userInteractive
        return q
    }()

    func renderFace(_ face: CardFace, deliver: @escaping (IOSurface?) -> Void) -> Operation {
        load(on: faceWorkers, { face.render(cachedOnly: false).texture }, deliver: deliver)
    }

    /// Synchronous and thread-safe. With `cachedOnly` a miss returns nil instead of reading the disk.
    func sourceIcon(for item: ClipItem, cachedOnly: Bool) -> CGImage? {
        cardIcon(key: "source|\(item.sourceBundleID ?? item.sourceName)", pixels: 64, cachedOnly: cachedOnly) {
            (Self.sourceAppIconPath(for: item), false)
        }
    }

    func cardFileIcon(_ file: CapturedFile, cachedOnly: Bool) -> CGImage? {
        cardIcon(key: "file|\(file.path)|\(file.isDirectory)", pixels: 160, cachedOnly: cachedOnly) {
            (file.path, file.isDirectory)
        }
    }

    /// Icons are flattened to CGImage because, unlike NSImage, it can be drawn from several threads.
    private func cardIcon(key: String, pixels: Int, cachedOnly: Bool, source: () -> (String, Bool)) -> CGImage? {
        let key = key as NSString
        if let icon = cardIcons.object(forKey: key) { return icon }
        guard !cachedOnly else { return nil }
        let (path, isDirectory) = source()
        guard let context = CGContext(
            data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.displayP3)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        // Copied: the shared instance may be in use by Quick Look on the main thread.
        (fileIcon(path: path, isDirectory: isDirectory).copy() as? NSImage)?
            .draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        guard let icon = context.makeImage() else { return nil }
        cardIcons.setObject(icon, forKey: key)
        return icon
    }

    func cardRichText(_ item: ClipItem, store: SQLiteStore, cachedOnly: Bool) -> NSAttributedString? {
        guard let url = store.attachmentURL(for: item) else { return nil }
        let key = "card|\(url.path)|\(item.contentHash)" as NSString
        if let text = richTexts.object(forKey: key) { return text }
        guard !cachedOnly, let data = try? Data(contentsOf: url),
              let text = NSAttributedString(rtf: data, documentAttributes: nil) else { return nil }
        let preview = text.attributedSubstring(from: NSRange(location: 0, length: min(800, text.length)))
        richTexts.setObject(preview, forKey: key)
        return preview
    }

    func cardImage(_ item: ClipItem, store: SQLiteStore, deliver: @escaping (IOSurface?) -> Void) -> Operation? {
        guard let url = store.attachmentURL(for: item) else { deliver(nil); return nil }
        let key = "\(url.path)|\(item.contentHash)" as NSString
        if let image = thumbnails.object(forKey: key) { deliver(image); return nil }
        return load(on: workers, { () -> IOSurface? in
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                  let image = Self.thumbnail(data, maxPixel: 480),
                  let texture = CardTexture.make(width: image.width, height: image.height, draw: {
                      $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                  }) else { return nil }
            self.thumbnails.setObject(texture, forKey: key, cost: texture.allocationSize)
            return texture
        }, deliver: deliver)
    }

    func imageData(for item: ClipItem, store: SQLiteStore) -> Data? {
        store.attachmentData(for: item)
    }

    /// Decode the real image payload (downscaled thumbnail when `maxPixel` is set).
    func image(for item: ClipItem, store: SQLiteStore, maxPixel: Int? = nil) -> NSImage? {
        let key = "\(item.id)|\(item.attachmentFile ?? "")|\(maxPixel ?? 0)" as NSString
        if let cached = images.object(forKey: key) { return cached }
        guard let data = store.attachmentData(for: item), !data.isEmpty else { return nil }
        let image: NSImage?
        if let maxPixel, let thumbnail = MediaCache.downsample(data, maxPixel: maxPixel) {
            image = thumbnail
        } else if let full = NSImage(data: data), full.size.width > 0, full.size.height > 0 {
            image = full
        } else {
            image = MediaCache.downsample(data, maxPixel: max(maxPixel ?? 0, 1600))
        }
        if let image { images.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * 4)) }
        return image
    }

    private static func downsample(_ data: Data, maxPixel: Int) -> NSImage? {
        thumbnail(data, maxPixel: maxPixel).map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
    }

    private static func thumbnail(_ data: Data, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    func richText(for item: ClipItem, store: SQLiteStore, limit: Int? = nil) -> NSAttributedString? {
        let key = "\(item.id)|\(item.attachmentFile ?? "")|\(limit ?? 0)" as NSString
        if let cached = richTexts.object(forKey: key) { return cached }
        guard let data = store.attachmentData(for: item), !data.isEmpty else { return nil }
        guard let parsed = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) else {
            return nil
        }
        let display: NSAttributedString
        if let limit, parsed.length > limit {
            display = parsed.attributedSubstring(from: NSRange(location: 0, length: limit))
        } else {
            display = parsed
        }
        richTexts.setObject(display, forKey: key)
        return display
    }

    func fileIcon(path: String, isDirectory: Bool) -> NSImage {
        let key = "\(path)|\(isDirectory)" as NSString
        if let cached = fileIcons.object(forKey: key) { return cached }
        let fm = FileManager.default
        let icon: NSImage
        if fm.fileExists(atPath: path) {
            icon = NSWorkspace.shared.icon(forFile: path)
        } else if isDirectory {
            icon = NSWorkspace.shared.icon(for: .folder)
        } else {
            let ext = (path as NSString).pathExtension
            if !ext.isEmpty, let type = UTType(filenameExtension: ext) {
                icon = NSWorkspace.shared.icon(for: type)
            } else {
                icon = NSWorkspace.shared.icon(for: .data)
            }
        }
        icon.size = NSSize(width: 64, height: 64)
        fileIcons.setObject(icon, forKey: key)
        return icon
    }

    func clear() {
        images.removeAllObjects()
        richTexts.removeAllObjects()
        fileIcons.removeAllObjects()
        cardIcons.removeAllObjects()
        thumbnails.removeAllObjects()
    }
}

// MARK: - Screen helpers

enum ScreenFinder {
    /// Resolve the NSScreen matching a ScreenInfo frame (global Cocoa coordinates).
    static func nsScreen(for info: ScreenInfo?) -> NSScreen? {
        let screens = NSScreen.screens
        if let info {
            if let exact = screens.first(where: { $0.frame.equalTo(info.frame) }) { return exact }
            if let byID = screens.first(where: { screen in
                let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
                return number.map { String($0.intValue) } == info.id
            }) { return byID }
        }
        return NSScreen.main ?? screens.first
    }

    static func currentScreen(services: SystemServices) -> NSScreen? {
        let info = services.screens.screenUnderMouse()
        if let screen = nsScreen(for: info) { return screen }
        let all = services.screens.screens()
        if let main = all.first(where: \.isMain), let screen = nsScreen(for: main) { return screen }
        return nsScreen(for: all.first)
    }
}

// MARK: - Misc

func clamp<T: Comparable>(_ value: T, _ lower: T, _ upper: T) -> T {
    min(max(value, lower), upper)
}

/// Convert NSEvent modifier flags to the four independent modifiers we care about.
func modifierSet(from flags: NSEvent.ModifierFlags) -> Set<Modifier> {
    let cleaned = flags.intersection([.shift, .option, .control, .command])
    var set = Set<Modifier>()
    if cleaned.contains(.shift) { set.insert(.shift) }
    if cleaned.contains(.option) { set.insert(.alt) }
    if cleaned.contains(.control) { set.insert(.ctrl) }
    if cleaned.contains(.command) { set.insert(.meta) }
    return set
}

/// Apply Carbon-equivalent validation for recorded combos, normalizing keypad Enter → Return.
func normalizedKeyCode(_ keyCode: UInt16) -> UInt32 {
    keyCode == 76 ? UInt32(kVK_Return) : UInt32(keyCode)
}

extension NSWindow.CollectionBehavior {
    /// Shown over every Space, full-screen ones included. Never add `.stationary`: when any
    /// full-screen Space closes, macOS drops such a window from all Spaces but the current
    /// one, and from then on it orders in without ever becoming visible elsewhere.
    static let overlay: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
}

/// macOS beeps for every key press nothing handles; Clipora never makes a sound.
class SilentPanel: NSPanel {
    override func noResponder(for eventSelector: Selector) {}
}

extension KeyCombo {
    init(event: NSEvent) {
        let modifiers = modifierSet(from: event.modifierFlags)
        self.init(keyCode: normalizedKeyCode(event.keyCode), meta: modifiers.contains(.meta), shift: modifiers.contains(.shift),
                  alt: modifiers.contains(.alt), ctrl: modifiers.contains(.ctrl))
    }
}
