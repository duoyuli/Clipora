// Shared contracts for the AppKit interface, system services and local store.

import Foundation
import AppKit

// MARK: - Launch options

/// Parsed launch options.
///   --data-dir <path> | --data-dir=<path>   isolated data directory (highest precedence)
///   CLIPORA_DATA_DIR                    isolated data directory (env, second precedence)
///   --open-prefs                             open the preferences window on launch
///   --open-shelf                             show the shelf on launch
/// Unknown arguments are ignored and kept in `rawArguments`.
public struct LaunchOptions: Equatable, Sendable {
    public let dataDir: URL
    public let openPrefs: Bool
    public let openShelf: Bool
    public let rawArguments: [String]

    public var paths: AppPaths { AppPaths(dataDir: dataDir) }

    public init(dataDir: URL, openPrefs: Bool = false, openShelf: Bool = false, rawArguments: [String] = []) {
        self.dataDir = dataDir
        self.openPrefs = openPrefs
        self.openShelf = openShelf
        self.rawArguments = rawArguments
    }

    public static func parse(arguments: [String] = CommandLine.arguments,
                             environment: [String: String] = ProcessInfo.processInfo.environment) -> LaunchOptions {
        let paths = AppPaths.resolve(arguments: arguments, environment: environment)
        var openPrefs = false
        var openShelf = false
        for arg in arguments {
            switch arg {
            case "--open-prefs", "--open-preferences":
                openPrefs = true
            case "--open-shelf", "--show-shelf":
                openShelf = true
            default:
                break
            }
        }
        return LaunchOptions(dataDir: paths.dataDir, openPrefs: openPrefs, openShelf: openShelf, rawArguments: arguments)
    }
}

// MARK: - DTOs

public struct ExternalAppInfo: Equatable, Sendable {
    public let bundleID: String?
    public let name: String
    public let pid: pid_t
    public let bundleURL: URL?

    public init(bundleID: String?, name: String, pid: pid_t, bundleURL: URL? = nil) {
        self.bundleID = bundleID
        self.name = name
        self.pid = pid
        self.bundleURL = bundleURL
    }
}

public enum AccessibilityStatus: String, Equatable, Sendable {
    case granted
    case denied
}

public enum LaunchAtLoginStatus: String, Equatable, Sendable {
    case enabled
    case notRegistered
    case requiresApproval
    case notFound
}

public struct HotkeyRegistrationResult: Equatable, Sendable {
    public enum Status: String, Equatable, Sendable {
        case registered
        case conflict
        case invalid
        case failed
    }

    public let status: Status
    public let message: String?
    public let conflict: HotkeyConflictInfo?

    public init(status: Status, message: String? = nil, conflict: HotkeyConflictInfo? = nil) {
        self.status = status
        self.message = message
        self.conflict = conflict
    }

    public var isRegistered: Bool { status == .registered }

    public static func registered() -> HotkeyRegistrationResult {
        HotkeyRegistrationResult(status: .registered)
    }

    public static func conflict(_ info: HotkeyConflictInfo) -> HotkeyRegistrationResult {
        HotkeyRegistrationResult(status: .conflict, message: info.message, conflict: info)
    }

    public static func invalid(_ message: String) -> HotkeyRegistrationResult {
        HotkeyRegistrationResult(status: .invalid, message: message)
    }

    public static func failed(_ message: String) -> HotkeyRegistrationResult {
        HotkeyRegistrationResult(status: .failed, message: message)
    }
}

public struct InstalledAppInfo: Codable, Equatable, Hashable, Sendable {
    public let name: String
    public let bundleID: String
    public let path: String

    public init(name: String, bundleID: String, path: String) {
        self.name = name
        self.bundleID = bundleID
        self.path = path
    }

    public var url: URL { URL(fileURLWithPath: path) }
    public var excludedApp: ExcludedApp { ExcludedApp(name: name, bundleID: bundleID) }
}

