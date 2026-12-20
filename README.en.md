<div align="center">

<img src="design/app-icon-2026/Cards-production.png" width="128" height="128" alt="NeoBili app icon">

# NeoBili

**A native, third-party Bilibili client for iPhone**

Built with SwiftUI · Liquid Glass on iOS 26 · Native AVPlayer Playback

[![Release](https://img.shields.io/github/v/release/Fab1e2000/NeoBili?style=flat-square&color=FB7AB3&label=release)](https://github.com/Fab1e2000/NeoBili/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/Fab1e2000/NeoBili/total?style=flat-square&color=FB7AB3)](https://github.com/Fab1e2000/NeoBili/releases)
[![iOS 26+](https://img.shields.io/badge/iOS-26%2B-111111?style=flat-square&logo=apple&logoColor=white)](#installation)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white)](https://www.swift.org)
[![SwiftUI](https://img.shields.io/badge/UI-SwiftUI-0A84FF?style=flat-square)](https://developer.apple.com/xcode/swiftui/)
[![License: MIT](https://img.shields.io/badge/license-MIT-8A8F98?style=flat-square)](LICENSE)

**English** · [简体中文](README.md)

[Download](#installation) · [Features](#features) · [Build from source](#building-from-source) · [Changelog](docs/releases)

</div>

<br>

## Screenshots

<table>
  <tr>
    <td align="center"><img src="docs/images/home.webp" width="270" alt="Home"><br><sub><b>Home</b></sub></td>
    <td align="center"><img src="docs/images/following.webp" width="270" alt="Following"><br><sub><b>Following</b></sub></td>
    <td align="center"><img src="docs/images/search.webp" width="270" alt="Search results"><br><sub><b>Search results</b></sub></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/images/video.webp" width="270" alt="Video details"><br><sub><b>Video details</b></sub></td>
    <td align="center"><img src="docs/images/mini-player.webp" width="270" alt="Mini player"><br><sub><b>Mini player</b></sub></td>
    <td align="center"><img src="docs/images/live.webp" width="270" alt="Live chat"><br><sub><b>Live chat</b></sub></td>
  </tr>
</table>

<p align="center"><sub>Screenshots show the Chinese UI. The app also ships a full English interface.</sub></p>

> [!IMPORTANT]
> NeoBili is an unofficial client developed independently by an individual. It is not affiliated with, authorized, or endorsed by Bilibili. It is free, for personal and educational use only, and may not be used commercially. Please read the [Disclaimer](DISCLAIMER.md) before use.

## Why NeoBili

[Bilibili](https://www.bilibili.com) is one of the largest video and live-streaming communities in China. NeoBili is an iPhone client for it written in Swift 6 with SwiftUI and UIKit. It follows iOS conventions and Liquid Glass instead of mirroring a cross-platform design, and it collects no data.

## Features

### Discover

- **Mixed feed** with two-column cards and full-width cards that support muted previews. Refresh keeps previous cards by default; this can be changed in Settings. Tap *Recommended* again to scroll to the top, or refresh when already there.
- The **Search** tab opens with your history and trending searches. Type to see suggestions or submit a query to see matching videos. Tapping a video tag or an in-app Bilibili search link jumps straight to Search.
- **Content filters** that can hide vertical videos or ones shorter than a set length. Lists are filtered before they appear, so nothing pops in and then disappears.

### Following & Live

- **Avatar strip** under the title that puts creators who are live or just posted first. Tap one to switch the feed instantly; *All Following* provides a paginated list of everyone you follow.
- **Unread dots synced with Bilibili.** Opening a creator clears the dot and notifies Bilibili the same way the web client does.
- **LIVE badges** for creators who are streaming. Long-press an avatar to jump into the room.
- **Dedicated Live tab** with Recommended and Following lists, quality switching, reconnect, danmaku, casting and sharing. Streams over HLS first via native AVPlayer with fallback lines.

### Keep watching while you browse

Leave a playing video or live stream to keep watching in the mini player. Switch apps to use iOS Picture in Picture. Both options are on by default and can be changed independently in Settings.

| In the mini player | Gesture |
| --- | --- |
| Show or hide controls | Tap once |
| Switch between two sizes | Double-tap |
| Move the player | Drag to either side at any height. The player moves out of the keyboard’s way. |
| Return to the full page | Tap the restore button or drag past either side of the screen and hold briefly |
| Stop playback | Tap × or drag to the close target at the bottom and release |

### Watch

- **Follow Bilibili links** from descriptions, comments, and posts. Short links such as `b23.tv` open in the app, and video links can take you to a specific part and timestamp.
- **Explore a creator’s videos.** Open their profile from a video and play another one. Go back to the original video and it resumes where you left off.
- **Send danmaku** (Bilibili's scrolling comments) from the video page or in full screen. Your own messages get a green outline. Colored danmaku can be turned off.
- **Native glass controls.** Full-screen controls stay clear of rounded corners and the Dynamic Island. Resolution and audio quality each have their own menu.
- **Fits every aspect ratio.** The player follows each video's real shape, vertical videos shrink as you swipe up, and playback position is remembered per video and per part.
- **Gestures** for brightness, full screen and volume, in three equal zones, with an option to reverse vertical swipes. Swipe horizontally to seek.
- **Playback options.** Choose a speed from 0.5× to 2×, loop the current part, play the next video automatically, or pause at the end.

### Library and casting

- **Manage multiple items.** In History, Favorites, Watch Later, or Offline Cache, long-press an item or tap **Select** to choose several items or select all.
- **Watch offline.** Cache individual episodes, multiple parts, or collections with available danmaku, subtitles, and chapters.
- **Cast over DLNA.** Send online videos, cached videos, or live streams to a TV on the same network. You can change quality during playback. Closing the floating cast controls leaves the TV playing.

### Make it yours

- **8 theme colors**, each with a matching home-screen icon.
- **Native title bars** across main pages, with scroll minimization on iOS 27 and later.
- **Tab bar** you can reorder, hide tabs in, or pick a launch tab for. Watch Later, Favorites and History can be tabs too.
- **English and Chinese UI**, following the system language by default. English uses Bilibili's own terms (UP, Danmaku, Coin).
- Choose the default font or a serif style. Text follows Dynamic Type up to xxxLarge, and page and card transitions respect Reduce Motion.

The [user guide](docs/USAGE.md) describes every setting in detail (currently in Chinese).

## Requirements

- iPhone running iOS 26.0 or later (iPad is not supported yet)
- To build: Xcode 27.1 or later, Swift 6
- To run on a device: an Apple ID or developer account that can sign apps

## Installation

NeoBili is distributed as an IPA with an ad-hoc signature and no Apple developer certificate. SideStore, AltStore, and Sideloadly can re-sign it with your own Apple ID and install it.

### SideStore

Add this source in SideStore or AltStore:

```text
https://n015.top/neobili/apps.json
```

The source lists the latest published release.

### Sign it yourself

1. Download `NeoBili-vX.Y.Z-unsigned.ipa` from the [latest release](https://github.com/Fab1e2000/NeoBili/releases/latest).
2. Verify it with the `SHA256SUMS.txt` file from the same release:
   ```sh
   shasum -a 256 -c SHA256SUMS.txt
   ```
3. Sign it with your own developer certificate or your preferred signing tool, then install it on your device.

## Building from source

Use Xcode 27.1 or later with an installed iOS Simulator runtime. Open `NeoBili.xcodeproj`,
resolve MPVKit, select the `NeoBili` scheme and an iPhone simulator. No personal signing is needed.
Run (`⌘R`) uses Debug; Test (`⌘U`) uses the isolated Regression configuration.

```sh
bash scripts/simulator.sh list
bash scripts/simulator.sh run
bash scripts/simulator.sh test
```

The [development and testing guide](docs/DEVELOPMENT.md) defines simulator selection,
testing, deployment, and releases (Chinese).
Agent entry point: [AGENTS.md](AGENTS.md). Change `project.yml` and run `xcodegen generate`
when editing project configuration.

## Project layout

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

See [Architecture](docs/ARCHITECTURE.md) for ownership, dependency injection, and extension rules.

## Documentation

| Document | Contents |
| --- | --- |
| [User guide](docs/USAGE.md) | Detailed behavior of playback, live, following, animations and gestures (Chinese) |
| [Architecture](docs/ARCHITECTURE.md) | Module map and where new features belong (Chinese) |
| [Settings notes](docs/SETTINGS.md) | Settings keys, compatibility and wiring (Chinese) |
| [Release notes](docs/releases) | What changed in each version (Chinese) |
| [Third-party notices](THIRD_PARTY_NOTICES.md) | Licenses of dependencies and reference projects |
| [Disclaimer](DISCLAIMER.md) | Relationship with Bilibili, content and data, user responsibility |

## Contributing

Bug reports and feature requests are welcome in [Issues](https://github.com/Fab1e2000/NeoBili/issues). Open ordinary pull requests against `develop`. See the [contributing guide](CONTRIBUTING.md) for the workflow and validation requirements.

## Known limitations

- Bilibili does not publish or guarantee these APIs. Server-side changes can break features until NeoBili is updated.
- Resolutions, audio quality and some content depend on your account, membership, copyright and region.
- Offline caching is for playback in NeoBili and casting. Account and regional restrictions still apply.
- Releases have an ad-hoc signature and no Apple developer certificate. There is no App Store or TestFlight build.
- iPhone only for now. The user guide, architecture notes and release notes are in Chinese.

## Disclaimer

- NeoBili is an **unofficial** third-party client developed independently by an individual. It has no affiliation, partnership or authorization with Bilibili. "Bilibili", "哔哩哔哩" and related marks belong to their respective owners.
- NeoBili **does not host, re-upload or redistribute** any content. Videos, streams, comments and other content are requested directly from Bilibili's public services by your device, and their copyrights belong to the original creators.
- It offers **no** way around paid or membership restrictions. It runs **no servers** and collects no user data. Login credentials stay in your device's Keychain.
- It is free, for personal and educational use only, and **may not be used commercially**. You are responsible for complying with applicable laws and Bilibili's Terms of Service, and you use it at your own risk.
- Rights holders who believe this project infringes their rights can reach us through [Issues](https://github.com/Fab1e2000/NeoBili/issues). We will review each report promptly.

The full terms are in [DISCLAIMER.md](DISCLAIMER.md).

## License

NeoBili's source code is released under the [MIT License](LICENSE). The license covers this project's own code only and grants no rights to any Bilibili content, trademark or service. Third-party dependencies are covered by their own licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Acknowledgements

- [youshen2/MeloX](https://github.com/youshen2/MeloX): a native SwiftUI, Liquid Glass third-party client for NetEase Cloud Music, and the model for this README.
- [guozhigq/pilipala](https://github.com/guozhigq/pilipala): the Flutter Bilibili client PiliPlus grew out of.
- [bggRGjQaUbCoE/PiliPlus](https://github.com/bggRGjQaUbCoE/PiliPlus): reference for API usage and playback behavior. The pinned revision is recorded in [references/README.md](references/README.md).
- [Rone89/cilicili](https://github.com/Rone89/cilicili) is a SwiftUI Bilibili client for iOS and a reference for video playback and danmaku interactions. See the [pinned revision and checkout instructions](references/README.md#cilicili).
- [mpvkit/MPVKit](https://github.com/mpvkit/MPVKit): provides libavformat for real-time lossless DLNA remuxing (LGPL build).

These projects remain under their own licenses.

Start with the [documentation index](docs/README.md) for contributor guides and protocol research.
