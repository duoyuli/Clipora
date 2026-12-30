import AppKit
import Testing
import CliporaCore
@testable import Clipora

@MainActor
@Suite(.serialized)
struct InterfaceTests {
    private func views<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { views(type, in: $0) }
    }

    @Test func preferencesAndShortcuts() throws {
        let application = NSApplication.shared
        let previous = application.appearance
        let language = InterfaceLanguage.current
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = CliporaAppController(options: LaunchOptions(dataDir: dir))
        defer {
            application.appearance = previous
            InterfaceLanguage.current = language
            app.store.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let panel = app.preferencesController
        panel.switchTab(.general)
        let root = try #require(panel.window.contentView)
        func choose(_ item: String) throws {
            let segment = try #require(views(NSButton.self, in: root).first { $0.title == item && $0.superview is SegmentedPicker })
            segment.performClick(nil)
            root.layoutSubtreeIfNeeded()
        }
        try choose("English")
        try choose("Dark")
        #expect(panel.window.title == "Clipora Settings")
        #expect(Board.systemName == "Clipboard History")
        #expect(panel.window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        let stored = try app.store.loadPreferences()
        #expect(stored.language == .english && stored.appearance == .dark)
        try choose("简体中文")
        try choose("浅色")
        #expect(panel.window.title == "Clipora 偏好设置")
        #expect(panel.window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua)
        func press(_ key: UInt16, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                          context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: key))
        }
        #expect(PrefsTab.allCases.map(\.title) == ["通用", "历史记录", "隐私"])
        let recorder = try #require(views(NSButton.self, in: root).first { $0.accessibilityLabel() == "显示 Clipora" })
        #expect(recorder.title == "⇧⌘V")
        // An invalid key keeps recording and the saved shortcut; Esc cancels.
        recorder.performClick(nil)
        #expect(try panel.handlePrefsKey(press(35, [.shift])) == nil)
        #expect(app.preferences.activation == .defaultActivation && recorder.title == "请按下快捷键…")
        #expect(try panel.handlePrefsKey(press(53, [])) == nil)
        #expect(recorder.title == "⇧⌘V")

        // Only the fixed keys work inside the shelf.
        let shelf = app.shelfController
        #expect(try shelf.handleShelfKey(press(123, [])))
        for (key, flags) in [(123, .option), (124, .control), (18, .option), (18, .command), (36, .shift)] as [(UInt16, NSEvent.ModifierFlags)] {
            #expect(try !shelf.handleShelfKey(press(key, flags)))
        }
    }

    @Test func permissionGrantedWhileRunningOffersRestart() throws {
        _ = NSApplication.shared
        let language = InterfaceLanguage.current
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = CliporaAppController(options: LaunchOptions(dataDir: dir))
        defer {
            InterfaceLanguage.current = language
            app.store.close()
            try? FileManager.default.removeItem(at: dir)
        }
        var trusted = false, canPost = false
        let live = app.services
        let automation = SystemPasteAutomation(ownPID: getpid(), ownBundleID: AppIdentity.bundleID, frontmostProvider: { nil },
            axTrustedProvider: { trusted }, permissionPrompter: {}, settingsOpener: { _ in true }, activateHandler: { _ in false },
            keyEventPoster: { _, _ in }, postAccess: { canPost })
        app.services = LiveSystemServices(clipboard: live.clipboard, hotkeys: live.hotkeys, automation: automation, pasteboard: live.pasteboard,
            launchAtLogin: live.launchAtLogin, installedApps: live.installedApps, screens: live.screens)
        app.updatePreferences { $0.language = .chinese; $0.directPaste = true }
        let panel = app.preferencesController
        panel.switchTab(.general)
        let root = try #require(panel.window.contentView)
        func visible(_ title: String) -> Bool {
            views(PillButton.self, in: root).contains { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }
        }
        #expect(visible("打开系统设置") && !app.needsRestartForPaste)
        trusted = true
        panel.refreshPermissionUI()
        #expect(visible("重新启动") && !visible("打开系统设置") && app.needsRestartForPaste)
        canPost = true
        panel.refreshPermissionUI()
        #expect(!visible("重新启动") && !visible("打开系统设置"))
    }

    @Test func shelfTabsAreCentered() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = CliporaAppController(options: LaunchOptions(dataDir: dir))
        defer {
            app.store.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let shelf = app.shelfController.shelfView
        func group(width: CGFloat) throws -> NSRect {
            shelf.frame = NSRect(x: 0, y: 0, width: width, height: 340)
            shelf.needsLayout = true
            shelf.layoutSubtreeIfNeeded()
            let plus = try #require(views(NSButton.self, in: shelf).first { $0.title == "+" })
            return (shelf.tabViews as [NSView] + [plus]).map { $0.convert($0.bounds, to: shelf) }.reduce(NSRect.null) { $0.union($1) }
        }
        shelf.reloadData(preferredSelection: nil, persist: false, resetScroll: true)
        #expect(shelf.tabViews.count == 1)
        #expect(abs(try group(width: 1728).midX - 864) < 1)
        for index in 0..<4 { _ = try app.store.createBoard(name: "Pinboard \(index)", colorHex: "#FF9F2E") }
        shelf.reloadData(preferredSelection: nil, persist: false, resetScroll: true)
        #expect(shelf.tabViews.count == 5)
        #expect(abs(try group(width: 1728).midX - 864) < 1)
        #expect(try group(width: 800).maxX <= shelf.searchBox.frame.minX)
    }

    @Test func settingsPagesFitWithoutScrolling() throws {
        _ = NSApplication.shared
        let language = InterfaceLanguage.current
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = CliporaAppController(options: LaunchOptions(dataDir: dir))
        defer {
            InterfaceLanguage.current = language
            app.store.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let panel = app.preferencesController
        let root = try #require(panel.window.contentView)
        for choice in [InterfaceLanguage.chinese, .english] {
            app.updatePreferences { $0.language = choice }
            for tab in PrefsTab.allCases {
                panel.switchTab(tab)
                let page = try #require(root.subviews.first)
                #expect(!(page is NSScrollView))
                #expect(root.bounds.contains(page.frame) && root.frame.height < 560)
                for control in views(NSControl.self, in: page) where !control.isHiddenOrHasHiddenAncestor && control.enclosingScrollView == nil && !(control.superview is NSButton) {
                    #expect(page.frame.contains(control.convert(control.bounds, to: root)), "\(tab) \(control)")
                }
            }
        }

        panel.switchTab(.general)
        let plain = try #require(views(NSSwitch.self, in: root).first { $0.accessibilityLabel() == "Always paste as plain text" })
        let before = app.preferences.alwaysPlainText
        plain.performClick(nil)
        #expect(app.preferences.alwaysPlainText == !before)

        // A custom value typed by hand is saved, and matching a preset closes the custom row again.
        panel.switchTab(.history)
        let history = try #require(panel.retentionPanel)
        let height = root.frame.height
        root.layoutSubtreeIfNeeded()
        let columns = [history.daysPicker, history.quotaPicker].map { picker in views(NSButton.self, in: picker).map { $0.convert($0.bounds, to: root).minX } }
        #expect(columns[0].count == 5 && columns[0] == columns[1])
        views(NSButton.self, in: history.daysPicker).last?.performClick(nil)
        #expect(!history.daysCustomRow.isHidden && root.frame.height > height)
        panel.applyCustomRetentionDays("0")
        #expect(app.preferences.retentionDays == 30 && !history.daysCustomRow.noteLabel.isHidden)
        panel.applyCustomRetentionDays("45")
        #expect(app.preferences.retentionDays == 45 && history.daysCustomField.stringValue == "45")
        panel.applyCustomRetentionDays("90")
        #expect(app.preferences.retentionDays == 90 && history.daysCustomRow.isHidden && root.frame.height == height)
        app.toast.hide()
    }
}

