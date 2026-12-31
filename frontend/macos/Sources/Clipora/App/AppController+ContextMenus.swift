import AppKit
import CliporaCore

/// Small strong holder for an NSMenu delegate (NSMenu.delegate is weak).
final class MenuTracker: NSObject, NSMenuDelegate {
    var onClose: (() -> Void)?
    func menuDidClose(_ menu: NSMenu) {
        onClose?()
    }
}

extension CliporaAppController {
    // MARK: Context menus

    func runMenu(_ menu: NSMenu, at screenPoint: NSPoint, restoreFocus: Bool) {
        let tracker = MenuTracker()
        tracker.onClose = { [weak self] in
            guard let self else { return }
            self.isMenuTracking = false
            if restoreFocus, self.shelfController.isShown, !self.quickLook.isOpen, !self.dialogController.isOpen {
                NSApp.activate(ignoringOtherApps: true)
                self.shelfController.panel.makeKeyAndOrderFront(nil)
                self.shelfController.shelfView.focusSearch()
            }
            self.activeMenuTracker = nil
        }
        activeMenuTracker = tracker
        menu.delegate = tracker
        isMenuTracking = true
        menu.minimumWidth = 216
        let screen = NSScreen.screens.first { NSMouseInRect(screenPoint, $0.frame, false) } ?? shelfController.panel.screen
        let origin = screen.map { Self.menuOrigin(at: screenPoint, height: menu.size.height, bottom: $0.frame.minY, top: $0.visibleFrame.maxY) } ?? screenPoint
        menu.popUp(positioning: nil, at: origin, in: nil)
        // If popUp returned without menuDidClose (rare), clear the flag defensively.
        if isMenuTracking {
            isMenuTracking = false
            activeMenuTracker = nil
            if restoreFocus, shelfController.isShown, !quickLook.isOpen, !dialogController.isOpen {
                shelfController.shelfView.focusSearch()
            }
        }
    }

    /// Top-left corner for a menu opened at `point`: below it, or above it when the menu would not fit.
    /// Left alone, macOS cuts the menu short and makes it scroll. Menus may cover the Dock.
    static func menuOrigin(at point: NSPoint, height: CGFloat, bottom: CGFloat, top: CGFloat) -> NSPoint {
        let lowest = bottom + 5 // macOS keeps menus slightly off the edge.
        guard point.y - height < lowest else { return point }
        return NSPoint(x: point.x, y: min(max(point.y, lowest) + height, top))
    }

