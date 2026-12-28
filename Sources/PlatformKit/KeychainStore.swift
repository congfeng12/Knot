import Foundation
import Security

/// Error surfaced by `KeychainStore` legacy helpers.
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

/// 旧版 macOS 登录钥匙串条目的静默访问器。
///
/// 仅用于把旧版本按服务分散保存的凭据迁移到统一加密凭据库。所有操作都会临时
/// 关闭钥匙串用户交互（`SecKeychainSetUserInteractionAllowed(false)`），即使当前
/// 构建的签名与旧条目 ACL 不匹配，也只会得到“读取不到/删除失败”，绝不会弹出
/// 系统密码或授权窗口。
struct SystemKeychainStore: Sendable {
    /// Service namespace that isolates this app's entries from other apps.
    let service: String

    init(service: String) {
        self.service = service
    }

    /// 静默读取旧条目；任何需要用户输入密码或授权的场景都直接返回 nil。
    func readSilently(for account: String) -> String? {
        Self.withUserInteractionDisabled {
            for dataProtection in [true, false] {
                if let value = copyValueSilently(account: account, dataProtection: dataProtection) {
                    return value
                }
            }
            return nil
        }
    }

    /// 静默删除旧条目；不存在或无权访问时返回 false，不抛出错误也不弹窗。
    @discardableResult
    func removeSilently(account: String) -> Bool {
        Self.withUserInteractionDisabled {
            var removed = false
            for dataProtection in [true, false] {
                let query = baseQuery(account: account, dataProtection: dataProtection)
                let status = SecItemDelete(query as CFDictionary)
                if status == errSecSuccess {
                    removed = true
                }
            }
            return removed
        }
    }

    // MARK: - Internals

    private static let interactionLock = NSLock()

    /// 串行执行并临时禁止钥匙串弹出任何可选交互窗口，结束后恢复原设置。
    private static func withUserInteractionDisabled<T>(_ body: () -> T) -> T {
        interactionLock.lock()
        defer { interactionLock.unlock() }
        var previous = DarwinBoolean(true)
        let hadPrevious = SecKeychainGetUserInteractionAllowed(&previous) == errSecSuccess
        SecKeychainSetUserInteractionAllowed(false)
        defer {
            SecKeychainSetUserInteractionAllowed(hadPrevious ? previous.boolValue : true)
        }
        return body()
    }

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

    private func copyValueSilently(account: String, dataProtection: Bool) -> String? {
        var query = baseQuery(account: account, dataProtection: dataProtection)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return nil }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        return value
    }
}

// MARK: - Unified credential vault facade

/// Vault-backed store compatible with the former Keychain API.
///
/// Existing call sites keep using `set` / `read` / `value` / `remove` with a
/// service namespace. New values are written into the shared AES-GCM vault so
/// every project and every token is protected by one locally stored master key.
/// Entries written by older versions remain readable when they can be read
/// without any system prompt, and are migrated into the vault automatically.
public struct KeychainStore: Sendable {
    /// Logical namespace that isolates this app's entries.
    public let service: String
    private let vault: CredentialVault
    private let legacy: SystemKeychainStore

    public init(service: String, vault: CredentialVault = .shared) {
        self.service = service
        self.vault = vault
        self.legacy = SystemKeychainStore(service: service)
    }

    /// Stores `value` for `account`, replacing any previous value.
    public func set(_ value: String, for account: String) throws {
        try self.vault.set(value, service: self.service, account: account)
    }

    /// Reads the value, migrating a legacy per-service entry into the shared
    /// vault when that entry can be read without showing any password prompt.
    public func read(for account: String) throws -> String? {
        if let value = try self.vault.read(service: self.service, account: account) {
            return value
        }
        guard let legacyValue = self.legacy.readSilently(for: account)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !legacyValue.isEmpty else {
            return nil
        }
        // 首次访问旧版条目时迁移到统一凭据库；迁移失败仍返回旧值，避免阻断当前操作。
        do {
            try self.vault.set(legacyValue, service: self.service, account: account)
            _ = self.legacy.removeSilently(account: account)
        } catch {
            // 保留旧条目作为回退；下次访问会再次尝试迁移。
        }
        return legacyValue
    }

    /// Convenience wrapper for callers that only need best-effort reads.
    public func value(for account: String) -> String? {
        (try? self.read(for: account)) ?? nil
    }

    /// Removes the stored value from the vault and best-effort removes any
    /// legacy entry without ever prompting for a password.
    @discardableResult
    public func remove(account: String) -> Bool {
        do {
            try self.removeChecked(account: account)
            return true
        } catch {
            return false
        }
    }

    /// Removes the vault entry and surfaces real vault failures so callers can
    /// avoid reporting a false removal success.
    public func removeChecked(account: String) throws {
        try self.vault.remove(service: self.service, account: account)
        _ = self.legacy.removeSilently(account: account)
    }
}