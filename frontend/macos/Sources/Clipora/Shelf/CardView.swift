//
//  CardView.swift
//  Clipora
//
//  Lightweight card for all five clip kinds. The static content is drawn by CardFace into one
//  bitmap; this view adds the thumbnail, selection ring, shadow and mouse events.
//

import AppKit
import CliporaCore
import IOSurface

// MARK: - CardView

/// One card is a single pre-rendered texture (`CardFace`) plus an optional thumbnail layer. There are
/// no label or icon subviews and no masks, so moving a card costs the main thread nothing.
final class CardView: NSView {
    static let cardWidth: CGFloat = 240

    private(set) var item: ClipItem?
    var itemIndex = 0
    private(set) var tokens: [String] = []
    var onMouseDown: ((NSEvent) -> Void)?
    var onMouseDragged: ((NSEvent) -> Void)?
    var onMouseUp: ((NSEvent) -> Void)?
    var onRightMouseDown: ((NSEvent) -> Void)?

    private weak var app: CliporaAppController?
    private let imageLayer = CALayer()
    private var face: IOSurface?
    private var timeText = ""
    private var imageUnavailable = false
    private var faceJob: Operation?
    private var imageJob: Operation?

    var hasFace: Bool { face != nil }

    var isSelectedCard: Bool = false {
        didSet { if oldValue != isSelectedCard { applySelection() } }
    }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.cornerRadius = CardFace.cornerRadius
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.borderColor = Palette.blue.cgColor
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(imageLayer)
        applyGeometry()
        applySelection()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        layer?.contents = face
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        guard changed else { return }
        applyGeometry()
        if item != nil { renderFaceNow() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if face != nil { renderFaceNow() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let face, face.width != Int((bounds.width * scale).rounded()) { renderFaceNow() }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    private func applyGeometry() {
        // An explicit path spares the window server from deriving the shadow from pixels every frame.
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: CardFace.cornerRadius,
                                   cornerHeight: CardFace.cornerRadius, transform: nil)
        imageLayer.frame = CardFace.bodyRect(for: bounds.size)
    }

    private func applySelection() {
        layer?.borderWidth = isSelectedCard ? 2.5 : 0
        applyShadow()
    }

    func applyShadow() {
        layer?.shadowOpacity = isSelectedCard ? 0.30 : 0.15
        layer?.shadowRadius = isSelectedCard ? 13 : 8
        layer?.shadowOffset = CGSize(width: 0, height: isSelectedCard ? -6 : -4)
    }

    // MARK: Content

    /// Binds an item and starts preparing its face in the background. Call `renderFaceNow()` when
    /// the card is already on screen and must not appear blank.
    func configure(item: ClipItem, index: Int, selected: Bool, tokens: [String], app: CliporaAppController) {
        self.item = item
        self.tokens = tokens
        self.app = app
        timeText = CardFace.timeText(for: item)
        isSelectedCard = selected
        itemIndex = index
        if item.isPinned {
            addToolTip(NSRect(x: bounds.width - 27, y: 8, width: 19, height: 19), owner: L("已钉起", "Pinned") as NSString, userData: nil)
        }
        isHidden = false
        if item.kind == .image {
            imageJob = MediaCache.shared.cardImage(item, store: app.store) { [weak self] image in
                guard let self, self.item?.id == item.id else { return }
                self.imageLayer.contents = image
                self.imageUnavailable = image == nil
                if image == nil, self.face != nil { self.renderFaceInBackground() }
            }
        }
        renderFaceInBackground()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        faceJob?.cancel()
        imageJob?.cancel()
        faceJob = nil
        imageJob = nil
        if item?.isPinned == true { removeAllToolTips() }
        item = nil
        imageUnavailable = false
        imageLayer.contents = nil
        show(nil)
        isHidden = true
    }

    func refreshTime() {
        guard let item else { return }
        let text = CardFace.timeText(for: item)
        guard text != timeText else { return }
        timeText = text
        renderFaceInBackground()
    }

    private func makeFace() -> CardFace? {
        guard let item, let app, bounds.width > 0, bounds.height > 0 else { return nil }
        return CardFace(item: item, tokens: tokens, timeText: timeText, size: bounds.size, scale: scale,
                        appearance: effectiveAppearance, imageUnavailable: imageUnavailable, store: app.store)
    }

    func renderFaceNow() {
        guard let request = makeFace() else { return }
        let result = request.render(cachedOnly: true)
        show(result.texture)
        if result.complete { faceJob?.cancel() } else { renderFaceInBackground() }
    }

    private func renderFaceInBackground() {
        faceJob?.cancel()
        guard let request = makeFace() else { return }
        faceJob = MediaCache.shared.renderFace(request) { [weak self] texture in
            self?.show(texture)
        }
    }

    private func show(_ texture: IOSurface?) {
        face = texture
        layer?.contents = texture
    }

    static func symbolName(for kind: ClipKind) -> String {
        switch kind {
        case .link: return "link"
        case .text: return "text.alignleft"
        case .image: return "photo"
        case .richText: return "textformat"
        case .file: return "doc"
        }
    }

    // MARK: Accessibility (the face is a bitmap, so expose its text here)

    override func isAccessibilityElement() -> Bool { item != nil }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? {
        guard let item else { return nil }
        let body = item.kind == .image ? "" : item.kind == .text ? item.previewText : item.displayTitle
        return [item.kind.displayName, body, timeText, ClipDisplay.footerText(for: item)]
            .filter { !$0.isEmpty }.joined(separator: L("，", ", "))
    }
    override func accessibilityValue() -> Any? { accessibilityLabel() }

    // MARK: Mouse events (all clicks land here via hitTest)

    override func mouseDown(with event: NSEvent) { onMouseDown?(event) }
    override func mouseDragged(with event: NSEvent) { onMouseDragged?(event) }
    override func mouseUp(with event: NSEvent) { onMouseUp?(event) }
    override func rightMouseDown(with event: NSEvent) { onRightMouseDown?(event) }
}