    func makeCardMenu(for item: ClipItem) -> NSMenu {
        let target = shelfController.pasteTarget?.info
        let targetName = target?.name ?? L("原应用", "Previous App")
        let menu = NSMenu()
        menu.autoenablesItems = false

        let pasteItem = NSMenuItem(title: L("粘贴到 \(targetName)", "Paste into \(targetName)"), action: #selector(menuPaste(_:)), keyEquivalent: "\r")
        pasteItem.keyEquivalentModifierMask = []
        pasteItem.target = self
        pasteItem.representedObject = item.id
        menu.addItem(pasteItem)

        let plainItem = NSMenuItem(title: L("粘贴为纯文本", "Paste as Plain Text"), action: #selector(menuPastePlain(_:)), keyEquivalent: "")
        plainItem.target = self
        plainItem.representedObject = item.id
        menu.addItem(plainItem)
        menu.addItem(.separator())

        let copyItem = NSMenuItem(title: L("复制", "Copy"), action: #selector(menuCopy(_:)), keyEquivalent: "c")
        copyItem.keyEquivalentModifierMask = [.command]
        copyItem.target = self
        copyItem.representedObject = item.id
        menu.addItem(copyItem)

        // Pin submenu: custom boards with checkmarks + create
        let pinMenu = NSMenu()
        pinMenu.autoenablesItems = false
        let boards = (try? store.boards()) ?? []
        let customBoards = boards.filter { $0.isCustom }
        let pinned = Set(item.pinnedBoardIDs)
        for board in customBoards {
            let boardItem = NSMenuItem(title: board.name, action: #selector(menuTogglePin(_:)), keyEquivalent: "")
            boardItem.target = self
            boardItem.representedObject = "\(item.id)|\(board.id)"
            boardItem.state = pinned.contains(board.id) ? .on : .off
            pinMenu.addItem(boardItem)
        }
        if !customBoards.isEmpty { pinMenu.addItem(.separator()) }
        let createPin = NSMenuItem(title: L("创建 Pinboard…", "New Pinboard…"), action: #selector(menuCreatePinboard(_:)), keyEquivalent: "")
        createPin.target = self
        createPin.representedObject = item.id
        pinMenu.addItem(createPin)

        let pinParent = NSMenuItem(title: L("钉起来", "Pin to"), action: nil, keyEquivalent: "")
        pinParent.submenu = pinMenu
        menu.addItem(pinParent)

        if !pinned.isEmpty {
            let unpinAll = NSMenuItem(title: L("取消钉起", "Unpin"), action: #selector(menuUnpinAll(_:)), keyEquivalent: "")
            unpinAll.target = self
            unpinAll.representedObject = item.id
            menu.addItem(unpinAll)
        }
        menu.addItem(.separator())

        let quickLookItem = NSMenuItem(title: L("快速查看", "Quick Look"), action: #selector(menuQuickLook(_:)), keyEquivalent: " ")
        quickLookItem.keyEquivalentModifierMask = []
        quickLookItem.target = self
        quickLookItem.representedObject = item.id
        menu.addItem(quickLookItem)

        let delete = NSMenuItem(title: L("删除", "Delete"), action: #selector(menuDelete(_:)), keyEquivalent: "\u{8}")
        delete.keyEquivalentModifierMask = []
        delete.target = self
        delete.representedObject = item.id
        menu.addItem(delete)

        return menu
    }

    /// Menu for several selected cards.
    func makeSelectionMenu(count: Int) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let delete = NSMenuItem(title: L("删除 \(count) 项", "Delete \(count) Items"), action: #selector(menuDeleteSelection(_:)), keyEquivalent: "\u{8}")
        delete.keyEquivalentModifierMask = []
        delete.target = self
        menu.addItem(delete)
        return menu
    }

    @objc private func menuDeleteSelection(_ sender: NSMenuItem) {
        deleteItems(shelfController.shelfView.selectedItems)
    }

    func showCardContextMenu(for item: ClipItem, at screenPoint: NSPoint) {
        let menu = makeCardMenu(for: item)
        runMenu(menu, at: screenPoint, restoreFocus: true)
    }

    func makeBoardTabMenu(for board: Board) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let rename = NSMenuItem(title: L("重命名「\(board.name)」…", "Rename “\(board.name)”…"), action: #selector(menuRenameBoard(_:)), keyEquivalent: "")
        rename.target = self
        rename.representedObject = board.id
        menu.addItem(rename)
        menu.addItem(.separator())
        let delete = NSMenuItem(title: L("删除 Pinboard", "Delete Pinboard"), action: #selector(menuDeleteBoard(_:)), keyEquivalent: "")
        delete.target = self
        delete.representedObject = board.id
        menu.addItem(delete)
        return menu
    }

    func showBoardTabContextMenu(board: Board, at screenPoint: NSPoint) {
        guard board.isCustom else { return }
        let menu = makeBoardTabMenu(for: board)
        runMenu(menu, at: screenPoint, restoreFocus: true)
    }

    private func menuItem(id: String) -> ClipItem? {
        if let item = shelfController.shelfView.visibleItems.first(where: { $0.id == id }) { return item }
        return try? store.item(id: id)
    }

    @objc private func menuPaste(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let item = menuItem(id: id) else { return }
        paste(item: item, plain: false)
    }

    @objc private func menuPastePlain(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let item = menuItem(id: id) else { return }
        paste(item: item, plain: true)
    }

    @objc private func menuCopy(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let item = menuItem(id: id) else { return }
        copy(item: item)
    }

    @objc private func menuTogglePin(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? String else { return }
        let parts = payload.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        let itemID = parts[0]
        let boardID = parts[1]
        guard let board = try? store.board(id: boardID), board.isCustom else { return }
        do {
            let isPinned = ((try? store.pinnedBoardIDs(forItem: itemID)) ?? []).contains(boardID)
            if isPinned {
                _ = try store.unpin(itemID: itemID, fromBoard: boardID)
                toast.show(L("已从「\(board.name)」取消钉起", "Unpinned from “\(board.name)”"))
            } else {
                _ = try store.pin(itemID: itemID, toBoard: boardID)
                toast.show(L("已钉到「\(board.name)」", "Pinned to “\(board.name)”"))
            }
            shelfController.shelfView.reloadData(preferredSelection: shelfController.shelfView.selectedID, persist: false, resetScroll: false)
            if preferencesController.isVisible { preferencesController.refreshAll() }
        } catch {
            toast.show(L("操作失败：\(error.localizedDescription)", "Operation failed. \(error.localizedDescription)"))
        }
    }

    @objc private func menuUnpinAll(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let item = menuItem(id: id) else { return }
        do {
            _ = try store.unpinAll(itemID: id)
            toast.show(L("已取消「\(item.displayTitle)」的全部钉起", "Unpinned “\(item.displayTitle)” from all boards"))
            shelfController.shelfView.reloadData(preferredSelection: shelfController.shelfView.selectedID, persist: false, resetScroll: false)
            if preferencesController.isVisible { preferencesController.refreshAll() }
        } catch {
            toast.show(L("操作失败：\(error.localizedDescription)", "Operation failed. \(error.localizedDescription)"))
        }
    }

    @objc private func menuCreatePinboard(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        DispatchQueue.main.async { [weak self] in
            self?.openCreatePinboardDialog(pinItemID: id, shelfAfterCreate: true)
        }
    }

    @objc private func menuQuickLook(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        openQuickLook(for: id)
    }

    @objc private func menuDelete(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let item = menuItem(id: id) else { return }
        deleteItem(item)
    }

    @objc private func menuRenameBoard(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let board = try? store.board(id: id), board.isCustom else { return }
        DispatchQueue.main.async { [weak self] in
            self?.openRenamePinboardDialog(board: board)
        }
    }

    @objc private func menuDeleteBoard(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let board = try? store.board(id: id), board.isCustom else { return }
        DispatchQueue.main.async { [weak self] in
            self?.confirmDeleteBoard(board: board)
        }
    }
}
