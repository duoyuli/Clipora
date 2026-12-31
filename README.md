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

**Filling in forms without switching back and forth**

A shipping form wants a name, phone number and address. Copy all three from the chat, switch to the form, then press **⌘P** in each field and pick the one you need. The order you copied them in doesn’t matter.

**Getting back something you just copied over**

You copied a paragraph, then copied something else before pasting it. Open your history and the paragraph is still there.

**Finding something from a few days ago**

Open your history and type a few words you remember. You can also search by file name or by the app you copied from, such as “Safari”. Click the button at the right end of the search box to see only text, links, images, rich text or files. Text inside images isn’t searchable.

### Coding

**Moving several pieces of code at once**

Copy the function name, the config value and the error message one after another, then go back to your editor and paste each where it belongs. No need to switch back for every piece.

**Keeping commands and snippets handy**

For deploy commands, SQL queries or boilerplate, right-click the card, choose **Pin to** and pick a pinboard. Next time, type part of the command to find it. Automatic cleanup never removes pinned items.

### Design

**Keeping a project’s material together**

Create a pinboard for each project, give it a name and color, and pin its brand color codes, reference links, icons and approved copy. Drag cards to reorder them. Files copied from Finder aren’t duplicated, so you can’t paste one after the original is moved or deleted.

**Finding the right screenshot**

Filter by **Image**, move through them with the arrow keys and press Space for a larger view before you paste.

### Writing and messages

**Gathering first, writing later**

Copy quotes, figures and links as you research, then pull them in one by one as you write. Forgot where something came from? Press Space to see which app you copied it from and when.

**Sending the same things over and over**

Pin addresses, billing details and standard replies to one pinboard, and they’re ready to paste whenever you need them.

**Pasting from the web without the formatting**

Right-click the card and choose **Paste as Plain Text** to drop the fonts and colors. To do this every time, turn on **Always paste as plain text** in **Settings → General**.

## Privacy

**Your clipboard is never uploaded.** History is stored on this Mac in `~/Library/Application Support/Clipora/`. Clipora has no accounts, cloud sync or usage tracking.

**It only goes online for updates.** Clipora asks GitHub for a new version every hour and downloads updates from there. These requests never include clipboard content. Turning off **Auto-update** stops automatic downloads, but not the check itself. Previewing a link doesn’t open the page.

**Updates are verified before they’re installed.** Clipora checks each download against the SHA-256 published with the release and makes sure it’s signed with the same certificate as the version you’re running. If either check fails, the update isn’t installed.

**Passwords are skipped by default.** Clipora ignores copies from common password managers, including 1Password, Bitwarden, Apple Passwords and Keychain Access, and anything another app marks as confidential. Detection can miss some passwords, so exclude any other apps you don’t want recorded in **Settings → Privacy**.

**You can delete history at any time.** By default, Clipora keeps 90 days of history and uses up to 5 GB, removing the oldest items first. You can change both limits, delete single items, or clear everything in **Settings → History**. Clearing keeps pinned items, so unpin anything you want removed too.

> [!NOTE]
> Clipora doesn’t encrypt your history separately, so people or programs with access to your Mac account may be able to read it. We recommend turning on FileVault. If you back up your whole Mac with Time Machine or a similar tool, the backup may include your history.

## Install

1. [Download the DMG](https://github.com/duoyuli/Clipora/releases/latest), open it and drag Clipora into Applications.
2. Open Clipora. This build is self-signed and hasn’t been notarized by Apple, so macOS may block it the first time. If you downloaded it from this repository, go to **System Settings → Privacy & Security** and click **Open Anyway**.
3. To paste directly with Return, follow the permission prompt in **Settings → General**. Clipora uses this permission to press **⌘V** for you. Without it, Return copies the item and you press **⌘V** yourself.

## Shortcuts

| Action | Keys |
| --- | --- |
| Open history | **⌘P** (customizable) |
| Select | **←** **→** |
| Paste the selected item | **Return** |
| Quick Look | **Space** |
| Pin, delete or paste as plain text | Right-click a card |
