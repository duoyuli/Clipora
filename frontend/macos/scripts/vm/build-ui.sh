#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BUILD_DIR="$ROOT/.build/ui-harness"
# --- Prepare harness copy (product sources untouched) -------------------------------------
echo "==> Preparing harness copy in $BUILD_DIR"
rm -rf "$BUILD_DIR/Sources" "$BUILD_DIR/Package.swift"
mkdir -p "$BUILD_DIR"
cp -R "$ROOT/Sources" "$BUILD_DIR/"
cp "$ROOT/Tests/UIHarness/main.swift" "$BUILD_DIR/Sources/Clipora/main.swift"

cat >"$BUILD_DIR/Package.swift" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PNUIHarness",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CliporaCore", path: "Sources/CliporaCore"),
        .executableTarget(name: "UIRunner", dependencies: ["CliporaCore"], path: "Sources/Clipora")
    ],
    swiftLanguageModes: [.v5]
)
SWIFT

# Harness-only access relaxation inside the TEMP COPY (product files keep `private`).
python3 - "$BUILD_DIR/Sources/Clipora/AppController.swift" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
s = p.read_text()
old = "    private(set) var hotkeyResult: HotkeyRegistrationResult?"
new = "    var hotkeyResult: HotkeyRegistrationResult?"
assert old in s, "hotkeyResult declaration not found"
p.write_text(s.replace(old, new, 1).replace("private func handleHotkeyToggle", "func handleHotkeyToggle"))
PY

echo "==> Building UI harness (incremental)"
swift build --package-path "$BUILD_DIR" -c debug --product UIRunner
