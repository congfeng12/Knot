import Foundation
import GitKit

/// Git 身份来源。
public enum GitIdentitySource: String, Sendable, Equatable {
    case local
    case github
    case gitea
}

/// 一个可单独展示和选用的 Git 身份（本地全局/当前项目、GitHub、Gitea 等）。
public struct GitIdentityCandidate: Sendable, Equatable, Identifiable {
    public let source: GitIdentitySource
    /// 同一来源下的区分信息，例如当前项目、全局配置或账号登录名。
    public let detail: String?
    public let identity: GitAuthorIdentity

    public init(
        source: GitIdentitySource,
        detail: String? = nil,
        identity: GitAuthorIdentity
    ) {
        self.source = source
        self.detail = detail
        self.identity = identity
    }

    public var id: String {
        "\(source.rawValue)|\(detail ?? "")|\(identity.name ?? "")|\(identity.email ?? "")"
    }
}

/// 同时探测所有本地身份与令牌账号后的结果。
public struct GitIdentityFetchResult: Sendable, Equatable {
    public let candidates: [GitIdentityCandidate]
    public let localError: String?
    public let tokenError: String?

    public init(
        candidates: [GitIdentityCandidate],
        localError: String? = nil,
        tokenError: String? = nil
    ) {
        self.candidates = candidates
        self.localError = localError
        self.tokenError = tokenError
    }

    /// 只有本地身份与令牌身份都没有探测到任何身份时才视为失败。
    public var isFailure: Bool {
        candidates.isEmpty
    }
}
