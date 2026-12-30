<div align="center">

<img src=".github/assets/icon.png" width="112" alt="Clipora app icon">

# Clipora

**Paste what you copied three steps ago.**

Copy a link, a paragraph and a screenshot. Press **⇧⌘V** to see them together,<br>
then pick the one you need without leaving the app you're working in.

![macOS 14 or later, Apple silicon](https://img.shields.io/badge/macOS%2014%2B-Apple%20silicon-555)
![Swift](https://img.shields.io/badge/Swift-6-F05138)

[English](README.md) · [中文](README.zh-CN.md)

**[Download for macOS](https://github.com/duoyuli/Clipora/releases/latest)** · [Get started](#get-started) · [Keyboard shortcuts](#keyboard-shortcuts) · [FAQ](#faq) · [Build and release](#build-and-release)

</div>

Clipora is a native macOS menu bar app. It keeps text, links, rich text, images and file references on your Mac. No account or cloud sync. It goes online only to check GitHub for updates. In **Settings → General**, choose English or Simplified Chinese and a light or dark appearance. Both follow macOS by default.

## Get started

1. On an Apple silicon Mac running macOS 14 or later, open the DMG and drag Clipora into Applications. The app is not notarized by Apple.
2. Open Clipora and copy a few things. Press **⇧⌘V** or click the menu bar icon. Start typing to filter the cards.
3. A single click selects a card without changing the clipboard. Double-click it or press **Return** to paste. Direct Paste needs permission to send a keystroke to the previous app. Without permission, press **⌘V** there yourself.

Writing a bug report? Copy the issue link, the error message and a screenshot as you go. In the report, search for a word from the error and choose **Paste as Plain Text** from the card’s context menu to paste it without formatting. Right-click the link and pin it to a board if you'll need it again.

## Keyboard shortcuts

| Default | Action |
| --- | --- |
| ⇧⌘V | Open or close the shelf |
| ← / → | Select a card |
| Space | Preview the selection |
| Return | Paste the selection |
| ⌘C | Copy the selection |
| ⌘, | Open preferences |

Change ⇧⌘V in **Settings → General**. Combinations with several modifiers work.

## FAQ

**What if another app uses ⇧⌘V?** Open preferences from the menu bar and choose a different shortcut, such as ⌥⇧P.

**How long does history stay?** Defaults are 30 days and 2 GB. Pinned cards count toward the limit and survive automatic cleanup. Keychain Access is excluded by default. Clipora also excludes 1Password if installed. Password detection can miss secrets.

**How does it update?** Clipora checks GitHub shortly after launch and then every hour. It downloads a new version in the background, verifies its checksum and signer, and restarts to install it once you have left the Mac alone for a minute. Turn off **Settings → General → Update automatically** to download and restart yourself. The version before stays in `updates/previous` in the data folder. Versions without this setting need one manual install from the DMG.

**Where is my history?** New libraries live in `~/Library/Application Support/Clipora/`. When upgrading, quit Paste Native first. If the Clipora directory is absent and `PasteNative/paste.sqlite` exists under Application Support, Clipora continues using that library in place. Keep the old directory. Recheck Direct Paste permissions and login items after upgrading.

## Build and release

Install Swift 6 or later and `just` on an Apple silicon Mac. The Swift package has no external dependencies.

```sh
just test
just build
just package
```

[frontend/macos](frontend/macos) contains the AppKit app in `Sources/Clipora`, clipboard logic, storage and system services in `Sources/CliporaCore`, and tests in `Tests`. The build writes `Clipora.app`, the DMG with its SHA-256 checksum, and the update archive with its manifest to `frontend/macos/dist/`. Local builds never update themselves.

Builds are signed with the self-signed certificate in `~/.config/janus/signing/` (shared with Janus; set `CLIPORA_SIGNING_DIR` to use another directory), so the Direct Paste permission survives updates. Without a certificate the app is signed ad hoc and each update needs permission again. Installed apps accept updates only from the same certificate, so `just release-mac` refuses to publish without it. The GitHub workflow has no certificate yet: publish releases locally.

To publish, update both version fields in [Info.plist](frontend/macos/Resources/Info.plist), commit and push to GitHub's `main` branch. With GitHub CLI authenticated and a clean checkout matching that branch, run `just release-mac`. It tests, rebuilds and publishes a new `vX.Y.Z` release with all four files; installed apps pick it up within about an hour. Existing tags are rejected.

CI tests and packages pull requests and pushes to `main` or `ci/**`. **Actions → Release Clipora** stops before publishing until it has the certificate.
