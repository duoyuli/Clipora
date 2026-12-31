//
//  QuickLookController.swift
//  Clipora
//
//  Space-bar quick look overlay: real image decode, scrollable text/rich-text typography,
//  link title + full URL, real file icons + metadata (all files for multi-file clips).
//  Supports ←/→ switching, Space/Esc close, Return / double click paste, and zooming images.
//

import AppKit
import CliporaCore

final class QuickLookPanel: SilentPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Chrome view (title bar, close button, footer)

private final class QuickLookFrameView: NSView {
    override var isFlipped: Bool { true }
    var titleText = "" { didSet { needsDisplay = true } }
    var footerLeft = "" { didSet { needsDisplay = true } }
    var footerRight = "" { didSet { needsDisplay = true } }
    var onClose: (() -> Void)?
    let closeButton = NSButton(frame: .zero)
    let contentContainer = NSView(frame: .zero)
    var doubleClickHandler: ((Bool) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        closeButton.isBordered = false
        closeButton.title = ""
        closeButton.target = self
        closeButton.action = #selector(closeTapped(_:))
        closeButton.toolTip = L("关闭快速查看", "Close Quick Look")
        closeButton.refusesFirstResponder = true
        addSubview(closeButton)
        contentContainer.wantsLayer = true
        addSubview(contentContainer)
        let gesture = NSClickGestureRecognizer(target: self, action: #selector(doubleClicked(_:)))
        gesture.numberOfClicksRequired = 2
        addGestureRecognizer(gesture)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func closeTapped(_ sender: Any?) { onClose?() }

    @objc private func doubleClicked(_ sender: NSGestureRecognizer) {
        let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
        doubleClickHandler?(shift)
    }

    var contentFrame: NSRect {
        NSRect(x: 0, y: 36, width: bounds.width, height: max(0, bounds.height - 36 - 30))
    }

    override func layout() {
        super.layout()
        closeButton.frame = NSRect(x: 6, y: 6, width: 26, height: 24)
        contentContainer.frame = contentFrame
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if closeButton.frame.contains(local) { return closeButton }
        return super.hitTest(point)
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let bg = isDark ? NSColor(hex: "#232328") : NSColor(calibratedWhite: 0.985, alpha: 0.97)
        bg.setFill()
        bounds.fill()
        // Top bar
        let barH: CGFloat = 36
        let barColor = isDark ? NSColor(hex: "#2C2C32") : NSColor(calibratedWhite: 0.955, alpha: 1)
        barColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: barH).fill()
        NSColor.separatorColor.withAlphaComponent(0.55).setFill()
        NSRect(x: 0, y: barH - 0.5, width: bounds.width, height: 0.5).fill()

        // Traffic dots
        NSColor(hex: "#FF5F57").setFill()
        NSBezierPath(ovalIn: NSRect(x: 14, y: 12, width: 12, height: 12)).fill()
        NSColor(hex: "#FEBC2E").setFill()
        NSBezierPath(ovalIn: NSRect(x: 32, y: 12, width: 12, height: 12)).fill()
        NSColor(hex: "#28C840").setFill()
        NSBezierPath(ovalIn: NSRect(x: 50, y: 12, width: 12, height: 12)).fill()

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: Fonts.system(13, .semibold),
            .foregroundColor: Palette.textPrimary
        ]
        let titleSize = (titleText as NSString).size(withAttributes: titleAttrs)
        (titleText as NSString).draw(at: NSPoint(x: (bounds.width - titleSize.width) / 2, y: (barH - titleSize.height) / 2),
                                     withAttributes: titleAttrs)

        // Footer
        let footY = bounds.height - 30
        NSColor.separatorColor.withAlphaComponent(0.55).setFill()
        NSRect(x: 0, y: footY, width: bounds.width, height: 0.5).fill()
        let footAttrs: [NSAttributedString.Key: Any] = [
            .font: Fonts.system(11.5, .regular),
            .foregroundColor: Palette.textSecondary
        ]
        (footerLeft as NSString).draw(at: NSPoint(x: 16, y: footY + 8), withAttributes: footAttrs)
        let rightSize = (footerRight as NSString).size(withAttributes: footAttrs)
        (footerRight as NSString).draw(at: NSPoint(x: bounds.width - 16 - rightSize.width, y: footY + 8), withAttributes: footAttrs)
    }
}

final class QuickLookController {
    weak var app: CliporaAppController?
    let panel: QuickLookPanel
    private let frameView: QuickLookFrameView
    private(set) var isOpen = false
    private(set) var currentItem: ClipItem?

