import Foundation

public struct CastService: Sendable {
    public typealias DiscoverDevicesOp = @Sendable (TimeInterval) async throws -> [CastDevice]
    public typealias InspectDeviceOp = @Sendable (URL) async throws -> CastDevice
    public typealias StartCastingOp = @Sendable (CastDevice, CastMediaRequest) async throws -> Void
    public typealias DeviceCommandOp = @Sendable (CastDevice) async throws -> Void
    public typealias SeekOp = @Sendable (CastDevice, TimeInterval) async throws -> Void
    public typealias PositionInfoOp = @Sendable (CastDevice) async throws -> CastPlaybackPosition
    public typealias TransportStateOp = @Sendable (CastDevice) async throws -> CastTransportState
    public typealias VolumeOp = @Sendable (CastDevice) async throws -> Int
    public typealias SetVolumeOp = @Sendable (CastDevice, Int) async throws -> Void
    public typealias StopServerOp = @Sendable () async -> Void

    public var discoverDevicesOperation: DiscoverDevicesOp
    public var inspectDeviceOperation: InspectDeviceOp
    public var startCastingOperation: StartCastingOp
    public var playOperation: DeviceCommandOp
    public var pauseOperation: DeviceCommandOp
    public var stopOperation: DeviceCommandOp
    public var seekOperation: SeekOp
    public var positionInfoOperation: PositionInfoOp
    public var transportStateOperation: TransportStateOp
    public var volumeOperation: VolumeOp
    public var setVolumeOperation: SetVolumeOp
    public var stopServerOperation: StopServerOp

    public func discoverDevices(timeout: TimeInterval = 3.0) async throws -> [CastDevice] { try await discoverDevicesOperation(timeout) }
    public func inspectDevice(location: URL) async throws -> CastDevice { try await inspectDeviceOperation(location) }
    public func startCasting(device: CastDevice, media: CastMediaRequest) async throws { try await startCastingOperation(device, media) }
    public func play(device: CastDevice) async throws { try await playOperation(device) }
    public func pause(device: CastDevice) async throws { try await pauseOperation(device) }
    public func stop(device: CastDevice) async throws { try await stopOperation(device) }
    public func seek(device: CastDevice, to seconds: TimeInterval) async throws { try await seekOperation(device, seconds) }
    public func positionInfo(device: CastDevice) async throws -> CastPlaybackPosition { try await positionInfoOperation(device) }
    public func transportState(device: CastDevice) async throws -> CastTransportState { try await transportStateOperation(device) }
    public func volume(device: CastDevice) async throws -> Int { try await volumeOperation(device) }
    public func setVolume(device: CastDevice, to level: Int) async throws { try await setVolumeOperation(device, max(0, min(100, level))) }
    public func stopServer() async { await stopServerOperation() }

    public init(
        discoverDevicesOperation: @escaping DiscoverDevicesOp = ServiceError.unconfiguredOp("Cast.discoverDevices"),
        inspectDeviceOperation: @escaping InspectDeviceOp = ServiceError.unconfiguredOp("Cast.inspectDevice"),
        startCastingOperation: @escaping StartCastingOp = ServiceError.unconfiguredOp("Cast.startCasting"),
        playOperation: @escaping DeviceCommandOp = ServiceError.unconfiguredOp("Cast.play"),
        pauseOperation: @escaping DeviceCommandOp = ServiceError.unconfiguredOp("Cast.pause"),
        stopOperation: @escaping DeviceCommandOp = ServiceError.unconfiguredOp("Cast.stop"),
        seekOperation: @escaping SeekOp = ServiceError.unconfiguredOp("Cast.seek"),
        positionInfoOperation: @escaping PositionInfoOp = ServiceError.unconfiguredOp("Cast.positionInfo"),
        transportStateOperation: @escaping TransportStateOp = ServiceError.unconfiguredOp("Cast.transportState"),
        volumeOperation: @escaping VolumeOp = ServiceError.unconfiguredOp("Cast.volume"),
        setVolumeOperation: @escaping SetVolumeOp = ServiceError.unconfiguredOp("Cast.setVolume"),
        stopServerOperation: @escaping StopServerOp = {}
    ) {
        self.discoverDevicesOperation = discoverDevicesOperation; self.inspectDeviceOperation = inspectDeviceOperation
        self.startCastingOperation = startCastingOperation; self.playOperation = playOperation
        self.pauseOperation = pauseOperation; self.stopOperation = stopOperation; self.seekOperation = seekOperation
        self.positionInfoOperation = positionInfoOperation; self.transportStateOperation = transportStateOperation
        self.volumeOperation = volumeOperation; self.setVolumeOperation = setVolumeOperation
        self.stopServerOperation = stopServerOperation
    }
}
