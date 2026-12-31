import Testing
import Foundation
import AppKit
import Carbon
@testable import CliporaCore

@Suite("App paths, launch options and hotkeys")
struct AppPathsHotkeyTests {

    @Test("data dir precedence: --data-dir > CLIPORA_DATA_DIR > default")
    func dataDirResolution() {
        let defaultPaths = AppPaths.resolve(arguments: ["Clipora"], environment: [:])
        #expect(defaultPaths.dataDir.path == NSHomeDirectory() + "/Library/Application Support/Clipora")
        #expect(defaultPaths.databaseURL.lastPathComponent == "clipora.sqlite")
        #expect(defaultPaths.attachmentsDirectory.lastPathComponent == "attachments")

        let envPaths = AppPaths.resolve(arguments: ["Clipora"], environment: ["CLIPORA_DATA_DIR": "/tmp/clipora-env-test"])
        #expect(envPaths.dataDir.path == "/tmp/clipora-env-test")
        #expect(envPaths.databaseURL.path == "/tmp/clipora-env-test/clipora.sqlite")
        #expect(envPaths.attachmentsDirectory.path == "/tmp/clipora-env-test/attachments")

        let argPaths = AppPaths.resolve(arguments: ["Clipora", "--data-dir", "/tmp/clipora-arg-test"], environment: ["CLIPORA_DATA_DIR": "/tmp/clipora-env-test"])
        #expect(argPaths.dataDir.path == "/tmp/clipora-arg-test")

        let eqPaths = AppPaths.resolve(arguments: ["Clipora", "--data-dir=/tmp/clipora-eq-test"], environment: [:])
        #expect(eqPaths.dataDir.path == "/tmp/clipora-eq-test")

        // Empty env is ignored; missing --data-dir value is ignored.
        let emptyEnv = AppPaths.resolve(arguments: ["Clipora"], environment: ["CLIPORA_DATA_DIR": "   "])
        #expect(emptyEnv.dataDir == AppPaths.defaultDataDir())
        let missingValue = AppPaths.resolve(arguments: ["Clipora", "--data-dir"], environment: ["CLIPORA_DATA_DIR": "/tmp/clipora-env-test"])
        #expect(missingValue.dataDir.path == "/tmp/clipora-env-test")
        // Tilde expansion
        let tilde = AppPaths.resolve(arguments: ["Clipora", "--data-dir", "~/clipora-tilde-test"], environment: [:])
        #expect(tilde.dataDir.path.hasPrefix(NSHomeDirectory()))
        #expect(tilde.dataDir.lastPathComponent == "clipora-tilde-test")
    }

    @Test("launch options parse --open-prefs and --open-shelf")
    func launchOptions() {
        let opts = LaunchOptions.parse(arguments: ["Clipora", "--data-dir", "/tmp/clipora-launch", "--open-prefs", "--open-shelf"], environment: [:])
        #expect(opts.dataDir.path == "/tmp/clipora-launch")
        #expect(opts.openPrefs)
        #expect(opts.openShelf)
        #expect(opts.paths.dataDir == opts.dataDir)

        let envOnly = LaunchOptions.parse(arguments: ["Clipora"], environment: ["CLIPORA_DATA_DIR": "/tmp/clipora-env-launch"])
        #expect(envOnly.dataDir.path == "/tmp/clipora-env-launch")
        #expect(!envOnly.openPrefs)
        #expect(!envOnly.openShelf)
    }

    @Test("key combo mapping, display labels and defaults")
    func keyCombos() throws {
        #expect(KeyCombo.defaultActivation.displayLabel == "⌘P")
        #expect(KeyCombo.defaultActivation.keyCode == UInt32(kVK_ANSI_P))
        #expect(KeyCombo.defaultActivation.carbonModifiers == UInt32(cmdKey))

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
    }
}
