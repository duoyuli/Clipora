//
//  PasteboardWriter.swift
//  CliporaCore
//
//  Pure pasteboard writing logic: ClipItem -> NSPasteboard (text/link/richText/image/file,
//  original or plain-text mode). Writes our own marker type and returns the new changeCount
//  so the clipboard monitor can skip the resulting change (E-5).
//
//  Callers choose the pasteboard (in production NSPasteboard.general via service;
//  tests use named pasteboards such as "local.clipora.test.*").
//

import Foundation
import AppKit

public enum PasteMode: String, Codable, Equatable, Sendable {
    case original
    case plainText
}

public struct PasteboardWriteResult: Equatable, Sendable {
    public let didWrite: Bool
    public let changeCount: Int
    public let mode: PasteMode
    public let kind: ClipKind
    /// True when a plain-text paste was requested for an image; the image was written as-is (AC-25).
    public let imageWithoutPlainTextForm: Bool
    /// True when rich text was requested but its payload was unavailable, so plain text was written instead.
    public let usedPlainTextFallbackForRichText: Bool
    /// File names skipped because they no longer exist on disk (E-12).
    public let skippedFiles: [String]
    /// Human-readable notices for the UI toast.
    public let notices: [String]
    /// True when the own-write marker type was included in the write.
    public let ownMarkerWritten: Bool
}

public enum PasteboardWriter {
    public static let ownMarkerType: NSPasteboard.PasteboardType = PasteboardMarkers.ownWrite
    private static let markerData = Data("1".utf8)

    /// Write `item` to `pasteboard`. Never call with `NSPasteboard.general` in tests.
    public static func write(item: ClipItem,
                             payloadData: Data?,
                             mode: PasteMode,
                             to pasteboard: NSPasteboard) -> PasteboardWriteResult {
        switch item.kind {
        case .text:
            return writeTextLike(item.plainText, item: item, mode: mode, to: pasteboard, notice: L("内容为空，无法复制", "Nothing to copy"))

        case .link:
            // The title is only a guess for the card; paste the address alone.
            let content = item.url ?? item.plainText
            return writeTextLike(content, item: item, mode: mode, to: pasteboard, notice: L("链接内容为空，无法复制", "Empty link"))

        case .richText:
            return writeRichText(item: item, payloadData: payloadData, mode: mode, to: pasteboard)

        case .image:
            return writeImage(item: item, payloadData: payloadData, mode: mode, to: pasteboard)

        case .file:
            return writeFiles(item: item, mode: mode, to: pasteboard)
        }
    }

    private static func writeFailure(_ item: ClipItem, _ mode: PasteMode, _ pasteboard: NSPasteboard) -> PasteboardWriteResult {
        PasteboardWriteResult(didWrite: false, changeCount: pasteboard.changeCount, mode: mode, kind: item.kind,
                              imageWithoutPlainTextForm: false, usedPlainTextFallbackForRichText: false,
                              skippedFiles: [], notices: [L("无法复制该内容", "Could not copy this item")], ownMarkerWritten: false)
    }

    // MARK: - Text / link

    private static func writeTextLike(_ text: String, item: ClipItem, mode: PasteMode, to pasteboard: NSPasteboard, notice: String) -> PasteboardWriteResult {
        guard !text.isEmpty else {
            return PasteboardWriteResult(didWrite: false, changeCount: pasteboard.changeCount, mode: mode, kind: item.kind,
                                         imageWithoutPlainTextForm: false, usedPlainTextFallbackForRichText: false,
                                         skippedFiles: [], notices: [notice], ownMarkerWritten: false)
        }
        let pbItem = NSPasteboardItem()
        pbItem.setString(text, forType: .string)
        pbItem.setData(markerData, forType: ownMarkerType)
        pasteboard.clearContents()
        guard pasteboard.writeObjects([pbItem]) else {
            return writeFailure(item, mode, pasteboard)
        }
        return PasteboardWriteResult(didWrite: true, changeCount: pasteboard.changeCount, mode: mode, kind: item.kind,
                                     imageWithoutPlainTextForm: false, usedPlainTextFallbackForRichText: false,
                                     skippedFiles: [], notices: [], ownMarkerWritten: true)
    }

