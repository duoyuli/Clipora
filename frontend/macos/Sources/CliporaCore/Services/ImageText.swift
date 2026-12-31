//
//  ImageText.swift
//  CliporaCore
//
//  Reads the text in copied images with the system's Vision framework, so that search finds it.
//  Everything happens on this Mac. Vision keeps over 100 MB for good once it has been used, so
//  the reading is done in batches by a short-lived copy of the app that exits afterwards.
//

import Foundation
import CoreGraphics
import ImageIO
import Vision

public enum ImageText {
    static let argument = "--read-image-text"
    /// More than this is no longer something to search for.
    static let maxCharacters = 20_000

    /// The text in an image, line by line; empty when there is none or the file can't be read.
    public static func read(_ url: URL) -> String {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return "" }
            return String(tiles(of: image).flatMap(lines).joined(separator: "\n").prefix(maxCharacters))
        }
    }

    /// Vision scales a large image down before reading it: in a 5K screenshot it finds no text at all.
    /// Large images are read in pieces. They overlap, so that a word cut by one is whole in the next.
    private static func tiles(of image: CGImage) -> [CGImage] {
        let side = 2000, overlap = 300
        func starts(_ length: Int) -> [Int] {
            length <= side + overlap ? [0] : Array(stride(from: 0, to: length - overlap, by: side - overlap))
        }
        let columns = starts(image.width), rows = starts(image.height)
        guard columns.count * rows.count > 1 else { return [image] }
        return rows.flatMap { y in columns.map { x in (x, y) } }.prefix(40).compactMap { x, y in
            image.cropping(to: CGRect(x: x, y: y, width: columns.count > 1 ? side : image.width,
                                      height: rows.count > 1 ? side : image.height))
        }
    }

    /// Reading Chinese first is the only way to get Chinese, but then some English comes out wrong, such
    /// as "buaget" for "budget". English is read a second time on its own, and both results are kept.
    private static func lines(in image: CGImage) -> [String] {
        let mixed = lines(in: image, languages: ["zh-Hans", "zh-Hant", "en-US"])
        guard mixed.contains(where: { $0.contains { $0.isASCII && ($0.isLetter || $0.isNumber) } }) else { return mixed }
        let known = Set(mixed)
        return mixed + lines(in: image, languages: ["en-US"]).filter { !known.contains($0) }
    }

    private static func lines(in image: CGImage, languages: [String]) -> [String] {
        let request = VNRecognizeTextRequest()
        // The fast level can't read Chinese.
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }

    // MARK: Helper process

    /// Called first thing in `main.swift`. When this process was started to read images, prints one
    /// JSON string per file and returns true; the app must not start then.
    public static func runAsHelper(arguments: [String] = CommandLine.arguments) -> Bool {
        guard arguments.dropFirst().first == argument else { return false }
        for path in arguments.dropFirst(2) {
            guard let json = try? JSONEncoder().encode(read(URL(fileURLWithPath: path))) else { return true }
            FileHandle.standardOutput.write(json + Data("\n".utf8))
        }
        return true
    }

    static func parse(_ output: Data) -> [String] {
        output.split(separator: UInt8(ascii: "\n")).compactMap { try? JSONDecoder().decode(String.self, from: $0) }
    }
}

/// Reads new images in batches, every ten minutes: something copied that recently is found without
/// searching. The first batch comes soon after launch, and while more images are waiting than fit in
/// one, such as those from before this feature, the next follows shortly. Without images nothing starts.
public final class ImageTextIndexer: @unchecked Sendable {
    /// Returns the text of each image in order. Fewer results mean it stopped at the next image;
    /// nil means that nothing could be read at all.
    typealias Reader = ([URL]) -> [String]?

    static let interval: TimeInterval = 600
    static let firstDelay: TimeInterval = 30
    /// Leaves the Mac alone for a while between the batches of a backlog.
    static let backlogDelay: TimeInterval = 15
    /// Several seconds of work; what is left waits for the next round.
    static let batchSize = 50

    private let store: SQLiteStore
    private let onUpdate: () -> Void
    private var reader: Reader!
    private let queue = DispatchQueue(label: "clipora.image-text", qos: .utility)

    private let lock = NSLock()
    private var process: Process?
    private var stopped = false

    /// `helper` is the app's own executable. `onUpdate` is called on the main queue after new text was saved.
    public init(store: SQLiteStore, helper: URL, onUpdate: @escaping () -> Void) {
        (self.store, self.onUpdate) = (store, onUpdate)
        reader = { [weak self] in self?.run(helper, $0) }
    }

    init(store: SQLiteStore, onUpdate: @escaping () -> Void = {}, reader: @escaping Reader) {
        (self.store, self.onUpdate, self.reader) = (store, onUpdate, reader)
    }

    public func start() {
        schedule(after: Self.firstDelay)
    }

    /// A few seconds more or less, so it doesn't keep step with other timers.
    private func schedule(after delay: TimeInterval) {
        queue.asyncAfter(deadline: .now() + delay + .random(in: 0...15)) { [weak self] in
            guard let self, !self.isStopped else { return }
            self.schedule(after: self.readBatch() ? Self.backlogDelay : Self.interval)
        }
    }

    /// Ends reading for good; the store may be closed right after.
    public func stop() {
        lock.withLock {
            stopped = true
            process?.terminate()
        }
    }

    private var isStopped: Bool { lock.withLock { stopped } }

    /// Whether more images are waiting.
    @discardableResult
    func readBatch() -> Bool {
        guard let images = try? store.imagesWithoutText(limit: Self.batchSize), !images.isEmpty,
              let texts = reader(images.map(\.url)), !isStopped else { return false }
        for (image, text) in zip(images, texts) { try? store.setImageText(text, forItem: image.id) }
        // An image the reader could not get past is not tried again and again.
        if texts.count < images.count { try? store.setImageText("", forItem: images[texts.count].id) }
        DispatchQueue.main.async(execute: onUpdate)
        return (try? store.imagesWithoutText(limit: 1).isEmpty) == false
    }

    private func run(_ helper: URL, _ images: [URL]) -> [String]? {
        let process = Process(), output = Pipe()
        process.executableURL = helper
        process.arguments = [ImageText.argument] + images.map(\.path)
        process.qualityOfService = .utility
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let started = lock.withLock {
            guard !stopped, (try? process.run()) != nil else { return false }
            self.process = process
            return true
        }
        guard started else { return nil }
        // Normally well under a second per image; the first time, macOS may prepare Vision for a while.
        let timeout = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 300, execute: timeout)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        lock.withLock { self.process = nil }
        return ImageText.parse(data)
    }
}
