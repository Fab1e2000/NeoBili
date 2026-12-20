import NeoBiliData
import NeoBiliDomain
import Foundation

/// 生产环境的 DLNA 投屏服务组装：SSDP 发现 + UPnP SOAP 控制 + 本地 HTTP Range 代理 + 离线双轨快速封装。
final class LiveCastBackend: Sendable {
    private let controlClient: UPnPControlClient
    private let proxyServer: LocalMediaProxyServer
    private let muxer: OfflineCastMuxer
    private let acquireOfflineLease: @Sendable (URL) async -> UUID?
    private let releaseOfflineLease: @Sendable (UUID) async -> Void

    init(
        controlClient: UPnPControlClient = UPnPControlClient(),
        proxyServer: LocalMediaProxyServer = LocalMediaProxyServer(),
        muxer: OfflineCastMuxer = OfflineCastMuxer(),
        offlineCache: OfflineCacheService
    ) {
        self.controlClient = controlClient
        self.proxyServer = proxyServer
        self.muxer = muxer
        self.acquireOfflineLease = offlineCache.acquireFileLease
        self.releaseOfflineLease = offlineCache.releasePlayback
    }

    func makeService() -> CastService {
        CastService(
            discoverDevicesOperation: { [controlClient] timeout in
                let locations = try await SSDPDiscovery.discoverLocations(timeout: timeout)
                return await withTaskGroup(of: CastDevice?.self) { group in
                    for location in locations {
                        group.addTask {
                            try? await controlClient.fetchDeviceDescription(from: location)
                        }
                    }
                    var seen = Set<String>()
                    var devices: [CastDevice] = []
                    for await device in group {
                        if let device, seen.insert(device.id).inserted {
                            devices.append(device)
                        }
                    }
                    return devices.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                }
            },
            inspectDeviceOperation: controlClient.fetchDeviceDescription,
            startCastingOperation: { [controlClient, proxyServer, muxer, acquireOfflineLease, releaseOfflineLease] device, media in
                guard let host = LocalNetworkAddress.lanIPv4Address() else {
                    throw CastError.localNetworkUnavailable
                }
                let route: LocalMediaProxyServer.Route
                let mimeType: String
                var offlineLeaseIDs: [UUID] = []
                var muxedTempURL: URL?

                let cleanupResources: @Sendable ([UUID], URL?) async -> Void = { leaseIDs, tempURL in
                    if let tempURL {
                        await muxer.releaseOutput(at: tempURL)
                    }
                    for leaseID in leaseIDs {
                        await releaseOfflineLease(leaseID)
                    }
                }

                do {
                    switch media.source {
                    case .remoteHTTP(let url, let headers, let remoteMime):
                        let isHLS = remoteMime.localizedCaseInsensitiveContains("mpegurl")
                            || url.pathExtension.lowercased() == "m3u8"
                        route = .remoteMedia(url: url, headers: headers, mimeType: remoteMime, isHLS: isHLS)
                        mimeType = isHLS ? "application/vnd.apple.mpegurl" : remoteMime
                    case .remoteDualTrack(let videoURL, let audioURL, let headers):
                        route = .remoteDualTrack(
                            videoURL: videoURL,
                            audioURL: audioURL,
                            headers: headers,
                            startPosition: media.startPosition
                        )
                        mimeType = "video/mp4"
                    case .localFile(let url, let localMime):
                        offlineLeaseIDs = try await Self.acquireLeases(for: [url], acquire: acquireOfflineLease, release: releaseOfflineLease)
                        route = .localFile(url: url, mimeType: localMime)
                        mimeType = localMime
                    case .localDualTrack(let videoURL, let audioURL):
                        offlineLeaseIDs = try await Self.acquireLeases(for: [videoURL, audioURL], acquire: acquireOfflineLease, release: releaseOfflineLease)
                        let muxedURL = try await muxer.muxToMP4(videoURL: videoURL, audioURL: audioURL)
                        muxedTempURL = muxedURL
                        route = .localFile(url: muxedURL, mimeType: "video/mp4")
                        mimeType = "video/mp4"
                    }

                    let capturedLease = offlineLeaseIDs
                    let capturedMuxedURL = muxedTempURL
                    let proxyURL = try await proxyServer.publish(route, host: host) {
                        await cleanupResources(capturedLease, capturedMuxedURL)
                    }
                    // 资源所有权已移交 proxyServer 当前活跃路由的生命周期管理。
                    offlineLeaseIDs = []
                    muxedTempURL = nil

                    do {
                        try? await controlClient.stop(device: device)
                        try await controlClient.setAVTransportURI(
                            device: device,
                            mediaURL: proxyURL,
                            title: media.title,
                            mimeType: mimeType,
                            isLive: media.kind == .live
                        )
                        try await controlClient.play(device: device)
                    } catch {
                        let publishedSegments = proxyURL.path.split(separator: "/").map(String.init)
                        if publishedSegments.count >= 2, publishedSegments[0] == "cast" {
                            await proxyServer.revoke(token: publishedSegments[1])
                        }
                        throw error
                    }
                } catch {
                    await cleanupResources(offlineLeaseIDs, muxedTempURL)
                    throw error
                }

                if media.kind.supportsSeeking, !media.source.usesServerSideTimeSeek, media.startPosition >= 3 {
                    // 部分电视起播后需短暂进入 PLAYING/TRANSITIONING 状态才接受 Seek。
                    try? await Task.sleep(for: .milliseconds(500))
                    try? await controlClient.seek(device: device, to: media.startPosition)
                }
            },
            playOperation: controlClient.play,
            pauseOperation: controlClient.pause,
            stopOperation: controlClient.stop,
            seekOperation: controlClient.seek,
            positionInfoOperation: controlClient.positionInfo,
            transportStateOperation: controlClient.transportState,
            volumeOperation: controlClient.volume,
            setVolumeOperation: controlClient.setVolume,
            stopServerOperation: { [proxyServer, muxer] in
                await proxyServer.stop()
                await muxer.cleanup()
            }
        )
    }

    static func acquireLeases(
        for urls: [URL],
        acquire: @Sendable (URL) async -> UUID?,
        release: @Sendable (UUID) async -> Void
    ) async throws -> [UUID] {
        var leases: [UUID] = []
        for url in urls {
            guard let lease = await acquire(url) else {
                for acquired in leases { await release(acquired) }
                throw CastError.mediaUnavailable("离线视频文件不可用，请重新下载后再投屏")
            }
            leases.append(lease)
        }
        return leases
    }
}

extension LiveStreamCandidate {
    func castRequest(mediaID: String, title: String, subtitle: String, roomID: Int) -> CastMediaRequest {
        let defaults = ["Referer": "https://live.bilibili.com/\(roomID)", "User-Agent": BiliHeaders.userAgent]
        let source = CastMediaSource.remoteHTTP(
            url: url, headers: headers.merging(defaults) { supplied, _ in supplied },
            mimeType: isHLS ? "application/vnd.apple.mpegurl" : "video/x-flv"
        )
        return CastMediaRequest(id: mediaID, title: title, subtitle: subtitle, kind: .live, source: source)
    }
}
