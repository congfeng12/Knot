import Foundation
import PlatformKit

/// Gitea access token storage in the unified encrypted credential vault,
/// separate from the GitHub token.
enum GiteaCredentialStore {
    private static let keychain = KeychainStore(service: "com.knot.gitclient.gitea")
    private static let account = "accessToken"
    private static let loginKey = "settings.giteaLogin"
    static let serverURLKey = "settings.gitea.serverURL"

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

struct GiteaAccount: Sendable, Equatable {
    let login: String
    let name: String?
    let email: String?
}

enum GiteaAuthError: LocalizedError, Sendable {
    case invalidServerURL
    case notConfigured
    case unauthorized
    case httpStatus(Int, String?)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return L10n.t("Gitea 服务地址无效，请填写完整的 http(s) 地址。")
        case .notConfigured:
            return L10n.t("请先保存 Gitea Access Token。")
        case .unauthorized:
            return L10n.t("Gitea Access Token 无效或权限不足。")
        case .httpStatus(let code, let message):
            if let message, !message.isEmpty {
                return L10n.tFormat("Gitea 返回 HTTP %d：%@", code, message)
            }
            return L10n.tFormat("Gitea 返回 HTTP %d", code)
        case .invalidResponse:
            return L10n.t("无法解析 Gitea 的响应。")
        }
    }
}

enum GiteaAccountService {
    static func normalizedServerURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        var base = URLComponents()
        base.scheme = scheme
        base.host = host
        base.port = components.port
        return base.url
    }

    static func verify(token: String, serverURL: String) async throws -> GiteaAccount {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw GiteaAuthError.notConfigured }
        guard let base = normalizedServerURL(serverURL) else {
            throw GiteaAuthError.invalidServerURL
        }
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        components?.percentEncodedPath = "/api/v1/user"
        guard let url = components?.url else { throw GiteaAuthError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("token \(value)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(
            "Knot/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")",
            forHTTPHeaderField: "User-Agent"
        )
        let (data, http) = try await HTTPResponseReader.read(request, maxBytes: 512 * 1024)
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 {
                let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
                if let message, !message.isEmpty {
                    throw GiteaAuthError.httpStatus(http.statusCode, message)
                }
                throw GiteaAuthError.unauthorized
            }
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
            throw GiteaAuthError.httpStatus(http.statusCode, message)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let login = object["login"] as? String,
              !login.isEmpty else {
            throw GiteaAuthError.invalidResponse
        }
        return GiteaAccount(
            login: login,
            name: object["full_name"] as? String,
            email: object["email"] as? String
        )
    }
}
