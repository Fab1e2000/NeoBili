import NeoBiliDomain
import Foundation

final class UPnPControlClient: Sendable {
    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 6
            config.timeoutIntervalForResource = 12
            config.waitsForConnectivity = false
            self.session = URLSession(configuration: config)
        }
    }

    func fetchDeviceDescription(from location: URL) async throws -> CastDevice {
        var request = URLRequest(url: location)
        request.timeoutInterval = 5
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CastError.transportFailed(String(localized: "无法读取投屏设备描述信息"))
        }
        return try DLNAXMLCodec.parseDeviceDescription(data, location: location)
    }

    func setAVTransportURI(device: CastDevice, mediaURL: URL, title: String, mimeType: String, isLive: Bool) async throws {
        let metadata = DLNAXMLCodec.buildDIDLMetadata(title: title, mediaURL: mediaURL, mimeType: mimeType, isLive: isLive)
        try await transport("SetAVTransportURI", device: device, arguments: [
            ("CurrentURI", DLNAXMLCodec.escapeXML(mediaURL.absoluteString)),
            ("CurrentURIMetaData", DLNAXMLCodec.escapeXML(metadata))
        ])
    }

    func play(device: CastDevice) async throws {
        try await transport("Play", device: device, arguments: [("Speed", "1")])
    }

    func pause(device: CastDevice) async throws {
        try await transport("Pause", device: device)
    }

    func stop(device: CastDevice) async throws {
        try await transport("Stop", device: device)
    }

    func seek(device: CastDevice, to seconds: TimeInterval) async throws {
        try await transport("Seek", device: device, arguments: [("Unit", "REL_TIME"), ("Target", DLNAXMLCodec.formatTime(seconds))])
    }

    func positionInfo(device: CastDevice) async throws -> CastPlaybackPosition {
        let data = try await transport("GetPositionInfo", device: device)
        return DLNAXMLCodec.parsePositionInfo(data)
    }

    func transportState(device: CastDevice) async throws -> CastTransportState {
        let data = try await transport("GetTransportInfo", device: device)
        return DLNAXMLCodec.parseTransportState(data)
    }

    func volume(device: CastDevice) async throws -> Int {
        let data = try await rendering("GetVolume", device: device)
        return DLNAXMLCodec.parseVolume(data) ?? 50
    }

    func setVolume(device: CastDevice, to level: Int) async throws {
        try await rendering("SetVolume", device: device, arguments: [("DesiredVolume", String(max(0, min(100, level))))])
    }

    @discardableResult
    private func transport(_ action: String, device: CastDevice, arguments: [(String, String)] = []) async throws -> Data {
        try await sendSOAP(to: device.avTransportControlURL, serviceType: DLNAXMLCodec.avTransportServiceType,
                           action: action, arguments: arguments)
    }

    @discardableResult
    private func rendering(_ action: String, device: CastDevice, arguments: [(String, String)] = []) async throws -> Data {
        guard let url = device.renderingControlURL else {
            throw CastError.transportFailed(String(localized: "当前设备不支持音量调节"))
        }
        return try await sendSOAP(to: url, serviceType: DLNAXMLCodec.renderingControlServiceType,
                                  action: action, arguments: [("Channel", "Master")] + arguments)
    }

    private func sendSOAP(to url: URL, serviceType: String, action: String, arguments: [(String, String)]) async throws -> Data {
        let body = DLNAXMLCodec.soapEnvelope(serviceType: serviceType, action: action, arguments: [("InstanceID", "0")] + arguments)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 6
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(serviceType)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        request.httpBody = Data(body.utf8)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CastError.transportFailed(String(localized: "投屏设备无响应"))
        }
        if (200..<300).contains(http.statusCode) {
            return data
        }
        if let fault = DLNAXMLCodec.parseSOAPFault(data) {
            throw CastError.soapFault(code: fault.code, message: fault.message)
        }
        throw CastError.transportFailed(String(localized: "投屏控制失败（HTTP \(http.statusCode)）"))
    }
}
