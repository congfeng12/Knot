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
    /// Localization key (not a translated string) so the overlay can re-render
    /// the note if the interface language changes while it is open.
    let noteKey: String?

    static let unknown = RepositoryVisibilityResult(visibility: .unknown, noteKey: nil)
}

/// Restricts redirects to the same host so a repo-controlled URL cannot bounce
/// an unauthenticated probe toward another internal service.
private final class SameHostRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let allowedHost: String

    init(allowedHost: String) {
        self.allowedHost = allowedHost.lowercased()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let host = request.url?.host?.lowercased(), host == allowedHost else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

/// Detects whether a remote is public or private.
///
/// GitHub remotes use the REST API (with the stored token when present) so
/// private repositories are reported exactly. Other hosts fall back to a
/// bounded web probe: a successful repository page is public, while an
/// auth/not-found response or a login page means private.
private actor VisibilityCache {
    static let shared = VisibilityCache()
    private struct Entry {
        let result: RepositoryVisibilityResult
        let date: Date
    }
    private var entries: [String: Entry] = [:]
    private let ttl: TimeInterval = 300

    func get(_ key: String, now: Date = Date()) -> RepositoryVisibilityResult? {
        guard let entry = entries[key] else { return nil }
        if now.timeIntervalSince(entry.date) > ttl {
            entries.removeValue(forKey: key)
            return nil
        }
        return entry.result
    }

    func set(_ key: String, result: RepositoryVisibilityResult, now: Date = Date()) {
        if entries.count > 64 {
            entries = entries.filter { now.timeIntervalSince($0.value.date) <= ttl }
            if entries.count > 64 {
                let oldest = entries.min { $0.value.date < $1.value.date }?.key
                if let oldest { entries.removeValue(forKey: oldest) }
            }
        }
        entries[key] = Entry(result: result, date: now)
    }
}

enum RepositoryVisibilityService {
    private static let userAgent = "Knot/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")"
    private static let maxProbeBytes = 4096

    static func detect(remoteURL: String?, token: String? = nil) async -> RepositoryVisibilityResult {
        guard let remoteURL,
              let location = RemoteRepositoryLocation(remoteURL: remoteURL) else {
            return .unknown
        }
        if isPrivateHost(location.host) {
            return .unknown
        }
        let resolvedToken: String?
        if let token {
            resolvedToken = token
        } else {
            resolvedToken = await Task.detached(priority: .utility) {
                GitHubCredentialStore.token()
            }.value
        }
        let key = "\(remoteURL)|\(resolvedToken?.isEmpty == false ? "auth" : "anon")"
        if let cached = await VisibilityCache.shared.get(key) {
            return cached
        }
        let result: RepositoryVisibilityResult
        if location.host.lowercased() == "github.com" {
            result = await detectGitHub(location: location, token: resolvedToken)
        } else {
            result = await detectViaWeb(location: location)
        }
        await VisibilityCache.shared.set(key, result: result)
        return result
    }

    private static func detectGitHub(
        location: RemoteRepositoryLocation,
        token: String?
    ) async -> RepositoryVisibilityResult {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.percentEncodedPath = "/repos/\(encodedPath(location.path))"
        guard let url = components.url else { return .unknown }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let hasToken = token?.isEmpty == false
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return await self.webFallback(location: location, apiNoteKey: nil)
            }
            switch http.statusCode {
            case 200..<300:
                guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let isPrivate = object["private"] as? Bool else {
                    return await self.webFallback(location: location, apiNoteKey: nil)
                }
                return RepositoryVisibilityResult(
                    visibility: isPrivate ? .privateRepo : .publicRepo,
                    noteKey: nil
                )
            case 404:
                // Anonymous GitHub hides private repositories behind 404. With
                // a token the repository may simply not exist or be renamed.
                // When a token is invalid/rate-limited, the web page can still
                // distinguish a public repository from a private/nonexistent one.
                let web = await detectViaWeb(location: location)
                if web.visibility == .publicRepo { return web }
                return RepositoryVisibilityResult(
                    visibility: hasToken ? .unknown : .privateRepo,
                    noteKey: "仓库不存在或无权访问"
                )
            default:
                // Rate-limited/invalid-token API responses (401/403/429) and
                // temporary API outages should not hide the visibility of a
                // public repository; fall back to the bounded web probe.
                return await self.webFallback(location: location, apiNoteKey: "无法访问远端仓库")
            }
        } catch {
            return await self.webFallback(location: location, apiNoteKey: "无法访问远端仓库")
        }
    }

    private static func webFallback(
        location: RemoteRepositoryLocation,
        apiNoteKey: String?
    ) async -> RepositoryVisibilityResult {
        let web = await detectViaWeb(location: location)
        if web.visibility != .unknown { return web }
        return RepositoryVisibilityResult(visibility: .unknown, noteKey: apiNoteKey)
    }

    private static func detectViaWeb(location: RemoteRepositoryLocation) async -> RepositoryVisibilityResult {
        guard let url = location.webURL else { return .unknown }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

        do {
            let (data, http) = try await limitedBody(
                for: request,
                allowedHost: location.host
            )
            let finalPath = (http.url?.path ?? "").lowercased()
            let loginHints = [
                "/login", "/sign_in", "/signin", "/users/sign_in", "/auth/",
                "/account/login", "/session/new",
            ]
            let redirectedToLogin = loginHints.contains { finalPath.contains($0) }
            if redirectedToLogin {
                return RepositoryVisibilityResult(visibility: .privateRepo, noteKey: nil)
            }
            switch http.statusCode {
            case 200..<300:
                // Some hosts serve a login form with a 200 status instead of a
                // redirect; a short multilingual HTML sniff catches that case.
                let html = String(decoding: data, as: UTF8.self).lowercased()
                let hasLoginWord = html.contains("sign in")
                    || html.contains("signin")
                    || html.contains("log in")
                    || html.contains("登录")
                    || html.contains("登入")
                let hasPasswordWord = html.contains("password")
                    || html.contains("passwd")
                    || html.contains("密码")
                let looksLikeLogin = hasLoginWord && hasPasswordWord
                return RepositoryVisibilityResult(
                    visibility: looksLikeLogin ? .privateRepo : .publicRepo,
                    noteKey: nil
                )
            case 401, 403, 404:
                return RepositoryVisibilityResult(visibility: .privateRepo, noteKey: nil)
            default:
                return RepositoryVisibilityResult(
                    visibility: .unknown,
                    noteKey: "无法访问远端仓库"
                )
            }
        } catch {
            return RepositoryVisibilityResult(
                visibility: .unknown,
                noteKey: "无法访问远端仓库"
            )
        }
    }

    /// Streams at most `maxProbeBytes` of the response body and rejects
    /// cross-host redirects. The session is invalidated before returning so
    /// the remaining body is never downloaded.
    private static func limitedBody(
        for request: URLRequest,
        allowedHost: String
    ) async throws -> (Data, HTTPURLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = request.timeoutInterval
        configuration.timeoutIntervalForResource = max(request.timeoutInterval, 1) + 2
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let guardDelegate = SameHostRedirectGuard(allowedHost: allowedHost)
        let session = URLSession(
            configuration: configuration,
            delegate: guardDelegate,
            delegateQueue: nil
        )
        defer { session.invalidateAndCancel() }

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        var data = Data()
        data.reserveCapacity(maxProbeBytes)
        for try await byte in bytes {
            data.append(byte)
            if data.count >= maxProbeBytes { break }
        }
        return (data, http)
    }

    /// Avoid probing loopback, link-local and private network literals that a
    /// repository's remote config could point at.
    static func isPrivateHost(_ host: String) -> Bool {
        let lower = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if lower == "localhost" || lower.hasSuffix(".local") || lower.hasSuffix(".localdomain") {
            return true
        }
        if lower == "::1" || lower == "0.0.0.0" {
            return true
        }
        if lower.contains(":") {
            if lower.hasPrefix("fc") || lower.hasPrefix("fd") || lower.hasPrefix("fe80:") {
                return true
            }
            return false
        }
        let parts = lower.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var octets: [Int] = []
        for part in parts {
            guard let value = Int(part), (0...255).contains(value) else { return false }
            octets.append(value)
        }
        switch octets[0] {
        case 0, 10, 127:
            return true
        case 100:
            return (64...127).contains(octets[1])
        case 169:
            return octets[1] == 254
        case 172:
            return (16...31).contains(octets[1])
        case 192:
            return octets[1] == 168
        default:
            return octets[0] >= 224
        }
    }

    private static func encodedPath(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false)
            .map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")
    }
}
