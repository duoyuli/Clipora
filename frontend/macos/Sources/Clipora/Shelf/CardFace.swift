//
//  CardFace.swift
//  Clipora
//
//  Draws everything static on a card (header, labels, icons, body text, footer) into one bitmap.
//  Drawing is thread-independent, so the rail prepares off-screen cards on a background queue
//  and scrolling only moves finished textures.
//

import AppKit
import CliporaCore
import IOSurface

/// Bitmaps handed to the compositor. A CGImage would be copied and color-converted on the main
/// thread during commit; an IOSurface is shared with the GPU as is.
enum CardTexture {
    private static let colorSpace = CGColorSpace(name: CGColorSpace.displayP3)!

    /// `draw` receives a context in pixels with the origin at the bottom left. Thread-safe.
    static func make(width: Int, height: Int, draw: (CGContext) -> Void) -> IOSurface? {
        guard width > 0, height > 0, let surface = IOSurface(properties: [
            .width: width, .height: height, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA
        ]) else { return nil }
        if let profile = colorSpace.copyPropertyList() {
            IOSurfaceSetValue(surface, kIOSurfaceColorSpace, profile)
        }
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        guard let context = CGContext(
            data: surface.baseAddress, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: surface.bytesPerRow, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        context.flush()
        return surface
    }
}

struct CardFace {
    static let cornerRadius: CGFloat = 9
    static let headerHeight: CGFloat = 56
    static let footerHeight: CGFloat = 24

    let item: ClipItem
    let tokens: [String]
    let timeText: String
    let size: NSSize
    let scale: CGFloat
    let appearance: NSAppearance
    let imageUnavailable: Bool
    let store: SQLiteStore

    static func bodyRect(for size: NSSize) -> NSRect {
        NSRect(x: 0, y: headerHeight, width: size.width, height: max(0, size.height - headerHeight - footerHeight))
    }

    static func timeText(for item: ClipItem) -> String {
        let relative = ClipDisplay.relativeTimeText(for: item.createdAt)
        return item.sourceName.isEmpty ? relative : relative + " · " + item.sourceName
    }

