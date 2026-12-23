import Foundation
import GitKit
import PlatformKit

/// 将已保存的 Gitea Access Token 用于匹配的 Gitea HTTP(S) 远端 Git 认证，
/// 避免推送依赖时效很短的 `git credential cache` 或触发无法交互的终端提示。
enum GiteaGitCredential {
    /// 作为 GitCredentialProvider 传入 GitKit，仅匹配已配置的 Gitea 地址时读取令牌。
    static let provider: GitCredentialProvider = { remoteURL in
        await GiteaGitCredential.credential(for: remoteURL)
    }

    static func credential(for remoteURL: String) async -> GitHTTPCredential? {
        guard let remote = RemoteRepositoryLocation(remoteURL: remoteURL),
              remote.scheme == "https" || remote.scheme == "http" else {
            return nil
        }
        let configured = (UserDefaults.standard.string(forKey: GiteaCredentialStore.serverURLKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !configured.isEmpty,
              let server = GiteaAccountService.normalizedServerURL(configured),
              let serverScheme = server.scheme?.lowercased(),
              serverScheme == remote.scheme,
              let serverHost = server.host?.lowercased(),
              serverHost == remote.host.lowercased(),
              Self.effectivePort(server, scheme: serverScheme) == Self.effectivePort(for: remote)
        else {
            return nil
        }
        let token = await Task.detached(priority: .utility) {
            GiteaCredentialStore.token()
        }.value
        guard let token, !token.isEmpty else { return nil }
        // Gitea HTTP Basic 认证会将密码作为令牌校验，用户名可沿用已缓存账号名。
        let username = GiteaCredentialStore.login ?? "oauth2"
        return GitHTTPCredential(
            username: username,
            password: token,
            allowedHost: serverHost
        )
    }

    private static func effectivePort(_ url: URL, scheme: String) -> Int {
        url.port ?? (scheme == "http" ? 80 : 443)
    }

    private static func effectivePort(for remote: RemoteRepositoryLocation) -> Int {
        remote.port ?? (remote.scheme == "http" ? 80 : 443)
    }
}
