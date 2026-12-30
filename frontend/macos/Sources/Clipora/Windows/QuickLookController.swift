//
//  QuickLookController.swift
//  Clipora
//
//  Space-bar quick look overlay: real image decode, scrollable text/rich-text typography,
//  link title + full URL, real file icons + metadata (all files for multi-file clips).
//  Supports ←/→ switching, Space/Esc close, Return / double click / quick-digit paste.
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
    var footerRight = L("← → 切换   ·   空格 关闭", "← → Browse   ·   Space Close") { didSet { needsDisplay = true } }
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

// MARK: - Preview bodies

private func makeScrollableTextView() -> (NSScrollView, NSTextView) {
    let scroll = NSScrollView(frame: .zero)
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = false
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    scroll.borderType = .noBorder
    scroll.autoresizingMask = [.width, .height]

    let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    textView.isEditable = false
    textView.isSelectable = true
    textView.drawsBackground = false
    textView.textContainerInset = NSSize(width: 20, height: 16)
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.textContainer?.widthTracksTextView = true
    textView.textContainer?.containerSize = NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude)
    scroll.documentView = textView
    return (scroll, textView)
}

private func looksLikeCode(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count > 12 else { return false }
    let codeMarkers = ["func ", "let ", "var ", "import ", "def ", "class ", "SELECT ", "#include", "{\n", ";\n", "=>", "</", "()", "{", "};"]
    let hits = codeMarkers.filter { trimmed.contains($0) }.count
    let lines = trimmed.split(separator: "\n")
    let indented = lines.filter { $0.hasPrefix("  ") || $0.hasPrefix("\t") }.count
    return hits >= 1 && (indented >= 1 || trimmed.contains("{") || trimmed.contains(";"))
}

private final class QLLinkPreviewView: NSView {
    init(item: ClipItem) {
        super.init(frame: .zero)
        wantsLayer = true
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        // Browser bar with lock + full URL
        let bar = ThemedBox()
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 9
        bar.fill = NSColor.dynamic(light: NSColor(hex: "#F1F3F6"), dark: NSColor(hex: "#2E2E35"))
        bar.translatesAutoresizingMaskIntoConstraints = false
        let lock = makeIconView("lock.fill", pointSize: 11, weight: .medium, tint: Palette.textSecondary)
        let urlLabel = makeLabel(item.url ?? item.plainText, font: Fonts.mono(12, .regular), color: Palette.textSecondary, lines: 1)
        urlLabel.lineBreakMode = .byTruncatingMiddle
        bar.addSubview(lock)
        bar.addSubview(urlLabel)
        stack.addArrangedSubview(bar)
        NSLayoutConstraint.activate([
            lock.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 12),
            lock.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            lock.widthAnchor.constraint(equalToConstant: 12),
            urlLabel.leadingAnchor.constraint(equalTo: lock.trailingAnchor, constant: 8),
            urlLabel.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -12),
            urlLabel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            bar.heightAnchor.constraint(equalToConstant: 34),
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])

        // Hero
        let hero = NSView()
        hero.wantsLayer = true
        hero.layer?.cornerRadius = 14
        hero.layer?.backgroundColor = NSColor(hex: "#2FB4FF").withAlphaComponent(0.10).cgColor
        hero.translatesAutoresizingMaskIntoConstraints = false
        let globe = makeIconView("globe", pointSize: 44, weight: .regular, tint: NSColor(hex: "#2FB4FF").withAlphaComponent(0.85))
        let kicker = makeLabel(L("链接快速查看", "Link preview"), font: Fonts.system(11.5, .semibold), color: NSColor(hex: "#2B7BD6"))
        let titleLabel = makeLabel(item.displayTitle, font: Fonts.system(22, .bold), color: Palette.textPrimary, lines: 0)
        let urlText = item.url ?? item.plainText
        let heroURL = makeLabel(urlText, font: Fonts.system(13, .medium), color: Palette.textSecondary, lines: 0)
        heroURL.isSelectable = true
        hero.addSubview(globe)
        hero.addSubview(kicker)
        hero.addSubview(titleLabel)
        hero.addSubview(heroURL)
        stack.addArrangedSubview(hero)
        NSLayoutConstraint.activate([
            hero.widthAnchor.constraint(equalTo: stack.widthAnchor),
            globe.topAnchor.constraint(equalTo: hero.topAnchor, constant: 18),
            globe.leadingAnchor.constraint(equalTo: hero.leadingAnchor, constant: 22),
            globe.widthAnchor.constraint(equalToConstant: 52),
            globe.heightAnchor.constraint(equalToConstant: 52),
            kicker.topAnchor.constraint(equalTo: globe.bottomAnchor, constant: 14),
            kicker.leadingAnchor.constraint(equalTo: hero.leadingAnchor, constant: 22),
            titleLabel.topAnchor.constraint(equalTo: kicker.bottomAnchor, constant: 6),
            titleLabel.leadingAnchor.constraint(equalTo: hero.leadingAnchor, constant: 22),
            titleLabel.trailingAnchor.constraint(equalTo: hero.trailingAnchor, constant: -22),
            heroURL.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            heroURL.leadingAnchor.constraint(equalTo: hero.leadingAnchor, constant: 22),
            heroURL.trailingAnchor.constraint(equalTo: hero.trailingAnchor, constant: -22),
            heroURL.bottomAnchor.constraint(equalTo: hero.bottomAnchor, constant: -20)
        ])

        let note = makeLabel(L("这里显示的是剪贴时保存的标题与网址；预览不会访问网络，也不会打开外部页面。", "The saved title and URL are shown offline. No page is opened."),
                             font: Fonts.system(12), color: Palette.textTertiary, lines: 0)
        stack.addArrangedSubview(note)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -16)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

