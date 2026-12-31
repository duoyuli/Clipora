<div align="center">

<img src=".github/assets/icon.png" width="112" alt="Clipora 应用图标">

# Clipora

**Mac 剪贴板历史工具。先把需要的都复制下来，想先贴哪条就贴哪条。**

[下载 macOS 版](https://github.com/duoyuli/Clipora/releases/latest) · [更新日志](CHANGELOG.md) · [English](README.md)

仅支持搭载 Apple 芯片、运行 macOS 14 或更高版本的 Mac。当前版本使用自签名证书，未经 Apple 公证。

</div>

朋友在聊天里发来收件地址、姓名和手机号。你顺手一条条复制完，切到快递页面，第一栏却要填姓名。按 **⌘V**，贴出来的是手机号。只好切回聊天，再找一遍姓名和地址。

有了 Clipora，留在快递页面就行。按 **⇧⌘V**，刚才复制的三条都在。选中姓名按回车，再照着表格的顺序贴上手机号和地址。聊天里已经多了几十条消息也没关系。

## 常见问题

**上周复制的地址还能找到吗？**

按 **⇧⌘V**，输入街道名就能搜。历史记录默认保留 30 天，超过 2 GB 时可能会提前清理。

**经常要发的地址，能一直留着吗？**

可以。右键点地址卡片，选「钉起来」，放进记事板。下次直接去记事板找，自动清理也会保留它。

**从网页复制文字，能去掉原来的字体和颜色吗？**

可以。右键点文字卡片，选「粘贴为纯文本」。

**复制的内容会上传吗？密码也会保存吗？**

历史记录只存在这台 Mac 上，无需账号。Clipora 无法识别所有密码。为避免密码留在历史记录里，建议在「隐私」设置里排除密码管理器等不想记录的应用。

**为什么粘贴需要授权？**

直接粘贴时，Clipora 需要代你按下 **⌘V**。不授权也能用，选中内容按回车复制，再自己按 **⌘V** 粘贴。

<details>
<summary>之前用过 Paste Native？</summary>

首次打开 Clipora 前，请先退出 Paste Native。Clipora 可能直接沿用旧的历史记录，请保留整个 `~/Library/Application Support/PasteNative/` 目录。

</details>
