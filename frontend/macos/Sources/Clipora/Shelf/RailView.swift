//
//  RailView.swift
//  Clipora
//
//  Horizontal virtualized card rail (document view of the shelf's scroll view).
//  Creates/recycles CardView instances for the visible range, draws the drag insertion
//  indicator and forwards card mouse events to the shelf.
//

import AppKit
import CliporaCore

/// Landing marker shown while a card is dragged. A small view of its own, so the (very wide) rail
/// needs no backing store.
private final class InsertionMarkerView: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Palette.blue.setFill()
        let bar = NSRect(x: bounds.midX - 2, y: 6, width: 4, height: max(10, bounds.height - 12))
        NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
        NSBezierPath(ovalIn: NSRect(x: bounds.midX - 5, y: bar.minY - 6, width: 10, height: 10)).fill()
        NSBezierPath(ovalIn: NSRect(x: bounds.midX - 5, y: bar.maxY - 4, width: 10, height: 10)).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class RailView: NSView {
    static let cardWidth: CGFloat = CardView.cardWidth
    static let gap: CGFloat = 14
    static let padding: CGFloat = 24

    override var isFlipped: Bool { true }

    private(set) var items: [ClipItem] = []
    private(set) var selectedID: String?
    private var multiSelection: Set<String> = []
    private func isSelected(_ id: String) -> Bool { id == selectedID || multiSelection.contains(id) }
    private var tokens: [String] = []
    weak var app: CliporaAppController?
    weak var shelf: ShelfView?

    var areaHeight: CGFloat = 200
    var cardTop: CGFloat = 4
    var cardHeight: CGFloat = 192

    /// Insertion indicator x-coordinate while dragging (document coordinates); nil when idle.
    var insertionX: CGFloat? {
        didSet {
            insertionMarker.isHidden = insertionX == nil
            if let x = insertionX {
                insertionMarker.frame = NSRect(x: x - 5, y: cardTop, width: 10, height: cardHeight)
            }
        }
    }
    private let insertionMarker = InsertionMarkerView()

    /// Cards prepared beyond each edge of the viewport; enough for a face to finish rendering
    /// in the background before a fast fling reveals it.
    private static let overscan = 3

    private var visibleCards: [String: CardView] = [:]
    private var reusePool: [CardView] = []

    private var indices = [String: Int]()
    private var renderedRange: Range<Int>?
    private var renderedHeight: CGFloat = 0
    private var clock: Timer?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        clock?.invalidate()
        guard window != nil else { return }
        clock = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            guard let self, self.window?.isVisible == true else { return }
            for card in self.visibleCards.values { card.refreshTime() }
        }
    }

    deinit { clock?.invalidate() }

    var slot: CGFloat { Self.cardWidth + Self.gap }

    var contentWidth: CGFloat {
        let count = items.count
        guard count > 0 else { return 0 }
        return Self.padding * 2 + CGFloat(count) * Self.cardWidth + CGFloat(count - 1) * Self.gap
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layerContentsRedrawPolicy = .never
        insertionMarker.isHidden = true
        addSubview(insertionMarker)
    }

    // The rail has no content of its own.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}

    required init?(coder: NSCoder) { fatalError() }

    func cardFrame(at index: Int) -> NSRect {
        NSRect(x: Self.padding + CGFloat(index) * slot, y: cardTop, width: Self.cardWidth, height: cardHeight)
    }

    func setItems(_ newItems: [ClipItem],
                  selectedID: String?,
                  multiSelection: Set<String> = [],
                  tokens: [String],
                  boards: [Board],
                  app: CliporaAppController,
                  shelf: ShelfView) {
        self.app = app
        self.shelf = shelf
        renderedRange = nil
        indices = Dictionary(uniqueKeysWithValues: newItems.enumerated().map { ($0.element.id, $0.offset) })
        self.items = newItems
        self.selectedID = selectedID
        self.multiSelection = multiSelection
        self.tokens = tokens

        // Cards whose content is unchanged keep their rendered face; only the rest are rebuilt.
        for (id, view) in visibleCards {
            if let index = indices[id], items[index] == view.item, view.tokens == tokens {
                view.itemIndex = index
                view.isSelectedCard = isSelected(id)
                view.frame = cardFrame(at: index)
            } else {
                recycle(view, id: id)
            }
        }

        let docWidth = max(contentWidth, 1)
        let scrollWidth = shelf.railScroll.contentSize.width
        let width = max(docWidth, scrollWidth)
        if frame.size != NSSize(width: width, height: areaHeight) || frame.origin != .zero {
            frame = NSRect(x: 0, y: 0, width: width, height: areaHeight)
        }
        updateVisibleCards()
    }

    func updateSelection(_ newSelectedID: String?, multiSelection newMultiSelection: Set<String> = []) {
        guard selectedID != newSelectedID || multiSelection != newMultiSelection else { return }
        renderedRange = nil
        selectedID = newSelectedID
        multiSelection = newMultiSelection
        for (id, view) in visibleCards {
            view.isSelectedCard = isSelected(id)
        }
    }

    /// Re-layout all visible cards (geometry or item frames changed, e.g. after drag end).
    func resetCardFrames() {
        for (id, view) in visibleCards {
            if let index = indices[id] {
                view.frame = cardFrame(at: index)
            }
        }
    }

    override func layout() {
        super.layout()
        updateVisibleCards()
    }

    func updateVisibleCards() {
        guard let app, let clip = enclosingScrollView?.contentView, !clip.bounds.isEmpty else { return }
        // The clip bounds remain viewport-sized while the panel is hidden.
        let visible = clip.bounds
        // A constant card count means one card leaves exactly when another enters.
        let leading = Int(floor((visible.minX - Self.padding) / slot)) - Self.overscan
        let count = Int(ceil(visible.width / slot)) + 1 + Self.overscan * 2
        let first = clamp(leading, 0, items.count)
        let range = first..<clamp(leading + count, first, items.count)
        defer { renderExposedCards(in: visible) }
        guard renderedRange != range || renderedHeight != cardHeight else { return }
        renderedRange = range
        renderedHeight = cardHeight
        for (id, view) in visibleCards where id != selectedID && !range.contains(view.itemIndex) {
            recycle(view, id: id)
        }
        func materialize(_ index: Int) {
            let item = items[index]
            let frame = cardFrame(at: index)
            if let existing = visibleCards[item.id] {
                if existing.frame.size != frame.size { existing.frame = frame }
                return
            }
            let view: CardView
            if let reused = reusePool.popLast() {
                view = reused
                view.frame = frame
            } else {
                view = CardView(frame: frame)
                wire(view)
            }
            visibleCards[item.id] = view
            if view.superview == nil { addSubview(view) }
            view.configure(item: item, index: index, selected: isSelected(item.id), tokens: tokens, app: app)
        }
        for index in range { materialize(index) }
        if let selectedID, let selected = indices[selectedID], !range.contains(selected) { materialize(selected) }
        trimPool()
    }

    /// Normally a no-op: faces are ready before a card is exposed. Jumps (opening the shelf, ⌘↓,
    /// search) draw synchronously instead of flashing blank cards.
    private func renderExposedCards(in visible: NSRect) {
        for card in visibleCards.values where !card.hasFace && card.frame.maxX > visible.minX && card.frame.minX < visible.maxX {
            card.renderFaceNow()
        }
    }

    /// Recycled cards stay hidden in the hierarchy; adding and removing views is far more expensive.
    private func recycle(_ view: CardView, id: String) {
        visibleCards.removeValue(forKey: id)
        view.prepareForReuse()
        reusePool.append(view)
    }

    private func wire(_ card: CardView) {
        card.onMouseDown = { [weak self, weak card] event in
            guard let self, let card else { return }
            self.shelf?.cardMouseDown(card, event: event)
        }
        card.onMouseDragged = { [weak self, weak card] event in
            guard let self, let card else { return }
            self.shelf?.cardMouseDragged(card, event: event)
        }
        card.onMouseUp = { [weak self, weak card] event in
            guard let self, let card else { return }
            self.shelf?.cardMouseUp(card, event: event)
        }
        card.onRightMouseDown = { [weak self, weak card] event in
            guard let self, let card else { return }
            self.shelf?.cardRightMouseDown(card, event: event)
        }
    }

    private func trimPool() {
        while reusePool.count > 10 {
            let view = reusePool.removeFirst()
            view.removeFromSuperview()
        }
    }

    func cardView(for itemID: String) -> CardView? {
        visibleCards[itemID]
    }

    func itemIndex(for itemID: String) -> Int? {
        indices[itemID]
    }
}
