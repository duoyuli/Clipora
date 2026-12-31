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
    name: "CliporaUIHarness",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CliporaCore", path: "Sources/CliporaCore"),
        .executableTarget(name: "UIRunner", dependencies: ["CliporaCore"], path: "Sources/Clipora")
    ],
    swiftLanguageModes: [.v5]
)
SWIFT

echo "==> Building UI harness (incremental)"
swift build --package-path "$BUILD_DIR" -c debug --product UIRunner
