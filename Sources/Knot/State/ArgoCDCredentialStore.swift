import Foundation
import PlatformKit

/// Argo CD 访问令牌存储：仅保存到 macOS 钥匙串，不写入项目配置或 UserDefaults。
enum ArgoCDCredentialStore {
    private static let keychain = KeychainStore(service: "com.knot.gitclient.argocd")
    private static let legacyAccount = "accessToken"

    private static func account(for configID: UUID) -> String {
        configID == ReleaseArgoCDConfiguration.legacyID
            ? legacyAccount
            : "config.\(configID.uuidString.lowercased())"
    }

    static func token() -> String? {
        token(for: ReleaseArgoCDConfiguration.legacyID)
    }

    static func token(for configID: UUID) -> String? {
        guard let value = keychain.value(for: account(for: configID))?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !value.isEmpty else {
            return nil
        }
        return value
    }

    static func save(token: String) throws {
        try save(token: token, for: ReleaseArgoCDConfiguration.legacyID)
    }

    static func save(token: String, for configID: UUID) throws {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        try keychain.set(value, for: account(for: configID))
    }

    static func remove() {
        remove(configID: ReleaseArgoCDConfiguration.legacyID)
    }

    static func remove(configID: UUID) {
        keychain.remove(account: account(for: configID))
    }
}
