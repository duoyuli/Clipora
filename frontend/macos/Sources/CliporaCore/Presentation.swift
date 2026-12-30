import Foundation

public enum InterfaceLanguage: String, Codable, CaseIterable, Sendable {
    case system, chinese, english

    public func resolved(preferred: [String] = Locale.preferredLanguages) -> Self {
        guard self == .system else { return self }
        for language in preferred {
            switch Locale(identifier: language).language.languageCode?.identifier {
            case "zh": return .chinese
            case "en": return .english
            default: continue
            }
        }
        return .english
    }

    // Clipboard processing and the UI both format messages. Resolve the locale once per change.
    private static let lock = NSLock()
    private static var active = InterfaceLanguage.chinese
    public static var current: Self {
        get { lock.withLock { active } }
        set {
            let value = newValue.resolved()
            lock.withLock { active = value }
        }
    }
}

public enum InterfaceAppearance: String, Codable, CaseIterable, Sendable {
    case system, light, dark
}

/// Only pass interface text, never user-supplied clipboard contents or pinboard names.
public func L(_ chinese: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
    InterfaceLanguage.current == .english ? english() : chinese()
}
