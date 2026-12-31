import AppKit
import CliporaCore

extension PreferencesWindowController {
    // MARK: Shortcut recording

    static var recorderNote: String { L("点击右侧，按下新的快捷键", "Click to record a new shortcut") }
    private static var recordingPrompt: String { L("请按下快捷键…", "Press shortcut…") }

    @objc func recorderTapped(_ sender: NSButton) {
        guard !isRecording else { return cancelRecording() }
        isRecording = true
        recorderButton?.show(prompt: Self.recordingPrompt)
        setRecorderNote(L("按下新的组合键，Esc 取消", "Press a new shortcut, or Esc to cancel"))
    }

    /// Shows ⌃⌥… while the keys are held, so combinations are visible before the last key.
    func showHeldModifiers(_ event: NSEvent) {
        guard isRecording else { return }
        let symbols = KeyCombo(event: event).modifierSymbols
        recorderButton?.show(prompt: symbols.isEmpty ? Self.recordingPrompt : symbols + "…")
    }

    private func setRecorderNote(_ text: String, error: Bool = false) {
        recorderRow?.setNote(text, color: error ? Palette.destructiveText : Palette.textSecondary)
        finalizePageLayout()
    }

    private func endRecording() {
        guard isRecording else { return }
        isRecording = false
        setRecorderNote(Self.recorderNote)
    }

    func cancelRecording() {
        guard isRecording else { return }
        endRecording()
        refreshShortcut()
    }

    func finishRecording(_ event: NSEvent) {
        guard let app, isRecording else { return }
        let combo = KeyCombo(event: event)
        if let error = app.preferences.validateActivation(combo) {
            // Keep recording so the user can try another combination; the saved key is unchanged.
            recorderButton?.show(prompt: Self.recordingPrompt)
            setRecorderNote(error.message, error: true)
            return
        }
        endRecording()
        let result = app.applyActivationShortcut(combo)
        refreshShortcut()
        if result.status == .failed {
            setRecorderNote(result.message ?? L("快捷键注册失败，请换一个组合。", "Shortcut unavailable. Try another combination."), error: true)
        } else {
            app.toast.show(L("激活快捷键已改为 \(combo.displayLabel)", "Shortcut set to \(combo.displayLabel)"))
        }
    }
}
