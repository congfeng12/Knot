import Foundation
import GitKit
import PlatformKit

/// 同时探测本地 Git 身份与所有已配置 token 账号身份，返回可分别展示的身份列表。
enum GitIdentityFetchService {
    private enum TokenProvider: String, CaseIterable, Hashable {
        case github
        case gitea

        var source: GitIdentitySource {
            switch self {
            case .github:
                return .github
            case .gitea:
                return .gitea
            }
        }

        var label: String {
            switch self {
            case .github:
                return "GitHub"
            case .gitea:
                return "Gitea"
            }
        }
    }

    private struct CandidateProbeResult: Sendable {
        let candidates: [GitIdentityCandidate]
        let error: String?
    }

    private struct TokenAttempt: Sendable {
        let provider: TokenProvider
        let login: String?
        let identity: GitAuthorIdentity
        let error: String?
    }

    static func fetch(
        executor: GitExecutor?,
        repository: GitRepository?,
        remotes: [RemoteInfo]
    ) async -> GitIdentityFetchResult {
        async let local = self.localCandidates(executor: executor, repository: repository)
        async let token = self.tokenCandidates(remotes: remotes)
        let (localResult, tokenResult) = await (local, token)
        let candidates = localResult.candidates + tokenResult.candidates
        return GitIdentityFetchResult(
            candidates: candidates,
            localError: localResult.candidates.isEmpty ? localResult.error : nil,
            tokenError: tokenResult.candidates.isEmpty ? tokenResult.error : nil
        )
    }

    // MARK: - Local Git identities

    private static func localCandidates(
        executor: GitExecutor?,
        repository: GitRepository?
    ) async -> CandidateProbeResult {
        guard let executor else {
            return CandidateProbeResult(
                candidates: [],
                error: L10n.t("未找到可用的 git")
            )
        }
        let global = await GitRepository.globalAuthorIdentity(using: executor)
        guard let repository else {
            guard !global.isEmpty else {
                return CandidateProbeResult(
                    candidates: [],
                    error: L10n.t("未配置全局 Git user.name / user.email。")
                )
            }
            return CandidateProbeResult(
                candidates: [
                    GitIdentityCandidate(
                        source: .local,
                        detail: L10n.t("全局 Git 配置"),
                        identity: global
                    )
                ],
                error: nil
            )
        }

        let localOverride = await repository.localAuthorIdentity()
        var candidates: [GitIdentityCandidate] = []
        if !localOverride.isEmpty {
            let projectIdentity = localOverride.fillingMissing(from: global)
            candidates.append(
                GitIdentityCandidate(
                    source: .local,
                    detail: L10n.tFormat("当前项目：%@", repository.rootURL.lastPathComponent),
                    identity: projectIdentity
                )
            )
        }
        if !global.isEmpty {
            candidates.append(
                GitIdentityCandidate(
                    source: .local,
                    detail: L10n.t("全局 Git 配置"),
                    identity: global
                )
            )
        }
        if !candidates.isEmpty {
            return CandidateProbeResult(candidates: candidates, error: nil)
        }

        // 没有项目级或全局配置时，继续检查系统级 Git 配置。
        let effective = await repository.configuredAuthorIdentity()
        if !effective.isEmpty {
            return CandidateProbeResult(
                candidates: [
                    GitIdentityCandidate(
                        source: .local,
                        detail: L10n.t("本机 Git 配置"),
                        identity: effective
                    )
                ],
                error: nil
            )
        }
        return CandidateProbeResult(
            candidates: [],
            error: L10n.t("当前项目与本机 Git 配置均未设置 user.name / user.email。")
        )
    }

    // MARK: - Token identities

