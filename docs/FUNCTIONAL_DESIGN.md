# 功能需求与设计矩阵

本文以可验收的用户结果为功能需求（FR），以实现该结果时可独立调整、替换或注入的机制为设计参数（DP）。$A_{ij}$ 表示调整第 $j$ 个机制能否改变第 $i$ 个验收结果。变更按该列列出的职责限定，服务端权限、媒体标识、系统生命周期、网络状态与用户操作作为显式输入；状态写入及其他可观察的连带影响仍计入。代码目录依赖、执行先后、FR 对 DP 的敏感性是三种不同关系。

## 原功能的验收映射

| 原功能 | 叶 FR | 端到端验收 |
| --- | --- | --- |
| 1 认证 | 01–02 | 短信登录、安全验证、断网保留和恢复、续期、补授权及退出；过期或迟到响应不能覆盖新会话。 |
| 2 发现 | 07–10 | 推荐刷新、分页，搜索建议及结果、关注动态和空间、关注主播入口；筛选后还能加载下一页，点卡进入正确内容，返回保留原列表。 |
| 3 手机点播 | 04、10–11、16–18、21 | 起播、切分 P、切画质音质、调整进度、章节、暂停及续播；离开详情符合小窗设置，观看按实际时长上报。 |
| 4 直播 | 09、12、17、21 | 进入房间、切清晰度、重连、小窗、弹幕；直播没有进度条，电视回手机以可用直播流重新连接。 |
| 5 互动 | 13–14、17 | 点赞、投币、三连、关注、收藏、稍后再看和评论按权限执行；失败时反馈并保留可重试状态；视频时间链接跳向当前分 P。 |
| 6 资料库 | 07、10、14、18 | 浏览历史、收藏、稍后再看；验证分页、多选移除、撤销和部分失败，检查其他入口提交的远端变更。 |
| 7 离线 | 11、15–17、20–21 | 入队、暂停、续传、蜂窝许可、删除与替换；完整下载后断网播放、选集、跳章节；账号变化暂停未完成任务，已完成文件继续可用。 |
| 8 投屏 | 11–12、16、19–21 | 局域网发现、手动连接和切设备；同设备切换在线视频、离线、直播；前两者可定位，直播禁定位；退出核对手机的视频身份和接续位置。 |
| 9 偏好 | 01、03–07、11–12、17、22 | 修改后依说明即时生效或重开生效，各设置独立恢复；最低时长、播放行为和弹幕参数分别在真实消费者上验证。 |
| 10 更新 | 22 | 自动节流、手动检查、忽略指定版本、选择下载线路、交给安装工具、取消及清理。 |

## 叶级 FR 和 DP

