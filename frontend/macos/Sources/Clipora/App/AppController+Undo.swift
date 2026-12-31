import AppKit
import CliporaCore

extension CliporaAppController {
    // MARK: Delete & undo

    func deleteItem(_ item: ClipItem) {
        let board = shelfController.shelfView.currentBoard
        let visible = shelfController.shelfView.visibleItems
        guard let idx = visible.firstIndex(where: { $0.id == item.id }) else { return }
        let neighbor: String? = (idx + 1 < visible.count) ? visible[idx + 1].id : (idx > 0 ? visible[idx - 1].id : nil)

        // Only one undo window at a time: finalize any previous pending delete immediately.
        finalizePendingUndo()

        do {
            if board.isCustom {
                guard let snapshot = try store.removeItemFromBoard(itemID: item.id, boardID: board.id) else { return }
                updatePreferences { $0.selectedItemID = neighbor }
                shelfController.shelfView.reloadData(preferredSelection: neighbor, persist: false, resetScroll: false)
                if quickLook.isOpen && quickLook.currentItem?.id == item.id { quickLook.dismissForPaste() }
                setUndo(.removed(snapshot))
                toast.show(L("已从「\(board.name)」移除「\(item.displayTitle)」", "Removed “\(item.displayTitle)” from “\(board.name)”"), duration: 7.0, actionLabel: L("撤销", "Undo"), onAction: { [weak self] in
                    self?.performUndo()
                })
            } else {
                guard let snapshot = try store.deleteItem(id: item.id) else { return }
                updatePreferences { $0.selectedItemID = neighbor }
                shelfController.shelfView.reloadData(preferredSelection: neighbor, persist: false, resetScroll: false)
                if quickLook.isOpen && quickLook.currentItem?.id == item.id { quickLook.dismissForPaste() }
                setUndo(.deleted(snapshot))
                toast.show(L("已删除「\(item.displayTitle)」", "Deleted “\(item.displayTitle)”"), duration: 7.0, actionLabel: L("撤销", "Undo"), onAction: { [weak self] in
                    self?.performUndo()
                })
            }
            if preferencesController.isVisible { preferencesController.refreshAll() }
        } catch {
            toast.show(L("删除失败：\(error.localizedDescription)", "Could not delete item. \(error.localizedDescription)"))
            shelfController.shelfView.reloadData(preferredSelection: shelfController.shelfView.selectedID, persist: false, resetScroll: false)
        }
    }

    private func setUndo(_ action: UndoAction) {
        undoTimer?.invalidate()
        undoAction = action
        let timer = Timer(timeInterval: 7.0, repeats: false) { [weak self] _ in
            self?.finalizePendingUndo()
        }
        RunLoop.main.add(timer, forMode: .common)
        undoTimer = timer
    }

    /// Commit a pending delete after the undo window closed (or when a new delete supersedes it).
    private func finalizePendingUndo() {
        undoTimer?.invalidate()
        undoTimer = nil
        guard let action = undoAction else { return }
        undoAction = nil
        if case .deleted(let snapshot) = action {
            try? store.finalizeDelete(snapshot)
        }
    }

    func performUndo() {
        guard let action = undoAction else { return }
        undoTimer?.invalidate()
        undoTimer = nil
        undoAction = nil
        do {
            switch action {
            case .deleted(let snapshot):
                let restored = try store.undoDelete(snapshot)
                reloadPreferencesFromStore()
                let preferred = _preferences.selectedItemID ?? restored.id
                shelfController.shelfView.reloadData(preferredSelection: preferred, persist: true, resetScroll: false)
                toast.show(L("已撤销", "Undone"))
            case .removed(let snapshot):
                let restored = try store.undoRemoveFromBoard(snapshot)
                reloadPreferencesFromStore()
                let preferred = snapshot.wasSelected ? snapshot.itemID : (shelfController.shelfView.selectedID ?? restored.id)
                shelfController.shelfView.reloadData(preferredSelection: preferred, persist: true, resetScroll: false)
                toast.show(L("已撤销", "Undone"))
            }
            if preferencesController.isVisible { preferencesController.refreshAll() }
        } catch {
            toast.show(L("撤销失败：\(error.localizedDescription)", "Could not undo. \(error.localizedDescription)"))
            shelfController.shelfView.reloadData(preferredSelection: shelfController.shelfView.selectedID, persist: false, resetScroll: false)
        }
    }
}
