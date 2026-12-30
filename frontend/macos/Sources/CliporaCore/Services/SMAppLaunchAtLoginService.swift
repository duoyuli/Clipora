//
//  SMAppLaunchAtLoginService.swift
//  CliporaCore
//
//  launch-at-login via ServiceManagement.SMAppService.mainApp. Never writes a LaunchAgent
//  plist. `status` is read-only; `setEnabled` calls register()/unregister() only when the user
//  toggles the preference. Tests inject a fake backend and never register a real login item.
//

import Foundation
import ServiceManagement

/// Abstraction over SMAppService.mainApp for tests.
public protocol LaunchAtLoginBackend: AnyObject {
    var status: LaunchAtLoginStatus { get }
    func register() throws
    func unregister() throws
}

public struct LaunchAtLoginError: Error, LocalizedError, Equatable, Sendable {
    public enum Action: String, Sendable {
        case enable
        case disable
    }

    public let action: Action
    public let detail: String

    public init(action: Action, detail: String) {
        self.action = action
        self.detail = detail
    }

    public var message: String {
        switch action {
        case .enable:
            return L("无法开启开机启动：\(detail)。请在「系统设置 › 通用 › 登录项与扩展」中检查或手动添加。", "Could not enable open at login. \(detail). Check System Settings → General → Login Items & Extensions.")
        case .disable:
            return L("无法关闭开机启动：\(detail)。请在「系统设置 › 通用 › 登录项与扩展」中手动移除。", "Could not disable open at login. \(detail). Remove Clipora from Login Items & Extensions.")
        }
    }

    public var errorDescription: String? { message }
}

/// Live backend wrapping SMAppService.mainApp (macOS 13+; app must be a bundled .app).
public final class SMAppServiceBackend: LaunchAtLoginBackend {
    public init() {}

    public var status: LaunchAtLoginStatus {
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .notRegistered: return .notRegistered
        case .requiresApproval: return .requiresApproval
        case .notFound: return .notFound
        @unknown default: return .notRegistered
        }
    }

    public func register() throws {
        try SMAppService.mainApp.register()
    }

    public func unregister() throws {
        try SMAppService.mainApp.unregister()
    }
}

public final class SMAppLaunchAtLoginService: LaunchAtLoginService {
    private let backend: LaunchAtLoginBackend

    /// Production service using `SMAppService.mainApp`.
    public init() {
        self.backend = SMAppServiceBackend()
    }

    /// Injectable initializer for tests.
    public init(backend: LaunchAtLoginBackend) {
        self.backend = backend
    }

    public var status: LaunchAtLoginStatus {
        backend.status
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool) throws -> LaunchAtLoginStatus {
        do {
            if enabled {
                switch backend.status {
                case .enabled, .requiresApproval:
                    break // already registered (possibly awaiting system approval)
                case .notRegistered, .notFound:
                    try backend.register()
                }
            } else {
                switch backend.status {
                case .enabled, .requiresApproval:
                    try backend.unregister()
                case .notRegistered, .notFound:
                    break
                }
            }
            return backend.status
        } catch {
            throw LaunchAtLoginError(action: enabled ? .enable : .disable,
                                     detail: error.localizedDescription)
        }
    }
}
