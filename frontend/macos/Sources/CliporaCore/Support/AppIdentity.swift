import Foundation

public enum AppIdentity {
    public static let bundleID = "io.github.duoyuli.clipora"
    public static let displayName = "Clipora"
    public static let dataDirectoryName = "Clipora"
    public static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
}
