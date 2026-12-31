import AppKit
import CliporaCore

extension CliporaAppController {
    // MARK: Paste / copy

    func paste(item: ClipItem, plain: Bool) {
        guard pendingPaste == nil || shelfController.isShown else { return }
        let prefs = _preferences
        let plainRequested = plain || prefs.alwaysPlainText
        let mode: PasteMode = (plainRequested && item.kind != .image) ? .plainText : .original
        let payload = store.attachmentData(for: item)
        cancelPendingPaste()
        let origin = shelfController.pasteTarget

        // Close quick look + shelf immediately (before activating the target app).
        quickLook.dismissForPaste()
        if shelfController.isShown { shelfController.hide(reactivate: false) }

        let write = services.pasteboard.write(item: item, payloadData: payload, mode: mode)
        var notices = write.notices
        if item.kind == .image && plainRequested {
            let notice = L("图片无纯文本形式，已复制原图", "Images have no plain text. Original copied.")
            if !notices.contains(notice) { notices.append(notice) }
        }

        guard write.didWrite else {
            let text = notices.isEmpty ? L("无法复制该内容", "Could not copy this item") : notices.joined(separator: "\n")
            toast.show(text, duration: 4.6)
            return
        }

        updatePreferences { $0.selectedItemID = item.id }

        let restored = origin?.restore(using: services.automation) == true
        if let issue = pastePermissionIssue {
            showCopyFallback(issue, notices: notices, settings: prefs.directPaste)
        } else if restored, let origin {
            pendingPaste = origin
            awaitFocus(origin, count: write.changeCount, notices: notices, deadline: .now() + 1.2)
        } else {
            showCopyFallback(L("原应用已退出或无法切回", "Could not return to the previous app"), notices: notices)
        }
    }

    func cancelPendingPaste() { pendingPaste = nil }

    private var pastePermissionIssue: String? {
        guard _preferences.directPaste else { return L("直接粘贴已关闭", "Direct Paste is off") }
        if !services.automation.axTrusted { return L("直接粘贴需要「\(SystemPasteAutomation.permissionPaneName)」权限", "Direct Paste needs \(SystemPasteAutomation.permissionPaneName) permission") }
        if !services.automation.canPostEvents { return needsRestartForPaste
            ? L("已授权，重启 Clipora 后即可直接粘贴", "Permission granted. Restart Clipora to paste directly.")
            : L("系统未允许发送按键，请移除 Clipora 后重新授权", "Keystrokes are blocked. Remove Clipora from the list and add it again.") }
        return nil
    }

    private func awaitFocus(_ target: PasteTarget, count: Int, notices: [String], deadline: DispatchTime,
                            wasFocused: Bool = false) {
        guard pendingPaste === target else { return }
        guard services.pasteboard.stillOwnsWrite(count) else {
            cancelPendingPaste()
            toast.show(L("剪贴板已更新，已取消自动粘贴", "Clipboard changed. Automatic paste canceled."), detail: L("请重新选择卡片", "Select the card again"))
            return
        }
        if let issue = pastePermissionIssue {
            cancelPendingPaste()
            showCopyFallback(issue, notices: notices, settings: _preferences.directPaste)
            return
        }
        let focused = target.focused
        guard target.valid, DispatchTime.now() < deadline, !wasFocused || focused else {
            cancelPendingPaste()
            showCopyFallback(L("原应用未获得焦点或已切换", "The previous app lost focus"), notices: notices)
            return
        }
        // Require two consecutive foreground samples. Never retry a posted pair.
        if !focused || !wasFocused {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) { [weak self] in
                self?.awaitFocus(target, count: count, notices: notices, deadline: deadline, wasFocused: focused)
            }
            return
        }
        let posted = services.automation.simulatePasteKeystroke(to: target.info.pid) {
            self.pendingPaste === target && target.focused && self._preferences.directPaste &&
                self.services.pasteboard.stillOwnsWrite(count)
        }
        cancelPendingPaste()
        if posted {
            // The pasted content is its own confirmation; only speak up when it differs from the card.
            if !notices.isEmpty { toast.show(notices.joined(separator: "\n"), duration: 3.2) }
        } else if !services.pasteboard.stillOwnsWrite(count) {
            toast.show(L("剪贴板已更新，请重新选择卡片", "Clipboard changed. Select the card again."))
        } else {
            showCopyFallback(pastePermissionIssue ?? L("焦点已变或无法发送按键", "Focus changed or the keystroke failed"), notices: notices, settings: pastePermissionIssue != nil)
        }
    }

    private func showCopyFallback(_ reason: String, notices: [String], settings: Bool = false) {
        toast.show(L("已复制到剪贴板 · 请在原应用按 ⌘V", "Copied. Press ⌘V in the previous app."), detail: ([reason] + notices).joined(separator: "\n"),
                   duration: settings ? 5 : 3.8, settingsLabel: settings ? L("打开系统设置", "Open System Settings") : nil,
                   onSettings: { [weak self] in self?.showAccessibilitySettings(request: false) })
    }

    func copy(item: ClipItem) {
        let prefs = _preferences
        let plainRequested = prefs.alwaysPlainText
        let mode: PasteMode = (plainRequested && item.kind != .image) ? .plainText : .original
        let payload = store.attachmentData(for: item)
        cancelPendingPaste()
        let origin = shelfController.pasteTarget
        let targetNow = origin?.info

        quickLook.dismissForPaste()
        if shelfController.isShown { shelfController.hide(reactivate: false) }

        let write = services.pasteboard.write(item: item, payloadData: payload, mode: mode)
        var notices = write.notices
        if item.kind == .image && plainRequested {
            let notice = L("图片无纯文本形式，已复制原图", "Images have no plain text. Original copied.")
            if !notices.contains(notice) { notices.append(notice) }
        }
        if write.didWrite {
            updatePreferences { $0.selectedItemID = item.id }
            _ = origin?.restore(using: services.automation)
            let main = targetNow.map { L("已复制到剪贴板 · 在 \($0.name) 中按 ⌘V 粘贴", "Copied. Press ⌘V in \($0.name).") } ?? L("已复制到剪贴板", "Copied to clipboard")
            toast.show(main, detail: notices.isEmpty ? nil : notices.joined(separator: "\n"), duration: 3.8)
        } else {
            let text = notices.isEmpty ? L("无法复制该内容", "Could not copy this item") : notices.joined(separator: "\n")
            toast.show(text, duration: 4.2)
        }
    }
}
