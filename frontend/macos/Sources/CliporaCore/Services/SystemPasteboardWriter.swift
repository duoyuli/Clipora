//
//  SystemPasteboardWriter.swift
//  CliporaCore
//
//  SystemPasteboardWriting implementation. Writes via PasteboardWriter to an NSPasteboard
//  (default NSPasteboard.general) and records own writes on the shared clipboard monitor so the
//  capture pipeline skips them (E-5). Tests inject a named pasteboard and a monitor on it.
//

import Foundation
import AppKit

public final class SystemPasteboardWriter: SystemPasteboardWriting {
    public let pasteboard: NSPasteboard
    let clipboard: ClipboardMonitoringService

    public init(pasteboard: NSPasteboard = .general, clipboard: ClipboardMonitoringService) {
        self.pasteboard = pasteboard
        self.clipboard = clipboard
    }

    public func stillOwnsWrite(_ count: Int) -> Bool {
        pasteboard.types?.contains(PasteboardMarkers.ownWrite) == true && pasteboard.changeCount == count
    }

    @discardableResult
    public func write(item: ClipItem, payloadData: Data?, mode: PasteMode) -> PasteboardWriteResult {
        let result = PasteboardWriter.write(item: item, payloadData: payloadData, mode: mode, to: pasteboard)
        if result.didWrite {
            clipboard.noteOwnWrite(changeCount: result.changeCount)
        }
        return result
    }
}