| ID | FR 和验收条件 | 可调 DP 与实现入口 |
| --- | --- | --- |
| 01 | 保存并应用设备编号；同一配置重启仍与设备登记对应。 | `DeviceIdentityPreferences` 的自定义值、随机回退和设备缓存键，`DeviceIdentitySettingsView` 负责输入。 |
| 02 | 建立、恢复并结束账号会话；一次性验证码、安全验证、异步结果与会话标识正确对应。 | `SMSLoginModel` 的登录流程，`AccountStore` 与 `AccountSessionClient` 的恢复、续期、凭据写入和旧会话废弃。 |
| 03 | 保存最低时长、画幅及推荐过滤规则；输入合法化后冷启动还原。 | `ContentFilterSettingsView` 写入 `VideoDurationFilterSettings` 等偏好；最低时长键为 `neobili.minimumVideoMinutes`，存储单位与消费单位在设置边界转换。 |
| 04 | 详情直接播放、应用内小窗、切出自动画中画、默认画质、播放模式（洗脑循环、自动切集／自动连播、播完暂停）和反转上下滑可独立保存。播放器手势保持三等分，横屏控件避开安全区，滚动列表时关闭播放地址预取。 | `DetailPlaybackSettings`、`PlaybackWindowSettings`、`FloatingMiniPlayerPositionStore`、`PlaybackQuality`、`PlaybackModeSettings`、`PlaybackModePreferences`、`PlayerGestureSettings`、`PlayerChromeSettings.defaults(for:)` 与 `VideoPreparationCache` 的预取策略。 |
| 05 | 保存弹幕字号、透明度、彩色和顶部/底部屏蔽；重开后可独立读取。 | `DanmakuSettings` 独立外观键与 `DanmakuSettingsView` 预览组装。 |
| 06 | 八色主题与图标同步，根页面与全部模态（含全屏图片查看器、分享面板与「我的」全屏页）系统字号最高到 xxxLarge，动效遵循系统减弱动态效果。字体、语言、标签和推荐来源可分别选择。 | `SettingsCatalog` 页面入口、`MainTabSettings`、`RecommendationSourcePreference`、`AppTheme`、`appTextSize()`、`MineSheetHost` 的单向 `isMinePresented` 壳层状态、卡片支持阶段与系统动效环境值。 |
| 07 | 按偏好过滤列表；最低时长设为 10 分钟时，9 分钟条目隐藏，10 和 11 分钟保留，未知时长处理完后再展示。 | `FilteredVideosMemo` 和 `VideoFiltering` 的留存判定、补查、修订号及列表消费者；搜索入口为 `SearchResultsView`。 |
| 08 | 展示推荐、搜索、动态和空间可浏览的结果。推荐刷新保留去重的旧卡片并提示上次位置，刷新或分页失败可重试。 | `HomeViewModel`、`SearchViewModel`、`FollowingViewModel`、`SpaceViewModel` 的加载器、游标、去重、搜索历史及刷新提交。 |
| 09 | 列出推荐和关注的直播间；可从头像或房间卡进入正确房间。 | `LiveFeedModel`、`FollowedLiveDirectory` 的房间标识、分页和关注目录，根路由接收 room ID。 |
| 10 | 打开正确视频、简介和选集，关联视频及返回保持对应分 P；全应用 B 站链接（含视频分 P 与起播时间、短链、空间、直播间、动态与搜索）按类型站内路由，视频页内嵌套 UP 主主页 zoom 展开视频并返回自动续播。 | `VideoDetailViewModel` 的详情加载、`NowPlayingStore` 的路由、选集、`PlaybackNavigationHistory`、多层级挂起／恢复及预取和待呈现状态，`CommentLinks` 与 `CommentLinkHost` 的站内链接解析路由。 |
| 11 | 手机点播独立定位；准备好后可拖动及跳章，续播及切清晰度保留对应媒体位置。 | `PlayerViewModel` 管理音视频轨道、时钟和 seek，`PlaybackProgressStore` 存位置，`VideoScrubber` 和 `MPVPlayerSession` 各自消费或执行定位。 |
| 12 | 手机直播可切清晰度、重连及暂停继续；始终没有点播 seek。 | `LivePlayerModel` 的直播候选与启动策略，`LiveRoomView` 的控件、系统媒体会话和直播源连接。 |
| 13 | 查看、发送或移除评论及执行互动；请求成功才提交持久变化，临时展示状态可回滚，同会话内跨页面关注状态实时一致。 | `CommentsViewModel`、`VideoDetailViewModel`、`SpaceViewModel`、`LiveRoomFollowModel` 与 `UserRelationStore` 的按 `mid` 关注同步、`FollowCapsuleButton` 取关二次确认、会话校验与差量状态；时间链接转发当前分 P 的定位操作。 |
| 14 | 浏览及调整账号资料库；管理收藏夹和稍后再看，删除或撤销只作用于所选条目。 | `LibraryService` 的历史、收藏、稍后再看的读写操作，`LibraryListState`、`HistoryListModel`、`FavoriteFolderListModel`、`WatchLaterModel` 的分页及删除状态。 |
| 15 | 下载并管理可播放的离线资源；完整下载原子替换，失败重试保留已成功资源。 | `OfflineCacheRepository` 的清单、网络并发/许可、资源准备和恢复，`OfflineCacheTransport` 的后台传输。 |
| 16 | 用已完成的单集断网打开本地播放；选集、组内自动连播、租约、资源清理和离线续播对应同一版本。 | `OfflineCacheService.playback/releasePlayback` 的描述符和租约，`NowPlayingStore.openOffline`、`VideoPage` 本地模式与独立续播命名空间。 |
| 17 | 在线与离线点播及直播按当前弹幕设置显示；更改外观只改变后续绘制及可见筛选。 | `DanmakuEngine` 的样式、时轴、轨道和背压，设置预览使用同一绘制器；点播轨与 `LiveDanmakuModel` 的实时连接提供消息。 |
| 18 | 把实际观看时间同步到当前账号历史；拖动、倍速和离线场景各按规定处理。 | `PlaybackReportingCoordinator`、`PlaybackWatchProgress` 的检查点和通道选择，`LibraryService` 的上报契约。 |
| 19 | 发现、手动添加并选择电视；最近设备可恢复及删除。 | `CastService.discoverDevices/inspectDevice`、`SSDPDiscovery`、`CastSessionModel` 的发现与最近设备列表。 |
| 20 | 电视端独立定位；远端进度和 seek 归属于当前设备与当前媒体，直播拒绝定位。 | `CastSessionModel` 的轮询、`seek` 与远端时间，`CastService.positionInfo/seek` 的 UPnP 实现及代理重启定位。 |
| 21 | 在手机端和电视端交接，并在同台电视切换三种媒体；退出只接续对应的当前项。 | `CastSessionModel.handoffTarget/startHandoff/exitCasting` 的媒体 ID 校验和会话代次，`InlineVideoPlayer`、`LiveRoomView`、`CastPlaybackOverlay` 与应用内投屏悬浮小窗（`FloatingMiniPlayerHost`／`FloatingMiniPlayerView`），`CastMediaRequest` 的媒体种类和适配源。 |
| 22 | 检查更新、提示、下载或调起安装器；忽略、取消和重试状态可判断。 | `AppUpdateStore` 的节流、忽略、下载任务与安装跳转，`AppUpdateService` 的软件源、镜像和临时文件接口。 |

