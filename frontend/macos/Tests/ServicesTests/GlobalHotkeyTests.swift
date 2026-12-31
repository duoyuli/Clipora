//
//  GlobalHotkeyTests.swift
//  ServicesTests
//
//  The failure paths use a fake Carbon bridge. The harmless
//  real registration test uses a synthetic ⌃⌥⇧⌘F18 combo and always unregisters afterwards;
//  no key events are synthesized.
//

import Foundation
import AppKit
import Carbon
import Testing
@testable import CliporaCore

final class FakeHotkeyBridge: HotkeyCarbonBridge {
    var installCalls = 0
    var installResult = true
    var registerCalls: [(keyCode: UInt32, modifiers: UInt32, id: UInt32)] = []
    var registerStatus: OSStatus = noErr
    var unregisterCalls = 0
    var removeHandlerCalls = 0
    private(set) var installed = false
    private(set) var handler: ((UInt32) -> Void)?

    func installEventHandler(handler: @escaping (UInt32) -> Void) -> Bool {
        installCalls += 1
        guard installResult else { return false }
        installed = true
        self.handler = handler
        return true
    }

    func registerHotKey(keyCode: UInt32, modifiers: UInt32, id: UInt32) -> OSStatus {
        registerCalls.append((keyCode, modifiers, id))
        if registerStatus == noErr { installed = true }
        return registerStatus
    }

    func unregisterHotKey() {
        unregisterCalls += 1
    }

    func removeEventHandler() {
        removeHandlerCalls += 1
        installed = false
    }
}

@Suite("Global hotkey service (Carbon)")
struct GlobalHotkeyTests {
    private let harmlessCombo = KeyCombo(keyCode: 79, meta: true, shift: true, alt: true, ctrl: true) // ⌃⌥⇧⌘F18
    private let altCombo = KeyCombo(keyCode: UInt32(kVK_ANSI_P), shift: true, alt: true)            // ⌥⇧P

    @Test("validator paths: invalid combos return .invalid with Chinese message and touch nothing")
    func invalidCombos() {
        let bridge = FakeHotkeyBridge()
        let service = CarbonGlobalHotkeyService(bridge: bridge)

        let missingModifier = KeyCombo(keyCode: UInt32(kVK_ANSI_P), shift: true)
        let r1 = service.register(missingModifier) {}
        #expect(r1.status == .invalid)
        #expect(r1.message?.contains("修饰键") == true)

        let modifierKeyOnly = KeyCombo(keyCode: 55, meta: true)
        let r2 = service.register(modifierKeyOnly) {}
        #expect(r2.status == .invalid)
        #expect(r2.message?.contains("普通按键") == true)

        let reservedReturn = KeyCombo(keyCode: UInt32(kVK_Return), meta: true)
        let r3 = service.register(reservedReturn) {}
        #expect(r3.status == .invalid)
        #expect(r3.message?.contains("留给") == true)

        #expect(service.currentCombo == nil)
        #expect(bridge.registerCalls.isEmpty)
        #expect(bridge.installCalls == 0)
    }

    @Test("the default ⌘P registers (fake bridge, no real registration)")
    func defaultCombo() {
        let bridge = FakeHotkeyBridge()
        let service = CarbonGlobalHotkeyService(bridge: bridge)
        let result = service.register(.defaultActivation) {}
        #expect(result.status == .registered)
        #expect(service.currentCombo == .defaultActivation)
        #expect(bridge.registerCalls.count == 1)
        #expect(bridge.registerCalls[0].keyCode == UInt32(kVK_ANSI_P))
        #expect(bridge.registerCalls[0].modifiers == KeyCombo.defaultActivation.carbonModifiers)
        service.unregister()
        #expect(service.currentCombo == nil)
    }

