//
//  CarbonGlobalHotkeyService.swift
//  CliporaCore
//
//  Global hotkey service backed by Carbon RegisterEventHotKey / InstallEventHandler.
//
//  - Validate with KeyComboValidator first (invalid → .invalid, existing registration kept).
//  - Replacing a registration unregisters the previous one; unregister() removes both the hotkey
//    and the Carbon event handler so nothing is left behind.
//

import Foundation
import AppKit
import Carbon

/// Internal seam over the Carbon Event Manager so tests can assert that an invalid combo
/// never reaches `RegisterEventHotKey` and can drive the callback without synthesizing keys.
protocol HotkeyCarbonBridge: AnyObject {
    func installEventHandler(handler: @escaping (UInt32) -> Void) -> Bool
    func registerHotKey(keyCode: UInt32, modifiers: UInt32, id: UInt32) -> OSStatus
    func unregisterHotKey()
    func removeEventHandler()
}

final class CarbonHotkeyBridge: HotkeyCarbonBridge {
    private static let signature: OSType = 0x5053544E // 'PSTN'

    private var handlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?
    private var handler: ((UInt32) -> Void)?

    func installEventHandler(handler: @escaping (UInt32) -> Void) -> Bool {
        self.handler = handler
        if handlerRef != nil { return true }
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                let bridge = Unmanaged<CarbonHotkeyBridge>.fromOpaque(userData).takeUnretainedValue()
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr else { return err }
                guard hotKeyID.signature == CarbonHotkeyBridge.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                bridge.handler?(hotKeyID.id)
                return noErr
            },
            1,
            &spec,
            Unmanaged.passUnretained(self).toOpaque(),
            &handlerRef
        )
        if status != noErr {
            handlerRef = nil
            self.handler = nil
            return false
        }
        return true
    }

    func registerHotKey(keyCode: UInt32, modifiers: UInt32, id: UInt32) -> OSStatus {
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: CarbonHotkeyBridge.signature, id: id)
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if status == noErr {
            hotKeyRef = ref
        }
        return status
    }

    func unregisterHotKey() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }

    func removeEventHandler() {
        if let ref = handlerRef {
            RemoveEventHandler(ref)
            handlerRef = nil
        }
        handler = nil
    }

    deinit {
        unregisterHotKey()
        removeEventHandler()
    }
}

public final class CarbonGlobalHotkeyService: GlobalHotkeyService {
    public private(set) var currentCombo: KeyCombo?

    private let bridge: HotkeyCarbonBridge

    private var handlers: [UInt32: () -> Void] = [:]
    private var activeID: UInt32?
    private var nextID: UInt32 = 1
    private var handlerInstalled = false

    public init() {
        bridge = CarbonHotkeyBridge()
    }

    /// Tests inject a bridge so no real shortcut is registered.
    init(bridge: HotkeyCarbonBridge) {
        self.bridge = bridge
    }

    @discardableResult
    public func register(_ combo: KeyCombo, handler: @escaping () -> Void) -> HotkeyRegistrationResult {
        // Keep any existing registration on invalid input.
        if let error = KeyComboValidator.validate(combo) {
            return .invalid(error.message)
        }

        unregister()

        guard bridge.installEventHandler(handler: { [weak self] id in
            self?.dispatch(id: id)
        }) else {
            bridge.removeEventHandler()
            handlerInstalled = false
            return .failed(L("无法安装全局热键事件处理器，请稍后重试。", "Could not install the shortcut handler. Try again later."))
        }
        handlerInstalled = true

        let id = nextID
        nextID &+= 1
        let status = bridge.registerHotKey(keyCode: combo.keyCode, modifiers: combo.carbonModifiers, id: id)
        guard status == noErr else {
            bridge.removeEventHandler()
            handlerInstalled = false
            if status == OSStatus(eventHotKeyExistsErr) {
                return .failed(L("快捷键 \(combo.displayLabel) 已被其他应用占用，请换用其他组合。", "Another app uses \(combo.displayLabel). Choose another shortcut."))
            }
            return .failed(L("快捷键 \(combo.displayLabel) 注册失败（错误码 \(status)），请换用其他组合。", "Could not register \(combo.displayLabel) (error \(status)). Try another shortcut."))
        }

        activeID = id
        handlers[id] = handler
        currentCombo = combo
        return .registered()
    }

    public func unregister() {
        if activeID != nil || handlerInstalled {
            bridge.unregisterHotKey()
            bridge.removeEventHandler()
        }
        handlers.removeAll()
        activeID = nil
        handlerInstalled = false
        currentCombo = nil
    }

    private func dispatch(id: UInt32) {
        guard let handler = handlers[id] else { return }
        if Thread.isMainThread {
            handler()
        } else {
            DispatchQueue.main.async(execute: handler)
        }
    }

    deinit {
        if activeID != nil || handlerInstalled {
            bridge.unregisterHotKey()
            bridge.removeEventHandler()
        }
    }
}
