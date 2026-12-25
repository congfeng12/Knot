import Foundation
import PlatformKit

struct DroneBuildInfo: Sendable, Equatable {
    let number: Int
    let status: String
    let branch: String
    let commit: String
    let event: String
    let link: URL?
    /// 标签构建对应的 tag 名称（非标签构建为 nil）。
    let tag: String?
    /// Promote 创建的 Deployment 类型（Drone `deploy_to`）。
    let deployTo: String?
    /// Drone 构建开始/结束时间（用于估算测试分支历史打包耗时）。
    let startedAt: Date?
    let finishedAt: Date?
}

enum DroneAutomationError: LocalizedError, Sendable {
    case invalidServerURL
    case invalidRepository
    case missingPromoteTarget
    case promoteTargetSelectionRequired
    case missingToken
    case missingTokenForConfiguration(String)
    case apiFailure(Int, String)
    case invalidResponse
    case buildNotFound(branch: String, commit: String)
    case buildNotFoundTag(tag: String)
    case buildFailed(number: Int, status: String, link: URL?)
    case promoteTargetMismatch(buildNumber: Int, expected: String, actual: String)
    case timeout(branch: String)
    case timeoutTag(tag: String)

    var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return L10n.t("Drone 服务地址无效，请填写完整的 http(s) 地址。")
        case .invalidRepository:
            return L10n.t("Drone 仓库格式应为 owner/repo 或仓库链接。")
        case .missingPromoteTarget:
            return L10n.t("请配置 Drone 自动 Promote 的目标环境。")
        case .promoteTargetSelectionRequired:
            return L10n.t("配置了多个 Drone Promote 目标，请在测试环境发布窗口选择本次目标后再开始。")
        case .missingToken:
            return L10n.t("尚未保存 Drone 访问令牌，请在 设置 → 发布 中填写 Drone 令牌。")
        case .missingTokenForConfiguration(let name):
            return L10n.tFormat(
                "Drone 配置“%@”尚未保存访问令牌，请在 设置 → 发布 → 服务配置 中填写。",
                name
            )
        case .apiFailure(let status, let message):
            return L10n.tFormat("Drone API 请求失败（HTTP %d）：%@", status, message)
        case .invalidResponse:
            return L10n.t("无法解析 Drone API 响应。")
        case .buildNotFound(let branch, let commit):
            return L10n.tFormat("等待超时：未发现分支 %@ 对应提交 %@ 的 Drone 构建。", branch, String(commit.prefix(8)))
        case .buildNotFoundTag(let tag):
            return L10n.tFormat("等待超时：未发现标签 %@ 对应的 Drone 构建。", tag)
        case .buildFailed(let number, let status, let link):
            if let link {
                return L10n.tFormat("Drone 构建 #%d 未成功（状态：%@）：%@", number, status, link.absoluteString)
            }
            return L10n.tFormat("Drone 构建 #%d 未成功（状态：%@）。", number, status)
        case .promoteTargetMismatch(let buildNumber, let expected, let actual):
            return L10n.tFormat(
                "Drone 构建 #%d 的 Promote 返回的 Deployment 类型为“%@”，与配置的目标“%@”不一致。",
                buildNumber,
                actual.isEmpty ? "—" : actual,
                expected
            )
        case .timeout(let branch):
            return L10n.tFormat("等待 Drone 分支 %@ 构建超时。", branch)
        case .timeoutTag(let tag):
            return L10n.tFormat("等待 Drone 标签 %@ 构建超时。", tag)
        }
    }
}

