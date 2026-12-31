<div align="center">

<img src=".github/assets/icon.png" width="112" alt="Clipora 应用图标">

# Clipora

**Mac 剪贴板历史工具。复制过的内容随时找回，数据只留在本机。**

[下载 macOS 版](https://github.com/duoyuli/Clipora/releases/latest) · [更新日志](CHANGELOG.md) · [English](README.md)

需要 Apple 芯片和 macOS 14 或更高版本

</div>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/assets/shelf-zh-dark.webp">
  <img src=".github/assets/shelf-zh-light.webp" alt="屏幕底部的 Clipora 面板，文本、图片、链接等卡片按复制时间从新到旧排列">
</picture>

Clipora 会记下你复制过的文字、链接、图片和文件。在任何应用里按 **⌘P** 打开面板，用 **←** **→** 选一条，按**回车**粘贴。快捷键可以在「偏好设置 → 通用」里改。

从访达复制的文件只记录位置，不会另存一份。原文件移动或删除后，就不能再从 Clipora 粘贴。

## 安装

1. [下载 DMG](https://github.com/duoyuli/Clipora/releases/latest)，打开后把 Clipora 拖进「应用程序」。
2. 打开 Clipora。当前版本使用自签名证书，未经 Apple 公证，首次打开可能被 macOS 拦截。确认是从本仓库下载的，再到「系统设置 → 隐私与安全性」点「仍要打开」。
3. 想按回车直接粘贴，需要在「偏好设置 → 通用」里按提示授权，Clipora 靠这项权限代你按下 **⌘V**。不授权也能用，按回车会先复制，再自己按 **⌘V**。

## 功能

### 搜索，包括图片里的文字

打开面板直接打字就能搜，内容、来源应用和文件名都能匹配，也可以只看某一类。截图里的中文和英文同样搜得到。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/assets/search-zh-dark.webp">
  <img src=".github/assets/search-zh-light.webp" alt="搜索「预算」，找到一张图中写有「第四季度预算」的图片和一条富文本">
</picture>

图片识别只在这台 Mac 上进行。新图片大约每 10 分钟处理一批，刚复制的要等一会儿才能搜到。从访达复制的图片文件不会识别。

### 先看清楚再粘贴

选中卡片按**空格**快速查看。图片可以放大看局部：触控板双指捏合，鼠标用滚轮，键盘按 **⌘+** 和 **⌘−**。

### 用 Pinboard 收藏常用内容

右键点卡片，选「钉起来」，就能放进 Pinboard。可以按项目或用途建多个 Pinboard，拖动卡片调整顺序。钉起的内容不会被自动清理。

### 一次删除多条

按住 **⌘** 点选，或按住 **⇧** 选一段，再按 **⌫**。删错了马上按 **⌘Z** 就能撤销。

### 去掉格式

右键选「粘贴为纯文本」，也可以在「偏好设置 → 通用」里设为始终如此。

## 常见使用场景

- **填表**：姓名、电话、地址一次复制完，再逐栏粘贴，不用来回切窗口。
- **找回被覆盖的内容**：又复制了别的也没关系，前一条还在历史记录里。
- **写代码**：函数名、配置项、报错信息连着复制，回到编辑器再逐条粘贴。常用命令钉起来备用。
- **做设计**：每个项目建一个 Pinboard，放色值、链接、图标和文案。
- **写作**：引文、数据、链接一路复制，动笔时再取用。
- **回复消息**：收货地址、开票信息、常用回复和好用的 prompt 钉在一起，随用随贴。

## 隐私

**剪贴板内容不会上传。** 历史记录保存在这台 Mac 的 `~/Library/Application Support/Clipora/`。Clipora 没有账号和云同步，也不收集使用数据。

**联网只为更新。** Clipora 每小时向 GitHub 查询一次新版本，有更新时从 GitHub 下载，请求里不含剪贴板内容。关闭「自动更新」后不再自动下载，但仍会查询。预览链接时不会访问对应网页。

**更新会先校验再安装。** Clipora 会核对下载文件的 SHA-256 是否与发布的一致，并确认新版本和正在运行的版本用的是同一个签名证书。任何一项不符都不会安装。

**默认跳过密码。** 来自 1Password、Bitwarden、苹果「密码」和钥匙串访问等常见密码管理器的内容，以及被其他应用标记为保密的内容，默认不会记录。自动识别可能有遗漏，不想被记录的应用可以在「偏好设置 → 隐私」里排除。

**历史记录可以随时删。** 默认保留 90 天、最多占用 5 GB，超出后从最旧的开始清理，两项都能在「偏好设置 → 历史记录」里改，也可以在那里全部清除。清除时会保留钉起的内容，需要先取消钉起才能一并删掉。

> [!NOTE]
> Clipora 没有对历史记录单独加密，能访问你 Mac 账户的人或程序可能读到它。建议打开 macOS 的「文件保险箱」。如果你用时间机器等工具备份整台 Mac，备份里也可能包含这些记录。

## 从源码构建

需要 Swift 6 工具链和 [just](https://github.com/casey/just)。

```sh
just test    # 运行测试
just build   # 生成 frontend/macos/dist/Clipora.app
```

自行构建的版本不会自动更新。

## 许可证

[MIT](LICENSE)
