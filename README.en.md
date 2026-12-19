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
    <td align="center"><img src="docs/images/home.webp" width="200" alt="Recommended feed"><br><sub><b>Recommended</b></sub></td>
    <td align="center"><img src="docs/images/following.webp" width="200" alt="Following page"><br><sub><b>Following</b></sub></td>
    <td align="center"><img src="docs/images/search.webp" width="200" alt="Search page"><br><sub><b>Search</b></sub></td>
    <td align="center"><img src="docs/images/video.webp" width="200" alt="Video page with danmaku"><br><sub><b>Video &amp; danmaku</b></sub></td>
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

### Watch

- **In-app floating mini player & system PiP.** Both *In-App Mini Player* and *Auto Picture in Picture on Leave* are enabled by default and can be toggled independently in Settings. Leaving a playing video or stream zooms back to the card and fades into a draggable floating window (clean playback by default; tap for controls, double-tap to resize, docks along the left or right edge at any vertical position, and moves out of the way of the keyboard). Leaving the app enters iOS Picture in Picture seamlessly, while locking the screen or turning off auto PiP keeps background audio playing.
- **In-app link routing & nested browsing.** Bilibili links in descriptions, comments, and dynamics—including BV/av videos (with part and timestamp), short links (`b23.tv`, etc.), UP spaces, live rooms, dynamics, and search links—open directly inside the app. Opening another video from a creator's space inside a video page pushes it with a zoom transition and resumes the original video when you return.
- **Send danmaku** (Bilibili's scrolling comments) from the video page or in full screen. Your own messages get a green outline. Colored danmaku can be turned off.
- **Native glass controls.** Full-screen controls stay clear of rounded corners and the Dynamic Island. Resolution and audio quality each have their own menu.
- **Fits every aspect ratio.** The player follows each video's real shape, vertical videos shrink as you swipe up, and playback position is remembered per video and per part.
- **Gestures** for brightness, full screen and volume, in three equal zones, with an option to reverse vertical swipes. Swipe horizontally to seek.
- **Playback speed, modes & library tools.** Adjustable playback speed, single-episode loop, auto-advance / pause on finish, paginated Watch Later, and multi-selection for Watch Later, history, and favorites.
- **Offline cache & DLNA casting.** Cache single videos, multi-part videos, or collections (with danmaku, subtitles, and chapters) for offline playback; cast online videos, cached videos, and live streams to DLNA receivers on your local network with live quality/audio switching and a persistent cast floating window.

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
- NeoBili does not download videos and does not try to get around paid, membership or regional restrictions.
- Releases have an ad-hoc signature and no Apple developer certificate. There is no App Store or TestFlight build.
- iPhone only for now. The user guide, architecture notes and release notes are in Chinese.

## Disclaimer

- NeoBili is an **unofficial** third-party client developed independently by an individual. It has no affiliation, partnership or authorization with Bilibili. "Bilibili", "哔哩哔哩" and related marks belong to their respective owners.
- NeoBili **does not host, re-upload or redistribute** any content. Videos, streams, comments and other content are requested directly from Bilibili's public services by your device, and their copyrights belong to the original creators.
- It offers **no** video downloading and **no** way around paid or membership restrictions. It runs **no servers** and collects no user data. Login credentials stay in your device's Keychain.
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
