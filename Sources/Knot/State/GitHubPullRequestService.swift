import Foundation
import GitKit
import PlatformKit

struct GitHubPullRequestSummary: Sendable, Equatable {
    let number: Int
    let url: URL
}

enum GitHubPullRequestError: LocalizedError, Sendable {
    case unsupportedRemote
    case missingToken(provider: String)
    case apiFailure(Int, String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .unsupportedRemote:
            return L10n.t("当前远端仓库不是支持的 GitHub 或 Gitea 仓库，无法自动创建合并请求。")
        case .missingToken(let provider):
            if provider == "Gitea" {
                return L10n.t("尚未配置 Gitea Access Token，请在 设置 → Gitea 中保存 Access Token，或关闭创建合并请求步骤。")
            }
            return L10n.t("尚未配置 GitHub 访问令牌，请在 设置 → GitHub 中保存令牌，或关闭创建合并请求步骤。")
        case .apiFailure(let status, let message):
            return L10n.tFormat("创建合并请求失败（HTTP %d）：%@", status, message)
        case .invalidResponse:
            return L10n.t("代码托管平台返回的合并请求数据无法解析。")
        }
    }
}

/// 通过 GitHub REST API 或 Gitea API 创建（或复用已存在的）release → main 合并请求。
enum GitHubPullRequestService {
    private enum Provider {
        case github
        case gitea(baseURL: URL)

        var name: String {
            switch self {
            case .github: return "GitHub"
            case .gitea: return "Gitea"
            }
        }
    }

    private struct RepositoryTarget {
        let provider: Provider
        let owner: String
        let repo: String
    }