/// 监控 Drone 测试分支构建并在打包成功后触发 promote。
enum DroneAutomationService {
    private static var userAgent: String {
        "Knot/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")"
    }

    static func parseRepository(_ raw: String) -> (owner: String, repo: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            let parts = url.pathComponents.filter { $0 != "/" }
            guard parts.count >= 2 else { return nil }
            return (parts[parts.count - 2], parts[parts.count - 1])
        }
        let parts = trimmed.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        guard parts.count == 2 else { return nil }
        return (parts[0], parts[1])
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
        return base.url
    }

    /// Drone Web 构建页面地址：`<server>/<owner>/<repo>/<buildNumber>`。
    static func buildPageURL(
        serverURL: String,
        repository: String,
        buildNumber: Int
    ) -> URL? {
        guard let server = normalizedServerURL(serverURL),
              let target = parseRepository(repository),
              buildNumber > 0 else {
            return nil
        }
        return buildPageURL(
            server: server,
            owner: target.owner,
            repo: target.repo,
            buildNumber: buildNumber
        )
    }

    private static func buildPageURL(
        server: URL,
        owner: String,
        repo: String,
        buildNumber: Int
    ) -> URL? {
        var components = URLComponents()
        components.scheme = server.scheme
        components.host = server.host
        components.port = server.port
        components.percentEncodedPath = "/\(owner)/\(repo)/\(buildNumber)"
        return components.url
    }

    static func waitForSuccessfulBuild(
        serverURL: String,
        repository: String,
        branch: String,
        commitOID: String,
        token: String,
        pollInterval: TimeInterval = 5,
        creationTimeout: TimeInterval? = nil,
        buildTimeout: TimeInterval? = nil,
        onProgress: (@Sendable (String) -> Void)? = nil
    ) async throws -> DroneBuildInfo {
        guard let server = normalizedServerURL(serverURL) else {
            throw DroneAutomationError.invalidServerURL
        }
        guard let target = parseRepository(repository) else {
            throw DroneAutomationError.invalidRepository
        }
        guard !token.isEmpty else { throw DroneAutomationError.missingToken }

        let startedAt = Date()
        var foundBuildNumber: Int?
        var lastMessage = ""

        while true {
            try Task.checkCancellation()
            let now = Date()
            if let number = foundBuildNumber {
                if let build = try await fetchBuild(
                    server: server,
                    owner: target.owner,
                    repo: target.repo,
                    number: number,
                    token: token
                ) {
                    if build.status == "success" {
                        let message = L10n.tFormat("Drone 构建 #%d 打包成功。", build.number)
                        if message != lastMessage { onProgress?(message) }
                        return build
                    }
                    if Self.failureStatuses.contains(build.status) {
                        throw DroneAutomationError.buildFailed(
                            number: build.number,
                            status: build.status,
                            link: buildPageURL(
                                server: server,
                                owner: target.owner,
                                repo: target.repo,
                                buildNumber: build.number
                            )
                        )
                    }
                    let message = L10n.tFormat(
                        "Drone 构建 #%d 正在运行（状态：%@）…",
                        build.number,
                        build.status
                    )
                    if message != lastMessage {
                        lastMessage = message
                        onProgress?(message)
                    }
                }
                if let buildTimeout, now.timeIntervalSince(startedAt) > buildTimeout {
                    throw DroneAutomationError.timeout(branch: branch)
                }
            } else {
                let builds = try await fetchBuilds(
                    server: server,
                    owner: target.owner,
                    repo: target.repo,
                    branch: branch,
                    token: token
                )
                if let match = builds
                    .filter({
                        $0.branch == branch
                            && $0.event == "push"
                            && Self.commitMatches($0.commit, commitOID)
                    })
                    .max(by: { $0.number < $1.number }) {
                    foundBuildNumber = match.number
                    if match.status == "success" {
                        let message = L10n.tFormat("Drone 构建 #%d 打包成功。", match.number)
                        onProgress?(message)
                        return match
                    }
                    if Self.failureStatuses.contains(match.status) {
                        throw DroneAutomationError.buildFailed(
                            number: match.number,
                            status: match.status,
                            link: buildPageURL(
                                server: server,
                                owner: target.owner,
                                repo: target.repo,
                                buildNumber: match.number
                            )
                        )
                    }
                    let message = L10n.tFormat(
                        "已发现 Drone 构建 #%d（状态：%@），等待打包完成…",
                        match.number,
                        match.status
                    )
                    lastMessage = message
                    onProgress?(message)
                } else {
                    let message = L10n.tFormat(
                        "正在等待 Drone 为分支 %@ 创建构建…",
                        branch
                    )
                    if message != lastMessage {
                        lastMessage = message
                        onProgress?(message)
                    }
                    if let creationTimeout, now.timeIntervalSince(startedAt) > creationTimeout {
                        throw DroneAutomationError.buildNotFound(branch: branch, commit: commitOID)
                    }
                }
            }
            try await Task.sleep(nanoseconds: UInt64(max(pollInterval, 0.5) * 1_000_000_000))
        }
    }

    /// 等待指定 Git 标签（`refs/tags/<tag>`）对应的 Drone 构建成功完成。
    static func waitForSuccessfulTagBuild(
        serverURL: String,
        repository: String,
        tag: String,
        token: String,
        pollInterval: TimeInterval = 5,
        creationTimeout: TimeInterval? = nil,
        buildTimeout: TimeInterval? = nil,
        onProgress: (@Sendable (String) -> Void)? = nil
    ) async throws -> DroneBuildInfo {
        guard let server = normalizedServerURL(serverURL) else {
            throw DroneAutomationError.invalidServerURL
        }
        guard let target = parseRepository(repository) else {
            throw DroneAutomationError.invalidRepository
        }
        let normalizedTag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedTag.isEmpty else {
            throw DroneAutomationError.invalidResponse
        }
        guard !token.isEmpty else { throw DroneAutomationError.missingToken }

        let startedAt = Date()
        var foundBuildNumber: Int?
        var lastMessage = ""

        while true {
            try Task.checkCancellation()
            let now = Date()
            if let number = foundBuildNumber {
                if let build = try await fetchBuild(
                    server: server,
                    owner: target.owner,
                    repo: target.repo,
                    number: number,
                    token: token
                ) {
                    if build.status == "success" {
                        let message = L10n.tFormat(
                            "Drone 标签 %@ 构建 #%d 打包成功。",
                            normalizedTag,
                            build.number
                        )
                        if message != lastMessage { onProgress?(message) }
                        return build
                    }
                    if Self.failureStatuses.contains(build.status) {
                        throw DroneAutomationError.buildFailed(
                            number: build.number,
                            status: build.status,
                            link: buildPageURL(
                                server: server,
                                owner: target.owner,
                                repo: target.repo,
                                buildNumber: build.number
                            )
                        )
                    }
                    let message = L10n.tFormat(
                        "Drone 标签 %@ 构建 #%d 正在运行（状态：%@）…",
                        normalizedTag,
                        build.number,
                        build.status
                    )
                    if message != lastMessage {
                        lastMessage = message
                        onProgress?(message)
                    }
                }
                if let buildTimeout, now.timeIntervalSince(startedAt) > buildTimeout {
                    throw DroneAutomationError.timeoutTag(tag: normalizedTag)
                }
            } else {
                let builds = try await fetchBuilds(
                    server: server,
                    owner: target.owner,
                    repo: target.repo,
                    branch: nil,
                    token: token
                )
                if let match = builds
                    .filter({ build in
                        build.event == "tag" && build.tag == normalizedTag
                    })
                    .max(by: { $0.number < $1.number }) {
                    foundBuildNumber = match.number
                    if match.status == "success" {
                        let message = L10n.tFormat(
                            "Drone 标签 %@ 构建 #%d 打包成功。",
                            normalizedTag,
                            match.number
                        )
                        onProgress?(message)
                        return match
                    }
                    if Self.failureStatuses.contains(match.status) {
                        throw DroneAutomationError.buildFailed(
                            number: match.number,
                            status: match.status,
                            link: buildPageURL(
                                server: server,
                                owner: target.owner,
                                repo: target.repo,
                                buildNumber: match.number
                            )
                        )
                    }
                    let message = L10n.tFormat(
                        "已发现 Drone 标签 %@ 构建 #%d（状态：%@），等待构建完成…",
                        normalizedTag,
                        match.number,
                        match.status
                    )
                    lastMessage = message
                    onProgress?(message)
                } else {
                    let message = L10n.tFormat(
                        "正在等待 Drone 为标签 %@ 创建构建…",
                        normalizedTag
                    )
                    if message != lastMessage {
                        lastMessage = message
                        onProgress?(message)
                    }
                    if let creationTimeout, now.timeIntervalSince(startedAt) > creationTimeout {
                        throw DroneAutomationError.buildNotFoundTag(tag: normalizedTag)
                    }
                }
            }
            try await Task.sleep(nanoseconds: UInt64(max(pollInterval, 0.5) * 1_000_000_000))
        }
    }

    @discardableResult
    static func promoteBuild(
        serverURL: String,
        repository: String,
        buildNumber: Int,
        targetEnvironment: String,
        token: String
    ) async throws -> DroneBuildInfo {
        guard let server = normalizedServerURL(serverURL) else {
            throw DroneAutomationError.invalidServerURL
        }
        guard let target = parseRepository(repository) else {
            throw DroneAutomationError.invalidRepository
        }
        let promoteTarget = targetEnvironment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !promoteTarget.isEmpty else {
            throw DroneAutomationError.missingPromoteTarget
        }
        guard !token.isEmpty else { throw DroneAutomationError.missingToken }
        guard let url = apiURL(
            server: server,
            path: "/api/repos/\(target.owner)/\(target.repo)/builds/\(buildNumber)/promote",
            queryItems: [URLQueryItem(name: "target", value: promoteTarget)]
        ) else {
            throw DroneAutomationError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "target": promoteTarget,
            "params": [String: String](),
        ])
        let (data, http) = try await HTTPResponseReader.read(request, maxBytes: 1024 * 1024)
        guard (200..<300).contains(http.statusCode) else {
            throw DroneAutomationError.apiFailure(
                http.statusCode,
                parseMessage(data) ?? ""
            )
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let build = parseBuild(object) else {
            throw DroneAutomationError.invalidResponse
        }
        let actualTarget = build.deployTo?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard actualTarget == promoteTarget else {
            throw DroneAutomationError.promoteTargetMismatch(
                buildNumber: build.number > 0 ? build.number : buildNumber,
                expected: promoteTarget,
                actual: actualTarget
            )
        }
        return build
    }

    // MARK: - Private

    private static let failureStatuses: Set<String> = [
        "failure", "error", "killed", "skipped",
    ]

    private static func fetchBuilds(
        server: URL,
        owner: String,
        repo: String,
        branch: String?,
        token: String
    ) async throws -> [DroneBuildInfo] {
        var queryItems = [URLQueryItem(name: "per_page", value: "100")]
        if let branch {
            queryItems.insert(URLQueryItem(name: "branch", value: branch), at: 0)
        }
        guard let url = apiURL(
            server: server,
            path: "/api/repos/\(owner)/\(repo)/builds",
            queryItems: queryItems
        ) else {
            throw DroneAutomationError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, http) = try await HTTPResponseReader.read(request, maxBytes: 2 * 1024 * 1024)
        guard (200..<300).contains(http.statusCode) else {
            throw DroneAutomationError.apiFailure(
                http.statusCode,
                parseMessage(data) ?? ""
            )
        }
        guard let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw DroneAutomationError.invalidResponse
        }
        return items.compactMap(parseBuild)
    }

    /// 按构建编号获取单条构建，避免其他人持续推送后构建被列表分页挤出。
    private static func fetchBuild(
        server: URL,
        owner: String,
        repo: String,
        number: Int,
        token: String
    ) async throws -> DroneBuildInfo? {
        guard let url = apiURL(
            server: server,
            path: "/api/repos/\(owner)/\(repo)/builds/\(number)",
            queryItems: []
        ) else {
            throw DroneAutomationError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, http) = try await HTTPResponseReader.read(request, maxBytes: 1024 * 1024)
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else {
            throw DroneAutomationError.apiFailure(
                http.statusCode,
                parseMessage(data) ?? ""
            )
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DroneAutomationError.invalidResponse
        }
        return parseBuild(object)
    }

    private static func apiURL(
        server: URL,
        path: String,
        queryItems: [URLQueryItem]
    ) -> URL? {
        var components = URLComponents()
        components.scheme = server.scheme
        components.host = server.host
        components.port = server.port
        components.percentEncodedPath = path
        components.queryItems = queryItems
        return components.url
    }

    private static func parseBuild(_ object: [String: Any]) -> DroneBuildInfo? {
        let number = (object["number"] as? NSNumber)?.intValue
            ?? (object["number"] as? Int)
            ?? 0
        guard number > 0 else { return nil }
        let status = (object["status"] as? String ?? "").lowercased()
        let commit = (object["after"] as? String)
            ?? (object["commit"] as? String)
            ?? ""
        let branch = buildBranch(object)
        let event = (object["event"] as? String ?? "").lowercased()
        let link = (object["link"] as? String).flatMap(URL.init(string:))
        let deployTo = parseDeployTo(object)
        return DroneBuildInfo(
            number: number,
            status: status,
            branch: branch,
            commit: commit,
            event: event,
            link: link,
            tag: parseTag(object),
            deployTo: deployTo,
            startedAt: parseTimestamp(object["started"]),
            finishedAt: parseTimestamp(object["finished"])
        )
    }


    /// 读取该项目测试分支最近成功 push 构建的平均打包耗时（秒）。
    /// 用于给排队/运行中的测试环境发布任务提供更准确的预估完成时间。
    static func averageSuccessfulBuildDuration(
        serverURL: String,
        repository: String,
        branch: String,
        token: String,
        sampleLimit: Int = 10
    ) async throws -> TimeInterval? {
        guard let server = normalizedServerURL(serverURL) else {
            throw DroneAutomationError.invalidServerURL
        }
        guard let target = parseRepository(repository) else {
            throw DroneAutomationError.invalidRepository
        }
        guard !token.isEmpty else { throw DroneAutomationError.missingToken }
        let builds = try await fetchBuilds(
            server: server,
            owner: target.owner,
            repo: target.repo,
            branch: branch,
            token: token
        )
        let durations = builds.compactMap { build -> TimeInterval? in
            guard build.branch == branch,
                  build.event == "push",
                  build.status == "success",
                  let started = build.startedAt,
                  let finished = build.finishedAt else {
                return nil
            }
            let duration = finished.timeIntervalSince(started)
            guard duration > 1, duration < 6 * 3600 else { return nil }
            return duration
        }
        guard !durations.isEmpty else { return nil }
        let samples = durations.prefix(max(1, sampleLimit))
        return samples.reduce(0, +) / Double(samples.count)
    }

    private static func parseTimestamp(_ value: Any?) -> Date? {
        let raw: Double?
        if let number = value as? NSNumber {
            raw = number.doubleValue
        } else if let double = value as? Double {
            raw = double
        } else if let int = value as? Int {
            raw = Double(int)
        } else {
            raw = nil
        }
        guard let raw, raw > 0 else { return nil }
        let seconds = raw > 1_000_000_000_000 ? raw / 1000 : raw
        return Date(timeIntervalSince1970: seconds)
    }

    private static func parseDeployTo(_ object: [String: Any]) -> String? {
        for key in ["deploy_to", "deployment", "deploy", "deploy_type", "deployment_type"] {
            if let value = object[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    private static func parseTag(_ object: [String: Any]) -> String? {
        if let ref = object["ref"] as? String, ref.hasPrefix("refs/tags/") {
            let tag = String(ref.dropFirst("refs/tags/".count))
            if !tag.isEmpty { return tag }
        }
        if let tag = object["tag"] as? String {
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    private static func buildBranch(_ object: [String: Any]) -> String {
        if let ref = object["ref"] as? String, ref.hasPrefix("refs/heads/") {
            return String(ref.dropFirst("refs/heads/".count))
        }
        if let branch = object["branch"] as? String, !branch.isEmpty {
            return branch
        }
        if let target = object["target"] as? String, !target.isEmpty {
            return target
        }
        if let source = object["source"] as? String, !source.isEmpty {
            return source
        }
        return ""
    }

    private static func commitMatches(_ candidate: String, _ expected: String) -> Bool {
        let lhs = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rhs = expected.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        if lhs == rhs { return true }
        // 完整提交哈希必须完全一致，禁止前缀误匹配其他提交的构建。
        if lhs.count >= 40 || rhs.count >= 40 { return false }
        let minLength = min(lhs.count, rhs.count)
        guard minLength >= 7 else { return false }
        return lhs.hasPrefix(rhs) || rhs.hasPrefix(lhs)
    }

    private static func parseMessage(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = object["message"] as? String,
              !message.isEmpty else {
            return nil
        }
        return message
    }
}
