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
        root.layoutSubtreeIfNeeded()
        // Language and Appearance line up column by column; the version and its switch share one row.
        let pickers = views(SegmentedPicker.self, in: root).map { picker in views(NSButton.self, in: picker).map { $0.convert($0.bounds, to: root).minX } }
        #expect(pickers.count == 2 && pickers[0] == pickers[1])
        let automatic = try #require(views(NSSwitch.self, in: root).first { $0.accessibilityLabel() == "Auto-update" })
        let version = try #require(views(NSTextField.self, in: root).first { $0.stringValue == "Clipora \(AppIdentity.version)" })
        let row = try #require(views(SettingsRow.self, in: root).first { version.isDescendant(of: $0) })
        #expect(automatic.isDescendant(of: row))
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
        #expect(app.preferences.retentionDays == 90 && !history.daysCustomRow.noteLabel.isHidden)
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

    @Test func shelfOpensOnTheNewestCard() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        func save(_ app: CliporaAppController, _ text: String, age: TimeInterval) throws -> String {
            let snap = ClipboardSnapshot(types: [.string], data: [.string: Data(text.utf8)])
            let captured = try #require(ClipParser.parse(snapshot: snap, source: .unknown))
            return try app.store.save(captured, now: Date().addingTimeInterval(-age)).item.id
        }
        let first = CliporaAppController(options: LaunchOptions(dataDir: dir))
        for n in 1...30 { _ = try save(first, "card \(n)", age: Double(n) * 60) }
        let shelf = first.shelfController.shelfView
        shelf.prepareForShow()
        shelf.selectLast()
        let oldest = try #require(shelf.selectedID)
        #expect(first.preferences.selectedItemID == oldest)

        // Opened again after something new was copied.
        let newest = try save(first, "newest", age: 0)
        shelf.prepareForShow()
        #expect(shelf.selectedID == newest)
        #expect(shelf.railScroll.contentView.bounds.minX == 0)

        // Opened for the first time after a restart or reinstall.
        shelf.selectLast()
        first.store.close()
        let second = CliporaAppController(options: LaunchOptions(dataDir: dir))
        defer { second.store.close() }
        #expect(second.preferences.selectedItemID == oldest)
        second.shelfController.shelfView.prepareForShow()
        #expect(second.shelfController.shelfView.selectedID == newest)
        #expect(second.preferences.selectedItemID == newest)
    }

    @Test func switchingBoardsSelectsTheFirstCard() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = CliporaAppController(options: LaunchOptions(dataDir: dir))
        defer {
            app.store.close()
            try? FileManager.default.removeItem(at: dir)
        }
        var ids: [String] = []  // Newest first, as shown.
        for n in (0..<30).reversed() {
            let snap = ClipboardSnapshot(types: [.string], data: [.string: Data("card \(n)".utf8)])
            let captured = try #require(ClipParser.parse(snapshot: snap, source: .unknown))
            ids.insert(try app.store.save(captured).item.id, at: 0)
        }
        let board = try app.store.createBoard(name: "Often", colorHex: BoardColors.palette[0].hex)
        let other = try app.store.createBoard(name: "Other", colorHex: BoardColors.palette[1].hex)
        _ = try app.store.pin(itemID: ids[29], toBoard: board.id)
        let shelf = app.shelfController.shelfView
        shelf.frame = NSRect(x: 0, y: 0, width: 1200, height: 340)
        shelf.prepareForShow()

        // The pinned card is also the oldest one in the history.
        shelf.applyBoard(board.id)
        #expect(shelf.selectedID == ids[29])
        shelf.applyBoard(Board.systemID)
        #expect(shelf.selectedID == ids[0])
        #expect(app.preferences.selectedItemID == ids[0])
        #expect(shelf.railScroll.contentView.bounds.minX == 0)

        // Deleting a board that isn't open leaves the selection alone.
        shelf.selectLast()
        try app.deleteBoard(other)
        #expect(shelf.selectedID == ids[29])

        // Deleting the open board goes back to the history.
        shelf.applyBoard(board.id)
        #expect(shelf.selectedID == ids[29])
        try app.deleteBoard(board)
        #expect(app.preferences.lastBoardID == Board.systemID)
        #expect(shelf.selectedID == ids[0])
        #expect(shelf.railScroll.contentView.bounds.minX == 0)
    }

    @Test func imageLinksGetASecondCard() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = CliporaAppController(options: LaunchOptions(dataDir: dir))
        defer {
            app.store.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try #require(rep.representation(using: .png, properties: [:]))
        func save(_ text: String) throws -> (CapturedClip, String) {
            let snap = ClipboardSnapshot(types: [.string], data: [.string: Data(text.utf8)])
            let clip = try #require(ClipParser.parse(snapshot: snap, source: .unknown))
            return (clip, try app.store.save(clip).item.id)
        }
        func kinds() throws -> [ClipKind] { try app.store.items(inBoard: Board.systemID).map(\.kind) }

        // The image goes right above its link, below anything copied while it was downloading.
        app.fetchImage = { _ in png }
        let (link, id) = try save("https://example.com/a.png")
        try await Task.sleep(for: .milliseconds(20))
        _ = try save("later")
        await app.addImage(for: link, linkID: id)?.value
        #expect(try kinds() == [.text, .image, .link])

        // Nothing is added when the link is gone, the download fails, or it isn't an image link.
        let (gone, goneID) = try save("https://example.com/b.png")
        _ = try app.store.deleteItem(id: goneID)
        await app.addImage(for: gone, linkID: goneID)?.value
        app.fetchImage = { _ in nil }
        let (failed, failedID) = try save("https://example.com/c.png")
        await app.addImage(for: failed, linkID: failedID)?.value
        let (page, pageID) = try save("https://example.com/page")
        #expect(app.addImage(for: page, linkID: pageID) == nil)
        #expect(try kinds() == [.link, .link, .text, .image, .link])
    }

    @Test func filterByKind() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = CliporaAppController(options: LaunchOptions(dataDir: dir))
        defer {
            app.store.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let texts = ["alpha", "beta", "https://example.com/alpha"]
        for (n, text) in texts.enumerated() {
            let snap = ClipboardSnapshot(types: [.string], data: [.string: Data(text.utf8)])
            _ = try app.store.save(try #require(ClipParser.parse(snapshot: snap, source: .unknown)), now: Date().addingTimeInterval(Double(n)))
        }
        let shelf = app.shelfController.shelfView
        func choose(_ title: String) throws {
            let menu = shelf.makeKindMenu()
            menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == title }))
        }
        func press(_ code: UInt16) -> Bool {
            app.shelfController.handleShelfKey(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!)
        }
        shelf.prepareForShow()
        #expect(shelf.visibleItems.count == 3)
        #expect(shelf.makeKindMenu().items.filter { !$0.isSeparatorItem }.count == ClipKind.allCases.count + 1)

        try choose(ClipKind.text.displayName)
        #expect(shelf.visibleItems.map(\.plainText) == ["beta", "alpha"])
        #expect(shelf.selectedItem?.plainText == "beta")
        #expect(shelf.makeKindMenu().items.filter { $0.state == .on }.map(\.title) == [ClipKind.text.displayName])

        // Together with a search; × clears only the text, Esc clears both.
        shelf.searchBox.onQueryChange?("alpha")
        #expect(shelf.visibleItems.map(\.plainText) == ["alpha"])
        shelf.searchBox.onClear?()
        #expect(shelf.kindFilter == .text && shelf.visibleItems.count == 2)
        #expect(press(53))
        #expect(shelf.kindFilter == nil && shelf.visibleItems.count == 3)

        try choose(ClipKind.image.displayName)
        #expect(shelf.visibleItems.isEmpty && !shelf.emptyState.isHidden)
        shelf.prepareForShow()
        #expect(shelf.kindFilter == nil && shelf.searchBox.kind == nil && shelf.visibleItems.count == 3)
    }

    /// A face that finished for a card's previous item must not land on the card once it is reused.
    @Test func reusedCardsNeverShowAnotherItem() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = CliporaAppController(options: LaunchOptions(dataDir: dir))
        defer {
            app.store.close()
            try? FileManager.default.removeItem(at: dir)
        }
        for n in 0..<40 {
            let snap = ClipboardSnapshot(types: [.string], data: [.string: Data("card \(n)".utf8)])
            _ = try app.store.save(try #require(ClipParser.parse(snapshot: snap, source: .unknown)), now: Date().addingTimeInterval(Double(n)))
        }
        let shelf = app.shelfController.shelfView
        shelf.frame = NSRect(x: 0, y: 0, width: 1200, height: 340)
        shelf.layoutSubtreeIfNeeded()
        shelf.prepareForShow()
        try await Task.sleep(for: .milliseconds(300))
        shelf.selectLast()
        try await Task.sleep(for: .milliseconds(300))
        // Back at the start, faces finish while the main thread is busy, then the cards are reused.
        shelf.selectFirst()
        usleep(300_000)
        shelf.selectLast()
        let clip = shelf.railScroll.contentView.bounds
        let shown = shelf.visibleItems.compactMap { shelf.railView.cardView(for: $0.id) }.filter { $0.frame.intersects(clip) }
        #expect(shown.count >= 4)
        let faces = shown.map { $0.layer?.contents as AnyObject? }
        try await Task.sleep(for: .milliseconds(300))
        for (card, face) in zip(shown, faces) { #expect(card.layer?.contents as AnyObject? === face) }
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
