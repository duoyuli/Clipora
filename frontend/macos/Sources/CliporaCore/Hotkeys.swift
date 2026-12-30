//
//  Hotkeys.swift
//  CliporaCore
//
//  Key combination model, Carbon key-code mapping, display labels, recording validation
//  (E-3 / AC-54 / AC-56), conflict alternatives (E-2 / AC-55) and a read-only probe for
//  the legacy Paste app occupying ⇧⌘V.
//

import Foundation
import AppKit
import Carbon

// MARK: - Modifier

public enum Modifier: String, Codable, CaseIterable, Sendable {
    case shift
    case alt
    case ctrl
    case meta

    public var symbol: String {
        switch self {
        case .shift: return "⇧"
        case .alt: return "⌥"
        case .ctrl: return "⌃"
        case .meta: return "⌘"
        }
    }

    public var displayName: String {
        switch self {
        case .shift: return "⇧ Shift"
        case .alt: return "⌥ Option"
        case .ctrl: return "⌃ Control"
        case .meta: return "⌘ Command"
        }
    }

    /// Carbon modifier flag for `RegisterEventHotKey` (via Carbon constants).
    public var carbonMask: UInt32 {
        switch self {
        case .shift: return UInt32(shiftKey)
        case .alt: return UInt32(optionKey)
        case .ctrl: return UInt32(controlKey)
        case .meta: return UInt32(cmdKey)
        }
    }
}

// MARK: - Key caps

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
        // Control keys — Enter/Space/Esc/Backspace/Tab are reserved (E-3)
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

// MARK: - KeyCombo

public struct KeyCombo: Codable, Equatable, Hashable, Sendable {
    public var keyCode: UInt32
    public var meta: Bool
    public var shift: Bool
    public var alt: Bool
    public var ctrl: Bool

    public init(keyCode: UInt32, meta: Bool = false, shift: Bool = false, alt: Bool = false, ctrl: Bool = false) {
        self.keyCode = keyCode
        self.meta = meta
        self.shift = shift
        self.alt = alt
        self.ctrl = ctrl
    }

    /// Build a combo from a canonical key token/label such as "V", "P", "1", "←", "F5".
    public init?(key: String, meta: Bool = false, shift: Bool = false, alt: Bool = false, ctrl: Bool = false) {
        guard let cap = KeyCaps.byToken(key) else { return nil }
        self.init(keyCode: cap.keyCode, meta: meta, shift: shift, alt: alt, ctrl: ctrl)
    }

    public init?(modifiers: [Modifier], key: String) {
        guard let cap = KeyCaps.byToken(key) else { return nil }
        self.init(
            keyCode: cap.keyCode,
            meta: modifiers.contains(.meta),
            shift: modifiers.contains(.shift),
            alt: modifiers.contains(.alt),
            ctrl: modifiers.contains(.ctrl)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case keyCode, meta, shift, alt, ctrl
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyCode = try c.decode(UInt32.self, forKey: .keyCode)
        meta = (try? c.decodeIfPresent(Bool.self, forKey: .meta)) ?? false
        shift = (try? c.decodeIfPresent(Bool.self, forKey: .shift)) ?? false
        alt = (try? c.decodeIfPresent(Bool.self, forKey: .alt)) ?? false
        ctrl = (try? c.decodeIfPresent(Bool.self, forKey: .ctrl)) ?? false
    }

    public var keyCap: KeyCap? { KeyCaps.byKeyCode(keyCode) }
    public var keyLabel: String { keyCap?.label ?? "?" }
    public var keyToken: String { keyCap?.token ?? "?" }

    /// Modifiers in display order: ⌃ ⌥ ⇧ ⌘.
    public var modifiers: [Modifier] {
        var result: [Modifier] = []
        if ctrl { result.append(.ctrl) }
        if alt { result.append(.alt) }
        if shift { result.append(.shift) }
        if meta { result.append(.meta) }
        return result
    }

    public var modifierSymbols: String { modifiers.map(\.symbol).joined() }

    /// Display label, e.g. "⇧⌘V", "⌥⇧P", "⌃⌥V".
    public var displayLabel: String { modifierSymbols + keyLabel }

    /// E-3: at least one of ⌘ / ⌥ / ⌃ is required (⇧ alone is not enough).
    public var hasRequiredModifier: Bool { meta || alt || ctrl }

    public var isReservedKey: Bool { keyCap?.isReserved ?? false }

    /// Carbon modifier mask for `RegisterEventHotKey`.
    public var carbonModifiers: UInt32 {
        var mask: UInt32 = 0
        if shift { mask |= Modifier.shift.carbonMask }
        if alt { mask |= Modifier.alt.carbonMask }
        if ctrl { mask |= Modifier.ctrl.carbonMask }
        if meta { mask |= Modifier.meta.carbonMask }
        return mask
    }

    /// Default global activation: ⇧⌘V.
    public static let defaultActivation = KeyCombo(keyCode: UInt32(kVK_ANSI_V), meta: true, shift: true)

    /// Conflict alternates when the legacy Paste keeps ⇧⌘V (E-2): first ⇧⌥P, then ⇧⌥V, then ⌃⌥V.
    /// (Display labels: ⌥⇧P, ⌥⇧V, ⌃⌥V.)
    public static let conflictAlternatives: [KeyCombo] = [
        KeyCombo(keyCode: UInt32(kVK_ANSI_P), shift: true, alt: true),
        KeyCombo(keyCode: UInt32(kVK_ANSI_V), shift: true, alt: true),
        KeyCombo(keyCode: UInt32(kVK_ANSI_V), alt: true, ctrl: true)
    ]

    public static let firstConflictAlternative: KeyCombo = conflictAlternatives[0]
}

// MARK: - Validation

public enum KeyComboValidationError: Error, Equatable, LocalizedError, Sendable {
    case missingModifier
    case modifierKeyOnly
    case reservedKey(String)

