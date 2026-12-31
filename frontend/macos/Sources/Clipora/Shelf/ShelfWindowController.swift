//
//  ShelfWindowController.swift
//  Clipora
//
//  Borderless, key-capable shelf panel anchored at the bottom of the screen under the mouse,
//  full screen width, with real NSVisualEffectView blur. Owns the local/global event monitors
//  for keyboard navigation (IME-safe) and click-outside dismissal.
//

import AppKit
import CliporaCore

final class ShelfPanel: SilentPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Warm translucent tint drawn on top of the real blur so cards stay readable at any desktop.
private final class ShelfTintView: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let colors: [NSColor]
        if isDark {
            colors = [
                NSColor(calibratedWhite: 0.10, alpha: 0.66),
                NSColor(calibratedWhite: 0.11, alpha: 0.82),
                NSColor(calibratedWhite: 0.12, alpha: 0.92)
            ]
        } else {
            colors = [
                NSColor(calibratedRed: 1.0, green: 0.97, blue: 0.94, alpha: 0.58),
                NSColor(calibratedRed: 0.99, green: 0.97, blue: 0.95, alpha: 0.78),
                NSColor(calibratedRed: 0.97, green: 0.96, blue: 0.94, alpha: 0.90)
            ]
        }
        if let gradient = NSGradient(colors: colors) {
            gradient.draw(in: bounds, angle: 270)
        }
        // subtle top highlight line
        NSColor.white.withAlphaComponent(isDark ? 0.08 : 0.55).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}

final class ShelfWindowController {
    weak var app: CliporaAppController?
    let panel: ShelfPanel
    let shelfView: ShelfView
    private(set) var isShown = false
    private(set) var pasteTarget: PasteTarget?
    private var shownAt: TimeInterval = 0

    private var keyMonitor: Any?
    private var localMouseMonitor: Any?
    private var globalMouseMonitor: Any?
    private var resignObserver: NSObjectProtocol?

