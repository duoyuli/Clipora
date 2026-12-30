//
//  scripts/html-e2e-writeback.swift — isolated read/write-back driver for scripts/html-e2e.sh.
//
//  Compiled at runtime against a COPY of the real Sources/CliporaCore (top-level files only) into
//  the e2e temp directory. It opens the isolated data dir's SQLite store, picks a persisted
//  richText item (captured earlier by the real packaged app process), reads its attachment via
//  the same store API the app uses, and calls PasteboardWriter on a uniquely named NSPasteboard
//  (--test-pasteboard) to verify original (public.rtf + plain) and plain-only write-back.
//
//  Usage: writeback <dataDir> <pasteboardName> <original|plain> [titleOrPlainSubstring]
//

import Foundation
import AppKit
import Darwin
private var vmModel = [CChar](repeating: 0, count: 128)
private var vmModelSize = vmModel.count
guard sysctlbyname("hw.model", &vmModel, &vmModelSize, nil, 0) == 0,
      String(cString: vmModel).hasPrefix("VirtualMac"), NSUserName() == "admin",
      FileManager.default.fileExists(atPath: "/private/tmp/clipora-macvm-session")
else { fputs("Requires temporary macvm guest\n", stderr); exit(78) }


func die(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

let args = CommandLine.arguments
guard args.count >= 4 else { die("usage: writeback <dataDir> <pasteboardName> <original|plain> [match]") }
let dataDir = args[1]
let pasteboardName = args[2]
let modeArg = args[3]
let match = args.count >= 5 ? args[4] : ""
let mode: PasteMode
switch modeArg {
case "original": mode = .original
case "plain": mode = .plainText
default: die("mode must be original or plain")
}

let paths = AppPaths(dataDir: URL(fileURLWithPath: dataDir, isDirectory: true))
let store: SQLiteStore
do {
    store = try SQLiteStore(paths: paths)
} catch {
    die("cannot open isolated store at \(dataDir): \(error)")
}

guard let items = try? store.allItems() else { die("cannot read items") }
guard let item = items.first(where: { item in
    item.kind == .richText && (match.isEmpty || item.title.contains(match) || item.plainText.contains(match))
}) else {
    die("no persisted richText item matching '\(match)' in isolated store")
}
let payload = store.attachmentData(for: item)
let board = NSPasteboard(name: NSPasteboard.Name(pasteboardName))
let result = PasteboardWriter.write(item: item, payloadData: payload, mode: mode, to: board)
store.close()

print("id=\(item.id)|title=\(item.title)|didWrite=\(result.didWrite ? 1 : 0)|mode=\(mode.rawValue)|attachmentType=\(item.attachmentType ?? "")|attachmentBytes=\(payload?.count ?? 0)|plainChars=\(item.plainText.count)")
exit(result.didWrite ? 0 : 1)
