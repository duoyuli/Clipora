import Carbon

public struct KeyCap: Equatable, Hashable, Sendable {
    public let keyCode: UInt32
    public let token: String
    public let label: String
    public let isReserved: Bool

    public init(keyCode: UInt32, token: String, label: String, isReserved: Bool = false) {
        self.keyCode = keyCode
        self.token = token
        self.label = label
        self.isReserved = isReserved
    }
}

/// Mapping between Carbon virtual key codes and canonical display tokens/labels.
/// Covers the main-keyboard letters, digits, common punctuation, arrows, Esc/Return/Tab/
/// Space/Delete and F1–F12 — enough for global shortcuts and the shortcut recorder.
public enum KeyCaps {
    public static let all: [KeyCap] = [
        // Letters
        KeyCap(keyCode: UInt32(kVK_ANSI_A), token: "A", label: "A"),
        KeyCap(keyCode: UInt32(kVK_ANSI_B), token: "B", label: "B"),
        KeyCap(keyCode: UInt32(kVK_ANSI_C), token: "C", label: "C"),
        KeyCap(keyCode: UInt32(kVK_ANSI_D), token: "D", label: "D"),
        KeyCap(keyCode: UInt32(kVK_ANSI_E), token: "E", label: "E"),
        KeyCap(keyCode: UInt32(kVK_ANSI_F), token: "F", label: "F"),
        KeyCap(keyCode: UInt32(kVK_ANSI_G), token: "G", label: "G"),
        KeyCap(keyCode: UInt32(kVK_ANSI_H), token: "H", label: "H"),
        KeyCap(keyCode: UInt32(kVK_ANSI_I), token: "I", label: "I"),
        KeyCap(keyCode: UInt32(kVK_ANSI_J), token: "J", label: "J"),
        KeyCap(keyCode: UInt32(kVK_ANSI_K), token: "K", label: "K"),
        KeyCap(keyCode: UInt32(kVK_ANSI_L), token: "L", label: "L"),
        KeyCap(keyCode: UInt32(kVK_ANSI_M), token: "M", label: "M"),
        KeyCap(keyCode: UInt32(kVK_ANSI_N), token: "N", label: "N"),
        KeyCap(keyCode: UInt32(kVK_ANSI_O), token: "O", label: "O"),
        KeyCap(keyCode: UInt32(kVK_ANSI_P), token: "P", label: "P"),
        KeyCap(keyCode: UInt32(kVK_ANSI_Q), token: "Q", label: "Q"),
        KeyCap(keyCode: UInt32(kVK_ANSI_R), token: "R", label: "R"),
        KeyCap(keyCode: UInt32(kVK_ANSI_S), token: "S", label: "S"),
        KeyCap(keyCode: UInt32(kVK_ANSI_T), token: "T", label: "T"),
        KeyCap(keyCode: UInt32(kVK_ANSI_U), token: "U", label: "U"),
        KeyCap(keyCode: UInt32(kVK_ANSI_V), token: "V", label: "V"),
        KeyCap(keyCode: UInt32(kVK_ANSI_W), token: "W", label: "W"),
        KeyCap(keyCode: UInt32(kVK_ANSI_X), token: "X", label: "X"),
        KeyCap(keyCode: UInt32(kVK_ANSI_Y), token: "Y", label: "Y"),
        KeyCap(keyCode: UInt32(kVK_ANSI_Z), token: "Z", label: "Z"),
        // Digits
        KeyCap(keyCode: UInt32(kVK_ANSI_0), token: "0", label: "0"),
        KeyCap(keyCode: UInt32(kVK_ANSI_1), token: "1", label: "1"),
        KeyCap(keyCode: UInt32(kVK_ANSI_2), token: "2", label: "2"),
        KeyCap(keyCode: UInt32(kVK_ANSI_3), token: "3", label: "3"),
        KeyCap(keyCode: UInt32(kVK_ANSI_4), token: "4", label: "4"),
        KeyCap(keyCode: UInt32(kVK_ANSI_5), token: "5", label: "5"),
        KeyCap(keyCode: UInt32(kVK_ANSI_6), token: "6", label: "6"),
        KeyCap(keyCode: UInt32(kVK_ANSI_7), token: "7", label: "7"),
        KeyCap(keyCode: UInt32(kVK_ANSI_8), token: "8", label: "8"),
        KeyCap(keyCode: UInt32(kVK_ANSI_9), token: "9", label: "9"),
        // Punctuation (main keyboard)
        KeyCap(keyCode: UInt32(kVK_ANSI_Equal), token: "=", label: "="),
        KeyCap(keyCode: UInt32(kVK_ANSI_Minus), token: "-", label: "-"),
        KeyCap(keyCode: UInt32(kVK_ANSI_RightBracket), token: "]", label: "]"),
        KeyCap(keyCode: UInt32(kVK_ANSI_LeftBracket), token: "[", label: "["),
        KeyCap(keyCode: UInt32(kVK_ANSI_Quote), token: "'", label: "'"),
        KeyCap(keyCode: UInt32(kVK_ANSI_Semicolon), token: ";", label: ";"),
        KeyCap(keyCode: UInt32(kVK_ANSI_Backslash), token: "\\", label: "\\"),
        KeyCap(keyCode: UInt32(kVK_ANSI_Comma), token: ",", label: ","),
        KeyCap(keyCode: UInt32(kVK_ANSI_Slash), token: "/", label: "/"),
        KeyCap(keyCode: UInt32(kVK_ANSI_Period), token: ".", label: "."),
        KeyCap(keyCode: UInt32(kVK_ANSI_Grave), token: "`", label: "`"),
        // Control keys — Enter/Space/Esc/Backspace/Tab are reserved
        KeyCap(keyCode: UInt32(kVK_Return), token: "Return", label: "↩", isReserved: true),
        KeyCap(keyCode: UInt32(kVK_Tab), token: "Tab", label: "⇥", isReserved: true),
        KeyCap(keyCode: UInt32(kVK_Space), token: "Space", label: "Space", isReserved: true),
        KeyCap(keyCode: UInt32(kVK_Delete), token: "Delete", label: "⌫", isReserved: true),
        KeyCap(keyCode: UInt32(kVK_ForwardDelete), token: "ForwardDelete", label: "⌦", isReserved: true),
        KeyCap(keyCode: UInt32(kVK_Escape), token: "Escape", label: "⎋", isReserved: true),
        // Arrows
        KeyCap(keyCode: UInt32(kVK_LeftArrow), token: "Left", label: "←"),
        KeyCap(keyCode: UInt32(kVK_RightArrow), token: "Right", label: "→"),
        KeyCap(keyCode: UInt32(kVK_UpArrow), token: "Up", label: "↑"),
        KeyCap(keyCode: UInt32(kVK_DownArrow), token: "Down", label: "↓"),
        // Navigation
        KeyCap(keyCode: UInt32(kVK_Home), token: "Home", label: "↖"),
        KeyCap(keyCode: UInt32(kVK_End), token: "End", label: "↘"),
        KeyCap(keyCode: UInt32(kVK_PageUp), token: "PageUp", label: "⇞"),
        KeyCap(keyCode: UInt32(kVK_PageDown), token: "PageDown", label: "⇟"),
        // Function keys
        KeyCap(keyCode: UInt32(kVK_F1), token: "F1", label: "F1"),
        KeyCap(keyCode: UInt32(kVK_F2), token: "F2", label: "F2"),
        KeyCap(keyCode: UInt32(kVK_F3), token: "F3", label: "F3"),
        KeyCap(keyCode: UInt32(kVK_F4), token: "F4", label: "F4"),
        KeyCap(keyCode: UInt32(kVK_F5), token: "F5", label: "F5"),
        KeyCap(keyCode: UInt32(kVK_F6), token: "F6", label: "F6"),
        KeyCap(keyCode: UInt32(kVK_F7), token: "F7", label: "F7"),
        KeyCap(keyCode: UInt32(kVK_F8), token: "F8", label: "F8"),
        KeyCap(keyCode: UInt32(kVK_F9), token: "F9", label: "F9"),
        KeyCap(keyCode: UInt32(kVK_F10), token: "F10", label: "F10"),
        KeyCap(keyCode: UInt32(kVK_F11), token: "F11", label: "F11"),
        KeyCap(keyCode: UInt32(kVK_F12), token: "F12", label: "F12")
    ]

