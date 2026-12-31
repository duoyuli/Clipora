//
//  KeyCombo.swift
//  CliporaCore
//
//  A key combination, its display label and the rules a recorded one must meet.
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

    /// Display label, e.g. "⌘P", "⌥⇧P", "⌃⌥V".
    public var displayLabel: String { modifierSymbols + keyLabel }

    /// At least one of ⌘ / ⌥ / ⌃ is required (⇧ alone is not enough).
    public var hasRequiredModifier: Bool { meta || alt || ctrl }

    /// Carbon modifier mask for `RegisterEventHotKey`.
    public var carbonModifiers: UInt32 {
        var mask: UInt32 = 0
        if shift { mask |= Modifier.shift.carbonMask }
        if alt { mask |= Modifier.alt.carbonMask }
        if ctrl { mask |= Modifier.ctrl.carbonMask }
        if meta { mask |= Modifier.meta.carbonMask }
        return mask
    }

    /// Opens Clipora unless the user records another one: ⌘P.
    public static let defaultActivation = KeyCombo(keyCode: UInt32(kVK_ANSI_P), meta: true)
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
    /// Validate a recorded global activation shortcut.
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
