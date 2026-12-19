# 设置开发

用户操作见 [使用手册](USAGE.md)，验证流程见 [开发与测试](DEVELOPMENT.md)。

## 分类

设置分类和显示顺序见 [SettingsCatalog.swift](../NeoBili/Features/Settings/SettingsCatalog.swift)。

内容过滤是筛选条件的统一入口，包括通用的画幅/时长，以及推荐专用的点赞率、播放量和关键词。推荐流页面管理推荐来源与短信授权。

日常 Debug 与 Release 构建停用卡顿监测。`PERFORMANCE_DEMO` 构建在「高级」提供卡顿诊断与推荐实验日志，用于按需采集。

新增目的地时同时更新 `SettingsDestination`、类别列表和 `SettingsView.destinationView`；目的地标识用于无障碍和测试，应保持稳定。

设置页以选项为主，说明性文字放入使用手册；需要立即处理的错误、授权状态和重新打开生效提示保留在页面中。

## 存储与接线

个人页导航栏的设置入口不依赖账号资料成功加载，访客、恢复中和资料失败均可打开。
推荐过滤页同时管理本地 `blockedMids` 的解除；它不自动同步服务端黑名单，界面明确区分
官方解除与本机过滤，保留其他筛选偏好。
默认值、存储键、合法范围放在对应设置类型中；页面通过 `@AppStorage`、环境或共享模型
消费。持久化键保持兼容，新增设置应有缺失值默认和边界处理，不通过重置全局偏好迁移。

应用的简体中文文案和英文翻译共用一个字符串目录。其中，部分 Domain 解码错误提示和反馈组件的预览按钮文案采用手动管理。[Localizable.xcstrings](../NeoBili/Resources/Localizable.xcstrings)

可注入 UserDefaults 的模型测试应使用独立 suite 并清理该 suite；窗口测试中依赖
`UserDefaults.standard` / `@AppStorage` 的部分由 Regression 应用沙盒隔离。

## 播放与小窗偏好

「详情页直接播放」由 `DetailPlaybackSettings` 管理，使用 `neobili.detailAutoPlay`，默认开启。`NowPlayingStore` 每次
打开新视频（包括相关视频、合集及历史返回）时读取偏好；关闭后等待用户点击播放键。
未开始播放时切换分 P 只更新待播放分段，播放后切换仍直接播放。滚动经过卡片时关闭播放地址预取。

「应用内小窗」与「切出应用自动画中画」由 `PlaybackWindowSettings` 管理，分别保存到
`neobili.miniPlayerEnabled`（复用既有键名）与 `neobili.autoBackgroundPiPEnabled`，两者均默认开启，由
`PiPPolicy`、`FloatingMiniPlayerWindowController` 与 `SystemPiPCoordinator` 消费。应用内悬浮小窗的停靠边缘、
垂直停靠比例与尺寸档位由 `FloatingMiniPlayerPositionStore` 分别持久化到 `neobili.floatingMiniPlayerEdge`
（首次升级兼容读取旧 `neobili.floatingMiniPlayerCorner`）、`neobili.floatingMiniPlayerVerticalRatio`（`0...1`）与
`neobili.floatingMiniPlayerSize`（`standard` / `large`）。

播放器控制栏与投屏控制层共享的播放模式由 `PlaybackModeSettings` 与 `PlaybackModePreferences` 管理：
`neobili.playback.loopEnabled` 控制「洗脑循环」（默认关闭），`neobili.playback.autoAdvanceEnabled` 控制
「自动切集／自动连播」与「播完暂停」（默认开启）。

## 列表动效与交互

视频卡片以 `VideoCardAnimationSource.supportedPhases` 决定淡入与淡出。推荐、直播、收藏、历史和稍后再看支持两个阶段，搜索支持进入，空间支持刷新时退出。相关视频和合集使用原生交互。关注刷新时旧动态淡出，新列表整列淡入；底部标签切换时新页面淡入。

`RemovalFill` 在删除或撤销插回时用 0.3 秒补位，分页追加、刷新与整表替换直接更新。系统开启「减弱动态效果」时，页面切换、卡片、动态刷新和删除补位都直接呈现结果。

短距离下拉刷新使用 `HomeRefreshSettings.defaultDistance`（40 pt）。左缘防误触使用 `LeftEdgeTapDeadZone.defaultWidth`（30 pt）。

