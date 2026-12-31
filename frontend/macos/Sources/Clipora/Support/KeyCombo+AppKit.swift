import AppKit
import Carbon
import CliporaCore

/// Convert NSEvent modifier flags to the four independent modifiers we care about.
func modifierSet(from flags: NSEvent.ModifierFlags) -> Set<Modifier> {
    let cleaned = flags.intersection([.shift, .option, .control, .command])
    var set = Set<Modifier>()
    if cleaned.contains(.shift) { set.insert(.shift) }
    if cleaned.contains(.option) { set.insert(.alt) }
    if cleaned.contains(.control) { set.insert(.ctrl) }
    if cleaned.contains(.command) { set.insert(.meta) }
    return set
}

/// Apply Carbon-equivalent validation for recorded combos, normalizing keypad Enter → Return.
func normalizedKeyCode(_ keyCode: UInt16) -> UInt32 {
    keyCode == 76 ? UInt32(kVK_Return) : UInt32(keyCode)
}

extension KeyCombo {
    init(event: NSEvent) {
        let modifiers = modifierSet(from: event.modifierFlags)
        self.init(keyCode: normalizedKeyCode(event.keyCode), meta: modifiers.contains(.meta), shift: modifiers.contains(.shift),
                  alt: modifiers.contains(.alt), ctrl: modifiers.contains(.ctrl))
    }

    var modifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if meta { flags.insert(.command) }
        if shift { flags.insert(.shift) }
        if alt { flags.insert(.option) }
        if ctrl { flags.insert(.control) }
        return flags
    }

    /// The key as `NSMenuItem` expects it, so macOS draws and aligns the shortcut itself.
    var menuKeyEquivalent: String? {
        guard let token = keyCap?.token else { return nil }
        if token.count == 1 { return token.lowercased() }
        if token.hasPrefix("F"), let number = Int(token.dropFirst()) {
            return UnicodeScalar(NSF1FunctionKey + number - 1).map(String.init)
        }
        let keys = ["Left": NSLeftArrowFunctionKey, "Right": NSRightArrowFunctionKey, "Up": NSUpArrowFunctionKey, "Down": NSDownArrowFunctionKey,
                    "Home": NSHomeFunctionKey, "End": NSEndFunctionKey, "PageUp": NSPageUpFunctionKey, "PageDown": NSPageDownFunctionKey]
        return keys[token].flatMap(UnicodeScalar.init).map(String.init)
    }
}
