import AppKit
import CliporaCore
import IOSurface
import UniformTypeIdentifiers

/// Caches decoded images / rich-text attributed strings so card reuse stays smooth.
final class MediaCache {
    static let shared = MediaCache()
    private let images = NSCache<NSString, NSImage>()
    private let richTexts = NSCache<NSString, NSAttributedString>()
    private let fileIcons = NSCache<NSString, NSImage>()
    private let cardIcons = NSCache<NSString, CGImage>()
    private let thumbnails = NSCache<NSString, IOSurface>()

    private init() {
        images.countLimit = 60
        images.totalCostLimit = 48 * 1024 * 1024
        richTexts.countLimit = 80
        fileIcons.countLimit = 120
        cardIcons.countLimit = 120
        thumbnails.totalCostLimit = 64 * 1024 * 1024
    }

    private let workers: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .userInitiated
        return q
    }()

    /// `cancel()` leaves an operation that has finished as it was, while its result may still wait
    /// for the main thread. Dropping it here keeps a reused card from showing the previous item.
    private final class LoadJob: BlockOperation, @unchecked Sendable {
        /// Main thread only.
        private(set) var isDropped = false
        override func cancel() {
            isDropped = true
            super.cancel()
        }
    }

    // Cancellation is checked both before disk I/O and at delivery, including A → B → A reuse.
    private func load<T>(on queue: OperationQueue, _ work: @escaping () -> T, deliver: @escaping (T) -> Void) -> Operation {
        let job = LoadJob()
        job.addExecutionBlock { [weak job] in
            guard let job, !job.isCancelled else { return }
            autoreleasepool {
                let result = work()
                guard !job.isCancelled else { return }
                DispatchQueue.main.async {
                    if !job.isDropped { deliver(result) }
                }
            }
        }
        queue.addOperation(job)
        return job
    }

    private static func sourceAppIconPath(for item: ClipItem) -> String {
        if let bundleID = item.sourceBundleID, !bundleID.isEmpty {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                return url.path
            }
            if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID }), let url = app.bundleURL {
                return url.path
            }
        }
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == item.sourceName }), let url = app.bundleURL {
            return url.path
        }
        let name = item.sourceName.isEmpty ? "Unknown" : item.sourceName
        return "/Applications/\(name).app"
    }

    // Card faces have their own queue so slow image decodes never delay them.
    private let faceWorkers: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .userInteractive
        return q
    }()

    func renderFace(_ face: CardFace, deliver: @escaping (IOSurface?) -> Void) -> Operation {
        load(on: faceWorkers, { face.render(cachedOnly: false).texture }, deliver: deliver)
    }

    /// Synchronous and thread-safe. With `cachedOnly` a miss returns nil instead of reading the disk.
    func sourceIcon(for item: ClipItem, cachedOnly: Bool) -> CGImage? {
        cardIcon(key: "source|\(item.sourceBundleID ?? item.sourceName)", pixels: 64, cachedOnly: cachedOnly) {
            (Self.sourceAppIconPath(for: item), false)
        }
    }

    func cardFileIcon(_ file: CapturedFile, cachedOnly: Bool) -> CGImage? {
        cardIcon(key: "file|\(file.path)|\(file.isDirectory)", pixels: 160, cachedOnly: cachedOnly) {
            (file.path, file.isDirectory)
        }
    }

    /// Icons are flattened to CGImage because, unlike NSImage, it can be drawn from several threads.
    private func cardIcon(key: String, pixels: Int, cachedOnly: Bool, source: () -> (String, Bool)) -> CGImage? {
        let key = key as NSString
        if let icon = cardIcons.object(forKey: key) { return icon }
        guard !cachedOnly else { return nil }
        let (path, isDirectory) = source()
        guard let context = CGContext(
            data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.displayP3)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        // Copied: the shared instance may be in use by Quick Look on the main thread.
        (fileIcon(path: path, isDirectory: isDirectory).copy() as? NSImage)?
            .draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        guard let icon = context.makeImage() else { return nil }
        cardIcons.setObject(icon, forKey: key)
        return icon
    }

    func cardRichText(_ item: ClipItem, store: SQLiteStore, cachedOnly: Bool) -> NSAttributedString? {
        guard let url = store.attachmentURL(for: item) else { return nil }
        let key = "card|\(url.path)|\(item.contentHash)" as NSString
        if let text = richTexts.object(forKey: key) { return text }
        guard !cachedOnly, let data = try? Data(contentsOf: url),
              let text = NSAttributedString(rtf: data, documentAttributes: nil) else { return nil }
        let preview = text.attributedSubstring(from: NSRange(location: 0, length: min(800, text.length)))
        richTexts.setObject(preview, forKey: key)
        return preview
    }

    func cardImage(_ item: ClipItem, store: SQLiteStore, deliver: @escaping (IOSurface?) -> Void) -> Operation? {
        guard let url = store.attachmentURL(for: item) else { deliver(nil); return nil }
        let key = "\(url.path)|\(item.contentHash)" as NSString
        if let image = thumbnails.object(forKey: key) { deliver(image); return nil }
        return load(on: workers, { () -> IOSurface? in
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                  let image = Self.thumbnail(data, maxPixel: 480),
                  let texture = CardTexture.make(width: image.width, height: image.height, draw: {
                      $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                  }) else { return nil }
            self.thumbnails.setObject(texture, forKey: key, cost: texture.allocationSize)
            return texture
        }, deliver: deliver)
    }

    /// Decode the real image payload (downscaled thumbnail when `maxPixel` is set).
    func image(for item: ClipItem, store: SQLiteStore, maxPixel: Int? = nil) -> NSImage? {
        let key = "\(item.id)|\(item.attachmentFile ?? "")|\(maxPixel ?? 0)" as NSString
        if let cached = images.object(forKey: key) { return cached }
        guard let data = store.attachmentData(for: item), !data.isEmpty else { return nil }
        let image: NSImage?
        if let maxPixel, let thumbnail = MediaCache.downsample(data, maxPixel: maxPixel) {
            image = thumbnail
        } else if let full = NSImage(data: data), full.size.width > 0, full.size.height > 0 {
            image = full
        } else {
            image = MediaCache.downsample(data, maxPixel: max(maxPixel ?? 0, 1600))
        }
        if let image { images.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * 4)) }
        return image
    }

    private static func downsample(_ data: Data, maxPixel: Int) -> NSImage? {
        thumbnail(data, maxPixel: maxPixel).map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
    }

    private static func thumbnail(_ data: Data, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    func richText(for item: ClipItem, store: SQLiteStore, limit: Int? = nil) -> NSAttributedString? {
        let key = "\(item.id)|\(item.attachmentFile ?? "")|\(limit ?? 0)" as NSString
        if let cached = richTexts.object(forKey: key) { return cached }
        guard let data = store.attachmentData(for: item), !data.isEmpty else { return nil }
        guard let parsed = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) else {
            return nil
        }
        let display: NSAttributedString
        if let limit, parsed.length > limit {
            display = parsed.attributedSubstring(from: NSRange(location: 0, length: limit))
        } else {
            display = parsed
        }
        richTexts.setObject(display, forKey: key)
        return display
    }

    func fileIcon(path: String, isDirectory: Bool) -> NSImage {
        let key = "\(path)|\(isDirectory)" as NSString
        if let cached = fileIcons.object(forKey: key) { return cached }
        let fm = FileManager.default
        let icon: NSImage
        if fm.fileExists(atPath: path) {
            icon = NSWorkspace.shared.icon(forFile: path)
        } else if isDirectory {
            icon = NSWorkspace.shared.icon(for: .folder)
        } else {
            let ext = (path as NSString).pathExtension
            if !ext.isEmpty, let type = UTType(filenameExtension: ext) {
                icon = NSWorkspace.shared.icon(for: type)
            } else {
                icon = NSWorkspace.shared.icon(for: .data)
            }
        }
        icon.size = NSSize(width: 64, height: 64)
        fileIcons.setObject(icon, forKey: key)
        return icon
    }

    func clear() {
        images.removeAllObjects()
        richTexts.removeAllObjects()
        fileIcons.removeAllObjects()
        cardIcons.removeAllObjects()
        thumbnails.removeAllObjects()
    }
}
