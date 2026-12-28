import DiarumCore
import Foundation
import Security

/// Keeps the session in the keychain, readable after the first unlock so that
/// background syncs work, and only on this device.
enum Keychain {
    private static let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "app.diarum.client",
        kSecAttrAccount: "session",
    ]

    static var session: Session? {
        get {
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
            guard status == errSecSuccess, let data = result as? Data else { return nil }
            return try? JSONDecoder().decode(Session.self, from: data)
        }
        set {
            SecItemDelete(query as CFDictionary)
            guard let newValue, let data = try? JSONEncoder().encode(newValue) else { return }
            SecItemAdd(query.merging([
                kSecValueData: data,
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]) { $1 } as CFDictionary, nil)
        }
    }
}
