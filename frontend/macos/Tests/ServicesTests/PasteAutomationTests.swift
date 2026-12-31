//
//  PasteAutomationTests.swift
//  ServicesTests
//
//  All permission checks, prompt calls, settings opening, activation and CGEvent posting are
//  injected fakes here. No real Accessibility prompt is shown, System Settings is never opened
//  and no key event is posted to the window server.
//

import Foundation
import AppKit
import Carbon
import CoreGraphics
import Testing
@testable import CliporaCore

@Suite("Paste automation (Accessibility, CGEvent ⌘V, paste target tracking)")
struct PasteAutomationTests {

    @Test("Accessibility denied: status is denied, simulate returns false and sends no events")
    func deniedSendsNoEvents() {
        let trusted = false
        var trustChecks = 0
        let poster = RecordingKeyEventPoster()
        let service = SystemPasteAutomation(
            ownPID: 900,
            ownBundleID: AppIdentity.bundleID,
            frontmostProvider: { ServicesTestSupport.textEdit },
            axTrustedProvider: { trustChecks += 1; return trusted },
            permissionPrompter: {},
            settingsOpener: { _ in true },
            activateHandler: { _ in true },
            keyEventPoster: poster.post
        )
        let before = poster.events.count
        #expect(service.accessibilityStatus == .denied)
        #expect(trustChecks == 1)
        let simulated = service.simulatePasteKeystroke(to: ServicesTestSupport.textEdit.pid, stillValid: { true })
        #expect(simulated == false)
        #expect(poster.events.count == before)
        #expect(trustChecks == 2)
    }

    @Test("Accessibility is checked live each call; granted posts Cmd+V keyDown/keyUp to original PID")
    func grantedConstructsCommandV() {
        var trusted = false
        var trustChecks = 0
        let poster = RecordingKeyEventPoster()
        let service = SystemPasteAutomation(
            ownPID: 900,
            ownBundleID: AppIdentity.bundleID,
            frontmostProvider: { ServicesTestSupport.textEdit },
            axTrustedProvider: { trustChecks += 1; return trusted },
            permissionPrompter: {},
            settingsOpener: { _ in true },
            activateHandler: { _ in true },
            keyEventPoster: poster.post
        )
        #expect(service.accessibilityStatus == .denied)
        #expect(service.simulatePasteKeystroke(to: ServicesTestSupport.textEdit.pid, stillValid: { true }) == false)
        #expect(poster.events.isEmpty)

        // User grants permission at runtime: no restart needed, next check is granted (AC-28).
        trusted = true
        #expect(service.accessibilityStatus == .granted)
        let simulated = service.simulatePasteKeystroke(to: ServicesTestSupport.textEdit.pid, stillValid: { true })
        #expect(simulated)
        #expect(poster.events.count == 2)
        guard poster.events.count == 2 else { return }
        let down = poster.events[0]
        let up = poster.events[1]
        #expect(down.type == .keyDown)
        #expect(up.type == .keyUp)
        for event in [down, up] {
            #expect(event.flags.contains(.maskCommand))
            #expect(event.getIntegerValueField(.keyboardEventKeycode) == Int64(SystemPasteAutomation.ansiVKeyCode))
            #expect(SystemPasteAutomation.ansiVKeyCode == 0x09)
        }
        #expect(poster.pids.count == 2)
        #expect(poster.pids.allSatisfy { $0 == ServicesTestSupport.textEdit.pid })
        #expect(trustChecks >= 4)

        // Revoked permission at runtime: stops immediately (AC-27).
        trusted = false
        #expect(service.simulatePasteKeystroke(to: ServicesTestSupport.textEdit.pid, stillValid: { true }) == false)
        #expect(poster.events.count == 2)
    }

