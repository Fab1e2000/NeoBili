import Foundation

/// 按业务拆分的 Data 端点适配器，供 Live*Service 调用；传输由 APIClient 负责。
struct BiliAPI: Sendable {
    let client: APIClient
    let identity: DeviceIdentity
}
