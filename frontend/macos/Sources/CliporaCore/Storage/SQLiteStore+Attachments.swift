import Foundation
import SQLite3

/// Attachment file naming helper (UTI -> extension).
public enum AttachmentFiles {
    public static func fileExtension(forUTI uti: String?) -> String {
        switch (uti ?? "").lowercased() {
        case "public.png": return "png"
        case "public.tiff": return "tiff"
        case "public.jpeg", "public.jpg": return "jpg"
        case "public.heic": return "heic"
        case "com.compuserve.gif": return "gif"
        case "com.microsoft.bmp": return "bmp"
        case "org.webmproject.webp": return "webp"
        case "public.rtf": return "rtf"
        case "public.html": return "html"
        default: return "bin"
        }
    }
}

extension SQLiteStore {
    // MARK: Attachments & maintenance

    public func attachmentURL(for item: ClipItem) -> URL? {
        guard let file = item.attachmentFile, !file.isEmpty else { return nil }
        return attachmentURLIfSafeName(file)
    }

    public func attachmentData(for item: ClipItem) -> Data? {
        guard let url = attachmentURL(for: item) else { return nil }
        return try? Data(contentsOf: url)
    }

    /// Remove regular files in `attachments/` that no item references (recursive; symlinks and
    /// special entries are never followed or removed). Runs automatically on open and on reclaim.
    @discardableResult
    public func purgeOrphanAttachments() throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        _ = try ensureOpenUnlocked()
        return try purgeOrphanAttachmentsUnlocked()
    }

    func purgeOrphanAttachmentsUnlocked() throws -> [String] {
        let handle = try ensureOpenUnlocked()
        let fm = FileManager.default
        try? fm.createDirectory(at: paths.attachmentsDirectory, withIntermediateDirectories: true)
        let referenced = try referencedAttachmentNamesUnlocked(handle: handle)
        let root = paths.attachmentsDirectory.path
        var removed: [String] = []
        func walk(_ dirPath: String, relative: String) {
            guard let names = try? fm.contentsOfDirectory(atPath: dirPath) else { return }
            for name in names.sorted() {
                let full = (dirPath as NSString).appendingPathComponent(name)
                let rel = relative.isEmpty ? name : relative + "/" + name
                var st = stat()
                guard lstat(full, &st) == 0 else { continue }
                let type = st.st_mode & S_IFMT
                if type == S_IFDIR {
                    walk(full, relative: rel)
                } else if type == S_IFREG {
                    if relative.isEmpty && referenced.contains(name) { continue }
                    if (try? fm.removeItem(atPath: full)) != nil { removed.append(rel) }
                }
            }
        }
        walk(root, relative: "")
        return removed
    }

    private func referencedAttachmentNamesUnlocked(handle: OpaquePointer) throws -> Set<String> {
        let stmt = try SQLiteStatement(db: handle, sql: "SELECT attachment_file FROM items WHERE attachment_file IS NOT NULL")
        var names = Set<String>()
        while try stmt.step(db: handle) {
            if let name = stmt.columnOptionalText(0), !name.isEmpty { names.insert(name) }
        }
        return names
    }

    public func integrityCheck() throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        let handle = try ensureOpenUnlocked()
        let stmt = try SQLiteStatement(db: handle, sql: "PRAGMA integrity_check;")
        guard try stmt.step(db: handle) else { return false }
        return stmt.columnText(0).lowercased() == "ok"
    }
}
