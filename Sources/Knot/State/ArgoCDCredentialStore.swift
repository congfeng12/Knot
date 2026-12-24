import Foundation
import PlatformKit

/// Argo CD 访问令牌存储：仅保存到 macOS 钥匙串，不写入项目配置或 UserDefaults。
enum ArgoCDCredentialStore {
    private static let keychain = KeychainStore(service: "com.knot.gitclient.argocd")
    private static let account = "accessToken"

    static func token() -> String? {
        guard let value = keychain.value(for: account)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !value.isEmpty else {
            return nil
        }
        return value
    }

    static func save(token: String) throws {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        try keychain.set(value, for: account)
    }

    static func remove() {
        keychain.remove(account: account)
    }
}
