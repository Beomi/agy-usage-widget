import Foundation
import Security

/// Abstraction over macOS Keychain access so auth providers can be tested without Keychain prompts.
public protocol KeychainReading: Sendable {
    func load(service: String, account: String) -> Data?
}

/// Thin wrapper around Security.framework Generic Password Keychain items.
public final class KeychainStore: KeychainReading, Sendable {
    public static let appService = "com.beomi.AgyUsageWidget.oauth"
    public static let oauthTokenAccount = "oauth_token"
    public static let oauthClientConfigAccount = "oauth_client_config"

    public static let externalAntigravityService = "gemini"
    public static let externalAntigravityAccount = "antigravity"

    public static let shared = KeychainStore()

    public init() {}

    public func save(service: String, account: String, data: Data) throws {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]

        let status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.unhandledStatus(addStatus)
            }
        } else if status != errSecSuccess {
            throw KeychainError.unhandledStatus(status)
        }
    }

    public func load(service: String, account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: kCFBooleanTrue as Any,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else {
            return nil
        }
        return result as? Data
    }

    public func delete(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    public enum KeychainError: LocalizedError, Sendable {
        case unhandledStatus(OSStatus)

        public var errorDescription: String? {
            switch self {
            case .unhandledStatus(let status):
                if let message = SecCopyErrorMessageString(status, nil) as String? {
                    return "Keychain error (\(status)): \(message)"
                }
                return "Keychain error (\(status))"
            }
        }
    }
}