    @Test("AX alone cannot post, same bundle with a different PID and changed clipboard fail closed")
    func deliveryGuards() {
        let poster = RecordingKeyEventPoster()
        let target = ServicesTestSupport.textEdit
        var allowed = false
        let service = SystemPasteAutomation(ownPID: 900, ownBundleID: AppIdentity.bundleID,
            frontmostProvider: { target }, axTrustedProvider: { true }, permissionPrompter: {},
            settingsOpener: { _ in false }, activateHandler: { _ in false },
            keyEventPoster: poster.post, postAccess: { allowed })
        #expect(service.accessibilityStatus == .denied)
        #expect(!service.simulatePasteKeystroke(to: target.pid, stillValid: { true }))
        allowed = true
        #expect(!service.simulatePasteKeystroke(to: target.pid + 1, stillValid: { true }))
        #expect(!service.simulatePasteKeystroke(to: target.pid, stillValid: { false }))
        #expect(poster.events.isEmpty)
    }

    @Test("⌘V uses the key the current layout asks for")
    func postsLayoutKey() {
        let poster = RecordingKeyEventPoster()
        let target = ServicesTestSupport.textEdit
        let service = SystemPasteAutomation(ownPID: 900, ownBundleID: AppIdentity.bundleID,
            frontmostProvider: { target }, axTrustedProvider: { true }, permissionPrompter: {},
            settingsOpener: { _ in false }, activateHandler: { _ in false },
            keyEventPoster: poster.post, pasteKeyCode: { CGKeyCode(kVK_ANSI_Period) })
        #expect(service.simulatePasteKeystroke(to: target.pid, stillValid: { true }))
        #expect(poster.events.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [Int64(kVK_ANSI_Period), Int64(kVK_ANSI_Period)])
    }

