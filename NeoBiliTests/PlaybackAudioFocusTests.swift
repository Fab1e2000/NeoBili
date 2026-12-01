import XCTest
@testable import NeoBili

@MainActor
final class PlaybackAudioFocusTests: XCTestCase {
    @MainActor private final class Probe {
        var preparation: Task<Void, Never>?
        var activations: [PlaybackAudioSession.Completion] = []
        var deactivations: [PlaybackAudioSession.Completion] = []
        lazy var session = PlaybackAudioSession(endpoint: .init(
            activate: { [weak self] in self?.activations.append($0); return self?.preparation },
            deactivate: { [weak self] in self?.deactivations.append($0) }
        ))
    }

    func testConstructionAndSilentPreviewNeverRequestAudioFocus() async throws {
        let probe = Probe()
        let audible = MPVPlayerSession(configuration: .fastStart, audioSession: probe.session)
        audible.refreshAudioFocusIfNeeded()
        var configuration = VideoPlaybackConfiguration.fastStart
        configuration.silentPreview = true
        let preview = MPVPlayerSession(configuration: configuration, audioSession: probe.session)
        let source = PlaybackSource(video: .init(primary: URL(string: "https://example.invalid/video")!, backups: []), audio: nil, duration: 10)
        try await preview.open(source: source)
        preview.play()
        preview.refreshAudioFocusIfNeeded()
        preview.stop()
        audible.stop()
        XCTAssertTrue(probe.activations.isEmpty)
        XCTAssertTrue(probe.deactivations.isEmpty)
    }

    func testStoppedOpenCannotResumeAfterBackgroundAudioPreparation() async throws {
        let activationStarted = expectation(description: "background configuration started")
        let deactivated = expectation(description: "stopped owner released after activation")
        let releaseConfiguration = DispatchSemaphore(value: 0)
        let endpoint = PlaybackAudioSession.Endpoint.background { active, finish in
            XCTAssertFalse(Thread.isMainThread)
            if active {
                activationStarted.fulfill()
                guard releaseConfiguration.wait(timeout: .now() + 5) == .success else {
                    XCTFail("main actor could not stop playback while audio was preparing")
                    finish(false)
                    return
                }
            } else { deactivated.fulfill() }
            finish(true)
        }
        let session = MPVPlayerSession(configuration: .fastStart, audioSession: PlaybackAudioSession(endpoint: endpoint))
        let source = PlaybackSource(video: .init(primary: URL(fileURLWithPath: "/isolated-fixture"), backups: []),
                                    audio: nil, duration: 10)
        let open = Task { try await session.open(source: source) }
        await fulfillment(of: [activationStarted], timeout: 3)
        session.viewController.loadViewIfNeeded()
        XCTAssertTrue(session.viewController.isViewLoaded)
        session.stop()
        releaseConfiguration.signal()
        do { try await open.value; XCTFail("the stopped source resumed") }
        catch is CancellationError {}
        await fulfillment(of: [deactivated], timeout: 3)
    }

    func testSlowMetalPreparationKeepsMountedViewLightAndStopPreventsLateLayerCreation() async throws {
        let (blockedDevice, ready) = AsyncStream<Void>.makeStream()
        let preparation = MPVMetalDevice.Preparation.detached {
            for await _ in blockedDevice {}
            return await MPVMetalDevice.preparation.value
        }
        let opened = expectation(description: "source and audio preparation started")
        let audio = PlaybackAudioSession(endpoint: .init(activate: {
            opened.fulfill()
            $0(true)
            return nil
        }, deactivate: { $0(true) }))
        let player = MPVPlayerSession(configuration: .fastStart, audioSession: audio, devicePreparation: preparation)
        player.viewController.loadViewIfNeeded()
        let source = PlaybackSource(video: .init(primary: URL(fileURLWithPath: "/isolated-fixture"), backups: []),
                                    audio: nil, duration: 10)
        let open = Task { try await player.open(source: source) }
        await fulfillment(of: [opened], timeout: 3)
        let root = player.viewController.view.layer
        XCTAssertFalse(root.sublayers?.contains { $0 is MPVMetalLayer } == true)
        player.pause()
        await player.seek(to: 4)
        player.stop()
        ready.finish()
        do { try await open.value; XCTFail("the stopped source opened") }
        catch is CancellationError {}
        XCTAssertFalse(root.sublayers?.contains { $0 is MPVMetalLayer } == true)
    }

    func testSurfaceAndSourceShareOnePreparedLayerWhenDeviceBecomesReady() async throws {
        let (blockedDevice, ready) = AsyncStream<Void>.makeStream()
        let preparation = MPVMetalDevice.Preparation.detached {
            for await _ in blockedDevice {}
            return await MPVMetalDevice.preparation.value
        }
        let player = MPVPlayerSession(configuration: .fastStart, audioSession: Probe().session, devicePreparation: preparation)
        player.viewController.loadViewIfNeeded()
        let root = player.viewController.view.layer
        XCTAssertFalse(root.sublayers?.contains { $0 is MPVMetalLayer } == true)
        player.surfacePresentation = .mini
        ready.finish()
        let source = PlaybackSource(video: .init(primary: URL(fileURLWithPath: "/isolated-fixture"), backups: []),
                                    audio: nil, duration: 10)
        try await player.open(source: source)
        XCTAssertEqual(root.sublayers?.filter { $0 is MPVMetalLayer }.count, 1)
        XCTAssertFalse(player.viewController.videoOutput.isEnabled)
        player.stop()
    }