    private static var userAgent: String {
        "Knot/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")"
    }

    static func createOrReusePullRequest(
        remoteURL: String,
        headBranch: String,
        baseBranch: String,
        title: String,
        body: String,
        token: String? = nil
    ) async throws -> GitHubPullRequestSummary {
        guard let target = resolveTarget(remoteURL: remoteURL) else {
            throw GitHubPullRequestError.unsupportedRemote
        }
        let resolvedToken: String?
        if let token {
            resolvedToken = token
        } else {
            switch target.provider {
            case .github:
                resolvedToken = await Task.detached(priority: .utility) {
                    GitHubCredentialStore.token()
                }.value
            case .gitea:
                resolvedToken = await Task.detached(priority: .utility) {
                    GiteaCredentialStore.token()
                }.value
            }
        }
        guard let resolvedToken, !resolvedToken.isEmpty else {
            throw GitHubPullRequestError.missingToken(provider: target.provider.name)
        }

        switch target.provider {
        case .github:
            return try await createOrReuseGitHubPullRequest(
                target: target,
                head: headBranch,
                base: baseBranch,
                title: title,
                body: body,
                token: resolvedToken
            )
        case .gitea:
            return try await createOrReuseGiteaPullRequest(
                target: target,
                head: headBranch,
                base: baseBranch,
                title: title,
                body: body,
                token: resolvedToken
            )
        }
    }

    // MARK: - Target resolution

    private static func resolveTarget(remoteURL: String) -> RepositoryTarget? {
        guard let location = RemoteRepositoryLocation(remoteURL: remoteURL) else {
            return nil
        }
        let pathParts = location.path.split(separator: "/").map(String.init)
        guard pathParts.count == 2 else { return nil }
        let host = location.host.lowercased()
        if host == "github.com" {
            return RepositoryTarget(
                provider: .github,
                owner: pathParts[0],
                repo: pathParts[1]
            )
        }
        var components = URLComponents()
        components.scheme = location.scheme == "http" ? "http" : "https"
        components.host = location.host
        components.port = location.port
        guard let baseURL = components.url else { return nil }
        return RepositoryTarget(
            provider: .gitea(baseURL: baseURL),
            owner: pathParts[0],
            repo: pathParts[1]
        )
    }

    // MARK: - GitHub

    private static func createOrReuseGitHubPullRequest(
        target: RepositoryTarget,
        head: String,
        base: String,
        title: String,
        body: String,
        token: String
    ) async throws -> GitHubPullRequestSummary {
        let created = try await requestGitHubCreate(
            target: target,
            head: head,
            base: base,
            title: title,
            body: body,
            token: token
        )
        if let created { return created }
        if let existing = try await findGitHubOpenPullRequest(
            target: target,
            head: head,
            base: base,
            token: token
        ) {
            return existing
        }
        throw GitHubPullRequestError.invalidResponse
    }

    private static func requestGitHubCreate(
        target: RepositoryTarget,
        head: String,
        base: String,
        title: String,
        body: String,
        token: String
    ) async throws -> GitHubPullRequestSummary? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.percentEncodedPath = "/repos/\(target.owner)/\(target.repo)/pulls"
        guard let url = components.url else { throw GitHubPullRequestError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "title": title,
            "head": head,
            "base": base,
            "body": body,
        ])
        let (data, http) = try await HTTPResponseReader.read(request, maxBytes: 512 * 1024)
        if (200..<300).contains(http.statusCode) {
            return try parseSummary(data)
        }
        let message = parseMessage(data) ?? ""
        if http.statusCode == 422,
           message.localizedCaseInsensitiveContains("already exists") {
            return nil
        }
        throw GitHubPullRequestError.apiFailure(http.statusCode, message)
    }

    private static func findGitHubOpenPullRequest(
        target: RepositoryTarget,
        head: String,
        base: String,
        token: String
    ) async throws -> GitHubPullRequestSummary? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.percentEncodedPath = "/repos/\(target.owner)/\(target.repo)/pulls"
        components.queryItems = [
            URLQueryItem(name: "state", value: "open"),
            URLQueryItem(name: "head", value: "\(target.owner):\(head)"),
            URLQueryItem(name: "base", value: base),
        ]
        guard let url = components.url else { throw GitHubPullRequestError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, http) = try await HTTPResponseReader.read(request, maxBytes: 512 * 1024)
        guard (200..<300).contains(http.statusCode) else {
            throw GitHubPullRequestError.apiFailure(
                http.statusCode,
                parseMessage(data) ?? ""
            )
        }
        guard let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let first = items.first,
              let summary = try? parseSummary(JSONSerialization.data(withJSONObject: first))
        else {
            return nil
        }
        return summary
    }

    // MARK: - Gitea

    private static func createOrReuseGiteaPullRequest(
        target: RepositoryTarget,
        head: String,
        base: String,
        title: String,
        body: String,
        token: String
    ) async throws -> GitHubPullRequestSummary {
        guard case .gitea(let baseURL) = target.provider else {
            throw GitHubPullRequestError.unsupportedRemote
        }
        let schemes = ["token", "Bearer"]
        var lastAuthFailure: (HTTPURLResponse, String)?
        for scheme in schemes {
            var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
            components?.percentEncodedPath = "/api/v1/repos/\(target.owner)/\(target.repo)/pulls"
            guard let url = components?.url else { throw GitHubPullRequestError.invalidResponse }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 20
            request.setValue("\(scheme) \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "title": title,
                "body": body,
                "head": head,
                "base": base,
            ])
            let (data, http) = try await HTTPResponseReader.read(request, maxBytes: 512 * 1024)
            if (200..<300).contains(http.statusCode) {
                return try parseSummary(data)
            }
            let message = parseMessage(data) ?? ""
            if (http.statusCode == 401 || http.statusCode == 403),
               scheme != schemes.last {
                lastAuthFailure = (http, message)
                continue
            }
            let alreadyExists = http.statusCode == 409 || http.statusCode == 422
                || message.localizedCaseInsensitiveContains("already exists")
                || message.localizedCaseInsensitiveContains("already have a pull request")
            if alreadyExists,
               let existing = try await findGiteaOpenPullRequest(
                   target: target,
                   head: head,
                   base: base,
                   token: token,
                   baseURL: baseURL
               ) {
                return existing
            }
            if (http.statusCode == 401 || http.statusCode == 403),
               scheme == schemes.last,
               let lastAuthFailure {
                throw GitHubPullRequestError.apiFailure(
                    lastAuthFailure.0.statusCode,
                    lastAuthFailure.1
                )
            }
            throw GitHubPullRequestError.apiFailure(http.statusCode, message)
        }
        if let lastAuthFailure {
            throw GitHubPullRequestError.apiFailure(
                lastAuthFailure.0.statusCode,
                lastAuthFailure.1
            )
        }
        throw GitHubPullRequestError.invalidResponse
    }

    private static func findGiteaOpenPullRequest(
        target: RepositoryTarget,
        head: String,
        base: String,
        token: String,
        baseURL: URL
    ) async throws -> GitHubPullRequestSummary? {
        let schemes = ["token", "Bearer"]
        var lastAuthFailure: (HTTPURLResponse, String)?
        for scheme in schemes {
            var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
            components?.percentEncodedPath = "/api/v1/repos/\(target.owner)/\(target.repo)/pulls"
            components?.queryItems = [
                URLQueryItem(name: "state", value: "open"),
                URLQueryItem(name: "limit", value: "50"),
            ]
            guard let url = components?.url else { throw GitHubPullRequestError.invalidResponse }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 15
            request.setValue("\(scheme) \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            let (data, http) = try await HTTPResponseReader.read(request, maxBytes: 1024 * 1024)
            if http.statusCode == 401 || http.statusCode == 403 {
                lastAuthFailure = (http, parseMessage(data) ?? "")
                continue
            }
            guard (200..<300).contains(http.statusCode) else {
                throw GitHubPullRequestError.apiFailure(
                    http.statusCode,
                    parseMessage(data) ?? ""
                )
            }
            guard let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                return nil
            }
            for item in items {
                let headObject = item["head"] as? [String: Any]
                let baseObject = item["base"] as? [String: Any]
                let headRef = headObject?["ref"] as? String ?? ""
                let baseRef = baseObject?["ref"] as? String ?? ""
                let normalizedHead = headRef.split(separator: ":").last.map(String.init) ?? headRef
                guard (headRef == head || normalizedHead == head), baseRef == base else { continue }
                return try parseSummary(JSONSerialization.data(withJSONObject: item))
            }
            return nil
        }
        if let lastAuthFailure {
            throw GitHubPullRequestError.apiFailure(
                lastAuthFailure.0.statusCode,
                lastAuthFailure.1
            )
        }
        throw GitHubPullRequestError.invalidResponse
    }

    // MARK: - Shared parsing

    private static func parseSummary(_ data: Data) throws -> GitHubPullRequestSummary {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let number = object["number"] as? Int,
              let htmlURL = object["html_url"] as? String,
              let url = URL(string: htmlURL) else {
            throw GitHubPullRequestError.invalidResponse
        }
        return GitHubPullRequestSummary(number: number, url: url)
    }

    private static func parseMessage(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = object["message"] as? String,
              !message.isEmpty else {
            return nil
        }
        if let errors = object["errors"] as? [[String: Any]] {
            let details = errors.compactMap { $0["message"] as? String }.filter { !$0.isEmpty }
            if !details.isEmpty {
                return message + "：" + details.joined(separator: "；")
            }
        }
        return message
    }
}
