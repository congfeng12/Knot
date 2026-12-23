import Foundation
import PlatformKit

/// Drone 访问令牌存储：只保存到 macOS 钥匙串，不进入项目配置或 UserDefaults。
enum DroneCredentialStore {
    private static let keychain = KeychainStore(service: "com.knot.gitclient.drone")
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
