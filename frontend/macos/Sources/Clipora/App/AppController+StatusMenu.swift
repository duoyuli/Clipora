import AppKit
import CliporaCore

extension CliporaAppController {
    // MARK: Status bar

    func applyMenuBarVisibility() {
        if _preferences.showMenuBarIcon {
            if statusItem == nil { createStatusItem() }
        } else {
            removeStatusItem()
        }
        updateStatusMenu()
    }

    private func createStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = Self.makeStatusIcon()
            button.image?.isTemplate = true
            button.toolTip = AppIdentity.displayName
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        statusMenu = menu
        statusItem = item
        rebuildStatusMenu(menu)
    }

    func removeStatusItem() {
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil
        statusMenu = nil
    }

    func updateStatusMenu() {
        if let statusMenu { rebuildStatusMenu(statusMenu) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildStatusMenu(menu)
    }

    func rebuildStatusMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let toggleTitle: String
        if shelfController.isShown {
            toggleTitle = L("隐藏 Clipora", "Hide Clipora")
        } else {
            toggleTitle = L("显示 Clipora", "Show Clipora")
        }
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(statusToggleShelf(_:)), keyEquivalent: "")
        toggleItem.target = self
        if hotkeyFailureMessage != nil {
            toggleItem.title += L("（快捷键未生效）", " (shortcut inactive)")
        } else if let key = _preferences.activation.menuKeyEquivalent {
            toggleItem.keyEquivalent = key
            toggleItem.keyEquivalentModifierMask = _preferences.activation.modifierFlags
        }
        menu.addItem(toggleItem)
        menu.addItem(.separator())

        let prefsItem = NSMenuItem(title: L("偏好设置…", "Settings…"), action: #selector(statusOpenPrefs(_:)), keyEquivalent: ",")
        prefsItem.keyEquivalentModifierMask = [.command]
        prefsItem.target = self
        menu.addItem(prefsItem)

        if let title = MainActor.assumeIsolated({ updateMenuTitle }) {
            let updateItem = NSMenuItem(title: title, action: #selector(statusUpdate(_:)), keyEquivalent: "")
            updateItem.target = self
            menu.addItem(updateItem)
        }

        menu.addItem(.separator())

        let aboutItem = NSMenuItem(title: L("关于 Clipora", "About Clipora"), action: #selector(statusShowAbout(_:)), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: L("退出 Clipora", "Quit Clipora"), action: #selector(statusQuit(_:)), keyEquivalent: "q")
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        menu.addItem(quitItem)
    }

    /// Original template icon: a tray with a card peeking out (matches the app icon motif).
    private static func makeStatusIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            let card = NSBezierPath(roundedRect: NSRect(x: 5.5, y: 7.5, width: 7, height: 7.5), xRadius: 1.4, yRadius: 1.4)
            card.lineWidth = 1.4
            card.stroke()
            let tray = NSBezierPath()
            tray.move(to: NSPoint(x: 2.5, y: 8.5))
            tray.line(to: NSPoint(x: 3.6, y: 3.2))
            tray.curve(to: NSPoint(x: 5.2, y: 2.2), controlPoint1: NSPoint(x: 3.8, y: 2.5), controlPoint2: NSPoint(x: 4.4, y: 2.2))
            tray.line(to: NSPoint(x: 12.8, y: 2.2))
            tray.curve(to: NSPoint(x: 14.4, y: 3.2), controlPoint1: NSPoint(x: 13.6, y: 2.2), controlPoint2: NSPoint(x: 14.2, y: 2.5))
            tray.line(to: NSPoint(x: 15.5, y: 8.5))
            tray.lineWidth = 1.6
            tray.lineCapStyle = .round
            tray.lineJoinStyle = .round
            tray.stroke()
            let bar = NSBezierPath(roundedRect: NSRect(x: 5.2, y: 4.1, width: 7.6, height: 1.5), xRadius: 0.75, yRadius: 0.75)
            bar.fill()
            return true
        }
        return image
    }

    @objc private func statusToggleShelf(_ sender: Any?) {
        if makeWayForShelf() { shelfController.toggle() }
    }

    @objc private func statusOpenPrefs(_ sender: Any?) {
        openPreferences(tab: .general)
    }

    /// nil in local builds, which do not update themselves.
    @MainActor private var updateMenuTitle: String? {
        guard updater.enabled else { return nil }
        let new = updater.latest?.version ?? ""
        switch updater.state {
        case .ready: return L("重启并更新到 \(new)", "Restart to Update to \(new)")
        case .available: return L("有新版本 \(new)…", "Version \(new) Available…")
        default: return L("检查更新…", "Check for Updates…")
        }
    }

    @MainActor @objc private func statusUpdate(_ sender: Any?) {
        if updater.state == .ready {
            Task { await updater.installNow() }
        } else {
            openPreferences(tab: .general)
            if updater.state != .available { Task { await updater.check() } }
        }
    }

    @objc private func statusShowAbout(_ sender: Any?) {
        dialogController.presentAbout()
    }

    @objc private func statusQuit(_ sender: Any?) {
        NSApp.terminate(nil)
    }
}