    init(app: CliporaAppController) {
        self.app = app
        panel = ShelfPanel(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 320),
                           styleMask: [.borderless],
                           backing: .buffered,
                           defer: false)
        shelfView = ShelfView(frame: NSRect(x: 0, y: 0, width: 1200, height: 320))
        shelfView.app = app
        shelfView.windowController = self

        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = .overlay
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        // Set explicitly: otherwise the window server lets clicks fall through
        // wherever a non-opaque window is still transparent.
        panel.ignoresMouseEvents = false
        panel.animationBehavior = .utilityWindow

        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 1200, height: 320))
        effect.material = .underWindowBackground
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.autoresizingMask = [.width, .height]
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 18
        effect.layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        effect.layer?.masksToBounds = true

        let tint = ShelfTintView(frame: effect.bounds)
        tint.autoresizingMask = [.width, .height]
        effect.addSubview(tint)

        shelfView.frame = effect.bounds
        shelfView.autoresizingMask = [.width, .height]
        effect.addSubview(shelfView)
        panel.contentView = effect

        installMonitors()
    }

    deinit {
        removeMonitors()
    }

    private func installMonitors() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalKeyDown(event)
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalMouseDown(event)
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            DispatchQueue.main.async {
                self?.handleGlobalMouseDown(event)
            }
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, let app = self.app else { return }
            guard self.isShown else { return }
            if app.quickLook.isOpen || app.dialogController.isOpen || app.isPrefsVisible || app.isMenuTracking { return }
            if self.justClickedInsidePanel {
                // The click was meant for the shelf but another app was activated by it.
                NSLog("Clipora: shelf kept, deactivated by a click inside it")
                NSApp.activate(ignoringOtherApps: true)
                self.panel.makeKeyAndOrderFront(nil)
                self.shelfView.focusSearch()
                return
            }
            NSLog("Clipora: shelf closed, app deactivated")
            self.hide(reactivate: false)
        }
    }

    private func removeMonitors() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        keyMonitor = nil
        localMouseMonitor = nil
        globalMouseMonitor = nil
        resignObserver = nil
    }

    // MARK: Show / hide

    func show() {
        guard let app else { return }
        if app.isPrefsVisible { return }
        if !isShown {
            app.cancelPendingPaste()
            // Something copied just now must already be the first card.
            app.services.clipboard.pollNow()
            pasteTarget = PasteTarget(app.services.automation.frontmostExternalApplication())
        }
        // Clean up before rendering.
        app.handleUIOpenRetention()
        let screen = ScreenFinder.currentScreen(services: app.services)
        let frame = screen?.frame ?? NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let height = min(318, max(228, frame.height * 0.4 - 22))
        let rect = NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: height)
        let wasShown = isShown
        panel.setFrame(rect, display: true)
        shelfView.frame = NSRect(x: 0, y: 0, width: rect.width, height: rect.height)
        shelfView.needsLayout = true
        shelfView.layoutSubtreeIfNeeded()
        if !wasShown { shownAt = ProcessInfo.processInfo.systemUptime }
        isShown = true
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        shelfView.prepareForShow()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isShown else { return }
            self.shelfView.focusSearch()
        }
        // `isOnActiveSpace` lags a few milliseconds behind after a Space change.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, self.isShown, !self.panel.isOnActiveSpace else { return }
            NSLog("Clipora: shelf was missing from the current Space, rejoining")
            self.panel.collectionBehavior = []
            self.panel.collectionBehavior = .overlay
            self.panel.makeKeyAndOrderFront(nil)
            self.shelfView.focusSearch()
        }
        if !wasShown {
            app.onShelfVisibilityChanged()
        }
    }

    func hide(reactivate: Bool = true) {
        guard isShown else { return }
        isShown = false
        panel.orderOut(nil)
        if let app {
            app.onShelfVisibilityChanged()
            if reactivate { _ = pasteTarget?.restore(using: app.services.automation) }
            pasteTarget = nil
        }
    }

    func toggle() {
        if isShown { hide(reactivate: true) } else { show() }
    }

    /// Quiet close used during termination (no focus changes).
    func forceCloseSilently() {
        pasteTarget = nil
        isShown = false
        panel.orderOut(nil)
    }

    // MARK: Mouse dismissal

    /// Only a click made after the shelf appeared and outside its frame dismisses it.
    static func dismisses(clickAt point: NSPoint, time: TimeInterval, panelFrame: NSRect, shownAt: TimeInterval) -> Bool {
        time >= shownAt && !NSMouseInRect(point, panelFrame, false)
    }

    private var justClickedInsidePanel: Bool {
        let sinceClick = [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown]
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? .infinity
        return sinceClick < 0.15 && NSMouseInRect(NSEvent.mouseLocation, panel.frame, false)
    }

    private func dismissForClick(at point: NSPoint, time: TimeInterval) {
        guard Self.dismisses(clickAt: point, time: time, panelFrame: panel.frame, shownAt: shownAt) else {
            NSLog("Clipora: shelf kept, click was inside it or before it appeared")
            return
        }
        NSLog("Clipora: shelf closed, click %.0f pt above its top edge", point.y - panel.frame.maxY)
        hide(reactivate: false)
    }

    private func handleLocalMouseDown(_ event: NSEvent) -> NSEvent? {
        guard isShown, let app else { return event }
        if event.window === panel {
            // The cursor follows the click: into the search text, or to the cards from anywhere else.
            let box = shelfView.searchBox
            if !box.bounds.contains(box.convert(event.locationInWindow, from: nil)) {
                box.releaseCursor()
            } else if let point = box.superview?.convert(event.locationInWindow, from: nil), box.isText(at: point) {
                box.takeCursor()
            }
            return event
        }
        if app.quickLook.isOpen || app.dialogController.isOpen || app.isMenuTracking { return event }
        if let toastWindow = app.toastWindowForEventHandling, event.window === toastWindow { return event }
        guard let window = event.window else { return event }
        dismissForClick(at: window.convertPoint(toScreen: event.locationInWindow), time: event.timestamp)
        return event
    }

    private func handleGlobalMouseDown(_ event: NSEvent) {
        guard isShown, let app else { return }
        if app.quickLook.isOpen || app.dialogController.isOpen || app.isMenuTracking || app.isPrefsVisible { return }
        // Global events carry no window, so their location is already in screen coordinates.
        dismissForClick(at: event.locationInWindow, time: event.timestamp)
    }

    // MARK: Keyboard

    private func handleLocalKeyDown(_ event: NSEvent) -> NSEvent? {
        guard let app else { return event }
        if app.quickLook.isOpen {
            return app.quickLook.handleKeyDown(event) ? nil : event
        }
        if app.dialogController.isOpen {
            // Dialog installs its own monitor (added after ours), so let the event pass through.
            return event
        }
        if app.isPrefsVisible {
            return event
        }
        guard isShown else { return event }
        if app.isMenuTracking { return event }
        if shelfView.hasMarkedText() { return event }
        let handled = handleShelfKey(event)
        if !handled {
            // Make sure printable input lands in the search field even after clicking around.
            if panel.firstResponder !== shelfView.searchBox.textField.currentEditor() {
                panel.makeFirstResponder(shelfView.searchBox.textField)
            }
            return event
        }
        return nil
    }

    func handleShelfKey(_ event: NSEvent) -> Bool {
        guard let app else { return false }
        let flags = modifierSet(from: event.modifierFlags)
        let code = event.keyCode
        let box = shelfView.searchBox

        // ⌘, opens preferences
        if flags == [.meta], code == 43 {
            app.openPreferences(tab: .general)
            return true
        }

        // With several cards selected only deleting makes sense; Esc or an arrow key goes back to one card.
        if shelfView.isMultiSelecting {
            if code == 51 || code == 117, flags.isEmpty, !box.hasCursor {
                app.deleteItems(shelfView.selectedItems)
                return true
            }
            if code == 53, flags.isEmpty {
                shelfView.clearMultiSelection()
                return true
            }
            if [36, 76].contains(code) && flags.isEmpty || code == 49 && flags.isEmpty && !box.hasCursor
                || [8, 16].contains(code) && flags == [.meta] {
                return true
            }
        }

        // Return / keypad Enter: paste
        if code == 36 || code == 76, flags.isEmpty {
            if let item = shelfView.selectedItem {
                app.paste(item: item, plain: false)
            }
            return true
        }

        // Between the search text and the cards: ↓, or → from the end of the text, and back with ↑, or
        // ← from the first card.
        if flags.isEmpty, code == 125 || code == 126 {
            if code == 126 { box.takeCursor() } else if !shelfView.visibleItems.isEmpty { box.releaseCursor() }
            return true
        }
        if flags.isEmpty, code == 123 || code == 124, !shelfView.isMultiSelecting {
            if box.hasCursor {
                if let editor = box.textField.currentEditor(), !editor.string.isEmpty,
                   code == 123 || editor.selectedRange != NSRange(location: editor.string.utf16.count, length: 0) { return false }
                if !shelfView.visibleItems.isEmpty { box.releaseCursor() }
            } else if code == 123, !shelfView.queryIsEmpty, shelfView.selectedID == shelfView.visibleItems.first?.id {
                box.takeCursor()
                return true
            }
        }

        // Arrow selection and ⌘↑ / ⌘↓ first/last
        if flags.isEmpty, code == 123 {
            shelfView.moveSelection(by: -1)
            return true
        }
        if flags.isEmpty, code == 124 {
            shelfView.moveSelection(by: 1)
            return true
        }
        if flags == [.meta], code == 126 {
            shelfView.selectFirst()
            return true
        }
        if flags == [.meta], code == 125 {
            shelfView.selectLast()
            return true
        }

        // Space: Quick Look, unless it is part of the search text.
        if code == 49, flags.isEmpty, !box.hasCursor || shelfView.queryIsEmpty {
            if let item = shelfView.selectedItem {
                app.openQuickLook(for: item.id)
            }
            return true
        }

        // Backspace / Fn+Delete: the selected card, or the search text. Once that is empty nothing more happens.
        if (code == 51 || code == 117), flags.isEmpty, !box.hasCursor || shelfView.queryIsEmpty {
            if box.hasCursor { return true }
            if let item = shelfView.selectedItem {
                app.deleteItem(item)
            }
            return true
        }

        // ⌘A selects the search text, from the cards too. The Edit menu does the selecting.
        if code == 0, flags == [.meta] {
            if shelfView.isMultiSelecting || box.textField.stringValue.isEmpty { return true }
            box.takeCursor()
            return false
        }

        // Preserve normal field-editor copy only for an explicit text selection.
        if code == 8, flags == [.meta] {
            if let editor = shelfView.searchBox.textField.currentEditor(),
               editor.selectedRange.length > 0 { return false }
            if let item = shelfView.selectedItem {
                app.copy(item: item)
            }
            return true
        }

        // ⌘Y quick look
        if code == 16, (flags == [.meta] || flags == [.ctrl]) {
            if let item = shelfView.selectedItem {
                app.openQuickLook(for: item.id)
            }
            return true
        }

        // ⌘Z undo delete / removal
        if code == 6, flags == [.meta] {
            if app.canUndo {
                app.performUndo()
                return true
            }
            return false
        }

        // ⌘F opens the search box. Typing does too, so this is only for whoever looks for it.
        if code == 3, flags == [.meta] {
            box.takeCursor()
            shelfView.focusSearch()
            return true
        }

        // Esc: clear the query and filter, then close the search box, then the shelf.
        if code == 53, flags.isEmpty {
            if !shelfView.query.isEmpty || shelfView.kindFilter != nil {
                shelfView.clearQueryAndFocus()
            } else if box.isExpanded {
                box.releaseCursor()
            } else {
                hide(reactivate: true)
            }
            return true
        }

        return false
    }
}
