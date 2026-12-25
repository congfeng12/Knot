import Foundation
import PlatformKit

/// GitHub personal access token storage.
///
/// The token is kept in the unified encrypted credential vault, never in
/// UserDefaults or a repository config. Only the non-secret login name is
/// remembered so Settings can show which account is connected before
/// verifying it again.
enum GitHubCredentialStore {
    private static let keychain = KeychainStore(service: "com.knot.gitclient.github")
    private static let account = "personalAccessToken"
    private static let loginKey = "settings.githubLogin"

    static func token() -> String? {
        guard let value = keychain.value(for: account)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !value.isEmpty
        else { return nil }
        return value
    }

    static func save(token: String) throws {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        try keychain.set(value, for: account)
    }

    static func remove() {
        keychain.remove(account: account)
        UserDefaults.standard.removeObject(forKey: loginKey)
    }

    static var login: String? {
        get {
            let value = UserDefaults.standard.string(forKey: loginKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }
        set {
            if let newValue, !newValue.isEmpty {
                UserDefaults.standard.set(newValue, forKey: loginKey)
            } else {
                UserDefaults.standard.removeObject(forKey: loginKey)
            }
        }
    }
}

struct GitHubAccount: Sendable, Equatable {
    let login: String
    let name: String?
    let email: String?
}

enum GitHubAuthError: LocalizedError, Sendable {
    case notConfigured
    case unauthorized
    case httpStatus(Int, String?)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return L10n.t("请先保存 GitHub 访问令牌。")
        case .unauthorized:
            return L10n.t("GitHub 令牌无效或已过期。")
        case .httpStatus(let code, let message):
            if let message, !message.isEmpty {
                return L10n.tFormat("GitHub 返回 HTTP %d：%@", code, message)
            }
            return L10n.tFormat("GitHub 返回 HTTP %d", code)
        case .invalidResponse:
            return L10n.t("无法解析 GitHub 的响应。")
        }
    }
}

/// Verifies a token with GitHub's REST API. This is deliberately read-only:
/// it never creates, edits, or deletes anything on the account.
enum GitHubAccountService {
    private static let endpoint: URL? = URLComponents(
        string: "https://api.github.com/user"
    )?.url

    static func verify(token: String) async throws -> GitHubAccount {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw GitHubAuthError.notConfigured }
        guard let endpoint else { throw GitHubAuthError.invalidResponse }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(
            "Knot/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")",
            forHTTPHeaderField: "User-Agent"
        )

        let (data, http) = try await HTTPResponseReader.read(request, maxBytes: 1024 * 1024)
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 { throw GitHubAuthError.unauthorized }
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
            throw GitHubAuthError.httpStatus(http.statusCode, message)
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let login = object["login"] as? String,
              !login.isEmpty
        else {
            throw GitHubAuthError.invalidResponse
        }
        return GitHubAccount(
            login: login,
            name: object["name"] as? String,
            email: object["email"] as? String
        )
    }
}