public struct ScreenInfo: Equatable, Sendable {
    public let id: String
    /// Global Cocoa screen coordinates.
    public let frame: CGRect
    public let visibleFrame: CGRect
    public let backingScaleFactor: CGFloat
    public let isMain: Bool

    public init(id: String, frame: CGRect, visibleFrame: CGRect, backingScaleFactor: CGFloat, isMain: Bool) {
        self.id = id
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.backingScaleFactor = backingScaleFactor
        self.isMain = isMain
    }
}

/// One observed external clipboard change delivered by clipboard monitor to the UI/wiring layer.
public struct ClipboardEvent: Equatable, Sendable {
    public let snapshot: ClipboardSnapshot
    public let source: CaptureSource
    public let changeCount: Int
    public let timestamp: Date
    /// Timestamp of the previous observed clipboard change (for E-19 rapid-write detection), if any.
    public let previousChangeAt: Date?
    /// True when this change carries the own-write marker or matches a changeCount recorded via
    /// `noteOwnWrite`; capture must skip it. Never derived from the frontmost application alone.
    public let isOwnWrite: Bool

    public init(snapshot: ClipboardSnapshot,
                source: CaptureSource,
                changeCount: Int,
                timestamp: Date = Date(),
                previousChangeAt: Date? = nil,
                isOwnWrite: Bool = false) {
        self.snapshot = snapshot
        self.source = source
        self.changeCount = changeCount
        self.timestamp = timestamp
        self.previousChangeAt = previousChangeAt
        self.isOwnWrite = isOwnWrite
    }
}

// MARK: - System services protocols (implemented in Sources/CliporaCore/Services/)

public protocol ClipboardMonitoringService: AnyObject {
    var isRunning: Bool { get }
    /// Start polling/watching the system pasteboard. `handler` is invoked for every observed change
    /// (including own writes, flagged via `isOwnWrite`) on the main queue.
    func start(handler: @escaping (ClipboardEvent) -> Void)
    func stop()
    /// Deliver a change the next poll would find, before returning.
    func pollNow()
    /// Record a pasteboard write made by this app (from `PasteboardWriter` result.changeCount) so
    /// the monitor flags/skips the resulting change (E-5).
    func noteOwnWrite(changeCount: Int)
}

public protocol GlobalHotkeyService: AnyObject {
    var currentCombo: KeyCombo? { get }
    /// Register/replace the global hotkey. Must validate via `KeyComboValidator`, probe legacy Paste
    /// conflict (E-2) and never steal/replace the legacy app's shortcut.
    @discardableResult
    func register(_ combo: KeyCombo, handler: @escaping () -> Void) -> HotkeyRegistrationResult
    func unregister()
    /// Read-only probe: whether the combo is claimed by the running legacy Paste (⇧⌘V), plus alternatives.
    func probeConflict(for combo: KeyCombo) -> HotkeyConflictInfo
}

public protocol PasteAutomationService: AnyObject {
    /// Most recent frontmost application that is not Clipora (paste target for the shelf).
    var lastExternalApp: ExternalAppInfo? { get }
    /// Both checks must pass before posting. Neither check prompts.
    var axTrusted: Bool { get }
    var canPostEvents: Bool { get }
    var accessibilityStatus: AccessibilityStatus { get }
    /// Begin/stop tracking frontmost external applications.
    func startTracking()
    func stopTracking()
    /// Frontmost external app at call time (for "粘贴到 <应用名>" menu labels).
    func frontmostExternalApplication() -> ExternalAppInfo?
    /// Bring `app` back to the foreground (only the original process). Returns success.
    @discardableResult
    func activate(_ app: ExternalAppInfo) -> Bool
    /// Simulate ⌘V to the frontmost application via CGEvent. Returns false when Accessibility is not granted.
    @discardableResult
    func simulatePasteKeystroke(to pid: pid_t, stillValid: () -> Bool) -> Bool
    /// Ask the system for Accessibility permission. `prompt == true` shows the system prompt (user-initiated only).
    func requestAccessibilityPermission(prompt: Bool)
    /// Open System Settings › Privacy & Security › Accessibility.
    func openAccessibilitySettings() -> Bool
}

