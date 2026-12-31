//
//  ClipboardMonitorTests.swift
//  ServicesTests
//
//  Named pasteboards only (local.clipora.test.*), never NSPasteboard.general.
//

import Foundation
import AppKit
import Testing
@testable import CliporaCore

@Suite("Clipboard monitor (real SystemClipboardMonitor)")
struct ClipboardMonitorTests {

    @Test("external change delivers event with snapshot, source and changeCount")
    func externalChangeDeliversEvent() {
        let named = TestNamedPasteboard("monitor-external")
        let pb = named.pasteboard
        let clock = MutableClock()
        let monitor = SystemClipboardMonitor(
            pasteboard: pb,
            pollInterval: 0.05,
            frontmostProvider: { ServicesTestSupport.textEdit },
            nowProvider: { clock.now }
        )
        var events: [ClipboardEvent] = []
        monitor.start { events.append($0) }
        defer { monitor.stop() }
        #expect(monitor.isRunning)

        let count1 = named.writeExternalString("外部文本一")
        monitor.pollNow()
        #expect(events.count == 1)
        guard events.count == 1 else { return }
        let first = events[0]
        #expect(first.snapshot.string(for: .string) == "外部文本一")
        #expect(first.changeCount == count1)
        #expect(first.source == CaptureSource(appName: "TextEdit", bundleID: "com.apple.TextEdit", isOwnApp: false))
        #expect(first.isOwnWrite == false)
        #expect(first.previousChangeAt == nil)
        #expect(first.timestamp == clock.now)

        // Polling again without a pasteboard change does not deliver duplicates.
        monitor.pollNow()
        #expect(events.count == 1)

        // Consecutive change: previousChangeAt points at the first change timestamp.
        let firstTimestamp = first.timestamp
        clock.advance(1.5)
        let count2 = named.writeExternalString("外部文本二")
        monitor.pollNow()
        #expect(events.count == 2)
        guard events.count == 2 else { return }
        let second = events[1]
        #expect(second.snapshot.string(for: .string) == "外部文本二")
        #expect(second.changeCount == count2)
        #expect(second.previousChangeAt == firstTimestamp)
        #expect(second.timestamp == clock.now)
    }

    @Test("noteOwnWrite flags the matching change as own write (changeCount and marker)")
    func ownWriteFlagging() {
        let named = TestNamedPasteboard("monitor-own")
        let pb = named.pasteboard
        let clock = MutableClock()
        let monitor = SystemClipboardMonitor(
            pasteboard: pb,
            pollInterval: 0.05,
            frontmostProvider: { ServicesTestSupport.textEdit },
            nowProvider: { clock.now }
        )
        var events: [ClipboardEvent] = []
        monitor.start { events.append($0) }
        defer { monitor.stop() }

        // Own write through PasteboardWriter (adds marker) + noteOwnWrite, as SystemPasteboardWriter does.
        let result = PasteboardWriter.write(item: ServicesTestSupport.textItem("自身写入"), payloadData: nil, mode: .original, to: pb)
        #expect(result.didWrite)
        monitor.noteOwnWrite(changeCount: result.changeCount)
        monitor.pollNow()
        #expect(events.count == 1)
        guard events.count == 1 else { return }
        #expect(events[0].isOwnWrite)
        #expect(events[0].changeCount == result.changeCount)
        #expect(events[0].snapshot.hasType(PasteboardMarkers.ownWrite))

        // A subsequent external write without marker is NOT own write, even though an own write was recorded before.
        let extCount = named.writeExternalString("外部写入")
        monitor.pollNow()
        #expect(events.count == 2)
        guard events.count == 2 else { return }
        #expect(events[1].isOwnWrite == false)
        #expect(events[1].changeCount == extCount)
        #expect(events[1].previousChangeAt == events[0].timestamp)

        // noteOwnWrite alone (no marker, e.g. plain item written externally to the same pasteboard) also flags by changeCount.
        let plain = NSPasteboardItem()
        plain.setData(Data("按 changeCount 识别".utf8), forType: .string)
        pb.clearContents()
        pb.writeObjects([plain])
        monitor.noteOwnWrite(changeCount: pb.changeCount)
        monitor.pollNow()
        #expect(events.count == 3)
        guard events.count == 3 else { return }
        #expect(events[2].isOwnWrite)
        #expect(events[2].snapshot.hasType(PasteboardMarkers.ownWrite) == false)
    }

