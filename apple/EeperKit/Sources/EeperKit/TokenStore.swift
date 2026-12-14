// SPDX-License-Identifier: MIT

import Foundation
import Security

/// Where the API token is kept between launches.
public protocol TokenStore {
    var token: String? { get nonmutating set }
}

/// The API token, kept in the keychain rather than in UserDefaults.
public struct KeychainTokenStore: TokenStore {
    let service: String
    let account = "api-token"

    /// - Parameter service: the keychain item's service name. The default is the Apple TV
    ///   app's: changing it would sign every installed TV out. Another app passes its own.
    public init(service: String = "eeper.tv") {
        self.service = service
    }

    public var token: String? {
        get {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            var result: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
                  let data = result as? Data
            else { return nil }
            return String(data: data, encoding: .utf8)
        }
        nonmutating set {
            let match: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ]
            SecItemDelete(match as CFDictionary)
            guard let newValue else { return }
            var add = match
            add[kSecValueData as String] = Data(newValue.utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}