## 全设计矩阵

按 01–22 同序排列 FR（行）和 DP（列）。`X` 表示依赖，`0` 表示在下述接口给定输入的条件下没有直接的设计责任依赖。完整矩阵的主对角线保留每项需求的主要实现机制；只为分析跨叶关系，将主对角改写为 0 得到下一节的依赖矩阵。由多条边传递的影响，用依赖路径追踪。

此处的 0 是**责任层的条件式结论**。例如给定同一条 `(bvid, cid)` 路由，点播位置算法无需区分条目来自搜索或历史；实际修改历史列表仍改变用户能打开哪些条目。后文单独给出现有产品的行为反馈与未验证项。

```text
     01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 16 17 18 19 20 21 22
01   X  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
02   X  X  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
03   0  0  X  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
04   0  0  0  X  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
05   0  0  0  0  X  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
06   0  0  0  0  0  X  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
07   0  0  X  0  0  0  X  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
08   X  X  0  0  0  X  X  X  0  0  0  0  0  0  0  0  0  0  0  0  0  0
09   0  X  0  0  0  X  0  0  X  0  0  0  0  0  0  0  0  0  0  0  0  0
10   0  X  0  X  0  0  0  0  0  X  0  0  0  0  0  0  0  0  0  0  0  0
11   0  X  0  X  0  0  0  0  0  X  X  0  0  0  0  0  0  0  0  0  0  0
12   0  X  0  X  0  0  0  0  0  0  0  X  0  0  0  0  0  0  0  0  0  0
13   0  X  0  0  0  0  0  0  0  X  X  X  X  0  0  0  0  0  0  0  0  0
14   0  X  0  0  0  X  X  0  0  0  0  0  0  X  0  0  0  0  0  0  0  0
15   0  X  0  X  0  0  0  0  0  X  X  X  0  0  X  0  0  0  0  0  0  0
16   0  0  0  X  0  0  0  0  0  0  X  0  0  0  X  X  0  0  0  0  0  0
17   0  0  0  0  X  0  0  0  0  0  X  X  0  0  0  X  X  0  0  0  0  0
18   X  X  0  0  0  0  0  0  0  X  X  0  0  0  0  0  0  X  0  0  0  0
19   0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  X  0  0  0
20   0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  X  X  0  0
21   0  X  0  X  0  0  0  0  0  X  X  X  0  0  0  X  0  0  X  X  X  0
22   0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  X
```

