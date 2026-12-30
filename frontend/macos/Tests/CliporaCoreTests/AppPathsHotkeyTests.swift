import Testing
import Foundation
import AppKit
import Carbon
@testable import CliporaCore

@Suite("App paths, launch options and hotkeys")
struct AppPathsHotkeyTests {

    @Test("Prefer a Clipora library, reuse a previous database on upgrade")
    func libraryUpgrade() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let old = AppPaths(dataDir: root.appendingPathComponent("PasteNative", isDirectory: true))
        let current = root.appendingPathComponent("Clipora", isDirectory: true)
        try old.ensureDirectories()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(AppPaths.defaultDataDir(in: root) == current)
        try Data().write(to: old.databaseURL)
        #expect(AppPaths.defaultDataDir(in: root) == old.dataDir)
        try AppPaths(dataDir: current).ensureDirectories()
        #expect(AppPaths.defaultDataDir(in: root) == current)
    }

    @Test("data dir precedence: --data-dir > CLIPORA_DATA_DIR > default")
    func dataDirResolution() {
        let defaultPaths = AppPaths.resolve(arguments: ["Clipora"], environment: [:])
        #expect(defaultPaths.dataDir == AppPaths.defaultDataDir())
        #expect(defaultPaths.databaseURL.lastPathComponent == "paste.sqlite")
        #expect(defaultPaths.attachmentsDirectory.lastPathComponent == "attachments")
        #expect(!defaultPaths.dataDir.path.contains("com.wiheads.paste"))

        let envPaths = AppPaths.resolve(arguments: ["Clipora"], environment: ["CLIPORA_DATA_DIR": "/tmp/pn-env-test"])
        #expect(envPaths.dataDir.path == "/tmp/pn-env-test")
        #expect(envPaths.databaseURL.path == "/tmp/pn-env-test/paste.sqlite")
        #expect(envPaths.attachmentsDirectory.path == "/tmp/pn-env-test/attachments")

        let argPaths = AppPaths.resolve(arguments: ["Clipora", "--data-dir", "/tmp/pn-arg-test"], environment: ["CLIPORA_DATA_DIR": "/tmp/pn-env-test"])
        #expect(argPaths.dataDir.path == "/tmp/pn-arg-test")

        let eqPaths = AppPaths.resolve(arguments: ["Clipora", "--data-dir=/tmp/pn-eq-test"], environment: [:])
        #expect(eqPaths.dataDir.path == "/tmp/pn-eq-test")

        // Empty env is ignored; missing --data-dir value is ignored.
        let emptyEnv = AppPaths.resolve(arguments: ["Clipora"], environment: ["CLIPORA_DATA_DIR": "   "])
        #expect(emptyEnv.dataDir == AppPaths.defaultDataDir())
        let missingValue = AppPaths.resolve(arguments: ["Clipora", "--data-dir"], environment: ["CLIPORA_DATA_DIR": "/tmp/pn-env-test"])
        #expect(missingValue.dataDir.path == "/tmp/pn-env-test")
        // Tilde expansion
        let tilde = AppPaths.resolve(arguments: ["Clipora", "--data-dir", "~/pn-tilde-test"], environment: [:])
        #expect(tilde.dataDir.path.hasPrefix(NSHomeDirectory()))
        #expect(tilde.dataDir.lastPathComponent == "pn-tilde-test")
    }

    @Test("launch options parse --open-prefs and --open-shelf")
    func launchOptions() {
        let opts = LaunchOptions.parse(arguments: ["Clipora", "--data-dir", "/tmp/pn-launch", "--open-prefs", "--open-shelf"], environment: [:])
        #expect(opts.dataDir.path == "/tmp/pn-launch")
        #expect(opts.openPrefs)
        #expect(opts.openShelf)
        #expect(opts.paths.dataDir == opts.dataDir)
        #expect(opts.rawArguments.contains("--open-shelf"))

        let envOnly = LaunchOptions.parse(arguments: ["Clipora"], environment: ["CLIPORA_DATA_DIR": "/tmp/pn-env-launch"])
        #expect(envOnly.dataDir.path == "/tmp/pn-env-launch")
        #expect(!envOnly.openPrefs)
        #expect(!envOnly.openShelf)
    }

    @Test("key combo mapping, display labels and defaults")
    func keyCombos() throws {
        #expect(KeyCombo.defaultActivation.displayLabel == "⇧⌘V")
        #expect(KeyCombo.defaultActivation.keyToken == "V")
        #expect(KeyCombo.defaultActivation.carbonModifiers == Modifier.shift.carbonMask | Modifier.meta.carbonMask)
        #expect(KeyCombo.defaultActivation.carbonModifiers == UInt32(shiftKey) | UInt32(cmdKey))

        #expect(KeyCombo.conflictAlternatives.map(\.displayLabel) == ["⌥⇧P", "⌥⇧V", "⌃⌥V"])
        #expect(KeyCombo.firstConflictAlternative.displayLabel == "⌥⇧P")
        #expect(Preferences().activationAlternatives == KeyCombo.conflictAlternatives)

        // Main keyboard letters/digits/arrows/control keys
        let v = try #require(KeyCombo(key: "v", meta: true))
        #expect(v.keyCode == UInt32(kVK_ANSI_V))
        #expect(v.displayLabel == "⌘V")
        #expect(try #require(KeyCombo(key: "1")).keyCode == UInt32(kVK_ANSI_1))
        #expect(try #require(KeyCombo(key: "0")).keyCode == UInt32(kVK_ANSI_0))
        #expect(try #require(KeyCombo(key: "←")).keyCode == UInt32(kVK_LeftArrow))
        #expect(try #require(KeyCombo(key: "return")).keyLabel == "↩")
        #expect(try #require(KeyCombo(key: "esc")).keyLabel == "⎋")
        #expect(try #require(KeyCombo(key: "space")).keyLabel == "Space")
        #expect(try #require(KeyCombo(key: "backspace")).keyLabel == "⌫")
        #expect(try #require(KeyCombo(key: "tab")).keyLabel == "⇥")
        #expect(KeyCombo(key: "NotAKey") == nil)

        let custom = KeyCombo(keyCode: UInt32(kVK_ANSI_P), meta: false, shift: true, alt: true, ctrl: false)
        #expect(custom.modifiers == [.alt, .shift])
        #expect(custom.modifierSymbols == "⌥⇧")
        #expect(custom.displayLabel == "⌥⇧P")
        #expect(custom.carbonModifiers == UInt32(optionKey) | UInt32(shiftKey))

        // Codable round-trip
        let data = try JSONEncoder().encode(custom)
        #expect(try JSONDecoder().decode(KeyCombo.self, from: data) == custom)
        // Partial JSON defaults flags to false
        let partial = try JSONDecoder().decode(KeyCombo.self, from: Data(#"{"keyCode": 35, "meta": true}"#.utf8))
        #expect(partial.displayLabel == "⌘P")
    }

    @Test("recording validation enforces modifier and reserved keys")
    func recordingValidation() throws {
        let prefs = Preferences()
        #expect(prefs.validateActivation(KeyCombo.defaultActivation) == nil)
        #expect(prefs.validateActivation(try #require(KeyCombo(key: "P", shift: true, alt: true))) == nil)
        #expect(prefs.validateActivation(try #require(KeyCombo(key: "V", shift: true, alt: true))) == nil)
        #expect(prefs.validateActivation(try #require(KeyCombo(key: "V", alt: true, ctrl: true))) == nil)

        // No required modifier (none or Shift only)
        #expect(prefs.validateActivation(try #require(KeyCombo(key: "V"))) == .missingModifier)
        #expect(prefs.validateActivation(try #require(KeyCombo(key: "V", shift: true))) == .missingModifier)
        #expect(KeyComboValidationError.missingModifier.message.contains("⌘、⌥ 或 ⌃"))

        // Reserved keys, even with Command
        #expect(prefs.validateActivation(try #require(KeyCombo(key: "Return", meta: true))) == .reservedKey("↩"))
        #expect(prefs.validateActivation(try #require(KeyCombo(key: "Space", meta: true))) == .reservedKey("Space"))
        #expect(prefs.validateActivation(try #require(KeyCombo(key: "Escape", meta: true))) == .reservedKey("⎋"))
        #expect(prefs.validateActivation(try #require(KeyCombo(key: "Delete", meta: true))) == .reservedKey("⌫"))
        #expect(prefs.validateActivation(try #require(KeyCombo(key: "Tab", meta: true))) == .reservedKey("⇥"))

        #expect(prefs.validateActivation(try #require(KeyCombo(key: "3", alt: true))) == nil)
        #expect(prefs.validateActivation(try #require(KeyCombo(key: "P", alt: true))) == nil)

        // Modifier-only key code
        #expect(prefs.validateActivation(KeyCombo(keyCode: 55, meta: true)) == .modifierKeyOnly)

        // setActivation throws and retains old value; valid update persists
        var p = Preferences()
        #expect(throws: KeyComboValidationError.missingModifier) {
            try p.setActivation(try #require(KeyCombo(key: "V")))
        }
        #expect(p.activation == KeyCombo.defaultActivation)
        let altP = try #require(KeyCombo(key: "P", shift: true, alt: true))
        try p.setActivation(altP)
        #expect(p.activation == altP)
    }

    @Test("legacy Paste probe is read-only and suggests alternatives on ⇧⌘V only")
    func legacyConflictInfo() {
        #expect(LegacyPaste.bundleID == "com.wiheads.paste")
        #expect(LegacyPaste.defaultActivation == KeyCombo.defaultActivation)
        // Read-only probe returns a bool without side effects.
        _ = LegacyPaste.isRunning()

        let conflict = HotkeyConflictInfo.probe(combo: .defaultActivation, legacyPasteRunning: true)
        #expect(conflict.hasConflict)
        #expect(conflict.alternatives.map(\.displayLabel) == ["⌥⇧P", "⌥⇧V", "⌃⌥V"])
        let message = conflict.message ?? ""
        #expect(message.contains("⇧⌘V"))
        #expect(message.contains("⌥⇧P"))
        #expect(message.contains("不会抢占"))

        let notRunning = HotkeyConflictInfo.probe(combo: .defaultActivation, legacyPasteRunning: false)
        #expect(!notRunning.hasConflict)
        #expect(notRunning.message == nil)
        let altCombo = KeyCombo.firstConflictAlternative
        #expect(!HotkeyConflictInfo.probe(combo: altCombo, legacyPasteRunning: true).hasConflict)
    }
}
