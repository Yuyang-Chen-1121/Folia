import FoliaCore
import Foundation
import Security

public struct GoogleOAuthTokens: Codable, Hashable, Sendable {
    public var accessToken: String
    public var refreshToken: String
    public var expiresAt: Date
    public var accountEmail: String?

    public init(
        accessToken: String,
        refreshToken: String,
        expiresAt: Date,
        accountEmail: String? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.accountEmail = accountEmail
    }

    public var isExpired: Bool {
        Date().addingTimeInterval(60) >= expiresAt
    }
}

public protocol TokenStorage: Sendable {
    func saveTokens(_ tokens: GoogleOAuthTokens) throws
    func loadTokens() throws -> GoogleOAuthTokens?
    func deleteTokens() throws
}

/// Production macOS Keychain storage for Google OAuth 2.0 Access & Refresh Tokens.
public struct MacOSKeychainStore: TokenStorage {
    private let service: String
    private let account: String

    public init(service: String = "com.folia.app.gdrive.oauth", account: String = "primary") {
        self.service = service
        self.account = account
    }

    public func saveTokens(_ tokens: GoogleOAuthTokens) throws {
        let data = try JSONEncoder().encode(tokens)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw FoliaError.syncFailed("Keychain save failed (OSStatus \(addStatus))")
            }
        } else if updateStatus != errSecSuccess {
            throw FoliaError.syncFailed("Keychain update failed (OSStatus \(updateStatus))")
        }
    }

    public func loadTokens() throws -> GoogleOAuthTokens? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw FoliaError.syncFailed("Keychain read failed (OSStatus \(status))")
        }
        return try JSONDecoder().decode(GoogleOAuthTokens.self, from: data)
    }

    public func deleteTokens() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw FoliaError.syncFailed("Keychain delete failed (OSStatus \(status))")
        }
    }
}

public final class InMemoryTokenStore: TokenStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: GoogleOAuthTokens?

    public init(initial: GoogleOAuthTokens? = nil) {
        self.tokens = initial
    }

    public func saveTokens(_ tokens: GoogleOAuthTokens) throws {
        lock.withLock { self.tokens = tokens }
    }

    public func loadTokens() throws -> GoogleOAuthTokens? {
        lock.withLock { self.tokens }
    }

    public func deleteTokens() throws {
        lock.withLock { self.tokens = nil }
    }
}