    /// `cachedOnly` never touches the disk; `complete` is false when some media was not cached yet.
    func render(cachedOnly: Bool) -> (texture: IOSurface?, complete: Bool) {
        let media = MediaCache.shared
        let sourceIcon = media.sourceIcon(for: item, cachedOnly: cachedOnly)
        var fileIcon: CGImage?
        var richText: NSAttributedString?
        var complete = sourceIcon != nil
        if item.kind == .file, let file = item.files.first {
            fileIcon = media.cardFileIcon(file, cachedOnly: cachedOnly)
            complete = complete && fileIcon != nil
        } else if item.kind == .richText {
            richText = media.cardRichText(item, store: store, cachedOnly: cachedOnly)
            complete = complete && richText != nil
        }

        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        let texture = CardTexture.make(width: width, height: height) { context in
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: scale, y: -scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            appearance.performAsCurrentDrawingAppearance {
                draw(in: context, sourceIcon: sourceIcon, fileIcon: fileIcon, richText: richText)
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        return (texture, complete)
    }

    // MARK: Drawing (flipped coordinates, top-left origin)

    private func draw(in context: CGContext, sourceIcon: CGImage?, fileIcon: CGImage?, richText: NSAttributedString?) {
        let bounds = NSRect(origin: .zero, size: size)
        NSBezierPath(roundedRect: bounds, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius).addClip()
        Palette.cardBackground.setFill()
        bounds.fill()
        drawHeader(in: context, sourceIcon: sourceIcon)

        context.saveGState()
        let body = Self.bodyRect(for: size)
        context.clip(to: body)
        context.translateBy(x: 0, y: body.minY)
        drawBody(size: body.size, in: context, fileIcon: fileIcon, richText: richText)
        context.restoreGState()

        line(ClipDisplay.footerText(for: item), font: Fonts.system(10.5), color: Palette.cardFooterText,
             in: NSRect(x: 10, y: size.height - Self.footerHeight, width: size.width - 20, height: Self.footerHeight),
             alignment: .center)
    }

    private func drawHeader(in context: CGContext, sourceIcon: CGImage?) {
        let w = size.width
        let hex = item.kind.typeColorHex
        let base = NSColor(hex: hex)
        let rect = NSRect(x: 0, y: 0, width: w, height: Self.headerHeight)
        NSGradient(starting: base.blended(withFraction: 0.10, of: .white) ?? base,
                   ending: NSColor.darker(hex: hex, factor: 0.86))?.draw(in: rect, angle: 0)

        if let art = Self.symbol(CardView.symbolName(for: item.kind), pointSize: 44) {
            context.saveGState()
            context.clip(to: rect)
            Self.drawCentered(art, in: NSRect(x: w - 62, y: 8, width: 54, height: 54), alpha: 0.42)
            context.restoreGState()
        }
        line(item.kind.displayName, font: Fonts.system(18.5, .medium), color: .white,
             in: NSRect(x: 14, y: 8, width: w - 60, height: 24))
        if let sourceIcon { Self.draw(sourceIcon, in: NSRect(x: 14, y: 34, width: 13, height: 13), context) }
        line(timeText, font: Fonts.system(11.5, .medium), color: NSColor.white.withAlphaComponent(0.94),
             in: NSRect(x: 31, y: 32.5, width: w - 70, height: 16))
        if item.isPinned {
            let badge = NSRect(x: w - 27, y: 8, width: 19, height: 19)
            NSColor(calibratedWhite: 0.08, alpha: 0.22).setFill()
            NSBezierPath(ovalIn: badge).fill()
            if let pin = Self.symbol("pin.fill", pointSize: 10) {
                Self.drawCentered(pin, in: badge.insetBy(dx: 4.5, dy: 4.5))
            }
        }
    }

    private func drawBody(size body: NSSize, in context: CGContext, fileIcon: CGImage?, richText: NSAttributedString?) {
        let bw = body.width, bh = body.height
        switch item.kind {
        case .link:
            let titleHeight = min(58, max(34, bh * 0.48))
            text(highlighted(item.displayTitle, font: Fonts.system(13.5, .semibold), color: Palette.textPrimary),
                 in: NSRect(x: 14, y: 9, width: bw - 28, height: titleHeight))
            let url = item.url?.replacingOccurrences(of: "^(https?)://", with: "", options: .regularExpression) ?? item.previewText
            text(highlighted(url, font: Fonts.system(10.8), color: Palette.textSecondary),
                 in: NSRect(x: 14, y: 12 + titleHeight, width: bw - 28, height: max(16, bh - titleHeight - 22)))
        case .text:
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            paragraph.lineSpacing = 1.5
            let content = item.previewText.isEmpty ? String(item.plainText.prefix(280)) : item.previewText
            text(highlighted(content, font: Fonts.system(12.5), color: Self.bodyTextColor, paragraph: paragraph),
                 in: NSRect(x: 14, y: 10, width: bw - 28, height: max(0, bh - 14)))
        case .richText:
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let content = richText.map { adaptiveRichText($0, forDark: dark) }
                ?? highlighted(String(item.previewText.prefix(280)), font: Fonts.system(12.5), color: Palette.textPrimary)
            text(content, in: NSRect(x: 12, y: 8, width: bw - 24, height: max(0, bh - 12)), truncates: false)
        case .image:
            guard imageUnavailable else { return }
            line(L("图片数据不可用", "Image unavailable"), font: Fonts.system(12), color: Palette.textSecondary,
                 in: NSRect(x: 20, y: max(0, bh / 2 - 16), width: bw - 40, height: 32), alignment: .center)
        case .file:
            let side: CGFloat = min(74, max(40, bh - 16))
            if let fileIcon {
                Self.draw(fileIcon, in: NSRect(x: 14, y: max(4, (bh - side) / 2), width: side, height: side), context)
            }
            let x = 24 + side
            let nameHeight = min(54, max(32, bh * 0.56))
            text(highlighted(item.displayTitle, font: Fonts.system(12.5, .semibold), color: Palette.textPrimary),
                 in: NSRect(x: x, y: 9, width: bw - x - 10, height: nameHeight))
            text(highlighted(ClipDisplay.footerText(for: item), font: Fonts.system(10.8), color: Palette.textSecondary, tokens: []),
                 in: NSRect(x: x, y: 12 + nameHeight, width: bw - x - 10, height: 32))
        }
    }

    private static let bodyTextColor = NSColor.dynamic(light: NSColor(hex: "#29292D"), dark: NSColor(hex: "#E6E6EA"))

    private func highlighted(_ string: String, font: NSFont, color: NSColor,
                             paragraph: NSParagraphStyle? = nil, tokens: [String]? = nil) -> NSAttributedString {
        highlightedAttributed(string, tokens: tokens ?? self.tokens, font: font, color: color, paragraphStyle: paragraph)
    }

    /// Text is inset by 2 pt horizontally, matching NSTextField's label metrics.
    private func text(_ string: NSAttributedString, in rect: NSRect, truncates: Bool = true) {
        var options: NSString.DrawingOptions = [.usesLineFragmentOrigin]
        if truncates { options.insert(.truncatesLastVisibleLine) }
        NSGraphicsContext.saveGraphicsState()
        rect.clip()
        string.draw(with: rect.insetBy(dx: 2, dy: 0), options: options)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func line(_ string: String, font: NSFont, color: NSColor, in rect: NSRect, alignment: NSTextAlignment = .left) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = alignment
        NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
            .draw(with: rect.insetBy(dx: 2, dy: 0), options: [.usesLineFragmentOrigin])
    }

    /// A fresh image per call: NSImage instances must not be drawn from two threads at once.
    private static func symbol(_ name: String, pointSize: CGFloat) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    }

    private static func drawCentered(_ image: NSImage, in rect: NSRect, alpha: CGFloat = 1) {
        let fit = min(1, rect.width / image.size.width, rect.height / image.size.height)
        let size = NSSize(width: image.size.width * fit, height: image.size.height * fit)
        image.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
    }

    private static func draw(_ image: CGImage, in rect: NSRect, _ context: CGContext) {
        context.saveGState()
        context.interpolationQuality = .high
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }
}
