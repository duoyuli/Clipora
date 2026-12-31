import AppKit

public struct ExcludedApp: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var bundleID: String?

    public init(name: String, bundleID: String? = nil) {
        self.name = name
        self.bundleID = bundleID
    }

    static let onePassword = ExcludedApp(name: "1Password", bundleID: "com.1password.1password")
    static let hasOnePassword = ["com.1password.1password", "com.1password.7", "com.agilebits.onepassword7",
        "com.agilebits.onepassword7.distribution", "com.agilebits.onepassword-osx",
        "com.agilebits.onepassword4"].contains { id in
            NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).contains {
                FileManager.default.fileExists(atPath: $0.path)
            }
        }

    /// Apple's Passwords app arrived in macOS 15.
    static var hasPasswordsApp: Bool {
        if #available(macOS 15, *) { return true }
        return false
    }

    static func defaults(onePasswordInstalled: Bool, hasPasswordsApp: Bool = hasPasswordsApp) -> [ExcludedApp] {
        let keychain = ExcludedApp(name: "钥匙串访问", bundleID: "com.apple.keychainaccess")
        let passwords = ExcludedApp(name: "密码", bundleID: "com.apple.Passwords")
        return (onePasswordInstalled ? [onePassword] : []) + [keychain] + (hasPasswordsApp ? [passwords] : [])
    }

    public static let defaultExcludedApps = defaults(onePasswordInstalled: hasOnePassword)

    public var displayName: String {
        switch bundleID {
        case "com.apple.keychainaccess": return L("钥匙串访问", "Keychain Access")
        case "com.apple.Passwords": return L("密码", "Passwords")
        default: return name
        }
    }

    /// Case-insensitive match on bundle id or app name. "1Password" also matches its
    /// historical bundle-id prefixes so the default entry keeps working across versions.
    public func matches(bundleID sourceBundleID: String?, appName sourceName: String) -> Bool {
        let srcBundle = sourceBundleID?.lowercased() ?? ""
        let srcName = sourceName.lowercased()
        if !srcName.isEmpty, !name.isEmpty, name.lowercased() == srcName { return true }
        if let mine = self.bundleID?.lowercased(), !mine.isEmpty, mine == srcBundle { return true }
        if name.lowercased() == "1password", !srcBundle.isEmpty,
           srcBundle.hasPrefix("com.1password.") || srcBundle.hasPrefix("com.agilebits.onepassword") {
            return true
        }
        return false
    }
}
