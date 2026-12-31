import AppKit
import CliporaCore

extension ShelfView {
    // MARK: Card mouse handling

    func canDragNow() -> Bool {
        guard let app else { return false }
        let board = currentBoard
        return board.isCustom && !isFiltering
            && visibleItems.count > 1 && !app.quickLook.isOpen && !app.dialogController.isOpen
            && !app.isPrefsVisible
    }

    func cardMouseDown(_ card: CardView, event: NSEvent) {
        guard let app, let item = card.item else { return }
        if ProcessInfo.processInfo.systemUptime < suppressClicksUntil { return }
        searchBox.releaseCursor()
        searchBox.focus()
        let flags = event.modifierFlags.intersection([.command, .shift])
        if !flags.isEmpty {
            lastClickedID = nil
            dragState = nil
            if flags.contains(.shift) { extendSelection(to: item.id) } else { toggleSelection(item.id) }
            return
        }
        // AppKit counts clicks across adjacent cards. Only a pair on the same
        // card during this invocation commits a paste. A single click only selects.
        let activate = event.clickCount == 2 && lastClickedID == item.id
        lastClickedID = activate ? nil : item.id
        selectItem(item.id, scroll: false)
        if activate {
            dragState = nil
            app.paste(item: item, plain: false)
            return
        }
        if canDragNow(), let index = visibleItems.firstIndex(where: { $0.id == item.id }) {
            let p = railView.convert(event.locationInWindow, from: nil)
            dragState = DragState(itemID: item.id,
                                  originalIndex: index,
                                  startPoint: p,
                                  grabOffsetX: p.x - card.frame.minX,
                                  active: false,
                                  targetIndex: index,
                                  card: card)
        } else {
            dragState = nil
        }
    }

    func cardMouseDragged(_ card: CardView, event: NSEvent) {
        guard var state = dragState, state.itemID == card.item?.id else { return }
        let p = railView.convert(event.locationInWindow, from: nil)
        if !state.active {
            if hypot(p.x - state.startPoint.x, p.y - state.startPoint.y) < 7 { return }
            guard canDragNow() else { dragState = nil; return }
            lastClickedID = nil
            state.active = true
            dragState = state
            card.layer?.zPosition = 20
            card.layer?.shadowOpacity = 0.34
            card.layer?.shadowRadius = 18
            NSCursor.closedHand.set()
        }
        let count = visibleItems.count
        let target = clamp(Int(round((p.x - RailView.padding - CardView.cardWidth / 2) / railView.slot)), 0, max(0, count - 1))
        state.targetIndex = target
        dragState = state
        let width = card.frame.width
        let height = card.frame.height
        let minX: CGFloat = 6
        let maxX = max(minX, railView.frame.width - width - 6)
        let x = clamp(p.x - state.grabOffsetX, minX, maxX)
        card.frame = NSRect(x: x, y: max(0, railView.cardTop - 3), width: width, height: height)
        railView.insertionX = RailView.padding + CGFloat(target) * railView.slot - RailView.gap / 2 + (target == 0 ? 0 : 0)
    }

    func cardMouseUp(_ card: CardView, event: NSEvent) {
        guard let state = dragState else {
            focusSearch()
            return
        }
        dragState = nil
        railView.insertionX = nil
        card.layer?.zPosition = 0
        card.applyShadow()
        NSCursor.arrow.set()

        guard state.active, let app else {
            railView.resetCardFrames()
            focusSearch()
            return
        }
        suppressClicksUntil = ProcessInfo.processInfo.systemUptime + 0.25
        let order = visibleItems.map(\.id)
        guard let fromIndex = order.firstIndex(of: state.itemID) else {
            railView.resetCardFrames()
            focusSearch()
            return
        }
        var newOrder = order
        newOrder.remove(at: fromIndex)
        let target = clamp(state.targetIndex, 0, newOrder.count)
        newOrder.insert(state.itemID, at: target)
        let board = currentBoard
        if newOrder != order && board.isCustom {
            do {
                _ = try app.store.reorderItems(inBoard: board.id, orderedItemIDs: newOrder)
                reloadData(preferredSelection: state.itemID, persist: true, resetScroll: false)
                app.toast.show(L("已调整「\(board.name)」中的顺序", "Reordered “\(board.name)”"))
            } catch {
                app.toast.show(error.localizedDescription)
                reloadData(preferredSelection: state.itemID, persist: false, resetScroll: false)
            }
        } else {
            railView.resetCardFrames()
            railView.updateVisibleCards()
        }
        focusSearch()
    }

    func cardRightMouseDown(_ card: CardView, event: NSEvent) {
        guard let app, let item = card.item, let window = self.window else { return }
        let screenPoint = window.convertPoint(toScreen: event.locationInWindow)
        if multiSelection.contains(item.id) {
            app.runMenu(app.makeSelectionMenu(count: multiSelection.count), at: screenPoint, restoreFocus: true)
            return
        }
        selectItem(item.id, scroll: false)
        app.showCardContextMenu(for: item, at: screenPoint)
    }
}
