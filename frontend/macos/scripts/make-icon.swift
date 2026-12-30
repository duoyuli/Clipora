#!/usr/bin/env swift
// From frontend/macos, run:
// swift scripts/make-icon.swift .build/AppIcon.iconset
// iconutil -c icns .build/AppIcon.iconset -o Resources/AppIcon.icns

import Foundation
import ImageIO

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

guard CommandLine.arguments.count == 2 else {
    fail("usage: make-icon.swift <out.iconset>")
}
let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
let original = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../../.github/assets/icon.png").standardizedFileURL
guard let source = CGImageSourceCreateWithURL(original as CFURL, nil),
      let artwork = CGImageSourceCreateImageAtIndex(source, 0, nil),
      artwork.width == 1024, artwork.height == 1024 else {
    fail("Expected a 1024 × 1024 icon at \(original.path)")
}

func makeContext(_ pixel: Int) -> CGContext {
    guard let context = CGContext(data: nil, width: pixel, height: pixel, bitsPerComponent: 8,
        bytesPerRow: pixel * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fail("Cannot create icon context")
    }
    context.interpolationQuality = .high
    return context
}

/// macOS shrinks an icon onto a gray plate unless its outline is the standard 824 pt rounded tile.
/// Scale the artwork to just past that tile, so its own rounder corners fill it, and clip.
func fitToTile(_ artwork: CGImage) -> CGImage {
    let size = artwork.width
    let probe = makeContext(size)
    probe.draw(artwork, in: CGRect(x: 0, y: 0, width: size, height: size))
    let pixels = probe.data!.assumingMemoryBound(to: UInt8.self)
    var minX = size, maxX = -1, minY = size, maxY = -1
    for y in 0..<size {
        for x in 0..<size where pixels[(y * size + x) * 4 + 3] > 127 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
    }
    guard maxX >= minX, let body = artwork.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)) else {
        fail("The icon is empty")
    }
    let context = makeContext(size)
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    context.addPath(CGPath(roundedRect: tile, cornerWidth: 185.4, cornerHeight: 185.4, transform: nil))
    context.clip()
    context.draw(body, in: tile.insetBy(dx: -24, dy: -24))
    guard let result = context.makeImage() else { fail("Cannot render icon") }
    return result
}

let icon = fitToTile(artwork)

func drawIcon(pixel: Int) -> CGImage {
    if pixel == icon.width { return icon }
    let context = makeContext(pixel)
    context.draw(icon, in: CGRect(x: 0, y: 0, width: pixel, height: pixel))
    guard let result = context.makeImage() else { fail("Cannot render icon") }
    return result
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        throw NSError(domain: "make-icon", code: 1, userInfo: [NSLocalizedDescriptionKey: "cannot create PNG destination \(url.path)"])
    }
    CGImageDestinationAddImage(destination, image, nil)
    if !CGImageDestinationFinalize(destination) {
        throw NSError(domain: "make-icon", code: 2, userInfo: [NSLocalizedDescriptionKey: "cannot write PNG \(url.path)"])
    }
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

do {
    for (name, pixels) in specs {
        let image = drawIcon(pixel: pixels)
        try writePNG(image, to: outputDir.appendingPathComponent(name))
    }
} catch {
    fail("failed to render icons: \(error)")
}
print("Generated \(specs.count) icon PNGs in \(outputDir.path)")
