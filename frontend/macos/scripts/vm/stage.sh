#!/bin/bash
# Compile and package only. Run the resulting programs in a temporary macvm guest.
set -euo pipefail
cd "$(dirname "$0")/../.."
to=.build/vm-stage
dev=/Library/Developer/CommandLineTools/Library/Developer
mkdir -p "$to/bin" .build/wb
bash scripts/build.sh
bash scripts/vm/build-ui.sh
swift build --build-tests
swiftc -O scripts/vm/guest-helper.swift -o "$to/bin/guest-helper"
swiftc -O scripts/e2e-helper.swift -o "$to/bin/pbhelper"
cp scripts/html-e2e-writeback.swift .build/wb/main.swift
swiftc -O Sources/CliporaCore/{,Clipboard/,Storage/}*.swift .build/wb/main.swift -o "$to/bin/wbhelper"
swiftc -parse-as-library -F "$dev/Frameworks" -Xlinker -rpath -Xlinker @executable_path scripts/vm/units.swift -o "$to/bin/CliporaCoreTests"
cp "$to/bin/CliporaCoreTests" "$to/bin/ServicesTests"
mkdir -p "$to/dist"
cp -Rp dist/Clipora.app "$to/dist/"
cp -Rp scripts "Install Clipora.command" "$to/"
cp .build/ui-harness/.build/debug/UIRunner "$dev/usr/lib/lib_TestingInterop.dylib" "$to/bin/"
cp -Rp .build/debug/*.xctest "$dev/Frameworks/"*Testing*.framework "$to/bin/"