    @Test("an image written after the clipboard was cleared is still captured, once")
    func slowImageWrite() throws {
        let named = TestNamedPasteboard("monitor-slow")
        let pb = named.pasteboard
        let clock = MutableClock()
        var frontmost = ServicesTestSupport.textEdit
        let monitor = SystemClipboardMonitor(pasteboard: pb, pollInterval: 60, frontmostProvider: { frontmost }, nowProvider: { clock.now })
        var events: [ClipboardEvent] = []
        monitor.start { events.append($0) }
        defer { monitor.stop() }

        // A browser clears first, then spends a while encoding the image.
        let copiedAt = clock.now
        let count = pb.clearContents()
        monitor.pollNow()
        clock.advance(0.4)
        monitor.pollNow()
        #expect(events.isEmpty)

        // The person has moved on to another app by the time the image arrives.
        frontmost = ExternalAppInfo(bundleID: "com.example.other", name: "Other", pid: 4343, bundleURL: nil)
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let item = NSPasteboardItem()
        item.setData(try #require(rep.representation(using: .png, properties: [:])), forType: .png)
        pb.writeObjects([item])
        #expect(pb.changeCount == count)
        clock.advance(0.2)
        monitor.pollNow()
        monitor.pollNow()
        #expect(events.count == 1)
        let event = try #require(events.first)
        #expect(ClipParser.parse(snapshot: event.snapshot, source: event.source)?.kind == .image)
        #expect(event.source.appName == "TextEdit")
        #expect(event.timestamp == copiedAt)
    }

    @Test("a clipboard that stays empty stops being watched and does not block the next copy")
    func emptyClipboard() {
        let named = TestNamedPasteboard("monitor-empty")
        let clock = MutableClock()
        let monitor = SystemClipboardMonitor(pasteboard: named.pasteboard, pollInterval: 60,
                                             frontmostProvider: { ServicesTestSupport.textEdit }, nowProvider: { clock.now })
        var events: [ClipboardEvent] = []
        monitor.start { events.append($0) }
        defer { monitor.stop() }
        named.pasteboard.clearContents()
        monitor.pollNow()
        clock.advance(6)
        monitor.pollNow()
        monitor.pollNow()
        #expect(events.map(\.snapshot.isEmpty) == [true])
        named.pasteboard.clearContents()
        monitor.pollNow()
        named.writeExternalString("next")
        monitor.pollNow()
        #expect(events.count == 2)
        #expect(events.last?.snapshot.string(for: .string) == "next")
    }

    @Test("stop halts callbacks and start/stop are idempotent")
    func stopAndIdempotentStart() {
        let named = TestNamedPasteboard("monitor-stop")
        let pb = named.pasteboard
        let monitor = SystemClipboardMonitor(
            pasteboard: pb,
            pollInterval: 0.05,
            frontmostProvider: { ServicesTestSupport.textEdit }
        )
        var events: [ClipboardEvent] = []

        // start twice keeps a single handler / timer and does not deliver stale changes.
        named.writeExternalString("启动前的旧内容")
        monitor.start { events.append($0) }
        monitor.start { events.append($0) }
        #expect(monitor.isRunning)
        monitor.pollNow()
        #expect(events.isEmpty)

        named.writeExternalString("启动后的内容")
        monitor.pollNow()
        #expect(events.count == 1)

        monitor.stop()
        monitor.stop()
        #expect(!monitor.isRunning)

        named.writeExternalString("停止后的内容")
        monitor.pollNow()
        #expect(events.count == 1)

        // Restart: baseline is reset to the current pasteboard, new changes deliver again.
        monitor.start { events.append($0) }
        #expect(monitor.isRunning)
        monitor.pollNow()
        #expect(events.count == 1)
        named.writeExternalString("重启后的内容")
        monitor.pollNow()
        #expect(events.count == 2)
        monitor.stop()
    }

    @Test("source mapping excludes own app pid/bundle id from frontmost and falls back to last external or 未知来源")
    func sourceMapping() {
        let named = TestNamedPasteboard("monitor-source")
        let pb = named.pasteboard

        // Own app by bundle id, never saw an external app → external write is NOT own write,
        // and source falls back to .unknown (从未见过外部应用).
        let byBundle = SystemClipboardMonitor(
            pasteboard: pb,
            pollInterval: 0.05,
            frontmostProvider: { ExternalAppInfo(bundleID: AppIdentity.bundleID, name: "Clipora", pid: 5000) },
            notificationCenter: NotificationCenter(),
            ownPID: 12345,
            ownBundleID: AppIdentity.bundleID
        )
        var bundleEvents: [ClipboardEvent] = []
        byBundle.start { bundleEvents.append($0) }
        named.writeExternalString("自身前台无外部来源")
        byBundle.pollNow()
        #expect(bundleEvents.count == 1)
        #expect(bundleEvents[0].isOwnWrite == false)
        #expect(bundleEvents[0].source == .unknown)
        #expect(bundleEvents[0].source.isOwnApp == false)
        #expect(ClipboardCapture.evaluate(event: bundleEvents[0], preferences: Preferences()).didCapture)
        byBundle.stop()

        // Own app by pid → same contract: not an own write, source .unknown without history.
        let byPID = SystemClipboardMonitor(
            pasteboard: pb,
            pollInterval: 0.05,
            frontmostProvider: { ExternalAppInfo(bundleID: "com.example.helper", name: "Clipora", pid: 777) },
            notificationCenter: NotificationCenter(),
            ownPID: 777,
            ownBundleID: AppIdentity.bundleID
        )
        var pidEvents: [ClipboardEvent] = []
        byPID.start { pidEvents.append($0) }
        named.writeExternalString("自身 pid 前台")
        byPID.pollNow()
        #expect(pidEvents.count == 1)
        #expect(pidEvents[0].isOwnWrite == false)
        #expect(pidEvents[0].source == .unknown)
        #expect(pidEvents[0].source.isOwnApp == false)
        byPID.stop()

        // No frontmost app → 未知来源.
        let noApp = SystemClipboardMonitor(
            pasteboard: pb,
            pollInterval: 0.05,
            frontmostProvider: { nil },
            notificationCenter: NotificationCenter()
        )
        var noAppEvents: [ClipboardEvent] = []
        noApp.start { noAppEvents.append($0) }
        named.writeExternalString("无前台")
        noApp.pollNow()
        #expect(noAppEvents.count == 1)
        #expect(noAppEvents[0].source == .unknown)
        #expect(noAppEvents[0].source.appName == "未知来源")
        #expect(noAppEvents[0].source.isOwnApp == false)
        noApp.stop()

        // Blank frontmost name falls back to 未知来源 while keeping bundle id.
        let blank = SystemClipboardMonitor(
            pasteboard: pb,
            pollInterval: 0.05,
            frontmostProvider: { ExternalAppInfo(bundleID: "com.example.blank", name: "   ", pid: 4321) },
            notificationCenter: NotificationCenter()
        )
        var blankEvents: [ClipboardEvent] = []
        blank.start { blankEvents.append($0) }
        named.writeExternalString("空白来源名")
        blank.pollNow()
        #expect(blankEvents.count == 1)
        #expect(blankEvents[0].source.appName == "未知来源")
        #expect(blankEvents[0].source.bundleID == "com.example.blank")
        blank.stop()
    }

    @Test("frontmost own app by bundle id attributes external write to the last external app (TextEdit), not own write")
    func ownFrontmostByBundleIDAttributesToLastExternal() {
        let named = TestNamedPasteboard("monitor-own-front-bundle")
        let pb = named.pasteboard
        let center = NotificationCenter()
        var frontmost = ServicesTestSupport.textEdit
        let monitor = SystemClipboardMonitor(
            pasteboard: pb,
            pollInterval: 0.05,
            frontmostProvider: { frontmost },
            notificationCenter: center,
            ownPID: 12345,
            ownBundleID: AppIdentity.bundleID
        )
        var events: [ClipboardEvent] = []
        monitor.start { events.append($0) }
        defer { monitor.stop() }

        // TextEdit was frontmost at start (seeded) and reported via didActivate notification.
        center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        // Clipora itself becomes frontmost (shelf/preferences/dialog).
        frontmost = ExternalAppInfo(bundleID: AppIdentity.bundleID, name: "Clipora", pid: 5000)
        center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)

        // External process writes without an own-write marker while Clipora is frontmost.
        let count = named.writeExternalString("外部进程写入")
        monitor.pollNow()
        #expect(events.count == 1)
        guard events.count == 1 else { return }
        #expect(events[0].changeCount == count)
        #expect(events[0].isOwnWrite == false)
        #expect(events[0].source == CaptureSource(appName: "TextEdit", bundleID: "com.apple.TextEdit", isOwnApp: false))
        #expect(events[0].source.isOwnApp == false)
        let outcome = ClipboardCapture.evaluate(event: events[0], preferences: Preferences())
        #expect(outcome.didCapture)
        #expect(outcome.clip?.sourceName == "TextEdit")
    }

