import Foundation
import PlatformKit

/// Argo CD 访问令牌存储：令牌按服务地址全局共享并保存在统一加密凭据库中，
/// 不写入项目配置或 UserDefaults。不同项目引用同一 Argo CD 服务地址时复用同一个令牌。
enum ArgoCDCredentialStore {
    private static let keychain = KeychainStore(service: "com.knot.gitclient.argocd")
    private static let legacyAccount = "accessToken"

    /// 旧版按配置 ID 保存的账户名，仅用于兼容迁移旧令牌。
    private static func legacyAccount(for configID: UUID) -> String {
        configID == ReleaseArgoCDConfiguration.legacyID
            ? legacyAccount
            : "config.\(configID.uuidString.lowercased())"
    }

    /// 令牌共享账户：按规范化服务地址确定；地址为空或无效时退回配置级账户。
    static func tokenAccount(for config: ReleaseArgoCDConfiguration) -> String {
        ReleaseIntegrationCredentialScope.argoCDTokenAccount(serverURL: config.serverURL)
            ?? legacyAccount(for: config.id)
    }

    static func token(for config: ReleaseArgoCDConfiguration) -> String? {
        let account = tokenAccount(for: config)
        if let value = trimmed(keychain.value(for: account)) {
            return value
        }
        let oldAccount = legacyAccount(for: config.id)
        guard oldAccount != account,
              let legacyValue = trimmed(keychain.value(for: oldAccount)) else {
            return nil
        }
        // 旧版按配置保存的令牌自动迁移到按服务地址共享的账户。
        if (try? keychain.set(legacyValue, for: account)) != nil {
            _ = keychain.remove(account: oldAccount)
        }
        return legacyValue
    }

    static func token(forServerURL raw: String) -> String? {
        guard let account = ReleaseIntegrationCredentialScope.argoCDTokenAccount(serverURL: raw) else {
            return nil
        }
        return trimmed(keychain.value(for: account))
    }

    static func save(token: String, for config: ReleaseArgoCDConfiguration) throws {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        try keychain.set(value, for: tokenAccount(for: config))
    }

    static func remove(for config: ReleaseArgoCDConfiguration) {
        let account = tokenAccount(for: config)
        keychain.remove(account: account)
        let oldAccount = legacyAccount(for: config.id)
        if oldAccount != account {
            keychain.remove(account: oldAccount)
        }
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return value
    }
}