    @Test("the V key is found in each keyboard layout with ⌘ held", arguments: [
        ("com.apple.keylayout.US", kVK_ANSI_V),
        ("com.apple.keylayout.ABC", kVK_ANSI_V),
        ("com.apple.keylayout.French", kVK_ANSI_V),
        ("com.apple.keylayout.Dvorak", kVK_ANSI_Period),
        // Types Dvorak but keeps QWERTY positions while ⌘ is held.
        ("com.apple.keylayout.DVORAK-QWERTYCMD", kVK_ANSI_V),
    ])
    @MainActor
    func layoutKey(id: String, expected: Int) throws {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]
        let source = try #require(sources?.first)
        #expect(SystemPasteAutomation.pasteKeyCode(in: source) == CGKeyCode(expected))
    }

    @Test("the permission pane is named as each macOS version shows it", arguments: [
        (14, 0, ["辅助功能", "Accessibility"]),
        (26, 4, ["辅助功能", "Accessibility"]),
        (27, 0, ["设备控制和数据访问", "Device Control and Data Access"]),
        (27, 2, ["设备控制和数据访问", "Device Control and Data Access"]),
        (27, 3, ["系统与App保护覆盖", "System & App Protection Override"]),
        (28, 0, ["系统与App保护覆盖", "System & App Protection Override"]),
    ])
    func paneName(major: Int, minor: Int, names: [String]) {
        let version = OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)
        #expect(names.contains(SystemPasteAutomation.permissionPaneName(for: version)))
    }

    @Test("requestAccessibilityPermission only prompts when prompt == true (injected prompter)")
    func promptOnlyWhenRequested() {
        var promptCalls = 0
        let service = SystemPasteAutomation(
            ownPID: 900,
            ownBundleID: AppIdentity.bundleID,
            frontmostProvider: { nil },
            axTrustedProvider: { false },
            permissionPrompter: { promptCalls += 1 },
            settingsOpener: { _ in false },
            activateHandler: { _ in true },
            keyEventPoster: { _, _ in }
        )
        service.requestAccessibilityPermission(prompt: false)
        #expect(promptCalls == 0)
        service.requestAccessibilityPermission(prompt: true)
        #expect(promptCalls == 1)
        #expect(!service.openAccessibilitySettings())
    }

    @Test("openAccessibilitySettings opens the Privacy_Accessibility deep link via injected opener")
    func openAccessibilitySettingsURL() {
        var opened: [URL] = []
        let service = SystemPasteAutomation(
            ownPID: 900,
            ownBundleID: AppIdentity.bundleID,
            frontmostProvider: { nil },
            axTrustedProvider: { false },
            permissionPrompter: {},
            settingsOpener: { url in opened.append(url); return true },
            activateHandler: { _ in true },
            keyEventPoster: { _, _ in }
        )
        #expect(service.openAccessibilitySettings())
        #expect(opened.count == 1)
        #expect(opened.first?.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        #expect(SystemPasteAutomation.accessibilitySettingsURL.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    @Test("frontmost tracking filters self by pid and bundle id and keeps the last external app")
    func frontmostFiltering() {
        let selfByPID = ExternalAppInfo(bundleID: "com.example.not-self-bundle", name: "Clipora", pid: 900)
        let selfByBundle = ExternalAppInfo(bundleID: AppIdentity.bundleID, name: "Clipora", pid: 111)
        let external = ExternalAppInfo(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 321)
        var current: ExternalAppInfo? = selfByPID
        let service = SystemPasteAutomation(
            ownPID: 900,
            ownBundleID: AppIdentity.bundleID,
            frontmostProvider: { current },
            axTrustedProvider: { false },
            permissionPrompter: {},
            settingsOpener: { _ in true },
            activateHandler: { _ in true },
            keyEventPoster: { _, _ in }
        )
        #expect(service.lastExternalApp == nil)
        #expect(service.frontmostExternalApplication() == nil)

        current = selfByBundle
        #expect(service.frontmostExternalApplication() == nil)

        current = external
        #expect(service.frontmostExternalApplication() == external)

        // Direct activation records ignore self (pid or bundle id) and keep the external target.
        service.noteActivation(selfByPID)
        #expect(service.lastExternalApp == nil)
        service.noteActivation(selfByBundle)
        #expect(service.lastExternalApp == nil)
        service.noteActivation(external)
        #expect(service.lastExternalApp == external)
        service.noteActivation(selfByBundle)
        #expect(service.lastExternalApp == external)
        service.noteActivation(nil)
        #expect(service.lastExternalApp == external)

        // startTracking seeds lastExternalApp from the current external frontmost app; stop removes observer.
        let service2 = SystemPasteAutomation(
            ownPID: 900,
            ownBundleID: AppIdentity.bundleID,
            frontmostProvider: { external },
            axTrustedProvider: { false },
            permissionPrompter: {},
            settingsOpener: { _ in true },
            activateHandler: { _ in true },
            keyEventPoster: { _, _ in }
        )
        service2.startTracking()
        service2.startTracking() // idempotent
        #expect(service2.lastExternalApp == external)
        service2.stopTracking()
        service2.stopTracking()
        service2.noteActivation(ExternalAppInfo(bundleID: "com.apple.finder", name: "访达", pid: 555))
        #expect(service2.lastExternalApp?.bundleID == "com.apple.finder")
    }

    @Test("activate delegates through injected activation handler")
    func activateDelegates() {
        var activated: [ExternalAppInfo] = []
        var result = true
        let service = SystemPasteAutomation(
            ownPID: 900,
            ownBundleID: AppIdentity.bundleID,
            frontmostProvider: { nil },
            axTrustedProvider: { false },
            permissionPrompter: {},
            settingsOpener: { _ in true },
            activateHandler: { app in activated.append(app); return result },
            keyEventPoster: { _, _ in }
        )
        let ext = ServicesTestSupport.textEdit
        #expect(service.activate(ext) == true)
        #expect(activated == [ext])
        result = false
        #expect(service.activate(ext) == false)
        #expect(activated.count == 2)
    }

    @Test("live service reads Accessibility status without prompting or posting events")
    func liveServiceReadOnly() {
        let service = SystemPasteAutomation()
        let status = service.accessibilityStatus
        #expect(status == .granted || status == .denied)
        // prompt == false must be a no-op and never opens the system dialog.
        service.requestAccessibilityPermission(prompt: false)
        // No simulatePasteKeystroke(to: ServicesTestSupport.textEdit.pid, stillValid: { true }) / openAccessibilitySettings() call on the live service here.
    }
}
