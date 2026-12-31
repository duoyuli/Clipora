//
//  SystemClipboardMonitor.swift
//  CliporaCore
//
//  real clipboard monitoring service. Polls an NSPasteboard's changeCount on the main
//  queue (default NSPasteboard.general, injectable for tests — ServicesTests only ever use
//  uniquely named pasteboards, never .general), snapshots changes and delivers ClipboardEvent
//  on the main queue.
//
//  Own-write attribution (E-5) relies only on real signals recorded in OwnWriteTracker: the
//  PasteboardMarkers.ownWrite marker on the snapshot, or a changeCount matching a write
//  recorded through `noteOwnWrite`. Being the frontmost application is NOT an own-write signal:
//  while Clipora is frontmost (shelf/preferences/dialog open), external processes such as
//  a CLI `pbcopy`, a helper, or a background app may still write the pasteboard. In that case
//  the event is a normal external capture and its source falls back to the most recent external
//  frontmost application (tracked from NSWorkspace.didActivateApplicationNotification, the
//  same semantics as SystemPasteAutomation.lastExternalApp), or `.unknown` if none was seen.
//

import Foundation
import AppKit

public final class SystemClipboardMonitor: ClipboardMonitoringService {
    /// Default polling interval.
    public static let defaultPollInterval: TimeInterval = 0.18
    /// How long to wait for an app that cleared the pasteboard to finish filling it.
    static let fillTimeout: TimeInterval = 5

    public let pollInterval: TimeInterval
    private let pasteboard: NSPasteboard
    private let ownWriteTracker: OwnWriteTracker
    private let frontmostProvider: () -> ExternalAppInfo?
    private let activationInfoProvider: (Notification) -> ExternalAppInfo?
    private let notificationCenter: NotificationCenter
    private let nowProvider: () -> Date
    private let ownPID: pid_t
    private let ownBundleID: String
    private let lock = NSLock()

    private var timer: DispatchSourceTimer?
    private var handler: ((ClipboardEvent) -> Void)?
    private var lastChangeCount: Int
    private var lastChangeAt: Date?
    private var filling: (changeCount: Int, since: Date, source: CaptureSource)?
    private var running = false
    private var lastExternalApp: ExternalAppInfo?
    private var activationObserver: NSObjectProtocol?

    /// Production initializer: polls `NSPasteboard.general`.
    public convenience init() {
        self.init(pasteboard: .general)
    }

    /// Injectable initializer. `pasteboard` defaults to `.general`; tests pass a named pasteboard.
    public init(pasteboard: NSPasteboard = .general,
                pollInterval: TimeInterval = SystemClipboardMonitor.defaultPollInterval,
                ownWriteTracker: OwnWriteTracker = OwnWriteTracker(),
                frontmostProvider: @escaping () -> ExternalAppInfo? = SystemClipboardMonitor.liveFrontmostApplication,
                activationInfoProvider: @escaping (Notification) -> ExternalAppInfo? = SystemClipboardMonitor.liveActivationInfo,
                notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
                nowProvider: @escaping () -> Date = Date.init,
                ownPID: pid_t = ProcessInfo.processInfo.processIdentifier,
                ownBundleID: String = AppIdentity.bundleID) {
        self.pasteboard = pasteboard
        self.pollInterval = max(0.01, pollInterval)
        self.ownWriteTracker = ownWriteTracker
        self.frontmostProvider = frontmostProvider
        self.activationInfoProvider = activationInfoProvider
        self.notificationCenter = notificationCenter
        self.nowProvider = nowProvider
        self.ownPID = ownPID
        self.ownBundleID = ownBundleID
        self.lastChangeCount = pasteboard.changeCount
    }

