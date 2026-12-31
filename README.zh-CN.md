<div align="center">

<img src=".github/assets/icon.png" width="112" alt="Clipora 应用图标">

# Clipora

**复制了好几样东西，按 ⇧⌘V 找回前面那一条。**

[下载 macOS 版](https://github.com/duoyuli/Clipora/releases/latest) · [更新日志](CHANGELOG.md) · [English](README.md)

</div>

Clipora 在 Mac 菜单栏里，帮你记住复制过的内容。比如，先复制了会议链接，又复制了议程和一张截图。写邀请邮件时按 **⇧⌘V**，输入网址里记得的几个字母，选中链接按回车，就能把它贴进邮件。

## 安装和首次粘贴

1. 需要搭载 Apple 芯片、运行 macOS 14 或更高版本的 Mac。下载并打开 DMG，把 Clipora 拖进「应用程序」。当前版本使用自签名证书，未经 Apple 公证。
2. 打开 Clipora，依次复制几段文字。按 **⇧⌘V** 或点菜单栏图标打开历史记录。单击卡片或按 **← / →** 选中内容，按空格预览。选中卡片不会改变剪贴板。
3. 双击卡片或按回车，粘贴到刚才的应用。直接粘贴需要系统授权，可按 Clipora 的提示打开系统设置。未授权或已关闭「直接粘贴」时，按回车复制，再回到原应用按 **⌘V**。

快捷键有冲突时，从菜单栏打开「偏好设置 → 通用」即可更改。这里也能切换中英文和深浅色外观。

## 写邮件时常用的两个操作

- **去掉网页格式**。右键点从网页复制的文字卡片，选「粘贴为纯文本」，就不会带上网页的字体和颜色。每次都想去掉格式，可以在「偏好设置 → 通用」里打开「始终粘贴为纯文本」。
- **反复使用同一段内容**。右键点会议链接或常用回复，选「钉起来」，再选择或新建一个记事板。下次打开这个记事板就能找到，自动清理历史时也会保留。

## 历史记录和隐私

Clipora 把文字、链接、富文本、图片和文件引用保存在这台 Mac 上，无需账号，也不做云同步。复制文件时只记录引用，请保留原文件。历史默认保留 30 天，磁盘额度为 2 GB，钉起来的卡片也占用额度。

Clipora 默认排除「钥匙串访问」，检测到已安装 1Password 时也会默认排除它。密码识别可能漏掉敏感内容。请在「偏好设置 → 隐私」里排除不希望记录的应用。

## 更新和迁移

**自动更新**默认开启。Clipora 会到 GitHub 检查更新，在后台下载新版本，等 Mac 空闲时重启 Clipora 完成安装。想自己决定何时下载和安装，可关闭「偏好设置 → 通用 → 自动更新」。如果装过 2026.12.31 的早期构建，需用 [当前 DMG](https://github.com/duoyuli/Clipora/releases/download/v2026.12.31/Clipora-macOS-2026.12.31.dmg) 再安装一次才能自动更新。

**从 Paste Native 迁移**时，先退出 Paste Native，再打开 Clipora。新用户的数据保存在 `~/Library/Application Support/Clipora/`。如果这个目录还不存在，且 `~/Library/Application Support/PasteNative/paste.sqlite` 已存在，Clipora 会直接沿用旧目录。请保留整个旧目录，升级后重新检查直接粘贴权限和登录项。

## 从源码构建

在 Apple 芯片 Mac 上安装 Swift 6 或更高版本和 `just`，在仓库根目录运行 `just test` 和 `just build`。自行构建的 [macOS 版](frontend/macos)不会自动更新。