private final class QLImagePreviewView: NSView {
    private let imageView = NSImageView()
    private let titleLabel: NSTextField
    private let dimsLabel = makeLabel("", font: Fonts.system(12), color: Palette.textSecondary, lines: 1, alignment: .right)
    private let fallbackLabel = makeLabel(L("图片数据不可用，无法预览", "Image preview unavailable"), font: Fonts.system(13), color: Palette.textSecondary, lines: 1, alignment: .center)

    init(item: ClipItem, store: SQLiteStore) {
        titleLabel = makeLabel(item.displayTitle, font: Fonts.system(13, .semibold), color: Palette.textPrimary, lines: 1)
        super.init(frame: .zero)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.wantsLayer = true
        addSubview(imageView)
        addSubview(titleLabel)
        addSubview(dimsLabel)
        addSubview(fallbackLabel)
        if let size = item.imageSize {
            dimsLabel.stringValue = size.displayText
        }
        if let image = MediaCache.shared.image(for: item, store: store, maxPixel: nil) {
            imageView.image = image
            fallbackLabel.isHidden = true
        } else {
            fallbackLabel.isHidden = false
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let footerH: CGFloat = 30
        let pad: CGFloat = 18
        let captionY = bounds.height - footerH
        imageView.frame = NSRect(x: pad, y: pad, width: bounds.width - pad * 2, height: bounds.height - footerH - pad * 2)
        titleLabel.frame = NSRect(x: pad + 2, y: captionY + 7, width: bounds.width * 0.6, height: 17)
        dimsLabel.frame = NSRect(x: bounds.width / 2, y: captionY + 7, width: bounds.width / 2 - pad - 2, height: 17)
        fallbackLabel.frame = NSRect(x: 0, y: bounds.midY - 10, width: bounds.width, height: 20)
    }
}

private final class QLFileRowView: NSView {
    override var isFlipped: Bool { true }
    let iconView = NSImageView()
    let nameLabel: NSTextField
    let subLabel: NSTextField
    let pathLabel: NSTextField

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.dynamic(light: NSColor(hex: "#F5F6F8"), dark: NSColor(hex: "#2C2C33")).cgColor
    }