    /// Read-only live frontmost application snapshot (never activates or modifies anything).
    public static func liveFrontmostApplication() -> ExternalAppInfo? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return externalInfo(from: app)
    }

    /// Extract the activated application from an `NSWorkspace.didActivateApplicationNotification`.
    public static func liveActivationInfo(_ notification: Notification) -> ExternalAppInfo? {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return nil }
        return externalInfo(from: app)
    }

    private static func externalInfo(from app: NSRunningApplication) -> ExternalAppInfo {
        let name = app.localizedName ?? app.bundleIdentifier ?? L("未知来源", "Unknown source")
        return ExternalAppInfo(bundleID: app.bundleIdentifier, name: name, pid: app.processIdentifier, bundleURL: app.bundleURL)
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    public func start(handler: @escaping (ClipboardEvent) -> Void) {
        lock.lock()
        self.handler = handler
        if running {
            lock.unlock()
            return // idempotent: keep the existing timer and baseline
        }
        running = true
        lastChangeCount = pasteboard.changeCount
        lastChangeAt = nil
        filling = nil
        if lastExternalApp == nil, let seed = frontmostProvider(), !isSelf(seed) {
            // Seed from the current frontmost app (lock is held here).
            lastExternalApp = seed
        }
        if activationObserver == nil {
            activationObserver = notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: nil
            ) { [weak self] notification in
                guard let self else { return }
                if let app = self.activationInfoProvider(notification) {
                    self.noteActivation(app)
                } else {
                    self.noteActivation(self.frontmostProvider())
                }
            }
        }
        let interval = pollInterval
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(20))
        source.setEventHandler { [weak self] in
            self?.pollNow()
        }
        timer = source
        source.resume()
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        running = false
        handler = nil
        let source = timer
        timer = nil
        let observer = activationObserver
        activationObserver = nil
        lock.unlock()
        if let observer {
            notificationCenter.removeObserver(observer)
        }
        source?.setEventHandler {}
        source?.cancel()
    }

    deinit {
        if let observer = activationObserver {
            notificationCenter.removeObserver(observer)
        }
    }

    public func noteOwnWrite(changeCount: Int) {
        lock.lock()
        ownWriteTracker.recordWrite(changeCount: changeCount)
        lock.unlock()
    }

    /// Check the pasteboard once and deliver an event if changeCount changed.
    /// The timer calls this on the main queue, and the shelf before it opens.
    public func pollNow() {
        lock.lock()
        guard running else {
            lock.unlock()
            return
        }
        let currentCount = pasteboard.changeCount
        guard currentCount != lastChangeCount else {
            lock.unlock()
            return
        }
        lock.unlock()
        // Track the live frontmost app (external activations update the fallback target; self
        // is ignored) then resolve the source outside the lock.
        let frontmost = frontmostProvider()
        noteActivation(frontmost)
        let currentSource = makeSource(frontmost: frontmost, lastExternal: currentLastExternalApp())

        lock.lock()
        guard running else {
            lock.unlock()
            return
        }
        let now = nowProvider()
        let snapshot = ClipboardSnapshot.read(from: pasteboard)
        let resolvedCount = snapshot.changeCount ?? currentCount
        // Clearing the pasteboard changes the count; filling it afterwards does not. A large image can
        // take longer than a poll to arrive, so look again instead of taking the gap for the content.
        let started = filling?.changeCount == resolvedCount ? filling : nil
        let change = started ?? (resolvedCount, now, currentSource)
        if snapshot.isIncomplete, now.timeIntervalSince(change.since) < Self.fillTimeout {
            filling = change
            lock.unlock()
            return
        }
        filling = nil
        let eventTime = change.since
        let previous = lastChangeAt
        lastChangeCount = resolvedCount
        lastChangeAt = eventTime
        let own = ownWriteTracker.isOwnWrite(snapshot: snapshot)
        let handlerCopy = handler
        lock.unlock()
        let event = ClipboardEvent(
            snapshot: snapshot,
            source: change.source,
            changeCount: resolvedCount,
            timestamp: eventTime,
            previousChangeAt: previous,
            isOwnWrite: own
        )
        handlerCopy?(event)
    }

    // MARK: - Source mapping

    /// Own-app identity check used only to filter the frontmost-app candidate; never to flag a
    /// pasteboard change as an own write.
    private func isSelf(_ app: ExternalAppInfo) -> Bool {
        if app.pid == ownPID { return true }
        if let bundle = app.bundleID, bundle == ownBundleID { return true }
        return false
    }

    /// Record an activated application; own app is ignored so the last external source stays
    /// available while Clipora shows its shelf/preferences/dialog.
    private func noteActivation(_ app: ExternalAppInfo?) {
        guard let app, !isSelf(app) else { return }
        lock.lock()
        lastExternalApp = app
        lock.unlock()
    }

    private func currentLastExternalApp() -> ExternalAppInfo? {
        lock.lock()
        defer { lock.unlock() }
        return lastExternalApp
    }

    private func makeSource(frontmost: ExternalAppInfo?, lastExternal: ExternalAppInfo?) -> CaptureSource {
        if let app = frontmost, !isSelf(app) {
            return externalSource(app)
        }
        if let app = lastExternal, !isSelf(app) {
            return externalSource(app)
        }
        return .unknown
    }

    private func externalSource(_ app: ExternalAppInfo) -> CaptureSource {
        let trimmed = app.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return CaptureSource(appName: trimmed.isEmpty ? L("未知来源", "Unknown source") : trimmed, bundleID: app.bundleID, isOwnApp: false)
    }
}
