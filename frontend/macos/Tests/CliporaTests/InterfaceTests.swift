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
        #expect(PrefsTab.allCases.map(\.title) == ["通用", "隐私", "历史记录"])
        let recorder = try #require(views(NSButton.self, in: root).first { $0.accessibilityLabel() == "显示 Clipora" })
        #expect(recorder.title == "⌘P")
        // An invalid key keeps recording and the saved shortcut; Esc cancels.
        recorder.performClick(nil)
        #expect(try panel.handlePrefsKey(press(35, [.shift])) == nil)
        #expect(app.preferences.activation == .defaultActivation && recorder.title == "请按下快捷键…")
        #expect(try panel.handlePrefsKey(press(53, [])) == nil)
        #expect(recorder.title == "⌘P")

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
        let automation = SystemPasteAutomation(ownPID: getpid(), ownBundleID: AppIdentity.bundleID, frontmostProvider: { nil },
            axTrustedProvider: { trusted }, permissionPrompter: {}, settingsOpener: { _ in true }, activateHandler: { _ in false },
            keyEventPoster: { _, _ in }, postAccess: { canPost })
        app.services = LiveSystemServices(automation: automation)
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
        let narrow = try group(width: 800)
        #expect(shelf.searchBox.frame.maxX <= narrow.minX && narrow.maxX <= 800)
    }

    /// Composing with an input method, e.g. "zi" for 字, changes the text without any text field notification.
    @Test func searchBoxStaysOpenWhileComposing() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = CliporaAppController(options: LaunchOptions(dataDir: dir))
        defer {
            app.store.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let shelf = app.shelfController.shelfView, box = shelf.searchBox
        shelf.prepareForShow()
        box.focus()
        let editor = try #require(box.textField.currentEditor() as? NSTextView)
        let prompt = box.textField.placeholderAttributedString, closed = box.preferredWidth(in: 400)
        func compose(_ text: String) async throws {
            editor.setMarkedText(text, selectedRange: NSRange(location: text.count, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            try await Task.sleep(for: .milliseconds(20))
        }
        // Changing the prompt now would make the input method lose its first letter.
        try await compose("z")
        #expect(box.isExpanded && box.preferredWidth(in: 400) > closed && box.textField.placeholderAttributedString == prompt)
        try await compose("zi")
        #expect(box.hasMarkedText && editor.string == "zi" && shelf.query.isEmpty)
        try await compose("")
        #expect(editor.string.isEmpty && box.isExpanded && box.textField.placeholderAttributedString != prompt)
        box.releaseCursor()
        #expect(!box.isExpanded)

        // With the cursor on the cards the field takes the focus again after a click; only typing brings it back.
        box.setText("zi")
        box.focus()
        try await Task.sleep(for: .milliseconds(20))
        #expect(!box.hasCursor && box.isExpanded && editor.insertionPointColor == .clear)
        try await compose("a")
        #expect(box.hasCursor && editor.insertionPointColor != .clear)
    }

    @Test func searchBoxOpensForTypingAndClosesAgain() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = CliporaAppController(options: LaunchOptions(dataDir: dir))
        defer {
            app.toast.hide()
            app.store.close()
            try? FileManager.default.removeItem(at: dir)
        }
        for text in ["alpha", "beta"] {
            let snap = ClipboardSnapshot(types: [.string], data: [.string: Data(text.utf8)])
            _ = try app.store.save(try #require(ClipParser.parse(snapshot: snap, source: .unknown)))
        }
        for n in 0..<5 { _ = try app.store.createBoard(name: "Pinboard \(n)") }
        let shelf = app.shelfController.shelfView, box = shelf.searchBox
        func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> Bool {
            app.shelfController.handleShelfKey(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)))
        }
        func type(_ text: String) {
            box.textField.stringValue = text
            box.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: box.textField))
        }
        // It grows to the left; the tabs stay where they are, and it stays on the shelf.
        for width in [900, 1440, 2000] as [CGFloat] {
            shelf.frame = NSRect(x: 0, y: 0, width: width, height: 318)
            shelf.prepareForShow()
            shelf.layoutSubtreeIfNeeded()
            func tabStart() throws -> CGFloat {
                let tab = try #require(shelf.tabViews.first)
                return tab.convert(tab.bounds, to: shelf).minX
            }
            let closed = box.frame, start = try tabStart()
            #expect(!box.isExpanded && box.filterButton.isHidden && closed.width < 100 && closed.maxX < start)
            #expect(try press(3, .command))
            #expect(box.isExpanded && !box.filterButton.isHidden && box.frame.width >= 160)
            #expect(box.frame.maxX == closed.maxX && box.frame.minX >= 20)
            shelf.layoutSubtreeIfNeeded()
            #expect(try tabStart() == start)
            box.releaseCursor()
            #expect(box.frame == closed)
        }

        // Typing opens it. Esc clears the text first, then closes the box.
        type("alp")
        #expect(box.isExpanded && shelf.visibleItems.map(\.plainText) == ["alpha"])
        #expect(try press(53))
        #expect(box.isExpanded && shelf.query.isEmpty && shelf.visibleItems.count == 2)
        #expect(try press(53))
        #expect(!box.isExpanded)

        // Emptied with ⌫ it stays open, and more ⌫ never goes on to delete cards.
        type("a")
        type("")
        for _ in 0..<3 { #expect(try press(51)) }
        #expect(box.isExpanded && shelf.visibleItems.count == 2)
        #expect(try press(53))
        #expect(!box.isExpanded)
        #expect(try press(51))
        #expect(shelf.visibleItems.count == 1)

        // ← and → move in the text, and from its end on to the cards and back.
        _ = try app.store.save(try #require(ClipParser.parse(snapshot: ClipboardSnapshot(types: [.string], data: [.string: Data("alpha 2".utf8)]), source: .unknown)))
        _ = try app.store.save(try #require(ClipParser.parse(snapshot: ClipboardSnapshot(types: [.string], data: [.string: Data("alpha 3".utf8)]), source: .unknown)))
        shelf.prepareForShow()
        box.focus()
        let editor = try #require(box.textField.currentEditor())
        editor.string = "alpha"
        box.onQueryChange?("alpha")
        let cards = shelf.visibleItems.map(\.id)
        #expect(cards.count >= 2 && shelf.selectedID == cards[0])
        box.takeCursor()
        for range in [NSRange(location: 0, length: 0), NSRange(location: 2, length: 0), NSRange(location: 0, length: 5)] {
            editor.selectedRange = range
            #expect(try !press(123) && !press(124) && shelf.selectedID == cards[0])
        }
        editor.selectedRange = NSRange(location: 5, length: 0)
        #expect(try !press(123) && !press(49) && !press(51) && box.hasCursor)
        #expect(try press(124) && shelf.selectedID == cards[1] && !box.hasCursor)
        #expect(try press(123) && shelf.selectedID == cards[0] && !box.hasCursor)
        #expect(try press(123) && box.hasCursor)

        // On the cards, Space and ⌫ mean the card even though there is search text.
        #expect(try press(125) && !box.hasCursor && box.isExpanded && shelf.selectedID == cards[0])
        #expect(try press(49) && !box.hasCursor)
        #expect(try press(51) && shelf.visibleItems.count == cards.count - 1 && shelf.query == "alpha")
        app.performUndo()
        #expect(try press(126) && box.hasCursor)

        // A click on a card does the same, and typing leads back to the text.
        let card = try #require(shelf.railView.cardView(for: cards[1]))
        shelf.cardMouseDown(card, event: try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        #expect(!box.hasCursor && box.isExpanded && shelf.selectedID == cards[1])
        type("alph")
        #expect(box.hasCursor && shelf.visibleItems.count == cards.count)
        type("")
        #expect(box.isExpanded)

        // Without results there is nowhere to go.
        type("no such text")
        #expect(try press(125) && box.hasCursor)
        #expect(try press(53) && press(53) && !box.isExpanded)

        // Closed, it still names the kind the shelf is filtered by.
        shelf.filter(by: .text)
        #expect(!box.isExpanded && !box.filterButton.isHidden)
    }

    @Test func editingShortcutsReachTheTextFields() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = CliporaAppController(options: LaunchOptions(dataDir: dir))
        defer {
            app.store.close()
            try? FileManager.default.removeItem(at: dir)
        }
        // macOS sends these to a text field only if the main menu has them.
        let edit = try #require(NSMenu.editShortcuts().items.last?.submenu)
        let actions = Dictionary(uniqueKeysWithValues: edit.items.map { ($0.keyEquivalent, $0.action.map(NSStringFromSelector)) })
        #expect(actions == ["a": "selectAll:", "c": "copy:", "v": "paste:", "x": "cut:", "z": "undo:", "Z": "redo:"])
        #expect(edit.items.allSatisfy { $0.keyEquivalentModifierMask == .command && $0.target == nil })

        _ = try app.store.save(try #require(ClipParser.parse(snapshot: ClipboardSnapshot(types: [.string], data: [.string: Data("alpha".utf8)]), source: .unknown)))
        let shelf = app.shelfController.shelfView, box = shelf.searchBox
        func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> Bool {
            app.shelfController.handleShelfKey(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)))
        }
        shelf.prepareForShow()
        box.focus()
        #expect(try press(0, .command) && !box.hasCursor)
        let editor = try #require(box.textField.currentEditor())
        editor.string = "alpha"
        box.onQueryChange?("alpha")
        // From the cards it leads back to the text and leaves the selecting to the menu.
        #expect(try !press(0, .command) && box.hasCursor)
        editor.selectAll(nil)
        #expect(try !press(8, .command))
        // Back on the cards nothing stays selected, so ⌘C copies the card.
        #expect(try press(125) && !box.hasCursor && editor.selectedRange == NSRange(location: 5, length: 0))
    }

    @Test func pinboardDialogShowsItsLabelsInFull() throws {
        _ = NSApplication.shared
        let language = InterfaceLanguage.current
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = CliporaAppController(options: LaunchOptions(dataDir: dir))
        defer {
            InterfaceLanguage.current = language
            app.dialogController.dismissSilently()
            app.store.close()
            try? FileManager.default.removeItem(at: dir)
        }
        for current in [InterfaceLanguage.english, .chinese] {
            InterfaceLanguage.current = current
            app.dialogController.presentPinboard(isRename: false, title: "Pinboard", subtitle: "Name", initialName: "Secret",
                                                 initialColorHex: BoardColors.defaultCustomColorHex, confirmLabel: "Create") { _, _ in nil }
            let root = try #require(app.dialogController.panel.contentView)
            root.layoutSubtreeIfNeeded()
            let fields = views(NSTextField.self, in: root)
            let color = try #require(fields.first { $0.stringValue == L("颜色", "Color") })
            #expect(try color.frame.width >= #require(color.cell).cellSize.width)
            let name = try #require(fields.first { $0.isEditable }), box = try #require(name.superview)
            #expect(abs(name.frame.midY - box.bounds.midY) < 0.5 && name.frame.height == name.intrinsicContentSize.height)
        }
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
        // Language and Appearance line up column by column; the version is at the top, next to the name.
        let pickers = views(SegmentedPicker.self, in: root).map { picker in views(NSButton.self, in: picker).map { $0.convert($0.bounds, to: root).minX } }
        #expect(pickers.count == 2 && pickers[0] == pickers[1])
        let header = try #require(views(SettingsHeader.self, in: root).first)
        #expect(views(NSTextField.self, in: header).contains { $0.stringValue == AppIdentity.version })
        #expect(views(ToggleSwitch.self, in: root).contains { $0.accessibilityLabel() == "Auto-update" })
        let plain = try #require(views(ToggleSwitch.self, in: root).first { $0.accessibilityLabel() == "Always paste as plain text" })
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
        app.services = LiveSystemServices(pasteboard: pb)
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

    @Test func selectingAndDeletingSeveralCards() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = CliporaAppController(options: LaunchOptions(dataDir: dir))
        app.services = LiveSystemServices(pasteboard: NSPasteboard(name: .init("local.clipora.test.\(UUID())")))
        defer {
            app.toast.hide()
            app.store.close()
            try? FileManager.default.removeItem(at: dir)
        }
        var ids: [String] = []  // Newest first, as shown.
        for n in (0..<8).reversed() {
            let snap = ClipboardSnapshot(types: [.string], data: [.string: Data("card \(n)".utf8)])
            let captured = try #require(ClipParser.parse(snapshot: snap, source: .unknown))
            ids.insert(try app.store.save(captured).item.id, at: 0)
        }
        let controller = app.shelfController
        let shelf = controller.shelfView
        shelf.frame = NSRect(x: 0, y: 0, width: 2200, height: 318)
        shelf.layoutSubtreeIfNeeded()
        shelf.prepareForShow()
        func click(_ index: Int, _ flags: NSEvent.ModifierFlags = []) throws {
            let card = try #require(shelf.railView.cardView(for: ids[index]))
            shelf.cardMouseDown(card, event: try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: controller.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        func press(_ key: UInt16) throws -> Bool {
            controller.handleShelfKey(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: key)))
        }
        func highlighted() -> [Int] { ids.indices.filter { shelf.railView.cardView(for: ids[$0])?.isSelectedCard == true } }
        func deleteButton() -> PillButton? {
            views(PillButton.self, in: shelf).first { $0.title.contains("3") && !$0.isHiddenOrHasHiddenAncestor }
        }

        // ⌘-click adds and removes single cards; the last one always stays.
        try click(1)
        try click(1, .command)
        #expect(highlighted() == [1] && !shelf.isMultiSelecting)
        try click(3, .command)
        try click(5, .command)
        #expect(highlighted() == [1, 3, 5] && deleteButton() != nil)
        try click(3, .command)
        #expect(highlighted() == [1, 5])

        // ⇧-click selects a range from the last clicked card, in either direction.
        try click(4)
        #expect(highlighted() == [4] && deleteButton() == nil)
        try click(6, .shift)
        #expect(highlighted() == [4, 5, 6])
        try click(2, .shift)
        #expect(highlighted() == [2, 3, 4])

        // Something copied meanwhile doesn't disturb the selection. Return does nothing, Esc keeps one card.
        shelf.reloadData(preferredSelection: shelf.selectedID)
        #expect(highlighted() == [2, 3, 4])
        #expect(try press(36) && shelf.isMultiSelecting)
        #expect(try press(53))
        #expect(highlighted() == [4] && !shelf.isMultiSelecting)

        // One press deletes them all and one undo brings them back.
        try click(2, .shift)
        #expect(try press(51))
        #expect(shelf.visibleItems.map(\.id) == [0, 1, 5, 6, 7].map { ids[$0] })
        #expect(shelf.selectedID == ids[5] && !shelf.isMultiSelecting)
        app.performUndo()
        #expect(shelf.visibleItems.map(\.id) == ids)

        // On a pinboard the cards only leave the board.
        let board = try app.store.createBoard(name: "Often", colorHex: BoardColors.palette[0].hex)
        for id in ids { _ = try app.store.pin(itemID: id, toBoard: board.id) }
        shelf.reloadData()
        shelf.applyBoard(board.id)
        try click(1)
        try click(4, .command)
        try click(6, .command)
        try #require(deleteButton()).performClick(nil)
        #expect(shelf.visibleItems.map(\.id) == [0, 2, 3, 5, 7].map { ids[$0] })
        #expect(try app.store.itemCount() == 8)
        app.performUndo()
        #expect(shelf.visibleItems.map(\.id) == ids)

        // Switching boards or searching starts over.
        try click(0)
        try click(1, .command)
        shelf.applyBoard(Board.systemID)
        #expect(!shelf.isMultiSelecting)
    }

    @Test func hintsShareTheTopRowWithoutTouchingTheTabs() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = CliporaAppController(options: LaunchOptions(dataDir: dir))
        defer {
            app.store.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let shelf = app.shelfController.shelfView
        for count in 0..<9 {
            if count > 0 { _ = try app.store.createBoard(name: "Pinboard \(count)") }
            for width in [1024, 1440, 2000] as [CGFloat] {
                shelf.frame = NSRect(x: 0, y: 0, width: width, height: 318)
                shelf.reloadData()
                let plus = try #require(views(NSButton.self, in: shelf).first { $0.title == "+" })
                let hints = shelf.hintsView.convert(shelf.hintsView.bounds, to: shelf)
                #expect(hints.width == 0 || hints.minX > plus.convert(plus.bounds, to: shelf).maxX)
                #expect(hints.width == 0 || hints.maxX <= width - 20)
                let button = try #require(views(PillButton.self, in: shelf.topBar).first { !$0.isHidden } ?? views(PillButton.self, in: shelf.topBar).first)
                if !button.isHidden { #expect(hints.width == 0 || hints.maxX <= button.convert(button.bounds, to: shelf).minX) }
            }
        }
        #expect(shelf.railScroll.frame.maxY == shelf.bounds.height - 8)
    }

    @Test func hintsStayInPlaceWhenThePinboardChanges() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = CliporaAppController(options: LaunchOptions(dataDir: dir))
        defer {
            app.store.close()
            try? FileManager.default.removeItem(at: dir)
        }
        let full = try app.store.createBoard(name: "Full"), empty = try app.store.createBoard(name: "Empty")
        for text in ["alpha", "beta"] {
            let snap = ClipboardSnapshot(types: [.string], data: [.string: Data(text.utf8)])
            let item = try app.store.save(try #require(ClipParser.parse(snapshot: snap, source: .unknown))).item
            _ = try app.store.pin(itemID: item.id, toBoard: full.id)
        }
        let shelf = app.shelfController.shelfView, hints = shelf.hintsView
        /// For each column of pixels, what is drawn there.
        func columns(_ board: String) throws -> [[UInt32]] {
            shelf.applyBoard(board)
            shelf.layoutSubtreeIfNeeded()
            let rep = try #require(hints.bitmapImageRepForCachingDisplay(in: hints.bounds))
            hints.cacheDisplay(in: hints.bounds, to: rep)
            return (0..<rep.pixelsWide).map { x in
                (0..<rep.pixelsHigh).map { y in
                    var pixel = [Int](repeating: 0, count: 4)
                    rep.getPixel(&pixel, atX: x, y: y)
                    return pixel.reduce(UInt32(0)) { $0 << 8 | UInt32($1 & 255) }
                }
            }
        }
        // From wide enough for the drag hint too, down to too narrow for all of the others.
        for width in stride(from: 2000, through: 900, by: -50) as StrideThrough<CGFloat> {
            shelf.frame = NSRect(x: 0, y: 0, width: width, height: 318)
            shelf.reloadData()
            let other = try columns(empty.id), dragging = try columns(full.id)
            #expect(hints.segments.first?.isDragIcon == true)
            guard let start = other.firstIndex(where: { $0.contains { $0 != 0 } }) else { continue }
            #expect(dragging.count == other.count && dragging[start...] == other[start...], "at \(width)")
            if width == 2000 { #expect(dragging[..<start].contains { $0.contains { $0 != 0 } }) }
        }
    }

    @Test func menusOpenUpwardsWhenThereIsNoRoomBelow() {
        func top(_ y: CGFloat, _ height: CGFloat = 200) -> CGFloat {
            CliporaAppController.menuOrigin(at: NSPoint(x: 30, y: y), height: height, bottom: 0, top: 880).y
        }
        #expect(top(500) == 500)
        #expect(top(205) == 205)
        #expect(top(204) == 404)
        #expect(top(0) == 205)
        // Too little room on either side.
        #expect(top(500, 700) == 880)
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

    @Test func statusMenuShowsTheShortcutInTheNativeColumn() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = CliporaAppController(options: LaunchOptions(dataDir: dir))
        defer { app.store.close(); try? FileManager.default.removeItem(at: dir) }
        func toggleItem() throws -> NSMenuItem {
            let menu = NSMenu()
            app.rebuildStatusMenu(menu)
            return try #require(menu.items.first)
        }
        app.hotkeyResult = .registered()
        var item = try toggleItem()
        #expect(item.keyEquivalent == "p" && item.keyEquivalentModifierMask == .command && item.attributedTitle == nil)
        app.updatePreferences { $0.activation = KeyCombo(key: "Left", shift: true, ctrl: true)! }
        item = try toggleItem()
        #expect(item.keyEquivalent == "\u{F702}" && item.keyEquivalentModifierMask == [.shift, .control])
        #expect(KeyCombo(key: "F12", alt: true)?.menuKeyEquivalent == "\u{F70F}")
        app.hotkeyResult = .failed("in use")
        item = try toggleItem()
        #expect(item.keyEquivalent.isEmpty && item.title.contains("未生效"))
    }

    @Test func previewedImagesZoomTowardsThePointer() throws {
        _ = NSApplication.shared
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.5 }
        for pixels in [NSSize(width: 3456, height: 680), NSSize(width: 1290, height: 9000), NSSize(width: 40, height: 30)] {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let view = ZoomingImageView(image: NSImage(size: pixels), pixels: pixels)
            view.frame = NSRect(x: 0, y: 0, width: 800, height: 500)
            window.contentView?.addSubview(view)
            let image = try #require(view.documentView)
            // The whole image, centered.
            var shown = image.convert(image.bounds, to: view)
            #expect(!view.isZoomed && near(shown.midX, 400) && near(shown.midY, 250) && (near(shown.width, 800) || near(shown.height, 500)))

            // What is under the pointer stays there, as long as the image fills the view in that direction.
            let pointer = NSPoint(x: shown.midX + shown.width / 4, y: shown.midY + shown.height / 4)
            let before = image.convert(pointer, from: nil)
            for _ in 0..<4 { view.zoom(by: 1.4, at: pointer) }
            let after = image.convert(pointer, from: nil)
            shown = image.convert(image.bounds, to: view)
            #expect(view.isZoomed)
            if shown.width > 1600 { #expect(abs(before.x - after.x) < 2) }
            if shown.height > 1000 { #expect(abs(before.y - after.y) < 2) }

            // Never smaller than fitted, nor endlessly large.
            for _ in 0..<40 { view.zoom(by: 1.5) }
            #expect(view.magnification == view.maxMagnification)
            for _ in 0..<40 { view.zoom(by: 1 / 1.5) }
            #expect(!view.isZoomed)
            view.zoom(by: 2)
            view.zoomToFit()
            shown = image.convert(image.bounds, to: view)
            #expect(!view.isZoomed && near(shown.midX, 400) && near(shown.midY, 250))
        }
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
