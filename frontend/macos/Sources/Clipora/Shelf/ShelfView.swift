//
//  ShelfView.swift
//  Clipora
//
//  Content view of the bottom shelf: pinboard tabs (+ add), search box, shortcut warning,
//  horizontally scrolling card rail, empty states and the dynamic hints bar.
//

import AppKit
import CliporaCore

final class ShelfView: NSView, NSTextFieldDelegate {
    weak var app: CliporaAppController?
    weak var windowController: ShelfWindowController?

    private(set) var boards: [Board] = []
    private(set) var visibleItems: [ClipItem] = []
    private(set) var rawBoardItems: [ClipItem] = []
    private(set) var selectedID: String?
    private(set) var query: String = ""
    /// Only cards of this kind are shown; nil shows all.
    private(set) var kindFilter: ClipKind? { didSet { searchBox.kind = kindFilter } }
    var isFiltering: Bool { kindFilter != nil || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    let topBar = NSView()
    private let tabsContainer = NSView()
    var tabViews: [BoardTabView] = []
    private let addBoardButton = NSButton(frame: .zero)
    let searchBox = SearchBoxView(frame: .zero)
    let shortcutWarning = ShortcutWarningBar(frame: .zero)
    let railScroll = RailScrollView(frame: .zero)
    let railView = RailView(frame: .zero)
    let emptyState = EmptyStateView(frame: .zero)
    private lazy var permissionButton = PillButton(title: L("直接粘贴需要授权 ›", "Allow Direct Paste ›"), style: .warningLink,
                                                   target: self, action: #selector(requestPermission))
    @objc private func requestPermission() {
        app?.showAccessibilitySettings(request: true)
    }

    let hintsView = HintsView(frame: .zero)

    private var warningDismissed = false

    // Drag state
    struct DragState {
        var itemID: String
        var originalIndex: Int
        var startPoint: NSPoint
        var grabOffsetX: CGFloat
        var active: Bool
        var targetIndex: Int
        weak var card: CardView?
    }
    var lastClickedID: String?
    var dragState: DragState?
    var suppressClicksUntil: TimeInterval = 0

    var currentBoard: Board {
        let id = app?.preferences.lastBoardID ?? Board.systemID
        return boards.first(where: { $0.id == id }) ?? boards.first ?? Board.system()
    }

    var selectedItem: ClipItem? {
        guard let selectedID else { return nil }
        return visibleItems.first(where: { $0.id == selectedID })
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupSubviews()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupSubviews() {
        // Top bar
        topBar.translatesAutoresizingMaskIntoConstraints = true
        addSubview(topBar)
        tabsContainer.addSubview(addBoardButton)
        topBar.addSubview(tabsContainer)
        addBoardButton.isBordered = false
        addBoardButton.title = "+"
        addBoardButton.font = Fonts.system(20, .regular)
        addBoardButton.contentTintColor = Palette.textPrimary
        addBoardButton.target = self
        addBoardButton.action = #selector(addBoardTapped(_:))
        addBoardButton.refusesFirstResponder = true
        addBoardButton.toolTip = L("创建 Pinboard", "New Pinboard")
        addBoardButton.translatesAutoresizingMaskIntoConstraints = true

        searchBox.onQueryChange = { [weak self] text in
            self?.handleQueryChanged(text)
        }
        searchBox.onClear = { [weak self] in
            self?.clearQueryAndFocus(keepKind: true)
        }
        searchBox.onFilter = { [weak self] in self?.showKindMenu() }
        topBar.addSubview(searchBox)

        addSubview(shortcutWarning)
        shortcutWarning.isHidden = true
        shortcutWarning.onDismiss = { [weak self] in
            self?.warningDismissed = true
            self?.refreshShortcutWarning()
            self?.needsLayout = true
            self?.layoutSubtreeIfNeeded()
        }

        // Rail scroll view
        railScroll.drawsBackground = false
        railScroll.backgroundColor = .clear
        railScroll.hasHorizontalScroller = false
        railScroll.hasVerticalScroller = false
        railScroll.autohidesScrollers = true
        railScroll.borderType = .noBorder
        railScroll.horizontalScrollElasticity = .allowed
        railScroll.verticalScrollElasticity = .none
        railScroll.contentView.postsBoundsChangedNotifications = true
        railScroll.documentView = railView
        addSubview(railScroll)
        NotificationCenter.default.addObserver(self, selector: #selector(railBoundsChanged(_:)),
                                               name: NSView.boundsDidChangeNotification, object: railScroll.contentView)

        // Empty state overlays the rail area
        addSubview(emptyState)
        emptyState.isHidden = true
        emptyState.onAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .clearSearch:
                self.clearQueryAndFocus()
            case .openPreferences:
                self.app?.openPreferences(tab: .general)
            case .backToHistory:
                self.applyBoard(Board.systemID)
            case .none:
                break
            }
        }

        // Hints
        addSubview(hintsView)
        permissionButton.isHidden = true
        addSubview(permissionButton)
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        topBar.frame = NSRect(x: 0, y: 0, width: w, height: 56)

        let searchWidth: CGFloat = 252
        let searchHeight: CGFloat = 32
        searchBox.frame = NSRect(x: w - 24 - searchWidth, y: (56 - searchHeight) / 2, width: searchWidth, height: searchHeight)
        let tabsAvailable = max(120, w - 24 - searchWidth - 20 - 24)
        layoutTabs(availableWidth: tabsAvailable)

        shortcutWarning.frame = NSRect(x: 20, y: 52, width: w - 40, height: 30)

        let hintsHeight: CGFloat = 30
        let railTop: CGFloat = 56 + (shortcutWarning.isHidden ? 2 : 34)
        let railBottom = h - hintsHeight
        let railHeight = max(60, railBottom - railTop)
        railScroll.frame = NSRect(x: 0, y: railTop, width: w, height: railHeight)
        emptyState.frame = NSRect(x: 0, y: railTop, width: w, height: railHeight)
        let inset = permissionButton.isHidden ? 0 : permissionButton.intrinsicContentSize.width + 12
        permissionButton.frame = NSRect(x: 12, y: h - hintsHeight, width: max(0, inset - 12), height: hintsHeight)
        // Reserve the same space on both sides so the hints stay centered next to the permission button.
        hintsView.frame = NSRect(x: inset, y: h - hintsHeight, width: max(0, w - inset * 2), height: hintsHeight)

        railView.areaHeight = railHeight
        railView.cardTop = 4
        railView.cardHeight = max(110, railHeight - 10)
        if railView.frame.size.height != railHeight {
            let width = max(railView.contentWidth, railScroll.contentSize.width)
            railView.frame = NSRect(x: 0, y: 0, width: width, height: railHeight)
            railView.updateVisibleCards()
        }
    }

    private func layoutTabs(availableWidth: CGFloat) {
        for view in tabViews { view.removeFromSuperview() }
        tabViews = []
        let orderedBoards = boards // The system board first, then custom boards by sort order.
        let tabW: CGFloat = 30
        let boardWidths = orderedBoards.map { BoardTabView.width(for: $0) }
        let plusWidth: CGFloat = 28
        let totalTabs = boardWidths.reduce(0, +) + CGFloat(max(0, orderedBoards.count - 1)) * 2
        let total = totalTabs + 2 + plusWidth
        // Center on the whole shelf, shifting left only when the group would reach the search box.
        let inset: CGFloat = 24
        let startX = max(0, min((bounds.width - total) / 2 - inset, availableWidth - total))
        var x = startX
        for (idx, board) in orderedBoards.enumerated() {
            let w = boardWidths[idx]
            if x + w > availableWidth - 4 { break }
            let tab = BoardTabView(board: board, selected: board.id == currentBoard.id)
            tab.frame = NSRect(x: x, y: 0, width: w, height: tabW)
            tab.onClick = { [weak self] in
                self?.applyBoard(board.id)
            }
            tab.onRightClick = { [weak self] event in
                guard let self, let window = self.window else { return }
                let screenPoint = window.convertPoint(toScreen: event.locationInWindow)
                self.app?.showBoardTabContextMenu(board: board, at: screenPoint)
            }
            tabsContainer.addSubview(tab)
            tabViews.append(tab)
            x += w + 2
        }
        addBoardButton.frame = NSRect(x: min(x, availableWidth - plusWidth), y: (56 - 28) / 2, width: plusWidth, height: 28)
        tabsContainer.frame = NSRect(x: inset, y: 0, width: availableWidth, height: 56)
        tabsContainer.layer?.masksToBounds = true
        tabsContainer.wantsLayer = true
        for tab in tabViews {
            tab.frame.origin.y = (56 - tabW) / 2
        }
    }

    // MARK: Data loading

    func prepareForShow() {
        lastClickedID = nil
        query = ""
        kindFilter = nil
        searchBox.setText("")
        warningDismissed = false
        // Always open on the newest card, not where the shelf was left last time.
        reloadData(persist: true, resetScroll: true, forceFirstSelection: true)
        focusSearch()
    }

    func reloadData(preferredSelection: String? = nil, persist: Bool = false, resetScroll: Bool = false, forceFirstSelection: Bool = false) {
        guard let app else { return }
        boards = (try? app.store.boards()) ?? [Board.system()]
        var prefs = app.preferences
        if !boards.contains(where: { $0.id == prefs.lastBoardID }), let first = boards.first {
            app.updatePreferences { $0.lastBoardID = first.id }
            prefs = app.preferences
        }
        let board = currentBoard
        rawBoardItems = (try? app.store.items(inBoard: board.id)) ?? []
        visibleItems = filterItems(rawBoardItems)

        let candidate = forceFirstSelection ? nil : (preferredSelection ?? selectedID ?? prefs.selectedItemID)
        if let candidate, visibleItems.contains(where: { $0.id == candidate }) {
            selectedID = candidate
        } else {
            selectedID = visibleItems.first?.id
        }
        if persist { persistSelectionIfNeeded() }

        let tokens = ClipSearch.tokens(of: query)
        if visibleItems.isEmpty {
            railScroll.isHidden = true
            emptyState.isHidden = false
            configureEmptyState()
            railView.setItems([], selectedID: nil, tokens: tokens, boards: boards, app: app, shelf: self)
        } else {
            emptyState.isHidden = true
            railScroll.isHidden = false
            railView.setItems(visibleItems, selectedID: selectedID, tokens: tokens, boards: boards, app: app, shelf: self)
            if resetScroll {
                scrollToStart()
                layoutSubtreeIfNeeded()
                railView.updateVisibleCards()
            }
            scrollSelectedIntoView(animated: false)
        }
        refreshTabs()
        refreshHints()
        refreshShortcutWarning()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func filterItems(_ all: [ClipItem]) -> [ClipItem] {
        let items = kindFilter.map { kind in all.filter { $0.kind == kind } } ?? all
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return items }
        var pinnedNames: [String: [String]] = [:]
        for board in boards where board.isCustom {
            for id in board.itemIds {
                pinnedNames[id, default: []].append(board.name)
            }
        }
        return ClipSearch.filter(items, query: query, pinnedBoardNames: pinnedNames)
    }

    private func configureEmptyState() {
        let board = currentBoard
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let kind = kindFilter {
            let name = kind.displayName
            emptyState.configure(
                title: trimmed.isEmpty ? L("没有\(name)内容", "No \(name.lowercased()) items") : L("未找到", "No results"),
                message: trimmed.isEmpty
                    ? L("「\(board.name)」里没有这种类型的内容。", "There is nothing of this type in \(board.name).")
                    : L("没有与“\(trimmed)”匹配的\(name)内容。", "No \(name.lowercased()) items match “\(trimmed)”."),
                buttonTitle: L("清除筛选", "Clear filter"),
                action: .clearSearch
            )
        } else if !trimmed.isEmpty {
            emptyState.configure(
                title: L("未找到", "No results"),
                message: L("没有与“\(trimmed)”匹配的剪贴内容。换个更短的关键词，或清除搜索。", "No matches for “\(trimmed)”. Try a shorter search or clear it."),
                buttonTitle: L("清除搜索", "Clear search"),
                action: .clearSearch
            )
        } else if board.isSystem {
            emptyState.configure(
                title: L("历史记录为空", "No history yet"),
                message: L("在任意应用里复制内容后会出现在这里。", "Copy something in any app to see it here."),
                buttonTitle: L("打开偏好设置", "Open Settings"),
                action: .openPreferences
            )
        } else {
            emptyState.configure(
                title: L("记事板是空的", "Empty pinboard"),
                message: L("回到「\(Board.systemName)」，右键任意卡片并选择「钉起来」→「\(board.name)」，就能把它固定到这里。", "In \(Board.systemName), right-click a card and choose Pin to → \(board.name)."),
                buttonTitle: L("返回\(Board.systemName)", "Back to \(Board.systemName)"),
                action: .backToHistory
            )
        }
    }

    func refreshTabs() {
        needsLayout = true
        layoutSubtreeIfNeeded()
        for tab in tabViews {
            tab.isSelectedTab = tab.board.id == currentBoard.id
        }
        // Rebuild tabs only when board list changed.
        let built = tabViews.map(\.board)
        if built != boards || tabViews.count != boards.count {
            layoutTabs(availableWidth: max(120, bounds.width - 24 - 252 - 20 - 24))
        }
        for tab in tabViews {
            tab.isSelectedTab = tab.board.id == currentBoard.id
        }
    }

    func refreshHints() {
        guard let app else { return }
        let prefs = app.preferences
        var segments: [HintSegment] = []
        var flags: [HintSegment] = []
        if currentBoard.isCustom && !isFiltering && visibleItems.count > 1 {
            flags.append(HintSegment(keys: [], text: L("拖动卡片调整顺序", "Drag to reorder"), color: NSColor(hex: "#2F6FDC"), isDragIcon: true))
        }
        if !prefs.directPaste {
            flags.append(HintSegment(keys: ["⌘V"], text: L("直接粘贴已关闭 · 回车复制，再按 ⌘V 粘贴", "Return to copy · ⌘V to paste"), color: Palette.warnOrange))
        }
        permissionButton.isHidden = !prefs.directPaste || app.services.automation.accessibilityStatus == .granted
        needsLayout = true
        if prefs.alwaysPlainText {
            flags.append(HintSegment(keys: [], text: L("始终以纯文本粘贴", "Always paste as plain text"), color: Palette.warnOrange))
        }
        segments.append(contentsOf: flags)
        segments.append(HintSegment(keys: ["←", "→"], text: L("选择", "Select")))
        segments.append(HintSegment(keys: ["↩"], text: L("粘贴", "Paste")))
        segments.append(HintSegment(keys: [L("空格", "Space")], text: L("快速查看", "Quick Look")))
        segments.append(HintSegment(keys: [L("右键", "Right-click")], text: L("钉起来 · 删除", "Pin · Delete")))
        hintsView.segments = segments
    }

    func refreshShortcutWarning() {
        let failure = warningDismissed ? nil : app?.hotkeyFailureMessage
        shortcutWarning.isHidden = failure == nil
        if let failure { shortcutWarning.message = L("呼出快捷键未生效：\(failure)", "Shortcut unavailable: \(failure)") }
    }

    // MARK: Selection / scrolling

    func persistSelectionIfNeeded() {
        guard let app else { return }
        if app.preferences.selectedItemID != selectedID {
            app.updatePreferences { $0.selectedItemID = self.selectedID }
        }
    }

    func selectItem(_ id: String, scroll: Bool = true, persist: Bool = true) {
        guard visibleItems.contains(where: { $0.id == id }) else { return }
        if selectedID != id {
            selectedID = id
            railView.updateSelection(id)
            if persist { persistSelectionIfNeeded() }
        }
        if scroll { scrollSelectedIntoView(animated: false) }
    }

    func moveSelection(by delta: Int, persist: Bool = true) {
        guard !visibleItems.isEmpty else { return }
        let currentIndex = visibleItems.firstIndex(where: { $0.id == selectedID }) ?? (delta > 0 ? -1 : 0)
        let newIndex = clamp(currentIndex + delta, 0, visibleItems.count - 1)
        let id = visibleItems[newIndex].id
        selectItem(id, scroll: true, persist: persist)
    }

    func selectFirst(persist: Bool = true) {
        guard let first = visibleItems.first else { return }
        selectItem(first.id, scroll: true, persist: persist)
    }

    func selectLast(persist: Bool = true) {
        guard let last = visibleItems.last else { return }
        selectItem(last.id, scroll: true, persist: persist)
    }

    func scrollSelectedIntoView(animated: Bool) {
        guard let selectedID, let index = visibleItems.firstIndex(where: { $0.id == selectedID }) else { return }
        let cardLeft = RailView.padding + CGFloat(index) * railView.slot
        let cardRight = cardLeft + CardView.cardWidth
        let clip = railScroll.contentView
        let visible = clip.bounds
        let edge: CGFloat = 34
        var targetX = visible.origin.x
        if cardLeft < visible.minX + edge {
            targetX = max(0, cardLeft - edge - 14)
        } else if cardRight > visible.maxX - edge {
            targetX = cardRight - visible.width + edge + 14
        }
        let maxX = max(0, railView.frame.width - visible.width)
        targetX = clamp(targetX, 0, maxX)
        if abs(targetX - visible.origin.x) > 0.5 {
            if animated {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.16
                    clip.animator().setBoundsOrigin(NSPoint(x: targetX, y: 0))
                } completionHandler: { [weak self] in
                    clip.scroll(to: NSPoint(x: targetX, y: 0))
                    self?.railScroll.reflectScrolledClipView(clip)
                    self?.railView.updateVisibleCards()
                }
            } else {
                clip.scroll(to: NSPoint(x: targetX, y: 0))
                railScroll.reflectScrolledClipView(clip)
                railView.updateVisibleCards()
            }
        }
    }