    @Test("frontmost own app by pid attributes external write to the last external app or unknown; own signals still flagged")
    func ownFrontmostByPIDAndOwnSignals() {
        let named = TestNamedPasteboard("monitor-own-front-pid")
        let pb = named.pasteboard
        let center = NotificationCenter()
        let selfApp = ExternalAppInfo(bundleID: "com.example.helper", name: "Clipora", pid: 777)
        var frontmost = ServicesTestSupport.textEdit
        let monitor = SystemClipboardMonitor(
            pasteboard: pb,
            pollInterval: 0.05,
            frontmostProvider: { frontmost },
            activationInfoProvider: { _ in frontmost },
            notificationCenter: center,
            ownPID: 777,
            ownBundleID: AppIdentity.bundleID
        )
        var events: [ClipboardEvent] = []
        monitor.start { events.append($0) }
        defer { monitor.stop() }

        // External write while TextEdit frontmost (baseline behavior unchanged).
        named.writeExternalString("外部前置")
        monitor.pollNow()
        // Move to own app by pid; activation notification carries the app via activationInfoProvider.
        frontmost = selfApp
        center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil, userInfo: ["test": true])

        named.writeExternalString("pid 匹配的前台")
        monitor.pollNow()
        #expect(events.count == 2)
        guard events.count == 2 else { return }
        #expect(events[0].isOwnWrite == false)
        #expect(events[0].source.bundleID == "com.apple.TextEdit")
        #expect(events[1].isOwnWrite == false)
        #expect(events[1].source.bundleID == "com.apple.TextEdit")
        #expect(events[1].source.isOwnApp == false)
        #expect(ClipboardCapture.evaluate(event: events[1], preferences: Preferences()).didCapture)