## 依赖矩阵

```text
     01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 16 17 18 19 20 21 22
01   0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
02   X  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
03   0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
04   0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
05   0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
06   0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
07   0  0  X  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
08   X  X  0  0  0  X  X  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
09   0  X  0  0  0  X  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
10   0  X  0  X  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
11   0  X  0  X  0  0  0  0  0  X  0  0  0  0  0  0  0  0  0  0  0  0
12   0  X  0  X  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
13   0  X  0  0  0  0  0  0  0  X  X  X  0  0  0  0  0  0  0  0  0  0
14   0  X  0  0  0  X  X  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
15   0  X  0  X  0  0  0  0  0  X  X  X  0  0  0  0  0  0  0  0  0  0
16   0  0  0  X  0  0  0  0  0  0  X  0  0  0  X  0  0  0  0  0  0  0
17   0  0  0  0  X  0  0  0  0  0  X  X  0  0  0  X  0  0  0  0  0  0
18   X  X  0  0  0  0  0  0  0  X  X  0  0  0  0  0  0  0  0  0  0  0
19   0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
20   0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  X  0  0  0
21   0  X  0  X  0  0  0  0  0  X  X  X  0  0  0  X  0  0  X  X  0  0
22   0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0  0
```

按 `DP j → FR i` 构成有向图，所有跨叶边满足 $j < i$。用可达性检查 22 个节点的完整设计责任图，无包含两个或更多节点的强连通分量。任意行依赖的前置参数如下，可用于核对矩阵中非零元素。

| FR | 前置 DP | 接口与来源 |
| --- | --- | --- |
| 01、03–06、19、22 | 无 | 独立值读写、会话门面、电视设备发现或更新服务。接口给定执行所需的身份、服务响应和设备列表场景。 |
| 02 | 01 | 短信登录准备读取设备编号、登记 ID 和请求头。 |
| 07 | 03 | 原始条目、过滤偏好、元数据补查返回值共同决定可见结果。 |
| 08 | 01、02、06、07 | 推荐身份和会话、推荐源、消费过滤结果；关注图和服务端重排行为见下文。 |
| 09 | 02、06 | 账号的关注目录，以及进入或展示列表的壳层。 |
| 10 | 02、04 | 以目标标识和出处打开路由，读取直接播放、预取及小窗策略；导航来源作为输入。 |
| 11–12 | 11 读 02、04、10；12 读 02、04 | 点播使用账号可用轨道、同一分 P 与本机时钟；直播从给定 room ID 和独立源加载。 |
| 13–14 | 13 读 02、10、11、12；14 读 02、06、07 | 互动使用账号及内容标识，时间链接调用本机定位；资料库读取登录、列表偏好和给定的账号状态；互动与历史上报对账号状态的写入都计入端到端影响。 |
| 15–16 | 15 读 02、04、10、11、12；16 读 04、11、15 | 下载消费内容标识、音质偏好和在线播放活跃信号；本机从离线租约与描述符准备轨道。 |
| 17–18 | 17 读 05、11、12、16；18 读 01、02、10、11 | 弹幕从样式、点播时钟、直播消息或离线轨输入；上报从身份、媒体、真实播放事件和会话读取。 |
| 20–21 | 20 读 19；21 读 02、04、10、11、12、16、19、20 | 已连接目标的电视定位使用设备控制接口；交接协调根据设备、媒体身份、源和接续位置选择动作，在线视频投屏读取音质偏好。 |

## 上三角的边界与验证

