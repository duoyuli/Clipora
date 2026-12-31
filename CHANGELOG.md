# 更新记录 / Changelog

## 2026.12.31.17

### 修复

- 切换 Pinboard 时，面板右上角的按键提示不再左右移动。空间不够时，先隐藏「拖动卡片调整顺序」。

<details><summary>English</summary>

### Fixed

- The hints at the top right of the shelf no longer shift when you switch pinboards. When there isn't enough room, “Drag to reorder” is hidden first.

</details>

## 2026.12.31.16

### 修复

- 搜索框、Pinboard 名称和设置里的输入框现在支持 ⌘A 全选，以及 ⌘C、⌘X、⌘V 和 ⌘Z。
- 在搜索框里全选后再去选卡片，文字会取消选中，⌘C 复制的是卡片。
- 创建 Pinboard 的窗口里，英文界面的「Color」不再被截断，名称在输入框中垂直居中。

<details><summary>English</summary>

### Fixed

- ⌘A now selects all the text in the search box, the pinboard name and the fields in Settings. ⌘C, ⌘X, ⌘V and ⌘Z work there too.
- When you select the search text and then move to the cards, the text is deselected, so ⌘C copies the card.
- In the New Pinboard window, “Color” is no longer cut off and the name is centered vertically in its field.

</details>

## 2026.12.31.15

### 新功能

- 快速查看图片时可以放大看局部，放大的是指针所在的位置。触控板用双指捏合缩放、双指滑动移动；鼠标用滚轮缩放、按住拖动。键盘按 ⌘+ 和 ⌘− 缩放，按 ⌘0 恢复完整显示。右上角会显示当前比例。

<details><summary>English</summary>

### New

- You can zoom in on part of an image in Quick Look, towards the pointer. On a trackpad, pinch to zoom and scroll with two fingers to move. With a mouse, zoom with the wheel and drag to move. On the keyboard, use ⌘+ and ⌘−, and ⌘0 to see the whole image again. The current scale is shown at the top right.

</details>

## 2026.12.31.14

### 改进

- 面板右上角的提示更好认：键盘按键画成按键，鼠标操作画成鼠标，并标出该按左键还是右键。

<details><summary>English</summary>

### Improved

- The hints at the top right of the shelf are easier to read: keys look like keys, and mouse actions show a mouse with the button to press filled in.

</details>

## 2026.12.31.13

### 改进

- 搜索时，按键跟着光标走。点一下搜到的卡片，光标就离开搜索框：空格快速查看，⌫ 删除卡片，← → 切换卡片。接着打字、点搜索框或按 ⌘F，就回到搜索文字。
- 也可以用键盘切换：按 ↓ 从搜索框到卡片，按 ↑ 回到搜索框。
- 偏好设置里的选项排得更紧凑。

<details><summary>English</summary>

### Improved

- While searching, keys follow the cursor. Click a card you found and the cursor leaves the search box: Space opens Quick Look, ⌫ deletes the card, and ← → move between cards. Keep typing, click the search box or press ⌘F to go back to the search text.
- The keyboard works too: ↓ goes from the search box to the cards, and ↑ goes back.
- The options in Settings are more compact.

</details>

## 2026.12.31.12

### 改进

- 以前复制的图片能更快搜到。Clipora 启动约半分钟后就开始识别，积压的图片会一批接一批处理完；新图片仍是大约每 10 分钟处理一批。
- 可搜索的图片很多时，打字搜索更流畅。
- 偏好设置的颜色更柔和，开关和文字不再刺眼。

<details><summary>English</summary>

### Improved

- Images you copied earlier become searchable much sooner. Clipora starts reading them about half a minute after launch and works through the backlog batch by batch. New images are still read about every 10 minutes.
- Typing a search stays smooth with many searchable images.
- Settings use softer colors, so the switches and text are easier on the eyes.

</details>

## 2026.12.31.11

### 修复

- 用拼音等输入法搜索时，第一个字母不再丢失，搜索框从第一个字母开始就会展开。
- 删空搜索文字后，搜索框保持展开。按 Esc 或点击别处才会收起。
- 在搜索框里可以用 ← → 移动光标了。光标在末尾时按 → 选择卡片，在第一张卡片上按 ← 回到文字。

<details><summary>English</summary>

### Fixed

- Searching with an input method such as Pinyin no longer loses the first letter, and the search box opens from the first letter on.
- The search box stays open after you delete the text. It closes when you press Esc or click elsewhere.
- ← and → now move the cursor in the search text. From the end of the text, → goes on to the cards, and ← on the first card goes back to the text.