    private static let byTokenMap: [String: KeyCap] = {
        var map: [String: KeyCap] = [:]
        for cap in all {
            map[cap.token.lowercased()] = cap
            map[cap.label.lowercased()] = cap
        }
        // Convenience aliases
        let aliases: [String: String] = [
            "enter": "Return", "esc": "Escape", "backspace": "Delete", "delete": "Delete",
            "spacebar": "Space", "space": "Space", "leftarrow": "Left", "rightarrow": "Right",
            "uparrow": "Up", "downarrow": "Down", "left": "Left", "right": "Right", "up": "Up", "down": "Down"
        ]
        for (alias, canonical) in aliases {
            if let cap = all.first(where: { $0.token == canonical }) { map[alias] = cap }
        }
        return map
    }()

    private static let byCodeMap: [UInt32: KeyCap] = {
        var map: [UInt32: KeyCap] = [:]
        for cap in all where map[cap.keyCode] == nil { map[cap.keyCode] = cap }
        return map
    }()

    /// Virtual key codes that only represent modifier keys and cannot start a shortcut.
    public static let modifierKeyCodes: Set<UInt32> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]

    public static func byToken(_ token: String) -> KeyCap? {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return byTokenMap[t]
    }

    public static func byKeyCode(_ keyCode: UInt32) -> KeyCap? {
        byCodeMap[keyCode]
    }
}
