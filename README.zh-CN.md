<div align="center">

<img src=".github/assets/icon.png" width="112" alt="Clipora 应用图标">

# Clipora

**刚才复制的，前几次复制的，随时都能贴回来。**

复制一条链接、一段文字，再截一张图。按下 **⇧⌘V**，三样都在眼前。<br>
选中需要的那张卡片，按回车，继续在原来的应用里写。

![macOS 14 及以上，Apple 芯片](https://img.shields.io/badge/macOS%2014%2B-Apple%20silicon-555)
![Swift](https://img.shields.io/badge/Swift-6-F05138)

[English](README.md) · [中文](README.zh-CN.md)

**[下载 macOS 版](https://github.com/duoyuli/Clipora/releases/latest)** · [开始使用](#开始使用) · [常用快捷键](#常用快捷键) · [常见问题](#常见问题) · [构建与发布](#构建与发布)

</div>

Clipora 是一款原生 macOS 菜单栏应用。文字、链接、富文本、图片和文件引用都保存在这台 Mac 上。无需账号，没有云同步，只在检查和下载更新时访问 GitHub。在**偏好设置 → 通用**中可选简体中文或英文、浅色或深色。语言和外观默认跟随系统。

## 开始使用

1. 准备一台运行 macOS 14 或更高版本的 Apple 芯片 Mac。打开 DMG，把 Clipora 拖进「应用程序」。当前版本未经 Apple 公证。
2. 打开 Clipora，连续复制几样东西。按 **⇧⌘V** 或点菜单栏图标，屏幕底部就会出现卡片。直接打字就能搜索。
3. 单击选中卡片，剪贴板保持不变。双击卡片或按**回车**粘贴。直接粘贴需要系统允许 Clipora 向刚才的应用发送按键。没有授权时，回到原应用按 **⌘V** 即可。

比如你在写一份故障报告。排查时顺手复制工单链接、报错文字和截图。写到复现步骤时，搜一下报错里的关键词，右键选择**粘贴为纯文本** 就能去掉格式贴进正文。以后还要用到工单链接，右键把它钉到记事板上就好。

## 常用快捷键

| 默认按键 | 操作 |
| --- | --- |
| ⇧⌘V | 呼出或收起货架 |
| ← / → | 选择卡片 |
| 空格 | 预览选中的内容 |
| 回车 | 粘贴选中卡片 |
| ⌘C | 复制选中的内容 |
| ⌘, | 打开偏好设置 |

⇧⌘V 可在**偏好设置 → 通用**中改成别的组合，支持多个修饰键。

## 常见问题

**⇧⌘V 被占用了怎么办？** 从菜单栏进入偏好设置，换一个快捷键，比如 ⌥⇧P。

**历史保留多久？** 默认保留 30 天，磁盘额度为 2 GB。钉起的卡片计入额度，自动清理时会保留。默认排除钥匙串访问，检测到 1Password 已安装时也会默认排除它。密码识别可能遗漏敏感内容，建议在偏好设置里排除涉及隐私的应用。

**怎么更新？** Clipora 启动后不久会到 GitHub 检查一次，之后每小时检查一次。发现新版本就在后台下载，核对校验值和签名者，等这台 Mac 一分钟没有操作时再重启完成安装。想自己决定何时下载和重启，可以关闭**偏好设置 → 通用 → 自动更新**。上一个版本保留在数据目录的 `updates/previous` 中。设置里没有这一项的旧版本，需要先用 DMG 手动安装一次。

**旧版历史在哪？** 新用户的数据保存在 `~/Library/Application Support/Clipora/`。升级前请先退出 Paste Native。如果 Clipora 目录还不存在，且 Application Support 下已有 `PasteNative/paste.sqlite`，Clipora 会直接沿用旧目录。请保留该目录，升级后重新检查直接粘贴权限和登录项。

## 构建与发布

在 Apple 芯片 Mac 上准备 Swift 6 或更高版本和 `just`。Swift 工程没有第三方依赖。

```sh
just test
just build
just package
```

工程在 [frontend/macos](frontend/macos)。`Sources/Clipora` 放 AppKit 界面，`Sources/CliporaCore` 放剪贴板处理、存储和系统服务，`Tests` 放测试。`Clipora.app`、DMG 和 SHA-256 校验文件、更新包和更新清单均生成在 `frontend/macos/dist/`。自行构建的版本不会自动更新。

签名用 `~/.config/janus/signing/` 里的自签名证书（和 Janus 共用，可用 `CLIPORA_SIGNING_DIR` 换目录），更新后直接粘贴的权限仍然有效。没有证书时改用临时签名，每次更新都要重新授权。已安装的应用只接受同一张证书签名的更新，缺少这张证书时 `just release-mac` 会拒绝发布。GitHub 上的工作流目前没有证书，正式版请在本机发布。

本地发布时，更新 [Info.plist](frontend/macos/Resources/Info.plist) 中的版本号和构建号，提交并推送到 GitHub 的 `main` 分支。登录 GitHub CLI，确认工作区干净且与远端主分支一致，运行 `just release-mac`。脚本会跑测试、重新打包，创建 `vX.Y.Z` 版本并上传四个文件，已安装的应用约一小时内会收到更新。标签已存在时会停止。

提交拉取请求或推送到 `main`、`ci/**` 分支时，CI 会自动测试和打包。**Actions → Release Clipora** 在配置证书之前会在发布前停止。