    #if NEOBILI_REGRESSION
    func testRegressionSurfaceDoesNotScheduleNativeKernelPreparation() {
        let engine = MPVEngine(configuration: .fastStart)
        XCTAssertFalse(engine.start(renderingInto: MPVMetalLayer()))
        engine.stop()
    }
    #endif

    func testLastOwnerReleasesFocusAndDuplicateRequestsAreIdempotent() {
        let probe = Probe(), first = UUID(), second = UUID()
        probe.session.acquire(first)
        probe.session.acquire(first)
        probe.session.acquire(second)
        XCTAssertEqual(probe.activations.count, 1)
        probe.activations[0](true)
        probe.session.release(first)
        probe.session.release(first)
        XCTAssertTrue(probe.deactivations.isEmpty)
        probe.session.release(second)
        XCTAssertEqual(probe.deactivations.count, 1)
        probe.deactivations[0](true)
    }

    func testPauseBeforeActivationCompletesReleasesLateAudioFocus() {
        let probe = Probe(), owner = UUID()
        probe.session.acquire(owner)
        probe.session.release(owner)
        XCTAssertTrue(probe.deactivations.isEmpty)
        probe.activations[0](true)
        XCTAssertEqual(probe.deactivations.count, 1)
        probe.deactivations[0](true)
    }

    func testResumeDuringDeactivationWaitsThenReactivates() async {
        let probe = Probe(), owner = UUID()
        probe.session.acquire(owner)
        probe.activations[0](true)
        probe.session.release(owner)
        let reactivation = probe.session.acquire(owner)
        XCTAssertNotNil(reactivation)
        XCTAssertEqual(probe.activations.count, 1)
        let (configuration, completion) = AsyncStream<Void>.makeStream()
        var configured = false
        probe.preparation = Task {
            for await _ in configuration {}
            configured = true
        }
        probe.deactivations[0](true)
        XCTAssertEqual(probe.activations.count, 2)
        completion.finish()
        await reactivation?.value
        XCTAssertTrue(configured)
        probe.activations[1](true)
        probe.session.release(owner)
        probe.deactivations[1](true)
    }

    func testFailedActivationRetriesOnlyOnNewPlaybackRequest() {
        let probe = Probe(), owner = UUID()
        probe.session.acquire(owner)
        probe.activations[0](false)
        XCTAssertEqual(probe.activations.count, 1)
        probe.session.acquire(owner)
        XCTAssertEqual(probe.activations.count, 2)
        probe.activations[1](true)
        probe.session.release(owner)
        probe.deactivations[0](true)
    }

    func testAudiblePlayPauseAndStopOwnAudioFocus() async {
        let probe = Probe()
        let player = MPVPlayerSession(configuration: .fastStart, audioSession: probe.session)
        player.play()
        XCTAssertEqual(probe.activations.count, 1)
        probe.activations[0](true)
        player.pause()
        XCTAssertEqual(probe.deactivations.count, 1)
        probe.deactivations[0](true)
        player.refreshAudioFocusIfNeeded()
        XCTAssertEqual(probe.activations.count, 1)
        player.play()
        probe.activations[1](true)
        player.stop()
        for _ in 0..<100 where probe.deactivations.count < 2 { await Task.yield() }
        XCTAssertEqual(probe.deactivations.count, 2)
        guard probe.deactivations.count == 2 else { return }
        probe.deactivations[1](true)
        player.play()
        XCTAssertEqual(probe.activations.count, 2)
    }

    func testNativeEOFAndFailureReleaseAudioBeforeForwardingEvent() {
        let probe = Probe()
        let player = MPVPlayerSession(configuration: .fastStart, audioSession: probe.session)
        var received = 0
        player.onEvent = { _ in received += 1 }
        player.play()
        probe.activations[0](true)
        player.viewController.onEvent?(.ended)
        XCTAssertEqual(probe.deactivations.count, 1)
        XCTAssertEqual(received, 1)
        probe.deactivations[0](true)
        player.play()
        probe.activations[1](true)
        player.viewController.onEvent?(.error("failure"))
        XCTAssertEqual(probe.deactivations.count, 2)
        XCTAssertEqual(received, 2)
        probe.deactivations[1](true)
        player.stop()
    }

    func testLatePauseEventDoesNotEraseNewPlaybackIntent() {
        let probe = Probe()
        let player = MPVPlayerSession(configuration: .fastStart, audioSession: probe.session)
        player.onEvent = { _ in }
        player.play()
        probe.activations[0](true)
        player.viewController.onEvent?(.playing(false))
        XCTAssertEqual(probe.deactivations.count, 1)
        player.viewController.onEvent?(.playing(true))
        probe.deactivations[0](true)
        XCTAssertEqual(probe.activations.count, 2)
        probe.activations[1](true)
        player.pause()
        probe.deactivations[1](true)
        player.viewController.onEvent?(.playing(true))
        XCTAssertEqual(probe.activations.count, 2, "A late playing event after explicit pause must not steal audio focus")
        player.stop()
    }

    func testDeactivationHasBoundedRetryAndConfirmedStopCanRetryAgain() {
        let probe = Probe(), owner = UUID()
        probe.session.acquire(owner)
        probe.activations[0](true)
        probe.session.release(owner)
        probe.deactivations[0](false)
        XCTAssertEqual(probe.deactivations.count, 2)
        probe.deactivations[1](false)
        XCTAssertEqual(probe.deactivations.count, 2, "No unbounded retry or polling")
        probe.session.release(owner)
        XCTAssertEqual(probe.deactivations.count, 3)
        probe.deactivations[2](true)
        probe.session.acquire(owner)
        XCTAssertEqual(probe.activations.count, 2)
        probe.activations[1](true)
        probe.session.release(owner)
        probe.deactivations[3](true)
    }
}