    @MainActor
    @Test("harmless combo registers, handler fires with id, re-register replaces, unregister cleans up")
    func registerTriggerReplaceUnregister() {
        let bridge = FakeHotkeyBridge()
        let service = CarbonGlobalHotkeyService(bridge: bridge)

        var firstFires = 0
        let first = service.register(harmlessCombo) { firstFires += 1 }
        #expect(first.status == .registered)
        #expect(service.currentCombo == harmlessCombo)
        #expect(bridge.installCalls == 1)
        #expect(bridge.registerCalls.count == 1)
        let firstID = bridge.registerCalls[0].id
        #expect(bridge.registerCalls[0].keyCode == harmlessCombo.keyCode)
        #expect(bridge.registerCalls[0].modifiers == harmlessCombo.carbonModifiers)

        // Trigger via the installed bridge callback (no synthetic key press).
        bridge.handler?(firstID)
        #expect(firstFires == 1)

        // Re-register: previous hotkey/handler are removed first, new combo becomes current.
        var secondFires = 0
        let second = service.register(altCombo) { secondFires += 1 }
        #expect(second.status == .registered)
        #expect(service.currentCombo == altCombo)
        #expect(bridge.unregisterCalls == 1)
        #expect(bridge.removeHandlerCalls == 1)
        #expect(bridge.registerCalls.count == 2)
        #expect(bridge.registerCalls[1].keyCode == altCombo.keyCode)
        let secondID = bridge.registerCalls[1].id
        #expect(secondID != firstID)

        // Old id no longer dispatches; new id does.
        bridge.handler?(firstID)
        #expect(firstFires == 1)
        bridge.handler?(secondID)
        #expect(secondFires == 1)

        service.unregister()
        #expect(service.currentCombo == nil)
        #expect(bridge.unregisterCalls == 2)
        #expect(bridge.removeHandlerCalls == 2)
        bridge.handler?(secondID)
        #expect(secondFires == 1)

        // unregister is idempotent and does not call into Carbon again.
        service.unregister()
        #expect(service.currentCombo == nil)
        #expect(bridge.unregisterCalls == 2)
        #expect(bridge.removeHandlerCalls == 2)
    }

    @MainActor
    @Test("invalid/failed replacement keeps an existing registration and its handler")
    func failedReplacementKeepsOld() {
        let bridge = FakeHotkeyBridge()
        let service = CarbonGlobalHotkeyService(bridge: bridge)
        var fires = 0
        #expect(service.register(harmlessCombo) { fires += 1 }.status == .registered)
        let oldID = bridge.registerCalls[0].id

        // Invalid input: no unregister, old combo remains active.
        let invalid = service.register(KeyCombo(keyCode: UInt32(kVK_Return), meta: true)) {}
        #expect(invalid.status == .invalid)
        #expect(service.currentCombo == harmlessCombo)
        #expect(bridge.unregisterCalls == 0)
        bridge.handler?(oldID)
        #expect(fires == 1)

        // Registration failure: old handler is gone (bridge removeEventHandler called), currentCombo nil.
        bridge.registerStatus = OSStatus(eventHotKeyExistsErr)
        let failed = service.register(altCombo) {}
        #expect(failed.status == .failed)
        #expect(failed.message?.contains("占用") == true)
        #expect(service.currentCombo == nil)
        // old handler removed before replacement + failed new handler removed
        #expect(bridge.unregisterCalls == 1)
        #expect(bridge.removeHandlerCalls == 2)
    }

    @Test("handler install failure and hotkey register failure surface .failed")
    func carbonFailurePaths() {
        let bridge = FakeHotkeyBridge()
        bridge.installResult = false
        let service = CarbonGlobalHotkeyService(bridge: bridge)
        let installFail = service.register(harmlessCombo) {}
        #expect(installFail.status == .failed)
        #expect(installFail.message?.contains("事件处理器") == true)
        #expect(bridge.registerCalls.isEmpty)
        #expect(service.currentCombo == nil)

        let bridge2 = FakeHotkeyBridge()
        bridge2.registerStatus = OSStatus(-50)
        let service2 = CarbonGlobalHotkeyService(bridge: bridge2)
        let regFail = service2.register(harmlessCombo) {}
        #expect(regFail.status == .failed)
        #expect(regFail.message?.contains("错误码 -50") == true)
        #expect(service2.currentCombo == nil)
        #expect(bridge2.removeHandlerCalls == 1)
    }

    @MainActor
    @Test("real Carbon registration of a harmless combo succeeds and cleans up")
    func realCarbonHarmlessRegistration() {
        let service = CarbonGlobalHotkeyService()
        defer { service.unregister() }
        let combo = KeyCombo(keyCode: 79, meta: true, shift: true, alt: true, ctrl: true) // ⌃⌥⇧⌘F18
        let result = service.register(combo) {}
        #expect(result.status == .registered)
        #expect(service.currentCombo == combo)
        service.unregister()
        #expect(service.currentCombo == nil)
        // unregister again is a no-op.
        service.unregister()
    }
}
