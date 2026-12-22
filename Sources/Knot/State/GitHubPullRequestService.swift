import Foundation
import GitKit
import PlatformKit

struct GitHubPullRequestSummary: Sendable, Equatable {
    let number: Int
    let url: URL
}

enum GitHubPullRequestError: LocalizedError, Sendable {
    case unsupportedRemote
    case missingToken
    case apiFailure(Int, String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .unsupportedRemote:
            return L10n.t("当前远端仓库不是 GitHub 仓库，无法自动创建合并请求。")
        case .missingToken:
            return L10n.t("尚未配置 GitHub 访问令牌，请在设置 → GitHub 中添加令牌或关闭创建合并请求步骤。")
        case .apiFailure(let status, let message):
            return L10n.tFormat("创建合并请求失败（HTTP %d）：%@", status, message)
        case .invalidResponse:
            return L10n.t("GitHub 返回的合并请求数据无法解析。")
        }
    }
}

/// 通过 GitHub REST API 创建（或复用已存在的）release → main 合并请求。
enum GitHubPullRequestService {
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
        guard let location = RemoteRepositoryLocation(remoteURL: remoteURL),
              location.host.lowercased() == "github.com" else {
            throw GitHubPullRequestError.unsupportedRemote
        }
        let pathParts = location.path.split(separator: "/").map(String.init)
        guard pathParts.count == 2 else {
            throw GitHubPullRequestError.unsupportedRemote
        }
        let owner = pathParts[0]
        let repo = pathParts[1]
        let resolvedToken: String?
        if let token {
            resolvedToken = token
        } else {
            resolvedToken = await Task.detached(priority: .utility) {
                GitHubCredentialStore.token()
            }.value
        }
        guard let resolvedToken, !resolvedToken.isEmpty else {
            throw GitHubPullRequestError.missingToken
        }

        let created = try await requestCreate(
            owner: owner,
            repo: repo,
            head: headBranch,
            base: baseBranch,
            title: title,
            body: body,
            token: resolvedToken
        )
        if let created { return created }
        if let existing = try await findOpenPullRequest(
            owner: owner,
            repo: repo,
            head: headBranch,
            base: baseBranch,
            token: resolvedToken
        ) {
            return existing
        }
        throw GitHubPullRequestError.invalidResponse
    }

    private static func requestCreate(
        owner: String,
        repo: String,
        head: String,
        base: String,
        title: String,
        body: String,
        token: String
    ) async throws -> GitHubPullRequestSummary? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.percentEncodedPath = "/repos/\(owner)/\(repo)/pulls"
        guard let url = components.url else { throw GitHubPullRequestError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let payload: [String: Any] = [
            "title": title,
            "head": head,
            "base": base,
            "body": body,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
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

    private static func findOpenPullRequest(
        owner: String,
        repo: String,
        head: String,
        base: String,
        token: String
    ) async throws -> GitHubPullRequestSummary? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.percentEncodedPath = "/repos/\(owner)/\(repo)/pulls"
        components.queryItems = [
            URLQueryItem(name: "state", value: "open"),
            URLQueryItem(name: "head", value: "\(owner):\(head)"),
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
