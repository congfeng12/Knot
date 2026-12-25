import Foundation
import PlatformKit

enum ArgoCDAutomationError: LocalizedError, Sendable {
    case invalidServerURL
    case missingApplication
    case missingToken
    case missingTokenForConfiguration(String)
    case apiFailure(Int, String)
    case invalidResponse
    case deploymentFailed(application: String, reason: String)
    case timeout(application: String, target: String)

    var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return L10n.t("Argo CD 服务地址无效，请填写完整的 http(s) 地址。")
        case .missingApplication:
            return L10n.t("请配置 Argo CD 应用名称。")
        case .missingToken:
            return L10n.t("尚未保存 Argo CD 访问令牌，请在 设置 → 发布 中填写 Argo CD 令牌。")
        case .missingTokenForConfiguration(let name):
            return L10n.tFormat(
                "Argo CD 配置“%@”尚未保存访问令牌，请在 设置 → 发布 → 服务配置 中填写。",
                name
            )
        case .apiFailure(let status, let message):
            return L10n.tFormat("Argo CD API 请求失败（HTTP %d）：%@", status, message)
        case .invalidResponse:
            return L10n.t("无法解析 Argo CD API 响应。")
        case .deploymentFailed(let application, let reason):
            return L10n.tFormat("Argo CD 应用 %@ 部署失败：%@", application, reason)
        case .timeout(let application, let target):
            if target.isEmpty {
                return L10n.tFormat("等待 Argo CD 应用 %@ 完成部署超时。", application)
            }
            return L10n.tFormat(
                "等待 Argo CD 应用 %@ 的容器/工作负载“%@”启动超时。",
                application,
                target
            )
        }
    }
}

/// 监控 Argo CD 应用同步与容器启动状态，判断测试环境发布是否真正部署完成。
enum ArgoCDAutomationService {
    private static var userAgent: String {
        "Knot/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")"
    }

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
        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        base.path = path
        return base.url
    }

    static func normalizedApplication(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func applicationPageURL(serverURL: String, application: String) -> URL? {
        guard let server = normalizedServerURL(serverURL),
              let name = normalizedApplication(application).nilIfEmpty else {
            return nil
        }
        var components = URLComponents(url: server, resolvingAgainstBaseURL: false)
        components?.path = (server.path.isEmpty ? "" : server.path) + "/applications/\(name)"
        return components?.url
    }

    static func waitForDeployment(
        serverURL: String,
        application: String,
        targetName: String = "",
        minimumPodCreatedAt: Date? = nil,
        token: String,
        pollInterval: TimeInterval = 5,
        timeout: TimeInterval = 30 * 60,
        onProgress: (@Sendable (String) -> Void)? = nil
    ) async throws -> ArgoCDApplicationSnapshot {
        guard let server = normalizedServerURL(serverURL) else {
            throw ArgoCDAutomationError.invalidServerURL
        }
        let app = normalizedApplication(application)
        guard !app.isEmpty else {
            throw ArgoCDAutomationError.missingApplication
        }
        guard !token.isEmpty else {
            throw ArgoCDAutomationError.missingToken
        }

        let startedAt = Date()
        var lastMessage = ""
        while true {
            try Task.checkCancellation()
            let snapshot = try await fetchSnapshot(
                server: server,
                application: app,
                token: token
            )
            let readiness = snapshot.deploymentReadiness(
                targetName: targetName,
                notBefore: minimumPodCreatedAt
            )
            switch readiness {
            case .ready:
                let message = targetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? L10n.tFormat("Argo CD 应用 %@ 已同步且运行正常。", app)
                    : L10n.tFormat("Argo CD 应用 %@ 已同步，容器“%@”已启动。", app, targetName)
                if message != lastMessage {
                    onProgress?(message)
                }
                return snapshot
            case .failed(let reason):
                throw ArgoCDAutomationError.deploymentFailed(application: app, reason: reason)
            case .waiting(let reason):
                let message = progressMessage(
                    reason: reason,
                    application: app,
                    targetName: targetName
                )
                if message != lastMessage {
                    lastMessage = message
                    onProgress?(message)
                }
                if Date().timeIntervalSince(startedAt) > timeout {
                    throw ArgoCDAutomationError.timeout(
                        application: app,
                        target: targetName.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                }
            }
            try await Task.sleep(nanoseconds: UInt64(max(pollInterval, 0.5) * 1_000_000_000))
        }
    }

    // MARK: - HTTP

    private static func fetchSnapshot(
        server: URL,
        application: String,
        token: String
    ) async throws -> ArgoCDApplicationSnapshot {
        guard let appURL = apiURL(server: server, application: application) else {
            throw ArgoCDAutomationError.invalidResponse
        }
        let appData = try await get(appURL, token: token, maxBytes: 2 * 1024 * 1024)
        guard let basic = ArgoCDApplicationSnapshot.parse(applicationData: appData) else {
            throw ArgoCDAutomationError.invalidResponse
        }
        var treeData: Data?
        if let treeURL = apiURL(server: server, application: application, suffix: "/resource-tree") {
            treeData = try? await get(treeURL, token: token, maxBytes: 4 * 1024 * 1024)
        }
        if let treeData,
           let combined = ArgoCDApplicationSnapshot.parse(
               applicationData: appData,
               resourceTreeData: treeData
           ) {
            return combined
        }
        return basic
    }

    private static func get(
        _ url: URL,
        token: String,
        maxBytes: Int
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, http) = try await HTTPResponseReader.read(request, maxBytes: maxBytes)
        guard (200..<300).contains(http.statusCode) else {
            throw ArgoCDAutomationError.apiFailure(
                http.statusCode,
                parseMessage(data) ?? ""
            )
        }
        return data
    }

    private static func apiURL(
        server: URL,
        application: String,
        suffix: String = ""
    ) -> URL? {
        var components = URLComponents(url: server, resolvingAgainstBaseURL: false)
        components?.path = (server.path.isEmpty ? "" : server.path)
            + "/api/v1/applications/\(application)\(suffix)"
        return components?.url
    }

    private static func parseMessage(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let message = object["message"] as? String ?? object["error"] as? String
        guard let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return message
    }

    private static func progressMessage(
        reason: ArgoCDWaitReason,
        application: String,
        targetName: String
    ) -> String {
        switch reason {
        case .operationRunning:
            return L10n.tFormat("Argo CD 应用 %@ 正在执行同步/部署…", application)
        case .notSynced(let status):
            return L10n.tFormat(
                "Argo CD 应用 %@ 尚未同步（状态：%@），等待中…",
                application,
                status.isEmpty ? "—" : status
            )
        case .notHealthy(let status):
            return L10n.tFormat(
                "Argo CD 应用 %@ 健康检查未通过（状态：%@），等待中…",
                application,
                status.isEmpty ? "—" : status
            )
        case .waitingTarget(let target):
            return L10n.tFormat(
                "Argo CD 应用 %@ 已同步，正在等待容器/工作负载“%@”出现…",
                application,
                target
            )
        case .waitingFreshTarget(let target):
            return L10n.tFormat(
                "Argo CD 应用 %@ 已同步，正在等待新容器/工作负载“%@”启动…",
                application,
                target
            )
        case .targetNotHealthy(let target):
            return L10n.tFormat(
                "Argo CD 应用 %@ 正在等待容器/工作负载“%@”启动…",
                application,
                target
            )
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
