import Foundation
import Security

/// Error surfaced by `KeychainStore`.
public struct KeychainError: Error, LocalizedError, Sendable {
    public let status: OSStatus
    public let operation: String

    public init(status: OSStatus, operation: String) {
        self.status = status
        self.operation = operation
    }

    public var errorDescription: String? {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "未知错误"
        return "钥匙串\(operation)失败（\(status)）：\(message)"
    }
}

/// Thin wrapper around the macOS Keychain for app-owned secrets (AI provider
/// keys, integration tokens).
///
/// Entries are generic passwords scoped by `service`, stored with
/// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` so they never sync to iCloud
/// and are unreadable while the device is locked. Updating an entry deletes the
/// previous item first, which keeps behaviour deterministic across the modern
/// (data-protection) and legacy file-based keychains.
public struct KeychainStore {
    public let service: String

    public init(service: String) {
        self.service = service
    }

    /// Stores `value` for `account`, replacing any previous value.
    public func set(_ value: String, for account: String) throws {
        remove(account: account)

        var query = baseQuery(account: account, dataProtection: true)
        query[kSecValueData as String] = Data(value.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        var status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecMissingEntitlement || status == errSecParam {
            // Unsigned / non-entitled processes cannot use the data-protection
            // keychain; fall back to the legacy login keychain.
            var legacyQuery = baseQuery(account: account, dataProtection: false)
            legacyQuery[kSecValueData as String] = Data(value.utf8)
            status = SecItemAdd(legacyQuery as CFDictionary, nil)
        }

        guard status == errSecSuccess else {
            throw KeychainError(status: status, operation: "写入")
        }
    }

    /// Reads the stored value and distinguishes "not found" from a real
    /// Keychain failure. Callers that can show an error (Settings, AI setup)
    /// should use this method instead of the convenience `value(for:)`.
    public func read(for account: String) throws -> String? {
        var firstError: KeychainError?
        for dataProtection in [true, false] {
            do {
                if let value = try copyValue(account: account, dataProtection: dataProtection) {
                    return value
                }
            } catch let error as KeychainError {
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
        return nil
    }

    /// Convenience wrapper for callers that only need best-effort reads.
    /// It returns `nil` for both "not found" and read failures; do not use it
    /// when the UI must explain a Keychain problem.
    public func value(for account: String) -> String? {
        (try? read(for: account)) ?? nil
    }

    /// Removes the stored value. Missing items are ignored.
    public func remove(account: String) {
        for dataProtection in [true, false] {
            let query = baseQuery(account: account, dataProtection: dataProtection)
            _ = SecItemDelete(query as CFDictionary)
        }
    }

    // MARK: - Internals

    private func baseQuery(account: String, dataProtection: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if dataProtection {
            query[kSecUseDataProtectionKeychain as String] = true
        }
        return query
    }

    private func copyValue(account: String, dataProtection: Bool) throws -> String? {
        var query = baseQuery(account: account, dataProtection: dataProtection)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw KeychainError(status: status, operation: "读取")
        }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw KeychainError(status: errSecDecode, operation: "读取")
        }
        return value
    }
}
