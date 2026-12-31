import Foundation

/// Parsed launch options.
///   --data-dir <path> | --data-dir=<path>   isolated data directory (highest precedence)
///   CLIPORA_DATA_DIR                    isolated data directory (env, second precedence)
///   --open-prefs                             open the preferences window on launch
///   --open-shelf                             show the shelf on launch
/// Unknown arguments are ignored.
public struct LaunchOptions: Equatable, Sendable {
    public let dataDir: URL
    public let openPrefs: Bool
    public let openShelf: Bool

    public var paths: AppPaths { AppPaths(dataDir: dataDir) }

    public init(dataDir: URL, openPrefs: Bool = false, openShelf: Bool = false) {
        self.dataDir = dataDir
        self.openPrefs = openPrefs
        self.openShelf = openShelf
    }

    public static func parse(arguments: [String] = CommandLine.arguments,
                             environment: [String: String] = ProcessInfo.processInfo.environment) -> LaunchOptions {
        let paths = AppPaths.resolve(arguments: arguments, environment: environment)
        var openPrefs = false
        var openShelf = false
        for arg in arguments {
            switch arg {
            case "--open-prefs":
                openPrefs = true
            case "--open-shelf":
                openShelf = true
            default:
                break
            }
        }
        return LaunchOptions(dataDir: paths.dataDir, openPrefs: openPrefs, openShelf: openShelf)
    }
}
