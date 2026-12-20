# Third-party notices

## PiliPlus reference

NeoBili's implementation was researched against a pinned PiliPlus commit. No
PiliPlus source is compiled into, bundled with, or distributed in this
repository; see the upstream project at the pinned commit.

- Project: https://github.com/bggRGjQaUbCoE/PiliPlus
- Commit: [`32538c4d705c9f5c74747cd00bacdd061d4aed99`](https://github.com/bggRGjQaUbCoE/PiliPlus/tree/32538c4d705c9f5c74747cd00bacdd061d4aed99)
- License: GPL-3.0 ([LICENSE](https://github.com/bggRGjQaUbCoE/PiliPlus/blob/32538c4d705c9f5c74747cd00bacdd061d4aed99/LICENSE))
- Reference entry points: `references/README.md`.

## MeloX reference

NeoBili's README and project documentation structure referenced MeloX. No
MeloX source is compiled into, bundled with, or distributed in this repository.

- Project: https://github.com/youshen2/MeloX
- License: GPL-3.0

## MPVKit / libmpv

NeoBili links the `MPVKit` Swift Package product at version `1.0.0`.
The application uses the LGPL build and does not link `MPVKit-GPL`.

- Project: https://github.com/mpvkit/MPVKit
- License: LGPL-3.0
- Package manifest: https://github.com/mpvkit/MPVKit/blob/1.0.0/Package.swift
- Bundled license texts (also viewable in-app under **设置 → 关于 → 开源许可与致谢**):
  - `NeoBili/Resources/Licenses/LGPL-2.1.txt`
  - `NeoBili/Resources/Licenses/LGPL-3.txt`
  - `NeoBili/Resources/Licenses/GPL-3.txt`

MPVKit bundles `libmpv` and FFmpeg-related libraries under LGPL-2.1+ / LGPL-3.0.
Their respective license and attribution files are retained in the upstream
package and bundled with distributed application builds. Because NeoBili's
complete Xcode project and source code are publicly available under the MIT
License, end users can replace or modify the `MPVKit` Swift Package dependency
in `NeoBili.xcodeproj` and rebuild/relink the application from source.

## Source Han Serif (思源宋体)

宋体字体风格使用内置的 Source Han Serif CN（Regular、SemiBold）。

- Project: https://github.com/adobe-fonts/source-han-serif
- Copyright 2017-2022 Adobe, with Reserved Font Name 'Source'
- License: SIL Open Font License 1.1
- License text: `NeoBili/Resources/Fonts/SourceHanSerif-LICENSE.txt` (also viewable in-app under **设置 → 关于 → 开源许可与致谢**)