    // MARK: - Rich text

    private static func writeRichText(item: ClipItem, payloadData: Data?, mode: PasteMode, to pasteboard: NSPasteboard) -> PasteboardWriteResult {
        if mode == .original, let payloadData, !payloadData.isEmpty {
            let uti = item.attachmentType ?? "public.rtf"
            let pbItem = NSPasteboardItem()
            pbItem.setData(payloadData, forType: NSPasteboard.PasteboardType(uti))
            if !item.plainText.isEmpty {
                pbItem.setString(item.plainText, forType: .string)
            }
            pbItem.setData(markerData, forType: ownMarkerType)
            pasteboard.clearContents()
            guard pasteboard.writeObjects([pbItem]) else {
                return writeFailure(item, mode, pasteboard)
            }
            return PasteboardWriteResult(didWrite: true, changeCount: pasteboard.changeCount, mode: mode, kind: item.kind,
                                         imageWithoutPlainTextForm: false, usedPlainTextFallbackForRichText: false,
                                         skippedFiles: [], notices: [], ownMarkerWritten: true)
        }
        if mode == .original {
            // Payload missing: degrade honestly to plain text with a notice.
            let pbItem = NSPasteboardItem()
            pbItem.setString(item.plainText, forType: .string)
            pbItem.setData(markerData, forType: ownMarkerType)
            pasteboard.clearContents()
            guard pasteboard.writeObjects([pbItem]) else {
                return writeFailure(item, mode, pasteboard)
            }
            return PasteboardWriteResult(didWrite: true, changeCount: pasteboard.changeCount, mode: mode, kind: item.kind,
                                         imageWithoutPlainTextForm: false, usedPlainTextFallbackForRichText: true,
                                         skippedFiles: [], notices: [L("富文本数据不可用，已按纯文本复制", "Rich text unavailable. Copied plain text.")], ownMarkerWritten: true)
        }
        // Plain-text mode: only the plain-text representation.
        guard !item.plainText.isEmpty else {
            return PasteboardWriteResult(didWrite: false, changeCount: pasteboard.changeCount, mode: mode, kind: item.kind,
                                         imageWithoutPlainTextForm: false, usedPlainTextFallbackForRichText: false,
                                         skippedFiles: [], notices: [L("富文本内容为空，无法复制", "Empty rich text")], ownMarkerWritten: false)
        }
        let pbItem = NSPasteboardItem()
        pbItem.setString(item.plainText, forType: .string)
        pbItem.setData(markerData, forType: ownMarkerType)
        pasteboard.clearContents()
        guard pasteboard.writeObjects([pbItem]) else {
            return writeFailure(item, mode, pasteboard)
        }
        return PasteboardWriteResult(didWrite: true, changeCount: pasteboard.changeCount, mode: mode, kind: item.kind,
                                     imageWithoutPlainTextForm: false, usedPlainTextFallbackForRichText: false,
                                     skippedFiles: [], notices: [], ownMarkerWritten: true)
    }

    // MARK: - Image

