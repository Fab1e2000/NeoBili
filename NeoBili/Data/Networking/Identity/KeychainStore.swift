import Foundation
import os
import Security
import Synchronization

/// Keychain 存取封装，用于登录凭据和服务端票据；普通设备偏好保存在 UserDefaults。
enum KeychainStore {
    private static let service = AppNetwork.isRegression ? "com.elsterlee.NeoBili.regression" : "com.elsterlee.NeoBili"
    private static let logger = Logger(subsystem: "com.elsterlee.NeoBili", category: "KeychainStore")
    static var accessibleAttribute: CFString { kSecAttrAccessibleWhenUnlockedThisDeviceOnly }

    /// 写入 `nil` 等价于删除该条目；返回底层 `OSStatus` 是否成功。
    @discardableResult
    static func set(_ value: String?, for key: String) -> Bool {
        var query = baseQuery(for: key)
        if let value {
            let data = Data(value.utf8)
            let update: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: accessibleAttribute
            ]
            let updateStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)
            if updateStatus == errSecSuccess {
                return true
            }
            if updateStatus != errSecItemNotFound {
                logger.error("SecItemUpdate failed for key \(key, privacy: .public) with OSStatus \(updateStatus)")
                return false
            }
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = accessibleAttribute
            let addStatus = SecItemAdd(query as CFDictionary, nil)
            if addStatus != errSecSuccess {
                logger.error("SecItemAdd failed for key \(key, privacy: .public) with OSStatus \(addStatus)")
                return false
            }
            return true
        } else {
            let deleteStatus = SecItemDelete(query as CFDictionary)
            if deleteStatus != errSecSuccess && deleteStatus != errSecItemNotFound {
                logger.error("SecItemDelete failed for key \(key, privacy: .public) with OSStatus \(deleteStatus)")
                return false
            }
            return true
        }
    }

    static func string(for key: String) -> String? {
        var query = baseQuery(for: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else {
            if status != errSecItemNotFound {
                logger.error("SecItemCopyMatching failed for key \(key, privacy: .public) with OSStatus \(status)")
            }
            return nil
        }
        guard let data = result as? Data,
              let string = String(data: data, encoding: .utf8)
        else { return nil }
        return string
    }

    private static func baseQuery(for key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
    }
}

/// Injectable credential storage. Each memory instance has independent lifetime and contents.
public struct CredentialStorage: Sendable {
    var read: @Sendable (String) -> String?
    var write: @Sendable (String?, String) -> Void

    public static let keychain = CredentialStorage(read: { KeychainStore.string(for: $0) },
                                            write: { _ = KeychainStore.set($0, for: $1) })
    public static func memory() -> CredentialStorage {
        let values = Mutex<[String: String]>([:])
        return CredentialStorage(read: { key in values.withLock { $0[key] } },
                                 write: { value, key in values.withLock { $0[key] = value } })
    }
}
