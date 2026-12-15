import Foundation
import GitKit

/// Whether the configured remote repository is publicly readable.
enum RepositoryVisibility: Equatable, Sendable {
    case publicRepo
    case privateRepo
    case unknown
}

struct RepositoryVisibilityResult: Sendable {
    let visibility: RepositoryVisibility
    /// Optional explanation shown in the project details card.
    let note: String?

    static let unknown = RepositoryVisibilityResult(visibility: .unknown, note: nil)
}

/// Detects whether a remote is public or private.
///
/// GitHub remotes use the REST API (with the stored token when present) so
/// private repositories are reported exactly. Other hosts fall back to a
/// best-effort web probe: a successful repository page is public, while an
/// auth/not-found response or a redirect to a login page means private.
enum RepositoryVisibilityService {
    private static let userAgent = "Knot/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")"

    static func detect(remoteURL: String?, token: String? = GitHubCredentialStore.token()) async -> RepositoryVisibilityResult {
        guard let remoteURL,
              let location = RemoteRepositoryLocation(remoteURL: remoteURL) else {
            return .unknown
        }
        if location.host.lowercased() == "github.com" {
            return await detectGitHub(location: location, token: token)
        }
        return await detectViaWeb(location: location)
    }

    private static func detectGitHub(
        location: RemoteRepositoryLocation,
        token: String?
    ) async -> RepositoryVisibilityResult {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.path = "/repos/\(location.path)"
        guard let url = components.url else { return .unknown }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .unknown }
            switch http.statusCode {
            case 200..<300:
                guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let isPrivate = object["private"] as? Bool else {
                    return .unknown
                }
                return RepositoryVisibilityResult(
                    visibility: isPrivate ? .privateRepo : .publicRepo,
                    note: nil
                )
            case 404:
                // Anonymous GitHub hides private repositories behind 404, so an
                // unauthenticated 404 most likely means the repo is private.
                return RepositoryVisibilityResult(
                    visibility: .privateRepo,
                    note: L10n.t("仓库不存在或无权访问")
                )
            default:
                return .unknown
            }
        } catch {
            return .unknown
        }
    }

    private static func detectViaWeb(location: RemoteRepositoryLocation) async -> RepositoryVisibilityResult {
        guard let url = location.webURL else { return .unknown }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .unknown }
            let finalPath = (http.url?.path ?? "").lowercased()
            let loginHints = ["/login", "/sign_in", "/signin", "/users/sign_in", "/auth/"]
            let redirectedToLogin = loginHints.contains { finalPath.contains($0) }
            if redirectedToLogin {
                return RepositoryVisibilityResult(visibility: .privateRepo, note: nil)
            }
            switch http.statusCode {
            case 200..<300:
                // Some hosts serve a login form with a 200 status instead of a
                // redirect; a short HTML sniff catches that case.
                let html = String(decoding: data.prefix(4096), as: UTF8.self).lowercased()
                let looksLikeLogin = html.contains("sign in") && html.contains("password")
                return RepositoryVisibilityResult(
                    visibility: looksLikeLogin ? .privateRepo : .publicRepo,
                    note: nil
                )
            case 401, 403, 404:
                return RepositoryVisibilityResult(visibility: .privateRepo, note: nil)
            default:
                return .unknown
            }
        } catch {
            return .unknown
        }
    }
}