        // Own write (marker + noteOwnWrite changeCount) while own app frontmost is still skipped.
        let result = PasteboardWriter.write(item: ServicesTestSupport.textItem("自身写回"), payloadData: nil, mode: .original, to: pb)
        #expect(result.didWrite)
        monitor.noteOwnWrite(changeCount: result.changeCount)
        monitor.pollNow()
        #expect(events.count == 3)
        guard events.count == 3 else { return }
        #expect(events[2].isOwnWrite)
        #expect(events[2].source == CaptureSource(appName: "TextEdit", bundleID: "com.apple.TextEdit", isOwnApp: false))
        #expect(ClipboardCapture.evaluate(event: events[2], preferences: Preferences()).rejection == .ownWrite)

        // Marker-only own write (no noteOwnWrite) while own app frontmost → flagged by marker.
        let item = NSPasteboardItem()
        item.setData(Data("仅标记".utf8), forType: .string)
        item.setData(Data("1".utf8), forType: PasteboardMarkers.ownWrite)
        pb.clearContents()
        pb.writeObjects([item])
        monitor.pollNow()
        #expect(events.count == 4)
        guard events.count == 4 else { return }
        #expect(events[3].isOwnWrite)
        #expect(ClipboardCapture.evaluate(event: events[3], preferences: Preferences()).rejection == .ownWrite)

