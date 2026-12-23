import AppKit
import Foundation
import GitKit
import PlatformKit

/// 构造 GitHub Issue 时附带的上下文信息。
struct IssueReportContext {
    var operation: String
    var repositoryPath: String?
    var branchName: String?
    var gitVersion: String?
    var extraInfo: [String: String] = [:]

    init(
        operation: String,
        repositoryPath: String? = nil,
        branchName: String? = nil,
        gitVersion: String? = nil,
        extraInfo: [String: String] = [:]
    ) {
        self.operation = operation
        self.repositoryPath = repositoryPath
        self.branchName = branchName
        self.gitVersion = gitVersion
        self.extraInfo = extraInfo
    }
}

struct IssueReportDraft: Identifiable, Sendable {
    let id = UUID()
    let title: String
    let body: String
}

enum IssueReportComposer {
    static func make(errorText: String, context: IssueReportContext) -> IssueReportDraft {
        let redactedError = SecretRedactor.redact(
            errorText.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        let fallback = L10n.t("未知错误")
        let sanitizedError = redactedError.isEmpty ? fallback : redactedError
        let firstLine = sanitizedError
            .split(whereSeparator: { $0.isNewline })
            .map(String.init)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? fallback
        let rawTitle = "[Bug] \(firstLine)"
        let title = rawTitle.count > 100
            ? String(rawTitle.prefix(97)) + "..."
            : rawTitle

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        var lines: [String] = []
        lines.append("### 错误信息")
        lines.append("```")
        lines.append(sanitizedError)
        lines.append("```")
        lines.append("")
        lines.append("### 操作场景")
        lines.append(SecretRedactor.redact(context.operation))

        lines.append("")
        lines.append("### 辅助信息")
        lines.append("- 应用版本：\(version) (\(build))")
        lines.append("- 系统版本：\(osVersion)")
        lines.append("- 处理器架构：\(Self.architecture)")
        if let gitVersion = context.gitVersion, !gitVersion.isEmpty {
            lines.append("- Git 版本：\(SecretRedactor.redact(gitVersion))")
        }
        if let repositoryPath = context.repositoryPath, !repositoryPath.isEmpty {
            lines.append("- 仓库路径：\(SecretRedactor.redact(repositoryPath))")
        }
        if let branchName = context.branchName, !branchName.isEmpty {
            lines.append("- 当前分支：\(SecretRedactor.redact(branchName))")
        }
        for key in context.extraInfo.keys.sorted() {
            let value = context.extraInfo[key] ?? ""
            guard !value.isEmpty else { continue }
            lines.append("- \(SecretRedactor.redact(key))：\(SecretRedactor.redact(value))")
        }
        lines.append("- 发生时间：\(Self.timestamp())")
        lines.append("")
        lines.append("> 本 Issue 由 Knot 应用内「上报问题」自动生成，敏感信息已脱敏。")

        let body = SecretRedactor.redact(lines.joined(separator: "\n"))
        return IssueReportDraft(title: title, body: body)
    }

    private static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    private static func timestamp() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date())
    }
}

struct GitHubIssueResult: Sendable {
    let number: Int
    let url: URL
}

enum GitHubIssueError: LocalizedError, Sendable {
    case notConfigured
    case invalidResponse
    case apiFailure(Int, String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return L10n.t("尚未配置 GitHub 访问令牌。")
        case .invalidResponse:
            return L10n.t("无法解析 GitHub 返回的 Issue 信息。")
        case .apiFailure(let status, let message):
            if message.isEmpty {
                return L10n.tFormat("GitHub 返回 HTTP %d。", status)
            }
            return L10n.tFormat("GitHub 返回 HTTP %d：%@", status, message)
        }
    }
}

/// 通过 GitHub REST API 向 Knot 仓库创建 Issue。
enum GitHubIssueService {
    private static let issueEndpoint = URL(string: "https://api.github.com/repos/congfeng12/Knot/issues")
    private static let newIssuePage = "https://github.com/congfeng12/Knot/issues/new"