extension InterfaceTests {
    @Test func textAndImageSelection() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = CliporaAppController(options: LaunchOptions(dataDir: dir))
        let name = "local.clipora.test.\(UUID())"
        let pb = NSPasteboard(name: .init(name))
        app.services = LiveSystemServicesFactory(pasteboardName: name).makeSystemServices()
        app.updatePreferences { $0.directPaste = false }
        defer {
            app.toast.hide()
            app.store.close()
            pb.releaseGlobally()
            try? FileManager.default.removeItem(at: dir)
        }
        let text = "Clipora 文字测试 🐈"
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAFgQIA60e6kgAAAABJRU5ErkJggg=="))
        let inputs: [(NSPasteboard.PasteboardType, Data)] = [(.string, Data(text.utf8)), (.png, png)]
        for (type, data) in inputs {
            let snap = ClipboardSnapshot(types: [type], data: [type: data])
            let captured = try #require(ClipParser.parse(snapshot: snap, source: .unknown))
            _ = try app.store.save(captured)
        }
        let controller = app.shelfController
        let shelf = controller.shelfView
        shelf.layoutSubtreeIfNeeded()
        shelf.prepareForShow()
        func key(_ code: UInt16, flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: controller.panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code)!
        }
        for kind in [ClipKind.text, .image] {
            let item = try #require(shelf.visibleItems.first { $0.kind == kind })
            let card = try #require(shelf.railView.cardView(for: item.id))
            func click(_ count: Int) {
                let event = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: controller.panel.windowNumber, context: nil, eventNumber: count, clickCount: count, pressure: 1)!
                shelf.cardMouseDown(card, event: event)
            }
            let before = pb.changeCount
            click(1)
            #expect(shelf.selectedID == item.id)
            #expect(pb.changeCount == before)
            click(2)
            #expect(pb.changeCount > before)
            if kind == .text { #expect(pb.string(forType: .string) == text) }
            else { #expect(pb.data(forType: .png) == png) }
            pb.clearContents()
            #expect(controller.handleShelfKey(key(36)))
            if kind == .text { #expect(pb.string(forType: .string) == text) }
            else { #expect(pb.data(forType: .png) == png) }
        }
        shelf.searchBox.setText("Clipora")
        shelf.searchBox.onQueryChange?("Clipora")
        shelf.searchBox.focus()
        #expect(shelf.selectedItem?.kind == .text)
        #expect(controller.handleShelfKey(key(8, flags: .command)))
        #expect(pb.string(forType: .string) == text)
    }

    @Test func overlaysStayInEverySpace() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = CliporaAppController(options: LaunchOptions(dataDir: dir))
        defer { app.store.close(); try? FileManager.default.removeItem(at: dir) }
        for window in [app.shelfController.panel, app.dialogController.panel] as [NSWindow] {
            #expect(window.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
            #expect(!window.collectionBehavior.contains(.stationary))
        }
    }

    @Test func onlyLaterClicksOutsideTheShelfDismissIt() {
        let frame = NSRect(x: 0, y: 0, width: 1728, height: 340)
        func dismisses(_ x: CGFloat, _ y: CGFloat, _ time: TimeInterval) -> Bool {
            ShelfWindowController.dismisses(clickAt: NSPoint(x: x, y: y), time: time, panelFrame: frame, shownAt: 10)
        }
        #expect(!dismisses(400, 200, 10.02))
        #expect(!dismisses(1, 339, 11))
        #expect(!dismisses(400, 700, 9.99))
        #expect(dismisses(400, 341, 10.5))
        #expect(dismisses(-20, 200, 10.5))
    }
}