        // changeCount-only own write (noteOwnWrite, no marker) while own app frontmost.
        let plain = NSPasteboardItem()
        plain.setData(Data("按 changeCount".utf8), forType: .string)
        pb.clearContents()
        pb.writeObjects([plain])
        monitor.noteOwnWrite(changeCount: pb.changeCount)
        monitor.pollNow()
        #expect(events.count == 5)
        guard events.count == 5 else { return }
        #expect(events[4].isOwnWrite)
        #expect(events[4].snapshot.hasType(PasteboardMarkers.ownWrite) == false)
        #expect(ClipboardCapture.evaluate(event: events[4], preferences: Preferences()).rejection == .ownWrite)
    }

    @Test("activation notification records external app used as attribution fallback")
    func activationNotificationTracking() {
        let named = TestNamedPasteboard("monitor-activation")
        let pb = named.pasteboard
        let center = NotificationCenter()
        let notes = ExternalAppInfo(bundleID: "com.apple.Notes", name: "备忘录", pid: 9001)
        let selfApp = ExternalAppInfo(bundleID: AppIdentity.bundleID, name: "Clipora", pid: 4242)
        var current: ExternalAppInfo? = selfApp
        var activated: ExternalAppInfo = selfApp
        let monitor = SystemClipboardMonitor(
            pasteboard: pb,
            pollInterval: 0.05,
            frontmostProvider: { current },
            activationInfoProvider: { _ in activated },
            notificationCenter: center,
            ownPID: 4242,
            ownBundleID: AppIdentity.bundleID
        )
        var events: [ClipboardEvent] = []
        monitor.start { events.append($0) }
        defer { monitor.stop() }

        // Simulated didActivate with Notes user info.
        activated = notes
        center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil, userInfo: ["app": notes])
        // Then Clipora activates; current is self and notification carries self.
        current = selfApp
        activated = selfApp
        center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil, userInfo: ["app": selfApp])

        named.writeExternalString("备忘录后前台转自身")
        monitor.pollNow()
        #expect(events.count == 1)
        #expect(events[0].isOwnWrite == false)
        #expect(events[0].source == CaptureSource(appName: "备忘录", bundleID: "com.apple.Notes", isOwnApp: false))
    }

    @MainActor
    @Test("main-queue timer polls without manual pollNow and delivers on the main thread")
    func timerPolling() async throws {
        let named = TestNamedPasteboard("monitor-timer")
        let pb = named.pasteboard
        let monitor = SystemClipboardMonitor(
            pasteboard: pb,
            pollInterval: 0.03,
            frontmostProvider: { ServicesTestSupport.textEdit }
        )
        var events: [ClipboardEvent] = []
        var deliveredOnMainThread = false
        monitor.start { event in
            events.append(event)
            deliveredOnMainThread = Thread.isMainThread
        }
        defer { monitor.stop() }

        named.writeExternalString("定时轮询内容")
        let deadline = Date().addingTimeInterval(1.5)
        while events.isEmpty && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(events.count == 1)
        #expect(events.first?.snapshot.string(for: .string) == "定时轮询内容")
        #expect(deliveredOnMainThread)

        monitor.stop()
        named.writeExternalString("停止后不应回调")
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(events.count == 1)
    }
}
