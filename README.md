<div align="center">

<img src="design/app-icon-2026/Cards-production.png" width="128" height="128" alt="NeoBili 图标">

# NeoBili

**为 iPhone 打造的第三方哔哩哔哩客户端**

SwiftUI 原生构建 · iOS 26 液态玻璃 · 原生 AVPlayer 播放链路

[![Release](https://img.shields.io/github/v/release/Fab1e2000/NeoBili?style=flat-square&color=FB7AB3&label=release)](https://github.com/Fab1e2000/NeoBili/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/Fab1e2000/NeoBili/total?style=flat-square&color=FB7AB3)](https://github.com/Fab1e2000/NeoBili/releases)
[![iOS 26+](https://img.shields.io/badge/iOS-26%2B-111111?style=flat-square&logo=apple&logoColor=white)](#安装)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white)](https://www.swift.org)
[![SwiftUI](https://img.shields.io/badge/UI-SwiftUI-0A84FF?style=flat-square)](https://developer.apple.com/xcode/swiftui/)
[![License: MIT](https://img.shields.io/badge/license-MIT-8A8F98?style=flat-square)](LICENSE)

[English](README.en.md) · **简体中文**

[下载](#安装) · [功能](#功能亮点) · [从源码构建](#从源码构建) · [使用手册](docs/USAGE.md) · [更新日志](docs/releases)

</div>

<br>

## 应用截图

<table>
  <tr>
    <td align="center"><img src="docs/images/home.webp" width="270" alt="推荐"><br><sub><b>推荐</b></sub></td>
    <td align="center"><img src="docs/images/following.webp" width="270" alt="关注"><br><sub><b>关注</b></sub></td>
    <td align="center"><img src="docs/images/search.webp" width="270" alt="搜索结果"><br><sub><b>搜索结果</b></sub></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/images/video.webp" width="270" alt="视频详情"><br><sub><b>视频详情</b></sub></td>
    <td align="center"><img src="docs/images/mini-player.webp" width="270" alt="悬浮小窗"><br><sub><b>悬浮小窗</b></sub></td>
    <td align="center"><img src="docs/images/live.webp" width="270" alt="直播间"><br><sub><b>直播间</b></sub></td>
  </tr>
</table>

> [!IMPORTANT]
> NeoBili 是个人开发的非官方第三方客户端，与哔哩哔哩（bilibili）无任何关联，仅供学习与交流，免费且不得用于商业用途。使用前请阅读 [免责声明](DISCLAIMER.zh-CN.md)。

## 功能亮点

### 发现

- **混合推荐流**：双列卡片与服务端大卡片混排，大卡可静音预览；刷新默认保留旧内容，可在设置关闭
- **搜索**位于底部标签栏。打开即可浏览历史和热搜，输入关键词时显示建议，提交后显示视频结果；点击视频标签或站内搜索链接也能直达搜索页。
- **内容过滤**：可隐藏竖屏视频、过滤短于指定时长的视频，列表先过滤再显示，不会先出现再消失

### 关注与直播

- **横向头像条**：正在直播和刚有动态的 UP 主排在前面，轻点头像立即切换动态；「全部关注」可分页浏览完整关注列表
- **红点与 B 站同步**：点开有更新的 UP 主即清除红点，并按网页动态页的方式通知 B 站
- **LIVE 标记**：正在直播的 UP 主一眼可见，长按头像直接进直播间
- **独立直播页**：推荐与关注两个列表，支持清晰度切换、重新连接、弹幕、投屏和分享；基于原生 AVPlayer 优先播放 HLS 直播流并保留多路备用线路

### 边看边逛

播放视频或直播时，退出播放页就能用小窗继续看。切到其他应用时，播放会转入 iOS 系统画中画。「应用内小窗」和「切出应用自动画中画」默认开启，可在设置中分别关闭。

| 小窗操作 | 手势 |
| --- | --- |
| 显示或隐藏控件 | 轻点一下 |
| 切换大小 | 双击小窗 |
| 移动小窗 | 拖到屏幕左侧或右侧，松手即可停在当前高度。键盘弹出时，小窗会自动上移 |
| 返回播放页 | 轻点恢复按钮，或拖到屏幕左侧或右侧边缘后继续向外拉，稍作停留 |
| 停止播放 | 轻点「×」，或拖到底部关闭区后松手 |

### 观看

- **站内跳转**。从简介、评论或动态点开 B 站链接，可直接查看视频、UP 主空间、直播间、动态或搜索结果。支持 `b23.tv` 等短链，也能跳到链接指定的分 P 和播放时间。
- **返回原视频继续看**。从视频页进入 UP 主空间，再打开另一条视频，返回原视频时会从离开的位置继续播放。
- **发弹幕**：视频页和全屏播放器都能发，自己发的带绿色边框；支持彩色弹幕开关
- **原生玻璃控件**：全屏控件避开屏幕圆角与灵动岛；分辨率、音质各有独立菜单
- **按画幅适配**：播放区跟随视频实际比例，竖屏视频上滑即可收起；按视频和分 P 记忆播放进度
- **手势**：亮度、全屏、音量三个竖向区域，三区等宽，可反转上下滑，横向滑动调整进度
- **播放方式**。可选 0.5× 至 2× 倍速，支持循环当前分 P、自动切集或连播、播完暂停。

### 资料库与投屏

- **批量管理**。在历史、收藏、稍后再看和离线缓存中，长按条目或轻点右上角「选择」，即可多选或全选。
- **离线观看**。可按单集、分 P 或合集缓存视频，同时保存可用的弹幕、字幕和章节。
- **DLNA 投屏**。在线视频、离线缓存和直播都能投到同一局域网内的电视上，播放中可切换清晰度。关闭投屏浮窗后，电视会继续播放。

### 个性化

- **8 种主题色**：桌面图标同步切换
- **原生标题栏**：主页面统一使用系统大标题，iOS 27 起支持随滚动收起
- **标签栏**：调整顺序、隐藏标签、选择启动页，稍后再看、收藏、历史也能放进来
- **中文 / English 界面**：默认跟随系统语言，英文界面沿用 B 站说法（UP、Danmaku、Coin）
- **字体与动效**：可选默认字体或宋体，字号跟随系统，页面和卡片动效遵循系统的减弱动态效果设置

更完整的行为说明见 [使用手册](docs/USAGE.md)。

## 运行环境

- iOS 26.0 或更高版本的 iPhone（暂不支持 iPad）
- 从源码构建：Xcode 27.1 或更高版本，Swift 6
- 安装到真机：可用于签名的 Apple ID 或开发者账号

## 安装

NeoBili 以没有 Apple 开发者证书的 IPA 发布，安装包只带 ad-hoc 签名。SideStore、AltStore 和 Sideloadly 可以用你自己的 Apple ID 重新签名后安装。

### SideStore

在 SideStore 或 AltStore 中添加软件源：

```text
https://n015.top/neobili/apps.json
```

源里列出的是最近一次已公开的版本。

### 自行签名

1. 在 [Releases](https://github.com/Fab1e2000/NeoBili/releases/latest) 下载 `NeoBili-vX.Y.Z-unsigned.ipa`
2. 用同一页的 `SHA256SUMS.txt` 校验文件
   ```sh
   shasum -a 256 -c SHA256SUMS.txt
   ```
3. 使用你自己的开发者证书或常用的签名工具签名，然后安装到设备

## 从源码构建

使用 Xcode 27.1 或更高版本并安装 iOS Simulator runtime。打开 `NeoBili.xcodeproj`，
等待 MPVKit 解析完成，选择 `NeoBili` scheme 和 iPhone 模拟器，无需个人签名。
运行（`⌘R`）使用 Debug，测试（`⌘U`）使用隔离的 Regression 配置。

```sh
bash scripts/simulator.sh list
bash scripts/simulator.sh run
bash scripts/simulator.sh test
```

模拟器选择、测试、部署与发布见
[开发与测试指南](docs/DEVELOPMENT.md)。Agent 从 [AGENTS.md](AGENTS.md) 开始。
修改工程配置时编辑 `project.yml`，再运行 `xcodegen generate`。

## 项目结构

```text
NeoBili/
  App/              # Startup and production composition
  Features/         # Screens and UI components
  Application/      # State, tasks and use-case coordination
  Domain/           # Shared values and service contracts
  Data/             # Network, identity and media adapters
  Platform/         # Player and system integration
  Core/             # Shared UI, formatting and diagnostics
NeoBiliTests/       # Core logic tests
docs/              # Development guides and topic-based research
scripts/           # Build, validation and deployment commands
```

各层职责、状态所有权和依赖注入见[架构](docs/ARCHITECTURE.md)。

## 文档

| 文档 | 内容 |
| --- | --- |
| [使用手册](docs/USAGE.md) | 播放、直播、关注、动效和手势的使用说明 |
| [架构说明](docs/ARCHITECTURE.md) | 模块地图与新功能的落点 |
| [设置开发说明](docs/SETTINGS.md) | 设置键的兼容与接线 |
| [版本说明](docs/releases) | 每个版本的更新内容 |
| [第三方声明](THIRD_PARTY_NOTICES.md) | 依赖与参考项目的许可信息 |
| [免责声明](DISCLAIMER.zh-CN.md) | 与哔哩哔哩的关系、内容与数据、使用者责任 |

## 参与贡献

欢迎通过 [Issues](https://github.com/Fab1e2000/NeoBili/issues)反馈问题和提出建议。
普通 PR 的目标分支请选择 `develop`；流程和验证要求见[贡献指南](CONTRIBUTING.md#贡献指南)。

## 已知限制

- 哔哩哔哩没有公开或保证这些接口，服务端变更可能导致部分功能失效，需等待 NeoBili 更新
- 清晰度、音质和部分内容取决于账号、大会员、版权与地区
- 离线缓存仅供应用内播放和投屏，仍受账号权限与地区限制
- 安装包没有 Apple 开发者证书，只有 ad-hoc 签名；没有 App Store 或 TestFlight 版本
- 目前只支持 iPhone

## 免责声明

- NeoBili 是个人独立开发的**非官方**第三方客户端，与哔哩哔哩没有任何隶属、合作或授权关系。「哔哩哔哩」「bilibili」及相关标识归其权利人所有。
- 本项目**不托管、不转载、不分发**任何内容；应用内的视频、直播、评论等均由设备直接向哔哩哔哩公开服务请求，版权归原作者所有。
- **不提供**绕过付费或会员限制的功能；**不设服务器**，不收集用户数据，登录凭据只保存在本机钥匙串。
- 仅供个人学习与交流，免费提供，**不得用于商业用途**。使用者需自行遵守法律法规与《哔哩哔哩用户协议》，并自行承担使用风险。
- 权利人如认为本项目侵犯其权益，请通过 [Issues](https://github.com/Fab1e2000/NeoBili/issues) 联系，核实后会及时处理。

完整条款见 [DISCLAIMER.zh-CN.md](DISCLAIMER.zh-CN.md)。

## 许可证

本项目源代码以 [MIT 许可证](LICENSE) 发布。许可证只覆盖本项目自身的代码，不涉及哔哩哔哩的任何内容、商标或服务；第三方依赖以各自的许可证为准，见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

## 致谢

- [youshen2/MeloX](https://github.com/youshen2/MeloX)：SwiftUI 原生、液态玻璃风格的第三方网易云音乐客户端，本 README 的结构参考
- [guozhigq/pilipala](https://github.com/guozhigq/pilipala)：PiliPlus 的前身，Flutter 编写的第三方哔哩哔哩客户端
- [bggRGjQaUbCoE/PiliPlus](https://github.com/bggRGjQaUbCoE/PiliPlus)：接口与播放行为的实现参考，锁定的参考版本见 [references/README.md](references/README.md)
- [Rone89/cilicili](https://github.com/Rone89/cilicili)：用 SwiftUI 编写的第三方哔哩哔哩 iOS 客户端，供视频播放与弹幕交互设计参考。见[参考版本与本地获取方式](references/README.md#cilicili)。
- [mpvkit/MPVKit](https://github.com/mpvkit/MPVKit)：提供 libavformat 用于 DLNA 投屏实时无损混流（使用 LGPL 构建）

以上项目的代码与资源仍分别受其原始许可证约束。

文档总入口与研究材料分类见 [文档导航](docs/README.md)。
