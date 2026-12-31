import AppKit
import CliporaCore

extension CliporaAppController {
    // MARK: Global hotkey

    var hotkeyFailureMessage: String? {
        guard let result = hotkeyResult, result.status != .registered else { return nil }
        return result.message ?? L("快捷键注册失败，请换一个组合。", "Shortcut unavailable. Try another combination.")
    }

    @discardableResult
    func registerHotkey() -> HotkeyRegistrationResult {
        // Clear the previous registration first, so a new choice that fails never leaves the old
        // shortcut active behind the user's back.
        services.hotkeys.unregister()
        let combo = _preferences.activation
        let result = services.hotkeys.register(combo) { [weak self] in
            self?.handleHotkeyToggle()
        }
        hotkeyResult = result
        if result.status != .registered {
            NSLog("Clipora: hotkey %@ failed: %@", combo.displayLabel, result.message ?? "")
        }
        updateStatusMenu()
        if isLaunched {
            shelfController.shelfView.refreshShortcutWarning()
            shelfController.shelfView.needsLayout = true
            shelfController.shelfView.layoutSubtreeIfNeeded()
        }
        return result
    }

    func handleHotkeyToggle() {
        if quickLook.isOpen {
            quickLook.close()
            return
        }
        guard makeWayForShelf() else { return }
        shelfController.toggle()
    }

    /// Settings and About never block the shelf: they close. Only a dialog waiting for an answer does.
    func makeWayForShelf() -> Bool {
        if dialogController.isOpen {
            guard dialogController.isAbout else {
                dialogController.focusWindow()
                return false
            }
            dialogController.dismissSilently()
        }
        if isPrefsVisible {
            // Pressing the current shortcut while recording keeps it.
            if preferencesController.isRecording {
                preferencesController.cancelRecording()
                return false
            }
            preferencesController.closeSilently()
        }
        return true
    }

    func applyActivationShortcut(_ combo: KeyCombo) -> HotkeyRegistrationResult {
        updatePreferences { $0.activation = combo }
        let result = registerHotkey()
        if isPrefsVisible { preferencesController.refreshAll() }
        return result
    }
}
