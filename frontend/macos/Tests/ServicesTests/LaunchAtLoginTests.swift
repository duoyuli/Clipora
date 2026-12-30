//
//  LaunchAtLoginTests.swift
//  ServicesTests
//
//  Tests use an injected fake LaunchAtLoginBackend; they NEVER call register()/setEnabled on
//  the real SMAppService.mainApp. Only the read-only `status` property is checked on the live
//  service (swift test runner is not an app bundle, so notFound is acceptable).
//

import Foundation
import Testing
@testable import CliporaCore

final class FakeLaunchAtLoginBackend: LaunchAtLoginBackend {
    var status: LaunchAtLoginStatus
    var registerCalls = 0
    var unregisterCalls = 0
    var registerError: Error?
    var unregisterError: Error?
    var statusAfterRegister: LaunchAtLoginStatus?
    var statusAfterUnregister: LaunchAtLoginStatus?

    init(status: LaunchAtLoginStatus) {
        self.status = status
    }

    func register() throws {
        registerCalls += 1
        if let registerError { throw registerError }
        if let statusAfterRegister { status = statusAfterRegister }
    }

    func unregister() throws {
        unregisterCalls += 1
        if let unregisterError { throw unregisterError }
        if let statusAfterUnregister { status = statusAfterUnregister }
    }
}

@Suite("Launch at login (SMAppService.mainApp wrapper)")
struct LaunchAtLoginTests {

    @Test("status maps all four LaunchAtLoginStatus values")
    func statusMapping() {
        let cases: [LaunchAtLoginStatus] = [.enabled, .notRegistered, .requiresApproval, .notFound]
        for status in cases {
            let backend = FakeLaunchAtLoginBackend(status: status)
            let service = SMAppLaunchAtLoginService(backend: backend)
            #expect(service.status == status)
            #expect(backend.registerCalls == 0)
            #expect(backend.unregisterCalls == 0)
        }
    }

    @Test("setEnabled(true) calls register only when not registered, returns resulting status")
    func enableCallsRegister() throws {
        let backend = FakeLaunchAtLoginBackend(status: .notRegistered)
        backend.statusAfterRegister = .enabled
        let service = SMAppLaunchAtLoginService(backend: backend)
        let result = try service.setEnabled(true)
        #expect(result == .enabled)
        #expect(service.status == .enabled)
        #expect(backend.registerCalls == 1)
        #expect(backend.unregisterCalls == 0)

        // Already enabled: no duplicate register call.
        let again = try service.setEnabled(true)
        #expect(again == .enabled)
        #expect(backend.registerCalls == 1)
    }

    @Test("enabling can result in requiresApproval (user must approve in System Settings)")
    func enableRequiresApproval() throws {
        let backend = FakeLaunchAtLoginBackend(status: .notRegistered)
        backend.statusAfterRegister = .requiresApproval
        let service = SMAppLaunchAtLoginService(backend: backend)
        let result = try service.setEnabled(true)
        #expect(result == .requiresApproval)
        #expect(backend.registerCalls == 1)
    }

    @Test("setEnabled(false) calls unregister when enabled or awaiting approval")
    func disableCallsUnregister() throws {
        let backend = FakeLaunchAtLoginBackend(status: .enabled)
        backend.statusAfterUnregister = .notRegistered
        let service = SMAppLaunchAtLoginService(backend: backend)
        let result = try service.setEnabled(false)
        #expect(result == .notRegistered)
        #expect(backend.unregisterCalls == 1)
        #expect(backend.registerCalls == 0)

        // Already not registered: no unregister call.
        let again = try service.setEnabled(false)
        #expect(again == .notRegistered)
        #expect(backend.unregisterCalls == 1)

        // requiresApproval can also be unregistered.
        let pending = FakeLaunchAtLoginBackend(status: .requiresApproval)
        pending.statusAfterUnregister = .notRegistered
        let pendingService = SMAppLaunchAtLoginService(backend: pending)
        #expect(try pendingService.setEnabled(false) == .notRegistered)
        #expect(pending.unregisterCalls == 1)
    }

    @Test("register failure surfaces a Chinese LaunchAtLoginError describing enable")
    func enableFailureMessage() {
        let backend = FakeLaunchAtLoginBackend(status: .notRegistered)
        backend.registerError = NSError(domain: "SMAppServiceErrorDomain", code: 1, userInfo: [NSLocalizedDescriptionKey: "模拟注册失败"])
        let service = SMAppLaunchAtLoginService(backend: backend)
        do {
            _ = try service.setEnabled(true)
            Issue.record("expected setEnabled(true) to throw")
        } catch let error as LaunchAtLoginError {
            #expect(error.action == .enable)
            #expect(error.message.contains("无法开启开机启动"))
            #expect(error.message.contains("模拟注册失败"))
            #expect(error.message.contains("登录项"))
            #expect(error.errorDescription == error.message)
            #expect(error.detail == "模拟注册失败")
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
        #expect(backend.registerCalls == 1)
    }

    @Test("unregister failure surfaces a Chinese LaunchAtLoginError describing disable")
    func disableFailureMessage() {
        let backend = FakeLaunchAtLoginBackend(status: .enabled)
        backend.unregisterError = NSError(domain: "SMAppServiceErrorDomain", code: 2, userInfo: [NSLocalizedDescriptionKey: "模拟移除失败"])
        let service = SMAppLaunchAtLoginService(backend: backend)
        do {
            _ = try service.setEnabled(false)
            Issue.record("expected setEnabled(false) to throw")
        } catch let error as LaunchAtLoginError {
            #expect(error.action == .disable)
            #expect(error.message.contains("无法关闭开机启动"))
            #expect(error.message.contains("模拟移除失败"))
            #expect(error.message.contains("登录项"))
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
        #expect(backend.unregisterCalls == 1)
    }

    @Test("live SMAppService service status is read-only and never registers")
    func liveStatusReadOnly() {
        let service = SMAppLaunchAtLoginService()
        let status = service.status
        #expect([LaunchAtLoginStatus.enabled, .notRegistered, .requiresApproval, .notFound].contains(status))
        // Only read `status`. Do NOT call setEnabled on the live service.
    }
}