</details>

## 2026.12.31.10

### 新功能

- 图片里的文字也能搜到了，中文和英文都支持。识别只在这台 Mac 上进行，大约每 10 分钟处理一批新图片，以前复制的图片也会陆续补上。从访达复制的图片文件不会识别。
- 可以一次删除多条：按住 ⌘ 点选，或按住 ⇧ 选一段，再按 ⌫ 或点「删除」。删错了可以一次撤销。在记事板里删除，只会从记事板移出。

### 改进

- 搜索框移到「剪贴板历史」旁边，平时收成一个小按钮，点它、按 ⌘F 或直接打字就会展开。按 Esc 先清空搜索，再收起搜索框，最后关闭面板。
- 按键提示移到右上角，底部不再占用空间。
- 重新设计偏好设置的三个页面，顺序改为通用、隐私、历史记录。

<details><summary>English</summary>

### New

- Search now finds text inside images, in Chinese and English. It is read on this Mac, in a batch about every 10 minutes, and images you copied earlier are added over time. Image files copied from Finder are not read.
- You can delete several items at once: ⌘-click them, or ⇧-click to select a range, then press ⌫ or click Delete. One undo brings them all back. On a pinboard, they are only removed from the board.

### Improved

- The search box now sits next to Clipboard History as a small button. Click it, press ⌘F or just start typing to open it. Esc clears the search first, then closes the search box, then the shelf.
- The keyboard hints moved to the top right, so they no longer take up space at the bottom.
- The three Settings pages have a new design and are now ordered General, Privacy, History.

</details>

## 2026.12.31.9

### 改进

- 新安装时，呼出 Clipora 的默认快捷键改为 ⌘P，可在「偏好设置 → 通用」里修改。⌘P 在多数应用里是「打印」，Clipora 运行时会占用它，需要用它打印就换一个组合。已保存的快捷键不变。
- 菜单栏菜单里，「显示 Clipora」的快捷键和其他几项对齐了。
- 快捷键注册不上时，偏好设置和菜单会直接说明没有生效。
- 历史记录的数据库文件改名为 `clipora.sqlite`。首次打开新版本时自动改名，记录和设置都会保留。

<details><summary>English</summary>

### Improved

- On new installs, the default shortcut that opens Clipora is now ⌘P. You can change it in Settings → General. ⌘P means Print in most apps and Clipora takes it over while running, so pick another combination if you print with it. A shortcut you already saved stays the same.
- In the menu bar menu, the shortcut next to Show Clipora now lines up with the others.
- When the shortcut can't be registered, Settings and the menu now say that it is inactive.
- The history database is now named `clipora.sqlite`. It is renamed the first time you open this version, and your history and settings are kept.

</details>

## 2026.12.31.8

### 改进

- 在网页上选中一张图片按 ⌘C，现在只保存图片的链接，不再下载图片。复制图片网址也一样。Clipora 重新变回只为更新联网。
- 粘贴链接时只粘贴网址，不再在前面多带一行标题。
- 在靠近屏幕底部的位置点右键，菜单会向上展开，完整显示所有选项。

<details><summary>English</summary>

### Improved

- Selecting one image on a web page and pressing ⌘C now saves only the image's link. Clipora no longer downloads the image, and the same goes for copied image addresses. Clipora is back to going online only for updates.
- Pasting a link now gives only its address, without a title line above it.
- Right-clicking near the bottom of the screen now opens the menu upwards, so every option is visible.

</details>

## 2026.12.31.7

### 新功能

- 在网页上选中一张图片按 ⌘C，现在会得到两张卡片：一张是图片的链接，一张是图片本身。以前只会存下图片的替代文字，比如「Clipora app icon」。图文一起选中时，仍和以前一样保存。
- 复制以 `.png`、`.jpg` 等图片格式结尾的网址，也会多存一张图片。

### 隐私

- 上面两种情况下，Clipora 会联网下载这张图片。请求不带登录信息，但对方网站能看到你的 IP 地址。只访问公开的 https 图片地址，不访问本机和局域网，其他链接也不会访问。下载失败、需要登录或超过 25 MB 时，只保留链接。

<details><summary>English</summary>

### New

- Selecting one image on a web page and pressing ⌘C now gives you two cards: the image's link and the image itself. Before, Clipora saved only the image's alternative text, such as "Clipora app icon". Selections that mix text and images are saved as before.
- Copying an address that ends in an image format, such as `.png` or `.jpg`, also saves the image.

