#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
case "$1" in old) base=.build/baseline;; new) base=.build/ui-harness;; *) exit 64;; esac
dest=.build/bench-$1
mkdir -p "$dest"
cp -R "$base/Sources" "$base/Package.swift" "$dest/"
python3 - "$dest/Sources/Clipora" <<'PY'
from pathlib import Path
import sys
d=Path(sys.argv[1])
p=d/'main.swift'
s=p.read_text()
i=s.index('if mode == "focus" {')
s=s[:i]+Path('scripts/vm/benchmark.swift').read_text()+s[i:]
s=s.replace('func makeSyntheticPNG(width: Int, height: Int)', 'func makeSyntheticPNG(width: Int, height: Int, hue: CGFloat = 0.68)').replace('let png = makeSyntheticPNG(width: 3456, height: 2168)','let png = makeSyntheticPNG(width: 3456, height: 2168, hue: CGFloat(i % 37)/37)').replace('calibratedRed: 0.68, green: 0.36','calibratedRed: hue, green: 0.36')
p.write_text(s)
p=d/'Shelf/CardView.swift'
s=p.read_text().replace('final class CardView: NSView {','final class CardView: NSView {\n    static var configurations = 0, repetitions = 0').replace('        self.item = item','        Self.configurations += 1\n        if self.item?.id == item.id { Self.repetitions += 1 }\n        self.item = item',1)
if 'bodyImageView' in s:  # one subview per element (old)
    probe = """    var previewBytes: Data? { bodyImageView.image?.tiffRepresentation }
    static func freshPreview(_ item: ClipItem, _ store: SQLiteStore) -> Data? {
        MediaCache.shared.image(for: item, store: store, maxPixel: 480)?.tiffRepresentation
    }
"""
else:  # one texture per card, thumbnail in imageLayer
    probe = """    private static func bytes(_ surface: IOSurface) -> Data {
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        return Data(bytes: surface.baseAddress, count: surface.bytesPerRow * surface.height)
    }
    var previewBytes: Data? { (imageLayer.contents as? IOSurface).map(Self.bytes) }
    static func freshPreview(_ item: ClipItem, _ store: SQLiteStore) -> Data? {
        var result: Data?
        let job = MediaCache.shared.cardImage(item, store: store) { result = $0.map(bytes) }
        let deadline = Date().addingTimeInterval(4)
        while result == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        _ = job
        return result
    }
"""
s=s.replace('    static var configurations', probe+'    static var configurations',1)
p.write_text(s)
PY
swift build --package-path "$dest" -c release --product UIRunner
cp "$dest/.build/release/UIRunner" ".build/Runner-$1"