    public var message: String {
        switch self {
        case .missingModifier:
            return L("请至少按住 ⌘、⌥ 或 ⌃ 中的一个修饰键，再按其他按键。", "Hold ⌘, ⌥ or ⌃ and press another key.")
        case .modifierKeyOnly:
            return L("请按下包含普通按键的组合（例如 ⌥⇧P）。", "Include a regular key, for example ⌥⇧P.")
        case .reservedKey(let label):
            return L("按键「\(label)」留给了粘贴、选择或关闭操作，请换一个组合（例如 ⌥⇧P）。", "\(label) is reserved for pasting, selection or closing. Try ⌥⇧P.")
        }
    }

    public var errorDescription: String? { message }
}

public enum KeyComboValidator {
    /// Validate a recorded global activation shortcut against E-3 and E-2 constraints.
    /// Esc during recording is handled by the recorder UI (cancel, keep old combo).
    public static func validate(_ combo: KeyCombo) -> KeyComboValidationError? {
        if KeyCaps.modifierKeyCodes.contains(combo.keyCode) { return .modifierKeyOnly }
        if !combo.hasRequiredModifier { return .missingModifier }
        if let cap = KeyCaps.byKeyCode(combo.keyCode), cap.isReserved {
            return .reservedKey(cap.label)
        }
        return nil
    }
}

// MARK: - Legacy Paste conflict probe

/// Read-only probe for the legacy Paste 2.4.4 app. Never reads/writes its preferences or data,
/// never activates or terminates it; only checks whether a process with the legacy bundle id
/// is currently running so the UI can avoid claiming ⇧⌘V (E-2, E-16, AC-55).
public enum LegacyPaste {
    public static let bundleID = AppIdentity.legacyBundleID
    public static let appName = "Paste"
    public static let defaultActivation: KeyCombo = KeyCombo(
        keyCode: UInt32(kVK_ANSI_V), meta: true, shift: true
    )

    /// True when a running application reports the legacy bundle identifier.
    public static func isRunning() -> Bool {
        !runningProcessIdentifiers().isEmpty
    }

    public static func runningProcessIdentifiers() -> [pid_t] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier)
    }
}

public struct HotkeyConflictInfo: Equatable, Sendable {
    public let combo: KeyCombo
    public let legacyPasteRunning: Bool
    public let alternatives: [KeyCombo]

    public init(combo: KeyCombo, legacyPasteRunning: Bool, alternatives: [KeyCombo] = KeyCombo.conflictAlternatives) {
        self.combo = combo
        self.legacyPasteRunning = legacyPasteRunning
        self.alternatives = alternatives
    }

    public var hasConflict: Bool {
        legacyPasteRunning && combo == LegacyPaste.defaultActivation
    }

    public var message: String? {
        guard hasConflict else { return nil }
        let altText = alternatives.map(\.displayLabel).joined(separator: "、")
        return L("检测到旧版 Paste 正在运行并占用 \(combo.displayLabel)，本应用不会抢占。可改用：\(altText)。", "Paste is using \(combo.displayLabel). Try \(altText).")
    }

    /// Pure helper for tests and services: combine a combo with whether legacy Paste is running.
    public static func probe(combo: KeyCombo, legacyPasteRunning: Bool) -> HotkeyConflictInfo {
        HotkeyConflictInfo(combo: combo, legacyPasteRunning: legacyPasteRunning, alternatives: KeyCombo.conflictAlternatives)
    }
}
