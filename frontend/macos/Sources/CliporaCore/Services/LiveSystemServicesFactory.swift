//
//  LiveSystemServicesFactory.swift
//  CliporaCore
//
//  composition root for the real macOS system services consumed by AppController.
//  `LiveSystemServicesFactory().makeSystemServices()` wires the eight AppContract services,
//  sharing one clipboard monitor (and its OwnWriteTracker) between the monitor and the
//  pasteboard writer so own writes never re-enter the capture loop (E-5).
//
//  Construction has no side effects: nothing is registered, authorized, prompted, scanned,
//  played or started until the caller invokes the corresponding service method.
//

import Foundation
import AppKit

public final class LiveSystemServices: SystemServices {
    public let clipboard: ClipboardMonitoringService
    public let hotkeys: GlobalHotkeyService
    public let automation: PasteAutomationService
    public let pasteboard: SystemPasteboardWriting
    public let launchAtLogin: LaunchAtLoginService
    public let installedApps: InstalledAppsProviding
    public let screens: ScreenInfoProviding

    public init(clipboard: ClipboardMonitoringService,
                hotkeys: GlobalHotkeyService,
                automation: PasteAutomationService,
                pasteboard: SystemPasteboardWriting,
                launchAtLogin: LaunchAtLoginService,
                installedApps: InstalledAppsProviding,
                screens: ScreenInfoProviding) {
        self.clipboard = clipboard
        self.hotkeys = hotkeys
        self.automation = automation
        self.pasteboard = pasteboard
        self.launchAtLogin = launchAtLogin
        self.installedApps = installedApps
        self.screens = screens
    }
}

public final class LiveSystemServicesFactory: SystemServicesFactory {
    private let legacyRunningProvider: () -> Bool
    /// Test-only: when non-nil, the clipboard monitor and pasteboard writer are routed to
    /// `NSPasteboard(name:)` instead of `NSPasteboard.general` (isolated e2e verification).
    /// nil in every production call site.
    public let pasteboardName: String?
    private var cached: SystemServices?

    /// Contract initializer: real services with the
    /// read-only `LegacyPaste.isRunning()` conflict probe.
    public convenience init() {
        self.init(pasteboardName: nil,
                  legacyRunningProvider: { LegacyPaste.isRunning() })
    }

    /// Optional initializer for an injected legacy-running probe.
    public convenience init(legacyRunningProvider: @escaping () -> Bool) {
        self.init(pasteboardName: nil,
                  legacyRunningProvider: legacyRunningProvider)
    }

    /// Test-only initializer: route `SystemClipboardMonitor` and `SystemPasteboardWriter` to a
    /// uniquely named pasteboard so an out-of-process verifier never touches the user's real
    /// clipboard. Passing nil/blank behaves exactly like the contract initializer.
    public init(pasteboardName: String?,
                legacyRunningProvider: @escaping () -> Bool = { LegacyPaste.isRunning() }) {
        let trimmed = pasteboardName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.pasteboardName = (trimmed?.isEmpty ?? true) ? nil : trimmed
        self.legacyRunningProvider = legacyRunningProvider
    }

    public func makeSystemServices() -> SystemServices {
        if let cached { return cached }

        // One OwnWriteTracker for the whole graph; the clipboard monitor owns it and the
        // writer records writes through `clipboard.noteOwnWrite(changeCount:)`.
        let ownWriteTracker = OwnWriteTracker()
        let pasteboard: NSPasteboard
        if let pasteboardName {
            pasteboard = NSPasteboard(name: NSPasteboard.Name(pasteboardName))
        } else {
            pasteboard = .general
        }
        let clipboard = SystemClipboardMonitor(pasteboard: pasteboard, ownWriteTracker: ownWriteTracker)
        let pasteboardWriter = SystemPasteboardWriter(pasteboard: pasteboard, clipboard: clipboard)
        let hotkeys = CarbonGlobalHotkeyService(legacyRunningProvider: legacyRunningProvider)
        let automation = SystemPasteAutomation()
        let launchAtLogin = SMAppLaunchAtLoginService()
        let installedApps = SystemInstalledAppsProvider()
        let screens = SystemScreenInfoProvider()

        let services = LiveSystemServices(
            clipboard: clipboard,
            hotkeys: hotkeys,
            automation: automation,
            pasteboard: pasteboardWriter,
            launchAtLogin: launchAtLogin,
            installedApps: installedApps,
            screens: screens
        )
        cached = services
        return services
    }
}
