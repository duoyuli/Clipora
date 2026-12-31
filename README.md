<div align="center">

<img src=".github/assets/icon.png" width="112" alt="Clipora app icon">

# Clipora

**Clipboard history for Mac. Find anything you’ve copied, and keep it all on your Mac.**

[Download for macOS](https://github.com/duoyuli/Clipora/releases/latest) · [Release notes](CHANGELOG.md) · [简体中文](README.zh-CN.md)

Requires Apple silicon and macOS 14 or later

</div>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/assets/shelf-en-dark.webp">
  <img src=".github/assets/shelf-en-light.webp" alt="The Clipora shelf at the bottom of the screen, with text, image and link cards from newest to oldest">
</picture>

Clipora remembers the text, links, images and files you copy. Press **⌘P** in any app to open the shelf, pick an item with **←** **→** and press **Return** to paste it. You can change the shortcut in **Settings → General**.

For files copied from Finder, Clipora remembers only where they are and doesn’t keep a copy. Once the original is moved or deleted, you can’t paste it from Clipora anymore.

## Install

1. [Download the DMG](https://github.com/duoyuli/Clipora/releases/latest), open it and drag Clipora into Applications.
2. Open Clipora. This build is self-signed and hasn’t been notarized by Apple, so macOS may block it the first time. If you downloaded it from this repository, go to **System Settings → Privacy & Security** and click **Open Anyway**.
3. To paste directly with Return, follow the permission prompt in **Settings → General**. Clipora uses this permission to press **⌘V** for you. Without it, Return copies the item and you press **⌘V** yourself.

## Features

### Search, including text inside images

Open the shelf and start typing. Search matches the content, the source app and file names, and you can show only one type. It also finds Chinese and English text in your screenshots.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/assets/search-en-dark.webp">
  <img src=".github/assets/search-en-light.webp" alt="Searching for “budget” finds an image that says “Q4 budget” and a rich text item">
</picture>

Images are read on this Mac only. New ones are processed in a batch about every 10 minutes, so an image you just copied takes a while to show up. Image files copied from Finder aren’t read.

### Take a closer look before you paste

Select a card and press **Space** for Quick Look. Zoom in on part of an image by pinching on a trackpad, turning the mouse wheel, or pressing **⌘+** and **⌘−**.

### Keep what you reuse on pinboards

Right-click a card and choose **Pin to**. Create a pinboard for each project or purpose, and drag cards to reorder them. Automatic cleanup never removes pinned items.

### Delete several items at once

**⌘**-click cards, or **⇧**-click to select a range, then press **⌫**. Press **⌘Z** right away to undo.

### Drop the formatting

Right-click and choose **Paste as Plain Text**, or make it the default in **Settings → General**.

## What it’s good for

- **Filling in forms:** copy the name, phone number and address in one go, then paste each into its field.
- **Recovering what you copied over:** copied something else? The previous item is still in your history.
- **Coding:** copy function names, config values and errors in a row, then paste each where it belongs. Pin the commands you use often.
- **Design:** keep color codes, links, icons and copy on one pinboard per project.
- **Writing:** copy quotes, figures and links as you go, and use them when you write.
- **Messages:** pin addresses, billing details, standard replies and good prompts, ready to paste.

## Privacy

**Your clipboard is never uploaded.** History is stored on this Mac in `~/Library/Application Support/Clipora/`. Clipora has no accounts, cloud sync or usage tracking.

**It only goes online for updates.** Clipora asks GitHub for a new version every hour and downloads updates from there. These requests never include clipboard content. Turning off **Auto-update** stops automatic downloads, but not the check itself. Previewing a link doesn’t open the page.

**Updates are verified before they’re installed.** Clipora checks each download against the SHA-256 published with the release and makes sure it’s signed with the same certificate as the version you’re running. If either check fails, the update isn’t installed.

**Passwords are skipped by default.** Clipora ignores copies from common password managers, including 1Password, Bitwarden, Apple Passwords and Keychain Access, and anything another app marks as confidential. Detection can miss some passwords, so exclude any other apps you don’t want recorded in **Settings → Privacy**.

**You can delete history at any time.** By default, Clipora keeps 90 days of history and uses up to 5 GB, removing the oldest items first. You can change both limits or clear everything in **Settings → History**. Clearing keeps pinned items, so unpin anything you want removed too.

> [!NOTE]
> Clipora doesn’t encrypt your history separately, so people or programs with access to your Mac account may be able to read it. We recommend turning on FileVault. If you back up your whole Mac with Time Machine or a similar tool, the backup may include your history.

## Build from source

You need a Swift 6 toolchain and [just](https://github.com/casey/just).

```sh
just test    # Run the tests
just build   # Create frontend/macos/dist/Clipora.app
```

Local builds don’t update themselves.

## License

[MIT](LICENSE)