| 范围 | 支持零的接口证据 | 对应验收 |
| --- | --- | --- |
| 偏好保存 03–06 与消费者 | 设置负责验证和持久化具体键。`SearchResultsView` 把规则交给 `FilteredVideosMemo` 筛选，播放配置单独读取，弹幕预览的绘制归 17。各消费者使用值，筛选后的条目、播放状态及弹幕绘制结果无需回写这些键。用户在播放控件中主动切换 Hi-Res 属于跨入口写偏好，边见下一节。 | 在搜索以 9、10、11 分钟三条数据验证 10 分钟下限与重建，另验筛选后继续分页；在模拟器或真机检查播放选项与弹幕外观。 |
| 原数据、导航和互动 07–14 | `SearchService`、`RecommendationService` 和 `CommunityService` 提供加载操作。`VideoDetailRoute` 和直播 room ID 是可独立构造的输入。`HistoryView` 打开点播时传视频／分 P 标识和出处；本地进度由 `PlaybackProgressStore` 读取。 | `PlaybackProgressTests` 验证独立续播；路线状态、评论操作、删除和撤销手动验证。 |
| 下载、离线播放和绘制 15–18 | `OfflineCacheService` 的播放描述符、下载事件和租约分开提供；真实下载完成的文件由仓库保护和清理。网络弹幕接口与下载 XML 校验有共同格式入口；绘制器消费消息或轨道和样式。观看上报从播放事件计算，没有搜索列表和下载页面输入。 | `OfflineCacheTests`、`PlaybackWatchProgressTests` 检查下载、播放与本地和远端历史边界。 |
| 本机定位 11、电视定位 20、交接 21 | 对给定本机轨道，`PlayerViewModel` 和 `MPVPlayerSession` 执行本机位置。给定已连接电视和活动媒体，`CastService.seek/positionInfo` 只操作该电视。交接的位置和直播恢复由 `CastSessionModel` 的媒体与代次校验、`InlineVideoPlayer` 和 `LiveRoomView` 接入；直播的 `CastMediaKind.supportsSeeking` 为 false。 | 手机定位、独立 seek、切换、返回、设备和会话校验手动验证，注意区分无效位置和真实 0。 |
| 01–02、19、22 对其他页面机制 | 账号、设备发现和更新分别从 `AccountSessionClient`、`CastService.discoverDevices/inspectDevice` 与 `AppUpdateService` 注入，更新读取自己的版本、软件源状态和安装器输入。接收连接成功才记最近设备属于运行时组合。 | `AccountSessionTests`、`LoginRenewalTests` 覆盖账号部分；投屏与更新手动验证。 |

## 端到端产品依赖

固定责任接口的输入可以独立验证；组合界面仍通过状态和事件改变这些输入。将下表的边叠加到依赖矩阵（其余已列 X 保留），得到已确认的端到端影响图。坐标写作「行 × 列」，例如 11 × 21 表示交接机制改变手机点播结果。