### Privacy

- In these two cases, Clipora goes online to download the image. The request carries no sign-in, but the website can see your IP address. Clipora only opens public https image addresses, never this Mac or your local network, and never opens other links. If the download fails, needs a sign-in or is over 25 MB, only the link is kept.

</details>

## 2026.12.31.6

### 改进

- 从微信等应用复制的图片占用的空间小多了。这些应用给的常常是未压缩的图片，现在会先转成 PNG 再保存，画质不变。一张接近全屏的截图可以从 20 MB 以上降到 1 MB 以内，具体看图片内容。已经保存的图片不会转换。

<details><summary>English</summary>

### Improved

- Images copied from WeChat and similar apps take up far less space. These apps often provide uncompressed images, which Clipora now converts to PNG before saving, with no loss in quality. A nearly full-screen screenshot can drop from over 20 MB to under 1 MB, depending on what it shows. Images you already saved are not converted.

</details>

## 2026.12.31.5

### 改进

- 从微信等应用复制单张图片时，会保存图片本身，不再存成一个指向临时文件的文件卡片，原应用清理临时文件后也能继续用。如果 macOS 不允许 Clipora 读取那张图片，仍会存成文件。一次复制多张图片和 GIF 也仍按文件保存。
- 新安装时，历史记录默认保留 90 天、最多占用 5 GB。已经在用的，保持原来的设置。
- 默认不记录苹果「密码」应用里复制的内容。
- 偏好设置里，「语言」和「外观」的选项对齐了，版本和「自动更新」合并成一行。

### 修复

- 从网页复制图片，尤其是大图，有时不会出现在历史记录里。
- 有些应用复制大图时只提供未压缩的数据，超过 25 MB 就会被跳过。现在会先转成 PNG，转换后不超过 25 MB 就能保存。

<details><summary>English</summary>

### Improved

- Copying a single image from WeChat and similar apps now saves the image itself instead of a file card that points to a temporary file, so it keeps working after the app cleans up. If macOS doesn't let Clipora read the image, it is still saved as a file. Several images copied at once, and GIFs, are also still saved as files.
- New installs keep 90 days of history and use up to 5 GB by default. If you already use Clipora, your settings stay as they are.
- Content copied from Apple's Passwords app is ignored by default.
- In Settings, the Language and Appearance options line up, and the version and Auto-update share one row.

### Fixed

- Images copied from web pages, especially large ones, sometimes didn't appear in the history.
- Some apps offer large images only as uncompressed data, which was skipped above 25 MB. Clipora now converts it to PNG first and saves it if the result is 25 MB or less.

</details>

## 2026.12.31.4

### 修复

- 从记事板切回剪贴板历史时，可能会跳到很早的一条。现在每次切换都从第一张卡片开始，在历史里就是最新的一条。
- 删除当前打开的记事板后，也会回到历史里最新的一条。

<details><summary>English</summary>

### Fixed

- Switching from a pinboard back to Clipboard History could jump to a very old item. Every switch now starts at the first card, which in the history is the newest one.
- Deleting the pinboard you have open also takes you back to the newest item in the history.

</details>

## 2026.12.31.3

### 改进

- 粘贴成功后不再弹出「已向某应用发送 ⌘V」。只有没贴成，或贴出来的和卡片不一样（比如跳过了已删除的文件）时才提示。

### 修复

- 使用 Dvorak 等键盘布局时，直接粘贴会按错键。现在会按当前布局找到 V 键。
- 在 macOS 27.0 到 27.2 上，授权提示里的权限名称和系统设置里的对不上。现在显示为「设备控制和数据访问」。

<details><summary>English</summary>

### Improved

- Clipora no longer shows "Sent ⌘V to…" after a successful paste. You only see a message when pasting didn't work, or when the result differs from the card, such as when a deleted file was skipped.

### Fixed

- With keyboard layouts such as Dvorak, direct paste pressed the wrong key. It now finds the V key in your current layout.
- On macOS 27.0 to 27.2, the permission name Clipora showed didn't match System Settings. It now says "Device Control and Data Access".

</details>

## 2026.12.31.2

### 新功能

- 可以按类型筛选了：点搜索框右端的按钮，选文本、链接、图片、富文本或文件，就只显示这一类。可以和搜索一起用，按 Esc 恢复显示全部。

### 改进

