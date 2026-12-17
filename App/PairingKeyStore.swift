import Foundation
import Security

/// 1:1 port of `com.reawork.tftpatcher.PairingKeyStore`.
///
/// Android encrypted the 16-byte key with an Android Keystore AES-GCM key and
/// stored it in SharedPreferences. iOS lets the Keychain protect the item
/// directly; the account is derived from the vehicle serial exactly like the
/// Android `preferenceKey` was derived from the device address.
final class PairingKeyStore {
    private let service = "com.ninebot.debug.pairing"

    enum Failure: Error, LocalizedError {
        case invalidKey
        case status(OSStatus)

        var errorDescription: String? {
            switch self {
            case .invalidKey: return "Pairing key must be 16 bytes"
            case .status(let code): return "Keychain error \(code)"
            }
        }
    }

    func save(_ key: [UInt8], for serial: String) throws {
        guard key.count == 16 else { throw Failure.invalidKey }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: Self.account(for: serial)
        ]
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: Data(key)] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw Failure.status(update) }
        var attributes = query
        attributes[kSecValueData as String] = Data(key)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure.status(status) }
    }

    func load(_ serial: String) -> [UInt8]? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: Self.account(for: serial),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        let bytes = [UInt8](data)
        return bytes.count == 16 ? bytes : nil
    }

    func forget(_ serial: String? = nil) throws {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        if let serial { query[kSecAttrAccount as String] = Self.account(for: serial) }
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.status(status) }
    }

    private static func account(for serial: String) -> String {
        "vehicle." + serial.uppercased()
    }
}