    init(app: CliporaAppController) {
        self.app = app
        panel = QuickLookPanel(contentRect: NSRect(x: 0, y: 0, width: 860, height: 580),
                               styleMask: [.borderless],
                               backing: .buffered,
                               defer: false)
        frameView = QuickLookFrameView(frame: NSRect(x: 0, y: 0, width: 860, height: 580))
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 4)
        panel.collectionBehavior = .overlay
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.contentView = frameView
        frameView.onClose = { [weak self] in self?.close() }
        frameView.doubleClickHandler = { [weak self] plain in
            guard let self, let item = self.currentItem else { return }
            self.app?.paste(item: item, plain: plain)
        }
    }

    func open(for itemID: String) {
        guard let app else { return }
        guard let item = app.shelfController.shelfView.visibleItems.first(where: { $0.id == itemID }) ?? (try? app.store.item(id: itemID)) else { return }
        currentItem = item
        isOpen = true
        positionPanel()
        frameView.frame = NSRect(origin: .zero, size: panel.frame.size)
        render(item: item)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        currentItem = nil
        panel.orderOut(nil)
        clearContent()
        if let app {
            NSApp.activate(ignoringOtherApps: true)
            app.shelfController.panel.makeKeyAndOrderFront(nil)
            app.shelfController.shelfView.focusSearch()
        }
    }

    /// Called by paste/copy: close without stealing focus back (target app will be activated).
    func dismissForPaste() {
        guard isOpen else { return }
        isOpen = false
        currentItem = nil
        panel.orderOut(nil)
        clearContent()
    }

    func move(delta: Int) {
        guard let app, let item = currentItem else { return }
        let items = app.shelfController.shelfView.visibleItems
        guard !items.isEmpty else { return }
        let idx = items.firstIndex(where: { $0.id == item.id }) ?? 0
        let nextIdx = clamp(idx + delta, 0, items.count - 1)
        let next = items[nextIdx]
        if next.id == item.id { return }
        currentItem = next
        app.shelfController.shelfView.selectItem(next.id, scroll: true, persist: false)
        render(item: next)
    }

    private var zoomView: ZoomingImageView? {
        frameView.contentContainer.subviews.lazy.compactMap { ($0 as? QLImagePreviewView)?.zoomView }.first
    }

    private func clearContent() {
        frameView.contentContainer.subviews.forEach { $0.removeFromSuperview() }
    }

    private func positionPanel() {
        guard let app else { return }
        let screen = ScreenFinder.currentScreen(services: app.services)
        let visible = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width = min(900, max(560, visible.width * 0.68))
        let shelfHeight: CGFloat = 340
        let maxHeight = max(320, visible.height - shelfHeight * 0.72)
        let height = min(640, max(380, maxHeight))
        let x = visible.midX - width / 2
        let y = visible.midY - height / 2 + 40
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }

    private func render(item: ClipItem) {
        guard let app else { return }
        frameView.titleText = L("\(item.kind.displayName) · 快速查看", "\(item.kind.displayName) · Quick Look")
        let items = app.shelfController.shelfView.visibleItems
        let idx = items.firstIndex(where: { $0.id == item.id }) ?? 0
        let time = ClipDisplay.relativeTimeText(for: item.createdAt)
        let source = item.sourceName.isEmpty ? L("未知来源", "Unknown source") : item.sourceName
        frameView.footerLeft = L("来自 \(source) · \(time)", "From \(source) · \(time)") + (items.contains(where: { $0.id == item.id }) ? " · \(idx + 1) / \(items.count)" : "")
        frameView.footerRight = (item.kind == .image ? L("捏合或滚轮 缩放   ·   ", "Pinch or Wheel Zoom   ·   ") : "")
            + L("← → 切换   ·   空格 关闭", "← → Browse   ·   Space Close")

        frameView.contentContainer.frame = frameView.contentFrame
        clearContent()
        let preview: NSView
        switch item.kind {
        case .link:
            preview = QLLinkPreviewView(item: item)
        case .text:
            let (scroll, textView) = makeScrollableTextView()
            let code = looksLikeCode(item.plainText)
            textView.font = code ? Fonts.mono(12.2) : Fonts.system(14)
            textView.textColor = Palette.textPrimary
            textView.string = item.plainText
            if code { textView.textContainerInset = NSSize(width: 20, height: 16) }
            scroll.frame = frameView.contentContainer.bounds
            scroll.autoresizingMask = [.width, .height]
            preview = scroll
        case .richText:
            let (scroll, textView) = makeScrollableTextView()
            if let attributed = MediaCache.shared.richText(for: item, store: app.store, limit: nil) {
                let isDark = panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                textView.textStorage?.setAttributedString(adaptiveRichText(attributed, forDark: isDark))
            } else {
                textView.font = Fonts.system(14)
                textView.textColor = Palette.textPrimary
                textView.string = item.plainText
            }
            scroll.frame = frameView.contentContainer.bounds
            scroll.autoresizingMask = [.width, .height]
            preview = scroll
        case .image:
            preview = QLImagePreviewView(item: item, store: app.store)
        case .file:
            preview = QLFilePreviewView(item: item)
        }
        preview.frame = frameView.contentContainer.bounds
        preview.autoresizingMask = [.width, .height]
        frameView.contentContainer.addSubview(preview)
        frameView.contentContainer.layoutSubtreeIfNeeded()
    }

    // MARK: Keyboard

    func handleKeyDown(_ event: NSEvent) -> Bool {
        guard isOpen, let app else { return false }
        let flags = modifierSet(from: event.modifierFlags)
        let code = event.keyCode

        if (code == 53 || code == 49), flags.isEmpty {
            close()
            return true
        }
        if code == 123, flags.isEmpty {
            move(delta: -1)
            return true
        }
        if code == 124, flags.isEmpty {
            move(delta: 1)
            return true
        }
        // ⌘+, ⌘− and ⌘0, also on the keypad. "+" may need ⇧.
        if let zoomView, flags == [.meta] || flags == [.meta, .shift], [24, 69, 27, 78, 29, 82].contains(code) {
            switch code {
            case 24, 69: zoomView.zoom(by: 1.5, at: panel.mouseLocationOutsideOfEventStream)
            case 27, 78: zoomView.zoom(by: 1 / 1.5, at: panel.mouseLocationOutsideOfEventStream)
            default: zoomView.zoomToFit()
            }
            return true
        }
        if code == 36 || code == 76, flags.isEmpty {
            if let item = currentItem {
                app.paste(item: item, plain: false)
            }
            return true
        }
        if code == 8, flags == [.meta] {
            if let item = currentItem {
                app.copy(item: item)
            }
            return true
        }
        if code == 16, (flags == [.meta] || flags == [.ctrl]) {
            close()
            return true
        }
        if code == 6, flags == [.meta], app.canUndo {
            app.performUndo()
            return true
        }
        return false
    }
}