    private static func writeImage(item: ClipItem, payloadData: Data?, mode: PasteMode, to pasteboard: NSPasteboard) -> PasteboardWriteResult {
        let plainRequested = (mode == .plainText)
        let imageNotice = L("图片无纯文本形式，已复制原图", "Images have no plain text. Original copied.")
        let notices = plainRequested ? [imageNotice] : []
        guard let payloadData, !payloadData.isEmpty else {
            let message = plainRequested ? [imageNotice, L("图片数据不可用，无法复制", "Image unavailable")] : [L("图片数据不可用，无法复制", "Image unavailable")]
            return PasteboardWriteResult(didWrite: false, changeCount: pasteboard.changeCount, mode: mode, kind: item.kind,
                                         imageWithoutPlainTextForm: plainRequested, usedPlainTextFallbackForRichText: false,
                                         skippedFiles: [], notices: message, ownMarkerWritten: false)
        }
        let uti = item.attachmentType ?? "public.png"
        let pbItem = NSPasteboardItem()
        pbItem.setData(payloadData, forType: NSPasteboard.PasteboardType(uti))
        pbItem.setData(markerData, forType: ownMarkerType)
        pasteboard.clearContents()
        guard pasteboard.writeObjects([pbItem]) else {
            return writeFailure(item, mode, pasteboard)
        }
        return PasteboardWriteResult(didWrite: true, changeCount: pasteboard.changeCount, mode: mode, kind: item.kind,
                                     imageWithoutPlainTextForm: plainRequested, usedPlainTextFallbackForRichText: false,
                                     skippedFiles: [], notices: notices, ownMarkerWritten: true)
    }

    // MARK: - Files

    private static func writeFiles(item: ClipItem, mode: PasteMode, to pasteboard: NSPasteboard) -> PasteboardWriteResult {
        let fm = FileManager.default
        let existing = item.files.filter { fm.fileExists(atPath: $0.path) }
        let skipped = item.files.filter { !fm.fileExists(atPath: $0.path) }.map(\.name)
        var notices: [String] = []
        if !skipped.isEmpty {
            notices.append(L("已跳过不可用的文件：\(skipped.joined(separator: "、"))", "Skipped missing files: \(skipped.joined(separator: ", "))"))
        }
        guard !existing.isEmpty else {
            if item.files.isEmpty {
                notices.append(L("文件列表为空，无法复制", "No files to copy"))
            } else {
                notices.append(L("文件已不可用，无法复制", "Files unavailable"))
            }
            return PasteboardWriteResult(didWrite: false, changeCount: pasteboard.changeCount, mode: mode, kind: item.kind,
                                         imageWithoutPlainTextForm: false, usedPlainTextFallbackForRichText: false,
                                         skippedFiles: skipped, notices: notices, ownMarkerWritten: false)
        }

        if mode == .plainText {
            let text = existing.map(\.path).joined(separator: "\n")
            let pbItem = NSPasteboardItem()
            pbItem.setString(text, forType: .string)
            pbItem.setData(markerData, forType: ownMarkerType)
            pasteboard.clearContents()
            guard pasteboard.writeObjects([pbItem]) else {
                return writeFailure(item, mode, pasteboard)
            }
            return PasteboardWriteResult(didWrite: true, changeCount: pasteboard.changeCount, mode: mode, kind: item.kind,
                                         imageWithoutPlainTextForm: false, usedPlainTextFallbackForRichText: false,
                                         skippedFiles: skipped, notices: notices, ownMarkerWritten: true)
        }

        // Original mode: one pasteboard item per existing file carrying public.file-url (and the path as text fallback).
        var pbItems: [NSPasteboardItem] = []
        for (index, file) in existing.enumerated() {
            let url = URL(fileURLWithPath: file.path)
            let pbItem = NSPasteboardItem()
            pbItem.setData(Data(url.absoluteString.utf8), forType: NSPasteboard.PasteboardType.fileURL)
            pbItem.setString(file.path, forType: .string)
            if index == 0 {
                pbItem.setData(markerData, forType: ownMarkerType)
            }
            pbItems.append(pbItem)
        }
        pasteboard.clearContents()
        guard pasteboard.writeObjects(pbItems) else {
            return writeFailure(item, mode, pasteboard)
        }
        return PasteboardWriteResult(didWrite: true, changeCount: pasteboard.changeCount, mode: mode, kind: item.kind,
                                     imageWithoutPlainTextForm: false, usedPlainTextFallbackForRichText: false,
                                     skippedFiles: skipped, notices: notices, ownMarkerWritten: true)
    }
}
