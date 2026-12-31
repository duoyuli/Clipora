//
//  LiveSystemServicesTests.swift
//  ServicesTests
//
//  LiveSystemServices wires every service to one clipboard monitor and own-write tracker. No general pasteboard writes, no registration, no prompts.
//

import Foundation
import AppKit
import Testing
@testable import CliporaCore

@Suite("LiveSystemServices")
struct LiveSystemServicesTests {

    @Test("all seven live services are created, wired to one clipboard monitor")
    func fullGraph() {
        let services = LiveSystemServices()
        #expect(services.clipboard is SystemClipboardMonitor)
        #expect(services.hotkeys is CarbonGlobalHotkeyService)
        #expect(services.automation is SystemPasteAutomation)
        #expect(services.pasteboard is SystemPasteboardWriter)
        #expect(services.launchAtLogin is SMAppLaunchAtLoginService)
        #expect(services.installedApps is SystemInstalledAppsProvider)
        #expect(services.screens is SystemScreenInfoProvider)

        // Construction has no side effects: clipboard monitor is not started, no hotkey is registered.
        #expect(services.clipboard.isRunning == false)
        #expect(services.hotkeys.currentCombo == nil)
        #expect(services.automation.lastExternalApp == nil)
        let status = services.automation.accessibilityStatus
        #expect(status == .granted || status == .denied)

        // The writer and the monitor share the same clipboard service (and its OwnWriteTracker).
        guard let writer = services.pasteboard as? SystemPasteboardWriter,
              let monitor = services.clipboard as? SystemClipboardMonitor else {
            Issue.record("unexpected service implementations")
            return
        }
        #expect(writer.clipboard as? SystemClipboardMonitor === monitor)
        #expect(writer.pasteboard == NSPasteboard.general) // reference only, no write/clear
    }

    @Test("monitor and writer use the pasteboard they are given, never .general")
    func testPasteboardRouting() {
        let named = TestNamedPasteboard("factory-route")
        let services = LiveSystemServices(pasteboard: named.pasteboard)
        guard let writer = services.pasteboard as? SystemPasteboardWriter,
              let monitor = services.clipboard as? SystemClipboardMonitor else {
            Issue.record("unexpected service implementations")
            return
        }
        #expect(writer.pasteboard == named.pasteboard)
        #expect(writer.pasteboard != NSPasteboard.general)

        // The monitor sees external writes on the named pasteboard.
        var received: [ClipboardEvent] = []
        // start() takes the baseline (current changeCount); then write externally and poll deterministically.
        monitor.start { received.append($0) }
        named.writeExternalString("合成文本 factory-route")
        monitor.pollNow()
        #expect(received.count == 1)
        #expect(received.first?.isOwnWrite == false)
        #expect(received.first?.snapshot.string(for: .string) == "合成文本 factory-route")

        // Writer writes to the named pasteboard with the own-write marker; monitor flags it.
        let result = writer.write(item: ServicesTestSupport.textItem("合成文本 自写"), payloadData: nil, mode: .original)
        #expect(result.didWrite)
        #expect(result.ownMarkerWritten)
        #expect(named.pasteboard.changeCount == result.changeCount)
        monitor.pollNow()
        #expect(received.count == 2)
        #expect(received.last?.isOwnWrite == true)
        monitor.stop()
    }

    @Test("live harness services expose read-only info without touching user state")
    func readOnlyHarness() {
        let services = LiveSystemServices()
        // Screens are real NSScreen data.
        #expect(services.screens.screens().isEmpty == false)
        // Launch at login is only read, never toggled on the live backend in tests.
        let loginStatus = services.launchAtLogin.status
        #expect([LaunchAtLoginStatus.enabled, .notRegistered, .requiresApproval, .notFound].contains(loginStatus))
        // Accessibility status is a live read-only query; prompt(false) is a no-op.
        services.automation.requestAccessibilityPermission(prompt: false)
    }
}