public protocol LaunchAtLoginService: AnyObject {
    var status: LaunchAtLoginStatus { get }
    /// Enable/disable launch at login using SMAppService.mainApp. Never writes a LaunchAgent plist.
    @discardableResult
    func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginStatus
}

public protocol InstalledAppsProviding: AnyObject {
    /// Real installed applications from /Applications, ~/Applications, /System/Applications (and Utilities),
    /// sorted by localized name; used for the exclude-app picker (E-17).
    func installedApplications() -> [InstalledAppInfo]
}

public protocol ScreenInfoProviding: AnyObject {
    func screens() -> [ScreenInfo]
    /// Screen under the mouse cursor — where the shelf appears (E-13).
    func screenUnderMouse() -> ScreenInfo?
}

public protocol SystemPasteboardWriting: AnyObject {
    func stillOwnsWrite(_ count: Int) -> Bool
    /// Writes the item to NSPasteboard.general via `PasteboardWriter` and calls
    /// `clipboard.noteOwnWrite(changeCount:)` when successful. Returns the writer result.
    @discardableResult
    func write(item: ClipItem, payloadData: Data?, mode: PasteMode) -> PasteboardWriteResult
}

public protocol SystemServices: AnyObject {
    var clipboard: ClipboardMonitoringService { get }
    var hotkeys: GlobalHotkeyService { get }
    var automation: PasteAutomationService { get }
    var pasteboard: SystemPasteboardWriting { get }
    var launchAtLogin: LaunchAtLoginService { get }
    var installedApps: InstalledAppsProviding { get }
    var screens: ScreenInfoProviding { get }
}

/// The app provides `LiveSystemServicesFactory: SystemServicesFactory` in `Sources/CliporaCore/Services/`.
public protocol SystemServicesFactory {
    func makeSystemServices() -> SystemServices
}

// MARK: - Facades

public protocol PreferencesPersisting: AnyObject {
    func loadPreferences() throws -> Preferences
    func savePreferences(_ prefs: Preferences) throws
}

/// Convenience facade over `ClipParser` / `ClipboardCapture` for the UI wiring layer.
public struct ClipParserFacade: Sendable {
    public let limits: CaptureLimits

    public init(limits: CaptureLimits = .default) {
        self.limits = limits
    }

    public func parse(snapshot: ClipboardSnapshot, source: CaptureSource, now: Date = Date()) -> ClipParseOutcome {
        ClipParser.parseDetailed(snapshot: snapshot, source: source, now: now, limits: limits)
    }

    public func evaluate(_ event: ClipboardEvent, preferences: Preferences, lastOwnWriteChangeCount: Int? = nil) -> CaptureOutcome {
        ClipboardCapture.evaluate(event: event, preferences: preferences, limits: limits, lastOwnWriteChangeCount: lastOwnWriteChangeCount)
    }
}

extension ClipboardCapture {
    /// Evaluate a `ClipboardEvent` delivered by monitor (E-5 own writes always ignored).
    public static func evaluate(event: ClipboardEvent,
                                preferences: Preferences,
                                limits: CaptureLimits = .default,
                                lastOwnWriteChangeCount: Int? = nil) -> CaptureOutcome {
        if event.isOwnWrite { return .ignored(.ownWrite) }
        var config = ClipboardCaptureConfig(preferences: preferences, limits: limits)
        config.previousChangeAt = event.previousChangeAt
        config.lastOwnWriteChangeCount = lastOwnWriteChangeCount
        return evaluate(snapshot: event.snapshot, source: event.source, config: config, now: event.timestamp)
    }
}

/// Composition root implemented by AppController and consumed by the UI views.
public protocol CliporaRuntime: AnyObject {
    var launchOptions: LaunchOptions { get }
    var paths: AppPaths { get }
    var store: SQLiteStore { get }
    var services: SystemServices { get }
    var preferences: Preferences { get set }
    func start()
    func shutdown()
}
