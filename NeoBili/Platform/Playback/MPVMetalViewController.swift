import NeoBiliDomain
import Foundation
import UIKit

/// 只负责承载渲染层和转发通知——真正的 mpv 逻辑全在 `MPVEngine` 里。
/// 这里所有方法都只会从 MainActor 调用（`MPVPlayerSession` 的方法、UIKit
/// 自己的生命周期回调、`NotificationCenter` 的这两个前后台通知本身就在
/// 主线程发出），从没有 mpv 的回调线程直接摸这个类。
final class MPVMetalViewController: UIViewController {
    private(set) var videoOutput = PlayerVideoOutputState()
    private let engine: MPVEngine
    private let devicePreparation: MPVMetalDevice.Preparation
    private var metalLayer: MPVMetalLayer?
    private var surfaceTask: Task<Void, Never>?
    private var surface: UIView?
    private final class MetalSurface: UIView {
        override class var layerClass: AnyClass { MPVMetalLayer.self }
    }

    private var isStopped = false
    private var displayAspectRatio: Double?

    var onEvent: ((PlayerPlaybackEvent) -> Void)?

    init(configuration: VideoPlaybackConfiguration, devicePreparation: MPVMetalDevice.Preparation) {
        self.devicePreparation = devicePreparation
        engine = MPVEngine(configuration: configuration)
        super.init(nibName: nil, bundle: nil)
        engine.onEvent = { [weak self] event in
            guard let self else { return }
            if case .displayAspectRatio(let ratio) = event {
                displayAspectRatio = ratio
                if isViewLoaded { layoutMetalLayer() }
            }
            // UIKit owns the interactive zoom until completion (including a
            // cancelled gesture). Keep decoding, but avoid rebuilding SwiftUI
            // and injecting text bitmaps into that transition's transaction.
            if case .position = event, transitionCoordinator != nil { return }
            onEvent?(event)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.clipsToBounds = true
        guard !isStopped else { return }
        videoOutput.isBackgrounded = UIApplication.shared.applicationState == .background
        // SwiftUI may mount the view before a playback source arrives.
        surfaceTask = Task { [weak self, devicePreparation] in
            _ = await devicePreparation.value
            guard !Task.isCancelled else { return }
            self?.installPreparedLayer()
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification, object: nil
        )
    }

    /// A source may arrive before SwiftUI mounts the view. Native initialization
    /// has to enter the engine queue before loadfile, including on this path.
    func prepareForPlayback(whileCurrent isCurrent: () -> Bool) async {
        if metalLayer != nil { return }
        _ = await devicePreparation.value
        guard !isStopped, !Task.isCancelled, isCurrent() else { return }
        loadViewIfNeeded()
        installPreparedLayer()
    }

    private func installPreparedLayer() {
        guard !isStopped, metalLayer == nil else { return }
        guard let metalLayer = installRenderTarget() else { return }

        engine.start(renderingInto: metalLayer)
        engine.setVideoEnabled(videoOutput.isEnabled)
    }

    private var renderAspect: Double?

    func setRenderGeometry(aspect: Double?) {
        // Negotiate pixels once per session. Later aspect metadata is handled
        // by presentationScale without interrupting the video output.
        if metalLayer == nil { renderAspect = aspect }
    }

    // MoltenVK reads drawableSize when configuring its swapchain. A resize
    // on the existing layer leaves mpv drawing into the old viewport.
    private func installRenderTarget() -> MPVMetalLayer? {
        guard let screen = activeScreen else { return nil }
        let pixels = PlayerSurfaceGeometry.stableDrawableSize(
            for: screen.nativeBounds.size,
            videoAspect: traitCollection.userInterfaceIdiom == .phone ? renderAspect : nil
        )
        let points = PlayerSurfaceGeometry.pointSize(for: pixels, displayScale: screen.scale)
        let incoming = MetalSurface(frame: CGRect(origin: .zero, size: points))
        let replacement = incoming.layer as! MPVMetalLayer
        replacement.contentsScale = screen.scale
        replacement.framebufferOnly = true
        replacement.backgroundColor = UIColor.black.cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        replacement.bounds = CGRect(origin: .zero, size: points)
        replacement.drawableSize = pixels
        view.addSubview(incoming)
        surface = incoming
        metalLayer = replacement
        layoutMetalLayer()
        CATransaction.commit()
        return replacement
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutMetalLayer()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { [weak self] _ in
            self?.view.superview?.layoutIfNeeded()
            self?.layoutMetalLayer()
        })
    }

    private func layoutMetalLayer() {
        // Animate UIKit geometry with the system rotation. The drawable stays
        // at its negotiated pixel size while the live picture moves.
        guard let surface else { return }
        let scale = PlayerSurfaceGeometry.presentationScale(
            surfaceSize: surface.bounds.size, containerSize: view.bounds.size,
            videoAspectRatio: displayAspectRatio
        )
        surface.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        surface.transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    private var activeScreen: UIScreen? {
        if let screen = view.window?.windowScene?.screen { return screen }
        return UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen }
            .first
    }

    func open(source: PlaybackSource, startTime: TimeInterval = 0) {
        engine.open(source: source, startTime: startTime)
    }
    func setPlaybackRate(_ rate: Double) { engine.setPlaybackRate(rate) }
    func play() { engine.play() }
    func pause() { engine.pause() }
    /// 供退出手势的提交帧调用：不等内核锁，命令排队执行。
    func pauseAsync(afterPaused: (@MainActor @Sendable () -> Void)? = nil) {
        engine.pauseAsync(afterPaused: afterPaused)
    }
    func seek(to seconds: TimeInterval) { engine.seek(to: seconds) }

    func stop(afterStopped: (@MainActor @Sendable () -> Void)? = nil) {
        isStopped = true
        surfaceTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        engine.stop(afterStopped: afterStopped)
    }

    deinit {
    }

    func setVideoPresentation(_ presentation: PlayerSurfacePresentation) {
        let previous = videoOutput.isEnabled
        videoOutput.presentation = presentation
        if metalLayer != nil, previous != videoOutput.isEnabled {
            engine.setVideoEnabled(videoOutput.isEnabled)
        }
    }

    private func setBackgrounded(_ backgrounded: Bool) {
        let previous = videoOutput.isEnabled
        videoOutput.isBackgrounded = backgrounded
        if metalLayer != nil, previous != videoOutput.isEnabled { engine.setVideoEnabled(videoOutput.isEnabled) }
    }

    @objc private func handleDidEnterBackground() { setBackgrounded(true) }
    @objc private func handleWillEnterForeground() { setBackgrounded(false) }
}
