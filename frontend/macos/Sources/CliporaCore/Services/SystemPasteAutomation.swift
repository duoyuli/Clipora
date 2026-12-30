//
//  SystemPasteAutomation.swift
//  CliporaCore
//
//  paste target tracking (most recent frontmost external app), app activation, Accessibility
//  trust checks and ⌘V simulation via CGEvent.
//
//  Safety rules:
//  - Never prompt for Accessibility unless the user explicitly calls requestAccessibilityPermission(prompt: true).
//  - simulatePasteKeystroke checks AXIsProcessTrusted() live and returns false without posting any event
//    when not granted (degrade to copy + manual ⌘V in the UI).
//  - ServicesTests inject fake permission/event-sending/activation/opener closures; no real key events
//    are posted, no prompt is shown and System Settings is never opened by tests.
//

import Foundation
import AppKit
import CoreGraphics
import ApplicationServices

public final class SystemPasteAutomation: PasteAutomationService {
    /// Key code for the ANSI V key (kVK_ANSI_V = 0x09), used for the synthetic ⌘V.
    public static let ansiVKeyCode: CGKeyCode = 0x09
    /// System Settings deep link for Privacy & Security › Accessibility.
    public static let accessibilitySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    public static var permissionPaneName: String {
        if #available(macOS 27, *) { return L("系统与App保护覆盖", "System & App Protection Override") }
        return L("辅助功能", "Accessibility")
    }

    public typealias KeyEventPoster = (CGEvent, pid_t) -> Void

    public private(set) var lastExternalApp: ExternalAppInfo?

    private let ownPID: pid_t
    private let ownBundleID: String
    private let frontmostProvider: () -> ExternalAppInfo?
    private let axTrustedProvider: () -> Bool
    private let postAccess: () -> Bool
    private let permissionPrompter: () -> Void
    private let settingsOpener: (URL) -> Bool
    private let activateHandler: (ExternalAppInfo) -> Bool
    private let keyEventPoster: KeyEventPoster

    private var observer: NSObjectProtocol?
    private var tracking = false

    public convenience init() {
        self.init(ownPID: ProcessInfo.processInfo.processIdentifier,
                  ownBundleID: AppIdentity.bundleID,
                  frontmostProvider: SystemPasteAutomation.liveFrontmostProvider,
                  axTrustedProvider: { AXIsProcessTrusted() },
                  permissionPrompter: SystemPasteAutomation.livePermissionPrompt,
                  settingsOpener: { NSWorkspace.shared.open($0) },
                  activateHandler: SystemPasteAutomation.liveActivate,
                  keyEventPoster: { event, pid in event.postToPid(pid) },
                  postAccess: { CGPreflightPostEventAccess() })
    }

    /// Injectable initializer for ServicesTests and other callers.
    public init(ownPID: pid_t,
                ownBundleID: String,
                frontmostProvider: @escaping () -> ExternalAppInfo?,
                axTrustedProvider: @escaping () -> Bool,
                permissionPrompter: @escaping () -> Void,
                settingsOpener: @escaping (URL) -> Bool,
                activateHandler: @escaping (ExternalAppInfo) -> Bool,
                keyEventPoster: @escaping KeyEventPoster,
                postAccess: @escaping () -> Bool = { true }) {
        self.postAccess = postAccess
        self.ownPID = ownPID
        self.ownBundleID = ownBundleID
        self.frontmostProvider = frontmostProvider
        self.axTrustedProvider = axTrustedProvider
        self.permissionPrompter = permissionPrompter
        self.settingsOpener = settingsOpener
        self.activateHandler = activateHandler
        self.keyEventPoster = keyEventPoster
    }

    // MARK: - Live helpers

    public static func liveFrontmostProvider() -> ExternalAppInfo? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let name = app.localizedName ?? app.bundleIdentifier ?? L("未知来源", "Unknown source")
        return ExternalAppInfo(bundleID: app.bundleIdentifier, name: name, pid: app.processIdentifier, bundleURL: app.bundleURL)
    }

    /// Standard system Accessibility prompt (only invoked on explicit user request).
    public static func livePermissionPrompt() {
        if AXIsProcessTrusted() {
            if !CGPreflightPostEventAccess() { _ = CGRequestPostEventAccess() }
            return
        }
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// Never substitute another instance with the same bundle identifier.
    public static func liveActivate(_ app: ExternalAppInfo) -> Bool {
        guard let running = NSRunningApplication(processIdentifier: app.pid),
              !running.isTerminated, running.bundleIdentifier == app.bundleID else { return false }
        if running.isActive { return true }
        NSApplication.shared.yieldActivation(to: running)
        return running.activate(from: .current, options: [])
    }

    public var axTrusted: Bool { axTrustedProvider() }
    public var canPostEvents: Bool { postAccess() }

    // MARK: - PasteAutomationService

    public var accessibilityStatus: AccessibilityStatus {
        axTrusted && canPostEvents ? .granted : .denied
    }

    public func startTracking() {
        guard !tracking else { return }
        tracking = true
        noteActivation(frontmostProvider())
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                self.noteActivation(Self.externalInfo(from: app))
            } else {
                self.noteActivation(self.frontmostProvider())
            }
        }
    }

    public func stopTracking() {
        guard tracking else { return }
        tracking = false
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            self.observer = nil
        }
    }

    public func frontmostExternalApplication() -> ExternalAppInfo? {
        guard let app = frontmostProvider() else { return nil }
        return isSelf(app) ? nil : app
    }

    @discardableResult
    public func activate(_ app: ExternalAppInfo) -> Bool {
        activateHandler(app)
    }

    @discardableResult
    public func simulatePasteKeystroke(to pid: pid_t, stillValid: () -> Bool) -> Bool {
        // Live check each time: the user may grant/revoke Accessibility at any moment (AC-28).
        guard pid > 0, pid != ownPID, accessibilityStatus == .granted else { return false }
        guard let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: Self.ansiVKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: Self.ansiVKeyCode, keyDown: false) else {
            return false
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        guard frontmostExternalApplication()?.pid == pid, stillValid() else { return false }
        keyEventPoster(keyDown, pid)
        keyEventPoster(keyUp, pid)
        return true
    }

    public func requestAccessibilityPermission(prompt: Bool) {
        guard prompt else { return }
        permissionPrompter()
    }

    public func openAccessibilitySettings() -> Bool {
        settingsOpener(Self.accessibilitySettingsURL)
    }

    // MARK: - Activation tracking

    /// Record an activated application; own app (pid or bundle id) is ignored so the paste target
    /// stays the user's external app even while Clipora shows a panel.
    func noteActivation(_ app: ExternalAppInfo?) {
        guard let app, !isSelf(app) else { return }
        lastExternalApp = app
    }

    func isSelf(_ app: ExternalAppInfo) -> Bool {
        if app.pid == ownPID { return true }
        if let bundle = app.bundleID, bundle == ownBundleID { return true }
        return false
    }

    private static func externalInfo(from app: NSRunningApplication) -> ExternalAppInfo {
        let name = app.localizedName ?? app.bundleIdentifier ?? L("未知来源", "Unknown source")
        return ExternalAppInfo(bundleID: app.bundleIdentifier, name: name, pid: app.processIdentifier, bundleURL: app.bundleURL)
    }

    deinit {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
}
