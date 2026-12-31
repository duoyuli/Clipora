<div align="center">

<img src=".github/assets/icon.png" width="112" alt="Clipora app icon">

# Clipora

**Press ⇧⌘V to paste something you copied a few steps ago.**

[Download for macOS](https://github.com/duoyuli/Clipora/releases/latest) · [Release notes](CHANGELOG.md) · [简体中文](README.zh-CN.md)

</div>

Clipora is a clipboard history app for the Mac menu bar. Say you copied a meeting link, then an agenda and a screenshot. While writing the invitation, press **⇧⌘V**, type part of the URL, select the link and press Return to paste it into your email.

## Install and paste your first item

1. You’ll need an Apple silicon Mac running macOS 14 or later. Download and open the DMG, then drag Clipora into Applications. This build is self-signed and hasn’t been notarized by Apple.
2. Open Clipora and copy a few lines of text separately. Press **⇧⌘V** or click the menu bar icon to see your history. Click once or use **← / →** to select a card without changing the clipboard. Press Space to preview it.
3. Double-click a card or press Return to paste into the previous app. Direct Paste needs permission from macOS. Follow the prompt in Clipora to open System Settings. If you skip this step or turn off Direct Paste, press Return to copy, then **⌘V** in the original app.

If another app uses the shortcut, change it in **Settings → General** from the menu bar. You can also switch between English and Simplified Chinese or choose light or dark mode there.

## Writing emails with Clipora

- **Leave web formatting behind.** Right-click a card with text from a webpage and choose **Paste as Plain Text** to drop the original fonts and colors. To do this every time, turn on **Settings → General → Always paste as plain text**.
- **Reuse a link or a reply.** Right-click the card, choose **Pin to**, then select or create a pinboard. Open that pinboard next time you need the item. Pinned cards survive automatic cleanup.

## History and privacy

Clipora keeps text, links, rich text, images and file references on your Mac. There’s no account or cloud sync. Keep the original files because Clipora saves only references to them. History defaults to 30 days and a 2 GB storage limit. Pinned cards count toward that limit.

Clipora excludes Keychain Access by default and adds 1Password to the default exclusions if it detects the app. Password detection can miss sensitive content. Use **Settings → Privacy** to exclude apps you don’t want Clipora to record from.

## Updates and migration

**Automatic updates** are on by default. Clipora checks GitHub, downloads new versions in the background and restarts itself to install them when your Mac is idle. To choose when to download and install, turn off **Settings → General → Update automatically**. If you installed an early build of 2026.12.31, reinstall once using the [current DMG](https://github.com/duoyuli/Clipora/releases/download/v2026.12.31/Clipora-macOS-2026.12.31.dmg) to get automatic updates.

**Moving from Paste Native?** Quit Paste Native before opening Clipora. New libraries live in `~/Library/Application Support/Clipora/`. If that folder doesn’t exist and `~/Library/Application Support/PasteNative/paste.sqlite` does, Clipora uses the old folder in place. Keep the entire old folder and recheck Direct Paste permissions and login items after upgrading.

## Build from source

Install Swift 6 or later and `just` on an Apple silicon Mac. Run `just test` and `just build` from the repository root. Local builds of the [macOS app](frontend/macos) don’t update automatically.
