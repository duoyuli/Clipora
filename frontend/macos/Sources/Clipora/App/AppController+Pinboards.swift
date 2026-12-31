import AppKit
import CliporaCore

extension CliporaAppController {
    // MARK: Pinboard dialogs

    func openCreatePinboardDialog(pinItemID: String?, shelfAfterCreate: Bool) {
        let customCount = ((try? store.boards()) ?? []).filter { !$0.isSystem }.count
        let defaultColor = BoardColors.palette[customCount % BoardColors.palette.count].hex
        dialogController.presentPinboard(
            isRename: false,
            title: L("创建 Pinboard", "New Pinboard"),
            subtitle: L("给记事板起个名字，再选一个颜色。创建后右键卡片就能「钉起来」。", "Choose a name and color. Right-click a card to pin it here."),
            initialName: "",
            initialColorHex: defaultColor,
            confirmLabel: L("创建", "Create")
        ) { [weak self] rawName, colorHex in
            guard let self else { return nil }
            do {
                let board = try self.store.createBoard(name: rawName, colorHex: colorHex)
                if let pinItemID {
                    _ = try self.store.pin(itemID: pinItemID, toBoard: board.id)
                }
                self.updatePreferences {
                    $0.lastBoardID = board.id
                    if let pinItemID { $0.selectedItemID = pinItemID }
                }
                // Refresh the shelf's cached board list before switching, otherwise a newly
                // created board is not in `shelfView.boards` yet and `applyBoard` would ignore it
                // (tab bar / visible cards would stay on the previous board until a later reload).
                self.shelfController.shelfView.reloadData(preferredSelection: pinItemID, persist: false, resetScroll: true)
                self.shelfController.shelfView.applyBoard(board.id)
                self.toast.show(pinItemID != nil ? L("已创建并钉到「\(board.name)」", "Created “\(board.name)” and pinned the card") : L("已创建 Pinboard「\(board.name)」", "Created “\(board.name)”"))
                if self.preferencesController.isVisible { self.preferencesController.refreshAll() }
                return nil
            } catch let error as StoreError {
                return error.message
            } catch {
                return error.localizedDescription
            }
        }
    }

    func openRenamePinboardDialog(board: Board) {
        let customCount = ((try? store.boards()) ?? []).filter { !$0.isSystem }.count
        let initialColor = BoardColors.isValidHex(board.colorHex) ? board.colorHex : BoardColors.palette[customCount % BoardColors.palette.count].hex
        dialogController.presentPinboard(
            isRename: true,
            title: L("重命名 Pinboard", "Rename Pinboard"),
            subtitle: L("新的名字会立即显示在标签栏，也可以同时换一个颜色。", "Change the name or color shown in the tab bar."),
            initialName: board.name,
            initialColorHex: initialColor,
            confirmLabel: L("保存", "Save")
        ) { [weak self] rawName, colorHex in
            guard let self else { return nil }
            do {
                let updated = try self.store.updateBoard(id: board.id, name: rawName, colorHex: colorHex)
                self.shelfController.shelfView.reloadData(preferredSelection: self.shelfController.shelfView.selectedID, persist: false, resetScroll: false)
                self.toast.show(L("已重命名为「\(updated.name)」", "Renamed to “\(updated.name)”"))
                if self.preferencesController.isVisible { self.preferencesController.refreshAll() }
                return nil
            } catch let error as StoreError {
                return error.message
            } catch {
                return error.localizedDescription
            }
        }
    }

    @discardableResult
    func deleteBoard(_ board: Board) throws -> BoardDeletionResult {
        let wasOpen = _preferences.lastBoardID == board.id
        let result = try store.deleteBoard(id: board.id)
        reloadPreferencesFromStore()
        // Deleting the open board switches to the history, which starts at the newest card.
        shelfController.shelfView.reloadData(persist: true, resetScroll: true, forceFirstSelection: wasOpen)
        return result
    }

    func confirmDeleteBoard(board: Board) {
        dialogController.presentConfirm(
            title: L("删除 Pinboard「\(board.name)」？", "Delete “\(board.name)”?"),
            message: L("删除后，这个记事板里的卡片会取消钉起并回到「\(Board.systemName)」，历史卡片本身不会被删除。", "Cards will be unpinned from this board and kept in \(Board.systemName)."),
            confirmLabel: L("删除 Pinboard", "Delete Pinboard"),
            danger: true,
            onConfirm: { [weak self] in
                guard let self else { return }
                do {
                    let result = try self.deleteBoard(board)
                    self.toast.show(L("已删除 Pinboard「\(result.boardName)」", "Deleted “\(result.boardName)”"))
                    if self.preferencesController.isVisible { self.preferencesController.refreshAll() }
                } catch {
                    self.toast.show(L("删除 Pinboard 失败：\(error.localizedDescription)", "Could not delete pinboard. \(error.localizedDescription)"))
                }
            },
            onCancel: nil
        )
    }
}