- 每次打开都会选中最新的一条，不再停在上次的位置。以前重装或重启后，可能一打开就跳到很早的记录。
- 刚复制完马上打开 Clipora，新内容也会排在第一位。

### 修复

- 快速跳转时，有的卡片会显示成另一条的内容，照着粘贴会贴错。现在卡片显示的和贴出来的一致。

<details><summary>English</summary>

### New

- Filter by type: click the button at the right end of the search box and choose text, links, images, rich text or files to see only those. It works together with search, and Esc shows everything again.

### Improved

- Clipora now always opens with the newest item selected instead of where you left off. Before, it could jump to a very old item after a reinstall or restart.
- If you open Clipora right after copying something, the new item is already first.

### Fixed

- When jumping quickly through the history, some cards could show the content of another item, so pasting gave you something else. Cards now always show what they paste.

</details>

## 2026.12.31.1

### 新功能

- 复制过的文字、链接、图片、富文本和文件都会留在历史记录里。在任何应用里按 ⇧⌘V（可自定义）打开，用方向键选一条，按回车就能粘贴到刚才的应用。直接粘贴需要在「偏好设置 → 通用」里授权；不授权时，按回车会先复制，再自己按 ⌘V。
- 输入几个字就能搜索历史记录，也可以搜文件名或来源应用。
- 常用内容可以钉到记事板，自动清理时会保留。记事板可以建多个，分别起名、选颜色，里面的卡片能拖动排序。
- 按空格快速查看完整内容，不用先粘贴出来。
- 右键可以粘贴为纯文本，去掉原来的字体和颜色。想每次都这样，在「偏好设置 → 通用」里打开「始终粘贴为纯文本」。
- 误删的卡片可以在提示消失前撤销。
- 历史记录默认保留 30 天、最多占用 2 GB，都可以在「偏好设置 → 历史记录」里修改。改小后如果会删掉旧记录，会先告诉你要删多少条，确认后才清理。
- 支持简体中文和英文，以及浅色和深色外观。
- 新版本会在后台下载，等 Mac 空闲时重启 Clipora 完成安装。可以在「偏好设置 → 通用」里关闭「自动更新」。

### 隐私

- 剪贴板内容只保存在这台 Mac 上，不会上传，也不需要账号。Clipora 只在检查和下载更新时联网。
- 默认不记录来自常见密码管理器的内容，以及被其他应用标记为保密的内容。识别可能有遗漏，不想被记录的应用可以在「偏好设置 → 隐私」里排除。

### 其他

- 已经装了 2026.12.31 的，会自动更新到这一版。如果「偏好设置 → 通用」里没有「自动更新」，请用下面的安装包重新安装一次。
- 这一版使用自签名证书，未经 Apple 公证。首次打开如果被 macOS 拦截，请到「系统设置 → 隐私与安全性」点「仍要打开」。

<details><summary>English</summary>

### New

- Text, links, images, rich text and files you copy stay in your history. Press ⇧⌘V (customizable) in any app to open it, pick an item with the arrow keys and press Return to paste it into the app you were using. Pasting directly needs permission, which you can grant in Settings → General; without it, Return copies the item and you press ⌘V yourself.
- Type a few words to search your history. You can also search by file name or by the app you copied from.
- Pin things you use often to a pinboard, where automatic cleanup leaves them alone. Create as many pinboards as you like, give each a name and color, and drag cards to reorder them.
- Press Space to see the full content of an item without pasting it first.
- Right-click to paste as plain text, without the original fonts and colors. To do this every time, turn on "Always paste as plain text" in Settings → General.
- Deleted a card by mistake? Undo it before the message disappears.
- History is kept for 30 days and uses up to 2 GB by default. Change both in Settings → History. If a lower limit would remove old items, Clipora tells you how many and waits for you to confirm.
- Available in English and Simplified Chinese, with light and dark appearance.
- New versions download in the background, and Clipora restarts to install them when your Mac is idle. You can turn off "Update automatically" in Settings → General.

### Privacy

- Your clipboard stays on this Mac. It is never uploaded, and no account is needed. Clipora only goes online to check for and download updates.
- By default, Clipora doesn't record copies from common password managers or anything another app marks as confidential. Detection can miss some, so exclude any other apps you don't want recorded in Settings → Privacy.

### Other

- If you have 2026.12.31, it updates to this version automatically. If "Update automatically" is missing from Settings → General, reinstall once using the download below.
- This version is self-signed and hasn't been notarized by Apple. If macOS blocks it the first time, go to System Settings → Privacy & Security and click "Open Anyway".

</details>
