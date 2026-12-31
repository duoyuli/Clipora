//
//  LiveSystemServices.swift
//  CliporaCore
//
//  The real macOS services used by the app. The clipboard monitor and the pasteboard writer share one
//  pasteboard and one OwnWriteTracker, so Clipora never records what it pastes itself.
//
//  Creating them has no side effects: nothing is registered, prompted, scanned or started until the
//  matching service method is called.
//

import AppKit

public final class LiveSystemServices: SystemServices {
    public let clipboard: ClipboardMonitoringService
    public let hotkeys: GlobalHotkeyService = CarbonGlobalHotkeyService()
    public let automation: PasteAutomationService
    public let pasteboard: SystemPasteboardWriting
    public let launchAtLogin: LaunchAtLoginService = SMAppLaunchAtLoginService()
    public let installedApps: InstalledAppsProviding = SystemInstalledAppsProvider()
    public let screens: ScreenInfoProviding = SystemScreenInfoProvider()

    /// Tests pass a pasteboard or automation of their own, so the user's clipboard is never touched.
    public init(pasteboard: NSPasteboard = .general, automation: PasteAutomationService = SystemPasteAutomation()) {
        self.automation = automation
        clipboard = SystemClipboardMonitor(pasteboard: pasteboard, ownWriteTracker: OwnWriteTracker())
        self.pasteboard = SystemPasteboardWriter(pasteboard: pasteboard, clipboard: clipboard)
    }
}
