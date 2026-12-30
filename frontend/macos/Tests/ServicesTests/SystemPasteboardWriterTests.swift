//
//  SystemPasteboardWriterTests.swift
//  ServicesTests
//
//  Uses uniquely named pasteboards (local.clipora.test.*) with a monitor attached to the same
//  pasteboard. NSPasteboard.general is never written, cleared or read here.
//

import Foundation
import AppKit
import Testing
@testable import CliporaCore

@Suite("SystemPasteboardWriter + clipboard monitor integration")
struct SystemPasteboardWriterTests {

    private func makeGraph(_ label: String) -> (named: TestNamedPasteboard, monitor: SystemClipboardMonitor, writer: SystemPasteboardWriter) {
        let named = TestNamedPasteboard(label)
        let monitor = SystemClipboardMonitor(
            pasteboard: named.pasteboard,
            pollInterval: 0.05,
            frontmostProvider: { ServicesTestSupport.textEdit }
        )
        let writer = SystemPasteboardWriter(pasteboard: named.pasteboard, clipboard: monitor)
        return (named, monitor, writer)
    }

    @Test("text write in original mode writes value + own marker, updates changeCount and flags own write")
    func textWriteOriginal() {
        let graph = makeGraph("writer-text")
        let pb = graph.named.pasteboard
        var events: [ClipboardEvent] = []
        graph.monitor.start { events.append($0) }
        defer { graph.monitor.stop() }
        graph.monitor.pollNow()
        #expect(events.isEmpty)

        let before = pb.changeCount
        let item = ServicesTestSupport.textItem("合成文本写入")
        let result = graph.writer.write(item: item, payloadData: nil, mode: .original)

        #expect(result.didWrite)
        #expect(result.mode == .original)
        #expect(result.kind == .text)
        #expect(result.ownMarkerWritten)
        #expect(result.changeCount == pb.changeCount)
        #expect(result.changeCount > before)
        #expect(result.notices.isEmpty)
        #expect(pb.string(forType: .string) == "合成文本写入")
        #expect(pb.string(forType: PasteboardMarkers.ownWrite) == "1")
        #expect(pb.string(forType: PasteboardWriter.ownMarkerType) == "1")

        let snapshot = ClipboardSnapshot.read(from: pb)
        #expect(snapshot.string(for: .string) == "合成文本写入")
        #expect(snapshot.hasType(PasteboardMarkers.ownWrite))
        #expect(snapshot.changeCount == result.changeCount)

        // Monitor now reports the write as own write with the recorded changeCount.
        graph.monitor.pollNow()
        #expect(events.count == 1)
        guard events.count == 1 else { return }
        #expect(events[0].isOwnWrite)
        #expect(events[0].changeCount == result.changeCount)
        #expect(events[0].snapshot.string(for: .string) == "合成文本写入")

        // A later external copy (no marker) is still captured normally: own-write tracking does not poison later changes.
        let extCount = graph.named.writeExternalString("外部之后")
        graph.monitor.pollNow()
        #expect(events.count == 2)
        #expect(events[1].isOwnWrite == false)
        #expect(events[1].changeCount == extCount)
        #expect(events[1].snapshot.string(for: .string) == "外部之后")
    }

    @Test("plain-text mode writes only plain text for a rich text item, no RTF payload")
    func plainTextMode() {
        let graph = makeGraph("writer-plain")
        let pb = graph.named.pasteboard
        var events: [ClipboardEvent] = []
        graph.monitor.start { events.append($0) }
        defer { graph.monitor.stop() }

        let rtf = Data("{\\rtf1\\ansi Styled}".utf8)
        let item = ClipItem(
            kind: .richText,
            title: "富文本",
            plainText: "纯文本降级",
            previewText: "纯文本降级",
            sourceName: "TextEdit",
            contentHash: "hash-rich-plain",
            byteSize: rtf.count,
            characterCount: 6,
            attachmentType: "public.rtf"
        )
        let result = graph.writer.write(item: item, payloadData: rtf, mode: .plainText)
        #expect(result.didWrite)
        #expect(result.mode == .plainText)
        #expect(result.kind == .richText)
        #expect(result.ownMarkerWritten)
        #expect(result.changeCount == pb.changeCount)
        #expect(pb.string(forType: .string) == "纯文本降级")
        #expect(pb.string(forType: PasteboardMarkers.ownWrite) == "1")
        // No RTF type in plain-text mode.
        #expect(pb.data(forType: NSPasteboard.PasteboardType("public.rtf")) == nil)
        let types = pb.types ?? []
        #expect(types.contains(.string))
        #expect(!types.contains(NSPasteboard.PasteboardType("public.rtf")))

        graph.monitor.pollNow()
        #expect(events.count == 1)
        #expect(events.first?.isOwnWrite == true)
        #expect(events.first?.snapshot.string(for: .string) == "纯文本降级")
    }

    @Test("failed write leaves the pasteboard unchanged and records no own write")
    func failedWrite() {
        let graph = makeGraph("writer-fail")
        let pb = graph.named.pasteboard
        var events: [ClipboardEvent] = []
        graph.monitor.start { events.append($0) }
        defer { graph.monitor.stop() }

        let before = pb.changeCount
        let empty = ServicesTestSupport.textItem("")
        let result = graph.writer.write(item: empty, payloadData: nil, mode: .original)
        #expect(result.didWrite == false)
        #expect(result.ownMarkerWritten == false)
        #expect(result.changeCount == before)
        #expect(pb.changeCount == before)
        #expect(pb.data(forType: PasteboardMarkers.ownWrite) == nil)

        graph.monitor.pollNow()
        #expect(events.isEmpty)

        // The next external write is still captured (not flagged own).
        let extCount = graph.named.writeExternalString("第一次成功写入")
        graph.monitor.pollNow()
        #expect(events.count == 1)
        #expect(events.first?.isOwnWrite == false)
        #expect(events.first?.changeCount == extCount)
    }

    @Test("link item writes title + URL text in both modes with own marker")
    func linkWrite() {
        let graph = makeGraph("writer-link")
        let pb = graph.named.pasteboard
        var events: [ClipboardEvent] = []
        graph.monitor.start { events.append($0) }
        defer { graph.monitor.stop() }

        let item = ClipItem(
            kind: .link,
            title: "示例",
            plainText: "示例\nhttps://example.com/path",
            previewText: "https://example.com/path",
            sourceName: "Safari",
            contentHash: "hash-link",
            byteSize: 30,
            url: "https://example.com/path",
            characterCount: 20
        )
        let result = graph.writer.write(item: item, payloadData: nil, mode: .original)
        #expect(result.didWrite)
        #expect(result.kind == .link)
        #expect(pb.string(forType: .string) == "示例\nhttps://example.com/path")
        #expect(pb.string(forType: PasteboardMarkers.ownWrite) == "1")
        graph.monitor.pollNow()
        #expect(events.count == 1)
        #expect(events.first?.isOwnWrite == true)
        #expect(events.first?.snapshot.string(for: .string) == "示例\nhttps://example.com/path")
    }
}
