default:
    @just --list

# Run the core and macOS service tests
test:
    cd frontend/macos && swift test --no-parallel

# Assemble and sign Clipora.app
build:
    bash frontend/macos/scripts/build.sh

# Build a disk image and checksum in frontend/macos/dist/
package:
    bash frontend/macos/scripts/package.sh

# Test, package and publish the version in Info.plist from main
release-mac:
    bash .github/scripts/release-mac.sh

# Compile the UI harness and stage the guest-only acceptance suite
stage-vm:
    cd frontend/macos && bash scripts/vm/stage.sh
