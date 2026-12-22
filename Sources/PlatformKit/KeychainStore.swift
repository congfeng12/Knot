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
/// and are unreadable while the device is locked. Updates use `SecItemUpdate`
/// first, falling back to `SecItemAdd`, so a failed write cannot erase the
/// previous credential.
public struct KeychainStore: Sendable {
    /// Service namespace that isolates this app's entries from other apps.
    public let service: String

    public init(service: String) {
        self.service = service
    }

    /// Stores `value` for `account`, replacing any previous value.
    ///
    /// Uses `SecItemUpdate` before `SecItemAdd`: deleting first would lose the
    /// old credential if the new write fails (locked keychain, denied access,
    /// or a changed signing identity).
    public func set(_ value: String, for account: String) throws {
        let data = Data(value.utf8)
        var lastError: KeychainError?

        for dataProtection in [true, false] {
            var query = baseQuery(account: account, dataProtection: dataProtection)
            let attributes: [String: Any] = [
                kSecValueData as String: data,
            ]
            var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)

            if status == errSecItemNotFound {
                query[kSecValueData as String] = data
                query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                status = SecItemAdd(query as CFDictionary, nil)
            }

            if status == errSecSuccess { return }
            lastError = KeychainError(status: status, operation: "写入")

            // Unsigned / non-entitled processes cannot use the data-protection
            // keychain; try the legacy login keychain next.
            if dataProtection,
               status != errSecMissingEntitlement,
               status != errSecParam,
               status != errSecInteractionNotAllowed {
                break
            }
        }

        throw lastError ?? KeychainError(status: errSecInternalError, operation: "写入")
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
                // 无 Data Protection 权限属于预期降级场景：应使用旧版登录钥匙串的结果，
                // 不应把 -34018/errSecParam 当作真实读取失败抛给界面。
                if !(dataProtection && Self.isUnavailableDataProtectionStatus(error.status)) {
                    firstError = firstError ?? error
                }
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
    @discardableResult
    public func remove(account: String) -> Bool {
        do {
            try removeChecked(account: account)
            return true
        } catch {
            return false
        }
    }

    /// Removes the stored value, surfacing real Keychain failures (locked or
    /// denied access) so callers can avoid reporting a false success.
    public func removeChecked(account: String) throws {
        var lastError: KeychainError?
        for dataProtection in [true, false] {
            let query = baseQuery(account: account, dataProtection: dataProtection)
            let status = SecItemDelete(query as CFDictionary)
            if status == errSecSuccess || status == errSecItemNotFound { continue }
            // 未签入 Data Protection 权限的构建无法访问该钥匙串；旧版登录钥匙串
            // 删除成功（或本就不存在）时应视为删除成功，不能残留 -34018 报错。
            if dataProtection && Self.isUnavailableDataProtectionStatus(status) { continue }
            lastError = KeychainError(status: status, operation: "删除")
        }
        if let lastError { throw lastError }
    }

    /// `kSecUseDataProtectionKeychain` 在无钥匙串权限的构建上会直接返回
    /// -34018（errSecMissingEntitlement）或参数错误；这种情况需要回退旧版钥匙串。
    private static func isUnavailableDataProtectionStatus(_ status: OSStatus) -> Bool {
        status == errSecMissingEntitlement || status == errSecParam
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