    init(file: CapturedFile) {
        let exists = FileManager.default.fileExists(atPath: file.path)
        nameLabel = makeLabel(file.name, font: Fonts.system(14, .semibold), color: Palette.textPrimary, lines: 2)
        let sizeText = file.isDirectory ? L("文件夹 · \(ClipDisplay.fileSizeText(file.sizeBytes))", "Folder · \(ClipDisplay.fileSizeText(file.sizeBytes))") : "\(file.displayType) · \(ClipDisplay.fileSizeText(file.sizeBytes))"
        let subText = exists ? sizeText : L("\(sizeText) · 文件已不存在", "\(sizeText) · File missing")
        subLabel = makeLabel(subText, font: Fonts.system(12), color: exists ? Palette.textSecondary : Palette.warnOrange, lines: 2)
        pathLabel = makeLabel(file.path, font: Fonts.mono(10.5, .regular), color: Palette.textTertiary, lines: 1)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        iconView.image = MediaCache.shared.fileIcon(path: file.path, isDirectory: file.isDirectory)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        pathLabel.lineBreakMode = .byTruncatingMiddle
        addSubview(iconView)
        addSubview(nameLabel)
        addSubview(subLabel)
        addSubview(pathLabel)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        iconView.frame = NSRect(x: 14, y: 15, width: 48, height: 48)
        let textX: CGFloat = 76
        let textW = max(20, bounds.width - textX - 14)
        nameLabel.frame = NSRect(x: textX, y: 11, width: textW, height: 20)
        subLabel.frame = NSRect(x: textX, y: 32, width: textW, height: 18)
        pathLabel.frame = NSRect(x: textX, y: 52, width: textW, height: 14)
    }
}

private final class QLFilePreviewView: NSView {
    private let scroll = NSScrollView()
    private let doc = FlippedView(frame: .zero)
    private var headerLabel: NSTextField?
    private var emptyLabel: NSTextField?
    private var rows: [QLFileRowView] = []

    init(item: ClipItem) {
        super.init(frame: .zero)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.documentView = doc
        addSubview(scroll)

        let files = item.files
        if files.isEmpty {
            let empty = makeLabel(L("文件信息不可用", "File information unavailable"), font: Fonts.system(13), color: Palette.textSecondary, lines: 1)
            doc.addSubview(empty)
            emptyLabel = empty
        } else {
            let header = makeLabel(L("\(files.count) 个文件", "Files: \(files.count)"), font: Fonts.system(12, .semibold), color: Palette.textTertiary, lines: 1)
            doc.addSubview(header)
            headerLabel = header
            for file in files {
                let row = QLFileRowView(file: file)
                doc.addSubview(row)
                rows.append(row)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        updateDocFrame()
    }

    private var contentHeight: CGFloat {
        var h: CGFloat = 18
        if headerLabel != nil { h += 18 + 10 }
        if emptyLabel != nil { h += 18 + 10 }
        if !rows.isEmpty { h += CGFloat(rows.count) * 78 + CGFloat(max(0, rows.count - 1)) * 12 }
        return h + 18
    }

    private func updateDocFrame() {
        let width = max(100, scroll.contentSize.width)
        let height = max(contentHeight, scroll.contentSize.height)
        doc.frame = NSRect(x: 0, y: 0, width: width, height: height)
        var y: CGFloat = 18
        let innerWidth = max(40, width - 44)
        if let headerLabel {
            headerLabel.frame = NSRect(x: 22, y: y, width: innerWidth, height: 18)
            y += 18 + 10
        }
        if let emptyLabel {
            emptyLabel.frame = NSRect(x: 22, y: y, width: innerWidth, height: 18)
            y += 18 + 10
        }
        for row in rows {
            row.frame = NSRect(x: 22, y: y, width: innerWidth, height: 78)
            y += 78 + 12
        }
        doc.layoutSubtreeIfNeeded()
    }
}

// MARK: - Controller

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
        frameView.needsDisplay = true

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