    static func createIssue(
        title: String,
        body: String,
        token: String
    ) async throws -> GitHubIssueResult {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw GitHubIssueError.notConfigured }
        guard let issueEndpoint else { throw GitHubIssueError.invalidResponse }
        var request = URLRequest(url: issueEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer \(value)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "title": title,
            "body": body,
        ])
        let (data, http) = try await HTTPResponseReader.read(request, maxBytes: 512 * 1024)
        guard (200..<300).contains(http.statusCode) else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String ?? ""
            throw GitHubIssueError.apiFailure(http.statusCode, message)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let number = object["number"] as? Int,
              let urlString = object["html_url"] as? String,
              let url = URL(string: urlString) else {
            throw GitHubIssueError.invalidResponse
        }
        return GitHubIssueResult(number: number, url: url)
    }

    /// 生成带标题与正文预填内容的 GitHub 新建 Issue 页面地址。
    static func prefilledIssueURL(title: String, body: String) -> URL? {
        guard var components = URLComponents(string: newIssuePage) else { return nil }
        components.queryItems = [
            URLQueryItem(name: "title", value: title),
            URLQueryItem(name: "body", value: body),
        ]
        return components.url
    }

    private static var userAgent: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return "Knot/\(version)"
    }
}

/// 统一处理应用内任意错误的上报：先让用户确认，再直接调用 GitHub API 创建 Issue；
/// 未配置令牌或 API 失败时可在浏览器中打开预填页面手动提交。
@MainActor
final class IssueReportCenter {
    static let shared = IssueReportCenter()

    private init() {}

    func report(errorText: String, context: IssueReportContext) {
        let draft = IssueReportComposer.make(errorText: errorText, context: context)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = L10n.t("上报问题到 GitHub Issues？")
        let preview = String(draft.body.prefix(900))
        alert.informativeText = L10n.tFormat(
            "将提交到 github.com/congfeng12/Knot/issues：\n\n%@\n\n%@\n\n如已配置 GitHub 令牌将直接创建 Issue；否则会打开浏览器预填页面。",
            draft.title,
            preview
        )
        alert.addButton(withTitle: L10n.t("创建 Issue"))
        alert.addButton(withTitle: L10n.t("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { @MainActor in
            await submit(draft)
        }
    }

    private func submit(_ draft: IssueReportDraft) async {
        let token = await Task.detached(priority: .utility) {
            GitHubCredentialStore.token()
        }.value
        guard let token, !token.isEmpty else {
            openInBrowser(draft)
            return
        }
        do {
            let result = try await GitHubIssueService.createIssue(
                title: draft.title,
                body: draft.body,
                token: token
            )
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = L10n.t("已创建 GitHub Issue")
            alert.informativeText = "#\(result.number) \(result.url.absoluteString)"
            alert.addButton(withTitle: L10n.t("打开 Issue"))
            alert.addButton(withTitle: L10n.t("好"))
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.open(result.url)
            }
        } catch {
            let message = SecretRedactor.redact(
                (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            )
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.t("创建 Issue 失败")
            alert.informativeText = [
                message,
                L10n.t("可以在浏览器中打开预填内容后手动提交。"),
                L10n.t("如需直接创建，请确认 GitHub 令牌具备 Issues 读写权限。"),
            ].joined(separator: "\n\n")
            alert.addButton(withTitle: L10n.t("在浏览器中打开"))
            alert.addButton(withTitle: L10n.t("取消"))
            if alert.runModal() == .alertFirstButtonReturn {
                openInBrowser(draft)
            }
        }
    }

    private func openInBrowser(_ draft: IssueReportDraft) {
        guard let url = GitHubIssueService.prefilledIssueURL(
            title: draft.title,
            body: draft.body
        ) else { return }
        NSWorkspace.shared.open(url)
    }
}