    private static func tokenCandidates(remotes: [RemoteInfo]) async -> CandidateProbeResult {
        let credentials = await Task.detached(priority: .utility) {
            (
                github: GitHubCredentialStore.token(),
                gitea: GiteaCredentialStore.token(),
                giteaServerURL: UserDefaults.standard.string(
                    forKey: GiteaCredentialStore.serverURLKey
                ) ?? ""
            )
        }.value
        let githubToken = self.normalized(credentials.github)
        let giteaToken = self.normalized(credentials.gitea)
        guard githubToken != nil || giteaToken != nil else {
            return CandidateProbeResult(
                candidates: [],
                error: L10n.t("未配置 GitHub 或 Gitea 令牌。")
            )
        }

        let order = self.tokenProviderOrder(
            remotes: remotes,
            giteaServerURL: credentials.giteaServerURL
        )
        let attempts = await self.runTokenAttempts(
            order: order,
            githubToken: githubToken,
            giteaToken: giteaToken,
            giteaServerURL: credentials.giteaServerURL
        )
        let candidates = attempts.compactMap { attempt -> GitIdentityCandidate? in
            guard !attempt.identity.isEmpty else { return nil }
            let detail = attempt.login.map { "@\($0)" }
            return GitIdentityCandidate(
                source: attempt.provider.source,
                detail: detail,
                identity: attempt.identity
            )
        }
        if !candidates.isEmpty {
            return CandidateProbeResult(candidates: candidates, error: nil)
        }

        let details = attempts.compactMap { attempt -> String? in
            let reason = attempt.error?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let reason, !reason.isEmpty else { return nil }
            return "\(attempt.provider.label)：\(reason)"
        }
        return CandidateProbeResult(
            candidates: [],
            error: details.isEmpty
                ? L10n.t("令牌身份获取失败。")
                : details.joined(separator: "；")
        )
    }

    private static func runTokenAttempts(
        order: [TokenProvider],
        githubToken: String?,
        giteaToken: String?,
        giteaServerURL: String
    ) async -> [TokenAttempt] {
        var attemptsByProvider: [TokenProvider: TokenAttempt] = [:]
        await withTaskGroup(of: TokenAttempt.self) { group in
            for provider in order {
                switch provider {
                case .github:
                    guard let token = githubToken else { continue }
                    group.addTask {
                        await self.githubAttempt(token: token)
                    }
                case .gitea:
                    guard let token = giteaToken else { continue }
                    group.addTask {
                        await self.giteaAttempt(token: token, serverURL: giteaServerURL)
                    }
                }
            }
            for await attempt in group {
                attemptsByProvider[attempt.provider] = attempt
            }
        }
        return order.compactMap { attemptsByProvider[$0] }
    }

    private static func githubAttempt(token: String) async -> TokenAttempt {
        do {
            let account = try await GitHubAccountService.verify(token: token)
            let identity = GitAuthorIdentity(
                name: self.normalized(account.name) ?? self.normalized(account.login),
                email: self.normalized(account.email)
            )
            return TokenAttempt(
                provider: .github,
                login: self.normalized(account.login),
                identity: identity,
                error: identity.isEmpty ? L10n.t("GitHub 未返回可用的账号信息。") : nil
            )
        } catch {
            return TokenAttempt(
                provider: .github,
                login: nil,
                identity: GitAuthorIdentity(),
                error: self.readableMessage(error)
            )
        }
    }

    private static func giteaAttempt(token: String, serverURL: String) async -> TokenAttempt {
        do {
            let account = try await GiteaAccountService.verify(
                token: token,
                serverURL: serverURL
            )
            let identity = GitAuthorIdentity(
                name: self.normalized(account.name) ?? self.normalized(account.login),
                email: self.normalized(account.email)
            )
            return TokenAttempt(
                provider: .gitea,
                login: self.normalized(account.login),
                identity: identity,
                error: identity.isEmpty ? L10n.t("Gitea 未返回可用的账号信息。") : nil
            )
        } catch {
            return TokenAttempt(
                provider: .gitea,
                login: nil,
                identity: GitAuthorIdentity(),
                error: self.readableMessage(error)
            )
        }
    }

    /// 当前仓库对应的平台排在前面，作为空白字段自动填充的首选；
    /// 两个平台都会探测并分别展示。
    private static func tokenProviderOrder(
        remotes: [RemoteInfo],
        giteaServerURL: String
    ) -> [TokenProvider] {
        var hasGitHubRemote = false
        var hasGiteaRemote = false
        let giteaHost = GiteaAccountService.normalizedServerURL(giteaServerURL)?
            .host?
            .lowercased()
        for remote in remotes {
            for rawURL in [remote.fetchURL, remote.pushURL] {
                guard let location = RemoteRepositoryLocation(remoteURL: rawURL) else { continue }
                let host = location.host.lowercased()
                if host == "github.com" || host == "www.github.com" {
                    hasGitHubRemote = true
                }
                if let giteaHost, host == giteaHost {
                    hasGiteaRemote = true
                }
            }
        }
        if hasGiteaRemote && !hasGitHubRemote {
            return [.gitea, .github]
        }
        return [.github, .gitea]
    }

    private static func normalized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func readableMessage(_ error: Error) -> String {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return SecretRedactor.redact(message)
    }
}