## 显示与导航

`AppTheme` 提供两排四列的八种主题色，未知 ID 使用樱花粉与主图标。根视图与全部独立模态页（含全屏图片查看器、系统分享面板与个人页）通过 `.appTextSize()` 跟随系统字号，上限为 `.xxxLarge`，并同步主题色、字体风格与系统减弱动态效果。语言由 `AppLanguage` 在启动时确定，
修改后重新打开生效；新增界面文字同步维护 String Catalog。
标签顺序、隐藏与启动页由 `MainTabSettings` 约束，包含默认显示的「缓存」页。主页面标题没有设置项：推荐、搜索、资料库、关注、直播
均通过 `rootPageChrome` 使用原生 `inlineLarge` 标题，iOS 27 起启用随滚动收起；右上角圆形玻璃头像通过根视图 `mineSheetHost` 以原生 zoom 转场展开全屏「我的」页（二级服务与设置在栈内推入），呈现状态由壳层 `isMinePresented` 单向广播给视频页宿主、悬浮小窗层级桥接与首页曝光，不写入 `NowPlayingStore`。
字体风格由 `AppFontStyle` 管理，选项为默认字体和宋体，保存到 `neobili.fontStyle`，启动时确定，
改动后重新打开生效。宋体使用内置的思源宋体（SIL OFL，Regular 与 SemiBold 两个字重，中等及以下用
Regular，半粗及以上用 SemiBold），同一套字形覆盖拉丁字母与简体汉字，不依赖系统的中文回退。新代码用
`Font.app(_:weight:)`、`AppFont.uiFont` 与 `AppFont.preferred` 取字体，不直接使用系统文字样式；图标符号和
弹幕保留系统字体。
播放器竖滑区从左到右三等分为亮度、全屏、音量。「播放与画质」的「反转上下滑」保存到 `PlayerGestureSettings.reverseKey`。横屏全屏控件跟随左右安全区，其他模式使用内嵌边距，两组值由 `PlayerChromeSettings.defaults(for:)` 提供。

## 推荐来源

“推荐流 → 推荐来源”提供移动端、网页、混合三种模式，保存后完全退出并重新打开应用生效。
`neobili.rcmd.source` 保存 `app` / `web` / `merged`；缺失或无效时沿用旧
`neobili.rcmd.useApp`（未设置则移动端）。启动时固定来源，设置变化不会触发当前首页刷新。

网页模式采用 BiliPai 的 `fresh_type=3`、毫秒时间戳 `feed_version` 和 `y_num`；混合模式的
网页分支使用 `V8` / `fresh_type=4`。混合模式并行获取两路、移动端优先交错、按视频标识去重，
两路分别推进分页；单路网络失败保留成功结果并在下次分页重试失败位置，两路结束才停止。
已登录但缺少 App 凭据时，移动端和混合模式提示授权，不自动改成匿名请求。
移动端使用统一的 iPhone 国际版身份、签名及服务器游标，详见[账号与请求边界](architecture/accounts.md)。
网页与混合模式在该账号体系中选择各自的推荐入口。
参考 [BiliPai 推荐实现](https://github.com/jay3-yy/BiliPai/blob/fba155c985dcf9ba2d4d354ad976f3e89a9f035f/app/src/main/java/com/android/purebilibili/data/repository/VideoRepository.kt)。

刷新时新推荐在前，与旧卡片按视频标识去重。保留旧卡片时，在两批之间插入「上次看到这里」。旧列表超过 200 条时最多保留前 50 条。

## 设备编号

首次进入显示推荐影响与自有 BUVID 导入提示，确认后通过 `neobili.deviceIdentity.introductionSeen` 持久化，不因重新打开页面或修改编号再次弹出。

高级 → 设备编号提供 BUVID 输入与保存。`neobili.appBuvid.custom` 保存用户填写的编号，去除首尾空白并校验 16–128 位 ASCII 字母、数字或连字符；空值使用首次生成后固定保存的随机编号。旧 system/random 偏好不再决定普通应用身份，既有原编号和随机编号缓存保留。进程启动时固定选择，保存后重新打开生效。不同自定义编号的访客登记、fingerprint 和 ticket 按编号隔离，账号登录凭据共用；不混用旧设备回执。
