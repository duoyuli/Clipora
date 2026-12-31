<div align="center">

<img src=".github/assets/icon.png" width="112" alt="Clipora app icon">

# Clipora

**Clipboard history for Mac. Find anything you’ve copied, and keep it all on your Mac.**

[Download for macOS](https://github.com/duoyuli/Clipora/releases/latest) · [Release notes](CHANGELOG.md) · [简体中文](README.zh-CN.md)

Requires Apple silicon and macOS 14 or later

</div>

Clipora remembers the text, links, images and files you copy. Press **⌘P** (customizable) in any app to open your history, pick an item with the arrow keys and press Return to paste it.

## What it’s good for

### Everyday

- **Fill in forms:** copy the name, phone number and address in one go, then press **⌘P** in each field.
- **Recover what you copied over:** copied something else? The previous item is still in your history.
- **Find something from days ago:** type a few words, an app or a file name, or show only one type.
- **Save good prompts:** pin the ones worth keeping, then press **⌘P** to use them in any app.

### Coding

- **Move code around:** copy function names, config values and errors in a row, then paste each where it belongs.
- **Save commands and snippets:** pin them to a pinboard, where automatic cleanup never removes them.

### Design

- **Collect project material:** keep color codes, links, icons and copy on one pinboard per project, and drag to reorder.
- **Find a screenshot:** filter by **Image** and press Space for a larger view, and zoom in on details before you paste.

### Writing and messages

- **Gather research:** copy quotes, figures and links as you go, and use them when you write. Press Space to see the source app.
- **Send the same things again:** keep addresses, billing details and standard replies pinned together.
- **Drop web formatting:** right-click and choose **Paste as Plain Text**, or make it the default in **Settings → General**.

To pin a card, right-click it and choose **Pin to**. Search also finds Chinese and English text inside images. It is read on this Mac, about 10 minutes after you copy the image. Files copied from Finder aren’t duplicated, so you can’t paste one after the original is moved or deleted.

## Privacy

**Your clipboard is never uploaded.** History is stored on this Mac in `~/Library/Application Support/Clipora/`. Clipora has no accounts, cloud sync or usage tracking.

**It only goes online for updates.** Clipora asks GitHub for a new version every hour and downloads updates from there. These requests never include clipboard content. Turning off **Auto-update** stops automatic downloads, but not the check itself. Previewing a link doesn’t open the page.

**Updates are verified before they’re installed.** Clipora checks each download against the SHA-256 published with the release and makes sure it’s signed with the same certificate as the version you’re running. If either check fails, the update isn’t installed.

**Passwords are skipped by default.** Clipora ignores copies from common password managers, including 1Password, Bitwarden, Apple Passwords and Keychain Access, and anything another app marks as confidential. Detection can miss some passwords, so exclude any other apps you don’t want recorded in **Settings → Privacy**.

**You can delete history at any time.** By default, Clipora keeps 90 days of history and uses up to 5 GB, removing the oldest items first. You can change both limits, delete single items, ⌘-click or ⇧-click to delete several at once, or clear everything in **Settings → History**. Clearing keeps pinned items, so unpin anything you want removed too.

> [!NOTE]
> Clipora doesn’t encrypt your history separately, so people or programs with access to your Mac account may be able to read it. We recommend turning on FileVault. If you back up your whole Mac with Time Machine or a similar tool, the backup may include your history.

## Install

1. [Download the DMG](https://github.com/duoyuli/Clipora/releases/latest), open it and drag Clipora into Applications.
2. Open Clipora. This build is self-signed and hasn’t been notarized by Apple, so macOS may block it the first time. If you downloaded it from this repository, go to **System Settings → Privacy & Security** and click **Open Anyway**.
3. To paste directly with Return, follow the permission prompt in **Settings → General**. Clipora uses this permission to press **⌘V** for you. Without it, Return copies the item and you press **⌘V** yourself.
