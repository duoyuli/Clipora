// Shared contracts for the AppKit interface, system services and local store.

import Foundation
import AppKit

// MARK: - Values the services exchange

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
        case invalid
        case failed
    }

    public let status: Status
    public let message: String?

    public init(status: Status, message: String? = nil) {
        self.status = status
        self.message = message
    }

    public static func registered() -> HotkeyRegistrationResult {
        HotkeyRegistrationResult(status: .registered)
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
    /// Timestamp of the previous observed clipboard change (for rapid-write detection), if any.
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

// MARK: - System services protocols

public protocol ClipboardMonitoringService: AnyObject {
    var isRunning: Bool { get }
    /// Start polling/watching the system pasteboard. `handler` is invoked for every observed change
    /// (including own writes, flagged via `isOwnWrite`) on the main queue.
    func start(handler: @escaping (ClipboardEvent) -> Void)
    func stop()
    /// Deliver a change the next poll would find, before returning.
    func pollNow()
    /// Record a pasteboard write made by this app (from `PasteboardWriter` result.changeCount) so
    /// the monitor flags/skips the resulting change.
    func noteOwnWrite(changeCount: Int)
}

public protocol GlobalHotkeyService: AnyObject {
    var currentCombo: KeyCombo? { get }
    /// Register/replace the global hotkey after validating it with `KeyComboValidator`.
    @discardableResult
    func register(_ combo: KeyCombo, handler: @escaping () -> Void) -> HotkeyRegistrationResult
    func unregister()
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
    /// sorted by localized name; used for the exclude-app picker.
    func installedApplications() -> [InstalledAppInfo]
}

public protocol ScreenInfoProviding: AnyObject {
    func screens() -> [ScreenInfo]
    /// Screen under the mouse cursor — where the shelf appears.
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

