import AppKit
import CliporaCore

extension CliporaAppController {
    // MARK: Delete & undo

    func deleteItem(_ item: ClipItem) { deleteItems([item]) }

    /// Delete cards together: from the open pinboard, or for good when the history is open. One undo restores them all.
    func deleteItems(_ items: [ClipItem]) {
        let shelf = shelfController.shelfView
        let board = shelf.currentBoard
        let visible = shelf.visibleItems
        let ids = Set(items.map(\.id))
        let victims = visible.filter { ids.contains($0.id) }
        guard let first = visible.firstIndex(where: { ids.contains($0.id) }) else { return }
        let neighbor = (visible[first...].first { !ids.contains($0.id) } ?? visible[..<first].last)?.id
        let name = victims.count == 1 ? L("「\(victims[0].displayTitle)」", "“\(victims[0].displayTitle)”")
            : L(" \(victims.count) 项", "\(victims.count) items")

        // Only one undo window at a time: finalize any previous pending delete immediately.
        finalizePendingUndo()

        do {
            let action: UndoAction
            let message: String
            if board.isCustom {
                let snapshots = try store.removeItemsFromBoard(itemIDs: victims.map(\.id), boardID: board.id)
                guard !snapshots.isEmpty else { return }
                action = .removed(snapshots)
                message = L("已从「\(board.name)」移除\(name)", "Removed \(name) from “\(board.name)”")
            } else {
                let snapshots = try store.deleteItems(ids: victims.map(\.id))
                guard !snapshots.isEmpty else { return }
                action = .deleted(snapshots)
                message = L("已删除\(name)", "Deleted \(name)")
            }
            updatePreferences { $0.selectedItemID = neighbor }
            shelf.reloadData(preferredSelection: neighbor, persist: false, resetScroll: false)
            if quickLook.isOpen, let shown = quickLook.currentItem?.id, ids.contains(shown) { quickLook.dismissForPaste() }
            setUndo(action)
            toast.show(message, duration: 7.0, actionLabel: L("撤销", "Undo"), onAction: { [weak self] in
                self?.performUndo()
            })
            if preferencesController.isVisible { preferencesController.refreshAll() }
        } catch {
            toast.show(L("删除失败：\(error.localizedDescription)", "Could not delete item. \(error.localizedDescription)"))
            shelf.reloadData(preferredSelection: shelf.selectedID, persist: false, resetScroll: false)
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
        if case .deleted(let snapshots) = action {
            for snapshot in snapshots { try? store.finalizeDelete(snapshot) }
        }
    }

    func performUndo() {
        guard let action = undoAction else { return }
        undoTimer?.invalidate()
        undoTimer = nil
        undoAction = nil
        do {
            switch action {
            case .deleted(let snapshots):
                let restored = try store.undoDelete(snapshots)
                reloadPreferencesFromStore()
                let preferred = _preferences.selectedItemID ?? restored.first?.id
                shelfController.shelfView.reloadData(preferredSelection: preferred, persist: true, resetScroll: false)
                toast.show(L("已撤销", "Undone"))
            case .removed(let snapshots):
                let restored = try store.undoRemoveFromBoard(snapshots)
                reloadPreferencesFromStore()
                let preferred = snapshots.first(where: \.wasSelected)?.itemID ?? shelfController.shelfView.selectedID ?? restored.first?.id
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