| 组合边 | 可观察结果和源码证据 |
| --- | --- |
| 03 × 13 | 首页执行拉黑后写入本地推荐黑名单，影响设置展示及后续推荐。见 [HomeViewModel](../NeoBili/Application/Home/HomeViewModel.swift) 的 block。最低时长键只由对应设置写入。 |
| 04 × 11、04 × 16、04 × 21 | 手机与电视播控都提供修改 Hi-Res 与播放模式（洗脑循环、自动切集／自动连播、播完暂停）偏好的入口；后续点播、投屏与下载按音质偏好请求轨道，在线点播、多 P 离线与投屏播完决策同步读取播放模式。见 [PlayerControlsOverlay](../NeoBili/Features/Player/PlayerControlsOverlay.swift)、[CastPlaybackOverlay](../NeoBili/Features/Casting/CastPlaybackOverlay.swift)、[NowPlayingStore](../NeoBili/Application/NowPlaying/NowPlayingStore.swift)、[OfflineSelectionModel](../NeoBili/Application/OfflineCache/OfflineSelectionModel.swift)。 |
| 05 × 17、06 × 22 | 设置整页的验收包括弹幕预览和「关于」的更新红点。前者共用绘制器，后者读取更新仓库。见 [DanmakuSettingsView](../NeoBili/Features/Settings/DanmakuSettingsView.swift)、[SettingsView](../NeoBili/Features/Settings/SettingsView.swift)。 |
| 08 × 13、09 × 13 | 拉黑、点踩、关注成功会影响发现列表；`UserRelationStore` 在当前登录会话内同步视频页、空间页与直播间的关注状态，直播间修改关注还会改变已关注主播目录。见 [HomeViewModel](../NeoBili/Application/Home/HomeViewModel.swift)、[UserRelationStore](../NeoBili/Application/Content/UserRelationStore.swift)、[LiveRoomFollowModel](../NeoBili/Application/Live/LiveRoomFollowModel.swift)、[FollowedLiveDirectory](../NeoBili/Application/Following/FollowedLiveDirectory.swift)。 |
| 10 × 08、13、14、21 和 12 × 09、13 × 08 | 搜索、社区链接、历史条目都能提交视频路由，动态入口提供评论标识，直播卡片提交房间，投屏状态影响应用内悬浮小窗播控。见 [SearchResultsView](../NeoBili/Features/Search/SearchResultsView.swift)、[HistoryView](../NeoBili/Features/Library/HistoryView.swift)、[CommentLinkHost](../NeoBili/Features/VideoDetail/CommentLinkHost.swift)、[FloatingMiniPlayerHost](../NeoBili/Features/NowPlaying/FloatingMiniPlayerHost.swift) 与 [FloatingMiniPlayerView](../NeoBili/Features/NowPlaying/FloatingMiniPlayerView.swift)。 |
| 11 × 13、16、21 和 12 × 21 | 时间链接将新位置发送给当前分 P，离线描述符提供本机轨道。电视交接暂停或恢复手机端，远端点播位置用于手机续播，直播重新接到直播流。见 [NowPlayingStore](../NeoBili/Application/NowPlaying/NowPlayingStore.swift)、[CastSessionModel](../NeoBili/Application/Casting/CastSessionModel.swift)。 |
| 13 × 14、14 × 13、14 × 18 | 详情收藏夹选择器读取资料库收藏夹，资料库删除改同一账号状态，详情刷新可观察；详情加入收藏或稍后再看后，资料库也能读到新状态。播放上报写入历史，资料库以后读取。见 [VideoDetailViewModel](../NeoBili/Application/VideoDetail/VideoDetailViewModel.swift)、[LibraryService](../NeoBili/Domain/Services/LibraryService.swift)、[PlaybackReportingCoordinator](../NeoBili/Application/Player/PlaybackReportingCoordinator.swift)。 |
| 15 × 16 | 播放租约影响删除或替换时何时释放旧文件，播放结束后释放；多 P 离线自动切集按所属缓存组的条目顺序读取下一集。见 [OfflineCacheRepository](../NeoBili/Data/Media/OfflineCacheRepository.swift)、[NowPlayingStore](../NeoBili/Application/NowPlaying/NowPlayingStore.swift)。 |
| 19 × 21、20 × 21 | 连接成功才写最近设备，交接更换的是当前活动媒体和会话代次，之后轮询、seek 以新会话为准。见 [CastSessionModel](../NeoBili/Application/Casting/CastSessionModel.swift)。 |

搜索卡片还有独立的播放地址预取任务，受 04 的预取开关控制，归 10 的播放准备。它影响地址请求量，07 的时长判定只读取过滤输入。离线清单和播放均使用相同弹幕 XML 格式，下载完整性由资源清单及格式校验判定。

加入确认的组合边后，强连通分量为 {05, 17} 和 {03–04, 07–16, 18–21}。其中两条最短反馈是 11 → 21 → 11（手机位置交给电视、电视位置回手机）和 15 → 16 → 15（本机使用下载资源，播放租约反过来决定旧文件释放）。设备选择、位置处理及交接各有独立入口；严格下三角的结论适用于上面的责任矩阵，端到端组合图保留这些用户可观察的反馈。

| 未确认坐标 | 待验证的范围 |
| --- | --- |
| 08 × 18 | 实际观看上报是否在真实账号和给定设备配置下改变后续推荐结果。服务端结果会受多变量影响，本地接口测试无法隔离推荐算法。 |
| 18 × 21 | 电视实际播放时间是否具备服务端观看历史语义。当前本机计时和本机暂停行为可通过代码追踪，端到端账号记录需要独立验收。 |

界面验收从可见的 9、10、11 分钟三条搜索结果进入内容过滤，选择 10 分钟后返回搜索；此时只应显示 10 和 11 分钟两条，重启后保持同样结果。小窗状态下退出投屏并恢复同一离线媒体的回归为 `OfflinePlaybackTests/testMiniPlayerCastExitResumesMatchingOfflineMediaWithoutClosingIt`。投屏的时序、接收端媒体支持与局域网发现需手动验收。
