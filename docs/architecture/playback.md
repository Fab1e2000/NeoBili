# 播放与观看记录

[架构总览](../ARCHITECTURE.md)

## 离线缓存与播放

`OfflineCacheService` 提供缓存命令、状态流和本地播放描述。Data 的
`OfflineCacheRepository` 持有任务与原子 JSON 清单，音视频、弹幕、字幕和封面保存到
Application Support 的独立目录，排除系统备份。后台传输使用固定标识的 Wi-Fi 和蜂窝
会话；资源任务的尝试标识、恢复信息与暂停原因持久化，启动时与系统任务重新关联。
AppDelegate 在后台事件及持久化处理完成后结束系统回调。账号变更暂停未完成任务。
仓库最多提交 8 个未完成资源传输，并发准备上限为 3 个条目。在线点播或直播正在取流
或播放时，收紧为 2 个传输和 1 个准备任务；已有任务继续执行，空出的名额按当前上限
分配。下载进度与已缓存条目独立观察，进度更新不会重新分组缓存库或刷新离线选集。

每个 `bvid + cid` 只有一个已完成版本。全部资源通过验证才发布为已缓存，失败保留在任务
列表。画质替换先保存新版本，再切换清单；旧文件在本地播放租约结束后清理。取消与删除
只清理相应任务和资源。辅助资源的无内容响应和获取失败分别处理：`OfflineCachePreparation`
为字幕资源去重稳定标识并跳过无效地址，`OfflineCacheRepository` 刷新清单时对重复资源 ID
优先保留已完成项；`BackgroundCacheTransport`（`OfflineCacheTransport`）请求
`Accept-Encoding: identity`，对非 `identity` 压缩响应跳过未解压字节长度误判，并按 0.15 秒节流进度回调。

`NowPlayingStore` 区分在线和离线入口。同一 BV 从另一个入口打开时重新建立对应来源，
离线入口直接创建播放器，不创建详情、评论和推荐模型。`PlayerViewModel` 的本地来源中，
单段非 DASH/非 `.m4s` 文件直接由 `AVPlayerItem(url:)` 打开，多段合并流由 `AVMutableComposition`
顺序拼接，离线 DASH（双轨或单轨 `.m4s`）经 `LocalPlaybackProxyServer` 按 `sidx` 零转码封装为本地 HLS v7 fMP4 播放列表；弹幕和字幕来自本地文件。
离线模式关闭在线画质切换、预览图和观看上报，字幕时间轴由独立视图跟随播放位置。
有序字幕轨在载入时建立结束时间索引，播放或拖动时从仍可能显示的字幕开始查找，保留重叠字幕的原有顺序。
离线进度与在线记录分开保存，离线播放同样遵守全局播放模式（洗脑循环重播当前集，多 P 缓存支持自动切集并在末集暂停；在悬浮小窗态自动切集或连播保持小窗态，不误展开播放页）。在线与本地播放共用 `VideoPage`、
原生简介列表和选集面板；本地模式填入缓存信息，播放器控件、全屏和滚动收起行为保持一致。

Regression 使用注入的下载传输和临时存储（`Config/Regression.xctestplan`），不创建后台网络会话，并通过 `OfflinePlaybackTests` 等回归套件覆盖离线播放与重入状态流。


打开视频时，`NowPlayingStore` 每次从 `DetailPlaybackSettings` 读取自动播放偏好。
开启时创建 `PlayerViewModel` 并加载播放地址；关闭时先加载详情及相关内容，待视频页
触发播放（调用 `requestPlayback()`）后才创建播放器。播放请求早于 CID 到达时会等待详情补齐。

简介与评论共用一个常驻的横向分页器。外层 `VideoScrollCanvas` 用无滚动轴的 `ScrollView` 将固定高度的画布对齐到可见区域底部，让分页内容直接继承页面环境。
播放器折叠时，视口逐步露出画布，列表维持按播放器最低高度预留的尺寸。裁切区域外的触摸交给播放器。
每页为播放器预留固定顶部空间，原生滚动偏移同时包含播放器位移和阅读位置。当前页的
UIScrollView 负责拖动及惯性，移除偏移锁定与手工减速时钟；横向分页移动时不调整共享
播放器。切页和外部展开操作按保存的阅读位置映射偏移，相同坐标不重复写入，以保留惯性。
顶部回弹不被布局同步拉回；简介异步内容尺寸变化时更新短列表补白。详情错误提示占用的
高度计入画布尺寸，评论加载占位与已加载列表使用相同的顶部预留。评论的顶部预留放在
滚动内容内部，不使用顶部 scroll content margin，避免它额外裁切暂停收缩后已露出的首条评论。
圆角、画幅与暂停后的染色继续由原有布局规则控制。竖屏从展开尺寸到紧凑尺寸（含端点）
保留正常播放器交互，切换播放／暂停也保留当前尺寸；只有暂停后继续向控制栏收缩、染色进度大于零时，整块区域才由展开
按钮接管触摸。展开覆盖层直接依据染色进度决定命中，不再接受泛化的“已收缩”标记。