    func scrollToStart() {
        let clip = railScroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: 0))
        railScroll.reflectScrolledClipView(clip)
    }

    @objc private func railBoundsChanged(_ notification: Notification) {
        railView.updateVisibleCards()
    }

    func focusSearch() {
        guard let window, window.isVisible else { return }
        searchBox.focus()
    }

    // MARK: Query handling

    private func handleQueryChanged(_ text: String) {
        lastClickedID = nil
        guard text != query else { return }
        query = text
        selectedID = nil
        reloadData(preferredSelection: nil, persist: true, resetScroll: true, forceFirstSelection: true)
    }

    func clearQueryAndFocus(keepKind: Bool = false) {
        searchBox.setText("")
        query = ""
        if !keepKind { kindFilter = nil }
        selectedID = nil
        reloadData(preferredSelection: nil, persist: true, resetScroll: true, forceFirstSelection: true)
        focusSearch()
    }

    func filter(by kind: ClipKind?) {
        lastClickedID = nil
        if kind != kindFilter {
            kindFilter = kind
            selectedID = nil
            reloadData(persist: true, resetScroll: true, forceFirstSelection: true)
        }
        focusSearch()
    }

    func makeKindMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ kind: ClipKind?, _ title: String, _ symbol: String) {
            let item = NSMenuItem(title: title, action: #selector(kindChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = kind?.rawValue
            item.image = symbolImage(symbol, pointSize: 13)
            item.state = kind == kindFilter ? .on : .off
            menu.addItem(item)
        }
        add(nil, L("全部类型", "All Types"), "square.grid.2x2")
        menu.addItem(.separator())
        for kind in ClipKind.allCases { add(kind, kind.displayName, CardView.symbolName(for: kind)) }
        return menu
    }

    private func showKindMenu() {
        guard let window else { return }
        let button = searchBox.filterButton
        let corner = button.convert(NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY + 6 : -6), to: nil)
        app?.runMenu(makeKindMenu(), at: window.convertPoint(toScreen: corner), restoreFocus: true)
    }

    @objc private func kindChosen(_ sender: NSMenuItem) {
        filter(by: (sender.representedObject as? String).flatMap(ClipKind.init(rawValue:)))
    }

    /// Clear search without forcing first selection (used when hiding/showing).
    func setQueryProgrammatically(_ text: String) {
        searchBox.setText(text)
        query = text
    }

    // MARK: Board switching

    func applyBoard(_ boardID: String) {
        lastClickedID = nil
        guard boards.contains(where: { $0.id == boardID }) else { return }
        app?.updatePreferences { $0.lastBoardID = boardID }
        setQueryProgrammatically("")
        query = ""
        kindFilter = nil
        selectedID = nil
        // Don't carry the selection over: a pinned card can be very old in the history.
        reloadData(persist: true, resetScroll: true, forceFirstSelection: true)
        focusSearch()
    }

    @objc private func addBoardTapped(_ sender: Any?) {
        app?.openCreatePinboardDialog(pinItemID: nil, shelfAfterCreate: true)
    }

    // MARK: Keyboard helpers used by ShelfWindowController

    func hasMarkedText() -> Bool {
        searchBox.hasMarkedText
    }

    var queryIsEmpty: Bool {
        query.isEmpty
    }
}
