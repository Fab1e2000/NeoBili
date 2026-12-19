# 架构

## 目录与依赖方向

通常的请求路径是 `View → Application model → Domain service → Data adapter`。简单的一次性操作可由 View 使用环境中的服务完成。分页、重试和长任务由状态模型持有。

[工程配置](../project.yml)定义各模块的源目录与依赖：`NeoBiliDomain`、`NeoBiliCore`（`Core/Caching`、`Core/Formatting`）与 `NeoBiliData`（依赖前两者）作为独立静态框架编译；`NeoBili` App target 包含 `App`、`Application`、`Features`、`Platform` 及 `Core/UI`、`Core/Extensions`、`Core/Diagnostics`。同属 App target 的目录仍有职责边界：Application 避免引用 Features，Platform 适配器可以使用 Data 的窄接口。

## 服务如何注入

在 App 组装生产依赖。模型只需要一次读取或写入时，注入对应闭包即可。子模型继承父模型的依赖，避免在导航时意外切换到生产账号或另一份状态。

测试服务操作时注入受控闭包，测试端点时注入受控传输。未配置的操作应显式失败。

## 状态与任务所有权

由能决定任务何时失效的对象持有任务。页面退出时取消自己的等待，共享下载的生命周期由缓存管理。账号、媒体或排序切换时，迟到的回调只能影响发起请求时的会话。

播放会话与多层挂起栈由 `NowPlayingStore` 统一持有，主导航宿主（`videoPagePresenter(...)` / `VideoPagePresenter.swift`）与独立弹层宿主（`modalVideoPagePresenter()`）按层 ID 分配呈现权，应用内悬浮小窗宿主（`FloatingMiniPlayerWindowController`）与系统画中画协调器（`SystemPiPCoordinator`）挂载在导航宿主之外持续同步状态。全应用 B 站站内链接由 `CommentLinks` 解析，经 `CommentLinkHost` 拦截 `openURL` 协同 `LinkService`（短链重定向解析）与 `SearchTabNavigation` 分发至视频、直播、空间、动态或搜索。

## 如何扩展

跨功能变更按[功能设计矩阵](FUNCTIONAL_DESIGN.md)确定可分别验收的结果。按涉及的边界查阅[账号与请求](architecture/accounts.md)、[播放与观看记录](architecture/playback.md)、[列表与图片](architecture/lists-images.md)或[设置开发](SETTINGS.md)。