播放器画面由点击、长按和拖动识别器仲裁。参考 [PiliPlus 手势实现](https://github.com/bggRGjQaUbCoE/PiliPlus/blob/56ad46af49283623a80dc860214897d0e21dd83c/lib/plugin/pl_player/view/view.dart#L1189) 的第二次按下即响应双击及默认
300 毫秒长按：双击切换播放状态，单击采用 180 毫秒判定窗口后显隐控件，淡入为 80 毫秒。
移动、取消、离开视图时清除待定点击，避免拖动或长按后再误弹控件。长按 0.3 秒在播放中临时
切换至 2×，并与拖动、点击互斥。松手、取消、离开前台、切换全屏或播放器实例时恢复原倍率；
暂停和停止也在模型层恢复，避免临时倍速留到后续播放。

进度预览按时间标记二分定位缩略图。已经有序的标记复用解码数组，乱序标记只在解码时整理一次。
预览图集就绪后由独立视图按播放位置预热图集，控件隐藏时仍有效。横滑进度手势在判定方向后
读取一次起始位置和时长，后续播放时钟更新不重新配置原生手势识别器。

视频与直播的系统媒体会话通过 `SystemNowPlayingCenter` 统一管理自动锁屏与锁屏信息：App 在前台且
当前会话播放时，`PlaybackIdleTimer` 禁用系统自动变暗与锁屏；暂停、播放结束、关闭或替换
会话、App 失去前台活动状态时恢复。返回前台后按当前播放状态重新应用，小窗持续播放同样
保持屏幕常亮。旧会话的迟到事件不能影响当前会话；播放中锁屏按 `playbackRate` 外推进度，
实测位置与推演值偏差 `>= 1.5s`（如续播/空降或缓冲卡顿）时立即补发校准，缓冲期间系统媒体速率置 0。

## 原生 AVPlayer 链路与本地播放代理

`MPVPlayerSession` 与 `MPVMetalViewController`（沿用原有接口类名）底层使用苹果原生 `AVPlayer` + `AVPlayerLayer`（启用 `audiovisualBackgroundPlaybackPolicy = .continuesIfPossible`），页内播放、应用内悬浮小窗与系统画中画共用同一个 `AVPlayerLayer`，形态切换不重建解码器。`openGeneration` 与 `seekGeneration` 隔离切源与连续拖动回调，避免旧回调污染当前进度；带非零起播点（断点续播或空降时间）时先暂停并等待 `AVPlayerItem` 进入 `.readyToPlay` 后再执行零容差定位，首帧与定位确认后按播放意图起播。

在线与离线受限媒体经 `LocalPlaybackProxyServer`（`127.0.0.1` 回环 `NWListener` actor）按需代理：
- 分离的 DASH `.m4s`（在线与离线）由 `MP4SegmentIndexParser` 解析 `sidx` 分片索引，零转码生成 HLS v7 fMP4 播放列表（`master.m3u8` / `video.m3u8` / `audio.m3u8`），并在 init 分片按需将 `hev1` 原地修补为 `hvc1` 以兼容苹果硬件解码；极少数不含 `sidx` 的双轨流回退到 `DASHCastRemuxer`（基于 `MPVKit` 内置 `Libavformat`）实时 chunked fMP4 混流。
- 直播 `.m3u8`（含 `#EXT-X-MAP` 与 `#EXT-X-KEY`）重写分片 URI 经本地代理透传 `Referer` / `User-Agent`；单轨在线 MP4 透传 HTTP Range。上游响应头发出后断流直接中止连接，不向二进制流写入 HTTP 错误文本。
- 应用退后台后 `LocalPlaybackProxyServer` 标记复核监听套接字：空闲时重建监听，有活跃路由时经 `HEAD /health` 回环探活，失效则自动重建；`MPVMetalViewController` 检测到回环连接错误时重置监听并按当前进度单次重试。`PlayerViewModel` 在预读/起播阶段按 `openCandidateWithFallback` 依次尝试备用 CDN 线路；`LiveStreamStartupPolicy` 优先选择 HLS（`avc` 与 `fmp4` 优先），最多保留 4 路候选线路（含首路）。

正式播放通过 `Platform/Media` 的 `PlaybackAudioSession` 按 `.playback` / `.moviePlayback` 串行获取和释放 `AVAudioSession`：有声 `MPVPlayerSession` 的打开/播放请求持有音频焦点，启动应用、构造播放器和首页静音预览（`silentPreview = true` 时直接置 `player.isMuted = true`）不激活系统音频会话。暂停、自然结束、失败或关闭释放所有权；最后一个有声所有者退出时通知其他音频应用可恢复，释放失败有一次有界重试。锁屏或未处于系统画中画而切到后台时，`MPVMetalViewController` 断开 `playerLayer.player` 以维持后台纯音频播放，回到前台或系统画中画期间恢复绑定。

## 应用内悬浮小窗与系统画中画

`PiPPolicy` 统一定义应用内浮窗与应用外系统画中画的边界规则：
- 应用内退出播放页由 `PlaybackWindowSettings` 的「应用内小窗」开关决定（仅播放中触发；投屏态不受该开关限制）。
- 切出应用由「切出应用自动画中画」开关决定（在视频/直播页或应用内浮窗播放中、非投屏且在应用内可见时开启 `canStartPictureInPictureAutomaticallyFromInline`，直播额外设置 `requiresLinearPlayback = true`）。
- 系统画中画停止时由 `PiPPolicy.systemPiPCloseAction` 判定语义：主动恢复、程序停止、锁屏（结合 `isProtectedDataAvailable` 延迟兜底）或 `AVPlayer` 仍处于播放/缓冲态时返回 `.none` 保留后台听声，仅用户手动关闭画中画时返回 `.closeMediaSession`。

应用内悬浮小窗由 `FloatingMiniPlayerWindowController`（`FloatingMiniPlayerHost.swift`）在主 `UIWindow` 最顶层挂载单一触摸穿透层，通过监听 `window.layer.sublayers` 在系统弹层出现时自动置顶。卡片位置、原生 `UIPanGestureRecognizer` 拖拽、左右边缘吸附与自由纵向比例（`FloatingMiniPlayerPositionStore` / `FloatingMiniPlayerLayout`）、双档尺寸（`standard` / `large`）、键盘自动避让和显式 `shadowPath` 全部在 UIKit 层驱动，拖动期间零 SwiftUI 重建。`FloatingMiniPlayerView` 负责纯净播放展示、单击呼出控件与双击切尺寸；应用外画中画激活期间保持挂载仅视觉隐藏，避免 `AVPlayerLayer` 脱离窗口导致系统画中画中断。

`SystemPiPCoordinator` 专职应用外系统画中画：为当前 `MPVPlayerSession.playerLayer` 创建 `AVPictureInPictureController`，切回前台自动平滑收回原界面，点击画中画恢复按钮调用 `NowPlayingStore.expandFromMiniPlayer()`。`RootView` 将 `FloatingMiniPlayerHostAnchor` 与 `SystemPiPStateBridge` 放在 `.videoPagePresenter(...)` 之外，确保推入视频页摘除底层视图树时仍持续同步状态。

旋转请求和方向锁在主线程更新；系统错误回调仅记录日志，不继承主线程隔离，也不回滚
较新的方向请求，以兼容系统从其他队列交付错误的情况。

详情加载由播放会话持有；首次失败可就地重试，成功后补建依赖详情的播放器、评论及附加
信息，旧会话结果不得回填新视频。`VideoDetailViewModel` 的互动写操作按冲突集（如点赞/点踩与三连互斥，点赞与投币/收藏互不阻塞）分别防重，避免快速连续操作被吞；挂起恢复或取消后通过独立任务引用补拉标签与互动关系。相关视频、合集及评论视频跳转的返回栈保存当时实际
`activeCid`，返回恢复离开前的分 P。直播重连/画质取流由 `LivePlayerModel` 持有，页面收起到小窗不
取消取流；显式关闭或新取流请求取消旧任务，通过 `isRoundPlay`（`isOffline && liveStatus == 2`）区分轮播与未开播，暂停及切线路时及时取消超时任务避免死循环。定时休眠在重试取流期间到期也记录暂停意图，
迟到地址不能重新自动开播。关闭/换片取消弹幕下载及待解析任务，迟到结果不能复活控制器。直播 SC 历史迟到时不恢复已删除或手动关闭的条目。

分 P 与合集选集面板保留原生半屏／全屏档位，整个 sheet 使用随深浅色切换的不透明分组背景，
避免半屏默认玻璃材质持续采样正在播放的画面。只给列表设置背景不会替换 sheet 的呈现背景。
打开、展开或关闭选集面板不暂停播放、不切换视频输出，也不重建播放器；选集操作仍走原有路由。

点开新视频时，详情与相关推荐独立请求，已知 CID 且允许自动播放时立即取流；已知 aid 时首批评论、标签与互动状态也可直接请求。详情补齐 mid 后独立发布 UP 主名片。首次进入简介时，视频画面按入口锁定画幅参与原生 Zoom，下方内容区保持干净留白。UIKit 通知转场完成后释放画幅锁定并挂载滚动容器，待详情及并发标签/互动状态就绪（或超过短宽限期）后一次性整体淡入，相关视频如晚到则单独淡入。合集、分 P、缓存和收藏夹共用一个面板入口，按点击时的选择创建内容。评论集合首次进入横向视口或被选中时挂载。

## 多层导航、Zoom 转场与站内链接路由

`VideoPagePresenter.swift`（`VideoZoomNavigationHost` / `VideoZoomNavigationController` / `VideoZoomNavigationCoordinator`）通过无导航栏 `UINavigationController` 栈以原生 `.zoom` 转场推入点播或直播页，支持取消回弹与中途打断，并通过 `interactiveDismissShouldBegin`（`VideoZoomDismissPolicy`）精确划分视频区与内容区。独立弹层（如动态详情、空间页、搜索弹层）通过 `modalVideoPagePresenter()` 挂接独立缩放宿主，并在生命周期内注册/注销呈现权。

`NowPlayingStore` 维护多层挂起栈（`SuspendedVideoLayer` / `VideoLayerDescriptor`）：当活跃视频页内推入 UP 主主页等子页面（`layersWithSubpage`）或存在上层独立模态宿主时，再打开新视频或直播会挂起当前底层视频页（保存进度、滚动位置、返回栈与页面模型并释放解码器，超过 8 层时裁剪更深层的详情与评论模型缓存）。子页面返回或上层模态宿主注销（`unregisterModalVideoPresenter`）后，调用 `restoreSuspendedLayerIfNeeded` 还原状态、按需补拉详情/相关/评论并自动续播。自动连播不会清空当前视频页内已打开的 UP 主主页导航栈。

列表卡片通过 `videoTransitionSource` 向当前宿主的 `VideoZoomSourceRegistry` 登记真实缩放容器（首页复用 `PersistentFeedHostingCell`，其他纯 SwiftUI 页面由 `VideoZoomSourceCardContainer` 包裹）。从小窗展开时将 zoom 起点迁移至与浮窗几何同步的 `miniPlayerZoomAnchorView`；退出播放页始终 zoom 回原卡片，确认进入应用内小窗时在视觉落位节点（交互 0.13 秒 / 程序 0.18 秒）提前触发 `finishDismissal()` 交接小窗。

全应用 B 站站内链接由 `CommentLinks` 统一解析为 `BiliLinkDestination`（视频含分 P 与起播时间、空间、直播间、动态、搜索），由 `CommentLinkHost` 拦截 `openURL` 分发；短链（`b23.tv`、`bili2233.cn`、`acg.tv`、`b22.top`）经 `LinkService`（`LiveLinkService.swift`）最多 5 跳仅捕获重定向目标后再路由。站内搜索链接与视频页标签点击统一经 `SearchTabNavigation` 收起「我的」及视频层并切换至搜索页（无根导航上下文时回退到内置搜索弹层）。

详情与播放地址经过 `VideoPreparationCache`。缓存按登录
会话去重，取消按请求所有者处理，避免旧页面关闭误取消刚重新打开的视频。滚动经过卡片时关闭播放地址预取。

本地续播与服务端观看记录分离。`PlaybackProgressStore` 初始化时检查是否需迁移旧数据。
已有索引在首次使用时读取，并按视频和分 P 载入单条记录。超过容量时读取其余记录的更新时间并淘汰最旧记录。
`PlaybackWatchProgress` 只认可首帧后、播放中且非缓冲
的连续推进；拖动目标和未播放的续播位置不能作为观看证据。首次累计真实观看 5 秒、
随后每 15 秒同步历史，暂停/退出补已确认进度。移动观看心跳独立：确认真实推进后发送
全零开始记录，停止或实际播完发送累计结束记录；暂停、后台返回和换源不额外发送移动心跳。
完成标记要求片尾真实推进。同账号会话、视频和分 P 共用串行发送队列，只合并同一播放
会话的相邻历史快照，保留开始/结束边界，快速退出不会吞掉开始记录。
有 App 凭据且已知 aid 时发送 `/x/report/heartbeat/mobile` 并独立同步
`/x/v2/history/report`，不再同时发送网页心跳；仅 Cookie 或尚无 aid 时保留网页历史同步。
移动心跳的 `played_time` 按真实推进的单调时钟累计，`actual_played_time` 按每段倍率独立累计；
当前位置和最大已观看位置分别传递，暂停独立计时，续播/拖动不增加观看时间。每次播放器实例生成自己的 32 位播放
session/sessionID；开始移动心跳的 start_ts 为 0，串行发送器读取成功响应 data.ts，
只写回对应播放 session 的后续移动心跳；独立历史仍使用本地播放开始时间。请求头的 8 位 App 会话由 DeviceIdentity 管理，与推荐共用，启动或换登录
会话时更新。设备 buvid 持久化，换号不冒充新设备。
App 推荐卡片的 track_id/report_flow_data 原样保留，只有实际点卡片才随路由进入心跳；
来源由首页、历史、相关视频、搜索入口指定。首页、搜索、历史分别使用已验证的 from=7/3/64 和对应 from_spmid；
相关视频保留既有映射，其他未确认入口不猜值。换登录会话后丢弃旧卡片的追踪值。
相关视频使用官方 iPhone 的 gRPC `ViewUnite/View`，到达列表末尾时以响应中的不透明游标请求
`RelatesFeed`：详情响应缺少相关模块时，单独请求一次 `RelatesFeed` 首批；明确返回空模块时不额外请求。不退回缺少追踪信息的网页相关接口。相关列表区分空结果与请求失败，失败显示原因并支持手动重试；翻页失败保留已有卡片和游标，停止由滚动触发的自动重试。返回的 `track_id`、`report_flow_data`
随真实点击进入播放，上报绑定返回卡片时的登录会话。视频页请求使用独立的 32 位页面
session，与观看心跳的播放 session 分开；暂停续播保留播放会话，重新进入或播完重播重建。
换账号后丢弃迟到页面及旧追踪信息。历史同步补充实际时长、当前设备时间和
已确认的普通 UGC 参数。未确认的播放模式、网络分类及广告身份参数保持待验证。
`AppWatchProtocol` 将已测量的观看事实编码为移动心跳及历史表单；`BiliAPI+History`
负责选择通道、开始/结束/检查点顺序和独立历史同步，播放器只负责真实观看与生命周期。

首页 App 视频卡的实际 Button 点击发送 `tm.recommend.main-card.0.click`，将服务端原始
param/track_id、卡片类型及已有附加字段放入 Protobuf，使用 RecordIO + gzip 上传到
`dataflow.biliapi.com/log/pbmobile/unrealtime?ios`。网页卡、其他入口、卡片解析和预载不发送该事件。
`RecommendationClickReporter` 在事件创建时保存账号、设备、8 位请求会话和独立的 8 位
启动会话快照；后台返回保留编号，进程重启新建。队列最多 100 条/24 小时，仅确定连接未建立
的失败保留补发；超时或业务拒绝不重试，以免重复计算点击。重启补发保留原事件快照，上传头
使用当前会话。不同账号及旧登录代际的记录丢弃，登录代际在本地持久化、不发送到服务器；
同账号重登后再重启也不能补发旧记录。这是账号切换尚未采样时的隔离策略。
队列不保存 token/Cookie/ticket，Regression 使用内存队列及隔离网络。
`RecommendationClick` 保留原来的可持久化事件结构，`AppBehaviorEncoder` 独立负责
事件 Protobuf、RecordIO 和 gzip 编码，队列继续负责身份隔离、持久化和补发。
日志设备指纹已核对与 fingerprint 返回的 bili_deviceId 相同；现在只采用自身登记成功的回执，
没有回执及其他未知基础字段继续缺省。当前请求身份统一由 `AppClientIdentity` 的国际版配置提供。当前不发送尚未解码的 click/ios 或广告 PlayPause。
首页列表根据实际视口采集 show/duration，只有前台选中的、未被播放页或弹窗遮住的首页才计时；
按卡片与有效视口的相交面积计算可见比例，门槛由响应 config 和 `RecommendationExposurePolicy` 默认值决定。
离屏、刷新替换及页面/后台切换结算时段，
首次展示去重，重新可见另记时长。编号从过滤前原始数组保留：show 使用下标+1，duration 使用下标+2。
曝光使用 realtime，播放器开始/暂停/恢复/结束使用 unrealtime，均显式编码 eventCategory。
播放器日志在真实播放器首帧且播放时开始，即使很快暂停退出也配对结束；
计入观看量的移动心跳仍要求连续真实进度，二者不能混为同一个触发条件。
播放器字段 17 保存本视频、毫秒位置、来源和自身播放 session；起播携带推荐原始 track_id。
点击及新增行为共享持久化的本地事件序号；已保存点击重放保留原序号。
`AppBehaviorReporter` 在生产环境使用 `Application Support/BehaviorQueue/pending.json`，
后台检查点与发送准备时落盘。恢复时按账号代际、BUVID、时间及会话过滤，最多保留 100 项、
24 小时和约 512 KiB 的估算内容；Regression 使用内存队列。即时事件合并等待 0.25 秒，
其他事件等待 3 秒，每批最多 20 项。发送前先持久移除，只恢复明确发生在连接建立前的失败；
失败冷却 60 秒，由后续事件或前台激活继续处理。播放历史发送器仍使用独立的内存队列。


## 无独立音轨的视频

播放接口可能返回 `dash.audio: null`。解码时将缺失或 `null` 音轨视为空列表；结构错误的音轨仍报告解析失败。DASH 视频没有独立音轨时，`LocalPlaybackProxyServer` 仅生成视频 HLS 媒体播放列表（不挂载音频组）直接播放视频流。播放源单独保存是否为 DASH，画质和画幅从实际视频轨道读取，不能通过 `audio == nil` 推断它是合并流。该规则也适用于没有独立音轨的竖屏视频。

## 播放依赖组装

`PlaybackDependencies` 持有当前播放图的服务、详情与播放地址缓存、观看进度、点赞差量和系统媒体契约。
生产实例由 `App/ApplicationServices+Live.swift` 组装；`NowPlayingStore` 将同一图传给视频播放器、
直播播放器、详情和评论模型。加载、失效与取消使用同一个准备缓存，避免跨实例取消失效。
测试可注入独立偏好域、缓存和 `SystemMediaControlling`，无需清理共享观看进度或写入系统媒体中心。

系统媒体适配器通过 `SystemMediaOutput` 写入系统、注册远程命令，并接收独立的通知中心、
自动锁定策略和封面 loader。生产图保持唯一实例；测试不注册真实远程命令或恢复 UIApplication 全局状态。
实例销毁时解除通知与命令注册，取消封面任务。

观看上报注册表由播放依赖图持有；预览与详情复用同一生产注册表，按账号会话、视频和分 P
复用弱引用 writer，保持旧请求结束后再发送新进度的顺序。测试创建独立注册表，队列合并和边界语义不变。

列表卡片与相关推荐通过 `videoPreparation` 环境取得预取缓存。根页面和详情页将 NowPlayingStore 所属缓存传给子视图，UIKit 协调器保留同一环境快照。

音频会话协调器位于 `Platform/Media`；播放器控件直接使用 Domain 的 `PlayerChromeSettings.defaults(for:)`。横屏全屏按安全区确定左右边距，竖屏和内嵌控件使用内嵌布局。

图片的 `BiliImagePipeline` 在 App 组装，统一持有位图缓存、解码限流和预取限流；列表、SwiftUI 图片和 UIKit 卡片通过环境传递同一实例。评论表情仓库也可通过环境替换，测试使用独立缓存与通知中心，不清理生产共享缓存。

`PlayerViewModel` 将一次性休眠等待和菜单状态交给 `PlaybackSleepTimer`，到期仍由播放器清理状态并暂停。`NowPlayingStore` 使用 `PlaybackNavigationHistory` 在跳转时冻结实际分 P，播放、加载与页面呈现任务仍由原模型持有。

视频详情原生列表的行由 `VideoDescriptionComponents` 组装，保留稳定标识、版本键和间距；页面持有导航绑定与播放交互。弹幕发送经详情模型所注入的 CommentService 转发当前分 P 和播放位置。

播放值与服务契约由 `NeoBiliDomain` 编译，网络适配器由 `NeoBiliData` 提供；播放器协调与原生 `AVPlayer` 平台会话（`MPVPlayerSession` / `MPVMetalViewController` / `LocalPlaybackProxyServer`）仍属于 App target。生产依赖由 App 组装，播放模型通过注入的契约调用。

`PlaybackReportingCoordinator` 持有观看累计、心跳与播放行为的开始/结束去重状态，以及对应发送器。Player 在原事件顺序中传入即时值快照；协作者不持有 Player、渲染会话或额外任务。退出、析构和 EOF 各自保留已有的上报边界，本地续播保存仍由 Player 管理。

## DLNA 投屏

`CastService` 契约和设备/状态值属于 `NeoBiliDomain`，`CastSessionModel` 在 `Application/Casting` 中统一管理设备发现、持久投屏模式与进度轮询，通过 `castSession` 环境值向在线点播、离线缓存、直播页面与应用内悬浮小窗提供同一会话状态。`Platform/Casting` 提供纯 Swift 实现的 SSDP 发现（含同网段单播兜底）、UPnP SOAP 控制（`DLNAXMLCodec` / `UPnPControlClient`）、基于 `MPVKit` 内置 `Libavformat` 的实时无损 DASH 混流器（`DASHCastRemuxer`）、本地 HTTP Range/Chunked 代理（`LocalMediaProxyServer`）和离线双轨硬链接无损封装（`OfflineCastMuxer`）。在线点播优先获取完整 DASH 音视频轨并经 `DASHCastRemuxer` 实时封装为 Fragmented MP4 流式投屏（无 DASH 时回退合并 MP4），支持全部高画质与独立音质热切换及服务端时间偏移 Seek；直播优先选择 HLS 并由本地代理重写分片 URI 以透传防盗链请求头；离线缓存直接经本地代理分块输出。投屏模式开启后离开播放页保持连接，点播新内容时自动切换投屏目标并暂停本地内核，退出投屏时同步进度回本地续播。

`LocalMediaProxyServer` 在监听失效（`.failed` / `.cancelled`）时自动清理旧监听器并在下次投屏重新绑定端口。`CastSessionModel` 的进度轮询中，服务端时间偏移流等待新位置稳定后再叠加偏移防止切源或 Seek 初期进度跳变；对 `.stopped` 状态结合已观察播放与临近片尾阈值判断，避免误判播完；连续 3 次轮询失败进入断连错误态，支持 `retryCurrentMedia()` 从当前进度重连。设备发现独立跟踪当前搜索。重开设备选择页或发起新搜索时，当前搜索负责更新发现结果、错误和搜索指示状态。

## 弹幕渲染预算

弹幕继续使用独立图层，不经 SwiftUI 逐帧重建。新位图在主线程同步绘制前先检查轨道追及冲突；
普通状态每 1/60 秒最多生成 4 张新位图，低电量或 serious/critical 热状态每 1/30 秒最多 2 张。
缓存命中不消耗新位图预算，超预算消息直接丢弃，不延迟补发。受限状态只允许最多 30 个活动图层，
已有图层自然退出，不强制清屏；恢复后新增弹幕恢复普通预算。点播一次处理同一批到时弹幕时，
只检查仍有入口的轨道；可用轨道全部占满或达到当前活动图层上限后，直接推进到首条未到时消息。
位图最高 2x，牺牲部分 3x 屏幕的文字锐度以减少像素和纹理内存。弹幕仍最高 60 fps，普通界面保持
系统 ProMotion 调度，不强制空闲页面刷新到 120 Hz。缓冲与暂停均同步暂停弹幕推进；退后台时停止绘制并记录时间轴位置，回到前台清屏并跳至当前位置，避免后台积压弹幕瞬间涌出。上述预算控制工作量，不能替代真机帧率与温升测量。
