# 开发与测试

## 迭代与审查

用可复现的操作描述预期结果。修复故障时，尽量在相同设备和条件下重走原触发路径。按[测试](#测试)选择验证方式，应用代码验证后按[真机与签名](#真机与签名)部署。

例如，修复连续切换视频时的画面错位，可从横屏视频切到竖屏视频再返回。检查切换过程中画面边界是否跳动，切换后标题、声音和画面是否属于同一视频。用录屏说明瞬时问题时，标出发生时间。若只验证了布局计算，交付时写明还需在设备上观察的动作。

## 分支与合并

- `develop` 用于日常开发和集成，普通 PR 的目标分支为 `develop`。
- `main` 保留稳定发布版本；发版时将测试通过的 `develop` 合入 `main`，再创建版本标签。
- 紧急修复等需要直接向 `main` 提 PR 的情况，先与维护者确认；合入后同步回 `develop`。

提交问题和 PR 的说明要求见根目录 [CONTRIBUTING.md](../CONTRIBUTING.md)。

## 环境

使用 Xcode 27.1 或更新版本（部署目标 iOS 26），安装 iOS Simulator runtime。打开 `NeoBili.xcodeproj`，
等待 Swift Package Manager 解析 MPVKit。修改工程配置时编辑 `project.yml`，运行 `xcodegen generate`
并提交生成工程。模拟器不需要个人签名配置。

## 测试

| 改动 | 完成时做什么 |
| --- | --- |
| 文档、发布说明 | 核对内容与链接。 |
| 脚本、工作流 | 用样例跑受影响的命令或检查工作流语法。 |
| 界面、手势 | 编译受影响的 target，交互和视觉效果交给实际体验验收。 |
| 业务逻辑、故障修复 | 跑相关测试类，例如 `bash scripts/simulator.sh test AccountSessionTests`。容易复发且已有测试覆盖不到时，补一个能复现问题的用例。 |
| 跨模块改动 | 选择覆盖实际风险的测试类，可在同一条 `test` 命令后列出多个类。 |

相关测试已经编译目标时即可交付体验。推送和打标签复用候选代码的验证结果；合并或后续修改改变行为时，只补验受影响部分。需要全套时可手动运行 `bash scripts/simulator.sh test`。

`bash scripts/simulator.sh run` 可构建并启动模拟器。需要选设备时用 `list` 查看，再设置 `NEOBILI_SIMULATOR_ID` 或 `NEOBILI_SIMULATOR_NAME`。测试结果在 `DerivedData/Validation/`。`⌘U` 使用 Regression 配置，隔离应用标识、凭据和默认网络请求。

## 工作流

只有涉及源码、工程配置、测试目录或检查工作流本身的 PR 才核对工程生成结果与模块导入。

| 工作流 | 位置 | 触发 | 结果 | 密钥 |
| --- | --- | --- | --- | --- |
| `Release` | Xcode Cloud | `v` 开头的标签、手动启动 | ad-hoc 签名的 IPA、SHA256SUMS.txt、GitHub Release 草稿 | `NEOBILI_RELEASE_TOKEN` |
| [`SideStore source`](../.github/workflows/sidestore.yml) | GitHub Actions | Release 公开、手动运行 | 上传软件源到 `n015.top`，写回 `sidestore/apps.json` | `NEOBILI_BLOG_KEY` |

`Release` 使用 Xcode 27.2、`NeoBili-Release` scheme、Build 动作（Any iOS Device）。

`Release` 使用 `v` 开头的 Tag Changes 和 Manual Start，关闭 Auto-cancel Builds。
只在该工作流的 Environment 中配置 secret `NEOBILI_RELEASE_TOKEN`：GitHub fine-grained
personal access token，仅选择 NeoBili 仓库并授予 Contents 的读写权限。不要配置成产品共享
变量。令牌到期后在 Release 的环境设置中更新。

[发布脚本](../ci_scripts/release.py)在编译前检查版本、标签对应提交、说明文件和草稿状态。
构建失败时停止上传。成功后复制 App、恢复仓库中的构建号、移除描述文件并做 ad-hoc 签名，
将 IPA 和校验和上传到未公开的 GitHub 草稿。重跑只替换相同提交草稿中的同名附件；
已公开版本和其他提交的草稿保留原样，并报告失败。

手动构建保存为独立的 `cloud-build-N` 预览草稿，保持未公开。正式版本使用 `vX.Y.Z`
标签草稿。Xcode Cloud 自定义脚本生成的 IPA 从 GitHub 草稿下载，原生构建产物从云端报告下载。

## 真机与签名

日常测试默认使用 Simulator。用户已授权每次完成代码改动和相关验证后，使用 Apple Development
证书构建 Debug、安装到其已配对的 iPhone 并启动，无需重复确认；部署前说明本次更新内容。
设备未连接、锁定或存在多个候选时报告阻碍，不擅自卸载应用或清除数据。
真机专项测试仍需明确授权。

普通 Debug 部署使用 `bash scripts/deploy-device.sh Debug`，
无参数也为 Debug；`Release --no-launch` 仅安装。多设备时指定 `NEOBILI_DEVICE`。

本地配置写入被忽略的 `signing/Local.xcconfig`，覆盖键为 `NEOBILI_BUNDLE_IDENTIFIER`、
`NEOBILI_DEVELOPMENT_TEAM`、`NEOBILI_CODE_SIGN_STYLE`、`NEOBILI_CODE_SIGN_IDENTITY`、
`NEOBILI_PROVISIONING_PROFILE`。覆盖使用 `[sdk=iphoneos*]`，避免改变正常模拟器的应用标识。
证书与描述文件留在本机，不把个人标识、迁移记录或凭据写入项目文档。

## 发布

1. 在 `develop` 更新 `project.yml` 中的版本和构建号，运行 `xcodegen generate`，提交生成结果和 `docs/releases/vX.Y.Z.md`。按[测试](#测试)确认候选改动已验证。
2. 将发布提交合入 `main`，在该提交创建并推送 `vX.Y.Z` 标签。Xcode Cloud 自动构建 IPA 和校验和，上传到 GitHub Release 草稿。
3. 核对草稿的版本说明和附件后公开。SideStore 工作流自动上传分发文件，并同步两个分支的清单。等待工作流成功即可；失败时可用已公开的标签重跑。

### 软件源上传失败时从本机补传

GitHub 到 `n015.top` 的上传可能超时（工作流每次限时 10 分钟，共三次），此时 `apps.json` 不会更新。
有服务器登录权限（SSH 别名 `blog`）的维护者可从本机补传。先确认该次工作流已结束或取消，避免同时写入。

1. 下载并校验安装包，用可续传方式传到服务器的临时位置：

   ```sh
   gh release download vX.Y.Z --dir DerivedData/Release
   (cd DerivedData/Release && shasum -a 256 -c SHA256SUMS.txt)
   rsync --partial DerivedData/Release/NeoBili-vX.Y.Z-unsigned.ipa blog:neobili.upload
   ```

2. 在服务器上用 `sha256sum` 核对临时文件，再交给部署密钥使用的同一接收脚本安装：

   ```sh
   ssh blog 'SSH_ORIGINAL_COMMAND="put-ipa vX.Y.Z" /usr/local/bin/neobili-sidestore-receive < neobili.upload && rm neobili.upload'
   ```

3. 在最新的 `main` 上生成软件源并上传。接收脚本会删除软件源不再引用的旧安装包。

   ```sh
   python3 scripts/sidestore_source.py --from-github --tag vX.Y.Z
   ssh blog 'SSH_ORIGINAL_COMMAND=put-json /usr/local/bin/neobili-sidestore-receive' < sidestore/apps.json
   ```

4. 将 `sidestore/apps.json` 提交到 `main` 并同步到 `develop`，核对线上版本号。图标有变化时
   以同样方式用 `put-icon` 上传。完成后不要重跑已取消的工作流。

分发构建不携带个人签名文件、采集材料或账号上下文。手动运行 Release 生成独立预览草稿，
不创建公开版本，也不更新软件源。具体命令和行为以
[`ci_scripts/release.py`](../ci_scripts/release.py) 与
[`.github/workflows/sidestore.yml`](../.github/workflows/sidestore.yml) 为准。

## 官方推荐请求对比

先录官方 App 的操作样本，按操作分别保存 `.flows`；原始抓包包含凭据，留在仓库外。
分组边界必须由实际手机操作确认，不能仅按 flush 或时间给旧样本补标签。
建议最少四组，固定同一账号，其余条件每次只改一项：

1. `cold`：彻底关闭官方 App 后打开首页，记录首次请求；随后下拉两次并翻两页，分别保存为 `pull`、`page`。
2. `watch_return`：打开一条视频，真实播放约 20 秒后返回首页再下拉；与直接返回/下拉比较。
3. `settings`：切换首页自动播放/静音/弹幕设置（以官方实际提供为准），每次切换后下拉；记录每个设置值，随后恢复。
4. `warm_network`：后台/前台一次并下拉；再切换 Wi-Fi/蜂窝并下拉。分别标记 warm、wifi、cellular。

不要求退出正常账号。`login_event` 的登录生命周期、广告与 ticket 过期可能仍无法在这四组中
确认；需要发生对应真实事件再补样本，不把缺失证据当成常量。地区头需要跨网络对比及字段格式
研究，屏幕尺寸/方向可补横竖屏样本。抓包用于校验已实现的真实观看上报；新增协议以明确用户授权为前提。验证时区分累计观看
时间和播放位置、播放 session 和 App 请求头会话；不得复制官方 token、ticket 或会话。设备编号默认使用自身编号；经设备所有者明确授权的本地 Debug 对照实验可通过启动环境注入官方编号，保存在独立实验设置中，可恢复自身编号，禁止硬编码或进入分发构建。
移动心跳成功仅代表接口接受，兴趣是否更新必须用真实播放后刷新进行验收。

设备编号可在“设置 → 高级 → 设备编号”填写并保存自己的 BUVID，重启后生效；留空则使用首次生成后保存的随机编号。普通构建不再提供系统派生/随机模式选择。自定义编号按 BUVID 隔离访客登记、fingerprint 和 ticket，登录凭据继续复用；清空后恢复原随机编号及其缓存。既有系统编号保留但不作为普通应用默认身份。私人官方编号不写入源码或分发包。
Regression 不自动启用实验，测试通过注入策略使用隔离存储。不要将实验宏加入正式 Release workflow。

```sh
python3 scripts/analyze-feed-capture.py --group cold=/private/cold.flows \
  --group pull=/private/pull.flows --group page=/private/page.flows \
  --output DerivedData/Validation/feed-differences.json
```

工具需要现有 `mitmdump`，只重放 `/x/v2/feed/index`，不联网请求。输出协议白名单字段，
账号、设备、票据、广告及未知字段只输出本次分析内的相同/不同编号和长度；不会输出 token、
Cookie 或原始值的持久化哈希。原始重放错误输出不转发。相同编号不能跨分析运行比较。
按操作看差异后，再区分固定版本配置、设置状态、账号设备、会话、网络及服务端动态值。
样本不变只是观察结果；只有明确协议/功能证据支持的固定配置才写死。
